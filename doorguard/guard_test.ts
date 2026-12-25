import { assert, assertEquals, assertRejects, assertThrows } from "jsr:@std/assert@1";
import { BEGIN, BIND, BLOCK, BODY, bound, END, GUARD, guarded, has, hasBind, isSite, MARKER, PREFIXES, route } from "./guard.ts";

const caddy = `(app) {
  encode zstd gzip
  # Chromium probes /favicon.ico.
  handle /favicon.ico {
    respond 204
  }
  handle /crud/* {
    handle /nested {
      respond 200
    }
  }
}

:{$PORT:8080} {
  import app
}

https://localhost:{$CADDY_DOOR_PORT:8443} {
  tls internal
  import app
}
`;

Deno.test("the block goes before the first top-level handle and its comment", () => {
  const out = guarded(caddy).split("\n");
  const block = out.findIndex((l) => l.includes(MARKER));
  const first = out.findIndex((l) => /^\s*handle \//.test(l));
  assert(block > 0 && block < first, out.join("\n"));
  assert(out.indexOf("  # Chromium probes /favicon.ico.") > out.indexOf("  # doorguard:end"), "the handle's comment stays with it");
  assert(out.indexOf("  encode zstd gzip") < block);
  assert(has(guarded(caddy)) && !has(caddy));
});

Deno.test("it is idempotent", () => {
  assertEquals(guarded(guarded(caddy)), guarded(caddy));
});

Deno.test("a Caddyfile with no handle throws", () => {
  assertThrows(() => guarded(":8080 {\n  encode gzip\n}\n"), Error, "no top-level `handle");
});

Deno.test("route writes the file once", async () => {
  const dir = await Deno.makeTempDir();
  try {
    await Deno.mkdir(`${dir}/docker`);
    await Deno.writeTextFile(`${dir}/docker/Caddyfile`, caddy);
    await route(dir);
    const once = await Deno.readTextFile(`${dir}/docker/Caddyfile`);
    assertEquals(once, guarded(caddy));
    await route(dir);
    assertEquals(await Deno.readTextFile(`${dir}/docker/Caddyfile`), once);
  } finally {
    await Deno.remove(dir, { recursive: true });
  }
});

// PRONTO-916: Caddy's `handle /crud/*` and strip_prefix ignore case, so the guard must too.
const OLD = "  @daprapi path_regexp daprapi ^/(crud|img|blobs|electric)/v1\\.0(-alpha1)?(/|$)";
const oldBlock = [BEGIN, `  ${MARKER}`, OLD, "  handle @daprapi {", "    respond 404", "  }", END];
const withOld = (extra: string[] = []) => caddy.replace("  handle /favicon.ico {", [...oldBlock, ...extra, "  handle /favicon.ico {"].join("\n"));

// The pattern as Go's regexp reads it: `(?i)` is the case-insensitive flag, here a JS one.
const pattern = () => {
  const m = GUARD.match(/path_regexp daprapi \(\?i\)(.+)$/);
  assert(m, "the guard's pattern starts with (?i)");
  return new RegExp(m[1], "i");
};

Deno.test("the guard's pattern matches every spelling of a Dapr API path, whatever its case", () => {
  const re = pattern();
  for (const path of ["/crud/v1.0/metadata", "/CRUD/v1.0/metadata", "/Crud/v1.0/metadata", "/IMG/v1.0/metadata", "/Img/v1.0-alpha1/x", "/img/v1.0-alpha1/x", "/BLOBS/v1.0", "/Electric/v1.0-alpha1/", "/electric/v1.0/"]) {
    assert(re.test(path), path);
  }
  for (const path of ["/crud/v1.0x", "/crud/x", "/imgs/v1.0/metadata", "/CRUD/v2.0/metadata", "/crud/x/v1.0/metadata", "/favicon.ico"]) {
    assert(!re.test(path), path);
  }
  assert(BLOCK.includes(GUARD));
});

Deno.test("a guard that is case-sensitive is not the guard: has() refuses it", () => {
  assert(!has(withOld()));
  assert(has(guarded(withOld())));
});

Deno.test("an existing marked block with the old line is replaced, once, and the result is stable", () => {
  const out = guarded(withOld());
  assert(out.includes(GUARD) && !out.includes(OLD), out);
  assertEquals(out.split("\n").filter((l) => l === BEGIN).length, 1);
  assertEquals(out, guarded(caddy), "the same as a Caddyfile that never had the old guard");
  assertEquals(guarded(out), out);
});

Deno.test("an old block that has the marker but not the begin and end lines is replaced too", () => {
  const bare = caddy.replace("  handle /favicon.ico {", [`  ${MARKER}`, OLD, "  handle @daprapi {", "    respond 404", "  }", "  handle /favicon.ico {"].join("\n"));
  const out = guarded(bare);
  assert(out.includes(GUARD) && !out.includes(OLD), out);
  assertEquals(out.split("\n").filter((l) => l.trim() === MARKER).length, 1, "one guard, not two");
  assertEquals(guarded(out), out);
});

Deno.test("route updates a Caddyfile that carries the old line, and leaves the rest as it was", async () => {
  const dir = await Deno.makeTempDir();
  try {
    await Deno.mkdir(`${dir}/docker`);
    await Deno.writeTextFile(`${dir}/docker/Caddyfile`, withOld());
    await route(dir);
    const once = await Deno.readTextFile(`${dir}/docker/Caddyfile`);
    assertEquals(once, guarded(caddy));
    await route(dir);
    assertEquals(await Deno.readTextFile(`${dir}/docker/Caddyfile`), once);
  } finally {
    await Deno.remove(dir, { recursive: true });
  }
});

// PRONTO-669: the door listens on loopback unless PRONTO_DOOR_BIND says otherwise.
Deno.test("every site block opens with the bind, and the snippet and the global options do not", () => {
  const out = guarded("{\n  admin off\n}\n\n" + caddy).split("\n");
  for (const l of out) assertEquals(isSite(l), l === ":{$PORT:8080} {" || l.startsWith("https://localhost:") || l.startsWith("https://caddy:"), l);
  assertEquals(out.filter((l) => l === BIND).length, 2, "two sites, two binds");
  assertEquals(out[out.indexOf(":{$PORT:8080} {") + 1], BIND);
  assertEquals(out[out.indexOf("https://localhost:{$CADDY_DOOR_PORT:8443} {") + 1], BIND);
  assertEquals(out[out.indexOf("(app) {") + 1], "  encode zstd gzip", "the snippet is left as it is");
  assertEquals(out[1], "  admin off");
  assert(hasBind(guarded(caddy)) && !hasBind(caddy));
});

Deno.test("the bind defaults to loopback, IPv4 and IPv6, and takes PRONTO_DOOR_BIND", () => {
  assertEquals(BIND, "  bind {$PRONTO_DOOR_BIND:127.0.0.1 [::1]}");
});

Deno.test("the bind is added once: bound() and guarded() are idempotent, and a Caddyfile that has it keeps one", () => {
  assertEquals(bound(bound(caddy)), bound(caddy));
  assertEquals(guarded(guarded(caddy)), guarded(caddy));
  assertEquals(guarded(caddy).split("\n").filter((l) => l === BIND).length, 2);
});

Deno.test("a Caddyfile with no site block throws", () => {
  assertThrows(() => bound("(app) {\n  handle /x {\n    respond 200\n  }\n}\n"), Error, "no site block");
  assertThrows(() => guarded("(app) {\n  handle /x {\n    respond 200\n  }\n}\n"), Error, "no site block");
});

Deno.test("route puts the bind into the file, once", async () => {
  const dir = await Deno.makeTempDir();
  try {
    await Deno.mkdir(`${dir}/docker`);
    await Deno.writeTextFile(`${dir}/docker/Caddyfile`, caddy);
    await route(dir);
    await route(dir);
    const text = await Deno.readTextFile(`${dir}/docker/Caddyfile`);
    assertEquals(text.split("\n").filter((l) => l === BIND).length, 2);
    assert(hasBind(text));
  } finally {
    await Deno.remove(dir, { recursive: true });
  }
});

// The line Caddy reads, as the door runs: loopback by default, 0.0.0.0 where a container or pod sets it.
Deno.test("caddy adapts the bind to loopback by default and to 0.0.0.0 under PRONTO_DOOR_BIND", async (t) => {
  const caddyBin = Deno.env.get("CADDY") ?? "caddy";
  let probe: Deno.CommandOutput | null = null;
  try {
    probe = await new Deno.Command(caddyBin, { args: ["version"], stdout: "null", stderr: "null" }).output();
  } catch { /* not installed */ }
  if (!probe?.success && Deno.env.get("CI")) throw new Error("caddy is not on PATH in CI: the adapt case must run (ci.yml puts the pinned caddy there)");
  if (!probe?.success) return void console.log("caddy is not on PATH: the adapt case is skipped here, and the engine's door check holds the line");
  const dir = await Deno.makeTempDir();
  try {
    await Deno.writeTextFile(`${dir}/Caddyfile`, guarded(caddy));
    const listens = async (bind?: string) => {
      const env: Record<string, string> = { PORT: "8080", CADDY_DOOR_PORT: "8443" };
      if (bind !== undefined) env.PRONTO_DOOR_BIND = bind;
      const out = await new Deno.Command(caddyBin, { args: ["adapt", "--config", `${dir}/Caddyfile`, "--adapter", "caddyfile"], env, clearEnv: true, stdout: "piped", stderr: "piped" }).output();
      assert(out.success, new TextDecoder().decode(out.stderr));
      const servers = JSON.parse(new TextDecoder().decode(out.stdout)).apps?.http?.servers ?? {};
      return Object.values(servers as Record<string, { listen: string[] }>).flatMap((x) => x.listen).sort();
    };
    await t.step("default", async () => {
      const l = await listens();
      assert(l.length > 0 && l.every((a) => a.startsWith("127.0.0.1:") || a.startsWith("[::1]:")), l.join(","));
    });
    await t.step("empty: no listener at all, so a variable set to nothing is not an open door", async () => {
      const l = await listens("");
      assertEquals(l.filter((a) => !a.startsWith("127.0.0.1:") && !a.startsWith("[::1]:")), [], l.join(","));
    });
    await t.step("0.0.0.0", async () => {
      const l = await listens("0.0.0.0");
      assert(l.length > 0 && l.every((a) => a.startsWith("0.0.0.0:")), l.join(","));
    });
  } finally {
    await Deno.remove(dir, { recursive: true });
  }
});

// PRONTO-669 review: shapes the splice cannot or must not bind.
Deno.test("a bind the app carries is replaced by the guard's, once, wherever it sits", () => {
  const withBind = caddy.replace(":{$PORT:8080} {", ":{$PORT:8080} {\n  bind 0.0.0.0").replace("  encode zstd gzip", "  encode zstd gzip\n  bind 0.0.0.0");
  const out = guarded(withBind);
  assertEquals(out, guarded(caddy), "the same as a Caddyfile that never bound");
  assert(!out.includes("0.0.0.0") && hasBind(out) && !hasBind(withBind));
});

Deno.test("a site on one line, or with its brace on the next, is refused rather than left on every interface", () => {
  assertThrows(() => guarded(":8080 { import app }\n" + caddy), Error, "on one line");
  assertThrows(() => guarded(":8080\n{\n  import app\n}\n" + caddy), Error, "brace on the next");
  // the global options block opens the file with a lone brace and is not a site
  assert(guarded("{\n  admin off\n}\n" + caddy).startsWith("{\n  admin off\n}\n"));
});

Deno.test("an indented site is not one the splice sees: the engine's caddy adapt check refuses it", () => {
  const indented = "(app) {\n  encode gzip\n  handle /x {\n    respond 200\n  }\n}\n\n  :8080 {\n    import app\n  }\n";
  assertThrows(() => guarded(indented), Error, "no site block");
});

Deno.test("the real doors' Caddyfiles splice cleanly where a copy of one is at hand", async () => {
  const app = Deno.env.get("DOORGUARD_APP_CADDYFILE");
  if (!app) return;
  const text = await Deno.readTextFile(app);
  assertEquals(guarded(guarded(text)), guarded(text));
  assert(hasBind(guarded(text)));
});

Deno.test("a quoted or variable bind is a bind: dropped by the splice and refused by hasBind", () => {
  for (const line of ['  "bind" {$LAN:127.0.0.1}', "  'bind' 0.0.0.0", "  `bind` 0.0.0.0", "  bind {$LAN:127.0.0.1}", "\tbind"]) {
    const withLine = caddy.replace(":{$PORT:8080} {", `:{$PORT:8080} {\n${line}`);
    assert(hasBind(guarded(withLine)) && guarded(withLine) === guarded(caddy), line);
    assert(!hasBind(withLine), line);
  }
});

// The Caddyfile is replaced in one rename (PRONTO-3175): a failed write leaves the old file whole, and the file keeps its mode.
Deno.test("route leaves the old Caddyfile whole when the new one cannot be written", async () => {
  const dir = await Deno.makeTempDir();
  try {
    await Deno.mkdir(`${dir}/docker`);
    await Deno.writeTextFile(`${dir}/docker/Caddyfile`, caddy);
    // The folder takes no new file, so the write cannot start (a write in place would have succeeded: the file itself is writable).
    await Deno.chmod(`${dir}/docker`, 0o555);
    try {
      await assertRejects(() => route(dir));
      assertEquals(await Deno.readTextFile(`${dir}/docker/Caddyfile`), caddy);
    } finally {
      await Deno.chmod(`${dir}/docker`, 0o755);
    }
  } finally {
    await Deno.remove(dir, { recursive: true });
  }
});

Deno.test("route follows no link planted at a guessable temporary name", async () => {
  const dir = await Deno.makeTempDir();
  try {
    await Deno.mkdir(`${dir}/docker`);
    await Deno.writeTextFile(`${dir}/docker/Caddyfile`, caddy);
    await Deno.writeTextFile(`${dir}/victim`, "mine\n");
    const real = await Deno.realPath(`${dir}/docker`);
    for (const name of [`Caddyfile.${Deno.pid}.tmp`, `Caddyfile.tmp`, `.Caddyfile.tmp`]) await Deno.symlink(`${dir}/victim`, `${real}/${name}`);
    await route(dir);
    assertEquals(await Deno.readTextFile(`${dir}/victim`), "mine\n", "a planted link's target is not written");
    assertEquals(await Deno.readTextFile(`${dir}/docker/Caddyfile`), guarded(caddy));
    assertEquals([...Deno.readDirSync(`${dir}/docker`)].map((e) => e.name).filter((n) => n.startsWith(".door.")), [], "no private folder is left");
  } finally {
    await Deno.remove(dir, { recursive: true });
  }
});

Deno.test("route keeps the Caddyfile's mode and leaves no temporary file", async () => {
  const dir = await Deno.makeTempDir();
  try {
    await Deno.mkdir(`${dir}/docker`);
    await Deno.writeTextFile(`${dir}/docker/Caddyfile`, caddy, { mode: 0o640 });
    await Deno.chmod(`${dir}/docker/Caddyfile`, 0o640);
    await route(dir);
    assertEquals((await Deno.stat(`${dir}/docker/Caddyfile`)).mode! & 0o777, 0o640);
    assertEquals([...Deno.readDirSync(`${dir}/docker`)].map((e) => e.name), ["Caddyfile"], "no temporary file or folder is left");
  } finally {
    await Deno.remove(dir, { recursive: true });
  }
});

Deno.test("route replaces the file a linked Caddyfile names and keeps the link", async () => {
  const dir = await Deno.makeTempDir();
  try {
    await Deno.mkdir(`${dir}/docker`);
    await Deno.writeTextFile(`${dir}/real.Caddyfile`, caddy);
    await Deno.symlink(`${dir}/real.Caddyfile`, `${dir}/docker/Caddyfile`);
    await route(dir);
    assert((await Deno.lstat(`${dir}/docker/Caddyfile`)).isSymlink, "the link is still a link");
    assertEquals(await Deno.readTextFile(`${dir}/real.Caddyfile`), guarded(caddy));
  } finally {
    await Deno.remove(dir, { recursive: true });
  }
});

Deno.test("route puts the guard into .pronto/docker/Caddyfile on pronto 1.34's layout, and makes no docker/Caddyfile", async () => {
  const dir = await Deno.makeTempDir();
  try {
    await Deno.mkdir(`${dir}/.pronto/docker`, { recursive: true });
    await Deno.writeTextFile(`${dir}/.pronto/manifest.json`, JSON.stringify({ written: [".pronto/docker/Caddyfile"] }));
    await Deno.writeTextFile(`${dir}/.pronto/docker/Caddyfile`, caddy);
    await route(dir);
    assertEquals(await Deno.readTextFile(`${dir}/.pronto/docker/Caddyfile`), guarded(caddy));
    await assertRejects(() => Deno.stat(`${dir}/docker/Caddyfile`), Deno.errors.NotFound);
  } finally {
    await Deno.remove(dir, { recursive: true });
  }
});

Deno.test("route fails where the app has no Caddyfile on either layout", async () => {
  const dir = await Deno.makeTempDir();
  try {
    await assertRejects(() => route(dir), Error, "the app has no docker/Caddyfile");
  } finally {
    await Deno.remove(dir, { recursive: true });
  }
});

// PRONTO-1462: the guard's 404 has a body a probe can recognise.
Deno.test("the guard answers 404 with its own body, and an older block with an empty one is rewritten to it", () => {
  assertEquals(BODY, "doorguard");
  assert(BLOCK.includes(`    respond "doorguard" 404`));
  const out = guarded(caddy);
  assert(out.includes(`    respond "doorguard" 404`) && !out.includes("    respond 404\n"), out);
  const upgraded = guarded(withOld());
  assert(upgraded.includes(`    respond "doorguard" 404`) && !upgraded.includes("    respond 404\n"), upgraded);
  assertEquals(upgraded, guarded(caddy));
});

// PRONTO-1462: one list of prefixes. The pattern is built from it; the places that spell the list are read against it.
Deno.test("the guarded prefixes are PREFIXES: the pattern is built from them, and the docs and the node release's probes agree", async () => {
  assertEquals(PREFIXES, ["crud", "img", "blobs", "electric"]);
  assert(GUARD.includes(`^/(${PREFIXES.join("|")})/v1`), GUARD);
  const text = (rel: string) => Deno.readTextFile(new URL(rel, import.meta.url));
  const alt = `(${PREFIXES.join("|")})`;
  assert((await text("./README.md")).includes(alt), "README spells the list as PREFIXES does");
  assert((await text("../node/engine/push.nu")).includes(alt), "push.nu's pattern check spells the list as PREFIXES does");
  // every prefix is probed by the node release, as the door's own 404, in the plain spelling
  const release = await text("../node/engine/release.nu");
  for (const p of PREFIXES) assert(new RegExp(`path: "/${p}/v1\\.0/metadata"[^\\n]*guard: true`).test(release), `release.nu probes /${p}/v1.0/metadata as the guard's`);
});

Deno.test("a half block is refused with both line numbers, and no Caddy line is removed", () => {
  const lines = withOld().split("\n");
  const b = lines.indexOf(BEGIN), e = lines.indexOf(END);
  const noEnd = lines.filter((_, i) => i !== e).join("\n");
  const noBegin = lines.filter((_, i) => i !== b).join("\n");
  assertThrows(() => guarded(noEnd), Error, `begin at line ${b + 1}, end at line none`);
  assertThrows(() => guarded(noBegin), Error, `begin at line none, end at line ${e}`);
  // an end before its begin is no block either
  const swapped = lines.slice();
  swapped[b] = END;
  swapped[e] = BEGIN;
  assertThrows(() => guarded(swapped.join("\n")), Error, "half of the guard's block");
  // unrelated lines after a begin with no end are never swept up
  assertThrows(() => guarded(`${caddy}\n${BEGIN}\n`), Error, "half of the guard's block");
});

Deno.test("a marker with no whole handle after it is refused, not cut through to the end of the file", () => {
  const bare = (handle: string[]) => caddy.replace("  handle /favicon.ico {", [`  ${MARKER}`, OLD, ...handle, "  handle /favicon.ico {"].join("\n"));
  assertThrows(() => guarded(bare([])), Error, "not the whole");
  // an unclosed handle: its `}` is the file's, so a cut to the next closing line would take the other handlers with it
  const open = `:8080 {\n  ${MARKER}\n${OLD}\n  handle @daprapi {\n    respond 404\n  handle /x {\n    respond 200\n`;
  assertThrows(() => guarded(open), Error, "not the whole");
});

// PRONTO-1462: what Caddy makes of the guard, not what the text says: the guard's route comes before every prefix's proxy.
/** The routes of an adapted config in the order Caddy runs them: the guard's and the first one of each prefix's `handle /<prefix>/*`. */
export function order(adapted: { apps?: { http?: { servers?: Record<string, { routes?: { match?: Record<string, unknown>[] }[] }> } } }) {
  const found: Record<string, number> = {};
  for (const server of Object.values(adapted.apps?.http?.servers ?? {})) {
    (server.routes ?? []).forEach((r, i) => {
      for (const m of r.match ?? []) {
        if ((m.path_regexp as { name?: string } | undefined)?.name === "daprapi") found.guard ??= i;
        for (const p of (m.path as string[] | undefined) ?? []) {
          const prefix = PREFIXES.find((x) => p.toLowerCase() === `/${x}/*`);
          if (prefix) found[prefix] ??= i;
        }
      }
    });
  }
  return found;
}

async function adapted(text: string) {
  const caddyBin = Deno.env.get("CADDY") ?? "caddy";
  const dir = await Deno.makeTempDir();
  try {
    await Deno.writeTextFile(`${dir}/Caddyfile`, text);
    const out = await new Deno.Command(caddyBin, { args: ["adapt", "--config", `${dir}/Caddyfile`, "--adapter", "caddyfile"], env: { PORT: "8080", CADDY_DOOR_PORT: "8443" }, clearEnv: true, stdout: "piped", stderr: "piped" }).output();
    assert(out.success, new TextDecoder().decode(out.stderr));
    return JSON.parse(new TextDecoder().decode(out.stdout));
  } finally {
    await Deno.remove(dir, { recursive: true });
  }
}

Deno.test("caddy runs the guard's route before every prefix's proxy, and the check notices a guard placed after them", async () => {
  const caddyBin = Deno.env.get("CADDY") ?? "caddy";
  let probe: Deno.CommandOutput | null = null;
  try {
    probe = await new Deno.Command(caddyBin, { args: ["version"], stdout: "null", stderr: "null" }).output();
  } catch { /* not installed */ }
  if (!probe?.success && Deno.env.get("CI")) throw new Error("caddy is not on PATH in CI: the adapt case must run (ci.yml puts the pinned caddy there)");
  if (!probe?.success) return void console.log("caddy is not on PATH: the route-order case is skipped here");
  const proxies = PREFIXES.map((p) => `  handle /${p}/* {\n    uri strip_prefix /${p}\n    reverse_proxy x:1\n  }`).join("\n");
  const door = `(app) {\n  handle /favicon.ico {\n    respond 204\n  }\n${proxies}\n}\n\n:{$PORT:8080} {\n  import app\n}\n`;
  const got = order(await adapted(guarded(door)));
  for (const p of PREFIXES) assert(got[p] !== undefined && got.guard !== undefined && got.guard < got[p], `${p}: ${JSON.stringify(got)}`);
  // the control: the same block after the proxies is a guard that never answers, and the check says so
  const after = guarded(door).split("\n");
  const from = after.indexOf(BEGIN), to = after.indexOf(END);
  const block = after.splice(from, to - from + 1);
  after.splice(after.indexOf("}", after.indexOf("  handle /electric/* {")), 0, ...block);
  const late = order(await adapted(after.join("\n")));
  assert(late.guard !== undefined && PREFIXES.some((p) => late.guard! > late[p]), `a guard after the proxies is seen: ${JSON.stringify(late)}`);
});

// PRONTO-1462 review: a cut never reaches a line outside the block's own two ends, and the line it names is the file's as given.
Deno.test("a begin with no end before a whole block later is refused, not cut through the lines between", () => {
  const lines = withOld().split("\n");
  const at = lines.indexOf(BEGIN);
  const stray = [...lines.slice(0, at), BEGIN, "  forward_auth auth:9000 {", "    uri /check", "  }", ...lines.slice(at)];
  assertThrows(() => guarded(stray.join("\n")), Error, `another begin at line ${at + 5}`);
  assert(stray.join("\n").includes("forward_auth"));
});

Deno.test("a legacy block indented deeper than two spaces ends at its own closing brace, and no other handler goes with it", () => {
  const four = (extra: string[]) => caddy.replace("  handle /favicon.ico {", [`    ${MARKER}`, `    ${OLD.trim()}`, "    handle @daprapi {", "      respond 404", ...extra, "  handle /favicon.ico {"].join("\n"));
  const out = guarded(four(["    }"]));
  assertEquals(out, guarded(caddy), "the four-space block is replaced whole, the favicon handler is kept");
  assert(out.includes("handle /favicon.ico {"));
});

Deno.test("a legacy block whose handle is never closed is refused, not run into the next handler", () => {
  const open = caddy.replace("  handle /favicon.ico {", [`  ${MARKER}`, OLD, "  handle @daprapi {", "    respond 404", "  handle /favicon.ico {"].join("\n"));
  assertThrows(() => guarded(open), Error, "not the whole");
  const deeper = caddy.replace("  handle /favicon.ico {", [`    ${MARKER}`, `    ${OLD.trim()}`, "    handle @daprapi {", "      respond 404", "  handle /favicon.ico {"].join("\n"));
  assertThrows(() => guarded(deeper), Error, "not the whole");
});

Deno.test("a half block names its line as the file gave it, bind lines and cut blocks not counted", () => {
  const given = `:8080 {\n  encode gzip\n${BEGIN}\n  handle /x {\n    respond 200\n  }\n`;
  // the file's lines: 1 site, 2 encode, 3 begin: the splice puts a bind after the site, which once shifted the number
  assertThrows(() => guarded(given), Error, "begin at line 3, end at line none");
});
