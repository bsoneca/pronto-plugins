package runners

import "strings"

// A user's setup on a Mac, and an organization's on a cluster someone already runs.
setups: {
	"check-mac": {
		cluster: colima: {}
		github: owner: "acme"
		scaleSets: "shop-arc": repo: "shop"
	}
	"check-org": {
		cluster: context: "k3s-hetzner"
		github: {owner: "acme-org", kind: "org"}
		secret: kind: "app"
		scaleSets: {
			"all-arm": {max: 8}
			"web-amd": {repo: "web", arch: "amd64", min: 1}
		}
		buildkit: emulate: ["linux/amd64", "linux/riscv64"]
	}
	// A Linux machine's runners, an account's systemd unit each, that send nothing amd64 anywhere.
	"check-linux": {
		cluster: host: {os: "linux", arch: "x64"}
		github: owner: "acme"
		amd64: "none"
		accounts: ci: role: "trusted"
		hostRunners: "shop-linux": {
			repo: "shop", user: "ci"
			admits: [{workflow: ".github/workflows/cd.yml", events: ["schedule"], jobs: ["release"]}]
		}
	}
	"check-linux-arm": {
		cluster: host: os: "linux"
		github: owner: "acme"
		accounts: ci: role: "trusted"
		hostRunners: "shop-arm": {
			repo: "shop", user: "ci"
			admits: [{workflow: ".github/workflows/cd.yml", events: ["schedule"], jobs: ["release"]}]
		}
	}
	// A cluster whose BuildKit emulates nothing: it builds its own platform only.
	"check-plain": {
		cluster: context: "k3s-home"
		github: owner:    "acme"
		scaleSets: "shop-plain": repo: "shop"
	}
	// A Mac's runners as accounts of their own: a `pr` account for pull requests' code, a `trusted`
	// one that takes only the workflows its runner admits, and the applier's own (an `owner`, no runner
	// of it) kept out of the pr account's reach; one runner of each, one of the applier's that is only behind a hook, and one
	// plain. What is a setup's own (groups, paths, the pr environment) is written here as a setup writes it.
	"check-accounts": {
		cluster: host: {}
		// The folder's name has a space on purpose: the quoting cases below need one (the default has none).
		hookRoot: "/Library/Application Support/pronto-runners"
		github: owner: "acme"
		accounts: {
			"ci-pr":      role: "pr"
			"ci-trusted": role: "trusted"
			check: {role: "owner", existing: true, group: "staff"}
		}
		forbiddenGroups: ["admin", "studio"]
		protectedPaths: ["/opt/homebrew/bin", "/Users/Shared/pronto/mise", "/Library/LaunchDaemons"]
		trustedTools: ["gh", "git", "jq"]
		// A pin as a setup writes one (these values are the fixture's own).
		versions: gh: "osx-arm64": {
			url:    "https://example.invalid/gh_2.0.0_macOS_arm64.zip"
			sha256: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
			member: "gh_2.0.0_macOS_arm64/bin/gh"
			binary: "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
		}
		prEnv: {
			STACK_POOL:               "/tmp/pronto-stacks-{user}"
			STACK_HOLD_POOLS:         "/tmp/pronto-stacks:501"
			MISE_SHARED_INSTALL_DIRS: "/Users/Shared/pronto/mise/installs"
		}
		hostRunners: {
			"shop-pr": {repo: "shop", labels: ["shop-pr"], user: "ci-pr"}
			"shop-trusted": {
				repo: "shop", user: "ci-trusted"
				admits: [
					{workflow: ".github/workflows/automerge.yml", events: ["workflow_run", "schedule"]},
					{workflow: ".github/workflows/regenerate.yml", events: ["push"]},
				]
			}
			// The applier's own, still a LaunchAgent, behind the hook.
			"shop-agent": {repo: "shop", admits: [{workflow: ".github/workflows/cd.yml", events: ["workflow_dispatch"]}]}
			"shop-own": repo: "shop"
		}
	}
	"check-host": {
		cluster: host: {}
		github: owner: "acme"
		hostRunners: {
			"shop-mac": repo: "shop"
			"web-mac": {repo: "web", labels: ["web-mac", "xcode"], nice: 0}
		}
	}
}

// The checks' home and login; runners.ts exports a plan with the person's.
plans: [string]: {home: "/Users/check", user: "check"}

_mac: plans["check-mac"]
_org: plans["check-org"]

// A Colima setup starts its VM and is reached at its context; a context setup starts nothing.
mac: {context: _mac.context, colima: _mac.colima} & {context: "colima-arc", colima: {profile: "arc", cpus: 6, memory: 12, disk: 100}}
org: {context: _org.context, hasVM: _org.colima != _|_} & {context: "k3s-hetzner", hasVM: false}

// A user's scale set is its repository's; an organization's without one is the organization's.
urls: {
	mac: _mac.scaleSets["shop-arc"].githubConfigUrl
	all: _org.scaleSets["all-arm"].githubConfigUrl
	web: _org.scaleSets["web-amd"].githubConfigUrl
} & {mac: "https://github.com/acme/shop", all: "https://github.com/acme-org", web: "https://github.com/acme-org/web"}

// Every runner reaches the BuildKit the plan declares, at its Service.
_svc: [for o in _mac.buildkit if o.kind == "Service" {o}][0]
endpoint: _mac.scaleSets["shop-arc"].template.spec.containers[0].env[0].value & "tcp://\(_svc.metadata.name).\(_svc.metadata.namespace).svc.cluster.local:\(_svc.spec.ports[0].port)"

// The runners land on their arch's nodes, and register with the setup's secret.
arch: {mac: _mac.scaleSets["shop-arc"].template.spec.nodeSelector["kubernetes.io/arch"], web: _org.scaleSets["web-amd"].template.spec.nodeSelector["kubernetes.io/arch"]} & {mac: "arm64", web: "amd64"}
secret: {mac: _mac.scaleSets["shop-arc"].githubConfigSecret, org: _org.secret.kind} & {mac: "gha-token", org: "app"}

// QEMU only when a platform is emulated: binfmt registers the setup's, before BuildKit starts.
_deploy: {mac: [for o in _mac.buildkit if o.kind == "Deployment" {o}][0], org: [for o in _org.buildkit if o.kind == "Deployment" {o}][0]}
emulation: {mac: _deploy.mac.spec.template.spec.initContainers == _|_, org: _deploy.org.spec.template.spec.initContainers[0].args} & {mac: true, org: ["--install", "amd64,riscv64"]}

// The cache BuildKit keeps is what the setup says, in bytes.
keep: strings.Contains([for o in _mac.buildkit if o.kind == "ConfigMap" {o}][0].data["buildkitd.toml"], "keepBytes = 42949672960") & true

// A host runner: GitHub's osx-arm64 runner under the home, registered to its repository, run by a
// launchd agent at a lower priority, with no cluster at all.
_host: plans["check-host"]
_shop: _host.host["shop-mac"]
host: {
	cluster: _host.context == _|_ && _host.scaleSets == _|_
	url:     _shop.url
	api:     _shop.api
	dir:     _shop.dir
	labels:  _host.host["web-mac"].labels
	tarball: strings.HasSuffix(_shop.download.url, "/v2.338.2/actions-runner-osx-arm64-2.338.2.tar.gz")
	agent:   _shop.service.path
	program: _shop.service.plist.ProgramArguments
	path:    strings.HasPrefix(_shop.path, "/Users/check/.deno/bin:/Users/check/.local/bin:/opt/homebrew/bin:")
	nice: {shop: _shop.service.plist.Nice, web: _host.host["web-mac"].service.plist.Nice}
} & {
	cluster: true
	url:     "https://github.com/acme/shop"
	api:     "repos/acme/shop/actions/runners"
	dir:     "/Users/check/actions-runners/shop-mac"
	labels: ["web-mac", "xcode"]
	tarball: true
	path:    true
	agent:   "/Users/check/Library/LaunchAgents/actions.runner.acme-shop.shop-mac.plist"
	program: ["/bin/bash", "/Users/check/actions-runners/shop-mac/bin/runsvc.sh"]
	nice: {shop: 10, web: 0}
}

// Where amd64 builds, and what every runner's jobs read of it: Cloud Build on a Mac (its VM or the
// Mac itself), emulation on a cluster whose BuildKit emulates amd64, nothing on one that does not,
// and what a setup says.
amd64: {
	mac:   _mac.setup.amd64
	org:   _org.setup.amd64
	host:  _host.setup.amd64
	plain: plans["check-plain"].setup.amd64
	linux: plans["check-linux"].setup.amd64
} & {mac: "cloud-build", org: "emulate", host: "cloud-build", plain: "none", linux: "none"}
amd64Env: {
	pod:   _org.scaleSets["web-amd"].template.spec.containers[0].env[1]
	agent: _shop.service.plist.EnvironmentVariables.PRONTO_AMD64
} & {pod: {name: "PRONTO_AMD64", value: "emulate"}, agent: "cloud-build"}

// A Linux host: GitHub's linux runner for its arch, pinned, run by a locked-down systemd unit
// as its account, with the system's PATH.
_linux: plans["check-linux"]
_lx:    _linux.host["shop-linux"]
linux: {
	service: _linux.service
	runsOn:  _linux.runsOn
	tarball: strings.HasSuffix(_lx.download.url, "/v2.338.2/actions-runner-linux-x64-2.338.2.tar.gz")
	sha256:  _lx.download.sha256
	arm:     strings.HasSuffix(plans["check-linux-arm"].host["shop-arm"].download.url, "/actions-runner-linux-arm64-2.338.2.tar.gz")
	unit:    _lx.service.path
	plist:   _lx.service.plist == _|_
	path:    _lx.path
} & {
	service: "systemd"
	runsOn: ["self-hosted", "Linux", "X64"]
	tarball: true
	sha256:  "baebf204307bac6193480852732f0aba2ae97b6c5597c244f4d5558390147c40"
	arm:     true
	unit:    "/etc/systemd/system/actions.runner.acme-shop.shop-linux.service"
	plist:   true
	path:    "/usr/bin:/bin"
}
linuxUnit: _lx.service.unit & """
	[Unit]
	Description=GitHub Actions Runner (acme/shop.shop-linux)
	After=network.target

	[Service]
	ExecStart=/bin/bash /opt/pronto-runners/shop-linux/runner/bin/runsvc.sh
	User=ci
	Group=ci
	WorkingDirectory=/opt/pronto-runners/shop-linux/runner
	KillMode=process
	KillSignal=SIGTERM
	TimeoutStopSec=5min
	Nice=10
	Environment=ACTIONS_RUNNER_SVC=1
	Environment=HOME=/home/ci
	Environment=PRONTO_AMD64=none
	ReadOnlyPaths=/opt/pronto-runners/shop-linux/runner
	ReadWritePaths=/opt/pronto-runners/shop-linux/runner/_work /opt/pronto-runners/shop-linux/runner/_diag
	NoNewPrivileges=yes
	Environment=ACTIONS_RUNNER_HOOK_JOB_STARTED=/opt/pronto-runners/shop-linux/job-started.sh

	[Install]
	WantedBy=multi-user.target

	"""
// A Mac's runner says so to GitHub, as before.
macRunsOn: _host.runsOn & ["self-hosted", "macOS", "ARM64"]
