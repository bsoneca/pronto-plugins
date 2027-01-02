package unit

import "list"

// The cue wrapper and vetted.ts (machine/), against a small CUE module: what a vet and an export keep,
// and what the wrapper replays (PRONTO-11). Moved from bsoneca/pronto's tools/machine (PRONTO-484).
cases: "vetted.ts keeps a vet's seconds with its key and reports what a hit saves": {
	suite: "machine"
	steps: [
		{call: "machine.vetRoundTrip"},
		{keep: "r"},
		{get: "first", matches: "^run vet\\nrun \\.\\nkey [0-9a-f]{64}\\nskipped 0\\nsaved 0.00$", why: "an unseen vet is run whole, with nothing skipped or saved"},
		{use: "r"},
		{get: "second", expect: "skipped 1\nsaved 12.00", why: "after a record of a 12 s run, the same vet has no key to run: all skipped, 12 s saved"},
		{use: "r"},
		{get: "entry", expect: "12.00", why: "the entry's file holds the seconds of its evaluation"},
	]
}
cases: "vetted.ts keeps an export's seconds beside its entry and prune keeps them together": {
	suite: "machine"
	steps: [
		{call: "machine.exportRoundTrip"},
		{keep: "r"},
		{get: "keyExit", expect: 1, why: "before a store: a miss"},
		{use: "r"},
		{get: "hitExit", expect: 0},
		{use: "r"},
		{get: "saved", expect: "7\n", why: "export-saved says the 7 s CUE_RUN_SECS gave the store"},
		{use: "r"},
		{get: "files", expect: ["entry", "entry.secs"], why: "the entry and its seconds; the orphan's seconds file is gone after a prune"},
	]
}
cases: "the cue wrapper replays an unchanged export it ran at once, outside the pool (PRONTO-11)": {
	suite: "machine"
	steps: [
		{call: "machine.wrapperExport"},
		{keep: "r"},
		{get: "codes", expect: [0, 0, 0, 0, 0, 0]},
		{use: "r"},
		{get: "first", expect: "run 1\n", why: "an export never seen is evaluated"},
		{use: "r"},
		{get: "firstReplayed", expect: false},
		{use: "r"},
		{get: "second", expect: "run 1\n", why: "the same export again, its learned peak under CUE_DIRECT_GB: the first run's bytes, not evaluated"},
		{use: "r"},
		{get: "secondReplayed", expect: true, why: "it says it was not evaluated again"},
		{use: "r"},
		{get: "off", expect: "run 2\n", why: "CUE_EXPORTED=off evaluates"},
		{use: "r"},
		{get: "small", expect: "run 3\n", why: "an export that took less CPU than CUE_REPLAY_MIN_S is evaluated, never looked up"},
		{use: "r"},
		{get: "file", expect: "run 4\n", why: "an export to a file (-o) evaluates"},
		{use: "r"},
		{get: "changed", expect: "run 5\n", why: "a changed input evaluates"},
		{use: "r"},
		{get: "changedReplayed", expect: false},
		{use: "r"},
		{get: "log", expect: ["export\tmiss", "export\thit", "export\tmiss"], why: "the cache log counts the direct path's exports too: a miss, the hit, the changed input's miss; what skipped the cache logs nothing"},
	]
}
cases: "the engine's fake-cue, the cue wrapper, a mise shim, another fake-cue and plain-cue never run each other for ever, on any PATH or CUE_BUDGET_REAL (PRONTO-4799)": {
	suite: "machine"
	steps: [
		{call: "machine.fakeCueWithWrapper"},
		{keep: "r"},
		{get: "names", expect: ["fakeFirst", "wrapperFirst", "noReal", "realOnly", "plainCueKeg", "miseShim", "twoFakes", "slashes", "doubleSlash", "relative", "throughLink", "privateVar", "inheritedFake", "inheritedWrapper", "inheritedOwn", "inheritedBare", "inheritedReal"], why: "the layouts: fake-cue and the wrapper in both orders, no real cue, none of the wrapper, plain-cue with its keg, a shim that starts the wrapper, two fakes, the fake's folder with a trailing or doubled slash, relative, through a link and as /private/var, and a CUE_BUDGET_REAL that is another fake, the wrapper, the fake itself, a bare name or the real cue"},
		{use: "r"},
		{get: "killed", expect: [for _ in list.Range(0, 17, 1) {false}], why: "the guard, proved on 40 sleeps before the first layout, cut no run: it kills its own process group past 20 processes or 15 s"},
		{use: "r"},
		{get: "nogroup", expect: [for _ in list.Range(0, 17, 1) {false}], why: "every run was a process group of its own, the guard's condition to watch it"},
		{use: "r"},
		{get: "left", expect: [for _ in list.Range(0, 17, 1) {0}], why: "no process of a run outlived it"},
		{use: "r"},
		{get: "codes", expect: [0, 0, 127, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0], why: "the real cue's answer in every layout; at once, 127, when only wrappers are left"},
		{use: "r"},
		{get: "outs", expect: [for i, _ in list.Range(0, 17, 1) {[if i == 2 {""}, "answer"][0]}], why: "the real cue ran once, and fake-cue's postgres owner rewrite still applies to what it printed"},
		{use: "r"},
		{get: "noRealNamesIt", expect: true, why: "without a real cue it says so"},
	]
}
cases: "slot.ts backfills: a lighter claim passes the head of the line when the room is idle, and the head is protected once it has waited (PRONTO-1900)": {
	suite: "machine"
	steps: [
		{call: "machine.backfill"},
		{keep: "r"},
		{get: "incident", expect: true, why: "a release holds 10 of 15 and a weight-10 head waits for it: a claim of 1 fits the 5 idle"},
		{use: "r"},
		{get: "fillsRoomOnly", expect: false, why: "passers fill the room the head leaves and no more: 10 held + 2 + 2 ahead + 2 is over 15"},
		{use: "r"},
		{get: "fillsRoomFirst", expect: true, why: "the first passer still fits"},
		{use: "r"},
		{get: "shadowAdmits", expect: true, why: "release 8 + ordinary 3 held, aged head 6, claim 4: 3 + 4 + 6 fit once the release ends"},
		{use: "r"},
		{get: "shadowRefuses", expect: false, why: "release 4 + ordinary 9 held, aged head 6, claim 1: 9 + 1 + 6 is over 15"},
		{use: "r"},
		{get: "youngNoRelease", expect: true, why: "no release, a young head: the aging window lets a claim that fits pass"},
		{use: "r"},
		{get: "agedNoRelease", expect: false, why: "no release, an aged head: the line drains for it"},
		{use: "r"},
		{get: "fitsBeforeHeadYoung", expect: true, why: "a ticket ahead of the head that fits keeps first come first served; a young head lets the claim pass"},
		{use: "r"},
		{get: "fitsBeforeHeadAged", expect: false, why: "the same behind an aged head waits"},
		{use: "r"},
		{get: "headAheadYoung", expect: 5, why: "behind a young head the claim waits for what fits now: the ticket ahead of it and the passer"},
		{use: "r"},
		{get: "headAheadAged", expect: 13, why: "behind an aged head it also waits for what the tickets before the head reserved (3) and the head's room (10)"},
		{use: "r"},
		{get: "overBudgetHead", expect: true, why: "a claim on an empty pool runs whatever it weighs"},
		{use: "r"},
		{get: "overBudgetHeadAged", expect: false, why: "a head heavier than the budget, aged, is waited for: it runs alone on the empty pool (its own claim, above)"},
		{use: "r"},
		{get: "emptyLine", expect: 0, why: "with nothing older there is nothing to wait behind"},
		{use: "r"},
		{get: "releaseHeadAged", expect: false, why: "a release at the head is protected at once: a claim of 6 beside the 10 held does not pass it"},
		{use: "r"},
		{get: "releaseClaimUnchanged", expect: 4, why: "a release claim counts only the older releases"},
		{use: "r"},
		{get: "heldUnchanged", expect: false, why: "a claim held by a release (no room beside it) is still held"},
		{use: "r"},
		{get: "vetoNotHead", expect: true, why: "a passer is no head of an empty line: the memory veto (PRONTO-1752) still applies to it"},
		{use: "r"},
		{get: "vetoHead", expect: false, why: "the true head of the line is never vetoed"},
		{use: "r"},
		{get: "releaseBehindOrdinaryVetoed", expect: false, why: "a release claim behind older ordinary tickets under 20% free memory is still the head: never vetoed"},
		{use: "r"},
		{get: "releaseBehindReleaseVetoed", expect: true, why: "behind an older release it is not the head"},
		{use: "r"},
		{get: "releaseTicketAhead", expect: 14, why: "a release ticket ahead keeps the line first come first served: the claim waits behind every older weight"},
		{use: "r"},
		{get: "shadowCountsReserve", expect: 13, why: "the shadow test counts what the tickets before the head reserved: 4 held + 3 before + 1 passer + 10 head is over 15, so the passer waits and the aged head's room (3 before + 10) is what the line reserves; without the reserve in the shadow test the passer goes and the claim waits behind 14, without it in the sum behind 10, without it in either behind 11"},
		{use: "r"},
		{get: "releaseAheadAgedHead", expect: true, why: "a release holds 10 of 15, an ordinary ticket of weight 6 is aged and a release of weight 10 (which does not fit beside the one that holds) is behind it: the head is the ordinary ticket and it is aged, so the note names it (the early return said false)"},
		{use: "r"},
		{get: "releaseHeadYoungNotAged", expect: false, why: "a release head that does not fit and asked 1 s ago has not waited STACK_HEAD_WAIT: the note must not say it did"},
		{use: "r"},
		{get: "memHeadHeavyHolder", expect: false, why: "an ordinary claim with nothing ahead is not the head of the line on a pool where a heavy claim holds: the memory veto applies to it"},
		{use: "r"},
		{get: "e2eBeside", expect: 0, why: "end to end: a live release holds 10 of 15 and a weight-10 ticket waits; slot.ts --weight 1 runs and exits 0"},
		{use: "r"},
		{get: "e2eDrains", expect: true, why: "end to end: with no release and the head past STACK_HEAD_WAIT the claim waits (it is still waiting when the timeout stops it, so it does not exit 0)"},
	]
}
cases: "a release's strict read of another pool skips an entry or queue folder it cannot read, and says so, instead of waiting for ever (PRONTO-2701)": {
	suite: "machine"
	steps: [
		{call: "machine.foreignSkip"},
		{keep: "r"},
		{get: "threw", expect: false, why: "an unreadable job entry and an unlistable cue-queue do not throw"},
		{use: "r"},
		{get: "strictCount", expect: 1, why: "the readable ordinary claim is still counted (a live gate of weight 3)"},
		{use: "r"},
		{get: "skippedEntry", expect: true, why: "the unreadable entry is named on stderr"},
		{use: "r"},
		{get: "skippedQueue", expect: true, why: "so is the unlistable queue folder"},
	]
}
cases: "slot.ts holds a claim for a live release in another account's pool, and only for that, and trusts only its own pool (PRONTO-762)": {
	suite: "machine"
	steps: [
		{call: "machine.foreignHold"},
		{keep: "r"},
		{get: "live", expect: true, why: "a live release record of the wanted uid on disk (real files, not writable by others, its process started before the write) holds"},
		{use: "r"},
		{get: "onlyBad", expect: false, why: "a record whose weight is a symlink, and one whose weight is group-writable, hold nothing"},
		{use: "r"},
		{get: "waiting", expect: true, why: "a release's waiting ticket in queue/ holds too (894 holds while a release waits)"},
		{use: "r"},
		{get: "waitingGroupWritable", expect: false, why: "a group-writable ticket does not"},
		{use: "r"},
		{get: "groupWritablePool", expect: false, why: "a pool dir that others can write is not believed"},
		{use: "r"},
		{get: "ownUidRefused", expect: false, why: "a hold pool owned by this account's own uid is refused, whatever it holds"},
		{use: "r"},
		{get: "ownGood", expect: true, why: "this account's own pool, mode 755, is trusted"},
		{use: "r"},
		{get: "ownOpen", expect: false, why: "this account's own pool with mode 777 is refused (a squatted or loosened path)"},
		{use: "r"},
		{get: "dead", expect: false, why: "a dead pid holds nothing"},
		{use: "r"},
		{get: "reused", expect: false, why: "a process that started after the record is a reused pid, no release"},
		{use: "r"},
		{get: "reusedWithinSlack", expect: true, why: "ps's whole seconds: a start a second and a half after the record's mtime is still its own"},
		{use: "r"},
		{get: "unknownStart", expect: false, why: "a start time that cannot be read is never a hold"},
		{use: "r"},
		{get: "symlinkFile", expect: false, why: "a weight file that is a link is not read as a hold"},
		{use: "r"},
		{get: "symlinkDir", expect: false, why: "a record dir that is a link is not a hold"},
		{use: "r"},
		{get: "wrongUid", expect: false, why: "a file another uid than STACK_HOLD_UID owns is not a hold"},
		{use: "r"},
		{get: "wrongDirUid", expect: false, why: "nor a dir"},
		{use: "r"},
		{get: "groupWritableFile", expect: false, why: "a group-writable record file is not believed"},
		{use: "r"},
		{get: "otherWritableDir", expect: false, why: "nor an other-writable dir"},
		{use: "r"},
		{get: "older", expect: false, why: "a record older than STACK_RELEASE_HOLD_MAX hours stops holding"},
		{use: "r"},
		{get: "weightZero", expect: false, why: "a release record weighs above 0"},
		{use: "r"},
		{get: "notRelease", expect: false, why: "a record without prio=release is no release"},
		{use: "r"},
		{get: "otherPid", expect: false, why: "a record whose pid is not the dir's holder is no release"},
		{use: "r"},
		{get: "badPid", expect: false, why: "an unparsable pid is ignored"},
		{use: "r"},
		{get: "none", expect: false, why: "an empty pool holds nothing"},
		{use: "r"},
		{get: "ticketLive", expect: true, why: "a live waiting release ticket holds"},
		{use: "r"},
		{get: "ticketDead", expect: false, why: "a dead ticket's pid holds nothing"},
		{use: "r"},
		{get: "ticketReused", expect: false, why: "a ticket whose process started after its name's time is a reused pid"},
		{use: "r"},
		{get: "ticketOld", expect: false, why: "a ticket older than the hours cap stops holding"},
		{use: "r"},
		{get: "ticketPlain", expect: false, why: "a ticket without release=1 is no release"},
		{use: "r"},
		{get: "ticketWeightZero", expect: false, why: "a release ticket weighs above 0"},
		{use: "r"},
		{get: "ticketFields", expect: true, why: "release=1 is read after nested, mem and cores, as the claim's scan reads it"},
		{use: "r"},
		{get: "ticketAfterWhat", expect: false, why: "a release=1 inside the what is not the mark"},
		{use: "r"},
		{get: "ticketPrio", expect: true, why: "prio=release, the field this copy writes, is read after nested, mem and cores"},
		{use: "r"},
		{get: "ticketPrioNormal", expect: false, why: "prio=normal is the field; a release=1 after it is in the what"},
		{use: "r"},
		{get: "ticketPrioWeight0", expect: false, why: "a weight-0 prio=release ticket holds nothing"},
		{use: "r"},
		{get: "heldPrioTicket", expect: true, why: "another account's live prio=release ticket holds"},
		{use: "r"},
		{get: "uidUnset", expect: -1, why: "STACK_HOLD_UID unset: no hold"},
		{use: "r"},
		{get: "uidEmpty", expect: -1, why: "STACK_HOLD_UID empty is not uid 0: no hold"},
		{use: "r"},
		{get: "uidSigned", expect: -1, why: "STACK_HOLD_UID must be digits"},
		{use: "r"},
		{get: "uidText", expect: -1, why: "digits only"},
		{use: "r"},
		{get: "poolsTwo", expect: "/a:501,/b:502", why: "STACK_HOLD_POOLS: two path:uid entries, in order (PRONTO-2544)"},
		{use: "r"},
		{get: "poolsOwn", expect: "/a:501", why: "this account's own pool is not another's"},
		{use: "r"},
		{get: "poolsBad", expect: 0, why: "a relative path, a non-digit, an empty or a signed uid, an empty path: no entry"},
		{use: "r"},
		{get: "poolsPair", expect: "/a:501,/b:502", why: "the single pair is one more entry"},
		{use: "r"},
		{get: "poolsOnce", expect: 1, why: "a pool named twice counts once"},
		{use: "r"},
		{get: "poolsNone", expect: 0, why: "nothing set: no change"},
		{use: "r"},
		{get: "uidOwn", expect: -1, why: "this account's own uid is refused"},
		{use: "r"},
		{get: "uidOther", expect: 501, why: "another account's uid is read"},
		{use: "r"},
		{get: "uidZero", expect: 0, why: "0 spelled out is root's uid, read"},
		{use: "r"},
		{get: "trustSymlink", expect: false, why: "an own-pool path that is a link is refused"},
		{use: "r"},
		{get: "trustOther", expect: false, why: "one another account owns is refused"},
		{use: "r"},
		{get: "trust777", expect: false, why: "one every account can write is refused"},
		{use: "r"},
		{get: "trust775", expect: false, why: "one the group can write is refused"},
		{use: "r"},
		{get: "trustGood", expect: true, why: "one only we can write is used"},
		{use: "r"},
		{get: "claimWeight0", expect: true, why: "a weight-0 claim is admitted while a release holds"},
		{use: "r"},
		{get: "claimWeight3", expect: false, why: "a claim with a weight waits while a release holds"},
		{use: "r"},
		{get: "besideUnder", expect: true, why: "a release runs, none waits, load1 7 under 18: beside"},
		{use: "r"},
		{get: "besideOver", expect: false, why: "load1 at 18 is not under 18: held"},
		{use: "r"},
		{get: "besideWaiting", expect: false, why: "a waiting release keeps its room: held"},
		{use: "r"},
		{get: "besideUnknown", expect: false, why: "an unknown load admits nothing beside a release"},
		{use: "r"},
		{get: "besideNoRelease", expect: false, why: "only a running release is a rehearsal to run beside"},
		{use: "r"},
		{get: "admitUnder", expect: true, why: "a gate (3) beside a rehearsal (8 of 15) under load 18 is admitted"},
		{use: "r"},
		{get: "holdOver", expect: false, why: "the same gate at load1 20 waits"},
		{use: "r"},
		{get: "besideFull", expect: false, why: "beside a rehearsal, a claim whose weight does not fit waits"},
		{use: "r"},
		{get: "besideRunnerFull", expect: false, why: "beside a rehearsal a runner job must fit too"},
		{use: "r"},
		{get: "besideAhead", expect: false, why: "beside a rehearsal the older tickets reserve their room"},
		{use: "r"},
		{get: "besideForeign", expect: false, why: "never beside another account's release: its weight is not in this pool"},
		{use: "r"},
		{get: "heldBeside", expect: true, why: "a claim beside a rehearsal with no room still waits for the release: its deadline resets"},
		{use: "r"},
		{get: "heldRelease", expect: false, why: "a release claim is never held by a release"},
		{use: "r"},
		{get: "heldWeight0", expect: false, why: "a weight-0 claim is never held"},
		{use: "r"},
		{get: "olderBesideKeeps", expect: true, why: "an older weighted ticket that fits beside a release keeps its place, whatever the arriving claim's weight: a weight-0 cue claim cannot take the memory it reserved"},
		{use: "r"},
		{get: "olderHeldSkipped", expect: false, why: "with no room beside the release, the older weighted ticket is held and skipped, as before"},
		{use: "r"},
		{get: "olderBesideFull", expect: false, why: "beside a release, an older ticket whose weight does not fit is still skipped"},
		{use: "r"},
		{get: "olderReleaseKept", expect: true, why: "an older release ticket that fits is kept, beside or not"},
		{use: "r"},
		{get: "poolWeight0Low", expect: true, why: "a weight-0 claim with an older weighted ordinary ticket, a local release and load under the bar: room beside"},
		{use: "r"},
		{get: "poolWeight0Foreign", expect: false, why: "another account's release leaves no room beside, for the older tickets too"},
		{use: "r"},
		{get: "poolWeight0NoOlder", expect: false, why: "no older weighted ordinary ticket: nothing to judge, no load read"},
		{use: "r"},
		{get: "poolRelease", expect: false, why: "a release claim reads nothing and judges none beside, as before"},
		{use: "r"},
		{get: "poolWeighted", expect: true, why: "a weighted claim's own beside, already read"},
		{use: "r"},
		{get: "poolReadFails", matches: "\\| cause: Requires sys access$", why: "a weight-0 claim whose load read fails is failed with the read's cause, never kept waiting behind every older ticket in silence (bsoneca/pronto#1555)"},
		{use: "r"},
		{get: "holdLoadUnset", expect: 18, why: "an unset STACK_HOLD_LOAD is one load per core"},
		{use: "r"},
		{get: "holdLoadEmpty", expect: 18, why: "an empty STACK_HOLD_LOAD is one load per core"},
		{use: "r"},
		{get: "holdLoadSet", expect: 12, why: "a valid STACK_HOLD_LOAD is used"},
		{use: "r"},
		{get: "holdLoadZero", matches: "STACK_HOLD_LOAD.*\"0\"", why: "an explicit 0 fails loudly, naming the variable and the value (bsoneca/pronto#1555)"},
		{use: "r"},
		{get: "holdLoadNegative", matches: "STACK_HOLD_LOAD.*\"-3\"", why: "an explicit negative fails loudly"},
		{use: "r"},
		{get: "holdLoadGarbage", matches: "STACK_HOLD_LOAD.*\"abc\"", why: "an explicit non-number fails loudly, never the default"},
		{use: "r"},
		{get: "nestOfRelease", expect: true, why: "a release's nested claim is one"},
		{use: "r"},
		{get: "nestOfUnrelated", expect: false, why: "an ordinary gate's nested claim while an unrelated release runs is not"},
		{use: "r"},
		{get: "nestTopLevel", expect: false, why: "a release's top-level claim is not nested"},
		{use: "r"},
		{get: "nestDeadAncestor", expect: false, why: "a nested claim whose release ancestor is dead (no holder) is not"},
		{use: "r"},
		{get: "nestedUnmarkedAdmitted", expect: true, why: "a release's nested cue claim skips an unmarked (old-format) ordinary ticket: it waits for the release, so counting its memory deadlocks"},
		{use: "r"},
		{get: "nestedMarkedWaits", expect: false, why: "a marked ordinary ticket may be admitted beside the release, so its memory still counts and the nested claim waits"},
		{use: "r"},
		{get: "nestedUnmarkedOrdinaryClaim", expect: false, why: "a claim that is not a release's nested one still counts an unmarked ticket, as before"},
		{use: "r"},
		{get: "ticketMarkRoundTrip", expect: "{\"weight\":3,\"nested\":false,\"mem\":4,\"cores\":2,\"release\":false,\"marked\":true,\"what\":\"gate x\"}", why: "ticketText writes the marker and parseTicket reads it back, leaving the label alone"},
		{use: "r"},
		{get: "ticketOldText", expect: "{\"weight\":3,\"nested\":false,\"mem\":4,\"cores\":2,\"release\":false,\"marked\":false,\"what\":\"gate x\"}", why: "an old ticket text parses as unmarked"},
		{use: "r"},
		{get: "ticketMarkedRelease", expect: "{\"weight\":8,\"nested\":false,\"release\":true,\"marked\":true,\"what\":\"beside=1 r\"}", why: "only the first word after the priority is the marker: a label that repeats it keeps it"},
		{use: "r"},
		{get: "loadRead", expect: 7, why: "load1 is the first of the machine's three load averages"},
		{use: "r"},
		{get: "loadFails", expect: "load1 could not be read beside a release (Deno.loadavg): Requires sys access | cause: Requires sys access", why: "a failed read fails the claim with its cause, never a hold that moves its deadline for the whole release (PRONTO-1020)"},
		{use: "r"},
		{get: "loadEmpty", expect: "load1 could not be read beside a release (Deno.loadavg): no number, got undefined", why: "a read with no number fails as a failed read does, never a load that admits nothing or everything"},
	]
}

// The run owner (harness/files/tests/slot.ts, PRONTO-684): who a run's members are, over tables given as data.
cases: "the run owner plans a run's members from a table, reuses of a pid included, and fails closed on a read it cannot make": {
	suite: "machine"
	steps: [
		{call: "machine.ownPure"},
		{keep: "r"},
		{use: "r"},
		{get: "basic", expect: [101], why: "a live process of this uid attributed to the root and started after it is a member; another's responsible pid, and another uid, are not"},
		{use: "r"},
		{get: "beforeRoot", expect: [], why: "a process that started before the root cannot be its member, whatever it says"},
		{use: "r"},
		{get: "zombie", expect: [], why: "a zombie is not signalled: its parent reaps it"},
		{use: "r"},
		{get: "reusedOurs", expect: [102], why: "the root's pid now held by Q (another start time): what was attributed to it and began before Q is the run's"},
		{use: "r"},
		{get: "reusedNamedSkipped", expect: ["103"], why: "and what began after Q is skipped, named: it is Q's own, never ours"},
		{use: "r"},
		{get: "reusedHoldersOwn", expect: [], why: "a root whose pid is held by another process, and everything attributed to that pid started after it: nothing is planned"},
		{use: "r"},
		{get: "reusedHoldersOwnDead", expect: [], why: "the same for a dead run's record: Q's processes are never reaped as the old run's"},
		{use: "r"},
		{get: "errMembers", expect: [109], why: "a read error on one pid does not hide a member that read fine"},
		{use: "r"},
		{get: "errSkipped", expect: ["106:gone", "107:another account's", "108:another account's"], why: "ESRCH is a pid gone, EPERM and a read error on another uid's pid are skipped"},
		{use: "r"},
		{get: "esrchFails", expect: 0, why: "ESRCH is not a failure"},
		{use: "r"},
		{get: "eperm", expect: 0, why: "another uid's EPERM is skipped, not a failure"},
		{use: "r"},
		{get: "otherUidRead", expect: 0, why: "a read error on a pid of another uid is skipped"},
		{use: "r"},
		{get: "ownUidRead", expect: 1, why: "a read error on a live pid of this uid fails the plan, closed"},
		{use: "r"},
		{get: "timedOutThenReadable", expect: {errno: 0, reads: 3, pauses: 2}, why: "a read that timed out (errno 60) twice and then answers is read: the pid is a member candidate, not a failure"},
		{use: "r"},
		{get: "alwaysTimedOut", expect: {errno: 60, reads: 3, pauses: 2}, why: "a read that times out every time is read three times, then fails closed with its errno"},
		{use: "r"},
		{get: "readableFirst", expect: {errno: 0, reads: 1, pauses: 0}, why: "a read that answers is not repeated"},
		{use: "r"},
		{get: "notTransient", expect: {errno: 22, reads: 1, pauses: 0}, why: "an error that is not a timeout is not read again"},
		{use: "r"},
		{get: "linuxTimedOut", expect: {errno: 0, reads: 2}, why: "a /proc read that timed out is mapped to Linux's ETIMEDOUT (110) and read again"},
		{use: "r"},
		{get: "linuxErrnos", expect: [3, 1, 4, 11, 110, -1], why: "a /proc read maps gone to ESRCH, not ours to EPERM, interrupted, would-block and timed out to the errnos read again, and anything else to -1 (closed)"},
		{use: "r"},
		{get: "goneNotRetried", expect: [1, 1], why: "ESRCH and EPERM are answers about the pid, never retried"},
		{use: "r"},
		{get: "budgetStops", expect: {errno: 60, reads: 2, pauses: [10], left: 15}, why: "a table read's retry budget bounds the waiting: a pause that would pass it is not taken and the row fails closed with its errno"},
		{use: "r"},
		{get: "errnoZeroed", expect: {stale: 60, errno: 0}, why: "errno is zeroed before a call, so what is read after it is that call's"},
		{use: "r"},
		{get: "sleepsNotSpins", expect: {waited: true, idle: true}, why: "waiting between tries sleeps and does not keep a core busy"},
		{use: "r"},
		{get: "listError", expect: ["the process list could not be read: proc_listallpids returned -1 (errno 1)"], why: "a list that cannot be read fails with its cause"},
		{use: "r"},
		{get: "age", expect: 2000, why: "a member's age is the clock's now less its start (µs to ms)"},
		{use: "r"},
		{get: "deadRuns", expect: ["200:201", "300:301"], why: "a run whose supervisor is alive is not dead; one whose supervisor's pid now has another start time is, and its members are planned; the clock and the table are given"},
		{use: "r"},
		{get: "deadListError", expect: [1], why: "a dead-run reap on a list that cannot be read fails every record, closed"},
		{use: "r"},
		{get: "linuxMembers", expect: [110, 111, 114, 117, 119], why: "on Linux the members are the root's subtree and the orphans (the supervisor's, or init's once it is gone) that carry its PRONTO_RUN marker, with theirs; not the supervisor's own children (115), one with another run's marker (118), or one whose parent is init (112)"},
		{use: "r"},
		{get: "linuxDead", expect: [[119]], why: "a dead supervisor's run is reaped by its marker: the orphan init took is found, an unmarked process is not"},
		{use: "r"},
		{get: "linuxDeadReused", expect: [[122]], why: "a reused root pid's child is not planned; a marked orphan under a subreaper that is not init is"},
		{use: "r"},
		{get: "linuxUnreadable", expect: [116], why: "a child of the supervisor whose environ cannot be read is skipped and said, never signalled"},
		{use: "r"},
		{get: "nestedSupervisorGone", expect: 0, why: "a responsible pid whose run's supervisor is gone is not a live run: a claim there owns"},
		{use: "r"},
		{get: "nestedByResponsible", expect: 300, why: "a process whose responsible pid is a root with a live record is inside that run"},
		{use: "r"},
		{get: "nestedRootReused", expect: 0, why: "a responsible pid whose process now has another start time is no run's root"},
		{use: "r"},
		{get: "nestedByAncestry", expect: 300, why: "a live supervisor with a record on the parent chain makes a process nested: the moment before the root's record has its name"},
		{use: "r"},
		{get: "nestedSupervisorReused", expect: 0, why: "a supervisor pid with another start time is not one"},
		{use: "r"},
		{get: "notNested", expect: 0, why: "a process under no run owns"},
		{use: "r"},
		{get: "nestedThrows", expect: true, why: "a table that cannot be read throws: nested or not is not guessed"},
		{use: "r"},
		{get: "movedSent", expect: [], why: "a member whose start time changed between the list and the signal is skipped: nothing is sent to its pid"},
		{use: "r"},
		{get: "movedSurvivors", expect: [], why: "and it is no survivor"},
		{use: "r"},
		{get: "movedFailed", expect: [], why: "and no failure"},
		{use: "r"},
		{get: "stubbornSurvivors", expect: 1, why: "a member still there after TERM and KILL is a survivor"},
		{use: "r"},
		{get: "stubbornNamed", expect: "pid 101 (age N, stubborn)", why: "named by pid, age and command"},
		{use: "r"},
		{get: "stubbornListed", expect: 1, why: "and listed as left running"},
		{use: "r"},
		{get: "deniedFailed", expect: true, why: "a signal that cannot be sent fails the run, closed"},
		{use: "r"},
		{get: "recordOfOwn", expect: 50, why: "a keeper's record is the one of its own supervisor, though an older run's done record has the same root pid"},
		{use: "r"},
		{get: "recordOfOld", expect: "done", why: "and the old one is found only by its own supervisor"},
		{use: "r"},
		{get: "recordOfNone", expect: 0, why: "with only the old record, a keeper finds none: it plans against and deletes nothing of another run"},
	]
}
cases: "a short-lived parent's detached Apple sleep is stopped when the run passes": {
	suite: "machine"
	steps: [
		{call: "machine.ownProbe", args: [{mode: "orphan"}]},
		{keep: "r"},
		{get: "launched", expect: true, why: "the root and its detached sleeper started"},
		{use: "r"},
		{get: "code", expect: 0, why: "the run passes"},
		{use: "r"},
		{get: "sleepGone", expect: true, why: "the sleeper, detached by a double fork and setsid from a parent that had already exited, is gone"},
		{use: "r"},
		{get: "named", expect: true, why: "and is said: left running by the run's label"},
		{use: "r"},
		{get: "recordGone", expect: true, why: "the run's ledger record is gone"},
	]
}
cases: "a short-lived parent's detached Apple sleep is stopped when the owner gets TERM": {
	suite: "machine"
	steps: [
		{call: "machine.ownProbe", args: [{mode: "wait", signal: "SIGTERM"}]},
		{keep: "r"},
		{get: "launched", expect: true, why: "the root and its detached sleeper started"},
		{use: "r"},
		{get: "nonzero", expect: true, why: "TERM ends the run nonzero"},
		{use: "r"},
		{get: "code", expect: 130, why: "130, as every listener here has ended"},
		{use: "r"},
		{get: "sleepGone", expect: true, why: "the sleeper is gone"},
		{use: "r"},
		{get: "recordGone", expect: true, why: "the ledger is clean"},
	]
}
cases: "a short-lived parent's detached Apple sleep is stopped when the owner gets INT": {
	suite: "machine"
	steps: [
		{call: "machine.ownProbe", args: [{mode: "wait", signal: "SIGINT"}]},
		{keep: "r"},
		{get: "launched", expect: true, why: "the root and its detached sleeper started"},
		{use: "r"},
		{get: "code", expect: 130, why: "INT ends the run 130"},
		{use: "r"},
		{get: "sleepGone", expect: true, why: "the sleeper is gone"},
	]
}
cases: "a short-lived parent's detached Apple sleep is stopped when the owner gets HUP": {
	suite: "machine"
	steps: [
		{call: "machine.ownProbe", args: [{mode: "wait", signal: "SIGHUP"}]},
		{keep: "r"},
		{get: "launched", expect: true, why: "the root and its detached sleeper started"},
		{use: "r"},
		{get: "code", expect: 129, why: "HUP ends the run 129"},
		{use: "r"},
		{get: "sleepGone", expect: true, why: "the sleeper is gone"},
	]
}
cases: "another run's detached sleep is never signalled": {
	suite: "machine"
	steps: [
		{call: "machine.ownProbe", args: [{mode: "wait", signal: "SIGTERM", foreign: true}]},
		{keep: "r"},
		{get: "launched", expect: true, why: "the root and its detached sleeper started"},
		{use: "r"},
		{get: "sleepGone", expect: true, why: "this run's sleeper is gone"},
		{use: "r"},
		{get: "foreignKept", expect: true, why: "the other owned run's sleeper is still running"},
		{use: "r"},
		{get: "foreignGone", expect: true, why: "and goes only when its own owner is stopped"},
	]
}
cases: "a member that ignores TERM is KILLed and the run still ends": {
	suite: "machine"
	steps: [
		{call: "machine.ownProbe", args: [{mode: "orphan", ignore: true}]},
		{keep: "r"},
		{get: "launched", expect: true, why: "the root and its detached sleeper started"},
		{use: "r"},
		{get: "code", expect: 0, why: "the run passes"},
		{use: "r"},
		{get: "sleepGone", expect: true, why: "the sleeper that ignored TERM is gone after the 5 s and a KILL"},
		{use: "r"},
		{get: "named", expect: true, why: "and is said"},
	]
}
cases: "a claim inside a run does not own, and the outer owner stops what it left": {
	suite: "machine"
	steps: [
		{call: "machine.ownProbe", args: [{nested: true}]},
		{keep: "r"},
		{get: "launched", expect: true, why: "the root and its detached sleeper started"},
		{use: "r"},
		{get: "code", expect: 0, why: "the run passes"},
		{use: "r"},
		{get: "sleepGone", expect: true, why: "the outer owner stopped the sleeper the inner claim's command left"},
		{use: "r"},
		{get: "named", expect: true, why: "as the outer run's"},
		{use: "r"},
		{get: "innerNamed", expect: false, why: "the inner one owned nothing, so it names nothing"},
	]
}
cases: "the responsibility calls exist and are inherited across setsid": {
	suite: "machine"
	steps: [
		{call: "machine.ownSpi"},
		{keep: "r"},
		{get: "symbols", expect: true, why: "the library and its calls (on macOS the responsibility SPI) open: an OS update that breaks them turns this red the same day"},
		{use: "r"},
		{get: "inherited", expect: true, why: "a process detached by a double fork and setsid has the root's responsible pid (Linux: it is the root's descendant)"},
		{use: "r"},
		{get: "selfNotRoots", expect: true, why: "this process, which started the root, is not attributed to it"},
	]
}
cases: "a keeper killed leaves no run: the command it ran is stopped and the run fails": {
	suite: "machine"
	steps: [
		{call: "machine.ownKeeperKilled"},
		{keep: "r"},
		{get: "launched", expect: true, why: "the run started"},
		{use: "r"},
		{get: "nonzero", expect: true, why: "the run fails, with the cause"},
		{use: "r"},
		{get: "cmdGone", expect: true, why: "the command is told TERM and KILL directly, its keeper gone"},
		{use: "r"},
		{get: "recordGone", expect: true, why: "the ledger is clean"},
	]
}
cases: "a SIGKILLed supervisor's run is ended by its keeper": {
	suite: "machine"
	steps: [
		{call: "machine.ownSupervisorKilled"},
		{keep: "r"},
		{get: "launched", expect: true, why: "the run started and its sleeper was detached"},
		{use: "r"},
		{get: "cmdGone", expect: true, why: "the keeper sees its supervisor gone and stops the command"},
		{use: "r"},
		{get: "sleepGone", expect: true, why: "and what the run left"},
		{use: "r"},
		{get: "keeperGone", expect: true, why: "and ends itself, not 12 h later"},
		{use: "r"},
		{get: "recordGone", expect: true, why: "removing the run's record and folder"},
	]
}
cases: "a supervisor killed after its keeper started the command and before the root was recorded: the keeper stops all the run owns": {
	suite: "machine"
	steps: [
		{call: "machine.ownBarrier", args: ["before"]},
		{keep: "r"},
		{get: "launched", expect: true, why: "the run started and its detached descendant, which ignores TERM, is running"},
		{use: "r"},
		{get: "cmdGone", expect: true, why: "the command is stopped"},
		{use: "r"},
		{get: "sleepGone", expect: true, why: "and the descendant that hid by setsid and ignores TERM: told KILL"},
		{use: "r"},
		{get: "keeperGone", expect: true, why: "and the keeper ends itself"},
		{use: "r"},
		{get: "recordGone", expect: true, why: "leaving no record and no keeper folder in the pool"},
		{use: "r"},
		{get: "bystanderKept", expect: true, why: "an unrelated process of the same account, started after the keeper, is left alone"},
		{use: "r"},
		{get: "reuseKept", expect: true, why: "signal() given a pid with a start time that is not the process's (a reused pid) answers changed and leaves the process alone"},
	]
}
cases: "a supervisor killed after the root was recorded: the keeper stops all the run owns": {
	suite: "machine"
	steps: [
		{call: "machine.ownBarrier", args: ["after"]},
		{keep: "r"},
		{get: "launched", expect: true, why: "the run started and its detached descendant, which ignores TERM, is running"},
		{use: "r"},
		{get: "cmdGone", expect: true, why: "the command is stopped"},
		{use: "r"},
		{get: "sleepGone", expect: true, why: "and the descendant that hid by setsid and ignores TERM: told KILL"},
		{use: "r"},
		{get: "keeperGone", expect: true, why: "and the keeper ends itself"},
		{use: "r"},
		{get: "recordGone", expect: true, why: "leaving no record and no keeper folder in the pool"},
		{use: "r"},
		{get: "bystanderKept", expect: true, why: "an unrelated process of the same account, started after the keeper, is left alone"},
		{use: "r"},
		{get: "reuseKept", expect: true, why: "signal() given a pid with a start time that is not the process's (a reused pid) answers changed and leaves the process alone"},
	]
}
cases: "a run that ends normally: the owner stops what its command left": {
	suite: "machine"
	steps: [
		{call: "machine.ownBarrier", args: ["normal"]},
		{keep: "r"},
		{get: "exited", expect: true, why: "the owner returns the command's code, 0"},
		{use: "r"},
		{get: "launched", expect: true, why: "the run started and its detached descendant, which ignores TERM, is running"},
		{use: "r"},
		{get: "cmdGone", expect: true, why: "the command is stopped"},
		{use: "r"},
		{get: "sleepGone", expect: true, why: "and the descendant that hid by setsid and ignores TERM: told KILL"},
		{use: "r"},
		{get: "keeperGone", expect: true, why: "and the keeper ends itself"},
		{use: "r"},
		{get: "recordGone", expect: true, why: "leaving no record and no keeper folder in the pool"},
	]
}
cases: "a child killed by SIGKILL reads as signal 9, as the memory watchdog's retry needs": {
	suite: "machine"
	steps: [
		{call: "machine.ownSignals"},
		{keep: "r"},
		{get: "killed", expect: 9, why: "SIGKILL is 9, not 1"},
		{use: "r"},
		{get: "term", expect: 15, why: "TERM is 15"},
		{use: "r"},
		{get: "hup", expect: 1, why: "HUP is 1"},
		{use: "r"},
		{get: "none", expect: 0, why: "no signal is 0"},
	]
}
cases: "an owned command gets its stdin and gives its stdout, stderr and exit code as a plain child does": {
	suite: "machine"
	steps: [
		{call: "machine.ownPlain"},
		{keep: "r"},
		{get: "code", expect: 3, why: "its exit code"},
		{use: "r"},
		{get: "stdout", expect: "in\n", why: "its stdin reached it, and its stdout came back"},
		{use: "r"},
		{get: "stderr", expect: true, why: "and its stderr"},
	]
}
cases: "a run with no label is named by its executable, never by an argument; own is refused off macOS": {
	suite: "machine"
	steps: [
		{call: "machine.ownLabel"},
		{keep: "r"},
		{get: "clean", expect: true, why: "neither the derived label nor the record text carries the token"},
		{use: "r"},
		{get: "what", expect: "curl", why: "the label is the executable's basename"},
		{use: "r"},
		{get: "record", expect: "1 prio=normal curl", why: "the ledger's record text has the label alone"},
		{use: "r"},
		{get: "empty", expect: "command", why: "an empty argv still has a label"},
		{use: "r"},
		{get: "gate", expect: "saytw integrate@local", why: "a sayt run keeps its target, a fixed verb the machine's lanes read (a gate is integrate@local)"},
		{use: "r"},
		{get: "gateArg", expect: "saytw", why: "but never an argument that is not a target"},
		{use: "r"},
		{get: "linux", expect: "slot: own needs macOS; on Linux a run's descendants are not owned", why: "the own verb says why it refuses on Linux"},
		{use: "r"},
		{get: "mac", expect: "ok", why: "and does not refuse on macOS"},
	]
}
cases: "a leftover is named by its executable, pid and age, never by an argument": {
	suite: "machine"
	steps: [
		{call: "machine.ownNames"},
		{keep: "r"},
		{get: "noArgs", expect: true, why: "the description of a process whose command line carries a token has no argument text"},
		{use: "r"},
		{get: "text", expect: "pid 42 (age 1m, curl)", why: "the pid, the age and the executable's basename"},
		{use: "r"},
		{get: "exe", expect: "tool", why: "a path is cut to its basename"},
		{use: "r"},
		{get: "realNoSecret", expect: true, why: "the real read of a live process gives its executable only, one word, no token"},
		{use: "r"},
		{get: "real", expect: "sleep", why: "the sleep a shell exec'd into"},
	]
}
cases: "a stop that never returns still ends the run in the kill, within the grace": {
	suite: "machine"
	steps: [
		{call: "machine.ownStopHangs"},
		{keep: "r"},
		{get: "ended", expect: true, why: "the run ends though its stop callback never resolves"},
		{use: "r"},
		{get: "code", expect: 124, why: "as a timeout"},
		{use: "r"},
		{get: "withinGrace", expect: true, why: "within the grace plus the teardown, not 20 s"},
	]
}
cases: "the ledger is read only from a folder and regular files that are ours, never a link or a FIFO": {
	suite: "machine"
	steps: [
		{call: "machine.ownLedger"},
		{keep: "r"},
		{get: "entries", expect: [10], why: "the regular file is read; the symlink to it and the FIFO are ignored, the FIFO without blocking"},
		{use: "r"},
		{get: "otherUidDir", expect: [], why: "a runs folder that is another uid's is ignored whole"},
		{use: "r"},
		{get: "openDir", expect: [], why: "so is one others can write, though its entry is ours"},
		{use: "r"},
		{get: "fileOurs", expect: true, why: "our regular file is usable"},
		{use: "r"},
		{get: "fileOther", expect: false, why: "another uid's file is not"},
		{use: "r"},
		{get: "link", expect: false, why: "a link is not"},
		{use: "r"},
		{get: "fifo", expect: false, why: "neither is a FIFO or any other non-regular file"},
	]
}
cases: "the keeper keeps polling while its supervisor is alive, however long, and ends the run once it is gone": {
	suite: "machine"
	steps: [
		{call: "machine.keeperDecides"},
		{keep: "r"},
		{get: "alive", expect: "keep", why: "a live supervisor is kept: the keeper has no 12 h exit"},
		{use: "r"},
		{get: "gone", expect: "exit", why: "no such pid"},
		{use: "r"},
		{get: "reused", expect: "exit", why: "another process at the pid"},
		{use: "r"},
		{get: "zombie", expect: "exit", why: "a zombie supervisor is gone"},
		{use: "r"},
		{get: "unreadable", expect: "keep", why: "a read that failed says nothing"},
	]
}
cases: "the keeper starts under the deno that runs the suite, whatever dashes its command has (PRONTO-3220)": {
	suite: "machine"
	steps: [
		{call: "machine.keeperStarts"},
		{keep: "r"},
		{get: "done", expect: "3 0", why: "the command ran and exited 3: deno 2.5.0 refused eval -A, and read the command's -c as its own --config"},
		{use: "r"},
		{get: "code", expect: 3, why: "the keeper ends with the command's code once released"},
		{use: "r"},
		{get: "stdout", expect: "--|-A|--config|", why: "the command's arguments reach it unchanged, dashes included"},
	]
}
cases: "two owned runs begun at once in one process keep ledger entries of their own": {
	suite: "machine"
	steps: [
		{call: "machine.ownConcurrent"},
		{get: "codes", expect: "0,0", why: "neither run fails removing the other's pending file (PRONTO-1199)"},
	]
}
cases: "two Linux runs owned by one supervisor reap only their own orphan trees": {
	suite: "machine"
	steps: [
		{call: "machine.concurrentMembers", expect: [[11, 12], [21, 22]], why: "each marker identifies one orphan and its unmarked child, even after both roots exit"},
	]
}
cases: "a holder's unreadable pid file is an error, only a missing one is nobody": {
	suite: "machine"
	steps: [
		{call: "machine.holderRead"},
		{get: "held", expect: "0,error,4242,error", why: "missing is 0, unreadable or not a pid fails loudly, a pid is read"},
	]
}
cases: "the pool's lock is retried only while another chooser holds it": {
	suite: "machine"
	steps: [
		{call: "machine.choosingLock"},
		{keep: "r"},
		{get: "broken", expect: "error", why: "a lock that cannot be made fails, it does not retry for ever"},
		{use: "r"},
		{get: "free", expect: "ran", why: "a free lock runs the function"},
	]
}

// PRONTO-892 (Codex on bsoneca/pronto#1520, slot.ts).
cases: "a job whose reservation cannot be rewritten fails, stopping its command before it gives its claim back": {
	suite: "machine"
	steps: [
		{call: "machine.samplerFails"},
		{keep: "r"},
		{get: "code", expect: 125, why: "the sampler's failure is the job's, not swallowed as a released record"},
		{use: "r"},
		{get: "said", expect: true},
		{use: "r"},
		{get: "stoppedEarly", expect: true, why: "the command, which sleeps 25 s, was stopped"},
		{use: "r"},
		{get: "childGone", expect: true},
	]
}
cases: "a claim reaps only the run folders runDir made: directories of this account, named whole, with a dead pid": {
	suite: "machine"
	steps: [
		{call: "machine.runFoldersReaped"},
		{keep: "r"},
		{get: "dir", expect: "reaped"},
		{use: "r"},
		{get: "gate", expect: "reaped"},
		{use: "r"},
		{get: "backup", expect: "kept", why: "gate.backup.<pid> is no run folder: a pid is read from its one place only"},
		{use: "r"},
		{get: "extra", expect: "kept"},
		{use: "r"},
		{get: "short", expect: "kept"},
		{use: "r"},
		{get: "live", expect: "kept", why: "its pid lives"},
		{use: "r"},
		{get: "file", expect: "kept", why: "a file named like a run folder is not one"},
		{use: "r"},
		{get: "link", expect: "kept", why: "nor is a link"},
	]
}
cases: "a failed gate keeps its logs trimmed and drops the served tree": {
	suite: "machine"
	steps: [
		{call: "machine.failedGateKept"},
		{keep: "r"},
		{get: "served", expect: "gone"},
		{use: "r"},
		{get: "small", expect: "small"},
		{use: "r"},
		{get: "bigBytes", expect: 2097152, why: "a 5 MB log keeps its last 2 MB"},
		{use: "r"},
		{get: "bigEnd", expect: "END"},
	]
}
cases: "the gate's script keeps its work folder: the generated cleanup is removed, so a failure leaves the stack's logs and a pass leaves the last suite's pc.log to the watch (PRONTO-1743)": {
	suite: "machine"
	steps: [
		{call: "machine.workKept"},
		{keep: "r"},
		{get: "script", expect: "a\n      \n      if (not $ok) { exit 1 }"},
		{use: "r"},
		{get: "refused", matches: "has no `rm -rf"},
		{call: "machine.cleanupThenLast", args: [{keep: false}]},
		{get: "last", expect: "", why: "the script as generated deletes the work folder on a pass: a service that ended in the last second is lost"},
		{call: "machine.cleanupThenLast", args: [{keep: true}]},
		{get: "last", expect: "caddy 0", why: "as the gate runs it, the last read finds the exit the polls did not"},
	]
}
cases: "a kept log that is a hard link to a file outside the run folder is trimmed in the run folder and the original keeps its full size": {
	suite: "machine"
	steps: [
		{call: "machine.hardLinkKept"},
		{keep: "r"},
		{get: "kept", expect: 2097152},
		{use: "r"},
		{get: "original", expect: 3145728, why: "the trim wrote a fresh file, not through the shared inode"},
		{use: "r"},
		{get: "mode", expect: "600"},
		{use: "r"},
		{get: "files", expect: 1, why: "no temporary file is left beside it"},
	]
}
cases: "a trim that throws leaves no temporary file, reports the failure and still trims the later folders": {
	suite: "machine"
	steps: [
		{call: "machine.trimThrows"},
		{keep: "r"},
		{get: "reported", expect: true},
		{use: "r"},
		{get: "later", expect: 2097152, why: "the walk went on past the folder that failed"},
		{use: "r"},
		{get: "leftovers", expect: "0", why: "no .keep-* file is left"},
		{use: "r"},
		{get: "locked", expect: 3145728, why: "the file that could not be trimmed is whole"},
	]
}
cases: "a stale dead folder that cannot be removed counts as fixed bytes under the cap, never as freed, and the newest 3 dead runs stay": {
	suite: "machine"
	steps: [
		{call: "machine.stuckStaleReaped"},
		{keep: "r"},
		{get: "stuck", expect: "kept"},
		{use: "r"},
		{get: "fresh1", expect: "reaped", why: "the stuck folder's bytes alone pass the cap, so the oldest other dead run goes"},
		{use: "r"},
		{get: "fresh2", expect: "kept"},
		{use: "r"},
		{get: "fresh3", expect: "kept"},
		{use: "r"},
		{get: "fresh4", expect: "kept", why: "the newest 3 dead runs are kept whatever the cap"},
	]
}
cases: "past the size cap the oldest dead run folders go first and a live pid's never": {
	suite: "machine"
	steps: [
		{call: "machine.runsOverCap"},
		{keep: "r"},
		{get: "over", expect: ["slot.999991.aaaaaaaaaa", "gate.999992.bbbbbbbbbb"], why: "400 bytes against a cap of 250: the oldest dead leaves 300, the next 200"},
		{use: "r"},
		{get: "fits", expect: []},
		{use: "r"},
		{get: "all", expect: ["slot.999991.aaaaaaaaaa", "gate.999992.bbbbbbbbbb", "gate.999993.cccccccccc"]},
	]
}
cases: "a dead run folder keeps the size its first claim measured: a second claim decides the cap on it (PRONTO-4566)": {
	suite: "machine"
	steps: [
		{call: "machine.runsCapOverClaims"},
		{keep: "r"},
		{get: "first", expect: [3, 4, 5], why: "six dead folders of 600 bytes (3600) against a cap of 2000: the oldest three go, 1800 stay under it"},
		{use: "r"},
		{get: "second", expect: [4, 5, 6], why: "the cached sizes make 2400 bytes, over the cap, though two folders shrank in place: the oldest goes (measured afresh the four would weigh 1202 and none would)"},
	]
}
cases: "a ticket with a pid past 2^31 is a dead claim's: removed, and the claim is granted (PRONTO-4566)": {
	suite: "machine"
	steps: [
		{call: "machine.oversizedTicketPid"},
		{keep: "r"},
		{get: "code", expect: 0, why: "the liveness probe answers dead for a pid no process can have; it does not throw"},
		{use: "r"},
		{get: "ticket", expect: "removed"},
	]
}
cases: "a FIFO at the size cache's path blocks no claim, and the claim leaves a regular file there (PRONTO-4566)": {
	suite: "machine"
	steps: [
		{call: "machine.fifoAtSizesPath"},
		{keep: "r"},
		{get: "code", expect: 0, why: "the cache is read only when lstat says a regular file of this account"},
		{use: "r"},
		{get: "kind", expect: "file"},
	]
}
cases: "a run folder's pid is read from its one place in a name in runDir's format": {
	suite: "machine"
	steps: [
		{call: "machine.runPids"},
		{keep: "r"},
		{get: "slot_123_0123456789abcdef", expect: 123},
		{use: "r"},
		{get: "gate_9_abcdef", expect: 9},
		{use: "r"},
		{get: "rehearse_55_89abcdef01", expect: 55},
		{use: "r"},
		{get: "gate_backup_123", expect: null},
		{use: "r"},
		{get: "slot_123", expect: null},
		{use: "r"},
		{get: "slot_123_x_y", expect: null},
		{use: "r"},
		{get: "slot_123_abc", expect: null},
		{use: "r"},
		{get: "x_slot_123_abcdef", expect: null},
		{use: "r"},
		{get: "slot_12a_abcdef", expect: null},
		{use: "r"},
		{get: "slot_123_ABCDEF", expect: null},
	]
}
cases: "a top-level cue claim reserves behind a weighted ticket blocked on stack weight; only a nested claim passes it": {
	suite: "machine"
	steps: [
		{call: "machine.cueReserved"},
		{keep: "r"},
		{get: "topLevel", expect: ["blocked", "plain"], why: "an unrelated job must not take the memory reserved for the older evaluation"},
		{use: "r"},
		{get: "nested", expect: ["plain"], why: "the work a holder above it needs to finish: the exception"},
		{use: "r"},
		{get: "topLevelRelease", expect: ["plain"], why: "a release claim never waits behind an ordinary weighted ticket"},
		{use: "r"},
		{get: "topLevelAdmitted", expect: false, why: "40 GB beside the blocked ticket's 30 and the plain one's 4 does not fit 64"},
		{use: "r"},
		{get: "nestedAdmitted", expect: true},
	]
}
cases: "one pool for the machine: slot.ts warns of a STACK_POOL that is not the default, and install refuses a shell file that sets one (PRONTO-774)": {
	suite: "machine"
	steps: [
		{call: "machine.onePool"},
		{keep: "r"},
		{get: "unset", expect: null},
		{use: "r"},
		{get: "empty", expect: null, why: "an empty STACK_POOL reads as the default, as slot.ts reads it"},
		{use: "r"},
		{get: "runner", expect: null, why: "a pr runner's own pool beside STACK_HOLD_POOL is on purpose (runners/setups.cue)"},
		{use: "r"},
		{get: "same", expect: null, why: "the default pool, spelt out, is no second pool"},
		{use: "r"},
		{get: "other", matches: "^STACK_POOL is /Users/x/\\.cache/pronto-stacks, not /tmp/pronto-stacks", why: "a second pool is named, with the default"},
		{use: "r"},
		{get: "code", expect: 1, why: "an install over a .zshenv that exports STACK_POOL stops, whatever it exports it as"},
		{use: "r"},
		{get: "names", expect: true, why: "it names the file and both lines"},
		{use: "r"},
		{get: "installed", expect: false, why: "and puts nothing in place"},
	]
}
cases: "the cue memory budget defaults to half the machine's memory, and to one evaluation at a time where that cannot be read": {
	suite: "machine"
	steps: [
		{call: "machine.cueMemDefaults"},
		{keep: "r"},
		{get: "g128", expect: 64},
		{use: "r"},
		{get: "g36", expect: 18},
		{use: "r"},
		{get: "g8", expect: 4},
		{use: "r"},
		{get: "unknown", expect: 0.001, why: "a budget only the oldest claim fits in"},
		{use: "r"},
		{get: "zero", expect: 0.001},
		{use: "r"},
		{get: "nan", expect: 0.001},
		{use: "r"},
		{get: "g128vm12", expect: 52, why: "12 GiB factory VM reservation lowers 64 -> 52"},
		{use: "r"},
		{get: "g128vm24", expect: 40, why: "24 GiB multi-VM reservation lowers 64 -> 40"},
		{use: "r"},
		{get: "envWins", expect: 40, why: "explicit CUE_MEM_GB env overrides config file"},
		{use: "r"},
		{get: "fileWins", expect: 52, why: "machine config file lowers budget across every process"},
		{use: "r"},
		{get: "reserveFallback", expect: 52},
	]
}
cases: "install --cue-mem-gb rejects invalid values without overwriting, and watchdog handles fractional CUE_VM_RESERVE_GB": {
	suite: "machine"
	steps: [
		{call: "machine.cueMemGuards"},
		{expect: {badCodes: [2, 2, 2, 2, 2, 2], kept: "52", watchdogCode: 0, wouldKill: false}},
	]
}
cases: "the pool's lock a minute old is reclaimed only once its owner is gone": {
	suite: "machine"
	steps: [
		{call: "machine.choosingStale"},
		{keep: "r"},
		{get: "live", expect: "held", why: "a chooser slow on a long queue still holds it: the wait is bounded here, the lock is not taken"},
		{use: "r"},
		{get: "dead", expect: "ran"},
		{use: "r"},
		{get: "none", expect: "ran", why: "no owner to verify (an older copy made it): by age, as before"},
	]
}

// PRONTO-892, round 2 (Codex on bsoneca/pronto#1673, slot.ts).
cases: "a gate's nested evaluation reserves behind neither the weighted ticket waiting for the gate nor the zero-weight one queued behind it": {
	suite: "machine"
	steps: [
		{call: "machine.gateNested"},
		{keep: "r"},
		{get: "kept", expect: ["002-2"], why: "olderKeeps leaves the weighted ticket out, the zero-weight one stays"},
		{use: "r"},
		{get: "blocked", expect: ["001-1-w", "002-2"], why: "the zero-weight ticket waits behind the weighted one, which waits for weight the gate owns"},
		{use: "r"},
		{get: "nestedReserves", expect: []},
		{use: "r"},
		{get: "nestedAdmitted", expect: true},
		{use: "r"},
		{get: "withoutTheFix", expect: ["002-2"], why: "its reservation of the whole budget blocks the nested work: all three wait until a timeout"},
		{use: "r"},
		{get: "withoutTheFixAdmitted", expect: false},
		{use: "r"},
		{get: "topLevelReserves", expect: ["001-1-w", "002-2"], why: "FIFO holds for top-level claims"},
		{use: "r"},
		{get: "unrelatedKept", expect: ["001-1-w"], why: "a ticket that fits beside it does not wait for it"},
		{use: "r"},
		{get: "siblingKept", expect: ["001-1-w"], why: "the holder's own nested work is never excluded"},
	]
}
cases: "the chooser lock names a process by its pid and start time, so a reused pid is not the chooser": {
	suite: "machine"
	steps: [
		{call: "machine.chooserIdentity"},
		{keep: "r"},
		{get: "both", expect: {pid: 123, start: 1700000000000}},
		{use: "r"},
		{get: "pidOnly", expect: {pid: 123, start: 0}, why: "an older copy's file: the pid alone"},
		{use: "r"},
		{get: "none", expect: {pid: 0, start: 0}},
		{use: "r"},
		{get: "junk", expect: {pid: 0, start: 0}},
		{use: "r"},
		{get: "same", expect: true, why: "ps reads whole seconds"},
		{use: "r"},
		{get: "reused", expect: false},
		{use: "r"},
		{get: "procStart", expect: 1002500, why: "field 22 is 250 ticks of 10 ms after the boot at 1000 s, past a name with spaces and a parenthesis"},
		{use: "r"},
		{get: "procStartBad", expect: 0},
		{use: "r"},
		{get: "unwritten", expect: true, why: "fail closed: no start to compare"},
		{use: "r"},
		{get: "unreadable", expect: true},
	]
}
cases: "a pid reused by an unrelated process does not hold the pool's lock; the same process does": {
	suite: "machine"
	steps: [
		{call: "machine.choosingReused"},
		{keep: "r"},
		{get: "same", expect: "held"},
		{use: "r"},
		{get: "reused", expect: "ran", why: "the pid lives but it is another process: the lock is reclaimed after a minute"},
	]
}
cases: "the memory sampler never overlaps itself: a tick while one runs starts nothing, and the claim waits for the one in flight": {
	suite: "machine"
	steps: [
		{call: "machine.noOverlap"},
		{keep: "r"},
		{get: "whileRunning", expect: 1, why: "three ticks while the first writes: one sample"},
		{use: "r"},
		{get: "second", expect: 2},
		{use: "r"},
		{get: "started", expect: 3},
		{use: "r"},
		{get: "finished", expect: 3},
		{use: "r"},
		{get: "errors", expect: 1, why: "a genuine failure still reaches the owner"},
	]
}
cases: "a nested claim waits for a top-level ticket that has waited over CUE_HEAD_WAIT at the head of the cue line": {
	suite: "machine"
	steps: [
		{call: "machine.headBarrier"},
		{keep: "r"},
		{get: "aged", expect: "9340000-7-w"},
		{use: "r"},
		{get: "fresh", expect: null, why: "not yet 10 minutes"},
		{use: "r"},
		{get: "notAtHead", expect: null, why: "an older nested ticket is the head"},
		{use: "r"},
		{get: "doesNotFit", expect: null, why: "it waits for the budget, not the line"},
		{use: "r"},
		{get: "nestedWaits", expect: "9340000-7-w"},
		{use: "r"},
		{get: "topLevelNever", expect: null},
		{use: "r"},
		{get: "underWeightedHolder", expect: "9340000-7-w", why: "the head fits beside the gate (6 held of 64), so nothing it waits for is the gate's: the gate's nested claim waits for it. The old answer, null, let a gate's nested cues, which always run under weight, pass an aged weighted head for ever (PRONTO-1861); PRONTO-892's deadlock needs a head the holder's weight blocks"},
		{use: "r"},
		{get: "unweightedUnderHolder", expect: "9340000-7-w"},
		{use: "r"},
		{get: "noHead", expect: null},
	]
}
cases: "a nested claim waits for an aged weighted head only while the head would be admitted now, never in a deadlock between gates (PRONTO-1861)": {
	suite: "machine"
	steps: [
		{call: "machine.headBarrierHolders"},
		{keep: "r"},
		{get: "oneGateHeadFits", expect: "9340000-7-w", why: "one gate holds 6 of 64 and the head (7) fits beside it: the nested claim waits, and the head goes next"},
		{use: "r"},
		{get: "oneGateHeadBlocked", expect: null, why: "60 held, the head does not fit beside the gate (67 of 64): the nested claim passes, as before"},
		{use: "r"},
		{get: "twoGatesBothPass", expect: [null, null], why: "two gates of 30: the head fits beside either, not both. Holding both nested claims back would wait for ever, the gates for them, the head for the gates"},
		{use: "r"},
		{get: "twoGatesOneLeft", expect: "9340000-7-w", why: "once one gate has finished the head fits and the other gate's nested claim waits for it"},
		{use: "r"},
		{get: "gateAndOtherRun", expect: null, why: "an unrelated run keeps the head out with the gate: the head waits for the gate too"},
		{use: "r"},
		{get: "ticketsAheadBlock", expect: null, why: "the tickets ahead of the head on the cores' line reserve the room"},
		{use: "r"},
		{get: "keptOut", expect: null, why: "a release that holds the machine or a short memory keeps the head out whatever the weight held"},
		{use: "r"},
		{get: "memory", expect: {cueLimitAbove: true, cueLimitBelow: false, heavyBehind: true, cueHeadOfEmptyPool: false, unreadable: false}, why: "the cue line's own limit keeps the head out when the free memory is under it, and not when it is above; a heavy head behind a heavy holder or tickets counts as kept, whatever is free; the head of an empty pool passes the cue line's check; an unreadable memory keeps nothing out"},
		{use: "r"},
		{get: "cueMemoryShort", expect: null, why: "the head does not fit the cue memory budget (60 of 64 GB held, it claims 10): it is not an aged head, the nested claim passes"},
		{use: "r"},
		{get: "cueCoresShort", expect: null, why: "the head does not fit the cue cores (9 of 10 claimed, it claims 2)"},
		{use: "r"},
		{get: "cueFitsWeightBlocks", expect: null, why: "the head fits the cue budget by itself (50 of 64 GB held) but not beside the gate's weight"},
		{use: "r"},
		{get: "cueFitsWeightFits", expect: "9340000-7-w", why: "the head fits the cue budget and the gate's weight: the nested claim waits"},
		{use: "r"},
		{get: "holderDies", expect: {alive: null, gone: "9340000-7-w"}, why: "while the gate lived the head was blocked and the claim passed; once it is gone the head fits and the claim waits for it, which goes"},
		{use: "r"},
		{get: "holderDiesWaiting", expect: {alive: "9340000-7-w", gone: "9340000-7-w"}, why: "a claim waiting behind the head keeps waiting when its gate dies"},
	]
}
cases: "the cores a run teaches are the peak of its 10 s moving average, capped at GOMAXPROCS": {
	suite: "machine"
	steps: [
		{call: "machine.coresPeak"},
		{keep: "r"},
		{get: "peak", expect: 7},
		{use: "r"},
		{get: "longSameAsFromStart", expect: true, why: "the sweep keeps the window's start, it does not find it again from the first sample for each (PRONTO-1861)"},
		{use: "r"},
		{get: "average", expect: 4, why: "a slowed or tailing run teaches its average, which is below what the next can use"},
		{use: "r"},
		{get: "short", expect: 0},
		{use: "r"},
		{get: "wholeRun", expect: 2},
		{use: "r"},
		{get: "learned", expect: 7},
		{use: "r"},
		{get: "capped", expect: 7},
		{use: "r"},
		{get: "failedKeepsBefore", expect: 5},
		{use: "r"},
		{get: "noPeakUsesAverage", expect: 3.46},
	]
}

// slot.ts's release hold (PRONTO-974, an external review round).
cases: "a release's age is its pid file's, so a memory sampler rewriting its record never extends the hours cap (PRONTO-974)": {
	suite: "machine"
	steps: [
		{call: "machine.holdRead"},
		{keep: "r"},
		{get: "rewrittenWeightHolds", expect: false, why: "a record whose pid file is older than the cap holds no more, whatever its weight's mtime says"},
		{use: "r"},
		{get: "withinCapHolds", expect: true, why: "and one within the cap still holds"},
	]
}
cases: "another account's release is named in a wait by its pid and a fixed label, never the label its owner gave it (PRONTO-974)": {
	suite: "machine"
	steps: [
		{call: "machine.holdRead"},
		{keep: "r"},
		{get: "holderWhat", expect: "another account's release", why: "a holding release: not its owner file's text"},
		{use: "r"},
		{get: "pidsSaid", expect: true, why: "the pid is what says which"},
		{use: "r"},
		{get: "waitingWhat", expect: "another account's release", why: "a waiting release: not its ticket's text"},
	]
}
cases: "another account's pool is read tickets first, so a release moving from ticket to holder is seen (PRONTO-974)": {
	suite: "machine"
	steps: [
		{call: "machine.holdRead"},
		{keep: "r"},
		{get: "order", expect: ["ticket", "holder"], why: "the writer publishes its holder, then removes its ticket: a reader that scans holders first misses one that moves between its two scans"},
	]
}
cases: "whether a release is real is asked again at every poll, never kept (PRONTO-974)": {
	suite: "machine"
	steps: [
		{call: "machine.releaseAsked"},
		{keep: "r"},
		{get: "first", expect: true, why: "a live process that started before the write is a release"},
		{use: "r"},
		{get: "second", expect: false, why: "gone before the next poll, it is none: a pid another process took must not go on holding on the first verdict"},
	]
}
cases: "a claim waits for a release within its hours cap and runs once its pid file is past it, however lately its record was rewritten (PRONTO-974)": {
	suite: "machine"
	steps: [
		{call: "machine.holdAge"},
		{keep: "r"},
		{get: "withinHolds", expect: true, why: "a live release written just now holds a weight-1 claim (no room beside it is offered)"},
		{use: "r"},
		{get: "pastRuns", expect: true, why: "past the cap, with the weight file rewritten a second ago, it no longer holds, so the claim runs"},
	]
}
cases: "a job's command is given the tracked mise config files of its own worktree, when its slot.ts is in that worktree, and nothing else (PRONTO-3175)": {
	suite: "machine"
	steps: [
		{call: "machine.miseTrust"},
		{keep: "r"},
		{get: "ownIsTheTrackedFiles", expect: true, why: "run by its own worktree's slot.ts (its path holds a space), the command is given exactly the tracked mise config files: not the folder, not a tracked link to a file outside, not an ignored folder's config, not a config nobody git added, not a tracked file that is no config, not a tracked path replaced by a folder (the untracked config below it)"},
		{use: "r"},
		{get: "ownSubSame", expect: true, why: "the same from a folder of the worktree"},
		{use: "r"},
		{get: "kept", expect: true, why: "an existing value is kept, in its order, the files after it"},
		{use: "r"},
		{get: "twiceNotAgain", expect: true, why: "a file already listed is not listed twice"},
		{use: "r"},
		{get: "sharedNothing", expect: "", why: "a slot.ts shared from another checkout, run in this worktree, adds nothing"},
		{use: "r"},
		{get: "foreignNothing", expect: "", why: "a shared slot.ts run in another repository adds nothing"},
		{use: "r"},
		{get: "foreignUnderMineNothing", expect: "", why: "nor does a worktree's own slot.ts run in another repository"},
		{use: "r"},
		{get: "nestedNothing", expect: "", why: "a worktree nested in the one the slot.ts is in is another worktree: nothing"},
		{use: "r"},
		{get: "outerNothing", expect: "", why: "our checkout inside a foreign repository, run from that repository's folder: nothing (the worktree slot.ts belongs to is not the one it runs in)"},
		{use: "r"},
		{get: "innerNothing", expect: "", why: "a nested repository's own slot.ts run from the outer worktree's top: nothing (the same check as the layout above, the other way round)"},
		{use: "r"},
		{get: "gitVarsSame", expect: true, why: "GIT_DIR and GIT_WORK_TREE set from outside do not move the top to a parent"},
		{use: "r"},
		{get: "outside", expect: "", why: "outside a git worktree nothing is added"},
		{use: "r"},
		{get: "outsideKept", expect: "/keep/one", why: "and an existing value is left as it was"},
		{use: "r"},
		{get: "colon", expect: "/keep/one", why: "a config whose path holds the list separator is skipped"},
		{use: "r"},
		{get: "homeNothing", expect: "", why: "a worktree that is $HOME is never trusted"},
	]
}
cases: "a --weight job refuses a stack verb of saytw started with no slot, before it claims anything (PRONTO-3245)": {
	suite: "machine"
	steps: [
		{call: "machine.stackVerbJob"},
		{keep: "r"},
		{get: "integrateCode", expect: 2, why: "integrate@local under --weight, no STACK_SLOT: exit 2"},
		{use: "r"},
		{get: "integrateRan", expect: false, why: "the command never ran"},
		{use: "r"},
		{get: "integrateSaid", expect: true, why: "the refusal points to deno run -A tests/slot.ts ./saytw integrate@host"},
		{use: "r"},
		{get: "launchCode", expect: 2, why: "launch@local is a stack verb too"},
		{use: "r"},
		{get: "bareCode", expect: 2, why: "no host is the local stack too"},
		{use: "r"},
		{get: "hostHostCode", expect: 2, why: "launch@host starts the stack on the checkout's ports"},
		{use: "r"},
		{get: "android", expect: true, why: "integrate@android starts no stack on the checkout's ports: it runs"},
		{use: "r"},
		{get: "launchAndroid", expect: true, why: "launch@android runs (the inner slot.ts launch is what the android host runs under)"},
		{use: "r"},
		{get: "ios", expect: true, why: "launch@ios runs"},
		{use: "r"},
		{get: "journeys", expect: true, why: "launch@journeys runs"},
		{use: "r"},
		{get: "gcp", expect: true, why: "integrate@gcp runs"},
		{use: "r"},
		{get: "gcpEu", expect: true, why: "a host with a hyphen runs too"},
		{use: "r"},
		{get: "nestedNotRefused", expect: true, why: "a nested claim (STACK_SLOT set) is not refused"},
		{use: "r"},
		{get: "timedCode", expect: 2, why: "`timeout 60 saytw integrate@local` is looked through"},
		{use: "r"},
		{get: "envCode", expect: 2, why: "`env -i A=b saytw launch@local` is looked through"},

		{use: "r"},
		{get: "envSlotNotRefused", expect: true, why: "`env STACK_SLOT=3` names a slot, so it is a nested claim"},
		{use: "r"},
		{get: "verifyCode", expect: 0, why: "verify@local takes its own slot: it runs"},
		{use: "r"},
		{get: "verifyRan", expect: true},
		{use: "r"},
		{get: "testCode", expect: 0, why: "saytw test starts no stack: it runs"},
		{use: "r"},
		{get: "testRan", expect: true},
	]
}
cases: "a claim gives up, exit 75, once the file STACK_CANCEL_FILE names exists: queued, or with room free before its first try; not before it, not with the variable unset; the command it admits never gets the variable": {
	suite: "machine"
	steps: [
		{call: "machine.queuedGivesUp"},
		{keep: "r"},
		{get: "waitingBefore", expect: true, why: "with no file the queued claim keeps waiting"},
		{use: "r"},
		{get: "code", expect: 75, why: "its own exit status"},
		{use: "r"},
		{get: "ran", expect: false, why: "the command never ran"},
		{use: "r"},
		{get: "says", expect: true, why: "the message names the file and the variable"},
		{use: "r"},
		{get: "unsetWaits", expect: true, why: "with the variable unset an existing file changes nothing"},
		{use: "r"},
		{get: "roomCode", expect: 75, why: "room free and the file there: the claim is not granted (a failing rehearsal cancels and frees its slot together)"},
		{use: "r"},
		{get: "roomRan", expect: false},
		{use: "r"},
		{get: "roomSays", expect: true},
		{use: "r"},
		{get: "keptCode", expect: 0},
		{use: "r"},
		{get: "keptSays", expect: "cancel=unset", why: "the command a claim admitted is not given STACK_CANCEL_FILE"},
	]
}
cases: "a slot granted to a claim that was cancelled meanwhile is given back, and a kept one is kept": {
	suite: "machine"
	steps: [
		{call: "machine.grantedThenCancelled"},
		{keep: "r"},
		{get: "said", expect: "gave up the slot it was granted: /x exists"},
		{use: "r"},
		{get: "afterCancel", expect: 1, why: "the slot was released before the claim gave up"},
		{use: "r"},
		{get: "kept", expect: true},
		{use: "r"},
		{get: "releasedInAll", expect: 1, why: "a claim with no cancel keeps its slot"},
	]
}
cases: "a plain child gets exactly the environment it is passed: a STACK_CANCEL_FILE the process holds does not reach it": {
	suite: "machine"
	steps: [
		{call: "machine.plainKeepsNoCancel"},
		{keep: "r"},
		{get: "code", expect: 0},
		{use: "r"},
		{get: "said", expect: "cancel=unset keep=yes", why: "ownRun takes the variable out of the environment it hands runPlain, and the parent's must not bring it back"},
	]
}
cases: "a local gate's pass is stamped only for a tree whose slowed scenarios were slowed as the release slows them, every one ran, and it did not move (PRONTO-1092)": {
	suite: "machine"
	steps: [
		{call: "machine.stampChoice", args: [{}], expect: {stamp: true, said: ""}, why: "SLOW unset: the gate slows the races itself"},
		{call: "machine.stampChoice", args: [{SLOW:"1"}], expect: {stamp: true, said: ""}, why: "the release's own slowing"},
		{call: "machine.stampChoice", args: [{SLOW:"4,300"}], expect: {stamp: true, said: ""}, why: "a pair as hard as the release's"},
		{call: "machine.stampChoice", args: [{SLOW:"6,500"}], expect: {stamp: true, said: ""}, why: "a harder pair"},
		{call: "machine.stampChoice", args: [{SLOW:"1",SCENARIOS_ALL:"1"}], expect: {stamp: true, said: ""}, why: "every scenario slowed, every one run"},
		{call: "machine.stampChoice", args: [{SLOW:"0"}], expect: {stamp: false, said: "SLOW is 0, below the release's 4,300"}, why: "SLOW off"},
		{call: "machine.stampChoice", args: [{SLOW:""}], expect: {stamp: false, said: "SLOW is empty, below the release's 4,300"}, why: "SLOW empty"},
		{call: "machine.stampChoice", args: [{SLOW:"1,0"}], expect: {stamp: false, said: "SLOW is 1,0, below the release's 4,300"}, why: "a pair that slows nothing"},
		{call: "machine.stampChoice", args: [{SLOW:"3,300"}], expect: {stamp: false, said: "SLOW is 3,300, below the release's 4,300"}, why: "a pair under the release's CPU"},
		{call: "machine.stampChoice", args: [{SLOW:"4,299"}], expect: {stamp: false, said: "SLOW is 4,299, below the release's 4,300"}, why: "a pair under the release's latency"},
		{call: "machine.stampChoice", args: [{SCENARIOS_ALL:"1"}], expect: {stamp: false, said: "SCENARIOS_ALL runs every scenario unslowed"}, why: "SCENARIOS_ALL with SLOW unset runs every scenario unslowed, by design: no pass of the slowed gate"},
		{call: "machine.stampChoice", args: [{ONLY:"menu"}], expect: {stamp: false, said: "ONLY is set (menu)"}, why: "one scenario is not a full pass"},
		{call: "machine.stampChoice", args: [{ONLY:""}], expect: {stamp: false, said: "ONLY is set ()"}, why: "an empty ONLY is still set: with ONLY_ABSENT=pass it runs no scenario"},
		{call: "machine.stampChoice", args: [{SLOW:"1",SCENARIOS_QUEUE:"/q"}], expect: {stamp: false, said: "SCENARIOS_QUEUE is set"}, why: "a shared queue: this run did not run every scenario"},
		{call: "machine.stampChoice", args: [{SLOW:"1",FLAGS_TESTER:"t"}], expect: {stamp: false, said: "FLAGS_TESTER is set"}, why: "a flag's run"},
		{call: "machine.stampChoice", args: [{SLOW:"1",ONLY:"menu"}], expect: {stamp: false, said: "ONLY is set (menu)"}, why: "slowed, but narrowed"},
		{call: "machine.stampChoice", args: [{}, "k1", "k2"], expect: {stamp: false, said: "the tree changed during the run"}, why: "a tree that moved is not stamped"},
		{call: "machine.stampChoice", args: [{}, "", ""], expect: {stamp: false, said: "the tree has no key (the runtime keeps no ledger, or it cannot be read)"}, why: "no key, no stamp"},
	]
}
cases: "the release's local pre-gate runs the gate without the caller's SLOW (PRONTO-1092)": {
	suite: "machine"
	steps: [
		{call: "machine.releaseGateEnv"},
		{keep: "r"},
		{get: "found", expect: true, why: "the gate's command is where the test looks for it"},
		{use: "r"},
		{get: "said", expect: ["slow=unset all=unset only=unset absent=unset queue=unset tester=unset drivers=all", "@@gate-exit 0"], why: "an exported SLOW, SCENARIOS_ALL, ONLY, ONLY_ABSENT, SCENARIOS_QUEUE or FLAGS_TESTER does not reach the gate"},
	]
}
cases: "the flake filer's pinned board.ts reads the devflow schema main has": {
	suite: "machine"
	steps: [
		{call: "machine.flakeBoardPin"},
		{keep: "r"},
		{get: "pins", expect: 1, why: "schema.cue names one board.ts commit"},
		{use: "r"},
		{get: "current", expect: [true], why: "the pinned commit's devflow/schema.cue is origin/main's: after a pull request changes devflow/schema.cue, move the pin to its merge"},
	]
}
cases: "the flake filer's pin check leaves a full clone and its worktrees complete (PRONTO-5174)": {
	suite: "machine"
	steps: [
		{call: "machine.flakeBoardPinKeepsClone"},
		{keep: "r"},
		{get: "current", expect: [true], why: "a pinned commit the clone lacks is still found, in the repository the check made for itself"},
		{use: "r"},
		{get: "cloneShallow", expect: "false", why: "a depth-limited fetch in the clone would cut its history for every worktree"},
		{use: "r"},
		{get: "worktreeShallow", expect: "false"},
		{use: "r"},
		{get: "history", expect: true, why: "the clone has the commits it had"},
		{use: "r"},
		{get: "pinnedFetchedIntoClone", expect: false, why: "the check fetched nothing into the clone"},
	]
}
_taskfileHead: "tasks:\n  default:\n    cmds:\n    - |-\n"
cases: "the slot reads integrate's script from a Taskfile bayt wrote before 0.86": {
	suite: "machine"
	steps: [
		{call: "machine.integratingOf", args: [{taskfile: _taskfileHead + "      nu -c \"let a = 1\n      print \\$a\"\n    deps:\n    - \"::bayt:launch\"\n"}]},
		{get: "script", expect: "let a = 1\nprint $a", why: "the nu script, unescaped"},
	]
}
cases: "the slot reads integrate's script from a Taskfile bayt 0.86 wraps in its cache run": {
	suite: "machine"
	steps: [
		{call: "machine.integratingOf", args: [{taskfile: _taskfileHead + "      {{.BAYTW}} nu -c \"let a = 1\n      print \\$a\"\n    - defer: \"{{if not .EXIT_CODE}}mise x -- bayt fingerprint{{end}}\"\n"}]},
		{get: "script", expect: "let a = 1\nprint $a", why: "the same script: the slot runs it without bayt's wrapper, and the defer line is not part of it"},
	]
}
cases: "the slot refuses an integrate Taskfile whose command is not a nu script": {
	suite: "machine"
	steps: [
		{call: "machine.integratingOf", args: [{taskfile: _taskfileHead + "      sh -c \"echo a\"\n"}]},
		{get: "error", expect: ".bayt/Taskfile.integrate.yaml has no nu -c command: regenerate it (./saytw generate)"},
	]
}
cases: "slot.ts's job form reads a decimal comma in --mem, --cores-claim and --weight, and still refuses what is no number (PRONTO-4360)": {
	suite: "machine"
	steps: [
		{call: "machine.slotJobComma"},
		{keep: "r"},
		{get: "point", holds: {code: 0, ran: true}, why: "the claim with points, as before"},
		{use: "r"},
		{get: "comma", holds: {code: 0, ran: true}, why: "the wrapper's `--mem 1,5 --cores-claim 1,5` under pt_BR is the same claim: it was the usage error (exit 2)"},
		{use: "r"},
		{get: "weightComma", holds: {code: 0, ran: true}},
		{use: "r"},
		{get: "claimComma", holds: {code: 0, ran: true}},
		{use: "r"},
		{get: "garbage", holds: {code: 2, ran: false}, why: "two commas are no number"},
		{use: "r"},
		{get: "two", holds: {code: 2, ran: false}},
	]
}
cases: "the cue wrapper under a decimal-comma locale claims and learns with points (PRONTO-4360)": {
	suite: "machine"
	steps: [
		{call: "machine.wrapperLocale"},
		{keep: "r"},
		{get: "first.code", expect: 0},
		{use: "r"},
		{get: "first.out", expect: "ran lc=:pt_BR.UTF-8", why: "the stand-in cue runs with the caller's locale: only the wrapper's awk is in C"},
		{use: "r"},
		{get: "second.code", expect: 0},
		{use: "r"},
		{get: "claims", expect: ["2.0 2.0", "10.5 1.5"], why: "LANG=pt_BR.UTF-8, LC_ALL unset: the claims were `--mem 2,0 --cores-claim 2,0` (slot.ts refused it: usage, exit 2) and `--mem 10,5 --cores-claim 1,5`"},
		{use: "r"},
		{get: "direct.code", expect: 0},
		{use: "r"},
		{get: "secs", matches: "^[0-9]+\\.[0-9]+$", why: "the unclaimed run learned its CPU seconds, with a point"},
		{use: "r"},
		{get: "commaFiles", expect: "0", why: "BSD time prints \"0,30 real\" under pt_BR: what is learned from it is written, and read back, with points"},
	]
}

// PRONTO-1743: a process the stack needs that ends, with any code, fails the gate at once; what is meant to end does not.
_neededCompose: """
	processes:
	  migrate:
	    entrypoint:
	    - nu
	  "launch:build":
	    entrypoint:
	    - nu
	  database:
	    depends_on:
	      migrate:
	        condition: process_completed_successfully
	    environment:
	    - POSTGRES_DB=app
	  caddy:
	    depends_on:
	      database:
	        condition: process_healthy
	    command: >-
	      caddy run
	  launch:
	    depends_on:
	      caddy:
	        condition: process_healthy
	      "launch:build":
	        condition: process_completed_successfully
	      auth:
	        condition: process_started
	      migrate:
	        condition: process_completed_successfully
	    entrypoint:
	    - nu
	  auth:
	    entrypoint:
	    - deno
	  replay:
	    depends_on:
	      launch:
	        condition: process_healthy
	  visual:
	    depends_on:
	      replay:
	        condition: process_completed_successfully
	      launch:
	        condition: process_healthy
	"""

cases: "the processes a stack needs are those another process waits on for more than their completion, read from the file's own depends_on": {
	suite: "machine"
	steps: [
		{call: "machine.neededProcesses", args: [{compose: _neededCompose}]},
		{get: "set", expect: "auth caddy database launch", why: "migrate and launch:build are waited on only for their completion (one-shots); replay and visual, the suites, nothing waits on, or only the next suite for its completion; auth is waited on as started; a quoted name is read unquoted"},
	]
}
cases: "a needed process that exits 0 while the stack runs is found, with its code (Studio, 2026-11-23: caddy exited 0 and the scenarios ran on)": {
	suite: "machine"
	steps: [
		{call: "machine.neededExits", args: [{compose: _neededCompose, log: """
			26-12-23 04:16:29.000 INF Started command=["x"] process=database
			26-12-23 04:16:29.100 INF Started command=["x"] process=caddy
			26-12-23 04:16:29.200 INF Exited exit_code=0 process=migrate
			26-12-23 04:16:33.361 INF Exited exit_code=0 process=caddy
			26-12-23 04:16:34.000 INF something else
			"""}]},
		{keep: "r"},
		{get: "process", expect: "caddy"},
		{use: "r"},
		{get: "code", expect: 0},
	]
}
cases: "a needed process that exits with a code of its own is found with that code": {
	suite: "machine"
	steps: [
		{call: "machine.neededExits", args: [{compose: _neededCompose, log: """
			26-12-23 04:16:29.000 INF Started command=["x"] process=database
			26-12-23 04:16:29.100 INF Started command=["x"] process=caddy
			26-12-23 04:16:29.200 INF Exited exit_code=0 process=migrate
			26-12-23 04:16:33.361 INF Exited exit_code=137 process=database
			"""}]},
		{keep: "r"},
		{get: "process", expect: "database"},
		{use: "r"},
		{get: "code", expect: 137},
	]
}
cases: "a needed process killed from outside (exit code -1) while the stack runs is found": {
	suite: "machine"
	steps: [
		{call: "machine.neededExits", args: [{compose: _neededCompose, log: """
			26-12-23 04:16:29.000 INF Started command=["x"] process=database
			26-12-23 04:16:29.100 INF Started command=["x"] process=caddy
			26-12-23 04:16:29.200 INF Exited exit_code=0 process=migrate
			26-12-23 04:16:33.361 INF Exited exit_code=-1 process=caddy
			"""}]},
		{keep: "r"},
		{get: "process", expect: "caddy"},
		{use: "r"},
		{get: "code", expect: -1},
	]
}
cases: "a one-shot that finishes, with 0, and the suite's own exit are not found": {
	suite: "machine"
	steps: [
		{call: "machine.neededExits", args: [{compose: _neededCompose, log: """
			26-12-23 04:16:29.000 INF Started command=["x"] process=database
			26-12-23 04:16:29.100 INF Started command=["x"] process=caddy
			26-12-23 04:16:29.200 INF Exited exit_code=0 process=migrate
			26-12-23 04:16:30.000 INF Exited exit_code=0 process=launch:build
			26-12-23 04:16:40.000 INF Exited exit_code=0 process=replay
			"""}]},
		{keep: "r"},
		{get: "process", expect: ""},
		{use: "r"},
		{get: "code", expect: 0},
	]
}
cases: "a needed process process-compose restarts is not found, but it is once it exits and no restart follows": {
	suite: "machine"
	steps: [
		{call: "machine.neededExits", args: [{compose: _neededCompose, log: """
			26-12-23 04:16:29.000 INF Started command=["x"] process=database
			26-12-23 04:16:29.100 INF Started command=["x"] process=caddy
			26-12-23 04:16:29.200 INF Exited exit_code=0 process=migrate
			26-12-23 04:16:33.361 INF Exited exit_code=3 process=caddy
			26-12-23 04:16:33.361 INF Restarting caddy in 1 second(s)... Restarts: 1
			26-12-23 04:16:35.000 INF Exited exit_code=3 process=caddy
			26-12-23 04:16:35.000 INF Restarting caddy in 1 second(s)... Restarts: 2
			"""}]},
		{keep: "r"},
		{get: "process", expect: ""},
		{use: "r"},
		{get: "code", expect: 0},
	]
}
cases: "a needed process whose last restart is spent is found": {
	suite: "machine"
	steps: [
		{call: "machine.neededExits", args: [{compose: _neededCompose, log: """
			26-12-23 04:16:29.000 INF Started command=["x"] process=database
			26-12-23 04:16:29.100 INF Started command=["x"] process=caddy
			26-12-23 04:16:29.200 INF Exited exit_code=0 process=migrate
			26-12-23 04:16:33.361 INF Exited exit_code=3 process=caddy
			26-12-23 04:16:33.361 INF Restarting caddy in 1 second(s)... Restarts: 1
			26-12-23 04:16:35.000 INF Exited exit_code=3 process=caddy
			"""}]},
		{keep: "r"},
		{get: "process", expect: "caddy"},
		{use: "r"},
		{get: "code", expect: 3},
	]
}
cases: "the normal shutdown of a passing suite, which stops the services with -1, is not found": {
	suite: "machine"
	steps: [
		{call: "machine.neededExits", args: [{compose: _neededCompose, log: """
			26-12-23 04:16:29.000 INF Started command=["x"] process=database
			26-12-23 04:16:29.100 INF Started command=["x"] process=caddy
			26-12-23 04:16:29.200 INF Exited exit_code=0 process=migrate
			26-12-23 04:16:40.000 INF Exited exit_code=0 process=replay
			26-12-23 04:16:40.000 INF Process replay exited with code 0. Shutting down project...
			26-12-23 04:16:40.001 INF Exited exit_code=-1 process=caddy
			26-12-23 04:16:40.001 INF Exited exit_code=-1 process=database
			"""}]},
		{keep: "r"},
		{get: "process", expect: ""},
		{use: "r"},
		{get: "code", expect: 0},
	]
}
cases: "a shutdown by a signal is not found either, but a service that ended before it is": {
	suite: "machine"
	steps: [
		{call: "machine.neededExits", args: [{compose: _neededCompose, log: """
			26-12-23 04:16:29.000 INF Started command=["x"] process=database
			26-12-23 04:16:29.100 INF Started command=["x"] process=caddy
			26-12-23 04:16:29.200 INF Exited exit_code=0 process=migrate
			26-12-23 04:16:33.000 INF Exited exit_code=0 process=database
			26-12-23 04:16:40.000 INF Caught terminated - Shutting down the running processes...
			26-12-23 04:16:40.001 INF Exited exit_code=-1 process=caddy
			"""}]},
		{keep: "r"},
		{get: "process", expect: "database"},
		{use: "r"},
		{get: "code", expect: 0},
	]
}
cases: "the watch over a run folder stops the run with 1 when a needed process ends, names it with its code, and keeps its log where the message points": {
	suite: "machine"
	steps: [
		{call: "machine.neededWatch", args: [{
			log: "26-12-23 04:16:29.100 INF Started command=[\"x\"] process=caddy\n26-12-23 04:16:33.361 INF Exited exit_code=0 process=caddy\n"
			proc: "{\"level\":\"info\",\"process\":\"caddy\",\"message\":\"serving\"}\n{\"level\":\"info\",\"process\":\"auth\",\"message\":\"not caddy's\"}\n{\"level\":\"error\",\"process\":\"caddy\",\"message\":\"address already in use\"}\n"
		}]},
		{keep: "r"},
		{get: "stops", expect: "1", why: "once, though the exit stays in the log for every later poll"},
		{use: "r"},
		{get: "last", expect: "caddy 0", why: "the last read gives what the watch said"},
		{use: "r"},
		{get: "said", matches: "caddy exited 0 while the stack needed it \\(suite-replay\\); its log is <run>/exited-caddy.log"},
		{use: "r"},
		{get: "files", expect: "exited-caddy.log"},
		{use: "r"},
		{get: "kept", matches: "address already in use"},
		{use: "r"},
		{get: "foreign", expect: false, why: "only the process's own lines"},
	]
}
cases: "the watch lets a stack whose processes all run, or end only in a normal shutdown, alone; a process that ends mid-run is caught then": {
	suite: "machine"
	steps: [
		{call: "machine.neededWatch", args: [{log: "26-12-23 04:16:29.100 INF Started command=[\"x\"] process=caddy\n26-12-23 04:16:40.000 INF Process replay exited with code 0. Shutting down project...\n26-12-23 04:16:40.001 INF Exited exit_code=-1 process=caddy\n"}]},
		{keep: "quiet"},
		{get: "stops", expect: ""},
		{use: "quiet"},
		{get: "files", expect: ""},
		{call: "machine.neededWatch", args: [{log: "26-12-23 04:16:29.100 INF Started command=[\"x\"] process=caddy\n", later: "26-12-23 04:16:33.361 INF Exited exit_code=-1 process=caddy\n"}]},
		{keep: "mid"},
		{get: "stops", expect: "1"},
		{use: "mid"},
		{get: "said", matches: "caddy was killed \\(exit code -1\\) while the stack needed it"},
	]
}

_goodScript: "bayt-host-app suite-replay pc.log"
_goodCompose: "processes:\n  caddy:\n    command: x\n  replay:\n    depends_on:\n      caddy:\n        condition: process_healthy\n"
cases: "a gate whose compose file or script the needed-process watch could not read is refused before its stack starts (PRONTO-1743)": {
	suite: "machine"
	steps: [
		{call: "machine.readsNeededRefusals", args: [{script: _goodScript, compose: _goodCompose}]},
		{get: "refused", expect: "", why: "a script and a compose file in the shape it reads pass"},
		{call: "machine.readsNeededRefusals", args: [{script: _goodScript, compose: "processes:\n  caddy: {command: x}\n  replay: {depends_on: {caddy: {condition: process_healthy}}}\n"}]},
		{get: "refused", matches: "no process another process waits on.*regenerate it \\(./saytw generate\\), or slot.ts's gate no longer reads its shape"},
		{call: "machine.readsNeededRefusals", args: [{script: "bayt-host-app suite-replay proc.log", compose: _goodCompose}]},
		{get: "refused", matches: "no `pc.log` in the script.*regenerate it"},
		{call: "machine.readsNeededRefusals", args: [{script: "bayt-host-app run-replay pc.log", compose: _goodCompose}]},
		{get: "refused", matches: "no `suite-` in the script"},
		{call: "machine.readsNeededRefusals", args: [{script: "work-app suite-replay pc.log", compose: _goodCompose}]},
		{get: "refused", matches: "no `bayt-host-` in the script"},
	]
}
cases: "an exit the run's last read finds, between two polls, is reported though the watch never stopped the run": {
	suite: "machine"
	steps: [
		{call: "machine.neededWatch", args: [{poll: 60000, wait: 100, log: "26-12-23 04:16:29.100 INF Started command=[\"x\"] process=caddy\n26-12-23 04:16:33.361 INF Exited exit_code=0 process=caddy\n"}]},
		{keep: "r"},
		{get: "stops", expect: ""},
		{use: "r"},
		{get: "last", expect: "caddy 0"},
		{use: "r"},
		{get: "said", matches: "caddy exited 0 while the stack needed it"},
	]
}
cases: "a restart's line that arrives one poll after the exit does not stop the run": {
	suite: "machine"
	steps: [
		{call: "machine.neededWatch", args: [{poll: 200, laterMs: 300, wait: 800, log: "26-12-23 04:16:29.100 INF Started command=[\"x\"] process=caddy\n26-12-23 04:16:33.361 INF Exited exit_code=3 process=caddy\n", later: "26-12-23 04:16:33.361 INF Restarting caddy in 1 second(s)... Restarts: 1\n"}]},
		{keep: "r"},
		{get: "stops", expect: "", why: "the exit was seen once, in the first poll; the restart came before the second"},
		{use: "r"},
		{get: "last", expect: ""},
	]
}
cases: "with two suites, a suite that passed and shut down is left alone and the one with a needed exit is named": {
	suite: "machine"
	steps: [
		{call: "machine.neededWatch", args: [{
			log: "26-12-23 04:16:29.100 INF Started command=[\"x\"] process=caddy\n26-12-23 04:16:40.000 INF Process replay exited with code 0. Shutting down project...\n26-12-23 04:16:40.001 INF Exited exit_code=-1 process=caddy\n"
			second: "26-12-23 04:17:29.100 INF Started command=[\"x\"] process=caddy\n26-12-23 04:17:33.000 INF Exited exit_code=137 process=caddy\n"
		}]},
		{keep: "r"},
		{get: "stops", expect: "1"},
		{use: "r"},
		{get: "said", matches: "caddy exited 137 while the stack needed it \\(suite-visual\\)"},
	]
}
cases: "a log that cannot be written does not hide the process: the message names it and says so (PRONTO-1743)": {
	suite: "machine"
	steps: [
		{call: "machine.neededWatch", args: [{readonly: true, log: "26-12-23 04:16:33.361 INF Exited exit_code=0 process=caddy\n"}]},
		{keep: "r"},
		{get: "stops", expect: "1"},
		{use: "r"},
		{get: "said", matches: "caddy exited 0 while the stack needed it \\(suite-replay\\); its log could not be written to <run>/exited-caddy.log"},
	]
}
cases: "a restart logged after the shutdown began, for a service that exited as the suite ended, clears that exit": {
	suite: "machine"
	steps: [
		{call: "machine.neededExits", args: [{compose: _neededCompose, log: "26-12-23 04:16:33.000 INF Exited exit_code=3 process=caddy\n26-12-23 04:16:33.001 INF Process replay exited with code 0. Shutting down project...\n26-12-23 04:16:33.001 INF Restarting caddy in 1 second(s)... Restarts: 1\n26-12-23 04:16:33.002 INF Exited exit_code=-1 process=database\n"}]},
		{keep: "r"},
		{get: "process", expect: ""},
		{use: "r"},
		{get: "code", expect: 0},
	]
}
cases: "an exit before the shutdown still counts when a restart for another service follows it, and one after never does": {
	suite: "machine"
	steps: [
		{call: "machine.neededExits", args: [{compose: _neededCompose, log: "26-12-23 04:16:33.000 INF Exited exit_code=0 process=database\n26-12-23 04:16:33.001 INF Process replay exited with code 0. Shutting down project...\n26-12-23 04:16:33.001 INF Restarting caddy in 1 second(s)... Restarts: 1\n26-12-23 04:16:33.002 INF Exited exit_code=-1 process=caddy\n"}]},
		{keep: "r"},
		{get: "process", expect: "database"},
		{use: "r"},
		{get: "code", expect: 0},
	]
}
cases: "with two suites, a needed exit in the first one is found though the last one passed": {
	suite: "machine"
	steps: [
		{call: "machine.neededWatch", args: [{
			log: "26-12-23 04:16:29.100 INF Started command=[\"x\"] process=caddy\n26-12-23 04:16:33.000 INF Exited exit_code=0 process=caddy\n"
			second: "26-12-23 04:17:29.100 INF Started command=[\"x\"] process=caddy\n26-12-23 04:17:40.000 INF Process visual exited with code 0. Shutting down project...\n26-12-23 04:17:40.001 INF Exited exit_code=-1 process=caddy\n"
		}]},
		{keep: "r"},
		{get: "stops", expect: "1"},
		{use: "r"},
		{get: "said", matches: "caddy exited 0 while the stack needed it \\(suite-replay\\)"},
	]
}

cases: "bin/pronto-machine status says whether the installed cue budget is what this checkout installs: current 0, stale 1, not installed 3 (PRONTO-4466)": {
	suite: "machine"
	steps: [
		{call: "machine.machineStatus"},
		{keep: "r"},
		{get: "current.code", expect: 0, why: "every file the installer copies is the checkout's, the plist is as install.sh writes it and launchd holds the job"},
		{use: "r"},
		{get: "current.out", matches: "^cue-budget: current with machine/ at .*\n  cue         same [0-9a-f]{8}\n  slot.ts     same [0-9a-f]{8}\n  vetted.ts   same [0-9a-f]{8}\n  watchdog.sh same [0-9a-f]{8}\n  plist       same\n  launchd     dev.pronto.cue-watchdog loaded\n  plain cue   none outside mise\n$", why: "no cue stands where a process without mise's PATH would find one (PRONTO-3027)"},
		{use: "r"},
		{get: "stale.code", expect: 1, why: "a wrapper that is not the checkout's is the pt_BR failure of 21 Dec: a machine that nothing told to install again"},
		{use: "r"},
		{get: "stale.out", matches: "^cue-budget: stale against machine/ at .*\n  cue         differs: installed [0-9a-f]{8} \\(written [0-9]{4}-[0-9]{2}-[0-9]{2}\\), checkout [0-9a-f]{8}\n  slot.ts     same [0-9a-f]{8}\n", why: "it names the file, both hashes and when the installed one was written, and says the others are the same"},
		{use: "r"},
		{get: "missing.code", expect: 1},
		{use: "r"},
		{get: "missing.out", matches: "  slot.ts     missing \\(checkout [0-9a-f]{8}\\)\n", why: "a file the installer copies and the folder lacks"},
		{use: "r"},
		{get: "unloaded.code", expect: 1, why: "the files are current but launchd does not hold the watchdog"},
		{use: "r"},
		{get: "unloaded.out", matches: "  launchd     dev.pronto.cue-watchdog not loaded\n"},
		{use: "r"},
		{get: "oldPlist.code", expect: 1},
		{use: "r"},
		{get: "oldPlist.out", matches: "  plist       differs from what install.sh writes"},
		{use: "r"},
		{get: "none.code", expect: 3, why: "no wrapper in the folder: nothing is installed, which is not the same as stale"},
		{use: "r"},
		{get: "none.out", matches: "^cue-budget: not installed in .*run bin/pronto-machine install from this checkout"},
		{use: "r"},
		{get: "behindWrapper.code", expect: 0, why: "PRONTO-3027: under mise the tool's own cue stands behind the wrapper on the PATH; it is what the wrapper runs, so it is no unbudgeted plain cue, and plain-cue could not clear it"},
		{use: "r"},
		{get: "behindWrapper.out", matches: "\n  plain cue   none outside mise\n$"},
		{use: "r"},
		{get: "noWrapper.out", matches: "\n  plain cue   \\S+/mise/installs/github-cue-lang-cue/0\\.16\\.1/cue is not budgeted", why: "the same cue with no wrapper before it is a plain one"},
		{use: "r"},
		{get: "bothStale.out", matches: "run bin/pronto-machine install from an up-to-date checkout\ncue-budget: and a plain cue outside mise is not the budget's wrapper: then run bin/pronto-machine plain-cue", why: "stale files and a plain cue: both commands are named"},
	]
}
cases: "bin/pronto-machine plain-cue makes the plain cue the budget's wrapper, undoes it, and status says when it is not (PRONTO-3027)": {
	suite: "machine"
	steps: [
		{call: "machine.plainCue"},
		{keep: "r"},
		{get: "unbudgeted.code", expect: 1, why: "Homebrew's link at the plain cue's place claims nothing from the budget: a process without mise's PATH runs it unmetered"},
		{use: "r"},
		{get: "unbudgeted.out", matches: "\\n  plain cue   \\S+/prefix/bin/cue is not budgeted: a process without mise's PATH runs it claiming nothing\\n$"},
		{use: "r"},
		{get: "install.code", expect: 0},
		{use: "r"},
		{get: "notice", matches: "every account on this Mac that shares .*exit 127 from cue \\(never an unbudgeted run\\) until it runs bin/pronto-machine install", why: "it says so before it changes anything: the script reads the budget in the home of whoever runs cue"},
		{use: "r"},
		{get: "afterInstallLog", expect: ["list --versions cue", "unlink cue"], why: "Homebrew's cue is unlinked after the script stands at the name and has passed its check, never uninstalled: the keg stays"},
		{use: "r"},
		{get: "same", expect: "same", why: "what stands at the plain cue's place is machine/cue-plain, which status compares"},
		{use: "r"},
		{get: "isLink", expect: "file"},
		{use: "r"},
		{get: "againLog", expect: ["list --versions cue", "unlink cue", "list --versions cue", "unlink cue"], why: "a second run is idempotent: it writes the script again and clears the record again, so an install that stopped before its unlink is finished by it"},
		{use: "r"},
		{get: "run.code", expect: 7, why: "the evaluation's exit code is cue's own"},
		{use: "r"},
		{get: "run.out", matches: "^real cue \\(\\S+/prefix/opt/cue/bin/cue\\) export \\./spec -\\nfrom stdin\\n$", why: "the cue that ran is Homebrew's keg's, with the arguments as given and the caller's stdin"},
		{use: "r"},
		{get: "run.err", matches: "slot: cue \\.: weight 0 of [0-9]+ \\(cue memory 1 GB, [0-9]+ cores\\)", why: "it claimed cue memory from the pool: it came through the budget's wrapper"},
		{use: "r"},
		{get: "statusAfterClean", expect: true},
		{use: "r"},
		{get: "statusAfter.out", matches: "\\n  plain cue   \\S+/prefix/bin/cue same [0-9a-f]{8}\\n$"},
		{use: "r"},
		{get: "closed.code", expect: 127, why: "without the wrapper it stops and says so, and never runs a cue unbudgeted"},
		{use: "r"},
		{get: "closed.err", matches: "the memory budget's wrapper is missing"},
		{use: "r"},
		{get: "loopSelf.code", expect: 0, why: "a CUE_BUDGET_REAL that is the script would make the script and the wrapper run each other for ever: it is taken as unset (an endless loop is a 143 after the 30 s limit)"},
		{use: "r"},
		{get: "loopSelf.out", matches: "^real cue \\(\\S+/prefix/opt/cue/bin/cue\\) export"},
		{use: "r"},
		{get: "loopWrapper.code", expect: 0, why: "and so is a CUE_BUDGET_REAL that is a wrapper"},
		{use: "r"},
		{get: "loopInstall.code", expect: 0, why: "plain-cue's own check of the script does not hang under such a CUE_BUDGET_REAL"},
		{use: "r"},
		{get: "term.signals", expect: "TERM", why: "a TERM sent to the script reaches cue: the script execs the wrapper, whose handler stops cue (without exec the script alone would die and cue would run on)"},
		{use: "r"},
		{get: "noDeno.code", expect: 1, why: "`cue version` never claims, so it passes without deno: the check names deno and slot.ts, and changes nothing"},
		{use: "r"},
		{get: "noDeno.err", matches: "needs deno"},
		{use: "r"},
		{get: "noDenoLog", expect: []},
		{use: "r"},
		{get: "noDenoLink", expect: "../Cellar/cue/0.18.0/bin/cue"},
		{use: "r"},
		{get: "standInDeno.code", expect: 1, why: "a script named deno is no runtime: the check passes it over and refuses"},
		{use: "r"},
		{get: "standInDeno.err", matches: "found: none"},
		{use: "r"},
		{get: "standInDenoLink", expect: "../Cellar/cue/0.18.0/bin/cue"},
		{use: "r"},
		{get: "firstFail.code", expect: 1},
		{use: "r"},
		{get: "firstFailLink", expect: "../Cellar/cue/0.18.0/bin/cue", why: "a check that fails puts Homebrew's link back as it was"},
		{use: "r"},
		{get: "firstFailLog", expect: [], why: "and no brew call was made before it: the unlink comes last"},
		{use: "r"},
		{get: "firstFailLeft", expect: "cue", why: "no temporary file is left"},
		{use: "r"},
		{get: "secondFail.err", matches: "the earlier script is back"},
		{use: "r"},
		{get: "secondFailKept", expect: "script", why: "a second install whose check fails leaves the script that stood there, not an empty name"},
		{use: "r"},
		{get: "secondFailLeft", expect: "cue"},
		{use: "r"},
		{get: "unlinkFail.code", expect: 1, why: "an unlink that fails after the script is in place"},
		{use: "r"},
		{get: "unlinkFail.err", matches: "run it yourself: brew unlink cue"},
		{use: "r"},
		{get: "unlinkFailKept", expect: "script", why: "leaves the working script at the name, never none"},
		{use: "r"},
		{get: "unlinkFailRun.code", expect: 0},
		{use: "r"},
		{get: "midRemove.code", expect: 0, why: "--remove then, with Homebrew's record still saying linked (brew link would say \"Already linked\" and link nothing), clears the record and links"},
		{use: "r"},
		{get: "midLink", expect: "../Cellar/cue/0.18.0/bin/cue"},
		{use: "r"},
		{get: "removeLinkFail.code", expect: 1, why: "a link that fails on --remove is an exit 1 that names the command, never a silent 0"},
		{use: "r"},
		{get: "removeLinkFail.err", matches: "run it yourself: brew link cue"},
		{use: "r"},
		{get: "removeLinkFailKept", expect: "script", why: "and the script is put back, so a cue stands at the name"},
		{use: "r"},
		{get: "noKeg.code", expect: 0, why: "no keg (brew uninstall cue): mise's shims go last on the PATH and the wrapper asks mise exec once; the script, which stands on that PATH, is no cue it picks"},
		{use: "r"},
		{get: "noKeg.out", matches: "^real cue \\(\\S+/Cellar/cue/0\\.18\\.0/bin/cue\\) export \\./spec -\\n$"},
		{use: "r"},
		{get: "miseCalls", expect: 1},
		{use: "r"},
		{get: "removeLog", expect: ["list --versions cue", "link cue"]},
		{use: "r"},
		{get: "afterRemove", expect: "../Cellar/cue/0.18.0/bin/cue", why: "the way back: Homebrew's link is where it was"},
		{use: "r"},
		{get: "removeAgain.code", expect: 0},
		{use: "r"},
		{get: "stoppedLog", expect: ["list --versions cue", "link cue"]},
		{use: "r"},
		{get: "stoppedLink", expect: "../Cellar/cue/0.18.0/bin/cue", why: "no cue at the name and the keg in place (an earlier version's install stopped after its unlink): --remove links it"},
		{use: "r"},
		{get: "stoppedNoLink.code", expect: 1},
		{use: "r"},
		{get: "stoppedNoLink.err", matches: "run it yourself: brew link cue"},
		{use: "r"},
		{get: "foreign.code", expect: 1, why: "a cue that is neither Homebrew's link nor this script is left alone"},
		{use: "r"},
		{get: "foreignRemove.code", expect: 3, why: "3: nothing of its own to undo, which `pronto-machine remove` goes on past"},
		{use: "r"},
		{get: "foreignKept", expect: "#!/bin/sh\necho mine"},
		{use: "r"},
		{get: "fullRemove.code", expect: 0, why: "`pronto-machine remove` undoes the script before it deletes the budget"},
		{use: "r"},
		{get: "fullRemoveLink", expect: "../Cellar/cue/0.18.0/bin/cue"},
		{use: "r"},
		{get: "fullRemoveBudget", expect: "gone"},
		{use: "r"},
		{get: "failedRemove.code", expect: 1, why: "a failed undo stops it before the budget is deleted, which would leave a script that only exits 127"},
		{use: "r"},
		{get: "failedRemoveBudget", expect: "kept"},
		{use: "r"},
		{get: "failedRemoveScript", expect: "script"},
			{use: "r"},
		{get: "loopBare.code", expect: 0, why: "a CUE_BUDGET_REAL that is a bare name is looked up on the PATH, which finds the script first: it is taken as unset"},
		{use: "r"},
		{get: "loopBare.out", matches: "^real cue \\(\\S+/prefix/opt/cue/bin/cue\\) export"},
		{use: "r"},
		{get: "callerReal.out", matches: "^other cue export \\./spec -", why: "a caller's CUE_BUDGET_REAL that is a real cue is the one that runs: a guard that dropped every value would fail here"},
		{use: "r"},
		{get: "readonlyLeft.code", expect: 0, why: "a read-only .cue.new left by an earlier run is removed, not written over (a failed cp inside && is ignored by set -e)"},
		{use: "r"},
		{get: "readonlyLeftScript", expect: "script"},
		{use: "r"},
		{get: "dirLeft.code", expect: 1, why: "a leftover that cannot be removed stops the install before the name is touched"},
		{use: "r"},
		{get: "dirLeftLink", expect: "../Cellar/cue/0.18.0/bin/cue"},
		{use: "r"},
		{get: "dirLeftLog", expect: [], why: "and Homebrew was not asked for anything"},
		{use: "r"},
		{get: "removeUnlinkFail.code", expect: 1, why: "an unlink that fails while the record still says linked leaves nothing at the name: the script is put back"},
		{use: "r"},
		{get: "removeUnlinkFailKept", expect: "script"},
		{use: "r"},
		{get: "removeListFail.code", expect: 1, why: "a brew list that fails, with the keg on disk, is no proof that there is no cue to link"},
		{use: "r"},
		{get: "removeListFailKept", expect: "script"},
		{use: "r"},
		{get: "removeUnlinkFull.code", expect: 1},
		{use: "r"},
		{get: "removeUnlinkBudget", expect: "kept", why: "pronto-machine remove stops before it deletes the budget the script needs"},
		{use: "r"},
		{get: "neverRan.code", expect: 0},
		{use: "r"},
		{get: "neverRanLog", expect: [], why: "plain-cue never ran: a cue someone unlinked on purpose is not linked back by remove"},
		{use: "r"},
		{get: "neverRanName", expect: "absent"},
		{use: "r"},
		{get: "neverRanBudget", expect: "gone"},
			{use: "r"},
		{get: "prefixFail.code", expect: 1, why: "brew --prefix fails (a deleted current folder does it): remove cannot tell whether the script stands, and must not take it for none"},
		{use: "r"},
		{get: "prefixFail.err", matches: "brew --prefix failed"},
		{use: "r"},
		{get: "prefixFailBudget", expect: "kept"},
		{use: "r"},
		{get: "prefixFailScript", expect: "script"},
	]
}
// The watchdog's total rule (PRONTO-4721): every pass runs machine/watchdog.sh on a process table given as data, with a stand-in for kill.
// Rows are [pid, parent, GB resident, cpu %, name]; the budget is CUE_MEM_GB 40 and the ceiling 96 unless a case says otherwise.
cases: "the watchdog brings many cues that are each under the ceiling and together over the budget back under it in one pass, the largest no holder admitted first, with low swap": {
	suite: "machine"
	steps: [
		{call: "machine.watchdogPass", args: [{
			env: {CUE_MEM_GB: "40"}
			table: [[2001, 1, 14, 0, "cue"], [2002, 1, 12, 0, "cue"], [2003, 1, 10, 0, "cue"], [2004, 1, 9, 0, "cue"], [2005, 1, 8, 0, "cue"], [2006, 1, 7, 0, "cue"], [2007, 1, 6, 0, "cue"], [2008, 1, 5, 0, "cue"]]
		}]},
		{keep: "r"},
		{get: "killed", expect: [2001, 2002, 2003], why: "71 GB held, 40 allowed: the three largest go (71, 57, 45, 35 GB) and the pass stops there, the smaller five left alone"},
		{use: "r"},
		{get: "markers", expect: [2001, 2002, 2003], why: "each kill leaves its marker for the wrapper"},
		{use: "r"},
		{get: "log.0", matches: "^[0-9-]+ [0-9:]+ BRT killed pid=2001 rss=14.0GB reason=total class=unadmitted level=100 swap=0GB cwd=\\? cmd=\\?$", why: "the line says why, how big and that no holder admitted it; the folder is not looked up for a total"},
	]
}
cases: "the watchdog never touches cues a cue holder admitted while the total fits, takes the unadmitted ones first even when they are smaller, and sees a holder through its children": {
	suite: "machine"
	steps: [
		{call: "machine.watchdogPass", args: [{
			env: {CUE_MEM_GB: "40"}
			holders: [{dir: "job-1000", pid: 1000, weight: "1000 4 cue mem=20 cores=3"}]
			table: [[1000, 1, 0.1, 0, "deno"], [3100, 1000, 0.1, 0, "sh"], [3001, 1000, 20, 0, "cue"], [3002, 3100, 15, 0, "cue"], [4001, 1, 8, 0, "cue"], [4002, 1, 4, 0, "cue"]]
		}]},
		{keep: "r"},
		{get: "killed", expect: [4001], why: "47 GB held, 35 of them admitted: the unadmitted 8 GB one goes (39 GB) and the admitted 20 GB one, the largest, stays"},
	]
}
cases: "the watchdog counts raw cues under a holder of weight only as unadmitted: a gate's loop of cues is killed down to the budget": {
	suite: "machine"
	steps: [
		{call: "machine.watchdogPass", args: [{
			env: {CUE_MEM_GB: "40"}
			holders: [{dir: "job-1100", pid: 1100, weight: "1100 8"}, {dir: "slot-1", pid: 1101, weight: "1101 8 in=1100"}]
			table: [[1100, 1, 0.1, 0, "deno"], [1101, 1, 0.1, 0, "deno"], [5001, 1100, 24, 0, "cue"], [5002, 1100, 20, 0, "cue"], [5003, 1101, 16, 0, "cue"]]
		}]},
		{keep: "r"},
		{get: "killed", expect: [5001], why: "60 GB of cues under holders that claim weight, not cue memory: none admitted, so the largest goes (36 GB)"},
	]
}
cases: "the watchdog leaves one admitted cue over the budget alone, and with a small unadmitted cue beside it, since the pool admits the oldest claim whatever its size": {
	suite: "machine"
	steps: [
		{call: "machine.watchdogPass", args: [{
			env: {CUE_MEM_GB: "40"}
			holders: [{dir: "job-1000", pid: 1000, weight: "1000 4 cue mem=62 cores=3"}]
			table: [[1000, 1, 0.1, 0, "deno"], [3001, 1000, 50, 0, "cue"]]
		}]},
		{get: "killed", expect: [], why: "50 GB admitted, within the ceiling: left"},
		{call: "machine.watchdogPass", args: [{
			env: {CUE_MEM_GB: "40"}
			holders: [{dir: "job-1000", pid: 1000, weight: "1000 4 cue mem=62 cores=3"}]
			table: [[1000, 1, 0.1, 0, "deno"], [3001, 1000, 50, 0, "cue"], [4001, 1, 3, 0, "cue"]]
		}]},
		{get: "killed", expect: [], why: "the admitted ones alone are over the budget: the unadmitted cue beside it is not killed either, nothing is within reach of the budget"},
	]
}
cases: "the watchdog brings a total over the ceiling made only of admitted cues back under it, the largest first, and the unadmitted before the admitted when both are there": {
	suite: "machine"
	steps: [
		{call: "machine.watchdogPass", args: [{
			env: {CUE_MEM_GB: "40"}
			holders: [{dir: "job-1000", pid: 1000, weight: "1000 4 cue mem=62 cores=3"}]
			table: [[1000, 1, 0.1, 0, "deno"], [3001, 1000, 42, 0, "cue"], [3002, 1000, 40, 0, "cue"], [3003, 1000, 38, 0, "cue"]]
		}]},
		{get: "killed", expect: [3001], why: "120 GB admitted, 96 allowed: the largest goes (78 GB)"},
		{call: "machine.watchdogPass", args: [{
			env: {CUE_MEM_GB: "40"}
			holders: [{dir: "job-1000", pid: 1000, weight: "1000 4 cue mem=62 cores=3"}]
			table: [[1000, 1, 0.1, 0, "deno"], [3001, 1000, 60, 0, "cue"], [4001, 1, 20, 0, "cue"], [4002, 1, 20, 0, "cue"]]
		}]},
		{get: "killed", expect: [4001], why: "100 GB held, 96 allowed: an unadmitted cue goes first (80 GB) though the admitted one is larger, and the pass stops there"},
	]
}
cases: "the watchdog keeps its per-process ceiling and counts a cue it killed for it as gone before it adds up the total": {
	suite: "machine"
	steps: [
		{call: "machine.watchdogPass", args: [{
			env: {CUE_MEM_GB: "40"}
			table: [[2001, 1, 100, 0, "cue"], [2002, 1, 30, 0, "cue"], [2003, 1, 20, 0, "cue"]]
		}]},
		{keep: "r"},
		{get: "killed", expect: [2001, 2002], why: "the 100 GB one goes for its size; the other two are 50 GB, so the 30 GB one goes too, which a total that still counted the first would also kill the 20 GB one for"},
		{use: "r"},
		{get: "log.0", matches: "reason=over level=100"},
		{use: "r"},
		{get: "log.1", matches: "reason=total class=unadmitted"},
	]
}
cases: "the watchdog reads the budget from the machine's file when CUE_MEM_GB is not set, and CUE_MEM_GB wins over the file": {
	suite: "machine"
	steps: [
		{call: "machine.watchdogPass", args: [{
			file: "30\n"
			table: [[2001, 1, 20, 0, "cue"], [2002, 1, 15, 0, "cue"]]
		}]},
		{get: "killed", expect: [2001], why: "35 GB held, 30 in the file: the 20 GB one goes"},
		{call: "machine.watchdogPass", args: [{
			file: "30\n"
			env: {CUE_MEM_GB: "60"}
			table: [[2001, 1, 20, 0, "cue"], [2002, 1, 15, 0, "cue"]]
		}]},
		{get: "killed", expect: [], why: "35 GB is within the 60 GB the environment gives"},
	]
}
cases: "the watchdog treats what it cannot read as admitted, and an absent pool as empty": {
	suite: "machine"
	steps: [
		{call: "machine.watchdogPass", args: [{
			env: {CUE_MEM_GB: "40"}, pool: "unreadable"
			table: [[2001, 1, 20, 0, "cue"], [2002, 1, 20, 0, "cue"], [2003, 1, 20, 0, "cue"]]
		}]},
		{get: "killed", expect: [], why: "a pool it cannot read says nothing: 60 GB is within the ceiling, left"},
		{call: "machine.watchdogPass", args: [{
			env: {CUE_MEM_GB: "40"}
			holders: [{dir: "job-1200", pid: 1200, weight: null}]
			table: [[1200, 1, 0.1, 0, "deno"], [6001, 1200, 30, 0, "cue"], [6002, 1, 20, 0, "cue"]]
		}]},
		{get: "killed", expect: [6002], why: "the cue under a holder whose record is unreadable counts as admitted (30 GB, within the budget): only the other one goes"},
		{call: "machine.watchdogPass", args: [{
			env: {CUE_MEM_GB: "40"}, pool: "absent"
			table: [[2001, 1, 25, 0, "cue"], [2002, 1, 20, 0, "cue"]]
		}]},
		{get: "killed", expect: [2001], why: "an absent pool is an empty one: both unadmitted, the larger goes"},
		{call: "machine.watchdogPass", args: [{
			env: {CUE_MEM_GB: "40"}
			table: []
		}]},
		{get: "code", expect: 0, why: "an empty process table kills nothing and is no failure"},
	]
}
cases: "the watchdog, given a process table and no kill stand-in, signals nothing and says it would": {
	suite: "machine"
	steps: [
		{call: "machine.watchdogPass", args: [{
			env: {CUE_MEM_GB: "40"}, stand: false
			table: [[2001, 1, 100, 0, "cue"], [2002, 1, 30, 0, "cue"], [2003, 1, 20, 0, "cue"]]
		}]},
		{keep: "r"},
		{get: "killed", expect: [], why: "no stand-in was called"},
		{use: "r"},
		{get: "markers", expect: [], why: "and no marker was left"},
		{use: "r"},
		{get: "log.0", matches: "would kill pid=2001 .*reason=over"},
	]
}
cases: "a cue the watchdog killed for the total is put in line again, as after pressure, and one killed for its own size is not": {
	suite: "machine"
	steps: [
		{call: "machine.watchdogRequeue"},
		{keep: "r"},
		{get: "total", expect: true},
		{use: "r"},
		{get: "pressure", expect: true},
		{use: "r"},
		{get: "over", expect: false, why: "a cue past the ceiling is too big for the machine: evaluating it again would only kill it again"},
		{use: "r"},
		{get: "none", expect: false},
		{use: "r"},
		{get: "first", expect: 80, why: "a claim of 16 GB that peaked at 80 queues again with 80, not the 16 that let it in beside the same neighbour"},
		{use: "r"},
		{get: "record", expect: [80, 80, 90], why: "the retry was admitted with 80 and its record never falls below it: a first sample under 80 leaves it, one over 80 raises it"},
		{use: "r"},
		{get: "rounded", expect: 80.12, why: "the peak is rounded to two decimals, as the sampler writes it"},
		{use: "r"},
		{get: "grown", expect: 16, why: "a peak under the claim leaves the claim: the larger of the two"},
		{use: "r"},
		{get: "second", expect: null, why: "a second kill ends the job"},
		{use: "r"},
		{get: "overKill", expect: null},
		{use: "r"},
		{get: "noMem", expect: null},
		{use: "r"},
		{get: "exited", expect: null},
	]
}
cases: "the watchdog holds the incident's forty 7 GB cues to the budget in one pass: the ceiling step and then the budget step both run": {
	suite: "machine"
	steps: [
		{call: "machine.watchdogPass", args: [{
			env: {CUE_MEM_GB: "40"}
			table: [[3000, 1, 7, 0, "cue"], [3001, 1, 7, 0, "cue"], [3002, 1, 7, 0, "cue"], [3003, 1, 7, 0, "cue"], [3004, 1, 7, 0, "cue"], [3005, 1, 7, 0, "cue"], [3006, 1, 7, 0, "cue"], [3007, 1, 7, 0, "cue"], [3008, 1, 7, 0, "cue"], [3009, 1, 7, 0, "cue"], [3010, 1, 7, 0, "cue"], [3011, 1, 7, 0, "cue"], [3012, 1, 7, 0, "cue"], [3013, 1, 7, 0, "cue"], [3014, 1, 7, 0, "cue"], [3015, 1, 7, 0, "cue"], [3016, 1, 7, 0, "cue"], [3017, 1, 7, 0, "cue"], [3018, 1, 7, 0, "cue"], [3019, 1, 7, 0, "cue"], [3020, 1, 7, 0, "cue"], [3021, 1, 7, 0, "cue"], [3022, 1, 7, 0, "cue"], [3023, 1, 7, 0, "cue"], [3024, 1, 7, 0, "cue"], [3025, 1, 7, 0, "cue"], [3026, 1, 7, 0, "cue"], [3027, 1, 7, 0, "cue"], [3028, 1, 7, 0, "cue"], [3029, 1, 7, 0, "cue"], [3030, 1, 7, 0, "cue"], [3031, 1, 7, 0, "cue"], [3032, 1, 7, 0, "cue"], [3033, 1, 7, 0, "cue"], [3034, 1, 7, 0, "cue"], [3035, 1, 7, 0, "cue"], [3036, 1, 7, 0, "cue"], [3037, 1, 7, 0, "cue"], [3038, 1, 7, 0, "cue"], [3039, 1, 7, 0, "cue"]]
		}]},
		{keep: "r"},
		{get: "count", expect: 35, why: "280 GB held: 27 go for the ceiling (91 GB left), 8 more for the budget (35 GB), and a pass that stopped at the ceiling would leave 91"},
	]
}
cases: "the watchdog leaves cues under the wrapper's direct-run size alone for the budget: they run outside the pool, and killing them frees almost nothing": {
	suite: "machine"
	steps: [
		{call: "machine.watchdogPass", args: [{
			env: {CUE_MEM_GB: "40"}
			holders: [{dir: "job-1000", pid: 1000, weight: "1000 4 cue mem=50 cores=3"}]
			table: [[1000, 1, 0.1, 0, "deno"], [3001, 1000, 39.5, 0, "cue"], [4001, 1, 0.6, 0, "cue"], [4002, 1, 0.3, 0, "cue"]]
		}]},
		{get: "killed", expect: [], why: "40.4 GB held, 40 allowed, but the two unadmitted ones are under 1 GB"},
	]
}
cases: "the watchdog reads a ps name in parentheses as a cue and a name like cue-lsp as no cue, and the ceiling still takes a cue under the direct-run size": {
	suite: "machine"
	steps: [
		{call: "machine.watchdogPass", args: [{
			table: [[2001, 1, 100, 0, "(cue)"], [2002, 1, 100, 0, "cue-lsp"], [2003, 1, 3, 0, "/opt/bin/cue"]]
		}]},
		{get: "killed", expect: [2001], why: "(cue) is a cue and is killed for its size; the 100 GB cue-lsp is no cue and is left"},
		{call: "machine.watchdogPass", args: [{
			env: {CUE_WATCHDOG_MAX_GB: "1"}
			table: [[2001, 1, 0.6, 0, "cue"], [2002, 1, 0.5, 0, "cue"], [2003, 1, 0.4, 0, "cue"]]
		}]},
		{get: "killed", expect: [2001], why: "1.5 GB held, 1 allowed by the ceiling: it takes the 0.6 GB cue, though under the direct-run size"},
	]
}
cases: "the watchdog reads holders by their records: a dead holder admits nothing, a record for another pid is not the holder's, `cue` alone or `mem=` alone admits": {
	suite: "machine"
	steps: [
		{call: "machine.watchdogPass", args: [{
			env: {CUE_MEM_GB: "40"}
			holders: [{dir: "job-1000", pid: 1000, weight: "1000 4 cue mem=62"}]
			table: [[3001, 1000, 30, 0, "cue"], [4001, 1, 25, 0, "cue"]]
		}]},
		{get: "killed", expect: [3001], why: "holder 1000 is not in the table: dead, so it admits nothing and the larger cue under it goes"},
		{call: "machine.watchdogPass", args: [{
			env: {CUE_MEM_GB: "40"}
			holders: [{dir: "job-1000", pid: 1000, weight: "999 4 cue mem=62"}]
			table: [[1000, 1, 0.1, 0, "deno"], [3001, 1000, 30, 0, "cue"], [4001, 1, 25, 0, "cue"]]
		}]},
		{get: "killed", expect: [3001], why: "the record names pid 999, not 1000: slot.ts's weightOf takes it for a plain weight, so nothing is admitted"},
		{call: "machine.watchdogPass", args: [{
			env: {CUE_MEM_GB: "40"}
			holders: [{dir: "job-1000", pid: 1000, weight: "1000 4 cue"}]
			table: [[1000, 1, 0.1, 0, "deno"], [3001, 1000, 30, 0, "cue"], [4001, 1, 25, 0, "cue"]]
		}]},
		{get: "killed", expect: [4001], why: "`cue` alone admits: the unadmitted cue goes"},
		{call: "machine.watchdogPass", args: [{
			env: {CUE_MEM_GB: "40"}
			holders: [{dir: "job-1000", pid: 1000, weight: "1000 4 mem=8"}]
			table: [[1000, 1, 0.1, 0, "deno"], [3001, 1000, 30, 0, "cue"], [4001, 1, 25, 0, "cue"]]
		}]},
		{get: "killed", expect: [4001], why: "`mem=` alone admits too"},
	]
}
cases: "the watchdog takes the pressure kill first and counts it gone before the total": {
	suite: "machine"
	steps: [
		{call: "machine.watchdogPass", args: [{
			env: {CUE_MEM_GB: "40", CUE_WATCHDOG_LEVEL: "5", CUE_WATCHDOG_SWAP_GB_NOW: "20"}
			table: [[2001, 1, 30, 0, "cue"], [2002, 1, 25, 0, "cue"], [2003, 1, 20, 0, "cue"], [2004, 1, 4, 0, "cue"]]
		}]},
		{get: "killed", expect: [2001, 2002], why: "79 GB held: pressure takes the 30 GB one (49 left), the total the next, the 25 GB one (24 left); a total that still counted the first would also take the 20 GB one"},
	]
}
cases: "the watchdog given an unusable ceiling stops with an error and kills nothing": {
	suite: "machine"
	steps: [
		{call: "machine.watchdogPass", args: [{
			env: {CUE_WATCHDOG_MAX_GB: "0"}
			table: [[2001, 1, 20, 0, "cue"], [2002, 1, 20, 0, "cue"]]
		}]},
		{keep: "ceilingBad"},
		{get: "killed", expect: []},
		{use: "ceilingBad"},
		{get: "code", expect: 1, why: "an unusable ceiling stops the pass with an error, killing nothing"},
	]
}
cases: "the watchdog kills nothing for a budget that rounds to 0 KB, and reads the file when CUE_MEM_GB is no number": {
	suite: "machine"
	steps: [
		{call: "machine.watchdogPass", args: [{
			env: {CUE_MEM_GB: "0.0000001", CUE_WATCHDOG_MAX_GB: "96"}
			table: [[2001, 1, 20, 0, "cue"], [2002, 1, 20, 0, "cue"]]
		}]},
		{get: "killed", expect: [], why: "a budget of 0 KB is no budget: without the guard, both cues would go"},
		{call: "machine.watchdogPass", args: [{
			file: "30\n"
			env: {CUE_MEM_GB: "abc"}
			table: [[2001, 1, 20, 0, "cue"], [2002, 1, 15, 0, "cue"]]
		}]},
		{get: "killed", expect: [2001], why: "abc is no budget: the file's 30 GB holds, and the 20 GB one goes"},
	]
}
cases: "the watchdog does not let many cues under the direct-run size pass the budget: 96 of 0.99 GB hold 95 GB and end at 40 or fewer left": {
	suite: "machine"
	steps: [
		{call: "machine.watchdogPass", args: [{
			env: {CUE_MEM_GB: "40"}
			table: [[5000, 1, 0.99, 0, "cue"], [5001, 1, 0.99, 0, "cue"], [5002, 1, 0.99, 0, "cue"], [5003, 1, 0.99, 0, "cue"], [5004, 1, 0.99, 0, "cue"], [5005, 1, 0.99, 0, "cue"], [5006, 1, 0.99, 0, "cue"], [5007, 1, 0.99, 0, "cue"], [5008, 1, 0.99, 0, "cue"], [5009, 1, 0.99, 0, "cue"], [5010, 1, 0.99, 0, "cue"], [5011, 1, 0.99, 0, "cue"], [5012, 1, 0.99, 0, "cue"], [5013, 1, 0.99, 0, "cue"], [5014, 1, 0.99, 0, "cue"], [5015, 1, 0.99, 0, "cue"], [5016, 1, 0.99, 0, "cue"], [5017, 1, 0.99, 0, "cue"], [5018, 1, 0.99, 0, "cue"], [5019, 1, 0.99, 0, "cue"], [5020, 1, 0.99, 0, "cue"], [5021, 1, 0.99, 0, "cue"], [5022, 1, 0.99, 0, "cue"], [5023, 1, 0.99, 0, "cue"], [5024, 1, 0.99, 0, "cue"], [5025, 1, 0.99, 0, "cue"], [5026, 1, 0.99, 0, "cue"], [5027, 1, 0.99, 0, "cue"], [5028, 1, 0.99, 0, "cue"], [5029, 1, 0.99, 0, "cue"], [5030, 1, 0.99, 0, "cue"], [5031, 1, 0.99, 0, "cue"], [5032, 1, 0.99, 0, "cue"], [5033, 1, 0.99, 0, "cue"], [5034, 1, 0.99, 0, "cue"], [5035, 1, 0.99, 0, "cue"], [5036, 1, 0.99, 0, "cue"], [5037, 1, 0.99, 0, "cue"], [5038, 1, 0.99, 0, "cue"], [5039, 1, 0.99, 0, "cue"], [5040, 1, 0.99, 0, "cue"], [5041, 1, 0.99, 0, "cue"], [5042, 1, 0.99, 0, "cue"], [5043, 1, 0.99, 0, "cue"], [5044, 1, 0.99, 0, "cue"], [5045, 1, 0.99, 0, "cue"], [5046, 1, 0.99, 0, "cue"], [5047, 1, 0.99, 0, "cue"], [5048, 1, 0.99, 0, "cue"], [5049, 1, 0.99, 0, "cue"], [5050, 1, 0.99, 0, "cue"], [5051, 1, 0.99, 0, "cue"], [5052, 1, 0.99, 0, "cue"], [5053, 1, 0.99, 0, "cue"], [5054, 1, 0.99, 0, "cue"], [5055, 1, 0.99, 0, "cue"], [5056, 1, 0.99, 0, "cue"], [5057, 1, 0.99, 0, "cue"], [5058, 1, 0.99, 0, "cue"], [5059, 1, 0.99, 0, "cue"], [5060, 1, 0.99, 0, "cue"], [5061, 1, 0.99, 0, "cue"], [5062, 1, 0.99, 0, "cue"], [5063, 1, 0.99, 0, "cue"], [5064, 1, 0.99, 0, "cue"], [5065, 1, 0.99, 0, "cue"], [5066, 1, 0.99, 0, "cue"], [5067, 1, 0.99, 0, "cue"], [5068, 1, 0.99, 0, "cue"], [5069, 1, 0.99, 0, "cue"], [5070, 1, 0.99, 0, "cue"], [5071, 1, 0.99, 0, "cue"], [5072, 1, 0.99, 0, "cue"], [5073, 1, 0.99, 0, "cue"], [5074, 1, 0.99, 0, "cue"], [5075, 1, 0.99, 0, "cue"], [5076, 1, 0.99, 0, "cue"], [5077, 1, 0.99, 0, "cue"], [5078, 1, 0.99, 0, "cue"], [5079, 1, 0.99, 0, "cue"], [5080, 1, 0.99, 0, "cue"], [5081, 1, 0.99, 0, "cue"], [5082, 1, 0.99, 0, "cue"], [5083, 1, 0.99, 0, "cue"], [5084, 1, 0.99, 0, "cue"], [5085, 1, 0.99, 0, "cue"], [5086, 1, 0.99, 0, "cue"], [5087, 1, 0.99, 0, "cue"], [5088, 1, 0.99, 0, "cue"], [5089, 1, 0.99, 0, "cue"], [5090, 1, 0.99, 0, "cue"], [5091, 1, 0.99, 0, "cue"], [5092, 1, 0.99, 0, "cue"], [5093, 1, 0.99, 0, "cue"], [5094, 1, 0.99, 0, "cue"], [5095, 1, 0.99, 0, "cue"]]
		}]},
		{get: "count", expect: 56, why: "95 GB held, 40 allowed, and the small ones together are over a tenth of the budget: 56 go, 40 of 0.99 GB (39.6 GB) stay"},
	]
}
cases: "the watchdog names a cue by its name after the path, as `cue` or `(cue)` and nothing else": {
	suite: "machine"
	steps: [
		{call: "machine.watchdogPass", args: [{
			table: [[2001, 1, 100, 0, "(cue"], [2002, 1, 100, 0, "cue)"], [2003, 1, 100, 0, "/x/(cue)"], [2004, 1, 100, 0, "/opt/bin/cue"]]
		}]},
		{get: "killed", expect: [2003, 2004], why: "(cue and cue) are no cue; /x/(cue) is one, counted and killed alike, so the rule can act on it"},
	]
}
cases: "a job the watchdog killed for the total queues again, and its record while it runs still says the peak it was admitted with (PRONTO-4721)": {
	suite: "machine"
	steps: [
		{call: "machine.retryRecord"},
		{keep: "r"},
		{get: "code", expect: 0},
		{use: "r"},
		{get: "said", expect: true, why: "the first attempt was killed and put in line again"},
		{use: "r"},
		{get: "held", expect: true, why: "the first attempt held 150 MB: the retry's record never falls to the 0.04 GB the idle second attempt holds"},
	]
}
