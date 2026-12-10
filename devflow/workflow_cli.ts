// The workflow's renderings (devflow/render.js), needing no board and no token:
//   workflow_cli.ts --md                          the compact section of bsoneca/pronto's AGENTS.md, generated from workflow.json
//   workflow_cli.ts --full                        the whole section: every state, step, actor, guard and source (devflow/workflow.md)
//   workflow_cli.ts --diagram                     the PR machine as a mermaid flowchart, generated from workflow_pr.json (devflow/pr-machine.md)
//   workflow_cli.ts --journey                     the issue-to-production journey as a mermaid state diagram, generated from workflow.json (devflow/journey.md)
//   workflow_cli.ts --check-md <pronto-checkout>  exit 1 unless the block between its markers in <checkout>/AGENTS.md is --md's output
//   workflow_cli.ts --check-quotes <pronto-checkout>  every `pronto:<path>` quote is in <checkout>/<path>, every other in this repository; the missing are printed, exit 1 if any
import { prMachine, workflowJson } from "./flow.js";
import { fileURLToPath } from "node:url";
import { blockOf, MD_BEGIN, pathOk, journeyDiagram, prDiagram, quotesMissing, quotesOf, workflowFull, workflowMd } from "./render.js";

const root = fileURLToPath(new URL("../", import.meta.url));
const [mode, checkout] = Deno.args;
const usage = () => {
  console.error("usage: workflow --md | --full | --diagram | --journey | --check-md <pronto-checkout> | --check-quotes <pronto-checkout>");
  Deno.exit(2);
};
const md = workflowMd(workflowJson());
if (mode === "--diagram" && !checkout) {
  await Deno.stdout.write(new TextEncoder().encode(prDiagram(prMachine())));
} else if (mode === "--journey" && !checkout) {
  await Deno.stdout.write(new TextEncoder().encode(journeyDiagram(workflowJson())));
} else if ((mode === "--md" || mode === "--full") && !checkout) {
  await Deno.stdout.write(new TextEncoder().encode(mode === "--full" ? workflowFull(workflowJson()) : md));
} else if (mode === "--check-md" && checkout) {
  let text: string;
  try {
    text = await Deno.readTextFile(`${checkout}/AGENTS.md`);
  } catch {
    console.log(`workflow: ${checkout}/AGENTS.md cannot be read`);
    Deno.exit(1);
  }
  let block: string | null;
  try {
    block = blockOf(text);
  } catch (e) {
    console.log(`workflow: AGENTS.md: ${(e as Error).message}`);
    Deno.exit(1);
  }
  if (block === null) {
    console.log(`workflow: AGENTS.md has no ${MD_BEGIN} ... end markers`);
    Deno.exit(1);
  }
  if (block !== md.trimEnd() + "\n") {
    const a = block.split("\n");
    const b = md.split("\n");
    const n = a.findIndex((l, i) => l !== b[i]);
    console.log(`workflow: AGENTS.md's block differs from the generated one at line ${n + 1}:\n  has:      ${a[n] ?? "(end)"}\n  expected: ${b[n] ?? "(end)"}\nregenerate: pronto-devflow workflow --md`);
    Deno.exit(1);
  }
  console.log("workflow: AGENTS.md's block is the generated one");
} else if (mode === "--check-quotes" && checkout) {
  const read = (file: string) => {
    const [base, path] = file.startsWith("pronto:") ? [checkout + "/", file.slice(7)] : [root, file];
    if (!pathOk(path)) return { why: "a path must stay inside its repository" };
    try {
      return Deno.readTextFileSync(base + path);
    } catch {
      return null;
    }
  };
  const sources = quotesOf(workflowJson());
  const missing = quotesMissing(sources, read);
  for (const m of missing) console.log(`missing: ${m.file}${m.why ? ` (${m.why})` : ""}: "${m.quote}"`);
  console.log(`workflow: ${sources.length} quotes checked, ${missing.length} missing`);
  if (missing.length) Deno.exit(1);
} else usage();
