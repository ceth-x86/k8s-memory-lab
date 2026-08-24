#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$ROOT/scripts/common.sh"

"$ROOT/scripts/prerequisites.sh"
"$ROOT/scripts/exp9-budget.sh"
printf '\nCreating isolated cluster k8s-memory-pressure. It intentionally reports MemoryPressure and may evict ordinary Pods in that cluster.\n'
kind create cluster --name k8s-memory-pressure --config "$ROOT/kind/pressure-cluster.yaml" --wait 120s
kind load docker-image "$LAB_IMAGE" --name k8s-memory-pressure
kubectl --context kind-k8s-memory-pressure apply -f "$ROOT/manifests/namespace.yaml"
kubectl --context kind-k8s-memory-pressure apply -f "$ROOT/manifests/09-node-pressure/pod.yaml"
