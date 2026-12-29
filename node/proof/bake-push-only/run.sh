#!/usr/bin/env bash
# Measures what the node release's bake sends to the release machine and which digests it makes, with two outputs per service (the
# compose default `docker`, plus the push) and with one (`--set <service>.output=type=registry`). See README.md.
#
#   ./run.sh                  the whole proof; exit 0 passed, 1 failed, 2 inconclusive (the build is not reproducible here)
#
# Needs a throwaway Linux machine: docker (with `--privileged --network host` containers), python3, curl, and for the buildx pinned by
# node/README.md either that buildx already installed or the network to fetch it. Uses only made-up files, a registry and a buildkitd it starts
# on 127.0.0.1, and the registry and buildkit images (pulled by docker). It removes the containers and the images it made.
set -euo pipefail
unset BAYT_COMPOSE_OUTPUT   # the proof's default outputs are the compose file's own `docker`; a setting here would change them

here=$(cd "$(dirname "$0")" && pwd)
PAYLOAD_MB=${PAYLOAD_MB:-16}                          # the size of each of the three made-up files (random, so they do not compress)
REG_PORT=${REG_PORT:-15000}
BK_PORT=${BK_PORT:-15001}
PROXY_PORT=${PROXY_PORT:-15002}
BUILDKIT_IMAGE=${BUILDKIT_IMAGE:-moby/buildkit:v0.29.0@sha256:0039c1d47e8748b5afea56f4e85f14febaf34452bd99d9552d2daa82262b5cc5}  # the engine's local builder's
REGISTRY_IMAGE=${REGISTRY_IMAGE:-registry:2.8.3}
BUILDX_VERSION=v0.39.1                                # node/README.md; .github/cd/docker.sh pins the same release and sha256
BUILDX_SHA256_AMD64=903090816da68f8bc1a2ff5346dd163a5adacfce4548d003c75df42cd47a9bf4

id=bakeproof-$$
work=$(mktemp -d "${TMPDIR:-/tmp}/$id.XXXXXX")
bk=$id-buildkit
reg=$id-registry
builder=$id-builder
proxy_pid=
export DOCKER_CONFIG=$work/dockercfg
mkdir -p "$DOCKER_CONFIG/cli-plugins"
[ -f "$HOME/.docker/config.json" ] && cp "$HOME/.docker/config.json" "$DOCKER_CONFIG/config.json" || true

say() { printf '\n== %s\n' "$*"; }

cleanup() {
  [ -n "$proxy_pid" ] && kill "$proxy_pid" 2>/dev/null || true
  docker buildx rm -f "$builder" >/dev/null 2>&1 || true
  docker rm -fv "$bk" "$reg" >/dev/null 2>&1 || true
  docker image ls --format '{{.Repository}}:{{.Tag}}' | grep -E "^127\.0\.0\.1:$REG_PORT/probe-" | xargs -r docker image rm >/dev/null 2>&1 || true
  rm -rf "$work"
}
trap cleanup EXIT

say "preflight"
for t in docker python3 curl; do command -v "$t" >/dev/null || { echo "missing: $t" >&2; exit 3; }; done
docker info >/dev/null 2>&1 || { echo "the docker daemon does not answer" >&2; exit 3; }
if ! docker buildx version 2>/dev/null | grep -q "$BUILDX_VERSION"; then
  [ "$(uname -m)" = x86_64 ] || { echo "buildx $BUILDX_VERSION is not installed, and only the amd64 release is pinned here" >&2; exit 3; }
  curl -fsSL "https://github.com/docker/buildx/releases/download/$BUILDX_VERSION/buildx-$BUILDX_VERSION.linux-amd64" -o "$work/buildx"
  echo "$BUILDX_SHA256_AMD64  $work/buildx" | sha256sum -c - >/dev/null
  chmod +x "$work/buildx"; mv "$work/buildx" "$DOCKER_CONFIG/cli-plugins/docker-buildx"
fi
docker buildx version
for p in $REG_PORT $BK_PORT $PROXY_PORT; do
  if (exec 3<>"/dev/tcp/127.0.0.1/$p") 2>/dev/null; then echo "port $p is in use" >&2; exit 3; fi
done

say "the made-up app: three files of $PAYLOAD_MB MB (fixed seed, fixed mtime, so every build reads the same bytes)"
cp -R "$here/app" "$work/app"
python3 - "$work/app" "$PAYLOAD_MB" <<'PY'
import os, random, sys
d, mb = sys.argv[1], int(sys.argv[2])
for i, name in enumerate(("base.bin", "web.bin", "api.bin")):
    with open(os.path.join(d, name), "wb") as f:
        f.write(random.Random(1000 + i).randbytes(mb * 1024 * 1024))
    os.utime(os.path.join(d, name), (0, 0))
PY
cat > "$work/buildkitd.toml" <<TOML
[registry."127.0.0.1:$REG_PORT"]
  http = true
  insecure = true
TOML

# A fresh registry and a fresh buildkitd (an empty layer cache), behind the counting proxy.
fresh_stack() {
  docker buildx rm -f "$builder" >/dev/null 2>&1 || true
  docker rm -fv "$bk" "$reg" >/dev/null 2>&1 || true
  docker run -d --name "$reg" -p "127.0.0.1:$REG_PORT:5000" "$REGISTRY_IMAGE" >/dev/null
  docker run -d --name "$bk" --privileged --network host -v "$work/buildkitd.toml:/etc/buildkit/buildkitd.toml:ro" \
    "$BUILDKIT_IMAGE" --addr "tcp://127.0.0.1:$BK_PORT" >/dev/null
  for _ in $(seq 1 60); do curl -fs "http://127.0.0.1:$REG_PORT/v2/" >/dev/null 2>&1 && break; sleep 1; done
  curl -fs "http://127.0.0.1:$REG_PORT/v2/" >/dev/null
  for _ in $(seq 1 60); do (exec 3<>"/dev/tcp/127.0.0.1/$BK_PORT") 2>/dev/null && break; sleep 1; done
}

start_proxy() { # <counts file>
  python3 "$here/proxy.py" --listen "$PROXY_PORT" --target "$BK_PORT" --out "$1" &
  proxy_pid=$!
  for _ in $(seq 1 50); do [ -s "$1" ] && break; sleep 0.1; done
  docker buildx create --name "$builder" --driver remote "tcp://127.0.0.1:$PROXY_PORT" >/dev/null
  docker buildx inspect "$builder" --bootstrap >/dev/null
}

stop_proxy() {
  docker buildx rm -f "$builder" >/dev/null 2>&1 || true
  kill "$proxy_pid"; wait "$proxy_pid" 2>/dev/null || true; proxy_pid=
}

# One bake, as push.nu's: --push, no provenance, the platform and the empty cache lists set, SOURCE_DATE_EPOCH=0, one metadata file, the
# services named (the dependency target is not), each service tagged. `mode` is `default` (what main does) or `registry` (the change).
bake() { # <phase> <mode> <tag> <counts file>
  local phase=$1 mode=$2 tag=$3 counts=$4 sets=() svc
  for svc in web api; do
    sets+=(--set "$svc.tags=127.0.0.1:$REG_PORT/probe-$svc:$tag")
    [ "$mode" = registry ] && sets+=(--set "$svc.output=type=registry")
  done
  say "bake $phase ($mode)"
  ( cd "$work/app" && SOURCE_DATE_EPOCH=0 timeout 1200 docker buildx bake -f compose.yaml --builder "$builder" --push --provenance=false \
      --progress=plain --metadata-file "$work/meta-$phase.json" --set '*.platform=linux/amd64' --set '*.cache-from=' --set '*.cache-to=' \
      "${sets[@]}" web api ) > "$work/log-$phase.txt" 2>&1 || { tail -40 "$work/log-$phase.txt" >&2; echo "the bake of $phase failed" >&2; exit 3; }
  grep -E 'exporting to|sending tarball|pushing manifest|loading' "$work/log-$phase.txt" | sed 's/^/   /' | sort -u | head -12 || true
}

snapshot() { # <phase> <tag> <counts file>
  local phase=$1 tag=$2 counts=$3 loaded=no
  local svc
  for svc in web api; do
    docker image inspect "127.0.0.1:$REG_PORT/probe-$svc:$tag" >/dev/null 2>&1 && loaded=yes
  done
  python3 "$here/report.py" snapshot --registry "http://127.0.0.1:$REG_PORT" --services web,api --tag "$tag" --phase "$phase" \
    --meta "$work/meta-$phase.json" --counts "$counts" --local "$loaded" --out "$work/snap-$phase.json"
}

phase() { # <phase> <mode>   one bake on the stack that is up, counted
  start_proxy "$work/counts-$1.json"
  bake "$1" "$2" "$1" "$work/counts-$1.json"
  stop_proxy
  snapshot "$1" "$1" "$work/counts-$1.json"
}

fresh_stack; phase before-1 default
fresh_stack; phase before-2 default       # the control: the same build again, to know a difference is the change's and not the build's
fresh_stack; phase after-cold registry
phase after-warm registry                 # again, on the layer cache the cold one left: a cache hit must name the same digests

say "result"
python3 "$here/report.py" compare "$work"/snap-before-1.json "$work"/snap-before-2.json "$work"/snap-after-cold.json "$work"/snap-after-warm.json
