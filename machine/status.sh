#!/bin/sh
# Says whether the cue budget installed on this machine is what this checkout's machine/ would install
# (PRONTO-4466: nothing updates the installed copy, so one installed on 9 Dec still had the pt_BR failure
# #1047 fixed, and every cue on the Mac went through it). Run it from an up-to-date pronto-plugins checkout,
# which is where someone acts on it: it compares each file install.sh copies (cue, slot.ts, vetted.ts,
# watchdog.sh), the watchdog's launchd plist and whether launchd has the job loaded, and prints what differs
# with both hashes and when the installed file was written.
#
#   bin/pronto-machine status        exit 0 current, 1 stale (something differs, is missing or is not loaded),
#                                    3 not installed (no budget folder, or no cue wrapper in it)
#
# CUE_BUDGET_DIR names another installed folder to compare (install.sh always writes the default, which the plist names).
# It also says whether a plain `cue` stands where a process without mise's PATH finds it (PRONTO-3027): on this PATH and in
# CUE_PLAIN_DIRS (default Homebrew's and /usr/local's bin). One that is no budget wrapper claims nothing, so it is stale until
# bin/pronto-machine plain-cue puts the wrapper's front door there (the script, machine/cue-plain, is compared with the checkout's).
set -eu
here=$(cd "$(dirname "$0")" && pwd)
dest=${CUE_BUDGET_DIR:-$HOME/.local/share/pronto/cue-budget}
label=dev.pronto.cue-watchdog
plist="$HOME/Library/LaunchAgents/$label.plist"

sum() { if command -v shasum >/dev/null 2>&1; then shasum -a 256 "$1"; else sha256sum "$1"; fi | cut -c1-8; }
day() { date -r "$1" +%Y-%m-%d 2>/dev/null || echo "?"; }

rev=$(git -C "$here" rev-parse --short HEAD 2>/dev/null || echo "?")
if [ ! -f "$dest/cue" ]; then
  echo "cue-budget: not installed in $dest: run bin/pronto-machine install from this checkout ($rev)"
  exit 3
fi

stale=0
out=
line() { out="$out$(printf '  %-11s %s' "$1" "$2")
"; }

for f in cue slot.ts vetted.ts watchdog.sh; do
  want=$(sum "$here/$f")
  if [ ! -f "$dest/$f" ]; then
    stale=1; line "$f" "missing (checkout $want)"
  elif [ "$(sum "$dest/$f")" = "$want" ]; then
    line "$f" "same $want"
  else
    stale=1; line "$f" "differs: installed $(sum "$dest/$f") (written $(day "$dest/$f")), checkout $want"
  fi
done

# The watchdog's job, where there is a launchd: its plist as install.sh renders it, and whether the job is loaded.
if command -v launchctl >/dev/null 2>&1; then
  if [ ! -f "$plist" ]; then
    stale=1; line plist "missing ($plist)"
  elif sed -e "s|__DIR__|$HOME/.local/share/pronto/cue-budget|g" -e "s|__HOME__|$HOME|g" "$here/$label.plist" | cmp -s - "$plist"; then
    line plist "same"
  else
    stale=1; line plist "differs from what install.sh writes (written $(day "$plist"))"
  fi
  if launchctl print "gui/$(id -u)/$label" >/dev/null 2>&1; then line launchd "$label loaded"; else stale=1; line launchd "$label not loaded"; fi
else
  line launchd "no launchctl here: the watchdog is not checked"
fi

filesstale=$stale
# The plain cue: every cue a process can reach by name outside mise. A budget wrapper (marked on its second line) or mise's
# shims (which the wrapper starts again through mise exec) are fine; the plain-cue script must be the checkout's.
plain=0
wrapped=0
seen=:
set -f; IFS=:
for d in $PATH:${CUE_PLAIN_DIRS-/opt/homebrew/bin:/usr/local/bin}; do
  [ -n "$d" ] || continue
  case "$seen" in *":$d:"*) continue ;; esac
  seen="$seen$d:"
  case "$d" in */mise/shims) continue ;; "$dest") wrapped=1; continue ;; esac
  [ -f "$d/cue" ] && [ -x "$d/cue" ] || continue
  # The tool's own cue under mise's installs stands behind the wrapper on a mise PATH: it is what the wrapper runs.
  case "$d" in */mise/installs/*) [ "$wrapped" = 1 ] && continue ;; esac
  if head -n 2 "$d/cue" | grep -q "^# cue, through the machine's memory budget"; then
    wrapped=1
    if ! grep -q '^# plain-cue shim' "$d/cue"; then line "plain cue" "$d/cue is a budget wrapper"
    elif cmp -s "$here/cue-plain" "$d/cue"; then line "plain cue" "$d/cue same $(sum "$here/cue-plain")"
    else stale=1; plain=1; line "plain cue" "$d/cue differs from the checkout's cue-plain: installed $(sum "$d/cue"), checkout $(sum "$here/cue-plain")"
    fi
  else
    stale=1; plain=1; line "plain cue" "$d/cue is not budgeted: a process without mise's PATH runs it claiming nothing"
  fi
done
unset IFS; set +f
[ "$plain" = 1 ] || case "$out" in *"plain cue"*) ;; *) line "plain cue" "none outside mise" ;; esac

if [ "$stale" = 1 ]; then
  if [ "$filesstale" = 1 ]; then
    echo "cue-budget: stale against machine/ at $rev ($dest): run bin/pronto-machine install from an up-to-date checkout"
    [ "$plain" = 0 ] || echo "cue-budget: and a plain cue outside mise is not the budget's wrapper: then run bin/pronto-machine plain-cue (undo: plain-cue --remove)"
  else
    echo "cue-budget: files current with machine/ at $rev ($dest), but a plain cue is not budgeted: run bin/pronto-machine plain-cue from this checkout (undo: plain-cue --remove)"
  fi
  printf '%s' "$out"
  exit 1
fi
echo "cue-budget: current with machine/ at $rev ($dest)"
printf '%s' "$out"
