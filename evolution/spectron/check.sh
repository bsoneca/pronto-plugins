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
elif [[ ${1:-} == --experiment ]]; then
  shift
  machine=experiment
  flow=$dir/experiment/experiment.json
elif [[ ${1:-} == --audit ]]; then
  shift
  machine=audit
  flow=$dir/audit/audit.json
fi
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
spectron spec "$flow" --out "$tmp/spec.txt"
for log in "$@"; do
  sed -n "s/^$machine: \\({.*}\\)$/\\1/p" "$log" > "$tmp/rows"
  if [[ $machine == audit ]]; then
    # Openings are keyed by defect family and checked together, so a second
    # opening of one family is a violation. A refusal spends nothing.
    test -s "$tmp/rows"
    jq -c 'select(.to == "retired")' "$tmp/rows" > "$tmp/retired"
    if [[ -s $tmp/retired ]]; then
      { printf '{"covers":{"audit":"all"}}\n'; cat "$tmp/retired"; } > "$tmp/trace.jsonl"
      spectron trace "$tmp/trace.jsonl" --spec "$flow" --strict --out "$tmp/trace.txt"
    fi
    jq -c 'select(.to != "retired")' "$tmp/rows" | while IFS= read -r row; do
      printf '{"covers":{"audit":"all"}}\n%s\n' "$row" > "$tmp/trace.jsonl"
      spectron trace "$tmp/trace.jsonl" --spec "$flow" --strict --out "$tmp/trace.txt"
    done
    continue
  fi
  if [[ $machine == experiment ]]; then
    test -s "$tmp/rows"
    while IFS= read -r row; do
      printf '{"covers":{"%s":"all"}}\n%s\n' "$machine" "$row" > "$tmp/trace.jsonl"
      spectron trace "$tmp/trace.jsonl" --spec "$flow" --strict --out "$tmp/trace.txt"
    done < "$tmp/rows"
    continue
  fi
  jq -se 'first.from == "empty" and (last.to == "passed" or last.to == "refused")' "$tmp/rows" >/dev/null
  { printf '{"covers":{"%s":"all"}}\n' "$machine"; cat "$tmp/rows"; } > "$tmp/trace.jsonl"
  spectron trace "$tmp/trace.jsonl" --spec "$flow" --strict --out "$tmp/trace.txt"
done
