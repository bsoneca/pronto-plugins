// Runs one Gradle task for android/bayt.cue, from android/, so that bayt never stores what Gradle made of other
// sources than those it took its key from. bayt takes the key before Gradle runs and stores the result after, and
// Gradle notes a task's inputs before the task reads them: a source changed in between would be filed under the older
// one by both. So:
// - one build at a time holds .inputs' lock, which its process loses when it ends, however it ends;
// - a build whose sources or bundle are newer than .inputs at its end fails, and bayt stores nothing (a folder is
//   newer when a file left it; Gradle makes its own folders in this one and in app/);
// - .gradle/unsure stays after such a build, or one cut short, and the next one starts clean.
// Gradle's own build cache, off by default, would keep a wrong note past that.
const [task] = Deno.args;
const missing = (e: unknown) => {
  if (e instanceof Deno.errors.NotFound) return null;
  throw e;
};
const bundled = ["app/build/generated/terminal", "app/build/generated/terminal-css", "app/build/generated/debug-res"];
const made = ["build", "app/build", "app/.cxx", ".gradle", ".kotlin", ".bayt", ".task"];

// Everything Gradle made, but not the bundle, which bundle.ts has just written.
async function clean(path: string) {
  if (bundled.includes(path)) return;
  if (!bundled.some((kept) => kept.startsWith(`${path}/`))) return void await Deno.remove(path, { recursive: true }).catch(missing);
  for (const entry of await Array.fromAsync(Deno.readDir(path)).catch(missing) ?? []) await clean(`${path}/${entry.name}`);
}

const inputs = await Deno.open(".inputs", { read: true, write: true });
await inputs.lock(true);
const since = (await inputs.stat()).mtime!;

const changed: string[] = [];
async function look(path: string) {
  if (made.includes(path)) return;
  const info = await Deno.lstat(path).catch(missing);
  if (!info || (info.mtime! > since && path !== "app")) changed.push(path);
  if (info?.isDirectory) for await (const entry of Deno.readDir(path)) await look(`${path}/${entry.name}`);
}

if (await Deno.lstat(".gradle/unsure").catch(missing)) {
  for (const path of ["build", "app/build", "app/.cxx", ".gradle"]) await clean(path);
}
await Deno.mkdir(".gradle", { recursive: true });
await Deno.writeTextFile(".gradle/unsure", "");
const { code } = await new Deno.Command("gradle", { args: ["--console=plain", "--no-build-cache", task], stdin: "null" }).spawn().status;

for await (const entry of Deno.readDir(".")) await look(entry.name);
for (const path of ["../shell", ...bundled]) await look(path);
if (changed.length) {
  console.error(`changed while Gradle ran, build again: ${changed.join(" ")}`);
  Deno.exit(1);
}
await Deno.remove(".gradle/unsure");
Deno.exit(code);
