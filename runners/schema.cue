// What a runners setup (README.md) is, written as data: where the cluster is, whose GitHub jobs it
// takes, its runner scale sets, the BuildKit they share and the secret they register with (named,
// never its values); or, on a `host` setup, GitHub's runner itself on this machine, each runner a
// launchd agent on macOS or a systemd unit on Linux. A setup is one field of `setups` (setups.cue); host.cue renders it into what
// runners.ts applies.
package runners

import (
	"list"
	"strings"
)

setups: [Name=string]: #Setup & {name: Name}

#Setup: {
	name!: =~"^[a-z0-9]([a-z0-9-]*[a-z0-9])?$"

	// The cluster the controller, BuildKit and the runners run in: a Colima k3s VM this machine
	// starts, or a cluster a kubeconfig context already reaches (a remote k3s, a cloud one). Or
	// `host`: no cluster, the runners are this Mac's own processes (hostRunners).
	cluster: #Colima | #Context | #Host

	github: {
		owner!: =~"^[A-Za-z0-9-]+$"
		// A user account's runners belong to one repository each, so each of its scale sets names
		// one; an organization's may serve all its repositories.
		kind: *"user" | "org"
	}

	// The Kubernetes secret, in the runners' namespace, the scale sets register with. Created by a
	// person (runners.ts prints how), never written here: a fine-grained token (`pat`, key
	// github_token) or a GitHub App's id, installation and key (`app`).
	secret: {
		name: *"gha-token" | #DNS
		kind: *"pat" | "app"
	}

	// What a workflow writes in runs-on, to each scale set's settings. Each job gets a fresh pod.
	scaleSets: [Name=#DNS]: {
		// The repository, owner's name only; an organization's scale set without one serves them all.
		if github.kind == "user" {repo!: string}
		repo?: =~"^[A-Za-z0-9_.-]+$"
		// Runner pods kept idle, and at most running at once.
		min: *0 | (int & >=0)
		max: *3 | (int & >=min & >=1)
		// The nodes the runners run on (kubernetes.io/arch): a Mac's VM is arm64.
		arch: *"arm64" | "amd64"
	}

	// The macOS accounts a host setup's runners run as, by login: `pr` accounts run pull requests'
	// code (probed on every job, host.cue), `trusted` ones the workflows `admits` names. Each is
	// created hidden, with no password, a group of its own and a home of mode 700. An `owner` account
	// is one already on the machine (the applier's own): it can write its home and its LaunchAgents, so it
	// is trusted with nothing and no runner runs as it. The setup only names it, so that a `pr` account's
	// probe keeps that account's home out of reach.
	accounts: [Login=#Login]: {
		role!: "pr" | "trusted" | "owner"
		home:  *"\({macos: "/Users", linux: "/home"}[_os])/\(Login)" | #Path
		// Its primary group: one of its own, created with it, so what the group may read no other account
		// can; an owner account keeps the group it has.
		group:    *Login | #Login
		existing: *false | bool
		// Pins its uid (and gid, which is the same number), for what must name it before the account exists: another
		// account's pool uid in STACK_HOLD_POOLS. Unpinned, `apply` takes the first free one from 510.
		uid?: int & >=510 & <1000
		// A `pr` account's own loopback ports (PRONTO-1093): `portSlots` slots of 100 ports from `portBase`, its stacks' (pronto's tests/slot.ts, STACK_PORT_BASE and STACK_SLOTS, which the
		// account's daemon gets from these two). The packet filter (host.cue's `pf`) lets the account connect to loopback only inside them, so what the applier listens on is out of its
		// reach. Unpinned, the base is 41000 plus 1000 for the account's place among the setup's `pr` accounts by login: a base is pinned (portBase) before an account is added that sorts ahead of it.
		// 41000 and up, because the applier's own slots are 33000 x 80 (to 40999), and up to 48000, so the 1000 ports end below the host's ephemeral ports (49152).
		if role == "pr" {
			portBase: #PortBase & (*(41000 + 1000*[for i, l in _prLogins if l == Login {i}][0]) | int)
			portSlots: *10 | (int & >=1 & <=10)
			// The first of the four ports its hook's listeners try outside its range, whose own connection must not reach them: 49000 and up by 4 per base, above every range (to 48999) and below the host's
			// ephemeral ports (49152), an account's own window, so the hooks of different accounts do not compete for one.
			outsidePort: 49000 + 4*div(portBase-41000, 1000)
		}
		if role != "pr" {
			portBase?:    _|_
			portSlots?:   _|_
			outsidePort?: _|_
		}

		// Linux: the account keeps a systemd user manager with no login (loginctl enable-linger), which what its jobs run in the user's session needs, such as rootless podman's socket
		// (/run/user/<uid>/podman/podman.sock). Every step that stops the account turns it off (the quiesce), so the apply turns it on again with the account's daemons.
		linger?: bool
		if role == "owner" {existing: true}
		if existing {role: "owner"}
		if !existing {group: Login}
	}
	// What a `pr` runner's probe hook refuses: groups its account must not be in, paths it must
	// not be able to write (what other accounts execute), and what a token's name looks like
	// (shell patterns) among its environment.
	// (The hooks' own folder is always protected too.) What is the setup's own, such as a group or a
	// shared tool store, is written in the setup.
	forbiddenGroups: *["admin"] | [...#Login]
	protectedPaths:  *["/opt/homebrew/bin", "/Library/LaunchDaemons"] | [...#Path]
	// The `pr` accounts by login, which their default port base is ranked by; and their bases, none shared.
	_prLogins: list.SortStrings([for l, a in accounts if a.role == "pr" {l}])
	_portBasesOnce: true & list.UniqueItems([for _, a in accounts if a.role == "pr" {a.portBase}])
	// The loopback ports a `pr` runner's hook also probes, which must refuse a connection (PRONTO-1093): what the applier listens on that a pull request's code must not reach (Ollama, adb, the
	// tunnel). The hook proves the filter itself with listeners of its own (host.cue): one on the account's `outsidePort`, which its own connection must not reach, and one at the end of
	// the account's range, which it must (the last port of the last slot: slot.ts gives a stack at most 100 ports from its slot's first, the door first, and an app's file may not name more).
	probePorts: *[11434, 5037] | [#Port, ...#Port]
	// The packet filter anchor that holds the `pr` accounts' rules (host.cue's `pf`) and the file it loads from. macOS's /etc/pf.conf evaluates only `anchor "com.apple/*"`, so an
	// anchor of another name would load and never match; the file's name is ours.
	pf: {
		anchor: *"com.apple/250.pronto-runners" | =~"^com\\.apple/[A-Za-z0-9._-]+$"
		file:   *"/etc/pf.anchors/com.bsoneca.pronto-runners" | #Path
		label:  *"com.bsoneca.pronto-runners.pf" | =~"^[A-Za-z0-9._-]+$"
	}
	// Where the root-owned hooks and runner folders live. No space in the default: a runner reads its own path through
	// `import.meta.url`, whose `pathname` keeps a space as `%20`, which breaks a unit gate run from such a folder.
	// On Linux, /opt/pronto-runners (root's, group root; macOS's group is wheel).
	hookRoot: *{macos: "/Library/pronto-runners", linux: "/opt/pronto-runners"}[_os] | #Path
	tokenPatterns:   *["*TOKEN*", "*SECRET*", "*PASSWORD*", "*PASSWD*", "*API_KEY*", "*_KEY", "*CREDENTIAL*", "*_PAT"] | [...=~"^[*A-Za-z0-9_]+$"]
	// The environment a `pr` account's runner gets, `{user}` being its login.
	prEnv: [string]: string
	// What a trusted account's jobs may run. The hook checks that each of `trustedTools` resolves, on a
	// PATH of a root-owned folder, /usr/bin and /bin, to a file root owns. Root puts the one pinned tool, gh
	// (versions.gh), in that folder; the rest are the system's own (/usr/bin).
	trustedTools: *["gh", "git", "jq"] | [...=~"^[A-Za-z0-9._-]+$"]
	// Linux fails closed: accounts are `trusted` only (no probe for pull requests' code there), every runner
	// has one and admits something (none runs as the applier or without a hook), and every admit is a job of
	// a workflow at main, on an event that starts a release. Paths and environment go into a systemd unit
	// unquoted: a value carries no space, newline, quote, `%` or backslash, and a name is a plain one that
	// cannot take over the hook, the runner, the home, the PATH or what bash reads at start.
	if cluster.host != _|_ {
		if cluster.host.os == "linux" {
			hookRoot: =~"^/[A-Za-z0-9._/-]*$"
			accounts: [string]: role: "trusted"
			hostRunners: [string]: {
				user!:   !=""
				admits!: [_, ...]
				admits: [...{ref: "refs/heads/main", events: [..."workflow_run" | "schedule" | "workflow_dispatch"], jobs!: _}]
				env: [string]: =~"^[A-Za-z0-9_./:,=@+-]*$"
				env: [!~"^[A-Za-z_][A-Za-z0-9_]*$"]: _|_
				env: [=~"^(ACTIONS_|RUNNER_)|^(HOME|PATH|BASH_ENV|ENV)$"]: _|_
			}
		}
	}

	// A host setup's runners: GitHub's actions/runner for the machine's platform, installed under
	// the home and run as a service (hostService), so it comes back at every login or boot. Each
	// takes one job at a time, on the machine itself (its tools, its caches, no container). What
	// runs-on says: self-hosted, its OS and arch (GitHub's own labels: macOS or Linux, ARM64 or X64)
	// and the runner's `labels`.
	// No two runners share an account: an account's processes are quiesced for one runner's lock, and a second
	// runner's jobs of the same account would be among them.
	// One exception: a runner that says `sharesAccount` is another instance of an account's runner (jobs of one account at once: aprende beside Studio, and on Linux one instance per app a
	// release job may carry), under a runner name, folder, daemon and registration of its own; it must name an account another runner (not itself a sharer) already has. An account may have
	// several. Applying any of them quiesces the account, so it is done between releases: the step is held while any runner of the account is busy, and the others are started again after.
	_hostUsers:     [for _, r in hostRunners if r.user != "" && !r.sharesAccount {r.user}]
	_sharerOrphans: [for _, r in hostRunners if r.sharesAccount && (r.user == "" || !list.Contains(_hostUsers, r.user)) {r.user}] & []
	_hostUsersOnce: true & list.UniqueItems(_hostUsers)
	hostRunners: [Name=#DNS]: {
		// The account the runner runs as, a LaunchDaemon's UserName or a systemd unit's User (host.cue). Empty: the
		// applier's own, a LaunchAgent in their session, exactly as before.
		user: *"" | #Login
		// Another runner of the same account (see _hostUsersOnce): same `user`, another name.
		sharesAccount: *false | bool
		// A Linux unit's read-only bind mounts (systemd's BindReadOnlyPaths, `source:target`): how a tool the account installs appears on
		// the root-owned PATH (/usr/bin:/bin) its jobs run with. The target is a file that exists already (root's, empty).
		bindReadOnly?: [...=~"^/[A-Za-z0-9._/-]+:/[A-Za-z0-9._/-]+$"]
		// What a runner takes: the workflows (at their ref, on their events) its job-started hook lets
		// run. A runner of a non-`pr` account must name at least one (it fails closed: such a runner
		// without a policy cannot be written), and a `repo`, since an organization's runner has no
		// repository its workflow refs could name. A `pr` account's runner is probed instead and takes
		// none. The applier's own runner (no `user`) may name some: it stays a LaunchAgent, behind the hook.
		admits: *[] | [...#Admit]
		// Added to the daemon's environment (its plist, which the runner's account cannot edit), not
		// to the runner's .env. A `pr` account's runner gets the setup's `prEnv`.
		env: [string]: string
		if user == "" {
			env: [string]: _|_
			if len(admits) > 0 {repo!: string}
		}
		if user != "" {
			_role: accounts[user].role & ("pr" | "trusted")
			if _role == "pr" {
				admits: []
				// Its ports are the account's own (the packet filter's rules and the stacks' are one fact).
				env: {
					for k, v in prEnv {(k): *strings.Replace(v, "{user}", user, -1) | string}
					for k, v in {STACK_PORT_BASE: "\(accounts[user].portBase)", STACK_SLOTS: "\(accounts[user].portSlots)"} {(k): v}
				}
			}
			if _role != "pr" {
				admits: [#Admit, ...#Admit]
				repo!: string
			}
		}
		if github.kind == "user" {repo!: string}
		repo?: =~"^[A-Za-z0-9_.-]+$"
		labels: *[Name] | [...=~"^[A-Za-z0-9._-]+$"]
		// The runner's folder, under the home; its jobs' checkouts go in `work`, under it.
		dir:  *"actions-runners/\(Name)" | (string & !~"^/")
		work: *"_work" | (=~"^[A-Za-z0-9._-]+$" & !~"^[.]+$")
		// The PATH its jobs run with (config.sh records it in .path), ~ the home: not the PATH of
		// whoever ran apply.
		// A trusted account's is one no account but root writes.
		_path: [
			if user != "" if accounts[user].role == "trusted" if _os == "linux" {l: ["/usr/bin", "/bin"]},
			if user != "" if accounts[user].role == "trusted" {l: ["/usr/local/\(user)/bin", "/usr/bin", "/bin"]},
			{l: _defaultPath},
		][0].l
		path: *_path | [...(=~"^(/|~/)")]
		// The service's CPU priority (launchd's and systemd's Nice): its jobs yield to the person's own work.
		nice: *10 | (int & >=0 & <=20)
	}
	// What runs a host runner: a launchd agent (macOS, in the person's session) or a systemd unit
	// (Linux, the system's, as GitHub's svc.sh installs it, run as the person). By the host's OS.
	if cluster.host != _|_ {
		hostService: *{macos: "launchd", linux: "systemd"}[cluster.host.os] | "launchd" | "systemd"
		if cluster.host.os == "linux" {hostService: "systemd"}
		if cluster.host.os == "macos" {
			hostService: "launchd"
			// A launchd plist has no bind mounts.
			hostRunners: [string]: bindReadOnly?: _|_
			accounts: [string]: linger?: _|_
		}
	}

	// The jobs' default PATH: Homebrew's on a Mac, none on Linux.
	_os: [if cluster.host != _|_ {cluster.host.os}, "macos"][0]
	_defaultPath: {
		macos: ["~/.deno/bin", "~/.local/bin", "/opt/homebrew/bin", "/opt/homebrew/sbin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"]
		linux: ["~/.deno/bin", "~/.local/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"]
	}[_os]

	// Where an amd64 image (Cloud Run's) builds when the runners' own platform is not amd64: in
	// Cloud Build (`gcloud builds submit`), under QEMU in the setup's BuildKit (`emulate`, which
	// then lists linux/amd64), or nowhere (`none`: the setup builds its own platform only). Every
	// runner's jobs read it as PRONTO_AMD64. A Colima VM shares the Mac's cores with everything else
	// it runs, and QEMU starves them, so it never emulates; a host setup has no BuildKit to emulate
	// with, so it builds in Cloud Build unless told none. By default: Cloud Build there, and on a
	// cluster, emulation when its BuildKit emulates amd64, else none.
	amd64: *_amd64 | "cloud-build" | "emulate" | "none"
	_amd64: [
		if cluster.colima != _|_ || cluster.host != _|_ {"cloud-build"},
		if list.Contains(buildkit.emulate, "linux/amd64") {"emulate"},
		"none",
	][0]
	if amd64 == "emulate" {
		_emulatesOnACluster: (cluster.colima == _|_ && cluster.host == _|_) & true
		_emulatesAmd64:      list.Contains(buildkit.emulate, "linux/amd64") & true
	}

	// A setup is one or the other: host runners on this Mac, or scale sets on a cluster.
	if cluster.host == _|_ {
		hostRunners: [string]: _|_
	}
	if cluster.host != _|_ {
		scaleSets: [string]: _|_
	}

	buildkit: {
		// The layer cache kept across jobs, and what BuildKit prunes it down to, in GiB.
		cache: *60 | (int & >0)
		keep:  *40 | (int & >0 & <=cache)
		// Foreign platforms BuildKit runs build steps for under QEMU emulation (binfmt registered in
		// the cluster's kernel before BuildKit starts). Empty: the node's own platform only.
		emulate: [...("linux/amd64" | "linux/arm64" | "linux/riscv64" | "linux/ppc64le" | "linux/s390x" | "linux/386" | "linux/arm/v7")]
	}
	// A Colima VM shares the machine's cores with everything else it runs, and QEMU starves them:
	// its amd64 images build in Cloud Build (`gcloud builds submit`) instead.
	if cluster.colima != _|_ {
		buildkit: emulate: []
	}

	// Pinned: the charts of GitHub's Actions Runner Controller and the images, by digest.
	versions: {
		charts:      *"0.15.1" | string
		runnerImage: *"ghcr.io/actions/actions-runner:2.338.2@sha256:759a1d94a15b05941aba5196974ff43fe15b4cbba29b694b35cbc32a1166b232" | string
		buildkit:    *"moby/buildkit:v0.34.2@sha256:c5f8862f52499773af85bc07695b2379ef08e8002352b0df2c4864c91d78dabe" | string
		binfmt:      *"tonistiigi/binfmt:qemu-v10.2.3@sha256:400a4873b838d1b89194d982c45e5fb3cda4593fbfd7e08a02e76b03b21166f0" | string
		// A host runner's first install; it is registered with --disableupdate, so it never updates itself: bump
		// hostRunner and apply again (before GitHub stops sending jobs to the old version). One
		// tarball per platform, each pinned by its sha256 (the release's notes list them).
		// The gh a trusted account's PATH holds: pinned like the runner, per platform: the release asset (its
		// sha256), the `member` of it that is the gh binary, and that binary's own sha256 (what is installed
		// and checked). Only a setup with a trusted account's runner needs it.
		gh: [#Platform]: {
			url!:    string
			sha256!: =~"^[0-9a-f]{64}$"
			member!: string
			binary!: =~"^[0-9a-f]{64}$"
		}
		hostRunner: {
			version: *"2.338.2" | string
			sha256: [#Platform]: =~"^[0-9a-f]{64}$"
			sha256: {
				"osx-arm64":   *"25a065af409ffa317ab4d5a3b614dd15fc9c40f2172bc1b35a1b1258e919a388" | _
				"linux-x64":   *"baebf204307bac6193480852732f0aba2ae97b6c5597c244f4d5558390147c40" | _
				"linux-arm64": *"670adb2f268fe21dcbb58b3db0e0aa9d5b3bddfe2c651481336e561ff86de945" | _
			}
		}
	}
}

#Port:     int & >=1 & <=65535
#PortBase: 41000 | 42000 | 43000 | 44000 | 45000 | 46000 | 47000 | 48000

#DNS: =~"^[a-z0-9]([a-z0-9-]*[a-z0-9])?$"

#Login: =~"^[a-z_][a-z0-9_.-]*$"
// A path a script quotes: no shell metacharacters.
#Path: =~"^/[A-Za-z0-9 ._/-]*$"

// A workflow a trusted runner takes, in the repository its runner serves: the file, the ref it must
// run at, and the events it may run on. What a hook compares GITHUB_WORKFLOW_REF and
// GITHUB_EVENT_NAME to; a pull request event is refused whatever is written here. `jobs`, when given (a
// Linux runner's always are), are the job ids (GITHUB_JOB) of it that the runner takes.
#Admit: {
	workflow!: =~"^\\.github/workflows/[A-Za-z0-9._-]+\\.ya?ml$"
	ref:       *"refs/heads/main" | =~"^[A-Za-z0-9._/-]+$"
	events!: [...=~"^[a-z_]+$"]
	jobs?: [=~"^[A-Za-z_][A-Za-z0-9_-]*$", ...=~"^[A-Za-z_][A-Za-z0-9_-]*$"]
}

#Colima: {
	// A profile of its own, so a VM someone uses for other work is left alone.
	colima: {
		profile: *"arc" | #DNS
		// The VM's share of the Mac: its CPUs are shared with the host, not reserved.
		cpus:   *6 | (int & >=2)
		memory: *12 | (int & >=4)   // GiB
		disk:   *100 | (int & >=20) // GiB
	}
}

#Host: {
	// This machine: nothing to start, no cluster. A Mac (osx-arm64) unless it says Linux, on arm64
	// or x64 (GitHub's runner ships no macOS x64 build we pin).
	host: {
		os:   *"macos" | "linux"
		arch: *"arm64" | "x64"
		if os == "macos" {arch: "arm64"}
	}
}

// The runner tarball's platform, as actions/runner names its releases.
#Platform: "osx-arm64" | "linux-x64" | "linux-arm64"

#Context: {
	// A kubeconfig context name, used as it is: runners.ts starts nothing for it.
	context!: string & !=""
}
