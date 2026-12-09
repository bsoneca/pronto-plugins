#!/bin/sh
# The hatch build's npm/jsr dependencies are baked into the actor image (DENO_DIR), because an actor has no network but
# api.anthropic.com. What was baked is named by the hash of hatch-src's dependency files; a run whose checkout has other files
# fails here, naming them, rather than at `hatch build`'s DNS error.
#   usage: hatch-deps.sh write <repo-root>   (image build: records the hash)
#          hatch-deps.sh check <repo-root>   (run: compares)
set -eu
mode=${1:?usage: hatch-deps.sh write|check <repo-root>}
repo=${2:?usage: hatch-deps.sh write|check <repo-root>}
dir="$repo/apps/brawl-chess/hatch-src"
[ -d "$dir" ] || exit 0
baked="${XDG_CACHE_HOME:-/home/dev/.cache}/factory-actor/hatch-deps.sha256"
sum=$(cd "$dir" && sha256sum deno.lock package.json package-lock.json | sha256sum | cut -d' ' -f1)
case "$mode" in
  write) mkdir -p "$(dirname "$baked")" && printf '%s\n' "$sum" > "$baked" ;;
  check)
    if [ "$(cat "$baked")" != "$sum" ]; then
      echo "actor image is stale: apps/brawl-chess/hatch-src/{deno.lock,package.json,package-lock.json} differ from what the image's npm cache was warmed with (image $(cat "$baked"), checkout $sum). Rebuild the actor image (factory/README.md, Actor image build) and pin its digest in factory/substrate.cue." >&2
      exit 1
    fi ;;
  *) echo "hatch-deps.sh: unknown mode $mode" >&2; exit 2 ;;
esac
