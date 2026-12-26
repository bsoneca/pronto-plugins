source ../../release_test.nu
source ../helpers/flow.nu

# Upstream's #ReleaseSpec is closed, and 1.19's has neither `database.applied` nor `realms`: release data for a runtime below 1.20 must not carry them.
# The older runtime: PRONTO_RUNTIME_1_19 (ci installs it), else mise's.
def test_release_data_renders_on_the_older_runtimes_schema [] {
	print "test an app on module v1.19.9 and runtime 1.19.8 renders (the release data carries no field its closed schema lacks)..."
	let old = if ($env.PRONTO_RUNTIME_1_19? | is-not-empty) { $env.PRONTO_RUNTIME_1_19 } else { ^mise where "github:bonisoft3/pronto@1.19.8" | str trim }
	assert ($old | path join k8s release.nu | path exists) $"no pronto runtime 1.19.8 at ($old): set PRONTO_RUNTIME_1_19 or install github:bonisoft3/pronto@1.19.8"
	let w = (sandbox)
	let mod = ($w.app | path join cue.mod module.cue)
	open $mod | str replace -r 'pronto@v1": v: "[^"]+"' 'pronto@v1": v: "v1.19.9"' | save -f $mod
	let pushed = (["database" "crud" "electric" "auth" "caddy" "migrate"] | each {|s| [$s {tag: (if $s == "database" { "17" } else { "release" }), digest: ("sha256:" + ("a" | fill -c "a" -w 64))}] } | into record)
	let r = (in-world $w --runtime $old -c (script $w $"(inputs $w) let data = \(render release-data $app_info.dir $compose $facts ($pushed | to nuon) ''\); if \(\($data.App | get -o realms\) != null or \($data.App.database | get -o applied\) != null\) { error make {msg: 'the 1.19 data carries applied or realms'} }; render objects $app_info.cue_path $data '' | length"))
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	rm -rf $w.dir
}

# Release data on the 1.28 runtime is a new shape: the providers are the deployment's, `auth-provider-environment` answers `providers` and `broker` beside the settings (neither is release data),
# the clients are registered at the deployment's broker, and the data names the deployment the auth service reads its providers from (`auth.deployment`).
def test_release_data_on_the_deployments_runtime [] {
	print "test release data on runtime 1.28 names the deployment, registers the clients at its broker, and renders on module v1.28.3..."
	let rt = (runtime-dir-1-28)
	let w = (sandbox-1-28 --auth-env {SECURITY_NOTIFY_URL: "https://notify.example.com/hook", SECURITY_NOTIFY_SECRET: "notify-secret-value"})
	let pushed = (["database" "crud" "electric" "auth" "caddy" "migrate"] | each {|s| [$s {tag: (if $s == "database" { "17" } else { "release" }), digest: ("sha256:" + ("a" | fill -c "a" -w 64))}] } | into record)
	let r = (in-world $w --runtime $rt -c (script $w $"(inputs $w) let data = \(render release-data $app_info.dir $compose $facts ($pushed | to nuon) 'https://aprende.example.test'\); {data: $data, objects: \(render objects $app_info.cue_path $data ''\), secrets: \(render oidc-secrets $compose $app_info.dir\)} | to json --raw"))
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	let out = ($r.stdout | from json)
	let auth = $out.data.App.auth
	assert equal $auth.deployment {name: "k8s", config: "{\"deployments\":{}}"} "the data names the deployment and the configuration the image holds"
	assert ("providers" not-in ($auth | columns)) "providers are not release data"
	assert ("broker" not-in ($auth | columns)) "the broker is not release data"
	assert ("secretValues" not-in ($auth | columns)) "no secret value is release data"
	# (register.ts shapes the settings by the broker before it registers, which the fake does too; its answer is those settings, the client still "origin")
	assert equal $auth.oidc {OIDC_GOOGLE_CLIENT_ID: "origin", OIDC_GOOGLE_ISSUER: "https://id.example.com", OIDC_GOOGLE_SCOPE: "openid profile email", OIDC_GOOGLE_AUTHORIZE_PARAMS: "provider=google"} "the settings are the compose project's as the broker shapes them, the secret apart"
	assert equal $auth.oidcSecrets ["OIDC_GOOGLE_CLIENT_SECRET"]
	assert equal $auth.env {SECURITY_NOTIFY_URL: "https://notify.example.com/hook"} "the notify URL is a plain setting"
	assert equal $auth.secrets ["SECURITY_NOTIFY_SECRET"] "its secret is a Secret key"
	assert equal ($out.secrets | get OIDC_GOOGLE_CLIENT_SECRET) "client-secret-value" "the Secret the release writes holds the client secret"
	assert equal ($out.secrets | get SECURITY_NOTIFY_SECRET) "notify-secret-value" "the Secret the release writes holds the notify secret"
	assert (not ($out.data | to json --raw | str contains "notify-secret-value")) "the notify secret is not in the data"
	assert (not ($out.data | to json --raw | str contains "client-secret-value")) "the client secret is not in the data"
	assert ((open --raw ($w.dir | path join deno.log)) | str contains "--broker https://id.example.com") "the clients are registered at the deployment's broker"
	let vars = ($out.objects | where kind == "Deployment" and metadata.name == "aprende-auth" | first | get spec.template.spec.containers | first | get env | each {|e| [$e.name ($e.value? | default "")] } | into record)
	assert equal $vars.PRONTO_DEPLOYMENT "k8s"
	assert equal $vars.PRONTO_CONFIG "{\"deployments\":{}}"
	assert equal $vars.SECURITY_NOTIFY_URL "https://notify.example.com/hook"
	rm -rf $w.dir
}

# The shape the runtimes before 1.28 take, still: `auth-provider-environment` takes the providers, and the release data has no deployment (the closed schema of 1.21 refuses one).
def test_release_data_on_the_providers_runtime_has_no_deployment [] {
	print "test release data on runtime 1.21 is the providers shape: no auth.deployment, whatever config.json holds..."
	let w = (sandbox)
	deployments-config | to json | save -f ($w.app | path join config.json)
	let r = (in-world $w -c (script $w $"(inputs $w) let data = \(render release-data $app_info.dir $compose $facts (pushed-json) 'https://aprende.example.test'\); $data.App.auth | to json --raw"))
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	let auth = ($r.stdout | from json)
	assert ("deployment" not-in ($auth | columns)) "no deployment"
	assert ("providers" not-in ($auth | columns)) "no providers"
	assert (not ((open --raw ($w.dir | path join deno.log)) | str contains "--broker")) "no broker"
	rm -rf $w.dir
}

# The restating seed is found where the app's layout puts the migrations: services/database/migrations, or .pronto/database/migrations from pronto 1.34.
def test_release_data_restates_on_either_layout [] {
	print "test release data restates when 901_seed_restate.sql is in the migrations folder of either layout..."
	let probe = {|w| let r = (in-world $w -c (script $w $"(inputs $w) render release-data $app_info.dir $compose $facts (pushed-json) '' | get App | get -o restate | to json --raw")); assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"; $r.stdout | str trim }
	let w = (sandbox)
	rm -f ($w.app | path join services database migrations 901_seed_restate.sql)
	assert equal (do $probe $w) "null" "no seed, no restate"
	mkdir ($w.app | path join services database migrations)
	"-- restate\n" | save -f ($w.app | path join services database migrations 901_seed_restate.sql)
	assert equal (do $probe $w) "true" "old layout restates"
	rm -rf $w.dir
	let n = (sandbox)
	rm -f ($n.app | path join services database migrations 901_seed_restate.sql)
	mkdir ($n.app | path join .pronto database migrations)
	"-- restate\n" | save -f ($n.app | path join .pronto database migrations 901_seed_restate.sql)
	{written: [".pronto/database/migrations/901_seed_restate.sql"]} | to json | save -f ($n.app | path join .pronto manifest.json)
	assert equal (do $probe $n) "true" "new layout restates"
	rm -rf $n.dir
}

# The 1.31 runtime and module (module v1.31.2 names the 1.31.1 tool; k8s/ is v1.29.0's from 1.29.0 to 1.31.2): PRONTO_RUNTIME_1_31 (ci installs it), else mise's.
def runtime-dir-1-31 []: nothing -> string {
	let d = if ($env.PRONTO_RUNTIME_1_31? | is-not-empty) { $env.PRONTO_RUNTIME_1_31 } else { ^mise where "github:bonisoft3/pronto@1.31.1" | str trim }
	assert ($d | path join k8s release.nu | path exists) $"no pronto runtime 1.31.1 at ($d): set PRONTO_RUNTIME_1_31 or install github:bonisoft3/pronto@1.31.1"
	$d
}

# The 1.32 runtime and module (module v1.32.1 names the 1.32.0 tool; module v1.32.0 names 1.31.1, whose k8s/ is the old one): PRONTO_RUNTIME_1_32 (ci installs it), else mise's.
def runtime-dir-1-32 []: nothing -> string {
	let d = if ($env.PRONTO_RUNTIME_1_32? | is-not-empty) { $env.PRONTO_RUNTIME_1_32 } else { ^mise where "github:bonisoft3/pronto@1.32.0" | str trim }
	assert ($d | path join k8s release.nu | path exists) $"no pronto runtime 1.32.0 at ($d): set PRONTO_RUNTIME_1_32 or install github:bonisoft3/pronto@1.32.0"
	$d
}

# The 1.34 runtime and module (module v1.34.1 names the 1.34.0 tool; module v1.34.0 names 1.33.0, never pinned): PRONTO_RUNTIME_1_34 (ci installs it), else mise's.
def runtime-dir-1-34 []: nothing -> string {
	let d = if ($env.PRONTO_RUNTIME_1_34? | is-not-empty) { $env.PRONTO_RUNTIME_1_34 } else { ^mise where "github:bonisoft3/pronto@1.34.0" | str trim }
	assert ($d | path join k8s release.nu | path exists) $"no pronto runtime 1.34.0 at ($d): set PRONTO_RUNTIME_1_34 or install github:bonisoft3/pronto@1.34.0"
	$d
}

# The 1.36 runtime and module (module v1.36.1 names the 1.36.0 tool; module v1.36.0 names 1.35.0, never pinned): PRONTO_RUNTIME_1_36 (ci installs it), else mise's.
def runtime-dir-1-36 []: nothing -> string {
	let d = if ($env.PRONTO_RUNTIME_1_36? | is-not-empty) { $env.PRONTO_RUNTIME_1_36 } else { ^mise where "github:bonisoft3/pronto@1.36.0" | str trim }
	assert ($d | path join k8s release.nu | path exists) $"no pronto runtime 1.36.0 at ($d): set PRONTO_RUNTIME_1_36 or install github:bonisoft3/pronto@1.36.0"
	$d
}

# The 1.37 runtime and module (module v1.37.1 names the 1.37.0 tool; module v1.37.0 names 1.36.0, never pinned): PRONTO_RUNTIME_1_37 (ci installs it), else mise's.
def runtime-dir-1-37 []: nothing -> string {
	let d = if ($env.PRONTO_RUNTIME_1_37? | is-not-empty) { $env.PRONTO_RUNTIME_1_37 } else { ^mise where "github:bonisoft3/pronto@1.37.0" | str trim }
	assert ($d | path join k8s release.nu | path exists) $"no pronto runtime 1.37.0 at ($d): set PRONTO_RUNTIME_1_37 or install github:bonisoft3/pronto@1.37.0"
	$d
}

# From 1.29 the release data names the deployment (`App.name`), the App's namespace is its name, and the engine releases a preview into `<app>-rc` by moving upstream's objects there,
# every name kept (the rc's Secrets): a preview's objects are production's, in the other namespace. Runtimes before 1.29 send no name.
def test_the_named_release_data_and_a_preview_in_its_own_namespace [] {
	print "test on runtimes 1.31, 1.32, 1.34, 1.36 and 1.37 the data names the release and a preview's objects are production's in <app>-rc, and 1.28's data names none..."
	for shape in [{rt: (runtime-dir-1-31), module: "v1.31.2"} {rt: (runtime-dir-1-32), module: "v1.32.1"} {rt: (runtime-dir-1-34), module: "v1.34.1"} {rt: (runtime-dir-1-36), module: "v1.36.1"} {rt: (runtime-dir-1-37), module: "v1.37.1"}] {
		let w = (sandbox-1-28)
		# the sandbox is removed whether the checks pass or an assert fails
		try { named-release-checks $w $shape.rt $shape.module } catch {|e| rm -rf $w.dir; error make {msg: $e.msg} }
		rm -rf $w.dir
	}
	# the 1.28 runtime's data names no release (nothing upstream's closed schema of that time lacks)
	let old = (sandbox-1-28)
	try {
		let r = (in-world $old --runtime (runtime-dir-1-28) -c (script $old $"(inputs $old) render release-data $app_info.dir $compose $facts (pushed-json) 'https://aprende.example.test' --name $node.name | get App | columns | to json --raw"))
		assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
		assert ("name" not-in ($r.stdout | from json)) "no App.name before 1.29"
	} catch {|e| rm -rf $old.dir; error make {msg: $e.msg} }
	rm -rf $old.dir
}

def named-release-checks [w: record, rt: string, module: string] {
	let mod = ($w.app | path join cue.mod module.cue)
	open $mod | str replace -r 'pronto@v1": v: "[^"]+"' $'pronto@v1": v: "($module)"' | save -f $mod
	let render = {|preview: string|
		let r = (in-world $w --runtime $rt -c (script $w $"(inputs $w --preview $preview) let data = \(render release-data $app_info.dir $compose $facts (pushed-json) 'https://aprende.example.test' --name $node.name\); {name: $data.App.name, objects: \(render objects $app_info.cue_path $data $node.preview\)} | to json --raw"))
		assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
		$r.stdout | from json
	}
	let prod = (do $render "")
	let rc = (do $render "rc")
	assert equal $prod.name "aprende" "the data names the release"
	assert equal $rc.name "aprende" "a preview's data names the app, not its namespace"
	assert equal ($prod.objects | where kind != Namespace | get metadata.namespace | uniq) ["aprende"]
	assert equal ($rc.objects | where kind != Namespace | get metadata.namespace | uniq) ["aprende-rc"] "the preview's objects are in its namespace"
	assert equal ($rc.objects | where kind == Namespace | get metadata.name) ["aprende-rc"] "and its Namespace is that"
	assert equal ($rc.objects | where kind not-in [Namespace ResourceQuota LimitRange] | each {|o| $"($o.kind)/($o.metadata.name)" }) ($prod.objects | where kind != Namespace | each {|o| $"($o.kind)/($o.metadata.name)" }) "no object is renamed"
	assert equal ($rc.objects | where kind in [ResourceQuota LimitRange] | each {|o| $"($o.kind)/($o.metadata.name)" } | sort) ["LimitRange/aprende-preview-limits" "ResourceQuota/aprende-preview-quota"] "a preview adds its quota and limits (PRONTO-3725)"
	assert equal ($prod.objects | where kind in [ResourceQuota LimitRange] | length) 0 "production has no preview quota or limits"
}

# The deployment a release runs as is the one PRONTO_DEPLOYMENT names, or the only one config.json has on k8s; none, two, or one on another target is refused, saying which.
def test_the_deployment_the_release_runs_as [] {
	print "test the deployment is PRONTO_DEPLOYMENT's, else the only one on k8s, and is refused where it is none, ambiguous or on another target..."
	let rt = (runtime-dir-1-28)
	let deployment = {|w: record, name: string|
		# a variable the caller's shell exports must not decide a case that names none
		hide-env -i PRONTO_DEPLOYMENT
		let named = if ($name | is-empty) { {} } else { {PRONTO_DEPLOYMENT: $name} }
		with-env $named { in-world $w --runtime $rt -c (script $w "runtime deployment . | to json --raw") }
	}
	let w = (sandbox-1-28)
	let one = (do $deployment $w "")
	assert equal $one.exit_code 0 $one.stderr
	assert equal ($one.stdout | from json | get name) "k8s" "the only deployment on k8s"
	let named = (do $deployment $w "k8s")
	assert equal ($named.stdout | from json | get name) "k8s"
	let other = (do $deployment $w "dev")
	assert ($other.exit_code != 0)
	assert (has $other.stderr "PRONTO_DEPLOYMENT names dev, which runs on compose, not k8s") $other.stderr
	let unknown = (do $deployment $w "nope")
	assert (has $unknown.stderr "PRONTO_DEPLOYMENT names nope, which config.json does not") $unknown.stderr
	let two = (sandbox-1-28 --config {deployments: {a: {tier: "production", target: "k8s", identity: {providers: []}}, b: {tier: "production", target: "k8s", identity: {providers: []}}}})
	let ambiguous = (do $deployment $two "")
	assert ($ambiguous.exit_code != 0)
	assert (has $ambiguous.stderr "config.json has 2 deployments on k8s: name one of a, b") $ambiguous.stderr
	let named_two = (do $deployment $two "b")
	assert equal ($named_two.stdout | from json | get name) "b"
	# a dev-tier deployment is never inferred, only named
	let dev_only = (sandbox-1-28 --config {deployments: {only: {tier: "dev", target: "k8s", identity: {providers: []}}}})
	let inferred = (do $deployment $dev_only "")
	assert ($inferred.exit_code != 0)
	assert (has $inferred.stderr "the only deployment on k8s, only, is dev-tier: name it to release it") $inferred.stderr
	let named_dev = (do $deployment $dev_only "only")
	assert equal $named_dev.exit_code 0 $named_dev.stderr
	rm -rf $w.dir $two.dir $dev_only.dir
}

def test_the_lake_passwords_never_reach_the_migrate_job [] {
	print "test compose's development lake passwords are not in the migrate Job's environment..."
	let w = (sandbox)
	let menv = {DATABASE_URL: "postgres://x", REQUIRED_TABLES: "a,b", LAKE_PASSWORD: "dev-lake", LAKE_READER_PASSWORD: "dev-reader"}
	let r = (in-world $w -c (script $w $"(inputs $w) let compose = \($compose | upsert services.migrate.environment ($menv | to nuon)\); render release-data $app_info.dir $compose $facts (pushed-json) '' | to json --raw"))
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	let data = ($r.stdout | from json)
	assert equal $data.App.migrate.env {REQUIRED_TABLES: "a,b"}
	assert (not ($r.stdout | str contains "dev-lake")) "the lake password is in the data"
	assert (not ($r.stdout | str contains "dev-reader")) "the reader password is in the data"
	rm -rf $w.dir
}

# From 1.36 upstream's runtime-services leaves out the services the app's facts name as `hostOnlyServices` and those compose scales to 0; the engine hands it the facts, so its release runs and builds the same
# services. Before 1.36 the facts are not a parameter and the engine's call is the old one (a service of the older runtime that scales to 0 is not upstream's to know).
def test_services_upstream_leaves_out_are_not_released [] {
	print "test a host-only service (cluster.json) and a service with scale 0 are neither run nor built on 1.36, and a pin before it is called as before..."
	let w = (sandbox-1-28)
	let names = {|rt: string, facts: record, extra: record|
		hide-env -i PRONTO_DEPLOYMENT
		in-world $w --runtime $rt -c (script $w $"(inputs $w) let compose = \($compose | upsert services ($extra | to nuon)\); let f = ($facts | to nuon); {run: \(runtime runtime-services $compose $f | columns | sort\), build: \(render build-services $compose false [] $f | where {|s| $s in [ticker clock]} | sort\)} | to json --raw")
	}
	let both = {ticker: {environment: {SERVICE_JWT: "x", TICK: "1"}}, clock: {environment: {}}}
	let rt = (runtime-dir-1-36)
	let all = (do $names $rt {} $both)
	assert equal $all.exit_code 0 $"($all.stdout)\n($all.stderr)"
	assert equal ($all.stdout | from json) {run: [clock ticker], build: [clock ticker]}
	let host = (do $names $rt {hostOnlyServices: [clock]} $both)
	assert equal $host.exit_code 0 $"($host.stdout)\n($host.stderr)"
	assert equal ($host.stdout | from json) {run: [ticker], build: [ticker]} "the host-only service reached the release"
	let off = (do $names $rt {} ($both | upsert ticker.scale 0))
	assert equal $off.exit_code 0 $"($off.stdout)\n($off.stderr)"
	assert equal ($off.stdout | from json) {run: [clock], build: [clock]} "the service scaled to 0 reached the release"
	# a runtime before 1.36 is called with the compose alone, the facts ignored
	let old = (do $names (runtime-dir-1-34) {hostOnlyServices: [clock]} $both)
	assert equal $old.exit_code 0 $"($old.stdout)\n($old.stderr)"
	assert equal ($old.stdout | from json) {run: [clock ticker], build: [clock ticker]}
	rm -rf $w.dir
}

def test_the_migrate_job_runs_as_the_released_deployment [] {
	print "test a migrate service that names PRONTO_DEPLOYMENT (dev, in compose) gets the released deployment, never dev, and one that names none is unchanged..."
	let rt = (runtime-dir-1-28)
	let data = {|w: record, menv: record|
		hide-env -i PRONTO_DEPLOYMENT
		in-world $w --runtime $rt -c (script $w $"(inputs $w) let compose = \($compose | upsert services.migrate.environment ($menv | to nuon)\); render release-data $app_info.dir $compose $facts (pushed-json) '' | to json --raw")
	}
	let w = (sandbox-1-28 --config {deployments: {live: {tier: "production", target: "k8s", identity: {providers: []}}}})
	let with_key = (do $data $w {REQUIRED_TABLES: "a", PRONTO_DEPLOYMENT: "dev"})
	assert equal $with_key.exit_code 0 $"($with_key.stdout)\n($with_key.stderr)"
	assert equal ($with_key.stdout | from json | get App.migrate.env) {REQUIRED_TABLES: "a", PRONTO_DEPLOYMENT: "live"} "the released deployment stands in for dev"
	let without = (do $data $w {REQUIRED_TABLES: "a"})
	assert equal $without.exit_code 0 $"($without.stdout)\n($without.stderr)"
	assert equal ($without.stdout | from json | get App.migrate.env) {REQUIRED_TABLES: "a"} "no key, no change"
	# where no deployment can be determined the substitution itself stops (the auth service's lookup would too, before it: so the helper is asked alone), and dev is never the answer
	let two = (sandbox-1-28 --config {deployments: {a: {tier: "production", target: "k8s", identity: {providers: []}}, b: {tier: "production", target: "k8s", identity: {providers: []}}}})
	let alone = {|w: record, rt: string|
		hide-env -i PRONTO_DEPLOYMENT
		in-world $w --runtime $rt -c (script $w $"(inputs $w) let compose = \($compose | upsert services.migrate.environment {PRONTO_DEPLOYMENT: 'dev'}\); render migrate-environment $app_info.dir $compose | to json --raw")
	}
	let refused = (do $alone $two $rt)
	assert ($refused.exit_code != 0)
	assert (has $refused.stderr "config.json has 2 deployments on k8s: name one of a, b") $refused.stderr
	assert (not ($refused.stdout | str contains "dev")) "dev reached the output"
	# a runtime before 1.28 has no deployment to release as: a migrate service that names one is refused
	let w21 = (sandbox)
	let old = (do $alone $w21 (runtime-dir))
	assert ($old.exit_code != 0)
	assert (has $old.stderr "pin pronto 1.28 or later") $old.stderr
	assert (not ($old.stdout | str contains "dev")) "dev reached the output"
	rm -rf $w.dir $two.dir $w21.dir
}

def test_a_database_image_without_pg_major_is_an_explicit_error [] {
	print "test a database image whose config has no PG_MAJOR fails with a message saying so..."
	let w = (sandbox)
	"" | save -f ($w.dir | path join crane_nopg)
	let digest = ("sha256:" + ("a" | fill -c "a" -w 64))
	let r = (in-world $w -c $"use ($engine_dir | path join render.nu); render database-tag '127.0.0.1:1' aprende-database ($digest)")
	assert ($r.exit_code != 0)
	assert (has $r.stderr "has no PG_MAJOR in its environment") $r.stderr
	rm -rf $w.dir
}

def test_database_base [] {
	print "test the primary runs the database's base image only where the stage copies files onto a pinned base..."
	let base = $"bonitao/mecha-database:0.22.0@sha256:('a' | fill --character a --width 64)"
	let dir = (mktemp -d -t node-dbbase.XXXXXX | str trim)
	let stage = "FROM libraries_mecha-database-image AS database
ARG BAYT_DIR
WORKDIR /monorepo/${BAYT_DIR}
COPY services/database/migrations/000_extensions.sql services/database/migrations/680_flags.sql \\
  services/database/migrations/685_army.sql /docker-entrypoint-initdb.d/
COPY --from=libraries_mecha-database-image /usr/share/mecha/initdb/899_role_passwords.sh /docker-entrypoint-initdb.d/899_role_passwords.sh
ENTRYPOINT [\"docker-entrypoint.sh\",\"postgres\",\"-c\",\"wal_level=logical\"]
HEALTHCHECK --interval=1s CMD [\"pg_isready\"]
"
	let tail = "\nFROM busybox:musl AS database_ctxs\nRUN touch /x\n"
	let compose = {|ctx| {services: {database: {build: {context: $dir, dockerfile: "Dockerfile.database", target: "database", additional_contexts: {libraries_mecha-database-image: $ctx}}}}} | to yaml }
	let with = {|text, ctx| $"($text)($tail)" | save -f ($dir | path join Dockerfile.database); do $compose $ctx | render database-base }
	# A stage that only copies files onto the base: the base is the primary's, whatever it copies.
	assert equal (do $with $stage $"docker-image://($base)") {ref: $base, name: "libraries_mecha-database-image"}
	# Anything that could add an extension the full image has and the base lacks keeps the primary on the full image.
	assert ((do $with $"($stage)RUN apt-get install -y postgresql-16-pgvector\n" $"docker-image://($base)") | is-empty) "a RUN"
	# The one RUN mecha 0.78's stage has makes an empty folder for its own data directory, which the primary does not use: read as nothing, whole line for whole line.
	let datadir = "RUN install -d -o 999 -g 999 -m 0700 /postgresql-data"
	assert equal (do $with $"($stage)($datadir)\nUSER 999:999\n" $"docker-image://($base)") {ref: $base, name: "libraries_mecha-database-image"} "mecha 0.78's data directory"
	for other in [
		{why: "another folder", run: "RUN install -d -o 999 -g 999 -m 0700 /usr/lib/postgresql/18/lib"}
		{why: "a second folder", run: $"($datadir) /usr/lib/postgresql/18/lib"}
		{why: "another owner", run: "RUN install -d -o 0 -g 0 -m 0700 /postgresql-data"}
		{why: "another mode", run: "RUN install -d -o 999 -g 999 -m 0777 /postgresql-data"}
		{why: "a second command", run: $"($datadir) && apt-get install -y postgresql-18-pgvector"}
		{why: "a second command on a continuation line", run: $"($datadir) \\\n  && apt-get install -y postgresql-18-pgvector"}
		{why: "a mount", run: ($datadir | str replace "RUN " "RUN --mount=type=bind,from=database_ctxs,target=/x ")}
		{why: "a second RUN after it", run: $"($datadir)\nRUN apt-get install -y postgresql-18-pgvector"}
	] { assert equal (do $with $"($stage)($other.run)\n" $"docker-image://($base)") null $"a RUN with ($other.why) keeps the full image" }
	assert ((do $with $"($stage)ADD https://example.com/ext.so /usr/lib/\n" $"docker-image://($base)") | is-empty) "an ADD"
	assert ((do $with $"($stage)COPY --from=database_ctxs /x /x\n" $"docker-image://($base)") | is-empty) "a copy from another stage"
	assert ((do $with $stage "docker-image://bonitao/mecha-database:0.22.0") | is-empty) "a base not pinned by digest"
	assert ((do $with $"($stage)COPY ext/vector.so /usr/lib/postgresql/17/lib/\n" $"docker-image://($base)") | is-empty) "a file into postgres's own folders"
	assert ((do $with $"($stage)ENV LD_LIBRARY_PATH=/opt/lib\n" $"docker-image://($base)") | is-empty) "an ENV"
	# A relative COPY lands in the stage's WORKDIR (PRONTO-2278): into postgres's own folders it keeps the full image, into initdb.d or the root it does not.
	let head = "FROM libraries_mecha-database-image AS database\n"
	let ok = {name: "libraries_mecha-database-image", ref: $base}
	let bayt = $head + "ARG BAYT_DIR\nWORKDIR /monorepo\nWORKDIR ./${BAYT_DIR}\nCOPY raw-migrations/a.sql /docker-entrypoint-initdb.d/\nCOPY --parents raw-migrations/a.sql .pronto/database/migrations/b.sql ./\nCOPY .bayt/Taskfile.yml .bayt/bayt.database.json ./.bayt/\n"
	let generated = {|text, arg|
		$text | save -f ($dir | path join Dockerfile.database)
		do $compose $"docker-image://($base)" | from yaml | insert services.database.build.args {BAYT_DIR: $arg} | to yaml | render database-base
	}
	assert equal (do $generated $bayt "") $ok "Bayt's migration and task copies stay in /monorepo"
	assert equal (do $with $bayt $"docker-image://($base)") null "no explicit BAYT_DIR"
	assert equal (do $generated $bayt "../usr/lib") null "a build argument can move the workspace"
	assert equal (do $generated ($bayt | str replace '/monorepo' '/usr/lib') "") null "the workspace root matters"
	assert equal (do $generated ($bayt | str replace 'b.sql ./' 'b.sql ../') "") null "a copy outside the workspace"
	assert equal (do $generated ($bayt + "WORKDIR /usr/lib\nCOPY --parents raw-migrations/a.sql ./\n") "") null "a later WORKDIR ends the exception"
	assert equal (do $generated ($bayt + "COPY --parents x.so ./\n") "") null "only migration sources"
	# Where an app keeps its SQL is its own: every stage below is the shape an app's Bayt Dockerfile has, with the sources it copies.
	let sql_of = {|sources: list<string>|
		$head + "ARG BAYT_DIR\nWORKDIR /monorepo\nWORKDIR ./${BAYT_DIR}\nCOPY --parents " + ($sources | str join " ") + " ./\n"
	}
	let apps = [
		{app: "migrations folder", sources: [".pronto/database/migrations/000_extensions.sql" "raw-migrations/a_1.sql"]}
		{app: "a spec folder beside the migrations", sources: [".pronto/database/migrations/005_create_tables.sql" "spec/690_flag_change.sql" "spec/700_family.sql"]}
		{app: "services/database/migrations", sources: ["services/database/migrations/000_extensions.sql" "services/database/migrations/900_seed.sql"]}
		{app: "services/database/sql", sources: ["services/database/sql/011_clear_writes.sql" "services/database/sql/038_recover_turn.sql"]}
		{app: "a dot folder", sources: [".config/sql/1.sql"]}
	]
	for a in $apps { assert equal (do $generated (do $sql_of $a.sources) "") $ok $"the SQL of ($a.app) stays in /monorepo" }
	# One source that is not a plain relative .sql path keeps the full image, wherever the others are.
	let refused = [
		{why: "a .sql and a .so", sources: ["spec/700_family.sql" "spec/vector.so"]}
		{why: "a glob reaching past .sql", sources: ["spec/*"]}
		{why: "a glob inside .sql", sources: ["spec/7*.sql"]}
		{why: "a character class", sources: ["spec/70[0-9]_family.sql"]}
		{why: "a source above the workspace", sources: ["../spec/700_family.sql"]}
		{why: "a climb in the middle", sources: ["spec/../../lib/700_family.sql"]}
		{why: "an absolute source", sources: ["/usr/share/postgresql/17/extension/vector--0.8.sql"]}
		{why: "a source with no .sql", sources: ["spec/700_family"]}
		{why: "a .sql directory name only", sources: ["spec/700.sql/x.so"]}
		{why: "a variable", sources: ["spec/$X.sql"]}
	]
	for r in $refused { assert equal (do $generated (do $sql_of $r.sources) "") null $"($r.why) keeps the full image" }
	assert equal (do $generated ($bayt + "COPY x.so ./\n") "") null "an unrelated relative copy"
	assert ((do $with $"($head)WORKDIR /usr/lib/postgresql/17/lib\nCOPY vector.so .\n" $"docker-image://($base)") | is-empty) "a relative COPY after a WORKDIR into postgres's lib"
	assert ((do $with $"($head)WORKDIR /usr/share/postgresql/17/extension\nCOPY vector.control ./\n" $"docker-image://($base)") | is-empty) "a relative COPY with a trailing ./ after a WORKDIR into postgres's share"
	assert ((do $with $"($head)WORKDIR /monorepo\nCOPY x.sql .\n" $"docker-image://($base)") | is-empty) "a relative COPY after any other WORKDIR is not known to be harmless"
	assert ((do $with $"($head)COPY x.so ../usr/lib/\n" $"docker-image://($base)") | is-empty) "a destination that climbs"
	assert ((do $with $"($head)ARG D=/usr/lib/postgresql/17/lib\nCOPY x.so $D/\n" $"docker-image://($base)") | is-empty) "an ARG-expanded destination"
	assert ((do $with $"($head)ARG D=/usr/lib/postgresql/17/lib\nCOPY x.so ${D}/\n" $"docker-image://($base)") | is-empty) "a braced ARG-expanded destination"
	assert ((do $with $"($head)COPY x.so \"/usr/lib/postgresql/17/lib/\"\n" $"docker-image://($base)") | is-empty) "a quoted destination"
	assert ((do $with $"($head)COPY [\"x.so\",\"/usr/lib/postgresql/17/lib/\"]\n" $"docker-image://($base)") | is-empty) "the JSON form"
	assert ((do $with $"($head)COPY x.so /docker-entrypoint-initdb.d/../usr/lib/postgresql/17/lib/\n" $"docker-image://($base)") | is-empty) "an absolute destination that climbs out of initdb.d"
	assert ((do $with $"($head)WORKDIR /docker-entrypoint-initdb.d\nCOPY x.so ../../usr/lib/postgresql/17/lib/\n" $"docker-image://($base)") | is-empty) "a relative destination that climbs out of initdb.d"
	assert equal (do $with $"($head)COPY x.sql .\n" $"docker-image://($base)") $ok "a relative COPY with no WORKDIR lands in the root"
	assert equal (do $with $"($head)COPY x.sql /docker-entrypoint-initdb.d/\n" $"docker-image://($base)") $ok "a COPY into initdb.d"
	assert equal (do $with $"($head)WORKDIR /docker-entrypoint-initdb.d\nCOPY x.sql .\n" $"docker-image://($base)") $ok "a relative COPY after WORKDIR initdb.d"
	assert equal (do $with $"($head)WORKDIR /docker-entrypoint-initdb.d/\nCOPY x.sql ./\n" $"docker-image://($base)") $ok "the same with trailing slashes"
	assert ((do $with $"($head)WORKDIR /docker-entrypoint-initdb.d\nWORKDIR /usr/lib/postgresql/17/lib\nCOPY x.so .\n" $"docker-image://($base)") | is-empty) "the last WORKDIR counts"
	rm -rf $dir
}

def test_the_clusters_spec_does_not_move_with_the_databases_files [] {
	print "test the Cluster's rendered spec is the same for any release of the database's files, and still moves with a real database change..."
	let w = (sandbox)
	let pushed = {|db: string, base: any| (["database" "crud" "electric" "auth" "caddy" "migrate"] | each {|s| [$s {tag: (if $s == "database" { "17" } else { "release" }), digest: ("sha256:" + ($db | fill -c $db -w 64))}] } | into record) | if ($base | is-empty) { $in } else { $in | insert "database-base" {tag: "17", digest: ("sha256:" + ($base | fill -c $base -w 64))} } }
	let render = {|p| let r = (in-world $w -c (script $w $"(inputs $w) render objects $app_info.cue_path \(render release-data $app_info.dir $compose $facts ($p | to nuon) ''\) '' | to json --raw")); assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"; $r.stdout | from json }
	let cluster = {|objs| $objs | where kind == Cluster | first }
	let job = {|objs| $objs | where kind == Job and metadata.name == "aprende-initdb" | first | get spec.template.spec.containers.0.image }
	let one = (do $render (do $pushed "a" "c"))
	let two = (do $render (do $pushed "b" "c"))
	# two releases of the app, whose database files differ: the full image's digest moves, the Cluster does not
	assert equal (do $cluster $one) (do $cluster $two) "the Cluster's spec differs between two releases of the database's files"
	assert ((do $cluster $one | get spec.imageName) | str contains $"aprende-database-base:17@sha256:('c' | fill -c c -w 64)") (do $cluster $one | get spec.imageName)
	assert ((do $job $one) != (do $job $two)) "the schema Job must run the full image of its own release"
	# a moved base is a real database change: the Cluster moves
	let moved = (do $render (do $pushed "a" "d"))
	assert ((do $cluster $moved | get spec.imageName) != (do $cluster $one | get spec.imageName)) "a moved base must change the Cluster"
	# no base (a stage that adds something): the Cluster runs the full image, as upstream renders it
	let full = (do $render (do $pushed "a" null))
	assert ((do $cluster $full | get spec.imageName) | str contains $"aprende-database:17@sha256:('a' | fill -c a -w 64)") (do $cluster $full | get spec.imageName)
	rm -rf $w.dir
}

# The check that a release which changes no database spec leaves the Cluster, and so its generation, alone: an app's own database stage (fixtures/database-stage is a Bayt
# stage as an app generates it, copying SQL from folders beside the migrations) goes through the engine's rule for the primary's image, then two releases whose SQL differs,
# and so whose full image's digest differs, are rendered. A Cluster that renders the same is a server-side apply that changes nothing, and the apiserver bumps no generation.
def test_a_release_that_changes_only_sql_leaves_the_cluster_unchanged [] {
	print "test an app's real database stage keeps the Cluster on the base, so two releases that change only its SQL render the same Cluster..."
	# Cabana's is mecha 0.63's stage; Coach's, on pronto 1.62.1, is mecha 0.78's, with its data directory's RUN and its USER.
	for stage in ["Dockerfile.cabana" "Dockerfile.coach-1.62"] {
		let w = (sandbox)
		let dir = (mktemp -d -t node-dbstage.XXXXXX | str trim)
		cp (release-input $"fixtures/database-stage/($stage)") ($dir | path join Dockerfile.database)
		let base = $"bonitao/mecha-database:0.63.0@sha256:('b' | fill --character b --width 64)"
		let compose = {services: {database: {build: {context: $dir, dockerfile: "Dockerfile.database", target: "database", args: {BAYT_DIR: ""}, additional_contexts: {libraries_mecha-database-image: $"docker-image://($base)"}}}}} | to yaml
		let found = ($compose | render database-base)
		# what the push step makes of the stage: the base's own digest where it is a base, nothing where it is not
		let pushed = {|db: string| (["database" "crud" "electric" "auth" "caddy" "migrate"] | each {|s| [$s {tag: (if $s == "database" { "17" } else { "release" }), digest: ("sha256:" + ($db | fill -c $db -w 64))}] } | into record) | if ($found | is-empty) { $in } else { $in | insert "database-base" {tag: "17", digest: ($found.ref | split row "@" | last)} } }
		let render = {|p| let r = (in-world $w -c (script $w $"(inputs $w) render objects $app_info.cue_path \(render release-data $app_info.dir $compose $facts ($p | to nuon) ''\) '' | to json --raw")); assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"; $r.stdout | from json }
		let cluster = {|objs| $objs | where kind == Cluster | first }
		let one = (do $render (do $pushed "a"))
		let two = (do $render (do $pushed "e"))
		assert equal (do $cluster $one) (do $cluster $two) $"($stage): the Cluster differs between two releases that change only the database's SQL: a release would roll its primary"
		assert ($found | is-not-empty) $"($stage) names its base"
		assert ((do $cluster $one | get spec.imageName) | str ends-with $"@sha256:('b' | fill -c b -w 64)") (do $cluster $one | get spec.imageName)
		rm -rf $w.dir $dir
	}
}

def test_the_initdb_job_replays_the_apps_raw_migrations [] {
	print "test the initdb Job replays the app's raw migrations (.pronto/check-inputs.json) on an already built database, after upstream's 005 to 008 and before its end, and an app with none gets upstream's script (PRONTO-2251)..."
	let w = (sandbox)
	let pushed = (["database" "crud" "electric" "auth" "caddy" "migrate"] | each {|s| [$s {tag: (if $s == "database" { "17" } else { "release" }), digest: ("sha256:" + ("a" | fill -c "a" -w 64))}] } | into record)
	let render = {|| let r = (in-world $w -c (script $w $"(inputs $w) render objects $app_info.cue_path \(render release-data $app_info.dir $compose $facts ($pushed | to nuon) ''\) '' | to json --raw")); assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"; $r.stdout | from json }
	let script_of = {|objs| $objs | where kind == Job and metadata.name == "aprende-initdb" | first | get spec.template.spec.containers.0.command.2 }
	let before = (do $script_of (do $render))
	assert (not ($before | str contains "a raw migration of the app")) "an app with no raw migrations is replayed none"
	mkdir ($w.app | path join .pronto)
	{rawMigrations: [{name: "680_flags.sql", src: "flags/flags.sql"}, {name: "780_turmas.sql", src: "sql/780_turmas.sql"}]} | to json | save -f ($w.app | path join .pronto check-inputs.json)
	let after = (do $script_of (do $render))
	let at = {|needle| $after | str index-of $needle }
	assert (($after | str contains "for f in 680_flags.sql 780_turmas.sql; do")) $after
	assert ((do $at "008_publication.sql") < (do $at "for f in 680_flags.sql 780_turmas.sql; do")) "the raw migrations replay after 005 to 008"
	assert ((do $at "for f in 680_flags.sql 780_turmas.sql; do") < (do $at "source /usr/local/bin/docker-entrypoint.sh")) "and before the fresh database's own build"
	assert ($after | str contains 'export PGOPTIONS="-c pgroll.no_inferred_migrations=TRUE"') "every tuned script exports pgroll's capture off"
	assert ($after | str contains "failed three times") "a raw migration whose replay fails is tried three times"
	# the script differs from the other only by that loop and what it needs
	# (upstream's own re-run loop now skips the raw migrations by name: release data's database.applied, mirrored from check-inputs.json, fills its `case` line)
	assert equal ($after | str replace -r '  for f in 680_flags.sql 780_turmas.sql; do\n(?:    [^\n]*\n)+  done\n' "" | str replace ' 680_flags.sql 780_turmas.sql ' '  ') $before "nothing else of upstream's script moves"
	rm -rf $w.dir
}

def test_a_raw_migration_the_app_names_after_migrate_replays_in_the_postmigrate_job [] {
	print "test a raw migration the app names in Node.replaysAfterMigrate replays in the postmigrate Job, after migrate and never in the initdb Job, the Job fails closed on a file the image lacks, and a name that is no declared raw migration is refused (PRONTO-740)..."
	let w = (sandbox)
	let pushed = (["database" "crud" "electric" "auth" "caddy" "migrate"] | each {|s| [$s {tag: (if $s == "database" { "17" } else { "release" }), digest: ("sha256:" + ("a" | fill -c "a" -w 64))}] } | into record)
	let render = {|| let r = (in-world $w -c (script $w $"(inputs $w) render objects $app_info.cue_path \(render release-data $app_info.dir $compose $facts ($pushed | to nuon) ''\) '' | to json --raw")); $r }
	let job_of = {|objs, name| $objs | where kind == Job and metadata.name == $name }
	mkdir ($w.app | path join .pronto)
	let inputs = ($w.app | path join .pronto check-inputs.json)
	let release_cue = ($w.app | path join release.cue)
	let original = (open --raw $release_cue)
	{rawMigrations: [{name: "680_flags.sql", src: "flags/flags.sql"}, {name: "721_actor_reconnect.sql", src: "sql/721_actor_reconnect.sql"}]} | to json | save -f $inputs
	# an app that names none: no postmigrate Job
	let none = (do $render)
	assert equal $none.exit_code 0 $"($none.stdout)\n($none.stderr)"
	assert equal (do $job_of ($none.stdout | from json) "aprende-postmigrate" | length) 0 "an app that names none has no postmigrate Job"
	# one named, in its release.cue
	$original + "\nNode: replaysAfterMigrate: [\"721_actor_reconnect.sql\"]\n" | save -f $release_cue
	let named = (do $render)
	assert equal $named.exit_code 0 $"($named.stdout)\n($named.stderr)"
	let objs = ($named.stdout | from json)
	let init = (do $job_of $objs "aprende-initdb" | first | get spec.template.spec.containers.0.command.2)
	# (the name stays in upstream's own `case` of applied names, which skips it there: database.applied lists every raw migration)
	assert ($init | str contains "for f in 680_flags.sql; do") $init
	let post = (do $job_of $objs "aprende-postmigrate")
	assert equal ($post | length) 1 "the postmigrate Job is rendered"
	let script = ($post | first | get spec.template.spec.containers.0.command.2 | str replace -a '$$' '$')
	assert ($script | str contains "for f in 721_actor_reconnect.sql; do") $script
	assert (not ($script | str contains "680_flags.sql")) "and holds only the named file"
	assert equal ($post | first | get spec.template.spec.containers.0.image) (do $job_of $objs "aprende-initdb" | first | get spec.template.spec.containers.0.image) "in the initdb Job's image"
	# the order (initdb, migrate, postmigrate, restate) is the schema's jobOrder, held by tests/manifests.cue; here the Job is there beside migrate
	assert ((($objs | where kind == Job | get metadata.name) | sort) == ["aprende-initdb" "aprende-migrate" "aprende-postmigrate"]) "the migrate Job is rendered beside it"
	# run as bash runs it, over a fake psql: a file the image lacks fails the Job, naming it; one it has is replayed, and a replay that fails once is tried again (set -e does not end the loop)
	let dir = ($w.dir | path join initdb.d)
	let bin = ($w.dir | path join fakepsql)
	mkdir $dir $bin
	"#!/bin/sh\necho psql \"$@\" >> \"$FAKE_LOG\"\ncase \"$*\" in *\" -f \"*) [ -f \"$FAKE_LOG.once\" ] || { : > \"$FAKE_LOG.once\"; exit 1; } ;; esac\n" | save -f ($bin | path join psql)
	^chmod +x ($bin | path join psql)
	let run = {||
		let s = ($script | str replace -a "/docker-entrypoint-initdb.d" $dir)
		with-env {PATH: ([$bin] | append $env.PATH), FAKE_LOG: ($w.dir | path join psql.log)} { do { ^bash -c $s } | complete }
	}
	let missing = (do $run)
	assert equal $missing.exit_code 1 "a file the database image lacks fails the Job"
	assert ($missing.stderr | str contains "721_actor_reconnect.sql, a raw migration of the app, is not in the database image") $missing.stderr
	"select 1;" | save -f ($dir | path join 721_actor_reconnect.sql)
	let present = (do $run)
	assert equal $present.exit_code 0 $present.stderr
	assert ($present.stderr | str contains "failed, trying again") "a replay that fails once is tried again"
	assert ((open --raw ($w.dir | path join psql.log)) | str contains "721_actor_reconnect.sql") "and the file is replayed"
	# a name that is no declared raw migration is refused, never skipped
	$original + "\nNode: replaysAfterMigrate: [\"722_undeclared.sql\"]\n" | save -f $release_cue
	let bad = (do $render)
	assert ($bad.exit_code != 0) "a name that is no declared raw migration is refused"
	# (nu wraps the error's lines and bars them: read it as one line)
	assert (($bad.stderr | str replace -ra '[\s|]+' ' ') | str contains "replaysAfterMigrate names 722_undeclared.sql, which is not one of the app's raw migrations") $bad.stderr
	rm -rf $w.dir
}

def test_oidc_clients_are_registered_by_a_runtime_that_has_it_and_never_by_an_older_one [] {
	print "test register-clients runs under runtime 1.15 and is skipped under 1.14, and an empty origin registers nowhere..."
	let w = (sandbox)
	let data = {|runtime: string, origin: string|
		let r = (with-env {PATH: ([($w.dir | path join bin)] | append $env.PATH), FAKE_DIR: $w.state, PRONTO_RUNTIME: $runtime} {
			do { cd $w.app; ^$nu.current-exe --no-config-file -c (script $w $"(inputs $w) render release-data $app_info.dir $compose $facts (pushed-json) '($origin)' | to json --raw") } | complete
		})
		assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
		$r.stdout | from json
	}
	let log = ($w.dir | path join deno.log)
	let registered = {|| if ($log | path exists) { open --raw $log | lines | where {|l| $l | str contains "register.ts" } } else { [] } }
	# an empty origin (a check): nothing is registered
	do $data (runtime-dir) ""
	assert equal (do $registered) [] "an empty origin must not register"
	# runtime 1.15: register.ts runs with the origin
	let on = (do $data (runtime-dir) "https://aprende.example.test")
	assert equal (do $registered | length) 1 "runtime 1.15 registers once"
	assert ((do $registered | first) | str contains "https://aprende.example.test") "the origin is passed to register.ts"
	# a runtime named 1.14.0 has no register-clients: the same data, no call
	let old = ($w.dir | path join "1.14.0")
	^ln -s (runtime-dir) $old
	let off = (do $data $old "https://aprende.example.test")
	assert equal (do $registered | length) 1 "runtime 1.14 must not register"
	# (the 1.20 fields, which a runtime below 1.20 is not sent, are the only difference)
	assert equal $off ($on | reject App.database.applied App.realms) "the data is the same without registration, for a provider that registers nothing"
	rm -rf $w.dir
}

# --- a tenant's release (PRONTO-740 S2; tenant.nu) ---

def test_a_tenants_database_stage_is_read_only_inside_the_staged_tree [] {
	print "test a tenant's database stage is read only when its Dockerfile is a regular file inside the staged tree: an absolute context outside it, a Dockerfile path that leaves it and a symlink out of it are not opened..."
	let root = (mktemp -d -t node-dbstage.XXXXXX | str trim | path expand | path expand)
	let staged = ($root | path join staged)
	let outside = ($root | path join outside)
	mkdir $staged $outside
	let stage = "FROM base AS database\nCOPY seed.sql /docker-entrypoint-initdb.d/\n"
	$stage | save -f ($staged | path join Dockerfile)
	$stage | save -f ($outside | path join Dockerfile)
	"x" | save -f ($outside | path join secret.txt)
	^ln -s ($outside | path join Dockerfile) ($staged | path join Linked)
	let ctx = {base: "docker-image://bonitao/mecha-database:0.36.1@sha256:5d6f9f38a065c1c001656b4e667f875145a3179c92af0bd07f6f414c75788598"}
	let compose = {|context: string, dockerfile: string| {services: {database: {build: {context: $context, dockerfile: $dockerfile, target: database, additional_contexts: $ctx}}}} | to yaml }
	# inside the staged tree: read
	assert ((do $compose $staged Dockerfile | render database-base --within $staged) != null) "the staged Dockerfile is read"
	# the same Dockerfile, named from outside the tree
	assert equal (do $compose $outside Dockerfile | render database-base --within $staged) null "an absolute context outside the staged tree is read"
	assert equal (do $compose $staged "../outside/Dockerfile" | render database-base --within $staged) null "a Dockerfile path that leaves the staged tree is read"
	assert equal (do $compose $staged Linked | render database-base --within $staged) null "a symlink out of the staged tree is read"
	assert equal (do $compose $staged . | render database-base --within $staged) null "a directory is read as the Dockerfile"
	# the operator's own release (no --within) still reads where its compose says
	assert ((do $compose $outside Dockerfile | render database-base) != null) "an operator's database stage is no longer read"
	rm -rf $root
}

def test_node_auth_oidc_wins_over_the_compose_settings_before_clients_are_registered [] {
	print "test Node.auth.oidc wins over the settings derived from compose and reaches register-clients, and without it the data is as it was..."
	let w = (sandbox)
	let log = ($w.dir | path join deno.log)
	let data = {|override: string|
		let r = (with-env {PATH: ([($w.dir | path join bin)] | append $env.PATH), FAKE_DIR: $w.state, PRONTO_RUNTIME: (runtime-dir)} {
			do { cd $w.app; ^$nu.current-exe --no-config-file -c (script $w $"(inputs $w) render release-data $app_info.dir $compose $facts (pushed-json) 'https://aprende.example.test' ($override)| to json --raw") } | complete
		})
		assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
		$r.stdout | from json
	}
	let base = (do $data "")
	let over = {OIDC_GOOGLE_ISSUER: "https://id.bonkchess.com", OIDC_LEGACY_COOKIE: "off"}
	let won = (do $data $"--auth-oidc ($over | to nuon) ")
	# the fake register-clients answers the settings it was given: what it was given is the merge
	assert equal ($won.App.auth.oidc | select OIDC_GOOGLE_ISSUER OIDC_LEGACY_COOKIE) $over "the override wins"
	assert equal ($won.App.auth.oidc | reject OIDC_GOOGLE_ISSUER OIDC_LEGACY_COOKIE) ($base.App.auth.oidc | reject -o OIDC_GOOGLE_ISSUER OIDC_LEGACY_COOKIE) "the other settings are the derived ones"
	assert equal ($won | reject App.auth) ($base | reject App.auth) "nothing else of the data moves"
	rm -rf $w.dir
}

def test_node_auth_dev_door_reaches_the_auth_deployments_webauthn_settings [] {
	print "test Node.auth's origin and rpId reach the release data and render as the auth Deployment's WEBAUTHN_ORIGIN and WEBAUTHN_RP_ID, and without them the data is as it was (PRONTO-2503)..."
	let w = (sandbox)
	let data = {|override: string|
		let r = (with-env {PATH: ([($w.dir | path join bin)] | append $env.PATH), FAKE_DIR: $w.state, PRONTO_RUNTIME: (runtime-dir)} {
			do { cd $w.app; ^$nu.current-exe --no-config-file -c (script $w $"(inputs $w) render release-data $app_info.dir $compose $facts (pushed-json) 'https://aprende.example.test' ($override)| to json --raw") } | complete
		})
		assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
		$r.stdout | from json
	}
	let base = (do $data "")
	let door = {origin: "https://localhost:*", rpId: "localhost"}
	let won = (do $data $"--auth-door ($door | to nuon) ")
	assert equal ($won.App.auth | select origin rpId) $door "the door is in the data"
	assert equal ($won.App.auth | reject origin rpId) $base.App.auth "the rest of auth is as it was"
	assert equal ($won | reject App.auth) ($base | reject App.auth) "nothing else of the data moves"
	assert ("origin" not-in ($base.App.auth | columns)) "no door without the flag"
	assert ("rpId" not-in ($base.App.auth | columns)) "no door without the flag"
	# rendered by upstream's own k8s.cue: the auth container's two settings are the door's, and without it they are upstream's own
	let envs = {|override: string|
		let r = (with-env {PATH: ([($w.dir | path join bin)] | append $env.PATH), FAKE_DIR: $w.state, PRONTO_RUNTIME: (runtime-dir)} {
			do { cd $w.app; ^$nu.current-exe --no-config-file -c (script $w $"(inputs $w) let data = \(render release-data $app_info.dir $compose $facts (pushed-json) '' ($override)\); render objects $app_info.cue_path $data '' | where kind == 'Deployment' | each {|d| $d.spec.template.spec.containers | each {|c| $c.env? | default [] | where name in ['WEBAUTHN_ORIGIN' 'WEBAUTHN_RP_ID'] | each {|e| {name: $e.name, value: $e.value}} } } | flatten | flatten | to json --raw") } | complete
		})
		assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
		$r.stdout | from json
	}
	let on = (do $envs $"--auth-door ($door | to nuon) ")
	let off = (do $envs "")
	assert equal ($on | where name == "WEBAUTHN_ORIGIN" | get value) ["https://localhost:*"] "the auth Deployment's origin is the door's"
	assert equal ($on | where name == "WEBAUTHN_RP_ID" | get value) ["localhost"] "and its rpId"
	assert (($off | where name == "WEBAUTHN_ORIGIN" | get value | first) != "https://localhost:*") "without the door the origin is upstream's own"
	assert (($off | where name == "WEBAUTHN_RP_ID" | get value | first) != "localhost") "and so is the rpId"
	rm -rf $w.dir
}

def test_the_dev_door_makes_the_rcs_caddy_dial_auth_without_the_sidecar [] {
	print "test with the dev door the rc's caddy dials the auth Service itself (Dapr rewrites Host, PRONTO-2503), without it every render keeps the sidecar, and nothing else of the render moves..."
	let w = (sandbox)
	let cue = ($w.app | path join release.cue)
	let plain = (open --raw $cue)
	let objs = {|preview: string, override: string|
		let r = (with-env {PATH: ([($w.dir | path join bin)] | append $env.PATH), FAKE_DIR: $w.state, PRONTO_RUNTIME: (runtime-dir)} {
			do { cd $w.app; ^$nu.current-exe --no-config-file -c (script $w $"(inputs $w --preview $preview) let data = \(render release-data $app_info.dir $compose $facts (pushed-json) '' ($override)\); render objects $app_info.cue_path $data '($preview)' | to json --raw") } | complete
		})
		assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
		$r.stdout | from json
	}
	let caddy_auth = {|objects| $objects | where kind == "Deployment" | each {|d| $d.spec.template.spec.containers | where name == "caddy" | each {|c| $c.env | where name == "PRONTO_UPSTREAM_AUTH" | get value } } | flatten | flatten }
	let off_rc = (do $objs "rc" "")
	let off_prod = (do $objs "" "")
	assert equal (do $caddy_auth $off_rc) ["localhost:3500"] "the rc without the door dials the sidecar"
	assert equal (do $caddy_auth $off_prod) ["localhost:3500"] "production dials the sidecar"
	$"($plain)\nNode: auth: {origin: \"https://localhost:*\", rpId: \"localhost\"}\n" | save -f $cue
	let door = {origin: "https://localhost:*", rpId: "localhost"}
	let on_rc = (do $objs "rc" $"--auth-door ($door | to nuon) ")
	assert equal (do $caddy_auth $on_rc) ["auth:9999"] "with the door the rc's caddy dials the auth Service"
	# nothing else moves: the same render but for caddy's one variable and the auth container's two WEBAUTHN settings (the door itself)
	let fix_env = {|c|
		$c | update env {|cc|
			$cc.env? | default [] | where {|e| $e.name not-in ["WEBAUTHN_ORIGIN" "WEBAUTHN_RP_ID"] } | each {|e|
				if $c.name == "caddy" and $e.name == "PRONTO_UPSTREAM_AUTH" { $e | update value "localhost:3500" } else { $e }
			}
		}
	}
	let same = {|objects|
		$objects | each {|o|
			if $o.kind == "Deployment" { $o | update spec.template.spec.containers {|d| $d.spec.template.spec.containers | each {|c| do $fix_env $c } } } else { $o }
		}
	}
	assert equal (do $same $on_rc) (do $same $off_rc) "only caddy's PRONTO_UPSTREAM_AUTH and the auth container's WEBAUTHN settings differ"
	rm -rf $w.dir
}

# --- PRONTO-1823 ---

def test_the_settings_register_ts_is_given_are_the_effective_ones [] {
	print "test register.ts is given Node.auth.oidc's issuer, not the one compose derived (the settings are merged before they are registered)..."
	let w = (sandbox)
	let compose = (open ($w.dir | path join compose.json) | update services.auth {environment: {OIDC_PROVIDERS: "google", OIDC_GOOGLE_ISSUER: "http://localhost:9000", OIDC_GOOGLE_CLIENT_ID: "origin"}})
	$compose | to json | save -f ($w.dir | path join compose.json)
	let over = {OIDC_GOOGLE_ISSUER: "https://id.bonkchess.com"}
	let r = (in-world $w -c (script $w $"(inputs $w) render release-data $app_info.dir $compose $facts (pushed-json) 'https://aprende.example.test' --auth-oidc ($over | to nuon) | to json --raw"))
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	let given = (open --raw ($w.dir | path join register_in.log) | lines | each {|l| $l | from json })
	assert equal ($given | length) 1 "one registration"
	assert equal ($given | first | get OIDC_GOOGLE_ISSUER) "https://id.bonkchess.com" "register.ts is given the effective issuer"
	assert equal ($given | first | get OIDC_GOOGLE_CLIENT_ID) "origin" "for a client it is to register"
	rm -rf $w.dir
}

# registered-ids and same-but-clients: what keeps the manifests applied the ones validated.
def test_the_manifests_applied_are_the_ones_validated_but_for_the_clients_ids [] {
	print "test a registration may fill a client id and nothing else: any other change of the data or of the render is refused naming where, and with no client to register the data is unchanged..."
	let w = (sandbox)
	let run = {|body: string|
		let r = (in-world $w -c (script $w $body))
		{code: $r.exit_code, out: $r.stdout, err: ($r.stderr | str replace -ra '[\s|]+' ' ')}
	}
	let data = '{App: {name: a, auth: {oidc: {OIDC_G_CLIENT_ID: "origin", OIDC_G_ISSUER: "https://id.example.com"}, oidcSecrets: []}}}'
	let with = {|f: string| $"let planned = ($data); let registered = \($planned | ($f)\); render registered-ids $planned $registered | to json --raw" }
	# a client id filled
	let ok = (do $run (do $with "update App.auth.oidc.OIDC_G_CLIENT_ID 'c1'"))
	assert equal $ok.code 0 $ok.err
	assert equal ($ok.out | from json) [{key: "OIDC_G_CLIENT_ID", was: "origin", now: "c1"}]
	# nothing registered: no change
	let none = (do $run (do $with "update App.name 'a'"))
	assert equal ($none.out | from json) [] "no client registered, no change"
	# the issuer moved, a setting added, another part of the data moved, an id that was already a real one
	for f in ["update App.auth.oidc.OIDC_G_ISSUER 'https://x.example.com'" "update App.auth.oidc.OIDC_G_CLIENT_ID 'c1' | insert App.auth.oidc.OIDC_G_SCOPE 'openid'" "update App.name 'b'" "update App.auth.oidc.OIDC_G_CLIENT_ID 'c1' | update App.auth.oidcSecrets ['S']"] {
		let r = (do $run (do $with $f))
		assert ($r.code != 0) $"($f) was not refused"
		assert ($r.err | str contains "nothing is applied") $r.err
	}
	let was_real = (do $run $"let planned = {App: {auth: {oidc: {OIDC_G_CLIENT_ID: 'real'}}}}; render registered-ids $planned {App: {auth: {oidc: {OIDC_G_CLIENT_ID: 'c1'}}}}")
	assert ($was_real.code != 0) "a client id that was not the placeholder was changed"
	# the render: the same but for the id, then an id leaf, then anything else
	let objs = '[{kind: Deployment, spec: {env: [{name: OIDC_G_CLIENT_ID, value: origin}, {name: X, value: keep}], annotations: {"pronto.dev/config": "h1"}}}]'
	let ids = '[{key: OIDC_G_CLIENT_ID, was: origin, now: c1}]'
	let render_check = {|f: string| do $run $"let v = ($objs); let ids = ($ids); render same-but-clients $v \($v | ($f)\) $ids" }
	assert equal (do $render_check "update 0.spec.env.0.value 'c1'").code 0 "the id leaf may change"
	assert equal (do $render_check "update 0.kind 'Deployment'").code 0 "an identical render passes"
	let hash = (do $render_check "update 0.spec.env.0.value 'c1' | update 0.spec.annotations.'pronto.dev/config' 'h2'")
	assert ($hash.code != 0) "a hash that moved with the id is refused"
	assert ($hash.err | str contains "[0].spec.annotations") $hash.err
	let other = (do $render_check "update 0.spec.env.1.value 'changed'")
	assert ($other.code != 0) "another leaf moved"
	let wrong_id = (do $render_check "update 0.spec.env.0.value 'not-given'")
	assert ($wrong_id.code != 0) "a leaf that became something registration did not give"
	let shape = (do $render_check "insert 0.spec.extra 1")
	assert ($shape.code != 0) "a field appeared"
	assert ($shape.err | str contains "shape") $shape.err
	let gone = (do $render_check "append {kind: Service}")
	assert ($gone.code != 0) "an object appeared"
	rm -rf $w.dir
}

def test_an_app_with_no_client_to_register_renders_the_same_manifests [] {
	print "test an app with no client to register: the planned data is the registered data, and the render over it is the same..."
	let w = (sandbox)
	let body = $"(inputs $w) let planned = \(render release-data $app_info.dir $compose $facts (pushed-json) 'https://aprende.example.test' --plan\); let registered = \(render release-data $app_info.dir $compose $facts (pushed-json) 'https://aprende.example.test'\); {ids: \(render registered-ids $planned $registered\), same: \($planned == $registered\)} | to json --raw"
	let r = (in-world $w -c (script $w $body))
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	assert equal ($r.stdout | from json) {ids: [], same: true}
	rm -rf $w.dir
	# on 1.28, a provider the broker signs in through is shaped before registration: the planned data holds the broker's settings and the client still "origin"
	let w = (sandbox-1-28)
	let body = $"(inputs $w) let planned = \(render release-data $app_info.dir $compose $facts (pushed-json) 'https://aprende.example.test' --plan\); $planned.App.auth.oidc | to json --raw"
	let r = (in-world $w --runtime (runtime-dir-1-28) -c (script $w $body))
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	let oidc = ($r.stdout | from json)
	assert equal $oidc.OIDC_GOOGLE_ISSUER "https://id.example.com" "the broker's issuer is in the planned data"
	assert equal $oidc.OIDC_GOOGLE_CLIENT_ID "origin" "and the client is still to be registered"
	assert (not ($w.dir | path join register_in.log | path exists)) "planning registers nothing"
	rm -rf $w.dir
}

# The planning script run for real: real deno, a real runtime's register.ts, an issuer on 127.0.0.1 that counts what it is asked. A fake deno would only read the script's text.
def test_planning_the_clients_reads_discovery_and_never_registers [] {
	print "test shaped-clients (real deno, runtime 1.31.1's register.ts) reads an issuer's discovery document and marks a broker's provider BROKERED, registers nothing (zero POSTs), and a request that is not a GET or an exact POST of a string or URL is thrown, whatever upstream's code asks for..."
	assert ((which deno) | is-not-empty) "deno is not on the PATH: this case runs the planning script for real and is not skipped"
	let rt = (runtime-dir-1-31)
	let dir = (mktemp -d -t node-plan.XXXXXX | str trim)
	let log = ($dir | path join requests.log)
	let portfile = ($dir | path join port)
	"
const [portfile, logfile, broker] = Deno.args
Deno.serve({ hostname: '127.0.0.1', port: 0, onListen: ({ port }) => Deno.writeTextFileSync(portfile, String(port)) }, async (req) => {
  const u = new URL(req.url)
  Deno.writeTextFileSync(logfile, `${req.method} ${u.pathname}\\n`, { append: true })
  if (u.pathname.endsWith('openid-configuration')) return Response.json({ registration_endpoint: `http://127.0.0.1:${u.port}${broker === 'broker' ? '/broker-api/register' : '/reg'}` })
  return Response.json({ client_id: 'registered-for-real' })
})
" | save -f ($dir | path join issuer.ts)
	let serve = {|mode: string|
		rm -f $portfile $log
		let pid = (^sh -c $"deno run --no-config -A '($dir | path join issuer.ts)' '($portfile)' '($log)' ($mode) >/dev/null 2>&1 & echo $!" | str trim | into int)
		$"($pid)\n" | save --append ($dir | path join pids)
		for _ in 1..100 { if ($portfile | path exists) { break }; sleep 100ms }
		assert ($portfile | path exists) "the issuer did not start"
		{pid: $pid, issuer: $"http://127.0.0.1:(open --raw $portfile | str trim)"}
	}
	# every issuer this case started, stopped by its exact pid, whether an assertion fails or not
	let stop = {|| if ($dir | path join pids | path exists) { for p in (open --raw ($dir | path join pids) | lines | where {|l| $l != "" } | each { into int }) { ^kill $p | complete | ignore } } }
	let plan = {|runtime: string, issuer: string|
		let provided = {oidc: {OIDC_GOOGLE_ISSUER: $issuer, OIDC_GOOGLE_CLIENT_ID: "origin"}, providers: ["google"], broker: "", oidcSecrets: []}
		let r = (with-env {PRONTO_RUNTIME: $runtime} {
			do { ^$nu.current-exe --no-config-file -c $"use ($engine_dir | path join runtime.nu); runtime shaped-clients ($provided | to nuon) 'https://app.example.test' | to json --raw" } | complete
		})
		$r
	}
	let requests = {|| if ($log | path exists) { open --raw $log | lines } else { [] } }
	try {
	for mode in ["broker" "plain"] {
		let s = (do $serve $mode)
		let r = (do $plan $rt $s.issuer)
		assert equal $r.exit_code 0 $"($mode): ($r.stdout)\n($r.stderr)"
		let out = ($r.stdout | from json)
		assert equal $out.OIDC_GOOGLE_CLIENT_ID "origin" $"($mode): the client is still the placeholder"
		assert equal ($out | get -o OIDC_GOOGLE_BROKERED) (if $mode == "broker" { "true" } else { null }) $"($mode): the brokered mark"
		assert equal (do $requests | where {|l| $l starts-with "POST" }) [] $"($mode): a client was registered while planning"
		assert (do $requests | any {|l| $l =~ "openid-configuration" }) $"($mode): the discovery document was not read"
	}
	# a stand-in runtime whose registerClients asks for each request form the guard must refuse, against the same issuer: none of them reaches it
	let stub = ($dir | path join "1.99.0")
	mkdir ($stub | path join identity)
	"
export function brokeredSettings(vars: Record<string, string>, _broker: string) { return vars }
export async function registerClients(vars: Record<string, string>, _origin: string, fetcher: typeof fetch) {
  const url = vars.OIDC_GOOGLE_ISSUER + '/reg'
  const form = Deno.env.get('FORM')
  if (form === 'request') await fetcher(new Request(url, { method: 'POST' }))
  if (form === 'lowercase') await fetcher(url, { method: 'post' })
  if (form === 'put') await fetcher(url, { method: 'PUT' })
  if (form === 'delete') await fetcher(new URL(url), { method: 'DELETE' })
  if (form === 'post') await fetcher(url, { method: 'POST' })
  return vars
}
" | save -f ($stub | path join identity register.ts)
	let s = (do $serve "plain")
	for form in ["request" "lowercase" "put" "delete"] {
		let r = (with-env {FORM: $form} { do $plan $stub $s.issuer })
		assert ($r.exit_code != 0) $"($form): the request was not refused"
		assert (($r.stderr | str replace -ra '[\s|]+' ' ') | str contains "planning the OIDC clients refuses") $"($form): ($r.stderr)"
	}
	# the one form that is let through, an exact POST of a string, is answered in the process
	let ok = (with-env {FORM: "post"} { do $plan $stub $s.issuer })
	assert equal $ok.exit_code 0 $ok.stderr
	assert equal (do $requests) [] "a refused or answered request reached the issuer"
	} catch {|e|
		do $stop
		rm -rf $dir
		error make {msg: $e.msg}
	}
	do $stop
	rm -rf $dir
}
