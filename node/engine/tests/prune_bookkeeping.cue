package tests

// What follows a release's registry prune (release.nu `settle-maintenance`): the release is live and its own record is written, so a failure
// of the bookkeeping (the prune's outcome, the collector's lock, the release's registry lease, the API itself) ends the command with status 3,
// "released, maintenance failed", and never as a failed release; a failure of the release's own record still fails it, before any prune.
// `release_test.nu` runs each case as a whole release over fakes of kubectl and ssh. `switches` are the fake kubectl's files (fixtures/fake-kubectl),
// the sandbox's prune itself failing (that is the maintenance failure the bookkeeping then records).

#PruneBookkeeping: {
	why: string
	// the files made in the fake kubectl's state folder, with their content
	switches: {[string]: string}
	exit: 0 | 1 | 3
	// text the command's output has, and text it has not
	says: [...string]
	silent: [...string]
	// ssh processes started: the release's tunnel is the first, a second is the one reopen
	sshStarts: 1 | 2
	// the release's own record (which revision serves) is in the namespace
	recordWritten: bool
	// the prune's outcome in the record: "" when none landed
	outcome: "" | "true" | "false" | "pending"
	// the collector reached the registry (the prune ran)
	pruneRan: bool
	// the collector's lock is gone at the end
	lockGone: bool
	...
}

pruneBookkeeping: [string]: #PruneBookkeeping

pruneBookkeeping: control: {
	why:           "the control: a prune that fails, a healthy API: recorded, status 3, one tunnel"
	switches: {}
	exit: 3
	says: ["MAINTENANCE FAILED", "released, but the registry maintenance failed"]
	silent: ["opening a new one"]
	sshStarts:     1
	recordWritten: true
	outcome:       "false"
	pruneRan:      true
	lockGone:      true
}

pruneBookkeeping: "outcome not recorded": {
	why: "the write of the prune's outcome fails: the release stays released, maintenance failed"
	switches: record_prune_fail: ""
	exit: 3
	says: ["MAINTENANCE FAILED", "the prune's outcome could not be recorded", "[SUCCESS] Released"]
	silent: ["the release is live, but the prune's outcome could not be recorded"]
	sshStarts:     1
	recordWritten: true
	outcome:       ""
	pruneRan:      true
	lockGone:      true
}

pruneBookkeeping: "release record not written": {
	why: "the release's own record fails to write: that is a failed release, before any prune"
	switches: record_release_fail: ""
	exit: 1
	silent: ["MAINTENANCE FAILED", "released, but the registry maintenance failed"]
	sshStarts:     1
	recordWritten: false
	outcome:       ""
	pruneRan:      false
	lockGone:      true
}

pruneBookkeeping: "lease not deleted": {
	why: "the release's registry lease cannot be deleted: maintenance failed, recorded with it, not a failed release"
	switches: lease_delete_fail: ""
	exit: 3
	says: ["MAINTENANCE FAILED", "was not released", "released, but the registry maintenance failed"]
	sshStarts:     1
	recordWritten: true
	outcome:       "false"
	pruneRan:      true
	lockGone:      true
}

pruneBookkeeping: "lock freed after a failed delete": {
	why: "the collector's lock could not be deleted at the end of the prune: it is deleted again, by its holder, before the command ends"
	switches: lock_delete_fail_once: ""
	exit: 3
	says: ["MAINTENANCE FAILED", "released, but the registry maintenance failed"]
	sshStarts:     1
	recordWritten: true
	outcome:       "false"
	pruneRan:      true
	lockGone:      true
}

pruneBookkeeping: "hung tunnel reopened": {
	why: "the API does not answer through a tunnel whose ssh lives: one new tunnel, then the bookkeeping is done"
	switches: api_down_first: "1"
	exit: 3
	says: ["opening a new one, once", "released, but the registry maintenance failed"]
	sshStarts:     2
	recordWritten: true
	outcome:       "false"
	pruneRan:      true
	lockGone:      true
}

pruneBookkeeping: "api never answers": {
	why: "the API answers through neither tunnel: one reopen and no more, the bookkeeping is reported as not done, the release is live"
	switches: api_down: ""
	exit: 3
	says: ["opening a new one, once", "does not answer through a new tunnel either", "the registry's bookkeeping was not done", "[SUCCESS] Released"]
	sshStarts:     2
	recordWritten: true
	outcome:       ""
	pruneRan:      true
	lockGone:      true
}
