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
#       A keyless Google store is read as the login `backup-restore` (read only), whatever login the database writes with; a store with a stored key has the database's own key copied into the scratch
#       namespace (until the token volume replaces it), so only a keyless drill is read only
#   nu node/restore.nu drill --server <name> [--app <dir>] [--keep]
#       the same onto another server (the app's release.cue, tag `server=<name>`): the database, its store and its Secrets are read from the app's own server, the namespace restore-drill, the
#       store and the scratch database are made on the named one, through its own tunnel; nothing is written on the app's own server but the base backup and the closed WAL file. A Google store is
#       read there as `backup-restore` with the provider, audience and credential file of the app's render for that server, never the live database's
#   nu node/restore.nu restore --to <namespace> [--app <dir>] [--target-time <timestamp>] [--server-name <name>]
#   nu node/restore.nu restore --to <namespace> --follow --server-name <folder> [--name <cluster>] [--server <name>]
#       the same, but a copy that keeps applying the archive it was restored from, and never writes to it (see `recovery-cluster --follow`); --server writes it onto the server
#       the app's release.cue names with the tag `server=<name>`, where the namespace may be the one the source lives in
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

# One JSON line `{"table": "schema.table", "rows": n}` for every table, sorted: what a restore must have back. JSON, so a name with a space or a newline in it is one line and one value, never two lines or a
# line that reads as `lsn` or `end`. An unlogged table is left out: its rows are never in the WAL, so a restore never has them.
def count-sql []: nothing -> string {
	"SELECT json_build_object('table', format('%I.%I', table_schema, table_name), 'rows', ((xpath('/row/c/text()', query_to_xml(format('SELECT count(*) AS c FROM %I.%I', table_schema, table_name), false, true, '')))[1]::text)::bigint)::text FROM information_schema.tables WHERE table_type = 'BASE TABLE' AND table_schema NOT IN ('pg_catalog', 'information_schema') AND table_schema NOT LIKE 'pgroll%' AND (SELECT relpersistence FROM pg_class WHERE oid = format('%I.%I', table_schema, table_name)::regclass) <> 'u' ORDER BY table_schema, table_name"
}

# The cluster's databases that are not a template: the ones counted, and those that refuse connections (`datallowconn = false`), which cannot be and are said. (`postgres` is counted too:
# nothing says it stays empty.)
def databases [namespace: string, pod: string]: nothing -> record<counted: list<string>, skipped: list<string>> {
	let rows = (k -n $namespace exec $pod -c postgres -- env PGCLIENTENCODING=UTF8 psql -U postgres -XAtc "SELECT json_build_object('name', datname, 'allow', datallowconn)::text FROM pg_database WHERE NOT datistemplate ORDER BY datname" | lines | where {|l| $l | str trim | is-not-empty } | each {|l| $l | from json })
	{counted: ($rows | where allow | get name), skipped: ($rows | where {|r| not $r.allow } | get name)}
}

# One list for the whole cluster: each table named `<database>/<schema.table>`, so a database that did not come back shows as its tables missing.
export def flat [database: string, rows: table]: nothing -> table<table: string, rows: int> {
	$rows | each {|r| {table: $"($database)/($r.table)", rows: $r.rows} }
}

# The tables' rows now, no matter the instant, in every database: what the restored cluster holds, and which databases there are (a database with no table counts for nothing, so its absence would not show).
def counts [namespace: string, pod: string]: nothing -> record {
	let dbs = (databases $namespace $pod)
	# a loop, not `each`: an error raised in a closure reaches the caller as "Eval block failed", without its message
	mut rows = []
	for db in $dbs.counted {
		let out = ($"(count-sql);\n\\echo end\n" | k -n $namespace exec -i $pod -c postgres -- env PGCLIENTENCODING=UTF8 psql -U postgres -d $db -qXAtF ' ' -v ON_ERROR_STOP=1)
		$rows = ($rows | append (flat $db (parse-counts $out).rows))
	}
	{databases: $dbs.counted, skipped: $dbs.skipped, rows: ($rows | sort-by table)}
}

# Every database read at one position: `reads` is each database's `counts-try` answer (null for a retry). They agree only when none is a retry and all carry the same WAL position, since a
# position that moved between two databases means a write came in between, and the counts do not describe one instant. Null otherwise: try again. `skipped` are the databases that could not be read.
export def agree [reads: table, skipped: list = []]: nothing -> any {
	if ($reads | is-empty) { return null }
	if ($reads | any {|r| $r.answer == null }) { return null }
	if ($reads | get answer.lsn | uniq | length) != 1 { return null }
	{lsn: $reads.0.answer.lsn, databases: ($reads | get db | sort), skipped: $skipped, rows: ($reads | each {|r| flat $r.db $r.answer.rows } | flatten | sort-by table)}
}

# One try at the whole cluster: the databases' counts, which `agree` accepts only when all were read at one position.
export def counts-all [namespace: string, pod: string]: nothing -> any {
	let dbs = (databases $namespace $pod)
	mut reads = []
	for db in $dbs.counted { $reads = ($reads | append {db: $db, answer: (counts-try $namespace $pod $db)}) }
	agree $reads $dbs.skipped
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
\echo end
\else
\echo retry
\endif
ROLLBACK;
'# | str replace "@@COUNT@@" (count-sql))
	let r = (parse-counts ($script | k -n $namespace exec -i $pod -c postgres -- env PGCLIENTENCODING=UTF8 psql -U postgres -d $db -qXAtF ' ' -v ON_ERROR_STOP=1))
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

# What `counts-try` read: null when it said `retry`, else the `lsn <position>` line, a JSON line `{"table", "rows"}` for each table, then `end`.
export def parse-counts [out: string]: nothing -> any {
	let lines = ($out | lines | each {|l| $l | str trim } | where {|l| $l | is-not-empty })
	if ($lines | any {|l| $l == "retry" }) { return null }
	# The script ends with `end`: output cut short (a dropped connection, a killed exec) would otherwise be read as the tables that came before the cut.
	if ($lines | last | default "") != "end" { error make {msg: "the count output has no `end` line: it was cut short"} }
	let lines = ($lines | drop 1)
	let lsn_lines = ($lines | where {|l| $l =~ '^lsn [0-9A-F]+/[0-9A-F]+$' })
	mut rows = []
	for l in ($lines | where {|l| $l not-in $lsn_lines }) {
		let r = (try { $l | from json } catch { null })
		if not (($r | describe) =~ '^record') or ($r.table? | default null) == null or ($r.rows? | default null) == null { error make {msg: $"a count line that is no JSON `\{table, rows\}`: ($l)"} }
		$rows = ($rows | append {table: $r.table, rows: ($r.rows | into int)})
	}
	{lsn: ($lsn_lines | get -o 0 | default null | if $in == null { null } else { $in | str replace "lsn " "" }), rows: ($rows | sort-by table)}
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

# The databases the recovery point had and the restore did not (and the other way): a database holding no table counted nothing, so only this list shows it gone.
export def mismatch-databases [before: list, after: list]: nothing -> list<string> {
	let lost = ($before | where {|d| $d not-in $after } | each {|d| $"database ($d): at the recovery point, missing after the restore" })
	let extra = ($after | where {|d| $d not-in $before } | each {|d| $"database ($d): not in the cluster at the recovery point, restored" })
	$lost | append $extra
}

# The application database, its owner and its Secret, from the block the source was bootstrapped by: `initdb`, else `recovery` (a source that was itself restored), else `pg_basebackup` (which
# names none). Read from one place only, a restored source would lose them and CloudNativePG would make an extra `app` database.
export def bootstrap-of [source: record]: nothing -> record {
	let b = ($source.spec.bootstrap? | default {})
	let block = if ($b.initdb? | default null) != null { $b.initdb } else if ($b.recovery? | default null) != null { $b.recovery } else if ($b.pg_basebackup? | default null) != null { $b.pg_basebackup } else { {} }
	{database: ($block.database? | default null), owner: ($block.owner? | default null), secret: ($block.secret?.name? | default null)}
}

# The recovery Cluster: the source's image, ids and storage; bootstrapped from the store's latest state
# (that backup and the WAL after it), the moment `target_time` names, or the WAL position `target_lsn` names (exclusive: only what is before it is replayed, which is what a position read as the next record's start means), from the backup `backup_id` names; it writes no archive unless `archive_as` names the folder it writes.
# What the apps sign in with comes from the source: the application database, its owner and password Secret (without them CloudNativePG makes an extra `app` database), `enableSuperuserAccess` and its
# Secret, and the PostgreSQL parameters. The storage class only when the source names one (the emitters of identity, billing, analytics and errors set a size alone). `drill` is the scratch cluster of a
# drill: its pod is not reconciled, because the plugin takes its sidecar off once recovery ends and the pod would be replaced while it is counted.
export def recovery-cluster [source: record, name: string, origin: string, store: string, --target-time: string = "", --target-lsn: string = "", --backup-id: string = "", --google: any = null, --archive-as: string = "", --roles: list = [], --drill, --follow, --archive-store: string = ""]: nothing -> record {
	if $follow and ($archive_as | is-empty) { error make {msg: "--follow needs --archive-as: a copy that follows has an archive of its own, or it would be a copy nobody can restore from"} }
	if $follow and (($target_time | is-not-empty) or ($target_lsn | is-not-empty)) { error make {msg: "--follow replays to the end of the archive: it takes no --target-time or --target-lsn"} }
	if $follow and $drill { error make {msg: "a drill's scratch Cluster does not follow"} }
	if ($archive_as | is-not-empty) and $archive_as == $origin { error make {msg: $"--archive-as ($archive_as) is the folder the source writes: a restored database never writes to the old path"} }
	if ($target_time | is-not-empty) and ($target_lsn | is-not-empty) { error make {msg: "a recovery has one target: --target-time or --target-lsn"} }
	if ($backup_id | is-not-empty) and ($target_lsn | is-empty) { error make {msg: "--backup-id goes with --target-lsn: for a position, the newest backup that ended before it is taken, which may not be the one just made"} }
	# recoveryTarget's fields are the CRD's (cnpg 1.30.1): backupID, exclusive, targetImmediate, targetLSN, targetName, targetTLI, targetTime, targetXID. There is no targetInclusive.
	let login = (bootstrap-of $source)
	# A drill's scratch cluster keeps the database and its owner (else CloudNativePG makes an `app` database) but none of production's logins: its owner's password is its own, and it has no superuser access.
	let recovery = ({source: "origin"}
		| merge (if $login.database == null { {} } else { {database: $login.database} })
		| merge (if $login.owner == null { {} } else { {owner: $login.owner} })
		| merge (if $login.secret == null or $drill { {} } else { {secret: {name: $login.secret}} })
		| merge (if ($target_time | is-not-empty) { {recoveryTarget: {targetTime: $target_time}} } else if ($target_lsn | is-not-empty) { {recoveryTarget: ({targetLSN: $target_lsn, exclusive: true} | merge (if ($backup_id | is-empty) { {} } else { {backupID: $backup_id} }))} } else { {} }))
	let storage = ({size: $source.spec.storage.size} | merge (if ($source.spec.storage.storageClass? | default null) == null { {} } else { {storageClass: $source.spec.storage.storageClass} }))
	let spec = {
		imageName: $source.spec.imageName
		postgresUID: $source.spec.postgresUID
		postgresGID: $source.spec.postgresGID
		storage: $storage
		instances: 1
		bootstrap: {recovery: $recovery}
		externalClusters: [{name: "origin", plugin: {name: "barman-cloud.cloudnative-pg.io", parameters: {barmanObjectName: $store, serverName: $origin}}}]
	}
	# `plugins` makes it archive, under `archive_as`; the token volume and variables are what a keyless Google store signs in with (the plugin's container shares them); the roles are the source's.
	let spec = ($spec
		| merge (if ($archive_as | is-empty) { {} } else { {plugins: [{name: "barman-cloud.cloudnative-pg.io", isWALArchiver: true, parameters: {barmanObjectName: (if ($archive_store | is-empty) { $store } else { $archive_store }), serverName: $archive_as}}]} })
		| merge (if $google == null { {} } else { {projectedVolumeTemplate: $google.projectedVolumeTemplate, env: $google.env} })
		| merge (if ($roles | is-empty) { {} } else { {managed: {roles: $roles}} })
		| merge (if $follow { {replica: {enabled: true, source: "origin"}, smartShutdownTimeout: 0} } else { {} })
		| merge (if $drill or ($source.spec.enableSuperuserAccess? | default null) == null { {} } else { {enableSuperuserAccess: $source.spec.enableSuperuserAccess} })
		| merge (if $drill or ($source.spec.superuserSecret? | default null) == null { {} } else { {superuserSecret: {name: $source.spec.superuserSecret.name}} })
		| merge (if ($source.spec.postgresql?.parameters? | default null) == null { {} } else { {postgresql: {parameters: $source.spec.postgresql.parameters}} }))
	let metadata = ({name: $name} | merge (if $drill { {annotations: {"cnpg.io/reconcilePodSpec": "disabled"}} } else { {} }))
	{apiVersion: "postgresql.cnpg.io/v1", kind: "Cluster", metadata: $metadata, spec: $spec}
}

# The Secrets the source's Cluster names, which a restore (never a drill) must have beside it: the superuser's, the application user's, and its managed roles' passwords.
export def source-secrets [source: record]: nothing -> list<string> {
	[$source.spec.superuserSecret?.name? (bootstrap-of $source).secret]
		| append ($source.spec.managed?.roles? | default [] | each {|r| $r.passwordSecret?.name? })
		| compact | uniq
}

# Where a source archives: its plugin's `serverName`, or the Cluster's own name when the plugin names none (the plugin's default).
export def origin-folder [source: record, cluster: string]: nothing -> string {
	(barman-plugin $source).parameters?.serverName? | default $cluster
}

# The Cluster's barman-cloud plugin entry (by its name, never by position: another plugin may come first), or an empty record: its `parameters` hold the store (`barmanObjectName`) and the
# folder it archives to (`serverName`, which is the Cluster's name when unset).
export def barman-plugin [cluster: record]: nothing -> record {
	$cluster.spec.plugins? | default [] | where name == "barman-cloud.cloudnative-pg.io" | get -o 0 | default {}
}

# The store a Cluster archives to, found and not guessed: the plugin's `barmanObjectName`; when it names none, `<cluster>-backup` (what common/db_backup.nu names it) or `<cluster without -db>-backup`
# (what the engine's emitter names it), whichever exists in the namespace. `explicit` is a store the caller named, which must exist all the same.
export def find-store [namespace: string, source: record, cluster: string, explicit: string]: nothing -> any {
	let named = if ($explicit | is-not-empty) { [$explicit] } else {
		let p = ((barman-plugin $source).parameters?.barmanObjectName? | default "")
		if ($p | is-not-empty) { [$p] } else { [$"($cluster)-backup" $"($cluster | str replace -r '-db$' '')-backup"] | uniq }
	}
	let found = ($named | where {|n| exists-in $namespace $"objectstore/($n)" })
	if ($found | length) > 1 { error make {msg: $"both ($found | str join ' and ') exist in ($namespace) and the Cluster's plugin names none: say which with --store"} }
	if ($found | is-empty) { error make {msg: $"no ObjectStore of ($cluster) in ($namespace): looked for ($named | str join ', ')"} }
	$found.0
}

# Whether `kind/name` exists in `namespace`: only the answer of kubectl says so (`--ignore-not-found` gives an empty answer for none); a failed read, a network error included, is an error and never "absent".
def exists-in [namespace: string, object: string]: nothing -> bool {
	let r = (^kubectl -n $namespace get $object -o name --ignore-not-found | complete)
	if $r.exit_code != 0 { error make {msg: $"reading ($object) in ($namespace) failed: ($r.stderr | str trim)"} }
	($r.stdout | str trim | is-not-empty)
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
	let names = (credential-configmaps $sources)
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

# The token settings of a render for a server (`backups.google.token`), each needed to sign in there: refused, before anything is written, when there are none or a provider or an audience is missing or empty.
def sign-in-of [node: any, server: string]: nothing -> record {
	let where = if ($server | is-empty) { "the server" } else { $"the server ($server)" }
	let t = (($node | default {}).backups?.google?.token? | default null)
	if $t == null or ($t.provider? | default "" | is-empty) or ($t.audience? | default "" | is-empty) {
		error make {msg: $"the app's render for ($where) has no backups.google.token with a provider and an audience \(and its project, service account\): there is no sign-in for a store at Google there. Nothing was written"}
	}
	$t
}

# The sign-in of a database read on one server, for its copy on another: the credential file's audience is the provider of `node` (the app's render for that server) and the token the Cluster asks Kubernetes for
# has the audience of its pool, so file and token agree and both name the server the copy runs on. Refuses, before anything is written, when the render has no `backups.google.token` (a copy would sign in as the
# source's server, and Google would refuse it only after the restore has waited its hour), and when its provider is the one the source's file already names.
export def target-sign-in [google: record, node: any, server: string]: nothing -> record {
	let where = if ($server | is-empty) { "the target server" } else { $"the server ($server)" }
	let t = (sign-in-of $node $server)
	let want = $"//iam.googleapis.com/($t.provider)"
	let file = ($google.configmap.data."credentials.json" | from json)
	if ($file.audience? | default "") == $want {
		error make {msg: $"the app's render for ($where) gives the same Google provider as the source's credential file \(($t.provider)\): the token of the copy would be refused there. Nothing was written"}
	}
	# Only the token the credential file reads is the sign-in's: another projected token of the Cluster keeps its audience.
	let path = ($file.credential_source?.file? | default "")
	let mine = ($google.projectedVolumeTemplate.sources | where {|x| ($x.serviceAccountToken? | default null) != null and $"/projected/($x.serviceAccountToken.path)" == $path })
	if ($mine | is-empty) { error make {msg: $"the credential file reads its token from ($path), and the Cluster's projected volume has no token at that path: the copy's audience cannot be set. Nothing was written"} }
	$google
	| update configmap.data {|g| {"credentials.json": ($file | upsert audience $want | to json)} }
	| update projectedVolumeTemplate.sources {|g| $g.projectedVolumeTemplate.sources | each {|x| if ($x.serviceAccountToken? | default null) != null and $"/projected/($x.serviceAccountToken.path)" == $path { $x | update serviceAccountToken.audience $t.audience } else { $x } } }
}

# What a keyless Google store needs in a Cluster on another server, from the app's render for that server (`render node-config <release.cue> "" --server <name>`) and from nothing the live
# database holds: the token volume with the audience that server's pool admits, the credential file naming that server's provider and `account` (the login to read as), and the variables.
# Each server has a pool and a provider of its own (infra/gcp/backups.cue), so the live Cluster's file and token, which name the app's own server's, would be refused there. Refuses when the render
# has no `backups.google.token`: there is nothing to sign in with. The same shape as `google-wiring`.
export def node-google [node: record, store: string, --server: string = "", --account: string = "backup-restore"]: nothing -> record {
	let t = (sign-in-of $node $server)
	let name = $"($store)-google"
	let file = {
		type: "external_account"
		audience: $"//iam.googleapis.com/($t.provider)"
		subject_token_type: "urn:ietf:params:oauth:token-type:jwt"
		token_url: "https://sts.googleapis.com/v1/token"
		credential_source: {file: "/projected/token"}
		service_account_impersonation_url: $"https://iamcredentials.googleapis.com/v1/projects/-/serviceAccounts/($account)@($t.project).iam.gserviceaccount.com:generateAccessToken"
	}
	{
		projectedVolumeTemplate: {sources: [
			{serviceAccountToken: {path: "token", audience: $t.audience, expirationSeconds: 3600}}
			{configMap: {name: $name, items: [{key: "credentials.json", path: "credentials.json"}]}}
		]}
		env: [{name: "GOOGLE_APPLICATION_CREDENTIALS", value: "/projected/credentials.json"} {name: "GOOGLE_CLOUD_PROJECT", value: $t.project}]
		configmap: {apiVersion: "v1", kind: "ConfigMap", metadata: {name: $name}, data: {"credentials.json": ($file | to json)}}
	}
}

# Whether a rule's peers (`from` of an ingress rule, `to` of an egress one) include the Cluster's pods by its label.
def names-cluster [rule: record, side: string, cluster: string]: nothing -> bool {
	($rule | get -o $side | default []) | any {|peer| (($peer.podSelector?.matchLabels? | default {}) | get -o "cnpg.io/cluster") == $cluster }
}

# The directions a policy governs: its policyTypes, or, when it names none, Ingress, and Egress too when it has egress rules (Kubernetes' own default).
def policy-types [p: record]: nothing -> list {
	let named = ($p.spec?.policyTypes? | default null)
	if $named != null { $named } else { ["Ingress"] | append (if ($p.spec?.egress? | default [] | is-not-empty) { ["Egress"] } else { [] }) }
}

# The source's policies of other pods that name the Cluster as a peer, with the directions the copy would govern, and which the target holds already by name and by content: the same pods selected, and at
# least those directions, so the pods the copy adds a rule for are restricted there already and nothing is isolated that was free. A policy of the same name that selects other pods, or governs fewer of
# those directions, is another policy: `held` leaves it out and `differing` names it, so the restore says it skipped it.
def peer-needs [source: list, target: list, cluster: string]: nothing -> list {
	$source | each {|p|
		let own = ((($p.spec?.podSelector?.matchLabels? | default {}) | get -o "cnpg.io/cluster") == $cluster)
		let copy = if $own { null } else { peer-spec $p $cluster }
		if $copy != null {
			let have = ($target | where {|t| $t.metadata.name == $p.metadata.name })
			let same = ($have | is-not-empty) and (($have.0.spec?.podSelector? | default {}) == ($p.spec?.podSelector? | default {})) and ($copy.policyTypes | all {|d| $d in (policy-types $have.0) })
			{name: $p.metadata.name, held: $same, differing: (($have | is-not-empty) and not $same)}
		}
	} | compact
}

export def present-policies [source: list, target: list, cluster: string]: nothing -> list {
	peer-needs $source $target $cluster | where held | get name
}

export def differing-policies [source: list, target: list, cluster: string]: nothing -> list {
	peer-needs $source $target $cluster | where differing | get name
}

# What a policy of other pods (the services') adds for the new Cluster: only the rules that name the source Cluster as a peer, and only the directions they are in and the policy governs (an egress rule of a
# policy whose policyTypes leave Egress out does nothing there, and a copy that governed it would isolate pods the source leaves open), so the copy can only add access.
def peer-spec [p: record, cluster: string]: nothing -> any {
	let types = (policy-types $p)
	let ing = if "Ingress" in $types { $p.spec.ingress? | default [] | where {|r| names-cluster $r from $cluster } } else { [] }
	let eg = if "Egress" in $types { $p.spec.egress? | default [] | where {|r| names-cluster $r to $cluster } } else { [] }
	if ($ing | is-empty) and ($eg | is-empty) { return null }
	({podSelector: $p.spec.podSelector, policyTypes: ((if ($ing | is-not-empty) { ["Ingress"] } else { [] }) | append (if ($eg | is-not-empty) { ["Egress"] } else { [] }))}
		| merge (if ($ing | is-empty) { {} } else { {ingress: $ing} })
		| merge (if ($eg | is-empty) { {} } else { {egress: $eg} }))
}

# The policies of `from` for the Cluster `restored`, the label's value being the new name wherever it stands, and so the policy's name (its own with `cluster` replaced, else suffixed), since policies of a
# namespace add up and one of the same name would be refused or replaced. Two kinds: those that select the source Cluster (its own pods' rules), whole; and those of other pods (the services')
# whose rules name it as a peer, only the rules that do, and only when the target already holds that policy under its own name (`present`): those pods are then restricted there already, so the copy only adds
# the way to the new Cluster, and nothing is isolated that was not. One that names the Cluster by an expression, which the rename would not follow, is refused.
export def netpol-docs [policies: list, cluster: string, restored: string, present: list = []]: nothing -> list {
	let needle = $"\"cnpg.io/cluster\":\"($cluster)\""
	let swap = $"\"cnpg.io/cluster\":\"($restored)\""
	let by_expr = ('"key":"cnpg\.io/cluster","operator":"[A-Za-z]+","values":\[[^\]]*"' + ($cluster | str replace -a "." "\\.") + '"')
	let expr = ($policies | where {|p| ($p | to json -r) =~ $by_expr } | each {|p| $p.metadata.name })
	if ($expr | is-not-empty) { error make {msg: $"the network policies ($expr | str join ', ') name the Cluster with matchExpressions, which a copy for another Cluster cannot follow: make theirs by hand"} }
	let made = ($policies | each {|p|
		let own = ((($p.spec?.podSelector?.matchLabels? | default {}) | get -o "cnpg.io/cluster") == $cluster)
		let spec = if $own { $p.spec } else if $p.metadata.name in $present { peer-spec $p $cluster } else { null }
		if $spec != null {
			let name = if ($p.metadata.name | str contains $cluster) { $p.metadata.name | str replace $cluster $restored } else { $"($p.metadata.name)-($restored)" }
			({apiVersion: $p.apiVersion, kind: $p.kind, metadata: ({name: $name} | merge (if ($p.metadata.labels? | default null) == null { {} } else { {labels: $p.metadata.labels} })), spec: $spec} | to json -r | str replace -a $needle $swap | from json)
		}
	} | compact)
	# Two policies of the source that come out under one name would be one create refused halfway through, or one copy lost: `x` becomes `x-<restored>`, and `x-<cluster>` becomes the same.
	let twice = ($made | get metadata.name | uniq --repeated)
	if ($twice | is-not-empty) { error make {msg: $"the network policies of ($cluster) would be made twice under the name ($twice | str join ', ') for ($restored): rename one of them in the source, or make the copy's policies by hand. Nothing was written"} }
	$made
}

# Whether an object already in the target is what the restore would write there, so a following copy may use it: a Secret by its data and type (never printed), a ConfigMap by its data, anything else by
# the fields of its spec that the restore names (the object may hold more, such as a retention policy).
export def same-content [want: record, have: record]: nothing -> bool {
	match $want.kind {
		"Secret" => ((($want.data? | default {}) == ($have.data? | default {})) and (($want.type? | default "") == ($have.type? | default "")))
		# a file of JSON is the same when it parses to the same: its key order and spacing are no difference
		"ConfigMap" => (same-files ($want.data? | default {}) ($have.data? | default {}))
		# the store may hold more than the restore names (a retention policy); a policy must be what would be written
		"ObjectStore" => ($want.spec | columns | all {|c| ($want.spec | get $c) == ($have.spec? | default {} | get -o $c) })
		_ => (($want.spec? | default null) == ($have.spec? | default null))
	}
}

def same-files [want: record, have: record]: nothing -> bool {
	if ($want | columns | sort) != ($have | columns | sort) { return false }
	$want | columns | all {|c|
		let w = ($want | get $c)
		let h = ($have | get $c)
		if ($c | str ends-with ".json") { (try { $w | from json } catch { $w }) == (try { $h | from json } catch { $h }) } else { $w == $h }
	}
}

# Which of `docs` are already in `to`, each as `kind/name` and whether it is the same (same-content).
def existing-docs [to: string, docs: list]: nothing -> list {
	$docs | each {|d|
		let kind = ($d.kind | str lowercase)
		let ref = $"($kind)/($d.metadata.name)"
		if (exists-in $to $ref) { {ref: $ref, same: (same-content $d (kj -n $to get $kind $d.metadata.name))} }
	} | compact
}

# Refuses, before any write, when one of `objects` (`kind/name`) already exists in `namespace`. Everything written there is made with `create`, so nothing is ever overwritten either.
def refuse-existing [namespace: string, objects: list<string>] {
	let there = ($objects | where {|o| exists-in $namespace $o })
	if ($there | is-not-empty) { error make {msg: $"($there | str join ', ') already exist in ($namespace): a restore never writes over what is there, so it is a second restore into this namespace, or an earlier one's leftovers. Nothing was written"} }
}

# The documents of the store and its credentials' Secret, to be made in another namespace (a keyless store has no Secret: its Cluster's token volume and credential file go with `google-wiring`).
# No retentionPolicy: a store another namespace reads must never prune the one it copies.
def store-docs [from: string, store: string, --as: string = "", --archive-as: string = "", --archive-path: string = "", --keyless]: nothing -> list {
	let obj = (kj -n $from get objectstore $store)
	# `--keyless`: the copy signs in with the pod's token alone, whatever the store it is copied from signs in with: it names no key and no Secret of one is copied
	let secret = if $keyless { null } else { store-secret $obj }
	let name = if ($as | is-empty) { $obj.metadata.name } else { $as }
	let main = {apiVersion: $obj.apiVersion, kind: $obj.kind, spec: ($obj.spec | reject -o retentionPolicy), metadata: {name: $name}}
	let main = if $keyless { $main | update spec.configuration.googleCredentials {gkeEnvironment: true} } else { $main }
	# a following copy writes to a store of its own, with the same sign-in, whose path is the one given
	let own = if ($archive_path | is-empty) { [] } else { [($main | update metadata.name $archive_as | update spec.configuration.destinationPath $archive_path)] }
	(if $secret != null { [(secret-doc $from $secret)] } else { [] }) | append $main | append $own
}

def secret-doc [from: string, name: string]: nothing -> record {
	let s = (kj -n $from get secret $name)
	{apiVersion: $s.apiVersion, kind: $s.kind, type: $s.type, data: $s.data, metadata: {name: $s.metadata.name}}
}

# Makes each document in `to` with `create` and says what it made: `made` (`kind/name` with the UID the create answered) and, when a create failed, `failed` (its `kind/name` and the error). An object whose create
# failed is never counted as made: its answer may have been lost, or it may be someone else's.
def create-docs [to: string, docs: list]: nothing -> record {
	mut made = []
	for d in $docs {
		let ref = $"($d.kind | str lowercase)/($d.metadata.name)"
		let r = ($d | to json | ^kubectl -n $to create -f - -o json | complete)
		if $r.exit_code != 0 { return {made: $made, failed: {ref: $ref, error: ($r.stderr | str trim)}} }
		$made = ($made | append {ref: $ref, uid: (try { $r.stdout | from json | get metadata.uid } catch { "" })})
	}
	{made: $made, failed: null}
}

# What an operator does after a restore stopped, as lines to copy (printed with `print -e`, since an error box wraps and decorates them). `stage`: `ready` (the Cluster is not known ready, nor the lake dropped),
# `backup` (the first backup's create failed or its outcome is unknown) or `wait` (the Backup exists). `tunnelled`: the restore ran through a tunnel whose kubeconfig is gone.
def remaining-steps [restored: string, to: string, first: string, backup: string, runs_events: bool, stage: string, tunnelled: bool, ctx: string = ""]: nothing -> string {
	# Every kubectl line names the server it is for: run against the server the database was read from, the lake drop would drop live data.
	let kc = if ($ctx | is-empty) { "kubectl" } else { $"kubectl --context ($ctx)" }
	let create = $"echo '($backup)' | ($kc) create -f -"
	([
		(if $tunnelled { if ($ctx | is-empty) { "0. open the tunnel to the node and its kubeconfig context again first: the ones this command used are gone, and kubectl would otherwise run against whatever context is current" } else { $"0. open the tunnel to the server of the kubeconfig context ($ctx), where this restore was made, again first: the one this command used is gone. Every kubectl line below names that context, so none can run against the server the database was read from" } })
		(if $stage == "ready" { $"1. wait until ($restored) in ($to) is ready: ($kc) -n ($to) get cluster ($restored)" })
		(if $stage == "ready" and $runs_events { $"2. drop the restored lake database: ($kc) -n ($to) exec ($restored)-1 -c postgres -- psql -U postgres -XAtc 'DROP DATABASE IF EXISTS lake WITH \(FORCE\)'" })
		(match $stage {
			"wait" => $"3. the first base backup exists: ($kc) -n ($to) get backup ($first) -o jsonpath='{.status.phase}'. If it is running, wait. If it failed, delete it by name and make it again: ($kc) -n ($to) delete backup ($first) ; ($create)"
			"backup" => $"3. take its first base backup, unless ($kc) -n ($to) get backup ($first) --ignore-not-found shows it \(then see its phase: running, wait; failed, delete it by name first\): ($create)"
			_ => $"3. then take its first base backup: ($create)   \(and wait for it to complete\)"
		})
		"4. a restored database counts as backed up only after that backup and a passed drill"
	] | compact | str join "\n")
}

# An error whose steps are printed whole, one per line, beforehand: the error box would wrap them.
def fail-with [msg: string, steps: string] {
	print -e $"What remains:\n($steps)"
	error make {msg: $msg}
}

# Undoes a run that failed before its Cluster was known to exist, touching only what it made. The Cluster is read first: when it exists, or the read fails, nothing is deleted (another run may have made
# the rest, or the answer to this run's own create was lost). Otherwise each object made by this run is deleted only when its UID is still the one the create answered. Returns what to tell.
def undo-creates [to: string, restored: string, made: list, failed: any]: nothing -> string {
	# A Cluster whose create may have gone through (a timeout, a lost answer) is not known to be absent: only a definite refusal of the API server says it is not there.
	if $failed != null and ($failed.ref | str starts-with "cluster/") and not ($failed.error =~ '\((Invalid|Forbidden|BadRequest|AlreadyExists)\)') {
		return $"nothing was deleted: the answer to the create of ($failed.ref) is unknown \(($failed.error)\), so it may exist and read what this run made: ($made | get ref | str join ', '). Look at cluster/($restored) in ($to) first"
	}
	let unsure = if $failed == null { "" } else { $"; ($failed.ref) failed to be made \(($failed.error)\) and may have been left behind, or be someone else's: not deleted" }
	let c = (^kubectl -n $to get $"cluster/($restored)" -o name --ignore-not-found | complete)
	if $c.exit_code != 0 { return $"nothing was deleted: reading cluster/($restored) failed \(($c.stderr | str trim)\), so whose the objects in ($to) are is unknown($unsure)" }
	if ($c.stdout | str trim | is-not-empty) { return $"nothing was deleted: cluster/($restored) exists in ($to), made by this run or another, and the objects it reads must stay($unsure)" }
	mut notes = []
	for m in $made {
		let u = (^kubectl -n $to get $m.ref --ignore-not-found -o "jsonpath={.metadata.uid}" | complete)
		if $u.exit_code != 0 { $notes = ($notes | append $"($m.ref) not deleted: reading it failed"); continue }
		let now = ($u.stdout | str trim)
		if $now == "" { continue }
		if $now != $m.uid or $m.uid == "" { $notes = ($notes | append $"($m.ref) not deleted: it is not the one this run made"); continue }
		let d = (^kubectl -n $to delete $m.ref --ignore-not-found | complete)
		if $d.exit_code != 0 { $notes = ($notes | append $"($m.ref) could not be deleted: ($d.stderr | str trim)") }
	}
	let left = if ($notes | is-empty) { "" } else { $", except: ($notes | str join ', ')" }
	$"what this run made in ($to) was deleted($left)($unsure)"
}

# The ConfigMaps of a projected volume that carry the credential file (an item `credentials.json`): the Google one, never Kubernetes' default volume (its token, `kube-root-ca.crt` and the namespace),
# whose ConfigMap is no credential file.
def credential-configmaps [sources: any]: nothing -> list<string> {
	$sources | default [] | where {|s| ($s.configMap?.items? | default [] | any {|i| $i.path? == "credentials.json" or $i.key? == "credentials.json" }) } | each {|s| $s.configMap.name }
}

# The Cluster's token wiring (volume, variables, credential file) read from the live source, or null when the store is neither keyless nor has the Cluster a token volume. A keyless store signs in with
# the token; a store with a stored key may carry the token pieces too (`google: {token}`), and a recovery Cluster has them whenever the source does. `account` is the login to read as (empty: the source's).
def wiring-of [namespace: string, cluster: string, store: string, --account: string = ""]: nothing -> any {
	let keyless = ((store-kind (kj -n $namespace get objectstore $store)) == "keyless")
	let c = (kj -n $namespace get cluster $cluster)
	# An unrelated projected volume is no token: the Google variables say it is one.
	let has_vars = (($c.spec.env? | default [] | where {|e| $e.name in [GOOGLE_APPLICATION_CREDENTIALS GOOGLE_CLOUD_PROJECT] } | length) == 2)
	if not $keyless and not ($has_vars and ($c.spec.projectedVolumeTemplate? | default null) != null) { return null }
	let name = (credential-configmaps $c.spec.projectedVolumeTemplate?.sources? | get -o 0)
	if $name == null { error make {msg: $"($store) ($cluster) has a token volume or a keyless store but no credential file in it: ($cluster) has no token volume with a credential file"} }
	google-wiring $c (kj -n $namespace get configmap $name) --account $account
}

# The point a drill of a named backup restores to: the backup, the WAL position and the counts saved at it, all three or none. The saved counts are
# `{lsn, databases: [name], skipped: [name], tables: [{table: "<database>/<schema.table>", rows}]}` (all three required: `databases` because one with no table counts for nothing, `skipped` the ones that refuse connections) and name their own position, which must be the one asked for. Null when none is given: the drill then takes its own.
export def given-point [backup_id: string, target_lsn: string, counts_file: string]: nothing -> any {
	let given = [$backup_id $target_lsn $counts_file] | where {|x| $x | is-not-empty } | length
	if $given == 0 { return null }
	if $given != 3 { error make {msg: "a drill of a named backup needs --backup-id, --target-lsn and --counts together: the backup, the position and the counts saved at that position"} }
	let saved = (open --raw $counts_file | from json)
	if $saved.lsn != $target_lsn { error make {msg: $"the counts in ($counts_file) were read at ($saved.lsn), not at ($target_lsn)"} }
	if ($saved.databases? | default null) == null or ($saved.skipped? | default null) == null { error make {msg: $"the counts in ($counts_file) name no `databases` or no `skipped`: a database with no table, or one that refuses connections, would not be missed"} }
	{backup_id: $backup_id, lsn: $target_lsn, databases: ($saved.databases | sort), skipped: ($saved.skipped | sort), rows: ($saved.tables | sort-by table)}
}

# Whether `kind/name` exists in the cluster kubectl is pointed at: `--ignore-not-found -o name` says so, and a failed read, a server out of reach included, is an error and never "absent".
def exists-in-cluster [object: string]: nothing -> bool {
	let r = (^kubectl get $object --ignore-not-found -o name | complete)
	if $r.exit_code != 0 { error make {msg: $"reading ($object) failed, so it is not known whether it is there: ($r.stderr | str trim). Nothing was written"} }
	($r.stdout | str trim | is-not-empty)
}

# Why a scratch Cluster is not ready, for the error of a timeout: the Cluster's phase and its reason, what the pods wait for, and the last lines of the recovery job. Each read may fail and says so; none stops the
# others, hides the error it is added to, or stops the deletion that follows.
def scratch-evidence [scratch: string]: nothing -> string {
	let read = {|label: string, body: closure| try { let t = (do $body | str trim); if ($t | is-empty) { $"($label): nothing" } else { $"($label): ($t)" } } catch {|e| $"($label): could not be read \(($e.msg)\)" } }
	let lines = [
		(do $read "Cluster phase" {|| k -n $scratch get cluster drill-db -o "jsonpath={.status.phase}" --request-timeout=15s })
		(do $read "Cluster phaseReason" {|| k -n $scratch get cluster drill-db -o "jsonpath={.status.phaseReason}" --request-timeout=15s })
		(do $read "pods waiting" {||
			(kj -n $scratch get pods --request-timeout=15s).items | each {|p|
				($p.status.initContainerStatuses? | default [] | append ($p.status.containerStatuses? | default [])) | where {|c| ($c.state?.waiting? | default null) != null } | each {|c| $"($p.metadata.name)/($c.name) ($c.state.waiting.reason? | default '?'): ($c.state.waiting.message? | default '')" }
			} | flatten | str join "; "
		})
		(do $read "pods not ready" {||
			(kj -n $scratch get pods --request-timeout=15s).items | each {|p|
				($p.status.conditions? | default []) | where {|c| $c.status == "False" } | each {|c| $"($p.metadata.name) ($c.type) ($c.reason? | default '?'): ($c.message? | default '')" }
			} | flatten | str join "; "
		})
		(do $read "recovery job's last lines" {|| k -n $scratch logs -l "cnpg.io/cluster=drill-db,cnpg.io/jobRole=full-recovery" --tail=20 --all-containers --ignore-errors --request-timeout=15s | lines | each {|l| $l | str trim } | str join " | " })
	]
	$"\n($lines | str join "\n")"
}

# The image the database runs, on the server it is restored on. A released app's is `<server's own registry>/<repo>:<tag>@<digest>`, an address every server has for its own registry, so the target's registry has
# it only when something was released there. `images` is `{own, target_own, source, target}`: the address a server calls its registry, the target's, and the addresses through which this machine reaches the
# source's and the target's (the tunnels' `registry` forwards); null when both are one server. An image from anywhere else the target pulls itself and is left alone. What is not there is copied with crane,
# digest and all, then its digest is read back; a copy that fails or comes back with another digest refuses the command before it writes a database, namespace or backup (the one thing written first is the image, under the tag
# `drill-<12 hex of the digest>` of its own: the target's other tags are never read or moved). Answers the image's name on the target.
export def ensure-image [image: string, images: any, --refuse-without-crane]: nothing -> string {
	let p = (image-plan $image $images)
	if $p == null { return $image }
	# Without crane the registry cannot be asked, so whether a copy is needed is not known: a drill refuses, a restore (which worked without crane before) goes on, and says so.
	if (which crane | is-empty) {
		if $refuse_without_crane { error make {msg: $"the database image ($image) is in the server's own registry, which the other server does not have until a release puts it there, and crane copies it: crane is not installed. No database, namespace or backup was written"} }
		print -e $"WARNING: crane is not installed, so whether the other server's registry holds ($image) is not known and it was not copied: the Cluster is made with its name there, and its pod cannot start without it"
		return $p.target_ref
	}
	let there = $"($images.target)/($p.repo)@($p.digest)"
	if (^crane manifest --insecure $there | complete).exit_code == 0 { return $p.target_ref }
	# Always to a tag of its own, named by the digest: the target's version tags are never read, so a read that fails cannot lead to moving one. A manifest read that failed only costs one more copy.
	let dest = $"($images.target)/($p.repo):drill-($p.digest | str replace 'sha256:' '' | str substring 0..<12)"
	let left = "No database, namespace or backup was written; the target's registry may hold part of the image"
	let copy = (^crane copy --insecure $"($images.source)/($p.repo)@($p.digest)" $dest | complete)
	if $copy.exit_code != 0 { error make {msg: $"the database image ($image) is not in the other server's registry and could not be copied there: ($copy.stderr | str trim). ($left)"} }
	let got = (^crane digest --insecure $dest | complete)
	if $got.exit_code != 0 or ($got.stdout | str trim) != $p.digest { error make {msg: $"the database image was copied to the other server's registry as ($dest), but its digest there could not be confirmed as ($p.digest) \(read: ($got.stdout | str trim) ($got.stderr | str trim)\). ($left)"} }
	$p.target_ref
}

# What an image name says about where it is: null when it is not in the server's own registry (or there is no other server), else its repository, tag, digest and its name on the target.
export def image-plan [image: string, images: any]: nothing -> any {
	if $images == null { return null }
	let own = $"($images.own)/"
	if not ($image | str starts-with $own) { return null }
	let rest = ($image | str substring ($own | str length)..)
	let parts = ($rest | split row "@")
	let digest = ($parts | get -o 1 | default "")
	if ($digest | is-empty) { error make {msg: $"the database image ($image) is in the server's own registry and names no digest, so a copy of it could not be checked. Nothing was written"} }
	let named = ($parts | first | split row ":")
	{repo: ($named | first), tag: ($named | get -o 1 | default ""), digest: $digest, target_ref: $"($images.target_own)/($rest)"}
}

# The drill: how long a backup and a restore take, and whether every table of every database came back with its rows, counted exactly at one recovery point.
# `cluster` defaults to `<app>-db`; the store is the one the Cluster's plugin names (see find-store), and a database that is no app may name it. With a `named` point (given-point) nothing is written to the
# live database: that backup is restored to that position and compared with the counts saved there. The scratch cluster reads a keyless Google store as `account` (read only), never as the database's own
# login; a store with a stored key has its key copied (the database's own, until the token volume replaces it), so only a keyless drill is read only.
# With `target_kubeconfig` (and `target_node`, the app's render for that server) the scratch namespace, the store and the scratch database are made on that server; everything else, the database, its store and its
# Secrets, is read from the current one, and the only things written there are the base backup and the closed WAL file. A Google store is then read there as `account` with the provider, audience and credential file
# of `target_node` (node-google), never the live database's: the scratch store names no key and no Secret of one is copied. A render with none refuses before the first write.
export def drill [app: string, namespace: string, --cluster: string = "", --store: string = "", --scratch: string = "restore-drill", --keep, --named: any = null, --account: string = "backup-restore", --target-kubeconfig: string = "", --target-node: any = null, --source-node: any = null, --target-server: string = "", --where: string = "", --images: any = null, --ready-limit: duration = 1hr, --poll: duration = 5sec] {
	let on_target = {|body| if ($target_kubeconfig | is-empty) { do $body } else { with-env {KUBECONFIG: $target_kubeconfig} { do $body } } }
	let cluster = if ($cluster | is-empty) { $"($app)-db" } else { $cluster }
	let source = (kj -n $namespace get cluster $cluster)
	let store = (find-store $namespace $source $cluster $store)
	let origin = (origin-folder $source $cluster)
	let primary = ($source.status.currentPrimary)
	# Only an answer says the namespace is not there: a server that cannot be reached is no empty server, and the live one would still get the backup, the restore point and the WAL switch.
	if (do $on_target {|| exists-in-cluster $"namespace/($scratch)" }) {
		error make {msg: $"namespace ($scratch) exists: a drill is running, or --keep left one"}
	}
	# On another server a store at Google is read with that server's own sign-in, taken from the app's render for it: the live Cluster's token and credential file name the app's own server's pool.
	let other_google = ($target_kubeconfig | is-not-empty) and ((store-kind (kj -n $namespace get objectstore $store)) in [key keyless])
	let google = if $other_google { node-google $target_node $store --server $target_server --account $account } else { wiring-of $namespace $cluster $store --account $account }
	# Each server has a provider of its own: a render that gives the same one for both (a stored-key store included), or the live credential file's own, makes a token the new server would refuse.
	if $other_google {
		let mine = ($source_node.backups?.google?.token?.provider? | default null)
		if $mine != null and $mine == $target_node.backups.google.token.provider {
			error make {msg: $"the app's renders for its own server and for the server ($target_server) give the same Google provider \(($mine)\): the token of the new server would be refused there. Nothing was written"}
		}
		let live_cluster = (kj -n $namespace get cluster $cluster)
		if (store-kind (kj -n $namespace get objectstore $store)) == "keyless" and (credential-configmaps $live_cluster.spec.projectedVolumeTemplate?.sources? | is-not-empty) {
			let live = (wiring-of $namespace $cluster $store --account $account)
			if $live != null and (($live.configmap.data."credentials.json" | from json).audience == ($google.configmap.data."credentials.json" | from json).audience) {
				error make {msg: $"the app's render for the server ($target_server) gives the same Google provider as the live database's credential file \(($target_node.backups.google.token.provider)\): that server's token would be refused there. Nothing was written"}
			}
		}
	}
	# The Cluster is built before anything is written, with a position that is no one's: a source it cannot be made from fails here, not after a base backup.
	recovery-cluster $source "drill-db" $origin $store --target-lsn "0/0" --google $google --drill | ignore
	# What the scratch needs on the other server, found before the first write: the operator's kinds, the storage class the source names, and the database image, which a released app keeps in the server's own registry.
	if ($target_kubeconfig | is-not-empty) {
		do $on_target {||
			for crd in [clusters.postgresql.cnpg.io objectstores.barmancloud.cnpg.io] {
				if not (exists-in-cluster $"customresourcedefinition/($crd)") { error make {msg: $"the server has no ($crd): the CloudNativePG operator and its barman plugin come first. Nothing was written"} }
			}
			let class = ($source.spec.storage.storageClass? | default null)
			if $class != null and not (exists-in-cluster $"storageclass/($class)") { error make {msg: $"the server has no storage class ($class), which the database asks for. Nothing was written"} }
		}
	}
	let source = ($source | update spec.imageName (ensure-image $source.spec.imageName $images --refuse-without-crane))
	# 1. A base backup now, so the drill restores today's data; or the backup and position it was given.
	let live = ($named == null)
	let name = $"drill-(date now | format date '%Y%m%d%H%M%S')"
	let t0 = (date now)
	if $live {
		{apiVersion: "postgresql.cnpg.io/v1", kind: "Backup", metadata: {name: $name, namespace: $namespace}, spec: {cluster: {name: $cluster}, method: "plugin", pluginConfiguration: {name: "barman-cloud.cloudnative-pg.io"}}}
			| to json | k apply -f - | ignore
		wait-backup $namespace $name
	}
	let backup_s = (((date now) - $t0) / 1sec | math round)
	# The restore reads this very backup: left to itself it takes the newest one that ended before the position, which on an idle database may be an older one.
	let backup_id = if $live { (k -n $namespace get backup $name -o "jsonpath={.status.backupId}" | str trim) } else { $named.backup_id }
	if ($backup_id | is-empty) { error make {msg: $"backup ($name) completed without a backupId"} }
	# The counts and the WAL position come from one instant: the restore stops before that position, so both describe the same point. Then the WAL
	# holding it is closed and archived, so the restore reaches it. A named point was saved earlier and its WAL is long archived.
	let point = if $live { (consistent {|| counts-all $namespace $primary }) } else { $named }
	let before = $point.rows
	if $live { close-wal $namespace $primary }
	# 2. The restore, into a scratch Cluster that reads the store and writes none.
	# Outside the try that deletes: a create that failed may have failed because someone else's namespace is there, which is never ours to delete.
	try { do $on_target {|| k create namespace $scratch | ignore } } catch {|e| error make {msg: $"creating the namespace ($scratch) failed: ($e.msg). It may exist, made by someone else, so nothing was deleted"} }
	let failure = (try {
		# read from the app's own server, made on the one the scratch is for
		let docs = (store-docs $namespace $store --keyless=$other_google)
		do $on_target {||
			for d in $docs { $d | to json | k -n $scratch create -f - | ignore }
			if $google != null { $google.configmap | to json | k -n $scratch create -f - | ignore }
			recovery-cluster $source "drill-db" $origin $store --target-lsn $point.lsn --backup-id $backup_id --google $google --drill | to json | k -n $scratch create -f - | ignore
		}
		let t1 = (date now)
		loop {
			if (do $on_target {|| k -n $scratch get cluster drill-db -o "jsonpath={.status.readyInstances}" | str trim }) == "1" { break }
			if ((date now) - $t1) > $ready_limit { error make {msg: $"the restore was not ready in ($ready_limit)(do $on_target {|| scratch-evidence $scratch })"} }
			sleep $poll
		}
		let restore_s = (((date now) - $t1) / 1sec | math round)
		let after = (do $on_target {|| counts $scratch "drill-db-1" })
		# 3. What came back.
		let size = (do $on_target {|| k -n $scratch exec drill-db-1 -c postgres -- psql -U postgres -XAtc "SELECT pg_size_pretty(sum(pg_database_size(datname))) FROM pg_database" | str trim })
		print $"backup ($backup_id): ($backup_s)s; restore of ($cluster) \(($size)\): ($restore_s)s; databases: ($point.databases | length); tables: ($before | length)"
		if ($point.skipped | is-not-empty) { print $"NOT COMPARED: ($point.skipped | str join ', ') refuse connections \(datallowconn = false\), so their tables cannot be counted" }
		# a database that refuses connections is in neither list of counted ones, so the lists of all databases are compared: one lost is lost whatever it allowed
		let differ = ((mismatch-databases ($point.databases | append $point.skipped | uniq | sort) ($after.databases | append $after.skipped | uniq | sort)) | append (mismatch $before $after.rows))
		if ($differ | is-not-empty) { error make {msg: $"the restore at ($point.lsn) differs from the database there:\n($differ | str join "\n")\nA table counted as 0 that came back with rows may have been truncated during the count: run the drill again. Fewer rows restored than counted, or a missing table, is a real difference"} }
		print $"every table of every database has exactly the rows it had at ($point.lsn)(if ($where | is-not-empty) { $' on ($where)' })"
		null
	} catch {|e| $e.msg })
	# The scratch namespace goes whatever happened, and its deletion is checked: one that is not deleted holds a restored
	# database. Its failure joins the drill's own, and is never hidden by it or by a pass.
	let cleanup = if $keep { null } else {
		let d = (do $on_target {|| ^kubectl delete namespace $scratch --wait=false --request-timeout=15s | complete })
		if $d.exit_code != 0 { $"deleting the scratch namespace ($scratch) failed, so a restored database is still there: ($d.stderr | str trim)" } else { null }
	}
	if $failure != null and $cleanup != null { error make {msg: $"($failure); and ($cleanup)"} }
	if $failure != null { error make {msg: $failure} }
	if $cleanup != null { error make {msg: $cleanup} }
}

# Waits for a Backup to complete: at most `limit` (an hour), then it is said, never waited for ever.
export def wait-backup [namespace: string, name: string, --limit: duration = 1hr, --poll: duration = 5sec] {
	let t = (date now)
	loop {
		let phase = (k -n $namespace get backup $name -o "jsonpath={.status.phase}" | str trim)
		if $phase == "completed" { break }
		if $phase == "failed" {
			let why = (k -n $namespace get backup $name -o "jsonpath={.status.error}" | str trim)
			error make {msg: $"backup ($name) failed: ($why)"}
		}
		if ((date now) - $t) > $limit { error make {msg: $"backup ($name) was not completed in ($limit)"} }
		sleep $poll
	}
}

# Why a restore of an app that runs events is refused: the lake's Parquet files are on a volume the backups do not hold, and its catalog is in the database `lake`, which the restore brings
# back pointing at files the volume no longer has (or never had). Null when the app runs none, or when `drop_lake` says the restored catalog is to be dropped.
export def lake-refusal [app: string, runs_events: bool, drop_lake: bool]: nothing -> any {
	if not $runs_events or $drop_lake { return null }
	$"($app) runs events: the lake's files are on the volume ($app)-lake, which the backups do not hold, so a restored catalog would name files that are gone. Restore with --drop-lake to drop the restored `lake` database \(the next release makes it again, empty\), or do not restore"
}

# A recovery Cluster for a real incident, in `to` (the design, A real restore). It reads the old folder of the store and archives under a new `server_name` in the same bucket, so it never writes to the old
# path; it has the plugin, the source's token volume and GOOGLE_CLOUD_PROJECT (a keyless store), the source's sign-in settings (superuser access and Secret, the application database, owner and Secret,
# parameters), its managed roles, and the Secrets they name; and, once ready, takes a base backup at once. It signs in as the database's own login (the recovery account `backup-<store>` admits), which the drill
# never does. For an app that runs events (its lake writer's Deployment is there), only with `drop_lake`: the restored `lake` database is then dropped.
# A restore never writes over anything: when the Cluster, its first Backup or any Secret, store or credential file it would make is already in `to` it stops before the first write, since a second restore
# would otherwise point a running recovered database at a new, empty folder (and, with --drop-lake, drop its `lake`). What it writes it makes with `create`.
export def restore-to [app: string, from: string, to: string, --cluster: string = "", --store: string = "", --target-time: string = "", --server-name: string = "", --drop-lake, --ready-limit: duration = 1hr, --poll: duration = 5sec, --tunnelled, --follow, --name: string = "", --target-kubeconfig: string = "", --target-context: string = "", --target-node: any = null, --target-server: string = "", --archive-path: string = "", --images: any = null] {
	# Another server's namespace may have the very name of the source's: only on the same server is it the database's own.
	if $to == $from and ($target_kubeconfig | is-empty) { error make {msg: $"--to is the namespace the database lives in (($from)): restore into another"} }
	let cluster = if ($cluster | is-empty) { $"($app)-db" } else { $cluster }
	let source = (kj -n $from get cluster $cluster)
	let store = (find-store $from $source $cluster $store)
	let origin = (origin-folder $source $cluster)
	let restored = if ($name | is-empty) { recovery-name $cluster } else { $name }
	let server = if ($server_name | is-empty) { $"($restored)-(date now | date to-timezone UTC | format date '%Y%m%d%H%M%S')" } else { $server_name }
	# Names that end up in paths, labels and object names: nothing else is accepted.
	if not ($server =~ '^[A-Za-z0-9][A-Za-z0-9._-]*$') { error make {msg: $"--server-name ($server) is no folder name: letters, digits, dots, dashes and underscores, starting with a letter or a digit"} }
	if not ($restored =~ '^[a-z0-9]([a-z0-9-]*[a-z0-9])?$') { error make {msg: $"--name ($restored) is no Cluster name: lower case letters, digits and dashes"} }
	if ($archive_path | is-not-empty) and not $follow { error make {msg: "--archive-path goes with --follow: a plain restore archives in the store it reads"} }
	# An app runs events when its lake writer's Deployment is there, or when the Cluster still manages the role `lake` (a first release that failed and was rolled back leaves no Deployment,
	# but the backups hold the lake database all the same).
	let roles = ($source.spec.managed?.roles? | default [])
	let runs_events = ((k -n $from get deployment $"($app)-lake" --ignore-not-found -o name | str trim | is-not-empty) or ($roles | any {|r| $r.name == "lake" }))
	let refusal = (lake-refusal $app $runs_events $drop_lake)
	if $refusal != null { error make {msg: $refusal} }
	if $follow and $runs_events { error make {msg: $"($app) runs events, and a copy that follows is read only: the restored lake database cannot be dropped on it. Restore without --follow, or drop the lake after the copy is promoted"} }
	# On another server the copy signs in with that server's own provider and token audience, from the app's render for it: the source's file and token name the source's server, whose pool the other's Google would refuse.
	let google = (wiring-of $from $cluster $store)
	let google = if $google == null or ($target_kubeconfig | is-empty) { $google } else { target-sign-in $google $target_node $target_server }
	# Everything it will write, built (and so checked against the source) and looked for in `to` before the first write.
	# A copy that follows reads the source's folder and writes its own: its stores have names of its own, so one the target already holds under the source's name (another server's folder) is never taken for it.
	let read_store = if $follow { $"($restored)-backup" } else { $store }
	let write_store = if $follow and ($archive_path | is-not-empty) { $"($restored)-archive" } else { $read_store }
	let recovery = (recovery-cluster $source $restored $origin $read_store --target-time $target_time --google $google --archive-as $server --roles $roles --follow=$follow --archive-store $write_store)
	let first = $"($restored)-first"
	let secrets = (source-secrets $source)
	let store_obj = (kj -n $from get objectstore $store)
	if ($archive_path | is-not-empty) {
		let have = ($store_obj.spec.configuration?.destinationPath? | default "")
		let scheme = {|u| $u | split row "://" | first }
		if ($have | is-not-empty) and (do $scheme $have) != (do $scheme $archive_path) { error make {msg: $"--archive-path ($archive_path) is on another kind of storage than the store it is copied from \(($have)\): the store keeps its sign-in, which would not fit"} }
	}
	# What it makes is made on the server `target_kubeconfig` names (everything read here is from the source's).
	let on_target = {|body| if ($target_kubeconfig | is-empty) { do $body } else { with-env {KUBECONFIG: $target_kubeconfig} { do $body } } }
	# Policies are copied for a copy that follows only: a plain restore never made any.
	let items = if $follow { (kj -n $from get networkpolicy).items } else { [] }
	let held = if $follow { do $on_target {|| (kj -n $to get networkpolicy).items } } else { [] }
	let present = if $follow { present-policies $items $held $cluster } else { [] }
	let skipped = if $follow { differing-policies $items $held $cluster } else { [] }
	if ($skipped | is-not-empty) { print $"not copied, as the policy of that name in ($to) differs from the source's \(other pods, or fewer directions\), so the new Cluster has no rule there: ($skipped | str join ', ')" }
	let netpols = if $follow { netpol-docs $items $cluster $restored $present } else { [] }
	let docs = ((store-docs $from $store --as (if $follow { $read_store } else { "" }) --archive-as $write_store --archive-path $archive_path)
		| append ($secrets | where {|n| $n != (store-secret $store_obj) } | each {|n| secret-doc $from $n })
		| append (if $google == null { [] } else { [$google.configmap] })
		| append $netpols
		| append $recovery)
	do $on_target {||
	k get namespace $to | ignore
	refuse-existing $to [$"cluster/($restored)" $"backup/($first)"]
	# A plain restore never meets what it would make. A copy that follows is made beside a database of the same app (the return copy, on the old server), whose Secrets, store and credential file are already there:
	# an object whose content is what would be written is used and said so, never counted as made (a failed run must not delete it); one that differs refuses, before any write.
	let there = (existing-docs $to $docs)
	let blocked = if $follow { $there | where {|e| not $e.same } } else { $there }
	if ($blocked | is-not-empty) {
		let why = if $follow { "differ from what this restore would write there" } else { "already exist" }
		error make {msg: $"($blocked | get ref | str join ', ') ($why) in ($to): a restore never writes over what is there, so it is a second restore into this namespace, or an earlier one's leftovers. Nothing was written"}
	}
	let reused = ($there | get ref)
	let docs = ($docs | where {|d| $"($d.kind | str lowercase)/($d.metadata.name)" not-in $reused })
	if ($reused | is-not-empty) { print $"reused, as they are equal to what would be made: ($reused | str join ', ')" }
	# The database image on the target (ensure-image): after every refusal above, before the first create, and the Cluster is made with the image's name there.
	let image = (ensure-image $source.spec.imageName $images)
	let docs = if $image == $source.spec.imageName { $docs } else { $docs | each {|d| if $d.kind == "Cluster" { $d | update spec.imageName $image } else { $d } } }
	let backup = {apiVersion: "postgresql.cnpg.io/v1", kind: "Backup", metadata: {name: $first, namespace: $to}, spec: {cluster: {name: $restored}, method: "plugin", pluginConfiguration: {name: "barman-cloud.cloudnative-pg.io"}}} | to json -r
	let steps = {|stage| remaining-steps $restored $to $first $backup $runs_events $stage $tunnelled $target_context }
	# Everything is made with `create`, one document at a time, and an object counts as made only when its own create answered (with its UID). Nothing of these existed a moment ago, but another restore
	# may be running: a failure before the Cluster is known to exist deletes only what this run made (undo-creates), and never what it cannot tell is its own.
	let r = (create-docs $to $docs)
	if $r.failed != null {
		let said = (undo-creates $to $restored $r.made $r.failed)
		fail-with $"the restore stopped before the Cluster was made: ($r.failed.ref): ($r.failed.error); ($said). If cluster/($restored) exists in ($to), the steps below finish it" (do $steps "ready")
	}
	# From here the Cluster exists, and a failure leaves it as it is, with the steps that remain.
	let ready = (try {
		let t = (date now)
		loop {
			if (k -n $to get cluster $restored -o "jsonpath={.status.readyInstances}" | str trim) == "1" { break }
			if ((date now) - $t) > $ready_limit { error make {msg: $"the restore was not ready in ($ready_limit)"} }
			sleep $poll
		}
		if $runs_events {
			k -n $to exec $"($restored)-1" -c postgres -- psql -U postgres -XAtc "DROP DATABASE IF EXISTS lake WITH (FORCE)" | ignore
			print $"the restored lake database of ($app) is dropped: the next release makes it again, empty. Its Parquet files stay on the volume ($app)-lake: see the README"
		}
		null
	} catch {|e| $e.msg })
	if $ready != null { fail-with $"($ready). cluster/($restored) in ($to) exists" (do $steps "ready") }
	# The restored database counts as backed up only after its own base backup (and a passed drill). Once the Backup is made its name is taken: a retry of the create would be refused.
	let made = (try { $backup | k create -f - | ignore; null } catch {|e| $e.msg })
	if $made != null { fail-with $"the first base backup was not made: ($made). cluster/($restored) in ($to) exists" (do $steps "backup") }
	let waited = (try { wait-backup $to $first --limit $ready_limit --poll $poll; null } catch {|e| $e.msg })
	if $waited != null { fail-with $"($waited). cluster/($restored) in ($to) exists" (do $steps "wait") }
	print $"cluster/($restored) in ($to) is recovering from ($store)(if ($target_time | is-not-empty) { $' up to ($target_time)' })(if $follow { ', keeps applying ' + $origin + ' (it never writes there)' }), archives as ($server) and took its first base backup; switching ($app) to it is a human step"
	}
}

# The options that belong to one verb, refused with the other: a `restore` given a position would otherwise return the latest state and report success.
export def refuse-options [verb: string, given: record] {
	let own = if $verb == "drill" { [keep backup_id target_lsn counts server] } else { [to target_time server_name drop_lake follow name server from_server archive_path] }
	let other = if $verb == "drill" { [to target_time server_name drop_lake follow name from_server archive_path] } else { [keep backup_id target_lsn counts] }
	let wrong = ($other | where {|o| ($given | get -o $o | default null) not-in [null "" false] })
	if ($wrong | is-not-empty) {
		let names = ($wrong | each {|w| $"--($w | str replace -a '_' '-')" } | str join ", ")
		error make {msg: $"($names) do not belong to `($verb)`: ($names) would be ignored, and a ($verb) would report success without doing what was asked"}
	}
	if (($given.cluster? | default "") | is-not-empty) or (($given.store? | default "") | is-not-empty) {
		if ($given.namespace? | default "" | is-empty) { error make {msg: "--cluster and --store go with --namespace: an app's own are found from its node config"} }
	}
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
	--counts: string = ""      # drill: a file of the counts saved at that position: {lsn, databases: [name], skipped: [name], tables: [{table: "<db>/<schema.table>", rows}]}, all required
	--drop-lake                # restore: for an app that runs events, drop the restored lake database (its files are not backed up)
	--follow                   # restore: a copy that keeps applying the archive it was restored from, and never writes to it (needs --server-name, the folder it writes)
	--name: string = ""        # restore: the Cluster's name (default `<app>-restore`)
	--from-server: string = "" # restore: read the database, its store and its Secrets from this server (the tag `server=<name>`; default the app's own)
	--archive-path: string = "" # restore --follow: the store the copy writes gets this destination path (the folders it writes are then not inside the one it follows)
	--server: string = ""      # restore, drill: make it on this server (the app's release.cue, tag `server=<name>`); what it is restored from is read from the app's own
] {
	if $verb not-in [drill restore] { error make {msg: $"unknown verb ($verb): drill | restore"} }
	refuse-options $verb {namespace: $namespace, cluster: $cluster, store: $store, to: $to, target_time: $target_time, server_name: $server_name, keep: $keep, backup_id: $backup_id, target_lsn: $target_lsn, counts: $counts, drop_lake: $drop_lake, follow: $follow, name: $name, server: $server, from_server: $from_server, archive_path: $archive_path}
	if $follow and ($server_name | is-empty) { error make {msg: "--follow needs --server-name: the folder the copy writes, which is never the one it follows"} }
	if $verb == "restore" and ($to | is-empty) { error make {msg: "restore needs --to <namespace>"} }
	let named = if $verb == "drill" { given-point $backup_id $target_lsn $counts } else { null }
	if ($namespace | is-not-empty) {
		if ($cluster | is-empty) { error make {msg: "--namespace goes with --cluster"} }
		if ($server | is-not-empty) or ($from_server | is-not-empty) { error make {msg: "--server and --from-server go with an app: a database that is no app runs against the current kubeconfig"} }
		# the app's short name, not `name`: that is the flag --name
		let short = ($cluster | str replace -r '-db$' '')
		if $verb == "drill" { drill $short $namespace --cluster $cluster --store $store --keep=$keep --named $named } else { restore-to $short $namespace $to --cluster $cluster --store $store --target-time $target_time --server-name $server_name --drop-lake=$drop_lake --follow=$follow --name $name --archive-path $archive_path }
		return
	}
	let app_info = (runtime resolve-app $app)
	let node = (render node-config $app_info.cue_path "" --server $from_server)
	if ($node.backups? | default null) == null { error make {msg: $"($app_info.name) declares no Node.backups"} }
	# The target's node, and whether it is the same server as the one read from: judged by where its API is, never by the text of a tag (`--server current` may be the default).
	let other = if $verb == "restore" or ($server | is-not-empty) { render node-config $app_info.cue_path "" --server $server } else { $node }
	let same = ($other.api.ssh == $node.api.ssh and $other.api.remotePort == $node.api.remotePort)
	# Both kubeconfigs are made from the caller's own, before either is put in the environment: the first is minified to one context, which the second would not find.
	tunnel with-tunnel $node.api $node.build {|fwd|
		let kubeconfig = (tunnel kubeconfig $node.context $fwd.api)
		try {
			if $verb == "drill" and $same {
				with-env {KUBECONFIG: $kubeconfig} { drill $node.name $node.namespace --keep=$keep --named $named }
				# A name that resolves to the server the database lives on tests nothing new: the render may still give the old address.
				if ($server | is-not-empty) { print $"--server ($server) is the app's own server \(($other.api.ssh), context ($other.context)\): no other server was tested" }
			} else if $verb == "drill" {
				# The other server's own tunnel: the scratch is made there through it, the database is read through the first.
				tunnel with-tunnel $other.api $other.build {|fwd2|
					let target = (tunnel kubeconfig $other.context $fwd2.api)
					try {
						let images = {own: $node.build.registry.host, target_own: $other.build.registry.host, source: $"127.0.0.1:($fwd.registry)", target: $"127.0.0.1:($fwd2.registry)"}
						with-env {KUBECONFIG: $kubeconfig} { drill $node.name $node.namespace --keep=$keep --named $named --target-kubeconfig $target --target-node $other --source-node $node --target-server $server --where $"server ($server): ($other.api.ssh), context ($other.context)" --images $images }
					} finally { rm -f $target }
				}
			} else if $same {
				with-env {KUBECONFIG: $kubeconfig} { restore-to $node.name $node.namespace $to --target-time $target_time --server-name $server_name --drop-lake=$drop_lake --tunnelled --follow=$follow --name $name --target-context $node.context --archive-path $archive_path }
			} else {
				# The other server's own tunnel: what is made there is made through it, what is read stays on the first.
				tunnel with-tunnel $other.api $other.build {|fwd2|
					let target = (tunnel kubeconfig $other.context $fwd2.api)
					try {
						with-env {KUBECONFIG: $kubeconfig} { restore-to $node.name $node.namespace $to --target-time $target_time --server-name $server_name --drop-lake=$drop_lake --tunnelled --follow=$follow --name $name --target-kubeconfig $target --target-context $other.context --target-node $other --target-server $server --archive-path $archive_path --images {own: $node.build.registry.host, target_own: $other.build.registry.host, source: $"127.0.0.1:($fwd.registry)", target: $"127.0.0.1:($fwd2.registry)"} }
					} finally { rm -f $target }
				}
			}
		} finally { rm -f $kubeconfig }
	}
}
