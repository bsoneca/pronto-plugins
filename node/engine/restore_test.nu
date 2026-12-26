#!/usr/bin/env nu
# Run with: nu node/engine/restore_test.nu
#
# restore.nu's pure parts: what a restore must have back, and the recovery Cluster made from the live
# one. The drill itself needs a cluster and a bucket: it runs on adoption of each app (README.md).

use std/assert
use restore.nu [present-policies differing-policies target-sign-in same-content netpol-docs bootstrap-of wait-backup mismatch-databases refuse-options source-secrets origin-folder find-store barman-plugin mismatch parse-counts consistent archived recovery-cluster restore-to lake-refusal agree flat store-kind store-secret google-wiring recovery-name given-point node-google drill image-plan ensure-image]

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
	test_the_sign_in_of_another_server_comes_from_its_render
	test_a_drill_on_another_server_reads_here_and_writes_there
	test_a_drill_on_another_server_signs_in_with_that_servers_pool_whatever_the_live_one_has
	test_a_drill_on_another_server_refuses_before_any_write
	test_a_drill_on_another_server_compares_every_table_and_deletes_its_namespace_there
	test_main_drills_on_another_server_through_its_own_tunnel
	test_the_database_image_is_put_in_the_other_servers_registry_by_each_command
	test_the_image_copy_refuses_before_any_write_and_never_moves_a_tag
	test_a_drill_on_another_server_checks_what_the_server_needs_before_the_first_write
	test_a_drill_that_is_not_ready_says_why_and_still_deletes_its_namespace
	test_without_crane_a_drill_refuses_and_a_restore_goes_on_with_a_warning
	test_the_providers_of_both_servers_must_differ_whatever_the_store_signs_in_with
	test_a_failed_create_of_the_scratch_namespace_deletes_nothing
	test_a_render_with_the_live_provider_is_refused_before_any_write
	test_main_hands_the_registries_to_both_commands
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
	test_a_following_copy_replays_the_archive_and_writes_its_own
	test_a_following_copy_refuses_what_would_make_it_write_where_it_reads
	test_the_network_policies_that_name_the_cluster_name_the_copy
	test_a_following_restore_makes_the_policies_and_the_replica
	test_a_restore_onto_another_server_reads_here_and_writes_there
	test_a_restore_without_the_new_options_is_what_it_was
	test_the_return_copy_is_made_beside_the_old_database
	test_a_peer_policy_is_copied_to_the_target_only_where_it_already_is
	test_a_peer_policy_copies_the_directions_it_governs_and_names_never_collide
	test_present_policies_are_judged_by_content_not_by_name
	test_the_token_audience_of_the_target_is_the_one_asked_for
	test_only_the_token_the_credential_file_reads_gets_the_audience
	test_a_following_cluster_is_no_drill_and_the_archive_path_keeps_the_scheme
	test_the_return_copy_refuses_what_differs_and_a_plain_restore_refuses_all
	test_a_compare_of_what_is_there_is_exact_where_it_must_be
	test_the_copy_on_another_server_signs_in_with_that_servers_provider
	test_a_copy_can_write_to_a_store_of_its_own_path
	test_the_names_that_end_up_in_paths_are_checked
	test_the_printed_steps_name_the_server_they_are_for
	test_the_options_are_refused_from_the_command_line
	test_main_reads_from_one_server_and_writes_on_another
	test_main_hands_on_the_context_and_the_archive_path_on_both_paths
	test_a_database_that_is_no_app_gets_the_name_it_is_given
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
img=$(cat "$d/image" 2>/dev/null || echo i)
echo "$*" >> "$d/calls.log"
echo "${KUBECONFIG:-none} $*" >> "$d/kube.log"
# another server holds none of what the source's has, but what `target_has` lists (`kind/name` a line); `target_differs` makes its Secrets differ
is_target() { [ -n "$KUBECONFIG" ] && ! grep -qs 'current-context: ctx-bonk' "$KUBECONFIG"; }
echo "$(grep -hs 'current-context:' "$KUBECONFIG" | sed 's/current-context: //') $*" >> "$d/ctx.log"
case "$*" in "config view "*)
  c=$(echo "$*" | sed 's/.*--context \([^ ]*\).*/\1/')
  grep -qs "name: $c" "$KUBECONFIG" || { echo "error: context was not found for specified context: $c" >&2; exit 1; }
  printf 'apiVersion: v1\nclusters:\n- name: c\n  cluster:\n    server: https://old\ncontexts:\n- name: %s\ncurrent-context: %s\n' "$c" "$c"; exit 0 ;; esac
case "$*" in *" get "*"-o name"*) if is_target; then name=$(echo "$*" | sed -n 's/.* get \([a-z]*\/[^ ]*\) -o name.*/\1/p'); grep -qx "$name" "$d/target_has" 2>/dev/null && echo "$name"; exit 0; fi ;; esac
case "$*" in *" get secret "*) if is_target && [ -f "$d/target_differs" ]; then echo '{"apiVersion":"v1","kind":"Secret","type":"Opaque","data":{"k":"b3RoZXI="},"metadata":{"name":"x"}}'; exit 0; fi ;; esac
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
  *"get networkpolicy"*) if is_target; then f="$d/target_netpols"; else f="$d/netpols"; fi; if [ -f "$f" ]; then cat "$f"; else echo '{"items":[]}'; fi ;;
  *"get cluster app-db"*"-o json"*)
    if [ -f "$d/cluster.json" ]; then cat "$d/cluster.json"; exit 0; fi
    if [ -f "$d/lake_role" ]; then roles='[{"name":"authenticator"},{"name":"lake","passwordSecret":{"name":"lake-pw"}}]'; else roles='[{"name":"authenticator"}]'; fi
    k=''; aud=p; is_target && aud=p-target
    { [ -f "$d/keyless" ] || [ -f "$d/keytoken" ]; } && k=',"projectedVolumeTemplate":{"sources":[{"serviceAccountToken":{"path":"token","audience":"'"$aud"'","expirationSeconds":3600}},{"configMap":{"name":"app-backup-google","items":[{"key":"credentials.json","path":"credentials.json"}]}}]},"env":[{"name":"GOOGLE_APPLICATION_CREDENTIALS","value":"/projected/credentials.json"},{"name":"GOOGLE_CLOUD_PROJECT","value":"proj"}]'
    printf '{"spec":{"imageName":"'"$img"'","postgresUID":999,"postgresGID":999,"storage":{"size":"1Gi","storageClass":"local-path"},"managed":{"roles":%s}%s}}' "$roles" "$k" ;;
  *"get objectstore"*)
    if [ -f "$d/stores" ]; then name=$(echo "$*" | sed 's/.*get objectstore \([^ ]*\).*/\1/'); grep -qx "$name" "$d/stores" || exit 1; echo "{\"apiVersion\":\"barmancloud.cnpg.io/v1\",\"kind\":\"ObjectStore\",\"metadata\":{\"name\":\"$name\"},\"spec\":{\"configuration\":{\"s3Credentials\":{\"accessKeyId\":{\"name\":\"creds\"}}}}}"; exit 0; fi
    case "$*" in *"get objectstore app-backup"*) ;; *) exit 1 ;; esac
    if [ -f "$d/keytoken" ]; then echo '{"apiVersion":"barmancloud.cnpg.io/v1","kind":"ObjectStore","metadata":{"name":"app-backup"},"spec":{"retentionPolicy":"21d","configuration":{"destinationPath":"gs://b/app","googleCredentials":{"applicationCredentials":{"name":"app-backup-gcs","key":"credentials.json"}}}}}'
    elif [ -f "$d/keyless" ]; then echo '{"apiVersion":"barmancloud.cnpg.io/v1","kind":"ObjectStore","metadata":{"name":"app-backup"},"spec":{"retentionPolicy":"30d","configuration":{"destinationPath":"gs://b/app","googleCredentials":{"gkeEnvironment":true}}}}'
    else echo '{"apiVersion":"barmancloud.cnpg.io/v1","kind":"ObjectStore","metadata":{"name":"app-backup"},"spec":{"configuration":{"s3Credentials":{"accessKeyId":{"name":"creds"}}}}}'; fi ;;
  *"get configmap"*) prov=q; is_target && prov=target; echo '{"apiVersion":"v1","kind":"ConfigMap","metadata":{"name":"app-backup-google"},"data":{"credentials.json":"{\"type\":\"external_account\",\"audience\":\"//iam.googleapis.com/projects/1/locations/global/workloadIdentityPools/p/providers/'"$prov"'\",\"credential_source\":{\"file\":\"/projected/token\"},\"service_account_impersonation_url\":\"https://iamcredentials.googleapis.com/v1/projects/-/serviceAccounts/backup-app@proj.iam.gserviceaccount.com:generateAccessToken\"}"}}' ;;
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
img=$(cat "$d/image" 2>/dev/null || echo i)
echo "$*" >> "$d/calls.log"
echo "${KUBECONFIG:-none} $*" >> "$d/kube.log"
echo "$(grep -hs 'current-context:' "$KUBECONFIG" | sed 's/current-context: //') $*" >> "$d/ctx.log"
case "$*" in "config view "*)
  c=$(echo "$*" | sed 's/.*--context \([^ ]*\).*/\1/')
  grep -qs "name: $c" "$KUBECONFIG" || { echo "error: context was not found for specified context: $c" >&2; exit 1; }
  printf 'apiVersion: v1\nclusters:\n- name: c\n  cluster:\n    server: https://old\ncontexts:\n- name: %s\ncurrent-context: %s\n' "$c" "$c"; exit 0 ;; esac
# nu hands a `--wrapped` command's quotes on to kubectl, which prints the quotes back: a quoted jsonpath is what the real one would answer wrongly
case "$*" in *"jsonpath='"*) echo "jsonpath with quotes: $*" >&2; exit 9 ;; esac
n=$(wc -l < "$d/calls.log" | tr -d ' ')
case "$*" in *" apply "*|"apply "*|*" create "*|"create "*|*"exec -i app-db-1"*|*"exec -i drill-db-1"*) cat > "$d/stdin.$n" ;; esac
case "$*" in
  *"get namespace"*)
    if [ -f "$d/nsunreachable" ] && grep -qx "${KUBECONFIG:-none}" "$d/nsunreachable"; then echo "Unable to connect to the server" >&2; exit 1; fi
    if [ -f "$d/nsexists" ] && grep -qx "${KUBECONFIG:-none}" "$d/nsexists"; then echo namespace/restore-drill; fi
    exit 0 ;;
  *"create namespace"*) [ -f "$d/nsfail" ] && { echo "Error from server (AlreadyExists): namespaces already exists" >&2; exit 1; } ;;
  *"delete namespace"*) [ -f "$d/delfail" ] && { echo "namespaces forbidden" >&2; exit 1; } ;;
  *"get customresourcedefinition/"*|*"get storageclass/"*)
    obj=$(echo "$*" | sed 's/.*get \([a-z]*\/[^ ]*\) .*/\1/')
    grep -qx "$obj ${KUBECONFIG:-none}" "$d/missing" 2>/dev/null || echo "$obj"; exit 0 ;;
  *"get cluster drill-db"*"jsonpath={.status.phaseReason}"*) echo "Waiting for the instances to become active" ;;
  *"get cluster drill-db"*"jsonpath={.status.phase}"*) echo "Setting up primary" ;;
  *"get pods"*) echo '{"items":[{"metadata":{"name":"drill-db-1-full-recovery-x"},"status":{"containerStatuses":[{"name":"full-recovery","state":{"waiting":{"reason":"ImagePullBackOff","message":"pull failed"}}}]}},{"metadata":{"name":"drill-db-2"},"status":{"conditions":[{"type":"PodScheduled","status":"False","reason":"Unschedulable","message":"0/1 nodes have storage class"}]}}]}' ;;
  *" logs "*) [ -f "$d/evfail" ] && { echo "pods forbidden" >&2; exit 1; }; echo "error: barman plugin missing" ;;
  *pg_size_pretty*) echo 8MB ;;
  *datname*) printf '{"name":"app","allow":true}\n{"name":"other","allow":true}\n'; [ -f "$d/skipdb" ] && printf '{"name":"locked","allow":false}\n'; exit 0 ;;
  *readyInstances*) if [ -f "$d/notready" ]; then echo 0; else echo 1; fi ;;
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
    if [ -f "$d/keytoken" ] || [ -f "$d/keyonly" ]; then echo '{"apiVersion":"barmancloud.cnpg.io/v1","kind":"ObjectStore","metadata":{"name":"app-backup"},"spec":{"retentionPolicy":"21d","configuration":{"destinationPath":"gs://b/app","googleCredentials":{"applicationCredentials":{"name":"app-backup-gcs","key":"credentials.json"}}}}}'
    elif [ -f "$d/keyless" ]; then echo '{"apiVersion":"barmancloud.cnpg.io/v1","kind":"ObjectStore","metadata":{"name":"app-backup"},"spec":{"retentionPolicy":"30d","configuration":{"destinationPath":"gs://b/app","googleCredentials":{"gkeEnvironment":true}}}}'
    else echo '{"apiVersion":"barmancloud.cnpg.io/v1","kind":"ObjectStore","metadata":{"name":"app-backup"},"spec":{"configuration":{"s3Credentials":{"accessKeyId":{"name":"creds"}}}}}'; fi ;;
  *"get configmap"*) echo '{"apiVersion":"v1","kind":"ConfigMap","metadata":{"name":"app-backup-google"},"data":{"credentials.json":"{\"type\":\"external_account\",\"audience\":\"//iam.googleapis.com/projects/1/locations/global/workloadIdentityPools/p/providers/q\",\"credential_source\":{\"file\":\"/projected/token\"},\"service_account_impersonation_url\":\"https://iamcredentials.googleapis.com/v1/projects/-/serviceAccounts/backup-app@proj.iam.gserviceaccount.com:generateAccessToken\"}"}}' ;;
  *"get backup"*phase*) printf completed ;;
  *"get secret"*) name=$(echo "$*" | sed 's/.*get secret \([^ ]*\).*/\1/'); case "$*" in *"get secret app-backup-gcs"*) name=creds ;; esac; echo "{\"apiVersion\":\"v1\",\"kind\":\"Secret\",\"type\":\"Opaque\",\"data\":{},\"metadata\":{\"name\":\"$name\"}}" ;;
  *"get cluster app-db"*)
    if [ -f "$d/cluster.json" ]; then cat "$d/cluster.json"; exit 0; fi
    k=''
    { [ -f "$d/keyless" ] || [ -f "$d/keytoken" ]; } && k=',"projectedVolumeTemplate":{"sources":[{"serviceAccountToken":{"path":"token","audience":"p","expirationSeconds":3600}},{"configMap":{"name":"app-backup-google","items":[{"key":"credentials.json","path":"credentials.json"}]}}]},"env":[{"name":"GOOGLE_APPLICATION_CREDENTIALS","value":"/projected/credentials.json"},{"name":"GOOGLE_CLOUD_PROJECT","value":"proj"}]'
    printf '{"status":{"currentPrimary":"app-db-1"},"spec":{"imageName":"'"$img"'","postgresUID":999,"postgresGID":999,"storage":{"size":"1Gi","storageClass":"local-path"}%s}}' "$k" ;;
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

def netpol [name: string, selects: string, extra: record = {}]: nothing -> record {
	{apiVersion: "networking.k8s.io/v1", kind: "NetworkPolicy", metadata: ({name: $name, namespace: "prod", uid: "u", resourceVersion: "9"}), spec: ({podSelector: {matchLabels: {"cnpg.io/cluster": $selects}}, policyTypes: ["Ingress"], ingress: [{from: [{podSelector: {matchLabels: {app: "game"}}}]}]} | merge $extra)}
}

def test_a_following_copy_replays_the_archive_and_writes_its_own [] {
	print "test a following copy is a replica of the folder it was restored from, with its own archive folder, and a plain restore has no replica..."
	let src = (src-cluster {spec: {enableSuperuserAccess: true, superuserSecret: {name: "su"}, bootstrap: {initdb: {database: "appdb", owner: "appuser", secret: {name: "app-pw"}}}}})
	let c = (recovery-cluster $src "app-return" "app-2" "app-backup" --archive-as "app-3" --follow)
	assert equal $c.spec.replica {enabled: true, source: "origin"}
	assert equal $c.spec.bootstrap.recovery {source: "origin", database: "appdb", owner: "appuser", secret: {name: "app-pw"}}
	assert equal $c.spec.externalClusters.0.plugin.parameters.serverName "app-2"
	assert equal $c.spec.plugins.0.parameters.serverName "app-3"
	assert equal $c.spec.enableSuperuserAccess true
	assert equal $c.spec.superuserSecret {name: "su"}
	assert equal $c.spec.smartShutdownTimeout 0
	assert equal $c.spec.instances 1
	let plain = (recovery-cluster $src "app-restore" "app-2" "app-backup" --archive-as "app-3")
	assert ($plain.spec | get -o replica | is-empty) "no replica"
	assert ($plain.spec | get -o smartShutdownTimeout | is-empty) "no shutdown setting"
}

def test_a_following_copy_refuses_what_would_make_it_write_where_it_reads [] {
	print "test a following copy refuses the folder it follows as its own, no archive of its own, and a target..."
	let one = (try { recovery-cluster (live) "c" "app-2" "app-backup" --archive-as app-2 --follow | ignore; "no error" } catch {|e| $e.msg })
	assert ($one | str contains "never writes to the old path") $one
	let two = (try { recovery-cluster (live) "c" "app-2" "app-backup" --follow | ignore; "no error" } catch {|e| $e.msg })
	assert ($two | str contains "needs --archive-as") $two
	let three = (try { recovery-cluster (live) "c" "app-2" "app-backup" --archive-as app-3 --follow --target-time 2026-01-01T00:00:00Z | ignore; "no error" } catch {|e| $e.msg })
	assert ($three | str contains "takes no --target-time") $three
}

def test_the_network_policies_that_name_the_cluster_name_the_copy [] {
	print "test the policies that select the old Cluster are copied whole for the new one, those of other pods only for the rules that name it and only where the target holds them already, and an expression naming this Cluster is refused..."
	let own = (netpol "app-db-ingress" "app-db" {ingress: [{from: [{podSelector: {matchLabels: {"cnpg.io/cluster": "app-db"}}}]}]})
	let services = {apiVersion: "networking.k8s.io/v1", kind: "NetworkPolicy", metadata: {name: "app-backends"}, spec: {podSelector: {matchLabels: {app: "backend"}}, policyTypes: ["Ingress" "Egress"], ingress: [{from: [{podSelector: {matchLabels: {app: "caddy"}}}]}], egress: [{to: [{podSelector: {matchLabels: {"cnpg.io/cluster": "app-db"}}}], ports: [{port: 5432, protocol: "TCP"}]} {to: [{podSelector: {matchLabels: {app: "dns"}}}]}]}}
	let policies = [$own (netpol "other" "other-db") $services]
	let docs = (netpol-docs $policies "app-db" "app-return")
	assert equal ($docs | get metadata.name) ["app-return-ingress"] "a policy of other pods is not copied where the target has none"
	assert equal $docs.0.spec.podSelector.matchLabels {"cnpg.io/cluster": "app-return"}
	assert equal $docs.0.spec.ingress.0.from.0.podSelector.matchLabels {"cnpg.io/cluster": "app-return"}
	assert equal ($docs.0.metadata | columns) [name]
	let both = (netpol-docs $policies "app-db" "app-return" ["app-backends"])
	assert equal ($both | get metadata.name) ["app-return-ingress" "app-backends-app-return"]
	let peer = $both.1.spec
	assert equal $peer.policyTypes ["Egress"] "only the direction of the rule that names the Cluster"
	assert equal ($peer | get -o ingress) null "no ingress rule is copied"
	assert equal $peer.egress [{to: [{podSelector: {matchLabels: {"cnpg.io/cluster": "app-return"}}}], ports: [{port: 5432, protocol: "TCP"}]}] "only the rule that names it, for the new Cluster"
	assert equal $peer.podSelector {matchLabels: {app: "backend"}}
	let expr = {apiVersion: "networking.k8s.io/v1", kind: "NetworkPolicy", metadata: {name: "e"}, spec: {podSelector: {matchExpressions: [{key: "cnpg.io/cluster", operator: "In", values: ["app-db"]}]}}}
	let said = (try { netpol-docs [$expr] "app-db" "app-return" | ignore; "no error" } catch {|e| $e.msg })
	assert ($said | str contains "matchExpressions") $said
	let elsewhere = ($expr | update spec.podSelector.matchExpressions [{key: "cnpg.io/cluster", operator: "In", values: ["other-db"]}])
	assert equal (netpol-docs [$elsewhere] "app-db" "app-return") [] "an expression that names another Cluster is no matter of this one"
}

def test_a_peer_policy_is_copied_to_the_target_only_where_it_already_is [] {
	print "test a restore --follow copies the services' policy for the new Cluster only when the target holds that policy under its name, selecting the same pods and governing the same directions..."
	let services = {apiVersion: "networking.k8s.io/v1", kind: "NetworkPolicy", metadata: {name: "app-backends", namespace: "prod"}, spec: {podSelector: {matchLabels: {app: "backend"}}, policyTypes: ["Egress"], egress: [{to: [{podSelector: {matchLabels: {"cnpg.io/cluster": "app-db"}}}]}]}}
	let other_pods = ($services | update spec.podSelector.matchLabels {app: "frontend"})
	let fewer = ($services | update spec.policyTypes ["Ingress"])
	let more = ($services | update spec.policyTypes ["Ingress" "Egress"])
	let cases = [
		{name: "none there", target: [], copied: false}
		{name: "the same", target: [$services], copied: true}
		{name: "a policy of the same name that selects other pods", target: [$other_pods], copied: false}
		{name: "a policy of the same name that governs another direction", target: [$fewer], copied: false}
		{name: "a policy that governs more directions", target: [$more], copied: true}
		{name: "the source governs both directions and only an egress rule names the Cluster", target: [$services], copied: true, source: ($services | upsert spec.policyTypes ["Ingress" "Egress"] | upsert spec.ingress [{from: [{podSelector: {matchLabels: {app: "caddy"}}}]}])}
	]
	for c in $cases {
		let d = (target-world (if ($c.target | is-empty) { [] } else { ["networkpolicy/app-backends"] }))
		[($c | get -o source | default $services)] | wrap items | to json | save -f ($d | path join netpols)
		$c.target | wrap items | to json | save -f ($d | path join target_netpols)
		let r = (run-nu $d "use restore.nu [restore-to]; restore-to app prod prod --follow --name app-return --server-name app-3 --target-kubeconfig /old.yaml --target-node {backups: {google: {token: {provider: p-t, audience: a-t}}}}")
		assert equal $r.exit_code 0 $"($c.name): ($r.stdout)($r.stderr)"
		let made = (glob ($d | path join "stdin.*") | each {|f| open --raw $f | from json } | where {|x| ($x | get -o kind) != null })
		let names = ($made | where kind == NetworkPolicy | get metadata.name)
		assert equal $names (if $c.copied { ["app-backends-app-return"] } else { [] }) $c.name
		# a policy of the target that differs is skipped aloud, one that is not there at all is no news
		let said = ($r.stdout | str contains "not copied")
		assert equal $said (not $c.copied and ($c.target | is-not-empty)) $"($c.name): ($r.stdout)"
		rm -rf $d
	}
}

def test_a_peer_policy_copies_the_directions_it_governs_and_names_never_collide [] {
	print "test the copy of a services' policy has the ingress rules that name the Cluster too, leaves out a direction the policy does not govern, and two policies that would be made under one name are refused..."
	let ing = {apiVersion: "networking.k8s.io/v1", kind: "NetworkPolicy", metadata: {name: "app-ops"}, spec: {podSelector: {matchLabels: {app: "ops"}}, policyTypes: ["Ingress"], ingress: [{from: [{podSelector: {matchLabels: {"cnpg.io/cluster": "app-db"}}}], ports: [{port: 5432}]} {from: [{podSelector: {matchLabels: {app: "caddy"}}}]}]}}
	let docs = (netpol-docs [$ing] "app-db" "app-return" ["app-ops"])
	assert equal ($docs | length) 1
	assert equal $docs.0.spec.policyTypes ["Ingress"]
	assert equal $docs.0.spec.ingress [{from: [{podSelector: {matchLabels: {"cnpg.io/cluster": "app-return"}}}], ports: [{port: 5432}]}] "only the ingress rule that names the Cluster, for the new one"
	assert equal ($docs.0.spec | get -o egress) null
	# a rule in a direction the policy does not govern does nothing there: the copy governs nothing more
	let inert = ($ing | upsert spec.egress [{to: [{podSelector: {matchLabels: {"cnpg.io/cluster": "app-db"}}}]}])
	let kept = (netpol-docs [$inert] "app-db" "app-return" ["app-ops"])
	assert equal $kept.0.spec.policyTypes ["Ingress"] "Egress is not in the policy's policyTypes"
	assert equal ($kept.0.spec | get -o egress) null
	let only = ($inert | upsert spec.policyTypes ["Egress"] | reject spec.ingress)
	assert equal (netpol-docs [$only] "app-db" "app-return" ["app-ops"] | get 0.spec.policyTypes) ["Egress"]
	let none = ($inert | update spec.policyTypes ["Ingress"] | update spec.ingress [{from: [{podSelector: {matchLabels: {app: "caddy"}}}]}])
	assert equal (netpol-docs [$none] "app-db" "app-return" ["app-ops"]) [] "no rule of a governed direction names the Cluster"
	# without policyTypes Kubernetes governs Ingress, and Egress when there are egress rules
	let bare = ($inert | reject spec.policyTypes)
	assert equal (netpol-docs [$bare] "app-db" "app-return" ["app-ops"] | get 0.spec.policyTypes) ["Ingress" "Egress"]
	# `x` is suffixed and `x-<cluster>` has the cluster replaced: both come out as `x-<restored>`
	let one = (netpol "x" "app-db" {})
	let two = (netpol "x-app-db" "app-db" {})
	let said = (try { netpol-docs [$one $two] "app-db" "app-return" | ignore; "no error" } catch {|e| $e.msg })
	assert ($said | str contains "twice under the name x-app-return") $said
}

def test_present_policies_are_judged_by_content_not_by_name [] {
	print "test a policy of the target counts as the source's only when it selects the same pods and governs at least the directions the copy would govern, and one that differs is named..."
	let c = "app-db"
	let rule = {to: [{podSelector: {matchLabels: {"cnpg.io/cluster": "app-db"}}}]}
	let p = {metadata: {name: "n"}, spec: {podSelector: {matchLabels: {a: "b"}}, policyTypes: ["Egress"], egress: [$rule]}}
	assert equal (present-policies [$p] [$p] $c) ["n"]
	assert equal (present-policies [$p] [] $c) []
	assert equal (differing-policies [$p] [] $c) [] "none there is no policy that differs"
	let other = ($p | update spec.podSelector.matchLabels {a: "c"})
	assert equal (present-policies [$p] [$other] $c) [] "other pods"
	assert equal (differing-policies [$p] [$other] $c) ["n"]
	let fewer = ($p | update spec.policyTypes ["Ingress"])
	assert equal (present-policies [$p] [$fewer] $c) [] "another direction"
	assert equal (differing-policies [$p] [$fewer] $c) ["n"]
	assert equal (present-policies [$p] [($p | update spec.policyTypes ["Ingress" "Egress"])] $c) ["n"] "more is no less"
	# the source governs both directions, only an egress rule names the Cluster: a target policy that governs Egress holds it
	let both = ($p | update spec.policyTypes ["Ingress" "Egress"] | upsert spec.ingress [{from: [{podSelector: {matchLabels: {app: "caddy"}}}]}])
	assert equal (present-policies [$both] [$p] $c) ["n"] "only the direction the copy governs is needed"
	assert equal (differing-policies [$both] [$p] $c) []
	# a policy that does not name the Cluster is nothing to copy, so nothing to hold or to differ
	let unrelated = ($p | update spec.egress [{to: [{podSelector: {matchLabels: {app: "dns"}}}]}])
	assert equal (present-policies [$unrelated] [$unrelated] $c) []
}

def test_a_following_restore_makes_the_policies_and_the_replica [] {
	print "test restore --follow --name makes the Cluster as a replica, the renamed policies before it, and refuses an events app..."
	let d = (fake-world)
	[(netpol "app-db-ingress" "app-db") (netpol "other" "other-db")] | wrap items | to json | save -f ($d | path join netpols)
	let r = (run-nu $d "use restore.nu [restore-to]; restore-to app prod scratch --follow --name app-return --server-name app-3")
	assert equal $r.exit_code 0 $"($r.stdout)($r.stderr)"
	let made = (glob ($d | path join "stdin.*") | each {|f| open --raw $f | from json } | where {|x| ($x | get -o kind) != null })
	let cluster = ($made | where kind == Cluster | first)
	assert equal $cluster.metadata.name "app-return"
	assert equal $cluster.spec.replica {enabled: true, source: "origin"}
	assert equal $cluster.spec.plugins.0.parameters.serverName "app-3"
	let policies = ($made | where kind == NetworkPolicy)
	assert equal ($policies | get metadata.name) ["app-return-ingress"]
	assert equal $policies.0.spec.podSelector.matchLabels {"cnpg.io/cluster": "app-return"}
	assert equal ($made | where kind == Backup | get metadata.name) ["app-return-first"]
	# the copy reads and writes through a store of its own name, never the source's
	assert equal ($made | where kind == ObjectStore | get metadata.name) ["app-return-backup"]
	assert equal $cluster.spec.externalClusters.0.plugin.parameters.barmanObjectName "app-return-backup"
	assert equal $cluster.spec.plugins.0.parameters.barmanObjectName "app-return-backup"
	assert ((open --raw ($d | path join calls.log)) | str contains "-n scratch create") "made in the target namespace"
	rm -rf $d
	let e = (fake-world)
	"" | save -f ($e | path join lake_deployment)
	let refused = (run-nu $e "use restore.nu [restore-to]; restore-to app prod scratch --follow --drop-lake --server-name app-3")
	assert ($refused.exit_code != 0)
	assert ((squash $refused.stderr) | str contains "read only") $refused.stderr
	assert (not (open --raw ($e | path join calls.log) | str contains " create ")) "nothing written"
	rm -rf $e
}

def test_a_restore_onto_another_server_reads_here_and_writes_there [] {
	print "test with a target kubeconfig every write and wait goes to that server, every read of the source to the current one, and the source's own namespace is allowed there..."
	let d = (fake-world)
	let r = (run-nu $d "use restore.nu [restore-to]; restore-to app prod prod --server-name app-3 --target-kubeconfig /other.yaml")
	assert equal $r.exit_code 0 $"($r.stdout)($r.stderr)"
	let log = (open --raw ($d | path join kube.log) | lines)
	let writes = ($log | where {|l| $l =~ " create " or $l =~ "readyInstances" or $l =~ "get namespace" })
	assert ($writes | is-not-empty) "something is made"
	assert ($writes | all {|l| $l | str starts-with "/other.yaml " }) $"all on the other server: ($writes | str join '; ')"
	let reads = ($log | where {|l| $l =~ "get cluster app-db" or $l =~ "get networkpolicy" or $l =~ "get objectstore app-backup -o json" })
	assert ($reads | is-not-empty) "the source is read"
	assert ($reads | all {|l| $l | str starts-with "none " }) $"all on the current one: ($reads | str join '; ')"
	let same = (run-nu $d "use restore.nu [restore-to]; restore-to app prod prod --server-name app-4")
	assert ($same.exit_code != 0) "the same server's own namespace is still refused"
	assert ((squash $same.stderr) | str contains "restore into another") $same.stderr
	rm -rf $d
	let mid = (try { refuse-options restore {server: "x", to: "t"}; "no error" } catch {|e| $e.msg })
	assert equal $mid "no error"
	let ok_drill = (try { refuse-options drill {server: "x"}; "no error" } catch {|e| $e.msg })
	assert equal $ok_drill "no error" "a drill may be made on another server"
	let bad = (try { refuse-options drill {from_server: "x", namespace: "n", cluster: "c"}; "no error" } catch {|e| $e.msg })
	assert ($bad | str contains "do not belong to `drill`") $bad
	let bad2 = (try { refuse-options drill {follow: true, namespace: "n", cluster: "c"}; "no error" } catch {|e| $e.msg })
	assert ($bad2 | str contains "--follow") $bad2
}

def test_a_restore_without_the_new_options_is_what_it_was [] {
	print "test a restore with none of the new options makes the Cluster app-restore as before, with no replica and no policies, all on the current kubeconfig; the server is a tag only when named..."
	let d = (fake-world)
	[(netpol "app-db-ingress" "app-db")] | wrap items | to json | save -f ($d | path join netpols)
	let r = (run-nu $d "use restore.nu [restore-to]; restore-to app prod scratch")
	assert equal $r.exit_code 0 $"($r.stdout)($r.stderr)"
	let made = (glob ($d | path join "stdin.*") | each {|f| open --raw $f | from json } | where {|x| ($x | get -o kind) != null })
	let cluster = ($made | where kind == Cluster | first)
	assert equal $cluster.metadata.name "app-restore"
	assert equal ($made | where kind == ObjectStore | get metadata.name) ["app-backup"]
	assert equal $cluster.spec.plugins.0.parameters.barmanObjectName "app-backup"
	assert (not (open --raw ($d | path join calls.log) | str contains "networkpolicy")) "a plain restore reads no policy"
	assert ($cluster.spec | get -o replica | is-empty) "no replica"
	assert ($made | where kind == NetworkPolicy | is-empty) "no policy"
	assert (open --raw ($d | path join kube.log) | lines | all {|l| $l | str starts-with "none " }) "no other kubeconfig"
	rm -rf $d
	let dir = (mktemp -d -t node-tag.XXXXXX | str trim)
	'Node: {server: *"current" | string @tag(server)}\n' | str replace -a '\n' "\n" | save -f ($dir | path join release.cue)
	use render.nu
	assert equal (render node-config ($dir | path join release.cue) "").server "current"
	assert equal (render node-config ($dir | path join release.cue) "" --server bonk).server "bonk"
	rm -rf $dir
}

def target-world [has: list<string>]: nothing -> string {
	let d = (fake-world)
	$has | str join "\n" | save -f ($d | path join target_has)
	$d
}

def test_the_return_copy_is_made_beside_the_old_database [] {
	print "test step 8: source on one server, the copy on another in the very namespace, whose Secret, store and credential Secret are already there and equal: they are used, not written, not deleted when the run fails, and the Cluster is still refused if it exists..."
	# the old server holds a store of the source's name that points elsewhere, and the Secret the source's store signs in with
	let d = (target-world ["secret/creds" "objectstore/app-backup"])
	let r = (run-nu $d "use restore.nu [restore-to]; restore-to app prod prod --follow --name app-return --server-name app-3 --target-kubeconfig /old.yaml --target-node {backups: {google: {token: {project: proj, provider: projects/1/locations/global/workloadIdentityPools/p/providers/target, audience: p-target}}}}")
	assert equal $r.exit_code 0 $"($r.stdout)($r.stderr)"
	assert ($r.stdout | str contains "reused") $r.stdout
	let made = (glob ($d | path join "stdin.*") | each {|f| open --raw $f | from json } | where {|x| ($x | get -o kind) != null })
	assert equal ($made | get kind | sort) [Backup Cluster ObjectStore]
	assert equal ($made | where kind == ObjectStore | get metadata.name) ["app-return-backup"]
	rm -rf $d
	# a Cluster create that fails leaves what was reused alone
	let f = (target-world ["secret/creds" "objectstore/app-backup"])
	"" | save -f ($f | path join failcluster)
	let bad = (run-nu $f "use restore.nu [restore-to]; restore-to app prod prod --follow --name app-return --server-name app-3 --target-kubeconfig /old.yaml --target-node {backups: {google: {token: {project: proj, provider: projects/1/locations/global/workloadIdentityPools/p/providers/target, audience: p-target}}}}")
	assert ($bad.exit_code != 0)
	let deletes = (open --raw ($f | path join calls.log) | lines | where {|l| $l | str contains " delete " })
	assert (not ($deletes | any {|l| $l | str contains "secret/creds" })) $"the reused Secret is not deleted: ($deletes | str join '; ')"
	assert ($deletes | any {|l| $l | str contains "objectstore/app-return-backup" }) "what this run made is"
	rm -rf $f
	# the Cluster itself is never reused
	let c = (target-world ["cluster/app-return"])
	let again = (run-nu $c "use restore.nu [restore-to]; restore-to app prod prod --follow --name app-return --server-name app-3 --target-kubeconfig /old.yaml --target-node {backups: {google: {token: {project: proj, provider: projects/1/locations/global/workloadIdentityPools/p/providers/target, audience: p-target}}}}")
	assert ($again.exit_code != 0)
	assert ((squash $again.stderr) | str contains "cluster/app-return") $again.stderr
	rm -rf $c
}

def test_the_return_copy_refuses_what_differs_and_a_plain_restore_refuses_all [] {
	print "test an object of the target that differs refuses before any write without printing its data, and a restore without --follow keeps today's refusal of anything there..."
	let d = (target-world ["secret/creds" "objectstore/app-backup"])
	"" | save -f ($d | path join target_differs)
	let r = (run-nu $d "use restore.nu [restore-to]; restore-to app prod prod --follow --name app-return --server-name app-3 --target-kubeconfig /old.yaml --target-node {backups: {google: {token: {project: proj, provider: projects/1/locations/global/workloadIdentityPools/p/providers/target, audience: p-target}}}}")
	assert ($r.exit_code != 0)
	assert ((squash $r.stderr) | str contains "secret/creds differ") $r.stderr
	assert (not ((squash $r.stderr) | str contains "objectstore/app-backup")) "the store of the source's name is not the copy's"
	assert (not ($r.stderr | str contains "b3RoZXI=")) "the data is not printed"
	assert (not (open --raw ($d | path join calls.log) | str contains " create ")) "nothing written"
	rm -rf $d
	let p = (target-world ["secret/creds" "objectstore/app-backup"])
	let plain = (run-nu $p "use restore.nu [restore-to]; restore-to app prod prod --server-name app-3 --target-kubeconfig /old.yaml --target-node {backups: {google: {token: {project: proj, provider: projects/1/locations/global/workloadIdentityPools/p/providers/target, audience: p-target}}}}")
	assert ($plain.exit_code != 0)
	assert ((squash $plain.stderr) | str contains "already exist") $plain.stderr
	rm -rf $p
	assert (same-content {kind: "ObjectStore", spec: {configuration: {a: 1}}} {spec: {configuration: {a: 1}, retentionPolicy: "30d"}}) "extra fields of the object are allowed"
	assert (not (same-content {kind: "ObjectStore", spec: {configuration: {a: 1}}} {spec: {configuration: {a: 2}}})) "a changed field differs"
}

def test_a_compare_of_what_is_there_is_exact_where_it_must_be [] {
	print "test a Secret differs by its type, a ConfigMap compares its JSON files as JSON, a store may hold more than it is asked, and a policy must be equal..."
	let sec = {kind: "Secret", type: "Opaque", data: {k: "YQ=="}}
	assert (same-content $sec $sec) "equal"
	assert (not (same-content $sec ($sec | update type "kubernetes.io/basic-auth"))) "another type differs"
	assert (not (same-content $sec ($sec | update data {k: "Yg=="}))) "other data differs"
	let cm = {kind: "ConfigMap", data: {"credentials.json": '{"a":1,"b":2}'}}
	assert (same-content $cm {kind: "ConfigMap", data: {"credentials.json": "{\n  \"b\": 2, \"a\": 1\n}"}}) "the same JSON, written another way"
	assert (not (same-content $cm {kind: "ConfigMap", data: {"credentials.json": '{"a":1,"b":3}'}})) "other JSON differs"
	assert (not (same-content $cm {kind: "ConfigMap", data: {"credentials.json": '{"a":1,"b":2}', "extra": "x"}})) "another file differs"
	let pol = {kind: "NetworkPolicy", spec: {podSelector: {matchLabels: {a: "b"}}}}
	assert (not (same-content $pol {kind: "NetworkPolicy", spec: {podSelector: {matchLabels: {a: "b"}}, policyTypes: ["Egress"]}})) "a policy with more differs"
	assert (same-content $pol $pol) "equal policy"
	assert (same-content {kind: "ObjectStore", spec: {configuration: {a: 1}}} {kind: "ObjectStore", spec: {configuration: {a: 1}, retentionPolicy: "30d"}}) "a store may hold more"
}

def test_the_copy_on_another_server_signs_in_with_that_servers_provider [] {
	print "test the credential file made on another server names the audience of the target's own file, so it is the one already there and is used..."
	let d = (target-world ["configmap/app-backup-google"])
	"" | save -f ($d | path join keyless)
	let r = (run-nu $d "use restore.nu [restore-to]; restore-to app prod prod --follow --name app-return --server-name app-3 --target-kubeconfig /old.yaml --target-node {backups: {google: {token: {project: proj, provider: projects/1/locations/global/workloadIdentityPools/p/providers/target, audience: p-target}}}}")
	assert equal $r.exit_code 0 $"($r.stdout)($r.stderr)"
	assert ($r.stdout | str contains "configmap/app-backup-google") $r.stdout
	rm -rf $d
}

def test_a_copy_can_write_to_a_store_of_its_own_path [] {
	print "test --archive-path makes a second store with that path, and the Cluster reads one store and writes the other; without a follow it is refused..."
	let d = (fake-world)
	"" | save -f ($d | path join keytoken)
	let r = (run-nu $d "use restore.nu [restore-to]; restore-to app prod scratch --follow --name app-return --server-name app-3 --archive-path gs://b/app-3")
	assert equal $r.exit_code 0 $"($r.stdout)($r.stderr)"
	let made = (glob ($d | path join "stdin.*") | each {|f| open --raw $f | from json } | where {|x| ($x | get -o kind) != null })
	let stores = ($made | where kind == ObjectStore)
	assert equal ($stores | get metadata.name | sort) ["app-return-archive" "app-return-backup"]
	assert equal ($stores | where metadata.name == "app-return-archive" | first | get spec.configuration.destinationPath) "gs://b/app-3"
	assert equal ($stores | where metadata.name == "app-return-backup" | first | get spec.configuration.destinationPath) "gs://b/app"
	let c = ($made | where kind == Cluster | first)
	assert equal $c.spec.externalClusters.0.plugin.parameters.barmanObjectName "app-return-backup"
	assert equal $c.spec.plugins.0.parameters.barmanObjectName "app-return-archive"
	rm -rf $d
	let e = (fake-world)
	let plain = (run-nu $e "use restore.nu [restore-to]; restore-to app prod scratch --archive-path gs://b/x")
	assert ($plain.exit_code != 0)
	assert ((squash $plain.stderr) | str contains "goes with --follow") $plain.stderr
	rm -rf $e
}

def test_the_names_that_end_up_in_paths_are_checked [] {
	print "test a folder name with a slash, a leading dot or a space, and a Cluster name that is no DNS label, are refused..."
	let d = (fake-world)
	for bad in ["a/b" ".hidden" "a b" "../x"] {
		let r = (run-nu $d $"use restore.nu [restore-to]; restore-to app prod scratch --server-name '($bad)'")
		assert ($r.exit_code != 0) $bad
		assert ((squash $r.stderr) | str contains "is no folder name") $"($bad): ($r.stderr)"
	}
	let r = (run-nu $d "use restore.nu [restore-to]; restore-to app prod scratch --name Bad_Name --server-name ok")
	assert ((squash $r.stderr) | str contains "is no Cluster name") $r.stderr
	rm -rf $d
}

def test_the_printed_steps_name_the_server_they_are_for [] {
	print "test every kubectl line of the steps that remain names the context of the server the Cluster was made on, and step 0 says which, so the lake drop never runs on the source..."
	let d = (fake-world)
	"" | save -f ($d | path join lake_deployment)
	"" | save -f ($d | path join notready)
	let r = (run-nu $d "use restore.nu [restore-to]; restore-to app prod scratch --drop-lake --tunnelled --target-context ctx-old --ready-limit 1sec --poll 100ms")
	assert ($r.exit_code != 0)
	let lines = ($r.stderr | lines | where {|l| $l =~ '^[0-9]\. ' })
	assert ($lines | is-not-empty) $r.stderr
	assert ($lines.0 | str starts-with "0. open the tunnel to the server of the kubeconfig context ctx-old") $lines.0
	let kube = ($lines | skip 1 | where {|l| $l | str contains "kubectl" })
	assert ($kube | is-not-empty) "there are kubectl lines"
	assert ($kube | all {|l| not (($l | str replace -a "kubectl --context ctx-old" "") | str contains "kubectl") }) $"a kubectl line without the context: ($kube | str join ' | ')"
	assert ($kube | any {|l| $l | str contains "DROP DATABASE" }) "the lake drop is one of them"
	rm -rf $d
}

def test_the_options_are_refused_from_the_command_line [] {
	print "test the script refuses --follow without a folder to write, --server or --from-server without an app, and the new options with a drill..."
	let cases = [
		{args: [restore --to x --follow] say: "--follow needs --server-name"}
		{args: [restore --namespace n --cluster c --to x --server s] say: "go with an app"}
		{args: [restore --namespace n --cluster c --to x --from-server s] say: "go with an app"}
		{args: [drill --follow] say: "do not belong to `drill`"}
		{args: [drill --namespace n --cluster c --server s] say: "go with an app"}
		{args: [drill --from-server s] say: "do not belong to `drill`"}
		{args: [drill --archive-path p] say: "do not belong to `drill`"}
	]
	for c in $cases {
		let r = (do { cd $env.FILE_PWD; ^$nu.current-exe --no-config-file restore.nu ...$c.args | complete })
		assert ($r.exit_code != 0) $"($c.args | str join ' ') ran"
		assert ((squash $r.stderr) | str contains $c.say) $"($c.args | str join ' '): ($r.stderr)"
	}
}

# The whole script, `main`, over fake ssh, nc, kubectl and a real cue: one kubeconfig of the caller's with two contexts, each server's own
# tunnel, and a kubectl that says which context a call ran in.
def main-world [--drill, --google]: nothing -> string {
	let d = if $drill { fake-drill-world } else { fake-world }
	"contexts:\n- name: ctx-current\n- name: ctx-bonk\n- name: ctx-port2\n" | save -f ($d | path join base.yaml)
	r#'
#!/bin/sh
d="$(dirname "$0")"
echo "$*" >> "$d/ssh.log"
touch "$d/ssh_started"
exec sleep 60
'# | str trim --left | save -f ($d | path join ssh)
	"#!/bin/sh\nexit 0\n" | save -f ($d | path join nc)
	^chmod +x ($d | path join ssh) ($d | path join nc)
	mkdir ($d | path join app)
	'_s: *"current" | string @tag(server)
// the server port2 is the host of the default, on another API port
_h: [if _s == "port2" {"current"}, _s][0]
_p: [if _s == "port2" {6444}, 6443][0]
// each server has its own registry, by its own name and its own port
_rp: [if _s == "bonk" {5002}, 5001][0]
Node: {
	name: "app"
	namespace: "prod"
	context: "ctx-\(_s)"
	backups: {}
	api: {ssh: "deploy@\(_h).example", remotePort: _p}
	build: {builder: "local", registry: {host: "reg-\(_s).test:5000", port: _rp}}
}
' | (if ($drill or $google) { str replace 'backups: {}' 'backups: google: token: {project: "proj", provider: "projects/1/locations/global/workloadIdentityPools/pool-\(_s)/providers/prov-\(_s)", serviceAccount: "backup-app@proj.iam.gserviceaccount.com", audience: "pool-\(_s)"}' } else { $in }) | save -f ($d | path join app release.cue)
	$d
}

def --wrapped run-main [d: string, ...args: string]: nothing -> record {
	with-env {PATH: ([$d] | append $env.PATH), KUBECONFIG: ($d | path join base.yaml)} {
		cd $env.FILE_PWD
		^$nu.current-exe --no-config-file restore.nu restore --app ($d | path join app) ...$args | complete
	}
}

def test_main_reads_from_one_server_and_writes_on_another [] {
	print "test the whole restore, --from-server to --server: each server has its own tunnel and a kubeconfig made from the caller's, the source is read in its context and everything is made in the target's; the default server named by its tag is one tunnel, and the source's namespace is refused there..."
	let d = (main-world)
	let r = (run-main $d --to prod --follow --name app-return --server-name app-3 --from-server bonk)
	assert equal $r.exit_code 0 $"($r.stdout)($r.stderr)"
	let log = (open --raw ($d | path join ssh.log) | lines)
	assert equal ($log | length) 2 "one tunnel for each server"
	assert (($log | where {|l| $l | str contains "deploy@bonk.example" } | length) == 1) "the source's"
	assert (($log | where {|l| $l | str contains "deploy@current.example" } | length) == 1) "the target's"
	let ctx = (open --raw ($d | path join ctx.log) | lines)
	let reads = ($ctx | where {|l| $l =~ "get cluster app-db" })
	assert ($reads | is-not-empty) "the source is read"
	assert ($reads | all {|l| $l | str starts-with "ctx-bonk " }) $"reads in the source's context: ($reads | str join '; ')"
	# the policies are read in both: the source's, and what the target holds of them
	let pols = ($ctx | where {|l| $l =~ "get networkpolicy" })
	assert ($pols | any {|l| $l | str starts-with "ctx-bonk " }) "the source's policies"
	assert ($pols | any {|l| $l | str starts-with "ctx-current " }) "the target's policies"
	let writes = ($ctx | where {|l| $l =~ " create " })
	assert ($writes | is-not-empty) "something is made"
	assert ($writes | all {|l| $l | str starts-with "ctx-current " }) $"writes in the target's: ($writes | str join '; ')"
	rm -rf $d
	let e = (main-world)
	let same = (run-main $e --to prod --server current --server-name app-3)
	assert ($same.exit_code != 0)
	assert ((squash $same.stderr) | str contains "restore into another") $same.stderr
	assert equal (open --raw ($e | path join ssh.log) | lines | length) 1 "one tunnel"
	rm -rf $e
}

const TARGET_NODE = '{backups: {google: {token: {project: proj, provider: "projects/1/locations/global/workloadIdentityPools/p/providers/target", audience: "pool-t"}}}}'

def test_the_token_audience_of_the_target_is_the_one_asked_for [] {
	print "test on another server both the credential file and the token the Cluster asks for name the audience of the target's own render, whatever the target's namespace holds, and a render with none refuses before any write..."
	let want_file = "//iam.googleapis.com/projects/1/locations/global/workloadIdentityPools/p/providers/target"
	# the target holds nothing of the source's, only the credential file, or both the file and a Cluster: the source's audiences are never the ones made
	for has in [[] ["configmap/app-backup-google"] ["configmap/app-backup-google" "cluster/app-db"]] {
		let d = (target-world $has)
		"" | save -f ($d | path join keyless)
		let r = (run-nu $d $"use restore.nu [restore-to]; restore-to app prod prod --follow --name app-return --server-name app-3 --target-kubeconfig /old.yaml --target-node ($TARGET_NODE)")
		assert equal $r.exit_code 0 $"($has | to json): ($r.stdout)($r.stderr)"
		let made = (glob ($d | path join "stdin.*") | each {|f| open --raw $f | from json } | where {|x| ($x | get -o kind) != null })
		let token = (($made | where kind == Cluster | first).spec.projectedVolumeTemplate.sources | where {|x| ($x.serviceAccountToken? | default null) != null } | first)
		assert equal $token.serviceAccountToken.audience "pool-t" $"the token, target has ($has | to json)"
		let cms = ($made | where kind == ConfigMap)
		if ($has | any {|h| $h | str starts-with "configmap/" }) {
			# the target's file names that provider already: it is what would be written, so it is used as it is
			assert ($r.stdout | str contains "configmap/app-backup-google") "the target's own file is equal, so reused"
		} else {
			assert equal ($cms.0.data."credentials.json" | from json | get audience) $want_file $"the file, target has ($has | to json)"
		}
		rm -rf $d
	}
	# a file there that names another provider than the render's is not the render's: refused before the first write, never a file and a token that disagree
	let e = (target-world ["configmap/app-backup-google"])
	"" | save -f ($e | path join keyless)
	let differ = (run-nu $e $"use restore.nu [restore-to]; restore-to app prod prod --follow --name app-return --server-name app-3 --target-kubeconfig /old.yaml --target-node {backups: {google: {token: {project: proj, provider: 'projects/2/locations/global/workloadIdentityPools/z/providers/z', audience: z}}}}")
	assert ($differ.exit_code != 0)
	assert ((squash $differ.stderr) | str contains "differ from what this restore would write") $differ.stderr
	assert (not (open --raw ($e | path join calls.log) | str contains " create ")) "nothing written"
	rm -rf $e
	# a render with no sign-in, or one that gives the source's provider, is refused before the first write
	for node in ['{backups: {}}' '{backups: {google: {token: {project: proj, provider: "", audience: a}}}}' '{backups: {google: {token: {project: proj, provider: "projects/2/locations/global/workloadIdentityPools/z/providers/z", audience: ""}}}}' '{backups: {google: {token: {project: proj, provider: "projects/1/locations/global/workloadIdentityPools/p/providers/q", audience: a}}}}'] {
		let d = (target-world [])
		"" | save -f ($d | path join keyless)
		let r = (run-nu $d $"use restore.nu [restore-to]; restore-to app prod prod --follow --name app-return --server-name app-3 --target-kubeconfig /old.yaml --target-server bonk --target-node ($node)")
		assert ($r.exit_code != 0) $node
		assert ((squash $r.stderr) | str contains "Nothing was written") $"($node): ($r.stderr)"
		assert (not (open --raw ($d | path join calls.log) | str contains " create ")) "nothing written"
		rm -rf $d
	}
	# a keyless restore without --follow onto another server signs in as that server too
	let q = (target-world [])
	"" | save -f ($q | path join keyless)
	let pr = (run-nu $q $"use restore.nu [restore-to]; restore-to app prod prod --server-name app-3 --target-kubeconfig /old.yaml --target-node ($TARGET_NODE)")
	assert equal $pr.exit_code 0 $"($pr.stdout)($pr.stderr)"
	let pmade = (glob ($q | path join "stdin.*") | each {|f| open --raw $f | from json } | where {|x| ($x | get -o kind) != null })
	let ptoken = (($pmade | where kind == Cluster | first).spec.projectedVolumeTemplate.sources | where {|x| ($x.serviceAccountToken? | default null) != null } | first)
	assert equal $ptoken.serviceAccountToken.audience "pool-t" "a plain restore: the token"
	assert equal ($pmade | where kind == ConfigMap | first | get data."credentials.json" | from json | get audience) $want_file "a plain restore: the file"
	rm -rf $q
	# a store that signs in with no token volume needs no render's sign-in
	let k = (target-world [])
	let plain = (run-nu $k "use restore.nu [restore-to]; restore-to app prod prod --follow --name app-return --server-name app-3 --target-kubeconfig /old.yaml --target-node {backups: {google: {token: {project: proj, provider: projects/1/locations/global/workloadIdentityPools/p/providers/target, audience: p-target}}}}")
	assert equal $plain.exit_code 0 $"($plain.stdout)($plain.stderr)"
	rm -rf $k
}

def test_only_the_token_the_credential_file_reads_gets_the_audience [] {
	print "test target-sign-in changes the audience of the projected token at the credential file's path only, and refuses when no token is there..."
	let file = {type: "external_account", audience: "//iam.googleapis.com/projects/1/x/providers/old", credential_source: {file: "/projected/token"}}
	let g = {
		projectedVolumeTemplate: {sources: [{serviceAccountToken: {path: "other", audience: "keep", expirationSeconds: 3600}} {serviceAccountToken: {path: "token", audience: "old", expirationSeconds: 3600}}]}
		env: []
		configmap: {metadata: {name: "c"}, data: {"credentials.json": ($file | to json)}}
	}
	let node = {backups: {google: {token: {project: proj, provider: "projects/2/x/providers/new", audience: "new-aud"}}}}
	let made = (target-sign-in $g $node "bonk")
	assert equal ($made.projectedVolumeTemplate.sources | get serviceAccountToken.audience) ["keep" "new-aud"]
	assert equal ($made.configmap.data."credentials.json" | from json | get audience) "//iam.googleapis.com/projects/2/x/providers/new"
	let lost = ($g | update projectedVolumeTemplate.sources [{serviceAccountToken: {path: "other", audience: "keep", expirationSeconds: 3600}}])
	let said = (try { target-sign-in $lost $node "bonk" | ignore; "no error" } catch {|e| $e.msg })
	assert ($said | str contains "has no token at that path") $said
	let empty = (try { target-sign-in $g {backups: {google: {token: {project: proj, provider: "p", audience: ""}}}} "bonk" | ignore; "no error" } catch {|e| $e.msg })
	assert ($empty | str contains "has no backups.google.token") $empty
}

def test_a_following_cluster_is_no_drill_and_the_archive_path_keeps_the_scheme [] {
	print "test a drill's Cluster cannot follow, and an archive path on another kind of storage than the store is refused before a write..."
	let said = (try { recovery-cluster (live) "c" "app-2" "app-backup" --archive-as app-3 --follow --drill | ignore; "no error" } catch {|e| $e.msg })
	assert ($said | str contains "does not follow") $said
	let d = (fake-world)
	"" | save -f ($d | path join keytoken)
	let r = (run-nu $d "use restore.nu [restore-to]; restore-to app prod scratch --follow --server-name app-3 --archive-path s3://b/app-3")
	assert ($r.exit_code != 0)
	assert ((squash $r.stderr) | str contains "another kind of storage") $r.stderr
	assert (not (open --raw ($d | path join calls.log) | str contains " create ")) "nothing written"
	rm -rf $d
}

def test_main_hands_on_the_context_and_the_archive_path_on_both_paths [] {
	print "test main gives the printed steps the target's context and the store the archive path, whether the target is the same server or another, and takes another API port of the same host for another server..."
	for case in [{args: [--from-server bonk], ctx: "ctx-current", servers: 2} {args: [--from-server bonk --server bonk], ctx: "ctx-bonk", servers: 1}] {
		let d = (main-world --google)
		"" | save -f ($d | path join keytoken)
		# a Cluster create refused ends the run with the steps that remain, which name the server
		"" | save -f ($d | path join failcluster)
		let r = (run-main $d --to scratch --follow --name app-return --server-name app-3 --archive-path gs://b/app-3 ...$case.args)
		assert ($r.exit_code != 0) "the Cluster is refused"
		# the sign-in is the target's own render: the server `current` in the first case (the second is the same server, which keeps the source's)
		if $case.ctx == "ctx-current" {
			let made = (glob ($d | path join "stdin.*") | each {|f| open --raw $f | from json } | where {|x| ($x | get -o kind) != null })
			let tok = (($made | where kind == Cluster | first).spec.projectedVolumeTemplate.sources | where {|x| ($x.serviceAccountToken? | default null) != null } | first)
			assert equal $tok.serviceAccountToken.audience "pool-current" "the token names the target's render"
			assert ($made | where kind == ConfigMap | first | get data."credentials.json" | str contains "providers/prov-current") "the file names the target's provider"
		}
		assert ($r.stderr | str contains $"kubectl --context ($case.ctx)") $"($case.args | str join ' '): ($r.stderr)"
		let made = (glob ($d | path join "stdin.*") | each {|f| open --raw $f | from json } | where {|x| ($x | get -o kind) != null })
		assert ("app-return-archive" in ($made | where kind == ObjectStore | get metadata.name)) $"the archive path reached the store: ($case.args | str join ' ')"
		assert equal (open --raw ($d | path join ssh.log) | lines | length) $case.servers
		rm -rf $d
	}
	# a render for the other server with no sign-in is refused at once, nothing made
	let n = (main-world)
	"" | save -f ($n | path join keytoken)
	let bare = (run-main $n --to scratch --follow --name app-return --server-name app-3 --from-server bonk)
	assert ($bare.exit_code != 0)
	assert ((squash $bare.stderr) | str contains "has no backups.google.token") $bare.stderr
	assert (not (open --raw ($n | path join calls.log) | str contains " create ")) "nothing written"
	rm -rf $n
	let p = (main-world)
	run-main $p --to prod --server port2 --server-name app-3 | ignore
	assert equal (open --raw ($p | path join ssh.log) | lines | length) 2 "the same host on another port is another server"
	rm -rf $p
}

def test_a_database_that_is_no_app_gets_the_name_it_is_given [] {
	print "test restore --namespace --cluster --follow --name makes the Cluster, its stores and its policies under --name, not under the name the app is derived from..."
	let d = (fake-world)
	[(netpol "app-db-ingress" "app-db")] | wrap items | to json | save -f ($d | path join netpols)
	let r = (with-env {PATH: ([$d] | append $env.PATH)} {
		cd $env.FILE_PWD
		^$nu.current-exe --no-config-file restore.nu restore --namespace prod --cluster app-db --to scratch --follow --name app-copy --server-name app-3 | complete
	})
	assert equal $r.exit_code 0 $"($r.stdout)($r.stderr)"
	let made = (glob ($d | path join "stdin.*") | each {|f| open --raw $f | from json } | where {|x| ($x | get -o kind) != null })
	assert equal ($made | where kind == Cluster | get metadata.name) ["app-copy"]
	assert equal ($made | where kind == ObjectStore | get metadata.name) ["app-copy-backup"]
	assert equal ($made | where kind == Backup | get metadata.name) ["app-copy-first"]
	assert equal ($made | where kind == NetworkPolicy | get metadata.name) ["app-copy-ingress"]
	rm -rf $d
}

# The app's render for a server, as `render node-config` gives it: the token of its backups at Google, one pool for each server.
def pool-node [pool: string]: nothing -> record {
	{backups: {google: {token: {project: "proj", provider: $"projects/1/locations/global/workloadIdentityPools/($pool)/providers/prov-($pool)", serviceAccount: "backup-app@proj.iam.gserviceaccount.com", audience: $pool}}}}
}

def test_the_sign_in_of_another_server_comes_from_its_render [] {
	print "test the sign-in for another server is built from that server's render alone: its audience in the token, its provider and the read-only login in the credential file; a render with none is refused..."
	let g = (node-google (pool-node "pool-new") "app-backup" --server new)
	let token = ($g.projectedVolumeTemplate.sources | where {|x| ($x.serviceAccountToken? | default null) != null } | first)
	assert equal $token.serviceAccountToken {path: "token", audience: "pool-new", expirationSeconds: 3600}
	let file = ($g.configmap.data."credentials.json" | from json)
	assert equal $file.audience "//iam.googleapis.com/projects/1/locations/global/workloadIdentityPools/pool-new/providers/prov-pool-new"
	assert equal $file.service_account_impersonation_url "https://iamcredentials.googleapis.com/v1/projects/-/serviceAccounts/backup-restore@proj.iam.gserviceaccount.com:generateAccessToken"
	assert equal $file.credential_source {file: "/projected/token"}
	assert equal $g.configmap.metadata.name "app-backup-google"
	assert equal ($g.projectedVolumeTemplate.sources | get -o 1.configMap.name) "app-backup-google" "the volume carries the file"
	assert equal $g.env [{name: "GOOGLE_APPLICATION_CREDENTIALS", value: "/projected/credentials.json"} {name: "GOOGLE_CLOUD_PROJECT", value: "proj"}]
	for none in [{} {backups: {}} {backups: {google: {}}}] {
		let said = (try { node-google $none "app-backup" --server new; "no error" } catch {|e| $e.msg })
		assert ($said | str contains "the server new has no backups.google.token") $said
	}
}

def drill-on [d: string, node: record, ...extra: string]: nothing -> record {
	let n = ($d | path join node.json)
	$node | to json | save -f $n
	run-nu $d $"use restore.nu [drill]; drill app prod --target-kubeconfig /t.yaml --target-node \(open ($n)\) --target-server new ($extra | str join ' ')"
}

def test_a_drill_on_another_server_reads_here_and_writes_there [] {
	print "test a drill on another server reads the database, its store and its Secrets from the current server and makes the namespace, the store, the scratch database and the counts on the other; here are written only the base backup and the closed WAL..."
	let d = (fake-drill-world)
	let r = (drill-on $d (pool-node "pool-new"))
	assert equal $r.exit_code 0 $"($r.stdout)($r.stderr)"
	assert ($r.stdout | str contains "has exactly the rows it had at 0/5000060") $r.stdout
	let log = (open --raw ($d | path join kube.log) | lines)
	let here = ($log | where {|l| $l | str starts-with "none " })
	let there = ($log | where {|l| $l | str starts-with "/t.yaml " })
	assert ($there | is-not-empty) "something is made there"
	let writes = {|ls| $ls | where {|l| $l =~ " apply | create | delete |pg_switch_wal|pg_create_restore_point" } }
	let local_writes = (do $writes $here)
	assert equal ($local_writes | length) 3 $"only the backup, the restore point and the switch are written here: ($local_writes | str join '; ')"
	assert (($local_writes | where {|l| $l =~ " apply -f -" } | length) == 1) "the base backup"
	assert ($local_writes | any {|l| $l =~ "pg_create_restore_point" }) "the restore point"
	assert ($local_writes | any {|l| $l =~ "pg_switch_wal" }) "the switch"
	assert (not ($here | any {|l| $l =~ "restore-drill" or $l =~ "drill-db" })) $"nothing of the scratch here: ($here | str join '; ')"
	assert ($there | all {|l| not ($l =~ "app-db" and not ($l =~ "-n restore-drill")) }) "no read of the live database there"
	for want in ["get namespace/restore-drill" "create namespace restore-drill" "-n restore-drill create -f -" "exec -i drill-db-1" "delete namespace restore-drill"] {
		assert ($there | any {|l| $l | str contains $want }) $"($want) on the other server: ($there | str join '; ')"
	}
	assert ($here | any {|l| $l =~ "get cluster app-db" and $l =~ "-o json" }) "the Cluster is read here"
	assert ($here | any {|l| $l =~ "exec -i app-db-1" }) "the live counts are read here"
	assert ($there | all {|l| not ($l | str contains "exec -i app-db-1") }) "the live database is never counted there"
	# every read of the live namespace is on the app's own server: the store, the Cluster and the Secrets read from the wrong one would still pass the rest
	let prod = ($log | where {|l| $l =~ " -n prod " })
	assert (($prod | length) >= 5) $"the live namespace is read: ($prod | str join '; ')"
	assert ($prod | all {|l| $l | str starts-with "none " }) $"every call in prod runs on the app's own server: ($prod | where {|l| not ($l | str starts-with 'none ') } | str join '; ')"
	assert ($there | all {|l| $l !~ " -n prod " }) "nothing of prod on the other server"
	let cluster = (applied $d | where kind == "Cluster" | last)
	assert equal $cluster.spec.imageName "i" "the scratch database runs the source's image"
	rm -rf $d
}

def test_a_drill_on_another_server_signs_in_with_that_servers_pool_whatever_the_live_one_has [] {
	print "test on another server a Google store is signed in to with the render's pool, for a keyless live database and for one with a stored key (with or without token pieces): no key named, no Secret copied, and the token and the credential file name the other server's pool..."
	for live in [keyless keytoken keyonly] {
		let d = (fake-drill-world)
		"" | save -f ($d | path join $live)
		let r = (drill-on $d (pool-node "pool-new"))
		assert equal $r.exit_code 0 $"($live): ($r.stdout)($r.stderr)"
		let log = (open --raw ($d | path join calls.log) | lines)
		assert (not ($log | any {|l| $l =~ "get secret" })) $"($live): no Secret of the live database is read: ($log | str join '; ')"
		let made = (applied $d)
		assert ($made | where kind == "Secret" | is-empty) $"($live): no Secret is made"
		let store = ($made | where kind == "ObjectStore" | first)
		assert equal $store.spec.configuration.googleCredentials {gkeEnvironment: true} $"($live): the scratch store names no key"
		assert ($store.spec | get -o retentionPolicy | is-empty) $"($live): the scratch store prunes nothing of the one it reads"
		assert equal $store.spec.configuration.destinationPath "gs://b/app"
		let cluster = ($made | where kind == "Cluster" | last)
		let token = ($cluster.spec.projectedVolumeTemplate.sources | where {|x| ($x.serviceAccountToken? | default null) != null } | first)
		assert equal $token.serviceAccountToken.audience "pool-new" $"($live): the token's audience is the other server's pool"
		let file = (($made | where kind == "ConfigMap" | first).data."credentials.json" | from json)
		assert ($file.audience | str contains "workloadIdentityPools/pool-new/providers/prov-pool-new") $"($live): the credential file's provider: ($file.audience)"
		assert ($file.service_account_impersonation_url | str contains "serviceAccounts/backup-restore@proj.") $"($live): it signs in as backup-restore"
		assert equal ($made | where kind == "ConfigMap" | length) 1
		rm -rf $d
	}
	# a store that is not at Google keeps what it had: its key's Secret is copied there, and no sign-in is made up
	let s3 = (fake-drill-world)
	let r = (drill-on $s3 {})
	assert equal $r.exit_code 0 $"($r.stdout)($r.stderr)"
	let made = (applied $s3)
	assert ($made | where kind == "Secret" | is-not-empty) "an S3 store's Secret is copied"
	assert ($made | where kind == "ConfigMap" | is-empty) "and no credential file is made"
	rm -rf $s3
}

def test_a_drill_on_another_server_refuses_before_any_write [] {
	print "test a drill on another server writes nothing, here or there, when the render has no sign-in for a Google store, or when restore-drill is already on that server; and a drill on the app's own server is what it was..."
	for live in [keyless keytoken] {
		let d = (fake-drill-world)
		"" | save -f ($d | path join $live)
		let r = (drill-on $d {backups: {}})
		assert ($r.exit_code != 0) "refused"
		assert ((squash $r.stderr) | str contains "has no backups.google.token") $r.stderr
		let log = (open --raw ($d | path join calls.log) | lines)
		assert (not ($log | any {|l| $l =~ " apply | create | delete |pg_switch_wal|pg_create_restore_point|exec" })) $"($live): nothing written: ($log | str join '; ')"
		rm -rf $d
	}
	# a token with no provider or no audience is no sign-in: refused before the first write, as a render with none
	for token in [{project: proj, provider: "", audience: a} {project: proj, provider: "projects/2/locations/global/workloadIdentityPools/z/providers/z", audience: ""}] {
		let d = (fake-drill-world)
		"" | save -f ($d | path join keyless)
		let r = (drill-on $d {backups: {google: {token: $token}}})
		assert ($r.exit_code != 0) "refused"
		assert ((squash $r.stderr) | str contains "has no backups.google.token") $r.stderr
		let log = (open --raw ($d | path join calls.log) | lines)
		assert (not ($log | any {|l| $l =~ " apply | create | delete |pg_switch_wal|pg_create_restore_point|exec" })) $"nothing written: ($log | str join '; ')"
		rm -rf $d
	}
	let e = (fake-drill-world)
	"/t.yaml" | save -f ($e | path join nsexists)
	let r = (drill-on $e {})
	assert ($r.exit_code != 0) "the namespace is there"
	assert ((squash $r.stderr) | str contains "namespace restore-drill exists") $r.stderr
	let log = (open --raw ($e | path join calls.log) | lines)
	assert (not ($log | any {|l| $l =~ " apply | create | delete |pg_switch_wal|pg_create_restore_point|exec" })) $"nothing written: ($log | str join '; ')"
	rm -rf $e
	# without a target the drill is as before: one server, no other kubeconfig, and a namespace of that name refuses it
	let o = (fake-drill-world)
	"" | save -f ($o | path join keyless)
	let ok = (run-nu $o "use restore.nu [drill]; drill app prod")
	assert equal $ok.exit_code 0 $"($ok.stdout)($ok.stderr)"
	assert (open --raw ($o | path join kube.log) | lines | all {|l| $l | str starts-with "none " }) "one server"
	assert (((applied $o) | where kind == "ConfigMap" | first | get data."credentials.json" | from json | get audience) | str contains "providers/q") "the live one's file"
	rm -rf $o
}

def test_a_drill_on_another_server_compares_every_table_and_deletes_its_namespace_there [] {
	print "test a difference fails a drill on another server, the namespace is deleted there whatever happened, and a deletion that fails is said..."
	let d = (fake-drill-world)
	let f = ($d | path join counts.json)
	{lsn: "0/5000060", databases: ["app" "other"], skipped: [], tables: [{table: "app/public.a", rows: 4} {table: "app/public.e", rows: 0} {table: "other/public.a", rows: 3} {table: "other/public.e", rows: 0}]} | to json | save -f $f
	let named = $"--named \(given-point 20261101T030000 0/5000060 ($f)\)"
	let n = ($d | path join node.json)
	(pool-node "pool-new") | to json | save -f $n
	let code = $"use restore.nu [drill given-point]; drill app prod --target-kubeconfig /t.yaml --target-node \(open ($n)\) --target-server new ($named)"
	let bad = (run-nu $d $code)
	assert ($bad.exit_code != 0) "a difference fails"
	assert ((squash $bad.stderr) | str contains "app/public.a: 4 rows at the recovery point, 3 restored") $bad.stderr
	let log = (open --raw ($d | path join kube.log) | lines)
	assert ($log | any {|l| $l =~ "^/t.yaml .*delete namespace restore-drill" }) "deleted on the other server"
	assert (not ($log | any {|l| $l =~ "^none .*delete namespace" })) "never on the app's own"
	"" | save -f ($d | path join delfail)
	let both = (run-nu $d $code)
	assert ($both.exit_code != 0)
	let said = (squash $both.stderr)
	assert ($said | str contains "app/public.a: 4 rows at the recovery point, 3 restored") $said
	assert ($said | str contains "deleting the scratch namespace restore-drill failed") $said
	rm -f $f ($d | path join delfail)
	rm -rf $d
}

def test_main_drills_on_another_server_through_its_own_tunnel [] {
	print "test the whole drill --server: a tunnel for each server, the database read in the app's own context, the scratch made in the other's, the pool of that server's render; naming the app's own server is one tunnel and the drill as before..."
	let d = (main-world --drill)
	"" | save -f ($d | path join keyless)
	let r = (run-main-drill $d --server bonk)
	assert equal $r.exit_code 0 $"($r.stdout)($r.stderr)"
	let tunnels = (open --raw ($d | path join ssh.log) | lines)
	assert equal ($tunnels | length) 2 "one tunnel for each server"
	let ctx = (open --raw ($d | path join ctx.log) | lines)
	assert ($ctx | where {|l| $l =~ "get cluster app-db" or $l =~ "exec -i app-db-1" } | all {|l| $l | str starts-with "ctx-current " }) "the database is read in the app's own context"
	let prod = ($ctx | where {|l| $l =~ " -n prod " })
	assert (($prod | length) >= 5) "the live namespace is read"
	assert ($prod | all {|l| $l | str starts-with "ctx-current " }) $"every call in prod is in the app's own context: ($prod | where {|l| not ($l | str starts-with 'ctx-current ') } | str join '; ')"
	assert ($r.stdout | str contains "on server bonk: deploy@bonk.example, context ctx-bonk") $"the pass line names the server it was tested on: ($r.stdout)"
	let there = ($ctx | where {|l| $l =~ "restore-drill" or $l =~ "drill-db" })
	assert ($there | is-not-empty) "the scratch is made"
	assert ($there | all {|l| $l | str starts-with "ctx-bonk " }) $"all of the scratch on the other server: ($there | str join '; ')"
	let made = (applied $d)
	let token = (($made | where kind == "Cluster" | last).spec.projectedVolumeTemplate.sources | where {|x| ($x.serviceAccountToken? | default null) != null } | first)
	assert equal $token.serviceAccountToken.audience "pool-bonk" "the render of that server"
	rm -rf $d
	let e = (main-world --drill)
	"" | save -f ($e | path join keyless)
	let same = (run-main-drill $e --server current)
	assert equal $same.exit_code 0 $"($same.stdout)($same.stderr)"
	assert equal (open --raw ($e | path join ssh.log) | lines | length) 1 "one tunnel"
	assert ($same.stdout | str contains "--server current is the app's own server (deploy@current.example, context ctx-current): no other server was tested") $same.stdout
	assert (open --raw ($e | path join ctx.log) | lines | where {|l| $l !~ "config view" } | all {|l| $l | str starts-with "ctx-current " }) "all on the app's own"
	assert ((applied $e | where kind == "ConfigMap" | first | get data."credentials.json" | from json | get audience) | str contains "providers/q") "the live one's file, as before"
	rm -rf $e
}

def --wrapped run-main-drill [d: string, ...args: string]: nothing -> record {
	with-env {PATH: ([$d] | append $env.PATH), KUBECONFIG: ($d | path join base.yaml)} {
		cd $env.FILE_PWD
		^$nu.current-exe --no-config-file restore.nu drill --app ($d | path join app) ...$args | complete
	}
}

# crane, as the registries answer it: `crane.state` holds `<ref> <digest>` for what each registry has; a copy adds the destination (by tag and by digest) unless `copyfail`, and with `badcopy` reports another digest.
def fake-crane [d: string] {
	r#'
#!/bin/sh
d="$(dirname "$0")"
echo "$*" >> "$d/crane.log"
sub=$1; shift
[ "$1" = --insecure ] && shift
case "$sub" in
  manifest) [ -f "$d/manifestfail" ] && { echo "net/http: TLS handshake timeout" >&2; exit 1; }; grep -q "^$1 " "$d/crane.state" 2>/dev/null && { echo '{}'; exit 0; }; echo "MANIFEST_UNKNOWN" >&2; exit 1 ;;
  digest) case "$1" in *drill-*) ;; *) [ -f "$d/tagreadfail" ] && { echo "net/http: TLS handshake timeout" >&2; exit 1; } ;; esac
    l=$(grep "^$1 " "$d/crane.state" 2>/dev/null | head -1); [ -n "$l" ] && { echo "${l#* }"; exit 0; }; echo "MANIFEST_UNKNOWN" >&2; exit 1 ;;
  copy)
    [ -f "$d/copyfail" ] && { echo "connection refused" >&2; exit 1; }
    l=$(grep "^$1 " "$d/crane.state" 2>/dev/null | head -1); [ -n "$l" ] || { echo "MANIFEST_UNKNOWN $1" >&2; exit 1; }
    dg="${l#* }"; [ -f "$d/badcopy" ] && dg=sha256:other
    echo "$2 $dg" >> "$d/crane.state"; echo "${2%:*}@$dg $dg" >> "$d/crane.state"; exit 0 ;;
esac
exit 0
'# | str trim --left | save -f ($d | path join crane)
	^chmod +x ($d | path join crane)
}

const DG = "sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
const REGS = '{own: "127.0.0.1:5000", target_own: "reg-b.test:5000", source: "127.0.0.1:41001", target: "127.0.0.1:41002"}'

# A world with a database image in the server's own registry, crane, and the source registry holding it.
def image-world [world: string, --other-has: list<string> = []]: nothing -> string {
	let d = if $world == "drill" { fake-drill-world } else { fake-world }
	$"127.0.0.1:5000/app-database-base:17@($DG)" | save -f ($d | path join image)
	fake-crane $d
	([$"127.0.0.1:41001/app-database-base@($DG) ($DG)"] | append $other_has | str join "\n") + "\n" | save -f ($d | path join crane.state)
	$d
}

def image-run [world: string, d: string, images: string = $REGS]: nothing -> record {
	if $world == "drill" {
		let n = ($d | path join node.json)
		{} | to json | save -f $n
		run-nu $d $"use restore.nu [drill]; drill app prod --target-kubeconfig /t.yaml --target-node \(open ($n)\) --target-server new --images ($images)"
	} else {
		run-nu $d $"use restore.nu [restore-to]; restore-to app prod prod --server-name app-3 --target-kubeconfig /other.yaml --images ($images)"
	}
}

def made-cluster [d: string]: nothing -> record {
	applied $d | where kind == "Cluster" | last
}

def test_the_database_image_is_put_in_the_other_servers_registry_by_each_command [] {
	print "test a drill and a restore on another server copy a database image of the server's own registry into the target's registry, by digest, to a tag of its own, read it back, and make the Cluster with its name on the target; an image from elsewhere is left alone..."
	let ref = $"127.0.0.1:5000/app-database-base:17@($DG)"
	let p = (image-plan $ref ({own: "127.0.0.1:5000", target_own: "reg-b.test:5000", source: "x", target: "y"}))
	assert equal $p {repo: "app-database-base", tag: "17", digest: $DG, target_ref: $"reg-b.test:5000/app-database-base:17@($DG)"}
	assert equal (image-plan "ghcr.io/cloudnative-pg/postgresql:17" ({own: "127.0.0.1:5000", target_own: "a", source: "x", target: "y"})) null
	assert equal (image-plan $ref null) null "one server: nothing to copy"
	for world in [drill restore] {
		let d = (image-world $world)
		let r = (image-run $world $d)
		assert equal $r.exit_code 0 $"($world): ($r.stdout)($r.stderr)"
		let log = (open --raw ($d | path join crane.log) | lines)
		assert ($log | any {|l| $l == $"copy --insecure 127.0.0.1:41001/app-database-base@($DG) 127.0.0.1:41002/app-database-base:drill-aaaaaaaaaaaa" }) $"($world): copied by digest from the source's registry to the target's: ($log | str join '; ')"
		assert ($log | any {|l| $l == "digest --insecure 127.0.0.1:41002/app-database-base:drill-aaaaaaaaaaaa" }) $"($world): the digest is read back"
		assert equal (made-cluster $d).spec.imageName $"reg-b.test:5000/app-database-base:17@($DG)" $"($world): the Cluster runs the image by the target's own name"
		rm -rf $d
		# already there by digest: no copy
		let e = (image-world $world --other-has [$"127.0.0.1:41002/app-database-base@($DG) ($DG)"])
		let r2 = (image-run $world $e)
		assert equal $r2.exit_code 0 $"($world): ($r2.stdout)($r2.stderr)"
		assert (not (open --raw ($e | path join crane.log) | str contains "copy")) $"($world): nothing is copied that the target has"
		assert equal (made-cluster $e).spec.imageName $"reg-b.test:5000/app-database-base:17@($DG)" $"($world): its name there"
		rm -rf $e
		# an image from anywhere else, and a run on one server, call crane for nothing
		let f = (image-world $world)
		"ghcr.io/cloudnative-pg/postgresql:17" | save -f ($f | path join image)
		assert equal (image-run $world $f).exit_code 0
		let same = (image-run $world $f "null")
		assert equal $same.exit_code 0 $"($world): ($same.stdout)($same.stderr)"
		assert (not ($f | path join crane.log | path exists)) $"($world): crane is not called"
		rm -rf $f
	}
}

def test_the_image_copy_refuses_before_any_write_and_never_moves_a_tag [] {
	print "test an image that cannot be copied, or whose digest cannot be confirmed, or that names no digest, refuses a drill and a restore before any database, namespace or backup, and the target's tags are neither read nor moved..."
	for world in [drill restore] {
		for case in [{flag: copyfail, say: "could not be copied there"} {flag: badcopy, say: "could not be confirmed as sha256:aaaa"}] {
			let d = (image-world $world)
			"" | save -f ($d | path join $case.flag)
			let r = (image-run $world $d)
			assert ($r.exit_code != 0) $"($world) ($case.flag)"
			let said = (squash $r.stderr)
			assert ($said | str contains $case.say) $"($world) ($case.flag): ($said)"
			assert ($said | str contains "No database, namespace or backup was written; the target's registry may hold part of the image") $said
			assert (not ($said | str contains "on either server")) "the registry may hold part: it is not said to be untouched"
			let log = (open --raw ($d | path join calls.log) | lines)
			assert (not ($log | any {|l| $l =~ " apply | create | delete |pg_switch_wal|pg_create_restore_point" })) $"($world) ($case.flag): nothing written: ($log | str join '; ')"
			rm -rf $d
		}
		let n = (image-world $world)
		"127.0.0.1:5000/app-database-base:17" | save -f ($n | path join image)
		let r = (image-run $world $n)
		assert ($r.exit_code != 0)
		assert ((squash $r.stderr) | str contains "names no digest") $r.stderr
		rm -rf $n
		# the target holds tag 17 with another digest, and a read of tags would fail: its tags are never asked for, and the copy goes to a tag of its own
		let t = (image-world $world --other-has ["127.0.0.1:41002/app-database-base:17 sha256:bbbb"])
		"" | save -f ($t | path join tagreadfail)
		let ok = (image-run $world $t)
		assert equal $ok.exit_code 0 $"($world): ($ok.stdout)($ok.stderr)"
		let log = (open --raw ($t | path join crane.log) | lines)
		assert (not ($log | any {|l| $l =~ ":17" and ($l | str starts-with "digest") })) $"($world): the target's tag is never read: ($log | str join '; ')"
		let copies = ($log | where {|l| $l | str starts-with "copy " })
		assert equal ($copies | length) 1
		assert ($copies.0 | str ends-with "127.0.0.1:41002/app-database-base:drill-aaaaaaaaaaaa") $"($world): ($copies.0)"
		rm -rf $t
		# a manifest read that fails (the fake answers an error for it) costs one more copy and moves nothing
		let m = (image-world $world --other-has [$"127.0.0.1:41002/app-database-base@($DG) ($DG)"])
		"" | save -f ($m | path join manifestfail)
		let mr = (image-run $world $m)
		assert equal $mr.exit_code 0 $"($world): ($mr.stdout)($mr.stderr)"
		assert ((open --raw ($m | path join crane.log) | lines | where {|l| $l | str starts-with "copy " } | length) == 1) $"($world): one more copy"
		rm -rf $m
	}
}

def test_without_crane_a_drill_refuses_and_a_restore_goes_on_with_a_warning [] {
	print "test without crane a drill on another server refuses before any write, and a restore, which worked without it, goes on with a warning and the image's name on the target..."
	for world in [drill restore] {
		let d = (image-world $world)
		rm -f ($d | path join crane)
		let r = (do { with-env {PATH: [$d "/usr/bin" "/bin"]} { cd $env.FILE_PWD
			if $world == "drill" {
				let n = ($d | path join node.json)
				{} | to json | save -f $n
				^$nu.current-exe --no-config-file -c $"use restore.nu [drill]; drill app prod --target-kubeconfig /t.yaml --target-node \(open ($n)\) --target-server new --images ($REGS)" | complete
			} else {
				^$nu.current-exe --no-config-file -c $"use restore.nu [restore-to]; restore-to app prod prod --server-name app-3 --target-kubeconfig /other.yaml --images ($REGS)" | complete
			} } })
		if $world == "drill" {
			assert ($r.exit_code != 0) "the drill refuses"
			assert ((squash $r.stderr) | str contains "crane is not installed. No database, namespace or backup was written") $r.stderr
			assert (not (open --raw ($d | path join calls.log) | lines | any {|l| $l =~ " apply | create | delete |pg_switch_wal|pg_create_restore_point" })) "nothing written"
		} else {
			assert equal $r.exit_code 0 $"($r.stdout)($r.stderr)"
			assert ($r.stderr | str contains "WARNING: crane is not installed") $r.stderr
			assert equal (made-cluster $d).spec.imageName $"reg-b.test:5000/app-database-base:17@($DG)"
		}
		rm -rf $d
	}
}

def test_a_drill_on_another_server_checks_what_the_server_needs_before_the_first_write [] {
	print "test a drill on another server writes nothing, here or there, when the server cannot be reached to look for restore-drill, lacks the Cluster or the ObjectStore kind, or lacks the storage class the source names; and what the app's own server lacks is no matter..."
	let writes = " apply | create | delete |pg_switch_wal|pg_create_restore_point|exec"
	let nsc = "storageclass/local-path"
	for case in [
		{missing: "customresourcedefinition/clusters.postgresql.cnpg.io", say: "has no clusters.postgresql.cnpg.io"}
		{missing: "customresourcedefinition/objectstores.barmancloud.cnpg.io", say: "has no objectstores.barmancloud.cnpg.io"}
		{missing: $nsc, say: "has no storage class local-path"}
	] {
		let d = (fake-drill-world)
		$"($case.missing) /t.yaml\n" | save -f ($d | path join missing)
		let r = (drill-on $d {})
		assert ($r.exit_code != 0) $case.missing
		assert ((squash $r.stderr) | str contains $case.say) $"($case.missing): ($r.stderr)"
		let log = (open --raw ($d | path join calls.log) | lines)
		assert (not ($log | any {|l| $l =~ $writes })) $"($case.missing): nothing written: ($log | str join '; ')"
		rm -rf $d
		# missing on the app's own server only: the checks are about the other one
		let o = (fake-drill-world)
		$"($case.missing) none\n" | save -f ($o | path join missing)
		let ok = (drill-on $o {})
		assert equal $ok.exit_code 0 $"($case.missing) only on the app's own server: ($ok.stdout)($ok.stderr)"
		rm -rf $o
	}
	let u = (fake-drill-world)
	"/t.yaml\n" | save -f ($u | path join nsunreachable)
	let r = (drill-on $u {})
	assert ($r.exit_code != 0) "unreachable"
	assert ((squash $r.stderr) | str contains "reading namespace/restore-drill failed") $r.stderr
	assert (not (open --raw ($u | path join calls.log) | lines | any {|l| $l =~ $writes })) "nothing written"
	rm -rf $u
	# the app's own server unreachable is no empty one either
	let o = (fake-drill-world)
	"none\n" | save -f ($o | path join nsunreachable)
	let r = (run-nu $o "use restore.nu [drill]; drill app prod")
	assert ($r.exit_code != 0) "the live server is unreachable"
	assert (not (open --raw ($o | path join calls.log) | lines | any {|l| $l =~ " apply |pg_switch_wal|pg_create_restore_point" })) "no backup"
	rm -rf $o
}

def test_a_drill_that_is_not_ready_says_why_and_still_deletes_its_namespace [] {
	print "test a scratch Cluster that never gets ready ends with its phase, the pods' waiting reasons and conditions and the recovery job's log, all read on the other server with a time limit, a read that fails changes neither the error nor the deletion, and the namespace is deleted there with a time limit..."
	for evfail in [false true] {
		let d = (fake-drill-world)
		"" | save -f ($d | path join notready)
		if $evfail { "" | save -f ($d | path join evfail) }
		let n = ($d | path join node.json)
		(pool-node "pool-new") | to json | save -f $n
		let r = (run-nu $d $"use restore.nu [drill]; drill app prod --target-kubeconfig /t.yaml --target-node \(open ($n)\) --target-server new --ready-limit 0sec --poll 0sec")
		assert ($r.exit_code != 0)
		let said = (squash $r.stderr)
		assert ($said | str contains "the restore was not ready in 0sec") $said
		assert ($said | str contains "Cluster phase: Setting up primary") $said
		assert ($said | str contains "phaseReason: Waiting for the instances to become active") $said
		assert ($said | str contains "drill-db-1-full-recovery-x/full-recovery ImagePullBackOff: pull failed") $said
		assert ($said | str contains "drill-db-2 PodScheduled Unschedulable: 0/1 nodes have storage class") $said
		if $evfail { assert ($said | str contains "recovery job's last lines: could not be read") $said } else { assert ($said | str contains "barman plugin missing") $said }
		let log = (open --raw ($d | path join kube.log) | lines)
		let ev = ($log | where {|l| $l =~ "get cluster drill-db -o jsonpath=\\{.status.phase|get pods| logs " })
		assert (($ev | length) >= 4) $"the evidence is read: ($ev | str join '; ')"
		assert ($ev | all {|l| $l | str starts-with "/t.yaml " }) $"the evidence is read on the other server: ($ev | str join '; ')"
		assert ($ev | all {|l| $l | str contains "--request-timeout=15s" }) $"each read has a time limit: ($ev | str join '; ')"
		assert ($ev | where {|l| $l | str contains " logs " } | all {|l| $l | str contains "--ignore-errors" }) "the lines read of a log with a container waiting are kept"
		let del = ($log | where {|l| $l =~ "delete namespace restore-drill" })
		assert ($del | is-not-empty) $"evfail ($evfail): the namespace is deleted"
		assert ($del | all {|l| ($l | str starts-with "/t.yaml ") and ($l | str contains "--request-timeout=15s") }) $"on the other server, with a time limit: ($del | str join '; ')"
		rm -rf $d
	}
}

def test_a_failed_create_of_the_scratch_namespace_deletes_nothing [] {
	print "test a create of restore-drill that fails (someone else's is there) is said to maybe exist and nothing is deleted, here or there..."
	let d = (fake-drill-world)
	"" | save -f ($d | path join nsfail)
	let r = (drill-on $d {})
	assert ($r.exit_code != 0)
	assert ((squash $r.stderr) | str contains "It may exist, made by someone else, so nothing was deleted") $r.stderr
	assert (not (open --raw ($d | path join calls.log) | str contains "delete")) "nothing deleted"
	rm -rf $d
}

def test_a_render_with_the_live_provider_is_refused_before_any_write [] {
	print "test a keyless drill whose render gives the live credential file's own provider is refused before any write, and one with another provider goes on..."
	let d = (fake-drill-world)
	"" | save -f ($d | path join keyless)
	let live = {backups: {google: {token: {project: "proj", provider: "projects/1/locations/global/workloadIdentityPools/p/providers/q", serviceAccount: "backup-app@proj.iam.gserviceaccount.com", audience: "p"}}}}
	let r = (drill-on $d $live)
	assert ($r.exit_code != 0)
	assert ((squash $r.stderr) | str contains "gives the same Google provider as the live database's credential file") $r.stderr
	let log = (open --raw ($d | path join calls.log) | lines)
	assert (not ($log | any {|l| $l =~ " apply | create | delete |pg_switch_wal|pg_create_restore_point|exec" })) $"nothing written: ($log | str join '; ')"
	rm -rf $d
}

def test_the_providers_of_both_servers_must_differ_whatever_the_store_signs_in_with [] {
	print "test a drill is refused before any write when the two servers' renders give one Google provider, for a stored key too; a live Cluster with no token volume is not asked for its credential file..."
	let writes = " apply | create | delete |pg_switch_wal|pg_create_restore_point|exec"
	let same = (pool-node "pool-same")
	let n = {backups: {google: {token: ($same.backups.google.token | upsert provider $same.backups.google.token.provider)}}}
	for live in [keytoken keyonly] {
		let d = (fake-drill-world)
		"" | save -f ($d | path join $live)
		let t = ($d | path join node.json)
		$n | to json | save -f $t
		let src = ($d | path join source.json)
		$n | to json | save -f $src
		let r = (run-nu $d $"use restore.nu [drill]; drill app prod --target-kubeconfig /t.yaml --target-node \(open ($t)\) --source-node \(open ($src)\) --target-server new")
		assert ($r.exit_code != 0) $live
		assert ((squash $r.stderr) | str contains "give the same Google provider") $"($live): ($r.stderr)"
		assert (not (open --raw ($d | path join calls.log) | lines | any {|l| $l =~ $writes })) $"($live): nothing written"
		# other providers: it goes on
		(pool-node "pool-other") | to json | save -f $src
		let ok = (run-nu $d $"use restore.nu [drill]; drill app prod --target-kubeconfig /t.yaml --target-node \(open ($t)\) --source-node \(open ($src)\) --target-server new")
		assert equal $ok.exit_code 0 $"($live): ($ok.stdout)($ok.stderr)"
		rm -rf $d
	}
	# a keyless store whose Cluster has no token volume worked before: it is not refused for want of a credential file
	let k = (fake-drill-world)
	"" | save -f ($k | path join keyless)
	'{"status":{"currentPrimary":"app-db-1"},"spec":{"imageName":"i","postgresUID":999,"postgresGID":999,"storage":{"size":"1Gi","storageClass":"local-path"}}}' | save -f ($k | path join cluster.json)
	let r = (drill-on $k (pool-node "pool-new"))
	assert equal $r.exit_code 0 $"($r.stdout)($r.stderr)"
	rm -rf $k
}

# The ports `ssh` was given for a server's registry: the forward whose remote end is the registry port that server's render names, on the line that opens the tunnel to its host.
def registry-forward [ssh_log: string, host: string, remote: int]: nothing -> string {
	let line = (open --raw $ssh_log | lines | where {|l| $l | str contains $"deploy@($host).example" } | first)
	($line | parse --regex $"-L \(?<port>[0-9]+\):127\\.0\\.0\\.1:($remote)\( |$\)" | get port | first)
}

def test_main_hands_the_registries_to_both_commands [] {
	print "test the whole script gives each command the registries of both servers, each its own forward and its own name: the copy runs from the source's forward to the target's, the Cluster runs the image by the target's registry name, whichever command..."
	let hosts = {current: {host: "reg-current.test:5000", port: 5001}, bonk: {host: "reg-bonk.test:5000", port: 5002}}
	for verb in [drill restore] {
		# the drill reads from the default server and tests bonk; the restore reads bonk and makes the copy on the default
		let from = if $verb == "drill" { "current" } else { "bonk" }
		let to = if $verb == "drill" { "bonk" } else { "current" }
		let d = (main-world --drill=($verb == "drill"))
		$"($hosts | get $from | get host)/app-database-base:17@($DG)" | save -f ($d | path join image)
		r#'
#!/bin/sh
d="$(dirname "$0")"
echo "$*" >> "$d/crane.log"
sub=$1; shift
[ "$1" = --insecure ] && shift
case "$sub" in
  manifest) echo "MANIFEST_UNKNOWN" >&2; exit 1 ;;
  digest) grep -q '^copy ' "$d/crane.log" && { echo "sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"; exit 0; }; echo "MANIFEST_UNKNOWN" >&2; exit 1 ;;
  copy) exit 0 ;;
esac
'# | str trim --left | save -f ($d | path join crane)
		^chmod +x ($d | path join crane)
		if $verb == "drill" {
			"" | save -f ($d | path join keyless)
			let r = (run-main-drill $d --server bonk)
			assert equal $r.exit_code 0 $"($r.stdout)($r.stderr)"
		} else {
			let r = (run-main $d --to prod --follow --name app-return --server-name app-3 --from-server bonk)
			assert equal $r.exit_code 0 $"($r.stdout)($r.stderr)"
		}
		let ssh = ($d | path join ssh.log)
		let src_port = (registry-forward $ssh $from ($hosts | get $from | get port))
		let dst_port = (registry-forward $ssh $to ($hosts | get $to | get port))
		assert ($src_port != $dst_port) "two tunnels, two forwards"
		let log = (open --raw ($d | path join crane.log) | lines)
		let copy = ($log | where {|l| $l | str starts-with "copy " })
		assert equal ($copy | length) 1
		assert equal $copy.0 $"copy --insecure 127.0.0.1:($src_port)/app-database-base@($DG) 127.0.0.1:($dst_port)/app-database-base:drill-aaaaaaaaaaaa" $"($verb): from the source's forward to the target's"
		assert ($log | where {|l| $l =~ "^manifest" } | all {|l| $l | str contains $"127.0.0.1:($dst_port)/" }) $"($verb): the target's registry is the one asked"
		let cluster = (made-cluster $d)
		assert equal $cluster.spec.imageName $"($hosts | get $to | get host)/app-database-base:17@($DG)" $"($verb): the image by the target's own registry name"
		rm -rf $d
	}
}
