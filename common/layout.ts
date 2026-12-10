// Where upstream pronto wrote an app's files, on both layouts, for every plugin that reads one. Written by each
// plugin that does (pronto/layout.ts); regenerated, do not edit. common/layout.nu is the same for the nu readers.
//
// Up to pronto 1.32 the writer put the door's Caddyfile in docker/, the build graph in bayt.json, the database's SQL in
// services/database/migrations and its pgroll migrations in services/database/pgroll, and the shell in
// shell/shell.json. From 1.34 it writes them under .pronto/ (docker/Caddyfile, bayt/project.json and
// bayt/targets/*.json, database/migrations and database/pgroll, shell/index.json with routes/*.json and
// schema/*.json) and records every file it wrote in .pronto/manifest.json. An app is on the new layout when that
// manifest lists a file under one of the moved folders; any other is on the old one, so an app that has not moved
// reads exactly what it always read. Every function takes the app's folder and answers a path relative to it, as
// the folder is given.

const MOVED = [".pronto/bayt/", ".pronto/shell/", ".pronto/docker/", ".pronto/database/"];

const read = (path: string): string | null => {
  try {
    return Deno.readTextFileSync(path);
  } catch (err) {
    if (err instanceof Deno.errors.NotFound) return null;
    throw err;
  }
};
const at = (app: string, rel: string) => (app === "." || app === "" ? rel : `${app.replace(/\/$/, "")}/${rel}`);

/** "new" when the app's writer is pronto 1.34 or later (.pronto/manifest.json lists a moved file), else "old". */
export function layoutOf(app = "."): "new" | "old" {
  const text = read(at(app, ".pronto/manifest.json"));
  if (text === null) return "old";
  const written = (JSON.parse(text).written ?? []) as string[];
  return written.some((f) => MOVED.some((p) => f.startsWith(p))) ? "new" : "old";
}

/** The door's Caddyfile. Throws when the app has none, in the layout it is on. */
export function caddyfilePath(app = "."): string {
  const rel = layoutOf(app) === "new" ? ".pronto/docker/Caddyfile" : "docker/Caddyfile";
  const path = at(app, rel);
  if (read(path) === null) throw new Error(`the app has no ${rel}: its generate writes the door's Caddyfile`);
  return path;
}

/** The folder of the app's database SQL, the baseline's migrations. */
export const migrationsDir = (app = "."): string =>
  at(app, layoutOf(app) === "new" ? ".pronto/database/migrations" : "services/database/migrations");

/** The folder of the app's pgroll migrations. */
export const pgrollDir = (app = "."): string =>
  at(app, layoutOf(app) === "new" ? ".pronto/database/pgroll" : "services/database/pgroll");

/** The source of one raw migration the app declares (code: state: rawMigrations, which generate records in
 * .pronto/check-inputs.json): in the migrations folder on the old layout, where generate copied it, and at its
 * `src` on the new. Throws when the app declares no such name. */
export function rawMigrationPath(app: string, name: string): string {
  if (layoutOf(app) === "old") return `${migrationsDir(app)}/${name}`;
  const text = read(at(app, ".pronto/check-inputs.json"));
  const raw = ((text === null ? [] : JSON.parse(text).rawMigrations) ?? []) as { name: string; src: string }[];
  const found = raw.find((r) => r.name === name);
  if (!found) throw new Error(`the app declares no raw migration ${name} (.pronto/check-inputs.json rawMigrations)`);
  return at(app, found.src);
}

/** The build graph's targets by name: bayt.json's, or .pronto/bayt/targets/<name>.json each. */
export function baytTargets(app = "."): Record<string, Record<string, unknown>> {
  if (layoutOf(app) === "old") {
    const text = read(at(app, "bayt.json"));
    return text === null ? {} : JSON.parse(text).targets ?? {};
  }
  const out: Record<string, Record<string, unknown>> = {};
  const dir = at(app, ".pronto/bayt/targets");
  let names: string[] = [];
  try {
    names = [...Deno.readDirSync(dir)].filter((e) => e.isFile && e.name.endsWith(".json")).map((e) => e.name).sort();
  } catch (err) {
    if (!(err instanceof Deno.errors.NotFound)) throw err;
  }
  for (const n of names) out[n.slice(0, -".json".length)] = JSON.parse(Deno.readTextFileSync(`${dir}/${n}`));
  return out;
}

// ---- the shell, ported from upstream pronto's load-shell.ts (1.36.1) -------------------------------------------

function parseJsonl(text: string, source: string): unknown[] {
  const rows: unknown[] = [];
  for (const [i, raw] of text.split("\n").entries()) {
    const line = raw.trim();
    if (!line) continue;
    try {
      rows.push(JSON.parse(line));
    } catch (err) {
      throw new Error(`${source}:${i + 1}: invalid JSONL: ${err instanceof Error ? err.message : String(err)}`);
    }
  }
  return rows;
}

/** Assembles a shell config object from `.pronto/shell/` fragments. */
export async function assembleShellFromDir(
  dir: string,
  options: { inlineSeed?: boolean } = {},
): Promise<Record<string, unknown>> {
  const { inlineSeed = true } = options;
  const indexRaw = JSON.parse(await Deno.readTextFile(`${dir}/index.json`)) as Record<string, unknown>;
  const { _generated_from: _, routeOrder, seedTables, ...base } = indexRaw;

  const expectedTables = new Set<string>([
    ...(Array.isArray(base.tables) ? base.tables.map(String) : []),
    ...(base.local && typeof base.local === "object" ? Object.keys(base.local as Record<string, unknown>) : []),
  ]);
  // The sync plane registers the flag store separately from authored entity schemas.
  if (Array.isArray(base.flags)) expectedTables.delete("pronto_client_flags");
  const hasTableDecl = base.tables !== undefined || base.local !== undefined;

  const schema: Record<string, unknown> = {};
  const schemaDir = `${dir}/schema`;
  try {
    const schemaNames: string[] = [];
    for await (const entry of Deno.readDir(schemaDir)) {
      if (entry.isFile && entry.name.endsWith(".json")) schemaNames.push(entry.name);
    }
    schemaNames.sort();
    for (const name of schemaNames) {
      schema[name.slice(0, -".json".length)] = JSON.parse(await Deno.readTextFile(`${schemaDir}/${name}`));
    }
  } catch (err) {
    if (err instanceof Deno.errors.NotFound) {
      if (expectedTables.size > 0) {
        throw new Error(`${dir}: missing schema/ directory for tables: ${[...expectedTables].sort().join(", ")}`);
      }
    } else {
      throw err;
    }
  }
  const missingSchemas = [...expectedTables].filter((t) => !(t in schema)).sort();
  if (missingSchemas.length > 0) throw new Error(`${dir}: missing schema fragment(s): ${missingSchemas.join(", ")}`);
  if (hasTableDecl) {
    const extraSchemas = Object.keys(schema).filter((t) => !expectedTables.has(t)).sort();
    if (extraSchemas.length > 0) {
      throw new Error(`${dir}: unexpected schema fragment(s) not declared in index.json: ${extraSchemas.join(", ")}`);
    }
  }

  const routesDir = `${dir}/routes`;
  let routeNames: string[];
  if (Array.isArray(routeOrder)) {
    routeNames = routeOrder.map((s) => `${String(s)}.json`);
  } else {
    routeNames = [];
    try {
      for await (const entry of Deno.readDir(routesDir)) {
        if (entry.isFile && entry.name.endsWith(".json")) routeNames.push(entry.name);
      }
      routeNames.sort();
    } catch (err) {
      if (!(err instanceof Deno.errors.NotFound)) throw err;
    }
  }
  const routes: unknown[] = [];
  for (const name of routeNames) routes.push(JSON.parse(await Deno.readTextFile(`${routesDir}/${name}`)));

  const out: Record<string, unknown> = { ...base, routes, schema };

  const seedDir = `${dir}/seed`;
  let seedList: string[];
  if (Array.isArray(seedTables)) {
    seedList = seedTables.map(String);
  } else {
    seedList = [];
    try {
      for await (const entry of Deno.readDir(seedDir)) {
        if (entry.isFile && entry.name.endsWith(".jsonl")) seedList.push(entry.name.slice(0, -".jsonl".length));
      }
      seedList.sort();
    } catch (err) {
      if (!(err instanceof Deno.errors.NotFound)) throw err;
    }
  }

  if (seedList.length > 0) {
    if (inlineSeed) {
      const seed: Record<string, unknown[]> = {};
      for (const table of seedList) {
        const p = `${seedDir}/${table}.jsonl`;
        seed[table] = parseJsonl(await Deno.readTextFile(p), p);
      }
      out.seed = seed;
    } else {
      const seedFiles: Record<string, string> = {};
      for (const table of seedList) {
        const asset = `${seedDir}/${table}.jsonl`;
        const stat = await Deno.stat(asset).catch((err) => {
          if (err instanceof Deno.errors.NotFound) throw new Error(`${dir}: missing declared seed asset for ${table}: /shell/seed/${table}.jsonl`);
          throw err;
        });
        if (!stat.isFile) throw new Error(`${asset}: declared seed asset is not a file`);
        seedFiles[table] = `/shell/seed/${table}.jsonl`;
      }
      out.seedFiles = seedFiles;
    }
  }

  return out;
}

/** Reads an app's shell configuration from `.pronto/shell/` or `shell/shell.json`, as upstream's loadShell does. */
export async function loadShell(
  app = ".",
  options: { inlineSeed?: boolean } = {},
): Promise<Record<string, unknown>> {
  // Decided by the split shell's index.json, as upstream's loadShell decides, not by the manifest as the other
  // functions here: the two agree on every app a pronto writes (generate sweeps the layout it does not write).
  const split = at(app, ".pronto/shell");
  if (await Deno.stat(`${split}/index.json`).then(() => true, (err) => {
    if (err instanceof Deno.errors.NotFound) return false;
    throw err;
  })) return await assembleShellFromDir(split, options);
  const legacy = at(app, "shell/shell.json");
  try {
    return JSON.parse(await Deno.readTextFile(legacy)) as Record<string, unknown>;
  } catch (err) {
    if (err instanceof Deno.errors.NotFound) {
      throw new Error(`${app}: missing .pronto/shell/index.json (or shell/shell.json); regenerate the application`);
    }
    throw err;
  }
}
