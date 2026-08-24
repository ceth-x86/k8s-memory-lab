#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$ROOT/scripts/common.sh"

"$ROOT/scripts/prerequisites.sh"
printf '\nkind clusters:\n'
kind get clusters || true
if kubectl config get-contexts "$LAB_CONTEXT" >/dev/null 2>&1; then
  printf '\nKubernetes:\n'
  kubectl --context "$LAB_CONTEXT" version -o yaml | sed -n '1,40p'
  kubectl --context "$LAB_CONTEXT" get nodes -o wide
  kubectl --context "$LAB_CONTEXT" --namespace "$LAB_NAMESPACE" get pods -o wide 2>/dev/null || true
fi
