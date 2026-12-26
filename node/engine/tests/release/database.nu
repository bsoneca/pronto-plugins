source ../../release_test.nu
source ../helpers/flow.nu
source ../helpers/database.nu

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

# The bootstrap blocks a Cluster can be made by, and the database each names (restore.nu's bootstrap-of reads them all).
def with-bootstraps [w: record, source: any, target: any] {
	mkdir ($w.state | path join namespaces)
	mkdir ($w.state | path join bootstrap)
	"{}" | save -f ($w.state | path join namespaces aprende)
	if $source != null { $source | to json | save -f ($w.state | path join bootstrap aprende) }
	if $target != null { $target | to json | save -f ($w.state | path join bootstrap aprende-rc) }
}

# The database every psql and pg_dump of a copy opened, one entry each.
def opened [w: record]: nothing -> list<string> {
	db-calls $w | each {|c| $c.cmd | parse --regex '-d (?<db>\S+)' | get -o 0.db | default "" }
}

def test_a_copy_from_a_restored_or_base_backup_source_opens_its_database_and_a_preview_naming_none_takes_it [] {
	print "test a copy reads a source made by recovery, or by pg_basebackup, in the database that block names, and writes a preview that names none into the same one, never into app..."
	for block in [{recovery: {source: "origin", database: "bonk"}} {pg_basebackup: {source: "origin", database: "bonk"}}] {
		let w = (sandbox)
		# The target is an object without CloudNativePG's defaults: a real server fills in `database: app`, and the copy would then go to app.
		with-bootstraps $w $block {initdb: {owner: "bonk"}}
		let r = (in-world $w -c (script $w $"(inputs $w --preview rc) copy-schema aprende aprende aprende-rc"))
		assert equal $r.exit_code 0 $"($block | columns): ($r.stderr)"
		let dbs = (opened $w)
		assert ($dbs | is-not-empty) "psql ran"
		assert equal ($dbs | uniq) ["bonk"] $"($block | columns): ($dbs | uniq)"
		rm -rf $w.dir
	}
}

def test_a_preview_that_names_its_database_keeps_it_beside_a_source_that_names_another [] {
	print "test an initdb preview naming its own database is written in it while the source is read in its own..."
	let w = (sandbox)
	with-bootstraps $w {recovery: {source: "origin", database: "bonk"}} {initdb: {database: "preview"}}
	let r = (in-world $w -c (script $w $"(inputs $w --preview rc) copy-schema aprende aprende aprende-rc"))
	assert equal $r.exit_code 0 $r.stderr
	let writes = (db-calls $w | where {|c| $c.stdin | str starts-with "BEGIN;" })
	assert equal ($writes | length) 1
	assert ($writes.0.cmd | str contains "-d preview ") $writes.0.cmd
	assert (not ($writes.0.cmd | str contains "-d bonk ")) $writes.0.cmd
	assert (((opened $w) | where {|d| $d == "bonk" } | length) > 0) "the source is read in bonk"
	rm -rf $w.dir
}

def test_the_access_read_opens_the_database_a_restored_cluster_names [] {
	print "test the live access read of a restored Cluster opens the database its recovery block names, not app..."
	let w = (sandbox)
	with-bootstraps $w {recovery: {source: "origin", database: "bonk"}} null
	in-world $w -c (script $w "live-access aprende aprende") | ignore
	let dbs = (opened $w)
	assert ($dbs | is-not-empty) "psql ran"
	assert equal ($dbs | uniq) ["bonk"] $"($dbs | uniq)"
	rm -rf $w.dir
}

def test_a_preview_already_copied_gets_its_comment_read_in_the_restored_sources_database [] {
	print "test a preview already annotated as copied is given the live comment read from the database a restored source's recovery block names, not app..."
	let w = (sandbox)
	with-bootstraps $w {recovery: {source: "origin", database: "bonk"}} {initdb: {owner: "bonk"}}
	mkdir ($w.state | path join schema_from)
	"aprende" | save -f ($w.state | path join schema_from aprende-rc)
	let r = (in-world $w -c (script $w $"(inputs $w --preview rc) copy-schema aprende aprende aprende-rc"))
	assert equal $r.exit_code 0 $r.stderr
	assert (has $r.stdout "is already in") $r.stdout
	let dbs = (opened $w)
	assert ($dbs | is-not-empty) "psql ran"
	assert equal ($dbs | uniq) ["bonk"] $"($dbs | uniq)"
	rm -rf $w.dir
}
