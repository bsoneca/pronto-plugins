// What the controller Job's cases call (tests/unit/factory_controller.cue, namespace `factoryrun`): views of the Job and the RBAC the factory renders,
// so a case states what must hold of them (no hostPath, no Claude Secret, a read-only token mount) instead of copying a manifest.
import { CONTROLLER_ENV, controllerJobManifest, controllerRbacManifests, issueConfigMap } from '../../factory/controller.js';
import { bakedFiles, sourceHash } from '../../factory/imagehash.ts';
import { substrate } from '../../factory/substrate.js';

const RUN = '11111111-2222-4333-8444-555555555555';

/** The facts a reviewer looks for in the controller's Job. */
export function controllerJobView(key, runId = RUN, repoSlug = 'bsoneca/pronto', args = []) {
  const j = controllerJobManifest(key, runId, { repoSlug, args });
  const pod = j.spec.template.spec;
  const c = pod.containers[0];
  const vols = pod.volumes;
  const mount = (n) => c.volumeMounts.find((m) => m.name === n);
  const secretVolumes = vols.filter((v) => v.secret).map((v) => v.secret.secretName);
  const text = JSON.stringify(j);
  return {
    name: j.metadata.name,
    namespace: j.metadata.namespace,
    serviceAccount: pod.serviceAccountName,
    role: j.metadata.labels['pronto.dev/factory-role'],
    podRole: j.spec.template.metadata.labels['pronto.dev/factory-role'],
    hostPaths: vols.filter((v) => v.hostPath).length,
    secretVolumes,
    claudeSecret: text.includes(substrate.secret.name),
    githubMount: mount('github-token'),
    githubKeys: vols.find((v) => v.name === 'github-token').secret.items,
    emptyDirs: vols.filter((v) => v.emptyDir).map((v) => v.name),
    meterAudience: vols.find((v) => v.name === 'meter-token').projected.sources[0].serviceAccountToken.audience,
    ateAudience: vols.find((v) => v.name === 'ate-token').projected.sources[0].serviceAccountToken.audience,
    ttl: j.spec.ttlSecondsAfterFinished > 0,
    backoffLimit: j.spec.backoffLimit,
    restartPolicy: pod.restartPolicy,
    nonRoot: pod.securityContext.runAsNonRoot === true && pod.securityContext.runAsUser > 0,
    readOnlyRoot: c.securityContext.readOnlyRootFilesystem === true,
    dropsAll: c.securityContext.capabilities.drop,
    noEscalation: c.securityContext.allowPrivilegeEscalation === false,
    limits: Object.keys(c.resources.limits).sort(),
    requests: Object.keys(c.resources.requests).sort(),
    args: c.args,
    envNames: c.env.map((e) => e.name),
    tokenFileEnv: c.env.find((e) => e.name === 'PRONTO_FACTORY_GH_TOKEN_FILE').value,
    image: c.image,
    annotatedRun: j.metadata.annotations['pronto.dev/factory-run'],
    grace: j.spec.template.spec.terminationGracePeriodSeconds,
    tokenInEnv: c.env.some((e) => /token|key/i.test(e.name) && !/FILE$/.test(e.name)),
  };
}

/** What the controller's Roles allow, one row per Role: namespace, and each rule's group, resources, verbs and names. And whether anything is cluster-wide. */
export function rbacView() {
  const items = controllerRbacManifests();
  const roles = items.filter((i) => i.kind === 'Role');
  return {
    kinds: [...new Set(items.map((i) => i.kind))].sort(),
    clusterWide: items.filter((i) => i.kind.startsWith('Cluster')).length,
    roles: roles.map((r) => ({ namespace: r.metadata.namespace, rules: r.rules })),
    bindings: items.filter((i) => i.kind === 'RoleBinding').map((b) => ({ namespace: b.metadata.namespace, role: b.roleRef.name, subjects: b.subjects.map((s) => `${s.namespace}/${s.name}`) })),
    secretsOutsideRunKeys: roles.filter((r) => r.metadata.namespace !== substrate.runKeys.namespace && r.rules.some((x) => x.resources.includes('secrets'))).length,
    wildcards: JSON.stringify(roles).includes('"*"'),
    runKeysSecretVerbs: roles.filter((r) => r.metadata.namespace === substrate.runKeys.namespace).flatMap((r) => r.rules.filter((x) => x.resources.includes('secrets')).flatMap((x) => x.verbs)).sort(),
  };
}

/** The Job's args and the refusals of `submit`'s flag parser in one row. */
export function submitFlagsView(args) {
  const f = parseSubmit(args);
  return f;
}

import { parseSubmitFlags } from '../../factory/controller.js';
function parseSubmit(args) {
  const f = parseSubmitFlags(args);
  return { pass: f.pass, repo: f.repo, repoSlug: f.repoSlug, dryAdmit: f.dryAdmit, dryLock: f.dryLock, errors: f.errors.length };
}

/** controllerJobManifest's refusal (its message), for a bad key, run id, repo or image. */
export function controllerJobError(key, runId, repoSlug, image) {
  try {
    controllerJobManifest(key, runId, { repoSlug, image });
    return null;
  } catch (e) {
    return e.message;
  }
}

/** The CONNECT answer's parsed bytes, from text. */
export function connectAnswer(text) {
  const { parseConnectResponse } = parseConnectModule;
  return parseConnectResponse(new TextEncoder().encode(text));
}
import * as parseConnectModule from '../../factory/controller.js';

/** splitCredentialBundle's halves, as how many PEM blocks each holds. */
export function bundleShape(pem) {
  const { key, chain } = parseConnectModule.splitCredentialBundle(pem);
  return { keyBlocks: (key.match(/BEGIN/g) ?? []).length, chainBlocks: (chain.match(/BEGIN CERTIFICATE/g) ?? []).length, keyFirst: key.startsWith('-----BEGIN') };
}

/** inClusterFrom over a plain object standing in for the process environment. */
export function inClusterObject(env) {
  return parseConnectModule.inClusterFrom((n) => env[n]);
}

/** Whether the checkout's baked files hash to the hash pinned beside the controller image (the guard that a pinned image is the checkout's code). */
export function sourceHashPinned() {
  const actual = sourceHash();
  return { match: actual === substrate.controllerJob.sourceHash, actual, pinned: substrate.controllerJob.sourceHash };
}

/** The hash of a copy of the baked files with one byte of one file changed (it must move), or of the pin holder with another pin (it must not). */
export function sourceHashMoves() {
  const root = Deno.makeTempDirSync();
  try {
    const base = new URL('../../', import.meta.url).pathname;
    const files = [...bakedFiles(Deno.readTextFileSync(`${base}factory/sandbox/controller/Dockerfile`)), 'factory/sandbox/controller/Dockerfile'];
    for (const f of files) {
      Deno.mkdirSync(`${root}/${f.split('/').slice(0, -1).join('/')}`, { recursive: true });
      Deno.copyFileSync(`${base}${f}`, `${root}/${f}`);
    }
    const same = sourceHash(root);
    const holder = JSON.parse(Deno.readTextFileSync(`${root}/factory/substrate.json`));
    holder.controllerJob.image = 'localhost:30500/pronto-factory-controller@sha256:' + 'b'.repeat(64);
    holder.controllerJob.sourceHash = 'c'.repeat(64);
    Deno.writeTextFileSync(`${root}/factory/substrate.json`, JSON.stringify(holder, null, 4));
    const repinned = sourceHash(root);
    Deno.writeTextFileSync(`${root}/factory/controller.js`, Deno.readTextFileSync(`${root}/factory/controller.js`) + '\n// changed\n');
    const edited = sourceHash(root);
    return { repinNeutral: same === repinned, editMoves: same !== edited };
  } finally {
    Deno.removeSync(root, { recursive: true });
  }
}

/** What the Dockerfile says that the controller depends on: the env it sets, its pinned packages and that every file the controller imports is copied. */
export function dockerfileView() {
  const base = new URL('../../', import.meta.url).pathname;
  const text = Deno.readTextFileSync(`${base}factory/sandbox/controller/Dockerfile`);
  const env = text.split('\n').find((l) => l.startsWith('ENV ')) ?? '';
  const apk = text.split('\n').filter((l) => l.startsWith('RUN apk add'));
  return {
    setsInclusterEnv: env.includes(`${CONTROLLER_ENV.incluster}=1`),
    unpinnedApk: apk.flatMap((l) => l.replace(/^RUN apk add( --no-cache)?/, '').trim().split(/\s+/)).filter((p) => p !== 'curl' && !p.includes('=')),
    copiesHashTool: bakedFiles(text).includes('factory/imagehash.ts'),
    copiesController: bakedFiles(text).includes('factory/controller.js'),
  };
}

/** The issue ConfigMap's keys, owner and the (absent) words in the Job's arguments. */
export function issueView(key, title, description) {
  const m = issueConfigMap(key, title, description, { name: 'factory-pronto-1', uid: 'uid-1' });
  const j = controllerJobView(key, RUN, 'bsoneca/pronto', []);
  return { name: m.metadata.name, data: m.data, owner: m.metadata.ownerReferences[0], argsHaveWords: JSON.stringify(j.args).includes(title) };
}

/** The Job with the issue files mounted: the volume, the mount (read-only) and the env naming the directory. */
export function jobWithIssue(key) {
  const j = controllerJobManifest(key, RUN, { repoSlug: 'bsoneca/pronto', issueFiles: true });
  const c = j.spec.template.spec.containers[0];
  return {
    volume: j.spec.template.spec.volumes.find((v) => v.name === 'issue'),
    mount: c.volumeMounts.find((m) => m.name === 'issue'),
    env: c.env.find((e) => e.name === CONTROLLER_ENV.issueDir),
  };
}

/** The sum the grace period is computed from. */
export function graceView() {
  const c = substrate.controllerJob;
  return { grace: c.terminationGracePeriodSeconds, sum: c.teardown.pendingS + c.teardown.kubectlS * c.teardown.kubectlCalls + c.teardown.marginS, deadline: c.activeDeadlineSeconds };
}
