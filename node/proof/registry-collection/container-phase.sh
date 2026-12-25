#!/bin/sh
# The container part of the proof, one bounded job. It starts a colima profile of its own (2 CPU, 3 GiB, 15 GiB, vz with Rosetta, this
# folder mounted writable), then, in that profile's docker only:
#   1. the main case with the registry as the image the node runs (PROOF_IMAGE, a registry:3.0.0 by digest), the engine's collection run inside that
#      image, the container restarted, every kept manifest, config and layer read back by digest;
#   2. each kept index pulled by digest and RUN for linux/amd64 and linux/arm64 from that registry (docker-run.sh);
#   3. the early-twin case with --delete-untagged and the same case with the per-repository prune, in the same image.
# Then the profile is deleted. Every docker command names the profile's context; the docker context that was current is put back; only the profile
# and the container this script started are removed.
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
PORT=${PORT:-15059}
PROFILE=${PROFILE:-registry-proof}
CTX=colima-$PROFILE
IMAGE=${PROOF_IMAGE:?set PROOF_IMAGE to the registry image, by digest}
prev=$(docker context show)
free_gb=$(df -g "$HOME" | awk 'NR==2 {print $4}')
echo "docker context before: $prev; free disk: ${free_gb} GB"
[ "$free_gb" -ge 50 ] || { echo "less than 50 GB free: not starting" >&2; exit 3; }
mkdir -p "$HERE/out"
cleanup() {
  docker --context "$CTX" rm -f proof-reg >/dev/null 2>&1
  colima delete --force --profile "$PROFILE" >/dev/null 2>&1
  docker context use "$prev" >/dev/null 2>&1
  rm -rf "$HERE"/run-main-* "$HERE"/run-twin-*
  echo "docker context after: $(docker context show); profiles: $(colima list 2>/dev/null | awk 'NR>1 {print $1}' | tr '\n' ' ')"
}
trap cleanup EXIT INT TERM
colima start --profile "$PROFILE" --cpu 2 --memory 3 --disk 15 --vm-type vz --vz-rosetta --runtime docker --arch aarch64 --mount "$HERE:w" || exit 4
docker context use "$prev" >/dev/null 2>&1   # colima made its own current; every command below names the context
docker --context "$CTX" info --format 'daemon: {{.Name}} {{.OSType}}/{{.Architecture}} {{.ServerVersion}}'
docker --context "$CTX" pull --quiet "$IMAGE" >/dev/null
docker --context "$CTX" run --rm "$IMAGE" --version
export PROOF_DOCKER=$CTX PROOF_IMAGE=$IMAGE PORT
rc=0
echo "=== 1. main case, the node's registry image"
deno run -A --no-check "$HERE/proof.ts" main --keep-running || rc=1
echo "=== 2. pull by digest and run, each kept index, each platform"
CTX=$CTX PORT=$PORT sh "$HERE/docker-run.sh" "$HERE/out/kept-images.tsv" || rc=1
docker --context "$CTX" rm -f proof-reg >/dev/null 2>&1
echo "=== 3. the early twin: --delete-untagged, then the per-repository prune, same image"
deno run -A --no-check "$HERE/proof.ts" twin-early
deno run -A --no-check "$HERE/proof.ts" twin-b || rc=1
echo "container phase exit $rc"
exit $rc
