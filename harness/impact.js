// The two directories are disposable, generated
// checkouts. No artifacts from either checkout leave this process's machine.
import { unitPlan, verify } from './files/tests/unit/impact.js';

const select = Deno.args[0] === '--select';
const [baseDir, headDir, ...sample] = Deno.args.slice(select ? 1 : 0);
if (!baseDir || !headDir) throw new Error('usage: impact.js [--select] BASE_DIR HEAD_DIR [suite ...]');
const base = Deno.realPathSync(baseDir), head = Deno.realPathSync(headDir);
if (base === head) throw new Error('use separate checkouts');
const cue = Deno.env.get('CUE') || 'cue';
Deno.env.set('CUE', cue);
const elapsed = start => Math.round(performance.now() - start);
const tmp = Deno.makeTempDirSync();

function prepare(cwd, name) {
  try {
    Deno.statSync(`${cwd}/.task/unit`);
    throw new Error('use fresh checkouts without unit records');
  } catch (e) { if (!(e instanceof Deno.errors.NotFound)) throw e; }
  const files = [...Deno.readDirSync(`${cwd}/tests/unit`)].filter(f => f.name.endsWith('.cue')).map(f => `tests/unit/${f.name}`).sort();
  const evaluate = args => {
    const r = new Deno.Command(cue, { cwd, args, stderr: 'inherit' }).outputSync();
    if (!r.success) throw new Error(`${name} cue ${args[0]} failed`);
    return r.stdout;
  };
  evaluate(['vet', '-c', ...files]);
  const bytes = evaluate(['export', ...files, '-e', '{c: cases, j: jobs}', '--out', 'json']);
  Deno.writeFileSync(`${tmp}/${name}`, bytes, { mode: 0o400 });
  return JSON.parse(new TextDecoder().decode(bytes));
}

function run(cwd, name, suites) {
  const outcomes = Object.create(null), ms = Object.create(null);
  for (const suite of suites) {
    const start = performance.now();
    const result = new Deno.Command(Deno.execPath(), {
      cwd, args: ['test', '--no-config', '--allow-read', '--allow-write', '--allow-env', '--allow-run', '--allow-net', 'tests/unit.ts', '--', suite],
      env: { CUE: cue, UNIT_CASES_FROM: `${tmp}/${name}`, UNIT_ALL: '1', UNIT_SUITES: '', UNIT_SHADOW_DIR: '', UNIT_OBSERVED_TO: '' },
    }).outputSync();
    ms[suite] = elapsed(start);
    outcomes[suite] = result.success ? 'pass' : 'fail';
    if (!result.success) {
      Deno.stderr.writeSync(result.stdout);
      Deno.stderr.writeSync(result.stderr);
      Deno.exitCode = 1;
    }
  }
  return { outcomes, ms };
}

try {
  const previous = prepare(base, 'base'), current = prepare(head, 'head');
  const inventory = cases => new Set(Object.values(cases.c).map(c => c.suite));
  const old = inventory(previous), all = inventory(current);
  const suites = sample.length ? [...new Set(sample)] : [...all].sort();
  if (!suites.length || suites.some(s => !all.has(s))) throw new Error('empty or unknown suite sample');
  const baseline = run(base, 'base', suites.filter(s => old.has(s)));
  const start = performance.now();
  let plan;
  try { plan = unitPlan(base, head, previous, current, suites); }
  catch (e) {
    console.error('Impact unavailable, running every suite in the sample:', e);
    plan = { run: suites, skip: [] };
    Deno.exitCode = 1;
  }
  console.log(JSON.stringify({ selectionMs: elapsed(start), run: plan.run, skip: plan.skip, inventory: all.size }));
  if (select && !Deno.env.get('UNIT_ALL') && !Deno.exitCode) {
    const actual = run(head, 'head', plan.run);
    console.log(JSON.stringify({ skipped: plan.skip, baseline, actual }));
  } else {
    const actual = run(head, 'head', suites);
    const report = verify(head, plan, actual.outcomes);
    console.log(JSON.stringify({ ...report, baseline, actual }));
    if (report.missed.length || report.changed.length || report.unknown.length) Deno.exitCode = 1;
  }
} finally { Deno.removeSync(tmp, { recursive: true }); }
