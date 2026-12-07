// prod-watch's driver (prod-watch/prod-watch.ts) run end to end on stand-ins: a gcloud, an ssh and a cue that read a fake log and a
// fake config, on a PATH that holds nothing else, in a temporary git repository with its own state folder. Nothing leaves the
// machine. `main(args, {limit})` is what runs, with the limit a case sets (a read cut short with a few rows, not a flood).
//
// A scenario's times are relative to T0, a whole second some minutes ago, in microseconds (`us`): the cursor is T0 plus its `frac`,
// an entry is at T0 plus its `us`. `runs` runs follow one another on the state the earlier left.
const here = new URL('.', import.meta.url).pathname;
const decode = (b) => new TextDecoder().decode(b);
const pad = (n, w) => String(n).padStart(w, '0');

// The stand-ins: one deno script, named by the wrapper that runs it.
const FAKE = `
const [who, ...args] = Deno.args;
const dir = Deno.env.get("DATA");
const cfg = JSON.parse(Deno.readTextFileSync(dir + "/scenario.json"));
const ns = (s) => { const m = /^(.*:\\d\\d)(?:\\.(\\d+))?Z$/.exec(s); return m[1] + "." + (m[2] ?? "").padEnd(9, "0"); };
const unq = (s) => s.replace(/\\\\(.)/g, "$1");
const re = (s) => (s.startsWith("(?i)") ? new RegExp(s.slice(4), "i") : new RegExp(s));
const log = (l) => Deno.writeTextFileSync(dir + "/calls.log", l + "\\n", { append: true });
if (who === "gcloud") {
  const f = args[2];
  const limit = Number(args.find((a) => a.startsWith("--limit=")).slice(8));
  const back = args.includes("--order=desc");
  log("GCLOUD " + (back ? "lookback" : "range") + " limit=" + limit);
  if (back && cfg.failLookback) { console.error("UNAVAILABLE"); Deno.exit(1); }
  if (back && cfg.badLookback) { console.log("not json ["); Deno.exit(0); }
  const lo = ns(/timestamp>"([^"]+)"/.exec(f)[1]), hi = ns(/timestamp<="([^"]+)"/.exec(f)[1]);
  const clauses = [...f.matchAll(/(textPayload|jsonPayload\\.\\w+)=~"((?:[^"\\\\]|\\\\.)*)"/g)].map((m) => [m[1], re(unq(m[2]))]);
  const sev = f.includes("severity>=WARNING");
  const rows = cfg.cloud.filter((e) => {
    if (!(ns(e.timestamp) > lo && ns(e.timestamp) <= hi)) return false;
    if (!clauses.length && !sev) return true;
    return (sev && ["WARNING", "ERROR"].includes(e.severity)) || clauses.some(([k, r]) => r.test(k === "textPayload" ? (e.textPayload ?? "") : (e.jsonPayload?.[k.slice(12)] ?? "")));
  }).sort((a, b) => (ns(a.timestamp) < ns(b.timestamp) ? -1 : 1) * (back ? -1 : 1)).slice(0, limit);
  console.log(JSON.stringify(rows));
} else {
  const s = args.at(-1);
  const q = await new Response(Deno.stdin.readable).text();
  if (s.includes("get pods")) { console.log(JSON.stringify({ items: [] })); Deno.exit(0); }
  const g = (k) => new RegExp(k + "=(\\\\S+)$|" + k + "=(\\\\S+) ").exec(s).slice(1).find(Boolean);
  const back = q.includes("sort by (_time) desc");
  log("SSH " + (back ? "lookback" : "range") + " limit=" + g("limit"));
  if (back && cfg.failLookback) { console.error("UNAVAILABLE"); Deno.exit(1); }
  const lo = ns(g("start")), hi = ns(g("end")), limit = Number(g("limit"));
  const res = [...q.matchAll(/_msg:~(?:\`([^\`]*)\`|"((?:[^"\\\\]|\\\\.)*)")/g)].map((m) => re(m[1] ?? unq(m[2])));
  const levels = /^(warn|warning|error|err|fatal|critical|crit|panic|alert|emerg)$/i;
  const rows = cfg.node.filter((r) => ns(r._time) >= lo && ns(r._time) <= hi).filter((r) => {
    if (back && !res.length) return true;
    return (!back && levels.test(r.level ?? "")) || res.some((x) => x.test(r._msg));
  }).sort((a, b) => (a._time < b._time ? -1 : 1) * (back ? -1 : 1)).slice(0, limit);
  console.log(rows.map((r) => JSON.stringify(r)).join("\\n"));
}
`;

const sec = (t0, us) => {
  const whole = Math.floor(us / 1e6);
  return new Date(t0 + whole * 1000).toISOString().slice(0, 19) + '.' + pad(us - whole * 1e6, 6) + 'Z';
};

export function run(sc) {
  const tmp = Deno.makeTempDirSync({ prefix: 'pw-driver-' });
  try {
    const bin = `${tmp}/bin`, app = `${tmp}/app`, data = `${tmp}/data`;
    for (const d of [bin, `${app}/prod-watch`, data, `${tmp}/home`]) Deno.mkdirSync(d, { recursive: true });
    // Read, not copied, so the suite's record knows the driver is an input of the cases.
    for (const f of ['prod-watch.ts', 'watch.js']) Deno.writeTextFileSync(`${app}/prod-watch/${f}`, Deno.readTextFileSync(`${here}../../prod-watch/${f}`));
    const t0 = Math.floor((Date.now() - (sc.agoMin ?? 20) * 60e3) / 1000) * 1000;
    const node = sc.node
      ? { host: 'user@203.0.113.7', kubeconfig: '/k', namespace: 'app', containers: [], deployments: [], logs: { namespace: 'logs', service: 'v', port: 1 } }
      : undefined;
    const lifecycle = sc.lifecycle ?? {
      start: { marker: '^Starting new instance', within: 60 },
      shutdown: { marker: '^Shutting down .*instance|SIGTERM|^Container terminated on signal', within: 30 },
    };
    const watch = {
      noise: { stop: { match: 'stream closed', during: ['shutdown'], why: 'a case: said as the instance stops' } },
      lifecycle, ...(node ? { services: [], node } : { project: 'p', services: ['svc'] }),
    };
    Deno.writeTextFileSync(`${data}/config.json`, JSON.stringify({ watch }));
    const entry = (e) => ({
      timestamp: sec(t0, e.us), severity: e.severity ?? 'DEFAULT',
      ...(e.json ? { jsonPayload: e.json } : { textPayload: e.text }),
      resource: { type: 'cloud_run_revision', labels: { service_name: 'svc', revision_name: 'r1' } },
      labels: { container_name: 'c', instanceId: e.id ?? 'i1' },
    });
    const row = (e) => ({ _time: sec(t0, e.us), _msg: e.text, pod: e.pod ?? 'app-web-abcdef12-abcde', container: 'web', level: e.level ?? 'info' });
    Deno.writeTextFileSync(`${data}/scenario.json`, JSON.stringify({ failLookback: !!sc.failLookback, badLookback: !!sc.badLookback, cloud: (sc.cloud ?? []).map(entry), node: (sc.node ?? []).map(row) }));
    Deno.writeTextFileSync(`${data}/calls.log`, '');
    const sh = (name, body) => { Deno.writeTextFileSync(`${bin}/${name}`, `#!/bin/sh\n${body}\n`); Deno.chmodSync(`${bin}/${name}`, 0o755); };
    Deno.writeTextFileSync(`${tmp}/fake.ts`, FAKE);
    const deno = Deno.execPath();
    sh('gcloud', `exec "${deno}" run -A --no-config "${tmp}/fake.ts" gcloud "$@"`);
    sh('ssh', `exec "${deno}" run -A --no-config "${tmp}/fake.ts" ssh "$@"`);
    sh('cue', 'exec /bin/cat "$DATA/config.json"');
    const git = decode(new Deno.Command('sh', { args: ['-c', 'command -v git'], stdout: 'piped' }).outputSync().stdout).trim();
    sh('git', `exec "${git}" "$@"`);
    new Deno.Command(git, { args: ['init', '-q'], cwd: tmp }).outputSync();
    Deno.writeTextFileSync(`${tmp}/runner.ts`, `import { main } from "./app/prod-watch/prod-watch.ts";\nawait main(Deno.args, { limit: ${Number(sc.limit ?? 50000)} });\n`);
    const denoDir = JSON.parse(decode(new Deno.Command(deno, { args: ['info', '--json'], stdout: 'piped' }).outputSync().stdout)).denoDir;
    const state = `${tmp}/.omc/prod-watch/app`;
    if (sc.frac !== undefined || sc.cursorAt !== undefined) {
      Deno.mkdirSync(state, { recursive: true });
      Deno.writeTextFileSync(`${state}/cursor.json`, JSON.stringify({ at: sc.cursorAt ?? sec(t0, sc.frac), seen: [] }));
    }
    const runs = [];
    let before = sc.frac === undefined ? -Infinity : Date.parse(sec(t0, sc.frac));
    const calls = () => Deno.readTextFileSync(`${data}/calls.log`).split('\n').filter(Boolean).length;
    for (let i = 0; i < (sc.runs ?? 1); i++) {
      const o = new Deno.Command(deno, {
        args: ['run', '-A', '--no-config', `${tmp}/runner.ts`, 'app', ...(sc.text ? [] : ['--json']), ...(sc.since ? ['--since', sc.since] : [])],
        cwd: tmp, clearEnv: true,
        env: { PATH: bin, HOME: `${tmp}/home`, DATA: data, CUE: `${bin}/cue`, DENO_DIR: denoDir },
        stdout: 'piped', stderr: 'piped',
      }).outputSync();
      let out = null;
      try { out = sc.text ? null : JSON.parse(decode(o.stdout)); } catch { /* a run that failed prints no report */ }
      let cursor = null;
      try { cursor = JSON.parse(Deno.readTextFileSync(`${state}/cursor.json`)).at; } catch { /* none written */ }
      const after = cursor === null ? -Infinity : Date.parse(cursor);
      runs.push({
        code: o.code,
        error: out || sc.text ? '' : /unparseable timestamp/.test(decode(o.stderr)) ? 'unparseable timestamp' : decode(o.stderr).trim().split('\n').at(-1) ?? '',
        ...(sc.calls ? { calls: calls() } : {}),
        incomplete: out?.lookback?.incomplete ?? null,
        note: out?.lookback?.note ?? '',
        report: (out?.report ?? []).map((g) => [g.title, g.count, g.verdict]),
        advanced: after > before,
        ...(sc.text ? { head: decode(o.stdout).split('\n').slice(0, 2) } : {}),
      });
      before = Math.max(before, after);
    }
    return runs;
  } finally {
    Deno.removeSync(tmp, { recursive: true });
  }
}

