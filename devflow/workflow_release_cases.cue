// The release machine of workflow_release.cue (#Release) held to cases, as data: each says the facts
// release-cron's state holds and the state the loop is in, who drives it and what is set going. `cue vet
// -c=false ./devflow` fails when #Release answers otherwise.
package devflow

releaseCases: [string]: {
	in: #ReleaseIn
	want: {
		top:       string
		driver?:   "lead" | "cd"
		bisects?:  bool
		fixFirst?: bool
		record?:   bool
	}
}

_min: 60000
_now: 1790000000000

releaseCases: {
	"gap not elapsed: waiting-gap, whether the last run released or failed": {
		in: {now: _now, lastEnd: _now - 119*_min}
		want: {top: "waiting-gap", driver: "cd", bisects: false, fixFirst: false, record: false}
	}
	"the gap elapsed at 120 min: a run is due, fetching": {
		in: {now: _now, lastEnd: _now - 120*_min}
		want: {top: "fetching"}
	}
	"no run yet: fetching": {
		in: {now: _now}
		want: {top: "fetching"}
	}
	"an app's own gap: 60 min is elapsed at 61": {
		in: {now: _now, lastEnd: _now - 61*_min, gapMin: 60}
		want: {top: "fetching"}
	}
	"a live run before its phase is written: fetching": {
		in: {now: _now, pidAlive: true, phase: "fetch", lastEnd: _now - 130*_min}
		want: {top: "fetching"}
	}
	"waiting for a slot: rehearsing": {
		in: {now: _now, pidAlive: true, phase: "slot"}
		want: {top: "rehearsing"}
	}
	"the rehearsal and the preview beside it: rehearsing": {
		in: {now: _now, pidAlive: true, phase: "rehearse+preview"}
		want: {top: "rehearsing"}
	}
	"the release: releasing": {
		in: {now: _now, pidAlive: true, phase: "release"}
		want: {top: "releasing"}
	}
	"confirm is still the release: releasing": {
		in: {now: _now, pidAlive: true, phase: "confirm"}
		want: {top: "releasing"}
	}
	"a run that ended with exit 0: released, its record to make, nothing to bisect": {
		in: {now: _now, phase: "ended", exit: 0, lastEnd: _now}
		want: {top: "released", record: true, bisects: false, fixFirst: false}
	}
	"a run that ended failed on a failed rehearsal: failed, fix-first filed and the bisect started": {
		in: {now: _now, phase: "ended", exit: 1, rehearsalExit: 1, lastEnd: _now}
		want: {top: "failed", fixFirst: true, bisects: true, record: false}
	}
	"a failed release (the rehearsal passed): failed, bisected, fix-first filed": {
		in: {now: _now, phase: "ended", exit: 1, rehearsalExit: 0, lastEnd: _now}
		want: {top: "failed", fixFirst: true, bisects: true}
	}
	"a rehearsal that exited 3 gave no verdict: failed, never bisected, still fix-first": {
		in: {now: _now, phase: "ended", exit: 1, rehearsalExit: 3, lastEnd: _now}
		want: {top: "failed", fixFirst: true, bisects: false}
	}
	"a rehearsal killed by its wrapper's timeout (124): never bisected": {
		in: {now: _now, phase: "ended", exit: 1, rehearsalExit: 124, lastEnd: _now}
		want: {top: "failed", bisects: false}
	}
	"a rehearsal that a signal stopped (137, 128 and above): never bisected": {
		in: {now: _now, phase: "ended", exit: 1, rehearsalExit: 137, lastEnd: _now}
		want: {top: "failed", bisects: false}
	}
	"a rehearsal's exit 2 is a verdict: bisected": {
		in: {now: _now, phase: "ended", exit: 1, rehearsalExit: 2, lastEnd: _now}
		want: {top: "failed", bisects: true}
	}
	"a failure never ends the loop: after it the gap is waited, then fetching": {
		in: {now: _now, lastEnd: _now - 10*_min}
		want: {top: "waiting-gap", fixFirst: false}
	}
	"paused by the owner while the gap is over: paused, not fetching": {
		in: {now: _now, lastEnd: _now - 200*_min, paused: true}
		want: {top: "paused"}
	}
	"paused does not stop a run already going": {
		in: {now: _now, pidAlive: true, phase: "rehearse", paused: true}
		want: {top: "rehearsing"}
	}
	"a release-active file whose pid is gone is stale: read as no run": {
		in: {now: _now, pidAlive: false, phase: "rehearse", lastEnd: _now - 5*_min}
		want: {top: "waiting-gap"}
	}
	"the lead drives while its lease was touched 30 min ago": {
		in: {now: _now, lastEnd: _now - 5*_min, driverTouched: _now - 30*_min}
		want: {top: "waiting-gap", driver: "lead"}
	}
	"the lead's lease at 31 min is stale: cd drives": {
		in: {now: _now, lastEnd: _now - 5*_min, driverTouched: _now - 31*_min}
		want: {top: "waiting-gap", driver: "cd"}
	}
	"no lease: cd drives": {
		in: {now: _now, lastEnd: _now - 5*_min}
		want: {driver: "cd", top: "waiting-gap"}
	}
}

// Each case answers as #Release says: a mismatch is a conflict, so the vet fails.
_releaseChecks: {
	for n, c in releaseCases {
		(n): (#Release & {in: c.in}) & c.want
	}
}
