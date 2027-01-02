// The terminal as one script: omnishell at the app's pin, its interpreter
// unchanged, with this directory's browser and display. Run by build@android
// from the app's root: deno run -A --no-lock android/terminal/bundle.ts <omnishell-dir>.
import { transform, stop } from "npm:esbuild@0.25.12";
import { localRoots } from "./trust.ts";
import { inlineImports } from "./css.js";
// The app's shell on either layout of the pronto that wrote it (common/layout.ts, written into the app as pronto/layout.ts).
import { loadShell } from "../../../common/layout.ts";

const [omnishell] = Deno.args;
if (!omnishell) throw new Error("bundle: name omnishell's directory");
const here = new URL(".", import.meta.url).pathname;
const dir = "android/app/build/generated/terminal";
await Deno.mkdir(`${dir}/messages`, { recursive: true });
const map = `${dir}/imports.json`;
const esm = `${dir}/terminal.esm.js`;
await Deno.writeTextFile(map, JSON.stringify({ imports: { "omnishell/": `file://${omnishell.replace(/\/*$/, "")}/` } }));
const { success } = await new Deno.Command(Deno.execPath(), {
  args: ["bundle", "--quiet", "--no-lock", "--platform", "browser", "--import-map", map, `${here}main.js`, "-o", esm],
  stdout: "inherit",
  stderr: "inherit",
}).output();
if (!success) throw new Error("bundle: deno bundle failed");
// One script, since quickjs-kt cannot compile a module once SES is loaded. A
// module's own address only ever names files the bundle already holds.
const { code } = await transform(await Deno.readTextFile(esm), {
  format: "iife",
  target: "es2023",
  charset: "utf8",
  define: { "import.meta.url": JSON.stringify("https://terminal.invalid/omnishell/interpreter/bundled.js") },
  logLevel: "warning",
});
await stop();
await Deno.writeTextFile(`${dir}/terminal.js`, code);
await Deno.remove(esm);
await Deno.remove(map);
// The host-DOM hatches shell.json declares, each bundled into one module under modules/, at its address
// (hostDom.<name>.src), which is all TerminalEngine registers: QuickJS resolves no relative import between
// the app's files, so a hatch's own imports (a generated config.js, a library) are inlined here. A hatch
// android/android.json binds (`hatches: {<name>: {binding}}`, the hatch contract's binding.json, the same
// file the Unity host runs, and its own stylesheet, `css`) is this directory's bound.js over the app's pure module instead: the web's
// (three.js, a canvas) is never loaded.
const modulesDir = `${dir}/modules`;
await Deno.remove(modulesDir, { recursive: true }).catch(() => {});
const declared = JSON.parse(await Deno.readTextFile("android/android.json")).hatches ?? {};
const shell = await loadShell(".");
const hostDom = (shell.hostDom ?? {}) as Record<string, { src: string }>;
for (const name of Object.keys(declared)) {
  if (!hostDom[name]) throw new Error(`bundle: hatch ${name} is bound in android/android.json but shell.json declares no host-DOM hatch ${name}`);
}
// A hatch imports omnishell's own files by their path on the app's origin (/omnishell/...): the pinned omnishell.
const hatchMap = await Deno.makeTempFile({ dir: ".", prefix: ".hatch-map-", suffix: ".json" });
await Deno.writeTextFile(hatchMap, JSON.stringify({ imports: { "/omnishell/": `file://${omnishell.replace(/\/*$/, "")}/` } }));
for (const [name, { src }] of Object.entries(hostDom)) {
  if (!src?.startsWith("shell/hatches/")) throw new Error(`bundle: host-DOM hatch ${name} is not under shell/hatches/: ${src}`);
  const out = `${modulesDir}/${src.slice("shell/".length)}`;
  await Deno.mkdir(out.slice(0, out.lastIndexOf("/")), { recursive: true });
  const binding: string | undefined = declared[name]?.binding;
  // A bound hatch's own stylesheet (`css`, as Unity's has its .uss): an asset beside its module, linked while mounted.
  const css: string | undefined = declared[name]?.css;
  let href = null;
  if (css) {
    const sheet = `${out.slice(0, out.lastIndexOf("."))}.css`;
    await Deno.copyFile(css, sheet);
    href = `/shell/${sheet.slice(dir.length + 1)}`;
  }
  const entry = await Deno.makeTempFile({ dir: ".", prefix: ".hatch-", suffix: ".js" });
  try {
    if (binding) {
      const json = await Deno.readTextFile(binding);
      const { module } = JSON.parse(json);
      await Deno.writeTextFile(entry, [
        `import * as hatch from ${JSON.stringify(`./${module}`)};`,
        `import { bound } from ${JSON.stringify(`${here}bound.js`)};`,
        `export default bound(${JSON.stringify(name)}, ${json.trim()}, hatch, { css: ${JSON.stringify(href)} });`,
      ].join("\n"));
    } else {
      await Deno.writeTextFile(entry, `export { default } from ${JSON.stringify(`./${src}`)};\n`);
    }
    const made = await new Deno.Command(Deno.execPath(), {
      args: ["bundle", "--quiet", "--no-lock", "--platform", "browser", "--import-map", hatchMap, entry, "-o", out],
      stdout: "inherit",
      stderr: "inherit",
    }).output();
    if (!made.success) throw new Error(`bundle: hatch ${name} did not bundle`);
  } finally {
    await Deno.remove(entry);
  }
  console.log(binding ? `hatch ${name}: bound by ${binding}` : `hatch ${name}: ${src}`);
}
await Deno.remove(hatchMap);
// SES at omnishell's own pin, so the phone's cage is the page's.
await Deno.copyFile(`${omnishell}/interpreter/vendor/ses.umd.min.js`, `${dir}/ses.umd.min.js`);
// A stylesheet that @imports another is shipped with the import inlined where it stood: the compiler
// reads each sheet whole and does not follow an import. The rewritten copy lands in terminal-css, an asset
// directory of the debug, release and rehearsal source sets (not main, whose ../../shell holds the original:
// one path in two directories of a source set is a duplicate asset AGP refuses), which outrank main.
const readSheet = (path: string): string | null => {
  try { return Deno.readTextFileSync(`shell/${path}`); } catch (e) {
    if (e instanceof Deno.errors.NotFound) return null;
    throw e;
  }
};
const sheetsOf = (sub: string): string[] => {
  const out: string[] = [];
  try {
    for (const f of Deno.readDirSync(`shell/${sub}`)) {
      const path = sub ? `${sub}/${f.name}` : f.name;
      if (f.isDirectory) out.push(...sheetsOf(path));
      else if (f.isFile && f.name.endsWith(".css")) out.push(path);
    }
  } catch (e) {
    if (!(e instanceof Deno.errors.NotFound)) throw e;
  }
  return out;
};
const cssDir = "android/app/build/generated/terminal-css";
await Deno.remove(cssDir, { recursive: true }).catch(() => {});
// Omnishell opens one shell.json even for split routes, schema and seed.
// Use the same overlay so a legacy shell/shell.json cannot collide with it.
await Deno.mkdir(cssDir, { recursive: true });
await Deno.writeTextFile(`${cssDir}/shell.json`, JSON.stringify(shell));
// Android reads sfnt fonts, not WOFF2. Decode the local faces once at build
// time and give the CSS compiler and DivKit the same family names.
const fonts = new Map<string, string>();
for (const path of sheetsOf("")) {
  const text = readSheet(path)!;
  for (const [, face] of text.matchAll(/@font-face\s*\{([^}]*)\}/gi)) {
    const family = /font-family\s*:\s*([^;]+)/i.exec(face)?.[1].trim().replace(/^["']|["']$/g, "").toLowerCase();
    const src = /url\(\s*["']?([^"')]+\.(?:woff2|ttf|otf))["']?\s*\)/i.exec(face)?.[1];
    if (!family || !src || fonts.has(family) || /font-style\s*:\s*(italic|oblique)/i.test(face)) continue;
    const url = new URL(src, `https://terminal.invalid/shell/${path}`);
    if (url.origin !== "https://terminal.invalid" || !url.pathname.startsWith("/shell/")) continue;
    try {
      const bytes = await Deno.readFile(url.pathname.slice(1));
      const font = /\.woff2$/i.test(src) ? await (await import("npm:wawoff2@2.0.1")).default.decompress(bytes) : bytes;
      const file = `terminal-font-${fonts.size}.ttf`;
      await Deno.writeFile(`${cssDir}/${file}`, font);
      fonts.set(family, file);
    } catch (e) {
      console.warn(`font ${family} unavailable: ${e}`);
    }
  }
  if (!/@import\b/i.test(text)) continue;
  const inlined = inlineImports(text, path, readSheet);
  if (inlined === text) continue;
  await Deno.mkdir(`${cssDir}/${path.includes("/") ? path.slice(0, path.lastIndexOf("/")) : "."}`, { recursive: true });
  await Deno.writeTextFile(`${cssDir}/${path}`, inlined);
  console.log(`stylesheet ${path}: @import inlined`);
}
await Deno.writeTextFile(`${cssDir}/terminal-fonts.json`, JSON.stringify(Object.fromEntries(fonts)));
// The catalogues the interpreter fetches beside the screens, under the same names.
try {
  for await (const f of Deno.readDir("messages")) if (f.name.endsWith(".json")) await Deno.copyFile(`messages/${f.name}`, `${dir}/messages/${f.name}`);
} catch (e) {
  if (!(e instanceof Deno.errors.NotFound)) throw e;
}
// A debug build trusts the machine's local stack: its door (Caddy) serves https://localhost
// under Caddy's local root, reached through adb reverse; mkcert's root too, where there is one.
// Never in a release build.
const res = "android/app/build/generated/debug-res";
await Deno.mkdir(`${res}/xml`, { recursive: true });
await Deno.mkdir(`${res}/raw`, { recursive: true });
const roots = await localRoots();
const trusted: string[] = [];
for (const name of ["local_caddy", "local_ca", "local_stack"]) {
  if (roots[name]) {
    await Deno.writeTextFile(`${res}/raw/${name}.pem`, roots[name]);
    trusted.push(name);
  } else {
    await Deno.remove(`${res}/raw/${name}.pem`).catch(() => {});
  }
}
await Deno.writeTextFile(`${res}/xml/local_stack.xml`, `<?xml version="1.0" encoding="utf-8"?>
<network-security-config>
    <base-config cleartextTrafficPermitted="true">
        <trust-anchors>
            <certificates src="system" />${trusted.map((n) => `\n            <certificates src="@raw/${n}" />`).join("")}
        </trust-anchors>
    </base-config>
</network-security-config>
`);
console.log(`bundled ${dir}/terminal.js: ${code.length} bytes`);
