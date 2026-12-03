#!/usr/bin/env bash
# Checks release-cron's pause and resume verbs against a publisher (PRONTO-2540, PRONTO-2575): bash release-cron/pause_test.sh (deno; no network). The script is run as an app's copy is, from a
# scratch git repository with stand-ins for what an app provides (the scenarios' select.ts and verdict.ts) and a `.github/cd/publish-driver.sh` that succeeds or fails.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
cd "$T"; git init -q .; mkdir -p apps/demo/release-cron apps/demo/tests/scenarios .github/cd
cp "$here/release-cron.ts" "$here/causes.js" "$here/cron.js" apps/demo/release-cron/
printf 'export const hotSql=()=>[];export const touched=()=>[];\n' > apps/demo/tests/scenarios/select.ts
printf 'export const readVerdict=()=>null;\n' > apps/demo/tests/scenarios/verdict.ts
git add -A; git -c user.email=t@t -c user.name=t commit -qm x
export HOME=$T/home; mkdir -p "$HOME"; state=$HOME/.cache/pronto/release-cron/demo
pub=.github/cd/publish-driver.sh
verb() { (cd apps/demo && deno run -A release-cron/release-cron.ts demo "$1" 2>&1); }
fail() { echo "FAIL $1" >&2; exit 1; }
pass=0
printf '#!/bin/sh\necho "$1" > "$HOME/pub.log"\n' > $pub; chmod +x $pub
verb pause | grep -q "paused (published)" && [ -e "$state/paused" ] && [ "$(cat "$HOME/pub.log")" = demo ] || fail "a pause is written and published"; pass=$((pass + 1))
verb resume | grep -q "resumed (published)" && [ ! -e "$state/paused" ] || fail "a resume is removed and published"; pass=$((pass + 1))
printf '#!/bin/sh\necho nope >&2\nexit 1\n' > $pub
if verb pause >"$T/out"; then fail "a pause whose publisher fails must fail"; fi
grep -q "pause undone" "$T/out" && [ ! -e "$state/paused" ] || fail "an unpublishable pause is undone"; pass=$((pass + 1))
printf '#!/bin/sh\nexit 0\n' > $pub; verb pause >/dev/null; printf '#!/bin/sh\nexit 1\n' > $pub
if verb resume >"$T/out"; then fail "a resume whose publisher fails must fail"; fi
[ -e "$state/paused" ] || fail "an unpublishable resume leaves the app paused"; pass=$((pass + 1))
rm "$pub"; rm -f "$state/paused"
verb pause | grep -q "paused; runs skip" && [ -e "$state/paused" ] || fail "with no publisher a pause is as it was"; pass=$((pass + 1))
echo "pause_test: $pass passed"
