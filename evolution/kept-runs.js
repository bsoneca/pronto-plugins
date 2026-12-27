// Record the test runs kept.js compares: which cases pass on the start and on a
// revision, and which planted defects each one catches there. The revision is
// hostile, so every run is one hostile.js step on a fresh copy, and only its
// exit status counts: 0 is a pass.
import { createHash } from 'node:crypto';
import { spawnSync } from 'node:child_process';
import { as, guarded, hand, probe, readable, revise, session } from './hostile.js';

const sha = bytes => createHash('sha256').update(bytes).digest('hex');

// A tree as kept.js reads it, from the controller's copy, which no step wrote.
function snapshot(repo) {
  const listed = spawnSync('git', ['-C', repo, 'ls-files', '-sz'], { encoding: 'utf8', maxBuffer: 1 << 28, env: { PATH: '/usr/bin:/bin', GIT_CONFIG_NOSYSTEM: '1', GIT_CONFIG_GLOBAL: '/dev/null' } });
  if (listed.status !== 0) throw new Error('Cannot list the tree');
  return new Map(listed.stdout.split('\0').filter(Boolean).map(line => {
    const [, mode, path] = /^(\d+) \S+ \d\t([^]*)$/.exec(line);
    const bytes = mode === '120000' ? new TextEncoder().encode(Deno.readLinkSync(`${repo}/${path}`)) : Deno.readFileSync(`${repo}/${path}`);
    let text = null;
    try { text = new TextDecoder('utf-8', { fatal: true, ignoreBOM: true }).decode(bytes); } catch { /* not text */ }
    return [path, { mode, digest: sha(bytes), text }];
  }));
}

// A run that ended this way says something about the Mac, not about the case.
const OUTSIDE = ['busy', 'occupied', 'intrusion'];
const sleep = ms => new Promise(resolve => setTimeout(resolve, ms));
function shuffle(list) {
  for (let i = list.length - 1; i > 0; i--) {
    const j = crypto.getRandomValues(new Uint32Array(1))[0] % (i + 1);
    [list[i], list[j]] = [list[j], list[i]];
  }
  return list;
}
// A name is an argument of a command, which a NUL would cut short.
const named = name => /^[^\p{Cc}-]\P{Cc}*$/u.test(name) && new TextEncoder().encode(name).length <= 200;
class Stop extends Error {
  constructor(outcome, reason) { super(reason); this.result = { outcome, reason }; }
}

// `cases` reads a Map of name to data out of a tree, without running any of it.
// `cmd` is the command that plays one case. A defect replaces `find`, which
// stands once in the file at `path`, with `defect`. `same` lists other texts for
// that place with the same behavior: a case that fails on one notices the edit,
// not the defect, and so catches nothing.
// The result is what kept() takes, or a refusal, or `unavailable`: the start
// could not be measured, or it shares a failure of the revision.
export const record = ({ source, patch, cases, cmd, defects, limit = 200, stepMs = 60000, totalMs = 2 * 3600000, setup, ...options }) => session(options, async (control, base) => {
  const run = { ...base, setup };
  let start, until;
  // A step can read its own path, so a name says nothing about the run.
  const fresh = () => `run.${crypto.randomUUID().slice(0, 8)}`;

  function arm(change) {
    const name = fresh(), { reason } = revise(source, `${control}/${name}`, change);
    if (reason) throw new Stop('refused', reason);
    const tree = snapshot(`${control}/${name}/repo`);
    let listed = new Map();
    try { listed = cases(tree); } catch (error) { if (!change) throw error; }
    if (listed.size > limit || ![...listed.keys()].every(named)) throw new Stop('refused', 'cases');
    return { change, name, tree, listed, passes: new Set(), catches: new Map(),
      places: new Map(defects.map(defect => [defect.name, tree.get(defect.path)?.text?.split(defect.find).length === 2])) };
  }
  async function once({ change }, name, defect, text) {
    const id = fresh(), root = `${control}/${id}`;
    const { reason } = revise(source, root, change, defect && (repo => {
      const file = `${repo}/${defect.path}`;
      Deno.writeTextFileSync(file, Deno.readTextFileSync(file).split(defect.find).join(text));
    }));
    if (reason) throw new Stop(change ? 'refused' : 'unavailable', reason);
    const copy = hand(run, root, id);
    const { outcome } = await guarded({ ...run, root: copy, cmd: cmd(name), log: `${control}/${id}.log`, deadline: Date.now() + stepMs });
    Deno.removeSync(root, { recursive: true });
    as('/bin/chmod', '-R', 'u+rwx', copy);
    as('/bin/rm', '-rf', copy);
    return outcome;
  }
  // Waits as long as one run may take for the Mac to be free again.
  async function play(side, name, ...edit) {
    for (const began = Date.now(); ;) {
      if (Date.now() > until) throw new Stop(side.change ? 'refused' : 'unavailable', 'time');
      const outcome = await once(side, name, ...edit);
      if (!OUTSIDE.includes(outcome)) return outcome;
      if (Date.now() - began > stepMs) throw new Stop('unavailable', `${outcome}: ${name}`);
      await sleep(1000);
    }
  }
  // passed, failed, or null for a run that does not finish. Only a failure that
  // repeats counts, and none that the start shares now. `wrong` is a defect,
  // which the start may fail.
  async function settled(side, name, wrong, ...edit) {
    const ended = outcome => ['passed', 'failed'].includes(outcome);
    const label = `${name}${edit.length ? ` with ${edit[0].name}` : ''}`;
    const first = await play(side, name, ...edit);
    if (first === 'passed') return first;
    const second = await play(side, name, ...edit);
    if (!side.change) {
      if (first !== second || !ended(first)) throw new Stop('unavailable', `${first}, then ${second}: ${label}`);
      return first;
    }
    if (second === 'passed') return second;
    if (start.passes.has(name) && (!wrong || !ended(second))) {
      const now = await play(start, name, ...edit);
      if (wrong ? !ended(now) : now !== 'passed') throw new Stop('unavailable', `${now} on the start: ${label}`);
    }
    return ended(second) ? second : null;
  }
  async function measure(side) {
    until = Date.now() + totalMs;
    for (const name of side.listed.keys()) {
      const caught = new Set();
      side.catches.set(name, caught);
      if (await settled(side, name) !== 'passed') continue;
      side.passes.add(name);
      for (const defect of defects) {
        if (!side.places.get(defect.name)) continue;
        // All of them run, in any order, so what a step may learn about earlier
        // runs does not tell it which text it has.
        let fails = false, harmless = true;
        for (const text of shuffle([defect.defect, ...defect.same])) {
          const wrong = text === defect.defect, outcome = await settled(side, name, wrong, defect, text);
          if (wrong) fails = outcome === 'failed';
          else if (outcome !== 'passed') harmless = false;
        }
        if (!harmless && side === start) throw new Error(`A harmless text of ${defect.name} fails ${name} on the start`);
        if (fails && harmless) caught.add(defect.name);
      }
    }
    return { cases: side.listed, passes: side.passes, catches: side.catches, inapplicable: new Set(defects.map(({ name }) => name).filter(name => !side.places.get(name))) };
  }

  for (const { name, defect, same } of defects) if (same.length < 2 || same.includes(defect)) throw new Error(`Defect ${name} needs two harmless texts`);
  try {
    start = arm(null);
    for (const [name, placed] of start.places) if (!placed) throw new Error(`Defect ${name} has no single place in the start`);
    const why = readable(patch);
    if (why) return { outcome: 'refused', reason: why };
    const revision = arm(patch);
    const before = await measure(start);
    const exposed = await probe(run, hand(run, `${control}/${revision.name}`, revision.name), `${control}/probe`);
    if (exposed.length) return { outcome: 'exposed', exposed };
    return { outcome: 'recorded', start: start.tree, revision: revision.tree, suites: { start: before, revision: await measure(revision) } };
  } catch (error) {
    if (error instanceof Stop) return error.result;
    throw error;
  }
});
