# The factory meter (PRONTO-3361): relay and state API over the SQLite ledger. Build from the repo root:
#   docker build -f factory/sandbox/meter/Dockerfile -t localhost:5000/pronto-factory-meter:local .
# then push it, and put the pushed digest in factory/meter.cue (`deploy.image`): `substrate up` applies the meter once that is not the placeholder.
# Rebuild and re-pin when meter.ts, meter.js, ledger.*, prices.json or meter.json's fields other than `deploy.image` change (that line changes on every re-pin, so it is excluded);
# the check is the contents, not byte-identical digests (COPY keeps timestamps).
# The base is pinned by digest (denoland/deno:alpine-2.5.0); the process runs as the image's non-root `deno` user (uid 1000) on a read-only root.
FROM denoland/deno:alpine-2.5.0@sha256:8f58f398552de8ee5028b69bd92370d0703bcec220adcfc68a07669f1be241f3

WORKDIR /app/factory
COPY factory/meter.ts factory/meter.js factory/meter.json factory/ledger.ts factory/ledger.js factory/prices.json /app/factory/

USER deno
EXPOSE 8080 8081
ENV METER_RELAY_PORT=8080 METER_STATE_PORT=8081 METER_DB=/state/ledger.sqlite DENO_DIR=/tmp/deno
ENTRYPOINT ["deno", "run", "--no-config", "--no-prompt", "--allow-net", "--allow-read=/app,/state,/run/secrets,/var/run/secrets,/tmp", "--allow-write=/state", "--allow-env", "/app/factory/meter.ts"]
