# restore.nu: the node's database backups, proved and used (README.md, "The node release engine",
# Backups). Moved from pronto's tools/metal/restore-drill.sh, parametrized by the app: the Cluster is
# `<app>-db`, the ObjectStore `<app>-backup`, both in the app's namespace (what node.#Backups emits).
#
#   nu node/restore.nu drill [--app <dir>] [--keep]
#       a base backup now, restored into the namespace restore-drill up to (not including) one WAL position, every table's rows compared
#       exactly with the live database's at that position; the namespace is deleted at the end (--keep leaves it)
#   nu node/restore.nu restore --to <namespace> [--app <dir>] [--target-time <timestamp>]
#       a recovery Cluster `<app>-restore` in <namespace> from the store, for a real incident; switching
#       the app to it stays a human step. An app that runs events needs --drop-lake: the lake's files are
#       not backed up, so the restored `lake` database is dropped (the next release makes it again, empty)

use runtime.nu
use render.nu
use tunnel.nu

def --wrapped k [...args: string]: any -> string {
	let input = $in
	let r = ($input | ^kubectl ...$args | complete)
	if $r.exit_code != 0 { error make {msg: $"kubectl ($args | first 4 | str join ' '): ($r.stderr | str trim)"} }
	$r.stdout
}

def --wrapped kj [...args: string]: nothing -> any { k ...$args -o json | from json }

# `schema.table count` for every table, sorted: what a restore must have back. An unlogged table is left out: its rows are never in the WAL, so a restore never has them.
def count-sql []: nothing -> string {
	"SELECT format('%I.%I', table_schema, table_name), (xpath('/row/c/text()', query_to_xml(format('SELECT count(*) AS c FROM %I.%I', table_schema, table_name), false, true, '')))[1]::text FROM information_schema.tables WHERE table_type = 'BASE TABLE' AND table_schema NOT IN ('pg_catalog', 'information_schema') AND table_schema NOT LIKE 'pgroll%' AND (SELECT relpersistence FROM pg_class WHERE oid = format('%I.%I', table_schema, table_name)::regclass) <> 'u' ORDER BY 1"
}

# The tables' rows now, no matter the instant: what the restored database holds.
def counts [namespace: string, pod: string, db: string]: nothing -> table<table: string, rows: int> {
	(parse-counts (k -n $namespace exec -i $pod -c postgres -- psql -U postgres -d $db -qXAtF ' ' -c (count-sql))).rows
}

# One try at the rows and the WAL position of the same instant, without a lock (a lock would stop the app's writes). The WAL position L1 is read in a statement of its own, then it checks that
# no backend holds a transaction id and no prepared transaction exists, then a REPEATABLE READ transaction reads the position again in its first statement, the one that takes the snapshot.
# Only when the position has not moved (and nothing was in flight) is the snapshot exactly the commits before L1: a record is written before its commit is visible, and nothing was written since
# L1. Otherwise there is nothing to count and the answer is null: try again.
def counts-try [namespace: string, pod: string, db: string]: nothing -> any {
	let script = (r#'SELECT pg_current_wal_insert_lsn() AS l1 \gset
SELECT (SELECT count(*) FROM pg_stat_activity WHERE backend_xid IS NOT NULL AND pid <> pg_backend_pid()) + (SELECT count(*) FROM pg_prepared_xacts) AS busy \gset
BEGIN ISOLATION LEVEL REPEATABLE READ READ ONLY;
SELECT (:busy = 0 AND pg_current_wal_insert_lsn() = :'l1') AS ok \gset
\if :ok
\echo lsn :l1
@@COUNT@@;
\else
\echo retry
\endif
ROLLBACK;
'# | str replace "@@COUNT@@" (count-sql))
	let r = (parse-counts ($script | k -n $namespace exec -i $pod -c postgres -- psql -U postgres -d $db -qXAtF ' ' -v ON_ERROR_STOP=1))
	if $r != null and $r.lsn == null { error make {msg: "the counts carry no WAL position"} }
	$r
}

# The first try that gives an answer, at most `tries` of them `wait` apart: a database that never rests long enough for one is too busy for an exact drill, and that is said, never worked around.
export def consistent [attempt: closure, --tries: int = 60, --wait: duration = 500ms]: nothing -> any {
	for i in 1..$tries {
		let r = (do $attempt)
		if $r != null { return $r }
		if $i < $tries { sleep $wait }
	}
	error make {msg: $"the database was too busy for an exact count: no quiet instant in ($tries) tries \(a transaction always in flight\). Writes may be too many; but a prepared transaction nobody finished, or a session idle in a transaction, gives the same, and waiting for fewer writes will not help: look at pg_prepared_xacts and pg_stat_activity \(backend_xid\) for one"}
}

# What `counts-try` read: null when it said `retry`, else the `lsn <position>` line and a `schema.table count` line for each table.
export def parse-counts [out: string]: nothing -> any {
	let lines = ($out | lines | where {|l| $l | str trim | is-not-empty } | each {|l| $l | split row " " })
	if ($lines | any {|p| $p.0 == "retry" }) { return null }
	let lsn = ($lines | where {|p| $p.0 == "lsn" } | get -o 0.1)
	{lsn: $lsn, rows: ($lines | where {|p| $p.0 != "lsn" } | each {|p| {table: $p.0, rows: ($p.1 | into int)} } | sort-by table)}
}

# Whether the WAL segment `seg` (or a later one of its timeline) is the last that the archiver archived: what a restore to a point in it needs. The last file may be a segment's backup label or partial file (`<segment>.00000028.backup`): its first 24 characters name the segment.
export def archived [last: any, seg: string]: nothing -> bool {
	let l = ($last | default "" | into string | str trim)
	if not ($l =~ '^[0-9A-F]{24}(\.|$)') { return false }
	let name = ($l | str substring 0..<24)
	(($name | str substring 0..<8) == ($seg | str substring 0..<8)) and ($name >= $seg)
}

# Closes the WAL up to the position just counted: a restore point (a record at or after it, so recovery has one to stop before, even when the position is the start of a segment), the switch to a new
# segment, and a wait (an hour at most) until the archiver has archived the segment that holds it. The restore point's position less one byte names that segment: a point that ends exactly on a segment's end names the next, which never fills on an idle database.
def close-wal [namespace: string, pod: string] {
	let seg = (k -n $namespace exec $pod -c postgres -- psql -U postgres -XAtc "SELECT pg_walfile_name(pg_create_restore_point('drill') - 1)" | str trim)
	k -n $namespace exec $pod -c postgres -- psql -U postgres -XAtc "SELECT pg_switch_wal()" | ignore
	let t = (date now)
	loop {
		if (archived (k -n $namespace exec $pod -c postgres -- psql -U postgres -XAtc "SELECT last_archived_wal FROM pg_stat_archiver") $seg) { break }
		if ((date now) - $t) > 1hr { error make {msg: $"the WAL segment ($seg) was not archived in an hour"} }
		sleep 2sec
	}
}

# The tables whose rows differ between the recovery point and the restore, in both directions: a table of `before` that did not come back (even an
# empty one) or has another count, and a table that only came back. The restore is to that exact point, so any difference is a loss or the wrong point.
export def mismatch [before: table, after: table]: nothing -> list<string> {
	if ($before | is-empty) { return ["no table was counted at the recovery point: a drill that compares nothing proves nothing"] }
	let lost = ($before | each {|b|
		let a = ($after | where table == $b.table)
		if ($a | is-empty) { $"($b.table): ($b.rows) rows at the recovery point, table missing after the restore" } else if $a.0.rows != $b.rows {
			$"($b.table): ($b.rows) rows at the recovery point, ($a.0.rows) restored"
		}
	} | compact)
	let extra = ($after | where {|a| $a.table not-in ($before | get table) } | each {|a| $"($a.table): not in the database at the recovery point, ($a.rows) rows restored" })
	$lost | append $extra
}

# The recovery Cluster: the source's image, ids and storage; bootstrapped from the store's latest state
# (that backup and the WAL after it), the moment `target_time` names, or the WAL position `target_lsn` names (exclusive: only what is before it is replayed, which is what a position read as the next record's start means), from the backup `backup_id` names; it writes no archive.
export def recovery-cluster [source: record, name: string, origin: string, store: string, --target-time: string = "", --target-lsn: string = "", --backup-id: string = ""]: nothing -> record {
	if ($target_time | is-not-empty) and ($target_lsn | is-not-empty) { error make {msg: "a recovery has one target: --target-time or --target-lsn"} }
	if ($backup_id | is-not-empty) and ($target_lsn | is-empty) { error make {msg: "--backup-id goes with --target-lsn: for a position, the newest backup that ended before it is taken, which may not be the one just made"} }
	# recoveryTarget's fields are the CRD's (cnpg 1.30.1): backupID, exclusive, targetImmediate, targetLSN, targetName, targetTLI, targetTime, targetXID. There is no targetInclusive.
	let recovery = ({source: "origin"} | merge (if ($target_time | is-not-empty) { {recoveryTarget: {targetTime: $target_time}} } else if ($target_lsn | is-not-empty) { {recoveryTarget: ({targetLSN: $target_lsn, exclusive: true} | merge (if ($backup_id | is-empty) { {} } else { {backupID: $backup_id} }))} } else { {} }))
	{
		apiVersion: "postgresql.cnpg.io/v1", kind: "Cluster", metadata: {name: $name}
		spec: {
			imageName: $source.spec.imageName
			postgresUID: $source.spec.postgresUID
			postgresGID: $source.spec.postgresGID
			storage: {size: $source.spec.storage.size, storageClass: $source.spec.storage.storageClass}
			instances: 1
			bootstrap: {recovery: $recovery}
			externalClusters: [{name: "origin", plugin: {name: "barman-cloud.cloudnative-pg.io", parameters: {barmanObjectName: $store, serverName: $origin}}}]
		}
	}
}

# The store and its credentials' Secret copied into `namespace`, a restore reading them there.
def copy-store [from: string, to: string, store: string] {
	let obj = (kj -n $from get objectstore $store)
	let secret = $obj.spec.configuration.s3Credentials.accessKeyId.name
	let s = (kj -n $from get secret $secret)
	{apiVersion: $s.apiVersion, kind: $s.kind, type: $s.type, data: $s.data, metadata: {name: $s.metadata.name}} | to json | k -n $to apply -f - | ignore
	# no retentionPolicy: a store another namespace reads must never prune the one it copies
	{apiVersion: $obj.apiVersion, kind: $obj.kind, spec: ($obj.spec | reject -o retentionPolicy), metadata: {name: $obj.metadata.name}} | to json | k -n $to apply -f - | ignore
}

# The drill: how long a backup and a restore take, and whether every table's rows came back, counted exactly at one recovery point.
export def drill [app: string, namespace: string, --scratch: string = "restore-drill", --keep] {
	let cluster = $"($app)-db"
	let store = $"($app)-backup"
	k -n $namespace get objectstore $store | ignore
	let db = (k -n $namespace get cluster $cluster -o jsonpath='{.spec.bootstrap.initdb.database}')
	let primary = (k -n $namespace get cluster $cluster -o jsonpath='{.status.currentPrimary}')
	if (^kubectl get namespace $scratch | complete).exit_code == 0 {
		error make {msg: $"namespace ($scratch) exists: a drill is running, or --keep left one"}
	}
	# 1. A base backup now, so the drill restores today's data.
	let name = $"drill-(date now | format date '%Y%m%d%H%M%S')"
	let t0 = (date now)
	{apiVersion: "postgresql.cnpg.io/v1", kind: "Backup", metadata: {name: $name, namespace: $namespace}, spec: {cluster: {name: $cluster}, method: "plugin", pluginConfiguration: {name: "barman-cloud.cloudnative-pg.io"}}}
		| to json | k apply -f - | ignore
	loop {
		let phase = (k -n $namespace get backup $name -o jsonpath='{.status.phase}')
		if $phase == "completed" { break }
		if $phase == "failed" { error make {msg: (k -n $namespace get backup $name -o jsonpath='{.status.error}')} }
		sleep 5sec
	}
	let backup_s = (((date now) - $t0) / 1sec | math round)
	# The restore reads this very backup: left to itself it takes the newest one that ended before the position, which on an idle database may be an older one.
	let backup_id = (k -n $namespace get backup $name -o jsonpath='{.status.backupId}' | str trim)
	if ($backup_id | is-empty) { error make {msg: $"backup ($name) completed without a backupId"} }
	# The counts and the WAL position come from one instant: the restore stops before that position, so both describe the same point. Then the WAL
	# holding it is closed and archived, so the restore reaches it.
	let point = (consistent {|| counts-try $namespace $primary $db })
	let before = $point.rows
	close-wal $namespace $primary
	# 2. The restore, into a scratch Cluster that reads the store and writes none.
	k create namespace $scratch | ignore
	let failure = (try {
		copy-store $namespace $scratch $store
		let source = (kj -n $namespace get cluster $cluster)
		recovery-cluster $source "drill-db" $cluster $store --target-lsn $point.lsn --backup-id $backup_id | to json | k -n $scratch apply -f - | ignore
		let t1 = (date now)
		loop {
			if (k -n $scratch get cluster drill-db -o jsonpath='{.status.readyInstances}' | str trim) == "1" { break }
			if ((date now) - $t1) > 1hr { error make {msg: "the restore was not ready in an hour"} }
			sleep 5sec
		}
		let restore_s = (((date now) - $t1) / 1sec | math round)
		let after = (counts $scratch "drill-db-1" $db)
		# 3. What came back.
		let size = (k -n $scratch exec drill-db-1 -c postgres -- psql -U postgres -XAtc $"SELECT pg_size_pretty\(pg_database_size\('($db)'\)\)" | str trim)
		print $"backup ($name): ($backup_s)s; restore of ($db) \(($size)\): ($restore_s)s; tables: ($before | length)"
		let differ = (mismatch $before $after)
		if ($differ | is-not-empty) { error make {msg: $"the restore at ($point.lsn) differs from the database there:\n($differ | str join "\n")\nA table counted as 0 that came back with rows may have been truncated during the count: run the drill again. Fewer rows restored than counted, or a missing table, is a real difference"} }
		print $"every table has exactly the rows it had at ($point.lsn)"
		null
	} catch {|e| $e.msg })
	# The scratch namespace goes whatever happened, and its deletion is checked: one that is not deleted holds a restored
	# database. Its failure joins the drill's own, and is never hidden by it or by a pass.
	let cleanup = if $keep { null } else {
		let d = (^kubectl delete namespace $scratch --wait=false | complete)
		if $d.exit_code != 0 { $"deleting the scratch namespace ($scratch) failed, so a restored database is still there: ($d.stderr | str trim)" } else { null }
	}
	if $failure != null and $cleanup != null { error make {msg: $"($failure); and ($cleanup)"} }
	if $failure != null { error make {msg: $failure} }
	if $cleanup != null { error make {msg: $cleanup} }
}

# Why a restore of an app that runs events is refused: the lake's Parquet files are on a volume the backups do not hold, and its catalog is in the database `lake`, which the restore brings
# back pointing at files the volume no longer has (or never had). Null when the app runs none, or when `drop_lake` says the restored catalog is to be dropped.
export def lake-refusal [app: string, runs_events: bool, drop_lake: bool]: nothing -> any {
	if not $runs_events or $drop_lake { return null }
	$"($app) runs events: the lake's files are on the volume ($app)-lake, which the backups do not hold, so a restored catalog would name files that are gone. Restore with --drop-lake to drop the restored `lake` database \(the next release makes it again, empty\), or do not restore"
}

# A recovery Cluster for a real incident, in `to`. For an app that runs events (its lake writer's Deployment is there), only with `drop_lake`: the restored `lake` database is then dropped, once
# the recovery Cluster is ready.
export def restore-to [app: string, from: string, to: string, --target-time: string = "", --drop-lake] {
	if $to == $from { error make {msg: $"--to is the namespace the database lives in (($from)): restore into another"} }
	let cluster = $"($app)-db"
	let store = $"($app)-backup"
	let source = (kj -n $from get cluster $cluster)
	# An app runs events when its lake writer's Deployment is there, or when the Cluster still manages the role `lake` (a first release that failed and was rolled back leaves no Deployment,
	# but the backups hold the lake database all the same).
	let runs_events = ((k -n $from get deployment $"($app)-lake" --ignore-not-found -o name | str trim | is-not-empty) or ($source.spec.managed?.roles? | default [] | any {|r| $r.name == "lake" }))
	let refusal = (lake-refusal $app $runs_events $drop_lake)
	if $refusal != null { error make {msg: $refusal} }
	k get namespace $to | ignore
	copy-store $from $to $store
	recovery-cluster $source $"($app)-restore" $cluster $store --target-time $target_time | to json | k -n $to apply -f - | ignore
	if $runs_events {
		let t = (date now)
		loop {
			if (k -n $to get cluster $"($app)-restore" -o jsonpath='{.status.readyInstances}' | str trim) == "1" { break }
			if ((date now) - $t) > 1hr { error make {msg: $"the restore was not ready in an hour, so the restored lake database of ($app) was not dropped"} }
			sleep 5sec
		}
		k -n $to exec $"($app)-restore-1" -c postgres -- psql -U postgres -XAtc "DROP DATABASE IF EXISTS lake WITH (FORCE)" | ignore
		print $"the restored lake database of ($app) is dropped: the next release makes it again, empty. Its Parquet files stay on the volume ($app)-lake: see the README"
	}
	print $"cluster/($app)-restore in ($to) is recovering from ($store)(if ($target_time | is-not-empty) { $' up to ($target_time)' }); switching ($app) to it is a human step"
}

# Both verbs run against the node, over its tunnel, for the app in the folder (or `--app`) at production's namespace.
def main [
	verb: string               # drill | restore
	--app: string
	--to: string = ""          # restore: the namespace for the recovery Cluster
	--target-time: string = "" # restore: recover up to this moment (RFC 3339)
	--keep                     # drill: leave the scratch namespace
	--drop-lake                # restore: for an app that runs events, drop the restored lake database (its files are not backed up)
] {
	let app_info = (runtime resolve-app $app)
	let node = (render node-config $app_info.cue_path "")
	if ($node.backups? | default null) == null { error make {msg: $"($app_info.name) declares no Node.backups"} }
	if $verb not-in [drill restore] { error make {msg: $"unknown verb ($verb): drill | restore"} }
	if $verb == "restore" and ($to | is-empty) { error make {msg: "restore needs --to <namespace>"} }
	tunnel with-tunnel $node.api $node.build {|fwd|
		let kubeconfig = (tunnel kubeconfig $node.context $fwd.api)
		try {
			with-env {KUBECONFIG: $kubeconfig} {
				if $verb == "drill" { drill $node.name $node.namespace --keep=$keep } else { restore-to $node.name $node.namespace $to --target-time $target_time --drop-lake=$drop_lake }
			}
		} finally { rm -f $kubeconfig }
	}
}
