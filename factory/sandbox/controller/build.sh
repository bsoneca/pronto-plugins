#!/bin/sh
# Builds the controller image in the factory Colima VM (the VM mounts no host folder, so the context is tarred in) and leaves it as
# localhost:5000/pronto-factory-controller:local there. From the repo root, through the machine's slot:
#   deno run --no-config -A machine/slot.ts --weight 2 --what "factory controller image" -- sh factory/sandbox/controller/build.sh
# Push the result under the registry's own slot label, so a push never overlaps `pronto-factory substrate registry-gc` (which holds it):
#   deno run --no-config -A machine/slot.ts --weight 1 --what "factory-registry" -- <the docker push through the registry port-forward>
# The image carries the contents' hash as its label pronto.factory.source-hash (factory/imagehash.ts); put it in controllerJob.sourceHash with the pushed digest.
# Env: PROFILE (the Colima profile, factory-spike), ATE_CLI (the kubectl-ate binary's path in the VM).
set -eu
profile=${PROFILE:-factory-spike}
ate=${ATE_CLI:-/mnt/lima-colima-$profile/go-cache/gopath/bin/kubectl-ate}
df=factory/sandbox/controller/Dockerfile
# Every source the Dockerfile COPYs (except the CLI, added in the VM), so the context never drifts from it.
hash=$(deno run --no-config --allow-read factory/imagehash.ts)
files=$(awk '/^COPY [^-]/ && $2 != "kubectl-ate" {for (i = 2; i < NF; i++) print $i}' "$df")
COPYFILE_DISABLE=1 tar -cf - $files "$df" | colima ssh --profile "$profile" -- sh -c '
  set -eu
  d=$(mktemp -d)
  trap "rm -rf $d; docker builder prune -f >/dev/null" EXIT
  tar -x -C "$d"
  cp "$1" "$d/kubectl-ate"
  hash=$2
  cd "$d"
  docker build -f factory/sandbox/controller/Dockerfile --label pronto.factory.source-hash=$hash -t localhost:5000/pronto-factory-controller:local .
' sh "$ate" "$hash"
