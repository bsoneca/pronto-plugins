// The journeys reporter's error handling, run as a page runs it: telemetry.js is loaded with a page's
// globals stubbed, an error is thrown at its listeners and what leaves in the beacon is read back.
// `deno run --no-config --allow-read --allow-write --allow-env journeys/reporter_check.js <scrub cases json>` (journeys/reporter_test.nu).

const source = await Deno.readTextFile(new URL("./telemetry.js", import.meta.url));
const dir = await Deno.makeTempDir();
const file = `${dir}/telemetry.mjs`;
await Deno.writeTextFile(file, source);

const listeners = {};
const documentListeners = {};
const beacons = [];
let userAgent = "Mozilla/5.0";
Object.defineProperty(globalThis, "navigator", {
	configurable: true,
	value: { get userAgent() { return userAgent; }, sendBeacon: (_url, body) => { beacons.push(...JSON.parse(body)); return true; } },
});
globalThis.sessionStorage = { getItem: () => null, setItem() {}, removeItem() {} };
globalThis.addEventListener = (type, fn) => { listeners[type] = fn; };
globalThis.document = { visibilityState: "hidden", addEventListener: (type, fn) => { documentListeners[type] = fn; } };
// Each case is a page of its own: the reporter reports a few errors a page, so it is loaded afresh.
let pages = 0;
const load = async () => {
	delete globalThis.__prontoJourneys;
	await import(`${file}?page=${pages++}`);
};

let failed = 0;
const check = (what, ok) => {
	console.log(`${ok ? "ok" : "FAIL"}  ${what}`);
	if (!ok) failed++;
};

// An error thrown at the page's listener, as the browser would raise it, and the one error event it sends.
const thrown = async (error, { detail, rejection = false, objectDetail }) => {
	await load();
	globalThis.__prontoErrorDetail = detail;
	globalThis.__prontoObjectErrorDetail = objectDetail;
	beacons.length = 0;
	if (rejection) listeners.unhandledrejection({ reason: error });
	else listeners.error({ error, message: error instanceof Error ? error.message : "Uncaught [object Object]" });
	documentListeners.visibilitychange();
	return beacons.find((e) => e.type === "error");
};
const withStack = (message, frames, name = "Error") => {
	const error = new Error(message);
	error.name = name;
	error.stack = `${name}: ${message}\n${frames.map((f) => `    at ${f}`).join("\n")}`;
	return error;
};

// Off: the name alone, and nothing else, whatever the page threw.
const off = await thrown(withStack("secret ana@example.com", ["f (https://x.example/a.js:3:4)"]), { detail: false });
check("off, an error is its type, kind and name alone", JSON.stringify(Object.keys(off).sort()) === JSON.stringify(["kind", "name", "session", "t", "type"]));

const fault = { message: "failed for user@example.com", stack: "at save (https://x.example/app.js?key=private:7:8)", data: "private" };
const expanded = { detail: true, objectDetail: true, rejection: true };
check("object detail never promotes a bare number to a message", (await thrown(123456, expanded)).message === "");
const pending = await thrown(fault, { detail: true, rejection: true });
check("until object detail is on, a rejection keeps the old empty detail", pending.message === "" && pending.frame === "" && pending.stack === "");
const disabled = await thrown(fault, { detail: true, objectDetail: false });
check("object detail off keeps the browser fallback", disabled.message === "Uncaught [object Object]" && disabled.stack === "");
for (const objectDetail of ["true", 1]) {
	const event = await thrown(fault, { ...expanded, objectDetail });
	check(`a ${typeof objectDetail} cannot enable object detail`, event.message === "" && event.stack === "");
}
for (const rejection of [false, true]) {
	const event = await thrown(fault, { ...expanded, rejection });
	check(`${event.kind}: an object keeps its redacted message and script frame`, event.message === "failed for <email>" && event.frame === "save (/app.js:7:8)" && event.stack === event.frame && !JSON.stringify(event).includes("private"));
}
const hidden = await thrown(fault, { ...expanded, detail: false });
check("off, a rejected object sends no detail", hidden.name === "object" && !("message" in hidden) && !("stack" in hidden));
const summary = await thrown({ code: "123456", error: "private", reason: 123456, status: 503, data: "private" }, expanded);
// A random session id or timestamp can coincidentally contain the six digits.
const payload = () => JSON.stringify(beacons, (key, value) => key === "session" || key === "t" ? undefined : value);
check("only diagnostic field names and HTTP status leave the page", summary.message === '{"error":true,"reason":true,"code":true,"status":503}' && !/123456|private/.test(payload()));
const code = await thrown({ message: "code 123456" }, expanded);
check("a short code in an object message stays private", code.message === "code <number>" && !payload().includes("123456"));
const numeric = await thrown(Object.assign(Object.create({ message: "code 1234" }), {
	stack: "at 123456 (/app/987654.js:654321:1)\nload@/app/%31%32%33%34.js:123:4567",
}), expanded);
check("inherited messages and object frames hide four digits or more", numeric.message === "code <number>" && numeric.frame === "<number> (/app/<number>.js:<number>:1)" && numeric.stack.endsWith("load@/app/<number>.js:123:<number>") && !/\d{4}/.test(payload()));
for (const status of ["private", 123456, 200.5]) {
	const invalid = await thrown({ status }, expanded);
	check(`status ${status} contributes only its field name`, invalid.message === '{"status":true}');
}
const long = await thrown({ message: "bad ".repeat(60) }, expanded);
check("an object's message has the same cap", long.message === "bad ".repeat(50));
const cyclic = { reason: "failed for user@example.com" };
cyclic.data = cyclic;
const reason = await thrown(cyclic, expanded);
check("a cyclic object's summary omits the reason value", reason.message === '{"reason":true}');
for (const [what, value] of [
	["throwing getter", { get message() { throw new Error("x"); } }],
	["throwing proxy", new Proxy({}, { get() { throw 1; } })],
]) {
	const event = await thrown(value, expanded);
	check(`a ${what} sends one rejection with an empty message`, beacons.length === 1 && event?.kind === "rejection" && event.message === "");
}
const move = await thrown({ message: "illegal e2e4" }, { ...expanded, rejection: false });
check("a suppressed object message stays suppressed despite the browser fallback", move.message === "");

// On: the saved-game message is dropped whole.
const game = await thrown(withStack("Illegal move in saved game: e2e4 in rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1", ["f (/a.js:3:4)"]), { detail: true });
check("a message holding a position or a move is dropped", game.message === "");
check("on, the event carries a browser tag from the fixed list", ["instagram", "facebook", "wv", "other"].includes(game.browser));

for (const code of ["1234", "12345", "123456", "1234567", "123 456", "123-456", "１２３４５６", "١٢-٣٤"]) {
	const e = await thrown(withStack(`err ${code}`, [`f (/user/${code.replace(" ", "%20")}/a.js:9:2)`, `g (/${encodeURIComponent(code)}.js:3:4)`]), { detail: true });
	check(`Error message hides ${code}`, e.message === "err <number>");
	check(`Error frame hides ${code}`, e.frame === "f (/user/<number>/a.js:9:2)");
	check(`Error stack hides ${code}`, e.stack === "f (/user/<number>/a.js:9:2)\ng (/<number>.js:3:4)");
}
const bundle = await thrown(withStack("render failed on attempt 123", ["render1234 (/app.ab123456cd.js:12345:67890)", "load (/chunk.a1b2c3.mjs:1234:5678)"]), { detail: true });
check("ordinary text and short numbers stay", bundle.message === "render failed on attempt 123");
check("a numeric code in a hash leaves no partial hash or function code, and coordinates stay", bundle.frame === "render<number> (/app.js:12345:67890)");
check("an unaffected hash and its coordinates stay", bundle.stack.endsWith("load (/chunk.a1b2c3.mjs:1234:5678)"));
const hashed = await thrown(withStack("render failed", ["render (/assets/index.4f3a9012e.js:1:12345)"]), { detail: true });
check("four digits inside a build hash remove the whole hash before the frame leaves", hashed.frame === "render (/assets/index.js:1:12345)" && hashed.stack === hashed.frame);
const grouped = await thrown({ message: "err １２３-４５６", stack: "load@/12/34/chunk.123456.mjs:1234:2" }, expanded);
check("object detail uses the same code and hash scrub and keeps masking its own coordinates", grouped.message === "err <number>" && grouped.frame === "load@/<number>/chunk.mjs:<number>:2");
for (const saved of ["8/8/8/8/8/8/8/8", "e2e4"]) {
	check(`a code does not rescue ${saved}`, (await thrown(new Error(`err 123456 ${saved}`), { detail: true })).message === "");
}

// The exception header never rides the stack, even ending in a location.
const header = await thrown(withStack("contact user@example.com:12:34", ["f (https://x.example/a.js:3:4)"]), { detail: true });
check("a header that ends in a location is no frame", !JSON.stringify(header).includes("user@") && header.frame === "f (/a.js:3:4)");

// A query or fragment with ")" or ":" in it ends nothing.
const query = await thrown(withStack("x", ["f (https://x.example/app.js?state=x)private:3:4)", "g (https://x.example/b.js#t=a:b:5:6)"]), { detail: true });
check("a query or fragment is left out whole", query.stack === "f (/app.js:3:4)\ng (/b.js:5:6)");

// Paths: a long legitimate one is kept, an address or a token in a segment is not, encoded or not.
const paths = await thrown(
	withStack("x", [
		"a (https://x.example/shell/hatches/journeys/telemetry.js:1:2)",
		"b (https://x.example/users/ana@example.com/app.js:3:4)",
		"c (https://x.example/users/ana%40gmail.com/app.js:5:6)",
		"d (https://x.example/u/eyJhbGciOiJIUzI1NiJ9.e30.abc/b.js:7:8)",
		"e (https://x.example/assets/keyJson.js:9:10)",
	]),
	{ detail: true },
);
const lines = paths.stack.split("\n");
check("a long legitimate path is kept", lines[0] === "a (/shell/hatches/journeys/telemetry.js:1:2)");
check("an address in a path segment is scrubbed", lines[1] === "b (/users/<email>/app.js:3:4)");
check("an encoded address in a path segment is scrubbed", lines[2] === "c (/users/<email>/app.js:5:6)");
check("a token in a path segment is scrubbed", lines[3] === "d (/u/<token>/b.js:7:8)");
check("a file named keyJson.js is kept", lines[4] === "e (/assets/keyJson.js:9:10)");

// A malformed escape hides an encoded address in the same segment: the segment goes as a marker.
const malformed = await thrown(withStack("x", ["h (https://x.example/users/ana%40gmail.com%E0%A4%A/app.js:1:2)", "i (https://x.example/ok/app.js:3:4)"]), { detail: true });
check("a segment that fails to decode is a fixed marker, its address nowhere", malformed.stack === "h (/users/<undecodable>/app.js:1:2)\ni (/ok/app.js:3:4)" && !JSON.stringify(malformed).includes("ana") && !JSON.stringify(malformed).includes("gmail"));

// Decoded until it stops changing; a decoded newline cannot split the stack; a name keeps its ending.
const tricky = await thrown(withStack("x", ["j (https://x.example/a/ana%2540gmail.com/app.js:1:2)", "k (https://x.example/b/ana%40gmail.com%0Aat%20x/app.js:3:4)", "l (https://x.example/c/x%E0.js:5:6)", "m (https://x.example/d/ana@example.com.js:7:8)"]), { detail: true });
const trickyLines = tricky.stack.split("\n");
check("a double-encoded address is scrubbed", trickyLines[0] === "j (/a/<email>/app.js:1:2)");
check("a decoded newline cannot split the stack", trickyLines.length === 4 && trickyLines[1].startsWith("k (/b/") && !trickyLines[1].includes("ana") && trickyLines[2] === "l (/c/<undecodable>.js:5:6)");
check("a scrubbed file name keeps its ending", trickyLines[3] === "m (/d/<email>.js:7:8)");

// A lone surrogate in a scrubbed segment makes its re-escape throw: that must not lose the beacon, the segment is the marker.
const lone = await thrown(withStack("x", ["n (https://x.example/e/ana@example.com\uD800/app.js:1:2)", "o (https://x.example/ok/app.js:3:4)"]), { detail: true });
check("a lone surrogate in a scrubbed segment does not lose the beacon or the address", lone !== undefined && !lone.stack.includes("ana") && lone.stack.split("\n").length === 2 && lone.stack.endsWith("o (/ok/app.js:3:4)"));

// Half an emoji, from a cut or from the text itself, is refused by the collector's JSON parser, and the whole beacon with it:
// every string leaves whole, each half replaced by U+FFFD, a pair kept. The cases read exact text, not only well-formedness.
const wholeText = (text) => typeof text === "string" && text.isWellFormed();
const grin = "\u{1F600}";
const emojis = grin.repeat(150);
const cutMessage = await thrown(withStack(`x${emojis}`, ["f (/a.js:1:2)"]), { detail: true });
check("a message cut inside an emoji is sent whole, the half replaced", cutMessage?.message === `x${grin.repeat(99)}\uFFFD`);
// The same cut with the browser's own toWellFormed gone: the fix does not lean on it.
const { isWellFormed, toWellFormed } = String.prototype;
delete String.prototype.isWellFormed;
delete String.prototype.toWellFormed;
const noNative = await thrown(withStack(`x${emojis}`, ["f (/a.js:1:2)"]), { detail: true });
String.prototype.isWellFormed = isWellFormed;
String.prototype.toWellFormed = toWellFormed;
check("the cut message is repaired without toWellFormed", noNative?.message === `x${grin.repeat(99)}\uFFFD`);
const fromCode = String.fromCharCode;
const halves = ["a", fromCode(0xDE00), "b ", fromCode(0xDE00), fromCode(0xD83D), " c", fromCode(0xD83D), grin].join("");
const given = await thrown(withStack(halves, ["f (/a.js:1:2)"]), { detail: true });
check("halves already in a message are replaced one by one, a pair kept", given?.message === `a\uFFFDb \uFFFD\uFFFD c\uFFFD${grin}`);
const evenCut = await thrown(withStack(emojis, ["f (/a.js:1:2)"]), { detail: true });
check("a message cut between two emojis is sent as it was", evenCut.message === grin.repeat(100));
// A frame cut at 200 and a stack cut at 600 inside an emoji: five frames of 123 units (the digits of the path are hidden),
// so the stack's cut falls 91 units into the fifth, between the halves of the 46th emoji.
const stackFrame = (n) => `f (/<number>/${grin.repeat(50)}/a.js:${n}:2)`;
const cutFrames = await thrown(withStack("m", [1, 2, 3, 4, 5].map((n) => `f (/1234/${grin.repeat(50)}/a.js:${n}:2)`)), { detail: true });
check("a frame no cut splits is sent as it was", cutFrames?.frame === stackFrame(1));
check("a stack cut inside an emoji ends in the replacement", cutFrames?.stack === `${[1, 2, 3, 4].map(stackFrame).join("\n")}\nf (/<number>/${grin.repeat(45)}\uFFFD`);
const longFrame = await thrown(withStack("m", [`f (/x${emojis}/a.js:1:2)`]), { detail: true });
check("a frame cut inside an emoji is sent whole, the half replaced", longFrame?.frame === `f (/x${grin.repeat(97)}\uFFFD` && longFrame.stack === longFrame.frame);
// The error's name, with the detail off and on.
const named = (detail) => thrown(Object.assign(new Error("m"), { name: `E${fromCode(0xD83D)}` }), { detail });
check("an error name holding half an emoji is replaced, detail off", (await named(false))?.name === "E\uFFFD");
check("an error name holding half an emoji is replaced, detail on", (await named(true))?.name === "E\uFFFD");
// A batch an older page left in sessionStorage goes out repaired too.
const keptBatch = JSON.stringify([{ t: 1, session: "s", type: "screen", screen: `b${fromCode(0xDE00)}`, state: "ready" }]);
const storage = Object.getOwnPropertyDescriptor(globalThis, "sessionStorage");
Object.defineProperty(globalThis, "sessionStorage", { configurable: true, value: { getItem: (key) => (key === "pronto-journeys.unsent" ? keptBatch : null), setItem() {}, removeItem() {} } });
beacons.length = 0;
await load();
Object.defineProperty(globalThis, "sessionStorage", storage);
check("a kept batch is repaired when it is sent", beacons.length === 1 && beacons[0].screen === "b\uFFFD");

// A batch kept while the error detail was on is sent without it: the flag may be off now, and the page cannot yet tell.
const detailed = { t: 2, session: "s", type: "error", kind: "error", name: "TypeError", message: "failed for <email>", frame: "f (/a.js:1:2)", stack: "f (/a.js:1:2)", browser: "other", screen: "home" };
const bare = { t: 2, session: "s", type: "error", kind: "error", name: "TypeError" };
const moved = { t: 3, session: "s", type: "gesture", screen: "home", gesture: "move", kind: "form", outcome: "ok", ms: 5, trace: "00-a-b-01" };
const screenEvent = { t: 1, session: "s", type: "screen", screen: "home", state: "ready" };
const restored = async (batch) => {
	Object.defineProperty(globalThis, "sessionStorage", { configurable: true, value: { getItem: (key) => (key === "pronto-journeys.unsent" ? JSON.stringify(batch) : null), setItem() {}, removeItem() {} } });
	beacons.length = 0;
	globalThis.__prontoErrorDetail = true;
	await load();
	Object.defineProperty(globalThis, "sessionStorage", storage);
	return JSON.parse(JSON.stringify(beacons));
};
const only = await restored([detailed]);
check("a kept error is sent as its timestamp, session, type, kind and name, even with the detail flag on", JSON.stringify(only) === JSON.stringify([bare]));
const mixed = await restored([screenEvent, detailed, moved, { ...detailed, t: 4, kind: "rejection" }]);
check("in a mixed kept batch only the errors lose their detail, the order and the other events are unchanged", JSON.stringify(mixed) === JSON.stringify([screenEvent, bare, moved, { ...bare, t: 4, kind: "rejection" }]));

// A valid emoji and an address in one segment: the name is escaped whole, not discarded.
const emoji = await thrown(withStack("x", ["p (https://x.example/f/\u{1F600}ana@example.com/app.js:1:2)"]), { detail: true });
check("a valid emoji beside an address is kept, escaped", emoji.stack === "p (/f/%F0%9F%98%80<email>/app.js:1:2)");

// A relative query or fragment leaks whatever precedes it: any ? # & that starts a key=value goes.
for (const [input, kept] of [["page.html?token=s1", "page.html"], ["?token=s2", ""], ["#access_token=s3", ""], ["/a+b?k=s4", "/a+b"], ["/caf\u00e9?k=s5", "/caf\u00e9"], ["x=1&token=s6", "x=1"]]) {
	const e = await thrown(withStack(`failed ${input} end`, ["f (/a.js:1:2)"]), { detail: true });
	check(`a relative query is dropped: ${input}`, e.message === `failed ${kept} end` && !/s[1-6]\b/.test(e.message));
}

// What a message or a frame reads as once scrubbed is data: `scrubCases` in schema.cue (the file named on the command line,
// which reporter_test.nu exports), the same list the collector's own cases are made from.
const scrubCases = JSON.parse(await Deno.readTextFile(Deno.args[0] ?? ""));
check("the shared scrub cases are there", scrubCases.length > 50);
for (const c of scrubCases) {
	if (c.frame !== "") {
		const e = await thrown(withStack("m", [c.frame]), { detail: true });
		check(c.name, e.frame === c.outFrame && e.stack === c.outFrame);
	} else {
		const e = await thrown(withStack(c.in, ["f (/a.js:1:2)"]), { detail: true });
		check(c.name, e.message === (c.pageOut ?? c.out));
	}
}

// URL schemes are case-insensitive; a relative url's query is private too; no lookbehind (older Safari fails to parse one).
const urls = await thrown(withStack("see HTTPS://example.org/?invite=blue-fox and Http://x.example/a?k=v and /path?token=secret#frag", ["f (/a.js:1:2)"]), { detail: true });
check("a mixed-case scheme and a relative url lose their query", !/blue-fox|token=|secret|k=v/.test(JSON.stringify(urls)) && urls.message.includes("<url>"));
check("the reporter source has no lookbehind regex", !/\(\?<[!=]/.test(source));
const jwt = await thrown(withStack("bad eyJhbGciOiJIUzI1NiJ9.e30.abc in keyJson.js", ["f (/a.js:1:2)"]), { detail: true });
check("a token is cut and keyJson.js is kept without a lookbehind", jwt.message === "bad <token> in keyJson.js");

// The message: redacted in the page.
const message = await thrown(withStack("failed for ana@example.com at https://x.example/p?q=1", ["f (/a.js:1:2)"]), { detail: true });
check("a message loses its address and url", message.message === "failed for <email> at <url>");

// Ten characters of one code that only the pass after the cut masks (a tab joins them there, not before); a full-width code
// is no such case now: the text is normalized first, so it is the ASCII code, which an earlier pass masks.
const capped = await thrown(withStack("1234\t56789" + "ok ".repeat(63) + "!TAIL", [
	`f (/${"%31".repeat(7)}/${"ok/".repeat(59)}TAIL.js:1:2)`,
]), { detail: true });
check("a shorter mask cannot reveal the message tail", capped.message === "<number>" + "ok ".repeat(63) + "!");
const repeated = await thrown({ message: "1234\t5678 secretword ".repeat(12) + "END" }, expanded);
check("the original object masks consume the message budget before grouped codes are hidden", repeated.message === "<number>\t<number> secretword ".repeat(12).slice(0, 200));
const split = await thrown({ message: "ok ".repeat(66) + "123456" }, expanded);
check("the cut cannot expose a prefix of an already masked object code", split.message === "ok ".repeat(66) + "<n");
check("a shorter path cannot reveal the frame tail", !capped.frame.includes("TAIL") && !capped.stack.includes("TAIL"));
const wide = `load (/${"ok/".repeat(42)}index.4f3a9012e.js:1:2)`;
const budget = await thrown(withStack("failed", [wide, wide, wide, wide, "TAIL (/app.js:1:2)"]), { detail: true });
check("shorter frames cannot buy another stack line", budget.stack.split("\n").length === 4 && !budget.stack.includes("TAIL"));

// Ten different keys still fill the page, even when the transmitted errors look identical.
await load();
beacons.length = 0;
for (const text of ["1000", "1001"]) {
	for (let n = 1000; n < 1005; n++) {
		const error = withStack(`err ${text}`, [`f (/${n}/a.js:1:2)`]);
		listeners.error({ error });
		listeners.error({ error });
	}
}
listeners.error({ error: new Error("eleventh") });
documentListeners.visibilitychange();
const admitted = beacons.filter((e) => e.type === "error");
check("dedupe and the page cap use the original message and frame", admitted.length === 10 && admitted.every((e) => e.message === "err <number>" && e.frame === "f (/<number>/a.js:1:2)"));

// A page past its limit builds no event: a message that would be long to read costs nothing once ten are in.
await load();
beacons.length = 0;
for (let n = 0; n < 10; n++) listeners.error({ error: new Error(`err ${n}`) });
let reads = 0;
const counted = new Error("eleventh");
Object.defineProperty(counted, "message", { get() { reads++; return "eleventh"; } });
listeners.error({ error: counted });
check("an error past the page limit is not read", reads === 0);
// The message past the scan limit is the marker, whatever the credential in it.
check("a long message is sent as the marker, whatever credential it holds", (await thrown(withStack("key " + "k".repeat(2100) + " ana@example.com", ["f (/a.js:1:2)"]), { detail: true })).message === "<too long>");

// The limit counts characters, as the collector does (an emoji is one, not two UTF-16 units); a null error's browser fallback and
// a message that is an object are bounded too, and the object is turned into text once.
const fallbackOnly = async (message) => {
	await load();
	globalThis.__prontoErrorDetail = true;
	beacons.length = 0;
	listeners.error({ error: null, message });
	documentListeners.visibilitychange();
	return beacons.find((e) => e.type === "error");
};
check("a null error's long browser fallback is the marker", (await fallbackOnly("key " + "k".repeat(2100))).message === "<too long>");
check("a null error's short browser fallback is kept", (await fallbackOnly("Script error.")).message === "Script error.");
// An Error's constructor already turns its message into text, so the object is put on afterwards.
const withObjectMessage = (message) => {
	const error = withStack("m", ["f (/a.js:1:2)"]);
	Object.defineProperty(error, "message", { value: message });
	return error;
};
const longText = await thrown(withObjectMessage({ toString: () => "k".repeat(2100) }), { detail: true });
check("a message object whose text is long is the marker", longText.message === "<too long>");
let turned = 0;
const twice = await thrown(withObjectMessage({ toString: () => (turned++ === 0 ? "short" : "key " + "k".repeat(2100)) }), { detail: true });
check("a message object is turned into text once, and what is read is that text", twice.message === "short");
const longObject = await thrown({ message: "key " + "k".repeat(2100) + " ana@example.com" }, { ...expanded, rejection: true });
check("a rejected object with a long message is the marker too", longObject.kind === "rejection" && longObject.message === "<too long>");

// The tag.
userAgent = "Mozilla/5.0 (iPhone) Instagram 457.0.0.34.70 (iPhone14,5)";
check("an Instagram user agent is tagged instagram and the agent itself is not sent", (await thrown(withStack("x", ["f (/a.js:1:2)"]), { detail: true })).browser === "instagram" && !JSON.stringify(beacons).includes("iPhone"));

// A move that fails with the browser offline says so; one that fails online, or is refused, does not.
let observerCallback;
globalThis.MutationObserver = class { constructor(fn) { observerCallback = fn; } observe() {} disconnect() {} };
const gestureEvents = async (steps, { hatch } = {}) => {
	// With a "timeout" step the form's own 10 s wait is run by hand: the timers of that length are held until then.
	const realSet = globalThis.setTimeout;
	const realClear = globalThis.clearTimeout;
	const held = new Map();
	if (steps.includes("timeout")) {
		globalThis.setTimeout = (fn, ms, ...rest) => (ms === 10000 ? (held.set(held.size + 1, fn), held.size) : realSet(fn, ms, ...rest));
		globalThis.clearTimeout = (id) => (held.has(id) ? held.delete(id) : realClear(id));
	}
	delete globalThis.__prontoJourneys;
	const mod = await import(`${file}?page=${pages++}`);
	const attrs = { screen: "play", state: "idle" };
	const screen = { dataset: attrs, contains: () => true, addEventListener: (type, fn) => { screen[type] = fn; } };
	const forms = {};
	const form = (id) => (forms[id] ??= { id, dataset: id === "nav" ? { action: "navigate" } : {}, checkValidity: () => id !== "invalid" });
	let next = 0;
	beacons.length = 0;
	mod.default(screen, { signal: new AbortController().signal });
	// "submit" sends a move (the form `move`, the same gesture each time), "submit:<id>" another form, "click:<name>" a click on a
	// handler; any other step is the terminal moving to that state.
	for (const step of steps) {
		if (step === "submit") { const f = form("move"); screen.submit({ type: "submit", target: { closest: () => f } }); }
		else if (step.startsWith("submit:")) { const f = form(step.slice(7)); screen.submit({ type: "submit", target: { closest: () => f } }); }
		else if (step.startsWith("click:")) { const el = { getAttribute: () => step.slice(6) }; screen.click({ type: "click", target: { closest: () => el } }); }
		else if (step === "timeout") { for (const [id, fn] of [...held]) { held.delete(id); fn(); } }
		else { attrs.state = step; observerCallback(); }
	}
	globalThis.setTimeout = realSet;
	globalThis.clearTimeout = realClear;
	if (hatch) screen["journeys:gesture"]({ detail: hatch });
	documentListeners.visibilitychange();
	return beacons.filter((b) => b.type === "gesture" || b.type === "refusal");
};
const setOnline = (online) => Object.defineProperty(navigator, "onLine", { configurable: true, value: online });
setOnline(false);
check("a move that fails offline is reported offline", (await gestureEvents(["submit", "network-error"])).some((e) => e.outcome === "failed" && e.offline === true));
check("a refusal after an ok move, offline, is reported offline", (await gestureEvents(["submit", "success", "network-error"])).some((e) => e.type === "refusal" && e.offline === true));
check("a move refused offline is no offline move", (await gestureEvents(["submit", "validation-error"])).every((e) => e.offline === undefined));
setOnline(true);
check("a move that fails online is not offline", (await gestureEvents(["submit", "network-error"])).every((e) => e.offline === undefined));
check("a refusal after an ok move, online, is not offline", (await gestureEvents(["submit", "success", "network-error"])).every((e) => e.offline === undefined));

// One error is one write's. Move 1 said ok, move 2 fails on time: move 2 fails, move 1 is not charged too.
const one = await gestureEvents(["submit", "success", "submit", "network-error"]);
check("move 2 failing on time is one failed gesture, and no late failure of move 1", one.filter((e) => e.outcome === "failed").length === 1 && one.filter((e) => e.type === "refusal").length === 0);
// Two moves said ok, then one error: the most recent is charged, once.
const two = await gestureEvents(["submit", "success", "submit", "success", "network-error"]);
const twoOk = two.filter((e) => e.type === "gesture" && e.outcome === "ok");
check("two moves ok then one error is one late failure", two.filter((e) => e.type === "refusal").length === 1);
check("it is the later move's trace", two.find((e) => e.type === "refusal")?.trace === twoOk[1]?.trace);
// One fault writes its error state again on each retry: after one charge the next errors charge no form until a new submit or a success.
const both = await gestureEvents(["submit", "success", "submit", "success", "network-error", "network-error"]);
check("two errors after two ok moves are one late failure: the second is the same fault", both.filter((e) => e.type === "refusal").length === 1);
const retried = await gestureEvents(["submit", "network-error", "network-error", "network-error"]);
check("a move that fails and whose error is written again is one failed gesture", retried.filter((e) => e.outcome === "failed").length === 1 && retried.length === 1);
const afterSubmit = await gestureEvents(["submit", "success", "network-error", "submit", "network-error"]);
check("a new submit charges again after an earlier charge", afterSubmit.filter((e) => e.type === "refusal").length === 1 && afterSubmit.filter((e) => e.type === "gesture" && e.outcome === "failed").length === 1);
const afterSuccess = await gestureEvents(["submit", "success", "submit", "success", "network-error", "success", "network-error"]);
check("a success lets the next error charge again", afterSuccess.filter((e) => e.type === "refusal").length === 2);
// A move still waiting is charged, and that one charge is the fault's: its repeats charge no late move.
const waitingThenRepeat = await gestureEvents(["submit", "success", "submit", "network-error", "network-error"]);
check("a waiting move charged once: its error written again charges no late failure", waitingThenRepeat.filter((e) => e.outcome === "failed").length === 1 && waitingThenRepeat.filter((e) => e.type === "refusal").length === 0);
// Two writes in flight, one error: the oldest fails, the other waits on its own state.
const flight = await gestureEvents(["submit", "submit", "network-error"]);
check("two writes in flight and one error fail one of them", flight.filter((e) => e.outcome === "failed").length === 1);
// Two writes in flight that both fail are two failures: a waiting form is always charged.
const bothInFlight = await gestureEvents(["submit", "submit", "network-error", "network-error"]);
check("two writes in flight and two errors fail both", bothInFlight.filter((e) => e.outcome === "failed").length === 2);
// An invalid or navigating submit writes nothing, so it does not let a repeat of an old fault charge again.
const invalidBetween = await gestureEvents(["submit", "success", "submit", "success", "network-error", "submit:invalid", "network-error"]);
check("a submit that writes nothing does not re-arm the charge", invalidBetween.filter((e) => e.type === "refusal").length === 1);
// ...nor does a navigating submit, which settles ok at once and writes nothing.
const navigateBetween = await gestureEvents(["submit", "success", "submit", "success", "network-error", "submit:nav", "network-error"]);
check("a navigating submit does not re-arm the charge", navigateBetween.filter((e) => e.type === "refusal").length === 1);
// A submit that writes does: a form that settles by its own 10 s wait (no state said so), and then fails late, is charged.
const writeResets = await gestureEvents(["submit", "success", "network-error", "submit", "timeout", "network-error"]);
check("a writing submit re-arms the charge: a form that settled by the timeout and failed late is charged", writeResets.filter((e) => e.type === "refusal").length === 2);
const noWriteNoReset = await gestureEvents(["submit", "success", "network-error", "submit:nav", "submit:invalid", "network-error"]);
check("with no writing submit the same fault charges once", noWriteNoReset.filter((e) => e.type === "refusal").length === 1);
// A click or another form beside a move does not take the move's charge (at most one gesture of each name).
const byName = (events, gesture) => events.filter((e) => e.gesture === gesture);
const clickThenMove = await gestureEvents(["click:lobby", "submit", "network-error"]);
check("a click, then a move that fails: the move fails too", byName(clickThenMove, "move").some((e) => e.outcome === "failed") && byName(clickThenMove, "lobby").length === 1);
const clickAfterCharge = await gestureEvents(["submit", "success", "network-error", "click:lobby", "network-error"]);
check("a click is still charged after a form was", byName(clickAfterCharge, "lobby").some((e) => e.outcome === "failed"));
const moveThenClick = await gestureEvents(["submit", "success", "click:lobby", "network-error"]);
check("a move ok, then a click, then an error: the move is charged as well as the click", byName(moveThenClick, "move").some((e) => e.type === "refusal") && byName(moveThenClick, "lobby").some((e) => e.outcome === "failed"));
const moveThenForm = await gestureEvents(["submit", "success", "submit:update-game", "success", "validation-error"]);
check("a move ok, another form ok, then a late refusal: the move is charged as well as the form", byName(moveThenForm, "move").some((e) => e.type === "refusal") && byName(moveThenForm, "update-game").some((e) => e.type === "refusal"));
const moveThenWaitingForm = await gestureEvents(["submit", "success", "submit:update-game", "validation-error"]);
check("a move ok, another form waiting, then a late refusal: the move is charged as well as the form", byName(moveThenWaitingForm, "move").some((e) => e.type === "refusal") && byName(moveThenWaitingForm, "update-game").some((e) => e.outcome === "refused"));
// Never two moves for one error, whatever stands beside them.
const twoMovesAndForm = await gestureEvents(["submit", "success", "submit", "success", "submit:update-game", "success", "network-error"]);
check("two moves and a form ok, then one error: one move is charged", twoMovesAndForm.filter((e) => e.type === "refusal" && e.gesture === "move").length === 1);

// A hatch's own report carries the offline mark too.
setOnline(false);
check("a hatch's failed gesture offline is marked offline", (await gestureEvents([], { hatch: { gesture: "saga-move", outcome: "failed" } })).some((e) => e.kind === "hatch" && e.offline === true));
check("a hatch's refused gesture offline is not marked", (await gestureEvents([], { hatch: { gesture: "saga-move", outcome: "refused" } })).every((e) => e.offline === undefined));
setOnline(true);
check("a hatch's failed gesture online is not marked", (await gestureEvents([], { hatch: { gesture: "saga-move", outcome: "failed" } })).every((e) => e.offline === undefined));

await Deno.remove(dir, { recursive: true });
if (failed) Deno.exit(1);
