#!/usr/bin/env bash
# Checks how a failed run starts its bisect and how the bisect's checks begin: bash release-cron/bisect_start_test.sh (deno, git; no network). Run as an app's copy is, in a scratch repository whose origin
# is a bare clone, with a fresh mktemp HOME, a stub `mise`, a fake gh, a fake `systemd-run` and `systemctl`: it never reads or writes the real state directory (~/.cache/pronto/release-cron), and starts no real unit.
#   Launch (RELEASE_CRON_OS=linux takes the systemd path on any machine). The runner's service maps its deno over a file that is empty everywhere else, and the bisect's unit does not get that mapping; the fake
#   `systemd-run` plays that unit: the run's own Deno.execPath() does not run in it (exit 126), anything else that is a real file does.
#   1. The unit's program is not the run's own deno: a link to the real file (no mount, or the mount's source found in the mount table) or, when the table does not say, a copy that runs; its PATH starts
#      with the same directory (mise too); the bisect really runs there, and writes its output to bisect/bisect.log, private (600) and empty at the start.
#   2. A unit that dies at once is said in the run's output with its exit and the file, and told; the run's own exit does not change. A unit that finished with exit 0 or is still going is not said, and one
#      that cannot be read is said as unknown.
#   Check. The bisect's worktree is kept across checks, so each check runs `./saytw setup` first:
#   3. With a working setup every check is preceded by one and the culprit is named; with a failing one no check runs, no verdict is recorded and no commit is blamed.
set -euo pipefail
unset RELEASE_CRON_PUBLISH RELEASE_CRON_REF RELEASE_CRON_AGAIN PRONTO_REHEARSE_AS GH_TOKEN GITHUB_TOKEN RELEASE_CRON_BISECT_BY RELEASE_CRON_NO_BISECT RELEASE_CRON_OS RELEASE_CRON_MOUNTINFO
here=$(cd "$(dirname "$0")" && pwd -P)
T=$(cd "$(mktemp -d)" && pwd -P); trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL $1" >&2; exit 1; }
cd "$T"; git init -q -b main repo; cd repo; mkdir -p apps/demo/release-cron apps/demo/tests/scenarios
cp "$here/causes.js" "$here/cron.js" apps/demo/release-cron/
sed "s|^const latchDir = .*;|const latchDir = \"$T/latch/pause\";|" "$here/release-cron.ts" > apps/demo/release-cron/release-cron.ts
printf 'export const hotSql=()=>[];export const touched=()=>[];\n' > apps/demo/tests/scenarios/select.ts
printf 'export const readVerdict=()=>null;\n' > apps/demo/tests/scenarios/verdict.ts
printf '[env]\nX = "1"\n' > apps/demo/.mise.toml
# the app's ./saytw: `setup` and the check are recorded in CALLS; setup exits SETUP_EXIT; the check is bad from f.txt = 3 on
cat > apps/demo/saytw <<'EOS'
#!/bin/sh
echo "$1" >> "$CALLS"
case "$1" in setup) exit "${SETUP_EXIT:-0}" ;; check) test "$(cat f.txt)" -lt 3 ;; esac
EOS
chmod +x apps/demo/saytw
c=()
for i in 1 2 3 4 5 6; do echo "$i" > apps/demo/f.txt; git add -A; git -c user.email=t@t -c user.name=t commit -qm "change $i (#$i)"; c+=("$(git rev-parse HEAD)"); done
git clone -q --bare . "$T/origin.git"; git remote add origin "$T/origin.git"
mkdir -p "$T/bin"
cat > "$T/bin/gh" <<'EOS'
#!/bin/sh
case "$*" in *"pr view"*) echo '{"body":"","url":"","title":""}' ;; esac
exit 0
EOS
cat > "$T/bin/mise" <<'EOS'
#!/bin/sh
case "$*" in *"cue export"*) cat "$CONFIG" ;; --version) echo "mise stub" ;; *) exit 1 ;; esac
EOS
# The unit as systemd makes it. FAKE_RUN: real (default: the unit's program must run there: the run's own deno does not, exit 126, as the empty file does; the program then runs in the
# background with only the --setenv names, its output appended to the StandardOutput file), die (the unit fails at once, exit 126), finished (it ended with exit 0 and is unloaded), silent (systemctl
# cannot be asked).
cat > "$T/bin/systemd-run" <<'EOS'
#!/usr/bin/env bash
log=""; wd=""; names=()
while [ $# -gt 0 ]; do
  case "$1" in
    --property=StandardOutput=append:*) log=${1#--property=StandardOutput=append:} ;;
    --working-directory=*) wd=${1#--working-directory=} ;;
    --setenv=*) names+=("${1#--setenv=}") ;;
    --) shift; break ;;
  esac
  shift
done
echo "$@" > "$UNITRUN"
case "${FAKE_RUN:-real}" in
  die) printf 'LoadState=loaded\nActiveState=failed\nResult=exit-code\nExecMainStatus=126\n' > "$UNITSTATE"; exit 0 ;;
  finished) printf 'LoadState=not-found\nActiveState=inactive\nResult=success\nExecMainStatus=0\n' > "$UNITSTATE"; exit 0 ;;
  silent) rm -f "$UNITSTATE"; exit 0 ;;
esac
a=("$@"); [ "${a[0]}" = taskpolicy ] && a=("${a[@]:2}"); prog=${a[0]}; [ "$prog" = nice ] && prog=${a[3]}
if [ "$prog" = "$SERVICE_DENO" ] || [ ! -s "$prog" ] || [ ! -x "$prog" ]; then
  printf 'LoadState=loaded\nActiveState=failed\nResult=exit-code\nExecMainStatus=126\n' > "$UNITSTATE"; exit 0
fi
envs=(); for n in "${names[@]}"; do envs+=("$n=${!n:-}"); done
printf 'LoadState=loaded\nActiveState=active\nResult=success\nExecMainStatus=0\n' > "$UNITSTATE"
( cd "$wd"; exec env -i "${envs[@]}" "$@" >> "$log" 2>&1 ) &
echo $! > "$UNITPID"
exit 0
EOS
cat > "$T/bin/systemctl" <<'EOS'
#!/bin/sh
echo "$*" >> "$CTLLOG"
case "$*" in *reset-failed*) exit 0 ;; *show*) [ -f "$UNITSTATE" ] || { echo "Failed to connect to bus" >&2; exit 1; }; cat "$UNITSTATE" ;; esac
exit 0
EOS
chmod +x "$T/bin/"*
export T CONFIG=$T/config UNITRUN=$T/unitrun UNITSTATE=$T/unitstate UNITPID=$T/unitpid CTLLOG=$T/ctllog CALLS=$T/calls
SERVICE_DENO=$(cd "$T" && deno eval 'console.log(Deno.execPath())'); export SERVICE_DENO
config() { # <rehearsal command JSON> <bisect command>
  cat > "$CONFIG" <<EOJ
{"cron": {"steps": {"prepare":"prepare","slot":"slot","rehearse":"rehearse","android":"android","preview":"preview","beside":"rehearse+preview","preRelease":"pre-release","release":"release","confirm":"confirm","error":"error"},
 "scheduler": {"kind": "launchd"}, "target": {"kind": "command", "release": ["true"], "serving": ["true"], "servingAfterRelease": false, "origin": "https://x.example"},
 "rehearsal": {"command": $1, "slot": false, "holder": "x"}, "notify": {"kind": "none"}, "hooks": [], "flagsReleased": null, "gap": 60, "poll": 10, "watch": [], "ready": [], "holder": "x", "bisect": {"command": "$2"}, "probes": {}}}
EOJ
}
n=0
newhome() { n=$((n + 1)); export HOME=$T/home$n; mkdir -p "$HOME"; state=$HOME/.cache/pronto/release-cron/demo; rm -f "$UNITRUN" "$UNITSTATE" "$UNITPID" "$CTLLOG" "$CALLS"; : > "$CTLLOG"; }
out=$T/out
mode() { stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1"; }
# a failed rehearsal ends the run, which starts its bisect (the Linux path): `failedrun <FAKE_RUN> <case> [a mountinfo file]`
failedrun() {
  config '["sh","-c","exit 1"]' x
  code=0
  (cd apps/demo && env PATH="$T/bin:$PATH" RELEASE_CRON_OS=linux RELEASE_CRON_NOW=1 FAKE_RUN="$1" ${3:+RELEASE_CRON_MOUNTINFO="$3"} perl -e 'alarm shift; exec @ARGV' 120 deno run -A release-cron/release-cron.ts demo run > "$out" 2>&1) || code=$?
  [ "$code" -eq 1 ] || { cat "$out" >&2; fail "$2: the failed run still exits 1 (exit $code)"; }
  # the bisect the unit started runs on its own: wait for it before the next case
  if [ -s "$UNITPID" ]; then for _ in $(seq 1 300); do kill -0 "$(cat "$UNITPID")" 2>/dev/null || break; sleep 0.2; done; ! kill -0 "$(cat "$UNITPID")" 2>/dev/null || fail "$2: the bisect never ended"; fi
}
launch() { newhome; failedrun "$@"; }
# what the unit ran, and the checks that hold for every way of making the tools
tools() {
  prog=$(sed -n 's/^\(taskpolicy -b \)\{0,1\}nice -n 19 \([^ ]*\) run -A .*/\2/p' "$UNITRUN")
  [ -n "$prog" ] || { cat "$UNITRUN" >&2; fail "$1: the unit's command is nice -n 19 <deno> run -A <script> demo bisect"; }
  [ "$prog" != "$SERVICE_DENO" ] || fail "$1: the unit is given the run's own deno ($prog), which is an empty file outside the runner's service"
  [ "$prog" = "$state/bisect/bin/deno" ] || fail "$1: the unit's deno is $state/bisect/bin/deno, not $prog"
  "$prog" --version > /dev/null || fail "$1: the unit's deno runs"
  [ "$("$state/bisect/bin/mise" --version)" = "mise stub" ] || fail "$1: the unit's mise runs"
  ! ls -A "$state/bisect/bin" | grep -q '^\.' || fail "$1: no temporary file is left in the unit's bin"
  [ "$(mode "$state/bisect/bisect.log")" = 600 ] || fail "$1: the bisect's log is private"
  grep -q '^bisect: ' "$state/bisect/bisect.log" || { cat "$out" >&2; fail "$1: the bisect ran in its unit and wrote its output to bisect.log"; }
  ! grep -q "ended at once\|could not be read" "$out" || { cat "$out" >&2; fail "$1: a unit that runs is not reported"; }
  grep -q "reset-failed" "$CTLLOG" || fail "$1: a unit of an earlier bisect that failed is cleared before the start"
}
launch real 1a
tools 1a
[ -L "$state/bisect/bin/deno" ] || fail "1a: a deno nothing is mounted over is linked"
echo "ok 1a the unit runs a deno outside the run's own path, its output goes to bisect.log"
mi=$T/mountinfo
printf '29 1 8:2 / / rw - ext4 /dev/sda2 rw\n611 29 8:2 %s %s ro - ext4 /dev/sda2 rw\n' "$SERVICE_DENO" "$SERVICE_DENO" > "$mi"
launch real 1b "$mi"
tools 1b
[ -L "$state/bisect/bin/deno" ] || fail "1b: a deno mounted from a file the mount table names (the same file) is linked to it"
echo "ok 1b a mounted deno is linked to its source in the mount table"
printf '29 1 8:2 / / rw - ext4 /dev/sda2 rw\n611 29 8:9 /nowhere %s ro - ext4 /dev/sda9 rw\n' "$SERVICE_DENO" > "$mi"
launch real 1c "$mi"
tools 1c
{ [ ! -L "$state/bisect/bin/deno" ] && [ -x "$state/bisect/bin/deno" ]; } || fail "1c: a deno whose source the table does not say is copied"
cmp -s "$SERVICE_DENO" "$state/bisect/bin/deno" || fail "1c: the copy is the deno"
echo "ok 1c a mounted deno whose source is not found is copied, and the copy runs"
# the log of an earlier bisect starts empty and private again, and the copy is made fresh at every start (a tool of an older version is replaced)
newhome; mkdir -p "$state/bisect/bin"; echo "old output" > "$state/bisect/bisect.log"; chmod 644 "$state/bisect/bisect.log"; echo "an old deno" > "$state/bisect/bin/deno"
failedrun die 1d "$mi"
! grep -q "old output" "$state/bisect/bisect.log" || fail "1d: the bisect's log starts empty"
[ "$(mode "$state/bisect/bisect.log")" = 600 ] || fail "1d: the log of an earlier bisect is made private"
cmp -s "$SERVICE_DENO" "$state/bisect/bin/deno" || fail "1d: the copy is made again at every start"
echo "ok 1d the bisect's log is emptied and private at each start, the copy renewed"

# 2. a unit that dies at once is said; one that ended well, or cannot be read, is not blamed
launch die 2a
grep -q "bisect: release-cron (demo): the bisect of .* ended at once (exit 126) in its unit dev.pronto.release-cron.demo-bisect.service, so no commit is named. Its output is in $state/bisect/bisect.log" "$out" || { cat "$out" >&2; fail "2a: a unit that exits 126 at once is said, with its exit and its log"; }
grep -q "^release-cron: release-cron (demo): the bisect of" "$out" || { cat "$out" >&2; fail "2a: and told (notify none: the log)"; }
[ "$(grep -c "reset-failed" "$CTLLOG")" -ge 2 ] || fail "2a: the failed unit is cleared after it is read, so the next bisect can use the name"
echo "ok 2a a bisect that dies at once is in the run's output with its exit and its file"
launch finished 2b
! grep -q "ended at once\|could not be read" "$out" || { cat "$out" >&2; fail "2b: a unit that finished with exit 0 is fine"; }
echo "ok 2b a unit that already finished well is not reported"
launch silent 2c
grep -q "its unit dev.pronto.release-cron.demo-bisect.service could not be read, so whether it started is unknown" "$out" || { cat "$out" >&2; fail "2c: an unreadable unit is said as unknown"; }
! grep -q "ended at once" "$out" || fail "2c: and not guessed to have died"
echo "ok 2c a unit that cannot be read is said as unknown, not guessed"

# 3. a bisect's checks: setup first (a release's failure: its check does not wait for a quiet machine)
S1=2026-12-01T10:00:00-03:00; S3=2026-12-01T12:00:00-03:00
rj() { echo "{\"app\":\"demo\",\"started\":\"$1\",\"outcome\":\"$2\",\"commit\":\"$3\"${4:+,\"why\":\"release@gcp failed (exit 1): nothing live\",\"cause\":\"releaseFailed\"}}"; }
bisect() { code=0; (cd apps/demo && env PATH="$T/bin:$PATH" perl -e 'alarm shift; exec @ARGV' 120 deno run -A release-cron/release-cron.ts demo bisect > "$out" 2>&1) || code=$?; }
seed() { newhome; config null "./saytw check"; mkdir -p "$state/bisect" "$state/runs"; echo "verify: failed: check-online" > "$state/runs/$S3.log"; { rj $S1 released "${c[0]}"; rj $S3 failed "${c[2]}" x; } > "$state/runs.jsonl"; }
seed; bisect
[ "$code" -eq 0 ] || { cat "$out" >&2; fail "3a: the bisect ends (exit $code)"; }
grep -q "culprit ${c[2]:0:8}" "$out" || { cat "$out" >&2; fail "3a: the check names ${c[2]:0:8}"; }
[ "$(tr '\n' ' ' < "$CALLS")" = "setup check setup check " ] || fail "3a: each check is preceded by setup in its worktree: $(tr '\n' ' ' < "$CALLS")"
echo "ok 3a every check runs ./saytw setup first"
seed; export SETUP_EXIT=1; bisect; unset SETUP_EXIT
[ "$code" -eq 1 ] || { cat "$out" >&2; fail "3b: a failed setup stops the bisect unrecorded, to be run again (exit $code)"; }
! grep -q "culprit" "$out" || { cat "$out" >&2; fail "3b: a failed setup names nobody"; }
grep -q "./saytw setup in the bisect's checkout of ${c[2]:0:8} failed (exit 1" "$out" || { cat "$out" >&2; fail "3b: it says setup failed, with its exit"; }
[ "$(tr '\n' ' ' < "$CALLS")" = "setup " ] || fail "3b: no check runs after a failed setup: $(tr '\n' ' ' < "$CALLS")"
[ ! -s "$state/bisect/verdicts.v2.jsonl" ] || fail "3b: no verdict is recorded for a commit that was not judged"
[ -s "$state/bisect/inconclusive.jsonl" ] || fail "3b: the check is recorded as inconclusive, so a third one stops the bisect"
[ ! -s "$state/bisect/bisects.jsonl" ] || fail "3b: the run is left unrecorded for the next bisect"
echo "ok 3b a failed setup is inconclusive: no check, no verdict, no culprit"

# 4. a rehearsal with no verdict (exit 3) starts no bisect, so the lead is told: once for a commit, not again when the next run of the same commit gives the same
newhome; config '["sh","-c","exit 3"]' x
for r in 1 2; do
  code=0; (cd apps/demo && env PATH="$T/bin:$PATH" RELEASE_CRON_NO_BISECT=1 RELEASE_CRON_NOW=1 perl -e 'alarm shift; exec @ARGV' 120 deno run -A release-cron/release-cron.ts demo run > "$out" 2>&1) || code=$?
  [ "$code" -eq 1 ] || { cat "$out" >&2; fail "4: run $r exits 1 (exit $code)"; }
  told=$(grep -c "a rehearsal gave no verdict\|It is retried on the next run; nothing is bisected" "$out" || true)
  if [ "$r" = 1 ]; then [ "$told" -eq 1 ] || { cat "$out" >&2; fail "4: the first run with no verdict tells ($told)"; }
  else [ "$told" -eq 0 ] || { cat "$out" >&2; fail "4: the same commit with the same cause is not told again ($told)"; }; fi
done
echo "ok 4 a rehearsal with no verdict is told once for a commit"
