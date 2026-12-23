#!/bin/sh
# Makes the plain `cue` of this Mac the memory budget's wrapper (PRONTO-3027), or puts Homebrew's back.
# A process whose PATH has no mise finds Homebrew's cue, which claims nothing from the budget. This
# unlinks it (`brew unlink cue`: the keg stays in the Cellar) and writes machine/cue-plain, a small script
# that calls the installed wrapper, at the name Homebrew's link had.
#
#   bin/pronto-machine plain-cue             do it (needs `install` first: the budget and mise)
#   bin/pronto-machine plain-cue --remove    undo it: delete that script, `brew link cue`
#
# It is a command of its own and not part of `install`, which is run again after every change in machine/ and
# must not change Homebrew's files without being asked. CUE_SHIM_DIR names another folder than Homebrew's bin,
# CUE_BUDGET_DIR and MISE_DATA_DIR other budget and mise folders (the shim reads the same).
#
# What it does not take over: a cue the script finds already there that is neither Homebrew's link nor this
# script is left alone and the command stops. A later `brew install cue` or `brew upgrade` cannot put Homebrew's
# link back over this script (brew does not link over a file that is not its own: it errors), and
# `bin/pronto-machine status` says when a plain cue is back.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
budget=${CUE_BUDGET_DIR:-$HOME/.local/share/pronto/cue-budget}
mise_data=${MISE_DATA_DIR:-$HOME/.local/share/mise}
marker="^# cue, through the machine's memory budget"

brew=$(command -v brew 2>/dev/null || true)
[ -n "$brew" ] || { [ -x /opt/homebrew/bin/brew ] && brew=/opt/homebrew/bin/brew; } || true
dir=${CUE_SHIM_DIR:-}
if [ -z "$dir" ]; then
  [ -n "$brew" ] || { echo "plain-cue: no brew here, and no CUE_SHIM_DIR naming the folder of the plain cue" >&2; exit 1; }
  dir=$("$brew" --prefix)/bin
fi
target=$dir/cue
# HOMEBREW_NO_AUTO_UPDATE: a link and an unlink need no update, and a slow one holds the command.
brewcmd() { HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_ANALYTICS=1 "$brew" "$@"; }
ours() { [ -f "$1" ] && [ ! -L "$1" ] && head -n 2 "$1" | grep -q "$marker"; }

if [ "${1:-}" = --remove ]; then
  if [ ! -e "$target" ] && [ ! -L "$target" ]; then echo "plain-cue: no script at $target; nothing changed"; exit 0; fi
  if [ -L "$target" ]; then
    case "$(readlink "$target")" in */Cellar/cue/*/bin/cue) echo "plain-cue: Homebrew's cue is linked at $target already; nothing changed"; exit 0 ;; esac
  fi
  ours "$target" || { echo "plain-cue: $target is not the script this installs; left alone" >&2; exit 1; }
  rm -f "$target"
  if [ -n "$brew" ] && [ -n "$(brewcmd list --versions cue 2>/dev/null)" ]; then
    brewcmd link cue
    echo "plain-cue: removed; Homebrew's cue is linked at $target again (unbudgeted)"
  else
    echo "plain-cue: removed; $target is gone and Homebrew has no cue to link (brew install cue puts one back)"
  fi
  exit 0
fi

[ -z "${1:-}" ] || { echo "usage: pronto-machine plain-cue [--remove]" >&2; exit 2; }
[ -x "$budget/cue" ] || { echo "plain-cue: the budget is not installed ($budget/cue): run bin/pronto-machine install first" >&2; exit 1; }
[ -x "$dir/../opt/cue/bin/cue" ] || [ -e "$mise_data/shims/cue" ] || { echo "plain-cue: no cue to run behind the budget: Homebrew's keg ($dir/../opt/cue/bin/cue) and mise's shim ($mise_data/shims/cue) are both missing" >&2; exit 1; }

unlinked=
if [ -L "$target" ]; then
  case "$(readlink "$target")" in
    */Cellar/cue/*/bin/cue) ;;
    *) echo "plain-cue: $target is a link that is not Homebrew's cue ($(readlink "$target")); left alone" >&2; exit 1 ;;
  esac
  [ -n "$brew" ] || { echo "plain-cue: $target is Homebrew's cue and there is no brew to unlink it" >&2; exit 1; }
  brewcmd unlink cue
  unlinked=1
elif [ -e "$target" ]; then
  ours "$target" || { echo "plain-cue: $target is neither Homebrew's cue nor the script this installs; left alone" >&2; exit 1; }
fi

mkdir -p "$dir"
cp "$here/cue-plain" "$dir/.cue.new" && chmod 755 "$dir/.cue.new" && mv "$dir/.cue.new" "$target"

# The proof, before it is left in place: `cue version` evaluates nothing, so it runs at once, through the
# script, the wrapper and mise, and prints cue's own version.
if ! "$target" version >/dev/null 2>&1; then
  rm -f "$target"
  [ -z "$unlinked" ] || brewcmd link cue
  echo "plain-cue: $target version failed through the budget; put back as it was" >&2
  exit 1
fi
echo "plain-cue: $target is the budget's wrapper now (Homebrew's cue stays in its Cellar, unlinked)"
echo "plain-cue: to undo: bin/pronto-machine plain-cue --remove  (deletes $target, runs: brew link cue)"
