// A repository's dev flow: its devflow/devflow.cue read with this plugin's schema, and the board's
// token. Absent (a repository with no dev flow), devflowOf says null and every hook does nothing.
import { cmd } from "../intents/shell.ts";
import type { Board } from "./board/board.ts";
import { GitHubProjects } from "./github-projects.ts";
import { Plane } from "./plane.ts";

// The schema and Plane's manifests, read beside this file: on disk from a checkout, or fetched when
// a hook runs from its raw GitHub address (release-cron's copy in an app runs it so).
let schemaDir: string | null = null;
async function schema(): Promise<string> {
  if (schemaDir) return schemaDir;
  const here = new URL(".", import.meta.url);
  if (here.protocol === "file:") return (schemaDir = here.pathname);
  const dir = await Deno.makeTempDir({ prefix: "devflow-" });
  for (const f of ["schema.cue", "plane.cue"]) {
    const r = await fetch(new URL(f, here));
    if (!r.ok) throw new Error(`devflow: ${f}: ${r.status}`);
    await Deno.writeTextFile(`${dir}/${f}`, await r.text());
  }
  return (schemaDir = `${dir}/`);
}

export type Role = "backlog" | "refine" | "ready" | "implementing" | "review" | "merged" | "live" | "done" | "cancelled";

export interface DevFlow {
  board: { kind: "plane" | "github-projects"; host: string; workspace: string; repository?: string; project: { name: string; identifier: string }; chart: string; access: { signup: boolean; github?: { secrets: string } } };
  /** Absent in a repository that only reports to a board set up from another (schema.cue). */
  cluster?: { context: string; ssh: string; namespace: string; tunnel: string; apiPort: number };
  token: { kind: "secret-manager"; project: string; secret: string } | { kind: "env"; name: string };
  team: { engineers: number; sre: number; architect: number; product: number; featureEngineers: number };
  infra: string[];
  design: string[];
  architectModel: string;
  /** Where the Ready queue is read, and how long an issue may wait there (schema.cue, queue). */
  queue: { starvingDays: number; mergedDays: number; order?: "ready" | "filed"; jump?: string[]; childrenAtUmbrella?: boolean };
  timeZone: string;
  /** The pull requests the hourly watch reads (schema.cue, prs). */
  prs: { repos: string[]; idleHours: number; leadMerges: string[]; checks: { ci: string; gate: string; codex: string[] } };
  /** The repository whose apps' flags the pending-flags watch reads, and the flags the owner holds back (schema.cue). */
  flagsRepo: string;
  flagsHeld: { app: string; flag: string; why: string }[];
  /** The alerts watch, when the repository has one (schema.cue). */
  alerts?: { projects: string[]; flapOpens: number; flapCloseMin: number; staleHours: number; apps: Record<string, string>; ignore: string[]; sources: { prefix: string; cue: string }[]; priority: { outage: string; flapping: string; stale: string } };
  /** Hours without a commit or a pull request after which an issue holding a slot is stuck. */
  stuckHours: number;
  chore: string;
  /** The board label of a flip issue waiting for the release of its fix (schema.cue). */
  waitLabel: string;
  /** The board label of a feature issue (schema.cue). */
  featureLabel: string;
  /** The board label of an issue the queue skips (schema.cue). */
  holdLabel: string;
  /** The inbox project beside the board's, when the repository names one (schema.cue #Suggestions). */
  suggestions?: { project: string; name: string; from: string[]; staleDays: number; label: string; states: { name: string; group: string; color: string; means: string }[] };
  states: { name: string; group: string; color: string; means: string }[];
  /** The repository's name for the state that plays each role (flow.js reasons in roles). */
  roles: Record<Role, string>;
  /** P0..P3 as the board's priority word, and what each does. */
  priorities: Record<string, { plane: string; does: string }>;
}

/** The CUE this plugin evaluates with: $CUE, else cue on PATH. */
export const cueBin = () => Deno.env.get("CUE") ?? "cue";

/** An expression of the repository's flow, with the plugin's schema and Plane's manifests. */
export async function exportFlow<T>(repo: string, expr: string): Promise<T> {
  const here = await schema();
  const r = await cmd(cueBin(), ["export", `${here}schema.cue`, `${here}plane.cue`, `${repo}/devflow/devflow.cue`, "-e", expr, "--out", "json"]);
  if (!r.ok) throw new Error(`cue export ${expr}: ${r.err.trim()}`);
  return JSON.parse(r.out) as T;
}

/** The repository's flow, or null when it has none. */
export async function devflowOf(repo: string): Promise<DevFlow | null> {
  try {
    Deno.statSync(`${repo}/devflow/devflow.cue`);
  } catch {
    return null;
  }
  return await exportFlow<DevFlow>(repo, "devFlow");
}

/** The board's token: PLANE_TOKEN wins for every kind; else by the token's kind, Secret Manager
 * with the reader's own gcloud or the environment variable it names; null when none has one. */
export async function tokenOf(flow: DevFlow, run: typeof cmd = cmd): Promise<string | null> {
  const env = Deno.env.get("PLANE_TOKEN");
  if (env) return env.trim();
  if (flow.token.kind === "env") return Deno.env.get(flow.token.name)?.trim() || null;
  // With no gcloud configuration chosen by the environment, the one whose project is the token's is used for this one call (its account is never read or printed).
  const project = flow.token.project;
  let chosen: Record<string, string> | undefined;
  if (!Deno.env.get("CLOUDSDK_ACTIVE_CONFIG_NAME")) {
    const l = await run("gcloud", ["config", "configurations", "list", "--format=json"]).catch(() => ({ ok: false, out: "" }));
    try {
      const name = (JSON.parse(l.out) as { name?: string; properties?: { core?: { project?: string } } }[]).find((c) => c.properties?.core?.project === project)?.name;
      if (l.ok && typeof name === "string" && /^[\w-]{1,64}$/.test(name)) chosen = { ...Deno.env.toObject(), CLOUDSDK_ACTIVE_CONFIG_NAME: name };
    } catch { /* no list: gcloud as it is */ }
  }
  const r = await run("gcloud", ["secrets", "versions", "access", "latest", `--secret=${flow.token.secret}`, `--project=${flow.token.project}`], chosen ? { env: chosen } : {}).catch(() => ({ ok: false, out: "" }));
  return r.ok && r.out.trim() ? r.out.trim() : null;
}

/** The adapter for the flow's board kind, signed in with `token`. */
export function adapterOf(flow: DevFlow, token: string): Board {
  switch (flow.board.kind) {
    case "plane":
      return new Plane(`https://${flow.board.host}`, flow.board.workspace, token);
    case "github-projects":
      return new GitHubProjects(flow.board.workspace, flow.board.repository!, flow.board.project.name, flow.board.project.identifier, token);
    default:
      throw new Error(`no board kind ${flow.board.kind}`);
  }
}

/** The board, signed in, and the project's id (and the inbox's, when the flow has one and it exists);
 * null when there is no token yet. */
export async function boardOf(flow: DevFlow): Promise<{ board: Board; project: string; inbox?: string } | null> {
  const token = await tokenOf(flow);
  if (!token) return null;
  const board = adapterOf(flow, token);
  const projects = await board.projects();
  const p = projects.find((x) => x.identifier === flow.board.project.identifier);
  if (!p) throw new Error(`no project ${flow.board.project.identifier} in ${flow.board.workspace}: run bin/pronto connect plane`);
  const inbox = flow.suggestions ? projects.find((x) => x.identifier === flow.suggestions!.project)?.id : undefined;
  return { board, project: p.id, ...(inbox ? { inbox } : {}) };
}
