// The graph of a repository of pronto apps, read from git (README.md):
//   deno run -A cli.ts graph [--repo .]                       the nodes and edges, as JSON
//   deno run -A cli.ts affected <base> <head> [--repo .]      the apps a change reaches: {apps, unclaimed}
//   deno run -A cli.ts affected --files <file>... [--repo .]  the same for a list of changed files
//   deno run -A cli.ts key <node> [part] [--ci-files <path>...] [--repo .]
//                                                             a part's pass key: a hash of the git trees of
//                                                             what its node reads, and of the CI's own files
// It reads the commit (HEAD, or the refs named), never the working tree. The repository's
// `.github/graph.json` (schema.cue) says how each part reads the graph and which files are inert.
import { affected, extract, keyInputs, link, read, VERSION } from "./graph.js";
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
// for each (tree, graph core): what extract made of each file of the node. Unwritable: no cache.
const cacheDir = Deno.env.get("PRONTO_GRAPH_CACHE") ?? `${Deno.env.get("HOME") ?? "/tmp"}/.cache/pronto/graph`;
async function cached(tree: string, make: () => Promise<Record<string, Extracted>>): Promise<Record<string, Extracted>> {
  const file = `${cacheDir}/${tree}-${core}.json`;
  try { return JSON.parse(await Deno.readTextFile(file)); } catch { /* none, or unreadable: made again */ }
  const made = await make();
  try {
    await Deno.mkdir(cacheDir, { recursive: true });
    const tmp = `${file}.${crypto.randomUUID()}`;
    await Deno.writeTextFile(tmp, JSON.stringify(made));
    await Deno.rename(tmp, file);
  } catch { /* the cache is a convenience */ }
  return made;
}

// The graph of a commit.
async function load(repo: string, ref: string) {
  const files = await tree(repo, ref);
  const paths = [...files.keys()];
  const apps = paths.filter((p) => /^apps\/[^/]+\/saytw$/.test(p) && files.get(p)!.mode === "100755").map((p) => p.split("/")[1]);
  const have = new Map<string, Extracted>();
  const folders = new Set<string>();
  for (const p of paths) {
    const [top, name, ...rest] = p.split("/");
    if (rest.length && ((top === "apps" && apps.includes(name)) || top === "plugins")) folders.add(`${top}/${name}`);
  }
  for (const dir of folders) {
    const treeSha = (await gitText(repo, ["rev-parse", `${ref}:${dir}`])).trim();
    const own = paths.filter((p) => p.startsWith(`${dir}/`) && read(p));
    const found = await cached(treeSha, async () => {
      const text = await blobs(repo, own.map((p) => files.get(p)!.sha));
      return Object.fromEntries(own.map((p) => [p, extract(p, text.get(files.get(p)!.sha)!)]));
    });
    for (const p of own) have.set(p, found[p]);
  }
  // A file named from outside a node is read when something names it: link is run until no file it asks for is missing.
  const none: Extracted = { refs: [], generated: [] };
  for (;;) {
    const need = new Set<string>();
    const graph = link(paths, (p: string) => have.get(p) ?? (need.add(p), none), { apps });
    if (!need.size) return graph;
    const list = [...need];
    const text = await blobs(repo, list.map((p) => files.get(p)!.sha));
    for (const p of list) have.set(p, extract(p, text.get(files.get(p)!.sha)!));
  }
}

async function spec(repo: string, ref: string): Promise<Spec> {
  try { return JSON.parse(await gitText(repo, ["show", `${ref}:.github/graph.json`])); } catch { return {}; }
}

// The values of a flag that takes a list (up to the next flag), and the arguments left.
function split(args: string[], flag: string): [string[], string[]] {
  const at = args.indexOf(flag);
  if (at < 0) return [[], args];
  let end = at + 1;
  while (end < args.length && !args[end].startsWith("--")) end++;
  return [args.slice(at + 1, end), [...args.slice(0, at), ...args.slice(end)]];
}

const fail = (msg: string): never => { console.error(`graph: ${msg}`); Deno.exit(2); };
const usage = () => fail("usage: graph | affected <base> <head> | affected --files <file>... | key <node> [part] [--ci-files <path>...]  [--repo <dir>]");

let args = [...Deno.args];
let repoFlag: string[];
[repoFlag, args] = split(args, "--repo");
const repo = repoFlag[0] ?? ".";
const [cmd, ...rest] = args;

if (cmd === "graph") {
  console.log(JSON.stringify(await load(repo, "HEAD"), null, 2));
} else if (cmd === "affected") {
  const [files, more] = split(rest, "--files");
  if (more.length !== 2 && !(more.length === 0 && files.length)) usage();
  const refs = more.length === 2 ? more : ["HEAD"];
  const changed = more.length === 2 ? (await gitText(repo, ["diff", "--name-only", "--no-renames", "-z", more[0], more[1]])).split("\0").filter(Boolean) : files;
  // A path is held by the graph of the commit that has it: a deleted file by the base's, an added one by the head's.
  // It is unclaimed only when no graph holds it, and then every app of either is affected.
  const graphs = await Promise.all(refs.map((r) => load(repo, r)));
  const inert = (await spec(repo, refs[refs.length - 1])).inert ?? [];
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
  const graph = await load(repo, "HEAD");
  const node = [name, `app:${name}`, `plugin:${name}`].find((n) => graph.nodes[n]) ?? fail(`no node ${name}`);
  const parts = await spec(repo, "HEAD");
  const inputs = [...keyInputs(graph, node, part, parts), ...ci];
  const trees = (await gitText(repo, ["rev-parse", ...inputs.map((p) => (p === "." ? "HEAD^{tree}" : `HEAD:${p}`))])).split("\n");
  const lines = inputs.map((p, i) => `${p} ${trees[i]}\n`);
  // The part's own reading (its except and plus) and the graph core's are folded in as lines too.
  const mine = parts.parts?.[part] ?? {};
  lines.push(`part ${part} ${JSON.stringify({ except: [...(mine.except ?? [])].sort(), plus: [...(mine.plus ?? [])].sort() })}\n`, `graph ${core}\n`);
  console.log((await gitText(repo, ["hash-object", "--stdin"], lines.sort().join(""))).trim());
} else usage();
