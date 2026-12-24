#!/bin/bash
# Runs in an empty home after the controller has verified the app tree.
set -euo pipefail
spec=$1
installs=$HOME/.local/share/mise/installs
export MISE_TRUSTED_CONFIG_PATHS="$PWD" DENO_NO_UPDATE_CHECK=1
jq -r '.tools[]' "$spec" | xargs ./saytw --script tools.nu mise install
export PATH="$installs/github-nushell-nushell/0.116.1:$PATH"
jq -r '.hostTools[]' "$spec" | MISE_ENV=host xargs ./saytw --script tools.nu mise install
deno=$installs/github-denoland-deno/2.9.7/deno
./saytw --script tools.nu cue mod tidy --check

cache_lock() {
  # A dropped package response leaves the other verified downloads usable.
  for attempt in 1 2 3; do
    if jq -r '.specifiers | keys[] | select(startswith("npm:"))' "$1" |
      xargs "$deno" cache --no-config --lock="$1" --frozen; then return 0; fi
    echo "Package fetch failed for $1 (attempt $attempt/3)" >&2
  done
  return 1
}
cache_lock hatch-src/deno.lock
jq -r '.locks[]' "$spec" | while read -r lock; do
  cache_lock "$installs/$lock"
done

# The generator's own runtime has a different Deno pin and module graph.
# Resolve the checksummed stubs outside the app's unrelated mise.lock.
cd "$HOME"
mise=$HOME/Library/Caches/sayt/mise-v2026.12.0/mise
omni=$installs/github-bonisoft3-omnishell/0.70.0
"$mise" tool-stub "$installs/github-bonisoft3-pronto/1.54.0/opa.toml" version
# The app launches these graphs without a lock. A frozen fetch alone omits
# registry metadata (including esbuild's optional platforms). Reproduce that
# resolution in the empty home and refuse drift before admitting the cache.
runtime=("$mise" tool-stub "$omni/runtime/deno.toml" cache --node-modules-dir=none --config "$omni/test/deno.json")
"${runtime[@]}" --lock="${spec%.json}-runtime.lock" --frozen "$omni/runtime/cli.ts"
"${runtime[@]}" --lock="$HOME/runtime.lock" "$omni/runtime/cli.ts"
cmp "${spec%.json}-runtime.lock" "$HOME/runtime.lock"
imports=()
while read -r dep; do imports+=("$dep"); done < <(jq -r '.imports[]' "$spec")
"$deno" cache --no-config --lock="${spec%.json}.lock" --frozen "$omni/read-markup.ts" "${imports[@]}"
"$deno" cache --no-config --lock="$HOME/markup.lock" "$omni/read-markup.ts" "${imports[@]}"
cmp "${spec%.json}.lock" "$HOME/markup.lock"
# The type gate resolves transitive JSR imports against Pronto's own lock.
pronto=$installs/github-bonisoft3-pronto/1.54.0
"$deno" cache --frozen --config "$pronto/deno.json" "$pronto"/scales/*.ts
