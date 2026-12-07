// release-cron's preview environment and cancel marker (PRONTO-1076, ../../release-cron/cron.js): `up` is told where the marker is, and a queued slot claim of its own gives up for it (tests/slot.ts); `down` is told nothing, and
// nothing here sets a slot wait.
package unit

cases: {
	"the preview's up gets the release lane and the cancel marker, its down only the lane, and no slot wait is set": {suite: "cron", steps: [
		{call: "cron.previewEnv", args: [{PATH: "/usr/bin", HOME: "/h"}, "/state/preview.cancel.7", true], expect: {PATH: "/usr/bin", HOME: "/h", STACK_PRIORITY: "release", STACK_CANCEL_FILE: "/state/preview.cancel.7", RELEASE_CRON_PREVIEW_CANCEL: "/state/preview.cancel.7"}},
		{call: "cron.previewEnv", args: [{PATH: "/usr/bin", HOME: "/h"}, "/state/preview.cancel.7", false], expect: {PATH: "/usr/bin", HOME: "/h", STACK_PRIORITY: "release"}, why: "down is never cancelled: no marker, so nothing of its gives up"},
		{call: "cron.previewEnv", args: [{STACK_WAIT_MINUTES: "30", STACK_CANCEL_FILE: "/elsewhere", RELEASE_CRON_PREVIEW_CANCEL: "/elsewhere", STACK_PRIORITY: "ci"}, "/state/preview.cancel.7", false], expect: {STACK_WAIT_MINUTES: "30", STACK_PRIORITY: "release"}, why: "the run's own slot wait is kept; a marker it holds is not passed on to down"},
		{call: "cron.previewEnv", args: [{STACK_WAIT_MINUTES: "30", STACK_CANCEL_FILE: "/elsewhere"}, "/state/preview.cancel.7", true], expect: {STACK_WAIT_MINUTES: "30", STACK_PRIORITY: "release", STACK_CANCEL_FILE: "/state/preview.cancel.7", RELEASE_CRON_PREVIEW_CANCEL: "/state/preview.cancel.7"}, why: "a marker the run's environment holds never decides it"},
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
