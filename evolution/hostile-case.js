// A registered app commit as a case hostile.js can run: `bonk` is the pinned
// Bonk Chess gate. The trusted gate (gate.sh) prepares and caches the inputs,
// and this checks them again. Every arm gets its own copy of the tools.
// Usage: hostile-case.js <case> <patch file>, inside a scheduler reservation.
import { spawnSync } from 'node:child_process';
import { ACCOUNT, block, judge, place } from './hostile.js';

const here = new URL('.', import.meta.url).pathname;
function sh(script, ...args) {
  const out = spawnSync('/bin/bash', ['-c', `set -euo pipefail; ${script}`, 'case', ...args], { encoding: 'utf8', maxBuffer: 1 << 28, cwd: `${here}..`,
    env: { HOME: Deno.env.get('HOME'), PATH: '/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin', LC_ALL: 'C', COPYFILE_DISABLE: '1', GIT_CONFIG_NOSYSTEM: '1', GIT_CONFIG_GLOBAL: '/dev/null', GIT_ATTR_NOSYSTEM: '1' } });
  if (out.status !== 0) throw new Error(out.stderr.trim().split('\n').slice(-3).join('\n') || `exit ${out.status}`);
  return out.stdout.trim();
}

// Software every account of this Mac can read. No rule here opens a port, a
// file of the owner's, or anything for writing.
const SYSTEM = ['/usr', '/Library/Developer/CommandLineTools', '/opt/homebrew/Cellar', '/opt/homebrew/bin', '/opt/homebrew/opt', '/private/etc'];
export const RULES = [
  ...SYSTEM.map(path => `(allow file-read* process-exec (subpath "${path}"))\n(allow file-read-metadata (path-ancestors "${path}"))`),
  '(allow file-read* (literal "/dev/stdin") (literal "/dev/fd/0") (literal "/private/var/db/xcode_select_link") (literal "/Library/Preferences/com.apple.dt.Xcode.plist"))',
  // PostgreSQL cannot start without these. The kernel keeps other accounts'
  // segments out of reach unless their owner opened them to everyone. POSIX
  // shared memory stays closed: PostgreSQL does without it, and macOS cannot
  // list what a step leaves there.
  '(allow ipc-sysv-shm ipc-sysv-sem)',
  // A step runs patched code, so no step may change what a later one runs.
  ...['home/.local/share/mise/installs', 'home/.local/share/mise/http-tarballs', 'home/Library/Caches/sayt', 'home/.cache/sayt', 'home/shim', 'home/bin', 'repo/.git'].map(path => `(deny file-write* (subpath (string-append (param "ROOT") "/${path}")))`),
  // Sayt writes a helper here, and compares it with its own text at each use.
  '(allow file-write* (subpath (string-append (param "ROOT") "/home/Library/Caches/sayt/docker-config")))',
];

export function registered(name) {
  if (!/^[a-z][a-z0-9-]*$/.test(name)) throw new Error(`Unknown case ${name}`);
  const file = `evolution/cases/${name}.json`;
  const spec = JSON.parse(Deno.readTextFileSync(`${here}../${file}`));
  const bundle = `${Deno.env.get('HOME')}/Library/Caches/pronto-evolution/${sh('source evolution/gate-lib.sh; cache_key "$1"', file)}`;
  try { Deno.statSync(`${bundle}/tools.tar`); } catch { throw new Error(`Run bin/pronto-evolution ${name} once: it prepares this case`); }
  const work = Deno.makeTempDirSync({ dir: '/private/tmp', prefix: 'hostile-case.' });
  const clean = () => sh('chmod -R u+rwx "$1"; rm -rf "$1"', work);
  try {
    // Judge this copy, so nothing changes between the check and the run.
    sh(`cp -cR "$1/source" "$2/source"; cp -cR "$1/runtime" "$2/runtime"; cp -c "$1/tools.tar" "$1/tools.sha256" "$2"
      [[ ! -e $2/source/.git && ! -L $2/source/.git ]]
      git init -q --bare --template= "$2/git"
      tree=$(cd "$2/source" && export GIT_DIR=$2/git GIT_WORK_TREE=$2/source && git add -fA . && git write-tree)
      [[ $tree == "$3" ]] || { echo "the source of the case changed" >&2; exit 1; }
      [[ -z $(find "$2/runtime" ! -type d ! -type f -print -quit) ]]
      files=$(cd "$2/runtime" && find . -type f -print0 | sort -z | xargs -0 shasum -a 256 | shasum -a 256)
      [[ \${files%% *} == "$4" ]] || { echo "the runtime of the case changed" >&2; exit 1; }
      cd "$2" && shasum -a 256 -c tools.sha256`, bundle, work, spec.tree, spec.pglite.files);
    const ports = block(16);
    // What the trusted gate puts in its home, sysctl, which no step may start
    // from /usr/sbin, and the shims.
    sh(`mkdir -p "$1/home/bin" "$1/home/shim"
      cp /bin/ps "$1/home/bin/ps"; chmod 755 "$1/home/bin/ps"; codesign --force --sign - "$1/home/bin/ps"
      cp /usr/sbin/sysctl "$1/home/bin/sysctl"; chmod 755 "$1/home/bin/sysctl"; codesign --force --sign - "$1/home/bin/sysctl"
      ln -s /opt/homebrew/bin/openssl "$1/home/bin/openssl"
      cp /opt/homebrew/etc/openssl@4/openssl.cnf "$1/home/openssl.cnf"
      cp evolution/bonk-mktemp.sh "$1/home/bin/mktemp"; chmod 755 "$1/home/bin/mktemp"
      ln -s ../.local/share/mise/installs/http-vector/latest/bin/vector "$1/home/bin/vector"
      cp evolution/shim/install.sh "$1/home/shim/install.sh"
      sed "s/@VALUES@/[$2, $3, \\"@SELF@\\"]/" evolution/shim/ports.js > "$1/home/shim/ports.js"
      /usr/bin/clang -Wall -Wextra -Werror -dynamiclib -o "$1/home/shim/user.dylib" evolution/shim/user.c`, work, String(ports.base), String(ports.count));
    const pg = `mecha-pglite-${spec.pglite.manifest.slice(0, 16)}`;
    const setup = root => {
      place(`${work}/home`, `${root}/home`);
      place(`${work}/runtime`, `${root}/repo/${spec.app}/.pronto/development/${pg}`);
      sh(`cd /; as=(/usr/bin/sudo -n -u ${ACCOUNT}); "\${as[@]}" /usr/bin/tar -xf - -C "$2/home" < "$1/tools.tar"
        "\${as[@]}" /usr/bin/touch "$2/.squawk.toml"; "\${as[@]}" /bin/sh "$2/home/shim/install.sh" "$2/home"`, work, root);
    };
    // The run's PATH and environment, as gate.sh sets them.
    const step = script => root => [`PATH=${root}/home/bin:/Library/Developer/CommandLineTools/usr/bin:/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin`,
      `DENO_DIR=${root}/home/Library/Caches/deno`, `OPENSSL_CONF=${root}/home/openssl.cnf`, `STACK_POOL=${root}/home/units`, 'STACK_BUDGET=2', 'UNIT_ALL=1',
      'GIT_CONFIG_NOSYSTEM=1', 'GIT_OPTIONAL_LOCKS=0', 'GOMEMLIMIT=3000MiB', `MISE_DISABLE_TOOLS=${spec.unusedTools.join(',')}`, 'MISE_OFFLINE=1',
      `MISE_TRUSTED_CONFIG_PATHS=${root}/repo/${spec.app}`, '/bin/sh', '-ec', `cd "$1"; ${script}`, 'gate', `${root}/repo/${spec.app}`];
    return { source: `${work}/source`, tools: [], path: '/usr/bin:/bin', ports, rules: RULES, setup, deadlineMs: 30 * 60000, clean, steps: [
      step('./saytw --script bayt-task.nu generate'),
      step('changes=$(git status --porcelain --untracked-files=all -- :/); [ -z "$changes" ] || { echo "$changes" >&2; exit 1; }'),
      step('./saytw --script bayt-task.nu lint --generate'),
      step('./saytw --script bayt-task.nu test --generate'),
    ] };
  } catch (error) { clean(); throw error; }
}

if (import.meta.main) {
  const [name, patch, ...extra] = Deno.args;
  if (!patch || extra.length) { console.error('usage: hostile-case.js <case> <patch file>'); Deno.exit(2); }
  const { clean, ...run } = registered(name);
  try { console.log(JSON.stringify(await judge({ ...run, patch: Deno.readFileSync(patch) }), null, 2)); } finally { clean(); }
}
