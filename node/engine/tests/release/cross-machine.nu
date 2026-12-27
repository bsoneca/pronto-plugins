source ../../release_test.nu
source ../helpers/flow.nu
source ../helpers/registry.nu
source ../helpers/seed-lease.nu
source ../helpers/database.nu

def test_check_makes_no_write [] {
	print "test --check renders over placeholder digests and writes nothing, builds nothing..."
	let w = (sandbox)
	let r = (in-world $w $release_nu --app $w.app --check)
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	assert equal (writes $w) []
	let all = (calls $w)
	assert ($all | any {|c| $c | str contains "apply --dry-run=server" }) "the objects were asked of the server"
	assert (not ($w.dir | path join docker.log | path exists) or not (open --raw ($w.dir | path join docker.log) | str contains "buildx bake")) "no image was built"
	assert (has $r.stdout "check passed")
	rm -rf $w.dir
}

# The database tag a --check (no --build) renders its Cluster with, after `state` files are put in the world.
def check-database-tag [w: record, state: record, flags: list<string> = []]: nothing -> string {
	for f in ($state | transpose name value) {
		mkdir ($w.state | path join $f.name | path dirname)
		$f.value | save -f ($w.state | path join $f.name)
	}
	let r = (in-world $w $release_nu --app $w.app --check ...$flags)
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	let cluster = (open --raw ($w.state | path join all_objects.jsonl) | lines | each {|l| $l | from json } | flatten | where kind == Cluster | last)
	($cluster.spec.imageName | parse -r '-database:(?<tag>[0-9]+)@' | get tag.0)
}

def test_check_tags_the_database_with_the_live_clusters_postgres_major [] {
	print "test --check without --build tags the placeholder database image with the live Cluster's Postgres major, else the pinned base's..."
	let w = (sandbox)
	assert equal (check-database-tag $w {"pg_major/aprende": "17"}) "17"
	rm -rf $w.dir
	# a preview has no Cluster of its own: the live namespace's is read
	let w = (sandbox)
	assert equal (check-database-tag $w {"pg_major/aprende": "17", "no_cluster/aprende-rc": ""} [--preview rc]) "17"
	rm -rf $w.dir
	# no major anywhere: the pinned base's
	let w = (sandbox)
	assert equal (check-database-tag $w {}) "18"
	rm -rf $w.dir
	# a Cluster whose status is still empty: the tag of its image
	let w = (sandbox)
	assert equal (check-database-tag $w {previous_image: "reg/aprende-database:16@sha256:old"}) "16"
	rm -rf $w.dir
	# a failed read is never taken for absent
	let w = (sandbox)
	"" | save -f ($w.state | path join read_fail_cluster)
	let r = (in-world $w $release_nu --app $w.app --check)
	assert ($r.exit_code != 0) "a failed read of the Cluster stops the check"
	assert (has $r.stderr "cannot tell its Postgres major") $r.stderr
	rm -rf $w.dir
}

def test_check_on_a_missing_namespace_asks_in_default [] {
	print "test --check on a namespace that does not exist yet asks the objects in default, the Namespace as it is..."
	let w = (sandbox)
	let r = (in-world $w $release_nu --app $w.app --check)
	assert equal $r.exit_code 0 $r.stderr
	assert (has $r.stdout "does not exist yet")
	let last = (open --raw ($w.state | path join last_objects.json) | from json)
	assert (($last | where kind != Namespace | all {|o| $o.metadata.namespace == "default" }))
	rm -rf $w.dir
}

# Find the Recreate Deployment in the fixture's render without first checking the entire release.
def seed-rolling [w: record]: nothing -> string {
	with-services $w
	let probe = (in-world $w -c (script $w $"(inputs $w) render objects $app_info.cue_path \(render release-data $app_info.dir $compose $facts (pushed-json flagd notifier rclone-s3 imgproxy) ''\) '' | to json --raw"))
	assert equal $probe.exit_code 0 $"($probe.stdout)\n($probe.stderr)"
	let rec = ($probe.stdout | from json | where kind == Deployment
		| where {|o| ($o | get -o spec.strategy.type) == "Recreate" } | get metadata.name | uniq)
	assert ($rec | is-not-empty) "the fixture renders a Recreate Deployment"
	let name = ($rec | first)
	mkdir ($w.state | path join rolling)
	"" | save -f ($w.state | path join rolling $name)
	"1" | save -f ($w.state | path join revision $name)
	$name
}

# An older client-side apply left rollingUpdate on a Recreate Deployment. A forced server-side apply keeps another manager's field.
def test_a_recreate_deployment_loses_an_older_rolling_update_before_the_apply [] {
	print "test a Recreate Deployment that still carries an older rollingUpdate is patched to Recreate alone, as a dry run under --check..."
	let w = (sandbox)
	let name = (seed-rolling $w)
	# a check asks the patch as a server dry run and the strategy stays
	let c = (in-world $w $release_nu --app $w.app --check)
	assert equal $c.exit_code 0 $"($c.stdout)\n($c.stderr)"
	assert ((calls $w) | any {|l| ($l | str starts-with $"patch deployment ($name)") and ($l | str contains "--type=json") and ($l | str contains "--dry-run=server") }) "the check asks the patch as a dry run"
	assert (not ((calls $w) | any {|l| ($l | str contains "apply --dry-run=server") and ($l | str contains $"Deployment/($name)") })) "the migrating Deployment is asked as the patch, not the refused apply"
	assert ($w.state | path join rolling $name | path exists) "a check changes nothing"
	# a Deployment the render makes Recreate and the node already holds as Recreate is not patched
	rm -f ($w.state | path join rolling $name)
	rm -f ($w.state | path join calls.jsonl)
	let quiet = (in-world $w $release_nu --app $w.app --check)
	assert equal $quiet.exit_code 0
	assert (not ((calls $w) | any {|l| $l | str starts-with "patch deployment" })) "nothing to migrate, nothing patched"
	rm -rf $w.dir
}

# brawl-chess-db, 2026-12-03: CloudNativePG refuses a new image and new parameters in one change (switchover), so the parameters go first, on the
# live image, and the image only once every instance runs them.
def test_a_database_changing_image_and_parameters_gets_two_applies_in_order [] {
	print "test a database whose image and parameters both change is applied twice, parameters first on the live image, then the image..."
	let w = (two-step-world)
	# the namespace exists, the release's, so the check reads the node's Cluster
	{"pronto.dev/release": "aprende"} | to json | save -f ($w.state | path join namespaces aprende)
	# a check asks the first step, on the live image, and says the second
	let c = (in-world $w $release_nu --app $w.app --check)
	assert equal $c.exit_code 0 $"($c.stdout)\n($c.stderr)"
	assert equal (cluster-applies $w | get image) ["reg/aprende-database:17@sha256:old"]
	assert (has $c.stdout "a second apply of its image") $c.stdout
	rm -f ($w.state | path join calls.jsonl) ($w.state | path join all_objects.jsonl)
	let r = (release-of $w)
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	let real = (cluster-applies $w | where not dry)
	assert equal ($real | length) 2 ($real | to nuon)
	assert equal $real.0.image "reg/aprende-database:17@sha256:old"
	assert ($real.1.image != "reg/aprende-database:17@sha256:old") ($real | to nuon)
	# one read before any write, then two settled reads in a row
	assert ((status-reads $w) >= 3) $"status read (status-reads $w) times"
	assert (has $r.stdout "its parameters are in effect; now its image") $r.stdout
	rm -rf $w.dir
}

# The real release of a Recreate Deployment that still carries an older rollingUpdate: the patch, not a dry run, before its apply, and the field gone.
def test_a_release_patches_a_recreate_strategy_before_its_apply [] {
	print "test a release patches an older rollingUpdate off a Recreate Deployment before it applies it..."
	let w = (sandbox)
	let name = (seed-rolling $w)
	let r = (release-of $w flagd notifier rclone-s3 imgproxy)
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	let log = (calls $w | enumerate)
	let patch = ($log | where {|e| ($e.item | str starts-with $"patch deployment ($name)") and ($e.item | str contains "--type=json") and not ($e.item | str contains "--dry-run") })
	let apply = ($log | where {|e| ($e.item | str starts-with "apply ") and not ($e.item | str contains "--dry-run") and ($e.item | str contains $"Deployment/($name)") })
	assert ($patch | is-not-empty) "the release patched the strategy"
	assert ($apply | is-not-empty) "the release applied the Deployment"
	assert (($patch | first | get index) < ($apply | first | get index)) "the patch comes before the Deployment's apply"
	assert (not ($w.state | path join rolling $name | path exists)) "the rollingUpdate is gone"
	rm -rf $w.dir
}

def test_release_steps_in_order [] {
	print "test a release applies the namespace, secrets, objects, jobs, roles, deployments and records, in upstream's order..."
	let w = (sandbox)
	"apiVersion: v1\nkind: Secret\nmetadata:\n  name: aprende-secrets\ndata:\n  K: dg==\n" | save -f ($w.dir | path join sops.yaml)
	"" | save -f ($w.app | path join secrets.metal.enc.yaml)
	let r = (in-world $w -c (script $w $"(inputs $w) let secrets = \(preflight $app_info $node $fwd\); release-app $app_info $node $meta $compose $facts $secrets (pushed-json)"))
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	let log = (writes $w)
	let kinds = ($log | each {|c| $c | split row " " | first })
	# the first writes: the Namespace, then the SOPS Secret, then every object but Deployments and Jobs
	assert ($log.0 | str starts-with "apply --server-side --force-conflicts --field-manager=pronto-release -f - <- Namespace/aprende") $log.0
	assert ($log.1 | str starts-with "apply --server-side --force-conflicts --field-manager=pronto-sops") $log.1
	assert (has $log.1 "Secret/aprende-secrets")
	assert ($log.2 | str starts-with "apply --server-side --force-conflicts --field-manager=pronto-release -f -")
	assert (not ($log.2 | str contains "Deployment/")) "no Deployment before the jobs"
	assert (not ($log.2 | str contains "Job/"))
	# jobs in jobOrder, each replacing the last release's
	let job_lines = ($log | enumerate | where {|e| $e.item =~ "(delete job|Job/)" })
	assert equal ($job_lines | get item | each {|l| $l | str replace -r "^.*(aprende-[a-z]+).*$" "$1" }) [aprende-initdb aprende-initdb aprende-migrate aprende-migrate]
	let at = {|pat| $log | enumerate | where {|e| $e.item =~ $pat } | get index | first }
	let annotate = (do $at "annotate cluster.postgresql.cnpg.io/aprende-db")
	let deployments = (do $at "Deployment/aprende-crud")
	assert (($job_lines | last | get index) < $annotate) "jobs before the roles"
	assert ($annotate < $deployments) "roles before the deployments"
	assert (($log | last) | str starts-with "apply --server-side --force-conflicts --field-manager=pronto-release -f - <- ConfigMap/pronto-release") ($log | last)
	assert ((calls $w) | any {|c| $c | str contains "rollout status deployment/aprende-crud" })
	assert (has $r.stdout "[SUCCESS] Released aprende")
	# the echo hook ran after the jobs: its output is in the log
	assert (has $r.stdout "restate")
	rm -rf $w.dir
}

def test_a_failed_rollout_undoes_only_the_changed_deployments [] {
	print "test a failed rollout puts back the Deployments the release changed, not the unchanged one..."
	let w = (sandbox)
	for n in [crud electric auth caddy] { "3" | save -f ($w.state | path join revision $"aprende-($n)") }
	"aprende-caddy" | save -f ($w.state | path join unchanged)
	"aprende-electric" | save -f ($w.state | path join rollout_fail)
	let r = (in-world $w -c (script $w $"(inputs $w) release-app $app_info $node $meta $compose $facts [] (pushed-json)"))
	assert ($r.exit_code != 0)
	assert (has $r.stderr "exceeded its progress deadline") $r.stderr
	assert (has $r.stderr "rolled back aprende-crud, aprende-electric, aprende-auth") $r.stderr
	let undone = (calls $w | where {|c| $c | str starts-with "rollout undo" })
	assert equal $undone ["rollout undo deployment/aprende-crud -n aprende --to-revision=3" "rollout undo deployment/aprende-electric -n aprende --to-revision=3" "rollout undo deployment/aprende-auth -n aprende --to-revision=3"]
	assert (not ((calls $w) | any {|c| $c | str contains "ConfigMap/pronto-release" })) "a failed release records nothing"
	rm -rf $w.dir
}

# The environment of a run that fails a rollout and reads its evidence: a folder of its own to keep the app's logs in (none when `noHome`), the two time bounds when a case sets them.
def evidence-env [w: record, c: record]: nothing -> record {
	let bounds = if ($c | get -o bounds | default {} | is-empty) { {} } else { {PRONTO_EVIDENCE_SECONDS: ($c.bounds.seconds | into string), PRONTO_EVIDENCE_CALL_SECONDS: ($c.bounds.call | into string)} }
	let python = if ($c | get -o python | default "" | is-empty) { {} } else { {PRONTO_EVIDENCE_PYTHON: $c.python} }
	{PRONTO_EVIDENCE_DIR: (if ($c | get -o noHome | default false) { "off" } else { $w.dir | path join evidence })} | merge $bounds | merge $python | merge (if ($c | get -o maskChildDies | default false) { {PRONTO_EVIDENCE_NU: ($w.dir | path join bin maskdies)} } else { {} }) | merge (if ($c | get -o slowCat | default false) { {PRONTO_EVIDENCE_CAT: ($w.dir | path join bin slowcat)} } else { {} })
}

# The mode of a file or folder, as octal digits.
def mode-of [path: string]: nothing -> string {
	^python3 -I -c 'import os,sys;print(format(os.stat(sys.argv[1]).st_mode & 0o777, "o"))' $path | str trim
}

def test_a_failed_rollout_prints_what_its_pods_say_before_it_rolls_back [] {
	print "test a failed rollout wait prints each unready pod's conditions, containers, events and the server's usage before anything is rolled back, bounded, masked, with the app's own text in a private file, and honest about what it could not read or left out (tests/rollout_evidence.cue)..."
	let r = (test-data rolloutEvidence)
	assert equal $r.exit_code 0 $r.stderr
	mut failed = []
	for c in ($r.stdout | from json | transpose name spec) {
		let w = (sandbox)
		for n in [crud electric auth caddy] { "3" | save -f ($w.state | path join revision $"aprende-($n)") }
		"aprende-electric" | save -f ($w.state | path join rollout_fail)
		mkdir ($w.state | path join evidence)
		$c.spec.scenario | to json | save -f ($w.state | path join evidence aprende-electric.json)
		$c.spec.scenario.rolloutText | save -f ($w.state | path join rollout_fail_text)
		if $c.spec.maskChildDies { "#!/bin/sh\nexit 101\n" | save -f ($w.dir | path join bin maskdies); ^chmod +x ($w.dir | path join bin maskdies) }
		if $c.spec.slowCat { "#!/bin/sh\nsleep 30\n" | save -f ($w.dir | path join bin slowcat); ^chmod +x ($w.dir | path join bin slowcat) }
		let started = (date now)
		let run = (with-env (evidence-env $w $c.spec) { in-world $w -c (script $w $"(inputs $w) release-app $app_info $node $meta $compose $facts [] (pushed-json)") })
		let took = ((date now) - $started)
		let failure = (try {
			let out = $"($run.stdout)\n($run.stderr)"
			assert ($run.exit_code != 0) $"($c.name): the release failed: ($out)"
			for t in $c.spec.says { assert (has $out $t) $"($c.name): the output says ($t)\n($out)" }
			# the text as it is, not as `has` flattens it: `# #[` and `##[` differ only in a space
			for t in $c.spec.silent { assert (not ($out | str contains $t)) $"($c.name): the output does not say ($t)\n($out)" }
			let first = ($run.stderr | lines | where {|l| $l | str contains "did not finish its rollout (" } | get -o 0 | default "")
			for t in $c.spec.firstLineSilent { assert (not ($first | str contains $t)) $"($c.name): the first line does not say ($t)\n($first)" }
			mut at = -1
			for t in $c.spec.order {
				let i = ($run.stderr | str index-of $t)
				assert ($i > $at) $"($c.name): ($t) comes after the one before it in the output\n($run.stderr)"
				$at = $i
			}
			assert ($took < ($c.spec.maxSeconds * 1sec)) $"($c.name): took ($took), bound ($c.spec.maxSeconds) s"
			# the evidence comes before the account of the failure, which keeps kubectl's own error, and before the rollback, which still happens
			assert (($run.stderr | str index-of "did not finish its rollout") < ($run.stderr | str index-of "the release failed")) $"($c.name): the evidence comes first"
			assert (has $run.stderr "the release failed: kubectl rollout status deployment/aprende-electric: error: deployment \"aprende-electric\" exceeded its progress deadline") $"($c.name): the error is kubectl's own\n($run.stderr)"
			assert (has $run.stderr "rolled back aprende-crud, aprende-electric") $"($c.name): the rollback was not skipped\n($run.stderr)"
			assert (not ($w.state | path join lease pronto-release | path exists)) $"($c.name): the release's Lease was not deleted"
			let log = (calls $w)
			let failed_at = ($log | enumerate | where {|e| $e.item | str starts-with "rollout status deployment/aprende-electric " } | get index | first)
			let undone_at = ($log | enumerate | where {|e| $e.item | str starts-with "rollout undo" } | get index | first)
			let between = ($log | skip ($failed_at + 1) | first ($undone_at - $failed_at - 1))
			assert ($between | where {|k| ($k | split row " " | first) in [get logs top] } | is-not-empty) $"($c.name): the evidence was read before the rollback"
			assert equal ($between | where {|k| ($k | split row " " | first) not-in [get logs top] }) [] $"($c.name): only reads between the failed wait and the rollback"
			assert equal ($between | where {|k| $k =~ "secret" }) [] $"($c.name): no Secret was read"
			# every log is read as its last lines and its first bytes, never whole
			for l in ($between | where {|k| $k | str starts-with "logs " }) { assert ($l | str contains "--tail=200 --limit-bytes=262144") $"($c.name): a log is read with its limits: ($l)" }
			# the app's own text: one file, readable by the release user alone, outside the repository
			let dir = ($w.dir | path join evidence)
			let files = if ($dir | path exists) { glob $"($dir)/*" } else { [] }
			if $c.spec.noFile {
				assert equal $files [] $"($c.name): no file of the app's text"
			} else if not ($c.spec.fileSays | is-empty) or not ($c.spec.fileSilent | is-empty) {
				assert equal ($files | length) 1 $"($c.name): one file of the app's text: ($files)"
				let f = ($files | first)
				assert equal (mode-of $f) "600" $"($c.name): the file is the release user's alone"
				assert equal (mode-of $dir) "700" $"($c.name): so is its folder"
				assert (has $run.stderr $f) $"($c.name): the output names the file"
				let text = (open --raw $f)
				for t in $c.spec.fileSays { assert (has $text $t) $"($c.name): the file says ($t)\n($text)" }
				for t in $c.spec.fileSilent { assert (not (has $text $t)) $"($c.name): the file does not say ($t)\n($text)" }
			}
			null
		} catch {|e| $e.msg })
		if $failure != null { $failed = ($failed | append $"($c.name): ($failure | lines | first)") }
		rm -rf $w.dir
	}
	assert equal $failed [] $"cases that failed: ($failed | str join '; ')"
}

# The mode of a path, and its files: what a case of the evidence folder looks at afterwards.
def keep-case [name: string, c: record] {
	let w = (sandbox)
	let real = ($w.dir | path join evidence)
	let dir = match $c.folder {
		"new" => $real
		"mode0755" => { mkdir $real; ^chmod 755 $real; $real }
		"symlink" => { let target = ($w.dir | path join elsewhere); mkdir $target; ^chmod 755 $target; ^ln -s $target $real; $real }
		"symlinkSlash" => { let target = ($w.dir | path join elsewhere); mkdir $target; ^chmod 755 $target; ^ln -s $target $real; $"($real)/" }
		"symlinkDot" => { let target = ($w.dir | path join elsewhere); mkdir $target; ^chmod 755 $target; ^ln -s $target $real; $"($real)/." }
		"others" => "/usr"
		"relative" => "evidence-relative"
	}
	let at = if $c.folder in [symlink symlinkSlash symlinkDot] { $w.dir | path join elsewhere } else if $c.folder == "others" { "/usr" } else { $real }
	for o in $c.old {
		let f = ($at | path join $o.name)
		"old" | save -f $f
		^touch -t ((date now) - ($o.days * 1day) | format date "%Y%m%d%H%M") $f
	}
	if $c.failingCat { "#!/bin/sh\nprintf part\nexit 1\n" | save -f ($w.dir | path join bin cat); ^chmod +x ($w.dir | path join bin cat) }
	let file = "pronto-evidence-ns-x-20260101T000000-1.log"
	let r = (in-world $w -c (script $w $"evidence-keep '($dir)' '($file)' 'the text' | to json --raw"))
	let got = if $r.exit_code == 0 { $r.stdout | from json } else { {ok: null, why: $r.stderr} }
	let there = ($at | path join $file)
	let left = (if ($at | path exists) and $c.folder != "others" { ls -a $at | get name | path basename | where {|n| $n not-in [. .. $file] } | sort } else { [] })
	let facts = {
		ok: $got.ok
		says: ($got.why | str contains $c.says)
		dirMode: (if ($at | path exists) { mode-of $at } else { "" })
		fileMode: (if ($there | path exists) { mode-of $there } else { "" })
		newFile: ($there | path exists)
		files: $left
	}
	let want = {ok: $c.ok, says: true, dirMode: $c.dirMode, fileMode: $c.fileMode, newFile: $c.newFile, files: ($c.files | sort)}
	rm -rf $w.dir
	$want | merge {name: $name} | ignore
	if $facts != $want { error make {msg: $"($name): wanted ($want | to nuon), got ($facts | to nuon) \(why: ($got.why))"} }
}

def test_the_evidence_folder_is_private_refuses_a_link_and_prunes_only_its_own_old_files [] {
	print "test the evidence folder is made 0700 with 0600 files, a symbolic link or a relative path is refused, a failed write leaves no partial file, only our own evidence files older than 14 days are deleted, and the folder is found as documented (tests/rollout_evidence.cue)..."
	let r = (test-data evidenceKeep)
	assert equal $r.exit_code 0 $r.stderr
	mut failed = []
	for c in ($r.stdout | from json | transpose name spec) {
		let f = (try { keep-case $c.name $c.spec; null } catch {|e| $e.msg })
		if $f != null { $failed = ($failed | append ($f | lines | first)) }
	}
	let d = (test-data evidenceDir)
	assert equal $d.exit_code 0 $d.stderr
	let w = (sandbox)
	for c in ($d.stdout | from json | transpose name spec) {
		let run = (with-env $c.spec.env { in-world $w -c (script $w "evidence-dir | to json --raw") })
		let got = if $run.exit_code == 0 { $run.stdout | from json } else { $run.stderr }
		if $got != $c.spec.want { $failed = ($failed | append $"($c.name): wanted ($c.spec.want | to nuon), got ($got | to nuon)") }
	}
	rm -rf $w.dir
	assert equal $failed [] $"cases that failed: ($failed | str join '; ')"
}

def test_the_mask_keeps_what_an_engineer_needs_and_stays_fast [] {
	print "test an error that names the auth Deployment, a missing Secret or an image stays readable, and masking 256 KiB of each shape that made a rule slow takes milliseconds (tests/rollout_evidence.cue)..."
	let readable = (test-data maskReadable)
	assert equal $readable.exit_code 0 $readable.stderr
	let w = (sandbox)
	let cases = ($readable.stdout | from json)
	let r = (with-env {MASK_IN: ($cases | to json --raw)} { in-world $w -c (script $w '$env.MASK_IN | from json | each {|t| mask-message $t } | to json --raw') })
	assert equal $r.exit_code 0 $r.stderr
	assert equal ($r.stdout | from json) $cases "what an engineer needs was masked"
	let timed = (test-data maskTimed)
	assert equal $timed.exit_code 0 $timed.stderr
	for c in ($timed.stdout | from json | transpose name spec) {
		let t = (with-env {MASK_UNIT: $c.spec.unit, MASK_N: ($c.spec.times | into string)} {
			in-world $w -c (script $w 'let t = (1..($env.MASK_N | into int) | each {$env.MASK_UNIT} | str join); let d = (timeit { mask-credentials $t | ignore }); {bytes: ($t | str length), ms: (($d / 1ms) | math round | into int)} | to json --raw')
		})
		assert equal $t.exit_code 0 $t.stderr
		let got = ($t.stdout | from json)
		print $"  ($c.name): ($got.bytes) bytes masked in ($got.ms) ms"
		assert ($got.ms < ($c.spec.seconds * 1000)) $"($c.name): ($got.bytes) bytes took ($got.ms) ms, bound ($c.spec.seconds) s"
	}
	rm -rf $w.dir
}

def test_a_stderr_that_cannot_be_written_never_replaces_kubectls_error [] {
	print "test the evidence of a failed wait, run with a stderr nobody reads (a broken pipe), still ends with kubectl's own error..."
	let w = (sandbox)
	"aprende-electric" | save -f ($w.state | path join rollout_fail)
	let path = ([($w.dir | path join bin)] | append $env.PATH)
	let body = $"source ($release_nu); try { rollout-wait 'deployment/aprende-electric' aprende 1 {keep: '', tenant: false} } catch {|e| print $e.msg }"
	let r = (with-env {PATH: $path, FAKE_DIR: $w.state} { do { cd $w.app; ^sh -c '{ "$0" --no-config-file -c "$1" 2>&1 1>&3 3>&- | true; } 3>&1' $nu.current-exe $body } | complete })
	assert (has $r.stdout "exceeded its progress deadline") $"kubectl's error was replaced: ($r.stdout)"
	assert (not (has $r.stdout "I/O error")) $r.stdout
	rm -rf $w.dir
}

def test_every_rollout_wait_of_the_flow_prints_the_evidence_of_its_failure [] {
	print "test each of the four waits for a Deployment's rollout (runtime services, components, clocks, a clock's handover) prints the evidence of a Deployment only it waits for, before the failure is reported (tests/rollout_evidence.cue)..."
	let r = (test-data rolloutWaits)
	assert equal $r.exit_code 0 $r.stderr
	mut failed = []
	for c in ($r.stdout | from json | transpose name spec) {
		let w = (sandbox)
		let dep = $c.spec.dep
		if $c.spec.world == "ticker" {
			let p = ($w.dir | path join compose.json)
			open $p | update services {|s| $s.services | merge {ticker: {environment: {SERVICE_JWT: "x", TICK: "1"}}} } | to json | save -f $p
		}
		if $c.spec.world in [clock handover] { with-services $w }
		if $c.spec.world == "handover" { seed-cronjob $w }
		let pushed = if $c.spec.world == "ticker" { pushed-json ticker } else if $c.spec.world in [clock handover] { pushed-json flagd notifier rclone-s3 imgproxy } else { pushed-json }
		$dep | save -f ($w.state | path join rollout_fail)
		mkdir ($w.state | path join evidence)
		$c.spec.scenario | to json | save -f ($w.state | path join evidence $"($dep).json")
		let run = (with-env (evidence-env $w {}) { in-world $w -c (script $w $"(inputs $w) release-app $app_info $node $meta $compose $facts [] ($pushed)") })
		let failure = (try {
			assert ($run.exit_code != 0) $"($c.name): the release failed"
			assert (has $run.stderr $"deployment/($dep) in aprende did not finish its rollout") $"($c.name): the evidence of ($dep)\n($run.stderr)"
			assert (has $run.stderr $"pod ($dep)-aaa [new ReplicaSet]: phase Running") $"($c.name): its pod\n($run.stderr)"
			assert (has $run.stderr $"the evidence of deployment/($dep) is complete") $"($c.name): complete\n($run.stderr)"
			assert (has $run.stderr $"exceeded its progress deadline") $"($c.name): kubectl's own error\n($run.stderr)"
			assert (not (has $run.stderr "app text")) $"($c.name): the app's text is not in the output"
			let log = (calls $w)
			let waited = ($log | enumerate | where {|e| $e.item | str starts-with $"rollout status deployment/($dep) " } | get index | first)
			let read = ($log | enumerate | where {|e| $e.item | str starts-with $"get deployment/($dep) " } | get index | first)
			assert ($read == $waited + 1) $"($c.name): the evidence is read right after the failed wait"
			null
		} catch {|e| $e.msg })
		if $failure != null { $failed = ($failed | append $"($c.name): ($failure | lines | first)") }
		rm -rf $w.dir
	}
	assert equal $failed [] $"cases that failed: ($failed | str join '; ')"
}

def test_the_evidence_limits_are_the_documented_ones [] {
	print "test the evidence's limits are 60 s in all, 10 s a read, 4 pods, 6 containers, 8 events, 240 characters a line, 200 log lines and 256 KiB of a log..."
	let w = (sandbox)
	let r = (in-world $w -c (script $w "evidence-limits | to json --raw"))
	assert equal $r.exit_code 0 $r.stderr
	assert equal ($r.stdout | from json) {seconds: 60, call: 10, pods: 4, containers: 6, events: 8, width: 240, logLines: 200, logBytes: 262144}
	rm -rf $w.dir
}

def test_a_new_deployment_has_nothing_to_undo [] {
	print "test a first release that fails has no earlier revision to go back to..."
	let w = (sandbox)
	"aprende-crud" | save -f ($w.state | path join rollout_fail)
	let r = (in-world $w -c (script $w $"(inputs $w) release-app $app_info $node $meta $compose $facts [] (pushed-json)"))
	assert ($r.exit_code != 0)
	assert equal (calls $w | where {|c| $c | str starts-with "rollout undo" }) []
	assert ("delete deployment aprende-crud -n aprende --ignore-not-found" in (calls $w)) "a Deployment the failed release created is deleted, not left rolling out"
	rm -rf $w.dir
}

def test_a_failed_job_stops_before_the_deployments [] {
	print "test a Job that fails stops the release before any Deployment is applied..."
	let w = (sandbox)
	"" | save -f ($w.state | path join job_fail)
	let r = (in-world $w -c (script $w $"(inputs $w) release-app $app_info $node $meta $compose $facts [] (pushed-json)"))
	assert ($r.exit_code != 0)
	assert (has $r.stderr "did not complete") $r.stderr
	assert (has $r.stderr "the wait for the database of job/") "the wait's own logs are printed when a Job fails"
	assert (has $r.stderr "database:5432 - no response") $r.stderr
	assert (not ((writes $w) | any {|c| $c | str contains "Deployment/" })) "no Deployment was applied"
	rm -rf $w.dir
}

def test_a_rejected_dry_run_writes_nothing_of_the_release [] {
	print "test the server's refusal of an object stops the release after the Namespace and before the rest..."
	let w = (sandbox)
	"Cluster" | save -f ($w.state | path join reject)
	let r = (in-world $w -c (script $w $"(inputs $w) release-app $app_info $node $meta $compose $facts [] (pushed-json)"))
	assert ($r.exit_code != 0)
	assert (has $r.stderr "admission webhook denied") $r.stderr
	assert equal (writes $w | length) 1
	rm -rf $w.dir
}

def test_check_never_asks_quiesce_when [] {
	print "test --check asks nothing of quiesce.when and writes nothing..."
	let w = (quiesce-world)
	let change = 'upsert quiesce {deployments: ["aprende-crud"], when: ["sh" "-c" "kubectl marker-when >/dev/null; echo busy"], seconds: 90}'
	let r = (in-world $w -c (script $w (with-node $w $change $"release-app $app_info $node $meta $compose $facts [] (pushed-json) --check")))
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	assert (not ((calls $w) | any {|c| $c == "marker-when" })) "not asked under --check"
	assert equal (writes $w) []
	rm -rf $w.dir
}

def test_unquiesce_writes_only_the_scales_and_goes_with_no_other_flag [] {
	print "test --unquiesce puts the recorded replicas back, writes nothing else, and is refused with another flag..."
	let w = (quiesce-world)
	mkdir ($w.state | path join quiesced)
	"0" | save -f ($w.state | path join replicas aprende-crud)
	"3" | save -f ($w.state | path join quiesced aprende-crud)
	let r = (in-world $w $release_nu --app $w.app --unquiesce)
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	assert (has $r.stdout "unquiesced aprende-crud") $r.stdout
	assert equal (writes $w) []
	assert equal (patches $w) [$put_back_crud]
	assert equal (replicas-of $w crud) "3"
	assert (not (held-by $w crud)) "the record is gone"
	let again = (in-world $w $release_nu --app $w.app --unquiesce)
	assert (has $again.stdout "nothing is quiesced in aprende") $again.stdout
	assert equal (patches $w) [$put_back_crud]
	for flags in [[--check] [--delete --preview rc] [--serving]] {
		let x = (in-world $w $release_nu --app $w.app --unquiesce ...$flags)
		assert ($x.exit_code != 0) ($flags | str join " ")
		assert (has $x.stderr "go with no other flag, and one at a time") $x.stderr
	}
	rm -rf $w.dir
}

def test_empty_quiesce_and_beforejobs_change_nothing [] {
	print "test a release with the empty defaults reads no Deployment list, scales nothing and runs no beforeJobs hook..."
	let w = (sandbox)
	let r = (in-world $w -c (script $w $"(inputs $w) if $node.quiesce != {deployments: [], seconds: 90} or $node.hooks.beforeJobs != [] { error make {msg: 'the defaults are not empty'} }; release-app $app_info $node $meta $compose $facts [] (pushed-json)"))
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	assert equal (patches $w) []
	assert (not ((calls $w) | any {|c| $c | str starts-with "get deployments" })) "no list of Deployments is read"
	assert (not ((writes $w) | any {|c| $c | str contains "quiesced-replicas" })) "no record is written"
	rm -rf $w.dir
}

def test_delete_refuses_the_release_namespace [] {
	print "test --delete refuses production's namespace, and without a preview..."
	let w = (sandbox)
	let r = (in-world $w $release_nu --app $w.app --delete)
	assert ($r.exit_code != 0)
	assert (has $r.stderr "--delete removes a preview's namespace; aprende is the release's") $r.stderr
	assert equal (writes $w) []
	let ok = (in-world $w $release_nu --app $w.app --delete --preview rc)
	assert equal $ok.exit_code 0 $"($ok.stdout)($ok.stderr)"
	assert equal (writes $w) ["delete namespace aprende-rc --ignore-not-found --wait=true"]
	rm -rf $w.dir
}

def test_refusals [] {
	print "test a release refuses what it does not do yet or what would hurt, before anything is built..."
	let w = (sandbox)
	let r = (in-world $w -c (script $w $"(inputs $w) refuse $app_info $node $meta {services: {airlock: {}}} false"))
	assert (has $r.stderr "runs the airlock") $r.stderr
	let r2 = (in-world $w -c (script $w $"(inputs $w) refuse $app_info \($node | upsert name 'other'\) $meta $compose false"))
	assert (has $r2.stderr "the app's folder is aprende, but its Node is named other") $r2.stderr
	let r3 = (in-world $w -c (script $w $"(inputs $w) refuse $app_info $node $meta $compose true"))
	assert (has $r3.stderr "render.enabled is true but the app's compose project lacks a render service") $r3.stderr
	let r4 = (in-world $w -c (script $w $"(inputs $w) refuse $app_info \($node | upsert preview 'x'\) $meta $compose false"))
	assert (has $r4.stderr "the preview x would release into the production namespace aprende") $r4.stderr
	# events (vector and the lake writer) are released from upstream 1.20 on: this runtime (1.21) accepts them, and the closed older schema (1.19.8), whose render has neither, refuses them
	let r5 = (in-world $w -c (script $w $"(inputs $w) refuse $app_info $node $meta {services: {vector: {}}} false"))
	assert equal $r5.exit_code 0 $"a runtime that releases events accepts them: ($r5.stderr)"
	let old = if ($env.PRONTO_RUNTIME_1_19? | is-not-empty) { $env.PRONTO_RUNTIME_1_19 } else { ^mise where "github:bonisoft3/pronto@1.19.8" | str trim }
	assert ($old | path join k8s release.nu | path exists) $"no pronto runtime 1.19.8 at ($old): set PRONTO_RUNTIME_1_19 or install github:bonisoft3/pronto@1.19.8"
	let r5_old = (in-world $w --runtime $old -c (script $w $"(inputs $w) refuse $app_info $node $meta {services: {vector: {}}} false"))
	assert (has $r5_old.stderr "runs events (vector and the lake writer), which the pronto runtime it pins does not release") $r5_old.stderr
	# upstream 1.29 makes App.namespace the App's name, a preview's too: accepted (the schema moves upstream's objects); any other namespace is still refused
	let r6 = (in-world $w -c (script $w $"(inputs $w) refuse $app_info \($node | upsert preview 'rc' | upsert namespace 'aprende-rc'\) \($meta | upsert namespace 'aprende'\) $compose false"))
	assert equal $r6.exit_code 0 $"the App's name as its namespace is accepted in a preview: ($r6.stderr)"
	let r7 = (in-world $w -c (script $w $"(inputs $w) refuse $app_info \($node | upsert preview 'rc' | upsert namespace 'aprende-rc'\) \($meta | upsert namespace 'aprende-rc'\) $compose false"))
	assert equal $r7.exit_code 0 $"the Node's namespace as the App's is accepted, as before 1.29: ($r7.stderr)"
	let r8 = (in-world $w -c (script $w $"(inputs $w) refuse $app_info \($node | upsert preview 'rc' | upsert namespace 'aprende-rc'\) \($meta | upsert namespace 'other'\) $compose false"))
	assert (has $r8.stderr "App.namespace is other, but Node.namespace is aprende-rc") $r8.stderr
	rm -rf $w.dir
}

# From 1.32 verify@k8s probes the k8s deployment's own `domain`: a production release whose deployment names another host than Node.hosts.production would be verified somewhere it is not served.
def test_the_deployments_domain_is_the_host_the_node_serves [] {
	print "test a production release refuses a k8s deployment domain that is not the host the release serves (a tenant's included), and accepts none, the same, or a preview..."
	let rt = (runtime-dir-1-28)
	let served = "aprende.example.test"
	let try = {|domain: any, node_edit: string|
		let k8s = ({tier: "production", target: "k8s", identity: {providers: ["google"], broker: "https://id.example.com"}} | merge (if $domain == null { {} } else { {domain: $domain} }))
		let w = (sandbox-1-28 --config (deployments-config --k8s $k8s))
		let r = (in-world $w --runtime $rt -c (script $w $"(inputs $w) let node = \($node | upsert hosts {production: '($served)'} | upsert host '($served)'($node_edit)\); refuse $app_info $node $meta $compose false"))
		rm -rf $w.dir
		$r
	}
	let other = (do $try "other.example.test" "")
	assert ($other.exit_code != 0) "a different domain is refused"
	assert (has $other.stderr "the k8s deployment's domain in config.json is other.example.test, but the release is served at aprende.example.test") $other.stderr
	assert equal (do $try $served "").exit_code 0 "the same domain is accepted"
	assert equal (do $try null "").exit_code 0 "no domain is accepted"
	assert equal (do $try "other.example.test" " | upsert preview 'rc' | upsert namespace 'aprende-rc'").exit_code 0 "a preview is not verified at the deployment's domain"
	# a tenant's release is served at the tenant's host: its game's domain is held to that, not to hosts.production
	let tenant = " | upsert host 'game.studio.test' | upsert namespace 'tenant-game'"
	assert equal (do $try "game.studio.test" $tenant).exit_code 0 "a tenant whose deployment domain is the tenant host is accepted"
	let wrong = (do $try $served $tenant)
	assert ($wrong.exit_code != 0) "a tenant whose deployment domain is not the tenant host is refused"
	assert (has $wrong.stderr "is aprende.example.test, but the release is served at game.studio.test") $wrong.stderr
}

def test_the_programs_release_refusals_stop_a_release [] {
	print "test the facts' releaseRefusals stop the release with their reasons, and facts without the field refuse nothing..."
	let w = (sandbox)
	let r = (in-world $w -c (script $w $"(inputs $w) check-release-refusals \($facts | upsert releaseRefusals ['an effect reaches a sink the node does not run' 'a second reason']\)"))
	assert ($r.exit_code != 0)
	assert (has $r.stderr "an effect reaches a sink the node does not run\na second reason") $r.stderr
	let ok = (in-world $w -c (script $w $"(inputs $w) check-release-refusals \($facts | reject -o releaseRefusals\); check-release-refusals \($facts | upsert releaseRefusals []\)"))
	assert equal $ok.exit_code 0 $ok.stderr
	rm -rf $w.dir
}

# The facts' realms: the engine renders no realm subdomain, so a program that declares one is refused (the field still goes to the release data, from 1.20 on).
def test_a_program_with_realms_is_refused [] {
	print "test a program that declares realms is refused, and one with none is not..."
	let w = (sandbox)
	let r = (in-world $w -c (script $w $"(inputs $w) check-release-refusals \($facts | upsert realms ['acme']\)"))
	assert ($r.exit_code != 0)
	assert (has $r.stderr "does not release realm subdomains yet") $r.stderr
	let ok = (in-world $w -c (script $w $"(inputs $w) check-release-refusals \($facts | upsert realms []\); check-release-refusals \($facts | reject -o realms\)"))
	assert equal $ok.exit_code 0 $ok.stderr
	rm -rf $w.dir
}

def test_retire_is_deleted_as_kind_dot_group [] {
	print "test retire deletes by kind.group, so no alias can name another resource..."
	let w = (sandbox)
	let body = (with-node $w "upsert retire [{kind: Deployment, name: old, resource: deployment.apps}]" $"release-app $app_info $node $meta $compose $facts [] (pushed-json)")
	let r = (in-world $w -c (script $w $body))
	assert equal $r.exit_code 0 $"($r.stdout)($r.stderr)"
	assert ((calls $w) | any {|c| $c == "delete deployment.apps old -n aprende --ignore-not-found" })
	rm -rf $w.dir
}

def test_dry_run_leaves_jobs_an_earlier_release_left_alone [] {
	print "test the server dry run does not apply a Job over the earlier release's (immutable template), it creates it under another name..."
	let w = (sandbox)
	"aprende-initdb aprende-migrate" | save -f ($w.state | path join existing_jobs)
	let r = (in-world $w $release_nu --app $w.app --check)
	assert equal $r.exit_code 0 $"($r.stdout)($r.stderr)"
	let log = (calls $w)
	assert ($log | any {|c| $c =~ "^create --dry-run=server -f - <- Job/aprende-initdb-dryrun,Job/aprende-migrate-dryrun$" }) ($log | str join "\n")
	assert (not ($log | any {|c| $c =~ "apply --dry-run=server.*Job/" })) "no Job was applied in place"
	assert equal (writes $w) []
	# and the release itself goes through
	let r2 = (in-world $w -c (script $w $"(inputs $w) release-app $app_info $node $meta $compose $facts [] (pushed-json)"))
	assert equal $r2.exit_code 0 $"($r2.stdout)($r2.stderr)"
	rm -rf $w.dir
}

def test_check_and_delete_cannot_be_given_together [] {
	print "test --check --delete is refused and writes nothing..."
	let w = (sandbox)
	let r = (in-world $w $release_nu --app $w.app --check --delete --preview rc)
	assert ($r.exit_code != 0)
	assert (has $r.stderr "--check and --delete cannot be given together") $r.stderr
	assert equal (writes $w) []
	rm -rf $w.dir
}

def test_preflight_refuses_a_pin_nobody_validated [] {
	print "test a pronto runtime outside validated_pins is refused in the preflight..."
	let w = (sandbox)
	let r = (in-world $w -c (script $w $"(inputs $w) $env.PRONTO_RUNTIME = '($w.dir)/9.9.9'; preflight $app_info $node $fwd --check"))
	assert ($r.exit_code != 0)
	assert (has $r.stderr "the pronto runtime is 9.9.9; this engine is validated against 1.5.0, 1.5.1, 1.6.0, 1.7.0") $r.stderr
	assert equal (writes $w) []
	rm -rf $w.dir
}

def test_preflight_needs_its_tools [] {
	print "test a tool missing from the PATH fails the preflight, naming it..."
	let msg = (try { require-tools ["sh" "no-such-tool-xyz"]; "no error" } catch {|e| $e.msg })
	assert (has $msg "missing on the PATH: no-such-tool-xyz") $msg
	let w = (sandbox)
	# a check needs no crane
	let ok = (in-world $w -c (script $w $"(inputs $w) preflight $app_info $node $fwd --check"))
	assert equal $ok.exit_code 0 $ok.stderr
	rm -rf $w.dir
}

# An aprende whose Node declares two services and the blob plane: flagd (a seeded ConfigMap mounted, a clock, a Deployment unless `--cronjob`) and a notifier
# (a Secret it reads).
def with-services [w: record, --cronjob] {
	(r#'
Node: services: {flagd: {port: 8693, files: "/etc/flags-live": "aprende-flags", seed: "aprende-flags": "flags/flags.json", clock: CLOCK, metrics: port: 9599}, notifier: {port: 8698, secrets: VAPID_PRIVATE_KEY: "notify-vapid"}}
Node: blobs: {bucket: "b-blobs", provider: "projects/1/locations/global/workloadIdentityPools/p/providers/q", serviceAccount: "b@p.iam.gserviceaccount.com"}
Node: metricsExport: {project: "my-project", provider: "projects/1/locations/global/workloadIdentityPools/p/providers/q", serviceAccount: "m@p.iam.gserviceaccount.com"}
'# | str replace "CLOCK" (if $cronjob { "{}" } else { "{deployment: true}" })) | save --append ($w.app | path join release.cue)
	mkdir ($w.app | path join flags)
	'{"flags": {}}' | save -f ($w.app | path join flags flags.json)
	mkdir ($w.state | path join secrets)
	"" | save -f ($w.state | path join secrets notify-vapid)
}

def test_services_are_built_seeded_rolled_out_and_checked_for_their_sidecar [] {
	print "test a release builds its services' images, seeds a missing ConfigMap once, signs the token, and waits for each Deployment and its sidecar..."
	let w = (sandbox)
	with-services $w
	let extra = [flagd notifier rclone-s3 imgproxy]
	# the images: the services' and the blob plane's, once each, beside upstream's
	let built = (in-world $w -c (script $w $"(inputs $w) render build-services $compose false \(render own-images $node\) | to json --raw"))
	assert equal $built.exit_code 0 $built.stderr
	assert equal ($built.stdout | str trim | from json | sort) ([database crud electric auth caddy migrate flagd notifier rclone-s3 imgproxy] | sort)
	let r = (in-world $w -c (script $w $"(inputs $w) release-app $app_info $node $meta $compose $facts [] (pushed-json ...$extra)"))
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	let log = (calls $w)
	let at = {|pat| $log | enumerate | where {|e| $e.item =~ $pat } | get index }
	# the seed: a create of the ConfigMap, once, before the objects that mount it
	assert equal (do $at "^create -f - <- ConfigMap/aprende-flags$" | length) 1 "the ConfigMap is made once"
	assert ((do $at "^create -f - <- ConfigMap/aprende-flags$" | first) < (do $at "^apply --server-side --force-conflicts --field-manager=pronto-release -f - <-.*Deployment/aprende-flagd" | first)) "the seed comes before the Deployments"
	assert (has $r.stdout "seeding the ConfigMap aprende-flags from flags/flags.json")
	# the service token, then every service's rollout and the sidecar check
	assert ((do $at "Secret/aprende-service-token" | length) > 0) "the service token was applied"
	for d in [aprende-flagd aprende-notifier aprende-rclone-s3 aprende-imgproxy aprende-metrics-export] {
		assert ($log | any {|c| $c | str contains $"rollout status deployment/($d) " }) $"($d) was waited for"
	}
	assert ($log | any {|c| $c | str contains "app.kubernetes.io/component in (crud,electric,auth,caddy,flagd,notifier,rclone-s3,imgproxy)" }) ($log | str join "\n")
	# PRONTO-3841: the clock is one Deployment, never a CronJob; with no CronJob of an earlier engine there is nothing to delete or hold, and the release waits for the pod
	assert ($log | any {|c| ($c | str contains "apply --server-side --force-conflicts --field-manager=pronto-release -f - <-") and ($c | str contains "Deployment/aprende-flagd-clock") }) "the clock is applied as a Deployment"
	assert (not ($log | any {|c| $c | str contains "CronJob/aprende-flagd-clock" })) "no CronJob is applied for the clock"
	assert (not ($log | any {|c| $c =~ "^(delete cronjob|scale deployment/aprende-flagd-clock)" })) "no CronJob to replace: nothing deleted, nothing scaled"
	assert ($log | any {|c| $c | str contains "rollout status deployment/aprende-flagd-clock " }) "the clock's rollout was waited for"
	# a ConfigMap that is there is never written over
	rm -f ($w.state | path join calls.jsonl)
	mkdir ($w.state | path join cm)
	'{"metadata": {"name": "aprende-flags"}, "data": {"flags.json": "live"}}' | save -f ($w.state | path join cm aprende-flags)
	let again = (in-world $w -c (script $w $"(inputs $w) release-app $app_info $node $meta $compose $facts [] (pushed-json ...$extra)"))
	assert equal $again.exit_code 0 $"($again.stdout)\n($again.stderr)"
	assert equal (calls $w | where {|c| $c == "create -f - <- ConfigMap/aprende-flags" } | length) 0 "a ConfigMap that exists is left alone"
	rm -rf $w.dir
}

# --- a clock's handover from an earlier engine's CronJob to its Deployment (PRONTO-3841) ---

const clock = "aprende-flagd-clock"

# One release of with-services' aprende, the state of the sandbox as the caller left it.
def clocked-release [w: record]: nothing -> record {
	in-world $w -c (script $w $"(inputs $w) release-app $app_info $node $meta $compose $facts [] (pushed-json flagd notifier rclone-s3 imgproxy)")
}

# The earlier engine's CronJob of the clock, as the fake kubectl keeps it: running (suspend false) with `active` reads that still see a poke in flight.
def seed-cronjob [w: record, --suspend, --active: int = 0] {
	mkdir ($w.state | path join cronjob)
	{suspend: $suspend, active_polls: $active} | to json | save -f ($w.state | path join cronjob $clock)
}

# What runs afterwards: {cronjob: null or {suspend}, pod: its replicas (null before any)}.
def clock-state [w: record]: nothing -> record {
	let cj = ($w.state | path join cronjob $clock)
	let rep = ($w.state | path join replicas $clock)
	{cronjob: (if ($cj | path exists) { open --raw $cj | from json | select suspend } else { null }), pod: (if ($rep | path exists) { open $rep | into int } else { null })}
}

# The clock's pods that are available, as the fake keeps them: as many as it asks for unless `available/<name>` says fewer. A pod that is only asked for is not a clock that runs.
def pod-available [w: record]: nothing -> int {
	let f = ($w.state | path join available $clock)
	if ($f | path exists) { open $f | into int } else { (clock-state $w).pod | default 0 }
}

# How many clocks run: the CronJob when it is there and not suspended, the pod when it is at 1 or more. A handover leaves exactly one, or says it left none.
def clocks-running [w: record]: nothing -> int {
	let s = (clock-state $w)
	(if $s.cronjob != null and not $s.cronjob.suspend { 1 } else { 0 }) + (if ($s.pod | default 0) > 0 and (pod-available $w) > 0 { 1 } else { 0 })
}

# The index of the first call that matches, in the order the release made them.
def first-call [log: list<string>, pattern: string]: nothing -> int {
	let at = ($log | enumerate | where {|e| $e.item =~ $pattern } | get index)
	if ($at | is-empty) { error make {msg: $"no call matches ($pattern)"} }
	$at | first
}

def last-call [log: list<string>, pattern: string]: nothing -> int {
	let at = ($log | enumerate | where {|e| $e.item =~ $pattern } | get index)
	if ($at | is-empty) { error make {msg: $"no call matches ($pattern)"} }
	$at | last
}

def test_a_clock_changes_hands_only_after_every_check_and_never_runs_twice [] {
	print "test a clock whose CronJob an earlier engine made is applied at 0 replicas, handed over after every rollout (suspend, let its poke finish, scale up, wait, delete), and never runs beside it (PRONTO-3841)..."
	let w = (sandbox)
	with-services $w
	seed-cronjob $w --active 5
	let r = (clocked-release $w)
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	let log = (calls $w)
	# the apply carries the Deployment at 0 replicas: it never starts beside the CronJob
	let applied = (open ($w.state | path join all_objects.jsonl) | lines | each {|l| $l | from json } | flatten | where {|o| $o.kind == Deployment and $o.metadata.name == $clock })
	assert equal ($applied | last | get spec.replicas) 0 "the clock's Deployment is last applied at 0 replicas while the CronJob runs (a server dry run before it carries the render's 1)"
	# the order: every other rollout and the sidecar check, then suspend, the poke in flight let finish (two reads that still see it), scale up, the pod's rollout, delete
	let others = (last-call $log "^rollout status deployment/aprende-(flagd|notifier|rclone-s3|imgproxy|metrics-export) ")
	let suspended = (first-call $log '^patch cronjob.batch aprende-flagd-clock .*"suspend":true')
	let reads = ($log | enumerate | where {|e| $e.item =~ "^get cronjob.batch aprende-flagd-clock " and $e.index > $suspended } | length)
	let up = (first-call $log "^scale deployment/aprende-flagd-clock -n aprende --replicas=1$")
	let waited = (first-call $log "^rollout status deployment/aprende-flagd-clock ")
	let gone = (first-call $log "^delete cronjob.batch aprende-flagd-clock ")
	assert ($others < $suspended and $suspended < $up and $up < $waited and $waited < $gone) "suspend, scale up, wait, delete: in that order, after every other rollout"
	assert ($reads >= 3) "the release read the CronJob until no poke was running"
	assert equal (clock-state $w) {cronjob: null, pod: 1} "after the handover the pod runs and the CronJob is gone"
	# a second release, the handover done: no CronJob to hold, suspend, scale or delete; the Deployment is applied at 1 and waited for
	rm -f ($w.state | path join calls.jsonl)
	rm -f ($w.state | path join all_objects.jsonl)
	let again = (clocked-release $w)
	assert equal $again.exit_code 0 $"($again.stdout)\n($again.stderr)"
	let l2 = (calls $w)
	assert (not ($l2 | any {|c| $c =~ "^(patch cronjob|delete cronjob|scale deployment/aprende-flagd-clock)" })) "a finished handover is left alone"
	let again_applied = (open ($w.state | path join all_objects.jsonl) | lines | each {|l| $l | from json } | flatten | where {|o| $o.kind == Deployment and $o.metadata.name == $clock })
	assert equal ($again_applied | last | get spec.replicas) 1 "the clock's Deployment is applied at 1 replica"
	assert ($l2 | any {|c| $c | str contains "rollout status deployment/aprende-flagd-clock " }) "and its rollout is waited for"
	assert equal (clock-state $w) {cronjob: null, pod: 1}
	rm -rf $w.dir
}

# --- a clock turned back to its CronJob (`clock.deployment` off again, PRONTO-1982) ---

# The Deployment an earlier release made, running: replicas 1 and a revision, as the fake kubectl keeps one.
def seed-clock-deployment [w: record, --replicas: int = 1] {
	mkdir ($w.state | path join replicas) ($w.state | path join revision)
	$"($replicas)" | save -f ($w.state | path join replicas $clock)
	"1" | save -f ($w.state | path join revision $clock)
}

# Flags are marker files the fake kubectl reads, `name` or `name=content`.
def set-flags [w: record, flags: list<string>] {
	for f in $flags { let kv = ($f | split row "="); ($kv | get 1? | default "") | save -f ($w.state | path join ($kv | first)) }
}

def test_a_clock_turned_back_to_its_cronjob_runs_one_clock_at_every_point [] {
	print "test a clock whose `deployment` is off while an earlier release's Deployment pokes: the pod is taken to 0 and gone, then the CronJob is applied running (never suspended), and the Deployment is deleted last, after every rollout (PRONTO-1982)..."
	let w = (sandbox)
	with-services $w --cronjob
	seed-clock-deployment $w
	assert equal (clocks-running $w) 1 "before: the pod is the one clock"
	let r = (clocked-release $w)
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	let log = (calls $w)
	let sent = (open ($w.state | path join all_objects.jsonl) | lines | each {|l| $l | from json } | flatten)
	let cronjobs = ($sent | where {|o| $o.kind == CronJob and $o.metadata.name == $clock })
	assert ($cronjobs | is-not-empty) "the clock is applied as a CronJob"
	assert equal ($cronjobs | last | get spec.suspend?) false "and running, never suspended"
	assert (($sent | where {|o| $o.kind == Deployment and $o.metadata.name == $clock }) | is-empty) "no Deployment of the clock is applied"
	assert (not ($log | any {|c| $c =~ "^patch cronjob" })) "the CronJob is neither suspended nor resumed"
	assert (not ($log | any {|c| $c =~ "^scale deployment/aprende-flagd-clock .*--replicas=[1-9]" })) "the pod is never scaled up"
	let annotation = (first-call $log "^patch deployment aprende-flagd-clock")
	let down = (first-call $log "^scale deployment/aprende-flagd-clock -n aprende --replicas=0$")
	let applied = (first-call $log "^apply --server-side.* <- CronJob/aprende-flagd-clock$")
	let others = (last-call $log "^rollout status deployment/aprende-(flagd|notifier|rclone-s3|imgproxy|metrics-export) ")
	let gone = (first-call $log "^delete deployment.apps aprende-flagd-clock ")
	assert ($annotation < $down and $down < $applied and $applied < $others and $others < $gone) "the quiesce annotation dropped, the pod down, the CronJob applied, every rollout, and only then the Deployment deleted"
	assert equal (clock-state $w) {cronjob: {suspend: false}, pod: null} "after the way back the CronJob runs and the Deployment is gone"
	assert equal (clocks-running $w) 1
	# a second release: no Deployment to take down
	rm -f ($w.state | path join calls.jsonl)
	let again = (clocked-release $w)
	assert equal $again.exit_code 0 $"($again.stdout)\n($again.stderr)"
	assert (not (calls $w | any {|c| $c =~ "^(scale deployment/aprende-flagd-clock|delete deployment.apps)" })) "a clock already back is left alone"
	assert equal (clocks-running $w) 1
	rm -rf $w.dir
}

# A step of the way back that fails: the release fails, says what runs, and exactly `running` clocks run (never two, and none only when the error says so).
def clock-back-fails [name: string, flags: list<string>, want: record, running: int, message: string] {
	let w = (sandbox)
	with-services $w --cronjob
	seed-clock-deployment $w
	set-flags $w $flags
	let r = (clocked-release $w)
	assert ($r.exit_code != 0) $"($name): the release must fail"
	assert (has $"($r.stdout)($r.stderr)" $message) $"($name): ($message): ($r.stdout)\n($r.stderr)"
	assert equal (clock-state $w) $want $"($name): which clock is left running"
	assert equal (clocks-running $w) $running $"($name): how many clocks run"
	rm -rf $w.dir
}

def test_a_way_back_that_fails_leaves_exactly_one_clock_and_says_which [] {
	print "test a clock's way back that fails at any step leaves exactly one clock, and none only when the error says so (PRONTO-1982)..."
	# the pod cannot be taken down: it runs
	clock-back-fails scale [fail_scale_down=always] {cronjob: null, pod: 1} 1 "the Deployment asks for 1, 1 available, no CronJob exists"
	# the scale to 0 lands but reports a failure: the pod is put back to 1, no CronJob runs it yet
	clock-back-fails "scale lands" [fail_scale_down_lands=1] {cronjob: null, pod: 1} 1 "the Deployment asks for 1, 1 available, no CronJob exists"
	# the pod is still listed after the wait: it is put back to 1
	clock-back-fails "pod stuck" [clock_pod_stuck] {cronjob: null, pod: 1} 1 "a pod of it may still be running or stopping"
	# the pods cannot be read until the deadline: the pod is put back to 1
	clock-back-fails "pods unread" [fail_pods_read=always] {cronjob: null, pod: 1} 1 "a pod of it may still be running or stopping"
	# the pod cannot be put back either: no clock runs, and the error says so
	clock-back-fails "no way back" [fail_scale_down_lands=1 fail_scale_up] {cronjob: null, pod: 0} 0 "NO CLOCK RUNS"
	# the scale-up lands but reports a failure: the Deployment is read again, so it is not called a failure
	clock-back-fails "scale-up lands" [fail_scale_down_lands=1 fail_scale_up_lands=1] {cronjob: null, pod: 1} 1 "the Deployment asks for 1, 1 available, no CronJob exists"
	# the CronJob cannot be applied: the pod is put back to 1
	clock-back-fails "apply fails" [fail_apply_cronjob] {cronjob: null, pod: 1} 1 "the Deployment asks for 1, 1 available, no CronJob exists"
	# the Lease is lost after the scale-down: nothing is touched, and the error says the state is unknown
	clock-back-fails "lease lost" [lease_steal_on_scale_down] {cronjob: null, pod: 0} 0 "another release holds the namespace"
	# the Lease is taken before the way back's first write: nothing of the clock is touched
	clock-back-fails "lease lost before" ["lease_steal_before=^create -f - <- ConfigMap/aprende-flags"] {cronjob: null, pod: 1} 1 "another release holds the namespace"
	# the Lease cannot be read when the CronJob's apply fails: nothing is put back, and the error says it is not known whether the last write landed
	clock-back-fails "lease unreadable" ["lease_unreadable_before=^apply --server-side.* <- CronJob/aprende-flagd-clock$" fail_apply_cronjob] {cronjob: null, pod: 0} 0 "the Lease could not be read"
	# the CronJob's apply lands and reports a failure: the CronJob is read, it runs, so the pod stays at 0
	clock-back-fails "apply lands" [fail_apply_cronjob_lands] {cronjob: {suspend: false}, pod: 0} 1 "cronjob/aprende-flagd-clock runs"
	# the pod asked for again never becomes available: the error says what was read, and no clock is claimed
	clock-back-fails "asked, not available" [fail_scale_down_lands=1 scale_up_unavailable] {cronjob: null, pod: 1} 0 "asks for 1, 0 available"
	# the CronJob runs after the pod was asked for again (a hand, a late apply): the pod goes back to 0, and the error says what was read
	clock-back-fails "cronjob runs after the put-back" [fail_apply_cronjob cronjob_runs_after_scale_up] {cronjob: {suspend: false}, pod: 0} 1 "runs after the pod was asked for 1"
	# the CronJob runs after the put-back, and the scale back to 0 lands but reports a failure: the state is chosen from what is read (the CronJob runs, the Deployment at 0), so one clock
	clock-back-fails "scale back lands" [fail_scale_down_lands=2 cronjob_runs_after_scale_up] {cronjob: {suspend: false}, pod: 0} 1 "a scale to 0 was asked for and failed"
	# the CronJob runs after the put-back, and the scale back to 0 is refused: the pod stays at 1 beside the CronJob, and the error says both may poke
	clock-back-fails "both" [fail_apply_cronjob cronjob_runs_after_scale_up fail_scale_down_after_scale_up] {cronjob: {suspend: false}, pod: 1} 2 "both the CronJob and the pod may poke"
	# the Lease is taken right after the put-back's scale-up: the pod is left as it is, and the error says so
	clock-back-fails "lease taken after put-back" [fail_apply_cronjob cronjob_runs_after_scale_up lease_steal_on_scale_up] {cronjob: {suspend: false}, pod: 1} 2 "the pod was left as it is and both may poke"
	# the result of the scale-up cannot be read: the error says a scale to 1 was asked for, not that nothing was put back
	clock-back-fails "unread after the put-back" [fail_apply_cronjob cronjob_reads_fail_after_scale_up] {cronjob: null, pod: 1} 1 "a scale to 1 was asked for and its result was not read"
	# nothing can put the pod back and the pods cannot be read: the error does not claim that no clock runs
	clock-back-fails "failed, pods unread" [fail_scale_down_lands=1 fail_scale_up fail_pods_read=always] {cronjob: null, pod: 0} 0 "the pods could not be read"
	# the Deployment at 0 cannot be deleted: the CronJob runs
	clock-back-fails delete [fail_delete_deployment] {cronjob: {suspend: false}, pod: 0} 1 "could not be deleted"
	# the Lease is lost as the delete is made: no one is told to delete what another release may own
	clock-back-fails "lease lost at delete" [lease_steal_on_delete_deployment] {cronjob: {suspend: false}, pod: 0} 1 "another release may own it now"
}

def test_a_way_back_rides_out_failed_reads_of_the_pods_after_the_scale_down [] {
	print "test a clock's way back that meets two failed reads of its pods after the scale-down still ends with the CronJob alone (PRONTO-1982)..."
	let w = (sandbox)
	with-services $w --cronjob
	seed-clock-deployment $w
	set-flags $w [fail_pods_read=2]
	let r = (clocked-release $w)
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	assert equal (clock-state $w) {cronjob: {suspend: false}, pod: null} "the CronJob alone"
	assert equal (clocks-running $w) 1
	rm -rf $w.dir
}

def test_a_way_back_does_not_wait_for_the_cronjobs_own_finished_pod [] {
	print "test a clock's way back waits for its Deployment's pods only: the finished pod its CronJob's Job keeps (the fake lists it for as long as the CronJob exists) carries the same component label and is not waited for (PRONTO-1982)..."
	let w = (sandbox)
	with-services $w --cronjob
	seed-clock-deployment $w
	seed-cronjob $w --suspend
	let r = (clocked-release $w)
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	assert equal (clock-state $w) {cronjob: {suspend: false}, pod: null}
	assert (calls $w | any {|c| $c =~ "get pods .*component=flagd-clock,!batch.kubernetes.io/job-name" }) "the pods asked for are those no Job made"
	rm -rf $w.dir
}

# The Deployment at 0 and the CronJob running: the state a way back stopped in after its CronJob was applied, or a reverted switch-on, leaves. A step of the next way back that fails
# must not put the pod to 1 beside the CronJob that runs.
def clock-fails-beside-running-cronjob [flags: list<string>] {
	let w = (sandbox)
	with-services $w --cronjob
	seed-clock-deployment $w --replicas 0
	seed-cronjob $w
	set-flags $w $flags
	let r = (clocked-release $w)
	assert ($r.exit_code != 0) $"($flags): the release must fail"
	assert (has $"($r.stdout)($r.stderr)" "cronjob/aprende-flagd-clock runs") $"($flags): the error says the CronJob runs: ($r.stdout)\n($r.stderr)"
	assert equal (clock-state $w) {cronjob: {suspend: false}, pod: 0} $"($flags): the pod stays at 0 beside the CronJob that runs"
	assert equal (clocks-running $w) 1 $"($flags): one clock"
	assert (not (calls $w | any {|c| $c =~ "^scale deployment/aprende-flagd-clock .*--replicas=1" })) $"($flags): the pod is never scaled to 1"
	rm -rf $w.dir
}

def test_a_way_back_whose_scale_down_fails_beside_a_running_cronjob_never_puts_the_pod_back [] {
	print "test a clock whose CronJob runs and whose Deployment is at 0, and whose scale-down fails, keeps one clock: the pod is not scaled to 1 (PRONTO-1982)..."
	clock-fails-beside-running-cronjob [fail_scale_down=always]
}

def test_a_way_back_whose_pod_reads_fail_beside_a_running_cronjob_never_puts_the_pod_back [] {
	print "test a clock whose CronJob runs and whose Deployment is at 0, and whose pod reads fail to the deadline, keeps one clock: the pod is not scaled to 1 (PRONTO-1982)..."
	clock-fails-beside-running-cronjob [fail_pods_read=always]
}

def test_a_clock_cronjob_with_no_deployment_keeps_the_suspend_a_hand_gave_it [] {
	print "test a clock with `deployment` off whose Deployment never existed is applied without a suspend, so a CronJob paused by hand stays paused (PRONTO-1982)..."
	let w = (sandbox)
	with-services $w --cronjob
	seed-cronjob $w --suspend
	let r = (clocked-release $w)
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	assert equal (clock-state $w) {cronjob: {suspend: true}, pod: null} "the CronJob is still paused"
	rm -rf $w.dir
}

# A release, from the state an earlier way back or switch-on left, with the flags that fail: the first release ends as said (exit code and what runs), and a release again ends with the CronJob alone.
def clock-back-reruns [name: string, seed: closure, flags: list<string>, first_exit_ok: bool, first_state: record] {
	let w = (sandbox)
	with-services $w --cronjob
	do $seed $w
	set-flags $w $flags
	let first = (clocked-release $w)
	assert equal ($first.exit_code == 0) $first_exit_ok $"($name): the first release's exit code: ($first.stdout)\n($first.stderr)"
	assert equal (clock-state $w) $first_state $"($name): what runs after the first release"
	assert ((clocks-running $w) <= 1) $"($name): two clocks run after the first release"
	for f in $flags { rm -f ($w.state | path join ($f | split row "=" | first)) }
	let again = (clocked-release $w)
	assert equal $again.exit_code 0 $"($name): the release again: ($again.stdout)\n($again.stderr)"
	assert equal (clock-state $w) {cronjob: {suspend: false}, pod: null} $"($name): the CronJob alone"
	assert equal (clocks-running $w) 1 $"($name): one clock"
	rm -rf $w.dir
}

def test_a_way_back_is_finished_by_a_release_again_from_every_state_it_can_stop_in [] {
	print "test a release again finishes a clock's way back after a failed delete, a failed CronJob apply, a pod that could not come back, a reverted switch-on, and a switch-on killed right after its suspend (PRONTO-1982)..."
	clock-back-reruns delete {|w| seed-clock-deployment $w } [fail_delete_deployment] false {cronjob: {suspend: false}, pod: 0}
	clock-back-reruns "apply fails" {|w| seed-clock-deployment $w } [fail_apply_cronjob] false {cronjob: null, pod: 1}
	clock-back-reruns "no clock" {|w| seed-clock-deployment $w } [fail_scale_down_lands=1 fail_scale_up] false {cronjob: null, pod: 0}
	# a switch-on reverted: its CronJob runs again, the Deployment is at 0
	clock-back-reruns reverted {|w| seed-clock-deployment $w --replicas 0; seed-cronjob $w } [] true {cronjob: {suspend: false}, pod: null}
	# a switch-on killed right after its suspend, then the switch turned off: the CronJob is suspended, the Deployment is at 0 (it was applied at 0)
	clock-back-reruns killed {|w| seed-clock-deployment $w --replicas 0; seed-cronjob $w --suspend } [] true {cronjob: {suspend: false}, pod: null}
}

def test_a_release_that_fails_after_the_way_back_began_leaves_one_clock [] {
	print "test a switch-on killed right after its suspend, the switch turned off, and a release that fails at a rollout: the CronJob runs from step 6 on, so one clock runs (PRONTO-1982)..."
	let w = (sandbox)
	with-services $w --cronjob
	seed-clock-deployment $w --replicas 0
	seed-cronjob $w --suspend
	set-flags $w [rollout_fail=aprende-notifier]
	let r = (clocked-release $w)
	assert ($r.exit_code != 0) "the release must fail at the rollout"
	assert equal (clock-state $w) {cronjob: {suspend: false}, pod: 0} "the CronJob runs and the pod is at 0"
	assert equal (clocks-running $w) 1 "exactly one clock runs"
	rm -rf $w.dir
}

def test_a_clock_deployment_that_never_became_available_does_not_leave_a_suspended_cronjob_beside_it [] {
	print "test a clock's Deployment that asks for 1 but has no available pod, beside a CronJob that works, and a release that fails at a rollout: the CronJob runs and the pod is at 0, so one clock runs (PRONTO-1982)..."
	let w = (sandbox)
	with-services $w --cronjob
	seed-clock-deployment $w
	mkdir ($w.state | path join available)
	"0" | save -f ($w.state | path join available $clock)
	seed-cronjob $w
	set-flags $w [rollout_fail=aprende-notifier]
	let r = (clocked-release $w)
	assert ($r.exit_code != 0) "the release must fail at the rollout"
	assert equal (clock-state $w) {cronjob: {suspend: false}, pod: 0} "the CronJob runs and the pod is at 0"
	rm -rf $w.dir
}

def test_a_retire_entry_that_names_the_clocks_cronjob_is_refused_before_anything_is_written [] {
	print "test a retire entry for the CronJob the release renders (the switch is off) is refused, and nothing of the clock is touched (PRONTO-1982)..."
	let w = (sandbox)
	with-services $w --cronjob
	$"\nNode: retire: [{kind: \"CronJob\", name: \"aprende-flagd-clock\"}]\n" | save --append ($w.app | path join release.cue)
	seed-clock-deployment $w
	let r = (clocked-release $w)
	assert ($r.exit_code != 0) "the release is refused"
	assert (has $"($r.stdout)($r.stderr)" "which this release renders") $"the refusal says why: ($r.stdout)\n($r.stderr)"
	assert equal (clock-state $w) {cronjob: null, pod: 1} "the clock is as it was"
	rm -rf $w.dir
}

# The CronJob goes after step 6 (a hand, a retire of an earlier engine): the Deployment at 0 is NOT deleted, and the pod is put back.
def clock-drop-keeps [name: string, flag: string, want: record, message: string] {
	let w = (sandbox)
	with-services $w --cronjob
	seed-clock-deployment $w
	$"^rollout status deployment/aprende-metrics-export" | save -f ($w.state | path join $flag)
	let r = (clocked-release $w)
	assert ($r.exit_code != 0) $"($name): the release must fail"
	assert (has $"($r.stdout)($r.stderr)" $message) $"($name): ($message): ($r.stdout)\n($r.stderr)"
	assert (not (calls $w | any {|c| $c =~ "^delete deployment.apps aprende-flagd-clock" })) $"($name): the Deployment is not deleted"
	assert equal (clock-state $w) $want $"($name): what runs"
	assert equal (clocks-running $w) 1 $"($name): one clock"
	rm -rf $w.dir
}

def test_a_clock_whose_cronjob_is_gone_or_suspended_at_14b_keeps_its_deployment [] {
	print "test a clock whose CronJob a hand removed or suspended after step 6 keeps its Deployment: it is not deleted, the pod is put back to 1, and the error says so (PRONTO-1982)..."
	clock-drop-keeps gone cronjob_vanishes_before {cronjob: null, pod: 1} "so deployment/aprende-flagd-clock was not deleted"
	clock-drop-keeps suspended cronjob_suspended_before {cronjob: {suspend: true}, pod: 1} "so deployment/aprende-flagd-clock was not deleted"
}

def test_a_clock_whose_cronjob_is_suspended_at_14b_and_runs_after_the_put_back_keeps_one_clock [] {
	print "test a CronJob found suspended at 14b whose pod is then asked for again, and which runs after that: the pod goes back to 0, so one clock runs, and the error says what was read (PRONTO-1982)..."
	let w = (sandbox)
	with-services $w --cronjob
	seed-clock-deployment $w
	"^rollout status deployment/aprende-metrics-export" | save -f ($w.state | path join cronjob_suspended_before)
	set-flags $w [cronjob_runs_after_scale_up]
	let r = (clocked-release $w)
	assert ($r.exit_code != 0) "the release must fail"
	assert (has $"($r.stdout)($r.stderr)" "runs after the pod was asked for 1") $"the error says what was read: ($r.stdout)\n($r.stderr)"
	assert equal (clock-state $w) {cronjob: {suspend: false}, pod: 0} "the CronJob runs and the pod is at 0"
	assert equal (clocks-running $w) 1 "one clock"
	rm -rf $w.dir
}

def test_a_clock_whose_cronjob_cannot_be_read_at_14b_keeps_its_deployment [] {
	print "test a clock whose CronJob cannot be read at 14b keeps its Deployment, and the error says what could not be read (PRONTO-1982)..."
	let w = (sandbox)
	with-services $w --cronjob
	seed-clock-deployment $w
	"^rollout status deployment/aprende-metrics-export" | save -f ($w.state | path join cronjob_reads_fail_before)
	let r = (clocked-release $w)
	assert ($r.exit_code != 0) "the release must fail"
	assert (has $"($r.stdout)($r.stderr)" "could not be read") $"the error says so: ($r.stdout)\n($r.stderr)"
	assert (not (calls $w | any {|c| $c =~ "^delete deployment.apps aprende-flagd-clock" })) "the Deployment is not deleted"
	assert equal (clock-state $w) {cronjob: {suspend: false}, pod: 0} "the CronJob runs and the pod is at 0"
	rm -rf $w.dir
}

def test_a_way_back_drops_the_quiesce_annotation_so_no_unquiesce_brings_the_pod_back [] {
	print "test a clock's Deployment that a quiesce left annotated loses the annotation when the way back takes its pod to 0, so a later --unquiesce has nothing to put back (PRONTO-1982)..."
	let w = (sandbox)
	with-services $w --cronjob
	seed-clock-deployment $w --replicas 0
	mkdir ($w.state | path join quiesced)
	"1" | save -f ($w.state | path join quiesced $clock)
	set-flags $w [rollout_fail=aprende-notifier]
	let r = (clocked-release $w)
	assert ($r.exit_code != 0) "the release must fail at the rollout"
	assert (not ($w.state | path join quiesced $clock | path exists)) "the quiesce annotation is gone"
	assert equal (clock-state $w) {cronjob: {suspend: false}, pod: 0} "one clock: the CronJob"
	rm -rf $w.dir
}

def test_a_retire_entry_that_names_the_clocks_deployment_leaves_the_cronjob_alone [] {
	print "test a retire entry that deletes the clock's Deployment before the way back's last step leaves the CronJob as the one clock (PRONTO-1982)..."
	let w = (sandbox)
	with-services $w --cronjob
	$"\nNode: retire: [{kind: \"Deployment\", name: \"aprende-flagd-clock\"}]\n" | save --append ($w.app | path join release.cue)
	seed-clock-deployment $w
	let r = (clocked-release $w)
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	assert equal (clock-state $w) {cronjob: {suspend: false}, pod: null} "the CronJob alone"
	assert equal (clocks-running $w) 1
	rm -rf $w.dir
}

# A release killed just before each write of the way back, then a release again: never two clocks at a point, none only between the pod's scale-down and the CronJob's apply, and the release again ends with the CronJob alone.
def clock-back-killed [name: string, before: string, running: int] {
	let w = (sandbox)
	with-services $w --cronjob
	seed-clock-deployment $w
	$before | save -f ($w.state | path join kill_before)
	let first = (clocked-release $w)
	assert ($first.exit_code != 0) $"($name): the release was killed"
	assert (not ($w.state | path join kill_before | path exists)) $"($name): the kill happened"
	assert equal (clocks-running $w) $running $"($name): clocks running after the kill: (clock-state $w | to nuon)"
	# the killed release's Lease runs out (it is renewed by nobody), as it does within its duration
	rm -f ($w.state | path join lease pronto-release)
	let again = (clocked-release $w)
	assert equal $again.exit_code 0 $"($name): the release again: ($again.stdout)\n($again.stderr)"
	assert equal (clock-state $w) {cronjob: {suspend: false}, pod: null} $"($name): the CronJob alone"
	rm -rf $w.dir
}

def test_a_way_back_killed_at_each_step_never_runs_two_clocks_and_a_release_again_ends_it [] {
	print "test a release killed before each write of a clock's way back never leaves two clocks, and a release again finishes it (PRONTO-1982)..."
	clock-back-killed "before the annotation" '^patch deployment aprende-flagd-clock' 1
	clock-back-killed "before the scale-down" '^scale deployment/aprende-flagd-clock .*--replicas=0$' 1
	# the gap: the pod is at 0 and the CronJob is not applied yet
	clock-back-killed "before the CronJob" '^apply --server-side.* <- CronJob/aprende-flagd-clock$' 0
	clock-back-killed "before the delete" '^delete deployment.apps aprende-flagd-clock ' 1
}

# The clock turned off in a release that registers a client (PRONTO-1823): the CronJob is applied running in the objects the registration renders again, not only in the ones it checked.
def test_a_clock_turned_off_in_a_release_that_registers_a_client_is_applied_running [] {
	print "test a release that registers an OIDC client and turns a clock back to its CronJob is not refused for the CronJob's suspend, and the CronJob is applied running (PRONTO-1982)..."
	let w = (sandbox-1-28)
	with-services $w --cronjob
	seed-clock-deployment $w
	registering $w
	let r = (in-world $w --runtime (runtime-dir-1-28) -c (script $w (with-node $w "upsert waits.primary 1 | upsert waits.standbys 1" $"release-app $app_info $node $meta $compose $facts [] (pushed-json flagd notifier rclone-s3 imgproxy)")))
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	assert equal (register-lines $w | length) 1 "the client was registered"
	let sent = (open ($w.state | path join all_objects.jsonl) | lines | each {|l| $l | from json } | flatten)
	let cronjobs = ($sent | where {|o| $o.kind == CronJob and $o.metadata.name == $clock })
	assert ($cronjobs | is-not-empty) "the CronJob was applied"
	assert equal ($cronjobs | last | get spec.suspend?) false "running, never suspended"
	assert equal (clock-state $w) {cronjob: {suspend: false}, pod: null} "and the Deployment is gone at the end"
	rm -rf $w.dir
}

# A step of the handover that fails: the release fails and names the clock that is running.
def clock-handover-fails [name: string, flags: list<string>, want: record, message: string] {
	let w = (sandbox)
	with-services $w
	seed-cronjob $w
	# a flag is a marker file the fake kubectl reads, `name` or `name=content`
	for f in $flags { let kv = ($f | split row "="); ($kv | get 1? | default "") | save -f ($w.state | path join ($kv | first)) }
	let r = (clocked-release $w)
	assert ($r.exit_code != 0) $"($name): the release must fail"
	assert (has $"($r.stdout)($r.stderr)" $message) $"($name): ($message): ($r.stdout)\n($r.stderr)"
	assert equal (clock-state $w) $want $"($name): which clock is left running"
	rm -rf $w.dir
}

def test_a_handover_that_fails_leaves_one_clock_running_and_says_which [] {
	print "test a handover that fails at the suspend, the scale, the pod's rollout or the delete leaves exactly one clock running, and the error says which (PRONTO-3841)..."
	# suspend: nothing changed; the CronJob runs, the pod is at 0
	clock-handover-fails suspend [fail_suspend] {cronjob: {suspend: false}, pod: 0} "could not suspend the CronJob"
	# scale: the CronJob was suspended and is resumed, the pod is at 0
	clock-handover-fails scale [fail_scale_up] {cronjob: {suspend: false}, pod: 0} "could not scale the pod to 1"
	# the pod's rollout: the pod goes back to 0 and the CronJob runs again
	clock-handover-fails rollout [rollout_fail=aprende-flagd-clock] {cronjob: {suspend: false}, pod: 0} "could not wait for the pod"
	# delete: the pod runs and the CronJob stays suspended: one clock
	clock-handover-fails delete [fail_delete_cronjob] {cronjob: {suspend: true}, pod: 1} "the pod deployment/aprende-flagd-clock runs, but cronjob/aprende-flagd-clock could not be deleted"
	# the revert's resume fails after the pod went back to 0: no clock runs, and the error says so
	clock-handover-fails revert [fail_scale_up fail_resume] {cronjob: {suspend: true}, pod: 0} "NO CLOCK RUNS"
}

def test_a_second_release_after_an_interrupted_handover_resumes_the_cronjob_then_completes_it [] {
	print "test a release that finds its clock's CronJob suspended (a handover killed half way) resumes it first, holds the pod at 0, and completes the handover at the end (PRONTO-3841)..."
	let w = (sandbox)
	with-services $w
	seed-cronjob $w --suspend
	mkdir ($w.state | path join replicas)
	"0" | save -f ($w.state | path join replicas $clock)
	let r = (clocked-release $w)
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	let log = (calls $w)
	let resumed = (first-call $log '^patch cronjob.batch aprende-flagd-clock .*"suspend":false')
	# the Deployments' apply (the batch that starts with crud; the server dry run before it carries every kind)
	let applied = (first-call $log "^apply .* <- Deployment/aprende-crud,.*Deployment/aprende-flagd-clock")
	let suspended = (first-call $log '^patch cronjob.batch aprende-flagd-clock .*"suspend":true')
	assert ($resumed < $applied and $applied < $suspended) "resumed before the apply, suspended again by the handover at the end"
	assert equal (clock-state $w) {cronjob: null, pod: 1} "the interrupted handover is completed"
	rm -rf $w.dir
}

# The state a handover killed between the scale to 1 and the delete leaves: the pod runs, the CronJob is suspended.
def seed-pod-running-cronjob-suspended [w: record] {
	seed-cronjob $w --suspend
	mkdir ($w.state | path join replicas) ($w.state | path join revision)
	"1" | save -f ($w.state | path join replicas $clock)
	"1" | save -f ($w.state | path join revision $clock)
}

def test_a_release_that_finds_the_pod_running_and_the_cronjob_suspended_finishes_the_handover_and_never_runs_both [] {
	print "test a release that finds the clock's pod running and its CronJob suspended never resumes the CronJob nor holds the pod, and deletes the CronJob at the end (PRONTO-3841)..."
	let w = (sandbox)
	with-services $w
	seed-pod-running-cronjob-suspended $w
	let r = (clocked-release $w)
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	let log = (calls $w)
	assert (not ($log | any {|c| $c =~ '^patch cronjob.batch aprende-flagd-clock .*"suspend":false' })) "the suspended CronJob is never resumed: it never runs beside the pod"
	assert (not ($log | any {|c| $c =~ "^scale deployment/aprende-flagd-clock .*--replicas=0" })) "the running pod is never scaled down: the clock never stops"
	let applied = (open ($w.state | path join all_objects.jsonl) | lines | each {|l| $l | from json } | flatten | where {|o| $o.kind == Deployment and $o.metadata.name == $clock })
	assert equal ($applied | last | get spec.replicas) 1 "the clock's Deployment is applied at 1 replica"
	let others = (last-call $log "^rollout status deployment/aprende-(flagd|notifier|rclone-s3|imgproxy|metrics-export) ")
	let gone = (first-call $log "^delete cronjob.batch aprende-flagd-clock ")
	assert ($others < $gone) "the CronJob is deleted after every rollout and check"
	assert equal (clock-state $w) {cronjob: null, pod: 1} "exactly one clock runs at the end: the pod"
	rm -rf $w.dir
}

def test_a_release_that_finds_the_pod_running_and_the_cronjob_suspended_and_fails_leaves_one_clock_running [] {
	print "test a release that finds the clock's pod running and its CronJob suspended, and whose Deployments' apply fails, leaves the pod running and the CronJob suspended (PRONTO-3841)..."
	let w = (sandbox)
	with-services $w
	seed-pod-running-cronjob-suspended $w
	"" | save -f ($w.state | path join fail_apply_deployments)
	let r = (clocked-release $w)
	assert ($r.exit_code != 0) "the release must fail"
	let log = (calls $w)
	assert (not ($log | any {|c| $c =~ '^patch cronjob.batch aprende-flagd-clock .*"suspend":false' })) "the CronJob is never resumed, before or after the failed apply"
	assert (not ($log | any {|c| $c =~ "^scale deployment/aprende-flagd-clock .*--replicas=0" })) "the pod is never scaled down"
	assert (not ($log | any {|c| $c =~ "^delete cronjob.batch" })) "a failed release deletes no CronJob"
	assert equal (clock-state $w) {cronjob: {suspend: true}, pod: 1} "exactly one clock runs after the failure: the pod"
	rm -rf $w.dir
}

def test_a_suspended_cronjob_with_the_pod_at_0_is_resumed_before_anything_else_is_written [] {
	print "test a suspended CronJob with no pod running is resumed before the database, the hooks and the Jobs, so a release that fails early leaves a clock (PRONTO-3841)..."
	let w = (sandbox)
	with-services $w
	seed-cronjob $w --suspend
	"" | save -f ($w.state | path join job_fail)
	let r = (clocked-release $w)
	assert ($r.exit_code != 0) "the release fails at its Jobs"
	let log = (calls $w)
	let resumed = (first-call $log '^patch cronjob.batch aprende-flagd-clock .*"suspend":false')
	assert ($resumed < (first-call $log "^apply -n aprende -f - <- Job/")) "the CronJob is resumed before the first Job is applied"
	assert equal (clocks-running $w) 1 "exactly one clock runs after the failure: the CronJob"
	assert equal (clock-state $w).cronjob {suspend: false}
	rm -rf $w.dir
}

def test_a_release_the_server_refuses_leaves_a_resumed_clock [] {
	print "test a release that stops at the server's dry run, before the hold would once have run, still leaves the earlier clock running (PRONTO-3841)..."
	let w = (sandbox)
	with-services $w
	seed-cronjob $w --suspend
	"Deployment" | save -f ($w.state | path join reject)
	let r = (clocked-release $w)
	assert ($r.exit_code != 0) "the release is refused"
	let log = (calls $w)
	assert (not ($log | any {|c| $c =~ "^apply .* <- Deployment/aprende-crud," })) "nothing of the release was applied"
	assert equal (clock-state $w).cronjob {suspend: false}
	assert equal (clocks-running $w) 1 "the CronJob, resumed before the dry run, is the clock that runs"
	rm -rf $w.dir
}

def test_a_quiesce_that_answers_busy_after_a_killed_handover_leaves_the_cronjob_resumed [] {
	print "test a release stopped by quiesce.when saying busy, over a handover killed after the suspend, still leaves the CronJob resumed (PRONTO-3841)..."
	let w = (quiesce-world)
	with-services $w
	seed-cronjob $w --suspend
	mkdir ($w.state | path join revision)
	let change = 'upsert quiesce {deployments: ["aprende-crud"], when: ["sh" "-c" "echo busy"], seconds: 90}'
	let r = (in-world $w -c (script $w (with-node $w $change $"release-app $app_info $node $meta $compose $facts [] (pushed-json flagd notifier rclone-s3 imgproxy)")))
	assert ($r.exit_code != 0) "the release stops on busy"
	assert (has $r.stderr "quiesce.when says busy") $r.stderr
	let log = (calls $w)
	assert (not ($log | any {|c| $c =~ "^apply .* <- Deployment/" })) "nothing of the release was applied"
	assert equal (clock-state $w).cronjob {suspend: false}
	assert equal (clocks-running $w) 1 "the CronJob, resumed before quiesce.when was asked, is the clock that runs"
	rm -rf $w.dir
}

def test_a_failed_cronjob_read_names_the_clock_and_says_what_it_changed [] {
	print "test a failed read of the CronJob, before the hold and at the handover, names the clock and says nothing was changed (PRONTO-3841)..."
	# the first read (before the hold) fails: the clock's name and the advice survive the loop, never \"Eval block failed\"
	let w = (sandbox)
	with-services $w
	seed-cronjob $w
	"1" | save -f ($w.state | path join fail_cronjob_read_from)
	let r = (clocked-release $w)
	assert ($r.exit_code != 0) "the release must fail"
	let said = $"($r.stdout)($r.stderr)"
	assert (has $said "the clock flagd: could not read cronjob/aprende-flagd-clock before the release held it") $said
	assert (has $said "may not be running") $said
	assert (not (has $said "Eval block failed")) $said
	rm -rf $w.dir
	# the second read (at the handover) fails: no unescaped text, and it says nothing was changed there
	let v = (sandbox)
	with-services $v
	seed-cronjob $v
	"2" | save -f ($v.state | path join fail_cronjob_read_from)
	let r2 = (clocked-release $v)
	assert ($r2.exit_code != 0) "the release must fail"
	let said2 = $"($r2.stdout)($r2.stderr)"
	assert (has $said2 "the clock flagd: could not read cronjob/aprende-flagd-clock at the handover") $said2
	assert (has $said2 "nothing was changed here") $said2
	assert (not (has $said2 "Command `the`")) $said2
	assert equal (clocks-running $v) 1 "the CronJob, held at the start, is still the clock that runs"
	rm -rf $v.dir
}

def test_a_revert_that_cannot_scale_the_pod_down_leaves_the_cronjob_suspended [] {
	print "test a failed handover whose pod cannot be scaled down is retried, and the CronJob is resumed only when it worked (PRONTO-3841)..."
	# the pod is up and its rollout fails, and no scale-down works: the CronJob stays suspended, one clock (the pod), never two
	let w = (sandbox)
	with-services $w
	seed-cronjob $w
	"aprende-flagd-clock" | save -f ($w.state | path join rollout_fail)
	"always" | save -f ($w.state | path join fail_scale_down)
	let r = (clocked-release $w)
	assert ($r.exit_code != 0) "the release must fail"
	assert (has $"($r.stdout)($r.stderr)" "was NOT resumed") $"($r.stdout)\n($r.stderr)"
	assert (not (calls $w | any {|c| $c =~ '^patch cronjob.batch aprende-flagd-clock .*"suspend":false' })) "the CronJob is never resumed beside a pod that may run"
	assert equal (clock-state $w) {cronjob: {suspend: true}, pod: 1}
	assert equal (clocks-running $w) 1 "one clock, not two"
	rm -rf $w.dir
	# one scale-down fails, the retry works: the pod is at 0 and the CronJob runs again
	let v = (sandbox)
	with-services $v
	seed-cronjob $v
	"aprende-flagd-clock" | save -f ($v.state | path join rollout_fail)
	"1" | save -f ($v.state | path join fail_scale_down)
	let r2 = (clocked-release $v)
	assert ($r2.exit_code != 0) "the release must fail"
	assert (has $"($r2.stdout)($r2.stderr)" "runs again") $"($r2.stdout)\n($r2.stderr)"
	assert equal (clock-state $v) {cronjob: {suspend: false}, pod: 0}
	assert equal (clocks-running $v) 1
	rm -rf $v.dir
}

def test_a_handover_that_lost_the_namespace_lease_writes_and_reverts_nothing [] {
	print "test a handover whose release lost the namespace Lease stops at its next renewal, puts nothing back, and deletes nothing (PRONTO-3841)..."
	# lost right after the pod is scaled up: the next step is refused, and no scale-down or resume follows
	let w = (sandbox)
	with-services $w
	seed-cronjob $w
	"" | save -f ($w.state | path join lease_steal_on_scale_up)
	let r = (clocked-release $w)
	assert ($r.exit_code != 0) "the release must fail"
	assert (has $"($r.stdout)($r.stderr)" "no longer holds the namespace") $"($r.stdout)\n($r.stderr)"
	let log = (calls $w)
	let up = (first-call $log "^scale deployment/aprende-flagd-clock -n aprende --replicas=1$")
	assert (not ($log | enumerate | any {|e| $e.index > $up and $e.item =~ '^(scale deployment/aprende-flagd-clock .*--replicas=0|patch cronjob.batch .*"suspend":false|delete cronjob)' })) "after the Lease is lost nothing is scaled down, resumed or deleted"
	assert equal (clock-state $w) {cronjob: {suspend: true}, pod: 1}
	rm -rf $w.dir
	# lost once the pod's rollout is done: the CronJob is not deleted
	let v = (sandbox)
	with-services $v
	seed-cronjob $v
	"" | save -f ($v.state | path join lease_steal_on_clock_rollout)
	let r2 = (clocked-release $v)
	assert ($r2.exit_code != 0) "the release must fail"
	assert (not (calls $v | any {|c| $c =~ "^delete cronjob" })) "the CronJob is not deleted by a release that lost the Lease"
	assert equal (clock-state $v) {cronjob: {suspend: true}, pod: 1}
	rm -rf $v.dir
}

def test_a_pod_that_never_started_is_scaled_down_before_the_cronjob_is_resumed [] {
	print "test a suspended CronJob beside a Deployment that asks for a pod but has none available is scaled down first, then resumed, then handed over (PRONTO-3841)..."
	let w = (sandbox)
	with-services $w
	seed-cronjob $w --suspend
	mkdir ($w.state | path join replicas) ($w.state | path join revision) ($w.state | path join available)
	"1" | save -f ($w.state | path join replicas $clock)
	"1" | save -f ($w.state | path join revision $clock)
	"0" | save -f ($w.state | path join available $clock)
	let r = (clocked-release $w)
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	let log = (calls $w)
	let down = (first-call $log "^scale deployment/aprende-flagd-clock -n aprende --replicas=0$")
	let resumed = (first-call $log '^patch cronjob.batch aprende-flagd-clock .*"suspend":false')
	assert ($down < $resumed and $resumed < (first-call $log "^apply .* <- Deployment/aprende-crud,")) "scaled down, then resumed, both before the Deployments are applied"
	assert equal (clock-state $w) {cronjob: null, pod: 1}
	rm -rf $w.dir
}

def test_a_cronjob_that_a_retire_deleted_needs_no_suspend [] {
	print "test a clock whose CronJob a retire entry already deleted is handed over by scaling the pod up, with no suspend (PRONTO-3841)..."
	let w = (sandbox)
	with-services $w
	$"\nNode: retire: [{kind: \"CronJob\", name: \"aprende-flagd-clock\"}]\n" | save --append ($w.app | path join release.cue)
	seed-cronjob $w
	let r = (clocked-release $w)
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	let log = (calls $w)
	assert (not ($log | any {|c| $c =~ "^patch cronjob.batch aprende-flagd-clock" })) "no suspend of a CronJob that is gone"
	assert ((first-call $log "^delete cronjob.batch aprende-flagd-clock ") < (first-call $log "^scale deployment/aprende-flagd-clock -n aprende --replicas=1$")) "the retire deleted it, then the pod was scaled up"
	assert equal (clock-state $w) {cronjob: null, pod: 1}
	assert equal (clocks-running $w) 1
	rm -rf $w.dir
}

# The compose project of an app that runs events (meta.events): vector and the lake writer beside the others.
def with-events [w: record] {
	let path = ($w.dir | path join compose.json)
	open $path | update services {|c| $c.services | merge {vector: {}, lake: {}} } | to json | save -f $path
}

def test_events_are_built_rendered_rolled_out_and_waited_for [] {
	print "test a release of an app that runs events builds vector and the lake writer, renders their objects, and waits for vector with its sidecar and the lake writer without one..."
	let w = (sandbox)
	with-events $w
	let built = (in-world $w -c (script $w $"(inputs $w) render build-services $compose false \(render own-images $node\) | to json --raw"))
	assert equal $built.exit_code 0 $built.stderr
	assert equal ($built.stdout | str trim | from json | sort) ([database crud electric auth caddy migrate vector lake] | sort)
	let r = (in-world $w -c (script $w $"(inputs $w) release-app $app_info $node $meta $compose $facts [] (pushed-json vector lake)"))
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	let log = (calls $w)
	let at = {|pat| $log | enumerate | where {|e| $e.item =~ $pat } | get index }
	# the volume is written with the other objects, the Deployments after the Jobs
	for o in [PersistentVolumeClaim/aprende-lake Deployment/aprende-vector Deployment/aprende-lake Service/lake NetworkPolicy/aprende-vector NetworkPolicy/aprende-lake] {
		assert ((do $at $"apply --server-side --force-conflicts --field-manager=pronto-release -f - <-.*($o)" | length) > 0) $"($o) is applied"
	}
	let applied = "^(apply --server-side --force-conflicts --field-manager=pronto-release|create --field-manager=pronto-release) -f - <-"
	assert ((do $at $"($applied).*PersistentVolumeClaim/aprende-lake" | first) < (do $at $"($applied).*Deployment/aprende-lake" | first)) ($log | str join "\n")
	# upstream's own `rollouts`: vector, then the lake writer, after crud's and the rest
	let rolled = (do $at "^rollout status deployment/aprende-(crud|electric|auth|caddy|vector|lake) ")
	assert equal ($rolled | length) 6 ($log | str join "\n")
	let vector = (do $at "^rollout status deployment/aprende-vector " | first)
	let lake = (do $at "^rollout status deployment/aprende-lake " | first)
	assert ($vector < $lake) "vector is waited for before the lake writer"
	assert ((do $at "^rollout status deployment/aprende-caddy " | first) < $vector) "the base deployments are waited for before vector"
	# only vector's pods must carry the sidecar: the lake writer is dialled by vector alone and runs bare
	assert ($log | any {|c| $c | str contains "app.kubernetes.io/component in (crud,electric,auth,caddy,vector)" }) ($log | str join "\n")
	assert (not ($log | any {|c| $c | str contains "caddy,vector,lake" })) "the lake writer is not checked for a sidecar"
	# an app that runs none waits for neither
	let w2 = (sandbox)
	let r2 = (in-world $w2 -c (script $w2 $"(inputs $w2) release-app $app_info $node $meta $compose $facts [] (pushed-json)"))
	assert equal $r2.exit_code 0 $"($r2.stdout)\n($r2.stderr)"
	assert (not (calls $w2 | any {|c| ($c | str contains "aprende-vector") or ($c | str contains "aprende-lake") })) "no events, no vector or lake"
	rm -rf $w.dir $w2.dir
}

def test_a_lake_login_that_is_not_reconciled_stops_the_release_before_the_writers_roll_out [] {
	print "test a release of an app that runs events waits for the lake writer's managed role, and stops before any rollout when it never stands..."
	let w = (sandbox)
	with-events $w
	"" | save -f ($w.state | path join lake_role_missing)
	let r = (in-world $w -c (script $w (with-node $w "upsert waits.primary 1" $"release-app $app_info $node $meta $compose $facts [] (pushed-json vector lake)")))
	assert ($r.exit_code != 0)
	assert (has $r.stderr "has not reconciled its managed roles") $r.stderr
	assert (not (calls $w | any {|c| $c | str contains "rollout status deployment/aprende-vector" })) "vector never rolled out"
	rm -rf $w.dir
}

def test_a_volume_claim_of_another_size_is_refused_before_any_write [] {
	print "test a render that asks a live volume claim for another size is refused with nothing written, and the same size or none is released..."
	let w = (sandbox)
	with-events $w
	mkdir ($w.state | path join pvc)
	"20Gi" | save -f ($w.state | path join pvc aprende-lake)
	let r = (in-world $w -c (script $w $"(inputs $w) release-app $app_info $node $meta $compose $facts [] (pushed-json vector lake)"))
	assert ($r.exit_code != 0)
	assert (has $r.stderr "a volume claim cannot be resized by a release: aprende-lake: the node holds 20Gi, the render asks for 10Gi") $r.stderr
	assert equal (writes $w) []
	# the same size spelled another way is the same size
	"10240Mi" | save -f ($w.state | path join pvc aprende-lake)
	let spelled = (in-world $w -c (script $w $"(inputs $w) release-app $app_info $node $meta $compose $facts [] (pushed-json vector lake)"))
	assert equal $spelled.exit_code 0 $"10240Mi is 10Gi: ($spelled.stdout)\n($spelled.stderr)"
	rm -f ($w.state | path join calls.jsonl)
	"10Gi" | save -f ($w.state | path join pvc aprende-lake)
	let same = (in-world $w -c (script $w $"(inputs $w) release-app $app_info $node $meta $compose $facts [] (pushed-json vector lake)"))
	assert equal $same.exit_code 0 $"the same size is released: ($same.stdout)\n($same.stderr)"
	rm -rf $w.dir
}

def test_a_service_secret_must_be_in_the_sops_file_or_the_namespace [] {
	print "test a Secret a service reads that is in none of the SOPS file, the namespace and the render refuses the release after the render and before any write, and a seed with no file is refused..."
	let w = (sandbox)
	with-services $w
	rm -f ($w.state | path join secrets notify-vapid)
	let r = (in-world $w -c (script $w $"(inputs $w) release-app $app_info $node $meta $compose $facts [] (pushed-json flagd notifier rclone-s3 imgproxy)"))
	assert ($r.exit_code != 0)
	assert (has $r.stderr "Node.services read the Secret notify-vapid, which is neither in the SOPS file nor in aprende nor made by the render") $r.stderr
	assert equal (writes $w) []
	"" | save -f ($w.state | path join secrets notify-vapid)
	let ok = (in-world $w -c (script $w $"(inputs $w) preflight $app_info $node $fwd | ignore"))
	assert equal $ok.exit_code 0 $ok.stderr
	rm -f ($w.app | path join flags flags.json)
	let seed = (in-world $w -c (script $w $"(inputs $w) release-app $app_info $node $meta $compose $facts [] (pushed-json flagd notifier rclone-s3 imgproxy)"))
	assert ($seed.exit_code != 0)
	assert (has $seed.stderr "seeds the ConfigMap aprende-flags from flags/flags.json, which is not in") $seed.stderr
	assert equal (writes $w | where {|c| $c | str contains "Deployment/" } | length) 0 "nothing rolled"
	rm -rf $w.dir
}

def test_a_failed_read_is_never_taken_for_absent [] {
	print "test a failed read of the namespace, the database or a Deployment aborts, and only an absent one is absent..."
	let w = (sandbox)
	# the namespace: absent passes, a failed read refuses before any delete
	let absent = (in-world $w -c (script $w $"(inputs $w) check-ownership aprende $node"))
	assert equal $absent.exit_code 0 $absent.stderr
	"" | save -f ($w.state | path join read_fail_namespace)
	let del = (in-world $w $release_nu --app $w.app --delete --preview rc)
	assert ($del.exit_code != 0)
	assert (has $del.stderr "reading namespace aprende-rc failed, so its owner is unknown") $del.stderr
	assert equal (writes $w) []
	rm -f ($w.state | path join read_fail_namespace)
	# the database: a failed read stops the release before the Deployments
	"" | save -f ($w.state | path join read_fail_cluster)
	let c = (in-world $w -c (script $w $"(inputs $w) release-app $app_info $node $meta $compose $facts [] (pushed-json)"))
	assert ($c.exit_code != 0)
	assert (has $c.stderr "reading the database cluster aprende-db failed") $c.stderr
	assert equal (writes $w) [] "a failed read applies nothing at all, not even the namespace"
	rm -f ($w.state | path join read_fail_cluster)
	# a refused recovery patch is told with the startup error
	rm -f ($w.state | path join calls.jsonl)
	"reg/aprende-database:17@sha256:old" | save -f ($w.state | path join previous_image)
	"" | save -f ($w.state | path join noprimary)
	"" | save -f ($w.state | path join patch_fail)
	let body = (with-node $w "upsert waits.primary 1" $"release-app $app_info $node $meta $compose $facts [] (pushed-json)")
	let p = (in-world $w -c (script $w $body))
	assert ($p.exit_code != 0)
	assert (has $p.stderr "has no ready primary on") $p.stderr
	assert (has $p.stderr "putting back the database image reg/aprende-database:17@sha256:old failed") $p.stderr
	rm -rf $w.dir
}

def test_serving_prints_the_recorded_commit [] {
	print "test --serving prints the recorded commit (empty when none), writes nothing, and a failed read fails..."
	let w = (sandbox)
	let none = (in-world $w $release_nu --app $w.app --serving)
	assert equal $none.exit_code 0 $none.stderr
	assert (has $none.stdout "serving ") $none.stdout
	"abc123def" | save -f ($w.state | path join serving_sha)
	let r = (in-world $w $release_nu --app $w.app --serving)
	assert equal $r.exit_code 0 $r.stderr
	assert (has $r.stdout "serving abc123def") $r.stdout
	assert equal (writes $w) []
	let both = (in-world $w $release_nu --app $w.app --serving --check)
	assert ($both.exit_code != 0) "--serving goes with no other flag"
	"" | save -f ($w.state | path join read_fail_configmap)
	let bad = (in-world $w $release_nu --app $w.app --serving)
	assert ($bad.exit_code != 0) "a failed read fails"
	rm -rf $w.dir
}

def test_access_reports_what_differs_from_the_files_and_writes_nothing [] {
	print "test --access compares the live primary, read in a session that cannot write, with the database the files of the commit it serves build: exit 0 the same, 5 with each line on its side, another status when either side cannot be read or the folder is not that commit; it writes nothing and leaves no scratch folder..."
	let w = (sandbox)
	let work = ($w.dir | path join work)
	mkdir $work ($w.app | path join .bayt)
	let compose = ($w.app | path join .bayt process-compose.yaml)
	{version: "0.5", processes: {database: {entrypoint: [true]}, migrate: {entrypoint: [true]}, auth: {entrypoint: [true]}}} | to yaml | save $compose
	let commit = {|| do { cd $w.app; ^git add -A; ^git -c user.name=t -c user.email=t@example.com -c commit.gpgsign=false commit -qm x; ^git rev-parse HEAD | str trim } }
	let served = ($w.state | path join serving_sha)
	"\nNode: database: logins: {reader: inRoles: [\"app_user\"], keeper: inRoles: [\"reader\"]}\n" | save --append ($w.app | path join release.cue)
	do $commit | save $served
	# mise as process-compose would answer: `stated` goes where the added process writes; without `stated` a migration fails, and the database says it stops
	r#'
#!/bin/sh
d="$(dirname "$0")/.."
f=$(printf '%s\n' "$@" | grep '/access.yaml$')
[ -n "$f" ] || { echo "mise: unexpected $*" >&2; exit 1; }
cp "$f" "$d/access.json"
cp "$(dirname "$f")/access.sql" "$d/access.sql"
printf '%s\n' "$MISE_ENV" "$BAYT_LOCAL_WORK_DIR" "$DATABASE_PG_PORT" "$(dirname "$f")" "$PWD" "$AUTH_HTTP_PORT" "$SAYT_PLATFORM" > "$d/access.env"
[ -f "$d/stated" ] || { printf '[migrate\t] a migration failed\n[database\t] LOG:  shutting down\n'; exit 1; }
cp "$d/stated" "$(dirname "$f")/access.out"
'# | str trim --left | save ($w.dir | path join bin mise)
	^chmod +x ($w.dir | path join bin mise)
	let ask = {|...flags| with-env {RUNNER_TEMP: $work} { in-world $w $release_nu --app $w.app --access ...$flags } }
	let live = ($w.state | path join db_access)
	let stated = ($w.dir | path join stated)
	let only = {|r| $r.stdout | lines | where {|l| $l | str starts-with "  only " } }
	"row security of public.a: on\ntable public.a: app_user may SELECT\n" | save $stated
	"row security of public.a: on\ntable public.a: app_user may SELECT" | save $live
	let same = (do $ask)
	assert equal $same.exit_code 0 $"($same.stdout)\n($same.stderr)"
	assert (has $same.stdout "has the policies and grants its files state") $same.stdout
	# the scratch database: the app's own processes, on the port and in the folder the added process reads
	let overlay = (open ($w.dir | path join access.json) | get processes)
	let added = $overlay.access
	let env_of = (open --raw ($w.dir | path join access.env) | lines)
	assert equal $added.depends_on {migrate: {condition: process_completed_successfully}, auth: {condition: process_healthy}} "the lines are read once migrate is done and auth has made its schema"
	assert equal $overlay.auth.readiness_probe.exec.command $"nc -z 127.0.0.1 ($env_of.5)" "auth is waited for on the port it was given"
	assert ($env_of.5 != $env_of.2) "auth has a port of its own"
	assert equal $env_of.6 host "auth listens on this machine alone"
	assert equal (open --raw ($w.dir | path join access.sql) | lines | take 8) [
		"SELECT 'CREATE ROLE \"reader\"' WHERE to_regrole('\"reader\"') IS NULL \\gexec"
		"SELECT 'CREATE ROLE \"keeper\"' WHERE to_regrole('\"keeper\"') IS NULL \\gexec"
		"ALTER ROLE \"reader\" LOGIN INHERIT NOSUPERUSER NOBYPASSRLS NOCREATEROLE NOCREATEDB NOREPLICATION;"
		"ALTER ROLE \"keeper\" LOGIN INHERIT NOSUPERUSER NOBYPASSRLS NOCREATEROLE NOCREATEDB NOREPLICATION;"
		"SELECT format('REVOKE %I FROM %I', pg_get_userbyid(roleid), 'reader') FROM pg_auth_members WHERE member = to_regrole('\"reader\"') AND pg_get_userbyid(roleid) <> ALL (ARRAY['app_user']::text[]) \\gexec"
		"SELECT format('REVOKE %I FROM %I', pg_get_userbyid(roleid), 'keeper') FROM pg_auth_members WHERE member = to_regrole('\"keeper\"') AND pg_get_userbyid(roleid) <> ALL (ARRAY['reader']::text[]) \\gexec"
		"GRANT \"app_user\" TO \"reader\";"
		"GRANT \"reader\" TO \"keeper\";"
	] "the logins the release states, as the operator makes them"
	assert equal $env_of.0 host "mise's environment with PostgreSQL"
	assert equal $env_of.1 $env_of.3 "the database's work folder is the one removed after"
	assert ($env_of.1 | str starts-with $"($work)/node-access.") $env_of.1
	assert equal ($env_of.4 | path expand) ($w.app | path expand)
	assert equal ($added.entrypoint | get (($added.entrypoint | enumerate | where item == "-p" | first | get index) + 1)) $env_of.2 "the lines are read on the port the database was given"
	let reads = (db-calls $w)
	assert equal ($reads | length) 1
	assert $reads.0.read_only "the live read is a session that cannot write"
	assert equal $reads.0.ns aprende
	assert ($reads.0.cmd | str contains "ON_ERROR_STOP=1") "SQL that fails is not an answer"
	# a grant only live has, and row security the files state and live lost
	"row security of public.a: off\ntable public.a: app_user may SELECT\ntable public.a: everyone may DELETE" | save -f $live
	let differ = (do $ask)
	assert equal $differ.exit_code 5 $"($differ.stdout)\n($differ.stderr)"
	assert (has $differ.stdout "2 only live, 1 only stated") $differ.stdout
	assert equal (do $only $differ) ["  only live:   row security of public.a: off" "  only live:   table public.a: everyone may DELETE" "  only stated: row security of public.a: on"]
	# a line live lost, and nothing more on it
	"row security of public.a: on" | save -f $live
	let lost = (do $ask)
	assert equal $lost.exit_code 5 $"($lost.stdout)\n($lost.stderr)"
	assert equal (do $only $lost) ["  only stated: table public.a: app_user may SELECT"]
	# an empty answer is not a database without access
	"" | save -f $live
	let empty = (do $ask)
	assert ($empty.exit_code not-in [0 5]) $"($empty.exit_code) ($empty.stdout)"
	"" | save ($w.state | path join db_fail)
	let unread = (do $ask)
	assert ($unread.exit_code not-in [0 5]) "a failed live read is an error, not a difference"
	rm ($w.state | path join db_fail) $stated
	"row security of public.a: on" | save -f $live
	let unbuilt = (do $ask)
	assert ($unbuilt.exit_code not-in [0 5]) "a stated database that did not build is an error, not a difference"
	assert (has $unbuilt.stderr "a migration failed") $unbuilt.stderr
	assert (not (has $unbuilt.stderr "shutting down")) "the database's stop is not the failure"
	assert equal (ls $work | where name =~ "node-access") [] "no scratch folder is left"
	# the files must be those of the commit served
	"row security of public.a: on" | save $stated
	"0123456789012345678901234567890123456789" | save -f $served
	let other = (do $ask)
	assert ($other.exit_code not-in [0 5])
	assert (has $other.stderr "check that commit out") $other.stderr
	{version: "0.5", processes: {database: {entrypoint: [true]}}} | to yaml | save -f $compose
	let dirty = (do $ask)
	assert ($dirty.exit_code not-in [0 5])
	assert (has $dirty.stderr "is not a clean commit") $dirty.stderr
	# an app without migrations
	do $commit | save -f $served
	let bare = (do $ask)
	assert equal $bare.exit_code 0 $"($bare.stdout)\n($bare.stderr)"
	assert (has $bare.stderr "the app has no migrate process") $bare.stderr
	assert equal (open ($w.dir | path join access.json) | get processes.access.depends_on) {database: {condition: process_healthy}}
	assert equal (writes $w) []
	for flags in [[--check] [--serving] [--delete --preview rc]] {
		let x = (do $ask ...$flags)
		assert (has $x.stderr "go with no other flag, and one at a time") $x.stderr
	}
	# the error itself ("x <message>"), not the line of source printed with another's
	assert (has (do $ask "--tenant" "t" "--host" "t.example.com").stderr "x --serving, --verified, --prune, --unquiesce and --access are the operator's: not with --tenant")
	rm -rf $w.dir
}

def test_a_configmap_read_fails_on_its_own_switch [] {
	print "test read_fail_cluster fails the database's read and not the pronto-release record's, read_fail_configmap the record's..."
	let w = (sandbox)
	"abc123def" | save -f ($w.state | path join serving_sha)
	"" | save -f ($w.state | path join read_fail_cluster)
	let r = (in-world $w $release_nu --app $w.app --serving)
	assert equal $r.exit_code 0 $r.stderr
	assert (has $r.stdout "serving abc123def") $r.stdout
	rm -f ($w.state | path join read_fail_cluster)
	"" | save -f ($w.state | path join read_fail_configmap)
	let bad = (in-world $w $release_nu --app $w.app --serving)
	assert ($bad.exit_code != 0) "a failed read of the record fails --serving"
	rm -rf $w.dir
}

def test_no_scratch_file_is_made_outside_the_runners_temp_folder [] {
	print "test every mktemp of the release and its tunnel (but the dump command, which runs on the node) names the runner's temp folder, so its cleanup reaps what a killed release left..."
	for f in [release.nu tunnel.nu runtime.nu render.nu push.nu tenant.nu] {
		let bad = (open --raw ($engine_dir | path join $f) | lines | where {|l| ($l =~ 'mktemp') and not ($l | str trim | str starts-with '#') and not ($l =~ 'tmpdir-path \(') and not ($l | str starts-with 'export const db_dump_client') })
		assert equal $bad [] $"($f) makes a scratch file in the system's temp folder"
	}
}

def test_a_namespace_the_release_did_not_label_is_not_its_to_touch [] {
	print "test an existing namespace without the release's label is refused (and never deleted), --adopt takes it for a release..."
	let w = (sandbox)
	mkdir ($w.state | path join namespaces)
	"{}" | save -f ($w.state | path join namespaces aprende-rc)
	"{}" | save -f ($w.state | path join namespaces aprende)
	let del = (in-world $w $release_nu --app $w.app --delete --preview rc)
	assert ($del.exit_code != 0)
	assert (has $del.stderr "namespace aprende-rc exists but is not labelled pronto.dev/release=aprende and pronto.dev/preview=rc") $del.stderr
	assert equal (writes $w) []
	let refused = (in-world $w -c (script $w $"(inputs $w) check-ownership aprende $node"))
	assert ($refused.exit_code != 0)
	assert (has $refused.stderr "--adopt takes it")
	let adopted = (in-world $w -c (script $w $"(inputs $w) check-ownership aprende $node --adopt"))
	assert equal $adopted.exit_code 0 $adopted.stderr
	let adopted_delete = (in-world $w -c (script $w $"(inputs $w) check-ownership aprende \($node | upsert preview rc\) --adopt --delete"))
	assert ($adopted_delete.exit_code != 0) "--adopt never takes a namespace to delete it"
	# labelled, and the preview's name right: passes
	{"pronto.dev/release": "aprende", "pronto.dev/preview": "rc"} | to json | save -f ($w.state | path join namespaces aprende-rc)
	let ok = (in-world $w $release_nu --app $w.app --delete --preview rc)
	assert equal $ok.exit_code 0 $"($ok.stdout)($ok.stderr)"
	assert equal (writes $w) ["delete namespace aprende-rc --ignore-not-found --wait=true"]
	rm -rf $w.dir
}

def test_rollback_goes_through_every_deployment [] {
	print "test a Deployment that cannot be put back does not stop the others, and every failure is told..."
	let w = (sandbox)
	for n in [crud electric auth caddy] { "3" | save -f ($w.state | path join revision $"aprende-($n)") }
	"aprende-crud" | save -f ($w.state | path join undo_fail)
	"aprende-electric" | save -f ($w.state | path join rollout_fail)
	let r = (in-world $w -c (script $w $"(inputs $w) release-app $app_info $node $meta $compose $facts [] (pushed-json)"))
	assert ($r.exit_code != 0)
	let undone = (calls $w | where {|c| $c | str starts-with "rollout undo" })
	assert equal ($undone | length) 4 "every Deployment was tried"
	assert (has $r.stderr "rolled back aprende-electric, aprende-auth, aprende-caddy") $r.stderr
	assert (has $r.stderr "could not roll back aprende-crud: error: no rollout history found") $r.stderr
	rm -rf $w.dir
}

def test_preflight_refuses_a_builder_or_a_registry_that_is_not_there [] {
	print "test a builder or a registry that is down, silent, or builds for another platform refuses before anything is built..."
	let cases = [
		{file: "buildkit_down", dir: state, says: "the node's builder is not running: deployment buildkitd in pronto-buildkit has no available replica"}
		{file: "registry_down", dir: state, says: "the node's registry is not running: deployment registry in pronto-registry has no available replica"}
		{file: "registry_dead", dir: dir, says: "the node's registry does not answer through the tunnel on 127.0.0.1:3/v2/"}
		{file: "platform_arm", dir: dir, says: "the node's buildkitd builds for linux/arm64, not linux/amd64"}
	]
	for c in $cases {
		let w = (sandbox)
		"" | save -f ($w | get $c.dir | path join $c.file)
		let r = (in-world $w -c (script $w $"(inputs $w) preflight $app_info $node $fwd --check"))
		assert ($r.exit_code != 0) $c.file
		assert (has $r.stderr $c.says) $"($c.file): ($r.stderr)"
		assert equal (writes $w) []
		assert (not ((docker-calls $w) | any {|l| $l | str starts-with "buildx bake" })) "nothing was built"
		rm -rf $w.dir
	}
}

def test_prune_runs_only_the_maintenance [] {
	print "test --prune records the maintenance outcome and releases nothing, and goes with no other flag..."
	let w = (sandbox)
	let bad = (in-world $w $release_nu --app $w.app --prune --check)
	assert ($bad.exit_code != 0)
	let r = (in-world $w $release_nu --app $w.app --prune)
	assert ($r.exit_code != 0) "no registry answers behind the forward: the maintenance fails, and says so"
	assert (has $r.stderr "the registry maintenance failed") $r.stderr
	assert (not ((writes $w) | any {|x| $x | str contains "Deployment/" })) "nothing was released"
	assert ((calls $w) | any {|c| $c | str starts-with "patch configmap pronto-release" }) "the outcome is recorded"
	rm -rf $w.dir
}

def test_a_failed_lease_renewal_is_a_warning_and_the_record_starts_unknown [] {
	print "test a lease renewal that fails before the push stops the release and after it is a warning, and the record starts with maintenance unknown..."
	let w = (sandbox)
	"" | save -f ($w.state | path join lease_patch_fail)
	# before the push nothing is live: a renewal that fails stops the release, and nothing is built or applied
	let r = (in-world $w $release_nu --app $w.app)
	assert ($r.exit_code != 0) "a lease that cannot be renewed before the push stops the release"
	assert (has $r.stderr "kubectl patch lease") $"($r.stdout)($r.stderr)"
	assert (not ((calls $w) | any {|c| $c | str contains "Deployment/" })) "nothing was applied"
	assert (not ((docker-calls $w) | any {|c| $c | str starts-with "buildx bake" })) "and nothing was built"
	# after the release is applied it is a warning: the fifth renewal fails, and the release is live all the same
	rm -rf $w.dir
	let w = (sandbox)
	"5" | save -f ($w.state | path join lease_patch_fail_from)
	let late = (in-world $w $release_nu --app $w.app)
	assert (released $late) $"($late.stdout)($late.stderr)"
	assert (has $late.stderr "warning: the registry lease") $late.stderr
	assert (has $late.stdout "[SUCCESS] Released aprende") $late.stdout
	# a record written by a release says nothing of the maintenance until the prune has been recorded
	rm -rf $w.dir
	let v = (sandbox)
	let rec = (in-world $v -c (script $v $"(inputs $v) release-app $app_info $node $meta $compose $facts [] (pushed-json)"))
	assert equal $rec.exit_code 0 $"($rec.stdout)($rec.stderr)"
	let data = (open --raw ($v.state | path join cm pronto-release) | from json | get data)
	assert equal $data.pruned "" "pruned starts empty"
	assert equal $data.prune_error "" "and so does prune_error"
	let s = (in-world $v $release_nu --app $v.app --serving)
	assert (has $s.stdout "maintenance unknown") $s.stdout
	rm -rf $v.dir
}

def test_a_scan_that_fails_aborts_the_collection_and_a_deferred_one_is_pending [] {
	print "test a failed upload scan aborts the collection, and a deferred collection is recorded pending, not pruned..."
	let w = (sandbox)
	let use = $"use ($engine_dir | path join registry.nu); let build = {registry: {host: '127.0.0.1:5000', namespace: 'pronto-registry', deployment: 'registry', collect: 'on'}};"
	"" | save -f ($w.state | path join find_fail)
	let r = (in-world $w -c $"($use) registry collect $build ''")
	assert ($r.exit_code != 0) "a scan that fails stops the collection"
	assert (not ((calls $w) | any {|c| $c | str contains "garbage-collect" })) "and collects nothing"
	assert (not (($w.state | path join lease registry-gc-lock) | path exists)) "its lock is released all the same"
	rm -f ($w.state | path join find_fail)
	# a deferred collection: the record says pending, and --serving says so
	let body = $"use ($engine_dir | path join release.nu) [record-prune]; record-prune {namespace: aprende} null 'releases are in flight'"
	let p = (in-world $w -c $body)
	assert equal $p.exit_code 0 $p.stderr
	let patch = (calls $w | where {|c| $c | str starts-with "patch configmap pronto-release" } | first)
	assert (has $patch '"pruned":"pending"') $patch
	assert (has $patch "collection deferred: releases are in flight") $patch
	let s = (in-world $w $release_nu --app $w.app --serving)
	assert (has $s.stdout "maintenance pending") $s.stdout
	rm -rf $w.dir
}

def test_a_file_name_with_a_newline_is_one_name [] {
	print "test a file name with a newline in it is staged as one file..."
	let w = (sandbox)
	"x" | save -f ($w.app | path join "two\nlines.txt")
	let r = (in-world $w $release_nu --app $w.app --check --build)
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	assert ((open --raw ($w.dir | path join bake_tree)) | str contains "two") "it is in the build context"
	rm -rf $w.dir
}

def seed-record [w: record, data: record] {
	mkdir ($w.state | path join cm)
	{metadata: {name: "pronto-release", labels: {}, annotations: {}, resourceVersion: "50"}, data: $data} | to json | save -f ($w.state | path join cm pronto-release)
}

def test_verification_is_invalidated_before_a_release_changes_what_serves [] {
	print "test a release empties the verified record before its first write, tolerates no record, and --verified is compare-and-set..."
	let w = (sandbox)
	seed-record $w {sha: "oldsha", verified: "oldsha", pruned: "true", prune_error: ""}
	let r = (in-world $w -c (script $w $"(inputs $w) release-app $app_info $node $meta $compose $facts [] (pushed-json)"))
	assert equal $r.exit_code 0 $"($r.stdout)($r.stderr)"
	let log = (calls $w)
	let at = {|pat| $log | enumerate | where {|e| $e.item =~ $pat } | get index }
	let first_change = ($log | enumerate | where {|e| ($e.item | str starts-with "apply ") and not ($e.item | str contains "--dry-run") and not ($e.item | str contains "Namespace/") } | get index | first)
	assert ((do $at "^patch configmap pronto-release" | first) < $first_change) "the record is invalidated before the first write that changes what serves (after the server's dry run)"
	assert ((do $at "^patch configmap pronto-release" | first) > (do $at "--dry-run=server" | first)) "and after the server accepted the render"
	# a first release has no record: NotFound is not a failure
	rm -f ($w.state | path join cm pronto-release)
	"" | save -f ($w.state | path join strict_cm)
	let first = (in-world $w -c (script $w $"(inputs $w) release-app $app_info $node $meta $compose $facts [] (pushed-json)"))
	assert equal $first.exit_code 0 $"($first.stdout)($first.stderr)"
	rm -f ($w.state | path join strict_cm)
	# --verified writes only against the version it read
	seed-record $w {sha: "abc", verified: "", pruned: "true", prune_error: ""}
	"" | save -f ($w.state | path join cm_race)
	let lost = (in-world $w $release_nu --app $w.app --verified abc)
	assert ($lost.exit_code != 0) "a record that changed since it was read is a conflict"
	assert (has $lost.stderr "Conflict") $lost.stderr
	rm -f ($w.state | path join cm_race)
	# a record rewritten once meanwhile (the maintenance's outcome, say) is read again and marked
	"" | save -f ($w.state | path join cm_race_once)
	let again = (in-world $w $release_nu --app $w.app --verified abc)
	assert equal $again.exit_code 0 $"($again.stdout)($again.stderr)"
	assert (has $again.stderr "trying again") $again.stderr
	let won = (in-world $w $release_nu --app $w.app --verified abc)
	assert equal $won.exit_code 0 $"($won.stdout)($won.stderr)"
	rm -rf $w.dir
}

def test_a_failed_provider_export_stops_the_release [] {
	print "test an app whose auth providers do not export stops the release instead of releasing without them..."
	let w = (sandbox)
	rm -f ($w.app | path join code.cue)
	let r = (in-world $w -c (script $w $"(inputs $w) release-app $app_info $node $meta $compose $facts [] (pushed-json)"))
	assert ($r.exit_code != 0)
	assert (has $r.stderr "auth providers of") $r.stderr
	rm -rf $w.dir
}

def test_a_deferred_prune_exits_four [] {
	print "test --prune that is deferred (a release's lease is held) records pending and exits 4, not a failure..."
	let w = (sandbox)
	seed-lease $w registry-lease-studio-x registry-lease-studio-x 5 --labelled
	seed-record $w {sha: "abc", verified: "abc", pruned: "false", prune_error: "x"}
	# a registry that answers, so the prune reaches the lease check rather than failing on the network
	let r = (with-registry $w 200 {|port| in-world $w $release_nu --app $w.app --prune })
	assert equal $r.exit_code 4 $"($r.stdout)\n($r.stderr)"
	assert (has $r.stderr "deferred, not done") $r.stderr
	let patch = (calls $w | where {|c| ($c | str starts-with "patch configmap pronto-release") and ($c | str contains "pruned") } | last)
	assert (has $patch '"pruned":"pending"') $patch
	rm -rf $w.dir
}

def test_a_release_with_the_engines_own_setting_holds_the_registry_clean_up [] {
	print "test a release's registry maintenance under the engine's own setting (held for every app) collects nothing, records pending with the reason and exits 4 on --prune..."
	let w = (sandbox --held)
	seed-record $w {sha: "abc", verified: "abc", pruned: "", prune_error: ""}
	let r = (with-registry $w 200 {|port| in-world $w $release_nu --app $w.app --prune })
	assert equal $r.exit_code 4 $"($r.stdout)\n($r.stderr)"
	assert (has $r.stdout "clean-up is held") $r.stdout
	assert (has $r.stderr "deferred, not done") $r.stderr
	let patch = (calls $w | where {|c| ($c | str starts-with "patch configmap pronto-release") and ($c | str contains "pruned") } | last)
	assert (has $patch '"pruned":"pending"') $patch
	assert (has $patch "the clean-up is held") $patch
	assert (not ((calls $w) | any {|c| ($c | str contains "garbage-collect") or ($c | str contains "rollout restart") })) "nothing was collected or restarted"
	rm -rf $w.dir
}

def test_the_door_must_not_answer_the_dapr_api [] {
	print "test a release fails when the door answers the Dapr sidecar's metadata, passes on the doorguard's 404 (its body, or an older door's empty one) and fails on PostgREST's, on a curl failure, a timeout or a 502..."
	let w = (sandbox)
	let ok = (in-world $w -c (script $w $"(inputs $w) release-app $app_info $node $meta $compose $facts [] (pushed-json)"))
	assert equal $ok.exit_code 0 $"($ok.stdout)($ok.stderr)"
	# the door's own Dapr configuration is applied before the Deployment that names it, or its sidecar starts on a missing one
	let log = (calls $w)
	let guard_at = ($log | enumerate | where {|e| ($e.item =~ "^apply .*Configuration/aprende-caddy-invoke-only") and not ($e.item | str contains "--dry-run") } | get index)
	let caddy_at = ($log | enumerate | where {|e| ($e.item =~ "^apply .*Deployment/aprende-caddy") and not ($e.item | str contains "--dry-run") } | get index)
	assert (($guard_at | length) > 0 and ($caddy_at | length) > 0) $"both are applied: ($log | str join '; ')"
	assert (($guard_at | first) < ($caddy_at | first)) "the guard Configuration comes before the caddy Deployment"
	# the probes dial the node's ingress through a port-forward to the Gateway's Envoy Service, plain HTTP, the public Host
	assert ($w.dir | path join door_curl.log | path exists) "release-app skipped the door probes"
	let door_log = ($w.dir | path join door_curl.log | open --raw | lines)
	assert (($door_log | length) == 15) $"fifteen probes, the three upper-case spellings among them: ($door_log | length)"
	assert ($door_log | all {|l| ($l | str contains "http://127.0.0.1:") and ($l | str contains "-H Host: ")}) ($door_log | str join "\n")
	assert (not ($door_log | any {|l| $l | str contains "https://" })) "no probe uses https or DNS"
	assert (calls $w | any {|c| $c | str starts-with "get service -n envoy-gateway-system -l gateway.envoyproxy.io/owning-gateway-name=aprende-gateway,gateway.envoyproxy.io/owning-gateway-namespace=aprende" }) "the Service is found by the Gateway's owning labels"
	assert (open --raw ($w.state | path join portforward.args) | str contains "port-forward -n envoy-gateway-system service/envoy-aprende-gateway") "the forward goes to that Service"
	assert (not ($w.state | path join portforward.pid | path exists)) "the port-forward is killed: no pid file is left"
	# a curl failure, a timeout and a 502 each fail the release, naming the probe, and the forward is killed all the same
	for fail in [host_unreachable probe_timeout probe_502] {
		"" | save -f ($w.dir | path join $fail)
		let r = (in-world $w -c (script $w $"(inputs $w) release-app $app_info $node $meta $compose $facts [] (pushed-json)"))
		assert ($r.exit_code != 0) $"($fail) fails the release"
		assert (has $r.stderr "so the door cannot be certified") $"($fail): ($r.stderr)"
		assert (not ($w.state | path join portforward.pid | path exists)) $"($fail): the port-forward is killed"
		rm -f ($w.dir | path join $fail)
	}
	# on the node the Gateways of every app are merged into one Service of the GatewayClass: the door check falls back to it
	"" | save -f ($w.state | path join shared_gateway)
	rm -f ($w.state | path join calls.jsonl)
	let shared = (in-world $w -c (script $w $"(inputs $w) release-app $app_info $node $meta $compose $facts [] (pushed-json)"))
	assert equal $shared.exit_code 0 $"($shared.stdout)($shared.stderr)"
	assert (open --raw ($w.state | path join portforward.args) | str contains "port-forward -n envoy-gateway-system service/pronto-gateway") "the forward goes to the GatewayClass's shared Service"
	assert (calls $w | any {|c| $c | str starts-with "get service -n envoy-gateway-system -l gateway.envoyproxy.io/owning-gatewayclass=eg" }) "found by the GatewayClass label"
	rm -f ($w.state | path join shared_gateway)
	# PRONTO-1462: every guarded probe (/crud's included) wants the doorguard's 404: its `doorguard` body (the default fake) or, from a door
	# whose doorguard pin is older, an empty one; PostgREST's PGRST125 (no guard answered) fails
	for old in [false true] {
		if $old { "" | save -f ($w.dir | path join guard_old) }
		rm -f ($w.state | path join calls.jsonl)
		let guarded = (in-world $w -c (script $w $"(inputs $w) release-app $app_info $node $meta $compose $facts [] (pushed-json)"))
		assert equal $guarded.exit_code 0 $"the doorguard's own 404 passes the guarded probes \(old body: ($old)\): ($guarded.stdout)($guarded.stderr)"
		rm -f ($w.dir | path join guard_old)
	}
	"" | save -f ($w.dir | path join guard_postgrest)
	let unguarded = (in-world $w -c (script $w $"(inputs $w) release-app $app_info $node $meta $compose $facts [] (pushed-json)"))
	assert ($unguarded.exit_code != 0) "PostgREST's 404 where the guard's belongs fails the release"
	assert (has $unguarded.stderr "that is not the doorguard's 404") $unguarded.stderr
	rm -f ($w.dir | path join guard_postgrest)
	# a body that is not PostgREST's either, on the prefixes /crud does not cover: each probe checks the body, not only /crud's
	"" | save -f ($w.dir | path join guard_other_404)
	let other = (in-world $w -c (script $w $"(inputs $w) release-app $app_info $node $meta $compose $facts [] (pushed-json)"))
	assert ($other.exit_code != 0) "a 404 with another body on /img, /blobs and /electric fails the release"
	assert (has $other.stderr "that is not the doorguard's 404") $other.stderr
	assert (($other.stderr | str contains "/img/") or ($other.stderr | str contains "/blobs/") or ($other.stderr | str contains "/electric/")) $other.stderr
	rm -f ($w.dir | path join guard_other_404)
	for prefix in [crud img blobs electric] {
		assert (($w.dir | path join door_curl.log | open --raw | lines | where {|l| $l | str contains $"/($prefix)/v1.0/metadata" } | length) >= 1) $"the /($prefix) probe is asked"
	}
	# a forward that cannot start, or a Gateway with no data-plane Service, fails too
	for fail in [port_forward_fail no_gateway_service] {
		"" | save -f ($w.state | path join $fail)
		let r = (in-world $w -c (script $w $"(inputs $w) release-app $app_info $node $meta $compose $facts [] (pushed-json)"))
		assert ($r.exit_code != 0) $"($fail) fails the release"
		rm -f ($w.state | path join $fail)
		assert (not ($w.state | path join portforward.pid | path exists)) $"($fail): no pid file is left"
	}
	# a preview with no public host of its own is skipped: nothing is looked up, nothing forwarded
	rm -f ($w.state | path join calls.jsonl)
	let skipped = (in-world $w -c (script $w $"(inputs $w) check-door \($node | upsert preview 'nohost' | upsert hosts {production: 'x.example.com'}\) 'app-gateway'"))
	assert equal $skipped.exit_code 0 $"($skipped.stdout)($skipped.stderr)"
	assert (not ((calls $w) | any {|c| ($c | str starts-with "port-forward") or ($c | str starts-with "get service") })) "a preview without a host asks for nothing"
	"" | save -f ($w.dir | path join metadata_open)
	rm -f ($w.state | path join calls.jsonl)
	let open = (in-world $w -c (script $w $"(inputs $w) release-app $app_info $node $meta $compose $facts [] (pushed-json)"))
	assert ($open.exit_code != 0) "the sidecar's metadata fails the release"
	assert (has $open.stderr "the door reaches the Dapr API") $open.stderr
	assert ((calls $w) | any {|c| $c | str starts-with "rollout undo" }) "and the Deployments of this run are rolled back"
	assert (has $ok.stdout "the door's Dapr API is closed") $ok.stdout
	# the probes also send the paths that would reach a service or the sidecar through the prefix, two of them as is
	assert (($w.dir | path join path_as_is.log | open --raw | lines | length) >= 2) "the `..` probes are sent with --path-as-is"
	# PRONTO-1307: a Dapr API path under /img or /blobs is the door's own 404; a 5xx from Dapr, or any proxied answer, fails
	assert (($w.dir | path join door_curl.log | open --raw | lines | where {|l| $l | str contains "/img/v1.0-alpha1/metadata" } | length) >= 1) "the -alpha1 probes are asked"
	assert (($w.dir | path join door_curl.log | open --raw | lines | where {|l| $l | str contains "/blobs/v1.0-alpha1/metadata" } | length) >= 1) "the blobs -alpha1 probe is asked"
	# PRONTO-916: the upper-case spellings are asked too, and must be the door's own 404
	for upper in ["/CRUD/v1.0/metadata" "/Img/v1.0-alpha1/metadata" "/BLOBS/v1.0/metadata"] {
		assert (($w.dir | path join door_curl.log | open --raw | lines | where {|l| $l | str contains $upper } | length) >= 1) $"the ($upper) probe is asked"
	}
	rm -f ($w.dir | path join metadata_open)
	for case in [[file text]; [img_500 "answered 500"] [blobs_alpha_proxied "not the door's own 404"]] {
		rm -f ($w.state | path join calls.jsonl)
		"" | save -f ($w.dir | path join $case.file)
		let r = (in-world $w -c (script $w $"(inputs $w) release-app $app_info $node $meta $compose $facts [] (pushed-json)"))
		assert ($r.exit_code != 0) $"($case.file) fails the release"
		assert (has $r.stderr $case.text) $"($case.file): ($r.stderr)"
		assert ((calls $w) | any {|c| $c | str starts-with "rollout undo" }) $"($case.file): no rollback"
		rm -f ($w.dir | path join $case.file)
	}
	rm -rf $w.dir
	# blobs_alpha_proxied covers the guard refusal through release-app; metadata_open covers the four Dapr leaks.
	let dapr = "the door reaches the Dapr API"
	for leak in [
		[file path reason];
		[upper_img_proxied "/Img/v1.0-alpha1/metadata" "not the door's own 404"]
		[invoke_by_path "/crud/v1.0/invoke/caddy/method/health" $dapr]
		[dotdot_open "/crud/x/../v1.0/invoke/caddy/method/health" $dapr]
		[img_open "/img/v1.0/metadata" $dapr]
		[upper_open "/CRUD/v1.0/metadata" $dapr]
	] {
		let w = (sandbox)
		"" | save -f ($w.dir | path join $leak.file)
		let r = (in-world $w -c (script $w $"(inputs $w) check-door $node aprende-gateway"))
		assert ($r.exit_code != 0) $"($leak.file) fails the door check"
		assert (has $r.stderr $leak.reason) $"($leak.file): ($r.stderr)"
		assert (has $r.stderr $leak.path) $r.stderr
		assert equal (writes $w) [] $leak.file
		assert (not ($w.state | path join portforward.pid | path exists)) $"($leak.file): the port-forward is killed"
		rm -rf $w.dir
	}
}

def test_a_lease_that_stays_does_not_turn_a_live_release_into_a_failure [] {
	print "test a lease that cannot be deleted after a successful release is status 3, recorded; after a failed one both are told..."
	let w = (sandbox)
	"" | save -f ($w.state | path join lease_delete_fail)
	let r = (in-world $w $release_nu --app $w.app)
	assert equal $r.exit_code 3 $"a live release is not a plain failure: ($r.stdout)\n($r.stderr)"
	assert (has $r.stdout "[SUCCESS] Released aprende") $r.stdout
	assert (has $r.stderr "was not released") $r.stderr
	let patch = (calls $w | where {|c| ($c | str starts-with "patch configmap pronto-release") and ($c | str contains "not released") })
	assert ($patch | is-not-empty) "recorded in prune_error"
	# a release that failed, and a lease that stayed: both messages
	rm -rf $w.dir
	let v = (sandbox)
	"" | save -f ($v.state | path join lease_delete_fail)
	"" | save -f ($v.state | path join job_fail)
	let f = (in-world $v $release_nu --app $v.app)
	assert equal $f.exit_code 1 $"($f.stdout)\n($f.stderr)"
	assert (has $f.stderr "did not complete") $f.stderr
	assert (has $f.stderr "was not released either") $f.stderr
	rm -rf $v.dir
}

def test_a_renewal_that_fails_after_the_push_applies_nothing [] {
	print "test the renewal after the push failing, retried, stops the release with nothing applied..."
	let w = (sandbox)
	"4" | save -f ($w.state | path join lease_patch_fail_from)
	let r = (in-world $w $release_nu --app $w.app)
	assert ($r.exit_code != 0) "the release stops"
	assert (has $r.stderr "kubectl patch lease") $r.stderr
	assert (has $r.stderr "trying again") $"it was retried: ($r.stderr)"
	assert equal ((calls $w) | where {|c| $c | str starts-with "patch lease" } | length) 6 "the renewals before the release, before the batch and as the bake ends, then three attempts of the one after the push"
	assert ((docker-calls $w) | any {|c| $c | str starts-with "buildx bake" }) "the images were pushed"
	assert (not ((calls $w) | any {|c| $c | str contains "Deployment/" })) "and nothing was applied"
	# a NotFound is not retried: the lease is gone
	rm -rf $w.dir
	let v = (sandbox)
	"4" | save -f ($v.state | path join lease_patch_notfound_from)
	let nf = (in-world $v $release_nu --app $v.app)
	assert ($nf.exit_code != 0) "the release stops"
	assert (has $nf.stderr "NotFound") $nf.stderr
	assert (not (has $nf.stderr "trying again")) $"no retry after NotFound: ($nf.stderr)"
	assert equal ((calls $v) | where {|c| $c | str starts-with "patch lease" } | length) 4 "one patch per renewal, no retry"
	assert (not ((calls $v) | any {|c| $c | str contains "Deployment/" })) "and nothing was applied"
	rm -rf $v.dir
	# one blip of the second renewal: retried, and the release goes through
	let o = (sandbox)
	"4" | save -f ($o.state | path join lease_patch_fail_once)
	let ok = (in-world $o $release_nu --app $o.app)
	assert (released $ok) $"($ok.stdout)\n($ok.stderr)"
	assert (has $ok.stdout "[SUCCESS] Released aprende") $ok.stdout
	assert (has $ok.stderr "trying again") $ok.stderr
	rm -rf $o.dir
}

def git-commit-all [dir: string] {
	do { cd $dir; ^git add -A; ^git -c user.name=t -c user.email=t@t commit -q -m x } | complete | ignore
}

def test_the_record_is_the_commit_built_and_serving_agrees [] {
	print "test a dirty tree records no commit, a clean one records HEAD and --serving prints it, and --verified marks it..."
	let w = (sandbox)
	git-commit-all $w.app
	let head = (do { cd $w.app; ^git rev-parse HEAD } | str trim)
	# dirty: a file under the app that HEAD does not hold
	"x" | save -f ($w.app | path join dirty.txt)
	let dirty = (in-world $w -c (script $w $"(inputs $w) release-app $app_info $node $meta $compose $facts [] (pushed-json)"))
	assert ($dirty.exit_code == 0) $dirty.stderr
	let none = (in-world $w $release_nu --app $w.app --serving)
	assert (has $none.stdout "serving  verified  maintenance unknown") $none.stdout
	# clean
	rm -f ($w.app | path join dirty.txt)
	rm -f ($w.state | path join calls.jsonl)
	let clean = (in-world $w $release_nu --app $w.app)
	assert (released $clean) $"($clean.stdout)($clean.stderr)"
	let s = (in-world $w $release_nu --app $w.app --serving)
	assert (has $s.stdout $"serving ($head) verified  maintenance failed") $s.stdout
	# the app's cd marks the public checks passed for it
	let wrong = (in-world $w $release_nu --app $w.app --verified deadbeef)
	assert ($wrong.exit_code != 0) "a commit the node does not serve is not marked verified"
	assert (has $wrong.stderr "the node now serves") $wrong.stderr
	let v = (in-world $w $release_nu --app $w.app --verified $head)
	assert equal $v.exit_code 0 $v.stderr
	let after = (in-world $w $release_nu --app $w.app --serving)
	assert (has $after.stdout $"serving ($head) verified ($head) maintenance failed") $after.stdout
	# nothing recorded: nothing to verify
	rm -f ($w.state | path join cm pronto-release)
	let nothing = (in-world $w $release_nu --app $w.app --verified $head)
	assert ($nothing.exit_code != 0) "no record, no verification"
	rm -rf $w.dir
}

def test_serving_leaves_no_kubeconfig [] {
	print "test --serving and --verified remove the kubeconfig they made..."
	let w = (sandbox)
	let tmp = ($w.dir | path join tmp)
	mkdir $tmp
	with-env {TMPDIR: $tmp} {
		let r = (in-world $w $release_nu --app $w.app --serving)
		assert equal $r.exit_code 0 $r.stderr
		let v = (in-world $w $release_nu --app $w.app --verified abc)
		assert ($v.exit_code != 0)
	}
	assert equal (ls $tmp | where name =~ "kubeconfig" | length) 0 "no kubeconfig is left behind"
	rm -rf $w.dir
}

def test_a_template_accepted_before_its_revision_moves_is_rolled_back [] {
	print "test a Deployment whose template was accepted but whose revision has not moved yet is still rolled back, to its recorded revision..."
	let w = (sandbox)
	for n in [crud electric auth caddy] { "3" | save -f ($w.state | path join revision $"aprende-($n)") }
	"aprende-crud" | save -f ($w.state | path join revision_lag)
	"aprende-electric" | save -f ($w.state | path join rollout_fail)
	let r = (in-world $w -c (script $w $"(inputs $w) release-app $app_info $node $meta $compose $facts [] (pushed-json)"))
	assert ($r.exit_code != 0)
	let undone = (calls $w | where {|c| $c | str starts-with "rollout undo" })
	assert ("rollout undo deployment/aprende-crud -n aprende --to-revision=3" in $undone) $"the lagging Deployment is undone: ($undone | str join '; ')"
	rm -rf $w.dir
}

def test_the_prune_outcome_is_recorded_in_the_release_configmap [] {
	print "test a prune that fails is recorded as prune_error and ends the command with status 3, one that works as pruned..."
	let w = (sandbox)
	let r = (in-world $w $release_nu --app $w.app)
	assert (released $r)
	let patch = (calls $w | where {|c| ($c | str starts-with "patch configmap pronto-release -n aprende --type merge") and ($c | str contains "pruned") })
	assert equal ($patch | length) 1
	assert (has $patch.0 '"pruned":"false"') $patch.0
	assert (has $patch.0 '"prune_error":"') $patch.0
	assert (not (has $patch.0 '"prune_error":""')) "the error is told"
	assert ((calls $w | enumerate | where {|e| $e.item =~ "ConfigMap/pronto-release" } | get index | first) < (calls $w | enumerate | where {|e| $e.item =~ "^patch configmap pronto-release.*pruned" } | get index | first)) "after the release's record"
	# a prune that worked
	rm -f ($w.state | path join calls.jsonl)
	let ok = (in-world $w -c $"use ($engine_dir | path join release.nu) [record-prune]; record-prune {namespace: aprende} null")
	assert equal $ok.exit_code 0 $ok.stderr
	let p = (calls $w | first)
	assert (has $p '"pruned":"true"') $p
	assert (has $p '"prune_error":""') $p
	rm -rf $w.dir
}

def test_the_prunes_bookkeeping_never_fails_a_live_release [] {
	print "test a failure of the prune's bookkeeping (outcome, lock, lease, API) ends a live release with status 3, a failure of its own record still fails it, a hung tunnel is reopened once (tests/prune_bookkeeping.cue)..."
	let r = (test-data pruneBookkeeping)
	assert equal $r.exit_code 0 $r.stderr
	mut failed = []
	for c in ($r.stdout | from json | transpose name spec) {
		let w = (sandbox)
		for s in ($c.spec.switches | items {|k, v| {k: $k, v: $v} }) { $s.v | save -f ($w.state | path join $s.k) }
		let run = (in-world $w $release_nu --app $w.app ...(if $c.spec.check { [--check --build] } else { [] }))
		let failure = (try {
			let out = $"($run.stdout)\n($run.stderr)"
			let why = $"($c.name) \(($c.spec.why)\): exit ($run.exit_code)\n($out)"
			assert equal $run.exit_code $c.spec.exit $why
			for t in $c.spec.says { assert (has $out $t) $"($c.name): the output says ($t)\n($out)" }
			for t in $c.spec.silent { assert (not (has $out $t)) $"($c.name): the output does not say ($t)\n($out)" }
			assert equal (open --raw ($w.dir | path join ssh.log) | lines | length) $c.spec.sshStarts $"($c.name): ssh processes started"
			let record = ($w.state | path join cm pronto-release)
			let data = if ($record | path exists) { open --raw $record | from json | get -o data | default {} } else { {} }
			# the release's own record carries `at` (record-release); a patch of the outcome alone does not
			assert equal (($data | get -o at | default "") | is-not-empty) $c.spec.recordWritten $"($c.name): the release's own record"
			let outcome = ($data | get -o pruned | default "")
			assert equal $outcome $c.spec.outcome $"($c.name): the prune's outcome in the record"
			assert equal ((calls $w) | any {|k| $k | str contains "<- Lease/registry-gc-lock" }) $c.spec.pruneRan $"($c.name): the prune ran"
			assert equal (not ($w.state | path join lease registry-gc-lock | path exists)) $c.spec.lockGone $"($c.name): the collector's lock is gone"
			# the kubeconfig each call used: the outcome's write ran with another than the release's own after a reopen
			let used = (open --raw ($w.state | path join calls.jsonl) | lines | each {|l| $l | from json })
			let own = ($used | where {|k| ($k.args | str join " ") =~ "get lease registry-gc-lock" } | get -o 0.as | default "")
			let last = ($used | where {|k| ($k.args | str join " ") =~ "patch configmap pronto-release.*pruned" } | get -o 0.as | default $own)
			assert equal ($last != $own) $c.spec.newKubeconfig $"($c.name): the bookkeeping's kubeconfig is a new one"
			null
		} catch {|e| $e.msg })
		if $failure != null { $failed = ($failed | append $"($c.name): ($failure | lines | first)") }
		rm -rf $w.dir
	}
	assert equal $failed [] $"cases that failed: ($failed | str join '; ')"
}

# The generator-backed ExternalSecrets and Passwords the render of the fixture holds, as the calls of a release named them.
def generated-in [w: record]: nothing -> list<string> {
	open --raw ($w.state | path join calls.jsonl) | lines | each {|l| $l | from json }
		| where {|c| ($c.args | first) == "create" and not ($c.args | any {|a| $a | str starts-with "--dry-run" }) }
		| each {|c| $c.objects | where kind in [ExternalSecret Password] | each {|o| $"($o.kind)/($o.name)" } } | flatten
}

# Every call that sends an object to the server as an apply (a dry run too), with the objects it named.
def applied-names [w: record]: nothing -> list<string> {
	open --raw ($w.state | path join calls.jsonl) | lines | each {|l| $l | from json }
		| where {|c| ($c.args | first) == "apply" } | each {|c| $c.objects | each {|o| $"($o.kind)/($o.name)" } } | flatten
}

def test_generator_objects_are_created_once_and_never_applied [] {
	print "test a generator-backed ExternalSecret and its Password are created when the node lacks them, as pronto-release, and never applied..."
	let w = (sandbox)
	let r = (in-world $w -c (script $w $"(inputs $w) release-app $app_info $node $meta $compose $facts [] (pushed-json)"))
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	let made = (generated-in $w)
	assert ($made | any {|n| $n | str starts-with "ExternalSecret/" }) $"no ExternalSecret was created: ($made)"
	assert ($made | any {|n| $n | str starts-with "Password/" }) $"no Password was created: ($made)"
	# Passwords before the ExternalSecrets that draw them
	assert (($made | enumerate | where item =~ '^Password/' | get index | last) < ($made | enumerate | where item =~ '^ExternalSecret/' | get index | first)) "a Password is created before the ExternalSecret that draws it"
	assert ((calls $w) | any {|c| $c | str starts-with "create --field-manager=pronto-release -f -" }) "the create is not as pronto-release"
	assert equal (applied-names $w | where {|n| $n in $made }) [] "a created object was also applied"
	rm -rf $w.dir
}

def test_a_held_generator_object_is_in_no_apply_or_dry_run_and_its_drift_is_said [] {
	print "test an existing generator-backed ExternalSecret and Password are in no apply, no dry run and no create of a release or a check, and a drifted one is reported..."
	let w = (sandbox)
	let first = (in-world $w -c (script $w $"(inputs $w) release-app $app_info $node $meta $compose $facts [] (pushed-json)"))
	assert equal $first.exit_code 0 $"($first.stdout)\n($first.stderr)"
	let held = (generated-in $w)
	assert ($held | is-not-empty) "the first release created none"
	# the second release, and a check, over a node that holds them
	rm -f ($w.state | path join calls.jsonl)
	let again = (in-world $w -c (script $w $"(inputs $w) release-app $app_info $node $meta $compose $facts [] (pushed-json)"))
	assert equal $again.exit_code 0 $"($again.stdout)\n($again.stderr)"
	assert equal (generated-in $w) [] "a held object was created again"
	assert equal (applied-names $w | where {|n| $n in $held }) [] $"a held object was sent to an apply or a dry run: ($held)"
	for h in $held { assert ($again.stdout | str contains $"($h) exists: created once, not applied") $"($h) is not reported as held\n($again.stdout)" }
	let check = (in-world $w $release_nu --app $w.app --check)
	assert equal $check.exit_code 0 $"($check.stdout)\n($check.stderr)"
	assert equal (generated-in $w) [] "a check created a held object"
	assert equal (applied-names $w | where {|n| $n in $held }) [] "a check dry-run applied a held object"
	# a drifted one: the node's spec says something the render does not
	let es = ($held | where {|n| $n starts-with "ExternalSecret/" } | first | str replace "ExternalSecret/" "")
	let f = ($w.state | path join live externalsecret $es)
	open --raw $f | from json | upsert spec.refreshInterval "1h0m0s" | upsert spec.target.name "drifted-by-hand" | to json | save -f $f
	rm -f ($w.state | path join calls.jsonl)
	let drift = (in-world $w -c (script $w $"(inputs $w) release-app $app_info $node $meta $compose $facts [] (pushed-json)"))
	assert equal $drift.exit_code 0 $"($drift.stdout)\n($drift.stderr)"
	assert ($drift.stdout | str contains $"ExternalSecret/($es) exists and the render differs in spec: created once, not applied") $"drift is not reported\n($drift.stdout)"
	assert equal (applied-names $w | where {|n| $n in $held }) [] "a drifted object was applied"
	assert equal (generated-in $w) [] "a drifted object was created again"
	assert equal (open --raw $f | from json | get spec.target.name) "drifted-by-hand" "the node's object was changed"
	rm -rf $w.dir
}

# The Deployments a release sent (the last of each: the server dry run asks them before they are stamped), with the Dapr Configuration each names and the stamp it carries.
def dapr-stamps [w: record]: nothing -> list {
	open --raw ($w.state | path join all_objects.jsonl) | lines | each {|l| $l | from json } | flatten | where kind == Deployment
		| each {|d| {name: $d.metadata.name, config: ($d | get -o spec.template.metadata.annotations."dapr.io/config"), stamp: ($d | get -o spec.template.metadata.annotations."pronto.dev/dapr-config")} }
		| reverse | uniq-by name | reverse
}

def test_the_release_stamps_the_dapr_configuration_its_deployments_name [] {
	print "test a Deployment that names a Dapr Configuration is applied with the Configuration's live uid and generation on its pod template, and one that names none is left alone..."
	let w = (sandbox)
	let r = (in-world $w -c (script $w $"(inputs $w) release-app $app_info $node $meta $compose $facts [] (pushed-json)"))
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	let sent = (dapr-stamps $w)
	let named = ($sent | where config != null)
	assert ($named | is-not-empty) $"no Deployment names a Dapr Configuration: ($sent | to nuon)"
	# the node's answer after step 6 applied the Configuration (its first apply moves the generation to 2): a read made before that applies would say 1
	assert ($named | all {|d| $d.stamp == $"uid-($d.config)/2" }) $"the stamp is what the node answers once the Configuration is applied: ($named | to nuon)"
	assert ($sent | where config == null | all {|d| $d.stamp == null }) "a Deployment that names no Configuration was stamped"
	assert ((calls $w) | any {|c| $c =~ '^get configurations.dapr.io .* -n aprende .*--request-timeout=20s' }) "the Configuration was read live, with a request timeout"
	# a Deployment that names none is returned as it is, with no read of the node
	let bare = {kind: "Deployment", metadata: {name: "d"}, spec: {template: {metadata: {annotations: {keep: "me"}}, spec: {containers: [{name: "c"}]}}}}
	assert equal (stamp-dapr-config [$bare] "ns") [$bare] "a Deployment that names no Configuration was changed"
	# the read is after step 6's apply of the Configuration and before the Deployments' apply
	let log = (calls $w | enumerate)
	let read_at = ($log | where {|e| $e.item =~ '^get configurations.dapr.io' } | get index | first)
	let applied_at = ($log | where {|e| $e.item =~ '^apply --server-side.* <- .*Deployment/' } | get index | last)
	assert ($read_at < $applied_at) "the Configuration was read after the Deployments were applied"
	rm -rf $w.dir
}

def test_a_repaired_dapr_configuration_changes_the_template_and_an_unchanged_one_does_not [] {
	print "test a release that finds the Configuration at a higher generation (or a new uid) applies a different template, and the same answer the same one..."
	let w = (sandbox)
	let run = {|| in-world $w -c (script $w $"(inputs $w) release-app $app_info $node $meta $compose $facts [] (pushed-json)") }
	let one = (do $run)
	assert equal $one.exit_code 0 $"($one.stdout)\n($one.stderr)"
	let first = (dapr-stamps $w | where config != null)
	rm -f ($w.state | path join all_objects.jsonl)
	let same = (do $run)
	assert equal $same.exit_code 0 $"($same.stdout)\n($same.stderr)"
	assert equal (dapr-stamps $w | where config != null) $first "an unchanged Configuration changed the template"
	mkdir ($w.state | path join dapr_config)
	for n in ($first | get config | uniq) { "uid-new/7" | save -f ($w.state | path join dapr_config $n) }
	rm -f ($w.state | path join all_objects.jsonl)
	let moved = (do $run)
	assert equal $moved.exit_code 0 $"($moved.stdout)\n($moved.stderr)"
	let after = (dapr-stamps $w | where config != null)
	assert ($after | all {|d| $d.stamp == "uid-new/7" }) $"the new uid and generation: ($after | to nuon)"
	assert (($after | get stamp) != ($first | get stamp)) "the template did not change"
	rm -rf $w.dir
}

def test_a_dapr_configuration_a_deployment_names_that_is_missing_fails_before_the_apply [] {
	print "test a Dapr Configuration a Deployment names that the node does not have fails the release before the Deployments are applied, naming it..."
	let w = (sandbox)
	let probe = (in-world $w -c (script $w $"(inputs $w) release-app $app_info $node $meta $compose $facts [] (pushed-json)"))
	assert equal $probe.exit_code 0 $"($probe.stdout)\n($probe.stderr)"
	let name = (dapr-stamps $w | where config != null | first | get config)
	let w2 = (sandbox)
	mkdir ($w2.state | path join dapr_config_missing)
	"" | save -f ($w2.state | path join dapr_config_missing $name)
	let r = (in-world $w2 -c (script $w2 $"(inputs $w2) release-app $app_info $node $meta $compose $facts [] (pushed-json)"))
	assert ($r.exit_code != 0) "the release went through"
	assert (($r.stderr + $r.stdout) | str contains $"the Dapr Configuration ($name) that a Deployment names") $"($r.stdout)\n($r.stderr)"
	assert (not ((writes $w2) | any {|c| $c =~ '<- .*Deployment/' })) "a Deployment was applied"
	rm -rf $w.dir $w2.dir
}

def dapr-reads [w: record, name: string]: nothing -> int {
	calls $w | where {|c| $c =~ $"^get configurations.dapr.io ($name) " } | length
}

def test_a_dapr_configuration_read_is_tried_three_times_on_a_transient_failure_and_once_otherwise [] {
	print "test the read of a Dapr Configuration is tried up to three times when the API fails as a dropped connection does, and once on NotFound or Forbidden..."
	let run = {|w| in-world $w -c (script $w $"(inputs $w) release-app $app_info $node $meta $compose $facts [] (pushed-json)") }
	let w = (sandbox)
	let probe = (do $run $w)
	assert equal $probe.exit_code 0 $"($probe.stdout)\n($probe.stderr)"
	let name = (dapr-stamps $w | where config != null | first | get config)
	assert equal (dapr-reads $w $name) 1 "one read when the API answers"
	rm -rf $w.dir
	# two dropped connections, then an answer: the release goes through on the third read
	let flaky = (sandbox)
	mkdir ($flaky.state | path join dapr_config_flaky)
	"2" | save -f ($flaky.state | path join dapr_config_flaky $name)
	let ok = (do $run $flaky)
	assert equal $ok.exit_code 0 $"($ok.stdout)\n($ok.stderr)"
	assert equal (dapr-reads $flaky $name) 3 "two failures and the third read answers"
	rm -rf $flaky.dir
	# a connection that never comes back: three reads, then the release fails saying what the API said, before any Deployment is applied
	let down = (sandbox)
	mkdir ($down.state | path join dapr_config_flaky)
	"always" | save -f ($down.state | path join dapr_config_flaky $name)
	let bad = (do $run $down)
	assert ($bad.exit_code != 0) "the release went through"
	assert equal (dapr-reads $down $name) 3 "three attempts, no more"
	assert (($bad.stderr + $bad.stdout) | str contains "TLS handshake timeout") $"($bad.stdout)\n($bad.stderr)"
	assert (not ((writes $down) | any {|c| $c =~ '<- .*Deployment/' })) "a Deployment was applied"
	rm -rf $down.dir
	# Forbidden and NotFound are answers, not hiccups: one read each
	for kind in [dapr_config_forbidden dapr_config_missing] {
		let w2 = (sandbox)
		mkdir ($w2.state | path join $kind)
		"" | save -f ($w2.state | path join $kind $name)
		let r = (do $run $w2)
		assert ($r.exit_code != 0) $"the release went through with ($kind)"
		assert equal (dapr-reads $w2 $name) 1 $"($kind): one read, no retry"
		rm -rf $w2.dir
	}
}

def test_the_release_stamps_the_secrets_its_deployments_read_after_the_externalsecrets_are_ready [] {
	print "test a release waits for the ExternalSecrets to be Ready, then stamps pronto.dev/secrets on the Deployments it applies..."
	let w = (sandbox)
	let r = (in-world $w -c (script $w $"(inputs $w) release-app $app_info $node $meta $compose $facts [] (pushed-json)"))
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	let log = (calls $w)
	let waited = ($log | enumerate | where {|e| $e.item =~ '^wait --for=condition=Ready externalsecret.external-secrets.io/|^wait externalsecret.external-secrets.io/.*--for=condition=Ready' } | get index)
	assert ($waited | is-not-empty) $"no wait for an ExternalSecret: ($log | where {|c| $c starts-with 'wait' })"
	let rolled = ($log | enumerate | where {|e| $e.item =~ '^apply --server-side.* <- .*Deployment/' } | get index | last)
	assert (($waited | last) < $rolled) "the Deployments were applied before the ExternalSecrets were Ready"
	let sent = (open --raw ($w.state | path join all_objects.jsonl) | lines | each {|l| $l | from json } | flatten | where kind == Deployment)
	assert ($sent | any {|d| ($d | get -o spec.template.metadata.annotations."pronto.dev/secrets") != null }) "no Deployment carries pronto.dev/secrets"
	rm -rf $w.dir
}

def test_adopt_applies_server_side_and_forced [] {
	print "test every apply is server-side, forced, as pronto-release, with or without --adopt (which only takes a namespace)..."
	let w = (sandbox)
	mkdir ($w.state | path join namespaces)
	"{}" | save -f ($w.state | path join namespaces aprende)
	let r = (in-world $w -c (script $w $"(inputs $w) release-app $app_info $node $meta $compose $facts [] (pushed-json) --adopt"))
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	# a Job is run, not adopted (the runtime's own apply), and the release's record is the engine's own ConfigMap
	let applies = (writes $w | where {|c| ($c | str starts-with "apply ") and not ($c | str contains "<- Job/") and not ($c | str contains "ConfigMap/pronto-release") })
	assert ($applies | is-not-empty)
	for a in $applies {
		assert ($a | str starts-with "apply --server-side --force-conflicts --field-manager=pronto-release -f -") $"an apply without the server-side flags: ($a)"
	}
	# the namespace first, then the objects, then the Deployments: three applies
	assert equal ($applies | length) 3 ($applies | str join "\n")
	# the server's dry run is asked the same kind of apply
	assert ((calls $w) | any {|c| $c | str starts-with "apply --dry-run=server --server-side --force-conflicts --field-manager=pronto-release -f -" })
	assert (not ((calls $w) | any {|c| $c | str starts-with "apply --dry-run=server -f -" }))
	# --check: nothing is written, the dry run is the same
	let w2 = (sandbox)
	let c = (in-world $w2 $release_nu --app $w2.app --check)
	assert equal $c.exit_code 0 $"($c.stdout)\n($c.stderr)"
	assert equal (writes $w2) []
	assert ((calls $w2) | any {|l| $l | str starts-with "apply --dry-run=server --server-side --force-conflicts --field-manager=pronto-release" })
	# a release without --adopt, on a namespace of its own, applies the same way
	let w3 = (sandbox)
	let n = (in-world $w3 -c (script $w3 $"(inputs $w3) release-app $app_info $node $meta $compose $facts [] (pushed-json)"))
	assert equal $n.exit_code 0 $"($n.stdout)\n($n.stderr)"
	let plain = (writes $w3 | where {|c| ($c | str starts-with "apply ") and not ($c | str contains "<- Job/") and not ($c | str contains "ConfigMap/pronto-release") })
	assert ($plain | is-not-empty)
	for a in $plain {
		assert ($a | str starts-with "apply --server-side --force-conflicts --field-manager=pronto-release -f -") $"a release without --adopt applied client-side: ($a)"
	}
	assert (not ((calls $w3) | any {|c| $c | str starts-with "apply -f -" }))
	rm -rf $w.dir
	rm -rf $w2.dir
	rm -rf $w3.dir
}

def test_schema_from_is_refused_where_it_cannot_be_read [] {
	print "test --schema-from is refused without --preview, with --delete, for the preview's own namespace, a missing or preview namespace, a missing Cluster, a database that already has tables, and a failed dump copies nothing..."
	let w = (sandbox)
	mkdir ($w.state | path join namespaces)
	"{}" | save -f ($w.state | path join namespaces aprende)
	let no_preview = (in-world $w $release_nu --app $w.app --schema-from aprende)
	assert ($no_preview.exit_code != 0)
	assert (has $no_preview.stderr "needs --preview") $no_preview.stderr
	let with_delete = (in-world $w $release_nu --app $w.app --preview rc --delete --schema-from aprende)
	assert ($with_delete.exit_code != 0)
	assert (has $with_delete.stderr "not --delete") $with_delete.stderr
	assert equal (writes $w) []
	let check = {|from| in-world $w -c (script $w $"(inputs $w --preview rc) check-schema-source aprende $node ($from)") }
	let own = (do $check aprende-rc)
	assert ($own.exit_code != 0)
	assert (has $own.stderr "the preview's own namespace") $own.stderr
	let missing = (do $check nowhere)
	assert ($missing.exit_code != 0)
	assert (has $missing.stderr "does not exist") $missing.stderr
	{"pronto.dev/release": "aprende", "pronto.dev/preview": "other"} | to json | save -f ($w.state | path join namespaces aprende-other)
	let other = (do $check aprende-other)
	assert ($other.exit_code != 0)
	assert (has $other.stderr "a preview's namespace") $other.stderr
	mkdir ($w.state | path join no_cluster)
	"" | save -f ($w.state | path join no_cluster aprende)
	let nocluster = (do $check aprende)
	assert ($nocluster.exit_code != 0)
	assert (has $nocluster.stderr "no database cluster aprende-db") $nocluster.stderr
	rm -f ($w.state | path join no_cluster aprende)
	let fine = (do $check aprende)
	assert equal $fine.exit_code 0 $fine.stderr
	# a preview whose database has tables the release did not copy: refused, nothing written to it
	mkdir ($w.state | path join db_tables)
	"3" | save -f ($w.state | path join db_tables aprende-rc)
	let tables = (in-world $w -c (script $w $"(inputs $w --preview rc) copy-schema aprende aprende aprende-rc"))
	assert ($tables.exit_code != 0)
	assert (has $tables.stderr "already has 3 tables") $tables.stderr
	assert (not (db-calls $w | any {|c| $c.stdin | str starts-with "BEGIN;" }))
	# a copy that committed, marking the database, and whose annotate failed: recorded again, not copied again, not refused
	mkdir ($w.state | path join db_marked)
	"aprende" | save -f ($w.state | path join db_marked aprende-rc)
	let marked = (in-world $w -c (script $w $"(inputs $w --preview rc) copy-schema aprende aprende aprende-rc"))
	assert equal $marked.exit_code 0 $"($marked.stdout)\n($marked.stderr)"
	assert (not (db-calls $w | any {|c| $c.stdin | str starts-with "BEGIN;" }))
	assert ((writes $w) | any {|c| $c == "annotate cluster.postgresql.cnpg.io/aprende-db -n aprende-rc --overwrite pronto.dev/schema-from=aprende" })
	rm -f ($w.state | path join schema_from aprende-rc)
	rm -f ($w.state | path join calls.jsonl)
	# live migrations that moved while the schema was read: nothing is copied
	"0" | save -f ($w.state | path join db_tables aprende-rc)
	"3 def" | save -f ($w.state | path join pgroll_mark_after)
	let moved = (in-world $w -c (script $w $"(inputs $w --preview rc) copy-schema aprende aprende aprende-rc"))
	assert ($moved.exit_code != 0)
	assert (has $moved.stderr "changed while its schema was being read") $moved.stderr
	assert (not (db-calls $w | any {|c| $c.stdin | str starts-with "BEGIN;" }))
	rm -f ($w.state | path join pgroll_mark_after)
	rm -f ($w.state | path join pgroll_mark_seen)
	# a dump that fails copies nothing and records nothing
	"0" | save -f ($w.state | path join db_tables aprende-rc)
	"" | save -f ($w.state | path join db_fail)
	let failed = (in-world $w -c (script $w $"(inputs $w --preview rc) copy-schema aprende aprende aprende-rc"))
	assert ($failed.exit_code != 0)
	assert (not (db-calls $w | any {|c| $c.stdin | str starts-with "BEGIN;" }))
	assert (not ((calls $w) | any {|c| $c | str contains "pronto.dev/schema-from" }))
	rm -rf $w.dir
}

def test_every_module_the_engine_uses_is_one_the_host_writes [] {
	print "test every module the engine's files use is a file host.cue writes..."
	let host = (open --raw (release-input host.cue))
	let files = (glob $"($engine_dir)/**/*.nu" | where {|f| not ($f | str ends-with "_test.nu") and not ($f | str contains "/tests/") and not ($f | str contains "/fixtures/") })
	assert (($files | length) > 5) "found the engine's files"
	let used = (used-modules $files)
	assert ("cluster.nu" in $used) "the scan saw release.nu's use of cluster.nu"
	let missing = ($used | where {|m| not ($host | str contains $"\"node/($m)\":") })
	assert equal $missing [] $"modules used but not written by host.cue: ($missing)"
}

def test_a_secret_nobody_provides_is_refused_before_anything_is_built [] {
	print "test a Secret a service reads that the SOPS file, the namespace and the render all lack is refused at the start: no image is built or pushed, no registry lease is taken..."
	let w = (sandbox)
	with-services $w
	rm -f ($w.state | path join secrets notify-vapid)
	let r = (in-world $w $release_nu --app $w.app)
	assert ($r.exit_code != 0)
	assert (has $r.stderr "Node.services read the Secret notify-vapid, which is neither in the SOPS file nor in aprende nor made by the render") $r.stderr
	assert (not ($w.dir | path join docker.log | path exists) or not (open --raw ($w.dir | path join docker.log) | str contains "buildx bake")) "no image was built"
	assert (not ($w.dir | path join crane.log | path exists)) "nothing was pushed"
	assert (not ((calls $w) | any {|c| $c | str contains "registry-lease-" })) "no registry lease was taken"
	assert equal (writes $w) []
	rm -rf $w.dir
}
