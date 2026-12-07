#!/bin/sh
# The journeys host needs the app's pronto to be 1.1.0 or later: its collector is the peer of the
# app's service, in the `{peer, port}` form of an entrypoint's env, which a pronto before 1.1.0 does
# not take (on 0.14.0 `cue vet` fails with "PRONTO_UPSTREAM_JOURNEYS_COLLECTOR: field not allowed").
# Only 0.14.0 was run; 1.1.0 is the version docs/intents.md names for the form.
#   journeys/min-pronto.sh <app-dir>   exits 2 with a message when the pin is older (or unreadable);
#                                      an app whose cue.mod names no pronto passes.
set -eu
module="$1/cue.mod/module.cue"
[ -f "$module" ] || exit 0
pin=$(awk '/"github\.com\/bonisoft3\/pronto@v[01]"/ { f = 1 } f && /v:/ { if (match($0, /"v[^"]*"/)) print substr($0, RSTART + 2, RLENGTH - 3); exit }' "$module")
[ -n "$pin" ] || exit 0
a=${pin%%.*}
rest=${pin#*.}
b=${rest%%.*}
case "$a$b" in
*[!0-9]* | "") echo "pronto-journeys: cannot read the app's pronto version ($pin) in $module: it needs 1.1.0 or later" >&2; exit 2 ;;
esac
if [ "$a" -gt 1 ] || { [ "$a" -eq 1 ] && [ "$b" -ge 1 ]; }; then exit 0; fi
echo "pronto-journeys: this app's pronto is $pin, which cannot run the journeys collector beside its own: update it to 1.1.0 or later (its .mise.toml and cue.mod/module.cue), generate, then run this again" >&2
exit 2
