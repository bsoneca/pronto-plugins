# pronto-factory job sandbox image (docs/designs/software-factory-build.md).
# Built in Cloud Build for linux/arm64 and linux/amd64 and pulled by digest (never built in the factory VM).
# Contains pinned Claude Code, git, deno, cue, mise, and repo tools; no Docker CLI/socket and no credentials.
FROM debian:bookworm-slim

ARG TARGETARCH
ARG DENO_VERSION=2.5.0
ARG CUE_VERSION=0.16.1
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

# Pinned CUE (matches .mise.toml)
RUN CUE_ARCH=$([ "$TARGETARCH" = "arm64" ] && echo "arm64" || echo "amd64") \
  && curl -fsSL "https://github.com/cue-lang/cue/releases/download/v${CUE_VERSION}/cue_v${CUE_VERSION}_linux_${CUE_ARCH}.tar.gz" \
    | tar -xz -C /usr/local/bin cue \
  && chmod 0755 /usr/local/bin/cue

# mise
RUN curl -fsSL https://mise.run | MISE_INSTALL_PATH=/usr/local/bin/mise sh \
  && chmod 0755 /usr/local/bin/mise

# Non-root developer user and fixed working directories for resumable sessions
RUN useradd -m -u 1000 -s /bin/bash dev \
  && mkdir -p /work/repo /work/claude /cache-base \
  && chown -R dev:dev /work /cache-base

USER dev
WORKDIR /work/repo
ENV HOME=/home/dev \
    CLAUDE_CONFIG_DIR=/work/claude \
    CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1 \
    CUE=/usr/local/bin/cue \
    GIT_AUTHOR_NAME=pronto-factory \
    GIT_AUTHOR_EMAIL=factory@pronto.invalid \
    GIT_COMMITTER_NAME=pronto-factory \
    GIT_COMMITTER_EMAIL=factory@pronto.invalid

ENTRYPOINT ["/bin/bash", "-lc"]
