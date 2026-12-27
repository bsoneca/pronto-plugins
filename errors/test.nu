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
	check "a path's id-like segments (uuid, number, hex, token, with a file extension or params) are replaced, in a frame's file too, words are kept" ($old.paths == ["/player/:id" "/table/:id" "/game/:id" "/p/:id" "/" "/lobby/online" "/v2/games" "/player/Ana" "/pt-br/player/:id" "/img/avatar/s3://b/:id/:id" "/p/:id" "/room/:id" "/p/:id" "/about" "/privacy"] and $old.bare == ["https://h"])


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
		const loaded = (name, listed, withNavigation, pathname) => {
			const handlers = {};
			globalThis.addEventListener = (type, fn) => { handlers[type] = fn; };
			globalThis.location = { origin: "https://app.test", pathname, href: "https://app.test" + pathname };
			globalThis.document = { documentElement: { dataset: {} }, getElementById: (id) => id === "pronto-assets" && listed ? { textContent: assets } : null };
			const navigation = withNavigation ? new EventTarget() : undefined;
			Object.defineProperty(globalThis, "navigation", { configurable: true, value: navigation });
			return { handlers, navigation };
		};
		const run = async (name, error, { listed = true, via = "navigation", twice = false, pathname = "/join/qzxvwb" } = {}) => {
			sent.length = 0;
			const { handlers, navigation } = loaded(name, listed, via !== "rejection", pathname);
			const { default: mount } = await import(`./shell/errors.js?case=${name}`);
			mount();
			while (document.documentElement.dataset.errors !== "on") await new Promise((r) => setTimeout(r, 5));
			const fail = () => navigation.dispatchEvent(Object.assign(new Event("navigateerror"), { error }));
			if (via === "navigation") fail();
			if (via === "rejection" || twice) handlers.unhandledrejection({ reason: error });
			if (twice) fail();
			await new Promise((r) => setTimeout(r, 20));
			return sent.map((e) => [e.exception.values[0].type, e.exception.values[0].value, e.request.url, e.exception.values[0].stacktrace.frames.length]);
		};
		const timeout = (screen) => Object.assign(new Error("screen navigation timed out after 15 seconds: join at /join/qzxvwb, loading; 1 region(s) still hydrating: lists?code=eq.wolfpack"), { details: { screen, path: "/join/qzxvwb", phase: "loading", hydrating: ["lists?code=eq.wolfpack"] } });
		const missing = (status) => Object.assign(new Error(`${status} fetching https://app.test/shell/screens/_immutable-${"ab".repeat(32)}-join.html`), { name: "AssetMissing", url: `https://app.test/shell/screens/_immutable-${"ab".repeat(32)}-join.html`, status });
		const results = {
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
			longer: await run("longer", new Error("see /learn.html, /learn/x, /learned and /a/learn"), { via: "rejection", pathname: "/learn" }),
			whole: await run("whole", new Error("no route for /learn"), { via: "rejection", pathname: "/learn" }),
			root: await run("root", new Error("no route for /"), { via: "rejection", pathname: "/" }),
			query: await run("query", new Error("nothing answered https://app.test/electric/v1/shape?table=lists&code=qzxvwb#h: Failed to fetch"), { via: "rejection" }),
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
	check "every record's address is the page's origin alone" (($opens | values | flatten | each {|r| $r | get 2 } | uniq) == [$origin])
	check "an error that names the page's own path whole has it as :path, a longer path or a file that only starts the same is kept, and / is kept" ((($opens.noRoute | get 0 | get 1) == "no route for :path") and (($opens.noRouteUrl | get 0 | get 1) == "no route for https://app.test/:path, then :path.") and (($opens.longer | get 0 | get 1) == "see /learn.html, /learn/x, /learned and /a/learn") and (($opens.whole | get 0 | get 1) == "no route for :path") and (($opens.root | get 0 | get 1) == "no route for /"))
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
		const body = (value, extra = {}) => "{}\n{}\n" + JSON.stringify({release: "abcdef123456", value, ...extra, request: {url: "https://example.com/"}});
		const clean = "scenario-throw-:id";
		console.log(JSON.stringify([body(clean, {debug_id: id}), body("unrelated"), body("scenario-throw-" + id), body(clean, {leak: id})].map(s => sent.test(s))));
	' $steps.1.response.sent | from json
	check "the POST matches only the redacted error, allowing source map IDs" ($matches == [true false false false])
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
