// The queue rule of workflow.cue (#Next) held to cases, as data: each says the Ready issues a lane
// has and the order they are pulled in and the key that starts. `cue vet -c=false ./devflow` fails
// when #Next gives another answer, and tests/unit/devflow_workflow.cue runs the same cases through
// flow.js (pullOrder, mayStart), so the JS and this file cannot drift apart. A case that names no
// `order` says only which issue starts.
package devflow

queueCases: [string]: {
	in: #NextIn
	want: {
		order?: [...string]
		next: string | null
	}
}

// A lane of engineers: how many slots, and how many are busy.
_lane: {slots: 6, busy: 1}

queueCases: {
	"order filed: the oldest filed first, though it has been Ready for less time": {
		in: {order: "filed", lane: _lane, ready: [
			{key: "ACME-9", sequence: 9, bug: false, priority: "none", readyAt: "2026-11-14T10:00:00Z", filedAt: "2026-11-14T10:00:00Z"},
			{key: "ACME-5", sequence: 5, bug: false, priority: "none", readyAt: "2026-11-15T10:00:00Z", filedAt: "2026-11-01T10:00:00Z"},
		]}
		want: {order: ["ACME-5", "ACME-9"], next: "ACME-5"}
	}
	"order ready: first into Ready first, whenever each was filed": {
		in: {order: "ready", lane: _lane, ready: [
			{key: "ACME-9", sequence: 9, bug: false, priority: "none", readyAt: "2026-11-14T10:00:00Z", filedAt: "2026-11-14T10:00:00Z"},
			{key: "ACME-5", sequence: 5, bug: false, priority: "none", readyAt: "2026-11-15T10:00:00Z", filedAt: "2026-11-01T10:00:00Z"},
		]}
		want: {order: ["ACME-9", "ACME-5"], next: "ACME-9"}
	}
	"the same time: the number decides": {
		in: {lane: _lane, ready: [
			{key: "ACME-6", sequence: 6, bug: false, priority: "none", readyAt: "2026-11-13T12:00:00Z", filedAt: "2026-11-13T12:00:00Z"},
			{key: "ACME-4", sequence: 4, bug: false, priority: "none", readyAt: "2026-11-13T12:00:00Z", filedAt: "2026-11-13T12:00:00Z"},
		]}
		want: {order: ["ACME-4", "ACME-6"], next: "ACME-4"}
	}
	"a P1 bug jumps the queue, a P1 feature does not": {
		in: {lane: _lane, ready: [
			{key: "ACME-1", sequence: 1, bug: false, priority: "P1", readyAt: "2026-11-15T10:00:00Z", filedAt: "2026-11-15T10:00:00Z"},
			{key: "ACME-9", sequence: 9, bug: false, priority: "none", readyAt: "2026-11-14T10:00:00Z", filedAt: "2026-11-14T10:00:00Z"},
			{key: "ACME-4", sequence: 4, bug: true, priority: "P1", readyAt: "2026-11-16T10:00:00Z", filedAt: "2026-11-16T10:00:00Z"},
		]}
		want: {order: ["ACME-4", "ACME-9", "ACME-1"], next: "ACME-4"}
	}
	"a bug at a priority queue.jump does not name does not jump": {
		in: {jump: ["P0"], lane: _lane, ready: [
			{key: "ACME-1", sequence: 1, bug: false, priority: "none", readyAt: "2026-11-15T10:00:00Z", filedAt: "2026-11-15T10:00:00Z"},
			{key: "ACME-4", sequence: 4, bug: true, priority: "P1", readyAt: "2026-11-16T10:00:00Z", filedAt: "2026-11-16T10:00:00Z"},
		]}
		want: {order: ["ACME-1", "ACME-4"], next: "ACME-1"}
	}
	"a P0 bug goes before a P1 bug that has been Ready longer": {
		in: {lane: _lane, ready: [
			{key: "ACME-2", sequence: 2, bug: true, priority: "P1", readyAt: "2026-11-10T10:00:00Z", filedAt: "2026-11-10T10:00:00Z"},
			{key: "ACME-3", sequence: 3, bug: true, priority: "P0", readyAt: "2026-11-16T10:00:00Z", filedAt: "2026-11-16T10:00:00Z"},
		]}
		want: {order: ["ACME-3", "ACME-2"], next: "ACME-3"}
	}
	"a full lane starts only a P0, even one that is no bug": {
		in: {lane: {slots: 1, busy: 1}, ready: [
			{key: "ACME-2", sequence: 2, bug: true, priority: "P1", readyAt: "2026-11-10T10:00:00Z", filedAt: "2026-11-10T10:00:00Z"},
			{key: "ACME-4", sequence: 4, bug: false, priority: "P3", readyAt: "2026-11-11T10:00:00Z", filedAt: "2026-11-11T10:00:00Z"},
			{key: "ACME-3", sequence: 3, bug: false, priority: "P0", readyAt: "2026-11-16T10:00:00Z", filedAt: "2026-11-16T10:00:00Z"},
		]}
		want: {order: ["ACME-2", "ACME-4", "ACME-3"], next: "ACME-3"}
	}
	"a full lane with no P0 starts nothing": {
		in: {lane: {slots: 1, busy: 1}, ready: [
			{key: "ACME-2", sequence: 2, bug: true, priority: "P1", readyAt: "2026-11-10T10:00:00Z", filedAt: "2026-11-10T10:00:00Z"},
		]}
		want: {next: null}
	}
	"a team with no such lane starts only a P0": {
		in: {lane: {slots: 0, busy: 0}, ready: [
			{key: "ACME-2", sequence: 2, bug: false, priority: "none", readyAt: "2026-11-10T10:00:00Z", filedAt: "2026-11-10T10:00:00Z"},
		]}
		want: {next: null}
	}
	"only the reserved slots free: the feature is next, past an older issue that is none": {
		in: {lane: {slots: 3, busy: 2, reserved: 1}, ready: [
			{key: "ACME-3", sequence: 3, bug: false, priority: "none", readyAt: "2026-11-10T10:00:00Z", filedAt: "2026-11-10T10:00:00Z"},
			{key: "ACME-4", sequence: 4, bug: false, feature: true, priority: "none", readyAt: "2026-11-11T10:00:00Z", filedAt: "2026-11-11T10:00:00Z"},
		]}
		want: {order: ["ACME-3", "ACME-4"], next: "ACME-4"}
	}
	"a slot open to any issue is free: the older issue starts, feature or not": {
		in: {lane: {slots: 3, busy: 1, reserved: 1}, ready: [
			{key: "ACME-3", sequence: 3, bug: false, priority: "none", readyAt: "2026-11-10T10:00:00Z", filedAt: "2026-11-10T10:00:00Z"},
			{key: "ACME-4", sequence: 4, bug: false, feature: true, priority: "none", readyAt: "2026-11-11T10:00:00Z", filedAt: "2026-11-11T10:00:00Z"},
		]}
		want: {order: ["ACME-3", "ACME-4"], next: "ACME-3"}
	}
	"the open slots count the features already busy: a feature in Implementing keeps no slot from the rest": {
		in: {lane: {slots: 3, busy: 2, reserved: 1, featureBusy: 1}, ready: [
			{key: "ACME-3", sequence: 3, bug: false, priority: "none", readyAt: "2026-11-10T10:00:00Z", filedAt: "2026-11-10T10:00:00Z"},
		]}
		want: {next: "ACME-3"}
	}
	"children at their umbrella's place in filed order: before an issue filed after it, siblings by number": {
		in: {order: "filed", lane: _lane, ready: [
			{key: "ACME-3", sequence: 3, bug: false, priority: "none", readyAt: "2026-11-03T10:00:00Z", filedAt: "2026-11-03T10:00:00Z"},
			{key: "ACME-10", sequence: 10, bug: false, priority: "none", readyAt: "2026-11-20T10:00:00Z", filedAt: "2026-11-02T10:00:00Z", umbrella: 2},
			{key: "ACME-9", sequence: 9, bug: false, priority: "none", readyAt: "2026-11-21T10:00:00Z", filedAt: "2026-11-02T10:00:00Z", umbrella: 2},
		]}
		want: {order: ["ACME-9", "ACME-10", "ACME-3"], next: "ACME-9"}
	}
	"umbrellas filed at the same moment: the umbrella's number decides, not the child's": {
		in: {order: "filed", lane: _lane, ready: [
			{key: "ACME-5", sequence: 5, bug: false, priority: "none", readyAt: "2026-11-20T10:00:00Z", filedAt: "2026-11-02T10:00:00Z", umbrella: 8},
			{key: "ACME-6", sequence: 6, bug: false, priority: "none", readyAt: "2026-11-21T10:00:00Z", filedAt: "2026-11-02T10:00:00Z", umbrella: 7},
		]}
		want: {order: ["ACME-6", "ACME-5"], next: "ACME-6"}
	}
	"an umbrella is read in filed order alone": {
		in: {order: "ready", lane: _lane, ready: [
			{key: "ACME-5", sequence: 5, bug: false, priority: "none", readyAt: "2026-11-20T10:00:00Z", filedAt: "2026-11-02T10:00:00Z", umbrella: 1},
			{key: "ACME-6", sequence: 6, bug: false, priority: "none", readyAt: "2026-11-20T10:00:00Z", filedAt: "2026-11-02T10:00:00Z", umbrella: 0},
		]}
		want: {order: ["ACME-5", "ACME-6"], next: "ACME-5"}
	}
	"a lane below the usage cap starts the head": {
		in: {lane: {slots: 6, busy: 1, cap: 3}, ready: [
			{key: "ACME-3", sequence: 3, bug: false, priority: "none", readyAt: "2026-11-10T10:00:00Z", filedAt: "2026-11-10T10:00:00Z"},
		]}
		want: {next: "ACME-3"}
	}
	"a lane at the usage cap starts nothing though its slots are free": {
		in: {lane: {slots: 6, busy: 3, cap: 3}, ready: [
			{key: "ACME-3", sequence: 3, bug: false, priority: "none", readyAt: "2026-11-10T10:00:00Z", filedAt: "2026-11-10T10:00:00Z"},
		]}
		want: {next: null}
	}
	"a lane already above the usage cap starts nothing, and what runs is never stopped": {
		in: {lane: {slots: 6, busy: 4, cap: 3}, ready: [
			{key: "ACME-3", sequence: 3, bug: true, priority: "P1", readyAt: "2026-11-10T10:00:00Z", filedAt: "2026-11-10T10:00:00Z"},
		]}
		want: {next: null}
	}
	"at a cap of 0 only a P0 starts, past the cap as past the slots": {
		in: {lane: {slots: 6, busy: 0, cap: 0}, ready: [
			{key: "ACME-2", sequence: 2, bug: true, priority: "P1", readyAt: "2026-11-10T10:00:00Z", filedAt: "2026-11-10T10:00:00Z"},
			{key: "ACME-3", sequence: 3, bug: true, priority: "P0", readyAt: "2026-11-16T10:00:00Z", filedAt: "2026-11-16T10:00:00Z"},
		]}
		want: {order: ["ACME-3", "ACME-2"], next: "ACME-3"}
	}
	"at a cap of 0 the SRE lane starts nothing either": {
		in: {name: "SRE", lane: {slots: 1, busy: 0, cap: 0}, ready: [
			{key: "ACME-3", sequence: 3, bug: false, priority: "none", readyAt: "2026-11-10T10:00:00Z", filedAt: "2026-11-10T10:00:00Z"},
		]}
		want: {next: null}
	}
	"at a cap of 0 the architect lane starts nothing either": {
		in: {name: "architect", lane: {slots: 1, busy: 0, cap: 0}, ready: [
			{key: "ACME-3", sequence: 3, bug: false, priority: "none", readyAt: "2026-11-10T10:00:00Z", filedAt: "2026-11-10T10:00:00Z"},
		]}
		want: {next: null}
	}
	"a cap above 0 leaves the SRE lane its slot": {
		in: {name: "SRE", lane: {slots: 1, busy: 0, cap: 3}, ready: [
			{key: "ACME-3", sequence: 3, bug: false, priority: "none", readyAt: "2026-11-10T10:00:00Z", filedAt: "2026-11-10T10:00:00Z"},
		]}
		want: {next: "ACME-3"}
	}
	"the feature slots are within the cap, and one slot is always open to any issue": {
		in: {lane: {slots: 6, busy: 0, reserved: 3, cap: 3}, ready: [
			{key: "ACME-3", sequence: 3, bug: false, priority: "none", readyAt: "2026-11-10T10:00:00Z", filedAt: "2026-11-10T10:00:00Z"},
			{key: "ACME-4", sequence: 4, bug: false, feature: true, priority: "none", readyAt: "2026-11-11T10:00:00Z", filedAt: "2026-11-11T10:00:00Z"},
		]}
		want: {order: ["ACME-3", "ACME-4"], next: "ACME-3"}
	}
	"under a cap the free slots left are kept for features: the feature is next past an older issue that is none": {
		in: {lane: {slots: 6, busy: 2, reserved: 3, cap: 3}, ready: [
			{key: "ACME-3", sequence: 3, bug: false, priority: "none", readyAt: "2026-11-10T10:00:00Z", filedAt: "2026-11-10T10:00:00Z"},
			{key: "ACME-4", sequence: 4, bug: false, feature: true, priority: "none", readyAt: "2026-11-11T10:00:00Z", filedAt: "2026-11-11T10:00:00Z"},
		]}
		want: {order: ["ACME-3", "ACME-4"], next: "ACME-4"}
	}
	"an empty queue has no next": {
		in: {lane: _lane, ready: []}
		want: {order: [], next: null}
	}
}

// Each case answers as #Next says: a mismatch is a conflict, so the vet fails.
_queueChecks: {
	for n, c in queueCases {
		(n): {
			let got = (#Next & {in: c.in})
			next: got.next & c.want.next
			if c.want.order != _|_ {
				order: got.order & c.want.order
			}
		}
	}
}

// What the rules must refuse: an event the flow does not know, a quote too short to find, an
// owner's decision with no date, a source with both a file and an owner.
refusals: {
	unknownEvent: ((workflow.issue & {moves: nosuchevent: {}}).moves == _|_) & true
	unknownRole: ((workflow.issue & {moves: opened: nosuchrole: {}}).moves == _|_) & true
	shortQuote: ((#Rule & {says: "x", src: {file: "devflow/flow.js", quote: "too short"}}).src == _|_) & true
	unknownFile: ((#Rule & {says: "x", src: {file: "docs/nowhere.md", quote: "a quote long enough to be found"}}).src == _|_) & true
	undatedOwner: ((#Rule & {says: "x", src: {owner: "last week", says: "a decision"}}).src == _|_) & true
	bothSources: ((#Rule & {says: "x", src: {file: "devflow/flow.js", quote: "a quote long enough to be found", owner: "2026-12-04", says: "a decision"}}).src == _|_) & true
	unknownLaneState: ((workflow.lane & {states: idle: next: ["nowhere"]}).states == _|_) & true
}
