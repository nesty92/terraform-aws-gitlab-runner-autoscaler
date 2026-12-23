#!/bin/bash
# Drains this Manager once its Auto Scaling group starts terminating it:
# gitlab-runner stops taking jobs, finishes its running ones and exits, while
# the terminate lifecycle hook is kept alive with heartbeats. Then the hook is
# completed and the instance goes. The units named after the hook, such as
# watchdogs that would start gitlab-runner again, are stopped first.
#
# usage: gitlab-runner-drain <manager asg> <terminate hook> [unit...]
set -uo pipefail

asg=$1
hook=$2
shift 2
imds=http://169.254.169.254/latest

imds_get() {
  local token
  token=$(curl -sSf -X PUT "$imds/api/token" -H "X-aws-ec2-metadata-token-ttl-seconds: 60") &&
    curl -sSf -H "X-aws-ec2-metadata-token: $token" "$imds/meta-data/$1"
}

until self=$(imds_get instance-id); do
  sleep 10
done

until [[ "$(imds_get autoscaling/target-lifecycle-state)" == "Terminated" ]]; do
  sleep 10
done

echo "draining: the Auto Scaling group is terminating this Manager"
if (($# > 0)); then
  systemctl stop "$@" || true
fi
systemctl stop --no-block gitlab-runner

# Well inside the hook's 300 s heartbeat timeout.
heartbeat_every=${DRAIN_HEARTBEAT_SECONDS:-60}
next_heartbeat=0
while :; do
  state=$(systemctl is-active gitlab-runner || true)
  case $state in
    inactive | failed | unknown) break ;;
  esac
  if ((SECONDS >= next_heartbeat)); then
    aws autoscaling record-lifecycle-action-heartbeat --auto-scaling-group-name "$asg" \
      --lifecycle-hook-name "$hook" --instance-id "$self" >/dev/null ||
      echo "could not record a lifecycle heartbeat" >&2
    next_heartbeat=$((SECONDS + heartbeat_every))
  fi
  sleep 10
done

echo "drained: gitlab-runner has exited"
for _ in 1 2 3 4 5; do
  if aws autoscaling complete-lifecycle-action --auto-scaling-group-name "$asg" \
    --lifecycle-hook-name "$hook" --instance-id "$self" --lifecycle-action-result CONTINUE >/dev/null; then
    exit 0
  fi
  sleep 10
done
echo "could not complete the terminate lifecycle action; it times out on its own" >&2
exit 1
