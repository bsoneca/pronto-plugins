// Writes android/.inputs, the digest of what a debug APK holds from outside android/, which is all that
// android/bayt.cue's fingerprint sees by itself. Run from the app's root after bundle.ts: the bundle is
// digested as built, so whatever it read (omnishell wherever mise finds it, a hatch bound anywhere in the app,
// the machine's local roots) counts without being named here.
const digest = async (bytes: Uint8Array<ArrayBuffer>) =>
  Array.from(new Uint8Array(await crypto.subtle.digest("SHA-256", bytes)), (b) => b.toString(16).padStart(2, "0")).join("");
const missing = (e: unknown) => {
  if (e instanceof Deno.errors.NotFound) return null;
  throw e;
};

// One build at a time: gradle.ts holds this lock while it runs.
const inputs = await Deno.open("android/.inputs", { write: true, create: true });
const waiting = setTimeout(() => console.error("waiting for the build that runs in android/"), 1000);
await inputs.lock(true);
clearTimeout(waiting);

const started = new Date();
const lines: string[] = [];
async function add(path: string, name = path) {
  const info = await Deno.stat(path).catch(missing);
  if (info?.isDirectory) {
    for await (const entry of Deno.readDir(path)) await add(`${path}/${entry.name}`, `${name}/${entry.name}`);
  } else lines.push(`file ${name} ${info ? await digest(await Deno.readFile(path)) : "none"}`);
}
// Gradle packages shell/ whole, ignored files too (an index `generate` builds, say), beside the bundle.
for (const path of ["shell", "android/app/build/generated/terminal", "android/app/build/generated/terminal-css", "android/app/build/generated/debug-res"]) await add(path);

// What Gradle takes from the machine: the tools mise resolved, by their versioned folders, the user's
// properties, and the key a debug build is signed with (Gradle makes it on the first build).
const env = Deno.env.toObject();
const gradle = new TextDecoder().decode((await new Deno.Command("sh", { args: ["-c", "command -v gradle"] }).output()).stdout).trim();
for (const [name, value] of Object.entries({ JAVA_HOME: env.JAVA_HOME, ANDROID_HOME: env.ANDROID_HOME, gradle })) {
  if (!value) throw new Error(`build@android has no ${name}: run it through ./saytw, which takes the tools from mise`);
}
lines.push(`tool java ${env.JAVA_HOME}`, `tool sdk ${env.ANDROID_HOME}`, `tool gradle ${gradle}`);
await add(`${env.GRADLE_USER_HOME ?? `${env.HOME}/.gradle`}/gradle.properties`, "gradle.properties");
await add(`${env.ANDROID_USER_HOME ?? `${env.HOME}/.android`}/debug.keystore`, "debug.keystore");
for (const [name, value] of Object.entries(env)) {
  if (name.startsWith("ORG_GRADLE_PROJECT_")) lines.push(`property ${name} ${await digest(new TextEncoder().encode(value))}`);
}
await Deno.writeTextFile("android/.inputs", lines.sort().join("\n") + "\n");
// Dated from before the first read: gradle.ts refuses a build whose sources are newer than this file.
await Deno.utime("android/.inputs", started, started);

// bayt's stamp says the inputs are as at the last build, never that the APK is that build's: another Gradle run
// may have written over it. Without the stamp bayt restores the APK by its key. Its files are made again from
// bayt.cue, which a pull may have changed.
for (const path of ["android/.task", "android/.bayt"]) {
  await Deno.remove(path, { recursive: true }).catch(missing);
}
