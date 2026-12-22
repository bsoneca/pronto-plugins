// The unit cases as data, run by tests/unit.ts under the `test` verb: each a list of steps on one
// running value, as the online scenarios are steps on a page (tests/scenarios/schema.cue). A
// step calls a function of the app's modules or of probes.js, reads a field of the value, or
// checks it; a case passes when every check does. Strings "$" (the value now) and "$name" (one a
// step kept, "$name.path" a field of it) stand for values in a call's arguments, at any depth.
package unit

import "struct"

// Which `test` check runs the case (program.cue): the app names its suites in suites.cue.
#Suite: string

cases: [string]: #Case

// How many processes a suite's cases run over at once (tests/unit.ts), when not one: only for a
// suite whose cases share nothing outside their own process.
jobs: [#Suite]: int & >=1

#Case: {
	suite: #Suite
	steps: [#Step, ...#Step] & [...struct.MinFields(1)]
	// The pronto-flags flags (the app's flags_spec.cue) the case exercises: a flip of one runs its cases.
	flags?: [...string]
}

// A dotted path into the value: "state.white_ms", "0.san", "length".
#Path: string | int

#Step: {
	// Checks on the value after the step's own action, any of them.
	expect?: _
	near?: {value: number, within: number | *0.05}
	// Only what it names: an object's fields named, a list's elements one by one, the rest exactly.
	holds?: _
	// The value, as text, matching a regular expression.
	matches?: string
	// Why, when the check is not plain from the case's name.
	why?: string
	_act
}

// The acts, as a hidden value that `#Step` embeds and `#Act` names for readers: language v0.18
// refuses the fields a definition declares beside an embedded definition, so the embedded part is a
// regular value. A step holds at most one act; with none it checks the value as it is, and an empty
// step is refused. Each act is declared only where no earlier one is present, so a second is an
// undeclared field: no disjunction may hold a step's payload, as cue evaluates the whole payload
// against every arm (the nine-way one peaked at 11 GB). Two guards keep what it refused: `steps`
// holds non-empty structs, and a `map` is a non-empty struct. Their scalar half matters on cue 0.16
// only (0.18 refuses `"a"` without them); the empty forms need them on both. cue 0.16.1 panics on a
// `map` that is a disjunction with a failing arm, so it is written without one.
#Act: _act
_act: {
	call?: string // ns.fn of the registry (tests/unit.ts), awaited; or throwing, its message matching
	if call != _|_ {args?: [...], throws?: string}
	if call == _|_ {
		get?: #Path // a field of the value
		if get == _|_ {
			pick?: [...#Path] // fields of the value, as a list
			if pick == _|_ {
				filter?: #Path // the elements of the value whose field is set
				if filter == _|_ {
					map?: struct.MinFields(1) & #Act // each element of the value through the act, "$" being the element
					if map == _|_ {
						keep?: string // the value kept under a name, "$name" after
						if keep == _|_ {
							use?: string // a kept value made the value
							if use == _|_ {
								sessions?: #Sessions // real Postgres sessions that overlap (tests/unit.ts); the value is what they did
								if sessions == _|_ {value?: _} // a literal made the value
							}
						}
					}
				}
			}
		}
	}
}

// Real Postgres sessions with overlap, on a cluster of their own that the step starts and removes. `setup` is the
// app's SQL (files from the app's folder, then `sql`); each step sends `sql` on the named session, which stays open
// until the run ends. `until` is what the step expects: "done" (the statement answers, and the session was not seen
// waiting for another session of the case), "blocked" (pg_blocking_pids names one: `blockedBy` says who; the statement
// stays pending, and later steps may release it) or "settled" (every statement sent so far has answered, whatever they
// waited for: a deadlock). A step that sees the other fails the case, unless `halts: true`, which keeps the value. The value is {steps: [{as, state, blockedBy,
// out, errors}], errors: {sqlstate: [sessions]}, read, halted}: `out` the statement's rows, `errors` its SQLSTATEs,
// `read` the rows of the query run after everything answered, `halted` null or {step, as, wanted, got}.
#Sessions: {
	setup?: {files?: [...string], sql?: string}
	steps: [#Move, ...#Move]
	read?: string
	// A step that sees the other than it expects fails the case, unless the case says it expects that: `halted` then says which.
	halts?: true
	// One deadline, in ms, for the whole run: a session still waiting at it fails the case.
	timeout?: int & >0
}

#Move: {
	as: =~"^[a-z][a-z0-9_]*$"
	sql: string
	until: *"done" | "blocked" | "settled"
}
