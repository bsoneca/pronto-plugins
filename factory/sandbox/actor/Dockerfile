# pronto-factory actor image for Agent Substrate (ate.dev) gVisor WorkerPools.
# Built from the repository root:
#   docker build -f factory/sandbox/actor/Dockerfile -t localhost:5001/pronto-factory-actor:local .
FROM debian:bookworm-slim

ARG TARGETARCH
ARG DENO_VERSION=2.5.0
ARG CUE_VERSION=0.16.1
ARG CUE_018_VERSION=0.18.0
ARG CLAUDE_CODE_VERSION=2.1.332
ARG NODE_MAJOR=22

RUN apt-get update -qq && apt-get install -y -qq --no-install-recommends \
    ca-certificates \
    curl \
    git \
    gnupg \
    jq \
    netcat-openbsd \
    openssh-client \
    procps \
    ripgrep \
    sqlite3 \
    unzip \
    xz-utils \
  && rm -rf /var/lib/apt/lists/*

# Node.js + pinned Claude Code CLI
RUN curl -fsSL "https://deb.nodesource.com/setup_${NODE_MAJOR}.x" | bash - \
  && apt-get install -y -qq --no-install-recommends nodejs \
  && npm install -g "@anthropic-ai/claude-code@${CLAUDE_CODE_VERSION}" \
  && npm cache clean --force \
  && rm -rf /var/lib/apt/lists/*

# Pinned Deno
RUN DENO_ARCH=$([ "$TARGETARCH" = "arm64" ] && echo "aarch64-unknown-linux-gnu" || echo "x86_64-unknown-linux-gnu") \
  && curl -fsSL "https://github.com/denoland/deno/releases/download/v${DENO_VERSION}/deno-${DENO_ARCH}.zip" -o /tmp/deno.zip \
  && unzip -q /tmp/deno.zip -d /usr/local/bin \
  && rm -f /tmp/deno.zip \
  && chmod 0755 /usr/local/bin/deno

# Pinned CUE (matches .mise.toml) + CUE 0.18.0 for apps/brawl-chess offline validation
RUN CUE_ARCH=$([ "$TARGETARCH" = "arm64" ] && echo "arm64" || echo "amd64") \
  && curl -fsSL "https://github.com/cue-lang/cue/releases/download/v${CUE_VERSION}/cue_v${CUE_VERSION}_linux_${CUE_ARCH}.tar.gz" \
    | tar -xz -C /usr/local/bin cue \
  && chmod 0755 /usr/local/bin/cue \
  && curl -fsSL "https://github.com/cue-lang/cue/releases/download/v${CUE_018_VERSION}/cue_v${CUE_018_VERSION}_linux_${CUE_ARCH}.tar.gz" \
    | tar -xz -C /tmp cue \
  && mv /tmp/cue /usr/local/bin/cue-0.18 \
  && chmod 0755 /usr/local/bin/cue-0.18

# mise
RUN curl -fsSL https://mise.run | MISE_INSTALL_PATH=/usr/local/bin/mise sh \
  && chmod 0755 /usr/local/bin/mise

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
