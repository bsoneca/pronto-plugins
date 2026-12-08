// Pure HTTP CONNECT allow-list logic for the factory's egress gateway (no I/O).
// Shares the CUE-exported allow-list in factory/config.json; tested in tests/unit/factory_gateway.cue.
import configJson from "../../config.json" with { type: "json" };

/** The allow-listed hostnames from factory/config.cue (port 443 only). */
export const defaultAllowList = configJson.egress;

const HOSTNAME_RE = /^[a-z0-9](?:[a-z0-9-]*[a-z0-9])?(?:\.[a-z0-9](?:[a-z0-9-]*[a-z0-9])?)+$/;
const IPV4_RE = /^\d{1,3}(?:\.\d{1,3}){3}$/;

/** Parses the first line of an HTTP proxy request. Only `CONNECT host:port HTTP/1.x` is accepted. */
export function parseConnectLine(requestHead) {
  const firstLine = String(requestHead ?? "").split(/\r?\n/, 1)[0]?.trim() ?? "";
  if (!firstLine) return { ok: false, status: 400, reason: "empty request" };
  const parts = firstLine.split(/\s+/);
  if (parts.length !== 3) return { ok: false, status: 400, reason: "malformed request line" };
  const [method, authority, version] = parts;
  if (!/^HTTP\/1\.[01]$/.test(version)) return { ok: false, status: 400, reason: "unsupported http version" };
  if (method !== "CONNECT") return { ok: false, status: 405, reason: `method ${method} not allowed` };
  if (authority.includes("://") || authority.includes("@") || authority.includes("/") || authority.includes("?")) {
    return { ok: false, status: 400, reason: "invalid authority" };
  }
  const colon = authority.lastIndexOf(":");
  if (colon <= 0 || colon === authority.length - 1) return { ok: false, status: 400, reason: "missing port" };
  const host = authority.slice(0, colon).toLowerCase();
  const portStr = authority.slice(colon + 1);
  if (!/^\d+$/.test(portStr)) return { ok: false, status: 400, reason: "invalid port" };
  const port = Number(portStr);
  if (!Number.isInteger(port) || port < 1 || port > 65535) return { ok: false, status: 400, reason: "port out of range" };
  return { ok: true, host, port };
}

/** Checks whether `(host, port)` is allowed by the egress policy: port 443 only, exact hostname in `allowList`, never an IP literal. */
export function isAllowedTarget(host, port, allowList = defaultAllowList) {
  const h = String(host ?? "").toLowerCase();
  if (port !== 443) return { allowed: false, status: 403, reason: `port ${port} forbidden (443 only)` };
  if (!h || h.includes("[") || h.includes(":") || IPV4_RE.test(h) || !HOSTNAME_RE.test(h)) {
    return { allowed: false, status: 403, reason: "invalid or IP host forbidden" };
  }
  const allowedSet = new Set((allowList ?? []).map((x) => String(x).toLowerCase()));
  if (!allowedSet.has(h)) return { allowed: false, status: 403, reason: `host ${h} not in egress allow-list` };
  return { allowed: true, status: 200, host: h, port: 443, reason: null };
}

/** Formats one structured access log line: host, port, status and byte counts only — never content or headers. */
export function formatAccessLog(entry) {
  return JSON.stringify({
    ts: entry.ts ?? new Date().toISOString(),
    host: entry.host ?? null,
    port: entry.port ?? null,
    allowed: Boolean(entry.allowed),
    status: entry.status,
    bytesIn: Number.isFinite(entry.bytesIn) ? entry.bytesIn : 0,
    bytesOut: Number.isFinite(entry.bytesOut) ? entry.bytesOut : 0,
    ...(entry.reason ? { reason: entry.reason } : {}),
  });
}
