#!/bin/sh
# Seeds a checkout with the unit suites' green-run records the actor image kept from its offline proof (PRONTO-3630, Dockerfile), so the
# actor's first plain `./saytw test` reports unchanged suites cached. Records are `<suite>/<slot>.json`. Never overwrites a record the checkout has.
#   usage: seed-unit.sh <repo-root> <app>
# Nothing to seed (no apps/<app> in the checkout, or no records for the app in the image) exits 0. Exit 2 refuses: an app name that is not
# [a-z0-9-]+, a symlinked .task, .task/unit, suite directory or record, or a path that resolves outside the repo.
set -eu
repo=${1:?usage: seed-unit.sh <repo-root> <app>}
app=${2:?usage: seed-unit.sh <repo-root> <app>}
from=${SEED_UNIT_FROM:-/cache-base/unit}
refuse() { echo "seed-unit: refused: $1" >&2; exit 2; }
case "$app" in ''|*[!a-z0-9-]*) refuse "app name '$app' is not [a-z0-9-]+" ;; esac
[ -d "$repo/apps/$app" ] || exit 0
set -- "$from/$app"/*/*.json
[ -e "$1" ] || exit 0
n=$#
root=$(cd "$repo" && pwd -P)
[ ! -L "$repo/apps/$app" ] || refuse "apps/$app is a symlink"
[ ! -L "$repo/apps/$app/.task" ] || refuse "apps/$app/.task is a symlink"
[ ! -L "$repo/apps/$app/.task/unit" ] || refuse "apps/$app/.task/unit is a symlink"
appdir=$(cd "$repo/apps/$app" && pwd -P)
case "$appdir" in "$root"/*) ;; *) refuse "apps/$app resolves outside the repo" ;; esac
mkdir -p "$appdir/.task/unit"
dest=$(cd "$appdir/.task/unit" && pwd -P)
case "$dest" in "$root"/*) ;; *) refuse "apps/$app/.task/unit resolves outside the repo" ;; esac
for f in "$@"; do
  r=${f#"$from/$app"/}; d=$dest/$(dirname "$r")
  [ ! -L "$f" ] || refuse "$f is a symlink"
  [ ! -L "$(dirname "$f")" ] || refuse "$(dirname "$f")'s suite directory is a symlink"
  [ ! -L "$d" ] || refuse "$d is a symlink"
  mkdir -p "$d"
  [ ! -L "$dest/$r" ] || refuse "$dest/$r is a symlink"
  [ -e "$dest/$r" ] || cp -P "$f" "$dest/$r"
done
echo "seeded $n unit records for $app"
