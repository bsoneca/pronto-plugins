#!/usr/bin/env bash
# Checks that an app's run fetches main into a ref of its own (PRONTO-962): bash release-cron/fetchref_test.sh (deno, git; no network). Another git (a person's fetch, another app's run) holds the
# lock of refs/remotes/origin/main in the shared repository: the run must still take its checkout at main, because it writes refs/release-cron/<app>/main (and, as any fetch does, new tags) and never refs/remotes/origin/*. Run as an app's copy is,
# in a scratch repository whose origin is a bare clone, with a fresh mktemp HOME and RELEASE_ACTIVE, a stub `mise` that answers the app's config and stub release and serving commands, and
# RELEASE_CRON_NO_BISECT=1: it never reads or writes the real state directory (~/.cache/pronto/release-cron), and nothing is released.
set -euo pipefail
unset RELEASE_CRON_PUBLISH RELEASE_CRON_REF RELEASE_CRON_AGAIN PRONTO_REHEARSE_AS GH_TOKEN GITHUB_TOKEN   # nothing ambient: a real publisher, ref, account or token must never reach a case
here=$(cd "$(dirname "$0")" && pwd)
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
cd "$T"; git init -q -b main repo; cd repo; mkdir -p apps/demo/release-cron apps/demo/tests/scenarios
cp "$here/causes.js" "$here/cron.js" apps/demo/release-cron/
# The script runs as a scratch copy whose latch folder is a path in $T (never /Library/pronto-cd/pause: the result must not depend on whether this machine has it, and nothing in the environment moves the real one).
sed "s|^const latchDir = .*;|const latchDir = \"$T/latch/pause\";|" "$here/release-cron.ts" > apps/demo/release-cron/release-cron.ts
grep -q "^const latchDir = \"$T/latch/pause\";" apps/demo/release-cron/release-cron.ts || { echo "FAIL the scratch copy's latch folder was not replaced" >&2; exit 1; }
printf 'export const hotSql=()=>[];export const touched=()=>[];\n' > apps/demo/tests/scenarios/select.ts
printf 'export const readVerdict=()=>null;\n' > apps/demo/tests/scenarios/verdict.ts
printf '[env]\nX = "1"\n' > apps/demo/.mise.toml
git add -A; git -c user.email=t@t -c user.name=t commit -qm x
head=$(git rev-parse HEAD)
git clone -q --bare . "$T/origin.git"; git remote add origin "$T/origin.git"
mkdir -p "$T/bin"
cat > "$T/bin/release.sh" <<'EOS'
#!/bin/sh
echo release >> "$CALLS"; echo "$HEAD_SHA" > "$SERVED"
EOS
cat > "$T/bin/serving.sh" <<'EOS'
#!/bin/sh
cat "$SERVED" 2>/dev/null || echo 0000000000000000000000000000000000000000
EOS
cat > "$T/bin/mise" <<'EOS'
#!/bin/sh
case "$*" in *"cue export"*) cat "$CONFIG" ;; *) exit 1 ;; esac
EOS
chmod +x "$T/bin/"*
export HOME=$T/home RELEASE_ACTIVE=$T/active CALLS=$T/calls SERVED=$T/served CONFIG=$T/config HEAD_SHA=$head
mkdir -p "$HOME"; : > "$CALLS"
cat > "$CONFIG" <<EOJ
{"cron": {"steps": {"prepare":"prepare","slot":"slot","rehearse":"rehearse","android":"android","preview":"preview","beside":"rehearse+preview","preRelease":"pre-release","release":"release","confirm":"confirm","error":"error"},
 "scheduler": {"kind": "launchd"}, "target": {"kind": "command", "release": ["$T/bin/release.sh"], "serving": ["$T/bin/serving.sh"], "servingAfterRelease": false, "origin": "https://x.example"},
 "rehearsal": {"command": null, "slot": false, "holder": "x"}, "notify": {"kind": "none"}, "hooks": [], "flagsReleased": null, "gap": 60, "poll": 10, "watch": [], "ready": [], "holder": "x", "bisect": {"command": "x"}, "probes": {}}}
EOJ
fail() { echo "FAIL $1" >&2; exit 1; }
# The lock another git holds, as a concurrent fetch of origin would.
mkdir -p .git/refs/remotes/origin; touch .git/refs/remotes/origin/main.lock
code=0
(cd apps/demo && env PATH="$T/bin:$PATH" RELEASE_CRON_NO_BISECT=1 RELEASE_CRON_NOW=1 perl -e 'alarm shift; exec @ARGV' 120 deno run -A release-cron/release-cron.ts demo run > "$T/out" 2>&1) || code=$?
[ "$code" -eq 0 ] || { cat "$T/out" >&2; fail "the run must exit 0 beside a held origin/main lock, not $code"; }
! grep -q "cannot lock ref" "$T/out" || { cat "$T/out" >&2; fail "no ref lock error"; }
[ "$(cat "$CALLS")" = release ] || fail "the run released (the stub was called)"
[ "$(git --git-dir "$HOME/pronto-release-cron/demo/repo.git" rev-parse refs/release-cron/demo/main)" = "$head" ] || fail "the app's own ref is at main, in its own repository"
[ ! -e .git/refs/remotes/origin/main ] || fail "origin/main was never written"
# RELEASE_CRON_REF=<commit>, CD's form: main is fetched into the app's ref and that commit is checked out (a dry run ends once it would rehearse); a commit that is not on main
# is refused before the state is touched (no `last`, no record).
runref() { # <ref> -> exit code in $code
  rm -rf "$HOME/.cache" "$SERVED"; mkdir -p "$HOME/.cache/pronto/release-cron/demo/runs"; : > "$CALLS"; code=0
  (cd apps/demo && env PATH="$T/bin:$PATH" RELEASE_CRON_NO_BISECT=1 RELEASE_CRON_NOW=1 RELEASE_CRON_DRY=1 RELEASE_CRON_REF="$1" perl -e 'alarm shift; exec @ARGV' 120 deno run -A release-cron/release-cron.ts demo run > "$T/out" 2>&1) || code=$?
}
state=$HOME/.cache/pronto/release-cron/demo
rm -f .git/refs/remotes/origin/main.lock
runref "$head"
[ "$code" -eq 0 ] || { cat "$T/out" >&2; fail "RELEASE_CRON_REF=<commit>: the dry run must exit 0, not $code"; }
grep -q "would rehearse and release ${head:0:8}" "$T/out" || { cat "$T/out" >&2; fail "RELEASE_CRON_REF=<commit>: the run took the commit"; }
grep -q '"outcome":"dry"' "$state/runs.jsonl" || fail "RELEASE_CRON_REF=<commit>: the run is dry"
runref aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
[ "$code" -eq 1 ] || { cat "$T/out" >&2; fail "an unreachable commit must exit 1, not $code"; }
grep -q "RELEASE_CRON_REF aaaaaaaa .*nothing run" "$T/out" || { cat "$T/out" >&2; fail "the refusal names the commit and git's reason"; }
[ ! -e "$state/last" ] && [ ! -e "$state/runs.jsonl" ] || fail "an unreachable commit leaves no last and no record"
# a commit this repository has that main does not (a side branch's): git answers 1, and the refusal says it is not on main
git checkout -q -b side; git -c user.email=t@t -c user.name=t commit -q --allow-empty -m side; side=$(git rev-parse HEAD); git checkout -q main
git --git-dir "$HOME/pronto-release-cron/demo/repo.git" fetch -q "$T/repo" side:refs/heads/side   # the app's own repository holds it, as a fetch of a branch a person pushed would
runref "$side"
[ "$code" -eq 1 ] && grep -q "is not on main" "$T/out" || { cat "$T/out" >&2; fail "a commit off main is refused as not on main"; }
[ ! -e "$state/last" ] && [ ! -e "$state/runs.jsonl" ] || fail "a commit off main leaves no last and no record"
runref abc1234
[ "$code" -eq 1 ] || { cat "$T/out" >&2; fail "a short id that is no branch must exit 1, not $code"; }
grep -q "full 40-character id" "$T/out" || { cat "$T/out" >&2; fail "the refusal asks for the full id"; }
[ ! -e "$state/last" ] && [ ! -e "$state/runs.jsonl" ] || fail "a short id leaves no last and no record"
# The run's checkout has a repository of its own (PRONTO-4379): `wt` was registered in the clone of whichever runner's job made it, and under CD that clone's config
# holds the job's token while its checkout runs (actions/checkout's extraheader), which the rehearsal in `wt` would read; and a runner folder removed took `wt` with it.
# A bare repository beside it, fetched from origin's address, holds the checkout, the app's ref and the bisect's checkout instead.
mkdir -p "$HOME/pronto-release-cron/demo"; own=$(cd "$HOME/pronto-release-cron/demo" && pwd -P)/repo.git
common() { git -C "$1" rev-parse --path-format=absolute --git-common-dir; }
git config http.https://github.com/.extraheader "AUTHORIZATION: basic SECRET"
runref "$head"
[ "$code" -eq 0 ] || { cat "$T/out" >&2; fail "the run beside a runner clone that holds a token must exit 0, not $code"; }
[ "$(common "$HOME/pronto-release-cron/demo/wt")" = "$own" ] || fail "the checkout's repository is the app's own, not the runner clone's ($(common "$HOME/pronto-release-cron/demo/wt"))"
! git worktree list | grep -q pronto-release-cron || fail "the runner clone registers no checkout of release-cron's"
[ -z "$(git -C "$HOME/pronto-release-cron/demo/wt" config --get-regexp extraheader || true)" ] || fail "the checkout reads no token of the runner clone"
! grep -q SECRET "$own/config" || fail "the app's own repository holds no token"
[ "$(git --git-dir "$own" config remote.origin.url)" = "$T/origin.git" ] || fail "the app's own repository fetches from origin's address"
[ "$(git --git-dir "$own" rev-parse refs/release-cron/demo/main)" = "$head" ] || fail "the app's ref is fetched into its own repository"
# A checkout an earlier release-cron registered in the runner clone is moved: removed there, made again in the app's own repository.
git --git-dir "$own" worktree remove --force "$HOME/pronto-release-cron/demo/wt"; rm -rf "$own"
git worktree add -q --detach "$HOME/pronto-release-cron/demo/wt" "$head"
git worktree list | grep -q pronto-release-cron || fail "the old checkout is registered in the runner clone (the case's setup)"
runref "$head"
[ "$code" -eq 0 ] || { cat "$T/out" >&2; fail "the run beside an old checkout must exit 0, not $code"; }
[ "$(common "$HOME/pronto-release-cron/demo/wt")" = "$own" ] || fail "an old checkout is made again in the app's own repository"
! git worktree list | grep -q pronto-release-cron || fail "the old checkout's registration is gone from the runner clone"
echo "fetchref_test.sh: 7 passed"
