// Proof for PRONTO-5059: what the node engine's registry collection keeps, on a local registry of the same version and config. On v3.0.0,
// `registry garbage-collect --delete-untagged` keeps the untagged children of a tagged index, but an untagged twin of a kept revision in a repository
// that is visited before the repositories that tag it loses its layer links (`twin-early`). The engine's `prune` (delete by digest what no tag of its
// repository reaches, then collect without the flag) keeps every part of every image a tag or the cluster names; an image held only by a stale
// `keep-` tag is removed.
//
//   deno run -A proof.ts <scenario> [--keep]
//     scenario: main | brokentag | control-untag | control-blob | control-v2 | twin-early | prune | all (any other name is refused)
//
// Needs: ./bin/registry (distribution v3.0.0), the rootfs-*.tar files (a small multi-arch image's root filesystem, one per platform), nu for the engine's
// own gc script. Nothing here touches any server.
import { crypto } from "jsr:@std/crypto@1";
import { encodeHex } from "jsr:@std/encoding@1/hex";

const HERE = new URL(".", import.meta.url).pathname;
// Where the pieces are (README.md says how to get each one); every path can be set from the environment.
const OUT = Deno.env.get("PROOF_OUT") ?? `${HERE}out`;
const ROOTFS = Deno.env.get("PROOF_ROOTFS") ?? HERE;
const REGISTRY_V3 = Deno.env.get("REGISTRY_BIN") ?? `${HERE}bin/registry`;
let REGISTRY = REGISTRY_V3;
const REGISTRY_V2 = Deno.env.get("REGISTRY_V2_BIN") ?? `${HERE}bin-v2/registry`;
const PORT = Number(Deno.env.get("PROOF_PORT") ?? "15059");
const ENGINE = Deno.env.get("ENGINE_DIR") ?? new URL("../../engine", import.meta.url).pathname;
const NU = Deno.env.get("NU") ?? "nu";
const BASE = `http://127.0.0.1:${PORT}`;
// PROOF_DOCKER=<docker context>: the registry is this image (PROOF_IMAGE), in that context's engine, instead of the host process.
const DCTX = Deno.env.get("PROOF_DOCKER") ?? "";
const IMAGE = Deno.env.get("PROOF_IMAGE") ?? "registry:3.0.0"; // pin it by digest for a run that must be the image a node runs

// This run's identity: the registry we start answers every request with this header (http.headers in its config), so an answer from anything else
// that holds the port is recognised and refused, whenever it took the port.
const RUN_TOKEN = crypto.randomUUID();
const SCENARIOS = ["main", "brokentag", "control-untag", "control-blob", "control-v2", "twin-early", "prune"];
const sha = (b: Uint8Array | string) => encodeHex(new Uint8Array(crypto.subtle.digestSync("SHA-256", typeof b === "string" ? new TextEncoder().encode(b) : b)));
const enc = (s: string) => new TextEncoder().encode(s);
const log = (...a: unknown[]) => console.log(...a);

// Media types of a Postgres-style base image (a Docker manifest list over Docker v2 images), and an OCI index with an attestation child.
const DOCKER = { list: "application/vnd.docker.distribution.manifest.list.v2+json", image: "application/vnd.docker.distribution.manifest.v2+json", config: "application/vnd.docker.container.image.v1+json", layer: "application/vnd.docker.image.rootfs.diff.tar.gzip" };
const OCI = { list: "application/vnd.oci.image.index.v1+json", image: "application/vnd.oci.image.manifest.v1+json", config: "application/vnd.oci.image.config.v1+json", layer: "application/vnd.oci.image.layer.v1.tar+gzip" };
type Kind = typeof DOCKER;
type Arch = "amd64" | "arm64";

const run = async (cmd: string[], opts: { env?: Record<string, string> } = {}) => {
  const r = await new Deno.Command(cmd[0], { args: cmd.slice(1), env: opts.env, stdout: "piped", stderr: "piped" }).output();
  return { code: r.code, out: new TextDecoder().decode(r.stdout), err: new TextDecoder().decode(r.stderr), bytes: r.stdout };
};
const must = async (cmd: string[]) => { const r = await run(cmd); if (r.code !== 0) throw new Error(`${cmd.join(" ")}: ${r.err}`); return r; };

// The registry as a host process, on its own storage folder.
type Reg = { child?: Deno.ChildProcess; gone?: { v: boolean }; stopped?: boolean };
let curReg: Reg | undefined; // the registry this run started and has not stopped: stopped after an exception too
let work = "";
let V2 = false;
const configFor = (hostRoot: string) => { const root = DCTX ? "/var/lib/registry" : hostRoot; return `# a registry config: filesystem storage, deletes enabled, an in-memory blob descriptor cache; this run's storage folder and ports
version: 0.1
log:
  level: info
  fields:
    service: registry
    environment: development
storage:
    delete:
      enabled: true
    cache:
        blobdescriptor: inmemory
    filesystem:
        rootdirectory: ${root}
${V2 ? "" : "    tag:\n      concurrencylimit: 5\n"}http:
    addr: ${DCTX ? ":5000" : `127.0.0.1:${PORT}`}
    headers:
        X-Proof-Run: [${RUN_TOKEN}]
    debug:
        addr: ${DCTX ? ":5001" : `127.0.0.1:${PORT + 1}`}
        prometheus:
            enabled: true
            path: /metrics
health:
  storagedriver:
    enabled: true
    interval: 10s
    threshold: 3
`; };
const docker = (...a: string[]) => run(["docker", "--context", DCTX, ...a]);
// A registry that is not ours must never be talked to: the port has to be free before we start, and our own process (or container) has to be the
// one that is running whenever we use it.
async function portFree(): Promise<boolean> { try { Deno.listen({ hostname: "127.0.0.1", port: PORT }).close(); return true; } catch { return false; } }
async function assertServing(r: Reg) {
  if (DCTX) { const q = await docker("inspect", "-f", "{{.State.Running}}", "proof-reg"); if (q.out.trim() !== "true") throw new Error("our registry container is not running: whatever answers on the port is not ours"); }
  else if (r.gone!.v) throw new Error("our registry process has exited: whatever answers on the port is not ours");
}
// The answer to /v2/ must be 200 and carry this run's header; anything else on the port is not ours.
async function answersAsOurs(): Promise<boolean> {
  try { const q = await fetch(`${BASE}/v2/`); await q.body?.cancel(); return q.status === 200 && q.headers.get("x-proof-run") === RUN_TOKEN; } catch { return false; }
}
async function assertOurs(r: Reg) {
  await assertServing(r);
  if (!(await answersAsOurs())) throw new Error(`what answers on port ${PORT} does not carry this run's header: it is not our registry`);
}
async function startRegistry(cfg: string): Promise<Reg> {
  if (DCTX) {
    await docker("rm", "-f", "proof-reg");
    if (!(await portFree())) throw new Error(`port ${PORT} is in use: not starting, and nothing is sent to what answers there`);
    const r = await docker("run", "-d", "--name", "proof-reg", "-p", `127.0.0.1:${PORT}:5000`, "-v", `${work}/storage:/var/lib/registry`, "-v", `${cfg}:/etc/distribution/config.yml:ro`, "-e", "REGISTRY_STORAGE_DELETE_ENABLED=true", IMAGE);
    if (r.code !== 0) throw new Error(`docker run: ${r.err}`);
    for (let i = 0; i < 150; i++) { if (await answersAsOurs()) { await assertServing({}); return (curReg = {}); } await new Promise((x) => setTimeout(x, 200)); }
    throw new Error("registry container did not answer with this run's header");
  }
  if (!(await portFree())) throw new Error(`port ${PORT} is in use: not starting, and nothing is sent to what answers there`);
  // two environment overrides on top of the config file: the address and the delete switch
  // the registry's own log (its access lines carry each request's method, path and status) is kept in the run's folder
  const child = new Deno.Command("sh", { args: ["-c", 'exec "$0" serve "$1" >> "$2" 2>&1', REGISTRY, cfg, `${work}/registry.log`], env: { REGISTRY_HTTP_ADDR: `127.0.0.1:${PORT}`, REGISTRY_STORAGE_DELETE_ENABLED: "true" }, stdout: "null", stderr: "null" }).spawn();
  const gone = { v: false }; child.status.then(() => { gone.v = true; });
  for (let i = 0; i < 100; i++) {
    if (gone.v) throw new Error("our registry process exited at start (the port may have been taken after the check)");
    if (!gone.v && await answersAsOurs()) return (curReg = { child, gone });
    await new Promise((r) => setTimeout(r, 100));
  }
  try { child.kill("SIGTERM"); } catch { /* already gone */ } await child.status;
  throw new Error("registry did not start and answer with this run's header");
}
async function stopRegistry(r: Reg) { r.stopped = true; if (curReg === r) curReg = undefined; if (DCTX) { const l = await docker("logs", "proof-reg"); await Deno.writeTextFile(`${work}/registry.log`, l.out + l.err, { append: true }); await docker("rm", "-f", "proof-reg"); return; } r.child!.kill("SIGTERM"); await r.child!.status; }

// Pushing, through the registry's API only.
async function putBlob(repo: string, body: Uint8Array): Promise<string> {
  const d = `sha256:${sha(body)}`;
  const head = await fetch(`${BASE}/v2/${repo}/blobs/${d}`, { method: "HEAD" }); await head.body?.cancel();
  if (head.status === 200) return d;
  const start = await fetch(`${BASE}/v2/${repo}/blobs/uploads/`, { method: "POST" }); await start.body?.cancel();
  const url = new URL(start.headers.get("location")!, BASE); url.searchParams.set("digest", d);
  const put = await fetch(url, { method: "PUT", body, headers: { "content-type": "application/octet-stream" } });
  if (put.status !== 201) throw new Error(`blob ${d}: ${put.status} ${await put.text()}`);
  return d;
}
// Every tag the seed writes, "repo:tag" to digest: what the tags must still be after the collection (the engine's own changes aside).
let SEEDED: Record<string, string> = {};
async function putManifest(repo: string, ref: string, type: string, body: string): Promise<string> {
  const r = await fetch(`${BASE}/v2/${repo}/manifests/${ref}`, { method: "PUT", body, headers: { "content-type": type } });
  if (r.status !== 201) throw new Error(`manifest ${repo}:${ref}: ${r.status} ${await r.text()}`);
  if (!ref.startsWith("sha256:")) SEEDED[`${repo}:${ref}`] = `sha256:${sha(body)}`;
  return `sha256:${sha(body)}`;
}

// Images: a base layer (a real rootfs, so the image runs), extra layers, a config, a manifest.
type Layer = { gz: Uint8Array; diff: string };
const layerCache = new Map<string, Layer>();
async function gz(raw: Uint8Array): Promise<Uint8Array> {
  return new Uint8Array(await new Response(new Blob([raw]).stream().pipeThrough(new CompressionStream("gzip"))).arrayBuffer());
}
async function baseLayer(arch: Arch): Promise<Layer> {
  const k = `base-${arch}`; if (layerCache.has(k)) return layerCache.get(k)!;
  const raw = await Deno.readFile(`${ROOTFS}/rootfs-${arch}.tar`);
  const l = { gz: await gz(raw), diff: `sha256:${sha(raw)}` }; layerCache.set(k, l); return l;
}
async function extraLayer(name: string): Promise<Layer> {
  if (layerCache.has(name)) return layerCache.get(name)!;
  const dir = await Deno.makeTempDir({ dir: work });
  await Deno.mkdir(`${dir}/proof`); await Deno.writeTextFile(`${dir}/proof/${name}`, `layer ${name}\n`);
  const tar = (await must(["tar", "-cf", "-", "-C", dir, "proof"])).bytes;
  const l = { gz: await gz(tar), diff: `sha256:${sha(tar)}` }; layerCache.set(name, l); return l;
}
type Img = { digest: string; arch: Arch; manifest: string; layers: string[]; config: string };
// An image pushed to `repo` over the shared base layer of its arch; its extra layers make it differ from the others.
async function pushImage(repo: string, arch: Arch, extras: string[], kind: Kind, ref: string | null): Promise<Img> {
  const layers = [await baseLayer(arch), ...(await Promise.all(extras.map(extraLayer)))];
  const layerDigests: string[] = [];
  for (const l of layers) layerDigests.push(await putBlob(repo, l.gz));
  const config = JSON.stringify({ architecture: arch, os: "linux", config: { Cmd: ["sh"] }, rootfs: { type: "layers", diff_ids: layers.map((l) => l.diff) } });
  const cfgDigest = await putBlob(repo, enc(config));
  const manifest = JSON.stringify({
    schemaVersion: 2, mediaType: kind.image,
    config: { mediaType: kind.config, size: enc(config).length, digest: cfgDigest },
    layers: layers.map((l, i) => ({ mediaType: kind.layer, size: l.gz.length, digest: layerDigests[i] })),
  });
  const digest = await putManifest(repo, ref ?? `sha256:${sha(manifest)}`, kind.image, manifest);
  return { digest, arch, manifest, layers: layerDigests, config: cfgDigest };
}
async function pushIndex(repo: string, kind: Kind, children: Img[], ref: string | null, extra: Array<Record<string, unknown>> = []): Promise<string> {
  const manifest = JSON.stringify({
    schemaVersion: 2, mediaType: kind.list,
    manifests: [...children.map((c) => ({ mediaType: kind.image, size: enc(c.manifest).length, digest: c.digest, platform: { architecture: c.arch, os: "linux" } })), ...extra],
  });
  return await putManifest(repo, ref ?? `sha256:${sha(manifest)}`, kind.list, manifest);
}
const keepTag = (d: string) => `keep-${d.replace("sha256:", "").slice(0, 16)}`;
// The engine's keep tag: the manifest read by digest and written again under the tag.
async function tag(repo: string, digest: string, type: string, t: string) {
  const got = await fetch(`${BASE}/v2/${repo}/manifests/${digest}`, { headers: { accept: type } });
  await putManifest(repo, t, type, await got.text());
}

// What the seed made, and what must survive or go.
type Kept = { repo: string; digest: string; name: string; platform?: Arch };
type World = { named?: string[]; staleKeepTag?: { repo: string; tag: string }; kept: Kept[]; gone: Array<{ repo: string; digest: string; name: string }>; goneBlobs: string[]; pg18Repos: string[]; twinBlobs: string[]; broken: Array<{ repo: string; digest: string; tagged: boolean }> };
const BROKEN = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef";

async function seed(opts: { brokenTagged: boolean; earlyTwin?: boolean; prune?: boolean }): Promise<World> {
  const w: World = { kept: [], gone: [], goneBlobs: [], pg18Repos: [], twinBlobs: [], broken: [] };
  const keptIndex = (repo: string, name: string, digest: string, imgs: Img[]) => {
    w.kept.push({ repo, digest, name: `${name} (index)` });
    for (const i of imgs) w.kept.push({ repo, digest: i.digest, platform: i.arch, name: `${name} (${i.arch} child)` });
  };
  // The Postgres-base shape: a Docker manifest list of two Docker v2 images, no tag of its own on the children.
  const pair = async (repo: string, extras: string[]) => [await pushImage(repo, "amd64", extras, DOCKER, null), await pushImage(repo, "arm64", extras, DOCKER, null)];
  // The same index in three repositories, tagged 18 and by its keep- tag.
  for (const repo of ["alpha-database-base", "beta-database-base", "gamma-database-base"]) {
    const imgs = await pair(repo, ["pg-18-a", "pg-18-b"]);
    const digest = await pushIndex(repo, DOCKER, imgs, null);
    await tag(repo, digest, DOCKER.list, "18"); await tag(repo, digest, DOCKER.list, keepTag(digest));
    keptIndex(repo, `${repo}:18`, digest, imgs); w.pg18Repos.push(repo);
  }
  // A second index: tagged by its keep- tag alone in one repository, untagged (with untagged children) in another.
  {
    const repo = "beta-database-base", other = "gamma-database-base";
    const imgs = await pair(repo, ["pg-17-a"]); const digest = await pushIndex(repo, DOCKER, imgs, null);
    await tag(repo, digest, DOCKER.list, keepTag(digest)); keptIndex(repo, `${repo} keep- tag only`, digest, imgs);
    const imgs2 = await pair(other, ["pg-17-a"]); const d2 = await pushIndex(other, DOCKER, imgs2, null);
    if (d2 !== digest) throw new Error("the same index must have the same digest in both repositories");
    keptIndex(other, `${other} untagged twin of a kept index`, d2, imgs2);
  }
  // An untagged index next to a kept one, sharing the base layer and one extra layer with it; and plain untagged images.
  {
    const repo = "alpha-database-base";
    const u = [await pushImage(repo, "amd64", ["pg-18-a", "only-u1"], DOCKER, null), await pushImage(repo, "arm64", ["pg-18-a", "only-u1"], DOCKER, null)];
    const ud = await pushIndex(repo, DOCKER, u, null);
    w.gone.push({ repo, digest: ud, name: "untagged index sharing layers with a kept one" });
    for (const i of u) w.gone.push({ repo, digest: i.digest, name: `its ${i.arch} child` });
    w.goneBlobs.push(u[0].layers[2], u[1].layers[2]); // the layer only it has
    const a = await pushImage(repo, "arm64", ["only-u2"], DOCKER, null), b = await pushImage(repo, "amd64", ["only-u3"], OCI, null);
    w.gone.push({ repo, digest: a.digest, name: "untagged image" }, { repo, digest: b.digest, name: "untagged OCI image" });
    w.goneBlobs.push(a.layers[1], b.layers[1]);
  }
  // An OCI index with an attestation child, kept.
  {
    const repo = "oci-database-base";
    const imgs = [await pushImage(repo, "amd64", ["oci-a"], OCI, null), await pushImage(repo, "arm64", ["oci-a"], OCI, null)];
    const att = JSON.stringify({ _type: "https://in-toto.io/Statement/v0.1", predicateType: "https://slsa.dev/provenance/v0.2", subject: [{ name: "proof", digest: { sha256: imgs[0].digest.slice(7) } }] });
    const attDigest = await putBlob(repo, enc(att)), cfgAtt = await putBlob(repo, enc("{}"));
    const attManifest = JSON.stringify({ schemaVersion: 2, mediaType: OCI.image, config: { mediaType: OCI.config, size: 2, digest: cfgAtt }, layers: [{ mediaType: "application/vnd.in-toto+json", size: enc(att).length, digest: attDigest, annotations: { "in-toto.io/predicate-type": "https://slsa.dev/provenance/v0.2" } }] });
    const attImg = await putManifest(repo, `sha256:${sha(attManifest)}`, OCI.image, attManifest);
    const digest = await pushIndex(repo, OCI, imgs, null, [{ mediaType: OCI.image, size: enc(attManifest).length, digest: attImg, platform: { architecture: "unknown", os: "unknown" }, annotations: { "vnd.docker.reference.type": "attestation-manifest", "vnd.docker.reference.digest": imgs[0].digest } }]);
    await tag(repo, digest, OCI.list, "18"); await tag(repo, digest, OCI.list, keepTag(digest));
    keptIndex(repo, `${repo}:18 (OCI)`, digest, imgs);
    w.kept.push({ repo, digest: attImg, name: `${repo}:18 attestation child` });
  }
  // An ordinary app: the current image, the older one kept by a keep- tag, two untagged older ones, and a revision link whose blob is gone.
  {
    const repo = "alpha-auth";
    const cur = await pushImage(repo, "amd64", ["auth-current"], DOCKER, "release"); await tag(repo, cur.digest, DOCKER.image, keepTag(cur.digest));
    const older = await pushImage(repo, "amd64", ["auth-older"], DOCKER, null); await tag(repo, older.digest, DOCKER.image, keepTag(older.digest));
    w.kept.push({ repo, digest: cur.digest, platform: "amd64", name: `${repo}:release` }, { repo, digest: older.digest, platform: "amd64", name: `${repo} keep- tag only` });
    for (const n of ["auth-old1", "auth-old2"]) { const g = await pushImage(repo, "amd64", [n], DOCKER, null); w.gone.push({ repo, digest: g.digest, name: `${repo} untagged ${n}` }); w.goneBlobs.push(g.layers[1]); }
    // The link file alone, as a push that died leaves one: no blob of that digest anywhere; untagged, and in the `brokentag` run also tagged.
    const m = `${work}/storage/docker/registry/v2/repositories/${repo}/_manifests`;
    await Deno.mkdir(`${m}/revisions/sha256/${BROKEN}`, { recursive: true }); await Deno.writeTextFile(`${m}/revisions/sha256/${BROKEN}/link`, `sha256:${BROKEN}`);
    w.broken.push({ repo, digest: `sha256:${BROKEN}`, tagged: opts.brokenTagged });
    if (opts.brokenTagged) {
      await Deno.mkdir(`${m}/tags/broken/current`, { recursive: true }); await Deno.writeTextFile(`${m}/tags/broken/current/link`, `sha256:${BROKEN}`);
      await Deno.mkdir(`${m}/tags/broken/index/sha256/${BROKEN}`, { recursive: true }); await Deno.writeTextFile(`${m}/tags/broken/index/sha256/${BROKEN}/link`, `sha256:${BROKEN}`);
      SEEDED[`${repo}:broken`] = `sha256:${BROKEN}`;
    }
  }
  // An untagged twin of a kept index and of a kept plain image in a repository that is visited BEFORE the repositories that tag them:
  // the registry visits repositories in sorted order and works out each repository's layer links to delete from what is marked so far.
  if (opts.earlyTwin) {
    const repo = "a-early-twin";
    const imgs = await pair(repo, ["pg-18-a", "pg-18-b"]); const ix = await pushIndex(repo, DOCKER, imgs, null);
    const plain = await pushImage(repo, "amd64", ["auth-current"], DOCKER, null);
    keptIndex(repo, `${repo} untagged twin of a kept index`, ix, imgs);
    w.kept.push({ repo, digest: plain.digest, platform: "amd64", name: `${repo} untagged twin of ${"alpha-auth"}:release` });
    // the blobs (config and layers) of the three images the twin repository holds, each once: what the early visit leaves without a layer link
    w.twinBlobs = [...new Set([...imgs, plain].flatMap((i) => [i.config, ...i.layers]))];
  }
  // What the cluster names, for the whole `prune`: an untagged index by digest, one child of an untagged index by digest, a plain image.
  if (opts.prune) {
    const repo = "named-app";
    const N = await pair(repo, ["named-idx"]); const nIdx = await pushIndex(repo, DOCKER, N, null);
    const Mchildren = await pair(repo, ["named-child"]); const mIdx = await pushIndex(repo, DOCKER, Mchildren, null);
    const Z = await pushImage(repo, "arm64", ["named-z"], DOCKER, null), Y = await pushImage(repo, "amd64", ["unnamed-y"], DOCKER, null);
    keptIndex(repo, `${repo} index named by digest`, nIdx, N);
    w.kept.push({ repo, digest: Mchildren[0].digest, platform: "amd64", name: `${repo} child named by digest` }, { repo, digest: Z.digest, platform: "arm64", name: `${repo} image named by digest` });
    w.gone.push({ repo, digest: mIdx, name: "untagged unnamed index whose child is named" }, { repo, digest: Mchildren[1].digest, name: "its other child" }, { repo, digest: Y.digest, name: "untagged unnamed image" });
    w.named = [nIdx, Mchildren[0].digest, Z.digest].map((d) => `127.0.0.1:5000/${repo}:release@${d}`);
    w.goneBlobs.push(Y.layers[1]); // (the children of M share their extra layer: the named one keeps it)
    // a stale keep- tag on a digest that is also tagged 18: the engine deletes the keep- tag, the digest stays tagged
    const l1 = await fetch(`${BASE}/v2/alpha-database-base/manifests/18`, { headers: { accept: DOCKER.list } }); await tag("alpha-database-base", `sha256:${sha(await l1.text())}`, DOCKER.list, "keep-0123456789abcdef");
    w.staleKeepTag = { repo: "alpha-database-base", tag: "keep-0123456789abcdef" };
    // from here the cluster names only what is above: the other keep- tags the seed wrote are stale, so what they alone kept goes
    for (const k of w.kept.filter((k) => /keep- tag only|untagged twin of a kept index/.test(k.name))) { w.gone.push({ repo: k.repo, digest: k.digest, name: k.name }); }
    w.kept = w.kept.filter((k) => !/keep- tag only|untagged twin of a kept index/.test(k.name));
  }
  return w;
}

// The engine's own collection: its script (registry.nu gc-script), run on the host against this registry, or, in a container run, inside the registry
// image (its shell and its `registry`, with the config that image reads).
// The engine's script with the flag as the scenario asks: the engine's own collection no longer carries --delete-untagged, the proof still has to
// show what that flag does (and does not), so it puts the flag back; `false` is the engine's collection as it is.
const withFlag = (script: string, flag: boolean) => script.replace("garbage-collect --delete-untagged ", "garbage-collect ").replace("garbage-collect ", flag ? "garbage-collect --delete-untagged " : "garbage-collect ");
async function engineGc(cfg: string, binDir: string, untagged = true): Promise<{ code: number; out: string }> {
  const stamp = `${work}/gc-stamp`;
  await Deno.writeTextFile(stamp, `${Math.floor(Date.now() / 1000)}\n`);
  let script = (await must([NU, "-n", "-c", `use ${ENGINE}/registry.nu; registry gc-script ${stamp} 500`])).out;
  script = withFlag(script, untagged);
  // In the pod `registry` reads /etc/distribution/config.yml; here a shim hands the binary this run's config in its place.
  await Deno.writeTextFile(`${binDir}/registry`, `#!/bin/sh\nfor a; do case "$a" in /etc/distribution/config.yml) a=${cfg};; esac; set -- "$@" "$a"; shift; done\nexec ${REGISTRY} "$@"\n`);
  await Deno.chmod(`${binDir}/registry`, 0o755);
  if (DCTX) {
    // the script as the engine renders it, in the registry's own image (its busybox shell, its `registry` binary, its /etc/distribution/config.yml)
    const inner = (await must([NU, "-n", "-c", `use ${ENGINE}/registry.nu; registry gc-script /tmp/gc-stamp 500`])).out;
    const body = withFlag(inner, untagged).replace("/var/lib/registry/config.yml", "/etc/distribution/config.yml");
    const q = await docker("run", "--rm", "-e", "PRONTO_GC_HOLDER=proof", "-v", `${work}/storage:/var/lib/registry`, "-v", `${cfg}:/etc/distribution/config.yml:ro`, IMAGE, "sh", "-c", `date +%s > /tmp/gc-stamp; ${body}`);
    return { code: q.code, out: q.out + q.err };
  }
  const r = await run(["sh", "-c", script], { env: { PATH: `${binDir}:${Deno.env.get("PATH")}`, PRONTO_GC_HOLDER: "proof" } });
  return { code: r.code, out: r.out + r.err };
}

// The whole `prune` of the engine (registry.nu `prune`: protect-live-images, then the collection), against this registry while it serves, as
// a release runs it: kubectl is the engine's own fake (fixtures/fake-kubectl, one branch added: its `garbage-collect` exec runs the real
// script), naming the images in `inuse`; the registry is reached over HTTP as through the tunnel.
async function enginePrune(cfg: string, binDir: string, w: World): Promise<{ code: number; out: string }> {
  const state = `${work}/state`; await Deno.mkdir(state, { recursive: true }); await Deno.mkdir(`${work}/pbin`);
  await Deno.copyFile(`${ENGINE}/fixtures/fake-kubectl`, `${work}/pbin/kubectl`); await Deno.chmod(`${work}/pbin/kubectl`, 0o755);
  await Deno.writeTextFile(`${state}/inuse`, (w.named ?? []).join("\n"));
  await Deno.writeTextFile(`${state}/gc_real`, binDir);
  // the revisions the pod's `find` lists, from this storage folder
  const found = await run(["find", `${work}/storage/docker/registry/v2/repositories`, "-path", "*/_manifests/revisions/sha256/*", "-name", "link", "-type", "f"]);
  await Deno.writeTextFile(`${state}/revisions`, found.out);
  // In the container the engine's script runs on the host and its `registry` is the PROOF_IMAGE binary: the engine's own collection script, with the registry process run from that image.
  // (the registry's own output of the collection, which the engine does not print, is kept in the run's folder: registry-gc.log)
  const runIt = DCTX
    ? `docker --context ${DCTX} run --rm --entrypoint registry -v ${work}/storage:/var/lib/registry -v ${cfg}:/etc/distribution/config.yml:ro ${IMAGE} "$@"`
    : `${REGISTRY} "$@"`;
  const shim = `#!/bin/sh\n${DCTX ? "" : 'for a; do case "$a" in /etc/distribution/config.yml) a=' + cfg + ';; esac; set -- "$@" "$a"; shift; done\n'}exec ${runIt} >> ${work}/registry-gc.log 2>&1\n`;
  await Deno.writeTextFile(`${binDir}/registry`, shim);
  await Deno.chmod(`${binDir}/registry`, 0o755);
  const body = `use ${ENGINE}/registry.nu; let build = {registry: {host: '127.0.0.1:5000', namespace: 'pronto-registry', deployment: 'registry', collect: 'on'}}; registry prune '127.0.0.1:${PORT}' $build ''`;
  const r = await run([NU, "-n", "-c", body], { env: { FAKE_DIR: state, PATH: `${work}/pbin:${binDir}:${Deno.env.get("PATH")}` } });
  return { code: r.code, out: r.out + r.err };
}

// The read back: every kept manifest by digest, its children, config and layers, each hashed to the digest it was asked by.
async function get(path: string, accept?: string) {
  const r = await fetch(`${BASE}${path}`, { headers: accept ? { accept } : {} });
  return { status: r.status, body: new Uint8Array(await r.arrayBuffer()) };
}
const ACCEPT = [DOCKER.list, DOCKER.image, OCI.list, OCI.image].join(",");
// A part that did not read back: where, which digest, the HTTP status (0 when it answered 200 but the bytes hash to another digest), and a line for the log.
type Fail = { repo: string; digest: string; status: number; text: string };
const failKey = (f: { repo: string; digest: string; status: number }) => `${f.repo}@${f.digest}|${f.status}`;
async function readBack(w: World): Promise<{ checked: { manifests: number; blobs: number; bytes: number }; failures: Fail[] }> {
  const failures: Fail[] = []; const seen = new Set<string>(); const c = { manifests: 0, blobs: 0, bytes: 0 };
  const blob = async (repo: string, d: string, what: string) => {
    const k = `${repo}|${d}`; if (seen.has(k)) return; seen.add(k);
    const r = await get(`/v2/${repo}/blobs/${d}`);
    if (r.status !== 200) { failures.push({ repo, digest: d, status: r.status, text: `${repo}: ${what} ${d.slice(0, 19)}: HTTP ${r.status}` }); return; }
    c.blobs++; c.bytes += r.body.length;
    const got = `sha256:${sha(r.body)}`; if (got !== d) failures.push({ repo, digest: d, status: 0, text: `${repo}: ${what} ${d.slice(0, 19)}: content hashes to ${got.slice(0, 19)}` });
  };
  const manifest = async (repo: string, d: string, what: string): Promise<void> => {
    const k = `${repo}|m|${d}`; if (seen.has(k)) return; seen.add(k);
    const r = await get(`/v2/${repo}/manifests/${d}`, ACCEPT);
    if (r.status !== 200) { failures.push({ repo, digest: d, status: r.status, text: `${repo}: ${what} ${d.slice(0, 19)}: HTTP ${r.status}` }); return; }
    c.manifests++;
    const got = `sha256:${sha(r.body)}`; if (got !== d) { failures.push({ repo, digest: d, status: 0, text: `${repo}: ${what} ${d.slice(0, 19)}: manifest bytes hash to ${got.slice(0, 19)}` }); return; }
    const m = JSON.parse(new TextDecoder().decode(r.body));
    for (const ch of m.manifests ?? []) await manifest(repo, ch.digest, `${what} > child`);
    if (m.config) await blob(repo, m.config.digest, `${what} config`);
    for (const l of m.layers ?? []) await blob(repo, l.digest, `${what} layer`);
  };
  for (const k of w.kept) await manifest(k.repo, k.digest, k.name);
  return { checked: c, failures };
}
async function goneCheck(w: World): Promise<string[]> {
  const bad: string[] = [];
  for (const g of w.gone) { const r = await get(`/v2/${g.repo}/manifests/${g.digest}`, ACCEPT); if (r.status !== 404) bad.push(`${g.repo}: ${g.name} ${g.digest.slice(0, 19)} still answers ${r.status}`); }
  for (const d of w.goneBlobs) {
    const f = `${work}/storage/docker/registry/v2/blobs/sha256/${d.slice(7, 9)}/${d.slice(7)}/data`;
    if (await Deno.stat(f).then(() => true, () => false)) bad.push(`blob ${d.slice(0, 19)} of an untagged image is still on disk`);
  }
  return bad;
}
async function inventory(): Promise<string> {
  const r = await run(["sh", "-c", `cd ${work}/storage/docker/registry/v2 && echo "revision links $(find repositories -path '*/_manifests/revisions/sha256/*/link' | wc -l | tr -d ' '), tag links $(find repositories -path '*/_manifests/tags/*/current/link' | wc -l | tr -d ' '), blobs $(find blobs -name data | wc -l | tr -d ' ')"`]);
  return r.out.trim();
}

// Every tag of every repository as the storage holds it: "repo:tag" to digest.
async function readTags(repos: string): Promise<Record<string, string>> {
  const out: Record<string, string> = {};
  for await (const r of Deno.readDir(repos)) {
    const t = `${repos}/${r.name}/_manifests/tags`;
    try { for await (const e of Deno.readDir(t)) { try { out[`${r.name}:${e.name}`] = (await Deno.readTextFile(`${t}/${e.name}/current/link`)).trim(); } catch (x) { if (!(x instanceof Deno.errors.NotFound)) throw x; /* a tag with no current link */ } } } catch (x) { if (!(x instanceof Deno.errors.NotFound)) throw x; /* no tags folder */ }
  }
  return out;
}
const same = (a: Record<string, string>, b: Record<string, string>) => JSON.stringify(Object.entries(a).sort()) === JSON.stringify(Object.entries(b).sort());

// Scenarios.
async function scenario(name: string): Promise<boolean> {
  let done = false;
  try { const r = await scenarioRun(name); done = true; return r; }
  finally {
    // an exception leaves nothing of ours running or on disk: the registry, its container and the run's folder go (a normal end has done its own)
    if (!done) {
      if (curReg) await stopRegistry(curReg).catch(() => {});
      if (DCTX) await docker("rm", "-f", "proof-reg").catch(() => {});
      if (work) await Deno.remove(work, { recursive: true }).catch(() => {});
    }
  }
}
async function scenarioRun(name: string): Promise<boolean> {
  const DAMAGE = Deno.env.get("PROOF_DAMAGE") ?? "";
  if (DAMAGE !== "" && DAMAGE !== "layer" && DAMAGE !== "tag") throw new Error(`unknown PROOF_DAMAGE ${DAMAGE}`);
  SEEDED = {};
  work = await Deno.makeTempDir({ dir: Deno.env.get("PROOF_TMP") ?? HERE, prefix: `run-${name}-` });
  await Deno.mkdir(`${work}/storage`); await Deno.mkdir(`${work}/bin`);
  V2 = name === "control-v2"; REGISTRY = V2 ? REGISTRY_V2 : REGISTRY_V3;
  const cfg = `${work}/config.yml`; await Deno.writeTextFile(cfg, configFor(`${work}/storage`));
  log(`\n=== ${name}   storage ${work}/storage   registry :${PORT}`);
  let reg = await startRegistry(cfg);
  await assertOurs(reg);
  const w = await seed({ brokenTagged: name === "brokentag", earlyTwin: name.startsWith("twin") || name === "prune", prune: name === "prune" });
  log(`seeded: ${w.kept.length} kept manifests to survive; ${w.gone.length} untagged manifests and ${w.goneBlobs.length} unique layers to go; broken link ${w.broken.map((b) => `${b.repo}@${b.digest.slice(0, 15)}${b.tagged ? " (tagged)" : " (untagged)"}`).join(", ")}`);
  if (name === "prune") {
    // what the early twin repository's own tags reach: nothing; its revisions are not kept by it
    const twins = (k: Kept) => k.repo === "a-early-twin" || /untagged twin of a kept index/.test(k.name);
    w.gone.push(...w.kept.filter(twins)); w.kept = w.kept.filter((k) => !twins(k));
  }
  if (name !== "prune") await stopRegistry(reg);
  log(`before: ${await inventory()}`);
  const repos = `${work}/storage/docker/registry/v2/repositories`;
  if (name === "control-untag") {
    // the control: a kept index loses its tags (what a clean-up that deletes a tagged index's children does), so its children are untagged parts to the collection
    await must(["sh", "-c", `rm -rf ${repos}/oci-database-base/_manifests/tags/18 ${repos}/oci-database-base/_manifests/tags/keep-*`]);
    // the expectation stays as it was: those parts are still to be kept, so the read back must fail
  }
  if (name === "prune") await assertOurs(reg);
  const gc = name === "prune" ? await enginePrune(cfg, `${work}/bin`, w) : await engineGc(cfg, `${work}/bin`);
  if (name === "prune") await assertOurs(reg);
  if (name === "prune") { await stopRegistry(reg); log(`(the engine's restart of the registry, which the fake kubectl does not make, is made here: the process is restarted)`); }
  const gcRegistry = await Deno.readTextFile(`${work}/registry-gc.log`).catch(() => ""); // the registry's own lines of the collection (prune only)
  await Deno.mkdir(`${OUT}`, { recursive: true }); await Deno.writeTextFile(`${OUT}/${name}-gc.log`, gc.out + gcRegistry);
  // The registry itself must have said that it collected (its summary line): an exit 0 with no word of it is not a collection that ran.
  const ranSummary = /\d+ blobs marked, \d+ blobs and \d+ manifests eligible for deletion/.test(gc.out + gcRegistry);
  if (!ranSummary) log("WRONG: the collection ended with exit " + gc.code + " but the registry printed no summary line (blobs marked, eligible for deletion): it did not run");
  log(`engine collection (registry.nu gc-script${name === "prune" ? ", without the flag" : ", with --delete-untagged put back"}): exit ${gc.code}`);
  log((gc.out + gcRegistry).split("\n").filter((l) => /blobs marked|failed|error|fatal|eligible for deletion: sha|manifest eligible/i.test(l)).slice(0, 8).join("\n"));
  log(`after:  ${await inventory()}`);
  reg = await startRegistry(cfg); // restarted: the descriptor cache is empty, so a missing blob cannot be vouched for
  let blobGone = "";
  if (name === "control-blob") {
    // the control: after a correct collection one layer of a kept child is missing from disk
    const k = w.kept[1]; const m = JSON.parse(new TextDecoder().decode((await get(`/v2/${k.repo}/manifests/${k.digest}`, ACCEPT)).body));
    const d = m.layers[2].digest as string; blobGone = d;
    await Deno.remove(`${work}/storage/docker/registry/v2/blobs/sha256/${d.slice(7, 9)}/${d.slice(7)}/data`);
    await stopRegistry(reg); reg = await startRegistry(cfg);
    log(`control: layer ${d.slice(0, 19)} of ${k.name} deleted from disk after the collection, registry restarted`);
  }
  // A self-test of the checks: PROOF_DAMAGE damages the registry's storage on purpose after the collection, so that a scenario must fail.
  //   layer: a layer of the image tagged `release` is deleted from disk; tag: the tag `release` is deleted from disk.
  if (DAMAGE) {
    const rel = w.kept.find((k) => k.name.endsWith(":release"))!;
    if (DAMAGE === "layer") {
      const m = JSON.parse(new TextDecoder().decode((await get(`/v2/${rel.repo}/manifests/${rel.digest}`, ACCEPT)).body)); const d = m.layers[1].digest as string;
      await Deno.remove(`${work}/storage/docker/registry/v2/blobs/sha256/${d.slice(7, 9)}/${d.slice(7)}/data`);
    } else await Deno.remove(`${repos}/${rel.repo}/_manifests/tags/release`, { recursive: true });
    await stopRegistry(reg); reg = await startRegistry(cfg);
    log(`DAMAGE applied on purpose (${DAMAGE}) to ${rel.name}: the scenario must fail`);
  }
  if (name === "prune") {
    const tags = async (repo: string) => JSON.parse(new TextDecoder().decode((await get(`/v2/${repo}/tags/list`)).body)).tags ?? [];
    const na = await tags("named-app"), ab = await tags(w.staleKeepTag!.repo);
    log(`prune output: ${gc.out.split("\n").filter((l) => /prune|collection|swept|protected/.test(l)).slice(0, 8).join(" | ")}`);
    log(`named-app tags after: ${na.join(", ")}`);
    log(`stale keep tag ${w.staleKeepTag!.tag} on ${w.staleKeepTag!.repo}: ${ab.includes(w.staleKeepTag!.tag) ? "STILL THERE" : "deleted"}; tag 18 ${ab.includes("18") ? "still there" : "GONE"}`);
  }
  const regLog = await Deno.readTextFile(`${work}/registry.log`).catch(() => ""); // read before the run's folder is removed
  // The tags must be exactly what they should be: after a collection those of before, after the prune those of before without every keep- tag the
  // cluster does not name, and with the keep- tag of each digest it names.
  // (what the seed wrote, not what the disk held before the collection)
  let expectTags: Record<string, string> = { ...SEEDED };
  if (name === "control-untag") expectTags = Object.fromEntries(Object.entries(SEEDED).filter(([k]) => !k.startsWith("oci-database-base:")));
  if (name === "prune") {
    expectTags = Object.fromEntries(Object.entries(SEEDED).filter(([k]) => !k.split(":")[1].startsWith("keep-")));
    for (const ref of w.named ?? []) { const d = ref.split("@")[1]; expectTags[`named-app:${keepTag(d)}`] = d; }
  }
  const tagsAfter = await readTags(repos);
  const tagsOk = same(tagsAfter, expectTags);
  log(`tags after the restart: ${Object.keys(tagsAfter).length}, expected ${Object.keys(expectTags).length}: ${tagsOk ? "the same map of tag to digest" : "DIFFERENT"}`);
  if (!tagsOk) for (const k of new Set([...Object.keys(tagsAfter), ...Object.keys(expectTags)])) if (tagsAfter[k] !== expectTags[k]) log(`  TAG ${k}: expected ${expectTags[k]?.slice(0, 19)}, found ${tagsAfter[k]?.slice(0, 19)}`);
  await assertOurs(reg);
  const rb = await readBack(w);
  await assertOurs(reg); // still our registry that answered the read back
  log(`read back after restart: ${rb.checked.manifests} manifests and ${rb.checked.blobs} blobs (${(rb.checked.bytes / 1e6).toFixed(1)} MB), each hashed to the digest it was asked by: ${rb.failures.length} failure(s)`);
  for (const f of rb.failures.slice(0, 16)) log("  FAIL", f.text);
  const gone = await goneCheck(w);
  log(`untagged parts: ${gone.length === 0 ? "all gone" : gone.length + " NOT gone"}`); for (const g of gone.slice(0, 8)) log("  NOT GONE", g);
  // the revision link that has no blob is not read: its file stays, and the registry answers 404 for it
  let brokenOk = true;
  for (const b of w.broken) {
    const r = await get(`/v2/${b.repo}/manifests/${b.digest}`, ACCEPT);
    const link = await Deno.stat(`${repos}/${b.repo}/_manifests/revisions/sha256/${b.digest.slice(7)}/link`).then(() => "still there", () => "removed");
    if (link !== "still there" || r.status !== 404) brokenOk = false;
    log(`broken revision link ${b.digest.slice(0, 15)} (${b.tagged ? "tagged" : "untagged"}): link ${link}; GET answers ${r.status}${link === "still there" && r.status === 404 ? "" : " (WRONG: the link stays and the answer is 404)"}`);
  }
  if (Deno.args.includes("--keep-running")) {
    const idx = w.kept.filter((k) => k.name.endsWith("(index)")); // every index the seed keeps, the untagged twin of another repository's index too
    await Deno.writeTextFile(`${OUT}/kept-images-${name}.tsv`, idx.map((k) => `${k.repo}\t${k.digest}`).join("\n") + "\n"); log(`registry left running on :${PORT}, pid ${reg.child?.pid ?? "container proof-reg"}`); } else await stopRegistry(reg);
  if (Deno.args.includes("--keep") || Deno.args.includes("--keep-running")) log(`kept at ${work}`); else await Deno.remove(work, { recursive: true });
  let ok = false;
  if (name === "prune") {
    ok = brokenOk && ranSummary && gc.code === 0 && rb.failures.length === 0 && gone.length === 0 && tagsOk;
    // Every delete by digest the engine made, read from the registry's own access log. Expected answers: 202 for each revision no tag of its
    // repository reaches, and 404 for exactly two: the engine's test delete of a digest no repository has (how it asks whether deletes are
    // enabled), and the revision link that has no blob (nothing to delete: the registry cannot read it).
    const log2 = regLog;
    const dels = log2.split("\n").filter((l) => /http\.request\.method"?[=:]"?DELETE/.test(l) && /\/manifests\/sha256:/.test(l) && /http\.response\.status/.test(l)).map((l) => ({ uri: l.match(/(\/v2\/[^"\s]+\/manifests\/sha256:[0-9a-f]{64})/)![1], status: Number(l.match(/http\.response\.status"?[=:]\s*"?(\d+)/)![1]) }));
    const not202 = dels.filter((d) => d.status !== 202).map((d) => `${d.status} ${d.uri.split("/").pop()}`).sort();
    const zero = `404 sha256:${"0".repeat(64)}`, broken = `404 sha256:${BROKEN}`;
    const want404 = [zero, broken].sort();
    const deleted = new Set(dels.filter((d) => d.status === 202).map((d) => d.uri.replace(/^\/v2\//, "")));
    const expected = new Set(w.gone.map((g) => `${g.repo}/manifests/${g.digest}`));
    const missed = [...expected].filter((e) => !deleted.has(e)), extra = [...deleted].filter((e) => !expected.has(e));
    log(`deletes by digest in the registry's log: ${dels.length}, ${deleted.size} answered 202; not 202: ${not202.join(", ")}; expected 404s: the test delete and the link with no blob`);
    log(`202s that are not an untagged part of the seed: ${extra.length}; untagged parts of the seed not deleted by digest: ${missed.length}`);
    if (JSON.stringify(not202) !== JSON.stringify(want404) || deleted.size === 0) { ok = false; log("  WRONG: the answers to the deletes are not 202 except the two expected 404s"); }
    if (missed.length > 0) { ok = false; for (const e of missed.slice(0, 5)) log("  WRONG: an untagged part of the seed was not deleted by digest:", e); }
    if (extra.length > 0) { ok = false; for (const e of extra.slice(0, 5)) log("  WRONG: deleted but the seed says it is kept:", e); }
  }
  if (name === "main" || name === "brokentag") ok = brokenOk && ranSummary && gc.code === 0 && rb.failures.length === 0 && gone.length === 0 && tagsOk;
  if (name === "brokentag") log(`result: collection exit ${gc.code}; kept parts ${rb.failures.length === 0 ? "all read back" : "NOT all read back"}; untagged parts ${gone.length === 0 ? "gone" : "left in place"}`);
  // The parts that must not read, as repo, digest and status (404), set against what read back as an exact set: not one more, not one fewer.
  const exactly = (want: Array<{ repo: string; digest: string }>) => {
    const a = new Set(rb.failures.map(failKey)), b = new Set(want.map((x) => failKey({ ...x, status: 404 })));
    const missing = [...b].filter((x) => !a.has(x)), extra = [...a].filter((x) => !b.has(x));
    for (const m of missing.slice(0, 5)) log("  EXPECTED TO FAIL BUT DID NOT:", m.slice(0, 100));
    for (const e of extra.slice(0, 5)) log("  FAILED BUT NOT EXPECTED TO:", e.slice(0, 100));
    log(`  expected ${b.size} part(s) (repository, digest, 404); read back failed on ${rb.failures.length}`);
    return rb.failures.length === a.size && missing.length === 0 && extra.length === 0;
  };
  if (name === "twin-early") {
    // The break is the eight blobs (config and layers, each once) of the three images the early twin repository holds, all 404 there, in that repository
    // alone, while their manifests still answer 200; nothing else fails.
    const found = exactly(w.twinBlobs.map((digest) => ({ repo: "a-early-twin", digest })));
    ok = brokenOk && ranSummary && gc.code === 0 && found && w.twinBlobs.length === 8 && gone.length === 0 && tagsOk;
    log(`finding: the early twin's ${w.twinBlobs.length} blobs are exactly the ${rb.failures.length} unreadable parts, all 404, in no other repository; untagged parts ${gone.length === 0 ? "gone" : "NOT gone"}: ${ok ? "yes" : "NO"}`);
  }
  if (name.startsWith("control")) {
    // A control must show its own failure and nothing else: the collection ends well, every untagged part is gone, the tags are as they should be,
    // and exactly the expected parts are unreadable, as the seed says them.
    let losses = false;
    // untag: the OCI index that lost its tags, its two children and its attestation (the four manifests the seed kept for it)
    if (name === "control-untag") losses = exactly(w.kept.filter((k) => k.repo === "oci-database-base"));
    // blob: the one layer deleted from disk, in each repository whose `:18` index reaches it
    if (name === "control-blob") losses = exactly(w.pg18Repos.map((repo) => ({ repo, digest: blobGone })));
    // v2: every manifest the seed keeps that no tag reaches directly (the children of the tagged indexes, and the untagged twin with its children)
    if (name === "control-v2") { const tagged = new Set(Object.entries(SEEDED).map(([k, d]) => `${k.split(":")[0]}@${d}`)); losses = exactly(w.kept.filter((k) => !tagged.has(`${k.repo}@${k.digest}`))); }
    ok = brokenOk && ranSummary && gc.code === 0 && gone.length === 0 && tagsOk && losses;
    log(`control ${name}: ${rb.failures.length} unreadable part(s); exactly the expected losses: ${losses ? "yes" : "NO"}; collection exit ${gc.code}; untagged parts ${gone.length === 0 ? "gone" : "NOT gone"}`);
  }
  log(`scenario ${name}: ${ok ? "OK" : "WRONG"}`);
  return ok;
}

const flags = Deno.args.filter((a) => a.startsWith("--")), names = Deno.args.filter((a) => !a.startsWith("--"));
const which = names[0] ?? "all";
if (names.length > 1 || flags.some((f) => f !== "--keep" && f !== "--keep-running") || (which !== "all" && !SCENARIOS.includes(which))) {
  console.error(`proof.ts: refused, "${Deno.args.join(" ")}" is not [${SCENARIOS.join("|")}|all] with --keep or --keep-running`); Deno.exit(2);
}
let all = true;
for (const s of which === "all" ? SCENARIOS : [which]) all = (await scenario(s)) && all;
Deno.exit(all ? 0 : 1);
