import { createHash } from 'node:crypto';
import { dirname, join } from 'node:path';
import { spawnSync } from 'node:child_process';
import { usageParse } from '../devflow/flow.js';
import example from './example.json' with { type: 'json' };

export const digest = value => createHash('sha256').update(JSON.stringify(value)).digest('hex');

export function isolationDigest() {
  const files = ['evolution/native.sh', 'evolution/native.sb'];
  if (!files.every(path => Deno.lstatSync(path).isFile)) return null;
  return digest(files.map(path => createHash('sha256').update(Deno.readFileSync(path)).digest('hex')));
}

export function validate(type, value) {
  const check = spawnSync('cue', ['vet', '-c', 'evolution/records.cue', '-d', `#${type}`, 'json:', '-'], {
    input: JSON.stringify(value), timeout: 10000,
  });
  if (check.status !== 0) throw new Error(`Invalid ${type}`);
}

function privateEntry(path, directory) {
  const stat = Deno.lstatSync(path);
  if (stat.uid !== Deno.uid() || (stat.mode & 0o777) !== (directory ? 0o700 : 0o600) ||
      (directory ? !stat.isDirectory : !stat.isFile || stat.nlink !== 1)) throw new Error('Unsafe store');
}

// Only a dedicated controller directory is accepted. Never follow a link or
// sweep arbitrary names. A reservation survives a crash and consumes a slot.
export function sweep(store, now) {
  if (Deno.realPathSync(store) !== store) throw new Error('Unsafe store');
  privateEntry(store, true);
  for (let dir = store; ; dir = dirname(dir)) {
    try { Deno.lstatSync(join(dir, '.git')); throw new Error('Store inside Git'); }
    catch (error) { if (!(error instanceof Deno.errors.NotFound)) throw error; }
    if (dir === dirname(dir)) break;
  }
  for (const { name } of Deno.readDirSync(store)) {
    const path = join(store, name);
    privateEntry(path, false);
    if (/^[0-9a-f]{64}\.expired$/.test(name)) continue;
    const match = /^(\d+)-([0-9a-f]{64})-\d+\.json$/.exec(name);
    if (!match) throw new Error('Unexpected store entry');
    if (Number(match[1]) <= now) {
      // Retire the plan before freeing any attempts, even across a clock rollback.
      const marker = join(store, `${match[2]}.expired`);
      try { Deno.writeTextFileSync(marker, '', { createNew: true, mode: 0o600 }); }
      catch (error) {
        if (!(error instanceof Deno.errors.AlreadyExists)) throw error;
        privateEntry(marker, false);
      }
      Deno.removeSync(path);
    }
  }
}

// The controller supplies the frozen approval and reads capacity at dispatch.
// Only trusted, staged calibration code runs here. There is no model endpoint.
export function dispatch(plan, { approval, capacity, store, trace }) {
  validate('Plan', plan);
  const e = plan.experiment;
  const hash = digest(plan);
  sweep(store, Date.now());
  const prefix = `${e.expiresMs}-${hash}-`;
  const names = Array.from(Deno.readDirSync(store), entry => entry.name);
  const count = names.filter(name => name.startsWith(prefix)).length;
  const arm = count % 2 ? 'candidate' : 'baseline';
  const prior = arm === 'candidate' && Deno.readTextFileSync(join(store, `${prefix}${count - 1}.json`));
  const incomplete = arm === 'candidate' && (!prior || JSON.parse(prior).verdict === 'inconclusive');
  const patch = arm === 'baseline' ? {} : example.repair;
  const verifier = Deno.readTextFileSync('evolution/calibrate.js');
  const { coverage, reading, available } = capacity() ?? {};
  const usage = usageParse(JSON.stringify(reading)).reading;
  const now = Date.now();
  const age = usage && now - Date.parse(usage.at);
  const deadline = Math.min(e.startsMs + e.runtimeMs, e.expiresMs);
  const payload = {
    approved: approval === hash && plan.fixture.app === 'shipping' && plan.fixture.tree === digest(example) &&
      plan.fixture.dependencies === digest(verifier) && e.tools === digest(Deno.version) && e.model === 'offline' &&
      e.baseline === digest({}) && e.candidate === digest(example.repair) &&
      e.editable.length === 1 && e.editable[0] === 'shipping.js',
    covered: coverage === 'subscription',
    capacity: available === true && !!usage && age >= 0 && age < e.freshnessMs &&
      now < Date.parse(usage.resets) && usage.used < 100 - e.reserve,
    budget: !names.includes(`${hash}.expired`) && !incomplete && count < e.attempts &&
      count < 2 * e.repetitions && now >= e.startsMs && now < deadline,
    isolated: Deno.build.os === 'darwin' && Deno.statSync('/usr/bin/sandbox-exec').isFile &&
      isolationDigest() === e.isolation,
  };
  const record = to => trace({ machine: 'experiment', key: 1, from: 'empty', to, at: 0, event: 'dispatch', payload });
  if (!Object.values(payload).every(Boolean)) { record('refused'); return null; }
  const path = join(store, `${prefix}${count}.json`);
  using file = Deno.openSync(path, { createNew: true, write: true, mode: 0o600 });
  record('admitted');
  const source = Deno.makeTempDirSync({ dir: '/private/tmp' });
  let status = { code: 127, success: false };
  let finished;
  try {
    const scratch = join(source, 'scratch');
    Deno.mkdirSync(scratch, { mode: 0o700 });
    Deno.writeTextFileSync(join(source, 'example.json'), JSON.stringify(example));
    Deno.writeTextFileSync(join(source, 'calibrate.js'), verifier);
    Deno.writeTextFileSync(join(source, 'check.js'), `
      import { trial } from './calibrate.js';
      import example from './example.json' with { type: 'json' };
      const result = trial(example.parent, ${JSON.stringify(patch)}, example.checks);
      if (result.verdict !== 'verified') Deno.exit(42);
    `);
    const remaining = deadline - Date.now();
    if (remaining > 0) {
      try {
        status = new Deno.Command('gtimeout', {
          args: ['-s', 'KILL', `${remaining / 1000}`, '/bin/sh', 'evolution/native.sh', source, scratch, 'check.js'],
          stdin: 'null', stdout: 'null', stderr: 'null',
        }).outputSync();
      } catch (error) {
        if (!(error instanceof Deno.errors.NotFound)) throw error;
      }
    }
    finished = Date.now();
  } finally { Deno.removeSync(source, { recursive: true }); }
  const gateExit = status.signal === 'SIGKILL' ? 137 : status.code;
  const timedOut = finished >= deadline;
  const result = {
    experiment: e.id, caseId: e.caseId, arm, repetition: Math.floor(count / 2) + 1,
    patch: e[arm], gateExit, tokens: 0, elapsedMs: finished - now,
    failure: timedOut ? 'timeout' : gateExit === 42 ? 'regression' : status.success ? 'none' : 'infrastructure',
    verdict: timedOut || gateExit === 42 ? 'failed' : status.success ? 'verified' : 'inconclusive',
  };
  validate('Result', result);
  if (Date.now() >= e.expiresMs) { sweep(store, Date.now()); return null; }
  const bytes = new TextEncoder().encode(JSON.stringify(result));
  if (file.writeSync(bytes) !== bytes.length) throw new Error('Incomplete result');
  return result;
}
