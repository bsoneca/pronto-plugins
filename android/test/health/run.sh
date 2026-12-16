#!/bin/sh
# Runs the Health Connect scenario on an Android 14 or later emulator: the reader fixture is written into a
# scratch app as an app gets the Android host (bin/pronto-android), tested on the JVM, bundled and built;
# the writer is built in two packages and each inserts its made-up records. Needs the toolchain on PATH
# (the app's mise: JDK, Android SDK, Gradle, Deno, cue) and one emulator selected by ANDROID_SERIAL, with no
# data of these packages worth keeping.
#   android/test/health/run.sh <scratch-dir> <omnishell-dir>
set -eu
here=$(cd "$(dirname "$0")/../../.." && pwd)
app=$1
omnishell=$2
: "${ANDROID_SERIAL:?name the emulator in ANDROID_SERIAL}"
adb=${ADB:-adb}
type=${PRONTO_ANDROID_BUILD:-debug}
Type=$(printf %s "$type" | awk '{print toupper(substr($0,1,1)) substr($0,2)}')
mkdir -p "$app"
cp -R "$here/android/test/health/reader/." "$app/"
"$here/bin/pronto-android" "$app" healthreader Health https://health.invalid
(cd "$here/android/test/health/writer" && gradle --console=plain :app:assembleDebug)
(cd "$app" && deno run -A --no-lock android/terminal/bundle.ts "$omnishell")
(cd "$app/android" && gradle --console=plain :app:testDebugUnitTest ":app:assemble$Type")
for who in read other; do
	id=dev.pronto.health.writer
	[ "$who" = read ] || id=$id.other
	"$adb" uninstall "$id" >/dev/null 2>&1 || true
	"$adb" install "$here/android/test/health/writer/app/build/outputs/apk/$who/debug/app-$who-debug.apk"
	for p in SLEEP RESTING_HEART_RATE HEART_RATE_VARIABILITY EXERCISE HEART_RATE DISTANCE; do
		"$adb" shell pm grant "$id" "android.permission.health.WRITE_$p"
	done
	"$adb" logcat -c
	"$adb" shell am start -W -n "$id/dev.pronto.health.writer.WriteActivity" >/dev/null
	i=0
	until "$adb" logcat -d -s healthwriter:* | grep -q "inserted 6"; do
		i=$((i + 1))
		[ $i -lt 30 ] || { "$adb" logcat -d -s healthwriter:* >&2; exit 1; }
		sleep 1
	done
done
# Health Connect greets its first visitor before it shows any app's permission dialog: that greeting is
# passed once here, as emulator.sh enrolls a fingerprint once. A device already greeted shows no button.
"$adb" shell am start -W -a android.health.connect.action.HEALTH_HOME_SETTINGS >/dev/null
i=0
while [ $i -lt 10 ]; do
	"$adb" shell uiautomator dump /sdcard/pronto-ui.xml >/dev/null
	xy=$("$adb" exec-out cat /sdcard/pronto-ui.xml | tr '>' '\n' | sed -n 's/.*text="Get started".*bounds="\[\([0-9]*\),\([0-9]*\)\]\[\([0-9]*\),\([0-9]*\)\]".*/\1 \2 \3 \4/p' | head -n 1)
	if [ -n "$xy" ]; then
		# shellcheck disable=SC2086
		set -- $xy
		"$adb" shell input tap $((($1 + $3) / 2)) $((($2 + $4) / 2))
		break
	fi
	i=$((i + 1))
	sleep 1
done
"$adb" shell input keyevent KEYCODE_HOME
cd "$app"
PRONTO_ANDROID_HEALTH_ORIGINS=dev.pronto.health.writer \
	deno run -A --no-lock android/terminal/scenarios.ts dev.pronto.healthreader "android/app/build/outputs/apk/$type/app-$type.apk" https://health.invalid scenarios/health.cue
