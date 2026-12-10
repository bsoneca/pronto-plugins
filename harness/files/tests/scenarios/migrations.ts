// Where an app keeps its migrations, read on the host by the rehearsal (apps' tests/rehearse.ts) and passed to rehearsalPlan as `migrations`.
// Kept out of select.ts: the runner imports that file from inside an image, and guard-image takes every path-like literal in a file the image runs as a file it opens.
import { dirname, join } from "node:path";

// Where apps keep migrations (relative to the app): aprende's services/database/migrations/, Studio's services/database/sql/, upstream 1.36's raw-migrations/
// and .pronto/database/{migrations,pgroll}/, services/database/pgroll/. A change in any runs every scenario (rehearsalPlan).
export const defaultMigrationDirs = ["services/database/migrations/", "services/database/sql/", "services/database/pgroll/", "raw-migrations/", ".pronto/database/migrations/", ".pronto/database/pgroll/"];
// The defaults and what the app declares: `.pronto/check-inputs.json`'s rawMigrations[].src (files, each exactly; and the folder of one named `sql` or `*migrations`, whole,
// so a new file there counts). A missing or malformed file declares nothing.
export function migrationDirs(root: string): string[] {
  const out = new Set(defaultMigrationDirs);
  try {
    const raw = JSON.parse(Deno.readTextFileSync(join(root, ".pronto", "check-inputs.json")))?.rawMigrations;
    for (const m of Array.isArray(raw) ? raw : []) {
      const src = typeof m?.src === "string" ? m.src.replace(/^\.?\//, "") : "";
      if (!src || src.startsWith("../") || src.startsWith("/")) continue;
      out.add(src);
      const dir = dirname(src);
      if (dir !== "." && /(^|\/)(sql|[^/]*migrations)$/.test(dir)) out.add(`${dir}/`);
    }
  } catch { /* declares nothing */ }
  return [...out].sort();
}
