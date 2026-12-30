// The runners host: a setup (schema.cue) rendered into what runners.ts applies, in order: the VM (a
// Colima setup's), the controller's chart, BuildKit's objects, then each scale set's chart values;
// or, for a host setup, each host runner's download, registration and service (a launchd agent on
// macOS, a systemd unit on Linux).
// Nothing here is written by hand anywhere else: runners.ts exports a plan and applies it as it is.
package runners

import (
	"list"
	"strings"
	shalib "crypto/sha256"
	"encoding/hex"
)

// What an XML plist escapes. Where every hook lives, in a folder only root writes, is the setup's hookRoot.
#Esc: {
	s:   string
	out: strings.Replace(strings.Replace(strings.Replace(s, "&", "&amp;", -1), "<", "&lt;", -1), ">", "&gt;", -1)
}

// Every setup's plan, for the checks (tests.cue gives them a home); runners.ts exports one through
// export/, with the person's.
plans: {for name, s in setups {(name): #Plan & {setup: s}}}

#Plan: P={
	setup: #Setup
	// The person's home directory: a host runner's folder, logs and agent are under it.
	home: =~"^/"
	// The person's login, which a systemd unit runs as (a launchd agent is theirs already).
	user: *"" | =~"^[a-z_][a-z0-9_.-]*$"
	// The accounts the apply creates, and the root-owned files it writes (a runner with a `user`).
	accounts?: [...{login: string, role: string, home: string, mode: string, hidden: bool, group: string, password: bool, uid?: int}]
	files?: [...{path: string, owner: string, mode: string, what: string, runner: string}]
	// A Mac's packet filter for its `pr` accounts (PRONTO-1093): the anchor's rules and the LaunchDaemon that loads them at boot, both root's.
	pf?: {
		anchor: string
		accounts: [...string]
		// Each account's range, as the rules carry it: what apply looks for in the loaded rules.
		ranges: [string]: {from: int, to: int}
		rules: {path: string, owner: string, mode: string, text: string, sha256: string}
		daemon: {label: string, path: string, owner: string, mode: string, plist: {...}, xml: string, sha256: string}
	}
	// Where the setup's amd64 images build (schema.cue's amd64), as every runner's jobs read it.
	env: PRONTO_AMD64: setup.amd64

	if setup.cluster.host == _|_ {
		// The kubeconfig context every kubectl and helm call names, never the current one.
		context: string
		if setup.cluster.colima != _|_ {
			colima:  setup.cluster.colima
			context: "colima-\(setup.cluster.colima.profile)"
		}
		if setup.cluster.context != _|_ {
			context: setup.cluster.context
		}

		charts: {
			repo:    "oci://ghcr.io/actions/actions-runner-controller-charts"
			version: setup.versions.charts
		}
		controller: {namespace: "arc-systems", release: "arc"}
		runnerNamespace: "arc-runners"
		secret:          setup.secret

		_b: {
			namespace: "buildkit"
			name:      "buildkitd"
			port:      1234
		}
		// What a runner hands to `docker buildx create --driver remote` ($BUILDKIT_HOST in its pod).
		endpoint: "tcp://\(_b.name).\(_b.namespace).svc.cluster.local:\(_b.port)"

		buildkit: [{
			apiVersion: "v1"
			kind:       "Namespace"
			metadata: name: _b.namespace
		}, {
			apiVersion: "v1"
			kind:       "ConfigMap"
			metadata: {name: _b.name, namespace: _b.namespace}
			// mirror.gcr.io: dodge Docker Hub's anonymous pull cap.
			data: "buildkitd.toml": """
				[worker.oci]
				  gc = true
				  [[worker.oci.gcpolicy]]
				    keepBytes = \(setup.buildkit.keep*1024*1024*1024)
				[registry."docker.io"]
				  mirrors = ["mirror.gcr.io"]

				"""
		}, {
			apiVersion: "v1"
			kind:       "PersistentVolumeClaim"
			metadata: {name: _b.name, namespace: _b.namespace}
			spec: {
				accessModes: ["ReadWriteOnce"]
				resources: requests: storage: "\(setup.buildkit.cache)Gi"
			}
		}, {
			apiVersion: "apps/v1"
			kind:       "Deployment"
			metadata: {name: _b.name, namespace: _b.namespace}
			spec: {
				replicas: 1
				// One BuildKit owns the cache volume: the old one stops before the new one starts.
				strategy: type: "Recreate"
				selector: matchLabels: app: _b.name
				template: {
					metadata: labels: app: _b.name
					spec: {
						if len(setup.buildkit.emulate) > 0 {
							// binfmt is the kernel's: registered before BuildKit starts, so it sees the platforms.
							initContainers: [{
								name:  "binfmt"
								image: setup.versions.binfmt
								args: ["--install", strings.Join([for p in setup.buildkit.emulate {strings.TrimPrefix(p, "linux/")}], ",")]
								securityContext: privileged: true
							}]
						}
						containers: [{
							name:  "buildkitd"
							image: setup.versions.buildkit
							args: ["--addr", "unix:///run/buildkit/buildkitd.sock", "--addr", "tcp://0.0.0.0:\(_b.port)", "--config", "/etc/buildkit/buildkitd.toml"]
							securityContext: privileged: true
							ports: [{containerPort: _b.port}]
							readinessProbe: {exec: command: ["buildctl", "debug", "workers"], periodSeconds: 10}
							volumeMounts: [
								{name: "cache", mountPath: "/var/lib/buildkit"},
								{name: "config", mountPath: "/etc/buildkit"},
							]
						}]
						volumes: [
							{name: "cache", persistentVolumeClaim: claimName: _b.name},
							{name: "config", configMap: name: _b.name},
						]
					}
				}
			}
		}, {
			apiVersion: "v1"
			kind:       "Service"
			metadata: {name: _b.name, namespace: _b.namespace}
			spec: {
				selector: app: _b.name
				ports: [{port: _b.port, targetPort: _b.port}]
			}
		}]

		// Each scale set's release (its name, what runs-on says) and its chart values.
		scaleSets: {for name, s in setup.scaleSets {
			(name): {
				githubConfigUrl: "https://github.com/\(setup.github.owner)" + [if s.repo != _|_ {"/\(s.repo)"}, ""][0]
				githubConfigSecret: P.secret.name
				runnerScaleSetName: name
				minRunners:         s.min
				maxRunners:         s.max
				template: spec: {
					nodeSelector: "kubernetes.io/arch": s.arch
					containers: [{
						name:  "runner"
						image: setup.versions.runnerImage
						command: ["/home/runner/run.sh"]
						env: [{name: "BUILDKIT_HOST", value: P.endpoint}, for k, v in P.env {name: k, value: v}]
					}]
				}
			}
		}}
	}

	if setup.cluster.host != _|_ {
		_os:        setup.cluster.host.os
		_rootGroup: {macos: "wheel", linux: "root"}[_os]
		_platform: "\({macos: "osx", linux: "linux"}[_os])-\(setup.cluster.host.arch)"
		// What GitHub labels the runner with besides the setup's: its OS and arch.
		runsOn: ["self-hosted", {macos: "macOS", linux: "Linux"}[_os], {arm64: "ARM64", x64: "X64"}[setup.cluster.host.arch]]
		service: setup.hostService
		if service == "systemd" {user: !=""}

		// What the apply creates for the setup's accounts, and the files that are root's, with their
		// owner and mode (only a setup that has accounts and runners that use them has either).
		_accounts: [for l, a in setup.accounts if !a.existing {login: l, role: a.role, home: a.home, mode: "700", hidden: true, group: a.group, password: false, if a.uid != _|_ {uid: a.uid}, if a.linger != _|_ {linger: a.linger}}]
		if len(_accounts) > 0 {accounts: _accounts}
		_files: [for n, r in setup.hostRunners if r.user != "" || len(r.admits) > 0 for f in host[n].files {f & {runner: n}}]
		if len(_files) > 0 {files: _files}

		// A `pr` account's code shares the machine's loopback with its owner's services (Ollama, adb, a tunnel, local stacks): a separate account is no separate loopback. The packet filter
		// matches the connecting socket's user, so each `pr` account may connect to loopback and to the machine's own address only on its own stacks' ports (its portBase, portSlots), and
		// nowhere else on them; its stacks listen there, which nothing else of the machine's does. No rule names an account that is not a runner's `pr`. Loaded under an anchor of
		// com.apple/*, the only one /etc/pf.conf evaluates, by a LaunchDaemon at boot; /etc/pf.conf is left as macOS has it.
		_prSet: {for _, r in setup.hostRunners if r.user != "" if setup.accounts[r.user].role == "pr" {(r.user): setup.accounts[r.user]}}
		_prUsers: list.SortStrings([for l, _ in _prSet {l}])
		if _os == "macos" && len(_prUsers) > 0 {
			pf: {
				anchor:   setup.pf.anchor
				accounts: _prUsers
				ranges: {for l in _prUsers {(l): {from: _prSet[l].portBase, to: _prSet[l].portBase + _prSet[l].portSlots*100 - 1}}}
				rules: {
					path:  setup.pf.file
					owner: "root:wheel"
					mode:  "644"
					text: strings.Join([
						"# Generated from the setup (pronto-plugins runners/host.cue), root:wheel 644: do not edit. Loaded into the anchor \(setup.pf.anchor) by \(setup.pf.label) (PRONTO-1093).",
						"# A pr account opens TCP connections over lo0 (loopback, and this machine's own addresses, which are delivered on lo0) only to its own ports and sends no UDP there outside them; it reaches no private, shared-address or link-local range, and no IPv6 but its own ports on lo0, over any interface.",
						for l in _prUsers {
							strings.Join([
								"pass out quick on lo0 proto { tcp udp } from any to any port \(_prSet[l].portBase):\(_prSet[l].portBase+_prSet[l].portSlots*100-1) user \(l)",
								// New TCP connections only: a stack's own reply (its SYN-ACK from a port of its range to the client's ephemeral port) goes out of lo0 too, and must pass. A pass for source
								// ports of the range would let a job choose its source port and reach any listener, so UDP, which has no handshake, is blocked outright.
								"block return out quick on lo0 proto tcp from any to any flags S/SA user \(l)",
								"block return out quick on lo0 proto udp from any to any user \(l)",
								// A socket can be bound to another interface (nc -b en1 <the en0 address>), and then the connection leaves there and comes back through the LAN, past the lo0 rules: so the
								// private, CGNAT (VPNs, a VM), link-local and multicast ranges are refused too, on every interface but lo0 (on lo0 the three rules above decide everything, and a stack's own reply, its SYN-ACK to an ephemeral port, must not meet these), and all IPv6 (this Mac's global address is in no private range; a pr job keeps IPv6 only on lo0, in its
								// own ports, which the first rule passes before this one).
								"block return out quick on ! lo0 proto { tcp udp } from any to { 10.0.0.0/8 172.16.0.0/12 192.168.0.0/16 100.64.0.0/10 169.254.0.0/16 224.0.0.0/4 255.255.255.255 } user \(l)",
								"block return out quick on ! lo0 inet6 proto { tcp udp } from any to any user \(l)",
							], "\n")
						},
						"",
					], "\n")
					sha256: hex.Encode(shalib.Sum256(text))
				}
				daemon: {
					label: setup.pf.label
					path:  "/Library/LaunchDaemons/\(label).plist"
					owner: "root:wheel"
					mode:  "644"
					plist: {
						Label: label
						ProgramArguments: ["/sbin/pfctl", "-E", "-a", setup.pf.anchor, "-f", rules.path]
						RunAtLoad:         true
						StandardOutPath:   "/var/log/\(label).log"
						StandardErrorPath: "/var/log/\(label).log"
					}
					xml: strings.Join([
						"<?xml version=\"1.0\" encoding=\"UTF-8\"?>",
						"<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">",
						"<plist version=\"1.0\">",
						"<dict>",
						"\t<key>Label</key><string>\((#Esc & {s: plist.Label}).out)</string>",
						"\t<key>ProgramArguments</key>",
						"\t<array>",
						for a in plist.ProgramArguments {"\t\t<string>\((#Esc & {s: a}).out)</string>"},
						"\t</array>",
						"\t<key>RunAtLoad</key><true/>",
						"\t<key>StandardOutPath</key><string>\((#Esc & {s: plist.StandardOutPath}).out)</string>",
						"\t<key>StandardErrorPath</key><string>\((#Esc & {s: plist.StandardErrorPath}).out)</string>",
						"</dict>",
						"</plist>",
						"",
					], "\n")
					sha256: hex.Encode(shalib.Sum256(xml))
				}
			}
		}

		// Each host runner: its download, what config.sh registers, and its service.
		host: {for name, r in setup.hostRunners {
			(name): {
				_repo: [if r.repo != _|_ {"\(setup.github.owner)/\(r.repo)"}, setup.github.owner][0]
				url: "https://github.com/\(_repo)"
				// Where gh asks for the short-lived registration and removal tokens.
				api: [if r.repo != _|_ {"repos/\(_repo)/actions/runners"}, "orgs/\(setup.github.owner)/actions/runners"][0]
				labels: r.labels
				// The folder is under the runner's account's home, or the applier's.
				_home:  [if r.user != "" {setup.accounts[r.user].home}, P.home][0]
				// An account's runner lives outside its home, where its parent is root's and it can neither
				// rename nor replace the folder.
				dir: [if r.user != "" {l: "\(P.setup.hookRoot)/\(name)/runner"}, {l: "\(_home)/\(r.dir)"}][0].l
				work:   r.work
				path: strings.Join([for p in r.path {[if strings.HasPrefix(p, "~/") {_home + strings.TrimPrefix(p, "~")}, p][0]}], ":")
				download: {
					url:    "https://github.com/actions/runner/releases/download/v\(setup.versions.hostRunner.version)/actions-runner-\(P._platform)-\(setup.versions.hostRunner.version).tar.gz"
					sha256: setup.versions.hostRunner.sha256[P._platform]
				}
				// The service actions/runner's own svc.sh would write, at a lower CPU priority.
				_label: "actions.runner.\(strings.Replace(_repo, "/", "-", -1)).\(name)"
				service: label: _label
				if P.service == "launchd" && r.user == "" {service: {
					label: string
					path:  "\(P.home)/Library/LaunchAgents/\(label).plist"
					plist: {
						Label: label
						ProgramArguments: ["/bin/bash", "\(dir)/bin/runsvc.sh"]
						WorkingDirectory:  dir
						RunAtLoad:         true
						StandardOutPath:   "\(P.home)/Library/Logs/\(label)/stdout.log"
						StandardErrorPath: "\(P.home)/Library/Logs/\(label)/stderr.log"
						EnvironmentVariables: {ACTIONS_RUNNER_SVC: "1", P.env, if len(r.admits) > 0 {ACTIONS_RUNNER_HOOK_JOB_STARTED: _hookPath}}
						ProcessType:   "Interactive"
						SessionCreate: true
						Nice:          r.nice
					}
				}}

				// What a hook is, for a runner with an account or one of the applier's that admits workflows:
				// root's file in a folder no account can write, named by the service's environment, which the
				// account cannot edit either, so its jobs cannot drop it.
				_hookDir:  "\(P.setup.hookRoot)/\(name)"
				_hookPath: "\(_hookDir)/job-started.sh"
				_toolsDir: "/usr/local/\(r.user)/bin"
				_role: [if r.user != "" {setup.accounts[r.user].role}, "agent"][0]
				// The account the hook insists on: the runner's, or the applier's own.
				_want: [if r.user != "" {r.user}, P.user][0]
				if r.user != "" || len(r.admits) > 0 {
					_wantSet: _want & !=""
					_envFile: {macos: "plist", linux: "unit"}[P._os]
					hook: {
						path:  _hookPath
						owner: "root:\(P._rootGroup)"
						mode:  "755"
						text:  strings.Join([
							"#!/bin/bash -p",
							"# Generated from the setup (pronto-plugins runners/host.cue), root:\(P._rootGroup) 755: do not edit.",
							"# The PATH is the system's, kept apart from the job's own (jobpath, which the tool check resolves against). BASH_ENV is not a way in: the runner's environment is root's (its \(_envFile)), and the",
							"# runner starts this as `bash -e -o pipefail <script>`, so the -p on the shebang line is not what applies; the lines below only keep what follows from inheriting it.",
							"jobpath=$PATH",
							"PATH=/usr/bin:/bin",
							"unset BASH_ENV ENV PS4 IFS",
							"unset BASHOPTS SHELLOPTS 2>/dev/null || true # readonly under some bashes, and SHELLOPTS when the runner starts the hook with -o pipefail",
							"set -u",
							"want='\(_want)'",
							"fail() { echo \"runner \(name) refuses: $*\" >&2; exit 1; }",
							"[ \"$(/usr/bin/id -un)\" = \"$want\" ] || fail \"wrong account\"",
							if _role == "pr" {_probe},
							if _role != "pr" {_admits},
							"exit 0",
							"",
						], "\n")
						sha256: hex.Encode(shalib.Sum256(text))
					}
				}
				// What an admits hook takes: not a pull request's event, one of the (workflow at its ref,
				// event) pairs the runner admits, a home that is mode 700 and, for an account's runner, tools
				// that are root's wherever its PATH finds them.
				// With `jobs` (every Linux admit), the job id is part of what is matched; an admit without takes any.
				_hasJobs: len([for a in r.admits if a.jobs != _|_ {a}]) > 0
				_jobVar: [if _hasJobs {"|${GITHUB_JOB:-}"}, ""][0]
				_jobSaid: [if _hasJobs {" job ${GITHUB_JOB:-unset}"}, ""][0]
				_admits: strings.Join([
					"case \"${GITHUB_EVENT_NAME:-}\" in pull_request*) fail \"event $GITHUB_EVENT_NAME\";; esac",
					// A Linux runner holds production credentials: this repository's main, whatever the workflow's ref says.
					if P._os == "linux" {"[ \"${GITHUB_REPOSITORY:-}\" = \"\(_repo)\" ] || fail \"repository ${GITHUB_REPOSITORY:-unset}\""},
					if P._os == "linux" {"[ \"${GITHUB_REF:-}\" = \"refs/heads/main\" ] || fail \"ref ${GITHUB_REF:-unset}\""},
					// A re-run repeats an older commit's job with today's credentials.
					if P._os == "linux" {"[ \"${GITHUB_RUN_ATTEMPT:-}\" = \"1\" ] || fail \"run attempt ${GITHUB_RUN_ATTEMPT:-unset}\""},
					"case \"${GITHUB_WORKFLOW_REF:-}|${GITHUB_EVENT_NAME:-}\(_jobVar)\" in",
					for a in r.admits for e in a.events for end in [
						if a.jobs != _|_ for j in a.jobs {"|\(j)\""},
						if a.jobs == _|_ if _hasJobs {"|\"*"},
						if a.jobs == _|_ if !_hasJobs {"\""},
					] {"  \"\(_repo)/\(a.workflow)@\(a.ref)|\(e)\(end)) ;;"},
					"  *) fail \"${GITHUB_WORKFLOW_REF:-} (${GITHUB_EVENT_NAME:-})\(_jobSaid)\";;",
					"esac",
					// workflow_run runs main's workflow after any run, a fork's pull request's too: only after a push to this repository.
					if P._os == "linux" {strings.Join([
						"if [ \"$GITHUB_EVENT_NAME\" = \"workflow_run\" ]; then",
						"  push=$(/usr/bin/jq -r --arg repo \"\(_repo)\" '.workflow_run.event == \"push\" and .workflow_run.head_repository.full_name == $repo' \"${GITHUB_EVENT_PATH:-}\" 2>/dev/null) || fail \"cannot read the event\"",
						"  [ \"$push\" = \"true\" ] || fail \"the workflow run is not of a push to \(_repo)\"",
						"fi",
					], "\n")},
					"[ \"$(/bin/ls -ld \"$HOME\" | /usr/bin/cut -c1-10)\" = \"drwx------\" ] || fail \"home is not mode 700\"",
					if r.user != "" {
						strings.Join([
							"rootuid=0",
							"for t in \(strings.Join(setup.trustedTools, " "))",
							"do",
							"  p=$(PATH=\"$jobpath\" command -v \"$t\") || fail \"$t not found\"",
							"  [ \"$(/bin/ls -lnL \"$p\" | /usr/bin/awk '{print $3}')\" = \"$rootuid\" ] || fail \"$t is not root's: $p\"",
							"done",
						], "\n")
					},
				], "\n")
				// What a pull request's runner proves of its account on every job, before any step: the
				// other accounts' homes, the credentials, the paths other accounts execute, the token-like
				// environment. The lists are the setup's, not written here.
				_others: [for l, a in setup.accounts if l != r.user {a.home}]
				// The ports its hook's listeners try: four outside its range (its window, 4 each by base) and the last four of its range (offsets 99 to 96 of its last slot).
				_out: [for i in list.Range(0, 4, 1) {setup.accounts[r.user].outsidePort + i}]
				_in:  [for i in list.Range(0, 4, 1) {setup.accounts[r.user].portBase + setup.accounts[r.user].portSlots*100 - 1 - i}]
				_protected: list.Concat([setup.protectedPaths, [P.setup.hookRoot]])
				_probe: strings.Join([
					"for g in $(/usr/bin/id -Gn); do",
					"  case \"$g\" in",
					"    \(strings.Join(setup.forbiddenGroups, "|"))) fail \"in group $g\";;",
					"  esac",
					"done",
					// The filter is proven on every job, whoever is listening, on each address of this machine that lo0 delivers (127.0.0.1, ::1, fe80::1%lo0): the hook opens a listener of its own on each, on a port outside the
					// account's range (its own connection must be refused), and one at the end of the range (its connection must succeed: the filter must not break the account's own stacks). A listener that cannot be opened
					// refuses the job. Each listener tries a few ports in turn, so a second runner of the account running its hook at the same time takes another; a hook stops only the pids it started, on exit.
					"probe_pids=",
					"trap '[ -z \"$probe_pids\" ] || kill $probe_pids 2>/dev/null || true' EXIT",
					"listen() {",
					"  addr=$1; shift",
					"  for p in \"$@\"; do",
					"    /usr/bin/nc -k -l \"$addr\" \"$p\" >/dev/null 2>&1 </dev/null &",
					"    pid=$!",
					"    probe_pids=\"$probe_pids $pid\"",
					"    i=0",
					"    while [ $i -lt 5 ]; do",
					"      if /usr/sbin/lsof -nP -a -p \"$pid\" -iTCP:\"$p\" -sTCP:LISTEN >/dev/null 2>&1; then got=$p; return 0; fi",
					"      kill -0 \"$pid\" 2>/dev/null || break",
					"      i=$((i+1))",
					"      /bin/sleep 0.1",
					"    done",
					"  done",
					"  fail \"cannot open a listener on $addr (PRONTO-1093)\"",
					"}",
					"for addr in 127.0.0.1 ::1 fe80::1%lo0; do",
					"  listen \"$addr\" \(_out[0]) \(_out[1]) \(_out[2]) \(_out[3])",
					"  /usr/bin/nc -z -G 1 \"$addr\" \"$got\" >/dev/null 2>&1 && fail \"loopback filter not loaded (PRONTO-1093): a connection to the account's own listener on $addr:$got was not refused\"",
					"done",
					"for addr in 127.0.0.1 ::1; do",
					"  listen \"$addr\" \(_in[0]) \(_in[1]) \(_in[2]) \(_in[3])",
					"  /usr/bin/nc -z -G 1 \"$addr\" \"$got\" >/dev/null 2>&1 || fail \"own range blocked (PRONTO-1093): a connection to the account's own listener on $addr:$got was refused\"",
					"done",
					// Its code must not reach what the owner listens on (the packet filter's, host.cue's `pf`): a port that answers refuses the job. (Extra to the listeners above: these are the services the owner really runs.)
					"for p in \(strings.Join([for p in setup.probePorts {"\(p)"}], " ")); do",
					"  /usr/bin/nc -z -G 1 127.0.0.1 \"$p\" >/dev/null 2>&1 && fail \"loopback reachable (PRONTO-1093): port $p\"",
					"done",
					for h in _others {"/bin/ls \"\(h)\" >/dev/null 2>&1 && fail \"can list \(h)\""},
					"/usr/bin/security find-generic-password -s gh:github.com >/dev/null 2>&1 && fail \"the keychain holds gh:github.com\"",
					"for f in \"$HOME/.config/gh/hosts.yml\" \"$HOME/.config/gcloud/credentials.db\" \"$HOME/.git-credentials\" \"$HOME/.codex/auth.json\" \"$HOME/.codex\" \"$HOME\"/.ssh/id_*; do",
					"  [ -e \"$f\" ] && fail \"$f exists\"",
					"done",
					for p in _protected {"[ -w \"\(p)\" ] && fail \"\(p) is writable\""},
					"for v in $(compgen -e); do",
					"  case \"$v\" in GITHUB_TOKEN|ACTIONS_*) continue;; esac",
					"  case \"$v\" in",
					"    \(strings.Join(setup.tokenPatterns, "|"))) fail \"$v looks like a token\";;",
					"  esac",
					"done",
				], "\n")

				// An applier's runner behind a hook keeps its agent: only the hook is root's.
				if r.user == "" && len(r.admits) > 0 {
					files: [
						{path: _hookDir, owner: "root:\(P._rootGroup)", mode: "755", what: "the hook's folder"},
						{path: _hookPath, owner: "root:\(P._rootGroup)", mode: "755", what: "the job-started hook"},
					]
				}

				// A Linux runner with an account: a system unit (root's) run as it, its folder read-only but the two
				// its jobs write. No tool is installed: gh, git and jq are the system's, which the hook holds to root's.
				if P.service == "systemd" && r.user != "" {
					user:  r.user
					group: setup.accounts[r.user].group
					home:  _home
					service: {
						label: string
						path:  "/etc/systemd/system/\(label).service"
						unit: strings.Join([
							"[Unit]",
							"Description=GitHub Actions Runner (\(_repo).\(name))",
							"After=network.target",
							"",
							"[Service]",
							"ExecStart=/bin/bash \(dir)/bin/runsvc.sh",
							"User=\(r.user)",
							"Group=\(setup.accounts[r.user].group)",
							"WorkingDirectory=\(dir)",
							"KillMode=process",
							"KillSignal=SIGTERM",
							"TimeoutStopSec=5min",
							"Nice=\(r.nice)",
							"Environment=ACTIONS_RUNNER_SVC=1",
							"Environment=HOME=\(_home)",
							for k, v in P.env {"Environment=\(k)=\(v)"},
							for k, v in r.env {"Environment=\(k)=\(v)"},
							"ReadOnlyPaths=\(dir)",
							"ReadWritePaths=\(dir)/\(work) \(dir)/_diag",
							if r.bindReadOnly != _|_ for b in r.bindReadOnly {"BindReadOnlyPaths=\(b)"},
							"NoNewPrivileges=yes",
							// Last: of two Environment= lines for one name, systemd keeps the later.
							"Environment=ACTIONS_RUNNER_HOOK_JOB_STARTED=\(_hookPath)",
							"",
							"[Install]",
							"WantedBy=multi-user.target",
							"",
						], "\n")
						sha256: hex.Encode(shalib.Sum256(unit))
					}
					files: [
						{path: _hookDir, owner: "root:root", mode: "755", what: "the hook's folder"},
						{path: _hookPath, owner: "root:root", mode: "755", what: "the job-started hook"},
						{path: service.path, owner: "root:root", mode: "644", what: "the systemd unit"},
						{path: dir, owner: "root:\(setup.accounts[r.user].group)", mode: "750", what: "the runner's folder, readable by its account's group alone"},
						{path: "\(dir)/\(work)", owner: "\(r.user):\(setup.accounts[r.user].group)", mode: "700", what: "the jobs' checkouts"},
						{path: "\(dir)/_diag", owner: "\(r.user):\(setup.accounts[r.user].group)", mode: "700", what: "the runner's logs"},
					]
				}

				// A runner with an account is a LaunchDaemon of the system's (root's plist, under
				// /Library/LaunchDaemons) run as that account, from its home.
				if P.service == "launchd" && r.user != "" {
					user:  r.user
					group: setup.accounts[r.user].group
					home:  _home
					// Where the applier's own agent for this runner was, folder and service: the runner
					// moves from there, and its folder is kept.
					previous: {
						dir: "\(P.home)/\(r.dir)"
						service: {label: _label, path: "\(P.home)/Library/LaunchAgents/\(_label).plist"}
					}
					_logs: "/Library/Logs/pronto-runners/\(service.label)"
					// What a trusted account's PATH finds first: root's copies of the tools its jobs may run.
					if _role == "trusted" {
						tools: {
							dir: _toolsDir
							gh:  setup.versions.gh[P._platform]
						}
					}
					service: {
						label: string
						path:  "/Library/LaunchDaemons/\(label).plist"
						plist: {
							Label: label
							ProgramArguments: ["/bin/bash", "\(dir)/bin/runsvc.sh"]
							WorkingDirectory:  dir
							RunAtLoad:         true
							StandardOutPath:   "\(_logs)/stdout.log"
							StandardErrorPath: "\(_logs)/stderr.log"
							EnvironmentVariables: {ACTIONS_RUNNER_SVC: "1", ACTIONS_RUNNER_HOOK_JOB_STARTED: _hookPath, HOME: _home, P.env, r.env}
							UserName:  r.user
							GroupName: group
							Nice:      r.nice
						}
						// The plist as launchd reads it, the text whose sha256 is checked before root installs it.
						xml: strings.Join([
							"<?xml version=\"1.0\" encoding=\"UTF-8\"?>",
							"<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">",
							"<plist version=\"1.0\">",
							"<dict>",
							"\t<key>Label</key><string>\((#Esc & {s: plist.Label}).out)</string>",
							"\t<key>ProgramArguments</key>",
							"\t<array>",
							for a in plist.ProgramArguments {"\t\t<string>\((#Esc & {s: a}).out)</string>"},
							"\t</array>",
							"\t<key>WorkingDirectory</key><string>\((#Esc & {s: plist.WorkingDirectory}).out)</string>",
							"\t<key>RunAtLoad</key><true/>",
							"\t<key>StandardOutPath</key><string>\((#Esc & {s: plist.StandardOutPath}).out)</string>",
							"\t<key>StandardErrorPath</key><string>\((#Esc & {s: plist.StandardErrorPath}).out)</string>",
							"\t<key>EnvironmentVariables</key>",
							"\t<dict>",
							for k, v in plist.EnvironmentVariables {"\t\t<key>\(k)</key><string>\((#Esc & {s: v}).out)</string>"},
							"\t</dict>",
							"\t<key>UserName</key><string>\((#Esc & {s: plist.UserName}).out)</string>",
							"\t<key>GroupName</key><string>\((#Esc & {s: plist.GroupName}).out)</string>",
							"\t<key>Nice</key><integer>\(plist.Nice)</integer>",
							"</dict>",
							"</plist>",
							"",
						], "\n")
						sha256: hex.Encode(shalib.Sum256(xml))
					}
					// What the apply puts in root's hands or the account's, with its owner and mode. The runner's
					// folder is root's but for the folders its jobs write, so its account cannot edit .env, .path
					// or bin/ to drop the hook; its listener only writes _work and _diag.
					files: [
						{path: _hookDir, owner: "root:wheel", mode: "755", what: "the hook's folder"},
						{path: _hookPath, owner: "root:wheel", mode: "755", what: "the job-started hook"},
						{path: service.path, owner: "root:wheel", mode: "644", what: "the LaunchDaemon"},
						{path: _logs, owner: "root:wheel", mode: "755", what: "the daemon's logs (launchd makes the files)"},
						{path: dir, owner: "root:\(setup.accounts[r.user].group)", mode: "750", what: "the runner's folder, readable by its account's group alone"},
						{path: "\(dir)/\(work)", owner: "\(r.user):\(setup.accounts[r.user].group)", mode: "700", what: "the jobs' checkouts"},
						{path: "\(dir)/_diag", owner: "\(r.user):\(setup.accounts[r.user].group)", mode: "700", what: "the runner's logs"},
						if _role == "trusted" {
							{path: _toolsDir, owner: "root:wheel", mode: "755", what: "the trusted PATH: \(strings.Join(setup.trustedTools, ", ")); gh pinned (versions.gh), the rest the system's"}
						},
					]
				}

			}
		}}
	}
}
