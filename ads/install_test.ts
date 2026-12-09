// The installer writes the page's module where the app asks, and the generate
// step, again over an edit, and the app's spec once; it refuses a directory that
// is no pronto app, and a path out of the app.
const eq = (a: unknown, b: unknown, m: string) => { if (JSON.stringify(a) !== JSON.stringify(b)) throw new Error(`${m}: expected ${JSON.stringify(b)}, got ${JSON.stringify(a)}`); };
const install = (...args: string[]) => new Deno.Command(Deno.execPath(), { args: ["run", "--no-config", "--allow-read", "--allow-write", "--allow-run=git", new URL("./install.ts", import.meta.url).pathname, ...args] }).output();
const module = await Deno.readTextFile(new URL("./app/ads.js", import.meta.url));

Deno.test("an app gets the module, at ads/ads.js or where it names, regenerated", async () => {
  const app = await Deno.makeTempDir();
  await Deno.writeTextFile(`${app}/program.cue`, "package shop\n");
  eq((await install(app)).success, true, "installed");
  // The module is the template with its header naming the commit of this repo that last touched the template.
  const written = await Deno.readTextFile(`${app}/ads/ads.js`);
  const stamp = /^\/\/ Written by pronto-ads, generated from bsoneca\/pronto-plugins@[0-9a-f]{7,} \(ads\/app\/ads\.js\); regenerated, do not edit\.$/m;
  eq(stamp.test(written), true, "the header names the commit it was generated from");
  eq(written.replace(/^\/\/ Written by pronto-ads, generated from [^\n]*\n/m, "// Written by pronto-ads; regenerated, do not edit.\n"), module, "the module, but for its header");
  await Deno.writeTextFile(`${app}/ads/ads.js`, "edited\n");
  await install(app);
  eq(await Deno.readTextFile(`${app}/ads/ads.js`), written, "the host's file regenerated");
  await install(app, "web/src/ads.js");
  eq(await Deno.readTextFile(`${app}/web/src/ads.js`), written, "where the app names");
  for (const f of ["pronto/ads.cue", "ads/ads.nu", "ads/server.ts", "ads_plugin.cue", "ads/ads_site.js", "pronto/exports.nu", "pronto/layout.nu"]) await Deno.stat(`${app}/${f}`);
  const adsNu = await Deno.readTextFile(`${app}/ads/ads.nu`);
  if (!adsNu.includes("use ../pronto/layout.nu\n") || adsNu.includes("common/layout.nu")) throw new Error("ads.nu imports the layout resolver the app holds beside exports.nu");
  eq((await Deno.readTextFile(`${app}/ads_plugin.cue`)).includes("package shop\n"), true, "the ad document's CUE in the program's package");
  // The rule says where the page's module is, so that generate writes the origins beside it.
  eq((await Deno.readTextFile(`${app}/pronto/ads.cue`)).includes('ads route \\"web/src\\"'), true, "the rule names the module's folder");
  await Deno.stat(`${app}/web/src/ads_site.js`);
  await Deno.writeTextFile(`${app}/ads/ads_site.js`, "// generate's\n");
  await install(app);
  eq(await Deno.readTextFile(`${app}/ads/ads_site.js`), "// generate's\n", "the origins are generate's once written, not the installer's");
  const spec = await Deno.readTextFile(`${app}/ads_spec.cue`);
  eq(spec.split("\n")[0], "package shop", "the spec in the program's package");
  eq(/adsense: site:/.test(spec) && /adsense: frame:/.test(spec), true, "the spec names the origins");
  await Deno.writeTextFile(`${app}/ads_spec.cue`, spec + "// the app's own\n");
  await install(app);
  eq((await Deno.readTextFile(`${app}/ads_spec.cue`)).endsWith("// the app's own\n"), true, "the spec is the app's");
  await Deno.remove(app, { recursive: true });
});

Deno.test("no pronto app, or a path out of it, is refused", async () => {
  const dir = await Deno.makeTempDir();
  eq((await install(dir)).success, false, "no program.cue");
  await Deno.writeTextFile(`${dir}/program.cue`, "package shop\n");
  eq((await install(dir, "../x.js")).success, false, "out of the app");
  await Deno.writeTextFile(`${dir}/program.cue`, "// nothing\n");
  eq((await install(dir)).success, false, "a program that names no package");
  await Deno.writeTextFile(`${dir}/program.cue`, "package shop\n");
  eq((await install(dir, "/tmp/x.js")).success, false, "an absolute path");
  eq((await install(dir, 'a"b/x.js')).success, false, "a path a rule's quotes cannot hold");
  await Deno.remove(dir, { recursive: true });
});

Deno.test("an unexpected failure rejects, and the next ask starts again", async () => {
  const g = globalThis as unknown as Record<string, unknown>;
  const dialog = { dataset: {}, style: {}, append() {}, setAttribute() {}, addEventListener() {}, remove() {}, close() {}, showModal() { throw new Error("dialog refused"); } };
  g.document = { createElement: () => ({ ...dialog }), body: { append() {} } };
  const { rewarded } = await import(new URL("./app/ads.js", import.meta.url).href);
  const failed = async () => { try { await rewarded(); return null; } catch (e) { return (e as Error).message; } };
  eq(await failed(), "dialog refused", "the failure propagates, it is not settled as none");
  eq(await failed(), "dialog refused", "the next ask tries again: it is not stuck on the first failure");
  delete g.document;
});
