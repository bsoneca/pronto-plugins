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
	// the run is `--check --build` (releases nothing, takes a registry lease for its build)
	check: *false | bool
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
	// the steps after the reopen ran with a kubeconfig other than the release's
	newKubeconfig: *false | bool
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
	newKubeconfig: true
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

pruneBookkeeping: "check lease not deleted": {
	why: "a --check --build cannot delete its registry lease: it says so in words of its own and writes no prune outcome in the live release's record, which a check never changes"
	check: true
	switches: lease_delete_fail: ""
	exit: 3
	says: ["MAINTENANCE FAILED", "the check released nothing", "was not released"]
	silent: ["released, but the registry maintenance failed"]
	sshStarts:     1
	recordWritten: false
	outcome:       ""
	pruneRan:      false
	lockGone:      true
}

// `settle-maintenance` alone, over a lock and a lease the case sets up: what it frees, what it records, what it answers. `lock` is whose
// the collector's lock is ("" none, "mine" the holder the call names, "other" another's); `failure` is the prune's error (null: it passed).
#Settle: {
	why:     string
	failure: *null | string
	pending: *"" | string
	lock:    *"" | "mine" | "other"
	// the files made in the fake kubectl's state folder, with their content (as the release cases' `switches`)
	switches: *{} | {[string]: string}
	// a registry lease of the release exists
	lease: *true | bool
	// text the answer has ("" for an empty answer)
	notes: string
	// what is left
	lockGone:  bool
	leaseGone: bool
	// "" when no outcome landed in the record
	outcome: "" | "true" | "false" | "pending"
}

settle: [string]: #Settle

settle: "prune passed": {
	why:       "a prune that passed: the lease is deleted, the outcome is recorded as done, nothing to report"
	notes:     ""
	lockGone:  true
	leaseGone: true
	outcome:   "true"
}

settle: "prune deferred": {
	why:       "a prune that deferred: recorded as pending, nothing to report"
	pending:   "releases are in flight"
	notes:     ""
	lockGone:  true
	leaseGone: true
	outcome:   "pending"
}

settle: "failed prune frees its own lock": {
	why:       "a prune that failed leaves its lock only when the lock is still its own: it is freed"
	failure:   "the registry did not answer"
	lock:      "mine"
	notes:     "the registry did not answer"
	lockGone:  true
	leaseGone: true
	outcome:   "false"
}

settle: "another collector's lock stays": {
	why:       "a lock another collector holds is never deleted"
	failure:   "the registry did not answer"
	lock:      "other"
	notes:     "the registry did not answer"
	lockGone:  false
	leaseGone: true
	outcome:   "false"
}

settle: "a kept lock stays": {
	why:       "a lock the prune kept on purpose (its work may still run) is left to expire, even though it is this collector's"
	failure:   "[lock kept] the collection may still run, so its lock is kept until it expires"
	lock:      "mine"
	notes:     "[lock kept]"
	lockGone:  false
	leaseGone: true
	outcome:   "false"
}

settle: "lease not deleted after a passed prune": {
	why:       "a prune that passed and a lease that cannot be deleted: the outcome is recorded as failed, with the lease named"
	switches: lease_delete_fail: ""
	notes:     "was not released"
	lockGone:  true
	leaseGone: false
	outcome:   "false"
}

settle: "outcome not written after a passed prune": {
	why:       "a prune that passed and an outcome whose write fails: the lease is deleted, the answer says the outcome could not be recorded, and no outcome is in the record"
	switches: record_prune_fail: ""
	notes:     "the prune's outcome could not be recorded"
	lockGone:  true
	leaseGone: true
	outcome:   ""
}
