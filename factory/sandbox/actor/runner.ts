// Pure-Deno HTTP runner for pronto-factory actors running inside gVisor.
// Zero external dependencies; uses Deno built-ins and node:path only.
import { dirname, posix } from "node:path";

const PORT = Number(Deno.env.get("PORT") ?? "8080");
const HOST = Deno.env.get("HOST") ?? "0.0.0.0";
const MAX_UPLOAD_CHUNK_BYTES = 64 * 1024 * 1024;
const MAX_TOTAL_FILE_BYTES = 512 * 1024 * 1024;
const MAX_OUTPUT_BYTES = 4 * 1024 * 1024;
const DEFAULT_TIMEOUT_MS = 30 * 60 * 1000;
const MAX_TIMEOUT_MS = 24 * 60 * 60 * 1000;
const MAX_RETAINED_JOBS = 64;
const ALLOWED_ROOTS = ["/work", "/tmp"];

interface JobRecord {
  jobId: string;
  status: "running" | "completed" | "failed" | "timed_out";
  code: number | null;
  timedOut: boolean;
  stdout: string;
  stderr: string;
  stdoutTruncated: boolean;
  stderrTruncated: boolean;
  startedAt: string;
  endedAt: string | null;
  durationMs: number | null;
}

const jobs = new Map<string, JobRecord>();

function jsonResp(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "content-type": "application/json; charset=utf-8" },
  });
}

function isUnderAllowedRoot(resolvedPath: string): boolean {
  return ALLOWED_ROOTS.some((root) => resolvedPath === root || resolvedPath.startsWith(root + "/"));
}

function normalizeCandidatePath(rawPath: string, allowRootExact = false): string {
  if (!rawPath || rawPath.includes("\0") || rawPath.includes("\\")) {
    throw new Error("invalid path");
  }
  if (!rawPath.startsWith("/")) {
    throw new Error("path must be absolute");
  }
  const parts = rawPath.split("/");
  if (parts.includes("..")) {
    throw new Error("path traversal not allowed");
  }
  const norm = posix.normalize(rawPath);
  const ok = ALLOWED_ROOTS.some((root) =>
    (allowRootExact && norm === root) || norm.startsWith(root + "/")
  );
  if (!ok) {
    throw new Error(
      allowRootExact
        ? "path must be /work, /tmp, or inside /work/ or /tmp/"
        : "path must reside strictly under /work/ or /tmp/",
    );
  }
  return norm;
}

async function assertNoSymlinksInChain(absPath: string, allowMissingLeaf: boolean): Promise<string> {
  const parts = absPath.split("/").filter(Boolean);
  let current = "";
  let deepestExisting = "/";
  for (let i = 0; i < parts.length; i++) {
    current += "/" + parts[i];
    const isLeaf = i === parts.length - 1;
    try {
      const st = Deno.lstatSync(current);
      if (st.isSymlink) {
        throw new Error(`symlink rejected at ${current}`);
      }
      if (!isLeaf && !st.isDirectory) {
        throw new Error(`non-directory component at ${current}`);
      }
      deepestExisting = current;
    } catch (err) {
      if (err instanceof Deno.errors.NotFound && allowMissingLeaf) {
        break;
      }
      throw err;
    }
  }
  const realExisting = await Deno.realPath(deepestExisting);
  if (!isUnderAllowedRoot(realExisting)) {
    throw new Error(`resolved path escapes allowed roots: ${realExisting}`);
  }
  return absPath;
}

async function validateDownloadPath(rawPath: string): Promise<{ path: string; size: number }> {
  const norm = normalizeCandidatePath(rawPath);
  await assertNoSymlinksInChain(norm, false);
  const st = Deno.lstatSync(norm);
  if (st.isSymlink || !st.isFile) {
    throw new Error("target is not a regular file");
  }
  const real = await Deno.realPath(norm);
  if (!ALLOWED_ROOTS.some((root) => real.startsWith(root + "/"))) {
    throw new Error("resolved path escapes /work/ or /tmp/");
  }
  if (st.size > MAX_TOTAL_FILE_BYTES) {
    throw new Error("file exceeds 512 MiB limit");
  }
  return { path: real, size: st.size };
}

async function validateUploadPath(rawPath: string): Promise<string> {
  const norm = normalizeCandidatePath(rawPath);
  await assertNoSymlinksInChain(norm, true);
  try {
    const existing = Deno.lstatSync(norm);
    if (existing.isSymlink || existing.isDirectory) {
      throw new Error("cannot overwrite symlink or directory");
    }
  } catch (err) {
    if (!(err instanceof Deno.errors.NotFound)) {
      throw err;
    }
  }
  const parent = dirname(norm);
  await assertNoSymlinksInChain(parent, true);
  return norm;
}

async function readBoundedBody(req: Request, maxBytes: number): Promise<Uint8Array> {
  const clHeader = req.headers.get("content-length");
  if (clHeader !== null) {
    const cl = Number(clHeader);
    if (Number.isFinite(cl) && cl > maxBytes) {
      await req.body?.cancel().catch(() => {});
      throw new Error("PAYLOAD_TOO_LARGE");
    }
  }
  if (!req.body) return new Uint8Array(0);
  const reader = req.body.getReader();
  const chunks: Uint8Array[] = [];
  let total = 0;
  for (;;) {
    const { done, value } = await reader.read();
    if (done) break;
    if (!value) continue;
    total += value.byteLength;
    if (total > maxBytes) {
      await reader.cancel().catch(() => {});
      throw new Error("PAYLOAD_TOO_LARGE");
    }
    chunks.push(value);
  }
  const out = new Uint8Array(total);
  let offset = 0;
  for (const c of chunks) {
    out.set(c, offset);
    offset += c.byteLength;
  }
  return out;
}

async function readStreamBounded(
  stream: ReadableStream<Uint8Array>,
  maxBytes: number,
): Promise<{ text: string; truncated: boolean }> {
  const reader = stream.getReader();
  const chunks: Uint8Array[] = [];
  let kept = 0;
  let truncated = false;
  for (;;) {
    const { done, value } = await reader.read();
    if (done) break;
    if (!value) continue;
    if (kept < maxBytes) {
      const remaining = maxBytes - kept;
      if (value.byteLength <= remaining) {
        chunks.push(value);
        kept += value.byteLength;
      } else {
        chunks.push(value.subarray(0, remaining));
        kept += remaining;
        truncated = true;
      }
    } else {
      truncated = true;
    }
  }
  const merged = new Uint8Array(kept);
  let offset = 0;
  for (const c of chunks) {
    merged.set(c, offset);
    offset += c.byteLength;
  }
  return { text: new TextDecoder().decode(merged), truncated };
}

async function killProcessGroup(pid: number) {
  try {
    await new Deno.Command("/bin/kill", {
      args: ["-KILL", `-${pid}`],
      stdout: "null",
      stderr: "null",
    }).output();
  } catch { /* ignore */ }
  try {
    await new Deno.Command("/bin/kill", {
      args: ["-KILL", String(pid)],
      stdout: "null",
      stderr: "null",
    }).output();
  } catch { /* ignore */ }
}

function pruneOldJobs() {
  if (jobs.size <= MAX_RETAINED_JOBS) return;
  for (const [id, rec] of jobs) {
    if (jobs.size <= MAX_RETAINED_JOBS) break;
    if (rec.status !== "running") jobs.delete(id);
  }
}

async function startProcessJob(payload: {
  command?: string | string[];
  cwd?: string;
  env?: Record<string, string>;
  stdin?: string;
  timeoutMs?: number;
}): Promise<JobRecord> {
  const cmdSpec = payload.command;
  if (!cmdSpec || (typeof cmdSpec !== "string" && !Array.isArray(cmdSpec))) {
    throw new Error("command must be a non-empty string or string[]");
  }
  if (Array.isArray(cmdSpec) && cmdSpec.length === 0) {
    throw new Error("command array must not be empty");
  }
  let cwd = "/work";
  if (payload.cwd) {
    const normCwd = normalizeCandidatePath(payload.cwd, true);
    await assertNoSymlinksInChain(normCwd, false);
    const st = Deno.lstatSync(normCwd);
    if (!st.isDirectory || st.isSymlink) {
      throw new Error("cwd must be a real directory under /work or /tmp");
    }
    cwd = normCwd;
  } else {
    try {
      if (Deno.lstatSync("/work/repo").isDirectory) cwd = "/work/repo";
    } catch { /* fallback /work */ }
  }

  const rawTimeout = Number(payload.timeoutMs ?? DEFAULT_TIMEOUT_MS);
  const timeoutMs = Number.isFinite(rawTimeout) && rawTimeout > 0
    ? Math.min(rawTimeout, MAX_TIMEOUT_MS)
    : DEFAULT_TIMEOUT_MS;

  const baseEnv = Deno.env.toObject();
  const childEnv: Record<string, string> = {
    ...baseEnv,
    DENO_DIR: baseEnv.DENO_DIR || "/home/dev/.cache/deno",
    DENO_NO_UPDATE_CHECK: "1",
    CUE_CACHE_DIR: baseEnv.CUE_CACHE_DIR || "/home/dev/.cache/cue",
    CUE_CACHE: baseEnv.CUE_CACHE || "/home/dev/.cache/cue",
  };
  if (payload.env && typeof payload.env === "object") {
    for (const [k, v] of Object.entries(payload.env)) {
      if (typeof k === "string" && typeof v === "string") {
        childEnv[k] = v;
      }
    }
  }
  if (!childEnv.DENO_DIR) childEnv.DENO_DIR = "/home/dev/.cache/deno";
  childEnv.DENO_NO_UPDATE_CHECK = "1";
  if (!childEnv.CUE_CACHE_DIR) childEnv.CUE_CACHE_DIR = "/home/dev/.cache/cue";
  if (!childEnv.CUE_CACHE) childEnv.CUE_CACHE = "/home/dev/.cache/cue";

  const execArgs = typeof cmdSpec === "string"
    ? ["/bin/bash", "-lc", cmdSpec]
    : cmdSpec.map(String);

  // Run under setsid so the process gets its own PGID == PID and can be cleanly terminated on timeout.
  const jobId = crypto.randomUUID();
  const startedMs = performance.now();
  const record: JobRecord = {
    jobId,
    status: "running",
    code: null,
    timedOut: false,
    stdout: "",
    stderr: "",
    stdoutTruncated: false,
    stderrTruncated: false,
    startedAt: new Date().toISOString(),
    endedAt: null,
    durationMs: null,
  };
  pruneOldJobs();
  jobs.set(jobId, record);

  const child = new Deno.Command("setsid", {
    args: execArgs,
    cwd,
    env: childEnv,
    stdin: payload.stdin !== undefined ? "piped" : "null",
    stdout: "piped",
    stderr: "piped",
  }).spawn();

  if (payload.stdin !== undefined) {
    (async () => {
      try {
        const w = child.stdin.getWriter();
        await w.write(new TextEncoder().encode(payload.stdin));
        await w.close();
      } catch { /* child closed stdin early */ }
    })();
  }

  const timer = setTimeout(async () => {
    record.timedOut = true;
    await killProcessGroup(child.pid);
    try { child.kill("SIGKILL"); } catch { /* already dead */ }
  }, timeoutMs);

  (async () => {
    try {
      const [outRes, errRes, status] = await Promise.all([
        readStreamBounded(child.stdout, MAX_OUTPUT_BYTES),
        readStreamBounded(child.stderr, MAX_OUTPUT_BYTES),
        child.status,
      ]);
      clearTimeout(timer);
      record.stdout = outRes.text;
      record.stdoutTruncated = outRes.truncated;
      record.stderr = errRes.text;
      record.stderrTruncated = errRes.truncated;
      record.code = status.code;
      record.endedAt = new Date().toISOString();
      record.durationMs = Math.round(performance.now() - startedMs);
      if (record.timedOut) {
        record.status = "timed_out";
      } else {
        record.status = status.success ? "completed" : "failed";
      }
    } catch (err) {
      clearTimeout(timer);
      record.endedAt = new Date().toISOString();
      record.durationMs = Math.round(performance.now() - startedMs);
      record.status = record.timedOut ? "timed_out" : "failed";
      record.code = record.code ?? 1;
      record.stderr = record.stderr || (err as Error).message;
    }
  })();

  return record;
}

async function handleRequest(req: Request): Promise<Response> {
  const url = new URL(req.url);
  const path = url.pathname;

  if (req.method === "GET" && path === "/readyz") {
    return jsonResp({ ok: true });
  }

  if (req.method === "POST" && path === "/process") {
    let payload: Record<string, unknown>;
    try {
      const raw = await readBoundedBody(req, 2 * 1024 * 1024);
      payload = JSON.parse(new TextDecoder().decode(raw));
    } catch (err) {
      const msg = (err as Error).message;
      return jsonResp({ error: msg }, msg === "PAYLOAD_TOO_LARGE" ? 413 : 400);
    }
    try {
      const rec = await startProcessJob(payload as Parameters<typeof startProcessJob>[0]);
      return jsonResp({ jobId: rec.jobId, status: rec.status }, 202);
    } catch (err) {
      return jsonResp({ error: (err as Error).message }, 400);
    }
  }

  if (req.method === "GET" && path.startsWith("/process/")) {
    const id = path.slice("/process/".length);
    const rec = jobs.get(id);
    if (!rec) return jsonResp({ error: "job not found" }, 404);
    return jsonResp(rec, 200);
  }

  if (req.method === "POST" && path === "/upload") {
    const targetParam = url.searchParams.get("path") ?? "";
    const appendParam = url.searchParams.get("append");
    const append = appendParam === "1" || appendParam === "true";
    let destPath: string;
    try {
      destPath = await validateUploadPath(targetParam);
    } catch (err) {
      return jsonResp({ error: (err as Error).message }, 403);
    }
    let bytes: Uint8Array;
    try {
      bytes = await readBoundedBody(req, MAX_UPLOAD_CHUNK_BYTES);
    } catch (err) {
      const msg = (err as Error).message;
      return jsonResp({ error: msg }, msg === "PAYLOAD_TOO_LARGE" ? 413 : 400);
    }
    let existingSize = 0;
    if (append) {
      try {
        existingSize = Deno.statSync(destPath).size;
      } catch (err) {
        if (!(err instanceof Deno.errors.NotFound)) {
          return jsonResp({ error: (err as Error).message }, 500);
        }
      }
    }
    const totalBytes = existingSize + bytes.byteLength;
    if (totalBytes > MAX_TOTAL_FILE_BYTES) {
      return jsonResp({ error: "PAYLOAD_TOO_LARGE" }, 413);
    }
    Deno.mkdirSync(dirname(destPath), { recursive: true, mode: 0o755 });
    const file = Deno.openSync(
      destPath,
      append
        ? { write: true, create: true, append: true, mode: 0o644 }
        : { write: true, create: true, truncate: true, mode: 0o644 },
    );
    try {
      let written = 0;
      while (written < bytes.byteLength) {
        written += file.writeSync(bytes.subarray(written));
      }
    } finally {
      file.close();
    }
    return jsonResp({ ok: true, path: destPath, bytes: bytes.byteLength, totalBytes, append }, 200);
  }

  if (req.method === "GET" && path === "/download") {
    const targetParam = url.searchParams.get("path") ?? "";
    let resolved: { path: string; size: number };
    try {
      resolved = await validateDownloadPath(targetParam);
    } catch (err) {
      const msg = (err as Error).message;
      const code = msg.includes("512 MiB") ? 413 : msg.includes("No such file") ? 404 : 403;
      return jsonResp({ error: msg }, code);
    }
    const file = await Deno.open(resolved.path, { read: true });
    return new Response(file.readable, {
      status: 200,
      headers: {
        "content-type": "application/octet-stream",
        "content-length": String(resolved.size),
      },
    });
  }

  return jsonResp({ error: "not found" }, 404);
}

if (import.meta.main) {
  console.error(`factory-actor runner listening on ${HOST}:${PORT}`);
  Deno.serve({ hostname: HOST, port: PORT }, handleRequest);
}
