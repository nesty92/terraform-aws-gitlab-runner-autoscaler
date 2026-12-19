#!/bin/bash
# Runs the Manager's launch hook, color claim, drain and restart scripts
# against stubbed curl, aws, systemctl, date and sleep.
#
# usage: bash -e tests/scripts/manager_scripts_test.sh
#
# Each check is a string check() evaluates, so its variables are read there.
# shellcheck disable=SC2016,SC2034
set -euo pipefail

root=$(cd "$(dirname "$0")/../.." && pwd)
claim="$root/templates/manager_claim_color.sh"
drain="$root/templates/manager_drain.sh"
launch="$root/templates/manager_launch_hook.sh"
restart="$root/templates/manager_restart_runner.sh"
failures=0

# A fresh directory of stubs per case. Each stub logs its arguments to calls
# and answers from files the case writes into the directory:
#   held       lines describe-instances prints, one file per call (held.1, held.2...), or "fail"
#   tag        "fail" N times before create-tags succeeds (tag.fails)
#   state      the target lifecycle states the metadata service gives, one per call
#   active     the states systemctl is-active gives, one per call
#   complete   "fail" makes complete-lifecycle-action fail
#   complete.fails  how many complete-lifecycle-action calls fail first
#   pids       the MainPIDs systemctl show gives, one per call
#   imds.fails how many metadata calls fail first
setup() {
  dir=$(mktemp -d)
  mkdir "$dir/bin"
  : >"$dir/calls"
  echo 1000 >"$dir/now"

  cat >"$dir/bin/curl" <<'EOF'
#!/bin/bash
d=$STUB_DIR
echo "curl $*" >>"$d/calls"
if [[ -f "$d/imds.fails" ]] && (( $(cat "$d/imds.fails") > 0 )); then
  echo $(( $(cat "$d/imds.fails") - 1 )) >"$d/imds.fails"
  exit 7
fi
for arg; do [[ $arg == http* ]] && url=$arg; done
case $url in
  */api/token) echo token ;;
  */meta-data/instance-id) echo i-self ;;
  */meta-data/autoscaling/target-lifecycle-state)
    n=$(($(cat "$d/count.state" 2>/dev/null || echo 0) + 1)); echo $n >"$d/count.state"
    sed -n "${n}p" "$d/state" | grep . || tail -1 "$d/state" ;;
  *) exit 22 ;;
esac
EOF

  cat >"$dir/bin/aws" <<'EOF'
#!/bin/bash
d=$STUB_DIR
echo "aws $*" >>"$d/calls"
case "$1 $2" in
  "ec2 describe-instances")
    n=$(($(cat "$d/count.held" 2>/dev/null || echo 0) + 1)); echo $n >"$d/count.held"
    f="$d/held.$n"; [[ -f $f ]] || f=$(ls "$d"/held.* | sort -t. -k2 -n | tail -1)
    [[ "$(cat "$f")" == fail ]] && exit 255
    cat "$f" ;;
  "ec2 create-tags")
    if [[ -f "$d/tag.fails" ]] && (( $(cat "$d/tag.fails") > 0 )); then
      echo $(( $(cat "$d/tag.fails") - 1 )) >"$d/tag.fails"; exit 255
    fi ;;
  "autoscaling complete-lifecycle-action")
    [[ -f "$d/complete" ]] && exit 255
    if [[ -f "$d/complete.fails" ]] && (( $(cat "$d/complete.fails") > 0 )); then
      echo $(( $(cat "$d/complete.fails") - 1 )) >"$d/complete.fails"; exit 255
    fi ;;
esac
exit 0
EOF

  cat >"$dir/bin/systemctl" <<'EOF'
#!/bin/bash
d=$STUB_DIR
echo "systemctl $*" >>"$d/calls"
if [[ $1 == is-active ]]; then
  n=$(($(cat "$d/count.active" 2>/dev/null || echo 0) + 1)); echo $n >"$d/count.active"
  s=$(sed -n "${n}p" "$d/active"); [[ -n $s ]] || s=$(tail -1 "$d/active")
  echo "$s"
  [[ $s == active ]]
elif [[ $1 == show ]]; then
  n=$(($(cat "$d/count.pids" 2>/dev/null || echo 0) + 1)); echo $n >"$d/count.pids"
  p=$(sed -n "${n}p" "$d/pids"); echo "MainPID=${p:-$(tail -1 "$d/pids")}"
fi
EOF

  # Each call moves the clock 100 s on; sleep returns at once.
  cat >"$dir/bin/date" <<'EOF'
#!/bin/bash
d=$STUB_DIR
t=$(cat "$d/now"); echo $((t + 100)) >"$d/now"; echo "$t"
EOF
  printf '#!/bin/bash\necho "sleep $*" >>"$STUB_DIR/calls"\n' >"$dir/bin/sleep"
  chmod +x "$dir"/bin/*
}

run() {
  STUB_DIR=$dir PATH="$dir/bin:$PATH" DRAIN_HEARTBEAT_SECONDS=${DRAIN_HEARTBEAT_SECONDS:-60} bash -e "$@" 2>"$dir/stderr"
}

check() {
  local name=$1 cond=$2
  if eval "$cond"; then
    echo "ok   $name"
  else
    echo "FAIL $name: $cond"
    sed 's/^/     calls: /' "$dir/calls"
    sed 's/^/     stderr: /' "$dir/stderr"
    failures=$((failures + 1))
  fi
}

calls() { grep -c -- "$1" "$dir/calls" || true; }

# --- claim -------------------------------------------------------------------

setup
: >"$dir/held.1"
out=$(run "$claim" mgr runner-started 7800)
check "the first Manager takes blue" '[[ $out == blue ]] && grep -q "create-tags --resources i-self --tags Key=gitlab-runner-color,Value=blue" "$dir/calls"'

setup
echo blue >"$dir/held.1"
out=$(run "$claim" mgr runner-started 7800)
check "a Manager next to blue takes green" '[[ $out == green ]] && grep -q "Value=green" "$dir/calls"'

setup
echo green >"$dir/held.1"
out=$(run "$claim" mgr runner-started 7800)
check "a Manager next to green takes blue" '[[ $out == blue ]]'

setup
echo None >"$dir/held.1"
out=$(run "$claim" mgr runner-started 7800)
check "a Manager without the tag holds blue" '[[ $out == green ]]'

setup
printf 'blue\ngreen\n' >"$dir/held.1"
printf 'green\n' >"$dir/held.2"
out=$(run "$claim" mgr runner-started 7800)
check "with both held it waits, keeping its launch hook, until one frees" \
  '[[ $out == blue ]] && [[ $(calls describe-instances) == 2 ]] && [[ $(calls "record-lifecycle-action-heartbeat --auto-scaling-group-name mgr --lifecycle-hook-name runner-started --instance-id i-self") == 1 ]] && grep -q "waiting for a free color" "$dir/stderr"'

setup
echo fail >"$dir/held.1"
out=$(run "$claim" mgr runner-started 250)
check "when AWS keeps failing it takes blue after give_up" \
  '[[ $out == blue ]] && [[ $(calls describe-instances) -ge 2 ]] && grep -q "no free color after 250s; taking blue" "$dir/stderr"'

setup
: >"$dir/held.1"
echo 2 >"$dir/tag.fails"
out=$(run "$claim" mgr runner-started 7800)
check "a failed tag is retried, keeping the launch hook" '[[ $out == blue ]] && [[ $(calls create-tags) == 3 ]] && [[ $(calls record-lifecycle-action-heartbeat) == 2 ]]'

setup
: >"$dir/held.1"
echo 2 >"$dir/imds.fails"
out=$(run "$claim" mgr runner-started 7800)
check "the instance id is read again when the metadata service fails" '[[ $out == blue ]] && grep -q "create-tags --resources i-self" "$dir/calls"'

# --- launch hook -------------------------------------------------------------

setup
rc=0
run "$launch" mgr runner-started keep 350 || rc=$?
check "a starting Manager keeps its launch hook, then is abandoned after launch_timeout" \
  '[[ $rc == 0 ]] && [[ $(calls "record-lifecycle-action-heartbeat --auto-scaling-group-name mgr --lifecycle-hook-name runner-started --instance-id i-self") == 3 ]] && [[ $(calls "--lifecycle-action-result ABANDON") == 1 ]] && [[ $(calls CONTINUE) == 0 ]]'

setup
echo 4 >"$dir/complete.fails"
rc=0
run "$launch" mgr runner-started complete || rc=$?
check "completing the launch is tried again while AWS fails" '[[ $rc == 0 ]] && [[ $(calls "--lifecycle-action-result CONTINUE") == 5 ]]'

# --- restart -----------------------------------------------------------------

setup
printf '42\n42\n42\n0\n' >"$dir/pids"
rc=0
run "$restart" || rc=$?
check "a watchdog's restart waits until SIGTERM has ended the runner" \
  '[[ $rc == 0 ]] && [[ "$(grep -v "^sleep" "$dir/calls" | cut -d" " -f2 | tr "\n" " ")" == "show kill show show show restart " ]] && grep -q "kill --kill-who=main --signal=SIGTERM gitlab-runner" "$dir/calls"'

setup
echo 42 >"$dir/pids"
rc=0
run "$restart" || rc=$?
check "a runner that does not end is restarted anyway" '[[ $rc == 0 ]] && [[ $(calls "systemctl restart gitlab-runner") == 1 ]] && [[ $(calls "systemctl show") == 91 ]]'

setup
echo 0 >"$dir/pids"
rc=0
run "$restart" || rc=$?
check "a runner that is not running is only started" '[[ $rc == 0 ]] && [[ $(calls "systemctl kill") == 0 ]] && [[ $(calls "systemctl restart") == 1 ]]'

# --- drain -------------------------------------------------------------------

setup
printf 'InService\nInService\nTerminated\n' >"$dir/state"
printf 'deactivating\ndeactivating\ninactive\n' >"$dir/active"
rc=0
run "$drain" mgr runner-drained fleetci-watchdog@a fleetci-watchdog@b || rc=$?
check "a drain waits for Terminated, stops the watchdogs, then the runner, and completes the hook" \
  '[[ $rc == 0 ]] && [[ $(calls target-lifecycle-state) == 3 ]] && grep -n "systemctl stop fleetci-watchdog@a fleetci-watchdog@b" "$dir/calls" | cut -d: -f1 | { read -r w; r=$(grep -n "systemctl stop --no-block gitlab-runner" "$dir/calls" | cut -d: -f1); (( w < r )); } && [[ $(calls "complete-lifecycle-action --auto-scaling-group-name mgr --lifecycle-hook-name runner-drained --instance-id i-self --lifecycle-action-result CONTINUE") == 1 ]]'
check "a drain records a heartbeat while gitlab-runner stops" '[[ $(calls "record-lifecycle-action-heartbeat --auto-scaling-group-name mgr --lifecycle-hook-name runner-drained") -ge 1 ]]'

setup
echo Terminated >"$dir/state"
printf 'deactivating\ndeactivating\ndeactivating\ninactive\n' >"$dir/active"
# This case's sleep takes a second, so that a heartbeat each second shows.
printf '#!/bin/bash\necho "sleep $*" >>"$STUB_DIR/calls"\n/bin/sleep 1\n' >"$dir/bin/sleep"
rc=0
DRAIN_HEARTBEAT_SECONDS=1 run "$drain" mgr runner-drained || rc=$?
check "a long drain keeps the hook with a heartbeat each interval" '[[ $rc == 0 ]] && [[ $(calls record-lifecycle-action-heartbeat) -ge 3 ]]'

setup
echo Terminated >"$dir/state"
printf 'inactive\n' >"$dir/active"
rc=0
run "$drain" mgr runner-drained || rc=$?
check "without units to stop first only the runner is stopped" '[[ $rc == 0 ]] && [[ $(calls "systemctl stop") == 1 ]]'

setup
echo Terminated >"$dir/state"
printf 'deactivating\nfailed\n' >"$dir/active"
rc=0
run "$drain" mgr runner-drained || rc=$?
check "a runner that systemd kills after drain_timeout still completes the hook" '[[ $rc == 0 ]] && [[ $(calls complete-lifecycle-action) == 1 ]]'

setup
echo Terminated >"$dir/state"
printf 'inactive\n' >"$dir/active"
echo fail >"$dir/complete"
rc=0
run "$drain" mgr runner-drained || rc=$?
check "a hook that cannot be completed is tried five times, then the drain fails to be restarted" '[[ $rc == 1 ]] && [[ $(calls complete-lifecycle-action) == 5 ]]'

setup
echo 3 >"$dir/imds.fails"
echo Terminated >"$dir/state"
printf 'inactive\n' >"$dir/active"
rc=0
run "$drain" mgr runner-drained || rc=$?
check "an unreachable metadata service is waited for" '[[ $rc == 0 ]] && [[ $(calls complete-lifecycle-action) == 1 ]]'

if ((failures > 0)); then
  echo "$failures failed"
  exit 1
fi
echo "all passed"
