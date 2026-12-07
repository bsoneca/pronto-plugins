// Phase 1 spike checks and pass/reject thresholds (docs/designs/software-factory.md, "The spike").
// Written once here and emitted to factory/spike/checks.json (`cue export ./factory/spike -e checks --out json > factory/spike/checks.json`;
// the `factory` unit suite holds the committed file equal to this one).
package spike

#PositiveNum: number & >0
#PositiveInt: int & >0

#RatioCheck: {
	name:        string
	label:       string
	kind:        "ratio"
	runs:        #PositiveInt
	passMax:     #PositiveNum
	rejectAbove: #PositiveNum
	_ordered:    (rejectAbove > passMax) & true
}

#MatchesCheck: {
	name:        string
	label:       string
	kind:        "matches"
	runs:        #PositiveInt
	passMin:     #PositiveInt
	rejectBelow: #PositiveInt
	_ordered:    (passMin <= runs && rejectBelow <= passMin) & true
}

#MemoryCheck: {
	name:         string
	label:        string
	kind:         "memory"
	runs:         #PositiveInt
	passRatioMax: #PositiveNum
	maxGiB:       #PositiveNum
}

#SoakCheck: {
	name:          string
	label:         string
	kind:          "soak"
	hours:         #PositiveNum
	maxHangs:      int & >=0
	rejectsColima: true
}

#PrivilegesCheck: {
	name:                string
	label:               string
	kind:                "privileges"
	runs:                #PositiveInt
	requireNoPrivileges: true
}

#NetworkCheck: {
	name:         string
	label:        string
	kind:         "network"
	runs:         #PositiveInt
	targets:      [string, ...string]
	mustBlockAll: true
}

#Check: #RatioCheck | #MatchesCheck | #MemoryCheck | #SoakCheck | #PrivilegesCheck | #NetworkCheck

checks: [#Check, ...#Check] & [
	{
		name:        "unit-and-lint"
		label:       "pronto-plugins tests; Bonk Chess generate, lint, unit"
		kind:        "ratio"
		runs:        10
		passMax:     1.5
		rejectAbove: 2.5
	},
	{
		name:        "integrate-local"
		label:       "One integrate@local scenario (Postgres, browser)"
		kind:        "ratio"
		runs:        10
		passMax:     2.0
		rejectAbove: 3.0
	},
	{
		name:        "same-results"
		label:       "Same results as runc"
		kind:        "matches"
		runs:        10
		passMin:     10
		rejectBelow: 10
	},
	{
		name:         "peak-memory"
		label:        "Peak memory"
		kind:         "memory"
		runs:         10
		passRatioMax: 1.25
		maxGiB:       8
	},
	{
		name:          "soak-72h"
		label:         "The VM stays up under load for 72 h"
		kind:          "soak"
		hours:         72
		maxHangs:      0
		rejectsColima: true
	},
	{
		name:                "privileges"
		label:               "Privileges"
		kind:                "privileges"
		runs:                1
		requireNoPrivileges: true
	},
	{
		name:  "network-isolation"
		label: "Reaching the Mac, private addresses, metadata, outside DNS"
		kind:  "network"
		runs:  1
		targets: [
			"host-mac",
			"private-rfc1918",
			"metadata-169-254-169-254",
			"outside-dns",
		]
		mustBlockAll: true
	},
]
