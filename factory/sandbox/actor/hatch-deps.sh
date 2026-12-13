#!/bin/sh
# The hatch build's npm/jsr dependencies are baked into the actor image (DENO_DIR), because an actor has no network but
# api.anthropic.com. What was baked is named by the hash of hatch-src's dependency files (deno.lock, package.json,
# package-lock.json; not the vite configs' own imports); a run whose checkout has other files fails here, naming the cause,
# rather than at `hatch build`'s DNS error.
# The same record and check cover each warmed app's toolchain pins (PRONTO-3562, PRONTO-3816): one record per app (pins-brawl-chess.sha256,
# pins-coach.sha256), the hash of the app's mise.lock, mise.host.lock, cue.mod/module.cue and saytw, which name the gate's tools, the CUE modules the
# image's cue cache holds and the sayt it carries. A checkout whose pins differ would make the offline gate download something after spend, so it
# fails here by name instead. `write` records every app whose folder exists; `check` checks every app that has a record, and refuses an app whose
# folder exists but has none.
#   usage: hatch-deps.sh write <repo-root>   (image build: records the hash)
#          hatch-deps.sh check <repo-root>   (run: compares; a checkout without hatch-src passes only if the image has no record)
set -eu
mode=${1:?usage: hatch-deps.sh write|check <repo-root>}
repo=${2:?usage: hatch-deps.sh write|check <repo-root>}
rel=apps/brawl-chess/hatch-src
files="deno.lock package.json package-lock.json"
dir="$repo/$rel"
baked="${XDG_CACHE_HOME:-/home/dev/.cache}/factory-actor/hatch-deps.sha256"
pinsdir="${XDG_CACHE_HOME:-/home/dev/.cache}/factory-actor"
apps="apps/brawl-chess apps/coach"
pinfiles="mise.lock mise.host.lock cue.mod/module.cue saytw"
rebuild="Rebuild the actor image (factory/README.md, Actor image build) and pin its digest in factory/substrate.cue."

# The hash of the working tree's files; a missing one fails by name.
tree_sum() {
  for f in $files; do
    [ -f "$dir/$f" ] || { echo "hatch-deps.sh: $rel/$f is missing" >&2; exit 1; }
  done
  (cd "$dir" && sha256sum $files | sha256sum | cut -d' ' -f1)
}
# The same hash of main's copy (the checkout's `main`), empty when it cannot be read.
main_sum() {
  git -c safe.directory='*' -C "$repo" rev-parse --verify -q main >/dev/null 2>&1 || return 0
  out=""
  for f in $files; do
    h=$(git -c safe.directory='*' -C "$repo" show "main:$rel/$f" 2>/dev/null | sha256sum | cut -d' ' -f1) || return 0
    out="$out$h  $f
"
  done
  printf '%s' "$out" | sha256sum | cut -d' ' -f1
}

# The pins' hash of one app: each file's sha256 (a missing one counts as "missing"), so a deleted file differs from a present one.
pin_record() { echo "$pinsdir/pins-$(basename "$1").sha256"; }
pin_tree_sum() {
  for f in $pinfiles; do
    if [ -f "$repo/$1/$f" ]; then (cd "$repo/$1" && sha256sum "$f"); else echo "missing  $f"; fi
  done | sha256sum | cut -d' ' -f1
}
pin_main_sum() {
  git -c safe.directory='*' -C "$repo" rev-parse --verify -q main >/dev/null 2>&1 || return 0
  for f in $pinfiles; do
    if git -c safe.directory='*' -C "$repo" cat-file -e "main:$1/$f" 2>/dev/null; then
      printf '%s  %s\n' "$(git -c safe.directory='*' -C "$repo" show "main:$1/$f" | sha256sum | cut -d' ' -f1)" "$f"
    else echo "missing  $f"; fi
  done | sha256sum | cut -d' ' -f1
}
# The pins' check of every app: 0 when each checkout's pins are what the image was built with, else 1 with the reason (naming the app).
pin_check() {
  bad=0
  for app in $apps; do
    rec=$(pin_record "$app")
    if [ ! -f "$rec" ]; then
      [ ! -d "$repo/$app" ] && continue
      echo "actor image has no toolchain-pins record for $app; rebuild. $rebuild" >&2; bad=1; continue
    fi
    psum=$(pin_tree_sum "$app"); pwant=$(cat "$rec")
    [ "$psum" = "$pwant" ] && continue
    if [ "$(pin_main_sum "$app")" = "$pwant" ]; then
      echo "the change edits $app's toolchain pins ($app/{mise.lock,mise.host.lock,cue.mod/module.cue,saytw}), which the sandbox cannot fetch: the image holds main's tools, CUE modules and sayt." >&2
    else
      echo "actor image is stale: $app's toolchain pins ($app/{mise.lock,mise.host.lock,cue.mod/module.cue,saytw}) differ from what the image was built with (image $pwant, checkout $psum). $rebuild" >&2
    fi
    bad=1
  done
  return $bad
}

case "$mode" in
  write)
    sum=$(tree_sum)
    mkdir -p "$(dirname "$baked")" && printf '%s\n' "$sum" > "$baked"
    for app in $apps; do
      [ -d "$repo/$app" ] || continue
      printf '%s\n' "$(pin_tree_sum "$app")" > "$(pin_record "$app")"
    done ;;
  check)
    if [ ! -d "$dir" ]; then
      if [ ! -f "$baked" ]; then pin_check; exit $?; fi
      echo "actor image has a hatch-deps record but the checkout has no $rel. $rebuild" >&2
      exit 1
    fi
    if [ ! -f "$baked" ]; then
      echo "actor image has no hatch-deps record; rebuild. $rebuild" >&2
      exit 1
    fi
    sum=$(tree_sum)
    want=$(cat "$baked")
    if [ "$sum" = "$want" ]; then pin_check; exit $?; fi
    if [ "$(main_sum)" = "$want" ]; then
      echo "the change edits hatch-src's dependencies ($rel/{deno.lock,package.json,package-lock.json}), which the sandbox cannot fetch: the image's npm cache matches main's, not this branch's." >&2
    else
      echo "actor image is stale: $rel/{deno.lock,package.json,package-lock.json} differ from what the image's npm cache was warmed with (image $want, checkout $sum). $rebuild" >&2
    fi
    exit 1 ;;
  *) echo "hatch-deps.sh: unknown mode $mode" >&2; exit 2 ;;
esac
