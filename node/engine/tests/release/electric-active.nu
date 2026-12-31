source ../../release_test.nu
source ../helpers/flow.nu

# PRONTO-5348: Electric 1.8.1 whose database login is refused stays Ready and answers 202 {"status":"waiting"}, so `rollout status` passes. Step 13a asks it (/v1/health in the pod).
# The fake kubectl answers from files (fixtures/fake-kubectl): electric_health (one answer a line), electric_health_<pod>, electric_pods, electric_pods_fail, electric_exec_fail,
# electric_short, electric_hang and electric_log.

const electric = {metadata: {name: "aprende-electric"}, spec: {replicas: 1}}

def electric-world []: nothing -> record {
	let w = (sandbox)
	for n in [crud electric auth caddy] { "3" | save -f ($w.state | path join revision $"aprende-($n)") }
	mkdir ($w.dir | path join evidence)
	$w
}

# A whole release with a short rollout wait (Electric's wait is the same), the app's log kept in the world's own folder.
def electric-release [w: record, rollout: int]: nothing -> record {
	with-env {PRONTO_EVIDENCE_DIR: ($w.dir | path join evidence)} {
		in-world $w -c (script $w (with-node $w $"upsert waits.rollout ($rollout)" $"release-app $app_info $node $meta $compose $facts [] (pushed-json)"))
	}
}

# `check-electric` alone: what it prints, how long it took.
def electric-check [w: record, seconds: int, deployments: string, --tenant, --call-seconds: int = 10, --no-log, --lease: string = "", --python: string = "", --ns: string = "aprende", --keep-raw: string = ""]: nothing -> record {
	let keep = if $keep_raw != "" { $keep_raw } else if $no_log { '""' } else { $"'($w.dir | path join evidence)'" }
	let started = (date now)
	let python = if $python == "" { {} } else { {PRONTO_EVIDENCE_PYTHON: $python} }
	let r = (with-env ({PRONTO_EVIDENCE_CALL_SECONDS: ($call_seconds | into string)} | merge $python) {
		in-world $w -c (script $w $"check-electric aprende ($ns) ($seconds) '($lease)' {keep: ($keep), tenant: ($tenant)} ($deployments)")
	})
	$r | insert took ((date now) - $started)
}

# The listing of Electric's pods and where it was asked, exactly: [namespace, selector].
def pod-listings [w: record]: nothing -> list<list<string>> {
	calls $w | where {|c| ($c | str starts-with "get pods ") and ($c | str contains "component=electric") } | each {|c|
		let p = ($c | split row " ")
		let at = {|flag| $p | enumerate | where item == $flag | get index | first }
		[($p | get ((do $at "-n") + 1)) ($p | get ((do $at "-l") + 1))]
	} | uniq
}

def exec-calls [w: record]: nothing -> list<string> {
	calls $w | where {|c| ($c | str starts-with "exec ") and ($c | str contains "localhost:3000/v1/health") }
}

def evidence-files [w: record]: nothing -> list<string> {
	glob ($w.dir | path join evidence "*")
}

def test_a_release_whose_electric_stays_waiting_fails_naming_its_status_and_keeps_its_log_in_a_file [] {
	print "test a release whose Electric answers waiting until the limit fails with its last status and the path of its masked log, never the log's text, says the login must be repaired, and rolls back..."
	let w = (electric-world)
	"waiting" | save -f ($w.state | path join electric_health)
	# the markers are plain values no mask knows: a shape's where clause, and lines a CI runner would read as commands
	[
		"12:00:02 [info] connecting to postgresql://electric:hunter2pass@aprende-db-rw:5432/app"
		"12:00:03 [error] password=sw0rdfish1 was refused"
		"12:00:01 [info] Creating new shape for aprende_table with where: reader = 'zq-marker-7731'"
		"##[error]zq-runner-4410"
		"::set-output name=x::zq-runner-4411"
		"12:00:04 [error] FATAL 28000 role \"electric\" is not permitted to log in"
	] | str join "\n" | save -f ($w.state | path join electric_log)
	let r = (electric-release $w 4)
	assert ($r.exit_code != 0) $"the release ended as successful: ($r.stdout)"
	let all = $"($r.stdout)\n($r.stderr)"
	for text in [zq-marker-7731 zq-runner-4410 zq-runner-4411 hunter2pass sw0rdfish1 "not permitted"] { assert (not ($all | str contains $text)) $"the output shows ($text): ($all)" }
	assert (has $r.stderr "aprende-electric did not answer active on /v1/health within 4 s") $r.stderr
	assert (has $r.stderr "last status: aprende-electric-x: status 'waiting'") $r.stderr
	assert (has $r.stderr "its last 6 log lines are in") $r.stderr
	# the error's own source line is printed with it, so the advice is asserted where it follows the path
	assert (has $r.stderr "(masked, mode 0600); its log shows a refused database login: the login must be repaired") $r.stderr
	let files = (evidence-files $w)
	assert equal ($files | length) 1 $"one evidence file: ($files)"
	let kept = (open --raw ($files | first))
	assert ($kept | str contains "zq-marker-7731") "the log was read: its marker is in the file"
	assert (not ($kept | str contains "hunter2pass")) "the file is masked"
	assert (has $r.stderr "rolled back aprende-crud, aprende-electric, aprende-auth") $r.stderr
	assert (not ($w.state | path join lease pronto-release | path exists)) "the release's Lease was not deleted"
	rm -rf $w.dir
}

def test_an_electric_that_needs_some_seconds_to_become_active_passes_and_says_how_long [] {
	print "test an Electric that answers waiting twice and then active passes, and the output says after how many seconds..."
	let w = (electric-world)
	"waiting\nwaiting\nactive" | save -f ($w.state | path join electric_health)
	let r = (electric-release $w 30)
	assert (released $r) $"($r.stdout)\n($r.stderr)"
	assert (has $r.stdout "aprende-electric answers active after") $r.stdout
	assert equal ((exec-calls $w) | length) 3 "asked until it answered active, no more"
	assert equal (pod-listings $w) [["aprende" "app.kubernetes.io/name=aprende,app.kubernetes.io/component=electric"]] "the app's name and namespace, exactly"
	rm -rf $w.dir
}

def test_an_answer_that_cannot_be_read_is_never_taken_as_active [] {
	print "test an answer that is not JSON, one that is cut, a failed exec, a failed read of the pods and of the Deployment each end in a failure that says so, never in a pass..."
	let cases = [
		{name: "not JSON", setup: {|w| "<html>zz-body-5521</html>" | save -f ($w.state | path join electric_health) }, says: "an answer of 25 characters that is not a status"}
		{name: "a status Electric does not name", setup: {|w| '{"status":"zz-status-9913"}' | save -f ($w.state | path join electric_health) }, says: "a status of 14 characters that is not one Electric names"}
		{name: "JSON without a status", setup: {|w| '{"ok":true}' | save -f ($w.state | path join electric_health) }, says: "an answer of 11 characters that is not a status"}
		{name: "cut", setup: {|w| "always" | save -f ($w.state | path join electric_short) }, says: "the answer was not whole (kubectl exec lost its end), so it was not read"}
		{name: "exec fails", setup: {|w| "always" | save -f ($w.state | path join electric_exec_fail) }, says: "the read of the pod failed (exit 1: container not found, the connection could not be upgraded)"}
		{name: "exec writes to stderr", setup: {|w| "always" | save -f ($w.state | path join electric_exec_fail); "zq-stderr-3388 boom" | save -f ($w.state | path join electric_exec_stderr) }, says: "the read of the pod failed (exit 1)"}
		{name: "pods unreadable", setup: {|w| "" | save -f ($w.state | path join electric_pods_fail) }, says: "could not be read: kubectl get pods"}
		{name: "Deployment unreadable", setup: {|w| "aprende-electric" | save -f ($w.state | path join read_fail_deployment) }, says: "could not be read: kubectl get deployment"}
	]
	for c in $cases {
		let w = (electric-world)
		do $c.setup $w
		let r = (electric-check $w 4 $"[($electric | to nuon)]")
		assert ($r.exit_code != 0) $"($c.name): passed: ($r.stdout)"
		assert (has $r.stderr "did not answer active") $"($c.name): ($r.stderr)"
		assert (has $r.stderr $c.says) $"($c.name): ($r.stderr)"
		for m in [zz-body-5521 zz-status-9913 zq-stderr-3388] { assert (not ($"($r.stdout)\n($r.stderr)" | str contains $m)) $"($c.name): the answer's text was printed: ($r.stderr)" }
		rm -rf $w.dir
	}
}

def test_a_read_that_fails_or_is_cut_a_few_times_is_asked_again [] {
	print "test a failed exec and a cut answer are retried within the limit, and an active answer after them passes..."
	for f in [electric_exec_fail electric_short] {
		let w = (electric-world)
		"2" | save -f ($w.state | path join $f)
		let r = (electric-check $w 30 $"[($electric | to nuon)]")
		assert equal $r.exit_code 0 $"($f): ($r.stdout)\n($r.stderr)"
		assert (has $r.stdout "aprende-electric answers active after") $r.stdout
		rm -rf $w.dir
	}
}

def test_a_kubectl_that_hangs_ends_the_wait_near_its_limit [] {
	print "test a kubectl exec that never answers is killed at the call's bound, and the whole wait ends near its limit..."
	let w = (electric-world)
	"60" | save -f ($w.state | path join electric_hang)
	let r = (electric-check $w 8 $"[($electric | to nuon)]" --call-seconds 2)
	assert ($r.exit_code != 0) $r.stdout
	assert (has $r.stderr "the read of the pod failed (exit 124)") $r.stderr
	assert ($r.took < 25sec) $"the wait took ($r.took) for a limit of 8 s"
	rm -rf $w.dir
}

def test_an_electric_at_zero_replicas_passes_only_where_nothing_stopped_it_and_nothing_asks_for_a_pod [] {
	print "test a paused Electric (0 replicas, render asks for 0) passes with a printed line, one the render asks to run or one that carries the quiesce record fails at once..."
	let paused = {metadata: {name: "aprende-electric"}, spec: {replicas: 0}}
	let w = (electric-world)
	mkdir ($w.state | path join replicas)
	"0" | save -f ($w.state | path join replicas aprende-electric)
	let ok = (electric-check $w 4 $"[($paused | to nuon)]")
	assert equal $ok.exit_code 0 $"($ok.stdout)\n($ok.stderr)"
	assert (has $ok.stdout "has 0 replicas and nothing asks for one") $ok.stdout
	assert equal (exec-calls $w) [] "no pod was asked"
	let asked = (electric-check $w 30 $"[($electric | to nuon)]")
	assert ($asked.exit_code != 0) $asked.stdout
	assert (has $asked.stderr "it is at 0 replicas but the render asks for 1") $asked.stderr
	assert ($asked.took < 20sec) $"a stopped Electric is not waited for: ($asked.took)"
	mkdir ($w.state | path join quiesced)
	"1" | save -f ($w.state | path join quiesced aprende-electric)
	let held = (electric-check $w 30 $"[($paused | to nuon)]")
	assert ($held.exit_code != 0) $held.stdout
	assert (has $held.stderr "still carries pronto.dev/quiesced-replicas=1") $held.stderr
	rm -rf $w.dir
}

def test_an_old_pod_still_ending_beside_the_new_one_is_never_asked [] {
	print "test a pod with a deletionTimestamp is not asked, and one active pod is enough where a second replica answers waiting..."
	let w = (electric-world)
	[{metadata: {name: "aprende-electric-old", deletionTimestamp: "2099-01-01T00:00:00Z"}} {metadata: {name: "aprende-electric-new"}}] | to json | save -f ($w.state | path join electric_pods)
	"waiting" | save -f ($w.state | path join electric_health_aprende-electric-old)
	"active" | save -f ($w.state | path join electric_health_aprende-electric-new)
	let r = (electric-check $w 4 $"[($electric | to nuon)]")
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	assert equal (exec-calls $w | length) 1 "one pod asked"
	assert (exec-calls $w | first | str contains "aprende-electric-new") "the new pod"
	# only the ending pod: nothing to ask, so not active
	[{metadata: {name: "aprende-electric-old", deletionTimestamp: "2099-01-01T00:00:00Z"}}] | to json | save -f ($w.state | path join electric_pods)
	let none = (electric-check $w 4 $"[($electric | to nuon)]")
	assert ($none.exit_code != 0) $none.stdout
	assert (has $none.stderr "no running pod of it that is not ending") $none.stderr
	# a second replica that waits for the first one's lock by design: one active pod passes
	[{metadata: {name: "aprende-electric-a"}} {metadata: {name: "aprende-electric-b"}}] | to json | save -f ($w.state | path join electric_pods)
	"active" | save -f ($w.state | path join electric_health_aprende-electric-a)
	"waiting" | save -f ($w.state | path join electric_health_aprende-electric-b)
	let two = (electric-check $w 4 $"[($electric | to nuon)]")
	assert equal $two.exit_code 0 $"($two.stdout)\n($two.stderr)"
	rm -rf $w.dir
}

def test_an_app_with_no_electric_and_a_tenants_release_make_no_call [] {
	print "test a render without an Electric Deployment makes no kubectl call, and a tenant's release says it does not ask..."
	let w = (electric-world)
	let none = (electric-check $w 4 "[]")
	assert equal $none.exit_code 0 $"($none.stdout)\n($none.stderr)"
	assert equal (calls $w) [] "no call at all"
	let tenant = (electric-check $w 4 $"[($electric | to nuon)]" --tenant)
	assert equal $tenant.exit_code 0 $"($tenant.stdout)\n($tenant.stderr)"
	assert (has $tenant.stdout "a tenant's publisher has no right to read inside a pod") $tenant.stdout
	assert equal (calls $w) [] "no call at all"
	rm -rf $w.dir
}

def test_a_failure_that_is_not_a_refused_login_says_only_what_it_saw [] {
	print "test a log without a refused login gets no advice, and where the evidence is off the log is not read..."
	let w = (electric-world)
	"waiting" | save -f ($w.state | path join electric_health)
	"12:00:01 [info] waiting for the replication slot" | save -f ($w.state | path join electric_log)
	let r = (electric-check $w 4 $"[($electric | to nuon)]")
	assert ($r.exit_code != 0) $r.stdout
	assert (has $r.stderr "its last 1 log lines are in") $r.stderr
	assert (not (has $r.stderr "(masked, mode 0600); its log shows")) $r.stderr
	assert (not (has $r.stderr "replication slot")) "the log's text is not printed"
	let reads = (calls $w | where {|c| $c | str starts-with "logs " } | length)
	let off = (electric-check $w 4 $"[($electric | to nuon)]" --no-log)
	assert ($off.exit_code != 0) $off.stdout
	assert (has $off.stderr "its log was not read") $off.stderr
	assert equal (calls $w | where {|c| $c | str starts-with "logs " } | length) $reads "the second run read no log"
	rm -rf $w.dir
}

def test_a_refusal_code_counts_only_beside_its_label_and_a_log_that_cannot_be_kept_prints_none [] {
	print "test 28000 in a line about bytes gives no advice, SQLSTATE 28P01 does, and where the file cannot be written no log text is printed..."
	let w = (electric-world)
	"waiting" | save -f ($w.state | path join electric_health)
	"12:00:01 [info] flushed 28000 bytes zq-marker-6620" | save -f ($w.state | path join electric_log)
	let bytes = (electric-check $w 4 $"[($electric | to nuon)]")
	assert ($bytes.exit_code != 0) $bytes.stdout
	assert (not (has $bytes.stderr "(masked, mode 0600); its log shows")) $bytes.stderr
	"12:00:01 [error] zq-marker-6621 SQLSTATE 28P01" | save -f ($w.state | path join electric_log)
	let code = (electric-check $w 4 $"[($electric | to nuon)]")
	assert (has $code.stderr "(masked, mode 0600); its log shows a refused database login") $code.stderr
	for line in ["12:00:02 [error] zq-marker-6622 (PG code: 28P01, severity FATAL)" "12:00:02 [error] zq-marker-6623 no pg_hba.conf entry for host 10.0.0.1"] {
		$line | save -f ($w.state | path join electric_log)
		let more = (electric-check $w 4 $"[($electric | to nuon)]")
		assert (has $more.stderr "(masked, mode 0600); its log shows a refused database login") $"($line): ($more.stderr)"
	}
	# a folder that is not one the release can write to: the log is read, nothing is kept, nothing is printed
	rm -rf ($w.dir | path join evidence)
	"x" | save -f ($w.dir | path join evidence)
	let nowhere = (electric-check $w 4 $"[($electric | to nuon)]")
	assert ($nowhere.exit_code != 0) $nowhere.stdout
	assert (has $nowhere.stderr "so no log text is printed") $nowhere.stderr
	assert (not ($"($nowhere.stdout)\n($nowhere.stderr)" | str contains "zq-marker-6621")) "no log text"
	rm -rf $w.dir
}

def test_without_python_the_step_fails_at_once_and_asks_nothing [] {
	print "test with no python3 no call to the pod can be bounded, so the step fails at once before any call..."
	let w = (electric-world)
	let r = (electric-check $w 30 $"[($electric | to nuon)]" --python /nonexistent/python3)
	assert ($r.exit_code != 0) $r.stdout
	assert (has $r.stderr "is missing, so no call to the pod can be bounded") $r.stderr
	assert equal (calls $w) [] "no call"
	assert ($r.took < 20sec) $"failed at once: ($r.took)"
	rm -rf $w.dir
}

def test_a_log_that_raises_an_error_leaves_the_real_reason_and_a_preview_is_asked_by_its_app_name [] {
	print "test an error inside the log read does not replace the status, and a preview's namespace (aprende-rc) is asked with the app's own selector..."
	let w = (electric-world)
	"waiting" | save -f ($w.state | path join electric_health)
	"12:00:01 [info] x" | save -f ($w.state | path join electric_log)
	let r = (electric-check $w 4 $"[($electric | to nuon)]" --keep-raw "5")
	assert ($r.exit_code != 0) $r.stdout
	assert (has $r.stderr "last status: aprende-electric-x: status 'waiting'; its log could not be read") $r.stderr
	let rc = (electric-check $w 30 $"[($electric | to nuon)]" --ns aprende-rc)
	"active" | save -f ($w.state | path join electric_health)
	let rc = (electric-check $w 30 $"[($electric | to nuon)]" --ns aprende-rc)
	assert equal $rc.exit_code 0 $"($rc.stdout)\n($rc.stderr)"
	assert (exec-calls $w | any {|c| $c | str contains "-n aprende-rc aprende-electric-x -c electric" }) "asked in the preview's namespace"
	assert equal (pod-listings $w) [["aprende" "app.kubernetes.io/name=aprende,app.kubernetes.io/component=electric"] ["aprende-rc" "app.kubernetes.io/name=aprende,app.kubernetes.io/component=electric"]] "the first check in aprende, the preview's in aprende-rc, both with the app's name"
	rm -rf $w.dir
}

def test_the_wait_renews_the_lease_before_and_after [] {
	print "test the release's Lease is renewed before the wait and after it, by the holder that took it..."
	let w = (electric-world)
	mkdir ($w.state | path join lease)
	let at = ((date now) - 1min | date to-timezone UTC | format date "%Y-%m-%dT%H:%M:%S%.6fZ")
	{apiVersion: "coordination.k8s.io/v1", kind: "Lease", metadata: {name: "pronto-release", namespace: "aprende", resourceVersion: "50", uid: "00000000-0000-0000-0000-000000000050", creationTimestamp: $at}, spec: {holderIdentity: "me/1/abcd", leaseDurationSeconds: 1800, renewTime: $at}}
		| to json | save -f ($w.state | path join lease pronto-release)
	let r = (electric-check $w 4 $"[($electric | to nuon)]" --lease "me/1/abcd")
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	assert equal (calls $w | where {|c| $c | str starts-with "patch lease pronto-release" } | length) 2 "renewed twice"
	let other = (electric-check $w 4 $"[($electric | to nuon)]" --lease "someone/else")
	assert ($other.exit_code != 0) $other.stdout
	assert (has $other.stderr "no longer holds") $other.stderr
	rm -rf $w.dir
}
