#!/bin/sh
# Run a controller-staged, read-only module set with an empty disposable home.
# Only for trusted calibration. The caller owns both directories and cleanup.
set -eu
profile=$(cd "$(dirname "$0")" && pwd -P)/native.sb
deno=$(command -v deno)
source_dir=$1
scratch=$2
cd "$scratch"
exec /usr/bin/env -i HOME="$scratch" TMPDIR="$scratch" DENO_DIR="$scratch/cache" DENO_NO_UPDATE_CHECK=1 \
  /usr/bin/sandbox-exec -D "DENO=$deno" -D "SOURCE=$source_dir" -D "SCRATCH=$scratch" -f "$profile" \
  "$deno" run --no-config --no-remote --cached-only --no-prompt --unstable-worker-options \
  --allow-read="$scratch" --allow-write="$scratch" "$source_dir/$3" "$scratch"
