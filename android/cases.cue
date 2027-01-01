package android

import "github.com/bsoneca/pronto-plugins/native"

// The JVM unit cases of the host's native code (Fill.kt, Ask in Fill.kt, SealedStore.kt's Seal, Unlock.kt), as data:
// the inputs and what each must give, refusals included. Exported to every app as app/src/test/resources/android_cases.json
// (host.cue); each Kotlin test class is a loop that reads it and calls the native code, so a case is added here, never in Kotlin.
// A byte is a hex pair; a SHA-256 of a one-byte certificate is written out.

_sha: {
	"01": "4bf5122f344554c53bde2ebb8cd2b7e3d1600ad631c385a5d7cce23c7785459a"
	"02": "dbc1b4c900ffe48d575b5da5c638040125f65db0fe3e24494b76ea986457d986"
}

#Field: {
	id:         string
	domain?:    string | null
	scheme?:    string
	hints?: [...string]
	inputType?: int
	htmlType?:  string
	htmlName?:  string
}

_cases: {
	launch: {
		verifier: "79041984310a08ce31c092224cdfab171a97f46c496b8c7452b290cb19ab98d9"
		requests: [
			{why: "a request without a secret is refused even from adb", uid: 2000, allowed: false},
			{why: "a different run", uid: 2000, secret: "other", allowed: false},
			{why: "an app is not adb", uid: 10042, secret: "scenario-test", allowed: false},
			{why: "adb and this run", uid: 2000, secret: "scenario-test", allowed: true},
		]
		configured: "https://app.example"
		bases: [
			{requested: "https://app.example", allowed: true},
			{requested: "https://localhost:33100", allowed: true},
			{requested: "https://10.0.2.2:33100", allowed: true},
			{requested: "https://other.example", allowed: false},
			{requested: "https://localhost:33100@other.example", allowed: false},
			{requested: "https://localhost:65536", allowed: false},
			{requested: "http://localhost:33100", allowed: false},
		]
		actor: "one"
		pins: [
			{why: "first release launch", actor: "me", driven: false, configured: true, want: "me"},
			{why: "same release origin", original: "scope", actor: "me", driven: false, configured: true, want: "me"},
			{why: "new packaged origin", original: "old", actor: "me", driven: false, configured: true, want: "scope"},
			{why: "different base cannot claim the pin", actor: "me", driven: false, configured: false, want: "scope"},
			{why: "driven build", actor: "me", driven: true, configured: true, want: "scope"},
			{why: "different actor", actor: "other", driven: false, configured: true, want: "scope"},
		]
		scoped: "scope"
		partitions: [
			{base: "https://APP.example:443/", actor: "one", same: true},
			{base: configured, actor: "two", same: false},
			{base: "https://app.example:444", actor: "one", same: false},
			{base: "https://other.example", actor: "one", same: false},
			{base: "http://app.example:443", actor: "one", same: false},
		]
	}

	// OpenPolicy.allows(url, own) (TerminalEngine.kt): where __native_open may hand an address; the one list is native/bridges.cue's.
	open: native.open.cases

	// RandomPolicy.bytes(count, random) (TerminalEngine.kt): how many bytes __native_random gives; the one list is native/bridges.cue's.
	random: native.random.cases

	// DeviceLog.line(driven, level, text) (TerminalEngine.kt): what the device's log holds of a console line, null for nothing.
	deviceLog: [
		{why: "a debug or rehearsal build has the page's words", driven: true, level: "warn", text: "a b", want: "warn: a b"},
		{why: "a release says an error was logged, never its text", driven: false, level: "error", text: "409 PATCH /crud/note: typed by a person", want: "error: the page logged one (a debug build shows its text)"},
		{why: "a release has no other line", driven: false, level: "info", text: "a b", want: null},
	]

	// BodyText.of(body) (TerminalEngine.kt): a response's body as text; null, so it goes to the page as base64, when it is not UTF-8.
	bodies: [
		{why: "text is text, accents and all", body: "7b22c3a9227d", want: "{\"é\"}"},
		{why: "no body is empty text", body: "", want: ""},
		{why: "a PDF's binary comment is not text", body: "255044460ae2e3cfd3", want: null},
		{why: "a character cut short is not text", body: "61c3", want: null},
	]

	// Signer.tokens(current, past): the current signer first, then each certificate it rotated from.
	signer: [
		{why: "the current signer first, then each it rotated from", current: ["02"], past: ["01"], want: [_sha["02"], _sha["01"]]},
		{why: "several signers join in a fixed order", current: ["01", "02"], past: [], want: ["\(_sha["01"])+\(_sha["02"])"]},
		{why: "several signers join in a fixed order, whatever order the platform lists them", current: ["02", "01"], past: [], want: ["\(_sha["01"])+\(_sha["02"])"]},
		{why: "no certificates, no tokens", current: [], past: [], want: []},
	]

	// Fill.probe(package, field): what is asked about. A non-browser app's WebView domain is not trusted; plain http gets nothing.
	probe: [
		{why: "a domain counts from a browser, lowercased and without its port", package: "com.android.chrome", field: #Field & {id: "p", domain: "Login.Example.com:443", scheme: "https"}, want: {kind: "web", target: "login.example.com"}},
		{why: "a domain from a non-browser app is the app", package: "com.evil.app", field: #Field & {id: "p", domain: "example.com", scheme: "https"}, want: {kind: "app", target: "com.evil.app"}},
		{why: "no domain is the app", package: "com.example.app", field: #Field & {id: "p", scheme: "https"}, want: {kind: "app", target: "com.example.app"}},
		{why: "an empty domain is the app, even in a browser", package: "com.android.chrome", field: #Field & {id: "p", domain: "", scheme: "https"}, want: {kind: "app", target: "com.android.chrome"}},
		{why: "a plain http page gets nothing: anyone on the network could have written its form", package: "com.android.chrome", field: #Field & {id: "p", domain: "bank.com", scheme: "http"}, want: null},
	]

	// Fill.targets(fields): which field takes the username and which the password. inputType 1 is text, 129 text-password.
	targets: [
		{why: "an ad frame on bank.com is not bank.com: its field never takes the username", fields: [
			#Field & {id: "ad", domain: "ads.example.net", hints: ["username"]},
			#Field & {id: "p", domain: "bank.com", htmlType: "password"},
		], want: {username: null, password: "p"}},
		{why: "hints and types name the fields", fields: [
			#Field & {id: "search", inputType: 1},
			#Field & {id: "email", hints: ["emailAddress"]},
			#Field & {id: "pass", inputType: 129},
		], want: {username: "email", password: "pass"}},
		{why: "an html name and type name them too", fields: [
			#Field & {id: "u", htmlName: "login"},
			#Field & {id: "p", htmlType: "password"},
		], want: {username: "u", password: "p"}},
		{why: "an unmarked username is the text field right before the password", fields: [
			#Field & {id: "a"}, #Field & {id: "b"}, #Field & {id: "p", hints: ["password"]}, #Field & {id: "c"},
		], want: {username: "b", password: "p"}},
		{why: "no password, no targets", fields: [#Field & {id: "a"}, #Field & {id: "b"}], want: {username: null, password: null}},
	]

	// The ask over JSON, as both modes make it, against this contract.
	ask: {
		contract: {handler: "match", reads: ["login", "probe", "candidate"], probe: "probe", candidate: "candidate", vault: "login", title: "title", username: "username", secret: "secret", signer: "signer", signers: "signers"}
		// Ask.stated: what the handler is told.
		stated: [
			{why: "the probe is stated with its signers and no candidates", probe: {kind: "app", target: "com.bank"}, signers: ["aa+bb", "cc"], want: {id: "probe", kind: "app", target: "com.bank", signers: "aa+bb,cc", candidates: 0}},
			{why: "a site states no signers", probe: {kind: "web", target: "bank.com"}, signers: [], want: {id: "probe", kind: "web", target: "bank.com", signers: "", candidates: 0}},
		]
		// Ask.picks: the candidates put, in the handler's order; anything else in the reply is not a pick.
		picks: [
			{why: "the candidates put, in the handler's order", reply: {updates: [
				{op: "put", entity: "candidate", id: "b"},
				{op: "put", entity: "login", id: "x"},
				{op: "delete", entity: "candidate", id: "c"},
				{op: "put", entity: "candidate", id: "a"},
			]}, want: ["b", "a"]},
			{why: "a reply with no updates picks nothing", reply: {}, want: []},
		]
		// Ask.pins: only an unpinned app login is pinned, to the current signer.
		pins: [
			{why: "an unpinned app login is pinned to the current signer, a pinned one is left", probe: {kind: "app", target: "com.bank"}, signers: ["now", "before"], rows: [{id: "1"}, {id: "2", signer: "old"}], want: [{op: "patch", id: "1", signer: "now"}]},
			{why: "a site pins nothing", probe: {kind: "web", target: "bank.com"}, signers: ["now"], rows: [{id: "1"}], want: []},
			{why: "an app with no signers pins nothing", probe: {kind: "app", target: "com.bank"}, signers: [], rows: [{id: "1"}], want: []},
		]
	}

	// Seal (SealedStore.kt) over a software key: AES-256/GCM, a fresh nonce, the value's address as associated data. A blob is
	// 12 nonce bytes, the ciphertext and a 16-byte tag. Each case names its check; `plain` is the text sealed at actor/ns/key.
	seal: {
		plain: "ana 41s"
		address: {actor: "guest", ns: "device", key: "best"}
		cases: [
			{check: "opens", why: "a sealed value opens to what was sealed"},
			{check: "shape", why: "the blob is nonce, ciphertext, tag, and hides the value", size: 12 + 7 + 16, absent: "ana"},
			{check: "freshNonce", why: "every seal uses a fresh nonce", nonce: 12},
			{check: "otherAddress", why: "another actor's address is refused", address: {actor: "someone", ns: "device", key: "best"}},
			{check: "otherAddress", why: "another key's address is refused", address: {actor: "guest", ns: "device", key: "other"}},
			{check: "otherAddress", why: "another namespace's address is refused", address: {actor: "guest", ns: "session", key: "best"}},
			{check: "flipped", why: "a flipped byte, anywhere in the blob, is refused"},
			{check: "otherKey", why: "another key refuses it"},
			{check: "truncated", why: "a blob shorter than a nonce and a tag is refused", bytes: 5},
		]
	}

	// Unlock (Unlock.kt): the wrap of the data key under a software key; the data is 32 bytes counting up from 0.
	unlock: {
		bytes: 32
		wrap: [
			{check: "roundtrip", why: "a wrapped key unwraps to the same key, an AES key"},
			{check: "shape", why: "the wrap is nonce, sealed key, tag, and hides the key", size: 12 + 32 + 16},
			{check: "otherKey", why: "another wrapping key is refused"},
			{check: "flipped", why: "a flipped byte, anywhere in the wrap, is refused"},
			{check: "decryptor", why: "27 bytes is too short for a nonce and a tag: no decryptor", bytes: 27, has: false},
			{check: "decryptor", why: "28 bytes is the shortest that has one", bytes: 28, has: true},
		]
		// Unlock.state(rows, wrapped): rows with no wrapped key are lost, never fresh. wrapped is the byte count, or null.
		state: [
			{why: "nothing kept is fresh", rows: false, wrapped: null, want: "FRESH"},
			{why: "rows with no wrapped key are lost, never fresh", rows: true, wrapped: null, want: "LOST"},
			{why: "rows and a wrapped key are sealed", rows: true, wrapped: 60, want: "SEALED"},
			{why: "a wrapped key and no rows are sealed", rows: false, wrapped: 60, want: "SEALED"},
		]
	}

	// Migration.once over a plain store and a sealed one: turning the switch on moves what the plain preferences hold, once, and
	// loses nothing. `plain` and `sealed` are the stores before; `runs` how many times the namespace is opened; `failPut` a key whose
	// sealed write fails; `failClear` whether clearing the plain copy fails. `want` is what is left, and the values moved per run.
	migration: [
		{why: "the plain values all move in, the plain copy is cleared, and a second open moves nothing", plain: {a: "1", b: "2"}, sealed: {}, runs: 2,
			want: {sealed: {a: "1", b: "2"}, plain: {}, moved: [2, 0], clears: 1, threw: false}},
		{why: "what the sealed store already holds for other keys stays", plain: {a: "1"}, sealed: {z: "9"}, runs: 1,
			want: {sealed: {a: "1", z: "9"}, plain: {}, moved: [1], clears: 1, threw: false}},
		{why: "an empty plain store moves nothing and clears nothing", plain: {}, sealed: {}, runs: 2,
			want: {sealed: {}, plain: {}, moved: [0, 0], clears: 0, threw: false}},
		{why: "a failed sealed write loses nothing: the plain values stay and the sealed store holds none of the batch", plain: {a: "1", b: "2"}, sealed: {}, failPut: "b", runs: 1,
			want: {sealed: {}, plain: {a: "1", b: "2"}, moved: [], clears: 0, threw: true}},
		{why: "a plain copy that cannot be cleared is an error, and the next open tries again", plain: {a: "1"}, sealed: {}, failClear: true, runs: 2,
			want: {sealed: {a: "1"}, plain: {a: "1"}, moved: [], clears: 2, threw: true}},
	]

	// Adoption.run(marked, namespaces, move, writeMarker): the storage is always sealed; what an earlier build left in plain preferences
	// moves in once, at the first use, and the marker is written only after every namespace has moved. `namespaces` are the plain
	// stores before; each launch (`launches`: the key whose sealed write fails, or "" for none) opens the stores with a fresh Migration and
	// the marker as the last launch left it. `want` is the sealed store and what plain keeps after all of them (ns/key), the marker after
	// each launch, and the values moved in each. After the marker the plain preferences hold nothing and are never written again.
	adoption: [
		{why: "a fresh install is sealed at once: nothing to move, the marker written", namespaces: {}, launches: [""],
			want: {sealed: {}, plain: {}, marker: [true], moved: [0]}},
		{why: "an existing plain install moves in once, then the marker; the next launch scans and moves nothing", namespaces: {device: {a: "1", b: "2"}, session: {c: "3"}}, launches: ["", ""],
			want: {sealed: {"device/a": "1", "device/b": "2", "session/c": "3"}, plain: {}, marker: [true, true], moved: [3, 0]}},
		{why: "an interrupted move leaves no marker and resumes on the next launch, losing nothing", namespaces: {device: {a: "1", b: "2"}, session: {c: "3", d: "4"}}, launches: ["d", ""],
			want: {sealed: {"device/a": "1", "device/b": "2", "session/c": "3", "session/d": "4"}, plain: {}, marker: [false, true], moved: [0, 2]}},
		{why: "a move that never recovers keeps its plain values and never writes the marker", namespaces: {device: {a: "1"}, session: {c: "3"}}, launches: ["c", "c"],
			want: {sealed: {"device/a": "1"}, plain: {"session/c": "3"}, marker: [false, false], moved: [0, 0]}},
	]
}

// HealthJson (HealthTest): the Health Connect bridge's records, origins and pages. Every value is made up.
_healthRecords: {
	_meta: {id: string, lastModifiedTime: "2026-01-02T12:00:00Z", dataOrigin: *"com.example.watch" | string}
	_span: {startTime: "2026-01-02T02:00:00Z", startZoneOffset: "-03:00", endTime: "2026-01-02T10:00:00Z", endZoneOffset: "-03:00"}
	sleep: _span & {recordType: "SleepSessionRecord", metadata: _meta & {id: "a"}, title: null, notes: null, stages: [{startTime: "2026-01-02T02:00:00Z", endTime: "2026-01-02T05:00:00Z", stage: 4}]}
	exercise: _span & {recordType: "ExerciseSessionRecord", metadata: _meta & {id: "b"}, exerciseType: 56, title: "Run", notes: null}
	heart: _span & {recordType: "HeartRateRecord", metadata: _meta & {id: "c"}, samples: [{time: "2026-01-02T03:00:00Z", beatsPerMinute: 61}, {time: "2026-01-02T03:01:00Z", beatsPerMinute: 63}]}
	distance: _span & {recordType: "DistanceRecord", metadata: _meta & {id: "d"}, distance: inMeters: 5000.5}
	resting: {recordType: "RestingHeartRateRecord", metadata: _meta & {id: "e"}, time: "2026-01-02T09:00:00Z", zoneOffset: "Z", beatsPerMinute: 52}
	hrv: {recordType: "HeartRateVariabilityRmssdRecord", metadata: _meta & {id: "f"}, time: "2026-01-02T09:00:00.500Z", zoneOffset: null, heartRateVariabilityMillis: 48.5}
	foreign: {recordType: "RestingHeartRateRecord", metadata: _meta & {id: "g", dataOrigin: "com.example.other"}, time: "2026-01-02T09:00:00Z", zoneOffset: null, beatsPerMinute: 99}
}

_cases: health: {
	records: [
		{why: "a sleep session with its stages", record: _healthRecords.sleep},
		{why: "an exercise session's type is Health Connect's integer", record: _healthRecords.exercise},
		{why: "heart rate samples", record: _healthRecords.heart},
		{why: "a length is metres", record: _healthRecords.distance},
		{why: "an instant record, offset Z", record: _healthRecords.resting},
		{why: "no zone offset is null, and an instant keeps its fraction", record: _healthRecords.hrv},
	]
	pages: [
		{why: "a record of another package is not given", records: [_healthRecords.resting, _healthRecords.foreign], origins: ["com.example.watch"], next: null, ids: ["e"], pageToken: null},
		{why: "a next page keeps its token", records: [_healthRecords.resting], origins: ["com.example.watch"], next: "p2", ids: ["e"], pageToken: "p2"},
		{why: "a page left empty by the filter still says there is more", records: [_healthRecords.foreign], origins: ["com.example.watch"], next: "p3", ids: [], pageToken: "p3"},
		{why: "an empty token is the last page", records: [], origins: ["com.example.watch"], next: "", ids: [], pageToken: null},
	]
	origins: [
		{why: "the declared packages", declared: ["com.example.watch"], extra: null, driven: true, want: ["com.example.watch"]},
		{why: "a build that answers the driver takes its starter's", declared: ["com.example.watch"], extra: "com.example.writer,com.example.two", driven: true, want: ["com.example.writer", "com.example.two"]},
		{why: "a release takes nobody's", declared: ["com.example.watch"], extra: "com.example.writer", driven: false, want: ["com.example.watch"]},
		{why: "an empty extra never widens to every app", declared: ["com.example.watch"], extra: ",", driven: true, want: ["com.example.watch"]},
	]
	tokens: [
		{why: "a token keeps its types, and the platform's token whole", types: ["SleepSession", "HeartRate"], raw: "abc|def=="},
	]
}
