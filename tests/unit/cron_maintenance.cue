// The target's maintenanceExit (release-cron/schema.cue): the exit of a release, or of a preview's `up`, that means "live, its maintenance failed"
// (the node engine's 3). Named by the target, never defaulted; the driver's release path is held by release-cron/maintenance_test.sh.
package unit

cases: {
	"the exit a target names is live with its maintenance failed, and no other exit is": {suite: "cron", steps: [
		{call: "cron.maintenanceFailed", args: [3, 3], expect: true, why: "the named exit"},
		{call: "cron.maintenanceFailed", args: [3, null], expect: false, why: "a target that names none: another engine's exit 3 keeps failing the run"},
		{call: "cron.maintenanceFailed", args: [0, 3], expect: false, why: "exit 0 is the release as before"},
		{call: "cron.maintenanceFailed", args: [255, 3], expect: false, why: "ssh's own failure is never it"},
		{call: "cron.maintenanceFailed", args: [1, 3], expect: false, why: "any other exit fails"},
	]}
	"a preview whose up ends with the named exit is up: the probes run, down runs; a failed probe still fails it": {suite: "cron", steps: [
		{call: "cronlock.previewDrive", args: [{upCode: 3, maintenanceExit: 3}], expect: {events: ["up", "ask / x2", "ask /player/1", "down"], bad: [], downCode: 0, waited: 0, deadline: 600}, why: "up exited 3, the target's maintenanceExit: the probes run and down follows"},
		{call: "cronlock.previewDrive", args: [{upCode: 3}], expect: {events: ["up", "down"], bad: ["the preview (mise run up) failed (exit 3)"], downCode: 0, waited: 0, deadline: 600}, why: "a target that names none: exit 3 fails the preview, as before"},
		{call: "cronlock.previewDrive", args: [{upCode: 3, maintenanceExit: 3, answers: {"/player/1": [502]}}], expect: {events: ["up", "ask / x2", "ask /player/1", "down"], bad: ["player /player/1: 502, expected 200"], downCode: 0, waited: 0, deadline: 600}, why: "the named exit does not excuse a probe that fails"},
		{call: "cronlock.previewDrive", args: [{upCode: 1, maintenanceExit: 3}], expect: {events: ["up", "down"], bad: ["the preview (mise run up) failed (exit 1)"], downCode: 0, waited: 0, deadline: 600}, why: "another exit still fails"},
		{call: "cronlock.previewDrive", args: [{upCode: 255, maintenanceExit: 3}], expect: {events: ["up"], bad: ["the preview (mise run up) lost its connection (exit 255): what runs on the node is unknown, so it is not removed and its record stays"], downCode: null, waited: 0, deadline: 600}, why: "ssh's 255 is unchanged: no down, the record stays"},
	]}
}
