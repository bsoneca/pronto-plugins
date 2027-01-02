#!/bin/sh
# Installs the cue memory budget on this machine, once, and again after a change here: the cue
# wrapper, slot.ts beside it (the harness's tests/slot.ts, the same file as every app's) and the
# watchdog, in
# ~/.local/share/pronto/cue-budget; that folder in the global mise config's env._.path, which mise
# puts ahead of every tool, so every `cue` run through mise on the machine (every app, every
# repository, Studio's builds and the CI runners alike, with nothing in any app) is the wrapper;
# and the watchdog's launchd job, dev.pronto.cue-watchdog, every 10 s. README.md says how they work.
#
#   bin/pronto-machine install            install or update (this file)
#   bin/pronto-machine remove             take it all out again
set -eu
here=$(cd "$(dirname "$0")" && pwd)
dest="$HOME/.local/share/pronto/cue-budget"
mise_config=${MISE_GLOBAL_CONFIG_FILE:-$HOME/.config/mise/config.toml}
label=dev.pronto.cue-watchdog
plist="$HOME/Library/LaunchAgents/$label.plist"
line="_.path = [\"$dest\"]"

if [ "${1:-}" = --remove ]; then
  # The plain cue's script (plain-cue.sh) calls the wrapper removed below: it goes first, Homebrew's cue back.
  # Exit 3: nothing of its own to undo (no script there, or a cue that is not ours). Any other failure stops here, before the budget goes.
  # Only when it has a script of its own there (or one set aside): a cue someone unlinked on purpose is not linked back.
  hs=0; sh "$here/plain-cue.sh" --has-script || hs=$?
  case $hs in
    0)
      rc=0; sh "$here/plain-cue.sh" --remove || rc=$?
      if [ "$rc" != 0 ] && [ "$rc" != 3 ]; then echo "cue-budget: the plain cue could not be put back (above): the budget stays, since the script at the plain cue's name needs it; fix that and run this again" >&2; exit 1; fi ;;
    3) ;;
    *) echo "cue-budget: could not tell whether a plain cue script stands at Homebrew's cue name (exit $hs, above): the budget stays, since that script needs it; fix that and run this again" >&2; exit 1 ;;
  esac
  launchctl bootout "gui/$(id -u)/$label" 2>/dev/null || true
  rm -f "$plist"
  if [ -f "$mise_config" ]; then grep -vxF "$line" "$mise_config" > "$mise_config.tmp" && mv "$mise_config.tmp" "$mise_config"; fi
  rm -rf "$dest"
  echo "cue-budget: removed"
  exit 0
fi

# Optional --cue-mem-gb <GB> writes ~/.config/pronto/cue-mem-gb so every process (shells, launchd runners, cue wrapper)
# reads the lowered budget (e.g. 52 GB when a 12 GiB factory VM is enabled on a 128 GiB Mac).
cue_mem_file="${PRONTO_CUE_MEM_FILE:-$HOME/.config/pronto/cue-mem-gb}"
if [ "${1:-}" = --cue-mem-gb ]; then
  val="${2:-}"
  if ! awk -v v="$val" 'BEGIN { exit !(v ~ /^[0-9]+(\.[0-9]+)?$/ && (v + 0) > 0) }'; then
    echo "cue-budget: --cue-mem-gb needs a positive number (got '${val}')" >&2
    exit 2
  fi
  mkdir -p -m 700 "$(dirname "$cue_mem_file")"
  tmp_mem="${cue_mem_file}.tmp.$$"
  printf '%s\n' "$val" > "$tmp_mem"
  chmod 600 "$tmp_mem"
  mv "$tmp_mem" "$cue_mem_file"
  echo "cue-budget: wrote $cue_mem_file=$val"
fi

# One pool for the machine (PRONTO-774): a shell startup file that exports STACK_POOL or STACK_BUDGET makes
# every login shell claim from a second pool, so the gates in it never see the launchd jobs' holders.
# The owner's files are not edited here: the install says which line to drop and stops.
for d in "$HOME" "${ZDOTDIR:-$HOME}"; do
  for f in .zshenv .zprofile .zshrc .zlogin .bash_profile .bash_login .bashrc .profile; do
    if [ -f "$d/$f" ] && grep -nE '^[^#]*STACK_(POOL|BUDGET)=' "$d/$f" >&2; then
      echo "cue-budget: $d/$f sets STACK_POOL or STACK_BUDGET (lines above); drop them so every shell and job shares the default pool, then run this again" >&2
      exit 1
    fi
  done
done

mkdir -p "$dest" "$HOME/Library/Logs/pronto" "$(dirname "$mise_config")"
# Each copied aside and renamed into place: a cue or a pass running from the old one reads it whole.
put() { cp "$1" "$dest/.$2.new" && chmod "$3" "$dest/.$2.new" && mv "$dest/.$2.new" "$dest/$2"; }
# vetted.ts first: the wrapper (cue) hands vetted.ts the file its fingerprint goes to, and a new cue must never run beside an older vetted.ts.
put "$here/vetted.ts" vetted.ts 644
put "$here/cue" cue 755
put "$here/watchdog.sh" watchdog.sh 755
put "$here/slot.ts" slot.ts 644

# The global mise config: its [env] gets the wrapper's folder on the PATH.
if ! grep -qxF "$line" "$mise_config" 2>/dev/null; then
  if [ ! -s "$mise_config" ]; then
    printf '[env]\n%s\n' "$line" > "$mise_config"
  elif grep -qE '^_\.path|^_ *=|^\[env\._' "$mise_config" || ! grep -qx '\[env\]' "$mise_config"; then
    echo "cue-budget: $mise_config has its own env PATH or no [env] table; add this under [env] by hand: $line" >&2
    exit 1
  else
    awk -v l="$line" '{ print } $0 == "[env]" { print l }' "$mise_config" > "$mise_config.tmp" && mv "$mise_config.tmp" "$mise_config"
  fi
fi

sed -e "s|__DIR__|$dest|g" -e "s|__HOME__|$HOME|g" "$here/$label.plist" > "$plist"
launchctl bootout "gui/$(id -u)/$label" 2>/dev/null || true
# bootout returns before the job is gone: bootstrap again until it takes.
for _ in 1 2 3 4 5; do launchctl bootstrap "gui/$(id -u)" "$plist" 2>/dev/null && break; sleep 1; done
launchctl print "gui/$(id -u)/$label" > /dev/null
echo "cue-budget: installed in $dest; mise's PATH from $mise_config; watchdog $label every 10 s, its log ~/Library/Logs/pronto/cue-watchdog.log"
