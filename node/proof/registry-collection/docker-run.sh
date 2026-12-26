#!/bin/sh
# Pulls by digest and RUNS the kept images for each platform, from the proof registry (run `proof.ts main --keep-running` first:
# it leaves the registry, after the engine's collection and a restart, on 127.0.0.1:$PORT with the seed's repositories).
# Every docker command names the colima profile's context: nothing here uses the default context.
#   sh docker-run.sh <state-file>     state-file: proof.ts's `kept-images-<scenario>.tsv` (repo, index digest, platforms)
set -eu
[ -s "${1:-}" ] || { echo "no state file, or it names no image" >&2; exit 2; }
CTX=${CTX:-colima-proof5059}
PORT=${PROOF_PORT:-15059}
IMG=${1:?state file}
D="docker --context $CTX"
fail=0
while IFS="$(printf '\t')" read -r repo digest; do
  for plat in linux/amd64 linux/arm64; do
    ref="localhost:$PORT/$repo@$digest"
    # a pull by digest of the index: the daemon picks the platform's child by the digest the index names
    $D pull --quiet --platform "$plat" "$ref" >/dev/null
    arch=$($D run --rm --platform "$plat" "$ref" uname -m)
    got=$($D run --rm --platform "$plat" "$ref" sh -c 'echo ran; ls /proof | tr "\n" " "')
    echo "$plat $repo@${digest#sha256:} -> uname -m=$arch; $got"
    case "$plat:$arch" in linux/amd64:x86_64|linux/arm64:aarch64) ;; *) echo "  WRONG ARCH" >&2; fail=1 ;; esac
    $D rmi "$ref" >/dev/null 2>&1 || true
  done
done < "$IMG"
exit $fail
