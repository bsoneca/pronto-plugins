source ../../release_test.nu
source ../helpers/flow.nu

def test_a_previews_priority_class_is_below_every_pod_and_never_preempts [] {
	print "test a preview's PriorityClass is below every pod's, global to none and never preempts..."
	let c = (preview-priority-class {priorityClass: "pronto-preview", priority: -1000})
	assert equal $c.kind "PriorityClass"
	assert equal $c.metadata.name "pronto-preview"
	assert equal $c.value (-1000)
	assert equal $c.globalDefault false
	assert equal $c.preemptionPolicy "Never"
}

# PRONTO-2918: an image switchover waited out CloudNativePG's default switchoverDelay (3600 s).
def switchover-cluster [fields: record]: nothing -> record {
	let spec = ({instances: 3, primaryUpdateMethod: "switchover", imageName: "reg/db:old", postgresql: {parameters: {max_connections: "200"}}} | merge $fields)
	{metadata: {name: "aprende-db"}, spec: $spec, status: {phase: "Cluster in healthy state", readyInstances: $spec.instances}}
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

# A live Cluster as its operator reports it: the phase and how many instances are ready.
def reported [c: record, phase: string, ready: int]: nothing -> record {
	$c | upsert status {phase: $phase, readyInstances: $ready, conditions: [{type: "Ready", status: (if $phase == "Cluster in healthy state" { "True" } else { "False" }), reason: "ClusterIsNotReady"}]}
}

def test_a_database_change_over_a_cluster_that_cannot_roll_is_refused_before_any_write [] {
	print "test a render that changes the database image or a restarting parameter is refused over a Cluster whose operator is stuck, and one over a Cluster that is only busy, or that changes nothing, is not..."
	let healthy = "Cluster in healthy state"
	let plugin_error = "Cluster cannot proceed to reconciliation due to an error while interacting with plugins"
	let live = (reported (switchover-cluster {switchoverDelay: 120}) $healthy 3)
	let render = (switchover-cluster {switchoverDelay: 120, imageName: "reg/db:new"})
	# a healthy Cluster with every instance ready rolls: the render is applied as before
	assert equal (cluster-steps $render $live) [$render]
	# a plugin error holds the operator back with every instance still ready: refused, with the phase and the count
	let e = (try { cluster-steps $render (reported $live $plugin_error 3); "" } catch {|e| $e.msg })
	assert ($e | str contains $"phase '($plugin_error)', 3 of 3 instances ready") $e
	assert ($e | str contains "changes its image") $e
	assert ($e | str contains "Nothing was written") $e
	# the other phases that do not clear by themselves
	for phase in ["Unable to create required cluster objects" "Not enough disk space"] {
		let s = (try { cluster-steps $render (reported $live $phase 1); "" } catch {|e| $e.msg })
		assert ($s | str contains $"phase '($phase)', 1 of 3 instances ready") $s
	}
	# a phase that clears in time passes, whatever the count: one read must not refuse a release that would pass
	for phase in ["Switchover in progress" "Failing over" "Creating a new replica" "Applying configuration" "Upgrading cluster" "Waiting for the instances to become active"] {
		assert equal (cluster-steps $render (reported $live $phase 1)) [$render] $phase
	}
	# a healthy phase with a replica not yet ready passes: wait-standbys waits for it after the primary
	assert equal (cluster-steps $render (reported $live $healthy 1)) [$render]
	# a restarting parameter counts as the image does
	let params = (switchover-cluster {switchoverDelay: 120, postgresql: {parameters: {max_connections: "300"}}})
	let e3 = (try { cluster-steps $params (reported $live $plugin_error 3); "" } catch {|e| $e.msg })
	assert ($e3 | str contains "changes its parameters") $e3
	# a render that changes neither is no rollout: it passes whatever the Cluster says, and so does a first release
	let same = (switchover-cluster {switchoverDelay: 120})
	assert equal (cluster-steps $same (reported $live $plugin_error 1)) [$same]
	assert equal (cluster-steps $render null) [$render]
	guard-cluster-healthy null (reported $live $plugin_error 1)
	# a single instance in a stuck phase is refused too
	let one = (reported (switchover-cluster {instances: 1}) $plugin_error 0)
	let e4 = (try { cluster-steps (switchover-cluster {instances: 1, imageName: "reg/db:new"}) $one; "" } catch {|e| $e.msg })
	assert ($e4 | str contains "0 of 1 instances ready") $e4
}

def test_a_render_that_changes_the_plugins_may_repair_a_stuck_cluster [] {
	print "test a render whose plugins differ from the Cluster's passes over a stuck phase, and the defaults the live object adds are not a difference..."
	let plugin_error = "Cluster cannot proceed to reconciliation due to an error while interacting with plugins"
	let barman = {name: "barman-cloud.cloudnative-pg.io", isWALArchiver: true, parameters: {barmanObjectName: "aprende-backup"}}
	# the live object carries `enabled: true`, which the render does not write
	let live = (reported (switchover-cluster {switchoverDelay: 120, plugins: [($barman | upsert enabled true)]}) $plugin_error 3)
	let render = (switchover-cluster {switchoverDelay: 120, imageName: "reg/db:new", plugins: [$barman]})
	let e = (try { cluster-steps $render $live; "" } catch {|e| $e.msg })
	assert ($e | str contains "is stuck") "the same plugins, with the live defaults, are no repair"
	# another object store, another plugin, or none: the release is the repair
	let other = ($render | upsert spec.plugins [($barman | upsert parameters {barmanObjectName: "aprende-backup-2"})])
	assert equal (cluster-steps $other $live) [$other]
	let added = ($render | upsert spec.plugins [$barman {name: "other.cloudnative-pg.io"}])
	assert equal (cluster-steps $added $live) [$added]
	let dropped = ($render | upsert spec.plugins [])
	assert equal (cluster-steps $dropped $live) [$dropped]
}

def test_a_wait_for_the_primary_that_gives_up_says_what_the_cluster_reports [] {
	print "test the message of a primary that never came up carries the Cluster's phase, its Ready condition and its ready count..."
	let c = (reported (switchover-cluster {instances: 2}) "Cluster cannot proceed to reconciliation due to an error while interacting with plugins" 1)
	let m = (cluster-state $c)
	assert equal $m " (cluster phase 'Cluster cannot proceed to reconciliation due to an error while interacting with plugins', Ready=False ClusterIsNotReady, 1 of 2 instances ready)"
	assert equal (cluster-state ($c | reject status.conditions)) " (cluster phase 'Cluster cannot proceed to reconciliation due to an error while interacting with plugins', no Ready condition, 1 of 2 instances ready)"
	# a Cluster that cannot be read adds nothing
	assert equal (cluster-state null) ""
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
	# present but unreadable (the API refuses the read): kubectl's own error, never "missing"
	"" | save -f ($w.state | path join read_fail_secret)
	let denied = (in-world $w -c (script $w $body))
	assert ($denied.exit_code != 0) "an unreadable Secret was reported as read"
	assert (has $denied.stderr "reading the Secret aprende-backup-s3 in aprende: Error from server (Forbidden)") $denied.stderr
	assert (not (has $denied.stderr "neither in the SOPS file")) $denied.stderr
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

def test_scratch_files_go_under_the_runners_temp_folder [] {
	print "test the release's scratch files go under RUNNER_TEMP when the runner has one, else the system's temp folder..."
	let d = (mktemp -d -t runner-temp.XXXXXX | str trim)
	assert equal (with-env {RUNNER_TEMP: $d} { scratch temp-dir }) $d
	let f = (with-env {RUNNER_TEMP: $d} { mktemp --tmpdir-path (scratch temp-dir) node-tunnel.XXXXXX | str trim })
	assert ($f | str starts-with $d) $f
	assert equal (with-env {RUNNER_TEMP: null} { scratch temp-dir }) $nu.temp-dir
	assert equal (with-env {RUNNER_TEMP: ""} { scratch temp-dir }) $nu.temp-dir
	# the folder is put into command text (buildx's `type=oci,dest=...`): a relative path, a quote, a backtick or a newline is refused, not used
	for bad in ["relative/dir" "/tmp/it's" "/tmp/a\"b" "/tmp/a`b" "/tmp/a\nb"] {
		let r = (try { with-env {RUNNER_TEMP: $bad} { scratch temp-dir } | to json --raw } catch {|e| $e.msg })
		assert ($r | str contains "RUNNER_TEMP must be an absolute path") $"($bad | to json --raw): ($r)"
	}
	rm -rf $d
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
	# The schema refuses `--preview metal` before the engine runs, so the engine's own check is reached with a valid render whose preview is then set to metal.
	let m = (in-world $w -c (script $w ((inputs $w --preview rc) + " let node = \($node | upsert preview 'metal'\); preflight $app_info $node $fwd --check")))
	assert ($m.exit_code != 0) "a preview named metal was not refused"
	assert (has $m.stderr "would read secrets.metal.enc.yaml, production's SOPS file") $m.stderr
	assert equal (sops-calls $w) []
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

def test_a_preview_refuses_the_file_production_names [] {
	print "test a preview whose own file is the one production reads (its Node.secrets, or the default, by any path or link) is refused before sops runs, and the other previews and production are not..."
	let w = (sandbox)
	"apiVersion: v1\nkind: Secret\nmetadata:\n  name: keep\n" | save -f ($w.dir | path join sops.yaml)
	# Node.secrets is set for production alone, as an app must: the preview's own render never shows it.
	let cue = ($w.app | path join release.cue)
	open --raw $cue | str replace 'hooks: afterJobs' 'if _preview == "" {secrets: "secrets.blue.enc.yaml"}, hooks: afterJobs' | save -f $cue
	for f in [secrets.blue.enc.yaml secrets.rc.enc.yaml] { "" | save -f ($w.app | path join $f) }
	let b = (in-world $w -c (script $w ((inputs $w --preview blue) + " preflight $app_info $node $fwd --check")))
	assert ($b.exit_code != 0) "a preview named for production's file was not refused"
	assert (has $b.stderr "the preview blue would read secrets.blue.enc.yaml, the file production reads") $b.stderr
	assert equal (sops-calls $w) []
	# another preview with its own file still decrypts it, and only it
	let r = (in-world $w -c (script $w ((inputs $w --preview rc) + " preflight $app_info $node $fwd --check | length")))
	assert equal $r.exit_code 0 $r.stderr
	assert equal (sops-calls $w | each {|c| $c | split row "/" | last }) ["secrets.rc.enc.yaml"]
	# production names ./secrets.blue.enc.yaml: the same file, though not the same string
	open --raw $cue | str replace 'secrets: "secrets.blue.enc.yaml"' 'secrets: "./secrets.blue.enc.yaml"' | save -f $cue
	let d = (in-world $w -c (script $w ((inputs $w --preview blue) + " preflight $app_info $node $fwd --check")))
	assert ($d.exit_code != 0) "./secrets.blue.enc.yaml was not taken for the preview's file"
	assert (has $d.stderr "the preview blue would read secrets.blue.enc.yaml, the file production reads") $d.stderr
	# production names sub/secrets.blue.enc.yaml: another file than the preview's own, so the preview is allowed
	mkdir ($w.app | path join sub)
	"" | save -f ($w.app | path join sub secrets.blue.enc.yaml)
	open --raw $cue | str replace 'secrets: "./secrets.blue.enc.yaml"' 'secrets: "sub/secrets.blue.enc.yaml"' | save -f $cue
	let s = (in-world $w -c (script $w ((inputs $w --preview blue) + " preflight $app_info $node $fwd --check | length")))
	assert equal $s.exit_code 0 $s.stderr
	# sops got the preview's own file, not the one production names under sub/
	assert equal (sops-calls $w | last | split row " " | last | path expand) ($w.app | path join secrets.blue.enc.yaml | path expand)
	open --raw $cue | str replace 'secrets: "sub/secrets.blue.enc.yaml"' 'secrets: "secrets.blue.enc.yaml"' | save -f $cue
	# production names nothing and reads its default file, which is a link to the preview's own file
	open --raw $cue | str replace 'if _preview == "" {secrets: "secrets.blue.enc.yaml"}, ' '' | save -f $cue
	^ln -s ($w.app | path join secrets.blue.enc.yaml) ($w.app | path join secrets.metal.enc.yaml)
	let k = (in-world $w -c (script $w ((inputs $w --preview blue) + " preflight $app_info $node $fwd --check")))
	assert ($k.exit_code != 0) "a link from production's default file to the preview's file was not refused"
	assert (has $k.stderr "the preview blue would read secrets.blue.enc.yaml, the file production reads") $k.stderr
	rm -f ($w.app | path join secrets.metal.enc.yaml)
	open --raw $cue | str replace 'hooks: afterJobs' 'if _preview == "" {secrets: "secrets.blue.enc.yaml"}, hooks: afterJobs' | save -f $cue
	# production still decrypts the file it names
	let p = (in-world $w -c (script $w ((inputs $w) + " preflight $app_info $node $fwd --check | length")))
	assert equal $p.exit_code 0 $p.stderr
	assert equal (sops-calls $w | each {|c| $c | split row "/" | last }) ["secrets.rc.enc.yaml" "secrets.blue.enc.yaml" "secrets.blue.enc.yaml"]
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

def test_a_secret_the_api_cannot_read_is_not_called_missing_by_the_services_check [] {
	print "test a Secret read the API refuses fails check-read-secrets with kubectl's own error, for a tenant too, and says nothing of a SOPS file or a provisioner..."
	let w = (sandbox)
	mkdir ($w.state | path join secrets)
	"" | save -f ($w.state | path join secrets live-secret)
	"" | save -f ($w.state | path join read_fail_secret)
	let node = '{namespace: aprende, services: {n: {secrets: {A: live-secret}}}}'
	for flag in ["" "--tenant"] {
		let r = (in-world $w -c (script $w $"check-read-secrets ($node) [] [] [] ($flag)"))
		assert ($r.exit_code != 0) "an unreadable Secret passed"
		assert (has $r.stderr "reading the Secret live-secret in aprende: Error from server (Forbidden)") $r.stderr
		assert (not (has $r.stderr "neither in the SOPS file")) $r.stderr
		assert (not (has $r.stderr "provisioner")) $r.stderr
	}
	rm -rf $w.dir
}

# --- PRONTO-1823: the clients are registered once nothing refuses the release ---

# A release on runtime 1.28 and module v1.28.3, whose broker the provider google is signed in through.
def --wrapped release-on-1-28 [w: record, ...rest: string]: nothing -> record {
	in-world $w --runtime (runtime-dir-1-28) -c (script $w (with-node $w "upsert waits.primary 1 | upsert waits.standbys 1" $"release-app $app_info $node $meta $compose $facts [] (pushed-json) ($rest | str join ' ')"))
}

def test_a_refused_release_registers_no_client_and_an_accepted_one_registers_after_the_last_refusal [] {
	print "test a release the engine refuses (a Job outside jobOrder) registers no OIDC client and writes nothing, the same release without the fault registers its client and applies the manifests it validated..."
	let w = (sandbox-1-28)
	registering $w
	let ok = (release-on-1-28 $w)
	assert equal $ok.exit_code 0 $"the control release must pass: ($ok.stdout)\n($ok.stderr)"
	assert equal (register-lines $w | length) 1 "the accepted release registers once"
	let applied = (open --raw ($w.state | path join all_objects.jsonl) | lines | each {|l| $l | from json } | flatten)
	let vars = ($applied | where kind == "Deployment" and metadata.name == "aprende-auth" | last | get spec.template.spec.containers | first | get env | each {|e| [$e.name ($e.value? | default "")] } | into record)
	assert equal $vars.OIDC_GOOGLE_CLIENT_ID "registered-google" "the applied auth Deployment holds the registered id"
	assert equal $vars.OIDC_GOOGLE_ISSUER "https://id.example.com" "and the broker's issuer"
	assert equal $vars.OIDC_GOOGLE_AUTHORIZE_PARAMS "provider=google" "and the settings the broker shapes, which the validated render already held"
	assert (not ($vars | values | any {|v| $v == "origin" })) "the placeholder is only in the server's dry run of the validated render, never in what is applied"
	rm -rf $w.dir
	# the fault: a Job the jobOrder does not name
	let w = (sandbox-1-28)
	registering $w
	let r = (in-world $w --runtime (runtime-dir-1-28) -c (script $w (with-node $w "upsert jobOrder [] | upsert waits.primary 1 | upsert waits.standbys 1" $"release-app $app_info $node $meta $compose $facts [] (pushed-json)")))
	assert ($r.exit_code != 0) "the release must be refused"
	assert (has $r.stderr "are not in jobOrder") $r.stderr
	assert equal (register-lines $w) [] "no client was registered"
	assert equal (writes $w) [] "and nothing was written"
	rm -rf $w.dir
}

def test_a_registration_that_changes_more_than_a_clients_id_is_refused_before_anything_is_written [] {
	print "test a registration that also moves a setting (the issuer) is refused before any object is applied, naming it..."
	let w = (sandbox-1-28)
	registering $w --extra "| upsert OIDC_GOOGLE_ISSUER 'https://other.example.com'"
	let r = (release-on-1-28 $w)
	assert ($r.exit_code != 0) "the release must be refused"
	assert (has $r.stderr "OIDC_GOOGLE_ISSUER") $r.stderr
	assert (has $r.stderr "nothing is applied") $r.stderr
	assert equal (writes $w | where {|c| not ($c | str ends-with "<- Namespace/aprende") }) [] "nothing but the Namespace, applied before registration as always, was written"
	rm -rf $w.dir
}

def test_a_check_registers_nothing_and_the_rc_registers_at_its_own_origin_after_validation [] {
	print "test a check registers nothing and shapes nothing, the rc registers once at its own origin, and a refused rc registers none..."
	let w = (sandbox-1-28)
	registering $w
	let r = (release-on-1-28 $w --check)
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	assert equal (register-lines $w) [] "a check registers nothing"
	assert (not ($w.dir | path join deno.log | path exists)) "deno ran for neither: nothing was shaped or registered"
	rm -rf $w.dir
	# the rc is a deployment with an origin of its own, as it was: its client is registered there, once, and a refused rc registers none
	let rc = {|node_change: string|
		let w = (sandbox-1-28)
		registering $w
		let r = (in-world $w --runtime (runtime-dir-1-28) -c (script $w $"(inputs $w --preview rc) let node = \($node | upsert waits.primary 1 | upsert waits.standbys 1 | ($node_change)\); release-app $app_info $node $meta $compose $facts [] (pushed-json)"))
		{w: $w, r: $r}
	}
	let ok = (do $rc "upsert preview rc")
	assert equal $ok.r.exit_code 0 $"($ok.r.stdout)\n($ok.r.stderr)"
	assert equal (register-lines $ok.w | length) 1 "the rc registers once"
	assert ((open --raw ($ok.w.dir | path join deno.log)) | str contains "register.ts https://rc.aprende.bsoneca.com ") "at its own origin"
	rm -rf $ok.w.dir
	let refused = (do $rc "upsert jobOrder []")
	assert ($refused.r.exit_code != 0) "the rc with a Job outside jobOrder is refused"
	assert equal (register-lines $refused.w) [] "and registers nothing"
	rm -rf $refused.w.dir
}

def test_a_runtime_without_the_export_that_shapes_the_settings_is_refused_before_anything_is_registered [] {
	print "test a runtime whose identity/register.ts exports no brokeredSettings is refused naming it and the runtime, before anything is registered or written..."
	let w = (sandbox-1-28)
	registering $w
	"" | save -f ($w.dir | path join eval_fails)
	let r = (release-on-1-28 $w)
	assert ($r.exit_code != 0) "the release must be refused"
	let err = ($r.stderr | str replace -ra '[\s|]+' ' ')
	assert ($err | str contains "brokeredSettings") $err
	assert ($err | str contains "1.28.2") $err
	assert equal (register-lines $w) [] "no client was registered"
	assert equal (writes $w) [] "nothing was written"
	rm -rf $w.dir
}

# The compose project of an app that names the broker as the issuer of its provider itself and leaves the client to register: from pronto 1.31 upstream's registerClients marks such a
# provider OIDC_<P>_BROKERED when the issuer is a pronto broker, which brokeredSettings only does for an issuer it fills in itself.
def explicit-issuer [w: record, --broker] {
	let compose = (open ($w.dir | path join compose.json) | update services.auth.environment {PRONTO_CONFIG: "{\"deployments\":{}}", OIDC_GOOGLE_ISSUER: "https://id.explicit.example", OIDC_GOOGLE_CLIENT_ID: "origin"})
	$compose | to json | save -f ($w.dir | path join compose.json)
	if $broker { "https://id.explicit.example\n" | save -f ($w.dir | path join brokers) }
}

def test_an_app_that_names_the_broker_as_its_issuer_is_validated_with_the_settings_registration_leaves [] {
	print "test a provider with its own issuer that is a pronto broker and a client still \"origin\" is planned with OIDC_<P>_BROKERED (what registerClients adds), registers once, and applies what it validated; an issuer that is no broker gets none..."
	for broker in [true false] {
		let w = (sandbox-1-28)
		explicit-issuer $w --broker=$broker
		registering $w
		let r = (release-on-1-28 $w)
		assert equal $r.exit_code 0 $"broker ($broker): ($r.stdout)\n($r.stderr)"
		assert equal (register-lines $w | length) 1 "registered once"
		let applied = (open --raw ($w.state | path join all_objects.jsonl) | lines | each {|l| $l | from json } | flatten)
		let vars = ($applied | where kind == "Deployment" and metadata.name == "aprende-auth" | last | get spec.template.spec.containers | first | get env | each {|e| [$e.name ($e.value? | default "")] } | into record)
		assert equal $vars.OIDC_GOOGLE_ISSUER "https://id.explicit.example"
		assert equal $vars.OIDC_GOOGLE_CLIENT_ID "registered-google" "the registered id is applied"
		assert equal ($vars | get -o OIDC_GOOGLE_BROKERED) (if $broker { "true" } else { null }) "the brokered mark is the issuer's"
		rm -rf $w.dir
	}
}

def test_a_release_stopped_before_its_first_write_registers_no_client [] {
	print "test a release the server's dry run refuses, one quiesce.when answers busy, and one whose registration fails, each leaves no client registered (the first two) and applies nothing (all three)..."
	# the server's dry run refuses the Cluster
	let w = (sandbox-1-28)
	registering $w
	"Cluster" | save -f ($w.state | path join reject)
	let r = (release-on-1-28 $w)
	assert ($r.exit_code != 0) "the dry run's refusal stops the release"
	assert equal (register-lines $w) [] "and no client was registered"
	rm -rf $w.dir
	# quiesce.when says busy
	let w = (sandbox-1-28)
	registering $w
	let r = (in-world $w --runtime (runtime-dir-1-28) -c (script $w (with-node $w "upsert waits.primary 1 | upsert waits.standbys 1 | upsert quiesce.deployments [aprende-crud] | upsert quiesce.when [sh -c 'echo busy']" $"release-app $app_info $node $meta $compose $facts [] (pushed-json)")))
	assert ($r.exit_code != 0) "busy stops the release"
	assert (has $r.stderr "quiesce.when says busy") $r.stderr
	assert equal (register-lines $w) [] "and no client was registered"
	rm -rf $w.dir
	# the registration itself fails: the release ends as any other failure of its try does, with no object applied
	let w = (sandbox-1-28)
	"error make {msg: 'issuer refused the client'}\n" | save -f ($w.dir | path join register.nu)
	let r = (release-on-1-28 $w)
	assert ($r.exit_code != 0) "a failed registration stops the release"
	assert (has $r.stderr "issuer refused the client") $r.stderr
	assert (not (writes $w | any {|c| $c | str contains "Deployment/aprende-auth" })) "no Deployment was applied"
	assert (not (writes $w | any {|c| $c | str contains "Job/" })) "no Job was applied"
	rm -rf $w.dir
}
