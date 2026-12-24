#!/bin/bash
# Runs in an empty home after the controller has verified the app tree.
set -euo pipefail
spec=$1
installs=$HOME/.local/share/mise/installs
export MISE_TRUSTED_CONFIG_PATHS="$PWD" DENO_NO_UPDATE_CHECK=1
jq -r '.tools[]' "$spec" | xargs ./saytw --script tools.nu mise install
export PATH="$installs/github-nushell-nushell/0.116.1:$PATH"
jq -r '.hostTools[]' "$spec" | MISE_ENV=host xargs ./saytw --script tools.nu mise install
# Sayt uses its own CUE stub even when the app also pins the CUE binary.
./saytw --script tools.nu cue mod tidy --check

deno=$installs/github-denoland-deno/2.9.7/deno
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
"$mise" tool-stub "$omni/runtime/deno.toml" cache --no-lock --node-modules-dir=none \
  --config "$omni/test/deno.json" "$omni/runtime/cli.ts"
# Pronto launches the markup reader with the app's Deno and no lockfile.
jq -r '.imports[]' "$spec" | xargs "$deno" cache --no-config --no-lock "$omni/read-markup.ts"
# The type gate resolves transitive JSR imports against Pronto's own lock.
pronto=$installs/github-bonisoft3-pronto/1.54.0
"$deno" cache --frozen --config "$pronto/deno.json" "$pronto"/scales/*.ts
