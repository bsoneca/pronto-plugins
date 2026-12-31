// The bridge contracts of a native terminal host (docs/native-terminal.md, "The host kit"): the functions
// a host defines on the engine's global before the terminal bundle runs, each by name, argument types and
// result, and the functions the bundle defines for the host to call back. The bundle (browser.js, display.js,
// main.js) is one JS artifact for every platform, so these names and shapes are what a host implements.
// Android's are Kotlin's `qjs.function` calls (TerminalEngine.kt); tests/unit/native.cue holds the set of names to
// them, and the battery (native/battery.cue) holds the behaviour of the storage bridges and their results on iOS and on the headless engine (nothing under android/ runs it). Each host's argument count,
// types and nullable positions are held to `args` and `nullable` by tests/unit/native.js (androidSignatures, iosSignatures), read from
// the Kotlin and Swift sources with their comments removed. The prelude's functions (iOS's `__native_intl`) are held by count alone,
// `string` and `json` are both text to a host so a swap between them is not seen, and no signature check covers `result` or
// `resultNullable`: a host does not state them where it defines a bridge.
package native

// A value on the bridge: text, an integer, a boolean, text that holds JSON, or nothing.
#Type: "string" | "int" | "bool" | "json" | "void"

#Group: "app" | "display" | "storage" | "network" | "crypto" | "passkeys" | "time" | "locale" | "assets" | "log"

#Bridge: {
	group: #Group
	// The arguments, in order; `nullable` lists the positions that may be null.
	args: *[] | [...#Type]
	nullable: *[] | [...int & >=0 & <len(args)]
	result: #Type | *"void"
	// Whether the result may be null (a key with no value).
	resultNullable: *false | bool
	// The global the bundle defines, which the host calls later with the answer.
	answers?: #Callback
	why:      string
}

#Callback: {
	name: =~"^__on[A-Z]"
	args: [...#Type]
}

// The functions the host defines.
bridges: [Name=string]: #Bridge
bridges: {
	"__native_log": {group: "log", args: ["string", "string"], why: "a console line, its level then its text"}
	"__native_emit": {group: "display", args: ["json"], why: "the screen as a DivKit card, whenever it changed"}
	"__native_base": {group: "app", result: "string", why: "where the app's cluster is: the page's origin"}
	"__native_start": {group: "app", result: "string", why: "the address the terminal opens first, as a path or a URL"}
	"__native_reload": {group: "app", result: "void", why: "the page asked to reload: the host restarts the engine"}
	"__native_exit": {group: "app", result: "void", why: "the page went back past its first entry: the host leaves"}
	"__native_open": {group: "app", args: ["string"], why: "an address the page left for: the system opens it"}
	"__native_pdf": {group: "app", args: ["string"], why: "a PDF the page opened, as base64url: the system's viewer shows it"}
	"__native_asset": {group: "assets", args: ["string"], result: "string", why: "a file the app ships, by its path"}
	"__native_audio": {
		group: "assets", args: ["int", "string", "int", "int"]
		answers: {name: "__onAudio", args: ["int", "string"]}
		why: "play an asset by id, path, offset and byte count (-1 for the whole file); an empty path stops that id"
	}
	"__native_image": {
		group: "display", args: ["int", "string"]
		answers: {name: "__onImage", args: ["int", "int", "int"]}
		why: "load an image by id and address"
	}
	"__native_uuid": {group: "crypto", result: "string", why: "a random UUID, as crypto.randomUUID"}
	"__native_random": {group: "crypto", args: ["int"], result: "json", why: "n random bytes as a JSON list of integers, as crypto.getRandomValues"}
	"__native_locale": {group: "locale", result: "string", why: "the device's language tag"}
	"__native_zone": {group: "locale", result: "string", why: "the device's time zone id"}
	"__native_intl": {group: "locale", args: ["string", "string", "json", "string"], result: "string", why: "Intl's work, by kind, locale, options and value"}
	"__native_timer": {
		group: "time", args: ["int", "int"]
		answers: {name: "__onTimer", args: ["int"]}
		why: "wake the page after a delay (id, ms): one wake, one JS turn"
	}
	"__native_clear": {group: "time", args: ["int"], why: "cancel a timer by id"}
	"__native_kv_get": {group: "storage", args: ["string", "string"], result: "string", resultNullable: true, why: "a value of a namespace, null when there is none"}
	"__native_kv_set": {group: "storage", args: ["string", "string", "string"], why: "keep a value under a namespace and a key"}
	"__native_kv_del": {group: "storage", args: ["string", "string"], why: "forget one key of a namespace"}
	"__native_kv_clear": {group: "storage", args: ["string"], why: "forget a namespace"}
	"__native_kv_keys": {group: "storage", args: ["string"], result: "json", why: "a namespace's keys as a JSON list of text"}
	"__native_fetch": {
		group: "network", args: ["int", "string", "string", "json", "string"], nullable: [4]
		answers: {name: "__onFetch", args: ["int", "int", "json", "string", "bool"]}
		why: "a request (id, url, method, headers, body or null): answered by __onFetch, or by __onFetchFailed(id, message)"
	}
	"__native_fetch_abort": {group: "network", args: ["int"], why: "stop a request by id; no answer follows"}
	"__native_passkeys": {group: "passkeys", result: "bool", why: "whether the host has an authenticator at all"}
	"__native_passkey": {
		group: "passkeys", args: ["string", "json", "int"]
		answers: {name: "__onPasskey", args: ["int", "bool", "json"]}
		why: "a ceremony (create or get, WebAuthn options with base64url buffers, id): answered by the response as WebAuthn JSON, or the error's name and message"
	}
	"__native_answer": {group: "app", args: ["int", "bool", "string"], why: "the host's own question to the page, answered: its value, or why it was rejected"}
}

// The functions the bundle defines, which the host calls: what the person did, and the later answers.
callbacks: [Name=string]: {args: [...#Type], why: string}
callbacks: {
	"__onTap": {args: ["string", "string"], why: "a tap or a long press on a view (tap or contextmenu, its id)"}
	"__onInput": {args: ["string", "string"], why: "a field's text changed (its id, its text)"}
	"__onResize": {args: ["int", "int"], why: "the display's width and height in density-independent pixels"}
	"__onScroll": {args: ["int", "int"], why: "where the reader is in density-independent pixels, and the number of the last scroll request met; told before a gesture, a field's text, Back and a link"}
	"__onLink": {args: ["string"], why: "the system opened the app at an address"}
	"__goBack": {args: [], why: "the system's back"}
	"__onTimer": {args: ["int"], why: "a timer fired"}
	"__onAudio": {args: ["int", "string"], why: "a clip's id and playback state: playing, ended, stopped or error"}
	"__onImage": {args: ["int", "int", "int"], why: "an image's id and its own width and height in pixels, 0 by 0 when it could not be loaded"}
	"__onFetch": {args: ["int", "int", "json", "string", "bool"], why: "a response (id, status, headers, body, whether the body is base64: one that is not UTF-8 text)"}
	"__onFetchFailed": {args: ["int", "string"], why: "a request failed (id, message)"}
	"__onPasskey": {args: ["int", "bool", "json"], why: "a ceremony ended (id, whether it worked, the response or the error)"}
}

// Bridges a host defines only for an app that asks for them (android/android.json's `health` and `bridges`): outside `bridges`, which every
// host defines, and so outside what the battery and the host tests hold it to. The page finds one by its global (`navigator.health`, `navigator.bridges`).
extensions: [Name=string]: {bridge: string, args: [...#Type], answers: #Callback, why: string}
extensions: health: {
	bridge:  "__native_health"
	args:    ["string", "json", "int"]
	answers: {name: "__onHealth", args: ["int", "bool", "json"]}
	why:     "a question of Health Connect (status, request, read, changesToken, changes; its arguments as JSON, an id): answered by the answer as JSON, or the error's name and message"
}
extensions: bridges: {
	bridge:  "__native_bridge"
	args:    ["string", "json", "int"]
	answers: {name: "__onBridge", args: ["int", "string", "json"]}
	why:     "the app's own native code (open by its name with a message, close, settings; its arguments as JSON, an id): answered by any messages on the way, then the answer, or the error's name and message (message, answer or error)"
}

// A bridge's answer is a callback the bundle defines, with the same arguments: the two lists never drift apart.
for _, b in bridges if b.answers != _|_ {
	callbacks: (b.answers.name): args: b.answers.args
}

// Where `__native_open` may hand an address (PRONTO-1878): the page can ask for any string, and the system opens whatever it is
// given (javascript:, file:, intent:, tel:, sms:, another app's scheme), so the host passes on only these schemes and the app's
// own (the engine's `ownScheme`, which the host sets; none by default). Anything else, or an address with no scheme at the very start, is refused and
// logged. A scheme is compared lowercased. Each host holds its code to `cases` (Android's OpenTest.kt through android_cases.json,
// iOS's EngineTests through ios/Tests/Resources/open.json).
open: {
	schemes: ["https", "mailto"]
	cases: [...#OpenCase]
}

#OpenCase: {
	why: string
	url: string
	// The app's own scheme, as the host sets it on the engine; empty when it has none.
	own:     *"" | string
	allowed: bool
}

open: cases: [
	{why: "https is the page's way out", url: "https://example.com/pay?x=1", allowed: true},
	{why: "a scheme is read lowercased", url: "HTTPS://example.com", allowed: true},
	{why: "mailto opens the mail app", url: "mailto:help@example.com?subject=hi", allowed: true},
	{why: "plain http is not passed on", url: "http://example.com", allowed: false},
	{why: "javascript: would run in whatever opens it", url: "javascript:alert(1)", allowed: false},
	{why: "a control character inside the scheme is no scheme", url: "java\tscript:alert(1)", allowed: false},
	{why: "leading space: a platform may trim it and open what follows", url: " javascript:alert(1)", allowed: false},
	{why: "file: reads the device's files", url: "file:///etc/passwd", allowed: false},
	{why: "data: carries a page of its own", url: "data:text/html,<script>alert(1)</script>", allowed: false},
	{why: "intent: starts any activity on Android", url: "intent://x#Intent;scheme=http;package=com.evil;end", allowed: false},
	{why: "tel: dials", url: "tel:+15550100", allowed: false},
	{why: "sms: composes a message", url: "sms:+15550100?body=x", allowed: false},
	{why: "ftp: is not a way out", url: "ftp://example.com/x", allowed: false},
	{why: "another app's scheme is that app's, not ours", url: "otherapp://open?x=1", allowed: false},
	{why: "an address with no scheme is refused", url: "/relative/path", allowed: false},
	{why: "text with no colon is refused", url: "https", allowed: false},
	{why: "an empty address is refused", url: "", allowed: false},
	{why: "the app's own scheme is passed on", url: "myapp://open/1", own: "myapp", allowed: true},
	{why: "the app's own scheme is read lowercased too", url: "MyApp://open/1", own: "myapp", allowed: true},
	{why: "with no own scheme, nothing but https and mailto passes", url: "myapp://open/1", allowed: false},
	{why: "the own scheme is exact, not a prefix", url: "myapp2://open/1", own: "myapp", allowed: false},
]

// How many bytes `__native_random` gives (PRONTO-2338): the page asks for any count, and a host that allocated it would run out of
// memory, so each gives at most `max` and none for a count below zero (iOS's `min(max(count, 0), 65536)`). Each host holds its code to
// `cases` (Android's OpenTest.kt through android_cases.json, iOS's EngineTests through random.json); `bytes` is how many come back.
// The page's `crypto.getRandomValues` refuses more than `max` with a QuotaExceededError before it asks (browser.js), so a part-filled
// array never reaches it. The contract covers counts that are 32-bit whole numbers: on iOS JavaScriptCore wraps a larger number
// before the bridge sees it.
random: {
	max: 65536
	cases: [...#RandomCase]
}

#RandomCase: {
	why:   string
	count: int
	bytes: int
}

random: cases: [
	{why: "none asked, none given", count: 0, bytes: 0},
	{why: "a negative count is none, not an error", count: -1, bytes: 0},
	{why: "an ordinary count is given whole", count: 32, bytes: 32},
	{why: "one under the most is given whole", count: random.max - 1, bytes: random.max - 1},
	{why: "the most is given whole", count: random.max, bytes: random.max},
	{why: "one over the most is cut to it", count: random.max + 1, bytes: random.max},
	{why: "a huge count is cut to the most", count: 2147483647, bytes: random.max},
	{why: "a very negative count is none", count: -2147483648, bytes: 0},
]
