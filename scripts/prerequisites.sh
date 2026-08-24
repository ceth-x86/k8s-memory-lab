#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/common.sh"

need docker
need kind
need kubectl
need go

if ! docker info >/dev/null 2>&1; then
  die "docker info failed. Start Docker Desktop (or the selected Docker-compatible Linux VM) and verify the active docker context."
fi

cgroup_version="$(docker info --format '{{.CgroupVersion}}')"
[[ "$cgroup_version" == "2" ]] || die "Docker reports cgroup version '$cgroup_version'; this lab requires cgroup v2."

docker_memory="$(docker info --format '{{.MemTotal}}')"
minimum_memory=$((4 * 1024 * 1024 * 1024))
if (( docker_memory < minimum_memory )); then
  die "The Docker Linux VM exposes only $((docker_memory / 1024 / 1024)) MiB. Allocate at least 4 GiB manually; this script will not change global settings."
fi

operating_system="$(docker info --format '{{.OperatingSystem}}')"
docker_context="$(docker context show)"
if [[ "$operating_system" != *"Docker Desktop"* ]]; then
  printf 'WARNING: active context %s reports %s, not Docker Desktop. Linux/cgroup experiments can still work, but results are for this VM implementation.\n' "$docker_context" "$operating_system" >&2
fi

printf 'Docker:       %s (server %s, context %s)\n' "$(docker version --format '{{.Client.Version}}')" "$(docker version --format '{{.Server.Version}}')" "$docker_context"
printf 'Docker VM:    %s, %s MiB, cgroup v%s\n' "$operating_system" "$((docker_memory / 1024 / 1024))" "$cgroup_version"
printf 'kind:         %s\n' "$(kind version)"
kubectl_version="$(kubectl version --client -o yaml | awk '$1 == "gitVersion:" {print $2; exit}')"
printf 'kubectl:      %s\n' "$kubectl_version"
printf 'Go:           %s\n' "$(go version)"
