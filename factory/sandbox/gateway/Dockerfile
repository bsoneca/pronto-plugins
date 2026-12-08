# Minimal egress HTTP CONNECT proxy for pronto-factory jobs.
# Built in Cloud Build for linux/arm64 and linux/amd64; pulled by digest.
FROM denoland/deno:alpine-2.5.0

WORKDIR /app
COPY factory/config.json /app/config.json
COPY factory/sandbox/gateway/gateway.js /app/sandbox/gateway/gateway.js
COPY factory/sandbox/gateway/gateway.ts /app/sandbox/gateway/gateway.ts

USER deno
EXPOSE 3128
ENV GATEWAY_PORT=3128
ENTRYPOINT ["deno", "run", "--no-config", "--allow-net", "--allow-read=/app", "--allow-env", "/app/sandbox/gateway/gateway.ts"]
