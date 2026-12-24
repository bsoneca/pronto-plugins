#!/usr/bin/env nu
# Run with: nu node/engine/restore_test.nu
#
# restore.nu's pure parts: what a restore must have back, and the recovery Cluster made from the live
# one. The drill itself needs a cluster and a bucket: it runs on adoption of each app (README.md).

use std/assert
use restore.nu [bootstrap-of wait-backup mismatch-databases refuse-options source-secrets origin-folder find-store barman-plugin mismatch parse-counts consistent archived recovery-cluster restore-to lake-refusal agree flat store-kind store-secret google-wiring recovery-name given-point]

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
	test_the_drill_takes_the_backup_then_the_counts_then_restores_to_that_position
	test_restore_of_an_app_that_runs_events_needs_drop_lake
	test_restore_of_an_events_app_refuses_before_any_write_and_drops_the_lake_last
	test_every_database_is_counted_at_one_position
	test_a_database_that_did_not_come_back_is_a_difference
	test_a_store_signs_in_with_s3_a_key_or_the_pods_token
	test_the_drill_reads_as_the_restore_login_and_the_restore_as_the_databases_own
	test_a_restored_database_archives_to_a_new_folder_with_the_wiring_and_the_roles
	test_the_restored_names_are_the_ones_the_sign_in_rule_admits
	test_a_named_backup_needs_its_position_and_its_counts
	test_a_drill_of_a_named_backup_writes_nothing_to_the_live_database
	test_a_keyless_drill_reads_as_backup_restore_and_copies_no_key
	test_a_keyless_restore_signs_in_as_the_databases_login_and_archives_to_a_new_folder
	test_a_table_name_with_spaces_is_counted_with_its_own_rows
	test_a_database_with_no_tables_cannot_vanish
	test_a_database_that_refuses_connections_is_said_not_skipped_silently
	test_a_source_with_no_storage_class_is_restored_and_drilled
	test_a_source_that_cannot_be_built_fails_before_any_write
	test_a_second_restore_is_refused_before_any_write
	test_the_restore_carries_what_the_app_signs_in_with
	test_the_drill_pod_is_not_reconciled
	test_the_folder_and_the_store_are_the_plugins
	test_a_verb_refuses_the_options_of_the_other
	test_the_restore_reads_what_a_restored_cluster_archives_to
	test_the_verbs_refuse_each_others_options_from_the_command_line
	test_a_drill_has_none_of_productions_logins
	test_a_source_bootstrapped_by_a_recovery_is_restored_with_its_database_and_secret
	test_counts_cut_short_fail_the_drill_on_either_side
	test_a_backup_is_waited_for_an_hour_at_most
	test_a_restore_that_fails_before_its_cluster_exists_undoes_only_what_it_made
	test_a_restore_that_stops_after_its_cluster_exists_says_what_remains
	test_a_store_is_found_and_never_guessed_from_a_failed_read
	test_a_database_that_refuses_connections_and_is_lost_fails_the_drill
	test_a_stored_key_store_with_the_token_pieces_gets_them_in_the_recovery_cluster
	test_an_unrelated_projected_volume_is_not_a_token
	test_the_default_pod_token_volume_is_not_the_google_one
	test_a_cluster_create_of_unknown_outcome_deletes_nothing
	test_the_steps_after_a_made_backup_are_not_the_ones_before_it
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

# What the counts script prints: the position, one JSON line per table, `end`.
def count-out [lsn: string, tables: list]: nothing -> string {
	([$lsn] | append ($tables | each {|t| $t | to json -r }) | append "end" | str join "\n") + "\n"
}

def test_counts_carry_the_wal_position [] {
	print "test the counts transaction's output gives the WAL position and the sorted tables, and a retry gives nothing..."
	let r = (parse-counts (count-out "lsn 0/5000060" [{table: "public.b", rows: 5} {table: "public.a", rows: 0}]))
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
	assert (archived "000000010000000000000009.00000028.backup" $seg) "a backup label file of that segment"
	assert (not (archived "000000010000000000000008.00000028.backup" $seg)) "a backup label of an earlier one"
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
# nu hands a `--wrapped` command's quotes on to kubectl, which prints the quotes back: a quoted jsonpath is what the real one would answer wrongly
case "$*" in *"jsonpath='"*) echo "jsonpath with quotes: $*" >&2; exit 9 ;; esac
n=$(wc -l < "$d/calls.log" | tr -d ' ')
case "$*" in *" apply "*|"apply "*|*" create "*|"create "*) cat > "$d/stdin.$n" ;; esac
case "$*" in *"exec app-restore-1"*) [ -f "$d/dropfail" ] && { echo "connection refused" >&2; exit 1; } ;; esac
case "$*" in *"-n scratch get"*"-o name"*) [ -f "$d/scratcherr" ] && { echo "Unable to connect to the server" >&2; exit 1; } ;; esac
case "$*" in *" create "*|"create "*)
  if [ -f "$d/failcluster" ] && grep -Eq '"kind": ?"Cluster"' "$d/stdin.$n"; then if [ -f "$d/clusterunknown" ]; then echo "etcdserver: request timed out" >&2; else echo "Error from server (Invalid): admission webhook refused" >&2; fi; exit 1; fi
  if [ -f "$d/racestore" ] && grep -Eq '"kind": ?"ObjectStore"' "$d/stdin.$n"; then echo "Error from server (AlreadyExists): objectstores already exists" >&2; exit 1; fi
  if [ -f "$d/failsecret" ] && grep -Eq '"name": ?"lake-pw"' "$d/stdin.$n"; then echo "Error from server (AlreadyExists): secrets \"lake-pw\" already exists" >&2; exit 1; fi ;; esac
case "$*" in
  *"-n scratch get cluster/app-restore"*"-o name"*)
    created=no; grep -q ' create ' "$d/calls.log" && created=yes
    if [ "$created" = yes ] && [ -f "$d/lateerr" ]; then echo "Unable to connect to the server" >&2; exit 1; fi
    if [ -f "$d/rerun" ] || { [ -f "$d/winner" ] && [ "$created" = yes ]; }; then echo cluster.postgresql.cnpg.io/app-restore; fi; exit 0 ;;
  *"-o jsonpath={.metadata.uid}"*) if [ -f "$d/uidchanged" ]; then echo replaced; else echo uid-1; fi; exit 0 ;;
  *" create "*"-o json"*) echo '{"metadata":{"uid":"uid-1"}}'; exit 0 ;;
  *"-n scratch get backup/app-restore-first"*"-o name"*) [ -f "$d/rerun" ] && echo backup.postgresql.cnpg.io/app-restore-first; exit 0 ;;
  *"-n scratch get"*"-o name"*) exit 0 ;;
  *"get objectstore/"*"-o name"*)
    [ -f "$d/neterr" ] && { echo "Unable to connect to the server" >&2; exit 1; }
    name=$(echo "$*" | sed 's/.*get objectstore\/\([^ ]*\).*/\1/')
    if [ -f "$d/stores" ]; then grep -qx "$name" "$d/stores" && echo "objectstore.barmancloud.cnpg.io/$name"; exit 0; fi
    [ "$name" = app-backup ] && echo "objectstore.barmancloud.cnpg.io/$name"; exit 0 ;;
  *"get deployment"*) [ -f "$d/lake_deployment" ] && echo deployment.apps/app-lake ;;
  *"get cluster app-db"*"-o json"*)
    if [ -f "$d/cluster.json" ]; then cat "$d/cluster.json"; exit 0; fi
    if [ -f "$d/lake_role" ]; then roles='[{"name":"authenticator"},{"name":"lake","passwordSecret":{"name":"lake-pw"}}]'; else roles='[{"name":"authenticator"}]'; fi
    k=''
    { [ -f "$d/keyless" ] || [ -f "$d/keytoken" ]; } && k=',"projectedVolumeTemplate":{"sources":[{"serviceAccountToken":{"path":"token","audience":"p","expirationSeconds":3600}},{"configMap":{"name":"app-backup-google","items":[{"key":"credentials.json","path":"credentials.json"}]}}]},"env":[{"name":"GOOGLE_APPLICATION_CREDENTIALS","value":"/projected/credentials.json"},{"name":"GOOGLE_CLOUD_PROJECT","value":"proj"}]'
    printf '{"spec":{"imageName":"i","postgresUID":999,"postgresGID":999,"storage":{"size":"1Gi","storageClass":"local-path"},"managed":{"roles":%s}%s}}' "$roles" "$k" ;;
  *"get objectstore"*)
    if [ -f "$d/stores" ]; then name=$(echo "$*" | sed 's/.*get objectstore \([^ ]*\).*/\1/'); grep -qx "$name" "$d/stores" || exit 1; echo "{\"apiVersion\":\"barmancloud.cnpg.io/v1\",\"kind\":\"ObjectStore\",\"metadata\":{\"name\":\"$name\"},\"spec\":{\"configuration\":{\"s3Credentials\":{\"accessKeyId\":{\"name\":\"creds\"}}}}}"; exit 0; fi
    case "$*" in *"get objectstore app-backup"*) ;; *) exit 1 ;; esac
    if [ -f "$d/keytoken" ]; then echo '{"apiVersion":"barmancloud.cnpg.io/v1","kind":"ObjectStore","metadata":{"name":"app-backup"},"spec":{"retentionPolicy":"21d","configuration":{"destinationPath":"gs://b/app","googleCredentials":{"applicationCredentials":{"name":"app-backup-gcs","key":"credentials.json"}}}}}'
    elif [ -f "$d/keyless" ]; then echo '{"apiVersion":"barmancloud.cnpg.io/v1","kind":"ObjectStore","metadata":{"name":"app-backup"},"spec":{"retentionPolicy":"30d","configuration":{"destinationPath":"gs://b/app","googleCredentials":{"gkeEnvironment":true}}}}'
    else echo '{"apiVersion":"barmancloud.cnpg.io/v1","kind":"ObjectStore","metadata":{"name":"app-backup"},"spec":{"configuration":{"s3Credentials":{"accessKeyId":{"name":"creds"}}}}}'; fi ;;
  *"get configmap"*) echo '{"apiVersion":"v1","kind":"ConfigMap","metadata":{"name":"app-backup-google"},"data":{"credentials.json":"{\"type\":\"external_account\",\"audience\":\"//iam.googleapis.com/projects/1/locations/global/workloadIdentityPools/p/providers/q\",\"service_account_impersonation_url\":\"https://iamcredentials.googleapis.com/v1/projects/-/serviceAccounts/backup-app@proj.iam.gserviceaccount.com:generateAccessToken\"}"}}' ;;
  *"get backup"*phase*) if [ -f "$d/backup_running" ]; then printf running; else printf completed; fi ;;
  *"get secret"*) name=$(echo "$*" | sed 's/.*get secret \([^ ]*\).*/\1/'); case "$*" in *"get secret app-backup-gcs"*) name=creds ;; esac; echo "{\"apiVersion\":\"v1\",\"kind\":\"Secret\",\"type\":\"Opaque\",\"data\":{},\"metadata\":{\"name\":\"$name\"}}" ;;
  *"jsonpath"*readyInstances*) if [ -f "$d/notready" ]; then echo 0; else echo 1; fi ;;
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
		assert (not ($log | any {|l| $l | str contains " create " })) $"nothing was written: ($log | str join '; ')"
		rm -f ($d | path join calls.log)
		let ok = (do { cd ($env.FILE_PWD); restore-in $d --drop-lake })
		assert equal $ok.exit_code 0 $"($ok.stdout)($ok.stderr)"
		let log = (open --raw ($d | path join calls.log) | lines)
		let at = {|pat| $log | enumerate | where {|e| $e.item =~ $pat } | get index }
		assert ((do $at " create ") | is-not-empty) "the store and the recovery Cluster are made"
		let first_write = (do $at " create " | first)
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

# A kubectl that answers what a drill reads, logging each call (and the stdin of an apply or an exec -i, in stdin.<n>).
def fake-drill-world []: nothing -> string {
	let d = (mktemp -d -t node-drill.XXXXXX | str trim)
	r#'
#!/bin/sh
d="$(dirname "$0")"
echo "$*" >> "$d/calls.log"
# nu hands a `--wrapped` command's quotes on to kubectl, which prints the quotes back: a quoted jsonpath is what the real one would answer wrongly
case "$*" in *"jsonpath='"*) echo "jsonpath with quotes: $*" >&2; exit 9 ;; esac
n=$(wc -l < "$d/calls.log" | tr -d ' ')
case "$*" in *" apply "*|"apply "*|*" create "*|"create "*|*"exec -i app-db-1"*|*"exec -i drill-db-1"*) cat > "$d/stdin.$n" ;; esac
case "$*" in
  *"get namespace"*) exit 1 ;;
  *pg_size_pretty*) echo 8MB ;;
  *datname*) printf '{"name":"app","allow":true}\n{"name":"other","allow":true}\n'; [ -f "$d/skipdb" ] && printf '{"name":"locked","allow":false}\n'; exit 0 ;;
  *readyInstances*) echo 1 ;;
  *"get backup"*phase*) printf completed ;;
  *"get backup"*backupId*) echo b1 ;;
  *"exec -i app-db-1"*) printf 'lsn 0/5000060\n{"table":"public.a","rows":3}\n{"table":"public.e","rows":0}\n'; [ -f "$d/noend_live" ] || ! grep -q 'echo end' "$d/stdin.$n" || echo end ;;
  *"exec -i drill-db-1"*) printf '{"table":"public.a","rows":3}\n{"table":"public.e","rows":0}\n'; [ -f "$d/noend_drill" ] || ! grep -q 'echo end' "$d/stdin.$n" || echo end ;;
  *"get objectstore/"*"-o name"*)
    name=$(echo "$*" | sed 's/.*get objectstore\/\([^ ]*\).*/\1/')
    [ "$name" = app-backup ] && echo "objectstore.barmancloud.cnpg.io/$name"; exit 0 ;;
  *pg_walfile_name*) echo 000000010000000000000005 ;;
  *last_archived_wal*) echo 000000010000000000000005 ;;
  *"get objectstore"*)
    if [ -f "$d/stores" ]; then name=$(echo "$*" | sed 's/.*get objectstore \([^ ]*\).*/\1/'); grep -qx "$name" "$d/stores" || exit 1; echo "{\"apiVersion\":\"barmancloud.cnpg.io/v1\",\"kind\":\"ObjectStore\",\"metadata\":{\"name\":\"$name\"},\"spec\":{\"configuration\":{\"s3Credentials\":{\"accessKeyId\":{\"name\":\"creds\"}}}}}"; exit 0; fi
    case "$*" in *"get objectstore app-backup"*) ;; *) exit 1 ;; esac
    if [ -f "$d/keytoken" ]; then echo '{"apiVersion":"barmancloud.cnpg.io/v1","kind":"ObjectStore","metadata":{"name":"app-backup"},"spec":{"retentionPolicy":"21d","configuration":{"destinationPath":"gs://b/app","googleCredentials":{"applicationCredentials":{"name":"app-backup-gcs","key":"credentials.json"}}}}}'
    elif [ -f "$d/keyless" ]; then echo '{"apiVersion":"barmancloud.cnpg.io/v1","kind":"ObjectStore","metadata":{"name":"app-backup"},"spec":{"retentionPolicy":"30d","configuration":{"destinationPath":"gs://b/app","googleCredentials":{"gkeEnvironment":true}}}}'
    else echo '{"apiVersion":"barmancloud.cnpg.io/v1","kind":"ObjectStore","metadata":{"name":"app-backup"},"spec":{"configuration":{"s3Credentials":{"accessKeyId":{"name":"creds"}}}}}'; fi ;;
  *"get configmap"*) echo '{"apiVersion":"v1","kind":"ConfigMap","metadata":{"name":"app-backup-google"},"data":{"credentials.json":"{\"type\":\"external_account\",\"audience\":\"//iam.googleapis.com/projects/1/locations/global/workloadIdentityPools/p/providers/q\",\"service_account_impersonation_url\":\"https://iamcredentials.googleapis.com/v1/projects/-/serviceAccounts/backup-app@proj.iam.gserviceaccount.com:generateAccessToken\"}"}}' ;;
  *"get backup"*phase*) printf completed ;;
  *"get secret"*) name=$(echo "$*" | sed 's/.*get secret \([^ ]*\).*/\1/'); case "$*" in *"get secret app-backup-gcs"*) name=creds ;; esac; echo "{\"apiVersion\":\"v1\",\"kind\":\"Secret\",\"type\":\"Opaque\",\"data\":{},\"metadata\":{\"name\":\"$name\"}}" ;;
  *"get cluster app-db"*)
    if [ -f "$d/cluster.json" ]; then cat "$d/cluster.json"; exit 0; fi
    k=''
    { [ -f "$d/keyless" ] || [ -f "$d/keytoken" ]; } && k=',"projectedVolumeTemplate":{"sources":[{"serviceAccountToken":{"path":"token","audience":"p","expirationSeconds":3600}},{"configMap":{"name":"app-backup-google","items":[{"key":"credentials.json","path":"credentials.json"}]}}]},"env":[{"name":"GOOGLE_APPLICATION_CREDENTIALS","value":"/projected/credentials.json"},{"name":"GOOGLE_CLOUD_PROJECT","value":"proj"}]'
    printf '{"status":{"currentPrimary":"app-db-1"},"spec":{"imageName":"i","postgresUID":999,"postgresGID":999,"storage":{"size":"1Gi","storageClass":"local-path"}%s}}' "$k" ;;
esac
exit 0
'# | str trim --left | save -f ($d | path join kubectl)
	^chmod +x ($d | path join kubectl)
	$d
}

def test_the_drill_takes_the_backup_then_the_counts_then_restores_to_that_position [] {
	print "test the drill's calls are in order: backup, counts and WAL position, restore point, switch, archive, then the recovery Cluster to that position..."
	let d = (fake-drill-world)
	let r = (with-env {PATH: ([$d] | append $env.PATH)} {
		cd ($env.FILE_PWD)
		^$nu.current-exe --no-config-file -c "use restore.nu [drill]; drill app prod" | complete
	})
	assert equal $r.exit_code 0 $"($r.stdout)($r.stderr)"
	assert ($r.stdout | str contains "has exactly the rows it had at 0/5000060") $r.stdout
	assert ($r.stdout | str contains "tables: 4") "two databases of two tables each were counted"
	let log = (open --raw ($d | path join calls.log) | lines)
	let at = {|pat| $log | enumerate | where {|e| $e.item =~ $pat } | get index | get -o 0 }
	let backup = (do $at "^apply -f -")
	let counted = (do $at "exec -i app-db-1")
	let point = (do $at "pg_walfile_name")
	let switch = (do $at "pg_switch_wal")
	let archive = (do $at "last_archived_wal")
	let recovery = ($log | enumerate | where {|e| $e.item =~ "^-n restore-drill create -f -" } | last | get index)
	assert ($backup < $counted) "the counts are taken after the backup"
	assert ($log | where {|l| $l =~ "exec -i" } | all {|l| $l =~ "env PGCLIENTENCODING=UTF8 psql" }) "the counting psql reads names as UTF-8"
	assert (($log | get $backup) =~ "apply") "the backup is applied"
	assert ($counted < $point and $point < $switch and $switch < $archive and $archive < $recovery) $"order: ($log | str join '; ')"
	let applied = (open --raw ($d | path join $"stdin.($recovery + 1)") | from json)
	assert equal $applied.kind "Cluster"
	assert equal $applied.spec.bootstrap.recovery.recoveryTarget {targetLSN: "0/5000060", exclusive: true, backupID: "b1"}
	assert (($log | get $point) | str contains "pg_create_restore_point('drill') - 1") "the segment is the one before the point's end"
	rm -rf $d
}

def test_every_database_is_counted_at_one_position [] {
	print "test the databases' counts are accepted only when every one was read at the same WAL position, and then carry their database's name..."
	let a = {lsn: "0/5000060", rows: [{table: "public.t", rows: 3}]}
	let b = {lsn: "0/5000060", rows: [{table: "public.t", rows: 7} {table: "audit.log", rows: 0}]}
	let ok = (agree [{db: "app", answer: $a} {db: "umami", answer: $b}])
	assert equal $ok.lsn "0/5000060"
	assert equal $ok.databases ["app" "umami"] "the databases are listed, tables or not"
	assert equal $ok.rows [{table: "app/public.t", rows: 3} {table: "umami/audit.log", rows: 0} {table: "umami/public.t", rows: 7}]
	assert equal (agree [{db: "app", answer: $a} {db: "umami", answer: ($b | update lsn "0/5000098")}]) null "a position that moved between two databases is a write in between"
	assert equal (agree [{db: "app", answer: $a} {db: "umami", answer: null}]) null "one database that answered retry makes the night a retry"
	assert equal (agree []) null "a cluster with no database has nothing to accept"
}

def test_a_database_that_did_not_come_back_is_a_difference [] {
	print "test a whole database missing after the restore is reported table by table, even when the first database is fine..."
	let before = ((flat app [{table: "public.t", rows: 3}]) | append (flat umami [{table: "public.v", rows: 9}]))
	let after = (flat app [{table: "public.t", rows: 3}])
	assert equal (mismatch $before $after) ["umami/public.v: 9 rows at the recovery point, table missing after the restore"]
}

def test_a_store_signs_in_with_s3_a_key_or_the_pods_token [] {
	print "test a store's kind and its Secret: S3 and a stored key name one, a keyless store names none, and a store with no credentials is refused..."
	let s3 = {spec: {configuration: {s3Credentials: {accessKeyId: {name: "s3-creds"}}}}}
	let key = {spec: {configuration: {googleCredentials: {applicationCredentials: {name: "app-backup-gcs", key: "credentials.json"}}}}}
	let keyless = {spec: {configuration: {googleCredentials: {gkeEnvironment: true}}}}
	assert equal [(store-kind $s3) (store-kind $key) (store-kind $keyless)] [s3 key keyless]
	assert equal [(store-secret $s3) (store-secret $key) (store-secret $keyless)] ["s3-creds" "app-backup-gcs" null]
	let none = (try { store-kind {spec: {configuration: {destinationPath: "gs://b/p"}}}; "no error" } catch {|e| $e.msg })
	assert ($none | str contains "no credentials") $none
}

def keyless-cluster []: nothing -> record {
	(live) | merge deep {spec: {
		projectedVolumeTemplate: {sources: [{serviceAccountToken: {path: "token", audience: "backup-contabo", expirationSeconds: 3600}} {configMap: {name: "app-backup-google", items: [{key: "credentials.json", path: "credentials.json"}]}}]}
		env: [{name: "GOOGLE_APPLICATION_CREDENTIALS", value: "/projected/credentials.json"} {name: "GOOGLE_CLOUD_PROJECT", value: "proj"} {name: "OTHER", value: "x"}]
	}}
}

def credential-file []: nothing -> record {
	{data: {"credentials.json": ({type: "external_account", audience: "//iam.googleapis.com/projects/1/locations/global/workloadIdentityPools/backup-contabo/providers/node-k3s", service_account_impersonation_url: "https://iamcredentials.googleapis.com/v1/projects/-/serviceAccounts/backup-identity@proj.iam.gserviceaccount.com:generateAccessToken"} | to json)}}
}

def test_the_drill_reads_as_the_restore_login_and_the_restore_as_the_databases_own [] {
	print "test the credential file keeps the database's own login for a restore and trades the token for backup-restore (read only) for a drill, and only that line changes..."
	let own = (google-wiring (keyless-cluster) (credential-file))
	let drill = (google-wiring (keyless-cluster) (credential-file) --account backup-restore)
	let own_file = ($own.configmap.data."credentials.json" | from json)
	let drill_file = ($drill.configmap.data."credentials.json" | from json)
	assert ($own_file.service_account_impersonation_url | str contains "serviceAccounts/backup-identity@proj.iam.gserviceaccount.com:generateAccessToken")
	assert ($drill_file.service_account_impersonation_url | str contains "serviceAccounts/backup-restore@proj.iam.gserviceaccount.com:generateAccessToken")
	assert equal ($drill_file | reject service_account_impersonation_url) ($own_file | reject service_account_impersonation_url)
	assert equal $drill.configmap.metadata.name "app-backup-google"
	assert equal ($drill.env | get name) [GOOGLE_APPLICATION_CREDENTIALS GOOGLE_CLOUD_PROJECT] "only the two variables the sign-in needs"
	assert equal $drill.projectedVolumeTemplate (keyless-cluster).spec.projectedVolumeTemplate
	let plain = (try { google-wiring (live) (credential-file); "no error" } catch {|e| $e.msg })
	assert ($plain | str contains "no keyless Google store's") $plain
}

def test_a_restored_database_archives_to_a_new_folder_with_the_wiring_and_the_roles [] {
	print "test a restored database has the plugin under a new serverName, the token volume, GOOGLE_CLOUD_PROJECT and the roles, and never the old folder..."
	let w = (google-wiring (keyless-cluster) (credential-file))
	let roles = [{name: "authenticator", passwordSecret: {name: "auth-pw"}}]
	let c = (recovery-cluster (live) "app-restore" "app-db" "app-backup" --google $w --archive-as "app-restore-20261224" --roles $roles)
	assert equal $c.spec.plugins [{name: "barman-cloud.cloudnative-pg.io", isWALArchiver: true, parameters: {barmanObjectName: "app-backup", serverName: "app-restore-20261224"}}]
	assert equal $c.spec.externalClusters.0.plugin.parameters.serverName "app-db" "it still reads the old folder"
	assert equal $c.spec.projectedVolumeTemplate $w.projectedVolumeTemplate
	assert equal ($c.spec.env | get name) [GOOGLE_APPLICATION_CREDENTIALS GOOGLE_CLOUD_PROJECT]
	assert equal $c.spec.managed.roles $roles
	let same = (try { recovery-cluster (live) "x" "app-db" "app-backup" --archive-as "app-db"; "no error" } catch {|e| $e.msg })
	assert ($same | str contains "never writes to the old path") $same
	let drill = (recovery-cluster (live) "drill-db" "app-db" "app-backup" --google $w)
	assert ($drill.spec | get -o plugins | is-empty) "a drill archives nothing"
	assert ($drill.spec | get -o managed | is-empty) "and has no roles"
}

def test_the_restored_names_are_the_ones_the_sign_in_rule_admits [] {
	print "test the restored cluster, and so its account, is named <app>-restore, as infra/gcp/backups.cue admits for each store..."
	# the stores' writers (`sa`) and the recovery subjects the rule holds (`system:serviceaccount:<store>-restore:<app>-restore`)
	for c in [
		{sa: "identity-broker-db", restored: "identity-broker-restore"}
		{sa: "billing-broker-db", restored: "billing-broker-restore"}
		{sa: "aprende-db", restored: "aprende-restore"}
		{sa: "brawl-chess-db", restored: "brawl-chess-restore"}
		{sa: "pronto-llm-db", restored: "pronto-llm-restore"}
		{sa: "studio-db", restored: "studio-restore"}
	] {
		assert equal (recovery-name $c.sa) $c.restored
	}
}

def test_a_named_backup_needs_its_position_and_its_counts [] {
	print "test a drill of a named backup takes the backup, the position and the counts together, and the counts must be those of that position..."
	let f = (mktemp -t counts.XXXXXX)
	{lsn: "0/5000060", databases: ["b" "a"], skipped: [], tables: [{table: "b/public.t", rows: 2} {table: "a/public.t", rows: 1}]} | to json | save -f $f
	assert equal (given-point "" "" "") null "none given: the drill takes its own"
	let p = (given-point "20261101T030000" "0/5000060" $f)
	assert equal $p {backup_id: "20261101T030000", lsn: "0/5000060", databases: ["a" "b"], skipped: [], rows: [{table: "a/public.t", rows: 1} {table: "b/public.t", rows: 2}]}
	for partial in [["20261101T030000" "0/5000060" ""] ["" "0/5000060" $f] ["20261101T030000" "" $f]] {
		let msg = (try { given-point $partial.0 $partial.1 $partial.2; "no error" } catch {|e| $e.msg })
		assert ($msg | str contains "together") $msg
	}
	let other = (try { given-point "20261101T030000" "0/6000000" $f; "no error" } catch {|e| $e.msg })
	assert ($other | str contains "not at 0/6000000") $other
	rm -f $f
}

# What the fake kubectl was given to apply: the JSON documents of its stdin.<n> files (the others are scripts for psql).
def applied [d: string]: nothing -> list {
	ls $d | where name =~ 'stdin\.' | get name | each {|f| open --raw $f } | where {|t| $t | str starts-with "{" } | each {|t| $t | from json }
}

def run-nu [d: string, code: string]: nothing -> record {
	with-env {PATH: ([$d] | append $env.PATH)} {
		cd ($env.FILE_PWD)
		^$nu.current-exe --no-config-file -c $code | complete
	}
}

def test_a_drill_of_a_named_backup_writes_nothing_to_the_live_database [] {
	print "test a drill of a named backup and position makes no backup, counts nothing and closes no WAL on the live database, and restores that backup to that position, comparing the saved counts..."
	let d = (fake-drill-world)
	let f = ($d | path join counts.json)
	{lsn: "0/5000060", databases: ["app" "other"], skipped: [], tables: [{table: "app/public.a", rows: 3} {table: "app/public.e", rows: 0} {table: "other/public.a", rows: 3} {table: "other/public.e", rows: 0}]} | to json | save -f $f
	let r = (run-nu $d $"use restore.nu [drill given-point]; drill app prod --named \(given-point 20261101T030000 0/5000060 ($f)\)")
	assert equal $r.exit_code 0 $"($r.stdout)($r.stderr)"
	let log = (open --raw ($d | path join calls.log) | lines)
	assert (not ($log | any {|l| $l =~ "kind\":\"Backup|pg_switch_wal|pg_create_restore_point|exec -i app-db-1" })) $"the live database was written or read for counts: ($log | str join '; ')"
	let recovery = ($log | enumerate | where {|e| $e.item =~ "^-n restore-drill create -f -" } | last | get index)
	let applied = (open --raw ($d | path join $"stdin.($recovery + 1)") | from json)
	assert equal $applied.spec.bootstrap.recovery.recoveryTarget {targetLSN: "0/5000060", exclusive: true, backupID: "20261101T030000"}
	# a saved count that the restore does not have fails the drill
	{lsn: "0/5000060", databases: ["app" "other"], skipped: [], tables: [{table: "app/public.a", rows: 4}]} | to json | save -f $f
	let bad = (run-nu $d $"use restore.nu [drill given-point]; drill app prod --named \(given-point 20261101T030000 0/5000060 ($f)\)")
	assert ($bad.exit_code != 0) "a difference fails"
	assert ($bad.stderr | str contains "app/public.a: 4 rows at the recovery point, 3 restored") $bad.stderr
	rm -rf $d
}

def test_a_keyless_drill_reads_as_backup_restore_and_copies_no_key [] {
	print "test a drill of a keyless Google store applies the credential file for backup-restore in the scratch namespace, gives the recovery Cluster the token volume, and copies no Secret..."
	let d = (fake-drill-world)
	"" | save -f ($d | path join keyless)
	let r = (run-nu $d "use restore.nu [drill]; drill app prod")
	assert equal $r.exit_code 0 $"($r.stdout)($r.stderr)"
	let log = (open --raw ($d | path join calls.log) | lines)
	assert (not ($log | any {|l| $l =~ "get secret" })) "a keyless store has no key to copy"
	let stdins = (applied $d)
	let cm = ($stdins | where kind == "ConfigMap" | first)
	assert (($cm.data."credentials.json" | from json).service_account_impersonation_url | str contains "serviceAccounts/backup-restore@proj.iam.gserviceaccount.com:") "the scratch cluster reads as backup-restore"
	let cluster = ($stdins | where kind == "Cluster" | last)
	assert equal ($cluster.spec.env | get name) [GOOGLE_APPLICATION_CREDENTIALS GOOGLE_CLOUD_PROJECT]
	assert equal ($cluster.spec.projectedVolumeTemplate.sources | length) 2
	assert ($cluster.spec | get -o plugins | is-empty) "a drill archives nothing"
	rm -rf $d
}

def test_a_keyless_restore_signs_in_as_the_databases_login_and_archives_to_a_new_folder [] {
	print "test a restore of a keyless Google store keeps the database's own login in the credential file, archives as a new serverName, copies the roles' Secrets and takes a base backup once ready..."
	let d = (fake-world)
	"" | save -f ($d | path join keyless)
	"" | save -f ($d | path join lake_role)
	let r = (run-nu $d "use restore.nu [restore-to]; restore-to app prod scratch --drop-lake --server-name app-restore-1")
	assert equal $r.exit_code 0 $"($r.stdout)($r.stderr)"
	let log = (open --raw ($d | path join calls.log) | lines)
	let stdins = (applied $d)
	let cm = ($stdins | where kind == "ConfigMap" | first)
	assert (($cm.data."credentials.json" | from json).service_account_impersonation_url | str contains "serviceAccounts/backup-app@proj.iam.gserviceaccount.com:") "the database's own login"
	let cluster = ($stdins | where kind == "Cluster" | first)
	assert equal $cluster.metadata.name "app-restore"
	assert equal $cluster.spec.plugins.0.parameters {barmanObjectName: "app-backup", serverName: "app-restore-1"}
	assert equal $cluster.spec.managed.roles.1.name "lake"
	assert equal ($cluster.spec.env | get name) [GOOGLE_APPLICATION_CREDENTIALS GOOGLE_CLOUD_PROJECT]
	assert ($log | any {|l| $l =~ "get secret lake-pw" }) "the role's Secret is copied"
	let ready = ($log | enumerate | where {|e| $e.item =~ "readyInstances" } | first | get index)
	let backup = ($stdins | where kind == "Backup" | first)
	assert equal $backup.spec.cluster.name "app-restore"
	let backup_at = ($log | enumerate | where {|e| $e.item =~ "^create -f -" } | last | get index)
	assert ($ready < $backup_at) "the base backup is taken once the restored database is ready"
	rm -rf $d
}

# A source Cluster as the emitters write it, with what a test changes merged in.
def src-cluster [extra: record = {}]: nothing -> record {
	{status: {currentPrimary: "app-db-1"}, spec: {imageName: "i", postgresUID: 999, postgresGID: 999, storage: {size: "1Gi", storageClass: "local-path"}, instances: 3}} | merge deep $extra
}

def test_a_table_name_with_spaces_is_counted_with_its_own_rows [] {
	print "test a table whose name holds spaces keeps its name and its own count, and a loss in it is seen..."
	let r = (parse-counts (count-out "lsn 0/5000060" [{table: "public.\"a 5 b\"", rows: 7} {table: "public.\"x 9\"", rows: 0} {table: "public.t", rows: 3}]))
	assert equal $r.lsn "0/5000060"
	assert equal $r.rows [{table: "public.\"a 5 b\"", rows: 7} {table: "public.\"x 9\"", rows: 0} {table: "public.t", rows: 3}]
	assert equal (mismatch $r.rows [{table: "public.\"a 5 b\"", rows: 5} {table: "public.\"x 9\"", rows: 0} {table: "public.t", rows: 3}]) ["public.\"a 5 b\": 7 rows at the recovery point, 5 restored"]
	let cut = (try { parse-counts "lsn 0/5000060\n{\"table\":\"public.a\",\"rows\":3}\n"; "no error" } catch {|e| $e.msg })
	assert ($cut | str contains "cut short") $cut
	let bad = (try { parse-counts "lsn 0/5000060\nnot a count line\nend\n"; "no error" } catch {|e| $e.msg })
	assert ($bad | str contains "no JSON") $bad
	# a table named like a control line stays a table: JSON keeps it on one line and one value
	let sly = (parse-counts (count-out "lsn 0/5000060" [{table: "lsn 0/1", rows: 2} {table: "end", rows: 1} {table: "a\nend", rows: 4}]))
	assert equal $sly.lsn "0/5000060"
	assert equal ($sly.rows | get table | sort) ["a\nend" "end" "lsn 0/1"]
}

def test_a_database_with_no_tables_cannot_vanish [] {
	print "test a database that held no table, and did not come back, is a difference of its own..."
	assert equal (mismatch-databases [app empty other] [app other]) ["database empty: at the recovery point, missing after the restore"]
	assert equal (mismatch-databases [app] [app extra]) ["database extra: not in the cluster at the recovery point, restored"]
	assert equal (mismatch-databases [app other] [other app]) []
	let d = (fake-drill-world)
	let f = ($d | path join counts.json)
	{lsn: "0/5000060", databases: ["app" "empty" "other"], skipped: [], tables: [{table: "app/public.a", rows: 3} {table: "app/public.e", rows: 0} {table: "other/public.a", rows: 3} {table: "other/public.e", rows: 0}]} | to json | save -f $f
	let r = (run-nu $d $"use restore.nu [drill given-point]; drill app prod --named \(given-point 20261101T030000 0/5000060 ($f)\)")
	assert ($r.exit_code != 0) "the restore has no database `empty`, and the drill must not pass"
	assert ((squash $r.stderr) | str contains "database empty: at the recovery point, missing after the restore") $r.stderr
	rm -rf $d
}

# an error nu draws in a box, as one line
def squash [t: string]: nothing -> string { $t | str replace -a -r '[|\n]' ' ' | str replace -a -r '\s+' ' ' | str replace -a -r '([a-z0-9])- ([a-z0-9])' '${1}-${2}' }

def test_a_database_that_refuses_connections_is_said_not_skipped_silently [] {
	print "test a database with datallowconn off is listed as not compared, in the drill's output..."
	let d = (fake-drill-world)
	"" | save -f ($d | path join skipdb)
	let r = (run-nu $d "use restore.nu [drill]; drill app prod")
	assert equal $r.exit_code 0 $"($r.stdout)($r.stderr)"
	assert ($r.stdout | str contains "NOT COMPARED: locked") $r.stdout
	rm -rf $d
}

def test_a_source_with_no_storage_class_is_restored_and_drilled [] {
	print "test a source whose storage names a size alone (identity, billing, analytics, errors) gives a recovery Cluster with that size and no class, for the drill and the restore..."
	let bare = (src-cluster | update spec.storage {size: "1Gi"})
	assert equal $bare.spec.storage {size: "1Gi"}
	assert equal (recovery-cluster $bare "x" "app-db" "app-backup").spec.storage {size: "1Gi"}
	for kind in [drill restore] {
		let d = if $kind == "drill" { fake-drill-world } else { fake-world }
		$bare | to json | save -f ($d | path join cluster.json)
		let r = if $kind == "drill" { run-nu $d "use restore.nu [drill]; drill app prod" } else { run-nu $d "use restore.nu [restore-to]; restore-to app prod scratch" }
		assert equal $r.exit_code 0 $"($kind): ($r.stdout)($r.stderr)"
		let made = (applied $d | where kind == "Cluster" | last)
		assert equal $made.spec.storage {size: "1Gi"}
		rm -rf $d
	}
}

def test_a_source_that_cannot_be_built_fails_before_any_write [] {
	print "test a source the recovery Cluster cannot be made from stops the drill before its base backup and the restore before its first copy..."
	let broken = (src-cluster | reject spec.storage)
	let d = (fake-drill-world)
	$broken | to json | save -f ($d | path join cluster.json)
	let r = (run-nu $d "use restore.nu [drill]; drill app prod")
	assert ($r.exit_code != 0)
	assert (not (open --raw ($d | path join calls.log) | str contains "apply")) "no base backup was taken"
	rm -rf $d
	let d = (fake-world)
	$broken | to json | save -f ($d | path join cluster.json)
	let r = (run-nu $d "use restore.nu [restore-to]; restore-to app prod scratch")
	assert ($r.exit_code != 0)
	assert (not (open --raw ($d | path join calls.log) | str contains " create ")) "nothing was written"
	rm -rf $d
}

def test_a_second_restore_is_refused_before_any_write [] {
	print "test a restore into a namespace that already holds the restored Cluster is refused before a write, even with --drop-lake, so the running database keeps its folder and its lake..."
	let d = (fake-world)
	"" | save -f ($d | path join rerun)
	"" | save -f ($d | path join lake_role)
	let r = (run-nu $d "use restore.nu [restore-to]; restore-to app prod scratch --drop-lake")
	assert ($r.exit_code != 0)
	assert ((squash $r.stderr) | str contains "cluster/app-restore, backup/app-restore-first already exist in scratch") $r.stderr
	let log = (open --raw ($d | path join calls.log) | lines)
	assert (not ($log | any {|l| $l =~ " create |apply|exec " })) $"nothing was written or dropped: ($log | str join '; ')"
	rm -rf $d
}

def test_the_restore_carries_what_the_app_signs_in_with [] {
	print "test the recovery Cluster has the application database, owner and Secret, the superuser setting and Secret, and the parameters, and their Secrets are copied..."
	let src = (src-cluster {spec: {enableSuperuserAccess: true, superuserSecret: {name: "su"}, postgresql: {parameters: {max_connections: "200"}}, bootstrap: {initdb: {database: "appdb", owner: "appuser", secret: {name: "app-pw"}}}, managed: {roles: [{name: "r", passwordSecret: {name: "r-pw"}}]}}})
	let c = (recovery-cluster $src "app-restore" "app-db" "app-backup")
	assert equal $c.spec.bootstrap.recovery {source: "origin", database: "appdb", owner: "appuser", secret: {name: "app-pw"}}
	assert equal $c.spec.enableSuperuserAccess true
	assert equal $c.spec.superuserSecret {name: "su"}
	assert equal $c.spec.postgresql {parameters: {max_connections: "200"}}
	assert equal (source-secrets $src) ["su" "app-pw" "r-pw"]
	let d = (fake-world)
	$src | to json | save -f ($d | path join cluster.json)
	let r = (run-nu $d "use restore.nu [restore-to]; restore-to app prod scratch")
	assert equal $r.exit_code 0 $"($r.stdout)($r.stderr)"
	let log = (open --raw ($d | path join calls.log) | lines)
	for sec in [su app-pw r-pw] { assert ($log | any {|l| $l =~ $"get secret ($sec)" }) $"($sec) is copied" }
	let made = (applied $d | where kind == "Cluster" | last)
	assert equal $made.spec.bootstrap.recovery.database "appdb"
	rm -rf $d
}

def test_the_drill_pod_is_not_reconciled [] {
	print "test only the drill's Cluster is annotated so that its pod is not replaced while counted..."
	let drill = (recovery-cluster (src-cluster) "drill-db" "app-db" "app-backup" --drill)
	assert equal $drill.metadata.annotations {"cnpg.io/reconcilePodSpec": "disabled"}
	assert ((recovery-cluster (src-cluster) "app-restore" "app-db" "app-backup" | get metadata | get -o annotations) | is-empty) "a restore keeps its pod reconciled"
}

def test_the_folder_and_the_store_are_the_plugins [] {
	print "test a source that archives under its own serverName and store is read from its plugin, found by name, and a store is looked for and not guessed..."
	let plugged = (src-cluster {spec: {plugins: [{name: "other.plugin", parameters: {serverName: "wrong", barmanObjectName: "wrong"}} {name: "barman-cloud.cloudnative-pg.io", isWALArchiver: true, parameters: {barmanObjectName: "app-new-store", serverName: "app-restore-1"}}]}})
	assert equal (origin-folder $plugged "app-db") "app-restore-1"
	assert equal (origin-folder (src-cluster) "app-db") "app-db" "unset: the Cluster's name"
	assert equal (barman-plugin (src-cluster)) {}
	let c = (recovery-cluster $plugged "app-restore" (origin-folder $plugged "app-db") "app-new-store" --archive-as "app-restore-2")
	assert equal $c.spec.externalClusters.0.plugin.parameters {barmanObjectName: "app-new-store", serverName: "app-restore-1"}
	let same = (try { recovery-cluster $plugged "x" (origin-folder $plugged "app-db") "s" --archive-as "app-restore-1"; "no error" } catch {|e| $e.msg })
	assert ($same | str contains "never writes to the old path") "the folder the source really writes is the one refused"
	# through kubectl: the plugin's store, the engine's `<app>-backup`, the emitter's `<cluster>-backup`, and none
	let d = (fake-world)
	"app-new-store\napp-db-backup\n" | save -f ($d | path join stores)
	with-env {PATH: ([$d] | append $env.PATH)} {
		assert equal (find-store prod $plugged "app-db" "") "app-new-store"
		assert equal (find-store prod (src-cluster) "app-db" "") "app-db-backup" "the name common/db_backup.nu gives"
		"app-backup\n" | save -f ($d | path join stores)
		assert equal (find-store prod (src-cluster) "app-db" "") "app-backup" "the engine's"
		"other\n" | save -f ($d | path join stores)
		let none = (try { find-store prod (src-cluster) "app-db" ""; "no error" } catch {|e| $e.msg })
		assert ($none | str contains "no ObjectStore of app-db in prod: looked for app-db-backup, app-backup") $none
	}
	rm -rf $d
}

def test_a_verb_refuses_the_options_of_the_other [] {
	print "test a restore refuses a position, a backup ID, counts and --keep, a drill refuses a target time, a destination, a server name and --drop-lake, and --cluster needs --namespace..."
	for opt in [{backup_id: "b"} {target_lsn: "0/5"} {counts: "f"} {keep: true}] {
		let msg = (try { refuse-options restore ({namespace: "n", cluster: "c"} | merge $opt); "no error" } catch {|e| $e.msg })
		assert ($msg | str contains "do not belong to `restore`") $"($opt | to json): ($msg)"
	}
	for opt in [{to: "x"} {target_time: "2026-01-01T00:00:00Z"} {server_name: "s"} {drop_lake: true}] {
		let msg = (try { refuse-options drill ({namespace: "n", cluster: "c"} | merge $opt); "no error" } catch {|e| $e.msg })
		assert ($msg | str contains "do not belong to `drill`") $"($opt | to json): ($msg)"
	}
	refuse-options drill {namespace: "n", cluster: "c", keep: true, backup_id: "b", target_lsn: "0/5", counts: "f"}
	refuse-options restore {namespace: "n", cluster: "c", to: "x", target_time: "t", server_name: "s", drop_lake: true}
	let lone = (try { refuse-options drill {cluster: "c"}; "no error" } catch {|e| $e.msg })
	assert ($lone | str contains "go with --namespace") $lone
	let lone_store = (try { refuse-options restore {store: "s", to: "x"}; "no error" } catch {|e| $e.msg })
	assert ($lone_store | str contains "go with --namespace") $lone_store
}

def test_the_restore_reads_what_a_restored_cluster_archives_to [] {
	print "test restoring a restored cluster reads the folder it archives to, through the plugin, and archives to another..."
	let d = (fake-world)
	src-cluster {spec: {plugins: [{name: "barman-cloud.cloudnative-pg.io", isWALArchiver: true, parameters: {barmanObjectName: "app-backup", serverName: "app-restore-1"}}]}} | to json | save -f ($d | path join cluster.json)
	let r = (run-nu $d "use restore.nu [restore-to]; restore-to app prod scratch --server-name app-restore-2")
	assert equal $r.exit_code 0 $"($r.stdout)($r.stderr)"
	let made = (applied $d | where kind == "Cluster" | last)
	assert equal $made.spec.externalClusters.0.plugin.parameters.serverName "app-restore-1"
	assert equal $made.spec.plugins.0.parameters.serverName "app-restore-2"
	rm -rf $d
}

def test_the_verbs_refuse_each_others_options_from_the_command_line [] {
	print "test the script itself refuses the options of the other verb before it touches anything..."
	for args in [[restore --to x --keep] [drill --to x]] {
		let r = (do { cd $env.FILE_PWD; ^$nu.current-exe --no-config-file restore.nu ...$args | complete })
		assert ($r.exit_code != 0) $"($args | str join ' ') ran"
		assert ((squash $r.stderr) | str contains $"do not belong to `($args.0)`") $r.stderr
	}
}

def test_a_drill_has_none_of_productions_logins [] {
	print "test a drill's Cluster has no recovery Secret, no superuser access and no superuser Secret, and none of those Secrets is copied; a restore has them all..."
	let src = (src-cluster {spec: {enableSuperuserAccess: true, superuserSecret: {name: "su"}, bootstrap: {initdb: {database: "appdb", owner: "appuser", secret: {name: "app-pw"}}}}})
	let c = (recovery-cluster $src "drill-db" "app-db" "app-backup" --drill)
	assert equal $c.spec.bootstrap.recovery {source: "origin", database: "appdb", owner: "appuser"}
	assert (($c.spec | columns | where {|f| $f in [enableSuperuserAccess superuserSecret] }) | is-empty) "no superuser fields"
	let r = (recovery-cluster $src "app-restore" "app-db" "app-backup")
	assert equal $r.spec.bootstrap.recovery.secret {name: "app-pw"}
	assert equal $r.spec.superuserSecret {name: "su"}
	let d = (fake-drill-world)
	$src | to json | save -f ($d | path join cluster.json)
	let run = (run-nu $d "use restore.nu [drill]; drill app prod")
	assert equal $run.exit_code 0 $"($run.stdout)($run.stderr)"
	let log = (open --raw ($d | path join calls.log) | lines)
	assert (not ($log | any {|l| $l =~ "get secret (su|app-pw)" })) $"a login Secret was copied: ($log | str join '; ')"
	let made = (applied $d | where kind == "Cluster" | last)
	assert equal $made.metadata.annotations {"cnpg.io/reconcilePodSpec": "disabled"}
	assert ($made.spec | get -o superuserSecret | is-empty)
	rm -rf $d
}

def test_a_source_bootstrapped_by_a_recovery_is_restored_with_its_database_and_secret [] {
	print "test a source that was itself restored (bootstrap.recovery) or taken from a base backup keeps its database, owner and Secret from the one block it has, and the Secret is copied..."
	let block = {database: "appdb", owner: "appuser", secret: {name: "app-pw"}}
	assert equal (bootstrap-of (src-cluster {spec: {bootstrap: {recovery: $block}}})) {database: "appdb", owner: "appuser", secret: "app-pw"}
	assert equal (bootstrap-of (src-cluster {spec: {bootstrap: {initdb: $block}}})) {database: "appdb", owner: "appuser", secret: "app-pw"}
	assert equal (bootstrap-of (src-cluster {spec: {bootstrap: {pg_basebackup: {source: "x"}}}})) {database: null, owner: null, secret: null}
	assert equal (bootstrap-of (src-cluster)) {database: null, owner: null, secret: null}
	let src = (src-cluster {spec: {bootstrap: {recovery: ($block | merge {source: "origin"})}}})
	let c = (recovery-cluster $src "app-restore" "app-db" "app-backup")
	assert equal $c.spec.bootstrap.recovery {source: "origin", database: "appdb", owner: "appuser", secret: {name: "app-pw"}}
	assert equal (source-secrets $src) ["app-pw"]
	let d = (fake-world)
	$src | to json | save -f ($d | path join cluster.json)
	let r = (run-nu $d "use restore.nu [restore-to]; restore-to app prod scratch")
	assert equal $r.exit_code 0 $"($r.stdout)($r.stderr)"
	assert (open --raw ($d | path join calls.log) | str contains "get secret app-pw") "the owner's Secret is copied"
	rm -rf $d
}

def test_counts_cut_short_fail_the_drill_on_either_side [] {
	print "test a live count, or a restored count, that ends without its `end` line fails the drill and is never read as the tables before the cut..."
	for flag in [noend_live noend_drill] {
		let d = (fake-drill-world)
		"" | save -f ($d | path join $flag)
		let r = (run-nu $d "use restore.nu [drill]; drill app prod")
		assert ($r.exit_code != 0) $"($flag): passed"
		assert ((squash $r.stderr) | str contains "cut short") $"($flag): ($r.stderr)"
		rm -rf $d
	}
}

def test_a_backup_is_waited_for_an_hour_at_most [] {
	print "test a Backup that stays running is given up on at the limit, saying so..."
	let d = (fake-world)
	"" | save -f ($d | path join backup_running)
	let r = (run-nu $d "use restore.nu [wait-backup]; wait-backup scratch b --limit 50ms --poll 10ms")
	assert ($r.exit_code != 0)
	assert ((squash $r.stderr) | str contains "backup b was not completed in 50ms") $r.stderr
	let ok = (run-nu (do { rm -f ($d | path join backup_running); $d }) "use restore.nu [wait-backup]; wait-backup scratch b --limit 50ms --poll 10ms")
	assert equal $ok.exit_code 0 $"($ok.stdout)($ok.stderr)"
	rm -rf $d
}

# What a restore deleted, from the stand-in's log.
def deleted [d: string]: nothing -> list<string> {
	open --raw ($d | path join calls.log) | lines | where {|l| $l =~ "^-n scratch delete " } | each {|l| $l | split row " " | get 3 }
}

def test_a_restore_that_fails_before_its_cluster_exists_undoes_only_what_it_made [] {
	print "test a restore whose Cluster is refused deletes the store and Secrets it made, and never waits for a Cluster; but with the Cluster there, or unreadable, nothing is deleted, and neither is an object whose create failed or that is no longer the one made..."
	# the plain failure: the Cluster is refused and absent, so what this run made is deleted (by UID)
	let d = (fake-world)
	"" | save -f ($d | path join failcluster)
	let r = (run-nu $d "use restore.nu [restore-to]; restore-to app prod scratch")
	assert ($r.exit_code != 0)
	let e = (squash $r.stderr)
	assert ($e | str contains "stopped before the Cluster was made") $e
	assert equal (deleted $d | sort) [objectstore/app-backup secret/creds]
	assert (not (open --raw ($d | path join calls.log) | str contains "readyInstances")) "it waited for a Cluster that does not exist"
	assert ($e | str contains "cluster/app-restore failed to be made") "the Cluster whose create failed is named, not deleted"
	rm -rf $d
	# 1. two restores at once: the other made the store and has the Cluster; this one lost the race on the store
	let d = (fake-world)
	"" | save -f ($d | path join racestore)
	"" | save -f ($d | path join winner)
	let r = (run-nu $d "use restore.nu [restore-to]; restore-to app prod scratch")
	assert ($r.exit_code != 0)
	assert equal (deleted $d) [] $"the winner's objects were deleted: ($r.stderr)"
	assert ((squash $r.stderr) | str contains "nothing was deleted: cluster/app-restore exists") $r.stderr
	rm -rf $d
	# 2. the answer to the Cluster's create was lost: the Cluster exists, and the store and Secrets it reads stay
	let d = (fake-world)
	"" | save -f ($d | path join failcluster)
	"" | save -f ($d | path join winner)
	let r = (run-nu $d "use restore.nu [restore-to]; restore-to app prod scratch")
	assert ($r.exit_code != 0)
	assert equal (deleted $d) [] $"what the Cluster reads was deleted: ($r.stderr)"
	assert ((squash $r.stderr) | str contains "may have been left behind") $r.stderr
	rm -rf $d
	# the Cluster cannot be read: whose the objects are is unknown
	let d = (fake-world)
	"" | save -f ($d | path join failcluster)
	"" | save -f ($d | path join lateerr)
	let r = (run-nu $d "use restore.nu [restore-to]; restore-to app prod scratch")
	assert ($r.exit_code != 0)
	assert equal (deleted $d) []
	assert ((squash $r.stderr) | str contains "reading cluster/app-restore failed") $r.stderr
	rm -rf $d
	# 3. a Secret that was already there (someone else's) is named and never deleted; what this run made before it goes
	let d = (fake-world)
	"" | save -f ($d | path join failsecret)
	"" | save -f ($d | path join lake_role)
	let r = (run-nu $d "use restore.nu [restore-to]; restore-to app prod scratch --drop-lake")
	assert ($r.exit_code != 0)
	assert equal (deleted $d | sort) [objectstore/app-backup secret/creds]
	assert ((squash $r.stderr) | str contains "secret/lake-pw failed to be made") $r.stderr
	rm -rf $d
	# an object replaced since it was made is not the one this run made
	let d = (fake-world)
	"" | save -f ($d | path join failcluster)
	"" | save -f ($d | path join uidchanged)
	let r = (run-nu $d "use restore.nu [restore-to]; restore-to app prod scratch")
	assert ($r.exit_code != 0)
	assert equal (deleted $d) []
	assert ((squash $r.stderr) | str contains "is not the one this run made") $r.stderr
	rm -rf $d
}

def test_a_restore_that_stops_after_its_cluster_exists_says_what_remains [] {
	print "test a restore whose Cluster is never ready, or whose first backup never completes, leaves the Cluster and lists the steps that remain..."
	let d = (fake-world)
	"" | save -f ($d | path join notready)
	let r = (run-nu $d "use restore.nu [restore-to]; restore-to app prod scratch --ready-limit 50ms --poll 10ms")
	assert ($r.exit_code != 0)
	let e = (squash $r.stderr)
	assert ($e | str contains "was not ready in 50ms") $e
	assert ($e | str contains "What remains") $e
	assert (not (open --raw ($d | path join calls.log) | str contains " delete ")) "the Cluster is left, not deleted"
	rm -rf $d
	let d = (fake-world)
	"" | save -f ($d | path join backup_running)
	let r = (run-nu $d "use restore.nu [restore-to]; restore-to app prod scratch --ready-limit 100ms --poll 10ms")
	assert ($r.exit_code != 0)
	assert ((squash $r.stderr) | str contains "What remains") $r.stderr
	assert ((squash $r.stderr) | str contains "not completed in") $r.stderr
	rm -rf $d
	# the lake drop that fails after the Cluster is ready says what remains too
	let d = (fake-world)
	"" | save -f ($d | path join dropfail)
	"" | save -f ($d | path join lake_role)
	let r = (run-nu $d "use restore.nu [restore-to]; restore-to app prod scratch --drop-lake")
	assert ($r.exit_code != 0)
	assert ((squash $r.stderr) | str contains "What remains") $r.stderr
	assert ((squash $r.stderr) | str contains "drop the restored lake database") $r.stderr
	rm -rf $d
}

def test_a_store_is_found_and_never_guessed_from_a_failed_read [] {
	print "test a Cluster whose plugin names no store and whose namespace holds both default names is refused, and a failed read of kubectl is an error, never an absent store or an absent object..."
	let d = (fake-world)
	"app-db-backup\napp-backup\n" | save -f ($d | path join stores)
	with-env {PATH: ([$d] | append $env.PATH)} {
		let both = (try { find-store prod (src-cluster) "app-db" ""; "no error" } catch {|e| $e.msg })
		assert ($both | str contains "both app-db-backup and app-backup exist") $both
		assert equal (find-store prod (src-cluster) "app-db" "app-backup") "app-backup" "--store says which"
		"" | save -f ($d | path join neterr)
		let net = (try { find-store prod (src-cluster) "app-db" ""; "no error" } catch {|e| $e.msg })
		assert ($net | str contains "failed: Unable to connect") $net
	}
	rm -rf $d
	let d = (fake-world)
	"" | save -f ($d | path join scratcherr)
	let r = (run-nu $d "use restore.nu [restore-to]; restore-to app prod scratch")
	assert ($r.exit_code != 0)
	assert ((squash $r.stderr) | str contains "failed: Unable to connect") $r.stderr
	assert (not (open --raw ($d | path join calls.log) | str contains " create ")) "nothing was written"
	rm -rf $d
}

def test_a_database_that_refuses_connections_and_is_lost_fails_the_drill [] {
	print "test a database that refused connections at the recovery point and is gone after the restore fails the drill..."
	let d = (fake-drill-world)
	let f = ($d | path join counts.json)
	{lsn: "0/5000060", databases: ["app" "other"], skipped: ["gone"], tables: [{table: "app/public.a", rows: 3} {table: "app/public.e", rows: 0} {table: "other/public.a", rows: 3} {table: "other/public.e", rows: 0}]} | to json | save -f $f
	let r = (run-nu $d $"use restore.nu [drill given-point]; drill app prod --named \(given-point 20261101T030000 0/5000060 ($f)\)")
	assert ($r.exit_code != 0)
	assert ((squash $r.stderr) | str contains "database gone: at the recovery point, missing after the restore") $r.stderr
	{lsn: "0/5000060", databases: ["app" "other"], tables: []} | to json | save -f $f
	let old = (try { use restore.nu given-point; given-point 20261101T030000 0/5000060 $f; "no error" } catch {|e| $e.msg })
	assert ($old | str contains "no `skipped`") $old
	rm -rf $d
}

def test_a_stored_key_store_with_the_token_pieces_gets_them_in_the_recovery_cluster [] {
	print "test a store with a stored key whose Cluster also has the token volume and variables (google: {token}) gives the drill's and the restore's Cluster those pieces, and copies the key..."
	let d = (fake-world)
	"" | save -f ($d | path join keytoken)
	let r = (run-nu $d "use restore.nu [restore-to]; restore-to app prod scratch --server-name app-restore-1")
	assert equal $r.exit_code 0 $"($r.stdout)($r.stderr)"
	let made = (applied $d)
	let cluster = ($made | where kind == "Cluster" | first)
	assert equal ($cluster.spec.env | get name) [GOOGLE_APPLICATION_CREDENTIALS GOOGLE_CLOUD_PROJECT]
	assert equal ($cluster.spec.projectedVolumeTemplate.sources | length) 2
	assert ($made | where kind == "ConfigMap" | is-not-empty) "the credential file is made in the target namespace"
	assert (open --raw ($d | path join calls.log) | str contains "get secret app-backup-gcs") "the store's key is copied as before"
	rm -rf $d
	let d = (fake-drill-world)
	"" | save -f ($d | path join keytoken)
	let r = (run-nu $d "use restore.nu [drill]; drill app prod")
	assert equal $r.exit_code 0 $"($r.stdout)($r.stderr)"
	let cluster = (applied $d | where kind == "Cluster" | last)
	assert equal ($cluster.spec.env | get name) [GOOGLE_APPLICATION_CREDENTIALS GOOGLE_CLOUD_PROJECT]
	assert equal ($cluster.spec.projectedVolumeTemplate.sources | length) 2
	rm -rf $d
}

def test_an_unrelated_projected_volume_is_not_a_token [] {
	print "test a stored-key store whose Cluster has a projected volume but not the Google variables is restored without it, and a keyless one without them is refused..."
	let d = (fake-world)
	{status: {}, spec: {imageName: "i", postgresUID: 999, postgresGID: 999, storage: {size: "1Gi"}, projectedVolumeTemplate: {sources: [{secret: {name: "other"}}]}}} | to json | save -f ($d | path join cluster.json)
	let r = (run-nu $d "use restore.nu [restore-to]; restore-to app prod scratch")
	assert equal $r.exit_code 0 $"($r.stdout)($r.stderr)"
	assert (applied $d | where kind == "Cluster" | first | get spec | get -o projectedVolumeTemplate | is-empty) "the unrelated volume is not carried"
	rm -rf $d
	let d = (fake-world)
	"" | save -f ($d | path join keyless)
	{status: {}, spec: {imageName: "i", postgresUID: 999, postgresGID: 999, storage: {size: "1Gi"}, projectedVolumeTemplate: {sources: [{secret: {name: "other"}}]}}} | to json | save -f ($d | path join cluster.json)
	let r = (run-nu $d "use restore.nu [restore-to]; restore-to app prod scratch")
	assert ($r.exit_code != 0) "a keyless store with no token pieces is refused"
	rm -rf $d
}

def test_a_cluster_create_of_unknown_outcome_deletes_nothing [] {
	print "test a Cluster create that timed out (no definite refusal) deletes nothing, even when the Cluster reads as absent, and lists what was made..."
	let d = (fake-world)
	"" | save -f ($d | path join failcluster)
	"" | save -f ($d | path join clusterunknown)
	let r = (run-nu $d "use restore.nu [restore-to]; restore-to app prod scratch")
	assert ($r.exit_code != 0)
	assert equal (deleted $d) [] $"deleted: ($r.stderr)"
	let e = (squash $r.stderr)
	assert ($e | str contains "is unknown") $e
	assert (($e | str replace -a ' ' '') | str contains "objectstore/app-backup") $e
	rm -rf $d
}

def test_the_steps_after_a_made_backup_are_not_the_ones_before_it [] {
	print "test the steps printed after the first Backup exists say to wait or delete it by name, never to create it again, and every step is one line on stderr, a tunnelled run first reopening the tunnel..."
	let d = (fake-world)
	"" | save -f ($d | path join backup_running)
	let r = (run-nu $d "use restore.nu [restore-to]; restore-to app prod scratch --ready-limit 100ms --poll 10ms --tunnelled")
	assert ($r.exit_code != 0)
	let lines = ($r.stderr | lines)
	assert ($lines | any {|l| $l | str starts-with "3. the first base backup exists: kubectl -n scratch get backup app-restore-first" }) $r.stderr
	assert ($lines | any {|l| $l =~ "delete backup app-restore-first ; echo '\\{\"apiVersion\":\"postgresql.cnpg.io/v1\".*' \\| kubectl create -f -$" }) $"the delete and the create are one line: ($r.stderr)"
	assert (not ($lines | any {|l| $l | str starts-with "1. wait until" })) "the Cluster is ready: no step 1"
	assert ($lines | any {|l| $l | str starts-with "0. open the tunnel" }) "a tunnelled run says to reopen it"
	rm -rf $d
	# before the Backup exists the step says to take it
	let d = (fake-world)
	"" | save -f ($d | path join notready)
	let r = (run-nu $d "use restore.nu [restore-to]; restore-to app prod scratch --ready-limit 50ms --poll 10ms")
	let lines = ($r.stderr | lines)
	assert ($lines | any {|l| $l | str starts-with "1. wait until app-restore in scratch is ready" }) $r.stderr
	assert ($lines | any {|l| $l =~ "^3. then take its first base backup: echo '" }) $r.stderr
	assert (not ($lines | any {|l| $l | str starts-with "0. open the tunnel" })) "an untunnelled run does not"
	rm -rf $d
}

def test_the_default_pod_token_volume_is_not_the_google_one [] {
	print "test a projected volume shaped like Kubernetes' default (a token, kube-root-ca.crt, the namespace) is no Google token: ignored for a stored-key store, refused for a keyless one, and never mistaken for the credential file when the Google variables are there..."
	let default_sources = [{serviceAccountToken: {path: "token", expirationSeconds: 3607}} {configMap: {name: "kube-root-ca.crt", items: [{key: "ca.crt", path: "ca.crt"}]}} {downwardAPI: {items: [{path: "namespace", fieldRef: {fieldPath: "metadata.namespace"}}]}}]
	let src = {status: {}, spec: {imageName: "i", postgresUID: 999, postgresGID: 999, storage: {size: "1Gi"}, projectedVolumeTemplate: {sources: $default_sources}}}
	let d = (fake-world)
	$src | to json | save -f ($d | path join cluster.json)
	let r = (run-nu $d "use restore.nu [restore-to]; restore-to app prod scratch")
	assert equal $r.exit_code 0 $"($r.stdout)($r.stderr)"
	assert (applied $d | where kind == "Cluster" | first | get spec | get -o projectedVolumeTemplate | is-empty) "the default volume is not carried"
	assert (applied $d | where kind == "ConfigMap" | is-empty) "no credential file is made"
	rm -rf $d
	let d = (fake-world)
	"" | save -f ($d | path join keyless)
	$src | to json | save -f ($d | path join cluster.json)
	let k = (run-nu $d "use restore.nu [restore-to]; restore-to app prod scratch")
	assert ($k.exit_code != 0) "a keyless store without the token is refused"
	rm -rf $d
	# the Google variables with only the default volume: no credential file to find, so refused rather than guessed
	let d = (fake-world)
	let vars = [{name: "GOOGLE_APPLICATION_CREDENTIALS", value: "/projected/credentials.json"} {name: "GOOGLE_CLOUD_PROJECT", value: "proj"}]
	($src | merge deep {spec: {env: $vars}}) | to json | save -f ($d | path join cluster.json)
	let r = (run-nu $d "use restore.nu [restore-to]; restore-to app prod scratch")
	assert ($r.exit_code != 0)
	assert (not (open --raw ($d | path join calls.log) | str contains " create ")) "nothing was written"
	rm -rf $d
}
