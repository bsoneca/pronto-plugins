#!/bin/bash
set -euo pipefail

check_lock() {
  cmp -s "$1" "$2" && return 0
  echo "Dependency drift in $1 (- pinned, + resolved). Run bash evolution/graphs.sh refresh and review both locks." >&2
  diff -u "$1" "$2" >&2 || :
  return 1
}

[[ ${BASH_SOURCE[0]} == "$0" ]] || return 0
mise=$HOME/Library/Caches/sayt/mise-v2026.12.0/mise
installs=$HOME/.local/share/mise/installs
deno=$installs/github-denoland-deno/2.9.7/deno
omni=$installs/github-bonisoft3-omnishell/0.70.0
case ${1:-} in
  refresh)
    spec=$PWD/evolution/cases/bonk.json
    work=$(mktemp -d)
    trap 'rm -rf "$work"' EXIT
    export DENO_DIR="$work/deno" MISE_IGNORED_CONFIG_PATHS="$PWD/.mise.toml"
    SAYT_VERSION=v0.54.0 ./saytw --script tools.nu mise install github:bonisoft3/omnishell@0.70.0 github:denoland/deno@2.9.7
    ;;
  verify) spec=$2; work=$HOME ;;
  *) exit 2 ;;
esac
cd "$work"
runtime=("$mise" tool-stub "$omni/runtime/deno.toml" cache --node-modules-dir=none --config "$omni/test/deno.json")
markup=("$deno" cache --no-config)
while read -r dep; do markup+=("$dep"); done < <(jq -r '.imports[]' "$spec")
if [[ $1 == verify ]]; then
  "${runtime[@]}" --lock="${spec%.json}-runtime.lock" --frozen "$omni/runtime/cli.ts"
  "${markup[@]}" --lock="${spec%.json}.lock" --frozen "$omni/read-markup.ts"
fi
# The app resolves without a lock. A frozen fetch alone omits metadata for
# optional platforms, and can't tell us whether the app would select a new version.
"${runtime[@]}" --lock="$work/runtime.lock" "$omni/runtime/cli.ts"
"${markup[@]}" --lock="$work/markup.lock" "$omni/read-markup.ts"
if [[ $1 == refresh ]]; then
  cp runtime.lock "${spec%.json}-runtime.lock"
  cp markup.lock "${spec%.json}.lock"
else
  check_lock "${spec%.json}-runtime.lock" runtime.lock
  check_lock "${spec%.json}.lock" markup.lock
fi
