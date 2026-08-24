#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$ROOT/scripts/common.sh"

[[ $# -ge 1 && $# -le 2 ]] || die "usage: $0 POD [CONTAINER]"
pod="$1"
container="$(container_arg "$pod" "${2:-}")"
interval="${INTERVAL:-1}"
count="${COUNT:-0}"
iteration=0

while :; do
  iteration=$((iteration + 1))
  printf '\033[2J\033[H'
  printf '%s pod=%s container=%s sample=%d\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$pod" "$container" "$iteration"
  k exec "$pod" -c "$container" -- sh -c '
    rel=$(awk -F: '\''$1 == "0" {print $3}'\'' /proc/1/cgroup)
    base="/sys/fs/cgroup${rel}"
    printf "cgroup=%s\n" "$base"
    for f in memory.current memory.max memory.low memory.high memory.min memory.swap.current memory.swap.max memory.oom.group; do
      if [ -r "$base/$f" ]; then printf "%s: %s\n" "$f" "$(cat "$base/$f")"; fi
    done
    printf "\nmemory.stat (selected):\n"
    awk '\''$1 ~ /^(anon|file|kernel|kernel_stack|pagetables|sock|inactive_anon|active_anon|inactive_file|active_file|workingset_refault_file|pgscan|pgsteal)$/ {printf "  %s: %s\n", $1, $2}'\'' "$base/memory.stat"
    for events in memory.events memory.events.local; do
      if [ -r "$base/$events" ]; then
        printf "\n%s:\n" "$events"
        sed '\''s/^/  /'\'' "$base/$events"
      fi
    done
  ' || printf 'Container is unavailable (it may be restarting).\n'
  if (( count > 0 && iteration >= count )); then
    break
  fi
  sleep "$interval"
done
