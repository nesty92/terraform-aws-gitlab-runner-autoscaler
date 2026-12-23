#!/bin/bash
# Answers this Manager's launch lifecycle hook, which keeps it out of service
# until its runner has started.
#
# keep:     records a heartbeat every minute while the Manager starts; after
#           the given seconds it abandons the launch, and the group launches
#           another Manager.
# complete: puts the Manager in service, trying again when AWS does not answer.
#
# usage: gitlab-runner-launch-hook <manager asg> <launch hook> keep <seconds>
#        gitlab-runner-launch-hook <manager asg> <launch hook> complete
set -euo pipefail

asg=$1
hook=$2
action=$3
imds=http://169.254.169.254/latest

imds_get() {
  local token
  token=$(curl -sSf -X PUT "$imds/api/token" -H "X-aws-ec2-metadata-token-ttl-seconds: 60") &&
    curl -sSf -H "X-aws-ec2-metadata-token: $token" "$imds/meta-data/$1"
}

self=""
for _ in $(seq 30); do
  if self=$(imds_get instance-id); then
    break
  fi
  sleep 2
done
if [[ -z "$self" ]]; then
  echo "the instance metadata service did not answer" >&2
  exit 1
fi

# finish <CONTINUE|ABANDON>
finish() {
  for _ in $(seq 30); do
    if aws autoscaling complete-lifecycle-action --auto-scaling-group-name "$asg" \
      --lifecycle-hook-name "$hook" --instance-id "$self" --lifecycle-action-result "$1" >/dev/null; then
      return 0
    fi
    sleep 10
  done
  echo "could not complete the launch lifecycle action" >&2
  return 1
}

case $action in
  keep)
    deadline=$(($(date +%s) + $4))
    while (($(date +%s) < deadline)); do
      aws autoscaling record-lifecycle-action-heartbeat --auto-scaling-group-name "$asg" \
        --lifecycle-hook-name "$hook" --instance-id "$self" >/dev/null ||
        echo "could not record a lifecycle heartbeat" >&2
      sleep 60
    done
    echo "gitlab-runner has not started after ${4}s; abandoning this Manager" >&2
    finish ABANDON
    ;;
  complete) finish CONTINUE ;;
  *)
    echo "unknown action $action" >&2
    exit 2
    ;;
esac
