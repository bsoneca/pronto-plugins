#!/bin/bash
# Trusted historical sources only. No app checkout or candidate path is accepted.
set -euo pipefail
umask 077
[[ $# == 0 ]] || exit 2
root=$(mktemp -d /private/tmp/academy.XXXXXXXX)
state=empty
event=inputs
step() {
  printf 'academy: {"machine":"academy","key":1,"from":"%s","to":"%s","at":0,"event":"%s","payload":{"matched":%s}}\n' "$state" "$1" "$event" "$2" >&2
  state=$1
}
cleanup() {
  if [[ $state != passed ]]; then step refused false; fi
  rm -rf "$root"
}
trap cleanup EXIT
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_CONFIG_COUNT GIT_CONFIG_PARAMETERS
export GIT_CONFIG_NOSYSTEM=1 GIT_ATTR_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null GIT_NO_REPLACE_OBJECTS=1
source evolution/gate-lib.sh
cache=$HOME/Library/Caches/pronto-evolution/academy
mkdir -p "$cache"
stage() {
  local dest=$root/$1 revision=$2 tree=$3 src=$cache/$2
  if [[ ! -e $src && ! -L $src ]]; then
    src=$root/fetch-$1
    mkdir "$src"
    # shellcheck disable=SC2016
    run_setup /bin/bash -eo pipefail -c '
      gh api "repos/bsoneca/pronto/tarball/$1" | tar -x -C "$2" --strip-components=3 -f - "bsoneca-pronto-$1/apps/brawl-chess/"{hatch-src/src,lessons}
    ' fetch "$revision" "$src"
  fi
  [[ -d $src && ! -L $src ]] || { echo "Invalid $1 cache directory" >&2; exit 1; }
  cp -cR "$src" "$dest"
  local invalid
  invalid=$(find "$dest" \( -iname .git -o \( ! -type f ! -type d \) \) -print -quit)
  [[ -z $invalid ]] || { echo "Unexpected Git metadata or special file in $1" >&2; exit 1; }
  git -C "$dest" init -q --template=
  git -C "$dest" -c core.attributesFile=/dev/null add -f .
  [[ $(git -C "$dest" write-tree) == "$tree" ]] || { echo "Wrong $1 tree" >&2; exit 1; }
  rm -rf "$dest/.git"
  if [[ $src == "$root/fetch-$1" ]]; then gmv -nT "$src" "$cache/$revision"; fi
  cp evolution/academy-probe.js "$dest/probe.js"
  cp evolution/academy-worker.js "$dest/"
}
observe() {
  event=$1
  mkdir "$root/scratch-$1"
  run_slot gtimeout -k 2 30 /bin/sh evolution/native.sh "$root/$1" "$root/scratch-$1" probe.js > /dev/null 2>&1
  printf '%s\n' "$2" | cmp -s - "$root/scratch-$1/states" || { echo "Unexpected $1 Academy states" >&2; exit 1; }
}
stage parent 6eb5b8ecec4b20e3118ccbdad1daace692876598 eafd7c97c0891ca21d71666d72225ffc0d817e32
stage repair fed7b68407ed403a4009ad2aaa67986dbfae70c2 df1b0cd3de05d0342153faf6abf2f7a599c4185d
step verified true
observe parent '["soon","soon"]'
step reproduced true
observe repair '["new","soon"]'
step passed true
echo 'OK: Academy reproduced the exact regression and verified the repair'
