// One macOS owner per attempt. The outer Sayt run can outlive the controller,
// so use a private ownership ledger, without taking another scheduler slot.
import { digest, isolationDigest } from './experiment.js';
import example from './example.json' with { type: 'json' };

const [parent, budget, arm, tree, dependencies, isolation] = Deno.args;
const source = Deno.makeTempDirSync({ dir: '/private/tmp' });
async function run() {
  Deno.env.set('STACK_POOL', `${source}/owner`);
  const { ownRun, ownSys } = await import('../harness/files/tests/slot.ts');
  const sys = ownSys();
  const orphaned = () => sys.row(Deno.pid).ppid !== Number(parent);
  const verifier = Deno.readTextFileSync('evolution/calibrate.js');
  if (orphaned() || digest(example) !== tree || digest(verifier) !== dependencies ||
      isolationDigest() !== isolation) return 127;
  const patch = arm === 'baseline' ? {} : example.repair;
  const scratch = `${source}/scratch`;
  Deno.mkdirSync(scratch, { mode: 0o700 });
  Deno.writeTextFileSync(`${source}/example.json`, JSON.stringify(example));
  Deno.writeTextFileSync(`${source}/calibrate.js`, verifier);
  Deno.writeTextFileSync(`${source}/check.js`, `
    import { trial } from './calibrate.js';
    import example from './example.json' with { type: 'json' };
    const result = trial(example.parent, ${JSON.stringify(patch)}, example.checks);
    if (result.verdict !== 'verified') Deno.exit(42);
  `);
  const remaining = Number(budget) - performance.now();
  if (!(remaining > 0)) return 124;
  const control = {};
  const watch = setInterval(() => {
    if (orphaned()) control.stop?.(130);
    else if (performance.now() >= Number(budget)) control.stop?.(124);
  }, 50);
  try {
    const result = await ownRun(['gtimeout', '-s', 'KILL', `${remaining / 1000}`, '/bin/sh',
      'evolution/native.sh', source, scratch, 'check.js'], {
      sys, control, pgroup: true, grace: 100, termMs: 100, what: 'Evolution attempt',
    });
    if (!result.owned || result.failed.length || result.leftovers.length) return 127;
    return result.code;
  } finally { clearInterval(watch); }
}

let code;
try { code = await run(); }
finally { Deno.removeSync(source, { recursive: true }); }
Deno.exit(code);
