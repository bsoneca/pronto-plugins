// What the android suite's cases call: a page built from HTML and CSS on linkedom, compiled to a
// DivKit card by the Android terminal's compiler (android/template/terminal/compile.js), and small
// measures of the card (tests/unit/android.cue).
import { parseHTML } from "npm:linkedom@0.18.4";
import { bound, checkView, elementOf as viewElement } from "../../android/template/terminal/bound.js";
import { session } from "../../android/template/terminal/session.js";
import { compile, elementOf, idOf } from "../../android/template/terminal/compile.js";
import { inlineImports, length, parseColor } from "../../android/template/terminal/css.js";
import { windowEvents } from "../../android/template/terminal/events.js";
import { keepSelectors } from "../../android/template/terminal/selectors.js";
import { installDetails } from "../../android/template/terminal/details.js";
import { openBridges } from "../../android/template/terminal/bridges.js";
import { installImages } from "../../android/template/terminal/images.js";
import { patternOf } from "../../android/template/terminal/pattern.js";
import { sortOnce } from "../../android/template/terminal/sort.js";
import { atobOf, b64u, btoaOf, credentialOf, errorOf, optionsToJson, unb64u } from "../../native/passkeys.js";

const pageOf = (body, base, full) =>
  parseHTML(`<!doctype html><html lang="en"${full ? " data-display=\"fullscreen\"" : ""}><head>${base ? `<base href="${base}">` : ""}</head><body>${body}</body></html>`);

const asSheets = (css) => (Array.isArray(css) ? css : css ? [css] : []);

export function linkTaps() {
  const win = pageOf('<a href="/next"><span>next</span></a>');
  const { on, off } = windowEvents(win, win.document);
  const target = win.document.querySelector("span");
  const seen = [];
  const bubble = (e) => seen.push(e.target.localName);
  on("click", bubble);
  on("click", (e) => {
    seen.push(e.target.closest("a").getAttribute("href"));
    e.preventDefault();
  }, { capture: true, once: true });
  target.addEventListener("click", (e) => seen.push(e.defaultPrevented));
  win.document.addEventListener("click", () => seen.push("document"));
  const tap = () => target.dispatchEvent(new win.CustomEvent("click", { bubbles: true, cancelable: true }));
  tap();
  off("click", bubble);
  tap();
  on("click", (e) => e.stopPropagation(), true);
  tap();
  return seen;
}

/** The listeners a form's submit reaches, in order, on the terminal's DOM; `stopped` stops it on the way down, and
 * `left` first aborts the signal the page's listeners were added with. */
export function formSubmit({ stopped = false, left = false, bubbles = true } = {}) {
  const win = pageOf("<main><form><button>Go</button></form></main>");
  const { on } = windowEvents(win, win.document);
  const [main, form] = ["main", "form"].map((s) => win.document.querySelector(s));
  const seen = [];
  const page = new AbortController();
  on("submit", () => seen.push("window, down"), true);
  on("submit", () => seen.push("window"));
  form.addEventListener("submit", () => seen.push("form"));
  form.addEventListener("submit", () => seen.push("form, down"), true);
  main.addEventListener("submit", () => seen.push("main"), { signal: page.signal });
  main.addEventListener("submit", (e) => {
    seen.push("main, down");
    e.preventDefault();
    if (stopped) e.stopImmediatePropagation();
  }, { signal: page.signal, capture: true });
  if (left) page.abort();
  const goes = form.dispatchEvent(new win.Event("submit", { bubbles, cancelable: true }));
  return { seen, goes };
}

/** What a click on a link reaches when the page also listens through document.defaultView, as a library does. */
export function viewClicks() {
  const page = pageOf("<a>Go</a>"), win = {};
  const { on } = windowEvents(win, page.document);
  const view = page.document.defaultView, seen = [];
  const gone = () => seen.push("gone");
  view.addEventListener("click", gone);
  view.removeEventListener("click", gone);
  view.addEventListener("click", () => seen.push("view, down"), true);
  on("click", (e) => seen.push(e.currentTarget === win ? "window" : "another window"));
  page.document.querySelector("a").dispatchEvent(new page.CustomEvent("click", { bubbles: true }));
  return seen;
}

/** One event sent twice, stopped the first time by a listener that then throws: what is heard, and what is thrown later. */
export function sentTwice() {
  const page = pageOf("<main><a>Go</a></main>");
  windowEvents({}, page.document);
  const [main, a] = ["main", "a"].map((s) => page.document.querySelector(s));
  const seen = [], later = [], real = globalThis.setTimeout;
  a.addEventListener("click", (e) => { e.stopPropagation(); throw new Error("first"); }, { once: true });
  a.addEventListener("click", () => seen.push("link"));
  main.addEventListener("click", () => seen.push("main"));
  const event = new page.CustomEvent("click", { bubbles: true });
  globalThis.setTimeout = (fn) => { try { fn(); } catch (e) { later.push(e.message); } };
  try { a.dispatchEvent(event); a.dispatchEvent(event); } finally { globalThis.setTimeout = real; }
  return { seen, later };
}

/** Whether each value fits the pattern; `engine` is one that refuses every pattern with the v flag, as QuickJS does some. */
export function fits(pattern, values, { engine = false } = {}) {
  const real = globalThis.RegExp;
  if (engine) globalThis.RegExp = function (source, flags) {
    if (flags === "v") throw new SyntaxError("invalid character in class in regular expression");
    return new real(source, flags);
  };
  try {
    const p = patternOf(pattern);
    return p && values.map((v) => p.test(v));
  } finally {
    globalThis.RegExp = real;
  }
}

/** The lines of a Kotlin source that name Android's log or the process's output, by any name an import could give them. */
export const logsItself = (kotlin) => kotlin.split("\n").map((l) => l.trim()).filter((l) => /\bandroid\.util\.(Log\b|\*)|\bLog\.|\bprint(ln)?\(|\bprintStackTrace\b|\bSystem\.(out|err)\b/.test(l));
/** Those lines in every Kotlin source the hosts are made of but DeviceLog.kt, as `file: line`. */
export function logsPastDeviceLog() {
  const found = [];
  const look = (dir) => {
    for (const e of Deno.readDirSync(dir)) {
      if (e.name === "node_modules") continue;
      if (e.isDirectory) look(`${dir}/${e.name}`);
      else if (e.name.endsWith(".kt") && e.name !== "DeviceLog.kt") found.push(...logsItself(Deno.readTextFileSync(`${dir}/${e.name}`)).map((l) => `${e.name}: ${l}`));
    }
  };
  for (const root of ["android/template", "react-native"]) look(new URL(`../../${root}`, import.meta.url).pathname);
  return found.sort();
}

/** Who session.js, which the driver's `session` question answers from, says holds a token with these claims; null for none kept. */
export function sessionOf(claims) {
  const saved = Object.getOwnPropertyDescriptor(globalThis, "localStorage");
  const kept = claims && JSON.stringify({ token: `h.${btoa(JSON.stringify(claims))}.s` });
  Object.defineProperty(globalThis, "localStorage", { value: { getItem: (k) => (k === "pronto-token" ? kept : null) }, configurable: true });
  try {
    const who = session();
    return who && { id: who.id, guest: who.guest };
  } finally {
    if (saved) Object.defineProperty(globalThis, "localStorage", saved);
    else delete globalThis.localStorage;
  }
}

/**
 * A bound hatch's flags asked once under each of these sessions ({sub, guest} stands for a token's claims), by a door whose one flag is
 * named after the person asking: whom the `door` heard, and whose flags each ask `got`, or its refusal. `late`: the door answers only
 * after the last session is in place.
 */
export async function flagsAskedAs(sessions, late = false) {
  const names = ["localStorage", "sessionStorage", "fetch"];
  const saved = names.map((n) => Object.getOwnPropertyDescriptor(globalThis, n));
  const door = [], got = [];
  let text = null, open;
  const opened = late ? new Promise((r) => (open = r)) : null;
  const values = [{ getItem: (k) => (k === "pronto-token" ? text : null) }, { getItem: () => null }, async (_url, init) => {
    const token = init.headers.Authorization;
    const who = token ? JSON.parse(atob(token.split(".")[1])).sub : "a guest";
    door.push(who);
    await opened;
    return Response.json({ flags: [{ key: who, value: true }] });
  }];
  names.forEach((n, i) => Object.defineProperty(globalThis, n, { value: values[i], configurable: true, writable: true }));
  try {
    const { ofrepFlags } = await import(`../../android/template/terminal/bound.js?${crypto.randomUUID()}`);
    for (const kept of sessions) {
      text = typeof kept === "object" && kept ? JSON.stringify({ token: `h.${btoa(JSON.stringify(kept))}.s` }) : kept;
      got.push(ofrepFlags().then((flags) => Object.keys(flags)[0], (e) => e.name));
      if (!late) await got.at(-1);
    }
    open?.();
    return { door, got: await Promise.all(got) };
  } finally {
    names.forEach((n, i) => saved[i] ? Object.defineProperty(globalThis, n, saved[i]) : delete globalThis[n]);
  }
}

/** What device.sh says with these devices connected (`serial state`; null: adb fails) and ANDROID_SERIAL set: "ok" or the refusal. */
export async function device(connected, serial) {
  const home = await Deno.makeTempDir();
  try {
    await Deno.mkdir(`${home}/platform-tools`);
    const list = ["List of devices attached", ...(connected ?? []).map((d) => d.replace(" ", "\t")), ""].join("\n");
    await Deno.writeTextFile(`${home}/platform-tools/adb`, `#!/bin/sh\n${connected ? "" : "echo adb: no server >&2; exit 1\n"}[ "$*" = devices ] && cat <<'END'\n${list}\nEND\n`, { mode: 0o755 });
    const script = new URL("../../android/template/device.sh", import.meta.url).pathname;
    const { success, stderr } = await new Deno.Command("sh", { args: [script], env: { ANDROID_HOME: home, ANDROID_SERIAL: serial ?? "" } }).output();
    return success ? "ok" : new TextDecoder().decode(stderr).trim();
  } finally {
    await Deno.remove(home, { recursive: true });
  }
}

/** The colour each of these sheets gives the page. */
export const canvases = (sheets, scheme) => sheets.map((css) => render("<p>a</p>", css, { scheme }).card.pronto_canvas);

/** What is asked of the host for each picture drawn for a box, in the page's order. */
export function pictures(body, css, opts) {
  const found = [];
  const look = (d) => {
    for (const b of d.background ?? []) if (b.image_url?.startsWith("pronto-draw:")) found.push(Object.fromEntries(new URL(b.image_url).searchParams));
    (d.items ?? []).forEach(look);
  };
  look(render(body, css, opts).root);
  return found;
}

/** Where the page is told an element is, its views named by their elements' ids. */
export function place(body, css, selector, opts) {
  const { document } = pageOf(body);
  const { place: { ids, ...margins } } = compile(document, { sheets: asSheets(css), width: 411, ...opts, scrollTo: document.querySelector(selector) });
  return { at: ids.map((id) => elementOf(id).id || elementOf(id).localName), ...margins };
}

/** Which details are open after each click or change, and the toggles heard: `do` is a selector to click, or a function's name. */
export async function details(body, steps) {
  const { document, HTMLElement, Event, CustomEvent, MutationObserver } = pageOf(body);
  installDetails(document, HTMLElement, Event, MutationObserver);
  const all = [...document.querySelectorAll("details")], heard = [];
  for (const el of all) el.addEventListener("toggle", (e) => heard.push(`${el.id} ${e.newState}`));
  const open = [];
  for (const step of steps) {
    const el = document.querySelector(step.replace(/^(twice|prevented) /, ""));
    if (step.startsWith("twice ")) { el.open = !el.open; el.open = !el.open; } else {
      if (step.startsWith("prevented ")) el.addEventListener("click", (e) => e.preventDefault(), { once: true });
      el.dispatchEvent(new CustomEvent("click", { bubbles: true, cancelable: true }));
    }
    await new Promise((r) => setTimeout(r, 0));
    open.push(all.filter((d) => d.open).map((d) => d.id).join(" "));
  }
  return { open, heard };
}

/** The lives of images over a host that answers by hand: what was asked for, and what each image said of itself and heard. */
export function images() {
  const { document, HTMLImageElement, Event } = pageOf('<img id="written" src="a.png"><img id="empty">', "https://app.invalid/shell/");
  const asked = [], heard = [];
  const { answer, loadOf } = installImages(HTMLImageElement, Event, (id, url) => asked.push({ id, url }));
  const says = (img) => [img.complete, img.naturalWidth, img.naturalHeight];
  const hear = (img, name) => { for (const type of ["load", "error"]) img.addEventListener(type, () => heard.push(`${name} ${type}`)); };
  const written = document.querySelector("#written"), empty = document.querySelector("#empty");
  hear(written, "written");
  hear(empty, "empty");
  loadOf(written);
  const before = [says(written), says(empty)];
  answer(asked[0].id, 300, 100);
  const loaded = says(written);
  // Another source before the first has answered: only the second is heard. Then the same source again.
  empty.src = "/shell/b.png";
  empty.setAttribute("src", "c.png");
  answer(asked[1].id, 10, 10);
  const stale = says(empty);
  answer(asked[2].id, 0, 0);
  const broken = says(empty);
  written.src = "a.png";
  const again = says(written);
  answer(asked[3].id, 300, 100);
  return { asked: asked.map((a) => a.url), before, loaded, stale, broken, again, heard };
}

/** What a page hears of its bridges: one that answers, one refused, one closed midway, whose late answer is not heard, and one closed before it opened. */
export async function bridges() {
  const asked = [], heard = [];
  const { bridges, answer } = openBridges((op, json, id) => asked.push([op, JSON.parse(json), id]));
  const hear = (name, p) => p.then((v) => heard.push([name, v]), (e) => heard.push([name, e.name, e.permanent ?? null]));
  const closer = new AbortController(), done = new AbortController();
  const all = [
    hear("first", bridges.open("camera", { session: "s" }, { onMessage: (m) => heard.push(["first says", m]), signal: done.signal })),
    hear("second", bridges.open("camera")),
    hear("third", bridges.open("camera", {}, { signal: closer.signal, onMessage: (m) => heard.push(["third says", m]) })),
    hear("fourth", bridges.open("camera", {}, { signal: AbortSignal.abort() })),
  ];
  closer.abort();
  answer(3, "message", { kind: "late" });
  answer(3, "answer", { outcome: "late" });
  answer(2, "error", { name: "BridgeDenied", message: "not allowed", permanent: true });
  answer(1, "message", { kind: "shown" });
  answer(1, "answer", { outcome: "finished" });
  done.abort(); // after the answer, so nothing is left to close
  await Promise.all(all);
  return { asked, says: heard.filter(([n]) => n.endsWith("says")), ends: heard.filter(([n]) => !n.endsWith("says")).sort((a, b) => a[0] < b[0] ? -1 : 1) };
}

/** What each selector matches and is closest to, element by element: linkedom's own answers, and those of selectors kept
 * across a change to the page, before and after that change. `same` is whether the two agree. */
export function selectors(body, list, change) {
  const { document, Element } = pageOf(body);
  const { matches, closest } = Element.prototype;
  const els = [...document.querySelectorAll("*")];
  const ask = () => list.map((s) => els.map((el) => [el.matches(s), els.indexOf(el.closest(s))]));
  const read = () => {
    const kept = [Element.prototype.matches, Element.prototype.closest];
    Object.assign(Element.prototype, { matches, closest });
    const plain = ask();
    [Element.prototype.matches, Element.prototype.closest] = kept;
    return { plain, got: ask() };
  };
  keepSelectors(Element);
  const before = read();
  for (const [selector, cls] of Object.entries(change)) document.querySelector(selector).className = cls;
  const after = read();
  const text = JSON.stringify;
  const count = (r) => r.plain.map((row) => row.filter(([m]) => m).length);
  return { same: text(before.plain) === text(before.got) && text(after.plain) === text(after.got), before: count(before), after: count(after) };
}

/** A list of [key, tag] rows sorted by key, null standing for an undefined entry, and how many times the comparator ran. */
export function sorted(rows, frozen) {
  let asked = 0;
  const list = rows.map((r) => r ?? undefined);
  if (frozen) Object.freeze(list);
  const out = sortOnce.call(list, (a, b) => { asked++; return a[0] - b[0]; });
  return { rows: list.map((r) => r ?? null), itself: out === list, asked };
}

/** A page compiled: the card, its root view, the body's view and its `items`, the variables by name and what is unsupported. */
export function render(body, css, opts) {
  const o = opts ?? {};
  const { document } = pageOf(body, o.base, o.fullscreen);
  // Omnishell retains the binding template but removes an empty URL from the DOM.
  if (o.emptyHref) for (const a of document.querySelectorAll('a[href="{url}"]')) {
    a._prontoAttrs = { href: a.getAttribute("href") };
    a.removeAttribute("href");
  }
  const { card, unsupported } = compile(document, { sheets: asSheets(css), width: o.width ?? 411, height: o.height, fonts: new Set(o.fonts), scheme: o.scheme });
  const root = card.states[0].div;
  const top = root.items[0] ?? { items: [] };
  return { card, root, body: top, items: top.items ?? [], vars: Object.fromEntries(card.variables.map((v) => [v.name, v.value])), unsupported, whats: unsupported.map((u) => u.what) };
}

const holdsAll = (got, want) => {
  if (want && typeof want === "object") {
    if (!got || typeof got !== "object") return false;
    return Object.keys(want).every((k) => holdsAll(got[k], want[k]));
  }
  return got === want;
};

const walk = (div, out) => {
  out.push(div);
  for (const c of div.items ?? []) walk(c, out);
  return out;
};

/** Every view under a view (itself first), depth first. */
export const all = (div) => walk(div, []);
/** The views under a view that hold what `want` names. */
export const findAll = (div, want) => all(div).filter((d) => holdsAll(d, want));
/** The first view under a view that holds what `want` names. */
export const find = (div, want) => findAll(div, want)[0] ?? null;
/** The types of the views under a view, depth first. */
export const types = (div) => all(div).map((d) => d.type);
/** The text of every text view under a view. */
export const texts = (div) => all(div).filter((d) => d.type === "text").map((d) => d.text);

/** Each text view's text, and whether a tap and a long press are set and name its own id. */
export const taps = (div) => all(div).filter((d) => d.type === "text").map((d) => ({
  text: d.text,
  tap: d.actions ? d.actions[0].url === `pronto://tap/${d.id}` && d.actions[0].log_id === d.id : false,
  long: d.longtap_actions ? d.longtap_actions[0].url === `pronto://contextmenu/${d.id}` : false,
}));
/** Whether each field view's variable is v_ and its id, and each variable a field view's. */
export function variablesNamedByIds(page) {
  const fields = all(page.root).filter((d) => d.text_variable || d.value_variable);
  const names = fields.map((d) => d.text_variable ?? d.value_variable);
  return fields.length > 0 && fields.every((d) => (d.text_variable ?? d.value_variable) === `v_${d.id}`) && same(names, page.card.variables.map((v) => v.name));
}
const same = (a, b) => JSON.stringify(a) === JSON.stringify(b);
/** What was reported unsupported, each as "what | selector" (or just "what"). */
export const reported = (page) => page.unsupported.map((u) => (u.selector ? `${u.what} | ${u.selector}` : u.what));
/** How many times a text is in a list. */
export const count = (list, what) => list.filter((x) => x === what).length;
/** Whether compiling the same page again gives the same card. */
export function repeats(body, css) {
  const { document } = pageOf(body);
  const run = () => JSON.stringify(compile(document, { sheets: asSheets(css), width: 411 }));
  return run() === run();
}

/** A CSS colour as DivKit writes it. */
export const colour = (text, dark) => parseColor(text, "#FF336699", !!dark);
/** A CSS length in dp, for a viewport 411 wide and a basis of 200 for percentages. */
export const dp = (text) => length(text, { fs: 16, rem: 16, width: 411, basis: 200 });

/** Compiles a page twice, with a new element before the others in between: the ids of the first. */
export function twice(body, css) {
  const { document } = pageOf(body);
  const run = () => compile(document, { sheets: asSheets(css), width: 411 }).card.states[0].div;
  const first = run();
  const ids = all(first).map((d) => d.id).filter((id) => /^e\d+$/.test(id));
  const extra = document.createElement("p");
  extra.textContent = "new";
  document.body.insertBefore(extra, document.body.firstChild);
  const second = run();
  const after = all(second).map((d) => d.id).filter((id) => /^e\d+$/.test(id));
  const input = document.querySelector("input");
  return {
    kept: ids.every((id) => after.indexOf(id) >= 0),
    count: ids.length,
    elementTag: elementOf(ids[ids.length - 1])?.tagName ?? null,
    inputId: input ? idOf(input) : null,
    sameInput: input ? elementOf(idOf(input)) === input : null,
    unknown: elementOf("e0"),
    newOne: after.filter((id) => ids.indexOf(id) < 0).length,
  };
}

/** The best of nine cold compiles (after two for the engine to warm; a busy machine spoils some) of `rules` rules over `elements` elements, in ms. */
export function perf(rules, elements) {
  const sheet = [":root { --a: #123456; --gap: 8px; color-scheme: light dark; }"];
  for (let i = 0; i < rules; i++) {
    const k = i % 5;
    if (k === 0) sheet.push(`.c${i} { padding: var(--gap); color: var(--a); border: 1px solid #ddd; }`);
    else if (k === 1) sheet.push(`.group .c${i} { margin-block: calc(var(--gap) * 2); background: light-dark(#fff, #111); }`);
    else if (k === 2) sheet.push(`.c${i}:not(.off) > span { font-weight: 600; color: oklch(0.6 0.1 ${i % 360}); }`);
    else if (k === 3) sheet.push(`@media (min-width: ${300 + (i % 400)}px) { .c${i} { display: flex; gap: 0.5rem; } }`);
    else sheet.push(`div.c${i}, section.c${i} { border-radius: 8px; font-size: clamp(14px, 4vw, 18px); }`);
  }
  let body = '<main class="group">';
  for (let i = 0; i < elements; i += 4) body += `<section class="c${i % rules} c${(i + 3) % rules}"><div class="c${(i + 1) % rules}"><span>text ${i}</span></div><p class="c${(i + 2) % rules}">more</p></section>`;
  body += "</main>";
  let best = Infinity;
  let drawn = 0;
  for (let run = -2; run < 9; run++) {
    const { document } = pageOf(body);
    const css = sheet.join("\n") + `\n/* run ${run} ${perfRuns++} */`;
    const t = performance.now();
    const { card } = compile(document, { sheets: [css], width: 411 });
    if (run >= 0) best = Math.min(best, performance.now() - t);
    drawn = all(card.states[0].div).length;
  }
  return { ms: Math.round(best * 10) / 10, under: best < 100, rules: sheet.length, elements: document_count(body), drawn };
}

let perfRuns = 0;
const document_count = (body) => (body.match(/<(section|div|span|p|main)\b/g) ?? []).length;

// --- the guestbook's home screen (apps/guestbook/shell), read where the pronto checkout is beside
// this one, else the copy below, which holds the same markup and rules.

const FALLBACK = {
  "screens/home.html": `<section class="screen" data-screen="home">
  <header class="intro">
    <h2 data-text="{msg.title}">Guestbook</h2>
    <p class="hint" data-text="{msg.hint}">Leave a name and a few words. Everyone who opens this page reads them.</p>
  </header>
  <form class="sign" data-entity="entry" data-action="create">
    <input type="hidden" name="created" data-value="{now}">
    <label><span data-text="{msg.name}">Your name</span>
      <input name="name" required maxlength="40" autocomplete="name"></label>
    <label><span data-text="{msg.note}">Your note</span>
      <textarea name="note" required maxlength="280" rows="3"></textarea></label>
    <button type="submit" class="primary" data-text="{msg.sign}">Sign the guestbook</button>
    <p class="store-error" hidden data-text="{msg.refused}">Couldn't sign: keep the name to 40 characters and the note to 280.</p>
  </form>
  <section class="wall">
    <h3 data-text="{msg.wall}">The wall</h3>
    <ul class="entries" data-live="entry" data-order="created.desc" data-empty="{msg.empty}">
      <template data-item>
        <li class="entry">
          <span class="who"><b data-text="{name}"></b> <span class="when" data-text="{created}" data-text-format="date"></span></span>
          <span class="note" data-text="{note}"></span>
        </li>
      </template>
    </ul>
  </section>
</section>
`,
  "screens/home.css": `.intro { padding-block: var(--sp-4) var(--sp-2); }
.intro .hint { color: var(--secondary); }

.sign, .wall {
  margin-block: var(--sp-4); padding: var(--sp-4);
  border: var(--border-size-1) solid var(--border); border-radius: var(--r-lg); background: var(--surface);
}
.sign { display: grid; gap: var(--sp-3); }
.sign label { display: grid; gap: var(--sp-1); }
.sign button { min-height: 2.75rem; justify-self: start; }
.wall h3 { margin-block: 0 var(--sp-2); }

.entries { list-style: none; margin: 0; padding: 0; display: grid; gap: var(--sp-2); }
.entry {
  display: grid; gap: var(--sp-1);
  padding: var(--sp-3); border: var(--border-size-1) solid var(--border); border-radius: var(--r-md); background: var(--surface-muted);
}
.entry .when { color: var(--secondary); }
.entry .note { overflow-wrap: anywhere; }
`,
  "shell.css": "/* The terminal ships no style. */\n",
  "design.css": `:where(html) { --border-size-1: 1px; --size-1: .25rem; --size-2: .5rem; --size-3: 1rem; --size-4: 1.25rem; }
:root {
  --neutral: light-dark(#FBF8F3, #15130F);
  --surface: light-dark(#FFFFFF, #1E1B16);
  --surface-muted: light-dark(#F4EFE6, #26221C);
  --border: light-dark(#E7DFD1, #3A342A);
  --primary: light-dark(#2A241C, #F5F0E6);
  --secondary: light-dark(#6B6152, #B5AB9A);
  --r-sm: 4px; --r-md: 8px; --sp-sm: 8px; --sp-md: 16px; --sp-lg: 24px;
  --shell-bg: var(--neutral); --shell-fg: var(--primary);
  color-scheme: light dark;
}
body { margin: 0; font: var(--shell-font, 1rem/1.5 system-ui, sans-serif); background: var(--shell-bg); color: var(--shell-fg); }
`,
};

const shellDirs = () => {
  const dirs = [];
  const env = Deno.env.get("GUESTBOOK_SHELL");
  if (env) dirs.push(env.endsWith("/") ? env : env + "/");
  dirs.push(new URL("../../../pronto/apps/guestbook/shell/", import.meta.url).pathname);
  return dirs;
};

/** The guestbook's home screen with two entries on its wall, compiled; `source` says where its files came from. */
export function guestbook(opts) {
  const o = opts ?? {};
  let files = null;
  let source = "copy";
  for (const dir of shellDirs()) {
    try {
      files = Object.fromEntries(Object.keys(FALLBACK).map((f) => [f, Deno.readTextFileSync(dir + f)]));
      source = "pronto";
      break;
    } catch { /* not beside this checkout */ }
  }
  files = files ?? FALLBACK;
  const entries = [["Ana", "Nov 5", "Hello from Recife"], ["Bruno", "Nov 4", "First!"]]
    .map(([n, d, t]) => `<li class="entry" data-id="${n}"><span class="who"><b>${n}</b> <span class="when">${d}</span></span><span class="note">${t}</span></li>`).join("");
  const home = files["screens/home.html"].replace("</template>", `</template>${entries}`);
  const out = render(`<main id="app">${home}</main>`, [files["shell.css"], files["design.css"], files["screens/home.css"]], { base: "/shell/", width: o.width, scheme: o.scheme });
  return { ...out, source };
}

// The passkeys bridge's two forms (native/passkeys.js), as a page would meet them.
const buf = (bytes) => new Uint8Array(bytes).buffer;
const hex = (b) => [...new Uint8Array(b)].map((x) => x.toString(16).padStart(2, "0")).join("");

/** The JSON the host takes for options made of an ArrayBuffer, a view on a larger buffer and bytes lists. */
export function passkeyOptions(kind) {
  const base = new Uint8Array([9, 9, 1, 2, 3, 9]);
  if (kind === "create") {
    return JSON.parse(optionsToJson({
      rp: { name: "App", id: "localhost" }, user: { id: buf([7, 8]), name: "ana", displayName: "Ana" },
      challenge: base.subarray(2, 5), pubKeyCredParams: [{ type: "public-key", alg: -7 }],
      excludeCredentials: [{ type: "public-key", id: buf([255]), transports: ["internal"] }], timeout: 60000,
    }));
  }
  return JSON.parse(optionsToJson({ challenge: buf([251, 255, 254]), allowCredentials: [{ type: "public-key", id: buf([0, 0]) }], userVerification: "preferred" }));
}

/** base64url both ways: the text of some bytes, and the bytes of that text as hex. */
export function passkeyBase64(bytes) {
  const text = b64u(new Uint8Array(bytes));
  return { text, back: hex(unb64u(text)), padded: hex(unb64u(text + "=".repeat((4 - (text.length % 4)) % 4))) };
}

/** What a page reads of a credential built from the host's answer: ids and buffers as hex, the functions called. */
export function passkeyCredential(answer) {
  const c = credentialOf(answer);
  const r = c.response;
  return {
    id: c.id, type: c.type, rawId: hex(c.rawId), attachment: c.authenticatorAttachment, extensions: c.getClientExtensionResults(),
    buffers: Object.fromEntries(Object.entries(r).filter(([, v]) => v instanceof ArrayBuffer).map(([k, v]) => [k, hex(v)])),
    userHandle: r.userHandle === null ? null : undefined, transports: r.getTransports?.(),
  };
}

/** The error a refusal is: its name and message, and whether it is an Error. */
export function passkeyError(refusal) {
  const e = errorOf(refusal);
  return { name: e.name, message: e.message, error: e instanceof Error };
}

/** btoa and atob as a browser's: Latin1 text to padded base64 and back, a char beyond Latin1 refused. */
export function passkeyAtob(text) {
  const encoded = btoaOf(text);
  const refused = (() => { try { btoaOf("\u0100"); return null; } catch (e) { return e.name; } })();
  return { encoded, back: atobOf(encoded), unpadded: atobOf(encoded.replace(/=+$/, "")), refused };
}

// --- the hatch contract's v3 scene (bound.js checks it, compile.js types it)

const sceneView = (children, attrs = {}) => ({ tag: "scene", key: "scene", attrs: { id: "scene", ...attrs }, children });

/** The fault bound.js gives a scene whose children are `children` (and its own `attrs`), or "" when it holds. */
export function sceneFault(children, attrs) {
  try { checkView({ tag: "div", key: "root", children: [sceneView(children, attrs)] }); return ""; } catch (e) { return e.message; }
}

/** A scene view drawn as bound.js draws it, then compiled: the elements' facts, and the card's custom div(s). */
export function sceneDrawn(children, attrs, css) {
  const { document } = pageOf("");
  const root = viewElement(document, { tag: "div", key: "root", children: [sceneView(children, attrs)] });
  document.body.appendChild(root);
  const { card, unsupported } = compile(document, { sheets: asSheets(css), width: 411 });
  const el = document.querySelector("#scene");
  return {
    hidden: el.hasAttribute("hidden"),
    fight: el.getAttribute("data-fight"),
    models: document.querySelectorAll("#scene .model").length,
    tags: [...el.children].map((c) => c.localName),
    customs: all(card.states[0].div).filter((d) => d.type === "custom"),
    idMatches: all(card.states[0].div).some((d) => d.type === "custom" && elementOf(d.id) === el),
    unsupported: unsupported.map((u) => u.what),
  };
}

// --- a ticked hatch's held input: its touch layout (bound.js mounts it, compile.js gives it press start and end)

/**
 * A ticked probe hatch whose binding lists `input` (no tick when `hz` is 0), mounted on a page of linkedom, its
 * frames stepped by hand. `moves` are "down <control>", "up <control>", "cancel <control>" (a pointer event on the
 * pad's button) and "tick" (one frame). The pad's controls in order (null with no pad), what each tick was given,
 * and the card the page compiles to, as the pad's buttons' press actions and accessibility.
 */
export function held(input, hz, moves) {
  const { document, CustomEvent } = pageOf("<section data-screen></section>");
  const screen = document.querySelector("[data-screen]");
  const binding = { generated: "test", module: "probe.js", reads: {}, submits: [], clicks: [], input };
  if (hz) binding.tick = { hz };
  const inputs = [];
  const probe = {
    init: () => ({ n: 0 }),
    view: (st) => ({ tag: "p", key: "n", text: String(st.n) }),
    tick: (st, _reads, given) => { inputs.push(given); return { state: { n: st.n + 1 } }; },
  };
  let frame = null;
  const every = (fn) => { frame = fn; return () => { frame = null; }; };
  const faults = [];
  const log = { error: (m) => faults.push(m), log: () => {} };
  const stop = bound("probe", binding, probe, { log, every })(screen, {});
  for (const m of moves) {
    if (m === "tick") { frame?.(); continue; }
    const [what, c] = m.split(" ");
    const type = { down: "pointerdown", up: "pointerup", cancel: "pointercancel" }[what];
    screen.querySelector(`[data-hatch-hold="${c}"]`)?.dispatchEvent(new CustomEvent(type, { bubbles: true, cancelable: true }));
  }
  const pad = screen.querySelector("#hatch-probe-pad");
  const controls = pad ? [...pad.querySelectorAll("[data-hatch-hold]")].map((b) => b.getAttribute("data-hatch-hold")) : null;
  const { card } = compile(document, { sheets: [], width: 411 });
  const buttons = all(card.states[0].div).filter((d) => d.press_start_actions).map((d) => ({
    control: elementOf(d.id)?.getAttribute("data-hatch-hold") ?? null,
    start: d.press_start_actions.map((a) => a.url.replace(/[^/]+$/, "<id>")),
    end: d.press_end_actions?.map((a) => a.url.replace(/[^/]+$/, "<id>")) ?? [],
    tap: !!d.actions,
    type: d.accessibility?.type ?? null,
  }));
  stop();
  return { controls, inputs, buttons, faults, padAfterStop: screen.querySelector("#hatch-probe-pad") !== null };
}


/** A stylesheet with its @imports inlined from the files given (path under the shell directory: text), as bundle.ts does. */
export const inlined = (file, files) => inlineImports(files[file], file, (path) => files[path] ?? null);

/** A fullscreen page whose `.boom` element throws when the compiler reads its children: how many layers came out, none a hole, and what was reported. */
export function layersAfterFault(body, css) {
  const { document } = pageOf(body, undefined, true);
  Object.defineProperty(document.querySelector(".boom"), "childNodes", { get() { throw new Error("boom"); } });
  const { card, unsupported } = compile(document, { sheets: asSheets(css), width: 411 });
  const items = card.states[0].div.items;
  return { count: items.length, holes: items.filter((d) => !d || !d.type).length, whats: unsupported.map((u) => u.what) };
}
