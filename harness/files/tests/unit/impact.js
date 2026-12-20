// The baseline is a fresh full run in a separate local checkout. Never fetch
// .task records from another machine or use this plan to filter a forced run.
import { relative, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { called, holds, imports, needed, sha } from './select.js';
import { impact, compare } from '../impact.js';

function green(root, suite) {
  if (!/^[a-z][a-z0-9_]*$/.test(suite)) return null;
  const dir = `${root}/.task/unit/${suite}`;
  try {
    const files = [...Deno.readDirSync(dir)].filter(f => f.isFile && /^[a-f0-9]{64}\.json$/.test(f.name));
    if (files.length !== 1) return null;
    const r = JSON.parse(Deno.readTextFileSync(`${dir}/${files[0].name}`));
    if (!holds(r, r.lines) || !r.lines.includes(`suite ${suite}`) || r.observed.open || r.observed.cmd.length) return null;
    return r;
  } catch { return null; }
}

// Read each module once for the batch, including the transitive dependencies
// of every namespace a suite uses. Resolve paths from local deno info only.
function modules(root) {
  const result = new Deno.Command(Deno.execPath(), {
    args: ['info', '--json', 'tests/unit/registry.js'], cwd: root, stderr: 'null',
  }).outputSync();
  if (!result.success) throw new Error('cannot resolve registry');
  const info = JSON.parse(new TextDecoder().decode(result.stdout));
  const registry = info.roots[0];
  const nodes = Object.create(null);
  const name = url => url.startsWith('file:') ? relative(root, fileURLToPath(url)) : url;
  const target = d => info.redirects?.[d.code.specifier] ?? d.code.specifier;
  let deps;
  for (const m of info.modules) {
    const id = name(m.specifier);
    const links = (m.dependencies ?? []).filter(d => d.code?.specifier);
    if (m.specifier === registry) deps = links;
    const unresolved = m.error || m.dependencies?.some(d => d.code?.error);
    const hash = unresolved ? null : id.startsWith('node:') ? Deno.version.deno : m.local ? sha(Deno.readFileSync(m.local)) : null;
    nodes[`module ${id}`] = { hash, inputs: links.map(d => `module ${name(target(d))}`).sort() };
  }
  const found = imports(Deno.readTextFileSync(new URL(registry)));
  // The registry's own bytes always matter. Only its entry edges vary by suite.
  nodes['registry source'] = { hash: nodes[`module ${name(registry)}`].hash };
  return { nodes, roots(cases) {
    const keep = needed(deps.map(d => d.specifier), found, called(cases));
    return deps.filter(d => keep.includes(d.specifier)).map(d => `module ${name(target(d))}`).sort();
  } };
}

function snapshot(root, exported, suites) {
  const { nodes, roots } = modules(root);
  const groups = new Map(suites.map(s => [s, []]));
  for (const pair of Object.entries(exported.c)) groups.get(pair[1].suite)?.push(pair);
  const files = ['tests/unit.ts', 'tests/unit/select.js', 'tests/unit/schema.cue', '.mise.toml', 'mise.lock', 'deno.json', 'deno.jsonc', 'deno.lock', 'package.json'];
  for (const p of files) {
    try { nodes[p] = { hash: sha(Deno.readFileSync(`${root}/${p}`)) }; }
    catch (e) { if (!(e instanceof Deno.errors.NotFound)) throw e; nodes[p] = { hash: 'absent' }; }
  }
  const sources = [...Deno.readDirSync(`${root}/tests/unit`)].filter(f => f.name.endsWith('.cue')).map(f => {
    const p = `tests/unit/${f.name}`;
    nodes[p] = { hash: sha(Deno.readFileSync(`${root}/${p}`)) };
    return p;
  }).sort();
  nodes['cue package'] = { inputs: sources, hash: 'package' };
  for (const [suite, pairs] of groups) {
    if (!pairs.length) continue;
    nodes[`cases ${suite}`] = { hash: sha(JSON.stringify(pairs)), inputs: ['cue package'], output: true };
    nodes[suite] = { hash: String(exported.j[suite] ?? 1), inputs: [
      ...files, 'registry source', `cases ${suite}`, ...roots(pairs.map(([, c]) => c)),
    ] };
  }
  return nodes;
}

const budget = () => Deno.env.get('PRONTO_CUE_MEM_FILE') ?? `${Deno.env.get('HOME')}/.config/pronto/cue-mem-gb`;

function observed(root, kind, path) {
  if (kind === 'env') return sha(Deno.env.get(path) ?? '');
  if (kind === 'tree') return null; // subprocess input
  try {
    const file = kind === 'budget' ? budget() : resolve(root, path);
    const st = Deno.lstatSync(file);
    if (st.isSymlink) return null;
    if (kind === 'stat') return st.isDirectory ? 'dir' : st.isFile ? 'file' : 'other';
    if (kind === 'dir') return sha([...Deno.readDirSync(file)].map(e => e.name + (e.isDirectory ? '/' : '')).sort().join('\n'));
    return st.isDirectory ? 'dir' : sha(Deno.readFileSync(file));
  } catch (e) { return e instanceof Deno.errors.NotFound ? 'absent' : null; }
}

// Only replay names observed locally. Keep the dynamic read edge even when
// the same path is also an input to a generator with an unchanged export.
function reads(root, record) {
  const inputs = new Map();
  for (const kind of ['read', 'stat', 'dir', 'tree', 'env']) {
    for (const [p, value] of Object.entries(record.observed[kind])) {
      if (kind === 'read' && p === budget()) {
        inputs.set('budget file', { kind: 'budget', path: '', value });
        continue;
      }
      const path = kind === 'env' ? p : relative(root, p);
      if (kind !== 'env' && path.split('/')[0] === '..') return null;
      inputs.set(`${kind} ${path}`, { kind, path, value });
    }
  }
  return inputs;
}

export function unitPlan(base, head, previous, current, suites) {
  const before = snapshot(base, previous, suites), now = snapshot(head, current, suites);
  const force = [], traces = Object.create(null);
  for (const s of suites) {
    const record = green(base, s);
    const inputs = record && reads(base, record);
    if (!inputs || !before[s] || !now[s] || Deno.env.get('UNIT_LOCK') ||
        !record.lines.includes(`jobs ${before[s].hash}`) ||
        !record.lines.includes(`env CUE ${sha(Deno.env.get('CUE') ?? '')}`) ||
        !record.lines.includes(`env CUE_BUDGET_REAL ${sha(Deno.env.get('CUE_BUDGET_REAL') ?? '')}`) ||
        record.lines.some(line => /^(module|file) /.test(line) && !line.startsWith('module node:') && !matches(before, line)) ||
        !record.lines.includes(`cases ${before[`cases ${s}`].hash}`) ||
        !record.lines.includes(`deno ${Deno.version.deno}`) ||
        !record.lines.includes(`args ${JSON.stringify([s])}`)) { force.push(s); continue; }
    traces[s] = sha(JSON.stringify([...inputs].sort()));
    for (const [id, { kind, path, value }] of inputs) {
      if (before[id] && before[id].hash !== value) before[id].hash = null;
      else before[id] = { hash: value };
      now[id] ??= { hash: observed(head, kind, path) };
      before[s].inputs.push(id);
      now[s].inputs.push(id);
    }
  }
  const plan = impact(before, now, suites, force);
  return { ...plan, traces };
}

function matches(nodes, line) {
  const end = line.lastIndexOf(' ');
  const id = line.slice(line.startsWith('file ') ? 5 : 0, end);
  return nodes[id]?.hash === line.slice(end + 1);
}

export function verify(root, plan, outcomes) {
  const results = { ...outcomes };
  for (const s of plan.skip) {
    if (results[s] !== 'pass') continue;
    const r = green(root, s);
    const inputs = r && reads(root, r);
    if (!inputs || sha(JSON.stringify([...inputs].sort())) !== plan.traces[s]) results[s] = 'changed';
  }
  return compare(plan, results);
}
