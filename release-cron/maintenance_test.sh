#!/usr/bin/env bash
# Checks the target's `maintenanceExit`: bash release-cron/maintenance_test.sh (deno, git; no network). A release that ends with the exit the target names is live with its maintenance failed: the run goes on to
# confirm, ends `released` and says so (log line, record, notes); any other exit, that status from a target that names none, or a failed confirm, fails the run as before. Run as prerelease_test.sh is: a scratch
# repository, stubs for the release and what serves, a fresh HOME, RELEASE_CRON_NO_BISECT=1; nothing is released.
set -euo pipefail
unset RELEASE_CRON_PUBLISH RELEASE_CRON_REF RELEASE_CRON_AGAIN PRONTO_REHEARSE_AS GH_TOKEN GITHUB_TOKEN   # nothing ambient: a real publisher, ref, account or token must never reach a case
here=$(cd "$(dirname "$0")" && pwd)
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
cd "$T"; git init -q -b main repo; cd repo; mkdir -p apps/demo/release-cron apps/demo/tests/scenarios
cp "$here/causes.js" "$here/cron.js" apps/demo/release-cron/
# The script runs as a scratch copy whose latch folder is a path in $T (never /Library/pronto-cd/pause: the result must not depend on whether this machine has it, and nothing in the environment moves the real one).
sed "s|^const latchDir = \"/Library/pronto-cd/pause\";|const latchDir = \"$T/latch/pause\";|" "$here/release-cron.ts" > apps/demo/release-cron/release-cron.ts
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
echo release >> "$CALLS"; echo "$HEAD_SHA" > "$SERVED"; exit "${REL_EXIT:-0}"
EOS
cat > "$T/bin/serving.sh" <<'EOS'
#!/bin/sh
cat "$SERVED" 2>/dev/null || echo 0000000000000000000000000000000000000000
EOS
# `mise exec -- cue export ...` answers the app's config; any other call is no help.
cat > "$T/bin/mise" <<'EOS'
#!/bin/sh
case "$*" in *"cue export"*) cat "$CONFIG" ;; *) exit 1 ;; esac
EOS
chmod +x "$T/bin/"*
fail() { echo "FAIL $1" >&2; exit 1; }
pass=0; n=0
# case <name> <maintenanceExit JSON or ""> <the release stub's exit> <expected outcome: released|failed> <must be in the log line or "">
runcase() {
  n=$((n + 1)); local name=$1 maint=$2 outcome=$4 says=$5
  export HOME=$T/home$n RELEASE_ACTIVE=$T/active$n CALLS=$T/calls$n PRIO=$T/prio$n SERVED=$T/served$n CONFIG=$T/config$n HEAD_SHA=$head REL_EXIT=$3
  mkdir -p "$HOME"; : > "$CALLS"
  local prejson=""; [ -n "$maint" ] && prejson=", \"maintenanceExit\": $maint"
  cat > "$CONFIG" <<EOJ
{"cron": {"steps": {"prepare":"prepare","slot":"slot","rehearse":"rehearse","android":"android","preview":"preview","beside":"rehearse+preview","preRelease":"pre-release","release":"release","confirm":"confirm","error":"error"},
 "scheduler": {"kind": "launchd"}, "target": {"kind": "command", "release": ["$T/bin/release.sh"], "serving": ["$T/bin/serving.sh"], "servingAfterRelease": false, "origin": "https://x.example"$prejson},
 "rehearsal": {"command": null, "slot": false, "holder": "x"}, "notify": {"kind": "none"}, "hooks": [], "flagsReleased": null, "gap": 60, "poll": 10, "watch": [], "ready": [], "holder": "x", "bisect": {"command": "x"}, "probes": {}}}
EOJ
  local out=$T/out$n code=0
  (cd apps/demo && env PATH="$T/bin:$PATH" RELEASE_CRON_NO_BISECT=1 RELEASE_CRON_NOW=1 perl -e 'alarm shift; exec @ARGV' 120 deno run -A release-cron/release-cron.ts demo run > "$out" 2>&1) || code=$?
  local state=$HOME/.cache/pronto/release-cron/demo
  [ "$(tr '\n' ' ' < "$CALLS" | sed 's/ $//')" = "release" ] || { cat "$out" >&2; fail "$name: the calls were '$(tr '\n' ' ' < "$CALLS")'"; }
  if [ "$outcome" = failed ]; then
    [ "$code" -eq 1 ] || { cat "$out" >&2; fail "$name: the run must exit 1, not $code"; }
    grep -q '"outcome":"failed"' "$state/runs.jsonl" || { cat "$state/runs.jsonl" "$out" >&2; fail "$name: the run failed"; }
    ! grep -q 'maintenanceFailed' "$state/runs.jsonl" || fail "$name: a failed run records no maintenance failure"
  else
    [ "$code" -eq 0 ] || { cat "$out" >&2; fail "$name: the run must exit 0, not $code"; }
    grep -q '"outcome":"released"' "$state/runs.jsonl" || { cat "$state/runs.jsonl" "$out" >&2; fail "$name: the run is released"; }
    if [ -n "$says" ]; then
      grep -q "\"maintenanceFailed\":\"the release exited $3: live, its maintenance failed\"" "$state/runs.jsonl" || { cat "$state/runs.jsonl" >&2; fail "$name: the record says the maintenance failed"; }
      grep -q "maintenance failed (the release exited $3)" "$state/release-cron.log" || { cat "$state/release-cron.log" >&2; fail "$name: the log line says it"; }
      grep -q "released, but its maintenance failed" "$out" || { cat "$out" >&2; fail "$name: the user is told"; }
    else
      ! grep -q 'maintenanceFailed' "$state/runs.jsonl" || fail "$name: a clean release records no maintenance failure"
    fi
  fi
  pass=$((pass + 1))
}
runcase "the named exit: live, maintenance failed" 3  3 released says
runcase "the named exit is another number"        4  4 released says
runcase "exit 3 with no maintenanceExit"          "" 3 failed ""
runcase "another exit than the named one"         3  1 failed ""
runcase "ssh's 255 is never the named exit"       3  255 failed ""
runcase "exit 0"                                  3  0 released ""
echo "maintenance_test.sh: $pass passed"
