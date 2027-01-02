// The flags watch's read of an app's exports (devflow/flags.ts exportOf): the expression is exported in a fresh clone of the
// app, and a modular app builds its modules first — `modules/build.nu` writes each module's exports to gitignored paths the
// app's own CUE reads, so without it the export fails on a file that is not there.
// tests/unit/devflow_flags.js runs exportOf on a temporary app under a fake Run that logs every call (see its header).

cases: "a modular dir builds once before its exports": {
	suite: "devflow"
	steps: [
		{call: "flagsexport.buildRuns", args: [{modules: true, calls: 2}], holds: {error: null}, why: "the same app exported twice in one run: the build is not run again for the second export"},
		{get: "calls", expect: ["saytw --script tools.nu nu modules/build.nu dir", "cue export . -e flags --out json dir", "cue export . -e flags --out json dir"], why: "one build, in the app, ahead of the first cue: the exports read what it wrote"},
	]
}

cases: "a dir without modules build.nu builds nothing": {
	suite: "devflow"
	steps: [
		{call: "flagsexport.buildRuns", args: [{calls: 1}], holds: {error: null, calls: ["cue export . -e flags --out json dir"]}, why: "an app with no modules has no build: only its own cue export runs"},
		{get: "value", holds: {url: null}, why: "the export itself, as the watch reads it"},
	]
}

cases: "a failing modules build throws its last stderr line": {
	suite: "devflow"
	steps: [
		{call: "flagsexport.buildRuns", args: [{modules: true, fail: "error: econ.gold missing\n  spec/gold.cue: reads _econ.gold"}], holds: {calls: ["saytw --script tools.nu nu modules/build.nu dir"]}, why: "the app is not read with exports half written: no cue export runs after a build that failed"},
		{get: "error", matches: "^modules build in .*: spec/gold.cue: reads _econ.gold$"},
	]
}
cases: "a failing modules build names nu's boxed message, not the box": {
	suite: "devflow"
	steps: [
		{call: "flagsexport.buildRuns", args: [{modules: true, fail: "Error: nu::shell::error\n\n  x module economy: boom\n   ,-[modules/build.nu:12:5]\n 12 |     error make {msg: $\"module ($m): boom\"}\n    `----\n"}], holds: {calls: ["saytw --script tools.nu nu modules/build.nu dir"]}},
		{get: "error", matches: "^modules build in .*: module economy: boom$", why: "nu's error make ends its stderr with the box's border; the message is the line it marks with x"},
	]
}

cases: "the app's modules build runs on the app's own sayt, not devflow's": {
	suite: "devflow"
	steps: [
		{call: "flagsexport.appEnvUnder", args: [{SAYT_VERSION: "v0.44.1"}], expect: {home: true, SAYT_VERSION: null}, why: "devflow runs under pronto-plugins' saytw, which exports SAYT_VERSION=v0.44.1; the app's saytw would take it over its own pin and refuse it for want of its digest"},
	]
}

cases: "the app's modules build resolves its own mise without inheriting launcher trust": {
	suite: "devflow"
	steps: [{
		call: "flagsexport.appEnvUnder"
		args: [{
			PATH: "/tools:/data/installs/deno/1/bin:/cache/sayt/mise-v1:/usr/bin"
			SAYT_MISE_BIN: "/cache/sayt/mise-v1/mise"
			MISE_DATA_DIR: "/data"
			MISE_CACHE_DIR: "/cache"
			MISE_GITHUB_TOKEN: "fixture"
			MISE_TRUSTED_CONFIG_PATHS: "/plugin"
			"__MISE_DIFF": "plugin"
		}]
		expect: {home: true, PATH: "/tools:/usr/bin", SAYT_MISE_BIN: null, MISE_DATA_DIR: "/data", MISE_CACHE_DIR: "/cache", MISE_GITHUB_TOKEN: "fixture", MISE_TRUSTED_CONFIG_PATHS: "dir", "__MISE_DIFF": null}
		why: "the app must use its own mise while sharing installed tools and downloads; the launcher's trust (the plugin's checkout) is dropped, and only the clone itself is trusted"
	}]
}

cases: "the clone is trusted by whichever mise a shim runs, and nothing wider": {
	suite: "devflow"
	steps: [
		{call: "flagsexport.trustedPaths", args: [null, true], holds: {build: "clone", cue: "clone", buildPinned: true, cuePinned: true}, why: "an app whose pinned CUE is installed (every app today) gets the pin first on the PATH and the clone trusted: the shims point at whichever mise reshimmed last, and an older one refuses the fresh clone's .mise.toml (PRONTO-4351); the clone's root, not the app's folder"},
		{call: "flagsexport.trustedPaths", args: ["/caller", true], holds: {build: "clone", cue: "/caller:clone", buildPinned: true, cuePinned: true}, why: "the app's build never inherits the launcher's trust (the caller's checkout); the cue export keeps what the caller trusts and adds the clone"},
		{call: "flagsexport.trustedPaths", args: [null, false], holds: {build: "clone", cue: "clone", buildPinned: false, cuePinned: false}, why: "an app with no installed pin keeps the caller's own cue and still trusts the clone"},
		{call: "flagsexport.trustedPaths", args: ["/caller", false], holds: {build: "clone", cue: "/caller:clone", buildPinned: false, cuePinned: false}},
	]
}

cases: "the pending flags' cases are what pronto-flags says a flip of each is met with": {
	suite: "devflow"
	steps: [
		{call: "flagsexport.casesRead", args: ["[{\"flag\":\"a\",\"flip\":\"unit only\"},{\"flag\":\"b\",\"flip\":\"production\"},{\"flag\":\"c\",\"flip\":\"waived\"}]", ["a", "b", "c", "gone"]], holds: {calls: ["pronto-flags cases dir --json"]}, why: "the watch asks the one tool that pushes, not a rule of its own"},
		{get: "value", expect: {a: "unit only", b: "production", c: "waived", gone: null}, why: "a flag that pronto-flags does not list is unknown, never none"},
	]
}

cases: "cases pronto-flags cannot read are unknown, not none": {
	suite: "devflow"
	steps: [
		{call: "flagsexport.casesRead", args: ["", ["a"], false], expect: {value: {a: null}, calls: ["pronto-flags cases dir --json"]}, why: "an app that needs its generate step: the line says ?, never a flag with no cases"},
	]
}

cases: "the pending-flags line says what push says of each flag's cases": {
	suite: "devflow"
	steps: [
		{call: "flagcases.pendingLine", args: [[{app: "brawl-chess", flag: "ads", age: "3d", cases: "production"}, {app: "studio", flag: "a", age: "1d", cases: "waived"}, {app: "studio", flag: "b", age: "?", cases: "unit only"}, {app: "studio", flag: "c", age: "?", cases: "scenario only"}, {app: "studio", flag: "d", age: "?", cases: "none"}, {app: "aprende", flag: "e", age: "?", cases: null}]], expect: "pending flags: brawl-chess/ads (3d, cases: production) | studio/a (1d, cases: waived) | studio/b (?, cases: unit only (push refuses)) | studio/c (?, cases: no production scenario (push refuses)) | studio/d (?, cases: none (push refuses)) | aprende/e (?, cases: ?)", why: "only a production scenario or the owner's waiver reads as a flag push accepts; unit cases alone read unit only, as push's production check refuses them; unknown cases read ?, never none"},
		{call: "flagcases.pendingLine", args: [[], true, [{app: "brawl-chess", flag: "seek_notify"}]], expect: "pending flags: none new; drift: brawl-chess/seek_notify live=true spec=false", why: "the none-new and drift parts read as in flow.js pendingLine"},
	]
}

cases: "a pending flag takes the verdict of its own app and name": {
	suite: "devflow"
	steps: [
		{call: "flagcases.withVerdicts", args: [[{app: "studio", flag: "a", cases: false}, {app: "studio", flag: "b", cases: true}, {app: "coach", flag: "a", cases: null}, {app: "gone", flag: "x", cases: false}], [{app: "studio", cases: {a: "unit only", b: "production"}}, {app: "coach", cases: {a: "production"}}]], expect: [{app: "studio", flag: "a", cases: "unit only"}, {app: "studio", flag: "b", cases: "production"}, {app: "coach", flag: "a", cases: "production"}, {app: "gone", flag: "x", cases: null}], why: "the same flag name in two apps keeps each app's verdict; one nobody read is unknown"},
	]
}

// `flags --new` across runs (devflow/flags.ts watchFlags): what an app could not be read for is still known when it is back.
// tests/unit/devflow_flags.js newRounds runs the watch once per round on stand-ins and a temporary state folder.
cases: "an app unavailable for one run reports nothing new when it is back": {
	suite: "devflow"
	steps: [
		{call: "flagsexport.newRounds", args: [[{shop: {a: "pending", b: "drift"}}, {shop: {flags: {a: "pending", b: "drift"}, status: 502}}, {shop: {a: "pending", b: "drift"}}]]},
		{get: "reported", expect: [["pending:shop/a", "drift:shop/b"], [], []], why: "pending and drift both, the outage being production answering 502: the run it was unavailable reports none, and the run it is back reports none again"},
	]
}

cases: "a flag added while the app was unavailable is new when it is back": {
	suite: "devflow"
	steps: [
		{call: "flagsexport.newRounds", args: [[{shop: {a: "pending"}}, {shop: null}, {shop: {a: "pending", c: "pending", d: "drift"}}]]},
		{get: "reported", expect: [["pending:shop/a"], [], ["pending:shop/c", "drift:shop/d"]], why: "only what the first read never saw"},
	]
}

cases: "a flag that leaves a read app and returns is reported again": {
	suite: "devflow"
	steps: [
		{call: "flagsexport.newRounds", args: [[{shop: {a: "pending"}}, {shop: {}}, {shop: {a: "pending"}}]]},
		{get: "reported", expect: [["pending:shop/a"], [], ["pending:shop/a"]], why: "the app was read in the middle run and had no such flag: leaving is real"},
	]
}

cases: "an app unavailable for several runs in a row keeps what was known": {
	suite: "devflow"
	steps: [
		{call: "flagsexport.newRounds", args: [[{shop: {a: "pending", b: "drift"}}, {shop: null}, {shop: null}, {shop: null}, {shop: {a: "pending", b: "drift", e: "pending"}}]]},
		{get: "reported", expect: [["pending:shop/a", "drift:shop/b"], [], [], [], ["pending:shop/e"]]},
	]
}

cases: "one app unavailable changes nothing for the others": {
	suite: "devflow"
	steps: [
		{call: "flagsexport.newRounds", args: [[{shop: {a: "pending"}, blog: {x: "pending"}}, {shop: null, blog: {x: "pending", y: "pending"}}, {shop: {a: "pending"}, blog: {}}, {shop: {a: "pending"}, blog: {x: "pending"}}]]},
		{get: "reported", expect: [["pending:blog/x", "pending:shop/a"], ["pending:blog/y"], [], ["pending:blog/x"]], why: "blog's own flags are reported by blog's own reads while shop is out; blog leaving and returning is reported; shop's a stays known"},
	]
}

cases: "a flag leaves a read app while another app is unavailable": {
	suite: "devflow"
	steps: [
		{call: "flagsexport.newRounds", args: [[{shop: {a: "pending"}, shop2: {x: "pending"}}, {shop: null, shop2: {}}, {shop: {a: "pending"}, shop2: {x: "pending"}}]]},
		{get: "reported", expect: [["pending:shop/a", "pending:shop2/x"], [], ["pending:shop2/x"]], why: "shop2 was read in the middle run and had no flag: x is reported again, while shop's a, kept for the run it was out, is not (and shop2 is no prefix match of shop)"},
	]
}
