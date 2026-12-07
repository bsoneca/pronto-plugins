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
	"gap not elapsed: waiting-gap": {
		in: {app: "brawl-chess", now: _now, lastEnd: _now - 119*_min, lastRun: {outcome: "released"}}
		want: {top: "waiting-gap", driver: "cd", bisects: false, fixFirst: false, record: false}
	}
	"the gap elapsed at 120 min: a run is due, fetching": {
		in: {app: "brawl-chess", now: _now, lastEnd: _now - 120*_min}
		want: {top: "fetching"}
	}
	"no run yet: fetching": {
		in: {app: "brawl-chess", now: _now}
		want: {top: "fetching"}
	}
	"an app's own gap: 60 min is elapsed at 61": {
		in: {app: "brawl-chess", now: _now, lastEnd: _now - 61*_min, gapMin: 60}
		want: {top: "fetching"}
	}
	"a run holds the lock and has written no phase (before its slot, or a cloud rehearsal): fetching": {
		in: {app: "brawl-chess", now: _now, running: true, lastEnd: _now - 130*_min}
		want: {top: "fetching"}
	}
	"waiting for a slot: rehearsing": {
		in: {app: "brawl-chess", now: _now, running: true, active: {app: "brawl-chess", phase: "slot"}}
		want: {top: "rehearsing"}
	}
	"the preview's phase is still rehearsing": {
		in: {app: "brawl-chess", now: _now, running: true, active: {app: "brawl-chess", phase: "preview"}}
		want: {top: "rehearsing"}
	}
	"the release: releasing": {
		in: {app: "brawl-chess", now: _now, running: true, active: {app: "brawl-chess", phase: "release"}}
		want: {top: "releasing"}
	}
	"confirm is still the release: releasing": {
		in: {app: "brawl-chess", now: _now, running: true, active: {app: "brawl-chess", phase: "confirm"}}
		want: {top: "releasing"}
	}
	"release-active is one file for the machine: another app's line is not this app's phase": {
		in: {app: "studio", now: _now, running: true, active: {app: "brawl-chess", phase: "release"}}
		want: {top: "fetching"}
	}
	"a run that released: released, its record to make, nothing to bisect": {
		in: {app: "brawl-chess", now: _now, lastEnd: _now, unhandled: true, lastRun: {outcome: "released"}}
		want: {top: "released", record: true, bisects: false, fixFirst: false}
	}
	"a released run whose flags bookkeeping failed exits 1 and is still released": {
		in: {app: "brawl-chess", now: _now, lastEnd: _now, unhandled: true, exit: 1, lastRun: {outcome: "released"}}
		want: {top: "released", record: true, bisects: false, fixFirst: false}
	}
	"a skipped run exits 0 and is no release: nothing is made": {
		in: {app: "brawl-chess", now: _now, lastEnd: _now - 10*_min, unhandled: true, exit: 0, lastRun: {outcome: "skipped"}}
		want: {top: "waiting-gap", record: false, fixFirst: false, bisects: false}
	}
	"a run a signal stopped (exit 130, outcome stopped): no fix-first, no bisect, no gap": {
		in: {app: "brawl-chess", now: _now, lastEnd: _now - 10*_min, unhandled: true, exit: 130, lastRun: {outcome: "stopped", cause: "signal"}}
		want: {top: "waiting-gap", fixFirst: false, bisects: false, record: false}
	}
	"a failed run (a failed rehearsal): failed, fix-first filed and the bisect started": {
		in: {app: "brawl-chess", now: _now, lastEnd: _now, unhandled: true, exit: 1, lastRun: {outcome: "failed", cause: "rehearsalFailed"}}
		want: {top: "failed", fixFirst: true, bisects: true, record: false}
	}
	"a failed release (no cause of a kind the driver names): failed, bisected, fix-first filed": {
		in: {app: "brawl-chess", now: _now, lastEnd: _now, unhandled: true, exit: 1, lastRun: {outcome: "failed"}}
		want: {top: "failed", fixFirst: true, bisects: true}
	}
	"a rehearsal that gave no verdict (exit 3, 124 or 128 and above): failed, never bisected, still fix-first": {
		in: {app: "brawl-chess", now: _now, lastEnd: _now, unhandled: true, exit: 1, lastRun: {outcome: "failed", cause: "noVerdict"}}
		want: {top: "failed", fixFirst: true, bisects: false}
	}
	"a rehearsal ended past its ceiling (hung): failed, never bisected, still fix-first": {
		in: {app: "brawl-chess", now: _now, lastEnd: _now, unhandled: true, exit: 1, lastRun: {outcome: "failed", cause: "hung"}}
		want: {top: "failed", fixFirst: true, bisects: false}
	}
	"a rehearsal stopped because the preview failed first: never bisected": {
		in: {app: "brawl-chess", now: _now, lastEnd: _now, unhandled: true, exit: 1, lastRun: {outcome: "failed", cause: "rehearsalStopped"}}
		want: {top: "failed", fixFirst: true, bisects: false}
	}
	"a preview that could not be started (its cancel marker): never bisected, no commit blamed": {
		in: {app: "brawl-chess", now: _now, lastEnd: _now, unhandled: true, exit: 1, lastRun: {outcome: "failed", cause: "previewNotStarted"}}
		want: {top: "failed", bisects: false}
	}
	"a tree that moved under the run: never bisected": {
		in: {app: "brawl-chess", now: _now, lastEnd: _now, unhandled: true, exit: 1, lastRun: {outcome: "failed", cause: "treeMoved"}}
		want: {top: "failed", bisects: false}
	}
	"a pre-release check that refused: nothing released, never bisected": {
		in: {app: "brawl-chess", now: _now, lastEnd: _now, unhandled: true, exit: 1, lastRun: {outcome: "failed", cause: "preReleaseRefused"}}
		want: {top: "failed", bisects: false}
	}
	"a failed preview is a verdict: bisected": {
		in: {app: "brawl-chess", now: _now, lastEnd: _now, unhandled: true, exit: 1, lastRun: {outcome: "failed", cause: "previewFailed"}}
		want: {top: "failed", bisects: true}
	}
	"after a failure the gap is waited": {
		in: {app: "brawl-chess", now: _now, lastEnd: _now - 10*_min, lastRun: {outcome: "failed", cause: "rehearsalFailed"}}
		want: {top: "waiting-gap", fixFirst: false}
	}
	"after a failure, main moved past its commit by a change that concerns it: a run starts without the gap": {
		in: {app: "brawl-chess", now: _now, lastEnd: _now - 10*_min, mainMovedConcerning: true, lastRun: {outcome: "failed", cause: "rehearsalFailed"}}
		want: {top: "fetching"}
	}
	"main moving past a released run's commit does not waive the gap": {
		in: {app: "brawl-chess", now: _now, lastEnd: _now - 10*_min, mainMovedConcerning: true, lastRun: {outcome: "released"}}
		want: {top: "waiting-gap"}
	}
	"RELEASE_CRON_NOW starts the run without waiting the gap": {
		in: {app: "brawl-chess", now: _now, lastEnd: _now - 10*_min, forceNow: true, lastRun: {outcome: "released"}}
		want: {top: "fetching"}
	}
	"paused by the owner while the gap is over: paused, not fetching": {
		in: {app: "brawl-chess", now: _now, lastEnd: _now - 200*_min, paused: true}
		want: {top: "paused"}
	}
	"paused wins over RELEASE_CRON_NOW (the run skips first)": {
		in: {app: "brawl-chess", now: _now, lastEnd: _now - 10*_min, paused: true, forceNow: true}
		want: {top: "paused"}
	}
	"paused does not stop a run already going": {
		in: {app: "brawl-chess", now: _now, running: true, active: {app: "brawl-chess", phase: "rehearse"}, paused: true}
		want: {top: "rehearsing"}
	}
	"a release-active line whose run is gone (no lock) is read as no run": {
		in: {app: "brawl-chess", now: _now, running: false, active: {app: "brawl-chess", phase: "rehearse"}, lastEnd: _now - 5*_min}
		want: {top: "waiting-gap"}
	}
	"the lead drives while its lease was touched 29 min ago": {
		in: {app: "brawl-chess", now: _now, lastEnd: _now - 5*_min, driverTouched: _now - 29*_min}
		want: {top: "waiting-gap", driver: "lead"}
	}
	"the lead's lease at 30 min is stale (cd's find -mmin -30): cd drives": {
		in: {app: "brawl-chess", now: _now, lastEnd: _now - 5*_min, driverTouched: _now - 30*_min}
		want: {top: "waiting-gap", driver: "cd"}
	}
	"no lease: cd drives": {
		in: {app: "brawl-chess", now: _now, lastEnd: _now - 5*_min}
		want: {driver: "cd", top: "waiting-gap"}
	}
}

// Each case answers as #Release says: a mismatch is a conflict, so the vet fails.
_releaseChecks: {
	for n, c in releaseCases {
		(n): (#Release & {in: c.in}) & c.want
	}
}
