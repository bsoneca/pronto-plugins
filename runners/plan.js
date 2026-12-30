// runners' rules, pure: what applying a setup's plan does, given what runners.ts found in the cluster.
// runners.ts observes, asks these, then runs the steps in order; the cases are suite `runners`
// (tests/unit/runners.cue).

/**
 * The steps of an apply, in order. `seen`: whether the setup's Colima VM runs (a Colima setup's
 * only), the scale set releases already in the runners' namespace, whether the secret is there.
 * Without the secret it stops after BuildKit: no scale set registers without it.
 */
export function steps(plan, seen) {
  const out = [];
  if (plan.colima && !seen.vm) out.push({ do: 'start-vm' });
  out.push({ do: 'controller' }, { do: 'buildkit' }, { do: 'namespace' });
  if (!seen.secret) return [...out, { do: 'need-secret' }];
  const wanted = Object.keys(plan.scaleSets).sort();
  for (const name of wanted) out.push({ do: 'scale-set', name });
  // A scale set the setup no longer names: its runners would keep taking jobs.
  for (const name of [...seen.releases].sort()) if (!wanted.includes(name)) out.push({ do: 'remove', name });
  return out;
}

/** How a person creates the setup's secret: its values come from them, never from the setup. */
export function secretHelp(plan) {
  const repos = [...new Set(Object.values(plan.scaleSets).map((s) => s.githubConfigUrl.replace('https://github.com/', '')))];
  const create = `kubectl --context ${plan.context} -n ${plan.runnerNamespace} create secret generic ${plan.secret.name}`;
  if (plan.secret.kind === 'app') {
    return [
      `A GitHub App installed on ${repos.join(', ')} with Administration: read and write (repository) or Self-hosted runners: read and write (organization), then:`,
      `${create} --from-literal=github_app_id=<id> --from-literal=github_app_installation_id=<installation> --from-file=github_app_private_key=<key.pem>`,
    ];
  }
  return [
    `A fine-grained token for ${repos.join(', ')} with Administration: read and write (an organization's: Self-hosted runners: read and write), then:`,
    `read -rs t && ${create} --from-literal=github_token="$t"; unset t`,
  ];
}

/**
 * A host setup's apply, in order, runner by runner (by name): `seen[name]` says whether its folder
 * holds the runner (`installed`), its `registration` (registration() below), and whether its
 * launchd agent is the plan's and loaded (`agent`). A stale registration is undone first, since
 * config.sh refuses a registered folder, and the agent reloaded after, onto the new one.
 */
export function hostSteps(plan, seen) {
  const out = [];
  for (const name of Object.keys(plan.host).sort()) {
    const s = seen[name] ?? {};
    const r = plan.host[name];
    if (s.unknown) {
      out.push({ do: 'unknown', name });
      continue;
    }
    if (r.user) {
      out.push(...accountSteps(r, name, s));
      continue;
    }
    // A runner that has gone back to the applier's own: its daemon, if one is still loaded, goes first.
    if (s.legacyDaemon) out.push({ do: 'remove-daemon', name });
    if (!s.installed) out.push({ do: 'install', name });
    if (s.registration === 'stale') out.push({ do: 'unregister', name });
    if (s.registration !== 'current') out.push({ do: 'register', name });
    // Its hook, when it admits workflows, is in place before its agent (re)starts.
    const hook = r.hook && !s.hook;
    if (hook) out.push({ do: 'hook', name });
    if (!s.agent || hook || s.registration !== 'current') out.push({ do: 'agent', name });
  }
  return withPf(plan, seen, daemonsLast(plan, out));
}

/**
 * A Mac's packet filter for its `pr` accounts (`plan.pf`, host.cue): one `pf` step, after every `pr` account exists (its rules name them by login, and a login
 * the machine does not know fails the whole anchor) and before any daemon starts, so no job of such an account runs before its rules are loaded. Only when the
 * rules loaded, their file and the LaunchDaemon are not already the plan's (`seen['@pf'].current`, which runners.ts reads from the machine), or an account the installed rules name is leaving them.
 * A runner whose daemon still runs as a leaving account (`seen['@pf'].leaving`: `{name, login}`, a runner moved to another account or an account taken out of the setup) is stopped first (`remove-daemon`, `as` that
 * login), so the new rules never drop an account whose code still runs.
 * @param {any} plan
 * @param {any} seen
 * @param {{do: string, name: string, as?: string, gone?: boolean}[]} steps
 * @returns {{do: string, name: string, as?: string, gone?: boolean}[]}
 */
function withPf(plan, seen, steps) {
  const f = seen['@pf'];
  if (!plan.pf || (f?.current && !f.leaving?.length)) return steps;
  const makes = (st) => st.do === 'account' && plan.pf.accounts.includes(plan.host[st.name]?.user);
  const leaving = (f?.leaving ?? []).map((l) => ({ do: 'remove-daemon', name: l.name, as: l.login, gone: l.gone === true }));
  return [...steps.filter(makes), ...leaving, { do: 'pf', name: '@pf' }, ...steps.filter((st) => !makes(st))];
}

/** The logins an installed rules file names (`user <login>`) that the plan's filter no longer does: the accounts that are leaving it (all of them when the plan has no filter). */
export function leavingLogins(installed, plan) {
  const named = [...installed.split('\n').filter((l) => !l.startsWith('#')).join('\n').matchAll(/ user ([A-Za-z_][A-Za-z0-9_.-]*)\s*$/gm)].map((m) => m[1]);
  const keep = plan.pf?.accounts ?? [];
  return [...new Set(named)].filter((l) => !keep.includes(l)).sort();
}

/**
 * Who is leaving the packet filter, from what runners.ts read: `facts.installed` (the installed rules file, or null), `facts.daemonUser` (runner name to the login its installed daemon
 * runs as, or null) and `facts.running` (login to whether it has any process). `runners`: the runners whose daemon still runs as a leaving login; `running`: the leaving logins with a process;
 * `stray`: those of them no runner of the setup explains (an account taken out of the setup with its runner).
 */
export function leavingState(plan, facts) {
  const logins = facts.installed ? leavingLogins(facts.installed, plan) : [];
  const runners = logins.flatMap((login) => Object.keys(plan.host).sort().filter((name) => facts.daemonUser[name] === login).map((name) => ({ name, login, gone: facts.gone?.[login] === true })));
  const running = logins.filter((l) => facts.running[l] === true);
  // `unknown`: pgrep failed for a reason other than "no process" (its exit above 1) for an account that exists: it is not taken for "not running".
  const unknown = logins.filter((l) => facts.running[l] === 'unknown');
  return { logins, runners, running, unknown, stray: running.filter((l) => !runners.some((r) => r.login === l)) };
}

/**
 * Whether an account is on the machine, from `dscl . -read /Users/<login> UniqueID`: its success is yes; only its answer that the record is not there (eDSRecordNotFound, DS error -14136) is no;
 * any other failure (the directory service down, a timeout) is `'unknown'`, never taken for "gone".
 */
export const dsclExists = (ok, text) => (ok ? true : /eDSRecordNotFound|-14136/.test(String(text)) ? false : 'unknown');

/**
 * What pgrep -u said of a login: `code` its exit status, `exists` (dsclExists) whether the account is on the machine. Only exit 0 is a process and only exit 1 is none. Another failure for an account
 * the machine no longer has counts as none: a process keeps its uid after its account is deleted and would then run without the filter, but an unknown login in the rules would fail the whole anchor,
 * so the filter is let go. Any other failure, an unknown `exists` too, is `'unknown'`.
 */
export const pgrepVerdict = (code, exists) => (code === 0 ? true : code === 1 ? false : exists === false ? false : 'unknown');

/** What a refusal to drop an account that still runs says: nothing changed, and how to stop it (its daemon's plist too, or it comes back at boot). */
export const refusal = (logins, verb) =>
  `the packet filter would drop ${logins.join(', ')}, whose processes still run: nothing was changed by this ${verb}. Stop them: sudo launchctl bootout system/<the daemon's label> and sudo rm /Library/LaunchDaemons/<the daemon's label>.plist (or it comes back at boot), then sudo pkill -KILL -u <login> and check that pgrep -u <login> finds nothing; then ${verb} again.`;

/** The filter taken off: its daemon unloaded, the anchor flushed, both files removed. `cfg`: `{anchor, rulesPath, daemonPath, label}`. pf itself stays enabled. */
export function pfOffCommands(cfg) {
  return [
    { ...macRoot('launchctl', 'bootout', `system/${cfg.label}`), tolerate: true },
    { ...macRoot('pfctl', '-a', cfg.anchor, '-F', 'rules'), tolerate: true },
    macRoot('rm', '-f', cfg.daemonPath, cfg.rulesPath),
  ];
}
const pfCfg = (plan) => (plan.pf
  ? { anchor: plan.pf.anchor, rulesPath: plan.pf.rules.path, daemonPath: plan.pf.daemon.path, label: plan.pf.daemon.label }
  : { anchor: plan.setup.pf.anchor, rulesPath: plan.setup.pf.file, daemonPath: `/Library/LaunchDaemons/${plan.setup.pf.label}.plist`, label: plan.setup.pf.label });

/**
 * What an apply does about the filter before it plans steps. With `pr` accounts in the plan: `refuse` when an account the installed rules name that the plan no longer does has processes
 * no runner's daemon of the setup explains (nothing is changed), else `steps` with the runners to stop first (withPf). With none (the last `pr` account left the setup): `off`, the filter taken off,
 * once none of the accounts it named has a process; `refuse` while one has; `none` when no rules are installed.
 */
export function filterDecision(plan, facts) {
  const st = leavingState(plan, facts);
  if (st.unknown.length) return { do: 'refuse', message: `pgrep could not tell whether ${st.unknown.join(', ')} has processes: nothing was changed by this apply. Run pgrep -u <login> by hand, fix what it says, then apply again.` };
  if (plan.pf) return st.stray.length ? { do: 'refuse', message: refusal(st.stray, 'apply') } : { do: 'steps', leaving: st.runners };
  if (!facts.installed) return { do: 'none' };
  if (st.running.length) return { do: 'refuse', message: refusal(st.running, 'apply') };
  return { do: 'off', commands: pfOffCommands(pfCfg(plan)) };
}

/**
 * What `remove` does as root about the filter: refuse while an account the installed rules name that the plan no longer does has a process (the same check as apply's, explained or not,
 * since remove stops only the plan's runners); else every `pr` runner's daemon and processes gone (the `remove-daemon` step: its account quiesced, and checked to have nothing left, which fails the
 * command and so stops everything after it), and only then the filter off. A job that is running, or starts, while a runner is still there keeps the filter; one that cannot be stopped leaves it
 * on. The filter names accounts by login, so it does not stay once the runners are gone (an unknown login would fail the whole anchor at the next boot).
 */
export function removeDecision(plan, facts) {
  const st = leavingState(plan, facts);
  if (st.unknown.length) return { do: 'refuse', message: `pgrep could not tell whether ${st.unknown.join(', ')} has processes: nothing was changed by this remove. Run pgrep -u <login> by hand, fix what it says, then remove again.` };
  if (st.running.length) return { do: 'refuse', message: refusal(st.running, 'remove') };
  if (!plan.pf) return facts.installed ? { do: 'commands', commands: pfOffCommands(pfCfg(plan)) } : { do: 'none' };
  const prRunners = Object.keys(plan.host).sort().filter((n) => plan.pf.accounts.includes(plan.host[n].user));
  return { do: 'commands', commands: [...prRunners.flatMap((n) => stepCommands(plan, n, 'remove-daemon', { gone: facts.gone?.[plan.host[n].user] === true })), ...pfOffCommands(pfCfg(plan))] };
}

/** The other runners whose jobs a stop of this step's account would kill: those of the account the step stops (its `as`, else its runner's), planned or leaving. */
export function sharers(plan, step, leaving) {
  const account = step.as ?? plan.host[step.name].user;
  return [...new Set([
    ...Object.keys(plan.host).filter((n) => !step.as && plan.host[n].user === account),
    ...leaving.filter((l) => l.login === account).map((l) => l.name),
  ])].filter((n) => n !== step.name).sort();
}

/** Whether the pf step is left out: a runner that stops an account the filter drops is busy (held). */
export const pfHeld = (todo, held) => todo.some((x) => x.do === 'remove-daemon' && x.as && [...held].includes(x.name));
/** Whether a runner's daemon is left unstarted: the filter was skipped, and a pr account's job must not run before its rules are loaded. */
export const daemonSkipped = (plan, step, pfSkipped) => pfSkipped && step.do === 'daemon' && !!plan.pf?.accounts.includes(plan.host[step.name]?.user);

/** What apply prints for a step when sudo asks for a password: the line that waits for the runner to be idle (for a runner that stops an account) and the commands, with the account it stops. */
export function printedStep(plan, step, ctx) {
  if (step.do === 'pf') return { wait: null, commands: stepCommands(plan, '@pf', 'pf', ctx) };
  const r = plan.host[step.name];
  const wait = step.do === 'remove-daemon' && step.as ? `wait until ${step.name} is idle: gh api ${r.api} --jq '.runners[] | select(.name == "${step.name}") | .busy'` : null;
  return { wait, commands: stepCommands(plan, step.name, step.do, { ...ctx, as: step.as, gone: step.gone }) };
}

/** Whether the loaded rules (`pfctl -a <anchor> -sr`) carry each account's uid with its port range, and no other range for that uid. `uids`: login to uid. */
export function loadedRulesOk(plan, out, uids) {
  return plan.pf.accounts.every((login) => {
    const uid = uids[login];
    if (uid === undefined) return false;
    const { from, to } = plan.pf.ranges[login];
    const ranges = out.split('\n').filter((l) => l.includes(`user = ${uid}`)).flatMap((l) => [...l.matchAll(/port (\d+):(\d+)/g)].map((m) => [Number(m[1]), Number(m[2])]));
    return ranges.length > 0 && ranges.every(([a, b]) => a === from && b === to);
  });
}

/**
 * Every `daemon` step of an account after all its other steps, the order of the rest kept. A step that stops the account (every runner's
 * `quiesce`) kills the processes of all its runners, a job one already took among them, and the check that a runner is idle is made once, before
 * it: a daemon started by an earlier runner's step would take a queued job that the next runner's step kills.
 */
function daemonsLast(plan, steps) {
  const user = (st) => plan.host[st.name]?.user ?? '';
  const last = {};
  steps.forEach((st, i) => {
    if (user(st) && st.do !== 'daemon') last[user(st)] = i;
  });
  const late = (st) => st.do === 'daemon' && last[user(st)] !== undefined;
  const out = [];
  steps.forEach((st, i) => {
    if (!late(st)) out.push(st);
    if (user(st) && last[user(st)] === i) out.push(...steps.filter((d) => late(d) && user(d) === user(st)));
  });
  return out;
}

/**
 * A runner with an account (a LaunchDaemon run as it): `seen` adds whether the `account` exists,
 * whether the runner is still registered from the applier's own folder (`oldRegistered`), whether
 * its folder is root's (`locked`), its `tools` and `hook` are in place and its `daemon` is the
 * plan's. A runner that changes account finishes its job (`drain`) and is unregistered from the old
 * folder, which is kept, before it registers again from the account's, under the same name and
 * labels, with the folder then given to root but `_work` and `_diag`; its tools and hook are in place
 * before its daemon starts, so no job runs unprobed. A daemon that was unloaded to unlock or lock
 * the folder is loaded again by the `daemon` step that follows.
 */
function accountSteps(r, name, s) {
  const out = [];
  const stale = s.registration === 'stale';
  const redo = s.registration !== 'current';
  let locked = !!s.locked;
  let drained = false;
  let bounced = false;
  const drain = () => {
    if (!drained) out.push({ do: 'drain', name });
    drained = true;
  };
  const unlock = () => {
    if (!locked) return;
    drain();
    out.push({ do: 'unlock', name });
    locked = false;
    bounced = true;
  };
  if (!s.account) out.push({ do: 'account', name });
  if (s.oldRegistered) {
    drain();
    out.push({ do: 'unregister-old', name });
  }
  if (!s.installed) {
    out.push({ do: 'install-as', name });
    locked = false;
  }
  if (stale) {
    drain();
    unlock();
    out.push({ do: 'unregister-as', name });
  }
  if (redo) {
    unlock();
    out.push({ do: 'register-as', name });
  }
  if (!locked) {
    out.push({ do: 'lock', name });
    bounced = true;
  }
  if (r.tools && !s.tools) out.push({ do: 'tools', name });
  if (!s.hook) out.push({ do: 'hook', name });
  if (!s.daemon || !s.hook || redo || bounced) out.push({ do: 'daemon', name });
  return out;
}

/** The steps that act as root or as a runner's account: all of an account's but `drain` and `unregister-old`, the applier's own. */
export const needsSudo = (step) => ['pf', 'account', 'install-as', 'unregister-as', 'unlock', 'register-as', 'lock', 'tools', 'hook', 'daemon', 'remove-daemon'].includes(step.do);

/** Whether a step cuts a runner's job if it is running one: it waits for `busy: false` again right before it acts. */
const busyGated = ['unregister', 'agent', 'unregister-old', 'unregister-as', 'unlock', 'daemon', 'remove-daemon'];
export const gatedByBusy = (step) => busyGated.includes(step.do);

/**
 * A uid for each account to create, chosen once, in order, from `from` up and never one in `usedUids` or
 * `usedGids` (the account's group takes the same number): so no two accounts of a list printed or run share one.
 */
export function allocateUids(accounts, usedUids, usedGids = [], from = 510, own = {}) {
  const taken = new Set([...usedUids, ...usedGids]);
  const out = {};
  let uid = from;
  // An account the machine already has (`own`: login to its uid, as dscl lists them) keeps its uid, which must be the pinned one if it has one: a later apply must not
  // refuse an account for holding the uid pinned for it. Its uid stays taken for every other account.
  for (const a of accounts) {
    if (own[a.login] === undefined) continue;
    if (a.uid !== undefined && a.uid !== own[a.login]) throw new Error(`${a.login}: the machine's account has uid ${own[a.login]}, not the pinned ${a.uid}`);
    out[a.login] = own[a.login];
  }
  // A pinned uid is the account's own: refused when the machine already has it, and never given to another account.
  for (const a of accounts) {
    if (a.uid === undefined || out[a.login] !== undefined) continue;
    if (taken.has(a.uid)) throw new Error(`${a.login}: uid ${a.uid} is taken on this machine`);
    out[a.login] = a.uid;
    taken.add(a.uid);
  }
  for (const a of accounts) {
    if (a.uid !== undefined || out[a.login] !== undefined) continue;
    while (taken.has(uid)) uid++;
    out[a.login] = uid;
    taken.add(uid);
  }
  return Object.fromEntries(accounts.map((a) => [a.login, out[a.login]]));
}

/**
 * What a runner with an account is found to be, from what runners.ts could read. `f`: `sudo` (whether
 * sudo -n works), `account`, `oldRegistered`, `hookSame` and `daemonSame` (the root-owned files are
 * world-readable), `loaded`, GitHub's view of the runner (`gh`: `{status, labels}` or null), and, only
 * with sudo, what is in its folder (`found`: .runner, .path and the labels, `installed`, `locked`, `tools`).
 * Without sudo nothing in its folder is read, and none of it is guessed for a runner that already has its
 * files: online on GitHub with its labels, it is current; otherwise it is left alone (`unknown`). A runner
 * with none of its files is still to be moved.
 */
export function inspectAccount(plan, name, f) {
  const r = plan.host[name];
  const base = { account: f.account, oldRegistered: f.oldRegistered, hook: f.hookSame };
  if (f.sudo) return { ...base, installed: f.installed, registration: registration(plan, name, f.found), locked: f.locked, tools: f.tools, daemon: f.daemonSame && f.loaded };
  if (f.hookSame && f.daemonSame) {
    const online = !!f.gh && f.gh.status === 'online' && r.labels.every((l) => f.gh.labels.includes(l));
    return online ? { ...base, installed: true, registration: 'current', locked: true, tools: true, daemon: true } : { unknown: true };
  }
  return { ...base, installed: false, registration: 'none', locked: false, tools: false, daemon: false };
}

/** The token's place on stdin, never in an argument: read into ACTIONS_RUNNER_INPUT_TOKEN, which config.sh takes as --token. */
const TOKEN_IN = 'IFS= read -r ACTIONS_RUNNER_INPUT_TOKEN && export ACTIONS_RUNNER_INPUT_TOKEN';

/** A script that checks a file against a sha256 (shasum -c), as its first and its second argument after the digest. */
const CHECK = 'printf "%s  %s\\n" "$0" "$1" | shasum -a 256 -c - >/dev/null';

/** A script that refuses a binary ($0) that links a library outside /usr/lib and /System, removing it. */
const LINKS = 'out=$(otool -L "$0") || { rm -f "$0"; exit 1; }; printf "%s\\n" "$out" | tail -n +2 | while read -r lib rest; do case "$lib" in /usr/lib/*|/System/*) ;; *) echo "$0 links $lib" >&2; exit 1;; esac; done || { rm -f "$0"; exit 1; }';

/**
 * The runner's tarball ($1, the stage's bytes) copied to a root-only file, checked there against the pinned digest
 * ($0), and only then extracted, as the account ($2), into its folder ($3): what is extracted is what was checked,
 * whatever the stage becomes after.
 */
const TAR = 'set -e; t=$(mktemp); trap "rm -f $t" EXIT; cat "$1" > "$t"; printf "%s  %s\\n" "$0" "$t" | shasum -a 256 -c - >/dev/null; sudo -n -u "$2" -H tar xzf - -C "$3" < "$t"';

/** A group ($0) that must not exist yet: its gid is the account's, and a group that is there is someone's. */
const GROUP_FREE = '! dscl . -read "/Groups/$0" >/dev/null 2>&1 || { echo "group $0 exists" >&2; exit 1; }';

/** Symlinks ($0 and the rest) removed, so what is made in their place is a folder. */
const UNLINK = 'for d in "$0" "$@"; do if [ -L "$d" ]; then rm -f "$d"; fi; done';

/**
 * `nm DIR WORK DIAG`: refuses (and fails closed when find or readlink fails) a tab or a newline in a name or in a
 * link's target outside DIR's WORK and DIAG (they would shift the fields of a listing), and a link whose target
 * names WORK or DIAG (a link into the folders the account writes would have the listener run account-writable code).
 */
const NAMES = [
  'nm() {',
  '  d=$1; nl=$(printf "\\n_"); nl=${nl%_}; tb=$(printf "\\t"); p="$d/$2"; q="$d/$3"',
  '  bad=$(find "$d" \\( -path "$p" -o -path "$q" \\) -prune -o \\( -path "*$nl*" -o -path "*$tb*" -o -lname "*$nl*" -o -lname "*$tb*" \\) -print) || return 1',
  '  [ -z "$bad" ] || { echo "a tab or a newline in a name or a link: $bad" >&2; return 1; }',
  '  links=$(find "$d" \\( -path "$p" -o -path "$q" \\) -prune -o -type l -print) || return 1',
  '  printf "%s\\n" "$links" | while IFS= read -r l; do',
  '    [ -n "$l" ] || continue',
  '    t=$(readlink "$l") || exit 1',
  '    case "$t" in *"$2"*|*"$3"*) echo "$l -> $t reaches $2 or $3" >&2; exit 1;; esac',
  '  done',
  '}',
].join('\n');

/** What mtree records of a tree, and so checks: the type, the sha256 of a file and the target of a link. (Not the size: a folder's changes with what is in it.) */
const MTREE_KEYS = 'type,sha256digest,link';

/**
 * What config.sh and the runner write into the folder's top, the state the lock does not hold to the tarball (it
 * holds each to being a plain file): registration, credentials, the .env and .path of env.sh, the .service of svc.sh.
 */
const STATE = ['.runner', '.runner_migrated', '.credentials', '.credentials_rsaparams', '.env', '.path', '.service'];

/**
 * The runner tarball ($1, the stage's bytes), recorded root-only at install: copied to a root-only file, checked
 * there against the pinned digest ($0), extracted into a root-only scratch folder, its names refused if they hold a
 * tab, a newline or a link into the account's folders ($3 is `_work`), and written as an mtree spec ($2, in
 * root's folder, beside and renamed).
 */
const MANIFEST = [
  'set -e; t=$(mktemp); m=$(mktemp -d); trap \'rm -rf "$t" "$m" "$2.new"\' EXIT',
  'cat "$1" > "$t"; printf "%s  %s\\n" "$0" "$t" | shasum -a 256 -c - >/dev/null',
  'tar xzf "$t" -C "$m"',
  NAMES,
  'nm "$m" "$3" _diag',
  `/usr/sbin/mtree -c -k ${MTREE_KEYS} -p "$m" > "$2.new"; chmod 644 "$2.new"; mv -f "$2.new" "$2"`,
].join('\n');

/**
 * What must hold before root touches anything in a runner folder ($0, its _work $1), as the account may have left a
 * hard link in it (a chown or chmod would reach through to the file it names): neither the folder nor an entry on
 * another device than its parent's (a mount point: refused, not skipped), no tab or newline in a name, no link into _work or _diag, no file
 * but a folder with more than one link (a socket or a FIFO as much as a file). Fails closed when a command fails.
 */
const PRECHECK = [
  'r=$0; w=$1',
  NAMES,
  'rd=$(stat -f %d "$r") || exit 1; pd=$(stat -f %d "$r/..") || exit 1',
  '[ "$rd" = "$pd" ] || { echo "$r is a mount point" >&2; exit 1; }',
  'devs=$(find "$r" -xdev \\( -path "$r/$w" -o -path "$r/_diag" \\) -prune -o -exec stat -f %d {} +) || exit 1',
  'odd=$(printf "%s\\n" "$devs" | grep -vx "$rd")',
  '[ -z "$odd" ] || { echo "$r holds a mount point" >&2; exit 1; }',
  'nm "$r" "$w" _diag || exit 1',
  'out=$(find "$r" \\( -path "$r/$w" -o -path "$r/_diag" \\) -prune -o ! -type d -links +1 -print) || exit 1',
  '[ -z "$out" ] || { echo "$out has more than one link" >&2; exit 1; }',
].join('\n');

/**
 * A runner folder ($0, its _work $1, the tarball's mtree spec $2) that is not the tarball's, outside _work, _diag and
 * the state config.sh writes: a changed, an extra or a missing file or link is refused (mtree's exit is 0 for an
 * extra, so any word it says refuses), and so is a state file that is not a plain file.
 */
const CLEAN = [
  'r=$0; w=$1; m=$2',
  '[ -f "$m" ] && [ ! -L "$m" ] || { echo "$m: no mtree of the runner tarball" >&2; exit 1; }',
  `for f in ${STATE.join(' ')}; do if [ -L "$r/$f" ] || { [ -e "$r/$f" ] && [ ! -f "$r/$f" ]; }; then echo "$r/$f is not a plain file" >&2; exit 1; fi; done`,
  'x=$(mktemp) || exit 1; trap \'rm -f "$x"\' EXIT',
  `printf "%s\\n" "./$w" ./_diag ${STATE.map((f) => './' + f).join(' ')} > "$x"`,
  'out=$(/usr/sbin/mtree -f "$m" -p "$r" -X "$x" 2>&1); s=$?',
  '[ $s -eq 0 ] && [ -z "$out" ] || { printf "%s\\n" "$out" >&2; echo "the folder is not the runner tarball\'s" >&2; exit 1; }',
].join('\n');

/** No ACL left ($0 the folder, $1 its _work), outside _work and _diag: `ls -le` lists each as ` 0: user:...`. */
const ACLCHECK = [
  'out=$(find "$0" \\( -path "$0/$1" -o -path "$0/_diag" \\) -prune -o -exec ls -lde {} +) || exit 1',
  'if printf "%s\\n" "$out" | grep -Eq "^ [0-9]+: "; then echo "$0 still has an ACL" >&2; exit 1; fi',
].join('\n');

/** The folder's `.path` ($1) written by root, over whatever is there (a link is removed, never followed). */
const WRITEPATH = 'umask 077 && cd "$0" && rm -f .path && printf "%s\\n" "$1" > .path';

/**
 * A runner folder ($0)'s `.path` is the plan's PATH ($1) and its `.env` (optional) holds nothing but a LANG: a hook
 * variable in it would be root's after the lock. Plain files only.
 */
const ENVCHECK = [
  'cd "$0" || exit 1',
  '[ -f .path ] && [ ! -L .path ] || { echo "$0/.path is not a plain file" >&2; exit 1; }',
  '[ ! -L .env ] && { [ ! -e .env ] || [ -f .env ]; } || { echo "$0/.env is not a plain file" >&2; exit 1; }',
  '[ "$(cat .path)" = "$1" ] || { echo "$0/.path is not the plan\'s PATH" >&2; exit 1; }',
  'if [ -e .env ]; then bad=$(grep -Ev "^LANG=[A-Za-z0-9_.@-]+\\$" .env); [ -z "$bad" ] || { echo "$0/.env has lines the plan does not render: $bad" >&2; exit 1; }; fi',
].join('\n');

/**
 * `_work` and `_diag` ($2, $3) made as root with a plain `mkdir -m 700` (never install -d or -p) where nothing is
 * there, then each chowned to the account ($0, group $1) with -h. Anything there that is a symlink or not a folder
 * stops the lock (UNLINK has removed the links); a folder kept from an earlier lock is only chowned.
 */
const MAKE = 'u=$0; g=$1; shift; for d; do if [ -L "$d" ]; then echo "$d is a symlink" >&2; exit 1; elif [ ! -e "$d" ]; then mkdir -m 700 "$d" || exit 1; fi; [ -d "$d" ] || { echo "$d is not a folder" >&2; exit 1; }; chown -h "$u:$g" "$d" || exit 1; done';

/**
 * What stops an account's processes before its folder changes hands, as a runner's account could leave one behind (a
 * setsid or double fork, a cleared RUNNER_TRACKING_ID, a crontab, an at job, a user-domain launchd job) that bootout
 * of the daemon doesn't reach. After the daemon is out, the crontab and at jobs gone and the account's user and
 * gui domains booted out, the account's processes are killed (as the account: `kill -KILL -1` as root would kill
 * everything) until none is left, 3 tries (a pgrep that fails, exit above 1, fails); and neither the daemon nor
 * any service of the user domain may remain in launchd.
 */
const REAP = 'i=0; while :; do pgrep -u "$0" >/dev/null; s=$?; [ $s -eq 1 ] && break; [ $s -eq 0 ] || { echo "pgrep failed ($s)" >&2; exit 1; }; [ $i -lt 3 ] || { echo "$0 still has processes" >&2; exit 1; }; i=$((i+1)); sudo -n -u "$0" /bin/kill -KILL -1 || true; sleep 1; done';
const GONE = '! launchctl print "system/$0" >/dev/null 2>&1 || { echo "system/$0 is still loaded" >&2; exit 1; }';
const BOOTDOM = 'launchctl bootout "$1/$(id -u "$0")"';
const ATJOBS = '[ ! -d /usr/lib/cron/jobs ] || find /usr/lib/cron/jobs -type f -user "$0" -exec rm -f {} +';
const GONE_USER = [
  'u=$(id -u "$0") || exit 1; out=$(launchctl print "user/$u" 2>/dev/null) || exit 0',
  'n=$(printf "%s\\n" "$out" | awk \'/^\\tservices = \\{/ {on = 1; next} on && /^\\t\\}/ {on = 0} on && NF {n++} END {print n + 0}\')',
  '[ "$n" -eq 0 ] || { echo "user/$u still has services ($n)" >&2; exit 1; }',
].join('\n');

/** The PATH config.sh runs with as an account: the system's, never the runner's own (its home's folders are the account's). */
const CONFIG_PATH = '/usr/bin:/bin:/usr/sbin:/sbin';

/**
 * The commands a step of a runner with an account (or of the applier's own, behind a hook) runs as root or as
 * its account, each `{argv}` (and `tolerate` when its failing is fine, `stdin` a file it reads, `token` when
 * the registration or removal token is its stdin). `ctx`: `uids` (a login's free uid, for `account`) and
 * `stage` (a folder holding the step's files: `plist` (the plan's XML), `job-started.sh`, `runner.tar.gz`, `gh`).
 * A file root installs from the stage is checked against the sha256 the plan renders before it is installed,
 * installed beside its place, checked there, and only then renamed onto it (an atomic rename in a folder of
 * root's): a staged copy edited since fails the command, and a file is never half in place.
 */
export const SYSTEM_PATH = '/usr/bin:/bin:/usr/sbin:/sbin';
const SUDO = '/usr/bin/sudo';
const ENV = '/usr/bin/env';
/** The system's own copy of each tool root runs (an unknown bare name is a mistake, not a lookup). */
const TOOLS = {
  install: '/usr/bin/install', mv: '/bin/mv', chown: '/usr/sbin/chown', chmod: '/bin/chmod', find: '/usr/bin/find', dscl: '/usr/bin/dscl', launchctl: '/bin/launchctl',
  crontab: '/usr/bin/crontab', rm: '/bin/rm', chflags: '/usr/bin/chflags', env: ENV, sh: '/bin/sh', pfctl: '/sbin/pfctl',
};
/** The same on Ubuntu, where chown is in /usr/bin. */
const LINUX_TOOLS = {
  install: '/usr/bin/install', mv: '/usr/bin/mv', chown: '/usr/bin/chown', chmod: '/usr/bin/chmod', find: '/usr/bin/find', rm: '/usr/bin/rm', env: ENV, sh: '/bin/sh',
  systemctl: '/usr/bin/systemctl', loginctl: '/usr/bin/loginctl', crontab: '/usr/bin/crontab', groupadd: '/usr/sbin/groupadd', useradd: '/usr/sbin/useradd',
};
export const absoluteTool = (t, linux = false) => {
  if (t.startsWith('/')) return t;
  const table = linux ? LINUX_TOOLS : TOOLS;
  if (!table[t]) throw new Error(`no absolute path for the root tool ${t}`);
  return table[t];
};

// Linux (a systemd host): the same steps, with GNU tools. Its scripts run under Ubuntu's /bin/sh (dash).

const CHECK_LINUX = 'printf "%s  %s\\n" "$0" "$1" | sha256sum -c - >/dev/null';
const TAR_LINUX = TAR.replace('shasum -a 256 -c -', 'sha256sum -c -');
const GROUP_FREE_LINUX = '! getent group "$0" >/dev/null 2>&1 || { echo "group $0 exists" >&2; exit 1; }';

/**
 * `ls_tree DIR WORK`: every entry of DIR with its type and a link's target, and every file's sha256, sorted, outside
 * WORK, _diag and the state config.sh writes. What is recorded from the checked tarball and compared at every lock.
 */
const PRUNE = `\\( -path "./$2" -o -path ./_diag ${STATE.map((f) => `-o -path ./${f}`).join(' ')} \\) -prune -o`;
const LIST = [
  'ls_tree() {',
  '  cd "$1" || return 1',
  `  e=$(find . -mindepth 1 ${PRUNE} -printf "%y %p %l\\n") || return 1`,
  `  h=$(find . ${PRUNE} -type f -exec sha256sum {} +) || return 1`,
  '  printf "%s\\n%s\\n" "$e" "$h" | LC_ALL=C sort',
  '}',
].join('\n');

/** MANIFEST for Linux: the checked tarball ($1, digest $0) listed root-only into $2 ($3 is _work). */
const MANIFEST_LINUX = [
  'set -e; t=$(mktemp); m=$(mktemp -d); trap \'rm -rf "$t" "$m" "$2.new"\' EXIT',
  'cat "$1" > "$t"; printf "%s  %s\\n" "$0" "$t" | sha256sum -c - >/dev/null',
  'tar xzf "$t" -C "$m"',
  NAMES,
  'nm "$m" "$3" _diag',
  LIST,
  '(ls_tree "$m" "$3") > "$2.new"; chmod 644 "$2.new"; mv -f "$2.new" "$2"',
].join('\n');

/** PRECHECK for Linux ($0 the folder, $1 its _work): no symlinked folder, mount point, odd name or hard link. Fails closed. */
const PRECHECK_LINUX = [
  'r=$0; w=$1',
  NAMES,
  '[ -d "$r" ] && [ ! -L "$r" ] || { echo "$r is not a folder" >&2; exit 1; }',
  'rd=$(stat -c %d "$r") || exit 1; pd=$(stat -c %d "$r/..") || exit 1',
  '[ "$rd" = "$pd" ] || { echo "$r is a mount point" >&2; exit 1; }',
  'devs=$(find "$r" -xdev \\( -path "$r/$w" -o -path "$r/_diag" \\) -prune -o -printf "%D\\n") || exit 1',
  'odd=$(printf "%s\\n" "$devs" | grep -vx "$rd")',
  '[ -z "$odd" ] || { echo "$r holds a mount point" >&2; exit 1; }',
  'nm "$r" "$w" _diag || exit 1',
  'out=$(find "$r" \\( -path "$r/$w" -o -path "$r/_diag" \\) -prune -o ! -type d -links +1 -print) || exit 1',
  '[ -z "$out" ] || { echo "$out has more than one link" >&2; exit 1; }',
].join('\n');

/** CLEAN for Linux ($0 the folder, $1 its _work, $2 the record): a changed, extra or missing entry refuses the lock. */
const CLEAN_LINUX = [
  'r=$0; w=$1; m=$2',
  '[ -f "$m" ] && [ ! -L "$m" ] || { echo "$m: no record of the runner tarball" >&2; exit 1; }',
  `for f in ${STATE.join(' ')}; do if [ -L "$r/$f" ] || { [ -e "$r/$f" ] && [ ! -f "$r/$f" ]; }; then echo "$r/$f is not a plain file" >&2; exit 1; fi; done`,
  LIST,
  'out=$(ls_tree "$r" "$w") || exit 1',
  'printf "%s\\n" "$out" | diff "$m" - >&2 || { echo "the folder is not the runner tarball\'s" >&2; exit 1; }',
].join('\n');

/** Nothing of the unit ($0) runs: any state but inactive or failed, or no answer at all, refuses. */
const GONE_LINUX = 's=$(systemctl is-active "$0"); case "$s" in inactive|failed) ;; *) echo "$0 is $s" >&2; exit 1;; esac';
const GONE_USER_LINUX = 'u=$(id -u "$0") || exit 1; s=$(systemctl is-active "user@$u.service"); case "$s" in inactive|failed) ;; *) echo "user@$u is $s" >&2; exit 1;; esac';
const STOPUSER = 'u=$(id -u "$0") && systemctl stop "user@$u.service"';
const ATJOBS_LINUX = '[ ! -d /var/spool/cron/atjobs ] || find /var/spool/cron/atjobs -type f -user "$0" -exec rm -f {} +';

function linuxCommands(plan, name, step, ctx) {
  const r = plan.host[name];
  const root = (tool, ...argv) => ({ argv: [SUDO, '-n', ENV, '-i', `PATH=${SYSTEM_PATH}`, absoluteTool(tool, true), ...argv] });
  const as = (...argv) => ({ argv: [SUDO, '-n', '-u', r.user, '-H', ...argv.map((a, i) => (i === 0 ? absoluteTool(a, true) : a))] });
  const sh = (dir, script, ...argv) => as('env', `PATH=${CONFIG_PATH}`, '/bin/sh', '-c', `cd "$0" && ${script}`, dir, ...argv);
  const dirOf = (p) => p.replace(/\/[^/]*$/, '');
  const folder = (...d) => root('install', '-d', '-m', '755', '-o', 'root', '-g', 'root', ...d);
  const unit = `${r.service.label}.service`;
  const stop = () => ({ ...root('systemctl', 'stop', unit), tolerate: true });
  // Nothing of the account runs before its folder changes hands: the unit stopped, its crontab, at jobs and user
  // manager gone, its processes killed.
  const still = () => [stop(), root('/bin/sh', '-c', REAP, r.user), root('/bin/sh', '-c', GONE_LINUX, unit), root('/bin/sh', '-c', GONE_USER_LINUX, r.user)];
  const quiesce = () => [
    stop(),
    { ...root('crontab', '-u', r.user, '-r'), tolerate: true },
    { ...root('loginctl', 'disable-linger', r.user), tolerate: true },
    { ...root('loginctl', 'terminate-user', r.user), tolerate: true },
    { ...root('/bin/sh', '-c', STOPUSER, r.user), tolerate: true },
    root('/bin/sh', '-c', ATJOBS_LINUX, r.user),
    ...still().slice(1),
  ];
  const put = (sha, staged, dest, mode) => [
    root('/bin/sh', '-c', CHECK_LINUX, sha, staged),
    root('install', '-m', mode, '-o', 'root', '-g', 'root', staged, `${dest}.new`),
    root('/bin/sh', '-c', `${CHECK_LINUX} || { rm -f "$1"; exit 1; }`, sha, `${dest}.new`),
    root('mv', '-f', `${dest}.new`, dest),
  ];
  if (step === 'hook') return [folder(dirOf(r.hook.path)), ...put(r.hook.sha256, `${ctx.stage}/job-started.sh`, r.hook.path, r.hook.mode)];
  const manifest = `${dirOf(r.dir)}/tree.list`;
  const keep = `${r.dir}/${r.work}`;
  const diag = `${r.dir}/_diag`;
  // Everything in the folder but the two the account writes. find recurses and each entry is named: GNU chmod and
  // chown -R would follow a link given to them, so neither recurses here, and chmod is never given a link.
  const inside = (...act) => root('find', r.dir, '-mindepth', '1', '(', '-path', keep, '-o', '-path', diag, ')', '-prune', '-o', ...act);
  const chown = (owner) => inside('-exec', 'chown', '-h', owner, '{}', '+');
  const chmod = (mode) => inside('!', '-type', 'l', '-exec', 'chmod', mode, '{}', '+');
  switch (step) {
    case 'account': {
      const a = plan.accounts.find((x) => x.login === r.user);
      const uid = String(ctx.uids[a.login]);
      return [
        root('/bin/sh', '-c', GROUP_FREE_LINUX, a.group),
        root('groupadd', '--gid', uid, a.group),
        // useradd leaves the password locked; no supplementary group, so never sudo's.
        root('useradd', '--uid', uid, '--gid', a.group, '--home-dir', a.home, '--create-home', '--shell', '/usr/sbin/nologin', a.login),
        root('install', '-d', '-m', a.mode, '-o', a.login, '-g', a.group, a.home),
      ];
    }
    case 'install-as':
      return [
        ...quiesce(),
        folder(dirOf(dirOf(r.dir)), dirOf(r.dir)),
        root('install', '-d', '-m', '750', '-o', r.user, '-g', r.group, r.dir),
        root('/bin/sh', '-c', TAR_LINUX, r.download.sha256, `${ctx.stage}/runner.tar.gz`, r.user, r.dir),
        root('/bin/sh', '-c', MANIFEST_LINUX, r.download.sha256, `${ctx.stage}/runner.tar.gz`, manifest, r.work),
      ];
    case 'unregister-as':
      return [...still(), { ...sh(r.dir, `${TOKEN_IN} && exec ./config.sh remove`), token: true }];
    case 'register-as':
      return [...still(), { ...sh(r.dir, `${TOKEN_IN} && exec ./config.sh "$@"`, ...registerArgs(plan, name), '--disableupdate'), token: true }];
    case 'unlock':
      return [
        ...quiesce(),
        root('/bin/sh', '-c', PRECHECK_LINUX, r.dir, r.work),
        chown(`${r.user}:${r.group}`),
        root('chown', '-h', `${r.user}:${r.group}`, r.dir),
      ];
    case 'lock':
      // The order of the Mac's lock: closed to root first, checked, then the group reads it, and the folder last.
      return [
        ...quiesce(),
        root('chown', '-h', 'root:root', r.dir),
        root('chmod', '700', r.dir),
        root('/bin/sh', '-c', PRECHECK_LINUX, r.dir, r.work),
        chown('root:root'),
        chmod('go-rwx,ug-s'),
        root('/bin/sh', '-c', UNLINK, keep, diag),
        // config.sh writes a svc.sh a person might run as root: it is not kept.
        root('rm', '-f', `${r.dir}/svc.sh`),
        root('/bin/sh', '-c', CLEAN_LINUX, r.dir, r.work, manifest),
        root('/bin/sh', '-c', WRITEPATH, r.dir, r.path),
        root('/bin/sh', '-c', ENVCHECK, r.dir, r.path),
        chown(`root:${r.group}`),
        chmod('u=rwX,g=rX,o='),
        root('/bin/sh', '-c', MAKE, r.user, r.group, keep, diag),
        root('chmod', '750', r.dir),
        root('chown', '-h', `root:${r.group}`, r.dir),
      ];
    case 'daemon':
      return [
        // The quiesce turned the account's user manager off; its daemons come back with it, so what runs in it (rootless podman's socket) does too.
        ...(plan.accounts?.find((x) => x.login === r.user)?.linger ? [root('loginctl', 'enable-linger', r.user)] : []),
        ...put(r.service.sha256, `${ctx.stage}/unit`, r.service.path, '644'),
        root('systemctl', 'daemon-reload'),
        root('systemctl', 'enable', unit),
        root('systemctl', 'restart', unit),
      ];
    case 'remove-daemon':
      return [...quiesce(), { ...root('systemctl', 'disable', unit), tolerate: true }, root('rm', '-f', r.service.path), root('systemctl', 'daemon-reload')];
  }
  return [];
}

// Everything that runs as root names its sudo, its env and its tool by absolute path, under a cleared environment with the system's PATH: a `sudo`, `shasum` or `install` in a
// folder the applier (and so a pull request's job) can write must not decide what root runs. Inside the scripts, bare tool names resolve on that PATH alone.
const macRoot = (tool, ...argv) => ({ argv: [SUDO, '-n', ENV, '-i', `PATH=${SYSTEM_PATH}`, absoluteTool(tool), ...argv] });
/** A staged file made root's at `dest`: checked as staged, installed beside, checked as installed, then moved into place. */
const macPut = (sha, staged, dest, mode, extra = () => []) => [
  macRoot('/bin/sh', '-c', CHECK, sha, staged),
  macRoot('install', '-m', mode, '-o', 'root', '-g', 'wheel', staged, `${dest}.new`),
  macRoot('/bin/sh', '-c', `printf "%s  %s\\n" "$0" "$1" | shasum -a 256 -c - >/dev/null || { rm -f "$1"; exit 1; }`, sha, `${dest}.new`),
  ...extra(`${dest}.new`),
  macRoot('mv', '-f', `${dest}.new`, dest),
];

/**
 * The packet filter's step (`plan.pf`): its rules and the LaunchDaemon that loads them at boot, as the plan renders them (staged as `rules` and `plist`), both root:wheel 644. The rules are installed
 * beside their place and parsed there (pfctl -n) before they replace the good file; they are loaded now by the daemon's own command (pfctl -E -a, whose result is checked here, unlike
 * launchctl's), then each account's uid is looked for in the loaded rules, so a load that did not take fails the step; the daemon loads the same file at boot.
 */
function pfCommands(plan, ctx) {
  const { rules, daemon, anchor } = plan.pf;
  const dir = (p) => p.replace(/\/[^/]*$/, '');
  const loaded = plan.pf.accounts.filter((l) => ctx.uids?.[l] !== undefined).map((l) =>
    macRoot('/bin/sh', '-c', 'pfctl -a "$0" -sr 2>/dev/null | grep "user = $1" | grep -q "port $2:$3"', anchor, String(ctx.uids[l]), String(plan.pf.ranges[l].from), String(plan.pf.ranges[l].to)));
  return [
    // The daemon first: an apply interrupted after this has no daemon loaded, so it is never taken for current (the files and the loaded ranges alone cannot tell a half-loaded filter).
    { ...macRoot('launchctl', 'bootout', `system/${daemon.label}`), tolerate: true },
    macRoot('install', '-d', '-m', '755', '-o', 'root', '-g', 'wheel', dir(rules.path)),
    ...macPut(rules.sha256, `${ctx.stage}/rules`, rules.path, rules.mode, (p) => [macRoot('pfctl', '-n', '-a', anchor, '-f', p)]),
    ...macPut(daemon.sha256, `${ctx.stage}/plist`, daemon.path, daemon.mode),
    macRoot('pfctl', '-E', '-a', anchor, '-f', rules.path),
    ...loaded,
    macRoot('launchctl', 'bootstrap', 'system', daemon.path),
  ];
}

export function stepCommands(plan, name, step, ctx) {
  if (step === 'pf') return pfCommands(plan, ctx);
  if (plan.service === 'systemd') return linuxCommands(plan, name, step, ctx);
  // `as`: the account a daemon is stopped as, when it is not the one the plan names (a runner moved off it).
  const r = ctx.as ? { ...plan.host[name], user: ctx.as } : plan.host[name];
  const root = macRoot;
  const as = (...argv) => ({ argv: [SUDO, '-n', '-u', r.user, '-H', ...argv.map((a, i) => (i === 0 ? absoluteTool(a) : a))] });
  const dirOf = (p) => p.replace(/\/[^/]*$/, '');
  const sh = (dir, script, ...argv) => as('env', `PATH=${CONFIG_PATH}`, '/bin/sh', '-c', `cd "$0" && ${script}`, dir, ...argv);
  const bootout = () => ({ ...root('launchctl', 'bootout', `system/${r.service.label}`), tolerate: true });
  // Nothing of the account runs, and nothing can start, before its folder changes hands (REAP): the daemon out (and
  // proven out), its crontab and at jobs gone, its user and gui domains booted out (and proven empty), its
  // processes killed.
  const quiesce = () => [
    bootout(),
    { ...root('crontab', '-u', r.user, '-r'), tolerate: true },
    { ...root('/bin/sh', '-c', BOOTDOM, r.user, 'user'), tolerate: true },
    { ...root('/bin/sh', '-c', BOOTDOM, r.user, 'gui'), tolerate: true },
    root('/bin/sh', '-c', ATJOBS, r.user),
    root('/bin/sh', '-c', REAP, r.user),
    root('/bin/sh', '-c', GONE, r.service.label),
    root('/bin/sh', '-c', GONE_USER, r.user),
  ];
  const manifest = `${dirOf(r.dir)}/tree.mtree`;
  // The account's, again, before it is asked to act as a registered runner: its daemon out, nothing of it running, no service of its.
  const still = () => [bootout(), root('/bin/sh', '-c', REAP, r.user), root('/bin/sh', '-c', GONE, r.service.label), root('/bin/sh', '-c', GONE_USER, r.user)];
  const put = macPut;
  const keep = `${r.dir}/${r.work}`;
  // What is in the folder but the two the account writes.
  const rest = [r.dir, '-mindepth', '1', '-maxdepth', '1', '!', '-name', r.work, '!', '-name', '_diag', '-exec'];
  // No ACL and no flag on the folder or what is in it (outside _work and _diag): an ACL entry or an immutable flag
  // would outlive the chowns and chmods; none left is then checked. find recurses (it never follows a link) and
  // each entry gets the non-recursive -h form: chmod and chflags refuse -R with -h, and -R alone follows links.
  const strip = () => [
    root('chmod', '-N', r.dir),
    root('chflags', '-h', '0', r.dir),
    ...['chmod -h -N', 'chflags -h 0'].map((c) => root('find', r.dir, '-mindepth', '1', '(', '-path', keep, '-o', '-path', `${r.dir}/_diag`, ')', '-prune', '-o', '-exec', ...c.split(' '), '{}', '+')),
    root('/bin/sh', '-c', ACLCHECK, r.dir, r.work),
  ];
  switch (step) {
    case 'account': {
      const a = plan.accounts.find((x) => x.login === r.user);
      const u = `/Users/${a.login}`;
      const g = `/Groups/${a.group}`;
      const uid = String(ctx.uids[a.login]);
      return [
        root('/bin/sh', '-c', GROUP_FREE, a.group),
        // A group of its own (its gid is its uid): what the group may read, no other account can.
        ...[
          ['-create', g],
          ['-create', g, 'RealName', `Pronto runner (${a.login})`],
          ['-create', g, 'PrimaryGroupID', uid],
          ['-create', g, 'Password', '*'],
          ['-create', u],
          ['-create', u, 'UserShell', '/bin/bash'],
          ['-create', u, 'RealName', `Pronto runner (${a.login})`],
          ['-create', u, 'UniqueID', uid],
          ['-create', u, 'PrimaryGroupID', uid],
          ['-create', u, 'NFSHomeDirectory', a.home],
          ['-create', u, 'IsHidden', '1'],
          // No password: no login, only a daemon or sudo -u gets in.
          ['-create', u, 'Password', '*'],
        ].map((args) => root('dscl', '.', ...args)),
        root('install', '-d', '-m', a.mode, '-o', a.login, '-g', a.group, a.home),
      ];
    }
    case 'install-as':
      // The folder is made by root, the account's while it is installed and registered (and locked after).
      return [
        ...quiesce(),
        root('install', '-d', '-m', '755', '-o', 'root', '-g', 'wheel', dirOf(r.dir)),
        root('install', '-d', '-m', '750', '-o', r.user, '-g', r.group, r.dir),
        root('/bin/sh', '-c', TAR, r.download.sha256, `${ctx.stage}/runner.tar.gz`, r.user, r.dir),
        // The tarball's tree (types, sha256s, links), kept in root's folder for the lock to hold the folder to.
        root('/bin/sh', '-c', MANIFEST, r.download.sha256, `${ctx.stage}/runner.tar.gz`, manifest, r.work),
      ];
    case 'unregister-as':
      return [...still(), { ...sh(r.dir, `${TOKEN_IN} && exec ./config.sh remove`), token: true }];
    case 'register-as':
      // The runner's own updater would rewrite its folder, which is root's: it is told not to.
      return [...still(), { ...sh(r.dir, `${TOKEN_IN} && exec ./config.sh "$@"`, ...registerArgs(plan, name), '--disableupdate'), token: true }];
    case 'unlock':
      // Nothing of the account runs while its folder is handed back (quiesce), and what is chowned is never followed
      // through a symlink (-h); _work and _diag are not touched. The subtree goes first and the folder last: the
      // folder is root:<group> 750, so the account's group can traverse it throughout, but nothing of the account
      // runs, and nothing in the folder is the account's before the folder is.
      return [
        ...quiesce(),
        root('/bin/sh', '-c', PRECHECK, r.dir, r.work),
        ...strip(),
        root('find', ...rest, 'chown', '-h', '-R', `${r.user}:${r.group}`, '{}', '+'),
        root('chown', '-h', `${r.user}:${r.group}`, r.dir),
      ];
    case 'lock':
      // Root's but for the folders its jobs write, and readable by the account's group alone (the listener only
      // reads .env, .path, .credentials*, bin/; it writes _work and _diag, the account's, mode 700). Nothing of the
      // account runs (quiesce) and the folder is root's, mode 700, before anything in it is read; nothing is
      // granted to the group until the tree has passed: PRECHECK (mounts, names, hard links, before a chown could
      // reach through one), the tree made root's and closed, a symlinked _work or _diag removed, the tree held to the
      // tarball's (CLEAN), .path written by root and checked with .env. Then the group may read it, _work and _diag
      // are made by root while the folder is still root's 700 (MAKE), and the folder is opened to the group last.
      return [
        ...quiesce(),
        root('chown', '-h', 'root:wheel', r.dir),
        root('chmod', '700', r.dir),
        root('/bin/sh', '-c', PRECHECK, r.dir, r.work),
        ...strip(),
        root('find', ...rest, 'chown', '-h', '-R', 'root:wheel', '{}', '+'),
        root('find', ...rest, 'chmod', '-R', 'go-rwx,ug-s', '{}', '+'),
        root('/bin/sh', '-c', UNLINK, keep, `${r.dir}/_diag`),
        root('/bin/sh', '-c', CLEAN, r.dir, r.work, manifest),
        root('/bin/sh', '-c', WRITEPATH, r.dir, r.path),
        root('/bin/sh', '-c', ENVCHECK, r.dir, r.path),
        root('find', ...rest, 'chown', '-h', '-R', `root:${r.group}`, '{}', '+'),
        root('find', ...rest, 'chmod', '-R', 'g+rX', '{}', '+'),
        root('/bin/sh', '-c', MAKE, r.user, r.group, keep, `${r.dir}/_diag`),
        root('chmod', '750', r.dir),
        root('chown', '-h', `root:${r.group}`, r.dir),
      ];
    case 'tools':
      // gh is the one pinned tool (the setup's versions.gh), checked as staged, as installed and for its links;
      // the rest of the trusted tools are the system's.
      return [
        root('install', '-d', '-m', '755', '-o', 'root', '-g', 'wheel', dirOf(r.tools.dir), r.tools.dir),
        ...put(r.tools.gh.binary, `${ctx.stage}/gh`, `${r.tools.dir}/gh`, '755', (p) => [root('/bin/sh', '-c', LINKS, p)]),
      ];
    case 'hook':
      return [root('install', '-d', '-m', '755', '-o', 'root', '-g', 'wheel', dirOf(r.hook.path)), ...put(r.hook.sha256, `${ctx.stage}/job-started.sh`, r.hook.path, r.hook.mode)];
    case 'daemon': {
      const logs = dirOf(r.service.plist.StandardOutPath);
      return [
        root('install', '-d', '-m', '755', '-o', 'root', '-g', 'wheel', dirOf(logs)),
        root('install', '-d', '-m', '755', '-o', 'root', '-g', 'wheel', logs),
        ...put(r.service.sha256, `${ctx.stage}/plist`, r.service.path, '644'),
        bootout(),
        root('launchctl', 'bootstrap', 'system', r.service.path),
      ];
    }
    // A runner left down on purpose (the filter was skipped): its daemon unloaded, so the next apply starts it.
    case 'unload-daemon':
      return [bootout()];
    case 'remove-daemon': {
      // A runner that is the applier's own again: the daemon it was, unloaded and its plist removed.
      const plist = `/Library/LaunchDaemons/${r.service.label}.plist`;
      // An account the machine does not have (`ctx.gone`: deleted, or planned and never created) has nothing to quiesce, and the commands that do would fail on it every time: the daemon is unloaded and its plist deleted, nothing else.
      if (ctx.gone) return [bootout(), root('rm', '-f', plist)];
      // Of an account's daemon, its account (when the plan still knows it) is quiesced too.
      return [...(r.user ? quiesce() : [bootout()]), root('rm', '-f', plist)];
    }
  }
  return [];
}

/** A word as a person types it: quoted unless it is plain. */
const quote = (a) => /^[A-Za-z0-9_./:=@%+,-]+$/.test(a) ? a : `'${a.replace(/'/g, "'\\''")}'`;

/** A command as a person types it: quoted, `sudo -n` as `sudo`, its token on stdin from `"$t"` (set by tokenHelp), its stdin from `cat`. */
export function shell(cmd) {
  const argv = cmd.argv;
  const feed = cmd.token ? "printf '%s\\n' \"$t\" | " : cmd.stdin ? `cat ${quote(cmd.stdin)} | ` : '';
  return `${feed}${argv.map(quote).join(' ')}${cmd.tolerate ? ' || true' : ''}`;
}

/** What a person runs first, to hold a registration token for the commands that read it. */
export const tokenHelp = (plan, name, kind) => `t=$(gh api -X POST ${plan.host[name].api}/${kind}-token --jq .token)`;

/**
 * A host runner's registration, from what runners.ts found: its .runner file (`runner`, parsed, or
 * null), its .path (`path`) and the labels GitHub holds for it (`labels`, null when gh can't say).
 * `none`, `current` (what the plan registers), or `stale` (registered otherwise: another repository,
 * name, work folder, PATH or labels).
 */
export function registration(plan, name, found) {
  const r = plan.host[name];
  if (!found.runner) return 'none';
  const f = Object.fromEntries(Object.entries(found.runner).map(([k, v]) => [k.toLowerCase(), v]));
  const same = f.agentname === name && f.githuburl === r.url && f.workfolder === r.work && (found.path ?? '').trim() === r.path;
  const labels = found.labels === null || r.labels.every((l) => found.labels.includes(l));
  return same && labels ? 'current' : 'stale';
}

/** config.sh's arguments for a host runner, the token left out: runners.ts adds it, never a file. */
export function registerArgs(plan, name) {
  const r = plan.host[name];
  return ['--unattended', '--url', r.url, '--name', name, '--labels', r.labels.join(','), '--work', r.work, '--replace'];
}

/**
 * config.sh as a command whose registration or removal token is its stdin, never an argument (another account could
 * read an argument with ps and register a runner of the same label): read into ACTIONS_RUNNER_INPUT_TOKEN, which
 * config.sh takes as --token.
 */
export const configCommand = (args) => ['/bin/sh', '-c', `${TOKEN_IN} && exec ./config.sh "$@"`, 'sh', ...args];

/** What a person runs when gh can't fetch the registration token (no admin on the repository). */
export function registerHelp(plan, name) {
  const r = plan.host[name];
  return [
    `A registration token for ${r.url.replace('https://github.com/', '')} needs admin on it. With a gh login that has it:`,
    `cd ${quote(r.dir)} && gh api -X POST ${r.api}/registration-token --jq .token | ( ${TOKEN_IN} && ./config.sh ${registerArgs(plan, name).join(' ')} )`,
  ];
}
