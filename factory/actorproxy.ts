// The controller pod's way to an actor (PRONTO-3374): a loopback listener whose every connection is a CONNECT tunnel through atenet-router's TLS listener, authenticated by
// the pod's own certificate (the projected `podCertificate` of the Job; the router lists its SPIFFE ID, `routerAllowPatch`). It replaces `kubectl ate proxy actor`, which in a pod
// would need to create PodCertificateRequests in ate-system: a right to mint any identity there. The protocol and its parsing are pure (factory/controller.js).
import { connectRequest, parseConnectResponse, splitCredentialBundle } from "./controller.js";
import { substrate } from "./substrate.js";

export interface RouterProxy {
  port: number;
  url: string;
  alive: () => boolean;
  close: () => Promise<void>;
}

const enc = new TextEncoder();

async function writeAll(w: { write(p: Uint8Array): Promise<number> }, bytes: Uint8Array) {
  let off = 0;
  while (off < bytes.length) off += await w.write(bytes.subarray(off));
}

async function pump(from: Deno.Conn, to: Deno.Conn, first?: Uint8Array) {
  const buf = new Uint8Array(64 * 1024);
  try {
    if (first && first.length > 0) await writeAll(to, first);
    for (;;) {
      const n = await from.read(buf);
      if (n === null) break;
      await writeAll(to, buf.subarray(0, n));
    }
  } catch { /* the other side went away */ }
  try { await (to as Deno.TcpConn).closeWrite(); } catch { /* already closed */ }
}

/** Opens one tunnel to `actor:remotePort`: TLS to the router with the pod's certificate (read from `dir` each time: the kubelet rotates it), CONNECT, and the router's answer.
 * The TLS handshake and the router's answer each have a deadline (`router.connectTimeoutS`, `replyTimeoutS`); a connection is tracked in `live` from the moment it exists, and one that
 * lands after the proxy closed (`isClosed`) or after its deadline is closed at once. */
async function dialActor(
  dir: string,
  atespace: string,
  actor: string,
  remotePort: number,
  live: Set<Deno.Conn>,
  isClosed: () => boolean,
  at?: { host: string; port: number },
): Promise<{ conn: Deno.Conn; leftover: Uint8Array }> {
  const r = substrate.controllerJob.router;
  const { key, chain } = splitCredentialBundle(Deno.readTextFileSync(`${dir}/${r.bundleFile}`));
  const ca = Deno.readTextFileSync(`${dir}/${r.caFile}`);
  const dialing = Deno.connectTls({ hostname: at?.host ?? `${r.service}.${r.namespace}.${r.certDomain}`, port: at?.port ?? r.port, caCerts: [ca], cert: chain, key });
  let timedOut = false;
  let timer: ReturnType<typeof setTimeout> | undefined;
  const conn = await Promise.race([
    dialing,
    new Promise<never>((_, reject) => { timer = setTimeout(() => { timedOut = true; reject(new Error(`no TLS connection to the router within ${r.connectTimeoutS} s`)); }, r.connectTimeoutS * 1000); }),
  ]).catch((e) => {
    // A handshake that finishes after its deadline must not stay open.
    dialing.then((c) => { try { c.close(); } catch { /* already closed */ } }, () => {});
    throw e;
  }).finally(() => clearTimeout(timer));
  if (timedOut || isClosed()) {
    try { conn.close(); } catch { /* already closed */ }
    throw new Error("the proxy closed while connecting");
  }
  live.add(conn);
  let replyTimer: ReturnType<typeof setTimeout> | undefined;
  try {
    // Closing the connection is what ends a read that waits for an answer that does not come.
    replyTimer = setTimeout(() => { timedOut = true; try { conn.close(); } catch { /* already closed */ } }, r.replyTimeoutS * 1000);
    await writeAll(conn, enc.encode(connectRequest(atespace, actor, remotePort)));
    let got = new Uint8Array(0);
    const buf = new Uint8Array(8192);
    for (;;) {
      const verdict = parseConnectResponse(got);
      if (verdict.complete) {
        if (!verdict.ok) throw new Error(`router refused the tunnel to ${atespace}/${actor}:${remotePort}: ${verdict.status} ${verdict.message ?? ""}`.trim());
        clearTimeout(replyTimer);
        return { conn, leftover: got.subarray(verdict.headerLength) };
      }
      if (got.length > 64 * 1024) throw new Error("the router's answer has no end");
      const n = await conn.read(buf);
      if (n === null) throw new Error("the router closed the tunnel before it answered");
      const next = new Uint8Array(got.length + n);
      next.set(got);
      next.set(buf.subarray(0, n), got.length);
      got = next;
    }
  } catch (e) {
    clearTimeout(replyTimer);
    live.delete(conn);
    try { conn.close(); } catch { /* already closed */ }
    throw timedOut ? new Error(`no answer from the router within ${r.replyTimeoutS} s`) : e;
  }
}

/** Listens on 127.0.0.1 (a free port) and tunnels every connection to `actor:remotePort`; `close` stops the listener and every tunnel. `router` names another listener (the cases' fake). */
export function startRouterProxy(o: { dir: string; atespace: string; actor: string; remotePort: number; warn?: (line: string) => void; router?: { host: string; port: number } }): RouterProxy {
  const listener = Deno.listen({ hostname: "127.0.0.1", port: 0 });
  const port = (listener.addr as Deno.NetAddr).port;
  const open = new Set<Deno.Conn>();
  let closed = false;
  (async () => {
    for await (const client of listener) {
      open.add(client);
      (async () => {
        let up: Deno.Conn | null = null;
        try {
          const d = await dialActor(o.dir, o.atespace, o.actor, o.remotePort, open, () => closed, o.router);
          up = d.conn;
          await Promise.all([pump(up, client, d.leftover), pump(client, up)]);
        } catch (e) {
          if (!closed) o.warn?.(`actor ${o.actor}: ${(e as Error).message}`);
        } finally {
          for (const c of [client, up]) {
            if (!c) continue;
            open.delete(c);
            try { c.close(); } catch { /* already closed */ }
          }
        }
      })();
    }
  })().catch(() => {});
  return {
    port,
    url: `http://127.0.0.1:${port}`,
    alive: () => !closed,
    close: () => {
      closed = true;
      try { listener.close(); } catch { /* already closed */ }
      for (const c of [...open]) { try { c.close(); } catch { /* already closed */ } }
      open.clear();
      return Promise.resolve();
    },
  };
}
