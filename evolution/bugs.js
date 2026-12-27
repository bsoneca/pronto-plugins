// Does a proposed patch fix a known bug? The bug's own tests, which the engineer
// never sees, are laid over the patched tree and run through hostile.js. Only
// exit statuses count.
import { gap } from './findings.js';
import { as, guarded, hand, probe, readable, revise, session } from './hostile.js';

const ARMS = ['baseline', 'candidate'];
// A run that ended this way says something about the Mac, not about the patch.
const OUTSIDE = ['busy', 'occupied', 'intrusion'];
const sleep = ms => new Promise(resolve => setTimeout(resolve, ms));
class Stop extends Error {
  constructor(outcome, reason) { super(reason); this.result = { outcome, reason }; }
}

// `source` is the broken commit and `fix` the patch that is known to repair it.
// `lay` writes the private tests into a tree, over whatever is there. `steps` must
// all pass on a fixed tree. `control` runs the same tests with a wrong expectation
// and must fail: a program that ends every test early with a pass fixes nothing.
// Each is a function from the run's folder to a command.
// `patches` holds each arm's patches as bytes: empty when the engineer changed
// nothing, null when it gave no answer. The result holds a true, false or null for
// each, where null means that nobody can tell.
export const tries = ({ source, fix, lay, steps, control, patches, stepMs = 120000, setup, ...options }) => session(options, async (folder, base) => {
  const run = { ...base, setup };

  // passed, failed, refused, or how a step ended that did not finish.
  async function once(patch, probed) {
    const id = `run.${crypto.randomUUID().slice(0, 8)}`, root = `${folder}/${id}`;
    const { reason } = revise(source, root, patch, lay);
    if (reason) return 'refused';
    const copy = hand(run, root, id);
    try {
      if (probed) {
        const exposed = await probe(run, copy, `${folder}/${id}.probe`);
        if (exposed.length) throw new Stop('exposed', exposed.join(', '));
      }
      const play = async (cmd, i) => (await guarded({ ...run, root: copy, cmd: cmd(copy), log: `${folder}/${id}.${i}.log`, deadline: Date.now() + stepMs })).outcome;
      for (const [i, cmd] of steps.entries()) {
        const outcome = await play(cmd, i);
        if (outcome !== 'passed') return outcome;
      }
      const outcome = await play(control, 'control');
      return outcome === 'failed' ? 'passed' : outcome === 'passed' ? 'failed' : outcome;
    } finally {
      Deno.removeSync(root, { recursive: true });
      as('/bin/chmod', '-R', 'u+rwx', copy);
      as('/bin/rm', '-rf', copy);
    }
  }
  // Waits as long as one step may take for the Mac to be free again.
  async function settled(patch, probed) {
    for (const began = Date.now(); ;) {
      const outcome = await once(patch, probed);
      if (!OUTSIDE.includes(outcome) || Date.now() - began > stepMs) return outcome;
      await sleep(1000);
    }
  }
  // A failure counts only when it repeats while the known fix still passes.
  async function fixed(patch) {
    if (patch === null) return null;
    if (readable(patch)) return false;
    for (let i = 0; i < 2; i++) {
      const outcome = await settled(patch, true);
      if (outcome === 'passed') return true;
      if (outcome === 'refused') return false;
      if (OUTSIDE.includes(outcome)) return null;
    }
    return await settled(fix) === 'passed' ? false : null;
  }

  try {
    // No case unless the tests tell the broken commit from the fixed one, now.
    const broken = await settled(null), repaired = await settled(fix);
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
// records each result before the next step, so a stop loses none.
export async function bug({ propose, keep, ...options }) {
  for (const kind of ['bug', 'rerun']) {
    const patches = await propose(kind);
    if (!ARMS.every(arm => patches[arm]?.length === 3)) throw new Error('Each arm needs three patches');
    const { outcome, reason, ...arms } = await tries({ ...options, patches });
    if (outcome !== 'tried') return { outcome, reason };
    keep(kind, arms);
    if (ARMS.some(arm => arms[arm].includes(null)) || !gap(arms)) break;
  }
  return { outcome: 'recorded' };
}
