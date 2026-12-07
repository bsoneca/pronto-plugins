#!/bin/sh
# The journeys host needs the app's pronto to be 1.1.0 or later: its collector is the peer of the
# app's service, in the `{peer, port}` form of an entrypoint's env. pronto 1.1.0 is the first release on
# bayt 0.71.0, whose schema accepts that form; 1.0.10's bayt 0.68.2 rejects it, and on 0.14.0 `cue vet`
# fails with "PRONTO_UPSTREAM_JOURNEYS_COLLECTOR: field not allowed".
#   journeys/min-pronto.sh <app-dir>   exits 2 with a message when the app's newest pronto pin is older
#                                      than that, or cue.mod/module.cue cannot be read; an app that names
#                                      no pronto passes.
# CUE reads the module file (its deps, whatever their layout or comments), with the plugin's own cue, run
# from the plugin's folder (never the app's: an app on a newer CUE language would stop it there).
set -eu
here=$(cd "$(dirname "$0")/.." && pwd)
app=$(cd "$1" && pwd)
module="$app/cue.mod/module.cue"
[ -f "$module" ] || exit 0
cd "$here"
# A second file gives `deps` its default, so a module that names no dependency reads as none.
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
printf 'deps: *{} | {...}\n' > "$tmp/deps.cue"
expr='[for k, d in deps if k =~ "^github\\.com/bonisoft3/pronto@v[0-9]+$" {k + " " + d.v}]'
if [ -n "${PRONTO_JOURNEYS_CUE:-}" ]; then
	pins=$("$PRONTO_JOURNEYS_CUE" export "$module" "$tmp/deps.cue" -e "$expr" --out json 2>"$tmp/err") || pins=""
else
	pins=$("$here/saytw" --script tools.nu cue export "$module" "$tmp/deps.cue" -e "$expr" --out json 2>"$tmp/err") || pins=""
fi
if [ -z "$pins" ]; then
	echo "pronto-journeys: cannot read the dependencies in $module (the app's pronto needs to be 1.1.0 or later); cue said:" >&2
	cat "$tmp/err" >&2
	exit 2
fi
# One pin per line, `"<module> v<version>",`: the newest wins.
best=""
bad=""
for pin in $(printf '%s\n' "$pins" | sed -n 's/^[[:space:]]*"[^ ]* v\([^"]*\)",\{0,1\}$/\1/p'); do
	a=${pin%%.*}
	rest=${pin#*.}
	b=${rest%%.*}
	case "$a$b" in
	*[!0-9]* | "") bad=$pin; continue ;;
	esac
	if [ -z "$best" ]; then best=$pin; continue; fi
	ba=${best%%.*}
	brest=${best#*.}
	bb=${brest%%.*}
	if [ "$a" -gt "$ba" ] || { [ "$a" -eq "$ba" ] && [ "$b" -gt "$bb" ]; }; then best=$pin; fi
done
if [ -z "$best" ]; then
	[ -z "$bad" ] && exit 0
	echo "pronto-journeys: cannot read the app's pronto version ($bad) in $module: it needs 1.1.0 or later" >&2
	exit 2
fi
a=${best%%.*}
rest=${best#*.}
b=${rest%%.*}
if [ "$a" -gt 1 ] || { [ "$a" -eq 1 ] && [ "$b" -ge 1 ]; }; then exit 0; fi
echo "pronto-journeys: this app's pronto is $best, which cannot run the journeys collector beside its own: update it to 1.1.0 or later (its .mise.toml and cue.mod/module.cue), generate, then run this again" >&2
exit 2
