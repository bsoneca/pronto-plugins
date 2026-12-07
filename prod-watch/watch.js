// What prod-watch does with Cloud Logging entries once read (prod-watch.ts reads them): each
// entry's message, its fingerprint (the message with ids, numbers and addresses taken out, and the
// first frame of the app's own code), the groups those make, which are noise by a rule
// (prod-watch/schema.cue), and what a run reports against the ledger of known fingerprints. Pure functions,
// held by the cases in tests/unit/*.cue; prod-watch/README.md says how it is used.
import { createHash } from "node:crypto";

// Colour codes, kept or with their escape lost ("[0m").
// deno-lint-ignore no-control-regex -- the escape is what a colour code starts with
const ANSI = /\u001b?\[[0-9;]*m/g;
// A timestamp at the start of a line: 2026-11-01T06:36:58.936Z, 2026/11/01 06:36:58, 06:36:58.936.
const STAMP = /^(\d{4}[-/]\d\d[-/]\d\d[T ]\d\d:\d\d:\d\d(?:[.,]\d+)?Z?|\d\d:\d\d:\d\d(?:\.\d+)?)\s*/;
const UUID = /\b[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\b/gi;
const EMAIL = /[\w.+-]+@[\w-]+(?:\.[\w-]+)+/g;
const JWT = /\beyJ[\w-]+\.[\w-]+\.[\w-]+/g;
const BEARER = /\b(Bearer|Basic)\s+[\w.~+/=-]+/gi;
// key=value, key: value and "key":"value" where the key names a secret or a person.
const SECRET_KEY = "token|secret|password|passwd|api[_-]?key|apikey|authorization|cookie|session|signature|sig|code|refresh|access_token|id_token";
const PERSON_KEY = "name|display_name|displayname|nickname|nick|username|user_name|player|email|phone|phone_number";
const KEYED = new RegExp(`("?\\b(?:${SECRET_KEY}|${PERSON_KEY})"?\\s*[:=]\\s*)((?:Bearer|Basic)\\s+[^\\s&,;)}]+|"[^"]*"|[^\\s&,;)}]+)`, "gi");
const IPV4 = /\b\d{1,3}(?:\.\d{1,3}){3}(?::\d+)?\b/g;
// IPv6, bracketed with a port or bare: hex groups and colons, three groups at least, with a "::" or
// a hex letter (so never a time of day).
const IPV6_LIKE = /\[?\b[0-9a-f]{1,4}(?::[0-9a-f]{0,4}){2,7}\b\]?(?::\d+)?/gi;
// A phone number: a + or a run of digits with separators, ten digits or more.
const PHONE = /\+\d[\d\s().-]{8,}\d|\b\d{2,4}[\s.-]\d{3,5}[\s.-]\d{4}\b/g;
// A long token: hex or base64 of 24 characters and more, with a digit and a letter in it (so never
// a name_like_this).
const TOKEN = /\b(?=[A-Za-z0-9+/_-]*\d)(?=[A-Za-z0-9+/_-]*[A-Za-z])[A-Za-z0-9+/_-]{24,}={0,2}/g;
const HEX = /\b(?:0x)?[0-9a-f]*\d[0-9a-f]*[a-f][0-9a-f]*\b|\b(?:0x)?[0-9a-f]*[a-f][0-9a-f]*\d[0-9a-f]*\b/gi;
// A query's value, up to the next parameter, a space, a quote, a bracket, or a colon a space follows.
const QUERY_VALUE = /([?&][\w.[\]-]+)=[^&\s)"']*?(?=[&\s)"']|:\s|:$|$)/g;
const NUMBER = /\d+/g;

// A Python traceback a service wrote a line an entry (pronto-llm's), put back into one entry: from
// its "Traceback" line, the lines after it of the same instance within two seconds, up to and with
// the exception's own line, and on through a chained traceback ("During handling ...").
const CHAIN = /^(During handling of the above exception|The above exception was the direct cause)/;
export function stitch(entries) {
  const out = [];
  const open = new Map();
  // The text entry of each instance's container a continuation goes on.
  const more = new Map();
  const where = (e) => `${e.resource?.labels?.service_name}|${e.resource?.labels?.revision_name}|${e.labels?.instanceId ?? ""}|${e.labels?.container_name ?? ""}`;
  for (const e of entries) {
    const line = typeof e.textPayload === "string" ? clean(e.textPayload) : null;
    const w = where(e);
    const t = open.get(w);
    const near = t && Math.abs(Date.parse(e.timestamp) - Date.parse(t.last)) <= 2000;
    if (line !== null && t && near && !e.httpRequest) {
      if (t.ended && !(CHAIN.test(line) || /^Traceback \(most recent call last\)/.test(line) || line === "")) { open.delete(w); }
      else {
        t.entry.textPayload += `\n${e.textPayload}`;
        t.last = e.timestamp;
        // The exception's own line: not indented, not a frame, not a marker; a chain goes on after it.
        if (/^\S/.test(e.textPayload) && !/^(File "|Traceback|During handling|The above exception)/.test(line)) t.ended = true;
        else if (CHAIN.test(line) || /^Traceback/.test(line)) t.ended = false;
        continue;
      }
    }
    if (line !== null && /^Traceback \(most recent call last\)/.test(line)) {
      const entry = { ...e, textPayload: e.textPayload };
      open.set(w, { entry, last: e.timestamp, ended: false });
      out.push(entry);
      continue;
    }
    // A line that goes on the one before (CONTINUES) joins it: JS frames, a Java cause, a Go goroutine.
    const p = more.get(w);
    if (line !== null && p && !e.httpRequest && Math.abs(Date.parse(e.timestamp) - Date.parse(p.last)) <= 2000 && CONTINUES.test(e.textPayload)) {
      p.entry.textPayload += `\n${e.textPayload}`;
      p.last = e.timestamp;
      continue;
    }
    if (line !== null && !e.httpRequest) {
      const entry = { ...e };
      more.set(w, { entry, last: e.timestamp });
      out.push(entry);
      continue;
    }
    out.push(e);
  }
  return out;
}

// --- A node's logs (prodWatch.node): what VictoriaLogs holds of an app's pods, as entries. ---

// What Cloud Run's log filter calls a line that may be a bug when it carries no severity.
const ERRORISH = /(error|panic|exception|traceback|fatal|refused|failed)/i;
// A line's level: a name (pino's and zap's "warn", logrus's "warning") or pino's number.
const LEVELS = { trace: "DEBUG", debug: "DEBUG", info: "INFO", notice: "NOTICE", warn: "WARNING", warning: "WARNING", err: "ERROR", error: "ERROR", crit: "CRITICAL", critical: "CRITICAL", fatal: "CRITICAL", panic: "CRITICAL", alert: "ALERT", emerg: "EMERGENCY" };
const PINO = { 10: "DEBUG", 20: "DEBUG", 30: "INFO", 40: "WARNING", 50: "ERROR", 60: "CRITICAL" };
const PG = { DEBUG: "DEBUG", LOG: "INFO", INFO: "INFO", NOTICE: "NOTICE", WARNING: "WARNING", ERROR: "ERROR", FATAL: "CRITICAL", PANIC: "EMERGENCY" };
// Vector writes pino's numbers as strings ("50").
const levelOf = (l) => (/^\d+$/.test(String(l)) ? PINO[Number(l)] : LEVELS[String(l ?? "").toLowerCase()]) ?? "DEFAULT";
// A plain line's severity when it says so ("level=warn", "[error]", "ERROR: ..."), else DEFAULT.
function severityOf(text) {
  const m = text.match(/(?:\blevel=|\[|^)\s*"?(warn(?:ing)?|error|fatal|critical|panic)\b/i);
  return m ? LEVELS[m[1].toLowerCase()] : "DEFAULT";
}
// A line that goes on the one before: indented (a frame, a source line), a cause, a Go goroutine.
export const CONTINUES = /^(\s+\S|Caused by:|goroutine \d+ \[|\.\.\. \d+ more)/;

// The image a container runs, as the revision a report names: its tag, or for `latest` (release@k8s
// pushes that) the first twelve hexadecimal characters of its digest.
export function revisionOf(image = "", imageID = "") {
  const tag = image.replace(/@.*$/, "").match(/:([^:/]+)$/)?.[1];
  if (tag && tag !== "latest" && !/^[0-9a-f]{64}$/.test(tag)) return tag;
  return (imageID || image).match(/sha256:([0-9a-f]{12})/)?.[1] ?? "";
}

// A Deployment's pod is <deployment>-<hash>-<id>, the hash its ReplicaSet's (the revision of its
// template): the Deployment and the hash, or the name itself for any other pod.
export function ownerOf(pod) {
  const m = String(pod).match(/^(.+)-([a-z0-9]{6,10})-[a-z0-9]{5}$/);
  return m ? { deployment: m[1], hash: m[2] } : { deployment: String(pod), hash: "" };
}

// The containers of the named Deployments' pods now (`kubectl get pods -o json`; none named, every
// Deployment's): each with the image's revision and when it started.
export function podsOf(podList, deployments = []) {
  const out = [];
  for (const p of podList?.items ?? []) {
    const rs = (p.metadata?.ownerReferences ?? []).find((o) => o.kind === "ReplicaSet")?.name ?? "";
    const o = ownerOf(`${rs}-xxxxx`);
    if (!o.hash || (deployments.length && !deployments.includes(o.deployment))) continue;
    for (const c of p.status?.containerStatuses ?? []) {
      out.push({ pod: p.metadata.name, deployment: o.deployment, hash: o.hash, container: c.name, revision: revisionOf(c.image, c.imageID), startedAt: c.state?.running?.startedAt ?? "" });
    }
  }
  return out;
}

// The entries VictoriaLogs' NDJSON (or its objects, a list) holds (/select/logsql/query, one object a line with _time, _msg, pod,
// container, level and a JSON line's json.error and json.stack_trace): the service the pod's
// Deployment, the revision its ReplicaSet's hash, the instance the pod. A line is a text entry, or,
// when it carries json.* fields, a jsonPayload; its level is the entry's severity. A stack
// (Python's traceback, JS's frames, Java's causes, Go's goroutines) is put into one entry. Only
// what may be a bug, as Cloud Run's filter reads it (prod-watch.ts): a warning or worse, a line that
// says it failed, or a lifecycle marker. `starts` (podsOf) gives each container's start after
// `from` the "Starting new instance" marker that opens its pod's start window.
/** @param {string | object[]} ndjson @param {{from?: string, lifecycle?: Record<string, any>, starts?: {pod: string, container: string, startedAt: string}[]}} [opts] */
export function logEntries(ndjson, { from = "", lifecycle = {}, starts = [] } = {}) {
  const records = [];
  for (const l of Array.isArray(ndjson) ? ndjson : String(ndjson).split("\n")) {
    let r = l;
    if (typeof l === "string") {
      if (!l.trim()) continue;
      try { r = JSON.parse(l); } catch (e) { throw new Error(`VictoriaLogs: a line that is not JSON (${e.message}): ${l.slice(0, 200)}`); }
    }
    if (!r || typeof r._time !== "string" || typeof r.pod !== "string") throw new Error(`VictoriaLogs: a record with no _time or pod: ${JSON.stringify(r).slice(0, 200)}`);
    records.push({ ...r, _time: r._time.replace(/(\.\d{3})\d*Z$/, "$1Z").replace(/(\d\d:\d\d:\d\d)Z$/, "$1.000Z") });
  }
  records.sort((a, b) => (a._time < b._time ? -1 : a._time > b._time ? 1 : 0));
  const where = (timestamp, pod, container) => {
    const o = ownerOf(pod);
    return { timestamp, resource: { labels: { service_name: o.deployment, revision_name: o.hash } }, labels: { container_name: container, instanceId: pod } };
  };
  const entries = [];
  for (const r of records) {
    const body = String(r._msg ?? "").replace(/\r$/, "");
    if (!body.trim()) continue;
    const base = where(r._time, r.pod, r.container);
    const level = levelOf(r.level);
    // CloudNativePG's line is {"msg": "record", "record": {"error_severity", "message", ...}} at level
    // info: the database's severity and message are the record's.
    if (r["json.record.message"]) {
      entries.push({ ...base, severity: PG[String(r["json.record.error_severity"]).toUpperCase()] ?? level, textPayload: r["json.record.message"] });
      continue;
    }
    // An access log line (Caddy's) is a request, as Cloud Run's httpRequest is: named by its status,
    // method and path, never its query, and never reported answered below 500.
    const status = Number(r["json.status"]);
    if (status && r["json.request.uri"]) {
      if (status < 500) continue;
      entries.push({ ...base, severity: level, httpRequest: { status, requestMethod: r["json.request.method"] ?? "", requestUrl: r["json.request.uri"] } });
      continue;
    }
    if (r["json.msg"] || r["json.error"] || r["json.err"] || r["json.stack_trace"] || r["json.stack"]) {
      const why = r["json.error"] ?? r["json.err"];
      entries.push({ ...base, severity: level, jsonPayload: { message: why ? `${body}: ${why}` : body, stack_trace: r["json.stack_trace"] ?? r["json.stack"] ?? "" } });
    } else {
      const said = severityOf(body);
      entries.push({ ...base, severity: RANK[level] >= RANK.WARNING || said === "DEFAULT" ? level : said, textPayload: body });
    }
  }
  // Text lines that go on one another are one entry (stitch), then only what may be a bug is kept.
  const out = stitch(entries).filter((e) => {
    if (e.httpRequest || RANK[e.severity] >= RANK.WARNING) return true;
    const t = clean(messageOf(e));
    // A line that says it failed, as text or as the message of a JSON line (a request is named by its status, not its words).
    if (ERRORISH.test(t)) return true;
    return Object.values(lifecycle).some((l) => new RegExp(l.marker).test(t));
  });
  for (const c of starts) {
    if (c.startedAt && c.startedAt > from) out.push({ ...where(c.startedAt, c.pod, c.container), severity: "INFO", textPayload: "Starting new instance. Reason: container started" });
  }
  return out;
}

// What a LogsQL query asks for an app's pods since the last pass (prod-watch.ts sends it on stdin,
// with start and end as parameters): the namespace's lines, of the named containers and Deployments,
// that may be a bug or go on a stack, as logEntries reads them; nothing else leaves the node. Each
// name is a plain word, as the schema holds it.
/** @param {{namespace: string, containers?: string[], deployments?: string[]}} node
 *  @param {Record<string, {marker: string}>} [lifecycle] the markers of prodWatch.lifecycle, each a line to read */
export function logsQuery({ namespace, containers = [], deployments = [] }, lifecycle = {}) {
  const word = /^[a-z0-9]([a-z0-9.-]*[a-z0-9])?$/;
  for (const w of [namespace, ...containers, ...deployments]) if (!word.test(w)) throw new Error(`${JSON.stringify(w)}: not a plain name`);
  const markers = markersOf(lifecycle).map((r) => ` OR _msg:~${logsqlRe(r)}`).join("");
  const lines = `(level:~\`(?i)^(warn|warning|error|err|fatal|critical|crit|panic|alert|emerg|40|50|60)$\` OR json.record.error_severity:~\`^(WARNING|ERROR|FATAL|PANIC)$\` OR json.status:>=500 OR _msg:~\`(?i)(error|panic|exception|traceback|fatal|refused|failed|SIGTERM|Container terminated)\` OR _msg:~\`${CONTINUES.source}\`${markers})`;
  return [
    `{namespace="${namespace}"}`,
    ...(containers.length ? [`container:in(${containers.map((c) => `"${c}"`).join(",")})`] : []),
    ...(deployments.length ? [`pod:~\`^(${deployments.map((d) => d.replace(/\./g, "\\.")).join("|")})-[a-z0-9]+-[a-z0-9]+$\``] : []),
    lines,
    FIELDS,
    "| sort by (_time)",
  ].join(" ");
}
const FIELDS = "| fields _time,_msg,pod,container,level,json.error,json.err,json.stack_trace,json.stack,json.msg,json.status,json.request.method,json.request.uri,json.record.error_severity,json.record.message";
// The lookback's query: the same streams, only the lifecycle markers, the newest first, so a
// read cut at its limit keeps the markers nearest the range.
/** @param {{namespace: string, containers?: string[], deployments?: string[]}} node @param {Record<string, {marker: string}>} [lifecycle] */
export function markersQuery({ namespace, containers = [], deployments = [] }, lifecycle = {}) {
  const word = /^[a-z0-9]([a-z0-9.-]*[a-z0-9])?$/;
  for (const w of [namespace, ...containers, ...deployments]) if (!word.test(w)) throw new Error(`${JSON.stringify(w)}: not a plain name`);
  const res = markersOf(lifecycle);
  return [
    `{namespace="${namespace}"}`,
    ...(containers.length ? [`container:in(${containers.map((c) => `"${c}"`).join(",")})`] : []),
    ...(deployments.length ? [`pod:~\`^(${deployments.map((d) => d.replace(/\./g, "\\.")).join("|")})-[a-z0-9]+-[a-z0-9]+$\``] : []),
    ...(res.length ? [`(${res.map((r) => `_msg:~${logsqlRe(r)}`).join(" OR ")})`] : []),
    FIELDS,
    "| sort by (_time) desc",
  ].join(" ");
}

// The last release release-cron's log says (release-cron.log: "<time> <app> released <sha8> <sha>: ..."):
// its commit and when, or null.
export function releasedOf(log, app) {
  const re = new RegExp(`^(\\S+) ${app.replace(/[^\w-]/g, "\\$&")} released ([0-9a-f]{8}) ([0-9a-f]{40})\\b`);
  let found = null;
  for (const l of String(log).split("\n")) {
    const m = l.match(re);
    if (m) found = { at: m[1], short: m[2], sha: m[3] };
  }
  return found;
}

// A time in Brasília, "13/11 08:00 BRT".
export function brt(iso) {
  const d = new Date(iso);
  if (Number.isNaN(d.getTime())) return String(iso);
  const p = Object.fromEntries(new Intl.DateTimeFormat("en-GB", { timeZone: "America/Sao_Paulo", day: "2-digit", month: "2-digit", hour: "2-digit", minute: "2-digit", hourCycle: "h23" }).formatToParts(d).map((x) => [x.type, x.value]));
  return `${p.day}/${p.month} ${p.hour}:${p.minute} BRT`;
}

// The text of an entry: its text, its JSON's message, or for a request its status, method and path.
export function messageOf(entry) {
  if (entry.httpRequest) {
    const r = entry.httpRequest;
    let path = r.requestUrl ?? "";
    try { path = new URL(path).pathname; } catch { path = path.replace(/\?.*/, ""); }
    return `HTTP ${r.status} ${r.requestMethod ?? ""} ${path}`.trim();
  }
  if (typeof entry.textPayload === "string") return entry.textPayload;
  const j = entry.jsonPayload ?? {};
  const m = j.message ?? j.msg ?? j.error ?? j.err;
  if (typeof m === "string") return [m, j.stack_trace ?? j.stack ?? ""].filter(Boolean).join("\n");
  return JSON.stringify(j);
}

// The message as written, its colour codes, leading timestamp and trailing whitespace off.
export function clean(text) {
  return String(text).replace(ANSI, "").split("\n").map((l) => l.replace(STAMP, "").trimEnd()).join("\n").trim();
}

// A line with everything that varies from one occurrence to the next taken out.
export function normalize(line) {
  return clean(line)
    // A collector's line: "warn\tsource\tmessage\t{fields}": the fields vary, the rest says what.
    .replace(/\t\{.*$/s, "")
    .replace(/\t/g, " ")
    .replace(/pid=<[\d.]+>/g, "pid=<…>")
    .replace(/request_id=\S+/g, "request_id=<…>")
    .replace(UUID, "<uuid>")
    .replace(EMAIL, "<email>")
    .replace(JWT, "<jwt>")
    .replace(IPV4, "<ip>")
    .replace(IPV6_LIKE, (m) => (/::|[a-f]/i.test(m) ? "<ip>" : m))
    .replace(QUERY_VALUE, "$1=…")
    .replace(HEX, (m) => (m.length >= 6 ? "<hex>" : m))
    .replace(NUMBER, "N")
    .replace(/\s+/g, " ")
    .trim();
}

// What the message says went wrong: a traceback's last line, else its first line.
export function titleOf(text) {
  // A collector's fields after its message ("\t{...}") vary and say nothing of what.
  const raw = clean(text).replace(/\t\{.*$/gm, "").split("\n").map((l) => l.trim());
  const lines = raw.filter(Boolean);
  if (!lines.length) return "";
  if (NU_HEADER.test(lines[0])) {
    const msg = nushellMessage(raw);
    if (msg) return msg;
  }
  if (/^Traceback \(most recent call last\)/.test(lines[0])) {
    const last = [...lines].reverse().find((l) => !/^(File "|\^+$|~+)/.test(l) && !/^During handling|^The above exception/.test(l));
    return last ?? lines[0];
  }
  return lines[0];
}

// Nushell's report opens with its error code ("Error: nu::shell::error"), the same for every failure. The
// message is the first "x" line under it ("×" on a terminal, "x" in a log), its wrapped lines the "|" lines
// after it, joined up to the first blank one, the source box (",-[") or a line that ends in ":" (what follows
// is output the message quotes, like buildx's progress), uncapped: keyOf caps what it normalized. A message that
// ends in a nested "Error: nu::..." is titled "outer: inner", the inner being the first nested "x" line.
const NU_HEADER = /Error: nu::\S+$/;
const NU_NESTED = /:?\s*Error: nu::\S+$/;
const NU_MARK = /^[x×]\s+\S/;
const NU_CAP = 200;
function nushellMessage(raw) {
  const i = raw.findIndex((l) => NU_MARK.test(l));
  if (i < 0) return "";
  let msg = raw[i].replace(/^[x×]\s+/, "");
  const piped = [];
  for (let j = i + 1; j < raw.length && raw[j].startsWith("|"); j++) piped.push(raw[j].replace(/^\|\s?/, ""));
  let wrapping = true;
  for (const l of piped) {
    const t = l.trim();
    if (!t || /^,-\[/.test(t) || msg.endsWith(":")) wrapping = false;
    if (!wrapping) break;
    msg += /[-/]$/.test(msg) ? t : ` ${t}`;
  }
  if (NU_NESTED.test(msg)) {
    const outer = msg.replace(NU_NESTED, "");
    const inner = piped.map((l) => l.trim()).find((l) => NU_MARK.test(l));
    return inner ? `${outer}: ${inner.replace(/^[x×]\s+/, "")}` : outer || msg;
  }
  return msg.replace(/:?\s*Error: .*$/, "") || msg;
}

// The frames of a stack: Python's `File "path", line N, in fn` and JS's `at fn (path:line:col)`.
export function framesOf(text) {
  const out = [];
  for (const l of clean(text).split("\n")) {
    let m = l.match(/File "([^"]+)", line \d+, in (\S+)/);
    if (m) { out.push({ file: m[1], fn: m[2] }); continue; }
    m = l.match(/^\s*at (?:(?:async )?([^\s(]+) \()?((?:file|ext|node|https?):[^\s)]+?|\/[^\s)]+?)(?::\d+){1,2}\)?\s*$/);
    if (m) out.push({ file: m[2], fn: m[1] ?? "<anonymous>" });
  }
  return out;
}

// The frame of the app's own code nearest to where it failed: Python's innermost frame outside its
// dependencies, JS's outermost-first frame outside them; else the innermost frame at all.
const DEPENDENCY = /site-packages|dist-packages|node_modules|\/\.venv\/|^ext:|^node:|\/lib\/python\d/;
export function frameOf(text) {
  const frames = framesOf(text);
  if (!frames.length) return "";
  const python = /Traceback \(most recent call last\)/.test(text);
  const ordered = python ? [...frames].reverse() : frames;
  const f = ordered.find((x) => !DEPENDENCY.test(x.file)) ?? ordered[0];
  // The path from the dependency's root, else its last two parts: the same code wherever it is built.
  const file = f.file.replace(/^.*\/(?:site-packages|dist-packages|node_modules)\//, "").split("/").slice(-2).join("/");
  return `${file}:${f.fn}`;
}

// What groups entries: service, container, the normalized title and the app's frame.
export function keyOf(entry) {
  const text = messageOf(entry);
  const where = `${entry.resource?.labels?.service_name ?? "?"}/${entry.labels?.container_name ?? "-"}`;
  // A Nushell message is not capped before normalize, which changes a number's length: after it.
  const title = normalize(titleOf(text));
  return `${where}|${NU_HEADER.test(clean(text).split("\n")[0].trim()) ? title.slice(0, NU_CAP) : title}|${frameOf(text)}`;
}
export const fingerprint = (key) => createHash("sha1").update(key).digest("hex").slice(0, 10);

// A sample fit for a pull request: every secret, address, id and personal detail replaced.
export function redact(text, max = 600) {
  const s = clean(text)
    .replace(KEYED, (_, k) => `${k}<redacted>`)
    .replace(JWT, "<jwt>")
    .replace(BEARER, "$1 <redacted>")
    .replace(EMAIL, "<email>")
    .replace(UUID, "<uuid>")
    .replace(IPV4, "<ip>")
    .replace(IPV6_LIKE, (m) => (/::|[a-f]/i.test(m) ? "<ip>" : m))
    .replace(PHONE, "<phone>")
    .replace(TOKEN, "<token>");
  return s.length > max ? `${s.slice(0, max)}…` : s;
}

// When each instance started and began to stop: Cloud Run's markers (prodWatch.lifecycle) by
// instance, each phase a list of times.
export function windowsOf(entries, lifecycle) {
  const w = {};
  const markers = Object.entries(lifecycle ?? {}).map(([phase, l]) => [phase, new RegExp(l.marker)]);
  for (const e of entries) {
    const id = e.labels?.instanceId;
    if (!id) continue;
    const text = clean(messageOf(e));
    for (const [phase, re] of markers) {
      if (re.test(text)) ((w[id] ??= {})[phase] ??= []).push(e.timestamp);
    }
  }
  return w;
}
// An instance's marker times as milliseconds, sorted, once for a `windows` object (phasesOf asks for each entry of a run): 50,000
// rows of one pod would otherwise parse every marker time again for each of them.
const sortedTimes = new WeakMap();
const timesOf = (windows) => {
  let by = sortedTimes.get(windows);
  if (!by) sortedTimes.set(windows, by = new Map());
  return by;
};
// The phases an entry falls in, any of start and shutdown (from two seconds before its instance's marker to its
// seconds after; the two can overlap when an instance is stopped as it starts), or none: a list.
export function phasesOf(entry, windows, lifecycle) {
  const at = Date.parse(entry.timestamp);
  const id = entry.labels?.instanceId;
  const mine = windows?.[id] ?? {};
  const cache = windows ? timesOf(windows) : new Map();
  if (!cache.has(id)) cache.set(id, Object.fromEntries(Object.entries(mine).map(([phase, times]) => [phase, times.map((t) => Date.parse(t)).filter((t) => !Number.isNaN(t)).sort((x, y) => x - y)])));
  const sorted = cache.get(id);
  return Object.keys(mine).filter((phase) => {
    const within = (lifecycle?.[phase]?.within ?? 0) * 1000;
    // A marker t explains it when at - within <= t <= at + 2000: the first t from at - within, if it is not past at + 2000.
    const ts = sorted[phase];
    let lo = 0, hi = ts.length;
    while (lo < hi) { const mid = (lo + hi) >> 1; if (ts[mid] < at - within) lo = mid + 1; else hi = mid; }
    return lo < ts.length && ts[lo] <= at + 2000;
  });
}
// How far before a report's range a lifecycle marker can still explain an entry in it: the longest `within` of
// prodWatch.lifecycle, in ms (a marker opens its window for that long). An app's own longer `within` widens it.
/** @param {Record<string, {within: number}>} [lifecycle] */
export const lookbackOf = (lifecycle) => Math.max(0, ...Object.values(lifecycle ?? {}).map((l) => Number(l.within) || 0)) * 1000;
// The range the lookback reads: [from - lookbackOf, from]. `until` is `from` as the cursor wrote it, microseconds and all: a cut
// cursor keeps them, and a marker at or just before it must be read by this query or the range's, never by neither. Its entries feed
// the windows only (`group`'s context): never counted, hashed, kept in `seen`, nor moving the cursor. It is read apart from the
// report's range, with its own limit, so it never uses that one up.
/** @param {string} from @param {Record<string, {within: number}>} [lifecycle] */
export function lookbackRange(from, lifecycle) {
  // The cursor's `at` is read as strictly as any time (RFC 3339 in UTC, Z): it reaches a gcloud filter and an ssh command, so a
  // text that is not one fails the run here, before either.
  instant(from);
  return { since: new Date(Date.parse(from) - lookbackOf(lifecycle)).toISOString(), until: from };
}
// What a lookback read gives: the markers it did read (a failed read keeps what it had read before it failed), and whether it is
// incomplete (cut at its `limit`, or failed: `failed`). It never
// ends the run: a marker not read only leaves a line to alert as a bug, which an incomplete lookback says in the report
// (LOOKBACK_NOTE). An error flood that cuts the range's read makes the next lookback cover the same rows: failing the run on it
// would stop the watcher for good.
/** @template T @param {T[]} entries @param {number} limit @param {boolean} [failed] @returns {{entries: T[], incomplete: boolean}} */
export function lookbackRead(entries, limit, failed = false) {
  return { entries, incomplete: failed || entries.length >= limit };
}
export const LOOKBACK_NOTE = "lifecycle lookback incomplete: lines near the start may alert";

// The markers of prodWatch.lifecycle, as a query reads them. A marker is a regular expression the watcher runs as JavaScript's and the
// sources' `=~` run as RE2: the schema refuses any that is not valid RE2 (`regexp.Valid`), so each can be put in a query as it is.
/** @param {Record<string, {marker: string}>} [lifecycle] */
const markersOf = (lifecycle) => Object.values(lifecycle ?? {}).map((l) => l.marker);
// Cloud Logging's clause for the markers: each against the text of an entry and the messages of a JSON one, the regular expression in a
// double-quoted string with its backslash and quote escaped. It may match a field messageOf does not read (a JSON entry's `error`
// beside its `message`): the driver keeps only what mayBeBug says. Empty: no marker, nothing to read.
/** @param {Record<string, {marker: string}>} [lifecycle] @returns {{clause: string}} */
export function cloudMarkers(lifecycle) {
  const q = (r) => `"${r.replace(/\\/g, "\\\\").replace(/"/g, '\\"')}"`;
  const fields = ["textPayload", "jsonPayload.message", "jsonPayload.msg", "jsonPayload.error", "jsonPayload.err"];
  return { clause: markersOf(lifecycle).flatMap((r) => fields.map((f) => `${f}=~${q(r)}`)).join(" OR ") };
}
// Whether a Cloud Logging entry its query returned may be a bug, as the node's lines are kept (logEntries): a warning or worse, a 5xx,
// a text that says it failed, a Nushell error line, or a lifecycle marker, each read from messageOf. The query's marker clause
// matches fields messageOf does not read, and the entries it returns for that alone are no bug.
/** @param {any} entry @param {Record<string, {marker: string}>} [lifecycle] */
export function mayBeBug(entry, lifecycle) {
  if (entry.httpRequest || (RANK[entry.severity ?? "DEFAULT"] ?? 0) >= RANK.WARNING) return true;
  const t = clean(messageOf(entry));
  return ERRORISH.test(t) || /^ *[x×] /.test(typeof entry.textPayload === "string" ? entry.textPayload : "") || markersOf(lifecycle).some((m) => new RegExp(m).test(t));
}
// LogsQL's `_msg:~` on a marker: in backticks (raw), or, when it holds one, in double quotes with its backslash and quote escaped.
const logsqlRe = (r) => (r.includes("`") ? `"${r.replace(/\\/g, "\\\\").replace(/"/g, '\\"')}"` : `\`${r}\``);

// A time, only as the sources write it (RFC 3339 in UTC, `Z`, any fraction), as whole seconds and its fraction padded to
// nanoseconds, so sources of any precision compare exactly. Any other form (an offset, no zone, garbage) throws: comparing it
// another way could order one instant two ways at the cursor.
const instant = (s) => {
  const m = typeof s === "string" ? /^(\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d)(?:\.(\d{1,9}))?Z$/.exec(s) : null;
  const t = m ? Date.parse(`${m[1]}Z`) : NaN;
  // A date the calendar has not (Feb 30, hour 24) parses to another day: the whole second must read back as written.
  if (Number.isNaN(t) || new Date(t).toISOString().slice(0, 19) !== m[1]) throw new Error(`an unparseable timestamp ${JSON.stringify(s)} (only RFC 3339 in UTC, Z): the ledger and the cursor are where they were; every run stops here until the entry is fixed or cursor.json's at is moved past it`);
  return [t, (m[2] ?? "").padEnd(9, "0")];
};
// Whether time a is strictly after time b, to the nanosecond.
export const timeAfter = (a, b) => { const [x, fx] = instant(a), [y, fy] = instant(b); return x !== y ? x > y : fx > fy; };
// What a cursor run counts and commits (prod-watch.ts). `hashes` is each entry's hash (a list, in the entries' order), `counted` the
// occurrences the last cursor holds (`seen`, a multiset: each saved occurrence skips one entry; a bare hash is a cursor written before
// occurrences held their time), `reached` where the sources were read to (`to`, or earlier when a limit cut one short), `lag` ms. A
// `since` run (a window only looked at) counts what it reads, the entries an earlier run counted included. The cursor is `reached` as
// the source wrote it (any precision) unless a read to now gives the lag before it, in ms. `seen` is what the next run skips, each
// occurrence with its hash, its time and whether its source reads strictly after the cursor (Cloud Logging) or from its millisecond on
// (the node's VictoriaLogs): this read's from the cursor on, and the saved occurrences this read did not meet.
// Only an occurrence the next read can return is kept, so no run carries a hash it can never meet.
// `cursor` is the cursor the run started from (its `at`): the committed time never moves behind it. A read a limit cut short commits where it
// stopped, and the next read to now would commit a lag before where IT started reading, which is before that: the entries between were
// already counted and the run after would read, and count, them again (PRONTO-1531).
/** @param {{entries: any[], hashes: string[], since?: boolean, counted?: Iterable<string | {h: string, at?: string, strict?: boolean}>, reached: string, to: string, lag: number, cursor?: string}} input */
export function settleRun({ entries, hashes, since = false, counted = [], reached, to, lag, cursor }) {
  const known = new Map();
  for (const c of counted) {
    const o = typeof c === "string" ? { h: c } : c;
    if (o.at !== undefined) instant(o.at);
    if (!known.has(o.h)) known.set(o.h, []);
    known.get(o.h).push(o);
  }
  entries.forEach((e) => instant(e.timestamp));
  instant(reached);
  const rest = since ? entries : entries.filter((_e, i) => !known.get(hashes[i])?.shift());
  if (cursor !== undefined && cursor !== null) instant(cursor);
  const lagged = reached === to ? new Date(Date.parse(reached) - lag).toISOString() : reached;
  const committed = cursor !== undefined && cursor !== null && timeAfter(cursor, lagged) ? cursor : lagged;
  // The next read starts at the cursor: Cloud Logging strictly after it, the node from its millisecond on (its timestamps are cut to
  // ms and VictoriaLogs' start is inclusive). An occurrence of unknown time (an old cursor's) is kept until a read to now prunes it.
  const reachable = (o) => o.at === undefined || (o.strict ? timeAfter(o.at, committed) : Date.parse(o.at) >= Date.parse(committed));
  const seen = entries.map((e, i) => ({ h: hashes[i], at: e.timestamp, ...(e.resource?.type === "cloud_run_revision" ? { strict: true } : {}) })).filter(reachable);
  // A saved occurrence this read did not meet, which the next read can return, is carried forward, or the run that reads it next counts
  // it again: a read a limit cut short stops before entries the last run counted, and a read to now that follows one commits a lag
  // before where it started reading. One of unknown time (an old cursor's bare hash) is carried only by a capped read: a read to now
  // drops it.
  if (!since) for (const list of known.values()) for (const o of list) if (o.at !== undefined ? reachable(o) : reached !== to) seen.push(o);
  return { entries: rest, committed, seen };
}
// What cursor.json holds after a run: `at`, `seen` (the hashes of the occurrences kept, as STRINGS: the older watcher loads `seen` into a Set and looks
// up string hashes, so a different shape in it would miss every lookup and count the overlap twice) and `occurrences` (each with its time and whether
// its source reads strictly after the cursor, for this version's reader).
export const cursorOf = (settled) => ({ at: settled.committed, seen: settled.seen.map((o) => o.h), occurrences: settled.seen });

// The occurrences a cursor holds, for settleRun's `counted`. `occurrences` is trusted only while it matches `seen` hash for hash: an older writer
// that saved the cursor after this one rewrote `seen` alone, and its `occurrences` are then another run's. A cursor with `seen` alone (an older
// writer's, bare hashes) or one whose `seen` holds objects (this version's first form) is read as it is.
export const countedOf = (cursor) => {
  const seen = cursor?.seen ?? [];
  const occ = cursor?.occurrences;
  if (Array.isArray(occ) && occ.length === seen.length && occ.every((o, i) => o && typeof o === "object" && o.h === seen[i])) return occ;
  return seen;
};
// What an entry is hashed as (prod-watch.ts's cursor keeps the hashes of what it counted): the entry as its source
// gave it, without a `source` tag, so a cursor written before one still matches.
export const hashInput = (entry) => JSON.stringify({ ...entry, source: undefined });

// Whether an entry is a lifecycle marker and no more, read for the windows and reported never: one at
// WARNING or above (a container killed by signal 11) is reported too.
const RANK = { DEFAULT: 0, DEBUG: 100, INFO: 200, NOTICE: 300, WARNING: 400, ERROR: 500, CRITICAL: 600, ALERT: 700, EMERGENCY: 800 };
export const isMarker = (entry, lifecycle) => (RANK[entry.severity ?? "DEFAULT"] ?? 0) < RANK.WARNING &&
  Object.values(lifecycle ?? {}).some((l) => new RegExp(l.marker).test(clean(messageOf(entry))));

// The noise rule an entry meets, by service, container, message and phases (schema.cue's #Noise), or null.
// `phases` are all that apply to it (a pod's start and shutdown can hold at once, a
// phase's name or a list of them); a rule held to `during` meets it when any of its phases applies.
export function noiseOf(entry, rules, phases = []) {
  const text = clean(messageOf(entry));
  const applies = [].concat(phases).filter(Boolean);
  for (const [name, r] of Object.entries(rules ?? {})) {
    if (r.during && !r.during.some((p) => applies.includes(p))) continue;
    if (r.service && !new RegExp(`^(?:${r.service})$`).test(entry.resource?.labels?.service_name ?? "")) continue;
    if (r.container && !new RegExp(`^(?:${r.container})$`).test(entry.labels?.container_name ?? "")) continue;
    if (new RegExp(r.match, "m").test(text)) return name;
  }
  return null;
}

// The entries as groups, one a fingerprint (the same line noise in its window and not outside it
// makes two): how many, when first and last, on which revisions, and
// up to three redacted samples, the first, the last and one between.
// The instances' windows are built from `context`, every entry the run read, not only `entries`, those to count:
// a shutdown marker counted by an earlier run is not in them, and the line it explains may be.
export function group(entries, rules, lifecycle = {}, context = entries) {
  const groups = {};
  const windows = windowsOf(context, lifecycle);
  for (const e of stitch(entries)) {
    if (isMarker(e, lifecycle)) continue;
    const noise = noiseOf(e, rules, phasesOf(e, windows, lifecycle));
    const key = keyOf(e) + (noise ? `|noise ${noise}` : "");
    const fp = fingerprint(key);
    const at = e.timestamp ?? e.receiveTimestamp ?? "";
    const g = groups[fp] ??= {
      fp, key,
      service: e.resource?.labels?.service_name ?? "?",
      container: e.labels?.container_name ?? "-",
      title: redact(titleOf(messageOf(e)), 200),
      frame: frameOf(messageOf(e)),
      noise,
      count: 0, first: at, last: at, revisions: [], samples: [],
    };
    g.count++;
    if (at && at < g.first) g.first = at;
    if (at && at > g.last) g.last = at;
    const rev = e.resource?.labels?.revision_name;
    if (rev && !g.revisions.includes(rev)) g.revisions.push(rev);
    const sample = { at, revision: rev ?? "", text: redact(messageOf(e)) };
    if (g.samples.length < 2) g.samples.push(sample);
    else if (g.samples.length === 2) g.samples.splice(1, 0, sample);
    else g.samples[2] = sample;
  }
  for (const g of Object.values(groups)) g.revisions.sort();
  return groups;
}

const hours = (a, b) => Math.max(1, (Date.parse(b) - Date.parse(a)) / 3_600_000);

// A run's groups against the ledger: each group's verdict, and the ledger after it.
//   new        never seen before, and no noise rule meets it
//   regressed  marked fixed, and seen again after it was
//   rising     open or watching, at least 5 this run and more than twice its rate so far an hour
//   open       open or watching, as before
//   noise      a noise rule meets it (by name), or the ledger says it is noise (with why)
// The ledger keeps per fingerprint its title, where, status, why or PR, first and last seen, the
// count, the last revisions and samples; a run never changes a status but new → open and a
// regression's fixed → open.
export function triage(groups, ledger, now) {
  const next = structuredClone(ledger ?? {});
  const report = [];
  for (const g of Object.values(groups)) {
    const was = next[g.fp];
    let verdict;
    if (g.noise) verdict = "noise";
    else if (!was) verdict = "new";
    else if (was.status === "noise") verdict = "noise";
    else if (was.status === "fixed" && g.last > (was.fixedAt ?? "")) verdict = "regressed";
    else if (was.status === "fixed") verdict = "fixed";
    else {
      const rate = was.count / hours(was.first, was.last);
      const runRate = g.count / hours(g.first, now ?? g.last);
      verdict = g.count >= 5 && runRate > 2 * rate ? "rising" : "open";
    }
    const entry = next[g.fp] ?? { title: g.title, service: g.service, container: g.container, frame: g.frame, status: "open", first: g.first, count: 0 };
    if (g.noise) { entry.status = "noise"; entry.reason = `rule ${g.noise}`; }
    if (verdict === "regressed") { entry.status = "open"; entry.reason = `regressed after ${entry.pr ? `PR #${entry.pr}` : "its fix"}`; }
    entry.count += g.count;
    if (!entry.first || g.first < entry.first) entry.first = g.first;
    if (!entry.last || g.last > entry.last) entry.last = g.last;
    entry.revisions = [...new Set([...(entry.revisions ?? []), ...g.revisions])].sort().slice(-5);
    entry.samples = g.samples;
    next[g.fp] = entry;
    // The grouping key is the line before it is redacted: it makes the fingerprint and goes no further.
    const { key: _key, ...shown } = g;
    report.push({ ...shown, verdict, status: entry.status, reason: entry.reason ?? "", pr: entry.pr ?? null });
  }
  const order = { new: 0, regressed: 1, rising: 2, open: 3, fixed: 4, noise: 5 };
  report.sort((a, b) => order[a.verdict] - order[b.verdict] || b.count - a.count);
  return { report, ledger: next };
}

// A ledger entry's status changed by hand (`prod-watch.ts <app> mark`).
/** @param {Record<string, any>} ledger @param {string} fp @param {string} status
 *  @param {{reason?: string, pr?: number | null, at?: string}} [opts] */
export function mark(ledger, fp, status, { reason = "", pr = null, at = "" } = {}) {
  const found = Object.keys(ledger).filter((k) => k.startsWith(fp));
  if (found.length !== 1) throw new Error(found.length ? `${fp} names ${found.length} fingerprints` : `no fingerprint ${fp}`);
  if (!["open", "watching", "noise", "fixed"].includes(status)) throw new Error(`status ${status}: open, watching, noise or fixed`);
  if (status === "noise" && !reason) throw new Error("noise says why");
  const e = { ...ledger[found[0]], status, reason };
  if (pr) e.pr = pr; else delete e.pr;
  if (status === "fixed") e.fixedAt = at; else delete e.fixedAt;
  return { ...ledger, [found[0]]: e };
}

// The report as text: the new, regressed and rising in full, the open on a line each, the rest counted.
export function render(report, { app = "", from = "", to = "" } = {}) {
  const out = [`prod-watch ${app} ${from} → ${to}: ${report.length} fingerprints, ${report.reduce((n, r) => n + r.count, 0)} entries`];
  const by = (v) => report.filter((r) => r.verdict === v);
  for (const v of ["new", "regressed", "rising"]) {
    for (const r of by(v)) {
      out.push(`\n${v.toUpperCase()} ${r.fp} ×${r.count} ${r.service}/${r.container}  ${r.title}`);
      if (r.frame) out.push(`  at ${r.frame}`);
      out.push(`  first ${r.first}  last ${r.last}  revisions ${r.revisions.join(" ")}`);
      for (const s of r.samples) out.push(`  | ${s.at} ${s.revision}\n  | ${s.text.split("\n").slice(0, 12).join("\n  | ")}`);
    }
  }
  const open = by("open");
  if (open.length) out.push(`\nopen:`, ...open.map((r) => `  ${r.fp} ×${r.count} ${r.service}/${r.container}  ${r.title}${r.pr ? ` (PR #${r.pr})` : ""}`));
  const fixed = by("fixed");
  if (fixed.length) out.push(`\nfixed, seen before their fix: ${fixed.map((r) => `${r.fp} ×${r.count}`).join(", ")}`);
  const noise = by("noise");
  if (noise.length) out.push(`\nnoise: ${noise.reduce((n, r) => n + r.count, 0)} entries in ${noise.length} fingerprints (${[...new Set(noise.map((r) => r.reason))].join("; ")})`);
  return out.join("\n");
}
