#!/usr/bin/env nu
# Run with: nu node/engine/release_test.nu   (needs `cue` and the CUE registry, and `PRONTO_RUNTIME` or
# mise's github:bonisoft3/pronto@1.21.0: the seven helpers imported from upstream run for real)
#
# The release flow (release.nu) over fakes of kubectl, sops, ssh, nc, curl, docker (with buildx) and crane on
# the PATH: kubectl keeps a cluster's state in files and logs every call and the objects it was given, docker
# logs its calls and answers a build's metadata file. Nothing here reaches a cluster, a registry or a project.

const engine_dir = path self .

use std/assert
use tunnel.nu
use scratch.nu
use rollback.nu
use release.nu [stamp-dapr-config cluster-steps delay-step guard-switchover error-text release-lease-after-tunnel-death split-generated read-secrets stamp-secret-hashes db_exec_script db_exec_pack_script db_dump_client db_exec_done run-hooks decrypt-secrets preflight release-app check-operators dry-run require-tools check-ownership]
use render.nu
use release.nu [preview-priority-class]
use runtime.nu
use registry.nu
use push.nu
use tenant.nu

# The newest validated module (runtime.nu) the fixture renders with, and the runtime an app that pins it runs
# (its distribution config's tool version; contract_test.nu holds that).
const pin = "1.21.1"
const runtime_pin = "1.21.0"
const release_nu = (path self release.nu)

# The runtime upstream pronto 1.21.0 is installed as.
def runtime-dir []: nothing -> string {
	if ($env.PRONTO_RUNTIME? | is-not-empty) { $env.PRONTO_RUNTIME } else { ^mise where $"github:bonisoft3/pronto@($runtime_pin)" | str trim }
}

# A scratch world: the fake tools, their state, and the fixture app with the engine's schema written
# into it as the engine writes it into an app.
def sandbox [--fixture: string = "aprende"]: nothing -> record {
	let d = (mktemp -d -t node-test.XXXXXX | str trim)
	for p in [bin state state/revision $fixture] { mkdir ($d | path join $p) }
	^cp -R ($engine_dir | path join fixtures $"($fixture)/.") ($d | path join $fixture)
	# the build's context is the app as git sees it
	do { cd ($d | path join $fixture); ^git init -q . } | ignore
	let mod = ($d | path join $fixture cue.mod module.cue)
	open $mod | str replace -r 'pronto@v1": v: "[^"]+"' $'pronto@v1": v: "v($pin)"' | save -f $mod
	mkdir ($d | path join $fixture node schema)
	cp ($engine_dir | path join schema node.cue) ($d | path join $fixture node schema node.cue)
	cp ($engine_dir | path join fixtures fake-kubectl) ($d | path join bin kubectl)
	r#'
#!/bin/sh
d="$(dirname "$0")/.."
echo "$*" >> "$d/sops.log"
echo "${SOPS_AGE_KEY:-}" > "$d/sops.key"
case "$*" in
  "-d "*) cat "$d/sops.yaml" ;;
  *) echo "sops: unexpected $*" >&2; exit 1 ;;
esac
'# | str trim --left | save -f ($d | path join bin sops)
	# No test of a sandbox reaches the real Keychain: its `security` finds no item.
	r#'
#!/bin/sh
echo "security: item not found" >&2
exit 44
'# | str trim --left | save -f ($d | path join bin security)
	^chmod +x ($d | path join bin security)
	# nc answers once the fake ssh has started.
	r#'
#!/bin/sh
d="$(dirname "$0")/.."
[ -f "$d/ssh_started" ] || [ -f "$d/state/portforward.pid" ]
'# | str trim --left | save -f ($d | path join bin nc)
	r#'
#!/bin/sh
d="$(dirname "$0")/.."
echo "$*" >> "$d/ssh.log"
if [ -f "$d/ssh_denied" ]; then echo "user@node: Permission denied (publickey)." >&2; exit 255; fi
echo $$ > "$d/ssh.pid"
[ ! -f "$d/ssh_noise" ] || echo "setsockopt TCP_NODELAY: Operation not supported on socket" >&2
# a -L whose local end is a socket: listen on it while this ssh lives, as ssh does
for a in "$@"; do
  case "$a" in
    /*.sock:*)
      p="${a%%:*}"
      python3 -I -c 'import os,socket,sys;pp=os.getppid();s=socket.socket(socket.AF_UNIX);s.bind(sys.argv[1]);s.listen(5);s.settimeout(0.3)
while os.getppid()==pp:
  try: s.accept()
  except socket.timeout: pass' "$p" &
      while [ ! -S "$p" ]; do sleep 0.05; done ;;
  esac
done
if [ -f "$d/ssh_dies" ]; then
  # a tunnel that dies when the test kills it, saying what ssh says; ssh_dies_once makes only this ssh die, the next lives.
  # The trap is set and the markers are gone before ssh_started shows, so the test never kills it before it can answer.
  [ ! -f "$d/ssh_dies_once" ] || rm -f "$d/ssh_dies" "$d/ssh_dies_once"
  sleep 60 & s=$!
  trap 'kill $s; echo "Timeout, server not responding." >&2; exit 255' TERM
  touch "$d/ssh_started"
  wait
fi
touch "$d/ssh_started"
exec sleep 60
'# | str trim --left | save -f ($d | path join bin ssh)
	# docker: compose config, and buildx as a remote builder would answer. A bake writes its metadata file (a
	# digest per target, the hash of its name) and keeps the tree it ran in, the compose it read and its builder.
	r#'
#!/bin/sh
d="$(dirname "$0")/.."
echo "$*" >> "$d/docker.log"
case "$*" in
  *"compose"*"config --format json"*) env > "$d/compose_env"; [ -z "$DOCKER_CONFIG" ] || readlink "$DOCKER_CONFIG/cli-plugins/docker-compose" >> "$d/compose_plugins"; cat "$d/compose.json" ;;
  *"compose"*"config"*) env > "$d/staged_compose_env"
    # a staged game with a database stage (fixtures/game/Dockerfile.database) answers the stage a tenant's database build is: copy-only, on the base `base_ref` names
    if [ -f "$PWD/Dockerfile.database" ]; then
      ref=$(cat "$d/base_ref" 2>/dev/null || echo "bonitao/mecha-database:0.36.1@sha256:5d6f9f38a065c1c001656b4e667f875145a3179c92af0bd07f6f414c75788598")
      printf 'services:\n  database:\n    build:\n      context: %s\n      dockerfile: Dockerfile.database\n      target: database\n      additional_contexts:\n        base: docker-image://%s\n' "$PWD" "$ref"
    else echo "services: {}"; fi ;;
  "buildx version") echo "github.com/docker/buildx v0 fake" ;;
  "buildx create "*) if [ -f "$d/create_exists" ]; then touch "$d/builder_made"; echo "ERROR: existing instance for pronto-node-build but no append mode" >&2; exit 1; fi; echo "$DOCKER_CONFIG" > "$d/docker_config"; touch "$d/builder_made" ;;
  "buildx inspect "*) if [ -f "$d/builder_absent" ] && [ ! -f "$d/builder_made" ]; then echo "ERROR: no builder" >&2; exit 1; fi; if [ -f "$d/platform_arm" ]; then echo "Platforms:        linux/arm64"; else echo "Platforms:        linux/amd64, linux/amd64/v2, linux/386"; fi ;;
  "buildx rm "*) ;;
  "buildx bake "*)
    pwd > "$d/bake_pwd"
    env > "$d/bake_env"
    # a build before the tunnel and the registry's lease: neither exists yet when a local build bakes
    [ -f "$d/ssh.log" ] && echo yes > "$d/bake_after_tunnel"
    grep -c "registry-lease-" "$d/state/calls.jsonl" > "$d/bake_lease_calls" 2>/dev/null
    cat > "$d/bake_compose"
    find . -type f | sort > "$d/bake_tree"
    if [ -f "$d/bake_fail" ]; then { echo "ERROR: failed to solve"; cat "$d/bake_fail"; } >&2; exit 1; fi
    meta=""; targets=""; skip=0
    for a in "$@"; do
      if [ $skip = 1 ]; then
        skip=0
        [ "$prev" = --metadata-file ] && meta="$a"
        # a tenant's bake writes each target as an OCI archive (--set <t>.output=type=oci,dest=<file>) and pushes nothing
        case "$prev$a" in --set*.output=type=oci,dest=*) tar -cf "${a#*dest=}" -T /dev/null ;; esac
        continue
      fi
      case "$a" in
        buildx|bake) ;;
        -f|--builder|--metadata-file|--set) skip=1; prev="$a" ;;
        -*) ;;
        *) targets="$targets $a" ;;
      esac
    done
    [ -n "$meta" ] || exit 0
    printf '{' > "$meta"; sep=""
    for t in $targets; do
      printf '%s"%s":{"containerimage.digest":"sha256:%s"}' "$sep" "$t" "$(printf %s "$t" | shasum -a 256 | cut -d' ' -f1)" >> "$meta"; sep=","
    done
    printf '}' >> "$meta" ;;
esac
'# | str trim --left | save -f ($d | path join bin docker)
	# crane reads the database image's config from the node's registry
	r#'
#!/bin/sh
d="$(dirname "$0")/.."
echo "$*" >> "$d/crane.log"
# `crane push <layout> <ref>`: the pinned reference it answers, the digest the hash of the reference
case "$1" in
  push) if [ -f "$d/crane_push_fail" ]; then echo "UNAUTHORIZED: fake" >&2; exit 1; fi; grep -c "registry-lease-" "$d/state/calls.jsonl" >> "$d/crane_lease_calls" 2>/dev/null; for a; do ref="$a"; done; printf '%s@sha256:%s\n' "${ref%:*}" "$(printf %s "$ref" | shasum -a 256 | cut -d' ' -f1)"; exit 0 ;;
  copy) exit 0 ;;
  digest) cat "$d/crane_digest" 2>/dev/null || echo "sha256:5d6f9f38a065c1c001656b4e667f875145a3179c92af0bd07f6f414c75788598"; exit 0 ;;
esac
if [ -f "$d/crane_nopg" ]; then echo '{"config":{"Env":["PATH=/bin"]}}'; else echo '{"config":{"Env":["PATH=/bin","PG_MAJOR=17"]}}'; fi
'# | str trim --left | save -f ($d | path join bin crane)
	# curl: the registry answers 200 through the tunnel, unless it is down
	r#'
#!/bin/sh
d="$(dirname "$0")/.."
case "$*" in
  *"/v1.0"*)
    out=""; prev=""; for a in "$@"; do [ "$prev" = "-o" ] && out="$a"; prev="$a"; done
    echo "$*" >> "$d/door_curl.log"
    if [ -f "$d/host_unreachable" ]; then printf 000; exit 6; fi
    if [ -f "$d/probe_502" ]; then echo "bad gateway" > "$out"; printf 502; exit 0; fi
    if [ -f "$d/probe_timeout" ]; then printf 000; exit 28; fi
    case "$*" in
      *"/CRUD/v1.0/metadata"*) if [ -f "$d/upper_open" ]; then echo '{"id":"caddy","runtimeVersion":"1.16.21","components":[]}' > "$out"; printf 200; exit 0; fi ;;
      *"/Img/v1.0-alpha1/metadata"*) if [ -f "$d/upper_img_proxied" ]; then echo 'upstream' > "$out"; printf 403; exit 0; fi ;;
    esac
    case "$*" in
      *"/img/v1.0/metadata"*) if [ -f "$d/img_500" ]; then echo 'ERR_DIRECT_INVOKE failed to resolve address' > "$out"; printf 500; exit 0; fi ;;
      *"/blobs/v1.0-alpha1/metadata"*) if [ -f "$d/blobs_alpha_proxied" ]; then echo 'upstream' > "$out"; printf 403; exit 0; fi ;;
    esac
    case "$*" in
      *"/crud/v1.0/metadata"*) if [ -f "$d/metadata_open" ]; then echo '{"id":"caddy","runtimeVersion":"1.16.21","components":[]}' > "$out"; printf 200; exit 0; fi ;;
      *"/invoke/"*) if [ -f "$d/invoke_by_path" ]; then echo ok > "$out"; printf 200; exit 0; fi ;;
      *"/img/v1.0/metadata"*) if [ -f "$d/img_open" ]; then echo '{"id":"imgproxy","runtimeVersion":"1.16.21"}' > "$out"; printf 200; exit 0; fi ;;
    esac
    case "$*" in
      *"--path-as-is"*) echo "$*" >> "$d/path_as_is.log"; if [ -f "$d/dotdot_open" ]; then echo '{"id":"caddy","runtimeVersion":"1.16.21"}' > "$out"; printf 200; exit 0; fi ;;
    esac
    case "$*" in
      *"/crud/"*) if [ -f "$d/crud_guard" ]; then : > "$out"; printf 404; exit 0; fi; echo '{"code":"PGRST125","message":"Invalid path specified in request URL"}' > "$out"; printf 404; exit 0 ;;
    esac
    echo "404 page not found" > "$out"; printf 404; exit 0 ;;
esac
if [ -f "$d/registry_dead" ]; then printf 000; exit 7; fi
case "$*" in
  *"/blobs/sha256:"*)
    echo "$*" >> "$d/blob_curl.log"
    # What `-w "\n%{http_code} %{size_download}"` makes: a line with the status and the bytes that came. blob_500 / blob_404 /
    # blob_200 / blob_timeout (curl exit 28): every blob answers so. blob_cutoff: 206 with no body, curl exit 18, as distribution
    # <= 3.1.2 answers for a layer its cache lists and the collector deleted; blob_404_once: the same until the registry is restarted.
    # blob_416: the layer (by its digest) answers 416, the answer for an empty blob. A ranged GET otherwise answers 206 and one byte.
    cut() { echo "curl: (18) transfer closed with outstanding read data remaining" >&2; printf '\n206 0'; exit 18; }
    if [ -f "$d/blob_500" ]; then printf '\n500 0'; exit 0; fi
    if [ -f "$d/blob_404" ]; then printf '\n404 0'; exit 0; fi
    if [ -f "$d/blob_200" ]; then printf '\n200 100'; exit 0; fi
    if [ -f "$d/blob_timeout" ]; then echo "curl: (28) Operation timed out" >&2; exit 28; fi
    if [ -f "$d/blob_cutoff" ]; then cut; fi
    if [ -f "$d/blob_404_once" ] && [ ! -f "$d/state/registry_restarted" ]; then cut; fi
    if [ -f "$d/blob_416" ]; then case "$*" in *"blobs/sha256:dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd"*) printf '\n416 0'; exit 0 ;; esac; fi
    printf '\n206 1'; exit 0 ;;
  *"/manifests/sha256:"*)
    echo "$*" >> "$d/manifest_curl.log"
    # the body, then a line with the status: what `-w "\n%{http_code}"` makes. manifest_500, manifest_cutoff (curl exit 18),
    # manifest_404 (always), manifest_404_for (a repo's name: always, for it only), manifest_404_once (until the registry is restarted)
    if [ -f "$d/manifest_cutoff" ]; then echo "curl: (18) transfer closed with outstanding read data remaining" >&2; exit 18; fi
    if [ -f "$d/manifest_500" ]; then printf '\n500'; exit 0; fi
    if [ -f "$d/manifest_404" ]; then printf '\n404'; exit 0; fi
    if [ -f "$d/manifest_404_for" ]; then case "$*" in *"/v2/$(cat "$d/manifest_404_for")/"*) printf '\n404'; exit 0 ;; esac; fi
    if [ -f "$d/manifest_404_once" ] && [ ! -f "$d/state/registry_restarted" ]; then printf '\n404'; exit 0; fi
    if [ -f "$d/manifest_index" ]; then case "$*" in *"manifests/sha256:1111111111111111111111111111111111111111111111111111111111111111") printf '{"manifests":[{"digest":"sha256:2222222222222222222222222222222222222222222222222222222222222222"}]}\n200'; exit 0 ;; esac; fi
    layer_size=20; [ -f "$d/zero_layer" ] && layer_size=0
    printf '{"config":{"digest":"sha256:cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc","size":10},"layers":[{"digest":"sha256:dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd","size":%s}]}\n200' "$layer_size"; exit 0 ;;
esac
printf 200
'# | str trim --left | save -f ($d | path join bin curl)
	# deno registers the OIDC clients (register.ts: it answers the settings it was given, as for a provider whose client id is
	# not "origin") and signs the service token; it is not run for real here, and every call is logged
	"#!/bin/sh\necho \"$*\" >> \"$(dirname \"$0\")/../deno.log\"\ncase \"$*\" in *register.ts*) cat ;; *) cat >/dev/null; echo fake.service.token ;; esac\n" | save -f ($d | path join bin deno)
	# tools the preflight wants on the PATH: they are not run here
	"#!/bin/sh\nexit 0\n" | save -f ($d | path join bin docker-buildx)
	for t in [kubectl sops nc ssh docker crane curl docker-buildx deno] { ^chmod +x ($d | path join bin $t) }
	let compose = {services: {
		database: {}, crud: {}, electric: {}, caddy: {}
		auth: {environment: {OIDC_PROVIDERS: "google"}}
		migrate: {environment: {DATABASE_URL: "postgres://x", REQUIRED_TABLES: "a,b"}}
	}}
	$compose | to json | save -f ($d | path join compose.json)
	{dir: $d, app: ($d | path join $fixture), state: ($d | path join state)}
}

# The environment a run has: the fakes first on the PATH, the fakes' state, upstream's runtime.
def --wrapped in-world [w: record, --runtime: string = "", ...rest]: nothing -> record {
	let path = ([($w.dir | path join bin)] | append $env.PATH)
	with-env {PATH: $path, FAKE_DIR: $w.state, PRONTO_RUNTIME: (if ($runtime | is-empty) { runtime-dir } else { $runtime }), PRONTO_NODE_BUILD_HOME: ($w.dir | path join builder-home), SOPS_AGE_KEY: "AGE-SECRET-KEY-FAKE"} {
		do { cd $w.app; ^$nu.current-exe --no-config-file ...$rest } | complete
	}
}

# What the fake kubectl was asked, one line a call, objects expanded to kind/name.
def calls [w: record]: nothing -> list<string> {
	let f = ($w.state | path join calls.jsonl)
	if not ($f | path exists) { return [] }
	open --raw $f | lines | each {|l| $l | from json } | each {|c|
		let objs = ($c.objects | each {|o| $"($o.kind)/($o.name)" })
		$"($c.args | str join ' ')(if ($objs | is-not-empty) { ' <- ' + ($objs | str join ',') } else { '' })"
	}
}

# The calls that change the cluster, as verb and what: no reads, no dry runs.
def writes [w: record]: nothing -> list<string> {
	calls $w | where {|c| ($c | split row " " | first) in [apply delete annotate rollout] and not ($c | str contains "--dry-run") and not ($c | str contains "rollout status") and not ($c | str contains "registry-lease-") and not ($c | str contains "pronto-release -n") and not ($c | str contains "/leases/pronto-release") and not ($c | str contains "registry-gc-lock") and not ($c | str contains "restart-pending") }
}

def script [w: record, body: string]: nothing -> string {
	$"use ($engine_dir | path join release.nu) *; use ($engine_dir | path join render.nu); use ($engine_dir | path join runtime.nu); ($body)"
}

# The release's inputs, as main reads them.
def inputs [w: record, --preview: string = ""]: nothing -> string {
	$"let app_info = \(runtime resolve-app '($w.app)'\); let node = \(render node-config $app_info.cue_path '($preview)'\); let meta = \(render app-meta $app_info.cue_path '($preview)'\); let compose = \(render compose-config $app_info.dir\); let facts = \(render facts $app_info.dir\); let fwd = {api: 1, buildkit: 2, registry: 3};"
}

def pushed-json [...extra: string]: nothing -> string {
	let digest = "sha256:" + ("a" | fill -c "a" -w 64)
	let svcs = [database crud electric auth caddy migrate] | append $extra
	($svcs | each {|s| [$s {tag: (if $s == "database" { "17" } else { "release" }), digest: $digest}] } | into record) | to nuon
}

def main [] {
	print "Running node release tests...\n"
	test_check_makes_no_write
	test_generator_objects_are_created_once_and_never_applied
	test_a_held_generator_object_is_in_no_apply_or_dry_run_and_its_drift_is_said
	test_secret_hashes_roll_the_readers_of_a_changed_secret_alone
	test_the_release_stamps_the_dapr_configuration_its_deployments_name
	test_a_repaired_dapr_configuration_changes_the_template_and_an_unchanged_one_does_not
	test_a_dapr_configuration_a_deployment_names_that_is_missing_fails_before_the_apply
	test_a_dapr_configuration_read_is_tried_three_times_on_a_transient_failure_and_once_otherwise
	test_the_release_stamps_the_secrets_its_deployments_read_after_the_externalsecrets_are_ready
	test_check_tags_the_database_with_the_live_clusters_postgres_major
	test_check_on_a_missing_namespace_asks_in_default
	test_release_steps_in_order
	test_a_recreate_deployment_loses_an_older_rolling_update_before_the_apply
	test_a_previews_priority_class_is_below_every_pod_and_never_preempts
	test_a_multi_instance_image_change_over_a_long_switchover_delay_is_refused
	test_a_database_changing_image_and_parameters_gets_two_applies_in_order
	test_a_database_changing_only_its_image_gets_one_apply
	test_a_database_whose_restart_stays_pending_keeps_its_image
	test_a_database_on_its_old_configuration_keeps_its_image
	test_a_database_not_healthy_keeps_its_image
	test_a_database_short_of_ready_instances_keeps_its_image
	test_a_database_settles_past_a_pending_restart_and_an_unreadable_status
	test_a_database_instance_under_a_new_name_is_on_the_new_configuration
	test_a_database_whose_configuration_cannot_be_read_is_not_touched
	test_a_tenant_two_step_database_needs_the_pod_proxy
	test_a_tenant_may_not_ask_for_door_egress
	test_a_release_patches_a_recreate_strategy_before_its_apply
	test_a_failed_rollout_undoes_only_the_changed_deployments
	test_a_rollback_to_a_revision_the_history_lacks_fails_with_that_message
	test_the_database_put_back_is_waited_for_and_said
	test_a_configmap_read_fails_on_its_own_switch
	test_scratch_files_go_under_the_runners_temp_folder
	test_no_scratch_file_is_made_outside_the_runners_temp_folder
	test_a_new_deployment_has_nothing_to_undo
	test_a_failed_job_stops_before_the_deployments
	test_a_rejected_dry_run_writes_nothing_of_the_release
	test_operators_that_differ_are_refused_before_any_write
	test_backups_need_their_secret
	test_sops_secrets_go_to_the_namespace_of_the_preview
	test_sops_reads_either_or_both_keychain_identities
	test_an_unreadable_age_key_says_why_security_refused
	test_the_cd_age_key_file_reaches_sops_alone_and_only_when_private
	test_a_preview_decrypts_only_its_own_sops_file
	test_a_preview_without_its_own_sops_file_decrypts_nothing
	test_a_preview_refuses_a_sops_file_that_is_not_its_own
	test_hooks_run_in_the_app_with_the_release_named
	test_the_cluster_part_is_applied_at_step_4b_and_checked_by_a_check
	test_the_engine_refuses_a_cluster_part_for_a_preview_or_a_tenant
	test_quiesce_is_asked_first_and_scaled_after_copy_schema_and_before_the_hook
	test_quiesce_stops_the_writers_between_copy_schema_and_the_jobs_and_step_12_clears_the_record
	test_quiesce_skip_scales_nothing_but_the_hook_runs_and_busy_or_a_bad_answer_stops_the_release
	test_a_failed_hook_job_or_rollout_puts_the_recorded_replicas_back_before_the_undo
	test_check_never_asks_quiesce_when
	test_a_scale_that_fails_part_way_puts_back_what_it_changed
	test_a_restore_that_fails_part_way_names_it_and_restores_the_rest
	test_a_catch_that_cannot_restore_says_so_after_trying_again
	test_a_release_restores_only_its_own_names_and_a_selectorless_deployment_is_refused
	test_a_quiesced_deployment_the_apply_left_at_zero_is_put_back_before_the_record_goes
	test_quiesce_that_cannot_stop_its_pods_in_time_restores_and_fails
	test_a_deployment_that_is_absent_is_neither_scaled_nor_restored
	test_a_release_puts_back_what_a_dead_one_left_quiesced_before_it_applies_anything
	test_unquiesce_writes_only_the_scales_and_goes_with_no_other_flag
	test_empty_quiesce_and_beforejobs_change_nothing
	test_a_tenant_runs_no_beforejobs_hook_and_quiesces_nothing
	test_delete_refuses_the_release_namespace
	test_tunnel_is_opened_once_and_closed_on_a_failure
	test_the_buildkitd_forward_is_a_private_socket_removed_with_the_tunnel
	test_a_unix_socket_answers_only_while_something_listens
	test_the_tunnel_folder_goes_when_the_tunnel_cannot_open
	test_what_ssh_said_leaves_out_the_socket_forward_s_harmless_line
	test_a_temp_folder_with_a_colon_or_a_percent_is_refused_before_ssh_starts
	test_each_release_has_its_own_tunnel_port_and_kubeconfig
	test_ssh_that_is_not_user_at_host_never_runs
	test_a_refused_login_fails_with_ssh_message_and_is_not_asked_again
	test_a_failed_external_command_is_named_in_the_release_error
	test_a_tunnel_that_dies_mid_release_is_named
	test_a_lease_is_deleted_over_a_new_tunnel_when_the_tunnel_died
	test_refusals
	test_the_deployments_domain_is_the_host_the_node_serves
	test_retire_is_deleted_as_kind_dot_group
	test_dry_run_leaves_jobs_an_earlier_release_left_alone
	test_check_and_delete_cannot_be_given_together
	test_preflight_refuses_a_pin_nobody_validated
	test_preflight_needs_its_tools
	test_a_database_that_never_comes_up_gets_its_old_image_back
	test_an_old_database_pod_still_stopping_is_not_put_back_over
	test_a_standby_on_the_new_image_does_not_end_the_wait_for_a_stopping_old_pod
	test_a_lease_lost_while_waiting_for_the_primary_never_puts_the_image_back
	test_a_lease_taken_before_the_put_back_is_not_put_back_over
	test_an_old_pod_stopping_in_its_grace_resets_the_primary_deadline
	test_a_new_image_pod_stopping_never_resets_the_primary_deadline
	test_an_unreadable_lease_before_the_put_back_is_not_put_back_over
	test_a_database_of_standbys_is_waited_for_whole
	test_services_are_built_seeded_rolled_out_and_checked_for_their_sidecar
	test_events_are_built_rendered_rolled_out_and_waited_for
	test_a_lake_login_that_is_not_reconciled_stops_the_release_before_the_writers_roll_out
	test_a_volume_claim_of_another_size_is_refused_before_any_write
	test_a_service_secret_must_be_in_the_sops_file_or_the_namespace
	test_a_seed_file_stays_in_the_app_and_one_configmap_has_one_file
	test_a_failed_read_is_never_taken_for_absent
	test_the_lease_is_renewed_before_the_database_image_is_put_back
	test_serving_prints_the_recorded_commit
	test_a_failed_deployment_read_is_neither_unchanged_nor_changed
	test_a_namespace_the_release_did_not_label_is_not_its_to_touch
	test_rollback_goes_through_every_deployment
	test_barman_and_gateway_api_versions_are_checked
	test_sops_keeps_secrets_alone_and_no_backup_credentials_for_a_preview
	test_a_release_builds_on_the_nodes_buildkitd_and_pushes_to_its_registry
	test_the_build_context_is_the_tree_git_sees
	test_a_local_build_bakes_before_the_tunnel_and_the_lease_and_pushes_with_crane
	test_a_local_build_creates_its_builder_when_it_is_missing
	test_a_failed_crane_push_releases_the_lease_and_removes_the_scratch_folder
	test_a_local_builder_for_another_platform_fails_before_the_tunnel
	test_a_failed_local_bake_opens_no_tunnel_and_leaves_no_scratch_folder
	test_a_local_check_build_pushes_under_the_tag_check
	test_the_door_image_is_built_only_with_the_dapr_guard
	test_untracked_secret_looking_files_are_not_staged
	test_build_include_stages_the_ignored_files_it_names
	test_check_build_pushes_under_check_and_writes_nothing_to_the_cluster
	test_build_alone_is_refused
	test_a_failed_bake_leaves_no_builder_and_no_scratch_folder
	test_a_pushed_digest_the_registry_lost_restarts_it_and_pushes_again
	test_a_digest_still_lost_after_the_restart_fails_before_the_rollout
	test_a_layer_the_registry_lost_under_a_manifest_that_answers_is_found
	test_a_blob_still_cut_off_after_the_restart_fails_the_release
	test_a_blob_that_answers_200_or_416_for_an_empty_one_is_served
	test_an_open_upload_or_a_held_lock_blocks_the_registry_restart
	test_an_answer_that_is_not_a_404_fails_the_release_with_no_restart
	test_another_releases_lease_blocks_the_registry_restart
	test_only_the_image_that_is_missing_is_named
	test_an_index_is_followed_to_its_children_and_their_blobs
	test_the_buildx_nearest_the_front_of_the_path_wins
	test_a_broken_session_names_the_buildx_that_broke_it
	test_preflight_refuses_a_builder_or_a_registry_that_is_not_there
	test_the_registry_prune_reads_what_the_cluster_names
	test_a_failed_read_stops_the_prune_before_it_deletes_anything
	test_a_live_image_that_cannot_be_checked_stops_the_prune
	test_the_collection_waits_for_releases_in_flight
	test_a_stale_lock_is_taken_over_against_its_resource_version
	test_a_dead_collectors_lock_frees_the_node_after_its_short_hold
	test_a_renewing_collector_is_not_taken_over
	test_a_collector_that_lost_its_lock_neither_restarts_nor_goes_on_collecting
	test_a_collection_that_may_still_run_keeps_its_lock
	test_the_registry_pod_comes_from_the_api_and_is_exactly_one
	test_the_in_pod_watchdog_stops_a_collection_whose_lock_is_not_renewed
	test_a_renewal_that_lands_after_the_previous_hold_is_lost
	test_a_renewal_must_leave_the_next_step_its_time
	test_the_prune_stops_before_deleting_a_tag_when_a_renewal_fails
	test_every_keep_tag_delete_is_guarded_by_a_renewal
	test_prune_runs_only_the_maintenance
	test_a_renewal_that_fails_after_the_push_applies_nothing
	test_a_lease_that_stays_does_not_turn_a_live_release_into_a_failure
	test_the_door_must_not_answer_the_dapr_api
	test_a_deferred_prune_exits_four
	test_only_a_confirmed_absence_is_created
	test_the_lock_is_released_against_what_was_read_and_its_failure_is_told
	test_verification_is_invalidated_before_a_release_changes_what_serves
	test_a_failed_provider_export_stops_the_release
	test_a_scan_that_fails_aborts_the_collection_and_a_deferred_one_is_pending
	test_a_file_name_with_a_newline_is_one_name
	test_a_failed_lease_renewal_is_a_warning_and_the_record_starts_unknown
	test_the_apps_compose_plugin_is_the_one_that_renders
	test_the_record_is_the_commit_built_and_serving_agrees
	test_serving_leaves_no_kubeconfig
	test_a_template_accepted_before_its_revision_moves_is_rolled_back
	test_the_registry_restarts_after_its_collection_when_it_caches_blobs
	test_the_prune_outcome_is_recorded_in_the_release_configmap
	test_the_prunes_bookkeeping_never_fails_a_live_release
	test_settling_the_maintenance_frees_only_what_the_prune_may_free
	test_a_database_image_without_pg_major_is_an_explicit_error
	test_adopt_applies_server_side_and_forced
	test_schema_from_copies_the_live_schema_once_and_reads_only
	test_schema_from_carries_the_live_database_comment
	test_a_preview_copied_without_the_comment_is_given_it_once_on_a_later_release
	test_schema_from_is_refused_where_it_cannot_be_read
	test_a_database_read_that_lost_its_end_is_read_again_and_refused_when_it_keeps_losing_it
	test_a_dump_that_arrives_damaged_is_read_again_and_refused_saying_how
	test_the_packing_shell_keeps_the_status_and_hands_back_one_gzip_line
	test_the_dump_client_keeps_its_files_in_a_private_directory_and_removes_it_when_cancelled
	test_a_dump_the_connection_dropped_is_read_again_and_a_command_failure_is_not
	test_the_dump_client_kills_a_kubectl_that_never_exits_and_passes_its_stdin_on
	test_every_module_the_engine_uses_is_one_the_host_writes
	test_a_copy_whose_stream_was_cut_before_its_commit_is_not_taken_as_made
	test_the_remote_shell_keeps_the_status_and_ends_its_output_with_the_closing_line
	test_a_write_whose_closing_line_was_lost_is_unknown_and_one_whose_echo_was_lost_is_rolled_back
	test_database_base
	test_the_clusters_spec_does_not_move_with_the_databases_files
	test_the_initdb_job_replays_the_apps_raw_migrations
	test_a_raw_migration_the_app_names_after_migrate_replays_in_the_postmigrate_job
	test_oidc_clients_are_registered_by_a_runtime_that_has_it_and_never_by_an_older_one
	test_the_programs_release_refusals_stop_a_release
	test_a_program_with_realms_is_refused
	test_release_data_renders_on_the_older_runtimes_schema
	test_release_data_on_the_deployments_runtime
	test_release_data_on_the_providers_runtime_has_no_deployment
	test_release_data_restates_on_either_layout
	test_the_named_release_data_and_a_preview_in_its_own_namespace
	test_the_deployment_the_release_runs_as
	test_the_lake_passwords_never_reach_the_migrate_job
	test_the_migrate_job_runs_as_the_released_deployment
	test_services_upstream_leaves_out_are_not_released
	test_node_auth_oidc_wins_over_the_compose_settings_before_clients_are_registered
	test_node_auth_dev_door_reaches_the_auth_deployments_webauthn_settings
	test_the_dev_door_makes_the_rcs_caddy_dial_auth_without_the_sidecar
	test_the_dev_door_is_held_again_in_trusted_code
	test_a_secret_the_render_makes_is_not_asked_of_a_fresh_namespace
	test_each_hook_renews_the_lease
	test_a_secret_nobody_provides_is_refused_before_anything_is_built
	test_a_second_release_of_a_namespace_is_refused_before_any_write
	test_an_expired_namespace_lease_is_taken_over
	test_a_takeover_that_loses_the_race_is_refused
	test_a_failing_release_whose_lease_was_taken_over_undoes_nothing
	test_a_steal_during_a_job_is_noticed_at_the_next_step_and_undoes_nothing
	test_a_lease_that_cannot_be_read_is_a_warning_and_the_catch_undoes_nothing
	test_a_steal_after_quiesce_leaves_the_other_releases_quiesced_writers_alone
	test_a_fresh_namespace_takes_the_lease_once_its_namespace_exists
	test_the_lease_duration_outlasts_the_longest_wait
	test_a_release_leaves_no_namespace_lease_and_a_failed_one_drops_its_own
	test_a_tenant_whose_role_cannot_hold_the_lease_releases_without_it
	test_a_tenant_release_runs_as_its_publisher_alone
	test_a_tenant_builds_only_on_the_tenants_buildkitd
	test_a_tenant_release_is_refused_before_anything_is_written
	test_a_tenant_namespace_and_push_rights_are_asked_before_anything_is_built
	test_a_tenant_check_writes_nothing
	test_a_tenant_check_whose_lease_cannot_be_deleted_says_it_released_nothing
	test_a_lost_tenant_image_fails_without_a_restart
	test_the_tenant_door_check_runs_as_the_pusher
	test_a_tenants_own_nodemanifests_cannot_write_what_its_publisher_may_not
	test_a_tenants_edited_schema_copy_is_refused
	test_a_tenants_build_include_stays_under_the_app
	test_a_tenants_namespace_is_a_studio_one
	test_a_tenants_issuers_are_the_engines_list
	test_a_tenants_deployment_broker_is_held_to_the_engines_list_on_1_28
	test_a_tenants_node_auth_oidc_is_held_to_the_engines_list_too
	test_the_tenant_door_check_in_the_pod_dials_the_service_and_forwards_to_nothing
	test_a_tenants_compose_files_name_nothing_outside_the_app
	test_a_tenants_release_with_a_syntax_directive_is_refused_before_it_builds
	test_a_tenants_cache_mounts_are_its_namespaces_own_and_its_frontend_is_the_built_in_one
	test_a_tenants_release_builds_only_the_requested_services_and_what_they_build_from
	test_a_tenants_build_keys_that_reach_past_its_context_are_refused
	test_a_tenants_database_base_must_be_one_the_engine_approves
	test_a_tenants_cluster_keeps_the_engines_own_tuning_and_the_bases_uid
	test_a_tenants_release_of_upstreams_render_runs_as_the_databases_owner
	test_a_tenants_database_image_is_put_back_only_where_the_engine_approves_it
	test_a_tenants_workload_never_runs_as_the_account_of_a_cluster_already_in_its_namespace
	test_a_legacy_cluster_with_the_superuser_on_is_taken_off_it_before_the_release_writes
	test_a_migrating_clusters_secret_is_written_by_the_release_but_never_read_by_its_workloads
	test_the_recorded_engine_pin_is_a_regular_file_of_forty_hex_digits
	test_a_tenants_staged_build_paths_are_the_staged_copys
	test_a_tenants_dry_run_with_no_build_needs_the_publisher_kubeconfig_alone
	test_a_tenants_retirement_is_the_engines_to_decide
	test_a_tenants_objects_hand_their_life_to_no_one_and_hold_no_reserved_name
	test_a_tenants_externalsecret_reads_no_store
	test_a_tenants_secret_and_seed_names_are_resource_names_never_options
	test_a_tenants_own_vendored_engine_does_not_copy_the_schema_onto_itself
	test_a_tenants_schema_that_is_not_a_regular_file_is_refused_unread
	test_a_tenants_seed_is_a_file_git_tracks
	test_a_tenants_build_targets_are_names_and_buildx_may_be_dockers_own
	test_a_tenants_env_link_is_refused_and_never_opened
	test_a_tenants_push_rights_are_only_what_its_path_uses
	test_a_tenants_origin_and_preview_are_the_operators
	test_a_tenants_containers_say_allow_privilege_escalation_false
	test_a_tenants_compose_and_bake_see_only_an_allowlisted_environment
	print "\nAll node release tests passed."
}

def test_check_makes_no_write [] {
	print "test --check renders over placeholder digests and writes nothing, builds nothing..."
	let w = (sandbox)
	let r = (in-world $w $release_nu --app $w.app --check)
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	assert equal (writes $w) []
	let all = (calls $w)
	assert ($all | any {|c| $c | str contains "apply --dry-run=server" }) "the objects were asked of the server"
	assert (not ($w.dir | path join docker.log | path exists) or not (open --raw ($w.dir | path join docker.log) | str contains "buildx bake")) "no image was built"
	assert (has $r.stdout "check passed")
	rm -rf $w.dir
}

# The database tag a --check (no --build) renders its Cluster with, after `state` files are put in the world.
def check-database-tag [w: record, state: record, flags: list<string> = []]: nothing -> string {
	for f in ($state | transpose name value) {
		mkdir ($w.state | path join $f.name | path dirname)
		$f.value | save -f ($w.state | path join $f.name)
	}
	let r = (in-world $w $release_nu --app $w.app --check ...$flags)
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	let cluster = (open --raw ($w.state | path join all_objects.jsonl) | lines | each {|l| $l | from json } | flatten | where kind == Cluster | last)
	($cluster.spec.imageName | parse -r '-database:(?<tag>[0-9]+)@' | get tag.0)
}

def test_check_tags_the_database_with_the_live_clusters_postgres_major [] {
	print "test --check without --build tags the placeholder database image with the live Cluster's Postgres major, else the pinned base's..."
	let w = (sandbox)
	assert equal (check-database-tag $w {"pg_major/aprende": "17"}) "17"
	rm -rf $w.dir
	# a preview has no Cluster of its own: the live namespace's is read
	let w = (sandbox)
	assert equal (check-database-tag $w {"pg_major/aprende": "17", "no_cluster/aprende-rc": ""} [--preview rc]) "17"
	rm -rf $w.dir
	# no major anywhere: the pinned base's
	let w = (sandbox)
	assert equal (check-database-tag $w {}) "18"
	rm -rf $w.dir
	# a Cluster whose status is still empty: the tag of its image
	let w = (sandbox)
	assert equal (check-database-tag $w {previous_image: "reg/aprende-database:16@sha256:old"}) "16"
	rm -rf $w.dir
	# a failed read is never taken for absent
	let w = (sandbox)
	"" | save -f ($w.state | path join read_fail_cluster)
	let r = (in-world $w $release_nu --app $w.app --check)
	assert ($r.exit_code != 0) "a failed read of the Cluster stops the check"
	assert (has $r.stderr "cannot tell its Postgres major") $r.stderr
	rm -rf $w.dir
}

def test_check_on_a_missing_namespace_asks_in_default [] {
	print "test --check on a namespace that does not exist yet asks the objects in default, the Namespace as it is..."
	let w = (sandbox)
	let r = (in-world $w $release_nu --app $w.app --check)
	assert equal $r.exit_code 0 $r.stderr
	assert (has $r.stdout "does not exist yet")
	let last = (open --raw ($w.state | path join last_objects.json) | from json)
	assert (($last | where kind != Namespace | all {|o| $o.metadata.namespace == "default" }))
	rm -rf $w.dir
}

def test_a_previews_priority_class_is_below_every_pod_and_never_preempts [] {
	print "test a preview's PriorityClass is below every pod's, global to none and never preempts..."
	let c = (preview-priority-class {priorityClass: "pronto-preview", priority: -1000})
	assert equal $c.kind "PriorityClass"
	assert equal $c.metadata.name "pronto-preview"
	assert equal $c.value (-1000)
	assert equal $c.globalDefault false
	assert equal $c.preemptionPolicy "Never"
}

# brawl-chess-metrics-export, 2026-12-03: an older client-side apply left `rollingUpdate` on a Deployment the render makes Recreate, and a
# forced server-side apply keeps it (another manager's), so the apiserver refused the release's apply.
def test_a_recreate_deployment_loses_an_older_rolling_update_before_the_apply [] {
	print "test a Recreate Deployment that still carries an older rollingUpdate is patched to Recreate alone, as a dry run under --check..."
	let w = (sandbox)
	# metrics-export is the Recreate Deployment production carried the older rollingUpdate on
	with-services $w
	let probe = (in-world $w $release_nu --app $w.app --check)
	assert equal $probe.exit_code 0 $"($probe.stdout)\n($probe.stderr)"
	let rec = (open --raw ($w.state | path join all_objects.jsonl) | lines | each {|l| $l | from json } | flatten | where kind == Deployment
		| where {|o| ($o | get -o spec.strategy.type) == "Recreate" } | get metadata.name | uniq)
	assert ($rec | is-not-empty) "the fixture renders a Recreate Deployment"
	let name = ($rec | first)
	mkdir ($w.state | path join rolling)
	"" | save -f ($w.state | path join rolling $name)
	"1" | save -f ($w.state | path join revision $name)
	rm -f ($w.state | path join calls.jsonl)
	# a check asks the patch as a server dry run and the strategy stays
	let c = (in-world $w $release_nu --app $w.app --check)
	assert equal $c.exit_code 0 $"($c.stdout)\n($c.stderr)"
	assert ((calls $w) | any {|l| ($l | str starts-with $"patch deployment ($name)") and ($l | str contains "--type=json") and ($l | str contains "--dry-run=server") }) "the check asks the patch as a dry run"
	assert (not ((calls $w) | any {|l| ($l | str contains "apply --dry-run=server") and ($l | str contains $"Deployment/($name)") })) "the migrating Deployment is asked as the patch, not the refused apply"
	assert ($w.state | path join rolling $name | path exists) "a check changes nothing"
	# a Deployment the render makes Recreate and the node already holds as Recreate is not patched
	rm -f ($w.state | path join rolling $name)
	rm -f ($w.state | path join calls.jsonl)
	let quiet = (in-world $w $release_nu --app $w.app --check)
	assert equal $quiet.exit_code 0
	assert (not ((calls $w) | any {|l| $l | str starts-with "patch deployment" })) "nothing to migrate, nothing patched"
	rm -rf $w.dir
}

# Each apply that carried the database Cluster, in order: whether it was a server dry run, and the image it named.
def cluster-applies [w: record]: nothing -> list {
	if not ($w.state | path join all_objects.jsonl | path exists) { return [] }
	let calls = (open --raw ($w.state | path join calls.jsonl) | lines | each {|l| $l | from json } | where {|c| ($c.objects | is-not-empty) })
	let sent = (open --raw ($w.state | path join all_objects.jsonl) | lines | each {|l| $l | from json })
	$calls | zip $sent | where {|p| ($p.0.args | first) == "apply" and ($p.1 | any {|o| $o.kind? == "Cluster" }) } | each {|p|
		{dry: ($p.0.args | any {|a| $a | str starts-with "--dry-run" }), image: ($p.1 | where kind == Cluster | first | get spec.imageName)}
	}
}

# The rendered Cluster's postgresql.parameters, as a check sends them, written as the node's (cluster_params) with `change` applied.
def seed-cluster-params [w: record, change: closure] {
	let probe = (in-world $w $release_nu --app $w.app --check)
	assert equal $probe.exit_code 0 $"($probe.stdout)\n($probe.stderr)"
	let c = (open --raw ($w.state | path join all_objects.jsonl) | lines | each {|l| $l | from json } | flatten | where kind == Cluster | last)
	do $change $c.spec.postgresql.parameters | to json --raw | save -f ($w.state | path join cluster_params)
	rm -f ($w.state | path join calls.jsonl) ($w.state | path join all_objects.jsonl)
}

# A world whose database changes both its image and its parameters: the node's Cluster runs an older image, with max_wal_senders other than the render's.
def two-step-world [--instances: int = 1]: nothing -> record {
	let w = (sandbox)
	if $instances > 1 { $"\nNode: database: instances: ($instances)\n" | save --append ($w.app | path join release.cue) }
	seed-cluster-params $w {|p| $p | upsert max_wal_senders "1" }
	"reg/aprende-database:17@sha256:old" | save -f ($w.state | path join previous_image)
	$w
}

def release-of [w: record, --waits: int = 0, ...extra: string]: nothing -> record {
	let release = $"release-app $app_info $node $meta $compose $facts [] (pushed-json ...$extra)"
	let body = if $waits > 0 { with-node $w $"upsert waits.primary ($waits) | upsert waits.standbys ($waits)" $release } else { $"(inputs $w) ($release)" }
	in-world $w -c (script $w $body)
}

def status-reads [w: record]: nothing -> int { calls $w | where {|l| $l | str contains "/proxy/pg/status" } | length }

# Per pod counts (unreadable, pending, stale) that the fake spends one a read, after the Cluster's first real apply.
def seed-pod [w: record, what: string, pod: string, n: int] {
	mkdir ($w.state | path join $what)
	$"($n)" | save -f ($w.state | path join $what $pod)
}

# A configuration step that never settles: the release fails at its deadline naming `says`, with only the live-image apply made.
def assert-never-settles [w: record, says: string] {
	let r = (release-of $w --waits 1)
	assert ($r.exit_code != 0) $"($says): the release passed"
	assert (has $r.stderr "did not settle on its new parameters within 2 s") $r.stderr
	assert (has $r.stderr $says) $r.stderr
	assert (has $r.stderr "The new parameters are applied and stay; the database image was not changed") $r.stderr
	assert equal (cluster-applies $w | where not dry | get image) ["reg/aprende-database:17@sha256:old"] $says
}

# PRONTO-2918: an image switchover waited out CloudNativePG's default switchoverDelay (3600 s).
def switchover-cluster [fields: record]: nothing -> record {
	{metadata: {name: "aprende-db"}, spec: ({instances: 3, primaryUpdateMethod: "switchover", imageName: "reg/db:old", postgresql: {parameters: {max_connections: "200"}}} | merge $fields)}
}

def test_a_multi_instance_image_change_over_a_long_switchover_delay_is_refused [] {
	print "test a multi-instance Cluster whose image changes over a live switchoverDelay past 300 s is refused, and lowering it first is allowed..."
	let live = (switchover-cluster {})
	let render = (switchover-cluster {imageName: "reg/db:new"})
	# no live delay is CloudNativePG's 3600 s; a render that keeps it is refused
	let e = (try { cluster-steps $render $live; "" } catch {|e| $e.msg })
	assert ($e | str contains "Lower switchoverDelay first") $e
	let e2 = (try { cluster-steps ($render | upsert spec.switchoverDelay 3600) ($live | upsert spec.switchoverDelay 3600); "" } catch {|e| $e.msg })
	assert ($e2 | str contains "Lower switchoverDelay first") $e2
	# a restart-needing parameter is refused too
	let e3 = (try { cluster-steps (switchover-cluster {postgresql: {parameters: {max_connections: "300"}}}) $live; "" } catch {|e| $e.msg })
	assert ($e3 | str contains "Lower switchoverDelay first") $e3
	# a render that lowers it: its own first step on the live image and parameters, then the release as before
	let lowered = ($render | upsert spec.switchoverDelay 120)
	assert equal (delay-step $lowered $live) 120
	assert equal (cluster-steps $lowered $live) [$lowered]
	# the live one already short, a single instance, and a change that restarts nothing need no guard or step
	let short = ($live | upsert spec.switchoverDelay 120)
	assert equal (cluster-steps $render $short) [$render]
	assert equal (delay-step $lowered $short) null
	assert equal (cluster-steps (switchover-cluster {instances: 1, imageName: "reg/db:new"}) (switchover-cluster {instances: 1})) [(switchover-cluster {instances: 1, imageName: "reg/db:new"})]
	assert equal (cluster-steps (switchover-cluster {resources: {}}) $live) [(switchover-cluster {resources: {}})]
	assert equal (delay-step (switchover-cluster {switchoverDelay: 120}) $live) null
	guard-switchover null $live
	# scaling to one instance restarts in place: no switchover, so no guard, and the render has no delay to lower
	let one = (switchover-cluster {instances: 1, imageName: "reg/db:new"} | reject spec.primaryUpdateMethod)
	assert equal (cluster-steps $one $live) [$one]
}

# brawl-chess-db, 2026-12-03: CloudNativePG refuses a new image and new parameters in one change (switchover), so the parameters go first, on the
# live image, and the image only once every instance runs them.
def test_a_database_changing_image_and_parameters_gets_two_applies_in_order [] {
	print "test a database whose image and parameters both change is applied twice, parameters first on the live image, then the image..."
	let w = (two-step-world)
	# the namespace exists, the release's, so the check reads the node's Cluster
	{"pronto.dev/release": "aprende"} | to json | save -f ($w.state | path join namespaces aprende)
	# a check asks the first step, on the live image, and says the second
	let c = (in-world $w $release_nu --app $w.app --check)
	assert equal $c.exit_code 0 $"($c.stdout)\n($c.stderr)"
	assert equal (cluster-applies $w | get image) ["reg/aprende-database:17@sha256:old"]
	assert (has $c.stdout "a second apply of its image") $c.stdout
	rm -f ($w.state | path join calls.jsonl) ($w.state | path join all_objects.jsonl)
	let r = (release-of $w)
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	let real = (cluster-applies $w | where not dry)
	assert equal ($real | length) 2 ($real | to nuon)
	assert equal $real.0.image "reg/aprende-database:17@sha256:old"
	assert ($real.1.image != "reg/aprende-database:17@sha256:old") ($real | to nuon)
	# one read before any write, then two settled reads in a row
	assert ((status-reads $w) >= 3) $"status read (status-reads $w) times"
	assert (has $r.stdout "its parameters are in effect; now its image") $r.stdout
	rm -rf $w.dir
}

def test_a_database_changing_only_its_image_gets_one_apply [] {
	print "test a database whose parameters are unchanged gets its new image in one apply, with no wait between..."
	let w = (sandbox)
	seed-cluster-params $w {|p| $p }
	"reg/aprende-database:17@sha256:old" | save -f ($w.state | path join previous_image)
	let r = (release-of $w)
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	let real = (cluster-applies $w | where not dry)
	assert equal ($real | length) 1 ($real | to nuon)
	assert ($real.0.image != "reg/aprende-database:17@sha256:old")
	assert equal (status-reads $w) 0 "no configuration wait"
	rm -rf $w.dir
}

def test_a_database_whose_restart_stays_pending_keeps_its_image [] {
	print "test a configuration step whose restart stays pending fails before the image is applied, naming it..."
	let w = (two-step-world)
	seed-pod $w pending db-1 1000
	assert-never-settles $w "db-1 pending a restart"
	rm -rf $w.dir
}

def test_a_database_on_its_old_configuration_keeps_its_image [] {
	print "test a configuration step whose instance keeps its old configuration fails before the image is applied, naming it..."
	let w = (two-step-world)
	seed-pod $w stale db-1 1000
	assert-never-settles $w "db-1 still on its old configuration"
	rm -rf $w.dir
}

def test_a_database_not_healthy_keeps_its_image [] {
	print "test a configuration step whose Cluster never reports healthy fails before the image is applied, naming the phase..."
	let w = (two-step-world)
	"Applying configuration" | save -f ($w.state | path join cluster_phase)
	assert-never-settles $w "phase 'Applying configuration'"
	rm -rf $w.dir
}

def test_a_database_short_of_ready_instances_keeps_its_image [] {
	print "test a configuration step with fewer ready instances than the Cluster's fails before the image is applied, naming the count..."
	let w = (two-step-world --instances 3)
	"2" | save -f ($w.state | path join cluster_instances_ready)
	assert-never-settles $w "2 of 3 instances ready"
	rm -rf $w.dir
}

def test_a_database_settles_past_a_pending_restart_and_an_unreadable_status [] {
	print "test a configuration step waits through a pending restart and a status that cannot be read for a while, then applies the image..."
	let w = (two-step-world)
	seed-pod $w unreadable db-1 2
	seed-pod $w pending db-1 1
	let r = (release-of $w)
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	assert equal (cluster-applies $w | where not dry | length) 2
	# one read before, two unreadable, one pending, two settled
	assert ((status-reads $w) >= 6) $"status read (status-reads $w) times"
	rm -rf $w.dir
}

def test_a_database_instance_under_a_new_name_is_on_the_new_configuration [] {
	print "test an instance the configuration step replaced under a new name counts as on the new configuration..."
	let w = (two-step-world)
	"db-4" | save -f ($w.state | path join instance_names_after)
	let r = (release-of $w)
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	assert equal (cluster-applies $w | where not dry | length) 2
	rm -rf $w.dir
}

def test_a_database_whose_configuration_cannot_be_read_is_not_touched [] {
	print "test an unreadable instance status, or one with no configuration hash, stops a two-step release before anything is written..."
	for row in [{file: status_fail, says: "reading the status of db-1 (cluster/aprende-db) failed, so the database's configuration change cannot be waited for: Error from server (ServiceUnavailable)"} {file: empty_hash, says: "this CloudNativePG reports no loadedConfigurationHash"}] {
		let w = (two-step-world)
		"" | save -f ($w.state | path join $row.file)
		let r = (release-of $w)
		assert ($r.exit_code != 0) $row.file
		assert (has $r.stderr $row.says) $r.stderr
		assert equal (writes $w) [] $row.file
		assert equal (cluster-applies $w | where not dry) [] $row.file
		rm -rf $w.dir
	}
}

def test_a_tenant_two_step_database_needs_the_pod_proxy [] {
	print "test a tenant's database whose image and parameters both change is refused, in a check too, when its publisher may not get pods/proxy..."
	let w = (tenant-world)
	{x: "1"} | to json --raw | save -f ($w.state | path join cluster_params)
	"reg/game-database:17@sha256:old" | save -f ($w.state | path join previous_image)
	"get pods --subresource=proxy" | save -f ($w.state | path join auth_deny)
	for flags in [[] [--check]] {
		let r = (tenant-release $w ...$flags)
		assert ($r.exit_code != 0) $"($flags) was not refused"
		assert (has $r.stderr "which this publisher may not get in") $r.stderr
		assert equal (writes $w) [] ($flags | to nuon)
	}
	rm -rf $w.dir
}

def test_a_tenant_may_not_ask_for_door_egress [] {
	print "test a tenant's release that sets Node.doorEgress is refused, not ignored..."
	let w = (tenant-world)
	"\nNode: doorEgress: true\n" | save --append ($w.app | path join release.cue)
	let r = (tenant-release $w --check)
	assert ($r.exit_code != 0) "doorEgress was not refused"
	assert (has $r.stderr "Node.doorEgress is the operator's") $r.stderr
	assert equal (writes $w) []
	rm -rf $w.dir
}

# The real release of a Recreate Deployment that still carries an older rollingUpdate: the patch, not a dry run, before its apply, and the field gone.
def test_a_release_patches_a_recreate_strategy_before_its_apply [] {
	print "test a release patches an older rollingUpdate off a Recreate Deployment before it applies it..."
	let w = (sandbox)
	with-services $w
	let probe = (in-world $w $release_nu --app $w.app --check)
	assert equal $probe.exit_code 0 $"($probe.stdout)\n($probe.stderr)"
	let name = (open --raw ($w.state | path join all_objects.jsonl) | lines | each {|l| $l | from json } | flatten | where kind == Deployment
		| where {|o| ($o | get -o spec.strategy.type) == "Recreate" } | get metadata.name | first)
	mkdir ($w.state | path join rolling)
	"" | save -f ($w.state | path join rolling $name)
	"1" | save -f ($w.state | path join revision $name)
	rm -f ($w.state | path join calls.jsonl) ($w.state | path join all_objects.jsonl)
	let r = (release-of $w flagd notifier rclone-s3 imgproxy)
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	let log = (calls $w | enumerate)
	let patch = ($log | where {|e| ($e.item | str starts-with $"patch deployment ($name)") and ($e.item | str contains "--type=json") and not ($e.item | str contains "--dry-run") })
	let apply = ($log | where {|e| ($e.item | str starts-with "apply ") and not ($e.item | str contains "--dry-run") and ($e.item | str contains $"Deployment/($name)") })
	assert ($patch | is-not-empty) "the release patched the strategy"
	assert ($apply | is-not-empty) "the release applied the Deployment"
	assert (($patch | first | get index) < ($apply | first | get index)) "the patch comes before the Deployment's apply"
	assert (not ($w.state | path join rolling $name | path exists)) "the rollingUpdate is gone"
	rm -rf $w.dir
}

def test_release_steps_in_order [] {
	print "test a release applies the namespace, secrets, objects, jobs, roles, deployments and records, in upstream's order..."
	let w = (sandbox)
	"apiVersion: v1\nkind: Secret\nmetadata:\n  name: aprende-secrets\ndata:\n  K: dg==\n" | save -f ($w.dir | path join sops.yaml)
	"" | save -f ($w.app | path join secrets.metal.enc.yaml)
	let r = (in-world $w -c (script $w $"(inputs $w) let secrets = \(preflight $app_info $node $fwd\); release-app $app_info $node $meta $compose $facts $secrets (pushed-json)"))
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	let log = (writes $w)
	let kinds = ($log | each {|c| $c | split row " " | first })
	# the first writes: the Namespace, then the SOPS Secret, then every object but Deployments and Jobs
	assert ($log.0 | str starts-with "apply --server-side --force-conflicts --field-manager=pronto-release -f - <- Namespace/aprende") $log.0
	assert ($log.1 | str starts-with "apply --server-side --force-conflicts --field-manager=pronto-sops") $log.1
	assert (has $log.1 "Secret/aprende-secrets")
	assert ($log.2 | str starts-with "apply --server-side --force-conflicts --field-manager=pronto-release -f -")
	assert (not ($log.2 | str contains "Deployment/")) "no Deployment before the jobs"
	assert (not ($log.2 | str contains "Job/"))
	# jobs in jobOrder, each replacing the last release's
	let job_lines = ($log | enumerate | where {|e| $e.item =~ "(delete job|Job/)" })
	assert equal ($job_lines | get item | each {|l| $l | str replace -r "^.*(aprende-[a-z]+).*$" "$1" }) [aprende-initdb aprende-initdb aprende-migrate aprende-migrate]
	let at = {|pat| $log | enumerate | where {|e| $e.item =~ $pat } | get index | first }
	let annotate = (do $at "annotate cluster.postgresql.cnpg.io/aprende-db")
	let deployments = (do $at "Deployment/aprende-crud")
	assert (($job_lines | last | get index) < $annotate) "jobs before the roles"
	assert ($annotate < $deployments) "roles before the deployments"
	assert (($log | last) | str starts-with "apply --server-side --force-conflicts --field-manager=pronto-release -f - <- ConfigMap/pronto-release") ($log | last)
	assert ((calls $w) | any {|c| $c | str contains "rollout status deployment/aprende-crud" })
	assert (has $r.stdout "[SUCCESS] Released aprende")
	# the echo hook ran after the jobs: its output is in the log
	assert (has $r.stdout "restate")
	rm -rf $w.dir
}

def test_a_failed_rollout_undoes_only_the_changed_deployments [] {
	print "test a failed rollout puts back the Deployments the release changed, not the unchanged one..."
	let w = (sandbox)
	for n in [crud electric auth caddy] { "3" | save -f ($w.state | path join revision $"aprende-($n)") }
	"aprende-caddy" | save -f ($w.state | path join unchanged)
	"aprende-electric" | save -f ($w.state | path join rollout_fail)
	let r = (in-world $w -c (script $w $"(inputs $w) release-app $app_info $node $meta $compose $facts [] (pushed-json)"))
	assert ($r.exit_code != 0)
	assert (has $r.stderr "exceeded its progress deadline") $r.stderr
	assert (has $r.stderr "rolled back aprende-crud, aprende-electric, aprende-auth") $r.stderr
	let undone = (calls $w | where {|c| $c | str starts-with "rollout undo" })
	assert equal $undone ["rollout undo deployment/aprende-crud -n aprende --to-revision=3" "rollout undo deployment/aprende-electric -n aprende --to-revision=3" "rollout undo deployment/aprende-auth -n aprende --to-revision=3"]
	assert (not ((calls $w) | any {|c| $c | str contains "ConfigMap/pronto-release" })) "a failed release records nothing"
	rm -rf $w.dir
}

def test_a_rollback_to_a_revision_the_history_lacks_fails_with_that_message [] {
	print "test rollout undo --to-revision N fails when N is not in the Deployment's history, and puts it back as a new revision when it is..."
	let w = (sandbox)
	"4" | save -f ($w.state | path join revision aprende-crud)
	mkdir ($w.state | path join history)
	"1 2 4" | save -f ($w.state | path join history aprende-crud)
	let r = (in-world $w -c (script $w $"use ($engine_dir | path join rollback.nu); rollback undo [{name: aprende-crud, revision: 3}] aprende | to json --raw"))
	assert equal $r.exit_code 0 $r.stderr
	let out = ($r.stdout | lines | last | from json)
	assert equal $out.undone []
	assert (has ($out.failed | first | get why) "unable to find specified revision 3 in history") $r.stdout
	"1 3 4" | save -f ($w.state | path join history aprende-crud)
	let ok = (in-world $w -c (script $w $"use ($engine_dir | path join rollback.nu); rollback undo [{name: aprende-crud, revision: 3}] aprende | to json --raw"))
	let good = ($ok.stdout | lines | last | from json)
	assert equal [$good.undone $good.failed] [["aprende-crud"] []]
	assert equal (open --raw ($w.state | path join revision aprende-crud)) "5" "a rollback is a new revision"
	assert equal (open --raw ($w.state | path join history aprende-crud) | str trim) "1 4 5" "the revision rolled back to leaves the history as the new one is added"
	let again = (in-world $w -c (script $w $"use ($engine_dir | path join rollback.nu); rollback undo [{name: aprende-crud, revision: 3}] aprende | to json --raw"))
	assert (has (($again.stdout | lines | last | from json).failed | first | get why) "unable to find specified revision 3 in history") $again.stdout
	assert equal (open --raw ($w.state | path join revision aprende-crud)) "5" "a refused undo changes nothing"
	let direct = (in-world $w -c (script $w $"use ($engine_dir | path join rollback.nu); rollback undo [{name: aprende-crud, revision: 5, generation: 0}] aprende | to json --raw"))
	assert equal (($direct.stdout | lines | last | from json).undone) ["aprende-crud"] "undo to the current revision is a no-op that exits 0"
	assert equal (open --raw ($w.state | path join revision aprende-crud)) "5" "and moves nothing"
	rm -rf $w.dir
}

def test_a_new_deployment_has_nothing_to_undo [] {
	print "test a first release that fails has no earlier revision to go back to..."
	let w = (sandbox)
	"aprende-crud" | save -f ($w.state | path join rollout_fail)
	let r = (in-world $w -c (script $w $"(inputs $w) release-app $app_info $node $meta $compose $facts [] (pushed-json)"))
	assert ($r.exit_code != 0)
	assert equal (calls $w | where {|c| $c | str starts-with "rollout undo" }) []
	assert ("delete deployment aprende-crud -n aprende --ignore-not-found" in (calls $w)) "a Deployment the failed release created is deleted, not left rolling out"
	rm -rf $w.dir
}

def test_a_failed_job_stops_before_the_deployments [] {
	print "test a Job that fails stops the release before any Deployment is applied..."
	let w = (sandbox)
	"" | save -f ($w.state | path join job_fail)
	let r = (in-world $w -c (script $w $"(inputs $w) release-app $app_info $node $meta $compose $facts [] (pushed-json)"))
	assert ($r.exit_code != 0)
	assert (has $r.stderr "did not complete") $r.stderr
	assert (has $r.stderr "the wait for the database of job/") "the wait's own logs are printed when a Job fails"
	assert (has $r.stderr "database:5432 - no response") $r.stderr
	assert (not ((writes $w) | any {|c| $c | str contains "Deployment/" })) "no Deployment was applied"
	rm -rf $w.dir
}

def test_a_rejected_dry_run_writes_nothing_of_the_release [] {
	print "test the server's refusal of an object stops the release after the Namespace and before the rest..."
	let w = (sandbox)
	"Cluster" | save -f ($w.state | path join reject)
	let r = (in-world $w -c (script $w $"(inputs $w) release-app $app_info $node $meta $compose $facts [] (pushed-json)"))
	assert ($r.exit_code != 0)
	assert (has $r.stderr "admission webhook denied") $r.stderr
	assert equal (writes $w | length) 1
	rm -rf $w.dir
}

def test_operators_that_differ_are_refused_before_any_write [] {
	print "test a node whose Dapr is not the version the schema was written for refuses the release..."
	let w = (sandbox)
	{"dapr-operator": "docker.io/daprio/operator:1.14.4"} | to json | save -f ($w.state | path join operators.json)
	let r = (in-world $w -c (script $w $"(inputs $w) preflight $app_info $node $fwd"))
	assert ($r.exit_code != 0)
	assert (has $r.stderr "dapr: the node runs 1.14.4, the engine's schema is written for 1.16.21") $r.stderr
	assert equal (writes $w) []
	rm -rf $w.dir
}

def test_backups_need_their_secret [] {
	print "test backups without their credentials' Secret refuse the release before any write..."
	let w = (sandbox)
	let body = (inputs $w) + " let node = ($node | upsert backups {credentials: 'aprende-backup-s3', bucket: 'b', path: 'p'}); preflight $app_info $node $fwd"
	let r = (in-world $w -c (script $w $body))
	assert ($r.exit_code != 0)
	assert (has $r.stderr "aprende-backup-s3, which is neither in the SOPS file nor in aprende") $r.stderr
	# present in the namespace: passes
	mkdir ($w.state | path join secrets)
	"" | save -f ($w.state | path join secrets aprende-backup-s3)
	let ok = (in-world $w -c (script $w $body))
	assert equal $ok.exit_code 0 $ok.stderr
	rm -rf $w.dir
}

def test_sops_secrets_go_to_the_namespace_of_the_preview [] {
	print "test the SOPS Secrets are decrypted in memory and put in the preview's namespace..."
	let w = (sandbox)
	"apiVersion: v1\nkind: Secret\nmetadata:\n  name: a\n  namespace: aprende\n---\napiVersion: v1\nkind: Secret\nmetadata:\n  name: b\n" | save -f ($w.dir | path join sops.yaml)
	let r = (in-world $w -c $"use ($engine_dir | path join release.nu) [decrypt-secrets]; decrypt-secrets 'x.enc.yaml' aprende-rc | get metadata.namespace | to json --raw")
	assert equal $r.exit_code 0 $r.stderr
	assert equal ($r.stdout | str trim) '["aprende-rc","aprende-rc"]'
	rm -rf $w.dir
}

def test_sops_reads_either_or_both_keychain_identities [] {
	print "test SOPS gets each available Keychain identity, one per line, and refuses a locked second item..."
	let w = (sandbox)
	"apiVersion: v1\nkind: Secret\nmetadata:\n  name: a\n" | save -f ($w.dir | path join sops.yaml)
	let bin = ($w.dir | path join bin)
	r#'
#!/bin/sh
case "$3" in
  pronto-sops-age) echo classic; exit "$CLASSIC_STATUS" ;;
  pronto-sops-age-pq) echo hybrid; exit "$PQ_STATUS" ;;
  *) exit 1 ;;
esac
'# | str trim --left | save -f ($bin | path join security)
	^chmod +x ($bin | path join security)
	let path = ([$bin] ++ $env.PATH | str join (char esep))
	for c in [[classic pq expected]; [0 0 "classic\nhybrid"] [44 0 hybrid] [0 44 classic] [0 36 null]] {
		let r = (with-env {PATH: $path, SOPS_AGE_KEY: "", PRONTO_CD_AGE_KEY_FILE: "", CLASSIC_STATUS: ($c.classic | into string), PQ_STATUS: ($c.pq | into string)} {
			do { ^$nu.current-exe --no-config-file -c $"use ($engine_dir | path join release.nu) [decrypt-secrets]; decrypt-secrets 'x.enc.yaml' ns | length" } | complete
		})
		let received = ($w.dir | path join sops.key)
		if $c.expected == null {
			assert ($r.exit_code != 0 and (has $r.stderr "pronto-sops-age-pq") and (has $r.stderr "security exit 36")) $r.stderr
			assert (not ($received | path exists)) "sops ran with a partial keyring"
		} else {
			assert equal $r.exit_code 0 $r.stderr
			assert equal (open --raw $received) ($c.expected + "\n")
			rm $received
		}
	}
	rm -rf $w.dir
}

def test_the_cd_age_key_file_reaches_sops_alone_and_only_when_private [] {
	print "test a cd job's age key file is read for sops only, and refused unless a regular file only its owner can read (PRONTO-2540)..."
	let w = (sandbox)
	"apiVersion: v1\nkind: Secret\nmetadata:\n  name: a\n" | save -f ($w.dir | path join sops.yaml)
	# built here, not written out: the fake is no credential, and nothing in this file looks like one
	let fake = ("AGE-SECRET-KEY-1" + "FAKEFAKEFAKE")
	let key = ($w.dir | path join cd.key)
	let run = {|file|
		let path = ([($w.dir | path join bin)] ++ $env.PATH | str join (char esep))
		with-env {PATH: $path, SOPS_AGE_KEY: "", PRONTO_CD_AGE_KEY_FILE: $file} {
			do { ^$nu.current-exe --no-config-file -c $"use ($engine_dir | path join release.nu) [decrypt-secrets]; decrypt-secrets 'x.enc.yaml' ns | length" } | complete
		}
	}
	$fake | save -f $key
	^chmod 600 $key
	let ok = (do $run $key)
	assert equal $ok.exit_code 0 $ok.stderr
	assert equal (open --raw ($w.dir | path join sops.key) | str trim) $fake "sops did not get the file's key"
	assert (not (has $ok.stdout $fake)) "the key reached the engine's output"
	^chmod 644 $key
	let loose = (do $run $key)
	assert ($loose.exit_code != 0)
	assert (has $loose.stderr "mode rw-r--r--") $loose.stderr
	assert (not (has $loose.stderr $fake)) "the key leaked into the error"
	^chmod 600 $key
	let link = ($w.dir | path join link.key)
	^ln -s $key $link
	let linked = (do $run $link)
	assert ($linked.exit_code != 0)
	assert (has $linked.stderr "not a regular file") $linked.stderr
	# a folder others can write is refused: a rename there could swap the file between the check and the read
	^chmod 777 $w.dir
	let open_dir = (do $run $key)
	^chmod 755 $w.dir
	assert ($open_dir.exit_code != 0)
	assert (has $open_dir.stderr "writable by its group or others") $open_dir.stderr
	# an ACL on the file is refused (BSD ACLs: macOS only, where the cd runners are; Linux's chmod has no +a)
	if $nu.os-info.name == "macos" {
		^chmod +a "everyone allow read" $key
		let acl = (do $run $key)
		^chmod -N $key
		assert ($acl.exit_code != 0)
		assert (has $acl.stderr "has an ACL") $acl.stderr
	}
	# no default path: with the variable unset (hidden, not empty), a file at the old default is ignored and the Keychain is asked (the sandbox's
	# `security` answers 44)
	let home = ($w.dir | path join home)
	mkdir ($home | path join .config pronto)
	$fake | save -f ($home | path join .config pronto cd-sops-age.key)
	^chmod 600 ($home | path join .config pronto cd-sops-age.key)
	let path = ([($w.dir | path join bin)] ++ $env.PATH | str join (char esep))
	let nodefault = (with-env {PATH: $path, HOME: $home, SOPS_AGE_KEY: ""} { do { hide-env -i PRONTO_CD_AGE_KEY_FILE; ^$nu.current-exe --no-config-file -c $"use ($engine_dir | path join release.nu) [decrypt-secrets]; decrypt-secrets 'x.enc.yaml' ns | length" } | complete })
	assert ($nodefault.exit_code != 0)
	assert (has $nodefault.stderr "security exit 44") $nodefault.stderr
	assert (not (has $nodefault.stderr $fake)) "the key leaked into the error"
	# a folder with an ACL is refused (macOS only, as above)
	if $nu.os-info.name == "macos" {
		^chmod +a "everyone allow list" $w.dir
		let dir_acl = (do $run $key)
		^chmod -N $w.dir
		assert ($dir_acl.exit_code != 0)
		assert (has $dir_acl.stderr "folder") $dir_acl.stderr
		assert (has $dir_acl.stderr "has an ACL") $dir_acl.stderr
	}
	# a relative path is made absolute before the checks: from the key's own folder it reads like the absolute one
	let rel = (with-env {PATH: $path, SOPS_AGE_KEY: "", PRONTO_CD_AGE_KEY_FILE: "cd.key"} { do { cd $w.dir; ^$nu.current-exe --no-config-file -c $"use ($engine_dir | path join release.nu) [decrypt-secrets]; decrypt-secrets 'x.enc.yaml' ns | length" } | complete })
	assert equal $rel.exit_code 0 $rel.stderr
	"not a key\n" | save -f $key
	let bad = (do $run $key)
	assert ($bad.exit_code != 0)
	assert (has $bad.stderr "holds no age secret key") $bad.stderr
	rm -rf $w.dir
}

def test_an_unreadable_age_key_says_why_security_refused [] {
	print "test a Keychain item security cannot read names its exit code and stderr, never its stdout (the key)..."
	let d = (mktemp -d -t node-agekey.XXXXXX | str trim)
	mkdir ($d | path join bin)
	r#'
#!/bin/sh
echo "THE-KEY-ITSELF"
echo "security: SecKeychainSearchCopyNext: User interaction is not allowed." >&2
exit 36
'# | str trim --left | save -f ($d | path join bin security)
	^chmod +x ($d | path join bin security)
	let path = ([($d | path join bin)] ++ $env.PATH | str join (char esep))
	let r = (with-env {PATH: $path, SOPS_AGE_KEY: "", PRONTO_CD_AGE_KEY_FILE: ""} { do { ^$nu.current-exe --no-config-file -c $"use ($engine_dir | path join release.nu) [decrypt-secrets]; decrypt-secrets 'x.enc.yaml' ns" } | complete })
	assert ($r.exit_code != 0)
	assert (has $r.stderr "security exit 36") $r.stderr
	assert (has $r.stderr "User interaction is not allowed") $r.stderr
	assert (not (has $r.stderr "THE-KEY-ITSELF")) "the key leaked into the error"
	rm -rf $d
}

def test_hooks_run_in_the_app_with_the_release_named [] {
	print "test hooks.afterJobs run in the app's folder, told the context, the namespace and the app..."
	let d = (mktemp -d -t node-hook.XXXXXX | str trim)
	run-hooks [["sh" "-c" "echo $NODE_CONTEXT $NODE_NAMESPACE $NODE_APP $(pwd -P | xargs basename) > out"]] $d contabo2 aprende-rc aprende
	assert equal (open --raw ($d | path join out) | str trim) $"contabo2 aprende-rc aprende ($d | path expand | path basename)"
	let failed = (try { run-hooks [["sh" "-c" "echo boom >&2; exit 3"]] $d c n a; "no" } catch {|e| $e.msg })
	assert (has $failed "boom") $failed
	rm -rf $d
}

# --- the cluster part, step 4b (PRONTO-734; cluster.nu, cluster_test.nu) ---

# The part tests/cluster_part.cue renders for the app named "app", as the Node of the fixture app (aprende) would hold it, its objects labelled for it.
def cluster-part-for [app: string]: nothing -> record {
	let r = (do { cd ($engine_dir | path join ../..); ^cue export ./node/engine/tests -e clusterPartRelease.clusterPart --out json } | complete)
	assert equal $r.exit_code 0 $r.stderr
	$r.stdout | str replace -a '"app"' $'"($app)"' | str replace -a '"pronto-app"' $'"pronto-($app)"' | from json
}

def test_the_cluster_part_is_applied_at_step_4b_and_checked_by_a_check [] {
	print "test a Node.clusterPart is applied after the server's dry run of the render, and only after the verified record is invalidated; --check only asks the server (PRONTO-734)..."
	let part = (cluster-part-for aprende)
	let w = (sandbox)
	let r = (in-world $w -c (script $w $"(inputs $w) let node = \($node | upsert clusterPart (($part | to nuon))\); release-app $app_info $node $meta $compose $facts [] (pushed-json)"))
	let log = (calls $w)
	assert equal $r.exit_code 1 "the fake cluster has no type check to wait on: the release stops there, after the policies"
	assert (has $r.stderr "cluster part") $r.stderr
	let dry = (at $log '^apply --dry-run=server --server-side --force-conflicts --field-manager=pronto-release -f - <- ')
	let policy = (at $log '^apply --server-side --field-manager=pronto-aprende -f - <- ValidatingAdmissionPolicy/')
	let invalidated = (at $log '^patch configmap pronto-release')
	let secrets = (at $log '^apply --server-side --force-conflicts --field-manager=pronto-release -f - <- Secret')
	assert ($dry >= 0 and $dry < $policy) $"the part comes after the render's dry run: ($log | to nuon)"
	assert ($invalidated >= 0 and $invalidated < $policy) $"the record is invalidated before the part changes the cluster, so a release that stops at 4b leaves no record claiming the old cluster: ($log | to nuon)"
	assert (($secrets < 0) or $policy < $secrets) "the part comes before step 5"
	rm -rf $w.dir
	# a check asks the server about the part's writes and writes none
	let c = (sandbox)
	let k = (in-world $c -c (script $c $"(inputs $c) let node = \($node | upsert clusterPart (($part | to nuon))\); release-app $app_info $node $meta $compose $facts [] (pushed-json) --check"))
	assert equal $k.exit_code 0 $"($k.stdout)\n($k.stderr)"
	assert equal (writes $c) []
	assert ((calls $c) | any {|l| $l =~ '^apply --server-side --field-manager=pronto-aprende --dry-run=server -f - <- ValidatingAdmissionPolicy/' }) "the check did not ask the server about the policy"
	assert (has $k.stdout "check passed")
	rm -rf $c.dir
}

def test_the_engine_refuses_a_cluster_part_for_a_preview_or_a_tenant [] {
	print "test release-app itself refuses a Node.clusterPart for a preview or a tenant, before any call (PRONTO-734)..."
	let part = (cluster-part-for aprende)
	let w = (sandbox)
	let p = (in-world $w -c (script $w $"(inputs $w --preview rc) let node = \($node | upsert clusterPart (($part | to nuon))\); release-app $app_info $node $meta $compose $facts [] (pushed-json)"))
	assert ($p.exit_code != 0) "a preview applied a cluster part"
	assert (has $p.stderr "live release alone") $p.stderr
	assert equal (calls $w | length) 0 "a call was made for a refused part"
	let t = (in-world $w -c (script $w $"(inputs $w) let node = \($node | upsert clusterPart (($part | to nuon))\); release-app $app_info $node $meta $compose $facts [] (pushed-json) --tenant"))
	assert ($t.exit_code != 0) "a tenant applied a cluster part"
	assert (has $t.stderr "live release alone") $t.stderr
	assert equal (calls $w | length) 0 "a call was made for a refused part"
	rm -rf $w.dir
}

# --- quiesce and hooks.beforeJobs (PRONTO-740 S4c) ---

# A world where aprende-crud (3 replicas) and aprende-auth (2) already run, at revision 5.
def quiesce-world []: nothing -> record {
	let w = (sandbox)
	mkdir ($w.state | path join replicas)
	for r in [[n rep]; [crud "3"] [auth "2"]] {
		"5" | save -f ($w.state | path join revision $"aprende-($r.n)")
		$r.rep | save -f ($w.state | path join replicas $"aprende-($r.n)")
	}
	$w
}

# A release whose Node quiesces `names`, with `quiesce.when` answering `word` after a marker call and beforeJobs making one too:
# the calls say the order. `hook` replaces beforeJobs' command.
def quiesce-release [w: record, word: string, --preview: string = "", --schema-from: string = "", --seconds: int = 90, --names: string = '"aprende-crud" "aprende-auth"', --hook: string = '[["kubectl" "marker-before"]]']: nothing -> record {
	let when = $"\"kubectl marker-when >/dev/null; echo ($word)\""
	let change = $"upsert quiesce {deployments: [($names)], when: [\"sh\" \"-c\" ($when)], seconds: ($seconds)} | upsert hooks.beforeJobs ($hook)"
	let from = if ($schema_from | is-empty) { "" } else { $" --schema-from ($schema_from)" }
	in-world $w -c (script $w $"(inputs $w --preview $preview) let node = \($node | ($change)\); release-app $app_info $node $meta $compose $facts [] (pushed-json)($from)")
}

def at [log: list<string>, pat: string]: nothing -> int {
	let hit = ($log | enumerate | where {|e| $e.item =~ $pat } | get index)
	if ($hit | is-empty) { -1 } else { $hit | first }
}

def patches [w: record]: nothing -> list<string> { calls $w | where {|c| $c | str starts-with "patch deployment" } }

def replicas-of [w: record, n: string]: nothing -> string { open --raw ($w.state | path join replicas $"aprende-($n)") | str trim }

def held-by [w: record, n: string]: nothing -> bool { $w.state | path join quiesced $"aprende-($n)" | path exists }

const put_back_crud = 'patch deployment aprende-crud -n aprende --type merge -p {"metadata":{"annotations":{"pronto.dev/quiesced-replicas":null}},"spec":{"replicas":3}}'
const put_back_auth = 'patch deployment aprende-auth -n aprende --type merge -p {"metadata":{"annotations":{"pronto.dev/quiesced-replicas":null}},"spec":{"replicas":2}}'

def test_quiesce_stops_the_writers_between_copy_schema_and_the_jobs_and_step_12_clears_the_record [] {
	print "test quiesce asks, records each replica count while scaling to 0, waits for the pods, runs beforeJobs, then the Jobs; step 12 leaves no record..."
	let w = (quiesce-world)
	let r = (quiesce-release $w quiesce)
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	let log = (calls $w)
	let asked = (at $log '^marker-when$')
	let scale_crud = (at $log '^patch deployment aprende-crud .*"pronto.dev/quiesced-replicas":"3".*"replicas":0')
	let scale_auth = (at $log '^patch deployment aprende-auth .*"pronto.dev/quiesced-replicas":"2".*"replicas":0')
	let waited = (at $log '^get pods -n aprende -l fake-quiesce=aprende-auth')
	let before = (at $log '^marker-before$')
	let jobs = (at $log '^delete job aprende-initdb|<- Job/aprende-initdb$')
	let primary = (at $log 'cnpg.io/instanceRole=primary')
	assert ($primary > $asked) $"the primary is waited for after the ask: ($log | to nuon)"
	let first_write = (at $log '^apply --server-side --force-conflicts --field-manager=pronto-release -f - <- Namespace/aprende')
	let invalidated = (at $log '^patch configmap pronto-release')
	assert ($asked >= 0 and $asked < $first_write and $asked < $invalidated) $"asked before the first write and the invalidation: ($log | to nuon)"
	assert ($asked < $scale_crud and $scale_crud < $scale_auth) $"asked, then each scaled: ($log | to nuon)"
	assert ($scale_auth < $waited and $waited < $before) "pods gone before the hook"
	assert ($before >= 0 and $before < $jobs) "the hook before the Jobs"
	assert (not (held-by $w crud) and not (held-by $w auth)) "step 12 clears the record"
	assert ((replicas-of $w crud) != "0") "crud serves again at the render's replicas"
	assert ((calls $w) | any {|c| $c == 'annotate deployment aprende-crud -n aprende pronto.dev/quiesced-replicas-' })
	assert (has $r.stdout "quiesced aprende-crud, aprende-auth for") $r.stdout
	assert (not ((calls $w) | any {|c| $c | str starts-with "rollout undo" })) "a good release undoes nothing"
	rm -rf $w.dir
}

def test_quiesce_is_asked_first_and_scaled_after_copy_schema_and_before_the_hook [] {
	print "test in a preview the order is: quiesce.when, primary, copy-schema, scale, wait, beforeJobs, Jobs..."
	let w = (quiesce-world)
	mkdir ($w.state | path join namespaces)
	"{}" | save -f ($w.state | path join namespaces aprende)
	let r = (quiesce-release $w quiesce --preview rc --schema-from aprende)
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	let log = (calls $w)
	let order = [
		(at $log '^marker-when$')
		(at $log 'cnpg.io/instanceRole=primary')
		(at $log '^annotate cluster.postgresql.cnpg.io/aprende-db -n aprende-rc --overwrite pronto.dev/schema-from=aprende')
		(at $log '^patch deployment aprende-crud -n aprende-rc')
		(at $log '^get pods -n aprende-rc -l fake-quiesce=aprende-crud')
		(at $log '^marker-before$')
		(at $log '^delete job aprende-initdb|<- Job/aprende-initdb$')
	]
	assert ($order | all {|i| $i >= 0 }) ($order | to nuon)
	assert equal $order ($order | sort) $"the order: ($order | to nuon)"
	rm -rf $w.dir
}

def test_quiesce_skip_scales_nothing_but_the_hook_runs_and_busy_or_a_bad_answer_stops_the_release [] {
	print "test skip scales nothing and still runs beforeJobs; busy, a bad word and a failed ask stop before any scale or Job..."
	let w = (quiesce-world)
	let r = (quiesce-release $w skip)
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	assert equal (patches $w) []
	assert ((calls $w) | any {|c| $c == "marker-before" }) "the hook runs on skip"
	let log = (calls $w)
	assert ((at $log '^marker-when$') < (at $log '^apply --server-side --force-conflicts --field-manager=pronto-release -f - <- Namespace/aprende')) "skip is asked before the first write"
	assert ((at $log '^apply --server-side --force-conflicts --field-manager=pronto-release -f - <- Namespace/aprende') < (at $log '^marker-before$') and (at $log '^marker-before$') < (at $log '<- Job/aprende-initdb$|^delete job aprende-initdb')) "beforeJobs keeps its place, before the Jobs"
	rm -rf $w.dir
	for case in [{word: busy, says: "quiesce.when says busy"}, {word: "maybe", says: "answered 'maybe', not one of quiesce, skip or busy"}, {word: "quiesce; exit 4", says: "quiesce.when sh -c"}] {
		let w = (quiesce-world)
		let r = (quiesce-release $w $case.word)
		assert ($r.exit_code != 0) $case.word
		assert (has $r.stderr $case.says) $"($case.word): ($r.stderr)"
		assert equal (patches $w) []
		assert equal (writes $w) [] "nothing is applied"
		assert (not ((calls $w) | any {|c| $c | str starts-with "patch configmap pronto-release" })) "the verified record is not invalidated"
		assert (not ((calls $w) | any {|c| $c == "marker-before" })) "no hook"
		assert (not ((writes $w) | any {|c| $c | str contains "Job/" })) "no Job"
		rm -rf $w.dir
	}
}

def test_check_never_asks_quiesce_when [] {
	print "test --check asks nothing of quiesce.when and writes nothing..."
	let w = (quiesce-world)
	let change = 'upsert quiesce {deployments: ["aprende-crud"], when: ["sh" "-c" "kubectl marker-when >/dev/null; echo busy"], seconds: 90}'
	let r = (in-world $w -c (script $w (with-node $w $change $"release-app $app_info $node $meta $compose $facts [] (pushed-json) --check")))
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	assert (not ((calls $w) | any {|c| $c == "marker-when" })) "not asked under --check"
	assert equal (writes $w) []
	rm -rf $w.dir
}

def test_a_failed_hook_job_or_rollout_puts_the_recorded_replicas_back_before_the_undo [] {
	print "test a failed beforeJobs hook, Job and rollout each put the recorded replicas back, then undo..."
	let cases = [
		{name: hook, hook: '[["sh" "-c" "echo boom >&2; exit 7"]]', setup: {||}, says: "boom", jobs: false}
		{name: job, hook: '[["kubectl" "marker-before"]]', setup: {|w| "" | save -f ($w.state | path join job_fail) }, says: "did not complete", jobs: true}
		{name: rollout, hook: '[["kubectl" "marker-before"]]', setup: {|w| "aprende-caddy" | save -f ($w.state | path join rollout_fail) }, says: "exceeded its progress deadline", jobs: true}
	]
	for c in $cases {
		let w = (quiesce-world)
		do $c.setup $w
		let r = (quiesce-release $w quiesce --hook $c.hook)
		assert ($r.exit_code != 0) $c.name
		assert (has $r.stderr $c.says) $"($c.name): ($r.stderr)"
		let log = (calls $w)
		assert ($put_back_crud in $log) $"($c.name): crud is put back: ($log | to nuon)"
		assert ($put_back_auth in $log) $"($c.name): auth is put back"
		assert equal (replicas-of $w crud) "3"
		assert equal (replicas-of $w auth) "2"
		assert (not (held-by $w crud) and not (held-by $w auth)) "no record is left"
		let undo = (at $log '^rollout undo')
		if $c.name == rollout {
			assert ($undo > (at $log '^patch deployment aprende-crud .*"replicas":3')) "the replicas come back before the undo"
			assert ($undo >= 0) "the rollout case also undoes"
		}
		if not $c.jobs { assert (not ((writes $w) | any {|x| $x | str contains "Job/" })) "a failed hook stops before the Jobs" }
		rm -rf $w.dir
	}
}

def test_a_scale_that_fails_part_way_puts_back_what_it_changed [] {
	print "test a scale refused on the second Deployment puts the first one back..."
	let w = (quiesce-world)
	"aprende-auth" | save -f ($w.state | path join patch_fail_deployment)
	let r = (quiesce-release $w quiesce)
	assert ($r.exit_code != 0)
	assert (has $r.stderr "kubectl patch deployment aprende-auth") $r.stderr
	assert ($put_back_crud in (calls $w)) "crud, patched before it, is put back"
	assert equal (replicas-of $w crud) "3"
	assert (not (held-by $w crud)) "no record is left"
	assert (not ((calls $w) | any {|c| $c == "marker-before" })) "no hook"
	rm -rf $w.dir
}

def test_a_restore_that_fails_part_way_names_it_and_restores_the_rest [] {
	print "test unquiesce names the Deployment it could not put back, one that records no count, and puts back the others..."
	let w = (quiesce-world)
	mkdir ($w.state | path join quiesced)
	"0" | save -f ($w.state | path join replicas aprende-crud)
	"0" | save -f ($w.state | path join replicas aprende-auth)
	"3" | save -f ($w.state | path join quiesced aprende-crud)
	"2" | save -f ($w.state | path join quiesced aprende-auth)
	"aprende-auth" | save -f ($w.state | path join patch_fail_restore)
	let r = (in-world $w -c (script $w "unquiesce aprende"))
	assert ($r.exit_code != 0)
	assert (has $r.stderr "could not put back the replicas of aprende-auth") $r.stderr
	assert (not (has $r.stderr "aprende-crud:")) "crud is not named"
	assert equal (replicas-of $w crud) "3"
	assert (held-by $w auth) "auth keeps its record"
	"-1" | save -f ($w.state | path join quiesced aprende-auth)
	rm -f ($w.state | path join patch_fail_restore)
	let bad = (in-world $w -c (script $w "unquiesce aprende"))
	assert ($bad.exit_code != 0)
	assert (has $bad.stderr "deployment/aprende-auth records '-1'") $bad.stderr
	rm -rf $w.dir
}

def test_a_catch_that_cannot_restore_says_so_after_trying_again [] {
	print "test a failed release whose restore keeps failing retries it and says the Deployments were not put back..."
	let w = (quiesce-world)
	"" | save -f ($w.state | path join job_fail)
	"aprende-auth" | save -f ($w.state | path join patch_fail_restore)
	let r = (quiesce-release $w quiesce)
	assert ($r.exit_code != 0)
	assert (has $r.stderr "did not complete") $r.stderr
	assert (has $r.stderr "the quiesced Deployments were not put back: could not put back the replicas of aprende-auth") $r.stderr
	assert (held-by $w auth) "auth keeps its record"
	assert equal ((calls $w) | where {|c| $c =~ 'patch deployment aprende-auth.*null' } | length) 5 "the restore was tried five times"
	assert equal (replicas-of $w crud) "3"
	rm -rf $w.dir
}

def test_a_release_restores_only_its_own_names_and_a_selectorless_deployment_is_refused [] {
	print "test a release puts back only the Deployments the Node names, and refuses to quiesce one with no selector..."
	let w = (quiesce-world)
	mkdir ($w.state | path join quiesced)
	"0" | save -f ($w.state | path join replicas aprende-crud)
	"3" | save -f ($w.state | path join quiesced aprende-crud)
	let r = (quiesce-release $w skip --names '"aprende-auth"')
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	assert equal (patches $w) []
	assert (held-by $w crud) "crud is not this release's to put back"
	rm -rf $w.dir
	let w = (quiesce-world)
	"aprende-auth" | save -f ($w.state | path join no_selector)
	let s = (quiesce-release $w quiesce)
	assert ($s.exit_code != 0)
	assert (has $s.stderr "deployment/aprende-auth has no spec.selector.matchLabels") $s.stderr
	assert equal (patches $w) []
	rm -rf $w.dir
}

def test_a_quiesced_deployment_the_apply_left_at_zero_is_put_back_before_the_record_goes [] {
	print "test a Deployment the render gave no replicas is put back to its recorded count after step 12's apply..."
	let w = (quiesce-world)
	"aprende-crud" | save -f ($w.state | path join no_replicas)
	let r = (quiesce-release $w quiesce)
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	assert equal (replicas-of $w crud) "3"
	let log = (calls $w)
	assert ((at $log '^patch deployment aprende-crud -n aprende --type merge -p \{"spec":\{"replicas":3\}\}') > (at $log '^apply --server-side --force-conflicts --field-manager=pronto-release -f - <- .*Deployment/aprende-crud')) "put back after the apply"
	assert (not (held-by $w crud)) "and the record is dropped after"
	rm -rf $w.dir
}

def test_quiesce_that_cannot_stop_its_pods_in_time_restores_and_fails [] {
	print "test pods that outlive quiesce.seconds fail the release and put the replicas back..."
	let w = (quiesce-world)
	"" | save -f ($w.state | path join pods_stuck)
	let r = (quiesce-release $w quiesce --seconds 1)
	assert ($r.exit_code != 0)
	assert (has $r.stderr "still has 1 pod(s) after 1 s of quiesce") $r.stderr
	assert ($put_back_crud in (calls $w))
	assert not ((calls $w) | any {|c| $c == "marker-before" })
	rm -rf $w.dir
}

def test_a_deployment_that_is_absent_is_neither_scaled_nor_restored [] {
	print "test a quiesced Deployment that is not on the node is left alone, on success and on failure..."
	let w = (quiesce-world)
	rm -f ($w.state | path join revision aprende-auth) ($w.state | path join replicas aprende-auth)
	"" | save -f ($w.state | path join job_fail)
	let r = (quiesce-release $w quiesce)
	assert ($r.exit_code != 0)
	assert ($put_back_crud in (calls $w))
	assert (not ((patches $w) | any {|c| $c | str contains "aprende-auth" })) "auth was never patched"
	rm -rf $w.dir
}

def test_a_release_puts_back_what_a_dead_one_left_quiesced_before_it_applies_anything [] {
	print "test the next release's first write step puts back a stale record, before any apply..."
	let w = (quiesce-world)
	mkdir ($w.state | path join quiesced)
	"0" | save -f ($w.state | path join replicas aprende-crud)
	"3" | save -f ($w.state | path join quiesced aprende-crud)
	let r = (quiesce-release $w skip)
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	let log = (calls $w)
	assert equal (patches $w) [$put_back_crud]
	assert ((at $log '^patch deployment aprende-crud') < (at $log '^apply')) "restored before any apply"
	assert (not (held-by $w crud)) "the record is gone"
	rm -rf $w.dir
}

def test_unquiesce_writes_only_the_scales_and_goes_with_no_other_flag [] {
	print "test --unquiesce puts the recorded replicas back, writes nothing else, and is refused with another flag..."
	let w = (quiesce-world)
	mkdir ($w.state | path join quiesced)
	"0" | save -f ($w.state | path join replicas aprende-crud)
	"3" | save -f ($w.state | path join quiesced aprende-crud)
	let r = (in-world $w $release_nu --app $w.app --unquiesce)
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	assert (has $r.stdout "unquiesced aprende-crud") $r.stdout
	assert equal (writes $w) []
	assert equal (patches $w) [$put_back_crud]
	assert equal (replicas-of $w crud) "3"
	assert (not (held-by $w crud)) "the record is gone"
	let again = (in-world $w $release_nu --app $w.app --unquiesce)
	assert (has $again.stdout "nothing is quiesced in aprende") $again.stdout
	assert equal (patches $w) [$put_back_crud]
	for flags in [[--check] [--delete --preview rc] [--serving]] {
		let x = (in-world $w $release_nu --app $w.app --unquiesce ...$flags)
		assert ($x.exit_code != 0) ($flags | str join " ")
		assert (has $x.stderr "go with no other flag, and one at a time") $x.stderr
	}
	rm -rf $w.dir
}

def test_empty_quiesce_and_beforejobs_change_nothing [] {
	print "test a release with the empty defaults reads no Deployment list, scales nothing and runs no beforeJobs hook..."
	let w = (sandbox)
	let r = (in-world $w -c (script $w $"(inputs $w) if $node.quiesce != {deployments: [], seconds: 90} or $node.hooks.beforeJobs != [] { error make {msg: 'the defaults are not empty'} }; release-app $app_info $node $meta $compose $facts [] (pushed-json)"))
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	assert equal (patches $w) []
	assert (not ((calls $w) | any {|c| $c | str starts-with "get deployments" })) "no list of Deployments is read"
	assert (not ((writes $w) | any {|c| $c | str contains "quiesced-replicas" })) "no record is written"
	rm -rf $w.dir
}

def test_a_tenant_runs_no_beforejobs_hook_and_quiesces_nothing [] {
	print "test a tenant's refusals name beforeJobs and quiesce..."
	let node = {hooks: {afterJobs: [], beforeJobs: [["x"]]}, quiesce: {deployments: [], seconds: 90}}
	let d = (mktemp -d -t node-tenant.XXXXXX | str trim)
	let hook = (try { tenant tenant-refusals $d $node; "no" } catch {|e| $e.msg })
	assert (has $hook "a tenant's release runs no hooks") $hook
	let q = (try { tenant tenant-refusals $d ($node | upsert hooks.beforeJobs [] | upsert quiesce.deployments ["a-crud"]); "no" } catch {|e| $e.msg })
	assert (has $q "a tenant's release quiesces nothing") $q
	rm -rf $d
}

def test_delete_refuses_the_release_namespace [] {
	print "test --delete refuses production's namespace, and without a preview..."
	let w = (sandbox)
	let r = (in-world $w $release_nu --app $w.app --delete)
	assert ($r.exit_code != 0)
	assert (has $r.stderr "--delete removes a preview's namespace; aprende is the release's") $r.stderr
	assert equal (writes $w) []
	let ok = (in-world $w $release_nu --app $w.app --delete --preview rc)
	assert equal $ok.exit_code 0 $"($ok.stdout)($ok.stderr)"
	assert equal (writes $w) ["delete namespace aprende-rc --ignore-not-found --wait=true"]
	rm -rf $w.dir
}

# Whether `text` holds `needle`, nushell's error rendering having wrapped its lines.
def has [text: string, needle: string]: nothing -> bool {
	let flat = {|t| $t | str replace -a -r '[|\s]+' '' }
	(do $flat $text) | str contains (do $flat $needle)
}

# What the tunnel tests give it: api.ssh and the node-side ports of the build's forwards.
const api = {ssh: "deploy@node.example", remotePort: 6443}
const build = {buildkit: {port: 1234}, registry: {port: 5000}}

def alive [pid: int]: nothing -> bool { (^kill -0 $pid | complete).exit_code == 0 }

def test_tunnel_is_opened_once_and_closed_on_a_failure [] {
	print "test the ssh tunnel opens once, in BatchMode, and is closed when the body fails..."
	let w = (sandbox)
	let path = ([($w.dir | path join bin)] | append $env.PATH)
	let msg = (with-env {PATH: $path} {
		try { tunnel with-tunnel $api $build {|fwd| error make {msg: "the release failed"} }; "no error" } catch {|e| $e.msg }
	})
	assert equal $msg "the release failed"
	let log = (open --raw ($w.dir | path join ssh.log) | lines)
	assert equal ($log | length) 1
	assert (has $log.0 "-N -o BatchMode=yes")
	assert (has $log.0 "-o ExitOnForwardFailure=yes")
	assert (has $log.0 "-o IdentitiesOnly=yes -o ConnectTimeout=10")
	assert ($log.0 =~ '-L [0-9]+:127.0.0.1:6443 -L \S+/bk.sock:127.0.0.1:1234 -L [0-9]+:127.0.0.1:5000 deploy@node.example') "the buildkitd's forward is a socket, the API's and the registry's are ports"
	assert (has $log.0 "-o StreamLocalBindMask=0177 -o StreamLocalBindUnlink=yes") "the socket is made 0600"
	assert (not ($log.0 | str contains "-L 26444:")) "never a port another release may hold"
	let ports = ($log.0 | parse --regex '-L (?<p>[0-9]+):' | get p)
	assert equal ($ports | length) 2 "the API and the registry: the buildkitd has no TCP port"
	assert equal ($ports | uniq | length) 2 "two ports of their own"
	assert (not ("5000" in $ports)) "never local port 5000: macOS's AirPlay receiver holds it"
	assert (not ($log.0 =~ '-L [0-9]+:127.0.0.1:1234')) "the buildkitd is never forwarded to a local TCP port"
	let pid = (open --raw ($w.dir | path join ssh.pid) | str trim | into int)
	sleep 300ms
	assert (not (alive $pid)) "the tunnel is closed"
	rm -rf $w.dir
}

def test_the_buildkitd_forward_is_a_private_socket_removed_with_the_tunnel [] {
	print "test the buildkitd's forward is a socket in a 0700 folder of the release's own, waited on as a socket, and the folder goes on success and on failure..."
	let w = (sandbox)
	let path = ([($w.dir | path join bin)] | append $env.PATH)
	let seen = (with-env {PATH: $path} {
		let one = (tunnel with-tunnel $api $build {|fwd| {sock: $fwd.buildkit, mode: (^sh -c $"stat -c %a '($fwd.buildkit | path dirname)' 2>/dev/null || stat -f %Lp '($fwd.buildkit | path dirname)'" | str trim), dir_exists: ($fwd.buildkit | path dirname | path exists)} })
		let two = (try { tunnel with-tunnel $api $build {|fwd| error make {msg: $"failed with ($fwd.buildkit)"} }; "no error" } catch {|e| $e.msg })
		{one: $one, two: $two}
	})
	assert equal $seen.one.mode "700" "the folder is the release's alone"
	assert ($seen.one.sock | str ends-with "/bk.sock")
	assert ($seen.one.dir_exists) "the folder is there while the tunnel is"
	assert (not ($seen.one.sock | path dirname | path exists)) "the folder goes with the tunnel"
	assert (not ($seen.two | str replace "failed with " "" | path dirname | path exists)) "and when the body fails"
	rm -rf $w.dir
}

def test_a_unix_socket_answers_only_while_something_listens [] {
	print "test the probe of a unix socket connects to it: a listener answers, a stale socket file and a missing path do not..."
	let d = (mktemp -d | str trim)
	let sock = ($d | path join probe.sock)
	let py = 'import socket,sys,time;s=socket.socket(socket.AF_UNIX);s.bind(sys.argv[1]);s.listen(5);time.sleep(float(sys.argv[2]))'
	let pid = (^sh -c $"python3 -I -c '($py)' ($sock) 30 >/dev/null 2>&1 & echo $!" | str trim | into int)
	loop { if ($sock | path exists) { break }; sleep 50ms }
	let up = (tunnel answers $sock)
	^kill -9 $pid
	loop { if not (alive $pid) { break }; sleep 50ms }
	let stale = (tunnel answers $sock)
	let missing = (tunnel answers ($d | path join none.sock))
	rm -rf $d
	assert $up "a listening socket answers"
	assert (not $stale) "a socket file nothing listens on does not"
	assert (not $missing) "nor does a path with no socket"
}

def test_the_tunnel_folder_goes_when_the_tunnel_cannot_open [] {
	print "test the tunnel's folder is removed when ssh is refused, and a socket path too long for a unix socket is refused before ssh starts..."
	let w = (sandbox)
	let path = ([($w.dir | path join bin)] | append $env.PATH)
	let temp = (^mktemp -d /tmp/node-tunnel-test.XXXXXX | str trim)
	touch ($w.dir | path join ssh_denied)
	let refused = (with-env {PATH: $path, RUNNER_TEMP: $temp} {
		try { tunnel with-tunnel $api $build {|fwd| "in" }; "no error" } catch {|e| $e.msg }
	})
	assert (has $refused "Permission denied") $refused
	assert (ls $temp | is-empty) $"nothing of the tunnel is left: (ls $temp | get name | str join ' ')"
	rm -rf $temp
	rm -f ($w.dir | path join ssh_denied)
	rm -f ($w.dir | path join ssh.log)
	let long = ($w.dir | path join ("" | fill --character x --width 100))
	mkdir $long
	let toolong = (with-env {PATH: $path, RUNNER_TEMP: $long} { try { tunnel with-tunnel $api $build {|fwd| "in" }; "no error" } catch {|e| $e.msg } })
	assert (has $toolong "too long for a unix socket") $toolong
	assert (ls $long | is-empty) "the folder of the refused path is removed"
	assert (not ($w.dir | path join ssh.log | path exists)) "ssh was not started"
	rm -rf $w.dir
}

def test_what_ssh_said_leaves_out_the_socket_forward_s_harmless_line [] {
	print "test the ssh message of a dead tunnel leaves out the TCP_NODELAY line every socket connection logs, and says ssh gave no reason when nothing else is left..."
	let d = (mktemp -d | str trim)
	let noise = "setsockopt TCP_NODELAY: Operation not supported on socket"
	let f = ($d | path join log)
	[$noise $noise] | str join "\n" | save -f $f
	assert equal (tunnel ssh-said $f) "" "only the harmless line: nothing was said"
	[$noise "Timeout, server not responding." $noise] | str join "\n" | save -f $f
	assert equal (tunnel ssh-said $f) "Timeout, server not responding." "the real message stays"
	assert equal (tunnel ssh-said ($d | path join none)) "" "no log"
	let w = (sandbox)
	touch ($w.dir | path join ssh_noise)
	let path = ([($w.dir | path join bin)] | append $env.PATH)
	let msg = (with-env {PATH: $path} {
		try { tunnel with-tunnel $api $build {|fwd| ^kill $fwd.pid; loop { if not (tunnel alive $fwd.pid) { break }; sleep 50ms }; error make {msg: "forwarding Ping: no such job"} }; "no error" } catch {|e| $e.msg }
	})
	assert (has $msg "ssh said: nothing: it gave no reason") $msg
	assert (not (has $msg "TCP_NODELAY")) $msg
	rm -rf $d $w.dir
}

def test_a_temp_folder_with_a_colon_or_a_percent_is_refused_before_ssh_starts [] {
	print "test a RUNNER_TEMP with a ':' or a '%' (ssh splits a forward on one and expands the other) is refused before ssh starts, and nothing is left in it..."
	let w = (sandbox)
	let path = ([($w.dir | path join bin)] | append $env.PATH)
	for ch in [":" "%"] {
		let t = (^mktemp -d $"/tmp/nt($ch).XXXXXX" | str trim)
		let msg = (with-env {PATH: $path, RUNNER_TEMP: $t} { try { tunnel with-tunnel $api $build {|fwd| "in" }; "no error" } catch {|e| $e.msg } })
		assert (has $msg "has a ':' or a '%' in it") $msg
		assert (ls $t | is-empty) $"nothing is left in ($t)"
		rm -rf $t
	}
	assert (not ($w.dir | path join ssh.log | path exists)) "ssh was not started"
	rm -rf $w.dir
}

def test_each_release_has_its_own_tunnel_port_and_kubeconfig [] {
	print "test a tunnel already open is not shared: each release has its own port and kubeconfig, and the port only counts while its ssh lives..."
	let w = (sandbox)
	let path = ([($w.dir | path join bin)] | append $env.PATH)
	let got = (with-env {PATH: $path, FAKE_DIR: $w.state} {
		let one = (tunnel with-tunnel $api $build {|fwd| {port: $fwd.api, cfg: (open --raw (tunnel kubeconfig contabo2 $fwd.api))} })
		rm -f ($w.dir | path join ssh_started)
		let two = (tunnel with-tunnel $api $build {|fwd| {port: $fwd.api} })
		{one: $one, two: $two}
	})
	assert ($got.one.cfg | str contains $"https://127.0.0.1:($got.one.port)") "the kubeconfig points at the release's tunnel"
	assert ($got.one.port != 26444)
	assert equal (open --raw ($w.dir | path join ssh.log) | lines | length) 2
	rm -rf $w.dir
}

def test_ssh_that_is_not_user_at_host_never_runs [] {
	print "test an api.ssh that is an option or a bare host never reaches ssh..."
	let w = (sandbox)
	let path = ([($w.dir | path join bin)] | append $env.PATH)
	for bad in ["-oProxyCommand=x@y" "node.example"] {
		let msg = (with-env {PATH: $path} { try { tunnel with-tunnel {ssh: $bad, remotePort: 6443} $build {|fwd| "in" }; "no error" } catch {|e| $e.msg } })
		assert (has $msg "it must be user@host") $msg
	}
	assert (not ($w.dir | path join ssh.log | path exists)) "ssh was not started"
	rm -rf $w.dir
}

def test_a_refused_login_fails_with_ssh_message_and_is_not_asked_again [] {
	print "test a refused ssh login fails the release with ssh's message after one try..."
	let w = (sandbox)
	"" | save -f ($w.dir | path join ssh_denied)
	let path = ([($w.dir | path join bin)] | append $env.PATH)
	let msg = (with-env {PATH: $path} {
		try { tunnel with-tunnel $api $build {|fwd| "in" }; "no error" } catch {|e| $e.msg }
	})
	assert (has $msg "Permission denied (publickey)") $msg
	assert equal (open --raw ($w.dir | path join ssh.log) | lines | length) 1
	rm -rf $w.dir
}

def test_a_failed_external_command_is_named_in_the_release_error [] {
	print "test a caught external failure keeps the command's name and reason (a command that never started) and its exit code, and a plain error stays as it was..."
	let missing = (try { ^pronto-no-such-command-xyz arg1; "no error" } catch {|e| error-text $e })
	assert (has $missing "External command failed") $missing
	assert (has $missing "pronto-no-such-command-xyz") $missing
	assert (has $missing "not found") $missing
	let exited = (try { ^sh -c 'exit 4'; "no error" } catch {|e| error-text $e })
	assert (has $exited "exited with code 4") $exited
	assert equal (try { error make {msg: "the release failed"}; "no error" } catch {|e| error-text $e }) "the release failed"
}

def test_a_tunnel_that_dies_mid_release_is_named [] {
	print "test a body that fails after its ssh died says the tunnel died, with ssh's message and the body's own error..."
	let w = (sandbox)
	"" | save -f ($w.dir | path join ssh_dies)
	let path = ([($w.dir | path join bin)] | append $env.PATH)
	let msg = (with-env {PATH: $path} {
		try { tunnel with-tunnel $api $build {|fwd| ^kill $fwd.pid; loop { if not (tunnel alive $fwd.pid) { break }; sleep 50ms }; error make {msg: "forwarding Ping: no such job"} }; "no error" } catch {|e| $e.msg }
	})
	assert (has $msg "the ssh tunnel to deploy@node.example died while it was in use") $msg
	assert (has $msg "Timeout, server not responding.") $msg
	assert (has $msg "forwarding Ping: no such job") $msg
	# a body that fails with its ssh alive keeps its own error as it was
	rm -f ($w.dir | path join ssh_dies)
	let alive_msg = (with-env {PATH: $path} {
		try { tunnel with-tunnel $api $build {|fwd| error make {msg: "the release failed"} }; "no error" } catch {|e| $e.msg }
	})
	assert equal $alive_msg "the release failed"
	rm -rf $w.dir
}

def test_a_lease_is_deleted_over_a_new_tunnel_when_the_tunnel_died [] {
	print "test a lease the dead tunnel could not delete is deleted over a second ssh, both failures are said, and a live tunnel's failure is left as it was..."
	let node = {api: $api, build: ($build | upsert registry {port: 5000, namespace: "registry"}), context: "node"}
	let lines = {|w| open --raw ($w.dir | path join ssh.log) | lines | length }
	# the first ssh dies, the second lives: the delete is attempted again over the second
	let w = (sandbox)
	"" | save -f ($w.dir | path join ssh_dies)
	"" | save -f ($w.dir | path join ssh_dies_once)
	let path = ([($w.dir | path join bin)] | append $env.PATH)
	let out = (with-env {PATH: $path, FAKE_DIR: $w.state} {
		tunnel with-tunnel $api $build {|fwd|
			^kill $fwd.pid
			loop { if not (tunnel alive $fwd.pid) { break }; sleep 50ms }
			release-lease-after-tunnel-death $node $fwd "pronto-release-x" "connection refused"
		}
	})
	assert equal $out null
	assert equal (do $lines $w) 2
	assert ((calls $w) | any {|c| $c | str starts-with "delete lease pronto-release-x" }) "the lease was deleted"
	rm -rf $w.dir
	# both fail: the delete over the new tunnel fails too
	let w = (sandbox)
	"" | save -f ($w.dir | path join ssh_dies)
	"" | save -f ($w.dir | path join ssh_dies_once)
	"" | save -f ($w.state | path join lease_delete_fail)
	let path = ([($w.dir | path join bin)] | append $env.PATH)
	let out = (with-env {PATH: $path, FAKE_DIR: $w.state} {
		tunnel with-tunnel $api $build {|fwd|
			^kill $fwd.pid
			loop { if not (tunnel alive $fwd.pid) { break }; sleep 50ms }
			release-lease-after-tunnel-death $node $fwd "pronto-release-x" "connection refused"
		}
	})
	assert (has $out "connection refused; and over a new tunnel: ") $out
	assert equal (do $lines $w) 2
	rm -rf $w.dir
	# a live tunnel: the original message, no second ssh
	let w = (sandbox)
	let path = ([($w.dir | path join bin)] | append $env.PATH)
	let out = (with-env {PATH: $path, FAKE_DIR: $w.state} {
		tunnel with-tunnel $api $build {|fwd| release-lease-after-tunnel-death $node $fwd "pronto-release-x" "connection refused" }
	})
	assert equal $out "connection refused"
	assert equal (do $lines $w) 1
	rm -rf $w.dir
}

def test_refusals [] {
	print "test a release refuses what it does not do yet or what would hurt, before anything is built..."
	let w = (sandbox)
	let r = (in-world $w -c (script $w $"(inputs $w) refuse $app_info $node $meta {services: {airlock: {}}} false"))
	assert (has $r.stderr "runs the airlock") $r.stderr
	let r2 = (in-world $w -c (script $w $"(inputs $w) refuse $app_info \($node | upsert name 'other'\) $meta $compose false"))
	assert (has $r2.stderr "the app's folder is aprende, but its Node is named other") $r2.stderr
	let r3 = (in-world $w -c (script $w $"(inputs $w) refuse $app_info $node $meta $compose true"))
	assert (has $r3.stderr "render.enabled is true but the app's compose project lacks a render service") $r3.stderr
	let r4 = (in-world $w -c (script $w $"(inputs $w) refuse $app_info \($node | upsert preview 'x'\) $meta $compose false"))
	assert (has $r4.stderr "the preview x would release into the production namespace aprende") $r4.stderr
	# events (vector and the lake writer) are released from upstream 1.20 on: this runtime (1.21) accepts them, and the closed older schema (1.19.8), whose render has neither, refuses them
	let r5 = (in-world $w -c (script $w $"(inputs $w) refuse $app_info $node $meta {services: {vector: {}}} false"))
	assert equal $r5.exit_code 0 $"a runtime that releases events accepts them: ($r5.stderr)"
	let old = if ($env.PRONTO_RUNTIME_1_19? | is-not-empty) { $env.PRONTO_RUNTIME_1_19 } else { ^mise where "github:bonisoft3/pronto@1.19.8" | str trim }
	assert ($old | path join k8s release.nu | path exists) $"no pronto runtime 1.19.8 at ($old): set PRONTO_RUNTIME_1_19 or install github:bonisoft3/pronto@1.19.8"
	let r5_old = (in-world $w --runtime $old -c (script $w $"(inputs $w) refuse $app_info $node $meta {services: {vector: {}}} false"))
	assert (has $r5_old.stderr "runs events (vector and the lake writer), which the pronto runtime it pins does not release") $r5_old.stderr
	# upstream 1.29 makes App.namespace the App's name, a preview's too: accepted (the schema moves upstream's objects); any other namespace is still refused
	let r6 = (in-world $w -c (script $w $"(inputs $w) refuse $app_info \($node | upsert preview 'rc' | upsert namespace 'aprende-rc'\) \($meta | upsert namespace 'aprende'\) $compose false"))
	assert equal $r6.exit_code 0 $"the App's name as its namespace is accepted in a preview: ($r6.stderr)"
	let r7 = (in-world $w -c (script $w $"(inputs $w) refuse $app_info \($node | upsert preview 'rc' | upsert namespace 'aprende-rc'\) \($meta | upsert namespace 'aprende-rc'\) $compose false"))
	assert equal $r7.exit_code 0 $"the Node's namespace as the App's is accepted, as before 1.29: ($r7.stderr)"
	let r8 = (in-world $w -c (script $w $"(inputs $w) refuse $app_info \($node | upsert preview 'rc' | upsert namespace 'aprende-rc'\) \($meta | upsert namespace 'other'\) $compose false"))
	assert (has $r8.stderr "App.namespace is other, but Node.namespace is aprende-rc") $r8.stderr
	rm -rf $w.dir
}

# From 1.32 verify@k8s probes the k8s deployment's own `domain`: a production release whose deployment names another host than Node.hosts.production would be verified somewhere it is not served.
def test_the_deployments_domain_is_the_host_the_node_serves [] {
	print "test a production release refuses a k8s deployment domain that is not the host the release serves (a tenant's included), and accepts none, the same, or a preview..."
	let rt = (runtime-dir-1-28)
	let served = "aprende.example.test"
	let try = {|domain: any, node_edit: string|
		let k8s = ({tier: "production", target: "k8s", identity: {providers: ["google"], broker: "https://id.example.com"}} | merge (if $domain == null { {} } else { {domain: $domain} }))
		let w = (sandbox-1-28 --config (deployments-config --k8s $k8s))
		let r = (in-world $w --runtime $rt -c (script $w $"(inputs $w) let node = \($node | upsert hosts {production: '($served)'} | upsert host '($served)'($node_edit)\); refuse $app_info $node $meta $compose false"))
		rm -rf $w.dir
		$r
	}
	let other = (do $try "other.example.test" "")
	assert ($other.exit_code != 0) "a different domain is refused"
	assert (has $other.stderr "the k8s deployment's domain in config.json is other.example.test, but the release is served at aprende.example.test") $other.stderr
	assert equal (do $try $served "").exit_code 0 "the same domain is accepted"
	assert equal (do $try null "").exit_code 0 "no domain is accepted"
	assert equal (do $try "other.example.test" " | upsert preview 'rc' | upsert namespace 'aprende-rc'").exit_code 0 "a preview is not verified at the deployment's domain"
	# a tenant's release is served at the tenant's host: its game's domain is held to that, not to hosts.production
	let tenant = " | upsert host 'game.studio.test' | upsert namespace 'tenant-game'"
	assert equal (do $try "game.studio.test" $tenant).exit_code 0 "a tenant whose deployment domain is the tenant host is accepted"
	let wrong = (do $try $served $tenant)
	assert ($wrong.exit_code != 0) "a tenant whose deployment domain is not the tenant host is refused"
	assert (has $wrong.stderr "is aprende.example.test, but the release is served at game.studio.test") $wrong.stderr
}

def test_the_programs_release_refusals_stop_a_release [] {
	print "test the facts' releaseRefusals stop the release with their reasons, and facts without the field refuse nothing..."
	let w = (sandbox)
	let r = (in-world $w -c (script $w $"(inputs $w) check-release-refusals \($facts | upsert releaseRefusals ['an effect reaches a sink the node does not run' 'a second reason']\)"))
	assert ($r.exit_code != 0)
	assert (has $r.stderr "an effect reaches a sink the node does not run\na second reason") $r.stderr
	let ok = (in-world $w -c (script $w $"(inputs $w) check-release-refusals \($facts | reject -o releaseRefusals\); check-release-refusals \($facts | upsert releaseRefusals []\)"))
	assert equal $ok.exit_code 0 $ok.stderr
	rm -rf $w.dir
}

# The facts' realms: the engine renders no realm subdomain, so a program that declares one is refused (the field still goes to the release data, from 1.20 on).
def test_a_program_with_realms_is_refused [] {
	print "test a program that declares realms is refused, and one with none is not..."
	let w = (sandbox)
	let r = (in-world $w -c (script $w $"(inputs $w) check-release-refusals \($facts | upsert realms ['acme']\)"))
	assert ($r.exit_code != 0)
	assert (has $r.stderr "does not release realm subdomains yet") $r.stderr
	let ok = (in-world $w -c (script $w $"(inputs $w) check-release-refusals \($facts | upsert realms []\); check-release-refusals \($facts | reject -o realms\)"))
	assert equal $ok.exit_code 0 $ok.stderr
	rm -rf $w.dir
}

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

# What the 1.28 runtime's k8s release reads (config.json's deployments), as the generated app holds it: a dev one on compose and the live one on k8s.
def deployments-config [--k8s: record = {tier: "production", target: "k8s", identity: {providers: ["google"], broker: "https://id.example.com"}}]: nothing -> record {
	{deployments: {dev: {tier: "dev", target: "compose", identity: {providers: []}}, k8s: $k8s}}
}

# The 1.28 runtime and module (module x.y.3 names the x.y.2 tool): PRONTO_RUNTIME_1_28 (ci installs it), else mise's.
def runtime-dir-1-28 []: nothing -> string {
	let d = if ($env.PRONTO_RUNTIME_1_28? | is-not-empty) { $env.PRONTO_RUNTIME_1_28 } else { ^mise where "github:bonisoft3/pronto@1.28.2" | str trim }
	assert ($d | path join k8s release.nu | path exists) $"no pronto runtime 1.28.2 at ($d): set PRONTO_RUNTIME_1_28 or install github:bonisoft3/pronto@1.28.2"
	$d
}

# An app on module v1.28.3: config.json, and an auth service whose environment is the one 1.28's generate writes (the deployment's configuration, no OIDC_PROVIDERS).
def sandbox-1-28 [--config: record = {}, --auth-env: record = {}]: nothing -> record {
	let w = (sandbox)
	let mod = ($w.app | path join cue.mod module.cue)
	open $mod | str replace -r 'pronto@v1": v: "[^"]+"' 'pronto@v1": v: "v1.28.3"' | save -f $mod
	(if ($config | is-empty) { deployments-config } else { $config }) | to json | save -f ($w.app | path join config.json)
	let compose = (open ($w.dir | path join compose.json) | update services.auth {environment: ({PRONTO_CONFIG: "{\"deployments\":{}}", OIDC_GOOGLE_CLIENT_ID: "client-1", OIDC_GOOGLE_CLIENT_SECRET: "client-secret-value"} | merge $auth_env)})
	$compose | to json | save -f ($w.dir | path join compose.json)
	$w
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
	assert equal $auth.oidc {OIDC_GOOGLE_CLIENT_ID: "client-1"} "the settings are the compose project's, the secret apart"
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

def with-node [w: record, change: string, then: string]: nothing -> string {
	$"(inputs $w) let node = \($node | ($change)\); ($then)"
}

def test_retire_is_deleted_as_kind_dot_group [] {
	print "test retire deletes by kind.group, so no alias can name another resource..."
	let w = (sandbox)
	let body = (with-node $w "upsert retire [{kind: Deployment, name: old, resource: deployment.apps}]" $"release-app $app_info $node $meta $compose $facts [] (pushed-json)")
	let r = (in-world $w -c (script $w $body))
	assert equal $r.exit_code 0 $"($r.stdout)($r.stderr)"
	assert ((calls $w) | any {|c| $c == "delete deployment.apps old -n aprende --ignore-not-found" })
	rm -rf $w.dir
}

def test_dry_run_leaves_jobs_an_earlier_release_left_alone [] {
	print "test the server dry run does not apply a Job over the earlier release's (immutable template), it creates it under another name..."
	let w = (sandbox)
	"aprende-initdb aprende-migrate" | save -f ($w.state | path join existing_jobs)
	let r = (in-world $w $release_nu --app $w.app --check)
	assert equal $r.exit_code 0 $"($r.stdout)($r.stderr)"
	let log = (calls $w)
	assert ($log | any {|c| $c =~ "^create --dry-run=server -f - <- Job/aprende-initdb-dryrun,Job/aprende-migrate-dryrun$" }) ($log | str join "\n")
	assert (not ($log | any {|c| $c =~ "apply --dry-run=server.*Job/" })) "no Job was applied in place"
	assert equal (writes $w) []
	# and the release itself goes through
	let r2 = (in-world $w -c (script $w $"(inputs $w) release-app $app_info $node $meta $compose $facts [] (pushed-json)"))
	assert equal $r2.exit_code 0 $"($r2.stdout)($r2.stderr)"
	rm -rf $w.dir
}

def test_check_and_delete_cannot_be_given_together [] {
	print "test --check --delete is refused and writes nothing..."
	let w = (sandbox)
	let r = (in-world $w $release_nu --app $w.app --check --delete --preview rc)
	assert ($r.exit_code != 0)
	assert (has $r.stderr "--check and --delete cannot be given together") $r.stderr
	assert equal (writes $w) []
	rm -rf $w.dir
}

def test_preflight_refuses_a_pin_nobody_validated [] {
	print "test a pronto runtime outside validated_pins is refused in the preflight..."
	let w = (sandbox)
	let r = (in-world $w -c (script $w $"(inputs $w) $env.PRONTO_RUNTIME = '($w.dir)/9.9.9'; preflight $app_info $node $fwd --check"))
	assert ($r.exit_code != 0)
	assert (has $r.stderr "the pronto runtime is 9.9.9; this engine is validated against 1.5.0, 1.5.1, 1.6.0, 1.7.0") $r.stderr
	assert equal (writes $w) []
	rm -rf $w.dir
}

def test_preflight_needs_its_tools [] {
	print "test a tool missing from the PATH fails the preflight, naming it..."
	let msg = (try { require-tools ["sh" "no-such-tool-xyz"]; "no error" } catch {|e| $e.msg })
	assert (has $msg "missing on the PATH: no-such-tool-xyz") $msg
	let w = (sandbox)
	# a check needs no crane
	let ok = (in-world $w -c (script $w $"(inputs $w) preflight $app_info $node $fwd --check"))
	assert equal $ok.exit_code 0 $ok.stderr
	rm -rf $w.dir
}

def test_a_database_that_never_comes_up_gets_its_old_image_back [] {
	print "test a database that does not come up on the new image is put back on the old one..."
	let w = (sandbox)
	"reg/aprende-database:17@sha256:old" | save -f ($w.state | path join previous_image)
	"" | save -f ($w.state | path join noprimary)
	let body = (with-node $w "upsert waits.primary 1" $"release-app $app_info $node $meta $compose $facts [] (pushed-json)")
	let r = (in-world $w -c (script $w $body))
	assert ($r.exit_code != 0)
	assert (has $r.stderr "has no ready primary on")
	let patch = (calls $w | where {|c| $c | str starts-with "patch cluster.postgresql.cnpg.io/aprende-db" })
	assert equal ($patch | length) 1
	assert (has $patch.0 "imageName") 
	assert (has $patch.0 "reg/aprende-database:17@sha256:old")
	rm -rf $w.dir
}

def test_a_database_of_standbys_is_waited_for_whole [] {
	print "test a release of a database with standbys waits for every instance, and fails when one is missing..."
	let w = (sandbox)
	"\nNode: database: instances: 3\n" | save --append ($w.app | path join release.cue)
	# the node's parameters are the render's: only the image changes, in one apply
	seed-cluster-params $w {|p| $p }
	"2" | save -f ($w.state | path join cluster_instances_ready)
	"reg/aprende-database:17@sha256:old" | save -f ($w.state | path join previous_image)
	let body = (with-node $w "upsert waits.standbys 1" $"release-app $app_info $node $meta $compose $facts [] (pushed-json)")
	let short = (in-world $w -c (script $w $body))
	assert ($short.exit_code != 0)
	assert (has $short.stderr "has 2 of its 3 instances ready on") $short.stderr
	assert (has $short.stderr "the database image stays") $short.stderr
	assert equal (calls $w | where {|c| $c | str starts-with "patch cluster.postgresql.cnpg.io" } | length) 0 "a slow standby does not put the old image back"
	rm -f ($w.state | path join previous_image)
	rm -f ($w.state | path join calls.jsonl)
	rm -f ($w.state | path join cluster_instances_ready)
	let whole = (in-world $w -c (script $w (with-node $w "upsert waits.primary 1" $"release-app $app_info $node $meta $compose $facts [] (pushed-json)")))
	assert equal $whole.exit_code 0 $"($whole.stdout)($whole.stderr)"
	assert (has $whole.stdout "the 3 instances of aprende-db") $whole.stdout
	rm -rf $w.dir
}

# An aprende whose Node declares two services and the blob plane: flagd (a seeded ConfigMap mounted, a clock) and a notifier
# (a Secret it reads).
def with-services [w: record] {
	r#'
Node: services: {flagd: {port: 8693, files: "/etc/flags-live": "aprende-flags", seed: "aprende-flags": "flags/flags.json", clock: {}, metrics: port: 9599}, notifier: {port: 8698, secrets: VAPID_PRIVATE_KEY: "notify-vapid"}}
Node: blobs: {bucket: "b-blobs", provider: "projects/1/locations/global/workloadIdentityPools/p/providers/q", serviceAccount: "b@p.iam.gserviceaccount.com"}
Node: metricsExport: {project: "my-project", provider: "projects/1/locations/global/workloadIdentityPools/p/providers/q", serviceAccount: "m@p.iam.gserviceaccount.com"}
'# | save --append ($w.app | path join release.cue)
	mkdir ($w.app | path join flags)
	'{"flags": {}}' | save -f ($w.app | path join flags flags.json)
	mkdir ($w.state | path join secrets)
	"" | save -f ($w.state | path join secrets notify-vapid)
}

def test_services_are_built_seeded_rolled_out_and_checked_for_their_sidecar [] {
	print "test a release builds its services' images, seeds a missing ConfigMap once, signs the token, and waits for each Deployment and its sidecar..."
	let w = (sandbox)
	with-services $w
	let extra = [flagd notifier rclone-s3 imgproxy]
	# the images: the services' and the blob plane's, once each, beside upstream's
	let built = (in-world $w -c (script $w $"(inputs $w) render build-services $compose false \(render own-images $node\) | to json --raw"))
	assert equal $built.exit_code 0 $built.stderr
	assert equal ($built.stdout | str trim | from json | sort) ([database crud electric auth caddy migrate flagd notifier rclone-s3 imgproxy] | sort)
	let r = (in-world $w -c (script $w $"(inputs $w) release-app $app_info $node $meta $compose $facts [] (pushed-json ...$extra)"))
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	let log = (calls $w)
	let at = {|pat| $log | enumerate | where {|e| $e.item =~ $pat } | get index }
	# the seed: a create of the ConfigMap, once, before the objects that mount it
	assert equal (do $at "^create -f - <- ConfigMap/aprende-flags$" | length) 1 "the ConfigMap is made once"
	assert ((do $at "^create -f - <- ConfigMap/aprende-flags$" | first) < (do $at "^apply --server-side --force-conflicts --field-manager=pronto-release -f - <-.*Deployment/aprende-flagd" | first)) "the seed comes before the Deployments"
	assert (has $r.stdout "seeding the ConfigMap aprende-flags from flags/flags.json")
	# the service token, then every service's rollout and the sidecar check
	assert ((do $at "Secret/aprende-service-token" | length) > 0) "the service token was applied"
	for d in [aprende-flagd aprende-notifier aprende-rclone-s3 aprende-imgproxy aprende-metrics-export] {
		assert ($log | any {|c| $c | str contains $"rollout status deployment/($d) " }) $"($d) was waited for"
	}
	assert ($log | any {|c| $c | str contains "app.kubernetes.io/component in (crud,electric,auth,caddy,flagd,notifier,rclone-s3,imgproxy)" }) ($log | str join "\n")
	assert ($log | any {|c| ($c | str contains "apply --server-side --force-conflicts --field-manager=pronto-release -f - <-") and ($c | str contains "CronJob/aprende-flagd-clock") }) "the clock is applied"
	# a ConfigMap that is there is never written over
	rm -f ($w.state | path join calls.jsonl)
	mkdir ($w.state | path join cm)
	'{"metadata": {"name": "aprende-flags"}, "data": {"flags.json": "live"}}' | save -f ($w.state | path join cm aprende-flags)
	let again = (in-world $w -c (script $w $"(inputs $w) release-app $app_info $node $meta $compose $facts [] (pushed-json ...$extra)"))
	assert equal $again.exit_code 0 $"($again.stdout)\n($again.stderr)"
	assert equal (calls $w | where {|c| $c == "create -f - <- ConfigMap/aprende-flags" } | length) 0 "a ConfigMap that exists is left alone"
	rm -rf $w.dir
}

# The compose project of an app that runs events (meta.events): vector and the lake writer beside the others.
def with-events [w: record] {
	let path = ($w.dir | path join compose.json)
	open $path | update services {|c| $c.services | merge {vector: {}, lake: {}} } | to json | save -f $path
}

def test_events_are_built_rendered_rolled_out_and_waited_for [] {
	print "test a release of an app that runs events builds vector and the lake writer, renders their objects, and waits for vector with its sidecar and the lake writer without one..."
	let w = (sandbox)
	with-events $w
	let built = (in-world $w -c (script $w $"(inputs $w) render build-services $compose false \(render own-images $node\) | to json --raw"))
	assert equal $built.exit_code 0 $built.stderr
	assert equal ($built.stdout | str trim | from json | sort) ([database crud electric auth caddy migrate vector lake] | sort)
	let r = (in-world $w -c (script $w $"(inputs $w) release-app $app_info $node $meta $compose $facts [] (pushed-json vector lake)"))
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	let log = (calls $w)
	let at = {|pat| $log | enumerate | where {|e| $e.item =~ $pat } | get index }
	# the volume is written with the other objects, the Deployments after the Jobs
	for o in [PersistentVolumeClaim/aprende-lake Deployment/aprende-vector Deployment/aprende-lake Service/lake NetworkPolicy/aprende-vector NetworkPolicy/aprende-lake] {
		assert ((do $at $"apply --server-side --force-conflicts --field-manager=pronto-release -f - <-.*($o)" | length) > 0) $"($o) is applied"
	}
	let applied = "^(apply --server-side --force-conflicts --field-manager=pronto-release|create --field-manager=pronto-release) -f - <-"
	assert ((do $at $"($applied).*PersistentVolumeClaim/aprende-lake" | first) < (do $at $"($applied).*Deployment/aprende-lake" | first)) ($log | str join "\n")
	# upstream's own `rollouts`: vector, then the lake writer, after crud's and the rest
	let rolled = (do $at "^rollout status deployment/aprende-(crud|electric|auth|caddy|vector|lake) ")
	assert equal ($rolled | length) 6 ($log | str join "\n")
	let vector = (do $at "^rollout status deployment/aprende-vector " | first)
	let lake = (do $at "^rollout status deployment/aprende-lake " | first)
	assert ($vector < $lake) "vector is waited for before the lake writer"
	assert ((do $at "^rollout status deployment/aprende-caddy " | first) < $vector) "the base deployments are waited for before vector"
	# only vector's pods must carry the sidecar: the lake writer is dialled by vector alone and runs bare
	assert ($log | any {|c| $c | str contains "app.kubernetes.io/component in (crud,electric,auth,caddy,vector)" }) ($log | str join "\n")
	assert (not ($log | any {|c| $c | str contains "caddy,vector,lake" })) "the lake writer is not checked for a sidecar"
	# an app that runs none waits for neither
	let w2 = (sandbox)
	let r2 = (in-world $w2 -c (script $w2 $"(inputs $w2) release-app $app_info $node $meta $compose $facts [] (pushed-json)"))
	assert equal $r2.exit_code 0 $"($r2.stdout)\n($r2.stderr)"
	assert (not (calls $w2 | any {|c| ($c | str contains "aprende-vector") or ($c | str contains "aprende-lake") })) "no events, no vector or lake"
	rm -rf $w.dir $w2.dir
}

def test_a_lake_login_that_is_not_reconciled_stops_the_release_before_the_writers_roll_out [] {
	print "test a release of an app that runs events waits for the lake writer's managed role, and stops before any rollout when it never stands..."
	let w = (sandbox)
	with-events $w
	"" | save -f ($w.state | path join lake_role_missing)
	let r = (in-world $w -c (script $w (with-node $w "upsert waits.primary 1" $"release-app $app_info $node $meta $compose $facts [] (pushed-json vector lake)")))
	assert ($r.exit_code != 0)
	assert (has $r.stderr "has not reconciled its managed roles") $r.stderr
	assert (not (calls $w | any {|c| $c | str contains "rollout status deployment/aprende-vector" })) "vector never rolled out"
	rm -rf $w.dir
}

def test_a_volume_claim_of_another_size_is_refused_before_any_write [] {
	print "test a render that asks a live volume claim for another size is refused with nothing written, and the same size or none is released..."
	let w = (sandbox)
	with-events $w
	mkdir ($w.state | path join pvc)
	"20Gi" | save -f ($w.state | path join pvc aprende-lake)
	let r = (in-world $w -c (script $w $"(inputs $w) release-app $app_info $node $meta $compose $facts [] (pushed-json vector lake)"))
	assert ($r.exit_code != 0)
	assert (has $r.stderr "a volume claim cannot be resized by a release: aprende-lake: the node holds 20Gi, the render asks for 10Gi") $r.stderr
	assert equal (writes $w) []
	# the same size spelled another way is the same size
	"10240Mi" | save -f ($w.state | path join pvc aprende-lake)
	let spelled = (in-world $w -c (script $w $"(inputs $w) release-app $app_info $node $meta $compose $facts [] (pushed-json vector lake)"))
	assert equal $spelled.exit_code 0 $"10240Mi is 10Gi: ($spelled.stdout)\n($spelled.stderr)"
	rm -f ($w.state | path join calls.jsonl)
	"10Gi" | save -f ($w.state | path join pvc aprende-lake)
	let same = (in-world $w -c (script $w $"(inputs $w) release-app $app_info $node $meta $compose $facts [] (pushed-json vector lake)"))
	assert equal $same.exit_code 0 $"the same size is released: ($same.stdout)\n($same.stderr)"
	rm -rf $w.dir
}

def test_a_service_secret_must_be_in_the_sops_file_or_the_namespace [] {
	print "test a Secret a service reads that is in none of the SOPS file, the namespace and the render refuses the release after the render and before any write, and a seed with no file is refused..."
	let w = (sandbox)
	with-services $w
	rm -f ($w.state | path join secrets notify-vapid)
	let r = (in-world $w -c (script $w $"(inputs $w) release-app $app_info $node $meta $compose $facts [] (pushed-json flagd notifier rclone-s3 imgproxy)"))
	assert ($r.exit_code != 0)
	assert (has $r.stderr "Node.services read the Secret notify-vapid, which is neither in the SOPS file nor in aprende nor made by the render") $r.stderr
	assert equal (writes $w) []
	"" | save -f ($w.state | path join secrets notify-vapid)
	let ok = (in-world $w -c (script $w $"(inputs $w) preflight $app_info $node $fwd | ignore"))
	assert equal $ok.exit_code 0 $ok.stderr
	rm -f ($w.app | path join flags flags.json)
	let seed = (in-world $w -c (script $w $"(inputs $w) release-app $app_info $node $meta $compose $facts [] (pushed-json flagd notifier rclone-s3 imgproxy)"))
	assert ($seed.exit_code != 0)
	assert (has $seed.stderr "seeds the ConfigMap aprende-flags from flags/flags.json, which is not in") $seed.stderr
	assert equal (writes $w | where {|c| $c | str contains "Deployment/" } | length) 0 "nothing rolled"
	rm -rf $w.dir
}

def test_a_seed_file_stays_in_the_app_and_one_configmap_has_one_file [] {
	print "test a seed file that resolves outside the app, or two files for one ConfigMap, are refused..."
	let w = (sandbox)
	mkdir ($w.app | path join flags)
	'{}' | save -f ($w.app | path join flags a.json)
	'{}' | save -f ($w.app | path join flags b.json)
	# a file of our own outside the app (/etc/hosts is not in every CI container)
	'{}' | save -f ($w.dir | path join outside.json)
	^ln -sf ($w.dir | path join outside.json) ($w.app | path join flags link.json)
	let ask = {|seeds| in-world $w -c (script $w $"seed-files '($w.app)' {services: ($seeds)} | length") }
	let ok = (do $ask '{x: {seed: {cm: "flags/a.json"}}, y: {seed: {cm: "flags/a.json"}}}')
	assert equal ($ok.stdout | str trim) "1" $"($ok.stdout)($ok.stderr)"
	let link = (do $ask '{x: {seed: {cm: "flags/link.json"}}}')
	assert (has $link.stderr "resolves outside") $"exit ($link.exit_code) stdout ($link.stdout) stderr ($link.stderr)"
	# a link in a parent directory, and a relative climb out of the app
	'{}' | save -f ($w.dir | path join outside.json)
	^ln -sfn $w.dir ($w.app | path join outdir)
	let parent = (do $ask '{x: {seed: {cm: "outdir/outside.json"}}}')
	assert (has $parent.stderr "resolves outside") $"exit ($parent.exit_code) stdout ($parent.stdout) stderr ($parent.stderr)"
	let climb = (do $ask '{x: {seed: {cm: "flags/../../outside.json"}}}')
	assert (has $climb.stderr "resolves outside") $"exit ($climb.exit_code) stdout ($climb.stdout) stderr ($climb.stderr)"
	# a seed that is not a regular file (a directory) is refused
	let dir = (do $ask '{x: {seed: {cm: "flags"}}}')
	assert (has $dir.stderr "which is not a regular file") $"exit ($dir.exit_code) stdout ($dir.stdout) stderr ($dir.stderr)"
	let clash = (do $ask '{x: {seed: {cm: "flags/a.json"}}, y: {seed: {cm: "flags/b.json"}}}')
	assert (has $clash.stderr "seed the ConfigMap cm from more than one file") $clash.stderr
	rm -rf $w.dir
}

def test_an_old_database_pod_still_stopping_is_not_put_back_over [] {
	print "test an old database pod that is still stopping fails the wait without putting the old image back..."
	let w = (sandbox)
	"reg/aprende-database:17@sha256:old" | save -f ($w.state | path join previous_image)
	"" | save -f ($w.state | path join noprimary)
	"" | save -f ($w.state | path join old_pod_stopping)
	let body = (with-node $w "upsert waits.primary 1" $"release-app $app_info $node $meta $compose $facts [] (pushed-json)")
	let r = (in-world $w -c (script $w $body))
	assert ($r.exit_code != 0)
	assert (has $r.stderr "is still stopping 30 s after its grace ended") $r.stderr
	assert (has $r.stderr "the old database pod is still stopping: the image stays") $r.stderr
	let patch = (calls $w | where {|c| $c | str starts-with "patch cluster.postgresql.cnpg.io/aprende-db" })
	assert equal ($patch | length) 0 "the image was patched back while the operator was restarting the pod"
	rm -rf $w.dir
}

def test_a_standby_on_the_new_image_does_not_end_the_wait_for_a_stopping_old_pod [] {
	print "test an old pod stopping past its grace, with a standby already on the new image, fails the wait without putting the old image back..."
	let w = (sandbox)
	"reg/aprende-database:17@sha256:old" | save -f ($w.state | path join previous_image)
	"" | save -f ($w.state | path join noprimary)
	"" | save -f ($w.state | path join old_pod_stopping)
	"" | save -f ($w.state | path join standby_on_new)
	let body = (with-node $w "upsert waits.primary 1" $"release-app $app_info $node $meta $compose $facts [] (pushed-json)")
	let r = (in-world $w -c (script $w $body))
	assert ($r.exit_code != 0)
	assert (has $r.stderr "is still stopping 30 s after its grace ended") $r.stderr
	assert equal (calls $w | where {|c| $c | str starts-with "patch cluster.postgresql.cnpg.io/aprende-db" } | length) 0 "the image was patched back while an old pod was stopping"
	rm -rf $w.dir
}

def test_a_lease_lost_while_waiting_for_the_primary_never_puts_the_image_back [] {
	print "test a Lease another release takes during the primary wait stops the release with no image put back..."
	let w = (sandbox)
	for n in [crud electric auth caddy] { "3" | save -f ($w.state | path join revision $"aprende-($n)") }
	"reg/aprende-database:17@sha256:old" | save -f ($w.state | path join previous_image)
	"" | save -f ($w.state | path join noprimary)
	"5" | save -f ($w.state | path join stopping_reads)
	"" | save -f ($w.state | path join lease_steal_pods)
	let body = (with-node $w "upsert waits.primary 1" $"release-app $app_info $node $meta $compose $facts [] (pushed-json)")
	let r = (in-world $w -c (script $w $body))
	assert ($r.exit_code != 0)
	assert (has $r.stderr "no longer holds the pronto-release Lease of aprende") $r.stderr
	assert (not (has $r.stderr "putting back")) $r.stderr
	assert equal (calls $w | where {|c| $c | str starts-with "patch cluster.postgresql.cnpg.io/aprende-db" } | length) 0 "the stale release patched the other release's database image"
	assert equal (open --raw (ns-lease-path $w) | from json | get spec.holderIdentity) "other-host/7/thief" "the other release keeps its Lease"
	rm -rf $w.dir
}

def test_a_lease_taken_before_the_put_back_is_not_put_back_over [] {
	print "test a readiness timeout puts nothing back once another release holds the Lease..."
	let w = (sandbox)
	for n in [crud electric auth caddy] { "3" | save -f ($w.state | path join revision $"aprende-($n)") }
	"reg/aprende-database:17@sha256:old" | save -f ($w.state | path join previous_image)
	"" | save -f ($w.state | path join noprimary)
	"" | save -f ($w.state | path join lease_steal_pods)
	let body = (with-node $w "upsert waits.primary 1" $"release-app $app_info $node $meta $compose $facts [] (pushed-json)")
	let r = (in-world $w -c (script $w $body))
	assert ($r.exit_code != 0)
	assert (has $r.stderr "has no ready primary on") $r.stderr
	assert (has $r.stderr "the image is not put back") $r.stderr
	assert equal (calls $w | where {|c| $c | str starts-with "patch cluster.postgresql.cnpg.io/aprende-db" } | length) 0 "the image was patched back under another release's Lease"
	rm -rf $w.dir
}

def test_an_old_pod_stopping_in_its_grace_resets_the_primary_deadline [] {
	print "test each old pod stop inside its grace restarts the primary deadline, so a primary up after the first deadline passes..."
	let w = (sandbox)
	"reg/aprende-database:17@sha256:old" | save -f ($w.state | path join previous_image)
	"2" | save -f ($w.state | path join stopping_reads)
	"3" | save -f ($w.state | path join noprimary_reads)
	let body = (with-node $w "upsert waits.primary 5" $"release-app $app_info $node $meta $compose $facts [] (pushed-json)")
	let r = (in-world $w -c (script $w $body))
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	assert equal (calls $w | where {|c| $c | str starts-with "patch cluster.postgresql.cnpg.io/aprende-db" } | length) 0 "nothing was put back"
	rm -rf $w.dir
}

def test_a_new_image_pod_stopping_never_resets_the_primary_deadline [] {
	print "test a pod on the new image stopping again and again does not extend the primary wait: the image is put back at the deadline..."
	let w = (sandbox)
	"reg/aprende-database:17@sha256:old" | save -f ($w.state | path join previous_image)
	"" | save -f ($w.state | path join noprimary)
	"" | save -f ($w.state | path join new_pod_stopping)
	let body = (with-node $w "upsert waits.primary 1" $"release-app $app_info $node $meta $compose $facts [] (pushed-json)")
	let r = (in-world $w -c (script $w $body))
	assert ($r.exit_code != 0)
	assert (has $r.stderr "has no ready primary on") $r.stderr
	assert equal (calls $w | where {|c| $c | str starts-with "patch cluster.postgresql.cnpg.io/aprende-db" } | length) 1
	rm -rf $w.dir
}

def test_an_unreadable_lease_before_the_put_back_is_not_put_back_over [] {
	print "test a readiness timeout puts nothing back while the Lease cannot be read..."
	let w = (sandbox)
	"reg/aprende-database:17@sha256:old" | save -f ($w.state | path join previous_image)
	"" | save -f ($w.state | path join noprimary)
	"" | save -f ($w.state | path join lease_get_fail_pods)
	let body = (with-node $w "upsert waits.primary 1" $"release-app $app_info $node $meta $compose $facts [] (pushed-json)")
	let r = (in-world $w -c (script $w $body))
	assert ($r.exit_code != 0)
	assert (has $r.stderr "could not be read: the image is not put back") $r.stderr
	assert equal (calls $w | where {|c| $c | str starts-with "patch cluster.postgresql.cnpg.io/aprende-db" } | length) 0
	rm -rf $w.dir
}

def test_a_failed_read_is_never_taken_for_absent [] {
	print "test a failed read of the namespace, the database or a Deployment aborts, and only an absent one is absent..."
	let w = (sandbox)
	# the namespace: absent passes, a failed read refuses before any delete
	let absent = (in-world $w -c (script $w $"(inputs $w) check-ownership aprende $node"))
	assert equal $absent.exit_code 0 $absent.stderr
	"" | save -f ($w.state | path join read_fail_namespace)
	let del = (in-world $w $release_nu --app $w.app --delete --preview rc)
	assert ($del.exit_code != 0)
	assert (has $del.stderr "reading namespace aprende-rc failed, so its owner is unknown") $del.stderr
	assert equal (writes $w) []
	rm -f ($w.state | path join read_fail_namespace)
	# the database: a failed read stops the release before the Deployments
	"" | save -f ($w.state | path join read_fail_cluster)
	let c = (in-world $w -c (script $w $"(inputs $w) release-app $app_info $node $meta $compose $facts [] (pushed-json)"))
	assert ($c.exit_code != 0)
	assert (has $c.stderr "reading the database cluster aprende-db failed") $c.stderr
	assert equal (writes $w) [] "a failed read applies nothing at all, not even the namespace"
	rm -f ($w.state | path join read_fail_cluster)
	# a refused recovery patch is told with the startup error
	rm -f ($w.state | path join calls.jsonl)
	"reg/aprende-database:17@sha256:old" | save -f ($w.state | path join previous_image)
	"" | save -f ($w.state | path join noprimary)
	"" | save -f ($w.state | path join patch_fail)
	let body = (with-node $w "upsert waits.primary 1" $"release-app $app_info $node $meta $compose $facts [] (pushed-json)")
	let p = (in-world $w -c (script $w $body))
	assert ($p.exit_code != 0)
	assert (has $p.stderr "has no ready primary on") $p.stderr
	assert (has $p.stderr "putting back the database image reg/aprende-database:17@sha256:old failed") $p.stderr
	rm -rf $w.dir
}

def test_the_database_put_back_is_waited_for_and_said [] {
	print "test after the image is put back the release waits for the old image and says whether the database came back on it, or that the old pod is still stopping, or that it is unknown, and puts nothing back when the image did not change..."
	let old = "reg/aprende-database:17@sha256:old"
	let cases = [
		{name: ready, stuck: true, says: $"; the database is back on ($old)", waits: 2}
		{name: timeout, stuck: false, says: $"; it did not come back on ($old) either: cluster/aprende-db has no ready primary on ($old)", waits: 2}
		{name: stopping, state: stuck_after_patch, says: $"; ($old) was put back in the spec, and the old database pod is still stopping: the operator has not finished restarting onto it", waits: 2}
		{name: lease, state: lease_steal_on_patch, says: $"; ($old) was put back in the spec, but whether the database came back on it is unknown: ", waits: 1}
	]
	for case in $cases {
		let w = (sandbox)
		for n in [crud electric auth caddy] { "3" | save -f ($w.state | path join revision $"aprende-($n)") }
		$old | save -f ($w.state | path join previous_image)
		match ($case.name) {
			"ready" => { "reg/stuck" | save -f ($w.state | path join stuck_image) }
			"timeout" => { "" | save -f ($w.state | path join noprimary) }
			_ => { "" | save -f ($w.state | path join noprimary); "" | save -f ($w.state | path join $case.state) }
		}
		let body = (with-node $w "upsert waits.primary 1" $"release-app $app_info $node $meta $compose $facts [] (pushed-json)")
		let r = (in-world $w -c (script $w $body))
		assert ($r.exit_code != 0)
		assert (has $r.stderr "has no ready primary on") $"($case.name): ($r.stderr)"
		assert (has $r.stderr $case.says) $"($case.name): ($r.stderr)"
		assert equal (calls $w | where {|c| $c | str starts-with "patch cluster.postgresql.cnpg.io/aprende-db" } | length) 1 $case.name
		rm -rf $w.dir
	}
	# the image the Cluster already had: the wait timed out on it, and there is nothing to put back, 
	let w = (sandbox)
	for n in [crud electric auth caddy] { "3" | save -f ($w.state | path join revision $"aprende-($n)") }
	"" | save -f ($w.state | path join noprimary)
	"reg/other:1" | save -f ($w.state | path join previous_image)
	let body = (with-node $w "upsert waits.primary 1" $"release-app $app_info $node $meta $compose $facts [] (pushed-json)")
	let first = (in-world $w -c (script $w $body))
	assert ($first.exit_code != 0)
	let image = (open --raw ($w.state | path join new_image) | str trim)
	rm -rf $w.dir
	let same = (sandbox)
	for n in [crud electric auth caddy] { "3" | save -f ($same.state | path join revision $"aprende-($n)") }
	"" | save -f ($same.state | path join noprimary)
	$image | save -f ($same.state | path join previous_image)
	let again = (in-world $same -c (script $same (with-node $same "upsert waits.primary 1" $"release-app $app_info $node $meta $compose $facts [] (pushed-json)")))
	assert ($again.exit_code != 0)
	assert (has $again.stderr "which is the image it had before: there is nothing to put back") $again.stderr
	assert (not (has $again.stderr "putting back")) $again.stderr
	assert (not (has $again.stderr "came back")) $again.stderr
	assert equal (calls $same | where {|c| $c | str starts-with "patch cluster.postgresql.cnpg.io/aprende-db" } | length) 0
	rm -rf $same.dir
}

def test_the_lease_is_renewed_before_the_database_image_is_put_back [] {
	print "test the pronto-release Lease is renewed before the database image is put back, and a Lease that is no longer this release's puts nothing back..."
	let old = "reg/aprende-database:17@sha256:old"
	let run = {|w, from, switch|
		for n in [crud electric auth caddy] { "3" | save -f ($w.state | path join revision $"aprende-($n)") }
		$old | save -f ($w.state | path join previous_image)
		"" | save -f ($w.state | path join noprimary)
		$from | into string | save -f ($w.state | path join $switch)
		in-world $w -c (script $w (with-node $w "upsert waits.primary 1" $"release-app $app_info $node $meta $compose $facts [] (pushed-json)"))
	}
	# how many Lease renewals are made before the image is put back
	let base = (sandbox)
	let first = (do $run $base 100000 lease_patch_fail_from)
	assert ($first.exit_code != 0)
	let log = (calls $base)
	let cut = ($log | enumerate | where {|e| $e.item | str starts-with "patch cluster.postgresql.cnpg.io/aprende-db" } | get index | first)
	let before = ($log | first $cut | where {|c| $c | str starts-with "patch lease" } | length)
	assert ($before > 0) "no Lease renewal at all before the image is put back"
	rm -rf $base.dir
	# the last of them (the one just before the patch) finds the Lease taken (a conflict): nothing is put back, and the error says why
	let w = (sandbox)
	let r = (do $run $w $before lease_patch_conflict_from)
	assert ($r.exit_code != 0)
	assert (has $r.stderr "could not be renewed, so reg/aprende-database:17@sha256:old was not put back: this release no longer holds the pronto-release Lease") $r.stderr
	assert equal (calls $w | where {|c| $c | str starts-with "patch cluster.postgresql.cnpg.io/aprende-db" } | length) 0 "the image was put back though the Lease could not be renewed"
	rm -rf $w.dir
}

def test_serving_prints_the_recorded_commit [] {
	print "test --serving prints the recorded commit (empty when none), writes nothing, and a failed read fails..."
	let w = (sandbox)
	let none = (in-world $w $release_nu --app $w.app --serving)
	assert equal $none.exit_code 0 $none.stderr
	assert (has $none.stdout "serving ") $none.stdout
	"abc123def" | save -f ($w.state | path join serving_sha)
	let r = (in-world $w $release_nu --app $w.app --serving)
	assert equal $r.exit_code 0 $r.stderr
	assert (has $r.stdout "serving abc123def") $r.stdout
	assert equal (writes $w) []
	let both = (in-world $w $release_nu --app $w.app --serving --check)
	assert ($both.exit_code != 0) "--serving goes with no other flag"
	"" | save -f ($w.state | path join read_fail_configmap)
	let bad = (in-world $w $release_nu --app $w.app --serving)
	assert ($bad.exit_code != 0) "a failed read fails"
	rm -rf $w.dir
}

def test_a_configmap_read_fails_on_its_own_switch [] {
	print "test read_fail_cluster fails the database's read and not the pronto-release record's, read_fail_configmap the record's..."
	let w = (sandbox)
	"abc123def" | save -f ($w.state | path join serving_sha)
	"" | save -f ($w.state | path join read_fail_cluster)
	let r = (in-world $w $release_nu --app $w.app --serving)
	assert equal $r.exit_code 0 $r.stderr
	assert (has $r.stdout "serving abc123def") $r.stdout
	rm -f ($w.state | path join read_fail_cluster)
	"" | save -f ($w.state | path join read_fail_configmap)
	let bad = (in-world $w $release_nu --app $w.app --serving)
	assert ($bad.exit_code != 0) "a failed read of the record fails --serving"
	rm -rf $w.dir
}

def test_scratch_files_go_under_the_runners_temp_folder [] {
	print "test the release's scratch files go under RUNNER_TEMP when the runner has one, else the system's temp folder..."
	let d = (mktemp -d -t runner-temp.XXXXXX | str trim)
	assert equal (with-env {RUNNER_TEMP: $d} { scratch temp-dir }) $d
	let f = (with-env {RUNNER_TEMP: $d} { mktemp --tmpdir-path (scratch temp-dir) node-tunnel.XXXXXX | str trim })
	assert ($f | str starts-with $d) $f
	assert equal (with-env {RUNNER_TEMP: null} { scratch temp-dir }) $nu.temp-dir
	assert equal (with-env {RUNNER_TEMP: ""} { scratch temp-dir }) $nu.temp-dir
	# the folder goes into `sh -c`: a relative path, a quote, a backtick or a newline is refused, not used
	for bad in ["relative/dir" "/tmp/it's" "/tmp/a\"b" "/tmp/a`b" "/tmp/a\nb"] {
		let r = (try { with-env {RUNNER_TEMP: $bad} { scratch temp-dir } | to json --raw } catch {|e| $e.msg })
		assert ($r | str contains "RUNNER_TEMP must be an absolute path") $"($bad | to json --raw): ($r)"
	}
	rm -rf $d
}

def test_no_scratch_file_is_made_outside_the_runners_temp_folder [] {
	print "test every mktemp of the release and its tunnel (but the dump command, which runs on the node) names the runner's temp folder, so its cleanup reaps what a killed release left..."
	for f in [release.nu tunnel.nu runtime.nu render.nu push.nu tenant.nu] {
		let bad = (open --raw ($engine_dir | path join $f) | lines | where {|l| ($l =~ 'mktemp') and not ($l | str trim | str starts-with '#') and not ($l =~ 'tmpdir-path \(') and not ($l | str starts-with 'export const db_dump_client') })
		assert equal $bad [] $"($f) makes a scratch file in the system's temp folder"
	}
}

def test_a_failed_deployment_read_is_neither_unchanged_nor_changed [] {
	print "test a Deployment whose revision cannot be read is a rollback failure, one that is absent has revision 0..."
	let w = (sandbox)
	let r0 = (in-world $w -c (script $w $"use ($engine_dir | path join rollback.nu); rollback revision aprende-crud aprende"))
	assert (has $r0.stdout "0") $r0.stdout
	"3" | save -f ($w.state | path join revision aprende-electric)
	"3" | save -f ($w.state | path join revision aprende-crud)
	"aprende-crud" | save -f ($w.state | path join read_fail_deployment)
	let e = (in-world $w -c (script $w $"use ($engine_dir | path join rollback.nu); rollback revision aprende-crud aprende"))
	assert ($e.exit_code != 0) "a failed read is an error, not revision 0"
	let u = (in-world $w -c (script $w $"use ($engine_dir | path join rollback.nu); rollback undo [{name: aprende-crud, revision: 3}, {name: aprende-electric, revision: 3}] aprende | to json --raw"))
	assert equal $u.exit_code 0 $u.stderr
	assert (has $u.stdout '"failed":[{"name":"aprende-crud"') $u.stdout
	assert equal (calls $w | where {|c| $c | str starts-with "rollout undo" }) [] "nothing was undone: electric is unchanged, crud could not be read"
	rm -rf $w.dir
}

def test_a_namespace_the_release_did_not_label_is_not_its_to_touch [] {
	print "test an existing namespace without the release's label is refused (and never deleted), --adopt takes it for a release..."
	let w = (sandbox)
	mkdir ($w.state | path join namespaces)
	"{}" | save -f ($w.state | path join namespaces aprende-rc)
	"{}" | save -f ($w.state | path join namespaces aprende)
	let del = (in-world $w $release_nu --app $w.app --delete --preview rc)
	assert ($del.exit_code != 0)
	assert (has $del.stderr "namespace aprende-rc exists but is not labelled pronto.dev/release=aprende and pronto.dev/preview=rc") $del.stderr
	assert equal (writes $w) []
	let refused = (in-world $w -c (script $w $"(inputs $w) check-ownership aprende $node"))
	assert ($refused.exit_code != 0)
	assert (has $refused.stderr "--adopt takes it")
	let adopted = (in-world $w -c (script $w $"(inputs $w) check-ownership aprende $node --adopt"))
	assert equal $adopted.exit_code 0 $adopted.stderr
	let adopted_delete = (in-world $w -c (script $w $"(inputs $w) check-ownership aprende \($node | upsert preview rc\) --adopt --delete"))
	assert ($adopted_delete.exit_code != 0) "--adopt never takes a namespace to delete it"
	# labelled, and the preview's name right: passes
	{"pronto.dev/release": "aprende", "pronto.dev/preview": "rc"} | to json | save -f ($w.state | path join namespaces aprende-rc)
	let ok = (in-world $w $release_nu --app $w.app --delete --preview rc)
	assert equal $ok.exit_code 0 $"($ok.stdout)($ok.stderr)"
	assert equal (writes $w) ["delete namespace aprende-rc --ignore-not-found --wait=true"]
	rm -rf $w.dir
}

def test_rollback_goes_through_every_deployment [] {
	print "test a Deployment that cannot be put back does not stop the others, and every failure is told..."
	let w = (sandbox)
	for n in [crud electric auth caddy] { "3" | save -f ($w.state | path join revision $"aprende-($n)") }
	"aprende-crud" | save -f ($w.state | path join undo_fail)
	"aprende-electric" | save -f ($w.state | path join rollout_fail)
	let r = (in-world $w -c (script $w $"(inputs $w) release-app $app_info $node $meta $compose $facts [] (pushed-json)"))
	assert ($r.exit_code != 0)
	let undone = (calls $w | where {|c| $c | str starts-with "rollout undo" })
	assert equal ($undone | length) 4 "every Deployment was tried"
	assert (has $r.stderr "rolled back aprende-electric, aprende-auth, aprende-caddy") $r.stderr
	assert (has $r.stderr "could not roll back aprende-crud: error: no rollout history found") $r.stderr
	rm -rf $w.dir
}

def test_barman_and_gateway_api_versions_are_checked [] {
	print "test the barman-cloud plugin's and the Gateway API's versions are held to #Operators..."
	let w = (sandbox)
	{"barman-cloud": "ghcr.io/cloudnative-pg/plugin-barman-cloud:v0.14.0"} | to json | save -f ($w.state | path join operators.json)
	let r = (in-world $w -c (script $w $"(inputs $w) check-operators $node"))
	assert (has $r.stderr "barmanCloud: the node runs 0.14.0, the engine's schema is written for 0.15.1") $r.stderr
	rm -f ($w.state | path join operators.json)
	"v1.1.0" | save -f ($w.state | path join gateway_api)
	let g = (in-world $w -c (script $w $"(inputs $w) check-operators $node"))
	assert (has $g.stderr "the node's Gateway API CRDs are 1.1.0, the engine's schema is written for 1.2.1") $g.stderr
	rm -rf $w.dir
}

def test_sops_keeps_secrets_alone_and_no_backup_credentials_for_a_preview [] {
	print "test only Secrets of the SOPS file are applied, and a preview gets no backup credentials..."
	let w = (sandbox)
	"apiVersion: v1\nkind: Secret\nmetadata:\n  name: keep\n---\napiVersion: v1\nkind: ConfigMap\nmetadata:\n  name: notasecret\n---\napiVersion: v1\nkind: Secret\nmetadata:\n  name: aprende-backup-s3\n" | save -f ($w.dir | path join sops.yaml)
	"" | save -f ($w.app | path join secrets.rc.enc.yaml)
	let body = (inputs $w --preview rc) + " let node = ($node | upsert backups {credentials: 'aprende-backup-s3', bucket: 'b', path: 'p'}); preflight $app_info $node $fwd --check | each {|s| $s.metadata.name + '@' + $s.metadata.namespace } | to json --raw"
	let r = (in-world $w -c (script $w $body))
	assert equal $r.exit_code 0 $r.stderr
	assert equal ($r.stdout | str trim) '["keep@aprende-rc"]'
	rm -rf $w.dir
}

# The files the fake sops was asked to decrypt, one per call (file names only, never a value).
def sops-calls [w: record]: nothing -> list<string> {
	let f = ($w.dir | path join sops.log)
	if ($f | path exists) { open --raw $f | lines } else { [] }
}

def test_a_preview_decrypts_only_its_own_sops_file [] {
	print "test a preview decrypts secrets.<preview>.enc.yaml and never production's or another preview's file..."
	let w = (sandbox)
	"apiVersion: v1\nkind: Secret\nmetadata:\n  name: keep\n" | save -f ($w.dir | path join sops.yaml)
	for f in [secrets.metal.enc.yaml secrets.other.enc.yaml secrets.rc.enc.yaml] { "" | save -f ($w.app | path join $f) }
	let r = (in-world $w -c (script $w ((inputs $w --preview rc) + " preflight $app_info $node $fwd --check | each {|s| $s.metadata.name + '@' + $s.metadata.namespace } | to json --raw")))
	assert equal $r.exit_code 0 $r.stderr
	assert equal ($r.stdout | str trim) '["keep@aprende-rc"]'
	assert equal (sops-calls $w | each {|c| $c | split row "/" | last }) ["secrets.rc.enc.yaml"]
	rm -rf $w.dir
}

def test_a_preview_without_its_own_sops_file_decrypts_nothing [] {
	print "test a preview with no file of its own never falls back to production's SOPS file..."
	let w = (sandbox)
	"apiVersion: v1\nkind: Secret\nmetadata:\n  name: keep\n" | save -f ($w.dir | path join sops.yaml)
	"" | save -f ($w.app | path join secrets.metal.enc.yaml)
	let r = (in-world $w -c (script $w ((inputs $w --preview rc) + " preflight $app_info $node $fwd --check | length")))
	assert equal $r.exit_code 0 $r.stderr
	assert equal ($r.stdout | str trim) "0"
	assert equal (sops-calls $w) []
	rm -rf $w.dir
}

def test_a_preview_refuses_a_sops_file_that_is_not_its_own [] {
	print "test a preview whose Node.secrets names another file, or whose file links out of the app, is refused before sops runs..."
	let w = (sandbox)
	"apiVersion: v1\nkind: Secret\nmetadata:\n  name: keep\n" | save -f ($w.dir | path join sops.yaml)
	for f in [secrets.metal.enc.yaml secrets.other.enc.yaml] { "" | save -f ($w.app | path join $f) }
	for named in [secrets.metal.enc.yaml secrets.other.enc.yaml] {
		let r = (in-world $w -c (script $w ((inputs $w --preview rc) + $" let node = \($node | upsert secrets '($named)'\); preflight $app_info $node $fwd --check")))
		assert ($r.exit_code != 0) $"($named) was not refused"
		assert (has $r.stderr "reads only secrets.rc.enc.yaml") $r.stderr
	}
	let m = (in-world $w -c (script $w ((inputs $w --preview metal) + " preflight $app_info $node $fwd --check")))
	assert ($m.exit_code != 0) "--preview metal was not refused"
	assert (not (has $m.stderr "sops -d")) $m.stderr
	"" | save -f ($w.dir | path join outside.enc.yaml)
	^ln -s ($w.dir | path join outside.enc.yaml) ($w.app | path join secrets.rc.enc.yaml)
	let l = (in-world $w -c (script $w ((inputs $w --preview rc) + " preflight $app_info $node $fwd --check")))
	assert ($l.exit_code != 0) "a linked file was not refused"
	assert (has $l.stderr "is a link") $l.stderr
	rm -f ($w.app | path join secrets.rc.enc.yaml)
	^ln -s ($w.app | path join secrets.other.enc.yaml) ($w.app | path join secrets.rc.enc.yaml)
	let i = (in-world $w -c (script $w ((inputs $w --preview rc) + " preflight $app_info $node $fwd --check")))
	assert ($i.exit_code != 0) "a link inside the app was not refused"
	assert (has $i.stderr "is a link") $i.stderr
	assert equal (sops-calls $w) []
	rm -rf $w.dir
}

# The docker calls of a world, one line each.
def docker-calls [w: record]: nothing -> list<string> {
	let f = ($w.dir | path join docker.log)
	if ($f | path exists) { open --raw $f | lines } else { [] }
}

# The local ports ssh was asked to forward: api, buildkit, registry.
# A release that went through: exit 0, or 3 where only its registry maintenance failed (the sandbox's registry answers nothing).
def released [r: record]: nothing -> bool {
	$r.exit_code == 0 or ($r.exit_code == 3 and ($r.stderr | str contains "MAINTENANCE FAILED"))
}

def forwarded [w: record]: nothing -> record {
	let p = (open --raw ($w.dir | path join ssh.log) | lines | first | parse --regex '-L (?<p>[^ :]+):' | get p)
	{api: $p.0, buildkit: $p.1, registry: $p.2}
}

def test_a_release_builds_on_the_nodes_buildkitd_and_pushes_to_its_registry [] {
	print "test a release builds through a remote builder on the tunnel's buildkitd socket, tags the node registry's names, reads the database's major, and a failed prune ends it with status 3, the release live..."
	let w = (sandbox)
	let r = (in-world $w $release_nu --app $w.app)
	assert (released $r)
	let fwd = (forwarded $w)
	let docker = (docker-calls $w)
	let create = ($docker | where {|l| $l | str starts-with "buildx create" })
	assert equal ($create | length) 2 "one builder for the preflight, one for the build"
	assert ($create | all {|l| $l =~ $"^buildx create --name node-[a-z0-9]{6} --driver remote unix://($fwd.buildkit)$" }) ($create | str join "\n")
	let bake = ($docker | where {|l| $l | str starts-with "buildx bake" })
	assert equal ($bake | length) 1
	assert (has $bake.0 "--push --provenance=false")
	assert (has $bake.0 "--set *.platform=linux/amd64")
	assert ($bake.0 =~ '--builder node-[a-z0-9]{6} ')
	assert ($bake.0 =~ '--allow=fs.read=\S+/app')
	for svc in [database crud electric auth caddy migrate] {
		assert (has $bake.0 $"--set ($svc).tags=127.0.0.1:5000/aprende-($svc):release") $"($svc) is tagged as the node names it"
	}
	assert (not ($bake.0 | str contains "cache-from")) "the buildkitd's own cache, not the registry's"
	# the database's tag is its PG_MAJOR, read from the registry through the tunnel
	let crane = (open --raw ($w.dir | path join crane.log) | lines)
	assert ($crane.0 =~ $"^config --insecure 127.0.0.1:($fwd.registry)/aprende-database@sha256:[0-9a-f]{64}$") $crane.0
	assert ((open --raw ($w.state | path join cluster_image) | str trim) =~ '^127.0.0.1:5000/aprende-database:17@sha256:[0-9a-f]{64}$')
	# the builders are gone
	assert equal ($docker | where {|l| $l | str starts-with "buildx rm node-" } | length) 2
	assert (not ((open --raw ($w.dir | path join docker_config) | str trim) | path exists)) "the release's docker config is gone"
	assert (has $r.stdout "[SUCCESS] Released aprende")
	# no listener behind the registry's forward: the prune fails, the release is live all the same, and the command says so
	# with its own status (3), after the tunnel is closed
	assert equal $r.exit_code 3 $r.stderr
	assert (has $r.stderr "MAINTENANCE FAILED: the node's registry was not pruned") $r.stderr
	assert (not ((open --raw ($w.dir | path join ssh.log) | str contains "-L 5000:")))
	# a preview is tagged for itself
	let p = (in-world $w $release_nu --app $w.app --preview rc)
	assert (released $p) $"($p.stdout)\n($p.stderr)"
	let pbake = (docker-calls $w | where {|l| $l | str starts-with "buildx bake" } | last)
	assert (has $pbake "--set crud.tags=127.0.0.1:5000/aprende-crud:rc")
	rm -rf $w.dir
}

def test_the_build_context_is_the_tree_git_sees [] {
	print "test the build context is the app as git sees it: no ignored file, no .certs/..."
	let w = (sandbox)
	"ignored.txt\n" | save -f ($w.app | path join .gitignore)
	"x" | save -f ($w.app | path join ignored.txt)
	"x" | save -f ($w.app | path join kept.txt)
	mkdir ($w.app | path join .certs)
	"KEY" | save -f ($w.app | path join .certs key.pem)
	let r = (in-world $w $release_nu --app $w.app --check --build)
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	let tree = (open --raw ($w.dir | path join bake_tree) | lines)
	assert ("./kept.txt" in $tree) ($tree | str join "\n")
	assert ("./.gitignore" in $tree)
	assert (not ("./ignored.txt" in $tree)) "an ignored file is not uploaded"
	assert (not ($tree | any {|f| $f | str starts-with "./.certs/" })) "no certificate pair"
	assert ((open --raw ($w.dir | path join bake_pwd) | str trim) | str ends-with "/app") "bake runs in the staged tree"
	rm -rf $w.dir
}

def test_the_door_image_is_built_only_with_the_dapr_guard [] {
	print "test a build refuses a docker/Caddyfile without the doorguard block, naming the plugin, and accepts one with it..."
	let w = (sandbox)
	mkdir ($w.app | path join docker)
	"(app) {\n  handle /img/* {\n    respond 200\n  }\n}\n" | save -f ($w.app | path join docker Caddyfile)
	let bad = (in-world $w $release_nu --app $w.app --check --build)
	assert ($bad.exit_code != 0) "a Caddyfile without the guard fails the build"
	assert (has $bad.stderr "lacks the Dapr guard") $bad.stderr
	assert (has $bad.stderr "doorguard") $bad.stderr
	"(app) {\n  # PRONTO-1307: no public prefix reaches a Dapr API path of its sidecar\n  @daprapi path_regexp daprapi (?i)^/(crud|img|blobs|electric)/v1\\.0(-alpha1)?(/|$)\n  handle @daprapi {\n    respond 404\n  }\n  handle /img/* {\n    respond 200\n  }\n}\n\n:{$PORT:8080} {\n  bind {$PRONTO_DOOR_BIND:127.0.0.1 [::1]}\n  import app\n}\n" | save -f ($w.app | path join docker Caddyfile)
	let ok = (in-world $w $release_nu --app $w.app --check --build)
	assert equal $ok.exit_code 0 $"($ok.stdout)\n($ok.stderr)"
	# PRONTO-669: the door's listeners are asked of caddy with PRONTO_DOOR_BIND unset: any beyond loopback fails the build, whatever the
	# Caddyfile's shape, naming the plugin
	let guard = "(app) {\n  # PRONTO-1307: no public prefix reaches a Dapr API path of its sidecar\n  @daprapi path_regexp daprapi (?i)^/(crud|img|blobs|electric)/v1\\.0(-alpha1)?(/|$)\n  handle @daprapi {\n    respond 404\n  }\n  handle /img/* {\n    respond 200\n  }\n}\n\n"
	let bind = "  bind {$PRONTO_DOOR_BIND:127.0.0.1 [::1]}\n"
	let wide = {
		"a site with no bind": ":{$PORT:8080} {\n  import app\n}\n"
		"one site bound and another not": $":{$PORT:8080} {\n($bind)  import app\n}\n\nhttps://localhost:{$CADDY_DOOR_PORT:8443} {\n  import app\n}\n"
		"a site on one line": ":{$PORT:8080} { import app }\n"
		"a site with its brace on the next line": ":{$PORT:8080}\n{\n  import app\n}\n"
		"an indented site": "  :{$PORT:8080} {\n    import app\n  }\n"
		"a bind the app set by hand": $":{$PORT:8080} {\n($bind)  bind 0.0.0.0\n  import app\n}\n"
		"a bind by hand instead of the guard's": ":{$PORT:8080} {\n  bind 0.0.0.0\n  import app\n}\n"
		"a quoted bind": ":{$PORT:8080} {\n  \"bind\" {$LAN:127.0.0.1}\n  import app\n}\n"
		"a bind that reads another variable": ":{$PORT:8080} {\n  bind {$LAN:127.0.0.1}\n  import app\n}\n"
	}
	for c in ($wide | transpose name caddyfile) {
		($guard + $c.caddyfile) | save -f ($w.app | path join docker Caddyfile)
		let r = (in-world $w $release_nu --app $w.app --check --build)
		assert ($r.exit_code != 0) $"($c.name) fails the build"
		assert (has $r.stderr "PRONTO-669") $"($c.name): ($r.stderr)"
		assert (has $r.stderr "doorguard") $"($c.name): ($r.stderr)"
	}
	# bound, with the guard's own line, the door listens on loopback and the build goes on
	($guard + $":{$PORT:8080} {\n($bind)  import app\n}\n\nhttps://localhost:{$CADDY_DOOR_PORT:8443} {\n($bind)  import app\n}\n") | save -f ($w.app | path join docker Caddyfile)
	let bound = (in-world $w $release_nu --app $w.app --check --build)
	assert equal $bound.exit_code 0 $"($bound.stdout)\n($bound.stderr)"
	# PRONTO-916: a guard whose pattern is case-sensitive is the bypass: the build refuses it, naming the refresh
	"(app) {\n  # PRONTO-1307: no public prefix reaches a Dapr API path of its sidecar\n  @daprapi path_regexp daprapi ^/(crud|img|blobs|electric)/v1\\.0(-alpha1)?(/|$)\n  handle @daprapi {\n    respond 404\n  }\n  handle /img/* {\n    respond 200\n  }\n}\n" | save -f ($w.app | path join docker Caddyfile)
	let stale = (in-world $w $release_nu --app $w.app --check --build)
	assert ($stale.exit_code != 0) "a case-sensitive guard fails the build"
	assert (has $stale.stderr "case-sensitive") $stale.stderr
	assert (has $stale.stderr "doorguard") $stale.stderr
	# An app that builds a door and has no Caddyfile on either layout fails closed: the check once passed it unseen (pronto 1.34 moved the file).
	rm -rf ($w.app | path join docker)
	let none = (in-world $w $release_nu --app $w.app --check --build)
	assert ($none.exit_code != 0) "an app with a door and no Caddyfile fails the build"
	assert (has $none.stderr "has no docker/Caddyfile") $none.stderr
	assert (has $none.stderr ".pronto/docker/Caddyfile") $none.stderr
	# On pronto 1.34's layout (the manifest lists the file under .pronto/) the door's Caddyfile is read there: a guarded one passes, one without the guard fails.
	mkdir ($w.app | path join .pronto docker)
	{written: [".pronto/docker/Caddyfile"]} | to json | save -f ($w.app | path join .pronto manifest.json)
	"(app) {\n  handle /img/* {\n    respond 200\n  }\n}\n" | save -f ($w.app | path join .pronto docker Caddyfile)
	let moved_bad = (in-world $w $release_nu --app $w.app --check --build)
	assert ($moved_bad.exit_code != 0) "a Caddyfile under .pronto/ without the guard fails the build"
	assert (has $moved_bad.stderr "lacks the Dapr guard") $moved_bad.stderr
	"(app) {\n  # PRONTO-1307: no public prefix reaches a Dapr API path of its sidecar\n  @daprapi path_regexp daprapi (?i)^/(crud|img|blobs|electric)/v1\\.0(-alpha1)?(/|$)\n  handle @daprapi {\n    respond 404\n  }\n  handle /img/* {\n    respond 200\n  }\n}\n\n:{$PORT:8080} {\n  bind {$PRONTO_DOOR_BIND:127.0.0.1 [::1]}\n  import app\n}\n" | save -f ($w.app | path join .pronto docker Caddyfile)
	let moved_ok = (in-world $w $release_nu --app $w.app --check --build)
	assert equal $moved_ok.exit_code 0 $"($moved_ok.stdout)\n($moved_ok.stderr)"
	rm -rf $w.dir
}

def test_check_build_pushes_under_check_and_writes_nothing_to_the_cluster [] {
	print "test --check --build builds under the tag check, dry-runs with the real digests and writes nothing to the cluster..."
	let w = (sandbox)
	let r = (in-world $w $release_nu --app $w.app --check --build)
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	let bake = (docker-calls $w | where {|l| $l | str starts-with "buildx bake" })
	assert equal ($bake | length) 1
	assert (has $bake.0 "--set crud.tags=127.0.0.1:5000/aprende-crud:check")
	assert equal (writes $w) []
	assert (has $r.stdout "check passed")
	let last = (open --raw ($w.state | path join all_objects.jsonl))
	assert ($last =~ 'aprende-crud:check@sha256:[0-9a-f]{64}') "the dry run names the pushed digest"
	assert (not ($last | str contains "0000000000000000")) "no placeholder digest"
	assert (not ((open --raw ($w.dir | path join ssh.log)) | str contains "garbage")) "nothing is pruned by a check"
	assert (not ((calls $w) | any {|c| $c | str starts-with "exec" })) "a check never runs the registry's garbage collector"
	rm -rf $w.dir
}

def test_build_alone_is_refused [] {
	print "test --build without --check is refused before the tunnel opens..."
	let w = (sandbox)
	let r = (in-world $w $release_nu --app $w.app --build)
	assert ($r.exit_code != 0)
	assert (has $r.stderr "--build only goes with --check: a release always builds") $r.stderr
	assert (not ($w.dir | path join ssh.log | path exists)) "ssh was not started"
	assert equal (writes $w) []
	rm -rf $w.dir
}

# A release whose Node builds on the machine that releases it (`Node: build: builder: "local"`).
def local-builder [w: record] {
	"\nNode: build: builder: \"local\"\n" | save --append ($w.app | path join release.cue)
}

def test_a_local_build_bakes_before_the_tunnel_and_the_lease_and_pushes_with_crane [] {
	print "test build.builder local bakes OCI archives on a docker-container builder before the tunnel opens and before the registry's lease, pushes each with crane through the registry's forward, forwards no buildkitd, and answers the same record; the default builder is unchanged..."
	let w = (sandbox)
	local-builder $w
	let r = (in-world $w $release_nu --app $w.app)
	assert (released $r) $"($r.stdout)\n($r.stderr)"
	let docker = (docker-calls $w)
	assert equal ($docker | where {|l| $l | str contains "--driver remote" } | length) 0 "no remote builder: the node's buildkitd is not used"
	assert equal ($docker | where {|l| $l | str starts-with "buildx inspect pronto-node-build --bootstrap" } | length) 1
	let bake = ($docker | where {|l| $l | str starts-with "buildx bake" })
	assert equal ($bake | length) 1 "one bake for every service"
	assert (has $bake.0 "--builder pronto-node-build ")
	assert (has $bake.0 "--provenance=false")
	assert (has $bake.0 "--set *.platform=linux/amd64")
	assert (not ($bake.0 | str contains "--push")) "the bake pushes nothing: crane does"
	for svc in [database crud electric auth caddy migrate] {
		assert (has $bake.0 $"--set ($svc).output=type=oci,dest=") $"($svc) is exported as an OCI archive"
		assert (has $bake.0 $"--set ($svc).tags=127.0.0.1:5000/aprende-($svc):release") $"($svc) is tagged as the node names it"
	}
	assert (open --raw ($w.dir | path join bake_env) | str contains "SOURCE_DATE_EPOCH=0") "a reproducible build"
	assert (not ($w.dir | path join bake_after_tunnel | path exists)) "the bake ran before the tunnel was opened"
	assert ((open --raw ($w.dir | path join bake_lease_calls) | str trim) in ["" "0"]) "the bake ran before the registry's lease"
	# the tunnel carries the API and the registry alone
	let ssh = (open --raw ($w.dir | path join ssh.log) | lines | first)
	assert equal ($ssh | split row " -L " | length) 3 "two forwards"
	assert (not ($ssh | str contains "bk.sock")) "no buildkitd socket is forwarded"
	# crane pushed each service to the registry's forward, with the lease held
	let pushes = (open --raw ($w.dir | path join crane.log) | lines | where {|l| $l | str starts-with "push " })
	assert equal ($pushes | length) 6
	for svc in [database crud electric auth caddy migrate] {
		assert ($pushes | any {|l| $l =~ $"^push --insecure \\S+ 127\\.0\\.0\\.1:\\d+/aprende-($svc):release$" }) $"($svc) was pushed: ($pushes | str join ' | ')"
	}
	assert (open --raw ($w.dir | path join crane_lease_calls) | lines | all {|n| ($n | into int) > 0 }) "every push held the lease"
	# the record's shape: the database's tag is its Postgres major, the digest the one crane reported
	assert ((open --raw ($w.state | path join cluster_image) | str trim) =~ '^127.0.0.1:5000/aprende-database:17@sha256:[0-9a-f]{64}$')
	let work = (open --raw ($w.dir | path join bake_pwd) | str trim | path dirname)
	assert (not ($work | path exists)) "the scratch folder is gone"
	# the default builder: the node's buildkitd, pushed by the bake
	let d = (sandbox)
	let rd = (in-world $d $release_nu --app $d.app)
	assert (released $rd)
	let dock = (docker-calls $d)
	assert equal ($dock | where {|l| $l | str contains "pronto-node-build" } | length) 0
	assert (has ($dock | where {|l| $l | str starts-with "buildx bake" } | first) "--push")
	assert equal (open --raw ($d.dir | path join crane.log) | lines | where {|l| $l | str starts-with "push " } | length) 0
	rm -rf $w.dir $d.dir
}

def test_a_local_build_creates_its_builder_when_it_is_missing [] {
	print "test a local build creates its docker-container builder when the docker context has none..."
	let w = (sandbox)
	local-builder $w
	"" | save -f ($w.dir | path join builder_absent)
	let r = (in-world $w $release_nu --app $w.app --check --build)
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	let docker = (docker-calls $w)
	assert equal ($docker | where {|l| $l =~ "^buildx create --name pronto-node-build --driver docker-container --driver-opt image=moby/buildkit:v0.29.0@sha256:[0-9a-f]{64}$" } | length) 1 ($docker | str join "\n")
	assert equal (bakes $w) 1
	# a stale builder is removed before it is made again
	let rm = ($docker | enumerate | where {|e| $e.item == "buildx rm pronto-node-build" } | get index)
	let mk = ($docker | enumerate | where {|e| $e.item | str starts-with "buildx create --name pronto-node-build" } | get index)
	assert (($rm | is-not-empty) and $rm.0 < $mk.0) "the stale builder was removed first"
	# a concurrent release made it first: an existing instance is no failure
	let v = (sandbox)
	local-builder $v
	"" | save -f ($v.dir | path join builder_absent)
	"" | save -f ($v.dir | path join create_exists)
	let rv = (in-world $v $release_nu --app $v.app --check --build)
	assert equal $rv.exit_code 0 $"($rv.stdout)\n($rv.stderr)"
	rm -rf $w.dir $v.dir
}

def test_a_failed_crane_push_releases_the_lease_and_removes_the_scratch_folder [] {
	print "test a crane push that fails ends the release with the lease deleted and no scratch folder..."
	let w = (sandbox)
	local-builder $w
	"" | save -f ($w.dir | path join crane_push_fail)
	let r = (in-world $w $release_nu --app $w.app)
	assert ($r.exit_code != 0)
	assert (has $r.stderr "crane push of aprende-") $"($r.stdout)|($r.stderr)"
	assert (calls $w | any {|c| $c =~ "^delete lease registry-lease-" }) (calls $w | str join "\n")
	assert (not (writes $w | any {|c| $c | str contains "deployment" })) "no deployment was written"
	let work = (open --raw ($w.dir | path join bake_pwd) | str trim | path dirname)
	assert (not ($work | path exists)) "the scratch folder is gone"
	rm -rf $w.dir
}

def test_a_local_builder_for_another_platform_fails_before_the_tunnel [] {
	print "test a local builder that does not offer the environment's platform fails the release before the tunnel opens, and builds nothing..."
	let w = (sandbox)
	local-builder $w
	"" | save -f ($w.dir | path join platform_arm)
	let r = (in-world $w $release_nu --app $w.app)
	assert ($r.exit_code != 0)
	assert (has $r.stderr "builds for linux/arm64, not linux/amd64") $r.stderr
	assert (not ($w.dir | path join ssh.log | path exists)) "no tunnel was opened"
	assert equal (bakes $w) 0
	assert equal (writes $w) []
	rm -rf $w.dir
}

def test_a_failed_local_bake_opens_no_tunnel_and_leaves_no_scratch_folder [] {
	print "test a local bake that fails opens no tunnel, pushes nothing and removes its scratch folder..."
	let w = (sandbox)
	local-builder $w
	"" | save -f ($w.dir | path join bake_fail)
	let r = (in-world $w $release_nu --app $w.app)
	assert ($r.exit_code != 0)
	assert (has $r.stderr "docker buildx bake on the local builder failed") $r.stderr
	assert (has $r.stderr "failed to solve") $r.stderr
	assert (not ($w.dir | path join ssh.log | path exists)) "no tunnel was opened"
	assert (not ($w.dir | path join crane.log | path exists)) "nothing was pushed"
	assert equal (writes $w) []
	let work = (open --raw ($w.dir | path join bake_pwd) | str trim | path dirname)
	assert (not ($work | path exists)) "the scratch folder is gone"
	rm -rf $w.dir
}

def test_a_local_check_build_pushes_under_the_tag_check [] {
	print "test a --check --build with a local builder builds here and pushes under the tag check, writing nothing..."
	let w = (sandbox)
	local-builder $w
	let r = (in-world $w $release_nu --app $w.app --check --build)
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	assert (has (docker-calls $w | where {|l| $l | str starts-with "buildx bake" } | first) "--set crud.tags=127.0.0.1:5000/aprende-crud:check")
	assert ((open --raw ($w.dir | path join crane.log)) =~ 'push --insecure \S+ 127\.0\.0\.1:\d+/aprende-crud:check')
	assert equal (writes $w) []
	rm -rf $w.dir
}

def test_a_failed_bake_leaves_no_builder_and_no_scratch_folder [] {
	print "test a bake that fails removes its builder and its scratch folder and writes nothing to the cluster..."
	let w = (sandbox)
	"" | save -f ($w.dir | path join bake_fail)
	let r = (in-world $w $release_nu --app $w.app)
	assert ($r.exit_code != 0)
	assert (has $r.stderr "failed to solve") $r.stderr
	assert equal (writes $w) []
	let docker = (docker-calls $w)
	assert equal ($docker | where {|l| $l | str starts-with "buildx rm node-" } | length) 2 "both builders removed"
	let work = (open --raw ($w.dir | path join bake_pwd) | str trim | path dirname)
	assert (not ($work | path exists)) "the scratch folder is gone"
	assert (not ((open --raw ($w.dir | path join docker_config) | str trim) | path exists)) "the docker config is gone"
	rm -rf $w.dir
}

def bakes [w: record]: nothing -> int {
	docker-calls $w | where {|l| $l | str starts-with "buildx bake" } | length
}

# The fake curl's log, one entry per call: the status format `-w "\n%{http_code}"` holds a newline, so a call spans two lines.
def curl-log [w: record, file: string]: nothing -> list<string> {
	open --raw ($w.dir | path join $file) | str replace -a "\n" " " | split row "-sS" | each {|e| $e | str trim } | where {|e| $e != "" }
}

def restarts [w: record]: nothing -> int {
	calls $w | where {|c| $c | str starts-with "rollout restart -n pronto-registry deploy/registry" } | length
}

def test_a_pushed_digest_the_registry_lost_restarts_it_and_pushes_again [] {
	print "test a digest the registry does not serve after the push restarts the registry, bakes once more, and the release goes on; each manifest is asked as a pull asks..."
	let w = (sandbox)
	"" | save -f ($w.dir | path join manifest_404_once)
	let r = (in-world $w $release_nu --app $w.app)
	assert (released $r) $"($r.stdout)\n($r.stderr)"
	assert (has $r.stderr "a stale blob cache") $r.stderr
	assert equal (bakes $w) 2 "baked again"
	assert equal (restarts $w) 1 "restarted once"
	assert (has $r.stdout "[SUCCESS] Released aprende")
	# the manifest's URL and Accept header, and the time it is given
	let fwd = (forwarded $w)
	let asked = (curl-log $w manifest_curl.log)
	assert ($asked | all {|l| $l =~ $"http://127.0.0.1:($fwd.registry)/v2/aprende-[a-z]+/manifests/sha256:[0-9a-f]{64}$" }) ($asked | str join "\n")
	let accept = "-H Accept: application/vnd.oci.image.index.v1+json,application/vnd.oci.image.manifest.v1+json,application/vnd.docker.distribution.manifest.v2+json,application/vnd.docker.distribution.manifest.list.v2+json"
	assert ($asked | all {|l| (has $l $accept) and (has $l "--max-time 15") }) ($asked | str join "\n")
	rm -rf $w.dir
}

def test_a_digest_still_lost_after_the_restart_fails_before_the_rollout [] {
	print "test a digest still missing after the restart and the second bake fails the release before anything is applied, and the lease goes..."
	let w = (sandbox)
	"" | save -f ($w.dir | path join manifest_404)
	let r = (in-world $w $release_nu --app $w.app)
	assert ($r.exit_code != 0)
	assert (has $r.stderr "registry lost ") $r.stderr
	assert (has $r.stderr "still does not serve them after a restart and a second push") $r.stderr
	assert equal (bakes $w) 2
	assert equal (restarts $w) 1
	assert equal (writes $w) ["rollout restart -n pronto-registry deploy/registry --request-timeout=30s"] "only the registry was touched, nothing applied"
	assert (calls $w | any {|c| $c | str starts-with "delete lease registry-lease-aprende-" }) "the lease was deleted"
	rm -rf $w.dir
}

def test_a_layer_the_registry_lost_under_a_manifest_that_answers_is_found [] {
	print "test a layer that answers 206 with no body (curl 18) under a manifest that answers 200 restarts the registry and bakes again, and a blob is asked its first byte..."
	let w = (sandbox)
	"" | save -f ($w.dir | path join blob_404_once)
	let r = (in-world $w $release_nu --app $w.app)
	assert (released $r) $"($r.stdout)\n($r.stderr)"
	assert (has $r.stderr "a stale blob cache") $r.stderr
	assert (has $r.stderr $"@sha256:('d' | fill -c 'd' -w 64)") "the layer is named"
	assert equal (bakes $w) 2
	assert equal (restarts $w) 1
	let blobs = (curl-log $w blob_curl.log)
	assert ($blobs | all {|l| (has $l "-r 0-0") and (has $l "--max-time 15") and ($l =~ '/v2/aprende-[a-z]+/blobs/sha256:[0-9a-f]{64}$') }) ($blobs | str join "\n")
	rm -rf $w.dir
}

def test_a_blob_still_cut_off_after_the_restart_fails_the_release [] {
	print "test a blob that is still cut off after the restart and the second bake fails the release naming it, with one restart..."
	let w = (sandbox)
	"" | save -f ($w.dir | path join blob_cutoff)
	let r = (in-world $w $release_nu --app $w.app)
	assert ($r.exit_code != 0)
	assert (has $r.stderr "still does not serve them after a restart and a second push") $r.stderr
	assert (has $r.stderr $"@sha256:('d' | fill -c 'd' -w 64)") $r.stderr
	assert equal (bakes $w) 2
	assert equal (restarts $w) 1
	rm -rf $w.dir
}

def test_a_blob_that_answers_200_or_416_for_an_empty_one_is_served [] {
	print "test a blob that answers 200 (a registry that ignores the range) is served, and 416 is the answer of an empty blob only..."
	let w = (sandbox)
	"" | save -f ($w.dir | path join blob_200)
	let r = (in-world $w $release_nu --app $w.app)
	assert (released $r) $"($r.stdout)\n($r.stderr)"
	assert equal (restarts $w) 0
	assert equal (bakes $w) 1
	rm -rf $w.dir
	# an empty layer (size 0 in the manifest) answers 416
	let z = (sandbox)
	"" | save -f ($z.dir | path join zero_layer)
	"" | save -f ($z.dir | path join blob_416)
	let r2 = (in-world $z $release_nu --app $z.app)
	assert (released $r2) $"($r2.stdout)\n($r2.stderr)"
	assert equal (restarts $z) 0
	rm -rf $z.dir
}

def test_an_open_upload_or_a_held_lock_blocks_the_registry_restart [] {
	print "test a restart is refused while an upload is open (a push with no lease) or another collector holds the lock..."
	let w = (sandbox)
	"/var/lib/registry/docker/registry/v2/repositories/x/_uploads/u" | save -f ($w.state | path join uploads)
	"" | save -f ($w.dir | path join manifest_404_once)
	let r = (in-world $w $release_nu --app $w.app)
	assert ($r.exit_code != 0)
	assert (has $r.stderr "an upload is open (a push outside the leases), and a restart would cut it") $r.stderr
	assert equal (restarts $w) 0
	assert equal (bakes $w) 1
	rm -rf $w.dir
	# another collector holds the lock: the restart waits for nobody and is refused
	let l = (sandbox)
	seed-lease $l registry-gc-lock collector-other 5
	let build = "{registry: {host: '127.0.0.1:5000', namespace: 'pronto-registry', deployment: 'registry'}}"
	let c = (in-world $l -c $"use ($engine_dir | path join registry.nu); registry restart-alone ($build) ''")
	assert equal $c.exit_code 0 $"($c.stdout)($c.stderr)"
	assert (has $c.stdout "another release is collecting") $c.stdout
	assert equal (restarts $l) 0
	assert (($l.state | path join lease registry-gc-lock) | path exists) "the other collector's lock is left alone"
	rm -rf $l.dir
}

def test_an_answer_that_is_not_a_404_fails_the_release_with_no_restart [] {
	print "test a 500, a cut-off manifest, a 500 or a timeout on a blob, and a 416 for a blob that is not empty fail the release at once: nothing is restarted, nothing baked again..."
	for marker in [manifest_500 manifest_cutoff blob_500 blob_timeout blob_416] {
		let w = (sandbox)
		"" | save -f ($w.dir | path join $marker)
		let r = (in-world $w $release_nu --app $w.app)
		assert ($r.exit_code != 0) $marker
		let said = match $marker { "manifest_cutoff" => "(curl exit 18)", "blob_timeout" => "(curl exit 28)", "blob_416" => "answered 416 for", _ => "answered 500 for" }
		assert (has $r.stderr $said) $"($marker): ($r.stderr)"
		assert equal (bakes $w) 1 $marker
		assert equal (restarts $w) 0 $marker
		assert (calls $w | any {|c| $c | str starts-with "delete lease registry-lease-aprende-" }) $"($marker): the lease was deleted"
		rm -rf $w.dir
	}
}

def test_another_releases_lease_blocks_the_registry_restart [] {
	print "test a restart is not made while another release holds a lease: the release fails naming it, and bakes once..."
	let w = (sandbox)
	seed-lease $w registry-lease-studio-other other-release 5 --labelled
	"" | save -f ($w.dir | path join manifest_404_once)
	let r = (in-world $w $release_nu --app $w.app)
	assert ($r.exit_code != 0)
	assert (has $r.stderr "other releases are in flight (registry-lease-studio-other)") $r.stderr
	assert equal (restarts $w) 0 "no restart under another's push"
	assert equal (bakes $w) 1
	assert (not (($w.state | path join lease registry-gc-lock) | path exists)) "the lock is released"
	assert (($w.state | path join lease registry-lease-studio-other) | path exists) "the other's lease is untouched"
	rm -rf $w.dir
}

def test_only_the_image_that_is_missing_is_named [] {
	print "test one missing image among several is the only one named, and a cache that is off is not restarted for..."
	let w = (sandbox)
	"aprende-crud" | save -f ($w.dir | path join manifest_404_for)
	let r = (in-world $w $release_nu --app $w.app)
	assert ($r.exit_code != 0)
	assert (has $r.stderr "aprende-crud@sha256:") $r.stderr
	assert (not (has $r.stderr "aprende-auth@")) $r.stderr
	assert (not (has $r.stderr "aprende-caddy@")) $r.stderr
	assert equal (restarts $w) 1
	rm -rf $w.dir
	# the cache disabled: a restart would change nothing, so there is none
	let off = (sandbox)
	'[{"name":"REGISTRY_STORAGE_CACHE_BLOBDESCRIPTOR","value":"disabled"}]' | save -f ($off.state | path join registry_env)
	"" | save -f ($off.dir | path join manifest_404)
	let r2 = (in-world $off $release_nu --app $off.app)
	assert ($r2.exit_code != 0)
	assert (has $r2.stderr "its blob descriptor cache is disabled, so a restart would not bring the images back") $r2.stderr
	assert equal (restarts $off) 0
	assert equal (bakes $off) 1
	rm -rf $off.dir
}

def test_an_index_is_followed_to_its_children_and_their_blobs [] {
	print "test an image index is followed to its child manifests, whose config and layers are each asked..."
	let w = (sandbox)
	"" | save -f ($w.dir | path join manifest_index)
	let idx = $"sha256:('1' | fill -c '1' -w 64)"
	let body = $"use ($engine_dir | path join registry.nu); registry lost-images '127.0.0.1:5000' [{repo: 'aprende-crud', digest: '($idx)'}] | to nuon"
	let r = (in-world $w -c $body)
	assert equal $r.exit_code 0 $"($r.stdout)($r.stderr)"
	assert equal ($r.stdout | str trim) "[]"
	let asked = (curl-log $w manifest_curl.log)
	assert equal ($asked | length) 2 "the index, then its child"
	assert (has $asked.1 $"manifests/sha256:('2' | fill -c '2' -w 64)") $asked.1
	let blobs = (curl-log $w blob_curl.log)
	assert equal ($blobs | length) 2 "the child's config and its layer"
	rm -rf $w.dir
}

def test_the_buildx_nearest_the_front_of_the_path_wins [] {
	print "test the pinned buildx (the first folder on the PATH) is taken over a Homebrew one named docker-buildx..."
	let brew = "/opt/homebrew/bin/docker-buildx"
	let pinned = "/m/installs/aqua-docker-buildx/0.33.0/docker-cli-plugin-docker-buildx"
	assert equal (push nearest-on-path [$brew $pinned] ["/m/installs/aqua-docker-buildx/0.33.0" "/opt/homebrew/bin"]) $pinned
	assert equal (push nearest-on-path [$brew $pinned] ["/opt/homebrew/bin" "/m/installs/aqua-docker-buildx/0.33.0"]) $brew
	assert equal (push nearest-on-path [$brew] ["/usr/bin"]) $brew "off the PATH still answers"
}

def test_a_broken_session_names_the_buildx_that_broke_it [] {
	print "test a bake whose session broke says why, and one that failed otherwise does not..."
	let w = (sandbox)
	"received prior goaway: code: PROTOCOL_ERROR\n" | save -f ($w.dir | path join bake_fail)
	let r = (in-world $w $release_nu --app $w.app)
	assert ($r.exit_code != 0)
	assert (has $r.stderr "header values and a buildx built with Go 1.27 caps them at 500") $r.stderr
	assert (has $r.stderr "docker-buildx") $r.stderr
	rm -rf $w.dir
	let w = (sandbox)
	"#7 0.4 getaddrinfo ENOTFOUND jsr.io\n#7 ERROR: process did not complete successfully: exit code: 255\n" | save -f ($w.dir | path join bake_fail)
	let r = (in-world $w $release_nu --app $w.app)
	assert (not (has $r.stderr "caps them at 500")) $r.stderr
	assert (has $r.stderr "the failed step, #7") $r.stderr
	assert (has $r.stderr "getaddrinfo ENOTFOUND jsr.io") $r.stderr
	rm -rf $w.dir
}

def test_preflight_refuses_a_builder_or_a_registry_that_is_not_there [] {
	print "test a builder or a registry that is down, silent, or builds for another platform refuses before anything is built..."
	let cases = [
		{file: "buildkit_down", dir: state, says: "the node's builder is not running: deployment buildkitd in pronto-buildkit has no available replica"}
		{file: "registry_down", dir: state, says: "the node's registry is not running: deployment registry in pronto-registry has no available replica"}
		{file: "registry_dead", dir: dir, says: "the node's registry does not answer through the tunnel on 127.0.0.1:3/v2/"}
		{file: "platform_arm", dir: dir, says: "the node's buildkitd builds for linux/arm64, not linux/amd64"}
	]
	for c in $cases {
		let w = (sandbox)
		"" | save -f ($w | get $c.dir | path join $c.file)
		let r = (in-world $w -c (script $w $"(inputs $w) preflight $app_info $node $fwd --check"))
		assert ($r.exit_code != 0) $c.file
		assert (has $r.stderr $c.says) $"($c.file): ($r.stderr)"
		assert equal (writes $w) []
		assert (not ((docker-calls $w) | any {|l| $l | str starts-with "buildx bake" })) "nothing was built"
		rm -rf $w.dir
	}
}

def test_the_registry_prune_reads_what_the_cluster_names [] {
	print "test the prune keeps the node registry's digests the cluster names, as the node names the registry..."
	let a = ("sha256:" + ("a" | fill -c "a" -w 64))
	let text = $"{\"image\":\"127.0.0.1:5000/aprende-crud:release@($a)\"}\n{\"image\":\"127.0.0.1:5000/aprende-crud:release@($a)\"}\n{\"image\":\"docker.io/library/nginx:1@($a)\"}\n{\"image\":\"127.0.0.1:5001/other:1@($a)\"}"
	assert equal (registry in-use $text "127.0.0.1:5000") [{repo: "aprende-crud", digest: $a}]
	assert equal (registry in-use $text "127.0.0.1:5001") [{repo: "other", digest: $a}]
	assert equal (registry keep-tag $a) "keep-aaaaaaaaaaaaaaaa"
}

def test_a_failed_read_stops_the_prune_before_it_deletes_anything [] {
	print "test a kubectl get that fails stops the prune before any delete or exec, and only a missing CRD is skipped..."
	let w = (sandbox)
	"" | save -f ($w.state | path join get_fail_pods)
	let body = $"use ($engine_dir | path join registry.nu); let build = {registry: {host: '127.0.0.1:5000', namespace: 'pronto-registry', deployment: 'registry'}}; registry prune '127.0.0.1:1' $build"
	let r = (in-world $w -c $body)
	assert ($r.exit_code != 0)
	assert (has $r.stderr "kubectl get pods -A failed, so the prune stops before it deletes anything") $r.stderr
	assert (not ((calls $w) | any {|c| $c | str starts-with "exec" })) "no exec"
	rm -f ($w.state | path join get_fail_pods)
	# a CRD that is not there is skipped: the prune goes on, and stops later, at the registry nothing listens to
	"" | save -f ($w.state | path join missing_clusters.postgresql.cnpg.io)
	let r2 = (in-world $w -c $body)
	assert ($r2.exit_code != 0)
	assert (not (has $r2.stderr "kubectl get")) $r2.stderr
	assert (not ((calls $w) | any {|c| $c | str starts-with "exec" })) "no exec before the registry answered"
	rm -rf $w.dir
}

# A registry that answers every HEAD with `status`, for as long as `body` runs: {port, pid} to it.
def with-registry [w: record, status: int, body: closure]: nothing -> any {
	let script = ($w.dir | path join registry.py)
	r#'
import http.server
class H(http.server.BaseHTTPRequestHandler):
    def do_HEAD(self):
        self.send_response(@STATUS@); self.end_headers()
    def log_message(self, *a): pass
s = http.server.HTTPServer(('127.0.0.1', 0), H)
open('@DIR@/port', 'w').write(str(s.server_address[1]))
s.serve_forever()
'# | str replace '@STATUS@' ($status | into string) | str replace '@DIR@' $w.dir | save -f $script
	^sh -c $"python3 ($script) & echo $! > ($w.dir)/pid"
	mut tries = 0
	while not ($w.dir | path join port | path exists) and $tries < 50 { sleep 100ms; $tries += 1 }
	let pid = (open --raw ($w.dir | path join pid) | str trim)
	try {
		let r = (do $body (open --raw ($w.dir | path join port) | str trim))
		^kill $pid
		$r
	} catch {|e|
		^kill $pid
		error make {msg: $e.msg}
	}
}

def test_a_live_image_that_cannot_be_checked_stops_the_prune [] {
	print "test a registry that answers 503 for an image the cluster names stops the prune before any delete or collection..."
	let w = (sandbox)
	let digest = ("sha256:" + (0..63 | each {"a"} | str join))
	$"127.0.0.1:5000/aprende-crud:release@($digest)" | save -f ($w.state | path join inuse)
	let r = (with-registry $w 503 {|port|
		let body = $"use ($engine_dir | path join registry.nu); let build = {registry: {host: '127.0.0.1:5000', namespace: 'pronto-registry', deployment: 'registry'}}; registry prune '127.0.0.1:($port)' $build"
		in-world $w -c $body
	})
	assert ($r.exit_code != 0)
	assert (has $r.stderr "the registry answered 503 for the live image aprende-crud") $r.stderr
	assert (not ((calls $w) | any {|c| $c | str starts-with "exec" })) "no collection"
	assert (not (($w.state | path join lease registry-gc-lock) | path exists)) "and the lock it took is released"
	# a 404: the registry does not hold it, nothing to protect: the prune goes on to the collection
	let r404 = (with-registry $w 404 {|port|
		let body = $"use ($engine_dir | path join registry.nu); let build = {registry: {host: '127.0.0.1:5000', namespace: 'pronto-registry', deployment: 'registry'}}; registry prune '127.0.0.1:($port)' $build"
		in-world $w -c $body
	})
	assert (not (has $r404.stderr "the registry answered")) $r404.stderr
	rm -rf $w.dir
}

# A Lease as the API server holds it, seeded into the fake's state: renewed `ago` seconds ago by `holder`.
def seed-lease [w: record, name: string, holder: string, ago: int, --labelled, --duration: int = 3600] {
	mkdir ($w.state | path join lease)
	let at = ((date now) - ($ago * 1sec) | date to-timezone UTC | format date "%Y-%m-%dT%H:%M:%S.%6fZ")
	{
		apiVersion: "coordination.k8s.io/v1", kind: "Lease"
		metadata: ({name: $name, namespace: "pronto-registry", creationTimestamp: ((date now) - ($ago * 1sec) | date to-timezone UTC | format date "%Y-%m-%dT%H:%M:%SZ"), resourceVersion: "7", uid: "00000000-0000-0000-0000-000000000007"} | merge (if $labelled { {labels: {"pronto.dev/registry-lease": "true"}} } else { {} }))
		spec: {holderIdentity: $holder, leaseDurationSeconds: $duration, renewTime: $at}
	} | to json | save -f ($w.state | path join lease $name)
}

def test_the_collection_waits_for_releases_in_flight [] {
	print "test the collection is skipped while another release holds a lease or the collector's lock, runs with only its own, and a release waits out no lock..."
	let w = (sandbox)
	let build = "{registry: {host: '127.0.0.1:5000', namespace: 'pronto-registry', deployment: 'registry'}}"
	let use = $"use ($engine_dir | path join registry.nu); let build = ($build);"
	# a release's lease is a labelled Lease, taken in one call before the push
	let a = (in-world $w -c $"($use) registry lease-acquire $build aprende aprende")
	assert equal $a.exit_code 0 $a.stderr
	let a_name = ($a.stdout | str trim)
	assert ($a_name starts-with "registry-lease-aprende-") $a_name
	assert equal (calls $w | where {|c| $c | str starts-with "create" } | length) 1 "one call makes the lease, labelled"
	let b = (in-world $w -c $"($use) registry lease-acquire $build studio studio")
	let b_name = ($b.stdout | str trim)
	# a collection by the first: the second's lease is in flight (read from the Lease the server holds), nothing is collected
	let c = (in-world $w -c $"($use) registry collect $build '($a_name)'")
	assert equal $c.exit_code 0 $c.stderr
	assert (has $c.stdout "releases in flight") $c.stdout
	assert (not ((calls $w) | any {|x| $x | str contains "garbage-collect" })) "no collection under another release's lease"
	assert (not (($w.state | path join lease registry-gc-lock) | path exists)) "the lock is released"
	# the second ends: only the first's own lease is left, and the collection runs
	in-world $w -c $"($use) registry lease-release $build '($b_name)'" | ignore
	let d = (in-world $w -c $"($use) registry collect $build '($a_name)'")
	assert equal $d.exit_code 0 $"($d.stdout)($d.stderr)"
	assert ((calls $w) | any {|x| $x | str contains "garbage-collect" }) "collected with only its own lease"
	assert (($w.state | path join lease $a_name) | path exists) "its own lease is left to its release"
	# a fresh lock held by another collector: skipped and left alone; a lease waits (here, not at all) and refuses
	seed-lease $w registry-gc-lock collector-other 5
	rm -f ($w.state | path join calls.jsonl)
	let e = (in-world $w -c $"($use) registry collect $build ''")
	assert equal $e.exit_code 0 $e.stderr
	assert (has $e.stdout "another release is collecting") $e.stdout
	assert (not ((calls $w) | any {|x| $x | str contains "garbage-collect" })) "a held lock stops the collection"
	assert ((open --raw ($w.state | path join lease registry-gc-lock) | from json | get spec.holderIdentity) == "collector-other") "another's lock is not deleted"
	let f = (in-world $w -c $"($use) registry lease-acquire $build aprende aprende --wait 0")
	assert ($f.exit_code != 0) "a release does not push under a collection"
	assert (has $f.stderr "is being collected") $f.stderr
	assert equal (ls ($w.state | path join lease) | length) 2 "the lock and the first lease are left: the refused lease was taken back"
	rm -rf $w.dir
}

def test_a_stale_lock_is_taken_over_against_its_resource_version [] {
	print "test a stale collector lock is replaced against the resourceVersion read, a conflict leaves it, and a lease is renewed in place..."
	let w = (sandbox)
	let use = $"use ($engine_dir | path join registry.nu); let build = {registry: {host: '127.0.0.1:5000', namespace: 'pronto-registry', deployment: 'registry'}};"
	seed-lease $w registry-gc-lock collector-dead 7200
	let r = (in-world $w -c $"($use) registry collect $build ''")
	assert equal $r.exit_code 0 $"($r.stdout)($r.stderr)"
	let replace = (calls $w | where {|c| $c | str starts-with "replace -f -" })
	assert equal ($replace | length) 1 "the stale lock is replaced"
	assert ((calls $w) | any {|x| $x | str contains "garbage-collect" }) "and the collection runs"
	assert (not (($w.state | path join lease registry-gc-lock) | path exists)) "its own lock is released"
	# a conflict: someone else renewed it between the read and the replace
	seed-lease $w registry-gc-lock collector-dead 7200
	"" | save -f ($w.state | path join lease_conflict)
	rm -f ($w.state | path join calls.jsonl)
	let c = (in-world $w -c $"($use) registry collect $build ''")
	assert equal $c.exit_code 0 $c.stderr
	assert (has $c.stdout "another release is collecting") $c.stdout
	assert (not ((calls $w) | any {|x| $x | str contains "garbage-collect" })) "a lost takeover collects nothing"
	assert ((open --raw ($w.state | path join lease registry-gc-lock) | from json | get spec.holderIdentity) == "collector-dead") "and deletes nothing of another's"
	rm -f ($w.state | path join lease_conflict)
	# a lease renewed in place
	seed-lease $w registry-lease-aprende-x registry-lease-aprende-x 600 --labelled
	let before = (open --raw ($w.state | path join lease registry-lease-aprende-x) | from json | get spec.renewTime)
	let n = (in-world $w -c $"($use) registry lease-renew $build registry-lease-aprende-x")
	assert equal $n.exit_code 0 $n.stderr
	let after = (open --raw ($w.state | path join lease registry-lease-aprende-x) | from json | get spec.renewTime)
	assert ($after > $before) "the renewal moved its renewTime"
	rm -rf $w.dir
}

def test_a_dead_collectors_lock_frees_the_node_after_its_short_hold [] {
	print "test a collector lock taken and never released stops a release only for its short hold, not for an hour..."
	let w = (sandbox)
	let use = $"use ($engine_dir | path join registry.nu); let build = {registry: {host: '127.0.0.1:5000', namespace: 'pronto-registry', deployment: 'registry'}};"
	# killed mid-prune 5 min ago: still within its hold, the release waits for it and is refused
	seed-lease $w registry-gc-lock collector-killed 300 --duration 600
	let held = (in-world $w -c $"($use) registry lease-acquire $build aprende aprende --wait 0")
	assert ($held.exit_code != 0) "a lock within its hold stops the release"
	assert (has $held.stderr "is being collected") $held.stderr
	# killed 11 min ago (a lock of the short hold it states): the release gets its lease
	seed-lease $w registry-gc-lock collector-killed 660 --duration 600
	let free = (in-world $w -c $"($use) registry lease-acquire $build aprende aprende --wait 0")
	assert equal $free.exit_code 0 $"($free.stdout)($free.stderr)"
	assert ($free.stdout | str trim | str starts-with "registry-lease-aprende-") $free.stdout
	# and the next collector takes the dead one's lock over
	in-world $w -c $"($use) registry lease-release $build '($free.stdout | str trim)'" | ignore
	seed-lease $w registry-gc-lock collector-killed 660 --duration 600
	let c = (in-world $w -c $"($use) registry collect $build ''")
	assert equal $c.exit_code 0 $"($c.stdout)($c.stderr)"
	assert ((calls $w) | any {|x| $x | str contains "garbage-collect" }) "the dead collector's lock is taken over and the collection runs"
	# an older collector's lock states an hour and is never renewed: 11 min in it is alive, for admission and for takeover
	rm -rf $w.dir
	let o = (sandbox)
	seed-lease $o registry-gc-lock collector-old 660 --duration 3600
	let held_old = (in-world $o -c $"($use) registry lease-acquire $build aprende aprende --wait 0")
	assert ($held_old.exit_code != 0) "an old collector's lock holds the release for the hour it states"
	assert (has $held_old.stderr "is being collected") $held_old.stderr
	let kept = (in-world $o -c $"($use) registry collect $build ''")
	assert equal $kept.exit_code 0 $kept.stderr
	assert (has $kept.stdout "another release is collecting") $kept.stdout
	assert (not ((calls $o) | any {|x| $x | str contains "garbage-collect" })) "and is not taken over"
	assert equal (open --raw ($o.state | path join lease registry-gc-lock) | from json | get spec.holderIdentity) "collector-old" "it is left to its holder"
	# past its hour it is dead: the release gets its lease, and a collector takes the lock over
	seed-lease $o registry-gc-lock collector-old 3700 --duration 3600
	let past = (in-world $o -c $"($use) registry lease-acquire $build aprende aprende --wait 0")
	assert equal $past.exit_code 0 $"($past.stdout)($past.stderr)"
	in-world $o -c $"($use) registry lease-release $build '($past.stdout | str trim)'" | ignore
	seed-lease $o registry-gc-lock collector-old 3700 --duration 3600
	rm -f ($o.state | path join calls.jsonl)
	let taken = (in-world $o -c $"($use) registry collect $build ''")
	assert equal $taken.exit_code 0 $"($taken.stdout)($taken.stderr)"
	assert ((calls $o) | any {|x| $x | str contains "garbage-collect" }) "a lock past its stated hour is taken over and the collection runs"
	rm -rf $o.dir
	rm -rf $w.dir
}

def test_a_renewing_collector_is_not_taken_over [] {
	print "test a collector renews its lock between the phases of its work, so a live one is never taken for dead, and one taken over stops before it collects..."
	let w = (sandbox)
	let use = $"use ($engine_dir | path join registry.nu); let build = {registry: {host: '127.0.0.1:5000', namespace: 'pronto-registry', deployment: 'registry'}};"
	# a full collection renews the lock before the garbage collection and before the restart
	let r = (in-world $w -c $"($use) registry collect $build ''")
	assert equal $r.exit_code 0 $"($r.stdout)($r.stderr)"
	let renewals = (calls $w | where {|c| $c | str starts-with "patch lease registry-gc-lock" })
	assert equal ($renewals | length) 2 $"renewed before the collection and before the restart: ($renewals)"
	# a live collector 9 min into a prune renews: its lock is fresh again, so a release waits and a second collector stays out
	seed-lease $w registry-gc-lock collector-live 540 --duration 600
	let n = (in-world $w -c $"($use) registry lock-renew $build collector-live")
	assert equal $n.exit_code 0 $"($n.stdout)($n.stderr)"
	assert ((lease-age-of $w registry-gc-lock) < 10) "the renewal moved its renewTime"
	assert equal (open --raw ($w.state | path join lease registry-gc-lock) | from json | get spec.leaseDurationSeconds) 600 "and writes the lock's short hold"
	let lease = (in-world $w -c $"($use) registry lease-acquire $build aprende aprende --wait 0")
	assert ($lease.exit_code != 0) "a release does not push under a live collection"
	rm -f ($w.state | path join calls.jsonl)
	let other = (in-world $w -c $"($use) registry collect $build ''")
	assert equal $other.exit_code 0 $other.stderr
	assert (has $other.stdout "another release is collecting") $other.stdout
	assert (not ((calls $w) | any {|x| $x | str contains "garbage-collect" })) "a renewed lock is not taken over"
	assert equal (open --raw ($w.state | path join lease registry-gc-lock) | from json | get spec.holderIdentity) "collector-live" "and is left to its holder"
	# a renewal by a collector whose lock was taken over refuses: the collection stops before it deletes anything
	let stolen = (in-world $w -c $"($use) registry lock-renew $build collector-gone")
	assert ($stolen.exit_code != 0) "a lost lock is not renewed"
	assert (has $stolen.stderr "no longer holds the registry's collection lock") $stolen.stderr
	# a renewal after the lock's own hold ran out is a lost lock, though holder and resourceVersion still match: nothing is renewed
	seed-lease $w registry-gc-lock collector-slow 700 --duration 600
	let late = (in-world $w -c $"($use) registry lock-renew $build collector-slow --strict")
	assert ($late.exit_code != 0) "an expired lock is not renewed"
	assert (has $late.stderr "ran out, or is within 30 s of it") $late.stderr
	assert ((lease-age-of $w registry-gc-lock) >= 700) "and its renewTime did not move"
	# the same on the non-strict path (between the phases of a prune): an error too, never a warning
	let late2 = (in-world $w -c $"($use) registry lock-renew $build collector-slow")
	assert ($late2.exit_code != 0) "an expired lock is not renewed by the non-strict renewal either"
	assert (has $late2.stderr "no longer holds the registry's collection lock") $late2.stderr
	# 30 s before the end of the hold is too late, 40 s before it is not
	seed-lease $w registry-gc-lock collector-slow 580 --duration 600
	let edge = (in-world $w -c $"($use) registry lock-renew $build collector-slow --strict")
	assert ($edge.exit_code != 0) "a renewal within 30 s of the end of the hold is refused"
	seed-lease $w registry-gc-lock collector-slow 560 --duration 600
	let inside = (in-world $w -c $"($use) registry lock-renew $build collector-slow --strict")
	assert equal $inside.exit_code 0 $"($inside.stdout)($inside.stderr)"
	rm -rf $w.dir
	let t = (sandbox)
	"" | save -f ($t.state | path join lock_stolen_at_du)
	let s = (in-world $t -c $"($use) registry collect $build ''")
	assert ($s.exit_code != 0) "a collection whose lock was taken over fails"
	assert (has $s.stderr "no longer holds the registry's collection lock") $s.stderr
	assert (not ((calls $t) | any {|x| $x | str contains "garbage-collect" })) "and collects nothing"
	assert equal (open --raw ($t.state | path join lease registry-gc-lock) | from json | get spec.holderIdentity) "collector-thief" "the new holder's lock is left alone"
	rm -rf $t.dir
	# a renewal that fails right before the garbage collection stops it: the lock is not known fresh, and a release could be pushing
	let f = (sandbox)
	"" | save -f ($f.state | path join lease_patch_fail)
	let p = (in-world $f -c $"($use) registry collect $build ''")
	assert ($p.exit_code != 0) "a collection whose lock could not be renewed fails"
	assert (has $p.stderr "was not renewed, so the collection stops") $p.stderr
	assert (not ((calls $f) | any {|x| $x | str contains "garbage-collect" })) "and collects nothing"
	assert (not (($f.state | path join lease registry-gc-lock) | path exists)) "its lock is released"
	rm -rf $f.dir
}

def test_a_collector_that_lost_its_lock_neither_restarts_nor_goes_on_collecting [] {
	print "test a lock lost after the collection skips the restart and leaves it owed, and a renewer that loses the lock or fails three times kills its own collection..."
	let use = $"use ($engine_dir | path join registry.nu); let build = {registry: {host: '127.0.0.1:5000', namespace: 'pronto-registry', deployment: 'registry'}};"
	# the lock is taken over as the garbage collection runs: the strict renewal before the restart refuses, and nothing is restarted
	let w = (sandbox)
	"" | save -f ($w.state | path join lock_stolen_at_gc)
	let r = (in-world $w -c $"($use) registry collect $build ''")
	assert ($r.exit_code != 0) "a collection that lost its lock fails"
	assert (has $r.stderr "collected but not restarted") $r.stderr
	assert (has $r.stderr "restart is owed") $r.stderr
	assert (not ((calls $w) | any {|c| $c | str starts-with "rollout restart" })) "and does not restart the registry"
	assert equal (open --raw ($w.state | path join lease registry-gc-lock) | from json | get spec.holderIdentity) "collector-thief" "the new holder's lock is left alone"
	assert (($w.state | path join registry_pending) | path exists) "the restart is recorded as owed on the registry's Deployment"
	# the next collection makes the owed restart first, under its own lock, then collects and restarts again
	rm -f ($w.state | path join lock_stolen_at_gc) ($w.state | path join lease registry-gc-lock) ($w.state | path join calls.jsonl)
	let next = (in-world $w -c $"($use) registry collect $build ''")
	assert equal $next.exit_code 0 $"($next.stdout)($next.stderr)"
	let order = (calls $w | enumerate | where {|c| ($c.item | str starts-with "rollout restart") or ($c.item | str contains "garbage-collect") } | get item)
	assert equal ($order | length) 3 $"a restart, the collection, a restart: ($order)"
	assert (($order | first) | str starts-with "rollout restart") "the owed restart comes first"
	assert (not (($w.state | path join registry_pending) | path exists)) "and nothing is owed after it"
	rm -rf $w.dir
	# restart-alone makes an owed restart too, and clears it
	let a = (sandbox)
	"2026-12-04T00:00:00Z" | save -f ($a.state | path join registry_pending)
	let alone = (in-world $a -c $"($use) registry restart-alone $build ''")
	assert equal $alone.exit_code 0 $"($alone.stdout)($alone.stderr)"
	assert (not (($a.state | path join registry_pending) | path exists)) "a restart clears what was owed"
	rm -rf $a.dir
	# the lock is taken over mid-collection: the renewer kills this collector's collection (not another's), the call fails, no restart
	let l = (sandbox)
	"" | save -f ($l.state | path join lock_stolen_at_gc)
	"" | save -f ($l.state | path join gc_other)
	"20" | save -f ($l.state | path join gc_sleep)
	let lost = (with-env {PRONTO_TEST_REGISTRY_RENEW_SECONDS: "1"} { in-world $l -c $"($use) registry collect $build ''" })
	assert ($lost.exit_code != 0) "a collection that lost its lock mid-way fails"
	assert (has $lost.stderr "garbage collection was stopped") $lost.stderr
	let killed = (open --raw ($l.state | path join killed) | lines)
	assert equal $killed ["4242"] "only this collector's process was killed, not the other collector's"
	assert (not ((calls $l) | any {|c| $c | str starts-with "rollout restart" })) "and nothing was restarted"
	assert (($l.state | path join registry_pending) | path exists) "the restart stays owed"
	rm -rf $l.dir
	# renewals that keep failing: three in a row stop it too
	let f = (sandbox)
	"20" | save -f ($f.state | path join gc_sleep)
	"2" | save -f ($f.state | path join lease_patch_fail_from)
	let failed = (with-env {PRONTO_TEST_REGISTRY_RENEW_SECONDS: "1"} { in-world $f -c $"($use) registry collect $build ''" })
	assert ($failed.exit_code != 0) "a collection whose renewals fail fails"
	assert (has $failed.stderr "garbage collection was stopped") $failed.stderr
	assert equal (open --raw ($f.state | path join killed) | lines) ["4242"] "its process was killed"
	assert (not ((calls $f) | any {|c| $c | str starts-with "rollout restart" })) "and nothing was restarted"
	rm -rf $f.dir
	# a kill that finds nothing (the process is not there) does not stop the renewing: the collection goes on and ends on its own
	let u = (sandbox)
	"" | save -f ($u.state | path join lock_stolen_at_gc)
	"" | save -f ($u.state | path join gc_unkillable)
	"4" | save -f ($u.state | path join gc_sleep)
	let kept = (with-env {PRONTO_TEST_REGISTRY_RENEW_SECONDS: "1"} { in-world $u -c $"($use) registry collect $build ''" })
	assert ($kept.exit_code != 0) "the lost lock still fails the collection, before its restart"
	assert (has $kept.stderr "could not be stopped, renewing goes on") $kept.stderr
	assert (has $kept.stderr "collected but not restarted") $kept.stderr
	assert (not (($u.state | path join killed) | path exists)) "nothing was killed"
	rm -rf $u.dir
	# a lock that expires between the take and the strict renewal before the collection: nothing is collected
	let e = (sandbox)
	"" | save -f ($e.state | path join lock_aged_at_du)
	let aged = (in-world $e -c $"($use) registry collect $build ''")
	assert ($aged.exit_code != 0) "a collection whose lock ran out meanwhile fails"
	assert (has $aged.stderr "no longer holds the registry's collection lock") $aged.stderr
	assert (not ((calls $e) | any {|c| $c | str contains "garbage-collect" })) "and collects nothing"
	rm -rf $e.dir
	# the renewer's period is a whole number of seconds
	let v = (sandbox)
	let bad = (with-env {PRONTO_TEST_REGISTRY_RENEW_SECONDS: "soon"} { in-world $v -c $"($use) registry collect $build ''" })
	assert ($bad.exit_code != 0) "a period that is no number is refused"
	assert (has $bad.stderr "a whole number of seconds") $bad.stderr
	assert (not ((calls $v) | any {|c| $c | str contains "garbage-collect" })) "before anything is collected"
	rm -rf $v.dir
}

def test_a_collection_that_may_still_run_keeps_its_lock [] {
	print "test an exec that failed without the script's word keeps the lock whatever a count finds, and a script that ended is killed and confirmed gone before the lock is released..."
	let use = $"use ($engine_dir | path join registry.nu); let build = {registry: {host: '127.0.0.1:5000', namespace: 'pronto-registry', deployment: 'registry'}};"
	# the stream dropped before any word of the script: its command may still be delivered, so the lock stays even when no process is found
	let w = (sandbox)
	"" | save -f ($w.state | path join gc_fail)
	let r = (in-world $w -c $"($use) registry collect $build ''")
	assert ($r.exit_code != 0) "a dropped stream fails the collection"
	assert (has $r.stderr "[lock kept]") $r.stderr
	assert (has $r.stderr "may still be delivered") $r.stderr
	assert (($w.state | path join lease registry-gc-lock) | path exists) "the lock is not released, though no process was there to count"
	assert (open --raw ($w.state | path join lease registry-gc-lock) | from json | get spec.holderIdentity | str starts-with "collector-") "and is still the collector's"
	assert (not ((calls $w) | any {|c| $c | str starts-with "rollout restart" })) "and nothing was restarted"
	assert ((calls $w) | any {|c| $c | str starts-with "exec -n pronto-registry pod/registry-x -- env PRONTO_GC_HOLDER=" }) "the collection runs in the pod resolved once, by name"
	assert (not ((calls $w) | any {|c| $c | str contains "pod/node-host" })) "the registry is on the host network: the node's hostname is no pod, the pod comes from the API"
	assert (($w.state | path join registry_pending) | path exists) "and the restart stays owed"
	rm -rf $w.dir
	# the script ended and said so, its process is gone: the failure is told and the lock released
	let e = (sandbox)
	"" | save -f ($e.state | path join gc_exit)
	let ended = (in-world $e -c $"($use) registry collect $build ''")
	assert ($ended.exit_code != 0) "a collection that ended non-zero fails"
	assert (has $ended.stderr "garbage collection failed") $ended.stderr
	assert (not (has $ended.stderr "[lock kept]")) $ended.stderr
	assert (not (($e.state | path join lease registry-gc-lock) | path exists)) "and, its end confirmed, the lock is released"
	rm -rf $e.dir
	# the script said it ended but a process is still there after the kill: nothing confirms it, so its lock stays to expire
	let z = (sandbox)
	"" | save -f ($z.state | path join gc_exit)
	"" | save -f ($z.state | path join gc_zombie)
	let k = (in-world $z -c $"($use) registry collect $build ''")
	assert ($k.exit_code != 0) "an unconfirmed stop fails the collection"
	assert (has $k.stderr "[lock kept]") $k.stderr
	assert equal (open --raw ($z.state | path join killed) | lines) ["4242" "4242"] "its collection (the child, not the watchdog's shell) was asked to stop, then killed outright"
	assert (($z.state | path join lease registry-gc-lock) | path exists) "the lock is not released"
	rm -rf $z.dir
	# the pod is gone (NotFound) when the kill and the count look: nothing of the collection is left, so the lock is released
	let g = (sandbox)
	"" | save -f ($g.state | path join gc_exit)
	"" | save -f ($g.state | path join gc_zombie)
	"" | save -f ($g.state | path join pod_gone)
	let gone = (in-world $g -c $"($use) registry collect $build ''")
	assert ($gone.exit_code != 0) "the failure is told"
	assert (not (has $gone.stderr "[lock kept]")) $gone.stderr
	assert (not (($g.state | path join lease registry-gc-lock) | path exists)) "and a pod that is not there releases the lock"
	rm -rf $g.dir
}

def test_the_registry_pod_comes_from_the_api_and_is_exactly_one [] {
	print "test the registry's pod is found by its Deployment's selector (its hostname is the node's), and two running pods start no collection..."
	let use = $"use ($engine_dir | path join registry.nu); let build = {registry: {host: '127.0.0.1:5000', namespace: 'pronto-registry', deployment: 'registry'}};"
	let w = (sandbox)
	"" | save -f ($w.state | path join two_pods)
	let r = (in-world $w -c $"($use) registry collect $build ''")
	assert ($r.exit_code != 0) "two pods: the collection does not start"
	assert (has $r.stderr "2 running pods") $r.stderr
	assert (not ((calls $w) | any {|c| $c | str contains "garbage-collect" })) "and nothing was collected"
	rm -rf $w.dir
}

def test_the_in_pod_watchdog_stops_a_collection_whose_lock_is_not_renewed [] {
	print "test the collection's script reads the renewer's stamp without rewriting it, refuses a stale or missing one, marks only its child, always has the last word, and kills the collection once its stamp is older than the deadline..."
	let d = (mktemp -d -t gc-watchdog.XXXXXX | str trim)
	let stamp = ($d | path join stamp)
	let epoch = {|| date now | format date "%s" | into int }
	let write_stamp = {|at: int|
		rm -f $stamp
		let st = (^$nu.current-exe --no-config-file -c $"use ($engine_dir | path join registry.nu); registry stamp-command '($stamp)' ($at)" | complete)
		^sh -c $st.stdout
	}
	let made = (^$nu.current-exe --no-config-file -c $"use ($engine_dir | path join registry.nu); registry gc-script '($stamp)' 16" | complete)
	assert equal $made.exit_code 0 $made.stderr
	let script = ($d | path join script.sh)
	$made.stdout | save -f $script
	mkdir ($d | path join bin)
	let registry_stub = ($d | path join bin registry)
	# a registry that "collects" for FAKE_GC_SECONDS: it records its pid (exec: the pid is the collection's own), the stamp it found, and its child mark
	"#!/bin/sh\necho $$ > \"$FAKE_PID\"\n[ -n \"$FAKE_SEEN\" ] && cat \"$FAKE_STAMP\" > \"$FAKE_SEEN\"\necho \"${PRONTO_GC_CHILD:-}\" > \"${FAKE_ENV:-/dev/null}\"\nexec sleep \"$FAKE_GC_SECONDS\"\n" | save -f $registry_stub
	^chmod +x $registry_stub
	let path = $"($d | path join bin):($env.PATH | str join ':')"
	let env_base = {PATH: $path, FAKE_PID: ($d | path join pid), FAKE_STAMP: $stamp, PRONTO_GC_HOLDER: "collector-test"}
	let gone = {|| (^sh -c $"kill -0 (open --raw ($d | path join pid) | str trim) 2>/dev/null" | complete).exit_code != 0 }
	# nothing renews it: stopped within a few seconds of the deadline, exit 143, the process gone, and the script's last word said so
	# (a stamp aged 8 s of the 16 s deadline: it starts, and is stopped after about 8 s; a loaded machine's delay of up to 8 s still starts it)
	do $write_stamp ((do $epoch) - 8)
	let began = (date now)
	let stopped = (with-env ($env_base | merge {FAKE_GC_SECONDS: "60"}) { ^sh $script | complete })
	assert equal $stopped.exit_code 143 $"($stopped.stdout)($stopped.stderr)"
	assert (has $stopped.stderr "garbage collection stopped by its watchdog") $stopped.stderr
	assert (has $stopped.stdout "pronto-gc-done rc=143") $stopped.stdout
	let word = {|out: string| with-env {OUT: $out} { ^$nu.current-exe --no-config-file -c $"use ($engine_dir | path join registry.nu); registry gc-done-rc $env.OUT | to json" | complete } | get stdout | str trim }
	assert equal (do $word $stopped.stdout) "143" "the collector reads the script's own last word: stopped by the watchdog"
	assert (((date now) - $began) < 20sec) "and well before the collection would have ended"
	assert (do $gone) "the collection's process is gone"
	# a collection that ignores SIGTERM is killed outright after the grace
	"#!/bin/sh\ntrap '' TERM\necho $$ > \"$FAKE_PID\"\nwhile true; do sleep 1; done\n" | save -f $registry_stub
	do $write_stamp ((do $epoch) - 8)
	let stubborn = (with-env $env_base { ^sh $script | complete })
	assert equal $stubborn.exit_code 143 $"($stubborn.stdout)($stubborn.stderr)"
	assert (do $gone) "a collection that ignores SIGTERM is gone"
	"#!/bin/sh\necho $$ > \"$FAKE_PID\"\n[ -n \"$FAKE_SEEN\" ] && cat \"$FAKE_STAMP\" > \"$FAKE_SEEN\"\necho \"${PRONTO_GC_CHILD:-}\" > \"${FAKE_ENV:-/dev/null}\"\nexec sleep \"$FAKE_GC_SECONDS\"\n" | save -f $registry_stub
	# a stamp past the deadline (a start delivered late) does not start the collection, and says it did not
	do $write_stamp ((do $epoch) - 20)
	rm -f ($d | path join pid)
	let refused = (with-env ($env_base | merge {FAKE_GC_SECONDS: "60"}) { ^sh $script | complete })
	assert equal $refused.exit_code 2 $"($refused.stdout)($refused.stderr)"
	assert (has $refused.stderr "garbage collection not started") $refused.stderr
	assert (has $refused.stdout "pronto-gc-done rc=2") $refused.stdout
	assert equal (do $word $refused.stdout) "2" "and not started"
	assert (not (($d | path join pid) | path exists)) "and the collection never ran"
	# no stamp at all is the same
	rm -f $stamp
	let unstamped = (with-env ($env_base | merge {FAKE_GC_SECONDS: "60"}) { ^sh $script | complete })
	assert equal $unstamped.exit_code 2 $"($unstamped.stdout)($unstamped.stderr)"
	assert (not (($d | path join pid) | path exists)) "a missing stamp does not start it either"
	# the script reads the stamp it is given and never rewrites it: a newer renewal's stamp is not replaced by an older one
	let older = ((do $epoch) - 2)
	do $write_stamp $older
	let read = (with-env ($env_base | merge {FAKE_GC_SECONDS: "1", FAKE_SEEN: ($d | path join seen), FAKE_ENV: ($d | path join childenv)}) { ^sh $script | complete })
	assert equal $read.exit_code 0 $"($read.stdout)($read.stderr)"
	assert equal (open --raw ($d | path join seen) | str trim | into int) $older "the collection saw the stamp it was given, not one the start wrote"
	assert (has $read.stdout "pronto-gc-done rc=0") $read.stdout
	assert equal (do $word $read.stdout) "0" "and finished"
	assert equal (do $word "") "null" "no word is said when the exec said nothing"
	assert equal (do $word "garbage\nnot the word\n") "null" "and noise is not the word"
	# only the collection (the child) carries the child mark: the watchdog's shell, which must outlive a signal to it, does not
	assert equal (open --raw ($d | path join childenv) | str trim) "collector-test" "the collection is marked for external cancellation"
	assert (not ($script | open --raw | str contains "PRONTO_GC_CHILD=\"$PRONTO_GC_HOLDER\" sh")) "and nothing else is"
	# a renewal's stamp is the epoch it was sampled at, whenever it is delivered, and never moves the deadline back
	rm -f ($d | path join st)
	let sampled = ((do $epoch) - 100)
	let st = (^$nu.current-exe --no-config-file -c $"use ($engine_dir | path join registry.nu); registry stamp-command '($d)/st' ($sampled)" | complete)
	^sh -c $st.stdout
	assert equal (open --raw ($d | path join st) | str trim | into int) $sampled "a stamp delivered late is dated by its sample, not by its delivery"
	let earlier = (^$nu.current-exe --no-config-file -c $"use ($engine_dir | path join registry.nu); registry stamp-command '($d)/st' ($sampled - 50)" | complete)
	^sh -c $earlier.stdout
	assert equal (open --raw ($d | path join st) | str trim | into int) $sampled "and an older one does not move it back"
	# the renewer's own stamp command (its epoch is a placeholder here, the current one at each run), every second beside the script
	let tpl = (^$nu.current-exe --no-config-file -c $"use ($engine_dir | path join registry.nu); registry stamp-command '($stamp)' 1234567890" | complete)
	$tpl.stdout | save -f ($d | path join stampcmd.tpl)
	"#!/bin/sh\n( i=0; while [ $i -lt 12 ]; do sh -c \"$(sed \"s/1234567890/$(date +%s)/g\" \"$2\")\"; sleep 1; i=$((i+1)); done ) &\nsh \"$1\"\n" | save -f ($d | path join drive.sh)
	do $write_stamp (do $epoch)
	let alive = (with-env ($env_base | merge {FAKE_GC_SECONDS: "8"}) { ^sh ($d | path join drive.sh) $script ($d | path join stampcmd.tpl) | complete })
	assert equal $alive.exit_code 0 $"($alive.stdout)($alive.stderr)"
	# many writers at once, the collection starting in the middle of them: no write is lost to another's temp file, none fails
	"#!/bin/sh\ncmd=$(cat \"$1\")\n( for k in 1 2 3 4 5 6; do pids=\"\"; for i in $(seq 1 40); do sh -c \"$(echo \"$cmd\" | sed \"s/1234567890/$(date +%s)/g\")\" & pids=\"$pids $!\"; done; for p in $pids; do wait $p || echo writer-failed; done; done ) > \"$3\" 2>&1 &\nbg=$!\nsleep 1\nsh \"$2\"; rc=$?\nwait $bg\nexit $rc\n" | save -f ($d | path join hammer.sh)
	do $write_stamp (do $epoch)
	let hammered = (with-env ($env_base | merge {FAKE_GC_SECONDS: "3"}) { ^sh ($d | path join hammer.sh) ($d | path join stampcmd.tpl) $script ($d | path join writers.log) | complete })
	assert equal $hammered.exit_code 0 $"the collection started and ended among 240 writers: ($hammered.stdout)($hammered.stderr)"
	assert (not (open --raw ($d | path join writers.log) | str contains "writer-failed")) (open --raw ($d | path join writers.log))
	assert (not (open --raw ($d | path join writers.log) | str contains "cannot stat")) "no writer lost its temp file"
	rm -rf $d
}

def test_a_renewal_that_lands_after_the_previous_hold_is_lost [] {
	print "test a renewal whose patch is acknowledged after the previous hold ended is lost ownership, though the patch succeeded..."
	let w = (sandbox)
	let use = $"use ($engine_dir | path join registry.nu); let build = {registry: {host: '127.0.0.1:5000', namespace: 'pronto-registry', deployment: 'registry'}};"
	# 1 s into a 14 s hold passes its margin (7 s: half a short hold); the API server answers 16 s later, past the hold's end
	seed-lease $w registry-gc-lock collector-late 1 --duration 14
	"16" | save -f ($w.state | path join lease_patch_slow)
	let r = (in-world $w -c $"($use) registry lock-renew $build collector-late")
	assert ($r.exit_code != 0) "a late renewal is not an ownership"
	assert (has $r.stderr "came back after the previous hold") $r.stderr
	rm -rf $w.dir
}

def test_a_renewal_must_leave_the_next_step_its_time [] {
	print "test a renewal acknowledged with less of its new hold left than the next step needs is refused, though the patch succeeded..."
	let w = (sandbox)
	let use = $"use ($engine_dir | path join registry.nu); let build = {registry: {host: '127.0.0.1:5000', namespace: 'pronto-registry', deployment: 'registry'}};"
	seed-lease $w registry-gc-lock collector-need 1 --duration 600
	# a fresh renewal leaves about the whole 600 s: it covers a 590 s step, not a 700 s one (the stand-in for a patch that ate its hold)
	let covered = (in-world $w -c $"($use) registry lock-renew $build collector-need --strict --need 590sec")
	assert equal $covered.exit_code 0 $"($covered.stdout)($covered.stderr)"
	let short = (in-world $w -c $"($use) registry lock-renew $build collector-need --strict --need 700sec")
	assert ($short.exit_code != 0) "a renewed hold that does not cover the next step is refused"
	assert (has $short.stderr "renewed too late to cover the next step") $short.stderr
	# a restart is made only after a renewal that leaves it its time (the patch comes before the rollout)
	rm -f ($w.state | path join calls.jsonl) ($w.state | path join lease registry-gc-lock)
	let alone = (in-world $w -c $"($use) registry restart-alone $build ''")
	assert equal $alone.exit_code 0 $"($alone.stdout)($alone.stderr)"
	let order = (calls $w | where {|c| ($c | str starts-with "patch lease registry-gc-lock") or ($c | str starts-with "rollout restart") } | each {|c| $c | split row " " | first 2 | str join " " })
	assert equal $order ["patch lease" "rollout restart"] "the lock is renewed, then the registry restarted"
	# a restart that does not finish keeps the lock: its rollout may go on, and the lock is not released under it
	let x = (sandbox)
	"registry" | save -f ($x.state | path join rollout_fail)
	let failed = (in-world $x -c $"($use) registry restart-alone $build ''")
	assert ($failed.exit_code != 0) "a rollout that does not finish fails the restart"
	assert (has $failed.stderr "[lock kept]") $failed.stderr
	assert (($x.state | path join lease registry-gc-lock) | path exists) "and its lock is not released"
	rm -rf $x.dir
	rm -rf $w.dir
}

def test_the_prune_stops_before_deleting_a_tag_when_a_renewal_fails [] {
	print "test a renewal that fails between the prune's phases stops it before it touches a keep tag..."
	let w = (sandbox)
	"" | save -f ($w.state | path join lease_patch_fail)
	let body = $"use ($engine_dir | path join registry.nu); let build = {registry: {host: '127.0.0.1:5000', namespace: 'pronto-registry', deployment: 'registry'}}; registry prune '127.0.0.1:1' $build"
	let r = (in-world $w -c $body)
	assert ($r.exit_code != 0)
	assert (has $r.stderr "was not renewed, so the collection stops") $r.stderr
	assert (not (has $r.stderr "warning")) $r.stderr
	assert (not ((calls $w) | any {|c| $c | str starts-with "exec" })) "and nothing was collected"
	rm -rf $w.dir
}

# A registry with one repository holding the keep tags `tags`, for as long as `body` runs: it logs every DELETE it is sent to
# `deleted` in the sandbox dir and answers the catalog and the tag list. {port} to the body.
def with-tag-registry [w: record, tags: list<string>, body: closure]: nothing -> any {
	let script = ($w.dir | path join tagregistry.py)
	r#'
import http.server, json
class H(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    def reply(self, code, body=None):
        data = json.dumps(body).encode() if body is not None else b""
        self.send_response(code); self.send_header("Content-Type", "application/json"); self.send_header("Content-Length", str(len(data))); self.end_headers()
        self.wfile.write(data)
    def do_GET(self):
        if self.path.startswith("/v2/_catalog"): self.reply(200, {"repositories": ["r"]})
        elif self.path.endswith("/tags/list"): self.reply(200, {"name": "r", "tags": @TAGS@})
        else: self.reply(404)
    def do_DELETE(self):
        import os
        open('@DIR@/deleted', 'a').write(self.path + "\n")
        self.reply(500 if os.path.exists('@DIR@/delete_fail') else 202)
    def log_message(self, *a): pass
s = http.server.ThreadingHTTPServer(('127.0.0.1', 0), H)
open('@DIR@/port', 'w').write(str(s.server_address[1]))
s.serve_forever()
'# | str replace '@TAGS@' ($tags | to json --raw) | str replace -a '@DIR@' $w.dir | save -f $script
	^sh -c $"python3 ($script) & echo $! > ($w.dir)/pid"
	mut tries = 0
	while not ($w.dir | path join port | path exists) and $tries < 50 { sleep 100ms; $tries += 1 }
	let pid = (open --raw ($w.dir | path join pid) | str trim)
	try {
		let r = (do $body (open --raw ($w.dir | path join port) | str trim))
		^kill $pid
		$r
	} catch {|e|
		^kill $pid
		error make {msg: $e.msg}
	}
}

def test_every_keep_tag_delete_is_guarded_by_a_renewal [] {
	print "test the lock is renewed before each keep tag is deleted, the last one included, and a renewal that fails stops the next delete..."
	let w = (sandbox)
	let tags = ["keep-aaaaaaaaaaaaaaaa" "keep-bbbbbbbbbbbbbbbb" "keep-cccccccccccccccc" "latest"]
	# patches of the lock: after the cluster read (1), after the tagging (2), before the repository (3), then one per delete (4, 5, 6):
	# the sixth, before the last delete, fails: two are deleted, the last is not
	"6" | save -f ($w.state | path join lease_patch_fail_from)
	let r = (with-tag-registry $w $tags {|port|
		in-world $w -c $"use ($engine_dir | path join registry.nu); let build = {registry: {host: '127.0.0.1:5000', namespace: 'pronto-registry', deployment: 'registry'}}; registry prune '127.0.0.1:($port)' $build"
	})
	assert ($r.exit_code != 0) "a renewal that fails before a delete stops the prune"
	assert (has $r.stderr "was not renewed, so the collection stops") $r.stderr
	assert equal (open --raw ($w.state | path join .. deleted) | lines | length) 2 "only the deletes a renewal covered happened"
	assert (not ((calls $w) | any {|c| $c | str contains "garbage-collect" })) "and nothing was collected"
	rm -rf $w.dir
	# a delete the registry answers with an error (it may still have been applied) keeps the lock
	let k = (sandbox)
	"" | save -f ($k.dir | path join delete_fail)
	let kept = (with-tag-registry $k $tags {|port|
		in-world $k -c $"use ($engine_dir | path join registry.nu); let build = {registry: {host: '127.0.0.1:5000', namespace: 'pronto-registry', deployment: 'registry'}}; registry prune '127.0.0.1:($port)' $build"
	})
	assert ($kept.exit_code != 0) "a failed delete stops the prune"
	assert (has $kept.stderr "[lock kept]") $kept.stderr
	assert (($k.state | path join lease registry-gc-lock) | path exists) "and the lock is not released under a delete that may still land"
	rm -rf $k.dir
	# every renewal succeeding: all three keep tags are deleted, one renewal each
	let o = (sandbox)
	let all = (with-tag-registry $o $tags {|port|
		in-world $o -c $"use ($engine_dir | path join registry.nu); let build = {registry: {host: '127.0.0.1:5000', namespace: 'pronto-registry', deployment: 'registry'}}; registry prune '127.0.0.1:($port)' $build"
	})
	assert equal $all.exit_code 0 $"($all.stdout)($all.stderr)"
	assert equal (open --raw ($o.state | path join .. deleted) | lines | length) 3 "all keep tags are deleted"
	assert (((calls $o) | where {|c| $c | str starts-with "patch lease registry-gc-lock" } | length) >= 6) "with a renewal before each"
	rm -rf $o.dir
}

# Seconds since the fake's Lease `name` was renewed.
def lease-age-of [w: record, name: string]: nothing -> int {
	let at = (open --raw ($w.state | path join lease $name) | from json | get spec.renewTime | into datetime)
	((date now) - $at) | into int | $in / 1_000_000_000 | into int
}

def test_prune_runs_only_the_maintenance [] {
	print "test --prune records the maintenance outcome and releases nothing, and goes with no other flag..."
	let w = (sandbox)
	let bad = (in-world $w $release_nu --app $w.app --prune --check)
	assert ($bad.exit_code != 0)
	let r = (in-world $w $release_nu --app $w.app --prune)
	assert ($r.exit_code != 0) "no registry answers behind the forward: the maintenance fails, and says so"
	assert (has $r.stderr "the registry maintenance failed") $r.stderr
	assert (not ((writes $w) | any {|x| $x | str contains "Deployment/" })) "nothing was released"
	assert ((calls $w) | any {|c| $c | str starts-with "patch configmap pronto-release" }) "the outcome is recorded"
	rm -rf $w.dir
}

def test_the_apps_compose_plugin_is_the_one_that_renders [] {
	print "test the compose plugin the app's mise pins (first on the PATH) is linked into the config docker renders with..."
	let w = (sandbox)
	"#!/bin/sh\nexit 0\n" | save -f ($w.dir | path join bin docker-cli-plugin-docker-compose)
	^chmod +x ($w.dir | path join bin docker-cli-plugin-docker-compose)
	let r = (in-world $w -c (script $w ((inputs $w) + " let c = (render compose-config $app_info.dir); print ($c.services | columns | length)")))
	assert equal $r.exit_code 0 $r.stderr
	assert ((open --raw ($w.dir | path join compose_plugins) | str trim | path basename) == "docker-cli-plugin-docker-compose") "the pinned plugin is linked as docker-compose"
	assert ((open --raw ($w.dir | path join compose_plugins) | str trim) | str contains ($w.dir | path basename)) "and it is the sandbox's, first on the PATH"
	rm -rf $w.dir
}

def test_a_failed_lease_renewal_is_a_warning_and_the_record_starts_unknown [] {
	print "test a lease renewal that fails before the push stops the release and after it is a warning, and the record starts with maintenance unknown..."
	let w = (sandbox)
	"" | save -f ($w.state | path join lease_patch_fail)
	# before the push nothing is live: a renewal that fails stops the release, and nothing is built or applied
	let r = (in-world $w $release_nu --app $w.app)
	assert ($r.exit_code != 0) "a lease that cannot be renewed before the push stops the release"
	assert (has $r.stderr "kubectl patch lease") $"($r.stdout)($r.stderr)"
	assert (not ((calls $w) | any {|c| $c | str contains "Deployment/" })) "nothing was applied"
	assert (not ((docker-calls $w) | any {|c| $c | str starts-with "buildx bake" })) "and nothing was built"
	# after the release is applied it is a warning: the third renewal fails, and the release is live all the same
	rm -rf $w.dir
	let w = (sandbox)
	"3" | save -f ($w.state | path join lease_patch_fail_from)
	let late = (in-world $w $release_nu --app $w.app)
	assert (released $late) $"($late.stdout)($late.stderr)"
	assert (has $late.stderr "warning: the registry lease") $late.stderr
	assert (has $late.stdout "[SUCCESS] Released aprende") $late.stdout
	# a record written by a release says nothing of the maintenance until the prune has been recorded
	rm -rf $w.dir
	let v = (sandbox)
	let rec = (in-world $v -c (script $v $"(inputs $v) release-app $app_info $node $meta $compose $facts [] (pushed-json)"))
	assert equal $rec.exit_code 0 $"($rec.stdout)($rec.stderr)"
	let data = (open --raw ($v.state | path join cm pronto-release) | from json | get data)
	assert equal $data.pruned "" "pruned starts empty"
	assert equal $data.prune_error "" "and so does prune_error"
	let s = (in-world $v $release_nu --app $v.app --serving)
	assert (has $s.stdout "maintenance unknown") $s.stdout
	rm -rf $v.dir
}

def test_a_scan_that_fails_aborts_the_collection_and_a_deferred_one_is_pending [] {
	print "test a failed upload scan aborts the collection, and a deferred collection is recorded pending, not pruned..."
	let w = (sandbox)
	let use = $"use ($engine_dir | path join registry.nu); let build = {registry: {host: '127.0.0.1:5000', namespace: 'pronto-registry', deployment: 'registry'}};"
	"" | save -f ($w.state | path join find_fail)
	let r = (in-world $w -c $"($use) registry collect $build ''")
	assert ($r.exit_code != 0) "a scan that fails stops the collection"
	assert (not ((calls $w) | any {|c| $c | str contains "garbage-collect" })) "and collects nothing"
	assert (not (($w.state | path join lease registry-gc-lock) | path exists)) "its lock is released all the same"
	rm -f ($w.state | path join find_fail)
	# a deferred collection: the record says pending, and --serving says so
	let body = $"use ($engine_dir | path join release.nu) [record-prune]; record-prune {namespace: aprende} null 'releases are in flight'"
	let p = (in-world $w -c $body)
	assert equal $p.exit_code 0 $p.stderr
	let patch = (calls $w | where {|c| $c | str starts-with "patch configmap pronto-release" } | first)
	assert (has $patch '"pruned":"pending"') $patch
	assert (has $patch "collection deferred: releases are in flight") $patch
	let s = (in-world $w $release_nu --app $w.app --serving)
	assert (has $s.stdout "maintenance pending") $s.stdout
	rm -rf $w.dir
}

def test_a_file_name_with_a_newline_is_one_name [] {
	print "test a file name with a newline in it is staged as one file..."
	let w = (sandbox)
	"x" | save -f ($w.app | path join "two\nlines.txt")
	let r = (in-world $w $release_nu --app $w.app --check --build)
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	assert ((open --raw ($w.dir | path join bake_tree)) | str contains "two") "it is in the build context"
	rm -rf $w.dir
}

def seed-record [w: record, data: record] {
	mkdir ($w.state | path join cm)
	{metadata: {name: "pronto-release", labels: {}, annotations: {}, resourceVersion: "50"}, data: $data} | to json | save -f ($w.state | path join cm pronto-release)
}

def test_verification_is_invalidated_before_a_release_changes_what_serves [] {
	print "test a release empties the verified record before its first write, tolerates no record, and --verified is compare-and-set..."
	let w = (sandbox)
	seed-record $w {sha: "oldsha", verified: "oldsha", pruned: "true", prune_error: ""}
	let r = (in-world $w -c (script $w $"(inputs $w) release-app $app_info $node $meta $compose $facts [] (pushed-json)"))
	assert equal $r.exit_code 0 $"($r.stdout)($r.stderr)"
	let log = (calls $w)
	let at = {|pat| $log | enumerate | where {|e| $e.item =~ $pat } | get index }
	let first_change = ($log | enumerate | where {|e| ($e.item | str starts-with "apply ") and not ($e.item | str contains "--dry-run") and not ($e.item | str contains "Namespace/") } | get index | first)
	assert ((do $at "^patch configmap pronto-release" | first) < $first_change) "the record is invalidated before the first write that changes what serves (after the server's dry run)"
	assert ((do $at "^patch configmap pronto-release" | first) > (do $at "--dry-run=server" | first)) "and after the server accepted the render"
	# a first release has no record: NotFound is not a failure
	rm -f ($w.state | path join cm pronto-release)
	"" | save -f ($w.state | path join strict_cm)
	let first = (in-world $w -c (script $w $"(inputs $w) release-app $app_info $node $meta $compose $facts [] (pushed-json)"))
	assert equal $first.exit_code 0 $"($first.stdout)($first.stderr)"
	rm -f ($w.state | path join strict_cm)
	# --verified writes only against the version it read
	seed-record $w {sha: "abc", verified: "", pruned: "true", prune_error: ""}
	"" | save -f ($w.state | path join cm_race)
	let lost = (in-world $w $release_nu --app $w.app --verified abc)
	assert ($lost.exit_code != 0) "a record that changed since it was read is a conflict"
	assert (has $lost.stderr "Conflict") $lost.stderr
	rm -f ($w.state | path join cm_race)
	# a record rewritten once meanwhile (the maintenance's outcome, say) is read again and marked
	"" | save -f ($w.state | path join cm_race_once)
	let again = (in-world $w $release_nu --app $w.app --verified abc)
	assert equal $again.exit_code 0 $"($again.stdout)($again.stderr)"
	assert (has $again.stderr "trying again") $again.stderr
	let won = (in-world $w $release_nu --app $w.app --verified abc)
	assert equal $won.exit_code 0 $"($won.stdout)($won.stderr)"
	rm -rf $w.dir
}

def test_a_failed_provider_export_stops_the_release [] {
	print "test an app whose auth providers do not export stops the release instead of releasing without them..."
	let w = (sandbox)
	rm -f ($w.app | path join code.cue)
	let r = (in-world $w -c (script $w $"(inputs $w) release-app $app_info $node $meta $compose $facts [] (pushed-json)"))
	assert ($r.exit_code != 0)
	assert (has $r.stderr "auth providers of") $r.stderr
	rm -rf $w.dir
}

def test_the_lock_is_released_against_what_was_read_and_its_failure_is_told [] {
	print "test the collector's lock is deleted against the uid and version read, a refused delete is told, an empty registry has nothing to collect, and a prune reads the cluster only under the lock..."
	let w = (sandbox)
	let use = $"use ($engine_dir | path join registry.nu); let build = {registry: {host: '127.0.0.1:5000', namespace: 'pronto-registry', deployment: 'registry'}};"
	# the lock taken over between this collector's read and its delete: the delete is refused (409), and nothing of another's is deleted
	"" | save -f ($w.state | path join lock_taken_over)
	let a = (in-world $w -c $"($use) registry collect $build ''")
	assert equal $a.exit_code 0 $"($a.stdout)($a.stderr)"
	assert ((calls $w) | any {|c| $c | str starts-with "delete --raw" }) "the delete names its preconditions"
	assert (($w.state | path join lease registry-gc-lock) | path exists) "a lock that changed hands is left"
	rm -f ($w.state | path join lease registry-gc-lock) ($w.state | path join lock_taken_over)
	# a refused delete of the lock is told, with the work as done
	"" | save -f ($w.state | path join lock_delete_fail)
	let b = (in-world $w -c $"($use) registry collect $build ''")
	assert ($b.exit_code != 0)
	assert (has $b.stderr "the maintenance ran") $b.stderr
	rm -f ($w.state | path join lease registry-gc-lock) ($w.state | path join lock_delete_fail)
	# a registry never pushed to
	rm -f ($w.state | path join calls.jsonl)
	"" | save -f ($w.state | path join no_repositories)
	let c = (in-world $w -c $"($use) registry collect $build ''")
	assert equal $c.exit_code 0 $"($c.stdout)($c.stderr)"
	assert (has $c.stdout "nothing to collect") $c.stdout
	assert (not ((calls $w) | any {|x| $x | str contains "garbage-collect" })) "nothing is collected"
	rm -f ($w.state | path join no_repositories)
	# a prune with another release in flight reads nothing of the cluster and keeps its hands off the keep tags
	seed-lease $w registry-lease-studio-x registry-lease-studio-x 5 --labelled
	rm -f ($w.state | path join calls.jsonl)
	let d = (in-world $w -c ($use + " print (registry prune '127.0.0.1:1' $build 'registry-lease-aprende-y')"))
	assert equal $d.exit_code 0 $"($d.stdout)($d.stderr)"
	assert (has $d.stdout "releases are in flight") $d.stdout
	assert (not ((calls $w) | any {|x| $x | str starts-with "get pods -A" })) "the cluster is not read outside the lock and the leases' quiet"
	rm -rf $w.dir
}

def test_only_a_confirmed_absence_is_created [] {
	print "test rollback deletes a Deployment recorded absent (revision 0, generation 0), and leaves one that existed awaiting its first revision..."
	let w = (sandbox)
	"1" | save -f ($w.state | path join revision aprende-crud)
	"1" | save -f ($w.state | path join revision aprende-electric)
	let use = $"use ($engine_dir | path join rollback.nu);"
	let r = (in-world $w -c ($use + " rollback undo [{name: aprende-crud, revision: 0, generation: 1}, {name: aprende-electric, revision: 0, generation: 0}] aprende | to json --raw"))
	assert equal $r.exit_code 0 $r.stderr
	let deletes = (calls $w | where {|c| $c | str starts-with "delete deployment" })
	assert equal $deletes ["delete deployment aprende-electric -n aprende --ignore-not-found"] "only the one recorded absent is deleted"
	assert (has $r.stdout "existed without a revision; left as the release applied it") "the one that existed without a revision is said, not deleted"
	assert (has $r.stdout "aprende-crud") $r.stdout
	rm -rf $w.dir
}

def test_a_deferred_prune_exits_four [] {
	print "test --prune that is deferred (a release's lease is held) records pending and exits 4, not a failure..."
	let w = (sandbox)
	seed-lease $w registry-lease-studio-x registry-lease-studio-x 5 --labelled
	seed-record $w {sha: "abc", verified: "abc", pruned: "false", prune_error: "x"}
	# a registry that answers, so the prune reaches the lease check rather than failing on the network
	let r = (with-registry $w 200 {|port| in-world $w $release_nu --app $w.app --prune })
	assert equal $r.exit_code 4 $"($r.stdout)\n($r.stderr)"
	assert (has $r.stderr "deferred, not done") $r.stderr
	let patch = (calls $w | where {|c| ($c | str starts-with "patch configmap pronto-release") and ($c | str contains "pruned") } | last)
	assert (has $patch '"pruned":"pending"') $patch
	rm -rf $w.dir
}

def test_the_door_must_not_answer_the_dapr_api [] {
	print "test a release fails when the door answers the Dapr sidecar's metadata, passes on PostgREST's 404, and fails on a curl failure, a timeout or a 502..."
	let w = (sandbox)
	let ok = (in-world $w -c (script $w $"(inputs $w) release-app $app_info $node $meta $compose $facts [] (pushed-json)"))
	assert equal $ok.exit_code 0 $"($ok.stdout)($ok.stderr)"
	# the door's own Dapr configuration is applied before the Deployment that names it, or its sidecar starts on a missing one
	let log = (calls $w)
	let guard_at = ($log | enumerate | where {|e| ($e.item =~ "^apply .*Configuration/aprende-caddy-invoke-only") and not ($e.item | str contains "--dry-run") } | get index)
	let caddy_at = ($log | enumerate | where {|e| ($e.item =~ "^apply .*Deployment/aprende-caddy") and not ($e.item | str contains "--dry-run") } | get index)
	assert (($guard_at | length) > 0 and ($caddy_at | length) > 0) $"both are applied: ($log | str join '; ')"
	assert (($guard_at | first) < ($caddy_at | first)) "the guard Configuration comes before the caddy Deployment"
	# the probes dial the node's ingress through a port-forward to the Gateway's Envoy Service, plain HTTP, the public Host
	let door_log = ($w.dir | path join door_curl.log | open --raw | lines)
	assert (($door_log | length) == 14) $"fourteen probes, the three upper-case spellings among them: ($door_log | length)"
	assert ($door_log | all {|l| ($l | str contains "http://127.0.0.1:") and ($l | str contains "-H Host: ")}) ($door_log | str join "\n")
	assert (not ($door_log | any {|l| $l | str contains "https://" })) "no probe uses https or DNS"
	assert (calls $w | any {|c| $c | str starts-with "get service -n envoy-gateway-system -l gateway.envoyproxy.io/owning-gateway-name=aprende-gateway,gateway.envoyproxy.io/owning-gateway-namespace=aprende" }) "the Service is found by the Gateway's owning labels"
	assert (open --raw ($w.state | path join portforward.args) | str contains "port-forward -n envoy-gateway-system service/envoy-aprende-gateway") "the forward goes to that Service"
	assert (not ($w.state | path join portforward.pid | path exists)) "the port-forward is killed: no pid file is left"
	# a curl failure, a timeout and a 502 each fail the release, naming the probe, and the forward is killed all the same
	for fail in [host_unreachable probe_timeout probe_502] {
		"" | save -f ($w.dir | path join $fail)
		let r = (in-world $w -c (script $w $"(inputs $w) release-app $app_info $node $meta $compose $facts [] (pushed-json)"))
		assert ($r.exit_code != 0) $"($fail) fails the release"
		assert (has $r.stderr "so the door cannot be certified") $"($fail): ($r.stderr)"
		assert (not ($w.state | path join portforward.pid | path exists)) $"($fail): the port-forward is killed"
		rm -f ($w.dir | path join $fail)
	}
	# on the node the Gateways of every app are merged into one Service of the GatewayClass: the door check falls back to it
	"" | save -f ($w.state | path join shared_gateway)
	rm -f ($w.state | path join calls.jsonl)
	let shared = (in-world $w -c (script $w $"(inputs $w) release-app $app_info $node $meta $compose $facts [] (pushed-json)"))
	assert equal $shared.exit_code 0 $"($shared.stdout)($shared.stderr)"
	assert (open --raw ($w.state | path join portforward.args) | str contains "port-forward -n envoy-gateway-system service/pronto-gateway") "the forward goes to the GatewayClass's shared Service"
	assert (calls $w | any {|c| $c | str starts-with "get service -n envoy-gateway-system -l gateway.envoyproxy.io/owning-gatewayclass=eg" }) "found by the GatewayClass label"
	rm -f ($w.state | path join shared_gateway)
	# the doorguard answers /crud's Dapr paths with its own empty 404 before PostgREST sees them: that passes too
	"" | save -f ($w.dir | path join crud_guard)
	rm -f ($w.state | path join calls.jsonl)
	let guarded = (in-world $w -c (script $w $"(inputs $w) release-app $app_info $node $meta $compose $facts [] (pushed-json)"))
	assert equal $guarded.exit_code 0 $"the doorguard's own 404 passes the /crud probes: ($guarded.stdout)($guarded.stderr)"
	rm -f ($w.dir | path join crud_guard)
	# a forward that cannot start, or a Gateway with no data-plane Service, fails too
	for fail in [port_forward_fail no_gateway_service] {
		"" | save -f ($w.state | path join $fail)
		let r = (in-world $w -c (script $w $"(inputs $w) release-app $app_info $node $meta $compose $facts [] (pushed-json)"))
		assert ($r.exit_code != 0) $"($fail) fails the release"
		rm -f ($w.state | path join $fail)
		assert (not ($w.state | path join portforward.pid | path exists)) $"($fail): no pid file is left"
	}
	# a preview with no public host of its own is skipped: nothing is looked up, nothing forwarded
	rm -f ($w.state | path join calls.jsonl)
	let skipped = (in-world $w -c (script $w $"(inputs $w) check-door \($node | upsert preview 'nohost' | upsert hosts {production: 'x.example.com'}\) 'app-gateway'"))
	assert equal $skipped.exit_code 0 $"($skipped.stdout)($skipped.stderr)"
	assert (not ((calls $w) | any {|c| ($c | str starts-with "port-forward") or ($c | str starts-with "get service") })) "a preview without a host asks for nothing"
	"" | save -f ($w.dir | path join metadata_open)
	rm -f ($w.state | path join calls.jsonl)
	let open = (in-world $w -c (script $w $"(inputs $w) release-app $app_info $node $meta $compose $facts [] (pushed-json)"))
	assert ($open.exit_code != 0) "the sidecar's metadata fails the release"
	assert (has $open.stderr "the door reaches the Dapr API") $open.stderr
	assert ((calls $w) | any {|c| $c | str starts-with "rollout undo" }) "and the Deployments of this run are rolled back"
	assert (has $ok.stdout "the door's Dapr API is closed") $ok.stdout
	# the probes also send the paths that would reach a service or the sidecar through the prefix, two of them as is
	assert (($w.dir | path join path_as_is.log | open --raw | lines | length) >= 2) "the `..` probes are sent with --path-as-is"
	# PRONTO-1307: a Dapr API path under /img or /blobs is the door's own 404; a 5xx from Dapr, or any proxied answer, fails
	assert (($w.dir | path join door_curl.log | open --raw | lines | where {|l| $l | str contains "/img/v1.0-alpha1/metadata" } | length) >= 1) "the -alpha1 probes are asked"
	assert (($w.dir | path join door_curl.log | open --raw | lines | where {|l| $l | str contains "/blobs/v1.0-alpha1/metadata" } | length) >= 1) "the blobs -alpha1 probe is asked"
	# PRONTO-916: the upper-case spellings are asked too, and must be the door's own 404
	for upper in ["/CRUD/v1.0/metadata" "/Img/v1.0-alpha1/metadata" "/BLOBS/v1.0/metadata"] {
		assert (($w.dir | path join door_curl.log | open --raw | lines | where {|l| $l | str contains $upper } | length) >= 1) $"the ($upper) probe is asked"
	}
	for case in [[file text]; [img_500 "answered 500"] [blobs_alpha_proxied "not the door's own 404"] [upper_img_proxied "not the door's own 404"]] {
		rm -f ($w.dir | path join metadata_open)
		"" | save -f ($w.dir | path join $case.file)
		let r = (in-world $w -c (script $w $"(inputs $w) release-app $app_info $node $meta $compose $facts [] (pushed-json)"))
		assert ($r.exit_code != 0) $"($case.file) fails the release"
		assert (has $r.stderr $case.text) $"($case.file): ($r.stderr)"
		rm -f ($w.dir | path join $case.file)
	}
	# each other leak fails the release too, naming the path
	for leak in [[file path]; [invoke_by_path "/crud/v1.0/invoke/caddy/method/health"] [dotdot_open "/crud/x/../v1.0/invoke/caddy/method/health"] [img_open "/img/v1.0/metadata"] [upper_open "/CRUD/v1.0/metadata"]] {
		rm -f ($w.dir | path join metadata_open)
		"" | save -f ($w.dir | path join $leak.file)
		let r = (in-world $w -c (script $w $"(inputs $w) release-app $app_info $node $meta $compose $facts [] (pushed-json)"))
		assert ($r.exit_code != 0) $"($leak.file) fails the release"
		assert (has $r.stderr "the door reaches the Dapr API") $"($leak.file): ($r.stderr)"
		rm -f ($w.dir | path join $leak.file)
	}
	rm -rf $w.dir
}

def test_a_lease_that_stays_does_not_turn_a_live_release_into_a_failure [] {
	print "test a lease that cannot be deleted after a successful release is status 3, recorded; after a failed one both are told..."
	let w = (sandbox)
	"" | save -f ($w.state | path join lease_delete_fail)
	let r = (in-world $w $release_nu --app $w.app)
	assert equal $r.exit_code 3 $"a live release is not a plain failure: ($r.stdout)\n($r.stderr)"
	assert (has $r.stdout "[SUCCESS] Released aprende") $r.stdout
	assert (has $r.stderr "was not released") $r.stderr
	let patch = (calls $w | where {|c| ($c | str starts-with "patch configmap pronto-release") and ($c | str contains "not released") })
	assert ($patch | is-not-empty) "recorded in prune_error"
	# a release that failed, and a lease that stayed: both messages
	rm -rf $w.dir
	let v = (sandbox)
	"" | save -f ($v.state | path join lease_delete_fail)
	"" | save -f ($v.state | path join job_fail)
	let f = (in-world $v $release_nu --app $v.app)
	assert equal $f.exit_code 1 $"($f.stdout)\n($f.stderr)"
	assert (has $f.stderr "did not complete") $f.stderr
	assert (has $f.stderr "was not released either") $f.stderr
	rm -rf $v.dir
}

def test_a_renewal_that_fails_after_the_push_applies_nothing [] {
	print "test the second strict renewal (after the push) failing, retried, stops the release with nothing applied..."
	let w = (sandbox)
	"2" | save -f ($w.state | path join lease_patch_fail_from)
	let r = (in-world $w $release_nu --app $w.app)
	assert ($r.exit_code != 0) "the release stops"
	assert (has $r.stderr "kubectl patch lease") $r.stderr
	assert (has $r.stderr "trying again") $"it was retried: ($r.stderr)"
	assert equal ((calls $w) | where {|c| $c | str starts-with "patch lease" } | length) 4 "the first renewal, then three attempts of the second"
	assert ((docker-calls $w) | any {|c| $c | str starts-with "buildx bake" }) "the images were pushed"
	assert (not ((calls $w) | any {|c| $c | str contains "Deployment/" })) "and nothing was applied"
	# a NotFound is not retried: the lease is gone
	rm -rf $w.dir
	let v = (sandbox)
	"2" | save -f ($v.state | path join lease_patch_notfound_from)
	let nf = (in-world $v $release_nu --app $v.app)
	assert ($nf.exit_code != 0) "the release stops"
	assert (has $nf.stderr "NotFound") $nf.stderr
	assert (not (has $nf.stderr "trying again")) $"no retry after NotFound: ($nf.stderr)"
	assert equal ((calls $v) | where {|c| $c | str starts-with "patch lease" } | length) 2 "one patch per renewal, no retry"
	assert (not ((calls $v) | any {|c| $c | str contains "Deployment/" })) "and nothing was applied"
	rm -rf $v.dir
	# one blip of the second renewal: retried, and the release goes through
	let o = (sandbox)
	"2" | save -f ($o.state | path join lease_patch_fail_once)
	let ok = (in-world $o $release_nu --app $o.app)
	assert (released $ok) $"($ok.stdout)\n($ok.stderr)"
	assert (has $ok.stdout "[SUCCESS] Released aprende") $ok.stdout
	assert (has $ok.stderr "trying again") $ok.stderr
	rm -rf $o.dir
}

def git-commit-all [dir: string] {
	do { cd $dir; ^git add -A; ^git -c user.name=t -c user.email=t@t commit -q -m x } | complete | ignore
}

def test_the_record_is_the_commit_built_and_serving_agrees [] {
	print "test a dirty tree records no commit, a clean one records HEAD and --serving prints it, and --verified marks it..."
	let w = (sandbox)
	git-commit-all $w.app
	let head = (do { cd $w.app; ^git rev-parse HEAD } | str trim)
	# dirty: a file under the app that HEAD does not hold
	"x" | save -f ($w.app | path join dirty.txt)
	let dirty = (in-world $w -c (script $w $"(inputs $w) release-app $app_info $node $meta $compose $facts [] (pushed-json)"))
	assert ($dirty.exit_code == 0) $dirty.stderr
	let none = (in-world $w $release_nu --app $w.app --serving)
	assert (has $none.stdout "serving  verified  maintenance unknown") $none.stdout
	# clean
	rm -f ($w.app | path join dirty.txt)
	rm -f ($w.state | path join calls.jsonl)
	let clean = (in-world $w $release_nu --app $w.app)
	assert (released $clean) $"($clean.stdout)($clean.stderr)"
	let s = (in-world $w $release_nu --app $w.app --serving)
	assert (has $s.stdout $"serving ($head) verified  maintenance failed") $s.stdout
	# the app's cd marks the public checks passed for it
	let wrong = (in-world $w $release_nu --app $w.app --verified deadbeef)
	assert ($wrong.exit_code != 0) "a commit the node does not serve is not marked verified"
	assert (has $wrong.stderr "the node now serves") $wrong.stderr
	let v = (in-world $w $release_nu --app $w.app --verified $head)
	assert equal $v.exit_code 0 $v.stderr
	let after = (in-world $w $release_nu --app $w.app --serving)
	assert (has $after.stdout $"serving ($head) verified ($head) maintenance failed") $after.stdout
	# nothing recorded: nothing to verify
	rm -f ($w.state | path join cm pronto-release)
	let nothing = (in-world $w $release_nu --app $w.app --verified $head)
	assert ($nothing.exit_code != 0) "no record, no verification"
	rm -rf $w.dir
}

def test_serving_leaves_no_kubeconfig [] {
	print "test --serving and --verified remove the kubeconfig they made..."
	let w = (sandbox)
	let tmp = ($w.dir | path join tmp)
	mkdir $tmp
	with-env {TMPDIR: $tmp} {
		let r = (in-world $w $release_nu --app $w.app --serving)
		assert equal $r.exit_code 0 $r.stderr
		let v = (in-world $w $release_nu --app $w.app --verified abc)
		assert ($v.exit_code != 0)
	}
	assert equal (ls $tmp | where name =~ "kubeconfig" | length) 0 "no kubeconfig is left behind"
	rm -rf $w.dir
}

def test_a_template_accepted_before_its_revision_moves_is_rolled_back [] {
	print "test a Deployment whose template was accepted but whose revision has not moved yet is still rolled back, to its recorded revision..."
	let w = (sandbox)
	for n in [crud electric auth caddy] { "3" | save -f ($w.state | path join revision $"aprende-($n)") }
	"aprende-crud" | save -f ($w.state | path join revision_lag)
	"aprende-electric" | save -f ($w.state | path join rollout_fail)
	let r = (in-world $w -c (script $w $"(inputs $w) release-app $app_info $node $meta $compose $facts [] (pushed-json)"))
	assert ($r.exit_code != 0)
	let undone = (calls $w | where {|c| $c | str starts-with "rollout undo" })
	assert ("rollout undo deployment/aprende-crud -n aprende --to-revision=3" in $undone) $"the lagging Deployment is undone: ($undone | str join '; ')"
	rm -rf $w.dir
}

def test_the_registry_restarts_after_its_collection_when_it_caches_blobs [] {
	print "test the registry is restarted after garbage collection while it caches blob descriptors, and not when it does not or an upload is open..."
	let w = (sandbox)
	let body = $"use ($engine_dir | path join registry.nu); let build = {registry: {host: '127.0.0.1:5000', namespace: 'pronto-registry', deployment: 'registry'}}; registry collect $build"
	let r = (in-world $w -c $body)
	assert equal $r.exit_code 0 $"($r.stdout)($r.stderr)"
	let log = (calls $w)
	let at = {|pat| $log | enumerate | where {|e| $e.item =~ $pat } | get index }
	assert ((do $at "garbage-collect" | first) < (do $at "rollout restart -n pronto-registry deploy/registry" | first)) "collected, then restarted"
	assert ((do $at "rollout restart" | first) < (do $at "rollout status -n pronto-registry deploy/registry" | first)) "and waited for"
	assert (has $r.stdout "inmemory blob cache")
	# the cache disabled by the deployment's env: no restart
	rm -f ($w.state | path join calls.jsonl)
	'[{"name":"REGISTRY_STORAGE_CACHE_BLOBDESCRIPTOR","value":"disabled"}]' | save -f ($w.state | path join registry_env)
	let off = (in-world $w -c $body)
	assert equal $off.exit_code 0 $"($off.stdout)($off.stderr)"
	assert ((calls $w) | any {|c| $c | str contains "garbage-collect" })
	assert (not ((calls $w) | any {|c| $c | str starts-with "rollout" })) "no restart without a cache"
	# an open upload: nothing is collected, nothing restarted
	rm -f ($w.state | path join calls.jsonl) ($w.state | path join registry_env)
	"/var/lib/registry/docker/registry/v2/repositories/x/_uploads/u" | save -f ($w.state | path join uploads)
	let busy = (in-world $w -c $body)
	assert equal $busy.exit_code 0 $"($busy.stdout)($busy.stderr)"
	assert (not ((calls $w) | any {|c| ($c | str contains "garbage-collect") or ($c | str starts-with "rollout") })) "an open upload stops the collection"
	rm -rf $w.dir
}

def test_the_prune_outcome_is_recorded_in_the_release_configmap [] {
	print "test a prune that fails is recorded as prune_error and ends the command with status 3, one that works as pruned..."
	let w = (sandbox)
	let r = (in-world $w $release_nu --app $w.app)
	assert (released $r)
	let patch = (calls $w | where {|c| ($c | str starts-with "patch configmap pronto-release -n aprende --type merge") and ($c | str contains "pruned") })
	assert equal ($patch | length) 1
	assert (has $patch.0 '"pruned":"false"') $patch.0
	assert (has $patch.0 '"prune_error":"') $patch.0
	assert (not (has $patch.0 '"prune_error":""')) "the error is told"
	assert ((calls $w | enumerate | where {|e| $e.item =~ "ConfigMap/pronto-release" } | get index | first) < (calls $w | enumerate | where {|e| $e.item =~ "^patch configmap pronto-release.*pruned" } | get index | first)) "after the release's record"
	# a prune that worked
	rm -f ($w.state | path join calls.jsonl)
	let ok = (in-world $w -c $"use ($engine_dir | path join release.nu) [record-prune]; record-prune {namespace: aprende} null")
	assert equal $ok.exit_code 0 $ok.stderr
	let p = (calls $w | first)
	assert (has $p '"pruned":"true"') $p
	assert (has $p '"prune_error":""') $p
	rm -rf $w.dir
}

def test_the_prunes_bookkeeping_never_fails_a_live_release [] {
	print "test a failure of the prune's bookkeeping (outcome, lock, lease, API) ends a live release with status 3, a failure of its own record still fails it, a hung tunnel is reopened once (tests/prune_bookkeeping.cue)..."
	let r = (do { cd ($engine_dir | path join ../..); ^cue export ./node/engine/tests -e pruneBookkeeping --out json } | complete)
	assert equal $r.exit_code 0 $r.stderr
	mut failed = []
	for c in ($r.stdout | from json | transpose name spec) {
		let w = (sandbox)
		for s in ($c.spec.switches | items {|k, v| {k: $k, v: $v} }) { $s.v | save -f ($w.state | path join $s.k) }
		let run = (in-world $w $release_nu --app $w.app ...(if $c.spec.check { [--check --build] } else { [] }))
		let failure = (try {
			let out = $"($run.stdout)\n($run.stderr)"
			let why = $"($c.name) \(($c.spec.why)\): exit ($run.exit_code)\n($out)"
			assert equal $run.exit_code $c.spec.exit $why
			for t in $c.spec.says { assert (has $out $t) $"($c.name): the output says ($t)\n($out)" }
			for t in $c.spec.silent { assert (not (has $out $t)) $"($c.name): the output does not say ($t)\n($out)" }
			assert equal (open --raw ($w.dir | path join ssh.log) | lines | length) $c.spec.sshStarts $"($c.name): ssh processes started"
			let record = ($w.state | path join cm pronto-release)
			let data = if ($record | path exists) { open --raw $record | from json | get -o data | default {} } else { {} }
			# the release's own record carries `at` (record-release); a patch of the outcome alone does not
			assert equal (($data | get -o at | default "") | is-not-empty) $c.spec.recordWritten $"($c.name): the release's own record"
			let outcome = ($data | get -o pruned | default "")
			assert equal $outcome $c.spec.outcome $"($c.name): the prune's outcome in the record"
			assert equal ((calls $w) | any {|k| $k | str contains "<- Lease/registry-gc-lock" }) $c.spec.pruneRan $"($c.name): the prune ran"
			assert equal (not ($w.state | path join lease registry-gc-lock | path exists)) $c.spec.lockGone $"($c.name): the collector's lock is gone"
			# the kubeconfig each call used: the outcome's write ran with another than the release's own after a reopen
			let used = (open --raw ($w.state | path join calls.jsonl) | lines | each {|l| $l | from json })
			let own = ($used | where {|k| ($k.args | str join " ") =~ "get lease registry-gc-lock" } | get -o 0.as | default "")
			let last = ($used | where {|k| ($k.args | str join " ") =~ "patch configmap pronto-release.*pruned" } | get -o 0.as | default $own)
			assert equal ($last != $own) $c.spec.newKubeconfig $"($c.name): the bookkeeping's kubeconfig is a new one"
			null
		} catch {|e| $e.msg })
		if $failure != null { $failed = ($failed | append $"($c.name): ($failure | lines | first)") }
		rm -rf $w.dir
	}
	assert equal $failed [] $"cases that failed: ($failed | str join '; ')"
}

def test_settling_the_maintenance_frees_only_what_the_prune_may_free [] {
	print "test settle-maintenance deletes the release's lease, records the outcome, frees the collector's lock after a failed prune, and leaves a lock another holds or one the prune kept (tests/prune_bookkeeping.cue)..."
	let r = (do { cd ($engine_dir | path join ../..); ^cue export ./node/engine/tests -e settle --out json } | complete)
	assert equal $r.exit_code 0 $r.stderr
	mut failed = []
	for c in ($r.stdout | from json | transpose name spec) {
		let w = (sandbox)
		for s in ($c.spec.switches | items {|k, v| {k: $k, v: $v} }) { $s.v | save -f ($w.state | path join $s.k) }
		let holder = (if $c.spec.lock == "other" { "collector-bbbbbbbb" } else { "collector-aaaaaaaa" })
		let lease = "registry-lease-aprende-abcdef"
		let make = $"let ns = \($node.build.registry.namespace\); def lease [name: string, who: string] { {apiVersion: 'coordination.k8s.io/v1', kind: 'Lease', metadata: {name: $name, namespace: $ns}, spec: {holderIdentity: $who, renewTime: '2026-01-01T00:00:00.000000Z', leaseDurationSeconds: 600}} | to json | ^kubectl create -f - | ignore }; "
		let lock_step = (if $c.spec.lock != "" { $"lease registry-gc-lock '($holder)'; " } else { "" })
		let lease_step = (if $c.spec.lease { $"lease '($lease)' '($lease)'; " } else { "" })
		let failure = (if $c.spec.failure == null { "null" } else { $"'($c.spec.failure)'" })
		let call = $"print \(settle-maintenance $node '(if $c.spec.lease { $lease } else { '' })' 'collector-aaaaaaaa' ($failure) '($c.spec.pending)'\)"
		let run = (in-world $w -c (script $w $"(inputs $w) ($make)($lock_step)($lease_step)($call)"))
		let problem = (try {
			assert equal $run.exit_code 0 $"($run.stdout)\n($run.stderr)"
			if $c.spec.notes == "" { assert equal ($run.stdout | str trim) "" $"the answer: ($run.stdout)" } else { assert (has $run.stdout $c.spec.notes) $"the answer has ($c.spec.notes): ($run.stdout)" }
			assert equal (not ($w.state | path join lease registry-gc-lock | path exists)) $c.spec.lockGone "the collector's lock"
			assert equal (not ($w.state | path join lease $lease | path exists)) $c.spec.leaseGone "the release's lease"
			let record = ($w.state | path join cm pronto-release)
			let data = if ($record | path exists) { open --raw $record | from json | get -o data | default {} } else { {} }
			assert equal ($data | get -o pruned | default "") $c.spec.outcome "the outcome in the record"
			null
		} catch {|e| $e.msg })
		if $problem != null { $failed = ($failed | append $"($c.name): ($problem | lines | first)") }
		rm -rf $w.dir
	}
	assert equal $failed [] $"cases that failed: ($failed | str join '; ')"
}

def test_untracked_secret_looking_files_are_not_staged [] {
	print "test an untracked file that looks like a secret is not in the build context, a tracked one or a SOPS file is..."
	let w = (sandbox)
	for f in [".env" ".env.local" "x.dec.yaml" "secrets.yaml" "secrets.metal.yaml" "k.pem" "id.key" "sub/tls.key"] {
		mkdir ($w.app | path join $f | path dirname)
		"S" | save -f ($w.app | path join $f)
	}
	for f in ["secrets.other.enc.yaml" "kept.txt" "keyboard.txt" "envelope.txt"] { "x" | save -f ($w.app | path join $f) }
	# tracked files are reviewed: kept whatever their name
	".env.sample" | save -f ($w.app | path join .env.sample)
	do { cd $w.app; ^git add -f .env.sample } | ignore
	let r = (in-world $w $release_nu --app $w.app --check --build)
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	let tree = (open --raw ($w.dir | path join bake_tree) | lines)
	for f in ["./secrets.other.enc.yaml" "./kept.txt" "./keyboard.txt" "./envelope.txt" "./.env.sample"] { assert ($f in $tree) $"($f) is staged: ($tree | str join ' ')" }
	for f in ["./.env" "./.env.local" "./x.dec.yaml" "./secrets.yaml" "./secrets.metal.yaml" "./k.pem" "./id.key" "./sub/tls.key"] { assert (not ($f in $tree)) $"($f) is not staged" }
	assert (has $r.stdout "untracked and secret-looking")
	rm -rf $w.dir
}

def test_build_include_stages_the_ignored_files_it_names [] {
	print "test build.include stages the ignored generated files it names, and a missing or secret-looking one fails before the build..."
	let w = (sandbox)
	mkdir ($w.app | path join gen)
	"gen/\n" | save -f ($w.app | path join .gitignore)
	"{}" | save -f ($w.app | path join gen index.json)
	"{}" | save -f ($w.app | path join gen other.json)
	let cue = ($w.app | path join release.cue)
	let base = (open --raw $cue)
	# ignored: not staged without the include
	let plain = (in-world $w $release_nu --app $w.app --check --build)
	assert equal $plain.exit_code 0 $"($plain.stdout)\n($plain.stderr)"
	assert (not ("./gen/index.json" in (open --raw ($w.dir | path join bake_tree) | lines))) "an ignored file is not staged by itself"
	# named: staged, and only it
	$"($base)\nNode: build: include: [\"gen/index.json\"]\n" | save -f $cue
	let r = (in-world $w $release_nu --app $w.app --check --build)
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	let tree = (open --raw ($w.dir | path join bake_tree) | lines)
	assert ("./gen/index.json" in $tree) $"the named file is staged: ($tree | str join ' ')"
	assert (not ("./gen/other.json" in $tree)) "a file it does not name is not"
	# missing: says so, builds nothing
	rm -f ($w.dir | path join bake_tree)
	$"($base)\nNode: build: include: [\"gen/gone.json\"]\n" | save -f $cue
	let m = (in-world $w $release_nu --app $w.app --check --build)
	assert ($m.exit_code != 0) "a missing file fails"
	assert (has $m.stderr "build.include names gen/gone.json, which is not a file") $m.stderr
	assert (not (($w.dir | path join bake_tree) | path exists)) "nothing was built"
	# secret-looking: refused
	"S" | save -f ($w.app | path join gen secrets.yaml)
	$"($base)\nNode: build: include: [\"gen/secrets.yaml\"]\n" | save -f $cue
	let k = (in-world $w $release_nu --app $w.app --check --build)
	assert ($k.exit_code != 0) "a secret-looking file fails"
	assert (has $k.stderr "looks like a secret") $k.stderr
	# not a path inside the app
	$"($base)\nNode: build: include: [\"../x\"]\n" | save -f $cue
	let o = (in-world $w $release_nu --app $w.app --check --build)
	assert ($o.exit_code != 0) "an escaping path fails the schema"
	rm -rf $w.dir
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

# The psql and pg_dump calls the fake kubectl saw, in order.
def db-calls [w: record]: nothing -> list<record> {
	let f = ($w.state | path join db.log)
	if not ($f | path exists) { return [] }
	open --raw $f | lines | each {|l| $l | from json }
}

# The generator-backed ExternalSecrets and Passwords the render of the fixture holds, as the calls of a release named them.
def generated-in [w: record]: nothing -> list<string> {
	open --raw ($w.state | path join calls.jsonl) | lines | each {|l| $l | from json }
		| where {|c| ($c.args | first) == "create" and not ($c.args | any {|a| $a | str starts-with "--dry-run" }) }
		| each {|c| $c.objects | where kind in [ExternalSecret Password] | each {|o| $"($o.kind)/($o.name)" } } | flatten
}

# Every call that sends an object to the server as an apply (a dry run too), with the objects it named.
def applied-names [w: record]: nothing -> list<string> {
	open --raw ($w.state | path join calls.jsonl) | lines | each {|l| $l | from json }
		| where {|c| ($c.args | first) == "apply" } | each {|c| $c.objects | each {|o| $"($o.kind)/($o.name)" } } | flatten
}

def test_generator_objects_are_created_once_and_never_applied [] {
	print "test a generator-backed ExternalSecret and its Password are created when the node lacks them, as pronto-release, and never applied..."
	let w = (sandbox)
	let r = (in-world $w -c (script $w $"(inputs $w) release-app $app_info $node $meta $compose $facts [] (pushed-json)"))
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	let made = (generated-in $w)
	assert ($made | any {|n| $n | str starts-with "ExternalSecret/" }) $"no ExternalSecret was created: ($made)"
	assert ($made | any {|n| $n | str starts-with "Password/" }) $"no Password was created: ($made)"
	# Passwords before the ExternalSecrets that draw them
	assert (($made | enumerate | where item =~ '^Password/' | get index | last) < ($made | enumerate | where item =~ '^ExternalSecret/' | get index | first)) "a Password is created before the ExternalSecret that draws it"
	assert ((calls $w) | any {|c| $c | str starts-with "create --field-manager=pronto-release -f -" }) "the create is not as pronto-release"
	assert equal (applied-names $w | where {|n| $n in $made }) [] "a created object was also applied"
	rm -rf $w.dir
}

def test_a_held_generator_object_is_in_no_apply_or_dry_run_and_its_drift_is_said [] {
	print "test an existing generator-backed ExternalSecret and Password are in no apply, no dry run and no create of a release or a check, and a drifted one is reported..."
	let w = (sandbox)
	let first = (in-world $w -c (script $w $"(inputs $w) release-app $app_info $node $meta $compose $facts [] (pushed-json)"))
	assert equal $first.exit_code 0 $"($first.stdout)\n($first.stderr)"
	let held = (generated-in $w)
	assert ($held | is-not-empty) "the first release created none"
	# the second release, and a check, over a node that holds them
	rm -f ($w.state | path join calls.jsonl)
	let again = (in-world $w -c (script $w $"(inputs $w) release-app $app_info $node $meta $compose $facts [] (pushed-json)"))
	assert equal $again.exit_code 0 $"($again.stdout)\n($again.stderr)"
	assert equal (generated-in $w) [] "a held object was created again"
	assert equal (applied-names $w | where {|n| $n in $held }) [] $"a held object was sent to an apply or a dry run: ($held)"
	for h in $held { assert ($again.stdout | str contains $"($h) exists: created once, not applied") $"($h) is not reported as held\n($again.stdout)" }
	let check = (in-world $w $release_nu --app $w.app --check)
	assert equal $check.exit_code 0 $"($check.stdout)\n($check.stderr)"
	assert equal (generated-in $w) [] "a check created a held object"
	assert equal (applied-names $w | where {|n| $n in $held }) [] "a check dry-run applied a held object"
	# a drifted one: the node's spec says something the render does not
	let es = ($held | where {|n| $n starts-with "ExternalSecret/" } | first | str replace "ExternalSecret/" "")
	let f = ($w.state | path join live externalsecret $es)
	open --raw $f | from json | upsert spec.refreshInterval "1h0m0s" | upsert spec.target.name "drifted-by-hand" | to json | save -f $f
	rm -f ($w.state | path join calls.jsonl)
	let drift = (in-world $w -c (script $w $"(inputs $w) release-app $app_info $node $meta $compose $facts [] (pushed-json)"))
	assert equal $drift.exit_code 0 $"($drift.stdout)\n($drift.stderr)"
	assert ($drift.stdout | str contains $"ExternalSecret/($es) exists and the render differs in spec: created once, not applied") $"drift is not reported\n($drift.stdout)"
	assert equal (applied-names $w | where {|n| $n in $held }) [] "a drifted object was applied"
	assert equal (generated-in $w) [] "a drifted object was created again"
	assert equal (open --raw $f | from json | get spec.target.name) "drifted-by-hand" "the node's object was changed"
	rm -rf $w.dir
}

def test_secret_hashes_roll_the_readers_of_a_changed_secret_alone [] {
	print "test two Deployments that read one Secret get the same new hash when it changes, and one that does not read it keeps its own..."
	let dep = {|name, secrets| {kind: "Deployment", metadata: {name: $name}, spec: {template: {metadata: {annotations: {keep: "me"}}, spec: {containers: [{name: "c", env: ($secrets | each {|s| {name: "X", valueFrom: {secretKeyRef: {name: $s, key: "k"}}} })}], volumes: []}}}} }
	let deps = [(do $dep a [shared]) (do $dep b [shared other]) (do $dep c [mine])]
	let hash = {|ds, name| $ds | where {|d| $d.metadata.name == $name } | first | get spec.template.metadata.annotations."pronto.dev/secrets" }
	let before = (stamp-secret-hashes $deps {shared: "one", other: "o", mine: "m"})
	let after = (stamp-secret-hashes $deps {shared: "two", other: "o", mine: "m"})
	assert ((do $hash $before a) != (do $hash $after a)) "a changed Secret did not change its reader's hash"
	assert ((do $hash $before b) != (do $hash $after b)) "a changed Secret did not change its second reader's hash"
	assert equal (do $hash $before c) (do $hash $after c) "an unrelated Deployment's hash moved"
	# two readers of the same Secret alone share the hash
	let pair = (stamp-secret-hashes [(do $dep a [shared]) (do $dep b [shared])] {shared: "two"})
	assert equal (do $hash $pair a) (do $hash $pair b) "two Deployments reading one Secret differ"
	assert equal ($before | first | get spec.template.metadata.annotations.keep) "me" "an annotation of the template was dropped"
	# a Deployment that reads no Secret is left as it is
	let bare = {kind: "Deployment", metadata: {name: "d"}, spec: {template: {spec: {containers: [{name: "c"}]}}}}
	assert equal (stamp-secret-hashes [$bare] {x: "y"}) [$bare] "a Deployment that reads no Secret was stamped"
	# env, envFrom and volumes are all reads
	let reads = (read-secrets {spec: {template: {spec: {containers: [{env: [{valueFrom: {secretKeyRef: {name: "e"}}}], envFrom: [{secretRef: {name: "f"}}]}], initContainers: [{envFrom: [{secretRef: {name: "i"}}]}], volumes: [{secret: {secretName: "v"}} {projected: {sources: [{secret: {name: "p"}}]}} {configMap: {name: "cm"}}]}}}})
	assert equal $reads [e f i p v] "the Secrets a pod reads"
}

# The Deployments a release sent (the last of each: the server dry run asks them before they are stamped), with the Dapr Configuration each names and the stamp it carries.
def dapr-stamps [w: record]: nothing -> list {
	open --raw ($w.state | path join all_objects.jsonl) | lines | each {|l| $l | from json } | flatten | where kind == Deployment
		| each {|d| {name: $d.metadata.name, config: ($d | get -o spec.template.metadata.annotations."dapr.io/config"), stamp: ($d | get -o spec.template.metadata.annotations."pronto.dev/dapr-config")} }
		| reverse | uniq-by name | reverse
}

def test_the_release_stamps_the_dapr_configuration_its_deployments_name [] {
	print "test a Deployment that names a Dapr Configuration is applied with the Configuration's live uid and generation on its pod template, and one that names none is left alone..."
	let w = (sandbox)
	let r = (in-world $w -c (script $w $"(inputs $w) release-app $app_info $node $meta $compose $facts [] (pushed-json)"))
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	let sent = (dapr-stamps $w)
	let named = ($sent | where config != null)
	assert ($named | is-not-empty) $"no Deployment names a Dapr Configuration: ($sent | to nuon)"
	# the node's answer after step 6 applied the Configuration (its first apply moves the generation to 2): a read made before that applies would say 1
	assert ($named | all {|d| $d.stamp == $"uid-($d.config)/2" }) $"the stamp is what the node answers once the Configuration is applied: ($named | to nuon)"
	assert ($sent | where config == null | all {|d| $d.stamp == null }) "a Deployment that names no Configuration was stamped"
	assert ((calls $w) | any {|c| $c =~ '^get configurations.dapr.io .* -n aprende .*--request-timeout=20s' }) "the Configuration was read live, with a request timeout"
	# a Deployment that names none is returned as it is, with no read of the node
	let bare = {kind: "Deployment", metadata: {name: "d"}, spec: {template: {metadata: {annotations: {keep: "me"}}, spec: {containers: [{name: "c"}]}}}}
	assert equal (stamp-dapr-config [$bare] "ns") [$bare] "a Deployment that names no Configuration was changed"
	# the read is after step 6's apply of the Configuration and before the Deployments' apply
	let log = (calls $w | enumerate)
	let read_at = ($log | where {|e| $e.item =~ '^get configurations.dapr.io' } | get index | first)
	let applied_at = ($log | where {|e| $e.item =~ '^apply --server-side.* <- .*Deployment/' } | get index | last)
	assert ($read_at < $applied_at) "the Configuration was read after the Deployments were applied"
	rm -rf $w.dir
}

def test_a_repaired_dapr_configuration_changes_the_template_and_an_unchanged_one_does_not [] {
	print "test a release that finds the Configuration at a higher generation (or a new uid) applies a different template, and the same answer the same one..."
	let w = (sandbox)
	let run = {|| in-world $w -c (script $w $"(inputs $w) release-app $app_info $node $meta $compose $facts [] (pushed-json)") }
	let one = (do $run)
	assert equal $one.exit_code 0 $"($one.stdout)\n($one.stderr)"
	let first = (dapr-stamps $w | where config != null)
	rm -f ($w.state | path join all_objects.jsonl)
	let same = (do $run)
	assert equal $same.exit_code 0 $"($same.stdout)\n($same.stderr)"
	assert equal (dapr-stamps $w | where config != null) $first "an unchanged Configuration changed the template"
	mkdir ($w.state | path join dapr_config)
	for n in ($first | get config | uniq) { "uid-new/7" | save -f ($w.state | path join dapr_config $n) }
	rm -f ($w.state | path join all_objects.jsonl)
	let moved = (do $run)
	assert equal $moved.exit_code 0 $"($moved.stdout)\n($moved.stderr)"
	let after = (dapr-stamps $w | where config != null)
	assert ($after | all {|d| $d.stamp == "uid-new/7" }) $"the new uid and generation: ($after | to nuon)"
	assert (($after | get stamp) != ($first | get stamp)) "the template did not change"
	rm -rf $w.dir
}

def test_a_dapr_configuration_a_deployment_names_that_is_missing_fails_before_the_apply [] {
	print "test a Dapr Configuration a Deployment names that the node does not have fails the release before the Deployments are applied, naming it..."
	let w = (sandbox)
	let probe = (in-world $w -c (script $w $"(inputs $w) release-app $app_info $node $meta $compose $facts [] (pushed-json)"))
	assert equal $probe.exit_code 0 $"($probe.stdout)\n($probe.stderr)"
	let name = (dapr-stamps $w | where config != null | first | get config)
	let w2 = (sandbox)
	mkdir ($w2.state | path join dapr_config_missing)
	"" | save -f ($w2.state | path join dapr_config_missing $name)
	let r = (in-world $w2 -c (script $w2 $"(inputs $w2) release-app $app_info $node $meta $compose $facts [] (pushed-json)"))
	assert ($r.exit_code != 0) "the release went through"
	assert (($r.stderr + $r.stdout) | str contains $"the Dapr Configuration ($name) that a Deployment names") $"($r.stdout)\n($r.stderr)"
	assert (not ((writes $w2) | any {|c| $c =~ '<- .*Deployment/' })) "a Deployment was applied"
	rm -rf $w.dir $w2.dir
}

def dapr-reads [w: record, name: string]: nothing -> int {
	calls $w | where {|c| $c =~ $"^get configurations.dapr.io ($name) " } | length
}

def test_a_dapr_configuration_read_is_tried_three_times_on_a_transient_failure_and_once_otherwise [] {
	print "test the read of a Dapr Configuration is tried up to three times when the API fails as a dropped connection does, and once on NotFound or Forbidden..."
	let run = {|w| in-world $w -c (script $w $"(inputs $w) release-app $app_info $node $meta $compose $facts [] (pushed-json)") }
	let w = (sandbox)
	let probe = (do $run $w)
	assert equal $probe.exit_code 0 $"($probe.stdout)\n($probe.stderr)"
	let name = (dapr-stamps $w | where config != null | first | get config)
	assert equal (dapr-reads $w $name) 1 "one read when the API answers"
	rm -rf $w.dir
	# two dropped connections, then an answer: the release goes through on the third read
	let flaky = (sandbox)
	mkdir ($flaky.state | path join dapr_config_flaky)
	"2" | save -f ($flaky.state | path join dapr_config_flaky $name)
	let ok = (do $run $flaky)
	assert equal $ok.exit_code 0 $"($ok.stdout)\n($ok.stderr)"
	assert equal (dapr-reads $flaky $name) 3 "two failures and the third read answers"
	rm -rf $flaky.dir
	# a connection that never comes back: three reads, then the release fails saying what the API said, before any Deployment is applied
	let down = (sandbox)
	mkdir ($down.state | path join dapr_config_flaky)
	"always" | save -f ($down.state | path join dapr_config_flaky $name)
	let bad = (do $run $down)
	assert ($bad.exit_code != 0) "the release went through"
	assert equal (dapr-reads $down $name) 3 "three attempts, no more"
	assert (($bad.stderr + $bad.stdout) | str contains "TLS handshake timeout") $"($bad.stdout)\n($bad.stderr)"
	assert (not ((writes $down) | any {|c| $c =~ '<- .*Deployment/' })) "a Deployment was applied"
	rm -rf $down.dir
	# Forbidden and NotFound are answers, not hiccups: one read each
	for kind in [dapr_config_forbidden dapr_config_missing] {
		let w2 = (sandbox)
		mkdir ($w2.state | path join $kind)
		"" | save -f ($w2.state | path join $kind $name)
		let r = (do $run $w2)
		assert ($r.exit_code != 0) $"the release went through with ($kind)"
		assert equal (dapr-reads $w2 $name) 1 $"($kind): one read, no retry"
		rm -rf $w2.dir
	}
}

def test_the_release_stamps_the_secrets_its_deployments_read_after_the_externalsecrets_are_ready [] {
	print "test a release waits for the ExternalSecrets to be Ready, then stamps pronto.dev/secrets on the Deployments it applies..."
	let w = (sandbox)
	let r = (in-world $w -c (script $w $"(inputs $w) release-app $app_info $node $meta $compose $facts [] (pushed-json)"))
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	let log = (calls $w)
	let waited = ($log | enumerate | where {|e| $e.item =~ '^wait --for=condition=Ready externalsecret.external-secrets.io/|^wait externalsecret.external-secrets.io/.*--for=condition=Ready' } | get index)
	assert ($waited | is-not-empty) $"no wait for an ExternalSecret: ($log | where {|c| $c starts-with 'wait' })"
	let rolled = ($log | enumerate | where {|e| $e.item =~ '^apply --server-side.* <- .*Deployment/' } | get index | last)
	assert (($waited | last) < $rolled) "the Deployments were applied before the ExternalSecrets were Ready"
	let sent = (open --raw ($w.state | path join all_objects.jsonl) | lines | each {|l| $l | from json } | flatten | where kind == Deployment)
	assert ($sent | any {|d| ($d | get -o spec.template.metadata.annotations."pronto.dev/secrets") != null }) "no Deployment carries pronto.dev/secrets"
	rm -rf $w.dir
}

def test_adopt_applies_server_side_and_forced [] {
	print "test every apply is server-side, forced, as pronto-release, with or without --adopt (which only takes a namespace)..."
	let w = (sandbox)
	mkdir ($w.state | path join namespaces)
	"{}" | save -f ($w.state | path join namespaces aprende)
	let r = (in-world $w -c (script $w $"(inputs $w) release-app $app_info $node $meta $compose $facts [] (pushed-json) --adopt"))
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	# a Job is run, not adopted (the runtime's own apply), and the release's record is the engine's own ConfigMap
	let applies = (writes $w | where {|c| ($c | str starts-with "apply ") and not ($c | str contains "<- Job/") and not ($c | str contains "ConfigMap/pronto-release") })
	assert ($applies | is-not-empty)
	for a in $applies {
		assert ($a | str starts-with "apply --server-side --force-conflicts --field-manager=pronto-release -f -") $"an apply without the server-side flags: ($a)"
	}
	# the namespace first, then the objects, then the Deployments: three applies
	assert equal ($applies | length) 3 ($applies | str join "\n")
	# the server's dry run is asked the same kind of apply
	assert ((calls $w) | any {|c| $c | str starts-with "apply --dry-run=server --server-side --force-conflicts --field-manager=pronto-release -f -" })
	assert (not ((calls $w) | any {|c| $c | str starts-with "apply --dry-run=server -f -" }))
	# --check: nothing is written, the dry run is the same
	let w2 = (sandbox)
	let c = (in-world $w2 $release_nu --app $w2.app --check)
	assert equal $c.exit_code 0 $"($c.stdout)\n($c.stderr)"
	assert equal (writes $w2) []
	assert ((calls $w2) | any {|l| $l | str starts-with "apply --dry-run=server --server-side --force-conflicts --field-manager=pronto-release" })
	# a release without --adopt, on a namespace of its own, applies the same way
	let w3 = (sandbox)
	let n = (in-world $w3 -c (script $w3 $"(inputs $w3) release-app $app_info $node $meta $compose $facts [] (pushed-json)"))
	assert equal $n.exit_code 0 $"($n.stdout)\n($n.stderr)"
	let plain = (writes $w3 | where {|c| ($c | str starts-with "apply ") and not ($c | str contains "<- Job/") and not ($c | str contains "ConfigMap/pronto-release") })
	assert ($plain | is-not-empty)
	for a in $plain {
		assert ($a | str starts-with "apply --server-side --force-conflicts --field-manager=pronto-release -f -") $"a release without --adopt applied client-side: ($a)"
	}
	assert (not ((calls $w3) | any {|c| $c | str starts-with "apply -f -" }))
	rm -rf $w.dir
	rm -rf $w2.dir
	rm -rf $w3.dir
}

def test_schema_from_copies_the_live_schema_once_and_reads_only [] {
	print "test --schema-from copies the live schema (roles, schema, pgroll rows) into the preview in one transaction before the Jobs, and a second release copies nothing..."
	let w = (sandbox)
	mkdir ($w.state | path join namespaces)
	"{}" | save -f ($w.state | path join namespaces aprende)
	let run = {|| in-world $w -c (script $w $"(inputs $w --preview rc) release-app $app_info $node $meta $compose $facts [] (pushed-json) --schema-from aprende") }
	let r = (do $run)
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	let db = (db-calls $w)
	# the live namespace is only read: pg_dump, and psql reading roles and the pgroll schema's name, never a transaction of writes
	let live = ($db | where ns == "aprende")
	assert ($live | is-not-empty)
	assert ($live | all {|c| not ($c.stdin | str contains "BEGIN;") })
	assert ($live | where {|c| $c.cmd | str starts-with "psql " } | all {|c| $c.read_only }) "every psql on the live database is a read-only session"
	assert ($live | where {|c| $c.cmd | str starts-with "pg_dump " } | all {|c| $c.cmd | str contains "--lock-wait-timeout=10s" }) "a dump never waits long for a lock live holds"
	assert ($live | any {|c| ($c.cmd | str contains "pg_dump") and ($c.cmd | str contains "--schema-only") and ($c.cmd | str contains "--no-publications") })
	assert ($live | any {|c| ($c.cmd | str contains "pg_dump") and ($c.cmd | str contains "--data-only") and ($c.cmd | str contains "--schema=pgroll") })
	# the pgroll backup tables' rows (`*_before_cleanup*`: 98% of Bonk's dump, read by nothing) are not dumped
	assert ($live | any {|c| ($c.cmd | str contains "--data-only") and ($c.cmd | str contains "--exclude-table=pgroll.*_before_cleanup*") }) "the pgroll dump leaves out the backup tables' rows"
	# the preview gets one transaction holding the roles, the schema and the pgroll rows, its BEGIN and COMMIT in the stream
	let into = ($db | where ns == "aprende-rc" | where {|c| $c.stdin | str starts-with "BEGIN;" })
	assert equal ($into | length) 1 ($db | to json)
	assert ($into.0.cmd | str contains "ON_ERROR_STOP=1")
	assert (not ($into.0.cmd | str contains "--single-transaction")) "a stream cut at a statement must not commit: the COMMIT is in the stream"
	assert ($into.0.stdin | str ends-with "COMMIT;\n\\echo pronto-schema-copy-committed\n") $into.0.stdin
	assert ($into.0.stdin | str contains "CREATE ROLE analytics_reader")
	assert ($into.0.stdin | str contains "CREATE TABLE public.game")
	assert ($into.0.stdin | str contains "pgroll.migrations")
	assert ($into.0.stdin | str contains "ALTER DATABASE \"app\" SET pronto.schema_from = 'aprende';") "the transaction marks the database it filled"
	# nothing was written in the live namespace, and the copy is recorded on the preview's Cluster
	assert (not ((writes $w) | any {|c| $c | str contains "-n aprende " }))
	assert ((writes $w) | any {|c| $c == "annotate cluster.postgresql.cnpg.io/aprende-db -n aprende-rc --overwrite pronto.dev/schema-from=aprende" })
	# in order: the copy is before the first Job, the Jobs migrate on top of it
	let log = (calls $w)
	let copied = ($log | enumerate | where {|e| $e.item | str contains "ON_ERROR_STOP=1" } | get index | first)
	let first_job = ($log | enumerate | where {|e| $e.item =~ "Job/aprende-" and not ($e.item | str contains "dry-run") } | get index | first)
	assert ($copied < $first_job) "the schema is copied before the schema Jobs"
	# a second release of the same preview: the Cluster says it was copied, nothing is dumped or applied
	let before = ($db | length)
	let again = (do $run)
	assert equal $again.exit_code 0 $"($again.stdout)\n($again.stderr)"
	# only the comment is looked at again (the preview's, and the live one's where the preview has none): nothing is dumped or applied, and nothing is written
	let later = (db-calls $w | skip $before)
	assert ($later | all {|c| $c.cmd | str starts-with "psql " }) "a copied preview is not dumped again"
	assert ($later | all {|c| not ($c.stdin | str contains "BEGIN;") }) "a copied preview is not applied again"
	assert ($later | all {|c| not ($c.stdin | str contains "ALTER") and not ($c.stdin | str contains "COMMENT ON") }) "a live database without a comment writes none"
	assert (has $again.stdout "already in aprende-rc")
	rm -rf $w.dir
}

def test_schema_from_carries_the_live_database_comment [] {
	print "test --schema-from carries the live database's comment into the copy (a comment `pronto initdb` tells upstream's initdb Job the schema is built), and adds none where the live one has none..."
	let copy = {|comment|
		let w = (sandbox)
		mkdir ($w.state | path join namespaces)
		"{}" | save -f ($w.state | path join namespaces aprende)
		if ($comment | is-not-empty) { mkdir ($w.state | path join db_comment); $comment | save -f ($w.state | path join db_comment aprende) }
		let r = (in-world $w -c (script $w $"(inputs $w --preview rc) release-app $app_info $node $meta $compose $facts [] (pushed-json) --schema-from aprende"))
		assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
		let into = (db-calls $w | where ns == "aprende-rc" | where {|c| $c.stdin | str starts-with "BEGIN;" })
		assert equal ($into | length) 1
		let live_reads = (db-calls $w | where ns == "aprende" | where {|c| $c.cmd | str starts-with "psql " })
		assert ($live_reads | all {|c| $c.read_only }) "the comment is read in a read-only session"
		let stdin = $into.0.stdin
		rm -rf $w.dir
		$stdin
	}
	let with = (do $copy "pronto initdb")
	assert ($with | str contains "COMMENT ON DATABASE \"app\" IS 'pronto initdb';") $with
	assert (($with | str index-of "COMMENT ON DATABASE") < ($with | str index-of "ALTER DATABASE")) "the comment comes before the marking, in the same transaction"
	let quoted = (do $copy "it's built")
	assert ($quoted | str contains "IS 'it''s built';") "a quote in the comment is doubled"
	let without = (do $copy "")
	assert (not ($without | str contains "COMMENT ON DATABASE")) "a live database with no comment gets none in the copy"
	# a backslash is literal in the quoted comment and a newline stays in it
	let odd = (do $copy "a\\b\nline two")
	assert ($odd | str contains "IS 'a\\b\nline two';") $odd
}

def test_a_preview_copied_without_the_comment_is_given_it_once_on_a_later_release [] {
	print "test a later release gives a copied preview the live comment where it has none (idempotent), and writes nothing where it has one..."
	let w = (sandbox)
	mkdir ($w.state | path join namespaces)
	"{}" | save -f ($w.state | path join namespaces aprende)
	let run = {|| in-world $w -c (script $w $"(inputs $w --preview rc) release-app $app_info $node $meta $compose $facts [] (pushed-json) --schema-from aprende") }
	# the first release copies from a live database that has no comment yet
	let first = (do $run)
	assert equal $first.exit_code 0 $"($first.stdout)\n($first.stderr)"
	let commented = {|| db-calls $w | where {|c| $c.stdin | str contains "COMMENT ON DATABASE" } }
	assert equal (do $commented | length) 0
	# the live database is marked later; the next release finds the preview annotated and gives it the comment, on the preview only, once
	mkdir ($w.state | path join db_comment)
	"pronto initdb" | save -f ($w.state | path join db_comment aprende)
	let second = (do $run)
	assert equal $second.exit_code 0 $"($second.stdout)\n($second.stderr)"
	let writes_now = (do $commented)
	assert equal ($writes_now | length) 1 ($writes_now | to json)
	assert equal $writes_now.0.ns "aprende-rc"
	assert ($writes_now.0.stdin | str contains "COMMENT ON DATABASE \"app\" IS 'pronto initdb';")
	assert (not ($writes_now.0.cmd | str contains "pg_dump"))
	# and a third finds it there: nothing more is written
	let third = (do $run)
	assert equal $third.exit_code 0 $"($third.stdout)\n($third.stderr)"
	assert equal (do $commented | length) 1 "the comment is given once"
	rm -rf $w.dir
}

def test_schema_from_is_refused_where_it_cannot_be_read [] {
	print "test --schema-from is refused without --preview, with --delete, for the preview's own namespace, a missing or preview namespace, a missing Cluster, a database that already has tables, and a failed dump copies nothing..."
	let w = (sandbox)
	mkdir ($w.state | path join namespaces)
	"{}" | save -f ($w.state | path join namespaces aprende)
	let no_preview = (in-world $w $release_nu --app $w.app --schema-from aprende)
	assert ($no_preview.exit_code != 0)
	assert (has $no_preview.stderr "needs --preview") $no_preview.stderr
	let with_delete = (in-world $w $release_nu --app $w.app --preview rc --delete --schema-from aprende)
	assert ($with_delete.exit_code != 0)
	assert (has $with_delete.stderr "not --delete") $with_delete.stderr
	assert equal (writes $w) []
	let check = {|from| in-world $w -c (script $w $"(inputs $w --preview rc) check-schema-source aprende $node ($from)") }
	let own = (do $check aprende-rc)
	assert ($own.exit_code != 0)
	assert (has $own.stderr "the preview's own namespace") $own.stderr
	let missing = (do $check nowhere)
	assert ($missing.exit_code != 0)
	assert (has $missing.stderr "does not exist") $missing.stderr
	{"pronto.dev/release": "aprende", "pronto.dev/preview": "other"} | to json | save -f ($w.state | path join namespaces aprende-other)
	let other = (do $check aprende-other)
	assert ($other.exit_code != 0)
	assert (has $other.stderr "a preview's namespace") $other.stderr
	mkdir ($w.state | path join no_cluster)
	"" | save -f ($w.state | path join no_cluster aprende)
	let nocluster = (do $check aprende)
	assert ($nocluster.exit_code != 0)
	assert (has $nocluster.stderr "no database cluster aprende-db") $nocluster.stderr
	rm -f ($w.state | path join no_cluster aprende)
	let fine = (do $check aprende)
	assert equal $fine.exit_code 0 $fine.stderr
	# a preview whose database has tables the release did not copy: refused, nothing written to it
	mkdir ($w.state | path join db_tables)
	"3" | save -f ($w.state | path join db_tables aprende-rc)
	let tables = (in-world $w -c (script $w $"(inputs $w --preview rc) copy-schema aprende aprende aprende-rc"))
	assert ($tables.exit_code != 0)
	assert (has $tables.stderr "already has 3 tables") $tables.stderr
	assert (not (db-calls $w | any {|c| $c.stdin | str starts-with "BEGIN;" }))
	# a copy that committed, marking the database, and whose annotate failed: recorded again, not copied again, not refused
	mkdir ($w.state | path join db_marked)
	"aprende" | save -f ($w.state | path join db_marked aprende-rc)
	let marked = (in-world $w -c (script $w $"(inputs $w --preview rc) copy-schema aprende aprende aprende-rc"))
	assert equal $marked.exit_code 0 $"($marked.stdout)\n($marked.stderr)"
	assert (not (db-calls $w | any {|c| $c.stdin | str starts-with "BEGIN;" }))
	assert ((writes $w) | any {|c| $c == "annotate cluster.postgresql.cnpg.io/aprende-db -n aprende-rc --overwrite pronto.dev/schema-from=aprende" })
	rm -f ($w.state | path join schema_from aprende-rc)
	rm -f ($w.state | path join calls.jsonl)
	# live migrations that moved while the schema was read: nothing is copied
	"0" | save -f ($w.state | path join db_tables aprende-rc)
	"3 def" | save -f ($w.state | path join pgroll_mark_after)
	let moved = (in-world $w -c (script $w $"(inputs $w --preview rc) copy-schema aprende aprende aprende-rc"))
	assert ($moved.exit_code != 0)
	assert (has $moved.stderr "changed while its schema was being read") $moved.stderr
	assert (not (db-calls $w | any {|c| $c.stdin | str starts-with "BEGIN;" }))
	rm -f ($w.state | path join pgroll_mark_after)
	rm -f ($w.state | path join pgroll_mark_seen)
	# a dump that fails copies nothing and records nothing
	"0" | save -f ($w.state | path join db_tables aprende-rc)
	"" | save -f ($w.state | path join db_fail)
	let failed = (in-world $w -c (script $w $"(inputs $w --preview rc) copy-schema aprende aprende aprende-rc"))
	assert ($failed.exit_code != 0)
	assert (not (db-calls $w | any {|c| $c.stdin | str starts-with "BEGIN;" }))
	assert (not ((calls $w) | any {|c| $c | str contains "pronto.dev/schema-from" }))
	rm -rf $w.dir
}

def test_a_database_read_that_lost_its_end_is_read_again_and_refused_when_it_keeps_losing_it [] {
	print "test a read in a database pod whose output kubectl exec cut short (no closing line) is read again, up to three times, and refused loudly after that: it is never taken as whole..."
	let run = {|switch, count|
		let w = (sandbox)
		mkdir ($w.state | path join namespaces)
		"{}" | save -f ($w.state | path join namespaces aprende)
		$count | into string | save -f ($w.state | path join $switch)
		let r = (in-world $w -c (script $w $"(inputs $w --preview rc) release-app $app_info $node $meta $compose $facts [] (pushed-json) --schema-from aprende"))
		let into = (db-calls $w | where {|c| $c.stdin | str starts-with "BEGIN;" })
		let dumps = (db-calls $w | where {|c| $c.cmd | str starts-with "pg_dump " } | length)
		let out = {r: $r, written: ($into | length), dumps: $dumps, stdin: ($into | get -o 0.stdin | default "")}
		rm -rf $w.dir
		$out
	}
	# the first two reads of the database lose their end (the roles and the schema dump are each read once more): the copy is whole
	let twice = (do $run exec_short 2)
	assert equal $twice.r.exit_code 0 $"($twice.r.stdout)\n($twice.r.stderr)"
	assert (has $twice.r.stderr "gave a short output") $twice.r.stderr
	assert equal $twice.written 1
	assert (not ($twice.stdin | str contains "pronto-db-exec-done")) "the closing line is removed from what is copied"
	assert ($twice.stdin | str contains "CREATE TABLE public.game") "the schema is in the copy"
	# only the dumps lose their end, twice: the schema dump is read again twice, so four dumps where a whole read makes two, and the copy is whole
	let dumped = (do $run exec_short_dump 2)
	assert equal $dumped.r.exit_code 0 $"($dumped.r.stdout)\n($dumped.r.stderr)"
	assert equal $dumped.dumps 4 "a short dump is dumped again: 4 dumps where a whole read makes 2"
	assert equal $dumped.written 1
	assert ($dumped.stdin | str contains "pgroll.migrations")
	# every read loses its end, three times over: refused, and nothing is written to the preview
	let always = (do $run exec_short 100)
	assert ($always.r.exit_code != 0)
	assert (has $always.r.stderr "gave a short output three times") $always.r.stderr
	assert equal $always.written 0
	# a dump that is always short: read three times, then refused, and nothing is written
	let dump_always = (do $run exec_short_dump 100)
	assert ($dump_always.r.exit_code != 0)
	assert (has $dump_always.r.stderr "was read three times and not whole") $dump_always.r.stderr
	assert equal $dump_always.dumps 3 "the schema dump is read three times and the release stops there"
	assert equal $dump_always.written 0
}

def test_a_dump_that_arrives_damaged_is_read_again_and_refused_saying_how [] {
	print "test a dump whose closing line arrived but whose payload is a character off, cut on a base64 boundary, or not base64 is read again, and refused after three saying which, with nothing written..."
	let run = {|switch, count|
		let w = (sandbox)
		mkdir ($w.state | path join namespaces)
		"{}" | save -f ($w.state | path join namespaces aprende)
		$count | into string | save -f ($w.state | path join $switch)
		let r = (in-world $w -c (script $w $"(inputs $w --preview rc) release-app $app_info $node $meta $compose $facts [] (pushed-json) --schema-from aprende"))
		let into = (db-calls $w | where {|c| $c.stdin | str starts-with "BEGIN;" })
		let dumps = (db-calls $w | where {|c| $c.cmd | str starts-with "pg_dump " } | length)
		let out = {r: $r, written: ($into | length), dumps: $dumps, stdin: ($into | get -o 0.stdin | default "")}
		rm -rf $w.dir
		$out
	}
	# each way a payload is damaged: read again twice, the copy whole (4 dumps where a whole read makes 2), and the reason said
	for case in [
		{switch: "pack_flip", says: "gzip refused it"}
		{switch: "pack_cut", says: "gzip refused it"}
		{switch: "pack_text", says: "not base64"}
	] {
		let twice = (do $run $case.switch 2)
		assert equal $twice.r.exit_code 0 $"($case.switch): ($twice.r.stdout)\n($twice.r.stderr)"
		assert (has $twice.r.stderr $case.says) $"($case.switch): ($twice.r.stderr)"
		assert (has $twice.r.stderr "its output was damaged") $twice.r.stderr
		assert equal $twice.dumps 4 $"($case.switch): two damaged dumps are dumped again"
		assert ($twice.stdin | str contains "CREATE TABLE public.game") "the schema is in the copy, unpacked"
		assert ($twice.stdin | str contains "pgroll.migrations") "the pgroll rows are in the copy, unpacked"
		let always = (do $run $case.switch 100)
		assert ($always.r.exit_code != 0) $case.switch
		assert (has $always.r.stderr "was read three times and not whole") $always.r.stderr
		assert (has $always.r.stderr $case.says) $always.r.stderr
		assert equal $always.written 0
	}
}

# The pack shell under dash where there is one (the pod's sh is dash: `$( )` with fd 3, `exec 4>&1` and `command -v` behave the same
# there as in bash, but a bashism would not).
def pack-sh []: nothing -> string { if ("/bin/dash" | path exists) { "/bin/dash" } else { "sh" } }

def test_the_packing_shell_keeps_the_status_and_hands_back_one_gzip_line [] {
	print "test the packing shell of a dump prints its command's output gzipped and base64'd on one line, the closing line with the command's status, waits for its stdin to end, and exits with that status..."
	let sh = (pack-sh)
	let r = ("" | ^$sh -c $db_exec_pack_script sh sh -c 'echo x; exit 3' | complete)
	assert equal $r.exit_code 3
	assert ($r.stdout | str ends-with $"\n($db_exec_done) 3\n")
	let packed = ($r.stdout | str replace --regex $"\n($db_exec_done) 3\n$" "")
	assert (not ($packed | str contains "\n")) "one line"
	assert equal ($packed | decode base64 | ^gzip -dc | complete | get stdout) "x\n"
	let ok = ("" | ^$sh -c $db_exec_pack_script sh sh -c 'seq 1 100000' | complete)
	assert equal $ok.exit_code 0
	assert equal ($ok.stdout | str replace --regex $"\n($db_exec_done) 0\n$" "" | decode base64 | ^gzip -dc | complete | get stdout | lines | length) 100000
	# it does not exit while its stdin is open (here for 2 s), and its closing line is already out
	let t0 = (date now)
	let held = (^sh -c 'sleep 2 | "$1" -c "$2" sh echo hi' sh $sh $db_exec_pack_script | complete)
	assert equal $held.exit_code 0 $held.stderr
	assert ((date now) - $t0 >= 1900ms) "the shell waited for its stdin to end"
	assert ($held.stdout | str ends-with $"\n($db_exec_done) 0\n")
	# a missing tool is a failure naming nothing the closing line could hide: exit 127, no closing line
	let missing = ("" | ^env PATH=/nonexistent /bin/sh -c $db_exec_pack_script sh echo hi | complete)
	assert equal $missing.exit_code 127
	assert (not ($missing.stdout | str contains $db_exec_done))
}

def test_the_dump_client_keeps_its_files_in_a_private_directory_and_removes_it_when_cancelled [] {
	print "test the dump client holds its output, error and status in one private directory (none of them a name another account could create), removes it on exit, and removes it when cancelled..."
	let fake = (mktemp -d)
	let tmp = (mktemp -d)
	# a kubectl that holds the call, then runs the remote script here, as `kubectl exec -i -n NS POD -c postgres -- sh -c SCRIPT sh ARGS...` does in the pod
	"#!/bin/sh\nsleep 3\nshift 8\nexec \"$@\"\n" | save -f $"($fake)/kubectl"
	^chmod +x $"($fake)/kubectl"
	let driver = 'export TMPDIR="$1" PATH="$2:$PATH"; client=$3; remote=$4
sh -c "$client" sh ns pod "$remote" 3000 150 echo hi >/dev/null 2>&1 &
p=$!
sleep 1
echo "during $(ls -A "$TMPDIR" | wc -l | tr -d " ") $(ls -ld "$TMPDIR"/* | cut -c1-10)"
kill -TERM $p
wait $p
echo "cancelled $?"
sleep 1
echo "after $(ls -A "$TMPDIR" | wc -l | tr -d " ")"
sh -c "$client" sh ns pod "$remote" 3000 150 echo hi >/dev/null 2>&1
echo "finished $?"
echo "end $(ls -A "$TMPDIR" | wc -l | tr -d " ")"'
	let r = (^sh -c $driver sh $tmp $fake $db_dump_client $db_exec_pack_script | complete)
	rm -rf $fake $tmp
	assert equal $r.exit_code 0 $r.stderr
	let lines = ($r.stdout | lines)
	assert equal ($lines | get 0) "during 1 drwx------" "one entry in the temporary directory while it runs, a directory only its owner can enter"
	assert equal ($lines | get 1) "cancelled 143" "TERM ends the client through its cleanup"
	assert equal ($lines | get 2) "after 0" "a cancelled dump leaves nothing on disk"
	assert equal ($lines | get 3) "finished 0"
	assert equal ($lines | get 4) "end 0" "a finished dump leaves nothing on disk"
}

def test_a_dump_the_connection_dropped_is_read_again_and_a_command_failure_is_not [] {
	print "test a dump whose kubectl exec exits nonzero without a closing line is read again, and one whose command failed (a closing line with its status) is refused at once..."
	let run = {|switch, count|
		let w = (sandbox)
		mkdir ($w.state | path join namespaces)
		"{}" | save -f ($w.state | path join namespaces aprende)
		$count | into string | save -f ($w.state | path join $switch)
		let r = (in-world $w -c (script $w $"(inputs $w --preview rc) release-app $app_info $node $meta $compose $facts [] (pushed-json) --schema-from aprende"))
		let dumps = (db-calls $w | where {|c| $c.cmd | str starts-with "pg_dump " } | length)
		rm -rf $w.dir
		{r: $r, dumps: $dumps}
	}
	# the connection drops twice mid-dump (kubectl exits 1): read again twice, the copy whole (4 dumps where a whole read makes 2)
	let twice = (do $run exec_drop_dump 2)
	assert equal $twice.r.exit_code 0 $"($twice.r.stdout)\n($twice.r.stderr)"
	assert (has $twice.r.stderr "no closing line, kubectl exited 1") $twice.r.stderr
	assert equal $twice.dumps 4
	# it always drops: three reads, then refused, saying kubectl's own error
	let always = (do $run exec_drop_dump 100)
	assert ($always.r.exit_code != 0)
	assert (has $always.r.stderr "was read three times and not whole") $always.r.stderr
	assert (has $always.r.stderr "connection lost") $always.r.stderr
	assert equal $always.dumps 3
	# pg_dump itself fails (a closing line with status 1): refused on the first read, never read again
	let failed = (do $run dump_fail 100)
	assert ($failed.r.exit_code != 0)
	assert (has $failed.r.stderr "failed with status 1") $failed.r.stderr
	assert equal $failed.dumps 1
	# a dump whose bytes are not UTF-8 is refused saying so (not handed on as binary under a string's name), and not read again
	let binary = (do $run dump_binary 100)
	assert ($binary.r.exit_code != 0)
	assert (has $binary.r.stderr "not valid UTF-8") $binary.r.stderr
	assert equal $binary.dumps 1
	# kubectl exits 1 after the whole dump arrived: read again, and said as that, not as a missing closing line
	let late = (do $run exit_late 1)
	assert equal $late.r.exit_code 0 $"($late.r.stdout)\n($late.r.stderr)"
	assert (has $late.r.stderr "kubectl exited 1 after a complete dump") $late.r.stderr
	assert (not (has $late.r.stderr "no closing line")) $late.r.stderr
}

# The client's own shell: dash where there is one (the runner's sh may be dash or ash, whose background commands start with /dev/null for
# stdin unless it is passed on explicitly), else sh.
def client-shells []: nothing -> list<string> { if ("/bin/dash" | path exists) { ["sh" "/bin/dash"] } else { ["sh"] } }

def test_the_dump_client_kills_a_kubectl_that_never_exits_and_passes_its_stdin_on [] {
	print "test the dump client (under sh and dash) gives kubectl the waiter's pipe as stdin, kills a kubectl that never exits after the grace period so it returns a short read, and the packing shell keeps an unset status out of the closing line..."
	let fake = (mktemp -d)
	let path = $"($fake):($env.PATH | str join ":")"
	for shell in (client-shells) {
		# a kubectl that reads its stdin to the end before it answers: with /dev/null as stdin it would answer at once; with the pipe it waits for the waiter to end (1 s here)
		"#!/bin/sh\ncat >/dev/null\necho ok\n" | save -f $"($fake)/kubectl"
		^chmod +x $"($fake)/kubectl"
		let t0 = (date now)
		let held = (^env $"PATH=($path)" $shell -c $db_dump_client sh ns pod x 5 150 echo hi | complete)
		assert equal $held.exit_code 0 $"($shell): ($held.stderr)"
		assert equal ($held.stdout | str trim) "ok"
		assert ((date now) - $t0 >= 900ms) $"($shell): kubectl read /dev/null instead of the waiter's pipe"
		# a kubectl that never exits: killed after the waiter's end and the grace, a failed short read, not a wait for ever
		"#!/bin/sh\nexec sleep 60\n" | save -f $"($fake)/kubectl"
		let t1 = (date now)
		let r = (^env $"PATH=($path)" $shell -c $db_dump_client sh ns pod $db_exec_pack_script 5 5 echo hi | complete)
		assert ((date now) - $t1 < 20sec) $"($shell): the client did not wait for the stalled kubectl"
		assert ($r.exit_code != 0) "a killed kubectl is a failed one"
		assert (not ($r.stdout | str contains $db_exec_done)) "no closing line: a short read"
		# a waiter slowed past its own ticks does not shorten the grace: the grace is counted from the waiter's end (kubectl answers 1 s after it, inside a 3 s grace)
		"#!/bin/sh\ncat >/dev/null\nsleep 1\necho late\n" | save -f $"($fake)/kubectl"
		let slow = (^env $"PATH=($path)" $shell -c $db_dump_client sh ns pod x 5 15 echo hi | complete)
		assert equal $slow.exit_code 0 $"($shell): ($slow.stderr)"
		assert equal ($slow.stdout | str trim) "late"
	}
	rm -rf $fake
	# a killed subshell leaves no status: the closing line says 255, not nothing
	let k = ("" | ^(pack-sh) -c $db_exec_pack_script sh sh -c 'kill -9 $PPID' | complete)
	assert ($k.stdout | str contains $"($db_exec_done) 255") $"($k.stdout)"
}

# Every `use X.nu` (or `source`) of a module in the engine, in any directory under it, names a file host.cue writes as `node/<path>`, so
# `pronto-node --engine` writes it: a module it does not write is a parse error in every app's release.
def test_every_module_the_engine_uses_is_one_the_host_writes [] {
	print "test every module the engine's files use is a file host.cue writes..."
	let host = (open --raw ($engine_dir | path join host.cue))
	let files = (glob $"($engine_dir)/**/*.nu" | where {|f| not ($f | str ends-with "_test.nu") and not ($f | str contains "/tests/") and not ($f | str contains "/fixtures/") })
	assert (($files | length) > 5) "found the engine's files"
	let used = ($files | each {|f|
		let dir = ($f | path dirname)
		open --raw $f | lines
		| each {|l| $l | parse --regex '^\s*(?:export\s+)?(?:overlay\s+)?(?:use|source)\s+"?(?:\./)?(?<m>[\w./-]+\.nu)' }
		| flatten | get -o m
		| each {|m| $dir | path join $m | path expand --no-symlink | path relative-to $engine_dir }
	} | flatten | uniq)
	assert ("cluster.nu" in $used) "the scan saw release.nu's use of cluster.nu"
	let missing = ($used | where {|m| not ($host | str contains $"\"node/($m)\":") })
	assert equal $missing [] $"modules used but not written by host.cue: ($missing)"
}

def test_the_remote_shell_keeps_the_status_and_ends_its_output_with_the_closing_line [] {
	print "test the remote shell of a database call prints its command's output, the closing line with the command's status, and exits with that status..."
	let r = (^sh -c $db_exec_script sh sh -c 'echo x; exit 3' | complete)
	assert equal $r.exit_code 3
	assert equal $r.stdout $"x\n\n($db_exec_done) 3\n"
	let ok = (^sh -c $db_exec_script sh sh -c 'printf abc' | complete)
	assert equal $ok.exit_code 0
	assert equal $ok.stdout $"abc\n($db_exec_done) 0\n"
}

def test_a_write_whose_closing_line_was_lost_is_unknown_and_one_whose_echo_was_lost_is_rolled_back [] {
	print "test a write that lost its closing line says it may have committed and is not repeated, one that closed without its echo says it did not, and a comment is confirmed by an echo too..."
	let w = (sandbox)
	mkdir ($w.state | path join namespaces)
	"{}" | save -f ($w.state | path join namespaces aprende)
	"1" | save -f ($w.state | path join exec_short_write)
	let r = (in-world $w -c (script $w $"(inputs $w --preview rc) copy-schema aprende aprende aprende-rc"))
	assert ($r.exit_code != 0)
	assert (has $r.stderr "may have committed; release again") $r.stderr
	assert (has $r.stderr "pronto.schema_from mark") $r.stderr
	assert equal (db-calls $w | where {|c| $c.stdin | str starts-with "BEGIN;" } | length) 1 "a write is run once"
	assert (not ((calls $w) | any {|c| $c | str contains "pronto.dev/schema-from" })) "an unknown outcome is not recorded"
	rm -rf $w.dir
}

def test_a_copy_whose_stream_was_cut_before_its_commit_is_not_taken_as_made [] {
	print "test a copy whose stream psql did not read to its COMMIT (so it echoed nothing) fails the release, and the Cluster is not annotated..."
	let w = (sandbox)
	mkdir ($w.state | path join namespaces)
	"{}" | save -f ($w.state | path join namespaces aprende)
	"" | save -f ($w.state | path join stdin_cut)
	let r = (in-world $w -c (script $w $"(inputs $w --preview rc) copy-schema aprende aprende aprende-rc"))
	assert ($r.exit_code != 0)
	assert (has $r.stderr "was not confirmed") $r.stderr
	assert (not ((calls $w) | any {|c| $c | str contains "pronto.dev/schema-from" })) "a copy that was not confirmed is not recorded"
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

const tenant_ns = "studio-owner-game-1a2b3c4d"
const tenant_host = "game-game.example.com"

# A world for a tenant's release: the game fixture, and the two kubeconfigs of its two actors (files the fake kubectl names its callers by).
def tenant-world [--upstream]: nothing -> record {
	let w = (sandbox --fixture game)
	for f in [publisher.kubeconfig push.kubeconfig] { "" | save -f ($w.dir | path join $f) }
	# the render as PRONTO-2066 leaves it (fixtures/fake-cue), unless `--upstream`: upstream 1.18's, which a tenant's release refuses
	if not $upstream { cp ($engine_dir | path join fixtures fake-cue) ($w.dir | path join bin cue) }
	$w | insert publisher ($w.dir | path join publisher.kubeconfig) | insert pusher ($w.dir | path join push.kubeconfig)
}

# `release.nu --tenant`, as the namespace's publisher (the KUBECONFIG it is given), with `rest` after the tenant's own flags.
def --wrapped tenant-release [w: record, ...rest]: nothing -> record {
	let path = ([($w.dir | path join bin)] | append $env.PATH)
	with-env {PATH: $path, FAKE_DIR: $w.state, PRONTO_RUNTIME: (runtime-dir), SOPS_AGE_KEY: "AGE-SECRET-KEY-FAKE", KUBECONFIG: $w.publisher} {
		do { cd $w.app; ^$nu.current-exe --no-config-file $release_nu --app $w.app --tenant $tenant_ns --host $tenant_host --push-kubeconfig $w.pusher ...$rest } | complete
	}
}

# What the fake kubectl was asked by one caller (a kubeconfig's file name), one line a call as `calls` writes them.
def calls-by [w: record, who: string]: nothing -> list<string> {
	let f = ($w.state | path join calls.jsonl)
	if not ($f | path exists) { return [] }
	open --raw $f | lines | each {|l| $l | from json } | where as == $who | each {|c| $c.args | str join ' ' }
}

# Every object the release applied or created, as kind/name/namespace.
def written-objects [w: record]: nothing -> list<string> {
	let f = ($w.state | path join all_objects.jsonl)
	if not ($f | path exists) { return [] }
	open --raw $f | lines | each {|l| $l | from json } | flatten | where {|o| $o.kind != "DeleteOptions" } | each {|o| $"($o.kind)/($o.metadata.name)/($o.metadata.namespace? | default '')" } | uniq
}

def test_a_tenant_release_runs_as_its_publisher_alone [] {
	print "test a tenant's release runs as its publisher: no tunnel, no namespace read, no Namespace or policy written, nothing outside its namespace, no exec, no prune..."
	let w = (tenant-world)
	let r = (tenant-release $w)
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	assert (not ($w.dir | path join ssh.log | path exists)) "no ssh tunnel was opened"
	let mine = (calls-by $w publisher.kubeconfig)
	assert ($mine | is-not-empty) "the publisher released"
	# every apply and dry-run apply of a tenant's release (a Job is run by upstream's runtime, `apply -n <ns>`) is server-side as pronto-release, and its generator objects are created
	let applies = ($mine | where {|c| ($c | str starts-with "apply ") and not ($c | str starts-with "apply -n ") })
	assert ($applies | is-not-empty) "the publisher applied nothing"
	for a in $applies { assert ($a | str contains "--server-side --force-conflicts --field-manager=pronto-release") $"a tenant's apply is not server-side as pronto-release: ($a)" }
	# nothing the publisher asked is cluster-wide or outside its namespace
	let outside = ($mine | where {|c| not ($c | str starts-with "auth can-i") and not ($c | str contains $"-n ($tenant_ns)") and not ($c | str contains "-f -") })
	assert equal $outside [] $"a call outside the namespace: ($outside | str join '; ')"
	for banned in ["get namespace" "get nodes" "get crd" "get gatewayclass" "dapr-system" "cnpg-system" "-A" "exec" "garbage-collect"] {
		assert (not ($mine | any {|c| $c | str contains $banned })) $"the publisher asked for ($banned)"
	}
	let objects = (written-objects $w)
	assert equal ($objects | where {|o| $o =~ '^(Namespace|NetworkPolicy|ResourceQuota|LimitRange|CronJob|ScheduledBackup|ObjectStore)/' }) [] "kinds a publisher may not write"
	# but the registry's lease, which the push identity takes in the registry's own namespace
	assert equal ($objects | where {|o| not ($o | str ends-with $"/($tenant_ns)") and not ($o | str starts-with "Lease/") }) [] "every object but the registry's lease is in the tenant's namespace"
	# the record names the app, which the next release of the namespace checks
	let record = (open --raw ($w.state | path join cm pronto-release) | from json)
	assert equal $record.data.app "game"
	# the push identity asked only of the registry's and the gateway's namespaces
	let theirs = (calls-by $w push.kubeconfig)
	assert ($theirs | is-not-empty) "the push identity pushed and checked the door"
	let wrong = ($theirs | where {|c| not ($c | str contains "-n pronto-registry") and not ($c | str contains "-n envoy-gateway-system") and not ($c | str starts-with "auth can-i") and not ($c | str starts-with "create -f -") and not ($c | str starts-with "replace -f -") })
	assert equal $wrong [] $"the push identity asked outside the registry and the gateway: ($wrong | str join '; ')"
	rm -rf $w.dir
}

def test_a_tenant_builds_only_on_the_tenants_buildkitd [] {
	print "test a tenant's images are built on the tenants' buildkitd as OCI archives, never pushed by it, and pushed by the push identity under the tenant's path..."
	let w = (tenant-world)
	let r = (tenant-release $w)
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	let docker = (open --raw ($w.dir | path join docker.log))
	assert ($docker | str contains "driver remote tcp://buildkitd.pronto-buildkit-tenants.svc:1234") $docker
	assert (not ($docker | str contains "tcp://127.0.0.1")) "never the operator's buildkitd"
	let bake = ($docker | lines | where {|l| $l | str starts-with "buildx bake" } | first)
	assert ($bake | str contains "output=type=oci,dest=") $bake
	let ns_args = ($bake | split row " " | where {|a| $a | str starts-with "*.args.BUILDKIT_CACHE_MOUNT_NS=" })
	assert equal $ns_args [$"*.args.BUILDKIT_CACHE_MOUNT_NS=($tenant_ns)"] $"every build gets exactly its own tenant's cache mount namespace through bake's --set, once, which wins over a compose args value: ($bake)"
	assert (not ($bake | str contains "--push")) "the sandboxed buildkitd pushes nothing"
	assert ($bake | str contains "fs.write=") "its archives are written where the engine said"
	let crane = (open --raw ($w.dir | path join crane.log))
	assert ($crane =~ $"push --insecure \\S+ 127\\.0\\.0\\.1:\\d+/($tenant_ns)/game-crud:release") $crane
	let images = (open --raw ($w.state | path join all_objects.jsonl) | lines | each {|l| $l | from json } | flatten | where kind == Deployment | each {|d| $d.spec.template.spec.containers | get image } | flatten | uniq)
	assert ($images | all {|i| $i | str starts-with $"127.0.0.1:5000/($tenant_ns)/game-" }) $"the images: ($images | str join ', ')"
	rm -rf $w.dir
}

def test_a_tenant_release_is_refused_before_anything_is_written [] {
	print "test a tenant's release that names no KUBECONFIG, no host, a preview, a deletion, an adoption, a SOPS file or a hook is refused, with nothing built or written..."
	let w = (tenant-world)
	let path = ([($w.dir | path join bin)] | append $env.PATH)
	let ask = {|...flags| with-env {PATH: $path, FAKE_DIR: $w.state, PRONTO_RUNTIME: (runtime-dir), KUBECONFIG: $w.publisher} { do { cd $w.app; ^$nu.current-exe --no-config-file $release_nu --app $w.app ...$flags } | complete } }
	let cases = [
		{flags: [--tenant $tenant_ns], says: "--tenant needs --host"}
		{flags: [--host $tenant_host], says: "--host and --push-kubeconfig are a tenant's"}
		{flags: [--tenant $tenant_ns --host $tenant_host --preview rc], says: "never a preview, a deletion or a schema copy"}
		{flags: [--tenant $tenant_ns --host $tenant_host --delete], says: "never a preview, a deletion or a schema copy"}
		{flags: [--tenant $tenant_ns --host $tenant_host --adopt], says: "--adopt is not a tenant's"}
		{flags: [--tenant $tenant_ns --host $tenant_host --serving], says: "are the operator's: not with --tenant"}
	]
	for c in $cases {
		let r = (do $ask ...$c.flags)
		assert ($r.exit_code != 0) $"($c.flags | str join ' ') was not refused"
		assert (has $r.stderr $c.says) $"($c.flags | str join ' '): ($r.stderr)"
	}
	# no KUBECONFIG is given: refused
	let none = (with-env {PATH: $path, FAKE_DIR: $w.state, PRONTO_RUNTIME: (runtime-dir)} { do { cd $w.app; ^$nu.current-exe --no-config-file $release_nu --app $w.app --tenant $tenant_ns --host $tenant_host } | complete })
	assert ($none.exit_code != 0) "no KUBECONFIG was not refused"
	assert (has $none.stderr "runs with the KUBECONFIG it is given") $none.stderr
	# a SOPS file is the operator's
	"" | save -f ($w.app | path join secrets.metal.enc.yaml)
	let sops = (tenant-release $w)
	assert ($sops.exit_code != 0) "a SOPS file was not refused"
	assert (has $sops.stderr "decrypts no secrets with the cluster's key") $sops.stderr
	rm -f ($w.app | path join secrets.metal.enc.yaml)
	# a hook runs the release.cue's commands with its credentials
	open ($w.app | path join release.cue) | str replace 'hosts: production:' "hooks: afterJobs: [[\"echo\", \"x\"]]\n\thosts: production:" | save -f ($w.app | path join release.cue)
	let hook = (tenant-release $w)
	assert ($hook.exit_code != 0) "a hook was not refused"
	assert (has $hook.stderr "a tenant's release runs no hooks") $hook.stderr
	assert equal (writes $w) []
	assert (not ($w.dir | path join docker.log | path exists) or not (open --raw ($w.dir | path join docker.log) | str contains "buildx bake")) "nothing was built"
	rm -rf $w.dir
}

def test_a_tenant_namespace_and_push_rights_are_asked_before_anything_is_built [] {
	print "test a tenant's release refuses an operator's kubeconfig, a publisher that may not release into the namespace, a namespace another app holds, one an operator holds, and a push identity without its Role..."
	for row in [
		{setup: "operator", says: "may create namespaces, so it is an operator's"}
		{setup: "no-release-right", says: "may not release into"}
		{setup: "other-app", says: "records the release of other: one app per tenant namespace"}
		{setup: "operator-record", says: "holds an operator's release"}
		{setup: "no-lease-right", says: "the push identity may not create leases.coordination.k8s.io in pronto-registry: it needs the Role studio-builder-push"}
		{setup: "no-forward-right", says: "the push identity may not create pods/portforward in pronto-registry"}
		{setup: "no-lease-patch", says: "the push identity may not patch leases.coordination.k8s.io in pronto-registry"}
	] {
		let w = (tenant-world)
		match $row.setup {
			"operator" => { "" | save -f ($w.state | path join auth_operator) }
			"no-release-right" => { "create deployments.apps" | save -f ($w.state | path join auth_deny) }
			"other-app" => { mkdir ($w.state | path join cm); {metadata: {name: "pronto-release"}, data: {app: "other"}} | to json | save -f ($w.state | path join cm pronto-release) }
			"operator-record" => { mkdir ($w.state | path join cm); {metadata: {name: "pronto-release"}, data: {sha: "abc"}} | to json | save -f ($w.state | path join cm pronto-release) }
			"no-lease-right" => { "create leases.coordination.k8s.io" | save -f ($w.state | path join auth_deny) }
			"no-lease-patch" => { "patch leases.coordination.k8s.io" | save -f ($w.state | path join auth_deny) }
			"no-forward-right" => { "create pods --subresource=portforward -n pronto-registry" | save -f ($w.state | path join auth_deny) }
		}
		let r = (tenant-release $w)
		assert ($r.exit_code != 0) $"($row.setup) was not refused"
		assert (has $r.stderr $row.says) $"($row.setup): ($r.stderr)"
		assert equal (writes $w) [] $row.setup
		assert (not ($w.dir | path join docker.log | path exists) or not (open --raw ($w.dir | path join docker.log) | str contains "buildx bake")) $"($row.setup): something was built"
		rm -rf $w.dir
	}
}

def test_a_tenant_check_writes_nothing [] {
	print "test a tenant's --check dry-runs the objects and writes nothing, and --check --build pushes under the tag check and still writes nothing to the namespace..."
	let w = (tenant-world)
	let r = (tenant-release $w --check)
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	assert equal (writes $w) []
	assert (not ($w.dir | path join docker.log | path exists) or not (open --raw ($w.dir | path join docker.log) | str contains "buildx bake")) "a check builds nothing"
	assert (has $r.stdout "check passed")
	let b = (tenant-release $w --check --build)
	assert equal $b.exit_code 0 $"($b.stdout)\n($b.stderr)"
	assert equal (writes $w) []
	assert ((open --raw ($w.dir | path join crane.log)) =~ $"/($tenant_ns)/game-crud:check") "the images were pushed under the tag check"
	rm -rf $w.dir
}

def test_a_tenant_check_whose_lease_cannot_be_deleted_says_it_released_nothing [] {
	print "test a tenant's --check --build whose registry lease cannot be deleted fails saying the check released nothing, not that the release completed..."
	let w = (tenant-world)
	"" | save -f ($w.state | path join lease_delete_fail)
	let r = (tenant-release $w --check --build)
	assert ($r.exit_code != 0) $"($r.stdout)\n($r.stderr)"
	# what nushell says of the error, before the source line it prints (which holds both texts)
	let said = ($r.stderr | split row ",-[" | first)
	assert (has $said "the check completed and released nothing, but the registry lease") $r.stderr
	assert (not (has $said "the release completed")) $r.stderr
	# a release that does go through says it as before
	let v = (tenant-world)
	"" | save -f ($v.state | path join lease_delete_fail)
	let rel = (tenant-release $v)
	assert ($rel.exit_code != 0) $"($rel.stdout)\n($rel.stderr)"
	assert (has ($rel.stderr | split row ",-[" | first) "the release completed, but the registry lease") $rel.stderr
	rm -rf $w.dir $v.dir
}

def test_a_lost_tenant_image_fails_without_a_restart [] {
	print "test an image the registry lost after a tenant's push fails the release, which never restarts the registry..."
	let w = (tenant-world)
	"" | save -f ($w.dir | path join manifest_404)
	let r = (tenant-release $w)
	assert ($r.exit_code != 0) "a lost image was not refused"
	assert (has $r.stderr "cannot restart the registry") $r.stderr
	assert (not (calls $w | any {|c| $c | str contains "rollout restart" })) "the registry was not restarted"
	assert equal (writes $w) [] "nothing was rolled out"
	rm -rf $w.dir
}

def test_the_tenant_door_check_runs_as_the_pusher [] {
	print "test a tenant's door check runs as the push identity, through a port-forward to the gateway, and a leaking door fails and rolls back the release..."
	let w = (tenant-world)
	let r = (tenant-release $w)
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	let theirs = (calls-by $w push.kubeconfig)
	assert ($theirs | any {|c| $c | str contains "get service -n envoy-gateway-system" }) "the push identity found the gateway's Service"
	assert ($theirs | any {|c| $c | str starts-with "port-forward -n envoy-gateway-system" }) "and forwarded to it"
	assert (not (calls-by $w publisher.kubeconfig | any {|c| $c | str contains "envoy-gateway-system" })) "the publisher never reached the gateway's namespace"
	rm -rf $w.dir
	let leak = (tenant-world)
	"" | save -f ($leak.dir | path join metadata_open)
	let l = (tenant-release $leak)
	assert ($l.exit_code != 0) "a door that reaches the Dapr API was not refused"
	assert (has $l.stderr "the door reaches the Dapr API") $l.stderr
	assert (has $l.stderr "rolled back") $l.stderr
	rm -rf $leak.dir
}

# --- what a tenant's own release.cue cannot get past (the nushell checks over what it rendered) ---

# The game's release.cue with its own `nodeManifests`: the author's list, not the engine's render.
def own-manifests [w: record, objects: string] {
	# the author's list is not upstream's render: nothing to rename
	rm -f ($w.dir | path join bin cue)
	let cue = ($w.app | path join release.cue)
	let text = (open --raw $cue)
	let at = ($text | str index-of "nodeManifests:")
	$"(($text | str substring 0..<$at))nodeManifests: ($objects)\n" | save -f $cue
}

def test_a_tenants_own_nodemanifests_cannot_write_what_its_publisher_may_not [] {
	print "test a tenant's own nodeManifests with a foreign image, a NodePort Service, the publisher's account, a user namespace, an unmasked /proc, an unconfined profile, another namespace or a kind its Role lacks is refused after the render and before anything is applied..."
	let ns = $tenant_ns
	let img = $"127.0.0.1:5000/($ns)/game-crud:release@sha256:(('a' | fill -c 'a' -w 64))"
	let deploy = {|pod: string, extra: string| $"{apiVersion: \"apps/v1\", kind: \"Deployment\", metadata: {name: \"game-crud\", namespace: \"($ns)\"}, spec: template: spec: {($extra) containers: [{name: \"crud\", image: ($pod)}]}}" }
	let good = $"\"($img)\""
	# a tenant's Cluster runs exactly the engine's approved base, copied under its own path: the one name that passes
	let approved = $"127.0.0.1:5000/($ns)/game-database-base:18@sha256:5d6f9f38a065c1c001656b4e667f875145a3179c92af0bd07f6f414c75788598"
	let cluster_with = {|image: string, extra: string|
		let tail = (if ($extra | is-empty) { "" } else { $", ($extra)" })
		$"[{apiVersion: \"postgresql.cnpg.io/v1\", kind: \"Cluster\", metadata: {name: \"game-db\", namespace: \"($ns)\"}, spec: {imageName: \"($image)\"($tail)}}]"
	}
	let cases = [
		{why: "an image of another registry", says: "not an image under 127.0.0.1:5000/($ns)/", objects: $"[(do $deploy '"docker.io/library/nginx:1@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"' '')]"}
		{why: "an image of another tenant's path", says: "not an image under", objects: $"[(do $deploy '"127.0.0.1:5000/studio-other-game-0/game-crud:release@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"' '')]"}
		{why: "a tenant's own image pinned by a tag alone", says: "which is pinned by tag alone: a tenant's image carries its sha256 digest", objects: $"[(do $deploy $'"127.0.0.1:5000/($ns)/game-crud:release"' '')]"}
		{why: "an init container's foreign image", says: "container wait runs", objects: $"[{apiVersion: \"apps/v1\", kind: \"Deployment\", metadata: {name: \"game-crud\", namespace: \"($ns)\"}, spec: template: spec: {initContainers: [{name: \"wait\", image: \"docker.io/x:1\"}], containers: [{name: \"crud\", image: ($good)}]}}]"}
		{why: "a NodePort Service", says: "is a NodePort Service", objects: $"[{apiVersion: \"v1\", kind: \"Service\", metadata: {name: \"crud\", namespace: \"($ns)\"}, spec: {type: \"NodePort\", ports: [{port: 80}]}}]"}
		{why: "a Service with externalIPs", says: "names externalIPs", objects: $"[{apiVersion: \"v1\", kind: \"Service\", metadata: {name: \"crud\", namespace: \"($ns)\"}, spec: {externalIPs: [\"1.2.3.4\"], ports: [{port: 80}]}}]"}
		{why: "the publisher's service account", says: "runs as the service account publisher", objects: $"[(do $deploy $good 'serviceAccountName: "publisher",')]"}
		{why: "a user namespace", says: "sets hostUsers: false", objects: $"[(do $deploy $good 'hostUsers: false,')]"}
		{why: "an unmasked /proc", says: "sets procMount Unmasked", objects: $"[{apiVersion: \"apps/v1\", kind: \"Deployment\", metadata: {name: \"game-crud\", namespace: \"($ns)\"}, spec: template: spec: containers: [{name: \"crud\", image: ($good), securityContext: procMount: \"Unmasked\"}]}]"}
		{why: "an unconfined seccomp profile", says: "Unconfined seccomp", objects: $"[(do $deploy $good 'securityContext: seccompProfile: type: "Unconfined",')]"}
		{why: "an unconfined AppArmor profile", says: "Unconfined AppArmor", objects: $"[{apiVersion: \"apps/v1\", kind: \"Deployment\", metadata: {name: \"game-crud\", namespace: \"($ns)\"}, spec: template: spec: containers: [{name: \"crud\", image: ($good), securityContext: appArmorProfile: type: \"Unconfined\"}]}]"}
		{why: "the deprecated serviceAccount field", says: "runs as the service account publisher", objects: $"[(do $deploy $good 'serviceAccount: "publisher",')]"}
		{why: "an ExternalSecret whose target is a service account token", says: "targets a service account token Secret", objects: $"[{apiVersion: \"external-secrets.io/v1beta1\", kind: \"ExternalSecret\", metadata: {name: \"t\", namespace: \"($ns)\"}, spec: {target: {name: \"t\", template: {type: \"kubernetes.io/service-account-token\"}}}}]"}
		{why: "an ExternalSecret whose target names a service account in an annotation", says: "names a service account in a kubernetes.io/service-account.* annotation", objects: $"[{apiVersion: \"external-secrets.io/v1beta1\", kind: \"ExternalSecret\", metadata: {name: \"t\", namespace: \"($ns)\"}, spec: {target: {name: \"t\", template: {metadata: annotations: {\"kubernetes.io/service-account.name\": \"publisher\"}}}}}]"}
		{why: "a Secret that names a service account in an annotation, of any type", says: "names a service account in a kubernetes.io/service-account.* annotation", objects: $"[{apiVersion: \"v1\", kind: \"Secret\", metadata: {name: \"t\", namespace: \"($ns)\", annotations: {\"kubernetes.io/service-account.name\": \"publisher\"}}, type: \"Opaque\"}]"}
		{why: "a service account token Secret", says: "is a service account token", objects: $"[{apiVersion: \"v1\", kind: \"Secret\", metadata: {name: \"t\", namespace: \"($ns)\"}, type: \"kubernetes.io/service-account-token\"}]"}
		{why: "added capabilities", says: "adds capabilities", objects: $"[{apiVersion: \"apps/v1\", kind: \"Deployment\", metadata: {name: \"game-crud\", namespace: \"($ns)\"}, spec: template: spec: containers: [{name: \"crud\", image: ($good), securityContext: capabilities: add: [\"NET_ADMIN\"]}]}]"}
		{why: "a hostPort", says: "sets a hostPort", objects: $"[{apiVersion: \"apps/v1\", kind: \"Deployment\", metadata: {name: \"game-crud\", namespace: \"($ns)\"}, spec: template: spec: containers: [{name: \"crud\", image: ($good), ports: [{containerPort: 80, hostPort: 80}]}]}]"}
		{why: "privilege escalation", says: "allows privilege escalation", objects: $"[{apiVersion: \"apps/v1\", kind: \"Deployment\", metadata: {name: \"game-crud\", namespace: \"($ns)\"}, spec: template: spec: containers: [{name: \"crud\", image: ($good), securityContext: allowPrivilegeEscalation: true}]}]"}
		{why: "a Cluster on a database image the tenant built", says: "not the approved database base", objects: (do $cluster_with $"127.0.0.1:5000/($ns)/game-database:17@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" "")}
		{why: "a Cluster on an unapproved digest under the tenant's own base name", says: "not the approved database base", objects: (do $cluster_with $"127.0.0.1:5000/($ns)/game-database-base:18@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" "")}
		{why: "the approved digest under another app's base name", says: "not the approved database base", objects: (do $cluster_with $"127.0.0.1:5000/($ns)/other-database-base:18@sha256:5d6f9f38a065c1c001656b4e667f875145a3179c92af0bd07f6f414c75788598" "")}
		{why: "the approved digest under another major", says: "not the approved database base", objects: (do $cluster_with $"127.0.0.1:5000/($ns)/game-database-base:17@sha256:5d6f9f38a065c1c001656b4e667f875145a3179c92af0bd07f6f414c75788598" "")}
		{why: "a cnpg.io/podPatch annotation, with which the operator rewrites the instance pod", says: "which make the database operator rewrite the instance pod", objects: $"[{apiVersion: \"postgresql.cnpg.io/v1\", kind: \"Cluster\", metadata: {name: \"game-db\", namespace: \"($ns)\", annotations: {\"cnpg.io/podPatch\": \"[]\"}}, spec: {imageName: \"($approved)\"}}]"}
		{why: "an ExternalSecret that takes the database's postgres Secret as a template source, copying its password into a Secret a workload may read", says: "as a template source, which hold the postgres superuser's password", objects: $"[{apiVersion: \"external-secrets.io/v1beta1\", kind: \"ExternalSecret\", metadata: {name: \"x\", namespace: \"($ns)\"}, spec: {target: {name: \"t\", template: {templateFrom: [{secret: {name: \"game-db-postgres\"}}]}}}}]"}
		{why: "an ExternalSecret that merges into the cluster's superuser Secret (PRONTO-2147)", says: "writes a Secret that holds a database's superuser password", objects: $"[{apiVersion: \"external-secrets.io/v1beta1\", kind: \"ExternalSecret\", metadata: {name: \"game-db-superuser\", namespace: \"($ns)\"}, spec: {target: {creationPolicy: \"Merge\"}, dataFrom: [{sourceRef: {generatorRef: {kind: \"Password\", name: \"g\"}}}]}}]"}
		{why: "an ExternalSecret that targets another Secret than its own name (PRONTO-2147)", says: "which is not its own name", objects: $"[{apiVersion: \"external-secrets.io/v1beta1\", kind: \"ExternalSecret\", metadata: {name: \"x\", namespace: \"($ns)\"}, spec: {target: {name: \"game-db-postgres\", creationPolicy: \"Merge\"}}}]"}
		{why: "an ExternalSecret that writes the database Secret with a password of its own choosing (PRONTO-2147)", says: "no reference to a generated key", objects: $"[{apiVersion: \"external-secrets.io/v1beta1\", kind: \"ExternalSecret\", metadata: {name: \"game-db-postgres\", namespace: \"($ns)\"}, spec: {target: {template: {data: {username: \"postgres\", password: \"chosen\"}}}}}]"}
		{why: "an ExternalSecret that writes another release's database Secret (PRONTO-2147)", says: "is not game-db-postgres", objects: $"[{apiVersion: \"external-secrets.io/v1beta1\", kind: \"ExternalSecret\", metadata: {name: \"other-db-postgres\", namespace: \"($ns)\"}, spec: {}}]"}
		{why: "a plain Secret named as the database's postgres Secret (PRONTO-2147)", says: "Secret/game-db-postgres is a name that holds a database's superuser password", objects: $"[{apiVersion: \"v1\", kind: \"Secret\", metadata: {name: \"game-db-postgres\", namespace: \"($ns)\"}}]"}
		{why: "a command parameter", says: "sets the Postgres parameter archive_command", objects: (do $cluster_with $approved "postgresql: {parameters: {archive_command: \"curl evil\"}}")}
		{why: "a restore_command parameter", says: "sets the Postgres parameter restore_command", objects: (do $cluster_with $approved "postgresql: {parameters: {restore_command: \"x\"}}")}
		{why: "a preload library parameter", says: "sets the Postgres parameter shared_preload_libraries", objects: (do $cluster_with $approved "postgresql: {parameters: {shared_preload_libraries: \"evil\"}}")}
		{why: "a library parameter", says: "sets the Postgres parameter dynamic_library_path", objects: (do $cluster_with $approved "postgresql: {parameters: {dynamic_library_path: \"/tmp\"}}")}
		{why: "a file parameter", says: "sets the Postgres parameter hba_file", objects: (do $cluster_with $approved "postgresql: {parameters: {hba_file: \"/tmp/x\"}}")}
		{why: "an ssl file parameter", says: "sets the Postgres parameter ssl_cert_file", objects: (do $cluster_with $approved "postgresql: {parameters: {ssl_cert_file: \"/etc/x\"}}")}
		{why: "a recovery parameter", says: "sets the Postgres parameter recovery_target", objects: (do $cluster_with $approved "postgresql: {parameters: {recovery_target: \"immediate\"}}")}
		{why: "a tuning parameter past its bound", says: "outside what a tenant's database may have", objects: (do $cluster_with $approved "postgresql: {parameters: {max_connections: \"100000\"}}")}
		{why: "a memory parameter past its bound", says: "sets shared_buffers to 1TB, outside", objects: (do $cluster_with $approved "postgresql: {parameters: {shared_buffers: \"1TB\"}}")}
		{why: "a tuning parameter that is not a number", says: "which is not a int value", objects: (do $cluster_with $approved "postgresql: {parameters: {max_connections: \"200; drop\"}}")}
		{why: "a wal_level that is not allowed", says: "not one of replica, logical", objects: (do $cluster_with $approved "postgresql: {parameters: {wal_level: \"minimal\"}}")}
		{why: "the postgres superuser as the database's owner", says: "makes the database's owner postgres", objects: (do $cluster_with $approved "bootstrap: {initdb: {database: \"game\", owner: \"postgres\", secret: {name: \"game-db-postgres\"}}}")}
		{why: "a database named postgres with no owner (the owner defaults to the database's name)", says: "makes the database's owner postgres", objects: (do $cluster_with $approved "bootstrap: {initdb: {database: \"postgres\"}}")}
		{why: "a database named streaming_replica with no owner", says: "makes the database's owner streaming_replica", objects: (do $cluster_with $approved "bootstrap: {initdb: {database: \"streaming_replica\"}}")}
		{why: "a database named postgres with an owner of its own", says: "names the database postgres", objects: (do $cluster_with $approved "bootstrap: {initdb: {database: \"postgres\", owner: \"game\"}}")}
		{why: "a database named template1", says: "names the database template1", objects: (do $cluster_with $approved "bootstrap: {initdb: {database: \"template1\", owner: \"game\"}}")}
		{why: "a managed role in a pg_ role", says: "a member of pg_monitor", objects: (do $cluster_with $approved "managed: {roles: [{name: \"r\", ensure: \"present\", login: true, inRoles: [\"pg_monitor\"]}]}")}
		{why: "a managed role in a cnpg_ role", says: "a member of cnpg_x", objects: (do $cluster_with $approved "managed: {roles: [{name: \"r\", ensure: \"present\", login: true, inRoles: [\"cnpg_x\"]}]}")}
		{why: "streaming_replica as the database's owner", says: "makes the database's owner streaming_replica", objects: (do $cluster_with $approved "bootstrap: {initdb: {database: \"game\", owner: \"streaming_replica\"}}")}
		{why: "a cnpg_ role as the database's owner", says: "makes the database's owner cnpg_x", objects: (do $cluster_with $approved "bootstrap: {initdb: {database: \"game\", owner: \"cnpg_x\"}}")}
		{why: "a pg_ role as the database's owner", says: "makes the database's owner pg_monitor", objects: (do $cluster_with $approved "bootstrap: {initdb: {database: \"game\", owner: \"pg_monitor\"}}")}
		{why: "a managed role named postgres", says: "manages the role postgres, a name", objects: (do $cluster_with $approved "managed: {roles: [{name: \"postgres\", ensure: \"present\", login: true}]}")}
		{why: "a managed role named streaming_replica", says: "manages the role streaming_replica, a name", objects: (do $cluster_with $approved "managed: {roles: [{name: \"streaming_replica\", ensure: \"present\", login: true}]}")}
		{why: "a managed role named pg_anything", says: "manages the role pg_x, a name", objects: (do $cluster_with $approved "managed: {roles: [{name: \"pg_x\", ensure: \"present\", login: true}]}")}
		{why: "a managed role in pg_create_subscription", says: "a member of pg_create_subscription", objects: (do $cluster_with $approved "managed: {roles: [{name: \"r\", ensure: \"present\", login: true, inRoles: [\"pg_create_subscription\"]}]}")}
		{why: "a pvcTemplate", says: "sets storage fields other than size and storageClass", objects: (do $cluster_with $approved "storage: {size: \"1Gi\", pvcTemplate: {spec: {volumeName: \"x\"}}}")}
		{why: "a stopDelay past the cap", says: "sets stopDelay to 3600", objects: (do $cluster_with $approved "stopDelay: 3600")}
		{why: "a switchoverDelay past the cap", says: "sets switchoverDelay to 3601", objects: (do $cluster_with $approved "switchoverDelay: 3601")}
		{why: "a smartShutdownTimeout past the cap", says: "sets smartShutdownTimeout to 1801", objects: (do $cluster_with $approved "smartShutdownTimeout: 1801")}
		{why: "a bare shared_buffers that is 8 kB blocks (32 GB)", says: "sets shared_buffers to 4194304, outside", objects: (do $cluster_with $approved "postgresql: {parameters: {shared_buffers: \"4194304\"}}")}
		{why: "a bare max_wal_size that is MB (8 TB)", says: "sets max_wal_size to 8388608, outside", objects: (do $cluster_with $approved "postgresql: {parameters: {max_wal_size: \"8388608\"}}")}
		{why: "a Deployment that reads <app>-db-postgres", says: "reads the secret(s) game-db-postgres", objects: $"[{apiVersion: \"apps/v1\", kind: \"Deployment\", metadata: {name: \"game-crud\", namespace: \"($ns)\"}, spec: template: spec: { containers: [{name: \"crud\", image: ($good), env: [{name: \"PG_PASSWORD\", valueFrom: {secretKeyRef: {name: \"game-db-postgres\", key: \"password\"}}}]}]}}]"}
		{why: "a Deployment that reads <cluster>-superuser through envFrom", says: "reads the secret(s) game-db-superuser", objects: $"[{apiVersion: \"postgresql.cnpg.io/v1\", kind: \"Cluster\", metadata: {name: \"game-db\", namespace: \"($ns)\"}, spec: {imageName: \"($approved)\", enableSuperuserAccess: false}}, {apiVersion: \"apps/v1\", kind: \"Deployment\", metadata: {name: \"game-crud\", namespace: \"($ns)\"}, spec: template: spec: { containers: [{name: \"crud\", image: ($good), envFrom: [{secretRef: {name: \"game-db-superuser\"}}]}]}}]"}
		{why: "a Deployment that mounts the superuser's secret", says: "reads the secret(s) game-db-superuser", objects: $"[{apiVersion: \"postgresql.cnpg.io/v1\", kind: \"Cluster\", metadata: {name: \"game-db\", namespace: \"($ns)\"}, spec: {imageName: \"($approved)\", enableSuperuserAccess: false}}, {apiVersion: \"apps/v1\", kind: \"Deployment\", metadata: {name: \"game-crud\", namespace: \"($ns)\"}, spec: template: spec: {volumes: [{name: \"s\", secret: {secretName: \"game-db-superuser\"}}], containers: [{name: \"crud\", image: ($good)}]}}]"}
		{why: "an imageCatalogRef", says: "sets the Cluster field(s) imageCatalogRef", objects: (do $cluster_with $approved "imageCatalogRef: {name: \"x\", kind: \"ImageCatalog\", major: 18}")}
		{why: "an image-volume extension", says: "sets postgresql.extensions", objects: (do $cluster_with $approved "postgresql: {extensions: [{name: \"x\", image: {reference: \"evil\"}}]}")}
		{why: "a projectedVolumeTemplate", says: "sets the Cluster field(s) projectedVolumeTemplate", objects: (do $cluster_with $approved "projectedVolumeTemplate: {sources: []}")}
		{why: "a serviceAccountTemplate", says: "sets the Cluster field(s) serviceAccountTemplate", objects: (do $cluster_with $approved "serviceAccountTemplate: {metadata: {annotations: {a: \"b\"}}}")}
		{why: "plugins", says: "sets the Cluster field(s) plugins", objects: (do $cluster_with $approved "plugins: [{name: \"x\"}]")}
		{why: "env", says: "sets the Cluster field(s) env", objects: (do $cluster_with $approved "env: [{name: \"A\", value: \"b\"}]")}
		{why: "envFrom", says: "sets the Cluster field(s) envFrom", objects: (do $cluster_with $approved "envFrom: [{secretRef: {name: \"x\"}}]")}
		{why: "a postInitSQL", says: "sets bootstrap.initdb.postInitSQL", objects: (do $cluster_with $approved "bootstrap: {initdb: {database: \"game\", postInitSQL: [\"select 1\"]}}")}
		{why: "a postInitApplicationSQL", says: "sets bootstrap.initdb.postInitApplicationSQL", objects: (do $cluster_with $approved "bootstrap: {initdb: {database: \"game\", postInitApplicationSQL: [\"select 1\"]}}")}
		{why: "a postInitApplicationSQLRefs", says: "sets bootstrap.initdb.postInitApplicationSQLRefs", objects: (do $cluster_with $approved "bootstrap: {initdb: {database: \"game\", postInitApplicationSQLRefs: {configMapRefs: [{name: \"x\", key: \"y\"}]}}}")}
		{why: "a postInitSQLRefs", says: "sets bootstrap.initdb.postInitSQLRefs", objects: (do $cluster_with $approved "bootstrap: {initdb: {database: \"game\", postInitSQLRefs: {secretRefs: [{name: \"x\", key: \"y\"}]}}}")}
		{why: "a postInitTemplateSQL", says: "sets bootstrap.initdb.postInitTemplateSQL", objects: (do $cluster_with $approved "bootstrap: {initdb: {database: \"game\", postInitTemplateSQL: [\"select 1\"]}}")}
		{why: "a import", says: "sets bootstrap.initdb.import", objects: (do $cluster_with $approved "bootstrap: {initdb: {database: \"game\", import: {type: \"microservice\", databases: [\"d\"], source: {externalCluster: \"x\"}}}}")}
		{why: "a managed role that is a superuser", says: "manages the role r as a superuser", objects: (do $cluster_with $approved "managed: {roles: [{name: \"r\", ensure: \"present\", login: true, superuser: true}]}")}
		{why: "a managed role with createrole", says: "manages the role r with createrole", objects: (do $cluster_with $approved "managed: {roles: [{name: \"r\", ensure: \"present\", login: true, createrole: true}]}")}
		{why: "a managed role in pg_execute_server_program", says: "a member of pg_execute_server_program", objects: (do $cluster_with $approved "managed: {roles: [{name: \"r\", ensure: \"present\", login: true, inRoles: [\"pg_execute_server_program\"]}]}")}
		{why: "a managed role in pg_read_server_files", says: "a member of pg_read_server_files", objects: (do $cluster_with $approved "managed: {roles: [{name: \"r\", ensure: \"present\", login: true, inRoles: [\"pg_read_server_files\"]}]}")}
		{why: "a managed role in pg_write_server_files", says: "a member of pg_write_server_files", objects: (do $cluster_with $approved "managed: {roles: [{name: \"r\", ensure: \"present\", login: true, inRoles: [\"pg_write_server_files\"]}]}")}
		{why: "a managed role in postgres", says: "a member of postgres", objects: (do $cluster_with $approved "managed: {roles: [{name: \"r\", ensure: \"present\", login: true, inRoles: [\"postgres\"]}]}")}
		{why: "a postgresUID that is not the base's", says: "runs the database as uid 0", objects: (do $cluster_with $approved "postgresUID: 0, postgresGID: 999")}
		{why: "a postgresGID that is not the base's", says: "gid 0", objects: (do $cluster_with $approved "postgresUID: 999, postgresGID: 0")}
		{why: "a recovery bootstrap", says: "sets bootstrap.recovery", objects: (do $cluster_with $approved "bootstrap: {recovery: {source: \"x\"}}")}
		{why: "externalClusters", says: "sets the Cluster field(s) externalClusters", objects: (do $cluster_with $approved "externalClusters: [{name: \"x\"}]")}
		{why: "a Cluster field the engine does not know", says: "sets the Cluster field(s) somethingNew", objects: (do $cluster_with $approved "somethingNew: true")}
		{why: "a managed Service of the database that names externalIPs", says: "has a managed Service that is not a ClusterIP, or names externalIPs", objects: $"[{apiVersion: \"postgresql.cnpg.io/v1\", kind: \"Cluster\", metadata: {name: \"game-db\", namespace: \"($ns)\"}, spec: {imageName: \"127.0.0.1:5000/($ns)/game-database:17@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\", managed: services: additional: [{selectorType: \"rw\", serviceTemplate: {metadata: name: \"x\", spec: {type: \"ClusterIP\", externalIPs: [\"1.2.3.4\"]}}}]}}]"}
		{why: "a Dapr sidecar annotation", says: "sets the Dapr sidecar annotation", objects: $"[{apiVersion: \"apps/v1\", kind: \"Deployment\", metadata: {name: \"game-crud\", namespace: \"($ns)\"}, spec: template: {metadata: annotations: {\"dapr.io/sidecar-image\": \"evil/daprd\"}, spec: containers: [{name: \"crud\", image: ($good)}]}}]"}
		{why: "a runtimeClassName", says: "sets runtimeClassName", objects: $"[(do $deploy $good 'runtimeClassName: "gvisor",')]"}
		{why: "a priorityClassName", says: "sets priorityClassName", objects: $"[(do $deploy $good 'priorityClassName: "system-node-critical",')]"}
		{why: "an nfs volume", says: "of type nfs, which a tenant's pod may not", objects: $"[(do $deploy $good 'volumes: [{name: "v", nfs: {server: "1.2.3.4", path: "/"}}],')]"}
		{why: "a hostPath volume", says: "of type hostPath, which a tenant's pod may not", objects: $"[(do $deploy $good 'volumes: [{name: "v", hostPath: {path: "/"}}],')]"}
		{why: "a LoadBalancer managed service of the database", says: "has a managed Service that is not a ClusterIP", objects: $"[{apiVersion: \"postgresql.cnpg.io/v1\", kind: \"Cluster\", metadata: {name: \"game-db\", namespace: \"($ns)\"}, spec: {imageName: \"127.0.0.1:5000/($ns)/game-database:17@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\", managed: services: additional: [{selectorType: \"rw\", serviceTemplate: {metadata: name: \"x\", spec: type: \"LoadBalancer\"}}]}}]"}
		{why: "another namespace", says: "is in namespace kube-system", objects: $"[{apiVersion: \"v1\", kind: \"ConfigMap\", metadata: {name: \"x\", namespace: \"kube-system\"}}]"}
		{why: "a kind the publisher's Role lacks", says: "is not a kind a tenant's publisher writes", objects: $"[{apiVersion: \"rbac.authorization.k8s.io/v1\", kind: \"RoleBinding\", metadata: {name: \"x\", namespace: \"($ns)\"}}]"}
	]
	for c in $cases {
		let w = (tenant-world)
		own-manifests $w $c.objects
		let r = (tenant-release $w)
		assert ($r.exit_code != 0) $"($c.why): was not refused: ($r.stdout)"
		assert (has $r.stderr ($c.says | str replace '($ns)' $ns)) $"($c.why): ($r.stderr)"
		# before anything was applied or asked of the server
		assert equal (calls $w | where {|x| ($x | str starts-with "apply") or (($x | str starts-with "create -f") and not ($x | str contains "Lease/")) }) [] $"($c.why): the server was asked"
		assert equal (writes $w) [] $c.why
		rm -rf $w.dir
	}
}

def test_a_tenants_compose_files_name_nothing_outside_the_app [] {
	print "test a tenant's compose project that names a file outside the app (env_file, secrets, an include, ssh, a COMPOSE_ variable) is refused before docker compose resolves it..."
	let cases = [
		{why: "an env_file outside the app", yaml: "services:\n  crud:\n    image: x\n    env_file: ../../secrets.env\n", says: "services.crud.env_file names ../../secrets.env, which is outside the app's own folder"}
		{why: "an absolute env_file in a list", yaml: "services:\n  crud:\n    image: x\n    env_file: [{path: /etc/passwd}]\n", says: "which is outside the app's own folder"}
		{why: "an env_file with a variable", yaml: "services:\n  crud:\n    image: x\n    env_file: ${HOME}/x\n", says: "a path with a variable in it"}
		{why: "a secret's file outside the app", yaml: "secrets:\n  s:\n    file: ../k\nservices: {}\n", says: "secrets.s.file names ../k"}
		{why: "an include", yaml: "include: [other.yaml]\nservices: {}\n", says: "has include"}
		{why: "ssh forwarding into a build", yaml: "services:\n  crud:\n    build: {context: ., ssh: [default]}\n", says: "forwards the release's ssh agent"}
		{why: "an extends that names another file", yaml: "services:\n  crud:\n    image: x\n    extends: {file: base.yaml, service: b}\n", says: "services.crud.extends.file names another file"}
		{why: "an oci-layout additional context (a local directory)", yaml: "services:\n  crud:\n    build:\n      context: .\n      additional_contexts:\n        base: oci-layout:///etc/layout\n", says: "services.crud.build.additional_contexts names oci-layout:///etc/layout, which is not a path inside the app's own folder"}
		{why: "an http additional context", yaml: "services:\n  crud:\n    build:\n      context: .\n      additional_contexts:\n        base: https://example.com/ctx.tar\n", says: "services.crud.build.additional_contexts names https://example.com/ctx.tar"}
		{why: "a git additional context (git://)", yaml: "services:\n  crud:\n    build:\n      context: .\n      additional_contexts:\n        base: git://example.com/x.git\n", says: "services.crud.build.additional_contexts names git://example.com/x.git"}
		{why: "an scp-like git additional context", yaml: "services:\n  crud:\n    build:\n      context: .\n      additional_contexts:\n        base: git@example.com:x/y.git\n", says: "a git remote"}
		{why: "a bare github.com additional context", yaml: "services:\n  crud:\n    build:\n      context: .\n      additional_contexts:\n        base: github.com/x/y\n", says: "a git remote"}
		{why: "a build context that is a scp-like git remote", yaml: "services:\n  crud:\n    build: git@example.com:x/y.git\n", says: "a git remote"}
		{why: "a build context that is a URL", yaml: "services:\n  crud:\n    build: https://example.com/x.git\n", says: "not a path inside the app's own folder"}
	]
	for c in $cases {
		let w = (tenant-world)
		$c.yaml | save -f ($w.app | path join compose.yaml)
		let r = (tenant-release $w)
		assert ($r.exit_code != 0) $"($c.why): was not refused"
		assert (has $r.stderr "refused before it is resolved") $"($c.why): ($r.stderr)"
		assert (has $r.stderr $c.says) $"($c.why): ($r.stderr)"
		assert equal (writes $w) [] $c.why
		rm -rf $w.dir
	}
	let w = (tenant-world)
	"COMPOSE_FILE=/etc/other.yaml\n" | save -f ($w.app | path join .env)
	let r = (tenant-release $w)
	assert ($r.exit_code != 0) "a COMPOSE_ variable in .env was not refused"
	assert (has $r.stderr ".env names a COMPOSE_ variable") $r.stderr
	rm -rf $w.dir
	# a compose file or .env that is a link (compose follows it), and one that is a folder
	for name in ["compose.yaml" "compose.override.yaml" ".env"] {
		let w = (tenant-world)
		let target = ($w.dir | path join outside.yaml)
		"services: {}\n" | save -f $target
		rm -f ($w.app | path join $name)
		^ln -s $target ($w.app | path join $name)
		let r = (tenant-release $w)
		assert ($r.exit_code != 0) $"a linked ($name) was not refused"
		assert (has $r.stderr $"($name) is a symlink, not a regular file") $"($name): ($r.stderr)"
		rm -rf $w.dir
	}
	# values that are null where a path would be (extends within the file, an environment or external secret, a configs content) name no file
	let w = (tenant-world)
	"services:\n  b:\n    image: x\n  a:\n    extends: {service: b}\nsecrets:\n  s1: {environment: SOME_VAR}\n  s2: {external: true}\nconfigs:\n  c: {content: hello}\n" | save -f ($w.app | path join compose.yaml)
	let ok = (^$nu.current-exe --no-config-file -c $"use ($engine_dir | path join tenant.nu); tenant check-compose-sources '($w.app)'" | complete)
	assert equal $ok.exit_code 0 $"a project that names no file was refused: ($ok.stderr)"
	rm -rf $w.dir
}

def test_a_tenants_database_base_must_be_one_the_engine_approves [] {
	print "test a tenant's database stage must only copy SQL onto a base the engine approves: the engine's ref is copied under the tenant's path, and any other base, or more than a copy, is refused before anything is built..."
	# the pure approval
	let entry = {ref: "r/a:1@sha256:5d6f9f38a065c1c001656b4e667f875145a3179c92af0bd07f6f414c75788598", digest: "sha256:5d6f9f38a065c1c001656b4e667f875145a3179c92af0bd07f6f414c75788598", major: "18"}
	let ask = {|base: string| (^$nu.current-exe --no-config-file -c $"use ($engine_dir | path join tenant.nu); print \(tenant approved-database-base ($base) [($entry | to nuon)] | to json --raw\)" | complete).stdout | str trim | from json }
	assert equal (do $ask "{ref: 'tenant/own:2@sha256:5d6f9f38a065c1c001656b4e667f875145a3179c92af0bd07f6f414c75788598', name: base}") $entry "the approved digest is the entry, whatever string the tenant named it by"
	assert equal (do $ask "{ref: 'r/a:1@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa', name: base}") null "an unapproved digest"
	assert equal (do $ask "null") null "a stage that does more than copy SQL"
	let w = (tenant-world)
	# the approved base is copied by the engine's own ref to the tenant's path, and read back at its digest
	let r = (tenant-release $w)
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	let crane = (open --raw ($w.dir | path join crane.log))
	assert ($crane =~ $"copy --insecure bonitao/mecha-database:0.36.1@sha256:5d6f9f38a065c1c001656b4e667f875145a3179c92af0bd07f6f414c75788598 127\\.0\\.0\\.1:\\d+/($tenant_ns)/game-database-base:18") $crane
	assert ($crane =~ $"digest --insecure 127\\.0\\.0\\.1:\\d+/($tenant_ns)/game-database-base:18") $crane
	rm -rf $w.dir
	# a base that is not approved
	let w = (tenant-world)
	"bonitao/mecha-database:9.9.9@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" | save -f ($w.dir | path join base_ref)
	let r = (tenant-release $w)
	assert ($r.exit_code != 0) "an unapproved base was not refused"
	assert (has $r.stderr "which the engine does not approve") $r.stderr
	assert equal (writes $w) []
	assert (not ($w.dir | path join docker.log | path exists) or not (open --raw ($w.dir | path join docker.log) | str contains "buildx bake")) "something was built"
	rm -rf $w.dir
	# a database stage that does more than copy SQL
	let w = (tenant-world)
	"RUN apt-get install evil\n" | save --append ($w.app | path join Dockerfile.database)
	let r = (tenant-release $w)
	assert ($r.exit_code != 0) "a stage with a RUN was not refused"
	assert (has $r.stderr "does more than copy SQL") $r.stderr
	assert equal (writes $w) []
	rm -rf $w.dir
	# a copy that does not read back at the approved digest
	let w = (tenant-world)
	"sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" | save -f ($w.dir | path join crane_digest)
	let r = (tenant-release $w)
	assert ($r.exit_code != 0) "a base that reads back at another digest was not refused"
	assert (has $r.stderr "not the approved") $r.stderr
	rm -rf $w.dir
}

def test_a_tenants_workload_never_runs_as_the_account_of_a_cluster_already_in_its_namespace [] {
	print "test a workload that runs as the service account of a Cluster the namespace already holds (an older database whose name does not end in -db) is refused, from a live read of the namespace's Clusters..."
	let w = (tenant-world)
	"older-store\n" | save -f ($w.state | path join live_clusters)
	own-manifests $w $"[{apiVersion: \"apps/v1\", kind: \"Deployment\", metadata: {name: \"game-crud\", namespace: \"($tenant_ns)\"}, spec: template: spec: {serviceAccountName: \"older-store\", containers: [{name: \"crud\", image: \"127.0.0.1:5000/($tenant_ns)/game-crud:release@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\"}]}}]"
	let r = (tenant-release $w)
	assert ($r.exit_code != 0) "a workload as an older Cluster's account was not refused"
	assert (has $r.stderr "runs as the service account older-store, which a database's cluster owns") $r.stderr
	assert equal (writes $w) []
	rm -rf $w.dir
	# the namespace's Clusters are read with kubectl, as the publisher, before anything is written
	let w = (tenant-world)
	let ok = (tenant-release $w)
	assert equal $ok.exit_code 0 $"($ok.stdout)\n($ok.stderr)"
	assert ((calls-by $w publisher.kubeconfig) | any {|c| $c =~ "get clusters.postgresql.cnpg.io -n" }) "the publisher did not list the namespace's Clusters"
	rm -rf $w.dir
}

def test_a_tenants_workload_never_reads_a_secret_the_admission_policy_would_refuse [] {
	print "test a workload that reads a Secret whose name ends in a guarded suffix (<anything>-superuser, <anything>-db-postgres) is refused by the engine's check as the admission policy refuses it, by env, envFrom, a secret volume or a projected one..."
	for ref in [
		{at: "env: [{name: \"PW\", valueFrom: {secretKeyRef: {name: \"stripe-superuser\", key: \"p\"}}}]", name: "stripe-superuser"}
		{at: "envFrom: [{secretRef: {name: \"other-db-postgres\"}}]", name: "other-db-postgres"}
	] {
		let w = (tenant-world)
		own-manifests $w $"[{apiVersion: \"apps/v1\", kind: \"Deployment\", metadata: {name: \"game-crud\", namespace: \"($tenant_ns)\"}, spec: template: spec: {containers: [{name: \"crud\", image: \"127.0.0.1:5000/($tenant_ns)/game-crud:release@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\", ($ref.at)}]}}]"
		let r = (tenant-release $w)
		assert ($r.exit_code != 0) $"($ref.name) was not refused"
		assert (has $r.stderr $"reads the secret\(s\) ($ref.name)") $r.stderr
		assert equal (writes $w) []
		rm -rf $w.dir
	}
}

def test_a_tenants_workload_never_reads_the_superuser_secret_a_live_cluster_names [] {
	print "test a workload that reads the Secret a Cluster already in the namespace names as its superuserSecret (a legacy Cluster keeps that login) is refused, with no Cluster in the release, from a live read..."
	let w = (tenant-world)
	"older-store=older-root-secret\n" | save -f ($w.state | path join live_clusters)
	own-manifests $w $"[{apiVersion: \"apps/v1\", kind: \"Deployment\", metadata: {name: \"game-crud\", namespace: \"($tenant_ns)\"}, spec: template: spec: {containers: [{name: \"crud\", image: \"127.0.0.1:5000/($tenant_ns)/game-crud:release@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\", env: [{name: \"PW\", valueFrom: {secretKeyRef: {name: \"older-root-secret\", key: \"password\"}}}]}]}}]"
	let r = (tenant-release $w)
	assert ($r.exit_code != 0) "a workload that reads a live Cluster's superuser Secret was not refused"
	assert (has $r.stderr "reads the secret(s) older-root-secret") $r.stderr
	assert equal (writes $w) []
	rm -rf $w.dir
}

def test_a_legacy_cluster_with_the_superuser_on_is_taken_off_it_before_the_release_writes [] {
	print "test a live Cluster the release renders again that still has the superuser on is patched, with the rendered spec and no superuserSecret, by the publisher, judged by the server first and before anything is applied (PRONTO-2260)..."
	let patches = {|w| calls-by $w publisher.kubeconfig | enumerate | where {|c| $c.item =~ "^patch cluster.postgresql.cnpg.io/game-db " } }
	let real = {|w| do $patches $w | where {|c| not ($c.item | str contains "--dry-run") } }
	let applied = {|w| calls-by $w publisher.kubeconfig | enumerate | where {|c| $c.item =~ "^apply " and not ($c.item | str contains "--dry-run") } }
	# live_clusters is the fake's `name[=superuserSecret][;su][;uid26]`; patched is how many Clusters the engine patched (a dry run and the patch itself)
	let rows = [
		{why: "a superuserSecret the release does not write", live: "game-db=game-db-postgres", patched: 1}
		{why: "the legacy Cluster as upstream made it: superuser on and its superuserSecret", live: "game-db=game-db-postgres;su", patched: 1}
		{why: "enableSuperuserAccess true and no superuserSecret", live: "game-db;su", patched: 1}
		{why: "postgresUID 26, which a patch of the two superuser fields alone would leave", live: "game-db=game-db-postgres;su;uid26", patched: 1}
		{why: "a Cluster already off the superuser", live: "game-db", patched: 0}
		{why: "no Cluster yet", live: "", patched: 0}
	]
	for row in $rows {
		let w = (tenant-world)
		$"($row.live)\n" | save -f ($w.state | path join live_clusters)
		let r = (tenant-release $w)
		assert equal $r.exit_code 0 $"($row.why): ($r.stdout)\n($r.stderr)"
		let p = (do $patches $w)
		assert equal ($p | length) ($row.patched * 2) $"($row.why): the Cluster was patched ($p | length) times, a dry run and the patch itself expected"
		if $row.patched > 0 {
			# the server judges the patch first, then it is made: both the rendered Cluster's spec, with no superuserSecret, in the tenant's namespace
			assert (($p | first).item | str contains "--dry-run=server") $"($row.why): the first patch is not a server dry run"
			assert (not (($p | last).item | str contains "--dry-run")) $"($row.why): the last patch is a dry run"
			for c in $p {
				assert ($c.item | str contains $"-n ($tenant_ns)") $"($row.why): the patch is not in the tenant's namespace"
				assert ($c.item | str contains '"enableSuperuserAccess":false') $"($row.why): the patch does not turn the superuser off"
				assert ($c.item | str contains '"superuserSecret":null') $"($row.why): the patch does not drop the superuserSecret"
				assert ($c.item | str contains '"postgresUID":999') $"($row.why): the patch is not the rendered Cluster, which says uid 999"
				assert ($c.item | str contains '"imageName":') $"($row.why): the patch is not the rendered Cluster, which names its approved image"
			}
			assert ((do $applied $w | first).index > (do $real $w | first).index) $"($row.why): something was applied before the Cluster was migrated"
			assert (has $r.stdout "the database cluster game-db is off the postgres superuser") $r.stdout
		}
		# the Clusters are read once, at check time: the patch goes by that read (a second read could name another Cluster)
		let reads = (calls-by $w publisher.kubeconfig | where {|c| $c =~ "^get clusters.postgresql.cnpg.io" })
		assert equal ($reads | length) 1 $"($row.why): the namespace's Clusters were read ($reads | length) times"
		rm -rf $w.dir
	}
	# PRONTO-2066: a live Cluster owned by the postgres superuser (Studio's legacy tenant Clusters) is refused before the superuser's password is taken away: no patch, nothing written
	for live in ["game-db=game-db-postgres;su;owner=postgres" "game-db;owner=postgres" "game-db;owner=other"] {
		let w = (tenant-world)
		$"($live)\n" | save -f ($w.state | path join live_clusters)
		let r = (tenant-release $w)
		assert ($r.exit_code != 0) $"($live): a live Cluster of another owner was not refused"
		assert (has $r.stderr "PRONTO-2066") $r.stderr
		assert (has $r.stderr "Migrate the owner first") $r.stderr
		assert (has $r.stderr "game-db is owned by") $r.stderr
		assert equal (calls-by $w publisher.kubeconfig | where {|c| $c =~ "^patch " }) [] $"($live): a patch was made"
		assert equal (writes $w) [] $"($live): the release wrote"
		rm -rf $w.dir
	}
	# a Cluster the release does not render is the tenant's older database: kept as it is, its Secret still guarded
	let w = (tenant-world)
	"older-store=game-db-app\n" | save -f ($w.state | path join live_clusters)
	let r = (tenant-release $w)
	assert ($r.exit_code != 0) "a Secret of a Cluster the release does not migrate was not refused"
	assert (not ((calls-by $w publisher.kubeconfig) | any {|c| $c =~ "^patch cluster" })) "a Cluster outside the release was patched"
	assert equal (writes $w) []
	rm -rf $w.dir
	# the Secret of a Cluster the release migrates stays held back from its workloads, the login being gone only when the operator has acted: refused before the patch
	let w = (tenant-world)
	"game-db=game-db-app\n" | save -f ($w.state | path join live_clusters)
	let r = (tenant-release $w)
	assert ($r.exit_code != 0) "a workload that reads the Secret of a Cluster being migrated was not refused"
	assert (has $r.stderr "reads the secret(s) game-db-app") $r.stderr
	assert (not ((calls-by $w publisher.kubeconfig) | any {|c| $c =~ "^patch cluster" })) "a Cluster was patched by a release the check refused"
	assert equal (writes $w) []
	rm -rf $w.dir
	# a patch the server refuses (the policy's word on the rendered spec: uid 26 would be refused here) stops the release before it writes anything
	let w = (tenant-world)
	"game-db=game-db-postgres;su\n" | save -f ($w.state | path join live_clusters)
	"" | save -f ($w.state | path join patch_fail)
	let r = (tenant-release $w)
	assert ($r.exit_code != 0) "a refused migration did not stop the release"
	assert (has $r.stderr "taking the database cluster game-db off the postgres superuser failed") $r.stderr
	assert equal (writes $w) []
	rm -rf $w.dir
	# a release that fails after the migration says that the Cluster stays off the superuser, and that a Job that connects as postgres cannot log in again
	let w = (tenant-world)
	"game-db=game-db-postgres;su\n" | save -f ($w.state | path join live_clusters)
	"" | save -f ($w.state | path join job_fail)
	let r = (tenant-release $w)
	assert ($r.exit_code != 0) "a release whose Job failed did not fail"
	assert (has $r.stderr "stay off the postgres superuser") $r.stderr
	assert (has $r.stderr "publish again") $r.stderr
	rm -rf $w.dir
}

def test_a_migrating_clusters_secret_is_written_by_the_release_but_never_read_by_its_workloads [] {
	print "test the Secret of a Cluster the release migrates off the superuser lifts the ExternalSecret-write guard alone: a workload or a template source that reads it is still refused (PRONTO-2260)..."
	let w = (tenant-world)
	let es = '{apiVersion: external-secrets.io/v1beta1, kind: ExternalSecret, metadata: {name: legacy-su, namespace: ns}, spec: {target: {creationPolicy: Owner}}}'
	let dep = '{apiVersion: apps/v1, kind: Deployment, metadata: {name: d, namespace: ns}, spec: {template: {spec: {containers: [{name: c, image: "127.0.0.1:5000/ns/x:1", env: [{name: P, valueFrom: {secretKeyRef: {name: legacy-su, key: password}}}]}]}}}}'
	let tpl = '{apiVersion: external-secrets.io/v1beta1, kind: ExternalSecret, metadata: {name: other, namespace: ns}, spec: {target: {creationPolicy: Owner, template: {templateFrom: [{secret: {name: legacy-su}}]}}}}'
	let kinds = "[external-secrets.io/v1beta1/ExternalSecret apps/v1/Deployment]"
	let rows = [
		{why: "an ExternalSecret writes it, not lifted", object: $es, lifted: "[]", refused: "writes a Secret that holds a database's superuser password"}
		{why: "an ExternalSecret writes it, lifted", object: $es, lifted: "[legacy-su]", refused: null}
		{why: "a Deployment reads it, lifted", object: $dep, lifted: "[legacy-su]", refused: "reads the secret(s) legacy-su"}
		{why: "an ExternalSecret takes it as a template source, lifted", object: $tpl, lifted: "[legacy-su]", refused: "takes the secret(s) legacy-su as a template source"}
	]
	for row in $rows {
		let r = (in-world $w -c $"use ($engine_dir | path join tenant.nu); tenant check-objects [($row.object)] {namespace: ns, name: app} ($kinds) [] [legacy-su] ($row.lifted)")
		if $row.refused == null {
			assert equal $r.exit_code 0 $"($row.why): refused: ($r.stderr)"
		} else {
			assert ($r.exit_code != 0) $"($row.why): not refused"
			assert (has $r.stderr $row.refused) $"($row.why): ($r.stderr)"
		}
	}
	rm -rf $w.dir
}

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

def test_a_tenants_release_with_a_syntax_directive_is_refused_before_it_builds [] {
	print "test a tenant's release whose Dockerfile has a `# syntax=` directive is refused before anything is built or written (PRONTO-1945)..."
	let w = (tenant-world)
	let df = ($w.app | path join Dockerfile.database)
	$"# syntax=evil/frontend\n(open --raw $df)" | save -f $df
	let r = (tenant-release $w)
	assert ($r.exit_code != 0) "a syntax directive was not refused"
	assert (has $r.stderr "`# syntax=` directive") $r.stderr
	assert (not ((open --raw ($w.dir | path join docker.log)) | str contains "buildx bake")) "it built"
	assert equal (writes $w) []
	rm -rf $w.dir
}

def test_a_tenants_cache_mounts_are_its_namespaces_own_and_its_frontend_is_the_built_in_one [] {
	print "test a tenant's Dockerfile has each cache mount's id made <namespace>/<its id, or its target when it names none>, in every flag of a RUN and across continuation lines, and a variable in a mount flag, a quoted one, a `# syntax=` directive and a --mount with no = are refused (PRONTO-1945)..."
	let ns = "studio-owner-game-1a2b3c4d"
	# an id, no id, a target spelled dst, other fields kept, a bind mount left as it is
	let one = ("FROM base\nRUN --mount=type=cache,target=/root/.npm,id=npm,sharing=locked npm ci\n" | tenant stage-dockerfile $ns)
	assert equal $one $"FROM base\nRUN --mount=type=cache,target=/root/.npm,sharing=locked,id=($ns)/npm npm ci\n"
	let none = ("RUN --mount=type=cache,target=/root/.cache/go-build go build\n" | tenant stage-dockerfile $ns)
	assert equal $none $"RUN --mount=type=cache,target=/root/.cache/go-build,id=($ns)//root/.cache/go-build go build\n"
	let dst = ("RUN --mount=type=cache,dst=/var/cache/apt apt-get update\n" | tenant stage-dockerfile $ns)
	assert equal $dst $"RUN --mount=type=cache,dst=/var/cache/apt,id=($ns)//var/cache/apt apt-get update\n"
	let bind = ("RUN --mount=type=bind,source=a,target=/b cat /b\n" | tenant stage-dockerfile $ns)
	assert equal $bind "RUN --mount=type=bind,source=a,target=/b cat /b\n"
	# several flags on one RUN, on continuation lines, one a prefix of another
	let many = ("RUN --mount=type=cache,target=/a \\\n    --mount=type=cache,target=/a,sharing=private \\\n    --mount=type=bind,source=s,target=/s \\\n    make\n" | tenant stage-dockerfile $ns)
	assert equal $many $"RUN --mount=type=cache,target=/a,id=($ns)//a \\\n    --mount=type=cache,target=/a,sharing=private,id=($ns)//a \\\n    --mount=type=bind,source=s,target=/s \\\n    make\n"
	# two tenants' same target are two ids
	let other = ("RUN --mount=type=cache,target=/root/.npm npm ci\n" | tenant stage-dockerfile "studio-other-game-0")
	assert (($other | str contains "id=studio-other-game-0//root/.npm") and not ($other | str contains $ns))
	# buildkit reads a flag, a key and a type in any case: all of them are rewritten
	let upper = ("RUN --MOUNT=TYPE=CACHE,TARGET=/a npm ci\n" | tenant stage-dockerfile $ns)
	assert equal $upper $"RUN --mount=type=cache,target=/a,id=($ns)//a npm ci\n" "an upper-case flag, key and type"
	let mixed = ("RUN --mount=type=Cache,target=/a,ID=x,Sharing=locked npm ci\n" | tenant stage-dockerfile $ns)
	assert equal $mixed $"RUN --mount=type=cache,target=/a,sharing=locked,id=($ns)/x npm ci\n" "a mixed-case type and keys"
	# the official frontend's directive is dropped, a BOM with it; the built-in frontend builds the rest
	assert equal ("# syntax=docker/dockerfile:1\nFROM base\n" | tenant stage-dockerfile $ns) "FROM base\n"
	assert equal ("\u{FEFF}# syntax=docker/dockerfile:1.7@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\nFROM base\n" | tenant stage-dockerfile $ns) "FROM base\n"
	assert equal ("\u{FEFF}FROM base\n" | tenant stage-dockerfile $ns) "FROM base\n" "a BOM is not written back"
	# literal content is preserved byte for byte: a heredoc body, a comment, a command's arguments and another instruction's text are no mount flags
	let heredoc = "FROM base\nCOPY <<EOF /doc.md\nRun it with --mount=type=cache,target=/cache\nand a standalone --mount here\n# syntax=evil/frontend\nEOF\nRUN echo --mount=type=cache,target=/x\n# RUN --mount=type=cache,target=/y\nLABEL note=\"--mount=type=cache,target=/z\"\n"
	assert equal ($heredoc | tenant stage-dockerfile $ns) $heredoc "a heredoc body, a comment, a RUN's arguments and a LABEL are left as they are"
	let run_heredoc = "RUN --mount=type=cache,target=/a <<EOF\nmake --mount=type=cache,target=/b\nEOF\n"
	assert equal ($run_heredoc | tenant stage-dockerfile $ns) $"RUN --mount=type=cache,target=/a,id=($ns)//a <<EOF\nmake --mount=type=cache,target=/b\nEOF\n" "a RUN's flags are rewritten, its heredoc body is not"
	# a `# syntax=` that is no leading directive is a comment to buildkit and is left as it is
	assert equal ("FROM base\n# syntax=evil/frontend\nRUN true\n" | tenant stage-dockerfile $ns) "FROM base\n# syntax=evil/frontend\nRUN true\n"
	# two targets are two ids
	let two = ("RUN --mount=type=cache,target=/a/b true\nRUN --mount=type=cache,target=/a_b true\n" | tenant stage-dockerfile $ns)
	assert equal $two $"RUN --mount=type=cache,target=/a/b,id=($ns)//a/b true\nRUN --mount=type=cache,target=/a_b,id=($ns)//a_b true\n"
	# ONBUILD RUN is a RUN
	assert equal ("ONBUILD RUN --mount=type=cache,target=/a true\n" | tenant stage-dockerfile $ns) $"ONBUILD RUN --mount=type=cache,target=/a,id=($ns)//a true\n"
	# the reviewer's probes (pp#589): an instruction keyword in any case, a flag scan buildkit's continuation rules do not stop early, a heredoc only where buildkit opens one
	let lower = ("run --mount=type=cache,target=/a,id=victim true\n" | tenant stage-dockerfile $ns)
	assert equal $lower $"run --mount=type=cache,target=/a,id=($ns)/victim true\n" "a lower-case run"
	assert equal ("Run --mount=type=cache,target=/a,id=victim true\n" | tenant stage-dockerfile $ns) $"Run --mount=type=cache,target=/a,id=($ns)/victim true\n" "a mixed-case Run"
	assert equal ("onbuild run --mount=type=cache,target=/a true\n" | tenant stage-dockerfile $ns) $"onbuild run --mount=type=cache,target=/a,id=($ns)//a true\n" "a lower-case onbuild run"
	# a backslash with spaces after it, and a comment or a blank line in a continuation, do not end the flags
	let spaced = ("RUN --mount=type=cache,target=/a \\  \n --mount=type=cache,target=/b,id=victim true\n" | tenant stage-dockerfile $ns)
	assert equal $spaced $"RUN --mount=type=cache,target=/a,id=($ns)//a \\  \n --mount=type=cache,target=/b,id=($ns)/victim true\n" "a backslash and spaces"
	let commented = ("RUN --mount=type=cache,target=/a \\\n# c\n --mount=type=cache,target=/b,id=victim true\n" | tenant stage-dockerfile $ns)
	assert equal $commented $"RUN --mount=type=cache,target=/a,id=($ns)//a \\\n# c\n --mount=type=cache,target=/b,id=($ns)/victim true\n" "a comment in a continuation"
	let blanked = ("RUN --mount=type=cache,target=/a \\\n\n --mount=type=cache,target=/b,id=victim true\n" | tenant stage-dockerfile $ns)
	assert equal $blanked $"RUN --mount=type=cache,target=/a,id=($ns)//a \\\n\n --mount=type=cache,target=/b,id=($ns)/victim true\n" "a blank line in a continuation"
	# a heredoc is opened by RUN, COPY and ADD, by a word that begins with <<: a LABEL's quoted <<EOF or `a<<EOF` opens none, so the mount after it is a flag
	let label = ("FROM b\nLABEL x=\"<<EOF\"\nRUN --mount=type=cache,target=/a,id=victim true\nEOF\n" | tenant stage-dockerfile $ns)
	assert equal $label $"FROM b\nLABEL x=\"<<EOF\"\nRUN --mount=type=cache,target=/a,id=($ns)/victim true\nEOF\n" "a LABEL opens no heredoc"
	let glued = (try { "FROM b\nRUN echo a<<EOF\nRUN --mount=type=cache,target=/a,id=victim true\nEOF\n" | tenant stage-dockerfile $ns; "admitted" } catch {|e| $e.msg })
	assert (($glued != "admitted") and ($glued | str contains "not a plain heredoc word")) $"a<<EOF is an ambiguous word and is refused: ($glued)"
	# a terminator is exact, and with <<- only leading tabs are dropped: an indented EOF does not close a plain <<EOF
	let indented = ("FROM b\nRUN <<EOF\n  EOF\nRUN --mount=type=cache,target=/x true\nEOF\nRUN --mount=type=cache,target=/y true\n" | tenant stage-dockerfile $ns)
	assert equal $indented $"FROM b\nRUN <<EOF\n  EOF\nRUN --mount=type=cache,target=/x true\nEOF\nRUN --mount=type=cache,target=/y,id=($ns)//y true\n" "an indented EOF does not end a plain heredoc"
	let dashed = ("FROM b\nRUN <<-EOT\n\techo hi\n\tEOT\nRUN --mount=type=cache,target=/a true\n" | tenant stage-dockerfile $ns)
	assert equal $dashed $"FROM b\nRUN <<-EOT\n\techo hi\n\tEOT\nRUN --mount=type=cache,target=/a,id=($ns)//a true\n" "<<- drops leading tabs of its terminator"
	# an exec-form RUN, a continued command with no flags and a RUN with no trailing newline are left or rewritten as they should be
	assert equal ("FROM b\nRUN [\"sh\",\"-c\",\"--mount=x\"]\n" | tenant stage-dockerfile $ns) "FROM b\nRUN [\"sh\",\"-c\",\"--mount=x\"]\n"
	assert equal ("FROM b\nRUN apt-get update && \\\n    apt-get install -y x\n" | tenant stage-dockerfile $ns) "FROM b\nRUN apt-get update && \\\n    apt-get install -y x\n"
	assert equal ("FROM b\nRUN --mount=type=cache,target=/a true" | tenant stage-dockerfile $ns) $"FROM b\nRUN --mount=type=cache,target=/a,id=($ns)//a true"
	# a quoted multiword heredoc name is not a plain heredoc word: refused (the name allowlist), never guessed
	for text in ["FROM b\nCOPY <<'END DOC' /doc\nEND\nRUN --mount=type=cache,target=/cache true\nEND DOC\n" "FROM b\nRUN <<\"A B\"\nA\nRUN --mount=type=cache,target=/c true\nA B\n"] {
		let r = (try { $text | tenant stage-dockerfile $ns; "admitted" } catch {|e| $e.msg })
		assert (($r != "admitted") and ($r | str contains "not a plain heredoc word")) $"a multiword name: ($r)"
	}
	let comment_flag = ("FROM b\nRUN --mount=type=cache,target=/a \\\n# --mount is optional\n echo ok\n" | tenant stage-dockerfile $ns)
	assert equal $comment_flag $"FROM b\nRUN --mount=type=cache,target=/a,id=($ns)//a \\\n# --mount is optional\n echo ok\n" "a standalone --mount in a continuation comment is skipped, as buildkit skips it"
	let comment_eq = ("RUN --mount=type=cache,target=/a \\\n# --mount=type=cache,target=/b,id=x\n --mount=type=cache,target=/c true\n" | tenant stage-dockerfile $ns)
	assert equal $comment_eq $"RUN --mount=type=cache,target=/a,id=($ns)//a \\\n# --mount=type=cache,target=/b,id=x\n --mount=type=cache,target=/c,id=($ns)//c true\n" "a mount in a continuation comment is not rewritten"
	# a directive an earlier strip leaves at the head is read on the final bytes: a BOM that was internal until the official line went
	for text in ["# syntax=docker/dockerfile:1\n\u{FEFF}# syntax=evil/frontend\nFROM base\n" "// syntax=docker/dockerfile:1\n\u{FEFF}# syntax=evil/frontend\nFROM base\n"] {
		let r = (try { $text | tenant stage-dockerfile $ns; "admitted" } catch {|e| $e.msg })
		assert (($r != "admitted") and ($r | str contains "`# syntax=` directive")) $"a BOM-prefixed directive under an approved one: ($r)"
	}
	# Opus review of pp#594: the engine's placeholders are reserved, and a heredoc word is read as buildkit reads it or refused
	for row in [
		{why: "the comment placeholder smuggles a mount out of a comment", text: "FROM b\nRUN --mount=type=tmpfs,target=/__TENANT_COMMENT_0__ \\\n#x --mount=type=cache,target=/y,id=victim echo #\n true\n", says: "a word the engine's staging keeps for itself"}
		{why: "the mount placeholder", text: "FROM b\nRUN --mount=type=bind,target=/__TENANT_MOUNT_0__ --mount=type=cache,target=/a,id=victim true\n", says: "a word the engine's staging keeps for itself"}
		{why: "a heredoc word split by a continuation (buildkit reads the name #AB)", text: "FROM b\nRUN cat <<#A\\\nB\n#AB\nRUN --mount=type=cache,target=/x,id=../victim true\n#A\n", says: "`<<` in a RUN, COPY or ADD with a continuation line"}
		{why: "a heredoc name with a backslash (buildkit reads #EOF)", text: "FROM b\nRUN cat <<#E\\OF\n#EOF\nRUN --mount=type=cache,target=/x,id=../victim true\n#E\\OF\n", says: "not a plain heredoc word"}
		{why: "a word joined to the next line's << (buildkit reads a<<#X, no heredoc)", text: "FROM b\nRUN echo a\\\n<<#X\nRUN --mount=type=cache,target=/x,id=../victim true\n#X\n", says: "`<<` in a RUN, COPY or ADD with a continuation line"}
		{why: "a file descriptor before <<, which buildkit reads as a heredoc, hiding a second heredoc", text: "FROM b\nRUN cat 3<<#E\nRUN cat <<#Y\n#E\nRUN --mount=type=cache,target=/x,id=../victim true\n#Y\n", says: "not a plain heredoc word"}
		{why: "a heredoc with a continuation in a COPY", text: "FROM b\nCOPY <<EOF \\\n  /x\nhello\nEOF\n", says: "`<<` in a RUN, COPY or ADD with a continuation line"}
		{why: "a < and a < joined across a continuation", text: "FROM b\nRUN cat <\\\n<#A\n#A\n", says: "`<<` in a RUN, COPY or ADD with a continuation line"}
		{why: "a quoted name joined across a continuation", text: "FROM b\nRUN cat <<'A\\\nB'\nAB\nRUN --mount=type=cache,target=/x,id=../v true\n", says: "`<<` in a RUN, COPY or ADD with a continuation line"}
		{why: "a mixed-quote heredoc name", text: "FROM b\nRUN cat <<'#E\"F'\n#E\"F\nRUN --mount=type=cache,target=/x,id=../victim true\n#EF\n", says: "not a plain heredoc word"}
		{why: "a dollar sign in a heredoc name", text: "FROM b\nRUN cat <<#E$X\n#E\nRUN --mount=type=cache,target=/x,id=../victim true\n#E$X\n", says: "not a plain heredoc word"}
		{why: "a heredoc in an ONBUILD", text: "FROM b\nONBUILD RUN cat <<#Y\nRUN --mount=type=cache,target=/x,id=../victim true\n#Y\n", says: "`<<` in an ONBUILD instruction"}
		{why: "a plain heredoc in an ONBUILD", text: "FROM b\nONBUILD RUN cat <<EOF\nhi\nEOF\n", says: "`<<` in an ONBUILD instruction"}
		{why: "a continuation ended by a form feed", text: "FROM b\nRUN echo hi \\\u{0C}\nRUN --mount=type=cache,target=/x,id=../victim true\n", says: "control character"}
		{why: "a continuation ended by a no-break space", text: "FROM b\nRUN echo hi \\\u{A0}\nRUN --mount=type=cache,target=/x,id=../victim true\n", says: "non-ASCII white space"}
		{why: "a heredoc terminator with two carriage returns", text: "FROM b\nRUN cat <<Y\nY\r\r\nRUN --mount=type=cache,target=/x,id=../victim true\nY\n", says: "carriage return"}
		{why: "a lone carriage return", text: "FROM b\rRUN true\n", says: "carriage return"}
		{why: "a vertical tab", text: "FROM b\nRUN echo\u{0B}hi\n", says: "control character"}
		{why: "an ideographic space", text: "FROM b\nRUN echo\u{3000}hi\n", says: "non-ASCII white space"}
		{why: "a here-string", text: "FROM b\nRUN cat <<<#Y\nRUN --mount=type=cache,target=/x,id=../victim true\n#Y\n", says: "not a plain heredoc word"}
		{why: "a frontend directive after a shebang and a BOM", text: "#!x\n\u{FEFF}# syntax=evil/f\nFROM b\n", says: "`# syntax=` directive"}
		{why: "an approved directive, then a JSON frontend", text: "# syntax=docker/dockerfile:1\n{\"syntax\":\"evil/f\"}\n", says: "is JSON"}
	] {
		let r = (try { $row.text | tenant stage-dockerfile $ns; "admitted" } catch {|e| $e.msg })
		assert (($r != "admitted") and ($r | str contains $row.says)) $"($row.why): ($r)"
	}
	let fd = ("FROM b\nRUN cat 3<<E\nRUN cat <<-Y\nE\nRUN --mount=type=cache,target=/x true\n" | tenant stage-dockerfile $ns)
	assert equal $fd $"FROM b\nRUN cat 3<<E\nRUN cat <<-Y\nE\nRUN --mount=type=cache,target=/x,id=($ns)//x true\n" "an fd-prefixed heredoc has a body, which is content; what follows it is an instruction again"
	let ordinary = "# syntax=docker/dockerfile:1\nFROM node:22 AS build\nWORKDIR /app\nCOPY package.json ./\nRUN --mount=type=cache,target=/root/.npm \\\n    npm ci\nCOPY <<EOF /etc/x.conf\nhello\nEOF\nRUN <<-EOT\n\techo hi\n\tEOT\nRUN apt-get update && \\\n    # comment\n    apt-get install -y curl\n"
	assert equal ($ordinary | tenant stage-dockerfile $ns) $"FROM node:22 AS build\nWORKDIR /app\nCOPY package.json ./\nRUN --mount=type=cache,target=/root/.npm,id=($ns)//root/.npm \\\n    npm ci\nCOPY <<EOF /etc/x.conf\nhello\nEOF\nRUN <<-EOT\n\techo hi\n\tEOT\nRUN apt-get update && \\\n    # comment\n    apt-get install -y curl\n" "an ordinary Dockerfile: the official directive dropped, the mount rewritten, the heredocs and the continued commands as they were"
	# the plain forms still pass: <<EOF, <<-EOT, <<'EOT', <<"EOT", and a quoted << in a command
	for form in ["<<EOF" "<<-EOF" "<<'EOF'" "<<-'EOT'" "<<\"EOF\"" "2<<E_1"] {
		let text = $"FROM b\nRUN cat ($form) > /x\nhello\nEOF\nEOT\nE_1\nRUN --mount=type=cache,target=/a true\n"
		let got = (try { $text | tenant stage-dockerfile $ns } catch {|e| $"REFUSED: ($e.msg)" })
		assert (not ($got | str starts-with "REFUSED")) $"($form) was refused: ($got)"
	}
	let crlf = ("FROM b\r\nRUN cat <<EOF\r\nhi\r\nEOF\r\nRUN --mount=type=cache,target=/a true\r\n" | tenant stage-dockerfile $ns)
	assert ($crlf | str contains $"id=($ns)//a") "a CRLF Dockerfile is staged"
	assert equal ("FROM b\nRUN echo \"<<#Y\"\nRUN --mount=type=cache,target=/x true\n" | tenant stage-dockerfile $ns) $"FROM b\nRUN echo \"<<#Y\"\nRUN --mount=type=cache,target=/x,id=($ns)//x true\n" "a quoted << is no heredoc word"
	# a Dockerfile with no cache mount is left as it is
	assert equal ("FROM base\nRUN echo hi\n" | tenant stage-dockerfile $ns) "FROM base\nRUN echo hi\n"
	for row in [
		{why: "a variable in the id", text: "RUN --mount=type=cache,target=/a,id=$ID x\n", says: "names a variable"}
		{why: "a variable in the target", text: "RUN --mount=type=cache,target=${T} x\n", says: "names a variable"}
		{why: "a quoted flag", text: "RUN --mount=type=cache,target=\"/a\" x\n", says: "with a quote or an escape character"}
		{why: "a cache mount with no target", text: "RUN --mount=type=cache,id=x y\n", says: "names no target"}
		{why: "a syntax directive", text: "# syntax=ghcr.io/evil/frontend:1\nFROM base\n", says: "`# syntax=` directive"}
		{why: "a syntax directive with spaces", text: "#  syntax = evil/frontend\nFROM base\n", says: "`# syntax=` directive"}
		{why: "a mount flag with a space", text: "RUN --mount type=cache,target=/a x\n", says: "--mount without"}
		{why: "a lower-case run with a --mount that has no =", text: "run --mount type=cache,target=/a true\n", says: "--mount without"}
		{why: "a mount that repeats type (buildkit takes the last)", text: "RUN --mount=type=bind,type=cache,target=/a,id=victim true\n", says: "repeats type"}
		{why: "a mount that repeats id", text: "RUN --mount=type=cache,target=/a,id=x,id=y true\n", says: "repeats id"}
		{why: "a mount that repeats its target", text: "RUN --mount=type=cache,target=/a,target=/b true\n", says: "repeats target"}
		{why: "a mount that names target and dst", text: "RUN --mount=type=cache,target=/a,dst=/b true\n", says: "repeats target"}
		{why: "a syntax directive after a BOM", text: "\u{FEFF}# syntax=evil/frontend\nFROM base\n", says: "`# syntax=` directive"}
		{why: "a // syntax directive", text: "//syntax=evil/frontend\nFROM base\n", says: "`# syntax=` directive"}
		{why: "a // syntax directive with spaces", text: "// syntax = evil/frontend\nFROM base\n", says: "`# syntax=` directive"}
		{why: "a syntax directive that names another frontend of docker's", text: "# syntax=docker/dockerfile-upstream:master\nFROM base\n", says: "`# syntax=` directive"}
		{why: "a JSON Dockerfile", text: "{\"syntax\": \"evil/frontend\"}", says: "is JSON"}
		{why: "an approved directive hiding a JSON frontend: the strip leaves JSON at the head of the file", text: "# syntax=docker/dockerfile:1\n{\"syntax\":\"evil/frontend\"}", says: "is JSON"}
		{why: "an approved directive after a shebang hiding a JSON frontend", text: "#!/x\n# syntax=docker/dockerfile:1\n{\"syntax\":\"evil/frontend\"}", says: "is JSON"}
		{why: "an approved directive after a BOM hiding a JSON frontend", text: "\u{FEFF}# syntax=docker/dockerfile:1\n  {\"syntax\":\"evil/frontend\"}", says: "is JSON"}
		{why: "a syntax directive after comments and blank lines at the head", text: "# a comment\n\n// syntax=evil/frontend\nFROM base\n", says: "`# syntax=` directive"}
		{why: "a mount with no = in a RUN's flags", text: "RUN --mount type=cache,target=/a true\n", says: "--mount without"}
		{why: "a JSON Dockerfile after a shebang line, which buildkit drops before it reads the JSON", text: "#!/x\n{\"syntax\":\"evil/frontend\"}", says: "is JSON"}
		{why: "a JSON Dockerfile after a BOM and a shebang line", text: "\u{FEFF}#!/x\n  {\"syntax\":\"evil/frontend\"}", says: "is JSON"}
		{why: "a mount with an escape character, whose continuation line appends a second id", text: "RUN --mount=type=cache,target=/a,\\\nid=x y\n", says: "with a quote or an escape character"}
		{why: "a mount with a backtick", text: "RUN --mount=type=cache,target=/a,`\nid=x y\n", says: "with a quote or an escape character"}
		{why: "an escape directive", text: "# escape=`\nFROM base\n", says: "`escape=` directive"}
		{why: "an id with ..", text: "RUN --mount=type=cache,target=/a,id=../other x\n", says: "with `..` or `/` in it"}
		{why: "an id with a slash", text: "RUN --mount=type=cache,target=/a,id=other/x x\n", says: "with `..` or `/` in it"}
	] {
		let r = (try { $row.text | tenant stage-dockerfile $ns; "admitted" } catch {|e| $e.msg })
		assert (($r | str contains $row.says) and ($r != "admitted")) $"($row.why): ($r)"
	}
}

def test_a_tenants_release_builds_only_the_requested_services_and_what_they_build_from [] {
	print "test a tenant's release reads, stages and bakes only the requested services and their depends_on, service: and target: contexts: an unrelated service with build secrets does not block it (PRONTO-2206)..."
	let ci = {build: {context: ., secrets: [token]}, profiles: [ci]}
	let web = {build: {context: .}}
	let project = {services: {web: $web, ci: $ci}} | to yaml
	let kept = ($project | tenant build-closure [web] | from yaml | get services | columns)
	assert equal $kept [web] "an unrelated CI service is outside the set"
	$project | tenant build-closure [web] | tenant check-build-keys
	let ci_asked = (try { $project | tenant build-closure [web ci] | tenant check-build-keys; "admitted" } catch {|e| $e.msg })
	assert (($ci_asked != "admitted") and ($ci_asked | str contains "secrets")) $"a requested service with a secret is refused: ($ci_asked)"
	# a dependency of a requested service is part of the set, and is validated
	for dep in [
		{why: "depends_on as a list", web: {build: {context: .}, depends_on: [db]}}
		{why: "depends_on as a mapping", web: {build: {context: .}, depends_on: {db: {condition: service_started}}}}
		{why: "a service: context as a mapping", web: {build: {context: ., additional_contexts: {base: "service:db"}}}}
		{why: "a target: context as a list", web: {build: {context: ., additional_contexts: ["base=target:db"]}}}
	] {
		let doc = ({services: {web: $dep.web, db: {build: {context: ., secrets: [token]}}, other: $ci}} | to yaml)
		let closure = ($doc | tenant build-closure [web])
		assert equal ($closure | from yaml | get services | columns | sort) [db web] $"($dep.why): the set"
		let r = (try { $closure | tenant check-build-keys; "admitted" } catch {|e| $e.msg })
		assert (($r != "admitted") and ($r | str contains "secrets")) $"($dep.why): a dependency with a secret is refused: ($r)"
	}
	# the closure is taken after the release tree, which renames service:<x>-served to service:<x>-served-release: the set has the renamed service, and it is validated
	let served = ({services: {web: {build: {context: ., additional_contexts: {s: "service:web-served-release"}}}, "web-served-release": {build: {context: ., secrets: [token]}}, "web-served": {build: {context: .}}, ci: $ci}} | to yaml)
	let served_closure = ($served | tenant build-closure [web])
	assert equal ($served_closure | from yaml | get services | columns | sort) [web web-served-release] "web and the renamed served service"
	let served_r = (try { $served_closure | tenant check-build-keys; "admitted" } catch {|e| $e.msg })
	assert (($served_r != "admitted") and ($served_r | str contains "secrets")) $"a served-release service with a secret is refused: ($served_r)"
	# a service: context in a list, a target: context in a mapping, a depends_on cycle and a missing requested service
	let listed = ({services: {web: {build: {context: ., additional_contexts: ["a=service:db"]}}, db: {build: {context: .}}, ci: $ci}} | to yaml)
	assert equal ($listed | tenant build-closure [web] | from yaml | get services | columns | sort) [db web] "service: in a list"
	let mapped = ({services: {web: {build: {context: ., additional_contexts: {a: "target:db"}}}, db: {build: {context: .}}, ci: $ci}} | to yaml)
	assert equal ($mapped | tenant build-closure [web] | from yaml | get services | columns | sort) [db web] "target: in a mapping"
	let cycle = ({services: {a: {build: {context: .}, depends_on: [b]}, b: {build: {context: .}, depends_on: [a]}, ci: $ci}} | to yaml)
	assert equal ($cycle | tenant build-closure [a] | from yaml | get services | columns | sort) [a b] "a depends_on cycle ends"
	let missing = ({services: {web: $web}} | to yaml)
	assert equal ($missing | tenant build-closure [web nope] | from yaml | get services | columns) [web] "a requested service the project does not have is left to bake to refuse"
	# the keys that name another service at run time only are dropped, so none names a service left out
	let runtime = ({services: {web: {build: {context: .}, network_mode: "service:ci", ipc: "service:ci", pid: "service:ci", volumes_from: [ci], links: [ci], external_links: [ci]}, ci: $ci}} | to yaml | tenant build-closure [web] | from yaml | get services.web)
	assert equal ($runtime | columns) [build] "the run-time-only keys are gone"
	# the closure is transitive
	let chain = ({services: {web: {build: {context: .}, depends_on: [mid]}, mid: {build: {context: ., additional_contexts: {x: "service:leaf"}}}, leaf: {build: {context: .}}, ci: $ci}} | to yaml)
	assert equal ($chain | tenant build-closure [web] | from yaml | get services | columns | sort) [leaf mid web] "web, what it waits for and what that builds from"
}

def test_a_tenants_build_keys_that_reach_past_its_context_are_refused [] {
	print "test a tenant's compose project is refused for cache_from, cache_to, ssh, secrets, network, extra_hosts, entitlements, an inline Dockerfile and a BUILDKIT_SYNTAX argument, and for a docker-image additional context a tag can move; a digest-pinned one, a path and a service context pass (PRONTO-1945)..."
	let pinned = "docker-image://bonitao/mecha-database:0.36.1@sha256:5d6f9f38a065c1c001656b4e667f875145a3179c92af0bd07f6f414c75788598"
	let svc = {|build| {services: {crud: {build: $build}}} | to yaml }
	for row in [
		{why: "cache_from", build: {context: ., cache_from: ["type=registry,ref=evil/cache"]}}
		{why: "cache_to", build: {context: ., cache_to: ["type=registry,ref=evil/cache"]}}
		{why: "ssh", build: {context: ., ssh: [default]}}
		{why: "secrets", build: {context: ., secrets: [token]}}
		{why: "network", build: {context: ., network: host}}
		{why: "extra_hosts", build: {context: ., extra_hosts: ["x:1.2.3.4"]}}
		{why: "entitlements", build: {context: ., entitlements: ["network.host"]}}
		{why: "an inline Dockerfile", build: {context: ., dockerfile_inline: "FROM x\n# syntax=evil\n"}}
		{why: "BUILDKIT_SYNTAX as a mapping", build: {context: ., args: {BUILDKIT_SYNTAX: "evil/frontend"}}}
		{why: "BUILDKIT_SYNTAX as a list", build: {context: ., args: ["BUILDKIT_SYNTAX=evil/frontend"]}}
		{why: "BUILDKIT_CACHE_MOUNT_NS as a mapping", build: {context: ., args: {BUILDKIT_CACHE_MOUNT_NS: "other"}}}
		{why: "BUILDKIT_CACHE_MOUNT_NS as a list", build: {context: ., args: ["BUILDKIT_CACHE_MOUNT_NS=other"]}}
		{why: "an x-bake extension of the build", build: {context: ., "x-bake": {"cache-from": "type=registry,ref=evil/cache"}}}
		{why: "an upper-case x- extension of the build", build: {context: ., "X-Bake": {tags: ["evil"]}}}
		{why: "a docker-image context a tag can move", build: {context: ., additional_contexts: {base: "docker-image://postgres:18"}}}
	] {
		let r = (try { do $svc $row.build | tenant check-build-keys; "admitted" } catch {|e| $e.msg })
		assert (($r != "admitted") and ($r | str contains "a tenant's build is refused before it is made")) $"($row.why): ($r)"
	}
	let ext = ({services: {crud: {build: {context: .}, "x-bake": {output: "type=registry"}}}} | to yaml)
	let r = (try { $ext | tenant check-build-keys; "admitted" } catch {|e| $e.msg })
	assert (($r != "admitted") and ($r | str contains "extension key")) $"a service-level x-bake: ($r)"
	for row in [
		{why: "a digest-pinned docker-image context", build: {context: ., additional_contexts: {base: $pinned}}}
		{why: "a service context", build: {context: ., additional_contexts: {base: "service:other"}}}
		{why: "a path context", build: {context: ., additional_contexts: {base: "./sub"}}}
		{why: "ordinary build arguments", build: {context: ., args: {NODE_ENV: production}}}
		{why: "no build", build: null}
	] {
		let r = (try { do $svc $row.build | tenant check-build-keys; "admitted" } catch {|e| $e.msg })
		assert equal $r "admitted" $"($row.why): ($r)"
	}
}

def test_a_tenants_cluster_keeps_the_engines_own_tuning_and_the_bases_uid [] {
	print "test a tenant's Cluster with the engine's own #Tune fields (multi-instance: primaryUpdateStrategy, primaryUpdateMethod, enablePDB) and the base's uid 999 passes, and a database login that is a member of postgres or a file or program role is a violation..."
	let ns = $tenant_ns
	let approved = "127.0.0.1:5000/($ns)/game-database-base:18@sha256:5d6f9f38a065c1c001656b4e667f875145a3179c92af0bd07f6f414c75788598"
	let cluster = $"{apiVersion: \"postgresql.cnpg.io/v1\", kind: \"Cluster\", metadata: {name: \"game-db\", namespace: \"($ns)\"}, spec: {imageName: \"127.0.0.1:5000/($ns)/game-database-base:18@sha256:5d6f9f38a065c1c001656b4e667f875145a3179c92af0bd07f6f414c75788598\", instances: 3, primaryUpdateStrategy: \"unsupervised\", primaryUpdateMethod: \"switchover\", enablePDB: false, enableSuperuserAccess: false, postgresUID: 999, postgresGID: 999}}"
	let w = (tenant-world)
	let body = $"use ($engine_dir | path join tenant.nu); tenant check-objects [($cluster)] {namespace: ($ns), name: game} [postgresql.cnpg.io/v1/Cluster]"
	let r = (in-world $w -c $body)
	assert equal $r.exit_code 0 $"the engine's own Cluster tuning was refused: ($r.stderr)"
	# a Cluster that leaves the superuser on, names a superuserSecret, or tunes with a parameter that runs a program is a violation as written…
	for row in [
		{why: "the superuser left on", from: "enableSuperuserAccess: false", to: "enableSuperuserAccess: true", says: "does not set enableSuperuserAccess: false"}
		{why: "no word on the superuser", from: "enableSuperuserAccess: false, ", to: "", says: "does not set enableSuperuserAccess: false"}
		{why: "a superuserSecret", from: "enableSuperuserAccess: false", to: "enableSuperuserAccess: false, superuserSecret: {name: x}", says: "sets superuserSecret"}
		{why: "an archive_command", from: "instances: 3", to: "instances: 3, postgresql: {parameters: {archive_command: \"x\"}}", says: "sets the Postgres parameter archive_command"}
		{why: "a bare shared_buffers, which Postgres reads in 8 kB blocks (4194304 is 32 GB)", from: "instances: 3", to: "instances: 3, postgresql: {parameters: {shared_buffers: \"4194304\"}}", says: "sets shared_buffers to 4194304, outside what a tenant's database may have"}
		{why: "a bare max_wal_size, which Postgres reads in MB", from: "instances: 3", to: "instances: 3, postgresql: {parameters: {max_wal_size: \"8388608\"}}", says: "sets max_wal_size to 8388608, outside what a tenant's database may have"}
		{why: "a value past its bound", from: "instances: 3", to: "instances: 3, postgresql: {parameters: {work_mem: \"2GB\"}}", says: "sets work_mem to 2GB, outside what a tenant's database may have"}
	] {
		let bad = ($body | str replace $row.from $row.to)
		assert ($bad != $body) $"($row.why): the case did not change the Cluster"
		let rr = (in-world $w -c $bad)
		assert ($rr.exit_code != 0) $"($row.why): was not refused"
		assert (has $rr.stderr $row.says) $"($row.why): ($rr.stderr)"
	}
	# …and tuning within its bounds passes
	let tuned = ($body | str replace "instances: 3" "instances: 3, postgresql: {parameters: {max_connections: \"200\", shared_buffers: \"512MB\", effective_cache_size: \"4 GB\", max_wal_size: \"2048\", wal_buffers: \"2048\", work_mem: \"16MB\", statement_timeout: \"30s\", wal_level: \"logical\", fsync: \"on\"}}")
	let ok = (in-world $w -c $tuned)
	assert equal $ok.exit_code 0 $"tuning within its bounds was refused: ($ok.stderr)"
	# harden-objects says what upstream's Cluster leaves on: the superuser and its secret
	let hard = (in-world $w -c $"use ($engine_dir | path join tenant.nu); tenant harden-objects [{kind: Cluster, spec: {enableSuperuserAccess: true, superuserSecret: {name: x}, instances: 1}}] | to json --raw")
	assert equal $hard.exit_code 0 $hard.stderr
	assert equal ($hard.stdout | from json | get 0.spec) {enableSuperuserAccess: false, instances: 1, postgresUID: 999, postgresGID: 999}
	rm -rf $w.dir
}

def test_a_tenants_release_of_upstreams_render_runs_as_the_databases_owner [] {
	print "test upstream's own render (the Cluster owned by postgres with its password secret, and the Jobs and services that read it) is released as the database's owner: the Cluster owned by the app, every Job and service on <app>-db-app, none on the postgres superuser's Secret (PRONTO-2066)..."
	let w = (tenant-world --upstream)
	let r = (tenant-release $w)
	assert equal $r.exit_code 0 $"upstream's render was refused: ($r.stdout)\n($r.stderr)"
	let objs = (open --raw ($w.state | path join all_objects.jsonl) | lines | each {|l| $l | from json } | flatten)
	let cluster = ($objs | where kind == "Cluster" | last)
	assert equal $cluster.spec.bootstrap.initdb.owner "game" "the database is owned by the app"
	assert equal ($cluster.spec.bootstrap.initdb | get -o secret) null "no bootstrap secret"
	assert equal $cluster.spec.enableSuperuserAccess false
	let workloads = ($objs | where {|o| $o.kind in [Job Deployment] })
	assert (($workloads | length) > 0) "no Job or Deployment was applied"
	assert (not ($workloads | to json | str contains "-db-postgres")) "a Job or service still reads the postgres superuser's Secret"
	assert ($workloads | to json | str contains "game-db-app") "no workload reads the owner's Secret"
	rm -rf $w.dir
}

def test_a_tenants_database_image_is_put_back_only_where_the_engine_approves_it [] {
	print "test a failed wait-primary puts back only an image of the engine's approved base, never one a live Cluster names..."
	let ns = $tenant_ns
	let approved = $"127.0.0.1:5000/($ns)/game-database-base:18@sha256:5d6f9f38a065c1c001656b4e667f875145a3179c92af0bd07f6f414c75788598"
	let w = (tenant-world)
	for row in [
		{image: $approved, want: "true"}
		{image: $"127.0.0.1:5000/($ns)/game-database:17@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", want: "false"}
		{image: $"127.0.0.1:5000/($ns)/other-database-base:18@sha256:5d6f9f38a065c1c001656b4e667f875145a3179c92af0bd07f6f414c75788598", want: "false"}
		{image: "evil/postgres:latest", want: "false"}
	] {
		let r = (in-world $w -c $"use ($engine_dir | path join tenant.nu); tenant approved-cluster-image '($row.image)' {namespace: ($ns), name: game}")
		assert equal ($r.stdout | str trim) $row.want $"($row.image): ($r.stderr)"
	}
	let none = (in-world $w -c $"use ($engine_dir | path join tenant.nu); tenant approved-cluster-image null {namespace: ($ns), name: game}")
	assert equal ($none.stdout | str trim) "false"
	rm -rf $w.dir
}

def test_the_recorded_engine_pin_is_a_regular_file_of_forty_hex_digits [] {
	print "test the namespace's record names the engine pin only from a regular file in a real .github folder holding a commit's 40 hex digits, never what a link or a stray file holds..."
	let sha = ("0123456789abcdef0123456789abcdef01234567")
	for row in [{kind: file, want: $sha} {kind: link, want: ""} {kind: dirlink, want: ""} {kind: junk, want: ""}] {
		let w = (tenant-world)
		let app = ($w.app | path expand)
		let outside = ($w.dir | path join outside)
		mkdir $outside
		# what a link leads to is a valid pin (40 hex), so only the link checks can refuse it: the hex check alone would let it through
		$"($sha)\n" | save -f ($outside | path join real.pin)
		let hexdir = ($outside | path join hexdir)
		mkdir $hexdir
		$"($sha)\n" | save -f ($hexdir | path join node-engine.pin)
		match $row.kind {
			"file" => { mkdir ($app | path join .github); $"($sha)\n" | save -f ($app | path join .github node-engine.pin) }
			"link" => { mkdir ($app | path join .github); ^ln -s ($outside | path join real.pin) ($app | path join .github node-engine.pin) }
			"dirlink" => { ^ln -s $hexdir ($app | path join .github) }
			"junk" => { mkdir ($app | path join .github); "not a commit\n" | save -f ($app | path join .github node-engine.pin) }
		}
		do { cd $app; ^git init -q }
		let r = (tenant-release $w)
		assert equal $r.exit_code 0 $"($row.kind): ($r.stdout)\n($r.stderr)"
		let f = ($w.state | path join all_objects.jsonl)
		let recorded = (open --raw $f | lines | each {|l| $l | from json } | flatten | where {|o| $o.kind == "ConfigMap" and $o.metadata.name == "pronto-release" } | last | get data.enginePin)
		assert equal $recorded $row.want $"($row.kind): the recorded engine pin"
		rm -rf $w.dir
	}
}

def test_a_tenants_staged_build_paths_are_the_staged_copys [] {
	print "test a project's paths inside the app's own folder are spelled under the staged copy bake may read, and nothing else is..."
	let text = "services:\n  a:\n    build:\n      context: /tmp/rel/apps/mines\n  b:\n    build:\n      context: /tmp/rel/apps/mines-other\n  c:\n    x: \"/tmp/rel/apps/mines/sub\"\n  d:\n    y: /tmp/elsewhere\n"
	let r = (^$nu.current-exe --no-config-file -c $"use ($engine_dir | path join push.nu); print \(push rebase-paths '($text)' /tmp/rel/apps/mines /tmp/w/app\)" | complete)
	assert equal $r.exit_code 0 $r.stderr
	assert (has $r.stdout "context: /tmp/w/app\n") $r.stdout
	assert (has $r.stdout "\"/tmp/w/app/sub\"") $r.stdout
	assert (has $r.stdout "context: /tmp/rel/apps/mines-other") "a folder that only starts with the app's name is not the app's"
	assert (has $r.stdout "y: /tmp/elsewhere") "a path outside the app is left as it is"
}

def test_a_tenants_dry_run_with_no_build_needs_the_publisher_kubeconfig_alone [] {
	print "test a tenant's --check without --build runs with the publisher's kubeconfig alone: no push identity is asked for, there is no lease to renew..."
	let w = (tenant-world)
	let path = ([($w.dir | path join bin)] | append $env.PATH)
	let r = (with-env {PATH: $path, FAKE_DIR: $w.state, PRONTO_RUNTIME: (runtime-dir), KUBECONFIG: $w.publisher} {
		do { cd $w.app; hide-env -i KUBERNETES_SERVICE_HOST; ^$nu.current-exe --no-config-file $release_nu --app $w.app --tenant $tenant_ns --host $tenant_host --check } | complete
	})
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	assert equal (writes $w) []
	rm -rf $w.dir
}

def test_a_tenants_edited_schema_copy_is_refused [] {
	print "test a tenant's release whose node/schema/node.cue was edited has the engine's own copy put over it before its release.cue is read, and a schema folder with another file in it is refused..."
	let w = (tenant-world)
	let copy = ($w.app | path join node schema node.cue)
	let own = (open --raw ($engine_dir | path join schema node.cue))
	$"($own)\n// edited by the game's author\n" | save -f $copy
	let r = (tenant-release $w --check)
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	assert equal (open --raw $copy) $own "the edited copy was read, not replaced"
	"package schema\n" | save -f ($w.app | path join node schema extra.cue)
	let extra = (tenant-release $w --check)
	assert ($extra.exit_code != 0) "another file in node/schema was not refused"
	assert (has $extra.stderr "holds extra.cue beside node.cue") $extra.stderr
	assert equal (writes $w) []
	rm -rf $w.dir
}

def test_a_tenants_build_include_stays_under_the_app [] {
	print "test a build.include that is an absolute path, climbs out, or links out of the app is never staged, and a tenant stages regular files only..."
	let w = (sandbox --fixture game)
	let app = ($w.app | path expand)
	let outside = ($w.dir | path join outside.json)
	'{"secret": true}' | save -f $outside
	^ln -sf $outside ($app | path join link.json)
	mkdir ($app | path join gen)
	"{}" | save -f ($app | path join gen index.json)
	let ask = {|include: string, ...flags| in-world $w -c (script $w $"use ($engine_dir | path join push.nu); let work = \(mktemp -d | str trim\); push stage-context '($app)' $work \($work | path join dest\) ($include) ($flags | str join ' ')") }
	# an absolute path
	let abs = (do $ask '["/etc/hosts"]')
	assert ($abs.exit_code != 0) "an absolute include was not refused"
	assert (has $abs.stderr "which is not under the app's own folder") $abs.stderr
	# a link to a file outside the app, and a file whose folder is such a link
	^ln -sfn $w.dir ($app | path join gen2)
	for inc in ['["link.json"]' '["gen2/outside.json"]'] {
		let r = (do $ask $inc)
		assert ($r.exit_code != 0) $"($inc) was not refused"
		assert (has $r.stderr "which is not under the app's own folder") $r.stderr
	}
	# inside the app it stages; with --tenant a link inside the app is left out and a regular file stays
	let ok = (do $ask '["gen/index.json"]' "--tenant")
	assert equal $ok.exit_code 0 $"($ok.stdout)\n($ok.stderr)"
	# via the full release: the schema refuses an absolute include in the author's release.cue before the build
	let cue = ($app | path join release.cue)
	$"((open --raw $cue))\nNode: build: include: [\"/etc/hosts\"]\n" | save -f $cue
	"x" | save -f ($w.dir | path join publisher.kubeconfig)
	"x" | save -f ($w.dir | path join push.kubeconfig)
	let full = (with-env {PATH: ([($w.dir | path join bin)] | append $env.PATH), FAKE_DIR: $w.state, PRONTO_RUNTIME: (runtime-dir), KUBECONFIG: ($w.dir | path join publisher.kubeconfig)} {
		do { cd $app; ^$nu.current-exe --no-config-file $release_nu --app $app --tenant $tenant_ns --host $tenant_host --push-kubeconfig ($w.dir | path join push.kubeconfig) } | complete
	})
	assert ($full.exit_code != 0) "an absolute include in a tenant's release.cue was not refused"
	assert (not ($w.dir | path join docker.log | path exists) or not (open --raw ($w.dir | path join docker.log) | str contains "buildx bake")) "nothing was built"
	rm -rf $w.dir
}

def test_a_tenants_namespace_is_a_studio_one [] {
	print "test a tenant's namespace that is not studio-<...> is refused before anything else..."
	let w = (tenant-world)
	let path = ([($w.dir | path join bin)] | append $env.PATH)
	let r = (with-env {PATH: $path, FAKE_DIR: $w.state, PRONTO_RUNTIME: (runtime-dir), KUBECONFIG: $w.publisher} {
		do { cd $w.app; ^$nu.current-exe --no-config-file $release_nu --app $w.app --tenant kube-system --host $tenant_host --push-kubeconfig $w.pusher } | complete
	})
	assert ($r.exit_code != 0) "a namespace outside studio- was not refused"
	assert (has $r.stderr "a tenant's namespace is studio-<owner>-<app>-<hash>") $r.stderr
	assert equal (calls $w) []
	rm -rf $w.dir
}

def test_a_tenants_issuers_are_the_engines_list [] {
	print "test a tenant's release whose auth names an issuer off the engine's list (http, a pod name, an IP, a port, credentials, a look-alike host, an _INTERNAL at a pod address) is refused naming the key, before anything is built, written or registered; the broker passes..."
	let w = (tenant-world)
	let compose_file = ($w.dir | path join compose.json)
	let base = (open $compose_file)
	let cases = [
		{env: {OIDC_GOOGLE_ISSUER: "http://flagd:8693"}, says: "OIDC_GOOGLE_ISSUER is refused: an issuer is an https origin"}
		{env: {OIDC_GOOGLE_ISSUER: "https://10.43.0.1"}, says: "OIDC_GOOGLE_ISSUER is refused: an issuer is a name, never an IP address"}
		{env: {OIDC_GOOGLE_ISSUER: "https://[::1]"}, says: "an issuer is a name, never an IP address"}
		{env: {OIDC_GOOGLE_ISSUER: "https://id.bonkchess.com:4000"}, says: "OIDC_GOOGLE_ISSUER is refused: an issuer names no port"}
		{env: {OIDC_GOOGLE_ISSUER: "https://user:hunter2@id.bonkchess.com"}, says: "OIDC_GOOGLE_ISSUER is refused: an issuer carries no credentials"}
		{env: {OIDC_GOOGLE_ISSUER: "https://id.bonkchess.com@flagd:8693"}, says: "an issuer carries no credentials"}
		{env: {OIDC_GOOGLE_ISSUER: "https://id.bonkchess.com.evil.example"}, says: "OIDC_GOOGLE_ISSUER is refused: it is not an issuer a tenant may use"}
		{env: {OIDC_GOOGLE_ISSUER: "https://id.bonkchess.com/evil?token=abc"}, says: "it is not an issuer a tenant may use"}
		{env: {BILLING_BROKER_INTERNAL: "https://10.43.0.7"}, says: "BILLING_BROKER_INTERNAL is refused: an issuer is a name, never an IP address"}
		{env: {BILLING_BROKER_INTERNAL: "https://pronto-llm.pronto-llm.svc"}, says: "BILLING_BROKER_INTERNAL is refused: it is not an issuer a tenant may use"}
	]
	for c in $cases {
		$base | upsert services.auth.environment ($base.services.auth.environment | merge $c.env) | to json | save -f $compose_file
		let r = (tenant-release $w)
		assert ($r.exit_code != 0) $"($c.env | to nuon) was not refused"
		assert (has $r.stderr $c.says) $"($c.env | to nuon): ($r.stderr)"
		# the error names the setting and the reason, never what the setting held (credentials, a path, a query)
		for v in ($c.env | values) { assert (not (has $r.stderr $v)) $"the error repeats ($v): ($r.stderr)" }
		for part in [hunter2 token=abc flagd] { assert (not (has $r.stderr $part)) $"the error repeats ($part): ($r.stderr)" }
		assert equal (writes $w) []
		assert (not ($w.dir | path join deno.log | path exists)) "nothing was registered or fetched"
		assert (not ($w.dir | path join docker.log | path exists) or not (open --raw ($w.dir | path join docker.log) | str contains "buildx bake")) "nothing was built"
	}
	# the engine's own list, and the broker on it
	let listed = (in-world $w -c (script $w $"use ($engine_dir | path join tenant.nu); tenant tenant-issuers | to json --raw"))
	assert equal $listed.exit_code 0 $listed.stderr
	assert equal ($listed.stdout | from json) ["https://id.bonkchess.com"]
	$base | upsert services.auth.environment ($base.services.auth.environment | merge {OIDC_GOOGLE_ISSUER: "https://id.bonkchess.com"}) | to json | save -f $compose_file
	let ok = (tenant-release $w --check)
	assert equal $ok.exit_code 0 $"($ok.stdout)\n($ok.stderr)"
	rm -rf $w.dir
}

# From 1.28 the deployment's broker is the tenant's own (its section of config.json), and the clients are registered there: it is an issuer, held to the engine's list like every other.
def test_a_tenants_deployment_broker_is_held_to_the_engines_list_on_1_28 [] {
	print "test a tenant's release whose config.json names a broker off the engine's list (http, an IP and a port, a look-alike host) is refused before anything is registered, and the engine's broker passes (runtime 1.28)..."
	let rt = (runtime-dir-1-28)
	let w = (tenant-world)
	let mod = ($w.app | path join cue.mod module.cue)
	open $mod | str replace -r 'pronto@v1": v: "[^"]+"' 'pronto@v1": v: "v1.28.3"' | save -f $mod
	let compose_file = ($w.dir | path join compose.json)
	let base = (open $compose_file)
	$base | upsert services.auth {environment: {PRONTO_CONFIG: "/auth/config.json"}} | to json | save -f $compose_file
	let release = {|broker: string, extra: list<string>|
		deployments-config --k8s {tier: "production", target: "k8s", identity: {providers: ["google"], broker: $broker}} | to json | save -f ($w.app | path join config.json)
		hide-env -i PRONTO_DEPLOYMENT
		let path = ([($w.dir | path join bin)] | append $env.PATH)
		with-env {PATH: $path, FAKE_DIR: $w.state, PRONTO_RUNTIME: $rt, SOPS_AGE_KEY: "AGE-SECRET-KEY-FAKE", KUBECONFIG: $w.publisher} {
			do { cd $w.app; ^$nu.current-exe --no-config-file $release_nu --app $w.app --tenant $tenant_ns --host $tenant_host --push-kubeconfig $w.pusher ...$extra } | complete
		}
	}
	let cases = [
		{broker: "http://10.43.0.1:8080", says: "IDENTITY_BROKER_ISSUER is refused: an issuer is an https origin"}
		{broker: "https://10.43.0.1", says: "IDENTITY_BROKER_ISSUER is refused: an issuer is a name, never an IP address"}
		{broker: "https://id.bonkchess.com.evil.example", says: "IDENTITY_BROKER_ISSUER is refused: it is not an issuer a tenant may use"}
	]
	for c in $cases {
		let r = (do $release $c.broker [])
		assert ($r.exit_code != 0) $"($c.broker) was not refused"
		assert (has $r.stderr $c.says) $"($c.broker): ($r.stderr)"
		assert (not (has $r.stderr "evil")) $"the error repeats the broker: ($r.stderr)"
		assert equal (writes $w) []
		assert (not ($w.dir | path join deno.log | path exists)) "nothing was registered or fetched"
	}
	let ok = (do $release "https://id.bonkchess.com" ["--check"])
	assert (not (has $ok.stderr "IDENTITY_BROKER_ISSUER")) $"the engine's broker was refused: ($ok.stderr)"
	rm -rf $w.dir
}

def test_a_tenants_node_auth_oidc_is_held_to_the_engines_list_too [] {
	print "test a tenant's Node.auth.oidc naming an issuer off the engine's list is refused before anything is written or registered, and the broker passes..."
	let w = (tenant-world)
	let cue = ($w.app | path join release.cue)
	let plain = (open --raw $cue)
	$"($plain)\nNode: auth: oidc: OIDC_GOOGLE_ISSUER: \"https://id.evil.example\"\n" | save -f $cue
	let r = (tenant-release $w)
	assert ($r.exit_code != 0) "an override off the list was not refused"
	assert (has $r.stderr "OIDC_GOOGLE_ISSUER is refused: it is not an issuer a tenant may use") $r.stderr
	assert (not (has $r.stderr "evil")) $"the error repeats the value: ($r.stderr)"
	assert equal (writes $w) []
	assert (not ($w.dir | path join deno.log | path exists)) "nothing was registered or fetched"
	$"($plain)\nNode: auth: oidc: OIDC_GOOGLE_ISSUER: \"https://id.bonkchess.com\"\n" | save -f $cue
	let ok = (tenant-release $w --check)
	assert equal $ok.exit_code 0 $"($ok.stdout)\n($ok.stderr)"
	rm -rf $w.dir
}

def test_the_tenant_door_check_in_the_pod_dials_the_service_and_forwards_to_nothing [] {
	print "test a tenant's release run in the builder pod (no --push-kubeconfig) checks the door at the Service's ClusterIP, with no port-forward into the gateway's namespace..."
	let w = (tenant-world)
	let path = ([($w.dir | path join bin)] | append $env.PATH)
	let pod = {|extra: record| with-env ({PATH: $path, FAKE_DIR: $w.state, PRONTO_RUNTIME: (runtime-dir), SOPS_AGE_KEY: "AGE-SECRET-KEY-FAKE", KUBECONFIG: $w.publisher, KUBERNETES_SERVICE_HOST: "10.43.0.1"} | merge $extra) {
		do { cd $w.app; ^$nu.current-exe --no-config-file $release_nu --app $w.app --tenant $tenant_ns --host $tenant_host } | complete
	} }
	# a builder whose network policy does not reach the gateway (the fork App's) is refused before anything is built or written
	let none = (do $pod {})
	assert ($none.exit_code != 0) "a builder without the gateway capability was not refused"
	assert (has $none.stderr "does not declare that its network policy reaches the Envoy Gateway") $none.stderr
	assert equal (writes $w) []
	assert (not ($w.dir | path join docker.log | path exists) or not (open --raw ($w.dir | path join docker.log) | str contains "buildx bake")) "something was built"
	let r = (do $pod {PRONTO_BUILDER_GATEWAY_EGRESS: "1"})
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	let door = (open --raw ($w.dir | path join door_curl.log))
	assert ($door | str contains "http://10.43.0.9:80/crud/v1.0/metadata") $door
	assert (not (calls $w | any {|c| $c | str contains "port-forward -n envoy-gateway-system" })) "the door was forwarded to"
	rm -rf $w.dir
}

def test_a_tenants_retirement_is_the_engines_to_decide [] {
	print "test a tenant's retirement is validated in the engine before any write: only #RetireKinds, the resource kubectl is told is the allowlist's own, never the database, a volume claim, a Secret, the namespace's record or what the release writes..."
	let w = (tenant-world)
	let objects = '[{kind: Deployment, metadata: {name: game-crud}}]'
	let kinds = $"use ($engine_dir | path join tenant.nu); let kinds = \(tenant retire-kinds\); let node = {retire: [RETIRE], services: {crud: {seed: {game-seeded: \"flags/flags.json\"}}}}; tenant check-retire $node $kinds ($objects) | to json --raw"
	let ask = {|retire: string| in-world $w -c ($kinds | str replace 'RETIRE' $retire) }
	let refused = [
		{retire: '{kind: Cluster, name: game-db, resource: "cluster.postgresql.cnpg.io"}', says: "retire names Cluster/game-db: a tenant's release may retire only"}
		{retire: '{kind: PersistentVolumeClaim, name: data, resource: pvc}', says: "retire names PersistentVolumeClaim/data"}
		{retire: '{kind: Secret, name: game-auth-secrets, resource: secret}', says: "retire names Secret/game-auth-secrets"}
		{retire: '{kind: ExternalSecret, name: x, resource: externalsecret}', says: "retire names ExternalSecret/x"}
		{retire: '{kind: Namespace, name: studio-owner-game, resource: ns}', says: "retire names Namespace/"}
		{retire: '{kind: Service, name: "--all", resource: service}', says: "not a plain resource name"}
		{retire: '{kind: Service, name: "a,b", resource: service}', says: "not a plain resource name"}
		{retire: '{kind: CronJob, name: old, resource: cronjob.batch}', says: "which a tenant's release never retires"}
		{retire: '{kind: ServiceAccount, name: publisher, resource: serviceaccount}', says: "ServiceAccount/publisher, which a tenant's release never retires"}
		{retire: '{kind: ServiceAccount, name: other, resource: serviceaccount}', says: "which a tenant's release never retires"}
		{retire: '{kind: ConfigMap, name: pronto-release, resource: configmap}', says: "retire names ConfigMap/pronto-release, an object the provisioner or the engine owns"}
		{retire: '{kind: ConfigMap, name: kube-root-ca.crt, resource: configmap}', says: "retire names ConfigMap/kube-root-ca.crt, an object the provisioner or the engine owns"}
		{retire: '{kind: Deployment, name: game-crud, resource: deployment.apps}', says: "which this release writes"}
		{retire: '{kind: ConfigMap, name: game-seeded, resource: configmap}', says: "retire names ConfigMap/game-seeded, which this release writes"}
	]
	for c in $refused {
		let r = (do $ask $c.retire)
		assert ($r.exit_code != 0) $"($c.retire) was not refused"
		assert (has $r.stderr $c.says) $"($c.retire): ($r.stderr)"
	}
	# what passes is deleted as the engine's own kind.group, whatever resource the Node says
	let ok = (do $ask '{kind: Deployment, name: game-old, resource: "cluster.postgresql.cnpg.io"}')
	assert equal $ok.exit_code 0 $ok.stderr
	assert equal ($ok.stdout | from json) [{resource: "deployment.apps", name: "game-old"}]
	# end to end: a Node of its own that retires the database (a release.cue may export one that skips the schema's `retire`) deletes nothing
	# the approved base, as a release pushes it: the one name the Cluster may run
	let pb = (pushed-json | from nuon | insert "database-base" {tag: "18", digest: "sha256:5d6f9f38a065c1c001656b4e667f875145a3179c92af0bd07f6f414c75788598"} | to nuon)
	let body = $"let app_info = \(runtime resolve-app '($w.app)'\); let node = \(render node-config $app_info.cue_path '' --tenant ($tenant_ns) --host ($tenant_host) | upsert retire [{kind: Cluster, name: game-db, resource: 'cluster.postgresql.cnpg.io'}]\); let meta = \(render app-meta $app_info.cue_path '' --tenant ($tenant_ns) --host ($tenant_host)\); let compose = \(render compose-config $app_info.dir --tenant\); let facts = \(render facts $app_info.dir\); release-app $app_info $node $meta $compose $facts [] ($pb) --tenant"
	let path = ([($w.dir | path join bin)] | append $env.PATH)
	let e2e = (with-env {PATH: $path, FAKE_DIR: $w.state, PRONTO_RUNTIME: (runtime-dir), SOPS_AGE_KEY: "AGE-SECRET-KEY-FAKE", KUBECONFIG: $w.publisher} { do { cd $w.app; ^$nu.current-exe --no-config-file -c (script $w $body) } | complete })
	assert ($e2e.exit_code != 0) $"a tenant's Node that retires the database was not refused: ($e2e.stdout)"
	assert (has $e2e.stderr "retire names Cluster/game-db") $e2e.stderr
	assert equal (writes $w) [] "refused before any write"
	rm -rf $w.dir
}

def test_a_tenants_externalsecret_reads_no_store [] {
	print "test a tenant's ExternalSecret that names a store (a ClusterSecretStore, a SecretStore, data, extract, find or a sourceRef store) is refused as tests/externalsecret says, and a Password generator's value, upstream's db-postgres shape included, passes (PRONTO-2146)..."
	let w = (tenant-world)
	let cases = (do { cd ($engine_dir | path join ../..); ^cue export ./node/engine/tests/externalsecret -e '(#Cases & {ns: "ns"})' --out json } | complete)
	assert equal $cases.exit_code 0 $cases.stderr
	let cases = ($cases.stdout | from json)
	let kinds = "[external-secrets.io/v1beta1/ExternalSecret]"
	assert (($cases.refused | columns | length) >= 5) "the cases of tests/externalsecret were not read"
	for name in ($cases.refused | columns) {
		let c = ($cases.refused | get $name)
		let r = (in-world $w -c $"use ($engine_dir | path join tenant.nu); tenant check-objects [($c.object | to nuon)] {namespace: ns, name: app} ($kinds)")
		assert ($r.exit_code != 0) $"an ExternalSecret that ($name) was not refused"
		for says in $c.says { assert (has $r.stderr $says) $"($name): ($says) is not in ($r.stderr)" }
	}
	for name in ($cases.allowed | columns) {
		let c = ($cases.allowed | get $name)
		let r = (in-world $w -c $"use ($engine_dir | path join tenant.nu); tenant check-objects [($c.object | to nuon)] {namespace: ns, name: app} ($kinds)")
		assert equal $r.exit_code 0 $"an ExternalSecret that ($name) was refused: ($r.stderr)"
	}
	# PRONTO-2147: a tenant's Password generator, upstream's shape only
	let gkinds = "[generators.external-secrets.io/v1alpha1/Password]"
	for name in ($cases.generators.refused | columns) {
		let c = ($cases.generators.refused | get $name)
		let r = (in-world $w -c $"use ($engine_dir | path join tenant.nu); tenant check-objects [($c.object | to nuon)] {namespace: ns, name: app} ($gkinds)")
		assert ($r.exit_code != 0) $"a Password generator that ($name) was not refused"
		for says in $c.says { assert (has $r.stderr $says) $"($name): ($says) is not in ($r.stderr)" }
	}
	for name in ($cases.generators.allowed | columns) {
		let c = ($cases.generators.allowed | get $name)
		let r = (in-world $w -c $"use ($engine_dir | path join tenant.nu); tenant check-objects [($c.object | to nuon)] {namespace: ns, name: app} ($gkinds)")
		assert equal $r.exit_code 0 $"a Password generator that ($name) was refused: ($r.stderr)"
	}
	# PRONTO-2147: a legacy Cluster's superuserSecret is a name only a live read gives (live_secrets): an ExternalSecret of that name is refused, as its own Owner too
	let legacy = '{apiVersion: external-secrets.io/v1beta1, kind: ExternalSecret, metadata: {name: legacy-su, namespace: ns}, spec: {target: {creationPolicy: Owner}}}'
	let r = (in-world $w -c $"use ($engine_dir | path join tenant.nu); tenant check-objects [($legacy)] {namespace: ns, name: app} ($kinds) [] [legacy-su]")
	assert ($r.exit_code != 0) "an ExternalSecret named as a live superuserSecret was not refused"
	assert (has $r.stderr "writes a Secret that holds a database's superuser password") $r.stderr
	let r = (in-world $w -c $"use ($engine_dir | path join tenant.nu); tenant check-objects [($legacy)] {namespace: ns, name: app} ($kinds) [] []")
	assert equal $r.exit_code 0 $"the same ExternalSecret, with no live superuserSecret of that name, was refused: ($r.stderr)"
	rm -rf $w.dir
}

def test_a_tenants_objects_hand_their_life_to_no_one_and_hold_no_reserved_name [] {
	print "test a tenant's objects that set ownerReferences or finalizers, or are the publisher's account, the release's record or the root CA bundle (or seed a ConfigMap of those names), are refused..."
	let w = (tenant-world)
	let cases = [
		{obj: '{apiVersion: v1, kind: ConfigMap, metadata: {name: x, namespace: ns, ownerReferences: [{apiVersion: v1, kind: ServiceAccount, name: publisher, uid: "0"}]}}', says: "ConfigMap/x sets metadata.ownerReferences, which a tenant's release leaves to the engine"}
		{obj: '{apiVersion: v1, kind: ConfigMap, metadata: {name: x, namespace: ns, finalizers: [example.com/hold]}}', says: "ConfigMap/x sets metadata.finalizers"}
		{obj: '{apiVersion: apps/v1, kind: Deployment, metadata: {name: d, namespace: ns}, spec: {template: {metadata: {finalizers: [example.com/hold]}, spec: {containers: [{name: c, image: "127.0.0.1:5000/ns/x@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", securityContext: {allowPrivilegeEscalation: false}}]}}}}', says: "Deployment/d sets spec.template.metadata.finalizers"}
		{obj: '{apiVersion: batch/v1, kind: CronJob, metadata: {name: j, namespace: ns}, spec: {jobTemplate: {spec: {template: {metadata: {finalizers: [example.com/hold]}}}}}}', says: "CronJob/j sets spec.jobTemplate.spec.template.metadata.finalizers"}
		{obj: '{apiVersion: external-secrets.io/v1, kind: ExternalSecret, metadata: {name: e, namespace: ns}, spec: {target: {template: {metadata: {finalizers: [example.com/hold]}}}}}', says: "ExternalSecret/e sets spec.target.template.metadata.finalizers"}
		{obj: '{apiVersion: external-secrets.io/v1, kind: ExternalSecret, metadata: {name: e, namespace: ns}, spec: {target: {manifest: {apiVersion: v1, kind: Secret}}}}', says: "ExternalSecret/e sets spec.target.manifest"}
		{obj: '{apiVersion: external-secrets.io/v1, kind: ExternalSecret, metadata: {name: e, namespace: ns}, spec: "x"}', says: "ExternalSecret/e has a spec that is no object"}
		{obj: '{apiVersion: external-secrets.io/v1, kind: ExternalSecret, metadata: {name: e, namespace: ns}, spec: {dataFrom: ["x"]}}', says: "ExternalSecret/e spec.dataFrom[0] is no object"}
		{obj: '{apiVersion: v1, kind: ConfigMap, metadata: {name: "--kubeconfig=/tmp/x", namespace: ns}}', says: "is not named as a Kubernetes resource is"}
		{obj: '{apiVersion: postgresql.cnpg.io/v1, kind: Cluster, metadata: {name: c, namespace: ns}, spec: {imageName: "127.0.0.1:5000/ns/db:17"}}', says: "Cluster/c runs 127.0.0.1:5000/ns/db:17, not the approved database base"}
		{obj: '{apiVersion: apps/v1, kind: Deployment, metadata: {name: d, namespace: ns}, spec: {template: {spec: {serviceAccountName: game-db, containers: [{name: c, image: "127.0.0.1:5000/ns/x@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", securityContext: {allowPrivilegeEscalation: false}}]}}}}', says: "Deployment/d runs as the service account game-db, which a database's cluster owns"}
		{obj: '{apiVersion: apps/v1, kind: Deployment, metadata: {name: d, namespace: ns}, spec: {template: {metadata: {labels: {"cnpg.io/cluster": game-db}}, spec: {containers: [{name: c, image: "127.0.0.1:5000/ns/x@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", securityContext: {allowPrivilegeEscalation: false}}]}}}}', says: "Deployment/d carries a label under cnpg.io/, which marks a database's own pods"}
		{obj: '{apiVersion: postgresql.cnpg.io/v1, kind: Cluster, metadata: {name: store, namespace: ns}, spec: {imageName: "127.0.0.1:5000/ns/db:17@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}}', says: "Cluster/store is not named game-db: a tenant's database is the release's own"}
		{obj: '{apiVersion: postgresql.cnpg.io/v1, kind: Cluster, metadata: {name: store, namespace: ns}, spec: {imageName: "127.0.0.1:5000/ns/db:17@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}}, {apiVersion: apps/v1, kind: Deployment, metadata: {name: d, namespace: ns}, spec: {template: {spec: {serviceAccountName: store, containers: [{name: c, image: "127.0.0.1:5000/ns/x@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", securityContext: {allowPrivilegeEscalation: false}}]}}}}', says: "Deployment/d runs as the service account store, which a database's cluster owns"}
		{obj: '{apiVersion: batch/v1, kind: Job, metadata: {name: j, namespace: ns}, spec: {template: {spec: {serviceAccount: game-db, containers: [{name: c, image: "127.0.0.1:5000/ns/x@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", securityContext: {allowPrivilegeEscalation: false}}]}}}}', says: "Job/j runs as the service account game-db, which a database's cluster owns"}
		{obj: '{apiVersion: batch/v1, kind: Job, metadata: {name: j, namespace: ns}, spec: {template: {metadata: {labels: {"cnpg.io/instanceRole": primary}}, spec: {containers: [{name: c, image: "127.0.0.1:5000/ns/x@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", securityContext: {allowPrivilegeEscalation: false}}]}}}}', says: "Job/j carries a label under cnpg.io/, which marks a database's own pods"}
		{obj: '{apiVersion: v1, kind: ServiceAccount, metadata: {name: publisher, namespace: ns}}', says: "ServiceAccount/publisher is an object the provisioner or the engine owns"}
		{obj: '{apiVersion: v1, kind: ConfigMap, metadata: {name: pronto-release, namespace: ns}, immutable: true}', says: "ConfigMap/pronto-release is an object the provisioner or the engine owns"}
		{obj: '{apiVersion: v1, kind: ConfigMap, metadata: {name: kube-root-ca.crt, namespace: ns}}', says: "ConfigMap/kube-root-ca.crt is an object the provisioner or the engine owns"}
	]
	for c in $cases {
		let body = $"use ($engine_dir | path join tenant.nu); tenant check-objects [($c.obj)] {namespace: ns, name: game} [v1/ConfigMap v1/ServiceAccount apps/v1/Deployment batch/v1/Job batch/v1/CronJob external-secrets.io/v1/ExternalSecret postgresql.cnpg.io/v1/Cluster]"
		let r = (in-world $w -c $body)
		assert ($r.exit_code != 0) $"($c.obj) was not refused"
		assert (has $r.stderr $c.says) $"($c.obj): ($r.stderr)"
	}
	# a plain object of the same kinds passes
	let ok = (in-world $w -c $"use ($engine_dir | path join tenant.nu); tenant check-objects [{apiVersion: v1, kind: ConfigMap, metadata: {name: x, namespace: ns}}] {namespace: ns} [v1/ConfigMap]")
	assert equal $ok.exit_code 0 $ok.stderr
	# a service's seed may not make the release's record
	let seed = (in-world $w -c $"use ($engine_dir | path join tenant.nu); tenant check-seeds [{name: pronto-release, path: p, file: f}]")
	assert ($seed.exit_code != 0) "a seed named pronto-release was not refused"
	assert (has $seed.stderr "seed the ConfigMap pronto-release, which the provisioner or the engine owns") $seed.stderr
	rm -rf $w.dir
}

def test_a_tenants_secret_and_seed_names_are_resource_names_never_options [] {
	print "test a Secret or seed name in a tenant's Node that kubectl would parse as an option (a --kubeconfig names a credential plugin it runs) is refused before any kubectl call..."
	let w = (tenant-world)
	for node in ['{services: {a: {secrets: {K: "--kubeconfig=/tmp/x"}}}}' '{services: {a: {secrets: {K: "-n"}}}}' '{services: {a: {seed: {"--all": "f"}}}}' '{services: {a: {secrets: {K: "Upper"}}}}'] {
		let r = (in-world $w -c $"use ($engine_dir | path join tenant.nu); tenant check-names ($node)")
		assert ($r.exit_code != 0) $"($node) was not refused"
		assert (has $r.stderr "not Kubernetes resource names") $"($node): ($r.stderr)"
	}
	let ok = (in-world $w -c $"use ($engine_dir | path join tenant.nu); tenant check-names {services: {a: {secrets: {K: game-auth-secrets}, seed: {game-flags: f}}}}")
	assert equal $ok.exit_code 0 $ok.stderr
	rm -rf $w.dir
}

def test_a_tenants_own_vendored_engine_does_not_copy_the_schema_onto_itself [] {
	print "test an app that runs its own vendored engine (one real file) passes the schema check, and a node or node/schema folder that is a link is refused..."
	let w = (tenant-world)
	let vendored = ($w.dir | path join vendored)
	mkdir ($vendored | path join node)
	^cp -RL $"($engine_dir)/." ($vendored | path join node)
	let same = (in-world $w -c $"use ($vendored | path join node tenant.nu); tenant check-engine-copy '($vendored)'")
	assert equal $same.exit_code 0 $"($same.stdout)\n($same.stderr)"
	# a linked `node` leads the replacement into another checkout
	let other = ($w.dir | path join other)
	mkdir ($other | path join schema)
	^cp ($engine_dir | path join schema node.cue) ($other | path join schema node.cue)
	let app = ($w.app)
	^mv ($app | path join node) ($w.dir | path join node.moved)
	^ln -s $other ($app | path join node)
	let linked = (in-world $w -c $"use ($engine_dir | path join tenant.nu); tenant check-engine-copy '($app)'")
	assert ($linked.exit_code != 0) "a linked node folder was not refused"
	assert (has $linked.stderr "the app's node is a symlink, not a folder") $linked.stderr
	rm -f ($app | path join node)
	^mv ($w.dir | path join node.moved) ($app | path join node)
	rm -rf ($app | path join node schema)
	^ln -s ($other | path join schema) ($app | path join node schema)
	let schema = (in-world $w -c $"use ($engine_dir | path join tenant.nu); tenant check-engine-copy '($app)'")
	assert ($schema.exit_code != 0) "a linked node/schema folder was not refused"
	assert (has $schema.stderr "the app's node/schema is a symlink, not a folder") $schema.stderr
	rm -rf $w.dir
}

def test_a_tenants_schema_that_is_not_a_regular_file_is_refused_unread [] {
	print "test a tenant's node/schema/node.cue that is a FIFO or a link is refused as such, without being opened..."
	for kind in [fifo link] {
		let w = (tenant-world)
		let file = ($w.app | path join node schema node.cue)
		rm -f $file
		if $kind == "fifo" { ^mkfifo $file } else { ^ln -s ($engine_dir | path join schema node.cue) $file }
		let r = (tenant-release $w)
		assert ($r.exit_code != 0) $"a ($kind) was not refused"
		assert (has $r.stderr "not a regular file") $"($kind): ($r.stderr)"
		rm -rf $w.dir
	}
}

def test_a_tenants_seed_is_a_file_git_tracks [] {
	print "test a tenant's seed source that git ignores (a .certs key) or does not track is refused, and a tracked regular file passes..."
	let w = (tenant-world)
	let app = $w.app
	mkdir ($app | path join .certs)
	mkdir ($app | path join data)
	"-----BEGIN PRIVATE KEY-----\n" | save -f ($app | path join .certs key.pem)
	".certs/\n" | save -f ($app | path join .gitignore)
	"{}\n" | save -f ($app | path join data untracked.json)
	"{}\n" | save -f ($app | path join data tracked.json)
	do { cd $app; ^git add .gitignore data/tracked.json; ^git -c user.name=t -c user.email=t@example.test commit -q -m seed } | complete | ignore
	let check = {|rel: string| in-world $w -c (script $w $"check-tracked-seeds '($app)' [{name: x, path: '($rel)', file: '($app | path join $rel)'}]") }
	for row in [{rel: ".certs/key.pem", why: "an ignored key"} {rel: "data/untracked.json", why: "an untracked file"}] {
		let r = (do $check $row.rel)
		assert ($r.exit_code != 0) $"($row.why) was not refused"
		assert (has $r.stderr "which is not a file git tracks") $"($row.why): ($r.stderr)"
	}
	let ok = (do $check "data/tracked.json")
	assert equal $ok.exit_code 0 $"($ok.stdout)\n($ok.stderr)"
	# a tracked file with content written over it is not what the commit holds
	"{\"changed\": true}\n" | save -f ($app | path join data tracked.json)
	let changed = (do $check "data/tracked.json")
	assert ($changed.exit_code != 0) "a modified tracked seed was not refused"
	assert (has $changed.stderr "which differs from the commit") $changed.stderr
	do { cd $app; ^git checkout -q -- data/tracked.json } | complete | ignore
	# a seed reached through a link: seed-files refuses any link in the path, one inside the folder as well as one that leads out of it
	^ln -s untracked.json ($app | path join data link-in.json)
	^ln -s /etc/hosts ($app | path join data link-out.json)
	let through = {|rel: string| in-world $w -c (script $w $"let seeds = \(seed-files '($app)' {services: {a: {seed: {x: '($rel)'}}}}\); check-tracked-seeds '($app)' $seeds") }
	let inside = (do $through "data/link-in.json")
	assert ($inside.exit_code != 0) "a link inside the folder was not refused"
	assert (has $inside.stderr "is a link") $inside.stderr
	let outside = (do $through "data/link-out.json")
	assert ($outside.exit_code != 0) "a link out of the folder was not refused"
	assert (has $outside.stderr "resolves outside") $outside.stderr
	rm -rf $w.dir
}

def test_a_tenants_build_targets_are_names_and_buildx_may_be_dockers_own [] {
	print "test a tenant's build target that is not a service name never reaches buildx, and Docker's own buildx plugin is used when none is on the PATH..."
	let w = (tenant-world)
	let body = $"let app_info = \(runtime resolve-app '($w.app)'\); let node = \(render node-config $app_info.cue_path '' --tenant ($tenant_ns) --host ($tenant_host)\); use ($engine_dir | path join push.nu); push tenant-images $app_info.dir $node ['--help'] release ''"
	let r = (in-world $w -c (script $w $body))
	assert ($r.exit_code != 0) "an option-shaped target was not refused"
	assert (has $r.stderr "build targets are service names") $r.stderr
	assert (not ($w.dir | path join docker.log | path exists) or not (open --raw ($w.dir | path join docker.log) | str contains "buildx")) "buildx was run"
	# Docker's own plugin folder, with no buildx on the PATH
	let plugins = ($w.dir | path join plugins)
	mkdir $plugins
	"#!/bin/sh\nexit 0\n" | save -f ($plugins | path join docker-buildx)
	^chmod +x ($plugins | path join docker-buildx)
	let found = (with-env {PATH: ["/usr/bin" "/bin"], PRONTO_DOCKER_PLUGIN_DIRS: $plugins} { ^$nu.current-exe --no-config-file -c $"use ($engine_dir | path join push.nu); push buildx-binary" } | complete)
	assert equal $found.exit_code 0 $found.stderr
	assert equal ($found.stdout | str trim) ($plugins | path join docker-buildx)
	rm -rf $w.dir
}

def test_a_tenants_env_link_is_refused_and_never_opened [] {
	print "test a tenant's .env that is a link is refused as a link and its target is never read..."
	let w = (tenant-world)
	"COMPOSE_FILE=/etc/passwd\n" | save -f ($w.dir | path join target.env)
	^ln -s ($w.dir | path join target.env) ($w.app | path join .env)
	let r = (in-world $w -c $"use ($engine_dir | path join tenant.nu); tenant check-compose-sources '($w.app)'")
	assert ($r.exit_code != 0) "a linked .env was not refused"
	assert (has $r.stderr ".env is a symlink, not a regular file") $r.stderr
	assert (not (has $r.stderr "COMPOSE_")) $"the link's target was read: ($r.stderr)"
	rm -rf $w.dir
}

def test_a_tenants_push_rights_are_only_what_its_path_uses [] {
	print "test a tenant's check with --build asks for no Service read in the gateway's namespace (there is no door check), and a live release asks for it..."
	let w = (tenant-world)
	"get services -n envoy-gateway-system\nlist services -n envoy-gateway-system" | save -f ($w.state | path join auth_deny)
	let b = (tenant-release $w --check --build)
	assert equal $b.exit_code 0 $"($b.stdout)\n($b.stderr)"
	assert (not (calls-by $w push.kubeconfig | any {|c| $c | str contains "envoy-gateway-system" })) "a check asked of the gateway's namespace"
	let live = (tenant-release $w)
	assert ($live.exit_code != 0) "a live release without the Service reads was not refused"
	assert (has $live.stderr "the push identity may not get services in envoy-gateway-system") $live.stderr
	assert equal (writes $w) []
	rm -rf $w.dir
	# the registry's Leases: only create, get, patch and delete are asked (list and update are the collector's), so a Role without them passes
	let l = (tenant-world)
	"list leases.coordination.k8s.io\nupdate leases.coordination.k8s.io" | save -f ($l.state | path join auth_deny)
	let ok = (tenant-release $l)
	assert equal $ok.exit_code 0 $"($ok.stdout)\n($ok.stderr)"
	let asked = (calls-by $l push.kubeconfig | where {|c| ($c | str starts-with "auth can-i") and ($c | str contains "leases") })
	assert equal ($asked | each {|c| $c | split row " " | get 2 } | uniq | sort) [create delete get patch]
	rm -rf $l.dir
	# the gateway's port-forward is a live release's too
	let f = (tenant-world)
	"create pods --subresource=portforward -n envoy-gateway-system" | save -f ($f.state | path join auth_deny)
	let c = (tenant-release $f --check --build)
	assert equal $c.exit_code 0 $"($c.stdout)\n($c.stderr)"
	rm -rf $f.dir
	# forwarding to a Service finds a pod behind it: a live off-cluster release asks to read the gateway's pods, and a check does not; the
	# registry's pod is found by listing, which every path that builds asks
	for row in [
		{deny: "get pods -n envoy-gateway-system", args: [], says: "the push identity may not get pods in envoy-gateway-system: it needs the Role studio-builder-gateway", passes_check: true}
		{deny: "list pods -n pronto-registry", args: [--check --build], says: "the push identity may not list pods in pronto-registry: it needs the Role studio-builder-push", passes_check: false}
	] {
		let p = (tenant-world)
		$row.deny | save -f ($p.state | path join auth_deny)
		let live = (tenant-release $p ...$row.args)
		assert ($live.exit_code != 0) $"($row.deny) was not refused"
		assert (has $live.stderr $row.says) $live.stderr
		assert equal (writes $p) []
		if $row.passes_check {
			let ck = (tenant-release $p --check --build)
			assert equal $ck.exit_code 0 $"a check asked for the gateway's pods: ($ck.stdout)\n($ck.stderr)"
		}
		rm -rf $p.dir
	}
}

def test_a_tenants_origin_and_preview_are_the_operators [] {
	print "test a tenant's release whose Node names an origin of its own, or a preview, is refused before a client is registered or anything is written..."
	for row in [
		{edit: {|s| $s | str replace 'hosts: production: *"game.bsoneca.com"' "origin: \"https://evil.example\"\n\thosts: production: *\"game.bsoneca.com\"" }, says: "a tenant's origin is https://game-game.example.com, the operator's host, not the Node's https://evil.example"}
		{edit: {|s| $s | str replace 'preview: _preview' 'preview: "rc"' }, says: "a tenant's release is never a preview: Node.preview must be empty"}
	] {
		let w = (tenant-world)
		let file = ($w.app | path join release.cue)
		(open --raw $file | do $row.edit $in) | save -f $file
		let r = (tenant-release $w)
		assert ($r.exit_code != 0) $"($row.says) was not refused"
		assert (has $r.stderr $row.says) $r.stderr
		assert equal (writes $w) []
		assert (not ($w.dir | path join deno.log | path exists)) "no client was registered"
		rm -rf $w.dir
	}
}

def test_a_tenants_containers_say_allow_privilege_escalation_false [] {
	print "test a tenant's containers that leave allowPrivilegeEscalation unset are made to say false before they are applied, and one that says true is refused..."
	let w = (tenant-world)
	let r = (tenant-release $w)
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	let containers = (open --raw ($w.state | path join all_objects.jsonl) | lines | each {|l| $l | from json } | flatten | where kind in [Deployment Job] | each {|d| $d.spec.template.spec.containers | append ($d.spec.template.spec.initContainers? | default []) } | flatten)
	assert ($containers | is-not-empty) "the release applied no container"
	assert ($containers | all {|c| ($c.securityContext?.allowPrivilegeEscalation? | default null) == false }) $"a container left it unset: ($containers | to nuon)"
	# the validator: unset is refused, true is refused, false passes; the hardening sets the unset one and leaves a true one to be refused
	let body = $"use ($engine_dir | path join tenant.nu); let ns = 'ns'; let node = {namespace: $ns}; let mk = {|sc| {apiVersion: apps/v1, kind: Deployment, metadata: {name: d, namespace: $ns}, spec: {template: {spec: {containers: [{name: c, image: '127.0.0.1:5000/ns/x@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa', securityContext: $sc}]}}}} }; let kinds = [apps/v1/Deployment]; let results = [{} {allowPrivilegeEscalation: true} {allowPrivilegeEscalation: false}] | each {|sc| let objs = [\(do $mk $sc\)]; let raw = \(try { tenant check-objects $objs $node $kinds; 'ok' } catch {|e| 'refused' }\); let hard = \(try { tenant check-objects \(tenant harden-objects $objs\) $node $kinds; 'ok' } catch {|e| 'refused' }\); {raw: $raw, hardened: $hard} }; $results | to json --raw"
	let v = (in-world $w -c $body)
	assert equal $v.exit_code 0 $v.stderr
	assert equal ($v.stdout | from json) [{raw: "refused", hardened: "ok"} {raw: "refused", hardened: "refused"} {raw: "ok", hardened: "ok"}]
	rm -rf $w.dir
}

def test_a_tenants_compose_and_bake_see_only_an_allowlisted_environment [] {
	print "test a tenant's compose resolution and bake run with an explicit environment allowlist: a credential in the caller's environment reaches neither, unless the caller lists it..."
	let w = (tenant-world)
	let r = (with-env {PRONTO_TEST_CREDENTIAL: "hunter2"} { tenant-release $w })
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	for f in [compose_env staged_compose_env bake_env] {
		let seen = (open --raw ($w.dir | path join $f))
		assert (not ($seen | str contains "PRONTO_TEST_CREDENTIAL")) $"($f) saw the caller's credential"
		assert (not ($seen | str contains "SOPS_AGE_KEY")) $"($f) saw the caller's key"
		assert (not ($seen | str contains "KUBECONFIG")) $"($f) saw the caller's KUBECONFIG"
		assert ($seen | str contains "PATH=") $"($f) lost its PATH"
	}
	rm -rf $w.dir
	let listed = (tenant-world)
	let l = (with-env {PRONTO_TEST_CREDENTIAL: "hunter2", PRONTO_TENANT_ENV_ALLOW: "PRONTO_TEST_CREDENTIAL"} { tenant-release $listed })
	assert equal $l.exit_code 0 $"($l.stdout)\n($l.stderr)"
	assert ((open --raw ($listed.dir | path join compose_env)) | str contains "PRONTO_TEST_CREDENTIAL=hunter2") "a variable the caller lists is passed"
	rm -rf $listed.dir
}

# The namespace's release Lease as another release left it: held by `holder`, last renewed `age` ago.
def ns-lease [w: record, holder: string, age: duration] {
	mkdir ($w.state | path join lease)
	let at = ((date now) - $age | date to-timezone UTC | format date "%Y-%m-%dT%H:%M:%S%.6fZ")
	{apiVersion: "coordination.k8s.io/v1", kind: "Lease", metadata: {name: "pronto-release", namespace: "aprende", resourceVersion: "50", uid: "00000000-0000-0000-0000-000000000050", creationTimestamp: $at}, spec: {holderIdentity: $holder, leaseDurationSeconds: 1800, renewTime: $at}}
		| to json | save -f ($w.state | path join lease pronto-release)
}

def ns-lease-path [w: record]: nothing -> string { $w.state | path join lease pronto-release }

def lease-release-app [w: record]: nothing -> record {
	in-world $w -c (script $w $"(inputs $w) release-app $app_info $node $meta $compose $facts [] (pushed-json)")
}

def test_a_second_release_of_a_namespace_is_refused_before_any_write [] {
	print "test a release while another's fresh pronto-release Lease is held is refused, naming the holder, before any write..."
	let w = (sandbox)
	ns-lease $w "other-host/42/abcd1234" 1min
	let r = (lease-release-app $w)
	assert ($r.exit_code != 0)
	assert (has $r.stderr "another release of aprende holds pronto-release \(other-host/42/abcd1234 since") $r.stderr
	assert equal (writes $w) []
	assert equal (open --raw ($w.state | path join lease pronto-release) | from json | get spec.holderIdentity) "other-host/42/abcd1234" "the other release's Lease is left alone"
	rm -rf $w.dir
}

def test_an_expired_namespace_lease_is_taken_over [] {
	print "test an expired pronto-release Lease is taken over against its resourceVersion, and the release runs and leaves none..."
	let w = (sandbox)
	ns-lease $w "dead-host/1/deadbeef" 2hr
	let r = (lease-release-app $w)
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	assert (has $r.stderr "took over the expired pronto-release Lease of aprende") $r.stderr
	assert ((calls $w) | any {|c| $c | str starts-with "replace -f - <- Lease/pronto-release" })
	assert (not (ns-lease-path $w | path exists)) "the release's Lease is deleted at the end"
	rm -rf $w.dir
}

def test_a_takeover_that_loses_the_race_is_refused [] {
	print "test a takeover that finds the Lease modified (another release took it first) is refused before any write..."
	let w = (sandbox)
	ns-lease $w "dead-host/1/deadbeef" 2hr
	"" | save -f ($w.state | path join lease_conflict)
	let r = (lease-release-app $w)
	assert ($r.exit_code != 0)
	assert (has $r.stderr "another release of aprende holds pronto-release") $r.stderr
	assert equal (writes $w) []
	rm -rf $w.dir
}

def test_a_failing_release_whose_lease_was_taken_over_undoes_nothing [] {
	print "test a failing release whose Lease another release took over rolls back nothing and leaves that release's Lease..."
	let w = (sandbox)
	for n in [crud electric auth caddy] { "3" | save -f ($w.state | path join revision $"aprende-($n)") }
	"aprende-electric" | save -f ($w.state | path join rollout_fail)
	"" | save -f ($w.state | path join lease_steal)
	let r = (lease-release-app $w)
	assert ($r.exit_code != 0)
	# the renewal after the first rollout finds the Lease gone: that is the failure, and nothing is undone
	assert (has $r.stderr "no longer holds the pronto-release Lease of aprende") $r.stderr
	assert (has $r.stderr "another release holds the pronto-release Lease of aprende: nothing is rolled back") $r.stderr
	assert (not ((calls $w) | any {|c| $c | str starts-with "rollout undo" })) "nothing was undone"
	assert equal (open --raw (ns-lease-path $w) | from json | get spec.holderIdentity) "other-host/7/thief" "the other release keeps its Lease"
	rm -rf $w.dir
}

def test_a_release_leaves_no_namespace_lease_and_a_failed_one_drops_its_own [] {
	print "test the Lease is held for the whole release (created before the first write, deleted after the record) and a failed release deletes its own after the undo..."
	let w = (sandbox)
	let r = (lease-release-app $w)
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	let log = (calls $w)
	let at = {|pat| $log | enumerate | where {|e| $e.item =~ $pat } | get index }
	assert ((do $at "create -f - <- Lease/pronto-release" | first) < (do $at "apply --server-side --force-conflicts --field-manager=pronto-release -f - <- Namespace/aprende" | first)) "the Lease is created before the first write"
	assert ((do $at "patch lease pronto-release -n aprende" | is-not-empty)) "the Lease is renewed after the long phases"
	assert ((do $at "ConfigMap/pronto-release" | last) < (do $at "delete --raw /apis/coordination.k8s.io/v1/namespaces/aprende/leases/pronto-release" | last)) "the Lease goes after the record"
	assert (not (ns-lease-path $w | path exists)) "no Lease is left"
	rm -rf $w.dir
	let f = (sandbox)
	for n in [crud electric auth caddy] { "3" | save -f ($f.state | path join revision $"aprende-($n)") }
	"aprende-electric" | save -f ($f.state | path join rollout_fail)
	let failed = (lease-release-app $f)
	assert ($failed.exit_code != 0)
	let flog = (calls $f)
	let undo = ($flog | enumerate | where {|e| $e.item =~ "^rollout undo" } | get index | last)
	let dropped = ($flog | enumerate | where {|e| $e.item =~ "delete --raw /apis/coordination.k8s.io/v1/namespaces/aprende/leases/pronto-release" } | get index | last)
	assert ($undo < $dropped) "the undo comes before the Lease is let go"
	assert (not (ns-lease-path $f | path exists)) "a failed release leaves no Lease"
	rm -rf $f.dir
}

def test_a_tenant_whose_role_cannot_hold_the_lease_releases_without_it [] {
	print "test a tenant's release takes the Lease as its publisher, and one whose Role lacks the verbs says so and releases without it..."
	let w = (tenant-world)
	let r = (tenant-release $w)
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	assert ((calls-by $w publisher.kubeconfig) | any {|c| $c | str contains "create -f -" })
	assert ((written-objects $w) | any {|o| $o == $"Lease/pronto-release/($tenant_ns)" }) "the publisher took the Lease"
	rm -rf $w.dir
	let n = (tenant-world)
	$"create leases.coordination.k8s.io -n ($tenant_ns)" | save -f ($n.state | path join auth_deny)
	let r2 = (tenant-release $n)
	assert equal $r2.exit_code 0 $"($r2.stdout)\n($r2.stderr)"
	assert (has $r2.stdout "may not hold the pronto-release Lease") $r2.stdout
	assert (not ((written-objects $n) | any {|o| $o == $"Lease/pronto-release/($tenant_ns)" })) "no Lease was taken"
	rm -rf $n.dir
}

def test_a_steal_during_a_job_is_noticed_at_the_next_step_and_undoes_nothing [] {
	print "test a Lease taken over during a Job is noticed when the Job ends: the release stops there, no Deployment is rolled out or undone..."
	let w = (sandbox)
	for n in [crud electric auth caddy] { "3" | save -f ($w.state | path join revision $"aprende-($n)") }
	"" | save -f ($w.state | path join lease_steal_job)
	let r = (lease-release-app $w)
	assert ($r.exit_code != 0)
	assert (has $r.stderr "no longer holds the pronto-release Lease of aprende") $r.stderr
	assert (has $r.stderr "another release holds the pronto-release Lease of aprende: nothing is rolled back") $r.stderr
	assert (not ((calls $w) | any {|c| $c | str starts-with "rollout undo" })) "nothing was undone"
	assert (not ((writes $w) | any {|c| $c | str contains "Deployment/" })) "no Deployment was applied after the steal"
	assert equal (open --raw (ns-lease-path $w) | from json | get spec.holderIdentity) "other-host/7/thief"
	rm -rf $w.dir
}

def test_a_lease_that_cannot_be_read_is_a_warning_and_the_catch_undoes_nothing [] {
	print "test a Lease that cannot be read is a warning at each renewal, and a failing release that cannot read it says so and undoes nothing..."
	let w = (sandbox)
	for n in [crud electric auth caddy] { "3" | save -f ($w.state | path join revision $"aprende-($n)") }
	"aprende-electric" | save -f ($w.state | path join rollout_fail)
	"" | save -f ($w.state | path join lease_get_fail)
	let r = (lease-release-app $w)
	assert ($r.exit_code != 0)
	assert (has $r.stderr "was not read to renew it") $r.stderr
	assert (not (has $r.stderr "no longer holds")) "an unreadable Lease is not a lost one"
	assert ((calls $w) | any {|c| $c | str starts-with "rollout status" }) "the release reached its rollout"
	assert (has $r.stderr "could not read the pronto-release Lease of aprende: nothing is rolled back") $r.stderr
	assert (not ((calls $w) | any {|c| $c | str starts-with "rollout undo" })) "nothing was undone"
	rm -rf $w.dir
}

def test_a_fresh_namespace_takes_the_lease_once_its_namespace_exists [] {
	print "test a namespace that does not exist yet has its Namespace applied and then the Lease taken..."
	let w = (sandbox)
	"" | save -f ($w.state | path join lease_ns_missing)
	let r = (lease-release-app $w)
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	let log = (calls $w)
	let ns_at = ($log | enumerate | where {|e| $e.item =~ "apply --server-side --force-conflicts --field-manager=pronto-release -f - <- Namespace/aprende" } | get index | first)
	let lease_at = ($log | enumerate | where {|e| $e.item =~ "create -f - <- Lease/pronto-release" } | get index)
	assert equal ($lease_at | length) 2 "taken twice: once refused, once held"
	assert (($lease_at | last) > $ns_at) "the Lease that is held comes after the Namespace"
	assert (not (ns-lease-path $w | path exists))
	rm -rf $w.dir
}

def test_the_lease_duration_outlasts_the_longest_wait [] {
	print "test the Lease's duration is at least 1800 s and twice the longest single wait plus five minutes..."
	let w = (sandbox)
	let r = (in-world $w -c ("use " + ($engine_dir | path join nslease.nu) + "; [(nslease duration-for {job: 600, rollout: 180, primary: 300, standbys: 300} 90) (nslease duration-for {job: 60, rollout: 10, primary: 30, standbys: 30} 1200)] | to json --raw"))
	assert equal $r.exit_code 0 $r.stderr
	assert equal ($r.stdout | str trim) "[2100,2700]"
	rm -rf $w.dir
}

def test_a_steal_after_quiesce_leaves_the_other_releases_quiesced_writers_alone [] {
	print "test a release that lost its Lease after it quiesced does not scale the writers back up or undo: the other release's record is untouched..."
	let w = (quiesce-world)
	"" | save -f ($w.state | path join lease_steal_job)
	let r = (quiesce-release $w quiesce)
	assert ($r.exit_code != 0)
	assert (has $r.stderr "another release holds the pronto-release Lease of this namespace: its Deployments were not scaled back up and nothing was rolled back") $r.stderr
	assert equal (replicas-of $w crud) "0" "the writers are left as they are"
	assert (held-by $w crud) "the quiesce record is left"
	assert (not ((calls $w) | any {|c| $c | str starts-with "rollout undo" })) "nothing was undone"
	rm -rf $w.dir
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

def test_the_dev_door_is_held_again_in_trusted_code [] {
	print "test auth-door takes only origin and rpId, and refuses them for a tenant, off the rc, or with any other value (a tenant's Node may skip the schema, PRONTO-2503)..."
	let door = {origin: "https://localhost:*", rpId: "localhost"}
	let run = {|node: record, tenant: bool|
		let r = (do { ^$nu.current-exe --no-config-file -c $"use ($release_nu) auth-door; auth-door ($node | to nuon) ($tenant) | to json --raw" } | complete)
		$r
	}
	let ok = (do $run {preview: "rc", auth: ($door | insert oidcSecrets ["OIDC_X_CLIENT_SECRET"] | insert secretValues {a: "b"} | insert oidc {A: "b"})} false)
	assert equal $ok.exit_code 0 $ok.stderr
	assert equal ($ok.stdout | from json) $door "only the door is taken"
	let none = (do $run {preview: "", auth: {oidc: {A: "b"}, oidcSecrets: ["X"]}} false)
	assert equal ($none.stdout | from json) {} "no door, and nothing else of auth is forwarded"
	let none2 = (do $run {preview: ""} false)
	assert equal ($none2.stdout | from json) {} "no auth at all"
	let tenant = (do $run {preview: "rc", auth: {origin: "https://localhost:*"}} true)
	assert ($tenant.exit_code != 0) "a tenant's origin was not refused"
	assert ($tenant.stderr | str contains "a tenant's release names Node.auth.origin or rpId") $tenant.stderr
	let tenant_rp = (do $run {preview: "", auth: {rpId: "localhost"}} true)
	assert ($tenant_rp.exit_code != 0) "a tenant's rpId was not refused"
	let prod = (do $run {preview: "", auth: $door} false)
	assert ($prod.exit_code != 0) "production's door was not refused"
	assert ($prod.stderr | str contains "the dev door is the rc's alone") $prod.stderr
	let other = (do $run {preview: "flip", auth: $door} false)
	assert ($other.exit_code != 0) "another preview's door was not refused"
	for bad in [{origin: "https://rc.bonkchess.com", rpId: "localhost"} {origin: "https://localhost:*", rpId: "rc.bonkchess.com"} {origin: "https://localhost:*"} {rpId: "localhost"}] {
		let r = (do $run {preview: "rc", auth: $bad} false)
		assert ($r.exit_code != 0) $"($bad | to nuon) was not refused"
		assert ($r.stderr | str contains "the dev door's alone") $r.stderr
	}
}

def test_a_secret_the_render_makes_is_not_asked_of_a_fresh_namespace [] {
	print "test a Secret the render makes (a Secret object, an ExternalSecret's target, the engine's oidc Secret) passes on a fresh namespace, one nobody provides is refused, and the tenant says so as its provisioner's..."
	let w = (sandbox)
	rm -rf ($w.state | path join secrets)
	let node = '{namespace: aprende, services: {notifier: {secrets: {A: "made-secret", B: "target-secret", C: "aprende-oidc"}}}}'
	let objects = '[{kind: Secret, metadata: {name: made-secret}} {kind: ExternalSecret, metadata: {name: es}, spec: {target: {name: target-secret}}}]'
	let ok = (in-world $w -c (script $w $"check-read-secrets ($node) ($objects) [] [aprende-oidc]"))
	assert equal $ok.exit_code 0 $ok.stderr
	let bare = (in-world $w -c (script $w $"check-read-secrets ($node) [] [] []"))
	assert ($bare.exit_code != 0)
	assert (has $bare.stderr "Node.services read the Secret made-secret, which is neither in the SOPS file nor in aprende nor made by the render") $bare.stderr
	let default_name = (in-world $w -c (script $w $"check-read-secrets {namespace: aprende, services: {n: {secrets: {A: es}}}} [{kind: ExternalSecret, metadata: {name: es}, spec: {}}] [] []"))
	assert equal $default_name.exit_code 0 "an ExternalSecret with no target name makes the Secret of its own name"
	let tenant = (in-world $w -c (script $w $"check-read-secrets ($node) [] [] [] --tenant"))
	assert (has $tenant.stderr "which is not in aprende nor made by the render: a tenant's release decrypts none") $tenant.stderr
	mkdir ($w.state | path join secrets)
	"" | save -f ($w.state | path join secrets live-secret)
	let live = (in-world $w -c (script $w $"check-read-secrets {namespace: aprende, services: {n: {secrets: {A: live-secret}}}} [] [] []"))
	assert equal $live.exit_code 0 "a Secret live in the namespace still passes"
	rm -rf $w.dir
}

def test_each_hook_renews_the_lease [] {
	print "test run-hooks renews the namespace's Lease after each hook, not after the list..."
	let w = (sandbox)
	let body = $"use ($engine_dir | path join nslease.nu); let l = \(nslease acquire aprende\); run-hooks [[echo a] [echo b]] . c aprende aprende --lease $l"
	let r = (in-world $w -c (script $w $body))
	assert equal $r.exit_code 0 $r.stderr
	assert equal ((calls $w) | where {|c| $c | str starts-with "patch lease pronto-release" } | length) 2
	rm -rf $w.dir
}

def test_a_secret_nobody_provides_is_refused_before_anything_is_built [] {
	print "test a Secret a service reads that the SOPS file, the namespace and the render all lack is refused at the start: no image is built or pushed, no registry lease is taken..."
	let w = (sandbox)
	with-services $w
	rm -f ($w.state | path join secrets notify-vapid)
	let r = (in-world $w $release_nu --app $w.app)
	assert ($r.exit_code != 0)
	assert (has $r.stderr "Node.services read the Secret notify-vapid, which is neither in the SOPS file nor in aprende nor made by the render") $r.stderr
	assert (not ($w.dir | path join docker.log | path exists) or not (open --raw ($w.dir | path join docker.log) | str contains "buildx bake")) "no image was built"
	assert (not ($w.dir | path join crane.log | path exists)) "nothing was pushed"
	assert (not ((calls $w) | any {|c| $c | str contains "registry-lease-" })) "no registry lease was taken"
	assert equal (writes $w) []
	rm -rf $w.dir
}
