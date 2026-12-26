// Proof for PRONTO-5059: the node engine's own registry collection (`registry garbage-collect --delete-untagged`) on a local registry
// of the same version and config keeps every part of every tagged multi-part image.
//
//   deno run -A proof.ts <scenario> [--keep]
//     scenario: main | brokentag | control-untag | control-blob | control-v2 | twin-early | prune | all
//
// Needs: ./bin/registry (distribution v3.0.0), the rootfs-*.tar files (crane export of a multi-arch image), nu for the engine's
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
// PROOF_DOCKER=<docker context>: the registry is the image the node runs, in that context's engine, instead of the host process.
const DCTX = Deno.env.get("PROOF_DOCKER") ?? "";
const IMAGE = Deno.env.get("PROOF_IMAGE") ?? "registry:3.0.0"; // pin it by digest for a run that must be the image a node runs

const sha = (b: Uint8Array | string) => encodeHex(new Uint8Array(crypto.subtle.digestSync("SHA-256", typeof b === "string" ? new TextEncoder().encode(b) : b)));
const enc = (s: string) => new TextEncoder().encode(s);
const log = (...a: unknown[]) => console.log(...a);

// Media types as the live indexes have them (a Docker manifest list over Docker v2 images), and an OCI index with an attestation child.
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
type Reg = { child?: Deno.ChildProcess };
let work = "";
let V2 = false;
const configFor = (hostRoot: string) => { const root = DCTX ? "/var/lib/registry" : hostRoot; return `# the live registry's config.yml, with this run's storage folder and ports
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
async function startRegistry(cfg: string): Promise<Reg> {
  if (DCTX) {
    await docker("rm", "-f", "proof-reg");
    const r = await docker("run", "-d", "--name", "proof-reg", "-p", `127.0.0.1:${PORT}:5000`, "-v", `${work}/storage:/var/lib/registry`, "-v", `${cfg}:/etc/distribution/config.yml:ro`, "-e", "REGISTRY_STORAGE_DELETE_ENABLED=true", IMAGE);
    if (r.code !== 0) throw new Error(`docker run: ${r.err}`);
    for (let i = 0; i < 150; i++) { try { const q = await fetch(`${BASE}/v2/`); await q.body?.cancel(); if (q.status === 200) return {}; } catch { /* not yet */ } await new Promise((x) => setTimeout(x, 200)); }
    throw new Error("registry container did not answer");
  }
  // the live deployment's two env overrides: the address and the delete switch
  // the registry's own log (its access lines carry each request's method, path and status) is kept in the run's folder
  const child = new Deno.Command("sh", { args: ["-c", 'exec "$0" serve "$1" >> "$2" 2>&1', REGISTRY, cfg, `${work}/registry.log`], env: { REGISTRY_HTTP_ADDR: `127.0.0.1:${PORT}`, REGISTRY_STORAGE_DELETE_ENABLED: "true" }, stdout: "null", stderr: "null" }).spawn();
  for (let i = 0; i < 100; i++) {
    try { const r = await fetch(`${BASE}/v2/`); await r.body?.cancel(); if (r.status === 200) return { child }; } catch { /* not yet */ }
    await new Promise((r) => setTimeout(r, 100));
  }
  throw new Error("registry did not start");
}
async function stopRegistry(r: Reg) { if (DCTX) { const l = await docker("logs", "proof-reg"); await Deno.writeTextFile(`${work}/registry.log`, l.out + l.err, { append: true }); await docker("rm", "-f", "proof-reg"); return; } r.child!.kill("SIGTERM"); await r.child!.status; }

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
async function putManifest(repo: string, ref: string, type: string, body: string): Promise<string> {
  const r = await fetch(`${BASE}/v2/${repo}/manifests/${ref}`, { method: "PUT", body, headers: { "content-type": type } });
  if (r.status !== 201) throw new Error(`manifest ${repo}:${ref}: ${r.status} ${await r.text()}`);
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
type Img = { digest: string; arch: Arch; manifest: string; layers: string[] };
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
  return { digest, arch, manifest, layers: layerDigests };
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
type World = { named?: string[]; staleKeepTag?: { repo: string; tag: string }; kept: Kept[]; gone: Array<{ repo: string; digest: string; name: string }>; goneBlobs: string[]; broken: Array<{ repo: string; digest: string; tagged: boolean }> };
const BROKEN = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef";

async function seed(opts: { brokenTagged: boolean; earlyTwin?: boolean; prune?: boolean }): Promise<World> {
  const w: World = { kept: [], gone: [], goneBlobs: [], broken: [] };
  const keptIndex = (repo: string, name: string, digest: string, imgs: Img[]) => {
    w.kept.push({ repo, digest, name: `${name} (index)` });
    for (const i of imgs) w.kept.push({ repo, digest: i.digest, platform: i.arch, name: `${name} (${i.arch} child)` });
  };
  // The Postgres-base shape: a Docker manifest list of two Docker v2 images, no tag of its own on the children.
  const pair = async (repo: string, extras: string[]) => [await pushImage(repo, "amd64", extras, DOCKER, null), await pushImage(repo, "arm64", extras, DOCKER, null)];
  // The same index in three repositories, tagged 18 and by its keep- tag.
  for (const repo of ["aprende-database-base", "brawl-chess-database-base", "studio-database-base"]) {
    const imgs = await pair(repo, ["pg-18-a", "pg-18-b"]);
    const digest = await pushIndex(repo, DOCKER, imgs, null);
    await tag(repo, digest, DOCKER.list, "18"); await tag(repo, digest, DOCKER.list, keepTag(digest));
    keptIndex(repo, `${repo}:18`, digest, imgs);
  }
  // A second index: tagged by its keep- tag alone in one repository, untagged (with untagged children) in another, as live.
  {
    const repo = "brawl-chess-database-base", other = "studio-database-base";
    const imgs = await pair(repo, ["pg-17-a"]); const digest = await pushIndex(repo, DOCKER, imgs, null);
    await tag(repo, digest, DOCKER.list, keepTag(digest)); keptIndex(repo, `${repo} keep- tag only`, digest, imgs);
    const imgs2 = await pair(other, ["pg-17-a"]); const d2 = await pushIndex(other, DOCKER, imgs2, null);
    if (d2 !== digest) throw new Error("the same index must have the same digest in both repositories");
    keptIndex(other, `${other} untagged twin of a kept index`, d2, imgs2);
  }
  // An untagged index next to a kept one, sharing the base layer and one extra layer with it; and plain untagged images.
  {
    const repo = "aprende-database-base";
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
  // An ordinary app: the live image, the older one kept by a keep- tag, two untagged older ones, and a revision link whose blob is gone.
  {
    const repo = "aprende-auth";
    const live = await pushImage(repo, "amd64", ["auth-live"], DOCKER, "release"); await tag(repo, live.digest, DOCKER.image, keepTag(live.digest));
    const older = await pushImage(repo, "amd64", ["auth-older"], DOCKER, null); await tag(repo, older.digest, DOCKER.image, keepTag(older.digest));
    w.kept.push({ repo, digest: live.digest, platform: "amd64", name: `${repo}:release` }, { repo, digest: older.digest, platform: "amd64", name: `${repo} keep- tag only` });
    for (const n of ["auth-old1", "auth-old2"]) { const g = await pushImage(repo, "amd64", [n], DOCKER, null); w.gone.push({ repo, digest: g.digest, name: `${repo} untagged ${n}` }); w.goneBlobs.push(g.layers[1]); }
    // The link file alone, as a push that died leaves one: no blob of that digest anywhere; untagged, and in the `brokentag` run also tagged.
    const m = `${work}/storage/docker/registry/v2/repositories/${repo}/_manifests`;
    await Deno.mkdir(`${m}/revisions/sha256/${BROKEN}`, { recursive: true }); await Deno.writeTextFile(`${m}/revisions/sha256/${BROKEN}/link`, `sha256:${BROKEN}`);
    w.broken.push({ repo, digest: `sha256:${BROKEN}`, tagged: opts.brokenTagged });
    if (opts.brokenTagged) {
      await Deno.mkdir(`${m}/tags/broken/current`, { recursive: true }); await Deno.writeTextFile(`${m}/tags/broken/current/link`, `sha256:${BROKEN}`);
      await Deno.mkdir(`${m}/tags/broken/index/sha256/${BROKEN}`, { recursive: true }); await Deno.writeTextFile(`${m}/tags/broken/index/sha256/${BROKEN}/link`, `sha256:${BROKEN}`);
    }
  }
  // An untagged twin of a kept index and of a kept plain image in a repository that is visited BEFORE the repositories that tag them:
  // the registry visits repositories in sorted order and works out each repository's layer links to delete from what is marked so far.
  if (opts.earlyTwin) {
    const repo = "a-early-twin";
    const imgs = await pair(repo, ["pg-18-a", "pg-18-b"]); const ix = await pushIndex(repo, DOCKER, imgs, null);
    const plain = await pushImage(repo, "amd64", ["auth-live"], DOCKER, null);
    keptIndex(repo, `${repo} untagged twin of a kept index`, ix, imgs);
    w.kept.push({ repo, digest: plain.digest, platform: "amd64", name: `${repo} untagged twin of ${"aprende-auth"}:release` });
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
    const l1 = await fetch(`${BASE}/v2/aprende-database-base/manifests/18`, { headers: { accept: DOCKER.list } }); await tag("aprende-database-base", `sha256:${sha(await l1.text())}`, DOCKER.list, "keep-0123456789abcdef");
    w.staleKeepTag = { repo: "aprende-database-base", tag: "keep-0123456789abcdef" };
    // from here the cluster names only what is above: the other keep- tags the seed wrote are stale, so what they alone kept goes
    for (const k of w.kept.filter((k) => /keep- tag only|untagged twin of a kept index/.test(k.name))) { w.gone.push({ repo: k.repo, digest: k.digest, name: k.name }); }
    w.kept = w.kept.filter((k) => !/keep- tag only|untagged twin of a kept index/.test(k.name));
  }
  return w;
}

// The engine's own collection: its script (registry.nu gc-script) and flags, run on the host against this registry.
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
  // In the container the engine's script runs on the host and its `registry` is the node's image: the engine's own collection, inside that image.
  const shim = DCTX
    ? `#!/bin/sh\nexec docker --context ${DCTX} run --rm --entrypoint registry -v ${work}/storage:/var/lib/registry -v ${cfg}:/etc/distribution/config.yml:ro ${IMAGE} "$@"\n`
    : `#!/bin/sh\nfor a; do case "$a" in /etc/distribution/config.yml) a=${cfg};; esac; set -- "$@" "$a"; shift; done\nexec ${REGISTRY} "$@"\n`;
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
async function readBack(w: World): Promise<{ checked: { manifests: number; blobs: number; bytes: number }; failures: string[] }> {
  const failures: string[] = []; const seen = new Set<string>(); const c = { manifests: 0, blobs: 0, bytes: 0 };
  const blob = async (repo: string, d: string, what: string) => {
    const k = `${repo}|${d}`; if (seen.has(k)) return; seen.add(k);
    const r = await get(`/v2/${repo}/blobs/${d}`);
    if (r.status !== 200) { failures.push(`${repo}: ${what} ${d.slice(0, 19)}: HTTP ${r.status}`); return; }
    c.blobs++; c.bytes += r.body.length;
    const got = `sha256:${sha(r.body)}`; if (got !== d) failures.push(`${repo}: ${what} ${d.slice(0, 19)}: content hashes to ${got.slice(0, 19)}`);
  };
  const manifest = async (repo: string, d: string, what: string): Promise<void> => {
    const k = `${repo}|m|${d}`; if (seen.has(k)) return; seen.add(k);
    const r = await get(`/v2/${repo}/manifests/${d}`, ACCEPT);
    if (r.status !== 200) { failures.push(`${repo}: ${what} ${d.slice(0, 19)}: HTTP ${r.status}`); return; }
    c.manifests++;
    const got = `sha256:${sha(r.body)}`; if (got !== d) { failures.push(`${repo}: ${what} ${d.slice(0, 19)}: manifest bytes hash to ${got.slice(0, 19)}`); return; }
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

// Scenarios.
async function scenario(name: string): Promise<boolean> {
  work = await Deno.makeTempDir({ dir: Deno.env.get("PROOF_TMP") ?? HERE, prefix: `run-${name}-` });
  await Deno.mkdir(`${work}/storage`); await Deno.mkdir(`${work}/bin`);
  V2 = name === "control-v2"; REGISTRY = V2 ? REGISTRY_V2 : REGISTRY_V3;
  const cfg = `${work}/config.yml`; await Deno.writeTextFile(cfg, configFor(`${work}/storage`));
  log(`\n=== ${name}   storage ${work}/storage   registry :${PORT}`);
  let reg = await startRegistry(cfg);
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
  const gc = name === "prune" ? await enginePrune(cfg, `${work}/bin`, w) : await engineGc(cfg, `${work}/bin`);
  if (name === "prune") { await stopRegistry(reg); log(`(the engine's restart of the registry, which the fake kubectl does not make, is made here: the process is restarted)`); }
  await Deno.mkdir(`${OUT}`, { recursive: true }); await Deno.writeTextFile(`${OUT}/${name}-gc.log`, gc.out);
  log(`engine collection (registry.nu gc-script${name === "prune" ? ", without the flag" : ", with --delete-untagged put back"}): exit ${gc.code}`);
  log(gc.out.split("\n").filter((l) => /blobs marked|failed|error|fatal|eligible for deletion: sha|manifest eligible/i.test(l)).slice(0, 8).join("\n"));
  log(`after:  ${await inventory()}`);
  reg = await startRegistry(cfg); // restarted: the descriptor cache is empty, so a missing blob cannot be vouched for
  if (name === "control-blob") {
    // the control: after a correct collection one layer of a kept child is missing from disk
    const k = w.kept[1]; const m = JSON.parse(new TextDecoder().decode((await get(`/v2/${k.repo}/manifests/${k.digest}`, ACCEPT)).body));
    const d = m.layers[2].digest as string;
    await Deno.remove(`${work}/storage/docker/registry/v2/blobs/sha256/${d.slice(7, 9)}/${d.slice(7)}/data`);
    await stopRegistry(reg); reg = await startRegistry(cfg);
    log(`control: layer ${d.slice(0, 19)} of ${k.name} deleted from disk after the collection, registry restarted`);
  }
  if (name === "prune") {
    const tags = async (repo: string) => JSON.parse(new TextDecoder().decode((await get(`/v2/${repo}/tags/list`)).body)).tags ?? [];
    const na = await tags("named-app"), ab = await tags(w.staleKeepTag!.repo);
    log(`prune output: ${gc.out.split("\n").filter((l) => /prune|collection|swept|protected/.test(l)).slice(0, 8).join(" | ")}`);
    log(`named-app tags after: ${na.join(", ")}`);
    log(`stale keep tag ${w.staleKeepTag!.tag} on ${w.staleKeepTag!.repo}: ${ab.includes(w.staleKeepTag!.tag) ? "STILL THERE" : "deleted"}; tag 18 ${ab.includes("18") ? "still there" : "GONE"}`);
  }
  const regLog = await Deno.readTextFile(`${work}/registry.log`).catch(() => ""); // read before the run's folder is removed
  const rb = await readBack(w);
  log(`read back after restart: ${rb.checked.manifests} manifests and ${rb.checked.blobs} blobs (${(rb.checked.bytes / 1e6).toFixed(1)} MB), each hashed to the digest it was asked by: ${rb.failures.length} failure(s)`);
  for (const f of rb.failures.slice(0, 12)) log("  FAIL", f);
  const gone = await goneCheck(w);
  log(`untagged parts: ${gone.length === 0 ? "all gone" : gone.length + " NOT gone"}`); for (const g of gone.slice(0, 8)) log("  NOT GONE", g);
  for (const b of w.broken) {
    const r = await get(`/v2/${b.repo}/manifests/${b.digest}`, ACCEPT);
    const link = await Deno.stat(`${repos}/${b.repo}/_manifests/revisions/sha256/${b.digest.slice(7)}/link`).then(() => "still there", () => "removed");
    log(`broken revision link ${b.digest.slice(0, 15)} (${b.tagged ? "tagged" : "untagged"}): link ${link}; GET answers ${r.status}`);
  }
  if (Deno.args.includes("--keep-running")) {
    const idx = w.kept.filter((k) => k.name.endsWith("(index)") && !k.name.includes("untagged twin"));
    await Deno.writeTextFile(`${OUT}/kept-images-${name}.tsv`, idx.map((k) => `${k.repo}\t${k.digest}`).join("\n") + "\n"); log(`registry left running on :${PORT}, pid ${reg.child?.pid ?? "container proof-reg"}`); } else await stopRegistry(reg);
  if (Deno.args.includes("--keep") || Deno.args.includes("--keep-running")) log(`kept at ${work}`); else await Deno.remove(work, { recursive: true });
  let ok = true;
  if (name === "prune") {
    ok = gc.code === 0 && rb.failures.length === 0 && gone.length === 0;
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
  if (name === "main") ok = gc.code === 0 && rb.failures.length === 0 && gone.length === 0;
  if (name === "brokentag") log(`result: collection exit ${gc.code}; kept parts ${rb.failures.length === 0 ? "all read back" : "NOT all read back"}; untagged parts ${gone.length === 0 ? "gone" : "left in place"}`);
  if (name === "twin-early") {
    // The break must appear in the early twin repository, as config/layer blobs of manifests that still answer 200, and in no other repository.
    const inTwin = rb.failures.filter((f) => f.startsWith("a-early-twin:") && / (config|layer) sha256:/.test(f));
    ok = gc.code === 0 && inTwin.length > 0 && inTwin.length === rb.failures.length;
    log(`finding: ${rb.failures.length} unreadable part(s), ${inTwin.length} of them blobs of the early twin's manifests (which still answer 200), none elsewhere: ${ok ? "yes" : "NO"}`);
  }
  if (name === "control-v2") log(`finding: the same seed and the same flag on distribution v2.8.3 (\`registry:2\`): exit ${gc.code}; ${rb.failures.length} kept part(s) unreadable; ${gone.length} untagged part(s) left`);
  else if (name.startsWith("control")) { ok = rb.failures.length > 0 || gone.length > 0 || gc.code !== 0; log(ok ? "control: the check FAILED as it must (a kept part is missing)" : "control: the check did NOT catch it"); }
  log(`scenario ${name}: ${ok ? "OK" : "WRONG"}`);
  return ok;
}

const which = Deno.args.find((a) => !a.startsWith("--")) ?? "all";
let all = true;
for (const s of which === "all" ? ["main", "brokentag", "control-untag", "control-blob", "control-v2", "twin-early", "prune"] : [which]) all = (await scenario(s)) && all;
Deno.exit(all ? 0 : 1);
