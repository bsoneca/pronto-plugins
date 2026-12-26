#!/bin/sh
# The container part of the proof, one bounded job. It starts a colima profile of its own (2 CPU, 3 GiB, 15 GiB, vz with Rosetta, this
# folder mounted writable), then, in that profile's docker only:
#   1. the main case with the registry from the image PROOF_IMAGE (a registry:3.0.0 pinned by digest), the engine's collection script run inside
#      that image (its shell and its `registry`), the container restarted, every kept manifest, config and layer read back by digest, then each kept index pulled by digest and RUN
#      for linux/amd64 and linux/arm64 from that registry (docker-run.sh);
#   2. the early-twin case with --delete-untagged (it passes only when the break appears in the early repository and nowhere else);
#   3. the engine's whole prune (its script, the fake kubectl and `nu` run on the host; only the collection's `registry` is run from that image),
#      the same read back, and the same pull and run of what is kept.
# The profile's name is made for this run (PROOF_PROFILE_PREFIX, then the time and the process id), so it is never a profile that exists. It is
# taken by an atomic `mkdir` lock, as is the port, and the script refuses when either is held, when `colima list` fails, when a docker context of
# that name exists (colima-<name> would be somebody's), or when less than 50 GB is free. The profile is deleted (with its data) only when this
# script has started it. The docker context that was current is saved (the script refuses when there is none, or when it is one of this proof's own) and put back, after the start and at the end before the profile is deleted, only if the profile's is the current one at that moment. Every docker command names the
# profile's context. Each run keeps its logs in a folder of its own, out/<profile>.
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
PORT=${PROOF_PORT:-15059}
PROFILE=${PROOF_PROFILE_PREFIX:-proof}-$(date +%y%m%d%H%M%S)-$$
CTX=colima-$PROFILE
IMAGE=${PROOF_IMAGE:?set PROOF_IMAGE to the registry image, by digest}
LOCKS=${TMPDIR:-/tmp}/proof-registry-locks
started=0 held_port=0 held_profile=0 RUN_DIR="" OUT=""
cleanup() {
  rc=$?
  # a second signal while the clean-up runs must not cut it short: the machine and the locks would stay behind
  trap '' HUP INT TERM
  gone_ok=1
  if [ "$started" = 1 ]; then
    # put back first, only when it is this profile's context that is current: another script may have changed it meanwhile; and before the
    # delete, which removes the current context and leaves docker on `default`
    if [ "$(docker context show 2>/dev/null)" = "$CTX" ]; then docker context use "$prev" >/dev/null 2>&1; fi
    docker --context "$CTX" rm -f proof-reg >/dev/null 2>&1
    # the delete runs in a process group of its own: a TERM sent to this script's group would kill it (a Go program does not keep an ignored TERM)
    set -m; colima delete --force --data --profile "$PROFILE" </dev/null >/dev/null 2>&1 & wait $! || { echo "colima delete of the profile $PROFILE did not end well: check it, and delete it with colima delete --force --data --profile $PROFILE" >&2; gone_ok=0; }; set +m
    # and the profile must be gone: a failed delete leaves a machine, which is said, and the run does not end well
    if ! left=$(colima list 2>&1); then echo "colima list failed after the delete, so whether the profile $PROFILE is gone is not known: check it, and delete it with colima delete --force --data --profile $PROFILE" >&2; gone_ok=0
    elif printf '%s\n' "$left" | awk 'NR>1 {print $1}' | grep -qxF -- "$PROFILE"; then echo "the colima profile $PROFILE is still there after the delete: delete it with colima delete --force --data --profile $PROFILE" >&2; gone_ok=0; fi
    # `colima list` does not show the machine's data disk or its instance folder: they must be gone too
    for d in "${COLIMA_HOME:-$HOME/.colima}/_lima/_disks/colima-$PROFILE" "${COLIMA_HOME:-$HOME/.colima}/_lima/colima-$PROFILE"; do
      if [ -e "$d" ]; then echo "$d is still there after the delete: delete the profile with colima delete --force --data --profile $PROFILE" >&2; gone_ok=0; fi
    done
  fi
  [ -n "$RUN_DIR" ] && rm -rf "$RUN_DIR"
  [ -n "${OUT:-}" ] && rmdir "$OUT" 2>/dev/null   # the run's log folder, when nothing was written to it
  [ "$held_profile" = 1 ] && rmdir "$LOCKS/profile-$PROFILE" 2>/dev/null
  [ "$held_port" = 1 ] && rmdir "$LOCKS/port-$PORT" 2>/dev/null
  echo "docker context after: $(docker context show 2>/dev/null); profiles: $(colima list 2>/dev/null | awk 'NR>1 {print $1}' | tr '\n' ' ')"
  if [ "$gone_ok" = 0 ] && [ "$rc" = 0 ]; then exit 1; fi
}
trap cleanup EXIT
# each trap ignores the three signals first: a second one must not cut the exit, and with it the clean-up, short
trap 'trap "" HUP INT TERM; exit 130' INT
trap 'trap "" HUP INT TERM; exit 143' TERM
trap 'trap "" HUP INT TERM; exit 129' HUP
mkdir -p "$LOCKS" || exit 5
# one run per port at a time: the second refuses at once, before it starts a machine; the lock is its own to remove only after it took it
mkdir "$LOCKS/port-$PORT" 2>/dev/null || { echo "port $PORT is taken by another run of this proof (lock $LOCKS/port-$PORT): not starting" >&2; exit 5; }
held_port=1
mkdir "$LOCKS/profile-$PROFILE" 2>/dev/null || { echo "the profile $PROFILE is locked: not starting" >&2; exit 5; }
held_profile=1
profiles=$(colima list 2>&1) || { echo "colima list failed, so whether the profile exists is not known: not starting ($profiles)" >&2; exit 5; }
if printf '%s\n' "$profiles" | awk 'NR>1 {print $1}' | grep -qxF -- "$PROFILE"; then echo "the colima profile $PROFILE already exists: not starting" >&2; exit 5; fi
# colima names the docker context of a profile colima-<profile>: one that exists is somebody's, with or without a profile
if docker context inspect "$CTX" >/dev/null 2>&1; then echo "the docker context $CTX already exists: not starting" >&2; exit 5; fi
prev=$(docker context show 2>/dev/null)
[ -n "$prev" ] || { echo "docker context show names no current context, so there is none to put back: not starting" >&2; exit 5; }
# a context of a run of this proof (colima-<prefix>-...) is a leftover of one: putting it back after this run would leave docker on a machine that is gone
case "$prev" in colima-proof*|"colima-${PROOF_PROFILE_PREFIX:-proof}-"*) echo "the current docker context is $prev, looks like one of this proof's own: not starting (docker context use a context of your own first)" >&2; exit 5 ;; esac
free_gb=$(df -g "$HOME" | awk 'NR==2 {print $4}')
echo "profile: $PROFILE; docker context before: $prev; free disk: ${free_gb} GB"
[ "$free_gb" -ge 50 ] || { echo "less than 50 GB free: not starting" >&2; exit 3; }
OUT=$HERE/out/$PROFILE
mkdir -p "$OUT" || exit 6
# the run's own folder: the registry's storage and logs of this run live there, and only it is removed at the end
RUN_DIR=$(mktemp -d "$HERE/run-container.XXXXXX") || exit 6
started=1   # from here on the profile is this script's to delete, whatever colima start does
colima start --profile "$PROFILE" --cpu 2 --memory 3 --disk 15 --vm-type vz --vz-rosetta --runtime docker --arch aarch64 --mount "$HERE:w" || exit 4
# colima made its own context current: put the saved one back, only if the profile's is still the current one; every command below names the context
if [ "$(docker context show 2>/dev/null)" = "$CTX" ]; then docker context use "$prev" >/dev/null 2>&1; fi
docker --context "$CTX" info --format 'daemon: {{.Name}} {{.OSType}}/{{.Architecture}} {{.ServerVersion}}' || exit 4
docker --context "$CTX" pull --quiet "$IMAGE" >/dev/null || exit 4
docker --context "$CTX" run --rm "$IMAGE" --version || exit 4
export PROOF_DOCKER=$CTX PROOF_IMAGE=$IMAGE PROOF_PORT=$PORT PROOF_OUT=$OUT PROOF_TMP=$RUN_DIR
rc=0
echo "=== 1. main case, the PROOF_IMAGE registry, then each kept index pulled by digest and run on both platforms"
deno run -A --no-check "$HERE/proof.ts" main --keep-running || rc=1
PROOF_PORT=$PORT CTX=$CTX sh "$HERE/docker-run.sh" "$OUT/kept-images-main.tsv" || rc=1
docker --context "$CTX" rm -f proof-reg >/dev/null 2>&1
echo "=== 2. the early twin under --delete-untagged: the break must appear in the early repository alone"
deno run -A --no-check "$HERE/proof.ts" twin-early || rc=1
echo "=== 3. the engine's own prune (keep tags, per-repository deletes, the collection without the flag run with the registry process from PROOF_IMAGE), then each kept index pulled by digest and run"
deno run -A --no-check "$HERE/proof.ts" prune --keep-running || rc=1
PROOF_PORT=$PORT CTX=$CTX sh "$HERE/docker-run.sh" "$OUT/kept-images-prune.tsv" || rc=1
echo "container phase exit $rc"
exit $rc
