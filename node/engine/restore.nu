# restore.nu: the node's database backups, proved and used (README.md, "The node release engine",
# Backups). Moved from pronto's tools/metal/restore-drill.sh, parametrized by the app: the Cluster is
# `<app>-db`, the ObjectStore `<app>-backup`, both in the app's namespace (what node.#Backups emits).
#
#   nu node/restore.nu drill [--app <dir>] [--keep]
#       a base backup now, restored into the namespace restore-drill up to (not including) one WAL position, every table of every database
#       in the cluster compared exactly with the live ones at that position; the namespace is deleted at the end (--keep leaves it)
#   nu node/restore.nu drill --namespace <ns> --cluster <name> [--store <name>] [--backup-id <id> --target-lsn <lsn> --counts <file>]
#       the same for a database that is no app (no node config: the current kubeconfig). With a backup ID, a position and the counts saved at
#       it, nothing is written to the live database: that backup is restored to that position and compared with the saved counts.
#       A Google store is read as the login `backup-restore` (read only), whatever login the database writes with
#   nu node/restore.nu restore --to <namespace> [--app <dir>] [--target-time <timestamp>]
#       a recovery Cluster `<app>-restore` in <namespace> from the store, for a real incident; it archives under a new serverName in the
#       same store, with the plugin, the token volume, GOOGLE_CLOUD_PROJECT and the source's managed roles, and takes a base backup at once;
#       switching the app to it stays a human step. An app that runs events needs --drop-lake: the lake's files are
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

# Every database of the cluster that holds data: not a template. (`postgres` is counted too: nothing says it stays empty.)
def databases [namespace: string, pod: string]: nothing -> list<string> {
	k -n $namespace exec $pod -c postgres -- psql -U postgres -XAtc "SELECT datname FROM pg_database WHERE NOT datistemplate AND datallowconn ORDER BY 1" | lines | where {|l| $l | str trim | is-not-empty }
}

# One list for the whole cluster: each table named `<database>/<schema.table>`, so a database that did not come back shows as its tables missing.
export def flat [database: string, rows: table]: nothing -> table<table: string, rows: int> {
	$rows | each {|r| {table: $"($database)/($r.table)", rows: $r.rows} }
}

# The tables' rows now, no matter the instant, in every database: what the restored cluster holds.
def counts [namespace: string, pod: string]: nothing -> table<table: string, rows: int> {
	databases $namespace $pod | each {|db| flat $db (parse-counts (k -n $namespace exec -i $pod -c postgres -- psql -U postgres -d $db -qXAtF ' ' -c (count-sql))).rows } | flatten | sort-by table
}

# Every database read at one position: `reads` is each database's `counts-try` answer (null for a retry). They agree only when none is a retry and all carry the same WAL position, since a
# position that moved between two databases means a write came in between, and the counts do not describe one instant. Null otherwise: try again.
export def agree [reads: table]: nothing -> any {
	if ($reads | is-empty) { return null }
	if ($reads | any {|r| $r.answer == null }) { return null }
	if ($reads | get answer.lsn | uniq | length) != 1 { return null }
	{lsn: $reads.0.answer.lsn, rows: ($reads | each {|r| flat $r.db $r.answer.rows } | flatten | sort-by table)}
}

# One try at the whole cluster: the databases' counts, which `agree` accepts only when all were read at one position.
def counts-all [namespace: string, pod: string]: nothing -> any {
	agree (databases $namespace $pod | each {|db| {db: $db, answer: (counts-try $namespace $pod $db)} })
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
# (that backup and the WAL after it), the moment `target_time` names, or the WAL position `target_lsn` names (exclusive: only what is before it is replayed, which is what a position read as the next record's start means), from the backup `backup_id` names; it writes no archive unless `archive_as` names the folder it writes.
export def recovery-cluster [source: record, name: string, origin: string, store: string, --target-time: string = "", --target-lsn: string = "", --backup-id: string = "", --google: any = null, --archive-as: string = "", --roles: list = []]: nothing -> record {
	if ($archive_as | is-not-empty) and $archive_as == $origin { error make {msg: $"--archive-as ($archive_as) is the folder the source writes: a restored database never writes to the old path"} }
	if ($target_time | is-not-empty) and ($target_lsn | is-not-empty) { error make {msg: "a recovery has one target: --target-time or --target-lsn"} }
	if ($backup_id | is-not-empty) and ($target_lsn | is-empty) { error make {msg: "--backup-id goes with --target-lsn: for a position, the newest backup that ended before it is taken, which may not be the one just made"} }
	# recoveryTarget's fields are the CRD's (cnpg 1.30.1): backupID, exclusive, targetImmediate, targetLSN, targetName, targetTLI, targetTime, targetXID. There is no targetInclusive.
	let recovery = ({source: "origin"} | merge (if ($target_time | is-not-empty) { {recoveryTarget: {targetTime: $target_time}} } else if ($target_lsn | is-not-empty) { {recoveryTarget: ({targetLSN: $target_lsn, exclusive: true} | merge (if ($backup_id | is-empty) { {} } else { {backupID: $backup_id} }))} } else { {} }))
	let spec = {
		imageName: $source.spec.imageName
		postgresUID: $source.spec.postgresUID
		postgresGID: $source.spec.postgresGID
		storage: {size: $source.spec.storage.size, storageClass: $source.spec.storage.storageClass}
		instances: 1
		bootstrap: {recovery: $recovery}
		externalClusters: [{name: "origin", plugin: {name: "barman-cloud.cloudnative-pg.io", parameters: {barmanObjectName: $store, serverName: $origin}}}]
	}
	# `plugins` makes it archive, under `archive_as`; the token volume and variables are what a keyless Google store signs in with (the plugin's container shares them); the roles are the source's.
	let spec = ($spec
		| merge (if ($archive_as | is-empty) { {} } else { {plugins: [{name: "barman-cloud.cloudnative-pg.io", isWALArchiver: true, parameters: {barmanObjectName: $store, serverName: $archive_as}}]} })
		| merge (if $google == null { {} } else { {projectedVolumeTemplate: $google.projectedVolumeTemplate, env: $google.env} })
		| merge (if ($roles | is-empty) { {} } else { {managed: {roles: $roles}} }))
	{apiVersion: "postgresql.cnpg.io/v1", kind: "Cluster", metadata: {name: $name}, spec: $spec}
}

# The restored database's own names (docs/designs/PRONTO-4922.md, A real restore; infra/gcp/backups.cue `recovery`): the cluster `<app>-restore`, which CloudNativePG gives an account of that name, where the
# app is the source's cluster without its `-db`. So identity-broker-db restores as identity-broker-restore, and its account as `<namespace>:identity-broker-restore`.
export def recovery-name [cluster: string]: nothing -> string {
	$"($cluster | str replace -r '-db$' '')-restore"
}

# How a store signs in: `s3` (s3Credentials), `key` (a stored Google key) or `keyless` (the pod's own token: `gkeEnvironment`), from the ObjectStore's configuration.
export def store-kind [obj: record]: nothing -> string {
	let c = ($obj.spec.configuration? | default {})
	if ($c.s3Credentials? | default null) != null { "s3" } else if ($c.googleCredentials?.applicationCredentials? | default null) != null { "key" } else if ($c.googleCredentials?.gkeEnvironment? | default false) { "keyless" } else {
		error make {msg: "the store has no credentials: neither s3Credentials, googleCredentials.applicationCredentials nor googleCredentials.gkeEnvironment"}
	}
}

# The Secret a store keeps its key in, or null when it keeps none (a keyless store signs in with the pod's token).
export def store-secret [obj: record]: nothing -> any {
	match (store-kind $obj) {
		"s3" => $obj.spec.configuration.s3Credentials.accessKeyId.name
		"key" => $obj.spec.configuration.googleCredentials.applicationCredentials.name
		_ => null
	}
}

# What a keyless Google store needs in a Cluster, from the source Cluster and the ConfigMap its token volume carries: the volume, the variables and the credential file. The file names the login the token is
# traded for: the source's own, or `account` (the account's name, in the same project), which a drill uses to read as `backup-restore` and not as the database's writer.
export def google-wiring [cluster: record, cm: record, --account: string = ""]: nothing -> record {
	let sources = ($cluster.spec.projectedVolumeTemplate?.sources? | default [])
	let names = ($sources | each {|s| $s.configMap?.name? } | compact)
	let vars = ($cluster.spec.env? | default [] | where {|e| $e.name in [GOOGLE_APPLICATION_CREDENTIALS GOOGLE_CLOUD_PROJECT] })
	if ($names | is-empty) or ($vars | length) != 2 { error make {msg: "the Cluster has no token volume and GOOGLE_APPLICATION_CREDENTIALS and GOOGLE_CLOUD_PROJECT: it is no keyless Google store's"} }
	let project = ($vars | where name == GOOGLE_CLOUD_PROJECT | get 0.value)
	let file = ($cm.data."credentials.json" | from json)
	let file = if ($account | is-empty) { $file } else { $file | update service_account_impersonation_url $"https://iamcredentials.googleapis.com/v1/projects/-/serviceAccounts/($account)@($project).iam.gserviceaccount.com:generateAccessToken" }
	{
		projectedVolumeTemplate: {sources: $sources}
		env: $vars
		configmap: {apiVersion: "v1", kind: "ConfigMap", metadata: {name: $names.0}, data: {"credentials.json": ($file | to json)}}
	}
}

# The store and its credentials' Secret copied into `namespace`, a restore reading them there. A keyless store has none: its Cluster's token volume and credential file go with `google-wiring`.
def copy-store [from: string, to: string, store: string] {
	let obj = (kj -n $from get objectstore $store)
	let secret = (store-secret $obj)
	if $secret != null { copy-secret $from $to $secret }
	# no retentionPolicy: a store another namespace reads must never prune the one it copies
	{apiVersion: $obj.apiVersion, kind: $obj.kind, spec: ($obj.spec | reject -o retentionPolicy), metadata: {name: $obj.metadata.name}} | to json | k -n $to apply -f - | ignore
}

def copy-secret [from: string, to: string, name: string] {
	let s = (kj -n $from get secret $name)
	{apiVersion: $s.apiVersion, kind: $s.kind, type: $s.type, data: $s.data, metadata: {name: $s.metadata.name}} | to json | k -n $to apply -f - | ignore
}

# The Cluster's keyless wiring read from the live source and its store, or null when the store is not keyless. `account` is the login to read as (empty: the source's).
def wiring-of [namespace: string, cluster: string, store: string, --account: string = ""]: nothing -> any {
	if (store-kind (kj -n $namespace get objectstore $store)) != "keyless" { return null }
	let c = (kj -n $namespace get cluster $cluster)
	let name = ($c.spec.projectedVolumeTemplate?.sources? | default [] | each {|s| $s.configMap?.name? } | compact | get -o 0)
	if $name == null { error make {msg: $"($store) is a keyless store but ($cluster) has no token volume with a credential file"} }
	google-wiring $c (kj -n $namespace get configmap $name) --account $account
}

# The point a drill of a named backup restores to: the backup, the WAL position and the counts saved at it, all three or none. The saved counts are
# `{lsn, tables: [{table: "<database>/<schema.table>", rows}]}` and name their own position, which must be the one asked for. Null when none is given: the drill then takes its own.
export def given-point [backup_id: string, target_lsn: string, counts_file: string]: nothing -> any {
	let given = [$backup_id $target_lsn $counts_file] | where {|x| $x | is-not-empty } | length
	if $given == 0 { return null }
	if $given != 3 { error make {msg: "a drill of a named backup needs --backup-id, --target-lsn and --counts together: the backup, the position and the counts saved at that position"} }
	let saved = (open --raw $counts_file | from json)
	if $saved.lsn != $target_lsn { error make {msg: $"the counts in ($counts_file) were read at ($saved.lsn), not at ($target_lsn)"} }
	{backup_id: $backup_id, lsn: $target_lsn, rows: ($saved.tables | sort-by table)}
}

# The drill: how long a backup and a restore take, and whether every table of every database came back with its rows, counted exactly at one recovery point.
# `cluster` and `store` default to `<app>-db` and `<app>-backup`; a database that is no app names them. With a `named` point (given-point) nothing is written to the live database: that backup is
# restored to that position and compared with the counts saved there. The scratch cluster reads a keyless Google store as `account` (read only), never as the database's own login.
export def drill [app: string, namespace: string, --cluster: string = "", --store: string = "", --scratch: string = "restore-drill", --keep, --named: any = null, --account: string = "backup-restore"] {
	let cluster = if ($cluster | is-empty) { $"($app)-db" } else { $cluster }
	let store = if ($store | is-empty) { $"($app)-backup" } else { $store }
	k -n $namespace get objectstore $store | ignore
	if (^kubectl get namespace $scratch | complete).exit_code == 0 {
		error make {msg: $"namespace ($scratch) exists: a drill is running, or --keep left one"}
	}
	let primary = (k -n $namespace get cluster $cluster -o jsonpath='{.status.currentPrimary}')
	let google = (wiring-of $namespace $cluster $store --account $account)
	# 1. A base backup now, so the drill restores today's data; or the backup and position it was given.
	let live = ($named == null)
	let name = $"drill-(date now | format date '%Y%m%d%H%M%S')"
	let t0 = (date now)
	if $live {
		{apiVersion: "postgresql.cnpg.io/v1", kind: "Backup", metadata: {name: $name, namespace: $namespace}, spec: {cluster: {name: $cluster}, method: "plugin", pluginConfiguration: {name: "barman-cloud.cloudnative-pg.io"}}}
			| to json | k apply -f - | ignore
		loop {
			let phase = (k -n $namespace get backup $name -o jsonpath='{.status.phase}')
			if $phase == "completed" { break }
			if $phase == "failed" { error make {msg: (k -n $namespace get backup $name -o jsonpath='{.status.error}')} }
			sleep 5sec
		}
	}
	let backup_s = (((date now) - $t0) / 1sec | math round)
	# The restore reads this very backup: left to itself it takes the newest one that ended before the position, which on an idle database may be an older one.
	let backup_id = if $live { (k -n $namespace get backup $name -o jsonpath='{.status.backupId}' | str trim) } else { $named.backup_id }
	if ($backup_id | is-empty) { error make {msg: $"backup ($name) completed without a backupId"} }
	# The counts and the WAL position come from one instant: the restore stops before that position, so both describe the same point. Then the WAL
	# holding it is closed and archived, so the restore reaches it. A named point was saved earlier and its WAL is long archived.
	let point = if $live { (consistent {|| counts-all $namespace $primary }) } else { {lsn: $named.lsn, rows: $named.rows} }
	let before = $point.rows
	if $live { close-wal $namespace $primary }
	# 2. The restore, into a scratch Cluster that reads the store and writes none.
	k create namespace $scratch | ignore
	let failure = (try {
		copy-store $namespace $scratch $store
		if $google != null { $google.configmap | to json | k -n $scratch apply -f - | ignore }
		let source = (kj -n $namespace get cluster $cluster)
		recovery-cluster $source "drill-db" $cluster $store --target-lsn $point.lsn --backup-id $backup_id --google $google | to json | k -n $scratch apply -f - | ignore
		let t1 = (date now)
		loop {
			if (k -n $scratch get cluster drill-db -o jsonpath='{.status.readyInstances}' | str trim) == "1" { break }
			if ((date now) - $t1) > 1hr { error make {msg: "the restore was not ready in an hour"} }
			sleep 5sec
		}
		let restore_s = (((date now) - $t1) / 1sec | math round)
		let after = (counts $scratch "drill-db-1")
		# 3. What came back.
		let size = (k -n $scratch exec drill-db-1 -c postgres -- psql -U postgres -XAtc "SELECT pg_size_pretty(sum(pg_database_size(datname))) FROM pg_database" | str trim)
		print $"backup ($backup_id): ($backup_s)s; restore of ($cluster) \(($size)\): ($restore_s)s; tables: ($before | length)"
		let differ = (mismatch $before $after)
		if ($differ | is-not-empty) { error make {msg: $"the restore at ($point.lsn) differs from the database there:\n($differ | str join "\n")\nA table counted as 0 that came back with rows may have been truncated during the count: run the drill again. Fewer rows restored than counted, or a missing table, is a real difference"} }
		print $"every table of every database has exactly the rows it had at ($point.lsn)"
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

# A recovery Cluster for a real incident, in `to` (the design, A real restore). It reads the old folder of the store and archives under a new `server_name` in the same bucket, so it never writes to the old
# path; it has the plugin, the source's token volume and GOOGLE_CLOUD_PROJECT (a keyless store), its managed roles and their Secrets; and, once ready, takes a base backup at once. It signs in as the
# database's own login (the recovery account `backup-<store>` admits), which the drill never does. For an app that runs events (its lake writer's Deployment is there), only with `drop_lake`: the
# restored `lake` database is then dropped.
export def restore-to [app: string, from: string, to: string, --cluster: string = "", --store: string = "", --target-time: string = "", --server-name: string = "", --drop-lake] {
	if $to == $from { error make {msg: $"--to is the namespace the database lives in (($from)): restore into another"} }
	let cluster = if ($cluster | is-empty) { $"($app)-db" } else { $cluster }
	let store = if ($store | is-empty) { $"($app)-backup" } else { $store }
	let restored = (recovery-name $cluster)
	let server = if ($server_name | is-empty) { $"($restored)-(date now | date to-timezone UTC | format date '%Y%m%d%H%M%S')" } else { $server_name }
	let source = (kj -n $from get cluster $cluster)
	# An app runs events when its lake writer's Deployment is there, or when the Cluster still manages the role `lake` (a first release that failed and was rolled back leaves no Deployment,
	# but the backups hold the lake database all the same).
	let roles = ($source.spec.managed?.roles? | default [])
	let runs_events = ((k -n $from get deployment $"($app)-lake" --ignore-not-found -o name | str trim | is-not-empty) or ($roles | any {|r| $r.name == "lake" }))
	let refusal = (lake-refusal $app $runs_events $drop_lake)
	if $refusal != null { error make {msg: $refusal} }
	k get namespace $to | ignore
	copy-store $from $to $store
	for name in ($roles | each {|r| $r.passwordSecret?.name? } | compact | uniq) { copy-secret $from $to $name }
	let google = (wiring-of $from $cluster $store)
	if $google != null { $google.configmap | to json | k -n $to apply -f - | ignore }
	recovery-cluster $source $restored $cluster $store --target-time $target_time --google $google --archive-as $server --roles $roles | to json | k -n $to apply -f - | ignore
	let t = (date now)
	loop {
		if (k -n $to get cluster $restored -o jsonpath='{.status.readyInstances}' | str trim) == "1" { break }
		if ((date now) - $t) > 1hr { error make {msg: $"the restore was not ready in an hour, so ($restored) took no base backup and its lake database, if any, was not dropped"} }
		sleep 5sec
	}
	if $runs_events {
		k -n $to exec $"($restored)-1" -c postgres -- psql -U postgres -XAtc "DROP DATABASE IF EXISTS lake WITH (FORCE)" | ignore
		print $"the restored lake database of ($app) is dropped: the next release makes it again, empty. Its Parquet files stay on the volume ($app)-lake: see the README"
	}
	# The restored database counts as backed up only after its own base backup (and a passed drill).
	let first = $"($restored)-first"
	{apiVersion: "postgresql.cnpg.io/v1", kind: "Backup", metadata: {name: $first, namespace: $to}, spec: {cluster: {name: $restored}, method: "plugin", pluginConfiguration: {name: "barman-cloud.cloudnative-pg.io"}}}
		| to json | k apply -f - | ignore
	loop {
		let phase = (k -n $to get backup $first -o jsonpath='{.status.phase}')
		if $phase == "completed" { break }
		if $phase == "failed" { error make {msg: $"the restored database's first base backup failed: (k -n $to get backup $first -o jsonpath='{.status.error}')"} }
		sleep 5sec
	}
	print $"cluster/($restored) in ($to) is recovering from ($store)(if ($target_time | is-not-empty) { $' up to ($target_time)' }), archives as ($server) and took its first base backup; switching ($app) to it is a human step"
}

# Both verbs run against the node, over its tunnel, for the app in the folder (or `--app`) at production's namespace. A database that is no app names its `--namespace` and `--cluster`
# (and `--store`, `<cluster without -db>-backup` unless given) and runs against the current kubeconfig.
def main [
	verb: string               # drill | restore
	--app: string
	--namespace: string = ""   # a database that is no app: the namespace it lives in
	--cluster: string = ""     # ... its Cluster
	--store: string = ""       # ... its ObjectStore
	--to: string = ""          # restore: the namespace for the recovery Cluster
	--target-time: string = "" # restore: recover up to this moment (RFC 3339)
	--server-name: string = "" # restore: the folder the restored database archives to (a new one; default `<restored cluster>-<UTC time>`)
	--keep                     # drill: leave the scratch namespace
	--backup-id: string = ""   # drill: restore this backup, not a new one; with --target-lsn and --counts
	--target-lsn: string = ""  # drill: the WAL position to restore to (exclusive)
	--counts: string = ""      # drill: a file of the counts saved at that position: {lsn, tables: [{table, rows}]}
	--drop-lake                # restore: for an app that runs events, drop the restored lake database (its files are not backed up)
] {
	if $verb not-in [drill restore] { error make {msg: $"unknown verb ($verb): drill | restore"} }
	if $verb == "restore" and ($to | is-empty) { error make {msg: "restore needs --to <namespace>"} }
	let named = if $verb == "drill" { given-point $backup_id $target_lsn $counts } else { null }
	if ($namespace | is-not-empty) {
		if ($cluster | is-empty) { error make {msg: "--namespace goes with --cluster"} }
		let name = ($cluster | str replace -r '-db$' '')
		if $verb == "drill" { drill $name $namespace --cluster $cluster --store $store --keep=$keep --named $named } else { restore-to $name $namespace $to --cluster $cluster --store $store --target-time $target_time --server-name $server_name --drop-lake=$drop_lake }
		return
	}
	let app_info = (runtime resolve-app $app)
	let node = (render node-config $app_info.cue_path "")
	if ($node.backups? | default null) == null { error make {msg: $"($app_info.name) declares no Node.backups"} }
	tunnel with-tunnel $node.api $node.build {|fwd|
		let kubeconfig = (tunnel kubeconfig $node.context $fwd.api)
		try {
			with-env {KUBECONFIG: $kubeconfig} {
				if $verb == "drill" { drill $node.name $node.namespace --keep=$keep --named $named } else { restore-to $node.name $node.namespace $to --target-time $target_time --server-name $server_name --drop-lake=$drop_lake }
			}
		} finally { rm -f $kubeconfig }
	}
}
