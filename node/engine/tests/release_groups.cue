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
		{args: ["--plan"], inventory: "readers: missing: [\"absent\"]", error: "unknown release reader: absent"},
		{args: ["--group", "lease"], inventory: "readers: \"^fixtures/aprende/.*\": [\"push\"]", error: "undeclared release input"},
		// A read of data the inventory guards must go through release-input, or its group keeps a stale pass.
		{args: ["--plan"], definition: "def direct [] { do { cd ../..; ^cue export ./node/engine/tests -e x --out json } }", error: "outside release-input"},
		{args: ["--plan"], definition: "def direct [] { do { cd ../..; ^cue export ./node/engine/tests/externalsecret -e x --out json } }", error: "outside release-input"},
		{args: ["--plan"], definition: "def direct [] { open --raw ($engine_dir | path join fixtures game code.cue) }", error: "outside release-input"},
		{args: ["--plan"], definition: "def direct [] { open --raw ($engine_dir | path join host.cue) }", error: "outside release-input"},
	]
	edit:            {module: "push.nu", group: "release"}
	// A module a few groups import statically is read by every group: the release's subprocesses load it.
	nested:          {from: "release.nu", module: "lib/nested.nu"}
	untrackedImport: {from: "push.nu", module: "unlisted.nu", error: "missing engine input: unlisted.nu"}
	unknown:         "future-module.nu"
	private:         "tests/release/database.nu"
	shared:          ["release_test.nu", "release_groups.cue", "release.nu", "push.nu", "fixtures/fake-kubectl", "schema/node.cue", "fixtures/001_roles.sql", "scratch.nu", "tunnel.nu", unknown]
	dependencies: [
		{path: "fixtures/game/Dockerfile.database", groups: ["tenant", "tenant-release", "push", "release", "image-release"]},
		{path: "fixtures/fake-cue", groups: ["tenant", "tenant-release", "push", "release", "image-release"]},
		{path: "host.cue", groups: ["cross-machine"]},
		{path: "tests/tenant.cue", groups: ["cluster-rollout", "cross-machine", "registry-recovery", "tenant-release"]},
		{path: "tests/externalsecret/cases.cue", groups: ["tenant", "cluster-rollout", "cross-machine", "registry-recovery", "tenant-release"]},
		{path: "tests/helpers/database.nu", groups: ["database", "database-rollout", "cross-machine"]},
		{path: "tests/helpers/namespace.nu", groups: ["database-rollout", "lease-rollout"]},
		{path: "tests/helpers/registry.nu", groups: ["cross-machine", "registry"]},
		{path: "tests/helpers/seed-lease.nu", groups: ["cross-machine", "registry", "image-release", "push"]},
	]
}
