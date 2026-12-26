#!/usr/bin/env bash
# Checks the driver's pre-release step (PRONTO-933): bash release-cron/prerelease_test.sh (deno, git; no network). A target's `preRelease` runs right before the release, on the tree the rehearsal
# passed: a non-zero exit, or a check that changed HEAD or the tree, ends the run `preReleaseRefused` with nothing released (the release command is never called) and the failed commit kept in `last`;
# a check that exits 0 is followed by the release; a target with no `preRelease` calls only the release. Run as an app's copy is, in a scratch repository whose origin is a bare clone, with a fresh
# mktemp HOME and RELEASE_ACTIVE, a stub `mise` that answers the app's config, stub commands for the check, the release and what serves, and RELEASE_CRON_NO_BISECT=1: it never reads or writes
# the real state directory (~/.cache/pronto/release-cron), and nothing is released.
set -euo pipefail
unset RELEASE_CRON_PUBLISH RELEASE_CRON_REF RELEASE_CRON_AGAIN PRONTO_REHEARSE_AS GH_TOKEN GITHUB_TOKEN   # nothing ambient: a real publisher, ref, account or token must never reach a case
here=$(cd "$(dirname "$0")" && pwd)
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
"${CUE:-cue}" export "$here/verification.cue" -e verificationCases > "$T/verification.json"
cd "$T"; git init -q -b main repo; cd repo; mkdir -p apps/demo/release-cron apps/demo/tests/scenarios
cp "$here/causes.js" "$here/cron.js" apps/demo/release-cron/
# The script runs as a scratch copy whose latch folder is a path in $T (never /Library/pronto-cd/pause: the result must not depend on whether this machine has it, and nothing in the environment moves the real one).
sed "s|^const latchDir = .*;|const latchDir = \"$T/latch/pause\";|" "$here/release-cron.ts" > apps/demo/release-cron/release-cron.ts
grep -q "^const latchDir = \"$T/latch/pause\";" apps/demo/release-cron/release-cron.ts || { echo "FAIL the scratch copy's latch folder was not replaced" >&2; exit 1; }
printf 'export const hotSql=()=>[];export const touched=()=>[];\n' > apps/demo/tests/scenarios/select.ts
printf 'export const readVerdict=()=>null;\n' > apps/demo/tests/scenarios/verdict.ts
printf '[env]\nX = "1"\n' > apps/demo/.mise.toml; echo one > apps/demo/tracked.txt
git add -A; git -c user.email=t@t -c user.name=t commit -qm x
head=$(git rev-parse HEAD)
git clone -q --bare . "$T/origin.git"; git remote add origin "$T/origin.git"
mkdir -p "$T/bin"
# The stubs: each appends its name to $CALLS. serving prints what the release stub wrote last (the head once released, else an older commit).
cat > "$T/bin/check.sh" <<'EOS'
#!/bin/sh
echo check >> "$CALLS"
echo "${STACK_PRIORITY:-unset}" > "$PRIO"
[ "${CHECK_TOUCH:-}" = 1 ] && echo two >> "$CHECK_DIR/tracked.txt"
[ "${CHECK_BREAK:-}" = 1 ] && echo garbage > "$(git -C "$CHECK_DIR" rev-parse --absolute-git-dir)/index"
[ "${CHECK_COMMIT:-}" = 1 ] && git -C "$CHECK_DIR" -c user.email=t@t -c user.name=t commit -q --allow-empty -m c
exit "${CHECK_EXIT:-0}"
EOS
cat > "$T/bin/release.sh" <<'EOS'
#!/bin/sh
echo release >> "$CALLS"; echo "$HEAD_SHA" > "$SERVED"; exit 0
EOS
cat > "$T/bin/serving.sh" <<'EOS'
#!/bin/sh
cat "$SERVED" 2>/dev/null || echo 0000000000000000000000000000000000000000
EOS
cat > "$T/bin/mark.sh" <<'EOS'
#!/bin/sh
echo mark >> "$CALLS"
[ "$1" = "$HEAD_SHA" ] || exit 2
case "$WRITE" in
  record) echo "$1 $1" > "$SERVED" ;;
  race) echo "other $1" > "$SERVED" ;;
  fail) exit 1 ;;
  noop) exit 0 ;;
esac
EOS
# `mise exec -- cue export ...` answers the app's config; any other call is no help.
cat > "$T/bin/mise" <<'EOS'
#!/bin/sh
case "$*" in *"cue export"*) cat "$CONFIG" ;; *) exit 1 ;; esac
EOS
chmod +x "$T/bin/"*
fail() { echo "FAIL $1" >&2; exit 1; }
pass=0; n=0
# case <name> <preRelease JSON or ""> <CHECK_EXIT> <CHECK_TOUCH> <expected calls> <expected cause: a key or "">
runcase() {
  n=$((n + 1)); local name=$1 pre=$2 want=$4 cause=$5
  export HOME=$T/home$n RELEASE_ACTIVE=$T/active$n CALLS=$T/calls$n PRIO=$T/prio$n SERVED=$T/served$n CONFIG=$T/config$n HEAD_SHA=$head CHECK_EXIT=$3 CHECK_TOUCH=${6:-0} CHECK_COMMIT=${7:-0} CHECK_BREAK=${8:-0}
  export CHECK_DIR=$HOME/pronto-release-cron/demo/wt/apps/demo
  mkdir -p "$HOME"; : > "$CALLS"
  local prejson=""; [ -n "$pre" ] && prejson=", \"preRelease\": $pre"
  cat > "$CONFIG" <<EOJ
{"cron": {"steps": {"prepare":"prepare","slot":"slot","rehearse":"rehearse","android":"android","preview":"preview","beside":"rehearse+preview","preRelease":"pre-release","release":"release","confirm":"confirm","error":"error"},
 "scheduler": {"kind": "launchd"}, "target": {"kind": "command", "release": ["$T/bin/release.sh"], "serving": ["$T/bin/serving.sh"], "servingAfterRelease": false, "origin": "https://x.example"$prejson},
 "rehearsal": {"command": null, "slot": false, "holder": "x"}, "notify": {"kind": "none"}, "hooks": [], "flagsReleased": null, "gap": 60, "poll": 10, "watch": [], "ready": [], "holder": "x", "bisect": {"command": "x"}, "probes": {}}}
EOJ
  local out=$T/out$n code=0
  (cd apps/demo && env PATH="$T/bin:$PATH" RELEASE_CRON_NO_BISECT=1 RELEASE_CRON_NOW=1 perl -e 'alarm shift; exec @ARGV' 120 deno run -A release-cron/release-cron.ts demo run > "$out" 2>&1) || code=$?
  local state=$HOME/.cache/pronto/release-cron/demo
  [ "$(tr '\n' ' ' < "$CALLS" | sed 's/ $//')" = "$want" ] || { cat "$out" >&2; fail "$name: the calls were '$(tr '\n' ' ' < "$CALLS")', not '$want'"; }
  if [ -n "$cause" ]; then
    [ "$code" -eq 1 ] || { cat "$out" >&2; fail "$name: the run must exit 1, not $code"; }
    grep -q "\"cause\":\"$cause\"" "$state/runs.jsonl" || { cat "$state/runs.jsonl" "$out" >&2; fail "$name: the run records the cause $cause"; }
    grep -q '"outcome":"failed"' "$state/runs.jsonl" || fail "$name: the run failed"
    [ "$(awk '{print $3, $4}' "$state/last")" = "$head $head" ] || fail "$name: last keeps the failed commit ($(cat "$state/last"))"
  else
    [ "$code" -eq 0 ] || { cat "$out" >&2; fail "$name: the run must exit 0, not $code"; }
    grep -q '"outcome":"released"' "$state/runs.jsonl" || { cat "$state/runs.jsonl" "$out" >&2; fail "$name: the run is released"; }
  fi
  # The check, when it ran, was given the release's priority.
  if [ -n "$pre" ]; then [ "$(cat "$PRIO")" = release ] || fail "$name: the check runs with STACK_PRIORITY=release (got $(cat "$PRIO"))"; fi
  pass=$((pass + 1))
}
runcase "a check that exits 3"        '["'"$T"'/bin/check.sh"]' 3 "check" "preReleaseRefused"
runcase "a check that exits 1"        '["'"$T"'/bin/check.sh"]' 1 "check" "preReleaseRefused"
runcase "a check that edits the tree" '["'"$T"'/bin/check.sh"]' 0 "check" "preReleaseRefused" 1
runcase "a check that commits"        '["'"$T"'/bin/check.sh"]' 0 "check" "preReleaseRefused" 0 1
runcase "a check that breaks the index" '["'"$T"'/bin/check.sh"]' 0 "check" "preReleaseRefused" 0 0 1
runcase "a check that exits 0"        '["'"$T"'/bin/check.sh"]' 0 "check release" ""
runcase "no preRelease"               ''                         0 "release" ""
# Reuse the last case's scratch configuration, with a fresh state directory per run.
base=$CONFIG
while IFS= read -r row; do
  n=$((n + 1))
  export HOME=$T/home$n CALLS=$T/calls$n SERVED=$T/served$n CONFIG=$T/config$n
  mkdir -p "$HOME"; : > "$CALLS"
  name=$(jq -r .key <<< "$row")
  WRITE=$(jq -r .value.write <<< "$row"); export WRITE
  case $(jq -r .value.initial <<< "$row") in
    serving) echo "$head" > "$SERVED" ;;
    verified) echo "$head $head" > "$SERVED" ;;
  esac
  jq --argjson row "$row" --arg mark "$T/bin/mark.sh" '.cron.target += {origin:"data:text/plain,", markVerified:[$mark]} | .cron.probes=$row.value.probes' "$base" > "$CONFIG"
  code=0
  (cd apps/demo && env PATH="$T/bin:$PATH" RELEASE_CRON_NO_BISECT=1 RELEASE_CRON_NOW=1 perl -e 'alarm shift; exec @ARGV' 30 deno run -A release-cron/release-cron.ts demo run > "$T/out$n" 2>&1) || code=$?
  calls=$(paste -sd ' ' "$CALLS")
  if [ "$code" != "$(jq -r .value.code <<< "$row")" ] || [ "$calls" != "$(jq -r .value.calls <<< "$row")" ]; then
    cat "$T/out$n" >&2; fail "$name: exit $code, calls '$calls'"
  fi
  pass=$((pass + 1))
done < <(jq -c 'to_entries[]' "$T/verification.json")
echo "prerelease_test.sh: $pass passed"
