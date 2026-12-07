# The saved-plan lifecycle (plan.nu) against a stub tofu: no OpenTofu, no cloud. `nu infra/plan_test.nu`; infra/test.nu runs it.
# The stub's plan writes the fixture to the file it was told, show reads it back, apply logs which plan it applied.

use plan.nu *

def check [what: string, ok: bool] {
	if not $ok { error make {msg: $"infra/plan_test.nu: ($what)"} }
	print $"ok  ($what)"
}

# Whether the closure fails with an error whose message holds the text.
def refuses [run: closure, text: string] {
	try { do $run; false } catch {|e| $e.msg | str contains $text }
}

def change [address: string, actions: list<string>, --type: string = "t", --policy: string = ""] {
	{address: $address, type: $type, change: {actions: $actions, before: {deletion_policy: $policy}}}
}

# A tofu that plans with `code`, writing the fixture (marked, so two plans differ) to the file asked for.
# The flags plan.nu must pass are asserted, so dropping one fails here. --show-code fails show; --unreadable writes a
# plan without format_version.
def stub [dir: string, mark: string, --code: int = 0, --changes: list = [], --show-code: int = 0, --unreadable] {
	{|a|
		if $a.0 == "plan" {
			if not ("-input=false" in $a and "-detailed-exitcode" in $a) { error make {msg: $"stub: plan without its flags: ($a)"} }
			let out = ($a | where {|x| $x | str starts-with "-out="} | first | str replace "-out=" "")
			let body = if $unreadable { {mark: $mark} } else { {format_version: "1.2", mark: $mark, resource_changes: $changes} }
			$body | to json | save --force ($dir | path join $out)
			{exit_code: $code, stdout: "planned", stderr: $"plan failed ($code)"}
		} else if $a.0 == "show" {
			if $a.1 != "-json" { error make {msg: $"stub: show without -json: ($a)"} }
			if $show_code != 0 { return {exit_code: $show_code, stdout: "", stderr: "show broke"} }
			{exit_code: 0, stdout: (open --raw ($dir | path join $a.2)), stderr: ""}
		} else {
			if not ("-input=false" in $a) { error make {msg: $"stub: apply without -input=false: ($a)"} }
			$"(open --raw ($dir | path join $a.2) | from json | get mark)\n" | save --append ($dir | path join applied.log)
			{exit_code: 0, stdout: "applied", stderr: ""}
		}
	}
}

def files [dir: string] { glob ($dir | path join "*") | path basename | sort }
def applied [dir: string] { if ($dir | path join applied.log | path exists) { open --raw ($dir | path join applied.log) | str trim | lines } else { [] } }
# Each case's folder, under one root removed at the end.
def fresh [] { mktemp --directory --tmpdir-path $env.PLAN_TEST_ROOT }
def plans [dir: string] { files $dir | where {|f| $f | str starts-with "plan-"} }

def main [] {
	$env.PLAN_TEST_ROOT = (mktemp --directory)
	hide-env --ignore-errors INFRA_ALLOW_DESTROY
	let del = [(change "g.a" ["delete"])]

	# The digest claim applies, and leaves nothing but the log.
	let d = fresh
	let a = (saved-plan make --dir $d --tofu (stub $d A))
	check "make keeps plan-<sha>.tfplan, returns the digest" ((plans $d) == [$"plan-($a.sha).tfplan"] and $a.sha =~ '^[0-9a-f]{64}$' and not $a.changed)
	check "the kept plan is mode 600" ((ls --long ($d | path join $"plan-($a.sha).tfplan") | get mode.0) == "rw-------")
	check "the kept plan is named for the hash of its bytes" ((open --raw ($d | path join $"plan-($a.sha).tfplan") | hash sha256) == $a.sha)
	saved-plan apply $a.sha --dir $d --tofu (stub $d A)
	check "the digest claim applies the plan and removes it" ((applied $d) == ["A"] and (plans $d | is-empty) and (files $d | where {|f| $f | str contains "claim"} | is-empty))

	# A tofu that says 2 publishes first, then fails.
	let d = fresh
	check "exit 2 errors after publishing" (refuses {|| saved-plan make --dir $d --tofu (stub $d A --code 2)} "the live state differs from the plan's source")
	check "exit 2 left the plan to release" ((plans $d | length) == 1)

	# A wrong digest is refused and leaves the file.
	let d = fresh
	let a = (saved-plan make --dir $d --tofu (stub $d A))
	check "a malformed digest is refused" (refuses {|| saved-plan apply "abc" --dir $d --tofu (stub $d A)} "INFRA_PLAN_SHA256")
	check "a wrong digest is refused: no plan" (refuses {|| saved-plan apply ("0" | fill -c 0 -w 64) --dir $d --tofu (stub $d A)} "no plan")
	check "a wrong digest leaves the file" ((plans $d) == [$"plan-($a.sha).tfplan"] and (applied $d | is-empty))

	# A stale release: make A, make B, apply A. B stays, with B's bytes.
	let d = fresh
	let a = (saved-plan make --dir $d --tofu (stub $d A))
	let b = (saved-plan make --dir $d --tofu (stub $d B))
	saved-plan apply $a.sha --dir $d --tofu (stub $d A)
	check "a stale release applies A" ((applied $d) == ["A"])
	check "a stale release leaves plan-B with B's bytes" ((plans $d) == [$"plan-($b.sha).tfplan"] and (open --raw ($d | path join $"plan-($b.sha).tfplan") | hash sha256) == $b.sha)

	# A double claim: the second finds no plan.
	let d = fresh
	let a = (saved-plan make --dir $d --tofu (stub $d A))
	saved-plan apply $a.sha --dir $d --tofu (stub $d A)
	check "a double claim fails with no plan" (refuses {|| saved-plan apply $a.sha --dir $d --tofu (stub $d A)} "no plan")
	check "a double claim applied once" ((applied $d) == ["A"])

	# Bytes swapped after publish: refused, and only the claimed file goes.
	let d = fresh
	let a = (saved-plan make --dir $d --tofu (stub $d A))
	let b = (saved-plan make --dir $d --tofu (stub $d B))
	"swapped" | save --force ($d | path join $"plan-($a.sha).tfplan")
	check "swapped bytes are refused" (refuses {|| saved-plan apply $a.sha --dir $d --tofu (stub $d A)} "not the one whose digest")
	check "swapped bytes remove only the claimed file" ((plans $d) == [$"plan-($b.sha).tfplan"] and (files $d | where {|f| $f | str contains "claim"} | is-empty) and (applied $d | is-empty))

	# Deletes: refused without INFRA_ALLOW_DESTROY=1, passed with it.
	let d = fresh
	check "a delete is refused" (refuses {|| saved-plan make --dir $d --tofu (stub $d A --changes $del)} "the plan deletes g.a")
	check "a refused delete publishes nothing and leaves no scratch" ((files $d) == [])
	let a = (with-env {INFRA_ALLOW_DESTROY: "1"} { saved-plan make --dir $d --tofu (stub $d A --changes $del) })
	check "INFRA_ALLOW_DESTROY=1 passes a delete" ((plans $d | length) == 1)
	check "INFRA_ALLOW_DESTROY=0 does not" (refuses {|| with-env {INFRA_ALLOW_DESTROY: "0"} { saved-plan make --dir $d --tofu (stub $d A --changes $del) } } "the plan deletes")
	check "a release re-checks the deletes" (refuses {|| saved-plan apply $a.sha --dir $d --tofu (stub $d A --changes $del)} "the plan deletes")
	check "a refused release gives the plan back and leaves no claim" ((plans $d) == [$"plan-($a.sha).tfplan"] and (files $d | where {|f| $f | str contains "claim"} | is-empty))

	# The ABANDON secret-version spare.
	let spare = {|c| $c.type == 'google_secret_manager_secret_version' and ($c.change.before?.deletion_policy? == 'ABANDON') }
	let d = fresh
	saved-plan make --dir $d --spare $spare --tofu (stub $d A --changes [(change "v.a" ["delete" "create"] --type google_secret_manager_secret_version --policy ABANDON)])
	check "the ABANDON secret-version delete passes" ((plans $d | length) == 1)
	let d = fresh
	check "the same delete without ABANDON is refused" (refuses {|| saved-plan make --dir $d --spare $spare --tofu (stub $d A --changes [(change "v.a" ["delete" "create"] --type google_secret_manager_secret_version --policy DELETE)])} "the plan deletes v.a")

	# A refusing --check publishes nothing and leaves no scratch file.
	let d = fresh
	check "a refusing check refuses" (refuses {|| saved-plan make --dir $d --check {|rc| error make {msg: "no thanks"} } --tofu (stub $d A)} "no thanks")
	check "a refusing check leaves no file" ((files $d) == [])

	# Any exit but 0 and 2 publishes nothing.
	for code in [1 3] {
		let d = fresh
		check $"tofu exit ($code) errors with its stderr" (refuses {|| saved-plan make --dir $d --tofu (stub $d A --code $code)} $"plan failed ($code)")
		check $"tofu exit ($code) publishes nothing" ((files $d) == [])
	}

	# Another run's plan is never removed by a failing one.
	let d = fresh
	let a = (saved-plan make --dir $d --tofu (stub $d A))
	try { saved-plan make --dir $d --tofu (stub $d B --code 1) }
	check "a failing make leaves another plan alone" ((plans $d) == [$"plan-($a.sha).tfplan"])

	# The credentials reach tofu, apply's own where given.
	let d = fresh
	let probe = {|a| $env.PROBE | save --append ($d | path join probe.log); (stub $d A) | do $in $a }
	let p = (saved-plan make --dir $d --creds {|| {PROBE: "plan;"} } --tofu $probe)
	saved-plan apply $p.sha --dir $d --creds {|| {PROBE: "show;"} } --apply-creds {|| {PROBE: "apply;"} } --tofu $probe
	check "plan, show and apply each get their credentials" ((open --raw ($d | path join probe.log)) == "plan;plan;show;apply;")

	# A credential that can't be read gives the plan back, and the apply never runs; a retry then applies it.
	let d = fresh
	let a = (saved-plan make --dir $d --tofu (stub $d A))
	check "apply credentials that fail refuse" (refuses {|| saved-plan apply $a.sha --dir $d --apply-creds {|| error make {msg: "keychain locked"} } --tofu (stub $d A)} "keychain locked")
	check "failed apply credentials keep the plan, apply nothing, leave no claim" ((plans $d) == [$"plan-($a.sha).tfplan"] and (applied $d | is-empty) and (files $d | where {|f| $f | str contains "claim"} | is-empty))
	check "show credentials that fail keep the plan too" ((refuses {|| saved-plan apply $a.sha --dir $d --creds {|| error make {msg: "denied"} } --tofu (stub $d A)} "denied") and (plans $d) == [$"plan-($a.sha).tfplan"])
	saved-plan apply $a.sha --dir $d --tofu (stub $d A)
	check "a retry once fixed applies the kept plan" ((applied $d) == ["A"] and (plans $d | is-empty))

	# A refused release never reads the apply's credentials.
	let d = fresh
	let a = (with-env {INFRA_ALLOW_DESTROY: "1"} { saved-plan make --dir $d --tofu (stub $d A --changes $del) })
	try { saved-plan apply $a.sha --dir $d --apply-creds {|| "read" | save ($d | path join write-token.log); {} } --tofu (stub $d A --changes $del) }
	check "a refused release never reads the apply's credentials" (not ($d | path join write-token.log | path exists))

	# A plan that can't be read, and a show that fails, publish nothing.
	let d = fresh
	check "an unreadable plan is refused" (refuses {|| saved-plan make --dir $d --tofu (stub $d A --unreadable)} "could not be read")
	check "an unreadable plan publishes nothing" ((files $d) == [])
	check "a failing show is refused" (refuses {|| saved-plan make --dir $d --tofu (stub $d A --show-code 1)} "show broke")
	check "a failing show publishes nothing" ((files $d) == [])

	# The plan folder is the operator's alone.
	let d = fresh
	saved-plan make --dir $d --tofu (stub $d A)
	check "make leaves the plan folder mode 700" ((ls --long --directory $d | get mode.0) == "rwx------")

	# The state bucket: made when not there, never when the backend exists or the lookup failed for another reason.
	let be = {bucket: "b", project: "p", location: "l", prefix: "x", existing: false}
	let gc = {|d: string, describe: record|
		{|a|
			$"($a | str join ' ')\n" | save --append ($d | path join gcloud.log)
			if $a.1 == "buckets" and $a.2 == "describe" { $describe } else { {exit_code: 0, stdout: "", stderr: ""} }
		}
	}
	let missing = {exit_code: 1, stdout: "", stderr: "ERROR: (gcloud.storage.buckets.describe) gs://b not found: 404.\n"}
	# Words the old check took for an absent bucket: each is a refusal of something else, so nothing may be created.
	let look_alikes = [
		"ERROR: (gcloud.storage.buckets.describe) HTTPError 403: The billing account for the owning project does not exist."
		"ERROR: (gcloud.storage.buckets.describe) HTTPError 403: Cloud Storage API has not been used in project 404 before or it is disabled."
		"ERROR: (gcloud.storage.buckets.describe) gs://other-bucket not found: 404."
		"ERROR: (gcloud.storage.buckets.describe) gs://b: NOT_FOUND: the project was deleted."
	]
	let denied = {exit_code: 1, stdout: "", stderr: "ERROR: 403 caller does not have storage.buckets.get access"}
	let calls = {|d| if ($d | path join gcloud.log | path exists) { open --raw ($d | path join gcloud.log) | lines | each {|l| $l | split row " " | get 2} } else { [] } }
	let d = fresh
	state-bucket $be --gcloud (do $gc $d {exit_code: 0, stdout: "", stderr: ""})
	check "a bucket that is there is left as it is" ((do $calls $d) == ["describe"])
	let d = fresh
	state-bucket $be --gcloud (do $gc $d $missing)
	check "a bucket that is not there is made and versioned" ((do $calls $d) == ["describe" "create" "update"])
	for said in $look_alikes {
		let d = fresh
		check $"a refusal that only looks like an absent bucket is not a reason to create: ($said | str substring 0..90)" ((refuses {|| state-bucket $be --gcloud (do $gc $d {exit_code: 1, stdout: "", stderr: $said})} "could not be looked up") and (do $calls $d) == ["describe"])
	}
	let d = fresh
	check "a lookup denied is not a reason to create" ((refuses {|| state-bucket $be --gcloud (do $gc $d $denied)} "not created") and (do $calls $d) == ["describe"])
	# A creation that fails stops the verb with gcloud's words, and the bucket is never versioned after it.
	let failing = {|d: string, verb: string|
		{|a|
			$"($a | str join ' ')\n" | save --append ($d | path join gcloud.log)
			if $a.1 == "buckets" and $a.2 == "describe" { $missing } else if $a.2 == $verb { {exit_code: 1, stdout: "", stderr: "ERROR: HTTPError 409: Your previous request to create the named bucket succeeded and you already own it."} } else { {exit_code: 0, stdout: "", stderr: ""} }
		}
	}
	let d = fresh
	check "a bucket whose creation fails stops with gcloud's words, and is not versioned" ((refuses {|| state-bucket $be --gcloud (do $failing $d "create")} "storage buckets create gs://b") and (do $calls $d) == ["describe" "create"])
	let d = fresh
	check "a bucket whose versioning fails stops with gcloud's words" ((refuses {|| state-bucket $be --gcloud (do $failing $d "update")} "storage buckets update gs://b --versioning failed") and (do $calls $d) == ["describe" "create" "update"])
	let d = fresh
	check "an existing backend that cannot be read stops, and is never created" ((refuses {|| state-bucket ($be | merge {existing: true}) --gcloud (do $gc $d $missing)} "existing backend") and (do $calls $d) == ["describe"])
	let d = fresh
	state-bucket ($be | merge {existing: true}) --gcloud (do $gc $d {exit_code: 0, stdout: "", stderr: ""})
	check "an existing backend that is there changes nothing" ((do $calls $d) == ["describe"])

	rm --recursive --force $env.PLAN_TEST_ROOT
	print "infra/plan_test.nu: all passed"
}
