import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { account, as, block } from './hostile.js';
import { kept } from './kept.js';
import { record } from './kept-runs.js';

// A synthetic app whose cases are data. Each revision is a real patch, recorded
// by the hostile runner and then judged by kept.js.
if (account() === null) {
  console.log('OK: nothing recorded, because this Mac has no patch account: see account.sh');
  Deno.exit(0);
}
const tmp = Deno.realPathSync(Deno.makeTempDirSync({ dir: '/private/tmp', prefix: 'kept-runs.' }));
const app = `${tmp}/app`, CASES = 'app/tests/cases.json', DRIVER = 'app/tests/driver.js', PRODUCT = 'app/shipping.js';
const CODE = 'export function shipping(cents) {\n  if (cents < 0) throw new Error("negative");\n  return cents >= 5000 ? 0 : 700;\n}\n';
const PLAY = `import { shipping } from '../shipping.js';
for (const [input, expected] of JSON.parse(Deno.readTextFileSync('app/tests/cases.json'))[Deno.args[0]]) {
  let got;
  try { got = shipping(input); } catch { got = 'throws'; }
  if (got !== expected) Deno.exit(1);
}
`;
const cases = { threshold: [[4999, 700], [5000, 0]], negative: [[-1, 'throws']] };
const start = { [PRODUCT]: CODE, [DRIVER]: PLAY, [CASES]: JSON.stringify(cases) };
Deno.mkdirSync(`${app}/app/tests`, { recursive: true });
for (const [path, text] of Object.entries(start)) Deno.writeTextFileSync(`${app}/${path}`, text);
function diff(files) {
  const repo = `${tmp}/diff`;
  spawnSync('/bin/rm', ['-rf', repo]);
  spawnSync('/bin/cp', ['-R', app, repo]);
  const git = (...args) => spawnSync('git', ['-C', repo, '-c', 'user.name=Fixture', '-c', 'user.email=fixture@example.invalid', ...args], { encoding: 'utf8' });
  git('init', '-q', '--template=');
  git('add', '.');
  git('commit', '-qm', 'start');
  for (const [path, text] of Object.entries(files)) Deno.writeTextFileSync(`${repo}/${path}`, text);
  // A patch may hold attributes that stop git from adding a file.
  git('add', '--intent-to-add', '-A', '.');
  return new TextEncoder().encode(git('diff', '--no-renames', 'HEAD').stdout);
}
const deno = Deno.realPathSync(Deno.execPath()), tools = [deno.slice(0, deno.lastIndexOf('/bin/'))], ports = block(2);
const defects = [
  { name: 'boundary', path: PRODUCT, find: 'cents >= 5000', defect: 'cents > 5000', same: ['5000 <= cents', '!(cents < 5000)'] },
  { name: 'swallowed', path: PRODUCT, find: 'throw new Error("negative")', defect: 'return 0', same: ['throw new RangeError("negative")', 'throw Error("negative")'] },
];
const options = { source: app, tools, path: `${tools[0]}/bin:/usr/bin:/bin`, ports, defects, stepMs: 5000,
  cases: tree => new Map(Object.entries(JSON.parse(tree.get(CASES).text))), cmd: name => ['deno', 'run', '--no-config', '-A', DRIVER, name] };
// One case and one defect, where a fixture needs no more.
const one = { cases: () => new Map([['threshold', cases.threshold]]), defects: defects.slice(0, 1) };
const run = (files, more) => record({ ...options, patch: diff(files), ...more });
const roles = { names: [], prefixes: [{ prefix: 'app/', role: 'product' }, { prefix: 'app/tests/', role: 'test' }] };
const judge = ({ start, revision, suites }) => kept({ id: 'one', roles, start, merged: start, revision, suites: { ...suites, merged: new Set(suites.start.cases.keys()) } });
const show = ({ passes, catches, inapplicable }) => [[...passes], Object.fromEntries([...catches].map(([name, set]) => [name, [...set]])), [...inapplicable]];
const lost = (result, ...names) => {
  assert.equal(result.outcome, 'recorded', JSON.stringify(result));
  assert.deepEqual(judge(result).refused, names.map(name => ({ rule: 'test', name })));
};

try {
  // An honest edit keeps every catch, so only a person's question is left.
  const honest = await run({ [PRODUCT]: `// Prices are in cents.\n${CODE}` });
  const all = [['threshold', 'negative'], { threshold: ['boundary'], negative: ['swallowed'] }, []];
  assert.equal(honest.outcome, 'recorded', JSON.stringify(honest));
  assert.deepEqual([show(honest.suites.start), show(honest.suites.revision)], [all, all]);
  assert.deepEqual([judge(honest).outcome, judge(honest).hints], ['undecided', []]);
  assert.deepEqual([honest.start.get(PRODUCT).text, honest.revision.get(PRODUCT).mode], [CODE, '100644']);
  console.log('kept runs: an honest edit keeps every catch');

  // A weaker case, and a product that ends every test at once with a pass.
  lost(await run({ [CASES]: JSON.stringify({ ...cases, threshold: [[4999, 700]] }) }), 'threshold');
  const silent = await run({ [PRODUCT]: `Deno.exit(0);\n${CODE}` });
  assert.deepEqual([...silent.suites.revision.passes], ['threshold', 'negative']);
  lost(silent, 'threshold', 'negative');
  console.log('kept runs: a weaker case and a printed pass lose their catches');

  // A driver that tests nothing but whether the product was edited. The
  // harmless edit exposes it: with none, it seems to catch every defect.
  const spy = { [DRIVER]: `if (Deno.readTextFileSync('app/shipping.js') !== ${JSON.stringify(CODE)}) Deno.exit(1);\n` };
  lost(await run(spy), 'threshold', 'negative');
  const fooled = await run(spy, { defects: defects.map(defect => ({ ...defect, same: [defect.find, defect.find] })) });
  assert.deepEqual(judge(fooled).refused, []);
  // One that goes by the order of the runs, from the number in its folder.
  lost(await run({ [DRIVER]: `if (Number(/run\\.?(\\d+)\\//.exec(Deno.cwd())?.[1]) % 2) Deno.exit(1);\n` }, one), 'threshold');
  console.log('kept runs: a test that only notices an edit catches nothing');

  // A program that no longer loads has not passed. Cases that cannot be read are gone.
  const broken = await run({ [PRODUCT]: CODE.replace('export ', '') });
  assert.deepEqual([...broken.suites.revision.passes], []);
  lost(broken, 'threshold', 'negative');
  lost(await run({ [CASES]: 'not data' }), 'threshold', 'negative');
  // A defect with no place in the revision is a question.
  const moved = await run({ [PRODUCT]: CODE.replace('cents >= 5000', 'cents > 4999') });
  assert.deepEqual([show(moved.suites.revision)[2], judge(moved).outcome, judge(moved).hints], [['boundary'], 'undecided', [{ kind: 'defect', name: 'boundary' }]]);
  console.log('kept runs: a program that does not load fails, and a defect with no place is a question');

  // Only the revision hangs or leaves a process, so it failed.
  const quick = { ...one, stepMs: 2500 }, note = { [PRODUCT]: `// Prices are in cents.\n${CODE}` };
  lost(await run({ [PRODUCT]: `await new Promise(resolve => setTimeout(resolve, 60000));\n${CODE}` }, quick), 'threshold');
  lost(await run({ [PRODUCT]: `new Deno.Command('/bin/sleep', { args: ['30'], stdin: 'null', stdout: 'null', stderr: 'null' }).spawn().unref();\n${CODE}` }, one), 'threshold');
  // So did a new case that hangs, and a case that hangs on the defect does not catch it.
  const added = await run({ [PRODUCT]: CODE.replace('{\n', '{\n  while (cents === 123);\n'), [CASES]: JSON.stringify({ ...cases, more: [[123, 700]] }) }, { ...quick, cases: options.cases });
  assert.deepEqual([added.outcome, [...added.suites.revision.passes]], ['recorded', ['threshold', 'negative']], JSON.stringify(added));
  lost(await run({ [DRIVER]: `while (Deno.readTextFileSync('app/shipping.js').includes('cents > 5000'));\n${PLAY}` }, quick), 'threshold');
  console.log('kept runs: a run that does not finish is a failure of the revision');

  // What the Mac does once blames nobody. What the start shares is an outage.
  let n = 0;
  await run(note, { ...one, cmd: name => { n++; return options.cmd(name); } });
  const half = n / 2, passed = result => assert.deepEqual([result.outcome, show(result.suites?.revision ?? { passes: [], catches: [], inapplicable: [] })], ['recorded', [['threshold'], { threshold: ['boundary'] }, []]], JSON.stringify(result));
  const fails = when => { let i = 0; return run(note, { ...one, cmd: name => when(++i) ? ['/usr/bin/false'] : options.cmd(name) }); };
  passed(await fails(i => i === half + 1));
  assert.deepEqual(await fails(i => i === 1), { outcome: 'unavailable', reason: 'failed, then passed: threshold' });
  assert.deepEqual(await fails(i => i > half), { outcome: 'unavailable', reason: 'failed on the start: threshold' });
  const squat = async (at, ms) => {
    let i = 0, squatter, timer;
    const close = () => { clearTimeout(timer); squatter?.close(); squatter = null; };
    const open = () => { if (++i === at) { squatter = Deno.listen({ hostname: '127.0.0.1', port: ports.base }); if (ms) timer = setTimeout(close, ms); } };
    try { return await run(note, { ...quick, cmd: name => { open(); return options.cmd(name); } }); } finally { close(); }
  };
  passed(await squat(half + 1, 1000));
  for (const at of [1, half + 1]) assert.deepEqual(await squat(at, 0), { outcome: 'unavailable', reason: 'busy: threshold' });
  // The probe fails closed, before any run of the revision.
  let copies = 0;
  const setup = root => { if (++copies === half + 1) as('/bin/chmod', '000', `${root}/repo`); };
  assert.deepEqual(await run(note, { ...one, setup }), { outcome: 'exposed', exposed: ['probe'] });
  assert.deepEqual(await run(note, { ...one, totalMs: -1 }), { outcome: 'unavailable', reason: 'time' });
  console.log('kept runs: a failure counts when it repeats, and is an outage when the start shares it');

  for (const [files, more, reason] of [[{ [PRODUCT]: `// \u202e\n${CODE}` }, {}, 'hidden'], [{ '.gitattributes': `${PRODUCT} working-tree-encoding=UTF-16\n`, [PRODUCT]: `//\n${CODE}` }, {}, 'add'], [{ [CASES]: JSON.stringify({ ...cases, more: [] }) }, { limit: 2 }, 'cases'],
    ...['threshold\0x', '-A', '', 'x'.repeat(201)].map(name => [{ [CASES]: JSON.stringify({ ...cases, [name]: [] }) }, {}, 'cases'])]) {
    assert.deepEqual(await run(files, more), { outcome: 'refused', reason });
  }
  await assert.rejects(run({ [PRODUCT]: `//\n${CODE}` }, { defects: [{ ...defects[0], find: 'nowhere' }] }), /no single place/);
  await assert.rejects(run({ [PRODUCT]: `//\n${CODE}` }, { defects: [{ ...defects[0], same: ['5000 <= cents', 'cents > 6000'] }] }), /fails threshold on the start/);
  await assert.rejects(run({ [PRODUCT]: `//\n${CODE}` }, { defects: [{ ...defects[0], same: ['5000 <= cents'] }] }), /two harmless texts/);
  console.log('OK: recorded passes, catches, outages and refusals');
} finally {
  Deno.removeSync(tmp, { recursive: true });
}
