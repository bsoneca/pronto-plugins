# The factory controller (PRONTO-3374): `substrate run` as a Kubernetes Job, in the cluster it drives. No secret is baked in: the GitHub token, the
# caps and the ServiceAccount tokens are mounted by the Job (`controllerJobManifest` in factory/substrate.js).
# Build with factory/sandbox/controller/build.sh (from the repo root, through machine/slot.ts): it tars the files COPY'd below into the Colima VM, adds
# `kubectl-ate` (the ate CLI, built by `go install ./cmd/kubectl-ate` from the ate checkout the cluster runs; static, linux/arm64, checked against ATE_SHA256),
# builds `localhost:5000/pronto-factory-controller:local` and prunes the build cache. Push it (factory/README.md, "Controller image") and put the pushed
# digest in factory/substrate.cue (`controllerJob.image`). Rebuild and re-pin when a file COPY'd below changes (`controllerJob.image` is not one of them: the
# check is the contents, not byte-identical digests) or a tool version here moves. The contents' hash (factory/imagehash.ts) is the image's label
# `pronto.factory.source-hash` and `controllerJob.sourceHash` in substrate.cue; a unit case and `submit` refuse a pin whose hash is not the checkout's.
# The base is the meter's (denoland/deno:alpine-2.5.0, pinned by digest); every downloaded binary is pinned by sha256 and the build fails on a mismatch.
FROM denoland/deno:alpine-2.5.0@sha256:8f58f398552de8ee5028b69bd92370d0703bcec220adcfc68a07669f1be241f3 AS fetch
USER root
RUN apk add --no-cache curl
ARG KUBECTL_VERSION=v1.37.3
ARG KUBECTL_SHA256=da160b41491cc5c5e575d78bb665810fb900f70fad666d834094b24ec56d304f
ARG GH_VERSION=2.107.0
ARG GH_SHA256=2aa49071b5cc4665ae6f3af7d513f874fa9a648daf0aa4107f0630444ffbca1f
ARG GITLEAKS_VERSION=8.30.1
ARG GITLEAKS_SHA256=e4a487ee7ccd7d3a7f7ec08657610aa3606637dab924210b3aee62570fb4b080
ARG ATE_SHA256=0aafb4f91fb635db0b8d8bcac0d680b8d4bbaeda283fba2e713158e4b0486362
WORKDIR /dl
COPY kubectl-ate /dl/kubectl-ate
RUN set -eu; \
    [ "$(uname -m)" = aarch64 ] || { echo "the pinned binaries are linux/arm64"; exit 1; }; \
    echo "${ATE_SHA256}  kubectl-ate" | sha256sum -c -; \
    curl -fsSLo kubectl "https://dl.k8s.io/release/${KUBECTL_VERSION}/bin/linux/arm64/kubectl"; \
    echo "${KUBECTL_SHA256}  kubectl" | sha256sum -c -; \
    curl -fsSLo gh.tgz "https://github.com/cli/cli/releases/download/v${GH_VERSION}/gh_${GH_VERSION}_linux_arm64.tar.gz"; \
    echo "${GH_SHA256}  gh.tgz" | sha256sum -c -; \
    tar -xzf gh.tgz --strip-components=2 "gh_${GH_VERSION}_linux_arm64/bin/gh"; \
    curl -fsSLo gitleaks.tgz "https://github.com/gitleaks/gitleaks/releases/download/v${GITLEAKS_VERSION}/gitleaks_${GITLEAKS_VERSION}_linux_arm64.tar.gz"; \
    echo "${GITLEAKS_SHA256}  gitleaks.tgz" | sha256sum -c -; \
    tar -xzf gitleaks.tgz gitleaks; \
    chmod 0755 kubectl kubectl-ate gh gitleaks

FROM denoland/deno:alpine-2.5.0@sha256:8f58f398552de8ee5028b69bd92370d0703bcec220adcfc68a07669f1be241f3
USER root
# Pinned (Alpine 3.22): a repository that no longer carries these versions fails the build rather than changing the tools silently.
RUN apk add --no-cache git=2.49.1-r0 ca-certificates=20261020-r0
COPY --from=fetch /dl/kubectl /dl/kubectl-ate /dl/gh /dl/gitleaks /usr/local/bin/

WORKDIR /app
COPY factory/substrate.ts factory/substrate.js factory/registry.js factory/substrate.json factory/config.json factory/meter.js factory/meter.json factory/prices.json /app/factory/
COPY factory/controller.js factory/actorproxy.ts factory/imagehash.ts factory/run.js factory/publish.ts factory/publish.js factory/ghtoken.ts factory/state.ts factory/ledger.ts factory/ledger.js factory/vm.ts factory/vm.js /app/factory/
COPY devflow/spec.ts devflow/flow.js devflow/notify.js devflow/plane.ts devflow/github-projects.ts devflow/workflow.json devflow/workflow_pr.json /app/devflow/
COPY devflow/board/board.ts devflow/board/github.js /app/devflow/board/
COPY intents/shell.ts /app/intents/

# PRONTO_FACTORY_INCLUSTER is set here, not read from the CUE: a Dockerfile cannot read it. The unit cases assert it is the name controller.js uses (CONTROLLER_ENV.incluster).
# Non-root, read-only root (the Job mounts emptyDirs for /work and /tmp), nothing baked in: the Job's env and mounts name every input.
USER deno
ENV HOME=/tmp DENO_DIR=/tmp/deno DENO_NO_UPDATE_CHECK=1 XDG_CACHE_HOME=/tmp/.cache PRONTO_FACTORY_INCLUSTER=1
ENTRYPOINT ["deno", "run", "--no-config", "--no-prompt", "--allow-net", "--allow-read", "--allow-write=/work,/tmp", "--allow-env", "--allow-run=git,gh,gitleaks,kubectl,tar", "/app/factory/substrate.ts"]
CMD ["run"]
