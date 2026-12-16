#!/usr/bin/env bash
# Resolve the same modules as the fixtures into a fresh cache. Group tests
# run offline against these bytes. Any setup failure leaves reuse disabled.
set -euo pipefail
export LC_ALL=C
probe=$(mktemp -d "$RUNNER_TEMP/release-inputs.XXXXXXXX")
trap 'rm -rf "$probe"' EXIT
mkdir "$probe/cue.mod"
for version in 1.19.9 1.21.1 1.28.3 1.31.2 1.32.1 1.34.1 1.36.1 1.37.1; do
  sed "s/v1\.21\.1/v$version/" node/engine/fixtures/aprende/cue.mod/module.cue > "$probe/cue.mod/module.cue"
  cue -C "$probe" eval github.com/bonisoft3/pronto/k8s/schema -e 1 >/dev/null
  test -s "$CUE_CACHE_DIR/mod/download/github.com/bonisoft3/pronto/@v/v$version.zip"
done

# Hash relative names, modes and contents, not the installation directory
# or extraction time. The order distinguishes each runtime assignment.
{
  for tool in nu cue caddy sayt; do
    sha256sum < "$(command -v "$tool")"
  done
  for root in "$PRONTO_RUNTIME" "$PRONTO_RUNTIME_1_19" "$PRONTO_RUNTIME_1_28" \
    "$PRONTO_RUNTIME_1_31" "$PRONTO_RUNTIME_1_32" "$PRONTO_RUNTIME_1_34" \
    "$PRONTO_RUNTIME_1_36" "$PRONTO_RUNTIME_1_37" "$PRONTO_RUNTIME/../../libraries/mecha" "$CUE_CACHE_DIR/mod"; do
    tar --sort=name --mtime=@0 --owner=0 --group=0 --numeric-owner -C "$root" -cf - . | sha256sum
  done
} | sha256sum | cut -d' ' -f1
