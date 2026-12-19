#!/bin/bash
# Restarts gitlab-runner without waiting for its jobs, for the fleetci
# watchdogs. A plain systemctl restart is the graceful stop, which takes no
# jobs for up to TimeoutStopSec. SIGTERM makes gitlab-runner abort its jobs,
# report them and shut its fleeting plugins down. The restart waits for that:
# its own stop signal, a second one, would make gitlab-runner exit at once.
#
# usage: gitlab-runner-restart
set -uo pipefail

main_pid() { systemctl show --property=MainPID gitlab-runner | cut -d= -f2; }

pid=$(main_pid)
if [[ "${pid:-0}" != 0 ]]; then
  systemctl kill --kill-who=main --signal=SIGTERM gitlab-runner
  # gitlab-runner exits within its shutdown_timeout, 30 s by default.
  for _ in $(seq 90); do
    [[ "$(main_pid)" == "$pid" ]] || break
    sleep 1
  done
fi
systemctl restart gitlab-runner
