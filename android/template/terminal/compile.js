// The compiler of the Android terminal: a live DOM (omnishell's interpreter over linkedom) and the
// app's CSS in, a DivKit card (native views, no WebView) out.
//
//   const {card, unsupported} = compile(document, {sheets, width: 411, scheme: "light"});
//
// `card` is DivKit DivData: every element that draws gets a stable id (idOf) that DivKit keeps as
// the view's tag; every form field has a variable v_<id>. `unsupported` lists, deduplicated, what
// was seen and has no peer on Android, as {what, selector}: nothing is dropped silently. The CSS
// engine is css.js. Plain ES, no globals beyond the language's own, so it runs in QuickJS after
// SES lockdown.
import { createStyler, length, parse, parseColor, size, splitTop, splitWs } from "./css.js";

// ---------------------------------------------------------------- identity

const ids = new WeakMap();
let nextId = 1;
let live = new Map();

/** The element's stable id, `e<N>`: the same for the same element across compiles. */
export function idOf(el) {
  let id = ids.get(el);
  if (!id) { id = "e" + nextId++; ids.set(el, id); }
  return id;
}

/** The element an id names in the last compile, or null. */
export function elementOf(id) {
  return live.get(id) || null;
}

// ---------------------------------------------------------------- small helpers

const lname = (el) => el.localName || String(el.tagName).toLowerCase();
const attr = (el, name) => el.getAttribute(name);
const has = (el, name) => el.hasAttribute(name);
const isBlank = (s) => /^[ \t\r\n\f]*$/.test(s);
const round = (n) => Math.round(n);

// DivKit reads "@{" as an expression in any text.
const lit = (s) => (String(s).indexOf("@{") >= 0 ? String(s).split("\\").join("\\\\").split("@{").join("\\@{") : String(s));

const SKIP_TAGS = new Set(["head", "script", "style", "template", "meta", "link", "title", "base", "noscript", "option", "optgroup", "datalist", "source", "track", "param", "area", "map", "colgroup", "col"]);
const NO_PEER = { svg: "inline svg", canvas: "canvas", video: "video", audio: "audio", iframe: "iframe", object: "object", embed: "embed", math: "math" };
const REPLACED = new Set(["img", "input", "textarea", "select", "button", "svg", "video", "audio", "canvas", "iframe", "object", "embed", "hr", "picture", "progress", "meter"]);

function desc(el) {
  let s = lname(el);
  const id = attr(el, "id");
  if (id) s += "#" + id;
  const cls = attr(el, "class");
  if (cls) s += "." + cls.trim().split(/\s+/).slice(0, 2).join(".");
  return s;
}

function resolveUrl(src, base) {
  if (!base || /^[a-z][a-z0-9+.-]*:/i.test(src)) return src;
  const m = /^([a-z][a-z0-9+.-]*:)(\/\/[^/?#]*)?([^?#]*)/i.exec(base);
  if (!m) return src;
  if (src.slice(0, 2) === "//") return m[1] + src;
  const origin = m[1] + (m[2] || "");
  if (src[0] === "/") return origin + src;
  if (src[0] === "?" || src[0] === "#") return origin + m[3] + src;
  const dir = m[3].slice(0, m[3].lastIndexOf("/") + 1) || "/";
  const out = [];
  for (const seg of (dir + src).split("/")) {
    if (seg === "..") out.pop();
    else if (seg !== ".") out.push(seg);
  }
  return origin + out.join("/");
}

// ---------------------------------------------------------------- compile state

function newState(document, opts, styler, rules) {
  const seen = new Map();
  const reportSeen = new Set();
  const reports = [];
  return {
    document, styler, rules, width: opts.width, vh: opts.height, scheme: opts.scheme, base: document.baseURI || "",
    style: styler.style, seen, vars: [], reports,
    drawnMemo: new Map(), phrasingMemo: new Map(), tapMemo: new Map(), unseenMemo: new Map(),
    // the unseen children of each element, which lie over it (hush)
    hushed: new Map(),
    rep(what, selector) {
      const k = what + "\u0001" + selector;
      if (!reportSeen.has(k)) { reportSeen.add(k); reports.push({ what, selector }); }
    },
    reg(el) { const id = idOf(el); seen.set(id, el); return id; },
    noBg: null,
    edges: new Map(),
    bevels: new Map(),
    // position: fixed elements drawn as a layer over the screen (overlays), and the ones being placed there
    overlays: [],
    // position: sticky elements that the host holds in the window as the page scrolls (stick)
    sticky: [],
    // the style of each ::before and ::after drawn as a box, by its view's id
    boxes: new Map(),
    depth: new Map(),
    pinned: new Set(),
    fullscreen: !!opts.fullscreen,
  };
}

// ---------------------------------------------------------------- what is drawn

function drawn(el, C) {
  let v = C.drawnMemo.get(el);
  if (v === undefined) { v = computeDrawn(el, C); C.drawnMemo.set(el, v); }
  return v;
}

function computeDrawn(el, C) {
  const tag = lname(el);
  if (SKIP_TAGS.has(tag) || has(el, "hidden")) return false;
  if (tag === "input" && (attr(el, "type") || "").toLowerCase() === "hidden") return false;
  if (has(el, "popover") && !has(el, "data-popover-open")) return false;
  const par = el.parentElement;
  if (par && lname(par) === "details" && !has(par, "open") && tag !== "summary") return false;
  const p = C.style(el).p;
  if (p.display === "none") return false;
  if (p.visibility === "hidden" || p.visibility === "collapse") return false;
  if (NO_PEER[tag]) { C.rep(NO_PEER[tag], desc(el)); return false; }
  return true;
}

// Whether an element is only for a screen reader: out of the flow, and clipped away or to a single pixel. A control is
// not: the page may show its label instead, but here only the control itself can be tapped.
function unseen(el, C) {
  let v = C.unseenMemo.get(el);
  if (v !== undefined) return v;
  const st = C.style(el), p = st.p;
  v = false;
  if ((p.position === "absolute" || p.position === "fixed") && !/^(input|select|textarea|button)$/.test(lname(el)) && !el.querySelector("input,select,textarea,button")) {
    const px = (name) => { const n = length(p[name] || "", { fs: st.fs, width: C.width, vh: C.vh }); return n !== null && n <= 1; };
    const inset = /^inset\(\s*([\d.]+)%\s*\)$/.exec(p["clip-path"] || "");
    v = (px("width") && px("height") && /^(hidden|clip)$/.test(p["overflow-x"] || "")) || (!!inset && parseFloat(inset[1]) >= 50);
  }
  C.unseenMemo.set(el, v);
  return v;
}

// What a screen reader says for these nodes: the text only it is given, and none of what is hidden from it.
function spoken(nodes, C) {
  let out = "";
  for (const n of nodes) {
    if (n.nodeType === 3) out += n.data;
    else if (n.nodeType === 1 && drawn(n, C) && attr(n, "aria-hidden") !== "true") {
      const said = attr(n, "aria-label") || (lname(n) === "img" ? attr(n, "alt") || "" : spoken(n.childNodes, C));
      out += unseen(n, C) ? " " + said + " " : said;
    }
  }
  return out.replace(/\s+/g, " ").trim();
}

function layoutKind(st) {
  const d = (st.p.display || "inline").split(/\s+/)[0];
  if (d === "flex" || d === "inline-flex") return "flex";
  if (d === "grid" || d === "inline-grid") return "grid";
  if (d === "contents") return "contents";
  return "block";
}
const inlineLevel = (st) => /^inline/.test(st.p.display || "inline");

function isTappable(el) {
  const tag = lname(el);
  if (has(el, "disabled") || attr(el, "aria-disabled") === "true") return false;
  for (let a = el.parentElement; a; a = a.parentElement) if (lname(a) === "fieldset" && has(a, "disabled")) return false;
  // A held control (a ticked hatch's touch layout) is pressed and let go, never tapped: interact gives it both.
  if (has(el, "data-hatch-hold")) return false;
  if (tag === "button" || tag === "summary") return true;
  if (tag === "a" && has(el, "href")) return true;
  if (tag === "input") return /^(checkbox|radio|submit|button|reset|image)$/.test((attr(el, "type") || "").toLowerCase());
  const role = attr(el, "role");
  return has(el, "data-route") || has(el, "data-on-click") || has(el, "onclick") || role === "button" || role === "link";
}

// Whether an element is text that flows in a line: inline, and all it holds is text and inline elements.
function isPhrasing(el, C) {
  let v = C.phrasingMemo.get(el);
  if (v !== undefined) return v;
  v = true;
  const tag = lname(el);
  if (REPLACED.has(tag)) v = false;
  else if ((C.style(el).p.display || "inline") !== "inline") v = false;
  else if (tag !== "br") {
    for (const n of el.childNodes) {
      if (n.nodeType === 1 && drawn(n, C) && !isPhrasing(n, C)) { v = false; break; }
    }
  }
  C.phrasingMemo.set(el, v);
  return v;
}

// The one drawn child of an element that is all it holds, when that is a tappable inline element.
function loneTapChild(el, C) {
  let only = null;
  for (const n of el.childNodes) {
    if (n.nodeType === 3) { if (!isBlank(n.data)) return null; continue; }
    if (n.nodeType !== 1 || !drawn(n, C)) continue;
    if (only) return null;
    only = n;
  }
  return only && isTappable(only) ? only : null;
}

// ---------------------------------------------------------------- colours and text style

const colorOf = (st) => {
  if (st.argb === undefined) st.argb = parseColor(st.p.color || (st.scope.dark ? "#FFFFFF" : "#000000"), null, st.scope.dark) || (st.scope.dark ? "#FFFFFFFF" : "#FF000000");
  return st.argb;
};
const colorProp = (st, name) => {
  const v = st.p[name];
  return v === undefined ? null : parseColor(v, colorOf(st), st.scope.dark);
};
const opaque = (c) => c && c !== "#00000000" && c.slice(1, 3).toUpperCase() !== "00";

function weightOf(st) {
  const w = (st.p["font-weight"] || "normal").toLowerCase();
  if (w === "normal") return 400;
  if (w === "bold" || w === "bolder") return 700;
  if (w === "lighter") return 300;
  const n = parseFloat(w);
  return isNaN(n) ? 400 : Math.max(100, Math.min(900, round(n / 100) * 100));
}
const weightName = (w) => (w <= 300 ? "light" : w < 500 ? "regular" : w < 600 ? "medium" : "bold");
const mono = (st) => /(^|[\s,'"])(monospace|ui-monospace|courier|menlo|consolas|monaco)/i.test(st.p["font-family"] || "");
const lines = (st) => st.p["text-decoration-line"] || "none";

function transform(s, st) {
  const t = st.p["text-transform"];
  if (t === "uppercase") return s.toUpperCase();
  if (t === "lowercase") return s.toLowerCase();
  if (t === "capitalize") return s.replace(/(^|\s)(\S)/g, (_m, a, b) => a + b.toUpperCase());
  return s;
}

function lineHeight(st) {
  const lh = st.p["line-height"];
  if (lh === undefined || lh === "normal") return null;
  if (/^[\d.]+$/.test(lh)) return round(parseFloat(lh) * st.fs);
  const px = parseFloat(lh);
  return isNaN(px) ? null : round(px);
}

function textProps(st) {
  const o = { font_size: round(st.fs), text_color: colorOf(st) };
  const w = weightOf(st);
  if (w !== 400) { o.font_weight = weightName(w); o.font_weight_value = w; }
  const lh = lineHeight(st);
  if (lh !== null) o.line_height = lh;
  const ls = parseFloat(st.p["letter-spacing"]);
  if (!isNaN(ls) && ls !== 0) o.letter_spacing = Math.round(ls * 100) / 100;
  if (st.family) o.font_family = st.family;
  else if (mono(st)) o.font_family = "monospace";
  const ta = st.p["text-align"];
  if (ta === "center") o.text_alignment_horizontal = "center";
  else if (ta === "right" || ta === "end") o.text_alignment_horizontal = "right";
  else if (ta === "left") o.text_alignment_horizontal = "left";
  const l = lines(st);
  if (l.indexOf("underline") >= 0) o.underline = "single";
  if (l.indexOf("line-through") >= 0) o.strike = "single";
  if (st.p["white-space"] === "nowrap") o.max_lines = 1;
  return o;
}

// The range fields where an inline element's style differs from the style around it.
function diffRange(cs, ps) {
  const r = {};
  if (round(cs.fs) !== round(ps.fs)) r.font_size = round(cs.fs);
  const w = weightOf(cs);
  if (w !== weightOf(ps)) { r.font_weight = weightName(w); r.font_weight_value = w; }
  if (colorOf(cs) !== colorOf(ps)) r.text_color = colorOf(cs);
  const ul = lines(cs).indexOf("underline") >= 0, st = lines(cs).indexOf("line-through") >= 0;
  if (ul !== (lines(ps).indexOf("underline") >= 0)) r.underline = ul ? "single" : "none";
  if (st !== (lines(ps).indexOf("line-through") >= 0)) r.strike = st ? "single" : "none";
  if (cs.p["letter-spacing"] !== ps.p["letter-spacing"]) { const ls = parseFloat(cs.p["letter-spacing"]); if (!isNaN(ls)) r.letter_spacing = ls; }
  if (cs.family !== ps.family || mono(cs) !== mono(ps)) r.font_family = cs.family || (mono(cs) ? "monospace" : "sans-serif");
  const bg = colorProp(cs, "background-color");
  if (opaque(bg)) r.background = { type: "solid", color: bg };
  return r;
}

// ---------------------------------------------------------------- text runs

function pseudoText(el, which, C) {
  const pr = C.styler.pseudo(el, which);
  if (!pr || pr.content === undefined) return "";
  const c = pr.content.trim();
  if (c === "none" || c === "normal" || c === "") return "";
  let out = "";
  for (const t of splitWs(c)) {
    const q = /^(["'])([\s\S]*)\1$/.exec(t);
    if (q) out += q[2].replace(/\\([0-9a-f]{1,6})\s?/gi, (_m, h) => String.fromCodePoint(parseInt(h, 16))).replace(/\\(.)/g, "$1");
    else if (/^attr\(/i.test(t)) out += attr(el, t.slice(5, -1).trim()) || "";
    else C.rep("content: " + t, desc(el) + "::" + which);
  }
  return out;
}

// The text and the ranges of a run of text nodes and inline elements. `base` is the style around
// them; `owner` the element whose own ::before and ::after wrap the run (none for a part of one).
function buildRun(nodes, base, C, owner, prefix) {
  let out = prefix || "";
  const ranges = [];
  let hushed = false;
  const add = (s, st) => {
    s = transform(s, st);
    const ws = st.p["white-space"] || "normal";
    if (ws === "pre" || ws === "pre-wrap" || ws === "break-spaces") { out += s; return; }
    s = ws === "pre-line" ? s.replace(/[ \t\r\f]*\n[ \t\r\f]*/g, "\n").replace(/[ \t\r\f]+/g, " ") : s.replace(/[ \t\r\n\f]+/g, " ");
    if (s[0] === " " && (out === "" || out[out.length - 1] === " " || out[out.length - 1] === "\n")) s = s.slice(1);
    out += s;
  };
  const walk = (list, st) => {
    for (const n of list) {
      if (n.nodeType === 3) { add(n.data, st); continue; }
      if (n.nodeType !== 1 || !drawn(n, C)) continue;
      if (unseen(n, C)) { hushed = true; continue; }
      if (lname(n) === "br") { out = out.replace(/ +$/, "") + "\n"; continue; }
      const cs = C.style(n);
      checkProps(n, cs, C, st);
      const start = out.length;
      add(pseudoText(n, "before", C), cs);
      walk(n.childNodes, cs);
      add(pseudoText(n, "after", C), cs);
      const r = diffRange(cs, st);
      if (isTappable(n)) { const id = C.reg(n); r.actions = [{ log_id: id, url: "pronto://tap/" + id }]; }
      if (Object.keys(r).length && out.length > start) { r.start = start; r.end = out.length; ranges.push(r); }
    }
  };
  if (owner) add(pseudoText(owner, "before", C), base);
  walk(nodes, base);
  if (owner) add(pseudoText(owner, "after", C), base);
  const trimmed = out.replace(/[ \n]+$/, "");
  const final = [];
  for (const r of ranges) {
    r.end = Math.min(r.end, trimmed.length);
    if (r.end > r.start) final.push(r);
  }
  return { text: trimmed, ranges: final, said: hushed ? spoken(nodes, C) : "" };
}

// ---------------------------------------------------------------- the box: size, spacing, paint

function parseShadow(v, st) {
  if (!v || v === "none") return null;
  for (const layer of splitTop(v, ",")) {
    const toks = splitWs(layer.trim());
    if (toks.indexOf("inset") >= 0) continue;
    const nums = [];
    let color = null;
    for (const t of toks) {
      const n = length(t, { fs: st.fs });
      if (n !== null && /^[+-]?[\d.]/.test(t)) nums.push(n);
      else color = t;
    }
    if (nums.length < 2) continue;
    const c = color ? parseColor(color, colorOf(st), st.scope.dark) : colorOf(st);
    if (!c) continue;
    const a = parseInt(c.slice(1, 3), 16) / 255;
    if (a === 0) continue;
    return { alpha: Math.round(a * 100) / 100, blur: round(nums[2] || 0), color: "#" + c.slice(3), offset: { x: round(nums[0]), y: round(nums[1]) } };
  }
  return null;
}

function gradientOf(str, st, C, el) {
  const m = /^(repeating-)?linear-gradient\(([\s\S]*)\)$/i.exec(str.trim());
  if (!m) { C.rep(str.split("(")[0] + " background", desc(el)); return null; }
  if (m[1]) C.rep("repeating-linear-gradient", desc(el));
  const args = splitTop(m[2], ",").map((s) => s.trim());
  let css = 180;
  const first = args[0].toLowerCase();
  if (/^to\s/.test(first)) {
    const dir = { "to top": 0, "to top right": 45, "to right top": 45, "to right": 90, "to bottom right": 135, "to right bottom": 135, "to bottom": 180, "to bottom left": 225, "to left bottom": 225, "to left": 270, "to top left": 315, "to left top": 315 };
    css = dir[first] === undefined ? 180 : dir[first];
    args.shift();
  } else if (/^-?[\d.]+(deg|turn|rad|grad)$/.test(first)) {
    const v = parseFloat(first);
    css = /turn$/.test(first) ? v * 360 : /rad$/.test(first) ? (v * 180) / Math.PI : /grad$/.test(first) ? v * 0.9 : v;
    args.shift();
  }
  // Two hard stops at the same length paint a stripe. DivKit's gradients
  // have normalized positions, so repeat the tile across the viewport.
  if (args.length === 2 && (css === 90 || css === 180) && st.p["background-size"] && !st.p["background-repeat"]?.includes("no-repeat")) {
    const sizes = splitWs(st.p["background-size"]);
    const extent = css === 90 ? C.width : C.vh;
    const tile = length(sizes[css === 90 ? 0 : 1] || "", { fs: st.fs });
    const [a, b] = args.map(splitWs);
    const edge = length(a.at(-1), { fs: st.fs });
    if (extent && tile > 0 && extent / tile <= 128 && edge > 0 && edge < tile && a.at(-1) === b.at(-1)) {
      const colors = [a, b].map((s) => parseColor(s.slice(0, -1).join(" "), colorOf(st), st.scope.dark));
      if (colors.every(Boolean)) {
        const map = [];
        for (let x = 0; x < extent; x += tile) {
          const mid = Math.min(1, (x + edge) / extent);
          map.push({ position: x / extent, color: colors[0] }, { position: mid, color: colors[0] });
          if (mid < 1) map.push({ position: mid, color: colors[1] }, { position: Math.min(1, (x + tile) / extent), color: colors[1] });
        }
        return { type: "gradient", angle: css === 90 ? 0 : 270, color_map: map };
      }
    }
  }
  const stops = [];
  for (const a of args) {
    const toks = splitWs(a);
    let pos = null;
    const rest = [];
    for (const t of toks) { if (/^[\d.]+%$/.test(t)) pos = parseFloat(t) / 100; else rest.push(t); }
    const color = parseColor(rest.join(" "), colorOf(st), st.scope.dark);
    if (!color) return null;
    stops.push({ color, pos });
  }
  if (stops.length < 2) return null;
  // DivKit's angle runs counter-clockwise from left-to-right; CSS's clockwise from bottom-to-top.
  const angle = ((round(90 - css) % 360) + 360) % 360;
  if (stops.every((s) => s.pos === null)) return { type: "gradient", angle, colors: stops.map((s) => s.color) };
  if (stops[0].pos === null) stops[0].pos = 0;
  if (stops[stops.length - 1].pos === null) stops[stops.length - 1].pos = 1;
  for (let i = 1; i < stops.length - 1; i++) {
    if (stops[i].pos !== null) continue;
    let j = i;
    while (stops[j].pos === null) j++;
    const a = stops[i - 1].pos, b = stops[j].pos;
    for (let k = i; k < j; k++) stops[k].pos = a + ((b - a) * (k - i + 1)) / (j - i + 1);
  }
  return { type: "gradient", angle, color_map: stops.map((s) => ({ color: s.color, position: Math.max(0, Math.min(1, s.pos)) })) };
}

// The address in a url() or in the first choice of an image-set(), or null.
function urlOf(image) {
  const set = /^image-set\(([\s\S]*)\)$/i.exec(image);
  const first = set ? splitWs(splitTop(set[1], ",")[0].trim())[0] || "" : image;
  const u = /^url\(\s*(["']?)([\s\S]*?)\1\s*\)$/i.exec(first) || (set && /^(["'])([\s\S]*)\1$/.exec(first));
  return u ? u[2] : null;
}
const isSvg = (url) => /^data:image\/svg/i.test(url) || (!/^data:/i.test(url) && /\.svg$/i.test(url.split(/[?#]/)[0]));

// A picture the host draws for one box (Drawn.kt): an SVG, which no renderer decodes, or a mask's shape in one colour.
// `at` and `sized` are CSS's position and size; a place is in dp, or with a p the percent of the room left.
function drawing(src, { w, h }, at, sized, color, lctx) {
  const words = splitWs(at.toLowerCase());
  if (words.length === 1) words.push("center");
  if (/^(top|bottom)$/.test(words[0]) || /^(left|right)$/.test(words[1])) words.reverse();
  const place = words.map((t) => ({ left: "0p", top: "0p", center: "50p", right: "100p", bottom: "100p" })[t] ?? (/^-?[\d.]+%$/.test(t) ? t.slice(0, -1) + "p" : length(t, lctx)));
  let sizes = sized.toLowerCase();
  if (!/^(contain|cover)$/.test(sizes)) {
    const [a, b = "auto"] = splitWs(sizes);
    sizes = [[a, w], [b, h]].map(([v, basis]) => v === "auto" ? 0 : length(v, { ...lctx, basis })).join("x");
  }
  if (words.length !== 2 || place.includes(null) || /null/.test(sizes)) return null;
  const query = { w: round(w), h: round(h), x: place[0], y: place[1], size: sizes, ...(color && { color }), src };
  return "pronto-draw://box?" + Object.entries(query).map(([k, v]) => k + "=" + encodeURIComponent(v)).join("&");
}

// `box` is the element's width and height, where they are known.
function backgroundOf(el, st, C, box) {
  const out = [];
  const p = st.p;
  const color = colorProp(st, "background-color");
  const lctx = { fs: st.fs, width: C.width, vh: C.vh };
  const nth = (name, i) => { const all = splitTop(p[name] || "", ",").map((s) => s.trim()).filter(Boolean); return all.length ? all[i % all.length] : null; };
  const sized = box && box.w > 0 && box.h > 0;
  const hasImage = p["background-image"] && p["background-image"] !== "none";
  if (p["mask-image"] && p["mask-image"] !== "none") {
    const src = urlOf(p["mask-image"].trim());
    const url = src !== null && sized && !hasImage && drawing(resolveUrl(src, C.base), box, nth("mask-position", 0) || "0% 0%", nth("mask-size", 0) || "auto", color, lctx);
    if (url) return opaque(color) ? [{ type: "image", image_url: url, scale: "stretch" }] : [];
    C.rep("mask", desc(el));
  }
  if (hasImage) {
    // CSS lists the top one first, a card the bottom one
    splitTop(p["background-image"], ",").map((s) => s.trim()).forEach((l, i) => {
      const src = urlOf(l);
      if (src === null) {
        const g = gradientOf(l, st, C, el);
        if (g) out.unshift(g);
        return;
      }
      const url = resolveUrl(src, C.base), bs = (nth("background-size", i) || "auto").toLowerCase();
      if (isSvg(url)) {
        const drawn = sized && drawing(url, box, nth("background-position", i) || "0% 0%", bs, null, lctx);
        if (drawn) out.unshift({ type: "image", image_url: drawn, scale: "stretch" });
        else C.rep("an SVG background of a box with no fixed size", desc(el));
      } else out.unshift({ type: "image", image_url: url, scale: bs === "cover" ? "fill" : bs === "contain" ? "fit" : "no_scale" });
    });
  }
  if (opaque(color)) out.unshift({ type: "solid", color });
  return out;
}

function borderOf(el, st, C, lctx) {
  const p = st.p;
  const side = (s) => {
    const style = p["border-" + s + "-style"];
    if (style === undefined || style === "none" || style === "hidden") return null;
    const wv = (p["border-" + s + "-width"] || "medium").toLowerCase();
    const w = wv === "thin" ? 1 : wv === "medium" ? 3 : wv === "thick" ? 5 : length(wv, lctx);
    if (w === null || w <= 0) return null;
    const c = parseColor(p["border-" + s + "-color"] || "currentcolor", colorOf(st), st.scope.dark);
    if (style !== "solid") C.rep("border-style: " + style, desc(el));
    return { w, c: c || colorOf(st) };
  };
  const sides = ["top", "right", "bottom", "left"].map(side);
  const present = sides.filter(Boolean);
  const border = {};
  let width = 0;
  if (present.length === 4 && sides.every((s) => s.w === sides[0].w && s.c === sides[0].c)) {
    width = sides[0].w;
    if (opaque(sides[0].c)) border.stroke = { color: sides[0].c, width: Math.max(1, round(width)) };
  } else if (present.length) {
    // a rule above or below alone is drawn as a separator beside the view (decorate)
    const lone = !sides[1] && !sides[3] && (!sides[0] || !sides[2] || (sides[0].w === sides[2].w && sides[0].c === sides[2].c));
    if (lone) C.edges.set(el, { top: sides[0], bottom: sides[2] });
    else if (present.length < 4) C.rep("border on some sides only", desc(el));
    else {
      width = Math.max(...present.map((s) => s.w));
      const [t, r, b, l] = sides;
      if (t.w === r.w && r.w === b.w && b.w === l.w && t.c === l.c && r.c === b.c && opaque(t.c) && opaque(b.c)) {
        // A bevel (a light edge above and left, a dark one below and right): DivKit has one stroke for all
        // four sides, so the view is framed by layers (see `bevel`), the box model unchanged.
        C.bevels.set(el, { light: t.c, dark: b.c, w: width });
      } else {
        // Anything else is drawn as one outline in the shadowed edge's colour, half the width, so the control
        // keeps its edge instead of vanishing into its surround.
        const edge = b || r || t || l;
        if (opaque(edge.c)) border.stroke = { color: edge.c, width: Math.max(1, round(width / 2)) };
        C.rep("border on some sides only (drawn as one outline)", desc(el));
      }
    }
  }
  const radius = ["top-left", "top-right", "bottom-right", "bottom-left"].map((c) => {
    const v = p["border-" + c + "-radius"];
    if (v === undefined) return 0;
    const pm = /^([\d.]+)%$/.exec(v);
    if (pm) return parseFloat(pm[1]) >= 50 ? 999 : (C.rep("border-radius: " + v, desc(el)), 0);
    const n = length(v, lctx);
    return n === null ? 0 : Math.min(999, round(n));
  });
  if (radius.every((r) => r === radius[0])) { if (radius[0]) border.corner_radius = radius[0]; }
  else border.corners_radius = { "top-left": radius[0], "top-right": radius[1], "bottom-right": radius[2], "bottom-left": radius[3] };
  const shadow = parseShadow(p["box-shadow"], st);
  if (shadow) { border.has_shadow = true; border.shadow = shadow; }
  return { border: Object.keys(border).length ? border : null, width };
}

function crossAlign(v) {
  switch (v) {
    case "center": return "center";
    case "flex-end": case "end": case "self-end": case "right": return "end";
    case "flex-start": case "start": case "self-start": case "left": return "start";
    case "baseline": return "baseline";
    default: return null; // stretch, normal, auto
  }
}

// The common fields of the view an element becomes, and what its children are told of it.
function outerBox(el, st, pctx, C, type, hint) {
  const p = st.p, fs = st.fs;
  const lctx = { fs, basis: pctx.avail, width: C.width, vh: C.vh };
  const sel = desc(el);
  const L = (name) => {
    const v = p[name];
    if (v === undefined) return 0;
    if (v === "auto") return "auto";
    const n = length(v, lctx);
    if (n === null) { C.rep(name + ": " + v, sel); return 0; }
    return n;
  };
  const mt = L("margin-top"), mr = L("margin-right"), mb = L("margin-bottom"), ml = L("margin-left");
  const auto = { t: mt === "auto", r: mr === "auto", b: mb === "auto", l: ml === "auto" };
  const num = (x) => (x === "auto" ? 0 : x);
  const m = { top: num(mt), right: num(mr), bottom: num(mb), left: num(ml) };
  const pad = { top: Math.max(0, L("padding-top")), right: Math.max(0, L("padding-right")), bottom: Math.max(0, L("padding-bottom")), left: Math.max(0, L("padding-left")) };
  const bd = borderOf(el, st, C, lctx);
  const bw = bd.width;
  const pads = { top: pad.top + bw, right: pad.right + bw, bottom: pad.bottom + bw, left: pad.left + bw };
  const padW = pads.left + pads.right, padH = pads.top + pads.bottom;
  const borderBox = (p["box-sizing"] || "").indexOf("border-box") === 0;
  const sctx = { fs, basis: pctx.avail, width: C.width, vh: C.vh };
  const kind = pctx.kind;
  const block = !inlineLevel(st);
  const fields = {};

  // --- width
  const availW = Math.max(0, pctx.avail - num(ml) - num(mr));
  let wpx = null, stretch = false, weight = null, alignH = null, shrink = false;
  const wv = p.width;
  if (wv !== undefined && wv !== "auto") {
    // A content-sized box is what DivKit's wrap_content is: the box takes its children's width, at the start.
    if (/^(max-content|min-content|fit-content(\(.*\))?)$/.test(wv.trim().toLowerCase())) shrink = true;
    else {
    const sz = size(wv, sctx);
    if (!sz) C.rep("width: " + wv, sel);
    else if (sz.pct === 100 && num(ml) === 0 && num(mr) === 0) stretch = true;
    else if (sz.px !== undefined) wpx = borderBox ? sz.px : sz.px + padW;
    else C.rep("width: " + wv, sel);
    }
  } else if (hint && hint.w !== undefined) wpx = hint.w + (borderBox ? 0 : padW);
  const grow = parseFloat(p["flex-grow"] || "0") || 0;
  const self = p["align-self"] && p["align-self"] !== "auto" ? p["align-self"] : null;
  const selfJ = p["justify-self"] && p["justify-self"] !== "auto" ? p["justify-self"] : null;
  // Where a column or a grid puts a child narrower than it is: null stretches it.
  const across = kind === "col" ? crossAlign(pctx.g ? selfJ || pctx.ai : self || pctx.ai) : kind === "grid" ? crossAlign(selfJ || pctx.ji) : null;
  if (!stretch && across) alignH = across === "end" ? "right" : across === "center" ? "center" : "left";
  if (wpx === null && !stretch && !shrink) {
    const control = type === "control";
    if (kind === "row") {
      const basis = p["flex-basis"];
      const bs = basis && basis !== "auto" && basis !== "content" ? size(basis, sctx) : null;
      if (bs && bs.px !== undefined && grow === 0) wpx = borderBox ? bs.px : bs.px + padW;
      // A wrapping row has no free width to share before its lines are known: what grows there takes a whole
      // line when its basis is one (as a control does), and its content's width when it is not.
      else if (pctx.wrap && (grow > 0 || control)) stretch = control || bs?.pct === 100;
      else if (grow > 0 || control) { stretch = true; weight = grow > 0 ? grow : 1; }
    } else if (kind === "col" || kind === "grid") {
      if (across === null || control) { stretch = true; alignH = null; }
    } else if (control) stretch = true;
    else if (block && type !== "image") stretch = true;
    else if (pctx.ta === "center" || pctx.ta === "right") alignH = pctx.ta;
  }
  if (kind === "row" && !pctx.wrap && grow > 0 && wpx !== null && wv === undefined) { wpx = null; stretch = true; weight = grow; }
  let wrapMin = null, wrapMax = null, wMin = 0;
  const maxv = p["max-width"];
  if (maxv && maxv !== "none") {
    const mx = size(maxv, sctx);
    if (mx && mx.px !== undefined) {
      const mpx = borderBox ? mx.px : mx.px + padW;
      if (stretch && weight === null) { if (availW > mpx) { wpx = mpx; stretch = false; } }
      else if (wpx !== null) wpx = Math.min(wpx, mpx);
      else if (!stretch) wrapMax = mpx;
    } else if (!mx) C.rep("max-width: " + maxv, sel);
  }
  const minv = p["min-width"];
  if (minv && minv !== "auto" && minv !== "0") {
    const mn = size(minv, sctx);
    if (mn && mn.px !== undefined && mn.px > 0) {
      const npx = wMin = borderBox ? mn.px : mn.px + padW;
      if (wpx !== null) wpx = Math.max(wpx, npx);
      else if (stretch) { if (availW < npx && weight === null) { wpx = npx; stretch = false; } }
      else wrapMin = npx;
    }
  }
  if (wpx !== null) {
    fields.width = { type: "fixed", value: round(wpx) };
    if (auto.l && auto.r) alignH = "center";
    else if (auto.l) alignH = "right";
  } else if (stretch) fields.width = weight !== null ? { type: "match_parent", weight } : { type: "match_parent" };
  else {
    const w = { type: "wrap_content" };
    if (wrapMin !== null) w.min_size = { value: round(wrapMin) };
    if (wrapMax !== null) { w.max_size = { value: round(wrapMax) }; w.constrained = true; }
    if (kind === "row" && type === "text" && p["flex-shrink"] !== "0" && !wv) w.constrained = true;
    // Outside a row a box as wide as its content is never wider than its parent, so its text breaks into lines.
    if (kind !== "row" && (type === "text" || type === "container") && (!wv || wv === "auto" || /^fit-content/i.test(wv)) && p["white-space"] !== "nowrap") w.constrained = true;
    if (type === "image" && /^100%$/.test((p["max-width"] || "").trim())) w.constrained = true;
    fields.width = w;
  }
  if (alignH) fields.alignment_horizontal = alignH;
  const contentW = Math.max(0, (wpx !== null ? wpx : availW) - padW);

  // --- height
  let hpx = null, hMatch = false, hWeight = null;
  const hv = p.height;
  // With height: auto a picture's height follows the width it is drawn at, not its height attribute.
  const natural = hv === "auto" && hint && hint.w && hint.h && !p["aspect-ratio"] && (wpx !== null || stretch) ? hint.w / hint.h : null;
  if (hv !== undefined && hv !== "auto") {
    const sz = size(hv, { fs, basis: pctx.contentH, width: C.width, vh: C.vh });
    if (!sz) C.rep("height: " + hv, sel);
    else if (sz.pct === 100) hMatch = true;
    else if (sz.px !== undefined && (sz.pct === undefined || (sz.pct >= 0 && sz.pct < 100))) hpx = borderBox ? sz.px : sz.px + padH;
    else C.rep("height: " + hv, sel);
  } else if (natural) {
    if (wpx !== null) hpx = Math.max(0, wpx - padW) / natural + padH;
    else fields.aspect = { ratio: Math.round(natural * 1000) / 1000 };
  } else if (hint && hint.h !== undefined) hpx = hint.h + (borderBox ? 0 : padH);
  if (kind === "col" && grow > 0 && hpx === null) { hMatch = true; hWeight = grow; }
  let hMin = null, hMax = null;
  const minh = p["min-height"];
  if (minh && minh !== "auto" && minh !== "0") {
    const mn = size(minh, { fs, width: C.width, vh: C.vh });
    if (mn && mn.px !== undefined && mn.px > 0) hMin = borderBox ? mn.px : mn.px + padH;
    else if (!mn || mn.pct !== undefined) C.rep("min-height: " + minh, sel);
  }
  const maxh = p["max-height"];
  if (maxh && maxh !== "none") {
    const mx = size(maxh, { fs, width: C.width, vh: C.vh });
    if (mx && mx.px !== undefined) hMax = borderBox ? mx.px : mx.px + padH;
    else C.rep("max-height: " + maxh, sel);
  }
  if (hMax !== null && hMin !== null) hMax = Math.max(hMax, hMin);
  // A height cut by max-height takes the width with it only where the page leaves the width to the picture.
  let capped = hMax !== null && hpx !== null && hpx > hMax;
  if (capped) {
    hpx = hMax;
    if (natural && wv === "auto") {
      wpx = Math.min(wpx, Math.max(wMin, Math.max(0, hMax - padH) * natural + padW));
      fields.width.value = round(wpx);
      capped = false;
    }
  }
  const background = C.noBg === el ? [] : backgroundOf(el, st, C, { w: wpx !== null ? wpx : stretch && weight === null ? availW : 0, h: hpx !== null ? hpx : 0 });
  const aself = p["align-self"] && p["align-self"] !== "auto" ? p["align-self"] : null;
  const alignV = crossAlign(kind === "row" ? aself || pctx.ai : kind === "grid" ? aself || pctx.ai : null);
  if (hpx !== null) fields.height = { type: "fixed", value: round(hMin !== null ? Math.max(hpx, hMin) : hpx) };
  else if (hMatch) fields.height = hWeight !== null ? { type: "match_parent", weight: hWeight } : { type: "match_parent" };
  else if (kind === "row" && alignV === null && (background.length || bd.border) && !pctx.wrap && pctx.ai !== "flex-start" && pctx.ai !== "start") fields.height = { type: "match_parent" };
  else {
    const h = { type: "wrap_content" };
    if (hMin !== null) h.min_size = { value: round(hMin) };
    if (hMax !== null) { h.max_size = { value: round(hMax) }; h.constrained = true; }
    fields.height = h;
  }
  if (alignV && alignV !== "start") fields.alignment_vertical = alignV === "end" ? "bottom" : alignV;
  else if (alignV === "start") fields.alignment_vertical = "top";
  if (auto.t && auto.b) fields.alignment_vertical = "center";
  else if (auto.t) fields.alignment_vertical = "bottom";

  const ar = p["aspect-ratio"];
  if (ar && ar !== "auto") {
    const parts = ar.split("/").map((x) => parseFloat(x));
    const ratio = parts.length === 2 ? parts[0] / parts[1] : parts[0];
    if (ratio > 0 && isFinite(ratio)) fields.aspect = { ratio: Math.round(ratio * 1000) / 1000 };
  }
  // DivKit's ratio overrules a height, so a box it would make too high is given its height instead.
  if (fields.aspect && hMax !== null) {
    const full = weight !== null ? null : wpx !== null ? wpx : stretch ? availW : null;
    if (full === null) C.rep("max-height with an aspect ratio and no known width", sel);
    else if (full / fields.aspect.ratio > hMax) {
      fields.height = { type: "fixed", value: round(hpx !== null && hv !== "auto" ? Math.max(hpx, hMin || 0) : hMax) };
      delete fields.aspect;
      capped = true;
    }
  }

  // --- spacing and paint
  const edge = (e) => {
    const o = {};
    if (e.top) o.top = round(e.top);
    if (e.right) o.right = round(e.right);
    if (e.bottom) o.bottom = round(e.bottom);
    if (e.left) o.left = round(e.left);
    return Object.keys(o).length ? o : null;
  };
  const mg = edge(m), pd = edge(pads);
  if (mg) fields.margins = mg;
  if (pd) fields.paddings = pd;
  if (background.length) fields.background = background;
  if (bd.border) fields.border = bd.border;
  const op = parseFloat(p.opacity);
  if (!isNaN(op) && op < 1) fields.alpha = Math.max(0, Math.round(op * 100) / 100);
  if (/^(hidden|clip)$/.test(p["overflow-x"] || "") || /^(hidden|clip)$/.test(p["overflow-y"] || "")) fields.clip_to_bounds = true;

  const visible = background.length > 0 || !!bd.border || hpx !== null || hMin !== null || padH + padW > 0 || !!fields.aspect;
  const contentH = fields.height.type === "fixed" ? Math.max(0, fields.height.value - padH) : undefined;
  return { fields, contentW, contentH, visible, auto, pads, wFixed: wpx, capped };
}

// ---------------------------------------------------------------- accessibility and actions

function labelText(el, C) {
  const own = attr(el, "aria-label");
  if (own) return own;
  const by = attr(el, "aria-labelledby");
  if (by) {
    const t = by.split(/\s+/).map((id) => { const n = C.document.getElementById(id); return n ? (n.textContent || "").trim() : ""; }).filter(Boolean).join(" ");
    if (t) return t;
  }
  const textOf = (n) => {
    let s = "";
    for (const c of n.childNodes) {
      if (c.nodeType === 3) s += c.data;
      else if (c.nodeType === 1 && !/^(input|textarea|select|button|script|style)$/.test(lname(c))) s += textOf(c);
    }
    return s;
  };
  for (let a = el.parentElement; a; a = a.parentElement) {
    if (lname(a) === "label") return textOf(a).replace(/\s+/g, " ").trim();
  }
  const id = attr(el, "id");
  if (id) {
    for (const l of C.document.querySelectorAll("label")) if (attr(l, "for") === id) return textOf(l).replace(/\s+/g, " ").trim();
  }
  return "";
}

function a11y(el, kind, _C, extra) {
  const tag = lname(el);
  const role = attr(el, "role");
  const o = {};
  const label = attr(el, "aria-label");
  if (label) o.description = lit(label);
  if (extra && extra.description && !o.description) o.description = lit(extra.description);
  if (/^h[1-6]$/.test(tag) || role === "heading") o.type = "header";
  else if (kind === "image") o.type = "image";
  else if (extra && extra.type) o.type = extra.type;
  else if (isTappable(el) || has(el, "data-hatch-hold")) o.type = "button";
  if (attr(el, "aria-hidden") === "true") o.mode = "exclude";
  else if (kind === "image" && attr(el, "alt") === "") o.mode = "exclude";
  else if (kind === "container" && isTappable(el)) o.mode = "merge";
  else if (Object.keys(o).length) o.mode = "default";
  if (extra && extra.checked !== undefined) o.is_checked = extra.checked;
  return Object.keys(o).length ? o : null;
}

function interact(div, el, C, kind, extra) {
  if (isTappable(el)) {
    const id = C.reg(el);
    div.actions = [{ log_id: id, url: "pronto://tap/" + id }];
  }
  if (has(el, "data-hatch-hold") && !has(el, "disabled")) {
    const id = C.reg(el);
    div.press_start_actions = [{ log_id: id, url: "pronto://press/" + id }];
    div.press_end_actions = [{ log_id: id, url: "pronto://release/" + id }];
  }
  if (has(el, "data-on-contextmenu") && !has(el, "disabled")) {
    const id = C.reg(el);
    div.longtap_actions = [{ log_id: id, url: "pronto://contextmenu/" + id }];
  }
  const a = a11y(el, kind, C, extra);
  if (a) div.accessibility = a;
  return div;
}

// ---------------------------------------------------------------- unsupported properties

function checkProps(el, st, C, par) {
  if (unseen(el, C)) return;
  const p = st.p;
  const sel = desc(el);
  const pos = p.position;
  if ((pos === "absolute" || pos === "fixed") && !C.pinned.has(el)) C.rep("position: " + pos, sel);
  if (p.float === "left" || p.float === "right") C.rep("float", sel);
  for (const name of ["transform", "filter", "backdrop-filter", "clip-path", "mix-blend-mode", "text-shadow", "column-count", "columns"]) {
    const v = p[name];
    if (v !== undefined && v !== "none" && v !== "normal" && v !== "auto") C.rep(name, sel);
  }
  if (p["writing-mode"] && p["writing-mode"] !== "horizontal-tb") C.rep("writing-mode", sel);
  for (const axis of ["overflow-x", "overflow-y"]) {
    if ((p[axis] === "auto" || p[axis] === "scroll") && !(C.pinned.has(el) && p["max-height"])) C.rep("overflow: " + p[axis] + " (no inner scrolling)", sel);
  }
  if (p["grid-template-areas"] && p["grid-template-areas"] !== "none") C.rep("grid-template-areas", sel);
  const fstyle = p["font-style"];
  if ((fstyle === "italic" || fstyle === "oblique") && (!par || par.p["font-style"] !== fstyle)) C.rep("font-style: italic", sel);
  const fam = p["font-family"];
  if (fam && !st.family && (!par || par.p["font-family"] !== fam)) {
    const first = fam.split(",")[0].trim().replace(/^["']|["']$/g, "").toLowerCase();
    if (!/^(system-ui|sans-serif|ui-sans-serif|-apple-system|blinkmacsystemfont|roboto|inherit|monospace|ui-monospace|courier|menlo|consolas|monaco)$/.test(first)) C.rep("font-family: " + first, sel);
  }
  const h = p.height;
  if (h && C.vh == null && /(vh|svh|dvh|lvh)$/.test(h)) C.rep("height: " + h, sel);
}

// ---------------------------------------------------------------- conversion

// An element with a border above or below only gets a separator before or after it.
function decorate(el, divs, C) {
  const e = C.edges.get(el);
  if (!e || divs.length !== 1 || !opaque((e.top || e.bottom).c)) return divs;
  const d = divs[0];
  const wrap = { type: "container", id: d.id + "_w", orientation: "vertical", width: d.width || { type: "match_parent" }, height: { type: "wrap_content" } };
  for (const k of ["margins", "alignment_horizontal", "alignment_vertical"]) if (d[k]) { wrap[k] = d[k]; delete d[k]; }
  if (d.height && d.height.type === "match_parent") { wrap.height = d.height; }
  d.width = { type: "match_parent" };
  const line = (s, n) => ({ type: "separator", id: d.id + "_" + n, delimiter_style: { color: s.c, orientation: "horizontal" }, height: { type: "fixed", value: Math.max(1, round(s.w)) } });
  wrap.items = [].concat(e.top ? [line(e.top, "top")] : [], [d], e.bottom ? [line(e.bottom, "bottom")] : []);
  return [wrap];
}

// A bevel is four strips over the view's face: light along the top and left, dark along the bottom and
// right, as a border paints only its own edges and leaves the inside to what lies behind. The view itself,
// which keeps its padding for the edge, its action and its id, lies over them without a background.
function bevel(el, divs, C) {
  const e = C.bevels.get(el);
  if (!e || divs.length !== 1) return divs;
  const d = divs[0];
  const face = d.background;
  const wrap = { type: "container", id: d.id + "_b", orientation: "overlap", width: d.width, height: d.height };
  for (const k of ["margins", "alignment_horizontal", "alignment_vertical"]) if (d[k]) { wrap[k] = d[k]; delete d[k]; }
  // A grid that stretches (css grids size to their tracks) stays as wide as its content inside the frame, which
  // stretches for it: a match_parent view under an overlap adds nothing to the width its parents wrap to.
  d.width = d.width && d.width.type === "wrap_content" ? d.width : d.width && d.width.type === "match_parent" && layoutKind(C.style(el)) === "grid" ? { type: "wrap_content" } : { type: "match_parent" };
  d.height = d.height && d.height.type === "wrap_content" ? d.height : { type: "match_parent" };
  delete d.background;
  const w = Math.max(1, round(e.w));
  const strip = (n, color, width, height, h, v) => {
    const o = { type: "container", id: d.id + "_" + n, width, height, background: [{ type: "solid", color }], items: [] };
    if (h) o.alignment_horizontal = h;
    if (v) o.alignment_vertical = v;
    return o;
  };
  const all = { type: "match_parent" }, edge = { type: "fixed", value: w };
  wrap.items = [
    ...(face ? [{ type: "container", id: d.id + "_face", width: all, height: all, background: face, items: [] }] : []),
    strip("top", e.light, all, edge),
    strip("left", e.light, edge, all),
    strip("bottom", e.dark, all, edge, null, "bottom"),
    strip("right", e.dark, edge, all, "right"),
    d,
  ];
  return [wrap];
}

// A position: fixed element that names an inset on each axis is drawn as a layer over the screen, not
// where it stands: `{h, v}`, each {from: "start" | "end", both, a, z}: pinned to that edge, or to both
// (and stretched, when its size is auto), the insets a and z in dp. Null for one that is not: no
// inset on an axis leaves it where it would have stood, and an inset it cannot measure is no inset.
function fixedLayer(st, C) {
  if (st.p.position !== "fixed") return null;
  let bad = false;
  const inset = (name, basis) => {
    const v = st.p[name];
    if (v === undefined || v === "auto") return null;
    const n = length(v, { fs: st.fs, basis, width: C.width, vh: C.vh });
    if (n === null) bad = true;
    return n;
  };
  const axis = (first, last, basis, dim) => {
    const a = inset(first, basis), z = inset(last, basis);
    const auto = !st.p[dim] || st.p[dim] === "auto", full = st.p[dim] === "100%";
    if (a !== null && z !== null) return { from: "start", both: auto || full, a, z };
    if (a !== null) return { from: "start", both: false, a, z: 0 };
    if (z !== null) return { from: "end", both: false, a: 0, z };
    return null;
  };
  const h = axis("left", "right", C.width, "width"), v = axis("top", "bottom", C.vh, "height");
  return h && v && !bad ? { h, v } : null;
}

// A sticky element's view, and how near the window's top or foot it may come, in dp: the host moves it (Sticky.kt). On a
// fullscreen page nothing scrolls, so it stands where it is.
function stick(sel, st, divs, C) {
  if (st.p.position !== "sticky" || C.fullscreen) return;
  const at = {};
  for (const side of ["top", "bottom"]) {
    const v = st.p[side];
    if (v === undefined || v === "auto") continue;
    const n = length(v, { fs: st.fs, basis: C.vh, width: C.width, vh: C.vh });
    if (n !== null) at[side] = round(n);
  }
  if (Object.keys(at).length) for (const d of divs) C.sticky.push({ id: d.id, ...at });
  else C.rep("position: sticky", sel);
}

// Whether a layer is put away, as a closed sheet or its scrim is: clear and taking no touch, or moved off by its whole size.
function away({ p }) {
  if (parseFloat(p.opacity) === 0 && p["pointer-events"] === "none") return true;
  return [...(p.transform || "").matchAll(/(-?[\d.]+)%/g)].some((m) => /^translate/.test(p.transform) && Math.abs(parseFloat(m[1])) >= 100);
}

// A layer that scrolls what is higher than it: its own box, holding DivKit's gallery with the content as the one item.
function scrolling(d) {
  const { orientation, items, item_spacing, content_alignment_horizontal, content_alignment_vertical, ...box } = d;
  const item = { type: "container", id: d.id + "_g", width: { type: "match_parent" }, height: { type: "wrap_content" }, orientation, items, item_spacing, content_alignment_horizontal, content_alignment_vertical };
  for (const k of Object.keys(item)) if (item[k] === undefined) delete item[k];
  return { ...box, orientation: "vertical", items: [{ type: "gallery", orientation: "vertical", width: { type: "match_parent" }, height: { type: "wrap_content", constrained: true }, items: [item] }] };
}

function convert(el, pctx, C) {
  // no box of its own, so no place either: a closed sheet with display: contents leaves what it holds in the page
  if (layoutKind(C.style(el)) === "contents") return convertAt(el, pctx, C);
  if (!C.pinned.has(el) && drawn(el, C)) {
    const st = C.style(el);
    const layer = fixedLayer(st, C);
    if (layer && away(st)) return [];
    if (layer) {
      C.pinned.add(el);
      // its slot is taken before its children are converted: a fixed element inside it lies over it
      const slot = C.overlays.length;
      C.overlays.push(null);
      const placed = [];
      const z = parseInt(st.p["z-index"], 10) || 0;
      // the slot is given up (or filled) even when the conversion throws, so no hole is left in the layers
      try {
        const divs = convertAt(el, { kind: "block", avail: C.width, ta: undefined }, C);
        for (let d of divs) {
          // It takes every touch on it, so none reaches the page below, and tells the page of a tap as a browser does.
          if (!d.actions && !/^(input|select)$/.test(d.type) && st.p["pointer-events"] !== "none") {
            const id = C.reg(el);
            Object.assign(d, { actions: [{ log_id: id, url: "pronto://tap/" + id }], action_animation: { name: "no_animation", duration: 0 } });
          }
          if (d.type === "container" && d.orientation === "vertical" && /^(auto|scroll)$/.test(st.p["overflow-y"] || "") && d.height?.max_size) d = scrolling(d);
          const mg = Object.assign({}, d.margins);
          const place = (ax, side, size, lo, hi, align) => {
            if (ax.both) d[size] = { type: "match_parent" };
            else if (d[size] && d[size].type === "match_parent") d[size] = { type: "wrap_content" };
            if (ax.from === "end" && !ax.both) d[align] = side === "x" ? "right" : "bottom";
            else if (!ax.both) d[align] = side === "x" ? "left" : "top";
            if (ax.a) mg[lo] = (mg[lo] || 0) + round(ax.a);
            if (ax.z) mg[hi] = (mg[hi] || 0) + round(ax.z);
          };
          place(layer.h, "x", "width", "left", "right", "alignment_horizontal");
          place(layer.v, "y", "height", "top", "bottom", "alignment_vertical");
          if (Object.keys(mg).length) d.margins = mg;
          // what lies under its unseen text fills the layer as the wrapper does
          if (d.id?.endsWith("_u")) for (const k of ["width", "height"]) if (d[k]?.type === "match_parent") d.items[0][k] = { type: "match_parent" };
          C.depth.set(d, z);
          placed.push(d);
        }
      } finally {
        C.overlays.splice(slot, 1, ...placed);
      }
      return [];
    }
  }
  const divs = convertAt(el, pctx, C);
  if (divs.length) stick(desc(el), C.style(el), divs, C);
  return divs;
}

function convertAt(el, pctx, C) {
  let out = convertOne(el, pctx, C);
  if (C.edges.size) out = decorate(el, out, C);
  if (C.bevels.size) out = bevel(el, out, C);
  if (C.hushed.size) out = unhush(el, out, C);
  return out;
}

function convertOne(el, pctx, C) {
  if (!drawn(el, C)) return [];
  const tag = lname(el);
  const st = C.style(el);
  checkProps(el, st, C, el.parentElement ? C.style(el.parentElement) : null);
  const kind = layoutKind(st);
  if (kind === "contents") return childItems(el, st, pctx, C, pctx.kind !== "block", C.reg(el));
  switch (tag) {
    case "img": return imageDiv(el, st, pctx, C);
    case "input": return inputDiv(el, st, pctx, C);
    case "textarea": return fieldDiv(el, st, pctx, C);
    case "select": return selectDiv(el, st, pctx, C);
    case "hr": return ruleDiv(el, st, pctx, C);
    case "scene": return sceneDiv(el, st, pctx, C);
    case "br": return [];
    default:
  }
  const flexish = kind === "flex" || kind === "grid";
  if (textOnly(el, flexish, C)) return textElement(el, st, pctx, C, flexish);
  return containerElement(el, st, pctx, C, kind);
}

// The style of a ::before or ::after that is a box and no text: empty, with a size, and placed as a child is.
function boxStyle(el, which, flexish, C) {
  const st = C.styler.box(el, which);
  const p = st?.p;
  if (!p || !/^(["'])\1$/.test((p.content || "").trim()) || p.display === "none" || p.visibility === "hidden") return null;
  if (!(p.width || p.height) || (!flexish && inlineLevel(st))) return null;
  if (p.position === "absolute" || p.position === "fixed") { C.rep("position: " + p.position, desc(el) + "::" + which); return null; }
  return st;
}

function boxDiv(el, which, pctx, C) {
  const st = boxStyle(el, which, pctx.kind !== "block", C);
  if (!st) return null;
  const { fields, visible } = outerBox(C.document.createElement("span"), st, pctx, C, "container");
  const id = idOf(el) + (which === "before" ? "_b" : "_a");
  C.boxes.set(id, st);
  if (!visible) return null;
  const div = { type: "container", id, orientation: "vertical", items: [], ...fields };
  stick(desc(el) + "::" + which, st, [div], C);
  return div;
}

function textOnly(el, flexish, C) {
  if (boxStyle(el, "before", flexish, C) || boxStyle(el, "after", flexish, C)) return false;
  if (!flexish && loneTapChild(el, C)) return false;
  for (const n of el.childNodes) {
    if (n.nodeType !== 1 || !drawn(n, C)) continue;
    if (flexish || !isPhrasing(n, C)) return false;
  }
  return true;
}

function markerOf(el, st) {
  const tag = lname(el);
  if (tag === "summary") {
    if (st.p["list-style-type"] === "none") return "";
    const par = el.parentElement;
    return par && has(par, "open") ? "▾ " : "▸ ";
  }
  if (tag === "li" && st.p["list-style-type"] && st.p["list-style-type"] !== "none") {
    const par = el.parentElement;
    if (par && lname(par) === "ol") {
      let n = 0;
      for (const s of par.children) { if (lname(s) === "li") n++; if (s === el) break; }
      return n + ". ";
    }
    return "• ";
  }
  return "";
}

function textElement(el, st, pctx, C, flexish) {
  const run = buildRun(el.childNodes, st, C, el, markerOf(el, st));
  const b = outerBox(el, st, pctx, C, "text");
  if (run.text === "" && !b.visible) return run.said ? [hushDiv(el, run.said, C)] : [];
  const id = C.reg(el);
  const div = Object.assign({ type: "text", id, text: lit(run.text) }, textProps(st), b.fields);
  if (run.ranges.length) div.ranges = run.ranges.map((r) => Object.assign({}, r));
  const p = st.p;
  if (flexish) {
    const ai = crossAlign(p["align-items"]), jc = p["justify-content"] || p["justify-items"];
    if (ai) div.text_alignment_vertical = ai === "start" ? "top" : ai === "end" ? "bottom" : ai;
    if (!div.text_alignment_horizontal) {
      const j = crossAlign(jc);
      if (j === "center") div.text_alignment_horizontal = "center";
      else if (j === "end") div.text_alignment_horizontal = "right";
    }
  } else if (lname(el) === "button" || (lname(el) === "input")) div.text_alignment_vertical = "center";
  return [interact(div, el, C, "text", run.said ? { description: run.said } : undefined)];
}

// Text for a screen reader alone: a view of its own, one transparent pixel.
function hushDiv(el, said, C) {
  const one = { type: "fixed", value: 1 };
  return interact({ type: "text", id: C.reg(el), text: lit(said), font_size: 1, max_lines: 1, text_color: "#00000000", width: one, height: one }, el, C, "text");
}

function anonText(run, st, cctx, _C, id) {
  const div = Object.assign({ type: "text", id, text: lit(run.text), width: cctx.kind === "row" ? { type: "wrap_content" } : { type: "match_parent" }, height: { type: "wrap_content" } }, textProps(st));
  if (run.ranges.length) div.ranges = run.ranges.map((r) => Object.assign({}, r));
  if (run.said) div.accessibility = { description: lit(run.said), mode: "default" };
  return div;
}

// The id of the element a view stands for, the view's own or its wrapper's (decorate, bevel, unhush).
const bareId = (d) => d.id?.replace(/(_[wbu])+$/, "");

// Keeps the text of an unseen child (null: of some within a line) for its parent, or for the element around one with display: contents.
function hush(parent, said, child, C) {
  while (layoutKind(C.style(parent)) === "contents" && parent.parentElement) parent = parent.parentElement;
  if (said) C.hushed.set(parent, [...C.hushed.get(parent) || [], { said, child }]);
}

// An element's unseen children lie over its corner, where they take no room and no gap; a control says them itself.
function unhush(el, divs, C) {
  const kept = C.hushed.get(el);
  if (!kept || divs.length > 1) return divs;
  const views = () => kept.map(({ said, child }, i) => child ? hushDiv(child, said, C) : { ...hushDiv(el, said, C), id: idOf(el) + "_h" + i });
  if (!divs.length) return views();
  const d = divs[0];
  if (isTappable(el)) {
    if (!d.accessibility?.description) d.accessibility = Object.assign({ mode: "merge" }, d.accessibility, { description: lit(spoken(el.childNodes, C)) });
    return divs;
  }
  const wrap = { type: "container", id: d.id + "_u", orientation: "overlap", width: d.width, height: d.height };
  for (const k of ["margins", "alignment_horizontal", "alignment_vertical"]) if (d[k]) { wrap[k] = d[k]; delete d[k]; }
  if (d.width?.type === "match_parent") d.width = { type: "match_parent" };
  if (d.height?.type === "match_parent") d.height = { type: "match_parent" };
  wrap.items = [d, ...views()];
  return [wrap];
}

// The views of an element's children: runs of text and inline elements become text, the rest convert.
function childItems(el, st, cctx, C, flexish, parentId) {
  const out = [];
  let run = [];
  let k = 0;
  const lone = flexish ? null : loneTapChild(el, C);
  const flush = () => {
    if (!run.length) return;
    const r = buildRun(run, st, C, null, "");
    run = [];
    if (r.text !== "") out.push(anonText(r, st, cctx, C, parentId + "_t" + k++));
    else if (r.said) hush(el, r.said, null, C);
  };
  for (const n of el.childNodes) {
    if (n.nodeType === 3) { run.push(n); continue; }
    if (n.nodeType !== 1 || !drawn(n, C)) continue;
    if (!flexish && isPhrasing(n, C) && n !== lone) { run.push(n); continue; }
    flush();
    if (unseen(n, C)) { hush(el, spoken([n], C), n, C); continue; }
    try { for (const d of convert(n, cctx, C)) out.push(d); } catch (e) { C.rep("compile error: " + (e && e.message), desc(n)); }
  }
  flush();
  return out;
}

// Expand fixed, flexible and auto tracks. Other sizes go to gridColumns.
function trackSizes(v, lctx) {
  const out = [];
  for (const t of splitWs(v.trim().toLowerCase())) {
    if (t === "auto") { out.push({ auto: true }); continue; }
    const rep = /^repeat\(\s*(\d+)\s*,\s*([\s\S]+)\)$/.exec(t);
    if (rep) {
      const inner = trackSizes(rep[2], lctx);
      if (!inner) return null;
      for (let k = 0; k < parseInt(rep[1], 10); k++) out.push(...inner);
      continue;
    }
    const mm = /^minmax\(([\s\S]+)\)$/.exec(t);
    const one = mm ? (splitTop(mm[1], ",")[1] || "").trim() : t;
    const fr = /^(\d*\.?\d+)fr$/.exec(one);
    if (fr) { out.push({ fr: parseFloat(fr[1]) }); continue; }
    const px = mm ? null : length(one, lctx);
    if (px === null) return null;
    out.push({ px });
  }
  return out;
}

// DivKit grids can collapse match_parent cells to zero. Give explicit tracks
// weights even when equal. A row can wrap one trailing auto value.
const weightedTracks = (tracks) => tracks && tracks.length > 1 && !tracks.slice(0, -1).some((t) => t.auto);

function gridColumns(st, gap, avail, el, C) {
  const v = (st.p["grid-template-columns"] || "").trim().toLowerCase();
  if (!v || v === "none") return 1;
  const lctx = { fs: st.fs, basis: avail, width: C.width, vh: C.vh };
  const rep = /^repeat\(\s*(auto-fit|auto-fill|\d+)\s*,\s*([\s\S]+)\)$/.exec(v);
  const equal = (t) => /^(1fr|minmax\([^,]+,\s*1fr\))$/.test(t.trim());
  if (rep) {
    const tracks = splitWs(rep[2].trim());
    if (rep[1] === "auto-fit" || rep[1] === "auto-fill") {
      const t = tracks[0] || "";
      const mm = /^minmax\(([\s\S]+)\)$/.exec(t);
      const min = length(mm ? splitTop(mm[1], ",")[0].trim() : t, lctx);
      if (min === null || min <= 0) { C.rep("grid-template-columns: " + v, desc(el)); return 1; }
      const capacity = Math.max(1, Math.floor((avail + gap) / (min + gap)));
      if (rep[1] === "auto-fill" || capacity === 1) return capacity;
      // Collapse empty auto-fit tracks before measuring children. A short last
      // row still shares the tracks occupied by the widest row.
      let at = 0, used = 0;
      for (const n of el.childNodes) {
        let span;
        if (n.nodeType === 3 && !isBlank(n.data)) span = 1;
        else if (n.nodeType === 1 && drawn(n, C)) span = spanOf(n, C.style(n), capacity);
        else continue;
        if (at + span > capacity) at = 0;
        at += span;
        if (at === capacity) return capacity;
        used = Math.max(used, at);
      }
      return Math.max(1, used);
    }
    if (!tracks.every(equal)) C.rep("grid-template-columns with tracks of unequal size", desc(el));
    return Math.max(1, parseInt(rep[1], 10) * tracks.length);
  }
  const tracks = splitWs(v);
  if (!tracks.every(equal)) C.rep("grid-template-columns with tracks of unequal size", desc(el));
  return Math.max(1, tracks.length);
}

function spanOf(_el, st, cols) {
  const v = (st.p["grid-column"] || "").trim();
  if (!v) return 1;
  const m = /^span\s+(\d+)$/.exec(v);
  if (m) return Math.min(cols, parseInt(m[1], 10));
  const r = /^(-?\d+)\s*\/\s*(-?\d+|span\s+\d+)$/.exec(v);
  if (r) {
    if (r[2] === "-1") return Math.max(1, cols - (parseInt(r[1], 10) - 1));
    const sp = /^span\s+(\d+)$/.exec(r[2]);
    if (sp) return Math.min(cols, parseInt(sp[1], 10));
    return Math.max(1, Math.min(cols, parseInt(r[2], 10) - parseInt(r[1], 10)));
  }
  return 1;
}

function containerElement(el, st, pctx, C, kind) {
  const p = st.p;
  const b = outerBox(el, st, pctx, C, "container");
  const id = C.reg(el);
  const fs = st.fs;
  const lctx = { fs, basis: b.contentW, width: C.width, vh: C.vh };
  const gapOf = (name) => { const v = p[name]; if (v === undefined || v === "normal") return 0; const n = length(v, lctx); return n === null ? 0 : Math.max(0, n); };
  const rowGap = gapOf("row-gap"), colGap = gapOf("column-gap");
  const div = Object.assign({ type: "container", id }, b.fields);
  let items;
  let childCtx;
  let reverse = false;
  let stacked = false; // a grid of one column

  if (kind === "flex") {
    const dir = (p["flex-direction"] || "row").toLowerCase();
    const row = dir === "row" || dir === "row-reverse";
    reverse = /reverse$/.test(dir);
    childCtx = { kind: row ? "row" : "col", avail: b.contentW, contentH: b.contentH, ai: p["align-items"], ji: p["justify-items"], ta: p["text-align"] };
    div.orientation = row ? "horizontal" : "vertical";
    if (row && (p["flex-wrap"] || "nowrap") !== "nowrap") {
      div.layout_mode = "wrap";
      childCtx.wrap = true;
      if (rowGap) div.line_spacing = round(rowGap);
    }
    const spacing = row ? colGap : rowGap;
    if (spacing) div.item_spacing = round(spacing);
    const jc = (p["justify-content"] || "").toLowerCase();
    const main = { center: "center", "flex-end": row ? "right" : "bottom", end: row ? "right" : "bottom", right: "right", "space-between": "space-between", "space-around": "space-around", "space-evenly": "space-evenly" }[jc];
    if (main && !(reverse && (jc === "flex-end" || jc === "end"))) div[row ? "content_alignment_horizontal" : "content_alignment_vertical"] = main;
    else if (reverse && (jc === "flex-end" || jc === "end")) div[row ? "content_alignment_horizontal" : "content_alignment_vertical"] = row ? "left" : "top";
    else if (reverse && !jc) div[row ? "content_alignment_horizontal" : "content_alignment_vertical"] = row ? "right" : "bottom";
    items = childItems(el, st, childCtx, C, true, id);
    // Beside a picture that shrinks (imageDiv), a single word keeps its width: no browser breaks it to make room.
    if (row && items.some((d) => d.items?.[0]?.id?.endsWith("_l"))) {
      for (const d of items) if (d.type === "text" && d.width.type === "wrap_content" && !/\s/.test(d.text.trim())) d.width.constrained = false;
    }
  } else if (kind === "grid") {
    const template = p["grid-template-columns"] || "";
    let tracks = trackSizes(template, lctx);
    const cols = weightedTracks(tracks) ? tracks.length : gridColumns(st, colGap, b.contentW, el, C);
    if (cols > 1 && /^repeat\(\s*auto-(fit|fill)\s*,/i.test(template.trim())) {
      tracks = Array(cols).fill({ fr: 1 });
    }
    if (weightedTracks(tracks)) {
      // Each grid row is a horizontal container, its cells a fixed width or a weight.
      // A weight is the cell's width in dp (its tracks and the gaps between them): DivKit shares what the row's
      // fixed cells and margins leave in proportion to the weights, so each cell comes out as the track would.
      const frs = tracks.reduce((a, t) => a + (t.fr || 0), 0);
      const fixed = tracks.reduce((a, t) => a + (t.px || 0), 0);
      const unit = frs > 0 ? Math.max(0, (b.contentW - fixed - colGap * (cols - 1)) / frs) : 0;
      const w2 = (n) => Math.max(0.01, Math.round(n * 100) / 100);
      const widthOf = (span) => {
        const gaps = colGap * (span.length - 1);
        if (span.length === 1 && span[0].auto) return { type: "wrap_content" };
        if (span.every((t) => t.fr !== undefined)) return { type: "match_parent", weight: w2(span.reduce((a, t) => a + t.fr, 0) * unit + gaps) };
        if (span.every((t) => t.px !== undefined)) return { type: "fixed", value: round(span.reduce((a, t) => a + t.px, 0) + gaps) };
        return null;
      };
      const spanPx = (from, sp) => {
        const span = tracks.slice(from, from + sp);
        if (span.some((t) => t.auto)) return b.contentW;
        return span.reduce((a, t) => a + (t.fr !== undefined ? t.fr * unit : t.px), 0) + colGap * (sp - 1);
      };
      childCtx = { kind: "grid", avail: 0, ai: p["align-items"], ji: p["justify-items"], ta: p["text-align"] };
      div.orientation = "vertical";
      if (rowGap) div.item_spacing = round(rowGap);
      // each child is converted for its own cell (its track span's width), and keeps the views it came out as
      // (a border's or a bevel's wrapper, the children of a display: contents element)
      const rows = [];
      let at = 0, row = null, k = 0;
      const place = (divs, sp) => {
        for (const d of divs) {
          if (!row || at + sp > cols) { row = []; rows.push(row); at = 0; }
          row.push({ d, from: at, sp });
          at += sp;
        }
      };
      for (const n of el.childNodes) {
        if (n.nodeType === 3) {
          const r = buildRun([n], st, C, null, "");
          if (r.text !== "") place([anonText(r, st, Object.assign({}, childCtx, { avail: b.contentW }), C, id + "_t" + k++)], 1);
          continue;
        }
        if (n.nodeType !== 1 || !drawn(n, C)) continue;
        if (unseen(n, C)) { hush(el, spoken([n], C), n, C); continue; }
        const nst = C.style(n);
        const sp = spanOf(n, nst, cols);
        const start = !row || at + sp > cols ? 0 : at;
        const cellCtx = Object.assign({}, childCtx, { avail: Math.max(0, spanPx(start, sp)) });
        const contents = layoutKind(nst) === "contents";
        if (contents) C.rep("display: contents inside a weighted grid", desc(n));
        let divs = [];
        try { divs = convert(n, cellCtx, C); } catch (e) { C.rep("compile error: " + (e && e.message), desc(n)); }
        place(divs, contents ? 1 : sp);
      }
      items = rows.map((r, n) => {
        const line = { type: "container", id: id + "_r" + n, orientation: "horizontal", width: { type: "match_parent" }, height: { type: "wrap_content" }, items: [] };
        let used = 0;
        for (const c of r) {
          const span = tracks.slice(c.from, c.from + c.sp);
          let w = widthOf(span);
          if (!w) {
            C.rep(span.some((t) => t.auto) ? "a grid cell spanning auto and other tracks" : "a grid cell spanning fixed and flexible tracks", desc(el));
            w = { type: "match_parent", weight: w2(spanPx(c.from, c.sp)) };
          }
          c.d.width = w;
          if (colGap && c.from + c.sp < cols) c.d.margins = Object.assign({}, c.d.margins, { right: ((c.d.margins || {}).right || 0) + round(colGap) });
          line.items.push(c.d);
          used = c.from + c.sp;
        }
        // tracks a short last row leaves empty keep their share
        if (used < cols) {
          const rest = widthOf(tracks.slice(used));
          if (rest) line.items.push({ type: "container", id: id + "_r" + n + "_e", width: rest, height: { type: "wrap_content" }, items: [] });
          else C.rep("a grid row that ends on fixed and flexible empty tracks", desc(el));
        }
        return line;
      });
    } else if (cols <= 1) {
      stacked = true;
      childCtx = { kind: "col", g: true, avail: b.contentW, ai: p["justify-items"], ji: p["justify-items"], ta: p["text-align"] };
      div.orientation = "vertical";
      if (rowGap) div.item_spacing = round(rowGap);
      items = childItems(el, st, childCtx, C, true, id);
    } else {
      const cell = Math.max(0, (b.contentW - colGap * (cols - 1)) / cols);
      childCtx = { kind: "grid", avail: cell, ai: p["align-items"], ji: p["justify-items"], ta: p["text-align"] };
      div.type = "grid";
      div.column_count = cols;
      items = childItems(el, st, childCtx, C, true, id);
      for (const n of el.childNodes) {
        if (n.nodeType !== 1 || !drawn(n, C)) continue;
        const d = items.find((x) => bareId(x) === idOf(n));
        const sp = d ? spanOf(n, C.style(n), cols) : 1;
        if (sp > 1) d.column_span = sp;
      }
      // the gaps are margins on the cells: DivKit's grid has no spacing of its own
      let cursor = 0;
      const spans = items.map((d) => { const s = Math.min(cols, d.column_span || 1); const at = cursor % cols; if (at + s > cols) cursor += cols - at; const pos = cursor; cursor += s; return { pos, s }; });
      const rows = Math.ceil(cursor / cols);
      items.forEach((d, i) => {
        const at = spans[i].pos % cols, row = Math.floor(spans[i].pos / cols);
        const mg = Object.assign({}, d.margins || {});
        if (colGap && at + spans[i].s < cols) mg.right = (mg.right || 0) + round(colGap);
        if (rowGap && row < rows - 1) mg.bottom = (mg.bottom || 0) + round(rowGap);
        if (Object.keys(mg).length) d.margins = mg;
      });
    }
  } else {
    childCtx = { kind: "block", avail: b.contentW, contentH: b.contentH, ta: p["text-align"] };
    div.orientation = "vertical";
    items = childItems(el, st, childCtx, C, false, id);
    collapseMargins(items);
  }

  // ::before and ::after are a text or a box before and after the rest
  const generated = (which, key) => {
    const text = pseudoText(el, which, C);
    return text ? anonText({ text, ranges: [] }, st, childCtx, C, id + key) : boxDiv(el, which, childCtx, C);
  };
  const before = generated("before", "_b"), after = generated("after", "_a");
  if (before) items.unshift(before);
  if (after) items.push(after);
  if (stacked) {
    // The row of a grid's only item is as high as the grid, so the item is placed down it as well as across.
    const down = crossAlign(p["align-content"]) || (items.length === 1 ? crossAlign(p["align-items"]) : null);
    if (down === "center" || down === "end") div.content_alignment_vertical = down === "end" ? "bottom" : "center";
  }

  if (reverse) items.reverse();
  if (kind === "flex") items = autoMarginSpacers(el, items, childCtx.kind === "row", C, id);
  if (!items.length && !b.visible) return [];
  div.items = items;
  // A layer pinned at its top and bottom has a height of its own.
  const pinned = C.pinned.has(el) && fixedLayer(st, C).v.both;
  if (kind === "flex" && div.orientation === "vertical" && div.height.min_size && !pinned) fillColumn(div);
  return [interact(div, el, C, "container")];
}

// In a scroll view DivKit measures weighted children before applying the
// column's minimum. Pass the minimum through a chain of sole growing children
// without capping tall content. Keep a trailing action below the growing group.
function fillColumn(div) {
  const items = div.items;
  const child = items[0];
  const spacer = (d) => d.height?.weight && d.id?.startsWith(div.id + "_s");
  if (items.some(spacer)) {
    // A height that is measured again as an exact one is shared among weights, and content taller than it must not be spaced apart.
    if (div.height.max_size || div.aspect) return;
    // Automatic margins: what stands between them moves as one, and the free height is shared among those groups.
    // An empty group stands for a margin at an edge. Gaps are only between items, so they are margins here.
    // A group does not clip, or it would cut the shadows of its items.
    const gap = div.item_spacing || 0;
    const groups = [[]];
    for (const d of items) if (spacer(d)) groups.push([]); else groups.at(-1).push(d);
    const first = groups.findIndex((g) => g.length);
    div.items = groups.map((g, i) => ({
      type: "container", orientation: "vertical", width: { type: "match_parent" }, height: { type: "wrap_content" }, item_spacing: gap, clip_to_bounds: false,
      ...(gap && g.length && i > first && { margins: { top: gap } }), items: g,
    }));
    delete div.item_spacing;
    div.content_alignment_vertical = "space-between";
  } else if (items.length === 1 && child.height?.weight && (child.id?.endsWith("_u") ? child.items[0] : child).orientation === "vertical") {
    const inset = (p) => (p?.top || 0) + (p?.bottom || 0);
    const value = div.height.min_size.value - inset(div.paddings) - inset(child.margins);
    if (value <= 0) return;
    child.height = { type: "wrap_content", min_size: { value } };
    const inner = child.id?.endsWith("_u") ? child.items[0] : child;
    inner.height = child.height;
    fillColumn(inner);
  } else if (items.length >= 2 && !div.content_alignment_vertical && items.at(-2).height?.weight && items.filter((d) => d.height?.weight).length === 1) {
    items.at(-2).height = { type: "wrap_content" };
    div.content_alignment_vertical = "space-between";
    if (items.length > 2) {
      div.items = [{ type: "container", orientation: "vertical", width: { type: "match_parent" }, height: { type: "wrap_content" }, item_spacing: div.item_spacing || 0, items: items.slice(0, -1) }, items.at(-1)];
    }
  }
}

// Sibling margins in a block flow collapse to the larger of the two.
function collapseMargins(items) {
  for (let i = 1; i < items.length; i++) {
    const a = items[i - 1].margins, b = items[i].margins;
    if (a && b && a.bottom > 0 && b.top > 0) {
      const t = Math.max(0, b.top - a.bottom);
      if (t) b.top = t; else delete b.top;
      if (!Object.keys(b).length) delete items[i].margins;
    }
  }
}

// `margin-left: auto` in a flex row (or `margin-top: auto` in a column) takes the free space: a
// weighted empty view stands for it.
function autoMarginSpacers(el, items, row, C, parentId) {
  const out = [];
  const byId = new Map();
  for (const n of el.childNodes) if (n.nodeType === 1) byId.set(idOf(n), n);
  const spacer = (key) => ({ type: "container", id: parentId + "_s" + key, width: row ? { type: "match_parent", weight: 1 } : { type: "wrap_content" }, height: row ? { type: "wrap_content" } : { type: "match_parent", weight: 1 }, items: [] });
  let k = 0;
  for (const d of items) {
    // A child with a border, a bevel or unseen text lies in a wrapper (decorate, bevel, unhush).
    const n = byId.get(bareId(d)), st = n ? C.style(n) : C.boxes.get(d.id);
    if (st) {
      const p = st.p;
      // Flex growth takes the free space first. A spacer would compete with
      // the growing child for that space and introduce another gap.
      if (d[row ? "width" : "height"]?.weight && parseFloat(p["flex-grow"]) > 0) return items;
      const start = row ? p["margin-left"] : p["margin-top"], end = row ? p["margin-right"] : p["margin-bottom"];
      if (start === "auto") out.push(spacer(k++));
      out.push(d);
      if (end === "auto") out.push(spacer(k++));
    } else out.push(d);
  }
  return out;
}

// ---------------------------------------------------------------- replaced elements and controls

function imageDiv(el, st, pctx, C) {
  const src = attr(el, "src");
  if (!src) return [];
  const aw = parseFloat(attr(el, "width")), ah = parseFloat(attr(el, "height"));
  const hint = {};
  if (!isNaN(aw) && aw > 0) hint.w = aw;
  if (!isNaN(ah) && ah > 0) hint.h = ah;
  const b = outerBox(el, st, pctx, C, "image", hint);
  const fit = (st.p["object-fit"] || "").toLowerCase();
  const div = Object.assign({ type: "image", id: C.reg(el), image_url: resolveUrl(src, C.base), scale: fit === "cover" ? "fill" : fit === "fill" ? "stretch" : fit === "none" ? "no_scale" : "fit" }, b.fields);
  const alt = attr(el, "alt");
  const acc = interact(div, el, C, "image");
  if (alt && !acc.accessibility.description) acc.accessibility = Object.assign({}, acc.accessibility, { description: lit(alt) });
  // A row's picture that may shrink (min-width: 0) leaves its siblings their room. DivKit shrinks only a box that wraps
  // its content, so the picture fills one that an empty line holds at the picture's width, loaded or not.
  const { width: w, height: h } = div;
  if (pctx.kind === "row" && !pctx.wrap && hint.w && hint.h && st.p.height === "auto" && w.type === "fixed" && h.type === "fixed" && h.value > 0
    && !div.aspect && !div.paddings && !st.p["min-height"] && parseFloat(st.p["min-width"]) === 0 && st.p["flex-shrink"] !== "0" && !b.auto.l && !b.auto.r) {
    const wrap = { type: "container", id: div.id + "_w", orientation: "vertical", width: { type: "wrap_content", constrained: true }, height: { type: "wrap_content" } };
    for (const k of ["margins", "alignment_horizontal", "alignment_vertical"]) if (div[k]) { wrap[k] = div[k]; delete div[k]; }
    div.width = { type: "match_parent" };
    if (!b.capped) {
      div.aspect = { ratio: Math.round(w.value / h.value * 1000) / 1000 };
      div.height = { type: "wrap_content" };
    }
    wrap.items = [{ type: "container", id: div.id + "_l", width: w, height: { type: "fixed", value: 0 }, items: [] }, div];
    return [wrap];
  }
  return [acc];
}

// A v3 scene (the hatch contract's scene, model, anim, camera, audio) is one custom div, "pronto-scene":
// Kotlin's SceneView draws it. bound.js has already refused a scene the contract refuses, so this only
// types what is there, with the contract's defaults (the Unity host's Scene.Of).
const sceneNum = (el, name, dflt) => { const v = attr(el, name); const n = v === null || v.trim() === "" ? NaN : Number(v); return isFinite(n) ? n : dflt; };
const sceneVec = (el, names, dflt) => names.map((n, i) => sceneNum(el, n, dflt[i]));
const sceneKey = (el) => attr(el, "data-hatch-key") || idOf(el);
const sceneOn = (el, name) => has(el, name) && attr(el, name) !== "false";
function sceneProps(el) {
  const props = { background: attr(el, "background") || "", camera: { x: 0, y: 5, z: -8, lookX: 0, lookY: 0, lookZ: 0, fov: 45 }, models: [], anims: [], audios: [] };
  let cam = false;
  for (const c of el.children) {
    const tag = lname(c), key = sceneKey(c);
    if (tag === "model") {
      const [x, y, z] = sceneVec(c, ["x", "y", "z"], [0, 0, 0]), [rx, ry, rz] = sceneVec(c, ["rx", "ry", "rz"], [0, 0, 0]), [sx, sy, sz] = sceneVec(c, ["sx", "sy", "sz"], [1, 1, 1]);
      props.models.push({ key, shape: attr(c, "shape") || "", prefab: attr(c, "prefab") || "", color: attr(c, "color") || "", x, y, z, rx, ry, rz, sx, sy, sz });
    } else if (tag === "anim") {
      const [dx, dy, dz] = sceneVec(c, ["dx", "dy", "dz"], [0, 0, 0]);
      props.anims.push({ key, target: attr(c, "target") || "", clip: attr(c, "clip") || "", duration: sceneNum(c, "duration", 0.5), dx, dy, dz, spin: sceneNum(c, "spin", 0), loop: sceneOn(c, "loop") });
    } else if (tag === "camera" && !cam) {
      cam = true;
      const [x, y, z] = ["x", "y", "z"].some((n) => has(c, n)) ? sceneVec(c, ["x", "y", "z"], [0, 0, 0]) : [0, 5, -8];
      const [lookX, lookY, lookZ] = sceneVec(c, ["look-x", "look-y", "look-z"], [0, 0, 0]);
      props.camera = { x, y, z, lookX, lookY, lookZ, fov: sceneNum(c, "fov", 45) };
    } else if (tag === "audio") {
      props.audios.push({ key, clip: attr(c, "clip") || "", volume: sceneNum(c, "volume", 1), loop: sceneOn(c, "loop") });
    }
  }
  return props;
}

function sceneDiv(el, st, pctx, C) {
  const b = outerBox(el, st, pctx, C, "scene", {});
  const f = b.fields;
  // No size from the CSS: the width of the page and a square.
  if (f.width.type === "wrap_content") f.width = { type: "match_parent" };
  if (f.height.type === "wrap_content" && !f.aspect) f.aspect = { ratio: 1 };
  return [Object.assign({ type: "custom", id: C.reg(el), custom_type: "pronto-scene", custom_props: sceneProps(el) }, f)];
}

function ruleDiv(el, st, pctx, C) {
  const b = outerBox(el, st, pctx, C, "container");
  const top = st.p["border-top-width"];
  const thick = Math.max(1, round(parseFloat(top) > 0 ? parseFloat(top) : b.fields.height && b.fields.height.value ? b.fields.height.value : 1));
  const bg = b.fields.background && b.fields.background[0] && b.fields.background[0].color;
  const color = bg || parseColor(st.p["border-top-color"] || "currentcolor", colorOf(st), st.scope.dark) || colorOf(st);
  const div = { type: "separator", id: C.reg(el), delimiter_style: { color, orientation: "horizontal" }, width: b.fields.width, height: { type: "fixed", value: thick } };
  if (b.fields.margins) div.margins = b.fields.margins;
  return [div];
}

function fieldBase(el, st, pctx, C, _type, hint) {
  const b = outerBox(el, st, pctx, C, "control", hint);
  const id = C.reg(el);
  const tp = textProps(st);
  delete tp.max_lines;
  const div = Object.assign({ id }, tp, b.fields);
  const ph = attr(el, "placeholder");
  if (ph) {
    div.hint_text = lit(ph);
    const pr = C.styler.pseudo(el, "placeholder");
    const hc = pr && pr.color ? parseColor(pr.color, colorOf(st), st.scope.dark) : null;
    div.hint_color = hc || "#80" + colorOf(st).slice(3);
  }
  return { div, id, b };
}

function inputDiv(el, st, pctx, C) {
  const type = (attr(el, "type") || "text").toLowerCase();
  if (type === "submit" || type === "button" || type === "reset") {
    const label = attr(el, "value") || (type === "submit" ? "Submit" : type === "reset" ? "Reset" : "");
    const b = outerBox(el, st, pctx, C, "text");
    const div = Object.assign({ type: "text", id: C.reg(el), text: lit(label), text_alignment_vertical: "center" }, textProps(st), b.fields);
    if (!div.text_alignment_horizontal) div.text_alignment_horizontal = "center";
    return [interact(div, el, C, "text")];
  }
  if (type === "checkbox" || type === "radio") return checkDiv(el, st, pctx, C, type);
  if (type === "file" || type === "color" || type === "range" || type === "image") { C.rep("input type=" + type, desc(el)); return []; }
  if (/^(date|time|datetime-local|month|week)$/.test(type)) C.rep("input type=" + type + " (drawn as a text field)", desc(el));
  const mode = (attr(el, "inputmode") || "").toLowerCase();
  let keyboard = "single_line_text";
  if (type === "email" || mode === "email") keyboard = "email";
  else if (type === "url" || mode === "url") keyboard = "uri";
  else if (type === "tel" || mode === "tel") keyboard = "phone";
  else if (type === "number" || mode === "numeric" || mode === "decimal") keyboard = "number";
  else if (type === "password") keyboard = "password";
  return [textField(el, st, pctx, C, keyboard, type)];
}

function fieldDiv(el, st, pctx, C) {
  return [textField(el, st, pctx, C, "multi_line_text", "textarea")];
}

function textField(el, st, pctx, C, keyboard, type) {
  const multi = type === "textarea";
  let hint;
  if (multi) {
    const rows = parseInt(attr(el, "rows"), 10) || 2;
    const lh = lineHeight(st) || st.fs * 1.2;
    hint = { minH: rows * lh };
  }
  const { div, id, b } = fieldBase(el, st, pctx, C, "input", null);
  div.type = "input";
  div.text_variable = "v_" + id;
  div.keyboard_type = keyboard;
  C.vars.push({ type: "string", name: "v_" + id, value: String(el.value === undefined || el.value === null ? "" : el.value) });
  if (multi) {
    const h = div.height && div.height.type === "wrap_content" ? div.height : null;
    const pads = b.pads.top + b.pads.bottom;
    if (h) h.min_size = { value: round(hint.minH + pads) };
  }
  const ml = parseInt(attr(el, "maxlength"), 10);
  if (ml > 0) div.max_length = ml;
  if (has(el, "disabled")) div.is_enabled = false;
  const cap = (attr(el, "autocapitalize") || "").toLowerCase();
  if (cap === "off" || cap === "none") div.autocapitalization = "none";
  else if (cap === "words") div.autocapitalization = "words";
  else if (cap === "sentences") div.autocapitalization = "sentences";
  else if (cap === "characters") div.autocapitalization = "all_characters";
  else if (type === "email" || type === "url" || type === "password") div.autocapitalization = "none";
  const ac = (attr(el, "autocomplete") || "").toLowerCase();
  if (!div.autocapitalization && /(^|\s)(name|given-name|family-name)$/.test(ac)) div.autocapitalization = "words";
  const name = labelText(el, C) || attr(el, "placeholder") || "";
  div.accessibility = { description: lit(name), type: "edit_text", mode: "default" };
  if (!name) delete div.accessibility.description;
  if (attr(el, "aria-hidden") === "true") div.accessibility.mode = "exclude";
  return div;
}

function selectDiv(el, st, pctx, C) {
  const options = [];
  const collect = (list) => {
    for (const n of list) {
      if (n.nodeType !== 1) continue;
      const tag = lname(n);
      if (tag === "option") {
        const text = (n.textContent || "").replace(/\s+/g, " ").trim();
        options.push({ value: has(n, "value") ? attr(n, "value") : text, text: lit(attr(n, "label") || text) });
      } else if (tag === "optgroup") collect(n.childNodes);
    }
  };
  collect(el.childNodes);
  if (!options.length) { C.rep("select without options", desc(el)); return []; }
  const { div, id } = fieldBase(el, st, pctx, C, "select", null);
  div.type = "select";
  div.extensions = [{ id: "pronto-middle" }];
  div.value_variable = "v_" + id;
  div.options = options;
  C.vars.push({ type: "string", name: "v_" + id, value: String(el.value === undefined || el.value === null ? options[0].value : el.value) });
  const name = labelText(el, C);
  div.accessibility = { type: "select", mode: "default" };
  if (name) div.accessibility.description = lit(name);
  if (has(el, "disabled")) div.is_enabled = false;
  return [div];
}

function checkDiv(el, st, pctx, C, type) {
  const radio = type === "radio";
  const checked = el.checked !== undefined ? !!el.checked : has(el, "checked");
  const b = outerBox(el, st, pctx, C, "image", { w: 20, h: 20 });
  const accent = (st.p["accent-color"] && st.p["accent-color"] !== "auto" && parseColor(st.p["accent-color"], colorOf(st), st.scope.dark)) || "#FF1A73E8";
  const id = C.reg(el);
  const div = Object.assign({}, b.fields);
  div.type = "container";
  div.id = id;
  div.width = { type: "fixed", value: 20 };
  div.height = { type: "fixed", value: 20 };
  delete div.paddings; // a browser's own control takes none, and here it would leave the mark no room
  div.border = { corner_radius: radio ? 10 : 4, stroke: { color: accent, width: 2 } };
  div.content_alignment_horizontal = "center";
  div.content_alignment_vertical = "center";
  div.orientation = "vertical";
  if (checked && !radio) {
    div.background = [{ type: "solid", color: accent }];
    div.items = [{ type: "text", text: "✓", font_size: 14, text_color: "#FFFFFFFF", font_weight: "bold" }];
  } else if (checked) {
    div.items = [{ type: "container", width: { type: "fixed", value: 10 }, height: { type: "fixed", value: 10 }, border: { corner_radius: 5 }, background: [{ type: "solid", color: accent }], items: [] }];
  } else div.items = [];
  const name = labelText(el, C);
  return [interact(div, el, C, "container", { type, checked, description: name })];
}

// ---------------------------------------------------------------- a place on the page

// Where the page asks to be scrolled to an element: the views it may be found at, its own or else the nearest around it
// (an element inside a line of text has none), and its scroll margins. An element that is not drawn, or lies over the
// page, has no place on it.
function placeOf(el, C) {
  const ids = [];
  for (let a = el; a; a = a.parentElement) {
    if (!drawn(a, C) || C.pinned.has(a)) return { ids: [] };
    if (C.seen.has(idOf(a))) ids.push(idOf(a));
  }
  const st = C.style(el);
  const margin = (side) => round(length(st.p["scroll-margin-" + side] || "0", { fs: st.fs, width: C.width, vh: C.vh }) || 0);
  return { ids, top: margin("top"), bottom: margin("bottom") };
}

// ---------------------------------------------------------------- the entry

/**
 * Compiles a document (HTML elements, computed against the sheets) to a DivKit card.
 * opts: {sheets: string[], width: dp, height?: dp, fonts?: Set<string>, scheme?: "light" | "dark"}.
 * `scrollTo` is an element the page asks to be scrolled to: `place` then says where it is (placeOf).
 * Scrolling pages also have a viewport for vh lengths and height media queries, not a fixed page height.
 */
export function compile(document, opts) {
  const width = opts.width || 411;
  const scheme = opts.scheme === "dark" ? "dark" : "light";
  const height = opts.height || undefined;
  const env = { width, height, scheme, fonts: opts.fonts };
  const rules = parse(opts.sheets || [], env);
  const styler = createStyler(rules, env);
  const html = document.documentElement, body = document.body;
  const fullscreen = !!html && html.getAttribute("data-display") === "fullscreen";
  const C = newState(document, { width, height, scheme, fullscreen }, styler, rules);
  const root = { type: "container", orientation: "vertical", width: { type: "match_parent" }, height: { type: "match_parent" }, items: [] };
  let layers = null;
  if (html && body) {
    const hs = C.style(html), bs = C.style(body);
    const hasHtmlBg = backgroundOf(html, hs, C).length > 0;
    const canvas = hasHtmlBg ? backgroundOf(html, hs, C) : backgroundOf(body, bs, C);
    root.background = canvas.length ? canvas : [{ type: "solid", color: hs.scope.dark ? "#FF121212" : "#FFFFFFFF" }];
    if (!hasHtmlBg) C.noBg = body;
    // the html element's own margin and padding surround the body
    const hp = hs.p, hl = { fs: hs.fs, basis: width, width, vh: height };
    const side = (s) => Math.max(0, (length(hp["margin-" + s] || "0", hl) || 0) + (length(hp["padding-" + s] || "0", hl) || 0));
    const pads = { top: side("top"), right: side("right"), bottom: side("bottom"), left: side("left") };
    const pd = {};
    for (const k of Object.keys(pads)) if (pads[k]) pd[k] = round(pads[k]);
    if (Object.keys(pd).length) root.paddings = pd;
    const avail = Math.max(0, width - pads.left - pads.right);
    let items = [];
    try { items = convert(body, { kind: "block", avail, ta: undefined }, C); } catch (e) { C.rep("compile error: " + (e && e.message), "body"); }
    for (const d of items) d.width = { type: "match_parent" };
    root.items = items;
    // by z-index, and in the page's order where that is the same
    C.overlays.sort((a, b) => (C.depth.get(a) || 0) - (C.depth.get(b) || 0));
    if (C.overlays.length && !C.fullscreen) {
      // the page scrolls, and its layers do not: the host draws them over it (Screen.kt)
      layers = { type: "container", orientation: "overlap", width: { type: "match_parent" }, height: { type: "match_parent" }, items: C.overlays };
    } else if (C.overlays.length) {
      // position: fixed layers lie over the screen, whole: the page keeps the html element's margin and padding in a view of its own
      const page = { type: "container", id: "page", orientation: "vertical", width: { type: "match_parent" }, height: { type: "match_parent" }, items };
      if (root.paddings) { page.paddings = root.paddings; delete root.paddings; }
      root.orientation = "overlap";
      root.items = [page, ...C.overlays];
    }
    checkProps(html, hs, C, null);
  }
  live = C.seen;
  const unsupported = [];
  const dedupe = new Set();
  for (const r of rules.reports.list.concat(C.reports)) {
    const k = r.what + "\u0001" + r.selector;
    if (!dedupe.has(k)) { dedupe.add(k); unsupported.push({ what: r.what, selector: r.selector }); }
  }
  return {
    card: { log_id: "screen", variables: C.vars, states: [{ state_id: 0, div: root }], pronto_canvas: root.background?.find((b) => b.type === "solid")?.color || (scheme === "dark" ? "#FF121212" : "#FFFFFFFF"), ...(C.sticky.length && { pronto_sticky: C.sticky }), ...(layers && { pronto_layers: { log_id: "layers", states: [{ state_id: 0, div: layers }] } }) },
    unsupported,
    place: opts.scrollTo ? placeOf(opts.scrollTo, C) : null,
  };
}
