#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$ROOT/scripts/common.sh"

[[ $# -ge 1 && $# -le 2 ]] || die "usage: $0 POD [CONTAINER]"
pod="$1"
container="$(container_arg "$pod" "${2:-}")"
stamp="$(date -u +%Y%m%dT%H%M%SZ)"
out="$ROOT/artifacts/${pod}-${stamp}.memory.events"

k exec "$pod" -c "$container" -- sh -c '
  rel=$(awk -F: '\''$1 == "0" {print $3}'\'' /proc/1/cgroup)
  base="/sys/fs/cgroup${rel}"
  printf "container_cgroup=%s\n" "$base"
  cat "$base/memory.events"
  if [ -r "$base/memory.events.local" ]; then
    printf "memory.events.local:\n"
    cat "$base/memory.events.local"
  fi
' | tee "$out"
printf 'Saved %s\n' "$out"
