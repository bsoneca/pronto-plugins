// The release machine's JS side (devflow/fixfirst.js: the issue a failed release files, and whether the board
// holds it already) and its sources held to the files they quote. The machine itself, devflow/workflow_release.cue,
// is held to its cases by `cue vet -c=false ./devflow`.
package unit

import (
	df "github.com/bsoneca/pronto-plugins/devflow"
)

_rel: df.workflow.release

// Every source of the release machine that quotes a file, held to the file (`pronto:` files are another
// repository's and are not read).
_releaseQuotes: [
	for _, s in _rel.states if s.src.quote != _|_ {s.src},
	if _rel.driver.src.quote != _|_ {_rel.driver.src},
	for r in _rel.rules if r.src.quote != _|_ {r.src},
	for r in _rel.forbid if r.src.quote != _|_ {r.src},
	for _, s in _rel.bisect.states if s.src.quote != _|_ {s.src},
	_rel.bisect.toldOnce.src,
	_rel.bisect.noVerdict.src,
	for r in _rel.bisect.forbid if r.src.quote != _|_ {r.src},
	for _, s in _rel.record.steps if s.src.quote != _|_ {s.src},
	for r in _rel.record.rules if r.src.quote != _|_ {r.src},
]

cases: {
	"devflow release: every quote is in the file it names, word for word": {suite: "devflow", steps: [
		{call: "queue.quotesMissing", args: [[for s in _releaseQuotes {file: s.file, quote: s.quote}]], expect: []},
	]}
	"devflow release: a failed release files a P1 bug named for its app, release and phase": {suite: "devflow", steps: [
		{call: "fixfirst.fixFirstIssue", args: [{app: "brawl-chess", revision: "c9ecd1f7a0b1d2e3f4a5", phase: "rehearse"}], expect: {
			name:     "fix-first: brawl-chess release c9ecd1f7 failed at rehearse"
			priority: "high"
			type:     "bug"
			dedupKey: "release-failed:brawl-chess:c9ecd1f7"
			body:     "The release of brawl-chess at c9ecd1f7 failed at rehearse: nothing was released.\nIts fix is the first work of the agent that takes it, through the same gate as any pull request.\nDedup key: release-failed:brawl-chess:c9ecd1f7"
		}},
	]}
	"devflow release: its body links the notes and the culprit when it has them": {suite: "devflow", steps: [
		{call: "fixfirst.fixFirstIssue", args: [{app: "studio", revision: "0123456789ab", phase: "release", notes: "https://example.test/notes", culprit: {pr: 744, sha: "89abcdef0123"}}], holds: {
			name:     "fix-first: studio release 01234567 failed at release"
			dedupKey: "release-failed:studio:01234567"
			body:     "The release of studio at 01234567 failed at release: nothing was released.\nNotes: https://example.test/notes\nCulprit: PR #744, 89abcdef\nIts fix is the first work of the agent that takes it, through the same gate as any pull request.\nDedup key: release-failed:studio:01234567"
		}},
	]}
	"devflow release: the key is the app and the commit's first 8 characters": {suite: "devflow", steps: [
		{call: "fixfirst.fixFirstKey", args: ["brawl-chess", "c9ecd1f7a0b1"], expect: "release-failed:brawl-chess:c9ecd1f7"},
	]}
	"devflow release: an open issue with the key is on the board; a closed one, another release's or none is not": {suite: "devflow", steps: [
		{call: "fixfirst.alreadyFiled", args: [[{name: "fix-first: x", description_html: "<p>Dedup key: release-failed:brawl-chess:c9ecd1f7</p>", open: true}], "release-failed:brawl-chess:c9ecd1f7"], expect: true},
		{call: "fixfirst.alreadyFiled", args: [[{name: "fix-first: x", description_html: "<p>Dedup key: release-failed:brawl-chess:c9ecd1f7</p>", open: false}], "release-failed:brawl-chess:c9ecd1f7"], expect: false, why: "a Done issue is closed: a failure of the same commit again files a new one"},
		{call: "fixfirst.alreadyFiled", args: [[{name: "other", description_html: "<p>Dedup key: release-failed:brawl-chess:c9ecd1f8</p>", open: true}], "release-failed:brawl-chess:c9ecd1f7"], expect: false},
		{call: "fixfirst.alreadyFiled", args: [[{name: "other", description_html: "<p>Dedup key: release-failed:brawl-chess:c9ecd1f7a</p>", open: true}], "release-failed:brawl-chess:c9ecd1f7"], expect: false, why: "a key is a whole word"},
		{call: "fixfirst.alreadyFiled", args: [[], "release-failed:brawl-chess:c9ecd1f7"], expect: false},
	]}
	"devflow release: a revision is 8 to 40 hex characters, else it is refused": {suite: "devflow", steps: [
		{call: "fixfirst.revisionOk", args: ["c9ecd1f7"], expect: true},
		{call: "fixfirst.revisionOk", args: ["c9ecd1f7a0b1d2e3f4a5b6c7d8e9f00112233445"], expect: true},
		{call: "fixfirst.revisionOk", args: ["c9ecd1f"], expect: false, why: "7 characters"},
		{call: "fixfirst.revisionOk", args: ["c9ecd1f7a0b1d2e3f4a5b6c7d8e9f001122334455"], expect: false, why: "41 characters"},
		{call: "fixfirst.revisionOk", args: ["main"], expect: false},
		{call: "fixfirst.revisionOk", args: ["zzzzzzzz"], expect: false},
	]}
	"devflow release: one failing release after another comments on the open issue instead of filing again": {suite: "devflow", steps: [
		{call: "fixfirst.fixFirstPlan", args: [[], {name: "fix-first: brawl-chess release 11111111 failed at release", dedupKey: "release-failed:brawl-chess:11111111"}], expect: {action: "file"}},
		{call: "fixfirst.fixFirstPlan", args: [[{name: "fix-first: brawl-chess release 00000000 failed at rehearse", description_html: "<p>Dedup key: release-failed:brawl-chess:00000000</p>", open: true}], {name: "fix-first: brawl-chess release 11111111 failed at release", dedupKey: "release-failed:brawl-chess:11111111"}], holds: {
			action: "comment"
			text:   "fix-first: brawl-chess release 11111111 failed at release\nDedup key: release-failed:brawl-chess:11111111"
		}},
		{call: "fixfirst.fixFirstPlan", args: [[{name: "fix-first: brawl-chess release 11111111 failed at release", description_html: "<p>Dedup key: release-failed:brawl-chess:11111111</p>", open: true}], {name: "fix-first: brawl-chess release 11111111 failed at release", dedupKey: "release-failed:brawl-chess:11111111"}], holds: {action: "known"}, why: "the same release again: nothing at all"},
		{call: "fixfirst.fixFirstPlan", args: [[{name: "fix-first: studio release 00000000 failed at rehearse", description_html: "<p>Dedup key: release-failed:studio:00000000</p>", open: true}], {name: "fix-first: brawl-chess release 11111111 failed at release", dedupKey: "release-failed:brawl-chess:11111111"}], expect: {action: "file"}, why: "another app's issue covers nothing"},
		{call: "fixfirst.fixFirstPlan", args: [[{name: "fix-first: brawl-chess release 00000000 failed at rehearse", description_html: "<p>Dedup key: release-failed:brawl-chess:00000000</p>", open: false}], {name: "fix-first: brawl-chess release 11111111 failed at release", dedupKey: "release-failed:brawl-chess:11111111"}], expect: {action: "file"}, why: "a closed issue covers nothing"},
	]}
}
