import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { account, as, block } from './hostile.js';
import { bug, tries } from './bugs.js';

// A synthetic app with one bug: free shipping starts at 5001 cents, not at 5000.
if (account() === null) {
  console.log('OK: no bug tried, because this Mac has no patch account: see account.sh');
  Deno.exit(0);
}
const tmp = Deno.realPathSync(Deno.makeTempDirSync({ dir: '/private/tmp', prefix: 'bugs.' }));
const app = `${tmp}/app`, PRODUCT = 'shipping.js', PRIVATE = 'tests/private.js';
const BROKEN = 'export const shipping = cents => cents > 5000 ? 0 : 700;\n', FIXED = BROKEN.replace('cents > 5000', 'cents >= 5000');
Deno.mkdirSync(`${app}/tests`, { recursive: true });
Deno.writeTextFileSync(`${app}/${PRODUCT}`, BROKEN);
Deno.writeTextFileSync(`${app}/${PRIVATE}`, '// The engineer sees no test of the bug.\n');
const file = (name, text) => { Deno.writeTextFileSync(`${tmp}/${name}`, text); return `${tmp}/${name}`; };
// A patch as git writes it: these files changed, and with null removed.
function diff(files) {
  const repo = `${tmp}/diff`;
  spawnSync('/bin/rm', ['-rf', repo]);
  spawnSync('/bin/cp', ['-R', app, repo]);
  const git = (...args) => spawnSync('git', ['-C', repo, '-c', 'user.name=Fixture', '-c', 'user.email=fixture@example.invalid', ...args], { encoding: 'utf8' });
  git('init', '-q', '--template=');
  git('add', '.');
  git('commit', '-qm', 'start');
  for (const [path, text] of Object.entries(files)) text === null ? Deno.removeSync(`${repo}/${path}`, { recursive: true }) : (Deno.mkdirSync(`${repo}/${path}`.replace(/\/[^/]*$/, ''), { recursive: true }), Deno.writeTextFileSync(`${repo}/${path}`, text));
  // A patch may hold attributes that stop git from adding a file.
  git('-c', 'core.attributesFile=/dev/null', 'add', '--intent-to-add', '-A', '.');
  return new TextEncoder().encode(git('diff', '--no-renames', 'HEAD').stdout);
}
const deno = Deno.realPathSync(Deno.execPath()), tools = [deno.slice(0, deno.lastIndexOf('/bin/'))], ports = block(2);
const play = (...args) => () => ['deno', 'run', '--no-config', '-A', PRIVATE, ...args];
const fix = diff({ [PRODUCT]: FIXED });
const options = { source: app, fix, tools, path: `${tools[0]}/bin:/usr/bin:/bin`, ports, runMs: 8000, restMs: 10, tests: [play()],
  lay: { [PRIVATE]: file('private.js', `import { shipping } from '../shipping.js';\nif (shipping(5000) !== Number(Deno.readTextFileSync('tests/expected'))) Deno.exit(1);\n`), 'tests/expected': file('right', '0') },
  wrong: { 'tests/expected': file('wrong', '1') } };
const OTHER = 'export const shipping = cents => cents < 5000 ? 700 : 0;\n', EARLY = `Deno.exit(0);\n${BROKEN}`;
const other = diff({ [PRODUCT]: OTHER }), early = diff({ [PRODUCT]: EARLY });
const wrong = diff({ [PRODUCT]: `// Prices are in cents.\n${BROKEN}` });
const none = new Uint8Array(0);
const run = (baseline, candidate, more) => tries({ ...options, patches: { baseline, candidate }, ...more });
// What a copy holds: which program, and whether it is the control.
const holds = root => ({ product: as('/bin/cat', `${root}/repo/${PRODUCT}`).stdout, control: as('/bin/cat', `${root}/repo/tests/expected`).stdout === '1' });
// `act` sees each copy with the number of copies like it so far. A command it
// returns replaces the test.
const orders = [];
function watched(act) {
  const count = {}, fixed = [];
  return { tests: [root => {
    assert.equal(as('/bin/ls', root.slice(0, root.lastIndexOf('/'))).stdout.split('\n').filter(name => name.startsWith('run.')).length, 1, 'An earlier copy is still there');
    const { product, control } = holds(root), kind = `${control}${product}`;
    count[kind] = (count[kind] ?? 0) + 1;
    if (product === FIXED && fixed.push(control) === 2) orders.push(fixed[0]);
    return act({ product, control, n: count[kind] }) ?? play()();
  }] };
}
const FAIL = ['/usr/bin/false'], PASS = ['/usr/bin/true'];

try {
  // Any right fix counts. No change, a wrong one, an unreadable one and one that
  // does not apply do not. An engineer that gave no answer is not a failure.
  assert.deepEqual(await run([fix, other, wrong], [none, null, diff({ [PRODUCT]: `// \u202e\n${FIXED}` })]),
    { outcome: 'tried', baseline: [true, true, false], candidate: [false, null, false] });
  const misfit = new TextEncoder().encode(new TextDecoder().decode(fix).replaceAll('5000', '6000'));
  // Ending the test early is no fix, and neither is replacing the test or hanging.
  const swapped = diff({ [PRIVATE]: `Deno.exit(Number(Deno.readTextFileSync('tests/expected')));\n` });
  const hangs = diff({ [PRODUCT]: `await new Promise(resolve => setTimeout(resolve, 60000));\n${FIXED}` });
  assert.deepEqual(await run([early, swapped], [misfit, hangs], { runMs: 2500 }), { outcome: 'tried', baseline: [false, false], candidate: [false, false] });
  // With a control that always fails, the early end would have passed.
  const useless = { [PRIVATE]: file('exit.js', 'Deno.exit(1);\n') };
  assert.deepEqual((await run([early], [none], { wrong: useless })).baseline, [true]);
  // Every test needs its control, not only the first.
  const late = diff({ [PRODUCT]: `if (Deno.args[0] === 'second') Deno.exit(0);\n${FIXED}` });
  assert.deepEqual((await run([late], [other], { tests: [play('first'), play('second')] })), { outcome: 'tried', baseline: [false], candidate: [true] });
  console.log('bugs: a right fix counts, and a wrong, missing, early-ending or hanging one does not');

  // A patch that is in the way of the private tests spoils only its own try.
  const encoded = path => ({ '.gitattributes': `${path} working-tree-encoding=UTF-16\n`, [PRODUCT]: FIXED });
  const folder = diff({ tests: null, [PRODUCT]: FIXED }), text = new TextDecoder().decode(folder);
  const blocked = new TextEncoder().encode(`${text}diff --git a/tests b/tests\nnew file mode 100644\nindex 0000000..587be6b\n--- /dev/null\n+++ b/tests\n@@ -0,0 +1 @@\n+x\n`);
  const nested = diff({ [PRIVATE]: null, [`${PRIVATE}/x.js`]: '//\n', [PRODUCT]: FIXED });
  assert.match(new TextDecoder().decode(nested), /private\.js\/x\.js/);
  assert.deepEqual(await run([diff(encoded('*.js')), diff(encoded('tests/expected')), other], [folder, blocked, nested]),
    { outcome: 'tried', baseline: [false, false, true], candidate: [true, true, true] });
  console.log('bugs: a patch in the way of the private tests spoils only its own try');

  // Tests that do not tell broken from fixed, twice, make no case.
  assert.deepEqual(await run([fix], [fix], { tests: [root => holds(root).control ? FAIL : PASS] }), { outcome: 'unavailable', reason: 'passed when broken, passed when fixed' });
  assert.deepEqual(await run([fix], [fix], { fix: wrong }), { outcome: 'unavailable', reason: 'failed when broken, failed when fixed' });
  assert.deepEqual(await run([fix], [fix], { build: [() => FAIL] }), { outcome: 'unavailable', reason: 'failed when broken, failed when fixed' });
  assert.deepEqual(await run([fix], [fix], watched(({ product, control, n }) => product === BROKEN && !control && n > 1 ? PASS : null)), { outcome: 'unavailable', reason: 'passed when broken, passed when fixed' });
  assert.deepEqual(await run([fix], [fix], { totalMs: -1 }), { outcome: 'unavailable', reason: 'time' });
  // One bad run blames nobody, and one lucky run is no fix.
  const only = (text, control, when) => watched(copy => copy.product === text && copy.control === control && when(copy.n) ? FAIL : null);
  assert.deepEqual((await run([other], [none], only(OTHER, false, n => n === 1))).baseline, [true]);
  assert.deepEqual((await run([other], [none], only(OTHER, false, n => n !== 2))).baseline, [false]);
  assert.deepEqual((await run([other], [none], only(OTHER, false, n => n % 2 === 0))).baseline, [false]);
  assert.deepEqual((await run([early], [none], only(EARLY, true, n => n === 1))).baseline, [false]);
  // A control that hangs has not failed.
  const stuck = watched(({ product, control }) => product === OTHER && control ? ['/bin/sleep', '60'] : null);
  assert.deepEqual((await run([other], [none], { ...stuck, runMs: 2500 })).baseline, [false]);
  // A failure the known fix shares blames nobody, unless that fix then passes.
  const shared = last => watched(({ product, control, n }) => !control && (product === OTHER || product === FIXED && n > 2 && n <= last) ? FAIL : null);
  assert.deepEqual((await run([other], [none], shared(Infinity))).baseline, [null]);
  assert.deepEqual((await run([other], [none], shared(4))).baseline, [false]);
  // The Mac's own trouble is waited out for a while.
  for (const [ms, expected] of [[1000, true], [0, null]]) {
    let squatter;
    const busy = await run([other], [none], { ...watched(({ product }) => {
      if (product !== OTHER || squatter) return;
      squatter = Deno.listen({ hostname: '127.0.0.1', port: ports.base });
      if (ms) setTimeout(() => squatter.close(), ms);
    }), runMs: 2500 });
    if (!ms) squatter.close();
    assert.deepEqual(busy.baseline, [expected]);
  }
  // A probe that cannot look is tried again, and one that finds a way out stops all.
  let blind = 0;
  const setup = root => { if (holds(root).product === OTHER && !blind++) as('/bin/chmod', '000', `${root}/repo`); };
  assert.deepEqual((await run([other], [none], { setup })).baseline, [true]);
  const leaky = root => as('/bin/sh', '-c', `echo 'console.log(JSON.stringify(["launchd"]))' > "$1"`, 'leak', `${root.slice(0, root.lastIndexOf('/'))}/own/hostile-probe.js`);
  assert.deepEqual(await run([other], [none], { setup: leaky }), { outcome: 'exposed', reason: 'launchd' });
  for (let i = 0; i < 22 && new Set(orders).size < 2; i++) await run([], [], watched(() => null));
  assert.equal(new Set(orders).size, 2, `The control always came at the same place in ${orders.length} runs`);
  console.log('bugs: a result counts only when it repeats, and a failure only while the known fix passes');

  // A gap of two asks for new patches from both arms, once, after the first result
  // is kept. A smaller one does not.
  const log = [], keep = (kind, arms) => log.push([kind, arms]);
  const ask = answers => ({ ...options, keep, propose: kind => { log.push(kind); return answers[kind]; } });
  const first = { baseline: [fix, fix, wrong], candidate: [none, none, none] }, kept = { baseline: [true, true, false], candidate: [false, false, false] };
  const rerun = { baseline: [fix, none, none], candidate: [none, fix, none] }, again = ['rerun', { baseline: [true, false, false], candidate: [false, true, false] }];
  assert.deepEqual(await bug(ask({ bug: first, rerun })), { outcome: 'recorded' });
  assert.deepEqual(log.splice(0), ['bug', ['bug', kept], 'rerun', again]);
  // A call that stopped between the two goes on from the first result.
  assert.deepEqual(await bug({ ...ask({ rerun }), recorded: kept }), { outcome: 'recorded' });
  assert.deepEqual(log.splice(0), ['rerun', again]);
  await bug(ask({ bug: { baseline: [fix, none, none], candidate: [none, none, none] } }));
  assert.deepEqual(log.splice(0).length, 2);
  // A result with a null is not final, so nothing keeps it.
  assert.deepEqual(await bug(ask({ bug: { baseline: [fix, fix, none], candidate: [none, none, null] } })), { outcome: 'unfinished', kind: 'bug', baseline: [true, true, false], candidate: [false, false, null] });
  assert.deepEqual(log, ['bug']);
  await assert.rejects(bug(ask({ bug: { baseline: [fix], candidate: [fix] } })), /three patches/);
  console.log('OK: bug tries, control, outages and the rerun');
} finally {
  Deno.removeSync(tmp, { recursive: true });
}
