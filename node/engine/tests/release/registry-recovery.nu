source ../../release_test.nu
source ../helpers/flow.nu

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
