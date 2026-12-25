// The board hook's pull request step (PRONTO-5039; devflow/hook.ts) on fakes (tests/unit/devflow_hook.js): a read of the issue that fails is told
// apart from an issue that is not there, tried again for a bounded time (the waits are flow.js backoff, or until the shared breaker closes) and said
// with its reason; one that still fails exits 1 with an annotation, so the job shows red and the merge, which does not wait for this job, is not held.
// The board's first read (the projects) is one of those calls, and the whole hook ends by a deadline that always says what was lost.
package unit

import "strings"

_missing404: "ACME-7 is not on the board"
_err5: "::error::ACME-7: the board could not be told about pull request #5 (plane GET /workspaces/acme/issues/ACME-7/: 503 bad gateway); its issue was not moved: re-run this job"

cases: {
	"a board read that fails and then works moves the issue, after the waits backoff gives": {suite: "devflow", steps: [
		{call: "hookrun.run", args: [{reads: ["down", "down", "ok"]}], holds: {
			code: 0, say: "#7 Review → Merged", waits: [2000, 4000], reads: 3,
			wrote: ["link https://github.com/acme/app/pull/5", "move merged", "comment <p>Review → Merged: pull request #5 merged</p>"],
			log: [
				"devflow: ACME-7's board update failed (try 1): plane GET /workspaces/acme/issues/ACME-7/: 503 bad gateway; trying again in 2 s",
				"devflow: ACME-7's board update failed (try 2): plane GET /workspaces/acme/issues/ACME-7/: 503 bad gateway; trying again in 4 s",
			],
		}, why: "two 503s then the issue: it is moved once, and the log says each reason"},
	]}

	"a board read that keeps failing stops inside 150 seconds and exits 1 with an annotation naming the reason": {suite: "devflow", steps: [
		{call: "hookrun.run", args: [{reads: ["down"]}], holds: {
			code: 1, reads: 9, wrote: [],
			waits: [2000, 4000, 8000, 16000, 30000, 30000, 30000, 30000],
			say: _err5,
		}, why: "the waits add to 150 s and the ninth failure is final; nothing was written, and it is never 'not on the board'"},
		{call: "hookrun.run", args: [{reads: ["down"], warn: true}], holds: {code: 1}, why: "--warn is for a missing key or issue, never for a board that could not be read"},
	]}

	"an issue Plane answers 404 for is not on the board: warned with --warn, asked once": {suite: "devflow", steps: [
		{call: "hookrun.run", args: [{reads: ["missing"], warn: true}], holds: {code: 0, say: _missing404, reads: 1, waits: [], wrote: []}, why: "a 404 is final at once, and --warn passes it"},
		{call: "hookrun.run", args: [{reads: ["missing"]}], holds: {code: 1, say: _missing404, reads: 1, waits: []}, why: "without --warn it fails the job, as before"},
	]}

	"a 404 is the issue's only when Plane's own JSON error says so (the real Plane class)": {suite: "devflow", steps: [
		{call: "hookrun.planeTell", args: [{}], holds: {missing: true, code: 1, say: _missing404, waits: 0, fetches: 2}, why: "Plane's 404 body, as read from it: {\"error\": \"The requested resource does not exist.\"}; asked once by the hook"},
		{call: "hookrun.planeTell", args: [{warn: true}], holds: {code: 0, say: _missing404}},
		{call: "hookrun.planeTell", args: [{body: "{\"detail\":\"Not found.\"}"}], holds: {missing: true, say: _missing404}, why: "the framework's own 404 is Plane's too"},
		{call: "hookrun.planeTell", args: [{body: "{\"error\":\"Page not found.\"}", warn: true}], holds: {missing: false, code: 1, say: "::error::ACME-7: the board could not be "}, why: "an unknown route answers a JSON error too: a wrong address is no missing issue, so even --warn ends red"},
		{call: "hookrun.planeTell", args: [{body: "<html>Not Found</html>", ct: "text/html", warn: true}], holds: {missing: false, code: 1, say: "::error::ACME-7: the board could not be "}, why: "a proxy's 404 page is no answer of the board's: tried again, then red even with --warn"},
		{call: "hookrun.planeTell", args: [{status: 503, body: "{\"error\":\"down\"}"}], holds: {missing: false, code: 1}, why: "a 5xx is no missing issue"},
	]}

	"only the issue's own read, in Plane's own words, is a missing issue; every other failure is retried": {suite: "devflow", steps: [
		{call: "hookrun.run", args: [{reads: ["missingBudget"], warn: true}], holds: {code: 0, say: _missing404, reads: 1}, why: "the budget suffix of plane.ts does not hide it"},
		{call: "hookrun.run", args: [{reads: ["wrongPath"], warn: true}], holds: {code: 1, reads: 9}, why: "a 404 of another address is no missing issue"},
		{call: "hookrun.run", args: [{reads: ["pageNotFound"], warn: true}], holds: {code: 1, reads: 9}, why: "an unknown route is a wrong address"},
		{call: "hookrun.run", args: [{reads: ["proxy404"], warn: true}], holds: {code: 1, reads: 9}, why: "a proxy's page is no answer of the board's"},
		{call: "hookrun.run", args: [{reads: ["words503"], warn: true}], holds: {code: 1, reads: 9}, why: "Plane's words with another status are no missing issue"},
		{call: "hookrun.run", args: [{reads: ["timeout"], warn: true}], holds: {code: 1, reads: 9}, why: "a timeout is no answer"},
		{call: "hookrun.run", args: [{reads: ["down"], warn: true}], holds: {code: 1, reads: 9}, why: "a 5xx is no missing issue"},
		{call: "hookrun.planeTell", args: [{body: "{\"error\":\"The requested resource does not exist.\",\"pad\":\"" + strings.Repeat("x", 400) + "\"}", warn: true}], holds: {missing: false, code: 1, say: "::error::ACME-7: the board could not be "}, why: "plane.ts cuts a body at 300 characters: cut JSON is no answer, so no missing issue"},
	]}

	"the real boardOf and Plane class: a project that is not there is red at once, a board that fails is retried": {suite: "devflow", steps: [
		{call: "hookrun.connectReal", args: [{projects: ["ACME"]}], holds: {ok: true, fetches: 1}},
		{call: "hookrun.connectReal", args: [{projects: ["OTHER"], warn: true}], holds: {
			ok: false, code: 1, waits: 0, fetches: 1,
			say: "::error::ACME-7: no project ACME in acme: run bin/pronto connect plane; its issue was not moved",
		}, why: "boardOf's own message, asked once, red under --warn"},
		{call: "hookrun.connectReal", args: [{status: 502, warn: true}], holds: {ok: false, code: 1}, why: "a 502 is retried (waits), then red"},
	]}

	"GitHub's own answer for a missing issue is not on the board, through the real adapter": {suite: "devflow", steps: [
		{call: "hookrun.githubTell", args: [{warn: true}], holds: {code: 0, say: _missing404, waits: 0, fetches: 1}, why: "the GraphQL error 'Could not resolve to an Issue with the number of N' (read from gh api) is final at once, not tried again for two minutes"},
		{call: "hookrun.githubTell", args: [{}], holds: {code: 1, say: _missing404, fetches: 1}},
	]}

	"a read refused by the open breaker waits until it closes, and gives up when that is past the limit": {suite: "devflow", steps: [
		{call: "hookrun.run", args: [{reads: ["breaker", "ok"], breaker: 20000}], holds: {code: 0, say: "#7 Review → Merged", waits: [21000], reads: 2}, why: "breaker open for 20 s: one wait of 21 s, not a 2 s guess"},
		{call: "hookrun.run", args: [{reads: ["breaker"], breaker: 600000}], holds: {code: 1, waits: [], reads: 1}, why: "a breaker open for ten minutes is not waited out: the job ends at once and says why"},
	]}

	"a breaker open for its longest, two minutes, is waited out, not refused by the limit": {suite: "devflow", steps: [
		{call: "hookrun.run", args: [{reads: ["breaker", "ok"], breaker: 120000}], holds: {code: 0, waits: [121000], reads: 2}, why: "120 s and the extra second fit in 150 s"},
	]}

	"the board's first read, the projects, is tried again like the rest, and a board that never answers ends red even with --warn": {suite: "devflow", steps: [
		{call: "hookrun.connectRun", args: [{reads: ["down", "ok"], warn: true}], holds: {ok: true, waits: [2000], reads: 2}, why: "a first read that fails and then works goes on to move the issue"},
		{call: "hookrun.connectRun", args: [{reads: ["down"], warn: true}], holds: {
			ok: false, code: 1, reads: 9,
			say: "::error::ACME-7: the board could not be read (plane GET /workspaces/acme/projects/: 503 bad gateway); its issue was not moved: re-run this job",
		}, why: "pronto runs the hook with --warn: still red, since the merge would be lost silently"},
		{call: "hookrun.connectRun", args: [{reads: ["breaker", "ok"], breaker: 20000, warn: true}], holds: {ok: true, waits: [21000], reads: 2}, why: "the breaker already open when the hook starts: waited out"},
		{call: "hookrun.connectRun", args: [{reads: ["breaker"], breaker: 600000, warn: true}], holds: {
			ok: false, code: 1, reads: 1, waits: [],
			say: "::error::ACME-7: the board could not be read (plane unavailable until 20:17 BRT (GET /workspaces/acme/projects/)); its issue was not moved: re-run this job",
		}, why: "a breaker open past the limit ends red at once, even with --warn"},
	]}

	"no token is the one warning under --warn; a project that is missing with a token is red at once, asked once": {suite: "devflow", steps: [
		{call: "hookrun.connectRun", args: [{noToken: true, warn: true}], holds: {ok: false, code: 0, reads: 1, waits: []}},
		{call: "hookrun.connectRun", args: [{noToken: true}], holds: {ok: false, code: 1, reads: 1}},
		{call: "hookrun.connectRun", args: [{reads: ["noproject"], warn: true}], holds: {
			ok: false, code: 1, reads: 1, waits: [],
			say: "::error::ACME-7: no project ACME in acme: run bin/pronto connect plane; its issue was not moved",
		}, why: "a wrong setup or a token that lost its access would lose every merge silently: no retry, red, also under --warn"},
		{call: "hookrun.connectRun", args: [{reads: ["noproject"]}], holds: {ok: false, code: 1, reads: 1}},
		{call: "hookrun.connectRun", args: [{reads: ["noprojectother"], warn: true}], holds: {ok: false, code: 1, reads: 9}, why: "only the whole message for this flow is final: another workspace's is retried like any failure"},
	]}

	"a 404 from a later call is a failure of the board, not a missing issue": {suite: "devflow", steps: [
		{call: "hookrun.run", args: [{later: "missing"}], holds: {
			code: 1, reads: 9, wrote: [],
			say: "::error::ACME-7: the board could not be told about pull request #5 (plane GET /workspaces/acme/issues/ACME-7/: 404 {\"error\":\"The requested resource does not exist.\"}); its issue was not moved: re-run this job",
		}, why: "only the issue's own read says it is not there; a 404 of its links is tried again like any failure"},
	]}

	"a write whose answer was lost, or whose comment failed, is finished by the retry, once": {suite: "devflow", steps: [
		{call: "hookrun.run", args: [{moveLost: true}], holds: {
			code: 0, say: "#7 Review → Merged", waits: [2000], reads: 2,
			wrote: ["link https://github.com/acme/app/pull/5", "move merged", "comment <p>Review → Merged: pull request #5 merged</p>"],
		}, why: "the move was made and its answer lost: the retry finds the issue Merged, does not move it again and still writes the comment; the link is written once"},
		{call: "hookrun.run", args: [{commentFails: 1}], holds: {
			code: 0, say: "#7 Review → Merged", waits: [2000],
			wrote: ["link https://github.com/acme/app/pull/5", "move merged", "comment <p>Review → Merged: pull request #5 merged</p>"],
		}, why: "the comment failed after the move: the retry writes it, and the move once"},
	]}

	"a closed event tried again leaves an issue in Review when another of its pull requests is open": {suite: "devflow", steps: [
		{call: "hookrun.run", args: [{event: "closed", links: ["https://github.com/acme/app/pull/9"], open: ["https://github.com/acme/app/pull/9"]}], holds: {
			code: 0, say: "ACME-7: stays (closed #5, https://github.com/acme/app/pull/9 is open)", wrote: ["link https://github.com/acme/app/pull/5"],
		}, why: "the issue is not sent back to Implementing under the pull request that is open"},
		{call: "hookrun.run", args: [{event: "closed", links: ["https://github.com/acme/app/pull/9"], open: []}], holds: {code: 0, say: "#7 Review → Implementing"}, why: "no other is open: it goes back, as before"},
		{call: "hookrun.run", args: [{event: "closed", failMove: true, then: {link: "https://github.com/acme/app/pull/6"}}], holds: {
			code: 0, say: "ACME-7: stays (closed #5, https://github.com/acme/app/pull/6 is open)", wrote: ["link https://github.com/acme/app/pull/5", "move? implementing"],
		}, why: "#6 opened between the tries: the retry plans again with the check and does not move Review back"},
	]}

	"a retry never moves an issue backwards: the kept plan is used only where the issue already is": {suite: "devflow", steps: [
		{call: "hookrun.run", args: [{failMove: true, then: {state: "live"}}], holds: {
			code: 0, say: "#7 stays Live (merged)", wrote: ["link https://github.com/acme/app/pull/5", "move? merged"],
		}, why: "someone set Live between the tries: Live is not written over with Merged, and no comment"},
		{call: "hookrun.run", args: [{failMove: true, then: {state: "done"}}], holds: {
			code: 0, say: "#7 stays Done (merged)", wrote: ["link https://github.com/acme/app/pull/5", "move? merged"],
		}, why: "likewise Done"},
		{call: "hookrun.run", args: [{failMove: true}], holds: {
			code: 0, say: "#7 Review → Merged",
			wrote: ["link https://github.com/acme/app/pull/5", "move? merged", "move merged", "comment <p>Review → Merged: pull request #5 merged</p>"],
		}, why: "the move was not made and nothing changed: the plan is made again and done once"},
	]}

	"a pull request gh cannot read does not fail a closed event: it is said, taken as not open, and asked once": {suite: "devflow", steps: [
		{call: "hookrun.run", args: [{event: "closed", links: ["https://github.com/acme/app/pull/9"], unreadable: ["https://github.com/acme/app/pull/9"], failMove: true}], holds: {
			code: 0, say: "#7 Review → Implementing", opens: 1, waits: [2000],
			log: [
				"devflow: WARNING: https://github.com/acme/app/pull/9 could not be read (gh: HTTP 404: Not Found): taken as not open unless the issue entered Review after #5 closed",
				"devflow: ACME-7's board update failed (try 1): plane PATCH /issues/i7/: 503 bad gateway; trying again in 2 s",
			],
		}, why: "pronto's job cannot read its pull requests (PRONTO-4248): the issue moves as it did before the check, gh is not asked again by the board's retry"},
	]}

	"the hook as a process ends red with the ::error:: line when Plane refuses its token, under --warn, with its default retry window cut short": {suite: "devflow", steps: [
		{call: "hookrun.processRun", args: [{plane: "401", tryMs: 3000}], holds: {
			code: 1, last: "::error::PRONTO-1: the board could not be read (plane GET /workspaces/pronto/projects/?per_page=100: 401 {\"detail\":\"Invalid API key\"}); its issue was not moved: re-run this job",
		}, why: "a failed first read is not a warning: exit 1 under --warn, whatever cue's speed (the window, not the deadline, ends it)"},
	]}

	"the hook's default deadline is 8 minutes and its retry window 150 seconds; the real open check reads gh's state": {suite: "devflow", steps: [
		{call: "hookrun.defaults", args: [], expect: {deadline: 480000, tryFor: 150000}},
		{call: "hookrun.openCheck", args: ["OPEN"], expect: {open: true}},
		{call: "hookrun.openCheck", args: ["MERGED"], expect: {open: false}},
		{call: "hookrun.openCheck", args: ["fail"], holds: {threw: "gh pr view https://github.com/acme/app/pull/9: gh: HTTP 404: Not Found"}},
	]}

	"a comment whose answer was lost is not written again, and a move that worked says so when only its comment fails": {suite: "devflow", steps: [
		{call: "hookrun.run", args: [{commentLost: true}], holds: {
			code: 0, say: "#7 Review → Merged", waits: [2000],
			wrote: ["link https://github.com/acme/app/pull/5", "move merged", "comment <p>Review → Merged: pull request #5 merged</p>"],
		}, why: "stored but answered 504: the retry reads the comments, finds it and writes nothing"},
		{call: "hookrun.run", args: [{commentFailsAlways: true}], holds: {
			code: 1, wrote: ["link https://github.com/acme/app/pull/5", "move merged"],
			say: "::error::ACME-7: the board could not be told about pull request #5 (plane POST comments: 503 bad gateway); its issue was moved (#7 Review → Merged) but the comment saying why was not written: re-run this job",
		}, why: "the error does not say the issue was not moved when it was"},
	]}

	"a closed event whose other pull request cannot be read leaves an issue that entered Review after the close": {suite: "devflow", steps: [
		{call: "hookrun.run", args: [{event: "closed", closedAt: "2026-11-17T10:00:00Z", links: ["https://github.com/acme/app/pull/6"], unreadable: ["https://github.com/acme/app/pull/6"], moves: [{to: "implementing", at: "2026-11-16T10:00:00Z"}, {to: "review", at: "2026-11-17T10:05:00Z"}]}], holds: {
			code: 0, say: "ACME-7: stays (closed #5; it entered Review after that, and https://github.com/acme/app/pull/6 could not be read)", wrote: ["link https://github.com/acme/app/pull/5"],
		}, why: "#6 opened after #5 closed and put the issue in Review, and pronto's gh cannot read #6: the history says so"},
		{call: "hookrun.run", args: [{event: "closed", closedAt: "2026-11-17T10:00:00Z", links: ["https://github.com/acme/app/pull/6"], unreadable: ["https://github.com/acme/app/pull/6"], moves: [{to: "review", at: "2026-11-16T10:00:00Z"}]}], holds: {code: 0, say: "#7 Review → Implementing"}, why: "it has been in Review since before the close: it goes back, as before"},
	]}

	"the process ends when its work or its deadline does, though a flip step is still pending": {suite: "devflow", steps: [
		{call: "hookrun.processRun", args: [{slow: 60, cueDelay: 2}], holds: {code: 0, early: true}, why: "the move is told, the flip step's gh sleeps 60 s, the deadline is 10 s from the start with cue 2 s slow: the process exits at the deadline with the move's exit, not when gh ends"},
	]}

	"the reason in an ::error:: line has % and CR escaped": {suite: "devflow", steps: [
		{call: "hookrun.annotate", args: ["a 50% b\r\nc"], expect: "a 50%25 b%0D%0Ac"},
		{call: "hookrun.run", args: [{reads: ["weird"]}], holds: {say: "::error::ACME-7: the board could not be told about pull request #5 (plane GET /x: 503 50%25 done%0Dnext); its issue was not moved: re-run this job"}},
	]}

	"the hook ends by its deadline with the line that says what was lost, and files flip issues after the move, whatever the move did": {suite: "devflow", steps: [
		{call: "hookrun.finishRun", args: [{step: "hang"}], holds: {code: 1, flipped: 0, said: ["::error::ACME-7: the board did not answer in N minutes, so its issue was not moved: re-run this job"]}, why: "a call that never answers cannot keep the line from being printed"},
		{call: "hookrun.finishRun", args: [{step: "fail"}], holds: {code: 1, flipped: 1, said: ["::error::ACME-7: down"]}, why: "the flip issues are filed even when the move failed"},
		{call: "hookrun.finishRun", args: [{}], holds: {code: 0, flipped: 1, said: ["#7 Review → Merged"]}},
		{call: "hookrun.finishRun", args: [{flips: "hang"}], holds: {code: 0, flipped: 1, said: ["#7 Review → Merged", "::warning::ACME-7: the flip issues of pull request #5 were not all filed in time"]}, why: "the move was told and its exit stands when only the flip issues do not finish"},
	]}

	"status reads a pull request as merged, with the time gh gives, and why names a Review issue whose pull request merged": {suite: "devflow", steps: [
		{call: "hookrun.prState", args: [{state: "MERGED", mergedAt: "2026-11-17T10:00:00Z"}], expect: {read: true, pr: null, merged: "2026-11-17T10:00:00Z"}},
		{call: "hookrun.prState", args: [{state: "CLOSED", mergedAt: null}], expect: {read: true, pr: null}, why: "closed unmerged is not merged"},
		{call: "queue.whyIssueRun", args: [{state: "Review", links: ["https://github.com/acme/app/pull/6"], kinds: {"acme/app#6": "closed"}, view: {mergedAt: "2026-11-17T10:00:00Z"}}]},
		{pick: ["cause"], expect: ["PR acme/app#6 merged, the board still says Review (the hook did not move it: re-run its job, or it was moved back by hand)"], why: "why says it as status does"},
		{call: "queue.whyIssueRun", args: [{state: "Review", links: ["https://github.com/acme/app/pull/6"], kinds: {"acme/app#6": "closed"}, view: {mergedAt: "2026-11-17T14:50:00Z"}}]},
		{pick: ["cause"], expect: ["not stuck"], why: "merged ten minutes ago: its hook is still on it, and it is not 'no PR' either"},
		{call: "queue.whyIssueRun", args: [{state: "Review", links: ["https://github.com/other/zzz/pull/3", "https://github.com/acme/app/pull/6"], kinds: {"other/zzz#3": "green", "acme/app#6": "closed"}, view: {mergedAt: "2026-11-17T10:00:00Z"}}]},
		{pick: ["cause"], expect: ["unknown (PR other/zzz#3 is outside the flow's repositories: not read)"], why: "a pull request outside the flow's repositories leaves the cause unknown before any merged one is named"},
	]}
}
