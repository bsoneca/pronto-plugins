#!/bin/sh
# Writes the gallery, a plain web page with one element per thing the card can hold, into a scratch app,
# builds it with the React Native host and checks it on one emulator (ANDROID_SERIAL). Needs `npm run bundle`
# and the app toolchain on PATH (JDK, Android SDK, Gradle, Deno, cue, python3).
#   react-native/test/gallery.sh <new-scratch-dir> <omnishell-dir>
set -eu
here=$(cd "$(dirname "$0")" && pwd)
scratch=$1
omnishell=$2
mkdir "$scratch"
# The web shell around the page is the Health Connect fixture's.
cp -R "$here/../../android/test/health/reader" "$scratch/web"
rm -r "$scratch/web/android" "$scratch/web/scenarios" "$scratch/web/shell/screens" "$scratch/web/shell/hatches"
cp -R "$here/gallery/." "$scratch/web/"
sed 's/health/gallery/g; s/Health/Gallery/g' "$here/../../android/test/health/reader/shell/shell.json" >"$scratch/web/shell/shell.json"
sed 's/health/gallery/g' "$here/../../android/test/health/reader/messages/en.json" >"$scratch/web/messages/en.json"
node "$here/../prepare.cjs" "$scratch/web" "$scratch/app" gallery Gallery
cd "$scratch/app"
cp -R "$here/gallery/scenarios" .
deno run -A --no-lock android/terminal/bundle.ts "$omnishell"
(cd android && gradle --console=plain --max-workers=2 :app:testDebugUnitTest :app:assembleDebug)
apk=android/app/build/outputs/apk/debug/app-debug.apk
deno run -A --no-lock android/terminal/scenarios.ts dev.pronto.gallery "$apk" https://gallery.invalid scenarios/gallery.cue
python3 "$here/gallery.py" "$scratch"
