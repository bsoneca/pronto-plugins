// node/host/dapr-heal.sh run by bash on a stand-in kubectl (tests/unit/daprheal.cue): the pods the node's API says, the
// injector's ready replicas, each ReplicaSet's owner and the rolls made earlier are given; what comes back is the exit code, what
// it said, and the workloads the script asked kubectl to roll. Nothing here touches a cluster.

const here = new URL('.', import.meta.url).pathname;
const script = `${here}../../node/host/dapr-heal.sh`;
// A uid as Kubernetes writes one (36 characters, hex and dashes), the same for a name every time.
const uidOf = (name) => { let h = 0n; for (const c of name) h = (h * 131n + BigInt(c.charCodeAt(0))) % (1n << 128n); const x = h.toString(16).padStart(32, '0'); return `${x.slice(0, 8)}-${x.slice(8, 12)}-${x.slice(12, 16)}-${x.slice(16, 20)}-${x.slice(20)}`; };
const ATTEMPT = '20260101T000000Z-1';
// A template token's identity as the script digests it: the filter is the script's, the template the stand-in kubectl serves for the token.
const digestOf = (token) => {
  const f = Deno.makeTempFileSync();
  try {
    Deno.writeTextFileSync(f, JSON.stringify({ spec: { template: { metadata: { annotations: { 'dapr.io/enabled': 'true' } }, spec: { containers: [{ name: token, image: 'i' }] } } } }));
    const r = new Deno.Command('sh', { args: ['-c', `jq -ceS --arg a pronto.dev/dapr-heal-attempt '.spec.template | select(type == "object") | del(.metadata.annotations[$a])' <"$1" | cksum | awk '{ print $1 "-" $2 }'`, 'sh', f], stdout: 'piped' }).outputSync();
    return new TextDecoder().decode(r.stdout).trim();
  } finally { Deno.removeSync(f); }
};
const iso = (ms) => new Date(ms).toISOString().replace(/\.\d+Z$/, 'Z');

/**
 * Options: `pods`, [{ns, name, owner, containers, init, phase = Running, deleting, ageSec = 3600}]; `injector`, the injector's ready
 * replicas as kubectl prints them ("1", "" for none); `rs`, {"ns/replicaset": "Deployment/name"}; `marks`, {"ns.Deployment.name":
 * minutes since it was rolled}; `failRoll`, workloads whose roll fails; `args`; `cooldown`, `grace`; `namespaces`, the ones swept (aprende and bonk); `failRs`, every ReplicaSet read fails; `readonlyState`, the marks' folder cannot be written; `rollError`, what a failed restart says; `noStateDir`, there is none yet (`stateCreated` says whether the run made it); `attempt`, {"ns/Kind/name": the attempt id the workload's template carries, null for none} (default: `a1` for a workload with a mark, so the mark landed); `markPods`, {mark name: [names of the pods its attempt covered]} (default: every pod given); `failGrep`, the script's grep fails; `oldMarks`, {name: minutes} marks of the older format (empty); `markAttempt`, {name: the id its mark holds}; `markIsDir`, mark names that cannot be read (mode 000); `generation`, {"ns/Kind/name": the workload's generation (default 7)}; `markGeneration`, {mark name: the generation its mark acknowledges, null for none (default 7)}; `patchGeneration` (8), what a patch answers; `rollout`, {"ns/Kind/name": "pending" | "surge" | "gone" | "unreadable"} for the status read that confirms recovery; `lockError`, flock fails for another reason; `lockHeld`, another sweep holds the lock (`lockAge`, minutes since the lock file was written: the holder's start; with no `lockHeld` the lock is free and the sweep takes it; `strayTmp`, names of leftover temporary marks in the state folder; `syncFails`, sync of files fails (an I/O error), a plain sync works; `syncFolderFails`, sync fails for the state folder alone; `syncPlain`, sync takes no file arguments (BSD's); a pod's `uid` overrides its own; `syncs`, what the sweep flushed; `markAges`, minutes since each mark was last written); `uidMismatch`, workloads whose live uid is not the owner reference's; `noDaprTemplate`, workloads whose template does not ask for a sidecar; `failLive`, workload reads fail; `failSort`, sort fails; `extraOut`, raw text the first namespace's pod list ends with (a forged line); `injectorError`, the injector read fails; `markAttempts`, {mark name: the attempts= its mark holds (none by default)}; `live`, {"ns/Kind/name": the pods the workload's selector names when the recovery is confirmed, "phase|containers" lines (default: two Running ones with daprd) or "unreadable" or "expressions"}; `template`, {"ns/Kind/name": a token that stands for the workload's pod template (default t1; a scale changes `generation` and not this)}; `markTemplate`, {mark name: the token its mark's template digest is of (default t1), null for a mark with no template: an attempt not acknowledged}; `markUid`, {mark name: the name its uid is made from (default: the workload's own), null for a mark with no uid}; `markLegacy`, mark names written as the version before the template and the uid were kept (a generation and no template or uid); `templateOrder`, "reverse" serves the template's keys the other way round; `noTemplate`, workloads that answer no pod template; `failJq`, jq cannot run; `failCksum`, cksum cannot run; `patchNoTemplate`, a patch lands and answers no pod template; `replicas`, {"ns/Kind/name": spec.replicas (default 2)}; a step of `again` may also say `rollback` (the attempt annotation is taken off, which moves the generation on) and `template`, {"ns/Kind/name": token} (the template changes, the generation does not); `again`, [{age, pods}]: more sweeps over the same state, each after `age` minutes (every mark's time moves back, the pods are the step's), the workload carrying what the earlier sweeps' patches wrote; `rounds`, what each sweep gave: its code and the workloads it rolled and the attempts its marks hold.
 */
export const run = ({ pods = [], injector = '1', rs = {}, marks = {}, failRoll = [], args = [], cooldown = 30, grace = 120, namespaces = ['aprende', 'bonk'], rollError = 'the server rejected our request', failRs = false, readonlyState = false, noStateDir = false, attempt = {}, markPods = {}, failGrep = false, oldMarks = {}, markAttempt = {}, markIsDir = [], lockHeld = false, lockError = false, lockAge, strayTmp = [], syncFails = false, syncFolderFails = false, syncPlain = false, generation = {}, markGeneration = {}, patchGeneration = '8', rollout = {}, uidMismatch = [], noDaprTemplate = [], failLive = false, failSort = false, injectorError = false, extraOut = '', live = {}, markAttempts = {}, template = {}, markTemplate = {}, markUid = {}, markLegacy = [], templateOrder = '', noTemplate = [], failJq = false, failCksum = false, patchNoTemplate = false, replicas = {}, again = [] } = {}) => {
  const dir = Deno.makeTempDirSync();
  try {
    const now = Date.now();
    const podLines = (list) => list.map((p) => [p.ns, p.name, p.phase ?? 'Running', p.deleting ? 'deleting' : '', (p.created ?? iso(now - (p.ageSec ?? 3600) * 1000)), (p.owner ? `${p.owner}@${p.ownerUid ?? uidOf(p.owner)}` : ''), [...(p.containers ?? ['app']), ...(p.init ?? [])].map((c) => `${c},`).join(''), p.uid ?? uidOf(`pod:${p.name}`)].join('|')).map((l) => `${l}\n`).join('');
    Deno.writeTextFileSync(`${dir}/pods`, podLines(pods));
    Deno.writeTextFileSync(`${dir}/injector`, injector);
    if (injectorError) Deno.writeTextFileSync(`${dir}/injectorerror`, '');
    if (failLive) Deno.writeTextFileSync(`${dir}/faillive`, '');
    Deno.writeTextFileSync(`${dir}/extra`, extraOut);
    Deno.writeTextFileSync(`${dir}/firstns`, namespaces[0]);
    for (const p of pods) if (p.owner && !p.owner.startsWith('ReplicaSet/')) Deno.writeTextFileSync(`${dir}/uid.${p.owner.replaceAll('/', '.')}`, uidOf(p.owner));
    Deno.writeTextFileSync(`${dir}/uidmismatch`, uidMismatch.map((w) => `${w}\n`).join(''));
    Deno.writeTextFileSync(`${dir}/nodapr`, noDaprTemplate.map((w) => `${w}\n`).join(''));
    for (const name of Object.keys(marks)) { const [n, kind, ...rest] = name.split('.'); const key = `${n}/${kind}/${rest.join('.')}`; if (!(key in attempt)) attempt[key] = markAttempt[name] ?? ATTEMPT; }
    for (const [w, n] of Object.entries(generation)) Deno.writeTextFileSync(`${dir}/gen.${w.replaceAll('/', '.')}`, String(n));
    for (const [w, st] of Object.entries(rollout)) Deno.writeTextFileSync(`${dir}/rollout.${w.replaceAll('/', '.')}`, st);
    for (const [w, v] of Object.entries(live)) {
      const [, ...wl] = w.split('/'); const own = uidOf(wl.join('/'));
      Deno.writeTextFileSync(`${dir}/live.${w.replaceAll('/', '.')}`, Array.isArray(v) ? v.map((l) => `${l.replaceAll('@OWN', `@${own}`)}\n`).join('') : v);
      Deno.writeTextFileSync(`${dir}/uid.${wl.join('.')}`, own);
    }
    Deno.writeTextFileSync(`${dir}/patchgen`, String(patchGeneration));
    for (const [w, t] of Object.entries(template)) Deno.writeTextFileSync(`${dir}/tmpl.${w.replaceAll('/', '.')}`, t);
    Deno.writeTextFileSync(`${dir}/notmpl`, noTemplate.map((w) => `${w}\n`).join(''));
    Deno.writeTextFileSync(`${dir}/order`, templateOrder);
    if (patchNoTemplate) Deno.writeTextFileSync(`${dir}/patchnotemplate`, '');
    for (const [w, n] of Object.entries(replicas)) Deno.writeTextFileSync(`${dir}/repl.${w.replaceAll('/', '.')}`, String(n));
    for (const [w, id] of Object.entries(attempt)) Deno.writeTextFileSync(`${dir}/attempt.${w.replaceAll('/', '.')}`, id ?? '');
    Deno.writeTextFileSync(`${dir}/fail`, failRoll.map((f) => `${f}\n`).join(''));
    Deno.writeTextFileSync(`${dir}/calls`, '');
    Deno.writeTextFileSync(`${dir}/rollerror`, rollError);
    if (failRs) Deno.writeTextFileSync(`${dir}/failrs`, '');
    for (const [k, v] of Object.entries(rs)) {
      Deno.writeTextFileSync(`${dir}/rs.${k.replace('/', '.')}`, `${uidOf(`ReplicaSet/${k.split('/')[1]}`)}|${v}@${uidOf(v)}`);
      Deno.writeTextFileSync(`${dir}/uid.${v.replaceAll('/', '.')}`, uidOf(v));
    }
    if (!noStateDir || Object.keys(marks).length) Deno.mkdirSync(`${dir}/state`);
    for (const [name, minutes] of Object.entries(marks)) {
      const at0 = now - minutes * 60000;
      const covered = (markPods[name] ?? pods.map((p) => p.name)).map((n) => uidOf(`pod:${n}`)).join(' ');
      const [, kind, ...wname] = name.split('.');
      const legacy = markLegacy.includes(name);
      const acked = markGeneration[name] !== null && markTemplate[name] !== null;
      const tmplLine = legacy || !acked ? '' : `template=${digestOf(markTemplate[name] ?? 't1')}\n`;
      const uidLine = legacy || markUid[name] === null ? '' : `uid=${uidOf(markUid[name] ?? `${kind}/${wname.join('.')}`)}\n`;
      Deno.writeTextFileSync(`${dir}/state/${name}`, `attempt=${markAttempt[name] ?? ATTEMPT}\npods=${covered}\ntime=${Math.floor(at0 / 1000)}\n${markAttempts[name] === undefined ? '' : `attempts=${markAttempts[name]}\n`}${uidLine}${tmplLine}${(markGeneration[name] === undefined ? '7' : markGeneration[name]) === null ? '' : `generation=${markGeneration[name] === undefined ? '7' : markGeneration[name]}\n`}`);
      const at = new Date(now - minutes * 60000);
      Deno.utimeSync(`${dir}/state/${name}`, at, at);
    }
    for (const [name, minutes] of Object.entries(oldMarks)) {
      if (!noStateDir) { try { Deno.mkdirSync(`${dir}/state`); } catch { /* there */ } }
      Deno.writeTextFileSync(`${dir}/state/${name}`, '');
      const at = new Date(now - minutes * 60000);
      Deno.utimeSync(`${dir}/state/${name}`, at, at);
    }
    for (const name of markIsDir) { try { Deno.mkdirSync(`${dir}/state`); } catch { /* there */ } Deno.writeTextFileSync(`${dir}/state/${name}`, 'attempt=x\npods=\n'); Deno.chmodSync(`${dir}/state/${name}`, 0o000); }
    Deno.writeTextFileSync(`${dir}/kubectl`, `#!/bin/bash
d=$(dirname "$0")
PATH=/usr/bin:/bin
echo "$*" >>"$d/calls"
# The workload as the API answers it: its uid, and a pod template that asks for the sidecar (when it does) and carries the attempt (when it has one).
wljson() { # key uid dapr attempt
  local kk tm g r
  kk=$(echo "$1" | tr / .); tm=t1; if [ -e "$d/tmpl.$kk" ]; then tm=$(cat "$d/tmpl.$kk"); fi
  g=7; if [ -e "$d/gen.$kk" ]; then g=$(cat "$d/gen.$kk"); fi
  r=2; if [ -e "$d/repl.$kk" ]; then r=$(cat "$d/repl.$kk"); fi
  if grep -qxF "$1" "$d/notmpl"; then jq -nc --arg uid "$2" --argjson g "$g" '{metadata: {uid: $uid, generation: $g}, spec: {}}'; return; fi
  if [ -e "$d/patchnotemplate" ] && [ -n "$5" ]; then jq -nc --arg uid "$2" --argjson g "$g" '{metadata: {uid: $uid, generation: $g}, spec: {}}'; return; fi
  jq -nc --arg uid "$2" --arg dapr "$3" --arg at "$4" --arg tm "$tm" --argjson g "$g" --argjson r "$r" --arg order "$(cat "$d/order")" '
    ({} | if $dapr != "" then .["dapr.io/enabled"] = $dapr else . end | if $at != "" then .["pronto.dev/dapr-heal-attempt"] = $at else . end) as $a
    | {metadata: {uid: $uid, generation: $g}, spec: {replicas: $r, template: {metadata: {annotations: $a}, spec: {containers: [{name: $tm, image: "i"}]}}}}
    | if $order == "reverse" then .spec.template |= (.metadata.annotations |= (to_entries | reverse | from_entries) | to_entries | reverse | from_entries) else . end'
}
case "$*" in
  *"get pods -l "*) sel=$(echo "$*" | sed -E 's/.* -l ([^ ]+) .*/\\1/'); kk=$(echo "$sel" | sed -E 's/^app=//'); f="$d/live.$kk"
    if [ -e "$f" ]; then if [ "$(cat "$f")" = unreadable ]; then echo "the server is not answering" >&2; exit 1; fi; awk -F'|' 'NF==2{print $0"|ReplicaSet@x";next}{print}' "$f"; else printf 'Running|app,daprd,|ReplicaSet@x\\nRunning|app,daprd,|ReplicaSet@x\\n'; fi ;;
  *"get pods"*) n=$(echo "$*" | sed -E 's/.*-n ([^ ]+) get pods.*/\\1/'); grep "^$n|" "$d/pods" || true; if [ "$n" = "$(cat "$d/firstns")" ]; then cat "$d/extra"; fi ;;
  *"-n dapr-system get deployment dapr-sidecar-injector"*) if [ -e "$d/injectorerror" ]; then echo "forbidden" >&2; exit 1; fi; printf '%s' "$(cat "$d/injector")" ;;
  *" get Deployment/"* | *" get StatefulSet/"* | *" get DaemonSet/"*)
    ns=$(echo "$*" | sed -E 's/.*-n ([^ ]+) get .*/\\1/'); w=$(echo "$*" | sed -E 's/.* get ([^ ]+) -o.*/\\1/'); key="$ns/$w"; kk=$(echo "$key" | tr / .)
    case "$*" in
      *matchLabels*) lf="$d/live.$kk"; wu=$(cat "$d/uid.$(echo "$w" | tr / .)" 2>/dev/null); if [ -e "$lf" ] && [ "$(cat "$lf")" = expressions ]; then printf '%s|(expressions)' "$wu"; else printf '%s|app=%s,' "$wu" "$kk"; fi; exit 0 ;;
      *observedGeneration*)
        case "$*" in *.spec.updateStrategy.type*) ;; *) echo "the stand-in answers a status read only when it names .spec.updateStrategy.type" >&2; exit 9 ;; esac
        # generation|observed|replicas|ready|updated|desired|numberReady|updatedScheduled|counted|currentScheduled|available|numberAvailable|currentRevision|updateRevision|strategy
        f() { local IFS='|'; printf '%s' "$*"; }
        st=ok; if [ -e "$d/rollout.$kk" ]; then st=$(cat "$d/rollout.$kk"); fi
        case "$st" in
          gone) echo 'Error from server (NotFound): deployments.apps "x" not found' >&2; exit 1 ;;
          unreadable) echo 'Unable to connect to the server' >&2; exit 1 ;;
          surge) f 7 7 2 2 2 "" "" "" 3 "" 2 "" r1 r1 RollingUpdate ;;
          oldready) f 7 7 2 3 2 "" "" "" 3 "" 3 "" r1 r1 RollingUpdate ;;
          unavailable) f 7 7 2 2 2 "" "" "" 2 "" 1 "" r1 r1 RollingUpdate ;;
          revisions) f 7 7 2 2 2 "" "" "" 2 "" 2 "" r1 r2 RollingUpdate ;;
          ondelete) f 7 7 2 2 2 "" "" "" 2 "" 2 "" r1 r2 OnDelete ;;
          stsnoavail) f 7 7 2 2 2 "" "" "" 2 "" "" "" r1 r1 RollingUpdate ;;
          dsok) f 7 7 "" "" "" 2 2 2 "" 2 "" 2 "" "" "" ;;
          dsunavailable) f 7 7 "" "" "" 2 2 2 "" 2 "" 1 "" "" "" ;;
          pending) f 7 6 2 1 1 "" "" "" 1 "" 1 "" r1 r1 RollingUpdate ;;
          *) f 7 7 2 2 2 "" "" "" 2 "" 2 "" r1 r1 RollingUpdate ;;
        esac
        exit 0 ;;
    esac
    if [ -e "$d/faillive" ]; then echo "the server is not answering" >&2; exit 1; fi
    uid=$(cat "$d/uid.$(echo "$w" | tr / .)" 2>/dev/null); if grep -qxF "$key" "$d/uidmismatch"; then uid=00000000-0000-0000-0000-000000000000; fi
    dapr=true; if grep -qxF "$key" "$d/nodapr"; then dapr=; fi
    r="$d/attempt.$kk"; if [ -e "$r" ]; then at=$(cat "$r"); else at=; fi
    g=7; if [ -e "$d/gen.$kk" ]; then g=$(cat "$d/gen.$kk"); fi
    case "$*" in *metadata.generation*) printf '%s|%s|%s|%s' "$uid" "$dapr" "$at" "$g"; exit 0 ;; esac
    wljson "$key" "$uid" "$dapr" "$at" ;;
  *" get replicaset/"*) if [ -e "$d/failrs" ]; then echo "the server is not answering" >&2; exit 1; fi; printf '%s' "$(cat "$d/rs.$(echo "$*" | sed -E 's#.*-n ([^ ]+) get replicaset/([^ ]+) .*#\\1.\\2#')" 2>/dev/null)" ;;
  *" patch "*) w=$(echo "$*" | sed -E 's/.*-n ([^ ]+) patch ([^ ]+) .*/\\1\\/\\2/'); id=$(echo "$*" | sed -E 's/.*dapr-heal-attempt":"([^"]*)".*/\\1/'); if grep -qxF "$w" "$d/fail"; then cat "$d/rollerror" >&2; exit 1; fi; echo "$w" >>"$d/rolled"; echo "$w $id" >>"$d/patched"
    case "$*" in *metadata.generation*) cat "$d/patchgen" ;; *) kk=$(echo "$w" | tr / .); echo "$id" >"$d/attempt.$kk"; g=7; if [ -e "$d/gen.$kk" ]; then g=$(cat "$d/gen.$kk"); fi; echo $((g + 1)) >"$d/gen.$kk"; dp=true; if grep -qxF "$w" "$d/nodapr"; then dp=; fi
      wljson "$w" "$(cat "$d/uid.$(echo "$w" | cut -d/ -f2- | tr / .)" 2>/dev/null)" "$dp" "$id" patched ;; esac ;;
  *) echo "unexpected: $*" >&2; exit 9 ;;
esac
`);
    Deno.chmodSync(`${dir}/kubectl`, 0o755);
    Deno.mkdirSync(`${dir}/bin`);
    // The probe is `sync --help`, which the stand-in answers; a sync that takes no files (BSD's) refuses any argument, one whose files fail answers an I/O error.
    Deno.writeTextFileSync(`${dir}/bin/sync`, `#!/bin/sh\n[ "$1" = --help ] && { ${syncPlain ? 'echo "usage: sync"' : 'echo "Usage: sync [OPTION] [FILE]..."'}; exit 0; }\n${syncPlain ? '[ $# -eq 0 ] || exit 64\n' : ''}echo "$*" >>${dir}/sync.log\n${syncFails ? '[ $# -eq 0 ] || { echo "sync: error syncing: Input/output error" >&2; exit 1; }\n' : ''}${syncFolderFails ? 'for a; do [ "$a" = "' + dir + '/state" ] && { echo "sync: error syncing the folder" >&2; exit 1; }; done\nexit 0\n' : ''}`); Deno.chmodSync(`${dir}/bin/sync`, 0o755);
    if (lockHeld || lockError || lockAge !== undefined) { Deno.writeTextFileSync(`${dir}/bin/flock`, `#!/bin/sh\nexit ${lockHeld ? 200 : lockError ? 1 : 0}\n`); Deno.chmodSync(`${dir}/bin/flock`, 0o755); }
    if (lockAge !== undefined) { Deno.writeTextFileSync(`${dir}/state.lock`, ''); const at = new Date(now - lockAge * 60000); Deno.utimeSync(`${dir}/state.lock`, at, at); }
    for (const name of strayTmp) { try { Deno.mkdirSync(`${dir}/state`); } catch { /* there */ } Deno.writeTextFileSync(`${dir}/state/${name}`, 'attempt=\n'); }
    if (failCksum) { Deno.writeTextFileSync(`${dir}/bin/cksum`, '#!/bin/sh\nexit 127\n'); Deno.chmodSync(`${dir}/bin/cksum`, 0o755); }
    if (failJq) { Deno.writeTextFileSync(`${dir}/bin/jq`, '#!/bin/sh\nexit 127\n'); Deno.chmodSync(`${dir}/bin/jq`, 0o755); }
    if (failGrep) { Deno.writeTextFileSync(`${dir}/bin/grep`, '#!/bin/sh\ncase " $* " in *" -- "*|*" -c "*) exit 2 ;; esac\nexec /usr/bin/grep "$@"\n'); Deno.chmodSync(`${dir}/bin/grep`, 0o755); }
    if (failSort) { Deno.writeTextFileSync(`${dir}/bin/sort`, '#!/bin/sh\nexit 2\n'); Deno.chmodSync(`${dir}/bin/sort`, 0o755); }
    Deno.writeTextFileSync(`${dir}/env`, `KUBECTL='${dir}/kubectl'\nNAMESPACES='${namespaces.join(' ')}'\nGRACE_SECONDS=${grace}\nCOOLDOWN_MINUTES=${cooldown}\n`);
    if (readonlyState) Deno.chmodSync(`${dir}/state`, 0o555);
    const sweep = () => new Deno.Command('bash', {
      args: [script, ...args], stdout: 'piped', stderr: 'piped',
      env: { DAPR_HEAL_ENV: `${dir}/env`, DAPR_HEAL_STATE: `${dir}/state`, PATH: `${dir}/bin:/usr/bin:/bin` },
    }).outputSync();
    const rolledNow = () => { try { const l = Deno.readTextFileSync(`${dir}/rolled`).trim().split('\n'); Deno.removeSync(`${dir}/rolled`); return l; } catch { return []; } };
    const attemptsNow = () => { const o = {}; try { for (const e of Deno.readDirSync(`${dir}/state`)) { if (e.name.startsWith('.')) continue; try { o[e.name] = Number((Deno.readTextFileSync(`${dir}/state/${e.name}`).match(/^attempts=(\d+)$/m) ?? [])[1]); } catch { /* unreadable */ } } } catch { /* none */ } return o; };
    let r = sweep();
    const dec = new TextDecoder();
    const rounds = [];
    for (const step of again) {
      rounds.push({ code: r.code, rolled: rolledNow(), attempts: attemptsNow() });
      // Time passes: each mark's own time and its file's move back, and the pods are the step's.
      for (const e of Deno.readDirSync(`${dir}/state`)) {
        if (e.name.startsWith('.')) continue;
        const f = `${dir}/state/${e.name}`;
        Deno.writeTextFileSync(f, Deno.readTextFileSync(f).replace(/^time=(\d+)$/m, (_, t) => `time=${Number(t) - step.age * 60}`));
        const at = new Date(Date.now() - step.age * 60000); Deno.utimeSync(f, at, at);
      }
      Deno.writeTextFileSync(`${dir}/pods`, podLines(step.pods ?? pods));
      for (const [w, t] of Object.entries(step.template ?? {})) Deno.writeTextFileSync(`${dir}/tmpl.${w.replaceAll('/', '.')}`, t);
      if (step.rollback) {
        for (const e of Deno.readDirSync(dir)) {
          if (!e.name.startsWith('attempt.')) continue;
          Deno.removeSync(`${dir}/${e.name}`);
          const gf = `${dir}/gen.${e.name.slice(8)}`;
          let g = 7; try { g = Number(Deno.readTextFileSync(gf)); } catch { /* default */ }
          Deno.writeTextFileSync(gf, String(g + 1));
        }
      }
      r = sweep();
    }
    let rolled = [];
    try { rolled = Deno.readTextFileSync(`${dir}/rolled`).trim().split('\n'); } catch { /* none rolled */ }
    const ids = {};
    try { for (const l of Deno.readTextFileSync(`${dir}/patched`).trim().split('\n')) { const [w, id] = l.split(' '); ids[w] = id; } } catch { /* none */ }
    const markText = {};
    const marked = [];
    let syncs = [];
    try { syncs = Deno.readTextFileSync(`${dir}/sync.log`).trim().split('\n').map((l) => l.replace(dir, '<dir>')); } catch { /* none */ }
    for (const name of markIsDir) { try { Deno.chmodSync(`${dir}/state/${name}`, 0o600); } catch { /* gone */ } }
    if (readonlyState) Deno.chmodSync(`${dir}/state`, 0o755);
    let stateCreated = false;
    let lockMinutes = null;
    try { lockMinutes = Math.round((Date.now() - Deno.statSync(`${dir}/state.lock`).mtime.getTime()) / 60000); } catch { /* no lock file */ }
    const markAges = {};
    try { Deno.statSync(`${dir}/state`); stateCreated = true; for (const e of Deno.readDirSync(`${dir}/state`)) { marked.push(e.name); try { markText[e.name] = Deno.readTextFileSync(`${dir}/state/${e.name}`); } catch { /* unreadable */ } markAges[e.name] = Math.round((Date.now() - Deno.statSync(`${dir}/state/${e.name}`).mtime.getTime()) / 60000); } } catch { /* none */ }
    const attempts = Object.fromEntries(Object.entries(markText).map(([n, t]) => [n, Number((t.match(/^attempts=(\d+)$/m) ?? [])[1])]));
    rounds.push({ code: r.code, rolled, attempts: attemptsNow() });
    const markTimes = Object.fromEntries(Object.entries(markText).map(([n, t]) => [n, Math.round((Date.now() / 1000 - Number((t.match(/^time=(\d+)$/m) ?? [])[1])) / 60)]));
    const ownedMarks = Object.keys(markText).filter((n) => { const [, kind, ...w] = n.split('.'); return markText[n].includes(`uid=${uidOf(`${kind}/${w.join('.')}`)}\n`); });
    return { rounds, markTimes, ownedMarks, lockMinutes, attempts, acknowledged: Object.keys(markText).filter((n) => markText[n].includes('template=')), markText, syncs, markAges, ids, stateCreated, code: r.code, out: dec.decode(r.stdout), err: dec.decode(r.stderr), rolled, marked: marked.sort() };
  } finally {
    Deno.removeSync(dir, { recursive: true });
  }
};

// Reuse a host's observations across sweeps, with a private clock and no real runtime or network.
export const sweeps = (steps) => {
  const dir = Deno.makeTempDirSync();
  const write = (name, value) => Deno.writeTextFileSync(`${dir}/${name}`, typeof value === 'string' ? value : JSON.stringify(value), { mode: 0o755 });
  try {
    write('env', `KUBECTL='${dir}/k3s kubectl'\nNAMESPACES=sample\nGRACE_SECONDS=120\nCOOLDOWN_MINUTES=30\n`);
    write('date', '#!/bin/sh\ncat clock\n');
    write('sync', `#!/bin/sh
[ "$1" = --help ] && { echo "Usage: sync [OPTION] [FILE]..."; exit 0; }
[ "$1" = "$DAPR_HEAL_STATE.sidecars/sample.demo" ] && [ "$2" = "$DAPR_HEAL_STATE.sidecars" ] || exit 1
read -r uid id since last <"$1" || exit 1
echo "flush $id $since $last" >> events`);
    write('curl', `#!/bin/sh
for url do :; done
[ "$url" = http://192.0.2.1:3501/v1.0/healthz ] || exit 2
[ -s health ] || exit 28
cat health`);
    write('k3s', `#!/bin/sh
case "$*" in
  *' -n sample get pods '*) cat inventory ;;
  *' -n sample get pod/demo-abc-x replicaset/demo-abc deployment/demo -o json')
    [ ! -e unavailable ] || exit 1
    if [ -e seen ]; then cat final; else touch seen; cat snapshot; fi ;;
  *' -n dapr-system get statefulset/dapr-placement-server '*) cat controls ;;
  'crictl inspect '*) cat inspect ;;
  'ctr -n k8s.io tasks ls') cat tasks ;;
  'crictl stop '*) echo stop >> events; echo "$3" >> stops ;;
  *) echo "unexpected: $*" >&2; exit 9 ;;
esac`);
    write('stops', '');
    write('events', '');
    const owner = (obj) => [{ kind: obj.kind, name: obj.metadata.name, controller: true, uid: obj.metadata.uid }];
    const codes = [], output = [];
    for (const [i, s] of steps.entries()) {
      const uid = uidOf(s.newPod ? 'new' : 'pod'), id = (s.id ?? 'a').repeat(64);
      const annotations = { 'dapr.io/enabled': 'true', 'pronto.dev/heal-stalled-daprd': 'true' };
      const revision = { 'deployment.kubernetes.io/revision': '2' };
      const deployment = { kind: 'Deployment', metadata: { name: 'demo', uid: uidOf('demo'), generation: 2, annotations: revision },
        spec: { replicas: s.scale ?? 1, template: { metadata: { annotations: s.disabled ? {} : annotations } } },
        status: { observedGeneration: s.rolling ? 1 : 2, replicas: s.surge ? 2 : s.scale ?? 1, updatedReplicas: s.scale ?? 1 } };
      const rs = { kind: 'ReplicaSet', metadata: { name: 'demo-abc', uid: uidOf('rs'), annotations: revision, ownerReferences: owner(deployment) } };
      const pod = { kind: 'Pod', metadata: { uid, name: 'demo-abc-x', annotations, ownerReferences: owner(rs) }, spec: { containers: [{name:'app'}, {name:'daprd'}] },
        status: { phase: 'Running', podIP: '192.0.2.1', containerStatuses: [
          { name: 'app', ready: !s.appDown, state: { running: {} } },
          { name: 'daprd', ready: !!s.ready, state: { running: {} }, containerID: `containerd://${id}` },
        ] } };
      write('clock', String(100000 + (s.at ?? i * 300)));
      write('inventory', `sample|demo-abc-x|Running|${s.deleting ? 'deleting' : ''}|${iso(0)}|ReplicaSet/demo-abc@${rs.metadata.uid}|app,daprd,|${uid}|${s.off ? '' : 'watch'}\n`);
      if (s.unavailable) write('unavailable', '');
      if (s.record !== undefined) write('state.sidecars/sample.demo', s.record);
      if (s.unreadable) Deno.chmodSync(`${dir}/state.sidecars/sample.demo`, 0);
      write('snapshot', s.invalid ? '{' : { items: [pod, rs, deployment] });
      if (s.replaced) pod.metadata.uid = uidOf('replacement');
      if (s.restarted) pod.status.containerStatuses[1].containerID = `containerd://${'c'.repeat(64)}`;
      write('final', { items: [pod, rs, deployment] });
      write('controls', { items: Array.from({ length: 5 }, (_, n) => ({ spec: { replicas: 1 }, status: { readyReplicas: n === 0 && s.outage ? 0 : 1 } })) });
      write('health', s.timeout ? '' : JSON.stringify({ errorCode: s.errorCode ?? 'ERR_HEALTH_NOT_READY', message: s.message ?? 'dapr is not ready: [grpc-api-server grpc-internal-server]' }) + `\n${s.http ?? 500}`);
      write('inspect', { status: { id, state: 'CONTAINER_RUNNING', metadata: { name: s.wrong ? 'app' : 'daprd' }, labels: {
        'io.kubernetes.pod.uid': s.wrongUid ? uidOf('other') : uid, 'io.kubernetes.pod.namespace': s.wrongNamespace ? 'other' : 'sample', 'io.kubernetes.pod.name': 'demo-abc-x',
      } } });
      write('tasks', `${id} 42 ${s.stale ? 'STOPPED' : 'RUNNING'}\n`);
      const r = new Deno.Command('bash', { cwd: dir, args: [script, ...(s.dry ? ['--dry-run'] : [])],
        env: { DAPR_HEAL_ENV: `${dir}/env`, DAPR_HEAL_STATE: `${dir}/state`, PATH: `${dir}:/usr/bin:/bin` } }).outputSync();
      codes.push(r.code);
      if (s.unavailable) Deno.removeSync(`${dir}/unavailable`);
      output.push(new TextDecoder().decode(r.stdout) + new TextDecoder().decode(r.stderr));
      try { Deno.removeSync(`${dir}/seen`); } catch (e) { if (!(e instanceof Deno.errors.NotFound)) throw e; }
    }
    return { codes, output, events: Deno.readTextFileSync(`${dir}/events`).trim().split('\n'), stops: Deno.readTextFileSync(`${dir}/stops`).split('\n').filter(Boolean) };
  } finally {
    Deno.removeSync(dir, { recursive: true });
  }
};
