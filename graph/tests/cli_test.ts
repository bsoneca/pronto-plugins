// The graph's command (../cli.ts) on a temporary git repository: apps a (uses p1) and b (uses p2, which uses p3).
// A key moves only when a tree its node reads moves, and `affected` between two commits names the apps that reach a change.
import { strict as assert } from "node:assert";

const cli = new URL("../cli.ts", import.meta.url).pathname;
const dec = new TextDecoder();

const run = async (cmd: string, args: string[], cwd: string, env: Record<string, string> = {}) => {
  const out = await new Deno.Command(cmd, { args, cwd, env, stdout: "piped", stderr: "piped" }).output();
  if (!out.success) throw new Error(`${cmd} ${args.join(" ")}: ${dec.decode(out.stderr)}`);
  return dec.decode(out.stdout).trim();
};

const repoWith = async () => {
  const dir = await Deno.makeTempDir();
  const git = (...args: string[]) => run("git", ["-c", "user.name=t", "-c", "user.email=t@example.com", "-c", "commit.gpgsign=false", ...args], dir);
  const put = async (path: string, text: string, mode?: number) => {
    await Deno.mkdir(`${dir}/${path}`.replace(/\/[^/]*$/, ""), { recursive: true });
    await Deno.writeTextFile(`${dir}/${path}`, text);
    if (mode) await Deno.chmod(`${dir}/${path}`, mode);
  };
  await git("init", "-q", "-b", "main");
  await put("apps/a/saytw", "#!/bin/sh\n", 0o755);
  await put("apps/a/run.sh", "#!/bin/sh\nsource ../../plugins/p1/env.sh\n");
  await put("apps/b/saytw", "#!/bin/sh\n", 0o755);
  await put("apps/b/run.sh", "#!/bin/sh\nsource ../../plugins/p2/env.sh\n");
  await put("plugins/p1/env.sh", "# ../p3/lib.nu is only named in this comment\necho p1\n");
  await put("plugins/p2/env.sh", "use ../p3/lib.nu\n");
  await put("plugins/p3/lib.nu", "def one [] { 1 }\n");
  await put(".github/ci.yml", "v1\n");
  await put("docs/x.md", "x\n");
  await put("scripts/foo", "echo\n");
  await put(".github/graph.json", JSON.stringify({ parts: { generate: { except: ["plugins/p3"] } }, inert: ["docs/**"] }));
  await git("add", "-A");
  await git("commit", "-qm", "one");
  return { dir, git, put };
};

const graph = (dir: string, cache: string, ...args: string[]) =>
  run(Deno.execPath(), ["run", "-A", "--no-config", cli, ...args, "--repo", dir], dir, { PRONTO_GRAPH_CACHE: cache });
const commit = async (r: Awaited<ReturnType<typeof repoWith>>, msg: string) => { await r.git("add", "-A"); await r.git("commit", "-qm", msg); };

Deno.test("graph: nodes and edges of the repository", async () => {
  const r = await repoWith();
  const cache = await Deno.makeTempDir();
  const g = JSON.parse(await graph(r.dir, cache, "graph"));
  assert.deepStrictEqual(g.edges["app:a"], ["plugin:p1"]);
  assert.deepStrictEqual(g.edges["app:b"], ["plugin:p2"]);
  assert.deepStrictEqual(g.edges["plugin:p2"], ["plugin:p3"]);
  assert.deepStrictEqual(g.edges["plugin:p1"], [], "a comment names no edge");
  assert.ok(!g.nodes["path:scripts/foo"]);
  // The scan of each node is kept by its tree, and a second run reads it back the same.
  assert.ok([...Deno.readDirSync(cache)].length >= 5);
  assert.deepStrictEqual(JSON.parse(await graph(r.dir, cache, "graph")), g);
  // An app without an executable saytw is no app.
  await Deno.chmod(`${r.dir}/apps/b/saytw`, 0o644);
  await commit(r, "b is no app");
  assert.ok(!JSON.parse(await graph(r.dir, cache, "graph")).nodes["app:b"]);
});

Deno.test("graph: a key moves when a transitive input moves, and not for an unrelated app", async () => {
  const r = await repoWith();
  const cache = await Deno.makeTempDir();
  const key = (node: string, ...more: string[]) => graph(r.dir, cache, "key", node, ...more);
  const [a1, b1] = [await key("app:a", "unit"), await key("app:b", "unit")];
  assert.match(a1, /^[0-9a-f]{40}$/);
  assert.notEqual(a1, b1);
  // An unrelated app's file moves: a's key stays.
  await r.put("apps/b/run.sh", "#!/bin/sh\nsource ../../plugins/p2/env.sh\necho more\n");
  await commit(r, "b");
  assert.equal(await key("app:a", "unit"), a1);
  assert.notEqual(await key("app:b", "unit"), b1);
  // A plugin b reaches through p2 moves: b's key does, a's does not.
  const b2 = await key("app:b", "unit");
  await r.put("plugins/p3/lib.nu", "def one [] { 2 }\n");
  await commit(r, "p3");
  assert.equal(await key("app:a", "unit"), a1);
  assert.notEqual(await key("app:b", "unit"), b2);
    assert.notEqual(await key("app:b", "generate"), await key("app:b", "unit"));
  // The CI's own files are folded in.
  const withCi = await key("app:a", "unit", "--ci-files", ".github/ci.yml");
  assert.notEqual(withCi, await key("app:a", "unit"));
  await r.put(".github/ci.yml", "v2\n");
  await commit(r, "ci");
  assert.notEqual(await key("app:a", "unit", "--ci-files", ".github/ci.yml"), withCi);
  assert.equal(await key("app:a", "unit"), a1, "without the file named, a change to it moves nothing");
  // `.` is the whole tree.
  const whole = await key("app:a", "unit");
  await r.put("docs/x.md", "y\n");
  await commit(r, "docs");
  assert.equal(await key("app:a", "unit"), whole);
});

Deno.test("graph: the generate part leaves out p3, so a change there does not move its key", async () => {
  const r = await repoWith();
  const cache = await Deno.makeTempDir();
  const before = await graph(r.dir, cache, "key", "app:b", "generate");
  await r.put("plugins/p3/lib.nu", "def one [] { 3 }\n");
  await commit(r, "p3");
  assert.equal(await graph(r.dir, cache, "key", "app:b", "generate"), before);
});

Deno.test("graph: affected between two commits, and for files", async () => {
  const r = await repoWith();
  const cache = await Deno.makeTempDir();
  const base = await run("git", ["rev-parse", "HEAD"], r.dir);
  await r.put("plugins/p3/lib.nu", "def one [] { 2 }\n");
  await r.put("docs/x.md", "changed\n");
  await commit(r, "p3 and docs");
  const head = await run("git", ["rev-parse", "HEAD"], r.dir);
  assert.deepStrictEqual(JSON.parse(await graph(r.dir, cache, "affected", base, head)), { apps: ["b"], unclaimed: [] });
  await r.put("scripts/foo", "echo changed\n");
  await commit(r, "foo");
  const next = await run("git", ["rev-parse", "HEAD"], r.dir);
  assert.deepStrictEqual(JSON.parse(await graph(r.dir, cache, "affected", head, next)), { apps: ["a", "b"], unclaimed: ["scripts/foo"] });
  assert.deepStrictEqual(JSON.parse(await graph(r.dir, cache, "affected", "--files", "plugins/p1/env.sh", "docs/x.md")), { apps: ["a"], unclaimed: [] });
  // A file deleted by the change is held by the commit that had it.
  await Deno.remove(`${r.dir}/plugins/p3`, { recursive: true });
  await commit(r, "p3 gone");
  const gone = await run("git", ["rev-parse", "HEAD"], r.dir);
  assert.deepStrictEqual(JSON.parse(await graph(r.dir, cache, "affected", next, gone)), { apps: ["b"], unclaimed: [] });
});
