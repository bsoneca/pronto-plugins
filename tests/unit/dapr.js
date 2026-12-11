// node/host/dapr.nu (tests/unit/dapr.cue): its `render` run in nu on #Dapr values, the vetting and the vendored chart included.
// Nothing here touches a node.

const here = new URL('../../', import.meta.url).pathname;
const dec = new TextDecoder();

/** `dapr.nu render` on values: {code, objects (the List's items, by Kind/name), kinds, caBundle, err}. */
export const render = async ({ values }) => {
  // nu and cue read these themselves, which the runner cannot see: reading them here makes them the suite's inputs.
  for (const f of ['node/host/dapr.nu', 'node/host/host.nu', 'node/host/schema/host.cue', 'node/host/dapr/dapr.cue', 'node/host/dapr/1.16.21.cue']) Deno.readFileSync(`${here}${f}`);
  const dir = Deno.makeTempDirSync({ prefix: 'dapr-' });
  try {
    const hostJson = `${dir}/host.json`;
    Deno.writeTextFileSync(hostJson, JSON.stringify({ dapr: values }));
    const r = await new Deno.Command(`${here}saytw`, {
      args: ['--script', 'tools.nu', 'nu', `${here}node/host/dapr.nu`, 'render', hostJson], cwd: here, stdout: 'piped', stderr: 'piped',
    }).output();
    // saytw echoes the command it runs on stderr: that line is not the script's.
    const err = dec.decode(r.stderr).split('\n').filter((l) => !/^\S*\/mise( tool-stub| exec)? /.test(l)).join('\n');
    const objects = r.code === 0 ? Object.fromEntries(JSON.parse(dec.decode(r.stdout)).items.map((o) => [`${o.kind}/${o.metadata.name}`, o])) : null;
    // The kinds rendered, once each, sorted, and whether any webhook carries a caBundle: what the cases look for by pattern.
    const kinds = objects ? [...new Set(Object.values(objects).map((o) => o.kind))].sort() : null;
    const caBundle = objects ? Object.values(objects).some((o) => (o.webhooks ?? []).some((w) => 'caBundle' in (w.clientConfig ?? {}))) : null;
    return { code: r.code, objects, kinds, caBundle, err };
  } finally { Deno.removeSync(dir, { recursive: true }); }
};

/** The `--initial-cluster` value of placement's container in a rendering, as its members. */
export const peers = (objects) => {
  const args = objects['StatefulSet/dapr-placement-server'].spec.template.spec.containers[0].args;
  return args[args.indexOf('--initial-cluster') + 1].split(',');
};
