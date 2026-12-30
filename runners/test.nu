# The runners schema's refusals, each by a setup that breaks a rule: `./saytw --script tools.nu nu runners/test.nu`.
# What a setup renders is runners/tests.cue's (cue vet); what it must not be is here, since a CUE
# file cannot say that another fails.

def check [what: string, ok: bool] {
	if not $ok { error make {msg: $"runners/test.nu: ($what)"} }
	print $"ok  ($what)"
}

# Whether `cue vet` refuses a setup written beside the schema and the plan.
def refused [setup: string] {
	let dir = mktemp --directory
	cp runners/schema.cue runners/host.cue $dir
	$"package runners\n\nsetups: x: {github: owner: \"acme\"\n($setup)\n}\nplans: [string]: {home: \"/home/x\", user: \"x\"}\n" | save $"($dir)/x.cue"
	let out = do { cd $dir; ^cue vet -c . } | complete
	rm --recursive $dir
	$out.exit_code != 0
}

# The job-started hook of the fixture's trusted runner (tests.cue, "check-accounts"), rendered and run under a stubbed `id` and a mode-700 HOME, with
# the job's GITHUB_WORKFLOW_REF, GITHUB_EVENT_NAME as given: what it said and whether it exited 0. Only the admission case is under test here: an admitted job goes on
# to the home and tools checks (and passes or fails there by whether this machine has root-owned tools), a refused one stops at the case with the ref and event it saw.
def hook-says [workflow_ref: string, event: string] {
	let dir = mktemp --directory
	let text = (^cue export ./runners -e 'plans["check-accounts"].host["shop-trusted"].hook.text' --out text | complete)
	if $text.exit_code != 0 { error make {msg: $"runners/test.nu: cannot render the hook: ($text.stderr)"} }
	# The hook names its tools by absolute path and sets its own PATH: here its `id` is the stub (as tests/unit/probes.js does for the unit cases), found on a PATH that starts at the scratch folder.
	$text.stdout | str replace --all "/usr/bin/id" "id" | str replace "\nPATH=/usr/bin:/bin\n" $"\nPATH=($dir)/bin:/usr/bin:/bin\n" | save $"($dir)/job-started.sh"
	mkdir $"($dir)/bin" $"($dir)/home"
	^chmod 700 $"($dir)/home"
	"#!/bin/sh\necho ci-trusted\n" | save $"($dir)/bin/id"
	^chmod +x $"($dir)/bin/id"
	let r = (with-env {PATH: $"($dir)/bin:/usr/bin:/bin", HOME: $"($dir)/home", GITHUB_WORKFLOW_REF: $workflow_ref, GITHUB_EVENT_NAME: $event} { ^bash $"($dir)/job-started.sh" | complete })
	rm --recursive --force $dir
	{err: $r.stderr, ok: ($r.exit_code == 0)}
}
# Whether the hook stopped a job at the admission case: for a pull request's event its message names the event, for any other the ref and event it saw.
def refused-at-admission [workflow_ref: string, event: string] {
	let r = (hook-says $workflow_ref $event)
	let said = if ($event | str starts-with "pull_request") { $"refuses: event ($event)" } else { $"refuses: ($workflow_ref) \(($event)\)" }
	(not $r.ok) and ($r.err | str contains $said)
}

def main [] {
	let main = "acme/shop/.github/workflows"
	check "a trusted runner's hook admits a listed workflow on main and its event (it goes on to the home and tools checks)" (not (refused-at-admission $"($main)/automerge.yml@refs/heads/main" "workflow_run"))
	check "a trusted runner's hook refuses a pull_request event, even from an admitted workflow on main" (refused-at-admission $"($main)/automerge.yml@refs/heads/main" "pull_request")
	check "a trusted runner's hook refuses pull_request_target, which runs main's workflow with a pull request's content" (refused-at-admission $"($main)/automerge.yml@refs/heads/main" "pull_request_target")
	check "a trusted runner's hook refuses an admitted workflow on a branch" (refused-at-admission $"($main)/regenerate.yml@refs/heads/some-branch" "push")
	check "a trusted runner's hook refuses an admitted workflow on a pull request's merge ref" (refused-at-admission $"($main)/regenerate.yml@refs/pull/7/merge" "push")
	check "a trusted runner's hook refuses a workflow nobody listed, on main" (refused-at-admission $"($main)/other.yml@refs/heads/main" "push")
	check "a trusted runner's hook refuses a listed workflow on an event it was not listed for" (refused-at-admission $"($main)/regenerate.yml@refs/heads/main" "workflow_dispatch")
	check "a trusted runner's hook refuses a workflow of another repository, the same name and ref" (refused-at-admission "evil/shop/.github/workflows/regenerate.yml@refs/heads/main" "push")
	check "a trusted runner's hook refuses a job that names no workflow" (refused-at-admission "" "push")
	let tools = (hook-says $"($main)/automerge.yml@refs/heads/main" "workflow_run")
	check "a trusted runner's hook, for an admitted job, goes on to its next check (the tools: it passes where gh, git and jq are root's, else stops at the first missing or not root's)" ($tools.ok or ($tools.err =~ 'refuses: [a-z]+ (not found|is not root)'))
	check "a trusted runner's hook refuses a ref that only starts like main (main-x)" (refused-at-admission $"($main)/regenerate.yml@refs/heads/main-x" "push")
	check "a trusted runner's hook refuses a ref under main (main/x)" (refused-at-admission $"($main)/regenerate.yml@refs/heads/main/x" "push")
	check "a trusted runner's hook refuses a workflow file that only starts like a listed one (regenerate.yml.x)" (refused-at-admission $"($main)/regenerate.yml.x@refs/heads/main" "push")
	check "a trusted runner's hook refuses a workflow file that ends like a listed one (xregenerate.yml)" (refused-at-admission $"($main)/xregenerate.yml@refs/heads/main" "push")
	check "a trusted runner's hook refuses a tag ref of a listed workflow" (refused-at-admission $"($main)/regenerate.yml@refs/tags/v1" "push")

	check "a cluster's BuildKit emulates amd64 to say emulate" (refused "cluster: context: \"k\"\namd64: \"emulate\"\nscaleSets: s: repo: \"r\"")
	check "a Colima VM never emulates" (refused "cluster: colima: {}\namd64: \"emulate\"\nscaleSets: s: repo: \"r\"")
	check "a host has no BuildKit to emulate with" (refused "cluster: host: {}\namd64: \"emulate\"\nhostRunners: h: repo: \"r\"")
	check "amd64 is cloud-build, emulate or none" (refused "cluster: host: {}\namd64: \"qemu\"\nhostRunners: h: repo: \"r\"")
	check "a Mac's runner is arm64" (refused "cluster: host: arch: \"x64\"\nhostRunners: h: repo: \"r\"")
	check "a Mac's runner is a launchd agent" (refused "cluster: host: {}\nhostService: \"systemd\"\nhostRunners: h: repo: \"r\"")
	# A Linux runner that is fine, which the Linux refusals each break.
	let lx = "cluster: host: os: \"linux\"\naccounts: tr: role: \"trusted\"\n"
	let lxr = "hostRunners: h: {repo: \"r\", user: \"tr\", admits: [{workflow: \".github/workflows/cd.yml\", events: [\"schedule\"], jobs: [\"release\"]}]}"
	check "a Linux runner is a systemd unit" (refused $"($lx)hostService: \"launchd\"\n($lxr)")
	check "a cluster that emulates amd64 may say so" (not (refused "cluster: context: \"k\"\namd64: \"emulate\"\nbuildkit: emulate: [\"linux/amd64\"]\nscaleSets: s: repo: \"r\""))
	check "a Linux host on arm64 is fine" (not (refused $"($lx)($lxr)"))
	let lxa = "admits: [{workflow: \".github/workflows/cd.yml\", events: [\"schedule\"], jobs: [\"release\"]}]"
	let lxb = "bindReadOnly: [\"/home/tr/.local/bin/deno:/usr/bin/deno\"]"
	check "a Linux unit takes read-only bind mounts, one per entry" (not (refused $"($lx)hostRunners: h: {repo: \"r\", user: \"tr\", ($lxa), ($lxb)}"))
	check "a bind mount is source:target, absolute, with no space or shell metacharacter" (refused $"($lx)hostRunners: h: {repo: \"r\", user: \"tr\", ($lxa), bindReadOnly: [\"/a b:/usr/bin/x\"]}")
	check "a bind mount names its target" (refused $"($lx)hostRunners: h: {repo: \"r\", user: \"tr\", ($lxa), bindReadOnly: [\"/a/deno\"]}")
	check "a Mac's launchd agent has no bind mounts" (refused "cluster: host: {}\nhostRunners: h: {repo: \"r\", bindReadOnly: [\"/a:/b\"]}")
	check "a Linux account may keep a user manager with no login (linger)" (not (refused $"cluster: host: os: \"linux\"\naccounts: tr: {role: \"trusted\", linger: true}\nhostRunners: h: {repo: \"r\", user: \"tr\", ($lxa)}"))
	check "a Mac's account has no linger" (refused "cluster: host: {}\naccounts: tr: {role: \"trusted\", linger: true}\nhostRunners: h: {repo: \"r\"}")
	check "a Linux account's several release runners are fine" (not (refused $"($lx)hostRunners: {h: {repo: \"r\", user: \"tr\", ($lxa)}, i: {repo: \"r\", user: \"tr\", sharesAccount: true, ($lxa)}, j: {repo: \"r\", user: \"tr\", sharesAccount: true, ($lxa)}}"))
	check "no Linux runner runs as the applier, without a hook" (refused "cluster: host: os: \"linux\"\nhostRunners: h: repo: \"r\"")

	# Accounts: a runner of an account that is not a `pr` account has no policy to run without.
	let gh = "versions: gh: \"osx-arm64\": {url: \"https://example.invalid/gh.zip\", sha256: \"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\", member: \"gh\", binary: \"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\"}\n"
	let acc = $"cluster: host: {}\naccounts: {pr: {role: \"pr\", portBase: 41000}, tr: role: \"trusted\"}\n($gh)"
	let ok = "{workflow: \".github/workflows/a.yml\", events: [\"push\"]}"
	check "a trusted account's runner without admits fails closed" (refused $"($acc)hostRunners: h: {repo: \"r\", user: \"tr\"}")
	check "a trusted account's runner with an empty admits fails closed" (refused $"($acc)hostRunners: h: {repo: \"r\", user: \"tr\", admits: []}")
	check "a trusted account's runner with admits is fine" (not (refused $"($acc)hostRunners: h: {repo: \"r\", user: \"tr\", admits: [($ok)]}"))
	check "a pr account's runner is fine without admits" (not (refused $"($acc)hostRunners: h: {repo: \"r\", user: \"pr\"}"))
	check "a pr account's runner takes no admits" (refused $"($acc)hostRunners: h: {repo: \"r\", user: \"pr\", admits: [($ok)]}")
	check "a runner's account is one the setup names" (refused $"($acc)hostRunners: h: {repo: \"r\", user: \"ghost\"}")
	check "a runner that is the applier's own may admit workflows, and stays an agent" (not (refused $"($acc)hostRunners: h: {repo: \"r\", admits: [($ok)]}"))
	check "a runner that is the applier's own takes no daemon environment" (refused $"($acc)hostRunners: h: {repo: \"r\", env: A: \"b\"}")
	check "a trusted account's runner of an organization has no repository its workflow refs could name" (refused $"($acc)github: kind: \"org\"\nhostRunners: h: {user: \"tr\", admits: [($ok)]}")
	check "a trusted account's runner of an organization with a repository is fine" (not (refused $"($acc)github: kind: \"org\"\nhostRunners: h: {repo: \"r\", user: \"tr\", admits: [($ok)]}"))
	check "the applier's own runner of an organization that admits workflows needs a repository too" (refused $"($acc)github: kind: \"org\"\nhostRunners: h: {admits: [($ok)]}")
	check "an admitted workflow name has no space or shell metacharacter" (refused $"($acc)hostRunners: h: {repo: \"r\", user: \"tr\", admits: [{workflow: \".github/workflows/a b.yml\", events: [\"push\"]}]}")
	check "an admitted workflow name has no $ or ;" (refused $"($acc)hostRunners: h: {repo: \"r\", user: \"tr\", admits: [{workflow: \".github/workflows/a$x;rm.yml\", events: [\"push\"]}]}")
	check "an admitted workflow is a file of .github/workflows" (refused $"($acc)hostRunners: h: {repo: \"r\", user: \"tr\", admits: [{workflow: \"scripts/a.yml\", events: [\"push\"]}]}")
	check "an admitted ref carries no shell metacharacters" (refused $"($acc)hostRunners: h: {repo: \"r\", user: \"tr\", admits: [{workflow: \".github/workflows/a.yml\", ref: \"x\\\"; rm\", events: [\"push\"]}]}")
	check "a Linux account is trusted, never pr" (refused "cluster: host: os: \"linux\"\naccounts: pr: role: \"pr\"\nhostRunners: h: {repo: \"r\", user: \"pr\"}")
	check "a trusted account's runner needs the gh it puts on its PATH pinned" (refused "cluster: host: {}\naccounts: tr: role: \"trusted\"\nhostRunners: h: {repo: \"r\", user: \"tr\", admits: [{workflow: \".github/workflows/a.yml\", events: [\"push\"]}]}")
	check "an existing account is an owner, trusted with nothing" (refused $"($acc)accounts: me: {role: \"trusted\", existing: true}")
	check "an owner account is one already on the machine" (refused $"($acc)accounts: me: role: \"owner\", existing: false")
	check "an owner account, existing, is fine" (not (refused $"($acc)accounts: me: {role: \"owner\", existing: true}\nhostRunners: h: {repo: \"r\"}"))
	check "no runner runs as an owner account" (refused $"($acc)accounts: me: {role: \"owner\", existing: true}\nhostRunners: h: {repo: \"r\", user: \"me\"}")
	check "two runners never share an account" (refused $"($acc)hostRunners: {a: {repo: \"r\", user: \"pr\"}, b: {repo: \"r\", user: \"pr\"}}")
	check "a runner that says sharesAccount needs another runner of that account" (refused $"($acc)hostRunners: {b: {repo: \"r\", user: \"pr\", sharesAccount: true}}")
	check "several sharers of one account are fine" (not (refused $"($acc)hostRunners: {a: {repo: \"r\", user: \"pr\"}, b: {repo: \"r\", user: \"pr\", sharesAccount: true}, c: {repo: \"r\", user: \"pr\", sharesAccount: true}}"))
	check "a sharer with no account is refused" (refused $"($acc)hostRunners: {a: {repo: \"r\", user: \"pr\"}, b: {repo: \"r\", sharesAccount: true}}")
	check "two sharers and no runner of the account are refused" (refused $"($acc)hostRunners: {b: {repo: \"r\", user: \"pr\", sharesAccount: true}, c: {repo: \"r\", user: \"pr\", sharesAccount: true}}")
	check "a sharer may follow the runner it shares an account with" (not (refused $"($acc)hostRunners: {a: {repo: \"r\", user: \"pr\"}, b: {repo: \"r\", user: \"pr\", sharesAccount: true}}"))
	check "two runners of different accounts are fine" (not (refused $"($acc)hostRunners: {a: {repo: \"r\", user: \"pr\"}, b: {repo: \"r\", user: \"tr\", admits: [($ok)]}}"))
	check "the applier's own runners may be many" (not (refused $"($acc)hostRunners: {a: {repo: \"r\"}, b: {repo: \"r\"}}"))
	check "a runner's work folder is a plain name" (refused $"($acc)hostRunners: h: {repo: \"r\", work: \"a b\"}")
	check "a runner's work folder is not .." (refused $"($acc)hostRunners: h: {repo: \"r\", work: \"..\"}")
	# A pr account's loopback ports (PRONTO-1093): what the packet filter lets it connect to, and the stacks' range, are one fact.
	let pr = "cluster: host: {}\naccounts: {a: role: \"pr\", b: role: \"pr\"}\nhostRunners: {x: {repo: \"r\", user: \"a\"}, y: {repo: \"r\", user: \"b\"}}\n"
	let pins = "accounts: {a: portBase: 41000, b: portBase: 42000}\n"
	check "pr accounts' ports are fine pinned" (not (refused $"($pr)($pins)"))
	check "a pr account's port base is always written: a default by its place would move the ports of the accounts after one that leaves" (refused $"($pr)accounts: a: portBase: 41000")
	check "two pr accounts never share a port base" (refused $"($pr)accounts: {a: portBase: 44000, b: portBase: 44000}")
	check "a port base is below the applier's own slots (33000 x 80) no more: 41000 at least" (refused $"($pr)accounts: {a: portBase: 40000, b: portBase: 42000}")
	check "a port base is a multiple of 1000" (refused $"($pr)accounts: {a: portBase: 41500, b: portBase: 42000}")
	check "a port base ends below the host's ephemeral ports: 48000 at most" (refused $"($pr)accounts: {a: portBase: 49000, b: portBase: 42000}")
	check "a pr account has no more than 10 slots, so no more than its 1000 ports" (refused $"($pr)($pins)accounts: a: portSlots: 11")
	check "a trusted account has no port base" (refused "cluster: host: {}\naccounts: t: {role: \"trusted\", portBase: 41000}\nhostRunners: {}")
	let many = (0..8 | each {|i| $"p($i): {role: \"pr\", portBase: (41000 + 1000 * $i)}"} | str join ", ")
	check "no more pr accounts than there are ranges (eight)" (refused $"cluster: host: {}\naccounts: {($many)}")
	check "a hook probes at least one port" (refused $"($pr)($pins)probePorts: []")
	check "a probe port is a port" (refused $"($pr)($pins)probePorts: [70000]")
	check "a created account's group is its own" (refused $"($acc)accounts: other: {role: \"pr\", group: \"staff\"}")
}
