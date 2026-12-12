// The in-cluster registry's garbage collection, as pure rules (PRONTO-3631): what to keep, what to delete, what to verify afterwards,
// and when the factory VM's disk admits work. No I/O: factory/substrate.ts (`registry-gc`) reads the registry and the cluster and acts on these.
//
// Why not `registry garbage-collect --delete-untagged`: every child manifest of an OCI image index is untagged, so that flag deletes the
// layers of every pinned index (2026-12-12: main's actor, meter and controller images). A manifest is kept because something names it
// (a pin, a live pod, a recent push) or because a kept index lists it, never because it carries a tag.

/** The hex of a `sha256:<hex>` digest, first `n` characters (the whole of anything else). */
const short = (digest, n = 12) => String(digest).replace(/^sha256:/, "").slice(0, n);

/** `[repo, digest]` of an image ref `host/repo@sha256:<hex>`; the host is ignored. null for a ref that is not pinned by digest.
 * @param {string} ref */
export function parseRef(ref) {
  const m = /^(?:[^/@\s]+\/)?([^@\s]+)@(sha256:[0-9a-f]{64})$/.exec(String(ref).trim());
  return m ? { repo: m[1], digest: m[2] } : null;
}

const key = (repo, digest) => `${repo}@${digest}`;
const byKey = (a, b) => (key(a.repo, a.digest) < key(b.repo, b.digest) ? -1 : key(a.repo, a.digest) > key(b.repo, b.digest) ? 1 : 0);

/** What to keep and what to delete.
 * `broken` names the revisions a read-back found broken (a 404 or a wrong hash; never an unreadable one) (`<repo>@<digest>` to the reason, e.g. "blob 033fc6692fa6 missing"); a revision is also broken when a revision it lists is.
 * A broken revision kept only by age (no ref of `keep` names it) is dropped to the delete set and listed in `brokenDropped`; a broken pinned one stays kept and is listed in `brokenPins`
 * (the pin's ref as given), for keepVerdict to refuse or warn. A pin that is a child of a kept index counts as pinned only through the index that names it.
 * @param {{ revisions: { repo: string, digest: string, mediaType?: string, children?: string[], blobs?: string[], pushedAt: number, unreadable?: boolean }[], keep: string[], keepRecentH: number, now: number, broken?: Record<string, string> }} input
 * @returns {{ keep: { repo: string, digest: string }[], delete: { repo: string, digest: string }[], missingPins: string[], brokenPins: string[], brokenDropped: { repo: string, digest: string, reason: string }[] }} */
export function registryPlan({ revisions, keep, keepRecentH, now, broken = {} }) {
  const index = new Map(revisions.map((r) => [key(r.repo, r.digest), r]));
  // Why a revision is broken: its own reason, else that of the first child that is (cycles end the walk).
  const reasonOf = (k, seen = new Set()) => {
    if (Object.hasOwn(broken, k)) return broken[k];
    if (seen.has(k)) return null;
    seen.add(k);
    const r = index.get(k);
    for (const child of r?.children ?? []) {
      const why = reasonOf(key(r.repo, child), seen);
      if (why !== null) return why;
    }
    return null;
  };
  const kept = new Set();
  const pinned = new Set();
  const missingPins = [];
  const brokenPins = [];
  for (const ref of keep) {
    const p = parseRef(ref);
    // A pinned revision whose manifest could not be read or parsed is as good as missing: what it keeps cannot be known.
    if (p !== null && index.has(key(p.repo, p.digest)) && index.get(key(p.repo, p.digest)).unreadable !== true) {
      kept.add(key(p.repo, p.digest));
      pinned.add(key(p.repo, p.digest));
      if (reasonOf(key(p.repo, p.digest)) !== null) brokenPins.push(ref);
    } else missingPins.push(ref);
  }
  const recentMs = keepRecentH * 3_600_000;
  const brokenDropped = [];
  for (const r of revisions) {
    const k = key(r.repo, r.digest);
    if (now - r.pushedAt >= recentMs || kept.has(k)) continue;
    const why = reasonOf(k);
    if (why === null) kept.add(k);
    else brokenDropped.push({ repo: r.repo, digest: r.digest, reason: why });
  }
  // Every child of a kept index, recursively, in the same repository.
  const queue = [...kept];
  while (queue.length > 0) {
    const r = index.get(queue.pop());
    for (const child of r?.children ?? []) {
      const k = key(r.repo, child);
      if (index.has(k) && !kept.has(k)) {
        kept.add(k);
        queue.push(k);
      }
    }
  }
  const out = { keep: [], delete: [], missingPins: [...new Set(missingPins)].sort(), brokenPins: [...new Set(brokenPins)].sort(), brokenDropped: [] };
  for (const r of revisions) (kept.has(key(r.repo, r.digest)) ? out.keep : out.delete).push({ repo: r.repo, digest: r.digest });
  // Only a dropped revision something kept does not still hold (a broken child of a pinned index makes the pin broken, not a deletion).
  out.brokenDropped = brokenDropped.filter((d) => !kept.has(key(d.repo, d.digest))).sort(byKey);
  out.keep.sort(byKey);
  out.delete.sort(byKey);
  return out;
}

/** What one full GET of a manifest or blob says about it. Only two answers condemn it: a 404 (the registry does not have it) and a 200 whose whole body hashes to another sha256 than the digest.
 * Anything else (another status, a throw, a timeout, a port-forward drop, a body shorter than the length the registry announced) says nothing about the object: it is "unreadable", and a run that meets one changes nothing.
 * @param {{ status?: number | null, bodyHash?: string | null, digest: string, error?: string | null, bytes?: number | null, length?: number | null }} read
 * @returns {{ state: "ok" | "broken" | "unreadable", reason: string }} */
export function readOutcome({ status = null, bodyHash = null, digest, error = null, bytes = null, length = null }) {
  if (error !== null && error !== undefined && error !== "") return { state: "unreadable", reason: `read failed (${error})` };
  if (status === 404) return { state: "broken", reason: "missing" };
  if (status !== 200) return { state: "unreadable", reason: `http ${status === null || status === undefined ? "none" : status}` };
  if (typeof bodyHash !== "string") return { state: "unreadable", reason: "no body hash" };
  if (typeof length === "number" && typeof bytes === "number" && bytes !== length) return { state: "unreadable", reason: `short body (${bytes} of ${length} bytes)` };
  if (bodyHash !== digest) return { state: "broken", reason: `sha256 ${short(bodyHash)}` };
  return { state: "ok", reason: "" };
}

const itemKey = (i) => `${i.repo}\0${i.kind}\0${i.digest}`;

/** The items a read-back found broken (not the unreadable ones), as keys: what the verify after a collection skips, and nothing else.
 * @param {{ repo: string, kind: string, digest: string, state: string }[]} results
 * @returns {string[]} */
export function brokenItemsOf(results) {
  return results.filter((r) => r.state === "broken").map(itemKey);
}

/** The first item a read-back could not read (not a 404, not a wrong hash), as one line, or null. A run that has one refuses before any change.
 * @param {{ repo: string, kind: string, digest: string, owner?: string, state: string, reason?: string }[]} results
 * @returns {string | null} */
export function unreadableOf(results) {
  for (const r of results) if (r.state === "unreadable") return `${r.repo}@${short(r.owner ?? r.digest)}: ${r.kind} ${short(r.digest)} unreadable: ${r.reason}`;
  return null;
}

/** The revisions a read-back found broken: `<repo>@<digest>` to the reason, for EVERY revision that lists a broken item (itself, a child manifest or a blob), not only the first that listed it.
 * @param {{ repo: string, kind: string, digest: string, state: string, reason?: string }[]} results
 * @param {{ repo: string, digest: string, children?: string[], blobs?: string[] }[]} revisions the revisions that were read
 * @returns {Record<string, string>} */
export function brokenOf(results, revisions) {
  const why = new Map();
  for (const r of results) if (r.state === "broken" && !why.has(itemKey(r))) why.set(itemKey(r), `${r.kind} ${short(r.digest)} ${r.reason}`);
  const out = {};
  for (const rev of revisions) {
    const items = [["manifest", rev.digest], ...(rev.children ?? []).map((c) => ["manifest", c]), ...(rev.blobs ?? []).map((b) => ["blob", b])];
    for (const [kind, digest] of items) {
      const w = why.get(itemKey({ repo: rev.repo, kind, digest }));
      if (w !== undefined) {
        out[key(rev.repo, rev.digest)] = w;
        break;
      }
    }
  }
  return out;
}

/** What the verifier must fetch and hash after a collection: every kept manifest, every child an index lists and every blob a manifest names.
 * `owner` is the first kept revision the item is read for (a message names it).
 * @param {{ repo: string, digest: string, children?: string[], blobs?: string[] }[]} keptRevisions
 * @returns {{ repo: string, kind: "manifest" | "blob", digest: string, owner: string }[]} */
export function verifyPlan(keptRevisions) {
  const seen = new Map();
  const add = (repo, kind, digest, owner) => {
    const k = `${repo}\0${kind}\0${digest}`;
    if (!seen.has(k)) seen.set(k, { repo, kind, digest, owner });
  };
  for (const r of keptRevisions) {
    add(r.repo, "manifest", r.digest, r.digest);
    for (const c of r.children ?? []) add(r.repo, "manifest", c, r.digest);
    for (const b of r.blobs ?? []) add(r.repo, "blob", b, r.digest);
  }
  return [...seen.values()].sort((a, b) => {
    const ka = `${a.repo}\0${a.kind}\0${a.digest}`;
    const kb = `${b.repo}\0${b.kind}\0${b.digest}`;
    return ka < kb ? -1 : ka > kb ? 1 : 0;
  });
}

/** The first thing the verify after a collection got wrong, as one line, or null. Every item must read "ok" except the exact items in `skip` (the keys brokenItemsOf gave from the decisive check before the collection);
 * an unreadable item is a failure, never "fine".
 * @param {{ repo: string, kind: string, digest: string, owner?: string, state: string, reason?: string }[]} results
 * @param {string[]} [skip]
 * @returns {string | null} */
export function verifyVerdict(results, skip = []) {
  const skipped = new Set(skip);
  for (const r of results) {
    if (r.state === "ok" || (r.state === "broken" && skipped.has(itemKey(r)))) continue;
    return `${r.repo}@${short(r.owner ?? r.digest)}: ${r.kind} ${short(r.digest)} ${r.state === "unreadable" ? "unreadable: " : ""}${r.reason}`;
  }
  return null;
}

/** What the disk's free space asks of an admission: admit, collect first, or refuse (with the one line to print).
 * @param {number | null} freeGiB the VM's free space; null when it could not be read
 * @param {{ gc: { minFreeGiB: number } }} cfg the registry's config
 * @param {boolean} gcRan whether a collection already ran for this admission
 * @returns {{ action: "admit" } | { action: "gc" } | { action: "refuse", line: string }} */
export function diskAdmission(freeGiB, cfg, gcRan) {
  const min = cfg.gc.minFreeGiB;
  const known = typeof freeGiB === "number" && Number.isFinite(freeGiB);
  if (known && freeGiB >= min) return { action: "admit" };
  if (!gcRan) return { action: "gc" };
  return { action: "refuse", line: `admit refused: ${known ? freeGiB : "unknown"} GiB free on the factory VM, under ${min}` };
}

/** The free GiB `df -B1G --output=avail <path>` printed ("Avail\n  41G\n"), or null when it says none.
 * @param {string} text */
export function parseFreeGiB(text) {
  const lines = String(text).trim().split("\n").map((l) => l.trim()).filter(Boolean);
  const m = /^([0-9]+)G?$/.exec(lines[lines.length - 1] ?? "");
  return m ? Number(m[1]) : null;
}

const REF_RE = (host) => {
  const quoted = host.replace(/[.*+?^$(){}|[\]\\]/g, "\\$&");
  return new RegExp(quoted + "/[a-z0-9._/-]+@sha256:[0-9a-f]{64}", "g");
};

/** Every `<host>/<repo>@sha256:<hex>` ref in a text (a kubectl JSON dump, a committed config), each once, sorted.
 * @param {string} text @param {string} host */
export function imageRefsIn(text, host) {
  return [...new Set(String(text).match(REF_RE(host)) ?? [])].sort();
}

/** The refs a release pins: the actor, worker, controller and meter images. Reads the fields themselves, so a revision of the files from before `registryPins` existed gives the same answer.
 * @param {any} substrate the parsed substrate.json @param {any} meter the parsed meter.json
 * @returns {string[]} */
export function pinsOf(substrate, meter) {
  return [substrate?.actorImage, substrate?.workerImage, substrate?.controllerJob?.image, meter?.deploy?.image]
    .filter((x) => typeof x === "string" && parseRef(x) !== null);
}

/** The POSIX sh script that prints, in the registry pod, one line per manifest revision on its volume and per tag:
 * `@@TAG<TAB><repo><TAB><tag><TAB>sha256:<hex>` and
 * `@@REV<TAB><repo><TAB>sha256:<hex><TAB><mtime seconds><TAB><manifest bytes, base64>`; a revision whose blob is gone prints an empty last field. */
export const INVENTORY_SCRIPT = `set -eu
v2=/var/lib/registry/docker/registry/v2
cd "$v2/repositories" 2>/dev/null || exit 0
find . -type d -path '*/_manifests/revisions/sha256' | sort | while IFS= read -r d; do
  repo=\${d#./}
  repo=\${repo%/_manifests/revisions/sha256}
  for e in "$d"/*; do
    [ -d "$e" ] || continue
    h=\${e##*/}
    t=$(stat -c %Y "$e/link" 2>/dev/null || stat -c %Y "$e")
    p=$(echo "$h" | cut -c1-2)
    b=
    if [ -f "$v2/blobs/sha256/$p/$h/data" ]; then b=$(base64 < "$v2/blobs/sha256/$p/$h/data" | tr -d '\\n'); fi
    printf '@@REV\\t%s\\tsha256:%s\\t%s\\t%s\\n' "$repo" "$h" "$t" "$b"
  done
  tags=\${d%/revisions/sha256}/tags
  for l in "$tags"/*/current/link; do
    [ -f "$l" ] || continue
    g=\${l%/current/link}
    printf '@@TAG\\t%s\\t%s\\t%s\\n' "$repo" "\${g##*/}" "$(cat "$l")"
  done
done
`;

/** Parses what INVENTORY_SCRIPT printed into revisions, with the manifest's media type, children and blobs read from its bytes.
 * @param {string} text
 * @returns {{ repo: string, digest: string, mediaType: string, children: string[], blobs: string[], pushedAt: number, tags: string[], unreadable?: boolean }[]} */
export function parseInventory(text) {
  const out = [];
  const tagsOf = new Map();
  for (const line of String(text).split("\n")) {
    if (!line.startsWith("@@TAG\t")) continue;
    const [, repo, tag, digest] = line.split("\t");
    const k = key(repo, (digest ?? "").trim());
    tagsOf.set(k, [...(tagsOf.get(k) ?? []), tag]);
  }
  for (const line of String(text).split("\n")) {
    if (!line.startsWith("@@REV\t")) continue;
    const [, repo, digest, mtime, b64 = ""] = line.split("\t");
    const rev = { repo, digest, mediaType: "", children: [], blobs: [], pushedAt: Number(mtime) * 1000, tags: (tagsOf.get(key(repo, digest)) ?? []).sort() };
    let doc = null;
    try {
      doc = JSON.parse(new TextDecoder().decode(Uint8Array.from(atob(b64.trim()), (c) => c.charCodeAt(0))));
    } catch { /* an unreadable manifest is a revision with nothing in it */ }
    if (doc === null || typeof doc !== "object") {
      out.push({ ...rev, unreadable: true });
      continue;
    }
    if (Array.isArray(doc.manifests)) {
      rev.mediaType = doc.mediaType ?? "application/vnd.oci.image.index.v1+json";
      rev.children = doc.manifests.map((m) => m?.digest).filter((d) => typeof d === "string").sort();
    } else {
      rev.mediaType = doc.mediaType ?? "application/vnd.oci.image.manifest.v1+json";
      rev.blobs = [doc.config?.digest, ...(doc.layers ?? []).map((l) => l?.digest)].filter((d) => typeof d === "string");
      rev.blobs = [...new Set(rev.blobs)].sort();
    }
    out.push(rev);
  }
  return out;
}

/** Which missing or broken pins refuse a collection and which are only a warning. A pin missing or broken at origin/main or in the checkout running the verb refuses it (a release would pull
 * a missing image); one that only a pull request's head or a live object names is a warning, so one stale pull request cannot block collection for good.
 * @param {string[]} missingPins
 * @param {{ ref: string, source: "main" | "local" | "pr" | "live" }[]} sources every ref the keep set holds and what named it
 * @param {string[]} [brokenPins] pins whose revision is there but does not read back whole
 * @returns {{ refuse: string[], warn: string[] }} */
export function keepVerdict(missingPins, sources, brokenPins = []) {
  const out = { refuse: [], warn: [] };
  for (const ref of [...missingPins, ...brokenPins]) {
    const named = sources.filter((s) => s.ref === ref).map((s) => s.source);
    (named.some((n) => n === "main" || n === "local") ? out.refuse : out.warn).push(ref);
  }
  return out;
}

const REPO_RE = /^[a-z0-9]+([._-][a-z0-9]+)*(\/[a-z0-9]+([._-][a-z0-9]+)*)*$/;
const DIGEST_RE = /^sha256:[0-9a-f]{64}$/;
const TAG_RE = /^[A-Za-z0-9_][A-Za-z0-9._-]{0,127}$/;
const REPOSITORIES = "/var/lib/registry/docker/registry/v2/repositories";

/** The paths a deleted revision leaves to remove on the registry's volume: its revision link dir and every tag dir of `tags` (the tags whose current link names it).
 * Throws on a repo, digest or tag that fails validation, so a path is built from validated values only.
 * @param {string} repo @param {string} digest @param {string[]} tags
 * @returns {string[]} */
export function revisionPaths(repo, digest, tags) {
  if (typeof repo !== "string" || !REPO_RE.test(repo)) throw new Error(`invalid repository name: ${JSON.stringify(repo)}`);
  if (typeof digest !== "string" || !DIGEST_RE.test(digest)) throw new Error(`invalid digest: ${JSON.stringify(digest)}`);
  for (const t of tags) if (typeof t !== "string" || !TAG_RE.test(t)) throw new Error(`invalid tag: ${JSON.stringify(t)}`);
  const base = `${REPOSITORIES}/${repo}/_manifests`;
  return [`${base}/revisions/sha256/${digest.slice("sha256:".length)}`, ...[...tags].sort().map((t) => `${base}/tags/${t}`)];
}

/** What a lock file says about its holder: "held" while the process lives and it is under `maxAgeMs` old, else "stale" (to take over).
 * A file that cannot be read yet (its taker has created it and not written it) is held for its first minute.
 * @param {{ pid: number, startedAt: number } | null} holder null when the file cannot be read
 * @param {number} now @param {boolean} pidAlive @param {number} maxAgeMs @param {number} fileAgeMs how old the lock file itself is
 * @returns {"held" | "stale"} */
export function lockVerdict(holder, now, pidAlive, maxAgeMs, fileAgeMs = 0) {
  if (holder === null || typeof holder.pid !== "number" || typeof holder.startedAt !== "number") return fileAgeMs < 60_000 ? "held" : "stale";
  return pidAlive && now - holder.startedAt < maxAgeMs ? "held" : "stale";
}
