#!/bin/sh
# Writes the gallery, a plain web page with one element per thing the card can hold, into a scratch app,
# builds it with the React Native host and checks it on one emulator (ANDROID_SERIAL). Needs Node 22.11 or newer
# and the app toolchain on PATH (JDK, Android SDK, Gradle, Node, Deno, cue, python3).
#   react-native/test/gallery.sh <new-scratch-dir> <omnishell-dir> [divkit]
# With `divkit` it builds the default Android host, needs no bundle, and checks only the layout and that the packaged pictures are drawn.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
scratch=$1
omnishell=$2
host=${3:-react-native}
mkdir "$scratch"
# The web shell around the page is the Health Connect fixture's.
cp -R "$here/../../android/test/health/reader" "$scratch/web"
rm -r "$scratch/web/android" "$scratch/web/scenarios" "$scratch/web/shell/screens" "$scratch/web/shell/hatches"
cp -R "$here/gallery/." "$scratch/web/"
sed 's/health/gallery/g; s/Health/Gallery/g' "$here/../../android/test/health/reader/shell/shell.json" >"$scratch/web/shell/shell.json"
# A second page, for what the host does when the page changes, and one of the parts an app's page is made of.
node -e 'const fs = require("node:fs"), file = process.argv[1], shell = JSON.parse(fs.readFileSync(file)), [route] = shell.routes;
shell.routes.push({ ...route, path: "/second", screen: "second", nav: { ...route.nav, strip: false }, hatches: [], files: { ...route.files, html: "shell/screens/second.html", css: "shell/screens/second.css" } });
shell.routes.push({ ...route, path: "/parts", screen: "parts", nav: { ...route.nav, strip: false }, hatches: ["parts"], files: { ...route.files, html: "shell/screens/parts.html", css: "shell/screens/parts.css" } });
shell.hostDom.parts = { src: "shell/hatches/parts.js", note: "waits for its pictures" };
fs.writeFileSync(file, JSON.stringify(shell))' "$scratch/web/shell/shell.json"
sed 's/health/gallery/g' "$here/../../android/test/health/reader/messages/en.json" >"$scratch/web/messages/en.json"
if [ "$host" = divkit ]; then
  cp -R "$scratch/web" "$scratch/app"
  "$here/../../bin/pronto-android" "$scratch/app" gallery Gallery
else
  node "$here/../prepare.cjs" "$scratch/web" "$scratch/app" gallery Gallery
fi
cd "$scratch/app"
cp -R "$here/gallery/scenarios" .
deno run -A --no-lock android/terminal/bundle.ts "$omnishell"
(cd android && gradle --console=plain --max-workers=2 :app:testDebugUnitTest :app:assembleDebug)
apk=android/app/build/outputs/apk/debug/app-debug.apk
deno run -A --no-lock android/terminal/scenarios.ts dev.pronto.gallery "$apk" https://gallery.invalid scenarios/gallery.cue
python3 "$here/gallery.py" "$scratch" "$host"
