// The check exports only its final verdicts. The publisher starts afresh from
// the latest main snapshot, even when the check started before another push.
import { existsSync, mkdirSync, readFileSync, readdirSync, writeFileSync } from "node:fs";
import { merge, prune, verdict } from "../../tests/unit/shadow.js";
import process from "node:process";

const [mode, source, dest] = process.argv.slice(2);
const read = (path) => JSON.parse(readFileSync(path, "utf8"));
const run = Number(process.env.GITHUB_RUN_NUMBER);
const attempt = Number(process.env.GITHUB_RUN_ATTEMPT);
if (mode !== "collect" && mode !== "merge") throw new Error("expected collect or merge");
if (mode === "merge" && ![run, attempt].every((n) => Number.isSafeInteger(n) && n > 0)) throw new Error("missing workflow generation");
mkdirSync(dest, { recursive: true });
if (mode === "merge") prune(dest, Date.now());
for (const name of readdirSync(source)) {
  if (!/^[a-f0-9]{64}\.json$/.test(name)) continue;
  const next = verdict(read(`${source}/${name}`));
  if (!next) continue;
  const path = `${dest}/${name}`;
  const current = mode === "merge" && existsSync(path) ? read(path) : null;
  const result = mode === "merge" ? merge(current, { ...next, run, attempt }) : next;
  if (result !== current) writeFileSync(path, JSON.stringify(result));
}
