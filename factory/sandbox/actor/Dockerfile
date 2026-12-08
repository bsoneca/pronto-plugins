# pronto-factory actor image for Agent Substrate (ate.dev) gVisor WorkerPools.
# Built from the repository root:
#   docker build -f factory/sandbox/actor/Dockerfile -t localhost:5001/pronto-factory-actor:local .
FROM debian:bookworm-slim@sha256:e67eeead736ff7bbe258ef088bff683635c561b1fcfefad0806c1df4ab49ce0e

ARG TARGETARCH
ARG DENO_VERSION=2.5.0
ARG CUE_VERSION=0.16.1
ARG CUE_018_VERSION=0.18.0
ARG MISE_VERSION=2026.12.5
ARG CLAUDE_CODE_VERSION=2.1.332
ARG NODE_VERSION=22.23.5

# Pinned by digest: the base image, Deno, CUE (both versions), mise, Node and the Claude Code native binary; each download is
# checked against a committed SHA-256 before it is extracted or installed, and a version or architecture with no committed
# digest fails the build. Bump a version and its digests together.
# NOT pinned by digest: apt packages (Debian's signed repositories), and the remote modules `deno cache` and `cue mod get`
# fetch further down.
RUN apt-get update -qq && apt-get install -y -qq --no-install-recommends \
    ca-certificates \
    curl \
    git \
    jq \
    netcat-openbsd \
    openssh-client \
    procps \
    ripgrep \
    sqlite3 \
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

# Pinned mise release binary
RUN case "${MISE_VERSION}/${TARGETARCH}" in \
      2026.12.5/arm64) MISE_ARCH=arm64; MISE_SHA=6a229559d0f862ab0d336bea6878fe969b4833c3ee334506fb1c9b20c65365c6 ;; \
      2026.12.5/amd64) MISE_ARCH=x64; MISE_SHA=144e9d71401f86e975375a1b466e8ee419f2e0c3f7a5d5d217e436545e1cc624 ;; \
      *) echo "no committed sha256 for mise ${MISE_VERSION}/${TARGETARCH}" >&2; exit 1 ;; \
    esac \
  && curl -fsSL "https://github.com/jdx/mise/releases/download/v${MISE_VERSION}/mise-v${MISE_VERSION}-linux-${MISE_ARCH}" -o /tmp/mise \
  && echo "${MISE_SHA}  /tmp/mise" | sha256sum -c - \
  && install -m 0755 /tmp/mise /usr/local/bin/mise \
  && rm -f /tmp/mise

# Non-root developer user, actor runner directory, and writable working directories
RUN useradd -m -u 1000 -s /bin/bash dev \
  && mkdir -p /work/repo /work/claude /cache-base /home/dev/.cache/deno /home/dev/.cache/cue /usr/local/lib/factory-actor \
  && chown -R dev:dev /work /cache-base /home/dev/.cache

COPY --chown=dev:dev factory/sandbox/actor/runner.ts /usr/local/lib/factory-actor/runner.ts

USER dev
WORKDIR /work
ENV HOME=/home/dev \
    PORT=8080 \
    DENO_DIR=/home/dev/.cache/deno \
    DENO_NO_UPDATE_CHECK=1 \
    CUE_CACHE_DIR=/home/dev/.cache/cue \
    CUE_CACHE=/home/dev/.cache/cue \
    CLAUDE_CONFIG_DIR=/work/claude \
    CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1 \
    CUE=/usr/local/bin/cue \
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
    github.com/bonisoft3/pronto@v1.28.3 \
    github.com/bonisoft3/bayt@v0.76.0 \
    github.com/bonisoft3/mecha@v0.44.0 \
    github.com/bonisoft3/omnishell@v0.45.0 \
    github.com/bonisoft3/sayt@v0.49.7 \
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

ENTRYPOINT ["deno", "run", "--no-config", "--allow-all", "/usr/local/lib/factory-actor/runner.ts"]
