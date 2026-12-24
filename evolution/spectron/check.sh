#!/bin/bash
# One complete invocation per log. Spectron checks moves, not log completeness.
set -euo pipefail
flow=$(cd "$(dirname "$0")" && pwd)/gate.json
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
spectron spec "$flow" --out "$tmp/spec.txt"
for log in "$@"; do
  sed -n 's/^gate: \({.*}\)$/\1/p' "$log" > "$tmp/rows"
  jq -se 'first.from == "empty" and (last.to == "passed" or last.to == "refused")' "$tmp/rows" >/dev/null
  { echo '{"covers":{"gate":"all"}}'; cat "$tmp/rows"; } > "$tmp/trace.jsonl"
  spectron trace "$tmp/trace.jsonl" --spec "$flow" --strict --out "$tmp/trace.txt"
done
