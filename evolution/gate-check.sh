#!/bin/bash
# Offline: a cache hit must still reject changed files before tool setup or admission.
set -euo pipefail
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
source evolution/gate-lib.sh
source evolution/graphs.sh
mkdir -p "$tmp/evolution/cases"
cp evolution/{gate,gate-lib,materialize,prepare,graphs}.sh "$tmp/evolution/"
cp evolution/cases/bonk*.lock "$tmp/evolution/cases/"
# A single tracked file and a single runtime file give independent good pins.
git -C "$tmp" init -q --template=
blob=$(printf source | git -C "$tmp" hash-object --stdin)
tree=$(printf '100644 blob %s\tfile\n' "$blob" | git -C "$tmp" mktree --missing)
digest=$(printf runtime | shasum -a 256 | cut -d' ' -f1)
files=$(printf '%s  ./file\n' "$digest" | shasum -a 256 | cut -d' ' -f1)
jq --arg tree "$tree" --arg files "$files" '.tree=$tree | .pglite.files=$files' evolution/cases/bonk.json > "$tmp/evolution/cases/bonk.json"
cd "$tmp"
key=$(cache_key evolution/cases/bonk.json)
bundle=$tmp/Library/Caches/pronto-evolution/$key
mkdir -p "$bundle/source" "$bundle/runtime"
printf source > "$bundle/source/file"
printf runtime > "$bundle/runtime/file"
refuse() {
  if env -i HOME="$tmp" PATH=/usr/bin:/bin:/opt/homebrew/bin /bin/bash evolution/gate.sh bonk 2> "$tmp/log"; then
    echo 'accepted a corrupt cache' >&2
    exit 1
  fi
  grep -q '"event":"hit"' "$tmp/log"
  grep -q "\"to\":\"refused\".*\"source\":$1,\"runtime\":$2" "$tmp/log"
}
touch "$bundle/source/unexpected"
refuse false true
rm "$bundle/source/unexpected"
ln -s /dev/null "$bundle/runtime/link"
refuse true false

echo '{"rules":{"test":["first","last","builtin"]}}' > case.json
printf '%s\n' '✓ test first' '✓ test last' '/./test.nu' 'bayt:test:default bayt fingerprint' > complete
check_rules case.json complete .
for n in 0 1 2 3 4; do
  if [[ $n == 0 ]]; then : > partial; else sed "${n}d" complete > partial; fi
  if check_rules case.json partial . >/dev/null; then echo "accepted incomplete report $n" >&2; exit 1; fi
done

echo '{"rules":{}}' > empty.json
: > empty.log
if check_rules empty.json empty.log .; then echo 'accepted empty rules' >&2; exit 1; fi
echo '{"specifiers":{"npm:sample@^1":"1.0.0"}}' > pinned
echo '{"specifiers":{"npm:sample@^1":"1.1.0"}}' > resolved
if check_lock pinned resolved 2> drift; then exit 1; fi
grep -q '^-.*npm:sample.*1.0.0' drift
grep -q '^+.*npm:sample.*1.1.0' drift

# A scheduler shutting down slowly must finish before the controller's EXIT trap.
mkfifo ready
(
  exec 3>terminal
  trap 'print_log gate.log; echo cleanup >> order' EXIT
  run_slot /bin/bash -c 'trap "echo stopped >> order; exit 0" TERM; echo partial > gate.log; echo ready > ready; while :; do sleep 0.1; done'
) &
controller=$!
read -r _ < ready
kill -TERM "$controller"
status=0
wait "$controller" || status=$?
[[ $status == 143 ]]
diff -u <(printf 'stopped\ncleanup\n') order
diff -u <(echo partial) terminal
