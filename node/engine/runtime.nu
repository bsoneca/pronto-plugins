# runtime.nu: what the node release engine takes from the pronto runtime the app pins (upstream
# bonisoft3/pronto, installed by mise as github:bonisoft3/pronto): its directory, resolve-app, and the
# seven helpers of its k8s release that the engine calls rather than copies, so the release data it hands
# the schema is upstream's own. Six are pure (a record in, a record out); register-clients is not: it runs
# upstream's identity/register.ts (deno), which writes to an issuer for a provider whose client id is "origin":
#
#   runtime-services, auth-provider-environment, release-tree, roles-reconciled   k8s/release.nu
#   run-job, register-clients                                                      k8s/release.nu
#   fresh-schema-runtime                                                           release-schema.nu
#
# Each runs in a nushell of its own that `use`s it by name, so a pin that renames or drops one fails
# there, at its first call, naming it; the contract test (contract_test.nu) fails on a change of what
# one answers. That list is the whole nushell dependency on upstream.

use scratch.nu

# Where each export lives, from the runtime's root.
const exports = {
	runtime-services: "k8s/release.nu"
	read-config: "k8s/release.nu"
	release-deployment: "k8s/release.nu"
	registered-clients: "k8s/release.nu"
	auth-provider-environment: "k8s/release.nu"
	release-tree: "k8s/release.nu"
	roles-reconciled: "k8s/release.nu"
	run-job: "k8s/release.nu"
	rollouts: "k8s/release.nu"
	register-clients: "k8s/release.nu"
	fresh-schema-runtime: "release-schema.nu"
}

# The pronto runtimes (the tool an app's mise pins, which lags the module its CUE pins by a release) this
# engine runs under. The last is the module contract_test.nu renders with; its runtime is the tool that
# module's distribution config names, and the test holds that its release.nu and release-schema.nu are
# the module's. 1.5.0, 1.5.1 and 1.6.0 carry the same two files. A release under another runtime is refused
# in its preflight, so a pin moves here first.
# 1.10.0 is the tool module v1.10.1 names, and 1.10.1 the tool an app's mise may pin beside it (the two carry the same files).
# 1.11.0 is the tool module v1.11.1 names, and 1.11.1 the tool an app's mise may pin beside it (k8s/release.nu and release-schema.nu are the same files as 1.10.1's).
# 1.14.0 is the tool module v1.14.1 names, and 1.14.1 the tool an app's mise may pin beside it (the contract test holds its release.nu and release-schema.nu against the engine).
# 1.15.0 is the tool module v1.15.1 names (module x.y.1 names x.y.0), and 1.15.1 the tool an app's mise may pin beside it. Module v1.15.0
# names 1.14.0, so it can never pass the contract test's module/runtime file check: apps pin v1.15.1.
# 1.16.0 is the tool module v1.16.1 names, and 1.16.1 the tool an app's mise may pin beside it (k8s/release.nu and release-schema.nu are the same files
# as 1.15.x's). Module v1.16.0 names 1.15.0, so apps pin v1.16.1.
# 1.17.0 is the tool module v1.17.1 names, and 1.17.1 the tool an app's mise may pin beside it (k8s/ is unchanged since 1.16.1: release.nu and release-schema.nu are the same files).
# Module v1.17.0 names 1.16.0, so apps pin v1.17.1.
# 1.18.0 is the tool module v1.18.1 names, and 1.18.1 the tool an app's mise may pin beside it (k8s/, release.nu and release-schema.nu are
# unchanged since 1.17.1: the contract test holds the module's against the engine). Module v1.18.0 names 1.17.0, so apps pin v1.18.1.
# 1.19.8 is the tool module v1.19.9 names, and 1.19.9 the tool an app's mise may pin beside it (k8s/, release.nu and release-schema.nu are
# unchanged since 1.18.1: the contract test holds the module's against the engine). Module v1.19.8 names 1.19.7, so apps pin v1.19.9.
# 1.20.0 is the tool module v1.20.1 names, and 1.20.1 the tool an app's mise may pin beside it. Upstream's k8s/ moved from 1.19.9 (events and the lake writer, realm subdomains,
# a simulated environment, `rollouts`, `migrate-env`, `release-refusals`). The engine follows `release-refusals` and `migrate-env`, and releases an app that runs events (vector and the lake writer),
# waiting on both as upstream's `rollouts` says (the engine calls it); a pin below 1.20 has neither in its render, so the app is refused. The contract test checks the engine's data, objects and order against upstream's on its fixtures (the events fixture is held under CONTRACT_PIN 1.34.1), which render with the newest pin's schema.
# 1.21.0 is the tool module v1.21.1 names (module x.y.1 names x.y.0), and 1.21.1 the tool an app's mise may pin beside it; k8s/ is unchanged since 1.20.0, which added the release-data
# fields `database.applied` and `realms` (render.nu sends them from 1.20 on; the fixtures run neither). 1.19.8 stays validated for the apps that have not moved.
# 1.22.0 to 1.27.1: upstream's k8s/release.nu and release-schema.nu are byte for byte 1.21.1's (1.25 changed k8s/schema's SQL alone), so they are validated as 1.21.1 is.
# 1.28.0 to 1.28.3 moved the release: the deployment (config.json, PRONTO_DEPLOYMENT) names the auth service's providers, so `auth-provider-environment` takes the deployment's record
# where it took the providers' names, answers `providers` and `broker` beside the settings, `register-clients` takes the broker, and the release data carries `auth.deployment` (and `auth.env`,
# `auth.secrets`). The engine follows both shapes (`has-deployments` below); the contract test holds each against its upstream (CONTRACT_PIN).
# 1.29.0 to 1.31.2: only v1.29.0 changed k8s/ (release.nu and release-schema.nu are byte for byte v1.29.0's from there to 1.31.2). Upstream's release is told the deployment's name (`--name`, which
# `#ReleaseSpec.namespace` is then always: a preview's or a tenant's namespace can no longer be the App's), and the release data carries `App.name`. The engine follows it (`has-named-release`
# below): it sends `App.name` and moves upstream's objects from the App's namespace to the release's (node.cue's #Manifests), never calling upstream's `named-as`. Module v1.29.0 names tool 1.28.2,
# whose k8s/release.nu is the old one: never pin module v1.29.0 (the contract test's module/runtime check fails it). Module v1.31.2 names tool 1.31.1.
# 1.32.0 to 1.32.1: k8s/ changed again, and the engine needs nothing for it. Upstream renamed its airlock "stand-ins" to "simulators" (`airlock-services`' `standIns` is `simulators`, `stand-in-bridges` and
# `stand-in-env` are `simulator-bridges` and `simulator-env`, k8s/testdata/stand-ins is simulators): the engine calls none of them and the dev tier's bridges never reach a node's release. `#BuildManifests` takes
# its gateway host from the new `#GatewayAddress` (the same `<name>.<domainSuffix>` or `gateway.host`, which the engine's objects still leave alone), and the initdb Job's script now builds the replay list before the
# `pronto initdb` marker and runs it through `pronto_generated_set` (initdb/scripts.cue: a digest of every initdb input, kept in `_pronto_initdb.bundle`, so unchanged generated SQL is skipped) on a built database and
# records it on a fresh one. The text the engine's #TuneInitdb goes before (`  exit 0\nfi\nsource /usr/local/bin/docker-entrypoint.sh`) and a tenant's roles step goes in place of
# (`docker_process_init_files /docker-entrypoint-initdb.d/*`) is still there, so the raw migrations still replay just before the exit, after the generated set. Module v1.32.0 names tool 1.31.1 (the old k8s/): pin module
# v1.32.1, which names tool 1.32.0. The tool's contract test runs it (CONTRACT_PIN=1.32.1). One thing is the engine's to hold: upstream's verify@k8s reads the k8s deployment's own `domain` (config.json;
# deployments.cue refuses a k8s deployment without one), not meta.domain, and probes it, so `refuse` (release.nu) fails a production or tenant release whose deployment's `domain` is not the host the release serves (Node.host: hosts.production, or the tenant's)
# (`deployment-domain` below); otherwise cd's verify would pass against a host the release did not serve.
# 1.34.0 to 1.34.1 (checked: module v1.34.1, tool 1.34.0, whose k8s/ are the same files; 1.33.x was not checked and is not pinned): upstream's release replaces the migrate service's PRONTO_DEPLOYMENT, which compose gives an app
# that declares flags as "dev" (`migrate-env`'s second argument is the deployment released), and the engine does the same (render.nu's release-data, for every pin: the Job reads the flags' defaults of the deployment it runs as); the
# contract test's flagged fixture holds it. The airlock's ledger upgrade is no longer a Job of its own (`airlock-upgrade` is gone from k8s/, which the engine refuses an airlock for anyway), initdb's replay list takes the
# extensions, functions and validations files too (the text the engine's #TuneInitdb goes before is unchanged), and a Job's name past 63 characters is refused by upstream's schema. Module v1.34.0 names tool 1.33.0, which was not checked: never pin it, pin v1.34.1, which names tool 1.34.0 (the `1.34.0` entry below is that tool; `1.34.1` the module and the tool an app's mise may pin beside it).
# 1.36.0 to 1.36.1 (checked: module v1.36.1, tool 1.36.0, whose k8s/ are the same files as the module's; module v1.36.0 names tool 1.35.0 and 1.35.x was not checked: never pin them, pin v1.36.1). Upstream's k8s/ between v1.34.1 and v1.36.1:
# (1) `#Verbatim` (k8s/schema/k8s.cue) doubles every `$` of the initdb Job's script, and of the airlock's daprd command, so the kubelet's `$$` to `$` hands bash the script as written (bonisoft3/pronto#31, which the engine's #TuneInitdb
# had patched since 1.32): from 1.36 upstream's script arrives doubled, which #TuneInitdb reads as already doubled (no lone `$`), undoubles, tunes and doubles once; the contract test compares a doubled upstream with the engine's doubled output as it is.
# (2) the initdb script's replay list reads the applied names as `case ' ... '` filtered to `NNN_name.sql` files, and its timer-interpreter guard is gone: the text #TuneInitdb goes before (`exit 0` / `source docker-entrypoint.sh`, `docker_process_init_files`) is unchanged.
# (3) `runtime-services` takes the app's facts and leaves out `hostOnlyServices`, and any compose service with `scale: 0`: the engine passes its facts from 1.36 (`has-host-only-services`), so a release runs the same services upstream's does.
# (4) the airlock's daprd is doubled too (the engine refuses an airlock). Nothing else of k8s/ changed (release.nu's other exports, release-schema.nu and the Jobs' names are the same).
# 1.36.1 to 1.37.1 (checked: module v1.37.1, tool 1.37.0; module v1.37.0 names tool 1.36.0, whose auth-provider-environment drops the two new variables: never pin it, pin v1.37.1): upstream's k8s/ changed in two lines. `auth-provider-environment` (release.nu) now also hands the auth service `AUTH_ACCOUNTS_ONLY` and `AUTH_ADMISSION`
# when the app's environment has them (the engine calls it; an app with guests and no admission has neither), and schema/release.cue's `auth.env` pattern accepts both. Nothing else of k8s/ changed.
# 1.37.1 to 1.38.1 (checked: module v1.38.1, tool 1.38.0): upstream's k8s/ is unchanged, so the engine's contract holds as it is.
# 1.38.1 to 1.48.1 (checked: module v1.48.1, tool 1.48.0; 1.39 to 1.47 were not checked: never pin them): upstream's k8s/ changed in two places the engine
# takes as they are. `auth-provider-environment` refuses a compose auth service that sets AUTH_PASSKEYS (the passkeys mode is the deployment's, as
# OIDC_PROVIDERS already was): a generated 1.48 app sets neither. #BuildManifests runs RisingWave standalone, its state on an emptyDir; no app runs it.
# 1.48.1 to 1.52.1 (checked: module v1.52.1, tool 1.52.0; 1.49 to 1.51 were not checked: never pin them): upstream's k8s/ changed in one line the engine
# takes as it is: the database's initdb replay also runs 800_schedule.sql and 801_schedule_seed.sql when an image carries them.
# 1.52.1 to 1.54.1 (checked: module v1.54.1, tool 1.54.0; 1.53 was not checked: never pin it): upstream's k8s/ did not change.
# 1.54.1 to 1.62.1 (checked: module v1.62.1, tool 1.62.0; 1.55 to 1.61 were not checked: never pin them. Module v1.62.0 names tool 1.61.0: never pin it either, pin v1.62.1): upstream's k8s/ did not change, but the images did.
# (1) mecha 0.78's database stage ends in `RUN install -d -o 999 -g 999 -m 0700 /postgresql-data`, which `database-base` (render.nu) reads as nothing; without that the primary would run the app's full image and roll on every change of its SQL.
# (2) The images a release builds name a non-root USER, where 1.54's named none (the database 999, auth 1993, crud 1000, caddy, electric and the served files 65534), so a volume an older image wrote as root must be checked before an app moves.
# (3) A row machine's SQL mints its ids with the new `machine_uuid()`, so an app whose released migration holds a machine with a timer or an invocation needs a migration of its own.
# 1.62.1 to 1.66.1 (checked: module v1.66.1, tool 1.66.0; 1.63 to 1.65 were not checked: never pin them. Module v1.66.0 names tool 1.65.2: never pin it either, pin v1.66.1): upstream's k8s/ changed in what the engine takes as it is, but for (1).
# (1) Upstream's schema Jobs and its auth Deployment wait for the database in an init container of their own, named `wait-database` as the engine's was: the engine adds none to a Job that has one (node.cue's #TuneJobWait), since a pod with two of one name is refused.
# (2) The mesh's Resiliency states no timeouts any more, which the engine already emptied (dapr#10371), and every meshed pod carries a digest of it (`pronto.dev/resiliency-digest`), so the first release on 1.66 rolls them all.
# (3) `image.pullSecret` and `pushed.<service>.repository` are new and optional: the engine sets neither. The local environment `kind` is now `k3d`: the engine renders neither.
export const validated_pins = ["1.5.0", "1.5.1", "1.6.0", "1.7.0", "1.10.0", "1.10.1", "1.11.0", "1.11.1", "1.14.0", "1.14.1", "1.15.0", "1.15.1", "1.16.0", "1.16.1", "1.17.0", "1.17.1", "1.18.0", "1.18.1", "1.19.8", "1.19.9", "1.20.0", "1.20.1", "1.21.0", "1.21.1", "1.22.0", "1.22.1", "1.23.0", "1.23.1", "1.24.0", "1.24.1", "1.25.0", "1.25.1", "1.26.0", "1.26.1", "1.27.0", "1.27.1", "1.28.0", "1.28.1", "1.28.2", "1.28.3", "1.29.0", "1.29.1", "1.30.0", "1.31.0", "1.31.1", "1.31.2", "1.32.0", "1.32.1", "1.34.0", "1.34.1", "1.36.0", "1.36.1", "1.37.0", "1.37.1", "1.38.0", "1.38.1", "1.48.0", "1.48.1", "1.52.0", "1.52.1", "1.54.0", "1.54.1", "1.62.0", "1.62.1", "1.66.0", "1.66.1"]

# The pronto runtime's directory: PRONTO_RUNTIME (the app's release rule sets it from mise), else mise's.
export def dir []: nothing -> string {
	let d = ($env.PRONTO_RUNTIME? | default "")
	if ($d | is-empty) {
		let found = (do { ^mise where github:bonisoft3/pronto } | complete)
		if $found.exit_code != 0 { error make {msg: "node: no pronto runtime: PRONTO_RUNTIME is unset and mise has no github:bonisoft3/pronto here"} }
		return ($found.stdout | str trim)
	}
	$d
}

# The runtime's version, as mise installed it (the directory's name), for the release's record.
export def version []: nothing -> string { dir | path basename }

export def resolve-app [app_arg?: string]: nothing -> record {
	let dir = if ($app_arg | is-empty) {
		$env.PWD
	} else if ($app_arg | path join "release.cue" | path exists) {
		$app_arg | path expand
	} else {
		# By name, inside the monorepo.
		git rev-parse --show-toplevel | str trim | path join "apps" $app_arg
	}
	let cue_path = ($dir | path join "release.cue")
	if not ($cue_path | path exists) {
		error make {msg: $"No release.cue for ($app_arg | default $env.PWD): run from an app directory or pass --app"}
	}
	{name: ($dir | path basename), cue_path: $cue_path, dir: $dir}
}

# A call of one of the six: `body` is nushell that reads the JSON payload as $p and writes JSON.
def call [fn: string, body: string, payload: any]: nothing -> any {
	let file = ($exports | get -o $fn)
	if $file == null { error make {msg: $"node: ($fn) is not among the upstream exports the engine imports"} }
	let f = (mktemp --tmpdir-path (scratch temp-dir) node-upstream.XXXXXX | str trim)
	$payload | to json | save -f $f
	let script = $"use '((dir) | path join $file)' [($fn)]; let p = \(open --raw '($f)' | from json\); ($body)"
	let r = (^$nu.current-exe --no-config-file -c $script | complete)
	rm -f $f
	if $r.exit_code != 0 { error make {msg: $"upstream ($fn) failed: ($r.stderr | str trim)"} }
	$r
}

# upstream's runtime-services: the services of the compose project the release runs, with their environment.
# From 1.36 upstream's takes the app's facts (`.pronto/cluster.json`) as a second argument and leaves out the services they name as `hostOnlyServices` (a service with `scale: 0` is left out from the compose alone).
export def runtime-services [compose: record, facts: record = {}]: nothing -> record {
	if (has-host-only-services) {
		(call runtime-services 'runtime-services $p.compose $p.facts | to json' {compose: $compose, facts: $facts}).stdout | from json
	} else {
		(call runtime-services 'runtime-services $p | to json' $compose).stdout | from json
	}
}

# Whether the runtime is 1.36 or later: its `runtime-services` takes the app's facts, whose `hostOnlyServices` it leaves out.
export def has-host-only-services []: nothing -> bool {
	let v = (version | parse -r '^(?<major>\d+)\.(?<minor>\d+)')
	if ($v | is-empty) { return true }
	(($v.0.major | into int) * 1000 + ($v.0.minor | into int)) >= 1036
}

# upstream's auth-provider-environment: the OIDC settings, secrets and their digest of the auth service's environment.
# From 1.10 upstream's second argument is the list of provider names the program offers; before, the record of
# each provider's release settings; from 1.28 the release's deployment (`deployment` below): its section names the providers
# (`release-providers` of render.nu hands the shape the runtime reads).
export def auth-provider-environment [environment: record, release_providers: any]: nothing -> record {
	(call auth-provider-environment 'auth-provider-environment $p.environment $p.providers | to json' {environment: $environment, providers: $release_providers}).stdout | from json
}

# The expression that reads the providers the program offers, when the runtime has it (1.10 on): else null.
export def program-providers-expr []: nothing -> any {
	let r = (^$nu.current-exe --no-config-file -c $"use '((dir) | path join k8s release.nu)' [PROGRAM_PROVIDERS]; print $PROGRAM_PROVIDERS" | complete)
	if $r.exit_code == 0 { $r.stdout | str trim } else { null }
}

# upstream's rollouts (1.20 on): the Deployments a release waits on, `meshed` (each beside its Dapr sidecar) and `bare` (the lake writer, which only vector dials).
export def rollouts [runtime_names: list<string>, has_render: bool, has_events: bool]: nothing -> record {
	(call rollouts 'rollouts $p.names $p.render $p.events | to json' {names: $runtime_names, render: $has_render, events: $has_events}).stdout | from json
}

# upstream's release-tree: the compose project (YAML text) with the door's tree as a release ships it.
export def release-tree [compose: string]: nothing -> string {
	(call release-tree '$p | release-tree' $compose).stdout
}

# upstream's roles-reconciled: whether CloudNativePG's managedRolesStatus has the roles the release needs.
export def roles-reconciled [roles: record]: nothing -> bool {
	(call roles-reconciled 'roles-reconciled $p | to json' $roles).stdout | from json
}

# Whether the runtime is 1.28 or later: from there the deployment (config.json's section, named by PRONTO_DEPLOYMENT) is the auth service's providers.
export def has-deployments []: nothing -> bool {
	let v = (version | parse -r '^(?<major>\d+)\.(?<minor>\d+)')
	if ($v | is-empty) { return true }
	(($v.0.major | into int) * 1000 + ($v.0.minor | into int)) >= 1028
}

# Whether the runtime is 1.29 or later: from there upstream's release is told its deployment's name (`--name`), `App.name` is in the release data, and `App.namespace` is always the name.
export def has-named-release []: nothing -> bool {
	let v = (version | parse -r '^(?<major>\d+)\.(?<minor>\d+)')
	if ($v | is-empty) { return true }
	(($v.0.major | into int) * 1000 + ($v.0.minor | into int)) >= 1029
}

# The deployment a release on k8s runs as (1.28 on), as upstream's release-deployment reads it from the app's config.json: the one PRONTO_DEPLOYMENT names. Where it names none and
# config.json has one deployment on k8s, that is the one (the engine's release is run by the node rule, which sets none); two or none is refused, saying which.
export def deployment [app_dir: string]: nothing -> record {
	let config = ((call read-config 'read-config $p | to json' $app_dir).stdout | from json)
	let named = ($env.PRONTO_DEPLOYMENT? | default "")
	let on_k8s = ($config.deployments | items {|n, d| {n: $n, target: $d.target, tier: ($d.tier? | default "")} } | where target == "k8s")
	let name = if $named != "" { $named } else if ($on_k8s | length) == 1 {
		# a dev-tier deployment reaches stand-ins and turns sign-in off: never inferred for a release to the node
		if $on_k8s.0.tier == "dev" { error make {msg: $"PRONTO_DEPLOYMENT is not set and the only deployment on k8s, ($on_k8s.0.n), is dev-tier: name it to release it"} }
		$on_k8s.0.n
	} else {
		error make {msg: $"PRONTO_DEPLOYMENT is not set and config.json has ($on_k8s | length) deployments on k8s: name one of ($on_k8s | get n | str join ', ')"}
	}
	with-env {PRONTO_DEPLOYMENT: $name} { (call release-deployment 'release-deployment $p.config "k8s" | to json' {config: $config}).stdout | from json }
}

# The `domain` the k8s deployment of the app's config.json states (1.32: upstream's verify@k8s reads it, `--default-domain`, not meta.domain), "" where none is stated, the runtime is before 1.28, or
# no single deployment can be inferred (PRONTO_DEPLOYMENT is not set and config.json has none or several on k8s, or a dev-tier one: release-data refuses that itself). Any other error propagates.
export def deployment-domain [app_dir: string]: nothing -> string {
	if not (has-deployments) { return "" }
	let d = (try { deployment $app_dir } catch {|e| if ($e.msg | str contains "PRONTO_DEPLOYMENT is not set") { return "" } else { error make {msg: $e.msg} } })
	$d.section?.domain? | default ""
}

# Whether the runtime is 1.20 or later: from there #ReleaseSpec has `database.applied` and `realms`, and below it the closed schema refuses them.
export def has-release-1-20-fields []: nothing -> bool {
	let v = (version | parse -r '^(?<major>\d+)\.(?<minor>\d+)')
	if ($v | is-empty) { return true }
	(($v.0.major | into int) * 1000 + ($v.0.minor | into int)) >= 1020
}

# upstream's registered-clients (1.28 on): the settings `auth-provider-environment` answered, with the clients registered for its providers at `broker`.
export def registered-clients [provided: record, origin: string, app_dir: string]: nothing -> record {
	(call registered-clients 'registered-clients $p.provided $p.origin $p.app_dir | to json' {provided: ($provided | reject -o secretValues), origin: $origin, app_dir: $app_dir}).stdout | from json
}

# The settings `registered-clients` leaves, but for each client's id, which stays "origin" (1.28 on): upstream's own `registerClients` (identity/register.ts) run over the settings
# `brokeredSettings` shapes by the deployment's broker, with a fetch that reads the issuers' discovery documents (a GET writes nothing, and decides whether an issuer is
# a pronto broker, which adds OIDC_<P>_BROKERED, from 1.31) and answers each registration (a POST) in the process with the client "origin", so nothing is registered.
# The release renders and validates its manifests over these settings before any client exists, and the clients' ids are the only thing registering adds to them.
# `deno eval` runs with every permission whatever flags it is given (--allow-net and --allow-read do nothing for it), so the fetch below is the only guard: it lets through a GET of a string or URL, answers an
# exact POST in the process and throws on any other request (a Request object, another method, a lowercase one). Upstream's own code does the shaping, so none of it is copied here; a runtime without those exports fails here, naming it, before anything is registered.
export def shaped-clients [provided: record, origin: string]: nothing -> record {
	let broker = ($provided.broker? | default "")
	if ($broker | is-empty) and ($provided.oidc | values | where {|v| $v == "origin" } | is-empty) { return $provided.oidc }
	let entry = ((dir) | path join identity register.ts)
	let code = (r#'import { brokeredSettings, registerClients } from 'ENTRY'
const p = JSON.parse(await new Response(Deno.stdin.readable).text())
const vars = p.broker === '' ? p.settings : brokeredSettings(p.settings, p.broker)
const fetcher = (input: unknown, init?: RequestInit) => {
  const method = init?.method
  if (typeof input === 'string' || input instanceof URL) {
    if (method === undefined || method === 'GET') return fetch(input, init)
    if (method === 'POST') return Promise.resolve(Response.json({ client_id: 'origin' }))
  }
  throw new Error(`planning the OIDC clients refuses a ${typeof input === 'string' || input instanceof URL ? method : 'Request object'} request: nothing may be written`)
}
console.log(JSON.stringify(await registerClients(vars, p.origin, fetcher as unknown as typeof fetch, null)))'# | str replace ENTRY $"file://($entry)")
	let payload = {settings: ($provided.oidc | insert OIDC_PROVIDERS ($provided.providers | str join ",")), broker: $broker, origin: $origin}
	let r = ($payload | to json | ^deno eval --no-config $code | complete)
	if $r.exit_code != 0 {
		error make {msg: $"pronto runtime (version): planning the OIDC clients with identity/register.ts's brokeredSettings and registerClients failed, before anything was registered: ($r.stderr | str trim)"}
	}
	$r.stdout | from json | reject -o OIDC_PROVIDERS
}

# upstream's register-clients: the OIDC settings with the client ids an issuer registered for `origin`, for each provider
# whose client id is "origin" (any other passes through). Runs deno and writes to the issuer: a check never calls it.
# Upstream registered no clients before 1.15.0, so a runtime below it has no register-clients and the settings come back as they are.
export def register-clients [settings: record, origin: string, app_dir: string]: nothing -> record {
	let v = (version | parse -r '^(?<major>\d+)\.(?<minor>\d+)')
	if ($v | is-not-empty) and (($v.0.major | into int) * 1000 + ($v.0.minor | into int)) < 1015 { return $settings }
	(call register-clients 'register-clients $p.settings $p.origin $p.app_dir | to json' {settings: $settings, origin: $origin, app_dir: $app_dir}).stdout | from json
}

# upstream's fresh-schema-runtime: crud's Deployment (YAML text) with an annotation that rolls it.
export def fresh-schema-runtime [manifest: string]: nothing -> string {
	(call fresh-schema-runtime 'fresh-schema-runtime $p | to json' $manifest).stdout | from json
}

# upstream's run-job: a schema Job to completion, its logs the error when it fails (kubectl, in this environment).
# A Job whose pod is still in its init container (the engine's wait for the database, node.cue's #TuneJobWait) shows `kubectl logs job/x` only PodInitializing: the wait's own output is
# printed too when the Job fails, so a database that never answered says so.
export def run-job [manifest: string, name: string, namespace: string, --timeout-s: int = 600] {
	let r = (try {
		call run-job 'run-job $p.manifest $p.name $p.namespace --timeout-s $p.timeout; print "ok"' {manifest: $manifest, name: $name, namespace: $namespace, timeout: $timeout_s}
	} catch {|e|
		let waited = (^kubectl logs --request-timeout=15s -n $namespace $"job/($name)" -c wait-database --tail=20 | complete)
		if $waited.exit_code == 0 and ($waited.stdout | str trim | is-not-empty) { print -e $"node: the wait for the database of job/($name):\n($waited.stdout | str trim)" }
		error make {msg: $e.msg}
	})
	print ($r.stdout | str replace -r "ok\\s*$" "" | str trim --right)
}
