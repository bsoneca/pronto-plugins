#!/usr/bin/env bash
# Checks that an app's run fetches main into a ref of its own (PRONTO-962): bash release-cron/fetchref_test.sh (deno, git; no network). Another git (a person's fetch, another app's run) holds the
# lock of refs/remotes/origin/main in the shared repository: the run must still take its checkout at main, because it writes refs/release-cron/<app>/main alone and never origin/*. Run as an app's copy is,
# in a scratch repository whose origin is a bare clone, with a fresh mktemp HOME and RELEASE_ACTIVE, a stub `mise` that answers the app's config and stub release and serving commands, and
# RELEASE_CRON_NO_BISECT=1: it never reads or writes the real state directory (~/.cache/pronto/release-cron), and nothing is released.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
cd "$T"; git init -q -b main repo; cd repo; mkdir -p apps/demo/release-cron apps/demo/tests/scenarios
cp "$here/release-cron.ts" "$here/causes.js" "$here/cron.js" apps/demo/release-cron/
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
[ "$(git --git-dir .git rev-parse refs/release-cron/demo/main)" = "$head" ] || fail "the app's own ref is at main"
[ ! -e .git/refs/remotes/origin/main ] || fail "origin/main was never written"
echo "fetchref_test.sh: 1 passed"
