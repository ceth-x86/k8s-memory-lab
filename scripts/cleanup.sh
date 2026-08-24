#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$ROOT/scripts/common.sh"

if kind get clusters 2>/dev/null | grep -Fxq "$LAB_CLUSTER"; then
  kind delete cluster --name "$LAB_CLUSTER"
fi
if kind get clusters 2>/dev/null | grep -Fxq "k8s-memory-pressure"; then
  kind delete cluster --name k8s-memory-pressure
fi
find "$ROOT/artifacts" -type f -delete 2>/dev/null || true
rm -rf "$ROOT/.cache"
printf 'Removed kind lab clusters and generated artifacts. The local image %s was retained.\n' "$LAB_IMAGE"
