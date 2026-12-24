#!/usr/bin/env nu
# Run with: nu node/engine/restore_test.nu
#
# restore.nu's pure parts: what a restore must have back, and the recovery Cluster made from the live
# one. The drill itself needs a cluster and a bucket: it runs on adoption of each app (README.md).

use std/assert
use restore.nu [mismatch parse-counts consistent archived recovery-cluster restore-to lake-refusal agree flat store-kind store-secret google-wiring recovery-name given-point]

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
n=$(wc -l < "$d/calls.log" | tr -d ' ')
case "$*" in *" apply "*|"apply "*) cat > "$d/stdin.$n" ;; esac
case "$*" in
  *"get deployment"*) [ -f "$d/lake_deployment" ] && echo deployment.apps/app-lake ;;
  *"get cluster app-db"*"-o json"*)
    if [ -f "$d/lake_role" ]; then roles='[{"name":"authenticator"},{"name":"lake","passwordSecret":{"name":"lake-pw"}}]'; else roles='[{"name":"authenticator"}]'; fi
    k=''
    [ -f "$d/keyless" ] && k=',"projectedVolumeTemplate":{"sources":[{"serviceAccountToken":{"path":"token","audience":"p","expirationSeconds":3600}},{"configMap":{"name":"app-backup-google","items":[{"key":"credentials.json","path":"credentials.json"}]}}]},"env":[{"name":"GOOGLE_APPLICATION_CREDENTIALS","value":"/projected/credentials.json"},{"name":"GOOGLE_CLOUD_PROJECT","value":"proj"}]'
    printf '{"spec":{"imageName":"i","postgresUID":999,"postgresGID":999,"storage":{"size":"1Gi","storageClass":"local-path"},"managed":{"roles":%s}%s}}' "$roles" "$k" ;;
  *"get objectstore"*)
    if [ -f "$d/keyless" ]; then echo '{"apiVersion":"barmancloud.cnpg.io/v1","kind":"ObjectStore","metadata":{"name":"app-backup"},"spec":{"retentionPolicy":"30d","configuration":{"destinationPath":"gs://b/app","googleCredentials":{"gkeEnvironment":true}}}}'
    else echo '{"apiVersion":"barmancloud.cnpg.io/v1","kind":"ObjectStore","metadata":{"name":"app-backup"},"spec":{"configuration":{"s3Credentials":{"accessKeyId":{"name":"creds"}}}}}'; fi ;;
  *"get configmap"*) echo '{"apiVersion":"v1","kind":"ConfigMap","metadata":{"name":"app-backup-google"},"data":{"credentials.json":"{\"type\":\"external_account\",\"audience\":\"//iam.googleapis.com/projects/1/locations/global/workloadIdentityPools/p/providers/q\",\"service_account_impersonation_url\":\"https://iamcredentials.googleapis.com/v1/projects/-/serviceAccounts/backup-app@proj.iam.gserviceaccount.com:generateAccessToken\"}"}}' ;;
  *"get backup"*phase*) printf completed ;;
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

# A kubectl that answers what a drill reads, logging each call (and the stdin of an apply or an exec -i, in stdin.<n>).
def fake-drill-world []: nothing -> string {
	let d = (mktemp -d -t node-drill.XXXXXX | str trim)
	r#'
#!/bin/sh
d="$(dirname "$0")"
echo "$*" >> "$d/calls.log"
n=$(wc -l < "$d/calls.log" | tr -d ' ')
case "$*" in *" apply "*|*"exec -i app-db-1"*) cat > "$d/stdin.$n" ;; esac
case "$*" in
  *"get namespace"*) exit 1 ;;
  *pg_size_pretty*) echo 8MB ;;
  *datname*) printf 'app\nother\n' ;;
  *currentPrimary*) printf app-db-1 ;;
  *readyInstances*) echo 1 ;;
  *"get backup"*phase*) printf completed ;;
  *"get backup"*backupId*) echo b1 ;;
  *"exec -i app-db-1"*) printf 'lsn 0/5000060
public.a 3
public.e 0
' ;;
  *"exec -i drill-db-1"*) printf 'public.a 3
public.e 0
' ;;
  *pg_walfile_name*) echo 000000010000000000000005 ;;
  *last_archived_wal*) echo 000000010000000000000005 ;;
  *"get objectstore"*)
    if [ -f "$d/keyless" ]; then echo '{"apiVersion":"barmancloud.cnpg.io/v1","kind":"ObjectStore","metadata":{"name":"app-backup"},"spec":{"retentionPolicy":"30d","configuration":{"destinationPath":"gs://b/app","googleCredentials":{"gkeEnvironment":true}}}}'
    else echo '{"apiVersion":"barmancloud.cnpg.io/v1","kind":"ObjectStore","metadata":{"name":"app-backup"},"spec":{"configuration":{"s3Credentials":{"accessKeyId":{"name":"creds"}}}}}'; fi ;;
  *"get configmap"*) echo '{"apiVersion":"v1","kind":"ConfigMap","metadata":{"name":"app-backup-google"},"data":{"credentials.json":"{\"type\":\"external_account\",\"audience\":\"//iam.googleapis.com/projects/1/locations/global/workloadIdentityPools/p/providers/q\",\"service_account_impersonation_url\":\"https://iamcredentials.googleapis.com/v1/projects/-/serviceAccounts/backup-app@proj.iam.gserviceaccount.com:generateAccessToken\"}"}}' ;;
  *"get backup"*phase*) printf completed ;;
  *"get secret"*) echo '{"apiVersion":"v1","kind":"Secret","type":"Opaque","data":{},"metadata":{"name":"creds"}}' ;;
  *"get cluster app-db"*)
    k=''
    [ -f "$d/keyless" ] && k=',"projectedVolumeTemplate":{"sources":[{"serviceAccountToken":{"path":"token","audience":"p","expirationSeconds":3600}},{"configMap":{"name":"app-backup-google","items":[{"key":"credentials.json","path":"credentials.json"}]}}]},"env":[{"name":"GOOGLE_APPLICATION_CREDENTIALS","value":"/projected/credentials.json"},{"name":"GOOGLE_CLOUD_PROJECT","value":"proj"}]'
    printf '{"spec":{"imageName":"i","postgresUID":999,"postgresGID":999,"storage":{"size":"1Gi","storageClass":"local-path"}%s}}' "$k" ;;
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
	let recovery = ($log | enumerate | where {|e| $e.item =~ "^-n restore-drill apply -f -" } | last | get index)
	assert ($backup < $counted) "the counts are taken after the backup"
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
	{lsn: "0/5000060", tables: [{table: "b/public.t", rows: 2} {table: "a/public.t", rows: 1}]} | to json | save -f $f
	assert equal (given-point "" "" "") null "none given: the drill takes its own"
	let p = (given-point "20261101T030000" "0/5000060" $f)
	assert equal $p {backup_id: "20261101T030000", lsn: "0/5000060", rows: [{table: "a/public.t", rows: 1} {table: "b/public.t", rows: 2}]}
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
	{lsn: "0/5000060", tables: [{table: "app/public.a", rows: 3} {table: "app/public.e", rows: 0} {table: "other/public.a", rows: 3} {table: "other/public.e", rows: 0}]} | to json | save -f $f
	let r = (run-nu $d $"use restore.nu [drill given-point]; drill app prod --named \(given-point 20261101T030000 0/5000060 ($f)\)")
	assert equal $r.exit_code 0 $"($r.stdout)($r.stderr)"
	let log = (open --raw ($d | path join calls.log) | lines)
	assert (not ($log | any {|l| $l =~ "kind\":\"Backup|pg_switch_wal|pg_create_restore_point|exec -i app-db-1" })) $"the live database was written or read for counts: ($log | str join '; ')"
	let recovery = ($log | enumerate | where {|e| $e.item =~ "^-n restore-drill apply -f -" } | last | get index)
	let applied = (open --raw ($d | path join $"stdin.($recovery + 1)") | from json)
	assert equal $applied.spec.bootstrap.recovery.recoveryTarget {targetLSN: "0/5000060", exclusive: true, backupID: "20261101T030000"}
	# a saved count that the restore does not have fails the drill
	{lsn: "0/5000060", tables: [{table: "app/public.a", rows: 4}]} | to json | save -f $f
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
	let backup_at = ($log | enumerate | where {|e| $e.item =~ "^apply -f -" } | last | get index)
	assert ($ready < $backup_at) "the base backup is taken once the restored database is ready"
	rm -rf $d
}
