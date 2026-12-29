package runners

import "strings"

// bsoneca's Mac Studio: GitHub's runner on the Mac itself, no VM and no docker, for bsoneca/pronto
// (Bonk Chess's repository). Its jobs claim the machine's stack budget (pronto's tests/slot.ts).
// Images build in Cloud Build. The `arc` Colima VM it ran first stays stopped.
setups: "bsoneca-mac": {
	cluster: host: {}
	github: {owner: "bsoneca", kind: "user"}
	// The accounts runners may run as (README, "On a Mac"): the applier's own, and cd's two (below). A runner moves by naming an account as its
	// `user`, and a `pr` account's runner is probed on every job against what this Mac keeps out of its reach.
	accounts: bruno: {role: "owner", existing: true, group: "staff"}
	// cd's release runners (PRONTO-2540, PRONTO-2544): one trusted account per release runner, its uid pinned (a runner never shares an account:
	// _hostUsersOnce). Each holds a SOPS age key (PRONTO_CD_AGE_KEY_FILE, a file in its own 700 home, read by the node engine for sops alone) and
	// runs only cd.yml at main (the runner's `admits`), on root's PATH. pronto-cd-1 releases Bonk Chess, pronto-cd-2 Studio and aprende. The runners
	// that run pull requests' code (bruno's) cannot read their homes; bruno's own node ssh key and kubeconfig stay readable by them until PRONTO-2611.
	accounts: "pronto-cd-1": {role: "trusted", uid: 521}
	accounts: "pronto-cd-2": {role: "trusted", uid: 522}
	// cd's planner (its plan, mirror and release-plan jobs): what it outputs decides which runner, environment, directory, commit and
	// command a release job gets, so it is as trusted as they are, never bruno's (no key; it reads only the folders state.sh names).
	accounts: "pronto-cd-plan": {role: "trusted", uid: 523}
	// What a trusted account's jobs may run: gh, pinned (versions.gh: added with the first trusted account's
	// runner), git and jq the system's own (/usr/bin), none of them Homebrew's, which bruno can write.
	trustedTools: ["gh", "git", "jq"]
	// The gh a trusted account's PATH holds (github.com/cli/cli v2.106.0): the release asset's sha256 is the one in the release's
	// own gh_2.106.0_checksums.txt (checked), `binary` the sha256 of bin/gh inside it (otool -L: system libraries only).
	versions: gh: "osx-arm64": {
		url:    "https://github.com/cli/cli/releases/download/v2.106.0/gh_2.106.0_macOS_arm64.zip"
		sha256: "22b2b723dfbc69b6022b1b08604ff51c0db5aa8b6774b4ced1a47b8413a995d6"
		member: "gh_2.106.0_macOS_arm64/bin/gh"
		binary: "0a46446a5eb024301670cde2fc78025e5489849809bc3597234a9a01b08e18ff"
	}
	forbiddenGroups: ["admin", "studio"]
	// What the owner listens on that a `pr` account's job must not reach (PRONTO-1093): Ollama, adb and the IAP tunnel. Its hook refuses a job while one answers; the packet filter
	// (host.cue's `pf`, the rules per `pr` account) is what keeps the rest of loopback out. No `pr` account is named here yet, so neither is written until the first is.
	probePorts: [11434, 5037, 2222]
	protectedPaths: ["/opt/homebrew/bin", "/Users/Shared/pronto/mise", "/Library/LaunchDaemons"]
	// A pr account's runner has a slot pool of its own and reads the applier's holds (pronto's
	// tests/slot.ts), and the shared mise store read-only.
	prEnv: {
		STACK_POOL:               "/tmp/pronto-stacks-{user}"
		// Holds are read from every pool of this list (`path:uid`, comma-separated): the applier's own and the two release accounts', each a folder root made.
		STACK_HOLD_POOLS:         "/tmp/pronto-stacks:501,/Library/pronto-pools/pronto-cd-1:521,/Library/pronto-pools/pronto-cd-2:522"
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
	// bisect work here: a long job there held every release behind it (a long
	// bisect kept several cd runs queued).
	// pronto-release runs as pronto-cd-1 (PRONTO-2544) and releases Bonk Chess; pronto-release-2 runs as pronto-cd-2 and releases Studio and aprende (a release-cron app's
	// state lives in its runner's account: cd.cue's `runner`). One release per app at a time is cd.yml's concurrency group, not a runner count. Only cd.yml at main, on the
	// events that start a release, runs on either (the job-started hook, root's). Each has a slot pool of its own and reads the others' (`path:uid`, comma-separated): bruno's
	// (/tmp/pronto-stacks, uid 501: its gates, whose claims wait for a release and which a release counts, capped, against the budget) and the other release account's.
	// STACK_HOLD_POOLS is what its ordinary claims wait on and STACK_RELEASE_HOLD_POOLS what a release counts; a pool bruno's runners write is only as trusted as bruno, who also runs
	// PR code (a forged record could stall a release: availability, never a key). A pool root made is read the same way: the uid owning it is the account that may write it.
	hostRunners: "pronto-release": {
		repo: "pronto", user: "pronto-cd-1"
		admits: [{workflow: ".github/workflows/cd.yml", events: ["workflow_run", "schedule", "workflow_dispatch"]}]
		env: {
			// A folder root made (owner steps: root:wheel /Library/pronto-pools, then one owned by the account), not one in sticky /tmp that bruno could pre-create.
			STACK_POOL: "/Library/pronto-pools/pronto-cd-1"
			// /usr/bin/git is an xcrun shim into whichever Xcode is selected, and /Applications is writable by the admin group bruno is in: the Command Line Tools are root's.
			DEVELOPER_DIR:            "/Library/Developer/CommandLineTools"
			STACK_HOLD_POOLS:         "/tmp/pronto-stacks:501,/Library/pronto-pools/pronto-cd-2:522"
			STACK_RELEASE_HOLD_POOLS: "/tmp/pronto-stacks:501,/Library/pronto-pools/pronto-cd-2:522"
			PRONTO_CD_AGE_KEY_FILE:   "/Users/pronto-cd-1/.config/pronto/cd-sops-age.key"
		}
	}
	hostRunners: "pronto-release-2": {
		repo: "pronto", user: "pronto-cd-2", labels: ["pronto-release-2"]
		admits: [{workflow: ".github/workflows/cd.yml", events: ["workflow_run", "schedule", "workflow_dispatch"]}]
		env: {
			STACK_POOL:               "/Library/pronto-pools/pronto-cd-2"
			DEVELOPER_DIR:            "/Library/Developer/CommandLineTools"
			STACK_HOLD_POOLS:         "/tmp/pronto-stacks:501,/Library/pronto-pools/pronto-cd-1:521"
			STACK_RELEASE_HOLD_POOLS: "/tmp/pronto-stacks:501,/Library/pronto-pools/pronto-cd-1:521"
			PRONTO_CD_AGE_KEY_FILE:   "/Users/pronto-cd-2/.config/pronto/cd-sops-age.key"
		}
	}
	// A second instance of pronto-release-2 under the same account and label (PRONTO-2544): Studio's release takes hours and aprende must not queue behind it. cd.yml's concurrency
	// group is per app, so each app still releases one at a time; both instances' jobs run as pronto-cd-2, whose state is per app (an app's release-cron folder, a pool shared by claims).
	hostRunners: "pronto-release-2b": {
		repo: "pronto", user: "pronto-cd-2", labels: ["pronto-release-2"], sharesAccount: true
		admits: [{workflow: ".github/workflows/cd.yml", events: ["workflow_run", "schedule", "workflow_dispatch"]}]
		env: {
			STACK_POOL:               "/Library/pronto-pools/pronto-cd-2"
			DEVELOPER_DIR:            "/Library/Developer/CommandLineTools"
			STACK_HOLD_POOLS:         "/tmp/pronto-stacks:501,/Library/pronto-pools/pronto-cd-1:521"
			STACK_RELEASE_HOLD_POOLS: "/tmp/pronto-stacks:501,/Library/pronto-pools/pronto-cd-1:521"
			PRONTO_CD_AGE_KEY_FILE:   "/Users/pronto-cd-2/.config/pronto/cd-sops-age.key"
		}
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
	// pronto-mac runners while they wait in tests/slot.ts (a PR's `changed` waited for
	// hours, and ci took hours end to end).
	hostRunners: "ci-light-1": {repo: "pronto", labels: ["ci-light"]}
	hostRunners: "ci-light-2": {repo: "pronto", labels: ["ci-light"]}
	hostRunners: "ci-light-3": {repo: "pronto", labels: ["ci-light"]}
	// Bulk jobs (pronto's ci.yml heavy checks, PR #804), apart from pronto-mac so light and release
	// work never queues behind them. Three: six let a change to a file every app copies start ten
	// checks at once (a long queue), two left a full fan-out (a change to ci.yml) at
	// 15 checks on 2 runners; gates have pronto-gate now.
	hostRunners: "pronto-bulk-1": {repo: "pronto", labels: ["pronto-bulk"]}
	hostRunners: "pronto-bulk-2": {repo: "pronto", labels: ["pronto-bulk"]}
	hostRunners: "pronto-bulk-3": {repo: "pronto", labels: ["pronto-bulk"]}
}

// bsoneca's Ubuntu 24.04 machine (x64), for bsoneca/pronto's cd.yml release-plan and release jobs from main and
// nothing else (README, "On Linux"): it holds production credentials. All its runners are one account's,
// pronto-cd, which has no sudo of its own; every release runner after the plan runner says so (sharesAccount). Its slot pool (pronto's tests/slot.ts) is in
// pronto-cd's own home, one for every runner: slot.ts's default, /tmp/pronto-stacks, belongs to whoever makes it first, and a hand-started
// `slot.ts launch` did, so slot.ts refused pronto-cd's claim in cd's production-scenarios step (PRONTO-4339). That step (pronto's
// .github/cd/node.sh) runs under `env -i`, which does not pass STACK_POOL on: its claim is in slot.ts's default pool until it does (a follow-up).
//
// cd.yml's release job runs on one label for every app in the repo variable CD_LINUX_APPS, and holds one release per app at a time (its
// concurrency group), so the apps release in parallel only if the label has a runner for each of them: one release runner per app below
// (PRONTO-4379). Adding an app to CD_LINUX_APPS means adding it to _releaseApps first. The runners are instances of one account's runner, so
// what two apps' releases keep apart is the app's own: its folder under ~/.cache/pronto/release-cron and ~/pronto-release-cron, its
// checkout in the runner's own work folder; what they share is the slot pool, which is for sharing, and the toolchains.
setups: "bsoneca-lenovo": {
	cluster: host: {os: "linux", arch: "x64"}
	github: {owner: "bsoneca", kind: "user"}
	// Lingering: cabana's and devmetrics' builds use the account's rootless podman (cd's builder.sh), whose socket is in its user manager.
	accounts: "pronto-cd": {role: "trusted", linger: true}

	// The apps cd.yml may release from this machine (CD_LINUX_APPS), one release runner each.
	_releaseApps: ["brawl-chess", "studio", "aprende", "cabana", "devmetrics"]
	// The apps whose release-cron runs keep a checkout of their own (release-cron's `wt`) beside the job's.
	_releaseCronApps: ["brawl-chess", "studio"]
	_account: "/home/pronto-cd"
	// Where each runner's folder is (the schema's default `hookRoot` on Linux).
	_runners: "/opt/pronto-runners"
	// What every runner of the machine shares, the plan runner's too, since one slot pool is one budget (PRONTO-4353: the settings its release unit once had as hand-made drop-ins).
	_slots: {
		STACK_POOL: "\(_account)/.cache/pronto/stacks-pool"
		// The machine's budget for heavy steps (tests/slot.ts), admitted by measured load, so a ceiling and not a commitment. Twelve, the machine's threads: with six, five runners
		// would only move the queue from GitHub's to slot.ts's. The release lane stays at one rehearsal's weight, so a rehearsal never starves the node apps' steps (the pool
		// for everything else is the budget less the lane). The ports start above Linux's ephemeral range (PRONTO-3844).
		STACK_BUDGET:       "12"
		STACK_RELEASE_LANE: "6"
		STACK_PORT_BASE:    "61000"
		STACK_SLOTS:        "45"
		// bruno's own pool (uid 1000), whose holds a release counts.
		STACK_HOLD_POOL: "/tmp/pronto-stacks"
		STACK_HOLD_UID:  "1000"
	}

	hostRunners: "pronto-cd-linux-plan": {
		repo: "pronto"
		user: "pronto-cd"
		env: _slots
		admits: [{workflow: ".github/workflows/cd.yml", events: ["workflow_run", "schedule", "workflow_dispatch"], jobs: ["release-plan"]}]
	}
	for i, _ in _releaseApps {
		let name = [if i == 0 {"pronto-cd-linux-release"}, "pronto-cd-linux-release-\(i+1)"][0]
		hostRunners: (name): {
			repo:          "pronto"
			user:          "pronto-cd"
			sharesAccount: true
			// One label for the pool: runs-on [self-hosted, Linux, X64, pronto-cd-linux-release] takes whichever is idle.
			labels: ["pronto-cd-linux-release"]
			admits: [{workflow: ".github/workflows/cd.yml", events: ["workflow_run", "schedule", "workflow_dispatch"], jobs: ["release"]}]
			env: _slots & {
				PRONTO_CD_AGE_KEY_FILE:   "\(_account)/.config/pronto-cd/age.key"
				PLAYWRIGHT_BROWSERS_PATH: "\(_account)/.cache/pronto-vulkan/1.65.1"
				MISE_DISABLE_BACKENDS:    "asdf"
				MISE_DISABLE_TOOLS:       "github:bsoneca/pronto-csharp"
				// mise runs a config only from a trusted path: the app's folder in this runner's own checkout and, for a release-cron app, in release-cron's.
				MISE_TRUSTED_CONFIG_PATHS: strings.Join([
					for a in _releaseApps {"\(_runners)/\(name)/runner/_work/pronto/pronto/apps/\(a)"},
					for a in _releaseCronApps {"\(_account)/pronto-release-cron/\(a)/wt/apps/\(a)"},
				], ":")
			}
			// The trusted PATH is /usr/bin:/bin, root's: deno and mise are the account's, shown there (/usr/bin/deno and /usr/bin/mise are empty files root made).
			bindReadOnly: [
				"\(_account)/.local/share/mise/installs/github-denoland-deno/2.9.7/deno:/usr/bin/deno",
				"\(_account)/.cache/sayt/mise-v2026.12.0/mise:/usr/bin/mise",
			]
		}
	}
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
