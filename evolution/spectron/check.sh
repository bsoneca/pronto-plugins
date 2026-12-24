#!/bin/bash
# One complete invocation per log. Spectron checks moves, not log completeness.
set -euo pipefail
dir=$(cd "$(dirname "$0")" && pwd)
machine=gate
flow=$dir/gate.json
if [[ ${1:-} == --academy ]]; then
  shift
  machine=academy
  flow=$dir/academy/academy.json
fi
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
spectron spec "$flow" --out "$tmp/spec.txt"
for log in "$@"; do
  sed -n "s/^$machine: \\({.*}\\)$/\\1/p" "$log" > "$tmp/rows"
  jq -se 'first.from == "empty" and (last.to == "passed" or last.to == "refused")' "$tmp/rows" >/dev/null
  { printf '{"covers":{"%s":"all"}}\n' "$machine"; cat "$tmp/rows"; } > "$tmp/trace.jsonl"
  spectron trace "$tmp/trace.jsonl" --spec "$flow" --strict --out "$tmp/trace.txt"
done
