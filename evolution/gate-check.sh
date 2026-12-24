#!/bin/bash
# Offline: a cache hit must still reject changed files before tool setup or admission.
set -euo pipefail
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
key=$(cat evolution/cases/bonk.json evolution/{materialize,prepare}.sh | shasum -a 256 | cut -d' ' -f1)
bundle=$tmp/Library/Caches/pronto-evolution/$key
mkdir -p "$bundle/source" "$bundle/runtime"
echo changed > "$bundle/source/unexpected"
ln -s /dev/null "$bundle/runtime/link"
if env -i HOME="$tmp" PATH=/usr/bin:/bin:/opt/homebrew/bin /bin/bash evolution/gate.sh bonk 2> "$tmp/log"; then
  echo 'accepted a corrupt cache' >&2
  exit 1
fi
grep -q '"event":"hit"' "$tmp/log"
grep -q '"to":"refused".*"source":false,"runtime":false' "$tmp/log"
