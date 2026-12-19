#!/bin/bash
# Claims the color of instance groups that no other running Manager of this
# Manager's Auto Scaling group holds, tags this instance with it and prints it:
# blue or green. A Manager without the tag holds blue. While both are held it
# waits, keeping its launch lifecycle hook alive; after give_up seconds, or
# when the AWS calls keep failing that long, it takes blue.
#
# usage: gitlab-runner-claim-color <manager asg> <launch hook> <give up after seconds>
set -euo pipefail

asg=$1
hook=$2
give_up=$3
tag=gitlab-runner-color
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
deadline=$(($(date +%s) + give_up))
color=""

heartbeat() {
  aws autoscaling record-lifecycle-action-heartbeat --auto-scaling-group-name "$asg" \
    --lifecycle-hook-name "$hook" --instance-id "$self" >/dev/null 2>&1 || true
}

while [[ -z "$color" ]]; do
  if held=$(aws ec2 describe-instances \
    --filters "Name=tag:aws:autoscaling:groupName,Values=$asg" "Name=instance-state-name,Values=pending,running" \
    --query "Reservations[].Instances[?InstanceId!='$self'][].[Tags[?Key=='$tag'].Value | [0]]" \
    --output text); then
    blue=false
    green=false
    for held_color in $held; do
      case $held_color in
        green) green=true ;;
        *) blue=true ;;
      esac
    done
    if ! $blue; then
      color=blue
      break
    elif ! $green; then
      color=green
      break
    fi
    echo "waiting for a free color: blue and green are both held" >&2
  else
    echo "could not list the other Managers; retrying" >&2
  fi

  if (($(date +%s) >= deadline)); then
    echo "no free color after ${give_up}s; taking blue" >&2
    color=blue
    break
  fi
  heartbeat
  sleep 30
done

until aws ec2 create-tags --resources "$self" --tags "Key=$tag,Value=$color" >/dev/null; do
  if (($(date +%s) >= deadline)); then
    echo "could not tag this Manager $color; a Manager starting next may take $color too" >&2
    break
  fi
  heartbeat
  sleep 10
done

echo "$color"
