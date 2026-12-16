package unit

_sample: {executes: {suite: "sample", steps: [{call: "sample.check", expect: true}]}}

cases: {
	"a hit executes in a fresh checkout, under UNIT_ALL and over a warm local green": {suite: "harness", steps: [
		{call: "harness.shadowRuns", args: [[
			{copy: "a"}, {copy: "b", reader: true, all: true}, {copy: "b"},
			{copy: "b", reader: true, scope: "other"}, {copy: "b", reader: true, lock: "new"},
			{copy: "b", reader: true, zone: "Asia/Tokyo"}, {copy: "b", reader: true, input: "change"},
			{copy: "b", fail: true, all: true}, {copy: "a"},
		], _sample], expect: {results: [
			["miss", "pass", "publish", 0, true], ["hit", "pass", "verified", 0, true], ["hit", "pass", "publish", 0, true],
			["miss", "pass", "readonly", 0, true], ["miss", "pass", "readonly", 0, true],
			["miss", "pass", "readonly", 0, true], ["miss", "pass", "readonly", 0, true],
			["hit", "fail", "quarantine", 1, true], ["quarantined", "pass", "quarantined", 0, true],
		], leaked: false}},
	]}
	"a contending writer cannot claim or finish another owner's lease, even after takeover": {suite: "harness", steps: [
		{call: "harness.shadowClaims", args: [[
			{owner: "a"}, {owner: "b"}, {owner: "b", expire: true}, {owner: "a", green: true},
			{owner: "b", green: true}, {owner: "c"}, {owner: "c", expire: true, green: true}, {owner: "d"},
		]], expect: ["miss", "busy", "miss", "fenced", "publish", "hit", "fenced", "miss"]},
	]}
	"failed, unstable and expired greens never predict hits; readers cannot poison a writer": {suite: "harness", steps: [
		{call: "harness.shadowClaims", args: [[
			{owner: "a"}, {owner: "a", green: false}, {owner: "b"}, {owner: "b", green: true, change: "moved"},
			{owner: "c"}, {owner: "c", green: true}, {owner: "d", readonly: true}, {owner: "d", green: false},
			{owner: "e", readonly: true}, {owner: "f", age: true},
		]], expect: ["miss", "discard", "miss", "discard", "miss", "publish", "hit", "disagree", "hit", "miss"]},
	]}
	"commands, sensitive environment and open inputs stay local": {suite: "harness", steps: [
		{call: "harness.shadowPrivate", args: [["private command"], {}], expect: null},
		{call: "harness.shadowPrivate", args: [[], {TOKEN: "private digest"}], expect: null},
		{call: "harness.shadowPrivate", args: [[], {}, "remote"], expect: null},
	]}
}
