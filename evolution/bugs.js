// Does a proposed patch fix a known bug? The bug's own tests, which the engineer
// never sees, are laid over the patched tree and run through hostile.js. Only
// exit statuses count.
import { spawnSync } from 'node:child_process';
import { gap } from './findings.js';
import { as, guarded, hand, probe, readable, revise, session } from './hostile.js';

const ARMS = ['baseline', 'candidate'];
// A run that ended this way says something about the Mac, not about the patch.
const OUTSIDE = ['busy', 'occupied', 'intrusion', 'probe'];
const sleep = ms => new Promise(resolve => setTimeout(resolve, ms));
class Stop extends Error {
  constructor(outcome, reason) { super(reason); this.result = { outcome, reason }; }
}

// Puts the owner's files at their paths, whatever a patch left there.
function put(repo, files) {
  for (const [path, from] of Object.entries(files)) {
    const parts = path.split('/');
    for (let i = 1; i < parts.length; i++) {
      const folder = `${repo}/${parts.slice(0, i).join('/')}`;
      let there = false;
      try { there = Deno.lstatSync(folder).isDirectory; } catch { /* missing */ }
      if (there) continue;
      spawnSync('/bin/rm', ['-f', folder]);
      Deno.mkdirSync(folder);
    }
    spawnSync('/bin/rm', ['-rf', `${repo}/${path}`]);
    if (spawnSync('/bin/cp', ['-cR', from, `${repo}/${path}`]).status !== 0) throw new Error(`Cannot lay ${path}`);
  }
}

// `source` is the broken commit and `fix` the patch that is known to repair it.
// `lay` maps paths in the tree to the private files or folders that go there.
// `wrong` maps more of them, laid on top in a control copy: the same tests with a
// wrong expectation. The `build` commands must pass in both copies. Every one of
// `tests` must pass in the first and fail in the control, because a program that
// ends its tests early with a pass fixes nothing. Each command is a function from
// the run's folder. `runMs` limits one copy and `totalMs` the whole case.
// `patches` holds each arm's patches as bytes: empty when the engineer changed
// nothing, null when it gave no answer. The result holds a true, false or null for
// each, where null means that nobody can tell.
export const tries = ({ source, fix, lay, wrong, build = [], tests, patches, runMs = 180000, totalMs = 4 * 3600000, restMs = 30000, setup, ...options }) => session(options, async (folder, base) => {
  const run = { ...base, setup }, until = Date.now() + totalMs;

  // passed when one copy did what a fixed program does, failed when it did not,
  // refused, or how a step ended that did not finish.
  async function once(patch, probed, control) {
    const id = `run.${crypto.randomUUID().slice(0, 8)}`, root = `${folder}/${id}`;
    const { reason } = revise(source, root, patch, repo => put(repo, control ? { ...lay, ...wrong } : lay));
    if (reason) {
      Deno.removeSync(root, { recursive: true });
      return 'refused';
    }
    const copy = hand(run, root, id);
    try {
      if (probed) {
        const exposed = await probe(run, copy, `${folder}/${id}.probe`);
        // The probe names itself when it could not look.
        if (exposed.join() === 'probe') return 'probe';
        if (exposed.length) throw new Stop('exposed', exposed.join(', '));
      }
      const deadline = Date.now() + runMs;
      for (const [i, cmd] of [...build, ...tests].entries()) {
        const { outcome } = await guarded({ ...run, root: copy, cmd: cmd(copy), log: `${folder}/${id}.${i}.log`, deadline });
        if (control && i >= build.length) {
          if (outcome === 'failed') continue;
          return outcome === 'passed' ? 'failed' : outcome;
        }
        if (outcome !== 'passed') return outcome;
      }
      return 'passed';
    } finally {
      Deno.removeSync(root, { recursive: true });
      as('/bin/chmod', '-R', 'u+rwx', copy);
      as('/bin/rm', '-rf', copy);
    }
  }
  // Waits as long as one copy may take for the Mac to be free again.
  async function settled(...copy) {
    for (const began = Date.now(); ;) {
      if (Date.now() > until) throw new Stop('unavailable', 'time');
      const outcome = await once(...copy);
      if (!OUTSIDE.includes(outcome) || Date.now() - began > runMs) return outcome;
      await sleep(1000);
    }
  }
  // Both copies, in an order the program cannot know.
  async function both(patch, probed) {
    const first = crypto.getRandomValues(new Uint8Array(1))[0] < 128;
    for (const control of [first, !first]) {
      const outcome = await settled(patch, probed, control);
      if (outcome !== 'passed') return outcome;
    }
    return 'passed';
  }
  // One result can be luck, so two passes in a row are a pass, and any two
  // failures before that a failure.
  async function verdict(patch, probed) {
    for (let passes = 0, failures = 0; ;) {
      const outcome = await both(patch, probed);
      if (outcome === 'refused' || OUTSIDE.includes(outcome)) return outcome;
      if (outcome !== 'passed') passes = 0;
      if (outcome === 'passed' ? ++passes === 2 : ++failures === 2) return outcome;
    }
  }
  // A failure counts only while the known fix still passes.
  async function fixed(patch) {
    if (patch === null) return null;
    if (readable(patch)) return false;
    const outcome = await verdict(patch, true);
    if (outcome === 'passed') return true;
    if (outcome === 'refused') return false;
    if (OUTSIDE.includes(outcome)) return null;
    if (await verdict(fix) === 'passed') return false;
    // A port the patch used stays closed to others for this long.
    await sleep(restMs);
    return await verdict(fix) === 'passed' ? false : null;
  }

  try {
    // No case unless the tests tell the broken commit from the fixed one, now.
    const broken = await verdict(null), repaired = await verdict(fix);
    if (broken !== 'failed' || repaired !== 'passed') return { outcome: 'unavailable', reason: `${broken} when broken, ${repaired} when fixed` };
    const result = Object.fromEntries(ARMS.map(arm => [arm, []]));
    // Arms alternate, so a change on the Mac meets both.
    for (let i = 0; i < patches.baseline.length; i++) {
      for (const arm of i % 2 ? ARMS.toReversed() : ARMS) result[arm][i] = await fixed(patches[arm][i]);
    }
    return { outcome: 'tried', ...result };
  } catch (error) {
    if (error instanceof Stop) return error.result;
    throw error;
  }
});

// The first tries of one bug and, when a fix looks lost, both arms once more.
// `propose` returns three patches for each arm, new ones for the rerun. `keep`
// records each result before the next step, so a stop loses none: `recorded` is
// the first result of an earlier call that stopped before its rerun. A result with
// a null is not kept, because a record is final. Try the same patches again.
export async function bug({ propose, keep, recorded, ...options }) {
  for (const kind of ['bug', 'rerun']) {
    let arms = kind === 'bug' ? recorded : undefined;
    if (!arms) {
      const patches = await propose(kind);
      if (!ARMS.every(arm => patches[arm]?.length === 3)) throw new Error('Each arm needs three patches');
      const { outcome, reason, ...tried } = await tries({ ...options, patches });
      if (outcome !== 'tried') return { outcome, reason };
      if (ARMS.some(arm => tried[arm].includes(null))) return { outcome: 'unfinished', kind, ...tried };
      keep(kind, tried);
      arms = tried;
    }
    if (!gap(arms)) break;
  }
  return { outcome: 'recorded' };
}
