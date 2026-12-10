// What the dev flow tells a Buzz community (devflow/buzz.js, buzz.ts; schema devflow/schema.cue #Buzz): the channel each event
// is routed to, the words of a post (no mention, no pull request body, a bounded length, times in BRT), the peers an open
// upstream pull request is handed to, and `tell` on a stub runner: it says what it did and never throws.
package unit

import (
	"strings"
	df "github.com/bsoneca/pronto-plugins/devflow"
)

_bzDev:   "0b1c2d3e-4f50-4a6b-8c7d-9e0f1a2b3c4d"
_bzOps:   "1c2d3e4f-5061-4b7c-9d8e-0f1a2b3c4d5e"
_bzKey:   strings.Repeat("a", 64)
_bzPeer:  strings.Repeat("b", 64)
_bzOwner: strings.Repeat("c", 64)

_bzBase: {
	relay: "wss://buzz.example.com"
	bot: {pubkey: _bzKey, name: "flow"}
	owner: _bzOwner
	peers: [{name: "bonkdev", pubkey: _bzPeer, why: "builds the upstream", handles: ["bonisoft3"]}]
	channels: {dev: _bzDev, ops: _bzOps}
	routes: {prOpened: "dev", prMerged: "dev", released: "ops", flipped: "ops", rolledback: "ops", alertBug: "ops", upstreamPr: "dev"}
}
_bz:  df.#Buzz & _bzBase
_bz3: df.#Buzz & {_bzBase, fileIssues: perDay: 3}

_bzFlow: {buzz: _bz}
_bzSent: ["buzz", "messages", "send", "--channel", _bzDev, "--content", "-"]
_bzFacts: {key: "PRONTO-3398", title: "the Buzz schema", repo: "bsoneca/pronto-plugins", n: 7, state: "Merged", app: "brawl-chess", flag: "buzz_on", commit: strings.Repeat("d", 40), at: "2026-12-09T19:44:00Z"}

cases: {
	"devflow buzz: each routed event maps to its channel": {suite: "devflow", steps: [
		for e, name in _bz.routes {
			{call: "buzz.routeOf", args: [_bz, e], expect: _bz.channels[name]}
		},
	]}
	"devflow buzz: an unrouted event, an unknown one and no buzz block give no channel": {suite: "devflow", steps: [
		{call: "buzz.routeOf", args: [{channels: _bz.channels, routes: {prMerged: "dev"}}, "released"], expect: null},
		{call: "buzz.routeOf", args: [_bz, "toString"], expect: null},
		{call: "buzz.routeOf", args: [null, "prMerged"], expect: null},
		{call: "buzz.routeOf", args: [{}, "prMerged"], expect: null},
	]}
	"devflow buzz: a post neutralises @ and nostr: so it mentions nobody": {suite: "devflow", steps: [
		{call: "buzz.messageOf", args: ["prOpened", {key: "PRONTO-1", title: "ping @alice and nostr:npub1abcdef, NOSTR:x @everyone"}], matches: "^(?!.*@)(?!.*[Nn][Oo][Ss][Tt][Rr]:).*alice.*$"},
	]}
	"devflow buzz: a 4 KB title is capped at 500 characters": {suite: "devflow", steps: [
		{call: "buzz.messageOf", args: ["prOpened", {key: "PRONTO-1", title: strings.Repeat("x", 4096)}]},
		{get: "length", expect: 500},
	]}
	"devflow buzz: a UTC instant is written in BRT": {suite: "devflow", steps: [
		{call: "buzz.messageOf", args: ["released", {key: "PRONTO-1", at: "2026-12-09T19:44:00Z"}], matches: "16:44 BRT$"},
		{call: "buzz.messageOf", args: ["released", {key: "PRONTO-1", at: "2026-12-09T19:44:00Z"}], matches: "^(?!.*(UTC|GMT|19:44|Z\\b)).*$"},
	]}
	"devflow buzz: a pull request's body is never in the post": {suite: "devflow", steps: [
		{call: "buzz.messageOf", args: ["prOpened", {key: "PRONTO-1", title: "t", body: "SECRET-BODY the whole description", description: "SECRET-BODY"}], matches: "^(?!.*SECRET-BODY).*$"},
	]}
	"devflow buzz: a post says the key, the title, the pull request, the state, the app, the flag and the short commit": {suite: "devflow", steps: [
		{call: "buzz.messageOf", args: ["prMerged", _bzFacts], expect: "PR merged PRONTO-3398 - the Buzz schema · bsoneca/pronto-plugins\\#7 · Merged · brawl-chess · flag buzz\\_on · ddddddd · 16:44 BRT"},
	]}
	"devflow buzz: only a mentioned peer keeps a readable @name": {suite: "devflow", steps: [
		{call: "buzz.messageOf", args: ["upstreamPr", {key: "K-1", title: "cc @mallory"}, ["bonkdev"]], matches: "^[^@]*mallory[^@]* @bonkdev$"},
	]}
	"devflow buzz: an open upstream pull request mentions the peer that handles its owner": {suite: "devflow", steps: [
		{call: "buzz.mentionsOf", args: [_bz, "upstreamPr", {repo: "bonisoft3/pronto", n: 32}], expect: [_bzPeer]},
	]}
	"devflow buzz: any other event mentions nobody": {suite: "devflow", steps: [
		{call: "buzz.mentionsOf", args: [_bz, "prMerged", {repo: "bonisoft3/pronto", n: 32}], expect: []},
		{call: "buzz.mentionsOf", args: [null, "upstreamPr", {repo: "bonisoft3/pronto", n: 32}], expect: []},
	]}
	"devflow buzz: a pull request of an unknown owner mentions nobody": {suite: "devflow", steps: [
		{call: "buzz.mentionsOf", args: [_bz, "upstreamPr", {repo: "someone/else", n: 1}], expect: []},
		{call: "buzz.mentionsOf", args: [_bz, "upstreamPr", {}], expect: []},
	]}
	"devflow buzz: the schema's default for the bot's issues is P1": {suite: "devflow", steps: [
		{value: _bz.fileIssues.priority, expect: "P1"},
	]}
	"devflow buzz: the bot's issues may be configured: three a day is accepted": {suite: "devflow", steps: [
		{value: _bz3.fileIssues.perDay, expect: 3},
		{value: _bz3.fileIssues.priority, expect: "P1"},
	]}
	"devflow buzz: a fullwidth or small @, a fullwidth colon and bidi or zero-width characters hide no mention": {suite: "devflow", steps: [
		{call: "buzz.messageOf", args: ["prOpened", {key: "K-1", title: "ＡＢ ＠alice ﹫bob @carol nostr：npub1xyz NOSTR:q nos\u200Btr:z \u202Enostr:\u202C"}], matches: "^[^@＠﹫]*$"},
		{call: "buzz.messageOf", args: ["prOpened", {key: "K-1", title: "ＡＢ ＠alice ﹫bob @carol nostr：npub1xyz NOSTR:q nos\u200Btr:z \u202Enostr:\u202C"}], matches: "^(?!.*[Nn][Oo][Ss][Tt][Rr]\\s*:)(?!.*[\u200B-\u200F\u202A-\u202E]).*$"},
	]}
	"devflow buzz: a bare npub, nprofile or note id is broken so no client links it": {suite: "devflow", steps: [
		{call: "buzz.messageOf", args: ["prOpened", {key: "K-1", title: "see npub1qqqqqq nprofile1abc NPUB1zzz note1abc"}], matches: "^(?!.*[Nn][Pp][Uu][Bb]1)(?!.*nprofile1)(?!.*[Nn][Oo][Tt][Ee]1).*$"},
	]}
	"devflow buzz: markdown characters of a title are escaped": {suite: "devflow", steps: [
		{call: "buzz.messageOf", args: ["prOpened", {key: "K-1", title: "[x](http://a) *b* `c` <d> #e | ~f \\g !h _i"}], matches: "^(?:[^\\[\\]()!<>`*_#|~\\\\]|\\\\.)*$"},
	]}
	"devflow buzz: a post with a mention stays within 500 characters": {suite: "devflow", steps: [
		{call: "buzz.messageOf", args: ["upstreamPr", {key: "K-1", title: strings.Repeat("x", 4096)}, [strings.Repeat("n", 32)]], matches: " @n{32}$"},
		{get: "length", expect: 500},
	]}
	"devflow buzz: the cap counts and cuts by code point, never inside an emoji": {suite: "devflow", steps: [
		{call: "buzz.messageOf", args: ["prOpened", {key: "K-1", title: strings.Repeat("😀", 600)}], matches: "^(?!.*[\\uD800-\\uDBFF]([^\\uDC00-\\uDFFF]|$))(?!.*(^|[^\\uD800-\\uDBFF])[\\uDC00-\\uDFFF])"},
		{get: "length", expect: 983},
	]}
	"devflow buzz: every event of the schema has its words": {suite: "devflow", steps: [
		{call: "buzz.unworded", args: [df.#BuzzEvents], expect: []},
	]}
	"devflow buzz tell: neither the SOPS age key nor the board's token reaches the buzz call, only the allowed variables": {suite: "devflow", steps: [
		{call: "buzztell.tellRuns", args: [_bzFlow, "prMerged", {}, {env: {BUZZ_PRIVATE_KEY: "k", SOPS_AGE_KEY: "age-x", PLANE_TOKEN: "tok", PATH: "/bin", HOME: "/h", EXTRA: "e"}}], holds: {line: "buzz: told prMerged", calls: [{env: ["BUZZ_PRIVATE_KEY", "BUZZ_RELAY_URL", "HOME", "PATH"]}]}},
		{call: "buzztell.tellRuns", args: [_bzFlow, "prMerged", {}, {env: {SOPS_AGE_KEY: "age-x", PLANE_TOKEN: "tok", PATH: "/bin", EXTRA: "e"}, sops: "nsec-sops"}], holds: {line: "buzz: told prMerged", sopsEnv: [["PATH", "SOPS_AGE_KEY"]], calls: [{env: ["BUZZ_PRIVATE_KEY", "BUZZ_RELAY_URL", "PATH"], key: "nsec-sops"}]}},
	]}
	"devflow buzz tell: an environment that throws is still said, never thrown": {suite: "devflow", steps: [
		{call: "buzztell.tellRuns", args: [_bzFlow, "prMerged", {}, {envThrows: true}], holds: {threw: false, line: "buzz: not told (send failed: boom)"}},
	]}
	"devflow buzz tell: no key is told as not told, and does not throw": {suite: "devflow", steps: [
		{call: "buzztell.tellRuns", args: [_bzFlow, "prMerged", _bzFacts, {env: {}}], holds: {threw: false, line: "buzz: not told (no key)", said: ["buzz: not told (no key)"], calls: []}},
	]}
	"devflow buzz tell: a key in the environment posts the content on stdin, in the flow's relay": {suite: "devflow", steps: [
		{call: "buzztell.tellRuns", args: [_bzFlow, "prMerged", _bzFacts, {env: {BUZZ_PRIVATE_KEY: "nsec-test"}}], holds: {
			threw: false, line: "buzz: told prMerged"
			calls: [{cmd: _bzSent, stdin: "PR merged PRONTO-3398 - the Buzz schema · bsoneca/pronto-plugins\\#7 · Merged · brawl-chess · flag buzz\\_on · ddddddd · 16:44 BRT", key: "nsec-test", relay: "wss://buzz.example.com"}]
		}},
	]}
	"devflow buzz tell: with no key in the environment it is the SOPS secret's, opened with the Keychain's age key": {suite: "devflow", steps: [
		{call: "buzztell.tellRuns", args: [_bzFlow, "released", _bzFacts, {env: {}, keychain: "age-test", sops: "nsec-sops"}], holds: {threw: false, line: "buzz: told released", calls: [{key: "nsec-sops"}]}},
		{call: "buzztell.tellRuns", args: [_bzFlow, "released", _bzFacts, {env: {}, keychain: "age-test", sops: null}], holds: {threw: false, line: "buzz: not told (no key)", calls: []}},
	]}
	"devflow buzz tell: an open upstream pull request is handed to its peer with one --mention": {suite: "devflow", steps: [
		{call: "buzztell.tellRuns", args: [_bzFlow, "upstreamPr", {key: "UP-1", title: "t", repo: "bonisoft3/pronto", n: 32}, {env: {BUZZ_PRIVATE_KEY: "k"}}], holds: {
			line: "buzz: told upstreamPr"
			calls: [{cmd: [_bzSent[0], _bzSent[1], _bzSent[2], _bzSent[3], _bzSent[4], _bzSent[5], _bzSent[6], "--mention", _bzPeer]}]
		}},
	]}
	"devflow buzz tell: no buzz block, no route and a failed send are said and never thrown": {suite: "devflow", steps: [
		{call: "buzztell.tellRuns", args: [{}, "prMerged", {}, {env: {BUZZ_PRIVATE_KEY: "k"}}], holds: {threw: false, line: "buzz: not told (no buzz block)", calls: []}},
		{call: "buzztell.tellRuns", args: [{buzz: {channels: _bz.channels, routes: {released: "ops"}}}, "prClosed", {}, {env: {BUZZ_PRIVATE_KEY: "k"}}], holds: {threw: false, line: "buzz: not told (no route)", calls: []}},
		{call: "buzztell.tellRuns", args: [_bzFlow, "prMerged", {}, {env: {BUZZ_PRIVATE_KEY: "k"}, send: false}], holds: {threw: false, line: "buzz: not told (send failed)"}},
	]}
}
