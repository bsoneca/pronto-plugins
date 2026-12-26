source ../../release_test.nu
source ../helpers/flow.nu
source ../helpers/database.nu
source ../helpers/namespace.nu

# Only the rendered parameters seed the live Cluster. A full --check would also
# open a tunnel and dry-run the whole app before each independent release.
def database-world [--instances: int = 1, --image-only]: nothing -> record {
	let w = (sandbox)
	if $instances > 1 { $"\nNode: database: instances: ($instances)\n" | save --append ($w.app | path join release.cue) }
	let r = (in-world $w -c (script $w $"(inputs $w) render objects $app_info.cue_path \(render release-data $app_info.dir $compose $facts (pushed-json) ''\) '' | where kind == Cluster | first | get spec.postgresql.parameters | to json --raw"))
	assert equal $r.exit_code 0 $r.stderr
	let params = ($r.stdout | from json)
	let live = if $image_only { $params } else { $params | upsert max_wal_senders "1" }
	$live | to json --raw | save -f ($w.state | path join cluster_params)
	"reg/aprende-database:17@sha256:old" | save -f ($w.state | path join previous_image)
	$w
}

# Per pod counts (unreadable, pending, stale) that the fake spends one a read, after the Cluster's first real apply.
def seed-pod [w: record, what: string, pod: string, n: int] {
	mkdir ($w.state | path join $what)
	$"($n)" | save -f ($w.state | path join $what $pod)
}

# A configuration step that never settles: the release fails at its deadline naming `says`, with only the live-image apply made.
def assert-never-settles [w: record, says: string] {
	let r = (release-of $w --waits 1)
	assert ($r.exit_code != 0) $"($says): the release passed"
	assert (has $r.stderr "did not settle on its new parameters within 2 s") $r.stderr
	assert (has $r.stderr $says) $r.stderr
	assert (has $r.stderr "The new parameters are applied and stay; the database image was not changed") $r.stderr
	assert equal (cluster-applies $w | where not dry | get image) ["reg/aprende-database:17@sha256:old"] $says
}

def test_a_database_changing_only_its_image_gets_one_apply [] {
	print "test a database whose parameters are unchanged gets its new image in one apply, with no wait between..."
	let w = (database-world --image-only)
	let r = (release-of $w)
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	let real = (cluster-applies $w | where not dry)
	assert equal ($real | length) 1 ($real | to nuon)
	assert ($real.0.image != "reg/aprende-database:17@sha256:old")
	assert equal (status-reads $w) 0 "no configuration wait"
	rm -rf $w.dir
}

def test_a_database_change_over_a_stuck_cluster_is_refused_before_any_write [] {
	print "test a release that changes the database image over a Cluster stuck before it is applied is refused with nothing written and no namespace Lease taken..."
	let w = (database-world --image-only)
	"Cluster cannot proceed to reconciliation due to an error while interacting with plugins" | save -f ($w.state | path join cluster_phase_before)
	let r = (release-of $w)
	assert ($r.exit_code != 0) $"the release passed: ($r.stdout)"
	assert (has $r.stderr "is stuck (phase 'Cluster cannot proceed to reconciliation") $r.stderr
	assert equal (writes $w) []
	assert equal (calls $w | where {|c| $c | str contains "Lease/pronto-release" }) []
	assert equal (cluster-applies $w) []
	# the same release over a Cluster that is only busy goes on
	let busy = (database-world --image-only)
	"Applying configuration" | save -f ($busy.state | path join cluster_phase_before)
	let ok = (release-of $busy)
	assert equal $ok.exit_code 0 $"($ok.stdout)\n($ok.stderr)"
	rm -rf $w.dir $busy.dir
}

def test_a_database_whose_restart_stays_pending_keeps_its_image [] {
	print "test a configuration step whose restart stays pending fails before the image is applied, naming it..."
	let w = (database-world)
	seed-pod $w pending db-1 1000
	assert-never-settles $w "db-1 pending a restart"
	rm -rf $w.dir
}

def test_a_database_on_its_old_configuration_keeps_its_image [] {
	print "test a configuration step whose instance keeps its old configuration fails before the image is applied, naming it..."
	let w = (database-world)
	seed-pod $w stale db-1 1000
	assert-never-settles $w "db-1 still on its old configuration"
	rm -rf $w.dir
}

def test_a_database_not_healthy_keeps_its_image [] {
	print "test a configuration step whose Cluster never reports healthy fails before the image is applied, naming the phase..."
	let w = (database-world)
	"Applying configuration" | save -f ($w.state | path join cluster_phase)
	assert-never-settles $w "phase 'Applying configuration'"
	rm -rf $w.dir
}

def test_a_database_short_of_ready_instances_keeps_its_image [] {
	print "test a configuration step with fewer ready instances than the Cluster's fails before the image is applied, naming the count..."
	let w = (database-world --instances 3)
	"2" | save -f ($w.state | path join cluster_instances_ready)
	assert-never-settles $w "2 of 3 instances ready"
	rm -rf $w.dir
}

def test_a_database_settles_past_a_pending_restart_and_an_unreadable_status [] {
	print "test a configuration step waits through a pending restart and a status that cannot be read for a while, then applies the image..."
	let w = (database-world)
	seed-pod $w unreadable db-1 2
	seed-pod $w pending db-1 1
	let r = (release-of $w)
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	assert equal (cluster-applies $w | where not dry | length) 2
	# one read before, two unreadable, one pending, two settled
	assert ((status-reads $w) >= 6) $"status read (status-reads $w) times"
	rm -rf $w.dir
}

def test_a_database_instance_under_a_new_name_is_on_the_new_configuration [] {
	print "test an instance the configuration step replaced under a new name counts as on the new configuration..."
	let w = (database-world)
	"db-4" | save -f ($w.state | path join instance_names_after)
	let r = (release-of $w)
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	assert equal (cluster-applies $w | where not dry | length) 2
	rm -rf $w.dir
}

def test_a_database_whose_configuration_cannot_be_read_is_not_touched [] {
	print "test an unreadable instance status, or one with no configuration hash, stops a two-step release before anything is written..."
	for row in [{file: status_fail, says: "reading the status of db-1 (cluster/aprende-db) failed, so the database's configuration change cannot be waited for: Error from server (ServiceUnavailable)"} {file: empty_hash, says: "this CloudNativePG reports no loadedConfigurationHash"}] {
		let w = (database-world)
		"" | save -f ($w.state | path join $row.file)
		let r = (release-of $w)
		assert ($r.exit_code != 0) $row.file
		assert (has $r.stderr $row.says) $r.stderr
		assert equal (writes $w) [] $row.file
		assert equal (cluster-applies $w | where not dry) [] $row.file
		rm -rf $w.dir
	}
}

def test_a_database_that_never_comes_up_gets_its_old_image_back [] {
	print "test a database that does not come up on the new image is put back on the old one..."
	let w = (sandbox)
	"reg/aprende-database:17@sha256:old" | save -f ($w.state | path join previous_image)
	"" | save -f ($w.state | path join noprimary)
	let body = (with-node $w "upsert waits.primary 1" $"release-app $app_info $node $meta $compose $facts [] (pushed-json)")
	let r = (in-world $w -c (script $w $body))
	assert ($r.exit_code != 0)
	assert (has $r.stderr "has no ready primary on")
	let patch = (calls $w | where {|c| $c | str starts-with "patch cluster.postgresql.cnpg.io/aprende-db" })
	assert equal ($patch | length) 1
	assert (has $patch.0 "imageName")
	assert (has $patch.0 "reg/aprende-database:17@sha256:old")
	rm -rf $w.dir
}

def test_a_database_of_standbys_is_waited_for_whole [] {
	print "test a release of a database with standbys waits for every instance, and fails when one is missing..."
	let w = (database-world --instances 3 --image-only)
	"2" | save -f ($w.state | path join cluster_instances_ready)
	let body = (with-node $w "upsert waits.standbys 1" $"release-app $app_info $node $meta $compose $facts [] (pushed-json)")
	let short = (in-world $w -c (script $w $body))
	assert ($short.exit_code != 0)
	assert (has $short.stderr "has 2 of its 3 instances ready on") $short.stderr
	assert (has $short.stderr "the database image stays") $short.stderr
	assert equal (calls $w | where {|c| $c | str starts-with "patch cluster.postgresql.cnpg.io" } | length) 0 "a slow standby does not put the old image back"
	rm -f ($w.state | path join previous_image)
	rm -f ($w.state | path join calls.jsonl)
	rm -f ($w.state | path join cluster_instances_ready)
	let whole = (in-world $w -c (script $w (with-node $w "upsert waits.primary 1" $"release-app $app_info $node $meta $compose $facts [] (pushed-json)")))
	assert equal $whole.exit_code 0 $"($whole.stdout)($whole.stderr)"
	assert (has $whole.stdout "the 3 instances of aprende-db") $whole.stdout
	rm -rf $w.dir
}

def test_an_old_database_pod_still_stopping_is_not_put_back_over [] {
	print "test an old database pod that is still stopping fails the wait without putting the old image back..."
	let w = (sandbox)
	"reg/aprende-database:17@sha256:old" | save -f ($w.state | path join previous_image)
	"" | save -f ($w.state | path join noprimary)
	"" | save -f ($w.state | path join old_pod_stopping)
	let body = (with-node $w "upsert waits.primary 1" $"release-app $app_info $node $meta $compose $facts [] (pushed-json)")
	let r = (in-world $w -c (script $w $body))
	assert ($r.exit_code != 0)
	assert (has $r.stderr "is still stopping 30 s after its grace ended") $r.stderr
	assert (has $r.stderr "the old database pod is still stopping: the image stays") $r.stderr
	let patch = (calls $w | where {|c| $c | str starts-with "patch cluster.postgresql.cnpg.io/aprende-db" })
	assert equal ($patch | length) 0 "the image was patched back while the operator was restarting the pod"
	rm -rf $w.dir
}

def test_a_standby_on_the_new_image_does_not_end_the_wait_for_a_stopping_old_pod [] {
	print "test an old pod stopping past its grace, with a standby already on the new image, fails the wait without putting the old image back..."
	let w = (sandbox)
	"reg/aprende-database:17@sha256:old" | save -f ($w.state | path join previous_image)
	"" | save -f ($w.state | path join noprimary)
	"" | save -f ($w.state | path join old_pod_stopping)
	"" | save -f ($w.state | path join standby_on_new)
	let body = (with-node $w "upsert waits.primary 1" $"release-app $app_info $node $meta $compose $facts [] (pushed-json)")
	let r = (in-world $w -c (script $w $body))
	assert ($r.exit_code != 0)
	assert (has $r.stderr "is still stopping 30 s after its grace ended") $r.stderr
	assert equal (calls $w | where {|c| $c | str starts-with "patch cluster.postgresql.cnpg.io/aprende-db" } | length) 0 "the image was patched back while an old pod was stopping"
	rm -rf $w.dir
}

def test_a_lease_lost_while_waiting_for_the_primary_never_puts_the_image_back [] {
	print "test a Lease another release takes during the primary wait stops the release with no image put back..."
	let w = (sandbox)
	for n in [crud electric auth caddy] { "3" | save -f ($w.state | path join revision $"aprende-($n)") }
	"reg/aprende-database:17@sha256:old" | save -f ($w.state | path join previous_image)
	"" | save -f ($w.state | path join noprimary)
	"5" | save -f ($w.state | path join stopping_reads)
	"" | save -f ($w.state | path join lease_steal_pods)
	let body = (with-node $w "upsert waits.primary 1" $"release-app $app_info $node $meta $compose $facts [] (pushed-json)")
	let r = (in-world $w -c (script $w $body))
	assert ($r.exit_code != 0)
	assert (has $r.stderr "no longer holds the pronto-release Lease of aprende") $r.stderr
	assert (not (has $r.stderr "putting back")) $r.stderr
	assert equal (calls $w | where {|c| $c | str starts-with "patch cluster.postgresql.cnpg.io/aprende-db" } | length) 0 "the stale release patched the other release's database image"
	assert equal (open --raw (ns-lease-path $w) | from json | get spec.holderIdentity) "other-host/7/thief" "the other release keeps its Lease"
	rm -rf $w.dir
}

def test_a_lease_taken_before_the_put_back_is_not_put_back_over [] {
	print "test a readiness timeout puts nothing back once another release holds the Lease..."
	let w = (sandbox)
	for n in [crud electric auth caddy] { "3" | save -f ($w.state | path join revision $"aprende-($n)") }
	"reg/aprende-database:17@sha256:old" | save -f ($w.state | path join previous_image)
	"" | save -f ($w.state | path join noprimary)
	"" | save -f ($w.state | path join lease_steal_pods)
	let body = (with-node $w "upsert waits.primary 1" $"release-app $app_info $node $meta $compose $facts [] (pushed-json)")
	let r = (in-world $w -c (script $w $body))
	assert ($r.exit_code != 0)
	assert (has $r.stderr "has no ready primary on") $r.stderr
	assert (has $r.stderr "the image is not put back") $r.stderr
	assert equal (calls $w | where {|c| $c | str starts-with "patch cluster.postgresql.cnpg.io/aprende-db" } | length) 0 "the image was patched back under another release's Lease"
	rm -rf $w.dir
}

def test_an_old_pod_stopping_in_its_grace_resets_the_primary_deadline [] {
	print "test each old pod stop inside its grace restarts the primary deadline, so a primary up after the first deadline passes..."
	let w = (sandbox)
	"reg/aprende-database:17@sha256:old" | save -f ($w.state | path join previous_image)
	"2" | save -f ($w.state | path join stopping_reads)
	"3" | save -f ($w.state | path join noprimary_reads)
	let body = (with-node $w "upsert waits.primary 5" $"release-app $app_info $node $meta $compose $facts [] (pushed-json)")
	let r = (in-world $w -c (script $w $body))
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	assert equal (calls $w | where {|c| $c | str starts-with "patch cluster.postgresql.cnpg.io/aprende-db" } | length) 0 "nothing was put back"
	rm -rf $w.dir
}

def test_a_new_image_pod_stopping_never_resets_the_primary_deadline [] {
	print "test a pod on the new image stopping again and again does not extend the primary wait: the image is put back at the deadline..."
	let w = (sandbox)
	"reg/aprende-database:17@sha256:old" | save -f ($w.state | path join previous_image)
	"" | save -f ($w.state | path join noprimary)
	"" | save -f ($w.state | path join new_pod_stopping)
	let body = (with-node $w "upsert waits.primary 1" $"release-app $app_info $node $meta $compose $facts [] (pushed-json)")
	let r = (in-world $w -c (script $w $body))
	assert ($r.exit_code != 0)
	assert (has $r.stderr "has no ready primary on") $r.stderr
	assert equal (calls $w | where {|c| $c | str starts-with "patch cluster.postgresql.cnpg.io/aprende-db" } | length) 1
	rm -rf $w.dir
}

def test_an_unreadable_lease_before_the_put_back_is_not_put_back_over [] {
	print "test a readiness timeout puts nothing back while the Lease cannot be read..."
	let w = (sandbox)
	"reg/aprende-database:17@sha256:old" | save -f ($w.state | path join previous_image)
	"" | save -f ($w.state | path join noprimary)
	"" | save -f ($w.state | path join lease_get_fail_pods)
	let body = (with-node $w "upsert waits.primary 1" $"release-app $app_info $node $meta $compose $facts [] (pushed-json)")
	let r = (in-world $w -c (script $w $body))
	assert ($r.exit_code != 0)
	assert (has $r.stderr "could not be read: the image is not put back") $r.stderr
	assert equal (calls $w | where {|c| $c | str starts-with "patch cluster.postgresql.cnpg.io/aprende-db" } | length) 0
	rm -rf $w.dir
}

def test_the_database_put_back_is_waited_for_and_said [] {
	print "test after the image is put back the release waits for the old image and says whether the database came back on it, or that the old pod is still stopping, or that it is unknown, and puts nothing back when the image did not change..."
	let old = "reg/aprende-database:17@sha256:old"
	let cases = [
		{name: ready, stuck: true, says: $"; the database is back on ($old)", waits: 2}
		{name: timeout, stuck: false, says: $"; it did not come back on ($old) either: cluster/aprende-db has no ready primary on ($old)", waits: 2}
		{name: stopping, state: stuck_after_patch, says: $"; ($old) was put back in the spec, and the old database pod is still stopping: the operator has not finished restarting onto it", waits: 2}
		{name: lease, state: lease_steal_on_patch, says: $"; ($old) was put back in the spec, but whether the database came back on it is unknown: ", waits: 1}
	]
	for case in $cases {
		let w = (sandbox)
		for n in [crud electric auth caddy] { "3" | save -f ($w.state | path join revision $"aprende-($n)") }
		$old | save -f ($w.state | path join previous_image)
		match ($case.name) {
			"ready" => { "reg/stuck" | save -f ($w.state | path join stuck_image) }
			"timeout" => { "" | save -f ($w.state | path join noprimary) }
			_ => { "" | save -f ($w.state | path join noprimary); "" | save -f ($w.state | path join $case.state) }
		}
		let body = (with-node $w "upsert waits.primary 1" $"release-app $app_info $node $meta $compose $facts [] (pushed-json)")
		let r = (in-world $w -c (script $w $body))
		assert ($r.exit_code != 0)
		assert (has $r.stderr "has no ready primary on") $"($case.name): ($r.stderr)"
		assert (has $r.stderr $case.says) $"($case.name): ($r.stderr)"
		assert equal (calls $w | where {|c| $c | str starts-with "patch cluster.postgresql.cnpg.io/aprende-db" } | length) 1 $case.name
		rm -rf $w.dir
	}
	# the image the Cluster already had: the wait timed out on it, and there is nothing to put back,
	let w = (sandbox)
	for n in [crud electric auth caddy] { "3" | save -f ($w.state | path join revision $"aprende-($n)") }
	"" | save -f ($w.state | path join noprimary)
	"reg/other:1" | save -f ($w.state | path join previous_image)
	let body = (with-node $w "upsert waits.primary 1" $"release-app $app_info $node $meta $compose $facts [] (pushed-json)")
	let first = (in-world $w -c (script $w $body))
	assert ($first.exit_code != 0)
	let image = (open --raw ($w.state | path join new_image) | str trim)
	rm -rf $w.dir
	let same = (sandbox)
	for n in [crud electric auth caddy] { "3" | save -f ($same.state | path join revision $"aprende-($n)") }
	"" | save -f ($same.state | path join noprimary)
	$image | save -f ($same.state | path join previous_image)
	let again = (in-world $same -c (script $same (with-node $same "upsert waits.primary 1" $"release-app $app_info $node $meta $compose $facts [] (pushed-json)")))
	assert ($again.exit_code != 0)
	assert (has $again.stderr "which is the image it had before: there is nothing to put back") $again.stderr
	assert (not (has $again.stderr "putting back")) $again.stderr
	assert (not (has $again.stderr "came back")) $again.stderr
	assert equal (calls $same | where {|c| $c | str starts-with "patch cluster.postgresql.cnpg.io/aprende-db" } | length) 0
	rm -rf $same.dir
}

def test_the_lease_is_renewed_before_the_database_image_is_put_back [] {
	print "test the pronto-release Lease is renewed before the database image is put back, and a Lease that is no longer this release's puts nothing back..."
	let old = "reg/aprende-database:17@sha256:old"
	let run = {|w, from, switch|
		for n in [crud electric auth caddy] { "3" | save -f ($w.state | path join revision $"aprende-($n)") }
		$old | save -f ($w.state | path join previous_image)
		"" | save -f ($w.state | path join noprimary)
		$from | into string | save -f ($w.state | path join $switch)
		in-world $w -c (script $w (with-node $w "upsert waits.primary 1" $"release-app $app_info $node $meta $compose $facts [] (pushed-json)"))
	}
	# how many Lease renewals are made before the image is put back
	let base = (sandbox)
	let first = (do $run $base 100000 lease_patch_fail_from)
	assert ($first.exit_code != 0)
	let log = (calls $base)
	let cut = ($log | enumerate | where {|e| $e.item | str starts-with "patch cluster.postgresql.cnpg.io/aprende-db" } | get index | first)
	let before = ($log | first $cut | where {|c| $c | str starts-with "patch lease" } | length)
	assert ($before > 0) "no Lease renewal at all before the image is put back"
	rm -rf $base.dir
	# the last of them (the one just before the patch) finds the Lease taken (a conflict): nothing is put back, and the error says why
	let w = (sandbox)
	let r = (do $run $w $before lease_patch_conflict_from)
	assert ($r.exit_code != 0)
	assert (has $r.stderr "could not be renewed, so reg/aprende-database:17@sha256:old was not put back: this release no longer holds the pronto-release Lease") $r.stderr
	assert equal (calls $w | where {|c| $c | str starts-with "patch cluster.postgresql.cnpg.io/aprende-db" } | length) 0 "the image was put back though the Lease could not be renewed"
	rm -rf $w.dir
}

def preview-copy [w: record, --direct]: nothing -> record {
	let body = if $direct {
		"copy-schema aprende aprende aprende-rc"
	} else {
		$"(inputs $w --preview rc) release-app $app_info $node $meta $compose $facts [] (pushed-json) --schema-from aprende"
	}
	in-world $w -c (script $w $body)
}

def test_schema_from_copies_the_live_schema_once_and_reads_only [] {
	print "test --schema-from copies the live schema (roles, schema, pgroll rows) into the preview in one transaction before the Jobs, and a second release copies nothing..."
	let w = (sandbox)
	mkdir ($w.state | path join namespaces)
	"{}" | save -f ($w.state | path join namespaces aprende)
	let r = (preview-copy $w)
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	let db = (db-calls $w)
	# the live namespace is only read: pg_dump, and psql reading roles and the pgroll schema's name, never a transaction of writes
	let live = ($db | where ns == "aprende")
	assert ($live | is-not-empty)
	assert ($live | all {|c| not ($c.stdin | str contains "BEGIN;") })
	assert ($live | where {|c| $c.cmd | str starts-with "psql " } | all {|c| $c.read_only }) "every psql on the live database is a read-only session"
	assert ($live | where {|c| $c.cmd | str starts-with "pg_dump " } | all {|c| $c.cmd | str contains "--lock-wait-timeout=10s" }) "a dump never waits long for a lock live holds"
	assert ($live | any {|c| ($c.cmd | str contains "pg_dump") and ($c.cmd | str contains "--schema-only") and ($c.cmd | str contains "--no-publications") })
	assert ($live | any {|c| ($c.cmd | str contains "pg_dump") and ($c.cmd | str contains "--data-only") and ($c.cmd | str contains "--schema=pgroll") })
	# the pgroll backup tables' rows (`*_before_cleanup*`: 98% of Bonk's dump, read by nothing) are not dumped
	assert ($live | any {|c| ($c.cmd | str contains "--data-only") and ($c.cmd | str contains "--exclude-table=pgroll.*_before_cleanup*") }) "the pgroll dump leaves out the backup tables' rows"
	# the preview gets one transaction holding the roles, the schema and the pgroll rows, its BEGIN and COMMIT in the stream
	let into = ($db | where ns == "aprende-rc" | where {|c| $c.stdin | str starts-with "BEGIN;" })
	assert equal ($into | length) 1 ($db | to json)
	assert ($into.0.cmd | str contains "ON_ERROR_STOP=1")
	assert (not ($into.0.cmd | str contains "--single-transaction")) "a stream cut at a statement must not commit: the COMMIT is in the stream"
	assert ($into.0.stdin | str ends-with "COMMIT;\n\\echo pronto-schema-copy-committed\n") $into.0.stdin
	assert ($into.0.stdin | str contains "CREATE ROLE analytics_reader")
	assert ($into.0.stdin | str contains "CREATE TABLE public.game")
	assert ($into.0.stdin | str contains "pgroll.migrations")
	assert ($into.0.stdin | str contains "ALTER DATABASE \"app\" SET pronto.schema_from = 'aprende';") "the transaction marks the database it filled"
	# nothing was written in the live namespace, and the copy is recorded on the preview's Cluster
	assert (not ((writes $w) | any {|c| $c | str contains "-n aprende " }))
	assert ((writes $w) | any {|c| $c == "annotate cluster.postgresql.cnpg.io/aprende-db -n aprende-rc --overwrite pronto.dev/schema-from=aprende" })
	# in order: the copy is before the first Job, the Jobs migrate on top of it
	let log = (calls $w)
	let copied = ($log | enumerate | where {|e| $e.item | str contains "ON_ERROR_STOP=1" } | get index | first)
	let first_job = ($log | enumerate | where {|e| $e.item =~ "Job/aprende-" and not ($e.item | str contains "dry-run") } | get index | first)
	assert ($copied < $first_job) "the schema is copied before the schema Jobs"
	# a second release of the same preview: the Cluster says it was copied, nothing is dumped or applied
	let before = ($db | length)
	let again = (preview-copy $w)
	assert equal $again.exit_code 0 $"($again.stdout)\n($again.stderr)"
	# only the comment is looked at again (the preview's, and the live one's where the preview has none): nothing is dumped or applied, and nothing is written
	let later = (db-calls $w | skip $before)
	assert ($later | all {|c| $c.cmd | str starts-with "psql " }) "a copied preview is not dumped again"
	assert ($later | all {|c| not ($c.stdin | str contains "BEGIN;") }) "a copied preview is not applied again"
	assert ($later | all {|c| not ($c.stdin | str contains "ALTER") and not ($c.stdin | str contains "COMMENT ON") }) "a live database without a comment writes none"
	assert (has $again.stdout "already in aprende-rc")
	rm -rf $w.dir
}

def test_schema_from_carries_the_live_database_comment [] {
	print "test --schema-from carries the live database's comment into the copy (a comment `pronto initdb` tells upstream's initdb Job the schema is built), and adds none where the live one has none..."
	let copy = {|comment, direct|
		let w = (sandbox)
		mkdir ($w.state | path join namespaces)
		"{}" | save -f ($w.state | path join namespaces aprende)
		if ($comment | is-not-empty) { mkdir ($w.state | path join db_comment); $comment | save -f ($w.state | path join db_comment aprende) }
		let r = (preview-copy $w --direct=$direct)
		assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
		let into = (db-calls $w | where ns == "aprende-rc" | where {|c| $c.stdin | str starts-with "BEGIN;" })
		assert equal ($into | length) 1
		let live_reads = (db-calls $w | where ns == "aprende" | where {|c| $c.cmd | str starts-with "psql " })
		assert ($live_reads | all {|c| $c.read_only }) "the comment is read in a read-only session"
		let stdin = $into.0.stdin
		rm -rf $w.dir
		$stdin
	}
	# The quoted and multiline comments vary only the SQL quoting of the first release's comment.
	let with = (do $copy "pronto initdb" false)
	assert ($with | str contains "COMMENT ON DATABASE \"app\" IS 'pronto initdb';") $with
	assert (($with | str index-of "COMMENT ON DATABASE") < ($with | str index-of "ALTER DATABASE")) "the comment comes before the marking, in the same transaction"
	let quoted = (do $copy "it's built" true)
	assert ($quoted | str contains "IS 'it''s built';") "a quote in the comment is doubled"
	let without = (do $copy "" false)
	assert (not ($without | str contains "COMMENT ON DATABASE")) "a live database with no comment gets none in the copy"
	# a backslash is literal in the quoted comment and a newline stays in it
	let odd = (do $copy "a\\b\nline two" true)
	assert ($odd | str contains "IS 'a\\b\nline two';") $odd
}

def test_a_preview_copied_without_the_comment_is_given_it_once_on_a_later_release [] {
	print "test a later release gives a copied preview the live comment where it has none (idempotent), and writes nothing where it has one..."
	let w = (sandbox)
	mkdir ($w.state | path join namespaces)
	"{}" | save -f ($w.state | path join namespaces aprende)
	# the first release copies from a live database that has no comment yet
	let first = (preview-copy $w)
	assert equal $first.exit_code 0 $"($first.stdout)\n($first.stderr)"
	let commented = {|| db-calls $w | where {|c| $c.stdin | str contains "COMMENT ON DATABASE" } }
	assert equal (do $commented | length) 0
	# the live database is marked later; the next release finds the preview annotated and gives it the comment, on the preview only, once
	mkdir ($w.state | path join db_comment)
	"pronto initdb" | save -f ($w.state | path join db_comment aprende)
	let second = (preview-copy $w)
	assert equal $second.exit_code 0 $"($second.stdout)\n($second.stderr)"
	let writes_now = (do $commented)
	assert equal ($writes_now | length) 1 ($writes_now | to json)
	assert equal $writes_now.0.ns "aprende-rc"
	assert ($writes_now.0.stdin | str contains "COMMENT ON DATABASE \"app\" IS 'pronto initdb';")
	assert (not ($writes_now.0.cmd | str contains "pg_dump"))
	# and a third finds it there: nothing more is written
	let third = (preview-copy $w)
	assert equal $third.exit_code 0 $"($third.stdout)\n($third.stderr)"
	assert equal (do $commented | length) 1 "the comment is given once"
	rm -rf $w.dir
}

def dump-case [switch: string, count: int, --direct]: nothing -> record {
	let w = (sandbox)
	mkdir ($w.state | path join namespaces)
	"{}" | save -f ($w.state | path join namespaces aprende)
	$count | into string | save -f ($w.state | path join $switch)
	let r = (preview-copy $w --direct=$direct)
	let db = (db-calls $w)
	let into = ($db | where {|c| $c.stdin | str starts-with "BEGIN;" })
	let dumps = ($db | where {|c| $c.cmd | str starts-with "pg_dump " } | length)
	rm -rf $w.dir
	{r: $r, written: ($into | length), dumps: $dumps, stdin: ($into | get -o 0.stdin | default "")}
}

def test_a_database_read_that_lost_its_end_is_read_again_and_refused_when_it_keeps_losing_it [] {
	print "test a read in a database pod whose output kubectl exec cut short (no closing line) is read again, up to three times, and refused loudly after that: it is never taken as whole..."
	# the first two reads of the database lose their end (the roles and the schema dump are each read once more): the copy is whole
	let twice = (dump-case exec_short 2)
	assert equal $twice.r.exit_code 0 $"($twice.r.stdout)\n($twice.r.stderr)"
	assert (has $twice.r.stderr "gave a short output") $twice.r.stderr
	assert equal $twice.written 1
	assert (not ($twice.stdin | str contains "pronto-db-exec-done")) "the closing line is removed from what is copied"
	assert ($twice.stdin | str contains "CREATE TABLE public.game") "the schema is in the copy"
	# only the dumps lose their end, twice: the schema dump is read again twice, so four dumps where a whole read makes two, and the copy is whole
	let dumped = (dump-case exec_short_dump 2)
	assert equal $dumped.r.exit_code 0 $"($dumped.r.stdout)\n($dumped.r.stderr)"
	assert equal $dumped.dumps 4 "a short dump is dumped again: 4 dumps where a whole read makes 2"
	assert equal $dumped.written 1
	assert ($dumped.stdin | str contains "pgroll.migrations")
	# every read loses its end, three times over: refused, and nothing is written to the preview
	let always = (dump-case exec_short 100)
	assert ($always.r.exit_code != 0)
	assert (has $always.r.stderr "gave a short output three times") $always.r.stderr
	assert equal $always.written 0
	# a dump that is always short: read three times, then refused, and nothing is written
	let dump_always = (dump-case exec_short_dump 100)
	assert ($dump_always.r.exit_code != 0)
	assert (has $dump_always.r.stderr "was read three times and not whole") $dump_always.r.stderr
	assert equal $dump_always.dumps 3 "the schema dump is read three times and the release stops there"
	assert equal $dump_always.written 0
}

def test_a_dump_that_arrives_damaged_is_read_again_and_refused_saying_how [] {
	print "test a dump whose closing line arrived but whose payload is a character off, cut on a base64 boundary, or not base64 is read again, and refused after three saying which, with nothing written..."
	# pack_flip covers both gzip recovery and refusal through release-app. pack_text fails at base64 instead.
	# each way a payload is damaged: read again twice, the copy whole (4 dumps where a whole read makes 2), and the reason said
	for case in [
		{switch: "pack_flip", says: "gzip refused it"}
		{switch: "pack_cut", says: "gzip refused it"}
		{switch: "pack_text", says: "not base64"}
	] {
		let direct = ($case.switch == "pack_cut")
		let twice = (dump-case $case.switch 2 --direct=$direct)
		assert equal $twice.r.exit_code 0 $"($case.switch): ($twice.r.stdout)\n($twice.r.stderr)"
		assert (has $twice.r.stderr $case.says) $"($case.switch): ($twice.r.stderr)"
		assert (has $twice.r.stderr "its output was damaged") $twice.r.stderr
		assert equal $twice.written 1 $case.switch
		assert equal $twice.dumps 4 $"($case.switch): two damaged dumps are dumped again"
		assert ($twice.stdin | str contains "CREATE TABLE public.game") "the schema is in the copy, unpacked"
		assert ($twice.stdin | str contains "pgroll.migrations") "the pgroll rows are in the copy, unpacked"
		let always = (dump-case $case.switch 100 --direct=$direct)
		assert ($always.r.exit_code != 0) $case.switch
		assert (has $always.r.stderr "was read three times and not whole") $always.r.stderr
		assert (has $always.r.stderr $case.says) $always.r.stderr
		assert equal $always.dumps 3 $case.switch
		assert equal $always.written 0
	}
}

def test_a_dump_the_connection_dropped_is_read_again_and_a_command_failure_is_not [] {
	print "test a dump whose kubectl exec exits nonzero without a closing line is read again, and one whose command failed (a closing line with its status) is refused at once..."
	# the connection drops twice mid-dump (kubectl exits 1): read again twice, the copy whole (4 dumps where a whole read makes 2)
	let twice = (dump-case exec_drop_dump 2)
	assert equal $twice.r.exit_code 0 $"($twice.r.stdout)\n($twice.r.stderr)"
	assert (has $twice.r.stderr "no closing line, kubectl exited 1") $twice.r.stderr
	assert equal $twice.dumps 4
	# it always drops: three reads, then refused, saying kubectl's own error
	let always = (dump-case exec_drop_dump 100)
	assert ($always.r.exit_code != 0)
	assert (has $always.r.stderr "was read three times and not whole") $always.r.stderr
	assert (has $always.r.stderr "connection lost") $always.r.stderr
	assert equal $always.dumps 3
	# pg_dump itself fails (a closing line with status 1): refused on the first read, never read again
	let failed = (dump-case dump_fail 100)
	assert ($failed.r.exit_code != 0)
	assert (has $failed.r.stderr "failed with status 1") $failed.r.stderr
	assert equal $failed.dumps 1
	# a dump whose bytes are not UTF-8 is refused saying so (not handed on as binary under a string's name), and not read again
	let binary = (dump-case dump_binary 100)
	assert ($binary.r.exit_code != 0)
	assert (has $binary.r.stderr "not valid UTF-8") $binary.r.stderr
	assert equal $binary.dumps 1
	# kubectl exits 1 after the whole dump arrived: read again, and said as that, not as a missing closing line
	let late = (dump-case exit_late 1)
	assert equal $late.r.exit_code 0 $"($late.r.stdout)\n($late.r.stderr)"
	assert (has $late.r.stderr "kubectl exited 1 after a complete dump") $late.r.stderr
	assert (not (has $late.r.stderr "no closing line")) $late.r.stderr
}

# PRONTO-4323: `database.stopElectric`. Electric (one replica here) is scaled to 0 before the first write that restarts the database, put back
# once the primary is ready, and never touched where the database does not restart or the field is not named.
def electric-release [w: record, --opt-in = true, --waits: int = 0, --replicas: string = "1", --msg]: nothing -> record {
	mkdir ($w.state | path join replicas)
	$replicas | save -f ($w.state | path join replicas aprende-electric)
	"5" | save -f ($w.state | path join revision aprende-electric)
	let change = $"upsert database.stopElectric ($opt_in)(if $waits > 0 { $' | upsert waits.primary ($waits) | upsert waits.standbys ($waits)' } else { '' })"
	let call = $"release-app $app_info $node $meta $compose $facts [] (pushed-json)"
	# --msg: the error's own message is printed on stdout between markers, apart from the warnings on stderr that repeat its words
	let body = if $msg { $"try { ($call) } catch {|e| print $'ERRMSG<<\($e.msg\)>>ENDMSG'; error make {msg: $e.msg} }" } else { $call }
	in-world $w -c (script $w (with-node $w $change $body))
}

# The message of the error a release ended with, as electric-release --msg printed it.
def error-msg [out: string]: nothing -> string {
	let m = ($out | parse -r '(?s)ERRMSG<<(.*?)>>ENDMSG')
	if ($m | is-empty) { "" } else { $m.0.capture0 }
}

# The index of the first write of the database Cluster (a server dry run is not one).
def first-cluster-write [log: list<string>]: nothing -> int {
	let hit = ($log | enumerate | where {|e| $e.item =~ '^apply' and $e.item =~ 'Cluster/aprende-db' and not ($e.item | str contains '--dry-run') } | get index)
	if ($hit | is-empty) { -1 } else { $hit | first }
}

const electric_off = 'patch deployment aprende-electric -n aprende --type merge -p {"metadata":{"annotations":{"pronto.dev/quiesced-replicas":"1"}},"spec":{"replicas":0}}'
const electric_back = 'patch deployment aprende-electric -n aprende --type merge -p {"metadata":{"annotations":{"pronto.dev/quiesced-replicas":null}},"spec":{"replicas":1}}'

def test_electric_is_stopped_before_a_restart_of_the_database_and_put_back_when_it_is_ready [] {
	print "test with stopElectric, a new database image scales Electric to 0 and waits for its pods before the Cluster is written, and puts it back once the primary is ready, before the Jobs..."
	let w = (database-world --image-only)
	let r = (electric-release $w)
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	let log = (calls $w)
	let off = ($log | enumerate | where {|e| $e.item == $electric_off } | get index)
	let back = ($log | enumerate | where {|e| $e.item == $electric_back } | get index)
	assert equal ($off | length) 1 ($log | to nuon)
	assert equal ($back | length) 1 ($log | to nuon)
	let waited = (at $log '^get pods -n aprende -l fake-quiesce=aprende-electric')
	let write = (first-cluster-write $log)
	let primary = (at $log 'cnpg.io/instanceRole=primary')
	let job = (at $log '<- Job/aprende-initdb$|^delete job aprende-initdb')
	assert ($off.0 >= 0 and $off.0 < $waited and $waited < $write) $"Electric is stopped and gone before the Cluster is written: ($log | to nuon)"
	assert ($write < $primary and $primary < $back.0 and $back.0 < $job) "put back after the primary is ready and before the Jobs"
	assert (not (held-by $w electric)) "no record is left"
	assert equal (replicas-of $w electric) "1"
	assert (has $r.stdout "aprende-electric: stopped while the database restarts") $r.stdout
	rm -rf $w.dir
}

def test_electric_is_stopped_once_for_a_database_whose_parameters_and_image_both_change [] {
	print "test a database applied in two steps stops Electric before the first and puts it back after the image's..."
	let w = (database-world)
	let r = (electric-release $w)
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	let log = (calls $w)
	let writes = ($log | enumerate | where {|e| $e.item =~ '^apply' and $e.item =~ 'Cluster/aprende-db' and not ($e.item | str contains '--dry-run') } | get index)
	assert equal ($writes | length) 2 ($log | to nuon)
	assert equal ($log | where {|c| $c == $electric_off } | length) 1 "stopped once"
	let off = (at $log '^patch deployment aprende-electric .*"replicas":0')
	let back = (at $log '^patch deployment aprende-electric .*"replicas":1')
	assert ($off < $writes.0 and $writes.1 < $back) $"stopped before the parameters, put back after the image: ($log | to nuon)"
	assert equal (replicas-of $w electric) "1"
	rm -rf $w.dir
}

def test_electric_is_left_alone_where_the_database_does_not_restart_or_the_field_is_not_named [] {
	print "test Electric is not touched when the database image and parameters are unchanged, nor when stopElectric is not named..."
	let same = (database-world --image-only)
	rm -f ($same.state | path join previous_image)
	let r = (electric-release $same)
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	assert equal (patches $same) [] "no restart, no stop"
	rm -rf $same.dir
	let off = (database-world --image-only)
	let r = (electric-release $off --opt-in false)
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	assert equal (patches $off) [] "not named, not touched"
	assert equal (replicas-of $off electric) "1"
	rm -rf $off.dir
}

def test_electric_is_put_back_when_the_database_never_comes_up [] {
	print "test a release that fails on the database leaves Electric at its replicas, with no record..."
	let w = (database-world --image-only)
	"" | save -f ($w.state | path join noprimary)
	let r = (electric-release $w --waits 1)
	assert ($r.exit_code != 0)
	assert (has $r.stderr "has no ready primary on") $r.stderr
	let log = (calls $w)
	assert ($electric_off in $log) $"stopped first: ($log | to nuon)"
	assert ($electric_back in $log) $"put back by the failure path: ($log | to nuon)"
	assert equal (replicas-of $w electric) "1"
	assert (not (held-by $w electric)) "no record is left"
	rm -rf $w.dir
}

def test_electric_an_earlier_release_left_stopped_is_put_back_before_anything_is_written [] {
	print "test an Electric a dead release left at 0 is put back by the next release before its first write..."
	let w = (database-world --image-only)
	rm -f ($w.state | path join previous_image)
	mkdir ($w.state | path join quiesced)
	"1" | save -f ($w.state | path join quiesced aprende-electric)
	let r = (electric-release $w --replicas "0")
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	let log = (calls $w)
	let back = (at $log ('^' + ($electric_back | str replace -a '+' '\\+')))
	assert ($back >= 0 and $back < (at $log '^apply --server-side --force-conflicts --field-manager=pronto-release -f - <- Namespace/aprende')) $"put back before the first write: ($log | to nuon)"
	assert equal (replicas-of $w electric) "1"
	assert (not (held-by $w electric)) "no record is left"
	rm -rf $w.dir
}

def test_electric_stays_stopped_through_a_restart_that_changes_only_a_parameter [] {
	print "test a restart that changes a parameter and no image puts Electric back only once the instance runs the new configuration (the old primary is ready on the unchanged image from the start)..."
	let w = (database-world)
	# the live Cluster already runs the rendered image: only the parameter differs
	let img = (in-world $w -c (script $w $"(inputs $w) render objects $app_info.cue_path \(render release-data $app_info.dir $compose $facts (pushed-json) ''\) '' | where kind == Cluster | first | get spec.imageName"))
	assert equal $img.exit_code 0 $img.stderr
	$img.stdout | str trim | save -f ($w.state | path join previous_image)
	seed-pod $w pending db-1 2
	let r = (electric-release $w)
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	let log = (calls $w)
	assert equal (cluster-applies $w | where not dry | length) 1 "one apply: the image is unchanged"
	let write = (first-cluster-write $log)
	let back = (at $log ('^' + ($electric_back | str replace -a '+' '\+')))
	let reads = ($log | enumerate | where {|e| $e.item =~ '/proxy/pg/status' and $e.index > $write } | get index)
	assert ((at $log '^patch deployment aprende-electric .*"replicas":0') < $write) $"stopped before the write: ($log | to nuon)"
	assert (($reads | length) >= 3) $"the instance is read again after the apply, one pending then two settled: ($reads)"
	assert ($back > ($reads | math max)) $"put back only after the configuration took effect: ($log | to nuon)"
	assert equal (replicas-of $w electric) "1"
	rm -rf $w.dir
}

# PRONTO-4722: `smartShutdown` writes stopDelay beside it, which CloudNativePG copies to the pod's terminationGracePeriodSeconds: a field it cannot change in place, so it deletes and
# recreates the pod. A reload (the hash and the phase) comes first, the roll after: Electric must stay at 0 until the pods are the new ones.
# The live Cluster runs the rendered image and the baseline parameters; `named` writes smartShutdown 15 (stopDelay 120) into the app's release.cue.
def stop-delay-world [--named = true, --live-stop-delay: int = 0, --params-differ, --roll-reads: int = 3, --terminating-reads: int = 2]: nothing -> record {
	let w = (database-world --image-only)
	let img = (in-world $w -c (script $w $"(inputs $w) render objects $app_info.cue_path \(render release-data $app_info.dir $compose $facts (pushed-json) ''\) '' | where kind == Cluster | first | get spec.imageName"))
	assert equal $img.exit_code 0 $img.stderr
	$img.stdout | str trim | save -f ($w.state | path join previous_image)
	if $named { "\nNode: database: smartShutdown: 15\n" | save --append ($w.app | path join release.cue) }
	if $params_differ { "\nNode: database: parameters: log_min_duration_statement: \"60000\"\n" | save --append ($w.app | path join release.cue) }
	# the instances already run the parameters the render names, unless the case says they differ: an apply then loads no new configuration (the hash is of the parameters only)
	if not $params_differ {
		let params = (in-world $w -c (script $w $"(inputs $w) render objects $app_info.cue_path \(render release-data $app_info.dir $compose $facts (pushed-json) ''\) '' | where kind == Cluster | first | get spec.postgresql.parameters | to json --raw"))
		assert equal $params.exit_code 0 $params.stderr
		$params.stdout | str trim | save -f ($w.state | path join cluster_params)
	}
	if $live_stop_delay > 0 { $"($live_stop_delay)" | save -f ($w.state | path join cluster_stop_delay) }
	$"($roll_reads)" | save -f ($w.state | path join roll_reads)
	$"($terminating_reads)" | save -f ($w.state | path join roll_terminating_reads)
	$w
}

def pod-reads [log: list<string>, from: int, to: int]: nothing -> int {
	$log | enumerate | where {|e| $e.item =~ 'podRole=instance' and $e.index > $from and $e.index < $to } | length
}

def test_electric_stays_stopped_until_the_pods_roll_for_a_stop_delay_that_changes_alone [] {
	print "test a release that only names smartShutdown (stopDelay 120, no new hash) stops Electric before the Cluster is written and puts it back only once the pods are the rolled ones..."
	let w = (stop-delay-world)
	# a stopDelay-only change loads no new configuration: a wait that required a new hash would run out after waits.primary + waits.standbys (24 s);
	# the pods' roll takes about 15 s (the wait polls every 3 s)
	let r = (electric-release $w --waits 12)
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	let log = (calls $w)
	let write = (first-cluster-write $log)
	let off = (at $log '^patch deployment aprende-electric .*"replicas":0')
	let back = (at $log ('^' + ($electric_back | str replace -a '+' '\+')))
	assert ($off >= 0 and $off < $write) $"Electric is stopped before the Cluster is written: ($log | to nuon)"
	# 3 reads of the old pods, 2 of the terminating ones, then 2 settled reads of the new ones
	assert ((pod-reads $log $write $back) >= 7) $"Electric returns only after the pods rolled: ($log | to nuon)"
	assert equal (cluster-applies $w | where not dry | length) 1 "one apply"
	assert equal (replicas-of $w electric) "1"
	assert (not (held-by $w electric)) "no record is left"
	rm -rf $w.dir
}

def test_electric_stays_stopped_until_the_pods_roll_when_a_parameter_reloads_first [] {
	print "test a reload gives the old pod a new hash and a healthy phase first: Electric still waits for the roll..."
	let w = (stop-delay-world --params-differ)
	let r = (electric-release $w)
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	let log = (calls $w)
	let write = (first-cluster-write $log)
	let back = (at $log ('^' + ($electric_back | str replace -a '+' '\+')))
	assert ((pod-reads $log $write $back) >= 7) $"Electric returns only after the pods rolled, not when the hash changed: ($log | to nuon)"
	assert equal (replicas-of $w electric) "1"
	rm -rf $w.dir
}

def test_electric_is_stopped_for_the_undo_that_removes_smart_shutdown [] {
	print "test removing smartShutdown (the live stopDelay is 120, the render has none) rolls the pod, so Electric is stopped first and put back after the roll..."
	let w = (stop-delay-world --named=false --live-stop-delay 120)
	let r = (electric-release $w)
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	let log = (calls $w)
	let write = (first-cluster-write $log)
	let off = (at $log '^patch deployment aprende-electric .*"replicas":0')
	let back = (at $log ('^' + ($electric_back | str replace -a '+' '\+')))
	assert ($off >= 0 and $off < $write) $"Electric is stopped before the Cluster is written: ($log | to nuon)"
	assert ((pod-reads $log $write $back) >= 7) $"and put back after the roll: ($log | to nuon)"
	rm -rf $w.dir
}

def test_electric_is_left_alone_when_the_stop_delay_is_unchanged [] {
	print "test a render whose stopDelay equals the live Cluster's (120 both) restarts nothing, and Electric is not touched..."
	let w = (stop-delay-world --live-stop-delay 120 --roll-reads 0 --terminating-reads 0)
	let r = (electric-release $w)
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	assert equal (patches $w) [] "no restart, no stop"
	assert equal (replicas-of $w electric) "1"
	rm -rf $w.dir
}

def test_electric_stays_stopped_for_the_pods_of_a_database_changing_its_parameters_image_and_stop_delay [] {
	print "test a database applied in two steps that also changes stopDelay waits for the rolled pods before its image..."
	let w = (database-world)
	"\nNode: database: smartShutdown: 15\n" | save --append ($w.app | path join release.cue)
	"3" | save -f ($w.state | path join roll_reads)
	"1" | save -f ($w.state | path join roll_terminating_reads)
	let r = (electric-release $w)
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	let log = (calls $w)
	let writes = ($log | enumerate | where {|e| $e.item =~ '^apply' and $e.item =~ 'Cluster/aprende-db' and not ($e.item | str contains '--dry-run') } | get index)
	let back = (at $log ('^' + ($electric_back | str replace -a '+' '\+')))
	assert equal ($writes | length) 2 ($log | to nuon)
	assert ((pod-reads $log $writes.0 $writes.1) >= 6) $"the image waits for the rolled pods: ($log | to nuon)"
	assert ($back > $writes.1) "Electric is put back after the image"
	assert equal (replicas-of $w electric) "1"
	rm -rf $w.dir
}

def test_electric_is_put_back_after_a_new_image_with_a_changed_stop_delay [] {
	print "test a new image and a new stopDelay together stop Electric once and put it back when the primary is ready..."
	let w = (database-world --image-only)
	"\nNode: database: smartShutdown: 15\n" | save --append ($w.app | path join release.cue)
	let r = (electric-release $w)
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	let log = (calls $w)
	let write = (first-cluster-write $log)
	let off = (at $log '^patch deployment aprende-electric .*"replicas":0')
	let back = (at $log ('^' + ($electric_back | str replace -a '+' '\+')))
	assert equal ($log | where {|c| $c == $electric_off } | length) 1 "stopped once"
	assert ($off < $write and $write < (at $log 'cnpg.io/instanceRole=primary') and (at $log 'cnpg.io/instanceRole=primary') < $back) $"stopped, written, primary ready, put back: ($log | to nuon)"
	assert equal (replicas-of $w electric) "1"
	rm -rf $w.dir
}

# An interrupted release: it applied the new stopDelay and died before the pod rolled. The retry's render equals the live Cluster, but the pod still has the old grace.
def test_electric_stays_stopped_on_a_retry_whose_stop_delay_is_applied_but_whose_pod_has_not_rolled [] {
	print "test a retry whose live Cluster already has the new stopDelay, with a pod still on the old grace, stops Electric before anything is written and puts it back only after the roll..."
	let w = (stop-delay-world --live-stop-delay 120)
	"1800" | save -f ($w.state | path join pod_grace)
	let r = (electric-release $w)
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	let log = (calls $w)
	let off = (at $log '^patch deployment aprende-electric .*"replicas":0')
	let back = (at $log ('^' + ($electric_back | str replace -a '+' '\\+')))
	assert ($off >= 0) $"Electric is stopped on the retry: ($log | to nuon)"
	assert ((pod-reads $log $off $back) >= 4) $"Electric returns only once the pod rolled: ($log | to nuon)"
	assert equal (replicas-of $w electric) "1"
	assert (not (held-by $w electric)) "no record is left"
	rm -rf $w.dir
}

def test_a_release_whose_instance_pods_cannot_be_read_stops_before_anything_is_written [] {
	print "test with stopElectric, a failed read of the instance pods stops the release naming them, with nothing written and Electric untouched..."
	let w = (stop-delay-world --live-stop-delay 120)
	"" | save -f ($w.state | path join read_fail_pods)
	mkdir ($w.state | path join quiesced)
	"1" | save -f ($w.state | path join quiesced aprende-electric)
	mkdir ($w.state | path join replicas)
	"0" | save -f ($w.state | path join replicas aprende-electric)
	let r = (electric-release $w --replicas "0")
	assert ($r.exit_code != 0) "the release passed"
	assert (has $r.stderr "instance pods of cluster/aprende-db") $r.stderr
	assert (has $r.stderr "could not be read") $r.stderr
	# the evaluated name: the error's source excerpt also shows the template's own words
	assert (has $r.stderr "aprende-electric is still stopped") $"it says Electric is still held: ($r.stderr)"
	assert equal (writes $w) [] $"nothing was written: (writes $w | to nuon)"
	assert equal (patches $w) [] "Electric is untouched"
	rm -rf $w.dir
	# a record without a stop (Electric runs at 1): nothing is claimed to be stopped
	let v = (stop-delay-world --live-stop-delay 120)
	"" | save -f ($v.state | path join read_fail_pods)
	mkdir ($v.state | path join quiesced)
	"1" | save -f ($v.state | path join quiesced aprende-electric)
	let r2 = (electric-release $v)
	assert ($r2.exit_code != 0) "the release passed"
	assert (not (has $r2.stderr "aprende-electric is still stopped")) $"Electric runs, so it is not said to be stopped: ($r2.stderr)"
	rm -rf $v.dir
}

def test_a_two_step_release_without_stop_electric_does_not_wait_for_the_pods_to_roll_for_a_stop_delay [] {
	print "test an app without stopElectric whose image, a parameter and stopDelay all change gets its image applied: the pod roll for stopDelay is not waited for..."
	let w = (database-world)
	"\nNode: database: smartShutdown: 15\n" | save --append ($w.app | path join release.cue)
	"100000" | save -f ($w.state | path join roll_reads)
	let r = (electric-release $w --opt-in false --waits 1)
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	assert equal (cluster-applies $w | where not dry | length) 2 "both steps applied"
	assert equal (patches $w) [] "Electric untouched"
	rm -rf $w.dir
}

def test_a_retry_with_electric_held_at_zero_keeps_it_there_until_its_own_stop_and_puts_it_back_on_an_early_exit [] {
	print "test a retry that stops Electric again leaves the Electric a dead release held at 0 untouched before its own stop, and an exit before the database step puts it back..."
	let w = (stop-delay-world --live-stop-delay 120)
	"1800" | save -f ($w.state | path join pod_grace)
	mkdir ($w.state | path join quiesced)
	"1" | save -f ($w.state | path join quiesced aprende-electric)
	mkdir ($w.state | path join replicas)
	"0" | save -f ($w.state | path join replicas aprende-electric)
	let r = (electric-release $w --replicas "0")
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	let log = (calls $w)
	let ups = ($log | enumerate | where {|e| $e.item =~ '^patch deployment aprende-electric .*"replicas":1' } | get index)
	let write = (first-cluster-write $log)
	assert equal ($ups | length) 1 $"Electric is put back once, not before and again: ($log | to nuon)"
	assert ($ups.0 > $write) "and only after the Cluster was written"
	assert equal (replicas-of $w electric) "1"
	rm -rf $w.dir
	# an exit before the database step
	let e = (stop-delay-world --live-stop-delay 120)
	"1800" | save -f ($e.state | path join pod_grace)
	mkdir ($e.state | path join quiesced)
	"1" | save -f ($e.state | path join quiesced aprende-electric)
	mkdir ($e.state | path join replicas)
	"0" | save -f ($e.state | path join replicas aprende-electric)
	"Service" | save -f ($e.state | path join reject)
	let r2 = (electric-release $e --replicas "0")
	assert ($r2.exit_code != 0) "the release failed before the database step"
	assert equal (replicas-of $e electric) "1" "Electric is back at its replicas"
	assert equal (cluster-applies $e | where not dry | length) 0 "nothing of the Cluster was written"
	rm -rf $e.dir
}

def test_an_error_before_the_database_step_keeps_its_full_text_for_an_app_without_stop_electric [] {
	print "test an app without stopElectric whose quiesce.when names a missing command fails with the command named, not a shortened error..."
	let w = (database-world --image-only)
	let change = 'upsert quiesce {deployments: ["aprende-auth"], when: ["no-such-quiesce-cmd"], seconds: 1}'
	let r = (in-world $w -c (script $w (with-node $w $change $"release-app $app_info $node $meta $compose $facts [] (pushed-json)")))
	assert ($r.exit_code != 0) "the release passed"
	assert (has $r.stderr "no-such-quiesce-cmd") $"the command is named: ($r.stderr)"
	rm -rf $w.dir
}

def test_a_failed_put_back_of_electric_is_in_the_error_and_comes_before_the_rollback [] {
	print "test with stopElectric, a database that never comes up and an Electric that cannot be put back: the error says so, and the put-back is tried before the rollback..."
	let w = (database-world --image-only)
	"" | save -f ($w.state | path join noprimary)
	"aprende-electric" | save -f ($w.state | path join patch_fail_restore)
	let r = (electric-release $w --waits 1)
	assert ($r.exit_code != 0) "the release passed"
	assert (has $r.stderr "were not put back") $"the failed put-back is in the release's error: ($r.stderr)"
	let log = (calls $w)
	let tried = (at $log '^patch deployment aprende-electric .*"replicas":1')
	let undo = (at $log '^rollout undo')
	assert ($tried >= 0) $"the put-back was tried: ($log | to nuon)"
	assert ($undo >= 0) $"the rollback ran: ($log | to nuon)"
	assert ($tried < $undo) $"the put-back comes before the rollback: ($log | to nuon)"
	rm -rf $w.dir
}

def test_an_exit_before_the_database_step_leaves_electric_alone_when_the_lease_is_not_the_releases [] {
	print "test a retry that fails before the database step after another release took the Lease does not touch Electric, and says it may still be stopped..."
	let w = (stop-delay-world --live-stop-delay 120)
	"1800" | save -f ($w.state | path join pod_grace)
	mkdir ($w.state | path join quiesced)
	"1" | save -f ($w.state | path join quiesced aprende-electric)
	mkdir ($w.state | path join replicas)
	"0" | save -f ($w.state | path join replicas aprende-electric)
	"Service" | save -f ($w.state | path join reject)
	"" | save -f ($w.state | path join lease_steal_on_reject)
	let r = (electric-release $w --replicas "0" --msg)
	assert ($r.exit_code != 0) "the release failed"
	assert equal (replicas-of $w electric) "0" "Electric is left as it was: the namespace is another release's"
	assert (has (error-msg $r.stdout) "may still be stopped") $"and the error says so: ($r.stdout)\n($r.stderr)"
	rm -rf $w.dir
}

def test_a_terminating_pod_on_the_new_grace_still_has_electric_stopped [] {
	print "test a retry whose pod is Terminating on the Cluster's own grace (120 s, stopDelay applied) stops Electric before anything is written..."
	let w = (stop-delay-world --live-stop-delay 120 --roll-reads 0 --terminating-reads 0)
	"1" | save -f ($w.state | path join pod_terminating_reads)
	let r = (electric-release $w)
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	let log = (calls $w)
	let off = (at $log '^patch deployment aprende-electric .*"replicas":0')
	assert ($off >= 0 and $off < (first-cluster-write $log)) $"Electric is stopped before the write: ($log | to nuon)"
	rm -rf $w.dir
}

def test_electric_stays_stopped_while_a_pod_on_the_new_grace_is_still_terminating [] {
	print "test after the apply, a pod that already has the new grace but is Terminating keeps Electric stopped until it is replaced..."
	let w = (stop-delay-world --roll-reads 0 --terminating-reads 0)
	"4" | save -f ($w.state | path join pod_terminating_after_reads)
	let r = (electric-release $w)
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	let log = (calls $w)
	let write = (first-cluster-write $log)
	let back = (at $log ('^' + ($electric_back | str replace -a '+' '\\+')))
	assert ((pod-reads $log $write $back) >= 6) $"Electric returns only after the Terminating pod was replaced: ($log | to nuon)"
	rm -rf $w.dir
}

def test_a_missing_quiesce_command_and_a_failed_put_back_both_show_in_the_error [] {
	print "test an exit before the database step whose cause is a missing command, with an Electric that cannot be put back, shows the command and the failed put-back..."
	let w = (stop-delay-world --live-stop-delay 120)
	"1800" | save -f ($w.state | path join pod_grace)
	mkdir ($w.state | path join quiesced)
	"1" | save -f ($w.state | path join quiesced aprende-electric)
	mkdir ($w.state | path join replicas)
	"0" | save -f ($w.state | path join replicas aprende-electric)
	mkdir ($w.state | path join revision)
	"5" | save -f ($w.state | path join revision aprende-electric)
	"aprende-electric" | save -f ($w.state | path join patch_fail_restore)
	let change = 'upsert database.stopElectric true | upsert quiesce {deployments: ["aprende-auth"], when: ["no-such-quiesce-cmd"], seconds: 1}'
	let call = $"release-app $app_info $node $meta $compose $facts [] (pushed-json)"
	let r = (in-world $w -c (script $w (with-node $w $change $"try { ($call) } catch {|e| print $'ERRMSG<<\($e.msg\)>>ENDMSG'; error make {msg: $e.msg} }")))
	assert ($r.exit_code != 0) "the release failed"
	let msg = (error-msg $r.stdout)
	assert (has $msg "no-such-quiesce-cmd") $"the missing command is named: ($r.stdout)"
	assert (has $msg "was not put back") $"and the failed put-back too: ($r.stdout)"
	rm -rf $w.dir
}

def test_a_failed_put_back_of_another_deployment_does_not_hide_the_one_of_electric [] {
	print "test an exit before the database step whose own put-back of aprende-auth fails, with an Electric that cannot be put back either, names both..."
	let w = (stop-delay-world --live-stop-delay 120)
	"1800" | save -f ($w.state | path join pod_grace)
	mkdir ($w.state | path join quiesced)
	mkdir ($w.state | path join revision)
	mkdir ($w.state | path join replicas)
	for n in ["aprende-electric" "aprende-auth"] {
		"1" | save -f ($w.state | path join quiesced $n)
		"0" | save -f ($w.state | path join replicas $n)
		"5" | save -f ($w.state | path join revision $n)
	}
	"aprende-electric aprende-auth" | save -f ($w.state | path join patch_fail_restore)
	let change = 'upsert database.stopElectric true | upsert quiesce {deployments: ["aprende-auth"], when: ["true"], seconds: 1}'
	let call = $"release-app $app_info $node $meta $compose $facts [] (pushed-json)"
	let r = (in-world $w -c (script $w (with-node $w $change $"try { ($call) } catch {|e| print $'ERRMSG<<\($e.msg\)>>ENDMSG'; error make {msg: $e.msg} }")))
	assert ($r.exit_code != 0) "the release failed"
	let msg = (error-msg $r.stdout)
	assert (has $msg "aprende-auth") $"the put-back that failed is named: ($r.stdout)"
	assert (has $msg "aprende-electric was not put back") $"and Electric's failed put-back is not hidden behind it: ($r.stdout)"
	rm -rf $w.dir
}

# PRONTO-4951: the plugin, the token volume and the environment of a database's backups, as the render writes them (a keyless Google store reads no Secret), are fields CloudNativePG copies into
# the pod: a change of any of them makes it delete and recreate the pod. The live Cluster runs the rendered image and parameters; `drop` takes one field out of what it has (or `alter` changes
# its value: "audience", "env", "store" (the plugin's store, by name), "disabled", "extra-env", "tmpdir" and "extra-env-from" (one the render does not have) or "extra-plugin", a disabled plugin of another name
# the render does not have), `live` = "none" gives it none of them, "equal" all of them with the server's defaults filled in. The fake's pods carry the volume, the environment and the plugin's
# sidecar, and a uid that changes when they are recreated; it recreates only a pod that differs from the applied Cluster. `pod-without` ("all", or one field) and `pods-match` say what the pods carry
# when it is not the live Cluster's: the render's fields less those, or the render's; `already-new` names the instances left on the live Cluster's.
def pod-fields-world [--instances: int = 1, --live: string = "equal", --drop: string = "", --alter: list<string> = [], --pod-without: string = "", --already-new: list<int> = [], --pods-match, --roll-reads: int = 3, --terminating-reads: int = 2]: nothing -> record {
	let w = (database-world --image-only --instances $instances)
	let img = (in-world $w -c (script $w $"(inputs $w) render objects $app_info.cue_path \(render release-data $app_info.dir $compose $facts (pushed-json) ''\) '' | where kind == Cluster | first | get spec.imageName"))
	assert equal $img.exit_code 0 $img.stderr
	$img.stdout | str trim | save -f ($w.state | path join previous_image)
	"\nNode: database: backup: {bucket: \"aprende-backups\", path: \"aprende\", google: {token: {project: \"aprende-proj\", provider: \"projects/1/locations/global/workloadIdentityPools/pool/providers/prov\", serviceAccount: \"backup@aprende-proj.iam.gserviceaccount.com\"}, keyless: true}}\n" | save --append ($w.app | path join release.cue)
	let got = (in-world $w -c (script $w $"(inputs $w) render objects $app_info.cue_path \(render release-data $app_info.dir $compose $facts (pushed-json) ''\) '' | where kind == Cluster | first | get spec | select plugins projectedVolumeTemplate env | to json --raw"))
	assert equal $got.exit_code 0 $got.stderr
	let rendered = ($got.stdout | from json)
	assert (($rendered.plugins | length) == 1 and ($rendered.env | length) == 2) $"the render carries the backup fields: ($got.stdout)"
	# the instances already run the parameters the render names
	let params = (in-world $w -c (script $w $"(inputs $w) render objects $app_info.cue_path \(render release-data $app_info.dir $compose $facts (pushed-json) ''\) '' | where kind == Cluster | first | get spec.postgresql.parameters | to json --raw"))
	$params.stdout | str trim | save -f ($w.state | path join cluster_params)
	let defaulted = ($rendered | upsert plugins ($rendered.plugins | each {|p| $p | upsert enabled true })
		| upsert projectedVolumeTemplate ($rendered.projectedVolumeTemplate | upsert defaultMode 420))
	let live_fields = if $live == "none" { {} } else { $defaulted }
	let live_fields = if $drop != "" { $live_fields | reject -o $drop } else { $live_fields }
	let live_fields = if "audience" in $alter { $live_fields | upsert projectedVolumeTemplate.sources.0.serviceAccountToken.audience "another-pool" } else { $live_fields }
	let live_fields = if "env" in $alter { $live_fields | upsert env.1.value "another-project" } else { $live_fields }
	let live_fields = if "store" in $alter { $live_fields | upsert plugins.0.parameters.barmanObjectName "another-store" } else { $live_fields }
	let live_fields = if "disabled" in $alter { $live_fields | upsert plugins.0.enabled false } else { $live_fields }
	let live_fields = if "extra-env" in $alter { $live_fields | upsert env ($live_fields.env | append {name: "EXTRA", value: "1"}) } else { $live_fields }
	let live_fields = if "tmpdir" in $alter { $live_fields | upsert env ($live_fields.env | append {name: "TMPDIR", value: "/scratch"}) } else { $live_fields }
	let live_fields = if "extra-env-from" in $alter { $live_fields | upsert envFrom [{configMapRef: {name: "extra"}}] } else { $live_fields }
	let live_fields = if "extra-plugin" in $alter { $live_fields | upsert plugins ($live_fields.plugins | append {name: "other.example.com", enabled: false}) } else { $live_fields }
	$live_fields | to json --raw | save -f ($w.state | path join cluster_fields)
	# a database with standbys has the stopDelay its render names (120 s), on the Cluster and on every pod made for it
	if $instances > 1 { "120" | save -f ($w.state | path join cluster_stop_delay) }
	# the Cluster already has its instances (the fake knows them only from an apply otherwise)
	$"($instances)" | save -f ($w.state | path join cluster_instances)
	# an interrupted release: the live Cluster has fields the pods do not, those of the instances in `already-new` excepted
	let carried = if $pods_match { $defaulted } else if $pod_without == "all" { {} } else if $pod_without != "" { $defaulted | reject $pod_without } else { null }
	if $carried != null {
		mkdir ($w.state | path join pod_fields)
		for i in 1..$instances { if $i not-in $already_new { $carried | to json --raw | save -f ($w.state | path join pod_fields $"($i)") } }
	}
	$"($roll_reads)" | save -f ($w.state | path join roll_reads)
	$"($terminating_reads)" | save -f ($w.state | path join roll_terminating_reads)
	$w
}

def assert-electric-around-the-roll [w: record, r: record, --reads: int = 7] {
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	let log = (calls $w)
	let write = (first-cluster-write $log)
	let off = (at $log '^patch deployment aprende-electric .*"replicas":0')
	let back = (at $log ('^' + ($electric_back | str replace -a '+' '\\+')))
	assert ($off >= 0 and $off < $write) $"Electric is stopped before the Cluster is written: ($log | to nuon)"
	assert ($back > $write) $"and put back after it: ($log | to nuon)"
	assert ((pod-reads $log $write $back) >= $reads) $"Electric returns only after the pods are recreated: ($log | to nuon)"
	assert equal (cluster-applies $w | where not dry | length) 1 "one apply"
	assert equal (replicas-of $w electric) "1"
	assert (not (held-by $w electric)) "no record is left"
}

def test_electric_is_stopped_when_a_release_adds_the_backup_plugin [] {
	print "test with stopElectric, a render that adds the backup plugin, its token volume and its environment stops Electric before the Cluster is written and puts it back once the pod is recreated..."
	let w = (pod-fields-world --live none)
	let r = (electric-release $w --waits 12)
	assert-electric-around-the-roll $w $r
	rm -rf $w.dir
}

def test_electric_is_stopped_for_each_pod_field_that_changes_alone [] {
	print "test with stopElectric, a change of only the plugins (added, or enabled again), only the projected volume or only the environment (one variable or source fewer too) stops Electric and waits for the recreated pod..."
	for change in [{drop: "plugins"} {drop: "projectedVolumeTemplate"} {drop: "env"} {alter: ["audience"]} {alter: ["env"]} {alter: ["extra-env"]} {alter: ["extra-env-from"]} {alter: ["disabled"]}] {
		let w = (pod-fields-world --drop ($change.drop? | default "") --alter ($change.alter? | default []))
		let r = (electric-release $w --waits 12)
		assert-electric-around-the-roll $w $r
		rm -rf $w.dir
	}
}

# The barman plugin carries no store's name into the pod: the sidecar is the same whichever ObjectStore it reads, so a release that only moves the plugin to another store recreates no pod.
# A wait for a new pod would run out its time, with Electric off all that while, and fail the release.
def test_electric_is_left_alone_when_only_the_plugins_store_changes_by_name [] {
	print "test with stopElectric, a render that only names another store for the backup plugin restarts nothing: Electric is not touched, no pod is waited for, and the release passes..."
	let w = (pod-fields-world --alter ["store"] --roll-reads 0 --terminating-reads 0)
	let r = (electric-release $w --waits 12)
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	assert equal (patches $w) [] "no restart, no stop"
	assert equal (replicas-of $w electric) "1"
	assert equal (cluster-applies $w | where not dry | length) 1 "the store is applied"
	let log = (calls $w)
	assert equal (pod-reads $log (first-cluster-write $log) ($log | length)) 0 $"the pods are not waited for: ($log | to nuon)"
	rm -rf $w.dir
}

def test_electric_is_stopped_when_the_plugins_store_changes_together_with_the_environment [] {
	print "test with stopElectric, a render that changes the plugin's store and the environment together stops Electric and waits for the recreated pod..."
	let w = (pod-fields-world --alter ["store" "env"])
	let r = (electric-release $w --waits 12)
	assert-electric-around-the-roll $w $r
	rm -rf $w.dir
}

def test_electric_is_left_alone_when_the_pod_fields_equal_the_live_ones_but_for_the_servers_defaults [] {
	print "test a render whose plugins, projected volume and environment equal the live Cluster's, which the server filled with defaults, restarts nothing: Electric is not touched..."
	let w = (pod-fields-world --roll-reads 0 --terminating-reads 0)
	let r = (electric-release $w)
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	assert equal (patches $w) [] "no restart, no stop"
	assert equal (replicas-of $w electric) "1"
	rm -rf $w.dir
}

def test_without_stop_electric_a_change_of_pod_fields_leaves_electric_and_the_wait_alone [] {
	print "test an app that does not name stopElectric whose render adds the backup plugin does not touch Electric and does not wait for the pods..."
	let w = (pod-fields-world --live none)
	let r = (electric-release $w --opt-in=false)
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	assert equal (patches $w) [] "Electric is not stopped"
	assert equal (replicas-of $w electric) "1"
	let log = (calls $w)
	assert equal (pod-reads $log (first-cluster-write $log) ($log | length)) 0 $"the pods are not read: ($log | to nuon)"
	rm -rf $w.dir
}

def test_electric_stays_stopped_until_every_instance_pod_is_recreated [] {
	print "test a database of two instances whose second pod is recreated later keeps Electric stopped until both are the new ones..."
	let w = (pod-fields-world --instances 2 --live none)
	"4" | save -f ($w.state | path join late_pod_reads)
	let r = (electric-release $w --waits 20)
	# 3 reads of the old pods, 2 of the terminating ones, 4 with the second still old, then 2 settled
	assert-electric-around-the-roll $w $r --reads 11
	rm -rf $w.dir
}

# An interrupted release: it applied the plugin and died before the pod was recreated. The retry's render equals the live Cluster, but the pod still has the old volume and environment.
def test_electric_is_stopped_on_a_retry_whose_pod_fields_are_applied_but_whose_pod_is_the_old_one [] {
	print "test a retry whose live Cluster already has the backup fields, with a pod that still has none, stops Electric before anything is written and puts it back only after the pod is recreated..."
	let w = (pod-fields-world --pod-without all)
	let r = (electric-release $w --waits 12)
	assert-electric-around-the-roll $w $r --reads 5
	rm -rf $w.dir
}

def test_electric_is_stopped_on_a_retry_whose_pod_lacks_only_the_backup_plugins_sidecar [] {
	print "test a retry whose live Cluster has the backup plugin and whose pod has its volume and environment but not its sidecar stops Electric and puts it back only after the pod is recreated..."
	let w = (pod-fields-world --pod-without plugins)
	let r = (electric-release $w --waits 12)
	assert-electric-around-the-roll $w $r --reads 5
	rm -rf $w.dir
}

# A release that died after the first instance pod was recreated and before the second: the retry waits for the second pod only. The first one is the Cluster's already, and
# no operator recreates it again; a wait for it to go would run out its time.
def test_a_retry_in_the_middle_of_a_roll_waits_only_for_the_pod_not_yet_recreated [] {
	print "test a retry after a release that died with the first of two pods recreated stops Electric and puts it back once the second is recreated, without waiting for the first to go..."
	let w = (pod-fields-world --instances 2 --pod-without all --already-new [1])
	let r = (electric-release $w --waits 12)
	assert-electric-around-the-roll $w $r --reads 5
	rm -rf $w.dir
}

def test_electric_is_left_alone_when_the_live_cluster_has_a_disabled_plugin_the_render_does_not [] {
	print "test a render that lacks a disabled plugin of another name which the live Cluster has restarts nothing: Electric is not touched and no pod is waited for..."
	let w = (pod-fields-world --alter ["extra-plugin"] --roll-reads 0 --terminating-reads 0)
	let r = (electric-release $w --waits 12)
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	assert equal (patches $w) [] "no restart, no stop"
	assert equal (replicas-of $w electric) "1"
	let log = (calls $w)
	assert equal (pod-reads $log (first-cluster-write $log) ($log | length)) 0 $"the pods are not waited for: ($log | to nuon)"
	rm -rf $w.dir
}

# A release wrote a change that no pod received (it died, or failed, before the operator recreated one), and this one takes it back: the live Cluster differs from the render, but the pod is the
# render's already, so no operator recreates it. A wait for a new pod would run out its time, with Electric off all that while, and fail the release.
def test_a_release_that_takes_back_a_change_no_pod_received_waits_for_no_new_pod [] {
	print "test a render that takes back an environment, a volume or a plugin change the pod never received puts Electric back on the same pod and passes..."
	for alter in [["extra-env"] ["audience"] ["disabled"]] {
		let w = (pod-fields-world --alter $alter --pods-match --roll-reads 0 --terminating-reads 0)
		let r = (electric-release $w --waits 6)
		assert-electric-around-the-roll $w $r --reads 2
		assert (not ($w.state | path join pod_rolls 1 | path exists)) "the pod is the one the release found"
		rm -rf $w.dir
	}
}

def test_a_release_that_takes_back_a_change_one_of_two_pods_received_waits_for_that_pod_only [] {
	print "test a render that takes back a change the first of two pods received waits for that pod to be recreated, and not for the second, which never changed..."
	let w = (pod-fields-world --instances 2 --alter ["extra-env"] --pods-match --already-new [1])
	let r = (electric-release $w --waits 12)
	assert-electric-around-the-roll $w $r
	assert (($w.state | path join pod_rolls 1 | path exists) and not ($w.state | path join pod_rolls 2 | path exists)) "only the first pod is recreated"
	rm -rf $w.dir
}

# A field another client owns stays in the live Cluster after the apply, and in the pods: they are judged by the live Cluster, not by the render.
def test_a_pod_field_the_apply_does_not_take_is_not_waited_for [] {
	print "test a live Cluster that keeps an environment source of another client's, which the render does not name, does not hold the release: the pods match the live Cluster..."
	let w = (pod-fields-world --alter ["extra-env-from"] --roll-reads 0 --terminating-reads 0)
	{envFrom: [{configMapRef: {name: "extra"}}]} | to json --raw | save -f ($w.state | path join cluster_keeps)
	let r = (electric-release $w --waits 6)
	assert-electric-around-the-roll $w $r --reads 2
	rm -rf $w.dir
}

# CloudNativePG sets TMPDIR in every pod and lets a Cluster name it too. It is left out of both sides of the comparison: left out of the pod's alone, a pod that has the Cluster's would look outdated for good.
def test_a_tmpdir_the_cluster_and_the_pod_both_name_is_not_waited_for [] {
	print "test a live Cluster that names TMPDIR in its environment, as its pod does, does not hold the release: no new pod is waited for..."
	let w = (pod-fields-world --alter ["tmpdir"] --roll-reads 0 --terminating-reads 0)
	open --raw ($w.state | path join cluster_fields) | from json | select env | to json --raw | save -f ($w.state | path join cluster_keeps)
	let r = (electric-release $w --waits 6)
	assert-electric-around-the-roll $w $r --reads 2
	assert (not ($w.state | path join pod_rolls 1 | path exists)) "the pod is the one the release found"
	rm -rf $w.dir
}

# The sidecar is also added for the store of the external cluster `spec.replica.source` names. No render writes one, so the rule is asked directly, beside the ones a render reaches.
def test_the_backup_sidecar_is_expected_exactly_when_the_plugin_adds_it [] {
	print "test the backup sidecar is expected for a store in spec.plugins or in the replica source's external cluster, and not for a disabled plugin, no store, or another external cluster's..."
	let barman = "barman-cloud.cloudnative-pg.io"
	let external = [{name: "origin", plugin: {name: $barman, parameters: {barmanObjectName: "s"}}}]
	for c in [
		[spec want];
		[{plugins: [{name: $barman, parameters: {barmanObjectName: "s"}}]} true]
		[{plugins: [{name: $barman, enabled: false, parameters: {barmanObjectName: "s"}}]} false]
		[{plugins: [{name: $barman}]} false]
		[{plugins: [{name: $barman}], externalClusters: $external, replica: {source: "origin"}} true]
		[{externalClusters: $external, replica: {source: "origin"}} true]
		[{externalClusters: $external} false]
		[{externalClusters: $external, replica: {source: "elsewhere"}} false]
		[{externalClusters: [{name: "origin", plugin: {name: $barman, enabled: false, parameters: {barmanObjectName: "s"}}}], replica: {source: "origin"}} false]
	] {
		let r = (^$nu.current-exe -n -c $"use ($release_nu) [pod-fields-differ]; pod-fields-differ ({spec: $c.spec} | to nuon) {spec: {}}" | complete)
		assert equal ($r.stdout | str trim) $"($c.want)" $"($c.spec | to nuon) ($r.stderr)"
	}
}
