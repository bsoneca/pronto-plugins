// What the native suite's cases call (tests/unit/native.cue): the shared host contract (native/*.cue) read by
// `cue export`, the host battery run on the headless engine (native/deno_host.ts), the Android host held to the
// contract (its Kotlin bridges, its bundle's callbacks), and its generated files held to a golden of digests
// (android/golden/*.json, written when GOLDEN_UPDATE=1).
import { createHash } from "node:crypto";
import { installAudio } from "../../android/template/terminal/audio.js";
import { installBlobs, pdfOf } from "../../android/template/terminal/blobs.js";

const root = new URL("../../", import.meta.url).pathname;
const decode = (b) => new TextDecoder().decode(b);

function cue(args) {
  const o = new Deno.Command(Deno.env.get("CUE") ?? "cue", { args, cwd: root, stdout: "piped", stderr: "piped" }).outputSync();
  if (!o.success) throw new Error(`cue ${args.join(" ")}: ${decode(o.stderr)}`);
  return decode(o.stdout);
}

/** An expression of a package, exported: native.exportOf("./native", "bridges.__native_fetch.group"). */
export const exportOf = (pkg, expr, tags) => JSON.parse(cue(["export", pkg, ...(tags ?? []).flatMap((t) => ["-t", t]), "-e", expr, "--out", "json"]));

const read = (path) => Deno.readTextFileSync(root + path);
const sorted = (l) => [...l].sort();

/** A host source without its comments, so an old line kept as a comment is not read as live code (`//__HEALTH__`, the marker, is kept). Double-quoted strings are
 * kept whole, except a string nested in `${...}` or `\(...)` and a triple-quoted string with quotes inside; single-quoted and backtick strings and regex
 * literals are not known either. A `//` inside any of these cuts the rest of its line, so a wrong argument later on that line is not seen
 * (none of the three host files has one today). */
const code = (t) => t.replace(/"(?:\\.|[^"\\\n])*"|\/\*[\s\S]*?\*\/|\/\/(?!__).*/g, (m) => (m[0] === '"' ? m : ""));
const hostCode = (path) => code(read(path));

export async function playClips() {
  const g = { URL: class extends URL {}, location: new URL("https://app.invalid/") };
  const calls = [];
  const clip = installAudio(g, (id, ...args) => calls.push({ id, args }), installBlobs(g));
  const pack = clip("https://app.invalid/shell/voice.mp3", 400);
  const url = g.URL.createObjectURL(new g.Blob([pack.slice(30, 240).slice(-75)], { type: "audio/mpeg" }));
  const audio = new g.Audio(url);
  let ended = 0;
  audio.onended = () => ended++;
  const first = audio.play();
  g.__onAudio(calls[0].id, "playing");
  await first;
  audio.pause();
  const replay = audio.play();
  g.__onAudio(calls[0].id, "ended");
  g.__onAudio(calls[2].id, "playing");
  await replay;
  g.__onAudio(calls[2].id, "ended");
  g.URL.revokeObjectURL(url);
  const revoked = await audio.play().then(() => false, () => true);
  audio.src = "https://elsewhere.invalid/shell/voice.mp3";
  const external = await audio.play().then(() => false, () => true);
  return { calls: calls.map((c) => c.args), ended, revoked, external };
}

/** A blob of these parts (a list is bytes): its bytes, a slice's, and what a packaged clip's say. */
export async function blobBytes(parts, from, to) {
  const g = { URL: class extends URL {}, TextEncoder, TextDecoder, location: new URL("https://app.invalid/") };
  const urls = installBlobs(g);
  // A view that starts inside its buffer, as a chunk of a larger read does.
  const view = (list) => new Uint8Array([9, ...list, 9]).subarray(1, list.length + 1);
  const blob = new g.Blob(parts.map((p) => Array.isArray(p) ? view(p) : p), { type: "application/pdf" });
  const bytes = async (b) => [...new Uint8Array(await b.arrayBuffer())];
  const url = g.URL.createObjectURL(blob), held = urls.get(url) === blob;
  g.URL.revokeObjectURL(url);
  return {
    whole: await bytes(blob), size: blob.size, type: blob.type, sliced: await bytes(blob.slice(from, to)), text: await blob.slice(-2).text(),
    clip: await new g.Blob([{ path: "voice.mp3", offset: 0, size: 4 }]).arrayBuffer().then(() => null, (e) => e.name),
    revoked: held && !urls.has(url),
  };
}

/** Which of these types make a blob the phone's PDF viewer is given. */
export function pdfTypes(types) {
  const g = { URL: class extends URL {}, TextEncoder, TextDecoder, location: new URL("https://app.invalid/") };
  installBlobs(g);
  return types.filter((type) => pdfOf(new g.Blob(["%PDF"], { type })));
}

/** The battery run on the headless engine: the cases that failed. */
export function battery() {
  const dir = Deno.makeTempDirSync();
  try {
    Deno.writeTextFileSync(`${dir}/battery.json`, JSON.stringify(exportOf("./native", "battery")));
    const o = new Deno.Command(Deno.execPath(), {
      args: ["run", "--no-config", "--allow-read", "--allow-env", `${root}native/deno_host.ts`, `${dir}/battery.json`],
      stdout: "piped", stderr: "piped",
    }).outputSync();
    if (!o.success) throw new Error(`the battery's host failed: ${decode(o.stderr)}`);
    const results = JSON.parse(decode(o.stdout));
    return { failed: results.filter((r) => !r.ok) };
  } finally {
    Deno.removeSync(dir, { recursive: true });
  }
}

/** The bridges the contract names against the ones Android's engine defines: what is missing from Android, and what it adds. */
export function androidBridges() {
  const contract = Object.keys(exportOf("./native", "bridges"));
  const have = [...hostCode("android/template/terminal/app/src/main/kotlin/TerminalEngine.kt").matchAll(/qjs\.function\("(__native_\w+)"\)/g)].map((m) => m[1]);
  return { missing: sorted(contract.filter((n) => !have.includes(n))), extra: sorted(have.filter((n) => !contract.includes(n))) };
}

/** The bridges the contract names against the ones iOS's engine defines (Swift's `bind`, the prelude's globals): what is missing, and what it adds. */
export function iosBridges() {
  const contract = Object.keys(exportOf("./native", "bridges"));
  const have = [
    ...hostCode("ios/template/Sources/TerminalEngine.swift").matchAll(/bind\("(__native_\w+)"/g),
    ...hostCode("ios/template/Sources/Resources/prelude.js").matchAll(/globalThis\.(__native_\w+) =/g),
  ].map((m) => m[1]);
  return { missing: sorted(contract.filter((n) => !have.includes(n))), extra: sorted(have.filter((n) => !contract.includes(n))) };
}

/** The contract's argument list of a bridge as text, a nullable position marked `?`: "(int, string, string, json, string?)". */
const contractArgs = (b) => `(${b.args.map((t, i) => t + (b.nullable.includes(i) ? "?" : "")).join(", ")})`;

/** Each host states a value's type in its own words; two contract types (`string`, `json`) are both text to a host. */
const kotlinType = { string: "String", json: "String", int: "Number", bool: "Boolean" };
const swiftType = { string: "String", json: "String", int: "Int", bool: "Bool" };

/** The text of Kotlin's `qjs.function("name") { a -> ... }` block, up to the next one. */
function kotlinBody(text, name) {
  const start = text.indexOf(`qjs.function("${name}")`);
  if (start < 0) return null;
  const end = text.slice(start + 1).search(/qjs\.function\(|\/\/__|\n {4}\}\n/);
  return text.slice(start, end < 0 ? undefined : start + 1 + end);
}

/** The arguments Android's bridge reads, by position: `a[i] as String` is text, `as Number` an int, `as Boolean` a bool, a trailing `?` is null allowed,
 * and an `a[i]` inside a `${...}` is text (an `a[i]` inside a string literal is read as if it were code; only `$a` and `$a[i]` are not seen, and an argument that is only logged counts as read; a bare word `a` inside a string fails loudly as unreadable). Null (unreadable) when the block's parameter is not `a ->` or `_ ->`, when `a` is used any way but `a[<number>]`,
 * when a read has no type outside a `${...}`, or when two reads of a position disagree. A position never read is a gap (null) in the list. */
function kotlinArgs(body) {
  const header = body.match(/^qjs\.function\("\w+"\)\s*\{\s*(a|_)\s*->/);
  if (!header) return null;
  const rest = body.slice(header[0].length);
  if (/(?<![\w.$])a\b(?!\[\d+\])/.test(rest)) return null;
  const seen = [];
  for (const m of rest.matchAll(/(\$\{)?(?<![\w.$])a\[(\d+)\](?: as (\w+)(\?)?)?/g)) {
    const [, template, index, type, nullable] = m;
    if (!type && !template) return null;
    const read = type ? { type, nullable: !!nullable } : { type: "String", nullable: false };
    const before = seen[Number(index)];
    if (before && (before.type !== read.type || before.nullable !== read.nullable)) return null;
    seen[Number(index)] = read;
  }
  return Array.from(seen, (a) => a ?? null);
}

/** Swift's `bind("name", { ... } as @convention(block) (String, Int) -> Any?)`: the block's parameter types, in order, or null where there is no such block. */
function swiftArgs(text, name) {
  const at = text.indexOf(`bind("${name}"`);
  if (at < 0) return null;
  const next = text.indexOf('bind("', at + 1);
  const m = text.slice(at, next < 0 ? undefined : next).match(/as @convention\(block\) \(([^)]*)\) ->/);
  return m ? m[1].split(",").map((t) => t.trim()).filter(Boolean).map((t) => ({ type: t.replace(/\?$/, ""), nullable: t.endsWith("?") })) : null;
}

/** A host's arguments against the contract's: nothing when each position has the contract's type and nullability; else a line naming the bridge and the host.
 * `got` null, a gap, or a position with no type is a bridge this check cannot read, which is a mismatch too, never a skip. */
function compareArgs(host, name, bridge, got, hostTypes) {
  const want = contractArgs(bridge);
  const read = got === null || got.some((a) => a === null) ? null : got;
  const ok = read !== null && read.length === bridge.args.length &&
    read.every((a, i) => a.type === hostTypes[bridge.args[i]] && a.nullable === bridge.nullable.includes(i));
  if (ok) return [];
  const have = read === null ? "arguments this check cannot read" : `(${read.map((a) => a.type + (a.nullable ? "?" : "")).join(", ")})`;
  return [`${host} ${name}: has ${have}, the contract says ${want}`];
}

/** Android's bridges against the contract's argument count, types and nullable positions (what native/bridges.cue says; the result is not stated at the call, so not held):
 * the mismatches, each naming the host and the bridge. Kotlin states an argument where it reads `a[i]`, so a bridge that reads fewer or more than the contract is a mismatch. */
export function androidSignatures() {
  const contract = exportOf("./native", "bridges");
  const text = hostCode("android/template/terminal/app/src/main/kotlin/TerminalEngine.kt");
  return Object.entries(contract).flatMap(([name, bridge]) => {
    const body = kotlinBody(text, name);
    return body === null ? [] : compareArgs("android", name, bridge, kotlinArgs(body), kotlinType);
  });
}

/** iOS's bridges against the contract the same way: the block's parameter types for Swift's `bind`, the parameter count alone for the prelude's JS functions (JS states no types). */
export function iosSignatures() {
  const contract = exportOf("./native", "bridges");
  const swift = hostCode("ios/template/Sources/TerminalEngine.swift");
  const prelude = hostCode("ios/template/Sources/Resources/prelude.js");
  return Object.entries(contract).flatMap(([name, bridge]) => {
    if (swift.includes(`bind("${name}"`)) return compareArgs("ios", name, bridge, swiftArgs(swift, name), swiftType);
    if (!new RegExp(`globalThis\\.${name}\\s*=`).test(prelude)) return [];
    const js = prelude.match(new RegExp(`globalThis\\.${name}\\s*=\\s*\\(([^()]*)\\)\\s*=>`));
    const params = js ? js[1].split(",").map((p) => p.trim()).filter(Boolean) : null;
    if (params === null || !params.every((p) => /^[A-Za-z_$][\w$]*$/.test(p))) return [`ios ${name}: has arguments this check cannot read, the contract says ${contractArgs(bridge)}`];
    return params.length === bridge.args.length ? [] : [`ios ${name}: has ${params.length} arguments, the contract says ${contractArgs(bridge)}`];
  });
}

/** The files iOS writes from native/ against native/'s text: the paths that differ. */
export function iosSharedSources() {
  const files = exportOf("./ios/export", "files", ["app=emit"]);
  const same = { "ios/Sources/Resources/ses.umd.min.js": "native/ses.umd.min.js", "ios/Tests/Resources/passkeys.js": "native/passkeys.js", "ios/Tests/Resources/battery.js": "native/battery.js" };
  const battery = exportOf("./native", "battery");
  return [
    ...Object.entries(same).filter(([out, src]) => files[out].text !== read(src)).map(([out]) => out),
    ...(files["ios/Tests/Resources/battery.json"].text === JSON.stringify(battery) ? [] : ["ios/Tests/Resources/battery.json"]),
  ];
}

/** The callbacks the contract names against the ones Android's bundle defines. */
export function androidCallbacks() {
  const contract = Object.keys(exportOf("./native", "callbacks"));
  const optional = Object.values(exportOf("./native", "extensions")).map((e) => e.answers.name);
  const text = ["browser.js", "audio.js", "display.js", "main.js"].map((f) => read(`android/template/terminal/${f}`)).join("\n");
  const have = [...text.matchAll(/\b(?:g|globalThis)\.(__(?:on[A-Z]\w*|goBack))\s*=/g)].map((m) => m[1]).filter((n) => !optional.includes(n));
  return { missing: sorted(contract.filter((n) => !have.includes(n))), extra: sorted(have.filter((n) => !contract.includes(n))) };
}

const digest = (text) => createHash("sha256").update(text).digest("hex");

/** The files a host (android, ios) writes for an app, by tags, as path to SHA-256 of the text. */
function filesDigests(host, tags) {
  const files = exportOf(`./${host}/export`, "files", tags);
  return Object.fromEntries(Object.keys(files).sort().map((p) => [p, digest(files[p].text) + (files[p].seed ? " seed" : "") + (files[p].merge ? " merge" : "")]));
}

/** The paths whose generated text differs from the golden `<host>/golden/<name>.json` (all of them, new and gone, named); the host is android unless a third argument says ios. */
export function golden(name, tags, host = "android") {
  const now = filesDigests(host, tags);
  const file = `${root}${host}/golden/${name}.json`;
  if (Deno.env.get("GOLDEN_UPDATE") === "1") {
    Deno.mkdirSync(`${root}${host}/golden`, { recursive: true });
    Deno.writeTextFileSync(file, JSON.stringify(now, null, 2) + "\n");
  }
  const want = JSON.parse(Deno.readTextFileSync(file));
  return sorted(new Set([...Object.keys(now), ...Object.keys(want)])).filter((p) => now[p] !== want[p]);
}

/** Whether `cue export` of the expression fails, for a spec that must be refused: exportFails("./ios/export", "files", ["app=x", "config=..."]). */
export function exportFails(pkg, expr, tags) {
  try {
    exportOf(pkg, expr, tags);
    return false;
  } catch (_) {
    return true;
  }
}

/** The tool pins of the iOS host's drop-in (ios/host.cue's miseConf) that differ from this repository's own (.mise.toml): none, or each tool with both lines. */
export function iosPinsDrift() {
  const pins = (text) => Object.fromEntries([...text.matchAll(/^("aqua:[^"]+") = (.*)$/gm)].map((m) => [m[1], m[2]]));
  const repo = pins(read(".mise.toml"));
  const app = pins(exportOf("./ios/export", "files", ["app=emit"])[".config/mise/conf.d/ios.toml"].text);
  return Object.keys(app).filter((tool) => repo[tool] !== app[tool]).map((tool) => `${tool}: repo ${repo[tool]}, app ${app[tool]}`);
}

/** Where __native_open may hand an address (native/bridges.cue `open`, PRONTO-1878): each host's engine names the schemes and asks its policy before it hands an address on,
 * and the cases the hosts' own tests loop over (Android's android_cases.json, iOS's open.json) are the contract's. */
export function openPolicy() {
  const open = exportOf("./native", "open");
  const kotlin = hostCode("android/template/terminal/app/src/main/kotlin/TerminalEngine.kt");
  const swift = hostCode("ios/template/Sources/TerminalEngine.swift");
  const lacks = (text) => open.schemes.filter((scheme) => !text.includes(`"${scheme}"`));
  const android = JSON.parse(exportOf("./android/export", "files", ["app=emit"])["android/app/src/test/resources/android_cases.json"].text);
  const ios = exportOf("./ios/export", "files", ["app=emit"])["ios/Tests/Resources/open.json"].text;
  return {
    kotlinLacks: lacks(kotlin),
    swiftLacks: lacks(swift),
    kotlinAsks: kotlin.includes("OpenPolicy.allows(url, ownScheme)") && kotlin.includes("if (OpenPolicy.allows(url, ownScheme)) onOpen(url)"),
    swiftAsks: swift.includes("if TerminalEngine.opens(url, own: config.ownScheme) { config.onOpen(url) }"),
    androidCases: JSON.stringify(android.open) === JSON.stringify(open.cases),
    iosCases: ios === JSON.stringify(open.cases),
    refusals: open.cases.filter((c) => !c.allowed).length,
  };
}

/** How many bytes __native_random gives (native/bridges.cue `random`, PRONTO-2338): both hosts' own limit is the contract's `max`, the Android bridge goes through
 * RandomPolicy.bytes, the cases the hosts' tests loop over (android_cases.json, random.json) are the contract's, and the page's getRandomValues refuses more than `max`
 * (run here over a bridge that gives what the host would) rather than leave the rest of the array zeros. */
export function randomPolicy() {
  const random = exportOf("./native", "random");
  const kotlin = hostCode("android/template/terminal/app/src/main/kotlin/TerminalEngine.kt");
  const swift = hostCode("ios/template/Sources/TerminalEngine.swift");
  const browser = read("android/template/terminal/browser.js");
  const android = JSON.parse(exportOf("./android/export", "files", ["app=emit"])["android/app/src/test/resources/android_cases.json"].text);
  const ios = exportOf("./ios/export", "files", ["app=emit"])["ios/Tests/Resources/random.json"].text;
  const most = kotlin.match(/const val MOST = (\d+)/)?.[1];
  const bound = swift.match(/bind\("__native_random"[\s\S]*?min\(max\(count, 0\), (\d+)\)/)?.[1];
  const source = browser.match(/getRandomValues: (\(a\) => \{[\s\S]*?\n {2}\}),\n\};/)?.[1];
  const page = (length) => {
    const get = new Function("__native_random", `return (${source});`)((n) => JSON.stringify(Array.from({ length: Math.min(n, random.max) }, () => 7)));
    const filled = new Uint8Array(length);
    try {
      get(filled);
      return { filled: filled.every((b) => b === 7) };
    } catch (e) {
      return { threw: e.name, filled: filled.some((b) => b !== 0) };
    }
  };
  return {
    kotlinMost: Number(most) === random.max,
    swiftBound: Number(bound) === random.max,
    kotlinCalls: kotlin.includes("JSONArray(RandomPolicy.bytes((a[0] as Number).toInt(), random)"),
    androidCases: JSON.stringify(android.random) === JSON.stringify(random.cases),
    iosCases: ios === JSON.stringify(random.cases),
    pageAtMost: page(random.max),
    pageOverMost: page(random.max + 1),
  };
}
