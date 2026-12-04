package runners

// bsoneca's Mac Studio: GitHub's runner on the Mac itself, no VM and no docker, for bsoneca/pronto
// (Bonk Chess's repository). Its jobs claim the machine's stack budget (pronto's tests/slot.ts).
// Images build in Cloud Build. The `arc` Colima VM it ran first stays stopped.
setups: "bsoneca-mac": {
	cluster: host: {}
	github: {owner: "bsoneca", kind: "user"}
	// The accounts runners may run as (README, "On a Mac"): the applier's own, and cd's two (below). A runner moves by naming an account as its
	// `user`, and a `pr` account's runner is probed on every job against what this Mac keeps out of its reach.
	accounts: bruno: {role: "owner", existing: true, group: "staff"}
	// cd's release runner for Studio (PRONTO-2540; Bonk Chess follows once its kill rehearsal and analytics step run over the tunnel, PRONTO-2611): one trusted account, its uid pinned (a runner never shares an account:
	// _hostUsersOnce). It holds the SOPS age key (PRONTO_CD_AGE_KEY_FILE, a file in its own 700 home, read by the node engine for sops alone) and
	// runs only cd.yml at main (the runner's `admits`), on root's PATH. The runners that run pull requests' code (bruno's) cannot read its home;
	// bruno's own node ssh key and kubeconfig, and the key in its login Keychain, are still readable by them (PRONTO-2544, PRONTO-2556).
	accounts: "pronto-cd-1": {role: "trusted", uid: 521}
	// cd's planner (its plan, mirror and release-plan jobs): what it outputs decides which runner, environment, directory, commit and
	// command a release job gets, so it is as trusted as they are, never bruno's (no key; it reads only the folders state.sh names).
	accounts: "pronto-cd-plan": {role: "trusted", uid: 523}
	// What a trusted account's jobs may run: gh, pinned (versions.gh: added with the first trusted account's
	// runner), git and jq the system's own (/usr/bin), none of them Homebrew's, which bruno can write.
	trustedTools: ["gh", "git", "jq"]
	// The gh a trusted account's PATH holds (github.com/cli/cli v2.106.0, 2026-12-03): the release asset's sha256 is the one in the release's
	// own gh_2.106.0_checksums.txt (checked), `binary` the sha256 of bin/gh inside it (otool -L: system libraries only).
	versions: gh: "osx-arm64": {
		url:    "https://github.com/cli/cli/releases/download/v2.106.0/gh_2.106.0_macOS_arm64.zip"
		sha256: "22b2b723dfbc69b6022b1b08604ff51c0db5aa8b6774b4ced1a47b8413a995d6"
		member: "gh_2.106.0_macOS_arm64/bin/gh"
		binary: "0a46446a5eb024301670cde2fc78025e5489849809bc3597234a9a01b08e18ff"
	}
	forbiddenGroups: ["admin", "studio"]
	protectedPaths: ["/opt/homebrew/bin", "/Users/Shared/pronto/mise", "/Library/LaunchDaemons"]
	// A pr account's runner has a slot pool of its own and reads the applier's holds (pronto's
	// tests/slot.ts), and the shared mise store read-only.
	prEnv: {
		STACK_POOL:               "/tmp/pronto-stacks-{user}"
		STACK_HOLD_POOL:          "/tmp/pronto-stacks"
		STACK_HOLD_UID:           "501"
		MISE_SHARED_INSTALL_DIRS: "/Users/Shared/pronto/mise/installs"
	}
	hostRunners: "pronto-mac": repo: "pronto"
	// Two more ci runners under the same label, so PR checks run three at a time instead of queueing
	// behind one runner; tests/slot.ts still caps what their heavy steps put on the machine.
	hostRunners: "pronto-mac-2": {repo: "pronto", labels: ["pronto-mac"]}
	hostRunners: "pronto-mac-3": {repo: "pronto", labels: ["pronto-mac"]}
	// Releases only (cd.yml's release job runs on this label): a release never waits behind ci,
	// whose queue on pronto-mac can be long. Two runners, so two apps release at once; one release
	// per app at a time is cd.yml's concurrency group, not a runner count. Never plan, mirror or
	// bisect work here: a long job there held every release behind it (2026-11-07: a 1 h 40 min
	// bisect kept six cd runs queued).
	// pronto-release runs as pronto-cd-1 (PRONTO-2540) and releases Studio (a release-cron app's state lives in its runner's
	// account: cd.cue's `runner`; Bonk Chess is `held` in its cd.cue and released by bruno's session until PRONTO-2611). Only cd.yml at main, on the events that start a release, runs on it (the job-started hook, root's). It has its own slot
	// pool and reads the Mac's own (bruno's: uid 501) for holds; bruno-side readers may set STACK_HOLD_POOL to /Library/pronto-pools/pronto-cd-1 (uid 521).
	hostRunners: "pronto-release": {
		repo: "pronto", user: "pronto-cd-1"
		admits: [{workflow: ".github/workflows/cd.yml", events: ["workflow_run", "schedule", "workflow_dispatch"]}]
		env: {
			// A folder root made (owner steps: root:wheel /Library/pronto-pools, then one owned by the account), not one in sticky /tmp that bruno could pre-create.
			STACK_POOL: "/Library/pronto-pools/pronto-cd-1"
			// /usr/bin/git is an xcrun shim into whichever Xcode is selected, and /Applications is writable by the admin group bruno is in: the Command Line Tools are root's.
			DEVELOPER_DIR: "/Library/Developer/CommandLineTools"
			STACK_HOLD_POOL:        "/tmp/pronto-stacks"
			STACK_HOLD_UID:         "501"
			// The other release account's pool, which slot.ts reads to count its live releases against the budget (PRONTO-2693, PRONTO-2701): one release jobs alone
			// write, never STACK_HOLD_POOL's (bruno's /tmp/pronto-stacks, which PR jobs write too: a record there proves only its account). A folder root made
			// (root:wheel /Library/pronto-pools, then this one owned by bruno, 755, group and others unable to write); bruno's release-cron session and release jobs
			// claim in it (their STACK_POOL, set on the bruno side: nothing here writes it, and a missing pool counts as none), never bruno's PR runners. bruno's PR runners run as the same uid, though, so the pool is only as trusted as bruno: PR code could forge a live record and stall a Studio release (availability only; the age key and pronto-cd-1's files stay out of reach). The trust comes with Bonk Chess releasing from an account of its own (PRONTO-2573), whose pool then replaces this one.
			STACK_RELEASE_HOLD_POOL: "/Library/pronto-pools/bruno-release"
			STACK_RELEASE_HOLD_UID:  "501"
			PRONTO_CD_AGE_KEY_FILE: "/Users/pronto-cd-1/.config/pronto/cd-sops-age.key"
		}
	}
	// aprende's release runner: the applier's own (a LaunchAgent behind the same hook, cd.yml at main only). aprende declares no secrets, so it needs no age key and
	// runs no account's credentials; its rehearsal runs where it always did, with the node access it always had (PRONTO-2544), until it has an account of its own.
	hostRunners: "pronto-release-2": {
		repo: "pronto", labels: ["pronto-release-2"]
		admits: [{workflow: ".github/workflows/cd.yml", events: ["workflow_run", "schedule", "workflow_dispatch"]}]
	}
	// cd's jobs of seconds (cd.yml's plan, mirror and release-plan, the 10-min tick's): they never
	// queue behind ci on pronto-mac, nor behind a release on pronto-release (the user, 2026-11-07:
	// "cd must not compete with ci. They must use different queues."). One runner is enough: each
	// takes under a minute. Replaces pronto-cd, same job, a name that says what it plans.
	hostRunners: "pronto-plan": {
		repo: "pronto", user: "pronto-cd-plan"
		// `push` too: cd.yml's plan and mirror jobs run on it for a push to main.
		admits: [{workflow: ".github/workflows/cd.yml", events: ["push", "workflow_run", "schedule", "workflow_dispatch"]}]
		env: DEVELOPER_DIR: "/Library/Developer/CommandLineTools"
	}
	// The pull-request gate's runners (a gate workflow's jobs): three, so up to three gates run at
	// once and a fourth waits in GitHub's queue, the only one (queue-research-2026-11-07 s.4).
	hostRunners: "pronto-gate-1": {repo: "pronto", labels: ["pronto-gate"]}
	hostRunners: "pronto-gate-2": {repo: "pronto", labels: ["pronto-gate"]}
	hostRunners: "pronto-gate-3": {repo: "pronto", labels: ["pronto-gate"]}
	// Light jobs only (ci.yml's `changed` and its `ci` summary): they take seconds and claim no
	// slot, so a pull request's ci starts at once instead of queueing behind checks that hold the
	// pronto-mac runners while they wait in tests/slot.ts (2026-11-06: a PR's `changed` waited up to
	// 7 h, and ci took a median 6.3 h end to end).
	hostRunners: "ci-light-1": {repo: "pronto", labels: ["ci-light"]}
	hostRunners: "ci-light-2": {repo: "pronto", labels: ["ci-light"]}
	hostRunners: "ci-light-3": {repo: "pronto", labels: ["ci-light"]}
	// Bulk jobs (pronto's ci.yml heavy checks, PR #804), apart from pronto-mac so light and release
	// work never queues behind them. Three: six let a change to a file every app copies start ten
	// checks at once (20 to 29 min queue, 2026-11-07), two left a full fan-out (a change to ci.yml) at
	// 15 checks on 2 runners; gates have pronto-gate now.
	hostRunners: "pronto-bulk-1": {repo: "pronto", labels: ["pronto-bulk"]}
	hostRunners: "pronto-bulk-2": {repo: "pronto", labels: ["pronto-bulk"]}
	hostRunners: "pronto-bulk-3": {repo: "pronto", labels: ["pronto-bulk"]}
}

// bsoneca/studio-apps, the apps Studio's owner makes (pronto's apps/studio): GitHub registers a
// personal account's runners per repository, so it has runners of its own on the same Mac, under one
// label for all its jobs (its ci.yml and automerge.yml: runs-on [self-hosted, macOS, studio-apps]).
// Two, so a pull request's light jobs never wait behind a check; a check's heavy steps claim the
// machine's budget through the app's tests/slot.ts like pronto's. A setup of its own, so applying it
// registers these alone.
setups: "bsoneca-mac-studio-apps": {
	cluster: host: {}
	github: {owner: "bsoneca", kind: "user"}
	hostRunners: "studio-apps-1": {repo: "studio-apps", labels: ["studio-apps"]}
	hostRunners: "studio-apps-2": {repo: "studio-apps", labels: ["studio-apps"]}
}
