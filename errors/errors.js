// pronto-errors' reporter: a host-DOM hatch on every screen that reports what the page throws to
// the operator's GlitchTip, in the Sentry protocol, with no SDK. Written by pronto-errors;
// regenerated, do not edit.
//
// It reports uncaught errors, unhandled rejections and a script, link or image that failed to load
// (an error event does not bubble, so the capture phase of the window sees it). Each is one Sentry
// envelope, POSTed to the page's own origin (config.prefix: the app's door routes it to GlitchTip,
// so connect-src stays 'self'). An event holds the error's type, message and stack frames (without
// their query or hash) with the debug IDs of the bundles they run through (their source maps are
// GlitchTip's, sent at release, never the page's), the page's origin alone (never its path, which can hold an id or an invite
// code) and the release; no user, no cookie (the request omits them), no breadcrumb and nothing a reader typed.
//
// A screen that fails to open, or passes the shell's 15-second limit, is one more. The shell restores the old screen,
// draws its banner and throws: inside the Navigation API's handler, where it ends in `navigateerror` with no error or
// rejection event (a click that supersedes it ends the first in an AbortError, which is no failure), or, in a browser with
// no Navigation API, as an unhandled rejection. Either way the record is the same and says only which screen (one of the
// page's own, `#pronto-assets`, else "unknown"), what kind of failure (timeout, missing, server, unanswered, other) and the
// release: none of the error's message, which carries file addresses, the page's path and a screen's data filters, and no
// stack.
//
// The page's path never leaves, by a rule and not by a list of spellings: a path on the page's own origin, in a message, a frame or an
// address, is sent only when it is known to be safe (a file of the release's list, a .js or .mjs file, or a path under a prefix the
// framework fetches data from: safePath), and is ":path" otherwise; the page's own query, hash and decoded path are masked first
// wherever a message holds them; another origin's address keeps its path and loses its query and hash. A frame's file is never
// resolved against the page. A failed image or link is named by the address its element writes (resolved only when absolute or
// "/"-rooted, a relative one as written, none with no src or href). A message is masked before it is cut to 1,000 characters.
// What remains: another spelling of a path that is not on this origin's absolute form (a relative "join/x", a path with no "/" before
// it) is not recognised; a regular expression written in a message (/a?b/) is left as it is; a safe file's own name and an address
// on another origin are sent; text past 5,000 characters is dropped before masking. A failed prefetch still leaves its own LoadError
// until PRONTO-5224, so a screen can have two records. A message or frame that now reads differently, and an error with no frames
// (grouped by its message alone), may open a new issue once after this version.
//
// With a flag configured it reports only when config.flag answers true, asked over OFREP on the
// page's own origin, as every other flag is. What is thrown before the flag answers is held, then
// sent or dropped. At most one report of each message, and twenty events a page load.

import config from "./config.js";

const MAX_EVENTS = 20;
const MAX_FRAMES = 50;
const MAX_TEXT = 1000;
const seen = new Set();
let taken = 0;
let held = [];
// pending until the flag and the release are known, then on or off for good.
let state = "pending";
let release = "unknown";
let started = false;

const hex = (bytes) => [...crypto.getRandomValues(new Uint8Array(bytes))].map((b) => b.toString(16).padStart(2, "0")).join("");
const text = (value) => String(value ?? "").slice(0, MAX_TEXT);
// What names one person, game or table in an address: a UUID, a number, a hex id, a token of six or more characters with a
// digit or a % in it, or a run of twenty (a nanoid with no digit), once its ";params" and its ".ext" are set aside. A segment
// that is one is ":id", so /player/<id> and an avatar's file reach the operator without the id. Words are kept.
const ID_CORE = /^(?:[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}|\d+|[0-9a-f]{8,}|(?=[^/]*[\d%])[A-Za-z0-9_%.-]{6,}|[A-Za-z0-9_-]{20,})$/i;
const scrub = (segment) => {
	// A bundle's content hash identifies its source map, not a player.
	if (/^_immutable-[0-9a-f]{64}-/.test(segment)) return segment;
	return ID_CORE.test(segment.split(";")[0].replace(/\.[a-z0-9]{1,5}$/i, "")) ? ":id" : segment;
};
export const route = (pathname) => String(pathname).split("/").map(scrub).join("/");
// What of an address a report may carry. The page's own origin is the one whose paths can hold an id or an invite code, so a path on it
// is sent only when it is known to be safe: a file of the release's own list (`#pronto-assets`), a .js or .mjs file, or a path under a
// prefix the framework itself fetches data from, each taken from its code:
//   /electric/  the sync plane's shapes (omnishell data-sync.js: `/electric/v1/shape`, `/electric/v1/live`)
//   /auth/      the auth service (omnishell shell.js `${cfg.auth.service}/...`; identity/host.cue: service "/auth")
//   /ofrep/     the flag lookups (this file's askFlag; the flags plugin's OFREP route)
// and this reporter's own prefix (config.prefix). Another origin's address keeps its path, and loses its query and hash.
const SAFE_PREFIXES = ["/electric/", "/auth/", "/ofrep/"];
const safePath = (path) => {
	if (/\.m?js$/i.test(path) || SAFE_PREFIXES.some((prefix) => path.startsWith(prefix)) || path.startsWith(`${config.prefix}/`)) return true;
	const { files } = releaseList();
	return own(files, path) || Object.values(files).includes(path);
};

// A UUID inside a message (an error that names a game) is ":id" too, so one issue is not made for each. Not for a debug ID, a UUID GlitchTip needs.
const UUID = /[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/gi;
const MAX_INPUT = 5000;
// Where an address may start in a message, and what it may hold: no space or bracket; a quote only inside it ("O'Brien"), so a quoted
// address does not take its closing quote.
const START = "(^|[\\s\"'`(\\[{<=,;])";
const CHARS = "(?:[^\\s\"'`<>)\\]}]|'(?=[\\w%~.-]))*";
const TRAILING = /[:;,.!?']+$/;
const ABSOLUTE = new RegExp(`${START}(https?://${CHARS})`, "gi");
const PATH = new RegExp(`${START}(/(?!/)${CHARS})`, "g");
const RELATIVE_QUERY = new RegExp(`${START}([\\w.~%/-]+)\\?[\\w.~%-]+=${CHARS}`, "g");
const escaped = (text) => text.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
// An address with its trailing punctuation set aside: [address, punctuation].
const split = (token) => {
	const tail = TRAILING.exec(token)?.[0] ?? "";
	return [token.slice(0, token.length - tail.length), tail];
};
// The path of an address on this page's origin, as it may be sent.
const ownAddress = (path) => (path === "" || path === "/" ? path : safePath(path) ? path : ":path");
// A regular expression written in a message (/a?b/) is not an address: it keeps its words, so two such errors stay two.
const regexLiteral = (word) => /^\/(?:[^/\\]|\\.)+\/[a-z]*$/.test(word) && /[?*+()[\]|^$\\]/.test(word.slice(1, word.lastIndexOf("/")));
const words = (value) => {
	let message = String(value ?? "").slice(0, MAX_INPUT);
	const here = globalThis.location;
	if (here) {
		// What the page's own address spells, as it stands in a message: its query and its hash, and its path decoded (a space, "é"), which no
		// token of an address can hold whole. Its path as written is any other own path below.
		const decoded = (() => { try { return decodeURIComponent(here.pathname); } catch { return here.pathname; } })();
		const spelled = [[here.search, ":query"], [here.hash, ":hash"]];
		if (decoded !== here.pathname) spelled.push([here.origin + decoded, here.origin + "/:path"], [decoded, ":path"]);
		for (const [needle, label] of spelled) {
			if (needle.length > 1) message = message.split(needle).join(label);
		}
		message = message.replace(ABSOLUTE, (_, start, token) => {
			const [address, tail] = split(token);
			const [, origin, path] = /^(https?:\/\/[^/?#]*)([^?#]*)/i.exec(address);
			return start + origin + (origin.toLowerCase() === here.origin.toLowerCase() ? (path === "" || path === "/" ? path : safePath(path) ? path : "/:path") : path) + tail;
		});
		if (here.host) {
			message = message.replace(new RegExp(`${START}(${escaped(here.host)})(/${CHARS})`, "gi"), (_, start, host, token) => {
				const [address, tail] = split(token);
				return start + host + (safePath(address.split(/[?#]/)[0]) ? address.split(/[?#]/)[0] : "/:path") + tail;
			});
		}
	}
	message = message.replace(PATH, (whole, start, token, offset, all) => {
		if (regexLiteral(all.slice(offset + start.length).split(/\s/, 1)[0])) return whole;
		const [address, tail] = split(token);
		return start + ownAddress(address.split(/[?#]/)[0]) + tail;
	});
	return message.replace(RELATIVE_QUERY, "$1$2").replace(UUID, ":id").slice(0, MAX_TEXT);
};

// An address without its query or hash, where a token or an ad's parameters may be, and without an id in its path (a file's, a frame's).
const bare = (address) => {
	try {
		const url = new URL(address, location.href);
		return url.origin === "null" ? route(text(address).split(/[?#]/)[0]) : url.origin + route(url.pathname);
	} catch {
		return route(text(address).split(/[?#]/)[0]);
	}
};

// The frames of an Error's stack, Chrome's ("    at fn (file:1:2)", "    at file:1:2") or Firefox's
// and Safari's ("fn@file:1:2"), the oldest call first as Sentry reads them.
const CHROME = /^\s*at (?:async )?(?:(.+?) \()?(.+?):(\d+):(\d+)\)?\s*$/;
const GECKO = /^\s*(.*?)@(.+?):(\d+):(\d+)\s*$/;
// A frame's file as written, never resolved against the page: on this origin a path stays only if it is safe (a script or a file of the
// release), else the origin alone (the page's own address, whatever page the visitor is on by then); another origin's script keeps its
// path, with no extension too (https://js.stripe.com/v3/); a relative name stays as written.
const frameAddress = (address) => {
	const written = String(address ?? "");
	const absolute = /^https?:\/\/[^/?#]*/i.exec(written);
	if (absolute === null && !written.startsWith("/")) return route(written.split(/[?#]/)[0].slice(0, MAX_TEXT));
	const origin = absolute === null ? globalThis.location?.origin ?? "" : absolute[0];
	const path = written.slice(absolute === null ? 0 : origin.length).split(/[?#]/)[0];
	const ours = globalThis.location !== undefined && origin.toLowerCase() === location.origin.toLowerCase();
	return origin + (ours && !safePath(path) ? "" : route(path));
};
export const frames = (stack) => {
	const out = [];
	for (const line of String(stack ?? "").split("\n")) {
		const m = CHROME.exec(line) ?? GECKO.exec(line);
		if (m) {
			const file = frameAddress(m[2]);
			out.push({ function: m[1] || "?", filename: file, abs_path: file, lineno: Number(m[3]), colno: Number(m[4]) });
		}
	}
	return out.reverse().slice(-MAX_FRAMES);
};

// The debug IDs of the bundles a stack runs through, as GlitchTip finds their source maps: each
// bundle built with one (errors/sourcemaps.ts inject) set globalThis._sentryDebugIds[its own stack] =
// its ID as it loaded, so the newest frame of that stack names the file it was loaded from.
export const debugImages = (stacktrace, ids = globalThis._sentryDebugIds) => {
	const used = new Set(stacktrace.map((f) => f.abs_path));
	const images = [];
	for (const [stack, id] of Object.entries(ids ?? {})) {
		const last = frames(stack);
		const file = last[last.length - 1]?.abs_path; // not .at(-1): missing before Chrome 92 and Safari 15.4
		if (file && used.has(file)) images.push({ type: "sourcemap", code_file: file, debug_id: text(id) });
	}
	return images;
};

const send = (event) => {
	const body = [JSON.stringify({ event_id: event.event_id, sent_at: new Date().toISOString() }), JSON.stringify({ type: "event" }), JSON.stringify(event)].join("\n");
	fetch(`${config.prefix}/api/${config.project}/envelope/?sentry_key=${config.key}&sentry_version=7`, {
		method: "POST",
		body,
		keepalive: true,
		credentials: "omit",
		headers: { "content-type": "text/plain;charset=UTF-8" },
	}).catch(() => {});
};

const event = (type, value, stacktrace) => ({
	event_id: hex(16),
	timestamp: Date.now() / 1000,
	platform: "javascript",
	level: "error",
	release,
	environment: "production",
	exception: { values: [{ type, value, stacktrace: { frames: stacktrace } }] },
	debug_meta: { images: debugImages(stacktrace) },
	request: { url: location.origin },
	sdk: { name: "pronto-errors", version: "1" },
});

const report = (type, value, stacktrace) => {
	if (state === "off" || taken >= MAX_EVENTS) return;
	const key = `${type}: ${value}`;
	if (seen.has(key)) return;
	seen.add(key);
	taken++;
	const e = event(type, value, stacktrace);
	if (state === "pending") held.push(e);
	else send(e);
};

const settle = (next) => {
	state = next;
	if (next === "on") for (const e of held) send({ ...e, release });
	held = [];
};

// The release's own list of files and screens, as the entry writes it (`#pronto-assets`: its address map, and its screens by name).
const releaseList = () => {
	try {
		const list = JSON.parse(document.getElementById("pronto-assets")?.textContent ?? "");
		return { files: list.imports && typeof list.imports === "object" ? list.imports : {}, screens: list.screens && typeof list.screens === "object" ? list.screens : {} };
	} catch {
		return { files: {}, screens: {} };
	}
};
const own = (object, key) => Object.prototype.hasOwnProperty.call(object, key);
// The address a file's failure names: an AssetMissing carries it, an Unanswered says it first in its message (screen.js fetchText).
// Read only to look it up in the release's list, never sent.
const addressOf = (error) => {
	const address = typeof error?.url === "string" ? error.url : /^(?:nothing answered |\d{3} fetching )(\S+?)(?=: |$)/.exec(String(error?.message ?? ""))?.[1];
	try {
		return address === undefined ? undefined : new URL(address, location.href).pathname;
	} catch {
		return undefined;
	}
};
// The screen a failure names, only when it is one of the page's own.
const screenOf = (error) => {
	const { screens } = releaseList();
	let name = error?.details?.screen;
	if (typeof name !== "string") {
		const file = /\/screens\/([^/]+)\.[a-z0-9]{1,5}$/i.exec(addressOf(error) ?? "")?.[1];
		name = file?.replace(/^_immutable-[0-9a-f]{64}-/, "");
	}
	return typeof name === "string" && own(screens, name) ? name : "unknown";
};
const kindOf = (error) => {
	const message = String(error?.message ?? "");
	if (typeof error?.details?.phase === "string") return "timeout";
	if (error?.name === "AssetMissing") return "missing";
	if (/^5\d\d fetching /.test(message)) return "server";
	if (/^nothing answered /.test(message)) return "unanswered";
	return "other";
};
// Whether an error that reached the page's error or rejection events is the shell failing to open a screen: its 15-second limit,
// or a file of the release that is missing, unanswered or failed by the server. A data request throws the same classes (and so the
// same words), but its address is not one of the release's files, so it stays an error of its own.
const failedOpen = (error) => {
	if (!(error instanceof Error)) return false;
	if (typeof error.details?.phase === "string" && typeof error.details.screen === "string") return true;
	if (error.name !== "AssetMissing" && !/^(?:nothing answered |\d{3} fetching )/.test(String(error.message))) return false;
	const path = addressOf(error);
	const { files } = releaseList();
	return path !== undefined && (own(files, path) || Object.values(files).includes(path));
};
const reportOpen = (error) => report("ScreenError", `${screenOf(error)}: ${kindOf(error)}`, []);

const failed = new Set(["script", "link", "img"]);
const onError = (e) => {
	const target = e.target;
	if (target && target !== globalThis && failed.has(target.localName)) {
		// The address as the element writes it: resolved only when it is absolute or starts with "/", else kept as written without its query;
		// none when it has no src or href (an img with a srcset alone).
		const written = target.getAttribute?.(target.localName === "link" ? "href" : "src") ?? "";
		const address = written === "" ? "" : /^https?:\/\//i.test(written) || written.startsWith("/") ? bare(written) : route(text(written).split(/[?#]/)[0]);
		report("LoadError", `Failed to load ${target.localName}${address === "" ? "" : ` ${address}`}`, []);
		return;
	}
	const error = e.error;
	if (failedOpen(error)) reportOpen(error);
	else if (error instanceof Error) report(words(error.name || "Error"), words(error.message), frames(error.stack));
	else report("Error", words(e.message), e.filename ? [{ function: "?", filename: frameAddress(e.filename), abs_path: frameAddress(e.filename), lineno: e.lineno, colno: e.colno }] : []);
};
const onRejection = (e) => {
	const reason = e.reason;
	if (failedOpen(reason)) reportOpen(reason);
	else if (reason instanceof Error) report(words(reason.name || "Error"), words(reason.message), frames(reason.stack));
	else report("UnhandledRejection", words(reason), []);
};

// A navigation that ended in failure. One a later click cancelled (AbortError) is the visitor's, not a failure.
const onNavigateError = (e) => {
	if (e.error?.name !== "AbortError") reportOpen(e.error);
};

// The release this page runs: its entry's address map (`#pronto-assets`) names every file the page
// loads by its content address, so a digest of it changes with the release and with nothing else.
const releaseOf = async () => {
	try {
		const map = document.getElementById("pronto-assets")?.textContent;
		if (!map) return "unknown";
		const digest = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(map));
		return [...new Uint8Array(digest).slice(0, 6)].map((b) => b.toString(16).padStart(2, "0")).join("");
	} catch {
		return "unknown";
	}
};

// Asks a flag; a lookup that cannot be read (a network failure, an HTTP error, invalid JSON) throws.
const askFlag = async (flag) => {
	const res = await fetch(`/ofrep/v1/evaluate/flags/${flag}`, {
		method: "POST",
		headers: { "content-type": "application/json" },
		body: JSON.stringify({ context: {} }),
	});
	// A flag the door does not know is off, as the harness reads it; any other HTTP error is a lookup that failed.
	if (res.status === 404 && (await res.json().catch(() => null))?.errorCode === "FLAG_NOT_FOUND") return false;
	if (!res.ok) throw new Error(`flag ${flag}: HTTP ${res.status}`);
	return (await res.json())?.value === true;
};

const flagOn = async (flag) => {
	if (!flag) return false;
	try {
		return await askFlag(flag);
	} catch {
		return false;
	}
};

// The detail flag's state: "on", "off" (the flag says no, or none is named) or "failed" (it could not be read).
// A failed lookup keeps the detail off, and is told apart from an off flag.
const detailState = async (flag) => {
	if (!flag) return "off";
	try {
		return (await askFlag(flag)) ? "on" : "off";
	} catch (error) {
		// Apart from GlitchTip's initialization: the failure is the console's own, never one of its reports.
		console.error("pronto-errors: the detail flag could not be read, error detail stays off", error);
		return "failed";
	}
};

// A host-DOM hatch is mounted on each screen and must answer with its cleanup. The reporter is the
// page's, not the screen's: it starts once and stays, so there is nothing to undo.
const nothing = () => {};

export default function mount() {
	if (started || !config.project || !config.key) return nothing;
	started = true;
	addEventListener("error", onError, true);
	addEventListener("unhandledrejection", onRejection);
	globalThis.navigation?.addEventListener("navigateerror", onNavigateError);
	// The journeys reporter sends an error's detail only while this flag (config.detailFlag, its own and
	// off where the app is released until it is turned on) answers true; pending, off or unnamed, the name
	// alone. It is asked on its own: a lookup that stalls never holds GlitchTip's reports.
	detailState(config.detailFlag).then((state) => {
		globalThis.__prontoErrorDetail = state === "on";
		// Whether the detail is on is the page's to show too, apart from `data-errors` (GlitchTip's own): a
		// check that throws to see the detail waits for it, never a sleep. Unnamed, it settles "off" at once;
		// a lookup that failed settles "failed", the detail off as it is when off.
		document.documentElement.dataset.errorDetail = state;
	});
	flagOn(config.objectDetailFlag).then((detail) => {
		globalThis.__prontoObjectErrorDetail = detail;
	});
	Promise.all([config.flag === "" || flagOn(config.flag), releaseOf()]).then(([on, id]) => {
		release = id;
		settle(on ? "on" : "off");
		// Whether it reports is the page's to show: a check waits for it before it throws.
		document.documentElement.dataset.errors = on ? "on" : "off";
	});
	return nothing;
}
