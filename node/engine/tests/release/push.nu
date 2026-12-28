source ../../release_test.nu
source ../helpers/flow.nu

def test_the_buildx_nearest_the_front_of_the_path_wins [] {
	print "test the pinned buildx (the first folder on the PATH) is taken over a Homebrew one named docker-buildx..."
	let brew = "/opt/homebrew/bin/docker-buildx"
	let pinned = "/m/installs/aqua-docker-buildx/0.33.0/docker-cli-plugin-docker-buildx"
	assert equal (push nearest-on-path [$brew $pinned] ["/m/installs/aqua-docker-buildx/0.33.0" "/opt/homebrew/bin"]) $pinned
	assert equal (push nearest-on-path [$brew $pinned] ["/opt/homebrew/bin" "/m/installs/aqua-docker-buildx/0.33.0"]) $brew
	assert equal (push nearest-on-path [$brew] ["/usr/bin"]) $brew "off the PATH still answers"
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

def test_a_bake_that_never_ends_is_stopped_with_everything_it_started [] {
	print "test a bake that ignores TERM and never exits is stopped at its limit with the process it started, and the answer says the limit did it..."
	let dir = (mktemp -d | str trim | path expand)
	"#!/bin/sh\ntrap '' TERM\ncat > /dev/null\nsleep 300 &\necho $! > \"$T/child.pid\"\necho $$ > \"$T/self.pid\"\necho started\nwhile :; do sleep 1; done\n" | save -f ($dir | path join hang.sh)
	^chmod +x ($dir | path join hang.sh)
	let body = $"use ($engine_dir | path join push.nu); $env.GCP_T0 = \(date now\); print \(push run-bounded 5sec 'compose' ['($dir | path join hang.sh)'] | to json --raw\)"
	let r = (with-env {T: $dir} { ^$nu.current-exe --no-config-file -c $body | complete })
	assert equal $r.exit_code 0 $r.stderr
	let a = ($r.stdout | lines | last | from json)
	assert $a.timed_out "the limit is what stopped it"
	assert equal $a.exit_code 137
	assert equal $a.output "started"
	for f in [self child] {
		let pid = (open --raw ($dir | path join $"($f).pid") | str trim)
		assert ((^kill -0 $pid | complete).exit_code != 0) $"the bake's ($f) process ($pid) is gone"
	}
	rm -rf $dir
}

def test_a_bake_is_not_started_when_the_limit_cannot_be_set_up [] {
	print "test a bake whose flag file cannot be made (the runner's temp folder is missing) is never started, and the reason is said..."
	let dir = (mktemp -d | str trim | path expand)
	"#!/bin/sh\ntouch \"$T/ran\"\n" | save -f ($dir | path join run.sh)
	^chmod +x ($dir | path join run.sh)
	# The `mkdir` runs first because every real release runs one (with-builder) before run-bounded: after a mkdir, nu reports a missing temp folder
	# without its path, and the catch in run-bounded is what names it. The child prints the raw message: nu wraps a rendered error at 80 columns and could split the name.
	let body = $"use ($engine_dir | path join push.nu); $env.GCP_T0 = \(date now\); mkdir ($dir | path join made); try { print \(push run-bounded 30sec 'compose' ['($dir | path join run.sh)'] | to json --raw\) } catch {|e| print -e $e.msg; exit 1 }"
	let r = (with-env {T: $dir, RUNNER_TEMP: ($dir | path join does-not-exist)} { ^$nu.current-exe --no-config-file -c $body | complete })
	assert ($r.exit_code != 0) "the release does not go on"
	assert (not ($dir | path join ran | path exists)) "the command was never started"
	assert ($r.stderr | str contains "does-not-exist") $"the reason reaches stderr: ($r.stderr)"
	rm -rf $dir
}

def test_a_wrapper_whose_flag_file_is_not_writable_starts_nothing [] {
	print "test the wrapper itself answers `@@bounded 70 0` and starts nothing when its flag file exists but is not writable..."
	let dir = (mktemp -d | str trim | path expand)
	"#!/bin/sh\ntouch \"$T/ran\"\n" | save -f ($dir | path join run.sh)
	^chmod +x ($dir | path join run.sh)
	let flag = ($dir | path join flag)
	"" | save -f $flag
	^chmod 400 $flag
	let body = $"use ($engine_dir | path join push.nu) bounded_sh; ^bash -c $bounded_sh bounded 30 '($flag)' '($dir | path join run.sh)'"
	let r = (with-env {T: $dir} { ^$nu.current-exe --no-config-file -c $body | complete })
	assert ($r.stdout | str contains "@@bounded 70 0") $r.stdout
	assert (not ($dir | path join ran | path exists)) "the command was never started"
	rm -rf $dir
}

def test_a_signal_to_the_wrapper_stops_the_bake_and_the_timer_at_once [] {
	print "test a TERM to the wrapper of a bake with a long limit returns promptly: the bake, its child and the limit's timer are gone, and no pipe stays open..."
	let dir = (mktemp -d | str trim | path expand)
	"#!/bin/sh\nsleep 300 &\necho $! > \"$T/child.pid\"\necho $$ > \"$T/self.pid\"\nwait\n" | save -f ($dir | path join run.sh)
	^chmod +x ($dir | path join run.sh)
	let body = $"use ($engine_dir | path join push.nu) bounded_sh; $env.S = $bounded_sh; $env.H = '($dir | path join run.sh)'; $env.F = '($dir | path join flag)'; '' | save -f $env.F; let t0 = \(date now\); let r = \(^bash -c 'bash -c \"$S\" bounded 60 \"$F\" \"$H\" & w=$!; sleep 1; kill -TERM $w; wait $w; echo rc=$?' | complete\); print \({secs: \(\(\(date now\) - $t0\) / 1sec\), out: $r.stdout} | to json --raw\)"
	let r = (with-env {T: $dir} { ^$nu.current-exe --no-config-file -c $body | complete })
	assert equal $r.exit_code 0 $r.stderr
	let a = ($r.stdout | lines | last | from json)
	assert ($a.secs < 20) $"it returned after ($a.secs) s: a timer or the bake held the pipe"
	assert ($a.out | str contains "@@bounded 143 0") $a.out
	sleep 1sec
	for f in [self child] {
		let pid = (open --raw ($dir | path join $"($f).pid") | str trim)
		assert ((^kill -0 $pid | complete).exit_code != 0) $"the ($f) process ($pid) is gone"
	}
	rm -rf $dir
}

def test_a_bakes_lines_are_stamped_while_it_still_runs [] {
	print "test the first line of a command that is still running is printed (and stamped) before its last one, so a hang shows what came before it..."
	let body = $"use ($engine_dir | path join push.nu); $env.GCP_T0 = \(date now\); push run-bounded 60sec '' [sh -c 'echo first; sleep 3; echo second'] | ignore"
	let r = (^$nu.current-exe --no-config-file -c $body | complete)
	assert equal $r.exit_code 0 $r.stderr
	let secs = ($r.stderr | lines | where {|l| $l =~ '^\[\+00:\d\d\] \S' } | each {|l| $l | parse --regex '^\[\+00:(?<s>\d\d)\]' | get s.0 | into int })
	assert equal ($secs | length) 2 $r.stderr
	assert (($secs | last) - ($secs | first) >= 2) $"both lines carry the same second (($secs)): the output was held to the end"
}

def test_a_bounded_bake_gets_its_stdin_and_answers_its_own_exit_code_and_output [] {
	print "test a command run under the limit reads the compose on stdin, and answers its exit code and every line it wrote, the last one without a newline too..."
	let body = $"use ($engine_dir | path join push.nu); $env.GCP_T0 = \(date now\); print \(push run-bounded 30sec \"compose-in\\n\" [sh -c 'cat; echo out; echo err >&2; printf last; exit 3'] | to json --raw\)"
	let r = (^$nu.current-exe --no-config-file -c $body | complete)
	assert equal $r.exit_code 0 $r.stderr
	let a = ($r.stdout | lines | last | from json)
	assert (not $a.timed_out) "the command ended by itself"
	assert equal $a.exit_code 3
	assert equal $a.output "compose-in\nout\nerr\nlast"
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

# bake-batches over the fake docker and a fake tunnel, in a nu of its own (so the log lines it prints are caught): `plan` is one word per bake call
# (see the fake docker's bake_plan). Answers {w, r: the record bake-batches answered, or {err: the error's message}, stderr, elapsed}.
def lost-world [plan: list<string>, batches: list<list<string>>, limit: duration = 60sec, pause: duration = 1sec, --vars: record = {}]: nothing -> record {
	let w = (sandbox)
	$plan | str join "\n" | save -f ($w.dir | path join bake_plan)
	let work = ($w.dir | path join work)
	mkdir ($work | path join app)
	"services: {}\n" | save -f ($work | path join release.compose.yaml)
	let body = $"use ($engine_dir | path join push.nu); use ($engine_dir | path join tunnel.nu); $env.GCP_T0 = \(date now\)
let r = try {
	tunnel with-tunnel {ssh: 'deploy@node.example', remotePort: 6443} {buildkit: {port: 1234}, registry: {port: 5000}} {|fwd|
		let argv = {|part batch| [docker buildx bake -f - --push --metadata-file $part ...$batch] }
		push bake-batches '($work)' '($work | path join app)' $fwd ($batches | to nuon) $argv ($limit) ($pause)
	}
} catch {|e| {err: $e.msg} }
print \($r | to json --raw\)"
	let t0 = (date now)
	let run = (with-env ({PATH: ([($w.dir | path join bin)] | append $env.PATH)} | merge $vars) { ^$nu.current-exe --no-config-file -c $body | complete })
	assert equal $run.exit_code 0 $run.stderr
	{w: $w, r: ($run.stdout | lines | last | from json), stderr: $run.stderr, elapsed: ((date now) - $t0)}
}

def digest-of [target: string, call: int]: nothing -> string { $"sha256:(($target + ($call | into string)) | hash sha256)" }

def test_a_batch_whose_jobs_were_lost_is_baked_again_after_a_pause [] {
	print "test a bake that ends on buildx's lost-job line while the tunnel answers is baked again after a pause, the log says which batch and why, and the merged metadata holds the digests of the try that built it..."
	let o = (lost-world [lost ok] [[a b c]] 60sec 3sec)
	assert ($o.r.err? == null) ($o.r | to json)
	assert equal (bakes $o.w) 2 "baked twice"
	assert equal ($o.r.merged | columns | sort) [a b c]
	for t in [a b c] { assert equal ($o.r.merged | get $t | get "containerimage.digest") (digest-of $t 2) $"($t) is the second try's" }
	assert (has $o.stderr "batch 1 of 1 (a, b, c) lost its build jobs on the buildkitd (no such job; the ssh tunnel is still up): baking it again in 3sec, try 2 of 3") $o.stderr
	assert ($o.elapsed >= 3sec) $"it took ($o.elapsed): the pause was not made"
	assert (not (has $o.stderr "ssh tunnel answers")) "the log claims more than the check knows"
	rm -rf $o.w.dir
}

def test_a_batch_whose_jobs_are_lost_on_every_try_fails_saying_how_many_were_made [] {
	print "test a batch lost on all of its tries fails saying so and how many tries were made..."
	let o = (lost-world [lost lost lost lost] [[a b]])
	assert equal (bakes $o.w) 3 "three tries, no more"
	assert (has $o.r.err "lost its build jobs (no such job) on every one of its 3 tries of batch 1 of 1 (a, b), though the ssh tunnel is still up") $o.r.err
	rm -rf $o.w.dir
}

def test_a_build_error_whose_step_prints_no_such_job_is_not_tried_again [] {
	print "test a failure whose own last line is another error fails at once with today's message, though a step printed the lost-job words..."
	let o = (lost-world [step ok] [[a b]])
	assert equal (bakes $o.w) 1
	assert (has $o.r.err "docker buildx bake on the node's buildkitd failed:") $o.r.err
	assert (has $o.r.err "the failed step, #9") $o.r.err
	assert (not (has $o.stderr "baking it again")) $o.stderr
	rm -rf $o.w.dir
}

def test_a_lost_job_over_a_dead_tunnel_is_not_tried_again [] {
	print "test the lost-job line after the ssh tunnel died fails at once, naming the tunnel, with no second bake..."
	let o = (lost-world [dead ok] [[a b]])
	assert equal (bakes $o.w) 1
	assert (has $o.r.err "the ssh tunnel to deploy@node.example died while it was in use") $o.r.err
	assert (has $o.r.err "docker buildx bake on the node's buildkitd failed:") $o.r.err
	assert (not (has $o.stderr "baking it again")) $o.stderr
	rm -rf $o.w.dir
}

def test_one_limit_covers_every_try_of_a_batch [] {
	print "test a second try that hangs is stopped at the first try's deadline, not a whole limit after the pause..."
	let o = (lost-world [lost hang ok] [[a]] 15sec 8sec)
	assert equal (bakes $o.w) 2 "no third try after the limit"
	assert (has $o.r.err "did not finish in 15sec and was stopped") $o.r.err
	assert ($o.elapsed >= 8sec) $"it took ($o.elapsed): the pause was not made"
	assert ($o.elapsed < 20sec) $"it took ($o.elapsed): the second try had a limit of its own"
	# the limit ended a batch that had lost its jobs once: the message says so, with that try's lines
	assert (has $o.r.err "The batch had already lost its build jobs (no such job) on try 1") $o.r.err
	assert (has $o.r.err "ERROR: failed to receive status: rpc error: code = NotFound desc = no such job") $o.r.err
	rm -rf $o.w.dir
}

def test_only_the_lost_batch_among_several_is_baked_again [] {
	print "test a lost batch in the middle of three is baked again alone: the batches built before it and after it are baked once, and the metadata is all of them..."
	let o = (lost-world [ok lost ok ok] [[a b] [c d] [e]])
	assert ($o.r.err? == null) ($o.r | to json)
	assert equal (bakes $o.w) 4
	let log = (docker-calls $o.w | where {|l| $l | str starts-with "buildx bake" })
	assert equal ($log | where {|l| $l | str ends-with " a b" } | length) 1
	assert equal ($log | where {|l| $l | str ends-with " c d" } | length) 2
	assert equal ($o.r.merged | columns | sort) [a b c d e]
	for p in [[a 1] [b 1] [c 3] [d 3] [e 4]] { assert equal ($o.r.merged | get $p.0 | get "containerimage.digest") (digest-of $p.0 $p.1) $"($p.0)'s digest" }
	assert (has $o.stderr "batch 2 of 3 (c, d) lost its build jobs") $o.stderr
	rm -rf $o.w.dir
}

def test_a_batch_of_one_target_whose_jobs_were_lost_is_baked_again [] {
	print "test buildx's lost-job line of a bake of one target, which does not name the target, is retried too..."
	let o = (lost-world [lost ok] [[a]])
	assert ($o.r.err? == null) ($o.r | to json)
	assert equal (bakes $o.w) 2
	assert equal ($o.r.merged | get a | get "containerimage.digest") (digest-of a 2)
	rm -rf $o.w.dir
}

def test_a_last_line_that_is_another_error_holding_the_words_is_not_tried_again [] {
	print "test a bake whose last line is another error that holds \"no such job\" fails at once..."
	let o = (lost-world [other ok] [[a b]])
	assert equal (bakes $o.w) 1
	assert (has $o.r.err "docker buildx bake on the node's buildkitd failed:") $o.r.err
	assert (not (has $o.stderr "baking it again")) $o.stderr
	rm -rf $o.w.dir
}

def test_each_batch_has_its_own_count_of_tries [] {
	print "test a second batch that loses its jobs once is baked again though the first batch used up two lost tries..."
	let o = (lost-world [lost lost ok lost ok] [[a b] [c d]])
	assert ($o.r.err? == null) ($o.r | to json)
	assert equal (bakes $o.w) 5
	rm -rf $o.w.dir
}

# with-builder (or with-remote-builder) in a nu of its own over the sandbox's fake docker, which keeps a builder in the BUILDX_CONFIG it was made in (as buildx does) and
# records that folder, what it held and the node ID in it. `home` is the engine's folder (PRONTO_NODE_BUILD_HOME); `extra` the environment on top of the sandbox's;
# `unset` the variables taken out of it. Inside the body `seen` answers the node ID of the config it runs with. Answers {id: what the fake docker saw in the config
# (null: no ID), config, files, out: the child's stdout, stderr, exit_code}.
def builder-run [w: record, home: string, call: string, extra: record = {}, unset: list<string> = [], barrier: any = null]: nothing -> record {
	# parallel runs share these record files and nothing reads them: workers deleting the same path at once fail
	if $barrier == null { for f in [buildx_config buildx_config_files buildx_node_id] { rm -f ($w.dir | path join $f) } }
	let work = (mktemp -d | str trim | path expand)
	# `barrier` ({dir, n, i}): the child can `mark <name>` and `wait-for <name>`: it leaves a marker and waits (60 s at most, then fails saying so) until `n` children have left theirs. The wait spins, with no sleep: a polling pause would spread the children out by its own length, and the race this test is about is a few milliseconds wide.
	# With them, several children take what is stored at one instant whatever the machine's speed, with no clock and no sleep in the test.
	let helpers = "def mark [name: string] { ^touch ($env.BARRIER_DIR | path join $\"($name)-($env.BARRIER_I)\") }; def wait-for [name: string] { let t = ((date now) + 60sec); loop { if (glob ($env.BARRIER_DIR | path join $\"($name)-*\") | length) >= ($env.BARRIER_N | into int) { break }; if (date now) > $t { error make {msg: $\"barrier ($name): not all of the ($env.BARRIER_N) releases arrived within 60 s\"} }} }; "
	let wait = if $barrier == null { "" } else { "mark ready; wait-for ready; " }
	let extra = if $barrier == null { $extra } else { $extra | merge {BARRIER_DIR: $barrier.dir, BARRIER_N: ($barrier.n | into string), BARRIER_I: ($barrier.i | into string)} }
	let script = ("use " + ($engine_dir | path join push.nu) + "; " + $helpers + $wait + "def seen [] { try { open --raw ($env.BUILDX_CONFIG | path join .buildNodeID) | str trim } catch { '' } }; " + ($call | str replace -a '$work' $work))
	let path = ([($w.dir | path join bin)] | append $env.PATH)
	let unsets = ($unset | each {|n| ["-u" $n] } | flatten)
	let r = (with-env ({PATH: $path, PRONTO_NODE_BUILD_HOME: $home} | merge $extra) { ^env ...$unsets $nu.current-exe --no-config-file -c $script | complete })
	let seen = {|f| let p = ($w.dir | path join $f); if ($p | path exists) { open --raw $p | str trim } else { null } }
	let out = {id: (do $seen buildx_node_id), config: (do $seen buildx_config), files: (do $seen buildx_config_files), out: $r.stdout, stderr: $r.stderr, exit_code: $r.exit_code}
	rm -rf $work
	$out
}

# `body` run inside with-builder for the app (and preview), lent that key's ID
def node-call [app: string, preview: string = "", body: string = "print (seen)"]: nothing -> string {
	"push with-builder '$work' {buildkit: '/tmp/none.sock'} {|b| " + $body + " } --upload-key (push upload-key {name: '" + $app + "', preview: '" + $preview + "'})"
}

def ids-of [r: record]: nothing -> list<string> {
	$r.out | lines | where {|l| $l =~ '^[0-9a-f]{16}$' }
}

def stored-ids [home: string]: nothing -> list<string> {
	let dir = ($home | path join upload-ids)
	if not ($dir | path exists) { return [] }
	ls $dir | where type == file | get name | each {|f| open --raw $f | str trim }
}

def test_an_app_keeps_one_upload_id_that_no_other_app_or_preview_shares [] {
	print "test a release of an app is given the same buildx node ID each time, apart from every other app's and every preview's, and nothing else of the config..."
	let w = (sandbox)
	let home = ($w.dir | path join id-home)
	let ambient = ($w.dir | path join ambient)
	mkdir $ambient
	"aaaaaaaaaaaaaaaa" | save -f ($ambient | path join .buildNodeID)
	let run = {|app preview| builder-run $w $home (node-call $app $preview) {BUILDX_CONFIG: $ambient} }
	let a1 = (do $run mines "")
	let a2 = (do $run mines "")
	let b = (do $run chess "")
	let p1 = (do $run mines rc1)
	let p2 = (do $run mines rc2)
	for r in [$a1 $a2 $b $p1 $p2] { assert equal $r.exit_code 0 $r.stderr }
	assert ($a1.id =~ '^[0-9a-f]{16}$') $"a node ID: ($a1.id)"
	assert equal $a2.id $a1.id "the same app, the next release"
	assert equal (ids-of $a1) [$a1.id] "the body sees the ID the builder was made with"
	assert ($b.id != $a1.id) "another app"
	assert ($p1.id != $a1.id) "a preview is not its app's production"
	assert ($p2.id != $p1.id) "a preview is not another preview"
	assert ($a1.id != "aaaaaaaaaaaaaaaa") "the environment's BUILDX_CONFIG is not read"
	assert ($a1.config != $ambient) "buildx's config folder is the release's own, whatever BUILDX_CONFIG says"
	assert ($a1.config != $a2.config) "a folder for each release"
	assert equal $a1.files ".buildNodeID" "the ID is all the folder holds"
	assert equal (open --raw ($ambient | path join .buildNodeID)) "aaaaaaaaaaaaaaaa"
	assert equal (stored-ids $home | length) 4 "one stored ID for each of the four keys"
	rm -rf $w.dir
}

def test_an_upload_id_is_lent_to_one_release_and_put_back_only_when_its_build_ended_well [] {
	print "test a release that ends in an error does not put its ID back (the next one starts from a new ID), and a release that starts while another holds the ID is lent a new one..."
	let w = (sandbox)
	let home = ($w.dir | path join id-home)
	let key = "(push upload-key {name: 'mines', preview: ''})"
	let first = (builder-run $w $home (node-call mines))
	assert equal (stored-ids $home) [$first.id] "put back after a good build"
	let bad = (builder-run $w $home (node-call mines "" "print (seen); error make {msg: 'the build failed'}"))
	assert ($bad.exit_code != 0) "the body's error is the release's"
	assert equal (ids-of $bad) [$first.id] "it was lent the stored ID"
	assert equal (stored-ids $home) [] "and, its build not having ended well, did not put it back"
	let next = (builder-run $w $home (node-call mines))
	assert ($next.id != $first.id) "the next release starts from a new ID, not the one a cut-short upload used"
	assert equal (stored-ids $home) [$next.id]
	# another release starting in the middle of this one
	let both = (builder-run $w $home (node-call mines "" $"print \(seen\); print \(push take-upload-id ($key)\)"))
	assert equal $both.exit_code 0 $both.stderr
	let seen = (ids-of $both)
	assert equal ($seen | length) 2 $both.out
	assert equal ($seen | first) $next.id "the first release was lent the stored ID"
	assert (($seen | last) != ($seen | first)) "one that starts while the ID is out is lent another"
	assert equal (stored-ids $home) [$next.id] "the one that ended well put its own back"
	rm -rf $w.dir
}

def test_a_damaged_unwritable_or_missing_upload_id_means_a_full_upload_and_never_a_failed_release [] {
	print "test a damaged ID is made again, and one that cannot be read, made or kept leaves the config with no ID (buildx makes its own) while the release goes on..."
	let w = (sandbox)
	let home = ($w.dir | path join id-home)
	let first = (builder-run $w $home (node-call mines))
	let file = (ls ($home | path join upload-ids) | get name | first)
	for damage in ["" "not an id" "0123456789abcdef0123" (char nl)] {
		$damage | save -f $file
		let r = (builder-run $w $home (node-call mines))
		assert ($r.id =~ '^[0-9a-f]{16}$') $"a damaged ID \(($damage | to json --raw)\) is replaced: ($r.id)"
		assert equal (open --raw $file | str trim) $r.id "and kept"
	}
	let again = (builder-run $w $home (node-call mines))
	assert equal $again.id (open --raw $file | str trim)
	# the engine's folder is a file: nothing can be kept in it
	let blocked = ($w.dir | path join blocked)
	"x" | save -f $blocked
	let r = (builder-run $w $blocked (node-call mines))
	assert equal $r.exit_code 0 $r.stderr
	assert equal $r.id null "no ID is given"
	assert equal $r.files "" "and nothing is in the config folder"
	assert (has $r.stderr "sends its build context in full") $r.stderr
	# the ID's place is a folder
	let dir_home = ($w.dir | path join dir-home)
	let place = (do { builder-run $w $dir_home (node-call mines) | ignore; ls ($dir_home | path join upload-ids) | get name | first })
	rm -f $place
	mkdir ($place | path join inside)
	let r2 = (builder-run $w $dir_home (node-call mines))
	assert equal $r2.exit_code 0 $r2.stderr
	assert ($r2.id =~ '^[0-9a-f]{16}$') "a folder where the ID should be is taken away and a new ID is made"
	# nothing can be kept at the end: the folder is a file by then
	let keep_home = ($w.dir | path join keep-home)
	let r3 = (builder-run $w $keep_home (node-call mines "" $"rm -rf '($keep_home | path join upload-ids)'; 'x' | save -f '($keep_home | path join upload-ids)'"))
	assert equal $r3.exit_code 0 $r3.stderr
	assert (has $r3.stderr "could not be kept") $r3.stderr
	rm -rf $w.dir
}

def test_a_release_with_no_home_folder_to_read_still_releases_and_names_no_path [] {
	print "test a release with no HOME, XDG_CACHE_HOME or PRONTO_NODE_BUILD_HOME goes on with no ID, and its message holds no path..."
	let w = (sandbox)
	let r = (builder-run $w "" (node-call mines) {} [HOME XDG_CACHE_HOME PRONTO_NODE_BUILD_HOME])
	assert equal $r.exit_code 0 $r.stderr
	assert equal $r.id null "no ID is given"
	assert (has $r.stderr "sends its build context in full") $r.stderr
	assert (not (has $r.stderr "pronto-node-build")) "the engine's folder is not named"
	rm -rf $w.dir
}

def test_releases_that_start_together_are_each_lent_an_id_of_their_own [] {
	print "test several releases of one app that take the stored ID at the same instant are lent IDs that all differ (a copy then a delete would lend it twice), and the ID that stays is one of theirs..."
	let w = (sandbox)
	let home = ($w.dir | path join id-home)
	let key = "(push upload-key {name: 'mines', preview: ''})"
	# The race is a few milliseconds wide, so one round can miss a version that copies the ID and then deletes it. Ten rounds of sixteen children, each of which takes the ID
	# the moment all sixteen are ready (a barrier that spins: no clock, no sleep, no setup between the barrier and the take), after the round's own stored ID was put there.
	for round in 1..10 {
		let stored = $"000000000000000($round - 1 | into string | str substring 0..<1)"
		let put = (builder-run $w $home $"print \(push keep-upload-id ($key) '($stored)'\)")
		assert equal $put.exit_code 0 $put.stderr
		let bar = ($w.dir | path join $"take-($round)")
		mkdir $bar
		let ran = (1..16 | par-each --threads 16 {|i| builder-run $w $home $"print \(push take-upload-id ($key)\)" {} [] {dir: $bar, n: 16, i: $i} })
		for r in $ran { assert equal $r.exit_code 0 $r.stderr }
		let used = ($ran | each {|r| ids-of $r | first })
		assert equal ($used | uniq | length) 16 $"round ($round): no two releases were lent one ID: ($used | to json --raw)"
		assert equal ($used | where {|i| $i == $stored } | length) 1 $"round ($round): one of them was lent the stored one"
		assert equal (stored-ids $home) [] $"round ($round): the ID is out of the folder while it is lent"
	}
	# and through with-builder: each holds its ID until all eight hold theirs, then puts it back; one ID stays, which the next release is lent
	let first = (builder-run $w $home (node-call mines))
	let bar = ($w.dir | path join barrier)
	mkdir $bar
	let ran = (1..8 | par-each --threads 8 {|i| builder-run $w $home (node-call mines "" "print (seen); mark held; wait-for held") {} [] {dir: $bar, n: 8, i: $i} })
	for r in $ran { assert equal $r.exit_code 0 $r.stderr }
	let used = ($ran | each {|r| ids-of $r | first })
	assert equal ($used | uniq | length) 8 $"no two releases used one ID: ($used | to json --raw)"
	assert equal ($used | where {|i| $i == $first.id } | length) 1 "and one of them was lent the stored one"
	let kept = (stored-ids $home)
	assert equal ($kept | length) 1
	assert ($kept.0 in $used) "what stayed is one of theirs"
	let later = (builder-run $w $home (node-call mines))
	assert equal $later.id $kept.0 "and the next release is lent it"
	rm -rf $w.dir
}

def test_what_a_build_returns_decides_whether_its_upload_id_is_put_back [] {
	print "test a body that returns a record with an exit code that is not 0 leaves the ID out and is returned as it is, one with no exit code or a list keeps it, and the ID a retried batch ended with is the one kept..."
	let w = (sandbox)
	let home = ($w.dir | path join id-home)
	let first = (builder-run $w $home (node-call mines))
	let failed = (builder-run $w $home (node-call mines "" "print (seen); {exit_code: 1, stdout: 'x', stderr: 'y'}"))
	assert equal $failed.exit_code 0 "a record that is returned is not raised"
	assert equal (stored-ids $home) [] "a result with exit code 1: the ID is not put back"
	for ok in ["{exit_code: 0, stdout: 'x'}" "{stdout: 'x'}" "[1 2 3]" "null"] {
		let r = (builder-run $w $home (node-call mines "" $"print \(seen\); ($ok)"))
		assert equal $r.exit_code 0 $r.stderr
		assert equal (stored-ids $home) [(ids-of $r | first)] $"the result ($ok): the ID is put back"
		rm -rf ($home | path join upload-ids)
	}
	# the ID a body leaves in the config (a retried batch changes it) is the one that is kept, not the one that was lent
	let lent = (builder-run $w $home (node-call mines "" "print (seen); '0123456789abcdef' | save -f ($env.BUILDX_CONFIG | path join .buildNodeID)"))
	assert equal $lent.exit_code 0 $lent.stderr
	assert equal (stored-ids $home) ["0123456789abcdef"] "the changed ID is stored"
	rm -rf $w.dir
}

def test_a_tenants_builder_keeps_no_upload_id_and_reads_no_buildx_config_from_the_environment [] {
	print "test a tenant's builder is made in a config folder of its own with no node ID, whatever BUILDX_CONFIG says..."
	let w = (sandbox)
	let ambient = ($w.dir | path join ambient)
	mkdir $ambient
	"aaaaaaaaaaaaaaaa" | save -f ($ambient | path join .buildNodeID)
	let call = "push with-remote-builder '$work' 'tcp://10.0.0.1:1234' {|b| 1 }"
	let r1 = (builder-run $w ($w.dir | path join id-home) $call {BUILDX_CONFIG: $ambient})
	let r2 = (builder-run $w ($w.dir | path join id-home) $call {BUILDX_CONFIG: $ambient})
	assert equal $r1.id null "buildx is left to make a new ID"
	assert equal $r1.files "" "in a folder that holds nothing"
	assert ($r1.config != $ambient) "never the environment's"
	assert ($r1.config != $r2.config) "never the one a tenant before it had"
	assert (not ($w.dir | path join id-home | path exists)) "nothing is kept for a tenant"
	rm -rf $w.dir
}

def test_a_batch_baked_again_after_lost_jobs_gets_another_upload_id [] {
	print "test a batch whose build jobs were lost is baked again with another node ID, and one that was not is baked with the release's own..."
	let cfg = (mktemp -d | str trim | path expand)
	"0123456789abcdef" | save -f ($cfg | path join .buildNodeID)
	let plain = (lost-world [ok] [[a b]] --vars {BUILDX_CONFIG: $cfg})
	assert ($plain.r.err? == null) ($plain.r | to json)
	assert equal (open --raw ($cfg | path join .buildNodeID)) "0123456789abcdef" "a batch that needs no second try keeps the ID"
	rm -rf $plain.w.dir
	let o = (lost-world [lost ok] [[a b]] --vars {BUILDX_CONFIG: $cfg})
	assert ($o.r.err? == null) ($o.r | to json)
	let now = (open --raw ($cfg | path join .buildNodeID))
	assert ($now =~ '^[0-9a-f]{16}$') $now
	assert ($now != "0123456789abcdef") "the second try does not start from the ID the first one used"
	rm -rf $o.w.dir $cfg
}

# `stage-context` of the app `dir` (a git repository) into `dest`, in a nu of its own. Answers {count, timed} (what it answered), and the child's stderr as `err`.
def stage-run [dir: string, dest: string, --tenant]: nothing -> record {
	let work = (mktemp -d | str trim | path expand)
	let r = (^$nu.current-exe --no-config-file -c ("use " + ($engine_dir | path join push.nu) + $"; print \(push stage-context '($dir)' '($work)' '($dest)' [] (if $tenant { '--tenant' } else { '' }) | to json --raw\)") | complete)
	rm -rf $work
	assert equal $r.exit_code 0 $r.stderr
	($r.stdout | lines | last | from json) | insert err $r.stderr
}

def mtimes [dir: string]: nothing -> record {
	let fmt = if $nu.os-info.name == "macos" { ["-f" "%m"] } else { ["-c" "%Y"] }
	glob ($dir | path join "**" "*") --no-dir | each {|p| [($p | path relative-to $dir) (^stat ...$fmt $p | str trim | into int)] } | into record
}

def test_staged_files_get_a_time_made_from_their_content [] {
	print "test a staged file's time is a function of its content (not of the checkout's), a changed file of the same size gets another, a link gets its own, and a nested repository's files get one too..."
	let root = (mktemp -d | str trim | path expand)
	let app = ($root | path join src)
	mkdir ($app | path join sub) ($app | path join nested)
	^git -C $app init -q .
	^git -C ($app | path join nested) init -q .
	"one\n" | save -f ($app | path join a.txt)
	"same\n" | save -f ($app | path join "sub" "same [1].txt")
	"same\n" | save -f ($app | path join "copy.txt")
	"inner\n" | save -f ($app | path join "nested" "inner.txt")
	^ln -s a.txt ($app | path join link)
	let first = ($root | path join one)
	let s1 = (stage-run $app $first)
	assert $s1.timed $s1.err
	# a new checkout: every file's own time is another one; a changed file of the same size, with its time put back; the link's own time changed
	^touch -t 200101010101 ($app | path join a.txt) ($app | path join "sub" "same [1].txt") ($app | path join copy.txt) ($app | path join nested inner.txt)
	^touch -h -t 200202020202 ($app | path join link)
	"two\n" | save -f ($app | path join a.txt)
	^touch -t 200101010101 ($app | path join a.txt)
	let second = ($root | path join two)
	let s2 = (stage-run $app $second)
	assert $s2.timed $s2.err
	let t1 = (mtimes $first)
	let t2 = (mtimes $second)
	assert equal ($t1 | get "sub/same [1].txt") ($t2 | get "sub/same [1].txt") "unchanged content, the same time"
	assert equal ($t1 | get "copy.txt") ($t1 | get "sub/same [1].txt") "the same content in two files, the same time"
	assert (($t1 | get "a.txt") != ($t2 | get "a.txt")) "changed content of the same size (and the same source time) has another time"
	assert equal ($t1 | get link) ($t2 | get link) "a link's time follows its target's text, not its own time at the source"
	assert (($t1 | get link) != ($t1 | get "a.txt")) "a link has a time of its own, not its target's"
	assert equal ($t1 | get "nested/inner.txt") ($t2 | get "nested/inner.txt") "a file in a nested repository is timed too"
	assert (($t1 | values | all {|t| $t >= 978307200 and $t < 1735689600 })) $"inside the window, which ends in the past: ($t1 | to json --raw)"
	assert (($t1 | get "nested/inner.txt") != 978307200 and ($t1 | get "nested/inner.txt") > 978307200) "and it is not the file's own time"
	assert equal (open --raw ($second | path join a.txt)) "two\n" "the content is the app's"
	# the content-time function itself: the first 32 bits of the blob id, folded into the window
	let ct = (^$nu.current-exe --no-config-file -c $"use ($engine_dir | path join push.nu); print \(push content-time 45b983be36b73c0788dc9cbcb76cbb80fc7bb057\)" | complete)
	assert equal ($ct.stdout | str trim) "1390710590"
	rm -rf $root
}

def test_a_tenants_staged_files_keep_their_own_times_and_a_failure_to_set_times_is_told_and_does_not_fail_the_release [] {
	print "test a tenant's staged files keep their own times, and a staging whose times cannot be set says so, tells the build to use no stored ID, and goes on with the files' own..."
	let root = (mktemp -d | str trim | path expand)
	let app = ($root | path join src)
	mkdir $app
	^git -C $app init -q .
	"x\n" | save -f ($app | path join a.txt)
	^touch -t 200201010101 ($app | path join a.txt)
	let own = (mtimes $app | get "a.txt")
	let t = (stage-run $app ($root | path join tenant) --tenant)
	assert (not $t.timed) "a tenant's build is not timed"
	assert equal (mtimes ($root | path join tenant) | get "a.txt") $own "a tenant's file keeps its time"
	# a file name with a line break, or one that starts with a quote, cannot go to git hash-object one name a line: no time is set, the release goes on
	for name in ["b\nc.txt" "\"q.txt"] {
		"y\n" | save -f ($app | path join $name)
		let dest = ($root | path join $"odd-($name | hash md5)")
		let r = (stage-run $app $dest)
		assert (not $r.timed) $"timed: ($name | to json --raw)"
		assert (has $r.err "keep their own times") $r.err
		assert (has $r.err "no stored upload identity") $r.err
		assert (has $r.err "a local build keeps its builder's own ID") $r.err
		assert equal $r.count 2 "both files are staged"
		assert equal (mtimes $dest | get "a.txt") $own "the files keep theirs"
		rm -f ($app | path join $name)
	}
	rm -rf $root
}
