// The fake node's kubectl for tests/unit/dapr.js (run as `k3s kubectl ...` under the fake node's root, through the fake ssh): what
// node/host/dapr.nu reads and writes in dapr-system, kept in $FAKE_DIR/state.json between calls, every call logged to
// $FAKE_DIR/calls.jsonl with what it was sent. It models the field ownership of `.spec.replicas` that a server-side apply as
// `kubectl` meets: a workload's count is owned by `kubectl/Apply` (what dapr.nu writes) or by another manager (`kubectl scale` is
// `kubectl/Update`), and an apply or a server-side diff that sets another count than one another manager owns is a conflict, as
// the API server's. Nothing here touches a node.

const dir = Deno.env.get('FAKE_DIR');
const file = `${dir}/state.json`;
const state = JSON.parse(Deno.readTextFileSync(file));
const args = Deno.args[0] === 'kubectl' ? Deno.args.slice(1) : Deno.args;
const line = args.join(' ');
const NS = 'dapr-system';
const MANAGER = 'kubectl/Apply';

const readStdin = () => new Response(Deno.stdin.readable).text();
const log = (entry) => Deno.writeTextFileSync(`${dir}/calls.jsonl`, JSON.stringify(entry) + '\n', { append: true });
const save = () => Deno.writeTextFileSync(file, JSON.stringify(state, null, 1));
const fail = (msg, code = 1) => { console.error(msg); Deno.exit(code); };
const peers = (n) => Array.from({ length: n }, (_, i) => `dapr-placement-server-${i}=dapr-placement-server-${i}.dapr-placement-server:8201`).join(',');
const peersIn = (o) => {
  const a = o.spec?.template?.spec?.containers?.[0]?.args ?? [];
  const i = a.indexOf('--initial-cluster');
  return i < 0 ? null : a[i + 1].split(',').length;
};

const liveObject = (key) => {
  const w = state.workloads[key];
  const [kind, name] = key.split('/');
  const o = { kind, metadata: { name, namespace: NS, labels: { 'app.kubernetes.io/version': state.versions?.[key] ?? '1.16.21' } }, spec: { replicas: w.replicas } };
  if (w.peers != null) o.spec.template = { spec: { containers: [{ name: 'dapr-placement-server', args: ['--id', '$(PLACEMENT_ID)', '--initial-cluster', peers(w.peers)] }] } };
  return o;
};

// What an apply of these objects would change, and the conflicts it meets.
const changes = (items) => {
  const diffs = [];
  const conflicts = [];
  for (const o of items) {
    const key = `${o.kind}/${o.metadata.name}`;
    const w = state.workloads[key];
    if (!w) continue;
    const want = o.spec?.replicas;
    if (want !== undefined && want !== w.replicas) {
      if (w.owner !== MANAGER) conflicts.push(`conflict with "${w.owner.split('/')[0]}" using apps/v1 (${w.owner.split('/')[1]}): .spec.replicas of ${key}`);
      diffs.push(`${key}: replicas ${w.replicas} -> ${want}`);
    }
    const p = peersIn(o);
    if (p != null && w.peers != null && p !== w.peers) diffs.push(`${key}: peers ${w.peers} -> ${p}`);
  }
  return { diffs, conflicts };
};

const managerOk = () => args.includes('--server-side') && args.includes('--field-manager=kubectl');

if (line.startsWith('get secret dapr-trust-bundle')) {
  log({ call: line });
  if (state.bundle == null) fail('Error from server (NotFound): secrets "dapr-trust-bundle" not found');
  console.log(state.bundle.join('\n'));
} else if (line.startsWith('get deployment/') || line.startsWith('get statefulset/')) {
  log({ call: line });
  const keys = args[1].includes('/') ? args.slice(1).filter((a) => a.includes('/') && !a.startsWith('-')) : [];
  const items = keys.map((k) => {
    const [r, name] = k.split('/');
    const key = `${r === 'deployment' ? 'Deployment' : 'StatefulSet'}/${name}`;
    return state.workloads[key] ? liveObject(key) : null;
  });
  if (items.includes(null)) fail('Error from server (NotFound): not found');
  console.log(JSON.stringify({ items }));
} else if (line.startsWith('get persistentvolumeclaims')) {
  log({ call: line });
  console.log(JSON.stringify({ items: [...state.claims, ...(state.otherClaims ?? [])].map((name) => ({ metadata: { name } })) }));
} else if (line.startsWith('get poddisruptionbudgets')) {
  log({ call: line });
  const names = args.slice(2).filter((a) => !a.startsWith('-') && a !== NS);
  console.log(JSON.stringify({ items: names.filter((n) => state.pdbs[n]).map((n) => ({ kind: 'PodDisruptionBudget', metadata: { name: n, uid: state.pdbs[n].uid, resourceVersion: state.pdbs[n].rv } })) }));
} else if (line.startsWith('diff ')) {
  const body = JSON.parse(await readStdin());
  log({ call: line, body });
  if (!managerOk()) fail('the fake answers only a server-side diff as kubectl', 2);
  const { diffs, conflicts } = changes(body.items);
  if (conflicts.length) fail(`Error from server (Conflict): Apply failed with ${conflicts.length} conflict: ${conflicts.join('; ')}`, 2);
  if (diffs.length) { console.log(diffs.join('\n')); Deno.exit(1); }
} else if (line.startsWith('apply ')) {
  const body = JSON.parse(await readStdin());
  log({ call: line, body });
  if (!managerOk()) fail('the fake answers only a server-side apply as kubectl', 2);
  const { conflicts } = changes(body.items);
  if (conflicts.length) fail(`error: Apply failed with ${conflicts.length} conflict: ${conflicts.join('; ')}`);
  for (const o of body.items) {
    const w = state.workloads[`${o.kind}/${o.metadata.name}`];
    if (!w) continue;
    // The count is written; its owner is not moved: a manager that set the same value keeps owning it beside this one, as the API server's.
    if (o.spec?.replicas !== undefined) w.replicas = o.spec.replicas;
    const p = peersIn(o);
    if (p != null && w.peers != null) w.peers = p;
  }
  save();
  console.log(body.items.map((o) => `${o.kind.toLowerCase()}/${o.metadata.name} serverside-applied`).join('\n'));
} else if (line.startsWith('rollout status') || line.startsWith('wait --for=delete')) {
  log({ call: line });
  console.log('done');
} else if (line.startsWith('delete --raw')) {
  const body = JSON.parse(await readStdin());
  log({ call: line, body });
  const name = args[2].split('/').pop();
  const b = state.pdbs[name];
  if (!b) fail(`Error from server (NotFound): poddisruptionbudgets "${name}" not found`);
  if (body.preconditions?.uid !== b.uid || body.preconditions?.resourceVersion !== b.rv) fail('Error from server (Conflict): Precondition failed');
  if (!(body.dryRun ?? []).includes('All')) { delete state.pdbs[name]; save(); }
} else {
  log({ call: line });
  fail(`the fake kubectl does not answer: ${line}`, 2);
}
