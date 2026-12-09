import { assert, assertEquals, assertRejects, assertThrows } from "jsr:@std/assert@1";
import { BEGIN, BIND, BLOCK, bound, END, GUARD, guarded, has, hasBind, isSite, MARKER, route } from "./guard.ts";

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
