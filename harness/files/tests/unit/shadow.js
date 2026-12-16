// Shadow only. Neither this store nor its predictions feed the local selector.
import machine from "./shadow.json" with { type: "json" };
import { key, sha } from "./select.js";
import { dirname, relative } from "node:path";
import { readdirSync, readFileSync, unlinkSync } from "node:fs";

const decide = (phase, facts) => machine[phase].find(({ when }) =>
  Object.entries(when).every(([k, v]) => facts[k] === v)).state;

// An index of digests, never paths from another checkout to read, environment
// values, commands or the local green record. Only replay names resolved here.
const kinds = ["read", "dir", "stat", "tree", "env"];
const digest = (s) => typeof s === "string" && /^[a-f0-9]{64}$/.test(s);

// Called under the store lock or by the sole snapshot publisher. A restored
// file's mtime may reflect extraction, so use the verdict's own timestamp.
export function prune(dir, now) {
  for (const f of readdirSync(dir, { withFileTypes: true })) {
    if (!f.isFile() || !/^[a-f0-9]{64}\.json$/.test(f.name)) continue;
    const path = `${dir}/${f.name}`;
    let entry;
    try { entry = JSON.parse(readFileSync(path, "utf8")); }
    catch (e) { if (e instanceof SyntaxError) continue; throw e; }
    const since = entry?.at ?? entry?.until;
    if (Number.isSafeInteger(since) && now - since >= machine.maxAgeMs) unlinkSync(path);
  }
}

// Only the serialized publisher stamps a generation. An untouched entry from
// restore, or a lease whose owner died before finish, is never a run verdict.
export function verdict(entry) {
  if (entry.run !== undefined || !Number.isSafeInteger(entry.at)) return null;
  const { at, blocked, hash, names } = entry;
  if (typeof blocked === "boolean") return { at, blocked };
  if (!digest(hash) || !kinds.every((k) => Array.isArray(names?.[k]) && names[k].every(digest))) return null;
  return { at, hash, names: Object.fromEntries(kinds.map((k) => [k, names[k]])) };
}

// The v1 publisher stamps every entry with run and attempt. An incompatible
// snapshot (for example one without run) requires a new cache prefix, v2.
export function merge(current, incoming) {
  const newer = !current || incoming.run > current.run || (incoming.run === current.run && incoming.attempt > current.attempt);
  const state = decide("merge", { blocked: current?.blocked === true, incomingBlock: incoming.blocked === true, newer });
  return state === "keep" ? current : incoming;
}

// slot.ts reads this machine setting on import, even when it is absent.
const budget = () => Deno.env.get("PRONTO_CUE_MEM_FILE") ?? `${Deno.env.get("HOME")}/.config/pronto/cue-mem-gb`;
const pathId = (app, p) => sha(p === budget() ? "budget" : `app:${relative(app, p)}`);
export function observation(app, seen) {
  if (!seen || seen.open || seen.cmd.length) return null;
  const names = {};
  const lines = [];
  for (const kind of kinds) {
    names[kind] = [];
    for (const [p, value] of Object.entries(seen[kind])) {
      // Never share a fingerprint of a variable that could carry credentials.
      if (kind === "env" && value !== sha("") && !machine.environment.includes(p)) return null;
      const id = kind === "env" ? sha(p) : pathId(app, p);
      names[kind].push(id);
      lines.push(`${kind} ${id} ${value}`);
    }
  }
  return { names, hash: key(lines) };
}

export function replay(app, names, files, valueOf) {
  const paths = new Map([[sha("budget"), budget()]]);
  const wanted = new Set(kinds.filter((k) => k !== "env").flatMap((k) => names[k]));
  wanted.delete(sha("budget"));
  if (wanted.size) {
    const seen = new Set();
    for (const file of files()) {
      for (let p = file; !seen.has(p); p = dirname(p)) {
        seen.add(p);
        const id = pathId(app, p);
        if (wanted.delete(id)) paths.set(id, p);
        if (!relative(app, p)) break;
      }
      if (!wanted.size) break;
    }
  }
  const env = new Map(Object.keys(Deno.env.toObject()).map((n) => [sha(n), n]));
  const lines = [];
  for (const kind of kinds) {
    if (!Array.isArray(names[kind])) return null;
    for (const id of names[kind]) {
      if (!digest(id)) return null;
      const p = (kind === "env" ? env : paths).get(id);
      if (kind !== "env" && !p) return null;
      lines.push(`${kind} ${id} ${p ? valueOf[kind](p) : sha("")}`);
    }
  }
  return key(lines);
}

// A shared filesystem needs advisory locks and atomic rename. Keep the lock on
// a separate inode: replacing the entry must not replace the lock. A crash drops
// the lock; the next claimant can replace an expired lease, never reuse its token.
function transaction(dir, slot, write, change, pruneAt) {
  if (!digest(slot)) throw new Error("invalid shadow slot");
  const path = `${dir}/${slot}.json`;
  if (write) Deno.mkdirSync(dir, { recursive: true });
  const lock = write && Deno.openSync(`${dir}/lock`, { create: true, write: true });
  try {
    if (lock) lock.lockSync(true);
    if (write && pruneAt) prune(dir, pruneAt());
    let entry = {};
    try { entry = JSON.parse(Deno.readTextFileSync(path)); }
    catch (e) { if (!(e instanceof Deno.errors.NotFound)) throw e; }
    const [result, next] = change(entry);
    if (write && next) {
      const tmp = `${path}.${crypto.randomUUID()}`;
      Deno.writeTextFileSync(tmp, JSON.stringify(next), { createNew: true });
      Deno.renameSync(tmp, path);
    }
    return result;
  } finally { if (lock) lock.close(); }
}

export function claim(dir, slot, write, read, clock = Date.now, leaseMs = machine.leaseMs) {
  return transaction(dir, slot, write, (entry) => {
    const now = clock();
    const hit = digest(entry.hash) && entry.at <= now && now - entry.at < machine.maxAgeMs && read(entry.names) === entry.hash;
    const state = decide("claim", { blocked: entry.blocked === true, busy: entry.until > now, hit });
    if (state !== "hit" && state !== "miss") return [{ state }];
    const token = crypto.randomUUID();
    // Remove a green before running. Even a killed owner cannot leave a hit.
    const finish = (green, observed) => transaction(dir, slot, write, (current) => {
      const stable = !!observed && digest(observed.hash) && read(observed.names) === observed.hash;
      // Replaying trees may itself cross the deadline.
      const at = clock();
      const owned = !write || (current.token === token && at < current.until);
      const same = green && stable && observed.hash === entry.hash;
      const result = decide("finish", { owned, hit, stable, green, same, write });
      if (result === "fenced") return [result];
      if (result === "publish") return [result, { at, hash: observed.hash, names: observed.names }];
      return [result, { at, blocked: result === "quarantine" }];
    });
    return [{ state, finish }, { token, until: now + leaseMs }];
  }, clock);
}
