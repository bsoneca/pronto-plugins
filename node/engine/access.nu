# access.nu: who may read and write what in an app's database, live against stated (PRONTO-4825). It reports and changes nothing.
#
#   nu node/release.nu --access [--app <dir>] [--preview <name>]   exit 0: the same; 5: they differ
#
# Stated is what a database built from the app's own files holds: the `database`, `migrate` and `auth` processes of
# .bayt/process-compose.yaml, upstream's own build of it for a host launch, run here on free ports and removed (auth makes its
# schema, mecha_auth, and two views of it when it starts). Live is one
# read-only query of the namespace's primary. Both answer the same lines (`sql`): what decides an access, as well as each grant,
# since a function's body, a view's query or a trigger opens a table as a policy does. What it leaves out: node/README.md.

use scratch.nu
use tunnel.nu

# One line a fact. Left out: PostgreSQL's own schemas, pgroll's (its versioned views, public_<migration>, among them), the initdb
# Job's record and what an extension owns. Of roles, only the exact lines CloudNativePG's own two answer as it makes them, so that
# anything a hand gives one, or a role named like them, is a line. The empty search_path makes every name in an expression print
# whole. The timeouts are the live side's: a migration's lock ends the report with an error, never holds it.
export const sql = r#'SET lock_timeout = '10s';
SET statement_timeout = '60s';
SET search_path = '';
WITH ns AS (SELECT oid, nspname, nspowner, nspacl FROM pg_namespace WHERE nspname !~ '^(pg_|information_schema$|pgroll$|_pronto_initdb$|public_[0-9])' AND (2615, oid) NOT IN (SELECT classid, objid FROM pg_depend WHERE deptype = 'e')),
rel AS (SELECT c.oid, format('%I.%I', nspname, relname) AS name, relkind, relowner, relacl, relrowsecurity, relforcerowsecurity, reloptions FROM pg_class c JOIN ns ON ns.oid = relnamespace
  WHERE relkind IN ('r', 'p', 'v', 'm', 'S', 'f') AND (1259, c.oid) NOT IN (SELECT classid, objid FROM pg_depend WHERE deptype = 'e')),
fn AS (SELECT p.* FROM pg_proc p JOIN ns ON ns.oid = pronamespace WHERE (1255, p.oid) NOT IN (SELECT classid, objid FROM pg_depend WHERE deptype = 'e')),
acl(kind, name, acl) AS (
  SELECT 'schema', format('%I', nspname), coalesce(nspacl, acldefault('n', nspowner)) FROM ns
  UNION ALL SELECT CASE relkind WHEN 'S' THEN 'sequence' ELSE 'table' END, name, coalesce(relacl, acldefault(CASE relkind WHEN 'S' THEN 's' ELSE 'r' END::"char", relowner)) FROM rel
  UNION ALL SELECT 'column', format('%s.%I', name, attname), attacl FROM pg_attribute JOIN rel ON rel.oid = attrelid WHERE attacl IS NOT NULL AND NOT attisdropped
  UNION ALL SELECT 'function', oid::regprocedure::text, coalesce(proacl, acldefault('f', proowner)) FROM fn
  UNION ALL SELECT format('default of %I for %s in', pg_get_userbyid(defaclrole), CASE defaclobjtype WHEN 'r' THEN 'tables' WHEN 'S' THEN 'sequences' WHEN 'f' THEN 'functions' ELSE defaclobjtype::text END), coalesce((SELECT nspname FROM pg_namespace n WHERE n.oid = defaclnamespace), 'every schema'), defaclacl
    FROM pg_default_acl
  UNION ALL SELECT 'parameter', parname, paracl FROM pg_parameter_acl),
fact(line) AS (SELECT format('%s %s: %s may %s%s', kind, name, CASE grantee WHEN 0 THEN 'everyone' ELSE pg_get_userbyid(grantee)::text END, privilege_type, CASE WHEN is_grantable THEN ' and grant it' ELSE '' END) FROM acl, aclexplode(acl)
UNION ALL SELECT format('owner of the database: %s', pg_get_userbyid(datdba)) FROM pg_database WHERE datname = current_database()
UNION ALL SELECT format('owner of schema %I: %s', nspname, pg_get_userbyid(nspowner)) FROM ns
UNION ALL SELECT format('owner of %s: %s', name, pg_get_userbyid(relowner)) FROM rel
UNION ALL SELECT regexp_replace(format('policy %I on %s: %s for %s to %s using (%s) with check (%s)', polname, polrelid::regclass, CASE WHEN polpermissive THEN 'permissive' ELSE 'restrictive' END,
    CASE polcmd WHEN 'r' THEN 'select' WHEN 'a' THEN 'insert' WHEN 'w' THEN 'update' WHEN 'd' THEN 'delete' ELSE 'all' END,
    (SELECT string_agg(CASE r WHEN 0 THEN 'everyone' ELSE pg_get_userbyid(r)::text END, ', ' ORDER BY pg_get_userbyid(r)) FROM unnest(polroles) r),
    pg_get_expr(polqual, polrelid), pg_get_expr(polwithcheck, polrelid)), '\s+', ' ', 'g') FROM pg_policy
UNION ALL SELECT format('row security of %s: %s%s', name, CASE WHEN relrowsecurity THEN 'on' ELSE 'off' END, CASE WHEN relforcerowsecurity THEN ', for its owner too' ELSE '' END) FROM rel WHERE relkind IN ('r', 'p')
UNION ALL SELECT format('function %s: of %s, runs as its %s%s%s, %s, settings (%s), body %s', oid::regprocedure, pg_get_userbyid(proowner), CASE WHEN prosecdef THEN 'owner' ELSE 'caller' END, CASE WHEN proleakproof THEN ', leakproof' ELSE '' END, CASE WHEN proisstrict THEN ', strict' ELSE '' END, CASE provolatile WHEN 'i' THEN 'immutable' WHEN 's' THEN 'stable' ELSE 'volatile' END,
    (SELECT string_agg(o, ', ' ORDER BY o) FROM unnest(proconfig) o), md5(concat_ws(' ', pg_get_function_arguments(oid), prosrc, pg_get_function_sqlbody(oid)))) FROM fn
UNION ALL SELECT format('view %s: options (%s), query %s', name, (SELECT string_agg(o, ', ' ORDER BY o) FROM unnest(reloptions) o), md5(pg_get_viewdef(oid))) FROM rel WHERE relkind IN ('v', 'm')
UNION ALL SELECT regexp_replace(format('trigger: %s: %s', pg_get_triggerdef(t.oid), CASE tgenabled WHEN 'O' THEN 'on' WHEN 'D' THEN 'off' WHEN 'R' THEN 'on a replica only' ELSE 'always on' END), '\s+', ' ', 'g')
    FROM pg_trigger t JOIN rel ON rel.oid = tgrelid WHERE NOT tgisinternal
UNION ALL SELECT format('role %I: %s', rolname, concat_ws(', ', CASE WHEN rolsuper THEN 'superuser' END, CASE WHEN rolbypassrls THEN 'bypasses row security' END, CASE WHEN rolcreaterole THEN 'makes roles' END, CASE WHEN rolcreatedb THEN 'makes databases' END,
    CASE WHEN rolreplication THEN 'replicates' END, CASE WHEN rolcanlogin THEN 'logs in' END, CASE WHEN rolinherit THEN 'inherits' ELSE 'does not inherit' END)) FROM pg_roles
UNION ALL SELECT format('role %s is in %s: %s', pg_get_userbyid(member), pg_get_userbyid(roleid), concat_ws(', ', CASE WHEN inherit_option THEN 'inherits it' END, CASE WHEN set_option THEN 'may become it' END, CASE WHEN admin_option THEN 'may grant it' END))
    FROM pg_auth_members)
SELECT line FROM fact WHERE line NOT IN ('role streaming_replica: replicates, logs in, inherits', 'role cnpg_metrics_exporter: logs in, inherits', 'role cnpg_metrics_exporter is in pg_monitor: inherits it, may become it')
ORDER BY 1;
'#

# What the operator does to the logins a release states (`logins` is Node.database.logins, schema/node.cue), for psql: it makes or
# alters each, takes it out of every role its inRoles does not list, whichever migration put it there, and grants it those.
export def login-sql [logins: record]: nothing -> list<string> {
	let each_login = ($logins | transpose name spec | each {|l| {name: $l.name, roles: ($l.spec | get -o inRoles | default [])} })
	[
		...($each_login | each {|l| $"SELECT 'CREATE ROLE \"($l.name)\"' WHERE to_regrole\('\"($l.name)\"'\) IS NULL \\gexec" })
		...($each_login | each {|l| $"ALTER ROLE \"($l.name)\" LOGIN INHERIT NOSUPERUSER NOBYPASSRLS NOCREATEROLE NOCREATEDB NOREPLICATION;" })
		...($each_login | each {|l|
			let listed = ($l.roles | each {|r| $"'($r | str replace --all "'" "''")'" } | str join ", ")
			$"SELECT format\('REVOKE %I FROM %I', pg_get_userbyid\(roleid\), '($l.name)'\) FROM pg_auth_members WHERE member = to_regrole\('\"($l.name)\"'\) AND pg_get_userbyid\(roleid\) <> ALL \(ARRAY[($listed)]::text[]\) \\gexec"
		})
		...($each_login | each {|l| $l.roles | each {|r| $"GRANT \"($r | str replace --all '"' '""')\" TO \"($l.name)\";" } } | flatten)
	]
}

# The lines of a database built from the app's files. process-compose runs the launch's own processes, so its reading of them
# is the launch's; one more, `access`, reads the lines once the last of them is done and ends the run, which stops the database.
# `logins` is Node.database.logins, whose roles the operator keeps in a live database: `access` does the same first (`login-sql`).
export def stated [app_dir: string, logins: record = {}]: nothing -> list<string> {
	let compose = ($app_dir | path join .bayt process-compose.yaml)
	if not ($compose | path exists) { error make {msg: $"the app has no .bayt/process-compose.yaml, which says how its database is built: ($compose)"} }
	let processes = (open $compose | get processes)
	if ($processes.database? | default null) == null { error make {msg: "the app's .bayt/process-compose.yaml has no database process"} }
	let has_migrate = ($processes.migrate? | default null) != null
	if not $has_migrate { print -e "access: the app has no migrate process, so the stated side is what its database files alone build" }
	let has_auth = ($processes.auth? | default null) != null
	let after = (if $has_migrate { {migrate: {condition: process_completed_successfully}} } else { {database: {condition: process_healthy}} }
		| merge (if $has_auth { {auth: {condition: process_healthy}} } else { {} }))
	let work = (^mktemp -d $"(scratch temp-dir)/node-access.XXXXXX" | str trim)
	try {
		let ports = (tunnel free-ports 2 | into string)
		let port = $ports.0
		let query = ($work | path join access.sql)
		let out = ($work | path join access.out)
		[...(login-sql $logins) $sql] | str join "\n" | save $query
		# auth listens once its schema is there (its main.ts awaits `migrate` before it serves)
		let probe = if $has_auth { {auth: {readiness_probe: {exec: {command: $"nc -z 127.0.0.1 ($ports.1)"}, period_seconds: 1, failure_threshold: 120}}} } else { {} }
		{version: "0.5", processes: ($probe | merge {access: {
			entrypoint: [mise x -- psql -h 127.0.0.1 -p $port -U postgres -d postgres -XAtq -v ON_ERROR_STOP=1 -f $query -o $out]
			depends_on: $after
			availability: {exit_on_end: true, exit_on_skipped: true}
		}})} | to json | save ($work | path join access.yaml)
		# MISE_ENV: mise's host environment is the one with PostgreSQL. SAYT_PLATFORM: on a host, auth listens on 127.0.0.1 alone. The app's .env is a launch's, not read here.
		let log = ($work | path join process-compose.out)
		# Its output goes to a file: a pipe would break when this process is killed, and leave the database running. What outlives it ends by itself, and then removes the folder.
		let run = 'trap : HUP TERM; log=$1; parent=$2; work=$3; shift 3; "$@" >"$log" 2>&1; s=$?; kill -0 "$parent" 2>/dev/null || rm -rf "$work"; exit "$s"'
		let r = (with-env {MISE_ENV: "host", SAYT_PLATFORM: "host", BAYT_LOCAL_WORK_DIR: $work, DATABASE_PG_PORT: $port, AUTH_HTTP_PORT: $ports.1, POSTGRES_DB: "postgres", POSTGRES_USER: "postgres"} {
			cd $app_dir
			^sh -c $run sh $log $nu.pid $work mise x -- process-compose -f $compose -f ($work | path join access.yaml) -L ($work | path join process-compose.log) up access -t=false --no-server --disable-dotenv --no-watch | complete
		})
		if $r.exit_code != 0 or not ($out | path exists) {
			# Each line is `[<process><tab>] text`. The database's own are only its shutdown when another process failed.
			let said = (if ($log | path exists) { open --raw $log | decode utf-8 | lines } else { [] } | where {|l| $l != "" and not ($l | str starts-with "{") })
			let others = ($said | where {|l| not ($l =~ '\[database\s*\]') })
			error make {msg: $"the stated database was not built \(process-compose exited ($r.exit_code)\):\n(if ($others | any {|l| $l =~ '\[\w+\s*\]' }) { $others } else { $said } | last 15 | str join "\n")"}
		}
		let lines = (open --raw $out | lines)
		rm -rf $work
		$lines
	} catch {|e|
		rm -rf $work
		error make {msg: $e.msg}
	}
}

# What only one side has. A changed policy is on both.
export def compare [live: list<string>, stated: list<string>]: nothing -> record {
	{live_only: ($live | where {|l| $l not-in $stated }), stated_only: ($stated | where {|l| $l not-in $live })}
}

# The report's lines, the live side first: access the files don't give matters most.
export def text [diff: record, namespace: string]: nothing -> list<string> {
	if ($diff.live_only | is-empty) and ($diff.stated_only | is-empty) { return [$"access: the database of ($namespace) has the policies and grants its files state"] }
	[
		$"ACCESS DIFFERS: the database of ($namespace) and its files: ($diff.live_only | length) only live, ($diff.stated_only | length) only stated. Nothing was changed"
		...($diff.live_only | each {|l| $"  only live:   ($l)" })
		...($diff.stated_only | each {|l| $"  only stated: ($l)" })
	]
}
