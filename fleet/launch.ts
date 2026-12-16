// The pool's controller (README.md), run through sayt from fleet/: `./saytw launch@fleet <setup>` keeps every host's
// replicas of fleet.cue's pinned image running, as a Deployment would; `./saytw release@fleet <setup>` puts the
// pinned image on every host and replaces each idle replica with it; `./saytw status@fleet <setup>` shows both sides.
//
// The image is pulled here, by digest, with crane (mise-pinned), and streamed to each host over ssh into its
// `podman load`: a host never holds a registry credential. Each replica is a loop of plan.js's `replica` and `ended`:
// a just-in-time registration (one job) minted with this machine's gh, the container started with it in its
// environment, waited for, and replaced. A probe or a wait the connection cut is retried, never taken for an end.
import * as plan from "./plan.js";

// The verb is the rule's (fleet/.say.yaml); the setup is sayt's `--setup=<name>` (SAY_<VERB>_ARGS_SETUP), else the only one.
const [verb = "status"] = Deno.args;
const sayVerb = { status: "VERIFY", setup: "SETUP" }[verb] ?? verb.toUpperCase();
const dec = new TextDecoder();
type R = { ok: boolean; code: number; out: string; err: string };
async function run(cmd: string, args: string[], stdin?: string | ReadableStream<Uint8Array>): Promise<R> {
  // LC_ALL=C for cue: under a decimal-comma locale the machine's cue wrapper passes `--mem 97,9`, which slot.ts refuses.
  const p = new Deno.Command(cmd, { args, env: cmd === "cue" ? { LC_ALL: "C" } : undefined, stdin: stdin === undefined ? "null" : "piped", stdout: "piped", stderr: "piped" }).spawn();
  if (typeof stdin === "string") { const w = p.stdin.getWriter(); await w.write(new TextEncoder().encode(stdin)); await w.close(); }
  else if (stdin) await stdin.pipeTo(p.stdin);
  const r = await p.output();
  return { ok: r.success, code: r.code, out: dec.decode(r.stdout).trim(), err: dec.decode(r.stderr).trim() };
}
const here = new URL(".", import.meta.url).pathname;
const exp = await run("cue", ["export", ".", "--out", "json"]);
if (!exp.ok) { console.error(exp.err); Deno.exit(1); }
type Host = { ssh: string; replicas: number; cpus: number; memGiB: number };
const cfg = JSON.parse(exp.out) as { image: { ref: string; pin: string }; setups: Record<string, { repo: string; hosts: Record<string, Host> }> };
const names = Object.keys(cfg.setups);
const name = Deno.env.get(`SAY_${sayVerb}_ARGS_SETUP`) || (names.length === 1 ? names[0] : "");
const setup = cfg.setups[name];
if (!setup) { console.error(`name a setup: ./saytw ${verb}@fleet --setup=<${names.join("|")}>`); Deno.exit(2); }
const image = cfg.image.ref;
if (/^sha256:0{64}$/.test(cfg.image.pin) && (verb === "launch" || verb === "release")) { console.error("fleet.cue pins no image yet: build it (fleet-image.yml) and pin its digest"); Deno.exit(1); }
const key = `${Deno.env.get("HOME")}/.ssh/pronto-tools-pool`;
// Post-quantum key exchange only, the ones this ssh knows (as pronto's tools/ssh/pq-ssh offers them).
const kex = (await run("ssh", ["-Q", "kex"])).out.split("\n").filter((k) => ["mlkem768x25519-sha256", "sntrup761x25519-sha512", "sntrup761x25519-sha512@openssh.com"].includes(k));
if (!kex.length) { console.error("this ssh offers no post-quantum key exchange"); Deno.exit(1); }
const ssh = (h: Host, script: string, stdin?: string | ReadableStream<Uint8Array>) =>
  run("ssh", ["-o", `KexAlgorithms=${kex.join(",")}`, "-o", "ControlPath=none", "-o", "BatchMode=yes", "-o", "IdentitiesOnly=yes", "-o", "ServerAliveInterval=30", "-i", key, h.ssh, script], stdin);
const gh = (...a: string[]) => run("gh", ["api", ...a]);
const log = (...a: unknown[]) => console.log(new Date().toISOString(), ...a);
const sleep = (ms: number) => new Promise((r) => setTimeout(r, ms));
const hosts = Object.entries(setup.hosts);

// A new host, as an account with sudo there: `./saytw setup@fleet --host=<user@machine>` runs runner/host-setup.sh on it
// with fleet.cue's apt snapshot and this Mac's pool key (made here once). Then add it to the setup's hosts.
if (verb === "setup") {
  const target = Deno.env.get("SAY_SETUP_ARGS_HOST");
  if (!target) { console.error("name the machine: ./saytw setup@fleet --host=<user@machine>"); Deno.exit(2); }
  try { await Deno.stat(key); } catch { const k = await run("ssh-keygen", ["-q", "-t", "ed25519", "-N", "", "-C", "fleet-pool", "-f", key]); if (!k.ok) { console.error(k.err); Deno.exit(1); } }
  const snap = (await run("cue", ["export", ".", "-e", "image.aptSnapshot", "--out", "text"])).out;
  const pub = (await Deno.readTextFile(`${key}.pub`)).trim();
  const r = await run("ssh", ["-o", `KexAlgorithms=${kex.join(",")}`, "-o", "ControlPath=none", target, `sudo -n bash -s -- '${snap}' '${pub}'`], await Deno.readTextFile(`${here}runner/host-setup.sh`));
  console.log(r.out); if (!r.ok) { console.error(r.err); Deno.exit(1); }
  Deno.exit(0);
}
if (verb === "status") {
  for (const [n, h] of hosts) {
    const r = await ssh(h, "podman ps -a --filter name=fleet- --format '{{.Names}} {{.Status}} {{.Image}}'");
    console.log(`${n} (${h.replicas} replicas): ${r.ok ? r.out || "no containers" : r.err}`);
  }
  const g = await gh("--paginate", `repos/${setup.repo}/actions/runners`, "--jq", '.runners[] | select(any(.labels[]; .name == "pronto-tools")) | "\\(.name) \\(.status) busy=\\(.busy)"');
  console.log(g.ok ? g.out : g.err);
  Deno.exit(0);
}

// The image on a host, as `localhost/pronto-fleet-runner:<pin>`: when podman lacks it, crane pulls it here by digest
// (this machine's registry login) and the tarball streams into the host's `podman load`, which tags it so. A host
// never holds a registry credential. One load per host at a time; a failed one is tried again by the next caller.
const local = `localhost/pronto-fleet-runner:${cfg.image.pin.slice(7)}`;
const loading: Record<string, Promise<void>> = {};
function ensureImage(n: string, h: Host) {
  return loading[n] ??= (async () => {
    if ((await ssh(h, `podman image exists ${local}`)).ok) return;
    // crane writes a file (sayt prints its own lines on stdout, so the tarball cannot come through it), streamed in.
    const tar = await Deno.makeTempFile({ prefix: "fleet-image-", suffix: ".tar" });
    try {
      const pull = await run(`${here}../saytw`, ["--script", "tools.nu", "mise", "exec", "--", "crane", "pull", "--platform", "linux/amd64", image, tar]);
      if (!pull.ok) throw new Error(`crane pull: ${pull.err}`);
      const load = await ssh(h, `t=$(podman load -q | sed -n 's/^Loaded image: //p' | head -1) && [ -n "$t" ] && podman tag "$t" ${local} && podman rmi "$t" >/dev/null`, (await Deno.open(tar)).readable);
      if (!load.ok) throw new Error(`image to ${n}: ${load.err}`);
    } finally {
      await Deno.remove(tar);
    }
    log(`${n}: loaded ${image} as ${local}`);
  })().finally(() => delete loading[n]);
}

if (verb === "release") {
  // Put the pinned image on every host; each replica's loop starts the next container from it.
  for (const [n, h] of hosts) await ensureImage(n, h);
  // Idle replicas (their runner online, not busy) are stopped so launch@fleet replaces them with the new image.
  const g = await gh("--paginate", `repos/${setup.repo}/actions/runners`, "--jq", '.runners[] | select(.name|startswith("fleet-")) | "\\(.name) \\(.id) \\(.busy)"');
  for (const line of g.out.split("\n").filter(Boolean)) {
    const [rn, id, busy] = line.split(" ");
    const [, host, n] = rn.split("-");
    const h = setup.hosts[host];
    if (!h || busy === "true") continue;
    const img = await ssh(h, `podman inspect -f '{{.ImageName}}' fleet-${n}`);
    if (img.ok && img.out !== local) {
      await ssh(h, `podman rm -f fleet-${n} >/dev/null`);
      await gh("-X", "DELETE", `repos/${setup.repo}/actions/runners/${id}`);
      log(`${host}/fleet-${n}: idle on ${img.out}; removed for ${local}`);
    }
  }
  Deno.exit(0);
}
if (verb !== "launch") { console.error(`fleet: no verb ${verb}`); Deno.exit(2); }

async function replica(n: string, h: Host, i: number) {
  const ctr = `fleet-${i}`;
  let wait = 0;
  for (;;) {
    try {
      await ensureImage(n, h);
      const p = await ssh(h, `if podman container exists ${ctr}; then podman inspect -f '{{.State.Running}}' ${ctr}; else echo false; fi`);
      const act = plan.replica({ ok: p.ok, running: p.out === "true" });
      if (act === "retry") throw new Error(`probe: ${p.err || "no answer"}`);
      let started = 0, runnerId = 0;
      if (act === "start") {
        const id = `fleet-${n}-${i}-${Date.now().toString(36)}`;
        const j = await gh("-X", "POST", `repos/${setup.repo}/actions/runners/generate-jitconfig`, "-f", `name=${id}`, "-F", "runner_group_id=1",
          "-f", "labels[]=self-hosted", "-f", "labels[]=Linux", "-f", "labels[]=X64", "-f", "labels[]=pronto-tools", "-f", "work_folder=_work");
        if (!j.ok) throw new Error(`jit config: ${j.err}`);
        const jit = JSON.parse(j.out) as { runner: { id: number }; encoded_jit_config: string };
        runnerId = jit.runner.id;
        // A fresh container per job, nothing of the host mounted: no cache survives a job to reach the next.
        const s = await ssh(h, `podman rm -f ${ctr} >/dev/null 2>&1; read -r RUNNER_JITCONFIG && export RUNNER_JITCONFIG && podman run -d --rm --name ${ctr} --cpus ${h.cpus} --memory ${h.memGiB}g --pids-limit 8192 --security-opt no-new-privileges -e RUNNER_JITCONFIG -e PRONTO_FLEET_HOST=${n} ${local} >/dev/null`, jit.encoded_jit_config + "\n");
        if (!s.ok) { await gh("-X", "DELETE", `repos/${setup.repo}/actions/runners/${runnerId}`); throw new Error(`start: ${s.err}`); }
        started = Date.now();
        log(`${n}/${ctr}: started runner ${id}`);
      }
      const w = await ssh(h, `podman wait ${ctr}`);
      const end = plan.ended({ ok: w.ok, exit: Number(w.out), secs: started ? (Date.now() - started) / 1000 : Infinity }, 60);
      if (end === "probe") continue;
      log(`${n}/${ctr}: ended ${w.out}`);
      if (end === "crashed") { await gh("-X", "DELETE", `repos/${setup.repo}/actions/runners/${runnerId}`); throw new Error(`exited ${w.out} within a minute of starting`); }
      wait = 0;
    } catch (e) {
      wait = plan.backoff(wait);
      log(`${n}/${ctr}: ${(e as Error).message}; again in ${wait / 1000}s`);
      await sleep(wait);
    }
  }
}

log(`fleet ${name}: ${image}`);
await Promise.all(hosts.flatMap(([n, h]) => Array.from({ length: h.replicas }, (_, i) => replica(n, h, i + 1))));
