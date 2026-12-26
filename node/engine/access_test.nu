# access.nu's query against a throwaway Postgres: `PG_BIN=<bin> ./saytw --script tools.nu nu node/engine/access_test.nu`
# from the repository's root, with Postgres's server binaries (16 or later) in PG_BIN; ci hands it its runner's newest. The
# server listens on a socket in its own folder alone, removed when it ends, failing or not.
# Each case is one change a hand could make to a small app's database: in a transaction rolled back after, the query must
# answer exactly the lines the case names, on the side it names.

use access.nu

def must [what: string, run: closure]: nothing -> string {
	let r = (do $run | complete)
	if $r.exit_code != 0 { error make {msg: $"node/engine/access_test.nu: ($what): ($r.stderr)($r.stdout)"} }
	$r.stdout
}

def psql [text: string]: nothing -> string { must "psql" { $text | ^psql -XAtq -v ON_ERROR_STOP=1 -d postgres -f - } }

# The query's lines once `change` ran, which is then rolled back.
def after [change: string]: nothing -> list<string> { psql $"BEGIN; ($change);\n($access.sql)\nROLLBACK;" | lines }

const app = "
CREATE ROLE anon; CREATE ROLE app_user; CREATE ROLE service BYPASSRLS; CREATE ROLE authenticator LOGIN NOINHERIT; GRANT anon, app_user, service TO authenticator;
CREATE FUNCTION auth_uid() RETURNS text LANGUAGE sql STABLE SET search_path = pg_catalog AS 'SELECT current_setting(''request.sub'', true)';
CREATE FUNCTION kept() RETURNS trigger LANGUAGE plpgsql AS 'BEGIN RAISE EXCEPTION ''kept''; END';
CREATE FUNCTION atomic() RETURNS int LANGUAGE sql BEGIN ATOMIC SELECT 1; END;
CREATE FUNCTION may_see(id int, who text DEFAULT auth_uid()) RETURNS boolean LANGUAGE sql AS 'SELECT who IS NOT NULL';
CREATE TABLE note (id int, owner text, hidden boolean); ALTER TABLE note ENABLE ROW LEVEL SECURITY; GRANT ALL ON note TO app_user, service;
CREATE POLICY mine ON note FOR SELECT TO app_user USING (owner = auth_uid());
CREATE POLICY shown ON note AS RESTRICTIVE FOR SELECT TO app_user USING (NOT hidden);
CREATE TRIGGER keep BEFORE DELETE ON note FOR EACH ROW EXECUTE FUNCTION kept();
CREATE VIEW front WITH (security_invoker = true, security_barrier = true) AS SELECT id FROM note WHERE NOT hidden; GRANT SELECT ON front TO anon;
CREATE MATERIALIZED VIEW counted AS SELECT count(*) AS n FROM note WHERE NOT hidden;
"

# live: what only the changed database answers; stated: what only the unchanged one does. Each is a regex of one line.
const cases = [
	[change, live, stated];
	["ALTER POLICY mine ON note USING (true)", ['^policy mine on public.note: permissive for select to app_user using \(true\)'], ['^policy mine .*public.auth_uid\(\)']]
	["DROP POLICY shown ON note", [], ['^policy shown on public.note: restrictive']]
	["ALTER TABLE note DISABLE ROW LEVEL SECURITY", ['^row security of public.note: off$'], ['^row security of public.note: on$']]
	["GRANT DELETE ON note TO anon", ['^table public.note: anon may DELETE$'], []]
	["GRANT UPDATE (hidden) ON note TO anon", ['^column public.note.hidden: anon may UPDATE$'], []]
	["ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT INSERT ON TABLES TO anon", ['^default of postgres for tables in public: anon may INSERT$'], []]
	["CREATE OR REPLACE FUNCTION auth_uid() RETURNS text LANGUAGE sql STABLE SET search_path = pg_catalog AS 'SELECT owner FROM public.note'", ['^function public.auth_uid\(\): .*, body '], ['^function public.auth_uid\(\): .*, body ']]
	["CREATE OR REPLACE FUNCTION atomic() RETURNS int LANGUAGE sql BEGIN ATOMIC SELECT 2; END", ['^function public.atomic\(\): .*, body '], ['^function public.atomic\(\): .*, body ']]
	["CREATE OR REPLACE FUNCTION may_see(id int, who text DEFAULT 'anyone') RETURNS boolean LANGUAGE sql AS 'SELECT who IS NOT NULL'", ['^function public.may_see\(integer,text\): .*, body '], ['^function public.may_see\(integer,text\): .*, body ']]
	["ALTER FUNCTION kept() SECURITY DEFINER", ['^function public.kept\(\): of postgres, runs as its owner,'], ['^function public.kept\(\): of postgres, runs as its caller,']]
	["ALTER FUNCTION auth_uid() RESET search_path", ['^function public.auth_uid\(\): .* settings \(\),'], ['^function public.auth_uid\(\): .* settings \(search_path=pg_catalog\),']]
	["ALTER FUNCTION kept() LEAKPROOF", ['^function public.kept\(\): .*, leakproof,'], ['^function public.kept\(\): ']]
	["ALTER VIEW front RESET (security_invoker)", ['^view public.front: options \(security_barrier=true\)'], ['^view public.front: options \(security_barrier=true, security_invoker=true\)']]
	["ALTER VIEW front SET (security_barrier = false)", ['^view public.front: options \(security_barrier=false, '], ['^view public.front: options \(security_barrier=true, ']]
	["CREATE OR REPLACE VIEW front WITH (security_invoker = true, security_barrier = true) AS SELECT id FROM note", ['^view public.front: '], ['^view public.front: ']]
	["DROP MATERIALIZED VIEW counted; CREATE MATERIALIZED VIEW counted AS SELECT count(*) AS n FROM note", ['^view public.counted: '], ['^view public.counted: ']]
	["ALTER TABLE note DISABLE TRIGGER keep", ['^trigger: CREATE TRIGGER keep .*: off$'], ['^trigger: CREATE TRIGGER keep .*: on$']]
	["DROP TRIGGER keep ON note", [], ['^trigger: CREATE TRIGGER keep .*: on$']]
	["ALTER TABLE note OWNER TO service", ['^owner of public.note: service$'], ['^owner of public.note: postgres$', '^table public.note: postgres may ']]
	["GRANT ALL ON note TO postgres; ALTER VIEW front OWNER TO app_user; GRANT ALL ON front TO postgres", ['^owner of public.front: app_user$', '^table public.front: app_user may '], ['^owner of public.front: postgres$']]
	["ALTER SCHEMA public OWNER TO app_user", ['^owner of schema public: app_user$', '^schema public: app_user may '], ['^owner of schema public: pg_database_owner$', '^schema public: pg_database_owner may ']]
	["GRANT service TO app_user", ['^role app_user is in service: inherits it, may become it$'], []]
	["GRANT pg_read_all_data TO anon", ['^role anon is in pg_read_all_data: '], []]
	["GRANT anon TO authenticator WITH ADMIN OPTION", ['^role authenticator is in anon: .*may grant it$'], ['^role authenticator is in anon: may become it$']]
	["ALTER ROLE app_user BYPASSRLS", ['^role app_user: bypasses row security, inherits$'], ['^role app_user: inherits$']]
	["ALTER ROLE app_user SUPERUSER", ['^role app_user: superuser, inherits$'], ['^role app_user: inherits$']]
	["ALTER ROLE authenticator INHERIT", ['^role authenticator: logs in, inherits$'], ['^role authenticator: logs in, does not inherit$']]
	["CREATE ROLE back_door LOGIN", ['^role back_door: logs in, inherits$'], []]
	["ALTER ROLE app_user CREATEDB", ['^role app_user: makes databases, inherits$'], ['^role app_user: inherits$']]
	["ALTER DATABASE postgres OWNER TO app_user", ['^owner of the database: app_user$'], ['^owner of the database: postgres$']]
	["ALTER FUNCTION may_see(int, text) STRICT", ['^function public.may_see\(integer,text\): .*, strict, volatile,'], ['^function public.may_see\(integer,text\): .* its caller, volatile,']]
	["ALTER FUNCTION auth_uid() VOLATILE", ['^function public.auth_uid\(\): .* its caller, volatile,'], ['^function public.auth_uid\(\): .* its caller, stable,']]
	["GRANT SET ON PARAMETER session_replication_role TO app_user", ['^parameter session_replication_role: app_user may SET$', '^parameter session_replication_role: postgres may (SET|ALTER SYSTEM)$'], []]
	["GRANT service TO pg_monitor", ['^role pg_monitor is in service: inherits it, may become it$'], []]
	["GRANT pg_write_all_data TO pg_monitor", ['^role pg_monitor is in pg_write_all_data: inherits it, may become it$'], []]
	# a role named like the operator's
	["CREATE ROLE cnpg_backdoor SUPERUSER LOGIN BYPASSRLS", ['^role cnpg_backdoor: superuser, bypasses row security, logs in, inherits$'], []]
	["CREATE ROLE cnpg_backdoor LOGIN; GRANT pg_read_all_data, pg_write_all_data TO cnpg_backdoor", ['^role cnpg_backdoor: logs in, inherits$', '^role cnpg_backdoor is in pg_read_all_data: ', '^role cnpg_backdoor is in pg_write_all_data: '], []]
	["CREATE ROLE cnpg_pooler REPLICATION LOGIN; GRANT pg_execute_server_program TO cnpg_pooler", ['^role cnpg_pooler: replicates, logs in, inherits$', '^role cnpg_pooler is in pg_execute_server_program: '], []]
]

# CloudNativePG's own roles as it makes them, which a live database has and the files do not state: no line. Then what a hand can give them.
const operator = "CREATE ROLE streaming_replica REPLICATION LOGIN; CREATE ROLE cnpg_metrics_exporter LOGIN; GRANT pg_monitor TO cnpg_metrics_exporter"
const operator_cases = [
	[change, live, stated];
	["SELECT", [], []]
	["GRANT pg_write_all_data TO cnpg_metrics_exporter", ['^role cnpg_metrics_exporter is in pg_write_all_data: '], []]
	["GRANT pg_monitor TO cnpg_metrics_exporter WITH ADMIN OPTION", ['^role cnpg_metrics_exporter is in pg_monitor: .*may grant it$'], []]
	["GRANT service TO cnpg_metrics_exporter", ['^role cnpg_metrics_exporter is in service: '], []]
	["ALTER ROLE cnpg_metrics_exporter REPLICATION", ['^role cnpg_metrics_exporter: replicates, logs in, inherits$'], []]
	["ALTER ROLE cnpg_metrics_exporter BYPASSRLS", ['^role cnpg_metrics_exporter: bypasses row security, logs in, inherits$'], []]
	["CREATE ROLE cnpg_pooler; GRANT cnpg_pooler TO cnpg_metrics_exporter WITH ADMIN OPTION", ['^role cnpg_pooler: inherits$', '^role cnpg_metrics_exporter is in cnpg_pooler: .*may grant it$'], []]
	["GRANT pg_read_all_data TO streaming_replica", ['^role streaming_replica is in pg_read_all_data: '], []]
	["GRANT service TO streaming_replica", ['^role streaming_replica is in service: '], []]
	["ALTER ROLE streaming_replica SUPERUSER", ['^role streaming_replica: superuser, replicates, logs in, inherits$'], []]
]

def run-cases [] {
	psql $app | ignore
	let stated = (after "SELECT")
	if ($stated | is-empty) { error make {msg: "node/engine/access_test.nu: the query answered nothing"} }
	let same = (access compare (after "SELECT") $stated)
	if $same != {live_only: [], stated_only: []} { error make {msg: $"node/engine/access_test.nu: two reads of one database differ: ($same | to json)"} }
	for c in [...$cases ...($operator_cases | update change {|c| $"($operator); ($c.change)" })] {
		let d = (access compare (after $c.change) $stated)
		for side in [[got, want, name]; [$d.live_only, $c.live, "live"] [$d.stated_only, $c.stated, "stated"]] {
			let missing = ($side.want | where {|w| not ($side.got | any {|l| $l =~ $w }) })
			let extra = ($side.got | where {|l| not ($side.want | any {|w| $l =~ $w }) })
			if ($missing | is-not-empty) or ($extra | is-not-empty) { error make {msg: $"node/engine/access_test.nu: ($c.change): only ($side.name): no line for ($missing | to json --raw), unexpected ($extra | to json --raw)"} }
		}
		print $"ok  ($c.change)"
	}
	# The logins a release states, made as the operator makes them: a role a migration put one in, and its inRoles does not list, is taken back; another role's stay.
	let odd = "odd\"o'role"
	let roles = (psql ([
		"BEGIN; CREATE ROLE \"odd\"\"o'role\"; CREATE ROLE reader BYPASSRLS; CREATE ROLE keeper; GRANT service, app_user TO reader; GRANT service TO keeper;"
		...(access login-sql {reader: {inRoles: [app_user, $odd]}, keeper: {inRoles: []}, fresh: {inRoles: [reader]}})
		$access.sql
		"ROLLBACK;"
	] | str join "\n") | lines | where {|l| $l =~ '^role (reader|keeper|fresh|authenticator)\b' })
	let want = [
		"role authenticator is in anon: may become it"
		"role authenticator is in app_user: may become it"
		"role authenticator is in service: may become it"
		"role authenticator: logs in, does not inherit"
		"role fresh is in reader: inherits it, may become it"
		"role fresh: logs in, inherits"
		"role keeper: logs in, inherits"
		"role reader is in app_user: inherits it, may become it"
		$"role reader is in ($odd): inherits it, may become it"
		"role reader: logs in, inherits"
	]
	if ($roles | sort) != ($want | sort) { error make {msg: $"node/engine/access_test.nu: the logins a release states: ($roles | to json --raw)"} }
	print "ok  a login is in the roles its inRoles lists, and in no other"
	# A lock a migration holds ends the read with an error (the 10 s are cut to 0.2 s here), never holds it.
	let held = (^sh -c 'psql -XAtq -d postgres -c "BEGIN; LOCK TABLE note IN ACCESS EXCLUSIVE MODE; SELECT pg_sleep(8)" >/dev/null 2>&1 & echo $!' | str trim)
	sleep 1sec
	let blocked = ($access.sql | str replace "lock_timeout = '10s'" "lock_timeout = '200ms'" | ^psql -XAtq -v ON_ERROR_STOP=1 -d postgres -f - | complete)
	^kill $held
	if $blocked.exit_code == 0 or not ($blocked.stderr | str contains "lock timeout") { error make {msg: $"node/engine/access_test.nu: a held lock: ($blocked | to json --raw | str substring 0..400)"} }
	print "ok  a lock another session holds ends the read with an error"
}

def main [] {
	let bin = ($env.PG_BIN? | default "")
	if ($bin | is-empty) or not ($bin | path join pg_ctl | path exists) { error make {msg: $"node/engine/access_test.nu: PG_BIN names no Postgres server binaries: '($bin)'"} }
	let data = (mktemp --directory | path expand)
	$env.PATH = ($env.PATH | prepend $bin)
	$env.PGHOST = $data
	$env.PGUSER = "postgres"
	let failure = (try {
		must "initdb" { ^initdb -D ($data | path join db) -U postgres --auth=trust -E UTF8 } | ignore
		must "pg_ctl start" { ^pg_ctl -D ($data | path join db) -o $"-c listen_addresses='' -c unix_socket_directories=($data)" -l ($data | path join log) start -w } | ignore
		run-cases
		null
	} catch {|e| $e.msg })
	^pg_ctl -D ($data | path join db) stop -m immediate | complete | ignore
	rm -rf $data
	if $failure != null { error make {msg: $failure} }
}
