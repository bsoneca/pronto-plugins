package tests

// Exercise both CLI modes against a disposable engine copy. A bad plan must
// fail before CI can mistake an empty run for a successful group.
releaseGroups: {
	refused: [
		{args: ["--group", "absent"], error: "unknown release group"},
		{args: ["--group", "empty"], inventory: "groups: empty: cases: []", error: "groups.empty.cases"},
		{args: ["--plan"], definition: "def test_unowned [] {}", error: "missing [test_unowned]"},
		{args: ["--plan"], inventory: "groups: twice: cases: [groups.lease.cases[0]]", error: "release coverage: duplicate"},
		{args: ["--plan"], inventory: "groups: extra: cases: [\"test_unknown\"]", error: "unknown [test_unknown]"},
	]
	edit:            {module: "push.nu", group: "release"}
	untrackedImport: {from: "push.nu", module: "unlisted.nu", error: "missing engine input: unlisted.nu"}
	unknown:         "future-module.nu"
	shared:          ["release_test.nu", "release_groups.cue", "fixtures/fake-kubectl", "runtime.nu", "nslease.nu", unknown]
}
