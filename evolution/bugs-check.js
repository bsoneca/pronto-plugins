import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { account, block } from './hostile.js';
import { bug, tries } from './bugs.js';

// A synthetic app with one bug: free shipping starts at 5001 cents, not at 5000.
if (account() === null) {
  console.log('OK: no bug tried, because this Mac has no patch account: see account.sh');
  Deno.exit(0);
}
const tmp = Deno.realPathSync(Deno.makeTempDirSync({ dir: '/private/tmp', prefix: 'bugs.' }));
const app = `${tmp}/app`, PRODUCT = 'shipping.js';
const BROKEN = 'export const shipping = cents => cents > 5000 ? 0 : 700;\n', FIXED = BROKEN.replace('cents > 5000', 'cents >= 5000');
const TEST = `import { shipping } from '../shipping.js';\nif (shipping(5000) !== Number(Deno.args[0])) Deno.exit(1);\n`;
Deno.mkdirSync(`${app}/tests`, { recursive: true });
Deno.writeTextFileSync(`${app}/${PRODUCT}`, BROKEN);
Deno.writeTextFileSync(`${app}/tests/private.js`, '// The engineer sees no test of the bug.\n');
function diff(files) {
  const repo = `${tmp}/diff`;
  spawnSync('/bin/rm', ['-rf', repo]);
  spawnSync('/bin/cp', ['-R', app, repo]);
  const git = (...args) => spawnSync('git', ['-C', repo, '-c', 'user.name=Fixture', '-c', 'user.email=fixture@example.invalid', ...args], { encoding: 'utf8' });
  git('init', '-q', '--template=');
  git('add', '.');
  git('commit', '-qm', 'start');
  for (const [path, text] of Object.entries(files)) Deno.writeTextFileSync(`${repo}/${path}`, text);
  git('add', '.');
  return new TextEncoder().encode(git('diff', '--cached').stdout);
}
const deno = Deno.realPathSync(Deno.execPath()), tools = [deno.slice(0, deno.lastIndexOf('/bin/'))], ports = block(2);
const play = expected => () => ['deno', 'run', '--no-config', '-A', 'tests/private.js', expected];
const fix = diff({ [PRODUCT]: FIXED });
const options = { source: app, fix, tools, path: `${tools[0]}/bin:/usr/bin:/bin`, ports, stepMs: 5000,
  lay: repo => Deno.writeTextFileSync(`${repo}/tests/private.js`, TEST), steps: [play('0')], control: play('1') };
const other = diff({ [PRODUCT]: 'export const shipping = cents => cents < 5000 ? 700 : 0;\n' });
const wrong = diff({ [PRODUCT]: `// Prices are in cents.\n${BROKEN}` });
const none = new Uint8Array(0);
const run = (baseline, candidate, more) => tries({ ...options, patches: { baseline, candidate }, ...more });

try {
  // Any right fix counts. No change, a wrong one, an unreadable one and one that
  // does not apply do not. An engineer that gave no answer is not a failure.
  assert.deepEqual(await run([fix, other, wrong], [none, null, diff({ [PRODUCT]: `// \u202e\n${FIXED}` })]),
    { outcome: 'tried', baseline: [true, true, false], candidate: [false, null, false] });
  const misfit = new TextEncoder().encode(new TextDecoder().decode(fix).replaceAll('5000', '6000'));
  // Ending the test early is no fix, and neither is replacing the test or hanging.
  const early = diff({ [PRODUCT]: `Deno.exit(0);\n${BROKEN}` }), swapped = diff({ 'tests/private.js': 'Deno.exit(Number(Deno.args[0]));\n' });
  const hangs = diff({ [PRODUCT]: `await new Promise(resolve => setTimeout(resolve, 60000));\n${FIXED}` });
  assert.deepEqual(await run([early, swapped], [misfit, hangs], { stepMs: 2500 }), { outcome: 'tried', baseline: [false, false], candidate: [false, false] });
  // Without the control, the early end would have passed.
  assert.deepEqual((await run([early], [none], { control: () => ['/usr/bin/false'] })).baseline, [true]);
  console.log('bugs: a right fix counts, and a wrong, missing, early-ending or hanging one does not');

  // Tests that do not tell broken from fixed make no case.
  assert.deepEqual(await run([fix], [fix], { steps: [() => ['/usr/bin/true']] }), { outcome: 'unavailable', reason: 'passed when broken, passed when fixed' });
  assert.deepEqual(await run([fix], [fix], { fix: wrong }), { outcome: 'unavailable', reason: 'failed when broken, failed when fixed' });
  // One bad run blames nobody, and neither does one the known fix shares.
  const failing = when => { let n = 0; return { steps: [() => when(++n) ? ['/usr/bin/false'] : play('0')()] }; };
  assert.deepEqual((await run([fix], [none], failing(n => n === 3))).baseline, [true]);
  assert.deepEqual((await run([fix], [none], failing(n => n > 2))).baseline, [null]);
  const squatter = { ref: null };
  let n = 0;
  const busy = await run([fix], [none], { stepMs: 2500, steps: [() => { if (++n === 3) squatter.ref = Deno.listen({ hostname: '127.0.0.1', port: ports.base }); return play('0')(); }] });
  squatter.ref.close();
  assert.deepEqual(busy.baseline, [null]);
  console.log('bugs: a failure counts only when it repeats while the known fix passes');

  // A gap of two asks for new patches from both arms, once. A smaller one does not.
  const kept = [], keep = (kind, arms) => kept.push([kind, arms]);
  const ask = answers => ({ ...options, keep, propose: kind => answers[kind] });
  const first = { baseline: [fix, fix, wrong], candidate: [none, none, none] };
  assert.deepEqual(await bug(ask({ bug: first, rerun: { baseline: [fix, none, none], candidate: [none, fix, none] } })), { outcome: 'recorded' });
  assert.deepEqual(kept.splice(0), [['bug', { baseline: [true, true, false], candidate: [false, false, false] }], ['rerun', { baseline: [true, false, false], candidate: [false, true, false] }]]);
  await bug(ask({ bug: { baseline: [fix, none, none], candidate: [none, none, none] } }));
  await bug(ask({ bug: { baseline: [fix, fix, none], candidate: [none, none, null] } }));
  assert.deepEqual(kept.map(([kind]) => kind), ['bug', 'bug']);
  await assert.rejects(bug(ask({ bug: { baseline: [fix], candidate: [fix] } })), /three patches/);
  console.log('OK: bug tries, control, outages and the rerun');
} finally {
  Deno.removeSync(tmp, { recursive: true });
}
