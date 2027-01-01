#!/bin/sh
# The one device launch@android runs on: ANDROID_SERIAL names it (adb reads it too), and none need be named when only
# one is connected. Among several it does not choose: a phone on a cable would get the build meant for an emulator.
set -eu
listed=$("$ANDROID_HOME/platform-tools/adb" devices)
ready=$(printf '%s\n' "$listed" | awk '$2 == "device" { print $1 }')
serial=${ANDROID_SERIAL:-}
if [ -n "$serial" ]; then
  if printf '%s\n' "$ready" | grep -qxF -- "$serial"; then exit 0; fi
  echo "launch@android: ANDROID_SERIAL is $serial, which is not a connected device that is ready." >&2
else
  case $(printf '%s' "$ready" | grep -c .) in
    0) echo "launch@android: no device is connected. Start an emulator or connect a phone." >&2; exit 1 ;;
    1) exit 0 ;;
  esac
  echo "launch@android: several devices are connected. Name one: ANDROID_SERIAL=<serial> ./saytw launch@android" >&2
fi
echo "Connected:" ${ready:-none} >&2
exit 1
