source ../../release_test.nu
source ../helpers/flow.nu

# A release whose Node quiesces `names`, with `quiesce.when` answering `word` after a marker call and beforeJobs making one too:
# the calls say the order. `hook` replaces beforeJobs' command.
def quiesce-release [w: record, word: string, --preview: string = "", --schema-from: string = "", --seconds: int = 90, --names: string = '"aprende-crud" "aprende-auth"', --hook: string = '[["kubectl" "marker-before"]]']: nothing -> record {
	let when = $"\"kubectl marker-when >/dev/null; echo ($word)\""
	let change = $"upsert quiesce {deployments: [($names)], when: [\"sh\" \"-c\" ($when)], seconds: ($seconds)} | upsert hooks.beforeJobs ($hook)"
	let from = if ($schema_from | is-empty) { "" } else { $" --schema-from ($schema_from)" }
	in-world $w -c (script $w $"(inputs $w --preview $preview) let node = \($node | ($change)\); release-app $app_info $node $meta $compose $facts [] (pushed-json)($from)")
}

const put_back_auth = 'patch deployment aprende-auth -n aprende --type merge -p {"metadata":{"annotations":{"pronto.dev/quiesced-replicas":null}},"spec":{"replicas":2}}'

def test_quiesce_stops_the_writers_between_copy_schema_and_the_jobs_and_step_12_clears_the_record [] {
	print "test quiesce asks, records each replica count while scaling to 0, waits for the pods, runs beforeJobs, then the Jobs; step 12 leaves no record..."
	let w = (quiesce-world)
	let r = (quiesce-release $w quiesce)
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	let log = (calls $w)
	let asked = (at $log '^marker-when$')
	let scale_crud = (at $log '^patch deployment aprende-crud .*"pronto.dev/quiesced-replicas":"3".*"replicas":0')
	let scale_auth = (at $log '^patch deployment aprende-auth .*"pronto.dev/quiesced-replicas":"2".*"replicas":0')
	let waited = (at $log '^get pods -n aprende -l fake-quiesce=aprende-auth')
	let before = (at $log '^marker-before$')
	let jobs = (at $log '^delete job aprende-initdb|<- Job/aprende-initdb$')
	let primary = (at $log 'cnpg.io/instanceRole=primary')
	assert ($primary > $asked) $"the primary is waited for after the ask: ($log | to nuon)"
	let first_write = (at $log '^apply --server-side --force-conflicts --field-manager=pronto-release -f - <- Namespace/aprende')
	let invalidated = (at $log '^patch configmap pronto-release')
	assert ($asked >= 0 and $asked < $first_write and $asked < $invalidated) $"asked before the first write and the invalidation: ($log | to nuon)"
	assert ($asked < $scale_crud and $scale_crud < $scale_auth) $"asked, then each scaled: ($log | to nuon)"
	assert ($scale_auth < $waited and $waited < $before) "pods gone before the hook"
	assert ($before >= 0 and $before < $jobs) "the hook before the Jobs"
	assert (not (held-by $w crud) and not (held-by $w auth)) "step 12 clears the record"
	assert ((replicas-of $w crud) != "0") "crud serves again at the render's replicas"
	assert ((calls $w) | any {|c| $c == 'annotate deployment aprende-crud -n aprende pronto.dev/quiesced-replicas-' })
	assert (has $r.stdout "quiesced aprende-crud, aprende-auth for") $r.stdout
	assert (not ((calls $w) | any {|c| $c | str starts-with "rollout undo" })) "a good release undoes nothing"
	rm -rf $w.dir
}

def test_quiesce_is_asked_first_and_scaled_after_copy_schema_and_before_the_hook [] {
	print "test in a preview the order is: quiesce.when, primary, copy-schema, scale, wait, beforeJobs, Jobs..."
	let w = (quiesce-world)
	mkdir ($w.state | path join namespaces)
	"{}" | save -f ($w.state | path join namespaces aprende)
	let r = (quiesce-release $w quiesce --preview rc --schema-from aprende)
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	let log = (calls $w)
	# step 13a asks the preview's own Electric: the listing of its pods and every health read are in the preview's namespace, never production's
	let electric_calls = ($log | where {|c| ($c | str contains "component=electric") or ($c | str contains "localhost:3000/v1/health") })
	assert (($electric_calls | length) >= 2) $"Electric was asked: ($electric_calls)"
	assert ($electric_calls | any {|c| $c | str starts-with "get pods " }) "its pods were listed"
	assert ($electric_calls | any {|c| $c | str starts-with "exec " }) "its health was read"
	assert ($electric_calls | all {|c| $c | str contains " -n aprende-rc " }) $"every call in aprende-rc: ($electric_calls)"
	let order = [
		(at $log '^marker-when$')
		(at $log 'cnpg.io/instanceRole=primary')
		(at $log '^annotate cluster.postgresql.cnpg.io/aprende-db -n aprende-rc --overwrite pronto.dev/schema-from=aprende')
		(at $log '^patch deployment aprende-crud -n aprende-rc')
		(at $log '^get pods -n aprende-rc -l fake-quiesce=aprende-crud')
		(at $log '^marker-before$')
		(at $log '^delete job aprende-initdb|<- Job/aprende-initdb$')
	]
	assert ($order | all {|i| $i >= 0 }) ($order | to nuon)
	assert equal $order ($order | sort) $"the order: ($order | to nuon)"
	rm -rf $w.dir
}

def test_quiesce_skip_scales_nothing_but_the_hook_runs_and_busy_or_a_bad_answer_stops_the_release [] {
	print "test skip scales nothing and still runs beforeJobs; busy, a bad word and a failed ask stop before any scale or Job..."
	let w = (quiesce-world)
	let r = (quiesce-release $w skip)
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	assert equal (patches $w) []
	assert ((calls $w) | any {|c| $c == "marker-before" }) "the hook runs on skip"
	let log = (calls $w)
	assert ((at $log '^marker-when$') < (at $log '^apply --server-side --force-conflicts --field-manager=pronto-release -f - <- Namespace/aprende')) "skip is asked before the first write"
	assert ((at $log '^apply --server-side --force-conflicts --field-manager=pronto-release -f - <- Namespace/aprende') < (at $log '^marker-before$') and (at $log '^marker-before$') < (at $log '<- Job/aprende-initdb$|^delete job aprende-initdb')) "beforeJobs keeps its place, before the Jobs"
	rm -rf $w.dir
	for case in [{word: busy, says: "quiesce.when says busy"}, {word: "maybe", says: "answered 'maybe', not one of quiesce, skip or busy"}, {word: "quiesce; exit 4", says: "quiesce.when sh -c"}] {
		let w = (quiesce-world)
		let r = (quiesce-release $w $case.word)
		assert ($r.exit_code != 0) $case.word
		assert (has $r.stderr $case.says) $"($case.word): ($r.stderr)"
		assert equal (patches $w) []
		assert equal (writes $w) [] "nothing is applied"
		assert (not ((calls $w) | any {|c| $c | str starts-with "patch configmap pronto-release" })) "the verified record is not invalidated"
		assert (not ((calls $w) | any {|c| $c == "marker-before" })) "no hook"
		assert (not ((writes $w) | any {|c| $c | str contains "Job/" })) "no Job"
		rm -rf $w.dir
	}
}

def test_a_failed_hook_job_or_rollout_puts_the_recorded_replicas_back_before_the_undo [] {
	print "test a failed beforeJobs hook, Job and rollout each put the recorded replicas back, then undo..."
	let cases = [
		{name: hook, hook: '[["sh" "-c" "echo boom >&2; exit 7"]]', setup: {||}, says: "boom", jobs: false}
		{name: job, hook: '[["kubectl" "marker-before"]]', setup: {|w| "" | save -f ($w.state | path join job_fail) }, says: "did not complete", jobs: true}
		{name: rollout, hook: '[["kubectl" "marker-before"]]', setup: {|w| "aprende-caddy" | save -f ($w.state | path join rollout_fail) }, says: "exceeded its progress deadline", jobs: true}
	]
	for c in $cases {
		let w = (quiesce-world)
		do $c.setup $w
		let r = (quiesce-release $w quiesce --hook $c.hook)
		assert ($r.exit_code != 0) $c.name
		assert (has $r.stderr $c.says) $"($c.name): ($r.stderr)"
		let log = (calls $w)
		assert ($put_back_crud in $log) $"($c.name): crud is put back: ($log | to nuon)"
		assert ($put_back_auth in $log) $"($c.name): auth is put back"
		assert equal (replicas-of $w crud) "3"
		assert equal (replicas-of $w auth) "2"
		assert (not (held-by $w crud) and not (held-by $w auth)) "no record is left"
		let undo = (at $log '^rollout undo')
		if $c.name == rollout {
			assert ($undo > (at $log '^patch deployment aprende-crud .*"replicas":3')) "the replicas come back before the undo"
			assert ($undo >= 0) "the rollout case also undoes"
		}
		if not $c.jobs { assert (not ((writes $w) | any {|x| $x | str contains "Job/" })) "a failed hook stops before the Jobs" }
		rm -rf $w.dir
	}
}

def test_a_scale_that_fails_part_way_puts_back_what_it_changed [] {
	print "test a scale refused on the second Deployment puts the first one back..."
	let w = (quiesce-world)
	"aprende-auth" | save -f ($w.state | path join patch_fail_deployment)
	let r = (quiesce-release $w quiesce)
	assert ($r.exit_code != 0)
	assert (has $r.stderr "kubectl patch deployment aprende-auth") $r.stderr
	assert ($put_back_crud in (calls $w)) "crud, patched before it, is put back"
	assert equal (replicas-of $w crud) "3"
	assert (not (held-by $w crud)) "no record is left"
	assert (not ((calls $w) | any {|c| $c == "marker-before" })) "no hook"
	rm -rf $w.dir
}

def test_a_catch_that_cannot_restore_says_so_after_trying_again [] {
	print "test a failed release whose restore keeps failing retries it and says the Deployments were not put back..."
	let w = (quiesce-world)
	"" | save -f ($w.state | path join job_fail)
	"aprende-auth" | save -f ($w.state | path join patch_fail_restore)
	let r = (quiesce-release $w quiesce)
	assert ($r.exit_code != 0)
	assert (has $r.stderr "did not complete") $r.stderr
	assert (has $r.stderr "the quiesced Deployments were not put back: could not put back the replicas of aprende-auth") $r.stderr
	assert (held-by $w auth) "auth keeps its record"
	assert equal ((calls $w) | where {|c| $c =~ 'patch deployment aprende-auth.*null' } | length) 5 "the restore was tried five times"
	assert equal (replicas-of $w crud) "3"
	rm -rf $w.dir
}

def test_a_release_restores_only_its_own_names_and_a_selectorless_deployment_is_refused [] {
	print "test a release puts back only the Deployments the Node names, and refuses to quiesce one with no selector..."
	let w = (quiesce-world)
	mkdir ($w.state | path join quiesced)
	"0" | save -f ($w.state | path join replicas aprende-crud)
	"3" | save -f ($w.state | path join quiesced aprende-crud)
	let r = (quiesce-release $w skip --names '"aprende-auth"')
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	assert equal (patches $w) []
	assert (held-by $w crud) "crud is not this release's to put back"
	rm -rf $w.dir
	let w = (quiesce-world)
	"aprende-auth" | save -f ($w.state | path join no_selector)
	let s = (quiesce-release $w quiesce)
	assert ($s.exit_code != 0)
	assert (has $s.stderr "deployment/aprende-auth has no spec.selector.matchLabels") $s.stderr
	assert equal (patches $w) []
	rm -rf $w.dir
}

def test_a_quiesced_deployment_the_apply_left_at_zero_is_put_back_before_the_record_goes [] {
	print "test a Deployment the render gave no replicas is put back to its recorded count after step 12's apply..."
	let w = (quiesce-world)
	"aprende-crud" | save -f ($w.state | path join no_replicas)
	let r = (quiesce-release $w quiesce)
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	assert equal (replicas-of $w crud) "3"
	let log = (calls $w)
	assert ((at $log '^patch deployment aprende-crud -n aprende --type merge -p \{"spec":\{"replicas":3\}\}') > (at $log '^apply --server-side --force-conflicts --field-manager=pronto-release -f - <- .*Deployment/aprende-crud')) "put back after the apply"
	assert (not (held-by $w crud)) "and the record is dropped after"
	rm -rf $w.dir
}

def test_quiesce_that_cannot_stop_its_pods_in_time_restores_and_fails [] {
	print "test pods that outlive quiesce.seconds fail the release and put the replicas back..."
	let w = (quiesce-world)
	"" | save -f ($w.state | path join pods_stuck)
	let r = (quiesce-release $w quiesce --seconds 1)
	assert ($r.exit_code != 0)
	assert (has $r.stderr "still has 1 pod(s) after 1 s of quiesce") $r.stderr
	assert ($put_back_crud in (calls $w))
	assert not ((calls $w) | any {|c| $c == "marker-before" })
	rm -rf $w.dir
}

def test_a_deployment_that_is_absent_is_neither_scaled_nor_restored [] {
	print "test a quiesced Deployment that is not on the node is left alone, on success and on failure..."
	let w = (quiesce-world)
	rm -f ($w.state | path join revision aprende-auth) ($w.state | path join replicas aprende-auth)
	"" | save -f ($w.state | path join job_fail)
	let r = (quiesce-release $w quiesce)
	assert ($r.exit_code != 0)
	assert ($put_back_crud in (calls $w))
	assert (not ((patches $w) | any {|c| $c | str contains "aprende-auth" })) "auth was never patched"
	rm -rf $w.dir
}

def test_a_release_puts_back_what_a_dead_one_left_quiesced_before_it_applies_anything [] {
	print "test the next release's first write step puts back a stale record, before any apply..."
	let w = (quiesce-world)
	mkdir ($w.state | path join quiesced)
	"0" | save -f ($w.state | path join replicas aprende-crud)
	"3" | save -f ($w.state | path join quiesced aprende-crud)
	let r = (quiesce-release $w skip)
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	let log = (calls $w)
	assert equal (patches $w) [$put_back_crud]
	assert ((at $log '^patch deployment aprende-crud') < (at $log '^apply')) "restored before any apply"
	assert (not (held-by $w crud)) "the record is gone"
	rm -rf $w.dir
}

def test_a_steal_after_quiesce_leaves_the_other_releases_quiesced_writers_alone [] {
	print "test a release that lost its Lease after it quiesced does not scale the writers back up or undo: the other release's record is untouched..."
	let w = (quiesce-world)
	"" | save -f ($w.state | path join lease_steal_job)
	let r = (quiesce-release $w quiesce)
	assert ($r.exit_code != 0)
	assert (has $r.stderr "another release holds the pronto-release Lease of this namespace: its Deployments were not scaled back up and nothing was rolled back") $r.stderr
	assert equal (replicas-of $w crud) "0" "the writers are left as they are"
	assert (held-by $w crud) "the quiesce record is left"
	assert (not ((calls $w) | any {|c| $c | str starts-with "rollout undo" })) "nothing was undone"
	rm -rf $w.dir
}
