#!/usr/bin/env nu
# Run with: nu node/engine/restore_test.nu
#
# restore.nu's pure parts: what a restore must have back, and the recovery Cluster made from the live
# one. The drill itself needs a cluster and a bucket: it runs on adoption of each app (README.md).

use std/assert
use restore.nu [mismatch parse-counts consistent archived recovery-cluster restore-to lake-refusal]

def main [] {
	print "Running node restore tests...\n"
	test_a_missing_empty_table_fails
	test_a_missing_table_with_rows_fails
	test_equal_counts_pass
	test_an_extra_row_fails
	test_a_table_only_after_fails
	test_nothing_counted_fails
	test_counts_carry_the_wal_position
	test_a_busy_database_is_retried_then_refused
	test_a_segment_is_archived_when_the_archiver_is_at_or_past_it
	test_recovery_cluster_reads_the_store_and_writes_none
	test_recovery_to_a_moment
	test_recovery_to_a_wal_position
	test_restore_refuses_the_namespace_the_database_lives_in
	test_restore_of_an_app_that_runs_events_needs_drop_lake
	test_restore_of_an_events_app_refuses_before_any_write_and_drops_the_lake_last
	print "\nAll node restore tests passed."
}

def test_a_missing_empty_table_fails [] {
	print "test a table that held no rows and did not come back fails..."
	let before = [{table: "public.a", rows: 10} {table: "public.c", rows: 0}]
	assert equal (mismatch $before [{table: "public.a", rows: 10}]) ["public.c: 0 rows at the recovery point, table missing after the restore"]
}

def test_a_missing_table_with_rows_fails [] {
	print "test a table that held rows and did not come back fails..."
	let before = [{table: "public.a", rows: 10} {table: "public.b", rows: 5}]
	assert equal (mismatch $before [{table: "public.a", rows: 10}]) ["public.b: 5 rows at the recovery point, table missing after the restore"]
}

def test_equal_counts_pass [] {
	print "test equal counts, empty tables included, pass..."
	let t = [{table: "public.a", rows: 10} {table: "public.c", rows: 0}]
	assert equal (mismatch $t $t) []
}

def test_an_extra_row_fails [] {
	print "test a table with more rows than at the recovery point fails, and so does one with fewer..."
	let before = [{table: "public.a", rows: 10} {table: "public.b", rows: 5}]
	assert equal (mismatch $before [{table: "public.a", rows: 11} {table: "public.b", rows: 4}]) ["public.a: 10 rows at the recovery point, 11 restored" "public.b: 5 rows at the recovery point, 4 restored"]
}

def test_a_table_only_after_fails [] {
	print "test a table that came back but was not in the database at the recovery point fails, even an empty one..."
	assert equal (mismatch [{table: "public.a", rows: 1}] [{table: "public.a", rows: 1} {table: "public.z", rows: 0}]) ["public.z: not in the database at the recovery point, 0 rows restored"]
}

def test_nothing_counted_fails [] {
	print "test a drill that counted no table fails, whatever came back..."
	assert (mismatch [] [] | is-not-empty) "zero on both sides is not a pass"
	assert (mismatch [] [{table: "public.a", rows: 1}] | is-not-empty)
}

def test_counts_carry_the_wal_position [] {
	print "test the counts transaction's output gives the WAL position and the sorted tables, and a retry gives nothing..."
	let r = (parse-counts "lsn 0/5000060\npublic.b 5\npublic.a 0\n")
	assert equal $r {lsn: "0/5000060", rows: [{table: "public.a", rows: 0} {table: "public.b", rows: 5}]}
	assert equal (parse-counts "retry\n") null
}

def test_a_busy_database_is_retried_then_refused [] {
	print "test the count is tried again until one try answers, and a database that never rests is refused..."
	# the closure cannot keep a count, so the tries are counted on a file
	let f = (mktemp -t consistent.XXXXXX)
	"0" | save -f $f
	let r = (consistent --wait 0sec --tries 5 {|| let n = ((open $f | into int) + 1); $n | save -f $f; if $n == 3 { {lsn: "0/3", rows: []} } })
	assert equal $r.lsn "0/3"
	assert equal (open $f | into int) 3 "it stopped at the first answer"
	"0" | save -f $f
	let msg = (try { consistent --wait 0sec --tries 4 {|| let n = ((open $f | into int) + 1); $n | save -f $f; null }; "no error" } catch {|e| $e.msg })
	assert ($msg | str contains "too busy") $msg
	assert equal (open $f | into int) 4 "it gave up after the tries"
	rm -f $f
}

def test_a_segment_is_archived_when_the_archiver_is_at_or_past_it [] {
	print "test a restore point's segment counts as archived only from the same timeline, at or after it..."
	let seg = "000000010000000000000009"
	assert (archived "000000010000000000000009" $seg)
	assert (archived "00000001000000000000000A" $seg)
	assert (not (archived "000000010000000000000008" $seg)) "an earlier segment"
	assert (not (archived "000000020000000000000009" $seg)) "another timeline"
	assert (not (archived "00000002.history" $seg)) "a history file"
	assert (not (archived "" $seg)) "nothing archived yet"
	assert (not (archived null $seg))
}

def live []: nothing -> record {
	{spec: {imageName: "reg/app-database:17@sha256:aa", postgresUID: 999, postgresGID: 999, storage: {size: "1Gi", storageClass: "local-path"}, instances: 3}}
}

def test_recovery_cluster_reads_the_store_and_writes_none [] {
	print "test the recovery Cluster keeps the image and storage, starts from the store and has no archiver..."
	let c = (recovery-cluster (live) "drill-db" "app-db" "app-backup")
	assert equal $c.metadata.name "drill-db"
	assert equal $c.spec.instances 1
	assert equal $c.spec.imageName "reg/app-database:17@sha256:aa"
	assert equal $c.spec.bootstrap.recovery {source: "origin"}
	assert equal $c.spec.externalClusters.0.plugin.parameters {barmanObjectName: "app-backup", serverName: "app-db"}
	assert ($c.spec | get -o plugins | is-empty) "it archives nothing"
}

def test_recovery_to_a_moment [] {
	print "test a target time becomes the recovery target..."
	let c = (recovery-cluster (live) "app-restore" "app-db" "app-backup" --target-time "2026-11-19T10:00:00Z")
	assert equal $c.spec.bootstrap.recovery.recoveryTarget.targetTime "2026-11-19T10:00:00Z"
}

# The fields of recoveryTarget in the CRD of CloudNativePG 1.30.1 (checked read-only against the live CRD): the repository holds no copy of it, so the list is fixed here.
const crd_recovery_target = [backupID exclusive targetImmediate targetLSN targetName targetTLI targetTime targetXID]

def test_recovery_to_a_wal_position [] {
	print "test a target LSN becomes an exclusive recovery target of the backup just taken, with only fields the CRD has..."
	let c = (recovery-cluster (live) "drill-db" "app-db" "app-backup" --target-lsn "0/5000060" --backup-id "20261122T100000")
	assert equal $c.spec.bootstrap.recovery {source: "origin", recoveryTarget: {targetLSN: "0/5000060", exclusive: true, backupID: "20261122T100000"}}
	let plain = (recovery-cluster (live) "drill-db" "app-db" "app-backup" --target-lsn "0/5000060")
	assert equal $plain.spec.bootstrap.recovery.recoveryTarget {targetLSN: "0/5000060", exclusive: true}
	let t = (recovery-cluster (live) "app-restore" "app-db" "app-backup" --target-time "2026-11-19T10:00:00Z")
	for cl in [$c $plain $t] {
		let unknown = ($cl.spec.bootstrap.recovery.recoveryTarget | columns | where {|f| $f not-in $crd_recovery_target })
		assert equal $unknown [] $"fields the CRD has not: ($unknown | str join ', ')"
	}
	let both = (try { recovery-cluster (live) "x" "app-db" "app-backup" --target-lsn "0/5000060" --target-time "2026-11-19T10:00:00Z"; "no error" } catch {|e| $e.msg })
	assert ($both | str contains "one target") $both
	let lone = (try { recovery-cluster (live) "x" "app-db" "app-backup" --backup-id "b"; "no error" } catch {|e| $e.msg })
	assert ($lone | str contains "--target-lsn") $lone
}

def test_restore_refuses_the_namespace_the_database_lives_in [] {
	print "test restore into the namespace of the live database is refused..."
	let msg = (try { restore-to app aprende aprende; "no error" } catch {|e| $e.msg })
	assert ($msg | str contains "restore into another") $msg
}

def test_restore_of_an_app_that_runs_events_needs_drop_lake [] {
	print "test a restore of an app that runs events is refused unless the restored lake database is to be dropped..."
	let msg = (lake-refusal app true false)
	assert ($msg | str contains "the lake's files are on the volume app-lake, which the backups do not hold") $msg
	assert ($msg | str contains "--drop-lake") $msg
	assert equal (lake-refusal app true true) null "asked to drop it, it is restored"
	assert equal (lake-refusal app false false) null "an app that runs no events has no lake"
}

# A kubectl that logs its arguments and answers what a restore reads: the live Deployment of the lake writer when `lake_deployment` exists, the source Cluster (its managed roles
# naming `lake` when `lake_role` exists), the recovery Cluster ready.
def fake-world []: nothing -> string {
	let d = (mktemp -d -t node-restore.XXXXXX | str trim)
	r#'
#!/bin/sh
d="$(dirname "$0")"
echo "$*" >> "$d/calls.log"
case "$*" in
  *"get deployment"*) [ -f "$d/lake_deployment" ] && echo deployment.apps/app-lake ;;
  *"get cluster app-db"*"-o json"*)
    if [ -f "$d/lake_role" ]; then roles='[{"name":"authenticator"},{"name":"lake"}]'; else roles='[{"name":"authenticator"}]'; fi
    printf '{"spec":{"imageName":"i","postgresUID":999,"postgresGID":999,"storage":{"size":"1Gi","storageClass":"local-path"},"managed":{"roles":%s}}}' "$roles" ;;
  *"get objectstore"*) echo '{"apiVersion":"barmancloud.cnpg.io/v1","kind":"ObjectStore","metadata":{"name":"app-backup"},"spec":{"configuration":{"s3Credentials":{"accessKeyId":{"name":"creds"}}}}}' ;;
  *"get secret"*) echo '{"apiVersion":"v1","kind":"Secret","type":"Opaque","data":{},"metadata":{"name":"creds"}}' ;;
  *"jsonpath"*readyInstances*) echo 1 ;;
esac
exit 0
'# | str trim --left | save -f ($d | path join kubectl)
	^chmod +x ($d | path join kubectl)
	$d
}

def restore-in [d: string, --drop-lake]: nothing -> record {
	let nu_path = ([$d] | append $env.PATH)
	with-env {PATH: $nu_path} {
		^$nu.current-exe --no-config-file -c $"use restore.nu [restore-to]; restore-to app prod scratch (if $drop_lake { '--drop-lake' } else { '' })" | complete
	}
}

def test_restore_of_an_events_app_refuses_before_any_write_and_drops_the_lake_last [] {
	print "test an events app (its lake Deployment, or the Cluster's lake role) is refused without --drop-lake before any write, and with it the lake is dropped in the target namespace once the recovery Cluster is ready..."
	for signal in [lake_deployment lake_role] {
		let d = (fake-world)
		"" | save -f ($d | path join $signal)
		let r = (do { cd ($env.FILE_PWD); restore-in $d })
		assert ($r.exit_code != 0) "refused"
		assert ($r.stderr | str contains "--drop-lake") $r.stderr
		let log = (open --raw ($d | path join calls.log) | lines)
		assert (not ($log | any {|l| $l | str contains "apply" })) $"nothing was written: ($log | str join '; ')"
		rm -f ($d | path join calls.log)
		let ok = (do { cd ($env.FILE_PWD); restore-in $d --drop-lake })
		assert equal $ok.exit_code 0 $"($ok.stdout)($ok.stderr)"
		let log = (open --raw ($d | path join calls.log) | lines)
		let at = {|pat| $log | enumerate | where {|e| $e.item =~ $pat } | get index }
		assert ((do $at "apply") | is-not-empty) "the store and the recovery Cluster are applied"
		let first_write = (do $at "apply" | first)
		let ready = (do $at "readyInstances" | first)
		let drop = (do $at "exec app-restore-1" | first)
		assert ($first_write < $ready) "the recovery Cluster is applied before it is waited for"
		assert ($ready < $drop) "the drop waits for the recovery Cluster"
		assert (($log | get $drop) =~ "-n scratch exec app-restore-1 -c postgres -- psql -U postgres -XAtc DROP DATABASE IF EXISTS lake") "the drop runs in the --to namespace"
		rm -rf $d
	}
	# an app with neither signal restores as before, and drops nothing
	let d = (fake-world)
	let plain = (do { cd ($env.FILE_PWD); restore-in $d })
	assert equal $plain.exit_code 0 $"($plain.stdout)($plain.stderr)"
	assert (not (open --raw ($d | path join calls.log) | str contains "exec")) "nothing dropped"
	rm -rf $d
}
