#!/usr/bin/env nu
# Run with: nu node/engine/contract_test.nu   (needs `cue` and the CUE registry, git, python3, and a
# pronto runtime at the pin: PRONTO_RUNTIME, or mise's github:bonisoft3/pronto@<pronto_pin>)
#
# The contract with upstream pronto at the version the apps pin (`pronto_pin`): what the engine takes
# from it is its CUE (#BuildManifests, #Environment) and six helpers of its nushell, and it follows
# upstream's release for the rest. This holds, against upstream's own `main -e gke` run over fakes
# (docker, kubectl, and a cue that records the data it is handed), that the engine
#   1. does not change upstream's objects but as it says (the declared patches and additions),
#   2. hands the CUE the same release data,
#   3. applies in the same order, except the steps it documents as its own.
# And that upstream's own k8s/release_test.nu passes at the pin. A new pin is validated by moving
# `pronto_pin` in a pull request here; any failure is fixed in the engine before an app moves its pin.

const engine_dir = path self .
const release_nu = (path self release.nu)

use std/assert
use runtime.nu [validated_pins]

# The module version this test holds: CONTRACT_PIN, else the newest pin the engine says it is validated against (runtime.nu). ci runs it on 1.37.1 only (ci.yml), so a newer pin is run by hand; CONTRACT_PIN also runs it by hand on each older shape of upstream's release
# (module v1.21.1 on runtime 1.21.0: the providers' names; module v1.28.3 on runtime 1.28.2: the deployment; module v1.31.2 on runtime 1.31.1: the named release; module v1.32.1 on runtime 1.32.0: the same release with 1.32's simulators, gateway address and generated-SQL initdb; module v1.34.1 on runtime 1.34.0: the same release that replaces the migrate service's PRONTO_DEPLOYMENT, held by the flagged fixture; module v1.36.1 on runtime 1.36.0: the same with the initdb script doubled by upstream), each with its own PRONTO_RUNTIME.
def pronto-pin []: nothing -> string {
	let pin = ($env.CONTRACT_PIN? | default ($validated_pins | last))
	assert ($pin in $validated_pins) $"CONTRACT_PIN ($pin) is not in validated_pins"
	$pin
}

# Whether the pin has upstream's deployments (1.28 on): its release reads config.json's section for the auth service's providers, and names the deployment by PRONTO_DEPLOYMENT.
def has-deployments []: nothing -> bool {
	let v = (pronto-pin | split row "." | each { into int })
	($v.0 * 1000 + $v.1) >= 1028
}

# Whether the pin's release replaces the migrate service's PRONTO_DEPLOYMENT with the deployment it runs as (1.34 on: `migrate-env`'s second argument; the flagged fixture holds it).
def has-migrate-deployment []: nothing -> bool {
	let v = (pronto-pin | split row "." | each { into int })
	($v.0 * 1000 + $v.1) >= 1034
}

# Whether the pin's upstream hands the kubelet its initdb script with every `$` doubled itself (1.36 on: k8s.cue's #Verbatim, bonisoft3/pronto#31); before, only the engine's does.
def has-verbatim-script []: nothing -> bool {
	let v = (pronto-pin | split row "." | each { into int })
	($v.0 * 1000 + $v.1) >= 1036
}

# Whether the pin has upstream's named release (1.29 on): its release is told the deployment's name (`--name`), the data carries `App.name`, and `App.namespace` is always the name.
def has-named-release []: nothing -> bool {
	let v = (pronto-pin | split row "." | each { into int })
	($v.0 * 1000 + $v.1) >= 1029
}

# The runtime an app that pins the module `pronto-pin` runs: the tool version that module's distribution
# config names (an app's mise pins that, which lags the module by a release), or PRONTO_RUNTIME.
def runtime-dir []: nothing -> string {
	let d = if ($env.PRONTO_RUNTIME? | is-not-empty) { $env.PRONTO_RUNTIME } else {
		let module = (^mise where $"github:bonisoft3/pronto@(pronto-pin)" | str trim)
		let tool = (open --raw ($module | path join distribution config.cue) | parse --regex '#Version:\s+"(?<v>[^"]+)"' | get v.0)
		^mise where $"github:bonisoft3/pronto@($tool)" | str trim
	}
	assert ($d | path basename | $in in $validated_pins) $"the runtime is ($d), which is not in validated_pins"
	$d
}

# The fixture apps: what an app of each shape builds and runs. Studio's has the render service, flagd and the builder
# (a jailed pod with a Google identity, its own egress and a workspace).
def fixture-apps []: nothing -> list<record> {
	(fixtures-all) | where {|fx| (not ($fx.flags? | default false) and not ($fx.events? | default false)) or (has-migrate-deployment) }
}

def fixtures-all []: nothing -> list<record> {
	[
		{name: "aprende", services: [database crud electric caddy auth migrate], build: [database crud electric auth caddy migrate]}
		{name: "brawl-chess", package: "brawlchess", tuned: {scaled: true, plane: true, clocks: [ticker], logins: [analytics_reader], parameters: [max_connections], resources: [electric caddy crud], env: {electric: [CLEANUP_REPLICATION_SLOTS_ON_SHUTDOWN ELECTRIC_TEMPORARY_REPLICATION_SLOT_USE_RANDOM_NAME]}, replicas: [crud auth caddy render], own: [billing analyst flagd perf-collector journeys-collector ticker standin notifier exporter], images: [billing analyst flagd perf-collector journeys-collector ticker standin notifier exporter rclone-s3 imgproxy], secrets: [notify-vapid-private-key]}, services: [database crud electric caddy auth migrate render], build: [database crud electric auth caddy migrate render]}
		# an app that runs events (meta.events): compose has vector and the lake writer, whose images the release builds and whose rollouts it waits on (the pin's, 1.34's, is the one held: the fixture runs under CONTRACT_PIN=1.34.1)
		{name: "events", events: true, services: [database crud electric caddy auth migrate vector lake], build: [database crud electric auth caddy migrate vector lake]}
		{name: "flagged", flags: true, services: [database crud electric caddy auth migrate], build: [database crud electric auth caddy migrate]}
		{name: "studio", tuned: {backed: true, logins: [], parameters: [], resources: [electric], replicas: [], own: [flagd builder], images: [flagd builder], secrets: [studio-play studio-auth-secrets studio-llm-chatgpt studio-backup-s3]}, services: [database crud electric caddy auth migrate render flagd builder], build: [database crud electric auth caddy migrate render]}
	]
}

# The engine's own steps and patches, which upstream has no counterpart of.
const own_kinds = [ObjectStore ScheduledBackup ResourceQuota LimitRange]

# Step 4b, an app's cluster part (Node.clusterPart, cluster.nu), is an extra step of the engine: upstream has none, and an app without a part runs nothing of it. The
# fixture apps have none, so the engine's calls hold no read or write of these resources (checked below); an app with one writes them in cluster_test.nu's order.
const cluster_part_resources = [validatingadmissionpolicies validatingadmissionpolicybindings clusterroles clusterrolebindings]

# A scratch world: the fixture app, a git repository (upstream's bake asks for its top), the fakes.
# `deployment` is the one the release under test runs as (PRONTO_DEPLOYMENT, 1.28 on): upstream's `main -e gke` runs on gcp's, the engine on k8s's.
def sandbox [fx: record, --deployment: string = ""]: nothing -> record {
	let d = (mktemp -d -t node-contract.XXXXXX | str trim)
	for p in [bin state $fx.name rec] { mkdir ($d | path join $p) }
	let app = ($d | path join $fx.name)
	^cp -R ($engine_dir | path join fixtures $"($fx.name)/.") $app
	# the fixture renders with the upstream schema of the pin under test
	let mod = ($app | path join cue.mod module.cue)
	open $mod | str replace -r 'pronto@v1": v: "[^"]+"' $'pronto@v1": v: "v(pronto-pin)"' | save -f $mod
	mkdir ($app | path join node schema)
	cp ($engine_dir | path join schema node.cue) ($app | path join node schema node.cue)
	do { cd $app; ^git init -q . } | ignore
	cp ($engine_dir | path join fixtures fake-kubectl) ($d | path join bin kubectl)
	# the Secrets the fixture's services read are in the namespace
	mkdir ($d | path join state secrets)
	for n in ($fx.tuned?.secrets? | default []) { "" | save -f ($d | path join state secrets $n) }
	# upstream's `main -e gke` (1.21.1) reads each HTTPS listener's certificate Secret before it applies anything
	"" | save -f ($d | path join state secrets $"($fx.name)-tls")
	let services = $fx.services
	$services | str join "\n" | save -f ($d | path join services.txt)
	({services: ($services | each {|s| [$s (match $s {
		# 1.28's generate gives auth the deployment's configuration, never the providers
		"auth" => {environment: (if (has-deployments) { {PRONTO_CONFIG: "{\"deployments\":{}}"} } else { {OIDC_PROVIDERS: "google"} })}
		# an app that declares flags has compose's dev deployment on migrate (mecha's cluster.cue), which the release replaces with the one it runs as
		"migrate" => {environment: ({DATABASE_URL: "postgres://x", REQUIRED_TABLES: "a,b"} | if ($fx.flags? | default false) { insert PRONTO_DEPLOYMENT "dev" } else { $in })}
		"ticker" => {environment: {SERVICE_JWT: "x", TICK: "1"}}
		_ => {}
	})] } | into record)} | to json | save -f ($d | path join compose.json))
	r#'
#!/bin/sh
d="$(dirname "$0")/.."
echo "$*" >> "$d/docker.log"
case "$*" in
  "compose --profile * config --format json") cat "$d/compose.json" ;;
  "compose --profile * config --services") cat "$d/services.txt" ;;
  "compose --profile * config") echo "services: {}" ;;
  "buildx bake -f - --print "*)
    printf '{"target":{'; sep=""
    for a in "$@"; do case "$a" in -f|-|bake|buildx|--print) ;; *) printf '%s"%s":{"tags":["%s:latest"]}' "$sep" "$a" "$a"; sep="," ;; esac; done
    printf '}}\n' ;;
  "buildx version") echo "github.com/docker/buildx v0 fake" ;;
  "buildx create "*|"buildx rm "*) ;;
  "buildx inspect "*) echo "Platforms: linux/amd64, linux/386" ;;
  "image inspect --format {{json .Config.Env}} "*) echo '["PATH=/bin","PG_MAJOR=17"]' ;;
  "image inspect --format {{json .RepoDigests}} "*)
    for a; do last="$a"; done
    repo="${last%:*}"
    echo "[\"$repo@sha256:$(printf %s "$repo" | shasum -a 256 | cut -d' ' -f1)\"]" ;;
esac
'# | str trim --left | save -f ($d | path join bin docker)
	# A cue that keeps the JSON it is handed (the release data) and runs the real one.
	r#'
#!/bin/sh
d="$(dirname "$0")/.."
n=$(( $(cat "$d/rec/n" 2>/dev/null || echo 0) + 1 ))
echo "$n" > "$d/rec/n"
mkdir -p "$d/rec/$n"
for a; do case "$a" in *.json) [ -f "$a" ] && cp "$a" "$d/rec/$n/" ;; esac; done
echo "$*" > "$d/rec/$n/args"
exec "$REAL_CUE" "$@"
'# | str trim --left | save -f ($d | path join bin cue)
	# deno signs the service token (service-token.ts) and registers the OIDC clients (register.ts, which answers the settings it was
	# given, as it does for a provider whose client id is not "origin"); both releases ask it, and it is not run for real here
	# The engine renders its manifests before it registers, over the settings as `register.ts` shapes them by the broker (`deno eval` of upstream's brokeredSettings, run here by shape.nu, a
	# nu copy of it) and `register.ts` shapes the same by `--broker`, so both releases hold the same settings.
	r#'
#!/bin/sh
d="$(dirname "$0")/.."
case "$1" in eval) case "$*" in *registerClients*) ;; *) NO_REGISTER_CLIENTS=1; export NO_REGISTER_CLIENTS ;; esac; exec NU_EXE --no-config-file "$d/shape.nu" ;; esac
case "$*" in
	*register.ts*)
		in=$(cat)
		broker=$(echo "$*" | sed -n 's/.*--broker \([^ ]*\).*/\1/p')
		in=$(printf '{"settings":%s,"broker":"%s"}' "$in" "$broker" | NU_EXE --no-config-file "$d/shape.nu")
		printf '%s' "$in" ;;
	*) cat >/dev/null; echo fake.service.token ;;
esac
'# | str replace --all NU_EXE ($nu.current-exe | to nuon) | str trim --left | save -f ($d | path join bin deno)
	r#'
const here = (path self .)
let p = (open --raw /dev/stdin | from json)
let broker = ($p.broker? | default "")
mut out = $p.settings
for prov in ($p.settings.OIDC_PROVIDERS? | default "" | split row "," | each { str trim } | where {|x| $x != "" and $x != "bluesky" }) {
	let up = ($prov | str upcase)
	let own = ($p.settings | get -o $"OIDC_($up)_ISSUER" | default "")
	if $broker == "" or ($own != "" and not (($p.settings | get -o $"OIDC_($up)_CLIENT_ID") == "origin" and ($p.settings | get -o $"OIDC_($up)_AUTHORIZE_PARAMS") == $"provider=($prov)")) { continue }
	$out = ($out | reject -o $"OIDC_($up)_INTERNAL" $"OIDC_($up)_CLIENT_SECRET" $"OIDC_($up)_CREDENTIAL" | merge {$"OIDC_($up)_ISSUER": $broker, $"OIDC_($up)_CLIENT_ID": "origin", $"OIDC_($up)_SCOPE": "openid profile email", $"OIDC_($up)_AUTHORIZE_PARAMS": $"provider=($prov)"})
}
# registerClients (the eval's script says so, or it is register.ts's main): a provider whose issuer is a pronto broker (those listed, one a line, in the file `brokers` beside the fakes) and whose client is still "origin" is marked brokered, from 1.54
let brokers = (if ($here | path join brokers | path exists) { open --raw ($here | path join brokers) | lines } else { [] })
for prov in (if ($env.NO_REGISTER_CLIENTS? | is-empty) { $out.OIDC_PROVIDERS? | default "" | split row "," | each { str trim } | where {|x| $x != "" } } else { [] }) {
	let up = ($prov | str upcase)
	if ($out | get -o $"OIDC_($up)_CLIENT_ID") == "origin" and ($out | get -o $"OIDC_($up)_ISSUER") in $brokers { $out = ($out | upsert $"OIDC_($up)_BROKERED" "true") }
}
$out | to json --raw
'# | save -f ($d | path join shape.nu)
	# the registry answers 200 through the tunnel, which the preflight reads with curl
	# and the door check's probes (a path of the Dapr API) answer the door's own 404; nc finds the port-forward up
	"#!/bin/sh\ncase \"$*\" in *\"/v1.0\"*) printf 404 ;; *) echo 200 ;; esac\n" | save -f ($d | path join bin curl)
	for t in [crane docker-buildx sops nc] { "#!/bin/sh\nexit 0\n" | save -f ($d | path join bin $t) }
	for t in [kubectl docker cue deno crane docker-buildx sops curl nc] { ^chmod +x ($d | path join bin $t) }
	# the same section on each target the two releases run on: upstream's gke is gcp's, the engine's is k8s's
	if (has-deployments) {
		let section = {tier: "production", identity: {providers: ["google"], broker: "https://id.example.com"}}
		({deployments: {dev: {tier: "dev", target: "compose", identity: {providers: []}}, k8s: ($section | insert target "k8s"), gcp: ($section | insert target "gcp")}} | to json | save -f ($app | path join config.json))
	}
	{dir: $d, app: $app, state: ($d | path join state), deployment: $deployment}
}

def --wrapped in-world [w: record, ...rest]: nothing -> record {
	let real = (which cue | get 0.path)
	let path = ([($w.dir | path join bin) ($real | path dirname)] | append $env.PATH)
	let deployed = if ($w.deployment? | default "" | is-empty) { {} } else { {PRONTO_DEPLOYMENT: $w.deployment} }
	with-env ({PATH: $path, FAKE_DIR: $w.state, PRONTO_RUNTIME: (runtime-dir), REAL_CUE: $real} | merge $deployed) {
		do { cd $w.app; ^$nu.current-exe --no-config-file ...$rest } | complete
	}
}

# A record with its keys sorted, as deep as it goes: JSON that compares as data.
def canon []: any -> any {
	let v = $in
	match ($v | describe | split row "<" | first) {
		"record" => ($v | transpose k x | sort-by k | each {|e| [$e.k ($e.x | canon)] } | into record)
		"list" | "table" => ($v | each {|x| $x | canon })
		_ => $v
	}
}

# What upstream or the engine wrote to the cluster, as the order a release makes it in: each object
# applied, each Job replaced, the cluster annotated, each rollout waited on. The Namespace, applied
# first by the engine and with the rest by upstream, the engine's record, and the generator and Secret of a database login
# (the brawl-chess fixture's analytics_reader) and a database's backups (the ObjectStore and the nightly ScheduledBackup) are the engine's own;
# upstream's cleanup of an earlier airlock (the engine refuses the airlock) is upstream's.
def writes [w: record, logins: list<string> = [], own: list<string> = [], app: string = ""]: nothing -> list<string> {
	let f = ($w.state | path join calls.jsonl)
	open --raw $f | lines | each {|l| $l | from json } | each {|c|
		let a = $c.args
		match ($a | first) {
			"apply" => (if ($a | any {|x| $x | str starts-with "--dry-run" }) { [] } else { $c.objects | each {|o| $"apply ($o.kind)/($o.name)" } })
			# upstream's cleanup of an earlier airlock's upgrade Job: by name before 1.34, by label (`delete job -n <ns> -l ...component=airlock-upgrade`) from it
			"delete" => (if $a.1 == "job" and not ($a.2 | str ends-with "-airlock-upgrade") and not ($a | any {|x| $x | str contains "app.kubernetes.io/component=airlock-upgrade" }) { [$"delete job/($a.2)"] } else { [] })
			# a generator-backed ExternalSecret and its Password are created once (PRONTO-2624), where upstream applies them: the same line
			"create" => (if ($a | any {|x| $x | str starts-with "--dry-run" }) { [] } else { $c.objects | where {|o| $o.kind in [ExternalSecret Password] } | each {|o| $"apply ($o.kind)/($o.name)" } })
			"annotate" => [$"annotate ($a.1)"]
			"rollout" => (if $a.1 == "status" { [$"rollout ($a.2)"] } else { [] })
			_ => []
		}
	} | flatten | where {|l| not ($l starts-with "apply Namespace/") and $l != "apply ConfigMap/pronto-release" and not ($l =~ '^apply (ObjectStore|ScheduledBackup)/') and not ($l =~ '^apply Configuration/.*-caddy-invoke-only$') and not ($logins | any {|g| let d = ($g | str replace -a "_" "-"); $l =~ $"^apply \(Password|ExternalSecret\)/.*-($d)-\(password|db\)$" }) and not (own-write $l $own $app) }
}

# A write of the engine's own services: an object or a rollout of one of the app's services, the blob plane or the metrics
# export (named `<app>-<name>` or by the bare name of its Service), and the service token their pods read.
def own-write [line: string, own: list<string>, app: string]: nothing -> bool {
	if ($own | is-empty) { return false }
	let name = ($line | split row "/" | last | str replace -r $"^($app)-" "")
	$name in ($own | each {|s| [$s $"($s)-clock" $"($s)-database-egress" $"($s)-egress"] } | flatten | append [blobs rclone-s3 imgproxy metrics-export services-netpol service-token])
}

# The paths of a value with what is at each, one line a leaf: two values' difference is the lines of one only.
def leaves [prefix: string = ""]: any -> list<string> {
	let v = $in
	match ($v | describe | split row "<" | first) {
		"record" => ($v | items {|k, x| $x | leaves $"($prefix).($k)" } | flatten)
		"list" | "table" => ($v | enumerate | each {|e| $e.item | leaves $"($prefix)[($e.index)]" } | flatten)
		_ => [$"($prefix) = ($v | to json --raw)"]
	}
}

# Only walk the trees again for the leaf-by-leaf diagnostic on a mismatch.
def assert-contract [a: any, b: any, context: string = ""] {
	let actual = ($a | canon | to json)
	let expected = ($b | canon | to json)
	if $actual == $expected { return }
	let la = ($a | leaves)
	let lb = ($b | leaves)
	assert equal $actual $expected $"($context)only in the engine: ($la | where {|l| $l not-in $lb } | str join '; ')\nonly in upstream: ($lb | where {|l| $l not-in $la } | str join '; ')"
}

# The command of the engine's wait for the database (node.cue's #TuneJobWait), here as the declared patch: the same text, so a change to it is a change here.
const job_wait_command = ["sh" "-c" "command -v pg_isready >/dev/null || { echo 'pg_isready is not in this image: the wait for the database cannot run' >&2; exit 1; }; i=0; while [ \"$i\" -lt 30 ]; do pg_isready -d \"${DATABASE_URL:-}\" -t 2; r=$?; [ \"$r\" -eq 0 ] && exit 0; [ \"$r\" -eq 3 ] && { echo 'pg_isready was given parameters it cannot use (the DATABASE_URL?): no wait can run' >&2; exit 1; }; i=`expr $i + 1`; sleep 2; done; echo 'the database took no connection in two minutes' >&2; exit 1"]

# A schema Job as upstream renders it: the engine's wait taken out, and only where it is exactly the declared one (name, the Job's own image, environment and mounts, this command, and no
# other key). A Job with no init containers is returned as it is; a wait that drifted stays, and shows as undeclared.
def restore-job-wait [o: record]: nothing -> record {
	let init = ($o | get -o spec.template.spec.initContainers | default [])
	if ($init | is-empty) { return $o }
	let main = ($o.spec.template.spec.containers | first)
	let expected = (["imagePullPolicy" "env" "envFrom" "volumeMounts" "securityContext"] | reduce -f {name: "wait-database", image: $main.image, command: $job_wait_command} {|k, acc| if ($main | get -o $k) != null { $acc | insert $k ($main | get $k) } else { $acc } })
	let first_ = ($init | first)
	let same = (($first_ | columns | sort) == ($expected | columns | sort)) and ($expected | columns | all {|k| ($first_ | get $k) == ($expected | get $k) })
	if not $same { return $o }
	let rest = ($init | skip 1)
	if ($rest | is-empty) { $o | reject spec.template.spec.initContainers } else { $o | update spec.template.spec.initContainers $rest }
}

def main [] {
	print $"Running node contract tests against upstream pronto (pronto-pin)...\n"
	test_the_pin_is_validated
	test_only_the_declared_wait_is_undone
	test_the_doors_environment_is_restored_from_upstreams_render
	# Stay on one runtime and mecha link until both workers finish. Upstream uses its own
	# scratch cache and each fixture builds fresh worlds, so neither needs the other's output.
	let fixtures = (fixture-apps | each {|fx| {||
		try {
			test_objects_change_only_as_declared $fx
			test_data_and_order_match_upstreams_main $fx
		} catch {|e|
			print -e $"node contract failed for fixture ($fx.name)"
			$e.raw
		}
	} })
	$fixtures | prepend {|| test_upstreams_own_release_test_passes } | par-each --threads 2 {|run| do $run } | ignore
	print "\nAll node contract tests passed."
}

def test_only_the_declared_wait_is_undone [] {
	print "test the engine's wait for the database is undone only where it is exactly the declared one, and a drifted one shows as undeclared..."
	let main = {
		name: "migrate", image: "m@sha256:1", imagePullPolicy: "IfNotPresent"
		env: [{name: "PGHOST", value: "database"}], envFrom: [{secretRef: {name: "s"}}]
		volumeMounts: [{name: "v", mountPath: "/v"}], securityContext: {runAsNonRoot: true}
		resources: {limits: {cpu: "1"}}, args: ["migrate"]
	}
	let job = {|init| {kind: "Job", metadata: {name: "app-migrate"}, spec: {template: {spec: ({containers: [$main]} | if ($init | is-empty) { $in } else { $in | insert initContainers $init })}}} }
	let bare = (do $job [])
	let prior = {name: "prior", image: "p"}
	let upstream = (do $job [$prior])
	# The fixtures may render only initdb. Render the migrate patch here; job_wait_command and restore-job-wait stay independent of CUE.
	let expr = ('(#TuneJobWait & {in: ' + ($upstream | to json --raw) + '}).out')
	let r = (^cue export ($engine_dir | path join schema node.cue) -e $expr | complete)
	assert equal $r.exit_code 0 $"test_only_the_declared_wait_is_undone: ($r.stderr)"
	let rendered = ($r.stdout | from json)
	assert equal (restore-job-wait $rendered) $upstream "the wait comes first and the upstream init container stays"
	let own_wait = (do $job [{name: "wait-database", image: "d@sha256:2"}])
	let kept = (^cue export ($engine_dir | path join schema node.cue) -e ('(#TuneJobWait & {in: ' + ($own_wait | to json --raw) + '}).out') | complete)
	assert equal $kept.exit_code 0 $"a Job with upstream's own wait: ($kept.stderr)"
	assert equal ($kept.stdout | from json) $own_wait "upstream's own wait-database (1.66 on) stands alone: a pod with two init containers of one name is refused"
	let wait = $rendered.spec.template.spec.initContainers.0
	assert equal (restore-job-wait $bare) $bare "no init containers: returned as it is"
	assert equal (restore-job-wait (do $job [$wait])) $bare "the declared wait is taken out, and the key with it"
	for drift in [
		($wait | update image "other@sha256:2")
		($wait | update command ["sh" "-c" "exit 0"])
		($wait | update env [])
		($wait | insert resources {limits: {cpu: "1"}})
		($wait | reject env)
		($wait | update name "wait")
	] {
		let o = (do $job [$drift])
		assert equal (restore-job-wait $o) $o $"a drifted wait stays: ($drift | to json --raw)"
		let rendered = ([$o] | undeclared [])
		assert error { assert-contract $rendered [$bare] } "a broken engine wait must fail the manifest contract"
	}
}

def test_the_doors_environment_is_restored_from_upstreams_render [] {
	print "test the door's upstream variables are undone by upstream's own names, for a hyphenated service too, and an upstream `env: []` stays..."
	let door = {|vars|
		let c = ({name: "caddy", image: "c"} | if $vars == null { $in } else { $in | insert env $vars })
		{kind: "Deployment", metadata: {name: "app-caddy"}, spec: {template: {spec: {containers: [$c]}}}}
	}
	let var = {|n, v = "localhost:3500"| {name: $n, value: $v} }
	let bind = {name: "PRONTO_DOOR_BIND", value: "0.0.0.0"}
	let envs = {|d| $d.spec.template.spec.containers.0 | get -o env }
	# a hyphenated service is added as PRONTO_UPSTREAM_PERF_COLLECTOR
	let back = (restore-door-upstreams (do $door [(do $var A "a") (do $var PRONTO_UPSTREAM_PERF_COLLECTOR) $bind]) [perf-collector] (do $door [(do $var A "a")]))
	assert equal (do $envs $back) [(do $var A "a")] "a hyphenated service's variable is the engine's and is taken out"
	# the names upstream sets are read from its render, whatever they are: one the engine leaves is kept, one a list of fixed names would take for upstream's is the engine's
	let back = (restore-door-upstreams (do $door [(do $var PRONTO_UPSTREAM_FLAGD) (do $var PRONTO_UPSTREAM_RENDER) $bind]) [flagd render] (do $door [(do $var PRONTO_UPSTREAM_FLAGD)]))
	assert equal (do $envs $back) [(do $var PRONTO_UPSTREAM_FLAGD)] "upstream's own variable stays and the engine's is taken out, by upstream's render"
	# the engine's value only: another value is a difference
	let back = (restore-door-upstreams (do $door [(do $var PRONTO_UPSTREAM_BILLING "x:1") $bind]) [billing] (do $door []))
	assert equal (do $envs $back) [(do $var PRONTO_UPSTREAM_BILLING "x:1")] "a variable with another value stays"
	# upstream's `env: []` is kept, and no `env` stays none
	let engine = (do $door [(do $var PRONTO_UPSTREAM_BILLING) $bind])
	assert equal (do $envs (restore-door-upstreams $engine [billing] (do $door []))) [] "upstream's empty env is kept"
	assert equal (do $envs (restore-door-upstreams $engine [billing] (do $door null))) null "upstream with no env has none"
}

def test_the_pin_is_validated [] {
	print "test the runtime under test is one the engine's preflight accepts..."
	assert ((runtime-dir | path basename) in $validated_pins)
	# The engine renders with the module's schema and runs the runtime's helpers: the two releases carry the
	# same nushell, or the helpers this test runs are not the ones the module's apps get.
	if ($env.PRONTO_RUNTIME? | is-empty) {
		let module = (^mise where $"github:bonisoft3/pronto@(pronto-pin)" | str trim)
		for f in [k8s/release.nu release-schema.nu] {
			assert equal (open --raw ($module | path join $f)) (open --raw (runtime-dir | path join $f)) $"($f) differs between the module (pronto-pin) and its runtime (runtime-dir | path basename)"
		}
	}
}

def test_upstreams_own_release_test_passes [] {
	print "test upstream's own k8s/release_test.nu passes at the pin..."
	let r = (do { cd (runtime-dir | path join k8s); ^$nu.current-exe --no-config-file release_test.nu } | complete)
	assert equal $r.exit_code 0 $"($r.stdout | lines | last 15 | str join (char nl))\n($r.stderr)"
	print "upstream's k8s/release_test.nu passed."
}

# The door's Deployment as upstream renders it: the engine's patch, `dapr.io/config` pointed at the door's own Configuration, undone
# only where the value is the engine's (anything else upstream wrote there is left as it is).
def restore-shared-dapr [o: record]: nothing -> record {
	let name = ($o.metadata.name | str replace -r '-caddy$' '')
	if ($o | get -o spec.template.metadata.annotations."dapr.io/config") == $"($name)-caddy-invoke-only" {
		let u = ($o | update spec.template.metadata.annotations."dapr.io/config" $"($name)-dapr-config")
		if ($u.spec.template.metadata.annotations | columns | is-empty) { $u | reject spec.template.metadata.annotations } else { $u }
	} else { $o }
}

# The probes of the Dapr sidecar the engine sets on a Deployment that joins the mesh (node.cue's Release.daprProbes, at its defaults: the fixtures set none), as the declared addition: the same values, so a change to them is a change here.
const dapr_probe_annotations = {
	"dapr.io/sidecar-liveness-probe-period-seconds": "20"
	"dapr.io/sidecar-liveness-probe-timeout-seconds": "5"
	"dapr.io/sidecar-liveness-probe-threshold": "5"
	"dapr.io/sidecar-readiness-probe-period-seconds": "10"
	"dapr.io/sidecar-readiness-probe-timeout-seconds": "5"
	"dapr.io/sidecar-readiness-probe-threshold": "5"
}

# A Deployment as upstream renders it: the engine's Dapr sidecar probes taken out of its pod's annotations, each only where its value is the engine's (one upstream or the app set otherwise stays).
def restore-dapr-probes [o: record]: nothing -> record {
	let ann = ($o | get -o spec.template.metadata.annotations)
	if $ann == null { return $o }
	let kept = ($ann | transpose k v | where {|e| ($dapr_probe_annotations | get -o $e.k) != $e.v } | reduce -f {} {|e, acc| $acc | insert $e.k $e.v })
	if ($kept | columns | is-empty) { $o | reject spec.template.metadata.annotations } else { $o | update spec.template.metadata.annotations $kept }
}

# The startup probe the engine gives a container with a liveness probe (node.cue's Release.startupProbe, at its defaults: the fixtures set none), and Electric's Recreate strategy,
# as declared additions: the same values, so a change to them is a change here. Undone only where the value is the engine's (a startup probe or strategy upstream set otherwise stays).
const startup_timing = {periodSeconds: 5, timeoutSeconds: 5, failureThreshold: 30}
def restore-startup [o: record]: nothing -> record {
	let containers = ($o.spec.template.spec.containers | each {|c|
		let from = ($c | get -o livenessProbe)
		if $from == null or ($c | get -o startupProbe) == null { $c } else {
			let timing = ($from | reject -o initialDelaySeconds periodSeconds timeoutSeconds failureThreshold successThreshold terminationGracePeriodSeconds | merge $startup_timing)
			if $c.startupProbe == $timing { $c | reject startupProbe } else { $c }
		}
	})
	let o = ($o | update spec.template.spec.containers $containers)
	if ($o.metadata.name | str ends-with "-electric") and ($o | get -o spec.strategy) == {type: "Recreate"} { $o | reject spec.strategy } else { $o }
}

# What a preview yields to production on the node they share (node.cue's Release.previewYield, at its defaults: the fixtures set none), as the declared patch: the same values, so a change to them is a change here.
const preview_yield = {priorityClass: "pronto-preview", memory: "64Mi", memoryLimit: "512Mi", sidecar: {"dapr.io/sidecar-cpu-limit": "50m", "dapr.io/sidecar-memory-limit": "128Mi", "dapr.io/sidecar-cpu-request": "10m", "dapr.io/sidecar-memory-request": "32Mi"}, database: {requests: {cpu: "100m", memory: "256Mi"}, limits: {cpu: "500m", memory: "1Gi"}}}

# A preview's objects without what the preview yields, taken out of both sides of a comparison: every Deployment's PriorityClass (the engine's replaces any of upstream's) and its
# containers' CPU (the engine's replaces the app's), the memory request the engine gives a container with none (only where it is the engine's value), and the Cluster's class and
# the resources the engine gives it (only where they are the engine's), and (PRONTO-3725) the memory limit it gives a container, the four Dapr sidecar limit and request annotations on a pod template
# and the namespace's ResourceQuota and LimitRange, which upstream has none of (each only where it is the engine's value or name). Everything else of upstream's must come through as it is; production is compared whole.
def without-preview-yield []: list -> list {
	$in | each {|o|
		match $o.kind {
			"Deployment" => {
				let d = (if ($o | get -o spec.template.spec.priorityClassName) in [null $preview_yield.priorityClass] { $o | reject -o spec.template.spec.priorityClassName } else { $o })
				let d = ($d | without-sidecar-limits)
				$d | update spec.template.spec.containers {|x| $x.spec.template.spec.containers | each {|c| $c | without-yielded-cpu } }
			}
			"Cluster" => {
				let c = (if ($o | get -o spec.priorityClassName) == $preview_yield.priorityClass { $o | reject spec.priorityClassName } else { $o })
				if ($c | get -o spec.resources) == $preview_yield.database { $c | reject spec.resources } else { $c }
			}
			"ResourceQuota" | "LimitRange" => (if ($o.metadata.name | str ends-with $"-preview-(if $o.kind == 'ResourceQuota' { 'quota' } else { 'limits' })") { null } else { $o })
			_ => $o
		}
	} | compact
}

# A pod template without the sidecar limit annotations the preview gives it, where they are the engine's values, and without `annotations` where that leaves it empty.
def without-sidecar-limits []: record -> record {
	let o = $in
	let a = ($o | get -o spec.template.metadata.annotations)
	if $a == null { return $o }
	let kept = ($a | columns | where {|k| ($preview_yield.sidecar | get -o $k) != ($a | get $k) } | reduce -f {} {|k, acc| $acc | insert $k ($a | get $k) })
	if ($kept | is-empty) { $o | reject spec.template.metadata.annotations } else { $o | update spec.template.metadata.annotations $kept }
}

# A container without its CPU request and limit and a memory request of the preview's value, and without `requests`, `limits` or `resources` where that leaves them empty.
def without-yielded-cpu []: record -> record {
	let c = $in
	let r = ($c | get -o resources)
	if $r == null { return $c }
	let rq = ($r | get -o requests | default {} | reject -o cpu | if ($in | get -o memory) == $preview_yield.memory { $in | reject memory } else { $in })
	let lm = ($r | get -o limits | default {} | reject -o cpu | if ($in | get -o memory) == $preview_yield.memoryLimit { $in | reject memory } else { $in })
	let r2 = ($r | reject -o requests limits | if ($rq | is-empty) { $in } else { $in | insert requests $rq } | if ($lm | is-empty) { $in } else { $in | insert limits $lm })
	if ($r2 | is-empty) { $c | reject resources } else { $c | update resources $r2 }
}

# The door's Deployment as upstream renders it: the engine's `PRONTO_UPSTREAM_<NAME>=localhost:3500` for each service of the release
# (node.cue's #AddUpstreams) and its `PRONTO_DOOR_BIND=0.0.0.0` (PRONTO-669) taken out of the caddy container's environment, only where the value is the engine's.
# `theirs` is upstream's render of the same Deployment: the engine adds no variable that upstream's caddy environment already names, so those names are upstream's and are read from it; and an
# upstream caddy with `env: []` keeps it, where it has no `env` the key goes.
def restore-door-upstreams [o: record, own: list, theirs: any]: nothing -> record {
	let up = ($theirs | get -o spec.template.spec.containers | default [] | where name == "caddy" | get -o 0 | default {})
	let upstreams = ($up | get -o env | default [] | each {|e| $e.name })
	let added = ($own | each {|n| $"PRONTO_UPSTREAM_($n | str uppercase | str replace -a '-' '_')" } | where {|n| $n not-in $upstreams })
	$o | update spec.template.spec.containers {|x|
		$x.spec.template.spec.containers | each {|c|
			if $c.name == "caddy" and ($c | get -o env | is-not-empty) {
				let kept = ($c.env | where {|e| not (($e.name in $added and ($e | get -o value) == "localhost:3500") or ($e.name == "PRONTO_DOOR_BIND" and ($e | get -o value) == "0.0.0.0")) })
				if ($kept | is-empty) and ($up | get -o env) == null { $c | reject env } else { $c | update env $kept }
			} else { $c }
		}
	}
}

# The initdb Job's script as upstream renders it: the engine's wait for the database to take a connection (node.cue's
# #TuneInitdb), undone only where the script begins with it. The engine hands the kubelet the script with every `$` doubled (it reads `$$` as `$`),
# so it is undoubled first: upstream's script before bonisoft3/pronto#31 (pins before 1.36). A pin whose upstream doubles it too (1.36 on) is compared doubled, as it is.
# From 1.36 upstream doubles the script itself, so both sides are doubled and are compared as they are: the engine's wait is doubled to match, nothing is undoubled.
def restore-initdb-wait [o: record]: nothing -> record {
	let wait = "export PGOPTIONS=\"-c pgroll.no_inferred_migrations=TRUE\"\nfor i in $(seq 30); do PGCONNECT_TIMEOUT=2 psql -XtAc 'SELECT 1' >/dev/null 2>&1 && break; sleep 2; done\n"
	let doubled = (has-verbatim-script)
	let wait = if $doubled { $wait | str replace -a '$' '$$' } else { $wait }
	$o | update spec.template.spec.containers {|x|
		$x.spec.template.spec.containers | each {|c|
			let ran = if ($c | get -o command | default [] | length) == 3 { if $doubled { $c.command.2 } else { $c.command.2 | str replace -a '$$' '$' } } else { "" }
			if ($c | get -o command | default [] | length) == 3 and ($c.command.1 == "-c") and ($ran | str starts-with $wait) {
				# and the replay of the app's raw migrations (PRONTO-2251), placed before upstream's `exit 0` on an already built database
				let script = ($ran | str substring ($wait | str length).. | str replace -r '  for f in [A-Za-z0-9_. -]+; do\n(?:    [^\n]*\n)+  done\n' "")
				$c | update command [$c.command.0 "-c" $script]
			} else { $c }
		}
	}
}

# The engine's objects, with its declared patches undone and its additions dropped, are upstream's.
# `rehomed`, where the release is a preview and the App's namespace is its name (upstream before 1.29 names the Node's in the fixtures' App, and the fixtures no longer do): the engine moved upstream's
# objects from the App's namespace (`from`) to the release's (`to`), keeping every name (node.cue's #Manifests `rehome`), which is undone here as a declared patch, the Namespace's name included.
def undeclared [own: list, rehomed: record = {}, upstream: list = []]: list -> list {
	$in
		| each {|o|
			if ($rehomed | is-empty) { $o } else if $o.kind == "Namespace" and $o.metadata.name == $rehomed.to { $o | update metadata.name $rehomed.from } else if ($o.metadata | get -o namespace) == $rehomed.to { $o | update metadata.namespace $rehomed.from } else { $o }
		}
		# the rewrite of the `.<app>.svc` addresses and `kubernetes.io/metadata.name` selectors (node.cue's #Reref) is undone the same way
		| each {|o| if ($rehomed | is-empty) { $o } else { $o | to json --raw | str replace --all $".($rehomed.to).svc" $".($rehomed.from).svc" | str replace --all $"\"kubernetes.io/metadata.name\":\"($rehomed.to)\"" $"\"kubernetes.io/metadata.name\":\"($rehomed.from)\"" | from json } }
		| where {|o| $o.kind not-in $own_kinds and not ($o.kind == "NetworkPolicy" and ($o.metadata.name | str ends-with "-tenant-egress")) and not ($o.kind == "Configuration" and ($o.metadata.name | str ends-with "-caddy-invoke-only")) }
		| each {|o|
			match $o.kind {
				"Namespace" => ($o | update metadata.labels {|x| $x.metadata.labels | reject -o "pronto.dev/release" "pronto.dev/preview" } | if ($in.metadata.labels | is-empty) { $in | reject metadata.labels } else { $in })
				"Cluster" => ($o | reject -o spec.plugins)
				# the door's own Dapr configuration is the engine's (declared patch): upstream points it at the shared one
				"Deployment" if ($o.metadata.name | str ends-with "-caddy") => (restore-door-upstreams (restore-shared-dapr (restore-startup (restore-dapr-probes $o))) $own ($upstream | where {|u| $u.kind == "Deployment" and $u.metadata.name == $o.metadata.name } | get -o 0))
				# every Deployment in the mesh carries the engine's looser Dapr sidecar probes (declared addition): upstream's leave Dapr's own
				"Deployment" => (restore-startup (restore-dapr-probes $o))
				# the initdb Job waits for the database (declared patch): upstream's script runs at once
				"Job" if ($o.metadata.name | str ends-with "-initdb") => (restore-initdb-wait $o)
				# the migrate and airlock-upgrade Jobs wait for the database in an init container (declared patch): upstream's run their entrypoint at once
				"Job" if ($o.metadata.name | str ends-with "-migrate") or ($o.metadata.name | str ends-with "-airlock-upgrade") => (restore-job-wait $o)
				_ => $o
			}
		}
}

# What a fixture's tunings (node.cue's #Tune) changed, and only that, taken out of both sides of a comparison: the
# replicas of the Deployments it scales, the resources of the containers it names, the Cluster's instances, volume size,
# synchronous replication, stop and update settings, the parameters it names (and the WAL cap the volume gives), the roles
# of its logins, and the generator and Secret of each login. Everything else of upstream's must come through as it is.
# An app that sets none is compared whole.
def without-tunings [app: string, t: record]: list -> list {
	let dashed = ($t.logins | each {|l| $l | str replace -a "_" "-" })
	let params = ($t.parameters | append max_slot_wal_keep_size)
	let own = ($t.own? | default [])
	$in
		| where {|o| not ($o.kind in [Password ExternalSecret] and ($dashed | any {|d| $o.metadata.name ends-with $"($app)-($d)-password" or $o.metadata.name ends-with $"($app)-($d)-db" })) }
		| where {|o| not (own-write $"($o.kind)/($o.metadata.name)" $own $app) }
		| each {|o|
			match $o.kind {
				"Deployment" => {
					let scaled = ($o.metadata.name | str replace $"($app)-" "") in $t.replicas
					let d = (if $scaled { $o | reject -o spec.replicas } else { $o })
					$d | update spec.template.spec.containers {|x| $x.spec.template.spec.containers | each {|c| (if $c.name in $t.resources { $c | reject -o resources } else { $c }) | strip-env ($t.env? | default {} | get -o $c.name | default []) } }
				}
				"Cluster" => {
					let c = ($o | reject -o spec.instances spec.storage.size spec.postgresql.synchronous spec.primaryUpdateStrategy spec.primaryUpdateMethod spec.replicationSlots spec.enablePDB spec.smartShutdownTimeout spec.stopDelay spec.switchoverDelay spec.resources)
					let c = ($c | update spec.postgresql.parameters {|x| $x.spec.postgresql.parameters | reject -o ...$params })
					$c | update spec.managed.roles {|x| $x.spec.managed.roles | where {|r| $r.name not-in $t.logins } }
				}
				_ => $o
			}
		}
}

# A container without the variables a release's componentEnv adds, and without `env` if they were all it had.
def strip-env [names: list<string>]: record -> record {
	if ($in.env? | is-empty) or ($names | is-empty) { return $in }
	let c = $in
	let kept = ($c.env | where {|e| $e.name not-in $names })
	if ($kept | is-empty) { $c | reject env } else { $c | update env $kept }
}

# The images a release would have pushed, as a CUE file: the engine refuses an image that is not pinned by digest.
def pushed-cue [fx: record]: nothing -> string {
	let digest = ("a" | fill -c "a" -w 64)
	$"package ($fx.package? | default $fx.name)\nApp: image: pushed: {\n" + ($fx.build | append ($fx.tuned?.images? | default []) | each {|s| $"\t\"($s)\": {tag: \"latest\", digest: \"sha256:($digest)\"}\n" } | str join "") + "}\n"
}

# PRONTO-3695 (dapr#10371, #Tune): the engine renders every Dapr Resiliency with an empty spec, whatever the app tunes; the policies and targets are taken out of both sides, the rest of the object still compares.
def without-resiliency-policy []: list -> list {
	$in | each {|o|
		if ($o.kind? == "Resiliency" and $o.apiVersion? == "dapr.io/v1alpha1") { $o | upsert spec {policies: {}, targets: {}} } else { $o }
	}
}

# Every Deployment without crud's PGRST_DB_POOL, which the engine adds of its own from crudPool (node.cue, PRONTO-3734): upstream's render sets none, so it comes out of both sides, for every fixture whether it is tuned or not.
def without-crud-pool []: list -> list {
	$in | each {|o|
		if $o.kind == "Deployment" { $o | update spec.template.spec.containers {|x| $x.spec.template.spec.containers | each {|c| if $c.name == "crud" { $c | strip-env [PGRST_DB_POOL] } else { $c } } } } else { $o }
	}
}

# Every Deployment's readiness and liveness probes without their timing (period, timeout, threshold, and a liveness probe's grace), which the engine tunes (node.cue's Release.probes, PRONTO-4900: a timeout raised, a missing
# period or threshold filled, tests/scale_database.cue holds the numbers): out of both sides, for every fixture. Their handler and every other field of them still come through as upstream's.
def without-probe-timing []: list -> list {
	$in | each {|o|
		if $o.kind == "Deployment" { $o | update spec.template.spec.containers {|x| $x.spec.template.spec.containers | each {|c|
			["readinessProbe" "livenessProbe"] | reduce -f $c {|k, acc| if ($acc | get -o $k) == null { $acc } else { $acc | update $k ($acc | get $k | reject -o periodSeconds timeoutSeconds failureThreshold terminationGracePeriodSeconds) } }
		} } } else { $o }
	}
}

# Apply the declared drain to upstream's fixtures, including the runtime's longer pod grace.
def with-dapr-drain []: list -> list {
	$in | each {|o|
		let ann = ($o | get -o spec.template.metadata.annotations)
		if $o.kind != "Deployment" or ($ann | get -o "dapr.io/enabled") != "true" or ($ann | get -o "dapr.io/app-port") == null { return $o }
		$o | update spec.template.metadata.annotations ($ann | merge {"dapr.io/block-shutdown-duration": "30s", "dapr.io/graceful-shutdown-seconds": "5"})
			| upsert spec.template.spec.terminationGracePeriodSeconds ([51 ($o | get -o spec.template.spec.terminationGracePeriodSeconds | default 0)] | math max)
			| update spec.template.spec.containers {|x| $x.spec.template.spec.containers | each {|c| $c | upsert lifecycle.preStop.sleep.seconds 36 } }
	}
}

def test_objects_change_only_as_declared [fx: record] {
	print $"test ($fx.name): the engine's objects are upstream's, but for its declared patches and additions..."
	for variant in [
		""
		# a fixture that states its own database.backup is not given a second one
		(if ($fx.tuned?.backed? | default false) { "Node: {tenant: {egress: [{ports: [{port: 443}]}]}}\n" } else { "Node: {backups: {bucket: \"bkt\", path: \"p\"}, tenant: {egress: [{ports: [{port: 443}]}]}}\n" })
		"Node: {preview: \"rc\"}\n"
	] {
		let w = (sandbox $fx)
		pushed-cue $fx | save -f ($w.app | path join pushed.cue)
		if ($variant | is-not-empty) { $"package ($fx.package? | default $fx.name)\n($variant)" | save -f ($w.app | path join variant.cue) }
		let tags = if ($variant | str contains "preview") { [-t preview=rc] } else { [] }
		let r = (in-world $w -c $"cd '($w.app)'; ^cue export -e '{engine: nodeManifests, upstream: upstreamObjects}' --out json ...($tags | to nuon) . | print")
		# the export wants the hosts the variant names: the preview has its own
		assert equal $r.exit_code 0 $"($variant)\n($r.stderr)"
		let both = ($r.stdout | from json)
		let tuned = ($fx.tuned? | default false)
		# the rc preview's objects are in `<app>-rc`, upstream's in the App's namespace (the App no longer names the Node's)
		let rehomed = if ($variant | str contains "preview") { {from: $fx.name, to: $"($fx.name)-rc"} } else { {} }
		let engine = ($both.engine | undeclared ($fx.tuned?.own? | default []) $rehomed $both.upstream)
		let upstream = $both.upstream
		let mine = (if $tuned != false { $engine | without-tunings $fx.name $tuned } else { $engine })
		let theirs = (if $tuned != false { $upstream | without-tunings $fx.name $tuned } else { $upstream })
		# a preview yields to production (declared patch): its PriorityClass and CPU are the engine's
		let mine = (if ($rehomed | is-empty) { $mine } else { $mine | without-preview-yield })
		let theirs = (if ($rehomed | is-empty) { $theirs } else { $theirs | without-preview-yield })
		let mine = ($mine | without-crud-pool | without-probe-timing | without-resiliency-policy)
		let theirs = ($theirs | without-crud-pool | without-probe-timing | without-resiliency-policy | with-dapr-drain)
		assert-contract $mine $theirs $"($fx.name) variant ($variant | str trim): "
		if $tuned != false and ($tuned.scaled? | default false) {
			# the tunings themselves: the numbers the fixture's release.cue names, in production and in the preview
			let crud = ($both.engine | where {|o| $o.kind == "Deployment" and $o.metadata.name == $"($fx.name)-crud" } | first)
			let db = ($both.engine | where kind == Cluster | first)
			assert equal $crud.spec.replicas (if ($variant | str contains "preview") { 2 } else { 3 }) "crud's replicas"
			assert equal $db.spec.instances 3 "the database's instances"
			let up_db = ($upstream | where kind == Cluster | first)
			assert equal ($db.spec.managed.roles | get name) (($up_db.spec.managed.roles | get name) | append $tuned.logins) "upstream's roles come through, the logins are added"
			assert equal ($db.spec.postgresql.parameters | reject -o ...$tuned.parameters max_slot_wal_keep_size) ($up_db.spec.postgresql.parameters | reject -o ...$tuned.parameters max_slot_wal_keep_size) "upstream's parameters come through but the ones named"
			assert equal ($db.spec.postgresql.parameters.max_connections) "200" "the app's parameter wins"
			assert equal ($engine | where kind == Deployment | where {|o| $o.metadata.name == $"($fx.name)-electric" } | first | get spec.replicas) 1 "Electric stays at one"
		}
		# the app's own services, the blob plane and the metrics export: each a Deployment, in the mesh with the shared Configuration
		let svcs = (if $tuned != false { $tuned.own? | default [] } else { [] })
		if ($svcs | is-not-empty) {
			let deployments = ($both.engine | where kind == Deployment)
			for s in ($svcs | append (if ($tuned.plane? | default false) { [rclone-s3 imgproxy metrics-export] } else { [] })) {
				assert (($deployments | where {|o| $o.metadata.name == $"($fx.name)-($s)" } | length) == 1) $"the service ($s) is one Deployment"
			}
			let first_service = ($deployments | where {|o| $o.metadata.name == $"($fx.name)-($svcs | first)" } | first)
			assert equal ($first_service.spec.template.metadata.annotations | get "dapr.io/config") $"($fx.name)-dapr-config"
			# PRONTO-3841: a clock is one Deployment of one pod, never a CronJob
			assert equal ($both.engine | where kind == CronJob | length) 0
			assert equal ($deployments | where {|o| $o.metadata.name | str ends-with "-clock" } | get metadata.name | sort) ($tuned.clocks? | default [] | each {|c| $"($fx.name)-($c)-clock" } | sort)
			if "ticker" in $svcs {
				assert equal ($deployments | where {|o| $o.metadata.name == $"($fx.name)-ticker" } | first | get spec.strategy.type) "Recreate"
			}
		}
		# the door's Dapr configuration: its own, invocation alone allowed; every other Deployment keeps the shared one
		let own = ($both.engine | where {|o| $o.kind == "Configuration" and ($o.metadata.name | str ends-with "-caddy-invoke-only") })
		assert equal ($own | length) 1 "one Configuration for the door"
		assert equal ($own.0.spec.api.allowed | each {|a| $"($a.name) ($a.version) ($a.protocol)" }) ["invoke v1.0 http" "invoke v1.0 grpc"]
		let caddy = ($both.engine | where {|o| $o.kind == "Deployment" and ($o.metadata.name | str ends-with "-caddy") })
		assert equal ($caddy | length) 1 "the door's Deployment"
		assert equal ($caddy.0.spec.template.metadata.annotations | get "dapr.io/config") $own.0.metadata.name
		let others = ($both.engine | where {|o| $o.kind == "Deployment" and not ($o.metadata.name | str ends-with "-caddy") } | each {|o| $o.spec.template.metadata | get -o annotations | default {} | get -o "dapr.io/config" } | uniq)
		assert (not ($own.0.metadata.name in $others)) "crud, auth and the rest keep the shared configuration"
		if ($variant | str contains "tenant") {
			let added = ($both.engine | where kind in $own_kinds | get kind | sort)
			assert equal $added [LimitRange ObjectStore ResourceQuota ScheduledBackup]
		}
		rm -rf $w.dir
	}
}

def test_data_and_order_match_upstreams_main [fx: record] {
	print $"test ($fx.name): the engine's release data and kubectl order are those of upstream's `main -e gke`..."
	# Upstream's main, over the fakes.
	let up = (sandbox $fx --deployment gcp)
	# 1.29 on, upstream's release is told the deployment's name, which the app's deploymentNames (.pronto/cluster.json) holds for the deployment it runs as
	let named = if (has-named-release) { [--name $fx.name] } else { [] }
	let r = (in-world $up ((runtime-dir) | path join k8s release.nu) --app $up.app -e gke ...$named)
	assert equal $r.exit_code 0 $"($r.stdout | lines | last 20 | str join (char nl))\n($r.stderr)"
	# The data it handed CUE last: the roles and the pushed images, two JSON files of one call.
	let calls = (ls ($up.dir | path join rec) | where type == dir | get name | sort-by {|n| $n | path basename | into int })
	let last = ($calls | where {|c| (ls $c | where name =~ '\.json$' | length) >= 2 } | last)
	let upstream_data = (ls $last | where name =~ '\.json$' | get name | each {|f| open $f } | reduce {|it, acc| $acc | merge deep $it })
	# The engine, over a second world, with the digests the fake docker gave (a hash of the repository).
	let en = (sandbox $fx --deployment k8s)
	let registry = "127.0.0.1:5000"
	let pushed = ($fx.build | append ($fx.tuned?.images? | default []) | each {|s|
		[$s {tag: (if $s == "database" { "17" } else { "latest" }), digest: $"sha256:(($"($registry)/($fx.name)-($s)") | hash sha256)"}]
	} | into record)
	let script = $"use ($engine_dir | path join render.nu); use ($engine_dir | path join runtime.nu); use ($release_nu) [release-app]; let app_info = \(runtime resolve-app '($en.app)'\); let node = \(render node-config $app_info.cue_path ''\); let meta = \(render app-meta $app_info.cue_path ''\); let compose = \(render compose-config $app_info.dir\); let facts = \(render facts $app_info.dir\); let pushed = ($pushed | to nuon); use ($release_nu) [preflight]; let fwd = {api: 1, buildkit: 2, registry: 3}; preflight $app_info $node $fwd --check | ignore; render release-data $app_info.dir $compose $facts $pushed 'https://contract.example.test' --name $node.name | save -f ($en.dir | path join data.json); release-app $app_info $node $meta $compose $facts [] $pushed"
	let e = (in-world $en -c $script)
	assert equal $e.exit_code 0 $"($e.stdout | lines | last 20 | str join (char nl))\n($e.stderr)"
	# 2. data
	# the images of the engine's own services are not upstream's to push: the rest of the data is compared
	let mine = (open ($en.dir | path join data.json) | update App.image.pushed {|d| $d.App.image.pushed | reject -o ...($fx.tuned?.images? | default []) })
	# 1.28 on, the data names the deployment the release runs as: upstream's gke runs gcp's section, the engine k8s's, the same one otherwise
	let upstream_data = if (has-deployments) {
		assert equal $upstream_data.App.auth.deployment.name "gcp"
		assert equal $mine.App.auth.deployment.name "k8s"
		$upstream_data | update App.auth.deployment.name "k8s"
	} else { $upstream_data }
	# 1.34 on, an app that declares flags has compose's dev deployment on migrate, which each release replaces with the one it runs as: upstream's gke gcp's, the engine k8s's
	let upstream_data = if ($fx.flags? | default false) {
		assert equal $upstream_data.App.migrate.env.PRONTO_DEPLOYMENT "gcp"
		assert equal $mine.App.migrate.env.PRONTO_DEPLOYMENT "k8s"
		$upstream_data | update App.migrate.env.PRONTO_DEPLOYMENT "k8s"
	} else { $upstream_data }
	# 1.66 on, upstream states an empty image.pullSecret, its schema's default: the engine names none
	let upstream_data = if ($upstream_data | get -o App.image.pullSecret) == "" { $upstream_data | reject App.image.pullSecret } else { $upstream_data }
	assert-contract $mine $upstream_data $"($fx.name): "
	# 3. order, but for the engine's own Namespace and record
	let want = (writes $up)
	let got = (writes $en ($fx.tuned?.logins? | default []) ($fx.tuned?.own? | default []) $fx.name)
	assert (($want | length) > 10) "upstream applied something"
	# what the engine adds for its own services is written: the token, and each Deployment rolled out
	let svcs = ($fx.tuned?.own? | default [])
	if ($svcs | is-not-empty) {
		let all = (writes $en ($fx.tuned.logins) [] $fx.name)
		assert ($"apply Secret/($fx.name)-service-token" in $all) "the service token is applied"
		for s in ($svcs | append (if ($fx.tuned.plane? | default false) { [rclone-s3 imgproxy metrics-export] } else { [] })) {
			assert ($"rollout deployment/($fx.name)-($s)" in $all) $"($s) is rolled out"
		}
	}
	print $"  ($want | length) writes and ((open ($en.dir | path join data.json) | columns | length)) data fields compared"
	assert equal $got $want
	# 4b is declared and idle: an app without a clusterPart leaves the cluster-part resources alone, in a read as in a write
	let touched = (open --raw ($en.state | path join calls.jsonl) | lines | each {|l| $l | from json } | where {|c| $c.args | any {|a| $cluster_part_resources | any {|r| $a | str starts-with $r } } })
	assert equal ($touched | length) 0 $"an app without a cluster part touched cluster-scoped resources: ($touched | each {|c| $c.args | str join ' ' } | str join '; ')"
	rm -rf $up.dir $en.dir
}
