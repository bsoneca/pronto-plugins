#!/usr/bin/env bash
# Checks release-cron's pause and resume verbs against a publisher (PRONTO-2540, PRONTO-2575): bash release-cron/pause_test.sh (deno; no network). The script is run as an app's copy is, from a
# scratch git repository with stand-ins for what an app provides (the scenarios' select.ts and verdict.ts) and a `.github/cd/publish-driver.sh` that succeeds or fails.
set -euo pipefail
unset RELEASE_CRON_PUBLISH RELEASE_CRON_REF RELEASE_CRON_AGAIN PRONTO_REHEARSE_AS GH_TOKEN GITHUB_TOKEN   # nothing ambient: a real publisher, ref, account or token must never reach a case
here=$(cd "$(dirname "$0")" && pwd)
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
cd "$T"; git init -q .; mkdir -p apps/demo/release-cron apps/demo/tests/scenarios .github/cd
cp "$here/causes.js" "$here/cron.js" apps/demo/release-cron/
# The script runs as a scratch copy whose latch folder is a path in $T (never /Library/pronto-cd/pause: the result must not depend on whether this machine has it, and nothing in the environment moves the real one).
sed "s|^const latchDir = \"/Library/pronto-cd/pause\";|const latchDir = \"$T/latch/pause\";|" "$here/release-cron.ts" > apps/demo/release-cron/release-cron.ts
grep -q "^const latchDir = \"$T/latch/pause\";" apps/demo/release-cron/release-cron.ts || { echo "FAIL the scratch copy's latch folder was not replaced" >&2; exit 1; }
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
grep -q "paused locally, NOT published to the other drivers" "$T/out" && [ -e "$state/paused" ] || fail "an unpublishable pause keeps the local pause"; pass=$((pass + 1))
rm -f "$state/paused"
printf '#!/bin/sh\nexit 0\n' > $pub; verb pause >/dev/null || fail "a pause with a working publisher"; printf '#!/bin/sh\nexit 1\n' > $pub
if verb resume >"$T/out"; then fail "a resume whose publisher fails must fail"; fi
[ -e "$state/paused" ] || fail "an unpublishable resume leaves the app paused"; pass=$((pass + 1))
grep -q "resume undone" "$T/out" && grep -q "drivers may disagree" "$T/out" || fail "a resume whose republish also fails says the drivers may disagree"; pass=$((pass + 1))
# a publisher that changes a marker, then fails: the undo publishes the restored state again, and the publisher sees the local state each time
printf '#!/bin/sh\nif [ -e "$HOME/.cache/pronto/release-cron/demo/paused" ]; then echo paused >> "$HOME/seen.log"; else echo free >> "$HOME/seen.log"; fi\necho x >> "$HOME/marker"\nexit 1\n' > $pub
rm -f "$HOME/seen.log" "$HOME/marker"
if verb resume >"$T/out"; then fail "a half-publishing resume must fail"; fi
[ "$(cat "$HOME/seen.log")" = "free
paused" ] && [ "$(wc -l < "$HOME/marker")" -eq 2 ] && [ -e "$state/paused" ] || fail "after a partial publish the restored state is published again"; pass=$((pass + 1))
# a publisher that fails the first time and works the second: no warning
printf '#!/bin/sh\nn=$(cat "$HOME/n" 2>/dev/null || echo 0); echo $((n + 1)) > "$HOME/n"; [ "$n" -ge 1 ]\n' > $pub
rm -f "$HOME/n"
if verb resume >"$T/out"; then fail "a resume whose first publish fails must fail"; fi
grep -q "resume undone" "$T/out" && ! grep -q "drivers may disagree" "$T/out" || fail "a republish that works leaves no warning"; pass=$((pass + 1))
# RELEASE_CRON_PUBLISH: set and present, missing, relative, empty
printf '#!/bin/sh\necho env "$1" > "$HOME/pub.log"\n' > "$T/envpub.sh"; chmod +x "$T/envpub.sh"
rm -f "$pub" "$state/paused"
(cd apps/demo && RELEASE_CRON_PUBLISH="$T/envpub.sh" deno run -A release-cron/release-cron.ts demo pause 2>&1) | grep -q "paused (published)" && [ "$(cat "$HOME/pub.log")" = "env demo" ] || fail "RELEASE_CRON_PUBLISH is run"; pass=$((pass + 1))
(cd "$T" && RELEASE_CRON_PUBLISH=envpub.sh deno run -A apps/demo/release-cron/release-cron.ts demo resume 2>&1) | grep -q "resumed (published)" || fail "a relative RELEASE_CRON_PUBLISH is made absolute"; pass=$((pass + 1))
rc=0; (cd apps/demo && RELEASE_CRON_PUBLISH="$T/nope.sh" deno run -A release-cron/release-cron.ts demo pause >"$T/out" 2>&1) || rc=$?
[ "$rc" = 2 ] && grep -q "does not exist" "$T/out" && [ ! -e "$state/paused" ] || fail "a missing RELEASE_CRON_PUBLISH exits 2"; pass=$((pass + 1))
(cd apps/demo && RELEASE_CRON_PUBLISH='' deno run -A release-cron/release-cron.ts demo pause 2>&1) | grep -q "paused; runs skip" || fail "an empty RELEASE_CRON_PUBLISH is unset"; pass=$((pass + 1))
verb resume >/dev/null
rm -f "$pub" "$state/paused"
verb pause | grep -q "paused; runs skip" && [ -e "$state/paused" ] || fail "with no publisher a pause is as it was"; pass=$((pass + 1))
echo "pause_test: $pass passed"
