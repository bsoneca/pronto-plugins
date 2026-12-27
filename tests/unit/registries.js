// node/host/registries.nu (tests/unit/registries.cue) run in nu against a fake node: ssh runs the remote command here, with sudo, systemctl,
// k3s, stat, timeout and sha256sum stood in and the node's files in a temp root. The stand-in k3s "restarts" by taking the live file as what
// it runs, and does not answer while what it runs names a host called `broken.example` (k3s refuses a registries file it cannot use) or
// when `never` is set. Nothing here touches a node.

const here = new URL('../../', import.meta.url).pathname;
const dec = new TextDecoder();
const REGISTRIES = '/etc/rancher/k3s/registries.yaml';
const KEY = '/etc/pronto/registry-reader.json';
// A service account key as GCP writes it compact: one line, `\n` escapes inside, quotes and a backslash.
const SECRET = '{"type":"service_account","private_key_id":"SEKRET-ID","private_key":"-----BEGIN PRIVATE KEY-----\\nSEKRET-BODY\\n-----END PRIVATE KEY-----\\n"}';
const LIVE_VALUES = { mirrors: { '127.0.0.1:5005': { endpoint: ['http://127.0.0.1:5005'] } }, configs: { 'registry.example': { auth: { username: '_svc_user', passwordFile: KEY } } } };
const quoted = (s) => `'${s.replaceAll("'", "''")}'`;
const LIVE_TEXT = (secret) => `mirrors:\n  "127.0.0.1:5005":\n    endpoint: ["http://127.0.0.1:5005"]\nconfigs:\n  "registry.example":\n    auth:\n      username: _svc_user\n      password: ${quoted(secret)}\n`;
export const live = LIVE_TEXT;

const shim = (path, body) => { Deno.writeTextFileSync(path, `#!/usr/bin/env bash\n${body}\n`); Deno.chmodSync(path, 0o755); };

const nu = async (dir, args, env, cwd = here) => {
  // nu reads these itself, which the runner cannot see: reading them here makes them the suite's inputs (a change to one re-runs its cases).
  for (const f of ['node/host/registries.nu', 'node/host/k3s-apply.nu', 'node/host/host.nu', 'node/host/schema/host.cue']) Deno.readFileSync(`${here}${f}`);
  const r = await new Deno.Command(`${here}saytw`, {
    args: ['--script', 'tools.nu', 'nu', `${here}node/host/registries.nu`, ...args], cwd, stdout: 'piped', stderr: 'piped',
    env: { PATH: `${dir}/bin:${Deno.env.get('PATH')}`, ...env },
  }).output();
  // saytw echoes the command it runs on stderr: that line is not the script's.
  const err = dec.decode(r.stderr).split('\n').filter((l) => !/^\S*\/mise( tool-stub| exec)? /.test(l)).join('\n');
  return { code: r.code, out: dec.decode(r.stdout), err };
};

const fakeNode = (dir) => {
  Deno.mkdirSync(`${dir}/bin`);
  Deno.mkdirSync(`${dir}/nodebin`);
  shim(`${dir}/bin/ssh`, `d=$(dirname "$0")/..; echo x >>"$d/ssh.count"; while [ "$1" = -o ]; do shift 2; done; shift; echo "$1" >>"$d/ssh.cmds"
export FAKE_REMOTE=1; export PATH="$d/nodebin:$PATH"
if [ "$MODE" = ssh255stage ]; then case "$1" in *PW_0*|*"want="*) echo "ssh: connect timed out" >&2; exit 255;; esac; fi
if [ "$MODE" = ssh255restart ]; then case "$1" in *"systemctl restart"*) echo "ssh: connection reset" >&2; exit 255;; esac; fi
if [ "$MODE" = ssh255rollback ]; then case "$1" in *"k=rollback-"*) echo "ssh: connection reset" >&2; exit 255;; esac; fi
if [ "$MODE" = ssh255settle ]; then case "$1" in *"sync && rm -f "*) echo "ssh: connection reset" >&2; exit 255;; esac; fi
if [ "$MODE" = ssh255install ]; then case "$1" in *made=0*) echo "ssh: connection reset" >&2; exit 255;; esac; fi
if [ "$MODE" = ssh255poll ]; then case "$1" in *is-active*) if grep -q '^restart' "$d/systemctl.log" 2>/dev/null; then echo "ssh: connection reset" >&2; exit 255; fi;; esac; fi
if [ "$MODE" = touchfail ]; then case "$1" in *"; touch '"*) echo "touch: Read-only file system" >&2; exit 1;; esac; fi
exec bash -c "$1"`);
  const n = (name, body) => shim(`${dir}/nodebin/${name}`, body);
  n('sudo', 'exec "$@"');
  // The node's flock (util-linux's) on a descriptor the script opened; macOS has none, so perl locks the same open file.
  n('flock', String.raw`exec perl -e "use Fcntl qw(:flock); open(my \$f, qq(>&=), \$ARGV[2]) or exit 1; \$SIG{ALRM}=sub{exit 1}; alarm \$ARGV[1]; flock(\$f, LOCK_EX) or exit 1" -- "$@"`);
  n('stat', 'if /usr/bin/stat --version >/dev/null 2>&1; then exec /usr/bin/stat "$@"; fi; [ "$1" = -c ] || exit 1; f=$2; shift 2; case "$f" in %a) exec /usr/bin/stat -f %Lp "$@";; %u) exec /usr/bin/stat -f %u "$@";; esac; exit 1');
  n('sha256sum', '[ "$MODE" != nosha ] || exit 0; exec shasum -a 256 "$@"');
  n('cmp', '[ "$MODE" != cmpfail ] || exit 2; exec /usr/bin/cmp "$@"');
  n('timeout', 'shift; exec "$@"');
  n('k3s', 'd=$(dirname "$0")/..; [ "$1 $2" = "crictl info" ] || exit 2; [ "$MODE" != never ] && [ ! -e "$d/down" ] && ! grep -q broken.example "$d/running" 2>/dev/null');
  n('systemctl', 'd=$(dirname "$0")/..; echo "$*" >>"$d/systemctl.log"; case "$1" in is-active) [ "$MODE" != never ] && [ ! -e "$d/down" ];; restart) { [ "$MODE" != restartfail ] && [ "$MODE" != blindbefore ]; } || { echo "Job failed" >&2; exit 1; }; rm -f "$d/down"; cp "$KEYLIVE" "$d/running" 2>/dev/null || : >"$d/running"; echo $(( $(cat "$d/inv" 2>/dev/null || echo 0) + 1 )) >"$d/inv"; if [ "$MODE" = deadafter ] || { [ "$MODE" = rollbackdead ] && [ "$(grep -c "^restart" "$d/systemctl.log")" -ge 2 ]; }; then echo down >"$d/down"; fi; n=$(grep -c "^restart" "$d/systemctl.log"); if { [ "$MODE" = slow ] && [ "$n" -eq 1 ]; } || { [ "$MODE" = slowrollback ] && [ "$n" -eq 2 ]; }; then exit 124; fi;; show) if [ "$MODE" = blindbefore ] && ! grep -q ^restart "$d/systemctl.log"; then exit 1; fi; echo "InvocationID=inv$(cat "$d/inv" 2>/dev/null || echo 0)"; echo "ExecMainStartTimestampMonotonic=$(cat "$d/inv" 2>/dev/null || echo 0)";; esac');
  // deadafter: k3s answers until its first restart and never again; rollbackdead: until the second (the rollback's); never: not even at the start;
  // slow: the first restart exits 124 (cut short by `timeout 180`) but k3s did start on the file; slowrollback: the same for the second (the rollback's).
    n('awk', 'if [ "$MODE" = fulldisk ]; then head -c 12; exit 1; fi; exec /usr/bin/awk "$@"');
  n('sync', 'if [ "$MODE" = syncfail ] && [ -e "$KEYLIVE.pending" ] && [ ! -e "$KEYLIVE.new" ]; then exit 1; fi; exit 0');
};

const seedFile = (path, f) => {
  Deno.mkdirSync(path.slice(0, path.lastIndexOf('/')), { recursive: true });
  Deno.writeTextFileSync(path, f.text);
  Deno.chmodSync(path, f.mode);
};

/**
 * Options: `values`, the #Host registries (a mirror and one config); `live`, the live file's text (null: none) and `liveMode`
 * (0o600); `key`, the password file's text, `keyMode` (0o600), `keyFiles` {path: {text, mode}} for others, `keyLink` (it is a link),
 * `prev`, `pending` and `lock` (a folder, with its owner text) as an earlier run left them; `mode`, a fake node's way of failing: never (k3s
 * does not answer even at the start), deadafter (not after the first restart), restartfail (the restart command fails without starting, k3s keeps answering and keeps what it ran), slow and slowrollback (the restart command exits 124 though k3s did start), rollbackdead (the rollback's restart is never answered), fulldisk, syncfail, nosha (sha256sum says nothing, and succeeds), cmpfail (cmp errors), ssh255stage, ssh255restart, ssh255install, ssh255rollback (the rollback command's login), ssh255settle (the login that settles after a rollback), ssh255poll (the check after the restart), touchfail (the lock's heartbeat);
 * `lockAge` (minutes the lock was last touched), `oldLock` (owner text of the lock older kubelet.nu copies take, null: none) and `oldLockAge`, `staleNew` (text of a staged file an earlier run left), `kubeletPending` (text of the marker of an unfinished kubelet.nu apply), `running` (the text k3s runs at the start, else the live file's) and `down` (k3s does not answer at the start; a restart brings it up), blindbefore (a mode: the restart fails and the invocation cannot be read before it), `dirMode` (the mode of /etc/pronto), `check`. Returns the exit code, what was said, the files after, how many restarts, and whether the secret is in any output or command.
 */
export const run = async ({ values = LIVE_VALUES, live: liveText = null, liveMode = 0o600, key = SECRET, keyMode = 0o600, keyFiles = {}, keyLink = false, prev = null, pending = null, lock = null, lockAge = 0, oldLock = null, oldLockAge = 0, kubeletPending = null, staleNew = null, dirMode = null, mode = '', check = false, running = undefined, down = false } = {}) => {
  const dir = Deno.makeTempDirSync({ prefix: 'registries-' });
  try {
    fakeNode(dir);
    const root = `${dir}/root`;
    const livePath = root + REGISTRIES;
    Deno.mkdirSync(`${root}/etc/rancher/k3s`, { recursive: true });
    if (liveText !== null) { seedFile(livePath, { text: liveText, mode: liveMode }); Deno.copyFileSync(livePath, `${dir}/running`); }
    if (running !== undefined) Deno.writeTextFileSync(`${dir}/running`, running);
    if (down) Deno.writeTextFileSync(`${dir}/down`, '');
    if (prev !== null) seedFile(`${livePath}.prev`, { text: prev, mode: 0o600 });
    if (staleNew !== null) seedFile(`${livePath}.new`, { text: staleNew, mode: 0o600 });
    if (pending !== null) seedFile(`${livePath}.pending`, { text: pending, mode: 0o600 });
    const lockPath = `${root}/etc/rancher/k3s/pronto-host.lock`;
    if (lock !== null) {
      Deno.mkdirSync(lockPath); Deno.writeTextFileSync(`${lockPath}/owner`, lock);
      if (lockAge) { const t = new Date(Date.now() - lockAge * 60000); Deno.utimeSync(lockPath, t, t); }
    }
    const oldLockPath = `${root}/etc/rancher/k3s/config.yaml.d/max-pods.yaml.lock`;
    Deno.mkdirSync(`${root}/etc/rancher/k3s/config.yaml.d`, { recursive: true });
    if (oldLock !== null) {
      Deno.mkdirSync(oldLockPath); Deno.writeTextFileSync(`${oldLockPath}/owner`, oldLock);
      if (oldLockAge) { const t = new Date(Date.now() - oldLockAge * 60000); Deno.utimeSync(oldLockPath, t, t); }
    }
    if (kubeletPending !== null) seedFile(`${root}/etc/rancher/k3s/config.yaml.d/max-pods.yaml.pending`, { text: kubeletPending, mode: 0o600 });
    if (key !== null) {
      if (keyLink) { Deno.mkdirSync(`${root}/etc/pronto`, { recursive: true }); seedFile(`${dir}/real-key`, { text: key, mode: keyMode }); Deno.symlinkSync(`${dir}/real-key`, root + KEY); }
      else seedFile(root + KEY, { text: key, mode: keyMode });
    }
    for (const [p, f] of Object.entries(keyFiles)) seedFile(root + p, f);
    if (dirMode !== null) Deno.chmodSync(`${root}/etc/pronto`, dirMode);
    const hostJson = `${dir}/host.json`;
    Deno.writeTextFileSync(hostJson, JSON.stringify({ registries: values }));
    const r = await nu(dir, ['apply', hostJson, ...(check ? ['--check'] : []), '--node', 'fake', '--root', root, '--polls', '2', '--pause', '0sec'], { MODE: mode, KEYLIVE: livePath });
    const read = (f) => { try { return Deno.readTextFileSync(f); } catch { return null; } };
    const exists = (f) => { try { Deno.lstatSync(f); return true; } catch { return false; } };
    let fileMode = null;
    try { fileMode = (Deno.statSync(livePath).mode & 0o777).toString(8); } catch { /* none */ }
    const sys = read(`${dir}/systemctl.log`) ?? '';
    const secrets = ['SEKRET', ...Object.values(keyFiles).map((f) => f.text).filter((t) => t.length > 5)];
    return {
      code: r.code, out: r.out, err: r.err,
      live: read(livePath), mode: fileMode, prev: read(`${livePath}.prev`), prevMode: (() => { try { return (Deno.statSync(`${livePath}.prev`).mode & 0o777).toString(8); } catch { return null; } })(), pending: read(`${livePath}.pending`)?.trim() ?? null,
      running: read(`${dir}/running`),
      staged: exists(`${livePath}.new`), lock: exists(lockPath), oldLock: exists(oldLockPath),
      restarts: sys.split('\n').filter((l) => l.startsWith('restart')).length,
      logins: (read(`${dir}/ssh.count`) ?? '').split('\n').filter((l) => l).length,
      beats: (read(`${dir}/ssh.cmds`) ?? '').split('\n').filter((l) => l.includes("; touch '") && l.includes('pronto-host.lock')).length,
      oldBeats: (read(`${dir}/ssh.cmds`) ?? '').split('\n').filter((l) => l.includes("; touch '") && l.includes('max-pods.yaml.lock')).length,
      leaked: secrets.some((s) => (r.out + r.err).includes(s)),
      hashed: /[0-9a-f]{64}/.test(r.out + r.err),
      commandLeak: secrets.some((s) => (read(`${dir}/ssh.cmds`) ?? '').includes(s)),
    };
  } finally { Deno.removeSync(dir, { recursive: true }); }
};

/** `registries.nu render` on values: the file as written, each password a placeholder, or the refusal. */
export const render = async ({ values = LIVE_VALUES } = {}) => {
  const dir = Deno.makeTempDirSync({ prefix: 'registries-' });
  try {
    Deno.mkdirSync(`${dir}/bin`);
    const hostJson = `${dir}/host.json`;
    Deno.writeTextFileSync(hostJson, JSON.stringify({ registries: values }));
    return await nu(dir, ['render', hostJson], {});
  } finally { Deno.removeSync(dir, { recursive: true }); }
};

/** `registries.nu extract` on a node whose live file is `live`: the password file it wrote, or the refusal. */
export const extract = async ({ live: liveText = LIVE_TEXT(SECRET), host = 'registry.example', to = KEY, exists = null, noLive = false, folder = null } = {}) => {
  const dir = Deno.makeTempDirSync({ prefix: 'registries-' });
  try {
    fakeNode(dir);
    const root = `${dir}/root`;
    Deno.mkdirSync(`${root}/etc/rancher/k3s`, { recursive: true });
    if (!noLive) seedFile(root + REGISTRIES, { text: liveText, mode: 0o644 });
    const toDir = root + to.slice(0, to.lastIndexOf('/'));
    if (folder !== null) { Deno.mkdirSync(toDir, { recursive: true }); Deno.chmodSync(toDir, folder); }
    if (exists !== null) seedFile(root + to, { text: exists, mode: 0o600 });
    const r = await nu(dir, ['extract', '--host', host, '--to', to, '--node', 'fake', '--root', root], {});
    let text = null, fileMode = null;
    try { text = Deno.readTextFileSync(root + to); fileMode = (Deno.statSync(root + to).mode & 0o777).toString(8); } catch { /* none */ }
    let scraps = 0, folderMode = null;
    try { for (const e of Deno.readDirSync(toDir)) if (e.name !== to.slice(to.lastIndexOf('/') + 1)) scraps++; } catch { /* no folder */ }
    try { folderMode = (Deno.statSync(toDir).mode & 0o777).toString(8); } catch { /* none */ }
    return { code: r.code, out: r.out, err: r.err, file: text, mode: fileMode, folderMode, scraps, leaked: (r.out + r.err).includes('SEKRET') };
  } finally { Deno.removeSync(dir, { recursive: true }); }
};
