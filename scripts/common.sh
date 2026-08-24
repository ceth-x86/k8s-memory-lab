#!/usr/bin/env bash
set -euo pipefail

LAB_CLUSTER="${LAB_CLUSTER:-k8s-memory-lab}"
LAB_CONTEXT="${LAB_CONTEXT:-kind-${LAB_CLUSTER}}"
LAB_NAMESPACE="${LAB_NAMESPACE:-k8s-memory-lab}"
LAB_IMAGE="${LAB_IMAGE:-memory-lab:dev}"

die() {
  printf 'ERROR: %s\n' "$*" >&2
  exit 1
}

need() {
  command -v "$1" >/dev/null 2>&1 || die "$1 is required but was not found in PATH"
}

k() {
  kubectl --context "$LAB_CONTEXT" --namespace "$LAB_NAMESPACE" "$@"
}

first_container() {
  k get pod "$1" -o jsonpath='{.spec.containers[0].name}'
}

container_arg() {
  local pod="$1"
  local container="${2:-}"
  if [[ -z "$container" ]]; then
    container="$(first_container "$pod")"
  fi
  printf '%s' "$container"
}
