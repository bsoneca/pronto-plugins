#!/usr/bin/env bash
# Checks that a failed origin lookup in release-cron's wake is no answer (PRONTO-905): bash release-cron/origin_test.sh (deno, git; no network). After a failed run whose gap has not passed, the wake
# asks origin for main (git ls-remote), fetches it and diffs the failed commit against it; each of the three failing ends the wake with exit 0 and one line saying so (no outcome line:
# cd's job and the session driver read none, and wait), the lock released, `last` and `retry` byte for byte as they were. Run as an app's copy is, in a scratch repository, with a fresh
# mktemp HOME and RELEASE_CRON_DRY=1: it never reads or writes the real state directory (~/.cache/pronto/release-cron).
set -euo pipefail
unset RELEASE_CRON_PUBLISH RELEASE_CRON_REF RELEASE_CRON_AGAIN PRONTO_REHEARSE_AS GH_TOKEN GITHUB_TOKEN   # nothing ambient: a real publisher, ref, account or token must never reach a case
here=$(cd "$(dirname "$0")" && pwd)
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
export HOME=$T/home; mkdir -p "$HOME"; export RELEASE_CRON_DRY=1; unset GH_TOKEN GITHUB_TOKEN RELEASE_CRON_NOW
state=$HOME/.cache/pronto/release-cron/demo; mkdir -p "$state/runs"
cd "$T"; git init -q -b main repo; cd repo; mkdir -p apps/demo/release-cron apps/demo/tests/scenarios
cp "$here/causes.js" "$here/cron.js" apps/demo/release-cron/
# The script runs as a scratch copy whose latch folder is a path in $T (never /Library/pronto-cd/pause: the result must not depend on whether this machine has it, and nothing in the environment moves the real one).
sed "s|^const latchDir = \"/Library/pronto-cd/pause\";|const latchDir = \"$T/latch/pause\";|" "$here/release-cron.ts" > apps/demo/release-cron/release-cron.ts
grep -q "^const latchDir = \"$T/latch/pause\";" apps/demo/release-cron/release-cron.ts || { echo "FAIL the scratch copy's latch folder was not replaced" >&2; exit 1; }
printf 'export const hotSql=()=>[];export const touched=()=>[];\n' > apps/demo/tests/scenarios/select.ts
printf 'export const readVerdict=()=>null;\n' > apps/demo/tests/scenarios/verdict.ts
git add -A; git -c user.email=t@t -c user.name=t commit -qm x
sha=$(git rev-parse HEAD); unknown=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
# origin's main is one commit past the failed one: main has moved, so the wake goes on to judge the change.
git clone -q --bare . "$T/origin.git"; git -c user.email=t@t -c user.name=t commit -qm y --allow-empty; git push -q "$T/origin.git" main
fail() { echo "FAIL $1" >&2; exit 1; }
pass=0
# wake <name> <failed commit> <git call that must be named>: a failed run just ended (its gap, 600 min, has not passed), and a memo kept for another head.
wake() {
  printf '%s 600 %s %s\n' "$(($(date +%s) * 1000))" "$2" "$2" > "$state/last"; printf '%s %s -\n' "$2" "$unknown" > "$state/retry"
  cp "$state/last" "$T/last.before"; cp "$state/retry" "$T/retry.before"
  local code=0; (cd apps/demo && deno run -A release-cron/release-cron.ts demo run > "$T/out" 2>&1) || code=$?
  [ "$code" -eq 0 ] || { cat "$T/out" >&2; fail "$1: the wake must exit 0, not $code"; }
  grep -qE " demo: main could not be read \($3 \(exit [0-9]+\): .+\): the gap is waited\$" "$T/out" || { cat "$T/out" >&2; fail "$1: the line names $3"; }
  # The drivers' outcome pattern (.github/cd/release-cron.sh, ~/.claude/bin/release-cron-session.sh): the line must not match it.
  ! grep -qE "[0-9]{4}-[0-9]{2}-[0-9]{2}T[^ ]+ demo (released|skipped|failed|stopped|dry)( .*)?$" "$T/out" || fail "$1: the line must not be an outcome line"
  cmp -s "$state/last" "$T/last.before" || fail "$1: last is as it was"
  cmp -s "$state/retry" "$T/retry.before" || fail "$1: retry is as it was"
  [ ! -e "$state/lock" ] || fail "$1: the lock is released"
  [ ! -e "$state/runs.jsonl" ] || fail "$1: no run is recorded"
  pass=$((pass + 1))
}
# no origin at all: ls-remote fails
wake "a failed ls-remote" "$sha" "git ls-remote"
# origin answers, and the fetch cannot write FETCH_HEAD
git remote add origin "$T/origin.git"; mkdir .git/FETCH_HEAD
wake "a failed fetch" "$sha" "git fetch"
# the fetch works, and the failed commit is not one git knows
rmdir .git/FETCH_HEAD
wake "a failed diff" "$unknown" "git diff"
echo "origin_test.sh: $pass passed"
