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
