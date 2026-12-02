// status' post (status/status.js) on a fake webhook: `answers` are the statuses the endpoint gives in turn (a 429 with its
// retry_after, then what follows); the result is the calls made (their payloads, never the URL), the waits asked for,
// and what came back or was thrown. The URL is a stand-in: nothing here is a real webhook.
import { compose, post, run, send } from '../../status/status.js';

export async function posted({ answers, text = 'hello' }) {
  const calls = [], waits = [];
  let i = 0;
  const fake = (url, init) => {
    calls.push({ url, body: JSON.parse(init.body) });
    const a = answers[Math.min(i++, answers.length - 1)];
    return Promise.resolve({ status: a.status, json: () => Promise.resolve(a.body ?? {}) });
  };
  try {
    const status = await post(fake, 'https://discord.example/fake-webhook', text, (ms) => { waits.push(ms); return Promise.resolve(); });
    return { status, calls: calls.map((c) => c.body), urls: [...new Set(calls.map((c) => c.url))], waits };
  } catch (e) {
    return { error: e.message, calls: calls.map((c) => c.body), waits };
  }
}

// The rules called twice on a frozen input: the same message, and the input as it was.
export function composedTwice(input) {
  const before = JSON.stringify(input);
  const a = compose(input), b = compose(input);
  return { same: a === b, untouched: JSON.stringify(input) === before };
}

// A message delivered through `send`: the save of what the next message compares with runs only when the post went through.
export async function delivered({ fail }) {
  let saves = 0;
  try {
    await send(() => (fail ? Promise.reject(new Error('refused')) : Promise.resolve(204)), () => { saves++; });
    return { saves };
  } catch (e) {
    return { saves, error: e.message };
  }
}

// The driver (status/status.ts) as a scheduler or a person runs it, in a temporary project of its own: the files the
// installer writes, a status.cue with these sections, `enabled` and a secret file of this mode and content (none: no
// file). Needs `cue` on the PATH, as every case that reads CUE does. The webhook content is a stand-in.
export async function driver({ args, enabled = false, secret = null }) {
  const dir = Deno.makeTempDirSync();
  try {
    Deno.mkdirSync(`${dir}/status`);
    for (const f of ['status.ts', 'status.js']) Deno.copyFileSync(new URL(`../../status/${f}`, import.meta.url), `${dir}/status/${f}`);
    const schema = Deno.readTextFileSync(new URL('../../status/schema.cue', import.meta.url));
    Deno.writeTextFileSync(`${dir}/status_plugin.cue`, schema.replace('\npackage status\n', '\npackage demo\n'));
    const file = `${dir}/webhook`;
    if (secret) { Deno.writeTextFileSync(file, secret.content); Deno.chmodSync(file, secret.mode); }
    Deno.writeTextFileSync(`${dir}/status.cue`, `package demo\nstatus: {sections: ["load"], schedule: enabled: ${enabled}, target: {kind: "discord", secret: file: "${file}"}}\n`);
    const o = await new Deno.Command(Deno.execPath(), { args: ['run', '-A', '--no-config', `${dir}/status/status.ts`, ...args], cwd: dir, stdout: 'piped', stderr: 'piped' }).output();
    const t = (b) => new TextDecoder().decode(b);
    return { code: o.code, out: t(o.stdout), err: t(o.stderr) };
  } finally {
    Deno.removeSync(dir, { recursive: true });
  }
}

// A command whose grandchildren hold its stdout for thirty seconds (sh forks a sleep and waits for it): `run` answers at its
// deadline, and nothing of its process group is left (pgrep -g). Anything left is stopped by its exact pid, so a leak
// fails the case without outliving it.
export async function hung({ ms }) {
  const t = Date.now();
  const r = await run('sh', ['-c', 'sleep 30 & sleep 30'], {}, ms);
  const quick = Date.now() - t < 2000;
  await new Promise((res) => setTimeout(res, 300));
  const p = await new Deno.Command('pgrep', { args: ['-g', String(r.pid)], stdout: 'piped', stderr: 'null' }).output();
  const left = new TextDecoder().decode(p.stdout).split('\n').filter(Boolean).map(Number);
  for (const pid of left) { try { Deno.kill(pid, 'SIGKILL'); } catch { /* gone */ } }
  return { ok: r.ok, err: r.err, quick, left: left.length };
}
