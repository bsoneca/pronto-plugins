// The graph of a repository of pronto apps, read from git (README.md):
//   deno run -A cli.ts graph [--repo .]                       the nodes and edges, as JSON
//   deno run -A cli.ts affected <base> <head> [--repo .]      the apps a change reaches: {apps, unclaimed}
//   deno run -A cli.ts affected --files <file>... [--repo .]  the same for a list of changed files
//   deno run -A cli.ts key <node> [part] [--ci-files <path>...] [--repo .]
//                                                             a part's pass key: a hash of the git trees of
//                                                             what its node reads, and of the CI's own files
// It reads the commit (HEAD, or the refs named), never the working tree. The repository's
// `.github/graph.json` (schema.cue) says how each part reads the graph and which files are inert.
import { affected, extract, extractLink, keyInputs, link, pathOf, read, unowned, VERSION } from "./graph.js";
import { createHash } from "node:crypto";

type Spec = { parts?: Record<string, { except?: string[]; plus?: string[] }>; inert?: string[] };
type Extracted = { refs: string[]; generated: string[] };
type Entry = { mode: string; sha: string };

const dec = new TextDecoder();
const enc = new TextEncoder();

async function git(repo: string, args: string[], stdin?: Uint8Array | string): Promise<Uint8Array> {
  const child = new Deno.Command("git", { args: ["-C", repo, ...args], stdin: stdin === undefined ? "null" : "piped", stdout: "piped", stderr: "piped" }).spawn();
  if (stdin !== undefined) {
    const w = child.stdin.getWriter();
    await w.write(typeof stdin === "string" ? enc.encode(stdin) : stdin);
    await w.close();
  }
  const out = await child.output();
  if (!out.success) throw new Error(`git ${args.join(" ")}: ${dec.decode(out.stderr).trim()}`);
  return out.stdout;
}
const gitText = async (repo: string, args: string[], stdin?: string) => dec.decode(await git(repo, args, stdin));

// The graph core's identity: git's hash of graph.js as it is, with its VERSION, so a key and a cache
// entry made by another reading of the references are never taken for this one's.
const blobHash = (text: string) => createHash("sha1").update(`blob ${enc.encode(text).length}\0`).update(text).digest("hex");
const core = `${VERSION}-${blobHash(await Deno.readTextFile(new URL("./graph.js", import.meta.url)))}`;

// Every tracked file of a commit, with its mode and blob.
async function tree(repo: string, ref: string): Promise<Map<string, Entry>> {
  const files = new Map<string, Entry>();
  for (const rec of (await gitText(repo, ["ls-tree", "-r", "-z", ref])).split("\0")) {
    const m = rec.match(/^(\d+) \w+ ([0-9a-f]+)\t(.*)$/s);
    if (m) files.set(m[3], { mode: m[1], sha: m[2] });
  }
  return files;
}

// The texts of blobs, in one `git cat-file --batch`.
async function blobs(repo: string, shas: string[]): Promise<Map<string, string>> {
  const got = new Map<string, string>();
  if (!shas.length) return got;
  const out = await git(repo, ["cat-file", "--batch"], shas.join("\n") + "\n");
  let at = 0;
  for (const sha of shas) {
    const nl = out.indexOf(10, at);
    const [, type, size] = dec.decode(out.subarray(at, nl)).split(" ");
    if (type === "missing") throw new Error(`git: no blob ${sha}`);
    got.set(sha, dec.decode(out.subarray(nl + 1, nl + 1 + Number(size))));
    at = nl + 1 + Number(size) + 1;
  }
  return got;
}

// The scan of a node by its git tree is kept in ~/.cache/pronto/graph (PRONTO_GRAPH_CACHE), one file
// for each (node, tree, graph core): what extract made of each file of the node. What a file refers to
// depends on where it is (`../x` resolves from its folder), so two nodes with one tree keep one file each.
// Unwritable, or an entry that does not hold every file of the node: no cache, the node is scanned again.
const cacheDir = Deno.env.get("PRONTO_GRAPH_CACHE") ?? `${Deno.env.get("HOME") ?? "/tmp"}/.cache/pronto/graph`;
async function cached(node: string, tree: string, own: string[], make: () => Promise<Record<string, Extracted>>): Promise<Record<string, Extracted>> {
  const file = `${cacheDir}/${node.replaceAll("/", "_")}-${tree}-${core}.json`;
  try {
    const got = JSON.parse(await Deno.readTextFile(file));
    if (own.every((p) => Array.isArray(got[p]?.refs))) return got;
  } catch { /* none, or unreadable: made again */ }
  const made = await make();
  try {
    await Deno.mkdir(cacheDir, { recursive: true });
    const tmp = `${file}.${crypto.randomUUID()}`;
    await Deno.writeTextFile(tmp, JSON.stringify(made));
    await Deno.rename(tmp, file);
  } catch { /* the cache is a convenience */ }
  return made;
}

// A symlink's blob is its target; a submodule's entry is no blob at all.
const LINK = "120000";
const SUBMODULE = "160000";
const extractEntry = (p: string, e: Entry, text: string): Extracted => (e.mode === LINK ? extractLink(p, text) : extract(p, text));

// The graph of a commit, with its tracked files.
async function load(repo: string, ref: string) {
  const files = await tree(repo, ref);
  const paths = [...files.keys()];
  const apps = paths.filter((p) => /^apps\/[^/]+\/saytw$/.test(p) && files.get(p)!.mode === "100755").map((p) => p.split("/")[1]);
  const links = new Set(paths.filter((p) => files.get(p)!.mode === LINK));
  const have = new Map<string, Extracted>();
  const folders = new Set<string>();
  for (const p of paths) {
    const [top, name, ...rest] = p.split("/");
    if (rest.length && ((top === "apps" && apps.includes(name)) || top === "plugins")) folders.add(`${top}/${name}`);
  }
  const none: Extracted = { refs: [], generated: [] };
  for (const dir of folders) {
    const treeSha = (await gitText(repo, ["rev-parse", `${ref}:${dir}`])).trim();
    const own = paths.filter((p) => p.startsWith(`${dir}/`) && files.get(p)!.mode !== SUBMODULE && (links.has(p) || read(p)));
    const found = await cached(dir, treeSha, own, async () => {
      const text = await blobs(repo, own.map((p) => files.get(p)!.sha));
      return Object.fromEntries(own.map((p) => [p, extractEntry(p, files.get(p)!, text.get(files.get(p)!.sha)!)]));
    });
    for (const p of own) have.set(p, found[p]);
  }
  // A file named from outside a node is read when something names it: link is run until no file it asks for is missing.
  for (;;) {
    const need = new Set<string>();
    const graph = link(paths, (p: string) => have.get(p) ?? (need.add(p), none), { apps, links });
    if (!need.size) return { graph, files };
    const list = [...need].filter((p) => files.get(p)!.mode !== SUBMODULE);
    const text = await blobs(repo, list.map((p) => files.get(p)!.sha));
    for (const p of list) have.set(p, extractEntry(p, files.get(p)!, text.get(files.get(p)!.sha)!));
    for (const p of need) if (!have.has(p)) have.set(p, none);
  }
}

// The commit a ref names, or the end of the command: a ref is never passed to git as it is typed.
async function commitOf(repo: string, ref: string): Promise<string> {
  try { return (await gitText(repo, ["rev-parse", "--verify", "--end-of-options", `${ref}^{commit}`])).trim(); } catch { return fail(`${ref} is not a commit`); }
}

// A commit without .github/graph.json reads the defaults; one whose file git cannot show or whose JSON does not
// parse fails, never keyed or judged by the defaults in its place.
async function spec(repo: string, ref: string): Promise<Spec> {
  const path = ".github/graph.json";
  if (!(await gitText(repo, ["ls-tree", "--full-tree", "--name-only", ref, "--", path])).trim()) return {};
  const text = await gitText(repo, ["show", `${ref}:${path}`]);
  let value: unknown;
  try { value = JSON.parse(text); } catch (e) { return fail(`${path} at ${ref.slice(0, 12)} is not JSON: ${(e as Error).message}`); }
  if (value === null || typeof value !== "object" || Array.isArray(value)) return fail(`${path} at ${ref.slice(0, 12)} is not an object`);
  // A part's paths are written as git names them (`scripts`, not `scripts/` or `./scripts`): `key` would resolve
  // either, but a file list matched against them would silently miss what is under one.
  for (const [name, p] of Object.entries((value as Spec).parts ?? {}))
    for (const e of [...(p?.except ?? []), ...(p?.plus ?? [])])
      if (!clean(e)) return fail(`${path}: part ${name} names ${JSON.stringify(e)}; write a path as git names it, from the root, or "."`);
  return value as Spec;
}

const clean = (p: unknown) => p === "." || (typeof p === "string" && /^[^/]+(\/[^/]+)*$/.test(p) && !/(^|\/)\.\.?(\/|$)/.test(p));

// The values of a flag that takes a list (up to the next flag), and the arguments left.
function split(args: string[], flag: string): [string[], string[]] {
  const at = args.indexOf(flag);
  if (at < 0) return [[], args];
  let end = at + 1;
  while (end < args.length && !args[end].startsWith("--")) end++;
  return [args.slice(at + 1, end), [...args.slice(0, at), ...args.slice(end)]];
}

const fail = (msg: string): never => { console.error(`graph: ${msg}`); Deno.exit(2); };
const usage = () => fail("usage: graph | affected <base> <head> | affected --files <file>... | key <node> [part] [--ci-files <path>...] | inputs <node> [part] [--outside] [-z]  [--repo <dir>]");

// The node a part names and the repository's parts at HEAD. A repository that names its parts names every one:
// an unknown part (a typo in the caller) would read the bare closure and drop the part's own reading (a
// `plus: ["."]`), so it fails rather than key quietly.
async function partOf(name: string, part: string) {
  const head = await commitOf(repo, "HEAD");
  const { graph, files } = await load(repo, head);
  const node = [name, `app:${name}`, `plugin:${name}`].find((n) => graph.nodes[n]) ?? fail(`no node ${name}`);
  const parts = await spec(repo, head);
  if (part && parts.parts && !Object.hasOwn(parts.parts, part)) fail(`no part ${part} in .github/graph.json`);
  return { head, graph, files, node, parts };
}

let args = [...Deno.args];
let repoFlag: string[];
[repoFlag, args] = split(args, "--repo");
const repo = repoFlag[0] ?? ".";
const [cmd, ...rest] = args;

if (cmd === "graph") {
  console.log(JSON.stringify((await load(repo, await commitOf(repo, "HEAD"))).graph, null, 2));
} else if (cmd === "affected") {
  const [files, more] = split(rest, "--files");
  if (more.length !== 2 && !(more.length === 0 && files.length)) usage();
  const refs = await Promise.all((more.length === 2 ? more : ["HEAD"]).map((r) => commitOf(repo, r)));
  const changed = more.length === 2 ? (await gitText(repo, ["diff", "--name-only", "--no-renames", "-z", refs[0], refs[1], "--"])).split("\0").filter(Boolean) : files;
  // A path is held by the graph of the commit that has it: a deleted file by the base's, an added one by the head's.
  // It is unclaimed only when no graph holds it, and then every app of either is affected.
  const graphs = (await Promise.all(refs.map((r) => load(repo, r)))).map((l) => l.graph);
  // A change may not widen `inert` to hide itself: only a glob both commits say counts.
  const lists = await Promise.all(refs.map(async (r) => (await spec(repo, r)).inert ?? []));
  const inert = lists.reduce((a, b) => a.filter((g) => b.includes(g)));
  const held = (g: typeof graphs[0], p: string) => !affected(g, [p], inert).unclaimed.length;
  const unclaimed = changed.filter((p) => graphs.every((g) => !held(g, p)));
  const results = graphs.map((g) => affected(g, changed.filter((p) => held(g, p)), inert));
  const named = (g: typeof graphs[0]) => Object.keys(g.nodes).filter((n) => n.startsWith("app:")).map((n) => n.slice(4));
  const apps = unclaimed.length ? graphs.flatMap(named) : results.flatMap((r) => r.apps);
  console.log(JSON.stringify({ apps: [...new Set(apps)].sort(), unclaimed: unclaimed.sort() }, null, 2));
} else if (cmd === "key") {
  const [ci, more] = split(rest, "--ci-files");
  const [name, part = ""] = more;
  if (!name) usage();
  const { head, graph, files, node, parts } = await partOf(name, part);
  const inputs = [...keyInputs(graph, node, part, parts), ...ci];
  const trees = (await gitText(repo, ["rev-parse", ...inputs.map((p) => (p === "." ? `${head}^{tree}` : `${head}:${p}`))])).split("\n");
  const lines = inputs.map((p, i) => `${p} ${trees[i]}\n`);
  // The part's own reading (its except and plus) and the graph core's are folded in as lines too.
  const mine = parts.parts?.[part] ?? {};
  lines.push(`part ${part} ${JSON.stringify({ except: [...(mine.except ?? [])].sort(), plus: [...(mine.plus ?? [])].sort() })}\n`, `graph ${core}\n`);
  // A tracked file that no node holds and no inert glob matches may be read by anything the graph cannot see
  // (a path built at run time, a folder, a symlink's far end): its blob moves every key, as it makes every app due.
  for (const p of unowned(graph, [...files.keys()], parts.inert ?? [])) lines.push(`unowned ${p} ${files.get(p)!.sha}\n`);
  console.log((await gitText(repo, ["hash-object", "--stdin"], lines.sort().join(""))).trim());
} else if (cmd === "inputs") {
  // The tracked files a part of <node> reads, one per line from the repository's root (NUL-separated with -z), for a
  // tool that keys a result by naming files (bayt run-stamp's pipeline paths, which hashes files and does not walk
  // folders): every file under the part's key inputs, and every unowned file, as `key` folds them. --outside leaves
  // out the node's own folder, for a caller whose tool hashes all of it.
  const flags = ["--outside", "-z"];
  const [name, part = ""] = rest.filter((a) => !flags.includes(a));
  if (!name) usage();
  const { graph, files, node, parts } = await partOf(name, part);
  const roots = keyInputs(graph, node, part, parts);
  if (roots.includes(".")) fail(`part ${part} reads the whole tree: key it by the commit's tree, not by its files`);
  const own = rest.includes("--outside") ? pathOf(graph, node) : undefined;
  const under = (p: string, r: string) => p === r || p.startsWith(`${r}/`);
  // A root that holds no tracked file is a `plus` naming nothing (key fails on it too) or a submodule, whose
  // pointer a file list cannot carry.
  for (const r of roots) if (![...files.keys()].some((p) => under(p, r))) fail(`${r} holds no tracked file: inputs cannot list it`);
  const out = new Set<string>();
  for (const p of files.keys()) if (roots.some((r) => under(p, r)) && !(own && under(p, own))) out.add(p);
  for (const p of unowned(graph, [...files.keys()], parts.inert ?? [])) out.add(p);
  const list = [...out].sort();
  if (rest.includes("-z")) await Deno.stdout.write(new TextEncoder().encode(list.map((p) => `${p}\0`).join("")));
  else console.log(list.join("\n"));
} else usage();
