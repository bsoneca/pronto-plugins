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
// A path on the page's own host can hold an id or an invite code, so wherever an address stands (a message, a frame, a failed load) it is
// sent only when safe: exactly a file of the release's list (`#pronto-assets`), or letters, digits and "._~/@+-" with no "..", ending
// .js or .mjs or under a path the framework's data uses (SAFE_PREFIXES); else ":path". The page's own query, hash and decoded path are
// masked first; "?key=" is cut wherever it stands; a message is masked, then cut to 1,000 characters. Another host's address keeps its
// path in a message and in a script, but an image of another host is its origin alone. data: and blob: are their scheme alone.
// Limits: "join/x" with no slash before it; text after a space, quote or bracket inside a path; any path under a safe prefix or ending
// in .js; another host's path in a message. A failed prefetch still leaves its own LoadError until PRONTO-5224, so a screen can have two
// records. A message or frame that now reads differently, and an error with no frames, may open a new issue once after this version.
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
const text = (value) => toText(value).slice(0, MAX_TEXT);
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
// What of an address a report may carry. A path on the page's own host can hold an id or an invite code, so it is sent only when it is
// safe (safePath) and is ":path" otherwise. Another host's address keeps its path in a message and in a script's frame or link.
const SAFE_PREFIXES = ["/electric/", "/auth/", "/ofrep/"]; // the framework's own data paths: sync shapes, the auth service, flag lookups
const own = (object, key) => Object.prototype.hasOwnProperty.call(object, key);
const toText = (value) => {
	try {
		return String(value ?? "");
	} catch {
		return "[unprintable]";
	}
};
// The release's own list (`#pronto-assets`): every file by its logical and its addressed path, and its screens by name. Parsed again only
// when the page's list changes.
let listed = { source: undefined, value: { files: new Set(), screens: {} } };
const releaseList = () => {
	let source = "";
	try {
		source = document.getElementById("pronto-assets")?.textContent ?? "";
	} catch { /* no document */ }
	if (listed.source !== source) {
		const value = { files: new Set(), screens: {} };
		try {
			const parsed = JSON.parse(source);
			if (parsed.imports && typeof parsed.imports === "object") {
				for (const [logical, addressed] of Object.entries(parsed.imports)) value.files.add(logical).add(String(addressed));
			}
			if (parsed.screens && typeof parsed.screens === "object") value.screens = parsed.screens;
		} catch { /* a page with no list */ }
		listed = { source, value };
	}
	return listed.value;
};
// Safe: exactly a file of the release's list; else a path of letters, digits and "._~/@+-" with no "..", that is a .js or .mjs file or is
// under a prefix of the framework's data (SAFE_PREFIXES, this reporter's own).
const safePath = (path, { files } = releaseList()) => {
	if (files.has(path)) return true;
	if (path.includes("..") || !/^[A-Za-z0-9._~/@+-]+$/.test(path)) return false;
	return /\.m?js$/i.test(path) || SAFE_PREFIXES.some((prefix) => path.startsWith(prefix)) || path.startsWith(`${config.prefix}/`);
};
// A path (no query, no hash) as it may be sent: itself when safe, else `unsafe`. A trailing ":line:column" and punctuation are not asked about.
const ownPath = (path, unsafe, list) => {
	if (path === "" || path === "/") return path;
	const core = path.replace(/[:;.!?]+$/, "");
	return safePath(core.replace(/(:\d+){1,2}$/, ""), list) ? path : unsafe + path.slice(core.length);
};
const hostOf = (authority) => authority.replace(/^.*@/, "").replace(/:\d*$/, "").toLowerCase();
const ownHost = () => hostOf(toText(globalThis.location?.host));
const ADDRESS_END = "\\s\"'`“”‘’()[\\]{}<>,;|";
const ENDS = new RegExp(`[${ADDRESS_END}]`);
const PERCENT_SLASH = new RegExp(`[^${ADDRESS_END}]*%2[Ff][^${ADDRESS_END}]*`, "g");
const QUERY = new RegExp(`\\?[\\w.~%-]*=[^${ADDRESS_END}]*`, "g");
// A UUID inside a message (an error that names a game) is ":id" too, so one issue is not made for each. Not for a debug ID, a UUID GlitchTip needs.
const UUID = /[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/gi;
const MAX_INPUT = 5000;
// The page's own query, hash and decoded path become `label` where no letter, digit, "_", "%" or "-" follows ("#1" is not "#130").
const replaceWhole = (message, needle, label) => {
	if (needle.length < 2) return message;
	let out = "";
	let from = 0;
	for (let at = message.indexOf(needle); at !== -1; at = message.indexOf(needle, from)) {
		const next = message[at + needle.length] ?? "";
		out += message.slice(from, at) + (/[A-Za-z0-9_%-]/.test(next) ? needle : label);
		from = at + needle.length;
	}
	return out + message.slice(from);
};
// The text of a message with no address of the page's in it. Any "/" that has a non-space after it and no letter, digit or "<" before it
// starts a path (an address with a scheme or starting "//" has a host: ours, when its host is ours whatever its scheme, user, port or case),
// which ends at a space, quote, bracket, "<", ">", "," ";" or "|", so each address of a list is judged alone. "and/or", "1 / 2", "</div>"
// stay. A token holding %2F is ":path". "?key=" is cut wherever it stands. Masked first, cut to 1,000 characters last.
const words = (value) => {
	let message = toText(value).slice(0, MAX_INPUT).replace(/\\\//g, "/");
	const here = globalThis.location;
	if (here) {
		let decoded = toText(here.pathname);
		try {
			decoded = decodeURIComponent(decoded);
		} catch { /* a path that is not valid UTF-8 as written */ }
		message = replaceWhole(replaceWhole(message, toText(here.search), ":query"), toText(here.hash), ":hash");
		if (decoded !== here.pathname) message = replaceWhole(message, decoded, ":path");
	}
	if (/%2f/i.test(message)) message = message.replace(PERCENT_SLASH, ":path");
	const list = releaseList();
	const mine = ownHost();
	// Our host written with no scheme (app.test/join/x) is read as an address with a host.
	if (mine !== "") message = message.replace(new RegExp(`(^|[^A-Za-z0-9.@/-])(${mine.replace(/[.*+?^${}()|[\]\\]/g, "\\$&")})(?=/)`, "gi"), "$1//$2");
	let out = "";
	for (let i = 0; i < message.length;) {
		const next = message[i + 1] ?? "";
		if (message[i] !== "/" || next === "" || /\s/.test(next) || /[A-Za-z0-9<]/.test(message[i - 1] ?? "")) {
			out += message[i++];
			continue;
		}
		let end = i;
		while (end < message.length && !ENDS.test(message[end])) end++;
		const token = message.slice(i, end);
		i = end;
		// A query or hash cut off leaves the ":" or "." that closed the address.
		const closing = /[?#]/.test(token) ? /[:.!]$/.exec(token)?.[0] ?? "" : "";
		if (token.startsWith("//")) {
			const rest = token.slice(2);
			const cut = rest.search(/[/?#]/);
			const authority = cut === -1 ? rest : rest.slice(0, cut);
			const path = (cut === -1 ? "" : rest.slice(cut)).split(/[?#]/, 1)[0];
			if (hostOf(authority) === mine && mine !== "") {
				out += "//" + authority.replace(/^.*@/, "") + ownPath(path, "/:path", list) + closing;
				continue;
			}
			if (/[.:[]/.test(authority) || authority === "localhost") {
				out += "//" + authority.replace(/^.*@/, "") + path + closing;
				continue;
			}
		}
		out += ownPath(token.split(/[?#]/, 1)[0], ":path", list) + closing;
	}
	return out.replace(QUERY, "").replace(UUID, ":id").slice(0, MAX_TEXT);
};

// The frames of an Error's stack, Chrome's ("    at fn (file:1:2)", "    at file:1:2") or Firefox's
// and Safari's ("fn@file:1:2"), the oldest call first as Sentry reads them.
const CHROME = /^\s*at (?:async )?(?:(.+?) \()?(.+?):(\d+):(\d+)\)?\s*$/;
const GECKO = /^\s*(.*?)@(.+?):(\d+):(\d+)\s*$/;
const AUTHORITY = /^(?:([A-Za-z][A-Za-z0-9+.-]*):)?\/\/([^/?#]*)/;
// A file as written, never resolved against the page. data:, blob: and javascript: are their scheme alone, an "eval at …" file is "<eval>".
// On our host (any scheme, port or case) the path is sent only when safe, else nothing but the origin. Another host keeps its scheme, host
// and path (a script with none, https://js.stripe.com/v3/, too); a relative name stays as written.
const frameAddress = (address) => {
	const written = toText(address);
	if (written.includes("eval at ")) return "<eval>";
	const scheme = /^([A-Za-z][A-Za-z0-9+.-]*):/.exec(written)?.[1]?.toLowerCase();
	if (scheme === "blob" || scheme === "data" || scheme === "javascript") return `${scheme}:`;
	const authority = AUTHORITY.exec(written);
	if (authority === null && !written.startsWith("/")) return route(written.split(/[?#]/)[0].slice(0, MAX_TEXT));
	const path = written.slice(authority === null ? 0 : authority[0].length).split(/[?#]/, 1)[0];
	if (authority === null || (hostOf(authority[2]) === ownHost() && ownHost() !== "")) {
		const origin = globalThis.location?.origin ?? "";
		return origin + (safePath(path) ? route(path) : "");
	}
	return `${authority[1] ? `${authority[1]}:` : ""}//${authority[2].replace(/^.*@/, "")}${route(path)}`;
};
export const frames = (stack) => {
	const out = [];
	for (const line of toText(stack).split("\n")) {
		const m = CHROME.exec(line) ?? GECKO.exec(line);
		if (m) {
			const file = frameAddress(m[2]);
			out.push({ function: words(m[1] || "?"), filename: file, abs_path: file, lineno: Number(m[3]), colno: Number(m[4]) });
		}
	}
	return out.reverse().slice(-MAX_FRAMES);
};
// What a failed script, link or image names: the address its element writes, never resolved against the page. data: and blob: are their
// scheme alone. On our host, or relative, only a safe path is sent, else ":path". On another host an image is its origin alone; a script or
// link keeps its path. None when it has no src or href (an image with a srcset alone).
const loadAddress = (target) => {
	let written = "";
	try {
		written = toText(target.getAttribute?.(target.localName === "link" ? "href" : "src"));
	} catch { /* an element that cannot be read */ }
	if (written === "") return "";
	const scheme = /^([A-Za-z][A-Za-z0-9+.-]*):/.exec(written)?.[1]?.toLowerCase();
	if (scheme === "blob" || scheme === "data" || scheme === "javascript") return `${scheme}:`;
	const authority = AUTHORITY.exec(written);
	const path = written.slice(authority === null ? 0 : authority[0].length).split(/[?#]/, 1)[0];
	if (authority !== null && (hostOf(authority[2]) !== ownHost() || ownHost() === "")) {
		const origin = `${authority[1] ? `${authority[1]}:` : ""}//${authority[2].replace(/^.*@/, "")}`;
		return target.localName === "img" ? origin : origin + route(path);
	}
	const sent = ownPath(path, ":path");
	return sent.startsWith(":path") || (authority === null && !written.startsWith("/")) ? sent : (globalThis.location?.origin ?? "") + sent;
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

// The address a file's failure names: an AssetMissing carries it, an Unanswered says it first in its message (screen.js fetchText).
// Read only to look it up in the release's list, never sent.
const addressOf = (error) => {
	const address = typeof error?.url === "string" ? error.url : /^(?:nothing answered |\d{3} fetching )(\S+?)(?=: |$)/.exec(messageOf(error))?.[1];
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
const messageOf = (error) => {
	try {
		return String(error?.message ?? "");
	} catch {
		return "";
	}
};
// The shell's own limit: its words first, and the details it attaches (shell.js timedOut).
const isTimeout = (error) => typeof error?.details?.phase === "string" && typeof error.details.screen === "string" && messageOf(error).startsWith("screen navigation timed out");
const kindOf = (error) => {
	const message = messageOf(error);
	if (isTimeout(error)) return "timeout";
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
	if (isTimeout(error)) return true;
	if (error.name !== "AssetMissing" && !/^(?:nothing answered |\d{3} fetching )/.test(messageOf(error))) return false;
	const path = addressOf(error);
	return path !== undefined && releaseList().files.has(path);
};
const reportOpen = (error) => report("ScreenError", `${screenOf(error)}: ${kindOf(error)}`, []);

const failed = new Set(["script", "link", "img"]);
// A handler never throws, and does nothing once the twenty events are used or the reporter is off.
const guarded = (handle) => (e) => {
	if (state === "off" || taken >= MAX_EVENTS) return;
	try {
		handle(e);
	} catch { /* a report is never worth an error of its own */ }
};
const onError = guarded((e) => {
	const target = e.target;
	if (target && target !== globalThis && failed.has(target.localName)) {
		const address = loadAddress(target);
		report("LoadError", `Failed to load ${target.localName}${address === "" ? "" : ` ${address}`}`, []);
		return;
	}
	const error = e.error;
	if (failedOpen(error)) reportOpen(error);
	else if (error instanceof Error) report(words(error.name || "Error"), words(error.message), frames(error.stack));
	else report("Error", words(e.message), e.filename ? [{ function: "?", filename: frameAddress(e.filename), abs_path: frameAddress(e.filename), lineno: e.lineno, colno: e.colno }] : []);
});
const onRejection = guarded((e) => {
	const reason = e.reason;
	if (failedOpen(reason)) reportOpen(reason);
	else if (reason instanceof Error) report(words(reason.name || "Error"), words(reason.message), frames(reason.stack));
	else report("UnhandledRejection", words(reason), []);
});

// A navigation that ended in failure. One a later click cancelled (AbortError) is the visitor's, not a failure.
const onNavigateError = guarded((e) => {
	if (e.error?.name !== "AbortError") reportOpen(e.error);
});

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
