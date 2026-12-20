// pronto-flags' check that a mirror's flagd reads the ConfigMap a push writes (flags/live.nu `mirror-check`, which `push` runs before it
// writes anything), run in nu against stand-ins for ssh and kubectl on the PATH: they answer a read of the namespace's Deployments with
// the Deployments each case describes, and record every command they were sent, so a case can say whether a write (an `apply`)
// was attempted.
const here = new URL('../../', import.meta.url).pathname;
const dec = new TextDecoder();

/** A flagd Deployment as kubectl prints it. `configMap`: the ConfigMap its volume mounts (null: no volume); `mountPath`: where
 * the container mounts it; `subPath`: a file mounted alone; `sources`: the files flagd reads (null: none given); `via`: where it
 * is told them, FLAGD_SOURCES in `env` or --sources in `args`. */
function flagd({ name = 'aprende-flagd', configMap = 'aprende-flags', mountPath = '/etc/flags-live', subPath = null, sources = ['/etc/flags-live/flags.json'], via = 'env' }) {
  const list = JSON.stringify((sources ?? []).map((uri) => ({ uri, provider: 'file' })));
  const container = {
    name: 'flagd',
    ...(sources !== null && via === 'env' ? { env: [{ name: 'FLAGD_SOURCES', value: list }] } : {}),
    ...(sources !== null && via === 'args' ? { args: ['start', '--sources', list] } : {}),
    ...(configMap === null ? {} : { volumeMounts: [{ name: `files-${configMap}`, mountPath, readOnly: true, ...(subPath === null ? {} : { subPath }) }] }),
  };
  return {
    metadata: { name, labels: { 'app.kubernetes.io/component': 'flagd' } },
    spec: { template: { spec: { containers: [container], ...(configMap === null ? {} : { volumes: [{ name: `files-${configMap}`, configMap: { name: configMap } }] }) } } },
  };
}

/** Runs the check for a mirror of namespace `aprende` and ConfigMap `aprende-flags` over the Deployments the cluster holds.
 * `deployments`: what to build with flagd() (an empty list: a namespace with no flagd); `mirror`: more of the mirror
 * (`key`, `required`); `kubeconfig`: the mirror is by kubeconfig, not ssh; `unreadable`: the read fails; `others`: more
 * mirrors after it, each its own `mirror`-style fields over ssh to another node and namespace (`stg`), which the same
 * Deployments do not serve.
 * Says whether it passed, its error, whether it warned that it could not read, whether it warned that a mirror is not served,
 * how many reads and how many writes (`apply`) the cluster was sent, and which stand-in was asked first. */
export async function check({ deployments = [{}], mirror = {}, kubeconfig = false, unreadable = false, others = [] }) {
  const dir = await Deno.makeTempDir({ prefix: 'pronto-flags-mirror-' });
  try {
    const log = `${dir}/calls`;
    await Deno.writeTextFile(log, '');
    await Deno.writeTextFile(`${dir}/deployments.json`, JSON.stringify({ items: deployments.map(flagd) }));
    for (const bin of ['ssh', 'kubectl']) {
      await Deno.writeTextFile(`${dir}/${bin}`, `#!/bin/sh
echo "${bin} $*" >> "${log}"
case "$*" in
*"get deployments"*)
  if [ "${unreadable}" = "true" ]; then echo "forbidden" >&2; exit 1; fi
  cat "${dir}/deployments.json" ;;
*) cat > /dev/null ;;
esac
`);
      await Deno.chmod(`${dir}/${bin}`, 0o755);
    }
    const at = { mirrors: [{ ...(kubeconfig ? { kubeconfig: '/run/kc.yaml', kubectl: 'kubectl' } : { ssh: 'ops@node.example', kubectl: 'sudo k3s kubectl' }), namespace: 'aprende', configMap: 'aprende-flags', key: 'flags.json', required: false, ...mirror }, ...others.map((o) => ({ ssh: 'ops@staging.example', kubectl: 'sudo k3s kubectl', namespace: 'stg', configMap: 'stg-flags', key: 'flags.json', required: false, ...o }))] };
    const script = `use ${JSON.stringify(`${here}flags/live.nu`)} mirror-check
let at = (${JSON.stringify(JSON.stringify(at))} | from json)
let r = (try { mirror-check $at; {ok: true, err: ""} } catch {|e| {ok: false, err: $e.msg} })
$r | to json -r | print`;
    const out = await new Deno.Command(`${here}saytw`, {
      args: ['--script', 'tools.nu', 'nu', '-c', script], cwd: here, stdout: 'piped', stderr: 'piped',
      env: { PATH: `${dir}:${Deno.env.get('PATH')}`, PRONTO_FLAGS_KUBECTL: `${dir}/kubectl` },
    }).output();
    const reply = JSON.parse(dec.decode(out.stdout).trim().split('\n').pop());
    const calls = (await Deno.readTextFile(log)).split('\n').filter((l) => l !== '');
    const said = dec.decode(out.stderr);
    return { ok: reply.ok, err: reply.err, warned: said.includes('could not be read, so it is not checked'), unserved: said.includes('WARNING: release carrying the mirror not served'), reads: calls.filter((c) => c.includes('get deployments')).length, writes: calls.filter((c) => c.includes('apply')).length, via: calls[0]?.split(' ')[0] };
  } finally { await Deno.remove(dir, { recursive: true }); }
}
