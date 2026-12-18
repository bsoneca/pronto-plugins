// Pure decision logic for `pronto-factory run` and `pronto-factory fix` (no I/O):
// budget caps, admission checks, memory-pressure eviction, Claude JSON parsing,
// publish refusals (.github/, secrets, duplicate PRs), attempt limits, security review triggers,
// Opus review verdict parsing, transcript path validation, and 5% ledger cost agreement.
// Tested as CUE cases in tests/unit/factory_run.cue.

/** Effective budget cap for this attempt: min(attempt, issue - issueSpent, week - weekSpent[, overrideCap]), never below 0.
 * @param {{ attempt: number, issue: number, week: number }} caps
 * @param {number} issueSpent
 * @param {number} weekSpent
 * @param {number | null} [overrideCap]
 */
export function effectiveCap(caps, issueSpent, weekSpent, overrideCap = null) {
  const remIssue = Math.max(0, caps.issue - Math.max(0, issueSpent));
  const remWeek = Math.max(0, caps.week - Math.max(0, weekSpent));
  const parts = [
    { name: "attempt cap", value: Math.max(0, caps.attempt) },
    { name: "issue cap", value: remIssue },
    { name: "week cap", value: remWeek },
  ];
  if (overrideCap !== null && overrideCap !== undefined) {
    parts.push({ name: "cli cap", value: Math.max(0, overrideCap) });
  }
  let best = parts[0];
  for (const p of parts.slice(1)) {
    if (p.value < best.value) best = p;
  }
  const cap = Math.round(best.value * 1e6) / 1e6;
  if (cap <= 0) {
    return { cap: 0, allowed: false, limiting: best.name, reason: `${best.name} exhausted` };
  }
  return { cap, allowed: true, limiting: best.name, reason: null };
}

/** Admission gate before starting a job (step 1 of `pronto-factory run`). In the cluster (`inCluster`) the Mac's own conditions (free memory, swap, a release's hold,
 * another Colima VM) do not exist and are not asked: the cluster's capacity is admitted by `admitByCapacity`, the caps by the meter. */
export function checkAdmission(state, admitCfg, o = {}) {
  const reasons = [];
  if (!state.configExists) {
    reasons.push("missing ~/.config/pronto/factory.cue (public placeholders never run a job)");
  }
  if (!(state.cap > 0)) {
    reasons.push(state.capReason ?? "budget cap exhausted");
  }
  if (o.inCluster) return { admitted: reasons.length === 0, reasons };
  if (state.releaseHeld) {
    reasons.push("a release holds or waits for the machine");
  }
  if (Array.isArray(state.foreignVms) && state.foreignVms.length > 0) {
    reasons.push(`foreign Colima VM running: ${state.foreignVms.join(", ")}`);
  }
  if (state.freeMemFrac === null || state.freeMemFrac === undefined || !Number.isFinite(state.freeMemFrac)) {
    reasons.push("could not read host free memory");
  } else if (state.freeMemFrac < admitCfg.freeMemMin) {
    reasons.push(`free memory ${(state.freeMemFrac * 100).toFixed(1)}% below ${(admitCfg.freeMemMin * 100).toFixed(0)}%`);
  }
  if (state.swapGB === null || state.swapGB === undefined || !Number.isFinite(state.swapGB)) {
    reasons.push("could not read host swap usage");
  } else if (state.swapGB > admitCfg.swapMaxGB) {
    reasons.push(`swap ${state.swapGB.toFixed(2)} GB above ${admitCfg.swapMaxGB} GB`);
  }
  return { admitted: reasons.length === 0, reasons };
}

/** Checks whether the trailing uninterrupted window of memory/swap pressure meets `evictCfg.forSeconds`.
 * `samples`: array of `{ atMs, freeMemFrac, swapGB }`, oldest first. */
export function shouldEvict(samples, evictCfg) {
  if (!Array.isArray(samples) || samples.length === 0) {
    return { evict: false, pressureSeconds: 0, reason: null };
  }
  const under = (s) =>
    (Number.isFinite(s.freeMemFrac) && s.freeMemFrac < evictCfg.freeMemBelow) ||
    (Number.isFinite(s.swapGB) && s.swapGB > evictCfg.swapAboveGB);
  const last = samples[samples.length - 1];
  if (!under(last)) return { evict: false, pressureSeconds: 0, reason: null };
  let start = last;
  for (let i = samples.length - 2; i >= 0; i--) {
    if (!under(samples[i])) break;
    start = samples[i];
  }
  const pressureSeconds = Math.max(0, (last.atMs - start.atMs) / 1000);
  if (pressureSeconds >= evictCfg.forSeconds) {
    const why = Number.isFinite(last.freeMemFrac) && last.freeMemFrac < evictCfg.freeMemBelow
      ? `free memory ${(last.freeMemFrac * 100).toFixed(1)}% below ${(evictCfg.freeMemBelow * 100).toFixed(0)}% for ${Math.round(pressureSeconds)}s`
      : `swap ${last.swapGB.toFixed(2)} GB above ${evictCfg.swapAboveGB} GB for ${Math.round(pressureSeconds)}s`;
    return { evict: true, pressureSeconds, reason: why };
  }
  return { evict: false, pressureSeconds, reason: null };
}

/** Whether a Claude credential that expires at `expiresAtMs` (epoch ms, absent for a long-lived token) still holds for a run that needs it `marginMs` from `nowMs`.
 *  The reason names only the item and the times, never the token. */
export function checkClaudeTokenExpiry(item, expiresAtMs, nowMs, marginMs) {
  if (typeof expiresAtMs !== "number" || !Number.isFinite(expiresAtMs)) return { ok: true, reason: null };
  const remedy = "store a long-lived token from `claude setup-token` in the Keychain item 'pronto-factory-claude-token', or refresh the CLI's credential (open `claude` once)";
  if (expiresAtMs <= nowMs) {
    return { ok: false, reason: `Claude token in Keychain item '${item}' expired at ${new Date(expiresAtMs).toISOString()}: ${remedy}` };
  }
  if (expiresAtMs < nowMs + marginMs) {
    return { ok: false, reason: `Claude token in Keychain item '${item}' expires at ${new Date(expiresAtMs).toISOString()}, before the run can end (${Math.ceil(marginMs / 60000)} min): ${remedy}` };
  }
  return { ok: true, reason: null };
}

/** Parses `claude -p --output-format json` stdout into a structured outcome and factory exit code:
 *   0 = success, 5 = budget cap reached, 6 = Claude error. */
export function parseClaudeResult(stdoutText, processExit = 0) {
  const raw = String(stdoutText ?? "").trim();
  let data = null;
  if (raw) {
    try {
      data = JSON.parse(raw);
    } catch {
      const lines = raw.split(/\r?\n/).reverse();
      for (const l of lines) {
        try {
          const obj = JSON.parse(l.trim());
          if (obj && typeof obj === "object") {
            data = obj;
            break;
          }
        } catch { /* keep scanning */ }
      }
    }
  }
  if (!data || typeof data !== "object") {
    return {
      exit: processExit === 0 ? 6 : 6,
      reason: "unparseable claude json output",
      costUsd: null,
      session: null,
      subtype: null,
      text: "",
    };
  }
  const costUsd = typeof data.total_cost_usd === "number" && Number.isFinite(data.total_cost_usd) ? data.total_cost_usd : null;
  const session = typeof data.session_id === "string" && data.session_id ? data.session_id : null;
  const subtype = typeof data.subtype === "string" ? data.subtype : null;
  const text = typeof data.result === "string" ? data.result : "";
  const isError = Boolean(data.is_error);
  if (subtype && /budget/i.test(subtype)) {
    return { exit: 5, reason: subtype, costUsd, session, subtype, text };
  }
  if (isError || processExit !== 0) {
    // A claude error's subtype is often just "success"; the result text carries the cause (e.g. a 401).
    const detail = text ? redactSecrets(text.trim()).slice(0, 300) : "";
    return { exit: 6, reason: detail ? `claude error: ${detail}` : subtype ?? `claude exited ${processExit}`, costUsd, session, subtype, text };
  }
  return { exit: 0, reason: null, costUsd, session, subtype, text };
}

/** mise and tool-version config in every place mise reads it from (`mise.toml`, `.mise.toml`, `mise.<env>.toml`, `.mise.<env>.toml`, `mise.local.toml`,
 * `mise.lock` and `mise.<platform>.lock`, `.mise/config.toml`, `mise/config.toml`, `.config/mise.toml`, everything under `.config/mise/`, `.tool-versions`).
 * Pin bumps (`cue.mod/`, `mise*.lock`) are refused on purpose: the factory never moves the framework's pins; a person does, in their own PR. */
const MISE_CONFIG = String.raw`\.?mise(?:\.[^/]+)?\.(?:toml|lock)|\.?mise/config(?:\.[^/]+)?\.toml|\.config/mise(?:\.[^/]+)?\.toml|\.config/mise/.*|\.rtx(?:\.local)?\.toml|\.tool-versions`;

/** Everything under pronto's `tools/factory/` that builds or launches the factory gate (CUE sources and module, the verb config,
 * the target script, the saytw launcher, sayt and mise config), the repo-root mise config (mise reads it as a parent of the gate) and an app's own
 * launcher, sayt, mise and `cue.mod/` files, matched case-insensitively on the repo-relative path. */
const GATE_PATH = new RegExp(
  `^(?:tools/factory/(?:[^/]+\\.cue|cue\\.mod/.*|config\\.json|target\\.[jt]s|saytw|\\.say\\.[^/]+|${MISE_CONFIG})` +
    `|${MISE_CONFIG}` +
    `|apps/[^/]+/(?:saytw(?:\\.ps1)?|\\.say\\.[^/]+|cue\\.mod/.*|${MISE_CONFIG}))$`,
  "i",
);

/** Publish gate (step 5): refuses any change under `.github/`, any scanner config/ignore file (`.gitleaksignore`, `.gitleaks.toml`),
 * the factory's own gate (`tools/factory/*.cue`, `cue.mod/`, `config.json`, `target.ts|js`, `saytw`, `.say.*`, mise config and `.tool-versions`, also at the repo root and in an app's folder (`apps/<app>/saytw`, `saytw.ps1`, `.say.*`, mise config and lock, `.tool-versions`, `cue.mod/`): they supply
 * the verify verbs and launch the gate of later runs, so a run must not edit its own future gate), any gitleaks finding, or an empty diff, and avoids opening a duplicate PR when one already exists on the branch.
 *
 * With `targets` (the admitted targets' repo-relative folders, e.g. `["apps/brawl-chess"]`) every changed file must sit under one of them: pronto's ci runs
 * head code of a draft PR outside an app (`infra/gcp/saytw`, `tools/cd/pause-latch`) on the owner's runners, so the factory publishes only what the gate verified.
 * @param {{ changedFiles?: string[], secretFindings?: number, existingPr?: number | null, targets?: string[] | null }} opts
 */
export function checkPublish({ changedFiles = [], secretFindings = 0, existingPr = null, targets = null }) {
  const files = changedFiles.map((f) => String(f).replace(/^\.\/+/, ""));
  if (files.length === 0) {
    return { ok: false, action: "refuse", reason: "no changed files to publish" };
  }
  const ghFiles = files.filter((f) => f === ".github" || f.startsWith(".github/") || f.includes("/.github/"));
  if (ghFiles.length > 0) {
    return { ok: false, action: "refuse", reason: `refused .github/ change: ${ghFiles.join(", ")}` };
  }
  const scanFiles = files.filter((f) => /(?:^|\/)\.gitleaks(?:ignore|\.toml)$/i.test(f));
  if (scanFiles.length > 0) {
    return { ok: false, action: "refuse", reason: `refused secret-scanner config change: ${scanFiles.join(", ")}` };
  }
  const gateFiles = files.filter((f) => GATE_PATH.test(f));
  if (gateFiles.length > 0) {
    return { ok: false, action: "refuse", reason: `refused factory gate change (what builds or launches the gate of later runs): ${gateFiles.join(", ")}` };
  }
  if (Array.isArray(targets)) {
    const dirs = targets.map((t) => String(t).replace(/^\.\/+|\/+$/g, "")).filter((t) => t && t !== ".");
    const outside = files.filter((f) => !dirs.some((d) => f.startsWith(`${d}/`)));
    if (outside.length > 0) {
      return { ok: false, action: "refuse", reason: `refused change outside the admitted target: ${outside.join(", ")}` };
    }
  }
  if (Number(secretFindings) > 0) {
    return { ok: false, action: "refuse", reason: `secret scan found ${secretFindings} finding(s)` };
  }
  return {
    ok: true,
    action: existingPr ? "update" : "create",
    existingPr: existingPr ?? null,
    reason: null,
  };
}

/** Enforces at most 3 implement and 3 fix attempts per issue. Only attempts in which Claude started count (`claudeStarted` truthy): one that failed for the factory's own reasons before
 * Claude ran (a board move lost, a stale image, a setup error) spent nothing and says so with `claudeStarted: 0`, so factory bugs do not burn an issue's attempts. An attempt with
 * `claudeStarted` (or the ledger row's `claude_started`) null or absent (a Mac row from before the field) still counts. `nextN` numbers the attempt one past all of the kind's, counted or not. */
export function checkAttemptLimit(attempts, kind, jobCfg = { maxImplementAttempts: 3, maxFixAttempts: 3, maxUnstartedAttempts: 10 }) {
  if (kind !== "implement" && kind !== "fix") {
    throw new Error(`unknown attempt kind: ${kind}`);
  }
  const limit = kind === "implement" ? jobCfg.maxImplementAttempts : jobCfg.maxFixAttempts;
  const unstartedLimit = jobCfg.maxUnstartedAttempts ?? 10;
  const ofKind = (attempts ?? []).filter((a) => a.kind === kind);
  const never = (a) => {
    const started = a.claudeStarted ?? a.claude_started;
    return started === 0 || started === false;
  };
  const unstarted = ofKind.filter(never).length;
  const count = ofKind.length - unstarted;
  const allowed = count < limit && unstarted < unstartedLimit;
  return {
    allowed,
    count,
    limit,
    unstarted,
    unstartedLimit,
    nextN: ofKind.length + 1,
    reason: count >= limit ? `${kind} attempt limit reached (${count}/${limit})` : unstarted >= unstartedLimit ? `${kind} attempts that never started Claude reached ${unstartedLimit}` : null,
  };
}

const SENSITIVE_PATH_RE = /(?:^|\/)(?:auth|oauth|login|signin|sign-in|session|cookie|jwt|passkey|rbac|acl|policy|perm|identity|secrets?|sops|billing|stripe|payments?|money|security|gateway|sandbox|crypto|tokens?|keys?|users?|privacy|pii)(?:\/|\.|$|-|_)|(?:^|\/)factory\/run\.(?:[jt]s)$/i;

/** Whether a PR diff touches auth, secrets, money, runner token handling, or user data and therefore requires the Opus security review pass. */
export function needsSecurityReview(changedFiles = []) {
  return changedFiles.some((f) => SENSITIVE_PATH_RE.test(String(f)));
}

/** Splits NUL-delimited output of `git diff --no-renames -z --name-only` into raw unquoted paths. */
export function parseNulPaths(nulText) {
  return String(nulText ?? "").split("\0").filter((p) => p.length > 0);
}

/** Checks whether any holder or queue ticket record from `machine/slot.ts` indicates a live release hold (`prio=release` with positive weight). */
export function hasReleaseHold(records = []) {
  for (const raw of records) {
    const line = String(raw ?? "").trim();
    if (!line || /\bprio=normal\b/.test(line) || !/\bprio=release\b/.test(line)) continue;
    const cols = line.split(/\s+/);
    // Holder weight file: "<pid> <weight> ... prio=release", queue ticket: "<weight> ... prio=release"
    const w0 = Number(cols[0]);
    const w1 = Number(cols[1]);
    if ((Number.isFinite(w0) && w0 > 0 && cols.length >= 2) || (Number.isFinite(w1) && w1 > 0)) {
      // For holder files (`pid weight ...`), cols[1] must be > 0; for tickets (`weight ...`), cols[0] > 0.
      const isTicket = /^\d+(?:\.\d+)?\s+(?:nested=|mem=|cores=|prio=|release=1)/.test(line);
      if (isTicket ? w0 > 0 : w1 > 0) return true;
    }
  }
  return false;
}

/** Returns the most recently pushed commit SHA for an issue's implement/fix attempts, for safe `--force-with-lease`.
 * Never returns an unpushed `head` from a refused publish or failed push, which would lock out subsequent pushes. */
export function lastPushedHead(attempts = []) {
  for (let i = attempts.length - 1; i >= 0; i--) {
    const a = attempts[i];
    if ((a?.kind === "implement" || a?.kind === "fix") && typeof a.pushed_head === "string" && a.pushed_head.length > 0) {
      return a.pushed_head;
    }
  }
  return null;
}

/** Strips HTML comments iteratively and escapes any remaining comment delimiters so nested comments can never forge an `opus-review` marker. */
export function sanitizeReviewBody(text) {
  let cur = String(text ?? "");
  for (;;) {
    const next = cur.replace(/<!--[\s\S]*?-->/g, "");
    if (next === cur) break;
    cur = next;
  }
  return cur.replace(/<!--/g, "&lt;!--").replace(/-->/g, "--&gt;").trim();
}

const CLAUDE_TOKEN_PATTERN = /sk-ant-(?:oat|api)\d+-[A-Za-z0-9_-]{16,}/g;

/** Redacts any literal secret in `extraSecrets` as well as Claude OAuth/API tokens (`sk-ant-oat...`, `sk-ant-api...`) from outbound text.
 * @param {string | null | undefined} text
 * @param {string[]} [extraSecrets]
 */
export function redactSecrets(text, extraSecrets = []) {
  let out = String(text ?? "");
  const literals = extraSecrets
    .filter((s) => typeof s === "string" && s.length >= 8)
    .sort((a, b) => b.length - a.length);
  for (const s of literals) {
    out = out.replaceAll(s, "[REDACTED]");
  }
  return out.replace(CLAUDE_TOKEN_PATTERN, "[REDACTED]");
}

/** Returns whether `text` contains any literal secret in `extraSecrets` or a Claude OAuth/API token (`sk-ant-oat...`, `sk-ant-api...`).
 * @param {string | null | undefined} text
 * @param {string[]} [extraSecrets]
 */
export function textContainsSecret(text, extraSecrets = []) {
  const s = String(text ?? "");
  for (const lit of extraSecrets) {
    if (typeof lit === "string" && lit.length >= 8 && s.includes(lit)) return true;
  }
  return /sk-ant-(?:oat|api)\d+-[A-Za-z0-9_-]{16,}/.test(s);
}

/** Appends a gitleaks rule for Claude OAuth tokens (`sk-ant-oat...`, missed by default gitleaks rules) onto the trusted base config.
 * @param {string} [baseToml]
 */
export function gitleaksConfigWithFactoryRules(baseToml = "") {
  const base = String(baseToml ?? "").trim() || "[extend]\nuseDefault = true";
  return `${base}\n\n[[rules]]\nid = "claude-oauth-token"\ndescription = "Claude Code OAuth token"\nregex = '''sk-ant-oat[0-9a-zA-Z_-]{16,}'''\n`;
}

/** Parses an Opus review response requiring an exact `VERDICT: PASS` or `VERDICT: FAIL` as the last non-empty line,
 * and produces the exact marker on PASS. Refuses to emit a marker if a security review was required and did not pass. */
export function parseReviewVerdict(text, headSha, { securityRequired = false, securityPassed = false } = {}) {
  const lines = String(text ?? "").split(/\r?\n/).map((l) => l.trim()).filter(Boolean);
  const last = lines.length ? lines[lines.length - 1] : "";
  const m = /^VERDICT:\s*(PASS|FAIL)$/.exec(last);
  const verdict = m ? m[1] : "FAIL";
  const shaOk = typeof headSha === "string" && /^[0-9a-f]{40}$/i.test(headSha);
  if (verdict !== "PASS") {
    return { passed: false, marker: null, reason: "code review did not pass" };
  }
  if (!shaOk) {
    return { passed: false, marker: null, reason: "invalid 40-char head SHA" };
  }
  if (securityRequired && !securityPassed) {
    return { passed: false, marker: null, reason: "security review required and did not pass" };
  }
  const secVal = securityRequired ? "pass" : "n/a";
  return {
    passed: true,
    marker: `<!-- opus-review: ${headSha.toLowerCase()} code=pass security=${secVal} -->`,
    reason: null,
  };
}

/** Validates a transcript file copied out of an untrusted job container (step 7):
 * only regular `*.jsonl` files under `projects/`, never symlinks, path traversals, or other files. */
export function validateTranscriptEntry(relPath, { isFile = false, isSymlink = false } = {}) {
  const p = String(relPath ?? "");
  if (!isFile || isSymlink) return { ok: false, reason: "not a regular file" };
  if (!p || p.startsWith("/") || p.includes("\\") || p.split("/").includes("..")) {
    return { ok: false, reason: "unsafe relative path" };
  }
  if (!p.endsWith(".jsonl")) return { ok: false, reason: "not a .jsonl file" };
  return { ok: true, reason: null };
}

/** Builds a clean git branch name `<key>/<slug>` from an issue key and title. */
export function branchName(key, title = "work") {
  const k = String(key ?? "").trim().toLowerCase();
  if (!/^[a-z]+-\d+$/.test(k)) throw new Error(`invalid issue key: ${key}`);
  const slug = String(title ?? "work")
    .toLowerCase()
    .replace(/[^a-z0-9]+/g, "-")
    .replace(/^-+|-+$/g, "")
    .slice(0, 40) || "work";
  return `${k}/${slug}`;
}

/** A verifier step as Claude runs it: the full-suite switch taken off (`UNIT_ALL=1` as an env var, a prefix or an `export`; a trailing
 * ` --all`, which tests/unit.ts reads as UNIT_ALL). A form it cannot take off safely (UNIT_ALL left over) stays as it was.
 * @returns {{cmd: string, env: Record<string,string>}} */
function plainStep(st) {
  const env = Object.fromEntries(Object.entries(st?.env ?? {}).filter(([k]) => k !== "UNIT_ALL"));
  const cmd = String(st?.cmd)
    .replace(/\bexport\s+UNIT_ALL=[^\s;)]+\s*;\s*/g, "")
    .replace(/\bUNIT_ALL=[^\s;)]+(\s+|\s*;\s*)/g, "")
    .replace(/\s+--all(?=[\s)]*$)/, "");
  return /UNIT_ALL/.test(cmd) ? { cmd: String(st?.cmd), env: st?.env ?? {} } : { cmd, env };
}

/** One step as the text of a command: its env as `export` prefixes, then its command. */
function stepText({ cmd, env }) {
  return `\`${Object.entries(env ?? {}).map(([k, v]) => `export ${k}=${v}; `).join("")}${cmd}\``;
}

/** A step that checks the tree has no diff: it fails until Claude has committed, so it is not part of Claude's pre-commit list. */
const isNoDiffStep = (st) => /git status --porcelain/.test(String(st?.cmd));

/** Builds the implementation brief handed to `claude -p` inside the job container.
 * Claude runs the verifier's steps with the full-suite switch (`UNIT_ALL`, `--all`) taken off: a plain `./saytw test` reports a suite whose
 * inputs are unchanged since its last green run as cached, while the full run costs most of the time budget (PRONTO-3628); the verifier
 * runs the full gate afterwards, offline. The verifier's own steps are listed as the bar only when they differ from Claude's. A step flagged
 * `verifyOnly` (PRONTO-3814: a target's `verifyVerbs`, the host integration suite) is never in Claude's list, only in the bar; when one of them is
 * `./saytw integrate@host`, Claude is told it may check a single scenario with `ONLY=<scenario id>` and must not run the whole suite. */
export function buildBrief(issue, rulesText = "", gateSteps = []) {
  const steps = (gateSteps ?? []).filter((st) => st?.cmd);
  // A `verifyOnly` step (PRONTO-3814) is one the verify actor runs and the implementer never does: it stays in the bar, out of the run list.
  const runSteps = steps.filter((st) => st.verifyOnly !== true);
  const noSwitch = "Never set UNIT_ALL or pass --all when you test: the verifier runs the full gate afterwards, offline, and a failure there is a failed run.";
  const cachedNote = "In a fresh actor your first plain test runs every suite (the green-run records are not seeded, PRONTO-3630); repeats run only the suites your edits touched.";
  const hostNote = "To check one scenario you changed, run `ONLY=<scenario id> MENU_TIME=report SCENARIOS_SOFTWARE_GL=skip ./saytw integrate@host` from the app's folder (this machine is slower than the phone profile and has no GPU, as the verify actor's); never run the whole suite — the verify actor runs it.";
  let verify;
  if (steps.length > 0) {
    const mine = [...new Set(runSteps.filter((st) => !isNoDiffStep(st)).map((st) => stepText(plainStep(st))))];
    const bar = [...new Set(steps.map((st) => stepText({ cmd: String(st.cmd), env: st.env ?? {} })))];
    const differs = mine.join("\n") !== bar.join("\n");
    const generates = runSteps.some((st) => /\bgenerate\b/.test(String(st.cmd)));
    const tests = runSteps.some((st) => /\btest\b/.test(String(st.cmd)));
    const hostVerify = steps.some((st) => st.verifyOnly === true && /integrate@host/.test(String(st.cmd)));
    verify = [
      `Before you commit, run these, in this order, from the repository root, and fix what fails${generates ? " (the verifier fails on a generated file you did not stage, so `git add` what generate wrote)" : ""}:\n${mine.map((g) => `- ${g}`).join("\n")}`,
      tests ? cachedNote : "",
      hostVerify ? hostNote : "",
      differs ? `${noSwitch} For the bar only (not commands to copy), the verifier runs:\n${bar.map((g) => `- ${g}`).join("\n")}` : "",
    ].filter(Boolean).join("\n\n");
  } else {
    verify = `Before you commit, in the app's folder you changed: run \`./saytw generate\`, \`git add\` everything it wrote, then run \`./saytw lint\` and the plain \`./saytw test\`, and fix what they report. ${cachedNote} ${noSwitch} It fails on a generated file you did not stage.`;
  }
  const lines = [
    `Implement ${issue.key}: ${issue.title}`,
    "",
    issue.description ? `Description:\n${issue.description}` : "",
    issue.acceptance ? `Acceptance:\n${issue.acceptance}` : "",
    rulesText ? `Repository rules:\n${rulesText}` : "",
    verify,
    "Commit your changes on the current branch before finishing. Never touch .github/ files or commit secrets.",
  ].filter(Boolean);
  return lines.join("\n\n");
}

/** Checks whether Claude's reported `total_cost_usd` and the ledger's transcript sum agree within `tolerance` (default 5%). */
export function costAgreement(claudeCostUsd, ledgerCostUsd, tolerance = 0.05) {
  const a = Number(claudeCostUsd);
  const b = Number(ledgerCostUsd);
  if (!Number.isFinite(a) || !Number.isFinite(b) || a < 0 || b < 0) {
    return { within: false, diffRatio: null };
  }
  const denom = Math.max(a, b);
  if (denom === 0) return { within: true, diffRatio: 0 };
  const diffRatio = Math.abs(a - b) / denom;
  return { within: diffRatio <= tolerance, diffRatio };
}
