#!/bin/sh
# Runs the bridge scenarios on an emulator with a back camera: a small app with native code of its own
# (app/android/bridges) is written into a scratch folder, given the Android host (bin/pronto-android), tested on
# the JVM, bundled and built. Needs the toolchain on PATH (the app's mise: JDK, Android SDK, Gradle, Deno, cue, jq)
# and one emulator selected by ANDROID_SERIAL.
#   android/test/bridge/run.sh <new-scratch-dir> <omnishell-dir>
set -eu
here=$(cd "$(dirname "$0")/../../.." && pwd)
app=$1
omnishell=$2
: "${ANDROID_SERIAL:?name the emulator in ANDROID_SERIAL}"
type=${PRONTO_ANDROID_BUILD:-debug}
Type=$(printf %s "$type" | awk '{print toupper(substr($0,1,1)) substr($0,2)}')
mkdir "$app"
# The web shell around the page is the Health Connect fixture's.
reader=$here/android/test/health/reader
mkdir "$app/shell" "$app/messages"
cp "$reader"/shell/*.* "$app/shell/"
sed 's/health/bridge/g; s/Health/Bridge/g' "$reader/shell/shell.json" >"$app/shell/shell.json"
sed 's/health/bridge/g; s/Health/Bridge/g' "$reader/messages/en.json" >"$app/messages/en.json"
cp -R "$here/android/test/bridge/app/." "$app/"
"$here/bin/pronto-android" "$app" bridge Bridge https://bridge.invalid
(cd "$app" && deno run -A --no-lock android/terminal/bundle.ts "$omnishell")
(cd "$app/android" && gradle --console=plain :app:testDebugUnitTest ":app:assemble$Type")
cd "$app"
deno run -A --no-lock android/terminal/scenarios.ts dev.pronto.bridge "android/app/build/outputs/apk/$type/app-$type.apk" https://bridge.invalid scenarios/bridge.cue
