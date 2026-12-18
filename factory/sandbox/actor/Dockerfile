# pronto-factory actor image for Agent Substrate (ate.dev) gVisor WorkerPools.
# Built from the repository root, with the trimmed pronto context (git archive of origin/main, see pronto-context.sh):
#   factory/sandbox/actor/pronto-context.sh <pronto-checkout> <ctx-dir>
#   docker build -f factory/sandbox/actor/Dockerfile --build-context pronto=<ctx-dir> \
#     -t localhost:5000/pronto-factory-actor:local .
# then `docker push` it through `kubectl -n pronto-factory-registry port-forward svc/factory-registry 5000:5000` (README, in-cluster registry);
# the actor image ref is localhost:30500/pronto-factory-actor@sha256:<digest>.
FROM debian:bookworm-slim@sha256:e67eeead736ff7bbe258ef088bff683635c561b1fcfefad0806c1df4ab49ce0e

ARG TARGETARCH
ARG DENO_VERSION=2.5.0
ARG CUE_VERSION=0.16.1
ARG CUE_018_VERSION=0.18.0
# sayt's launcher pins its own mise (sayt.sh) and looks for it in the sayt cache; this is the one mise in the image.
ARG MISE_VERSION=2026.12.0
ARG SAYT_VERSION=v0.51.1
# Set to 0 to skip the offline proof of the warm gate (never for an image a run uses).
ARG OFFLINE_CHECK=1
# The offline proof's per-step peak-memory bound (GiB): the actor's 9.5 GiB (actorMemoryBytes in
# substrate.cue) minus the 1.5 GiB Claude's share; a proof step whose peak passes it fails the build.
ARG ACTOR_MEM_LIMIT_GIB=8.0
ARG CLAUDE_CODE_VERSION=2.1.332
ARG NODE_VERSION=22.23.5

# Pinned by digest: the base image, Deno, CUE (both versions), mise (sayt's v2026.12.0), the sayt binary, Node and the Claude
# Code native binary; each download is checked against a committed SHA-256 before it is extracted or installed, and a version
# or architecture with no committed digest fails the build. Bump a version and its digests together. The ten tools the
# brawl-chess gate runs (sayt, pronto, omnishell, mecha, bayt, cue, deno, task, nushell, caddy) are installed by `mise install`
# from the app's mise.lock, which checks each download against the lock's checksum, and the sayt tree is compared with the
# lock's tarball below.
# NOT pinned by digest: apt packages (Debian's signed repositories) — including the `npm:playwright` package below, whose system
# libraries come from `playwright install-deps` and are apt too — the remote modules `deno cache` and `cue mod get` fetch
# further down, the app scripts' npm/jsr dependencies (exact versions, integrity from the registry, no committed lock), and
# sayt's own tool stubs other than nu and task (nu.toml and task.toml carry checksums).
RUN apt-get update -qq && apt-get install -y -qq --no-install-recommends \
    build-essential \
    ca-certificates \
    curl \
    git \
    jq \
    netcat-openbsd \
    openssh-client \
    openssl \
    patch \
    pkg-config \
    procps \
    ripgrep \
    sqlite3 \
    tini \
    unzip \
    xz-utils \
  && rm -rf /var/lib/apt/lists/*

# Node.js (official tarball; gates may use it)
RUN case "${NODE_VERSION}/${TARGETARCH}" in \
      22.23.5/arm64) NODE_ARCH=arm64; NODE_SHA=2babb9eb5264860d540849f4b064a6fbdebcdc323657d9d382ce23d313fd5e09 ;; \
      22.23.5/amd64) NODE_ARCH=x64; NODE_SHA=cdeb8670a0c81f51b4dc4ac61919f9b1ad917b304bf8221eb939570663d240f8 ;; \
      *) echo "no committed sha256 for node ${NODE_VERSION}/${TARGETARCH}" >&2; exit 1 ;; \
    esac \
  && curl -fsSL "https://nodejs.org/dist/v${NODE_VERSION}/node-v${NODE_VERSION}-linux-${NODE_ARCH}.tar.xz" -o /tmp/node.tar.xz \
  && echo "${NODE_SHA}  /tmp/node.tar.xz" | sha256sum -c - \
  && tar -xJf /tmp/node.tar.xz -C /usr/local --strip-components=1 --no-same-owner \
  && rm -f /tmp/node.tar.xz

# Claude Code: the native binary from the platform npm tarball (package/claude)
RUN case "${CLAUDE_CODE_VERSION}/${TARGETARCH}" in \
      2.1.332/arm64) CC_ARCH=arm64; CC_SHA=171a15f1192f411094f606a6602d11617e20d69984733ded2a79e85d9f5cc236 ;; \
      2.1.332/amd64) CC_ARCH=x64; CC_SHA=1c89f2f1e0bee93742cff8de9181fc07c702ce0651f1492bb3b97487d3a84af1 ;; \
      *) echo "no committed sha256 for claude-code ${CLAUDE_CODE_VERSION}/${TARGETARCH}" >&2; exit 1 ;; \
    esac \
  && curl -fsSL "https://registry.npmjs.org/@anthropic-ai/claude-code-linux-${CC_ARCH}/-/claude-code-linux-${CC_ARCH}-${CLAUDE_CODE_VERSION}.tgz" -o /tmp/claude.tgz \
  && echo "${CC_SHA}  /tmp/claude.tgz" | sha256sum -c - \
  && tar -xzf /tmp/claude.tgz -C /usr/local/bin --strip-components=1 --no-same-owner package/claude \
  && rm -f /tmp/claude.tgz \
  && chmod 0755 /usr/local/bin/claude

# Pinned Deno
RUN case "${DENO_VERSION}/${TARGETARCH}" in \
      2.5.0/arm64) DENO_ARCH=aarch64-unknown-linux-gnu; DENO_SHA=81d2ef446954429f0dcbcb24cdce115e5bb2c3a3548b79c01b49ec959682ac9b ;; \
      2.5.0/amd64) DENO_ARCH=x86_64-unknown-linux-gnu; DENO_SHA=4561adb06b13f287a3785276cb29f377b7ffb49d54290178223b037e161446d3 ;; \
      *) echo "no committed sha256 for deno ${DENO_VERSION}/${TARGETARCH}" >&2; exit 1 ;; \
    esac \
  && curl -fsSL "https://github.com/denoland/deno/releases/download/v${DENO_VERSION}/deno-${DENO_ARCH}.zip" -o /tmp/deno.zip \
  && echo "${DENO_SHA}  /tmp/deno.zip" | sha256sum -c - \
  && unzip -q /tmp/deno.zip -d /usr/local/bin \
  && rm -f /tmp/deno.zip \
  && chmod 0755 /usr/local/bin/deno

# Chromium's system libraries, for the host integration suite the verify actor runs (`./saytw integrate@host`, PRONTO-3814): the browser
# itself is downloaded by the warm step's own run, the libraries only here, as root, before the dev user exists. The playwright version is
# pinned (a fixed npm version, no `@latest`); the apt packages it installs are not digest-pinned, the same policy as the apt step above.
ARG PLAYWRIGHT_VERSION=1.65.1
RUN deno run -A "npm:playwright@${PLAYWRIGHT_VERSION}" install-deps chromium

# Pinned CUE (matches .mise.toml) + CUE 0.18.0 for apps/brawl-chess offline validation
RUN case "${CUE_VERSION}/${TARGETARCH}" in \
      0.16.1/arm64) CUE_ARCH=arm64; CUE_SHA=3cc715a9e969f87b93c4fa34cfaef5388b93e96efa20b248e8ad6826abd25a83 ;; \
      0.16.1/amd64) CUE_ARCH=amd64; CUE_SHA=5d644c1305a2b86504c8dcd2ec829cf5b4999efc2cf51ee375624e0455f774ae ;; \
      *) echo "no committed sha256 for cue ${CUE_VERSION}/${TARGETARCH}" >&2; exit 1 ;; \
    esac \
  && curl -fsSL "https://github.com/cue-lang/cue/releases/download/v${CUE_VERSION}/cue_v${CUE_VERSION}_linux_${CUE_ARCH}.tar.gz" -o /tmp/cue.tar.gz \
  && echo "${CUE_SHA}  /tmp/cue.tar.gz" | sha256sum -c - \
  && tar -xzf /tmp/cue.tar.gz -C /usr/local/bin cue \
  && rm -f /tmp/cue.tar.gz \
  && chmod 0755 /usr/local/bin/cue
RUN case "${CUE_018_VERSION}/${TARGETARCH}" in \
      0.18.0/arm64) CUE_ARCH=arm64; CUE_SHA=20b99a70821f358413318d80c956d36214aa98f61307af19130d31c3490b8451 ;; \
      0.18.0/amd64) CUE_ARCH=amd64; CUE_SHA=6f763cc20c42174344fbead70737714d63a50c3fa7ec71179e67974c4f9c5f81 ;; \
      *) echo "no committed sha256 for cue ${CUE_018_VERSION}/${TARGETARCH}" >&2; exit 1 ;; \
    esac \
  && curl -fsSL "https://github.com/cue-lang/cue/releases/download/v${CUE_018_VERSION}/cue_v${CUE_018_VERSION}_linux_${CUE_ARCH}.tar.gz" -o /tmp/cue018.tar.gz \
  && echo "${CUE_SHA}  /tmp/cue018.tar.gz" | sha256sum -c - \
  && mkdir -p /tmp/cue018 \
  && tar -xzf /tmp/cue018.tar.gz -C /tmp/cue018 cue \
  && mv /tmp/cue018/cue /usr/local/bin/cue-0.18 \
  && rm -rf /tmp/cue018 /tmp/cue018.tar.gz \
  && chmod 0755 /usr/local/bin/cue-0.18

# Non-root developer user, actor runner directory, and writable working directories
RUN useradd -m -u 1000 -s /bin/bash dev \
  && mkdir -p /work/repo /work/claude /cache-base /home/dev/.cache/deno /home/dev/.cache/cue /home/dev/.cache/sayt /home/dev/.local/share/mise \
    /usr/local/lib/factory-actor /cache-base/unit/brawl-chess \
  && chown -R dev:dev /work /cache-base /home/dev/.cache /home/dev/.local

# mise v2026.12.0 where sayt's launcher expects it ($XDG_CACHE_HOME/sayt/mise-v2026.12.0/mise); /usr/local/bin/mise is a link to it
RUN case "${MISE_VERSION}/${TARGETARCH}" in \
      2026.12.0/arm64) MISE_ARCH=arm64; MISE_SHA=bb784e9341029db819b14cbcd18ab3b9ae3741e3b9d8cd7a1eefcbb3c0a9767e ;; \
      2026.12.0/amd64) MISE_ARCH=x64; MISE_SHA=b917962e5d89fb23b9b7ae313bcae836b8270f52a8627b2c62451bb36db0615c ;; \
      *) echo "no committed sha256 for mise ${MISE_VERSION}/${TARGETARCH}" >&2; exit 1 ;; \
    esac \
  && curl -fsSL "https://github.com/jdx/mise/releases/download/v${MISE_VERSION}/mise-v${MISE_VERSION}-linux-${MISE_ARCH}" -o /tmp/mise \
  && echo "${MISE_SHA}  /tmp/mise" | sha256sum -c - \
  && install -d -o 1000 -g 1000 "/home/dev/.cache/sayt/mise-v${MISE_VERSION}" \
  && install -o 1000 -g 1000 -m 0755 /tmp/mise "/home/dev/.cache/sayt/mise-v${MISE_VERSION}/mise" \
  && ln -s "/home/dev/.cache/sayt/mise-v${MISE_VERSION}/mise" /usr/local/bin/mise \
  && rm -f /tmp/mise

# The sayt binary at the path the apps' saytw launcher checks ($XDG_CACHE_HOME/sayt/<version>-github/sayt-linux-<arch>); the digests
# are the ones committed in apps/brawl-chess/saytw, so it never downloads. Bump with the app's SAYT_VERSION.
RUN case "${SAYT_VERSION}/${TARGETARCH}" in \
      v0.51.1/arm64) SAYT_ARCH=arm64; SAYT_SHA=b686d12c28592bdba12f702fcb1889f547ab2f948890618e4ae843b119ef2dbc ;; \
      v0.51.1/amd64) SAYT_ARCH=x64; SAYT_SHA=468a82c768e03c816ba5f4ac1cc4856dcc13f7b3e8807e48a0cda6796305e47f ;; \
      *) echo "no committed sha256 for sayt ${SAYT_VERSION}/${TARGETARCH}" >&2; exit 1 ;; \
    esac \
  && curl -fsSL "https://github.com/bonisoft3/sayt/releases/download/${SAYT_VERSION}/sayt-linux-${SAYT_ARCH}" -o /tmp/sayt \
  && echo "${SAYT_SHA}  /tmp/sayt" | sha256sum -c - \
  && install -d -o 1000 -g 1000 "/home/dev/.cache/sayt/${SAYT_VERSION}-github" \
  && install -o 1000 -g 1000 -m 0755 /tmp/sayt "/home/dev/.cache/sayt/${SAYT_VERSION}-github/sayt-linux-${SAYT_ARCH}" \
  && rm -f /tmp/sayt

# What the image carries, for the controller's check before Claude starts (substrate.ts, factory/substrate.js saytVersionRefusal): the sayt
# version the checkout's saytw pins must be this one, or `./saytw generate` would download it in an actor that has no network (PRONTO-3562).
# Root-owned like the runner. `actorSayt` in substrate.cue names the same version; a unit case holds the two together.
LABEL pronto.factory.sayt-version="${SAYT_VERSION}"
RUN printf '%s\n' "${SAYT_VERSION}" > /usr/local/lib/factory-actor/sayt-version && chmod 0644 /usr/local/lib/factory-actor/sayt-version

# Root-owned: an actor's own user cannot rewrite its runner or the staleness check.
COPY --chmod=0644 factory/sandbox/actor/runner.ts /usr/local/lib/factory-actor/runner.ts
COPY --chmod=0755 factory/sandbox/actor/hatch-deps.sh /usr/local/lib/factory-actor/hatch-deps.sh
COPY --chmod=0755 factory/sandbox/actor/seed-unit.sh /usr/local/lib/factory-actor/seed-unit.sh

# The cue-budget wrapper (PRONTO-3764), where tests/unit.ts looks for it ($HOME/.local/share/pronto/cue-budget/cue,
# slot.ts beside it: the wrapper's $self/slot.ts fallback, the layout machine/install.sh gives on a Mac) and on the
# dev user's PATH through mise's global config, as install.sh's env._.path does: every `cue` the gate runs (the unit
# suites' through unit.ts, generate/lint/test tools' through mise) claims its memory and cores from the CUE_* budget
# below instead of running raw beside the others. Dev-owned like every other tool here: the budget bounds concurrency,
# it guards nothing.
COPY --chown=1000:1000 --chmod=0755 machine/cue /home/dev/.local/share/pronto/cue-budget/cue
COPY --chown=1000:1000 --chmod=0644 machine/slot.ts /home/dev/.local/share/pronto/cue-budget/slot.ts
RUN mkdir -p /home/dev/.config/mise \
  && printf '[env]\n_.path = ["/home/dev/.local/share/pronto/cue-budget"]\n' > /home/dev/.config/mise/config.toml \
  && chown -R 1000:1000 /home/dev/.config /home/dev/.local

# vector, for lint's journeys-collector check (`vector test`). The app's mise config lists it under the aqua backend, which its own
# settings disable (MISE_DISABLE_TOOLS below), so it is installed here, at the app's version, with the checksums its mise.lock holds.
ARG VECTOR_VERSION=0.59.0
RUN case "${VECTOR_VERSION}/${TARGETARCH}" in \
      0.59.0/arm64) V_ARCH=aarch64-unknown-linux-gnu; V_SHA=644f4db7d158b8ceaed05427599d0706ca59428b263fed985232d379ff89ca46 ;; \
      0.59.0/amd64) V_ARCH=x86_64-unknown-linux-gnu; V_SHA=fb15878d1cd68445e0658792a8fa7ccf02ae8a353c6cc5d6fe867b171993e19f ;; \
      *) echo "no committed sha256 for vector ${VECTOR_VERSION}/${TARGETARCH}" >&2; exit 1 ;; \
    esac \
  && curl -fsSL "https://github.com/vectordotdev/vector/releases/download/v${VECTOR_VERSION}/vector-${VECTOR_VERSION}-${V_ARCH}.tar.gz" -o /tmp/vector.tar.gz \
  && echo "${V_SHA}  /tmp/vector.tar.gz" | sha256sum -c - \
  && mkdir /tmp/vector && tar -xzf /tmp/vector.tar.gz -C /tmp/vector --no-same-owner \
  && install -m 0755 "$(find /tmp/vector -type f -path '*/bin/vector' | head -1)" /usr/local/bin/vector \
  && rm -rf /tmp/vector /tmp/vector.tar.gz \
  && vector --version

# The docker CLI and its compose plugin, for test's schema suite: node/render.nu renders the node with `docker compose config`, which
# reads YAML and needs no daemon (there is none in an actor). Aqua-backend tools in the app's config like vector, so installed here at
# the app's versions with its mise.lock checksums; render.nu finds `docker-compose` on PATH and links it into a docker config of its own.
ARG DOCKER_CLI_VERSION=29.9.3
ARG DOCKER_COMPOSE_VERSION=5.8.0
RUN case "${DOCKER_CLI_VERSION}/${DOCKER_COMPOSE_VERSION}/${TARGETARCH}" in \
      29.9.3/5.8.0/arm64) D_ARCH=aarch64; D_SHA=1b27fd739378ef938401e81ce5afb73b7ad7432d4f598814a9ff5f826bb464d2; C_SHA=1a9c918b2fb49b9c87f0018c64b5abd0d30715155e98dc939779fbaee6c414d3 ;; \
      29.9.3/5.8.0/amd64) D_ARCH=x86_64; D_SHA=3fb5d1f13014c18cc54945bc177c58a9056a482dada031e17d12cf2e6922c973; C_SHA=b8840f5008c447f41fce0a57ae3adeab42c89b1eb6e6012524bcabbfb4ffbaf6 ;; \
      *) echo "no committed sha256 for docker ${DOCKER_CLI_VERSION} / compose ${DOCKER_COMPOSE_VERSION} / ${TARGETARCH}" >&2; exit 1 ;; \
    esac \
  && curl -fsSL "https://download.docker.com/linux/static/stable/${D_ARCH}/docker-${DOCKER_CLI_VERSION}.tgz" -o /tmp/docker.tgz \
  && echo "${D_SHA}  /tmp/docker.tgz" | sha256sum -c - \
  && tar -xzf /tmp/docker.tgz -C /usr/local/bin --strip-components=1 --no-same-owner docker/docker \
  && curl -fsSL "https://github.com/docker/compose/releases/download/v${DOCKER_COMPOSE_VERSION}/docker-compose-linux-${D_ARCH}" -o /tmp/docker-compose \
  && echo "${C_SHA}  /tmp/docker-compose" | sha256sum -c - \
  && install -m 0755 /tmp/docker-compose /usr/local/bin/docker-compose \
  && rm -f /tmp/docker.tgz /tmp/docker-compose \
  && docker --version && docker-compose version

USER dev
WORKDIR /work
ENV HOME=/home/dev \
    PORT=8080 \
    XDG_CACHE_HOME=/home/dev/.cache \
    MISE_DATA_DIR=/home/dev/.local/share/mise \
    DENO_DIR=/home/dev/.cache/deno \
    DENO_NO_UPDATE_CHECK=1 \
    CUE_CACHE_DIR=/home/dev/.cache/cue \
    CUE_CACHE=/home/dev/.cache/cue \
    CLAUDE_CONFIG_DIR=/work/claude \
    CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1 \
    GIT_AUTHOR_NAME=pronto-factory \
    GIT_AUTHOR_EMAIL=factory@pronto.invalid \
    GIT_COMMITTER_NAME=pronto-factory \
    GIT_COMMITTER_EMAIL=factory@pronto.invalid

# The context filter is factory/sandbox/actor/Dockerfile.dockerignore (BuildKit only): it keeps .git, .env*, keys,
# .claude/ and local settings out of this layer. Do not build this image with the legacy builder.
# NOTE: the github.com/bonisoft3/* CUE module versions below are pinned by hand and must match the
# versions the repo's cue.mod resolves; bump them together when the repo moves.
# Pre-warm DENO_DIR and CUE_CACHE_DIR for offline test/gate execution inside api.anthropic.com-only egress.
# The repo is bind-mounted for this one step (BuildKit), never copied into a layer: only the caches it fills stay in the image.
RUN --mount=type=bind,source=.,target=/tmp/preload-repo deno cache --no-config \
    /usr/local/lib/factory-actor/runner.ts \
    /tmp/preload-repo/tests/unit.ts \
    /tmp/preload-repo/tests/unit/registry.js \
    /tmp/preload-repo/factory/run.ts \
    /tmp/preload-repo/factory/substrate.ts \
    /tmp/preload-repo/factory/vm.ts \
    /tmp/preload-repo/factory/ledger.ts \
  && mkdir -p /tmp/cue-warm \
  && cd /tmp/cue-warm \
  && cue-0.18 mod init local.dev/warm@v0 \
  && cue-0.18 mod get \
    github.com/bonisoft3/pronto@v1.37.1 \
    github.com/bonisoft3/bayt@v0.81.0 \
    github.com/bonisoft3/mecha@v0.53.0 \
    github.com/bonisoft3/omnishell@v0.53.0 \
    github.com/bonisoft3/sayt@${SAYT_VERSION} \
  && printf '%s\n' \
    'package warm' \
    'import (' \
    '  baytcore "github.com/bonisoft3/bayt/core:bayt"' \
    '  "github.com/bonisoft3/pronto"' \
    '  "github.com/bonisoft3/pronto/bootstrap"' \
    '  prontobuilders "github.com/bonisoft3/pronto/builders:bayt"' \
    '  prontoclusters "github.com/bonisoft3/pronto/clusters:mecha"' \
    '  "github.com/bonisoft3/pronto/distribution"' \
    '  "github.com/bonisoft3/pronto/k8s/schema"' \
    '  prontoloops "github.com/bonisoft3/pronto/loops:sayt"' \
    '  prontoterminals "github.com/bonisoft3/pronto/terminals:omnishell"' \
    ')' \
    '_refs: [baytcore, pronto, bootstrap, prontobuilders, prontoclusters, distribution, schema, prontoloops, prontoterminals]' \
    > /tmp/cue-warm/warm.cue \
  && cue-0.18 mod tidy \
  && cd /work \
  && rm -rf /tmp/cue-warm

# No CUE=... here: pronto's generators honour $CUE over PATH, and a pinned 0.16.1 there made `./saytw generate` refuse the app's
# language v0.18.0 (PRONTO-944's stale generated files). Under `mise x` the app's cue (0.18.0, from its lock) is first on PATH;
# this repo's tests/unit.ts takes `cue` from PATH when $CUE is unset.
# Tools in the app's mise config that cannot install here and that generate, lint and test never run: the aqua backend is
# disabled by the app's own settings (docker, kubectl, sops, crane, vector: integrate/launch/release only), and pronto-csharp
# (Unity) has no linux build in the lock. Without this, `./saytw generate`'s `bayt:setup` (a plain `mise install`) fails on a
# fresh clone. Set for the whole image so the warm step, the offline proof and the actors agree.
ENV MISE_DISABLE_TOOLS=aqua:docker/buildx,aqua:docker/cli,aqua:docker/compose,aqua:getsops/sops,aqua:google/go-containerregistry,aqua:kubernetes/kubernetes/kubectl,aqua:vectordotdev/vector,github:bsoneca/pronto-csharp

# The cue budget every cue in the image claims from (PRONTO-3764), under the wrapper's own names (machine/cue,
# machine/slot.ts): the actor is 9.5 GiB and 2 CPUs (actorMemoryBytes in substrate.cue), so the pool holds 5 of the
# 9.5 GiB (the rest is Claude's and the gate's remainder; a learned claim over 5, lint's ~7 GiB vet, runs alone), 2 cue cores, a never-seen evaluation claims 4 until its
# peak is learned, and one cue never runs over 2 cores (GOMAXPROCS). Set before the warm step so the warm run, the
# offline proof and the actor's own runs claim from one budget: the peaks they learn land in
# /home/dev/.cache/pronto/cue-mem, which the image ships, so an actor's first gate claims what the evaluations
# really hold, not the 4 of a first sight.
ENV CUE_MEM_GB=5 \
    CUE_CORES=2 \
    CUE_UNKNOWN_GB=4 \
    CUE_MAX_CORES=2 \
    GOMAXPROCS=2 \
    GOMEMLIMIT=3GiB

# Warm the toolchain by running the real brawl-chess gate once, with network, on a throwaway copy of the pronto context
# (BuildKit `--build-context pronto=<dir>`, a git archive of origin/main made by pronto-context.sh): the copy lives in /tmp inside
# this one RUN and is deleted at its end, so only the caches stay in the layer: the mise installs and downloads, the sayt cache
# (tool stubs for nu and task, the sayt tree), DENO_DIR and the cue module cache. Tools are installed by `mise install` from the
# app's mise.lock (locked = true: each download is checked against the lock's checksum); the remote deno modules the app's scripts
# import with --no-config are fetched by the gate itself.
RUN --mount=type=bind,from=pronto,source=.,target=/ctx \
    set -eu; \
    # /.dockerenv must be absent here: machine/cue lets a container's cue straight through, and the
    # actor (containerd + gVisor) has no such marker. BuildKit's runc executor creates no /.dockerenv,
    # and these RUNs run as dev, so the passthrough does not fire and the gate runs budgeted as in the
    # actor — budget and learning and all. The test fails the build if a marker appears.
    test ! -e /.dockerenv \
    && cp -r /ctx /tmp/pronto-warm \
    && cd /tmp/pronto-warm \
    && git init -q && git add -A && git -c user.email=factory@pronto.invalid -c user.name=warm commit -qm warm \
    && cd apps/brawl-chess \
    && export MISE_TRUSTED_CONFIG_PATHS=/tmp/pronto-warm \
    && GATE_TOOLS="github:bonisoft3/sayt github:bonisoft3/pronto github:bonisoft3/omnishell github:bonisoft3/mecha github:bonisoft3/bayt github:cue-lang/cue github:denoland/deno github:go-task/task github:nushell/nushell github:caddyserver/caddy" \
    && mise install \
    && for t in $GATE_TOOLS; do mise where "$t" >/dev/null || { echo "gate tool $t is not installed" >&2; exit 1; }; done \
    && export MISE_AUTO_INSTALL=false MISE_EXEC_AUTO_INSTALL=false \
    && ./saytw generate && ./saytw lint && UNIT_ALL=1 ./saytw test \
    && test -z "$(git status --porcelain --untracked-files=all)" \
    && rm -f hatch-src/.bundle-sha && ./saytw generate \
    && test -f hatch-src/.bundle-sha \
    && test -d "${DENO_DIR}/npm/registry.npmjs.org/vite" \
    && /usr/local/lib/factory-actor/hatch-deps.sh write /tmp/pronto-warm \
    # The host integration suite (`./saytw integrate@host`, PRONTO-3814), warm: the host tools under mise's `host` env, then the
    # whole suite once with network, so the verify actor (deny-all egress) needs no download for it. Everything it leaves behind (the
    # downloaded browsers, the scenario records, the premium records) is either a cache the image ships or is removed after the
    # offline proof below.
    && HOST_BINS="process-compose postgres pg_ctl postgrest hydra flagd caddy redis-server" \
    # The host tools' postinstall scripts (postgres, postgrest, redis) call `nu`, which only mise puts on PATH.
    && NU_DIR="$(dirname "$(mise which nu)")" \
    && PATH="$NU_DIR:$PATH" MISE_ENV=host mise install \
    && for b in $HOST_BINS; do MISE_ENV=host mise which "$b" >/dev/null || { echo "host tool $b is not installed" >&2; exit 1; }; done \
    # Auto-install back on for this networked run only: the stack fetches tools on demand (hydra's `mise x ...crane...` pulls the
    # identity bundle into ~/.cache/pronto-identity), and those installs and caches are what the offline proof then reuses.
    # The identity targets run two tools the app's lock does not hold, so locked mode refuses them: crane
    # (`mise x github:google/go-containerregistry[bin=crane]@v0.20.2`, pronto's generated process-compose) and Hydra
    # (`mise x github:ory/hydra[asset_pattern=...]@26.2.0`, the identity image's hydra/local.sh). Install both unlocked here, with
    # network, and later `mise x` calls find them installed. Neither is in a lock, so each installed binary is held to a committed
    # sha256 (the binary inside the release tarball, whose own sha256 matched the release's checksums.txt) and the build fails on
    # any other; PRONTO-3818 moves them into the lock.
    # Installed from /, outside the app's config, with the lockfile off too: inside it, an unlocked install re-locks the whole config
    # (the private pronto-csharp included) and fails. A later locked `mise x` of the same spec finds it installed.
    && case "${TARGETARCH}" in \
      arm64) HYDRA_ARCH=arm64; CRANE_SHA=1dd7affc6f3e65b3f2d4b2ceed85f2b23bcf6d2165b962c9040d5a2e5ca5a23e; HYDRA_SHA=3ae75e02eb5dd20f6dc0ef4729007f77ffcd925d816b9a8e25f9152d6bf7d529 ;; \
      amd64) HYDRA_ARCH=64bit; CRANE_SHA=7e00f53d871214a6eff6f67eef434745af6fd5e1c04fb563df37b93cc352f8c1; HYDRA_SHA=5420126fcc96e23243f578801a68ea58a0bee74b38d431e4f29d92c3ba4bc928 ;; \
      *) echo "no committed sha256 for crane and hydra on ${TARGETARCH}" >&2; exit 1 ;; \
    esac \
    && (cd / && MISE_LOCKED=false MISE_LOCKFILE=false mise install "github:google/go-containerregistry[bin=crane]@v0.20.2" \
         "github:ory/hydra[asset_pattern=hydra_*-linux_sqlite_${HYDRA_ARCH}.tar.gz]@26.2.0") \
    && for t in "go-containerregistry crane ${CRANE_SHA}" "ory-hydra hydra ${HYDRA_SHA}"; do set -- $t; \
         f=$(find "$HOME/.local/share/mise/installs" -path "*$1*" -type f -name "$2"); \
         [ -n "$f" ] && [ "$(printf '%s\n' "$f" | wc -l)" -eq 1 ] || { echo "want one installed $2, found: ${f:-none}" >&2; exit 1; }; \
         echo "$3  $f" | sha256sum -c - || exit 1; done \
    # INTEGRATE_LOCAL_DRIVERS=all: the scenario runner reads and writes its green records only then (pronto apps/*/tests/scenarios/select.ts, the local gate selection on a localhost door), so the records this run leaves (kept in the image, PRONTO-3883) are what a trial integrate@host selects by; the verify verb sets it too.
    # MENU_TIME=report: brawl-chess's menu budget (tests/menu-budget.ts) holds its time only on the phone profile's machine; this
    # image build (8 vCPUs, BuildKit's runc) and the gVisor verify actor are slower than that profile (13.8/8.6/7.8 s against 6 s, build 9), as the rc preview's Cloud Build is,
    # so the time is reported here while the bytes and the `after` list still hold. The Mac's release rehearsal holds the time.
    # SCENARIOS_SOFTWARE_GL=skip: this VM has no GPU, so Chromium draws WebGL in SwiftShader and the scenarios whose actors draw the
    # 3D stage starve (fun-fights-last-blow's open took 38.9 s, build 10); the runner leaves out what its app's needsGpu names and
    # lists it as not run here, never as passed (tests/scenarios/gpu.ts). The Mac's release rehearsal, on a GPU, runs them.
    && env MISE_AUTO_INSTALL=true MISE_EXEC_AUTO_INSTALL=true INTEGRATE_LOCAL_DRIVERS=all SCENARIOS_ALL=1 MENU_TIME=report SCENARIOS_SOFTWARE_GL=skip STACK_CLAIM_WEIGHT=2 ./saytw integrate@host \
    && cd / && rm -rf /tmp/pronto-warm "$HOME/.cache/pronto/premium" /tmp/bayt-host-*

# hatch build fetches hatch-src's npm packages (vite and the rest, from its deno.lock) and runs only when hatch-src's sources differ
# from the committed bundle's stamp, so the plain gate above never fetches them. The extra `rm -f hatch-src/.bundle-sha` + generate in
# the warm step forces that build once with network, filling DENO_DIR's npm cache; the same forced build runs again in the offline
# proof below. hatch-deps.sh records the hash of hatch-src's deno.lock and package files at warm time; substrate.ts's Actor 2
# preflight compares it with the checkout, so a moved lockfile fails with "rebuild the actor image", not a DNS error.

# The same warm run for apps/coach (PRONTO-3816): an actor has no egress but the Anthropic API, and coach pins newer pronto, mecha and
# omnishell than brawl-chess does (1.38.0 against 1.37.0, 0.54.0 against 0.53.0), so its gate fetches tools and modules brawl-chess's
# never asks for. No hatch-deps record here: hatch-src is brawl-chess only, and the pins record of apps/coach is written by the brawl-chess
# warm's `hatch-deps.sh write` (it records every app in that copy). The host-profile install below runs coach's secret.sh, which makes the
# stack's five secrets under ~/.cache/pronto/coach: they are removed at the end, so each actor mints its own.
RUN --mount=type=bind,from=pronto,source=.,target=/ctx \
    set -eu; \
    test ! -e /.dockerenv \
    && cp -r /ctx /tmp/pronto-warm-coach \
    && cd /tmp/pronto-warm-coach \
    && git init -q && git add -A && git -c user.email=factory@pronto.invalid -c user.name=warm commit -qm warm \
    && cd apps/coach \
    && export MISE_TRUSTED_CONFIG_PATHS=/tmp/pronto-warm-coach \
    && GATE_TOOLS="github:bonisoft3/sayt github:bonisoft3/pronto github:bonisoft3/omnishell github:bonisoft3/mecha github:bonisoft3/bayt github:cue-lang/cue github:denoland/deno github:go-task/task github:nushell/nushell github:caddyserver/caddy" \
    && mise install \
    && for t in $GATE_TOOLS; do mise where "$t" >/dev/null || { echo "gate tool $t is not installed" >&2; exit 1; }; done \
    # Coach's unit cases start a real postgres from its host tool set (MISE_ENV=host): postgres, postgrest and redis build from source
    # in postinstall scripts that call `nu`, which only mise puts on PATH.
    && NU_DIR="$(dirname "$(mise which nu)")" \
    && PATH="$NU_DIR:$PATH" MISE_ENV=host mise install \
    && export MISE_AUTO_INSTALL=false MISE_EXEC_AUTO_INSTALL=false \
    && ./saytw generate && ./saytw lint && UNIT_ALL=1 ./saytw test \
    && test -z "$(git status --porcelain --untracked-files=all)" \
    && cd / && rm -rf /tmp/pronto-warm-coach "${XDG_CACHE_HOME:-$HOME/.cache}/pronto/coach"

# The sayt tree's tool stub (sayt-full) carries no checksum; the same tarball is in the app's mise.lock. Compare what the stub
# installed with the lock's tarball (sha256 from mise.lock, never from the download itself) and fail on any file that differs.
RUN --mount=type=bind,from=pronto,source=.,target=/ctx \
    set -eu; \
    case "${TARGETARCH}" in arm64) SF=linux-arm64 ;; amd64) SF=linux-x64 ;; *) echo "no sayt-full arch for ${TARGETARCH}" >&2; exit 1 ;; esac; \
    LOCK_SHA=$(awk -v p="github:bonisoft3/sayt\".\"platforms.${SF}\"" 'index($0,p){f=1;next} f&&/^checksum/{gsub(/.*sha256:|"/,"");print;exit}' /ctx/apps/brawl-chess/mise.lock); \
    test -n "$LOCK_SHA"; \
    curl -fsSL "https://github.com/bonisoft3/sayt/releases/download/${SAYT_VERSION}/sayt-${SF}.tar.gz" -o /tmp/sayt-full.tar.gz \
    && echo "${LOCK_SHA}  /tmp/sayt-full.tar.gz" | sha256sum -c - \
    && mkdir /tmp/sayt-full && tar -xzf /tmp/sayt-full.tar.gz -C /tmp/sayt-full --no-same-owner \
    && cd /tmp/sayt-full \
    && find . -type f | while read -r f; do \
         want=$(sha256sum "$f" | cut -d' ' -f1); \
         find "${MISE_DATA_DIR}/installs" -path '*sayt*' -type f -name "$(basename "$f")" -exec sha256sum {} + | grep -q "^${want}" \
           || { echo "sayt-full: $f is not what the stub installed (or is missing)" >&2; exit 1; }; \
       done \
    && cd / && rm -rf /tmp/sayt-full /tmp/sayt-full.tar.gz

# What an actor runs with: nothing installs or downloads on its own, and the checkout the controller clones to /work/repo is trusted.
ENV MISE_AUTO_INSTALL=false \
    MISE_EXEC_AUTO_INSTALL=false \
    MISE_OFFLINE=1 \
    MISE_TRUSTED_CONFIG_PATHS=/work/repo

# Offline proof and unit-suite records (PRONTO-3630): the same gate again on a fresh copy at /work/repo, the path the actor's checkout has at run
# time, with no network and the env an actor runs with (the ENV above), so a download the warm step missed fails this build rather than a paid
# run. A unit suite's green-run record (`.task/unit/<suite>/<slot>.json`) is keyed by the suite's inputs, paths relative to the app included, and the env
# it read, so these records are the ones an actor's own gate would write. They are kept in /cache-base/unit/brawl-chess (the build fails if there
# are none) and seed-unit.sh seeds them into Actor 1's checkout. The build then proves the seed: on an emptied /work/repo, a fresh checkout of the
# same context, seeded, must report every suite cached on a plain `./saytw test` (no UNIT_ALL); a suite that runs fails the build, but `store` and
# `schema`: each records the whole app folder (`tree .`), which holds `.pronto/development/mecha-coverage.json`, a 3.6 MB report of the test run's own
# mechaCoverage check, written while the suites run and different on every run (measured: two runs, two hashes), so no record of theirs can match another
# run, the actor's own included: they are expected to run, and only for that reason. sayt hides each suite's output in the per-suite log named on its
# `✓ test <suite>` line, so the proof reads the `<suite>: cached|runs, <reason>` line from there. /work/repo is
# emptied at the end, so the image ships it empty. OFFLINE_CHECK=0 skips only the forced `hatch build` check (the record and the proof always run).
RUN --network=none --mount=type=bind,from=pronto,source=.,target=/ctx \
    set -eu; \
    # /.dockerenv must be absent here, as in the warm step: the gate must run under the cue-budget
    # wrapper (the actor has no such marker; BuildKit's runc executor creates none and these RUNs run
    # as dev), claiming from the CUE_* budget and learning its peaks into /home/dev/.cache/pronto/cue-mem,
    # which the image ships for the actor's own runs. The test fails the build if a marker appears.
    test ! -e /.dockerenv; \
    # memstep <step> <limit GiB> <cmd...>: runs one gate step in the background and samples every
    # second the summed RSS of all its processes (`ps -eo rss=`), keeping the maximum — the step's
    # total memory, not one process's; prints `actor-proof memory <step> <GiB> (summed RSS peak)`,
    # and fails the build when the step fails, over the limit, or with no measurement — the actor's
    # 9.5 GiB (actorMemoryBytes) minus 1.5 GiB for Claude, ACTOR_MEM_LIMIT_GIB.
    memstep() { \
      step=$1; lim=$2; shift 2; \
      "$@" & pid=$!; \
      kb=; \
      while :; do \
        s=$(ps -eo rss= 2>/dev/null | awk '{ t += $1 } END { print t + 0 }') || s=; \
        if [ -n "$s" ]; then \
          if [ -z "$kb" ] || [ "$s" -gt "$kb" ]; then kb=$s; fi; \
        fi; \
        st=$(ps -o stat= -p "$pid" 2>/dev/null) || st=; \
        [ -z "$st" ] && break; \
        case "$st" in Z*) break ;; esac; \
        sleep 1; \
      done; \
      if ! wait "$pid"; then echo "actor-proof: step $step failed" >&2; exit 1; fi; \
      if [ -z "$kb" ]; then echo "actor-proof: step $step has no memory measurement" >&2; exit 1; fi; \
      gib=$(awk -v k="$kb" 'BEGIN { printf "%.2f", k / 1048576 }'); \
      echo "actor-proof memory $step $gib (summed RSS peak)"; \
      if awk -v k="$kb" -v g="$lim" 'BEGIN { exit !(k / 1048576 > g) }'; then \
        echo "actor-proof: step $step peaked at ${gib} GiB, over the ${lim} GiB bound" >&2; exit 1; \
      fi; \
    }; \
    cp -r /ctx/. /work/repo/ \
    && cd /work/repo \
    && git init -q && git add -A && git -c user.email=factory@pronto.invalid -c user.name=warm commit -qm warm \
    && cd apps/brawl-chess \
    && memstep generate "$ACTOR_MEM_LIMIT_GIB" ./saytw generate \
    && memstep lint "$ACTOR_MEM_LIMIT_GIB" ./saytw lint \
    && memstep test "$ACTOR_MEM_LIMIT_GIB" env UNIT_ALL=1 ./saytw test \
    && test -z "$(git status --porcelain --untracked-files=all)" \
    # No integrate@host here: under --network=none Chromium has only loopback, so navigator.onLine is false and omnishell's shell
    # waits for an `online` event before adopting a served (ssg/ssr) document; the visual lint never sees a settled screen
    # (PRONTO-3814, build 12). The verify actor's pod has an interface, so its lint is online. The warm step above runs the whole
    # suite (with network) instead.
    && if [ "${OFFLINE_CHECK}" = "1" ]; then \
         rm -f hatch-src/.bundle-sha && ./saytw generate \
         && test -f hatch-src/.bundle-sha \
         && /usr/local/lib/factory-actor/hatch-deps.sh check /work/repo; \
       fi \
    && ls .task/unit/*/*.json >/dev/null \
    && cp -R .task/unit/. /cache-base/unit/brawl-chess/ \
    && cd / && find /work/repo -mindepth 1 -delete \
    && cp -r /ctx/. /work/repo/ \
    && cd /work/repo \
    && git init -q && git add -A && git -c user.email=factory@pronto.invalid -c user.name=warm commit -qm warm \
    && /usr/local/lib/factory-actor/seed-unit.sh /work/repo brawl-chess \
    && cd apps/brawl-chess \
    && ./saytw test > /tmp/seeded-test.log 2>&1 || { cat /tmp/seeded-test.log; exit 1; }; \
    sed -n 's/^.*✓ test \([A-Za-z0-9_-][A-Za-z0-9_-]*\) (.*log: \([^ )]*\)).*$/\2/p' /tmp/seeded-test.log \
      | while read -r f; do grep -aEm1 '^[A-Za-z0-9_-]+: (runs|cached),' "$f" || true; done > /tmp/seeded-suites.log; \
    n=$(ls /cache-base/unit/brawl-chess | wc -l); \
    if [ "$(wc -l < /tmp/seeded-suites.log)" != "$n" ]; then \
      echo "a plain test on a fresh seeded checkout: expected a cached/runs line from each of the $n suites with a record:" >&2; cat /tmp/seeded-suites.log >&2; exit 1; \
    fi; \
    if grep -Ev ': cached,|^(store|schema): runs, its inputs changed: tree \.$' /tmp/seeded-suites.log >&2; then \
      echo "a plain test on a fresh seeded checkout ran suites (the unit records do not match):" >&2; exit 1; \
    fi; \
    if ! grep -q ': cached,' /tmp/seeded-suites.log; then \
      echo "a plain test on a fresh seeded checkout reported no suite cached:" >&2; cat /tmp/seeded-suites.log >&2; exit 1; \
    fi; \
    rm -f /tmp/seeded-test.log /tmp/seeded-suites.log; cd / && find /work/repo -mindepth 1 -delete; \
    # Keep ~/.cache/pronto/cue-mem, the learned peaks the image ships, and also ~/.cache/pronto/scenarios,
    # the green records the warm step's full pass wrote — a trial's integrate@host then runs only the
    # scenarios its change touches (a record whose inputs no longer match is simply not used) (PRONTO-3883).
    # The rest of what the wrapper learned here (the slot ledger, the stack reservations, the cue-cache log)
    # is this build's own state, and so is everything the integration proof left behind — the premium
    # records under ~/.cache/pronto, and the host's own folders in /tmp.
    rm -rf "$HOME/.cache/pronto/stacks" "$HOME/.cache/pronto/cue-cache.log" "$HOME/.cache/pronto/slot-mem" \
      "$HOME/.cache/pronto/premium" /tmp/bayt-host-*

# The same offline proof for apps/coach (PRONTO-3816), under the env an actor runs with (the ENV above) and no network: the gate the
# warm step ran with network must run again with nothing to fetch, or a coach attempt on target would fail offline. Each step's peak is
# bounded like brawl-chess's. The unit-record seeding above is brawl-chess only: coach has no records to seed.
RUN --network=none --mount=type=bind,from=pronto,source=.,target=/ctx \
    set -eu; \
    # memstep <step> <limit GiB> <cmd...>: as in the brawl-chess proof above — the step's summed RSS peak, sampled each
    # second, failing the build over ACTOR_MEM_LIMIT_GIB or with no measurement.
    memstep() { \
      step=$1; lim=$2; shift 2; \
      "$@" & pid=$!; \
      kb=; \
      while :; do \
        s=$(ps -eo rss= 2>/dev/null | awk '{ t += $1 } END { print t + 0 }') || s=; \
        if [ -n "$s" ]; then \
          if [ -z "$kb" ] || [ "$s" -gt "$kb" ]; then kb=$s; fi; \
        fi; \
        st=$(ps -o stat= -p "$pid" 2>/dev/null) || st=; \
        [ -z "$st" ] && break; \
        case "$st" in Z*) break ;; esac; \
        sleep 1; \
      done; \
      if ! wait "$pid"; then echo "actor-proof: step $step failed" >&2; exit 1; fi; \
      if [ -z "$kb" ]; then echo "actor-proof: step $step has no memory measurement" >&2; exit 1; fi; \
      gib=$(awk -v k="$kb" 'BEGIN { printf "%.2f", k / 1048576 }'); \
      echo "actor-proof memory $step $gib (summed RSS peak)"; \
      if awk -v k="$kb" -v g="$lim" 'BEGIN { exit !(k / 1048576 > g) }'; then \
        echo "actor-proof: step $step peaked at ${gib} GiB, over the ${lim} GiB bound" >&2; exit 1; \
      fi; \
    }; \
    test ! -e /.dockerenv \
    && cp -r /ctx/. /work/repo/ \
    && cd /work/repo \
    && git init -q && git add -A && git -c user.email=factory@pronto.invalid -c user.name=warm commit -qm warm \
    && cd apps/coach \
    && memstep coach-generate "$ACTOR_MEM_LIMIT_GIB" ./saytw generate \
    && memstep coach-lint "$ACTOR_MEM_LIMIT_GIB" ./saytw lint \
    && memstep coach-test "$ACTOR_MEM_LIMIT_GIB" env UNIT_ALL=1 ./saytw test \
    && test -z "$(git status --porcelain --untracked-files=all)" \
    && cd / && find /work/repo -mindepth 1 -delete \
    && rm -rf "$HOME/.cache/pronto/stacks" "$HOME/.cache/pronto/cue-cache.log" "$HOME/.cache/pronto/slot-mem" "${XDG_CACHE_HOME:-$HOME/.cache}/pronto/coach"

# The kept records are the trusted copy the seed starts from: root-owned and read-only (dirs 0755, files 0644), so the actor (dev) cannot rewrite them;
# seed-unit.sh copies them into the dev-owned checkout. /cache-base itself is root's too, so dev cannot swap /cache-base/unit for another folder.
USER root
RUN chown -R root:root /cache-base \
 && chmod 0755 /cache-base \
 && find /cache-base/unit -type d -exec chmod 0755 {} + \
 && find /cache-base/unit -type f -exec chmod 0644 {} +
USER dev

# PID 1 is tini, not Deno (PRONTO-3627): Deno never reaps orphans, so a process the gate's suites kill (brawl-chess's slot suite kills a browser
# tree) stays a zombie that a liveness probe (kill -0) still sees, and the verify's `UNIT_ALL=1 ./saytw test` can never pass. -s: reap as a
# subreaper even if tini is not PID 1. substrate.ts refuses a run whose actor's /proc/1/comm is not tini (stale image), before any spend.
ENTRYPOINT ["/usr/bin/tini", "-s", "--", "deno", "run", "--no-config", "--allow-all", "/usr/local/lib/factory-actor/runner.ts"]
