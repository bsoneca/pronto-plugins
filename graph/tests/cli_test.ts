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
  await put(".github/graph.json", JSON.stringify({ parts: { generate: { except: ["plugins/p3"] }, unit: {}, whole: { plus: ["."] } }, inert: ["docs/**", ".github/ci.yml"] }));
  await git("add", "-A");
  await git("commit", "-qm", "one");
  return { dir, git, put };
};

const graphWith = (cliPath: string, dir: string, cache: string, ...args: string[]) =>
  run(Deno.execPath(), ["run", "-A", "--no-config", cliPath, ...args, "--repo", dir], dir, { PRONTO_GRAPH_CACHE: cache });
const graph = (dir: string, cache: string, ...args: string[]) => graphWith(cli, dir, cache, ...args);
const keys = async (dir: string, cache: string, part = "unit") => [await graph(dir, cache, "key", "app:a", part), await graph(dir, cache, "key", "app:b", part)];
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

Deno.test("graph: except matters: a change in the excepted plugin moves the other part's key, not this part's", async () => {
  const r = await repoWith();
  const cache = await Deno.makeTempDir();
  const [genBefore, unitBefore] = [await graph(r.dir, cache, "key", "app:b", "generate"), await graph(r.dir, cache, "key", "app:b", "unit")];
  await r.put("plugins/p3/lib.nu", "def one [] { 3 }\n");
  await commit(r, "p3");
  assert.equal(await graph(r.dir, cache, "key", "app:b", "generate"), genBefore);
  assert.notEqual(await graph(r.dir, cache, "key", "app:b", "unit"), unitBefore);
  // What the part keeps still moves it: p2 is read by generate.
  await r.put("plugins/p2/env.sh", "use ../p3/lib.nu\necho more\n");
  await commit(r, "p2");
  assert.notEqual(await graph(r.dir, cache, "key", "app:b", "generate"), genBefore);
});

Deno.test("graph: plus `.` makes every file of the tree an input", async () => {
  const r = await repoWith();
  const cache = await Deno.makeTempDir();
  let [a, b] = await keys(r.dir, cache, "whole");
  for (const [path, text] of [["docs/x.md", "y\n"], [".github/ci.yml", "v9\n"], ["scripts/foo", "echo 2\n"], ["apps/b/run.sh", "#!/bin/sh\nsource ../../plugins/p2/env.sh\n# c\n"]]) {
    await r.put(path, text);
    await commit(r, path);
    const [a2, b2] = await keys(r.dir, cache, "whole");
    assert.notEqual(a2, a, `${path} moves a's whole key`);
    assert.notEqual(b2, b, `${path} moves b's whole key`);
    [a, b] = [a2, b2];
  }
});

Deno.test("graph: a tracked file that no node holds and no glob matches moves every key; an inert one and another app's do not", async () => {
  const r = await repoWith();
  const cache = await Deno.makeTempDir();
  let [a, b] = await keys(r.dir, cache);
  // inert (docs/**, ci.yml) and another app's folder: a's key stays
  await r.put("docs/x.md", "z\n");
  await r.put(".github/ci.yml", "v5\n");
  await r.put("apps/b/run.sh", "#!/bin/sh\nsource ../../plugins/p2/env.sh\n# c\n");
  await commit(r, "inert and b");
  const [a1, b1] = await keys(r.dir, cache);
  assert.equal(a1, a);
  assert.notEqual(b1, b);
  [a, b] = [a1, b1];
  // an unowned file, as the graph cannot see a read of it: a script, a folder, an app-less folder of apps/, a file under plugins/
  for (const path of ["scripts/foo", "scripts/deploy.sh", "infra/k8s/app.yaml", "apps/zzz/x", "plugins/README", ".github/graph/cli.ts"]) {
    await r.put(path, `${path} ${Math.random()}\n`);
    await commit(r, path);
    const [a2, b2] = await keys(r.dir, cache);
    assert.notEqual(a2, a, `${path} moves a's key`);
    assert.notEqual(b2, b, `${path} moves b's key`);
    [a, b] = [a2, b2];
  }
  // a symlink that no node holds is unowned too
  await Deno.symlink("../docs", `${r.dir}/scripts/docs`);
  await commit(r, "link");
  assert.notEqual((await keys(r.dir, cache))[0], a);
});

Deno.test("graph: a changed .github/graph.json moves every key, and widening inert in it hides nothing", async () => {
  const r = await repoWith();
  const cache = await Deno.makeTempDir();
  const [a, b] = await keys(r.dir, cache);
  await r.put(".github/graph.json", JSON.stringify({ parts: { generate: { except: ["plugins/p3"] }, unit: {}, whole: { plus: ["."] } }, inert: ["docs/**", ".github/ci.yml", "scripts/**"] }));
  await commit(r, "widen inert");
  const [a2, b2] = await keys(r.dir, cache);
  assert.notEqual(a2, a);
  assert.notEqual(b2, b);
});

Deno.test("graph: a path: node's change moves the keys that read it and no other", async () => {
  const r = await repoWith();
  const cache = await Deno.makeTempDir();
  await r.put("shared/lib.sh", "echo 1\n");
  await r.put("apps/a/run.sh", "#!/bin/sh\nsource ../../plugins/p1/env.sh\nsource ../../shared/lib.sh\n");
  await commit(r, "a reads shared/lib.sh");
  assert.deepStrictEqual(JSON.parse(await graph(r.dir, cache, "graph")).edges["app:a"], ["path:shared/lib.sh", "plugin:p1"]);
  const [a, b] = await keys(r.dir, cache);
  await r.put("shared/lib.sh", "echo 2\n");
  await commit(r, "lib");
  const [a2, b2] = await keys(r.dir, cache);
  assert.notEqual(a2, a);
  assert.equal(b2, b);
  assert.deepStrictEqual(JSON.parse(await graph(r.dir, cache, "affected", "--files", "shared/lib.sh")), { apps: ["a"], unclaimed: [] });
});

Deno.test("graph: a symlink in an app that points outside it is an edge to what it points at", async () => {
  const r = await repoWith();
  const cache = await Deno.makeTempDir();
  await Deno.symlink("../../docs", `${r.dir}/apps/a/docs`);
  await commit(r, "a links docs");
  const g = JSON.parse(await graph(r.dir, cache, "graph"));
  assert.deepStrictEqual(g.edges["app:a"], ["path:docs", "plugin:p1"]);
  // docs/** is inert, yet a folder an app points at is read by it.
  assert.deepStrictEqual(JSON.parse(await graph(r.dir, cache, "affected", "--files", "docs/x.md")), { apps: ["a"], unclaimed: [] });
  const [a, b] = await keys(r.dir, cache);
  await r.put("docs/x.md", "changed\n");
  await commit(r, "docs");
  const [a2, b2] = await keys(r.dir, cache);
  assert.notEqual(a2, a);
  assert.equal(b2, b);
});

Deno.test("graph: a page's src, href and import paths are edges, and a Markdown file's are not", async () => {
  const r = await repoWith();
  const cache = await Deno.makeTempDir();
  await r.put("shared/ui.js", "x\n");
  await r.put("shared/m.js", "x\n");
  await r.put("apps/a/shell/index.html", '<script src="../../../shared/ui.js"></script>\n<link href="https://example.com/plugins/pz">\n');
  await r.put("apps/b/notes.md", "see ../../shared/m.js\n");
  await commit(r, "pages");
  const g = JSON.parse(await graph(r.dir, cache, "graph"));
  assert.deepStrictEqual(g.edges["app:a"], ["path:shared/ui.js", "plugin:p1"]);
  assert.deepStrictEqual(g.edges["app:b"], ["plugin:p2"]);
  const [a, b] = await keys(r.dir, cache);
  await r.put("shared/ui.js", "y\n");
  await commit(r, "ui");
  const [a2, b2] = await keys(r.dir, cache);
  assert.notEqual(a2, a);
  assert.equal(b2, b);
});

Deno.test("graph: the cache is reused, and a new graph core does not read what an old one kept", async () => {
  const r = await repoWith();
  const cache = await Deno.makeTempDir();
  await graph(r.dir, cache, "graph");
  // Rewrite the kept scan of plugins/p2 (still valid): the next run must use it, not read the files again.
  const tree = await run("git", ["rev-parse", "HEAD:plugins/p2"], r.dir);
  const entry = [...Deno.readDirSync(cache)].map((e) => e.name).find((n) => n.startsWith(`plugins_p2-${tree}-`));
  assert.ok(entry, "an entry for plugins/p2");
  await Deno.writeTextFile(`${cache}/${entry}`, JSON.stringify({ "plugins/p2/env.sh": { refs: ["plugins/p1/env.sh"], generated: [] } }));
  assert.deepStrictEqual(JSON.parse(await graph(r.dir, cache, "graph")).edges["plugin:p2"], ["plugin:p1"], "the kept entry is used");
  // The same command with another graph core (its VERSION moved) takes no kept entry.
  const alt = await Deno.makeTempDir();
  const core = await Deno.readTextFile(new URL("../graph.js", import.meta.url));
  const next = core.replace(/export const VERSION = "(\d+)";/, (_, v) => `export const VERSION = "${Number(v) + 1}";`);
  assert.notEqual(next, core);
  await Deno.writeTextFile(`${alt}/graph.js`, next);
  await Deno.writeTextFile(`${alt}/cli.ts`, await Deno.readTextFile(cli));
  await Deno.writeTextFile(`${alt}/select.js`, await Deno.readTextFile(new URL("../select.js", import.meta.url)));
  assert.deepStrictEqual(JSON.parse(await graphWith(`${alt}/cli.ts`, r.dir, cache, "graph")).edges["plugin:p2"], ["plugin:p3"]);
  const [ka, kb] = [await graph(r.dir, cache, "key", "app:a", "unit"), await graphWith(`${alt}/cli.ts`, r.dir, cache, "key", "app:a", "unit")];
  assert.notEqual(ka, kb, "the core is part of every key");
});

Deno.test("graph: two nodes with one git tree keep their own scans", async () => {
  const r = await repoWith();
  for (const dir of ["apps/c", "plugins/q"]) {
    await r.put(`${dir}/saytw`, "#!/bin/sh\n", 0o755);
    await r.put(`${dir}/f.sh`, "use ../p1/env.sh\n");
  }
  await commit(r, "twins");
  assert.equal(await run("git", ["rev-parse", "HEAD:apps/c"], r.dir), await run("git", ["rev-parse", "HEAD:plugins/q"], r.dir));
  const g = JSON.parse(await graph(r.dir, await Deno.makeTempDir(), "graph"));
  assert.deepStrictEqual(g.edges["app:c"], []);
  assert.deepStrictEqual(g.edges["plugin:q"], ["plugin:p1"]);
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

Deno.test("graph: affected for a file deleted under a folder, and for an edge added with the change", async () => {
  const r = await repoWith();
  const cache = await Deno.makeTempDir();
  // --files names a file that is no longer there: its folder holds it
  assert.deepStrictEqual(JSON.parse(await graph(r.dir, cache, "affected", "--files", "plugins/p3/gone.nu")), { apps: ["b"], unclaimed: [] });
  await r.put("plugins/p3/extra.nu", "def x [] { 1 }\n");
  await commit(r, "extra");
  const base = await run("git", ["rev-parse", "HEAD"], r.dir);
  await Deno.remove(`${r.dir}/plugins/p3/extra.nu`);
  await commit(r, "extra gone");
  assert.deepStrictEqual(JSON.parse(await graph(r.dir, cache, "affected", base, "HEAD")), { apps: ["b"], unclaimed: [] });
  // a starts to read p3 in the same change that edits it: the head's graph has the edge
  const before = await run("git", ["rev-parse", "HEAD"], r.dir);
  await r.put("apps/a/run.sh", "#!/bin/sh\nsource ../../plugins/p1/env.sh\nsource ../../plugins/p3/lib.nu\n");
  await commit(r, "a reads p3");
  const mid = await run("git", ["rev-parse", "HEAD"], r.dir);
  await r.put("plugins/p3/lib.nu", "def one [] { 9 }\n");
  await r.put("apps/a/run.sh", "#!/bin/sh\nsource ../../plugins/p1/env.sh\nsource ../../plugins/p3/lib.nu\n# edited\n");
  await commit(r, "p3 edited");
  assert.deepStrictEqual(JSON.parse(await graph(r.dir, cache, "affected", before, "HEAD")).apps, ["a", "b"]);
  // the edge is only in the head, the changed file only in p3
  await r.put("plugins/p3/lib.nu", "def one [] { 10 }\n");
  await commit(r, "p3 again");
  assert.deepStrictEqual(JSON.parse(await graph(r.dir, cache, "affected", mid, "HEAD")), { apps: ["a", "b"], unclaimed: [] });
  assert.deepStrictEqual(JSON.parse(await graph(r.dir, cache, "affected", before, mid)), { apps: ["a"], unclaimed: [] });
});

Deno.test("graph: a change to the graph's own files affects every app, and inert is what both commits say", async () => {
  const r = await repoWith();
  const cache = await Deno.makeTempDir();
  await r.put(".github/graph.json", JSON.stringify({ inert: ["**"] }));
  await commit(r, "everything inert");
  assert.deepStrictEqual(JSON.parse(await graph(r.dir, cache, "affected", "--files", ".github/graph/cli.ts")).apps, ["a", "b"]);
  assert.deepStrictEqual(JSON.parse(await graph(r.dir, cache, "affected", "--files", ".github/graph.json")).apps, ["a", "b"]);
  assert.deepStrictEqual(JSON.parse(await graph(r.dir, cache, "affected", "--files", "scripts/foo")), { apps: [], unclaimed: [] });
  // a change that widens inert to cover what it changes
  const base = await run("git", ["rev-parse", "HEAD~1"], r.dir);
  await r.put("scripts/foo", "echo changed\n");
  await commit(r, "foo, hidden by the widened inert");
  const out = JSON.parse(await graph(r.dir, cache, "affected", base, "HEAD"));
  assert.deepStrictEqual(out.apps, ["a", "b"]);
  assert.deepStrictEqual(out.unclaimed, [".github/graph.json", "scripts/foo"]);
});

Deno.test("graph: a ref is a commit, never an option or another kind of object", async () => {
  const r = await repoWith();
  const cache = await Deno.makeTempDir();
  for (const bad of ["HEAD:apps", "HEAD^{tree}", "nope", "--output=/tmp/graph-test-out"]) {
    await assert.rejects(graph(r.dir, cache, "affected", bad, "HEAD"), /not a commit/, bad);
  }
  await assert.rejects(Deno.stat("/tmp/graph-test-out"));
});

Deno.test("graph: a part the repository's graph.json does not name is refused, not keyed by the bare closure", async () => {
  const r = await repoWith();
  const cache = await Deno.makeTempDir();
  await assert.rejects(graph(r.dir, cache, "key", "app:a", "wholee"), /no part wholee/);
  assert.match(await graph(r.dir, cache, "key", "app:a", "whole"), /^[0-9a-f]{40}$/);
});

Deno.test("graph: a graph.json that does not parse fails key and affected; a commit without one reads the defaults", async () => {
  const r = await repoWith();
  const cache = await Deno.makeTempDir();
  const before = await r.git("rev-parse", "HEAD");
  await r.put(".github/graph.json", "{ not json");
  await commit(r, "broken");
  await assert.rejects(graph(r.dir, cache, "key", "app:a", "unit"), /graph\.json at [0-9a-f]{12} is not JSON/);
  await assert.rejects(graph(r.dir, cache, "affected", before, "HEAD"), /is not JSON/);
  await r.put(".github/graph.json", "null");
  await commit(r, "null");
  await assert.rejects(graph(r.dir, cache, "key", "app:a", "unit"), /is not an object/);
  await r.git("rm", "-q", ".github/graph.json");
  await commit(r, "none");
  assert.match(await graph(r.dir, cache, "key", "app:a", "anything"), /^[0-9a-f]{40}$/, "no graph.json: every part reads the defaults");
});

Deno.test("graph: inputs lists the files a part reads, one per line, with the unowned ones; --outside leaves the node's own folder out", async () => {
  const r = await repoWith();
  const cache = await Deno.makeTempDir();
  const lines = async (...args: string[]) => (await graph(r.dir, cache, "inputs", ...args)).split("\n").filter(Boolean);
  const all = await lines("app:b", "unit");
  assert.deepStrictEqual(all.filter((p) => !p.startsWith(".github/")), ["apps/b/run.sh", "apps/b/saytw", "plugins/p2/env.sh", "plugins/p3/lib.nu", "scripts/foo"]);
  assert.ok(all.includes(".github/graph.json"), "the graph's own files are unowned, as in key");
  assert.ok(!all.includes("docs/x.md") && !all.includes(".github/ci.yml"), "inert files are not inputs");
  const outside = await lines("app:b", "unit", "--outside");
  assert.ok(!outside.some((p) => p.startsWith("apps/b/")));
  assert.ok(outside.includes("plugins/p3/lib.nu") && outside.includes("scripts/foo"));
  // except drops what is under it, as in key.
  assert.ok(!(await lines("app:b", "generate")).includes("plugins/p3/lib.nu"));
  await assert.rejects(graph(r.dir, cache, "inputs", "app:a", "whole"), /reads the whole tree/);
  await assert.rejects(graph(r.dir, cache, "inputs", "app:a", "nope"), /no part nope/);
  // -z: the same list, NUL-separated.
  assert.deepStrictEqual((await graph(r.dir, cache, "inputs", "app:b", "unit", "-z")).split("\0").filter(Boolean), all);
});

Deno.test("graph: inputs keeps a sibling app's files out, lists a plus file, and refuses a path git would not name or that holds nothing", async () => {
  const r = await repoWith();
  const cache = await Deno.makeTempDir();
  await r.put("apps/bb/saytw", "#!/bin/sh\n", 0o755);
  await r.put("apps/bb/x.sh", "echo\n");
  await r.put("tools/one.sh", "echo\n");
  await r.put("tools/two.sh", "echo\n");
  await r.put(".github/graph.json", JSON.stringify({ parts: { unit: { plus: ["tools/one.sh"] } }, inert: ["docs/**", ".github/ci.yml", "tools/**", "apps/bb/**"] }));
  await commit(r, "sibling");
  const out = (await graph(r.dir, cache, "inputs", "app:b", "unit", "--outside")).split("\n");
  assert.ok(!out.some((p) => p.startsWith("apps/b")), "apps/bb is not under apps/b, and --outside drops apps/b");
  assert.ok(out.includes("tools/one.sh") && !out.includes("tools/two.sh"), "a plus file is listed alone");
  for (const bad of ["tools/", "./tools", "tools//one.sh", "../x"]) {
    await r.put(".github/graph.json", JSON.stringify({ parts: { unit: { plus: [bad] } } }));
    await commit(r, `bad ${bad}`);
    await assert.rejects(graph(r.dir, cache, "inputs", "app:b", "unit"), /as git names it/);
    await assert.rejects(graph(r.dir, cache, "key", "app:b", "unit"), /as git names it/);
  }
  await r.put(".github/graph.json", JSON.stringify({ parts: { unit: { plus: ["nothing/here"] } } }));
  await commit(r, "missing");
  await assert.rejects(graph(r.dir, cache, "inputs", "app:b", "unit"), /holds no tracked file/);
});
