#!/bin/sh
# The container part of the proof, one bounded job. It starts a colima profile of its own (2 CPU, 3 GiB, 15 GiB, vz with Rosetta, this
# folder mounted writable), then, in that profile's docker only:
#   1. the main case with the registry as the image the node runs (PROOF_IMAGE, a registry:3.0.0 by digest), the engine's collection run inside that
#      image, the container restarted, every kept manifest, config and layer read back by digest, then each kept index pulled by digest and RUN
#      for linux/amd64 and linux/arm64 from that registry (docker-run.sh);
#   2. the early-twin case with --delete-untagged (it passes only when the break appears in the early repository and nowhere else);
#   3. the engine's whole prune, its collection run inside that image, the same read back, and the same pull and run of what is kept.
# The script refuses to start when the profile exists (it deletes the profile it started, so it must be its own).
# Then the profile is deleted. Every docker command names the profile's context; the docker context that was current is put back; only the profile
# and the container this script started are removed.
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
PORT=${PROOF_PORT:-15059}
PROFILE=${PROFILE:-registry-proof}
CTX=colima-$PROFILE
IMAGE=${PROOF_IMAGE:?set PROOF_IMAGE to the registry image, by digest}
# a profile that already exists is somebody's: refuse before the clean-up trap is set, which deletes the profile it names
if colima list 2>/dev/null | awk 'NR>1 {print $1}' | grep -qx "$PROFILE"; then echo "the colima profile $PROFILE already exists: not starting (name a new one in PROFILE)" >&2; exit 5; fi
prev=$(docker context show)
free_gb=$(df -g "$HOME" | awk 'NR==2 {print $4}')
echo "docker context before: $prev; free disk: ${free_gb} GB"
[ "$free_gb" -ge 50 ] || { echo "less than 50 GB free: not starting" >&2; exit 3; }
mkdir -p "$HERE/out"
cleanup() {
  docker --context "$CTX" rm -f proof-reg >/dev/null 2>&1
  colima delete --force --profile "$PROFILE" >/dev/null 2>&1
  docker context use "$prev" >/dev/null 2>&1
  rm -rf "$HERE"/run-main-* "$HERE"/run-twin-* "$HERE"/run-prune-*
  echo "docker context after: $(docker context show); profiles: $(colima list 2>/dev/null | awk 'NR>1 {print $1}' | tr '\n' ' ')"
}
trap cleanup EXIT INT TERM
colima start --profile "$PROFILE" --cpu 2 --memory 3 --disk 15 --vm-type vz --vz-rosetta --runtime docker --arch aarch64 --mount "$HERE:w" || exit 4
docker context use "$prev" >/dev/null 2>&1   # colima made its own current; every command below names the context
docker --context "$CTX" info --format 'daemon: {{.Name}} {{.OSType}}/{{.Architecture}} {{.ServerVersion}}'
docker --context "$CTX" pull --quiet "$IMAGE" >/dev/null
docker --context "$CTX" run --rm "$IMAGE" --version
export PROOF_DOCKER=$CTX PROOF_IMAGE=$IMAGE PROOF_PORT=$PORT PROOF_OUT=$HERE/out
rc=0
echo "=== 1. main case, the node's registry image, then each kept index pulled by digest and run on both platforms"
deno run -A --no-check "$HERE/proof.ts" main --keep-running || rc=1
PROOF_PORT=$PORT CTX=$CTX sh "$HERE/docker-run.sh" "$HERE/out/kept-images-main.tsv" || rc=1
docker --context "$CTX" rm -f proof-reg >/dev/null 2>&1
echo "=== 2. the early twin under --delete-untagged: the break must appear in the early repository alone"
deno run -A --no-check "$HERE/proof.ts" twin-early || rc=1
echo "=== 3. the engine's own prune (keep tags, per-repository deletes, the collection without the flag run in the node's image), then each kept index pulled by digest and run"
deno run -A --no-check "$HERE/proof.ts" prune --keep-running || rc=1
PROOF_PORT=$PORT CTX=$CTX sh "$HERE/docker-run.sh" "$HERE/out/kept-images-prune.tsv" || rc=1
echo "container phase exit $rc"
exit $rc
