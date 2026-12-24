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
# script is left alone and the command stops. Homebrew does not link over a file that is not its own (a
# `brew install cue` after an uninstall stops with "Could not symlink"), and `bin/pronto-machine status` says when
# a plain cue is back.
#
# The order keeps a cue at the name at every moment: the script is renamed over Homebrew's link, checked, and only
# then is the link record cleared with `brew unlink cue` (which leaves what is not a symlink alone). A check that
# fails puts the link, or the earlier script, back. Exit 0 done, 1 failed, 2 usage, 3 nothing of its own to undo here.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
budget=${CUE_BUDGET_DIR:-$HOME/.local/share/pronto/cue-budget}
mise_data=${MISE_DATA_DIR:-$HOME/.local/share/mise}
marker="^# cue, through the machine's memory budget"

brew=$(command -v brew 2>/dev/null || true)
[ -n "$brew" ] || { [ -x /opt/homebrew/bin/brew ] && brew=/opt/homebrew/bin/brew; } || true
dir=${CUE_SHIM_DIR:-}
if [ -z "$dir" ]; then
  [ -n "$brew" ] || { echo "plain-cue: no brew here, and no CUE_SHIM_DIR naming the folder of the plain cue; nothing to do" >&2; case "${1:-}" in --remove|--has-script) exit 3 ;; esac; exit 1; }
  dir=$("$brew" --prefix) || { echo "plain-cue: brew --prefix failed (above), so the plain cue's folder is not known; nothing changed" >&2; exit 1; }
  dir=$dir/bin
fi
target=$dir/cue
# HOMEBREW_NO_AUTO_UPDATE: a link and an unlink need no update, and a slow one holds the command.
brewcmd() { HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_ANALYTICS=1 "$brew" "$@"; }
ours() { [ -f "$1" ] && [ ! -L "$1" ] && head -n 2 "$1" | grep -q "$marker"; }

# relink: Homebrew's cue linked at the name again; a failed link says the command to run. It returns 0 only when a cue
# stands at the name, or Homebrew's keg is really gone from the disk (then there is none to link).
keg=$dir/../opt/cue/bin/cue
stands() { [ -e "$target" ] || [ -L "$target" ]; }
relink() {
  listed=$(brewcmd list --versions cue 2>/dev/null) || listed=
  if [ -z "$brew" ] || [ -z "$listed" ]; then
    if [ -e "$keg" ]; then
      echo "plain-cue: Homebrew's keg is on disk ($keg) but brew would not list or link it: run it yourself: brew link cue" >&2
      return 1
    fi
    echo "plain-cue: $target is gone and Homebrew has no cue to link (brew install cue puts one back)"
    return 0
  fi
  brewcmd link cue || { echo "plain-cue: brew link cue failed: run it yourself: brew link cue (add --overwrite if brew names a file in the way)" >&2; return 1; }
  # "Already linked" (a record that says linked, with no link) links nothing: clear the record, link again.
  if ! stands; then
    brewcmd unlink cue >/dev/null 2>&1 || true
    brewcmd link cue || { echo "plain-cue: brew link cue failed: run it yourself: brew unlink cue && brew link cue" >&2; return 1; }
  fi
  stands || { echo "plain-cue: brew linked nothing at $target: run it yourself: brew unlink cue && brew link cue" >&2; return 1; }
  echo "plain-cue: Homebrew's cue is linked at $target again (unbudgeted)"
}

# Whether this command has anything of its own at the name: the script, or one set aside by an interrupted --remove.
# Exit 0 yes; 3 none, or no folder to look in; any other code is an error (brew --prefix failing, say).
if [ "${1:-}" = --has-script ]; then
  if ours "$target" || [ -e "$dir/.cue.removed" ]; then exit 0; fi
  exit 3
fi

if [ "${1:-}" = --remove ]; then
  if [ ! -e "$target" ] && [ ! -L "$target" ]; then
    # Nothing stands at the name: an install of an earlier version stopped between its unlink and its write.
    relink || exit 1
    exit 0
  fi
  if [ -L "$target" ]; then
    case "$(readlink "$target")" in */Cellar/cue/*/bin/cue) echo "plain-cue: Homebrew's cue is linked at $target already; nothing changed"; exit 0 ;; esac
  fi
  ours "$target" || { echo "plain-cue: $target is not the script this installs; left alone" >&2; exit 3; }
  # Set aside, not deleted: a link that fails puts the script back, so a cue stands at the name whatever happens.
  mv "$target" "$dir/.cue.removed"
  if relink; then rm -f "$dir/.cue.removed"; else mv "$dir/.cue.removed" "$target"; echo "plain-cue: the script is back at $target; nothing was undone" >&2; exit 1; fi
  exit 0
fi

[ -z "${1:-}" ] || { echo "usage: pronto-machine plain-cue [--remove]" >&2; exit 2; }
[ -x "$budget/cue" ] || { echo "plain-cue: the budget is not installed ($budget/cue): run bin/pronto-machine install first" >&2; exit 1; }
[ -x "$dir/../opt/cue/bin/cue" ] || [ -e "$mise_data/shims/cue" ] || { echo "plain-cue: no cue to run behind the budget: Homebrew's keg ($dir/../opt/cue/bin/cue) and mise's shim ($mise_data/shims/cue) are both missing" >&2; exit 1; }
# `cue version` evaluates nothing and never claims, so it passes without deno: the wrapper's own deno and slot.ts are checked here.
# The same deno the wrapper runs: the first on the PATH that is a program, not a script named deno (a test's stand-in), else mise's.
deno=
set -f; IFS=:
for d in $PATH; do
  [ -f "$d/deno" ] && [ -x "$d/deno" ] || continue
  [ "$(head -c 2 "$d/deno")" = '#!' ] && continue
  deno=$d/deno; break
done
set +f; unset IFS
[ -n "$deno" ] || deno=$(ls "$HOME"/.local/share/mise/installs/github-denoland-deno/*/deno 2>/dev/null | tail -1 || true)
slot=$budget/cue-budget/slot.ts; [ -f "$slot" ] || slot=$budget/slot.ts
if [ -z "$deno" ] || ! "$deno" --version >/dev/null 2>&1 || [ ! -f "$slot" ]; then
  echo "plain-cue: the wrapper would run every evaluation unbudgeted: it needs deno (found: ${deno:-none}) and slot.ts ($slot); nothing changed" >&2
  exit 1
fi

origlink=
if [ -L "$target" ]; then
  case "$(readlink "$target")" in
    */Cellar/cue/*/bin/cue) origlink=$(readlink "$target") ;;
    *) echo "plain-cue: $target is a link that is not Homebrew's cue ($(readlink "$target")); left alone" >&2; exit 1 ;;
  esac
  [ -n "$brew" ] || { echo "plain-cue: $target is Homebrew's cue and there is no brew to unlink it" >&2; exit 1; }
elif [ -e "$target" ]; then
  ours "$target" || { echo "plain-cue: $target is neither Homebrew's cue nor the script this installs; left alone" >&2; exit 1; }
fi

# The script reads the budget in the home of whoever runs cue: every account that shares this prefix needs its own.
echo "plain-cue: this changes the plain cue of every account on this Mac that shares $dir; an account without $budget gets exit 127 from cue (never an unbudgeted run) until it runs bin/pronto-machine install" >&2

mkdir -p "$dir"
# Every step that can fail stops here, before the name is touched: `set -e` ignores a failure inside a && list.
stop() { echo "plain-cue: $1; nothing changed" >&2; exit 1; }
rm -f "$dir/.cue.new" "$dir/.cue.link" "$dir/.cue.prev" || stop "cannot clear leftovers of an earlier run in $dir"
# What stood there, to put back if the check fails: the earlier script, or Homebrew's link.
if ours "$target"; then cp -p "$target" "$dir/.cue.prev" || stop "cannot keep the earlier script"; fi
cp "$here/cue-plain" "$dir/.cue.new" || stop "cannot write $dir/.cue.new"
chmod 755 "$dir/.cue.new" || { rm -f "$dir/.cue.new"; stop "cannot make $dir/.cue.new executable"; }
mv "$dir/.cue.new" "$target" || { rm -f "$dir/.cue.new"; stop "cannot put the script at $target"; }

# The check, before anything of Homebrew's is changed: `cue version` evaluates nothing, so it runs at once, through the
# script, the wrapper and mise or the keg, and prints cue's own version.
if ! "$target" version >/dev/null 2>&1; then
  if [ -f "$dir/.cue.prev" ]; then
    mv "$dir/.cue.prev" "$target" || { echo "plain-cue: $target version failed and the earlier script could not be put back: it is at $dir/.cue.prev" >&2; exit 1; }
    echo "plain-cue: $target version failed through the budget; the earlier script is back" >&2
  elif [ -n "$origlink" ]; then
    { ln -s "$origlink" "$dir/.cue.link" && mv "$dir/.cue.link" "$target"; } || { echo "plain-cue: $target version failed and Homebrew's link could not be put back: run it yourself: ln -sf $origlink $target" >&2; exit 1; }
    echo "plain-cue: $target version failed through the budget; Homebrew's link is back as it was" >&2
  else
    rm -f "$target"
    echo "plain-cue: $target version failed through the budget; taking it out again" >&2
  fi
  exit 1
fi
rm -f "$dir/.cue.prev"
# Clear Homebrew's link record last; brew's unlink leaves a file that is no symlink alone, and runs only with the script at the name.
ours "$target" || { echo "plain-cue: the script is not at $target any more; not unlinking Homebrew's cue" >&2; exit 1; }
if [ -n "$brew" ] && [ -n "$(brewcmd list --versions cue 2>/dev/null)" ]; then
  brewcmd unlink cue || { echo "plain-cue: $target is the budget's wrapper, but brew unlink cue failed: run it yourself: brew unlink cue" >&2; exit 1; }
fi
echo "plain-cue: $target is the budget's wrapper now (Homebrew's cue stays in its Cellar, unlinked)"
echo "plain-cue: to undo: bin/pronto-machine plain-cue --remove  (deletes $target, runs: brew link cue)"
