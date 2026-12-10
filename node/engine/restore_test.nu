#!/usr/bin/env nu
# Run with: nu node/engine/restore_test.nu
#
# restore.nu's pure parts: what a restore must have back, and the recovery Cluster made from the live
# one. The drill itself needs a cluster and a bucket: it runs on adoption of each app (README.md).

use std/assert
use restore.nu [shortfall recovery-cluster restore-to lake-refusal]

def main [] {
	print "Running node restore tests...\n"
	test_shortfall_names_the_tables_with_fewer_rows
	test_recovery_cluster_reads_the_store_and_writes_none
	test_recovery_to_a_moment
	test_restore_refuses_the_namespace_the_database_lives_in
	test_restore_of_an_app_that_runs_events_needs_drop_lake
	test_restore_of_an_events_app_refuses_before_any_write_and_drops_the_lake_last
	print "\nAll node restore tests passed."
}

def test_shortfall_names_the_tables_with_fewer_rows [] {
	print "test a table with fewer rows after the restore is named, one with more is not..."
	let before = [{table: "public.a", rows: 10} {table: "public.b", rows: 5} {table: "public.c", rows: 0}]
	let after = [{table: "public.a", rows: 10} {table: "public.b", rows: 3}]
	assert equal (shortfall $before $after) ["public.b: 5 at the backup, 3 restored"]
	assert equal (shortfall $before ($after | append {table: "public.b", rows: 9} | where rows != 3)) []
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
