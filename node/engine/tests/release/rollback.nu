source ../../release_test.nu
source ../helpers/flow.nu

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
