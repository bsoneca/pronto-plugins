#!/usr/bin/env nu
# Run with: nu node/engine/schema_test.nu   (needs cue 0.18 or newer, no registry)
#
# schema/node.cue: the cases of tests/ hold (`cue vet -c`), and the renders and releases the engine
# refuses (tests/refused/) are refused, with the reason in CUE's error.

const engine_dir = path self .

use std/assert

def --wrapped cue-in [...args: string]: nothing -> record {
	do { cd ($engine_dir | path join ../..); ^cue ...$args } | complete
}

# The tests run under cue 0.18, as ci's contract step "install cue 0.18.0" does (.github/workflows/ci.yml, "schema_test.nu exports one case of tests/refused at a
# time"): 0.16.1, the apps' pin, reports every case's error of a package, so an ok case fails and a refusal test passes on any error.
def require_cue_18 [] {
	let v = (cue-in version | get stdout | lines | first)
	let m = ($v | parse --regex 'v(?<major>\d+)\.(?<minor>\d+)')
	if ($m | is-empty) or (($m.0.major | into int) == 0 and ($m.0.minor | into int) < 18) {
		error make --unspanned {msg: $"node/engine's tests run under cue 0.18.0, as ci does, in the step of ci.yml that installs github:cue-lang/cue@0.18.0 before `engine schema`, not under ($v): cue 0.16.1 reports every case's error in a package, so a refusal test passes on any error. Put cue 0.18.0 first on PATH."}
	}
}

def main [] {
	require_cue_18
	print "Running node schema tests...\n"
	test_cases_hold
	test_every_engine_module_is_written_into_the_apps
	test_release_groups
	test_a_clean_render_passes
	test_an_unserved_kind_is_refused
	test_an_operator_nobody_looked_at_is_refused
	test_an_app_named_otherwise_is_refused
	test_an_app_cannot_turn_the_registry_cleanup_on
	test_retiring_what_holds_state_is_refused
	test_a_stores_compression_and_cleaning_are_the_engines
	test_a_store_with_no_key_reads_no_secret
	test_keyless_waits_for_the_token_step_to_roll
	test_a_preview_over_its_quota_is_refused
	test_a_preview_container_cpu_can_be_raised_alone
	test_ssh_must_be_user_at_host
	test_a_preview_cannot_take_the_production_host
	test_a_preview_is_never_named_for_a_tag_production_pushes
	test_a_service_is_only_what_it_says
	test_a_clock_path_cannot_carry_shell
	test_a_clock_schedule_is_an_interval_of_the_hour
	test_a_clocks_loop_posts_once_a_tick_with_the_token_and_the_50_second_limit
	test_an_origin_must_be_https
	test_auth_oidc_is_oidc_settings_at_https_issuers
	test_auth_dev_door_is_the_rcs_alone
	test_raw_migrations_need_the_initdb_anchor
	test_a_tenants_initdb_filters_the_roles_migration_to_exactly_the_superuser_statements
	test_a_tenants_timeout_step_fails_closed
	test_a_tenants_initdb_needs_the_roles_anchor
	test_a_replay_name_must_be_nnn_snake_sql
	test_jail_google_and_egress_are_studios_builders_alone
	test_the_release_rule_is_written_only_when_asked
	test_the_release_rule_merges_into_a_say_json_with_other_keys
	test_pronto_node_checks_the_rule_an_app_keeps_in_its_say_yaml
	test_the_release_rule_runs_before_upstreams_deployment_rule
	test_a_tenant_release_writes_only_what_its_publisher_may
	test_a_cluster_part_is_an_allow_list_of_labelled_objects_for_the_live_release
	test_the_tenant_admission_policies_hold_offline
	print "\nAll node schema tests passed."
}

# PRONTO-2126: admission_test.nu with no cluster, which ci runs nowhere else: each rule of the tenant admission policies evaluated offline by the pinned Kyverno CLI against the
# cases the API-server run holds, a mistake in a rule (an extra parenthesis, a wrong field, an inverted condition) turning it red. It fetches the CLI and the operators' CRDs
# by version and digest (a cache in ~/.cache), so it needs the network ci has.
def test_the_tenant_admission_policies_hold_offline [] {
	print "test the tenant admission policies hold offline, each rule evaluated by the Kyverno CLI against the API-server run's cases (admission_test.nu)..."
	let r = (do { cd $engine_dir; ^$nu.current-exe ($engine_dir | path join admission_test.nu) } | complete)
	assert equal $r.exit_code 0 $"admission_test.nu failed:\n($r.stdout | lines | last 12 | str join (char nl))\n($r.stderr | str substring 0..3000)"
}

def test_release_groups [] {
	print "test release groups cover the definitions exactly and include the harness's transitive imports..."
	let cases = (cue-in export ./node/engine/tests -e releaseGroups | get stdout | from json)
	let dir = (mktemp -d -t node-groups.XXXXXX | str trim | path expand)
	^cp -RL $"($engine_dir)/." $dir
	^git init -q $dir
	touch ($dir | path join $cases.unknown)
	let runner = ($dir | path join release_test.nu)
	let inventory = ($dir | path join release_groups.cue)
	# Change only the module reached through preflight, not the test or its inventory.
	^git -C $dir add -- $cases.edit.module
	"\n# changed\n" | save -a ($dir | path join $cases.edit.module)
	let changed = (^git -C $dir diff --name-only | lines | each {|f| $"node/engine/($f)" })
	let plan = (^$nu.current-exe -n $runner --plan | from json)
	let selected = ($plan | where {|g| $changed | any {|f| $f in $g.paths } } | get name)
	assert ($cases.edit.group in $selected) $"($changed) missed ($cases.edit.group)"
	# Check shared edges independently of the planner's parser.
	assert not equal $plan []
	for edge in $cases.dependencies {
		let readers = ($plan | where {|row| $"node/engine/($edge.path)" in $row.paths } | get name | sort)
		assert equal $readers ($edge.groups | sort) $edge.path
	}
	for g in $plan {
		let owners = ($plan | where {|row| $"node/engine/tests/release/($g.name).nu" in $row.paths } | get name)
		assert equal $owners [$g.name] "each case file selects only its own group"
		for file in $cases.shared {
			assert ($"node/engine/($file)" in $g.paths) $"($g.name) omits ($file)"
		}
	}
	let leaf = ($dir | path join $cases.private)
	let original = (open --raw $leaf)
	$original + "\ndef test_unowned [] {}\n" | save -f $leaf
	let bad = (^$nu.current-exe -n $runner --plan | complete)
	assert ($bad.exit_code != 0 and ($bad.stderr | str contains "missing [test_unowned]")) $bad.stderr
	$original | save -f $leaf
	let source = (open --raw $runner)
	let ownership = (open --raw $inventory)
	for c in $cases.refused {
		$source + "\n" + ($c.definition? | default "") | save -f $runner
		$ownership + "\n" + ($c.inventory? | default "") | save -f $inventory
		let r = (^$nu.current-exe -n $runner ...$c.args | complete)
		assert ($r.exit_code != 0 and ($r.stderr | str contains $c.error)) $"($c): ($r.stderr)"
	}
	$source | save -f $runner
	$ownership | save -f $inventory
	# A module some groups import is still read by all of them, through the release's subprocesses.
	let nested = $cases.nested
	mkdir ($dir | path join ($nested.module | path dirname))
	"export const example = 1" | save ($dir | path join $nested.module)
	let importer = ($dir | path join $nested.from)
	let importer_text = (open --raw $importer)
	$"\nuse ($nested.module)\n" | save -a $importer
	for g in (^$nu.current-exe -n $runner --plan | from json) {
		assert ($"node/engine/($nested.module)" in $g.paths) $"($g.name) omits ($nested.module)"
	}
	$importer_text | save -f $importer
	rm -rf ($dir | path join ($nested.module | path dirname))
	# Nu can load an ignored import, but Git will not include it in the plan.
	let edge = $cases.untrackedImport
	$edge.module | save -f ($dir | path join .gitignore)
	"export const example = 1" | save ($dir | path join $edge.module)
	$"\nuse ($edge.module)\n" | save -a ($dir | path join $edge.from)
	let refused = (^$nu.current-exe -n $runner --plan | complete)
	assert ($refused.exit_code != 0 and ($refused.stderr | str contains $edge.error)) $refused.stderr
	rm -rf $dir
}

def test_a_cluster_part_is_an_allow_list_of_labelled_objects_for_the_live_release [] {
	print "test an app's cluster part takes only the allow-listed kinds, labelled, and is refused for a preview or a tenant's release (PRONTO-734)..."
	let ok = (cue-in export ./node/engine/tests/refused -e clusterPartOk.clusterPart --out json)
	assert equal $ok.exit_code 0 $ok.stderr
	let part = ($ok.stdout | from json)
	assert equal $part.objects.0.metadata.labels {"pronto.dev/cluster-part": "app"} "the part's own label, the app's name"
	for e in [clusterPartKindOutside clusterPartPod clusterPartWrongAPI clusterPartNamespacedWithout clusterPartClusterScopedInNamespace clusterPartSecretOpaque clusterPartSecretData clusterPartOwner clusterPartFinalizer clusterPartForeignLabel clusterPartDuplicate clusterPartEmpty clusterPartOtherKey clusterPartOtherManager clusterPartTokenNoAccount clusterPartTokenOtherNamespace clusterPartBindingRoleOutside clusterPartBindingClusterAdmin clusterPartBindingWrongRoleKind clusterPartBindingAuthenticated clusterPartBindingUnauthenticated clusterPartBindingAnonymous clusterPartBindingServiceAccounts clusterPartBindingServiceAccountsNs clusterPartBindingKubeSA clusterPartBindingUserSA clusterPartBindingGroupNodes clusterPartRoleAggregateLabel clusterPartRoleAggregationRule clusterPartKubeNamespace clusterPartKubeNamespacedObject] {
		let r = (refused $e)
		assert ($r | str contains "clusterPart") $"($e): ($r)"
	}
	# on the rule itself: the cases carry no name of a base's, which would be refused on the conflict
	for e in [clusterPartAppNamedRelease clusterPartAppNamedSops clusterPartAppNamedRuntime clusterPartAppNamedOidc] {
		assert ((refused $e) | str contains "out of bound !=") $e
	}
	# probes (PRONTO-735): a part carries them, and a duplicate name, an admitted probe with a message, no user and another verdict are refused
	let probed = (cue-in export ./node/engine/tests/refused -e clusterPartProbeOk.clusterPart.probes --out json)
	assert equal $probed.exit_code 0 $probed.stderr
	assert equal ($probed.stdout | from json | get name) [p1 p2]
	assert equal ($ok.stdout | from json | get probes) [] "a part without probes has none"
	for e in [clusterPartProbeTwice clusterPartProbeAdmittedMessage clusterPartProbeNoUser clusterPartProbeExpect clusterPartProbeUnnamed] {
		assert ((refused $e) | str contains "clusterPart") $e
	}
	let refs = (cue-in export ./node/engine/tests/refused -e clusterPartRefsOk.clusterPart --out json)
	assert equal $refs.exit_code 0 $refs.stderr
	for e in [clusterPartPreview clusterPartTenant] {
		assert ((refused $e) | str contains "_clusterPartIsTheLiveReleasesAlone") $e
	}
}

def test_a_clock_path_cannot_carry_shell [] {
	print "test a clock path with a quote, $(...), a backtick, a space, ; or a query, or a . or .. segment, is refused by the schema (PRONTO-2272, PRONTO-2304)..."
	for e in [clockPathQuote clockPathSubshell clockPathBacktick clockPathSpace clockPathQuery clockPathDot clockPathDotDotFirst clockPathDotDotLast clockPathDotMiddle] {
		let r = (refused $e)
		assert ($r | str contains "clock.path") $"($e): ($r)"
	}
	# a name that only contains dots is no segment of dots (PRONTO-2304)
	let ok = (cue-in export ./node/engine/tests/refused -e clockPathsOk --out json)
	assert equal $ok.exit_code 0 $ok.stderr
	assert equal ($ok.stdout | from json) ["/poke" "/a.b" "/..a" "/a/b.c/..d" "/"]
}

def test_a_clock_schedule_is_an_interval_of_the_hour [] {
	print "test a clock schedule that is not every minute or every N minutes for an N that divides the hour is refused (PRONTO-3841)..."
	for e in [clockScheduleDaily clockScheduleSeven clockScheduleWeekdays] {
		let r = (refused $e)
		assert ($r | str contains "clock.schedule") $"($e): ($r)"
	}
}

def test_a_clocks_loop_posts_once_a_tick_with_the_token_and_the_50_second_limit [] {
	print "test the clock's loop, run as rendered over a fake curl, POSTs once a tick with the token it reads each time and curl's 50 s limit, and ends on TERM (PRONTO-3841)..."
	let expr = '(_withServices & {release: services: pulse: {port: 9998, clock: {deployment: true, schedule: "*/1 * * * *"}}}).named["Deployment/app-pulse-clock"].spec.template.spec.containers[0].command[2]'
	let r = (cue-in export ./node/engine/tests -e $expr --out text)
	assert ($r.exit_code == 0) $r.stderr
	let dir = (mktemp -d | str trim)
	mkdir ($dir | path join bin)
	"tok-1" | save -f ($dir | path join SERVICE_JWT)
	# the startup probe (`-w`) answers 200; every other call is logged with the second it ran in
	'#!/bin/sh
case "$*" in *-w*) printf 200; exit 0;; esac
echo "$(date +%s) $*" >> "$CLOCK_LOG"
exit 0
' | save -f ($dir | path join bin curl)
	^chmod +x ($dir | path join bin curl)
	# the interval is the script's third argument: 2 s here, in place of 60; the token file's path is the temp folder's
	let script = ($r.stdout | str replace -a "/var/run/clock/" $"($dir)/")
	let run = ($"sh -c \"$0\" clock /poke 2 & p=$!; sleep 6; echo tok-2 > ($dir)/SERVICE_JWT; sleep 4; kill -TERM $p; wait $p; echo exit=$?")
	let out = (do { with-env {PATH: ($env.PATH | prepend $"($dir)/bin"), CLOCK_LOG: ($dir | path join log)} { ^sh -c $run $script } } | complete)
	let log = (open --raw ($dir | path join log) | lines | each {|l| $l | split row " " })
	assert ($out.stdout | str contains "exit=0") $"the loop ends 0 on TERM: ($out.stdout) ($out.stderr)"
	assert (($log | length) >= 4) $"about five ticks in ten seconds, got ($log | length)"
	for l in $log {
		let line = ($l | str join " ")
		for needle in ["-X POST" "-m 50" "-fsS" "http://pulse.app.svc.cluster.local:9998/poke?caller=k8s-cronjob"] { assert ($line | str contains $needle) $"($needle): ($line)" }
	}
	# one poke in each 2-second interval of the clock, never two in one (a poke logged just after a second rolls over may be 1 s after the last, so the gap proves nothing)
	let slots = ($log | each {|l| ($l | first | into int) // 2 })
	assert ($slots | window 2 | all {|p| $p.1 > $p.0 }) $"one poke per interval, no two in one: ($slots)"
	assert ($log | any {|l| $l | str join " " | str contains "Bearer tok-1" }) "the first ticks carry the first token"
	assert ($log | any {|l| $l | str join " " | str contains "Bearer tok-2" }) "a token rewritten between ticks is read at the next one"
	rm -rf $dir
}

def test_raw_migrations_need_the_initdb_anchor [] {
	print "test raw migrations to replay and an initdb script without the text they go before are refused (PRONTO-2251)..."
	assert ((refused noAnchor) | str contains "_initdbScriptHasAnchor")  # the hidden field of #TuneInitdb: the script has the text the replay goes before
}

def test_a_tenants_initdb_filters_the_roles_migration_to_exactly_the_superuser_statements [] {
	print "test a tenant's initdb step leaves of upstream's 001_roles.sql exactly the lines in fixtures/001_roles.filtered.sql, and fails on a role statement it does not know (PRONTO-2066)..."
	let expr = '(_ownerOf & {kind: "Job", name: "app-initdb", m: _tenantOwner}).out.spec.template.spec.containers[0].command[2]'
	let r = (cue-in export ./node/engine/tests -e $expr --out text)
	assert ($r.exit_code == 0) $r.stderr
	# what bash runs: the engine doubles every `$` of the script, which the kubelet reads as one (node.cue #TuneInitdb)
	let script = ($r.stdout | str replace -a '$$' '$')
	# the step: from the copy of the directory to the run of the copy
	let from = ($script | str index-of "initdir=$(mktemp -d)")
	let to = (($script | str index-of 'docker_process_init_files "$initdir"/*') + ('docker_process_init_files "$initdir"/*' | str length))
	assert ($from >= 0 and $to > $from) "the roles step is not in the tuned script"
	let work = (mktemp -d | str trim)
	let image = ($work | path join image)
	mkdir $image
	let step = ($script | str substring $from..<$to | str replace -a "/docker-entrypoint-initdb.d" $image)
	cp ($engine_dir | path join fixtures 001_roles.sql) $image
	"echo password" | save ($image | path join 899_role_passwords.sh)
	"SELECT 1;" | save ($image | path join 002_grants.sql)
	let run = (do { ^bash -c $"docker_process_init_files\() { for f in \"$@\"; do case \"$f\" in *.sql) cat \"$f\";; esac; done; }; ($step)" } | complete)
	assert ($run.exit_code == 0) $run.stderr
	let want = ((open --raw ($engine_dir | path join fixtures 001_roles.filtered.sql)) + "SELECT 1;")
	assert equal ($run.stdout | str trim) ($want | str trim) "what is left of the roles migration"
	# a role statement the filter does not know is not run: the Job stops, naming the file
	"ALTER ROLE anon CREATEDB;\n" | save --append ($image | path join 001_roles.sql)
	let bad = (do { ^bash -c $"docker_process_init_files\() { for f in \"$@\"; do case \"$f\" in *.sql) cat \"$f\";; esac; done; }; ($step)" } | complete)
	assert ($bad.exit_code != 0) "an unknown ALTER ROLE was let through"
	assert ($bad.stderr | str contains "has a role statement only a superuser may run") $bad.stderr
	# a role setting other than the three timeouts stays in the file and trips the guard, by name
	cp ($engine_dir | path join fixtures 001_roles.sql) ($image | path join 001_roles.sql)
	"ALTER ROLE anon SET default_transaction_read_only = on;\n" | save --append ($image | path join 001_roles.sql)
	let other = (do { ^bash -c $"docker_process_init_files\() { for f in \"$@\"; do case \"$f\" in *.sql) cat \"$f\";; esac; done; }; ($step)" } | complete)
	assert ($other.exit_code != 0) "ALTER ROLE ... SET default_transaction_read_only was let through"
	assert ($other.stderr | str contains "has a role statement only a superuser may run") $other.stderr
	assert ($other.stdout | str contains "default_transaction_read_only") "the guard did not show the statement"
	rm -rf $work
}

def test_a_tenants_timeout_step_fails_closed [] {
	print "test a tenant's initdb stops, naming it, when the database's timeouts cannot be set (PRONTO-2066)..."
	let expr = '(_ownerOf & {kind: "Job", name: "app-initdb", m: _tenantOwner}).out.spec.template.spec.containers[0].command[2]'
	let r = (cue-in export ./node/engine/tests -e $expr --out text)
	assert ($r.exit_code == 0) $r.stderr
	# what bash runs (the kubelet reads `$$` in a command as `$`)
	let script = ($r.stdout | str replace -a '$$' '$')
	let from = ($script | str index-of "psql -Xq -v ON_ERROR_STOP=1")
	let end = (($script | str index-of "\nSQL\n") + 5)
	assert ($from >= 0 and $end > $from) "the timeout step is not in the tuned script"
	let step = ($script | str substring $from..<$end)
	let work = (mktemp -d | str trim)
	# a psql that fails: the step exits 1 with the message, before upstream's set -e would
	"#!/bin/sh\ncat >/dev/null\nexit 1\n" | save ($work | path join psql)
	^chmod +x ($work | path join psql)
	let bad = (do { ^env $"PATH=($work):($env.PATH | str join (char esep))" PGDATABASE=x bash -c $"($step)\necho CONTINUED" } | complete)
	assert ($bad.exit_code == 1) $"the step did not exit 1: ($bad.exit_code)"
	assert ($bad.stderr | str contains "the database's timeouts were not set") $bad.stderr
	assert (not ($bad.stdout | str contains "CONTINUED")) "the script went on after a failed timeout step"
	rm -rf $work
}

def test_a_tenants_initdb_needs_the_roles_anchor [] {
	print "test a tenant's initdb script without the text its roles step replaces is refused (PRONTO-2066)..."
	assert ((refused tenantNoRolesAnchor) | str contains "_rolesAnchor")
}

def test_a_replay_name_must_be_nnn_snake_sql [] {
	print "test a replay name that is not NNN_snake_case.sql, or shares its 3-digit prefix with another, is refused (PRONTO-2351), and so is an after-migrate name that breaks the rule (PRONTO-740; one that is no declared raw migration is a violation, tests/violations.cue)..."
	# each case is held to the error at its own path, so another rule's error cannot satisfy it
	for e in [replayBadName replayNoPrefix replayWidePrefix replayHyphen replayDot] {
		let r = (refused $e)
		assert ($r | str contains $"($e).replays.0: invalid value") $"($e): ($r)"
		assert ($r | str contains "(out of bound =~") $"($e): ($r)"
	}
	let shared = (refused replaySharedPrefix)
	assert ($shared | str contains "replaySharedPrefix._replayPrefixes: invalid value") $"replaySharedPrefix: ($shared)"
	assert ($shared | str contains "does not satisfy list.UniqueItems") $"replaySharedPrefix: ($shared)"
	let late = (refused replayLateBadName)
	assert ($late | str contains "replayLateBadName.replaysAfterMigrate.0: invalid value") $"replayLateBadName: ($late)"
}

def test_an_origin_must_be_https [] {
	print "test a release's origin that is not https is refused..."
	assert ((refused plainOrigin) | str contains "origin")
}

def test_auth_oidc_is_oidc_settings_at_https_issuers [] {
	print "test Node.auth.oidc refuses an http issuer, an issuer with a path and a key that is not OIDC_*..."
	for e in [authHttpIssuer authIssuerPath authForeignKey authClientSecret authBareHttpIssuer] {
		let r = (refused $e)
		assert ($r | str contains "auth.oidc") $"($e): ($r)"
	}
}

def test_auth_dev_door_is_the_rcs_alone [] {
	print "test Node.auth.origin and rpId are the dev door and refused outside the rc (PRONTO-2503)..."
	for c in [[authDoorProduction "_devDoorIsTheRcsAlone"] [authDoorRpIdProduction "_devDoorIsTheRcsAlone"] [authDoorPreviewOther "_devDoorIsTheRcsAlone"] [authDoorForeignOrigin "auth.origin"] [authDoorForeignRpId "auth.rpId"]] {
		let r = (refused $c.0)
		assert ($r | str contains $c.1) $"($c.0) is not refused for ($c.1): ($r)"
	}
}

def test_jail_google_and_egress_are_studios_builders_alone [] {
	print "test a tenant app that sets jail, google or egress on a service is refused with the reason, as is a service of Studio's other than the builder, and Studio's builder passes..."
	for e in [tenantJail tenantGoogle tenantEgress] {
		let r = (refused $e)
		assert ($r | str contains "which only Studio's builder (app studio, service builder) may (PRONTO-1882)") $"($e): ($r)"
		assert ($r | str contains "service builder of app sets") $"($e): ($r)"
	}
	for e in [studioOtherServiceJail studioOtherServiceGoogle studioOtherServiceEgress] {
		assert ((refused $e) | str contains "service billing of studio sets jail, google or egress") $e
	}
	# Studio's builder is not refused for it: the render here has no pushed images, so its one violation is the unpinned image
	# (a render with them is tests/services.cue's, which holds that its violations are none)
	let ok = (cue-in export ./node/engine/tests/refused -e studioBuilder --out json)
	assert ($ok.stderr | str contains "is not pinned by digest") $ok.stderr
	assert (not ($ok.stderr | str contains "PRONTO-1882")) $ok.stderr
}

def test_the_release_rule_is_written_only_when_asked [] {
	print "test the engine's files carry the release rule in .say.json only with the releaseRule tag, and a regeneration without it leaves an app's .say.json alone..."
	let plain = (cue-in export ./node/engine/export -e files --out json)
	assert equal $plain.exit_code 0 $plain.stderr
	assert (".say.json" not-in ($plain.stdout | from json | columns)) "no .say.json without the flag"
	assert ("node/release.nu" in ($plain.stdout | from json | columns)) "the engine's files are written all the same"
	let ruled = (cue-in export -t releaseRule=true ./node/engine/export -e files --out json)
	assert equal $ruled.exit_code 0 $ruled.stderr
	let say = (($ruled.stdout | from json | get ".say.json").text | from json)
	assert equal ($say.say.release.rulemap | columns) ["deploy-node"]
	assert equal $say.say.release.rulemap."deploy-node".platform "k8s"
	# write.nu over an app that holds the rule, from the files without the flag: .say.json is not touched
	let app = (mktemp -d -t node-rule.XXXXXX | str trim | path expand)
	let held = '{"say":{"release":{"rulemap":{"deploy-node":{"platform":"k8s","priority":-1,"stop":true,"cmds":[{"do":"kept"}]}}}}}\n'
	$held | save -f ($app | path join .say.json)
	$plain.stdout | save -f ($app | path join plain.json)
	let w = (do { cd ($engine_dir | path join ../..); ^$nu.current-exe --no-config-file bin/write.nu ($app | path join plain.json) $app } | complete)
	assert equal $w.exit_code 0 $w.stderr
	assert equal (open --raw ($app | path join .say.json)) $held "an app that holds the rule keeps it"
	rm -rf $app
}

def test_the_release_rule_merges_into_a_say_json_with_other_keys [] {
	print "test the release rule merges into an app's .say.json that holds other keys and rules, keeping them and overwriting the keys of a stale deploy-node..."
	let ruled = (cue-in export -t releaseRule=true ./node/engine/export -e files --out json)
	assert equal $ruled.exit_code 0 $ruled.stderr
	let app = (mktemp -d -t node-merge.XXXXXX | str trim | path expand)
	let before = '{"say":{"release":{"rulemap":{"other":{"platform":"gcp","cmds":[{"do":"mine"}]},"deploy-node":{"platform":"k8s","priority":5,"cmds":[{"do":"stale"}]}}},"verify":{"rulemap":{"mine":{"cmds":[{"do":"keep"}]}}}},"extra":{"a":1}}'
	$before | save -f ($app | path join .say.json)
	$ruled.stdout | save -f ($app | path join ruled.json)
	let w = (do { cd ($engine_dir | path join ../..); ^$nu.current-exe --no-config-file bin/write.nu ($app | path join ruled.json) $app } | complete)
	assert equal $w.exit_code 0 $w.stderr
	let after = (open ($app | path join .say.json))
	assert equal $after.extra {a: 1} "a key of another host survives"
	assert equal $after.say.verify.rulemap.mine.cmds.0.do "keep" "another verb's rules survive"
	assert equal $after.say.release.rulemap.other.cmds.0.do "mine" "another release rule survives"
	assert equal $after.say.release.rulemap."deploy-node".priority (-1) "the engine's rule overwrites a stale one's keys"
	assert (($after.say.release.rulemap."deploy-node".cmds.0.do) | str contains "node/release.nu") "the engine's command is written"
	rm -rf $app
}

def --wrapped run-pronto-node [...args: string]: nothing -> record {
	do { cd ($engine_dir | path join ../..); ^sh bin/pronto-node ...$args } | complete
}

def test_pronto_node_checks_the_rule_an_app_keeps_in_its_say_yaml [] {
	print "test bin/pronto-node compares the deploy-node rule an app keeps in its .say.yaml with the engine's, never rewrites it, fails before writing anything when it is stale, and takes --release-rule anywhere..."
	let ruled = (cue-in export -t releaseRule=true ./node/engine/export -e files --out json)
	assert equal $ruled.exit_code 0 $ruled.stderr
	let rule = (($ruled.stdout | from json | get ".say.json").text | from json | get say.release.rulemap."deploy-node")
	let root = (mktemp -d -t node-yaml.XXXXXX | str trim | path expand)
	let say_json = '{"say":{"verify":{"rulemap":{"mine":{"cmds":[{"do":"keep"}]}}}}}'
	# an app folder with a space in its name, its .say.yaml written as JSON (YAML too: every key is quoted)
	let make = {|name, yaml|
		let d = ($root | path join $name)
		mkdir $d
		"" | save -f ($d | path join release.cue)
		$say_json | save -f ($d | path join .say.json)
		if $yaml != null { $yaml | save -f ($d | path join .say.yaml) }
		$d
	}
	let yaml_of = {|r| ({say: {release: {rulemap: {"deploy-node": $r}}}} | to json) }
	let equal = (do $make "an equal app" (do $yaml_of $rule))
	let stale = (do $make "stale" (do $yaml_of ($rule | update priority (-3))))
	let plain = (do $make "plain" null)
	let broken = (do $make "broken" "say: [")
	let untouched = {|d| assert equal (open --raw ($d | path join .say.json)) $say_json $"($d)/.say.json was rewritten" }

	let ok = (run-pronto-node --engine $equal)
	assert equal $ok.exit_code 0 $ok.stderr
	do $untouched $equal
	let ok_flag = (run-pronto-node --engine $equal --release-rule)
	assert equal $ok_flag.exit_code 0 $ok_flag.stderr
	do $untouched $equal
	assert equal (open --raw ($equal | path join .say.yaml)) (do $yaml_of $rule) "the app's .say.yaml is never rewritten"

	rm -rf ($equal | path join node)
	# a stale rule among good apps: non-zero, the engine's rule printed, nothing written in any folder
	let bad = (run-pronto-node --engine $equal $stale $plain --release-rule)
	assert ($bad.exit_code != 0) "a stale rule must fail the run"
	assert ($bad.stderr | str contains "stale/.say.yaml's deploy-node rule is not the engine's") $bad.stderr
	assert ($bad.stderr | str contains '"priority":-1') "the engine's rule is printed"
	assert (not ($bad.stderr | str contains "an equal app/.say.yaml's")) "an app whose rule is the engine's is not named"
	for d in [$equal $stale $plain] {
		assert (not ($d | path join node | path exists)) $"($d) was written before the stale rule failed the run"
		do $untouched $d
	}

	let unparsable = (run-pronto-node --engine $broken)
	assert ($unparsable.exit_code != 0) "a .say.yaml that does not parse must fail the run"
	assert ($unparsable.stderr | str contains "cannot be parsed") $unparsable.stderr
	assert (not ($broken | path join node | path exists)) "nothing is written for an unparsable .say.yaml"

	# no rule in .say.yaml: .say.json holds it only with the flag, given after the folder
	let none = (run-pronto-node --engine $plain)
	assert equal $none.exit_code 0 $none.stderr
	do $untouched $plain
	let flagged = (run-pronto-node --engine $plain --release-rule)
	assert equal $flagged.exit_code 0 $flagged.stderr
	assert equal (open ($plain | path join .say.json) | get say.release.rulemap."deploy-node") $rule "the flag after the folder merges the rule"
	assert equal (open ($plain | path join .say.json) | get say.verify.rulemap.mine.cmds.0.do) "keep" "the app's other keys survive"
	rm -rf $root
}

def test_the_release_rule_runs_before_upstreams_deployment_rule [] {
	print "test the engine's release rule, resolved as sayt does with upstream 1.28's .say.yaml rules, is the first rule that stops and comes after omnishell-bundle-k8s..."
	let sayt_dir = if ($env.SAYT_049_DIR? | is-not-empty) { $env.SAYT_049_DIR } else { (^mise where github:bonisoft3/sayt@0.49.7 | str trim) }
	assert ($sayt_dir | path join config.cue | path exists) $"sayt 0.49.7 is not installed at ($sayt_dir): mise install github:bonisoft3/sayt@0.49.7"
	let ruled = (cue-in export -t releaseRule=true ./node/engine/export -e files --out json)
	assert equal $ruled.exit_code 0 $ruled.stderr
	# sayt's config.cue uses postfix aliases, so this runs under the cue 0.18 the node engine's tests already run under, from a directory outside the repo's module (whose language version is older)
	let dir = (mktemp -d -t say-rules.XXXXXX | str trim | path expand)
	($ruled.stdout | from json | get ".say.json").text | save -f ($dir | path join say.json)
	# the release rules upstream 1.28 writes into an app's .say.yaml
	let upstream = '{"say":{"release":{"rulemap":{"omnishell-bundle-k8s":{"platform":"k8s","priority":-2,"cmds":[{"do":"bundle"}]},"deployment-k8s":{"platform":"k8s","priority":-1,"stop":true,"cmds":[{"do":"upstream"}]},"k8s":{"platform":"k8s","stop":true,"cmds":[{"do":"k8s"}]}}}}}'
	$upstream | save -f ($dir | path join say.yaml)
	let out = (do { cd $dir; ^cue export ($sayt_dir | path join config.cue) say.yaml say.json -e say.release.rules --out json } | complete)
	rm -rf $dir
	assert equal $out.exit_code 0 $out.stderr
	let rules = ($out.stdout | from json)
	let dos = ($rules | each {|r| $r.cmds.0.do })
	let first_stop = ($rules | where {|r| ($r.stop? | default false) } | first | get cmds.0.do)
	assert ($first_stop | str contains "node/release.nu") $"the first rule that stops is not the engine's: ($dos)"
	let bundle_at = ($dos | enumerate | where item == "bundle" | first | get index)
	let engine_at = ($dos | enumerate | where {|e| $e.item | str contains "node/release.nu" } | first | get index)
	assert ($bundle_at < $engine_at) $"omnishell-bundle-k8s does not run before the engine: ($dos)"
}

def test_a_tenant_release_writes_only_what_its_publisher_may [] {
	print "test a tenant's release (a namespace's publisher) is refused for a preview, backups, a policy, a clock, a blob plane, a kind or a gateway its Role does not cover, an image outside its path and an origin that is not its host, and a clean one passes..."
	let ok = (cue-in export ./node/engine/tests/refused -e tenantClean --out json)
	assert equal $ok.exit_code 0 $ok.stderr
	let kinds = ($ok.stdout | from json | get kind)
	assert ("Namespace" not-in $kinds) "no Namespace"
	assert ("NetworkPolicy" not-in $kinds) "no NetworkPolicy"
	for row in [
		[tenantPreview "is never a preview"]
		[tenantClusterNoBase "has no approved database base pushed"]
		[tenantLoginRole "database.logins.reader is a member of pg_read_server_files"]
		[tenantBackups "a tenant's release writes no backups"]
		[tenantCeilingEgress "a tenant's release writes no NetworkPolicy"]
		[tenantStudioBuilderJail "which only Studio's builder"]
		[tenantClock "sets clock, which a tenant's release does not get"]
		[tenantBlobs "runs no blob plane"]
		[tenantRetireNetworkPolicy "which a tenant's publisher may not delete"]
		[tenantRetireServiceAccount "which a tenant's publisher may not delete"]
		[tenantGatewayHTTPS "a tenant's gateway listens on 80/HTTP alone"]
		[tenantUnservedKind "is not a kind a tenant's publisher writes"]
		[tenantExternalImage "is not in 127.0.0.1:5000/studio-owner-game-1a2b3c4d"]
		[tenantOrigin "a tenant's origin is https://game-game.example.com"]
	] {
		let r = (refused $row.0)
		assert ($r | str contains $row.1) $"($row.0): ($r)"
	}
	# the schema's own conflicts: the operator's buildkitd and registry, the system's namespaces, a namespace with no host
	for e in [tenantBuildkitOperator tenantBuildkitOperatorSvc tenantRegistryMoved tenantNamespaceKube tenantNamespaceRegistry tenantNamespaceDefault tenantHostMissing] {
		let r = (cue-in export ./node/engine/tests/refused -e $e --out json)
		assert ($r.exit_code != 0) $"($e) was not refused"
	}
}

def refused [expr: string]: nothing -> string {
	let r = (cue-in export ./node/engine/tests/refused -e $expr --out json)
	assert ($r.exit_code != 0) $"($expr) was not refused"
	$r.stderr
}

def test_cases_hold [] {
	print "test every case of tests/ holds..."
	let r = (cue-in vet -c ./node/engine/tests)
	assert equal $r.exit_code 0 $r.stderr
}

def test_every_engine_module_is_written_into_the_apps [] {
	print "test every non-test .nu file of node/engine is a file bin/pronto-node --engine writes (host.cue #Files): pronto's harness.sh demands a copy of each in every app..."
	let r = (cue-in export ./node/engine/export -e files --out json)
	assert equal $r.exit_code 0 $r.stderr
	let written = ($r.stdout | from json | columns | each {|f| $f | path basename })
	let modules = (glob $"($engine_dir)/*.nu" | path basename | where {|f| not ($f | str ends-with "_test.nu") })
	let missing = ($modules | where {|f| $f not-in $written })
	assert ($missing | is-empty) $"node/engine holds ($missing | str join ', '), which bin/pronto-node --engine does not write into the apps: add it to #Files in host.cue, or keep it outside node/engine"
}

def test_a_clean_render_passes [] {
	print "test a render with nothing wrong exports its objects..."
	let r = (cue-in export ./node/engine/tests/refused -e clean --out json)
	assert equal $r.exit_code 0 $r.stderr
	assert equal ($r.stdout | from json | length) 1
}

def test_an_unserved_kind_is_refused [] {
	print "test a kind no operator serves refuses the render, saying which..."
	assert ((refused unserved) | str contains "acme.io/v1 Widget/w is not served by the node's operators")
}

def test_an_operator_nobody_looked_at_is_refused [] {
	print "test an operator version without its row in #Served refuses the render..."
	assert ((refused unlookedOperator) | str contains "1.99.0")
}

def test_an_app_named_otherwise_is_refused [] {
	print "test an App whose name is not the release's refuses the render..."
	assert ((refused otherApp) | str contains "the app is named other, the release app")
}

def test_an_app_cannot_turn_the_registry_cleanup_on [] {
	print "test a release.cue that sets build.registry.collect to on is refused: the node's registry clean-up is held for every app until the engine changes it..."
	let e = (refused collectOn)
	assert ($e | str contains "collect") $e
	assert ($e | str contains "conflicting values") $e
	let held = (cue-in export ./node/engine/tests/refused -e clean --out json)
	assert equal $held.exit_code 0 $held.stderr
}

def test_a_preview_over_its_quota_is_refused [] {
	print "test a preview whose limits sum over its ResourceQuota is refused, naming both numbers (PRONTO-3725)..."
	let e = (refused previewOverQuota)
	assert ($e | str contains "CPU limits sum to 400m, over its quota's 300m") $e
	assert ($e | str contains "memory limits sum to 1280Mi, over its quota's 256Mi") $e
	let ok = (cue-in export ./node/engine/tests/refused -e previewUnderQuota --out json)
	assert equal $ok.exit_code 0 $ok.stderr
}

# PRONTO-3784: previewYield.containers names the CPU one container of a preview takes, its sidecar's too, and the preview's for every other container: a name the render has not is refused.
def test_a_preview_container_cpu_can_be_raised_alone [] {
	print "test a preview raises one container's CPU alone (previewYield.containers, PRONTO-3784)..."
	let r = (cue-in export ./node/engine/tests/refused -e previewContainerCPU --out json)
	assert equal $r.exit_code 0 $r.stderr
	let objects = ($r.stdout | from json)
	let crud = ($objects | where kind == Deployment and metadata.name == "app-crud" | first)
	let caddy = ($objects | where kind == Deployment and metadata.name == "app-caddy" | first)
	assert equal ($crud.spec.template.spec.containers | where name == "crud" | first | get resources.limits.cpu) "500m" "the named container takes the release's CPU"
	assert equal ($crud.spec.template.metadata.annotations."dapr.io/sidecar-cpu-limit") "150m" "and its sidecar the CPU named with it"
	assert equal ($caddy.spec.template.spec.containers | where name == "caddy" | first | get resources.limits.cpu) "150m" "another container keeps the preview's default"
	assert equal (($caddy.spec.template | get -o metadata | get -o annotations | is-empty)) true "and the Deployment off the mesh sets no sidecar annotations"
	assert ((refused previewContainerCPUUnknown) | str contains "previewYield.containers names nope, which is no container of the render's Deployments") "an unknown name"
}

def test_retiring_what_holds_state_is_refused [] {
	print "test retire refuses state, credentials, archives, aliases, cluster-wide kinds and option-like names..."
	for e in [retireCluster retirePVC retireAlias retireNamespace retireExternalSecret retireObjectStore retireScheduled retireClusterRole retireFlagName] {
		assert ((refused $e) | str contains "retire") $e
	}
}

def test_a_stores_compression_and_cleaning_are_the_engines [] {
	print "test an app picks no compression and no cleaning interval for any store (gzip is on or off, nothing else), and a Google store takes no S3 endpoint..."
	for e in [backupsNoGzip backupsOwnInterval backupsGoogleS3 backupsGoogleNoGzip] { assert ((refused $e) | str contains "field not allowed") $e }
	for e in [backupsBucketUrl backupsBucketShort backupsEmptySecret] { assert ((refused $e) | str contains "backups.") $e }
	assert ((refused backupsKeylessNoToken) | str contains "token") "a store with no key needs the token"
}

def test_a_store_with_no_key_reads_no_secret [] {
	print "test a release reads the backups' Secret in production unless the store signs in with the token alone, and a preview reads none and leaves it out..."
	use release.nu [backups-secret backups-secret-missing]
	let secret = {backups: {credentials: "app-backup-gcs"}, preview: ""}
	assert equal (backups-secret $secret) {on: true, reads: "app-backup-gcs", skip: []}
	assert equal (backups-secret ($secret | merge {preview: "rc"})) {on: false, reads: "app-backup-gcs", skip: ["app-backup-gcs"]}
	let keyless = {backups: {credentials: null}, preview: ""}
	assert equal (backups-secret $keyless) {on: true, reads: null, skip: []}
	assert equal (backups-secret ($keyless | merge {preview: "rc"})) {on: false, reads: null, skip: []}
	assert equal (backups-secret {preview: ""}) {on: false, reads: null, skip: []}
	# The guard: a keyless store asks for no Secret, neither in the SOPS file nor live; a store with a key does.
	let none = {|n| false }
	let there = {|n| true }
	assert equal (backups-secret-missing (backups-secret $keyless) [] $none ns) null
	assert ((backups-secret-missing (backups-secret $secret) [] $none ns) | str contains "app-backup-gcs")
	assert equal (backups-secret-missing (backups-secret $secret) [{metadata: {name: "app-backup-gcs"}}] $none ns) null
	assert equal (backups-secret-missing (backups-secret $secret) [] $there ns) null
	assert equal (backups-secret-missing (backups-secret ($secret | merge {preview: "rc"})) [] $none ns) null
}

def test_keyless_waits_for_the_token_step_to_roll [] {
	print "test a keyless store is refused while the live Cluster archives with no token volume or a pod lacks it, and a new database may start keyless..."
	use release.nu [keyless-blockers check-token-before-keyless]
	let node = {preview: "", namespace: "ns", backups: {google: {keyless: true}}}
	let plugin = [{name: "barman-cloud.cloudnative-pg.io", isWALArchiver: true}]
	# CloudNativePG's own volume is named `projected`; Kubernetes gives every pod a `kube-api-access-…` token volume as well.
	let api = {name: "kube-api-access-x7k2p", projected: {sources: [{serviceAccountToken: {path: token, expirationSeconds: 3607}}]}}
	let google = {name: projected, projected: {sources: [{serviceAccountToken: {path: token, audience: backup-node}}, {configMap: {name: x}}]}}
	let live = {metadata: {name: app-db}, spec: {plugins: $plugin}}
	let rolled = ($live | merge {spec: {plugins: $plugin, projectedVolumeTemplate: {sources: []}}})
	let pod = {|name: string, vols: list, ...rest| {metadata: ({name: $name} | merge (if ($rest | is-empty) { {} } else { {deletionTimestamp: "2026-12-24T20:00:00Z"} })), spec: {volumes: $vols}}}
	assert equal (keyless-blockers $node null []) [] "a new database has no live Cluster"
	assert equal (keyless-blockers $node ($live | merge {spec: {}}) []) [] "a Cluster that does not archive yet may start keyless"
	assert (keyless-blockers $node $live [] | any {|w| $w | str contains "projectedVolumeTemplate" })
	# every pod has the default volume; only the good one has Google's
	assert equal (keyless-blockers $node $rolled [(do $pod app-db-1 [$api {name: data} $google])]) [] "all pods rolled"
	assert equal (keyless-blockers $node $rolled [(do $pod app-db-1 [$api {name: data} $google]) (do $pod app-db-2 [$api $google])]) []
	let only_default = (keyless-blockers $node $rolled [(do $pod app-db-1 [$api {name: data}])])
	assert equal ($only_default | length) 1 "a pod with only the default token volume is refused"
	let mixed = (keyless-blockers $node $rolled [(do $pod app-db-1 [$api $google]) (do $pod app-db-2 [$api {name: data}])])
	assert equal ($mixed | length) 1
	assert ($mixed.0 | str contains "app-db-2")
	let dying = (keyless-blockers $node $rolled [(do $pod app-db-1 [$api $google]) (do $pod app-db-0 [$api] terminating)])
	assert equal ($dying | length) 1 "a Terminating old pod is refused"
	assert ($dying.0 | str contains "app-db-0")
	assert equal (keyless-blockers ($node | merge {backups: {google: {}}}) $live []) [] "the token step and the stored key are not refused"
	assert equal (keyless-blockers ($node | merge {preview: "rc"}) $live []) [] "a preview writes no backups"

	# The wrapper reads the live Cluster and its pods through kubectl: a fake one answers, and the refusal reaches the caller.
	let d = (mktemp -d)
	let cluster = ($rolled | to json -r)
	let pods = ({items: [(do $pod app-db-1 [$api {name: data}])]} | to json -r)
	$"#!/bin/sh\ncase \"$*\" in\n*cluster.postgresql*) cat '($d)/cluster' ;;\n*pods*) cat '($d)/pods' ;;\n*) exit 1 ;;\nesac\n" | save -f ($d | path join kubectl)
	^chmod +x ($d | path join kubectl)
	$cluster | save -f ($d | path join cluster)
	$pods | save -f ($d | path join pods)
	let run = {|n: record| with-env {PATH: ([$d] | append $env.PATH)} { check-token-before-keyless app $n } }
	# The Cluster is rolled, so the one pod without the volume is the only reason to refuse.
	let refused = (try { do $run $node; "" } catch {|e| $e.msg })
	assert ($refused | str contains "app-db-1") $"the guard did not refuse the unrolled pod: ($refused)"
	do $run ($node | merge {backups: {google: {}}})
	"" | save -f ($d | path join cluster)
	do $run $node
	rm -rf $d
	# preflight asks the guard (it reads far more than a fake can answer, so the call is read from its source).
	assert ((open --raw ($engine_dir | path join release.nu)) | str contains "check-token-before-keyless $app_info.name $node") "preflight does not call the keyless guard"
}

def test_ssh_must_be_user_at_host [] {
	print "test api.ssh is user@host, never an option or a bare host..."
	for e in [sshOption sshBareHost] { assert ((refused $e) | str contains "api.ssh") $e }
}

def test_a_preview_cannot_take_the_production_host [] {
	print "test a preview named production, or on production's host (its own entry, the default <namespace>.<domainSuffix>, or its origin), is refused; one with its own host is not..."
	for e in [previewProduction previewOnProductionHost] {
		assert (refused $e | str contains "preview") $e
	}
	let ok = (cue-in export ./node/engine/tests/refused -e previewOwnHost --out json)
	assert equal $ok.exit_code 0 $ok.stderr
	# each rule is held by a case of its own: the host cases carry another origin, so the origin rule cannot be what refuses them
	for e in [previewDefaultHostIsProduction previewOwnHostIsProductionApartFromOrigin] {
		let r = (refused $e)
		assert ($r | str contains "_previewHostIsNotProduction") $"($e): ($r)"
		assert (not ($r | str contains "_previewOriginIsNotProduction")) $"($e) was refused by the origin rule too: ($r)"
	}
	assert ((refused previewOriginIsProduction) | str contains "_previewOriginIsNotProduction") "previewOriginIsProduction"
	let long = (cue-in export ./node/engine/tests/refused -e hostMaxLength --out json)
	assert equal $long.exit_code 0 $long.stderr
}

def test_a_preview_is_never_named_for_a_tag_production_pushes [] {
	print "test a preview named release, check, prod or live is refused (release and check are production's image tags), and a host must be lowercase RFC 1123 with a dot, a last label that is not all digits and at most 253 characters..."
	for e in [previewRelease previewCheck previewProd previewLive] {
		assert (refused $e | str contains "preview") $e
	}
	for e in [hostUppercase hostTrailingDot hostNoDot hostUnderscore productionUppercase hostNumericTld hostTooLong] {
		assert (refused $e | str contains "hosts.") $e
	}
}

def test_a_service_is_only_what_it_says [] {
	print "test a service or the blob plane with a field the schema does not know, a reserved variable, a seed out of the app, a privileged port, a port of the sidecar's or a reserved name is refused..."
	for e in [serviceUnknownField serviceScratchClimbs serviceScratchSize serviceEgressNoPort serviceEgressBadCIDR serviceEgressBoth serviceEgressNeither serviceEgressNamespace serviceEgressNoLabels serviceEgressExceptNs serviceGoogleProvider serviceJailNotBool serviceReservedEnv serviceSeedClimbs servicePrivilegedPort blobsUnknownField serviceDaprPort serviceMetricsDaprPort serviceSecretReserved serviceFilesDotDot serviceSeedAbsolute serviceNamedClock replacesDatabase replacesCrud serviceHealthRelative serviceHealthQuery serviceHealthQuote metricsExportUnknown] {
		let r = (cue-in export ./node/engine/tests/refused -e $e --out json)
		assert ($r.exit_code != 0) $"($e) was not refused"
	}
	# PRONTO-2058: a service named for a Service CloudNativePG makes for the database Cluster is refused with the reason; one that collides with nothing is not
	assert ((refused serviceNamedDbRw) | str contains "which CloudNativePG makes for cluster app-db") "serviceNamedDbRw"
	let near = (cue-in export ./node/engine/tests/refused -e serviceNearDb --out json)
	assert equal $near.exit_code 0 $near.stderr
}
