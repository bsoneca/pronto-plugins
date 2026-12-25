import { causes, outcomes, stopDefaults } from "./causes.js"; // releaseCron.causes, .outcomes and .stop (its defaults), emitted from release-cron/schema.cue (host.cue)

// release-cron's rules, apart from what they act on (release-cron.ts runs git, the rehearsal, the
// release and curl): whether a run is due, whether a change is the app's, which commit is serving,
// when the rehearsal got its slot, what a probe's answer means, where a run's time went,
// the run's log line and the launchd job. Pure, so the cases (tests/unit/*.cue) hold them.

// Whether a wake starts a run: the gap (minutes) is over since the last run that released or
// failed, `last` its end (ms since the epoch, or null when none has). Skipped runs leave no gap:
// a new merge is not held back.
export const due = (now, last, gap) => last === null || now >= last + gap * 60_000;

// A time a person reads (the run's log line, its log's name, the pause file), in the operator's
// zone with its offset, to the second: 2026-01-02T03:04:05-03:00. `ms` is since the epoch. What the
// code compares with other tools' records (detail's `since`) stays in UTC.
export const zone = "America/Sao_Paulo";
export const local = (ms, tz = zone) => {
  const p = Object.fromEntries(new Intl.DateTimeFormat("en-CA", { timeZone: tz, hourCycle: "h23", year: "numeric", month: "2-digit", day: "2-digit", hour: "2-digit", minute: "2-digit", second: "2-digit" }).formatToParts(ms).map((x) => [x.type, x.value]));
  const off = Math.round((Date.UTC(+p.year, +p.month - 1, +p.day, +p.hour, +p.minute, +p.second) - Math.floor(ms / 1000) * 1000) / 60_000);
  const a = Math.abs(off), pad = (n) => String(n).padStart(2, "0");
  return `${p.year}-${p.month}-${p.day}T${p.hour}:${p.minute}:${p.second}${off < 0 ? "-" : "+"}${pad(Math.floor(a / 60))}:${pad(a % 60)}`;
};

// The release-active file's line: the app, the run's pid, when it started and its phase (slot,
// rehearse, android, preview, release or confirm). One line of JSON, written whole and renamed into place.
export const activeLine = (app, pid, started, phase) => JSON.stringify({ app, pid, started, phase }) + "\n";

// ssh exits 255 for its own failure (a dropped connection, a connect that timed out), or when the remote command exits
// 255; either way, what the node serves decides (landed)
// (PRONTO-758: a path to the node that loses packets for minutes drops it).
export const sshDropped = (code) => code === 255;
// A release whose ssh dropped has landed when the node serves the commit it was releasing (`serving`, read after the
// drop): the release ran to its end on the node, its update-ref too, and only the session died. That holds only when
// `serving` reads what is written after the release finished (`afterRelease`, the target's servingAfterRelease); a
// worktree's HEAD moves before the release runs, so for it a 255 stays a failure (PRONTO-870).
export const landed = (code, serving, head, afterRelease) => afterRelease === true && sshDropped(code) && !!serving && !!head && serving === head;
// Whether a 255 is worth reading `serving` for at all.
export const rescuable = (code, afterRelease) => afterRelease === true && sshDropped(code);

// The outcomes after which the next run waits the gap.
export const spaced = (outcome) => outcome === outcomes.released || outcome === outcomes.failed;

// A failed run's gap is waived once main has moved past the commit it failed on (`failed`; `head`
// main now, null when ls-remote named none; a failed ls-remote is no head at all: release-cron.ts ends the wake) by a change that concerns what failed (concerns, below):
// the fix may be in, and an hour's wait on top of the failed run's own would leave the app unreleased
// past its period. The same commit waits the gap.
export const retry = (failed, head) => !!failed && !!head && head !== failed;

// What <state>/retry's text (`<failed> <head> <verdict | ->`) kept for this failed commit and head: `{verdict}` (null: nothing it
// changed concerns what failed), or null when the text is for another pair, or its verdict is one of the two strings that
// older versions kept for a git call that failed (a cache miss: judged again, PRONTO-905).
export const memoHit = (text, failed, head) => {
  const [f, h, ...v] = String(text).trim().split(" ");
  const verdict = v.join(" ");
  if (f !== failed || h !== head || !verdict) return null;
  if (verdict === "main's change could not be fetched" || verdict === "main's change could not be read") return null;
  return { verdict: verdict === "-" ? null : verdict };
};

// The owner's pause latch (PRONTO-2544), `dir` its folder: whether it pauses `app`. `look(path)` is lstat's answer for a path: `{isDirectory, uid, mode}`, "notfound", or "error" (any other
// failure to look). Nothing exists at `dir` or its parent: not paused (the owner has made no latch folder yet). Otherwise every doubt is a pause: a parent or folder that cannot be looked at, a folder that is
// not a real directory (a link included) of uid 0 with the group's and others' bits exactly r-x---, any entry at the app's name (a link included), a name that is no app name.
export const latched = (look, dir, app) => {
  if (!/^[a-z0-9-]+$/.test(app ?? "")) return true;
  const parent = dir.replace(/\/[^/]*$/, "") || "/";
  let seen = false;
  for (const p of [parent, dir]) { const r = look(p); if (r === "error") return true; if (r !== "notfound") seen = true; }
  if (!seen) return false;
  const d = look(dir);
  if (d === "notfound" || d === "error" || !d.isDirectory || d.uid !== 0 || ((d.mode ?? 0) & 0o077) !== 0o050) return true;
  return look(`${dir}/${app}`) !== "notfound";
};
// `latched` over a table of paths to lstat answers (the cases' data); a path the table lacks is "notfound".
export const latchedIn = (table, dir, app) => latched((p) => table[p] ?? "notfound", dir, app);
// What stops a run at the owner's latch, as the line that says why, else null. `named` is whether the app's own name is known (it has a cd.cue): the latch is found by that name, so where it is not
// known and the latch folder or its parent exists (or cannot be looked at) that is a doubt, and a pause; with neither, nothing is held. Known: `latched`.
export const latchStop = (look, dir, app, named) => {
  if (named) return latched(look, dir, app) ? `the owner's latch holds this app (${dir}/${app}, or a doubt about the folder)` : null;
  const parent = dir.replace(/\/[^/]*$/, "") || "/";
  return [parent, dir].some((p) => look(p) !== "notfound") ? `the owner's latch folder exists (${dir} or its parent) and the app has no cd.cue: its name cannot be trusted to find its latch` : null;
};
export const latchStopIn = (table, dir, app, named) => latchStop((p) => table[p] ?? "notfound", dir, app, named);

// The refusal of an app name that is not the one its cd.cue names (`releaseCron: "<name>"`), else null: a name that is another's would take that app's state, lock and pause for this app's
// release (PRONTO-2544). `text` is the cd.cue's text, null where the app has none (nothing to name it: not checked).
export const ownRefusal = (text, app) => {
  if (text === null || text === undefined) return null;
  const own = /^\s*releaseCron:\s*"([a-z0-9-]+)"/m.exec(text)?.[1];
  return own === app ? null : `this is ${own ?? "an app whose cd.cue has no releaseCron name"}'s release-cron.ts, not ${app}'s: name its own app`;
};

// The reason of a git call that failed and is no answer (release-cron.ts GitFailed): its name, exit code and the first `fatal:` or `error:` line of its
// stderr (else its first line), with anything from `//` to the last `@` of a word cut out, so a credential in a URL (even one holding a `/` or an
// `@`) is never printed (PRONTO-905).
export const gitFailedWhy = (what, code, err) => {
  const lines = String(err).split("\n").map((l) => l.trim()).filter(Boolean);
  // One line only: the first fatal: or error: line, else the first.
  const why = redactUrls(lines.find((l) => /^(fatal|error):/.test(l)) ?? lines[0] ?? "no output");
  return `${what} (exit ${code}): ${why}`;
};
// A URL's credentials cut out: on the one line this is given, everything from the first `//` to the last `@` goes, whatever the secret holds (a quote, a space, a `/`, an
// `@`). The host may go with it: hiding the secret always wins.
const redactUrls = (text) => text.replace(/\/\/.*@/, "//");

// The arguments of the `git ls-tree` that lists the app's files at a commit: `--full-tree` makes `appRel` (from the repository's root) read from the
// root whatever folder git runs in (with no release worktree it runs in the script's own folder, where the path would match nothing).
export const lsTreeArgs = (head, appRel) => ["ls-tree", "-r", "--name-only", "--full-tree", head, "--", appRel];

// The ref an app's run fetches main into, and the refspec that does it (PRONTO-962): every app's own, under refs/release-cron/<app>/,
// so two apps' runs, and a person's own fetch, never write the same ref of the shared repository. `override` is RELEASE_CRON_REF (a
// branch to try a change to the script on: `origin/<branch>` or `<branch>`), fetched into the app's `trial` ref instead.
export const mainRefOf = (app, trial = false) => `refs/release-cron/${app}/${trial ? "trial" : "main"}`;
export const runRef = (app, override) => {
  // A commit (CD's run for the commit its push carried: RELEASE_CRON_REF=<40 hex>): main is fetched into the app's ref as for any run, and that commit is checked out.
  if (/^[0-9a-f]{40}$/i.test(override ?? "")) { const main = runRef(app); return { ref: override, commit: override, spec: main.spec, args: main.args }; }
  const branch = override ? override.replace(/^origin\//, "") : "main", ref = mainRefOf(app, !!override);
  const spec = `+refs/heads/${branch}:${ref}`;
  // `--refmap=` keeps git from also updating refs/remotes/origin/* (the configured remote.origin.fetch) on the side: that is the ref this is to stay off.
  return { ref, spec, args: ["--refmap=", spec] };
};

// The checks a failed rehearsal's summary marks failed: its `  ✗ <check>` lines (integrate@local,
// premium, `scenarios, pass 1: …`), not a scenario's own `✗ <name> (12s) at step`.
export const failedRehearsal = (text) =>
  [...new Set([...(text ?? "").matchAll(/^ {2}✗ ([^:\n(]+?)\s*(?::.*)?$/gm)].map((m) => m[1].trim()))];

// Whether a change since a failed run concerns what its failed checks read, so the next run retries
// without the gap: the first file that does, with why, or null, and the run waits the gap (a run
// that failed integrate@local's visual lint, with main moved by tools/metrics and .github alone, once ran the same rehearsal
// to the same failure minutes later, most of the machine for both). `files`:
// what the change touched, from the repository's top; `app`: the app's folder there; `sig`: the failure
// (signature); `checks`: failedRehearsal's; `sqlHot(file)`: whether a SQL file matters to the failed
// scenarios by what their last green runs touched (tests/scenarios/select.ts's touched and hotSql), null
// when no record says. What the scenario selection (docs/test-selection.md) knows no check reads, none
// does here: documentation, the unit cases, and a file outside the app but the tool pins above it (and,
// for a release, infra/). A runner concerns its own check: tests/premium.ts premium, a scenario's CUE
// the scenarios. Anything else in the app concerns every check (fail open: the served files, which the
// visual lint and the scenarios load, the server, the app's CUE, the rehearsal's runners, release-cron),
// but SQL that no failed scenario touched. A failure whose checks cannot be read concerns everything.
/** @param {(file: string) => boolean | null} sqlHot */
export const concerns = (files, app, sig, checks, sqlHot = () => null) => {
  const all = sig.kind === "release" || !checks.length;
  const scenarios = all || checks.some((c) => c.startsWith("scenarios")) || sig.names.length > 0;
  const premium = all || checks.includes("premium");
  const unit = all || checks.includes("unit");
  const onlyScenarios = !all && checks.every((c) => c.startsWith("scenarios")) && sig.names.length > 0;
  for (const f of files) {
    if (f !== app && !f.startsWith(`${app}/`)) {
      const dir = f.includes("/") ? f.slice(0, f.lastIndexOf("/")) : "";
      if (/(^|\/)(mise\.lock|\.?mise\.toml)$/.test(f) && (dir === "" || app.startsWith(`${dir}/`))) return { file: f, why: "a tool pin above the app" };
      if (sig.kind === "release" && f.startsWith("infra/")) return { file: f, why: "the cloud's configuration, which a release reads" };
      continue;
    }
    const rel = f.slice(app.length + 1);
    if (/^tests\/unit(\/|\.ts$)/.test(rel)) { if (unit) return { file: f, why: "a unit suite's cases or runner, and unit failed" }; continue; }
    if (/\.md$/.test(rel) || /^journal\//.test(rel)) continue;
    if (rel === "tests/premium.ts") { if (premium) return { file: f, why: "premium's runner, and premium failed" }; continue; }
    if (/^tests\/scenarios\/[^/]+\.cue$/.test(rel) && rel !== "tests/scenarios/schema.cue") { if (scenarios) return { file: f, why: "a scenario's steps, and scenarios failed" }; continue; }
    if (rel.endsWith(".sql") && onlyScenarios && sqlHot(f) === false) continue;
    return { file: f, why: rel.endsWith(".sql") ? "SQL a failed scenario may touch" : `read by ${all ? "every check" : checks.join(", ")}` };
  }
  return null;
};

// Whether a run's commit `ref` is a strict ancestor of `last`, the commit the last run (released or
// failed) tried (`isAncestor`: git merge-base --is-ancestor ref last): the run skips, for a ref
// older than that would meet again what main has since fixed. The same commit is not behind.
export const behind = (isAncestor, ref, last) => !!isAncestor && !!last && ref !== last;

// The files of a diff (`git diff --name-only`) under the watched paths: a path is watched when it
// is one of them or lies beneath one.
export const changed = (files, watch) =>
  files.filter((f) => watch.some((w) => { const d = w.replace(/\/+$/, ""); return f === d || f.startsWith(`${d}/`); }));

// The commit serving: the newest live production release record (pronto's release records,
// ~/.cache/pronto/releases/<name>.jsonl) whose revision is the one taking all the traffic. null
// when no record names it (released from another machine) or it was released from a dirty tree:
// then the run cannot tell, and releases.
export const serving = (records, revision) => {
  const live = records.filter((r) => r.outcome === "live" && (r.preview ?? "") === "" && r.revision === revision);
  // A release from a dirty tree served more than its commit: what serves is not known.
  return live.length && !live.at(-1).dirty ? live.at(-1).commit : null;
};

// The revision taking every request, from `gcloud run services describe --format=json`'s
// status.traffic; null while traffic is split.
export const whole = (traffic) => {
  const all = (traffic ?? []).filter((t) => (t.percent ?? 0) === 100);
  return all.length ? all[0].revisionName ?? null : null;
};

// The commit a run compares main with: that of the newest run that released (runs.jsonl), while
// the revision it confirmed still takes every request (`now`); else null, and the run releases. A
// failed run is never the base, though its release record may say live: a change whose deploy or
// confirm failed is released again, not skipped from then on. A revision that changed since (a
// rollback, a release from elsewhere) is not known to serve it either.
export const base = (runs, now) => {
  const r = runs.filter((x) => x.outcome === outcomes.released).at(-1);
  return r && now && r.revision === now ? r.commit ?? null : null;
};

// What is wrong with production after a release of `head`: the revision taking every request
// (`now`, null while traffic is split) must be the one the newest live record of `head` names. A
// release that changes nothing Cloud Run runs (a test, a doc) makes no new revision: its record
// names the revision already serving, which then serves `head` as much as a new one would.
export const served = (now, records, head) => {
  if (!now) return ["traffic split: no revision takes every request"];
  return serving(records, now) === head ? [] : [`${now} takes every request, but no live record of ${head.slice(0, 8)} names it`];
};

// Whether a slot's owner line (tests/slot.ts writes "<pid> <ISO> <app dir> <what> (weight <w>)" to
// <pool>/slot-<n>/owner) is the rehearsal of the app at `dir`: its main slot (`what`, the app's `holder`), not a lane. A slot's
// owner is how the run learns the rehearsal got its slot, since ./saytw keeps its output to itself.
export const holds = (owner, dir, what = "verify@local") => {
  const m = owner.trim().match(/^\d+ \S+ (\S+) (.*) \(weight \d+\)$/);
  return !!m && m[1].replace(/\/+$/, "") === dir.replace(/\/+$/, "") && m[2] === what;
};

// A probe's verdict: null when the answer is what it expects, else what was wrong. A probe with a
// `location` is asked without following its redirect, and answers one to an address that starts so.
/** @param {string | null} [location] */
export const probe = (spec, status, body, location = null) => {
  if (status !== (spec.status ?? 200)) return `${spec.path}: ${status}, expected ${spec.status ?? 200}`;
  if (spec.location && !(location ?? "").startsWith(spec.location)) return `${spec.path}: to ${location ?? "nowhere"}, expected ${spec.location}`;
  const missing = (spec.has ?? []).filter((h) => !body.includes(h));
  return missing.length ? `${spec.path}: ${status} without ${missing.map((m) => JSON.stringify(m)).join(", ")}` : null;
};

export async function productionErrors(origin, probes, required) {
  const wrong = [];
  if (required && !Object.keys(probes).length) return ["no production probes configured"];
  for (const [name, p] of Object.entries(probes)) {
    try {
      const r = await fetch(`${origin}${p.path}`, { headers: p.agent ? { "User-Agent": p.agent } : {}, redirect: p.location ? "manual" : "follow", signal: AbortSignal.timeout(30_000) });
      const v = probe(p, r.status, await r.text(), r.headers.get("location"));
      if (v) wrong.push(`${name} ${v}`);
    } catch (e) { wrong.push(`${name} ${p.path}: ${e.message}`); }
  }
  return wrong;
}

// The probes the release preview (releaseCron.target.preview) is asked: every one but those that say `preview: false`
// (a probe of a row only production holds, say). Name and spec, in the probes' order.
export const previewProbes = (probes) => Object.entries(probes).filter(([, p]) => p.preview !== false);

// The preview is asked only through its own forward: before `reach` starts, the origin's port must answer nothing.
// `localhost` is 127.0.0.1 and ::1, and ssh -L binds whichever is free (ExitOnForwardFailure exits only when neither
// is), so a listener on either would answer the probes in the preview's place: a run once
// got 405 on every probe from such a listener, its first answer milliseconds after the forward was spawned.
// The addresses to ask, each without a path.
export const previewPortAddresses = (origin) => {
  const u = new URL(origin);
  const port = u.port || (u.protocol === "https:" ? "443" : "80");
  return [`${u.protocol}//127.0.0.1:${port}`, `${u.protocol}//[::1]:${port}`];
};
// What the run says when something already answers there (`answers`: each address and what it said), or null when
// nothing does.
export const previewPortHeld = (origin, answers) => answers.length === 0 ? null
  : `something already answers on ${origin} before the preview's forward started (${answers.join(", ")}): the probes would ask it, not the preview`;

// The run's log line: when, the app, the outcome, the commit, then each step's minutes, one decimal,
// in the order run, and the total. `steps` holds the steps that ran, in seconds.
export const line = (run) => {
  const min = (s) => (Math.round(s / 6) / 10).toFixed(1);
  const total = Object.values(run.steps).reduce((a, b) => a + b, 0);
  const steps = Object.entries(run.steps).map(([k, s]) => `${k} ${min(s)}`).join(", ");
  const what = [run.commit?.slice(0, 8), run.revision].filter(Boolean).join(" ");
  const cloud = run.rehearsal ? `; cloud rehearsal ${min(run.rehearsal.seconds)} min, $${run.rehearsal.usd.toFixed(4)}` : "";
  return `${run.started} ${run.app} ${run.outcome}${run.newFailing?.length ? `; new-feature scenarios failing: ${run.newFailing.join(", ")}` : ""}${run.flaked?.length ? `; flaked: ${run.flaked.join(", ")}` : ""}${what ? ` ${what}` : ""}${run.why ? ` (${run.why})` : ""}: ${min(total)} min${steps ? ` = ${steps}` : ""}${cloud}`;
};

// Where a run's time went inside its steps, from the records the rehearsal and the release write
// for the run's commit (~/.cache/pronto/rehearsals/<app>.jsonl, ~/.cache/pronto/releases/<name>.jsonl):
// seconds by phase, flat, the rehearsal's prefixed "rehearse.", the release's "release.". The
// newest record of the commit that started after `since` (ISO) counts; a phase not run is left out.
// A release with a cloud rehearsal (GCP.rehearsal) carries it in its record: ok, seconds and usd.
export const detail = (rehearsals, releases, commit, since) => {
  const newest = (rs, at) => rs.filter((r) => r.commit === commit && (r[at] ?? "") >= since).at(-1);
  const out = {};
  const r = newest(rehearsals, "queued");
  if (r) {
    out["rehearse.queue"] = r.waited;
    for (const [k, c] of Object.entries(r.checks ?? {})) if (!c.cached && !c.skipped) out[`rehearse.${k}`] = c.s;
  }
  const g = newest(releases, "started");
  if (g) for (const [k, v] of Object.entries(g.phases ?? {})) if (typeof v === "number" && k !== "total") out[`release.${k}`] = Math.round(v);
  const flaked = Object.entries(r?.checks ?? {}).flatMap(([k, c]) => (c.flaked ?? []).map((f) => `${f} (${k})`));
  return { phases: out, flaked, rc: g?.rc ?? null, ...(g?.rehearsal ? { rehearsal: g.rehearsal } : {}) };
};

// The released runs side by side, the newest last: each one's total and steps in minutes, then for
// the newest, every phase against the median of those before it, the slowest first, so the next
// change goes where the time is.
export const perDay = 16;
export const report = (runs) => {
  const min = (s) => (Math.round(s / 6) / 10).toFixed(1);
  const median = (xs) => { const s = [...xs].sort((a, b) => a - b); return s.length ? (s.length % 2 ? s[(s.length - 1) / 2] : (s[s.length / 2 - 1] + s[s.length / 2]) / 2) : null; };
  const released = runs.filter((r) => r.outcome === outcomes.released);
  // The bisects of failed runs (runs.jsonl lines of their own), after the releases.
  const bisected = runs.filter((r) => r.outcome === outcomes.bisect && r.detail?.bisect).map((r) => `bisect ${bisectLine(r.detail.bisect)}`);
  if (!released.length) return ["no released run yet", ...bisected].join("\n");
  const total = (r) => Object.values(r.steps).reduce((a, b) => a + b, 0);
  const rows = released.map((r) => `${r.started} ${r.commit?.slice(0, 8) ?? ""} ${min(total(r))} min = ${Object.entries(r.steps).map(([k, s]) => `${k} ${min(s)}`).join(", ")}${r.newFailing?.length ? `; new-feature scenarios failing: ${r.newFailing.join(", ")}` : ""}`);
  const last = released.at(-1), before = released.slice(0, -1);
  const phases = Object.entries(last.detail?.phases ?? {}).sort((a, b) => b[1] - a[1]).map(([k, s]) => {
    const m = median(before.map((r) => r.detail?.phases?.[k]).filter((x) => typeof x === "number"));
    return `  ${k} ${min(s)} min${m === null ? "" : ` (median before ${min(m)}, ${s - m >= 0 ? "+" : ""}${min(s - m)})`}`;
  });
  const m = median(before.map(total));
  // The cloud rehearsal's cost: every run that ran one, failed too, since each was paid for.
  const paid = runs.map((r) => r.detail?.rehearsal ?? r.rehearsal).filter((x) => x && typeof x.usd === "number");
  const mean = (xs) => xs.reduce((a, b) => a + b, 0) / xs.length;
  const cost = paid.length ? [`cloud rehearsal: ${paid.length} runs, mean ${min(mean(paid.map((x) => x.seconds)))} min and $${mean(paid.map((x) => x.usd)).toFixed(4)}, $${paid.reduce((a, x) => a + x.usd, 0).toFixed(2)} in all; at ${perDay} a day, $${(mean(paid.map((x) => x.usd)) * perDay * 30).toFixed(2)} a month`] : [];
  return [...rows, `newest: ${min(total(last))} min${m === null ? "" : `, median before ${min(m)}`}; its phases, slowest first:`, ...phases,
    ...(last.detail?.flaked?.length ? [`  flaked, passed on retry: ${last.detail.flaked.join(", ")}`] : []), ...cost, ...bisected].join("\n");
};

// The stop's limits (releaseCron.stop, schema.cue) of a config the driver read, in seconds. A config made by an older schema has no `stop` (the driver of a newer pin
// can read one: `install` run from a checkout ahead of main's, a trial ref, the hand-over to main's script): it gets the schema's defaults, which causes.js emits from the schema (tests.cue checks the file).
export const stopOf = (cron) => {
  const { grace, teardown, margin } = { ...stopDefaults, ...(cron && cron.stop) };
  return { grace, teardown, exitTimeout: grace + teardown + margin };
};

// The launchd job (a LaunchAgent's plist): `program` with `args`, every `poll` minutes (launchd
// never starts it while it runs, and after a sleep runs it once), its output appended to `log`,
// with PATH and the variables in `env`. `ExitTimeOut`: the seconds launchd waits after its TERM before it KILLs the driver (its default is far shorter than a stop's
// grace and a rehearsal's teardown), so a stop launchd asked for is let finish. `exitTimeout` is releaseCron.stop.exitTimeout (schema.cue), derived there from the same grace, teardown and margin
// the driver stops its children by. A preview's `up` and `down` have no limit of their own, so a run's end can still pass it: the record `<state>/lock.preview` then stays and the next run stops on it;
// `install` and `uninstall` refuse while a run holds the lock (release-cron.ts), so no stop of theirs cuts one. The systemd unit's TimeoutStopSec is the same number.
export const plist = ({ label, program, args, poll, exitTimeout, log, env }) => {
  const esc = (s) => String(s).replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;");
  const str = (s) => `<string>${esc(s)}</string>`;
  return `<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>Label</key>${str(label)}
	<key>ProgramArguments</key>
	<array>${[program, ...args].map(str).join("")}</array>
	<key>StartInterval</key><integer>${poll * 60}</integer>
	<key>ExitTimeOut</key><integer>${exitTimeout}</integer>
	<key>EnvironmentVariables</key>
	<dict>${Object.entries(env).map(([k, v]) => `<key>${esc(k)}</key>${str(v)}`).join("")}</dict>
	<key>StandardOutPath</key>${str(log)}
	<key>StandardErrorPath</key>${str(log)}
	<key>ProcessType</key><string>Standard</string>
</dict>
</plist>
`;
};

// The systemd user units of the same job (~/.config/systemd/user/<label>.service and .timer), the Linux
// scheduler's: the service runs `program` with `args` once and its output is appended to `log`, with the
// variables in `env`; the timer starts it `poll` minutes after the last start (OnUnitActiveSec; systemd never
// starts a service while it runs) and once a minute after boot, so a run follows a restart.
export const systemdUnits = ({ label, program, args, poll, exitTimeout, log, env }) => {
  // A word of a unit file in double quotes: \ and " escaped, and % and $ doubled (specifiers, variables).
  const q = (s) => `"${String(s).replace(/\\/g, "\\\\").replace(/"/g, '\\"').replace(/%/g, "%%").replace(/\$/g, "$$$$")}"`;
  const service = `[Unit]
Description=release-cron ${label}

[Service]
Type=oneshot
TimeoutStopSec=${exitTimeout}
KillMode=mixed
ExecStart=${[program, ...args].map(q).join(" ")}
${Object.entries(env).map(([k, v]) => `Environment=${q(`${k}=${v}`)}\n`).join("")}StandardOutput=append:${log}
StandardError=append:${log}
`;
  const timer = `[Unit]
Description=release-cron ${label}, every ${poll} min

[Timer]
OnBootSec=1min
OnUnitActiveSec=${poll}min
Unit=${label}.service

[Install]
WantedBy=timers.target
`;
  return { service, timer };
};

// --- The android step: the phone's scenarios on an emulator, on a Mac, after the rehearsal. ---

// Whether the android step runs: declared (releaseCron.android) and on a Mac (`os` is Deno.build.os).
export const androidRuns = (android, os) => !!android && os === "darwin";

// What the log says where a declared android step cannot run, or null when it runs or none is declared.
export const androidSkip = (android, os) => !android || androidRuns(android, os) ? null
  : `android: skipped, release-cron runs on ${os} and the emulator needs a Mac; the release goes on without the phone's scenarios`;

// The environment the android step runs in: PATH, HOME and the rest of a shell's basics, plus what ./saytw integrate@android
// demonstrably reads (the Android SDK and Java, gradle, mise, sayt, the slot pool's STACK_*, the scenarios' PRONTO_*, SLOW, SHOTS, ADB).
// Nothing else passes, so GH_TOKEN, the Google credentials and a Cloudflare token never reach it. A name matching a secret's
// is dropped even where its prefix is let through. Used with clearEnv: the parent's env is not inherited.
const ANDROID_ENV = new Set(["PATH", "HOME", "USER", "LOGNAME", "SHELL", "LANG", "TERM", "TMPDIR", "TZ", "JAVA_HOME", "SLOW", "SHOTS", "ADB", "SDKMAN_DIR", "NO_COLOR", "CI", "GOMAXPROCS", "INTEGRATE_LOCAL_DRIVERS", "PRONTO_ANDROID_BUILD", "PRONTO_BASE", "PRONTO_ANDROID_EMULATOR", "PRONTO_ANDROID_PIN", "MISE_TRUSTED_CONFIG_PATHS"]);
const ANDROID_ENV_PREFIXES = ["ANDROID_", "STACK_", "LC_", "XDG_", "CUE_"];
// A name that says it is a secret, or a value that carries a password in a URL (user:pass@host), never passes, whichever list let it in.
const SECRET_NAME = /TOKEN|SECRET|PASS(WORD|PHRASE)?|PWD|CREDENTIAL|AUTH|KEY|_SK$|_DSN$/i;
const SECRET_VALUE = /:\/\/[^/@\s]+:[^/@\s]+@/;
export const androidEnv = (env) => Object.fromEntries(Object.entries(env).filter(([k, v]) =>
  (ANDROID_ENV.has(k) || ANDROID_ENV_PREFIXES.some((p) => k.startsWith(p))) && !SECRET_NAME.test(k) && !SECRET_VALUE.test(v)));

// How the android step is spawned: the allowlisted env (plus the slot wait) and no inheritance of the parent's.
// mise trusts a checkout by a trust file each mise version writes in its own form and a newer one rewrites (a 12.0 `mise trust` replaced the entry
// an 11.8 reads: PRONTO-3063), so a spawn names the checkout's app folder to mise by env, the caller's value kept first.
export const trustedPaths = (env, dir) => [env.MISE_TRUSTED_CONFIG_PATHS, dir].filter(Boolean).join(":");
export const androidSpawn = (env, trusted) => ({ env: { ...androidEnv(env), ...(trusted ? { MISE_TRUSTED_CONFIG_PATHS: trustedPaths(env, trusted) } : {}), STACK_WAIT_MINUTES: "525600" }, clearEnv: true });

// The scenarios the step's output marks failed: scenarios.ts prints `FAIL  <name>  <seconds> s  <why>`.
export const androidFailed = (text) => [...new Set([...(text ?? "").matchAll(/^FAIL {2}(\S+) {2}/gm)].map((m) => m[1]))];

// Why a failed android step ended the run: the exit and the scenarios named, led by releaseCron.causes.androidFailed (the cause key
// `androidFailed` is written on the run; an older record is read by that phrase, `signature`).
export const androidWhy = (code, names) => `${causes.androidFailed} (exit ${code}): ${names.length ? `${names.join(", ")}: ` : ""}nothing released`;


// --- Bisect: a failed run names the commit that broke it. ---

// A rehearsal that ended without judging the tree: exit 3 (a verdict or record it could not read or write), 124 (its wrapper's
// timeout) or 128 and above (a signal, the machine's doing). Such a run is never bisected.
export const noVerdictExit = (code) => code === 3 || code === 124 || code >= 128;

// --- A rehearsal past its ceiling (PRONTO-990). ---
// An app may set `rehearsal.ceiling` (minutes, schema.cue): the most the rehearsal runs after it holds its slot. The running time is added up a tick
// at a time, and a tick counts for at most twice the tick's length (`ranAfter`), so a sleeping machine or a clock that jumped does not count as time run.
export const ranAfter = (ran, elapsedMs, tickMs) => ran + Math.max(0, Math.min(elapsedMs, 2 * tickMs));
// The tick's length in ms for a ceiling in minutes: 5 s, shorter for a ceiling under 50 s (only the scratch tests set one), 250 ms at the least.
export const ceilingTick = (ceilingMin) => Math.max(250, Math.min(5000, Math.round(ceilingMin * 60_000 / 10)));
// Which of the processes read before a stop (`was`: {pid, start} each, `start` as `ps` prints lstart) are still the same processes in `rows` (a fresh read, the
// same fields): same pid and same start time. A pid another process has taken since is not one of them, and is never signalled. `rows` null is a read that failed
// (`ps` gave nothing): nothing is known to be gone, so every one of them is still taken as there, until the grace is over.
/** @template {{pid: number, start: string}} T @param {T[] | undefined | null} was @param {{pid: number, start: string}[] | null} rows @returns {T[]} */
export const stillThere = (was, rows) => rows === null ? [...(was ?? [])] : (was ?? []).filter((w) => rows.some((r) => r.pid === w.pid && r.start === w.start));
// The last lines of the rehearsal's output kept as evidence: the newest `n`, each cut to 200 characters.
export const hungTail = (lines, n = 40) => (lines ?? []).slice(-n).map((l) => l.slice(0, 200));

// Whether a run says its rehearsal gave no verdict, or was stopped because the preview failed first (preview `when: "beside"`):
// the bisect skips it, as it does a run a signal stopped. A record with a `cause` is read by that key; an older one by its `why`.
export const noVerdictRun = (why, cause) =>
  cause ? ["noVerdict", "rehearsalStopped", "signal", "treeMoved", "preReleaseRefused", "hung", "previewNotStarted"].includes(cause) : (why ?? "").startsWith(causes.noVerdict) || (why ?? "").startsWith(causes.hung) || (why ?? "").startsWith(causes.treeMoved) || (why ?? "").includes(`; ${causes.rehearsalStopped}`);

// What the node engine said of why a release failed: the last `the release failed: <why>` line of the release's output (the engine prints it on one line,
// whatever the terminal's width; the driver quotes it from its first character, up to 600, with any credential of a URL in it cut out), or null. The driver adds it to the run's reason, so the CI log and the run's record name the cause and not only the exit.
export const releaseWhy = (lines) => {
  const m = [...(lines ?? [])].reverse().map((l) => /\bthe release failed: (\S.*)$/.exec(l)).find((x) => x);
  return m ? redactUrls(m[1].trim()).slice(0, 600) : null;
};

// A run's reason and its cause key, for the failures the driver names itself (releaseCron.causes): `beforeSlot` (the rehearsal
// ended before its slot: `command` its text, `code` its exit, `noVerdict` whether that is no verdict), `noVerdict`, `rehearsalFailed`
// (`code`), `preRelease` (`code`: the check run before the release refused: no verdict of the tree) and `previewFailed` (`bad` what the preview's checks found, `stopped` whether the beside rehearsal was stopped for it).
// `downFailed` is a failed `down` appended to the reason. The reason is what the records on disk carry.
export const failureOf = (kind, a) => {
  const down = a.downFailed ?? "";
  if (kind === "beforeSlot") return { why: `${a.noVerdict ? `${causes.noVerdict}: ` : ""}${a.command} ${causes.endedBeforeSlot} (exit ${a.code}): nothing released${down}`, cause: a.noVerdict ? "noVerdict" : "endedBeforeSlot" };
  // `lines`, the rehearsal's last lines: slot.ts says why it gave none when the machine ran out of memory (PRONTO-1761).
  if (kind === "noVerdict") {
    const memory = [...(a.lines ?? [])].reverse().find((l) => /: no verdict: memory\b/.test(l))?.trim().slice(0, 200);
    return { why: `${causes.noVerdict} (exit ${a.code}${memory ? `; ${memory}` : ""}): nothing released${down}`, cause: "noVerdict" };
  }
  // A rehearsal the driver ended past its ceiling (`ranMin` minutes run after its slot, `ceilingMin` the ceiling): its tree gave no verdict.
  if (kind === "hung") return { why: `${causes.hung} (it ran ${a.ranMin} min after its slot, the ceiling is ${a.ceilingMin} min) and was ended: nothing released${down}`, cause: "hung" };
  if (kind === "rehearsalFailed") return { why: `${causes.rehearsalFailed} (exit ${a.code}): nothing released${down}`, cause: "rehearsalFailed" };
  if (kind === "preRelease" && a.unreadable) return { why: `${causes.preReleaseRefused} (the tree could not be read): nothing released`, cause: "preReleaseRefused" };
  if (kind === "preRelease" && a.changed) return { why: `${causes.preReleaseRefused} (it changed the tree): nothing released`, cause: "preReleaseRefused" };
  if (kind === "preRelease") return { why: `${causes.preReleaseRefused} (exit ${a.code}): nothing released`, cause: "preReleaseRefused" };
  // The cancel marker could not be made ready (`why`): the machine's fault, the preview never started, so no verdict of the tree.
  if (kind === "previewNotStarted") return { why: `${causes.previewNotStarted}: ${a.why}: nothing released`, cause: "previewNotStarted" };
  if (kind === "previewFailed") return { why: `${causes.previewFailed}: ${a.bad.join("; ")}${a.stopped ? `; ${causes.rehearsalStopped}` : ""}: nothing released`, cause: a.stopped ? "rehearsalStopped" : "previewFailed" };
  // The tree the run checked out moved while the rehearsal and the preview ran (`from`, `to`): an infrastructure failure, no verdict of the tree.
  if (kind === "treeMoved") return { why: `${causes.treeMoved} from ${a.from} to ${a.to} while the rehearsal and the preview ran: nothing released`, cause: "treeMoved" };
  throw new Error(`no failure of kind ${kind}`);
};

// The rehearsal and the preview run side by side (preview `when: "beside"`): what to do with them once one of them
// has ended. Each is null while it runs. `rehearsal`: {code, at}, its exit and when it ended (ms into the race);
// `preview`: {bad, at}, the reasons it failed (none: it passed). Returns `stop`, the one still running that is no
// longer worth finishing ("rehearsal" or "preview", else null), `failed` (the one whose failure ends the run: the
// earlier when both failed) and `why`. `stopped`: the driver stopped the rehearsal (it was still running when the
// preview failed) and it ended without passing. A stopped rehearsal is no verdict of the tree, so the run's reason
// says so (noVerdictRun), also when the call is made once it has ended.
export const besideOutcome = (rehearsal, preview, stopped = false) => {
  const r = !!rehearsal && rehearsal.code !== 0, p = !!preview && preview.bad.length > 0;
  if (p && (!r || preview.at < rehearsal.at)) {
    return { stop: rehearsal ? null : "rehearsal", failed: "preview", why: `${causes.previewFailed}: ${preview.bad.join("; ")}${!rehearsal || stopped ? `; ${causes.rehearsalStopped}` : ""}` };
  }
  if (r) return { stop: preview ? null : "preview", failed: "rehearsal", why: `${causes.rehearsalFailed} (exit ${rehearsal.code})${preview ? "" : `; ${causes.previewStopped}`}` };
  return { stop: null, failed: null, why: "" };
};

// A beside run's rehearsal times, in seconds (`run.beside.slot` and `.rehearse`): the slot wait, from the moment the rehearsal
// began to claim to its admission, and the run time, from admission to its end. All three are ms stamps; `admitted` is null when
// the rehearsal ended before it had a slot (all of it was waiting, none run). Step() writes nothing while the two overlap, so
// the wait is kept here, as the `slot` step is for a run that is not beside.
export const besideTimes = (began, admitted, ended) => {
  const at = admitted ?? ended;
  return { slot: Math.max(0, Math.round((at - began) / 1000)), rehearse: Math.max(0, Math.round((ended - at) / 1000)) };
};

// A bisect check that ended without judging its commit: no verdict (3), its timeout (124), a shell that could not run it (126, 127)
// or a signal (128 and above). The run stays open for the next bisect.
export const inconclusiveExit = (code) => noVerdictExit(code) || code === 126 || code === 127;

// What a failed run failed on, from its `why` and its output: the kind ("release" when release@gcp,
// a target's release command (`release (cmd)`) or the confirm failed, else "rehearsal") and the scenarios the output marks failed (`✗ <name> (12s) at step`).
export const signature = (why, text, cause) => (cause ? cause === "androidFailed" : (why ?? "").startsWith(causes.androidFailed))
  ? { kind: "android", names: androidFailed(text) }
  : {
    kind: /^release@gcp|^release \(|^released, production/.test(why ?? "") ? "release" : "rehearsal",
    // A step's failure line, or the rehearsal's own line for each id its verdicts failed (a page that threw while its
    // steps completed has no step line).
    names: [...new Set([...(text ?? "").matchAll(/✗ (\S+) \(\d+s\) at step|^rehearse: scenario failed: (\S+)$/gm)].map((m) => m[1] ?? m[2]))],
  };

// The merges of `git log --first-parent --format='%H %s'` lines, oldest first, each with its pull
// request alone (branch null) when the subject ends in a squash's "(#1)", else its pull request and branch
// when the subject is a GitHub merge ("Merge pull request #1 from o/b"); other commits (direct pushes) have
// pr null. The squash's suffix is read first: a squash of a branch whose title began "Merge pull request #12
// from o/b" is its own pull request's, not #12's.
export const merges = (lines) => lines.filter(Boolean).map((l) => {
  const [sha, ...s] = l.split(" "), subject = s.join(" "), q = subject.match(/\(#(\d+)\)\s*$/), m = q ? null : subject.match(/^Merge pull request #(\d+) from [^/\s]+\/(\S+)/);
  return { sha, subject, pr: m ? Number(m[1]) : q ? Number(q[1]) : null, branch: m ? m[2] : null };
}).reverse();

// What the records already say of `commit` for this failure: "good", "bad" or "unknown". A release
// failure reads the release records (pronto's, per name): live is good, a failed rc test run is bad.
// A rehearsal failure reads the rehearsal records (passed good, failed bad). The records do not name the scenarios that failed, so a failure counts as bad only when the failed run named none. A dirty tree proves
// nothing. `ledger` holds the verdicts earlier bisects ran themselves ({commit, kind, names, verdict, at});
// the newest evidence counts. Where any rehearsal record says its `mode` (an app's rehearse.ts that writes it, Bonk
// Chess's since PRONTO-683), only release-cron's own runs (`mode: "release"`) count, and not one that excused a new
// feature's failing scenario (`excused`): a hand run, a record from before modes or an excused pass proves nothing.
// `strict` (an app whose release rehearsal declares its mode, releaseModes below) applies that rule even to a history that
// holds no tagged record yet.
export const evidenceOf = (rehearsals, strict = false) => strict || rehearsals.some((r) => r.mode !== undefined) ? rehearsals.filter((r) => r.mode === "release" && !(r.excused ?? []).length) : rehearsals;
// Whether an app's configured rehearsal (releaseCron.rehearsal.command) runs in release mode, which tags its records:
// then only its tagged records are evidence, whatever the history holds.
// The rehearsal child's env: REHEARSE_LIVE names the commit that serves when the app's target is a command
// (its release leaves no release record for the classifier to read), REHEARSE_COMMIT the commit the rehearsal runs on;
// any inherited one is dropped first, so the child never reads a value another run left. So are SLOW, SCENARIOS_ALL and ONLY: what a rehearsal slows or runs is the app's rehearse command's to say (it sets them
// itself where it wants them), never a left-over of the shell that started the run.
// REHEARSE_SELECT (PRONTO-3381) is rehearsal.select: "shadow" makes the rehearse command compute and log which scenarios it would skip while it still
// runs every one. "on" is accepted by the schema but is "shadow" here until the follow-up that lets a selection skip; "off" sets nothing
// (and an inherited value is dropped like the others). So are the scenario runner's SCENARIOS_LEDGER*, SCENARIOS_REUSE, SCENARIOS_BASE and ONLY_ABSENT: the rehearse
// command sets them itself, inside the child, never a left-over of the shell.
export const rehearsalEnv = (env, live, isCommandTarget, rehearsed, select = "off") => {
  const { REHEARSE_LIVE: _, REHEARSE_COMMIT: __, SLOW: ___, SCENARIOS_ALL: ____, ONLY: _____, REHEARSE_SELECT: ______, SCENARIOS_LEDGER: _______, SCENARIOS_LEDGER_COMMIT: ________, SCENARIOS_LEDGER_REHEARSAL: _________, SCENARIOS_REUSE: __________, SCENARIOS_BASE: ___________, ONLY_ABSENT: ____________, ...rest } = env;
  return { ...rest, ...(isCommandTarget && live ? { REHEARSE_LIVE: live } : {}), ...(rehearsed ? { REHEARSE_COMMIT: rehearsed } : {}), ...(select === "shadow" || select === "on" ? { REHEARSE_SELECT: "shadow" } : {}) };
};
// The rehearsal child as started: the whole environment is supplied (rehearsalEnv removed the stale keys from it), so nothing the parent has is inherited
// in its place.
export const rehearsalSpawn = (env, live, isCommandTarget, rehearsed, trusted, select = "off") => ({
  env: { ...rehearsalEnv(env, live, isCommandTarget, rehearsed, select), ...(trusted ? { MISE_TRUSTED_CONFIG_PATHS: trustedPaths(env, trusted) } : {}), STACK_WAIT_MINUTES: "525600", STACK_PRIORITY: "release" },
  clearEnv: true,
});
// --- Keyless rehearsal (PRONTO-2544 part B): the rehearsal and android spawns run as a root-run wrapper's keyless account. ---

// The account the run is asked to rehearse as (env PRONTO_REHEARSE_AS=pronto-rehearse-<N>), {n}, else null: unset, or any other name.
export const rehearseAs = (env) => { const m = /^pronto-rehearse-([0-9]+)$/.exec(env?.PRONTO_REHEARSE_AS ?? ""); return m ? { n: m[1] } : null; };
export const rehearseWrapper = "/Library/pronto-tools/rehearse";
// PRONTO_REHEARSE_AS set to something that names no account: the run fails closed, never as this account. Unset and empty are not asking.
export const rehearseInvalid = (env) => !!env?.PRONTO_REHEARSE_AS && !rehearseAs(env);
// What the wrapper is told of the spawn's env: a short allowlist and the STACK_* names, never a secret by name or by value (androidEnv's filters).
const WRAP_ENV = new Set(["SLOW", "SHOTS", "CI", "NO_COLOR", "INTEGRATE_LOCAL_DRIVERS", "SCENARIOS_ALL", "REHEARSE_LIVE", "REHEARSE_COMMIT", "REHEARSE_SELECT", "STACK_WAIT_MINUTES", "STACK_PRIORITY", "LANG", "TZ"]);
export const wrapEnv = (env) => Object.fromEntries(Object.entries(env).filter(([k, v]) => (WRAP_ENV.has(k) || k.startsWith("STACK_")) && !SECRET_NAME.test(k) && !SECRET_VALUE.test(String(v))));
// The wrapper's stop for one run's wrapped children: the account, the app and the same lockpid `run` was given.
export const wrapStop = (n, app, lockpid) => ["-n", rehearseWrapper, "stop", String(n), app, String(lockpid)];
// A slot holder's pid as tests/slot.ts writes it: a positive integer, nothing else.
export const holderPid = (text) => /^[1-9]\d*$/.test(text ?? "") ;
// A wrapped child as the log names it: up to `run N app`, never the K=V words after.
export const wrapLabel = (cmd, args) => args[1] === rehearseWrapper && args[2] === "run" ? `${cmd} ${args.slice(0, 5).join(" ")}` : `${cmd} ${args.join(" ")}`;
// The account's slot pool and the checkout the wrapper makes for the app, where the slot-owner lookup looks when wrapped.
export const rehearsePool = (n) => `/Library/pronto-pools/pronto-rehearse-${n}`;
export const rehearseDir = (n, app, appRel) => `/Users/pronto-rehearse-${n}/rehearse/${app}/${appRel}`;
// The spawn that runs `argv` through the wrapper: `kind` is "rehearsal" or "android", `spawn` the spawn it replaces (its env goes as K=V
// words; the wrapper filters them). Nothing of the parent's is inherited. With no account (`who` null) the spawn is returned unchanged.
export const wrapSpawn = (kind, argv, spawn, who) => !who ? spawn : {
  cmd: "/usr/bin/sudo",
  args: ["-n", rehearseWrapper, "run", String(who.n), who.app, who.appRel, who.sha, kind, String(who.lockpid), ...Object.entries(wrapEnv(spawn.env)).map(([k, v]) => `${k}=${v}`), "--", ...argv],
  env: { PATH: "/usr/bin:/bin" },
  clearEnv: true,
};
// The wrapper's verdict line `<sha> <kind> <code> <ms>` (/Library/pronto-handoff/N/out/<app>.verdict): its code only when the commit,
// the kind and the wrapper's own exit all agree, else 3 (no verdict).
export const handoffCode = (line, sha, kind, exit) => {
  const m = /^([0-9a-f]{40}) (rehearsal|android) (\d+) (\d+)\s*$/.exec(line ?? "");
  return m && m[1] === sha && m[2] === kind && Number(m[3]) === exit ? exit : 3;
};
// The commit offered the rehearsal's selection as production's baseline: the serving commit read when the rehearsal is started, before
// its slot wait (`read`, a commit that resolved, else null), never the one read at the run's start (`earlier`): a preview run first
// leaves time for another release to land (the slot wait is not covered). Nothing reads it yet. An unread one is unknown (null, REHEARSE_LIVE omitted), not the stale one. `moved`:
// production changed since the run began. `rehearsed` is the commit the run goes on to rehearse and release.
export const rehearsalBase = (read, earlier, head) => ({ live: read || null, rehearsed: head, moved: !!read && !!earlier && read !== earlier });
export const releaseModes = (command) => (command ?? []).includes("REHEARSE_RELEASE=1");
export const verdict = (commit, sig, ev) => {
  const rehearsals = evidenceOf(ev.rehearsals ?? [], !!ev.strict), releases = ev.releases ?? [], ledger = ev.ledger ?? [];
  const from = sig.kind === "release"
    ? releases.filter((r) => r.commit === commit && !r.dirty).map((r) => [r.started, r.outcome === "live" ? "good" : r.outcome === "failed" && !sig.names.length && /^the tests failed against/.test(r.failure ?? "") ? "bad" : "unknown"])
    : rehearsals.filter((r) => r.commit === commit && !r.dirty).map((r) => [r.queued, r.outcome === "passed" ? "good" : r.outcome === "failed" && !sig.names.length ? "bad" : "unknown"]);
  const own = ledger.filter((r) => r.commit === commit && r.kind === sig.kind && (r.names ?? []).join(",") === (sig.names ?? []).join(",")).map((r) => [r.at, r.verdict]);
  const seen = [...from, ...own].filter(([, v]) => v !== "unknown").sort((a, b) => String(a[0]).localeCompare(String(b[0])));
  return seen.length ? seen.at(-1)[1] : "unknown";
};

// The JSON-lines files release-cron keeps (runs.jsonl, bisect/bisects.jsonl, bisect/inconclusive.jsonl, bisect/verdicts.v3.jsonl, flaked.jsonl) and the
// ones it reads of others' (the rehearsals' and releases' records), one record a line (PRONTO-991). A line that cannot be read (an append cut off by a
// crash, two records run together) is reported and skipped; the lines that can be read are kept, and a damaged line is never read as a record, so it
// decides nothing. `shape` names what a record of that file must be; `line` is the file's own line number, `text` the line cut to 120 characters.
const isObject = (r) => r !== null && typeof r === "object" && !Array.isArray(r);
const isStr = (v) => typeof v === "string" && v !== "";
const recordShapes = {
  object: isObject,
  runs: (r) => isObject(r) && isStr(r.started) && isStr(r.outcome),
  bisects: (r) => isObject(r) && isStr(r.of),
  inconclusive: (r) => isObject(r) && isStr(r.of) && isStr(r.commit),
  flaked: (r) => isObject(r) && isStr(r.scenario),
  verdict: (r) => isObject(r) && isStr(r.commit) && typeof r.kind === "string" && (r.verdict === "good" || r.verdict === "bad" || r.verdict === "skip") && (r.names === undefined || (Array.isArray(r.names) && r.names.every((n) => typeof n === "string"))),
};
export const jsonlParse = (text, shape = "object") => {
  const ok = recordShapes[shape];
  const records = [], lines = [], damaged = [];
  (text ?? "").split("\n").forEach((l, i) => {
    if (!l.trim()) return;
    let rec, why = "";
    try { rec = JSON.parse(l); why = ok(rec) ? "" : "not a record"; } catch { why = "not JSON"; }
    if (why) damaged.push({ line: i + 1, why, text: l.slice(0, 120) }); else { records.push(rec); lines.push(i + 1); }
  });
  return { records, lines, damaged };
};
// The bisect's verdict ledger: "good", "bad" and "skip" (the named scenarios cannot run on that tree) are verdicts.
export const ledgerParse = (text) => { const { records, damaged } = jsonlParse(text, "verdict"); return { verdicts: records, damaged: damaged.map((d) => d.why === "not a record" ? { ...d, why: "not a verdict record" } : d) }; };
// Whether a damaged line sits after a record (`line`: the record's own line number): what it was may have been a later record, so a decision
// that rests on the record, and on nothing after it, cannot be made. A runs.jsonl line torn after the last release read may be a newer release.
export const damageAfter = (line, damaged) => (damaged ?? []).some((d) => d.line > line);
// Whether a damaged line of the verdict ledger could be newer evidence for a commit the result rests on: any damaged line after the first
// ledger record (`records`, at `lines`) of this failure's kind and names for one of `shas`. The damaged line's own commit is not known, and the
// newest verdict of a commit is the one that counts, so an older "bad" may stand for a commit a lost "good" has cleared.
export const verdictDoubt = (records, lines, damaged, sig, shas) => {
  const used = records.map((r, i) => (shas.includes(r.commit) && r.kind === sig.kind && (r.names ?? []).join(",") === (sig.names ?? []).join(",") ? lines[i] : null)).filter((l) => l !== null);
  return used.length > 0 && damageAfter(Math.min(...used), damaged);
};
// What an append writes to one of those files: the record's line, after a newline when the file ends in anything but one (`tail`: its last character, "" for
// none), so a write that was cut off stays one damaged line of its own and the next record is not run into it.
export const ledgerLine = (tail, record) => `${tail !== "" && tail !== "\n" ? "\n" : ""}${JSON.stringify(record)}\n`;
// Appends a record to such a file as ledgerLine says, in one write, synced.
export const ledgerAppend = (file, record) => {
  let tail = "";
  try {
    const r = Deno.openSync(file, { read: true });
    try {
      const n = r.statSync().size;
      if (n > 0) { r.seekSync(n - 1, Deno.SeekMode.Start); const b = new Uint8Array(1); r.readSync(b); tail = String.fromCharCode(b[0]); }
    } finally { r.close(); }
  } catch (e) { if (!(e instanceof Deno.errors.NotFound)) tail = "?"; }   // a tail that cannot be read is not known to end a line: the record starts a line of its own
  const bytes = new TextEncoder().encode(ledgerLine(tail, record));
  const f = Deno.openSync(file, { append: true, create: true });
  try { let w = 0; while (w < bytes.length) w += f.writeSync(bytes.subarray(w)); f.syncSync(); } finally { f.close(); }
};

// The next step of the search over `commits` (oldest first; the commit before them is good, the
// last is bad), given each one's verdict (`known`: sha -> good|bad|skip|unknown). A skip (PRONTO-1732: the
// named scenarios cannot run on that tree) is never tested and says nothing, as in `git bisect skip`: the search goes on
// past it, and adjacency counts through it. Done: the first bad commit right after the last good one before it;
// else the commit in the middle of those whose verdict is unknown; `range` (the skips, then the bad commit) when
// none is left to test, so a bad commit behind only skips is not named as the culprit.
export const next = (commits, known) => {
  const v = (i) => known[commits[i].sha] ?? "unknown";
  let bad = commits.findIndex((_, i) => v(i) === "bad");
  if (bad < 0) bad = commits.length - 1;
  let good = -1;
  for (let i = 0; i < bad; i++) if (v(i) === "good") good = i;
  if (good + 1 === bad) return { culprit: commits[bad] };
  const open = [];
  for (let i = good + 1; i < bad; i++) if (v(i) === "unknown") open.push(i);
  if (!open.length) return { range: commits.slice(good + 1, bad + 1) };
  return { test: commits[open[Math.floor((open.length - 1) / 2)]] };
};

// What a check on one tree may be, decided before it runs, from the tree's own files (PRONTO-1732): a commit is good only when the
// named scenarios ran and passed on it, so a tree where they cannot run is skipped, never good. `ids` are the tree's scenario ids
// (null when its export holds none: a fact of the tree's files), `writesVerdict` whether it has tests/scenarios/verdict.ts, `unsure` why the export could
// not be judged ("" when it could: a failed `cue`, whether killed, out of memory or time, or short of a module it could not fetch, says nothing sure of the tree). {skip: why}, only for what is
// a fact of the tree and so is saved; {inconclusive: why} when the run, not the tree, may be at fault; or {only: the named ids the
// tree has}: a partly absent set runs the present ids alone. What the ids ran decides bad or inconclusive, never good: a tree that has only
// some of the named scenarios is never a good commit (a culprit needs every one passed on the commit before it), the bisect makes it a skip.
export const planCheck = ({ ids, writesVerdict, unsure = "" }, sig) => {
  if (!writesVerdict) return { skip: "its tree writes no scenario verdict (older than tests/scenarios/verdict.ts)" };
  if (unsure) return { inconclusive: unsure };
  if (!ids) return { skip: "its scenarios export none" };
  const only = sig.names.filter((n) => ids.includes(n));
  return only.length ? { only } : { skip: `its tree has none of ${sig.names.join(", ")}` };
};

// The verdict of a check that ran: `verdict` is the scenarios' own (undefined: none left), `unread` why it could not be read ("" when
// it could), `code` the command's exit, `only` the named ids it ran (none: an unnamed check, judged by its exit). A named check is bad
// when one of `only` failed, good when every one passed and none was skipped, cached or run by another lane; anything else judged
// nothing and is inconclusive (the run stays open, the rule of three).
export const judge = ({ verdict, unread, code, only }) => {
  if (unread) return "inconclusive";
  if (!only.length) return inconclusiveExit(code) ? "inconclusive" : code === 0 ? "good" : "bad";
  if (!verdict) return "inconclusive";
  if (verdict.failedIds.some((id) => only.includes(id))) return "bad";
  return verdict.failed === 0 && !verdict.skipped && !verdict.cached && !verdict.byOtherLane && verdict.passed >= new Set(only).size ? "good" : "inconclusive";
};

// The note beside a range whose commits but the last are skips, made only when the last release's commit could not run the scenarios (PRONTO-1732): the last commit, the one the check found bad, added the named
// scenarios, which fail there, and earlier commits cannot run them. `has`: sha -> name -> whether that tree's export has the id, `before` the same for
// the last release's tree; a missing entry (an export that could not be read) says nothing, and a note is made only when every earlier commit and the
// release are known to lack the id. {sha, scenario} for each; none for another range.
export const addedBy = (range, known, names, has, before) => {
  const last = range.at(-1);
  const earlier = range.slice(0, -1);
  if (!last || known[last.sha] !== "bad" || !earlier.every((c) => known[c.sha] === "skip")) return [];
  return names.filter((n) => before?.[n] === false && has[last.sha]?.[n] === true && earlier.every((c) => has[c.sha]?.[n] === false)).map((n) => ({ sha: last.sha, scenario: n }));
};

// Whether a bisect may name a commit, from the failing commit's own check: "bad" reproduced the run's
// failure, and the search goes on; anything else did not, and the why says so. A release failure the
// check passes showed only in the cloud (the rc preview). A rehearsal failure the check passes came
// from the run's conditions, not its tree: once every flagd on the machine was killed from
// outside mid-rehearsal, and the bisect, assuming the failing commit bad, blamed the last PR merged.
export const unreproduced = (kind, v) => v === "bad" ? null :
  v === "skip" ? "the failing commit could not run every named scenario, so its failure cannot be reproduced here: not bisected" :
  `the check ${v === "good" ? "passes" : "did not finish"} here on the failing commit: ${kind === "release" ? "a failure only the cloud shows" : "a failure of the run's conditions (a service stopped from outside, the machine), not of a commit"}, not bisected`;

// Whether a failed run's failure is one a bisect cannot decide, whatever it names: a failure that
// depends on a flag (the scenario's `flags`), on time (a scenario marked `slow`, the menu budget) or on
// the machine's load says nothing about the commit it ran on. A bisect once blamed the last PR merged for
// an earlier PR's flag-off menu path, and a check run while the machine sits at a very high load fails by itself.
// `specs` is [{id, flags, slow}] of the scenarios; `load` the 1-minute load average and `cores` the machine's.
export const undecidable = (sig, text, specs, load, cores, flaked = []) => {
  if (sig.kind === "android") return "the android step runs on an emulator, which the bisect's check (integrate@local) does not: not bisected";
  // A release's failure is the cloud's (its rc preview), so the machine's load now says nothing of it;
  // one whose only failed checks are the menu budget's timing is not the commit's either (a menu time over
  // its budget on the rc once made a bisect run a whole local check to say so).
  // Nor is one with nothing a local check can run: no scenario named and no failed check read, or only
  // scenarios the run itself saw flake (they passed on a retry). Many bisects ended "a
  // failure only the cloud shows" after a whole local check on the failing commit; this decides it before.
  if (sig.kind === "release") {
    const checks = failedChecks(text);
    if (checks.length && checks.every((c) => /menu[- ]budget/i.test(c))) return "the menu budget is a timing check, not bisected";
    if (!sig.names.length && !checks.length) return "a release failure that names no scenario and no check: a failure only the cloud shows, not bisected";
    if (sig.names.length && sig.names.every((n) => (flaked ?? []).includes(n))) return `${sig.names.join(", ")} flaked in the run itself: a failure only the cloud shows, not bisected`;
    return null;
  }
  if (load > cores) return `the machine is under load (${load.toFixed(0)} on ${cores} cores): a timing check would fail by itself, not bisected`;
  const dependent = (specs ?? []).filter((x) => sig.names.includes(x.id) && (x.flags || x.slow));
  if (dependent.length) return `${dependent.map((x) => x.id).join(", ")} depend${dependent.length > 1 ? "" : "s"} on ${dependent.some((x) => x.flags) ? "a flag" : "time"} (flags or slow in its CUE), which the commit under test does not decide, not bisected`;
  if (!sig.names.length && /menu[- ]budget/i.test(text ?? "")) return "the menu budget is a timing check, not bisected";
  return null;
};

// A Linux bisect's own systemd user unit (`systemd-run --user`): the run's unit is KillMode=mixed and ends with its main process, which would SIGKILL a bisect left in the run's cgroup however it was
// detached. The unit is named after the job's (`<label>-bisect`), runs from `cwd`, and its output is appended to `log` (a file of the bisect's own, made empty and private before it starts). A unit starts
// with none of the caller's environment: each name is given as `--setenv=NAME`, which takes its value from systemd-run's own environment (the caller starts it with `env`), so no value is in the process list.
// No --collect: a unit that failed stays loaded, so the run can read how (bisectUnitState) and then `reset-failed` it; one that finished well is unloaded by systemd itself.
export const bisectUnit = (label, argv, env, cwd, log) => ["--user", "--quiet", `--unit=${label}-bisect`, `--working-directory=${cwd}`, `--property=StandardOutput=append:${log}`, `--property=StandardError=append:${log}`,
  ...Object.keys(env).map((k) => `--setenv=${k}`), "--", ...argv];

// A unit's own mounts are not the run's: the runner's service maps some programs (deno, mise) over files that are empty everywhere else, and a bisect's unit does not get them. Where a path is mounted over
// from another file, this is that file's path as the machine sees it (the mount's source on its filesystem, joined to where that filesystem is mounted), from /proc/self/mountinfo; null when `target`
// is no mount point or its filesystem's own mount is not listed. A caller checks it is the same file (device and inode) before using it.
const unescMount = (x) => x.replace(/\\([0-7]{3})/g, (_, o) => String.fromCharCode(parseInt(o, 8)));
const mountRows = (mountinfo) => (mountinfo ?? "").split("\n").map((l) => l.split(" ")).filter((f) => f.length > 6).map((f) => ({ dev: f[2], root: unescMount(f[3]), at: unescMount(f[4]) }));
export const bindSource = (mountinfo, target) => {
  const rows = mountRows(mountinfo);
  const m = rows.filter((r) => r.at === target).at(-1);
  if (!m || m.root === "/") return null;
  const fs = rows.find((r) => r.dev === m.dev && r.root === "/" && r.at !== target);
  return fs ? `${fs.at === "/" ? "" : fs.at}${m.root}` : null;
};
// Whether `target` is a mount point at all in `mountinfo` (a path that is none is one the run and its unit see alike).
export const mountedAt = (mountinfo, target) => mountRows(mountinfo).some((r) => r.at === target);
// Whether `target` lies inside a directory that is mounted from somewhere else (a mount of a part of a filesystem, root not "/"): what the run sees there may be empty or other outside it.
export const mountedInside = (mountinfo, target) => mountRows(mountinfo).some((r) => r.root !== "/" && r.at !== "/" && target.startsWith(`${r.at}/`));

// How a bisect's unit stands, from `systemctl --user show` (LoadState, ActiveState, Result, ExecMainStatus) or null when it could not be read:
// `running`, `finished` (ended well, or already unloaded after ending well) or `failed` with `what` it ended on, `unreadable` when the text says nothing.
export const bisectUnitState = (shown) => {
  if (shown == null) return { state: "unreadable" };
  const p = Object.fromEntries(shown.split("\n").map((l) => { const i = l.indexOf("="); return i < 0 ? [] : [l.slice(0, i), l.slice(i + 1)]; }).filter((x) => x.length));
  if (!p.ActiveState) return { state: "unreadable" };
  if (p.LoadState === "not-found") return { state: "finished" };
  if (["active", "activating", "reloading", "deactivating"].includes(p.ActiveState)) return { state: "running" };
  if (p.ActiveState === "failed" || (p.Result && p.Result !== "success")) return { state: "failed", what: p.Result === "exit-code" && p.ExecMainStatus ? `exit ${p.ExecMainStatus}` : (p.Result || "failed") };
  return { state: "finished" };
};
// A bisect's check in the background: `nice -n 19`, under macOS's background QoS (`taskpolicy -b`: the
// lowest CPU, disk and network priority) where there is one, so a gate or a release always outranks it.
// Every process the check starts inherits both. `os` is Deno.build.os: Linux has no taskpolicy.
export const lowPriority = (argv, os = "darwin") => [...(os === "darwin" ? ["taskpolicy", "-b"] : []), "nice", "-n", "19", ...argv];

// Let gcloud find its own Python unless the installer chose one.
export const schedulerEnv = (env) => ({
  ...(env.CLOUDSDK_PYTHON ? { CLOUDSDK_PYTHON: env.CLOUDSDK_PYTHON } : {}),
  CLOUDSDK_ACTIVE_CONFIG_NAME: env.CLOUDSDK_ACTIVE_CONFIG_NAME ?? "pronto",
});

// The checks the last verify line names as failed ("verify: failed: check-menu-budget check-online").
export const failedChecks = (text) => {
  const m = [...(text ?? "").matchAll(/^verify: failed: (.+)$/gm)].at(-1);
  return m ? m[1].trim().split(/\s+/) : [];
};

// Whether a bisect stops before its next check, and why (null: go on). It never holds a release up:
// it yields to a release-cron run that holds the run's lock (`holder`, alive; not the run that started
// it, `starter`, which lets the lock go as it ends), and it is moot once a run after the failed one
// released (`releasedAfter`) or a commit on main after the failed one is green for this failure in the
// records (`fixedBy`, its sha). A bisect once held the release runner, waiting far down the
// line for its check, for hours: no release ran meanwhile.
export const stopsBisect = (holder, starter, alive, releasedAfter, fixedBy) =>
  holder > 0 && alive && holder !== starter ? `a release-cron run (${holder}) is going: the bisect yields to it, its verdicts kept`
  : releasedAfter ? `a run since released ${releasedAfter.slice(0, 8)}: nothing to bisect`
  : fixedBy ? `main is green for this failure at ${fixedBy.slice(0, 8)}: fixed, not bisected`
  : null;

// The first of `commits` (main after the failed commit, oldest first) the records find good for this
// failure; null when none.
export const fixedBy = (commits, sig, ev) => commits.find((c) => verdict(c, sig, ev) === "good") ?? null;

// The author session a pull request names in its body: a Claude Desktop session id (local_<uuid>).
export const sessionOf = (body) => (body ?? "").match(/local_[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/)?.[0] ?? null;

// The bisect's one line, for the run's detail and `report`.
export const bisectLine = (b) =>
  `${b.of}: ${b.culprit ? `culprit ${b.culprit.slice(0, 8)}${b.pr ? ` (PR #${b.pr}${b.branch ? `, ${b.branch}` : ""})` : ""}` : b.range ? `narrowed to ${b.range.map((s) => s.slice(0, 8)).join(" ")}${b.olderThanRelease ? "; the fault may be older than the last release" : ""}${(b.added ?? []).map((a) => `; ${a.sha.slice(0, 8)} added ${a.scenario}, which fails there; earlier commits cannot run it`).join("")}` : b.why ?? "undecided"}; checks run ${b.ran ?? 0}, from records ${b.fromRecords ?? 0}${b.notified ? `; told ${b.notified}` : ""}`;

// --- New-feature scenarios: pronto's gcp release ships when only they fail. ---

// The scenarios a release's output line names: `released on stable features; new-feature scenarios
// failed: a, b (absent from <commit8>, live release)`, or the same rule's older line
// `new-feature scenarios failed, released anyway: a, b (absent from ...)`; none for any other text.
export const newFeatureNames = (text) => {
  const m = (text ?? "").match(/(?:released on stable features; new-feature scenarios failed|new-feature scenarios failed, released anyway): (.+?)(?: \(absent from|$)/m);
  return m ? [...new Set(m[1].split(",").map((x) => x.trim()).filter(Boolean))] : [];
};

// The merge that added a scenario: the first of `list` (merges(), oldest first, since the last released
// run) whose tree has its file (`has`: sha -> bool); none when the last released run's tree already had it.
export const introducedBy = (list, has, hadBefore) => hadBefore ? null : list.find((c) => has[c.sha]) ?? null;

// The {scenario, pr} found that the ledger of those told does not hold yet: each is told once.
export const untold = (found, told) => found.filter((f) => !told.some((t) => t.scenario === f.scenario && t.pr === f.pr));

// What a run tells about its flakes: for each flaked scenario, the merge of `merged` (merges(), oldest first) that last
// changed its file (`touched`: scenario -> sha -> bool), as {scenario, pr, branch}; none for a scenario no merge changed or
// whose merge names no PR, and none already in the ledger `told` (untold).
export const flakeNotices = (flaked, merged, touched, told) => untold(flaked.flatMap((name) => {
  const c = changedBy(merged, touched[name] ?? {});
  return c?.pr ? [{ scenario: name, pr: c.pr, branch: c.branch }] : [];
}), told);

// The scenarios the rehearsal's output names as flaked: `(flaked, passed on its one retry: a, b)` in its
// per-check line, or `⚠ flaked, passed on its one retry: a, b (scenarios)` in its summary; and release@gcp's cloud
// tests' `⚠ online flaked, passed on its one retry`, one name per line; none for other text.
export const flakedNames = (text) => {
  const t = text ?? "";
  const names = [...t.matchAll(/flaked, passed on its one retry: ([^()\n]+)/g)].flatMap((m) => m[1].split(",").map((x) => x.trim()).filter(Boolean));
  const cloud = [...t.matchAll(/^\s*⚠ (\S+) flaked, passed on its one retry\s*$/gm)].map((m) => m[1]);
  return [...new Set([...names, ...cloud])];
};

// The merge that last changed a scenario's file: the newest of `list` (merges(), oldest first) whose diff
// touched it (`touched`: sha -> bool); none when no merge of the list did.
export const changedBy = (list, touched) => [...list].reverse().find((c) => touched[c.sha]) ?? null;

// A hook of releaseCron.hooks as the command run: its own argv, then the run's worktree, the app and the commit
// released (the dev flow's `released` hook, devflow/hook.ts, takes exactly those). The hooks of one event, in order.
export const hookArgv = (hook, wt, app, commit) => [...hook.command, wt, app, commit];
// The command that records which flags the served release reads (releaseCron.flagsReleased) as run: its own argv with the app's
// folder appended; null where the app names none.
export const flagsReleasedArgv = (command, dir) => (command ? [...command, dir] : null);

// Whether a run that finds main already serving records the flags again: not when the marker (the commit the last
// successful record was written for) is the one served.
export const flagsReleasedDue = (marker, head) => (marker ?? "").trim() !== head;

// Runs that command, with a limit (`timeoutMs`, 120 s by default), and says how it went: "ok", or "failed (...)" with the exit,
// its last stderr line, or the time limit; null where the app names none. Whatever happens it returns: a record that cannot be
// written never changes a run's outcome.
/** @param {string[] | null} command @param {string} dir @param {{ cwd?: string, env?: Record<string, string>, timeoutMs?: number }} [opts] @returns {Promise<string | null>} */
export const recordFlagsReleased = async (command, dir, { cwd, env, timeoutMs = 120_000 } = {}) => {
  const argv = flagsReleasedArgv(command, dir);
  if (!argv) return null;
  try {
    const signal = AbortSignal.timeout(timeoutMs);
    const r = await new Deno.Command(argv[0] === "deno" ? Deno.execPath() : argv[0], { args: argv.slice(1), cwd, env, stdin: "null", stdout: "piped", stderr: "piped", signal }).output();
    if (signal.aborted) return `failed (timed out after ${timeoutMs / 1000}s)`;
    if (r.success) return "ok";
    const last = new TextDecoder().decode(r.stderr).trim().split("\n").pop();
    return `failed (exit ${r.code}${last ? `: ${last}` : ""})`;
  } catch (e) {
    return e?.name === "TimeoutError" ? `failed (timed out after ${timeoutMs / 1000}s)` : `failed (${String(e?.message ?? e).split("\n")[0]})`;
  }
};
export const hooksOf = (hooks, on) => (hooks ?? []).filter((h) => h.on === on);

// Who a finding reaches, by the app's `notify`: the log always when nobody else is (`none`); `github-comment` the pull
// request's comment; `claude-session` that, a notes file in a session's folder and, on a Mac (`platform`, Deno.build.os),
// a notification.
export const channels = (notify, platform) =>
  notify.kind === "claude-session" ? ["comment", "notes", ...(platform === "darwin" ? ["toast"] : [])]
  : notify.kind === "github-comment" ? ["comment"]
  : ["log"];

// The hook reads the repository's devflow.cue with `cue` (pronto-plugins' devflow/spec.ts: $CUE, else PATH's),
// and launchd's PATH has no mise, so every run's board step failed "Failed to spawn 'cue'" (PRONTO-77). It is handed mise's newest cue, as .github/workflows/plane.yml hands its own; a CUE
// already set is kept, and with no cue installed the environment is unchanged.
export const boardEnv = (env, home, cues) => {
  if (env.CUE) return env;
  const n = (s) => s.split(".").map(Number);
  const v = cues.filter((c) => /^\d+\.\d+\.\d+$/.test(c)).sort((a, b) => {
    const [x, y] = [n(a), n(b)];
    return x[0] - y[0] || x[1] - y[1] || x[2] - y[2];
  }).pop();
  return v ? { ...env, CUE: `${home}/.local/share/mise/installs/github-cue-lang-cue/${v}/cue` } : env;
};

// `last`'s two commit fields for a run that ended `outcome` (spaced) on `commit`: the commit a failed run failed on (retry), and the
// commit the run tried (behind). "-" for none.
export const lastFields = (outcome, commit) => [
  outcome === outcomes.failed && commit ? commit : "-",
  commit || "-",
];

// RELEASE_CRON_DRY: any value makes the run a rehearsal of its decisions. A dry run writes no marker (flags-released) and says what it would
// have done instead.
export const mutates = (dry) => !dry;

// The paths of a `-z` listing: split on NUL, never on a newline, so a path git would quote (a non-ASCII or special name) is read as it is.
export const nulPaths = (text) => (text ?? "").split("\0").filter(Boolean);

// The lock a version before this one left: a plain file holding the holder's pid (`isFile`; its `pid`, `alive`). "busy" while that holder lives,
// "remove" when it is dead or unreadable (the mkdir lock is then made), "none" when the lock is not a file.
export const legacyFileLock = (isFile, pid, alive) => !isFile ? "none" : pid && alive ? "busy" : "remove";

// The lock's acquisition (PRONTO-1032). The lock is a SYMLINK at the lock path to a staging directory beside it that already holds the run's pid.
// symlink(2) fails EEXIST when anything is at the path, an empty directory the base driver (before #433) has just made with mkdir included, so
// a new driver can never replace one; the base driver's mkdir(lock) fails EEXIST on the symlink, and it reads lock/pid through it, so it sees a
// live owner from the first instant. That is the whole of the overlap with the base driver: no window on either side, and no rollout rule.
// A lock that is a real directory or the flock version's file is an older driver's: its live holder is respected, a pid-less directory is an
// acquisition in progress then an unresolved one, and a STALE one is never recovered (an old driver may be about to write through it).
// A stale lock is removed only under an exclusive flock (`io.recovering`: the lock of an open file, which dies with its process, so no stale
// recovery state and no delayed removal by pathname can exist), after the observed holder is read again, and by renaming it to a name of its own
// whose holder is verified to be the observed one before anything is deleted. Whatever is ambiguous stops the run with an error naming the path;
// a person clears it.
// `io` is the file system and the clock (the driver's, or the fake of tests/unit/cronlock.js): mkdir, writeFile, symlink, readlink, rename,
// unlink, readFile, stat (follows a link), lstat (`{ isFile, isLink, mtimeMs }`), remove, alive, recovering, now, sleep, uuid, pid. Its errors
// carry `code` ("EEXIST", "ENOENT", ...).

// A claim that failed: contention only where the destination already exists; anything else is an error to report, never to swallow.
export const claimError = (code) => code === "EEXIST" ? "contention" : "error";

// Who a holder file names, from the read's error code (`err`, null when it read) and its `text`: "absent" (no such file), "empty" (nothing
// written yet), "pid", "malformed" (not a pid) or "unreadable" (any other error): the last two are an unknown owner, never a dead one.
export const holderOf = (err, text) => {
  if (err === "ENOENT") return { kind: "absent" };
  if (err) return { kind: "unreadable", err };
  const t = String(text ?? "").trim();
  if (t === "") return { kind: "empty" };
  return /^[0-9]+$/.test(t) && Number(t) > 0 ? { kind: "pid", pid: Number(t) } : { kind: "malformed", text: t.slice(0, 40) };
};

// What a lock's holder means for a run: "busy" (a live pid), "stale" (a verified dead pid, or the flock version's file with none),
// "pending" (a directory with no pid yet, within `graceMs` of its making: the base driver's gap) or "unknown" (the holder cannot be read or is
// not a pid, or a directory has had no pid for the grace: fail closed, the lock is neither taken nor removed, and a person removes it).
// `isFile`: the plain file the flock version left. `alive`: the pid is confirmed alive (a probe that could not tell throws, see aliveFromKill).
export const lockVerdict = (holder, alive, ageMs, graceMs, isFile) =>
  holder.kind === "pid" ? (isFile ? (legacyFileLock(true, holder.pid, alive) === "busy" ? "busy" : "stale") : alive ? "busy" : "stale")
  : holder.kind === "empty" || holder.kind === "absent" ? (isFile ? "stale" : ageMs >= graceMs ? "unknown" : "pending")
  : "unknown";

// What `kill -0 pid` (process.kill(pid, 0)) says, from its error `code` (null when it succeeded): the process exists (null, EPERM: a live
// process of another user), is confirmed missing (ESRCH: only that lets a lock be reclaimed), or cannot be told (anything else throws:
// fail closed, a live release is never evicted on a probe that failed).
export const aliveFromKill = (code) => {
  if (code === null || code === undefined || code === "EPERM") return true;
  if (code === "ESRCH") return false;
  throw new Error(`release-cron lock: cannot tell whether the holder is alive (kill -0: ${code}); not taken, not removed`);
};

// The previous preview's record (`<state>/lock.preview`, which a dead run of the flock version left): `err` the read's error code (null when it
// read), `text` its content. null where there is no record: the run may go on. Any record, readable or not, is a preview that may still be
// running: the run stops with this message (nonzero), naming the record and the cleanup, and a person runs `down` and deletes the record.
export const previewRecordStop = (err, text, path) => {
  if (err === "ENOENT") return null;
  if (err) return `release-cron: ${path} exists but could not be read (${err}): a preview may be left running; not started. Read the record, run its \`down\` in its directory, then delete ${path}`;
  let rec = null;
  try { rec = JSON.parse(text); } catch { /* an unreadable record is still a record */ }
  const down = rec && Array.isArray(rec.down) ? rec.down.join(" ") : null;
  return down === null
    ? `release-cron: ${path} exists but is not a record this version reads: a preview may be left running; not started. Read it, stop the preview it names, then delete ${path}`
    : `release-cron: ${path} exists: a preview may be left running; not started. Run \`${down}\` in ${rec.dir ?? "its directory"}, then delete ${path}`;
};

const lockFail = (op, path, e) => new Error(`release-cron lock: ${op} ${path}: ${e && e.code ? `${e.code}: ` : ""}${e && e.message ? e.message : e}`);
const nameOf = (p) => p.slice(p.lastIndexOf("/") + 1);
const folderOf = (p) => p.slice(0, p.lastIndexOf("/"));

// One claim of `path`: `{ stage }` when the symlink to this run's staging directory (with its pid) is now the lock, null when something exists
// there, an error (thrown, with the operation and path) for anything else. The staging directory is removed whenever it did not become the lock.
export const lockClaim = (io, path) => {
  const stage = `${path}.new.${io.pid}.${io.uuid()}`;
  const clear = () => { try { io.remove(stage); } catch { /* a stray staging directory, harmless */ } };
  try { io.mkdir(stage); io.writeFile(`${stage}/pid`, String(io.pid)); } catch (e) { clear(); throw lockFail("stage pid in", stage, e); }
  try { io.symlink(nameOf(stage), path); } catch (e) {
    clear();
    if (claimError(e && e.code) === "contention") return null;
    throw lockFail("symlink", `${stage} to ${path}`, e);
  }
  // Ownership is the pid as it stands now, read through the link.
  let owner;
  try { owner = io.readFile(`${path}/pid`).trim(); } catch (e) { throw lockFail("verify pid in", path, e); }
  if (owner !== String(io.pid)) throw new Error(`release-cron lock: ${path}/pid names ${JSON.stringify(owner.slice(0, 40))}, not this run (${io.pid}): another driver wrote over it; run not started`);
  return { stage: nameOf(stage) };
};

// The state of a lock as found: null when there is none, else its holder (read through a link), its kind, where a link points and its age.
const lockLook = (io, path) => {
  let st;
  try { st = io.lstat(path); } catch (e) { if (e && e.code === "ENOENT") return null; throw lockFail("lstat", path, e); }
  const file = st.isFile ? path : `${path}/pid`;
  let err = null, text = "";
  try { text = io.readFile(file); } catch (e) { err = (e && e.code) || "EUNKNOWN"; }
  const holder = holderOf(err, text);
  let target = null;
  if (st.isLink) { try { target = io.readlink(path); } catch (e) { throw lockFail("readlink", path, e); } }
  return { isFile: st.isFile, isLink: !!st.isLink, target, holder, ageMs: io.now() - st.mtimeMs, pid: holder.kind === "pid" ? holder.pid : 0 };
};
const unknownHolder = (path, look) => new Error(`release-cron lock: ${path} has a holder that cannot be told (${look.holder.kind}${look.holder.err ? ` ${look.holder.err}` : ""}${look.holder.text ? ` ${JSON.stringify(look.holder.text)}` : ""}); not taken, not removed`);
const sameHolder = (a, b) => a.holder.kind === b.holder.kind && a.pid === b.pid && a.isFile === b.isFile && a.isLink === b.isLink && a.target === b.target;

// Removes the stale lock `look` (observed under the recovery flock): renamed to a name of its own, its holder read there and compared with the
// observed one, and only then deleted. A lock that is not the observed one is put back and the run stops: it is never deleted. A link takes the
// staging directory it names with it, when that is a staging directory of this lock.
const lockRemoveStale = (io, path, look) => {
  const gone = `${path}.gone.${io.pid}.${io.uuid()}`;
  try { io.rename(path, gone); } catch (e) { if (e && e.code === "ENOENT") return; throw lockFail("rename", path, e); }
  const was = lockLook(io, gone);
  if (!was || !sameHolder(look, was)) {
    try { io.rename(gone, path); } catch (e) { throw new Error(`release-cron lock: ${path} was not the lock observed stale and could not be put back from ${gone} (${e && e.code ? e.code : e}); a person must restore or remove it`); }
    throw new Error(`release-cron lock: ${path} changed while it was being removed; put back, not taken`);
  }
  if (look.isLink) {
    try { io.unlink(gone); } catch { /* litter beside a released lock */ }
    if (look.target && nameOf(look.target) === look.target && look.target.startsWith(`${nameOf(path)}.new.`)) { try { io.remove(`${folderOf(path)}/${look.target}`); } catch { /* left */ } }
  } else { try { io.remove(gone); } catch { /* left for a person: it is no longer the lock */ } }
};

// The pid of the run that holds the lock and is alive, or 0 (no lock, or its holder gone): what `install` and `uninstall` refuse to cut short, since a stop of theirs gives a run only
// ExitTimeOut seconds and a preview's `up` and `down` have no limit. The pid file is read through the lock (a link to its staging directory); only a missing one is no run, any other error throws.
export const liveRun = (io, path) => {
  let text;
  try { text = io.readFile(`${path}/pid`); } catch (e) { if (e?.code === "ENOENT" || e instanceof Deno.errors.NotFound) return 0; throw e; }
  const t = String(text).trim();
  const pid = holderPid(t) ? Number(t) : 0;
  return pid > 0 && io.alive(pid) ? pid : 0;
};
// Takes the lock at `path`: `{ got: true, stage }`, or `{ got: false, pid }` while another run holds it. A holder that cannot be told, a failed
// write and more attempts than `tries` throw: a run that does not hold the lock must not go on, nor report itself as skipped for a holder
// that does not exist.
export const lockAcquire = (io, path, { tries = 5, graceMs = 10000, pollMs = 250 } = {}) => {
  const deadline = io.now() + graceMs + 30000;
  for (let n = 0; n < tries && io.now() < deadline;) {
    const claimed = lockClaim(io, path);
    if (claimed) return { got: true, stage: claimed.stage };
    const look = lockLook(io, path);
    if (!look) { n++; continue; } // released between the claim and this look: claim again
    const v = lockVerdict(look.holder, look.pid > 0 && io.alive(look.pid), look.ageMs, graceMs, look.isFile);
    if (v === "busy") return { got: false, pid: look.pid };
    if (v === "unknown") throw unknownHolder(path, look);
    if (v === "pending") { io.sleep(pollMs); continue; }
    // A stale lock of an older driver (a real directory, or the flock version's file) is never recovered here: that driver may have read the dead
    // holder and be about to write its own pid through whatever stands at the path, and only this driver takes the recovery flock. A person
    // removes it once every old launcher is stopped.
    if (!look.isLink) throw new Error(`release-cron lock: ${path} is a stale lock of an older driver (${look.pid > 0 ? `holder ${look.pid} is gone` : "no holder"}): not removed; stop every old launcher of this app, then remove ${path} by hand`);
    n++;
    // Stale: one run at a time recovers, and what it removes is what it observed.
    const out = io.recovering(() => {
      const again = lockLook(io, path);
      if (again) {
        const av = lockVerdict(again.holder, again.pid > 0 && io.alive(again.pid), again.ageMs, graceMs, again.isFile);
        if (av === "unknown") throw unknownHolder(path, again);
        if (av === "busy") return { got: false, pid: again.pid };
        if (av === "pending") return null;
        if (!sameHolder(look, again)) return null; // another holder than the one judged stale: judged again
        lockRemoveStale(io, path, again);
      }
      const c = lockClaim(io, path);
      return c ? { got: true, stage: c.stage } : null;
    });
    if (out) return out;
  }
  throw new Error(`release-cron lock: ${path}: not taken after ${tries} attempts; run not started`);
};

// Gives the lock back: the lock is removed only when it is this run's (its pid, and, when `stage` is given, a link to that staging directory),
// by renaming it away first so the lock is gone in one step, then the link and the staging directory deleted. A lock that is not there or is
// another run's is left; a pid file that cannot be read, or a lock that cannot be removed, throws (the run holds a lock it cannot give back: a
// replacement would find a live holder and skip, silently).
export const lockRelease = (io, path, stage) => {
  let st;
  try { st = io.lstat(path); } catch (e) { if (e && e.code === "ENOENT") return "none"; throw lockFail("lstat", path, e); }
  let text;
  try { text = io.readFile(`${path}/pid`); } catch (e) {
    if (e && e.code === "ENOENT") return "none";
    throw lockFail("read pid in", path, e);
  }
  if (text.trim() !== String(io.pid)) return "not ours";
  let target = null;
  if (st.isLink) { try { target = io.readlink(path); } catch (e) { throw lockFail("readlink", path, e); } }
  if (stage !== undefined && target !== stage) return "not ours";
  const gone = `${path}.gone.${io.pid}.${io.uuid()}`;
  try { io.rename(path, gone); } catch (e) { throw lockFail("give back", path, e); }
  if (st.isLink) {
    try { io.unlink(gone); } catch { /* litter beside a released lock */ }
    try { io.remove(`${folderOf(path)}/${target}`); } catch { /* litter */ }
  } else { try { io.remove(gone); } catch { /* litter */ } }
  return "released";
};

// The release preview's record (`<state>/lock.preview`, PRONTO-1032): written while the run holds the app's lock and BEFORE the preview's `up`
// starts, removed only once its `down` has succeeded. A run killed meanwhile (SIGKILL, power) leaves it, and the next run that takes the
// lock finds it (previewRecordStop) and stops with the cleanup, never deleting it itself: the namespace and worktree of that preview may still
// be in use. `text` is previewRecord's JSON; `io`: writeFile, link, unlink, remove, uuid, pid. It is written whole (a file of its own, then
// link(2), which refuses a record that exists), so a reader sees none or all of it, and an existing record is never overwritten.
export const previewRecord = (pv, dir, pid, at) => JSON.stringify({ up: pv.up, down: pv.down, dir, pid, at });

export const previewRecordWrite = (io, path, text) => {
  const tmp = `${path}.${io.pid}.${io.uuid()}.tmp`;
  try { io.writeFile(tmp, text); io.link(tmp, path); } catch (e) {
    try { io.remove(tmp); } catch { /* none */ }
    throw lockFail("write preview record", path, e);
  }
  try { io.remove(tmp); } catch { /* a stray file beside the record, harmless */ }
};

export const previewRecordClear = (io, path) => {
  try { io.unlink(path); } catch (e) { if (!e || e.code !== "ENOENT") throw lockFail("remove preview record", path, e); }
};

// A preview run under its record: the record is written first (a failure to write stops the run before `up`), `body` runs the preview
// (up, the checks, down) and reports `{ downCode }` (the exit of `down`, null if it never ran); the record goes only on a `down` that exited 0.
// A throw from `body`, or a `down` that failed, keeps it.
export const previewRecorded = async (io, path, text, body) => {
  previewRecordWrite(io, path, text);
  const out = await body();
  if (out && out.downCode === 0) previewRecordClear(io, path);
  return out;
};

// The environment the preview's commands run in (PRONTO-1076): the release lane for any slot they claim. `up`'s (`forUp`) also names the cancel marker in RELEASE_CRON_PREVIEW_CANCEL, and only there: it is
// the app's `up` that sets STACK_CANCEL_FILE (harness tests/slot.ts: a claim of the one command that may be cancelled gives up when the file appears, exit `slotGaveUp`), so that no claim a command
// starts in its turn, halfway through a deploy, can. `down` gets no marker: it is never cancelled. The driver sets no STACK_CANCEL_FILE and passes none it inherited. The slot wait (STACK_WAIT_MINUTES)
// is the run's own environment's, never set here, and what the run's environment holds for these names never decides them.
export const previewEnv = (inherited, marker, forUp) => {
  const { STACK_CANCEL_FILE: _a, RELEASE_CRON_PREVIEW_CANCEL: _b, ...rest } = inherited;
  return { ...rest, STACK_PRIORITY: "release", ...(forUp ? { RELEASE_CRON_PREVIEW_CANCEL: marker } : {}) };
};
// The cancel markers (`preview.cancel.<pid>`, one per run) among the names in the state folder whose run is gone (`alive(pid)`): left by a run that was killed, and removed by the next.
export const previewMarkersGone = (names, alive) => names.filter((n) => /^preview\.cancel\.[0-9]+$/.test(n) && !alive(Number(n.split(".")[2])));
// The exit of a command whose queued slot claim gave up because its cancel marker appeared (tests/slot.ts CANCELLED_EXIT).
export const slotGaveUp = 75;
// The cancel marker made ready before `up`: a leftover is removed. Only "not found" is nothing to say: any other error (a folder where the file should be, no right to remove it) returns the reason, and the
// preview does not start, since a stale marker would make `up` skip what the run still needs. `io.remove(path)` throws as Deno.removeSync does.
export const previewMarkerReset = (io, path) => {
  try { io.remove(path); return ""; } catch (e) { return e?.name === "NotFound" ? "" : `the preview's cancel marker ${path} cannot be removed (${e?.message ?? e}): the preview is not started`; }
};
// The marker written when the preview is cancelled: a failure says one line (once), and never throws, whatever `io.say` does. Returns whether it was written.
export const previewMarkerWrite = (io, path, text, told) => {
  try { io.write(path, text); return true; } catch (e) {
    if (!told.done) { told.done = true; try { io.say(`the preview's cancel marker ${path} could not be written (${e?.message ?? e}): a command of the preview that looks for it will not see the cancel`); } catch { /* a log that fails cannot fail the run */ } }
    return false;
  }
};
// How long a preview with no forward is waited for to answer `/` below 500 before the probes: `up` (the node's release@k8s
// --preview=rc) can return while the rollout is still going, and a long-lived origin may still serve the previous rc.
export const previewAnswerWait = 10 * 60_000;

// The release preview's checks under `io` (the driver's effects, so the cases hold the order): `up`, the port check and the
// forward (only with `pv.reach`), the wait for `/`, the probes, and always `down`. Returns `{ bad, downCode }`.
// io: up() and down() -> {code}; heldOnce() -> the addresses that answer on the preview's port now; startReach(cmd) -> {status:
// Promise<{code}>, stop()}; ask(path, spec) -> {status, body, location} (spec null for `/`), throwing when nothing answers; sleep(ms),
// now(), say(text), stopped(); `probes` the [name, spec] list the preview is asked; `signal` the reason a signal gives.
export const previewRun = async (pv, io, probes, signal) => {
  const bad = [];
  let reach;
  let downCode = null;
  // An `up` that ended with ssh's own 255 (the connection dropped) says nothing of the node: the deployment may still be running there, and a
  // `down` started now could be followed by resources the deployment still creates. The preview's state is unknown, so no `down` runs and its
  // record stays: the next run stops on it and names the cleanup, a person's once the node's deployment is known to have ended.
  let unknown = false;
  try {
    const up = await io.up();
    unknown = sshDropped(up.code);
    if (unknown) bad.push(`the preview (${pv.up.join(" ")}) lost its connection (exit ${up.code}): what runs on the node is unknown, so it is not removed and its record stays`);
    // A queued slot claim of `up` that gave up for the cancel marker is the cancel's doing, not a failure of the preview.
    else if (up.code === slotGaveUp && io.stopped()) io.say(`the preview's up gave up its queued slot claim: the run was cancelled`);
    else if (up.code !== 0) bad.push(`the preview (${pv.up.join(" ")}) failed (exit ${up.code})`);
    else if (!io.stopped() && pv.reach) {
      // The port is the forward's alone (previewPortAddresses): what answers there now is someone else's listener, which the
      // probes would ask in the preview's place. A listener still closing (the kill rehearsal's own forward on the same port) is given
      // 30 s to go; one that stays fails the preview, naming what it answered. Only a refused connection is a free address.
      let held = [];
      for (let waited = 0; !io.stopped(); waited += 2) {
        held = await io.heldOnce();
        if (held.length === 0 || waited >= 30) break;
        await io.sleep(2_000);
      }
      // Stopped while waiting: the stop is the run's cause, not the port.
      if (io.stopped()) held = [];
      const why = previewPortHeld(pv.origin, held);
      if (why) bad.push(why);
    }
    if (up.code === 0 && !bad.length && !io.stopped()) {
      // In a process group of its own, so ending it ends the ssh forward and what it started; its stdin stays open (nothing
      // is written to it), which is how the remote side knows to stop: it reads it until the connection closes.
      const fwd = pv.reach;
      if (fwd) reach = io.startReach(fwd);
      // `/` is asked until it answers below 500 (the forward takes a moment, as a cold pod's first page does).
      // With a forward: one that exits first (the ssh dropped, the remote port-forward ended) fails the preview, since waiting on
      // would hold the app's release lock for ever. With none (a long-lived https origin) nothing ends the loop but an answer or the
      // deadline `previewAnswerWait`: `up` may return before the rollout is done, and the old rc may still be serving.
      // The probes can pin the new rc only through what a body says (`has`) or a redirect (`location`); they read no header,
      // so an app that needs the served commit checked puts it in a page body and names it in a probe's `has`.
      let gone;
      reach?.status.then((x) => { gone = x; });
      let said = 0;
      const began = io.now();
      for (;;) {
        if (io.stopped()) break;
        try { const r = await io.ask("/", null); if (r.status < 500) break; } catch { /* not up yet */ }
        if (fwd && gone) { bad.push(`the preview's forward (${fwd.join(" ")}) exited (code ${gone.code}) before ${pv.origin} answered`); break; }
        if (!fwd && io.now() - began >= previewAnswerWait) { bad.push(`${pv.origin} did not answer below 500 within ${previewAnswerWait / 60_000} min of the preview's up`); break; }
        if (io.now() - said >= 5 * 60_000) { said = io.now(); io.say(`preview: still waiting for ${pv.origin}`); }
        await io.sleep(5_000);
      }
      // A forward that never bound (ExitOnForwardFailure on a port something else holds) has exited by now: what answered was
      // that other listener, not the preview.
      if (!bad.length && fwd && gone) bad.push(`the preview's forward (${fwd.join(" ")}) exited (code ${gone.code}): what answered on ${pv.origin} was not the preview`);
      if (!bad.length) for (const [name, p] of probes) {
        if (io.stopped()) break;
        try {
          const r = await io.ask(p.path, p);
          const v = probe(p, r.status, r.body, r.location);
          if (v) bad.push(`${name} ${v}`);
        } catch (e) { bad.push(`${name} ${p.path}: ${e.message}`); }
      }
    }
    // Stopped by a signal before its checks ran: no pass to read (a race loser's cancel is no failure).
    if (io.interrupted() && !bad.length) bad.push(signal);
  } finally {
    if (reach) { try { await reach.stop(); } catch { /* already gone */ } }
    // `down` is idempotent (a preview already gone is removed), so a failure, most often ssh's own 255 when the connection to the node dropped
    // ("Read from remote host: Operation timed out", seen on a run that had passed its kill rehearsal), is tried again after a pause:
    // 15 s, 30 s, 60 s. A preview still standing after the last try fails the run, as ever.
    if (!unknown) {
      let down = await io.down();
      for (const wait of [15, 30, 60]) {
        if (down.code === 0) break;
        io.say(`preview: removing the preview failed (exit ${down.code}); again in ${wait} s`);
        await io.sleep(wait * 1000);
        down = await io.down();
      }
      downCode = down.code;
      // A preview left standing fails the run before the release: its namespace and what runs there stay until someone
      // removes them, which a run that reads as released would hide.
      if (down.code !== 0) { const m = `removing the preview (${pv.down.join(" ")}) failed (exit ${down.code})`; bad.push(m); io.say(`preview: ${m}`); }
    }
  }
  return { bad, downCode };
};

// A signal's wait, each tick: "kill" the children still alive once their grace is over, "done" when the children are gone and no
// preview is left (`previews`: its `up`, which a signal never stops, and its `down`), or when `grace` + `teardown` ms have passed with no
// preview left (a stuck child is bounded; a preview's remote operation is waited for, since a lock given back under it would let the next
// run start beside it), else "wait". The lock goes at "done".
export const signalStep = (childrenAlive, previews, elapsed, grace, teardown) =>
  previews === 0 && elapsed >= grace + teardown ? "done"
  : !childrenAlive && previews === 0 ? "done"
  : childrenAlive && elapsed >= grace ? "kill"
  : "wait";

// A git fetch that lost a race for a ref's lock file (another fetch of the same repository, a gc, or a concurrent
// run's own): git says "cannot lock ref" or "Unable to create '<ref>.lock': File exists". The lock is held for
// milliseconds, so the fetch is tried again; any other failure (auth, network, a bad ref) is said at once (PRONTO-704).
export const lockedRef = (err) => /cannot lock ref|unable to create '[^']*\.lock': file exists/i.test(err ?? "");
// Seconds to wait before fetch attempt n+1 after attempt n (1-based) lost a ref lock, or null when it is over: 3 tries.
export const fetchWait = (n, err) => lockedRef(err) && n < 3 ? [2, 5][n - 1] : null;
// A git that reached github.com through the system's osxkeychain helper in a session that cannot unlock the
// login Keychain (a cd run's bisect, with no GH_TOKEN of the dead job and a locked screen): "failed to get: -25308"
// (errKCInteractionNotAllowed), PRONTO-888. Nothing a retry or another helper in that session can mend.
export const keychainLocked = (err) => /failed to get: -25308|-25308\b.*keychain|interaction with the security server is not allowed/i.test(err ?? "");

// Only an ssh transport failure (exit 255) is worth reading the serving command again: any other failure says what is wrong.
export const servingRetryable = (code) => sshDropped(code);
// While the node is read for a release whose ssh dropped: "wait" for the next read after an ssh transport failure, "fail" at once for any other exit (the serving command ran and failed).
export const rescueReadStep = (code) => servingRetryable(code) ? "wait" : "fail";

// The outcome a run ends with once a signal came: its stop, never a verdict (no gap, no bisect). A
// release that had already landed keeps its outcome.
export const endWhenInterrupted = (interrupted, outcome) => interrupted && outcome !== outcomes.released ? outcomes.stopped : outcome;

// A reason with another appended (a throw after the run's own reason was set).
export const appendWhy = (prev, why) => prev ? `${prev}; ${why}` : why;
// The flags-released bookkeeping's result (`result`: recordFlagsReleased's) once its marker was written or not (`err`: the write's error, null when it
// was): a marker that could not be written is a bookkeeping failure with its path, apart from the deploy outcome (run.flagsReleased, never `outcome`).
// The job's exit once the flags-released bookkeeping ran (`result`: flagsBookkeeping's, null where the app names none): nonzero when it failed, so CD
// sees it. The run's outcome and its confirmed revision stay what they were (a deploy that served is released or skipped); the next wake writes the
// marker again without redeploying (flagsReleasedDue).
export const flagsExit = (result) => result && result !== "ok" ? 1 : 0;
export const flagsBookkeeping = (result, path, err) => result === "ok" && err ? `failed (the marker ${path} was not written: ${String(err).split("\n")[0]})` : result;
