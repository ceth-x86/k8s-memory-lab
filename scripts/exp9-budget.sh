#!/usr/bin/env bash
set -euo pipefail

docker_bytes="$(docker info --format '{{.MemTotal}}')"
docker_mib=$((docker_bytes / 1024 / 1024))
safety_mib=$((docker_mib * 75 / 100))
lab_mib=$((docker_mib / 8))
if (( lab_mib > 768 )); then lab_mib=768; fi

printf 'Docker VM total:              %d MiB\n' "$docker_mib"
printf 'Keep untouched safety margin: at least %d MiB (75%%)\n' "$safety_mib"
printf 'Conservative pressure load:   at most %d MiB\n' "$lab_mib"
printf '\nThis lab does not allocate that load automatically. Experiment 9 uses an intentionally high kubelet soft-eviction threshold instead.\n'
