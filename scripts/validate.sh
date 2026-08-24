#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export GOCACHE="${GOCACHE:-$ROOT/.cache/go-build}"
mkdir -p "$GOCACHE"
cd "$ROOT/apps/memory-lab"
go test ./...
go vet ./...

cd "$ROOT"
while IFS= read -r file; do
  ruby -e 'require "yaml"; YAML.load_stream(File.read(ARGV.fetch(0)))' "$file"
  printf 'yaml:  %s\n' "${file#"$ROOT/"}"
done < <(find "$ROOT/manifests" -name '*.yaml' -type f | sort)

if kubectl --context kind-k8s-memory-lab get --raw=/version >/dev/null 2>&1; then
  while IFS= read -r file; do
    kubectl --context kind-k8s-memory-lab apply --dry-run=client --validate=true -f "$file" >/dev/null
    printf 'kube:  %s\n' "${file#"$ROOT/"}"
  done < <(find "$ROOT/manifests" -name '*.yaml' -type f | sort)
else
  printf 'NOTE: kind-k8s-memory-lab API is unavailable; Kubernetes schema validation will run after cluster creation.\n'
fi
