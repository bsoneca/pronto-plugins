// What the factory's cases call beyond the pure JS modules (tests/unit/factory_*.cue, namespace `factoryrun`):
// records to rows, committed JSON against CUE exports, and SQLite ledger/attempt round-trips on temp folders.
export { calibration, trial } from '../../factory/evolution/calibrate.js';
export { sources } from '../../factory/evolution/lookup.js';
export { free as generatedFree } from '../../factory/evolution/shipping/shipping.js';
export { free as handwrittenFree } from '../../factory/evolution/shipping/behavior.js';
export { compare as compareFixes } from '../../factory/evolution/compare.js';
import { prepareVerification } from '../../factory/evolution/admit.js';
export function evolutionAdmission(change) {
  const root = Deno.makeTempDirSync();
  try {
    const base = `${root}/base`, candidate = `${root}/candidate`, target = 'apps/shipping';
    const path = `${target}/policy.cue`;
    for (const dir of [base, candidate]) {
      Deno.mkdirSync(`${dir}/${target}`, { recursive: true });
      Deno.writeTextFileSync(`${dir}/${path}`, 'minimum: 5001');
      Deno.writeTextFileSync(`${dir}/${target}/test.js`, 'protected');
    }
    const source = `${candidate}/${path}`, test = `${candidate}/${target}/test.js`;
    if (change !== 'empty') Deno.writeTextFileSync(source, 'minimum: 5000');
    if (change === 'mode') Deno.chmodSync(source, 0o755);
    if (change === 'oversized') Deno.truncateSync(source, 2 * 1024 * 1024);
    if (change === 'add') Deno.writeTextFileSync(`${candidate}/.extra`, '');
    if (change === 'delete') Deno.removeSync(test);
    if (change === 'protected') Deno.writeTextFileSync(test, 'bypass');
    if (change === 'symlink' || change === 'hardlink') {
      Deno.removeSync(source);
      Deno.writeTextFileSync(`${root}/outside`, 'minimum: 5000');
      if (change === 'symlink') Deno.symlinkSync(`${root}/outside`, source);
      else Deno.linkSync(`${root}/outside`, source);
    }
    const verbs = change === 'missing' ? [] : ['./saytw test', './saytw integrate'];
    const targetConfig = { admittedTargets: [{ path: target, admitted: change !== 'excluded', verbs }] };
    const { steps, edits } = prepareVerification(base, candidate, {
      targetConfig, target, editable: [path], privateChecks: change === 'unchecked' ? [] : ['boundary'],
    });
    return { commands: steps.map(step => step.cmd), paths: [...edits.keys()], text: new TextDecoder().decode(edits.get(path)) };
  } finally {
    Deno.removeSync(root, { recursive: true });
  }
}

export async function evolutionTrees(...args) {
  const root = Deno.makeTempDirSync();
  try {
    // Keep the worker flag local to replay, not the shared unit runner.
    const driver = new URL('./evolution_disk.js', import.meta.url).pathname;
    const result = await new Deno.Command(Deno.execPath(), {
      args: ['run', '--no-config', '--no-prompt', '--unstable-worker-options', `--allow-read=${root}`,
        `--allow-write=${root}`, driver, root, JSON.stringify(args)],
      signal: AbortSignal.timeout(10000),
    }).output();
    if (!result.success) throw new Error(new TextDecoder().decode(result.stderr));
    return { report: JSON.parse(new TextDecoder().decode(result.stdout)), remaining: Array.from(Deno.readDirSync(root)) };
  } finally {
    Deno.removeSync(root, { recursive: true });
  }
}
import example from '../../factory/evolution/example.json' with { type: 'json' };
export const evolutionExample = () => example;
import { dedupe, fallbackHopsOf, ledgerRow, priceRow, prices, rowsOf, summarise } from '../../factory/ledger.js';
import { attemptsForKey, attemptsSummary, importAll, linesOf, open, recordAttempt, rowsBetween, sessionListUsd, spendForCaps, undated } from '../../factory/ledger.ts';
import {
  adminProbePaths, buildPrBody, buildPrTitle, checkGhToken, checkPrHeld, credentialArgs, ghSecretManifest, parseGithubRemote, planPublish, prCreateArgs, prDisableAutoArgs, prEditArgs,
  annotationClearTolerated, gitEnvFrom, secretAnnotationClearArgs, planHoldSteps, prHoldLabelArgs, prUndoReadyArgs, prViewHeldArgs, publishEnvExtras, pushArgs, pushProbeArgs, secretApplyArgs, tokenSource, verifyDeadlineMin,
} from '../../factory/publish.js';
import { imageRefsIn, pinsOf } from '../../factory/registry.js';
import { meter, settleCall, usageFromJson, usageFromSse } from '../../factory/meter.js';
import { publishVerified } from '../../factory/publish.ts';
import { isReleaseHeld, prepareBaseBundle } from '../../factory/run.ts';
import { config as factoryConfig } from '../../factory/vm.js';
import { checks as spikeChecks } from '../../factory/spike/spike.js';
import {
  actorList,
  actorRole,
  actorTemplateManifest,
  actorTemplateName,
  admitByCapacity,
  activeRunIdsOf,
  actorPlacementProblem,
  clusterConfigDrift,
  noWorkerRoom,
  resumeStep,
  templateDeleteSucceeded,
  parseActorTemplateName,
  poolOfRole,
  staleRunTemplates,
  buildProntoWorkflowCommands,
  denyAllEgressPolicyManifest,
  egressPolicyManifest,
  evaluateChangedFiles,
  evaluateIsolationProbes,
  secretDeleteSucceeded,
  childEnvFrom,
  classifyTcpReply,
  classifyHttpsResult,
  capTranscriptEntries,
  classifyUdpResult,
  evaluateWorkflowRun,
  implementClaudeCommand,
  implementLocalOf,
  localLeaseVerdict,
  localFailuresBefore,
  defaultTimeoutMin,
  qwen4BinDir,
  leaseDirOk,
  withLease,
  shapeStepOutput,
  shapeKeptWork,
  stripAnsi,
  headBytes,
  capReason,
  tailBytes as tailBytesRaw,
  assertRegistryRef,
  kindClusterConfigYaml,
  namespacePolicyConfigMap,
  parseNodeStatuses,
  planMultiNodeActors,
  registryManifests,
  registryNetworkPolicy,
  meterCaps,
  meterFigures,
  meterRegistration,
  meterStopReason,
  newRunKey,
  runKeySecretCreateArgs,
  runKeySecretDeleteArgs,
  runKeySecretGetArgs,
  runKeySecretName,
  runKeyUri,
  blockedProbeSpecs,
  exitWithMeter,
  meterPoll,
  runShortId,
  staleRunKeys,
  ateletRegistryPatch,
  resolveImplementModel,
  saytVersionRefusal,
  initRefusal,
  cueBudgetRefusal,
  substrate as substrateConfig,
  tokenMarginMs,
  upOrder,
  upVmVerdict,
  seedUnitPlan,
  boardMoveVerdict,
  boardGate,
  boardMoveOutcome,
  backlogMoveAllowed,
  parseRefusal,
  publishedLine,
  refusalLine,
  workerPoolManifest,
} from '../../factory/substrate.js';

export { saytVersionRefusal, initRefusal, cueBudgetRefusal, upVmVerdict, seedUnitPlan };

const seedScript = new URL('../../factory/sandbox/actor/seed-unit.sh', import.meta.url).pathname;
/** PRONTO-3630: sandbox/actor/seed-unit.sh run by sh on a scratch folder. Options: `records` {"suite/slot.json": text} the image kept; `existing` {path under apps/brawl-chess: text}
 *  the checkout already has; `links` {path under apps/brawl-chess: "outside" (a folder beside the repo) | "dangling" (a target that does not exist)}; `noApp` (no apps/brawl-chess).
 *  Returns {code, stderr, seeded: the records under .task/unit with their text, outside: what the link target folder holds, dangling: whether a file appeared at a dangling target}. */
export const seedUnitRun = ({ records = {}, existing = {}, links = {}, noApp = false } = {}) => {
  const dir = Deno.makeTempDirSync();
  try {
    const from = `${dir}/image/brawl-chess`, repo = `${dir}/repo`, outside = `${dir}/outside`, app = `${repo}/apps/brawl-chess`;
    for (const [r, text] of Object.entries(records)) { Deno.mkdirSync(`${from}/${r.split('/')[0]}`, { recursive: true }); Deno.writeTextFileSync(`${from}/${r}`, text); }
    Deno.mkdirSync(outside, { recursive: true });
    if (!noApp) Deno.mkdirSync(app, { recursive: true });
    for (const [r, text] of Object.entries(existing)) { Deno.mkdirSync(`${app}/${r.split('/').slice(0, -1).join('/')}`, { recursive: true }); Deno.writeTextFileSync(`${app}/${r}`, text); }
    for (const [r, kind] of Object.entries(links)) {
      Deno.mkdirSync(`${app}/${r.split('/').slice(0, -1).join('/')}`, { recursive: true });
      Deno.symlinkSync(kind === 'dangling' ? `${outside}/missing` : outside, `${app}/${r}`);
    }
    const out = new Deno.Command('sh', { args: [seedScript, repo, 'brawl-chess'], env: { SEED_UNIT_FROM: `${dir}/image` }, stdout: 'piped', stderr: 'piped' }).outputSync();
    const seeded = {};
    const walk = (d, rel) => { for (const e of Deno.readDirSync(d)) { const p = `${d}/${e.name}`; if (e.isSymlink) continue; if (e.isDirectory) walk(p, `${rel}${e.name}/`); else seeded[`${rel}${e.name}`] = Deno.readTextFileSync(p); } };
    try { walk(`${app}/.task/unit`, ''); } catch { /* none seeded */ }
    return { code: out.code, stderr: new TextDecoder().decode(out.stderr), seeded, outside: [...Deno.readDirSync(outside)].map((e) => e.name).sort(), dangling: (() => { try { Deno.lstatSync(`${outside}/missing`); return true; } catch { return false; } })() };
  } finally { Deno.removeSync(dir, { recursive: true }); }
};
export { bundleShape, connectAnswer, dockerfileView, graceView, issueView, jobWithIssue, sourceHashMoves, sourceHashPinned, inClusterObject, controllerJobError, controllerJobView, rbacView, submitFlagsView } from './factory_controller.js';
export {
  accessPolicyPlan, capsConfigMap, runBudgetProblem, controllerImagePending, controllerJobName, controllerRbacManifests, inclusterArgs, inclusterMeterUrl, jobOutcome, parseCapsConfig, routerAllowPatch, selectTransport, splitCredentialBundle, submitStep, connectRequest,
} from '../../factory/controller.js';
export { activeIndexRefuses, attemptMoves, attemptsRun, controllerReview, exitStates, imagePending, meterManifestView, meterRun, orphanRestart, retentionDeletes, stateClientRun, sweepRun, transcriptDistinct, transcriptName, transcriptVerdict } from './factory_meter.js';

export {
  adminProbePaths,
  annotationClearTolerated,
  gitEnvFrom,
  secretAnnotationClearArgs,
  publishEnvExtras,
  pushProbeArgs,
  secretApplyArgs,
  tokenSource,
  buildPrBody,
  buildPrTitle,
  checkPrHeld,
  credentialArgs,
  checkGhToken,
  ghSecretManifest,
  planHoldSteps,
  verifyDeadlineMin,
  prDisableAutoArgs,
  prHoldLabelArgs,
  prUndoReadyArgs,
  prViewHeldArgs,
  parseGithubRemote,
  planPublish,
  prCreateArgs,
  prEditArgs,
  pushArgs,
  actorList,
  actorRole,
  actorTemplateManifest,
  actorTemplateName,
  admitByCapacity,
  activeRunIdsOf,
  actorPlacementProblem,
  clusterConfigDrift,
  noWorkerRoom,
  resumeStep,
  templateDeleteSucceeded,
  parseActorTemplateName,
  poolOfRole,
  staleRunTemplates,
  buildProntoWorkflowCommands,
  denyAllEgressPolicyManifest,
  egressPolicyManifest,
  evaluateChangedFiles,
  evaluateIsolationProbes,
  secretDeleteSucceeded,
  childEnvFrom,
  classifyTcpReply,
  classifyHttpsResult,
  capTranscriptEntries,
  classifyUdpResult,
  evaluateWorkflowRun,
  implementClaudeCommand,
  implementLocalOf,
  localLeaseVerdict,
  localFailuresBefore,
  defaultTimeoutMin,
  qwen4BinDir,
  leaseDirOk,
  withLease,
  shapeStepOutput,
  shapeKeptWork,
  stripAnsi,
  headBytes,
  capReason,
  assertRegistryRef,
  kindClusterConfigYaml,
  namespacePolicyConfigMap,
  parseNodeStatuses,
  planMultiNodeActors,
  registryManifests,
  registryNetworkPolicy,
  meterCaps,
  meterFigures,
  meterRegistration,
  meterStopReason,
  newRunKey,
  runKeySecretCreateArgs,
  runKeySecretDeleteArgs,
  runKeySecretGetArgs,
  runKeySecretName,
  runKeyUri,
  blockedProbeSpecs,
  exitWithMeter,
  meterPoll,
  runShortId,
  staleRunKeys,
  ateletRegistryPatch,
  resolveImplementModel,
  tokenMarginMs,
  boardMoveVerdict,
  boardGate,
  boardMoveOutcome,
  backlogMoveAllowed,
  parseRefusal,
  publishedLine,
  refusalLine,
  upOrder,
  workerPoolManifest,
};

/** The rows of the records, one per message id (the last), carrying fallback content-block hops across streamed records of the same id. */
export function deduped(records, ctx = {}) {
  const hopsById = new Map();
  const all = [];
  for (const r of records) {
    const mid = typeof r?.message?.id === 'string' ? r.message.id : null;
    const extra = mid ? (hopsById.get(mid) ?? []) : [];
    all.push(...rowsOf(r, extra));
    if (mid) {
      const h = fallbackHopsOf(r);
      if (h.length) hopsById.set(mid, [...extra, ...h]);
    }
  }
  return dedupe(all).map((r) => ledgerRow(r, ctx));
}

/** The rule of each row of the records. */
export function ruleOf(records) {
  return deduped(records).map((r) => r.rule);
}

/** The issue and the reason of each row of the records: one of the two is null. */
export function issueOrReason(records) {
  return deduped(records).map((r) => [r.issue, r.reason]);
}

/** The one row a record gives, as the ledger keeps it. */
export function rowOfRecord(record, ctx = {}) {
  return ledgerRow(rowsOf(record)[0], ctx);
}

/** Whether two JSON values are canonically equal (keys sorted: cue's order differs between commands). */
function canonSame(a, b) {
  const canon = (v) => (Array.isArray(v) ? v.map(canon) : v && typeof v === 'object' ? Object.fromEntries(Object.keys(v).sort().map((k) => [k, canon(v[k])])) : v);
  return JSON.stringify(canon(a)) === JSON.stringify(canon(b));
}

/** Whether the committed prices.json is what factory/prices.cue exports. */
export function pricesSame(exported) {
  return canonSame(exported, prices);
}

/** Whether the committed meter.json is what factory/meter.cue exports. */
export function meterSame(exported) {
  return canonSame(exported, meter);
}

/** The models the meter has a window for and `prices` has no entry for. */
export function modelsUnpriced() {
  return Object.keys(meter.contextTokens).filter((m) => !Object.hasOwn(prices, m));
}

/** What a streamed response settles at: its events' usage priced, or `worst` when the stream never finished. */
export function settleStream(events, model, worst) {
  return settleCall({ usage: usageFromSse(events), model, worst });
}

/** The dollars a call settles at (`settleCall`'s `usd`). */
export function settleUsd(call) {
  return settleCall(call).usd;
}

/** Whether the meter and the ledger bill an API `usage` block (and the `content` blocks of its message) alike, from a JSON body. */
export function meterVsLedger(usage, model, content = []) {
  const rec = { type: "assistant", timestamp: "2026-12-01T12:00:00Z", message: { id: "msg_1", model, usage, content } };
  const ledger = rowsOf(rec).reduce((t, r) => t + priceRow(r).listValue, 0);
  const settled = settleCall({ usage: usageFromJson({ usage, content }), model, worst: -1, day: "2026-12-01" });
  return settled.source === "usage" && Math.abs(settled.usd - ledger) < 1e-12;
}

/** The same, from the events of a stream: the fallback blocks as `content_block_start`, the usage in `message_start` and `message_delta`. */
export function meterVsLedgerSse(usage, model, content = []) {
  const rec = { type: "assistant", timestamp: "2026-12-01T12:00:00Z", message: { id: "msg_1", model, usage, content } };
  const ledger = rowsOf(rec).reduce((t, r) => t + priceRow(r).listValue, 0);
  const events = [
    { type: "message_start", message: { id: "msg_1", usage: { input_tokens: usage.input_tokens } } },
    ...content.map((b, i) => ({ type: "content_block_start", index: i, content_block: b })),
    { type: "message_delta", usage },
  ];
  const settled = settleCall({ usage: usageFromSse(events), model, worst: -1, day: "2026-12-01" });
  return settled.source === "usage" && Math.abs(settled.usd - ledger) < 1e-12;
}

/** Whether the committed config.json is what factory/config.cue exports. */
export function configSame(exported) {
  return canonSame(exported, factoryConfig);
}

/** Whether the committed spike/checks.json is what factory/spike/checks.cue exports. */
export function spikeChecksSame(exported) {
  return canonSame(exported, spikeChecks);
}

/** Whether the committed substrate.json is what factory/substrate.cue exports. */
export function substrateSame(exported) {
  return canonSame(exported, substrateConfig);
}

const jsonl = (records) => records.map((r) => JSON.stringify(r)).join('\n') + '\n';

/** Imports `files` (`{ path, records, meta? }`) under a temporary folder twice, then once more after `change` rewrites one file, and reports
 * what each import read and what the ledger held after it. */
export async function importRuns(files, change) {
  const dir = Deno.makeTempDirSync({ prefix: 'factory-ledger-' });
  const db = `${dir}/ledger.sqlite`;
  const projects = `${dir}/projects`;
  const write = (f) => {
    const p = `${projects}/${f.path}`;
    Deno.mkdirSync(p.slice(0, p.lastIndexOf('/')), { recursive: true });
    Deno.writeTextFileSync(p, jsonl(f.records));
    if (f.meta) Deno.writeTextFileSync(p.replace(/\.jsonl$/, '.meta.json'), JSON.stringify(f.meta));
  };
  const held = () => {
    const d = open(db);
    const s = summarise(rowsBetween(d, '2000-01-01', '2100-01-01'), 'agent');
    const issues = Object.fromEntries(s.byIssue.map((i) => [i.issue, i.listValue]));
    d.close();
    return { requests: s.total.requests, output: s.total.output, listValue: s.total.listValue, agents: Object.fromEntries(s.groups.map((g) => [g.key, g.requests])), issues };
  };
  try {
    files.forEach(write);
    const out = [];
    for (const step of [null, null, change]) {
      if (step) {
        write(step);
        await new Promise((r) => setTimeout(r, 5));
      }
      const read = await importAll(projects, db, null);
      out.push({ read: read.read, unchanged: read.unchanged, failed: read.failed, ...held() });
    }
    return out;
  } finally {
    Deno.removeSync(dir, { recursive: true });
  }
}

/** The lines `linesOf` reads of `text` with the cap `max`, and how many it skipped. */
export async function linesCapped(text, max) {
  const dir = Deno.makeTempDirSync({ prefix: 'factory-lines-' });
  try {
    const path = `${dir}/t.jsonl`;
    Deno.writeTextFileSync(path, text);
    const lines = [];
    let skipped = 0;
    for await (const l of linesOf(path, () => skipped++, max)) lines.push(l);
    return { lines, skipped };
  } finally {
    Deno.removeSync(dir, { recursive: true });
  }
}

/** Runs imports one after another over one folder and database: each step may write `files` first, and imports with its `since`. Reports what each
 * import read and what the ledger held after it. */
export async function importSeq(steps) {
  const dir = Deno.makeTempDirSync({ prefix: 'factory-ledger-' });
  const db = `${dir}/ledger.sqlite`;
  const projects = `${dir}/projects`;
  try {
    const out = [];
    for (const step of steps) {
      for (const f of step.files ?? []) {
        const p = `${projects}/${f.path}`;
        Deno.mkdirSync(p.slice(0, p.lastIndexOf('/')), { recursive: true });
        Deno.writeTextFileSync(p, jsonl(f.records));
      }
      const read = await importAll(projects, db, step.since);
      const d = open(db);
      const s = summarise(rowsBetween(d, '2000-01-01', '2100-01-01'), 'agent');
      const issues = Object.fromEntries(s.byIssue.map((i) => [i.issue, i.listValue]));
      const dateless = undated(d);
      d.close();
      out.push({ read: read.read, unchanged: read.unchanged, failed: read.failed, requests: s.total.requests + dateless, undated: dateless, issues });
    }
    return out;
  } finally {
    Deno.removeSync(dir, { recursive: true });
  }
}

/** Records attempts and transcript rows in a temporary SQLite ledger, then returns attemptsSummary and spendForCaps. */
export async function attemptsRoundTrip(files, attempts, key, from, to) {
  const dir = Deno.makeTempDirSync({ prefix: 'factory-attempts-' });
  const dbPath = `${dir}/ledger.sqlite`;
  const projects = `${dir}/projects`;
  try {
    for (const f of files ?? []) {
      const p = `${projects}/${f.path}`;
      Deno.mkdirSync(p.slice(0, p.lastIndexOf('/')), { recursive: true });
      Deno.writeTextFileSync(p, jsonl(f.records));
    }
    await importAll(projects, dbPath, null);
    const db = open(dbPath);
    for (const a of attempts ?? []) recordAttempt(db, a);
    const forKey = attemptsForKey(db, key);
    const summary = attemptsSummary(db, from, to);
    const caps = spendForCaps(db, key, from, to);
    const sessionUsd = Object.fromEntries((attempts ?? []).filter((a) => a.session).map((a) => [a.session, sessionListUsd(db, a.session)]));
    db.close();
    return { count: forKey.length, summary, caps, sessionUsd };
  } finally {
    Deno.removeSync(dir, { recursive: true });
  }
}

/** Verifies `isReleaseHeld` against a real temporary `slot.ts`-format pool directory (slot-1/weight, queue/<ms>-<pid>, live vs dead pid). */
export async function releasePoolCheck() {
  const dir = Deno.makeTempDirSync({ prefix: 'factory-pool-' });
  const livePid = Deno.pid;
  const deadPid = 999999;
  try {
    Deno.mkdirSync(`${dir}/slot-1`, { recursive: true });
    Deno.mkdirSync(`${dir}/queue`, { recursive: true });

    // Live release holder in slot-1/weight
    Deno.writeTextFileSync(`${dir}/slot-1/weight`, `${livePid} 6 prio=release`);
    const liveHolder = await isReleaseHeld(dir);

    // Dead release holder in slot-1/weight is ignored
    Deno.writeTextFileSync(`${dir}/slot-1/weight`, `${deadPid} 6 prio=release`);
    const deadHolder = await isReleaseHeld(dir);

    // Live normal holder in slot-1/weight is not a release hold
    Deno.writeTextFileSync(`${dir}/slot-1/weight`, `${livePid} 2 prio=normal`);
    const normalHolder = await isReleaseHeld(dir);

    // Live queued release ticket in queue/<ms>-<pid>
    Deno.writeTextFileSync(`${dir}/queue/1700000000000-${livePid}`, `6 prio=release beside=1 release-cron`);
    const liveQueue = await isReleaseHeld(dir);

    return { liveHolder, deadHolder, normalHolder, liveQueue };
  } finally {
    Deno.removeSync(dir, { recursive: true });
  }
}

/** Proves `prepareBaseBundle` fetches authoritative `origin/main` even when the caller checkout is on a feature branch with WIP and a stale local `main`. */
export async function seedBundleUsesOriginMain() {
  const dir = Deno.makeTempDirSync({ prefix: 'factory-base-' });
  const env = {
    ...Deno.env.toObject(),
    GIT_AUTHOR_NAME: 'Dev',
    GIT_AUTHOR_EMAIL: 'dev@example.test',
    GIT_COMMITTER_NAME: 'Dev',
    GIT_COMMITTER_EMAIL: 'dev@example.test',
  };
  const git = (cwd, args) => {
    const o = new Deno.Command('git', { args: ['-C', cwd, ...args], env, stdout: 'piped', stderr: 'piped' }).outputSync();
    if (!o.success) throw new Error(`git ${args.join(' ')} failed: ${new TextDecoder().decode(o.stderr)}`);
    return new TextDecoder().decode(o.stdout).trim();
  };
  try {
    const origin = `${dir}/origin.git`;
    const upstream = `${dir}/upstream`;
    const caller = `${dir}/caller`;
    const outTmp = `${dir}/out`;
    const cloned = `${dir}/cloned`;
    Deno.mkdirSync(origin, { recursive: true });
    Deno.mkdirSync(outTmp, { recursive: true });
    git(origin, ['init', '--bare', '-b', 'main']);

    new Deno.Command('git', { args: ['clone', origin, upstream], env, stdout: 'piped', stderr: 'piped' }).outputSync();
    Deno.writeTextFileSync(`${upstream}/base.txt`, 'm1\n');
    git(upstream, ['add', 'base.txt']);
    git(upstream, ['commit', '-m', 'm1']);
    git(upstream, ['push', 'origin', 'HEAD:refs/heads/main']);

    // Caller clones at M1 (local main stays stale at M1) and switches HEAD to an unrelated WIP branch
    new Deno.Command('git', { args: ['clone', origin, caller], env, stdout: 'piped', stderr: 'piped' }).outputSync();
    git(caller, ['checkout', '-b', 'wip/other']);
    Deno.writeTextFileSync(`${caller}/wip.txt`, 'unrelated wip\n');
    git(caller, ['add', 'wip.txt']);
    git(caller, ['commit', '-m', 'unrelated wip']);

    // Upstream advances origin/main to M2
    Deno.writeTextFileSync(`${upstream}/base.txt`, 'm2\n');
    git(upstream, ['add', 'base.txt']);
    git(upstream, ['commit', '-m', 'm2']);
    git(upstream, ['push', 'origin', 'HEAD:refs/heads/main']);
    const m2Sha = git(upstream, ['rev-parse', 'HEAD']);

    const bundlePath = `${outTmp}/main.bundle`;
    const { baseSha } = await prepareBaseBundle(caller, bundlePath, outTmp);
    const heads = new TextDecoder().decode(new Deno.Command('git', { args: ['bundle', 'list-heads', bundlePath], env, stdout: 'piped', stderr: 'piped' }).outputSync().stdout);
    const hasBundleHead = /\bHEAD\b/.test(heads) && /\brefs\/heads\/main\b/.test(heads);
    const cloneRes = new Deno.Command('git', { args: ['clone', '-b', 'main', bundlePath, cloned], env, stdout: 'piped', stderr: 'piped' }).outputSync();
    if (!cloneRes.success) throw new Error(`git clone -b main failed: ${new TextDecoder().decode(cloneRes.stderr)}`);
    git(cloned, ['checkout', '-B', 'pronto-1/test', 'main']);
    const clonedHead = git(cloned, ['rev-parse', 'HEAD']);
    let hasWip = true;
    try { Deno.statSync(`${cloned}/wip.txt`); } catch { hasWip = false; }
    return { matchesOriginMain: baseSha === m2Sha, clonedMatchesOriginMain: clonedHead === m2Sha, hasBundleHead, hasWip };
  } finally {
    Deno.removeSync(dir, { recursive: true });
  }
}

/** Imports a transcript whose detached HEAD row sits inside a real temp git repo with a reflog checkout,
 * plus a multi-key tool-call session on `main`, and returns both summary and spendForCaps. */
export async function importAttributionFlow() {
  const dir = Deno.makeTempDirSync({ prefix: 'factory-attr-' });
  const dbPath = `${dir}/ledger.sqlite`;
  const projects = `${dir}/projects`;
  const repo = `${dir}/repo`;
  try {
    Deno.mkdirSync(repo, { recursive: true });
    const git = (args) => new Deno.Command('git', {
      args: ['-C', repo, ...args],
      env: { ...Deno.env.toObject(), GIT_AUTHOR_NAME: 'Dev', GIT_AUTHOR_EMAIL: 'dev@example.test', GIT_COMMITTER_NAME: 'Dev', GIT_COMMITTER_EMAIL: 'dev@example.test' },
      stdout: 'piped', stderr: 'piped',
    }).outputSync();
    git(['init', '-b', 'main']);
    Deno.writeTextFileSync(`${repo}/a.txt`, '1\n');
    git(['add', 'a.txt']);
    git(['commit', '-m', 'init']);
    git(['checkout', '-b', 'pronto-77/work']);
    const tsIso = new Date().toISOString();
    await new Promise((r) => setTimeout(r, 1100));
    git(['checkout', '--detach', 'HEAD']);

    const p1 = `${projects}/p/detached.jsonl`;
    const p2 = `${projects}/p/lead.jsonl`;
    const p3 = `${projects}/p/lead-dup-loser.jsonl`;
    Deno.mkdirSync(`${projects}/p`, { recursive: true });
    Deno.writeTextFileSync(p1, jsonl([
      { type: 'assistant', sessionId: 's-det', timestamp: tsIso, gitBranch: 'HEAD', cwd: repo, message: { id: 'm-det', model: 'claude-opus-5-5', role: 'assistant', usage: { input_tokens: 1000000, output_tokens: 0 } } },
    ]));
    Deno.writeTextFileSync(p2, jsonl([
      { type: 'assistant', sessionId: 's-lead', timestamp: '2026-12-05T15:00:00Z', gitBranch: 'main', cwd: '/work/app', message: { id: 'm-lead', model: 'claude-opus-5-5', role: 'assistant', content: [{ type: 'tool_use', name: 'bash', input: { cmd: 'work on PRONTO-11 and PRONTO-22' } }], usage: { input_tokens: 1000000, output_tokens: 50000 } } },
    ]));
    // Duplicate message id with lower output tokens (loses UPSERT): must NOT overwrite or delete m-lead's allocations!
    Deno.writeTextFileSync(p3, jsonl([
      { type: 'assistant', sessionId: 's-lead', timestamp: '2026-12-05T15:00:00Z', gitBranch: 'main', cwd: '/work/app', message: { id: 'm-lead', model: 'claude-opus-5-5', role: 'assistant', content: [{ type: 'tool_use', name: 'bash', input: { cmd: 'work on PRONTO-99 and PRONTO-88' } }], usage: { input_tokens: 1000000, output_tokens: 10 } } },
    ]));
    await importAll(projects, dbPath, null);
    const db = open(dbPath);
    const s = summarise(rowsBetween(db, '2000-01-01', '2100-01-01'), 'issue');
    const byIssue = Object.fromEntries(s.byIssue.map((i) => [i.issue, i.listValue]));
    const cap11 = spendForCaps(db, 'PRONTO-11', '2000-01-01', '2100-01-01').issueSpent;
    const cap22 = spendForCaps(db, 'PRONTO-22', '2000-01-01', '2100-01-01').issueSpent;
    const cap99 = spendForCaps(db, 'PRONTO-99', '2000-01-01', '2100-01-01').issueSpent;
    db.close();
    return { withIssue: s.withIssue, requests: s.total.requests, byIssue, cap11, cap22, cap99 };
  } finally {
    Deno.removeSync(dir, { recursive: true });
  }
}

/** childEnvFrom over a plain object standing in for the process environment. */
export function childEnvFromObject(env, extra) {
  return childEnvFrom((name) => env[name], extra);
}

/** classifyTcpReply over a text reply, as the bytes the actor would read. */
export function classifyTcpText(target, text) {
  return classifyTcpReply(target, { kind: 'data', bytes: [...new TextEncoder().encode(text)] });
}

/** Runs a function the way the actor does: only its own source text (fn.toString()), in a scope with no module bindings. */
export function runInjected(fnName, ...args) {
  const fns = { classifyTcpReply, classifyHttpsResult, classifyUdpResult };
  // Every injected function is in scope together, as in the actor's script, so one may call another.
  const fn = new Function(`${Object.values(fns).map((f) => f.toString()).join('\n')}\nreturn ${fnName};`)();
  return fn(...args);
}

/** What the argument lists of a publish may never hold, as booleans: the push's, then the PR's. */
export function publishArgsAudit(branch, lease) {
  const push = pushArgs('/x/verify-clone', 'https://github.com/o/r.git', branch, lease);
  const create = prCreateArgs('o/r', branch, 'T', '/x/body.md');
  const refspecs = push.filter((a) => a.includes('refs/heads/') && !a.startsWith('--force-with-lease='));
  return {
    bareForce: push.includes('--force') || push.includes('-f'),
    plusRefspec: push.some((a) => a.startsWith('+') || a.includes(':+')),
    mirror: push.includes('--mirror'),
    toMain: push.some((a) => a.endsWith(':refs/heads/main') || a === 'main'),
    leaseCount: push.filter((a) => a.startsWith('--force-with-lease=')).length,
    leaseArg: push.find((a) => a.startsWith('--force-with-lease=')),
    refspecs,
    draft: create.includes('--draft'),
    auto: create.includes('--auto'),
    merge: create.includes('merge'),
    labelPair: create[create.indexOf('--label') + 1],
    base: create[create.indexOf('--base') + 1],
  };
}

/** Runs factory/sandbox/actor/hatch-deps.sh `check` on a temporary checkout and reports its exit and which message it gave.
 * `spec`: `main` and `files` (each `null` or `{ lock, pkg, pkgLock }`: main's committed copy, the working tree's), and `baked`
 * (`'main'`: the image was warmed with main's files, `'other'`: with something else, `'none'`: no record). `pinsBaked` (optional, after the image record is written: `'other'`: the pins record holds another hash, `'none'`: no pins record). `pins` (optional) is the same for the toolchain pins:
 * `{ main, files }`, each `{ lock, host, mod, saytw }` (`apps/brawl-chess/{mise.lock,mise.host.lock,cue.mod/module.cue,saytw}`); `coach` (optional) is the same for `apps/coach`. `pinsBaked` names brawl-chess's record; `coachPinsBaked` (`'none'`) removes coach's. */
export function hatchDepsCheck(spec) {
  const dir = Deno.makeTempDirSync({ prefix: 'factory-hatchdeps-' });
  const script = new URL('../../factory/sandbox/actor/hatch-deps.sh', import.meta.url).pathname;
  const env = { XDG_CACHE_HOME: `${dir}/cache`, PATH: Deno.env.get('PATH') ?? '', HOME: dir, GIT_CONFIG_GLOBAL: '/dev/null', GIT_CONFIG_SYSTEM: '/dev/null' };
  const run = (cmd, args, cwd) => {
    const o = new Deno.Command(cmd, { args, cwd, env, stdout: 'piped', stderr: 'piped' }).outputSync();
    return { code: o.code, stderr: new TextDecoder().decode(o.stderr).trim() };
  };
  try {
    const repo = `${dir}/repo`;
    const hs = `${repo}/apps/brawl-chess/hatch-src`;
    const put = (files) => {
      Deno.mkdirSync(hs, { recursive: true });
      for (const [name, key] of [['deno.lock', 'lock'], ['package.json', 'pkg'], ['package-lock.json', 'pkgLock']]) {
        if (files[key] === undefined) { try { Deno.removeSync(`${hs}/${name}`); } catch { /* absent */ } } else Deno.writeTextFileSync(`${hs}/${name}`, files[key]);
      }
    };
    const putPins = (pins, name0 = 'brawl-chess') => {
      const app = `${repo}/apps/${name0}`;
      Deno.mkdirSync(`${app}/cue.mod`, { recursive: true });
      for (const [name, key] of [['mise.lock', 'lock'], ['mise.host.lock', 'host'], ['cue.mod/module.cue', 'mod'], ['saytw', 'saytw']]) {
        if (pins[key] === undefined) { try { Deno.removeSync(`${app}/${name}`); } catch { /* absent */ } } else Deno.writeTextFileSync(`${app}/${name}`, pins[key]);
      }
    };
    Deno.mkdirSync(repo, { recursive: true });
    run('git', ['init', '-q', '-b', 'main'], repo);
    if (spec.main) {
      put(spec.main);
      if (spec.pins?.main) putPins(spec.pins.main);
      if (spec.coach?.main) putPins(spec.coach.main, 'coach');
      run('git', ['add', '-A'], repo);
      run('git', ['-c', 'user.email=a@b.invalid', '-c', 'user.name=x', 'commit', '-qm', 'main'], repo);
      if (spec.baked === 'main') run('sh', [script, 'write', repo], repo);
    }
    if (spec.baked === 'other') {
      Deno.mkdirSync(`${dir}/cache/factory-actor`, { recursive: true });
      Deno.writeTextFileSync(`${dir}/cache/factory-actor/hatch-deps.sha256`, 'not-the-hash\n');
    }
    if (spec.pinsBaked === 'other') Deno.writeTextFileSync(`${dir}/cache/factory-actor/pins-brawl-chess.sha256`, 'not-the-pins-hash\n');
    else if (spec.pinsBaked === 'none') { try { Deno.removeSync(`${dir}/cache/factory-actor/pins-brawl-chess.sha256`); } catch { /* absent */ } }
    if (spec.coachPinsBaked === 'none') { try { Deno.removeSync(`${dir}/cache/factory-actor/pins-coach.sha256`); } catch { /* absent */ } }
    if (spec.files) put(spec.files);
    else if (spec.main) Deno.removeSync(hs, { recursive: true });
    if (spec.pins?.files) putPins(spec.pins.files);
    if (spec.coach?.files) putPins(spec.coach.files, 'coach');
    const r = run('sh', [script, 'check', repo], repo);
    const kind = r.code === 0 ? 'pass'
      : /edits \S+'s toolchain pins/.test(r.stderr) ? 'pinsedit'
      : /no toolchain-pins record/.test(r.stderr) ? 'nopins'
      : /toolchain pins|\{mise\.lock/.test(r.stderr) ? 'pinsstale'
      : /edits hatch-src's dependencies/.test(r.stderr) ? 'edits'
      : /no hatch-deps record/.test(r.stderr) ? 'norecord'
      : /is missing/.test(r.stderr) ? 'missing'
      : /has a hatch-deps record but/.test(r.stderr) ? 'nosrc'
      : /image is stale/.test(r.stderr) ? 'stale' : 'other';
    return { code: r.code, kind, names: /apps\/coach/.test(r.stderr) ? 'coach' : /apps\/brawl-chess/.test(r.stderr) ? 'brawl-chess' : null };
  } finally {
    Deno.removeSync(dir, { recursive: true });
  }
}

/** publishVerified on a repo whose origin is a GitHub remote, with the scoped token read from a file holding `tokenText` (null: no such file).
 * Both refusals come before any network use, so nothing leaves the machine; the Keychain is never asked, as a file is always named. */
export async function publishWithTokenFile(tokenText, files) {
  const dir = Deno.makeTempDirSync({ prefix: 'factory-pubtoken-' });
  try {
    const git = (args) => new Deno.Command('git', { args: ['-C', dir, ...args], stdout: 'null', stderr: 'null' }).outputSync();
    git(['init', '-b', 'main']);
    git(['remote', 'add', 'origin', 'https://github.com/o/r.git']);
    const file = `${dir}/token`;
    if (tokenText !== null) Deno.writeTextFileSync(file, tokenText);
    const sha = '0123456789abcdef0123456789abcdef01234567';
    const res = await publishVerified({
      repoDir: dir, verifyClone: dir, key: 'PP-12', title: 't', branch: 'pp-12/x', verifiedHead: sha, actor2Head: sha,
      lastPushedHead: null, noPublish: false, claudeToken: 'sk-ant-oat01-fakeTestToken1234567890', changedFiles: files ?? ['apps/a/x.js'], ghTokenFile: file,
      body: { attempt: 1, steps: [], isolation: true, costUsd: null, ledgerCostUsd: null, model: null },
    });
    return { ok: res.ok, published: res.published, reason: res.reason };
  } finally {
    Deno.removeSync(dir, { recursive: true });
  }
}

/** publishVerified with PRONTO_FACTORY_GH_TOKEN_FILE set to the empty string and no file argument: the publish must fail closed before any network
 * or Keychain use (a stale fallback would ask the Keychain). The variable is put back. */
export async function publishWithEmptyEnvTokenFile(files) {
  const dir = Deno.makeTempDirSync({ prefix: 'factory-pubenv-' });
  const prior = Deno.env.get('PRONTO_FACTORY_GH_TOKEN_FILE');
  try {
    const git = (args) => new Deno.Command('git', { args: ['-C', dir, ...args], stdout: 'null', stderr: 'null' }).outputSync();
    git(['init', '-b', 'main']);
    git(['remote', 'add', 'origin', 'https://github.com/o/r.git']);
    Deno.env.set('PRONTO_FACTORY_GH_TOKEN_FILE', '');
    const sha = '0123456789abcdef0123456789abcdef01234567';
    const res = await publishVerified({
      repoDir: dir, verifyClone: dir, key: 'PP-12', title: 't', branch: 'pp-12/x', verifiedHead: sha, actor2Head: sha,
      lastPushedHead: null, noPublish: false, claudeToken: 'sk-ant-oat01-fakeTestToken1234567890', changedFiles: files ?? ['apps/a/x.js'],
      body: { attempt: 1, steps: [], isolation: true, costUsd: null, ledgerCostUsd: null, model: null },
    });
    return { ok: res.ok, published: res.published, reason: res.reason };
  } finally {
    if (prior === undefined) Deno.env.delete('PRONTO_FACTORY_GH_TOKEN_FILE'); else Deno.env.set('PRONTO_FACTORY_GH_TOKEN_FILE', prior);
    Deno.removeSync(dir, { recursive: true });
  }
}

/** A value as JSON text, so a case can match a regular expression over what a function built. */
export function json(value) {
  return JSON.stringify(value);
}

/** The sayt the actor image's Dockerfile installs (its ARG and every committed digest case) against `actorSayt` in substrate.cue, and the record the controller reads. */
export function actorSaytView() {
  const text = Deno.readTextFileSync(new URL('../../factory/sandbox/actor/Dockerfile', import.meta.url).pathname);
  const arg = /^ARG SAYT_VERSION=(\S+)$/m.exec(text)?.[1] ?? null;
  const digestCases = [...text.matchAll(/^\s+(v[0-9.]+)\/(arm64|amd64)\) SAYT_ARCH=/gm)].map((m) => `${m[1]}/${m[2]}`).sort();
  return {
    arg,
    pinned: substrateConfig.actorSayt,
    digestCases,
    writesRecord: text.includes('> /usr/local/lib/factory-actor/sayt-version'),
    labelled: text.includes('LABEL pronto.factory.sayt-version="${SAYT_VERSION}"'),
  };
}

/** The actor Dockerfile's text as its own RUN steps (`{header, text}`: the RUN line with its flags, and the whole continued body with
 * BuildKit's comment lines already stripped), so a case can ask what one step does. */
function dockerfileRuns(text) {
  const lines = text.split('\n');
  const runs = [];
  for (let i = 0; i < lines.length; i++) {
    const line = lines[i];
    if (/^\s*#/.test(line) || !/^RUN(?:\s|$)/.test(line)) continue;
    let open = line.trimEnd().endsWith('\\');
    const header = line.replace(/\\\s*$/, '');
    let body = header.replace(/^RUN\s+/, '');
    let j = i + 1;
    while (open && j < lines.length) {
      const next = lines[j];
      if (/^\s*#/.test(next)) { j++; continue; }
      body += '\n' + next.replace(/\\\s*$/, '');
      open = next.trimEnd().endsWith('\\');
      j++;
    }
    runs.push({ header, text: body });
    i = j - 1;
  }
  return runs;
}

/** The actor image's apps/coach half (PRONTO-3816), read off the Dockerfile: the warm run with network and the offline proof of the
 * same gate, both of which the image needs because an actor has no egress but the Anthropic API. */
export function actorCoachWarmView() {
  const runs = dockerfileRuns(Deno.readTextFileSync(new URL('../../factory/sandbox/actor/Dockerfile', import.meta.url).pathname));
  const warm = runs.find((r) => r.text.includes('pronto-warm-coach')) ?? null;
  const proof = runs.find((r) => r.text.includes('apps/coach') && /--network=none/.test(r.header)) ?? null;
  const has = (step, parts) => step !== null && parts.every((p) => step.text.includes(p));
  return {
    warmInstallsCoach: has(warm, ['mise install', 'MISE_ENV=host mise install', './saytw generate', './saytw lint', 'UNIT_ALL=1 ./saytw test']),
    warmRemovesSecrets: has(warm, ['rm -rf /tmp/pronto-warm-coach', '/pronto/coach"']),
    proofRemovesSecrets: has(proof, ['/pronto/coach"']),
    coachRunsGuardDockerenv: has(warm, ['test ! -e /.dockerenv']) && has(proof, ['test ! -e /.dockerenv']),
    offlineProvesCoach: has(proof, ['memstep coach-generate', 'memstep coach-lint', 'memstep coach-test']),
    coachProofCleansRepo: has(proof, ['test -z "$(git status --porcelain --untracked-files=all)"', 'find /work/repo -mindepth 1 -delete']),
  };
}

/** tailBytes with a redact that hides the word SECRET: shows the redaction runs before the cut. */
export function tailRedacted(text, maxBytes) {
  return tailBytesRaw(text, maxBytes, (t) => t.replaceAll("SECRET", "[REDACTED]"));
}

/** shapeKeptWork with the default patch bound and a small diffstat bound. */
export function keptWithStatBound(stat, patch, maxStatBytes) {
  return shapeKeptWork({ stat, patch }, 65536, (t) => t, maxStatBytes);
}

/** The actor Dockerfile's whole ENTRYPOINT argv (PRONTO-3627: tini as PID 1, then the unchanged Deno runner command) and whether the image installs tini. */
export function actorInitView() {
  const text = Deno.readTextFileSync(new URL('../../factory/sandbox/actor/Dockerfile', import.meta.url).pathname);
  const entry = /^ENTRYPOINT (\[.*\])$/m.exec(text)?.[1] ?? null;
  return {
    argv: entry === null ? null : JSON.parse(entry),
    installsTini: /^\s+tini \\$/m.test(text),
  };
}

/** `withLease` over a run that takes a lease and leaves by `how`: "return" (0), "refuse" (an early `return 3`), "throw", or "never-taken" (refused before it took one).
 * What comes back is the result and how many times the lease was released. */
export async function leaseHeldThrough(how) {
  const held = { release: null };
  let released = 0;
  const run = (h) => {
    if (how !== 'never-taken') h.release = () => { released++; };
    if (how === 'throw') return Promise.reject(new Error('boom'));
    return Promise.resolve(how === 'return' ? 0 : 3);
  };
  let result;
  try {
    result = await withLease(held, run);
  } catch {
    result = 'threw';
  }
  return { result, released };
}

/** The refs the committed substrate.json and meter.json pin (PRONTO-3631), against what a collection keeps: every `localhost:30500/…@sha256:` string in either file,
 * and whether the pins read from the files' fields (pinsOf) and the CUE's `registryPins` cover them. */
export function committedPinCoverage(registryPins) {
  const dir = new URL('../../factory/', import.meta.url).pathname;
  const texts = ['substrate.json', 'meter.json'].map((f) => Deno.readTextFileSync(dir + f));
  const [substrate, meterDoc] = texts.map((t) => JSON.parse(t));
  const pins = pinsOf(substrate, meterDoc);
  const all = texts.flatMap((t) => imageRefsIn(t, substrate.registry.pull));
  return {
    refs: all.length,
    unkept: all.filter((r) => !pins.includes(r)),
    cuePinsMatch: JSON.stringify([...registryPins].sort()) === JSON.stringify([...pins].sort()),
  };
}

/** The `registry.gc` block of the committed substrate.json. */
export function committedGc() {
  return JSON.parse(Deno.readTextFileSync(new URL('../../factory/substrate.json', import.meta.url).pathname)).registry.gc;
}

/** The longest process the actor's runner accepts, in minutes: `MAX_TIMEOUT_MS` read from the runner's own text (factory/sandbox/actor/runner.ts), which the actor image runs and no import reaches. */
export function runnerMaxProcessMin() {
  const text = Deno.readTextFileSync(new URL('../../factory/sandbox/actor/runner.ts', import.meta.url));
  const m = /^const MAX_TIMEOUT_MS = (\d+(?: \* \d+)*);/m.exec(text);
  return m ? m[1].split(' * ').reduce((a, b) => a * Number(b), 1) / 60000 : null;
}
