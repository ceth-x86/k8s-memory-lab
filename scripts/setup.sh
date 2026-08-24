#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$ROOT/scripts/common.sh"

"$ROOT/scripts/prerequisites.sh"

docker build -t "$LAB_IMAGE" "$ROOT/apps/memory-lab"
if ! kind get clusters | grep -Fxq "$LAB_CLUSTER"; then
  kind create cluster --name "$LAB_CLUSTER" --config "$ROOT/kind/cluster.yaml" --wait 120s
fi
kind load docker-image "$LAB_IMAGE" --name "$LAB_CLUSTER"
kubectl --context "$LAB_CONTEXT" apply -f "$ROOT/manifests/namespace.yaml"

node="$(kubectl --context "$LAB_CONTEXT" get nodes -o jsonpath='{.items[0].metadata.name}')"
cgroup_type="$(docker exec "$node" stat -fc %T /sys/fs/cgroup)"
[[ "$cgroup_type" == "cgroup2fs" ]] || die "kind node $node exposes '$cgroup_type', not cgroup2fs"
client_version="$(kubectl version --client -o yaml | awk '$1 == "gitVersion:" {print $2; exit}')"
server_version="$(kubectl --context "$LAB_CONTEXT" get node "$node" -o jsonpath='{.status.nodeInfo.kubeletVersion}')"
client_minor="${client_version#v1.}"
client_minor="${client_minor%%.*}"
server_minor="${server_version#v1.}"
server_minor="${server_minor%%.*}"
skew=$((server_minor - client_minor))
if (( skew < -1 || skew > 1 )); then
  die "kubectl $client_version and Kubernetes $server_version exceed the supported +/-1 minor skew"
fi

printf '\nReady: context=%s node=%s Kubernetes=%s cgroup=%s image=%s\n' "$LAB_CONTEXT" "$node" "$server_version" "$cgroup_type" "$LAB_IMAGE"
printf 'Start with: make exp1\n'
