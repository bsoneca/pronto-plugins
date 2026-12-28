source ../../release_test.nu
source ../helpers/flow.nu
source ../helpers/registry.nu
source ../helpers/seed-lease.nu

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
	let body = $"use ($engine_dir | path join registry.nu); let build = {registry: {host: '127.0.0.1:5000', namespace: 'pronto-registry', deployment: 'registry', collect: 'on'}}; registry prune '127.0.0.1:1' $build"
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

def test_a_live_image_that_cannot_be_checked_stops_the_prune [] {
	print "test a registry that answers 503 for an image the cluster names stops the prune before any delete or collection..."
	let w = (sandbox)
	let digest = ("sha256:" + (0..63 | each {"a"} | str join))
	$"127.0.0.1:5000/aprende-crud:release@($digest)" | save -f ($w.state | path join inuse)
	let r = (with-registry $w 503 {|port|
		let body = $"use ($engine_dir | path join registry.nu); let build = {registry: {host: '127.0.0.1:5000', namespace: 'pronto-registry', deployment: 'registry', collect: 'on'}}; registry prune '127.0.0.1:($port)' $build"
		in-world $w -c $body
	})
	assert ($r.exit_code != 0)
	assert (has $r.stderr "the registry answered 503 for the live image aprende-crud") $r.stderr
	assert (not ((calls $w) | any {|c| $c | str starts-with "exec" })) "no collection"
	assert (not (($w.state | path join lease registry-gc-lock) | path exists)) "and the lock it took is released"
	# a 404: the registry does not hold it, nothing to protect: the prune goes on to the collection
	let r404 = (with-registry $w 404 {|port|
		let body = $"use ($engine_dir | path join registry.nu); let build = {registry: {host: '127.0.0.1:5000', namespace: 'pronto-registry', deployment: 'registry', collect: 'on'}}; registry prune '127.0.0.1:($port)' $build"
		in-world $w -c $body
	})
	assert (not (has $r404.stderr "the registry answered")) $r404.stderr
	rm -rf $w.dir
}

def test_a_held_cleanup_deletes_and_collects_nothing_and_the_release_goes_on [] {
	print "test a held clean-up (the default, and a record without the setting) deletes no tag, collects nothing, restarts nothing and records the collection deferred; `on` does both..."
	let tail = "registry: {host: '127.0.0.1:5000', namespace: 'pronto-registry', deployment: 'registry'"
	for held in [$"{($tail), collect: 'held'}}" $"{($tail)}}"] {
		for verb in [prune collect] {
			let w = (sandbox)
			# an upload is not open, a blob cache is on and a restart is owed: all that would make a collection run and restart
			held-scene $w
			let r = (with-fake-registry $w {|port|
				let args = if $verb == "prune" { $"'127.0.0.1:($port)' $build" } else { "$build ''" }
				in-world $w -c $"use ($engine_dir | path join registry.nu); let build = ($held); registry ($verb) ($args)"
			})
			assert equal $r.exit_code 0 $"($verb) held: ($r.stdout)($r.stderr)"
			assert (has $r.stdout "clean-up is held") $r.stdout
			assert (has $r.stdout "the registry holds") "the held line says the registry's size"
			assert (not ((requests-seen $w) | str contains "DELETE")) $"($verb) held deletes no tag and no revision"
			assert (not ((calls $w) | any {|x| ($x | str contains "garbage-collect") or ($x | str contains "rollout restart") or ($x | str contains "restart-pending") or ($x | str contains "_manifests/revisions") })) $"($verb) held lists no revision, collects and restarts nothing"
			assert (not (($w.state | path join lease registry-gc-lock) | path exists)) "and the lock is released"
			rm -rf $w.dir
		}
	}
	# the held answer is a reason, so the release records the collection `pending` (deferred), never `true`
	let w = (sandbox)
	let held = (in-world $w -c $"use ($engine_dir | path join registry.nu); let build = {registry: {host: '127.0.0.1:5000', namespace: 'pronto-registry', deployment: 'registry'}}; registry collect $build ''")
	assert (has $held.stdout "clean-up is held") $held.stdout
	rm -rf $w.dir
	# `on` is today's engine: the stale keep tag is deleted and the registry collected
	let w = (sandbox)
	held-scene $w
	let r = (with-fake-registry $w {|port|
		in-world $w -c $"use ($engine_dir | path join registry.nu); let build = {registry: {host: '127.0.0.1:5000', namespace: 'pronto-registry', deployment: 'registry', collect: 'on'}}; registry prune '127.0.0.1:($port)' $build"
	})
	assert equal $r.exit_code 0 $"($r.stdout)($r.stderr)"
	assert ((requests-seen $w) | str contains "DELETE /v2/app/manifests/keep-0000000000000000") "on deletes the stale keep tag"
	assert equal (digest-deletes $w | length) 2 "and both revisions, which the stale keep- tag alone reached"
	assert ((calls $w) | any {|x| $x | str contains "garbage-collect" }) "and collects"
	rm -rf $w.dir
}

# One repository with a stale keep- tag on an image and a second, untagged image: what a held clean-up must leave and an `on` one deletes.
def held-scene [w: record] {
	let a = (registry-image "held-a")
	let b = (registry-image "held-b")
	registry-scene $w {app: {tags: {"keep-0000000000000000": $a}, manifests: [$a $b]}}
}

# The scene of the clean-up of revisions: `app` holds an index X, named by the cluster and tagged by nothing yet, with two children, and two
# untagged images; `other` has an image tagged `release` and an untagged one that a stale keep- tag alone kept; `solo` has an untagged image and no tag at all.
def cleanup-scene [w: record, --delete = true, --fail-delete-at = 0, --refuse: list<string> = []]: nothing -> record {
	let c1 = (registry-image "child-1")
	let c2 = (registry-image "child-2")
	let x = (registry-index [$c1 $c2])
	let u1 = (registry-image "untagged-1")
	let u2 = (registry-image "untagged-2")
	let y = (registry-image "tagged-y")
	let v = (registry-image "kept-by-a-stale-keep-tag")
	let wi = (registry-image "solo-w")
	registry-scene $w {
		app: {tags: {}, manifests: [$x $c1 $c2 $u1 $u2]}
		other: {tags: {release: $y, "keep-1111111111111111": $v}, manifests: [$y $v]}
		solo: {tags: {}, manifests: [$wi]}
	} --delete=$delete --fail-delete-at $fail_delete_at --refuse $refuse
	$"127.0.0.1:5000/app:release@($x.digest)" | save -f ($w.state | path join inuse)
	{x: $x, c1: $c1, c2: $c2, u1: $u1, u2: $u2, y: $y, v: $v, w: $wi}
}

const prune_on = "let build = {registry: {host: '127.0.0.1:5000', namespace: 'pronto-registry', deployment: 'registry', collect: 'on'}}"

def test_the_collection_deletes_by_digest_what_no_tag_of_a_repository_reaches_and_runs_without_the_flag [] {
	print "test every revision no tag of its repository reaches is deleted by digest, a live image keep-tagged by the prune survives with its children, and the collection has no --delete-untagged..."
	let w = (sandbox)
	let m = (cleanup-scene $w)
	let r = (with-fake-registry $w {|port|
		in-world $w -c $"use ($engine_dir | path join registry.nu); ($prune_on); registry prune '127.0.0.1:($port)' $build"
	})
	assert equal $r.exit_code 0 $"($r.stdout)($r.stderr)"
	let deleted = (digest-deletes $w)
	let gone = ($deleted | where status == "202" | each {|d| $"($d.repo)@($d.digest)" } | sort)
	let want = ([[app $m.u1] [app $m.u2] [other $m.v] [solo $m.w]] | each {|p| $"($p.0)@($p.1.digest)" } | sort)
	assert equal $gone $want "exactly the revisions no tag of their repository reaches"
	assert equal ($deleted | length) 4 "and no other delete, the index X and its children (keep-tagged by the prune, though no other repository names them) and `release` included"
	let state = (open ($w.dir | path join registry.json))
	assert (($m.x.digest in ($state.repos.app.manifests | columns)) and ($m.c1.digest in ($state.repos.app.manifests | columns)) and ($m.c2.digest in ($state.repos.app.manifests | columns))) "the live index and its children are still there"
	assert (($state.repos.app.tags | columns | any {|t| $t | str starts-with "keep-" })) "keep-tagged by the prune"
	assert (($m.y.digest in ($state.repos.other.manifests | columns))) "the image `release` tags is still there"
	let log = (calls $w)
	assert ($log | any {|x| $x | str contains "garbage-collect" }) "collected"
	assert (not ($log | any {|x| $x | str contains "delete-untagged" })) "without --delete-untagged"
	rm -rf $w.dir
}

def test_a_registry_that_may_not_delete_stops_the_clean_up_before_its_first_delete [] {
	print "test a registry with storage.delete.enabled off fails the step clearly before any delete and collects nothing..."
	let w = (sandbox)
	cleanup-scene $w --delete=false | ignore
	let r = (with-fake-registry $w {|port|
		in-world $w -c $"use ($engine_dir | path join registry.nu); ($prune_on); registry prune '127.0.0.1:($port)' $build"
	})
	assert ($r.exit_code != 0) "the prune fails"
	assert (has $r.stderr "storage.delete.enabled is off") $r.stderr
	assert equal (digest-deletes $w | length) 0 "no revision was deleted"
	assert (not ((calls $w) | any {|x| $x | str contains "garbage-collect" })) "nothing is collected"
	rm -rf $w.dir
}

def test_a_manifest_a_tag_names_that_cannot_be_read_stops_the_clean_up_before_any_delete [] {
	print "test a tag whose manifest the registry cannot answer stops the step before it deletes anything, in any repository..."
	let w = (sandbox)
	cleanup-scene $w --refuse ["other/release"] | ignore
	let r = (with-fake-registry $w {|port|
		in-world $w -c $"use ($engine_dir | path join registry.nu); ($prune_on); registry prune '127.0.0.1:($port)' $build"
	})
	assert ($r.exit_code != 0) "the prune fails"
	assert (has $r.stderr "answered 503 for other/release") $r.stderr
	assert equal (digest-deletes $w | length) 0 "no revision was deleted, not even those of the repositories read before it"
	assert (not ((calls $w) | any {|x| $x | str contains "garbage-collect" })) "nothing is collected"
	rm -rf $w.dir
}

def test_a_clean_up_stopped_after_some_deletes_is_safe_and_the_next_one_finishes [] {
	print "test a registry that fails one delete stops the step with some revisions deleted and nothing collected, and the next prune deletes the rest, never one a tag reaches..."
	let w = (sandbox)
	let m = (cleanup-scene $w --fail-delete-at 3)
	let first = (with-fake-registry $w {|port|
		in-world $w -c $"use ($engine_dir | path join registry.nu); ($prune_on); registry prune '127.0.0.1:($port)' $build"
	})
	assert ($first.exit_code != 0) "the first prune fails"
	assert (has $first.stderr "answered 500") $first.stderr
	assert equal (digest-deletes $w | where status == "202" | length) 2 "two revisions were deleted before it"
	assert (not ((calls $w) | any {|x| $x | str contains "garbage-collect" })) "and nothing was collected"
	let second = (with-fake-registry $w {|port|
		in-world $w -c $"use ($engine_dir | path join registry.nu); ($prune_on); registry prune '127.0.0.1:($port)' $build"
	})
	assert equal $second.exit_code 0 $"($second.stdout)($second.stderr)"
	let state = (open ($w.dir | path join registry.json))
	let left = ($state.repos | items {|name, r| $r.manifests | columns | each {|d| $"($name)@($d)" } } | flatten | sort)
	let want = ([[app $m.x] [app $m.c1] [app $m.c2] [other $m.y]] | each {|p| $"($p.0)@($p.1.digest)" } | sort)
	assert equal $left $want "only what a tag reaches is left, the three untagged and the stale keep- tag's image gone"
	assert ((calls $w) | any {|x| $x | str contains "garbage-collect" }) "and the second prune collected"
	rm -rf $w.dir
}

def test_the_collection_script_runs_garbage_collect_without_the_untagged_flag [] {
	print "test the script the pod runs is `registry garbage-collect` on the config alone..."
	let w = (sandbox)
	let r = (in-world $w -c $"use ($engine_dir | path join registry.nu); registry gc-script /tmp/stamp 500")
	assert equal $r.exit_code 0 $r.stderr
	assert (has $r.stdout "registry garbage-collect /etc/distribution/config.yml &") $r.stdout
	assert (not (has $r.stdout "delete-untagged")) "no --delete-untagged"
	rm -rf $w.dir
}

def test_the_collection_waits_for_releases_in_flight [] {
	print "test the collection is skipped while another release holds a lease or the collector's lock, runs with only its own, and a release waits out no lock..."
	let w = (sandbox)
	let build = "{registry: {host: '127.0.0.1:5000', namespace: 'pronto-registry', deployment: 'registry', collect: 'on'}}"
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
	let use = $"use ($engine_dir | path join registry.nu); let build = {registry: {host: '127.0.0.1:5000', namespace: 'pronto-registry', deployment: 'registry', collect: 'on'}};"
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
	let use = $"use ($engine_dir | path join registry.nu); let build = {registry: {host: '127.0.0.1:5000', namespace: 'pronto-registry', deployment: 'registry', collect: 'on'}};"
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
	let use = $"use ($engine_dir | path join registry.nu); let build = {registry: {host: '127.0.0.1:5000', namespace: 'pronto-registry', deployment: 'registry', collect: 'on'}};"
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
	let use = $"use ($engine_dir | path join registry.nu); let build = {registry: {host: '127.0.0.1:5000', namespace: 'pronto-registry', deployment: 'registry', collect: 'on'}};"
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
	let use = $"use ($engine_dir | path join registry.nu); let build = {registry: {host: '127.0.0.1:5000', namespace: 'pronto-registry', deployment: 'registry', collect: 'on'}};"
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
	let use = $"use ($engine_dir | path join registry.nu); let build = {registry: {host: '127.0.0.1:5000', namespace: 'pronto-registry', deployment: 'registry', collect: 'on'}};"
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
	let use = $"use ($engine_dir | path join registry.nu); let build = {registry: {host: '127.0.0.1:5000', namespace: 'pronto-registry', deployment: 'registry', collect: 'on'}};"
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
	let use = $"use ($engine_dir | path join registry.nu); let build = {registry: {host: '127.0.0.1:5000', namespace: 'pronto-registry', deployment: 'registry', collect: 'on'}};"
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
	let body = $"use ($engine_dir | path join registry.nu); let build = {registry: {host: '127.0.0.1:5000', namespace: 'pronto-registry', deployment: 'registry', collect: 'on'}}; registry prune '127.0.0.1:1' $build"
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
		in-world $w -c $"use ($engine_dir | path join registry.nu); let build = {registry: {host: '127.0.0.1:5000', namespace: 'pronto-registry', deployment: 'registry', collect: 'on'}}; registry prune '127.0.0.1:($port)' $build"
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
		in-world $k -c $"use ($engine_dir | path join registry.nu); let build = {registry: {host: '127.0.0.1:5000', namespace: 'pronto-registry', deployment: 'registry', collect: 'on'}}; registry prune '127.0.0.1:($port)' $build"
	})
	assert ($kept.exit_code != 0) "a failed delete stops the prune"
	assert (has $kept.stderr "[lock kept]") $kept.stderr
	assert (($k.state | path join lease registry-gc-lock) | path exists) "and the lock is not released under a delete that may still land"
	rm -rf $k.dir
	# every renewal succeeding: all three keep tags are deleted, one renewal each
	let o = (sandbox)
	let all = (with-tag-registry $o $tags {|port|
		in-world $o -c $"use ($engine_dir | path join registry.nu); let build = {registry: {host: '127.0.0.1:5000', namespace: 'pronto-registry', deployment: 'registry', collect: 'on'}}; registry prune '127.0.0.1:($port)' $build"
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

# A registry that answers what the prune asks of it for the images the cluster names (a HEAD, a manifest GET and a manifest PUT each), with one
# repository holding the tags `tags`, for as long as `body` runs. Each of those requests takes `delay` seconds and ages the collector's lock by
# `aging` seconds more, as a registry that answers slowly would (the engine reads the Lease's age, so the lock runs out without the test
# waiting out its hold). It logs every request to `requests` and every DELETE to `deleted` in the sandbox dir. {port} to the body.
def with-slow-registry [w: record, aging: int, delay: float, tags: list<string>, body: closure]: nothing -> any {
	let script = ($w.dir | path join slowregistry.py)
	r#'
import http.server, json, os, time, datetime
STATE, DIR, AGING, DELAY, TAGS = '@STATE@', '@DIR@', @AGING@, @DELAY@, @TAGS@
def age_lock():
    p = STATE + '/lease/registry-gc-lock'
    if os.path.exists(p):
        o = json.load(open(p))
        t = datetime.datetime.fromisoformat(o['spec']['renewTime'].replace('Z', '+00:00')) - datetime.timedelta(seconds=AGING)
        o['spec']['renewTime'] = t.astimezone(datetime.timezone.utc).strftime('%Y-%m-%dT%H:%M:%S.%fZ')
        json.dump(o, open(p, 'w'))
class H(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    def reply(self, code, body=b"", ctype="application/json"):
        self.send_response(code); self.send_header("Content-Type", ctype); self.send_header("Content-Length", str(len(body))); self.end_headers()
        if self.command != "HEAD": self.wfile.write(body)
    def slow(self):
        time.sleep(DELAY); age_lock()
        open(DIR + '/requests', 'a').write(self.command + ' ' + self.path + '\n')
    def do_HEAD(self):
        self.slow(); self.reply(200)
    def do_GET(self):
        if self.path.startswith('/v2/_catalog'): self.reply(200, json.dumps({"repositories": ["r"]}).encode())
        elif self.path.endswith('/tags/list'): self.reply(200, json.dumps({"name": "r", "tags": TAGS}).encode())
        else:
            self.slow(); self.reply(200, b"{}", "application/vnd.oci.image.manifest.v1+json")
    def do_PUT(self):
        self.rfile.read(int(self.headers.get('Content-Length', 0)))
        self.slow(); self.reply(201)
    def do_DELETE(self):
        open(DIR + '/deleted', 'a').write(self.path + "\n")
        self.reply(202)
    def log_message(self, *a): pass
s = http.server.ThreadingHTTPServer(('127.0.0.1', 0), H)
open(DIR + '/port', 'w').write(str(s.server_address[1]))
s.serve_forever()
'# | str replace '@TAGS@' ($tags | to json --raw) | str replace '@AGING@' ($aging | into string) | str replace '@DELAY@' ($delay | into string) | str replace '@STATE@' $w.state | str replace -a '@DIR@' $w.dir | save -f $script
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

# The prune of a sandbox whose registry listens on `port`, its lock renewed every second of the engine's own clock.
def prune-slow [w: record, port: string]: nothing -> record {
	with-env {PRONTO_TEST_REGISTRY_RENEW_SECONDS: "1"} {
		in-world $w -c $"use ($engine_dir | path join registry.nu); let build = {registry: {host: '127.0.0.1:5000', namespace: 'pronto-registry', deployment: 'registry', collect: 'on'}}; registry prune '127.0.0.1:($port)' $build"
	}
}

# The same prune, answering what a release records of its failure: the first 250 characters of its message (settle-maintenance cuts it there).
def prune-recorded [w: record, port: string]: nothing -> record {
	with-env {PRONTO_TEST_REGISTRY_RENEW_SECONDS: "1"} {
		in-world $w -c $"use ($engine_dir | path join registry.nu); let build = {registry: {host: '127.0.0.1:5000', namespace: 'pronto-registry', deployment: 'registry', collect: 'on'}}; let m = \(try { registry prune '127.0.0.1:($port)' $build; '' } catch {|e| $e.msg }\); print \($m | str substring 0..249\)"
	}
}

# How many of the registry's requests a sandbox logged, by verb.
def requests-of [w: record, verb: string]: nothing -> int {
	let f = ($w.dir | path join requests)
	if not ($f | path exists) { return 0 }
	open --raw $f | lines | where {|l| $l | str starts-with $verb } | length
}

def test_a_prune_longer_than_one_hold_keeps_its_lock_and_a_lost_one_stops [] {
	print "test a prune whose protection of the live images outlasts the lock's hold renews it throughout, and one that lost the lock, whose renewal is refused or fails, stops before it deletes or collects anything..."
	let images = {|n| 0..<$n | each {|i| $"127.0.0.1:5000/app-($i):release@sha256:($i | into string | fill -a right -c '0' -w 64)" } | str join " " }
	let stale = ["keep-0123456789abcdef" "latest"]
	# A prune of 8 images whose every step is slow: the 8 reads of the cluster 100 s of the lock's age each (800 s), the two scans of the registry
	# and its `du` 200 s each (600 s), the images' 3 requests each 150 s (3600 s): 5000 s of work against a hold of 600 s, with no more than
	# 450 s of it between two renewals. A slow step takes 1.1 s of the engine's own clock, so a renewal period (1 s) has gone by after it.
	let w = (sandbox)
	do $images 8 | save -f ($w.state | path join inuse)
	"100 1.1" | save -f ($w.state | path join slow_read)
	"200 1.1" | save -f ($w.state | path join slow_exec)
	let long = (with-slow-registry $w 150 0.5 $stale {|port| prune-slow $w $port })
	assert equal $long.exit_code 0 $"($long.stdout)($long.stderr)"
	assert equal (requests-of $w PUT) 8 "every live image is protected"
	# one line per phase, with its counts and seconds, and no image's name
	for line in ["the prune read the cluster: 8 kinds, 8 live images, " "the prune protected the live images: 8 of 8 tagged, " "the prune swept the keep tags: 1 repositories, 1 deleted, " "the prune checked the registry before its collection: "] {
		assert (has $long.stdout $line) $long.stdout
	}
	assert (not (has $long.stdout "app-0")) "which names no image"
	assert equal (open --raw ($w.dir | path join deleted) | lines) ["/v2/r/manifests/keep-0123456789abcdef"] "the keep tag nothing names is deleted, once"
	assert ((calls $w) | any {|c| $c | str contains "garbage-collect" }) "and the collection runs"
	assert (((calls $w) | where {|c| $c | str starts-with "patch lease registry-gc-lock" } | length) >= 8) "the lock was renewed inside the protection of the images, not only around it"
	assert (not (($w.state | path join lease registry-gc-lock) | path exists)) "and the lock is released at the end"
	rm -rf $w.dir
	# the same prune whose renewal inside the protection is refused (another collector took the lock) or fails (the API is down): it stops after
	# the image in hand, with nothing deleted and nothing collected
	for refusal in [["lease_patch_conflict_from" "no longer holds the registry's collection lock"] ["lease_patch_fail_from" "was not renewed, so the collection stops"]] {
		let x = (sandbox)
		do $images 8 | save -f ($x.state | path join inuse)
		"2" | save -f ($x.state | path join $refusal.0)
		let r = (with-slow-registry $x 1 0.5 $stale {|port| prune-slow $x $port })
		assert ($r.exit_code != 0) $"a renewal that ($refusal.0) stops the prune"
		assert (has $r.stderr $refusal.1) $r.stderr
		assert ((requests-of $x PUT) <= 1) "at the first image's end, not the last"
		assert (not (($x.dir | path join deleted) | path exists)) "no keep tag is deleted"
		assert (not ((calls $x) | any {|c| $c | str starts-with "exec" })) "and nothing is collected"
		rm -rf $x.dir
	}
	# a lock that really ran out, though renewed on time before: the first image alone takes 2100 s of its age, and the next renewal refuses it
	let o = (sandbox)
	do $images 3 | save -f ($o.state | path join inuse)
	let lapsed = (with-slow-registry $o 700 0.5 $stale {|port| prune-slow $o $port })
	assert ($lapsed.exit_code != 0) "a lock that ran out stops the prune"
	assert (has $lapsed.stderr "its hold of 600 s ran out") $lapsed.stderr
	assert (has $lapsed.stderr "after the protection of a live image, which took") $"the error names the step that ran long: ($lapsed.stderr)"
	assert ((requests-of $o PUT) <= 1) "at the first image's end"
	assert (not (($o.dir | path join deleted) | path exists)) "no keep tag is deleted"
	assert (not ((calls $o) | any {|c| $c | str starts-with "exec" })) "and nothing is collected"
	rm -rf $o.dir
	# a read of the cluster that alone outlasts the hold, and a scan of the registry that does: each is named, and nothing is written or collected
	let g = (sandbox)
	do $images 3 | save -f ($g.state | path join inuse)
	"700 1.1" | save -f ($g.state | path join slow_read)
	let read = (with-slow-registry $g 1 0.5 $stale {|port| prune-slow $g $port })
	assert ($read.exit_code != 0) "a read that outlasts the hold stops the prune"
	assert (has $read.stderr "after the read of pods, which took") $read.stderr
	assert equal (requests-of $g PUT) 0 "before any keep tag is written"
	assert (not ((calls $g) | any {|c| $c | str starts-with "exec" })) "and nothing is collected"
	rm -rf $g.dir
	let e = (sandbox)
	do $images 1 | save -f ($e.state | path join inuse)
	"700 1.1" | save -f ($e.state | path join slow_exec)
	let scan = (with-slow-registry $e 1 0.5 ["latest"] {|port| prune-slow $e $port })
	assert ($scan.exit_code != 0) "a scan that outlasts the hold stops the collection"
	assert (has $scan.stderr "after the scan of the registry's repositories, which took") $scan.stderr
	assert (not ((calls $e) | any {|c| $c | str contains "garbage-collect" })) "before anything is collected"
	rm -rf $e.dir
	# a slow look for other releases: named, and named in what a release records, which keeps the first 250 characters of the message
	let k = (sandbox)
	do $images 1 | save -f ($k.state | path join inuse)
	"700 1.1" | save -f ($k.state | path join slow_leases)
	let look = (with-slow-registry $k 1 0.1 $stale {|port| prune-recorded $k $port })
	assert equal $look.exit_code 0 $look.stderr
	assert (has $look.stdout "after the look for other releases, which took") $"what a release records names the step: ($look.stdout)"
	assert equal (requests-of $k PUT) 0 "before any keep tag is written"
	rm -rf $k.dir
	# an owed restart and the `du` that follows it, each under the hold and together over it: the restart is renewed after, and a lock that
	# lapsed there is blamed on the restart
	let t = (sandbox)
	do $images 1 | save -f ($t.state | path join inuse)
	"2026-12-04T00:00:00Z" | save -f ($t.state | path join registry_pending)
	"300 1.1" | save -f ($t.state | path join slow_restart)
	"300 1.1" | save -f ($t.state | path join slow_exec)
	let owed = (with-slow-registry $t 1 0.1 ["latest"] {|port| prune-slow $t $port })
	assert equal $owed.exit_code 0 $"($owed.stdout)($owed.stderr)"
	assert equal (calls $t | where {|c| $c | str starts-with "rollout restart" } | length) 2 "the owed restart, then the one after the collection"
	rm -rf $t.dir
	let l = (sandbox)
	do $images 1 | save -f ($l.state | path join inuse)
	"2026-12-04T00:00:00Z" | save -f ($l.state | path join registry_pending)
	"700 1.1" | save -f ($l.state | path join slow_restart)
	let slow = (with-slow-registry $l 1 0.1 ["latest"] {|port| prune-slow $l $port })
	assert ($slow.exit_code != 0) "a restart that outlasts the hold stops the collection"
	assert (has $slow.stderr "after the restart owed, which took") $slow.stderr
	assert (not ((calls $l) | any {|c| $c | str contains "garbage-collect" })) "before anything is collected"
	rm -rf $l.dir
}

def test_the_lock_is_released_against_what_was_read_and_its_failure_is_told [] {
	print "test the collector's lock is deleted against the uid and version read, a refused delete is told, an empty registry has nothing to collect, and a prune reads the cluster only under the lock..."
	let w = (sandbox)
	let use = $"use ($engine_dir | path join registry.nu); let build = {registry: {host: '127.0.0.1:5000', namespace: 'pronto-registry', deployment: 'registry', collect: 'on'}};"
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

def test_the_registry_restarts_after_its_collection_when_it_caches_blobs [] {
	print "test the registry is restarted after garbage collection while it caches blob descriptors, and not when it does not or an upload is open..."
	let w = (sandbox)
	let body = $"use ($engine_dir | path join registry.nu); let build = {registry: {host: '127.0.0.1:5000', namespace: 'pronto-registry', deployment: 'registry', collect: 'on'}}; registry collect $build"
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

def test_a_release_that_cannot_renew_its_lease_while_it_waits_for_a_collection_deletes_it [] {
	print "test a lease whose renewal fails while it waits out a collection is tried three times and deleted before the error goes on, not left to block the collection..."
	let w = (sandbox)
	let build = "{registry: {host: '127.0.0.1:5000', namespace: 'pronto-registry', deployment: 'registry', collect: 'on'}}"
	let use = $"use ($engine_dir | path join registry.nu); let build = ($build);"
	# a collector's lock of a 7 s hold: still held at the first look, past its hold at the second, so the wait ends with a renewal
	seed-lease $w registry-gc-lock collector-other 0 --duration 7
	"" | save -f ($w.state | path join lease_patch_fail)
	let r = (in-world $w -c $"($use) registry lease-acquire $build aprende aprende")
	assert ($r.exit_code != 0) "the wait fails"
	assert (has $r.stderr "ServiceUnavailable") $r.stderr
	assert equal ((calls $w) | where {|c| $c | str starts-with "patch lease registry-lease-" } | length) 3 "three tries"
	assert equal (ls ($w.state | path join lease) | get name | path basename | where {|n| $n | str starts-with "registry-lease-" }) [] "its own lease is not left behind"
	rm -rf $w.dir
	# a delete that fails too is said beside the renewal's error, not in place of it
	let v = (sandbox)
	seed-lease $v registry-gc-lock collector-other 0 --duration 7
	"" | save -f ($v.state | path join lease_patch_fail)
	"" | save -f ($v.state | path join lease_delete_fail)
	let q = (in-world $v -c $"($use) registry lease-acquire $build aprende aprende")
	assert ($q.exit_code != 0) "the wait fails"
	assert (has $q.stderr "ServiceUnavailable") $"the renewal's error is kept: ($q.stderr)"
	assert (has $q.stderr "was not deleted either") $q.stderr
	assert (has $q.stderr "Forbidden") $q.stderr
	rm -rf $v.dir
}

def test_a_release_whose_read_of_the_collection_lock_fails_deletes_its_lease [] {
	print "test a lease whose read of the collection lock fails is deleted before the read's error goes on, so none is left behind..."
	let w = (sandbox)
	let build = "{registry: {host: '127.0.0.1:5000', namespace: 'pronto-registry', deployment: 'registry', collect: 'on'}}"
	"" | save -f ($w.state | path join read_fail_cluster)
	let r = (in-world $w -c $"use ($engine_dir | path join registry.nu); let build = ($build); registry lease-acquire $build aprende aprende")
	assert ($r.exit_code != 0) "the wait fails"
	assert (has $r.stderr "TLS handshake timeout") $r.stderr
	assert equal (ls ($w.state | path join lease) | get name | path basename | where {|n| $n | str starts-with "registry-lease-" }) [] "its own lease is not left behind"
	rm -rf $w.dir
}
