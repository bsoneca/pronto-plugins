// The release target file (gcp/release_target.ts) is kept import-free, as a simple rule: it is loaded by a consumer
// from a checkout of these plugins, under a lock of the consumer's own, and a module outside that lock would fail
// there. `dependenciesOf` lists the modules a file names, as `deno info --json` reads them from its code (static
// imports and re-exports, type-only imports, and dynamic `import("...")` with a literal specifier; text that only
// looks like one, such as the CUE template the file writes, is not listed). The limit: an `import(name)` with a
// computed name is not listed, since deno cannot know it.
export async function dependenciesOf(source) {
  const dir = await Deno.makeTempDir();
  try {
    const file = `${dir}/f.ts`;
    await Deno.writeTextFile(file, source);
    return await listed(file);
  } finally {
    await Deno.remove(dir, { recursive: true });
  }
}

async function listed(file) {
  const r = await new Deno.Command(Deno.execPath(), { args: ["info", "--json", "--no-config", "--no-lock", file], stdout: "piped", stderr: "piped" }).output();
  if (!r.success) throw new Error(`deno info ${file}: ${new TextDecoder().decode(r.stderr)}`);
  const root = JSON.parse(new TextDecoder().decode(r.stdout)).modules.find((m) => m.specifier.endsWith(file.slice(file.lastIndexOf("/"))));
  return (root?.dependencies ?? []).map((d) => d.specifier);
}

// The modules gcp/release_target.ts names: none.
export function releaseTargetDependencies() {
  return listed(new URL("../../gcp/release_target.ts", import.meta.url).pathname);
}
