source ../../release_test.nu
use ../../tunnel.nu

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

# Whether `file` goes away within a few seconds: a kill does not wait for the process to remove it.
def gone [file: string]: nothing -> bool {
	let deadline = ((date now) + 5sec)
	mut gone = false
	while not $gone and (date now) < $deadline {
		if ($file | path exists) { sleep 50ms } else { $gone = true }
	}
	$gone
}

def test_the_background_commands_take_their_values_as_arguments [] {
	print "test the ssh tunnel, the door check's forward and the registry's forward hold a temp folder with a space and a quote as one argument each, start the process, and stop it by its pid (PRONTO-2304)..."
	let w = (sandbox)
	let odd = ($w.dir | path join "odd dir'q")
	mkdir $odd
	let lines = {|f| open --raw ($w.state | path join $f) | lines }
	let run = {|body| with-env {TMPDIR: $odd, RUNNER_TEMP: ""} { in-world $w -c (script $w $"use ($engine_dir | path join tunnel.nu); use ($engine_dir | path join tenant.nu); ($body)") } }
	# ssh: the socket's path is one forward, the host is the last argument, and the tunnel is closed when the body is done
	let tun = (do $run "tunnel with-tunnel {ssh: 'deploy@node.example', remotePort: 6443} {buildkit: {port: 1234}, registry: {port: 5000}} {|fwd| print $fwd.pid }")
	assert equal $tun.exit_code 0 $"($tun.stdout)\n($tun.stderr)"
	let ssh = (open --raw ($w.dir | path join ssh.argv) | lines)
	assert ($ssh | any {|l| ($l | str contains "odd dir'q/sock.") and ($l | str ends-with "/bk.sock:127.0.0.1:1234") }) $"the socket forward is one argument: ($ssh)"
	assert equal ($ssh | last) "deploy@node.example"
	assert equal ($ssh | where {|l| $l == "-L" } | length) 3 "one -L before each forward"
	assert (not (alive ($tun.stdout | str trim | into int))) "the tunnel is stopped by its pid"
	rm -f ($w.dir | path join ssh_started) # the fake nc answers while it exists: the forwards below answer only once kubectl is up
	# the door check's forward: a Service, a local port and the Service's port, each its own argument; the forward is stopped and its log removed
	let door = (do $run (inputs $w | append " check-door $node aprende-gateway" | str join))
	assert equal $door.exit_code 0 $"($door.stdout)\n($door.stderr)"
	let fwd = (do $lines portforward.argv)
	assert equal ($fwd | first 4) ["port-forward" "-n" "envoy-gateway-system" "service/envoy-aprende-gateway"]
	assert ($fwd | last | str replace -r '^[0-9]+:' '' | $in == "80") $fwd
	assert (gone ($w.state | path join portforward.pid)) "the door check's forward is stopped"
	# the registry's forward
	"" | save -f ($w.dir | path join push.kubeconfig)
	let reg = (do $run $"tenant with-registry-forward '($w.dir | path join push.kubeconfig)' {|port| print $port }")
	assert equal $reg.exit_code 0 $"($reg.stdout)\n($reg.stderr)"
	let rfwd = (do $lines portforward.argv)
	assert equal ($rfwd | length) 5
	assert equal ($rfwd | first 2 | append $rfwd.3) ["port-forward" "-n" "pod/registry-x"]
	assert ($rfwd | last | str starts-with ($reg.stdout | str trim)) $"the local port is the one the body got: ($rfwd)"
	assert (gone ($w.state | path join portforward.pid)) "the registry's forward is stopped"
	assert equal (ls $odd | where name =~ "forward" | length) 0 "no forward log is left"
	rm -rf $w.dir
}
