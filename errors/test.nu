# The errors host's generate step, its stand-in and its reporter's parsing:
# `./saytw --script tools.nu nu errors/test.nu`.
# Patches the door beside the other hosts' blocks, writes a program's `errors.out`, runs the
# stand-in and takes a report through it, and holds the schema to its rules by specs that break them.
use errors.nu

def check [what: string, ok: bool] {
	if not $ok { error make {msg: $"errors/test.nu: ($what)"} }
	print $"ok  ($what)"
}

# Whether `cue vet` refuses a spec written beside the schema.
def refused [spec: string] {
	let dir = mktemp --directory
	cp errors/schema.cue $dir
	$spec | save $"($dir)/spec.cue"
	let out = do { cd $dir; ^cue vet -c . } | complete
	rm --recursive $dir
	$out.exit_code != 0
}

def main [] {
	let plugin = $env.PWD
	let dir = mktemp --directory
	cd $dir
	mkdir docker
	"(app) {\n  # pronto-analytics:begin — the tracker's two addresses, to Umami\n  handle /a/e {\n  }\n  # pronto-analytics:end\n  # The auth service, unstripped.\n  # Its comment is its own.\n  handle /auth/* {\n    reverse_proxy auth:9999\n  }\n}\n" | save docker/Caddyfile

	errors route /e https://errors.example.com
	let caddy = open --raw docker/Caddyfile
	let stamp = ls docker/Caddyfile | get modified.0
	errors route /e https://errors.example.com
	check "a second patch leaves the door untouched" ((ls docker/Caddyfile | get modified.0) == $stamp)
	check "a second patch changes nothing" ((open --raw docker/Caddyfile) == $caddy)
	check "only a POST to a project's envelope goes on" (($caddy | str contains "  handle /e/api/* {\n    @ingest {\n      method POST\n      path_regexp ^/e/api/[0-9]+/envelope/$\n") and ($caddy | str contains "    handle {\n      respond 404\n    }"))
	check "the stand-in's read is a host launch's alone" ($caddy | str contains "      method GET\n      path /e/api/events\n      host localhost 127.0.0.1\n")
	check "the door caps a report's size" ($caddy | str contains "      request_body {\n        max_size 64KB\n      }")
	check "the prefix is stripped" ($caddy | str contains "      uri strip_prefix /e\n")
	check "a request for localhost reaches the stand-in the host door rewrites" (($caddy | str contains "@local host localhost 127.0.0.1") and ($caddy | str contains "reverse_proxy @local {$PRONTO_UPSTREAM_ERRORS:errors:8700}"))
	check "any other request reaches GlitchTip's address" ($caddy | str contains "        reverse_proxy https://errors.example.com {")
	check "the proxy sends the upstream's own Host" ($caddy | str contains "header_up Host {upstream_hostport}")
	let upstreams = 3
	for header in ["Cookie" "Authorization" "Referer" "X-Forwarded-For"] {
		check $"neither upstream is sent ($header)" (($caddy | split row $"header_up -($header)" | length) == ($upstreams + 1))
	}
	check "the route lands above the auth route's comment" (($caddy | str index-of "pronto-errors:end") < ($caddy | str index-of "# The auth service"))
	check "another host's block is not nested in ours" (($caddy | str index-of "pronto-analytics:end") < ($caddy | str index-of "pronto-errors:begin"))

	errors route /x https://e2.example.com
	let moved = open --raw docker/Caddyfile
	check "a changed address replaces the route" (($moved | str contains "path_regexp ^/x/api/[0-9]+/envelope/$") and not ($moved | str contains "^/e/api/") and not ($moved | str contains "errors.example.com"))

	{"errors.loader.json": {project: 1, key: "921d1ab3ed184f91867663937ab0002f", prefix: "/e", flag: "error_tracking"}} | to json | errors write
	check "the reporter's settings are its module's" ((open --raw shell/hatches/errors/config.js) | str contains 'export default {"project":1,"key":"921d1ab3ed184f91867663937ab0002f","prefix":"/e","flag":"error_tracking"};')
	{"errors.sourcemaps.json": {upstream: "https://errors.example.com", org: "pronto", slug: "shop", files: ["a.js"], build: "b", token: "t"}} | to json | errors write
	check "what the maps' upload reads is written beside it" ((open errors/sourcemaps.json) == {upstream: "https://errors.example.com", org: "pronto", slug: "shop", files: ["a.js"], build: "b", token: "t"})
	{"errors.scenarios.json": {error_tracking: {flags: ["error_tracking"], steps: []}}} | to json | errors write
	let sc = open --raw tests/scenarios/errors_plugin.cue
	check "the scenarios are written into the app's scenarios package" (($sc | str contains "\npackage scenarios\n") and ($sc | str contains "\"error_tracking\""))
	{"errors.loader.json": {flag: ""}, "errors.scenarios.json": {error_reports: {steps: []}}} | to json | errors write
	check "unconditional reports need no flip" (not ((open --raw tests/scenarios/errors_plugin.cue) | str contains "flag's flip"))
	{"errors.loader.json": {project: 0, key: "", prefix: "/e", flag: "error_tracking"}} | to json | errors write
	check "an inert app's scenarios are taken away" (not ("tests/scenarios/errors_plugin.cue" | path exists))
	"// the app's own\npackage scenarios\n" | save tests/scenarios/errors_plugin.cue
	{"errors.loader.json": {project: 0, key: "", prefix: "/e", flag: "error_tracking"}} | to json | errors write
	check "a scenarios file the plugin did not write is left alone" ("tests/scenarios/errors_plugin.cue" | path exists)
	check "a file with no place is refused" (try { {"errors.other.json": {}} | to json | errors write; false } catch { true })

	"(app) {\n}\n" | save --force docker/Caddyfile
	check "a door with no auth route refuses" (try { errors route /e https://errors.example.com; false } catch { true })

	# The stand-in takes an envelope as the reporter writes it, and says what it holds.
	cp $"($plugin)/errors/standin.ts" standin.ts
	let port = 18700 + (random int 0..999)
	let server = job spawn { with-env {ERRORS_PORT: ($port | into string)} { ^deno run --no-config --allow-net --allow-env standin.ts } | complete | ignore }
	sleep 2sec
	let base = $"http://127.0.0.1:($port)"
	let envelope = ([{event_id: "e1", sent_at: "2026-11-10T00:00:00Z"} {type: "event"} {event_id: "e1", level: "error", release: "r1", request: {url: "https://x/p"}}] | each {|l| $l | to json --raw } | str join "\n")
	let got = http post --allow-errors --full --content-type "text/plain" $"($base)/api/1/envelope/?sentry_key=abc&sentry_version=7" $envelope
	check "the stand-in answers an envelope 200 with its id" ($got.status == 200 and ($got.body.id == "e1"))
	check "the stand-in keeps the event" ((http get $"($base)/events" | get release) == ["r1"])
	check "the stand-in says them through the door's address too" ((http get $"($base)/api/events" | length) == 1)
	check "the stand-in refuses a report with no key" ((http post --allow-errors --full --content-type "text/plain" $"($base)/api/1/envelope/" $envelope).status == 401)
	check "the stand-in refuses what is no envelope" ((http post --allow-errors --full --content-type "text/plain" $"($base)/api/1/envelope/?sentry_key=abc" "nope").status == 400)
	job kill $server

	# The reporter's stack parsing, Chrome's and Firefox's and Safari's formats.
	mkdir shell
	cp $"($plugin)/errors/errors.js" shell/errors.js
	"export default {};\n" | save shell/config.js
	let flags = ^deno eval --no-config '
		import config from "./shell/config.js";
		Object.assign(config, { project: 1, key: "test", flag: "tracking", detailFlag: "detail" });
		globalThis.document = { documentElement: { dataset: {} }, getElementById: () => null };
		const results = [];
		for (const value of [true, false, "true", 1, null]) {
			config.objectDetailFlag = value === null ? "" : "objects";
			globalThis.fetch = async url => ({ ok: true, json: async () => ({ value: url === "/ofrep/v1/evaluate/flags/objects" ? value : false }) });
			const { default: mount } = await import(`./shell/errors.js?page=${results.length}`);
			const decision = new Promise(resolve => Object.defineProperty(globalThis, "__prontoObjectErrorDetail", { configurable: true, set: resolve }));
			mount();
			results.push(await decision);
		}
		console.log(JSON.stringify(results));
	' | from json
	check "only a named object flag answering true enables object detail" ($flags == [true false false false false])
	# A detail lookup that cannot be read is "failed", not "off", and keeps the detail off either way.
	let states = ^deno eval --no-config '
		import config from "./shell/config.js";
		Object.assign(config, { project: 1, key: "test", flag: "tracking", detailFlag: "detail", objectDetailFlag: "" });
		globalThis.console.error = () => {};
		const answers = {
			on: async () => ({ ok: true, json: async () => ({ value: true }) }),
			off: async () => ({ ok: true, json: async () => ({ value: false }) }),
			missing: async () => ({ ok: false, status: 404, json: async () => ({ errorCode: "FLAG_NOT_FOUND" }) }),
			http: async () => ({ ok: false, status: 503, json: async () => ({}) }),
			network: async () => { throw new TypeError("offline"); },
			json: async () => ({ ok: true, json: async () => { throw new SyntaxError("bad"); } }),
		};
		const results = {};
		for (const [name, answer] of Object.entries(answers)) {
			const dataset = {};
			globalThis.document = { documentElement: { dataset }, getElementById: () => null };
			globalThis.fetch = answer;
			const { default: mount } = await import(`./shell/errors.js?detail=${name}`);
			const decision = new Promise(resolve => Object.defineProperty(globalThis, "__prontoErrorDetail", { configurable: true, set: resolve }));
			mount();
			const detail = await decision;
			results[name] = { detail, shown: dataset.errorDetail };
		}
		console.log(JSON.stringify(results));
	' | from json
	check "the detail flag shows on, off, and failed for a lookup it could not read, the detail off in both" ($states == {on: {detail: true, shown: "on"}, off: {detail: false, shown: "off"}, missing: {detail: false, shown: "off"}, http: {detail: false, shown: "failed"}, network: {detail: false, shown: "failed"}, json: {detail: false, shown: "failed"}})
	let script = "import { frames, debugImages } from './shell/errors.js'; const chrome = frames('Error: boom\\n    at inner (https://h/a.js?x=1#y:10:5)\\n    at async outer (https://h/b.js:20:7)\\n    at https://h/c.js:3:1'); const gecko = frames('inner@https://h/a.js:10:5\\nouter@https://h/b.js:20:7\\n@https://h/c.js:3:1\\nnative@[native code]'); const images = debugImages(chrome, {'Error\\n    at https://h/a.js:900:1\\n    at https://h/a.js:900:9': 'id-a', 'Error\\n    at https://h/z.js:1:1': 'id-z'}); console.log(JSON.stringify({chrome, gecko, images}));"
	$script | save parse.js
	let parsed = ^deno run --no-config --allow-read parse.js | from json
	check "Chrome's stack is read, the oldest call first, without a query or a hash" ($parsed.chrome == [{function: "?", filename: "https://h/c.js", abs_path: "https://h/c.js", lineno: 3, colno: 1} {function: "outer", filename: "https://h/b.js", abs_path: "https://h/b.js", lineno: 20, colno: 7} {function: "inner", filename: "https://h/a.js", abs_path: "https://h/a.js", lineno: 10, colno: 5}])
	check "Firefox's and Safari's stack is read" ($parsed.gecko == [{function: "?", filename: "https://h/c.js", abs_path: "https://h/c.js", lineno: 3, colno: 1} {function: "outer", filename: "https://h/b.js", abs_path: "https://h/b.js", lineno: 20, colno: 7} {function: "inner", filename: "https://h/a.js", abs_path: "https://h/a.js", lineno: 10, colno: 5}])
	check "a bundle the stack runs through is named by its debug ID, one it does not is not" ($parsed.images == [{type: "sourcemap", code_file: "https://h/a.js", debug_id: "id-a"}])

	let bundles = ^deno eval --no-config '
		import { frames, debugImages, route } from "./shell/errors.js";
		const dir = "/shell/hatches/battle/";
		const battle = `${dir}_immutable-${"ab12".repeat(16)}-battle.js`;
		const rapier = `${dir}_immutable-${"cd34".repeat(16)}-rapier.js`;
		const stack = file => `    at https://h${file}?v=1:2:3`;
		const images = debugImages(frames(`${stack(battle)}\n${stack(rapier)}`), {
			[stack(battle)]: "battle", [stack(rapier)]: "rapier",
		});
		console.log(JSON.stringify({battle, rapier, path: route(battle), images,
			short: route(battle.replace("ab12", "")), player: route("/player/196be594-b163-453b-bec5-e712e49a4943")}));
	' | from json
	check "player IDs and short digest lookalikes stay private" ($bundles.player == "/player/:id" and $bundles.short == "/shell/hatches/battle/:id")
	check "a content-addressed bundle keeps its path" ($bundles.path == $bundles.battle)
	check "two bundles in one directory keep distinct source maps" ($bundles.images == [
		{type: "sourcemap", code_file: $"https://h($bundles.battle)", debug_id: "battle"}
		{type: "sourcemap", code_file: $"https://h($bundles.rapier)", debug_id: "rapier"}
	])

	# A browser before Chrome 92 and Safari 15.4 has no Array.prototype.at: the report is still made (PRONTO-1577), and the page's path
	# reaches the event with an id-like segment replaced (PRONTO-1035).
	let script = "delete Array.prototype.at; import { frames, debugImages, route } from './shell/errors.js'; const chrome = frames('Error: boom\\n    at inner (https://h/a.js:10:5)'); const images = debugImages(chrome, {'Error\\n    at https://h/a.js:900:1': 'id-a'}); console.log(JSON.stringify({images, paths: ['/player/196be594-b163-453b-bec5-e712e49a4943', '/table/2B7E9C41', '/game/12345', '/p/Zx81kQ9mTnW3vB7aLd2', '/', '/lobby/online', '/v2/games', '/player/Ana', '/pt-br/player/196BE594-B163-453B-BEA4-E712E49A4943', '/img/avatar/s3://b/196be594-b163-453b-bea4-e712e49a4943/2b7e9c41-5d3a-4f86-9a0b-7c1d2e3f4a5b.webp', '/p/196be594-b163-453b-bea4-e712e49a4943;x=1', '/room/AB12CD', '/p/abcdefghijklmnopqrstu', '/about', '/privacy'].map(route), bare: frames('Error: x\\n    at https://h/player/196be594-b163-453b-bea4-e712e49a4943:12:3').map((f) => f.filename)}));"
	$script | save --force parse.js
	let old = ^deno run --no-config --allow-read parse.js | from json
	check "without Array.prototype.at a bundle is still named by its debug ID" ($old.images == [{type: "sourcemap", code_file: "https://h/a.js", debug_id: "id-a"}])
	check "a path's id-like segments (uuid, number, hex, token, with a file extension or params) are replaced, in a frame's file too, words are kept" ($old.paths == ["/player/:id" "/table/:id" "/game/:id" "/p/:id" "/" "/lobby/online" "/v2/games" "/player/Ana" "/pt-br/player/:id" "/img/avatar/s3://b/:id/:id" "/p/:id" "/room/:id" "/p/:id" "/about" "/privacy"] and $old.bare == ["https://h/player/:id"])


	# A screen that fails to open, or passes the 15-second limit, leaves one record (PRONTO-5225): the screen's name when it is one
	# of the page's own, the kind of failure and the release, with the origin alone as its address, whichever of the Navigation
	# API's `navigateerror` and the page's rejection sees it, and none for a navigation a later click cancelled.
	let opens = ^deno eval --no-config '
		import config from "./shell/config.js";
		Object.assign(config, { project: 1, key: "test", flag: "", prefix: "/e" });
		const hex = "ab".repeat(32);
		const assets = JSON.stringify({ imports: { "/shell/screens/join.html": `/shell/screens/_immutable-${hex}-join.html`, "/shell/screens/join.css": "/shell/screens/join.css" }, screens: { join: [], home: [] } });
		const sent = [];
		globalThis.fetch = async (url, init) => { if (String(url).startsWith("/e/")) sent.push(JSON.parse(init.body.split("\n")[2])); return { ok: true, json: async () => ({}) }; };
		const loaded = (name, listed, withNavigation, pathname, search, hash) => {
			const handlers = {};
			globalThis.addEventListener = (type, fn) => { handlers[type] = fn; };
			globalThis.location = { origin: "https://app.test", host: "app.test", pathname, search, hash, href: "https://app.test" + pathname + search + hash };
			globalThis.document = { documentElement: { dataset: {} }, getElementById: (id) => id === "pronto-assets" && listed ? { textContent: assets } : null };
			const navigation = withNavigation ? new EventTarget() : undefined;
			Object.defineProperty(globalThis, "navigation", { configurable: true, value: navigation });
			return { handlers, navigation };
		};
		const run = async (name, error, { listed = true, via = "navigation", twice = false, pathname = "/join/qzxvwb", search = "", hash = "", event, out } = {}) => {
			sent.length = 0;
			const { handlers, navigation } = loaded(name, listed, via === "navigation", pathname, search, hash);
			const { default: mount } = await import(`./shell/errors.js?case=${name}`);
			mount();
			while (document.documentElement.dataset.errors !== "on") await new Promise((r) => setTimeout(r, 5));
			const fail = () => navigation.dispatchEvent(Object.assign(new Event("navigateerror"), { error }));
			if (via === "navigation") fail();
			if (via === "error") handlers.error(event ?? { error });
			if (via === "rejection" || twice) for (const reason of Array.isArray(error) ? error : [error]) handlers.unhandledrejection({ reason });
			if (twice) fail();
			await new Promise((r) => setTimeout(r, 20));
			if (out === "functions") return sent.map((e) => e.exception.values[0].stacktrace.frames.map((f) => f.function));
			if (out === "frames") return sent.map((e) => e.exception.values[0].stacktrace.frames.map((f) => f.filename));
			return sent.map((e) => [e.exception.values[0].type, e.exception.values[0].value, e.request.url, e.exception.values[0].stacktrace.frames.length]);
		};
		const timeout = (screen) => Object.assign(new Error("screen navigation timed out after 15 seconds: join at /join/qzxvwb, loading; 1 region(s) still hydrating: lists?code=eq.wolfpack"), { details: { screen, path: "/join/qzxvwb", phase: "loading", hydrating: ["lists?code=eq.wolfpack"] } });
		const missing = (status) => Object.assign(new Error(`${status} fetching https://app.test/shell/screens/_immutable-${"ab".repeat(32)}-join.html`), { name: "AssetMissing", url: `https://app.test/shell/screens/_immutable-${"ab".repeat(32)}-join.html`, status });
		const P = "/join/wolfpack";
		const table = [
			[P, "route:/join/wolfpack", "route::path"],
			[P, "a|/join/wolfpack", "a|:path"],
			[P, "->/join/wolfpack", "->:path"],
			[P, "“/join/wolfpack”", "“:path”"],
			[P, "blob:https://app.test/join/wolfpack", "blob:https://app.test/:path"],
			[P, "//app.test/join/wolfpack", "//app.test/:path"],
			[P, "wss://app.test/join/wolfpack", "wss://app.test/:path"],
			[P, "https://app.test:443/join/wolfpack", "https://app.test:443/:path"],
			[P, "https://user@app.test/join/wolfpack", "https://app.test/:path"],
			[P, "https:\\/\\/app.test\\/join\\/wolfpack", "https://app.test/:path"],
			[P, "HTTPS://APP.TEST/join/wolfpack", "HTTPS://APP.TEST/:path"],
			[P, "%2Fjoin%2Fwolfpack", ":path"],
			[P, "/join%2Fwolfpack", ":path"],
			[P, "/electric/v1/shape,/join/wolfpack", ":path"],
			[P, "/join/wolfpack,/shell/bundle.js", ":path"],
			[P, "/electric/../join/wolfpack", ":path"],
			[P, "/wolfpack?next=/", ":path"],
			[P, "//join/wolfpack", ":path"],
			[P, "and/or, 1 / 2 and </div>", "and/or, 1 / 2 and </div>"],
			[P, "a /a?b/ and /a?c/ end", "a :path and :path end"],
			[P, "lists?code=eq.x failed", "lists failed"],
			[P, "/shell/bundle.js:12:3 failed", "/shell/bundle.js:12:3 failed"],
			[P, "game 3f2b8c1e-5a4d-4e7b-9c60-1d2e3f4a5b6c over", "game :id over"],
			[P, `/shell/screens/_immutable-${hex}-join.html ok`, `/shell/screens/_immutable-${hex}-join.html ok`],
			[P, "/electric/v1/shape /auth/session /ofrep/v1/evaluate /e/api/1/envelope/ /x/b.mjs", "/electric/v1/shape /auth/session /ofrep/v1/evaluate /e/api/1/envelope/ /x/b.mjs"],
			[P, "https://js.stripe.com/v3/?x=1 failed", "https://js.stripe.com/v3/ failed"],
			[P, "asked app.test/join/wolfpack", "asked //app.test/:path"],
			[P, "503 GET https://app.test/crud/move?select=*&order=ply.asc,at.asc&table_id=eq.wolfpack: upstream down", "503 GET https://app.test/:path: upstream down"],
			[P, "crud/lists?select=id,name&code=eq.wolfpack", "crud/lists"],
			[P, "/join/a,wolfpack", ":path"],
			[P, "https://other.test/x?a=1;code=wolfpack", "https://other.test/x"],
			[P, "https://other.test/x,https://app.test/join/wolfpack", "https://other.test/x"],
			[P, "https://other.test/x#code=wolfpack", "https://other.test/x"],
			[P, "/x?filter[code]=wolfpack", ":path"],
			[P, "(https://app.test/join/wolfpack)", "(https://app.test/:path)"],
			[P, "x </div> and </join/wolfpack>", "x </div> and <:path>"],
			[P, "asked app.test:8443/join/wolfpack", "asked //app.test:8443/:path"],
			[P, "failed data:image/png;base64,AAAA more", "failed data: more"],
			[P, "/auth/%2e%2e/join/x", ":path"],
			[P, "a ??= b and lists?filter[code]=wolfpack ok", "a ??= b and lists ok"],
			[P, "x ".repeat(495) + "3f2b8c1e-5a4d-4e7b-9c60-1d2e3f4a5b6c", "x ".repeat(495) + ":id"],
			["/u/Jos%C3%A9", "no route for /u/José/wolfpack", "no route for :path"],
			["/u/%E5%B1%B1", "at /u/山田太郎", "at :path"],
			["/p", "retry ?lang=pt&code=x now", "retry  now", { search: "?lang=pt" }],
			["/p", "at ?wolfpack&x end", "at :query end", { search: "?wolfpack" }],
			["/p", "at #room-wolfpack end", "at :hash end", { hash: "#room" }],
			[P, "503 GET https://app.test/crud/player?name=eq.Ana%20O\u0027Brien: upstream down", "503 GET https://app.test/:path: upstream down"],
			[P, "503 GET https://app.test/crud/player?name=eq.James\u0027&code=eq.SECRET: down", "503 GET https://app.test/:path: down"],
			[P, "503 GET https://app.test/crud/player?name=like.*O\u0027*&code=eq.SECRET: down", "503 GET https://app.test/:path: down"],
			[P, "503 GET https://app.test/crud/player?name=eq.O\u0027%20SECRET: down", "503 GET https://app.test/:path: down"],
			[P, "503 GET https://app.test/crud/player?name=in.(O\u0027,SECRET): down", "503 GET https://app.test/:path): down"],
			[P, "/player/O\u0027Brien", ":path"],
			[P, "bare ?name=O\u0027&code=SECRET end", "bare  end"],
			[P, "\u0027/join/SECRET\u0027. gives", "\u0027:path\u0027. gives"],
			[P, "\u0027/join/SECRET\u0027,\u0027/join/SECRET2\u0027", "\u0027:path\u0027,\u0027:path\u0027"],
			[P, "import(\u0027/a/b.js\u0027): failed", "import(\u0027/a/b.js\u0027): failed"],
			[P, "can\u0027t open the player\u0027s page", "can\u0027t open the player\u0027s page"],
			[P, "failed data:text/plain,O\u0027Brien&code=SECRET more", "failed data: more"],
			[P, "x%2F\u0027y SECRET%2Fz\u0027 end", ":path :path\u0027 end"],
			[P, "\u0027https://other.test/x\u0027+\u0027/join/SECRET\u0027", "\u0027https://other.test/x\u0027"],
			[P, "\u0027https://app.test\u0027==\u0027https://app.test/join/SECRET\u0027", "\u0027https://app.test\u0027"],
			[P, "503 GET https://app.test/crud/player?name=eq.O\u0027\u0027Brien&code=eq.SECRET: down", "503 GET https://app.test/:path: down"],
			[P, "lists?name=eq.O\u0027\u0027Brien&code=eq.SECRET failed", "lists failed"],
			[P, "/player/O\u0027\u0027Brien&code=SECRET end", ":path end"],
			[P, "Did you mean \u0027/shell/a.js\u0027?", "Did you mean \u0027/shell/a.js\u0027?"],
			[P, "Did you mean \u0027/join/SECRET\u0027?", "Did you mean \u0027:path\u0027?"],
			[P, "Did you mean \u0027lists?a=1\u0027?", "Did you mean \u0027lists\u0027?"],
			[P, "fetch(\u0027lists?a=1\u0027) failed", "fetch(\u0027lists\u0027) failed"],
			[P, "see a%2Fb. and c%2fd) end", "see :path. and :path) end"],
			[P, "see c%2fd) end", "see :path) end"],
			[P, "GET https://user:pa\u0027ss@app.test/join/SECRET failed", "GET https://app.test/:path failed"],
			[P, "GET https://user:pa,ss@other.test/x failed", "GET https://other.test/x failed"],
			["/p", "at #it\u0027s\u0027SECRET", "at :hash", { hash: "#it" }],
			["/join/Ana%20Maria", "no route for /join/Ana Maria", "no route for :path"],
			["/%", "no route for /%", "no route for :path"],
			["/join/Jos%C3%A9", "no route for /join/José", "no route for :path"],
			["/elsewhere", "left /join/wolfpack, opening /join/other", "left :path, opening :path"],
			["/p", "at /p?invite=x #1 #130", "at :path :hash #130", { search: "?invite=x", hash: "#1" }],
		];
		let lateReads = 0;
		const late = Object.defineProperty(new Error("late"), "message", { get() { lateReads++; return "late"; } });
		const rowsOf = async () => {
			const bad = [];
			let n = 0;
			for (const [pathname, input, expected, extra] of table) {
				const got = await run(`row${n++}`, new Error(input), { via: "rejection", pathname, ...extra });
				if (got[0]?.[1] !== expected) bad.push([input, got[0]?.[1] ?? null, expected]);
			}
			return bad;
		};
		// What is thrown before the flag answers is held, then sent.
		const heldCase = await (async () => {
			sent.length = 0;
			const { handlers } = loaded("held", true, false, "/p", "", "");
			config.flag = "tracking";
			const realFetch = globalThis.fetch;
			globalThis.fetch = async (url, init) => {
				if (String(url).startsWith("/ofrep/")) {
					await new Promise((r) => setTimeout(r, 60));
					return { ok: true, status: 200, json: async () => ({ value: true }) };
				}
				return realFetch(url, init);
			};
			const { default: mount } = await import("./shell/errors.js?case=held");
			mount();
			handlers.unhandledrejection({ reason: new Error("thrown before the flag answers") });
			const before = sent.length;
			while (document.documentElement.dataset.errors !== "on") await new Promise((r) => setTimeout(r, 5));
			await new Promise((r) => setTimeout(r, 30));
			const result = [before, sent.map((e) => e.exception.values[0].value)];
			globalThis.fetch = realFetch;
			config.flag = "";
			return result;
		})();
		// The list of the release is read again when the list of the page changes.
		const refreshed = await (async () => {
			sent.length = 0;
			const { handlers } = loaded("refresh", true, false, "/p", "", "");
			let list = JSON.stringify({ imports: { "/a/b.png": "/a/b.png" }, screens: {} });
			globalThis.document.getElementById = (id) => id === "pronto-assets" ? { textContent: list } : null;
			const { default: mount } = await import("./shell/errors.js?case=refresh");
			mount();
			while (document.documentElement.dataset.errors !== "on") await new Promise((r) => setTimeout(r, 5));
			handlers.unhandledrejection({ reason: new Error("see /a/b.png") });
			list = JSON.stringify({ imports: {}, screens: {} });
			handlers.unhandledrejection({ reason: new Error("see /a/b.png again") });
			await new Promise((r) => setTimeout(r, 20));
			return sent.map((e) => e.exception.values[0].value);
		})();
		// A debug ID names the bundle of the newest frame, never an origin, a scheme or an eval.
		const images = await (async () => {
			loaded("images", true, false, "/p", "", "");
			const { debugImages, frames: framesOf } = await import("./shell/errors.js?case=images");
			const used = framesOf("Error\n    at https://app.test/shell/a.js:10:5\n    at https://app.test/join/wolfpack:3:3");
			return debugImages(used, {
				"Error\n    at https://app.test/shell/a.js:1:1\n    at https://app.test/shell/z.js:2:2": "id-a",
				"Error\n    at https://app.test:8443/join/wolfpack:3:3": "id-page",
			});
		})();
		const results = {
			rows: await rowsOf(),
			heldCase,
			refreshed,
			images,
			timeout: await run("timeout", timeout("join")),
			timeoutBoth: await run("both", timeout("join"), { twice: true }),
			timeoutRejection: await run("rejection", timeout("join"), { via: "rejection" }),
			aborted: await run("aborted", new DOMException("Navigation was aborted", "AbortError")),
			missing: await run("missing", missing(404)),
			gone: await run("gone", missing(410)),
			missingRejection: await run("missingRejection", missing(404), { via: "rejection" }),
			server: await run("server", new Error("503 fetching https://app.test/shell/screens/join.html")),
			unanswered: await run("unanswered", new Error("nothing answered https://app.test/shell/screens/join.css: Failed to fetch")),
			other: await run("other", new TypeError("secret detail wolfpack")),
			unlisted: await run("unlisted", timeout("wolfpack")),
			noList: await run("noList", timeout("join"), { listed: false }),
			dataRequest: await run("dataRequest", new Error("nothing answered https://app.test/electric/v1/shape?table=lists: Failed to fetch"), { via: "rejection" }),
			dataServer: await run("dataServer", new Error("503 fetching https://app.test/electric/v1/shape"), { via: "rejection" }),
			elsewhere: await run("elsewhere", new Error("boom"), { via: "rejection" }),
			noRoute: await run("noRoute", new Error("no route for /join/qzxvwb"), { via: "rejection" }),
			noRouteUrl: await run("noRouteUrl", new Error("no route for https://app.test/join/qzxvwb?x=1, then /join/qzxvwb."), { via: "rejection" }),
			longer: await run("longer", new Error("see /learn.html, /learn/x, /learned, /a/learn, /learn.js, /electric/v1/shape?code=x and /shell/screens/join.html"), { via: "rejection", pathname: "/learn" }),
			whole: await run("whole", new Error("no route for /learn"), { via: "rejection", pathname: "/learn" }),
			root: await run("root", new Error("no route for /"), { via: "rejection", pathname: "/" }),
			query: await run("query", new Error("nothing answered https://app.test/electric/v1/shape?table=lists&code=qzxvwb#h: Failed to fetch"), { via: "rejection" }),
			decoded: await run("decoded", new Error("no route for /join/José"), { via: "rejection", pathname: "/join/Jos%C3%A9" }),
			slashAdded: await run("slashAdded", new Error("no route for /join/wolfpack/"), { via: "rejection", pathname: "/join/wolfpack" }),
			slashPage: await run("slashPage", new Error("no route for /join/wolfpack"), { via: "rejection", pathname: "/join/wolfpack/" }),
			absoluteFile: await run("absoluteFile", new Error("asked https://app.test/join/wolfpack/state.json and app.test/join/wolfpack"), { via: "rejection", pathname: "/join/wolfpack" }),
			left: await run("left", new Error("left /join/wolfpack, opening /join/other"), { via: "rejection", pathname: "/elsewhere" }),
			split: await run("split", new Error("x ".repeat(495) + "/join/wolfpack/x"), { via: "rejection", pathname: "/elsewhere" }),
			search: await run("search", new Error("no route for /p?invite=x at #y"), { via: "rejection", pathname: "/p", search: "?invite=x", hash: "#y" }),
			relativeQuery: await run("relativeQuery", new Error("lists?code=eq.x failed, then board.js?v=2 and (lists?a=1) end"), { via: "rejection" }),
			apostrophe: await run("apostrophe", new Error("nothing answered https://other.test/x?name=O\u0027Brien&code=wolfpack: failed"), { via: "rejection" }),
			httpQuery: await run("httpQuery", new Error("nothing answered http://other.test/x?code=wolfpack#h: failed"), { via: "rejection" }),
			plain: await run("plain", new Error("and/or? Choose one (https://h.test/x?y=1) and /a?b/ vs /a?c/ ok"), { via: "rejection" }),
			stripe: await run("stripe", new Error("script https://js.stripe.com/v3/?x=1 failed"), { via: "rejection" }),
			viaError: await run("viaError", new Error("no route for /join/qzxvwb"), { via: "error" }),
			viaErrorPlain: await run("viaErrorPlain", undefined, { via: "error", event: { message: "x /join/qzxvwb", filename: "https://app.test/join/qzxvwb", lineno: 1, colno: 2 } }),
			viaErrorFrames: await run("viaErrorFrames", undefined, { via: "error", event: { message: "x", filename: "https://app.test/join/qzxvwb", lineno: 1, colno: 2 }, out: "frames" }),
			viaErrorScreen: await run("viaErrorScreen", missing(404), { via: "error" }),
			forbidden: await run("forbidden", new Error("403 fetching https://app.test/shell/screens/join.html"), { via: "rejection" }),
			frames: await run("frames", Object.assign(new Error("boom"), { stack: "Error: boom\n    at f (https://app.test/join/qzxvwb:1:2)\n    at g (https://app.test/shell/bundle.js:3:4)\n    at h (https://app.test/u/ana.maria:5:6)\n    at board.js:7:8\n    at k (https://js.stripe.com/v3/:9:1)\n    at m (https://app.test/shell/screens/join.html:2:2)" }), { via: "rejection", out: "frames" }),
			imgSrcset: await run("imgSrcset", undefined, { via: "error", event: { target: { localName: "img", getAttribute: () => null } } }),
			imgRelative: await run("imgRelative", undefined, { via: "error", event: { target: { localName: "img", getAttribute: (n) => n === "src" ? "x.png?code=wolfpack" : null } } }),
			imgRooted: await run("imgRooted", undefined, { via: "error", event: { target: { localName: "img", getAttribute: (n) => n === "src" ? "/img/a.png?code=wolfpack" : null } } }),
			linkOther: await run("linkOther", undefined, { via: "error", event: { target: { localName: "link", getAttribute: (n) => n === "href" ? "https://other.test/s.css?v=1" : null } } }),
			unansweredRejection: await run("unansweredRejection", new Error("nothing answered https://app.test/shell/screens/join.css: Failed to fetch"), { via: "rejection" }),
			server502: await run("server502", new Error("502 fetching https://app.test/shell/screens/join.html")),
			nameMasked: await run("nameMasked", Object.assign(new Error("x"), { name: "Failure /join/wolfpack" }), { via: "rejection" }),
			nameMaskedError: await run("nameMaskedError", Object.assign(new Error("x"), { name: "Failure /join/wolfpack" }), { via: "error" }),
			notTimeout: await run("notTimeout", Object.assign(new Error("something /join/qzxvwb"), { details: { screen: "join", phase: "x" } }), { via: "rejection" }),
			unprintable: await run("unprintable", Object.create(null), { via: "rejection" }),
			unreadable: await run("unreadable", undefined, { via: "error", event: { get message() { throw new Error("no"); } } }),
			many: await run("many", [...Array.from({ length: 25 }, (_, i) => new Error(`failure ${i}`)), late], { via: "rejection" }),
			lateReads,
			imgOther: await run("imgOther", undefined, { via: "error", event: { target: { localName: "img", getAttribute: (n) => n === "src" ? "https://cdn.other.test/avatar/ana.png?x=1" : null } } }),
			scriptOther: await run("scriptOther", undefined, { via: "error", event: { target: { localName: "script", getAttribute: (n) => n === "src" ? "https://cdn.other.test/a.js?v=1" : null } } }),
			scriptOwn: await run("scriptOwn", undefined, { via: "error", event: { target: { localName: "script", getAttribute: (n) => n === "src" ? "/shell/bundle.js?v=1" : null } } }),
			imgAvatar: await run("imgAvatar", undefined, { via: "error", event: { target: { localName: "img", getAttribute: (n) => n === "src" ? "/avatar/qzxvwb.png" : null } } }),
			imgProxied: await run("imgProxied", undefined, { via: "error", event: { target: { localName: "img", getAttribute: (n) => n === "src" ? "/img/insecure/avatar/plain/https://photos.example/a/TOKEN=s96-c" : null } } }),
			imgDirect: await run("imgDirect", undefined, { via: "error", event: { target: { localName: "img", getAttribute: (n) => n === "src" ? "https://photos.example/a/TOKEN=s96-c" : null } } }),
			imgData: await run("imgData", undefined, { via: "error", event: { target: { localName: "img", getAttribute: (n) => n === "src" ? "data:image/png;base64,AAAA" : null } } }),
			imgBlob: await run("imgBlob", undefined, { via: "error", event: { target: { localName: "img", getAttribute: (n) => n === "src" ? "blob:https://app.test/join/wolfpack" : null } } }),
			framesHost: await run("framesHost", Object.assign(new Error("boom"), { stack: "Error: boom\n    at a (https://app.test:8443/join/qzxvwb:1:2)\n    at b (wss://app.test/join/qzxvwb:1:1)\n    at c (https://APP.TEST/shell/bundle.js:3:4)\n    at d (blob:https://app.test/join/wolfpack:5:5)\n    at e (http://user@other.test/p/q.js:6:6)" }), { via: "rejection", out: "frames" }),
			framesRelativeQuery: await run("framesRelativeQuery", Object.assign(new Error("boom"), { stack: "Error: boom\n    at board.js?code=wolfpack:7:8" }), { via: "rejection", out: "frames" }),
			framesFirefoxName: await run("framesFirefoxName", Object.assign(new Error("boom"), { stack: "mount</result.then<@https://app.test/a.js:1:2" }), { via: "rejection", out: "functions" }),
			framesEval: await run("framesEval", undefined, { via: "error", event: { message: "x", filename: "eval at f (https://app.test/join/qzxvwb:1:2)", lineno: 1, colno: 2 }, out: "frames" }),
			framesNameTag: await run("framesNameTag", Object.assign(new Error("boom"), { stack: "Error: boom\n    at </join/wolfpack> (https://app.test/shell/bundle.js:1:2)\n    at mount</result.then< (https://app.test/shell/bundle.js:3:4)\n    at é</result< (https://app.test/shell/bundle.js:3:4)\n    at a/</b< (https://app.test/shell/bundle.js:3:4)\n    at foo(</join/wolfpack (https://app.test/shell/bundle.js:3:4)" }), { via: "rejection", out: "functions" }),
			framesFunction: await run("framesFunction", Object.assign(new Error("boom"), { stack: "Error: boom\n    at /join/wolfpack (https://app.test/shell/bundle.js:1:2)" }), { via: "rejection", out: "functions" }),
			queryRelative: await run("queryRelative", new Error("503 fetching /electric/v1/shape?code=qzxvwb"), { via: "rejection" }),
		};
		console.log(JSON.stringify(results));
	' | from json
	let origin = "https://app.test"
	check "a screen that passes the 15-second limit leaves one record: its name and kind, no message, no path, no filter" ($opens.timeout == [["ScreenError" "join: timeout" $origin 0]])
	check "the navigation's error and the page's rejection of one failure are one record" (($opens.timeoutBoth == $opens.timeout) and ($opens.timeoutRejection == $opens.timeout))
	check "a navigation a later click cancelled leaves none" ($opens.aborted == [])
	check "a missing file (404 or 410) is the kind missing, in the navigation or the rejection" (($opens.missing == [["ScreenError" "join: missing" $origin 0]]) and ($opens.gone == $opens.missing) and ($opens.missingRejection == $opens.missing))
	check "a server error and an unanswered file are their own kinds" (($opens.server == [["ScreenError" "join: server" $origin 0]]) and ($opens.unanswered == [["ScreenError" "join: unanswered" $origin 0]]))
	check "any other failure to open is the kind other, with no message or stack, its screen unknown" ($opens.other == [["ScreenError" "unknown: other" $origin 0]])
	check "a name that is not one of the page's own screens, or a page with no list, is unknown" (($opens.unlisted == [["ScreenError" "unknown: timeout" $origin 0]]) and ($opens.noList == $opens.unlisted))
	check "every record's address is the page's origin alone" (($opens | reject rows framesFirefoxName framesNameTag heldCase refreshed images framesRelativeQuery lateReads viaErrorFrames frames framesHost framesEval framesFunction | values | flatten | each {|r| $r | get 2 } | uniq) == [$origin])
	check "an error that names the page's own path whole has it as :path, a path on our own origin that is not safe is :path whatever it starts with, a script, a framework data path and a file of the release are kept, and / is kept" ((($opens.noRoute | get 0 | get 1) == "no route for :path") and (($opens.noRouteUrl | get 0 | get 1) == "no route for https://app.test/:path, then :path.") and (($opens.longer | get 0 | get 1) == "see :path, :path, :path, :path, /learn.js, /electric/v1/shape and /shell/screens/join.html") and (($opens.whole | get 0 | get 1) == "no route for :path") and (($opens.root | get 0 | get 1) == "no route for /"))
	check "the page's own path, however it is spelled, is :path: decoded, with a slash added or missing, in an address, without a scheme, a page left or being opened, split by the cut" ((($opens.decoded | get 0 | get 1) == "no route for :path") and (($opens.slashAdded | get 0 | get 1) == "no route for :path") and (($opens.slashPage | get 0 | get 1) == "no route for :path") and (($opens.absoluteFile | get 0 | get 1) == "asked https://app.test/:path and //app.test/:path") and (($opens.left | get 0 | get 1) == "left :path, opening :path") and (not (($opens.split | get 0 | get 1) | str contains "wolf")) and ((($opens.split | get 0 | get 1) | str length) <= 1000))
	check "the page's own query and hash are masked where a message holds them" (($opens.search | get 0 | get 1) == "no route for :path at :hash")
	check "a query is cut off a relative name and an address, and a message with no address is left alone (two regular expressions may merge)" ((($opens.relativeQuery | get 0 | get 1) == "lists failed, then board.js and (lists) end") and (($opens.httpQuery | get 0 | get 1) == "nothing answered http://other.test/x: failed") and (($opens.plain | get 0 | get 1) == "and/or? Choose one (https://h.test/x) and :path vs :path ok") and (($opens.stripe | get 0 | get 1) == "script https://js.stripe.com/v3/ failed"))
	check "an error of the error event takes the same masks, a plain message with a filename too" ((($opens.viaError | get 0 | get 1) == "no route for :path") and (($opens.viaErrorPlain | get 0 | get 1) == "x :path") and ($opens.viaErrorFrames == [["https://app.test"]]) and ($opens.viaErrorScreen == [["ScreenError" "join: missing" $origin 0]]))
	check "a 403 on a file of the release is a screen that failed to open, of the kind other" ($opens.forbidden == [["ScreenError" "join: other" $origin 0]])
	check "a frame on our origin keeps its path only for a script or a file of the release, a relative name stays as written, another origin's script keeps its path" ($opens.frames == [["https://app.test/shell/screens/join.html" "https://js.stripe.com/v3/" "board.js" "https://app.test" "https://app.test/shell/bundle.js" "https://app.test"]])
	check "a failed image or link is named by the address its element writes: none, as written without its query, rooted, or another origin's" ((($opens.imgSrcset | get 0 | get 1) == "Failed to load img") and (($opens.imgRelative | get 0 | get 1) == "Failed to load img :path") and (($opens.imgRooted | get 0 | get 1) == "Failed to load img :path") and (($opens.linkOther | get 0 | get 1) == "Failed to load link https://other.test/s.css"))
	check "every line of the rule, as a row of page, input and exact output" ($opens.rows == [])
	check "a failed image on our origin that names another site in its path sends nothing of the path, one straight from that site sends its origin alone" ((($opens.imgProxied | get 0 | get 1) == "Failed to load img :path") and (($opens.imgDirect | get 0 | get 1) == "Failed to load img https://photos.example"))
	check "a failed load: another host's image is its origin, a script keeps its path, ours only when safe, data: and blob: their scheme" ((($opens.imgOther | get 0 | get 1) == "Failed to load img https://cdn.other.test") and (($opens.scriptOther | get 0 | get 1) == "Failed to load script https://cdn.other.test/a.js") and (($opens.scriptOwn | get 0 | get 1) == "Failed to load script https://app.test/shell/bundle.js") and (($opens.imgAvatar | get 0 | get 1) == "Failed to load img :path") and (($opens.imgData | get 0 | get 1) == "Failed to load img data:") and (($opens.imgBlob | get 0 | get 1) == "Failed to load img blob:"))
	check "a frame on our host with a port or another scheme or case is judged as ours, blob: is its scheme, eval is <eval>, a function name is masked" (($opens.framesHost == [["http://other.test/p/q.js" "blob:" "https://app.test/shell/bundle.js" "https://app.test" "https://app.test"]]) and ($opens.framesEval == [["<eval>"]]) and ($opens.framesFunction == [[":path"]]))
	check "the error's name is masked, and a 503 or a 502 is a server error, a 403 not" ((($opens.nameMasked | get 0 | first 2) == ["Failure :path" "x"]) and (($opens.nameMaskedError | get 0 | first 2) == ["Failure :path" "x"]) and ($opens.server502 == [["ScreenError" "join: server" $origin 0]]))
	check "without the Navigation API a file nothing answered is a screen that failed to open" ($opens.unansweredRejection == [["ScreenError" "join: unanswered" $origin 0]])
	check "a timeout needs the shell's own words, the reporter never throws, and stops at twenty events" ((($opens.notTimeout | get 0 | first 2) == ["Error" "something :path"]) and (($opens.unprintable | get 0 | first 2) == ["UnhandledRejection" "[unprintable]"]) and ($opens.unreadable == []) and (($opens.many | length) == 20) and ($opens.lateReads == 0))
	check "what is thrown before the flag answers is held, then sent" ($opens.heldCase == [0 ["thrown before the flag answers"]])
	check "the release's list is read again when the page's list changes" ($opens.refreshed == ["see /a/b.png" "see :path again"])
	check "a debug ID names the newest frame's bundle, not an origin" ($opens.images == [{type: "sourcemap", code_file: "https://app.test/shell/a.js", debug_id: "id-a"}])
	check "a Firefox function name with a slash after < is left as it is" ($opens.framesFirefoxName == [["mount</result.then<"]])
	check "a slash after < is kept in a function name only after a letter, a digit or one of _$/])" ($opens.framesNameTag == [["foo(<:path" "a/</b<" "é</result<" "mount</result.then<" "<:path>"]])
	check "a relative frame keeps no query" ($opens.framesRelativeQuery == [["board.js"]])
	check "an address in a message loses its query and hash" ((($opens.query | get 0 | get 1) == "nothing answered https://app.test/electric/v1/shape: Failed to fetch") and (($opens.queryRelative | get 0 | get 1) == "503 fetching /electric/v1/shape"))
	check "a failed data request, and any other error, keep their own record" ((($opens.dataRequest | get 0 | first 2) == ["Error" "nothing answered https://app.test/electric/v1/shape: Failed to fetch"]) and (($opens.dataServer | get 0 | first 2) == ["Error" "503 fetching https://app.test/electric/v1/shape"]) and (($opens.elsewhere | get 0 | first 2) == ["Error" "boom"]))

	cd -
	rm --recursive $dir

	# Apps commit this export. An equivalent CUE embedding can reorder the keys and dirty their gates.
	let cases = ^cue export ./errors -e _sc | from json
	check "default scenarios keep their export order" (($cases | columns) == [error_tracking error_tracking_tester])
	check "the local case keeps its field order" (($cases.error_tracking | columns) == [accepts flags actors steps])
	check "the tester case keeps its field order" (($cases.error_tracking_tester | columns) == [accepts flags production actors steps])
	for scenario in ($cases | values) {
		check "the step flag stays last" ($scenario.steps | all {|step| ($step | columns | last) == "flag" })
	}

	# Match the actual envelope format with the scenario driver's dot-all JavaScript regexp.
	let steps = ^cue export ./errors -e _reports.error_reports.steps | from json
	let matches = ^deno eval --no-config '
		const sent = new RegExp(Deno.args[0], "s");
		const id = crypto.randomUUID();
		const body = (value, extra = {}, url = "https://example.com") => "{}\n{}\n" + JSON.stringify({release: "abcdef123456", value, ...extra, request: {url}});
		const clean = "scenario-throw-:id";
		console.log(JSON.stringify([body(clean, {debug_id: id}), body("unrelated"), body("scenario-throw-" + id), body(clean, {leak: id}), body(clean, {}, "https://example.com/join/x")].map(s => sent.test(s))));
	' $steps.1.response.sent | from json
	check "the POST matches only the redacted error with the origin alone as its address, allowing source map IDs" ($matches == [true false false false false])
	check "the stand-in must keep the redacted message and no run UUID" ('"value":"scenario-throw-:id"' in $steps.2.http.expect.has and '{run}' in $steps.2.http.expect.lacks)

	# The schema's rules, each by a spec that breaks it.
	check "a key is 32 hex digits" (refused "package errors\nx: #Errors & {project: 1, key: \"abc\"}\n")
	check "a project is not negative" (refused "package errors\nx: #Errors & {project: -1}\n")
	check "an upstream is https" (refused "package errors\nx: #Errors & {upstream: \"http://errors.example.com\"}\n")
	check "the detail flag is not the reporter's" (refused "package errors\nx: #Errors & {detailFlag: \"error_tracking\"}\n")
	check "object detail needs a separate flag" (refused "package errors\nx: #Errors & {detailFlag: \"detail\", objectDetailFlag: \"detail\"}\n")
	check "the prefix is a path" (refused "package errors\nx: #Errors & {prefix: \"e\"}\n")
	check "a spec of a project and a key is fine" (not (refused "package errors\nx: #Errors & {project: 1, key: \"921d1ab3ed184f91867663937ab0002f\", upstream: \"https://errors.example.com\"}\n"))
}
