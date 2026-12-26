#!/usr/bin/env bash
# Run in the generated web-only counter after build@android. Compare to the
# original fixture, not the build directory the generator could have changed.
set -euo pipefail
web=$(dirname "$0")/../../examples/hello-android
apk=android/app/build/outputs/apk/debug/app-debug.apk

for file in index.html screens/counter.html screens/counter.css handlers/count.js; do
  unzip -p "$apk" "assets/$file" | cmp "$web/shell/$file" -
done
unzip -p "$apk" assets/messages/en.json | cmp "$web/messages/en.json" -
unzip -p "$apk" assets/shell.json | jq -se --slurpfile web "$web/shell/shell.json" '. == $web' >/dev/null
unzip -p "$apk" assets/terminal.js | cmp android/app/build/generated/terminal/terminal.js -
if unzip -Z1 "$apk" | grep -Fx 'assets/screen.js'; then
  echo 'The terminal must use the web screens, not a vault screen.' >&2
  exit 1
fi
