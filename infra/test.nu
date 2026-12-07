# Every plan the suite builds, exported whole and validated by OpenTofu: `./saytw --script tools.nu
# nu infra/test.nu` from this repository's root. tests.cue holds fields of each plan and passes
# for a plan that cannot be exported; this exports each in a folder of its own (with the file a
# secret reads beside it), then runs `tofu init -backend=false` and `tofu validate`, and fails on
# any error. The example is one of them. plan_test.nu runs first: the saved-plan lifecycle of plan.nu.

# A step that failed says what it printed.
def check [what: string, ok: bool, --said: string = ""] {
	if not $ok {
		if ($said | is-not-empty) { print --stderr $said }
		error make {msg: $"infra/test.nu: ($what)"}
	}
	print $"ok  ($what)"
}

# The plans of tests.cue and the example, each as the cue expression that exports it.
const plans = [
	[./infra _plan.tofu]
	[./infra _new.tofu]
	[./infra _svc.tofu]
	[./infra _draft.tofu]
	[./infra _binding.tofu]
	[./infra _order.tofu]
	[./infra _named.tofu]
	[./infra _two.tofu]
	[./infra _fire.tofu]
	[./infra _found.tofu]
	[./infra _foundGrant.tofu]
	[./infra _watch.tofu]
	[./infra _uptime.tofu]
	[./infra _metric.tofu]
	[./infra _subscriber.tofu]
	[./infra _subDraft.tofu]
	[./infra _wif.tofu]
	[./infra _retire.tofu]
	[./infra _always.tofu]
	[./infra _forget.tofu]
	[./examples/infra plan.tofu]
]

def main [] {
	let root = pwd
	# The saved-plan lifecycle (plan.nu) against a stub tofu, in a nu of its own.
	let lifecycle = ^$nu.current-exe infra/plan_test.nu | complete
	check "infra/plan.nu's saved-plan lifecycle (plan_test.nu)" ($lifecycle.exit_code == 0) --said $"($lifecycle.stdout)($lifecycle.stderr)"
	let work = mktemp --directory
	let tofu = ["exec" "opentofu@1.13.2" "--" "tofu"]
	# The CUE this repository pins, the way tofu is run: nothing is taken from the PATH.
	let cue = ["exec" $"github:cue-lang/cue@(open .mise.toml | get tools | get 'github:cue-lang/cue')" "--" "cue"]
	# plugin.nu, and the verbs' own snippets (say.cue.txt, exported to JSON) run in folders of their own against a local git repository.
	cp infra/say.cue.txt ($work | path join say.cue)
	^mise ...$cue export ($work | path join say.cue) --out json | save --force ($work | path join say.json)
	# A folder's keep_going: true conflicts with verify's and release's.
	for v in [verify release] {
		let conflict = ($work | path join $"conflict-($v)")
		mkdir $conflict
		cp infra/say.cue.txt ($conflict | path join say.cue)
		$"package say\nsay: ($v): keep_going: true\n" | save --force ($conflict | path join folder.cue)
		let merged = ^mise ...$cue export ($conflict | path join say.cue) ($conflict | path join folder.cue) --out json | complete
		check $"a folder's keep_going: true conflicts with ($v)'s" ($merged.exit_code != 0)
	}
	let fetching = ^$nu.current-exe infra/plugin_test.nu ($work | path join say.json) | complete
	check "infra/plugin.nu and the verbs' snippets (plugin_test.nu)" ($fetching.exit_code == 0) --said $"($fetching.stdout)($fetching.stderr)"
	for p in $plans {
		let name = $"($p.0)/($p.1)" | str replace --all --regex '[^a-zA-Z0-9]+' "_"
		let dir = $work | path join $name
		mkdir ($dir | path join config) ($dir | path join tofu)
		"x" | save ($dir | path join config token.txt)
		{topic: "alerts-a", subscription: "alerts-a-inbox", channel: "a", ackDeadlineSeconds: 60, messageRetentionDuration: "604800s"} | to json | save ($dir | path join config subscriber.json)
		[{name: "a", displayName: "A", expr: "vector(1) > 0", duration: "120s", severity: "page", documentation: "a", labels: {app: "a"}}] | to json | save ($dir | path join config alerts.json)
		let exported = ^mise ...$cue export $p.0 -e $p.1 --out json | complete
		check $"($p.0) ($p.1) exports whole" ($exported.exit_code == 0) --said $exported.stderr
		$exported.stdout | save ($dir | path join tofu main.tf.json)
		# From the folder, so that mise reads no config of this repository.
		cd $dir
		let init = ^mise ...$tofu -chdir=tofu init -backend=false -input=false | complete
		check $"($p.0) ($p.1) inits" ($init.exit_code == 0) --said $"($init.stdout)($init.stderr)"
		let valid = ^mise ...$tofu -chdir=tofu validate -no-color | complete
		check $"($p.0) ($p.1) validates" ($valid.exit_code == 0) --said $"($valid.stdout)($valid.stderr)"
		cd $root
	}
	rm --recursive --force $work
}
