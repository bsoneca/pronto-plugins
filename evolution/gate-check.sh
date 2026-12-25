#!/bin/bash
# Offline: a cache hit must still reject changed files before tool setup or admission.
set -euo pipefail
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
source evolution/gate-lib.sh
source evolution/graphs.sh
mkdir -p "$tmp/evolution/cases"
cp evolution/{gate,gate-lib,materialize,prepare,graphs}.sh "$tmp/evolution/"
cp evolution/bonk-mktemp.sh "$tmp/evolution/"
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
  run_slot /bin/bash -c 'trap "echo stopped >> order; exit 0" TERM; printf partial > gate.log; echo ready > ready; while :; do sleep 0.1; done'
) &
controller=$!
read -r _ < ready
kill -TERM "$controller"
status=0
wait "$controller" || status=$?
[[ $status == 143 ]] || exit 1
diff -u <(printf 'stopped\ncleanup\n') order
diff -u <(echo partial) terminal

# The setup shell has a pipeline below it. Neither stage may outlive cancellation.
(
  run_setup /bin/bash -c 'sleep 60 | cat & echo $! > ready; wait'
) &
controller=$!
read -r descendant < ready
SECONDS=0
kill -TERM "$controller"
status=0
wait "$controller" || status=$?
[[ $status == 143 && $SECONDS -lt 30 ]] || exit 1
if kill -0 "$descendant" 2>/dev/null; then echo 'pipeline survived cancellation' >&2; exit 1; fi

# An uncooperative bootstrap must be killed after the grace period.
(
  run_setup /bin/bash -c 'trap "" TERM; echo ready > ready; exec sleep 60'
) &
controller=$!
read -r _ < ready
SECONDS=0
kill -TERM "$controller"
status=0
wait "$controller" || status=$?
[[ $status == 143 && $SECONDS -lt 30 ]] || exit 1

# Deliver TERM exactly between spawn and PID assignment, without a timing race.
status=0
(
  set -T
  trap 'if [[ $BASH_COMMAND == "slot_pid=\$!" ]]; then trap - DEBUG; cancel_slot 143; fi' DEBUG
  run_slot /bin/sleep 1
) || status=$?
[[ $status == 143 ]] || exit 1

# A private scheduler double exercises both claims through the real controller.
mkdir -p fixture/app pool
cat > fixture/app/saytw <<'APP'
#!/bin/bash
set -eu
[[ $(ps -o pgid= -p "$$" | tr -d ' ') == "$$" ]] || exit 1
bin=$HOME/.local/share/mise/installs/github-denoland-deno/2.9.7
mkdir -p "$bin" "$HOME/.cache/sayt" "$HOME"/Library/Caches/{sayt,cue,deno}
cp scheduler "$bin/deno"
APP
cat > fixture/app/scheduler <<'SLOT'
#!/bin/bash
set -eu
pool=$(dirname "${PRONTO_CUE_MEM_FILE:?}")
[[ -f $pool/limit ]] || exit 2
case $HOME in
  */setup) echo setup >> "$pool/claims"; exit 0 ;;
esac
echo gate >> "$pool/claims"
root=${HOME%/scheduler}/work
touch "$root/home/admitted"
mkdir -p "$HOME/.cache/pronto/slot-mem"
read -r gb status < "$pool/result"
echo "$gb stub native gate" > "$HOME/.cache/pronto/slot-mem/sample"
echo 'waiting for the queue' >&2
echo '✓ test scheduler-must-not-count'
while [[ $1 != gtimeout ]]; do shift; done
shift 4
# Run the real capture wrapper with a stand-in for the sandbox command.
"${@:1:7}" /bin/bash -c '[[ -p /dev/fd/1 && -p /dev/fd/2 ]] || exit 3; printf "✓ test first\nunterminated"; exit "$1"' stub "$status"
SLOT
chmod +x fixture/app/{saytw,scheduler}
git -C fixture init -q --template=
git -C fixture add app
tree=$(git -C fixture write-tree)
cat > evolution/materialize.sh <<'FETCH'
set -eu
[[ $(ps -o pgid= -p "$$" | tr -d ' ') == "$$" ]] || exit 1
mkdir "$2/source" "$2/runtime"
cp -R fixture/app "$2/source/"
printf runtime > "$2/runtime/file"
FETCH
jq --arg tree "$tree" '.tree=$tree | .app="app" | .rules={test:["first"]}' evolution/cases/bonk.json > evolution/cases/stub.json
touch evolution/cases/stub{,-runtime}.lock pool/limit
bundle=$tmp/Library/Caches/pronto-evolution/$(cache_key evolution/cases/stub.json)
trial() {
  echo "$1 $2" > pool/result
  local rc=0
  env -i HOME="$tmp" PRONTO_CUE_MEM_FILE="$tmp/pool/limit" PATH=/usr/bin:/bin:/opt/homebrew/bin /bin/bash evolution/gate.sh stub >log 2>&1 || rc=$?
  [[ $rc == "$2" ]] || { cat log; exit 1; }
  grep -qx 'waiting for the queue' log
  grep -qx unterminated log
  grep -q "^gate: .*\"to\":\"$3\"" log
  grep -q "^$4 " "$bundle/peak"
}
trial 13 0 passed 13
trial 16 124 refused 16
trial 11 1 refused 16
diff -u <(printf 'setup\ngate\ngate\ngate\n') pool/claims
