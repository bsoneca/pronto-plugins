#!/usr/bin/env nu
# Run with: nu node/host/kubelet_test.nu
#
# kubelet.nu against a fake node: ssh runs the remote command here, with sudo, tee, systemctl and kubectl stood in
# and the node's files in a temp root. The stand-in k3s "restarts" by taking the live file as what the kubelet runs,
# and the stand-in kubectl answers configz for what it runs. Nothing here touches a node.

use std/assert
use kubelet.nu [apply-kubelet own-node-name apiserver-args kubelet-args kubelet-config want-configz mem-bytes parse-quantity sum-requests reservations-fit normalize-reservation]

const here = path self | path dirname
const live_path = "/etc/rancher/k3s/config.yaml.d/max-pods.yaml"
# The one k3s lock every apply that restarts k3s takes (k3s-apply.nu).
const lock_path = "/etc/rancher/k3s/pronto-host.lock"

def main [] {
	print "Running node kubelet tests...\n"
	test_the_args_and_config_hold_the_full_eviction_map_and_the_log_limits
	test_the_reservations_are_rendered_only_when_a_node_says_them_and_four_cpu_is_refused
	test_a_reservation_the_running_kubelet_does_not_report_restarts_k3s
	test_a_reservation_the_kubelet_prints_canonically_is_no_drift
	test_the_reservations_are_read_from_the_api_server_as_quantities
	test_the_reservations_must_leave_the_pods_what_they_ask_for
	test_a_reservation_past_the_pods_requests_refuses_the_restart
	test_cue_refuses_a_reservation_past_four_cpu
	test_the_hardening_args_are_opt_in_and_exact
	test_a_change_to_either_hardening_value_restarts_k3s_whichever_way_it_goes
	test_seccomp_default_needs_k3s_1_27
	test_the_hardening_args_are_read_from_the_annotation_as_pairs
	test_another_file_with_kube_apiserver_arg_refuses_only_when_it_is_ours
	test_cue_refuses_a_hardening_value_that_is_not_a_bool
	test_cue_refuses_a_map_missing_a_threshold_and_a_gc_that_does_not_come_first
	test_a_kubelet_that_takes_the_file_is_the_control
	test_a_full_disk_leaves_the_live_file_as_it_was
	test_a_kubelet_that_does_not_take_the_file_gets_the_previous_one_back
	test_no_previous_file_means_no_file_after_a_rollback
	test_an_unreadable_config_is_never_a_kubelet_that_took_the_file
	test_a_rollback_whose_restart_fails_keeps_the_marker
	test_a_rerun_after_an_interrupted_apply_rolls_back_from_the_first_backup
	test_a_rerun_restarts_only_on_a_config_it_read_and_that_differs
	test_a_rerun_with_the_marker_and_a_dead_kubelet_rolls_back
	test_the_marker_is_found_by_its_existence_and_read_only_to_roll_back
	test_without_the_marker_nothing_is_rolled_back
	test_a_short_write_that_exits_zero_is_caught_by_the_checksum
	test_a_flaky_first_read_is_retried_before_anything_is_restarted
	test_one_apply_at_a_time_and_no_second_kubelet_arg
	test_a_disk_already_past_the_eviction_line_is_not_restarted_into
	test_the_restart_is_under_a_timeout_and_the_lock_is_released_on_an_error
	test_the_use_of_the_image_disk_and_the_inodes_count
	test_other_places_that_set_kubelet_arg_refuse
	test_a_lock_from_before_a_reboot_is_taken_over_and_an_ssh_failure_is_not_a_held_lock
	test_values_are_vetted_before_anything_runs
	test_memory_already_under_the_eviction_margin_refuses
	test_the_lock_is_touched_at_every_poll_and_restart
	test_an_unfinished_registries_apply_refuses_and_the_older_lock_is_taken_too
	test_nothing_in_the_scripts_runs_on_the_operators_machine
	test_a_failed_sync_after_the_rename_keeps_the_marker_and_the_backup
	test_a_failed_login_stops_the_polling_and_nothing_else_is_swallowed
	test_a_conflict_scan_that_fails_is_not_a_clean_result
	test_an_interrupted_rollback_is_finished_before_anything_is_installed
	test_a_heartbeat_that_fails_stops_the_run
	test_an_answer_without_the_compared_fields_is_unreadable
	test_a_marker_is_written_whole_or_not_at_all
	test_a_change_that_only_rewrites_the_text_restarts_nothing
	test_a_failed_lock_release_is_said_with_the_error_that_stopped_the_run
	test_a_marked_run_restarts_a_kubelet_that_never_got_the_restart
	test_an_interrupted_cleanup_never_leaves_a_marker_without_its_backup
	test_every_remote_operation_keeps_ssh_failure_apart
	test_a_failed_sync_after_a_rewrite_is_not_reported_as_unchanged
	test_check_changes_nothing
	test_the_run_has_a_time_limit_and_the_rollback_keeps_its_own
	test_every_call_has_a_deadline
	test_the_run_reads_the_node_its_own_kubelet_runs_on
	test_a_node_that_cannot_be_told_is_refused_before_anything_changes
	test_a_dead_api_server_is_an_unreadable_read_and_the_name_is_found_when_it_answers
	test_a_refusal_ends_the_run_only_while_it_has_changed_nothing
	print "\nAll node kubelet tests passed."
}

def valid []: nothing -> record {
	{
		maxPods: 250
		evictionHard: {memory: "100Mi", nodefs: 5, nodefsInodes: 5, imagefs: 5, imagefsInodes: 5}
		evictionMinimumReclaim: {nodefs: "2Gi", imagefs: "4Gi"}
		imageGC: {high: 80, low: 70}
		containerLogMaxSize: "10Mi"
		containerLogMaxFiles: 5
	}
}

def test_the_args_and_config_hold_the_full_eviction_map_and_the_log_limits [] {
	print "test the args hold every eviction threshold (a partial map drops the kubelet's defaults) and the log limits..."
	assert equal (kubelet-args (valid)) [
		"max-pods=250"
		"eviction-hard=memory.available<100Mi,nodefs.available<5%,nodefs.inodesFree<5%,imagefs.available<5%,imagefs.inodesFree<5%"
		"eviction-minimum-reclaim=nodefs.available=2Gi,imagefs.available=4Gi"
		"image-gc-high-threshold=80"
		"image-gc-low-threshold=70"
		"container-log-max-size=10Mi"
		"container-log-max-files=5"
	]
	let text = (kubelet-config (valid))
	assert str contains $text "kubelet-arg:\n  - \"max-pods=250\"\n  - \"eviction-hard=memory.available<100Mi,nodefs.available<5%,nodefs.inodesFree<5%,imagefs.available<5%,imagefs.inodesFree<5%\"\n"
	assert equal (want-configz (valid)).evictionHard {"memory.available": "100Mi", "nodefs.available": "5%", "nodefs.inodesFree": "5%", "imagefs.available": "5%", "imagefs.inodesFree": "5%"}
	# An arg that is not one of the shapes the script sets never reaches the node's only kubelet.
	let bad = (try { kubelet-config ((valid) | update containerLogMaxSize "10Mi,evil=1") ; "none" } catch {|e| $e.msg })
	assert str contains $bad "not an arg this script sets"
}

# PRONTO-3783: the kubelet's --kube-reserved / --system-reserved, and the four-CPU bound on them.
def test_the_reservations_are_rendered_only_when_a_node_says_them_and_four_cpu_is_refused [] {
	print "test kube-reserved and system-reserved render as the kubelet reads them, and a reservation past 4 CPU is refused..."
	# Absent: nothing renders, so an existing node's file is byte for byte what it was.
	assert (not ((kubelet-args (valid)) | any {|a| ($a | str starts-with "kube-reserved") or ($a | str starts-with "system-reserved") }))
	assert equal (kubelet-config (valid)) (kubelet-config ((valid) | merge {kubeReserved: null, systemReserved: null}))
	# Each half on its own, and both in the order the kubelet reads them.
	let cpu = (kubelet-args ((valid) | merge {kubeReserved: {cpu: "500m"}}))
	assert ($cpu | any {|a| $a == "kube-reserved=cpu=500m"}) "cpu= alone"
	let mem = (kubelet-args ((valid) | merge {systemReserved: {memory: "512Mi"}}))
	assert ($mem | any {|a| $a == "system-reserved=memory=512Mi"}) "memory= alone"
	let both = (kubelet-args ((valid) | merge {kubeReserved: {cpu: "1500m", memory: "1Gi"}, systemReserved: {cpu: "250m", memory: "256Mi"}}))
	assert ($both | any {|a| $a == "kube-reserved=cpu=1500m,memory=1Gi"}) "cpu= then memory="
	assert ($both | any {|a| $a == "system-reserved=cpu=250m,memory=256Mi"})
	# The file holds them, and each is one of the shapes the script sets.
	let text = (kubelet-config ((valid) | merge {kubeReserved: {cpu: "1500m", memory: "1Gi"}}))
	assert str contains $text "  - \"kube-reserved=cpu=1500m,memory=1Gi\"\n"
	# The four-CPU bound: over it in either one, or in the two together, is refused before anything is written.
	let over_kube = (try { kubelet-args ((valid) | merge {kubeReserved: {cpu: "5000m"}}) ; "none" } catch {|e| $e.msg })
	assert str contains $over_kube "over the 4000 a node may hold back"
	let over_sys = (try { kubelet-args ((valid) | merge {systemReserved: {cpu: "5"}}) ; "none" } catch {|e| $e.msg })
	assert str contains $over_sys "over the 4000 a node may hold back"
	let over_sum = (try { kubelet-args ((valid) | merge {kubeReserved: {cpu: "3500m"}, systemReserved: {cpu: "1000m"}}) ; "none" } catch {|e| $e.msg })
	assert str contains $over_sum "over the 4000 a node may hold back"
	# At four, and a whole core read as 1000 millicores, it is allowed.
	assert ((kubelet-args ((valid) | merge {kubeReserved: {cpu: "3500m"}, systemReserved: {cpu: "500m"}})) | any {|a| $a == "kube-reserved=cpu=3500m"})
	assert ((kubelet-args ((valid) | merge {kubeReserved: {cpu: "4"}})) | any {|a| $a == "kube-reserved=cpu=4"})
	# The configz comparison holds them too, each only when the host says it: a kubelet started without them reports none.
	assert equal ((want-configz (valid)) | columns | any {|c| $c in ["kubeReserved" "systemReserved"]}) false "a node that holds back nothing is compared as before"
	let w = (want-configz ((valid) | merge {kubeReserved: {cpu: "1", memory: "1Gi"}}))
	assert equal $w.kubeReserved {cpu: "1", memory: "1Gi"}
	assert equal ((want-configz (valid)) | get -o kubeReserved) null
	let half = (want-configz ((valid) | merge {systemReserved: {cpu: "500m"}}))
	assert equal $half.systemReserved {cpu: "500m"}
	assert equal ((want-configz (valid) | merge {systemReserved: {memory: "256Mi"}}) | get -o systemReserved) {memory: "256Mi"}
}

def test_a_reservation_the_running_kubelet_does_not_report_restarts_k3s [] {
	print "test a host with a reservation whose kubelet reports none is drift that restarts k3s, and is clean once it reports it..."
	# The kubelet runs the file (maxPods alone) and reports no kubeReserved: the run must see a difference, not a match.
	let bare = (kubelet-config (valid))
	let r = (scenario ok {live: $bare, running: $bare} --was (valid) --k ((valid) | merge {kubeReserved: {cpu: "1"}}) --envs {CAPACITY: "4|8589934592", REQS: "1"})
	assert equal [$r.code $r.restarts $r.live] [0 1 (kubelet-config ((valid) | merge {kubeReserved: {cpu: "1"}}))]
	# The same kubelet against a host with no reservation is a match: nothing is restarted.
	let none = (scenario ok {live: $bare, running: $bare} --was (valid))
	assert equal [$none.code $none.restarts] [0 0]
	# And the kubelet that already holds one back is clean, whatever the live file says.
	let held = (scenario ok {live: (kubelet-config ((valid) | merge {kubeReserved: {cpu: "1"}})), running: (kubelet-config ((valid) | merge {kubeReserved: {cpu: "1"}}))} --was ((valid) | merge {kubeReserved: {cpu: "1"}}) --k ((valid) | merge {kubeReserved: {cpu: "1"}}))
	assert equal [$held.code $held.restarts] [0 0]
}

def test_a_reservation_the_kubelet_prints_canonically_is_no_drift [] {
	print "test the kubelet printing 1000m as 1 or 1Gi as bytes is no drift, and a real difference still is..."
	assert equal (normalize-reservation {cpu: "1000m", memory: "1Gi"}) {cpu_m: 1000, mem_bytes: 1073741824}
	assert equal (normalize-reservation {cpu: "1", memory: "1073741824"}) (normalize-reservation {cpu: "1000m", memory: "1Gi"})
	assert equal (normalize-reservation {cpu: "0.5"}) {cpu_m: 500}
	assert equal (normalize-reservation null) null
	# The host says 1000m, the kubelet's configz prints 1 (the running file is not the desired one, so the old answer is read).
	let host = ((valid) | merge {kubeReserved: {cpu: "1000m"}})
	let printed = ((valid) | merge {kubeReserved: {cpu: "1"}})
	let same = (scenario ok {live: (kubelet-config $host), running: "stale"} --was $printed --k $host --check)
	assert equal [$same.code $same.restarts] [0 0] "1 and 1000m are one CPU"
	# And without --check: the file is as the host says and the kubelet runs it, so nothing is restarted either.
	let settled = (scenario ok {live: (kubelet-config $host), running: "stale"} --was $printed --k $host)
	assert equal [$settled.code $settled.restarts] [0 0] "the drift check settles"
	# Memory spelled as bytes by the kubelet, as 1Gi by the host.
	let mhost = ((valid) | merge {systemReserved: {memory: "1Gi"}})
	let mbytes = ((valid) | merge {systemReserved: {memory: "1073741824"}})
	let msame = (scenario ok {live: (kubelet-config $mhost), running: "stale"} --was $mbytes --k $mhost --check)
	assert equal [$msame.code $msame.restarts] [0 0] "1Gi and its bytes are one amount"
	# A real difference is still one.
	let two = ((valid) | merge {kubeReserved: {cpu: "2"}})
	let diff = (scenario ok {live: (kubelet-config $host), running: "stale"} --was $two --k $host --check)
	assert equal $diff.code 1 "2 CPUs is not 1000m"
}

def test_the_reservations_are_read_from_the_api_server_as_quantities [] {
	print "test the node's capacity and the pods' requests are parsed the way the API server writes them..."
	assert equal (parse-quantity "500m" "256Mi") {cpu_m: 500, mem_bytes: 268435456}
	assert equal (parse-quantity "4" "4294967296") {cpu_m: 4000, mem_bytes: 4294967296}
	assert equal (parse-quantity "" "") {cpu_m: 0, mem_bytes: 0}
	assert equal (mem-bytes "2Gi") 2147483648
	assert equal (mem-bytes "512Ki") 524288
	assert equal ((try { mem-bytes "1G" ; "none" } catch {|e| $e.msg }) | str contains "not a memory quantity") true
	assert equal (sum-requests []) {cpu_m: 0, mem_bytes: 0}
	let sum = (sum-requests [
		{requests: {cpu: "500m", memory: "256Mi"}}
		{requests: {cpu: "1", memory: "1Gi"}}
	])
	assert equal $sum {cpu_m: 1500, mem_bytes: 1342177280}
}

def test_the_reservations_must_leave_the_pods_what_they_ask_for [] {
	print "test the reservations fit test: allocatable below the pods' requests is refused, in CPU or in memory..."
	let cap = {cpu_m: 4000, mem_bytes: 8589934592}
	let res = {cpu_m: 1000, mem_bytes: 1073741824}
	assert equal (reservations-fit $cap $res {cpu_m: 2000, mem_bytes: 1073741824}) "" "allocatable is what is left of the node"
	let short_cpu = (reservations-fit $cap $res {cpu_m: 3500, mem_bytes: 0})
	assert str contains $short_cpu "under the 3500 the pods on it ask for"
	let short_mem = (reservations-fit $cap $res {cpu_m: 0, mem_bytes: 8589934592})
	assert str contains $short_mem "under the 8589934592 the pods on it ask for"
}

def test_a_reservation_past_the_pods_requests_refuses_the_restart [] {
	print "test a reservation that leaves the node's pods less than they ask for refuses before k3s is restarted..."
	# The node holds 4 cores and 4 GiB and its pods ask for 3.5 cores: a 1-core kube reservation leaves them 3.
	let short = (scenario ok {live: "old: file\n"} --k ((valid) | merge {kubeReserved: {cpu: "1"}}) --envs {REQS: "3500m	0"})
	assert equal [$short.code $short.live $short.restarts $short.pending] [1 "old: file\n" 0 null]
	# The same node with no pods, or pods inside what is left, restarts.
	let fits = (scenario ok {live: "old: file\n"} --k ((valid) | merge {kubeReserved: {cpu: "1"}}) --envs {REQS: "3000m	0"})
	assert equal [$fits.code $fits.restarts] [0 1]
	# The pods are read by the name the API server knows this node under (found from its addresses, not its hostname).
	let name = "node1"
	assert str contains $fits.kubectl $"get node/($name) --request-timeout=20s"
	assert str contains $fits.kubectl $"spec.nodeName=($name)"
	assert str contains $fits.kubectl '{"\t"}'
	assert str contains $fits.kubectl '{"\n"}'
	let none = (scenario ok {live: "old: file\n"} --k ((valid) | merge {kubeReserved: {cpu: "1"}}) --envs {REQS: ""})
	assert equal [$none.code $none.restarts] [0 1]
	# And a node that cannot be read at all refuses, rather than restarting the only kubelet blind.
	let blind = (scenario ok {live: "old: file\n"} --k ((valid) | merge {kubeReserved: {cpu: "1"}}) --envs {CAPACITY: ""})
	assert equal [$blind.code $blind.live $blind.restarts] [99 "old: file\n" 0]
}


# Whether #Host with these kubelet values is accepted by cue (the values unified with the valid ones).
def cue-ok [values: string]: nothing -> bool {
	let f = (mktemp --tmpdir node-kubelet-XXXXXX.cue)
	$"package schema\nhost: #Host & {kubelet: ($values)}\n" | save --force --raw $f
	let r = (do { ^cue export ($here | path join schema host.cue) $f -e host --out json } | complete)
	rm -f $f
	$r.exit_code == 0
}

const ok_values = '{maxPods: 250, evictionHard: {memory: "100Mi", nodefs: 5, nodefsInodes: 5, imagefs: 5, imagefsInodes: 5}, evictionMinimumReclaim: {nodefs: "2Gi", imagefs: "4Gi"}, imageGC: {high: 80, low: 70}'

def test_cue_refuses_a_reservation_past_four_cpu [] {
	print "test #Kubelet refuses a reservation past 4 CPU, in either one or in the two together, and takes the shapes it allows..."
	assert ((cue-ok $"($ok_values), kubeReserved: {cpu: \"3500m\", memory: \"512Mi\"}}")) "under, in both"
	assert ((cue-ok $"($ok_values), kubeReserved: {cpu: \"4\"}}")) "four cores"
	assert ((cue-ok $"($ok_values), kubeReserved: {memory: \"512Mi\"}}")) "memory only"
	assert (not (cue-ok $"($ok_values), kubeReserved: {cpu: \"5000m\"}}")) "kube-reserved past four on its own"
	assert (not (cue-ok $"($ok_values), systemReserved: {cpu: \"5\"}}")) "system-reserved past four on its own"
	assert (not (cue-ok $"($ok_values), kubeReserved: {cpu: \"3500m\"}, systemReserved: {cpu: \"1000m\"}}")) "the two together past four"
	assert ((cue-ok $"($ok_values), kubeReserved: {cpu: \"3500m\"}, systemReserved: {cpu: \"500m\"}}")) "the two together at four"
	assert (not (cue-ok $"($ok_values), kubeReserved: {cpu: \"5_000m\"}}")) "a cpu that is not a count"
	assert (not (cue-ok $"($ok_values), kubeReserved: {memory: \"512Mi \"}}")) "a memory with a space"
	assert (not (cue-ok $"($ok_values), kubeReserved: {cpu: \"500m\", memory: \"512\"}}")) "a memory with no unit"
}

def test_cue_refuses_a_map_missing_a_threshold_and_a_gc_that_does_not_come_first [] {
	print "test #Host refuses a map missing memory or inodes, and image GC or log limits that cannot work..."
	assert (cue-ok $"($ok_values)}") "the control"
	assert (not (cue-ok '{evictionHard: {nodefs: 5, nodefsInodes: 5, imagefs: 5, imagefsInodes: 5}, evictionMinimumReclaim: {nodefs: "2Gi", imagefs: "4Gi"}, imageGC: {high: 80, low: 70}}')) "no memory.available"
	assert (not (cue-ok '{evictionHard: {memory: "100Mi", nodefs: 5, imagefs: 5, imagefsInodes: 5}, evictionMinimumReclaim: {nodefs: "2Gi", imagefs: "4Gi"}, imageGC: {high: 80, low: 70}}')) "no nodefs.inodesFree"
	assert (not (cue-ok '{evictionHard: {memory: "100Mi", nodefs: 5, nodefsInodes: 5, imagefs: 5}, evictionMinimumReclaim: {nodefs: "2Gi", imagefs: "4Gi"}, imageGC: {high: 80, low: 70}}')) "no imagefs.inodesFree"
	assert (not (cue-ok '{evictionHard: {memory: "100Mi", nodefs: 5, nodefsInodes: 5, imagefs: 5, imagefsInodes: 5}, imageGC: {high: 80, low: 70}}')) "no minimum reclaim"
	assert (not (cue-ok $"($ok_values | str replace 'high: 80' 'high: 95')}")) "image GC high past the eviction line"
	assert (not (cue-ok $"($ok_values | str replace 'low: 70' 'low: 80')}")) "low at high"
	assert (not (cue-ok $"($ok_values | str replace 'nodefs: 5, nodefsInodes' 'nodefs: 30, nodefsInodes')}")) "evicting at 30% free"
	assert (not (cue-ok $"($ok_values), containerLogMaxFiles: 1}")) "one log file"
	assert (not (cue-ok $"($ok_values), containerLogMaxSize: \"10 Mi\"}")) "a size with a space"
	assert (not (cue-ok $"($ok_values), maxPods: 5}")) "a pod limit under the floor"
	assert (not (cue-ok $"($ok_values), maxPods: 254}")) "a pod limit past the node's address range"
	assert (not (cue-ok '{evictionHard: {memory: "100Mi", nodefs: 5, nodefsInodes: 5, imagefs: 5, imagefsInodes: 5}, evictionMinimumReclaim: {nodefs: "2Gi", imagefs: "4Gi"}, imageGC: {high: 80, low: 70}}')) "no pod limit said: a default would write k3s's 110 over the node's 250"
	assert (not (cue-ok $"($ok_values | str replace 'high: 80' 'high: 91')}")) "image GC high within 5 points of the eviction line"
	assert (cue-ok $"($ok_values | str replace 'high: 80' 'high: 90')}") "image GC high at 95 minus the eviction percent"
}

# Runs apply-kubelet against a fake node. `start`: the node's files before the run ({live, pending, prev, running}, each
# text or null). `mode`: ok (the kubelet runs the live file after a restart), stuck (it keeps running the old file),
# ssh255marker (noapi, and ssh fails on the rollback timeout's read of the marker), noapi (kubectl fails), empty (kubectl answers nothing, exit 0), fulldisk (tee fails halfway), slowok (the kubelet reports the new args from its third read), lostlock (stuck, and the lock heartbeat fails from the second configz read), firstfail (the first restart fails and the kubelet stays on its old args), stuckfail (stuck, and the second
# k3s restart fails). Returns what the run did.
def scenario [mode: string, start: record, --check, --df: int = 40, --df-img: int = -2, --dfi: int = 10, --other: string = "", --dropin: string = "", --unit: string = "", --stale: string = "", --mem: int = 4096, --unreadable, --rmlock, --locked, --regpending, --oldlock, --limits: record = {}, --polls: int = 2, --pause: duration = 0sec, --realclock, --k: record = {}, --was: record = {}, --k3s: string = "v1.30.4+k3s1", --annotation: string = "", --envs: record = {}]: nothing -> record {
	let dir = (mktemp --directory --tmpdir node-kubelet-XXXXXX)
	let root = ($dir | path join root)
	let live = $root + $live_path
	mkdir ($live | path dirname)
	mkdir ($dir | path join bin)
	mkdir ($dir | path join nodebin)
	let k = (if ($k | is-empty) { valid } else { $k })
	(kubelet-config $k) | save --raw ($dir | path join desired.yaml)
	# The real kubelet prints seccompDefault false in configz whatever --seccomp-default says (a KubeletFlags field), so the fake does too:
	# the flag shows only in the node's k3s.io/node-args annotation (the kubectl shim below), which a fake that carried it in configz hid (PRONTO-1935).
	# What the running kubelet reports is `was` (its own maxPods, 110, when the test does not say), and a field it holds nothing
	# of is printed as null, as the real configz does: the run's own answer (configz.new) carries what it wants.
	let want_cfg = (want-configz $k)
	let was_cfg = (if ($was | is-empty) { (want-configz $k) | update maxPods 110 } else { want-configz $was })
	let blank = {|v| if $v == null { null } else { $v }}
	{kubeletconfig: ($want_cfg | update seccompDefault false)} | to json | save --raw ($dir | path join configz.new)
	# The two flags are never read from the configz (read-configz reads them from the node's annotation), so the running
	# kubelet's own value of them goes in whatever the run wants; every other field a reservation-less kubelet holds nothing of is
	# printed as null, which is what makes the run see a difference instead of a match.
	let reported = ($was_cfg | items {|key, v|
		let theirs = (($key in ["seccompDefault" "denyServiceExternalIPs"]) or ($v != null))
		if $theirs { {($key): $v} } else { {($key): (do $blank null)} }
	} | into record)
	{kubeletconfig: (($reported | into record) | update seccompDefault false)} | to json | save --raw ($dir | path join configz.old)
	for f in [[live $live] [pending $"($live).pending"] [prev $"($live).prev"]] {
		let text = ($start | get -o $f.0)
		if $text != null { $text | save --raw $f.1 }
	}
	if ($start | get -o running) != null { $start.running | save --raw ($dir | path join running) }
	if $annotation != "" { $annotation | save --raw ($dir | path join annotation) }
	if $other != "" { $other | save --raw ($root | path join etc rancher k3s config.yaml) }
	mkdir ($root | path join proc)
	$"MemTotal: 8000000 kB\nMemAvailable: ($mem * 1024) kB\n" | save --raw ($root | path join proc meminfo)
	if $locked { mkdir ($root + $lock_path) }
	if $regpending { "had" | save --raw ($root | path join etc rancher k3s registries.yaml.pending) }
	if $oldlock { mkdir ($root | path join etc rancher k3s config.yaml.d max-pods.yaml.lock) }
	if $stale != "" { mkdir ($root + $lock_path); $"($stale) 2026-01-01T00:00:00Z\n" | save --raw ($root + $lock_path + "/owner") }
	if $dropin != "" { $dropin | save --raw ($root | path join etc rancher k3s config.yaml.d 20-other.yaml) }
	if $unreadable { "kubelet-arg:\n" | save --raw ($root | path join etc rancher k3s config.yaml.d 30-locked.yaml); chmod 000 ($root | path join etc rancher k3s config.yaml.d 30-locked.yaml) }
	if $unit != "" { $unit | save --raw ($dir | path join unitcat) }
	let shim = {|name, body| $"#!/usr/bin/env bash\n($body)\n" | save --raw ($dir | path join bin $name); chmod 755 ($dir | path join bin $name) }
	let nshim = {|name, body| $"#!/usr/bin/env bash\n($body)\n" | save --raw ($dir | path join nodebin $name); chmod 755 ($dir | path join nodebin $name) }
	do $shim ssh 'd=$(dirname "$0")/..; echo x >>"$d/ssh.count"; while [ "$1" = -o ]; do echo "$2" >>"$d/ssh.opts"; shift 2; done; shift; export FAKE_REMOTE=1; export PATH="$d/nodebin:$PATH"; if [ "$MODE" = ssh255raw ]; then case "$1" in *--raw*) echo "ssh: connect timed out" >&2; exit 255;; esac; fi; if [ "$MODE" = ssh255marker ] && grep -q "^restart" "$d/systemctl.log" 2>/dev/null; then case "$1" in "sudo bash -c "?"cat "*.pending*) echo "ssh: connection reset" >&2; exit 255;; esac; fi; if [ "$MODE" = ssh255scan ]; then case "$1" in *"systemctl cat k3s"*) echo "ssh: connection reset" >&2; exit 255;; esac; fi; if [ "$MODE" = ssh255restart ]; then case "$1" in *"systemctl restart"*) echo "ssh: connection reset" >&2; exit 255;; esac; fi; if [ "$MODE" = ssh255 ]; then case "$1" in *owner*) echo "ssh: connect timed out" >&2; exit 255;; esac; fi; exec bash -c "$1"'
	do $nshim sudo 'exec "$@"'
	# The node's flock (util-linux's) on a descriptor the script opened; macOS has none, so perl locks the same open file.
	do $nshim flock 'exec perl -e "use Fcntl qw(:flock); open(my \$f, qq(>&=), \$ARGV[2]) or exit 1; \$SIG{ALRM}=sub{exit 1}; alarm \$ARGV[1]; flock(\$f, LOCK_EX) or exit 1" -- "$@"'
	do $nshim k3s 'echo "k3s version $K3S_VERSION (abcdef12)"; echo "go version go1.22"'
	do $nshim sha256sum 'exec shasum -a 256 "$@"'
	do $nshim systemctl 'd=$(dirname "$0")/..; [ -n "$FAKE_REMOTE" ] || { echo "$*" >>"$d/local-systemctl.log"; exit 0; }; echo "$*" >>"$d/systemctl.log"; case "$1" in cat) [ "$MODE" != nounit ] || { echo "no such unit" >&2; exit 1; }; cat "$d/unitcat" 2>/dev/null; exit 0;; esac; n=$(grep -c "^restart" "$d/systemctl.log"); if [ "$MODE" = stuckfail ] && [ "$n" -ge 2 ]; then exit 1; fi; if [ "$MODE" = firstfail ] && [ "$n" -eq 1 ]; then echo "restart failed" >&2; exit 1; fi; [ -e "$KUBELET_LIVE" ] && cp "$KUBELET_LIVE" "$d/running"; true'
	do $nshim tee 'if [ "$MODE" = fulldisk ]; then head -c 12 >"$1"; exit 1; fi; if [ "$MODE" = shorttee ]; then head -c 12 >"$1"; exit 0; fi; exec /usr/bin/tee "$@"'
	do $nshim sync 'd=$(dirname "$0")/..; n=$(cat "$d/synccount" 2>/dev/null || echo 0); echo $((n+1)) >"$d/synccount"; if [ "$MODE" = syncfail ] && cmp -s "$KUBELET_LIVE" "$d/desired.yaml"; then exit 1; fi; exit 0'
	do $nshim rm 'if [ "$MODE" = rmfail ]; then case "$*" in *.pending) exit 1;; esac; fi; if [ "$MODE" = prevrmfail ]; then for a in "$@"; do case "$a" in *.prev) echo "rm: I/O error" >&2; exit 1;; esac; done; fi; if [ "$RMFAIL_LOCK" = 1 ]; then case "$*" in *.lock*) echo "rm: Read-only file system" >&2; exit 1;; esac; fi; exec /bin/rm "$@"'
	do $nshim mv 'if [ "$MODE" = pendingmvfail ]; then case "$*" in *pending.tmp*) echo "mv: I/O error" >&2; exit 1;; esac; fi; exec /bin/mv "$@"'
	do $nshim touch 'd=$(dirname "$0")/..; echo "$*" >>"$d/touch.log"; if [ "$MODE" = touchfail ]; then echo "touch: Read-only file system" >&2; exit 1; fi; if [ "$MODE" = lostlock ] && [ "$(grep -c -e --raw "$d/kubectl.log" 2>/dev/null)" -ge 2 ]; then echo "touch: the lock is gone" >&2; exit 1; fi; exec /usr/bin/touch "$@"'
	do $nshim mkdir 'd=$(dirname "$0")/..; if [ "$MODE" = nomkdir ] && [ "$1" = -p ]; then echo "mkdir: Permission denied" >&2; exit 1; fi; exec /bin/mkdir "$@"'
	# CATFAIL: a read of a pending marker fails once k3s has been restarted (the rollback's timeout reads it to say what is on disk).
	do $nshim cat 'd=$(dirname "$0")/..; if [ -n "$CATFAIL" ] && grep -q "^restart" "$d/systemctl.log" 2>/dev/null; then case "$*" in *.pending*) echo "cat: Input/output error" >&2; exit 1;; esac; fi; exec /bin/cat "$@"'
	# The node's own addresses (ip -o addr show prints them with their prefix) and the nodes the API server lists, each with its addresses:
	# the two answers the run reads to tell which node it is (HOST_IPS and NODES, one per line; the defaults are one node that is this one).
	do $nshim ip '[ -z "$IPFAIL" ] || { echo "ip: command failed" >&2; exit 1; }; printf "%b\n" "${HOST_IPS-1: lo    inet 127.0.0.1/8 scope host lo\n2: eth0    inet 10.0.0.1/24 brd 10.0.0.255 scope global eth0}"'
	do $nshim timeout 'd=$(dirname "$0")/..; echo "$*" >>"$d/timeout.log"; shift; exec "$@"'
	do $nshim df '[ "$DF_PCT" = -1 ] && exit 0; case "$*" in *-Pi*) p=$DFI_PCT;; *containerd*) p=$DF_IMG_PCT;; *) p=$DF_PCT;; esac; echo "Filesystem 1024-blocks Used Available Capacity Mounted"; echo "/dev/x 100 $p 100 ${p}% /"'
	do $nshim kubectl 'd=$(dirname "$0")/..; echo "$*" >>"$d/kubectl.log"; nl="${NODES-node1\\t10.0.0.1 node1}"; if [ -n "$AFTER_NODES" ] && grep -q "^restart" "$d/systemctl.log" 2>/dev/null; then nl="$AFTER_NODES"; fi; case "$MODE" in noapi|ssh255marker) echo "kubectl: connection refused" >&2; exit 1;; rawfail) case "$*" in *--raw*) echo "kubectl: the server is not ready" >&2; exit 1;; esac;; rawempty) case "$*" in *--raw*) exit 0;; esac;; esac; for tn in $(case "$*" in *nodes/*/proxy*) echo "$*" | sed -E "s#.*nodes/([^/]+)/proxy.*#\\1#";; *"get node/"*) echo "$*" | sed -E "s#.*get node/([^ ]+).*#\\1#";; *spec.nodeName=*) echo "$*" | sed -E "s#.*spec.nodeName=([^ ]+).*#\\1#";; esac); do printf "%b\n" "$nl" | cut -f1 | grep -qx "$tn" || { echo "Error from server (NotFound): nodes $tn not found" >&2; exit 1; }; done; case "$*" in *--raw*) n=$(cat "$d/kcount" 2>/dev/null || echo 0); if [ "$MODE" = nodesdown ] && ! grep -q "^restart" "$d/systemctl.log" 2>/dev/null; then exit 1; fi; if [ "$MODE" = flaky ] && [ "$n" -lt 1 ]; then echo $((n+1)) >"$d/kcount"; exit 1; fi; if [ "$MODE" = slowok ]; then echo $((n+1)) >"$d/kcount"; if [ "$n" -ge 2 ]; then cat "$d/configz.new"; else cat "$d/configz.old"; fi; exit 0; fi; case "$MODE" in noapi|ssh255marker) exit 1;; empty) exit 0;; emptycfg) echo "{\\"kubeletconfig\\":{}}"; exit 0;; esac; if [ "$MODE" != stuck ] && [ "$MODE" != stuckfail ] && [ "$MODE" != lostlock ] && [ -e "$d/running" ] && cmp -s "$d/running" "$d/desired.yaml"; then cat "$d/configz.new"; else cat "$d/configz.old"; fi;; *"get nodes"*) case "$MODE" in empty) exit 0;; nodesflaky) n=$(cat "$d/ncount" 2>/dev/null || echo 0); echo $((n+1)) >"$d/ncount"; [ "$n" -ge 1 ] || exit 1;; nodesdown) grep -q "^restart" "$d/systemctl.log" 2>/dev/null || exit 1;; nodeslate) n=$(cat "$d/ncount" 2>/dev/null || echo 0); echo $((n+1)) >"$d/ncount"; [ "$n" -ge "$NODES_FAIL_FIRST" ] || exit 1;; esac; printf "%b\n" "$nl";; *status.capacity*) echo "${CAPACITY-4|4294967296}";; *field-selector*) echo "${REQS-}";; *jsonpath*) [ "$MODE" != annerr ] || { echo "kubectl: forbidden" >&2; exit 1; }; n=$(cat "$d/acount" 2>/dev/null || echo 0); echo $((n+1)) >"$d/acount"; if [ "$MODE" = annlag ] && [ "$n" -eq 1 ]; then echo "[\"server\"]"; exit 0; fi; if [ -e "$d/annotation" ]; then cat "$d/annotation"; exit 0; fi; a="\"server\""; if [ -e "$d/running" ]; then grep -q seccomp-default=true "$d/running" && a="$a,\"--kubelet-arg\",\"seccomp-default=true\""; grep -q DenyServiceExternalIPs "$d/running" && a="$a,\"--kube-apiserver-arg\",\"enable-admission-plugins=NodeRestriction,DenyServiceExternalIPs\""; fi; echo "[$a]";; *) echo node1;; esac; true'

	"" | save --raw ($dir | path join systemctl.log)
	let img = if $df_img == -2 { $df } else { $df_img }
	# An error out of apply-kubelet (the lock is released first) is code 99 with its message. What the stand-in kubectl reads off
	# the API server (the node's capacity, the pods' requests) is passed as an environment of its own.
	let base_env = {PATH: $"($dir | path join bin):($env.PATH | str join ':')", KUBECTL: ($dir | path join nodebin kubectl), MODE: $mode, K3S_VERSION: $k3s, KUBELET_LIVE: $live, DF_PCT: $df, DF_IMG_PCT: $img, DFI_PCT: $dfi, RMFAIL_LOCK: (if $rmlock { "1" } else { "0" })}
	let r = (with-env ($base_env | merge $envs) {
		# --limits {read, wait, rollback, step, nap}: the run's time limits and a clock that moves $step at every reading and $nap at every
		# pause between polls (no real wait). --realclock: the run's own clock and sleep, with the pause given.
		let clock_file = ($dir | path join clock)
		let nap_file = ($dir | path join nap)
		let step = ($limits | get -o step | default 1sec)
		let nap = ($limits | get -o nap | default 0sec)
		let fake = {
			now: {|| let n = (if ($clock_file | path exists) { open --raw $clock_file | into int } else { 0 }); let off = (if ($nap_file | path exists) { open --raw $nap_file | into int } else { 0 }); ($n + 1 | into string) | save --force --raw $clock_file; ("2026-01-01T00:00:00Z" | into datetime) + ($n * $step) + ($off * $nap) }
			nap: {|d| let off = (if ($nap_file | path exists) { open --raw $nap_file | into int } else { 0 }); ($off + 1 | into string) | save --force --raw $nap_file }
		}
		let all = ({read: 1hr, wait: 1hr, rollback: 1hr} | merge ($limits | reject -o step -o nap))
		if ($limits | is-empty) {
			try { apply-kubelet $k --check=$check --node fake --root $root --polls $polls --pause $pause } catch {|e| print --stderr $"scenario ($mode): the run threw: ($e.msg)"; {code: 99, msg: $e.msg} }
		} else if $realclock {
			try { apply-kubelet $k --check=$check --node fake --root $root --polls $polls --pause $pause --limits $all } catch {|e| print --stderr $"scenario ($mode): the run threw: ($e.msg)"; {code: 99, msg: $e.msg} }
		} else {
			try { apply-kubelet $k --check=$check --node fake --root $root --polls $polls --pause $pause --limits $all --clock $fake } catch {|e| print --stderr $"scenario ($mode): the run threw: ($e.msg)"; {code: 99, msg: $e.msg} }
		}
	})
	let read = {|f| if ($f | path exists) { open --raw $f } else { null } }
	let trim = {|t| if $t == null { null } else { $t | str trim } }
	let out = {
		code: $r.code
		msg: ($r | get -o msg | default "")
		said: ($r | get -o said | default "")
		live: (do $read $live)
		pending: (do $trim (do $read $"($live).pending"))
		prev: (do $read $"($live).prev")
		leftover: (($"($live).new" | path exists))
		lock: (($root + $lock_path) | path exists)
		oldlock: (($root | path join etc rancher k3s config.yaml.d max-pods.yaml.lock) | path exists)
		restarts: (open --raw ($dir | path join systemctl.log) | lines | where {|l| $l starts-with "restart"} | length)
		timeouts: (do $read ($dir | path join timeout.log) | default "")
		scraps: (ls ($live | path dirname) | get name | where {|f| ($f | str ends-with ".tmp") or ($f | str ends-with ".new") } | length)
		local_systemctl: (($dir | path join local-systemctl.log) | path exists)
		ssh_calls: ((do $read ($dir | path join ssh.count) | default "") | lines | where {|l| $l != ""} | length)
		touches: ((do $read ($dir | path join touch.log) | default "") | lines | where {|l| $l != ""} | length)
		ssh_opts: (do $read ($dir | path join ssh.opts) | default "")
		kubectl: (do $read ($dir | path join kubectl.log) | default "")
	}
	rm -rf $dir
	$out
}

def desired []: nothing -> string { kubelet-config (valid) }

def test_a_kubelet_that_takes_the_file_is_the_control [] {
	print "test a changed file is installed, k3s restarted once, the kubelet reports the args, nothing left behind..."
	let r = (scenario ok {live: "old: file\n"})
	assert equal $r.code 0
	assert equal $r.live (desired)
	assert equal $r.restarts 1
	assert equal $r.pending null
	assert equal $r.prev null
	assert equal $r.leftover false
}

def test_a_full_disk_leaves_the_live_file_as_it_was [] {
	print "test a write that fails halfway leaves the live file, no .new, no marker, no restart..."
	let r = (scenario fulldisk {live: "old: file\n"})
	assert equal [$r.code $r.live $r.leftover $r.pending $r.prev $r.restarts] [1 "old: file\n" false null null 0]
	let none = (scenario fulldisk {})
	assert equal [$none.code $none.live $none.leftover $none.pending $none.prev $none.restarts] [1 null false null null 0]
}

def test_a_kubelet_that_does_not_take_the_file_gets_the_previous_one_back [] {
	print "test a kubelet that keeps its old args gets the previous file back by a rename, and k3s restarts again..."
	let r = (scenario stuck {live: "old: file\n"})
	assert equal [$r.code $r.live $r.leftover $r.pending $r.prev $r.restarts] [1 "old: file\n" false null null 2]
}

def test_no_previous_file_means_no_file_after_a_rollback [] {
	print "test with no previous file the rollback removes the new one..."
	let r = (scenario stuck {})
	assert equal [$r.code $r.live $r.leftover $r.pending $r.prev $r.restarts] [1 null false null null 2]
}

def test_an_unreadable_config_is_never_a_kubelet_that_took_the_file [] {
	print "test a configz that cannot be read (failed request, empty answer) costs no restart when the file differs: read first, nothing changed..."
	# A dead API fails at the node list, the first read; with the list answering, configz itself fails or answers nothing.
	for mode in [noapi empty rawfail rawempty] {
		let r = (scenario $mode {live: "old: file\n"})
		assert equal [$r.code $r.live $r.restarts $r.pending $r.prev $r.leftover] [1 "old: file\n" 0 null null false] $mode
		assert str contains $r.kubectl (if $mode in [rawfail rawempty] { "--raw" } else { "get nodes" })
		# The reason is said: an answer of nothing reads "no answer", not an empty reason (it shows when the read's limit runs out).
		if $mode == "rawempty" { assert str contains (scenario rawempty {live: "old: file\n"} --limits {read: 2500ms} --polls 50).said "last read said: no answer" }
	}
	# The same failed configz, with a marker: the rollback runs (a failed request is never a kubelet that took the file, and never "differs").
	for mode in [rawfail rawempty] {
		let had = (scenario $mode {live: (desired), pending: "had\n", prev: "good: file\n"})
		assert equal [$had.code $had.live $had.restarts $had.pending] [1 "good: file\n" 1 "rollback-had"] $"($mode) had"
		let back = (scenario $mode {live: "good: file\n", pending: "rollback-had\n", prev: "good: file\n"})
		assert equal [$back.code $back.live $back.restarts $back.pending] [1 "good: file\n" 1 "rollback-had"] $"($mode) rollback-had"
	}
}

def test_a_rollback_whose_restart_fails_keeps_the_marker [] {
	print "test a rollback whose k3s restart fails is not settled: exit 1, the previous file back, the marker and backup kept..."
	let r = (scenario stuckfail {live: "old: file\n"})
	assert equal [$r.code $r.live $r.pending $r.prev $r.restarts] [1 "old: file\n" "rollback-had" "old: file\n" 2]
	let none = (scenario stuckfail {})
	assert equal [$none.code $none.live $none.pending $none.restarts] [1 null "rollback-none" 2]
}

def test_a_rerun_after_an_interrupted_apply_rolls_back_from_the_first_backup [] {
	print "test a rerun that finds the marker rolls back from the first backup, and does not overwrite it..."
	# An earlier run replaced the file (live is now a bad intermediate one) and stopped; its backup holds the good one.
	let r = (scenario stuck {live: "mid: file\n", pending: "had\n", prev: "good: file\n"})
	assert equal [$r.code $r.live $r.pending $r.prev] [1 "good: file\n" null null]
	# The file is already the desired one, the earlier run stopped before its check: the kubelet does not run it, so back it goes.
	let same = (scenario stuck {live: (desired), pending: "had\n", prev: "good: file\n"})
	assert equal [$same.code $same.live $same.pending $same.prev] [1 "good: file\n" null null]
	# And no previous file at the time: the file is removed.
	let none = (scenario stuck {live: (desired), pending: "none\n"})
	assert equal [$none.code $none.live $none.pending] [1 null null]
	# A kubelet that does run the file settles the marker.
	let ok = (scenario ok {live: (desired), pending: "had\n", prev: "good: file\n", running: (desired)})
	assert equal [$ok.code $ok.live $ok.pending $ok.prev $ok.restarts] [0 (desired) null null 0]
}

def test_a_rerun_restarts_only_on_a_config_it_read_and_that_differs [] {
	print "test with the file in place a rerun restarts k3s only for a config it read that differs..."
	let differs = (scenario ok {live: (desired), running: "old: running\n"})
	assert equal [$differs.code $differs.restarts] [0 1]
	let same = (scenario ok {live: (desired), running: (desired)})
	assert equal [$same.code $same.restarts] [0 0]
	for mode in [noapi empty] {
		let r = (scenario $mode {live: (desired), running: "old: running\n"})
		assert equal [$r.code $r.restarts $r.live] [1 0 (desired)] $"unreadable ($mode): no restart"
	}
}

def test_a_rerun_with_the_marker_and_a_dead_kubelet_rolls_back [] {
	print "test a rerun that finds the marker with k3s down (configz unreadable) rolls back instead of returning..."
	let r = (scenario noapi {live: (desired), pending: "had\n", prev: "good: file\n"})
	assert equal [$r.code $r.live $r.restarts] [1 "good: file\n" 1]
	# The kubelet still does not answer after the rollback: nothing is settled, the marker and backup stay.
	assert equal [$r.pending $r.prev] ["rollback-had" "good: file\n"]
	let none = (scenario empty {live: (desired), pending: "none\n"})
	assert equal [$none.code $none.live $none.restarts $none.pending] [1 null 1 "rollback-none"]
}

def test_the_marker_is_found_by_its_existence_and_read_only_to_roll_back [] {
	print "test an empty or unknown marker still counts as pending, and a rollback it cannot read stops with everything kept..."
	for text in ["" "weird\n"] {
		let r = (scenario stuck {live: (desired), pending: $text, prev: "good: file\n"})
		assert equal [$r.code $r.live $r.prev $r.restarts] [1 (desired) "good: file\n" 0] $"marker ($text | to json)"
		assert equal ($r.pending == null) false $"the marker is kept ($text | to json)"
	}
}

def test_without_the_marker_nothing_is_rolled_back [] {
	print "test with the same file and no marker the run only restarts, and never rolls back (the marker is what says an apply was ours)..."
	let r = (scenario stuck {live: (desired), prev: "good: file\n"})
	assert equal [$r.code $r.live $r.prev $r.restarts] [1 (desired) "good: file\n" 1]
}

def test_a_short_write_that_exits_zero_is_caught_by_the_checksum [] {
	print "test a tee that writes short and exits 0 is caught by the sha256: the live file stays, nothing left behind..."
	let r = (scenario shorttee {live: "old: file\n"})
	assert equal [$r.code $r.live $r.leftover $r.pending $r.prev $r.restarts] [1 "old: file\n" false null null 0]
}

def test_a_flaky_first_read_is_retried_before_anything_is_restarted [] {
	print "test a first configz read that fails is retried, and only the second read, which differs, restarts k3s..."
	let r = (scenario flaky {live: (desired), running: "old: running\n"})
	assert equal [$r.code $r.restarts] [0 1]
}

def test_an_unfinished_registries_apply_refuses_and_the_older_lock_is_taken_too [] {
	print "test an unfinished registries apply (its marker) refuses this one, an older kubelet.nu's lock is held and released with the new one..."
	let pend = (scenario ok {live: "old: file\n"} --regpending)
	assert equal [$pend.code $pend.live $pend.restarts $pend.lock $pend.oldlock] [1 "old: file\n" 0 false false]
	let old = (scenario ok {live: "old: file\n"} --oldlock)
	assert equal [$old.code $old.live $old.restarts $old.lock $old.oldlock] [1 "old: file\n" 0 false true]
	# Both markers exist: this script's own earlier file is finished (the other's marker alone refuses, above), not refused for good.
	let both = (scenario ok {live: (desired), pending: "had", prev: "old: file\n"} --regpending)
	assert equal [$both.code $both.pending $both.prev $both.restarts] [0 null null 1]
	let done = (scenario ok {live: "old: file\n"})
	assert equal [$done.code $done.lock $done.oldlock] [0 false false]
	let failed = (scenario touchfail {live: "old: file\n"})
	assert equal [$failed.lock $failed.oldlock] [false false]
}

def test_one_apply_at_a_time_and_no_second_kubelet_arg [] {
	print "test a held lock refuses, another file with kubelet-arg refuses, and a finished apply leaves no lock..."
	let held = (scenario ok {live: "old: file\n"} --locked)
	assert equal [$held.code $held.live $held.restarts $held.lock] [1 "old: file\n" 0 true]
	let other = (scenario ok {live: "old: file\n"} --other "kubelet-arg:\n  - \"x=1\"\n")
	assert equal [$other.code $other.live $other.restarts] [1 "old: file\n" 0]
	let done = (scenario ok {live: "old: file\n"})
	assert equal [$done.code $done.lock] [0 false]
	let failed = (scenario stuck {live: "old: file\n"})
	assert equal $failed.lock false
}

def test_a_disk_already_past_the_eviction_line_is_not_restarted_into [] {
	print "test a disk past the new eviction line refuses before any write, and past only the image GC line goes on..."
	let full = (scenario ok {live: "old: file\n"} --df 96)
	assert equal [$full.code $full.live $full.restarts $full.pending] [1 "old: file\n" 0 null]
	let gc = (scenario ok {live: "old: file\n"} --df 85)
	assert equal [$gc.code $gc.live $gc.restarts] [0 (desired) 1]
}

def test_the_restart_is_under_a_timeout_and_the_lock_is_released_on_an_error [] {
	print "test k3s is restarted under timeout 180, and an error out of an apply (a disk it cannot read) still releases the lock..."
	let r = (scenario ok {live: "old: file\n"})
	assert str contains $r.timeouts "180 systemctl restart k3s"
	let broken = (scenario ok {live: "old: file\n"} --df -1)
	assert equal [$broken.code $broken.lock $broken.live $broken.restarts] [99 false "old: file\n" 0]
	assert str contains $broken.msg "cannot read the use of"
}

def test_the_use_of_the_image_disk_and_the_inodes_count [] {
	print "test the image filesystem alone past the eviction line refuses, and so do the inodes..."
	let img = (scenario ok {live: "old: file\n"} --df 40 --df-img 96)
	assert equal [$img.code $img.live $img.restarts] [1 "old: file\n" 0]
	let ino = (scenario ok {live: "old: file\n"} --dfi 96)
	assert equal [$ino.code $ino.live $ino.restarts] [1 "old: file\n" 0]
}

def test_other_places_that_set_kubelet_arg_refuse [] {
	print "test a second drop-in in config.yaml.d, and the k3s unit itself, refuse..."
	let dropin = (scenario ok {live: "old: file\n"} --dropin "kubelet-arg:\n  - \"y=2\"\n")
	assert equal [$dropin.code $dropin.live $dropin.restarts] [1 "old: file\n" 0]
	let unit = (scenario ok {live: "old: file\n"} --unit "ExecStart=/usr/local/bin/k3s server --kubelet-arg=x=1\n")
	assert equal [$unit.code $unit.live $unit.restarts] [1 "old: file\n" 0]
}

def test_a_lock_from_before_a_reboot_is_taken_over_and_an_ssh_failure_is_not_a_held_lock [] {
	print "test a lock holding another boot id is taken over, and a lost ssh is reported as one, not as a held lock..."
	let stale = (scenario ok {live: "old: file\n"} --stale "some-other-boot-id")
	assert equal [$stale.code $stale.live $stale.lock] [0 (desired) false]
	let lost = (scenario ssh255 {live: "old: file\n"})
	assert equal $lost.code 99
	assert str contains $lost.msg "ssh failed"
}

def test_the_hardening_args_are_opt_in_and_exact [] {
	print "test seccomp-default and DenyServiceExternalIPs are written only when a node says them, and exactly..."
	assert equal (apiserver-args (valid)) []
	assert (not ((kubelet-config (valid)) | str contains "\nkube-apiserver-arg:"))
	assert (not ((kubelet-args (valid)) | any {|a| $a | str starts-with "seccomp-default"}))
	let on = ((valid) | merge {seccompDefault: true, denyServiceExternalIPs: true})
	assert ((kubelet-args $on) | any {|a| $a == "seccomp-default=true"}) "seccomp-default=true is a kubelet arg"
	assert equal (apiserver-args $on) ["enable-admission-plugins=NodeRestriction,DenyServiceExternalIPs"]
	let text = (kubelet-config $on)
	assert str contains $text "  - \"seccomp-default=true\"\n"
	assert str contains $text "kube-apiserver-arg:\n  - \"enable-admission-plugins=NodeRestriction,DenyServiceExternalIPs\"\n"
	assert equal (want-configz $on).seccompDefault true
	assert equal (want-configz (valid)).seccompDefault false
}

def test_cue_refuses_a_hardening_value_that_is_not_a_bool [] {
	print "test #Host takes seccompDefault and denyServiceExternalIPs as booleans, nothing else (they become flags on the only node)..."
	assert (cue-ok $"($ok_values), seccompDefault: true, denyServiceExternalIPs: true}") "the control"
	assert (not (cue-ok $"($ok_values), seccompDefault: \"true,evil=1\"}")) "a string for seccompDefault"
	assert (not (cue-ok $"($ok_values), denyServiceExternalIPs: \"NodeRestriction\"}")) "a string for denyServiceExternalIPs"
	assert (not (cue-ok $"($ok_values), denyServiceExternalIPs: 1}")) "a number"
}

def test_a_change_to_either_hardening_value_restarts_k3s_whichever_way_it_goes [] {
	print "test turning denyServiceExternalIPs or seccompDefault on or off restarts k3s (the API server's args are not in configz, a configz that matches says nothing of them)..."
	let base = (valid)
	let deny = ($base | merge {denyServiceExternalIPs: true})
	let seccomp = ($base | merge {seccompDefault: true})
	# {} -> deny: the kubelet already reports #Host's args, and k3s must still restart.
	let on = (scenario ok {live: (kubelet-config $base), running: (kubelet-config $base)} --k $deny --was $base)
	assert equal [$on.code $on.restarts $on.live] [0 1 (kubelet-config $deny)]
	# deny -> {}: the same, the other way.
	let off = (scenario ok {live: (kubelet-config $deny), running: (kubelet-config $deny)} --k $base --was $base)
	assert equal [$off.code $off.restarts $off.live] [0 1 (kubelet-config $base)]
	# seccomp on and off: configz cannot carry it (a kubelet flag), the k3s.io/node-args annotation does.
	let son = (scenario ok {live: (kubelet-config $base), running: (kubelet-config $base)} --k $seccomp --was $base)
	assert equal [$son.code $son.restarts] [0 1]
	let soff = (scenario ok {live: (kubelet-config $seccomp), running: (kubelet-config $seccomp)} --k $base --was $seccomp)
	assert equal [$soff.code $soff.restarts] [0 1]
	# Neither changes: the file's text alone (a comment) restarts nothing, as before.
	let same = (scenario ok {live: ((kubelet-config $deny) | str replace "# node/host" "# an older node/host"), running: (kubelet-config $deny)} --k $deny --was $deny)
	assert equal [$same.code $same.restarts] [0 0]
}

def test_the_hardening_args_are_read_from_the_annotation_as_pairs [] {
	print "test the node's k3s.io/node-args annotation decides seccomp-default and DenyServiceExternalIPs: a pair, a failed read, a lagging and a stale one..."
	let base = (valid)
	let seccomp = ($base | merge {seccompDefault: true})
	let deny = ($base | merge {denyServiceExternalIPs: true})
	# The file is as #Host says and configz matches, but the annotation says the node does not run the arg: stale, so k3s restarts.
	let stale = (scenario ok {live: (kubelet-config $seccomp), running: (kubelet-config $base)} --k $seccomp --was $seccomp)
	assert equal [$stale.code $stale.restarts] [0 1]
	let staled = (scenario ok {live: (kubelet-config $deny), running: (kubelet-config $base)} --k $deny --was $deny)
	assert equal [$staled.code $staled.restarts] [0 1]
	# The annotation already says it: nothing restarts.
	let held = (scenario ok {live: (kubelet-config $seccomp), running: (kubelet-config $seccomp)} --k $seccomp --was $seccomp)
	assert equal [$held.code $held.restarts] [0 0]
	let heldd = (scenario ok {live: (kubelet-config $deny), running: (kubelet-config $deny)} --k $deny --was $deny)
	assert equal [$heldd.code $heldd.restarts] [0 0]
	# An annotation that lags after the restart (the first read after it still shows the old args) is read again, not rolled back.
	let lag = (scenario annlag {live: "old: file\n"} --k $seccomp)
	assert equal [$lag.code $lag.restarts $lag.live] [0 1 (kubelet-config $seccomp)]
	# An annotation that cannot be read is unreadable: nothing is written or restarted.
	let err = (scenario annerr {live: "old: file\n"} --k $seccomp)
	assert equal [$err.code $err.restarts $err.live] [1 0 "old: file\n"]
	# The value without its flag (another arg's, or a stray word) is not the arg: the node never takes it, so it rolls back.
	let loose = (scenario ok {live: (kubelet-config $base), running: (kubelet-config $base)} --k $seccomp --was $base --annotation '["server","--kubelet-arg","max-pods=250","seccomp-default=true"]')
	assert equal [$loose.code $loose.restarts $loose.live] [1 2 (kubelet-config $base)]
	let wrongflag = (scenario ok {live: (kubelet-config $base), running: (kubelet-config $base)} --k $seccomp --was $base --annotation '["server","--kube-apiserver-arg","seccomp-default=true"]')
	assert equal [$wrongflag.code $wrongflag.restarts] [1 2]
	let looseapi = (scenario ok {live: (kubelet-config $base), running: (kubelet-config $base)} --k $deny --was $base --annotation '["server","--kubelet-arg","enable-admission-plugins=NodeRestriction,DenyServiceExternalIPs"]')
	assert equal [$looseapi.code $looseapi.restarts] [1 2]
}

def test_seccomp_default_needs_k3s_1_27 [] {
	print "test seccompDefault is refused on a k3s older than v1.27, and an unreadable version, with nothing changed..."
	let seccomp = ((valid) | merge {seccompDefault: true})
	let old = (scenario ok {live: "old: file\n"} --k $seccomp --k3s "v1.26.9+k3s1")
	assert equal [$old.code $old.live $old.restarts] [1 "old: file\n" 0]
	let unreadable = (scenario ok {live: "old: file\n"} --k $seccomp --k3s "unknown")
	assert equal [$unreadable.code $unreadable.live $unreadable.restarts] [1 "old: file\n" 0]
	let fine = (scenario ok {live: "old: file\n"} --k $seccomp --k3s "v1.27.0+k3s1")
	assert equal [$fine.code $fine.restarts] [0 1]
	# A node that does not ask for it is never asked its k3s version.
	let none = (scenario ok {live: "old: file\n"} --k3s "v1.20.0+k3s1")
	assert equal [$none.code $none.restarts] [0 1]
}

def test_another_file_with_kube_apiserver_arg_refuses_only_when_it_is_ours [] {
	print "test another file that sets kube-apiserver-arg refuses an apply that sets it, and is none of ours otherwise..."
	let deny = ((valid) | merge {denyServiceExternalIPs: true})
	let other = "kube-apiserver-arg:\n  - \"audit-log-path=/x\"\n"
	let refused = (scenario ok {live: "old: file\n"} --k $deny --other $other)
	assert equal [$refused.code $refused.live $refused.restarts] [1 "old: file\n" 0]
	let fine = (scenario ok {live: "old: file\n"} --other $other)
	assert equal [$fine.code $fine.restarts] [0 1]
}

def test_values_are_vetted_before_anything_runs [] {
	print "test apply-kubelet vets the values against #Kubelet first: a bad one errors before a single call..."
	let bad = ((valid) | update maxPods 5)
	let msg = (with-env {KUBECTL: "x"} { try { apply-kubelet $bad --node fake --root /nonexistent; "accepted" } catch {|e| $e.msg } })
	assert str contains $msg "not what #Kubelet allows"
}

def test_memory_already_under_the_eviction_margin_refuses [] {
	print "test a node with under twice the memory threshold available is not restarted into eviction..."
	let low = (scenario ok {live: "old: file\n"} --mem 150)
	assert equal [$low.code $low.live $low.restarts] [1 "old: file\n" 0]
	let ok = (scenario ok {live: "old: file\n"} --mem 200)
	assert equal [$ok.code $ok.restarts] [0 1]
}

def test_the_lock_is_touched_at_every_poll_and_restart [] {
	print "test the lock is touched before every read and restart (its heartbeat), and an unusable config directory is told apart from a held lock..."
	let r = (scenario ok {live: "old: file\n"})
	# A read before the write, the restart, and a read after it.
	assert (($r.touches) >= 3) $"touches ($r.touches)"
	let nodir = (scenario nomkdir {live: "old: file\n"})
	assert equal $nodir.code 99
	assert str contains $nodir.msg "cannot create"
}

def test_an_interrupted_rollback_is_finished_before_anything_is_installed [] {
	print "test a run that finds a rollback that began (the process died after the restore) finishes it, and never installs the rejected config again..."
	# The previous file is already back, the restart did not happen: restart, verify, settle; the desired config stays rejected.
	let back = (scenario ok {live: "good: file\n", pending: "rollback-had\n", prev: "good: file\n"})
	assert equal [$back.code $back.live $back.pending $back.prev $back.restarts] [1 "good: file\n" null null 1]
	# The restore itself had not happened yet: the rejected file is still live; it is put back, not kept.
	let early = (scenario ok {live: (desired), pending: "rollback-had\n", prev: "good: file\n"})
	assert equal [$early.code $early.live $early.pending $early.restarts] [1 "good: file\n" null 1]
	# There was no previous file: the rollback removes the live one, and does not write it again.
	let none = (scenario ok {live: (desired), pending: "rollback-none\n"})
	assert equal [$none.code $none.live $none.pending $none.restarts] [1 null null 1]
	# A rollback that cannot be verified keeps its phase for the next run.
	let dead = (scenario noapi {live: "good: file\n", pending: "rollback-had\n", prev: "good: file\n"})
	assert equal [$dead.code $dead.live $dead.pending $dead.prev] [1 "good: file\n" "rollback-had" "good: file\n"]
}

def test_a_heartbeat_that_fails_stops_the_run [] {
	print "test a lock heartbeat whose touch fails (not only 255) stops the run before it changes anything..."
	let r = (scenario touchfail {live: "old: file\n"})
	assert equal [$r.code $r.live $r.restarts] [99 "old: file\n" 0]
	assert str contains $r.msg "lock heartbeat failed"
}

def test_an_answer_without_the_compared_fields_is_unreadable [] {
	print "test a configz whose kubeletconfig is empty reads as unreadable: no restart on it, and it does not pass the rollback's check..."
	let r = (scenario emptycfg {live: "old: file\n"})
	assert equal [$r.code $r.live $r.restarts $r.pending] [1 "old: file\n" 0 null]
	let rb = (scenario emptycfg {live: (desired), pending: "had\n", prev: "good: file\n"})
	assert equal [$rb.code $rb.live $rb.pending $rb.prev $rb.restarts] [1 "good: file\n" "rollback-had" "good: file\n" 1]
}

def test_a_marker_is_written_whole_or_not_at_all [] {
	print "test the marker and the backup go by a temporary file and a rename, so a failure leaves neither partial; a partial or unknown marker stops everything first..."
	let r = (scenario pendingmvfail {live: "old: file\n"})
	assert equal [$r.code $r.live $r.pending $r.prev $r.scraps $r.restarts] [1 "old: file\n" null null 0 0]
	for text in ["ha\n" "rollback-\n" "had x\n"] {
		let p = (scenario ok {live: "old: file\n", pending: $text, prev: "good: file\n"})
		assert equal [$p.code $p.live $p.restarts $p.prev] [1 "old: file\n" 0 "good: file\n"] $"marker ($text | to json --raw)"
		assert equal ($p.pending == null) false "kept"
		let c = (scenario ok {live: "old: file\n", pending: $text, prev: "good: file\n"} --check)
		assert equal $c.code 1
	}
}

def test_a_change_that_only_rewrites_the_text_restarts_nothing [] {
	print "test a file whose text differs while the kubelet already runs the args is rewritten whole and checked, with no restart, marker or backup..."
	let r = (scenario ok {live: "# an older spelling\n", running: (desired)})
	assert equal [$r.code $r.live $r.restarts $r.pending $r.prev $r.scraps] [0 (desired) 0 null null 0]
}

def test_a_failed_lock_release_is_said_with_the_error_that_stopped_the_run [] {
	print "test an error that stops the run and a lock that cannot be released are both reported, with the lock's path..."
	let r = (scenario touchfail {live: "old: file\n"} --rmlock)
	assert equal $r.code 99
	assert str contains $r.msg "lock heartbeat failed"
	assert str contains $r.msg ".lock also failed"
	assert str contains $r.msg "Read-only file system"
}

def test_a_marked_run_restarts_a_kubelet_that_never_got_the_restart [] {
	print "test a run that finds the file installed and the marker, and a kubelet still on the old args (the earlier run died before the restart), restarts it and settles..."
	let r = (scenario ok {live: (desired), pending: "had\n", prev: "good: file\n", running: "old: running\n"})
	assert equal [$r.code $r.live $r.pending $r.prev $r.restarts] [0 (desired) null null 1]
}

def test_an_interrupted_cleanup_never_leaves_a_marker_without_its_backup [] {
	print "test a cleanup that dies after the marker is removed leaves a backup nothing waits for, and the next apply goes on..."
	# A rollback is verified, the marker goes first, and removing the backup fails: no marker, and the backup stays.
	let r = (scenario prevrmfail {live: (desired), pending: "rollback-had\n", prev: "good: file\n"})
	assert equal [$r.code $r.pending $r.prev] [99 null "good: file\n"]
	assert str contains $r.msg "after the rollback"
	# The state it leaves (the previous file live, a leftover backup, no marker): the next apply installs as on a clean node.
	let next = (scenario ok {live: "good: file\n", prev: "good: file\n"})
	assert equal [$next.code $next.live $next.pending $next.prev $next.restarts] [0 (desired) null null 1]
}

def test_every_remote_operation_keeps_ssh_failure_apart [] {
	print "test an ssh that fails (255) during the conflict scan or the restart stops the run with no further login, the lock left to expire..."
	let scan = (scenario ssh255scan {live: "old: file\n"})
	assert equal [$scan.code $scan.live $scan.restarts $scan.lock] [99 "old: file\n" 0 true]
	assert str contains $scan.msg "ssh failed"
	assert str contains $scan.msg "left to expire"
	assert (($scan.ssh_calls) < 8) $"ssh calls ($scan.ssh_calls)"
	let restart = (scenario ssh255restart {live: "old: file\n"})
	assert equal [$restart.code $restart.live $restart.lock] [99 (desired) true]
	assert str contains $restart.msg "ssh failed while restarting"
	assert str contains $restart.msg "left to expire"
	assert (($restart.ssh_calls) < 20) $"ssh calls ($restart.ssh_calls)"
	assert equal ($restart.pending == null) false "the marker stays for the next run"
}

def test_a_failed_sync_after_a_rewrite_is_not_reported_as_unchanged [] {
	print "test a sync that fails after the rewrite's rename says the new file is installed and needs verifying, not that the live file is as it was..."
	let r = (scenario syncfail {live: "# an older spelling\n", running: (desired)})
	assert equal [$r.code $r.live $r.restarts $r.pending $r.scraps] [1 (desired) 0 null 0]
}

def test_check_changes_nothing [] {
	print "test --check exits 1 on a difference, an unchecked apply, or a file the kubelet does not run, and writes and restarts nothing..."
	let differs = (scenario ok {live: "old: file\n"} --check)
	assert equal [$differs.code $differs.live $differs.restarts $differs.pending] [1 "old: file\n" 0 null]
	let same = (scenario ok {live: (desired), running: (desired)} --check)
	assert equal [$same.code $same.restarts] [0 0]
	# The file copied in without a restart: the kubelet still runs the old args, so the check is not clean.
	let stale = (scenario ok {live: (desired), running: "old: running\n"} --check)
	assert equal [$stale.code $stale.restarts] [1 0]
	let unreadable = (scenario noapi {live: (desired)} --check)
	assert equal [$unreadable.code $unreadable.restarts] [1 0]
	let unchecked = (scenario ok {live: (desired), pending: "had\n", prev: "x\n"} --check)
	assert equal [$unchecked.code $unchecked.restarts $unchecked.pending] [1 0 "had"]
}

# PRONTO-2099: each wait has its own limit, started when it starts. The stand-in clock moves `step` at every reading, so a limit is a
# count of readings and nothing waits.
def test_the_run_has_a_time_limit_and_the_rollback_keeps_its_own [] {
	print "test every wait has its own limit: a slow first read does not undo a good change, a rollback that runs out says so..."
	# Out of time reading the kubelet's config before anything is written: nothing changed, nothing restarted.
	let before = (scenario noapi {live: "old: file\n"} --limits {read: 2500ms} --polls 50)
	assert equal [$before.code $before.live $before.pending $before.prev $before.restarts $before.leftover] [1 "old: file\n" null null 0 false]
	assert str contains $before.said "ran out of its limit of 2sec 500ms"
	assert str contains $before.said "the request failed" "the reason the reads failed is kept"
	# A first read that uses most of its time, then a restart that works: installed, restarted once, no rollback (one limit for both
	# would have refused here, or waited with no time left and rolled back a kubelet nobody asked).
	let slow = (scenario ok {live: "old: file\n"} --limits {read: 3sec, wait: 1sec, step: 2sec} --polls 50)
	assert equal [$slow.code $slow.live $slow.restarts $slow.pending $slow.prev] [0 (desired) 1 null null]
	# An earlier marker whose first read times out, and a kubelet that then answers with the file's args: the wait reads, finds
	# them, settles the marker; nothing is rolled back and nothing restarted.
	let marked = (scenario ok {live: (desired), running: (desired), pending: "had\n", prev: "old: file\n"} --limits {read: 1sec, step: 2sec} --polls 50)
	assert equal [$marked.code $marked.live $marked.pending $marked.prev $marked.restarts] [0 (desired) null null 0]
	# The wait after a restart always makes its read, even with no time: a limit of nothing still reads once.
	let once = (scenario ok {live: "old: file\n"} --limits {wait: 0sec, step: 1sec} --polls 50)
	assert equal [$once.code $once.live $once.restarts] [0 (desired) 1]
	# Out of time waiting after the restart, the kubelet still on the old args, many polls left: the wait stops at its limit, not at the
	# polls, and the rollback has its own: the old file is back, k3s restarted again, the marker settled.
	let after = (scenario stuck {live: "old: file\n"} --limits {wait: 2500ms} --polls 50)
	assert equal [$after.code $after.live $after.pending $after.prev $after.restarts $after.leftover] [1 "old: file\n" null null 2 false]
	assert str contains $after.said "this run restarted k3s"
	assert str contains $after.said "this run installed the new file"
	assert (($after.kubectl | lines | where {|l| $l =~ "--raw"} | length) < 10) "the wait stopped at the limit, not after 50 polls"
	# A matching file the kubelet does not run: this run restarts k3s, installs nothing, and says exactly that.
	let match = (scenario stuck {live: (desired), running: "old: running\n"} --limits {wait: 2500ms} --polls 50)
	assert equal [$match.code $match.restarts $match.live] [1 1 (desired)]
	assert str contains $match.said "this run restarted k3s"
	assert str contains $match.said "the file is as it was"
	# An earlier run's marker, a kubelet that never takes the file: this run did not restart k3s and does not say it did.
	let theirs = (scenario noapi {live: (desired), pending: "had\n", prev: "old: file\n"} --limits {wait: 2500ms} --polls 50)
	assert equal $theirs.code 1 $"theirs: ($theirs | reject kubectl | to nuon)"
	assert str contains $theirs.said "this run did not restart k3s"
	assert str contains $theirs.said "an earlier run's marker"
	# An earlier marker and a file that differs: this run installs the new file and says so, not that the marker's run did.
	let both_runs = (scenario stuck {live: "old: file\n", pending: "had\n", prev: "old: file\n"} --limits {wait: 2500ms} --polls 50)
	assert equal $both_runs.code 1 $"both_runs: ($both_runs | reject kubectl | to nuon)"
	assert str contains $both_runs.said "this run installed the new file"
	assert (not ($both_runs.said | str contains "earlier run's marker")) "the marker is not what installed it"
	# A restart command that fails is not a restart: the wait and the rollback go on as before, and the message says it failed.
	let failed = (scenario firstfail {live: "old: file\n"} --limits {wait: 2500ms} --polls 50)
	assert equal [$failed.code $failed.live $failed.pending $failed.prev] [1 "old: file\n" null null]
	assert str contains $failed.said "this run's restart command failed"
	assert (not ($failed.said | str contains "this run restarted k3s"))
	# A limit that passes during the pause before a read that would have matched: that read is made, nothing is rolled back.
	let jump = (scenario slowok {live: "old: file\n"} --limits {wait: 5min, nap: 10min} --polls 50)
	assert equal [$jump.code $jump.live $jump.restarts $jump.pending $jump.prev] [0 (desired) 1 null null]
	# The lock taken away while the wait ran: it is noticed before the rollback writes anything, so the file stays as it was installed.
	let lost = (scenario lostlock {live: "old: file\n"} --limits {wait: 500ms} --polls 50)
	assert equal [$lost.code $lost.live $lost.pending $lost.prev] [99 (desired) "had" "old: file\n"]
	assert str contains $lost.msg "heartbeat failed"
	# The cap of polls ends the wait before its limit: the message still says what this run did and what is on disk.
	let capped = (scenario stuck {live: "old: file\n"} --polls 3 --limits {wait: 1hr})
	assert equal $capped.code 1 $"capped: ($capped | reject kubectl | to nuon)"
	assert str contains $capped.said "after 3 reads"
	assert str contains $capped.said "this run restarted k3s"
	assert str contains $capped.said "this run installed the new file"
	# The rollback's limit runs out while the kubelet cannot be read: the reason is in the error, and with no previous file the message
	# does not claim one is back.
	let reason = (scenario noapi {live: "good: file\n", pending: "rollback-had\n", prev: "good: file\n"} --limits {rollback: 2500ms} --polls 50)
	assert equal $reason.code 99
	assert str contains $reason.msg "the request failed"
	assert str contains $reason.msg "the previous file is back"
	let reason_none = (scenario noapi {live: "good: file\n", pending: "rollback-none\n"} --limits {rollback: 2500ms} --polls 50)
	assert equal $reason_none.code 99 $"reason_none: ($reason_none | reject kubectl | to nuon)"
	assert str contains $reason_none.msg "the new file is removed (there was no previous file)"
	assert (not ($reason_none.msg | str contains "the previous file is back"))
	# ssh itself failing on that marker read: the run stops as an ssh failure with no further login (the lock is left to expire), and keeps the timeout text.
	let ok_calls = (scenario noapi {live: "good: file\n", pending: "rollback-had\n", prev: "good: file\n"} --limits {rollback: 2500ms} --polls 50)
	let s255 = (scenario ssh255marker {live: "good: file\n", pending: "rollback-had\n", prev: "good: file\n"} --limits {rollback: 2500ms} --polls 50)
	assert equal $s255.code 99 $"s255: ($s255 | reject kubectl | to nuon)"
	assert str contains $s255.msg "ssh failed, stopping"
	assert str contains $s255.msg "the rollback ran out of time"
	assert str contains $s255.msg "left to expire"
	assert equal $s255.lock true "no login is made to release the lock"
	assert (($s255.ssh_calls) < ($ok_calls.ssh_calls)) $"ssh calls ($s255.ssh_calls) against ($ok_calls.ssh_calls)"
	# A marker that cannot be read when the rollback's limit runs out: the timeout message stays and says what could not be read.
	let unread = (scenario noapi {live: "good: file\n", pending: "rollback-had\n", prev: "good: file\n"} --limits {rollback: 2500ms} --polls 50 --envs {CATFAIL: "1"})
	assert equal $unread.code 99 $"unread: ($unread | reject kubectl | to nuon)"
	assert str contains $unread.msg "the rollback ran out of time"
	assert str contains $unread.msg "the request failed"
	assert str contains $unread.msg "could not be read"
	# The run's own clock, with a real pause of 200ms and a limit of 300ms: the limit fires, so the default clock moves.
	let real = (scenario noapi {live: "old: file\n"} --limits {read: 300ms} --realclock --pause 200ms --polls 50)
	assert equal $real.code 1 $"real: ($real | reject kubectl | to nuon)"
	assert equal [$real.code $real.live $real.restarts] [1 "old: file\n" 0]
	assert str contains $real.said "ran out of its limit"
	# The rollback runs out too: an error, never a success, with the previous file back and the marker and backup kept.
	let both = (scenario stuck {live: "old: file\n"} --limits {wait: 2500ms, rollback: 1sec} --polls 50)
	assert equal [$both.code $both.live $both.pending $both.prev $both.restarts] [99 "old: file\n" "rollback-had" "old: file\n" 2]
	assert str contains $both.msg "the rollback ran out of time"
	assert equal $both.lock false "the lock is released"
	let none = (scenario stuck {} --limits {wait: 2500ms, rollback: 1sec} --polls 50)
	assert equal [$none.code $none.live $none.pending $none.restarts] [99 null "rollback-none" 2]
}

def test_nothing_in_the_scripts_runs_on_the_operators_machine [] {
	print "test no command named in a remote script runs here: systemctl is only ever called on the node..."
	for check in [false true] {
		let r = if $check { scenario ok {live: (desired), running: (desired)} --check } else { scenario ok {live: "old: file\n"} }
		assert equal $r.local_systemctl false $"check ($check)"
		assert equal $r.code 0
	}
}

def test_a_failed_sync_after_the_rename_keeps_the_marker_and_the_backup [] {
	print "test a sync that fails once the new file is installed keeps the marker and the previous file, and stops for the next run..."
	let r = (scenario syncfail {live: "old: file\n"})
	assert equal [$r.code $r.live $r.pending $r.prev $r.restarts] [1 (desired) "had" "old: file\n" 0]
	let none = (scenario syncfail {})
	assert equal [$none.code $none.live $none.pending $none.restarts] [1 (desired) "none" 0]
}

def test_a_failed_login_stops_the_polling_and_nothing_else_is_swallowed [] {
	print "test an ssh that fails (255) while reading configz stops the run at once, not after 60 more logins, and a failed cleanup is an error..."
	let r = (scenario ssh255raw {live: "old: file\n"})
	assert equal [$r.code $r.live $r.restarts] [99 "old: file\n" 0]
	assert str contains $r.msg "ssh failed"
	assert str contains $r.msg "left to expire"
	assert (($r.ssh_calls) < 12) $"ssh calls ($r.ssh_calls)"
	assert equal $r.lock true "no second login is made to release the lock after a failed one"
	let rm = (scenario rmfail {live: "old: file\n"})
	assert equal $rm.code 99
	assert str contains $rm.msg "removing"
	assert equal ($rm.pending == null) false "the marker survives, and the run says so"
	assert equal $rm.prev "old: file\n" "the marker goes first: while it stays, its backup stays"
}

def test_a_conflict_scan_that_fails_is_not_a_clean_result [] {
	print "test a drop-in that cannot be read, and a unit systemctl cannot print, stop the apply instead of reading as no conflict..."
	let locked = (scenario ok {live: "old: file\n"} --unreadable)
	assert equal [$locked.code $locked.live $locked.restarts] [99 "old: file\n" 0]
	assert str contains $locked.msg "looking for other kubelet-arg"
	let nounit = (scenario nounit {live: "old: file\n"})
	assert equal [$nounit.code $nounit.live $nounit.restarts] [99 "old: file\n" 0]
	assert str contains $nounit.msg "looking for other kubelet-arg"
}

def test_every_call_has_a_deadline [] {
	print "test every ssh has a connect timeout and keepalives, and every kubectl a request timeout..."
	let r = (scenario ok {live: "old: file\n"})
	assert str contains $r.ssh_opts "ConnectTimeout=10"
	assert str contains $r.ssh_opts "ServerAliveInterval=5"
	assert str contains $r.ssh_opts "ServerAliveCountMax=2"
	assert str contains $r.ssh_opts "BatchMode=yes"
	for line in ($r.kubectl | lines | where {|l| $l starts-with "get "}) { assert ($line =~ '--request-timeout=[0-9]+s') $line }
	# The target node's own configz by the name found for it, never the first node listed.
	let asked = ($r.kubectl | lines | where {|l| $l =~ "--raw" })
	assert ($asked | is-not-empty) "configz was asked"
	assert ($asked | all {|l| $l =~ "/api/v1/nodes/node1/proxy/configz" }) "configz is asked of no other node"
}

# PRONTO-2111: the node's name is found from its addresses, not from its hostname.
def test_the_run_reads_the_node_its_own_kubelet_runs_on [] {
	print "test the kubelet read is the node's own whatever its hostname or --node-name, and among two nodes..."
	let ip = {|a| $"2: eth0    inet ($a)/24 scope global eth0"}
	let host = {|addrs| $addrs | each {|a| do $ip $a } | prepend "1: lo    inet 127.0.0.1/8 scope host lo" | str join "\n" }
	# Read off what the run asked the API server: the configz, the annotation, the capacity and the pods all name the same node.
	let names = {|r, n|
		for part in [$"/api/v1/nodes/($n)/proxy/configz" $"get node/($n) --request-timeout=10s" $"get node/($n) --request-timeout=20s" $"spec.nodeName=($n)"] { assert str contains $r.kubectl $part }
	}
	let k = ((valid) | merge {kubeReserved: {cpu: "1"}})
	# The same name: the node's name is its hostname.
	let same = (scenario ok {live: "old: file\n"} --k $k --envs {NODES: "pronto-1\t10.0.0.1 pronto-1", HOST_IPS: (do $host ["10.0.0.1"])})
	assert equal [$same.code $same.restarts] [0 1]
	do $names $same "pronto-1"
	# Capital letters: the OS hostname is Pronto-1 (the address list says so), k3s registered pronto-1.
	let caps = (scenario ok {live: "old: file\n"} --k $k --envs {NODES: "pronto-1\t10.0.0.1 Pronto-1", HOST_IPS: (do $host ["10.0.0.1"])})
	assert equal [$caps.code $caps.restarts] [0 1]
	do $names $caps "pronto-1"
	# --node-name: a name that has nothing to do with the hostname.
	let named = (scenario ok {live: "old: file\n"} --k $k --envs {NODES: "edge-a\t10.0.0.1 some-host", HOST_IPS: (do $host ["10.0.0.1"])})
	assert equal [$named.code $named.restarts] [0 1]
	do $names $named "edge-a"
	# Two nodes, this one listed second: the first node listed is never taken for it, and neither is the one whose name looks like
	# this host's (its hostname is this host's, its address is not).
	let two = (scenario ok {live: "old: file\n"} --k $k --envs {NODES: "some-host\t10.0.0.9 some-host\nedge-b\t10.0.0.2 192.168.1.5 other-name", HOST_IPS: (do $host ["192.168.1.5" "10.0.0.2"])})
	assert equal [$two.code $two.restarts] [0 1]
	do $names $two "edge-b"
	assert (not ($two.kubectl | str contains "some-host"))
	# The check (which changes nothing) reads the same node.
	let chk = (scenario ok {live: (kubelet-config $k), running: (kubelet-config $k)} --check --k $k --envs {NODES: "edge-a\t10.0.0.1", HOST_IPS: (do $host ["10.0.0.1"])})
	assert equal $chk.code 0
	assert str contains $chk.kubectl "/api/v1/nodes/edge-a/proxy/configz"
	# The parse on its own: loopback never names a node, and a node's addresses are matched whole, not as a prefix.
	assert equal (own-node-name "127.0.0.1\n10.0.0.1\n" "a\t127.0.0.1\nb\t10.0.0.1 \n") "b"
	assert equal (own-node-name "10.0.0.1\n" "a\t10.0.0.11 \nb\t10.0.0.1 \n") "b"
}

def test_a_node_that_cannot_be_told_is_refused_before_anything_changes [] {
	print "test a run that cannot tell its node refuses before it reads the kubelet, writes the file or restarts k3s..."
	let one = "2: eth0    inet 10.0.0.1/24 scope global eth0"
	let cases = [
		[what envs said];
		["no node has its address" {NODES: "a\t10.0.0.7 a", HOST_IPS: $one} "none of the nodes the API server lists has an address this host has"]
		["two nodes have an address it has" {NODES: "a\t10.0.0.1 a\nb\t10.0.0.1 b", HOST_IPS: $one} "a, b all have an address this host has"]
		["it has no address" {NODES: "a\t10.0.0.1 a", HOST_IPS: "1: lo    inet 127.0.0.1/8 scope host lo"} "this host's addresses could not be read"]
	]
	for c in $cases {
		let r = (scenario ok {live: "old: file\n"} --envs $c.envs)
		assert equal [$c.what $r.code $r.live $r.restarts $r.pending] [$c.what 99 "old: file\n" 0 null]
		assert str contains $r.msg "cannot tell which node this kubelet runs on"
		assert str contains $r.msg $c.said
		assert str contains $r.msg "nothing changed"
		assert (not ($r.kubectl | str contains "configz")) $"($c.what): the kubelet was read"
		assert equal $r.lock false
	}
}

def test_a_dead_api_server_is_an_unreadable_read_and_the_name_is_found_when_it_answers [] {
	print "test a dead API server is an unreadable read (no restart without a marker, the rollback with one), and the name is found when it answers..."
	# No marker: the read is unreadable like a configz that fails, so the run ends with code 1 and nothing changed.
	for mode in [noapi empty] {
		let r = (scenario $mode {live: "old: file\n"})
		assert equal [$r.code $r.live $r.restarts $r.pending] [1 "old: file\n" 0 null] $mode
	}
	# A list with no node in it is the same: the API server is not answering yet.
	let none = (scenario ok {live: "old: file\n"} --envs {NODES: ""})
	assert equal [$none.code $none.live $none.restarts] [1 "old: file\n" 0]
	# A failed listing once, then it answers: the next poll reads on and the run restarts k3s once, as with a node that was always there.
	let flaky = (scenario nodesflaky {live: "old: file\n"})
	assert equal [$flaky.code $flaky.live $flaky.restarts] [0 (desired) 1]
	assert str contains $flaky.kubectl "/api/v1/nodes/node1/proxy/configz"
	# The marker and a dead API: the rollback runs (the same as the run without a name, on either marker).
	for m in ["had" "rollback-had"] {
		let r = (scenario noapi {live: (desired), pending: $"($m)\n", prev: "good: file\n"})
		assert equal [$r.code $r.live $r.restarts] [1 "good: file\n" 1] $m
	}
	# The API is down until the rollback's restart: the name is first found after it, and the previous file is back, the marker cleared.
	let late = (scenario nodesdown {live: (desired), pending: "had\n", prev: "good: file\n"} --polls 3)
	assert equal [$late.live $late.restarts $late.pending $late.prev] ["good: file\n" 1 null null]
	assert str contains $late.kubectl "/api/v1/nodes/node1/proxy/configz"
}

# PRONTO-2111: a node that cannot be told is a refusal only while this run has written and restarted nothing.
def test_a_refusal_ends_the_run_only_while_it_has_changed_nothing [] {
	print "test a node list that names no node (or several) refuses before anything is restarted, and after the run's first change it is one more unreadable read..."
	let host = "2: eth0    inet 10.0.0.1/24 scope global eth0"
	let none = "a\\t10.0.0.7 a"
	let two = "node1\\t10.0.0.1 node1\\nb\\t10.0.0.1 b"
	# 1. The rollback marker and a healthy API that names no node: refused before the restart, the previous file is not put back.
	let r1 = (scenario ok {live: "good: file\n", pending: "rollback-had\n", prev: "good: file\n"} --envs {NODES: $none})
	assert equal [$r1.code $r1.restarts $r1.pending] [99 0 "rollback-had"]
	assert str contains $r1.msg "this run changed nothing"
	assert str contains $r1.msg "marker"
	# 2. Marker "had", the API down until the rollback's restart, then a list that names no node: the rollback goes on (the wait reads
	# the refusal as unreadable), the previous file is back, and the marker is kept because the kubelet was not seen answering.
	let r2 = (scenario nodesdown {live: (desired), pending: "had\n", prev: "good: file\n"} --polls 3 --envs {NODES: $none})
	assert equal [$r2.code $r2.live $r2.restarts $r2.pending] [1 "good: file\n" 1 "rollback-had"]
	# 3. No marker, the node is found on the first read, the kubelet does not take the file, and the list turns ambiguous after the
	# restart: the name is kept, the rollback restarts once more and puts the previous file back, with no refusal.
	let r3 = (scenario stuck {live: "old: file\n"} --envs {AFTER_NODES: $two})
	assert equal [$r3.code $r3.live $r3.restarts $r3.pending] [1 "old: file\n" 2 null]
	assert equal ($r3.msg) ""
	# 4. Marker "had", the file differs, the list turns ambiguous after the restart: the name found before the restart is kept,
	# so the wait reads the kubelet, which runs the file, and the run ends settled.
	let r4 = (scenario ok {live: "old: file\n", pending: "had\n", prev: "good: file\n"} --envs {AFTER_NODES: $two})
	assert equal [$r4.code $r4.live $r4.restarts $r4.pending] [0 (desired) 1 null]
	# A mismatch with marker "had" before any write refuses until the list is fixed.
	let r5 = (scenario ok {live: (desired), pending: "had\n", prev: "good: file\n"} --envs {NODES: $none})
	assert equal [$r5.code $r5.live $r5.restarts $r5.pending] [99 (desired) 0 "had"]
	assert str contains $r5.msg "this run changed nothing"
	# The API is down for the lookup and the whole first read, then names no node, with the kubelet already on #Host's args and marker "had":
	# this run has changed nothing, so it refuses; it does not roll a good config back.
	let r6 = (scenario nodeslate {live: (desired), running: (desired), pending: "had\n", prev: "good: file\n"} --envs {NODES: $none, NODES_FAIL_FIRST: "3"})
	assert equal [$r6.code $r6.live $r6.restarts $r6.pending] [99 (desired) 0 "had"]
	assert str contains $r6.msg "this run changed nothing"
	# ip failing, or printing no address, is a refusal of its own, with a healthy kubelet and marker "had": the good config is not rolled back.
	for envs in [{IPFAIL: "1"} {HOST_IPS: ""}] {
		let r = (scenario ok {live: (desired), running: (desired), pending: "had\n", prev: "good: file\n"} --envs $envs)
		assert equal [$r.code $r.live $r.restarts $r.pending] [99 (desired) 0 "had"] ($envs | to nuon)
		assert str contains $r.msg "this host's addresses could not be read"
		assert (not ($r.msg | str contains "API server"))
	}
}
