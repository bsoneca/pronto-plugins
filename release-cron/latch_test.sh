#!/usr/bin/env bash
# Checks release-cron's two pauses and its own-app check (PRONTO-2544, PRONTO-3185): bash release-cron/latch_test.sh (deno, git; no network). The owner's latch folder is a constant of the script
# (/Library/pronto-cd/pause); the script runs here as a scratch copy whose constant names a folder in $T, so this never reads the real folder and nothing in the environment moves the real one. The folder is made
# by this account, so it is not root's, which a latch folder must be to count as trusted: every case that reads a trusted folder is cron.js's `latched` in tests/unit/cron.cue. Here: where the pause is read
# (at the start, before the lock, the fetch and any config, whatever ref is asked for), what is recorded, and that neither pause clears the other.
# Run as an app's copy is, in a scratch repository, with a fresh mktemp HOME and RELEASE_ACTIVE, a stub `mise` that answers the app's config, and RELEASE_CRON_DRY=1: it never reads or writes the real state
# directory, and nothing is released.
set -euo pipefail
unset RELEASE_CRON_PUBLISH RELEASE_CRON_REF RELEASE_CRON_AGAIN PRONTO_REHEARSE_AS GH_TOKEN GITHUB_TOKEN   # nothing ambient: a real publisher, ref, account or token must never reach a case
here=$(cd "$(dirname "$0")" && pwd)
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
cd "$T"; git init -q -b main repo; cd repo; mkdir -p apps/demo/release-cron apps/demo/tests/scenarios
cp "$here/causes.js" "$here/cron.js" apps/demo/release-cron/
sed "s|^const latchDir = .*;|const latchDir = \"$T/latch/pause\";|" "$here/release-cron.ts" > apps/demo/release-cron/release-cron.ts
grep -q "^const latchDir = \"$T/latch/pause\";" apps/demo/release-cron/release-cron.ts || { echo "FAIL the scratch copy's latch folder was not replaced" >&2; exit 1; }
# the shipped constant: the framework's folder on a Mac, /etc's on Linux (Deno.build.os picks, nothing else moves it)
grep -q '^const latchDir = Deno.build.os === "linux" ? "/etc/pronto-cd/pause" : "/Library/pronto-cd/pause";' "$here/release-cron.ts" || { echo "FAIL release-cron.ts no longer picks the latch folder by OS" >&2; exit 1; }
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
  code=0; (cd apps/demo && env PATH="$T/bin:$PATH" RELEASE_CRON_NO_BISECT=1 RELEASE_CRON_NOW=1 RELEASE_CRON_DRY=1 $XENV perl -e 'alarm shift; exec @ARGV' 120 deno run -A release-cron/release-cron.ts "$1" "$2" > "$T/out" 2>&1) || code=$?
}
fresh() { rm -rf "$HOME/.cache" "$HOME/pronto-release-cron"; mkdir -p "$state/runs"; }
XENV=""
pass=0
LAST='1 60 - -'
seed() { fresh; printf '%s\n' "$LAST" > "$state/last"; }
ok() { pass=$((pass + 1)); }

latch="$T/latch/pause"
# no latch folder and no parent: nothing is held, with or without a cd.cue; the run goes on to what it would do
config; fresh; verb demo run
[ "$code" -eq 0 ] && grep -q "would rehearse and release" "$T/out" || fail "no latch folder, no cd.cue: the run goes on"; ok
printf 'releaseCron: "demo"\n' > apps/demo/cd.cue
fresh; verb demo run
[ "$code" -eq 0 ] && grep -q "would rehearse and release" "$T/out" || fail "no latch folder, a cd.cue naming the app: the run goes on"; ok
if [ "$(id -u)" != 0 ]; then
  # the folder there but this account's (not root's), however empty: every doubt is a pause, read at the start
  mkdir -p "$latch"; chmod 750 "$latch"
  seed; verb demo run
  [ "$code" -eq 0 ] && stoppedPaused || fail "a held latch stops the run as a pause: reason exactly paused, lock given back, last as it was"; ok
  grep -q "^release-cron: .*the owner's latch holds this app" "$T/out" && ! grep -q "owner's latch" "$state/runs.jsonl" || fail "the latch's detail is a line of its own, not the reason"; ok
  [ ! -e "$HOME/pronto-release-cron/demo/wt" ] && ! lastrun | grep -q '"commit"' || fail "the latch stops the run before main is fetched"; ok
  # whatever ref is asked for, and with RELEASE_CRON_NOW: the same stop
  git branch -q side; git push -q origin side; old=$(git rev-parse HEAD)
  git -c user.email=t@t -c user.name=t commit -q --allow-empty -m newer; git push -q origin main
  for x in "RELEASE_CRON_REF=origin/side" "RELEASE_CRON_REF=side" "RELEASE_CRON_REF=$old" "RELEASE_CRON_REF=$(git rev-parse HEAD)" "RELEASE_CRON_NOW=1"; do
    XENV=$x; seed; verb demo run
    [ "$code" -eq 0 ] && stoppedPaused && [ ! -e "$HOME/pronto-release-cron/demo/wt" ] || fail "a held latch stops a run with $x"
  done; XENV=""; ok
  # held while main's config is broken: paused, never failed
  printf 'BROKEN\n' > apps/demo/release_cron.cue; git add apps/demo/release_cron.cue; git -c user.email=t@t -c user.name=t commit -qm broken; git push -q origin main
  seed; verb demo run
  [ "$code" -eq 0 ] && stoppedPaused && ! grep -q '"outcome":"failed"' "$state/runs.jsonl" || fail "a held latch with main's config broken is a pause, not a failure"; ok
  # no cd.cue (the name cannot be trusted to find the latch): the folder or its parent existing is a doubt, a pause; with a detail line that says so, no failed record, no gap
  rm -f apps/demo/cd.cue; seed; verb demo run
  [ "$code" -eq 0 ] && stoppedPaused && grep -q "the app has no cd.cue" "$T/out" && ! grep -q '"outcome":"failed"' "$state/runs.jsonl" || fail "no cd.cue with the latch folder there is a pause"; ok
  rmdir "$latch"; seed; verb demo run
  [ "$code" -eq 0 ] && stoppedPaused && grep -q "the app has no cd.cue" "$T/out" || fail "no cd.cue with only the parent there is a pause"; ok
  rmdir "$T/latch"; seed; verb demo run
  [ "$code" -ne 0 ] && grep -q "cue: release_cron.cue: broken" "$T/out" && lastrun | grep -q '"outcome":"failed"' || fail "no cd.cue and no folder nor parent: the run goes on (here to the broken config)"; ok
  git reset -q --hard HEAD~1; git push -q -f origin main; rm -f apps/demo/release_cron.cue
  printf 'releaseCron: "demo"\n' > apps/demo/cd.cue
  # both pauses, neither clearing the other: pause and resume write and remove only the private file
  mkdir -p "$latch"; chmod 750 "$latch"; : > "$latch/demo"; before=$(ls -la "$latch" | wc -l)
  fresh; verb demo pause
  [ -e "$state/paused" ] && [ -e "$latch/demo" ] || fail "pause writes the private file and leaves the latch"; ok
  verb demo run
  lastrun | grep -q '"why":"paused"' && ! grep -q "would rehearse" "$T/out" && ! grep -q "the owner's latch holds" "$T/out" || fail "the private file pauses on its own, before the latch is read"; ok
  verb demo resume
  [ ! -e "$state/paused" ] && [ -e "$latch/demo" ] && [ "$(ls -la "$latch" | wc -l)" = "$before" ] || fail "resume removes the private file and never the latch"; ok
  printf '%s\n' "$LAST" > "$state/last"; verb demo run
  stoppedPaused || fail "after resume the latch still pauses"; ok
  rm -rf "$T/latch"
else echo "latch_test.sh: running as root: the not-root's-folder cases are skipped"; fi
# the private file alone (no latch folder) pauses, with the reason exactly paused, before the lock and the fetch
fresh; verb demo pause; verb demo run
lastrun | grep -q '"why":"paused"' && ! grep -q "would rehearse" "$T/out" && [ ! -e "$HOME/pronto-release-cron/demo/wt" ] || fail "the private file pauses with no latch folder"; ok
# the app's own name: a cd.cue that names another app refuses every verb before state is touched; one that names none refuses; one that names it lets it run
fresh; printf 'releaseCron: "other"\n' > apps/demo/cd.cue
for v in run pause resume status; do
  verb demo "$v"; [ "$code" -ne 0 ] && grep -q "this is other's release-cron.ts, not demo's" "$T/out" || fail "a cd.cue naming another app refuses $v"
done; ok
[ ! -e "$state/paused" ] || fail "a refused name wrote no state"
printf 'name: "demo"\n' > apps/demo/cd.cue; verb demo run
[ "$code" -ne 0 ] && grep -q "has no releaseCron name" "$T/out" || fail "a cd.cue with no releaseCron name refuses"; ok
printf 'releaseCron: "demo"\n' > apps/demo/cd.cue; fresh; verb demo run
[ "$code" -eq 0 ] && grep -q "would rehearse and release" "$T/out" || fail "a cd.cue naming the app lets it run"; ok
rm -f apps/demo/cd.cue
# A broken release_cron.cue on main, no latch (the reviewer's sequence): the checkout the script runs from is left broken (nothing updates it), main is fixed later. Two wakes find it broken and each is recorded
# as failed (the config is read from the run's own checkout of main, inside the run); after the fix is pushed, two wakes run.
config; fresh
printf 'BROKEN\n' > apps/demo/release_cron.cue; git add -A; git -c user.email=t@t -c user.name=t commit -qm broken; git push -q origin main
for i in 1 2; do verb demo run; [ "$code" -ne 0 ] && grep -q "cue: release_cron.cue: broken" "$T/out" || fail "broken config, wake $i: the run fails with the cue's error"; done
[ "$(grep -c '"outcome":"failed"' "$state/runs.jsonl")" = 2 ] || fail "both wakes on the broken config are recorded as failed"; ok
rm -rf "$T/fixer"; git clone -q "$T/origin.git" "$T/fixer"; cp "$CONFIG" "$T/fixer/apps/demo/release_cron.cue"
git -C "$T/fixer" add -A; git -C "$T/fixer" -c user.email=t@t -c user.name=t commit -qm fixed; git -C "$T/fixer" push -q origin main
[ "$(cat apps/demo/release_cron.cue)" = BROKEN ] || fail "the script's own checkout is still the broken one"
for i in 3 4; do verb demo run; [ "$code" -eq 0 ] && grep -q "would rehearse and release" "$T/out" || fail "fixed config, wake $i: the run goes on"; done
[ "$(grep -c '"outcome":"dry"' "$state/runs.jsonl")" = 2 ] && [ "$(grep -c '"outcome":"failed"' "$state/runs.jsonl")" = 2 ] || fail "the two wakes after the fix run, the two before stay failed"; ok
# sayt's own mise, wherever the sayt cache root is, with no mise on the PATH whatever this host has: ~/Library/Caches/sayt
# on a Mac, sayt's cache root (${XDG_CACHE_HOME:-$HOME/.cache}/sayt) elsewhere. The verbs run on a PATH of the block's own
# (/usr/bin:/bin, the folder holding deno, and $T/bin whose mise is moved away), so a machine that has a mise still exercises
# this, and a miseDir that stops finding sayt's folders fails here. HOME is a scratch folder under $T: every sayt folder the
# block makes and removes is under it, never in the real home.
cp "$T/bin/mise" "$T/bin/mise.stub"; mv "$T/bin/mise" "$T/bin/mise.gone"
real_home=$HOME; deno_dir=$(dirname "$(command -v deno)"); real_path=$PATH
export HOME="$T/sayt-home"; mkdir -p "$HOME"
export PATH="/usr/bin:/bin:$deno_dir:$T/bin"
sayt() { # <folder> -> a stub that says it was used and answers as the shell's did
  mkdir -p "$1/mise-v2026.8.11"; printf '#!/bin/sh\ntouch "%s/mise-%s"\nexec "%s/bin/mise.stub" "$@"\n' "$T" "$2" "$T" > "$1/mise-v2026.8.11/mise"; chmod +x "$1/mise-v2026.8.11/mise"
}
config; fresh; sayt "$HOME/.cache/sayt" xdg; verb demo run
[ "$code" -eq 0 ] && grep -q "would rehearse and release" "$T/out" && [ -f "$T/mise-xdg" ] || fail "sayt's own mise in ~/.cache/sayt runs the app where the shell has none"; ok
rm -rf "$T/sayt-home/.cache" "$T/mise-xdg"
config; fresh; sayt "$HOME/Library/Caches/sayt" mac; verb demo run
[ "$code" -eq 0 ] && grep -q "would rehearse and release" "$T/out" && [ -f "$T/mise-mac" ] || fail "sayt's own mise in ~/Library/Caches/sayt runs the app (the Mac's folder, unchanged)"; ok
rm -rf "$T/sayt-home/Library" "$T/mise-mac"
# XDG_CACHE_HOME moves sayt's cache root, as ./saytw reads it: a mise there runs the app, with no ~/.cache/sayt and no Mac folder in the way
xdg=$T/xdg-cache; mkdir -p "$xdg"; config; fresh; sayt "$xdg/sayt" env
XDG_CACHE_HOME=$xdg verb demo run
[ "$code" -eq 0 ] && grep -q "would rehearse and release" "$T/out" && [ -f "$T/mise-env" ] || fail "XDG_CACHE_HOME's sayt mise runs the app"; ok
rm -rf "$xdg" "$T/mise-env"
export PATH="$real_path"; export HOME="$real_home"; mv "$T/bin/mise.gone" "$T/bin/mise"
echo "latch_test.sh: $pass passed"
