#!/usr/bin/env nu
# Run with: nu node/host/host_test.nu
#
# host.nu's files for a node's #Host values, applied and checked against a root folder with a stand-in
# systemctl, and docker-gc.sh run by bash against a stand-in docker. Nothing here touches a node.

use std/assert
use host.nu [render apply read-file system-slice-weight-drift mode-and-owner-match files-owner]

const here = path self | path dirname

def main [] {
	print "Running node host tests...\n"
	test_the_schema_defaults_and_refuses
	test_render_holds_the_defaults_and_the_nodes_values
	test_the_cleanup_picks_only_old_matching_tags_and_keeps_one_it_cannot_read
	test_the_cleanup_goes_on_past_an_image_it_cannot_remove_and_fails_over_the_cap
	test_the_cleanup_never_forces_nor_prunes_images_in_use
	test_apply_writes_what_drifted_and_a_second_run_finds_none
	test_check_changes_nothing_and_says_every_drift
	test_a_failed_last_run_is_drift
	test_a_failed_reload_query_is_an_error_not_no_reload
	test_the_cleanup_stops_on_a_pattern_bash_cannot_compile
	test_a_login_that_fails_is_an_error_not_an_answer
	test_a_file_is_read_in_one_login
	test_the_settings_are_written_before_the_script
	test_a_world_writable_or_foreign_file_is_drift
	test_the_folders_the_files_go_into_are_checked_too
	test_an_invalid_host_leaves_the_root_untouched
	test_a_link_or_a_plain_file_at_a_folder_path_is_refused
	test_the_mode_and_owner_comparison_of_a_node
	test_the_files_belong_to_root_unless_a_root_folder_stands_in
	test_apply_by_a_user_who_is_not_root_refuses_before_any_read_or_write
	test_a_failed_id_is_an_error_and_a_root_that_is_slash_is_refused
	test_apply_to_a_node_expects_root_as_the_owner_of_every_file_and_folder
	test_a_hand_edited_host_cannot_carry_a_quote_into_the_files
	test_an_invalid_reference_pattern_is_refused
	test_a_failed_job_makes_apply_exit_non_zero
	test_a_pending_daemon_reload_is_drift_and_is_done_though_every_file_matches
	test_a_failed_job_is_run_again_when_files_were_written
	test_two_writers_of_one_file_never_share_a_temp_path
	test_a_write_that_fails_leaves_no_temp_file_and_the_old_file
	test_a_stale_new_file_is_replaced_not_reused
	test_the_dapr_sidecar_repair_is_a_second_timer_of_the_same_host
	test_a_host_that_drops_daprHeal_loses_its_timer_and_files
	test_removal_keeps_the_files_unless_systemd_says_the_timer_is_stopped
	test_removal_decides_a_timer_is_absent_by_its_file
	test_the_disk_watch_schema_names_a_channel_and_bounds_the_list
	test_a_host_with_diskWatch_holds_a_root_only_env_and_a_third_timer
	test_the_disk_watch_posts_once_a_crossing_and_again_after_the_interval
	test_the_disk_watch_fails_loudly_when_it_cannot_post_or_read
	test_a_host_that_drops_diskWatch_loses_its_timer_and_files
	test_critical_workloads_are_checked_and_apply_cannot_set_them
	test_the_disk_watch_edges_and_failures_never_go_quiet
	test_the_disk_watch_unit_runs_hardened_and_without_root
	test_a_file_is_created_with_its_mode_not_widened_then_narrowed
	test_apply_exits_1_on_critical_drift_after_writing
	test_the_alarm_rings_before_the_kubelet_evicts
	test_the_disk_watch_lows_mounts_the_unit_hides_a_quote_and_a_threshold_past_the_kubelet
	test_mounts_are_written_plainly_and_a_refused_url_is_never_echoed
	test_the_dapr_files_are_vendored_and_host_apply_leaves_dapr_alone
	test_the_imageCron_schema_refuses_a_path_outside_the_cron_folders
	test_check_lists_the_image_cron_files_to_retire
	test_apply_retires_the_image_cron_files_and_a_second_run_finds_none
	test_a_path_no_longer_listed_is_moved_back
	test_a_link_is_never_retired_and_a_retired_copy_is_never_overwritten
	test_a_host_with_systemSlice_holds_the_drop_in_and_nothing_otherwise
	test_the_old_k3sguard_files_are_removed_whatever_the_host_says
	test_a_host_without_systemSlice_removes_the_drop_in
	test_a_system_slice_weight_that_did_not_take_is_drift
	test_a_drop_in_whose_reload_never_happened_is_reloaded_on_the_next_run
	test_the_kernel_weight_drift_is_reported
	print "\nAll node host tests passed."
}

def defaults []: nothing -> record {
	{dockerGC: {minAgeHours: 6, refPattern: "^localhost:[0-9]+/", buildCacheGB: 40, capGB: 120, onCalendar: "hourly"}, imageCron: {remove: []}}
}

def tmp []: nothing -> string { mktemp --directory --tmpdir node-host-XXXXXX }

# A stand-in docker: `images` are [ref, hours ago | text], `sizes` is `system df`'s column, `rm` of a ref in
# `stuck` fails. Returns {code, out, calls, would}.
def run-gc [host: record, images: list, sizes: list<string>, stuck: list<string>, args: list<string>, locale: string = "C"]: nothing -> record {
	let dir = (tmp)
	let go_time = {|h| (date now | date to-timezone utc) - ($h * 1hr) | format date "%Y-%m-%d %H:%M:%S.456789 +0000 UTC" }
	($images | each {|i| $i.0} | str join "\n") + "\n" | save --raw ($dir | path join refs)
	($images | each {|i| $"($i.0)|(if ($i.1 | describe) == int { do $go_time $i.1 } else { $i.1 })"} | str join "\n") + "\n" | save --raw ($dir | path join times)
	($sizes | str join "\n") + "\n" | save --raw ($dir | path join sizes)
	($stuck | str join "\n") + "\n" | save --raw ($dir | path join stuck)
	"" | save --raw ($dir | path join calls)
	let env_text = (render $host | where path == "/etc/pronto/docker-gc.env" | first | get text)
	$env_text | save --raw ($dir | path join gc.env)
	r##'#!/bin/bash
d=$(dirname "$0")
case "$1 $2" in
  "image ls") cat "$d/refs" ;;
  "image inspect") awk -F'|' -v r="${!#}" '$1 == r { print $2 }' "$d/times" ;;
  "system df") cat "$d/sizes" ;;
  *) echo "$*" >>"$d/calls"; if [ "$1 $2" = "image rm" ] && grep -qxF -- "$3" "$d/stuck"; then exit 1; fi ;;
esac
'## | save --raw ($dir | path join docker)
	chmod 755 ($dir | path join docker)
	# A stand-in awk as awk is where the decimal mark is a comma: unless LC_ALL is C, "80.7" reads as 80. It hands over to the real awk.
	'#!/bin/bash
if [ "${LC_ALL:-C}" != C ]; then sed -E "s/\.[0-9]+//g" | /usr/bin/awk "$@"; else exec /usr/bin/awk "$@"; fi
' | save --raw ($dir | path join awk)
	chmod 755 ($dir | path join awk)
	let r = (with-env {PATH: $"($dir):/usr/bin:/bin", DOCKER_GC_ENV: ($dir | path join gc.env), LC_ALL: $locale} { ^/bin/bash ($here | path join docker-gc.sh) ...$args | complete })
	let out = $r.stdout + $r.stderr
	let calls = (open --raw ($dir | path join calls) | lines | where {|l| $l != ""})
	rm -rf $dir
	{code: $r.exit_code, out: $out, calls: $calls, would: ($out | lines | where {|l| $l starts-with "would remove "} | each {|l| $l | str replace "would remove " ""})}
}

# Whether `cue export` of #Host with `values` unified holds, and what it gives.
def host-with [values: string]: nothing -> record {
	let f = (mktemp --tmpdir node-host-XXXXXX.cue)
	$"package schema\nhost: #Host & ($values)\n" | save --force --raw $f
	let r = (do { ^cue export ($here | path join schema host.cue) $f -e host --out json } | complete)
	rm -f $f
	{ok: ($r.exit_code == 0), host: (if $r.exit_code == 0 { $r.stdout | from json } else { null })}
}

def test_the_schema_defaults_and_refuses [] {
	print "test #Host's defaults are what the node ran with, and its bounds refuse a value that could not work..."
	assert equal (host-with "{}").host (defaults) "a host with no daprHeal holds none: a non-k3s host gets no repair timer"
	assert equal (host-with "{daprHeal: {namespaces: [\"aprende\", \"brawl-chess\", \"studio\", \"coach\"]}}").host (with-heal)
	assert (not (host-with "{daprHeal: {}}").ok) "no namespaces said: none is assumed"
	assert (not (host-with "{daprHeal: {namespaces: [\"studio-ana-game-1a2b3c\"]}}").ok) "a Studio tenant's namespace"
	assert (not (host-with "{daprHeal: {namespaces: [\"dapr-system\"]}}").ok) "dapr-system"
	assert (not (host-with "{daprHeal: {namespaces: [\"kube-system\"]}}").ok) "kube-system"
	assert (not (host-with "{daprHeal: {namespaces: []}}").ok) "no namespace to sweep"
	assert (not (host-with "{daprHeal: {namespaces: [\"a b\"]}}").ok) "a name with a space"
	assert equal (host-with "{daprHeal: {namespaces: [\"aprende\", \"studio\"]}}").host.daprHeal.namespaces ["aprende" "studio"]
	assert (not (host-with "{daprHeal: {graceSeconds: 5}}").ok) "a grace the injector's own delay could outlast"
	assert (not (host-with "{daprHeal: {cooldownMinutes: 1}}").ok) "a cooldown shorter than a roll"
	assert (not (host-with "{daprHeal: {kubectl: \"k3s' kubectl\"}}").ok) "a quote in kubectl"
	assert (not (host-with "{daprHeal: {kubectl: \"/tmp/evil\"}}").ok) "a program the host JSON names"
	assert (not (host-with "{daprHeal: {kubectl: \"k3s kubectl; id\"}}").ok) "arguments"
	assert equal (host-with "{daprHeal: {kubectl: \"kubectl\", namespaces: [\"aprende\"]}}").host.daprHeal.kubectl "kubectl"
	assert (not (host-with "{daprHeal: {onCalendar: \"\"}}").ok) "no schedule for the repair"
	assert equal (host-with "{dockerGC: {buildCacheGB: 10, capGB: 50}}").host.dockerGC.capGB 50
	assert (not (host-with "{dockerGC: {capGB: 40}}").ok) "a cap at the cache"
	assert (not (host-with "{dockerGC: {minAgeHours: 0}}").ok) "no age"
	assert (not (host-with "{dockerGC: {refPattern: \"localhost\"}}").ok) "a pattern without ^"
	assert (not (host-with "{dockerGC: {refPattern: \"^a'b\"}}").ok) "a quote in the pattern"
	assert (not (host-with "{dockerGC: {onCalendar: \"\"}}").ok) "no schedule"
	assert (not (host-with "{dockerGC: {refPattern: \"^a\\nb\"}}").ok) "a newline in the pattern"
	assert (not (host-with "{dockerGC: {onCalendar: \"hourly\\\\\"}}").ok) "a trailing backslash in the schedule"
	assert (not (host-with "{dockerGC: {onCalendar: \"hourly\\r\"}}").ok) "a carriage return in the schedule"
	assert (not (host-with "{dockerGC: {onCalendar: \"hourly\\n[Service]\"}}").ok) "a schedule that starts another setting"
	# A cache past the default cap needs a cap said: the default is not kept under the cache, or the job would fail every hour.
	assert (not (host-with "{dockerGC: {buildCacheGB: 130}}").ok) "a cache past the default cap"
	assert equal (host-with "{dockerGC: {buildCacheGB: 130, capGB: 200}}").host.dockerGC.capGB 200
}

def test_render_holds_the_defaults_and_the_nodes_values [] {
	print "test the files hold the node's values in an env file docker-gc.sh reads, and the units..."
	let files = (render (defaults))
	# The settings come before the script that reads them.
	assert equal ($files | get path) ["/etc/pronto/docker-gc.env" "/usr/local/lib/pronto/docker-gc.sh" "/etc/systemd/system/pronto-docker-gc.service" "/etc/systemd/system/pronto-docker-gc.timer"]
	let envf = ($files | where path == "/etc/pronto/docker-gc.env" | first | get text)
	assert str contains $envf "PATTERN='^localhost:[0-9]+/'\nMIN_AGE_HOURS=6\nBUILD_CACHE_GB=40\nCAP_GB=120\n"
	let svc = ($files | where path =~ "service" | first | get text)
	assert str contains $svc "\nType=oneshot\nExecStart=/bin/bash /usr/local/lib/pronto/docker-gc.sh\nNice=19\nIOSchedulingClass=idle\n"
	let timer = ($files | where path =~ "timer" | first | get text)
	assert str contains $timer "\nOnCalendar=hourly\nPersistent=true\n\n[Install]\nWantedBy=timers.target\n"
	let other = (render {dockerGC: {minAgeHours: 12, refPattern: "^reg:5000/", buildCacheGB: 10, capGB: 50, onCalendar: "*:0/30"}})
	assert str contains ($other | where path =~ "env" | first | get text) "PATTERN='^reg:5000/'\nMIN_AGE_HOURS=12\nBUILD_CACHE_GB=10\nCAP_GB=50\n"
	assert str contains ($other | where path =~ "timer" | first | get text) "OnCalendar=*:0/30\n"
}

def test_the_cleanup_picks_only_old_matching_tags_and_keeps_one_it_cannot_read [] {
	print "test the cleanup lists only old localhost tags, and keeps one whose time it cannot read..."
	let r = (run-gc (defaults) [
		["localhost:5000/studio-web:a" 7]
		["localhost:5000/studio-web:b" 5]
		["localhost:32000/brawl-chess-auth:latest" 200]
		["localhost:5000/offset:old" "2020-01-02T03:04:05.5-03:00"]
		["localhost:5000/zero:a" "0001-01-01 00:00:00 +0000 UTC"]
		["localhost:5000/empty:a" ""]
		["localhost:5000/junk:a" "yesterday"]
		["localhost:5000/untagged:<none>" 200]
		["postgres:18" 200]
		["ghcr.io/localhost:5000/other:a" 200]
	] ["1GB"] [] ["--dry-run"])
	assert equal $r.code 0
	assert equal $r.calls []
	assert equal $r.would ["localhost:5000/studio-web:a" "localhost:32000/brawl-chess-auth:latest" "localhost:5000/offset:old"]
}

def test_the_cleanup_goes_on_past_an_image_it_cannot_remove_and_fails_over_the_cap [] {
	print "test the cleanup goes on past an image it cannot remove, and fails over the cap..."
	let r = (run-gc (defaults) [["localhost:5000/used:a" 7] ["localhost:5000/old:a" 7] ["localhost:5000/new:a" 1]] ["80.5GB" "12kB" "0B" "39.4GB"] ["localhost:5000/used:a"] [])
	assert equal $r.code 0
	assert equal $r.calls ["image rm localhost:5000/used:a" "image rm localhost:5000/old:a" "image prune -f" "builder prune -af --max-used-space 40GB"]
	let over = (run-gc (defaults) [] ["80.7GB" "0B" "0B" "39.4GB"] [] [])
	assert equal $over.code 1
	assert str contains $over.out "over the cap of 120GB"
	# The sum is the same where the decimal mark is a comma (run-gc's stand-in awk drops the decimals unless LC_ALL is C): 80.7 + 39.4
	# is over 120 only if both decimals count.
	let comma = (run-gc (defaults) [] ["80.7GB" "0B" "0B" "39.4GB"] [] [] "pt_BR.UTF-8")
	assert equal $comma.code 1 "over the cap under a decimal-comma locale"
	assert str contains $comma.out "over the cap of 120GB"
	# A tag time no run can read would keep every image for ever, so the unit fails.
	let zero = (run-gc (defaults) [["localhost:5000/zero:a" "0001-01-01 00:00:00 +0000 UTC"]] ["1GB"] [] [])
	assert equal $zero.code 1
	assert (not ($zero.out | str contains "over the cap"))
	# The node's own values reach the job: a smaller cache and cap.
	let own = (run-gc {dockerGC: {minAgeHours: 1, refPattern: "^localhost:[0-9]+/", buildCacheGB: 10, capGB: 50, onCalendar: "hourly"}} [["localhost:5000/a:a" 2]] ["60GB"] [] [])
	assert equal $own.code 1
	assert equal $own.calls ["image rm localhost:5000/a:a" "image prune -f" "builder prune -af --max-used-space 10GB"]
}

def test_the_cleanup_never_forces_nor_prunes_images_in_use [] {
	print "test the cleanup never forces a removal nor prunes what a container uses..."
	let text = (open --raw ($here | path join docker-gc.sh))
	assert (not ($text =~ '(rmi\b|system prune|image rm [^\n]*(-f\b|--force)|(image|volume|container) prune [^\n]*(-a\b|-af|-fa|--all)|volume (rm|prune)|until=)')) "a forced or broad removal"
}

# A stand-in systemctl over files in $dir: `on` (enabled and active), `failed` (its job's last run), `needreload` (a reload is
# pending). system.slice's weight is loaded only at a daemon-reload: the reload copies the drop-in under the root into
# loaded.weight and writes the kernel's cpu.weight (100, the cgroup default, when no drop-in says one). With RELOADFAILS=1 the
# first daemon-reload fails and loads nothing; later ones work.
def fake-systemctl [dir: string] {
	mkdir ($dir | path join bin)
	'#!/bin/bash
d=$(dirname "$0")/..
echo "$*" >>"$d/systemctl.log"
loaded() { grep "^CPUWeight=" "$d/root/etc/systemd/system/system.slice.d/50-pronto-cpu.conf" 2>/dev/null | tail -n 1 | cut -d= -f2; }
case "$1" in
  is-failed) [ -e "$d/failed" ] ;;
  show)
    case "$*" in
      *-p\ CPUWeight*)
        # The weight systemd runs at: $CPUWEIGHT when the test says one, else what the last daemon-reload loaded
        # (`[not set]`, as systemd prints for a slice it has no weight for, when none was loaded).
        if [ -n "${CPUWEIGHT+set}" ]; then echo "$CPUWEIGHT"; exit 0; fi
        if [ -e "$d/loaded.weight" ]; then cat "$d/loaded.weight"; else echo "[not set]"; fi; exit 0 ;;
    esac
    # A reload is pending when systemd was told one is, or (of system.slice, whose weight lives in a drop-in) when the drop-in
    # on disk is not what was last loaded.
    if [ -e "$d/needreload" ]; then echo yes; exit 0; fi
    case "$*" in
      *system.slice*) if [ "$(loaded)" != "$(cat "$d/loaded.weight" 2>/dev/null)" ]; then echo yes; else echo no; fi; exit 0 ;;
    esac
    echo no; exit 0 ;;
  is-enabled | is-active)
    case "$*" in
      *disk-watch*)
        if [ -e "$d/watch.on" ]; then if [ "$1" = is-active ]; then echo active; else echo enabled; fi; exit 0; fi
        if [ "$1" = is-active ]; then echo inactive; exit 3; else echo disabled; exit 1; fi ;;
      *dapr-heal*)
        if [ -n "$NOTFOUND" ] && [ ! -e "$d/heal.on" ]; then if [ "$1" = is-active ]; then echo inactive; exit 3; else echo not-found; exit 4; fi; fi
        if [ -n "$UNREADABLE" ]; then echo "Failed to connect to bus" >&2; exit 1; fi
        if [ -e "$d/heal.on" ]; then if [ "$1" = is-active ]; then echo active; else echo enabled; fi; exit 0; fi
        if [ "$1" = is-active ]; then echo inactive; exit 3; else echo disabled; exit 1; fi ;;
    esac
    [ -e "$d/on" ] ;;
  disable) case "$*" in *dapr-heal*) [ -n "$KEEPON" ] || rm -f "$d/heal.on" ;; *disk-watch*) rm -f "$d/watch.on" ;; esac ;;
  enable) touch "$d/on"; case "$*" in *dapr-heal*) touch "$d/heal.on" ;; *disk-watch*) touch "$d/watch.on" ;; esac ;;
  daemon-reload)
    if [ -n "${RELOADFAILS+set}" ] && [ ! -e "$d/reload-failed" ]; then
      touch "$d/reload-failed"
      echo "systemctl: Daemon reload failed" >&2
      exit 1
    fi
    w=$(loaded)
    mkdir -p "$d/root/sys/fs/cgroup/system.slice"
    if [ -n "$w" ]; then
      echo "$w" >"$d/loaded.weight"
      echo "$w" >"$d/root/sys/fs/cgroup/system.slice/cpu.weight"
    else
      rm -f "$d/loaded.weight"
      echo 100 >"$d/root/sys/fs/cgroup/system.slice/cpu.weight"
    fi
    rm -f "$d/needreload"
    ;;
  start) if [ -n "$STARTEXIT" ]; then exit "$STARTEXIT"; fi; [ "$STAYFAILED" = 1 ] || rm -f "$d/failed" ;;
  *) ;;
esac
' | save --raw ($dir | path join bin systemctl)
	chmod 755 ($dir | path join bin systemctl)
	'#!/bin/bash
shift
exec "$@"
' | save --raw ($dir | path join bin timeout)
	chmod 755 ($dir | path join bin timeout)
	"" | save --raw ($dir | path join systemctl.log)
}

def test_apply_writes_what_drifted_and_a_second_run_finds_none [] {
	print "test apply writes the four files, reloads systemd, enables the timer, and a second run finds no drift..."
	let dir = (tmp)
	fake-systemctl $dir
	let root = ($dir | path join root)
	with-env {PATH: $"($dir | path join bin):($env.PATH | str join ':')"} {
		let first = (apply (defaults) --root $root)
		assert equal ($first | length) 5
		for f in (render (defaults)) { assert equal (open --raw ($root + $f.path)) $f.text }
		assert equal (open --raw ($root + "/usr/local/lib/pronto/docker-gc.sh") | lines | first) "#!/usr/bin/env bash"
		assert equal (ls ($root + "/etc/pronto") | length) 1 "no .new left"
		let log = (open --raw ($dir | path join systemctl.log))
		assert str contains $log "daemon-reload"
		assert str contains $log "enable --now pronto-docker-gc.timer"
		let second = (apply (defaults) --root $root)
		assert equal $second []
		# A changed value is drift in the env file alone, and the timer is not enabled again.
		let third = (apply {dockerGC: {minAgeHours: 6, refPattern: "^localhost:[0-9]+/", buildCacheGB: 30, capGB: 120, onCalendar: "hourly"}} --root $root)
		assert equal $third [$"($root)/etc/pronto/docker-gc.env differs"]
	}
	rm -rf $dir
}

def test_check_changes_nothing_and_says_every_drift [] {
	print "test --check writes and enables nothing, and says every drift..."
	let dir = (tmp)
	fake-systemctl $dir
	let root = ($dir | path join root)
	with-env {PATH: $"($dir | path join bin):($env.PATH | str join ':')"} {
		let drift = (apply (defaults) --check --root $root)
		assert equal ($drift | length) 5
		assert (not ($root | path exists)) "nothing written"
		let log = (open --raw ($dir | path join systemctl.log))
		assert (not ($log | str contains "enable --now")) "nothing enabled"
		assert (not ($log | str contains "daemon-reload"))
	}
	rm -rf $dir
}

def test_the_settings_are_written_before_the_script [] {
	print "test apply renames the env file into place before docker-gc.sh, and the units after both..."
	let dir = (tmp)
	fake-systemctl $dir
	'#!/bin/bash
d=$(dirname "$0")/..
echo "$3" >>"$d/mv.log"
exec /bin/mv "$@"
' | save --raw ($dir | path join bin mv)
	chmod 755 ($dir | path join bin mv)
	let root = ($dir | path join root)
	with-env {PATH: $"($dir | path join bin):($env.PATH | str join ':')"} {
		apply (defaults) --root $root | ignore
		let order = (open --raw ($dir | path join mv.log) | lines | where {|l| $l != ""} | each {|l| $l | str replace $root ""})
		assert equal $order ["/etc/pronto/docker-gc.env" "/usr/local/lib/pronto/docker-gc.sh" "/etc/systemd/system/pronto-docker-gc.service" "/etc/systemd/system/pronto-docker-gc.timer"]
	}
	rm -rf $dir
}

def test_a_world_writable_or_foreign_file_is_drift [] {
	print "test a settings file with the right text but mode 0666 is drift, and apply sets it back..."
	let dir = (tmp)
	fake-systemctl $dir
	let root = ($dir | path join root)
	with-env {PATH: $"($dir | path join bin):($env.PATH | str join ':')"} {
		apply (defaults) --root $root | ignore
		chmod 666 ($root + "/etc/pronto/docker-gc.env")
		let drift = (apply (defaults) --check --root $root)
		assert equal ($drift | length) 1
		assert str contains ($drift | first) "docker-gc.env has mode and owner"
		apply (defaults) --root $root | ignore
		assert equal (apply (defaults) --check --root $root) []
	}
	rm -rf $dir
}

def mode-of [path: string]: nothing -> string {
	let r = (do { ^stat -c '%a' $path } | complete)
	if $r.exit_code == 0 { $r.stdout | str trim } else { ^stat -f '%Lp' $path | str trim }
}

def test_the_folders_the_files_go_into_are_checked_too [] {
	print "test the folders under /etc/pronto and /usr/local/lib/pronto are drift for a wrong mode or owner, apply sets them to 755 and the owner, and a right one or a missing one says nothing of its own..."
	let dir = (tmp)
	fake-systemctl $dir
	let root = ($dir | path join root)
	let bin = ($dir | path join bin)
	let folders = [($root + "/etc/pronto") ($root + "/usr/local/lib/pronto")]
	let said = {|drift: list<string>, f: string| $drift | where {|d| $d | str starts-with $"($f) has mode and owner" } }
	with-env {PATH: $"($bin):($env.PATH | str join ':')"} {
		# Missing: the files are the drift; the folder says nothing of its own, and apply makes it.
		let before = (apply (defaults) --check --root $root)
		for f in $folders { assert equal (do $said $before $f) [] "a missing folder is the files' drift" }
		apply (defaults) --root $root | ignore
		# Correct: nothing.
		assert equal (apply (defaults) --check --root $root) [] "folders at 755 and the owner are not drift"
		# A wrong mode, in either folder.
		for f in $folders {
			chmod 777 $f
			let drift = (apply (defaults) --check --root $root)
			assert equal ($drift | length) 1
			assert equal (do $said $drift $f | length) 1
			assert str contains ($drift | first) "not 755"
			assert equal (mode-of $f) "777" "--check changes nothing"
			assert equal (apply (defaults) --root $root | length) 1
			assert equal (mode-of $f) "755" "apply puts the mode right"
			assert equal (apply (defaults) --check --root $root) []
		}
		# A folder with the setgid bit, under a chmod that keeps it for a plain 755 (as GNU chmod does), is put right and clean on the next check.
		# So is a folder made under a setgid parent, which a mkdir stand-in gives the parent's bit (as Linux does).
		'#!/bin/sh
case "$1" in [0-7][0-7][0-7]) if [ -d "$2" ] && [ -g "$2" ]; then /bin/chmod "$1" "$2" && exec /bin/chmod g+s "$2"; fi ;; esac
exec /bin/chmod "$@"
' | save --raw --force ($bin | path join chmod)
		'#!/bin/sh
for last; do :; done
[ -d "$last" ] && exit 0
/bin/mkdir "$@" || exit $?
if [ -g "$(dirname "$last")" ]; then /bin/chmod g+s "$last"; fi
exit 0
' | save --raw --force ($bin | path join mkdir)
		# BSD stat leaves the setgid bit out of %Lp, which GNU stat's %a keeps: a stat that reads like GNU's, so that the bit is seen here as on a node.
		'#!/bin/sh
out=$(/usr/bin/stat "$@" 2>/dev/null) && { printf "%s\n" "$out"; exit 0; }
[ "$1" = -c ] || exec /usr/bin/stat "$@"
/usr/bin/stat -f "$(echo "$2" | sed "s/%a/%Mp%Lp/;s/%U/%Su/;s/%G/%Sg/")" "$3" | sed "s/^0*\([0-7]\)/\1/"
' | save --raw --force ($bin | path join stat)
		# A chown that leaves the bits alone (the real one may clear them, which hides a chmod that keeps them), and says what it was asked.
		'#!/bin/sh
echo "chown $*" >> "$(dirname "$0")/../order.log"
exit 0
' | save --raw --force ($bin | path join chown)
		chmod 755 ($bin | path join chmod) ($bin | path join mkdir) ($bin | path join stat) ($bin | path join chown)
		for f in $folders {
			chmod 2755 $f
			assert equal (mode-of $f) "2755"
			assert equal (apply (defaults) --check --root $root | length) 1
			assert equal (apply (defaults) --root $root | length) 1
			assert equal (mode-of $f) "755" "the special bits are cleared"
			assert equal (apply (defaults) --check --root $root) [] "and the next check is clean"
		}
		let root4 = ($dir | path join root4)
		mkdir ($root4 + "/etc") ($root4 + "/usr/local/lib")
		chmod 2755 ($root4 + "/etc") ($root4 + "/usr/local/lib")
		"" | save --raw --force ($dir | path join order.log)
		apply (defaults) --root $root4 | ignore
		let made = (open --raw ($dir | path join order.log) | lines)
		for f in [($root4 + "/etc/pronto") ($root4 + "/usr/local/lib/pronto")] {
			assert equal (mode-of $f) "755" "made under a setgid parent, at 755"
			assert equal ($made | where {|l| $l == $"chown (id -un):(id -gn) ($f)" } | length) 1 "a folder made here is given to the owner of the files, once"
		}
		assert equal (apply (defaults) --check --root $root4) []
		rm ($bin | path join chmod) ($bin | path join mkdir) ($bin | path join stat) ($bin | path join chown)
		# A wrong owner: a stat that reads one folder as another user's, and a chown that says what it was asked.
		'#!/bin/sh
out=$(/usr/bin/stat "$@") || exit $?
if [ "$3" = "$FOREIGN" ]; then printf "%s\n" "$out" | sed "s/ [^ :]*:/ someone-else:/"; else printf "%s\n" "$out"; fi
' | save --raw --force ($bin | path join stat)
		'#!/bin/sh
echo "chown $*" >> "$(dirname "$0")/../order.log"
' | save --raw --force ($bin | path join chown)
		chmod 755 ($bin | path join stat) ($bin | path join chown)
		for f in $folders {
			rm -f ($dir | path join order.log)
			with-env {FOREIGN: $f} {
				let drift = (apply (defaults) --check --root $root)
				assert equal ($drift | length) 1
				assert equal (do $said $drift $f | length) 1
				assert str contains ($drift | first) "someone-else"
				assert equal (apply (defaults) --root $root | length) 1
			}
			let asked = (open --raw ($dir | path join order.log) | str trim)
			assert equal $asked $"chown (id -un):(id -gn) ($f)" "apply gives the folder to the owner of the files"
		}
		let f = ($folders | first)
		# One run with a folder wrong in mode and owner and a file that changed: the folder is put right before the file goes into it.
		# The mv stand-in says the folder's mode at the moment each file is written.
		'#!/bin/sh
echo "write $3 $(ls -ld "$(dirname "$3")" | cut -c1-10)" >> "$(dirname "$0")/../order.log"
exec /bin/mv "$@"
' | save --raw --force ($bin | path join mv)
		chmod 755 ($bin | path join mv)
		"changed\n" | save --raw --force ($f + "/docker-gc.env")
		chmod 777 $f
		rm ($dir | path join order.log)
		with-env {FOREIGN: $f} { apply (defaults) --root $root | ignore }
		let order = (open --raw ($dir | path join order.log) | lines | where {|l| $l | str contains $f })
		assert (($order | first) | str starts-with "chown ") "the folder is repaired before any file is written into it"
		assert equal ($order | get 1) $"write ($f)/docker-gc.env drwxr-xr-x" "the file is written into a folder already at 755"
		rm ($bin | path join mv)
		# A chown that fails is an error, and the mode is not touched after it.
		'#!/bin/sh
echo "chown: not permitted" >&2
exit 1
' | save --raw --force ($bin | path join chown)
		chmod 777 $f
		let msg = (with-env {FOREIGN: $f} { try { apply (defaults) --root $root; "no error" } catch {|e| $e.msg } })
		assert str contains $msg "setting the mode and owner of"
		assert equal (mode-of $f) "777" "the mode is left alone when the owner could not be set"
		chmod 755 $f
		rm ($bin | path join stat) ($bin | path join chown)
		# A job whose last run failed is run again after a folder is put right, with no systemd reload.
		let root3 = ($dir | path join root3)
		apply (defaults) --root $root3 | ignore
		chmod 777 ($root3 + "/etc/pronto")
		"" | save --raw ($dir | path join failed)
		"" | save --raw --force ($dir | path join systemctl.log)
		(defaults) | to json | save --raw --force ($dir | path join host.json)
		let again = (^$nu.current-exe ($here | path join host.nu) apply ($dir | path join host.json) --root $root3 | complete)
		assert str contains $again.stdout "running pronto-docker-gc.service again"
		let calls = (open --raw ($dir | path join systemctl.log))
		assert str contains $calls "start pronto-docker-gc.service"
		assert (not ($calls | str contains "daemon-reload")) "a folder repair adds no reload"
		# A missing folder is made at 755 whatever the umask of whoever runs apply, and says nothing of its own.
		let root2 = ($dir | path join root2)
		let run = (^bash -c $'umask 002; exec "($nu.current-exe)" "($here | path join host.nu)" apply "($dir | path join host.json)" --root "($root2)"' | complete)
		assert equal $run.exit_code 0 $run.stderr
		assert (not ($run.stdout | str contains "has mode and owner")) "a folder made here is not drift"
		for f in [($root2 + "/etc/pronto") ($root2 + "/usr/local/lib/pronto")] { assert equal (mode-of $f) "755" "made at 755 under umask 002" }
	}
	rm -rf $dir
}

def test_an_invalid_host_leaves_the_root_untouched [] {
	print "test a host #Host refuses is refused before any folder or file is made..."
	let dir = (tmp)
	fake-systemctl $dir
	let root = ($dir | path join root)
	with-env {PATH: $"($dir | path join bin):($env.PATH | str join ':')"} {
		let msg = (try { apply {dockerGC: ((defaults).dockerGC | merge {capGB: 10})} --root $root; "no error" } catch {|e| $e.msg })
		assert str contains $msg "is not what #Host allows"
		assert (not ($root | path exists)) "nothing was made"
	}
	rm -rf $dir
}

def test_a_link_or_a_plain_file_at_a_folder_path_is_refused [] {
	print "test a symbolic link or a plain file where a folder should be is an error, for --check too, and nothing is changed..."
	let dir = (tmp)
	fake-systemctl $dir
	# The bad path is /etc/pronto, or /usr/local/lib/pronto with /etc/pronto a folder at 777 that must be left at 777, or missing and still missing.
	for case in [
		{kind: "link", bad: "/etc/pronto", want: "is a symbolic link, not a folder"}
		{kind: "file", bad: "/etc/pronto", want: "is not a folder"}
		{kind: "link-late", bad: "/usr/local/lib/pronto", want: "is a symbolic link, not a folder"}
		{kind: "file-late", bad: "/usr/local/lib/pronto", want: "is not a folder"}
		{kind: "link-bare", bad: "/usr/local/lib/pronto", want: "is a symbolic link, not a folder"}
		{kind: "file-bare", bad: "/usr/local/lib/pronto", want: "is not a folder"}
	] {
		let root = ($dir | path join $case.kind)
		let late = ($case.kind | str ends-with "-late")
		let bare = ($case.kind | str ends-with "-bare")
		let elsewhere = ($dir | path join $"elsewhere-($case.kind)")
		mkdir ($root + "/etc") ($root + "/usr/local/lib") $elsewhere
		chmod 700 $elsewhere
		if $late { mkdir ($root + "/etc/pronto"); chmod 777 ($root + "/etc/pronto") }
		if ($case.kind | str starts-with "link") { ^ln -s $elsewhere ($root + $case.bad) } else { "x" | save --raw ($root + $case.bad) }
		with-env {PATH: $"($dir | path join bin):($env.PATH | str join ':')"} {
			for check in [true false] {
				let msg = (try { if $check { apply (defaults) --check --root $root } else { apply (defaults) --root $root }; "no error" } catch {|e| $e.msg })
				assert str contains $msg $case.want $"($case.kind), check ($check)"
			}
		}
		assert equal (mode-of $elsewhere) "700" "the link's target is not touched"
		if $late {
			assert equal (mode-of ($root + "/etc/pronto")) "777" "the other folder is not repaired before the refusal"
		} else if $bare {
			assert (not (($root + "/etc/pronto") | path exists)) "the other folder is not made before the refusal"
		} else {
			assert (not (($root + "/usr/local/lib/pronto") | path exists)) "the other folder is not made"
		}
		assert (not (($root + "/etc/systemd") | path exists)) "no file is written"
	}
	rm -rf $dir
}

def test_the_mode_and_owner_comparison_of_a_node [] {
	print "test the comparison a real node uses (root \"\"): the mode and the whole owner, group included; under --root the user alone..."
	assert (mode-and-owner-match "755 root:root" "755" "root:root" "")
	assert (not (mode-and-owner-match "755 root:wheel" "755" "root:root" "")) "a wrong group"
	assert (not (mode-and-owner-match "775 root:root" "755" "root:root" "")) "a wrong mode"
	assert (not (mode-and-owner-match "755 someone:root" "755" "root:root" "")) "a wrong user"
	assert (mode-and-owner-match "755 bruno:staff" "755" "bruno:wheel" "/r") "under --root the group may differ"
	assert (not (mode-and-owner-match "755 other:wheel" "755" "bruno:wheel" "/r")) "under --root the user may not"
	assert (not (mode-and-owner-match "755 operator:staff" "755" "root:root" "")) "a file the operator owns is not root's"
}

# A stand-in id that answers for a user (uid, name, group), and for root (`id -un 0`, `id -gn 0`) with the root group of the
# machine it plays; a stand-in sudo that runs its command as root; a stand-in ssh that runs the remote command here.
def fake-who [dir: string, root_group: string] {
	mkdir ($dir | path join bin)
	'#!/bin/sh
case "$1" in
	-u) echo "${FAKE_UID:-1000}" ;;
	-un) if [ -n "$2" ]; then echo root; else echo "${FAKE_USER:-operator}"; fi ;;
	-gn) if [ -n "$2" ]; then echo "$ROOT_GROUP"; else echo "${FAKE_GROUP:-staff}"; fi ;;
esac
' | save --raw --force ($dir | path join bin id)
	'#!/bin/sh
FAKE_UID=0 FAKE_USER=root FAKE_GROUP=$ROOT_GROUP exec "$@"
' | save --raw --force ($dir | path join bin sudo)
	'#!/bin/sh
for last; do :; done
exec sh -c "$last"
' | save --raw --force ($dir | path join bin ssh)
	chmod 755 ($dir | path join bin id) ($dir | path join bin sudo) ($dir | path join bin ssh)
}

def test_the_files_belong_to_root_unless_a_root_folder_stands_in [] {
	print "test the owner is root's, whoever runs it, locally and with --node; under --root it is the user's; a local apply that is not root is refused..."
	let dir = (tmp)
	for group in ["root" "wheel"] {
		fake-who $dir $group
		with-env {PATH: $"($dir | path join bin):($env.PATH | str join ':')", ROOT_GROUP: $group} {
			with-env {FAKE_UID: "0", FAKE_USER: "root", FAKE_GROUP: $group} {
				assert equal (files-owner "" "") $"root:($group)" "run as root, here"
			}
			# An operator who is not root: the owner is still root's, over ssh and sudo.
			assert equal (files-owner "ops@node" "") $"root:($group)" "run by an operator, with --node"
			let msg = (try { files-owner "" ""; "accepted" } catch {|e| $e.msg })
			assert str contains $msg "must run as root"
			assert str contains $msg "nothing was changed"
			# A staging folder: the user who runs it.
			assert equal (files-owner "" "/stage") "operator:staff" "--root, here"
		}
	}
	rm -rf $dir
}

def test_a_hand_edited_host_cannot_carry_a_quote_into_the_files [] {
	print "test render and apply vet the values against #Host: a quote or a newline never reaches the script's settings or a unit..."
	for bad in [{refPattern: "^a'; touch /tmp/x; '"} {onCalendar: "hourly\nExecStart=/bin/sh"} {capGB: 10}] {
		let host = {dockerGC: ((defaults).dockerGC | merge $bad)}
		let msg = (try { render $host | ignore; "accepted" } catch {|e| $e.msg })
		assert str contains $msg "is not what #Host allows" $"($bad)"
	}
}

def test_an_invalid_reference_pattern_is_refused [] {
	print "test a refPattern bash cannot compile is refused, not read as matching no tag..."
	for bad in ["^[" "^(a" "^a{2,1}"] {
		let msg = (try { render {dockerGC: ((defaults).dockerGC | merge {refPattern: $bad})} | ignore; "accepted" } catch {|e| $e.msg })
		assert str contains $msg "not a valid bash ERE" $bad
	}
	render (defaults) | ignore
}

def test_a_failed_job_makes_apply_exit_non_zero [] {
	print "test apply exits 1 when the job's last run failed, which writing files does not clear..."
	let dir = (tmp)
	fake-systemctl $dir
	let root = ($dir | path join root)
	(defaults) | to json | save --raw ($dir | path join host.json)
	let run = {|| with-env {PATH: $"($dir | path join bin):($env.PATH | str join ':')"} { ^$nu.current-exe ($here | path join host.nu) apply ($dir | path join host.json) --root $root | complete } }
	assert equal (do $run).exit_code 0
	"" | save --raw ($dir | path join failed)
	let r = (do $run)
	assert equal $r.exit_code 1
	assert str contains $r.stderr "the job's last run failed"
	rm -rf $dir
}

def test_a_pending_daemon_reload_is_drift_and_is_done_though_every_file_matches [] {
	print "test units written but not reloaded (every file matches) are drift for --check, and apply reloads without writing..."
	let dir = (tmp)
	fake-systemctl $dir
	let root = ($dir | path join root)
	with-env {PATH: $"($dir | path join bin):($env.PATH | str join ':')"} {
		apply (defaults) --root $root | ignore
		assert equal (apply (defaults) --check --root $root) [] "reloaded and in step"
		# A run that wrote the units and stopped before daemon-reload: the files match, systemd runs the old ones.
		# system.slice is asked of systemd too, whatever the host says of it.
		"" | save --raw ($dir | path join needreload)
		let drift = (apply (defaults) --check --root $root)
		assert equal $drift ["pronto-docker-gc.service needs a daemon-reload" "pronto-docker-gc.timer needs a daemon-reload" "system.slice needs a daemon-reload"]
		assert (($dir | path join needreload) | path exists) "--check reloads nothing"
		let before = (open --raw ($dir | path join systemctl.log) | lines | where {|l| $l == "daemon-reload"} | length)
		let done = (apply (defaults) --root $root)
		assert equal ($done | length) 3
		let after = (open --raw ($dir | path join systemctl.log) | lines | where {|l| $l == "daemon-reload"} | length)
		assert equal $after ($before + 1)
		assert equal (apply (defaults) --check --root $root) [] "nothing pending after the reload"
	}
	rm -rf $dir
}

def test_a_failed_job_is_run_again_when_files_were_written [] {
	print "test a job that failed is run again once its files are set right, and a repair exits 0 and says set; one that fails again exits 1..."
	for stay in ["0" "1"] {
		let dir = (tmp)
		fake-systemctl $dir
		let root = ($dir | path join root)
		(defaults) | to json | save --raw ($dir | path join host.json)
		# The settings drifted (the cause of the failure) and the job's last run failed.
		with-env {PATH: $"($dir | path join bin):($env.PATH | str join ':')"} { apply (defaults) --root $root | ignore }
		"# drifted\n" | save --force --raw ($root + "/etc/pronto/docker-gc.env")
		"" | save --raw ($dir | path join failed)
		let r = (with-env {PATH: $"($dir | path join bin):($env.PATH | str join ':')", STAYFAILED: $stay} { ^$nu.current-exe ($here | path join host.nu) apply ($dir | path join host.json) --root $root | complete })
		assert str contains (open --raw ($dir | path join systemctl.log)) "start pronto-docker-gc.service"
		if $stay == "0" {
			assert equal $r.exit_code 0
			assert str contains $r.stdout "node-host: set as #Host says"
		} else {
			assert equal $r.exit_code 1
			assert str contains $r.stderr "set, but the job's last run still fails"
		}
		rm -rf $dir
	}
	# The run again is told apart by its exit: 124 (timeout) is still running, anything else is a failed start; both exit 1.
	for code in ["124" "1"] {
		let dir = (tmp)
		fake-systemctl $dir
		let root = ($dir | path join root)
		(defaults) | to json | save --raw ($dir | path join host.json)
		with-env {PATH: $"($dir | path join bin):($env.PATH | str join ':')"} { apply (defaults) --root $root | ignore }
		"# drifted\n" | save --force --raw ($root + "/etc/pronto/docker-gc.env")
		"" | save --raw ($dir | path join failed)
		let r = (with-env {PATH: $"($dir | path join bin):($env.PATH | str join ':')", STARTEXIT: $code} { ^$nu.current-exe ($here | path join host.nu) apply ($dir | path join host.json) --root $root | complete })
		assert equal $r.exit_code 1 $"start exit ($code)"
		if $code == "124" { assert str contains $r.stdout "still running after 600 s" }
		rm -rf $dir
	}
	# Nothing written and a failed job: it is not run again, the exit is 1, and "set" is not said.
	let dir = (tmp)
	fake-systemctl $dir
	let root = ($dir | path join root)
	(defaults) | to json | save --raw ($dir | path join host.json)
	with-env {PATH: $"($dir | path join bin):($env.PATH | str join ':')"} { apply (defaults) --root $root | ignore }
	"" | save --raw ($dir | path join failed)
	let r = (with-env {PATH: $"($dir | path join bin):($env.PATH | str join ':')"} { ^$nu.current-exe ($here | path join host.nu) apply ($dir | path join host.json) --root $root | complete })
	assert equal $r.exit_code 1
	assert str contains $r.stderr "nothing to write, but the job's last run failed"
	assert (not (open --raw ($dir | path join systemctl.log) | str contains "start pronto-docker-gc.service"))
	rm -rf $dir
}

def test_a_stale_new_file_is_replaced_not_reused [] {
	print "test a .new file left by an earlier run (another owner or mode) is never reused: the write goes to a temp file of its own..."
	let dir = (tmp)
	fake-systemctl $dir
	let root = ($dir | path join root)
	mkdir ($root + "/etc/pronto")
	"stale\n" | save --raw ($root + "/etc/pronto/docker-gc.env.new")
	chmod 666 ($root + "/etc/pronto/docker-gc.env.new")
	with-env {PATH: $"($dir | path join bin):($env.PATH | str join ':')"} {
		apply (defaults) --root $root | ignore
		assert equal (apply (defaults) --check --root $root) [] "the env file is whole, mode 644"
	}
	assert equal (open --raw ($root + "/etc/pronto/docker-gc.env.new")) "stale\n" "the stale file was not the write's"
	rm -rf $dir
}

# A `mv` that says what it renames (its source and its destination) and runs the real one; it fails for a destination
# ending in $fail_on, when that is given.
def fake-mv [dir: string, --fail-on: string = ""] {
	let fail = if $fail_on == "" { "" } else { $"case \"$3\" in *($fail_on)) exit 1 ;; esac\n" }
	$"#!/bin/bash\nd=$\(dirname \"$0\"\)/..\necho \"$2 $3\" >>\"$d/mv.log\"\n($fail)exec /bin/mv \"$@\"\n" | save --raw ($dir | path join bin mv)
	chmod 755 ($dir | path join bin mv)
}

def test_two_writers_of_one_file_never_share_a_temp_path [] {
	print "test two applies that write the same destination use different temp files, each in the destination's folder, and leave none..."
	let dir = (tmp)
	fake-systemctl $dir
	fake-mv $dir
	let root = ($dir | path join root)
	let other = {dockerGC: {minAgeHours: 6, refPattern: "^localhost:[0-9]+/", buildCacheGB: 30, capGB: 120, onCalendar: "hourly"}, imageCron: {remove: []}}
	with-env {PATH: $"($dir | path join bin):($env.PATH | str join ':')"} {
		apply (defaults) --root $root | ignore
		apply $other --root $root | ignore
	}
	let env_file = ($root + "/etc/pronto/docker-gc.env")
	let temps = (open --raw ($dir | path join mv.log) | lines | where {|l| $l != "" } | split column " " src dst | where dst == $env_file | get src)
	assert equal ($temps | length) 2 "the env file was renamed into place twice"
	assert ($temps.0 != $temps.1) "two writers of one destination share a temp path"
	for t in $temps { assert equal ($t | path dirname) ($env_file | path dirname) "the temp file is beside the destination" }
	assert equal (ls ($root + "/etc/pronto") -a | get name) [$env_file] "no temp file is left"
	rm -rf $dir
}

def test_a_write_that_fails_leaves_no_temp_file_and_the_old_file [] {
	print "test a write that fails at the rename, or at the chmod, leaves no temp file and keeps the old file..."
	for step in [mv chmod] {
		let dir = (tmp)
		fake-systemctl $dir
		let root = ($dir | path join root)
		with-env {PATH: $"($dir | path join bin):($env.PATH | str join ':')"} { apply (defaults) --root $root | ignore }
		let env_file = ($root + "/etc/pronto/docker-gc.env")
		let before = (open --raw $env_file)
		if $step == "mv" { fake-mv $dir --fail-on "docker-gc.env" } else {
			'#!/bin/bash
case "$2" in *docker-gc.env*) exit 1 ;; esac
exec /bin/chmod "$@"
' | save --raw ($dir | path join bin chmod)
			chmod 755 ($dir | path join bin chmod)
		}
		let changed = {dockerGC: {minAgeHours: 6, refPattern: "^localhost:[0-9]+/", buildCacheGB: 30, capGB: 120, onCalendar: "hourly"}, imageCron: {remove: []}}
		let msg = (with-env {PATH: $"($dir | path join bin):($env.PATH | str join ':')"} { try { apply $changed --root $root; "no error" } catch {|e| $e.msg } })
		assert str contains $msg "writing" $"($step): the failed write is an error"
		assert equal (open --raw $env_file) $before $"($step): the old file is kept"
		assert equal (ls ($root + "/etc/pronto") -a | get name) [$env_file] $"($step): no temp file is left"
		rm -rf $dir
	}
}

def test_a_login_that_fails_is_an_error_not_an_answer [] {
	print "test an ssh that fails (255) when asked whether the timer runs is an error, never read as not failed or not enabled..."
	let dir = (tmp)
	fake-systemctl $dir
	# Over a fake ssh, so the script is single-quoted for the node's shell as in production; its systemctl is-* queries fail as a lost login does.
	'#!/bin/bash
d=$(dirname "$0")/..
while [ "$1" = -o ]; do shift 2; done
shift
case "$1" in *is-failed*|*is-enabled*|*NeedDaemonReload*) exit 255 ;; esac
exec bash -c "$1"
' | save --raw ($dir | path join bin ssh)
	chmod 755 ($dir | path join bin ssh)
	'#!/bin/bash
exec "$@"
' | save --raw ($dir | path join bin sudo)
	chmod 755 ($dir | path join bin sudo)
	let root = ($dir | path join root)
	with-env {PATH: $"($dir | path join bin):($env.PATH | str join ':')"} {
		let msg = (try { apply (defaults) --node fake --root $root; "no error" } catch {|e| $e.msg })
		assert str contains $msg "asking whether"
		# What it wrote before asking is whole: the files are as #Host says.
		for f in (render (defaults)) { assert equal (open --raw ($root + $f.path)) $f.text }
	}
	rm -rf $dir
}

def test_a_file_is_read_in_one_login [] {
	print "test a file's content, mode and owner are read in one ssh login, and a failed login is an error, never an absent file..."
	let dir = (tmp)
	fake-who $dir "root"
	# A stand-in ssh that logs each login, then runs the remote command here; its stat fails when told to.
	'#!/bin/bash
echo login >> "$(dirname "$0")/../logins.log"
while [ "$1" = -o ]; do shift 2; done
shift
exec bash -c "$1"
' | save --raw --force ($dir | path join bin ssh)
	chmod 755 ($dir | path join bin ssh)
	let file = ($dir | path join f.txt)
	"a\n\nb" | save --raw $file
	chmod 640 $file
	with-env {PATH: $"($dir | path join bin):($env.PATH | str join ':')"} {
		let r = (read-file fake $file)
		assert equal $r.text "a\n\nb" "content kept exactly, without a trailing newline"
		assert ($r.meta | str starts-with "640 ")
		assert equal (open --raw ($dir | path join logins.log) | lines | length) 1 "one login for the file"
		"" | save --raw --force $file
		assert equal (read-file fake $file | get text) "" "an empty file"
		assert equal (read-file fake ($dir | path join nope) | values) ["" ""] "absent reads as empty"
		# A stat that fails is an error, not an absent file.
		'#!/bin/sh
exit 1
' | save --raw --force ($dir | path join bin stat)
		chmod 755 ($dir | path join bin stat)
		let msg = (try { read-file fake $file; "no error" } catch {|e| $e.msg })
		assert str contains $msg "reading"
		# A cat that fails half way, and an ssh that fails (255), are errors too.
		rm -f ($dir | path join bin stat)
		"#!/bin/sh\nprintf part\nexit 1\n" | save --raw --force ($dir | path join bin cat)
		chmod 755 ($dir | path join bin cat)
		assert str contains (try { read-file fake $file; "no error" } catch {|e| $e.msg }) "reading"
		"#!/bin/sh\nexit 255\n" | save --raw --force ($dir | path join bin ssh)
		assert str contains (try { read-file fake $file; "no error" } catch {|e| $e.msg }) "reading"
	}
	rm -rf $dir
}

def test_a_failed_reload_query_is_an_error_not_no_reload [] {
	print "test an ssh that fails when asked whether a unit needs a daemon-reload is an error, never read as none needed..."
	let dir = (tmp)
	fake-systemctl $dir
	'#!/bin/bash
while [ "$1" = -o ]; do shift 2; done
shift
case "$1" in *NeedDaemonReload*) echo "ssh: connection lost" >&2; exit 255 ;; esac
exec bash -c "$1"
' | save --raw ($dir | path join bin ssh)
	chmod 755 ($dir | path join bin ssh)
	'#!/bin/bash
exec "$@"
' | save --raw ($dir | path join bin sudo)
	chmod 755 ($dir | path join bin sudo)
	with-env {PATH: $"($dir | path join bin):($env.PATH | str join ':')"} {
		let msg = (try { apply (defaults) --node fake --root ($dir | path join root); "no error" } catch {|e| $e.msg })
		assert str contains $msg "needs a daemon-reload"
	}
	rm -rf $dir
}

def test_the_cleanup_stops_on_a_pattern_bash_cannot_compile [] {
	print "test docker-gc.sh itself fails on an invalid PATTERN, before it looks at a single tag..."
	let dir = (tmp)
	"PATTERN='^['\nMIN_AGE_HOURS=6\nBUILD_CACHE_GB=40\nCAP_GB=120\n" | save --raw ($dir | path join gc.env)
	'#!/bin/bash
echo "$*" >>"$(dirname "$0")/calls"
echo "localhost:5000/a:a"
' | save --raw ($dir | path join docker)
	chmod 755 ($dir | path join docker)
	let r = (with-env {PATH: $"($dir):/usr/bin:/bin", DOCKER_GC_ENV: ($dir | path join gc.env)} { ^/bin/bash ($here | path join docker-gc.sh) | complete })
	assert equal $r.exit_code 1
	assert str contains $r.stderr "PATTERN is not a valid regular expression"
	assert (not (($dir | path join calls) | path exists)) "docker was never called"
	rm -rf $dir
}

def test_a_failed_last_run_is_drift [] {
	print "test a job whose last run failed is drift --check reports, and enabling the timer does not clear..."
	let dir = (tmp)
	fake-systemctl $dir
	let root = ($dir | path join root)
	with-env {PATH: $"($dir | path join bin):($env.PATH | str join ':')"} {
		apply (defaults) --root $root | ignore
		"" | save --raw ($dir | path join failed)
		let drift = (apply (defaults) --check --root $root)
		assert equal $drift ["pronto-docker-gc.service failed its last run"]
	}
	rm -rf $dir
}

def with-heal []: nothing -> record {
	(defaults) | merge {daprHeal: {kubectl: "k3s kubectl", namespaces: ["aprende" "brawl-chess" "studio" "coach"], graceSeconds: 120, cooldownMinutes: 30, onCalendar: "*:0/5"}}
}

def test_the_dapr_sidecar_repair_is_a_second_timer_of_the_same_host [] {
	print "test a host with daprHeal also holds the repair env, script and timer, checks both timers, and finds a failed repair run..."
	let files = (render (with-heal))
	assert equal ($files | get path | last 4) ["/etc/pronto/dapr-heal.env" "/usr/local/lib/pronto/dapr-heal.sh" "/etc/systemd/system/pronto-dapr-heal.service" "/etc/systemd/system/pronto-dapr-heal.timer"]
	assert equal ($files | where path == "/etc/pronto/dapr-heal.env" | first | get text) "# pronto-plugins node/host (Dapr sidecar): what dapr-heal.sh reads, from the node's #Host daprHeal.\nKUBECTL='/usr/local/bin/k3s kubectl'\nNAMESPACES='aprende brawl-chess studio coach'\nGRACE_SECONDS=120\nCOOLDOWN_MINUTES=30\n"
	assert str contains ($files | where path == "/etc/systemd/system/pronto-dapr-heal.timer" | first | get text) "OnCalendar=*:0/5\n"
	assert str contains ($files | where path == "/etc/systemd/system/pronto-dapr-heal.service" | first | get text) "TimeoutStartSec=10min\n"
	assert equal (render (defaults) | length) 4 "a host with no daprHeal holds the cleanup's files alone"
	let dir = (tmp)
	fake-systemctl $dir
	let root = ($dir | path join root)
	with-env {PATH: $"($dir | path join bin):($env.PATH | str join ':')"} {
		assert equal (apply (with-heal) --root $root | length) 10
		let log = (open --raw ($dir | path join systemctl.log))
		assert str contains $log "enable --now pronto-docker-gc.timer"
		assert str contains $log "is-enabled --quiet pronto-dapr-heal.timer"
		assert equal (apply (with-heal) --root $root) []
		# A repair run that failed is drift, as the cleanup's is.
		touch ($dir | path join failed)
		assert equal (apply (with-heal) --root $root | length) 2 "both jobs read the one failed marker the stand-in keeps"
	}
	let bad = (try { render ((with-heal) | merge {daprHeal: {kubectl: "k3s'kubectl", namespaces: ["aprende"], graceSeconds: 120, cooldownMinutes: 30, onCalendar: "*:0/5"}}); "rendered" } catch {|e| $e.msg })
	assert str contains $bad "daprHeal is not what #Host allows"
}

def test_a_host_that_drops_daprHeal_loses_its_timer_and_files [] {
	print "test removing daprHeal is drift for --check (nothing changed) and apply disables the timer, removes its four files and reloads systemd..."
	let dir = (tmp)
	fake-systemctl $dir
	let root = ($dir | path join root)
	let heal_files = ["/etc/pronto/dapr-heal.env" "/usr/local/lib/pronto/dapr-heal.sh" "/etc/systemd/system/pronto-dapr-heal.service" "/etc/systemd/system/pronto-dapr-heal.timer"]
	with-env {PATH: $"($dir | path join bin):($env.PATH | str join ':')"} {
		apply (with-heal) --root $root | ignore
		for f in $heal_files { assert ($root + $f | path exists) $"($f) installed" }
		# --check says it, per file, and changes nothing.
		"" | save --force --raw ($dir | path join systemctl.log)
		let checked = (apply (defaults) --check --root $root)
		assert equal ($checked | length) 4
		assert str contains ($checked | first) "is installed but the host has no daprHeal"
		for f in $heal_files { assert ($root + $f | path exists) $"($f) still there after --check" }
		assert (not (open --raw ($dir | path join systemctl.log) | str contains "disable"))
		# apply disables and stops the timer, removes the files, reloads systemd.
		let applied = (apply (defaults) --root $root)
		assert equal ($applied | length) 4
		for f in $heal_files { assert (not ($root + $f | path exists)) $"($f) removed" }
		let log = (open --raw ($dir | path join systemctl.log))
		assert str contains $log "disable --now pronto-dapr-heal.timer"
		assert str contains $log "daemon-reload"
		# The cleanup's files are the host's and stay; a second run finds nothing.
		assert ($root + "/etc/pronto/docker-gc.env" | path exists)
		assert equal (apply (defaults) --root $root) []
	}
}

def test_removal_keeps_the_files_unless_systemd_says_the_timer_is_stopped [] {
	print "test removing daprHeal keeps its files when the timer is still running or its state cannot be read, and the next apply finds the drift again..."
	let heal_files = ["/etc/pronto/dapr-heal.env" "/usr/local/lib/pronto/dapr-heal.sh" "/etc/systemd/system/pronto-dapr-heal.service" "/etc/systemd/system/pronto-dapr-heal.timer"]
	for case in [[KEEPON "1" "still"] [UNREADABLE "1" "unreadable"]] {
		let dir = (tmp)
		fake-systemctl $dir
		let root = ($dir | path join root)
		with-env {PATH: $"($dir | path join bin):($env.PATH | str join ':')"} {
			apply (with-heal) --root $root | ignore
			let failed = (try { with-env {($case.0): $case.1} { apply (defaults) --root $root }; "applied" } catch {|e| $e.msg })
			assert str contains $failed $case.2 $"removal must fail: ($failed)"
			for f in $heal_files { assert ($root + $f | path exists) $"($f) kept when removal failed ($case.2)" }
			# A later apply, with systemd answering, finishes it.
			assert equal (apply (defaults) --root $root | length) 4
			for f in $heal_files { assert (not ($root + $f | path exists)) $"($f) removed on the retry" }
		}
	}
}

def test_removal_decides_a_timer_is_absent_by_its_file [] {
	print "test a timer whose file is already gone is absent whatever systemd calls it (not-found), and one whose file is there is not..."
	let dir = (tmp)
	fake-systemctl $dir
	let root = ($dir | path join root)
	with-env {PATH: $"($dir | path join bin):($env.PATH | str join ':')"} {
		apply (with-heal) --root $root | ignore
		rm -f ($root + "/etc/systemd/system/pronto-dapr-heal.timer")
		rm -f ($dir | path join heal.on)
		let applied = (with-env {NOTFOUND: "1"} { apply (defaults) --root $root })
		assert equal ($applied | length) 3
		for f in ["/etc/pronto/dapr-heal.env" "/usr/local/lib/pronto/dapr-heal.sh" "/etc/systemd/system/pronto-dapr-heal.service"] { assert (not ($root + $f | path exists)) $"($f) removed" }
	}
	# With the timer's file there, systemd saying not-found is not "disabled": the files stay.
	let dir2 = (tmp)
	fake-systemctl $dir2
	let root2 = ($dir2 | path join root)
	with-env {PATH: $"($dir2 | path join bin):($env.PATH | str join ':')"} {
		apply (with-heal) --root $root2 | ignore
		rm -f ($dir2 | path join heal.on)
		let failed = (try { with-env {NOTFOUND: "1"} { apply (defaults) --root $root2 }; "applied" } catch {|e| $e.msg })
		assert str contains $failed "is not disabled"
		assert ($root2 + "/etc/pronto/dapr-heal.env" | path exists) "files kept"
	}
}

def with-watch []: nothing -> record {
	(defaults) | merge {diskWatch: {mounts: ["/" "/var/lib/containerd" "/var/lib/rancher"], thresholdPercent: 75, renotifyMinutes: 360, notifyUrl: "https://ntfy.example.org/node-x7k2", onCalendar: "minutely"}}
}

def test_the_disk_watch_schema_names_a_channel_and_bounds_the_list [] {
	print "test diskWatch has no default channel and refuses a URL that is not https or could break its file, and critical is a short list of operator workloads..."
	assert (not (host-with "{diskWatch: {}}").ok) "no channel said: none is assumed"
	assert equal (host-with "{diskWatch: {notifyUrl: \"https://ntfy.example.org/node-x7k2\"}}").host.diskWatch (with-watch).diskWatch
	assert (not (host-with "{diskWatch: {notifyUrl: \"http://ntfy.example.org/t\"}}").ok) "a channel in the clear"
	assert (not (host-with "{diskWatch: {notifyUrl: \"https://a.org/t'x\"}}").ok) "a quote in the URL"
	assert (not (host-with "{diskWatch: {notifyUrl: \"https://a.org/t x\"}}").ok) "a space in the URL"
	assert (not (host-with "{diskWatch: {notifyUrl: \"https://a.org/t\\nx\"}}").ok) "a newline in the URL"
	assert (not (host-with "{diskWatch: {notifyUrl: \"https://a.org/t\", thresholdPercent: 100}}").ok) "a threshold of a full disk"
	assert (not (host-with "{diskWatch: {notifyUrl: \"https://a.org/t\", renotifyMinutes: 1}}").ok) "a re-notify every minute"
	assert (not (host-with "{diskWatch: {notifyUrl: \"https://a.org/t\", mounts: []}}").ok) "no mount"
	assert (not (host-with "{diskWatch: {notifyUrl: \"https://a.org/t\", mounts: [\"var\"]}}").ok) "a relative mount"
	assert (not (host-with "{diskWatch: {notifyUrl: \"https://a.org/t\", mounts: [\"/a b\"]}}").ok) "a mount with a space"
	assert (not (host-with "{diskWatch: {notifyUrl: \"https://a.org/t\", onCalendar: \"\"}}").ok) "no schedule"
	let one = "{critical: {workloads: [{namespace: \"alerts\", name: \"alerting\"}]}}"
	assert equal (host-with $one).host.critical {kubectl: "k3s kubectl", workloads: [{namespace: "alerts", kind: "Deployment", name: "alerting"}]}
	assert (not (host-with "{critical: {}}").ok) "no workload said"
	assert (not (host-with "{critical: {workloads: []}}").ok) "an empty list"
	assert (not (host-with "{critical: {workloads: [{namespace: \"studio-ana-game-1a2b3c\", name: \"web\"}]}}").ok) "a tenant's namespace"
	assert (not (host-with "{critical: {workloads: [{namespace: \"alerts\", kind: \"Pod\", name: \"a\"}]}}").ok) "a kind that is not a workload"
	let nine = (1..9 | each {|i| $"{namespace: \"ns($i)\", name: \"w($i)\"}" } | str join ", ")
	assert (not (host-with $"{critical: {workloads: [($nine)]}}").ok) "a list so long that everything is critical"
}

def test_a_host_with_diskWatch_holds_a_root_only_env_and_a_third_timer [] {
	print "test a host with diskWatch also holds its env (mode 600), script, service and timer, and checks the third timer..."
	let files = (render (with-watch))
	assert equal ($files | get path | last 4) ["/etc/pronto/disk-watch.env" "/usr/local/lib/pronto/disk-watch.sh" "/etc/systemd/system/pronto-disk-watch.service" "/etc/systemd/system/pronto-disk-watch.timer"]
	let envfile = ($files | where path == "/etc/pronto/disk-watch.env" | first)
	assert equal $envfile.mode "600" "the URL is the channel's key"
	assert equal $envfile.text "# pronto-plugins node/host (disk watch): what disk-watch.sh reads, from the node's #Host diskWatch.\nMOUNTS='/ /var/lib/containerd /var/lib/rancher'\nTHRESHOLD_PERCENT=75\nRENOTIFY_MINUTES=360\nNOTIFY_URL='https://ntfy.example.org/node-x7k2'\n"
	assert str contains ($files | where path == "/etc/systemd/system/pronto-disk-watch.timer" | first | get text) "OnCalendar=minutely\n"
	assert equal (render (defaults) | length) 4 "a host with no diskWatch holds none of its files"
	assert equal (render ((with-heal) | merge {diskWatch: (with-watch).diskWatch}) | length) 12
	let dir = (tmp)
	fake-systemctl $dir
	let root = ($dir | path join root)
	with-env {PATH: $"($dir | path join bin):($env.PATH | str join ':')"} {
		assert equal (apply (with-watch) --root $root | length) 10
		assert equal (ls -l ($root + "/etc/pronto/disk-watch.env") | first | get mode | into string) "rw-------"
		let log = (open --raw ($dir | path join systemctl.log))
		assert str contains $log "enable --now pronto-disk-watch.timer"
		assert equal (apply (with-watch) --root $root) []
		touch ($dir | path join failed)
		assert equal (apply (with-watch) --root $root | length) 2 "the watcher that failed its last run is drift"
	}
	rm -rf $dir
	let bad = (try { render ((with-watch) | merge {diskWatch: {notifyUrl: "http://x"}}); "rendered" } catch {|e| $e.msg })
	assert str contains $bad "diskWatch is not what #Host allows"
}

# A stand-in df and curl: df answers each path from `uses` ({path: "use [mount]"}, "bad" for a path it cannot read), curl records
# its arguments and fails when `curlfail` exists. Returns {code, out, posts}.
def run-watch [dir: string, host: record, uses: record, extra: record = {}]: nothing -> record {
	mkdir ($dir | path join bin)
	let envf = ($dir | path join disk-watch.env)
	(render $host | where path == "/etc/pronto/disk-watch.env" | first | get text) | save --force --raw $envf
	(($uses | items {|k, v| $"($k) ($v)" } | str join "\n") + "\n") | save --force --raw ($dir | path join uses)
	r##'#!/bin/bash
d=$(dirname "$0")/..
while read -r p u m; do
  if [ "$p" = "$2" ]; then
    [ "$u" = bad ] && { echo "df: $p: No such file or directory" >&2; exit 1; }
    echo "Filesystem 1024-blocks Used Available Capacity Mounted on"
    echo "/dev/vda1 1000 500 500 $u ${m:-$p}"
    exit 0
  fi
done <"$d/uses"
exit 1
'## | save --force --raw ($dir | path join bin df)
	r##'#!/bin/bash
d=$(dirname "$0")/..
[ -e "$d/curlfail" ] && exit 22
cat >"$d/cfg"
echo "$*" >>"$d/posts"
'## | save --force --raw ($dir | path join bin curl)
	chmod 755 ($dir | path join bin df) ($dir | path join bin curl)
	let r = (with-env {PATH: $"($dir | path join bin):/usr/bin:/bin", DISK_WATCH_STATE: ($dir | path join state)} { ^/bin/bash -c 'set -a; . "$1"; shift; exec /bin/bash "$@"' _ $envf ($here | path join disk-watch.sh) ...($extra.args? | default []) | complete })
	let posts = if ($dir | path join posts | path exists) { open --raw ($dir | path join posts) | lines } else { [] }
	let cfg = if ($dir | path join cfg | path exists) { open --raw ($dir | path join cfg) } else { "" }
	{code: $r.exit_code, out: ($r.stdout + $r.stderr), posts: $posts, cfg: $cfg}
}

def test_the_disk_watch_posts_once_a_crossing_and_again_after_the_interval [] {
	print "test the watcher posts at 76% once, nothing at 74% or while it stays over, posts again after the interval, and a crossing that ended is a new one..."
	let dir = (tmp)
	let host = (with-watch)
	let at = {|c| {"/": "40%" "/var/lib/containerd": $"($c)% /var/lib/containerd" "/var/lib/rancher": "40%"} }
	let a = (run-watch $dir $host (do $at 76))
	assert equal $a.code 0
	assert equal ($a.posts | length) 1
	assert equal $a.cfg "url = \"https://ntfy.example.org/node-x7k2\"\n" "curl reads the URL from its config on stdin"
	assert (not (($a.posts | first) | str contains "ntfy.example.org")) "the URL is not in curl's arguments, where ps and /proc show it"
	assert str contains ($a.posts | first) "-K -"
	assert str contains ($a.posts | first) "/var/lib/containerd is 76% full (alert at 75%)"
	let b = (run-watch $dir $host (do $at 76))
	assert equal ($b.posts | length) 1 "once per crossing"
	# 74% is under the line but inside the hysteresis: the same crossing, nothing posted.
	let c = (run-watch $dir $host (do $at 74))
	assert equal ($c.posts | length) 1
	# The mark is old enough: told again.
	"1\n" | save --force --raw ($dir | path join state _var_lib_containerd)
	let d = (run-watch $dir $host (do $at 80))
	assert equal ($d.posts | length) 2 "re-notified after renotifyMinutes"
	assert str contains ($d.posts | last) "80% full"
	# It falls well under and rises again: a new crossing, told at once.
	run-watch $dir $host (do $at 50) | ignore
	assert (not ($dir | path join state _var_lib_containerd | path exists)) "the mark of an ended crossing is dropped"
	let e = (run-watch $dir $host (do $at 90))
	assert equal ($e.posts | length) 3
	rm -rf $dir
	let dir2 = (tmp)
	let quiet = (run-watch $dir2 $host {"/": "74%" "/var/lib/containerd": "10%" "/var/lib/rancher": "10%"})
	assert equal $quiet.posts [] "74% posts nothing"
	assert equal $quiet.code 0
	let same = (run-watch $dir2 $host {"/": "76% /" "/var/lib/containerd": "76% /" "/var/lib/rancher": "76% /"})
	assert equal ($same.posts | length) 1 "two paths on one filesystem are one disk"
	rm -rf $dir2
	let dir3 = (tmp)
	let dry = (run-watch $dir3 $host {"/": "76%" "/var/lib/containerd": "10%" "/var/lib/rancher": "10%"} {args: ["--dry-run"]})
	assert equal $dry.posts []
	assert str contains $dry.out "would post: "
	assert (not ($dir3 | path join state | path exists)) "a dry run keeps no state"
	rm -rf $dir3
}

def test_the_disk_watch_fails_loudly_when_it_cannot_post_or_read [] {
	print "test a post that fails is tried again and fails the run, and a mount df cannot read fails it instead of going quiet..."
	let dir = (tmp)
	let host = (with-watch)
	let over = {"/": "76%" "/var/lib/containerd": "10%" "/var/lib/rancher": "10%"}
	mkdir ($dir | path join bin)
	touch ($dir | path join curlfail)
	let a = (run-watch $dir $host $over)
	assert equal $a.code 1
	assert str contains $a.out "could not post"
	assert equal (ls ($dir | path join state) | length) 0 "no mark when the post failed"
	rm -f ($dir | path join curlfail)
	let b = (run-watch $dir $host $over)
	assert equal $b.code 0
	assert equal ($b.posts | length) 1 "the next run posts"
	rm -rf $dir
	let dir2 = (tmp)
	let c = (run-watch $dir2 $host {"/": "10%" "/var/lib/containerd": "bad" "/var/lib/rancher": "10%"})
	assert equal $c.code 1
	assert str contains $c.out "cannot read /var/lib/containerd"
	rm -rf $dir2
}

def test_a_host_that_drops_diskWatch_loses_its_timer_and_files [] {
	print "test removing diskWatch is drift for --check and apply stops its timer and removes its four files..."
	let dir = (tmp)
	fake-systemctl $dir
	let root = ($dir | path join root)
	let files = ["/etc/pronto/disk-watch.env" "/usr/local/lib/pronto/disk-watch.sh" "/etc/systemd/system/pronto-disk-watch.service" "/etc/systemd/system/pronto-disk-watch.timer"]
	with-env {PATH: $"($dir | path join bin):($env.PATH | str join ':')"} {
		apply (with-watch) --root $root | ignore
		let checked = (apply (defaults) --root $root --check)
		assert equal ($checked | length) 4
		assert str contains ($checked | first) "is installed but the host has no diskWatch"
		for f in $files { assert ($root + $f | path exists) $"($f) kept by --check" }
		apply (defaults) --root $root | ignore
		for f in $files { assert (not ($root + $f | path exists)) $"($f) removed" }
		let log = (open --raw ($dir | path join systemctl.log))
		assert str contains $log "disable --now pronto-disk-watch.timer"
		assert equal (apply (defaults) --root $root) []
	}
	rm -rf $dir
}

def test_critical_workloads_are_checked_and_apply_cannot_set_them [] {
	print "test a workload that is gone or has no system critical class is drift for --check and apply, and one at the class is not..."
	let dir = (tmp)
	fake-systemctl $dir
	let root = ($dir | path join root)
	mkdir ($root + "/usr/local/bin")
	# A stand-in k3s: answers what the test wrote for the workload (name/class), nothing for one that is gone.
	r##'#!/bin/bash
d=$(dirname "$0")/../../../..
echo "$*" >>"$d/kubectl.log"
case "$*" in *"alerting"*) cat "$d/class.alerting" 2>/dev/null ;; *"vector"*) cat "$d/class.vector" 2>/dev/null ;; *"broken"*) echo "the server is down" >&2; exit 1 ;; esac
exit 0
'## | save --force --raw ($root + "/usr/local/bin/k3s")
	chmod 755 ($root + "/usr/local/bin/k3s")
	let host = ((defaults) | merge {critical: {kubectl: "k3s kubectl", workloads: [{namespace: "alerts", kind: "Deployment", name: "alerting"} {namespace: "logging", kind: "DaemonSet", name: "vector"}]}})
	with-env {PATH: $"($dir | path join bin):($env.PATH | str join ':')"} {
		apply $host --root $root | ignore
		"alerting/system-cluster-critical" | save --force --raw ($dir | path join class.alerting)
		"vector/" | save --force --raw ($dir | path join class.vector)
		let d = (apply $host --root $root --check)
		assert equal ($d | length) 1
		assert str contains ($d | first) "logging/daemonset/vector runs under priority class '', not system-cluster-critical or system-node-critical"
		assert (($d | first) | str ends-with "not set by apply)")
		"vector/system-node-critical" | save --force --raw ($dir | path join class.vector)
		assert equal (apply $host --root $root --check) [] "both at a system class"
		rm -f ($dir | path join class.vector)
		let gone = (apply $host --root $root --check)
		assert str contains ($gone | first) "logging/daemonset/vector does not exist"
		"alerting/high" | save --force --raw ($dir | path join class.alerting)
		assert equal (apply $host --root $root --check | length) 2 "a priority class that is not a system one"
		# A cluster that cannot answer is an error, never a clean check.
		let broken = ((defaults) | merge {critical: {kubectl: "k3s kubectl", workloads: [{namespace: "alerts", kind: "Deployment", name: "broken"}]}})
		let e = (try { apply $broken --root $root --check; "answered" } catch {|err| $err.msg })
		assert str contains $e "reading alerts/deployment/broken failed"
		assert str contains (open --raw ($dir | path join kubectl.log)) "get deployment alerting -n alerts"
	}
	rm -rf $dir
	# The vet refuses values the schema does not allow, before any ssh or kubectl.
	let bad = (try { render ((defaults) | merge {critical: {kubectl: "/tmp/evil", workloads: [{namespace: "alerts", kind: "Deployment", name: "a"}]}}); "rendered" } catch {|e| $e.msg })
	assert str contains $bad "critical is not what #Host allows"
}

def test_the_disk_watch_edges_and_failures_never_go_quiet [] {
	print "test exactly the threshold posts, a use that is no number fails the run, the other mounts are still read, and a mark that cannot be written is said..."
	let host = (with-watch)
	let dir = (tmp)
	let at75 = (run-watch $dir $host {"/": "75%" "/var/lib/containerd": "10%" "/var/lib/rancher": "10%"})
	assert equal ($at75.posts | length) 1 "75% is the line"
	rm -rf $dir
	let dir2 = (tmp)
	let nan = (run-watch $dir2 $host {"/": "-%" "/var/lib/containerd": "76%" "/var/lib/rancher": "10%"})
	assert equal $nan.code 1 "a use that is not a number fails the run"
	assert str contains $nan.out "cannot read the use of /"
	assert equal ($nan.posts | length) 1 "the other mounts are still read and posted"
	rm -rf $dir2
	let dir3 = (tmp)
	mkdir ($dir3 | path join state _.new)
	let mark = (run-watch $dir3 $host {"/": "76%" "/var/lib/containerd": "10%" "/var/lib/rancher": "10%"})
	assert equal $mark.code 1
	assert str contains $mark.out "could not write the mark"
	rm -rf $dir3
}

def test_the_disk_watch_unit_runs_hardened_and_without_root [] {
	print "test the disk watch's service runs as a dynamic user from the env file, with a timeout and no extra rights, after the network is up..."
	let svc = (render (with-watch) | where path == "/etc/systemd/system/pronto-disk-watch.service" | first | get text)
	for line in ["After=local-fs.target network-online.target" "Wants=network-online.target" "EnvironmentFile=/etc/pronto/disk-watch.env" "TimeoutStartSec=120" "DynamicUser=yes" "StateDirectory=pronto/disk-watch" "NoNewPrivileges=yes" "ProtectSystem=strict" "ProtectHome=yes" "PrivateTmp=yes" "PrivateDevices=yes" "CapabilityBoundingSet=" "RestrictAddressFamilies=AF_INET AF_INET6 AF_UNIX" "ProtectKernelTunables=yes" "ProtectControlGroups=yes"] {
		assert ($svc | lines | any {|l| $l == $line }) $"the unit says ($line)"
	}
	let script = (open --raw ($here | path join disk-watch.sh))
	assert (not ($script | str contains ". \"$env\"")) "the script does not source the settings file"
}

def test_a_file_is_created_with_its_mode_not_widened_then_narrowed [] {
	print "test the temporary file apply writes has no group or other bits before chmod, so a secret is never readable..."
	let dir = (tmp)
	fake-systemctl $dir
	'#!/bin/bash
d=$(dirname "$0")/..
[ -d "$2" ] && exit 0
echo "$(stat -c %a "$2" 2>/dev/null || stat -f %Lp "$2")" >>"$d/new-modes"
' | save --force --raw ($dir | path join bin chmod)
	/bin/chmod 755 ($dir | path join bin chmod)
	let root = ($dir | path join root)
	with-env {PATH: $"($dir | path join bin):($env.PATH | str join ':')"} {
		apply (with-watch) --root $root | ignore
	}
	let modes = (open --raw ($dir | path join new-modes) | lines | where {|m| $m != "" })
	assert (($modes | length) >= 8) "every file went through the temporary"
	assert ($modes | all {|m| $m =~ '^[0-7]00$' }) $"no group or other bits on a temporary: ($modes)"
	rm -rf $dir
}

def test_apply_exits_1_on_critical_drift_after_writing [] {
	print "test host.nu apply (not --check) exits 1 and says so when a critical workload is not at a system class..."
	let dir = (tmp)
	fake-systemctl $dir
	let root = ($dir | path join root)
	mkdir ($root + "/usr/local/bin")
	'#!/bin/bash
exit 0
' | save --force --raw ($root + "/usr/local/bin/k3s")
	/bin/chmod 755 ($root + "/usr/local/bin/k3s")
	let hostfile = ($dir | path join host.json)
	((defaults) | merge {critical: {kubectl: "k3s kubectl", workloads: [{namespace: "alerts", kind: "Deployment", name: "alerting"}]}}) | to json | save --force --raw $hostfile
	let r = (with-env {PATH: $"($dir | path join bin):($env.PATH | str join ':')"} { ^$nu.current-exe ($here | path join host.nu) apply $hostfile --root $root | complete })
	assert equal $r.exit_code 1
	assert str contains $r.stderr "critical workload is not at a system critical priority class"
	assert str contains $r.stdout "alerts/deployment/alerting does not exist"
	rm -rf $dir
}

def test_the_alarm_rings_before_the_kubelet_evicts [] {
	print "test diskWatch's threshold must be under the line the kubelet evicts at..."
	let kubelet = "{maxPods: 150, evictionHard: {memory: \"100Mi\", nodefs: 10, nodefsInodes: 5, imagefs: 15, imagefsInodes: 5}, evictionMinimumReclaim: {nodefs: \"5Gi\", imagefs: \"5Gi\"}, imageGC: {high: 80, low: 70}}"
	let w = {|t| $"{kubelet: ($kubelet), diskWatch: {notifyUrl: \"https://a.org/t\", thresholdPercent: ($t)}}" }
	assert equal (host-with (do $w 84)).host.diskWatch.thresholdPercent 84
	assert (not (host-with (do $w 85)).ok) "at the imagefs line: the kubelet evicts at 85% used"
	assert equal (host-with $"{kubelet: ($kubelet), diskWatch: {notifyUrl: \"https://a.org/t\"}}").host.diskWatch.thresholdPercent 75 "the default is under it"
	assert equal (host-with "{diskWatch: {notifyUrl: \"https://a.org/t\", thresholdPercent: 99}}").host.diskWatch.thresholdPercent 99 "without a kubelet there is no line to read"
}

def test_the_disk_watch_lows_mounts_the_unit_hides_a_quote_and_a_threshold_past_the_kubelet [] {
	print "test a mount the unit hides, a quote or backslash in the URL, and an alarm at or past the kubelet's eviction line are refused..."
	for m in ["/home" "/home/a" "/root" "/run/user/0" "/tmp" "/tmp/x" "/var/tmp" "/dev" "/dev/shm"] {
		assert (not (host-with $"{diskWatch: {notifyUrl: \"https://a.org/t\", mounts: [\"($m)\"]}}").ok) $"($m) is hidden from the unit"
	}
	assert (host-with "{diskWatch: {notifyUrl: \"https://a.org/t\", mounts: [\"/var/lib/rancher\", \"/homestead\", \"/tmpdata\"]}}").ok "a name that only starts like one is fine"
	assert (not (host-with "{diskWatch: {notifyUrl: \"https://a.org/t\\\"x\"}}").ok) "a double quote in the URL"
	assert (not (host-with "{diskWatch: {notifyUrl: \"https://a.org/t\\\\x\"}}").ok) "a backslash in the URL"
	let kubelet = {maxPods: 150, evictionHard: {memory: "100Mi", nodefs: 10, nodefsInodes: 5, imagefs: 15, imagefsInodes: 5}, evictionMinimumReclaim: {nodefs: "5Gi", imagefs: "5Gi"}, imageGC: {high: 80, low: 70}}
	let ok = ((with-watch) | merge {kubelet: $kubelet})
	assert equal (render $ok | length) 8 "rendering vets both sections: 75% is under the 85% line"
	let late = (try { render ($ok | merge {diskWatch: ($ok.diskWatch | merge {thresholdPercent: 85})}); "rendered" } catch {|e| $e.msg })
	assert str contains $late "kubelet and diskWatch are not what #Host allows together"
}

def test_mounts_are_written_plainly_and_a_refused_url_is_never_echoed [] {
	print "test a mount with // or a . or .. segment or in a dynamic user's private state is refused, a refused URL is redacted, and vetting leaves no file behind..."
	for m in ["/var//lib" "/var/./lib" "/var/lib/.." "/a/../tmp" "/." "/var/lib/private" "/var/lib/private/x" "/var/cache/private" "/var/log/private/y"] {
		assert (not (host-with $"{diskWatch: {notifyUrl: \"https://a.org/t\", mounts: [\"($m)\"]}}").ok) $"($m) is refused"
	}
	assert (host-with "{diskWatch: {notifyUrl: \"https://a.org/t\", mounts: [\"/\", \"/var/lib/rancher\", \"/mnt/.data\", \"/var/lib/privateer\"]}}").ok "dotted names and a name that only starts like private are fine"
	let before = (glob ((mktemp --directory --tmpdir) | path dirname | path join "node-host-vet-*") | length)
	let bad = (try { render ((with-watch) | merge {diskWatch: {notifyUrl: "https://secret.example/topic-x7k2\"y", mounts: ["/"], thresholdPercent: 75, renotifyMinutes: 360, onCalendar: "minutely"}}); "rendered" } catch {|e| $e.msg })
	assert str contains $bad "diskWatch is not what #Host allows"
	assert (not ($bad | str contains "secret.example")) "cue echoed the URL and it was redacted"
	assert str contains $bad "<redacted>"
	# Whatever the value is, and wherever its secret sits in it, cue's Go-quoted echo is redacted whole.
	for v in ["https://secret.example/TOP\"tail-SECRET" "https://secret.example/a b-SECRET" "http://secret.example/topic-SECRET" "HTTPS://secret.example/topic-SECRET" "secret.example/topic-SECRET" "https://secret.example/q\\back-SECRET"] {
		let msg = (try { render ((with-watch) | merge {diskWatch: {notifyUrl: $v, mounts: ["/"], thresholdPercent: 75, renotifyMinutes: 360, onCalendar: "minutely"}}); "rendered" } catch {|e| $e.msg })
		assert str contains $msg "diskWatch is not what #Host allows" $"($v) is refused"
		assert (not ($msg | str contains "SECRET")) $"nothing of ($v) is shown: ($msg)"
		assert (not ($msg | str contains "secret.example")) $"the host of ($v) is not shown"
	}
	assert equal (glob ((mktemp --directory --tmpdir) | path dirname | path join "node-host-vet-*") | length) $before "no vet temporary"
}

def test_the_dapr_files_are_vendored_and_host_apply_leaves_dapr_alone [] {
	print "test #Files and the export carry dapr.nu and what it renders, byte for byte, and host.nu renders nothing more for a host with dapr..."
	# A package directory, relative: cue (as ci pins it) refuses an absolute directory as a package path.
	let r = (do { cd $here; ^cue export ./export -e files --out json } | complete)
	assert equal $r.exit_code 0 $r.stderr
	let files = ($r.stdout | from json)
	for f in ["dapr.nu" "dapr/dapr.cue" "dapr/1.16.21.cue"] {
		let e = ($files | get -o $"node-host/($f)")
		assert ($e != null) $"node-host/($f) is exported"
		assert equal $e.text (open --raw ($here | path join $f)) $"node-host/($f) is the file"
		assert equal $e.seed false
	}
	assert (($files | get -o "node-host/dapr-vendor.nu") == null) "the vendoring script stays on the dev machine"
	let with = (host-with "{dapr: {}}")
	assert $with.ok
	assert equal $with.host.dapr {version: "1.16.21", ha: false, kubectl: "k3s kubectl", replicas: {operator: 1, sentry: 1, injector: 1, placement: 1}, scheduler: 3}
	assert equal (render $with.host) (render (defaults)) "a staged command of its own: host.nu writes nothing for dapr"
}

# PRONTO-3783/3791: system.slice's CPUWeight, raised instead of a k3s slice of its own.
def with-sys-slice [weight: int = 400]: nothing -> record {
	(defaults) | merge {systemSlice: {cpuWeight: $weight}}
}

const sys_dropin = "/etc/systemd/system/system.slice.d/50-pronto-cpu.conf"
# The two files PRONTO-3783 wrote before the weight went on system.slice.
const old_slice = "/etc/systemd/system/k3sguard.slice"
const old_dropin = "/etc/systemd/system/k3s.service.d/50-pronto-slice.conf"

def test_a_host_with_systemSlice_holds_the_drop_in_and_nothing_otherwise [] {
	print "test a host with systemSlice also holds the drop-in that raises it, and a host without one renders exactly what it rendered before..."
	let files = (render (with-sys-slice))
	assert equal ($files | get path | last 1) [$sys_dropin]
	let dropin = ($files | where path == $sys_dropin | first)
	assert equal $dropin.mode "644"
	assert equal $dropin.text "# pronto-plugins node/host (system.slice): k3s and the OS keep a share of the CPU when the node is contended.\n[Slice]\nCPUWeight=400\n"
	# The weight is the node's, not a default of the file's.
	assert str contains (render (with-sys-slice 9000) | where path == $sys_dropin | first | get text) "CPUWeight=9000\n"
	# k3s's own unit is never touched: no slice of k3s, and nothing in the folder a drop-in for it would live in.
	assert (not ($files | any {|f| $f.path | str contains "k3sguard"})) "no k3s slice"
	assert (not ($files | any {|f| $f.path | str contains "k3s.service.d"})) "no drop-in for k3s.service"
	assert equal (render (defaults) | length) 4 "a host with no systemSlice holds the cleanup's files alone"
	assert equal (render (with-sys-slice) | length) 5
	assert equal (render (with-heal) | length) 8 "the cleanup's and the repair's"
	assert equal (render ((with-heal) | merge {systemSlice: {cpuWeight: 400}}) | length) 9 "and the drop-in"
	# apply writes it, reloads systemd and reads the weight back, and a second run finds none (the stand-in reads it off the file).
	let dir = (tmp)
	fake-systemctl $dir
	let root = ($dir | path join root)
	with-env {PATH: $"($dir | path join bin):($env.PATH | str join ':')"} {
		# The four cleanup files, the drop-in, and the cleanup's timer not yet enabled.
		assert equal (apply (with-sys-slice) --root $root | length) 6
		assert ($root + $sys_dropin | path exists) "the drop-in is installed"
		assert equal (open --raw ($root + $sys_dropin)) ($files | where path == $sys_dropin | first | get text)
		let log = (open --raw ($dir | path join systemctl.log))
		assert str contains $log "daemon-reload"
		assert str contains $log "show -p CPUWeight --value system.slice" "the weight is read back after the reload"
		assert equal (apply (with-sys-slice) --root $root) []
		# Nothing of k3s is asked of systemd, nor moved: the weight is on the slice, live.
		assert (not (open --raw ($dir | path join systemctl.log) | str contains "k3s")) "no systemctl call names k3s"
	}
	rm -rf $dir
	let bad = (try { render ((with-sys-slice) | merge {systemSlice: {cpuWeight: 0}}); "rendered" } catch {|e| $e.msg })
	assert str contains $bad "systemSlice is not what #Host allows"
	let high = (try { render ((with-sys-slice) | merge {systemSlice: {cpuWeight: 10001}}); "rendered" } catch {|e| $e.msg })
	assert str contains $high "systemSlice is not what #Host allows"
}

def test_the_old_k3sguard_files_are_removed_whatever_the_host_says [] {
	print "test a node still holding the k3s slice and the drop-in that moved k3s.service into it loses both, whether or not the host says systemSlice..."
	let dir = (tmp)
	fake-systemctl $dir
	let root = ($dir | path join root)
	with-env {PATH: $"($dir | path join bin):($env.PATH | str join ':')"} {
		apply (defaults) --root $root | ignore
		# The two files as PRONTO-3783's apply left them.
		mkdir ($root + "/etc/systemd/system/k3s.service.d")
		"[Slice]\nCPUWeight=400\n" | save --force --raw ($root + $old_slice)
		"[Service]\nSlice=k3sguard.slice\n" | save --force --raw ($root + $old_dropin)
		# --check says both, per file, and removes nothing.
		"" | save --force --raw ($dir | path join systemctl.log)
		let checked = (apply (defaults) --check --root $root)
		assert equal ($checked | length) 2
		for d in $checked { assert str contains $d "is a slice file the host no longer writes" }
		for f in [$old_slice $old_dropin] { assert ($root + $f | path exists) $"($f) still there after --check" }
		# apply removes both and writes the drop-in of a host that says systemSlice; the cleanup's files stay.
		assert equal (apply (with-sys-slice) --root $root | length) 3
		for f in [$old_slice $old_dropin] { assert (not ($root + $f | path exists)) $"($f) removed" }
		assert ($root + $sys_dropin | path exists) "system.slice carries the weight instead"
		let log = (open --raw ($dir | path join systemctl.log))
		assert str contains $log "daemon-reload"
		assert (not ($log | str contains "k3s")) "no systemctl call names k3s"
		assert equal (apply (with-sys-slice) --root $root) []
	}
	rm -rf $dir
}

def test_a_host_without_systemSlice_removes_the_drop_in [] {
	print "test a host with no systemSlice reports the drop-in a node still holds and removes it on apply..."
	let dir = (tmp)
	fake-systemctl $dir
	let root = ($dir | path join root)
	with-env {PATH: $"($dir | path join bin):($env.PATH | str join ':')"} {
		apply (with-sys-slice) --root $root | ignore
		assert ($root + $sys_dropin | path exists) "the drop-in is installed"
		"" | save --force --raw ($dir | path join systemctl.log)
		let checked = (apply (defaults) --check --root $root)
		assert equal ($checked | length) 1
		assert str contains ($checked | first) "is installed but the host has no systemSlice"
		assert ($root + $sys_dropin | path exists) "still there after --check"
		# apply removes it and reloads systemd; the cleanup's files stay, and a second run finds nothing.
		assert equal (apply (defaults) --root $root | length) 1
		assert (not ($root + $sys_dropin | path exists)) "the drop-in is removed"
		assert str contains (open --raw ($dir | path join systemctl.log)) "daemon-reload"
		assert ($root + "/etc/pronto/docker-gc.env" | path exists) "the cleanup's files stay"
		assert equal (apply (defaults) --root $root) []
	}
	# A host that never had one: nothing to remove, no drift of the kind.
	let dir2 = (tmp)
	fake-systemctl $dir2
	let root2 = ($dir2 | path join root)
	with-env {PATH: $"($dir2 | path join bin):($env.PATH | str join ':')"} {
		assert equal (apply (defaults) --root $root2 | where {|d| $d | str contains "systemSlice"} | length) 0
	}
	rm -rf $dir $dir2
}

def test_a_system_slice_weight_that_did_not_take_is_drift [] {
	print "test a host that says systemSlice reports the weight systemd does not run at, in --check and in apply alike..."
	let dir = (tmp)
	fake-systemctl $dir
	let root = ($dir | path join root)
	# The stand-in systemd says system.slice runs at 100 whatever the drop-in on disk says: the reload did not read it.
	with-env {PATH: $"($dir | path join bin):($env.PATH | str join ':')" CPUWEIGHT: "100"} {
		apply (with-sys-slice) --root $root | ignore
		let d = (apply (with-sys-slice) --root $root --check)
		assert equal ($d | length) 1
		assert str contains ($d | first) "system.slice's CPUWeight is 100, not 400"
		let a = (apply (with-sys-slice) --root $root)
		assert equal ($a | length) 1
		assert str contains ($a | first) "system.slice's CPUWeight is 100, not 400"
	}
	# The comparison itself: trimmed, and a weight systemd gave none of is not read as the host's.
	assert equal (system-slice-weight-drift "  400  " 400) ""
	assert equal (((system-slice-weight-drift "" 400) | str trim) | is-not-empty) true
	assert equal (((system-slice-weight-drift "100" 400) | str trim) | is-not-empty) true
}

def test_a_drop_in_whose_reload_never_happened_is_reloaded_on_the_next_run [] {
	print "test a run that wrote the drop-in and died before the reload gets it on the next run: the weight is loaded and read back..."
	let dir = (tmp)
	fake-systemctl $dir
	let root = ($dir | path join root)
	let bin = ($dir | path join bin)
	# The timer already runs, so the drop-in and the reload are all this run is left to do.
	touch ($dir | path join on)
	let failed = (with-env {PATH: $"($bin):($env.PATH | str join ':')" RELOADFAILS: "1"} {
		try { apply (with-sys-slice) --root $root; "applied" } catch {|e| $e.msg }
	})
	assert ($failed != "applied") "a daemon-reload that failed is an error, not a run that finished: ($failed)"
	assert str contains $failed "daemon-reload"
	assert ($root + $sys_dropin | path exists) "the drop-in was written before the reload"
	assert (not (($dir | path join loaded.weight) | path exists)) "systemd never loaded it"
	# Without the failure switch the next run reloads, and finds the weight the host asks for in both places. The run said the
	# reload as drift, since it wrote nothing itself (the run before it did), and then did it.
	let again = (with-env {PATH: $"($bin):($env.PATH | str join ':')"} { apply (with-sys-slice) --root $root })
	assert equal $again ["system.slice needs a daemon-reload"]
	assert str contains (open --raw ($dir | path join systemctl.log)) "daemon-reload"
	assert equal ((open --raw ($root + "/sys/fs/cgroup/system.slice/cpu.weight") | str trim | into int)) 400 "the kernel's cgroup carries it too"
	assert equal (open --raw ($dir | path join loaded.weight) | str trim) "400"
	assert equal (with-env {PATH: $"($bin):($env.PATH | str join ':')"} { apply (with-sys-slice) --root $root }) [] "the run after is clean"
	rm -rf $dir
}

def test_the_kernel_weight_drift_is_reported [] {
	print "test the weight the kernel's cgroup holds is checked beside systemd's, and each drift names its source..."
	let dir = (tmp)
	fake-systemctl $dir
	let root = ($dir | path join root)
	let bin = ($dir | path join bin)
	let sys_path = $"($bin):($env.PATH | str join ':')"
	let kfile = ($root + "/sys/fs/cgroup/system.slice/cpu.weight")
	with-env {PATH: $sys_path} { apply (with-sys-slice) --root $root | ignore }
	# The kernel's own value is changed behind systemd's back: systemd still reports 400.
	"200\n" | save --force --raw $kfile
	let before = (open --raw ($dir | path join systemctl.log) | lines | where {|l| $l == "daemon-reload"} | length)
	let d = (with-env {PATH: $sys_path} { apply (with-sys-slice) --root $root --check })
	assert equal ($d | length) 1 "only the kernel's side is out: ($d)"
	assert str contains ($d | first) "cpu.weight" $"the drift names the kernel's value: ($d)"
	assert str contains ($d | first) "is 200, not 400"
	assert ($root + $sys_dropin | path exists) "the drop-in is untouched"
	let after = (open --raw ($dir | path join systemctl.log) | lines | where {|l| $l == "daemon-reload"} | length)
	assert equal $after $before "--check reloaded nothing"
	rm -rf $dir
}

def with-cron [files: list<string>]: nothing -> record {
	(defaults) | merge {imageCron: {remove: $files}}
}

def cron-root [dir: string]: nothing -> string {
	let root = ($dir | path join root)
	mkdir ($root + "/etc/cron.hourly")
	"#!/bin/sh\nsync\n" | save --raw ($root + "/etc/cron.hourly/free")
	"#!/bin/sh\nfstrim -a\n" | save --raw ($root + "/etc/cron.hourly/fstrim")
	chmod 755 ($root + "/etc/cron.hourly/free") ($root + "/etc/cron.hourly/fstrim")
	$root
}

def test_the_imageCron_schema_refuses_a_path_outside_the_cron_folders [] {
	print "test imageCron.remove defaults to none and takes only a file straight under /etc/cron.{hourly,daily,weekly}..."
	assert equal (host-with "{}").host.imageCron {remove: []}
	assert equal (host-with "{imageCron: {remove: [\"/etc/cron.hourly/free\", \"/etc/cron.daily/fstrim.sh\", \"/etc/cron.weekly/a_b-c\"]}}").host.imageCron.remove ["/etc/cron.hourly/free" "/etc/cron.daily/fstrim.sh" "/etc/cron.weekly/a_b-c"]
	for bad in ["/etc/cron.hourly/../passwd" "/etc/cron.hourly/.." "/etc/cron.hourly/sub/free" "/etc/cron.monthly/free" "/etc/cron.d/free" "/etc/cron.hourly/" "etc/cron.hourly/free" "/etc/cron.hourly/a b" "/etc/cron.hourly/a'b" "/var/lib/x"] {
		assert (not (host-with $"{imageCron: {remove: [\"($bad)\"]}}").ok) $"($bad) is refused"
	}
	let r = (try { render (with-cron ["/etc/cron.hourly/../x"]); "rendered" } catch {|e| $e.msg })
	assert str contains $r "imageCron is not what #Host allows"
}

def test_check_lists_the_image_cron_files_to_retire [] {
	print "test --check names each cron file it would retire, moves nothing, and says nothing once they are retired or absent..."
	let dir = (tmp)
	fake-systemctl $dir
	let root = (cron-root $dir)
	with-env {PATH: $"($dir | path join bin):($env.PATH | str join ':')"} {
		apply (defaults) --root $root | ignore
		let host = (with-cron ["/etc/cron.hourly/free" "/etc/cron.hourly/fstrim" "/etc/cron.hourly/never-there"])
		let d = (apply $host --root $root --check)
		assert equal ($d | length) 2
		assert str contains ($d | first) "free is an image cron file the host retires"
		assert str contains ($d | last) "fstrim is an image cron file the host retires"
		assert ($root + "/etc/cron.hourly/free" | path exists) "--check moved nothing"
		assert (not ($root + "/var/lib/pronto/retired" | path exists)) "--check made nothing"
		assert equal (apply (defaults) --root $root --check) [] "a host that lists none is as declared"
	}
	rm -rf $dir
}

def test_apply_retires_the_image_cron_files_and_a_second_run_finds_none [] {
	print "test apply moves each file to /var/lib/pronto/retired/<same path> with its mode, deletes nothing, and is idempotent..."
	let dir = (tmp)
	fake-systemctl $dir
	let root = (cron-root $dir)
	let host = (with-cron ["/etc/cron.hourly/free" "/etc/cron.hourly/fstrim"])
	with-env {PATH: $"($dir | path join bin):($env.PATH | str join ':')"} {
		apply (defaults) --root $root | ignore
		apply $host --root $root | ignore
		for f in ["free" "fstrim"] {
			assert (not ($root + $"/etc/cron.hourly/($f)" | path exists)) $"($f) gone from cron.hourly"
			let kept = ($root + $"/var/lib/pronto/retired/etc/cron.hourly/($f)")
			assert ($kept | path exists) $"($f) kept"
			assert equal (ls -l $kept | first | get mode | into string) "rwxr-xr-x"
		}
		assert equal (open --raw ($root + "/var/lib/pronto/retired/etc/cron.hourly/fstrim")) "#!/bin/sh\nfstrim -a\n"
		assert equal (apply $host --root $root) [] "a second apply finds nothing"
		assert equal (apply $host --root $root --check) [] "and so does --check"
	}
	rm -rf $dir
}

def test_a_path_no_longer_listed_is_moved_back [] {
	print "test a retired file whose path is no longer listed is moved back, one still listed stays, and one that exists again is never overwritten..."
	let dir = (tmp)
	fake-systemctl $dir
	let root = (cron-root $dir)
	with-env {PATH: $"($dir | path join bin):($env.PATH | str join ':')"} {
		apply (defaults) --root $root | ignore
		apply (with-cron ["/etc/cron.hourly/free" "/etc/cron.hourly/fstrim"]) --root $root | ignore
		let one = (with-cron ["/etc/cron.hourly/free"])
		let d = (apply $one --root $root --check)
		assert equal ($d | length) 1
		assert str contains ($d | first) "fstrim is retired but the host no longer lists it"
		assert (not ($root + "/etc/cron.hourly/fstrim" | path exists)) "--check moved nothing back"
		apply $one --root $root | ignore
		assert equal (open --raw ($root + "/etc/cron.hourly/fstrim")) "#!/bin/sh\nfstrim -a\n"
		assert equal (ls -l ($root + "/etc/cron.hourly/fstrim") | first | get mode | into string) "rwxr-xr-x"
		assert (not ($root + "/var/lib/pronto/retired/etc/cron.hourly/fstrim" | path exists)) "no copy left retired"
		assert ($root + "/var/lib/pronto/retired/etc/cron.hourly/free" | path exists) "the listed one stays retired"
		assert equal (apply $one --root $root) []
		apply (defaults) --root $root | ignore
		assert ($root + "/etc/cron.hourly/free" | path exists) "an empty list restores all"
		# The image put one back (a package upgrade): the retired copy is kept, nothing is overwritten.
		apply (with-cron ["/etc/cron.hourly/free"]) --root $root | ignore
		"#!/bin/sh\nnew\n" | save --raw ($root + "/etc/cron.hourly/free")
		let e = (try { apply (defaults) --root $root; "applied" } catch {|e| $e.msg })
		assert str contains $e "exists again"
		assert equal (open --raw ($root + "/etc/cron.hourly/free")) "#!/bin/sh\nnew\n"
	}
	rm -rf $dir
}

def test_a_link_is_never_retired_and_a_retired_copy_is_never_overwritten [] {
	print "test a symlink is refused, a held retired copy is never overwritten, and a retired link is listed and restored..."
	let dir = (tmp)
	fake-systemctl $dir
	let root = (cron-root $dir)
	with-env {PATH: $"($dir | path join bin):($env.PATH | str join ':')"} {
		apply (defaults) --root $root | ignore
		^ln -s /usr/bin/true ($root + "/etc/cron.hourly/link")
		let e = (try { apply (with-cron ["/etc/cron.hourly/link"]) --root $root; "applied" } catch {|e| $e.msg })
		assert str contains $e "is not a plain file"
		assert ($root + "/etc/cron.hourly/link" | path exists) "the link stays"
		let c = (try { apply (with-cron ["/etc/cron.hourly/link"]) --root $root --check; "checked" } catch {|e| $e.msg })
		assert str contains $c "is not a plain file"
		rm -f ($root + "/etc/cron.hourly/link")
		# A retired copy already held: refused, both files stay.
		apply (with-cron ["/etc/cron.hourly/free"]) --root $root | ignore
		"#!/bin/sh\nagain\n" | save --raw ($root + "/etc/cron.hourly/free")
		let h = (try { apply (with-cron ["/etc/cron.hourly/free"]) --root $root; "applied" } catch {|e| $e.msg })
		assert str contains $h "a retired copy is already at"
		assert equal (open --raw ($root + "/etc/cron.hourly/free")) "#!/bin/sh\nagain\n"
		assert equal (open --raw ($root + "/var/lib/pronto/retired/etc/cron.hourly/free")) "#!/bin/sh\nsync\n"
		rm -f ($root + "/etc/cron.hourly/free")
		# A link that is somehow in the retired folder is still seen and moved back.
		^ln -s /usr/bin/true ($root + "/var/lib/pronto/retired/etc/cron.hourly/odd")
		let d = (apply (with-cron ["/etc/cron.hourly/free"]) --root $root --check)
		assert (($d | where {|x| $x | str contains "odd is retired but the host no longer lists it"} | length) == 1)
		apply (with-cron ["/etc/cron.hourly/free"]) --root $root | ignore
		assert (($root + "/etc/cron.hourly/odd" | path type) == "symlink") "the link is restored"
	}
	rm -rf $dir
}

# A stand-in bash (first in PATH) that answers only the question of who runs it, logs every other script it is given in $BASH_LOG
# and exits 1 without running it, so even a broken apply cannot reach the real /etc or systemd. Returns the log's path.
def fake-bash-that-logs [dir: string]: nothing -> string {
	fake-who $dir "root"
	let log = ($dir | path join bash.log)
	"" | save --raw --force $log
	'#!/bin/sh
case "$2" in
	*"id -u"*) exec /bin/bash "$@" ;;
	*) printf "%s\n" "$2" >> "$BASH_LOG"; exit 1 ;;
esac
' | save --raw --force ($dir | path join bin bash)
	chmod 755 ($dir | path join bin bash)
	$log
}

# apply itself, here, without --root or --node, run by a user who is not root, with --check and without: it refuses, and not one
# script reaches the shell.
def test_apply_by_a_user_who_is_not_root_refuses_before_any_read_or_write [] {
	print "test apply here, not as root, refuses with and without --check before it reads or writes a path..."
	let dir = (tmp)
	let log = (fake-bash-that-logs $dir)
	with-env {PATH: $"($dir | path join bin):($env.PATH | str join ':')", BASH_LOG: $log, ROOT_GROUP: "root"} {
		for check in [true false] {
			let msg = (try { if $check { apply (defaults) --check } else { apply (defaults) }; "accepted" } catch {|e| $e.msg })
			assert str contains $msg "must run as root" $"check ($check): ($msg)"
		}
	}
	assert equal (open --raw $log) "" "no script was run after the refusal"
	rm -rf $dir
}

def test_a_failed_id_is_an_error_and_a_root_that_is_slash_is_refused [] {
	print "test an id that fails is an error, not an owner of ':'; a --root that resolves to / is refused before anything is read..."
	let dir = (tmp)
	let log = (fake-bash-that-logs $dir)
	with-env {PATH: $"($dir | path join bin):($env.PATH | str join ':')", BASH_LOG: $log, ROOT_GROUP: "root"} {
		for root in ["/stage" ""] {
			'#!/bin/sh
exit 1
' | save --raw --force ($dir | path join bin id)
			let msg = (try { files-owner "" $root | ignore; "accepted" } catch {|e| $e.msg })
			assert str contains $msg "asking who the files belong to failed" $"root ($root): ($msg)"
		}
		fake-who $dir "root"
		for root in ["/" "//" "/."] {
			for check in [true false] {
				let msg = (try { if $check { apply (defaults) --check --root $root } else { apply (defaults) --root $root }; "accepted" } catch {|e| $e.msg })
				assert str contains $msg "resolves to /" $"root ($root): ($msg)"
			}
		}
	}
	assert equal (open --raw $log) "" "nothing was read or written for a root of /"
	rm -rf $dir
}

# A node as apply meets it with --node and no --root, every path put into $dir/root: a stand-in ssh that rewrites /etc/, /usr/local/,
# /var/lib/ and /sys/fs there and refuses (exit 1, logged) any script that still holds another real path, with a stand-in sudo, id,
# stat (the mode is real; the owner is root's unless $dir/owners says another), chown (which writes there) and systemctl.
def fake-node [dir: string] {
	fake-who $dir "root"
	fake-systemctl $dir
	mkdir ($dir | path join owners)
	'#!/bin/sh
for last; do :; done
q=$(printf "\\047")
s=$(printf "%s" "$last" | sed -e "s|/etc/|$NODE_FS/etc/|g" -e "s|/usr/local/|$NODE_FS/usr/local/|g" -e "s|/var/lib/|$NODE_FS/var/lib/|g" -e "s|/sys/fs|$NODE_FS/sys/fs|g")
if printf "%s" "$s" | sed "s|$NODE_FS/[^ $q\"]*||g" | grep -Eq "/(etc|usr|var|sys)/"; then printf "%s\n" "$s" >> "$REAL_LOG"; echo "a real path" >&2; exit 1; fi
exec sh -c "$s"
' | save --raw --force ($dir | path join bin ssh)
	'#!/bin/sh
case "$1" in -c | -f) p="$3" ;; *) exit 1 ;; esac
mode=$(/usr/bin/stat -c %a "$p" 2>/dev/null || /usr/bin/stat -f %Lp "$p") || exit 1
k=$(printf "%s" "$p" | tr / _)
if [ -f "$OWNERS_DIR/$k" ]; then o=$(cat "$OWNERS_DIR/$k"); else o="root:$ROOT_GROUP"; fi
echo "$mode $o"
' | save --raw --force ($dir | path join bin stat)
	'#!/bin/sh
printf "%s" "$1" > "$OWNERS_DIR/$(printf "%s" "$2" | tr / _)"
' | save --raw --force ($dir | path join bin chown)
	chmod 755 ($dir | path join bin ssh) ($dir | path join bin stat) ($dir | path join bin chown)
	"" | save --raw --force ($dir | path join real-path.log)
}

def test_apply_to_a_node_expects_root_as_the_owner_of_every_file_and_folder [] {
	print "test apply --node (no --root), run by an operator: a clean second run, and a file or folder of the operator's or of another group is drift..."
	let dir = (tmp)
	fake-node $dir
	let fs = ($dir | path join root)
	let owners = ($dir | path join owners)
	let key = {|p: string| $owners | path join ($p | str replace --all "/" "_") }
	let files = [($fs + "/etc/pronto/docker-gc.env") ($fs + "/usr/local/lib/pronto/docker-gc.sh")]
	let folders = [($fs + "/etc/pronto") ($fs + "/usr/local/lib/pronto")]
	with-env {PATH: $"($dir | path join bin):($env.PATH | str join ':')", NODE_FS: $fs, REAL_LOG: ($dir | path join real-path.log), OWNERS_DIR: $owners, ROOT_GROUP: "root"} {
		let first = (apply (defaults) --node "ops@node")
		assert equal ($first | length) 5
		assert equal (apply (defaults) --check --node "ops@node") [] "a clean second run finds no drift"
		for p in ($files ++ $folders) {
			for who in ["operator:staff" "root:other" "operator:root"] {
				$who | save --raw --force (do $key $p)
				let drift = (apply (defaults) --check --node "ops@node")
				assert equal ($drift | length) 1 $"($p) as ($who)"
				assert str contains ($drift | first) ($p | str replace $fs "") "the node's own path"
				assert str contains ($drift | first) $who
				assert str contains ($drift | first) "root:root" "names root as the expected owner"
				rm -f (do $key $p)
			}
		}
		assert equal (apply (defaults) --check --node "ops@node") [] "and clean again"
	}
	assert equal (open --raw ($dir | path join real-path.log)) "" "no script held a real path"
	rm -rf $dir
}
