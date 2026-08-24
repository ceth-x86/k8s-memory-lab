#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$ROOT/scripts/common.sh"

[[ $# -ge 1 && $# -le 2 ]] || die "usage: $0 POD [CONTAINER]"
pod="$1"
container="$(container_arg "$pod" "${2:-}")"

node="$(k get pod "$pod" -o jsonpath='{.spec.nodeName}')"
pod_uid="$(k get pod "$pod" -o jsonpath='{.metadata.uid}')"
container_runtime_id="$(k get pod "$pod" -o jsonpath="{.status.containerStatuses[?(@.name=='$container')].containerID}")"
container_id="${container_runtime_id#*://}"

printf 'Layer 1 — macOS host\n'
printf '  No Linux /sys/fs/cgroup exists here; Docker commands cross into the Linux VM.\n\n'
printf 'Layer 2 — Docker Linux VM / kind node container\n'
printf '  node container: %s\n' "$node"
printf '  cgroup fs type: %s\n\n' "$(docker exec "$node" stat -fc %T /sys/fs/cgroup)"
printf 'Layer 3 — Kubernetes Pod/container identity\n'
printf '  namespace: %s\n  pod: %s\n  pod UID: %s\n  container: %s\n  runtime ID: %s\n\n' "$LAB_NAMESPACE" "$pod" "$pod_uid" "$container" "$container_runtime_id"

printf 'Layer 4 — view from PID 1 inside the container cgroup namespace\n'
k exec "$pod" -c "$container" -- sh -c '
  printf "  PID: "; printf "1\n"
  printf "  /proc/1/cgroup: "; cat /proc/1/cgroup
  rel=$(awk -F: '\''$1 == "0" {print $3}'\'' /proc/1/cgroup)
  base="/sys/fs/cgroup${rel}"
  printf "  cgroup mount: "; stat -fc %T /sys/fs/cgroup
  printf "  resolved in-container path: %s\n" "$base"
  if [ -r "$base/memory.current" ]; then
    printf "  verified: %s/memory.current is readable\n" "$base"
  else
    printf "  ERROR: %s/memory.current is not readable\n" "$base" >&2
    exit 1
  fi
'

if [[ -z "$container_id" ]]; then
  printf '\nThe runtime container ID is not available yet; wait for Running state and retry.\n'
  exit 0
fi

runtime_pid="$(docker exec "$node" crictl inspect --output go-template --template '{{.info.pid}}' "$container_id" 2>/dev/null || true)"
if [[ ! "$runtime_pid" =~ ^[0-9]+$ ]]; then
  printf '\nNode-side runtime PID could not be resolved with this crictl version. The verified in-container path above remains usable.\n'
  exit 0
fi
node_cgroup="$(docker exec "$node" sh -c "awk -F: '\$1 == \"0\" {print \$3}' /proc/$runtime_pid/cgroup")"
printf '\nNode-side view (same process, outside its cgroup namespace)\n'
printf '  runtime PID visible in node: %s\n' "$runtime_pid"
printf '  /proc/%s/cgroup unified path: %s\n' "$runtime_pid" "$node_cgroup"
printf '  node path: /sys/fs/cgroup%s\n' "$node_cgroup"
if docker exec "$node" test -r "/sys/fs/cgroup${node_cgroup}/memory.current"; then
  printf '  verified: node-side memory.current is readable\n'
else
  printf '  NOTE: the node cgroup namespace does not expose that absolute path; use the container-side verified view.\n'
fi
