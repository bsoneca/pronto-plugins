package unit

_sample: {executes: {suite: "sample", steps: [{call: "sample.check", expect: true}]}}

_early: {run: 2, attempt: 5, hash: "first"}
_later: {run: 3, attempt: 1, blocked: false}
_retry: {run: 3, attempt: 2, hash: "retry"}
_blocked: {run: 1, attempt: 1, blocked: true}
_completeVerdict: {at: 10, hash: "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef", names: {read: [], dir: [], stat: [], tree: [], env: []}}
_partialVerdict: {at: 10, hash: _completeVerdict.hash, names: {read: [], dir: [], stat: [], tree: []}}

cases: {
	"publishers merge out of order without reviving a discarded or quarantined green": {suite: "harness", steps: [
		{call: "harness.shadowMerge", args: [null, _early], expect: _early},
		{call: "harness.shadowMerge", args: [_early, _later], expect: _later},
		{call: "harness.shadowMerge", args: [_later, _early], expect: _later},
		{call: "harness.shadowMerge", args: [_later, _retry], expect: _retry},
		{call: "harness.shadowMerge", args: [_retry, _later], expect: _retry},
		{call: "harness.shadowMerge", args: [_blocked, _retry], expect: _blocked},
		{call: "harness.shadowMerge", args: [_retry, _blocked], expect: _blocked},
	]}
	"only fresh final verdicts go to the publisher": {suite: "harness", steps: [
		{call: "harness.shadowVerdict", args: [_completeVerdict], expect: _completeVerdict},
		{call: "harness.shadowVerdict", args: [_partialVerdict], expect: null},
		{call: "harness.shadowVerdict", args: [_blocked & {at: 10}], expect: null},
		{call: "harness.shadowVerdict", args: [{token: "lease", until: 12}], expect: null},
		{call: "harness.shadowVerdict", args: [{at: 10, hash: "invalid"}], expect: null},
		{call: "harness.shadowVerdict", args: [{at: 10, blocked: true, extra: "private"}], expect: {at: 10, blocked: true}},
	]}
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
	"a green hit without observations is discarded, a stable disagreement is quarantined": {suite: "harness", steps: [
		{call: "harness.shadowClaims", args: [[
			{owner: "a"}, {owner: "a", green: true}, {owner: "b"}, {owner: "b", green: true, missing: true},
			{owner: "c"}, {owner: "c", green: true}, {owner: "d"}, {owner: "d", green: true, change: "new", observed: "new"},
			{owner: "e"}, {owner: "f", age: true},
		]], expect: ["miss", "publish", "hit", "discard", "miss", "publish", "hit", "quarantine", "quarantined", "miss"]},
	]}
	"commands, sensitive environment and open inputs stay local": {suite: "harness", steps: [
		{call: "harness.shadowPrivate", args: [["private command"], {}], expect: null},
		{call: "harness.shadowPrivate", args: [[], {TOKEN: "private digest"}], expect: null},
		{call: "harness.shadowPrivate", args: [[], {}, "remote"], expect: null},
	]}
}
