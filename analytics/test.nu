# The generate step against a fixture app: `./saytw --script tools.nu nu analytics/test.nu`.
# Patches the door three times beside the other hosts' blocks, writes a program's `analytics.out`,
# and holds the schema to its rules by vetting specs that break them.
use analytics.nu
use metal.nu

def check [what: string, ok: bool] {
	if not $ok { error make {msg: $"analytics/test.nu: ($what)"} }
	print $"ok  ($what)"
}

# Whether `cue vet` refuses a spec written beside the schema.
def refused [spec: string] {
	let dir = mktemp --directory
	cp analytics/schema.cue $dir
	$spec | save $"($dir)/spec.cue"
	let out = do { cd $dir; ^cue vet -c . } | complete
	rm --recursive $dir
	$out.exit_code != 0
}

def main [] {
	let dir = mktemp --directory
	cd $dir
	mkdir docker
	"(app) {\n  # pronto-journeys:begin — the terminal's telemetry\n  handle /telemetry {\n  }\n  # pronto-journeys:end\n  # The auth service, unstripped.\n  # Its comment is its own.\n  handle /auth/* {\n    reverse_proxy auth:9999\n  }\n}\n" | save docker/Caddyfile

	analytics route /a/s.js /a/e https://umami.example.com
	let caddy = open --raw docker/Caddyfile
	let stamp = ls docker/Caddyfile | get modified.0
	analytics route /a/s.js /a/e https://umami.example.com
	check "a second patch leaves the door untouched" ((ls docker/Caddyfile | get modified.0) == $stamp)
	check "a second patch changes nothing" ((open --raw docker/Caddyfile) == $caddy)
	check "the tracker and its collector are the only routes" (($caddy | str contains "handle /a/s.js {") and ($caddy | str contains "handle /a/e {"))
	check "the door caps an event's size" ($caddy | str contains "    request_body {\n      max_size 16KB\n    }")
	check "a request for localhost reaches the peer the host door rewrites" (($caddy | str contains "@local host localhost 127.0.0.1") and ($caddy | str contains "reverse_proxy @local {$PRONTO_UPSTREAM_UMAMI:umami:8697}"))
	check "any other request reaches Umami's address" ($caddy | str contains "      reverse_proxy https://umami.example.com {")
	check "neither upstream is sent the app's cookies, authorization or referrer" (($caddy | split row "header_up -Cookie" | length) == 5 and ($caddy | split row "header_up -Authorization" | length) == 5 and ($caddy | split row "header_up -Referer" | length) == 5)
	check "the proxy sends the upstream's own Host" ($caddy | str contains "header_up Host {upstream_hostport}")
	check "the route lands above the auth route's comment" (($caddy | str index-of "pronto-analytics:end") < ($caddy | str index-of "# The auth service"))
	check "another host's block is not nested in ours" (($caddy | str index-of "pronto-journeys:end") < ($caddy | str index-of "pronto-analytics:begin"))

	analytics route /v/s.js /v/e https://u2.example.com
	let moved = open --raw docker/Caddyfile
	check "a changed address replaces the routes" (($moved | str contains "handle /v/s.js {") and not ($moved | str contains "handle /a/s.js {") and not ($moved | str contains "umami.example.com"))

	{
		"analytics.views.sql": "CREATE SCHEMA IF NOT EXISTS analytics;\n"
		"analytics.loader.json": {website: "00000000-0000-4000-8000-000000000001", script: "/a/s.js"}
		"analytics.sql_exporter.yml": "global:\n  min_interval: 60s\n"
		"analytics.business.dashboard.json": {uid: "business-shop"}
	} | to json | analytics write
	check "the views are the app's raw migration" ((open --raw analytics/views.sql) == "CREATE SCHEMA IF NOT EXISTS analytics;\n")
	check "the loader's settings are its module" ((open --raw shell/hatches/analytics/config.js) | str contains 'export default {"website":"00000000-0000-4000-8000-000000000001","script":"/a/s.js"};')
	check "the loader's settings are not in observability/" (not ("observability/analytics.loader.json" | path exists))
	check "the exporter's files are text, as written" ((open --raw observability/analytics.sql_exporter.yml) == "global:\n  min_interval: 60s\n")
	check "the dashboard is JSON in observability/" ((open observability/analytics.business.dashboard.json).uid == "business-shop")

	# The metal host's dashboards: only a ConfigMap that differs is shipped, and the digest follows the files.
	let ds = [{app: "shop", name: "business", folder: "Shop", text: "{\"a\":1}\n"} {app: "shop", name: "perf", folder: "Shop", text: "{\"b\":2}\n"}]
	let live = {"grafana-dashboards-shop-business": "{\"a\":1}\n", "grafana-dashboards-shop-perf": "{\"b\":1}\n"}
	check "a dashboard whose live file differs is stale" ((metal stale $ds $live | get name) == ["perf"])
	check "a dashboard whose ConfigMap is not there is stale" ((metal stale $ds {"grafana-dashboards-shop-business": "{\"a\":1}\n"} | get name) == ["perf"])
	check "no dashboard is stale when every live file is the file" ((metal stale $ds {"grafana-dashboards-shop-business": "{\"a\":1}\n", "grafana-dashboards-shop-perf": "{\"b\":2}\n"} | is-empty))
	check "the dashboards' digest does not follow their order" ((metal dashboards-hash $ds) == (metal dashboards-hash ($ds | reverse)))
	check "the dashboards' digest follows a change of any file" ((metal dashboards-hash $ds) != (metal dashboards-hash ($ds | update 1.text "{\"b\":3}\n")))
	# A dashboard new to the cluster gets its volume and mount, and its app a provider; nothing is removed (PRONTO-591).
	let deploy = {spec: {template: {spec: {volumes: [{name: "data"} {name: "grafana-dashboards-shop-business"}], containers: [{volumeMounts: [{mountPath: "/var/lib/grafana"} {mountPath: "/dashboards/shop/business.json"}]}]}}}}
	let ops = (metal mount-ops $ds $deploy)
	check "a new dashboard gets its volume and its mount, an old one nothing" (($ops | get path) == ["/spec/template/spec/volumes/-" "/spec/template/spec/containers/0/volumeMounts/-"] and ($ops.0.value.configMap.name == "grafana-dashboards-shop-perf") and ($ops.1.value == {name: "grafana-dashboards-shop-perf", mountPath: "/dashboards/shop/perf.json", subPath: "perf.json", readOnly: true}))
	check "a dashboard mounted already adds nothing" ((metal mount-ops ($ds | first 1) $deploy) | is-empty)
	let prov = "apiVersion: 1\nproviders:\n- name: shop\n  folder: Shop\n  options:\n    path: /dashboards/shop\n"
	check "a provisioning with no dashboards.yaml gets every app's provider" (((metal providers-with $ds "<no value>" | from yaml).providers | get name) == ["shop"])
	check "an app with its provider adds none" ((metal providers-with $ds $prov) == null)
	let more = (metal providers-with ($ds | append {app: "operator", name: "traffic", folder: "Operator", text: "{}"}) $prov | from yaml)
	check "an app new to Grafana gets a provider beside the others" ((($more.providers | get name) == ["shop" "operator"]) and ($more.providers.1.folder == "Operator") and ($more.providers.1.options.path == "/dashboards/operator"))

	"(app) {\n}\n" | save --force docker/Caddyfile
	check "a door with no auth route refuses" (try { analytics route /a/s.js /a/e https://umami.example.com; false } catch { true })

	cd -
	rm --recursive $dir

	# The schema's rules, each by a spec that breaks it.
	let head = "package analytics\n#Analytics: _\n"
	let base = {app: "shop"}
	check "a business metric is named business_" (refused "package analytics\nx: #Analytics & {app: \"shop\", metrics: orders: {help: \"h\", select: \"SELECT 1 AS value\"}}\n")
	check "a journey's metric name is no business metric" (refused "package analytics\nx: #Analytics & {app: \"shop\", metrics: journey_runs_total: {type: \"counter\", help: \"h\", select: \"SELECT 1 AS value\"}}\n")
	check "a name under business_journey is refused too" (refused "package analytics\nx: #Analytics & {app: \"shop\", metrics: business_journey_runs: {help: \"h\", select: \"SELECT 1 AS value\"}}\n")
	check "a counter must be named _total" (refused "package analytics\nx: #Analytics & {app: \"shop\", metrics: business_orders: {type: \"counter\", help: \"h\", select: \"SELECT 1 AS value\"}}\n")
	check "a gauge must not be named _total" (refused "package analytics\nx: #Analytics & {app: \"shop\", metrics: business_orders_total: {help: \"h\", select: \"SELECT 1 AS value\"}}\n")
	check "a panel reads only declared metrics" (refused "package analytics\nx: #Analytics & {app: \"shop\", metrics: business_orders: {help: \"h\", select: \"SELECT 1 AS value\"}, rows: [{title: \"r\", panels: [{title: \"p\", expr: \"business_ordres\"}]}]}\n")
	check "a label cannot be app or value" (refused "package analytics\nx: #Analytics & {app: \"shop\", metrics: business_orders: {help: \"h\", labels: [\"app\"], select: \"SELECT 1 AS value\"}}\n")
	check "a barchart names its x" (refused "package analytics\nx: #Analytics & {app: \"shop\", metrics: business_orders: {help: \"h\", select: \"SELECT 1 AS value\"}, rows: [{title: \"r\", panels: [{title: \"p\", kind: \"barchart\", series: \"mode\", expr: \"business_orders\"}]}]}\n")
	check "a barchart names its series" (refused "package analytics\nx: #Analytics & {app: \"shop\", metrics: business_orders: {help: \"h\", select: \"SELECT 1 AS value\"}, rows: [{title: \"r\", panels: [{title: \"p\", kind: \"barchart\", x: \"day\", expr: \"business_orders\"}]}]}\n")
	check "a range over a business metric outside a function of it alone is refused" (refused "package analytics\nx: #Analytics & {app: \"shop\", metrics: business_orders: {help: \"h\", select: \"SELECT 1 AS value\"}, rows: [{title: \"r\", panels: [{title: \"p\", expr: \"quantile_over_time(0.5, business_orders[1d])\"}]}]}\n")
	check "a range inside a function of it alone is fine" (not (refused "package analytics\nx: #Analytics & {app: \"shop\", metrics: business_orders: {help: \"h\", select: \"SELECT 1 AS value\"}, rows: [{title: \"r\", panels: [{title: \"p\", expr: \"max_over_time(business_orders[1d])\"}]}]}\n"))
	check "an alert on a business metric is refused" (refused "package analytics\nx: #AnalyticsUnalerted & {alerts: [{alert: \"JourneyBurn\", expr: \"sum(business_orders) > 3\"}]}\n")
	check "an alert that selects by __name__ what could be a business metric is refused" (refused "package analytics\nx: #AnalyticsUnalerted & {alerts: [{alert: \"JourneyBurn\", expr: \"sum({__name__=~\\\"business.*\\\"}) > 3\"}]}\n")
	check "an alert on a journey's metric is fine" (not (refused "package analytics\nx: #AnalyticsUnalerted & {alerts: [{alert: \"JourneyBurn\", expr: \"sum(journey_runs_total) > 3\"}]}\n"))

	# PRONTO-2427: neither password reaches psql's command line (argv is readable by every process on the machine). A psql in a fresh
	# directory of its own records what it was given: its arguments, its stdin, and the one variable of its environment that is a password.
	let bin = mktemp --directory
	"#!/bin/sh\nprintf '%s\\n' \"$@\" > \"$0.argv\"\ncat > \"$0.stdin\"\nprintf '%s' \"$PGPASSWORD\" > \"$0.pgpassword\"\nprintf '%s' \"$PGOPTIONS\" > \"$0.pgoptions\"\n" | save $"($bin)/psql"
	chmod +x $"($bin)/psql"
	let admin_pw = "adminsecret-5f3a"
	let reader_pw = "readersecret91c7"
	let shown = with-env {PATH: ([$bin] | append $env.PATH | flatten), POSTGRES_PASSWORD: $admin_pw, POSTGRES_USER: "postgres"} {
		analytics open-reader-login "33001" "shop" $reader_pw | into string
	}
	check "psql ran" (($bin | path join "psql.argv" | path exists))
	let argv = open --raw $"($bin)/psql.argv"
	check "the superuser's password is not on psql's command line" (not ($argv | str contains $admin_pw))
	check "the reader's password is not on psql's command line" (not ($argv | str contains $reader_pw))
	check "the command line names no connection string" (not ($argv | str contains "postgres://"))
	check "the superuser's password is in psql's environment" ((open --raw $"($bin)/psql.pgpassword") == $admin_pw)
	check "the reader's password is a variable set on stdin" ((open --raw $"($bin)/psql.stdin") | str contains $"\\set pw '($reader_pw)'")
	check "the reader's role is altered with that variable" ((open --raw $"($bin)/psql.stdin") | str contains "ALTER ROLE analytics_reader LOGIN PASSWORD :'pw';")
	let sql = open --raw $"($bin)/psql.stdin"
	check "the change is one transaction" (($sql | str contains "\nBEGIN;\n") and ($sql | str trim | str ends-with "COMMIT;"))
	check "the server logs no statement, duration or error statement of it" (($sql | str contains "SET LOCAL log_statement = 'none';") and ($sql | str contains "SET LOCAL log_min_duration_statement = -1;") and ($sql | str contains "SET LOCAL log_min_error_statement = 'panic';"))
	let at = $sql | str index-of "ALTER ROLE"
	check "the logging is off before the password is set" (($sql | str index-of "BEGIN;") < ($sql | str index-of "SET LOCAL log_statement") and ($sql | str index-of "SET LOCAL log_statement") < $at and ($sql | str index-of "SET LOCAL log_min_duration_statement") < $at and ($sql | str index-of "SET LOCAL log_min_error_statement") < $at)
	check "sampled logging is off from the connection's start" ((open --raw $"($bin)/psql.pgoptions") == "-c log_transaction_sample_rate=0 -c log_min_duration_sample=-1")
	check "psql is quiet and echoes no statement" (not ($argv =~ "(?m)^(-a|-e|--echo-all|--echo-queries)$"))
	check "a password with syntax in it is refused" (try { analytics open-reader-login "33001" "shop" "x'; \\! id"; false } catch { true })
	check "no password is printed" (not (($shown | str contains $admin_pw) or ($shown | str contains $reader_pw)))
	rm --recursive $bin

	# PRONTO-2440: neither password reaches the exporter's environment (readable through /proc and ps -E). A psql and a sql_exporter
	# in a fresh directory of their own: the exporter records its environment's password variables and its DSN's presence.
	let bin = mktemp --directory
	let work = mktemp --directory
	"#!/bin/sh\ncat > /dev/null\n" | save $"($bin)/psql"
	"#!/bin/sh\nenv | grep -E '^(POSTGRES_PASSWORD|PGPASSWORD)=' > \"$0.pw\"\nprintf '%s' \"$SQLEXPORTER_TARGET_DSN\" > \"$0.dsn\"\n" | save $"($bin)/sql_exporter"
	chmod +x $"($bin)/psql" $"($bin)/sql_exporter"
	let module = $"($env.PWD | path join analytics analytics.nu)"
	cd $work
	mkdir .bayt observability
	"DATABASE_PG_PORT:-33001\n" | save .bayt/process-compose.yaml
	let ran = with-env {PATH: ([$bin] | append $env.PATH | flatten), POSTGRES_PASSWORD: $admin_pw, PGPASSWORD: $admin_pw} {
		do { ^$nu.current-exe --no-config-file -c $"use ($module); analytics exporter shop" } | complete
	}
	check "the exporter ran" ($ran.exit_code == 0 and ($bin | path join "sql_exporter.dsn" | path exists))
	check "neither password variable reaches the exporter" (open --raw $"($bin)/sql_exporter.pw" | is-empty)
	check "the exporter still gets its DSN" ((open --raw $"($bin)/sql_exporter.dsn") | str starts-with "postgres://analytics_reader:")
	cd -
	rm --recursive $bin $work
}
