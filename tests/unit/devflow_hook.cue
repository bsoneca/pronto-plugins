// The board hook's pull request step (PRONTO-5039; devflow/hook.ts `tell`) on a fake board and a fake clock (tests/unit/devflow_hook.js):
// a read of the issue that fails is told apart from an issue that is not there, tried again for a bounded time (the waits are flow.js
// backoff, or until the shared breaker closes), and said with its reason; one that still fails exits 1 with an annotation, so the job shows
// red and the merge, which does not wait for this job, is not held.
package unit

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

	"a board read that keeps failing stops inside two minutes and exits 1 with an annotation naming the reason": {suite: "devflow", steps: [
		{call: "hookrun.run", args: [{reads: ["down"]}], holds: {
			code: 1, reads: 8, wrote: [],
			waits: [2000, 4000, 8000, 16000, 30000, 30000, 30000],
			say: "::error::ACME-7: the board could not be told about pull request #5 (plane GET /workspaces/acme/issues/ACME-7/: 503 bad gateway); its issue was not moved: re-run this job",
		}, why: "the waits add to 120 s and the eighth failure is final; nothing was written, and it is never 'not on the board'"},
		{call: "hookrun.run", args: [{reads: ["down"], warn: true}], holds: {code: 1}, why: "--warn is for a missing key or issue, never for a board that could not be read"},
	]}

	"an issue the board answers 404 for is not on the board: warned with --warn, asked once": {suite: "devflow", steps: [
		{call: "hookrun.run", args: [{reads: ["missing"], warn: true}], holds: {code: 0, say: "ACME-7 is not on the board", reads: 1, waits: [], wrote: []}, why: "a 404 is final at once, and --warn passes it"},
		{call: "hookrun.run", args: [{reads: ["missing"]}], holds: {code: 1, say: "ACME-7 is not on the board", reads: 1, waits: []}, why: "without --warn it fails the job, as before"},
	]}

	"a read refused by the open breaker waits until it closes, and gives up when that is past the limit": {suite: "devflow", steps: [
		{call: "hookrun.run", args: [{reads: ["breaker", "ok"], breaker: 20000}], holds: {code: 0, say: "#7 Review → Merged", waits: [21000], reads: 2}, why: "breaker open for 20 s: one wait of 21 s, not a 2 s guess"},
		{call: "hookrun.run", args: [{reads: ["breaker"], breaker: 600000}], holds: {code: 1, waits: [], reads: 1}, why: "a breaker open for ten minutes is not waited out: the job ends at once and says why"},
	]}

	"a 404 from a later call is a failure of the board, not a missing issue": {suite: "devflow", steps: [
		{call: "hookrun.run", args: [{later: "missing"}], holds: {
			code: 1, reads: 8, wrote: [],
			say: "::error::ACME-7: the board could not be told about pull request #5 (plane GET /workspaces/acme/issues/ACME-7/: 404 {\"detail\":\"not found\"}); its issue was not moved: re-run this job",
		}, why: "only the issue's own read says it is not there; a 404 of its links is tried again like any failure"},
	]}
}
