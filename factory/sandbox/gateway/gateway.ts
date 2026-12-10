// Minimal Deno HTTP CONNECT egress proxy for pronto-factory jobs.
// Allows ONLY port 443 to hostnames in factory/config.json's `egress` list, and logs host + bytes (never content).
import { defaultAllowList, formatAccessLog, isAllowedTarget, parseConnectLine } from "./gateway.js";

const PORT = Number(Deno.env.get("GATEWAY_PORT") ?? "3128");
const HOST = Deno.env.get("GATEWAY_HOST") ?? "0.0.0.0";
const MAX_HEADER_BYTES = 8192;

function loadAllowList(): string[] {
  const file = Deno.env.get("FACTORY_EGRESS_FILE");
  if (!file) return defaultAllowList;
  const parsed = JSON.parse(Deno.readTextFileSync(file));
  if (Array.isArray(parsed)) return parsed;
  if (Array.isArray(parsed?.egress)) return parsed.egress;
  throw new Error(`FACTORY_EGRESS_FILE ${file} must hold an array or { egress: [...] }`);
}

async function readHeader(conn: Deno.Conn): Promise<{ head: string; rest: Uint8Array } | null> {
  const chunks: Uint8Array[] = [];
  let total = 0;
  const buf = new Uint8Array(2048);
  while (total < MAX_HEADER_BYTES) {
    const n = await conn.read(buf);
    if (n === null) return null;
    const part = buf.slice(0, n);
    chunks.push(part);
    total += n;
    const joined = new Uint8Array(total);
    let offset = 0;
    for (const c of chunks) {
      joined.set(c, offset);
      offset += c.length;
    }
    const text = new TextDecoder().decode(joined);
    const end = text.indexOf("\r\n\r\n");
    if (end >= 0) {
      const head = text.slice(0, end);
      const headBytes = new TextEncoder().encode(head + "\r\n\r\n").length;
      return { head, rest: joined.slice(headBytes) };
    }
  }
  return null;
}

async function pipeCount(src: Deno.Conn, dst: Deno.Conn): Promise<number> {
  let total = 0;
  const buf = new Uint8Array(16384);
  try {
    for (;;) {
      const n = await src.read(buf);
      if (n === null) break;
      let written = 0;
      while (written < n) {
        written += await dst.write(buf.subarray(written, n));
      }
      total += n;
    }
  } catch { /* peer closed */ }
  try {
    await dst.closeWrite();
  } catch { /* already closed */ }
  return total;
}

async function handleClient(client: Deno.Conn, allowList: string[]) {
  const enc = new TextEncoder();
  let host: string | null = null;
  let port: number | null = null;
  let upstream: Deno.Conn | null = null;
  try {
    const header = await readHeader(client);
    if (!header) {
      await client.write(enc.encode("HTTP/1.1 400 Bad Request\r\nConnection: close\r\n\r\n")).catch(() => {});
      console.log(formatAccessLog({ allowed: false, status: 400, reason: "incomplete or oversized header" }));
      return;
    }
    const parsed = parseConnectLine(header.head);
    if (!parsed.ok) {
      await client.write(enc.encode(`HTTP/1.1 ${parsed.status} Error\r\nConnection: close\r\n\r\n`)).catch(() => {});
      console.log(formatAccessLog({ allowed: false, status: parsed.status, reason: parsed.reason }));
      return;
    }
    host = parsed.host!;
    port = parsed.port!;
    const verdict = isAllowedTarget(host, port, allowList);
    if (!verdict.allowed) {
      await client.write(enc.encode("HTTP/1.1 403 Forbidden\r\nConnection: close\r\n\r\n")).catch(() => {});
      console.log(formatAccessLog({ host, port, allowed: false, status: 403, reason: verdict.reason }));
      return;
    }
    upstream = await Deno.connect({ hostname: host, port: 443 });
    await client.write(enc.encode("HTTP/1.1 200 Connection Established\r\n\r\n"));
    let extraOut = 0;
    if (header.rest.length > 0) {
      let written = 0;
      while (written < header.rest.length) {
        written += await upstream.write(header.rest.subarray(written));
      }
      extraOut = header.rest.length;
    }
    const [outBytes, inBytes] = await Promise.all([
      pipeCount(client, upstream),
      pipeCount(upstream, client),
    ]);
    console.log(formatAccessLog({ host, port, allowed: true, status: 200, bytesOut: outBytes + extraOut, bytesIn: inBytes }));
  } catch (err) {
    console.log(formatAccessLog({ host, port, allowed: false, status: 502, reason: (err as Error).message }));
    await client.write(enc.encode("HTTP/1.1 502 Bad Gateway\r\nConnection: close\r\n\r\n")).catch(() => {});
  } finally {
    try {
      upstream?.close();
    } catch { /* ignore */ }
    try {
      client.close();
    } catch { /* ignore */ }
  }
}

if (import.meta.main) {
  const allowList = loadAllowList();
  const listener = Deno.listen({ hostname: HOST, port: PORT });
  console.error(`factory-gateway listening on ${HOST}:${PORT} (${allowList.length} allowed hosts, port 443 only)`);
  for await (const conn of listener) {
    handleClient(conn, allowList);
  }
}
