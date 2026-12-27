/// <reference lib="dom" />
// A browser check of the reporter against omnishell's own shell (PRONTO-5225), not run by CI (it needs a browser and an omnishell checkout):
//   deno run -A errors/test/open_failures.ts <omnishell checkout>/interpreter [nav|nonav]
// A small local page boots the shell with the reporter and errors/standin.ts, and a headless Chromium (npm:playwright, as omnishell's own
// browser suite) opens screens: one that opens, whose file gets no answer, answers 404 or 410 or 503, passes the shell's 15 seconds, and one a
// second click cancels. Each failure must leave exactly one `ScreenError` record, the others none, and no record may hold the made-up code or
// UUID the page's path carries. "nonav" removes the Navigation API before the shell loads, so the failure ends as a rejection. Nothing but
// localhost is asked for; the stand-in and the browser are stopped at the end.
import { chromium } from "npm:playwright@1.65.1";

const [interpreter, mode = "nav"] = Deno.args;
if (!interpreter) throw new Error("usage: open_failures.ts <omnishell checkout>/interpreter [nav|nonav]");
const here = new URL(".", import.meta.url).pathname;
const CODE = "qzxvwb";
const UUID = "3f2b8c1e-5a4d-4e7b-9c60-1d2e3f4a5b6c";
const SCREENS = ["home", "ok", "noanswer", "missing", "gone", "boom", "hang", "slow", "join"];
const path = (s: string) => (s === "home" ? "/" : s === "join" ? "/join/:code/:id" : `/${s}`);
const href = (s: string) => (s === "home" ? "/" : s === "join" ? `/join/${CODE}/${UUID}` : `/${s}`);
const screen = (name: string) => `<section class="screen" data-screen="${name}"><h1>${name}</h1>${SCREENS.filter((s) => s !== name).map((s) => `<a id="to-${s}" href="${href(s)}">${s}</a>`).join(" ")}</section>`;
const shell = JSON.stringify({ app: "open-failures", tables: [], routes: SCREENS.map((s) => ({ path: path(s), screen: s, nav: { label: s }, files: { html: `shell/screens/${s}.html`, css: `shell/screens/${s}.css`, handlers: [] } })) });
const assets = JSON.stringify({ imports: Object.fromEntries(SCREENS.flatMap((s) => [`/shell/screens/${s}.html`, `/shell/screens/${s}.css`].map((f) => [f, f]))), screens: Object.fromEntries(SCREENS.map((s) => [s, []])) });
const boot = `import mount from "/shell/hatches/errors/errors.js"; mount();
import { createShell } from "/omnishell/interpreter/shell.js";
createShell({ config: "./shell.json", mount: document.getElementById("app"), preload: false }).then(() => { window.appReady = true; });`;
const index = `<!doctype html><html><head><base href="/shell/"><script type="application/json" id="pronto-assets">${assets}</script></head><body><div id="app"><div class="shell-screen" data-served>${screen("home")}</div></div><script type="module" src="boot.js"></script></body></html>`;
const type = (p: string) => (p.endsWith(".js") ? "text/javascript" : p.endsWith(".json") ? "application/json" : p.endsWith(".css") ? "text/css" : "text/html");

let port = 0;
let standin: Deno.ChildProcess | undefined;
const startStandin = async () => {
	port = 19700 + Math.floor(Math.random() * 200);
	standin = new Deno.Command("deno", { args: ["run", "--no-config", "--allow-net", "--allow-env", `${here}../standin.ts`], env: { ERRORS_PORT: String(port) }, stdout: "null", stderr: "null" }).spawn();
	for (let i = 0; i < 60; i++) {
		try { await (await fetch(`http://127.0.0.1:${port}/events`)).text(); return; } catch { await new Promise((r) => setTimeout(r, 200)); }
	}
	throw new Error("the stand-in did not start");
};
const stopStandin = async () => { standin?.kill(); await standin?.status; };

const server = Deno.serve({ port: 0, hostname: "127.0.0.1", onListen() {} }, async (req) => {
	const p = new URL(req.url).pathname;
	if (p.startsWith("/e/")) return fetch(`http://127.0.0.1:${port}${p.slice(2)}${new URL(req.url).search}`, { method: req.method, body: req.method === "POST" ? await req.text() : undefined });
	if (p.startsWith("/ofrep/")) return Response.json({ value: true });
	if (p === "/shell/boot.js") return new Response(boot, { headers: { "content-type": type(p) } });
	if (p === "/shell/shell.json") return new Response(shell, { headers: { "content-type": type(p) } });
	if (p === "/shell/hatches/errors/config.js") return new Response(`export default ${JSON.stringify({ project: 1, key: "921d1ab3ed184f91867663937ab0002f", prefix: "/e", flag: "error_tracking" })};`, { headers: { "content-type": type(p) } });
	if (p === "/shell/hatches/errors/errors.js") return new Response(await Deno.readTextFile(`${here}../errors.js`), { headers: { "content-type": type(p) } });
	const m = /^\/shell\/screens\/(\w+)\.(html|css)$/.exec(p);
	if (m) {
		const [, name, ext] = m;
		if (ext === "css") return new Response("", { headers: { "content-type": "text/css" } });
		if (name === "missing" || name === "join") return new Response("not found", { status: 404 });
		if (name === "gone") return new Response("gone", { status: 410 });
		if (name === "boom") return new Response("boom", { status: 503 });
		if (name === "hang") { await new Promise((r) => setTimeout(r, 40000)); return new Response(null, { status: 499 }); }
		if (name === "slow") { await new Promise((r) => setTimeout(r, 4000)); return new Response(screen("slow"), { headers: { "content-type": "text/html" } }); }
		return new Response(screen(name), { headers: { "content-type": "text/html" } });
	}
	if (p === "/shell/shell.css" || p === "/shell/design.css") return new Response("", { headers: { "content-type": "text/css" } });
	if (p.startsWith("/omnishell/interpreter/")) {
		try { return new Response(await Deno.readFile(`${interpreter}/${p.slice("/omnishell/interpreter/".length)}`), { headers: { "content-type": type(p) } }); } catch { return new Response("not found", { status: 404 }); }
	}
	if (SCREENS.some((s) => p === href(s))) return new Response(index, { headers: { "content-type": "text/html" } });
	return new Response("not found", { status: 404 });
});
const base = `http://127.0.0.1:${server.addr.port}`;

// A scenario: what the visitor does, the records it must leave (screen: kind), and the heal cooldown (shell.js reloads the page once on a
// missing file, then not for 15 seconds; set once the first screen has booted, which clears it).
type Scenario = { name: string; act: (page: any) => Promise<void>; expect: string[]; cooldown?: boolean; wait?: number; navOnly?: boolean };
const fails = (id: string) => async (page: any) => { await page.click(id); await page.waitForSelector("[data-shell-error]", { timeout: 25000 }); };
const scenarios: Scenario[] = [
	{ name: "a screen that opens", act: async (page) => { await page.click("#to-ok"); await page.waitForFunction(() => location.pathname === "/ok" && !document.documentElement.hasAttribute("data-navigating")); }, expect: [] },
	{ name: "a file that gets no answer", act: async (page) => { await page.route("**/shell/screens/noanswer.html", (r: any) => r.abort("connectionreset")); await fails("#to-noanswer")(page); }, expect: ["noanswer: unanswered"] },
	{ name: "a file that answers 404, the first time (the page reloads once)", act: fails("#to-missing"), expect: ["missing: missing"] },
	{ name: "a file that answers 404 inside the heal cooldown", act: fails("#to-missing"), expect: ["missing: missing"], cooldown: true },
	{ name: "a file that answers 410", act: fails("#to-gone"), expect: ["gone: missing"], cooldown: true },
	{ name: "a file that answers 503", act: fails("#to-boom"), expect: ["boom: server"] },
	{ name: "a screen that passes the 15-second limit", act: fails("#to-hang"), expect: ["hang: timeout"], wait: 2000 },
	{ name: "a screen whose path holds a code and a UUID", act: fails("#to-join"), expect: ["join: missing"], cooldown: true },
	{ name: "a second click before the first screen has opened", act: async (page) => {
		await page.click("#to-slow");
		await page.waitForFunction(() => document.documentElement.hasAttribute("data-navigating"));
		await page.locator('nav a[href="/ok"]').first().click({ timeout: 5000 });
		await page.waitForFunction(() => location.pathname === "/ok" && !document.documentElement.hasAttribute("data-navigating"), null, { timeout: 25000 });
	}, expect: [], wait: 6000 },
	{ name: "an open from code, its promise unhandled", act: async (page) => { await page.route("**/shell/screens/noanswer.html", (r: any) => r.abort("connectionreset")); await page.evaluate(() => { (window as any).navigation.navigate("/noanswer").finished.then(() => {}); }); await page.waitForSelector("[data-shell-error]"); }, expect: ["noanswer: unanswered"], navOnly: true },
];

const browser = await chromium.launch({ headless: true });
let failed = 0;
for (const s of scenarios) {
	if (s.navOnly && mode !== "nav") continue;
	await startStandin();
	const context = await browser.newContext();
	const page = await context.newPage();
	if (mode === "nonav") await page.addInitScript(() => { delete (window as any).navigation; try { delete (Window.prototype as any).navigation; } catch { /* already gone */ } });
	await page.goto(`${base}/`);
	await page.waitForFunction(() => (window as any).appReady === true && document.documentElement.dataset.errors === "on", null, { timeout: 15000 });
	if (s.cooldown) await page.evaluate(() => sessionStorage.setItem("pronto-healed-at", String(Date.now())));
	await s.act(page);
	await new Promise((r) => setTimeout(r, s.wait ?? 1500));
	const events = (await (await fetch(`http://127.0.0.1:${port}/events`)).json()) as any[];
	const got = events.map((e) => `${e.exception.values[0].value}`);
	const types = events.map((e) => e.exception.values[0].type);
	const text = JSON.stringify(events);
	const problems = [
		got.length !== s.expect.length || got.some((g, i) => g !== s.expect[i]) ? `records ${JSON.stringify(got)}, expected ${JSON.stringify(s.expect)}` : "",
		types.some((t) => t !== "ScreenError") ? `types ${JSON.stringify(types)}` : "",
		events.some((e) => e.request.url !== base || e.exception.values[0].stacktrace.frames.length > 0) ? "an address beyond the origin, or a stack" : "",
		text.includes(CODE) || text.includes(UUID) ? "the path's code or UUID is in a record" : "",
	].filter(Boolean);
	console.log(`${problems.length ? "FAIL" : "ok  "} ${mode}: ${s.name}${problems.length ? `: ${problems.join("; ")}` : ""}`);
	failed += problems.length ? 1 : 0;
	await context.close();
	await stopStandin();
}
await browser.close();
await server.shutdown();
if (failed) Deno.exit(1);
