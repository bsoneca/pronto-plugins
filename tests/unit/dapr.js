// node/host/dapr.nu (tests/unit/dapr.cue) run in nu: its `render` on #Dapr values, the vetting and the vendored chart included, and its
// `apply` on a fake node: ssh runs the remote command here, sudo is stood in, and the node's kubectl (k3s under --root) is
// dapr_kubectl.js, which keeps dapr-system's state (the trust bundle's keys, the five workloads with their sizes, placement's peers,
// who owns each replica count, the HA budgets and the raft-log claims) between the commands of one session. Nothing here touches a node.

const here = new URL('../../', import.meta.url).pathname;
const dec = new TextDecoder();
const INPUTS = ['node/host/dapr.nu', 'node/host/host.nu', 'node/host/schema/host.cue', 'node/host/dapr/dapr.cue', 'node/host/dapr/1.16.21.cue', 'node/host/dapr-vendor.nu', 'tests/unit/dapr_kubectl.js'];

const shim = (path, body) => { Deno.writeTextFileSync(path, `#!/usr/bin/env bash\n${body}\n`); Deno.chmodSync(path, 0o755); };

const nu = async (args, env = {}) => {
  // nu and cue read these themselves, which the runner cannot see: reading them here makes them the suite's inputs.
  for (const f of INPUTS) Deno.readFileSync(`${here}${f}`);
  const r = await new Deno.Command(`${here}saytw`, {
    args: ['--script', 'tools.nu', 'nu', ...args], cwd: here, stdout: 'piped', stderr: 'piped', env,
  }).output();
  // saytw echoes the command it runs on stderr: that line is not the script's.
  const err = dec.decode(r.stderr).split('\n').filter((l) => !/^\S*\/mise( tool-stub| exec)? /.test(l)).join('\n');
  return { code: r.code, out: dec.decode(r.stdout), err };
};

const withHost = async (values, fn) => {
  const dir = Deno.makeTempDirSync({ prefix: 'dapr-' });
  try {
    Deno.writeTextFileSync(`${dir}/host.json`, JSON.stringify({ dapr: values }));
    return await fn(dir, `${dir}/host.json`);
  } finally { Deno.removeSync(dir, { recursive: true }); }
};

/** `dapr.nu render` on values: {code, objects (the List's items, by Kind/name), kinds, caBundle, err}. */
export const render = ({ values }) => withHost(values, async (_dir, hostJson) => {
  const r = await nu([`${here}node/host/dapr.nu`, 'render', hostJson]);
  const objects = r.code === 0 ? Object.fromEntries(JSON.parse(r.out).items.map((o) => [`${o.kind}/${o.metadata.name}`, o])) : null;
  // The kinds rendered, once each, sorted, and whether any webhook carries a caBundle: what the cases look for by pattern.
  const kinds = objects ? [...new Set(Object.values(objects).map((o) => o.kind))].sort() : null;
  const caBundle = objects ? Object.values(objects).some((o) => (o.webhooks ?? []).some((w) => 'caBundle' in (w.clientConfig ?? {}))) : null;
  return { code: r.code, objects, kinds, caBundle, err: r.err };
});

/** The `--initial-cluster` value of placement's container in a rendering, as its members. */
export const peers = (objects) => {
  const args = objects['StatefulSet/dapr-placement-server'].spec.template.spec.containers[0].args;
  return args[args.indexOf('--initial-cluster') + 1].split(',');
};

/** dapr-vendor.nu's `vendor-objects` on a rendering given as objects (one YAML document each): {code, kept (Kind/name), webhooks, err}. */
export const vendor = async ({ objects }) => {
  const dir = Deno.makeTempDirSync({ prefix: 'dapr-vendor-' });
  try {
    Deno.writeTextFileSync(`${dir}/rendered.json`, JSON.stringify(objects));
    const r = await nu(['-c', `use ${here}node/host/dapr-vendor.nu [vendor-objects]; vendor-objects (open ${dir}/rendered.json | each {|o| $o | to yaml } | str join "---\\n") | to json --raw`]);
    const kept = r.code === 0 ? JSON.parse(r.out) : null;
    return { code: r.code, kept: kept?.map((o) => `${o.kind}/${o.metadata.name}`) ?? null, webhooks: kept?.filter((o) => o.webhooks).map((o) => o.webhooks) ?? null, err: r.err };
  } finally { Deno.removeSync(dir, { recursive: true }); }
};

// The members a placement StatefulSet's --initial-cluster names, or null for any other object.
const peersOf = (o) => {
  const a = o.spec?.template?.spec?.containers?.[0]?.args ?? [];
  const i = a.indexOf('--initial-cluster');
  return i < 0 ? null : a[i + 1].split(',').length;
};

const BUDGETS = ['dapr-operator-disruption-budget', 'dapr-sentry-budget', 'dapr-sidecar-injector-disruption-budget', 'dapr-placement-server-disruption-budget'];

// The node as installed with HA: every count 3 and owned by the server-side apply as kubectl, placement's three peers and their claims.
const installed = () => ({
  bundle: ['ca.crt', 'issuer.crt', 'issuer.key'],
  versions: {},
  workloads: {
    'Deployment/dapr-operator': { replicas: 3, owner: 'kubectl/Apply' },
    'Deployment/dapr-sentry': { replicas: 3, owner: 'kubectl/Apply' },
    'Deployment/dapr-sidecar-injector': { replicas: 3, owner: 'kubectl/Apply' },
    'StatefulSet/dapr-placement-server': { replicas: 3, owner: 'kubectl/Apply', peers: 3 },
    'StatefulSet/dapr-scheduler-server': { replicas: 3, owner: 'kubectl/Apply' },
  },
  pdbs: Object.fromEntries(BUDGETS.map((n, i) => [n, { uid: `uid-${i}`, rv: `${i}00` }])),
  claims: ['raft-log-dapr-placement-server-0', 'raft-log-dapr-placement-server-1', 'raft-log-dapr-placement-server-2'],
  otherClaims: ['dapr-scheduler-data-dir-dapr-scheduler-server-0'],
});

const merge = (a, b, top = true) => {
  // An empty object replaces (no budget left), as a list or a scalar does; any other object is merged field by field.
  if (b === null || typeof b !== 'object' || Array.isArray(b) || (!top && Object.keys(b).length === 0) || a === null || typeof a !== 'object' || Array.isArray(a)) return b;
  const out = { ...a };
  for (const [k, v] of Object.entries(b)) out[k] = merge(a[k], v, false);
  return out;
};

/**
 * A session on one fake node: `start` is merged over the installed node, then each of `runs` is a `dapr.nu apply` with those flags
 * (`--node fake --root <root>` added), or `{operator: 'remove-claims'}`, the operator deleting placement's raft-log claims by hand.
 * `mode` makes the fake ssh fail as ssh does (255) on a command holding `ssh255` (a substring). Returns each run's {code, out, err,
 * calls (the kubectl lines), sent ({call, body} of what was written or diffed), ssh (logins)}, and the node's state at the end.
 */
export const session = ({ values, start = {}, runs, ssh255 = '' }) => withHost(values, async (dir, hostJson) => {
  const root = `${dir}/root`;
  Deno.mkdirSync(`${dir}/bin`);
  Deno.mkdirSync(`${dir}/nodebin`);
  Deno.mkdirSync(`${root}/usr/local/bin`, { recursive: true });
  Deno.writeTextFileSync(`${dir}/state.json`, JSON.stringify(merge(installed(), start)));
  shim(`${dir}/bin/ssh`, `d=$(dirname "$0")/..; echo x >>"$d/ssh.count"; while [ "$1" = -o ]; do shift 2; done; shift; export PATH="$d/nodebin:$PATH"
if [ -n "$SSH255" ]; then case "$1" in *"$SSH255"*) echo "ssh: connect timed out" >&2; exit 255;; esac; fi
exec bash -c "$1"`);
  shim(`${dir}/nodebin/sudo`, 'exec "$@"');
  shim(`${root}/usr/local/bin/k3s`, `exec deno run --no-config -A ${here}tests/unit/dapr_kubectl.js "$@"`);
  const read = (f) => { try { return Deno.readTextFileSync(`${dir}/${f}`); } catch { return ''; } };
  const results = [];
  for (const run of runs) {
    if (run.operator === 'remove-claims') {
      const s = JSON.parse(read('state.json'));
      s.claims = [];
      Deno.writeTextFileSync(`${dir}/state.json`, JSON.stringify(s));
      results.push({ code: 0 });
      continue;
    }
    for (const f of ['calls.jsonl', 'ssh.count']) { try { Deno.removeSync(`${dir}/${f}`); } catch { /* none yet */ } }
    const r = await nu([`${here}node/host/dapr.nu`, 'apply', hostJson, ...run, '--node', 'fake', '--root', root], {
      PATH: `${dir}/bin:${Deno.env.get('PATH')}`, FAKE_DIR: dir, SSH255: ssh255,
    });
    const calls = read('calls.jsonl').split('\n').filter((l) => l).map((l) => JSON.parse(l));
    results.push({
      ...r,
      calls: calls.map((c) => c.call),
      sent: calls.filter((c) => c.body).map((c) => ({ verb: c.call.split(' ')[0], names: c.body.items?.map((o) => `${o.kind}/${o.metadata.name}`), replicas: c.body.items?.map((o) => o.spec?.replicas ?? null), peers: c.body.items?.map(peersOf), kinds: c.body.items?.map((o) => o.kind), dryRun: c.body.dryRun ?? null, preconditions: c.body.preconditions ?? null })),
      ssh: read('ssh.count').split('\n').filter((l) => l).length,
    });
  }
  const state = JSON.parse(read('state.json'));
  return { runs: results, state, last: results[results.length - 1] };
});
