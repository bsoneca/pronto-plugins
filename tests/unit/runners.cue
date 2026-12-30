// runners' rules (../../runners/plan.js) on the plans they were written for.
package unit

import (
	rn "github.com/bsoneca/pronto-plugins/runners"
	"crypto/sha256"
	"encoding/hex"
	"strings"
)

_runnersPlan: {
	context:         *"colima-arc" | string
	runnerNamespace: "arc-runners"
	secret: {name: "gha-token", kind: *"pat" | "app"}
	colima?: {profile: "arc"}
	scaleSets: [string]: {githubConfigUrl: string}
}
_mac: _runnersPlan & {
	colima: profile: "arc"
	scaleSets: {
		"pronto-arc": githubConfigUrl: "https://github.com/bsoneca/pronto"
		"shop-arc": githubConfigUrl:    "https://github.com/acme/shop"
	}
}
_remote: _runnersPlan & {context: "k3s-hetzner", scaleSets: "all": githubConfigUrl: "https://github.com/acme-org"}
_host: host: {
	"pronto-mac": {url: "https://github.com/bsoneca/pronto", api: "repos/bsoneca/pronto/actions/runners", dir: "/Users/check/actions-runners/pronto-mac", labels: ["pronto-mac"], work: "_work", path: "/Users/check/.deno/bin:/usr/bin:/bin"}
	"shop-mac": {url: "https://github.com/acme/shop", api: "repos/acme/shop/actions/runners", dir: "/Users/check/actions-runners/shop-mac", labels: ["shop-mac", "xcode"], work: "_work", path: "/Users/check/.deno/bin:/usr/bin:/bin"}
}
_ready: {installed: true, registration: *"current" | string, agent: true}
_found: {runner: {agentName: "pronto-mac", gitHubUrl: "https://github.com/bsoneca/pronto", workFolder: "_work", agentId: 7}, path: "/Users/check/.deno/bin:/usr/bin:/bin\n", labels: ["self-hosted", "macOS", "ARM64", "pronto-mac"]}

cases: {
	"a Colima setup starts its VM first, only when it is not running": {suite: "runners", steps: [
		{call: "runners.steps", args: [_mac, {vm: false, releases: [], secret: true}]},
		{map: {get: "do"}, expect: ["start-vm", "controller", "buildkit", "namespace", "scale-set", "scale-set"]},
		{call: "runners.steps", args: [_mac, {vm: true, releases: [], secret: true}]},
		{map: {get: "do"}, expect: ["controller", "buildkit", "namespace", "scale-set", "scale-set"]},
	]}
	"a setup on a cluster it reaches starts nothing": {suite: "runners", steps: [
		{call: "runners.steps", args: [_remote, {vm: false, releases: [], secret: true}]},
		{map: {get: "do"}, expect: ["controller", "buildkit", "namespace", "scale-set"]},
	]}
	"without the secret an apply stops after BuildKit, before any scale set": {suite: "runners", steps: [
		{call: "runners.steps", args: [_mac, {vm: true, releases: ["pronto-arc"], secret: false}]},
		{map: {get: "do"}, expect: ["controller", "buildkit", "namespace", "need-secret"]},
	]}
	"each scale set is applied by name, and one the setup no longer names is removed": {suite: "runners", steps: [
		{call: "runners.steps", args: [_mac, {vm: true, releases: ["old-arc", "pronto-arc"], secret: true}]},
		{filter: "name"},
		{map: {pick: ["do", "name"]}, expect: [["scale-set", "pronto-arc"], ["scale-set", "shop-arc"], ["remove", "old-arc"]]},
	]}
	"the secret's help names every repository and never holds a value": {suite: "runners", steps: [
		{call: "runners.secretHelp", args: [_mac]},
		{keep: "pat"},
		{get: "0", matches: "bsoneca/pronto, acme/shop"},
		{use: "pat"},
		{get: "1", matches: "^read -rs t && kubectl --context colima-arc -n arc-runners create secret generic gha-token --from-literal=github_token=\"\\$t\"; unset t$"},
		{call: "runners.secretHelp", args: [_mac & {secret: kind: "app"}]},
		{get: "1", matches: "github_app_id=<id> .*github_app_private_key=<key.pem>$"},
	]}
	"a host runner is installed, registered and its agent loaded, each only when missing": {suite: "runners", steps: [
		{call: "runners.hostSteps", args: [_host, {}]},
		{map: {pick: ["do", "name"]}, expect: [["install", "pronto-mac"], ["register", "pronto-mac"], ["agent", "pronto-mac"], ["install", "shop-mac"], ["register", "shop-mac"], ["agent", "shop-mac"]]},
		{call: "runners.hostSteps", args: [_host, {"pronto-mac": _ready, "shop-mac": {installed: true, registration: "current", agent: false}}]},
		{map: {pick: ["do", "name"]}, expect: [["agent", "shop-mac"]]},
	]}
	"a host runner registered otherwise is unregistered, registered again and its agent reloaded": {suite: "runners", steps: [
		{call: "runners.hostSteps", args: [_host, {"pronto-mac": _ready & {registration: "stale"}, "shop-mac": _ready}]},
		{map: {pick: ["do", "name"]}, expect: [["unregister", "pronto-mac"], ["register", "pronto-mac"], ["agent", "pronto-mac"]]},
	]}
	"a host runner's registration is current only as the plan registers it": {suite: "runners", steps: [
		{call: "runners.registration", args: [_host, "pronto-mac", _found], expect: "current"},
		{call: "runners.registration", args: [_host, "pronto-mac", {runner: _found.runner, path: _found.path, labels: null}], expect: "current"},
		{call: "runners.registration", args: [_host, "pronto-mac", {runner: null, path: null, labels: null}], expect: "none"},
		{call: "runners.registration", args: [_host, "pronto-mac", {runner: _found.runner, path: "/usr/bin\n", labels: _found.labels}], expect: "stale"},
		{call: "runners.registration", args: [_host, "pronto-mac", {runner: _found.runner, path: _found.path, labels: ["self-hosted", "macOS"]}], expect: "stale"},
		{call: "runners.registration", args: [_host, "pronto-mac", {runner: {agentName: "pronto-mac", gitHubUrl: "https://github.com/bsoneca/pronto", workFolder: "work"}, path: _found.path, labels: null}], expect: "stale"},
	]}
	"a host runner registers with its labels and work folder, the token added only at the call": {suite: "runners", steps: [
		{call: "runners.registerArgs", args: [_host, "shop-mac"], expect: ["--unattended", "--url", "https://github.com/acme/shop", "--name", "shop-mac", "--labels", "shop-mac,xcode", "--work", "_work", "--replace"]},
		{call: "runners.registerHelp", args: [_host, "pronto-mac"]},
		{get: "1", matches: "^cd /Users/check/actions-runners/pronto-mac && gh api -X POST repos/bsoneca/pronto/actions/runners/registration-token --jq \\.token \\| \\( IFS= read -r ACTIONS_RUNNER_INPUT_TOKEN && export ACTIONS_RUNNER_INPUT_TOKEN && \\./config\\.sh --unattended .* \\)$"},
		{call: "runners.configCommand", args: [["remove"]]},
		{keep: "cmd"},
		{call: "probe.includes", args: ["$cmd", "--token"], expect: false, why: "the applier's runners' token is not an argument either"},
		{use: "cmd"},
		{get: "2", matches: "^IFS= read -r ACTIONS_RUNNER_INPUT_TOKEN && export ACTIONS_RUNNER_INPUT_TOKEN && exec \\./config\\.sh \"\\$@\"$"},
		{use: "cmd"},
		{get: "4", expect: "remove"},
	]}

	// A runner without a `user` is today's. The plans of the real setups (setups.cue) carry no account
	// field, their agents are under the applier's ~/Library/LaunchAgents, and none creates an account.
	"a runner without a user has no account, hook or previous in its plan": {suite: "runners", steps: [for n, h in _rnReal.host if h.user == _|_ if h.hook == _|_ {
		{call: "probe.lacksKeys", args: [h, ["user", "home", "previous", "hook", "tools", "files"]], expect: true}
	}]}
	"a runner without a user is a LaunchAgent of the applier's, with no hook in its environment": {suite: "runners", steps: [for n, h in _rnReal.host if h.user == _|_ if h.hook == _|_ {
		{call: "probe.includes", args: [h.service.path, "/Users/check/Library/LaunchAgents/"], expect: true}
	}, for n, h in _rnReal.host if h.user == _|_ if h.hook == _|_ {
		{call: "probe.lacksKeys", args: [h.service.plist.EnvironmentVariables, ["ACTIONS_RUNNER_HOOK_JOB_STARTED"]], expect: true}
	}]}
	"Studio's and aprende's release runner runs as pronto-cd-2 behind the cd.yml-at-main hook, with an age key of its own (PRONTO-2544)": {suite: "runners", steps: [
		{value: _rnReal.host["pronto-release-2"].user, expect: "pronto-cd-2"},
		{value: _rnReal.host["pronto-release-2"].service.path, expect: "/Library/LaunchDaemons/actions.runner.bsoneca-pronto.pronto-release-2.plist"},
		{call: "probe.includes", args: [_rnReal.host["pronto-release-2"].hook.text, "cd.yml@refs/heads/main|workflow_run"], expect: true},
		{value: [_rnReal.host["pronto-release-2b"].user, _rnReal.host["pronto-release-2b"].labels[0], _rnReal.host["pronto-release-2b"].service.path], expect: ["pronto-cd-2", "pronto-release-2", "/Library/LaunchDaemons/actions.runner.bsoneca-pronto.pronto-release-2b.plist"], why: "aprende's second instance: the account and label of pronto-release-2, a daemon and folder of its own (PRONTO-2544)"},
		{value: [for k in ["STACK_POOL", "STACK_HOLD_POOLS", "STACK_RELEASE_HOLD_POOLS", "PRONTO_CD_AGE_KEY_FILE", "DEVELOPER_DIR"] {_rnReal.host["pronto-release-2b"].service.plist.EnvironmentVariables[k] == _rnReal.host["pronto-release-2"].service.plist.EnvironmentVariables[k]}], expect: [true, true, true, true, true], why: "the same pool, hold lists and key file: one account"},
		{value: _rnReal.host["pronto-release-2"].service.plist.EnvironmentVariables.PRONTO_CD_AGE_KEY_FILE, expect: "/Users/pronto-cd-2/.config/pronto/cd-sops-age.key"},
		{value: _rnReal.host["pronto-release-2"].service.plist.UserName, expect: "pronto-cd-2"},
	]}
	"only cd's runners have accounts in the real setups: the planner and the release runner, each admitting cd.yml at main and nothing else (PRONTO-2540)": {suite: "runners", steps: [
		{call: "probe.lacksKeys", args: [rn.plans["bsoneca-mac-studio-apps"], ["accounts", "files"]], expect: true},
		{value: [for n, h in _rnReal.host if h.user != _|_ {n}], expect: ["pronto-release", "pronto-release-2", "pronto-release-2b", "pronto-plan"]},
		{value: [for a in rn.plans["bsoneca-mac"].accounts {a.login + ":" + a.role}], expect: ["pronto-cd-1:trusted", "pronto-cd-2:trusted", "pronto-cd-plan:trusted"]},
		{value: _rnReal.host["pronto-release"].path, expect: "/usr/local/pronto-cd-1/bin:/usr/bin:/bin"},
		{value: _rnReal.host["pronto-release"].service.plist.EnvironmentVariables.PRONTO_CD_AGE_KEY_FILE, expect: "/Users/pronto-cd-1/.config/pronto/cd-sops-age.key"},
		{value: _rnReal.host["pronto-release-2"].service.plist.EnvironmentVariables.PRONTO_CD_AGE_KEY_FILE != _rnReal.host["pronto-release"].service.plist.EnvironmentVariables.PRONTO_CD_AGE_KEY_FILE, expect: true},
		{value: _rnReal.host["pronto-plan"].path, expect: "/usr/local/pronto-cd-plan/bin:/usr/bin:/bin"},
		{value: [for n, h in _rnReal.host if h.user != _|_ {h.hook.text}]},
		{map: {call: "probe.includes", args: ["$", "cd.yml@refs/heads/main|workflow_run"]}, expect: [true, true, true, true]},
	]}
	"each release runner reads bruno's pool and the other release account's for holds, in lists of path:uid (PRONTO-2701, PRONTO-2544)": {suite: "runners", steps: [
		{value: _rnReal.host["pronto-release"].service.plist.EnvironmentVariables.STACK_RELEASE_HOLD_POOLS, expect: "/tmp/pronto-stacks:501,/Library/pronto-pools/pronto-cd-2:522"},
		{value: _rnReal.host["pronto-release-2"].service.plist.EnvironmentVariables.STACK_RELEASE_HOLD_POOLS, expect: "/tmp/pronto-stacks:501,/Library/pronto-pools/pronto-cd-1:521"},
		{value: _rnReal.host["pronto-release"].service.plist.EnvironmentVariables.STACK_HOLD_POOLS == _rnReal.host["pronto-release"].service.plist.EnvironmentVariables.STACK_RELEASE_HOLD_POOLS, expect: true},
		{value: _rnReal.host["pronto-release-2"].service.plist.EnvironmentVariables.STACK_HOLD_POOLS == _rnReal.host["pronto-release-2"].service.plist.EnvironmentVariables.STACK_RELEASE_HOLD_POOLS, expect: true},
		// Not its own pool (slot.ts refuses its own uid), and each pool is root's, named after its account.
		{value: _rnReal.host["pronto-release"].service.plist.EnvironmentVariables.STACK_POOL, expect: "/Library/pronto-pools/pronto-cd-1"},
		{value: _rnReal.host["pronto-release-2"].service.plist.EnvironmentVariables.STACK_POOL, expect: "/Library/pronto-pools/pronto-cd-2"},
		{call: "probe.includes", args: [_rnReal.host["pronto-release"].service.plist.EnvironmentVariables.STACK_HOLD_POOLS, "pronto-cd-1"], expect: false},
		{call: "probe.includes", args: [_rnReal.host["pronto-release-2"].service.plist.EnvironmentVariables.STACK_HOLD_POOLS, "pronto-cd-2"], expect: false},
		// No other runner reads a release list: the planner takes none, and a pr runner's code never names a release pool.
		{call: "probe.lacksKeys", args: [_rnReal.host["pronto-plan"].service.plist.EnvironmentVariables, ["STACK_RELEASE_HOLD_POOLS", "STACK_HOLD_POOLS"]], expect: true},
		{call: "probe.lacksKeys", args: [_rnReal.setup.prEnv, ["STACK_RELEASE_HOLD_POOLS"]], expect: true},
	]}
	"the real setup names the applier's own account, so the probe keeps a pr account out of it": {suite: "runners", steps: [
		{value: rn.plans["bsoneca-mac"].setup.accounts.bruno},
		{keep: "bruno"},
		{get: "role", expect: "owner"},
		{use: "bruno"},
		{get: "existing", expect: true},
	]}
	"a pr runner's daemon carries the probe hook and the setup's pr environment": {suite: "runners", steps: [
		{value: _rnAcc.host["shop-pr"].service.plist},
		{keep: "plist"},
		{get: "UserName", expect: "ci-pr"},
		{use: "plist"},
		{get: "GroupName", expect: "ci-pr"},
		{use: "plist"},
		{get: "WorkingDirectory", expect: "/Library/Application Support/pronto-runners/shop-pr/runner"},
		{use: "plist"},
		{get: "EnvironmentVariables", holds: {
			ACTIONS_RUNNER_HOOK_JOB_STARTED: "/Library/Application Support/pronto-runners/shop-pr/job-started.sh"
			STACK_POOL:                      "/tmp/pronto-stacks-ci-pr"
			STACK_HOLD_POOLS:                "/tmp/pronto-stacks:501"
			MISE_SHARED_INSTALL_DIRS:        "/Users/Shared/pronto/mise/installs"
			HOME:                            "/Users/ci-pr"
			STACK_PORT_BASE:                 "41000"
			STACK_SLOTS:                     "10"
		}},
	]}
	"a trusted account's PATH has no folder but root's, and its daemon names its admits hook": {suite: "runners", steps: [
		{value: _rnAcc.host["shop-trusted"].path, expect: "/usr/local/ci-trusted/bin:/usr/bin:/bin"},
		{value: _rnAcc.host["shop-trusted"].service.path, expect: "/Library/LaunchDaemons/actions.runner.acme-shop.shop-trusted.plist"},
		{value: _rnAcc.host["shop-trusted"].service.plist.EnvironmentVariables.ACTIONS_RUNNER_HOOK_JOB_STARTED, expect: "/Library/Application Support/pronto-runners/shop-trusted/job-started.sh"},
		{call: "probe.includes", args: [_rnAcc.host["shop-pr"].path, "/opt/homebrew/bin"], expect: true, why: "a pr account keeps the usual PATH"},
	]}
	"the probe names every other account's home, from the accounts, and the paths and groups the setup lists": {suite: "runners", steps: [
		{call: "probe.holdsEach", args: [_rnAcc.host["shop-pr"].hook.text, [
			"ls \"/Users/ci-trusted\" >/dev/null 2>&1",
			"ls \"/Users/check\" >/dev/null 2>&1",
			"[ -w \"/opt/homebrew/bin\" ]",
			"[ -w \"/Users/Shared/pronto/mise\" ]",
			"[ -w \"/Library/LaunchDaemons\" ]",
			"[ -w \"/Library/Application Support/pronto-runners\" ]",
			"admin|studio) fail",
			"security find-generic-password -s gh:github.com",
			"\"$HOME/.config/gh/hosts.yml\" \"$HOME/.config/gcloud/credentials.db\" \"$HOME/.git-credentials\" \"$HOME/.codex/auth.json\" \"$HOME/.codex\" \"$HOME\"/.ssh/id_*",
			"*TOKEN*|*SECRET*",
		]], expect: [true, true, true, true, true, true, true, true, true, true]},
		{call: "probe.includes", args: [_rnAcc.host["shop-pr"].hook.text, "ls \"/Users/ci-pr\""], expect: false, why: "its own home is not probed as another's"},
	]}
	"the generated hooks are bash, and the probe refuses any account but its own before it looks at anything": {suite: "runners", steps: [
		{call: "probe.bashSyntax", args: [_rnAcc.host["shop-pr"].hook.text], expect: 0},
		{call: "probe.bashSyntax", args: [_rnAcc.host["shop-trusted"].hook.text], expect: 0},
		{call: "probe.bashSyntax", args: [_rnAcc.host["shop-agent"].hook.text], expect: 0},
		{call: "probe.runHook", args: [_rnAcc.host["shop-pr"].hook.text]},
		{keep: "ran"},
		{get: "code", expect: 1},
		{use: "ran"},
		{get: "said", matches: "^runner shop-pr refuses: wrong account$"},
	]}
	"the accounts to create, and the files that are root's with their owner and mode": {suite: "runners", steps: [
		{value: _rnAcc.accounts},
		{map: {pick: ["login", "role", "home", "mode", "hidden", "password"]}, expect: [
			["ci-pr", "pr", "/Users/ci-pr", "700", true, false],
			["ci-trusted", "trusted", "/Users/ci-trusted", "700", true, false],
		]},
		{value: _rnAcc.accounts},
		{map: {pick: ["login", "group"]}, expect: [["ci-pr", "ci-pr"], ["ci-trusted", "ci-trusted"]
		]},
		{value: [for f in _rnAcc.files if f.runner == "shop-trusted" {[f.path, f.owner, f.mode]}]},
		{keep: "files"},
		{get: "1", expect: ["/Library/Application Support/pronto-runners/shop-trusted/job-started.sh", "root:wheel", "755"]},
		{use: "files"},
		{get: "2", expect: ["/Library/LaunchDaemons/actions.runner.acme-shop.shop-trusted.plist", "root:wheel", "644"]},
		{use: "files"},
		{get: "3", expect: ["/Library/Logs/pronto-runners/actions.runner.acme-shop.shop-trusted", "root:wheel", "755"]},
		{use: "files"},
		{get: "4", expect: ["/Library/Application Support/pronto-runners/shop-trusted/runner", "root:ci-trusted", "750"]},
		{use: "files"},
		{get: "5", expect: ["/Library/Application Support/pronto-runners/shop-trusted/runner/_work", "ci-trusted:ci-trusted", "700"]},
		{use: "files"},
		{get: "7", expect: ["/usr/local/ci-trusted/bin", "root:wheel", "755"]},
	]}
	"an account's uids are chosen once, in order, never twice and never one the machine has": {suite: "runners", steps: [
		{call: "runners.allocateUids", args: [[{login: "a"}, {login: "b"}, {login: "c"}], [510, 512]], expect: {a: 511, b: 513, c: 514}},
		{call: "runners.allocateUids", args: [[{login: "a"}, {login: "b"}], [510], [511, 512]], expect: {a: 513, b: 514}, why: "a gid the machine has is not taken either"},
		{call: "runners.allocateUids", args: [[{login: "a"}, {login: "b", uid: 521}, {login: "c"}], [510]], expect: {a: 511, b: 521, c: 512}, why: "a pinned uid is kept, and the others never take it"},
		{call: "runners.allocateUids", args: [[{login: "a", uid: 521}], [510, 521]], throws: "a: uid 521 is taken on this machine", why: "a pinned uid the machine has is refused, not moved"},
		{call: "runners.allocateUids", args: [[{login: "a", uid: 521}, {login: "b"}], [510, 521], [], 510, {a: 521}], expect: {a: 521, b: 511}, why: "H3: a later apply: the account that holds its pinned uid is kept, not refused, and nobody else takes it"},
		{call: "runners.allocateUids", args: [[{login: "a", uid: 521}], [510, 530], [], 510, {a: 530}], throws: "a: the machine's account has uid 530, not the pinned 521", why: "an existing account with another uid than the pinned one is an error, not a silent move"},
		{call: "runners.allocateUids", args: [_rnAcc.accounts, [510]]},
		{keep: "uids"},
		{call: "runners.stepCommands", args: [_rnAcc, "shop-pr", "account", {uids: "$uids", stage: "/s"}]},
		{map: {call: "runners.shell", args: ["$"]}},
		{keep: "pr"},
		{get: "3", expect: "/usr/bin/sudo -n /usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin /usr/bin/dscl . -create /Groups/ci-pr PrimaryGroupID 511"},
		{use: "pr"},
		{get: "8", expect: "/usr/bin/sudo -n /usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin /usr/bin/dscl . -create /Users/ci-pr UniqueID 511"},
		{use: "pr"},
		{get: "9", expect: "/usr/bin/sudo -n /usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin /usr/bin/dscl . -create /Users/ci-pr PrimaryGroupID 511"},
		{call: "runners.stepCommands", args: [_rnAcc, "shop-trusted", "account", {uids: "$uids", stage: "/s"}]},
		{map: {call: "runners.shell", args: ["$"]}},
		{get: "8", expect: "/usr/bin/sudo -n /usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin /usr/bin/dscl . -create /Users/ci-trusted UniqueID 512"},
	]}

	// What an account's steps do, the commands plan.js builds, run (with sudo -n) or printed as they are.
	"an account's runner is registered with its token on stdin, never in an argument, and told not to update itself": {suite: "runners", steps: [
		{call: "runners.stepCommands", args: [_rnAcc, "shop-pr", "register-as", {}]},
		{keep: "reg"},
		{map: {get: "argv"}},
		{keep: "argv"},
		{call: "probe.includes", args: ["$argv", "--token"], expect: false},
		{call: "probe.includes", args: ["$argv", "--disableupdate"], expect: true},
		{use: "reg"},
		{map: {get: "token"}, expect: [null, null, null, null, true]},
		{use: "reg"},
		{map: {call: "runners.shell", args: ["$"]}},
		{keep: "regsh"},
		{get: "0", expect: "/usr/bin/sudo -n /usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin /bin/launchctl bootout system/actions.runner.acme-shop.shop-pr || true", why: "its daemon is out again right before it registers"},
		{use: "regsh"},
		{get: "1", matches: "kill -KILL -1.* ci-pr$", why: "the account is checked quiet again"},
		{use: "regsh"},
		{get: "2", matches: "launchctl print \"system/\\$0\""},
		{use: "regsh"},
		{get: "3", matches: "launchctl print \"user/\\$u\"[\\s\\S]* ci-pr$"},
		{use: "regsh"},
		{get: "4", matches: "^printf '%s\\\\n' \"\\$t\" \\| /usr/bin/sudo -n -u ci-pr -H /usr/bin/env PATH=/usr/bin:/bin:/usr/sbin:/sbin /bin/sh -c 'cd \"\\$0\" && IFS= read -r ACTIONS_RUNNER_INPUT_TOKEN && export ACTIONS_RUNNER_INPUT_TOKEN && exec \\./config\\.sh \"\\$@\"' '/Library/Application Support/pronto-runners/shop-pr/runner' --unattended .* --disableupdate$"},
		{call: "runners.stepCommands", args: [_rnAcc, "shop-pr", "unregister-as", {}]},
		{map: {call: "runners.shell", args: ["$"]}},
		{get: "0", expect: "/usr/bin/sudo -n /usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin /bin/launchctl bootout system/actions.runner.acme-shop.shop-pr || true", why: "and before it unregisters"},
		{call: "runners.stepCommands", args: [_rnAcc, "shop-pr", "unregister-as", {}]},
		{map: {call: "runners.shell", args: ["$"]}},
		{get: "1", matches: "kill -KILL -1.* ci-pr$"},
		{call: "runners.stepCommands", args: [_rnAcc, "shop-pr", "unregister-as", {}]},
		{map: {get: "argv"}},
		{keep: "argv"},
		{call: "probe.includes", args: ["$argv", "--token"], expect: false},
		{call: "probe.includes", args: ["$argv", "PATH=/usr/bin:/bin:/usr/sbin:/sbin"], expect: true, why: "config.sh runs with the system's PATH, never the runner's own (its home's folders are the account's)"},
		{call: "probe.includes", args: ["$argv", "PATH=" + _rnAcc.host["shop-pr"].path], expect: false},
	]}
	"an account's runner folder is root's but the folders its jobs write: the account is quiesced, nothing is granted before the tree has passed, the folder's final chown is last": {suite: "runners", steps: [
		{call: "runners.stepCommands", args: [_rnAcc, "shop-pr", "lock", {}]},
		{map: {call: "runners.shell", args: ["$"]}},
		{keep: "lock"},
		{get: "0", expect: "/usr/bin/sudo -n /usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin /bin/launchctl bootout system/actions.runner.acme-shop.shop-pr || true"},
		{use: "lock"},
		{get: "1", expect: "/usr/bin/sudo -n /usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin /usr/bin/crontab -u ci-pr -r || true"},
		{use: "lock"},
		{get: "7", matches: "launchctl print \"user/\\$u\"[\\s\\S]* ci-pr$", why: "quiesce is 8 commands, all before any chown"},
		{use: "lock"},
		{get: "8", expect: "/usr/bin/sudo -n /usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin /usr/sbin/chown -h root:wheel '/Library/Application Support/pronto-runners/shop-pr/runner'"},
		{use: "lock"},
		{get: "9", expect: "/usr/bin/sudo -n /usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin /bin/chmod 700 '/Library/Application Support/pronto-runners/shop-pr/runner'"},
		{use: "lock"},
		{get: "10", matches: "holds a mount point[\\s\\S]*more than one link[\\s\\S]* '/Library/Application Support/pronto-runners/shop-pr/runner' _work$", why: "mounts, names and hard links are looked at before a chown could reach through one"},
		{use: "lock"},
		{get: "11", expect: "/usr/bin/sudo -n /usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin /bin/chmod -N '/Library/Application Support/pronto-runners/shop-pr/runner'", why: "no ACL survives the lock"},
		{use: "lock"},
		{get: "12", expect: "/usr/bin/sudo -n /usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin /usr/bin/chflags -h 0 '/Library/Application Support/pronto-runners/shop-pr/runner'"},
		{use: "lock"},
		{get: "13", expect: "/usr/bin/sudo -n /usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin /usr/bin/find '/Library/Application Support/pronto-runners/shop-pr/runner' -mindepth 1 '(' -path '/Library/Application Support/pronto-runners/shop-pr/runner/_work' -o -path '/Library/Application Support/pronto-runners/shop-pr/runner/_diag' ')' -prune -o -exec chmod -h -N '{}' +"},
		{use: "lock"},
		{get: "14", expect: "/usr/bin/sudo -n /usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin /usr/bin/find '/Library/Application Support/pronto-runners/shop-pr/runner' -mindepth 1 '(' -path '/Library/Application Support/pronto-runners/shop-pr/runner/_work' -o -path '/Library/Application Support/pronto-runners/shop-pr/runner/_diag' ')' -prune -o -exec chflags -h 0 '{}' +"},
		{use: "lock"},
		{get: "15", matches: "still has an ACL[\\s\\S]* '/Library/Application Support/pronto-runners/shop-pr/runner' _work$", why: "and none is left"},
		{use: "lock"},
		{get: "16", expect: "/usr/bin/sudo -n /usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin /usr/bin/find '/Library/Application Support/pronto-runners/shop-pr/runner' -mindepth 1 -maxdepth 1 '!' -name _work '!' -name _diag -exec chown -h -R root:wheel '{}' +"},
		{use: "lock"},
		{get: "17", expect: "/usr/bin/sudo -n /usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin /usr/bin/find '/Library/Application Support/pronto-runners/shop-pr/runner' -mindepth 1 -maxdepth 1 '!' -name _work '!' -name _diag -exec chmod -R go-rwx,ug-s '{}' +"},
		{use: "lock"},
		{get: "18", matches: "^/usr/bin/sudo -n /usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin /bin/sh -c 'for d in .* rm -f .*_work' '.*_diag'$"},
		{use: "lock"},
		{get: "19", matches: "^/usr/bin/sudo -n /usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin /bin/sh -c 'r=\\$0; w=\\$1; m=\\$2[\\s\\S]*mtree[\\s\\S]* '/Library/Application Support/pronto-runners/shop-pr/runner' _work '/Library/Application Support/pronto-runners/shop-pr/tree\\.mtree'$"},
		{use: "lock"},
		{get: "20", matches: "^/usr/bin/sudo -n /usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin /bin/sh -c 'umask 077 && cd \"\\$0\" && rm -f \\.path && printf \"%s.n\" \"\\$1\" > \\.path' '/Library/Application Support/pronto-runners/shop-pr/runner' /Users/ci-pr/\\.deno/bin:\\S+$", why: "root writes .path itself"},
		{use: "lock"},
		{get: "21", matches: "^/usr/bin/sudo -n /usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin /bin/sh -c 'cd \"\\$0\"[\\s\\S]*\\.env[\\s\\S]* '/Library/Application Support/pronto-runners/shop-pr/runner' /Users/ci-pr/\\.deno/bin:\\S+$"},
		{use: "lock"},
		{get: "22", expect: "/usr/bin/sudo -n /usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin /usr/bin/find '/Library/Application Support/pronto-runners/shop-pr/runner' -mindepth 1 -maxdepth 1 '!' -name _work '!' -name _diag -exec chown -h -R root:ci-pr '{}' +", why: "the group gets nothing before CLEAN has passed"},
		{use: "lock"},
		{get: "23", expect: "/usr/bin/sudo -n /usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin /usr/bin/find '/Library/Application Support/pronto-runners/shop-pr/runner' -mindepth 1 -maxdepth 1 '!' -name _work '!' -name _diag -exec chmod -R g+rX '{}' +"},
		{use: "lock"},
		{get: "24", matches: "^/usr/bin/sudo -n /usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin /bin/sh -c 'u=\\$0; g=\\$1;.*mkdir -m 700 \"\\$d\".*chown -h \"\\$u:\\$g\" \"\\$d\".*' ci-pr ci-pr '/Library/Application Support/pronto-runners/shop-pr/runner/_work' '/Library/Application Support/pronto-runners/shop-pr/runner/_diag'$", why: "_work and _diag are made by root with a plain mkdir while the folder is root's 700, then chowned"},
		{use: "lock"},
		{get: "25", expect: "/usr/bin/sudo -n /usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin /bin/chmod 750 '/Library/Application Support/pronto-runners/shop-pr/runner'"},
		{use: "lock"},
		{get: "26", expect: "/usr/bin/sudo -n /usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin /usr/sbin/chown -h root:ci-pr '/Library/Application Support/pronto-runners/shop-pr/runner'", why: "the folder's final chown is last"},
		{call: "probe.includes", args: ["$lock", "/usr/bin/sudo -n /usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin /usr/sbin/chown -h ci-pr:ci-pr '/Library/Application Support/pronto-runners/shop-pr/runner'"], expect: false, why: "the folder is never the account's in a lock"},
		{call: "probe.includes", args: ["$lock", "/usr/bin/sudo -n /usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin /bin/chmod -R g+rX,go-w,o-rwx '{}' +"], expect: false},
		{call: "probe.includes", args: ["$lock", "/usr/bin/sudo -n -u ci-pr -H mkdir -p -m 700 '/Library/Application Support/pronto-runners/shop-pr/runner/_work' '/Library/Application Support/pronto-runners/shop-pr/runner/_diag'"], expect: false},
	]}
	"unlocking quiesces the account, then chowns what is in the folder by name and the folder last, never into _work or _diag": {suite: "runners", steps: [
		{call: "runners.stepCommands", args: [_rnAcc, "shop-pr", "unlock", {}]},
		{map: {call: "runners.shell", args: ["$"]}},
		{keep: "unlock"},
		{get: "0", expect: "/usr/bin/sudo -n /usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin /bin/launchctl bootout system/actions.runner.acme-shop.shop-pr || true"},
		{use: "unlock"},
		{get: "1", expect: "/usr/bin/sudo -n /usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin /usr/bin/crontab -u ci-pr -r || true"},
		{use: "unlock"},
		{get: "5", matches: "kill -KILL -1.* ci-pr$"},
		{use: "unlock"},
		{get: "7", matches: "launchctl print \"user/\\$u\""},
		{use: "unlock"},
		{get: "8", matches: "holds a mount point", why: "mounts, names and hard links are looked at after the quiesce and before any chown"},
		{use: "unlock"},
		{get: "9", expect: "/usr/bin/sudo -n /usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin /bin/chmod -N '/Library/Application Support/pronto-runners/shop-pr/runner'"},
		{use: "unlock"},
		{get: "13", matches: "still has an ACL"},
		{use: "unlock"},
		{get: "14", expect: "/usr/bin/sudo -n /usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin /usr/bin/find '/Library/Application Support/pronto-runners/shop-pr/runner' -mindepth 1 -maxdepth 1 '!' -name _work '!' -name _diag -exec chown -h -R ci-pr:ci-pr '{}' +", why: "the first chown comes after the quiesce, and is the subtree's"},
		{use: "unlock"},
		{get: "15", expect: "/usr/bin/sudo -n /usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin /usr/sbin/chown -h ci-pr:ci-pr '/Library/Application Support/pronto-runners/shop-pr/runner'", why: "the folder last"},
	]}
	"quiesce boots out the account's user and gui domains and proves them empty, kills its processes until none is left, and the daemon must be out of launchd": {suite: "runners", steps: [
		{call: "runners.stepCommands", args: [_rnAcc, "shop-pr", "lock", {}]},
		{map: {call: "runners.shell", args: ["$"]}},
		{keep: "text"},
		{get: "2", matches: "^/usr/bin/sudo -n /usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin /bin/sh -c 'launchctl bootout \"\\$1/\\$\\(id -u \"\\$0\"\\)\"' ci-pr user \\|\\| true$"},
		{use: "text"},
		{get: "3", matches: "^/usr/bin/sudo -n /usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin /bin/sh -c 'launchctl bootout \"\\$1/\\$\\(id -u \"\\$0\"\\)\"' ci-pr gui \\|\\| true$"},
		{use: "text"},
		{get: "4", matches: "/usr/lib/cron/jobs.* -user \"\\$0\" .* ci-pr$", why: "the account's at jobs are removed"},
		{call: "runners.stepCommands", args: [_rnAcc, "shop-pr", "lock", {}]},
		{map: {get: "argv"}},
		{keep: "lock"},
		{get: "2"},
		{keep: "boot"},
		{call: "probe.runCommand", args: ["$boot", {bin: {launchctl: "echo \"$@\" >&2", id: "echo 501"}}]},
		{get: "said", expect: "bootout user/501"},
		{use: "lock"},
		{get: "5"},
		{keep: "reap"},
		{call: "probe.runCommand", args: ["$reap", {bin: {pgrep: "exit 1", sudo: "exit 1", sleep: "exit 0"}}]},
		{get: "code", expect: 0, why: "nothing of the account running"},
		{call: "probe.runCommand", args: ["$reap", {bin: {pgrep: "[ -e \"$0.n\" ] && exit 1; : > \"$0.n\"; exit 0", sudo: "exit 0", sleep: "exit 0"}}]},
		{get: "code", expect: 0, why: "one left over: killed, and gone at the next look"},
		{call: "probe.runCommand", args: ["$reap", {bin: {pgrep: "exit 0", sudo: "exit 0", sleep: "exit 0"}}]},
		{keep: "ran"},
		{get: "code", expect: 1, why: "a process that survives the third kill fails the lock"},
		{use: "ran"},
		{get: "said", expect: "ci-pr still has processes"},
		{call: "probe.runCommand", args: ["$reap", {bin: {pgrep: "exit 2", sudo: "exit 0", sleep: "exit 0"}}]},
		{keep: "ran"},
		{get: "code", expect: 1, why: "a pgrep that fails is not 'nothing running'"},
		{use: "ran"},
		{get: "said", expect: "pgrep failed (2)"},
		{use: "lock"},
		{get: "6"},
		{keep: "gone"},
		{call: "probe.runCommand", args: ["$gone", {bin: launchctl: "exit 113"}]},
		{get: "code", expect: 0, why: "launchd no longer has it"},
		{call: "probe.runCommand", args: ["$gone", {bin: launchctl: "exit 0"}]},
		{keep: "ran"},
		{get: "code", expect: 1, why: "a bootout that did not take"},
		{use: "ran"},
		{get: "said", expect: "system/actions.runner.acme-shop.shop-pr is still loaded"},
		{use: "lock"},
		{get: "7"},
		{keep: "user"},
		{call: "probe.runCommand", args: ["$user", {bin: {id: "echo 501", launchctl: "exit 113"}}]},
		{get: "code", expect: 0, why: "no user domain"},
		{call: "probe.runCommand", args: ["$user", {bin: {id: "echo 501", launchctl: "printf 'user/501 = {\\n\\ttype = user\\n\\tservices = {\\n\\t}\\n\\tendpoints = {\\n\\t\\tcom.example.endpoint\\n\\t}\\n}\\n'"}}]},
		{get: "code", expect: 0, why: "a services block that is empty (another block's lines are not services)"},
		{call: "probe.runCommand", args: ["$user", {bin: {id: "echo 501", launchctl: "printf 'user/501 = {\\n\\ttype = user\\n\\tservices = {\\n\\t\\t     0  -9  _x\\n\\t\\t 12345  (pe)  0x2.app\\n\\t}\\n}\\n'"}}]},
		{keep: "ran"},
		{get: "code", expect: 1, why: "services of the account's that survive its bootout, as launchctl lists them (a _ label, a -9 and a (pe) status)"},
		{use: "ran"},
		{get: "said", matches: "user/501 still has services \\(2\\)"},
	]}
	"the lock holds the folder to the runner tarball's tree: a changed file, an extra file, a missing one and a re-pointed link are refused, the runner's own links and its state files are not": {suite: "runners", steps: [
		{call: "runners.stepCommands", args: [_rnAcc, "shop-pr", "lock", {}]},
		{map: {get: "argv"}},
		{get: "19"},
		{keep: "clean"},
		{call: "probe.runCommand", args: ["$clean", _rnCl]},
		{get: "code", expect: 0, why: "the runner's own node/bin/npm link is the tarball's"},
		{call: "probe.runCommand", args: ["$clean", _rnCl & {files: {"runner/.path": "p", "runner/.env": "LANG=C", "runner/.runner": "{}", "runner/.credentials": "c", "runner/.credentials_rsaparams": "c", "runner/_work/x": "w", "runner/_diag/log": "d"}}]},
		{get: "code", expect: 0, why: "the state config.sh writes, _work and _diag are not held to the tarball"},
		{call: "probe.runCommand", args: ["$clean", _rnCl & {files: "runner/bin/x": "y"}]},
		{keep: "ran"},
		{get: "code", expect: 1, why: "a changed byte"},
		{use: "ran"},
		{get: "said", matches: "x changed[\\s\\S]*not the runner tarball's"},
		{call: "probe.runCommand", args: ["$clean", _rnCl & {files: "runner/bin/extra": "y"}]},
		{keep: "ran"},
		{get: "code", expect: 1, why: "an extra file (mtree itself exits 0 for it)"},
		{use: "ran"},
		{get: "said", matches: "extra extra"},
		{call: "probe.runCommand", args: ["$clean", _rnCl & {links: "runner/evil": "/etc/passwd"}]},
		{keep: "ran"},
		{get: "code", expect: 1, why: "an extra link"},
		{use: "ran"},
		{get: "said", matches: "evil extra"},
		{call: "probe.runCommand", args: ["$clean", _rnCl & {files: "runner/bin/x": "x", links: "runner/bin/y": "../../etc"}]},
		{get: "code", expect: 1},
		{call: "probe.runCommand", args: ["$clean", {files: {"runner/bin/x": "x", "tree.mtree": _rnSpec}, replace: _rnRep}]},
		{keep: "ran"},
		{get: "code", expect: 1, why: "a missing link"},
		{use: "ran"},
		{get: "said", matches: "missing"},
		{call: "probe.runCommand", args: ["$clean", {files: "runner/bin/x": "x", links: "runner/externals/node20/bin/npm": "../../../../../etc", replace: _rnRep}]},
		{keep: "ran"},
		{get: "code", expect: 1, why: "no mtree recorded at install"},
		{use: "ran"},
		{get: "said", matches: "no mtree of the runner tarball"},
		{call: "probe.runCommand", args: ["$clean", _rnCl & {links: "runner/externals/node20/bin/npm": "../../../../../etc"}]},
		{keep: "ran"},
		{get: "code", expect: 1, why: "a link of the tarball's re-pointed"},
		{use: "ran"},
		{get: "said", matches: "link_ref expected"},
		{call: "probe.runCommand", args: ["$clean", _rnCl & {links: "runner/.path": "/etc/hosts"}]},
		{keep: "ran"},
		{get: "code", expect: 1, why: "a state file that is a link"},
		{use: "ran"},
		{get: "said", matches: "\\.path is not a plain file"},
		{call: "probe.runCommand", args: ["$clean", _rnCl & {files: "runner/.credentials/x": "c"}]},
		{get: "code", expect: 1, why: "a state file that is a folder"},
	]}
	"the lock refuses, before it changes anything, a mount point, a hard link, a tab or newline in a name or link, and a link into _work or _diag, and fails closed when find or stat fails": {suite: "runners", steps: [
		{call: "runners.stepCommands", args: [_rnAcc, "shop-pr", "lock", {}]},
		{map: {get: "argv"}},
		{get: "10"},
		{keep: "pre"},
		{call: "probe.runCommand", args: ["$pre", _rnCl]},
		{get: "code", expect: 0},
		{call: "probe.runCommand", args: ["$pre", {files: {"runner/bin/x": "x", "runner/_work/x": "x"}, hardlinks: "runner/_work/y": "runner/_work/x", links: {"runner/_work/inside": "/etc", "runner/_diag/l": "/etc"}, replace: _rnRep}]},
		{get: "code", expect: 0, why: "_work and _diag are the account's, not looked into"},
		{call: "probe.runCommand", args: ["$pre", {files: "runner/bin/x": "x", hardlinks: "runner/bin/y": "runner/bin/x", replace: _rnRep}]},
		{keep: "ran"},
		{get: "code", expect: 1},
		{use: "ran"},
		{get: "said", matches: "more than one link"},
		{call: "probe.runCommand", args: ["$pre", {bin: stat: "if [ \"$#\" -gt 3 ]; then printf '1\\n2\\n'; else echo 1; fi", files: "runner/bin/x": "x", replace: _rnRep}]},
		{keep: "ran"},
		{get: "code", expect: 1, why: "an entry on another device than the folder's (stat stubbed)"},
		{use: "ran"},
		{get: "said", matches: "holds a mount point"},
		{call: "probe.runCommand", args: ["$pre", {bin: stat: "case \"$3\" in */..) echo 2;; *) echo 1;; esac", files: "runner/bin/x": "x", replace: _rnRep}]},
		{keep: "ran"},
		{get: "code", expect: 1, why: "a mount on the folder itself: its device is not its parent's"},
		{use: "ran"},
		{get: "said", matches: "is a mount point"},
		{call: "probe.runCommand", args: ["$pre", {bin: stat: "echo 7", files: "runner/bin/x": "x", replace: _rnRep}]},
		{get: "code", expect: 0, why: "every entry on the folder's device"},
		{call: "probe.runCommand", args: ["$pre", {bin: stat: "exit 1", files: "runner/bin/x": "x", replace: _rnRep}]},
		{get: "code", expect: 1, why: "a stat that fails fails the lock"},
		{call: "probe.runCommand", args: ["$pre", {files: {"runner/a\tb/x": "x"}, replace: _rnRep}]},
		{keep: "ran"},
		{get: "code", expect: 1, why: "a tab in a folder name"},
		{use: "ran"},
		{get: "said", matches: "a tab or a newline"},
		{call: "probe.runCommand", args: ["$pre", {files: "runner/bin/x": "x", links: "runner/n\nl": "x", replace: _rnRep}]},
		{keep: "ran"},
		{get: "code", expect: 1, why: "a newline in a link's name"},
		{use: "ran"},
		{get: "said", matches: "a tab or a newline"},
		{call: "probe.runCommand", args: ["$pre", {files: "runner/bin/x": "x", links: "runner/nt": "a\nb", replace: _rnRep}]},
		{get: "code", expect: 1, why: "a newline in a link's target"},
		{call: "probe.runCommand", args: ["$pre", {files: "runner/bin/x": "x", links: "runner/externals/w": "../_work/x", replace: _rnRep}]},
		{keep: "ran"},
		{get: "code", expect: 1, why: "a link into _work"},
		{use: "ran"},
		{get: "said", matches: "reaches _work or _diag"},
		{call: "probe.runCommand", args: ["$pre", {files: "runner/bin/x": "x", links: "runner/externals/w": "../_diag/x", replace: _rnRep}]},
		{get: "code", expect: 1, why: "and into _diag"},
		{call: "probe.runCommand", args: ["$pre", {bin: find: "exit 1", files: "runner/bin/x": "x", replace: _rnRep}]},
		{get: "code", expect: 1, why: "a find that fails fails the lock"},
	]}
	"every step of a lock and an unlock that can run without root runs once on a scratch tree: the ACL and flag strip reaches the tree but not through a link, the finds are valid, the chmods land": {suite: "runners", steps: [
		{call: "runners.stepCommands", args: [_rnAcc, "shop-pr", "lock", {}]},
		{map: {get: "argv"}},
		{keep: "lock"},
		{get: "11"},
		{keep: "s11"},
		{use: "lock"},
		{get: "12"},
		{keep: "s12"},
		{use: "lock"},
		{get: "13"},
		{keep: "s13"},
		{use: "lock"},
		{get: "14"},
		{keep: "s14"},
		{use: "lock"},
		{get: "15"},
		{keep: "s15"},
		{use: "lock"},
		{get: "8"},
		{keep: "own"},
		{use: "lock"},
		{get: "9"},
		{keep: "m700"},
		{use: "lock"},
		{get: "16"},
		{keep: "chownwheel"},
		{use: "lock"},
		{get: "17"},
		{keep: "closed"},
		{use: "lock"},
		{get: "22"},
		{keep: "chowngroup"},
		{use: "lock"},
		{get: "23"},
		{keep: "grouped"},
		{use: "lock"},
		{get: "25"},
		{keep: "m750"},
		{use: "lock"},
		{get: "26"},
		{keep: "last"},
		{call: "probe.runCommand", args: ["$s15", _rnStrip & {then: []}]},
		{keep: "ran"},
		{get: "code", expect: 1, why: "the ACLs the account may have left are there to find"},
		{call: "probe.runCommand", args: ["$s11", _rnStrip & {then: ["$s12", "$s13", "$s14", "$s15", ["/bin/sh", "-c", "ls -le \"$0\" | grep -E '^ [0-9]+: ' >&2", "OUT"], ["/bin/sh", "-c", "ls -ledO \"$0\" | cut -c1 >&2", "LNK"]]}]},
		{keep: "ran"},
		{get: "code", expect: 0},
		{use: "ran"},
		{get: "then"},
		{keep: "then"},
		{get: "0.code", expect: 0},
		{use: "then"},
		{get: "1.code", expect: 0, why: "find recurses; each entry gets the non-recursive -h form"},
		{use: "then"},
		{get: "2.code", expect: 0, why: "and none is left in the tree"},
		{use: "then"},
		{get: "3.code", expect: 0},
		{use: "then"},
		{get: "4.said", matches: "0: group:everyone allow read", why: "the target of a link out of the tree keeps its ACL"},
		{use: "then"},
		{get: "5.said", expect: "l", why: "the link itself is a link, and untouched"},
		{call: "probe.runCommand", args: ["$s13", {bin: chmod: "exit 1", acls: ["runner/f"], files: "runner/f": "x", replace: _rnStrip.replace}]},
		{get: "code", expect: 1, why: "a chmod that fails fails the find, and the lock"},
		{call: "probe.runCommand", args: ["$s13", {files: {"runner/_work/w": "x", "runner/_diag/d": "x"}, acls: ["runner/_work/w", "runner/_diag/d"], then: [["/bin/sh", "-c", "ls -le \"$0\" \"$1\" | grep -E '^ [0-9]+: ' >&2", "WORK", "DIAG"]], replace: _rnStrip.replace & {WORK: "@tmp/runner/_work/w", DIAG: "@tmp/runner/_diag/d"}}]},
		{get: "then.0.said", matches: "0: group:everyone[\\s\\S]*0: group:everyone", why: "_work and _diag are the account's and are not touched"},
		{call: "probe.runCommand", args: ["$closed", {bin: chown: "exit 0", files: {"runner/bin/x": "x", "runner/_work/w": "w"}, then: [["/bin/sh", "-c", "chmod 666 \"$0\" \"$1\" && chmod 777 \"$2\"", "@tmp/runner/_work/w", "@tmp/runner/bin/x"]], replace: _rnStrip.replace}]},
		{get: "code", expect: 0, why: "find ... chmod -R go-rwx,ug-s is valid on this system"},
		{call: "probe.runCommand", args: ["$chownwheel", {bin: chown: "echo \"$@\" >&2", files: {"runner/bin/x": "x", "runner/_work/w": "w", "runner/.path": "p"}, replace: _rnStrip.replace}]},
		{keep: "ran"},
		{get: "code", expect: 0},
		{use: "ran"},
		{get: "said", matches: "^-h -R root:wheel (\\S+/runner/(bin|\\.path) ?){2}$", why: "the chown reaches what is in the folder by name"},
		{use: "ran"},
		{get: "said", matches: "^(?![\\s\\S]*_work)"},
		{call: "probe.runCommand", args: ["$chowngroup", {bin: chown: "echo \"$@\" >&2", files: {"runner/bin/x": "x", "runner/_work/w": "w"}, replace: _rnStrip.replace}]},
		{keep: "ran"},
		{get: "said", matches: "root:ci-pr"},
		{call: "probe.runCommand", args: ["$grouped", {files: {"runner/bin/x": "x", "runner/_work/w": "w"}, replace: _rnStrip.replace}]},
		{get: "code", expect: 0, why: "find ... chmod -R g+rX is valid"},
		{call: "probe.runCommand", args: ["$own", {bin: chown: "echo \"$@\" >&2", files: "runner/x": "x", replace: _rnStrip.replace}]},
		{keep: "ran"},
		{get: "code", expect: 0},
		{use: "ran"},
		{get: "said", matches: "-h root:wheel \\S+/runner$"},
		{call: "probe.runCommand", args: ["$m700", {files: "runner/x": "x", replace: _rnStrip.replace}]},
		{get: "code", expect: 0},
		{call: "probe.runCommand", args: ["$m750", {files: "runner/x": "x", replace: _rnStrip.replace}]},
		{get: "code", expect: 0},
		{call: "probe.runCommand", args: ["$last", {bin: chown: "echo \"$@\" >&2", files: "runner/x": "x", replace: _rnStrip.replace}]},
		{keep: "ran"},
		{get: "said", matches: "^-h root:ci-pr \\S+/runner$"},
		{call: "runners.stepCommands", args: [_rnAcc, "shop-pr", "unlock", {}]},
		{map: {get: "argv"}},
		{keep: "unlock"},
		{get: "14"},
		{keep: "uchown"},
		{call: "probe.runCommand", args: ["$uchown", {bin: chown: "echo \"$@\" >&2", files: {"runner/bin/x": "x", "runner/_work/w": "w"}, replace: _rnStrip.replace}]},
		{keep: "ran"},
		{get: "said", matches: "-h -R ci-pr:ci-pr \\S+/runner/bin"},
		{use: "unlock"},
		{get: "10"},
		{keep: "u10"},
		{call: "probe.runCommand", args: ["$u10", {files: {"runner/bin/x": "x", "runner/_work/w": "w"}, replace: _rnStrip.replace}]},
		{get: "code", expect: 0, why: "the unlock's strip is the lock's"},
	]}
	"the lock refuses a hard-linked FIFO as it does a file, and an ACL left on the tree; install-as starts by quiescing the account": {suite: "runners", steps: [
		{call: "runners.stepCommands", args: [_rnAcc, "shop-pr", "lock", {}]},
		{map: {get: "argv"}},
		{keep: "lock"},
		{get: "10"},
		{keep: "pre"},
		{call: "probe.runCommand", args: ["$pre", {fifos: ["runner/bin/p"], hardlinks: "runner/bin/q": "runner/bin/p", replace: _rnRep}]},
		{keep: "ran"},
		{get: "code", expect: 1, why: "a socket or a FIFO linked twice is not a regular file"},
		{use: "ran"},
		{get: "said", matches: "more than one link"},
		{call: "probe.runCommand", args: ["$pre", {fifos: ["runner/bin/p"], replace: _rnRep}]},
		{get: "code", expect: 0, why: "a FIFO linked once is only the tarball's check to make"},
		{use: "lock"},
		{get: "15"},
		{keep: "acl"},
		{call: "probe.runCommand", args: ["$acl", {bin: ls: "printf 'drwx------  2 u  g  64 Nov 20 d\\n 0: user:x allow list\\n'", files: "runner/bin/x": "x", replace: _rnRep}]},
		{keep: "ran"},
		{get: "code", expect: 1, why: "an ACL entry that is still there after the strip"},
		{use: "ran"},
		{get: "said", matches: "still has an ACL"},
		{call: "probe.runCommand", args: ["$acl", {bin: ls: "echo 'drwx------  2 u  g  64 Nov 20 d'", files: "runner/bin/x": "x", replace: _rnRep}]},
		{get: "code", expect: 0},
		{call: "probe.runCommand", args: ["$acl", {bin: find: "exit 1", files: "runner/bin/x": "x", replace: _rnRep}]},
		{get: "code", expect: 1, why: "a find that fails fails the lock"},
		{call: "runners.stepCommands", args: [_rnAcc, "shop-pr", "install-as", {stage: "/s"}]},
		{map: {call: "runners.shell", args: ["$"]}},
		{keep: "inst"},
		{get: "0", expect: "/usr/bin/sudo -n /usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin /bin/launchctl bootout system/actions.runner.acme-shop.shop-pr || true"},
		{use: "inst"},
		{get: "5", matches: "kill -KILL -1"},
		{use: "inst"},
		{get: "7", matches: "launchctl print \"user/\\$u\""},
		{use: "inst"},
		{get: "8", matches: "^/usr/bin/sudo -n /usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin /usr/bin/install -d -m 755 -o root -g wheel"},
	]}
	"the lock makes a symlinked _work again and root writes .path itself over whatever is there": {suite: "runners", steps: [
		{call: "runners.stepCommands", args: [_rnAcc, "shop-pr", "lock", {}]},
		{map: {get: "argv"}},
		{keep: "lock"},
		{get: "18"},
		{keep: "unlink"},
		{call: "probe.runCommand", args: ["$unlink", {links: "runner/_work": "/etc", replace: {"/Library/Application Support/pronto-runners/shop-pr/runner/_work": "@tmp/runner/_work", "/Library/Application Support/pronto-runners/shop-pr/runner/_diag": "@tmp/runner/_diag"}}]},
		{keep: "ran"},
		{get: "kept", expect: [false, false], why: "a symlinked _work is removed (and _diag, absent, stays absent)"},
		{use: "lock"},
		{get: "20"},
		{keep: "path"},
		{call: "probe.runCommand", args: ["$path", {files: "d/.path": "evil", replace: _rnEnvRep}]},
		{keep: "ran"},
		{get: "code", expect: 0},
		{use: "ran"},
		{get: "said", expect: ""},
		{call: "probe.runCommand", args: ["$path", {files: "d/x": "x", links: "d/.path": "x", replace: _rnEnvRep}]},
		{get: "code", expect: 0, why: "a .path that is a link is replaced, not followed"},
		{call: "probe.runCommand", args: ["$path", {bin: rm: "exit 1", files: "d/.path": "evil", replace: _rnEnvRep}]},
		{get: "code", expect: 1, why: "and written only once the old one is gone"},
	]}
	"the lock makes _work and _diag as root with a plain mkdir and chowns them; a symlink or a file there stops it": {suite: "runners", steps: [
		{call: "runners.stepCommands", args: [_rnAcc, "shop-pr", "lock", {}]},
		{map: {get: "argv"}},
		{get: "24"},
		{keep: "make"},
		{call: "probe.runCommand", args: ["$make", {bin: chown: "echo \"$@\" >&2", files: "runner/x": "", replace: _rnMk}]},
		{keep: "ran"},
		{get: "code", expect: 0},
		{use: "ran"},
		{get: "said", matches: "-h ci-pr:ci-pr \\S+/runner/_work\\s+-h ci-pr:ci-pr \\S+/runner/_diag"},
		{call: "probe.runCommand", args: ["$make", {bin: chown: "exit 0", files: {"runner/_work/keep": "x"}, replace: _rnMk}]},
		{get: "code", expect: 0, why: "a folder kept from an earlier lock is only chowned"},
		{call: "probe.runCommand", args: ["$make", {bin: chown: "exit 0", files: "runner/x": "", links: "runner/_work": "/etc", replace: _rnMk}]},
		{keep: "ran"},
		{get: "code", expect: 1},
		{use: "ran"},
		{get: "said", matches: "is a symlink"},
		{call: "probe.runCommand", args: ["$make", {bin: chown: "exit 0", files: "runner/_diag": "x", replace: _rnMk}]},
		{get: "code", expect: 1, why: "a file where the folder goes"},
	]}
	"the tree is the tarball's, recorded by root from the checked bytes as an mtree: an edited tarball, or one with a link into _work, records nothing": {suite: "runners", steps: [
		{call: "runners.stepCommands", args: [_rnAcc, "shop-pr", "install-as", {stage: "/s"}]},
		{map: {call: "runners.shell", args: ["$"]}},
		{get: "11", matches: "^/usr/bin/sudo -n /usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin /bin/sh -c 'set -e; t=\\$\\(mktemp\\); m=\\$\\(mktemp -d\\);[\\s\\S]*/usr/sbin/mtree -c -k type,sha256digest,link[\\s\\S]* [0-9a-f]{64} /s/runner\\.tar\\.gz '/Library/Application Support/pronto-runners/shop-pr/tree\\.mtree' _work$"},
		{call: "runners.stepCommands", args: [_rnAcc, "shop-pr", "install-as", {stage: "/s"}]},
		{map: {get: "argv"}},
		{get: "11"},
		{keep: "man"},
		{call: "probe.runCommand", args: ["$man", {bin: {tar: "mkdir -p \"$4/bin\" \"$4/externals/node20/bin\"; printf x > \"$4/bin/x\"; ln -s ../lib/npm-cli.js \"$4/externals/node20/bin/npm\"", mv: "grep -v '^#' \"$2\" >&2"}, files: staged: "TARBALL", replace: _rnManRep}]},
		{keep: "ran"},
		{get: "code", expect: 0},
		{use: "ran"},
		{get: "said", matches: "npm\\s+type=link link=\\.\\./lib/npm-cli\\.js"},
		{use: "ran"},
		{get: "said", matches: "sha256digest=\(_rnX)"},
		{call: "probe.runCommand", args: ["$man", {bin: {tar: "mkdir -p \"$4\"; ln -s ../_work/x \"$4/w\"", mv: "grep -v '^#' \"$2\" >&2"}, files: staged: "TARBALL", replace: _rnManRep}]},
		{get: "code", expect: 1, why: "a tarball with a link into _work records nothing"},
		{call: "probe.runCommand", args: ["$man", {bin: {tar: "exit 0", mv: "grep -v '^#' \"$2\" >&2"}, files: staged: "TARBALL-EDITED", replace: _rnManRep}]},
		{keep: "ran"},
		{get: "code", expect: 1},
		{use: "ran"},
		{get: "said", matches: "NOT match", why: "an edited tarball is refused before it is extracted"},
	]}
	"a lock holds the folder's .path to the plan's and its .env to nothing but a LANG, plain files only": {suite: "runners", steps: [
		{call: "runners.stepCommands", args: [_rnAcc, "shop-pr", "lock", {}]},
		{map: {get: "argv"}},
		{get: "21"},
		{keep: "env"},
		{call: "probe.runCommand", args: ["$env", {files: {"d/.path": _rnAcc.host["shop-pr"].path + "\n", "d/.env": ""}, replace: _rnEnvRep}]},
		{get: "code", expect: 0},
		{call: "probe.runCommand", args: ["$env", {files: {"d/.path": _rnAcc.host["shop-pr"].path + "\n", "d/.env": "LANG=en_US.UTF-8\n"}, replace: _rnEnvRep}]},
		{get: "code", expect: 0},
		{call: "probe.runCommand", args: ["$env", {files: {"d/.path": _rnAcc.host["shop-pr"].path + "\n"}, replace: _rnEnvRep}]},
		{get: "code", expect: 0, why: "no .env is none"},
		{call: "probe.runCommand", args: ["$env", {files: {"d/.path": _rnAcc.host["shop-pr"].path + "\n", "d/.env": "LANG=C\nACTIONS_RUNNER_HOOK_JOB_STARTED=/tmp/x\n"}, replace: _rnEnvRep}]},
		{keep: "ran"},
		{get: "code", expect: 1, why: "a hook variable the account put in .env"},
		{use: "ran"},
		{get: "said", matches: "ACTIONS_RUNNER_HOOK_JOB_STARTED=/tmp/x"},
		{call: "probe.runCommand", args: ["$env", {files: {"d/.path": "/tmp/evil:/usr/bin\n", "d/.env": ""}, replace: _rnEnvRep}]},
		{keep: "ran"},
		{get: "code", expect: 1, why: "a .path that is not the plan's"},
		{use: "ran"},
		{get: "said", matches: "is not the plan's PATH"},
		{call: "probe.runCommand", args: ["$env", {files: {"d/.env": ""}, links: "d/.path": "/etc/hosts", replace: _rnEnvRep}]},
		{get: "code", expect: 1, why: "a .path that is a link"},
		{call: "probe.runCommand", args: ["$env", {files: {"d/.path": _rnAcc.host["shop-pr"].path + "\n"}, links: "d/.env": "/etc/hosts", replace: _rnEnvRep}]},
		{get: "code", expect: 1, why: "a .env that is a link"},
	]}
	"gh is installed from the pin, checked as staged and as installed, and linked to nothing outside /usr/lib and /System; git and jq are not copied": {suite: "runners", steps: [
		{call: "runners.stepCommands", args: [_rnAcc, "shop-trusted", "tools", {stage: "/s"}]},
		{map: {call: "runners.shell", args: ["$"]}},
		{keep: "tools"},
		{get: "0", expect: "/usr/bin/sudo -n /usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin /usr/bin/install -d -m 755 -o root -g wheel /usr/local/ci-trusted /usr/local/ci-trusted/bin"},
		{use: "tools"},
		{get: "1", matches: "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb /s/gh$"},
		{use: "tools"},
		{get: "2", expect: "/usr/bin/sudo -n /usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin /usr/bin/install -m 755 -o root -g wheel /s/gh /usr/local/ci-trusted/bin/gh.new"},
		{use: "tools"},
		{get: "5", expect: "/usr/bin/sudo -n /usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin /bin/mv -f /usr/local/ci-trusted/bin/gh.new /usr/local/ci-trusted/bin/gh"},
		{call: "runners.stepCommands", args: [_rnAcc, "shop-trusted", "tools", {stage: "/s"}]},
		{map: {get: "argv"}},
		{keep: "argv"},
		{call: "probe.includes", args: ["$argv", "/opt/homebrew"], expect: false, why: "nothing is copied from a folder the applier can write"},
		{call: "probe.includes", args: ["$argv", "git"], expect: false},
	]}
	"a gh that links a library outside /usr/lib and /System is refused and removed": {suite: "runners", steps: [
		{call: "runners.stepCommands", args: [_rnAcc, "shop-trusted", "tools", {stage: "/s"}]},
		{map: {get: "argv"}},
		{get: "4"},
		{keep: "check"},
		{call: "probe.runCommand", args: ["$check", {bin: otool: _rnOtoolOk, files: gh: "x", replace: "/usr/local/ci-trusted/bin/gh.new": "@tmp/gh"}]},
		{keep: "ran"},
		{get: "code", expect: 0},
		{call: "probe.runCommand", args: ["$check", {bin: otool: _rnOtoolOk + " && printf \"\\t/opt/homebrew/lib/libintl.8.dylib (x)\\n\"", files: gh: "x", replace: "/usr/local/ci-trusted/bin/gh.new": "@tmp/gh"}]},
		{keep: "ran"},
		{get: "code", expect: 1},
		{use: "ran"},
		{get: "kept", expect: [false]},
		{use: "ran"},
		{get: "said", matches: "links /opt/homebrew/lib/libintl\\.8\\.dylib$"},
	]}
	"a file root installs is checked against the sha256 the plan renders, before and after, and an edited copy fails": {suite: "runners", steps: [
		{call: "runners.stepCommands", args: [_rnAcc, "shop-trusted", "hook", {stage: "/s"}]},
		{map: {get: "argv"}},
		{keep: "hook"},
		{get: "1"},
		{call: "probe.verifies", args: ["$", _rnAcc.host["shop-trusted"].hook.text], expect: 0},
		{use: "hook"},
		{get: "1"},
		{call: "probe.verifies", args: ["$", _rnAcc.host["shop-trusted"].hook.text + "# edited\n"], expect: 1},
		{use: "hook"},
		{get: "3"},
		{call: "probe.includes", args: ["$", "rm -f"], expect: true, why: "a file that fails the check after the install is removed"},
		{call: "runners.stepCommands", args: [_rnAcc, "shop-pr", "daemon", {stage: "/s"}]},
		{map: {get: "argv"}},
		{keep: "daemon"},
		{get: "2"},
		{call: "probe.verifies", args: ["$", _rnAcc.host["shop-pr"].service.xml], expect: 0},
		{use: "daemon"},
		{get: "2"},
		{call: "probe.verifies", args: ["$", _rnAcc.host["shop-pr"].service.xml + "<!-- edited -->\n"], expect: 1},
	]}
	"a daemon is bootstrapped after its files are checked, installed beside their place and renamed onto it": {suite: "runners", steps: [
		{call: "runners.stepCommands", args: [_rnAcc, "shop-pr", "daemon", {stage: "/s"}]},
		{map: {call: "runners.shell", args: ["$"]}},
		{keep: "daemon"},
		{get: "1", expect: "/usr/bin/sudo -n /usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin /usr/bin/install -d -m 755 -o root -g wheel /Library/Logs/pronto-runners/actions.runner.acme-shop.shop-pr"},
		{use: "daemon"},
		{get: "3", matches: "^/usr/bin/sudo -n /usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin /usr/bin/install -m 644 -o root -g wheel /s/plist /Library/LaunchDaemons/actions\\.runner\\.acme-shop\\.shop-pr\\.plist\\.new$"},
		{use: "daemon"},
		{get: "5", expect: "/usr/bin/sudo -n /usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin /bin/mv -f /Library/LaunchDaemons/actions.runner.acme-shop.shop-pr.plist.new /Library/LaunchDaemons/actions.runner.acme-shop.shop-pr.plist"},
		{use: "daemon"},
		{get: "6", expect: "/usr/bin/sudo -n /usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin /bin/launchctl bootout system/actions.runner.acme-shop.shop-pr || true"},
		{use: "daemon"},
		{get: "7", expect: "/usr/bin/sudo -n /usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin /bin/launchctl bootstrap system /Library/LaunchDaemons/actions.runner.acme-shop.shop-pr.plist"},
	]}
	// The packet filter (PRONTO-1093): one step, root's, whose files are checked as the daemon's are.
	"the packet filter's rules and LaunchDaemon are root:wheel 644, checked, the rules parsed beside their place before they replace the good file, loaded by a command whose result is checked, found in the loaded rules, then the daemon loaded, all with sudo -n": {suite: "runners", steps: [
		{call: "runners.stepCommands", args: [_rnAcc, "@pf", "pf", {stage: "/s", uids: {"ci-pr": 511}}]},
		{map: {call: "runners.shell", args: ["$"]}},
		{keep: "pf"},
		{get: "1", expect: "/usr/bin/sudo -n /usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin /usr/bin/install -d -m 755 -o root -g wheel /etc/pf.anchors"},
		{use: "pf"},
		{get: "3", expect: "/usr/bin/sudo -n /usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin /usr/bin/install -m 644 -o root -g wheel /s/rules /etc/pf.anchors/com.bsoneca.pronto-runners.new"},
		{use: "pf"},
		{get: "5", expect: "/usr/bin/sudo -n /usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin /sbin/pfctl -n -a com.apple/250.pronto-runners -f /etc/pf.anchors/com.bsoneca.pronto-runners.new", why: "parsed as the new file, before it replaces the old one"},
		{use: "pf"},
		{get: "6", expect: "/usr/bin/sudo -n /usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin /bin/mv -f /etc/pf.anchors/com.bsoneca.pronto-runners.new /etc/pf.anchors/com.bsoneca.pronto-runners"},
		{use: "pf"},
		{get: "8", expect: "/usr/bin/sudo -n /usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin /usr/bin/install -m 644 -o root -g wheel /s/plist /Library/LaunchDaemons/com.bsoneca.pronto-runners.pf.plist.new"},
		{use: "pf"},
		{get: "10", expect: "/usr/bin/sudo -n /usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin /bin/mv -f /Library/LaunchDaemons/com.bsoneca.pronto-runners.pf.plist.new /Library/LaunchDaemons/com.bsoneca.pronto-runners.pf.plist"},
		{use: "pf"},
		{get: "11", expect: "/usr/bin/sudo -n /usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin /sbin/pfctl -E -a com.apple/250.pronto-runners -f /etc/pf.anchors/com.bsoneca.pronto-runners"},
		{use: "pf"},
		{get: "12", expect: "/usr/bin/sudo -n /usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin /bin/sh -c 'pfctl -a \"$0\" -sr 2>/dev/null | grep \"user = $1\" | grep -q \"port $2:$3\"' com.apple/250.pronto-runners 511 41000 41999"},
		{use: "pf"},
		{get: "0", expect: "/usr/bin/sudo -n /usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin /bin/launchctl bootout system/com.bsoneca.pronto-runners.pf || true"},
		{use: "pf"},
		{get: "13", expect: "/usr/bin/sudo -n /usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin /bin/launchctl bootstrap system /Library/LaunchDaemons/com.bsoneca.pronto-runners.pf.plist"},
		{call: "runners.needsSudo", args: [{do: "pf", name: "@pf"}], expect: true},
	]}
	"an edited packet filter rules file or plist fails the check root makes of it, as staged": {suite: "runners", steps: [
		{call: "runners.stepCommands", args: [_rnAcc, "@pf", "pf", {stage: "/s"}]},
		{map: {get: "argv"}},
		{keep: "pf"},
		{get: "2"},
		{call: "probe.verifies", args: ["$", _rnAcc.pf.rules.text], expect: 0},
		{use: "pf"},
		{get: "2"},
		{call: "probe.verifies", args: ["$", _rnAcc.pf.rules.text + "pass out quick user ci-pr\n"], expect: 1},
		{use: "pf"},
		{get: "7"},
		{call: "probe.verifies", args: ["$", _rnAcc.pf.daemon.xml], expect: 0},
		{use: "pf"},
		{get: "7"},
		{call: "probe.verifies", args: ["$", _rnAcc.pf.daemon.xml + "<!-- edited -->\n"], expect: 1},
	]}
	"the packet filter is loaded once every pr account exists and before any daemon starts, and only when it is not already the plan's": {suite: "runners", steps: [
		{call: "runners.hostSteps", args: [_rnPf, _rnPfSeen & {"@pf": current: false}]},
		{map: {pick: ["do", "name"]}, expect: [["pf", "@pf"]]},
		{call: "runners.hostSteps", args: [_rnPf, _rnPfSeen], expect: []},
		{call: "runners.hostSteps", args: [_rnPf, {"pr-a": _rnDone, "pr-b": _rnDone, "pr-c": _rnDone, "own": _rnAgent}]},
		{map: {pick: ["do", "name"]}, expect: [["pf", "@pf"]], why: "an apply that has not read the filter (no sudo) does not take it for current"},
		{call: "runners.hostSteps", args: [_rnPf, _rnPfSeen & {"pr-a": {daemon: false}, "pr-b": {account: false, installed: false, registration: "none", locked: false, hook: false, tools: false, daemon: false}, "@pf": current: false}]},
		{map: {pick: ["do", "name"]}, expect: [["account", "pr-b"], ["pf", "@pf"], ["daemon", "pr-a"], ["install-as", "pr-b"], ["register-as", "pr-b"], ["lock", "pr-b"], ["hook", "pr-b"], ["daemon", "pr-b"]]},
	]}
	"remove stops every pr runner's daemon and its processes, checked, and only then takes the filter off": {suite: "runners", steps: [
		{call: "runners.removeDecision", args: [_rnPf, {installed: _rnPf.pf.rules.text, daemonUser: {}, running: {}}]},
		{keep: "d"},
		{get: "do", expect: "commands"},
		{use: "d"},
		{get: "commands"},
		{map: {call: "runners.shell", args: ["$"]}},
		{keep: "rm"},
		{get: "length", expect: 30, why: "three runners' remove-daemon steps (nine commands each), then the filter's three"},
		{use: "rm"},
		{get: "0", matches: "launchctl bootout system/actions\\.runner\\.acme-shop\\.pr-a \\|\\| true$"},
		{use: "rm"},
		{get: "26", expect: "/usr/bin/sudo -n /usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin /bin/rm -f /Library/LaunchDaemons/actions.runner.acme-shop.pr-c.plist"},
		{use: "rm"},
		{get: "27", expect: "/usr/bin/sudo -n /usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin /bin/launchctl bootout system/com.bsoneca.pronto-runners.pf || true"},
		{use: "rm"},
		{get: "28", expect: "/usr/bin/sudo -n /usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin /sbin/pfctl -a com.apple/250.pronto-runners -F rules || true"},
		{use: "rm"},
		{get: "29", expect: "/usr/bin/sudo -n /usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin /bin/rm -f /Library/LaunchDaemons/com.bsoneca.pronto-runners.pf.plist /etc/pf.anchors/com.bsoneca.pronto-runners"},
	]}
	"a pr runner whose processes cannot be stopped fails the commands before the filter's, so the filter stays": {suite: "runners", steps: [
		{call: "runners.removeDecision", args: [_rnPf, {installed: _rnPf.pf.rules.text, daemonUser: {}, running: {}}]},
		{get: "commands"},
		{map: {call: "runners.shell", args: ["$"]}},
		{keep: "rm"},
		{get: "5", matches: "^(?!.*\\|\\| true$)", why: "the reap of the account's processes fails the command when one is left"},
		{use: "rm"},
		{get: "6", matches: "^(?!.*\\|\\| true$)", why: "the check that its daemon is gone is not tolerated"},
		{use: "rm"},
		{get: "7", matches: "^(?!.*\\|\\| true$)", why: "nor the check that its account has no process left"},
	]}
	"remove refuses, and changes nothing, while an account the filter names that the setup no longer does still runs; and says to remove the daemon's plist": {suite: "runners", steps: [
		{call: "runners.removeDecision", args: [_rnPfLess, {installed: _rnPf.pf.rules.text, daemonUser: {"pr-c": "ci-pr-b"}, running: {"ci-pr-b": true}}]},
		{keep: "d"},
		{get: "do", expect: "refuse"},
		{use: "d"},
		{get: "message", matches: "ci-pr-b.*nothing was changed by this remove.*rm /Library/LaunchDaemons/<the daemon's label>\\.plist.*comes back at boot"},
		{call: "runners.removeDecision", args: [_rnPfLess, {installed: _rnPf.pf.rules.text, daemonUser: {}, running: {"ci-pr-b": false}}]},
		{get: "do", expect: "commands", why: "once it has no process, remove goes on"},
	]}
	"apply: a leaving account with a process no runner explains refuses, a runner that runs as it is stopped first, and the last pr account leaving takes the filter off once it has no process": {suite: "runners", steps: [
		{call: "runners.filterDecision", args: [_rnPfLess, {installed: _rnPf.pf.rules.text, daemonUser: {"pr-a": "ci-pr-a", "pr-c": "ci-pr-c"}, running: {"ci-pr-b": true}}]},
		{keep: "d"},
		{get: "do", expect: "refuse"},
		{use: "d"},
		{get: "message", matches: "comes back at boot"},
		{call: "runners.filterDecision", args: [_rnPfLess, {installed: _rnPf.pf.rules.text, daemonUser: {"pr-a": "ci-pr-a", "pr-c": "ci-pr-b"}, running: {"ci-pr-b": true}}]},
		{keep: "d"},
		{get: "do", expect: "steps"},
		{use: "d"},
		{get: "leaving", expect: [{name: "pr-c", login: "ci-pr-b", gone: false}]},
		{call: "runners.filterDecision", args: [_rnPfLess, {installed: _rnPfLess.pf.rules.text, daemonUser: {}, running: {}}]},
		{get: "leaving", expect: []},
		{call: "runners.filterDecision", args: [_rnNoPf, {installed: _rnPf.pf.rules.text, daemonUser: {}, running: {"ci-pr-a": true}}]},
		{get: "do", expect: "refuse", why: "the last pr account left the setup but still has a process"},
		{call: "runners.filterDecision", args: [_rnNoPf, {installed: _rnPf.pf.rules.text, daemonUser: {}, running: {}}]},
		{keep: "d"},
		{get: "do", expect: "off"},
		{use: "d"},
		{get: "commands"},
		{map: {call: "runners.shell", args: ["$"]}},
		{get: "2", expect: "/usr/bin/sudo -n /usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin /bin/rm -f /Library/LaunchDaemons/com.bsoneca.pronto-runners.pf.plist /etc/pf.anchors/com.bsoneca.pronto-runners"},
		{call: "runners.filterDecision", args: [_rnNoPf, {installed: null, daemonUser: {}, running: {}}]},
		{get: "do", expect: "none"},
	]}
	"stopping an account waits for the other runners that run as it, by the account the step stops, leaving or planned": {suite: "runners", steps: [
		{call: "runners.sharers", args: [_rnPfLess, {do: "remove-daemon", name: "pr-c", as: "ci-pr-b"}, [{name: "pr-a", login: "ci-pr-b"}, {name: "pr-c", login: "ci-pr-b"}]], expect: ["pr-a"]},
		{call: "runners.sharers", args: [_rnPfLess, {do: "remove-daemon", name: "pr-c", as: "ci-pr-b"}, [{name: "pr-c", login: "ci-pr-b"}]], expect: []},
		{call: "runners.sharers", args: [_rnPfLess, {do: "lock", name: "pr-a"}, []], expect: []},
	]}
	"a busy runner that stops a leaving account holds the filter back, and then no pr runner's daemon starts": {suite: "runners", steps: [
		{call: "runners.pfHeld", args: [[{do: "remove-daemon", name: "pr-c", as: "ci-pr-b"}, {do: "pf", name: "@pf"}], ["pr-c"]], expect: true},
		{call: "runners.pfHeld", args: [[{do: "remove-daemon", name: "pr-c", as: "ci-pr-b"}, {do: "pf", name: "@pf"}], []], expect: false},
		{call: "runners.pfHeld", args: [[{do: "remove-daemon", name: "pr-c"}], ["pr-c"]], expect: false, why: "a runner that is only the applier's own again is no account the filter drops"},
		{call: "runners.daemonSkipped", args: [_rnPf, {do: "daemon", name: "pr-a"}, true], expect: true},
		{call: "runners.daemonSkipped", args: [_rnPf, {do: "daemon", name: "pr-a"}, false], expect: false},
		{call: "runners.daemonSkipped", args: [_rnPf, {do: "daemon", name: "own"}, true], expect: false, why: "the applier's own runner has no pr account"},
		{call: "runners.daemonSkipped", args: [_rnPf, {do: "hook", name: "pr-a"}, true], expect: false},
	]}
	// A MODEL of pf (tests/unit/probes.js pfVerdict), not pf: the plan's rules read in order, the first quick rule that matches decides. Nothing is loaded; the live version is the README's root checks.
	"the rules let a pr account's job reach its own stack and its SYN-ACK and data go back, over IPv4, IPv6 and the Mac's LAN address, and a public host on en0": {suite: "runners", steps: [
		for n, p in _pfPass {{call: "probe.pfVerdict", args: [_rnPf.pf.rules.text, p], expect: "pass", why: n}},
	]}
	"the rules refuse a pr account's job the owner's ports, another account's range, UDP outside its range, and any LAN, CGNAT or IPv6 address by another interface": {suite: "runners", steps: [
		for n, p in _pfRefused {{call: "probe.pfVerdict", args: [_rnPf.pf.rules.text, p], expect: "block", why: n}},
	]}
	"the same packets from the owner's user are not touched by any rule": {suite: "runners", steps: [
		for n, p in _pfRefused {{call: "probe.pfVerdict", args: [_rnPf.pf.rules.text, p & {user: "bruno"}], expect: "pass", why: n}},
		for n, p in _pfPass {{call: "probe.pfVerdict", args: [_rnPf.pf.rules.text, p & {user: "bruno"}], expect: "pass", why: n}},
	]}
	"an account the machine does not have: only its daemon is unloaded and its plist deleted (apply's leaving step and remove's planned-but-never-created one), nothing that needs the account": {suite: "runners", steps: [
		{call: "runners.stepCommands", args: [rn.plans["check-pf-removed"], "pr-c", "remove-daemon", {as: "ci-pr-b", gone: true}]},
		{map: {call: "runners.shell", args: ["$"]}},
		{keep: "gone"},
		{get: "length", expect: 2},
		{use: "gone"},
		{get: "0", matches: "launchctl bootout system/actions\\\\.runner\\\\.acme-shop\\\\.pr-c \\\\|\\\\| true$"},
		{use: "gone"},
		{get: "1", expect: "/usr/bin/sudo -n /usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin /bin/rm -f /Library/LaunchDaemons/actions.runner.acme-shop.pr-c.plist"},
		{call: "runners.leavingState", args: [_rnPfLess, {installed: _rnPf.pf.rules.text, daemonUser: {"pr-c": "ci-pr-b"}, running: {"ci-pr-b": false}, gone: {"ci-pr-b": true}}]},
		{get: "runners", expect: [{name: "pr-c", login: "ci-pr-b", gone: true}]},
		{call: "runners.removeDecision", args: [_rnPf, {installed: _rnPf.pf.rules.text, daemonUser: {}, running: {}, gone: {"ci-pr-c": true}}]},
		{get: "commands"},
		{map: {call: "runners.shell", args: ["$"]}},
		{get: "length", expect: 23, why: "two runners' nine commands each, the third (its account never created) two, the filter's three"},
	]}
	"a runner left down while the filter is skipped has its daemon unloaded, so the next apply starts it": {suite: "runners", steps: [
		{call: "runners.stepCommands", args: [_rnPf, "pr-a", "unload-daemon", {}]},
		{map: {call: "runners.shell", args: ["$"]}},
		{get: "0", expect: "/usr/bin/sudo -n /usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin /bin/launchctl bootout system/actions.runner.acme-shop.pr-a || true"},
	]}
	"pgrep's answer: only exit 0 is a process and only exit 1 is none; a missing account has none; any other failure refuses, apply and remove alike": {suite: "runners", steps: [
		{call: "runners.pgrepVerdict", args: [0, true], expect: true},
		{call: "runners.pgrepVerdict", args: [1, true], expect: false},
		{call: "runners.pgrepVerdict", args: [2, false], expect: false, why: "the account is gone, so nothing runs as it"},
		{call: "runners.pgrepVerdict", args: [2, true], expect: "unknown"},
		{call: "runners.pgrepVerdict", args: [127, true], expect: "unknown"},
		{call: "runners.pgrepVerdict", args: [2, "unknown"], expect: "unknown", why: "pgrep and dscl both failed: the account is not taken for gone"},
		{call: "runners.dsclExists", args: [true, ""], expect: true},
		{call: "runners.dsclExists", args: [false, "<dscl_cmd> DS Error: -14136 (eDSRecordNotFound)"], expect: false},
		{call: "runners.dsclExists", args: [false, "<dscl_cmd> DS Error: -14009 (eDSServerTimeout)"], expect: "unknown"},
		{call: "runners.dsclExists", args: [false, ""], expect: "unknown"},
		{call: "runners.filterDecision", args: [_rnPfLess, {installed: _rnPf.pf.rules.text, daemonUser: {}, running: {"ci-pr-b": "unknown"}}]},
		{get: "do", expect: "refuse"},
		{call: "runners.removeDecision", args: [_rnPfLess, {installed: _rnPf.pf.rules.text, daemonUser: {}, running: {"ci-pr-b": "unknown"}}]},
		{get: "message", matches: "pgrep could not tell whether ci-pr-b.*nothing was changed by this remove"},
	]}
	"the commands printed where sudo asks for a password stop the account the step names, and wait for that runner to be idle": {suite: "runners", steps: [
		{call: "runners.printedStep", args: [_rnPfLess, {do: "remove-daemon", name: "pr-c", as: "ci-pr-b"}, {}]},
		{keep: "p"},
		{get: "wait", matches: "^wait until pr-c is idle: gh api repos/acme/shop/actions/runners"},
		{use: "p"},
		{get: "commands"},
		{map: {call: "runners.shell", args: ["$"]}},
		{get: "1", matches: "crontab -u ci-pr-b -r"},
		{call: "runners.printedStep", args: [_rnPfLess, {do: "pf", name: "@pf"}, {stage: "/s", uids: {}}]},
		{get: "wait", expect: null},
	]}
	"the loaded rules are the plan's when each account's uid carries its range, and only it": {suite: "runners", steps: [
		{call: "runners.loadedRulesOk", args: [_rnPf, _rnLoaded, {"ci-pr-a": "511", "ci-pr-b": "512", "ci-pr-c": "513"}], expect: true},
		{call: "runners.loadedRulesOk", args: [_rnPf, strings.Replace(_rnLoaded, "42000:42999", "42000:42500", -1), {"ci-pr-a": "511", "ci-pr-b": "512", "ci-pr-c": "513"}], expect: false, why: "a range that is not the plan's"},
		{call: "runners.loadedRulesOk", args: [_rnPf, _rnLoaded, {"ci-pr-a": "511", "ci-pr-b": "599", "ci-pr-c": "513"}], expect: false, why: "an account whose uid is not in the rules"},
		{call: "runners.loadedRulesOk", args: [_rnPf, "", {"ci-pr-a": "511", "ci-pr-b": "512", "ci-pr-c": "513"}], expect: false, why: "a flushed anchor"},
	]}
	"with one of three pr accounts taken out of the setup the filter is written again, naming the two left, and an apply that read the old one writes it": {suite: "runners", steps: [
		{call: "probe.includes", args: [rn.plans["check-pf-removed"].pf.rules.text, "ci-pr-b"], expect: false},
		{call: "probe.includes", args: [_rnPf.pf.rules.text, "ci-pr-b"], expect: true},
		{call: "runners.hostSteps", args: [rn.plans["check-pf-removed"], {"pr-a": _rnDone, "pr-c": _rnDone, "@pf": current: false}]},
		{map: {pick: ["do", "name"]}, expect: [["pf", "@pf"]]},
		{call: "runners.leavingLogins", args: [_rnPf.pf.rules.text, rn.plans["check-pf-removed"]], expect: ["ci-pr-b"], why: "the installed rules name three, the plan two"},
		{call: "runners.leavingLogins", args: [_rnPf.pf.rules.text, _rnPf], expect: []},
	]}
	"a runner whose daemon still runs as an account the filter drops is stopped, as that account, before the new rules are written, and the rules of an account that stays are not touched by its stop": {suite: "runners", steps: [
		{call: "runners.hostSteps", args: [rn.plans["check-pf-removed"], {"pr-a": _rnDone, "pr-c": _rnDone, "@pf": {current: false, leaving: [{name: "pr-c", login: "ci-pr-b"}]}}]},
		{keep: "steps"},
		{map: {pick: ["do", "name"]}, expect: [["remove-daemon", "pr-c"], ["pf", "@pf"]]},
		{use: "steps"},
		{get: "0"},
		{get: "as", expect: "ci-pr-b"},
		{call: "runners.stepCommands", args: [rn.plans["check-pf-removed"], "pr-c", "remove-daemon", {as: "ci-pr-b"}]},
		{map: {call: "runners.shell", args: ["$"]}},
		{keep: "stop"},
		{get: "1", matches: "crontab -u ci-pr-b -r"},
		{use: "stop"},
		{get: "8", expect: "/usr/bin/sudo -n /usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin /bin/rm -f /Library/LaunchDaemons/actions.runner.acme-shop.pr-c.plist"},
	]}
	"the filter is written again when what is loaded is not the plan's, though the files are": {suite: "runners", steps: [
		{call: "runners.hostSteps", args: [_rnPf, _rnPfSeen & {"@pf": {current: false, leaving: []}}]},
		{map: {pick: ["do", "name"]}, expect: [["pf", "@pf"]]},
	]}
	"a setup with no pr account has no packet filter step, and the real setup names none yet": {suite: "runners", steps: [
		{call: "probe.lacksKeys", args: [rn.plans["bsoneca-mac"], ["pf"]], expect: true},
		{call: "probe.lacksKeys", args: [rn.plans["check-host"], ["pf"]], expect: true},
		{call: "runners.hostSteps", args: [rn.plans["check-host"], {"shop-mac": _ready, "web-mac": _ready}], expect: []},
	]}
	"an account's tarball is copied to a root-only file, checked there, and only then extracted as the account": {suite: "runners", steps: [
		{call: "runners.stepCommands", args: [_rnAcc, "shop-pr", "install-as", {stage: "/s"}]},
		{map: {call: "runners.shell", args: ["$"]}},
		{keep: "install"},
		{get: "8", expect: "/usr/bin/sudo -n /usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin /usr/bin/install -d -m 755 -o root -g wheel '/Library/Application Support/pronto-runners/shop-pr'"},
		{use: "install"},
		{get: "9", expect: "/usr/bin/sudo -n /usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin /usr/bin/install -d -m 750 -o ci-pr -g ci-pr '/Library/Application Support/pronto-runners/shop-pr/runner'"},
		{use: "install"},
		{get: "10", matches: "^/usr/bin/sudo -n /usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin /bin/sh -c 'set -e; t=\\$\\(mktemp\\);.*tar xzf - -C \"\\$3\" < \"\\$t\"' [0-9a-f]{64} /s/runner\\.tar\\.gz ci-pr '/Library/Application Support/pronto-runners/shop-pr/runner'$"},
		{call: "runners.stepCommands", args: [_rnAcc, "shop-pr", "install-as", {stage: "/s"}]},
		{map: {get: "argv"}},
		{get: "10"},
		{keep: "tar"},
		{call: "probe.runCommand", args: ["$tar", {bin: {sudo: "shift 4; exec \"$@\"", tar: "cat >&2"}, files: staged: "TARBALL", replace: {"/s/runner.tar.gz": "@tmp/staged", (_rnAcc.host["shop-pr"].download.sha256): _rnTarSha}}]},
		{keep: "ran"},
		{get: "code", expect: 0},
		{use: "ran"},
		{get: "said", expect: "TARBALL", why: "what was checked is what the account extracts"},
		{call: "probe.runCommand", args: ["$tar", {bin: {sudo: "shift 4; exec \"$@\"", tar: "cat >&2"}, files: staged: "TARBALL-EDITED", replace: {"/s/runner.tar.gz": "@tmp/staged", (_rnAcc.host["shop-pr"].download.sha256): _rnTarSha}}]},
		{keep: "ran"},
		{get: "code", expect: 1},
		{use: "ran"},
		{get: "said", matches: "NOT match", why: "an edited tarball is refused and nothing is extracted"},
	]}
	"an account is refused when its group already exists, and a gid the machine has is never taken": {suite: "runners", steps: [
		{call: "runners.stepCommands", args: [_rnAcc, "shop-pr", "account", {uids: {"ci-pr": 511}, stage: "/s"}]},
		{map: {get: "argv"}},
		{get: "0"},
		{keep: "free"},
		{call: "probe.runCommand", args: ["$free", {bin: dscl: "exit 0"}]},
		{keep: "ran"},
		{get: "code", expect: 1},
		{use: "ran"},
		{get: "said", expect: "group ci-pr exists"},
		{call: "probe.runCommand", args: ["$free", {bin: dscl: "exit 56"}]},
		{keep: "ran"},
		{get: "code", expect: 0},
	]}
	"a help that cd's into a folder with a space quotes it": {suite: "runners", steps: [
		{call: "runners.registerHelp", args: [_rnAcc, "shop-pr"]},
		{get: "1", matches: "^cd '/Library/Application Support/pronto-runners/shop-pr/runner' && gh api "},
	]}
	"a runner that is the applier's own again has its old daemon unloaded and removed": {suite: "runners", steps: [
		{call: "runners.stepCommands", args: [_rnAcc, "shop-own", "remove-daemon", {}]},
		{map: {call: "runners.shell", args: ["$"]}},
		{keep: "rm"},
		{get: "0", expect: "/usr/bin/sudo -n /usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin /bin/launchctl bootout system/actions.runner.acme-shop.shop-own || true"},
		{use: "rm"},
		{get: "1", expect: "/usr/bin/sudo -n /usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin /bin/rm -f /Library/LaunchDaemons/actions.runner.acme-shop.shop-own.plist"},
	]}

	// The order of an apply, by what it finds.
	"a runner that changes account drains before it is unregistered, then registers again as the account, its folder locked, its hook before its daemon": {suite: "runners", steps: [
		{call: "runners.hostSteps", args: [_rnAcc, _rnSeen & {"shop-pr": {account: false, oldRegistered: true, installed: false, registration: "none", locked: false, hook: false, tools: false, daemon: false}}]},
		{map: {pick: ["do", "name"]}, expect: [["account", "shop-pr"], ["drain", "shop-pr"], ["unregister-old", "shop-pr"], ["install-as", "shop-pr"], ["register-as", "shop-pr"], ["lock", "shop-pr"], ["hook", "shop-pr"], ["daemon", "shop-pr"]]},
		{call: "runners.hostSteps", args: [_rnAcc, _rnSeen & {"shop-trusted": {account: false, oldRegistered: true, installed: false, registration: "none", locked: false, hook: false, tools: false, daemon: false}}]},
		{map: {pick: ["do", "name"]}, expect: [["account", "shop-trusted"], ["drain", "shop-trusted"], ["unregister-old", "shop-trusted"], ["install-as", "shop-trusted"], ["register-as", "shop-trusted"], ["lock", "shop-trusted"], ["tools", "shop-trusted"], ["hook", "shop-trusted"], ["daemon", "shop-trusted"]]},
	]}
	"an apply that finds everything as planned does nothing, and a changed hook restarts only its daemon": {suite: "runners", steps: [
		{call: "runners.hostSteps", args: [_rnAcc, _rnSeen], expect: []},
		{call: "runners.hostSteps", args: [_rnAcc, _rnSeen & {"shop-pr": {hook: false}}]},
		{map: {pick: ["do", "name"]}, expect: [["hook", "shop-pr"], ["daemon", "shop-pr"]]},
	]}
	"a stale registration is drained, the folder given back, unregistered and registered again, then locked": {suite: "runners", steps: [
		{call: "runners.hostSteps", args: [_rnAcc, _rnSeen & {"shop-pr": {registration: "stale"}}]},
		{map: {pick: ["do", "name"]}, expect: [["drain", "shop-pr"], ["unlock", "shop-pr"], ["unregister-as", "shop-pr"], ["register-as", "shop-pr"], ["lock", "shop-pr"], ["daemon", "shop-pr"]]},
	]}
	"the applier's own runner behind a hook gets its hook before its agent restarts": {suite: "runners", steps: [
		{call: "runners.hostSteps", args: [_rnAcc, _rnSeen & {"shop-agent": {hook: false}}]},
		{map: {pick: ["do", "name"]}, expect: [["hook", "shop-agent"], ["agent", "shop-agent"]]},
		{value: _rnAcc.host["shop-agent"].service.plist.EnvironmentVariables.ACTIONS_RUNNER_HOOK_JOB_STARTED, expect: "/Library/Application Support/pronto-runners/shop-agent/job-started.sh"},
		{call: "probe.includes", args: [_rnAcc.host["shop-agent"].hook.text, "want='check'"], expect: true, why: "the account it insists on is the applier's"},
		{call: "probe.includes", args: [_rnAcc.host["shop-agent"].hook.text, "rootuid"], expect: false, why: "its PATH is the applier's, not a root-owned folder"},
		{value: _rnAcc.host["shop-agent"].service.path, expect: "/Users/check/Library/LaunchAgents/actions.runner.acme-shop.shop-agent.plist"},
	]}
	"a runner that went back to the applier's own has its daemon removed first": {suite: "runners", steps: [
		{call: "runners.hostSteps", args: [_rnAcc, _rnSeen & {"shop-own": {legacyDaemon: true}}]},
		{map: {pick: ["do", "name"]}, expect: [["remove-daemon", "shop-own"]]},
		{call: "runners.hostSteps", args: [_rnAcc, _rnSeen & {"shop-own": {legacyDaemon: true, agent: false}}]},
		{map: {pick: ["do", "name"]}, expect: [["remove-daemon", "shop-own"], ["agent", "shop-own"]]},
	]}
	"a step that cuts a running job waits for the runner to be idle again right before it acts": {suite: "runners", steps: [
		{value: [{do: "unregister"}, {do: "agent"}, {do: "unregister-old"}, {do: "unregister-as"}, {do: "unlock"}, {do: "daemon"}, {do: "remove-daemon"}, {do: "drain"}, {do: "hook"}, {do: "register-as"}, {do: "lock"}]},
		{map: {call: "runners.gatedByBusy", args: ["$"]}, expect: [true, true, true, true, true, true, true, false, false, false, false]},
	]}

	// Without passwordless sudo the account's folder is closed: a runner that already has its files is judged
	// by them and by GitHub, one that is not there is still to be moved, and one that cannot be told is left alone.
	"without sudo a migrated runner that GitHub shows online is current, and a second apply does nothing": {suite: "runners", steps: [
		{call: "runners.inspectAccount", args: [_rnAcc, "shop-pr", _rnFacts]},
		{keep: "seen"},
		{call: "runners.hostSteps", args: [_rnAcc, _rnRest & {"shop-pr": "$seen"}], expect: []},
	]}
	"without sudo a runner with its files that GitHub does not show online is left alone, reported unknown": {suite: "runners", steps: [
		{call: "runners.inspectAccount", args: [_rnAcc, "shop-pr", _rnFacts & {gh: {status: "offline", labels: ["shop-pr"]}}]},
		{keep: "seen"},
		{call: "runners.hostSteps", args: [_rnAcc, _rnRest & {"shop-pr": "$seen"}]},
		{map: {pick: ["do", "name"]}, expect: [["unknown", "shop-pr"]]},
		{call: "runners.inspectAccount", args: [_rnAcc, "shop-pr", _rnFacts & {gh: null}]},
		{keep: "seen"},
		{call: "runners.hostSteps", args: [_rnAcc, _rnRest & {"shop-pr": "$seen"}]},
		{map: {pick: ["do", "name"]}, expect: [["unknown", "shop-pr"]]},
	]}
	"without sudo a runner not yet moved is still planned, from the old folder it can read": {suite: "runners", steps: [
		{call: "runners.inspectAccount", args: [_rnAcc, "shop-pr", _rnFacts & {hookSame: false, daemonSame: false, oldRegistered: true, account: false, gh: {status: "online", labels: ["shop-pr"]}}]},
		{keep: "seen"},
		{call: "runners.hostSteps", args: [_rnAcc, _rnRest & {"shop-pr": "$seen"}]},
		{map: {pick: ["do"]}, expect: [["account"], ["drain"], ["unregister-old"], ["install-as"], ["register-as"], ["lock"], ["hook"], ["daemon"]]},
	]}

	// The hook, as generated, run as the runner runs it (bash -e -o pipefail) with the environment a job gives it,
	// as the account it names. One generated text, so the decision is the one the machine makes.
	"the admits hook takes the named workflow on main, on an event it admits, with root's tools": {suite: "runners", steps: [
		{call: "probe.runHook", args: [_rnTrusted, _rnOk & {env: _rnAutomerge & {GITHUB_EVENT_NAME: "workflow_run"}}]},
		{keep: "ran"},
		{get: "code", expect: 0},
		{call: "probe.runHook", args: [_rnTrusted, _rnOk & {env: _rnAutomerge & {GITHUB_EVENT_NAME: "schedule"}}]},
		{keep: "ran"},
		{get: "code", expect: 0},
		{call: "probe.runHook", args: [_rnTrusted, _rnOk & {env: {GITHUB_WORKFLOW_REF: "acme/shop/.github/workflows/regenerate.yml@refs/heads/main", GITHUB_EVENT_NAME: "push"}}]},
		{keep: "ran"},
		{get: "code", expect: 0},
	]}
	"the admits hook refuses a pull request's event even if an arm named it": {suite: "runners", steps: [
		{call: "probe.replaced", args: [_rnTrusted, "\\|workflow_run\"\\)", "|pull_request\")"]},
		{keep: "named"},
		{call: "probe.includes", args: ["$named", "automerge.yml@refs/heads/main|pull_request\")"], expect: true, why: "the arm names a pull request"},
		{call: "probe.runHook", args: ["$named", _rnOk & {env: _rnAutomerge & {GITHUB_EVENT_NAME: "pull_request"}}]},
		{keep: "ran"},
		{get: "code", expect: 1},
		{use: "ran"},
		{get: "said", matches: "refuses: event pull_request$"},
	]}
	for n, e in _rnRefused {
		"the admits hook refuses \(n)": {suite: "runners", steps: [
			{call: "probe.runHook", args: [_rnTrusted, e]},
			{keep: "ran"},
			{get: "code", expect: 1},
			{use: "ran"},
			{get: "said", matches: "^runner shop-trusted refuses: "},
		]}
	}

	"the hooks start privileged, with the system's PATH, an environment cleared of what bash reads, and tools by absolute path (the generated header, whole)": {suite: "runners", steps: [
		for h in [_rnTrusted, _rnPrHook] for t in ["#!/bin/bash -p\n", "\njobpath=$PATH\nPATH=/usr/bin:/bin\nunset BASH_ENV ENV PS4 IFS\nunset BASHOPTS SHELLOPTS 2>/dev/null || true", "[ \"$(/usr/bin/id -un)\" = \"$want\" ]"] {
			{call: "probe.includes", args: [h, t], expect: true}
		},
		{call: "probe.includes", args: [_rnTrusted, "p=$(PATH=\"$jobpath\" command -v \"$t\")"], expect: true, why: "the tools are resolved on the job's PATH, which the hook itself no longer runs on"},
		{call: "probe.includes", args: [_rnTrusted, "/bin/ls -lnL \"$p\" | /usr/bin/awk"], expect: true},
	]}
	"the admits hook names the tool it did not find": {suite: "runners", steps: [
		{call: "probe.runHook", args: [_rnTrusted, _rnRefused["a tool that is not found"]]},
		{get: "said", matches: "refuses: nosuchtool not found$"},
	]}

	// The probe, run as the runner runs it, on a scratch HOME and scratch paths standing in for the ones the
	// setup lists: it passes on a clean account and each check fails it by what it checks. (A group is
	// the running user's own; a keychain item is a stand-in `security` on its PATH.)
	"the pr probe passes on a clean account, whose environment may hold the job's own tokens": {suite: "runners", steps: [
		{call: "probe.runHook", args: [_rnPrHook, _rnPr]},
		{keep: "ran"},
		{get: "code", expect: 0},
		{call: "probe.runHook", args: [_rnPrHook, _rnPr & {env: {GITHUB_TOKEN: "x", ACTIONS_RUNTIME_TOKEN: "y"}}]},
		{keep: "ran"},
		{get: "code", expect: 0},
	]}
	"the pr probe's listeners keep listening after a connection (nc -k), so another hook's check does not use one up": {suite: "runners", steps: [
		{call: "probe.includes", args: [_rnPrHook, "/usr/bin/nc -k -l"], expect: true},
	]}
	"the pr probe moves to the next port when the first does not open, as when another hook of its account holds it": {suite: "runners", steps: [
		{call: "probe.runHook", args: [_rnPrHook, _rnPr & {bin: {lsof: "case \"$*\" in *TCP:49000*|*TCP:41999*) exit 1;; esac; exit 0", nc: (_rnNc & {_r: "127.0.0.1:11434|127.0.0.1:5037|127.0.0.1:49001|::1:49001|fe80::1%lo0:49001"}).out}}]},
		{keep: "ran"},
		{get: "code", expect: 0},
	]}
	for n, f in _rnFaults {
		"the pr probe fails on \(n)": {suite: "runners", steps: [
			{call: "probe.runHook", args: [_rnPrHook, _rnPr & f.run]},
			{keep: "ran"},
			{get: "code", expect: 1},
			{use: "ran"},
			{get: "said", matches: f.said},
		]}
	}

	// A Linux trusted runner (setups.cue's bsoneca-lenovo): it holds production credentials, so it fails closed.
	"a Linux runner's unit runs as its account, names the hook, and keeps its folder read-only but _work and _diag": {suite: "runners", steps: [
		{call: "probe.holdsEach", args: [_rnLx["pronto-cd-linux-release"].service.unit, [
			"\nUser=pronto-cd\n",
			"\nEnvironment=ACTIONS_RUNNER_HOOK_JOB_STARTED=/opt/pronto-runners/pronto-cd-linux-release/job-started.sh\n",
			"\nReadOnlyPaths=/opt/pronto-runners/pronto-cd-linux-release/runner\n",
			"\nReadWritePaths=/opt/pronto-runners/pronto-cd-linux-release/runner/_work /opt/pronto-runners/pronto-cd-linux-release/runner/_diag\n",
			"\nNoNewPrivileges=yes\n",
			"\nEnvironment=STACK_POOL=/home/pronto-cd/.cache/pronto/stacks-pool\n",
		]], expect: [true, true, true, true, true, true]},
		{call: "probe.holdsEach", args: [_rnLx["pronto-cd-linux-plan"].service.unit, ["\nEnvironment=STACK_POOL=/home/pronto-cd/.cache/pronto/stacks-pool\n"]], expect: [true], why: "every lenovo runner runs as pronto-cd, in one slot pool of its home that keeps slot.ts out of /tmp/pronto-stacks, which whoever makes it first owns (PRONTO-4339, PRONTO-4353)"},
		{value: [for f in rn.plans["bsoneca-lenovo"].files if f.runner == "pronto-cd-linux-release" {f.owner + " " + f.mode}], expect: ["root:root 755", "root:root 755", "root:root 644", "root:pronto-cd 750", "pronto-cd:pronto-cd 700", "pronto-cd:pronto-cd 700"]},
		{value: [for n, h in _rnLx {[h.labels, h.user, h.path]}], expect: [[["pronto-cd-linux-plan"], "pronto-cd", "/usr/bin:/bin"], for _ in _rnLxReleases {[["pronto-cd-linux-release"], "pronto-cd", "/usr/bin:/bin"]}]},
	]}
	// cd.yml holds one release per app and runs every app of CD_LINUX_APPS on one label, so the label needs a runner for each app (PRONTO-4379): the same unit but for the runner's own folder.
	"the Linux release runners are one label, one per app, and each trusts only its own checkout": {suite: "runners", steps: [
		{value: len(_rnLxReleases), expect: 5},
		{value: [for n, h in _rnLxReleases {h.labels[0]}], expect: [for _ in _rnLxReleases {"pronto-cd-linux-release"}]},
		{value: [for n, h in _rnLxReleases {n}], expect: ["pronto-cd-linux-release", "pronto-cd-linux-release-2", "pronto-cd-linux-release-3", "pronto-cd-linux-release-4", "pronto-cd-linux-release-5"]},
		for n, h in _rnLxReleases {
			{call: "probe.holdsEach", args: [h.service.unit, [
				"\nWorkingDirectory=/opt/pronto-runners/\(n)/runner\n",
				"\nEnvironment=MISE_TRUSTED_CONFIG_PATHS=/opt/pronto-runners/\(n)/runner/_work/pronto/pronto/apps/brawl-chess:",
				":/opt/pronto-runners/\(n)/runner/_work/pronto/pronto/apps/devmetrics:/home/pronto-cd/pronto-release-cron/brawl-chess/wt/apps/brawl-chess:/home/pronto-cd/pronto-release-cron/studio/wt/apps/studio\n",
				"\nEnvironment=STACK_BUDGET=12\n",
				"\nEnvironment=STACK_RELEASE_LANE=6\n",
				"\nEnvironment=PRONTO_CD_AGE_KEY_FILE=/home/pronto-cd/.config/pronto-cd/age.key\n",
				"\nBindReadOnlyPaths=/home/pronto-cd/.local/share/mise/installs/github-denoland-deno/2.9.7/deno:/usr/bin/deno\n",
				"\nBindReadOnlyPaths=/home/pronto-cd/.cache/sayt/mise-v2026.12.0/mise:/usr/bin/mise\n",
			]], expect: [true, true, true, true, true, true, true, true]},
		},
		{call: "probe.holdsEach", args: [_rnLx["pronto-cd-linux-plan"].service.unit, ["\nBindReadOnlyPaths="]], expect: [false], why: "the plan runner runs no deno or mise of its own"},
		{call: "probe.holdsEach", args: [_rnLx["pronto-cd-linux-plan"].service.unit, ["\nEnvironment=STACK_BUDGET=12\n", "\nEnvironment=STACK_RELEASE_LANE=6\n", "\nEnvironment=STACK_PORT_BASE=61000\n", "\nEnvironment=STACK_SLOTS=45\n"]], expect: [true, true, true, true], why: "the plan runner shares the release runners' pool, so it counts the same budget and the same ports"},
	]}
	"the Linux hooks are bash, root's, and name the repository, main and each admitted job": {suite: "runners", steps: [
		for n, h in _rnLx {call: "probe.bashSyntax", args: [h.hook.text], expect: 0},
		for n, h in _rnLx {value: h.hook.owner, expect: "root:root"},
		{call: "probe.holdsEach", args: [_rnLxRelease, [
			"root:root 755",
			"want='pronto-cd'",
			"[ \"${GITHUB_REPOSITORY:-}\" = \"bsoneca/pronto\" ]",
			"[ \"${GITHUB_REF:-}\" = \"refs/heads/main\" ]",
			"cd.yml@refs/heads/main|workflow_run|release\") ;;",
			"$t is not root's",
			"home is not mode 700",
		]], expect: [true, true, true, true, true, true, true]},
		{call: "probe.includes", args: [_rnLxRelease, "wheel"], expect: false},
	]}
	for n, h in _rnLxAdmitted {
		"the Linux hook admits \(n)": {suite: "runners", steps: [
			{call: "probe.runHook", args: [h.hook, _rnOk & {env: h.env, files: "event.json": _rnLxPush}]},
			{keep: "ran"},
			{get: "code", expect: 0},
		]}
	}
	for n, e in _rnLxRefused {
		"the Linux hook refuses \(n)": {suite: "runners", steps: [
			{call: "probe.runHook", args: [_rnLxRelease, e]},
			{keep: "ran"},
			{get: "code", expect: 1},
			{use: "ran"},
			{get: "said", matches: "^runner pronto-cd-linux-release refuses: "},
		]}
	}
	"the Linux hook reads no event file for a schedule or a dispatch": {suite: "runners", steps: [
		for e in ["schedule", "workflow_dispatch"] for s in [{call: "probe.runHook", args: [_rnLxRelease, _rnOk & {env: _rnLxEnv & {GITHUB_EVENT_NAME: e}}]}, {keep: "ran"}, {get: "code", expect: 0}] {s},
	]}
	for n, f in _rnLxEvents {
		"the Linux hook refuses a workflow_run whose event \(n)": {suite: "runners", steps: [
			{call: "probe.runHook", args: [_rnLxRelease, _rnOk & {env: _rnLxEnv, files: f.files}]},
			{keep: "ran"},
			{get: "code", expect: 1},
			{use: "ran"},
			{get: "said", matches: f.said},
		]}
	}
	"the Linux unit's last Environment line, after every other, is the hook's": {suite: "runners", steps: [
		for n, h in _rnLx {call: "probe.includes", args: [h.service.unit, "NoNewPrivileges=yes\nEnvironment=ACTIONS_RUNNER_HOOK_JOB_STARTED=/opt/pronto-runners/\(n)/job-started.sh\n\n[Install]"], expect: true},
	]}
	"the schema refuses a Linux env that takes over the hook, the runner, the home, the PATH or bash, or carries a newline": {suite: "runners", steps: [
		{call: "probe.setupRefused", args: [(_rnLxEnvSetup & {_env: "STACK_POOL: \"/var/tmp/x\""}).body], expect: false, why: "the valid env the others each break"},
		for e in [
			"ACTIONS_RUNNER_HOOK_JOB_STARTED: \"/tmp/x\"",
			"ACTIONS_X: \"1\"",
			"RUNNER_TEMP: \"/tmp\"",
			"HOME: \"/tmp\"",
			"PATH: \"/tmp\"",
			"BASH_ENV: \"/tmp/x\"",
			"ENV: \"/tmp/x\"",
			"\"A\\nExecStartPre\": \"x\"",
			"\"A=B\": \"x\"",
			"A: \"x\\nExecStartPre=/bin/true\"",
		] {call: "probe.setupRefused", args: [(_rnLxEnvSetup & {_env: e}).body], expect: true},
	]}
	"the schema refuses a Linux runner without a user or without admits": {suite: "runners", steps: [
		for b in [
			_rnLxHost + "hostRunners: h: repo: \"r\"",
			_rnLxHost + "hostRunners: h: {repo: \"r\", admits: [\(_rnLxAdmit)]}",
			_rnLxHost + "accounts: tr: role: \"trusted\"\nhostRunners: h: {repo: \"r\", user: \"tr\", admits: []}",
		] {call: "probe.setupRefused", args: [b], expect: true},
	]}
	"the schema refuses a Linux pr or owner account, a trusted runner without admits, empty jobs, and an admit wider than a job at main": {suite: "runners", steps: [
		{call: "probe.setupRefused", args: [(_rnLxSetup & {_admit: _rnLxAdmit}).body], expect: false, why: "the valid setup the others each break"},
		for b in [
			_rnLxHost + "accounts: tr: role: \"pr\"\nhostRunners: h: {repo: \"r\", user: \"tr\"}",
			_rnLxHost + "accounts: me: {role: \"owner\", existing: true}\nhostRunners: h: repo: \"r\"",
			_rnLxHost + "accounts: tr: role: \"trusted\"\nhostRunners: h: {repo: \"r\", user: \"tr\"}",
			(_rnLxSetup & {_admit: "{workflow: \".github/workflows/cd.yml\", events: [\"schedule\"], jobs: []}"}).body,
			(_rnLxSetup & {_admit: "{workflow: \".github/workflows/cd.yml\", events: [\"schedule\"]}"}).body,
			(_rnLxSetup & {_admit: "{workflow: \".github/workflows/cd.yml\", events: [\"push\"], jobs: [\"release\"]}"}).body,
			(_rnLxSetup & {_admit: "{workflow: \".github/workflows/cd.yml\", events: [\"pull_request\"], jobs: [\"release\"]}"}).body,
			(_rnLxSetup & {_admit: "{workflow: \".github/workflows/cd.yml\", ref: \"refs/heads/x\", events: [\"schedule\"], jobs: [\"release\"]}"}).body,
		] {call: "probe.setupRefused", args: [b], expect: true},
	]}
	"a Linux apply locks the folder before the hook, and the hook before the unit; a changed hook restarts only its own unit": {suite: "runners", steps: [
		{call: "runners.hostSteps", args: [rn.plans["bsoneca-lenovo"], {}]},
		{filter: "name"},
		{map: {pick: ["do", "name"]}, expect: [for n in _rnLxNames for d in ["account", "install-as", "register-as", "lock", "hook"] {[d, n]}, for n in _rnLxNames {["daemon", n]}], why: "no daemon starts while a later step of the account may still kill the processes of every runner of it, a job one took included (PRONTO-4379)"},
		{call: "runners.hostSteps", args: [rn.plans["bsoneca-lenovo"], {for n, _ in _rnLx {(n): _rnDone}} & {"pronto-cd-linux-release": {hook: false}}]},
		{map: {pick: ["do", "name"]}, expect: [["hook", "pronto-cd-linux-release"], ["daemon", "pronto-cd-linux-release"]]},
		{call: "runners.stepCommands", args: [rn.plans["bsoneca-lenovo"], "pronto-cd-linux-release", "daemon", {stage: "/s"}]},
		{map: {call: "runners.shell", args: ["$"]}},
		{keep: "unit"},
		{call: "probe.includes", args: ["$unit", "/usr/bin/sudo -n /usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin /usr/bin/systemctl restart actions.runner.bsoneca-pronto.pronto-cd-linux-release.service"], expect: true},
		{use: "unit"},
		{get: "2", expect: "/usr/bin/sudo -n /usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin /usr/bin/install -m 644 -o root -g root /s/unit /etc/systemd/system/actions.runner.bsoneca-pronto.pronto-cd-linux-release.service.new"},
	]}
	// The quiesce turns lingering off (it ends the user manager); the account that declares it has it back with its daemons, or cabana's and devmetrics' builds find no podman socket.
	"a Linux daemon step turns lingering on first, for an account that declares it, and for no other": {suite: "runners", steps: [
		{call: "runners.stepCommands", args: [rn.plans["bsoneca-lenovo"], "pronto-cd-linux-release", "daemon", {stage: "/s"}]},
		{map: {call: "runners.shell", args: ["$"]}},
		{get: "0", expect: "/usr/bin/sudo -n /usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin /usr/bin/loginctl enable-linger pronto-cd"},
		{call: "runners.stepCommands", args: [rn.plans["check-linux"], "shop-linux", "daemon", {stage: "/s"}]},
		{map: {call: "runners.shell", args: ["$"]}},
		{call: "probe.includes", args: ["$", "enable-linger"], expect: false},
	]}
	for s in ["account", "install-as", "register-as", "unregister-as", "unlock", "lock", "hook", "daemon", "remove-daemon"] {
		"the Linux \(s) step's commands name no Mac thing and their scripts parse": {suite: "runners", steps: [
			{call: "runners.stepCommands", args: [rn.plans["bsoneca-lenovo"], "pronto-cd-linux-release", s, {stage: "/s", uids: {"pronto-cd": 510}}]},
			{keep: "cmds"},
			{call: "probe.unparsed", args: ["$cmds"], expect: []},
			{use: "cmds"},
			{map: {call: "runners.shell", args: ["$"]}},
			{keep: "text"},
			for bad in ["wheel", "dscl", "mtree", "launchctl", "/usr/sbin/chown"] {call: "probe.includes", args: ["$text", bad], expect: false},
		]}
	}
	"the Linux lock hashes the tarball's tree, never recurses a chmod or chown into a link, and gives the folder to the group last": {suite: "runners", steps: [
		{call: "runners.stepCommands", args: [rn.plans["bsoneca-lenovo"], "pronto-cd-linux-release", "lock", {}]},
		{map: {call: "runners.shell", args: ["$"]}},
		{keep: "lock"},
		for bad in ["chmod -R", "chown -h -R", "chown -R"] {call: "probe.includes", args: ["$lock", bad], expect: false},
		{call: "probe.includes", args: ["$lock", "'!' -type l -exec chmod u=rwX,g=rX,o= '{}' +"], expect: true},
		{call: "probe.last", args: ["$lock"], expect: "/usr/bin/sudo -n /usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin /usr/bin/chown -h root:pronto-cd /opt/pronto-runners/pronto-cd-linux-release/runner"},
	]}
}

_rnLx:         rn.plans["bsoneca-lenovo"].host
_rnLxRelease:  _rnLx["pronto-cd-linux-release"].hook.text
_rnLxReleases: {for n, h in _rnLx if n != "pronto-cd-linux-plan" {(n): h}}
_rnLxNames: ["pronto-cd-linux-plan", "pronto-cd-linux-release", "pronto-cd-linux-release-2", "pronto-cd-linux-release-3", "pronto-cd-linux-release-4", "pronto-cd-linux-release-5"]
_rnLxEnv: {GITHUB_REPOSITORY: *"bsoneca/pronto" | string, GITHUB_REF: *"refs/heads/main" | string, GITHUB_WORKFLOW_REF: *"bsoneca/pronto/.github/workflows/cd.yml@refs/heads/main" | string, GITHUB_EVENT_NAME: *"workflow_run" | string, GITHUB_JOB: *"release" | string, GITHUB_RUN_ATTEMPT: *"1" | string, GITHUB_EVENT_PATH: *"@tmp/event.json" | string}
_rnLxPush: "{\"workflow_run\":{\"event\":\"push\",\"head_repository\":{\"full_name\":\"bsoneca/pronto\"}}}"
_rnLxNotPush: "the workflow run is not of a push to bsoneca/pronto$"
_rnLxEvents: {
	"is a pull request's": {files: "event.json": "{\"workflow_run\":{\"event\":\"pull_request\",\"head_repository\":{\"full_name\":\"bsoneca/pronto\"}}}", said: _rnLxNotPush}
	"is of a fork": {files: "event.json": "{\"workflow_run\":{\"event\":\"push\",\"head_repository\":{\"full_name\":\"evil/pronto\"}}}", said: _rnLxNotPush}
	"says nothing of a run": {files: "event.json": "{}", said: _rnLxNotPush}
	"is empty": {files: "event.json": "", said: "refuses: "}
	"is not JSON": {files: "event.json": "{", said: "cannot read the event$"}
	"is JSON and then not": {files: "event.json": _rnLxPush + " x", said: "cannot read the event$"}
	"is missing": {files: {}, said: "cannot read the event$"}
}
_rnLxAdmitted: {
	for e in ["workflow_run", "schedule", "workflow_dispatch"] {
		"release on \(e)": {hook: _rnLxRelease, env: _rnLxEnv & {GITHUB_EVENT_NAME: e}}
		"release-plan on \(e), on the plan runner": {hook: _rnLx["pronto-cd-linux-plan"].hook.text, env: _rnLxEnv & {GITHUB_EVENT_NAME: e, GITHUB_JOB: "release-plan"}}
	}
}
_rnLxRefused: {
	for n, v in {
		"a pull_request event": {GITHUB_EVENT_NAME: "pull_request"}
		"a pull_request_target event": {GITHUB_EVENT_NAME: "pull_request_target"}
		"a push": {GITHUB_EVENT_NAME: "push"}
		"ref refs/heads/x": {GITHUB_REF: "refs/heads/x"}
		"workflow ci.yml@main": {GITHUB_WORKFLOW_REF: "bsoneca/pronto/.github/workflows/ci.yml@refs/heads/main"}
		"cd.yml at another ref": {GITHUB_WORKFLOW_REF: "bsoneca/pronto/.github/workflows/cd.yml@refs/heads/x"}
		"another repository": {GITHUB_REPOSITORY: "bsoneca/other"}
		"job mirror": {GITHUB_JOB: "mirror"}
		"the plan's job on the release runner": {GITHUB_JOB: "release-plan"}
		"a re-run": {GITHUB_RUN_ATTEMPT: "2"}
	} {(n): _rnOk & {env: _rnLxEnv & v, files: "event.json": _rnLxPush}}
	for k in ["GITHUB_REPOSITORY", "GITHUB_REF", "GITHUB_WORKFLOW_REF", "GITHUB_EVENT_NAME", "GITHUB_JOB", "GITHUB_RUN_ATTEMPT", "GITHUB_EVENT_PATH"] {
		"\(k) unset": _rnOk & {env: {for x, v in _rnLxEnv if x != k {(x): v}}, files: "event.json": _rnLxPush}
	}
	"the wrong account": _rnOk & {user: "someone-else", env: _rnLxEnv, files: "event.json": _rnLxPush}
	"a home that is not mode 700": _rnOk & {homeMode: 0o750, env: _rnLxEnv, files: "event.json": _rnLxPush}
	"tools that are not root's": _rnOk & {sub: {"rootuid=0": "rootuid=999999"}, env: _rnLxEnv, files: "event.json": _rnLxPush}
}
_rnLxHost: "cluster: host: os: \"linux\"\n"
_rnLxAdmit: "{workflow: \".github/workflows/cd.yml\", events: [\"schedule\"], jobs: [\"release\"]}"
_rnLxEnvSetup: {
	_env: string
	body: _rnLxHost + "accounts: tr: role: \"trusted\"\nhostRunners: h: {repo: \"r\", user: \"tr\", admits: [\(_rnLxAdmit)], env: {\(_env)}}"
}
_rnLxSetup: {
	_admit: string
	body:   _rnLxHost + "accounts: tr: role: \"trusted\"\nhostRunners: h: {repo: \"r\", user: \"tr\", admits: [\(_admit)]}"
}

_rnDone: {account: *true | bool, oldRegistered: *false | bool, installed: *true | bool, registration: *"current" | string, hook: *true | bool, tools: *true | bool, locked: *true | bool, daemon: *true | bool}
_rnAgent: {installed: true, registration: *"current" | string, agent: *true | bool, hook: *true | bool, legacyDaemon: *false | bool}
_rnRest: {"shop-trusted": _rnDone, "shop-agent": _rnAgent, "shop-own": _rnAgent, "@pf": current: *true | bool}
_rnSeen: _rnRest & {"shop-pr": _rnDone}
_rnFacts: {sudo: false, account: *true | bool, oldRegistered: *false | bool, hookSame: *true | bool, daemonSame: *true | bool, loaded: false, gh: *{status: "online", labels: ["self-hosted", "macOS", "ARM64", "shop-pr"]} | null | {status: string, labels: [...string]}, found: {runner: null, path: null, labels: null}, installed: false, locked: false, tools: false}
_rnOtoolOk: "printf \"x:\\n\\t/usr/lib/libSystem.B.dylib (compat)\\n\\t/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation (compat)\\n\""
_rnTarSha: hex.Encode(sha256.Sum256("TARBALL"))
_rnAcc:    rn.plans["check-accounts"]
// Three pr accounts and the applier's own runner (tests.cue's check-pf), everything as planned.
_rnPf: rn.plans["check-pf"]
_rnPfLess: rn.plans["check-pf-removed"]
_rnNoPf:   rn.plans["check-host"]
// The anchor as pfctl -sr prints it (the uids 511 to 513 and the plan's ranges), the three accounts' pass and block rules.
_rnLoaded: strings.Join([
	"pass out quick on lo0 proto tcp from any to any port 41000:41999 user = 511 flags S/SA keep state",
	"pass out quick on lo0 proto udp from any to any port 41000:41999 user = 511",
	"block return out quick on lo0 proto tcp from any to any user = 511 flags S/SA",
	"block return out quick on lo0 proto udp from any to any user = 511",
	"block return out quick on ! lo0 inet from any to <__automatic_1> user = 511",
	"block return out quick on ! lo0 inet6 from any to any user = 511",
	"pass out quick on lo0 proto tcp from any to any port 42000:42999 user = 512 flags S/SA keep state",
	"block return out quick on lo0 proto tcp from any to any user = 512 flags S/SA",
	"pass out quick on lo0 proto tcp from any to any port 47000:47299 user = 513 flags S/SA keep state",
	"block return out quick on lo0 proto tcp from any to any user = 513 flags S/SA",
	"",
], "\n")
_pk: {user: *"ci-pr-a" | string, iface: *"lo0" | string, family: *4 | int, proto: *"tcp" | string, dst: string, dport: int, flags: *"S" | string}
_lan: "192.168.1.20"
// What the account's own stack sees: the SYN to its port, then the stack's SYN-ACK and data back to the client's ephemeral port, over each address that lo0 delivers.
_pfPass: {
	for a, f in {"127.0.0.1": 4, "::1": 6, (_lan): 4} for k, fl in {syn: "S", synack: "SA", data: "A"} {
		"\(k) over \(a) on lo0": _pk & {dst: a, family: f, flags: fl, dport: [if k == "syn" {41005}, 53211][0]}
	}
	"a connection to a public IPv4 address on en0": _pk & {iface: "en0", dst: "140.82.112.3", dport: 443}
}
_pfRefused: {
	"the owner's Ollama on 127.0.0.1": _pk & {dst: "127.0.0.1", dport: 11434}
	"the owner's Ollama on ::1": _pk & {dst: "::1", family: 6, dport: 11434}
	"another account's range on 127.0.0.1": _pk & {dst: "127.0.0.1", dport: 42005}
	"another account's range on ::1": _pk & {dst: "::1", family: 6, dport: 42005}
	"UDP outside its range on lo0": _pk & {dst: "127.0.0.1", proto: "udp", dport: 5353, flags: ""}
	"a LAN address on en1": _pk & {iface: "en1", dst: _lan, dport: 11434}
	"a CGNAT address on en1": _pk & {iface: "en1", dst: "100.64.0.7", dport: 443}
	"an IPv6 address on en1": _pk & {iface: "en1", dst: "2001:db8::1", family: 6, dport: 443}
	"the Mac's own LAN address on lo0, outside its range": _pk & {dst: _lan, dport: 11434}
}
_rnPfSeen: {"pr-a": _rnDone, "pr-b": _rnDone, "pr-c": _rnDone, "own": _rnAgent, "@pf": current: *true | bool}
// The lock's folder, and the manifest the install recorded beside it, standing in a scratch folder.
_rnDir: "/Library/Application Support/pronto-runners/shop-pr/runner"
_rnTree: "/Library/Application Support/pronto-runners/shop-pr/tree.mtree"
_rnRep: {(_rnDir): "@tmp/runner", (_rnTree): "@tmp/tree.mtree"}
_rnManRep: {"/s/runner.tar.gz": "@tmp/staged", (_rnAcc.host["shop-pr"].download.sha256): _rnTarSha, (_rnTree): "@tmp/tree.mtree"}
_rnMk: {(_rnDir + "/_work"): "@tmp/runner/_work", (_rnDir + "/_diag"): "@tmp/runner/_diag"}
_rnEnvRep: {(_rnDir): "@tmp/d"}
// A tarball's tree as mtree records it (a file's sha256, a link's target), and a folder that is it.
_rnX: hex.Encode(sha256.Sum256("x"))
_rnSpec: "/set type=file\n.               type=dir\nbin             type=dir\n    x           sha256digest=\(_rnX)\n..\nexternals       type=dir\nnode20          type=dir\nbin             type=dir\n    npm         type=link link=../lib/npm-cli.js\n..\n..\n..\n..\n"
// A scratch folder for the strip: ACLs on the folder, a file, a nested folder and a file outside the tree that a link inside names.
_rnStrip: {acls: ["runner", "runner/f", "runner/d", "outside/f"], files: {"runner/f": "x", "runner/d/g": "y", "outside/f": "o"}, links: "runner/out": "../outside/f", replace: {(_rnDir): "@tmp/runner", (_rnDir + "/_work"): "@tmp/runner/_work", (_rnDir + "/_diag"): "@tmp/runner/_diag", OUT: "@tmp/outside/f", LNK: "@tmp/runner/out"}}
_rnCl: {files: {"runner/bin/x": *"x" | string, "tree.mtree": _rnSpec}, links: "runner/externals/node20/bin/npm": *"../lib/npm-cli.js" | string, replace: _rnRep}
_rnReal:   rn.plans["bsoneca-mac"]
_rnTrusted: _rnAcc.host["shop-trusted"].hook.text
_rnPrHook: _rnAcc.host["shop-pr"].hook.text
_rnAutomerge: {GITHUB_WORKFLOW_REF: "acme/shop/.github/workflows/automerge.yml@refs/heads/main"}
// What the admits hook runs with: the account it names is the running one, and gh, git and jq are scripts in
// its PATH that are "root's" (the user running them, standing in for uid 0).
_rnOk: {user: *"@me" | string, homeMode: *0o700 | int, bin: {gh: "exit 0", git: "exit 0", jq: "exit 0"}, sub: {"rootuid=0": *"rootuid=@uid" | string, ...}, env: {...}}
_rnRefused: {
	"a pull request's event, even of the named workflow on main": _rnOk & {env: _rnAutomerge & {GITHUB_EVENT_NAME: "pull_request"}}
	"a pull_request_target's": _rnOk & {env: _rnAutomerge & {GITHUB_EVENT_NAME: "pull_request_target"}}
	"an event the workflow does not admit": _rnOk & {env: _rnAutomerge & {GITHUB_EVENT_NAME: "push"}}
	"another workflow": _rnOk & {env: {GITHUB_WORKFLOW_REF: "acme/shop/.github/workflows/ci.yml@refs/heads/main", GITHUB_EVENT_NAME: "workflow_run"}}
	"another repository's workflow of the same name": _rnOk & {env: {GITHUB_WORKFLOW_REF: "acme/other/.github/workflows/automerge.yml@refs/heads/main", GITHUB_EVENT_NAME: "workflow_run"}}
	"another ref": _rnOk & {env: {GITHUB_WORKFLOW_REF: "acme/shop/.github/workflows/automerge.yml@refs/heads/feat/x", GITHUB_EVENT_NAME: "workflow_run"}}
	"a tag": _rnOk & {env: {GITHUB_WORKFLOW_REF: "acme/shop/.github/workflows/automerge.yml@refs/tags/v1", GITHUB_EVENT_NAME: "workflow_run"}}
	"no workflow at all": _rnOk & {env: {}}
	"the wrong account": _rnOk & {user: "someone-else", env: _rnAutomerge & {GITHUB_EVENT_NAME: "workflow_run"}}
	"the wrong account, though a fake id on the job's PATH says the right one": _rnOk & {user: "someone-else", bin: id: "echo someone-else", env: _rnAutomerge & {GITHUB_EVENT_NAME: "workflow_run"}}
	"a home that is not mode 700": _rnOk & {homeMode: 0o755, env: _rnAutomerge & {GITHUB_EVENT_NAME: "workflow_run"}}
	"tools that are not root's": _rnOk & {sub: {"rootuid=0": "rootuid=999999"}, env: _rnAutomerge & {GITHUB_EVENT_NAME: "workflow_run"}}
	"a tool that is not found": _rnOk & {sub: {"gh git jq": "gh git jq nosuchtool"}, env: _rnAutomerge & {GITHUB_EVENT_NAME: "workflow_run"}}
}
// The probe's paths and groups pointed at a scratch folder (nothing there, unwritable, unreadable) and a group
// nobody is in, and a `security` that finds nothing: a clean account.
// The nc the probe runs, as a machine with the filter loaded has it: a listener (-l) stays up, a connection (-z -G 1 <address> <port>) is refused for the address:port pairs listed and accepted otherwise.
_rnNc: {_r: *"127.0.0.1:11434|127.0.0.1:5037|127.0.0.1:49000|::1:49000|fe80::1%lo0:49000" | string, out: "case \"$*\" in *-l*) exec sleep 20;; esac; case \"$4:$5\" in \(_r)) exit 1;; esac; exit 0"}
_rnPr: {user: "@me", bin: {security: *"exit 44" | string, nc: *(_rnNc & {}).out | string, lsof: *"exit 0" | string}, files: {...}, env: {...}, sub: {
	// Nothing on this machine answers on the probe ports unless a case says so: its own nc stands in for the real one.
	"/usr/bin/nc":                                "nc"
	"/usr/sbin/lsof":                           "lsof"
	"/Users/ci-trusted":                          *"@tmp/no1" | string
	"/Users/check":                               *"@tmp/no2" | string
	"/opt/homebrew/bin":                          *"@tmp/p1" | string
	"/Users/Shared/pronto/mise":                  *"@tmp/p2" | string
	"/Library/LaunchDaemons":                     *"@tmp/p3" | string
	"/Library/Application Support/pronto-runners": *"@tmp/p4" | string
	"admin|studio":                               *"nosuchg1|nosuchg2" | string
}}
_rnFaults: {
	"a gh login": {run: {files: "home/.config/gh/hosts.yml": "x"}, said: "hosts\\.yml exists$"}
	"a gcloud credential": {run: {files: "home/.config/gcloud/credentials.db": "x"}, said: "credentials\\.db exists$"}
	"a git credential": {run: {files: "home/.git-credentials": "x"}, said: "\\.git-credentials exists$"}
	"a Codex login": {run: {files: "home/.codex/auth.json": "x"}, said: "\\.codex/auth\\.json exists$"}
	"a Codex folder": {run: {files: "home/.codex/config.toml": "x"}, said: "\\.codex exists$"}
	"an ssh key": {run: {files: "home/.ssh/id_ed25519": "x"}, said: "id_ed25519 exists$"}
	"a keychain item for github.com": {run: {bin: security: "exit 0"}, said: "the keychain holds gh:github\\.com$"}
	"a writable /opt/homebrew/bin": {run: {files: "p1/x": ""}, said: "p1 is writable$"}
	"a writable shared mise store": {run: {files: "p2/x": ""}, said: "p2 is writable$"}
	"a writable /Library/LaunchDaemons": {run: {files: "p3/x": ""}, said: "p3 is writable$"}
	"a writable hooks folder": {run: {files: "p4/x": ""}, said: "p4 is writable$"}
	"a token-like variable": {run: {env: MY_API_TOKEN: "x"}, said: "MY_API_TOKEN looks like a token$"}
	"a secret-like variable": {run: {env: DEPLOY_SECRET: "x"}, said: "DEPLOY_SECRET looks like a token$"}
	// nc's arguments are -z -G 1 <address> <port>: the stub answers (exits 0, a connection) on the pairs it is not told to refuse.
	"a loopback port that answers (Ollama's)": {run: {bin: nc: (_rnNc & {_r: "127.0.0.1:5037|127.0.0.1:49000|::1:49000|fe80::1%lo0:49000"}).out}, said: "loopback reachable \\(PRONTO-1093\\): port 11434$"}
	"a loopback port that answers (adb's)": {run: {bin: nc: (_rnNc & {_r: "127.0.0.1:11434|127.0.0.1:49000|::1:49000|fe80::1%lo0:49000"}).out}, said: "loopback reachable \\(PRONTO-1093\\): port 5037$"}
	"a filter that is not loaded, though no service of the owner's answers": {run: {bin: nc: (_rnNc & {_r: "none"}).out}, said: "loopback filter not loaded \\(PRONTO-1093\\): a connection to the account's own listener on 127\\.0\\.0\\.1:49000 was not refused$"}
	"a filter that misses ::1": {run: {bin: nc: (_rnNc & {_r: "127.0.0.1:11434|127.0.0.1:5037|127.0.0.1:49000|fe80::1%lo0:49000"}).out}, said: "own listener on ::1:49000 was not refused$"}
	"a filter that misses fe80::1%lo0, an address of this machine that is not 127.0.0.1": {run: {bin: nc: (_rnNc & {_r: "127.0.0.1:11434|127.0.0.1:5037|127.0.0.1:49000|::1:49000"}).out}, said: "own listener on fe80::1%lo0:49000 was not refused$"}
	"a filter that blocks the account's own range on ::1 only": {run: {bin: nc: (_rnNc & {_r: "127.0.0.1:11434|127.0.0.1:5037|127.0.0.1:49000|::1:49000|fe80::1%lo0:49000|::1:41999"}).out}, said: "own range blocked \\(PRONTO-1093\\): a connection to the account's own listener on ::1:41999 was refused$"}
	"a filter that blocks the account's own range": {run: {bin: nc: (_rnNc & {_r: "127.0.0.1:11434|127.0.0.1:5037|127.0.0.1:49000|::1:49000|fe80::1%lo0:49000|127.0.0.1:41999"}).out}, said: "own range blocked \\(PRONTO-1093\\): a connection to the account's own listener on 127\\.0\\.0\\.1:41999 was refused$"}
	"a listener that cannot be opened": {run: {bin: lsof: "exit 1"}, said: "cannot open a listener on 127\\.0\\.0\\.1 \\(PRONTO-1093\\)$"}
	"a forbidden group": {run: {sub: "admin|studio": "@group|nosuchg2"}, said: "in group "}
	"another account's home that can be listed": {run: {files: "no1/x": ""}, said: "can list "}
	"the applier's own home that can be listed": {run: {files: "no2/x": ""}, said: "can list "}
}
