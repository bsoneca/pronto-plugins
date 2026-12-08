// release-cron's preview environment and cancel marker (PRONTO-1076, ../../release-cron/cron.js): `up` is told where the marker is, and a queued slot claim of its own gives up for it (tests/slot.ts); `down` is told nothing, and
// nothing here sets a slot wait.
package unit

cases: {
	"the preview's up is told the cancel marker in RELEASE_CRON_PREVIEW_CANCEL only, its down nothing, and no slot wait or STACK_CANCEL_FILE is set": {suite: "cron", steps: [
		{call: "cron.previewEnv", args: [{PATH: "/usr/bin", HOME: "/h"}, "/state/preview.cancel.7", true], expect: {PATH: "/usr/bin", HOME: "/h", STACK_PRIORITY: "release", RELEASE_CRON_PREVIEW_CANCEL: "/state/preview.cancel.7"}, why: "the app sets STACK_CANCEL_FILE from it on the one command that may be cancelled: a claim a command starts later never gives up"},
		{call: "cron.previewEnv", args: [{PATH: "/usr/bin", HOME: "/h"}, "/state/preview.cancel.7", false], expect: {PATH: "/usr/bin", HOME: "/h", STACK_PRIORITY: "release"}, why: "down is never cancelled: no marker"},
		{call: "cron.previewEnv", args: [{STACK_WAIT_MINUTES: "30", STACK_CANCEL_FILE: "/elsewhere", RELEASE_CRON_PREVIEW_CANCEL: "/elsewhere", STACK_PRIORITY: "ci"}, "/state/preview.cancel.7", false], expect: {STACK_WAIT_MINUTES: "30", STACK_PRIORITY: "release"}, why: "the run's own slot wait is kept; a marker it holds is not passed on to down"},
		{call: "cron.previewEnv", args: [{STACK_WAIT_MINUTES: "30", STACK_CANCEL_FILE: "/elsewhere"}, "/state/preview.cancel.7", true], expect: {STACK_WAIT_MINUTES: "30", STACK_PRIORITY: "release", RELEASE_CRON_PREVIEW_CANCEL: "/state/preview.cancel.7"}, why: "a STACK_CANCEL_FILE the run's environment holds never reaches up"},
	]}
	"a leftover cancel marker is removed before up, and any error but not found stops the preview": {suite: "cron", steps: [
		{call: "cronlock.markerReset", args: ["none"], expect: {said: "", removed: true}, why: "nothing there: nothing to say"},
		{call: "cronlock.markerReset", args: ["stale"], expect: {said: "", removed: true}, why: "a leftover is removed, so it cannot cancel this run's up"},
		{call: "cronlock.markerReset", args: ["folder"], expect: {said: "the preview's cancel marker /state/preview.cancel.1 cannot be removed (Directory not empty): the preview is not started", removed: true}, why: "a folder in its place would be read as a cancel: the run does not go on to up"},
	]}
	"a cancel marker that cannot be written is said once and never throws": {suite: "cron", steps: [
		{call: "cronlock.markerWrite", args: [{}], expect: {first: true, second: true, wrote: 2, said: 0, line: false}},
		{call: "cronlock.markerWrite", args: [{writeFails: true}], expect: {first: false, second: false, wrote: 0, said: 1, line: true}, why: "one line for two failures"},
		{call: "cronlock.markerWrite", args: [{writeFails: true, sayThrows: true}], expect: {first: false, second: false, wrote: 0, said: 0, line: false}, why: "a log that fails cannot fail the run"},
	]}
	"a preview's up that gave up its queued slot claim for the cancel is no failure; any other exit still is": {suite: "cron", steps: [
		{call: "cronlock.previewDrive", args: [{upCode: 75, stopped: true, sayEvents: true}], expect: {events: ["up", "say the preview's up gave up its queued slot claim: the run was cancelled", "down"], bad: [], downCode: 0, waited: 0, deadline: 600}, why: "cancelled: down still runs, and nothing is reported as a new failure"},
		{call: "cronlock.previewDrive", args: [{upCode: 75, stopped: false}], expect: {events: ["up", "down"], bad: ["the preview (mise run up) failed (exit 75)"], downCode: 0, waited: 0, deadline: 600}, why: "75 with no cancel is just an exit"},
		{call: "cronlock.previewDrive", args: [{upCode: 1, stopped: true}], expect: {events: ["up", "down"], bad: ["the preview (mise run up) failed (exit 1)"], downCode: 0, waited: 0, deadline: 600}, why: "another failure is kept even when the run is cancelled"},
	]}
}

cases: "the cancel markers of runs that are gone are found by their names, and a marker of a live run or another file is left (PRONTO-1076)": {suite: "cron", steps: [
		{call: "cronlock.markersGone", args: [["preview.cancel.10", "preview.cancel.11", "preview.cancel.x", "lock", "preview.cancel.12.tmp", "preview.cancel.13"], [11]], expect: ["preview.cancel.10", "preview.cancel.13"], why: "only a name of the form preview.cancel.<pid> whose pid is gone"},
	]}
cases: "a marker that could not be made ready is a no-verdict cause of its own (PRONTO-1076)": {suite: "cron", steps: [
		{call: "cron.failureOf", args: ["previewNotStarted", {why: "the preview's cancel marker /s/preview.cancel.1 cannot be removed (Directory not empty): the preview is not started"}], expect: {why: "the preview could not be started: the preview's cancel marker /s/preview.cancel.1 cannot be removed (Directory not empty): the preview is not started: nothing released", cause: "previewNotStarted"}, why: "the machine's fault, named as such"},
		{call: "cron.noVerdictRun", args: ["x", "previewNotStarted"], expect: true, why: "no commit is blamed or bisected for it"},
		{call: "cron.noVerdictRun", args: ["x", "previewFailed"], expect: false, why: "a preview that ran and failed still is a verdict"},
	]}
cases: "install and uninstall see a live run in the lock's pid file, and only a missing file is no run (PRONTO-3281)": {
	suite: "cron"
	steps: [
		{call: "cronlock.liveRunOf", args: [{text: "4242\n", alive: [4242]}], expect: 4242, why: "a live holder is a run under way"},
		{call: "cronlock.liveRunOf", args: [{text: "4242\n", alive: []}], expect: 0, why: "a holder that is gone is no run"},
		{call: "cronlock.liveRunOf", args: [{text: "4242 x", alive: [4242]}], expect: 0, why: "what slot.ts would not have written is no pid (holderPid's rule)"},
		{call: "cronlock.liveRunOf", args: [{text: "", alive: [1]}], expect: 0, why: "an empty pid file names nobody"},
		{call: "cronlock.liveRunOf", args: [{code: "ENOENT", alive: []}], expect: 0, why: "no lock, no run"},
		{call: "cronlock.liveRunOf", args: [{code: "EACCES", alive: []}], expect: "threw EACCES: read", why: "an unreadable lock is not read as no run"},
	]
}
