// release-cron's keyless rehearsal (PRONTO-2544 part B, ../../release-cron/cron.js): the account asked for, the wrapper's argv, its verdict line.
package unit

_rehearseSha: "1234567890123456789012345678901234567890"

cases: {
	"the account asked for is pronto-rehearse-<N> and nothing else": {suite: "cron", steps: [
		{call: "cron.rehearseAs", args: [{PRONTO_REHEARSE_AS: "pronto-rehearse-3"}], expect: {n: "3"}},
		{call: "cron.rehearseAs", args: [{PRONTO_REHEARSE_AS: "pronto-rehearse-12"}], expect: {n: "12"}},
		{call: "cron.rehearseAs", args: [{PRONTO_REHEARSE_AS: "pronto-rehearse-"}], expect: null, why: "no number"},
		{call: "cron.rehearseAs", args: [{PRONTO_REHEARSE_AS: "pronto-rehearse-x"}], expect: null},
		{call: "cron.rehearseAs", args: [{PRONTO_REHEARSE_AS: "pronto-rehearse-3 "}], expect: null, why: "anchored at both ends"},
		{call: "cron.rehearseAs", args: [{PRONTO_REHEARSE_AS: "root"}], expect: null},
		{call: "cron.rehearseAs", args: [{PRONTO_REHEARSE_AS: ""}], expect: null},
		{call: "cron.rehearseAs", args: [{}], expect: null, why: "unset"},
	]}
	"a wrapped run looks for its slot in the account's pool and checkout": {suite: "cron", steps: [
		{call: "cron.rehearsePool", args: ["3"], expect: "/Library/pronto-pools/pronto-rehearse-3"},
		{call: "cron.rehearseDir", args: ["3", "brawl-chess", "apps/brawl-chess"], expect: "/Users/pronto-rehearse-3/rehearse/brawl-chess/apps/brawl-chess"},
	]}
	"a wrapped spawn is sudo -n of the wrapper with the env as words, and inherits nothing": {suite: "cron", steps: [
		{call: "cron.wrapSpawn", args: ["rehearsal", ["./saytw", "verify@local"], {env: {A: "1", STACK_PRIORITY: "release"}, clearEnv: true}, {n: "3", app: "brawl-chess", appRel: "apps/brawl-chess", sha: _rehearseSha, lockpid: 4242}], expect: {cmd: "/usr/bin/sudo", args: ["-n", "/Library/pronto-tools/rehearse", "run", "3", "brawl-chess", "apps/brawl-chess", _rehearseSha, "rehearsal", "4242", "STACK_PRIORITY=release", "--", "./saytw", "verify@local"], env: {PATH: "/usr/bin:/bin"}, clearEnv: true}},
		{call: "cron.wrapSpawn", args: ["android", ["./a.sh"], {env: {}, clearEnv: true}, {n: "0", app: "x", appRel: "x", sha: _rehearseSha, lockpid: 1}], expect: {cmd: "/usr/bin/sudo", args: ["-n", "/Library/pronto-tools/rehearse", "run", "0", "x", "x", _rehearseSha, "android", "1", "--", "./a.sh"], env: {PATH: "/usr/bin:/bin"}, clearEnv: true}, why: "an empty env is no words"},
	]}
	"with no account asked the spawns are exactly what they were": {suite: "cron", steps: [
		{call: "cron.wrapSpawn", args: ["rehearsal", ["./saytw", "verify@local"], {env: {A: "1", REHEARSE_LIVE: "abc123", REHEARSE_COMMIT: "def456", STACK_WAIT_MINUTES: "525600", STACK_PRIORITY: "release"}, clearEnv: true}, null], expect: {env: {A: "1", REHEARSE_LIVE: "abc123", REHEARSE_COMMIT: "def456", STACK_WAIT_MINUTES: "525600", STACK_PRIORITY: "release"}, clearEnv: true}, why: "the same value rehearsalSpawn gives for these inputs (cron_round4.cue)"},
		{call: "cron.rehearsalSpawn", args: [{A: "1"}, "abc123", true, "def456"], expect: {env: {A: "1", REHEARSE_LIVE: "abc123", REHEARSE_COMMIT: "def456", STACK_WAIT_MINUTES: "525600", STACK_PRIORITY: "release"}, clearEnv: true}},
		{call: "cron.wrapSpawn", args: ["android", ["./a.sh"], {env: {PATH: "/p", STACK_WAIT_MINUTES: "525600"}, clearEnv: true}, null], expect: {env: {PATH: "/p", STACK_WAIT_MINUTES: "525600"}, clearEnv: true}},
		{call: "cron.androidSpawn", args: [{PATH: "/p"}], expect: {env: {PATH: "/p", STACK_WAIT_MINUTES: "525600"}, clearEnv: true}},
	]}
	"the wrapper's verdict line counts only when commit, kind and exit agree": {suite: "cron", steps: [
		{call: "cron.handoffCode", args: ["\(_rehearseSha) rehearsal 0 1234", _rehearseSha, "rehearsal", 0], expect: 0},
		{call: "cron.handoffCode", args: ["\(_rehearseSha) rehearsal 1 1234\n", _rehearseSha, "rehearsal", 1], expect: 1, why: "a trailing newline is fine"},
		{call: "cron.handoffCode", args: ["\(_rehearseSha) android 0 9", _rehearseSha, "android", 0], expect: 0},
		{call: "cron.handoffCode", args: ["\(_rehearseSha) rehearsal 0 1234", _rehearseSha, "rehearsal", 1], expect: 3, why: "the exit disagrees"},
		{call: "cron.handoffCode", args: ["\(_rehearseSha) rehearsal 0 1234", _rehearseSha, "android", 0], expect: 3, why: "another kind"},
		{call: "cron.handoffCode", args: ["\(_rehearseSha) rehearsal 0 1234", "abcdef0123456789012345678901234567890123", "rehearsal", 0], expect: 3, why: "another commit"},
		{call: "cron.handoffCode", args: ["", _rehearseSha, "rehearsal", 0], expect: 3, why: "no line"},
		{call: "cron.handoffCode", args: [null, _rehearseSha, "rehearsal", 0], expect: 3},
		{call: "cron.handoffCode", args: ["garbage", _rehearseSha, "rehearsal", 0], expect: 3},
	]}
	"a name that is no account fails closed; unset and empty do not ask": {suite: "cron", steps: [
		{call: "cron.rehearseInvalid", args: [{PRONTO_REHEARSE_AS: "pronto-rehearse-"}], expect: true},
		{call: "cron.rehearseInvalid", args: [{PRONTO_REHEARSE_AS: "pronto-rehearse-x"}], expect: true},
		{call: "cron.rehearseInvalid", args: [{PRONTO_REHEARSE_AS: "root"}], expect: true},
		{call: "cron.rehearseInvalid", args: [{PRONTO_REHEARSE_AS: "pronto-rehearse-3"}], expect: false},
		{call: "cron.rehearseInvalid", args: [{PRONTO_REHEARSE_AS: ""}], expect: false},
		{call: "cron.rehearseInvalid", args: [{}], expect: false},
	]}
	"the wrapper is told an allowlist of the env, never a secret": {suite: "cron", steps: [
		{call: "cron.wrapEnv", args: [{GH_TOKEN: "t", CLOUDFLARE_API_TOKEN: "c", ACTIONS_ID_TOKEN_REQUEST_TOKEN: "a", HOME: "/h", PATH: "/p", SLOW: "1", STACK_PRIORITY: "release", STACK_WAIT_MINUTES: "525600", REHEARSE_COMMIT: "d", STACK_URL: "http://u:pw@h/", STACK_PASSPHRASE: "x", LANG: "C", RANDOM_X: "y"}], expect: {SLOW: "1", STACK_PRIORITY: "release", STACK_WAIT_MINUTES: "525600", REHEARSE_COMMIT: "d", LANG: "C"}, why: "names off the list, secret names and a password in a URL are dropped"},
		{call: "cron.wrapSpawn", args: ["rehearsal", ["./saytw", "verify@local"], {env: {GH_TOKEN: "t0k", CLOUDFLARE_API_TOKEN: "c0k", ACTIONS_ID_TOKEN_REQUEST_TOKEN: "a0k", SLOW: "1"}, clearEnv: true}, {n: "3", app: "x", appRel: "x", sha: _rehearseSha, lockpid: 1}], expect: {cmd: "/usr/bin/sudo", args: ["-n", "/Library/pronto-tools/rehearse", "run", "3", "x", "x", _rehearseSha, "rehearsal", "1", "SLOW=1", "--", "./saytw", "verify@local"], env: {PATH: "/usr/bin:/bin"}, clearEnv: true}},
	]}
	"a wrapped child is named in the log up to its app, never its env words": {suite: "cron", steps: [
		{call: "cron.wrapLabel", args: ["/usr/bin/sudo", ["-n", "/Library/pronto-tools/rehearse", "run", "3", "x", "x", _rehearseSha, "rehearsal", "1", "SLOW=1", "--", "./saytw"]], expect: "/usr/bin/sudo -n /Library/pronto-tools/rehearse run 3 x"},
		{call: "cron.wrapLabel", args: ["./saytw", ["verify@local"]], expect: "./saytw verify@local"},
	]}
	"the wrapper's stop names the account, the app and the run's pid; a holder pid is a positive integer": {suite: "cron", steps: [
		{call: "cron.wrapStop", args: ["3", "brawl-chess", 4242], expect: ["-n", "/Library/pronto-tools/rehearse", "stop", "3", "brawl-chess", "4242"]},
		{call: "cron.holderPid", args: ["4242"], expect: true},
		{call: "cron.holderPid", args: ["0"], expect: false},
		{call: "cron.holderPid", args: ["12abc"], expect: false},
		{call: "cron.holderPid", args: [""], expect: false},
		{call: "cron.holderPid", args: ["-1"], expect: false},
	]}
}

// rehearsal.select (PRONTO-3381): the rehearsal's env carries REHEARSE_SELECT=shadow for "shadow", and for "on" too (it behaves as
// "shadow" until the follow-up), nothing for "off", and an inherited one is dropped.
cases: {
	"rehearsal.select reaches the rehearsal as REHEARSE_SELECT, and \"on\" is still shadow": {suite: "cron", steps: [
		{call: "cron.rehearsalSpawn", args: [{A: "1"}, null, true, "def456", null, "shadow"], expect: {env: {A: "1", REHEARSE_COMMIT: "def456", REHEARSE_SELECT: "shadow", STACK_WAIT_MINUTES: "525600", STACK_PRIORITY: "release"}, clearEnv: true}},
		{call: "cron.rehearsalSpawn", args: [{A: "1"}, null, true, "def456", null, "on"], expect: {env: {A: "1", REHEARSE_COMMIT: "def456", REHEARSE_SELECT: "shadow", STACK_WAIT_MINUTES: "525600", STACK_PRIORITY: "release"}, clearEnv: true}, why: "on may not skip anything until the follow-up"},
		{call: "cron.rehearsalSpawn", args: [{A: "1", REHEARSE_SELECT: "shadow"}, null, true, "def456", null, "off"], expect: {env: {A: "1", REHEARSE_COMMIT: "def456", STACK_WAIT_MINUTES: "525600", STACK_PRIORITY: "release"}, clearEnv: true}, why: "off sets none, and the shell's is not inherited"},
		{call: "cron.rehearsalEnv", args: [{A: "1", REHEARSE_SELECT: "on"}, null, true, "def456"], expect: {A: "1", REHEARSE_COMMIT: "def456"}, why: "no select given: as it was"},
		{call: "cron.wrapEnv", args: [{REHEARSE_SELECT: "shadow", HOME: "/h"}], expect: {REHEARSE_SELECT: "shadow"}, why: "the keyless wrapper passes it on"},
	]}
}

cases: "the rehearsal's env drops the runner's ledger and selection variables a shell left": {suite: "cron", steps: [
	{call: "cron.rehearsalEnv", args: [{A: "1", SCENARIOS_LEDGER: "/l", SCENARIOS_LEDGER_COMMIT: "c", SCENARIOS_LEDGER_REHEARSAL: "r", SCENARIOS_REUSE: "1", SCENARIOS_BASE: "b", ONLY_ABSENT: "pass"}, null, true, "def456"], expect: {A: "1", REHEARSE_COMMIT: "def456"}, why: "the rehearse command sets what it wants, inside the child"},
]}
