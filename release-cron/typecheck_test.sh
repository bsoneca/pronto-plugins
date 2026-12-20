#!/usr/bin/env bash
# Type-checks the driver as an app's copy is laid out (PRONTO-992): bash release-cron/typecheck_test.sh (deno; no network beyond deno's own cache). release-cron.ts imports the scenario harness
# from ../tests/scenarios/, which only exists in an app (pronto-plugins keeps it in harness/files/), so the check runs in a scratch app: the driver, its rules and the harness' scenarios folder.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/release-cron" "$T/tests"
cp "$here/release-cron.ts" "$here/cron.js" "$here/causes.js" "$T/release-cron/"
cp -R "$here/../harness/files/tests/scenarios" "$T/tests/scenarios"
# Include both shared modules imported by the scenario selector.
cp "$here/../harness/files/tests/impact.js" "$T/tests/"
mkdir -p "$T/tests/unit" && cp "$here/../harness/files/tests/unit/select.js" "$T/tests/unit/select.js"
cd "$T"
deno check --no-config release-cron/release-cron.ts release-cron/cron.js release-cron/causes.js
echo "ok release-cron type-checks"
