#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$ROOT/scripts/common.sh"

need kubectl
kubectl --context "$LAB_CONTEXT" get --raw=/readyz >/dev/null
kubectl --context "$LAB_CONTEXT" apply -f "$ROOT/manifests/namespace.yaml" >/dev/null

cleanup_exp() {
  local n="$1"
  k delete all -l "lab.k8s.io/experiment=$n" --ignore-not-found --wait=true >/dev/null
}

apply_exp() {
  local n="$1"
  local dir="$2"
  cleanup_exp "$n"
  kubectl --context "$LAB_CONTEXT" apply -f "$ROOT/manifests/$dir" >/dev/null
}

wait_ready() {
  local pod="$1"
  k wait --for=condition=Ready "pod/$pod" --timeout=60s >/dev/null
}

cg_file() {
  local pod="$1"
  local file="$2"
  k exec "$pod" -- sh -c 'rel=$(awk -F: '\''$1=="0" {print $3}'\'' /proc/1/cgroup); cat "/sys/fs/cgroup${rel}/'"$file"'"'
}

stat_value() {
  local pod="$1"
  local field="$2"
  k exec "$pod" -- sh -c 'rel=$(awk -F: '\''$1=="0" {print $3}'\'' /proc/1/cgroup); awk '\''$1=="'"$field"'" {print $2}'\'' "/sys/fs/cgroup${rel}/memory.stat"'
}

wait_stat_at_least() {
  local pod="$1"
  local field="$2"
  local minimum="$3"
  local value=0
  for _ in $(seq 1 60); do
    value="$(stat_value "$pod" "$field" 2>/dev/null || printf 0)"
    if [[ "$value" =~ ^[0-9]+$ ]] && (( value >= minimum )); then
      printf '%s' "$value"
      return 0
    fi
    sleep 1
  done
  printf 'Timed out waiting for %s.%s >= %s (last=%s)\n' "$pod" "$field" "$minimum" "$value" >&2
  return 1
}

wait_restart() {
  local pod="$1"
  local restarts=0
  for _ in $(seq 1 90); do
    restarts="$(k get pod "$pod" -o jsonpath='{.status.containerStatuses[0].restartCount}' 2>/dev/null || printf 0)"
    if [[ "$restarts" =~ ^[0-9]+$ ]] && (( restarts > 0 )); then
      return 0
    fi
    sleep 1
  done
  return 1
}

printf '[1/8] request vs limit\n'
apply_exp 01 01-request-vs-limit
wait_ready exp1-request-vs-limit
anon="$(wait_stat_at_least exp1-request-vs-limit anon $((250 * 1024 * 1024)))"
current="$(cg_file exp1-request-vs-limit memory.current)"
maximum="$(cg_file exp1-request-vs-limit memory.max)"
(( current > 100 * 1024 * 1024 ))
[[ "$maximum" == "$((500 * 1024 * 1024))" ]]
printf '  current=%s max=%s anon=%s\n' "$current" "$maximum" "$anon"
cleanup_exp 01

printf '[2/8] anonymous accounting and cgroup path\n'
apply_exp 02 02-anonymous-memory
wait_ready exp2-anonymous-memory
anon="$(wait_stat_at_least exp2-anonymous-memory anon $((160 * 1024 * 1024)))"
COUNT=1 "$ROOT/scripts/watch-memory.sh" exp2-anonymous-memory >/dev/null
"$ROOT/scripts/find-cgroup.sh" exp2-anonymous-memory >/dev/null
printf '  anon=%s, helpers verified\n' "$anon"
cleanup_exp 02

printf '[3/8] page cache accounting\n'
apply_exp 03 03-page-cache
wait_ready exp3-page-cache
file_bytes="$(wait_stat_at_least exp3-page-cache file $((200 * 1024 * 1024)))"
anon="$(stat_value exp3-page-cache anon)"
(( file_bytes > anon ))
printf '  file=%s anon=%s\n' "$file_bytes" "$anon"
cleanup_exp 03

printf '[4/8] file-cache reclaim\n'
apply_exp 04 04-reclaim
wait_ready exp4-reclaim
peak_file=0
last_file=0
last_anon=0
for _ in $(seq 1 50); do
  last_file="$(stat_value exp4-reclaim file 2>/dev/null || printf 0)"
  last_anon="$(stat_value exp4-reclaim anon 2>/dev/null || printf 0)"
  if (( last_file > peak_file )); then peak_file="$last_file"; fi
  if (( last_anon >= 180 * 1024 * 1024 )); then break; fi
  sleep 1
done
(( peak_file >= 100 * 1024 * 1024 ))
(( last_anon >= 160 * 1024 * 1024 ))
(( last_file < peak_file ))
printf '  peak_file=%s later_file=%s later_anon=%s\n' "$peak_file" "$last_file" "$last_anon"
cleanup_exp 04

printf '[5/8] memory.events and restart\n'
apply_exp 05 05-memory-events
wait_ready exp5-memory-events
"$ROOT/scripts/snapshot-memory-events.sh" exp5-memory-events >/dev/null
wait_restart exp5-memory-events
reason="$(k get pod exp5-memory-events -o jsonpath='{.status.containerStatuses[0].lastState.terminated.reason}')"
[[ "$reason" == "OOMKilled" ]]
printf '  previous reason=%s restart observed\n' "$reason"
cleanup_exp 05

printf '[6/8] deterministic OOMKilled + 137\n'
apply_exp 06 06-oom-kill
k rollout status deployment/exp6-oom-kill --timeout=60s >/dev/null
pod="$(k get pod -l app=exp6-oom-kill -o jsonpath='{.items[0].metadata.name}')"
wait_restart "$pod"
reason="$(k get pod "$pod" -o jsonpath='{.status.containerStatuses[0].lastState.terminated.reason}')"
exit_code="$(k get pod "$pod" -o jsonpath='{.status.containerStatuses[0].lastState.terminated.exitCode}')"
[[ "$reason" == "OOMKilled" && "$exit_code" == "137" ]]
printf '  pod=%s reason=%s exit=%s\n' "$pod" "$reason" "$exit_code"
cleanup_exp 06

printf '[7/8] multiple processes in one cgroup\n'
apply_exp 07 07-multiple-processes
wait_ready exp7-multiple-processes
oom_group="$(cg_file exp7-multiple-processes memory.oom.group)"
[[ "$oom_group" == "0" ]]
for _ in $(seq 1 60); do
  if k logs exp7-multiple-processes 2>/dev/null | grep -q 'was killed by signal'; then break; fi
  sleep 1
done
k logs exp7-multiple-processes | grep -q 'was killed by signal'
events="$(cg_file exp7-multiple-processes memory.events)"
event_max="$(awk '$1=="max" {print $2}' <<<"$events")"
event_oom="$(awk '$1=="oom" {print $2}' <<<"$events")"
event_kill="$(awk '$1=="oom_kill" {print $2}' <<<"$events")"
(( event_max > 0 && event_oom > 0 && event_kill > 0 ))
phase="$(k get pod exp7-multiple-processes -o jsonpath='{.status.phase}')"
restarts="$(k get pod exp7-multiple-processes -o jsonpath='{.status.containerStatuses[0].restartCount}')"
[[ "$phase" == "Running" && "$restarts" == "0" ]]
printf '  memory.oom.group=%s events(max/oom/oom_kill)=%s/%s/%s; child killed; parent/container phase=%s restarts=%s\n' "$oom_group" "$event_max" "$event_oom" "$event_kill" "$phase" "$restarts"
cleanup_exp 07

printf '[8/8] QoS classes\n'
apply_exp 08 08-qos
for pod in exp8-guaranteed exp8-burstable exp8-besteffort; do wait_ready "$pod"; done
guaranteed="$(k get pod exp8-guaranteed -o jsonpath='{.status.qosClass}')"
burstable="$(k get pod exp8-burstable -o jsonpath='{.status.qosClass}')"
besteffort="$(k get pod exp8-besteffort -o jsonpath='{.status.qosClass}')"
[[ "$guaranteed" == "Guaranteed" && "$burstable" == "Burstable" && "$besteffort" == "BestEffort" ]]
printf '  %s / %s / %s\n' "$guaranteed" "$burstable" "$besteffort"
cleanup_exp 08

printf 'All safe experiments passed. Experiment 9 was not run.\n'
