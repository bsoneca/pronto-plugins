// The installer writes an app's flags files in its own package, regenerates
// the host's on every run, and leaves the app's spec alone once written.
const eq = (a: unknown, b: unknown, m: string) => { if (JSON.stringify(a) !== JSON.stringify(b)) throw new Error(`${m}: expected ${JSON.stringify(b)}, got ${JSON.stringify(a)}`); };
const install = async (app: string) => {
  const out = await new Deno.Command(Deno.execPath(), { args: ["run", "--no-config", "--allow-read", "--allow-write", new URL("./install.ts", import.meta.url).pathname, app] }).output();
  if (!out.success) throw new Error(new TextDecoder().decode(out.stderr));
};

Deno.test("an app gets flags in its own package, and keeps its spec", async () => {
  const app = await Deno.makeTempDir();
  await Deno.writeTextFile(`${app}/program.cue`, "package shop\n");
  await install(app);
  const plugin = await Deno.readTextFile(`${app}/flags_plugin.cue`);
  eq(plugin.split("\n")[1], "package shop", "the program's package");
  eq(plugin.includes("__PACKAGE__"), false, "no placeholder left");
  const spec = await Deno.readTextFile(`${app}/flags_spec.cue`);
  eq(spec.split("\n")[0], "package shop", "the spec's package");
  for (const f of ["flags/flags.nu", "pronto/flags.cue", "pronto/layout.nu"]) await Deno.stat(`${app}/${f}`);
  eq((await Deno.readTextFile(`${app}/flags/flags.nu`)).includes("use ../pronto/layout.nu\n"), true, "flags.nu imports the layout resolver the app holds beside exports.nu");
  await Deno.writeTextFile(`${app}/flags_spec.cue`, spec + "// the app's own\n");
  await Deno.writeTextFile(`${app}/flags_plugin.cue`, "edited\n");
  await install(app);
  eq((await Deno.readTextFile(`${app}/flags_spec.cue`)).endsWith("// the app's own\n"), true, "the spec is the app's");
  eq(await Deno.readTextFile(`${app}/flags_plugin.cue`), plugin, "the host's file regenerated");
  await Deno.remove(app, { recursive: true });
});

Deno.test("an app whose program names no package is refused", async () => {
  const app = await Deno.makeTempDir();
  await Deno.writeTextFile(`${app}/program.cue`, "// nothing\n");
  let refused = false;
  try { await install(app); } catch { refused = true; }
  eq(refused, true, "refused");
  await Deno.remove(app, { recursive: true });
});

// Upstream's writer, which reads flags.flagd.json and writes program_flags.cue before it evaluates, runs at this priority
// (upstream's distribution/config.cue, rulemap "pronto"). The plugin's rule must run before it.
const UPSTREAM_WRITER_PRIORITY = 1;

Deno.test("an installed app gets the rule and the command for upstream's flags, before upstream's writer, writing nothing until it opts in", async () => {
  const app = await Deno.makeTempDir();
  await Deno.writeTextFile(`${app}/program.cue`, "package shop\n");
  await install(app);
  const rules = await Deno.readTextFile(`${app}/pronto/flags.cue`);
  const rule = /"flags-upstream": \{"priority":(-?\d+),"cmds":\[\{"do":"([^"]*)"\}\]\}/.exec(rules);
  eq(rule !== null, true, "the rule");
  eq(Number(rule![1]) < UPSTREAM_WRITER_PRIORITY, true, "runs before upstream's writer, which reads what it writes");
  eq(rule![2], "use ./flags/flags.nu; use ./pronto/exports.nu; exports of flagupstream | flags upstream", "reads the shared export");
  eq((await Deno.readTextFile(`${app}/flags/flags.nu`)).includes("export def upstream []"), true, "the command");
  const exportsNu = await Deno.readTextFile(`${app}/pronto/exports.nu`);
  eq(exportsNu.includes('{name: "flagupstream",'), true, "the export is in the shared registry");
  eq(rules.includes('"flags-sql": {"priority":0,"cmds":[{"do":"use ./flags/flags.nu; use ./pronto/exports.nu; let name = (exports of flagmigration | from json); exports of flagsql | flags sql $name"}]}'), true, "the SQL rule reads the migration's name");
  eq(exportsNu.includes('{name: "flagmigration", expr: "[if flagd.migration != _|_ {flagd.migration}, null][0]", rule: "flags"}'), true, "and the registry tolerates a plugin without it");
  eq(exportsNu.includes('expr: "[if flagd.upstream != _|_ {flagd.upstream}, null][0]"'), true, "as it does for flagd.upstream");
  eq((await Deno.readTextFile(`${app}/flags_spec.cue`)).includes("flags_upstream.cue"), true, "the spec says where the opt-in goes");
  await Deno.remove(app, { recursive: true });
});
