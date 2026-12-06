#!/usr/bin/env bash
# Checks release-cron's two pauses and its own-app check (PRONTO-2544, PRONTO-3185): bash release-cron/latch_test.sh (deno, git; no network). The owner's latch folder (releaseCron.pauseLatch) is a scratch
# folder here, never /Library/pronto-cd: made by this account, so it is not root's, which is what a latch folder must be to count: every case that reads it as trusted is cron.js's `latched` in tests/unit/cron.cue.
# Run as an app's copy is, in a scratch repository, with a fresh mktemp HOME and RELEASE_ACTIVE, a stub `mise` that answers the app's config, and RELEASE_CRON_DRY=1 (a run ends once it knows whether it would
# rehearse): it never reads or writes the real state directory, and nothing is released.
set -euo pipefail
unset RELEASE_CRON_PUBLISH RELEASE_CRON_REF RELEASE_CRON_AGAIN PRONTO_REHEARSE_AS GH_TOKEN GITHUB_TOKEN   # nothing ambient: a real publisher, ref, account or token must never reach a case
here=$(cd "$(dirname "$0")" && pwd)
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
cd "$T"; git init -q -b main repo; cd repo; mkdir -p apps/demo/release-cron apps/demo/tests/scenarios
cp "$here/release-cron.ts" "$here/causes.js" "$here/cron.js" apps/demo/release-cron/
printf 'export const hotSql=()=>[];export const touched=()=>[];\n' > apps/demo/tests/scenarios/select.ts
printf 'export const readVerdict=()=>null;\n' > apps/demo/tests/scenarios/verdict.ts
printf '[env]\nX = "1"\n' > apps/demo/.mise.toml
git add -A; git -c user.email=t@t -c user.name=t commit -qm x
git clone -q --bare . "$T/origin.git"; git remote add origin "$T/origin.git"
mkdir -p "$T/bin"
printf '#!/bin/sh\nexit 0\n' > "$T/bin/true.sh"; printf '#!/bin/sh\necho 0000000000000000000000000000000000000000\n' > "$T/bin/serving.sh"
cat > "$T/bin/mise" <<'EOS'
#!/bin/sh
# `cue export`: the app's folder's release_cron.cue is the config when it has one (a file that says BROKEN fails as a cue that cannot evaluate), else $CONFIG.
case "$*" in *"cue export"*) if [ -f release_cron.cue ]; then if grep -q BROKEN release_cron.cue; then echo "cue: release_cron.cue: broken" >&2; exit 1; fi; cat release_cron.cue; else cat "$CONFIG"; fi ;; *) exit 1 ;; esac
EOS
chmod +x "$T/bin/"*
export HOME=$T/home RELEASE_ACTIVE=$T/active CONFIG=$T/config
mkdir -p "$HOME"
state=$HOME/.cache/pronto/release-cron/demo
config() { # [extra json members, with a leading comma]
  cat > "$CONFIG" <<EOJ
{"cron": {"steps": {"prepare":"prepare","slot":"slot","rehearse":"rehearse","android":"android","preview":"preview","beside":"rehearse+preview","preRelease":"pre-release","release":"release","confirm":"confirm","error":"error"},
 "scheduler": {"kind": "launchd"}, "target": {"kind": "command", "release": ["$T/bin/true.sh"], "serving": ["$T/bin/serving.sh"], "servingAfterRelease": false, "origin": "https://x.example"},
 "rehearsal": {"command": null, "slot": false, "holder": "x"}, "notify": {"kind": "none"}, "hooks": [], "flagsReleased": null, "gap": 60, "poll": 10, "watch": [], "ready": [], "holder": "x", "bisect": {"command": "x"}, "probes": {}${1:-}}}
EOJ
}
fail() { echo "FAIL $1" >&2; cat "$T/out" >&2 2>/dev/null || true; exit 1; }
lastrun() { tail -1 "$state/runs.jsonl"; }   # the newest run's record
# a run that stopped as a pause: a skipped record whose reason is exactly `paused` (the cd job, the session driver and the board match it), its lock given back, `last` (the gap) as it was
stoppedPaused() { lastrun | grep -q '"outcome":"skipped"' && lastrun | grep -q '"why":"paused"' && [ ! -e "$state/lock" ] && [ "$(cat "$state/last")" = "$LAST" ] && ! grep -q "would rehearse" "$T/out"; }
verb() { # <app> <verb> -> exit code in $code, output in $T/out
  code=0; (cd apps/demo && env PATH="$T/bin:$PATH" RELEASE_CRON_NO_BISECT=1 RELEASE_CRON_NOW=1 RELEASE_CRON_DRY=1 perl -e 'alarm shift; exec @ARGV' 120 deno run -A release-cron/release-cron.ts "$1" "$2" > "$T/out" 2>&1) || code=$?
}
fresh() { rm -rf "$HOME/.cache" "$HOME/pronto-release-cron"; mkdir -p "$state/runs"; }
pass=0
LAST='1 60 - -'
seed() { fresh; printf '%s\n' "$LAST" > "$state/last"; }
ok() { pass=$((pass + 1)); }

# unset, and the app with no cd.cue: the latch is not consulted, the run goes on to what it would do
config; fresh; verb demo run
[ "$code" -eq 0 ] && grep -q "would rehearse and release" "$T/out" || fail "no latch set: the run goes on"; ok
printf 'releaseCron: "demo"\n' > apps/demo/cd.cue
# set, but no folder and no parent: not paused (the owner has made none yet)
config ", \"pauseLatch\": \"$T/none/pause\""; fresh; verb demo run
[ "$code" -eq 0 ] && grep -q "would rehearse and release" "$T/out" || fail "a latch folder that does not exist (nor its parent) is no pause"; ok
if [ "$(id -u)" != 0 ]; then
  # set, the folder there but this account's (not root's), however it is empty: every doubt is a pause, read once main's config is
  mkdir -p "$T/latch/pause"; chmod 750 "$T/latch/pause"
  config ", \"pauseLatch\": \"$T/latch/pause\""; seed; verb demo run
  [ "$code" -eq 0 ] && stoppedPaused || fail "a latch folder that is not root's stops the run as a pause: reason exactly paused, lock given back, last as it was"; ok
  grep -q "^release-cron: .*the owner's latch holds this app" "$T/out" && ! grep -q "owner's latch" "$state/runs.jsonl" || fail "the latch's detail is a line of its own, not the reason"; ok
  # the parent there and the folder not: a pause
  rm -rf "$T/latch/pause"; seed; verb demo run
  stoppedPaused || fail "a parent with no folder pauses"; ok
  # both pauses, neither clearing the other: pause and resume write and remove only the private file
  mkdir -p "$T/latch/pause"; chmod 750 "$T/latch/pause"; : > "$T/latch/pause/demo"; before=$(ls -la "$T/latch/pause" | wc -l)
  fresh; verb demo pause
  [ -e "$state/paused" ] && [ -e "$T/latch/pause/demo" ] || fail "pause writes the private file and leaves the latch"; ok
  verb demo run
  lastrun | grep -q '"why":"paused"' && ! grep -q "would rehearse" "$T/out" && ! grep -q "the owner's latch holds" "$T/out" || fail "the private file pauses on its own, before the latch is read"; ok
  [ ! -e "$HOME/pronto-release-cron/demo/wt" ] || fail "the private pause stops before main is fetched"; ok
  verb demo resume
  [ ! -e "$state/paused" ] && [ -e "$T/latch/pause/demo" ] && [ "$(ls -la "$T/latch/pause" | wc -l)" = "$before" ] || fail "resume removes the private file and never the latch"; ok
  printf '%s\n' "$LAST" > "$state/last"; verb demo run
  stoppedPaused || fail "after resume the latch still pauses"; ok
else echo "latch_test.sh: running as root: the not-root's-folder cases are skipped"; fi
# the private file alone (no latch set) pauses, with the reason exactly paused
config; fresh; verb demo pause; verb demo run
lastrun | grep -q '"why":"paused"' && ! grep -q "would rehearse" "$T/out" || fail "the private file pauses with no latch set"; ok
# with a latch set and no cd.cue the run is refused (its own name cannot be checked); with none set, a missing cd.cue is fine (the first case)
rm -f apps/demo/cd.cue; config ", \"pauseLatch\": \"$T/none/pause\""; fresh; verb demo run
[ "$code" -ne 0 ] && grep -q "pauseLatch is set and apps/demo has no cd.cue" "$T/out" && ! grep -q "would rehearse" "$T/out" && lastrun | grep -q '"outcome":"failed"' || fail "a latch set with no cd.cue refuses the run"; ok
# the config unreadable: the run fails, never goes on
printf '{' > "$CONFIG"; fresh; verb demo run
[ "$code" -ne 0 ] && ! grep -q "would rehearse" "$T/out" || fail "an unreadable config fails the run"; ok
# the app's own name: a cd.cue that names another app refuses every verb before state is touched; one that names it, or none, does not
config; fresh; printf 'releaseCron: "other"\n' > apps/demo/cd.cue
for v in run pause resume status; do
  verb demo "$v"; [ "$code" -ne 0 ] && grep -q "this is other's release-cron.ts, not demo's" "$T/out" || fail "a cd.cue naming another app refuses $v"
done; ok
[ ! -e "$state/paused" ] || fail "a refused name wrote no state"
printf 'name: "demo"\n' > apps/demo/cd.cue; verb demo run
[ "$code" -ne 0 ] && grep -q "has no releaseCron name" "$T/out" || fail "a cd.cue with no releaseCron name refuses"; ok
printf 'releaseCron: "demo"\n' > apps/demo/cd.cue; fresh; verb demo run
[ "$code" -eq 0 ] && grep -q "would rehearse and release" "$T/out" || fail "a cd.cue naming the app lets it run"; ok
rm -f apps/demo/cd.cue
# A broken release_cron.cue on main (the reviewer's sequence): the checkout the script runs from is left broken (nothing updates it), main is fixed later. Two wakes find it broken and each is recorded as failed
# (the config is read from the run's own checkout of main, inside the run); after the fix is pushed, two wakes run. A config read from the script's own checkout would stop every wake, with no record, for good.
config; fresh
printf 'BROKEN\n' > apps/demo/release_cron.cue; git add -A; git -c user.email=t@t -c user.name=t commit -qm broken; git push -q origin main
for i in 1 2; do verb demo run; [ "$code" -ne 0 ] && grep -q "cue: release_cron.cue: broken" "$T/out" || fail "broken config, wake $i: the run fails with the cue's error"; done
[ "$(grep -c '"outcome":"failed"' "$state/runs.jsonl")" = 2 ] || fail "both wakes on the broken config are recorded as failed"; ok
git clone -q "$T/origin.git" "$T/fixer"; cp "$CONFIG" "$T/fixer/apps/demo/release_cron.cue"
git -C "$T/fixer" add -A; git -C "$T/fixer" -c user.email=t@t -c user.name=t commit -qm fixed; git -C "$T/fixer" push -q origin main
[ "$(cat apps/demo/release_cron.cue)" = BROKEN ] || fail "the script's own checkout is still the broken one"
for i in 3 4; do verb demo run; [ "$code" -eq 0 ] && grep -q "would rehearse and release" "$T/out" || fail "fixed config, wake $i: the run goes on"; done
[ "$(grep -c '"outcome":"dry"' "$state/runs.jsonl")" = 2 ] && [ "$(grep -c '"outcome":"failed"' "$state/runs.jsonl")" = 2 ] || fail "the two wakes after the fix run, the two before stay failed"; ok
echo "latch_test.sh: $pass passed"
