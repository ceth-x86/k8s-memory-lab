#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
source "$ROOT/scripts/common.sh"

[[ $# -eq 1 ]] || die "usage: $0 POD"
pod="$1"
interval="${INTERVAL:-1}"
count="${COUNT:-0}"
iteration=0

while :; do
  iteration=$((iteration + 1))
  printf '\033[2J\033[H%s pod=%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$pod"
  k get pod "$pod" -o go-template='qos={{.Status.QOSClass}} phase={{.Status.Phase}}{{"\n"}}{{range .Status.ContainerStatuses}}container={{.Name}} ready={{.Ready}} restarts={{.RestartCount}}{{"\n"}}  current: waiting={{if .State.Waiting}}{{.State.Waiting.Reason}}{{else}}-{{end}} running={{if .State.Running}}yes{{else}}no{{end}} terminated={{if .State.Terminated}}{{.State.Terminated.Reason}} exit={{.State.Terminated.ExitCode}}{{else}}-{{end}}{{"\n"}}  previous: {{if .LastTerminationState.Terminated}}reason={{.LastTerminationState.Terminated.Reason}} exit={{.LastTerminationState.Terminated.ExitCode}} signal={{.LastTerminationState.Terminated.Signal}}{{else}}none{{end}}{{"\n"}}{{end}}' 2>/dev/null || printf 'Pod not found.\n'
  if (( count > 0 && iteration >= count )); then
    break
  fi
  sleep "$interval"
done
