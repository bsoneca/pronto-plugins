# tunnel.nu: the way to the node's API. The node's k3s answers on its own 127.0.0.1; the Mac reaches
# it through an ssh tunnel of the release's own: a free local port, to the node's 127.0.0.1:<api.remotePort>,
# and two more forwards on the same ssh process, to the node's operator buildkitd and its registry (the build's,
# `build` in schema/node.cue; no buildkitd with `build.builder: "local"`, which builds on the Mac), never to local port 5000, which macOS's AirPlay receiver holds. Any process on the Mac
# can connect to a local TCP port while a release runs, so what each forward lets it do decides its kind (a socket keeps out
# the other users of the Mac and whatever speaks only TCP; a process of the release's own user, another runner's job, can still
# dial it, which only a separate account would stop):
#   - the buildkitd is plain gRPC with no authentication: whoever reaches it builds on the node and pushes from there into
#     its registry. Its forward is a unix socket in a directory of the release's own (mode 0700, the socket 0600), which
#     the buildx remote driver dials as unix://<socket>.
#   - the API is TLS with the credentials of the release's kubeconfig: the port alone grants nothing, and kubectl's server
#     must be https over TCP, so it stays a port.
#   - the registry is plain HTTP with no authentication, and crane has no unix socket transport, so it stays a port. What
#     deploys is the digests the engine's own build returned, so a local process there cannot change what a release deploys (unless
#     an app's Dockerfile builds FROM a movable tag in this registry); it can read every image, delete one (a later pull of it
#     fails) and move tags. Closing that needs registry authentication.
# Opened here with its pid recorded and closed on every way out but the engine's own death (after a SIGTERM or SIGKILL of the engine
# its ssh, its log and the socket's folder stay, until ssh ends), and a kubeconfig of the release's own
# that points at it. Nothing is shared with another release running at once (a second release closing
# a shared tunnel under the first was the failure this avoids), and a port that answers only counts
# while the ssh process that opened it lives. One login, as the user the app names, in BatchMode and
# never asked again: a failed login gets the Mac banned by the node's CrowdSec for hours, so a refusal
# fails the release with ssh's own message.

use scratch.nu

# Whether anything answers on the local port, or on the unix socket when `where` is a path (macOS's `nc -zU` exits 1 on a
# socket that is listening, so the socket is connected to).
export def answers [where: any]: nothing -> bool {
	if ($where | describe) == "string" {
		(^python3 -I -c 'import socket,sys;s=socket.socket(socket.AF_UNIX);s.settimeout(2);s.connect(sys.argv[1])' $where | complete).exit_code == 0
	} else {
		(^nc -z 127.0.0.1 $where | complete).exit_code == 0
	}
}

# `count` distinct local ports nothing listens on now (held open together, so no two are the same).
export def free-ports [count: int]: nothing -> list<int> {
	^python3 -I -c 'import socket,sys;ss=[socket.socket() for _ in range(int(sys.argv[1]))];[s.bind(("127.0.0.1",0)) for s in ss];print(" ".join(str(s.getsockname()[1]) for s in ss))' ($count | into string) | str trim | split row " " | into int
}

# Whether the ssh process of a tunnel lives.
export def alive [pid: int]: nothing -> bool { (^kill -0 $pid | complete).exit_code == 0 }

# Opens the tunnel and answers its pid and the file ssh's messages go to. `ports` is the local side of
# each forward: {api, buildkit, registry}, the buildkit one being a socket path and the others ports (a local build has no buildkit one).
def open-tunnel [api: record, build: record, ports: record]: nothing -> record {
	if not ($api.ssh =~ '^[A-Za-z_][A-Za-z0-9_.-]*@[A-Za-z0-9][A-Za-z0-9.-]*$') { error make {msg: $"api.ssh is ($api.ssh): it must be user@host"} }
	let log = (mktemp --tmpdir-path (scratch temp-dir) node-tunnel.XXXXXX | str trim)
	let forwards = [
		$"($ports.api):127.0.0.1:($api.remotePort)"
		...(if ($ports | get -o buildkit) == null { [] } else { [$"($ports.buildkit):127.0.0.1:($build.buildkit.port)"] })
		$"($ports.registry):127.0.0.1:($build.registry.port)"
	] | each {|f| [-L $f] } | flatten
	let r = (^sh -c 'log=$1; target=$2; shift 2; ssh -N -o BatchMode=yes -o IdentitiesOnly=yes -o ConnectTimeout=10 -o ExitOnForwardFailure=yes -o ServerAliveInterval=30 -o StreamLocalBindMask=0177 -o StreamLocalBindUnlink=yes "$@" "$target" >"$log" 2>&1 & echo $!' sh $log $api.ssh ...$forwards | complete)
	if $r.exit_code != 0 { error make {msg: $"ssh did not start: ($r.stderr | str trim)"} }
	{pid: ($r.stdout | str trim | into int), log: $log}
}

# Waits for every forward (a port, or the socket) to answer while its ssh lives; fails with ssh's message when it died instead.
def wait-open [api: record, ports: record, t: record, --seconds: int = 20] {
	let deadline = ((date now) + ($seconds * 1sec))
	loop {
		let up = (alive $t.pid)
		let waiting = ($ports | values | where {|p| not (answers $p) })
		if $up and ($waiting | is-empty) { return }
		if not $up { error make {msg: $"the ssh tunnel to ($api.ssh) closed: (ssh-said $t.log)"} }
		if (date now) > $deadline { error make {msg: $"the ssh tunnel to ($api.ssh) did not answer on ($waiting | each {|p| if ($p | describe) == "string" { $p } else { $"127.0.0.1:($p)" } } | str join ', ') in ($seconds) s: (ssh-said $t.log)"} }
		sleep 250ms
	}
}

# What ssh said, without the line it logs for every connection to the socket forward ("setsockopt TCP_NODELAY: Operation not
# supported on socket", harmless): "" when nothing else was said.
export def ssh-said [log: string]: nothing -> string {
	try { open --raw $log | lines | where {|l| not ($l | str contains "setsockopt TCP_NODELAY") } | str join "\n" | str trim } catch { "" }
}

def close-tunnel [t: record, dir: string] {
	^kill $t.pid | complete | ignore
	rm -f $t.log
	if ($dir | is-not-empty) { rm -rf $dir }
}

# `body` run with its own tunnel, given the local ends: `{|fwd| ... }`, `fwd` being {api, buildkit, registry, pid}: the API's and the
# registry's ports, and the buildkitd's socket path, in a directory removed with the tunnel (`pid`: the
# tunnel's ssh, for `alive`). The tunnel is one ssh process for the API, the buildkitd and the registry, so when it dies mid-body
# (a dropped connection: ssh's own ServerAlive gives up after 90 s) the body's tools fail with errors that name something else
# (buildkit's "no such job", kubectl's "connection refused"). A body that fails with its ssh dead fails saying so, with what ssh
# said, and the body's own error after it.
export def with-tunnel [api: record, build: record, body: closure]: nothing -> any {
	let p = (free-ports 2)
	# A local build has no buildkitd to forward: the tunnel carries the API and the registry alone, and no socket's folder is made.
	let local = (($build | get -o builder | default "node") == "local")
	if $local {
		let t = (open-tunnel $api $build {api: $p.0, registry: $p.1})
		return (with-opened $api $t {api: $p.0, registry: $p.1} "" $body)
	}
	# A unix socket's path holds 103 bytes on macOS (so the folder and the socket have short names): a longer one is refused here, not by an ssh that cannot bind it.
	let base = (scratch temp-dir)
	if ($base =~ '[:%]') { error make {msg: $"the temp folder ($base) has a ':' or a '%' in it: ssh splits a forward on the one and expands the other, so the buildkitd's socket cannot be put there; RUNNER_TEMP must be another folder"} }
	let dir = (mktemp --directory --tmpdir-path (scratch temp-dir) sock.XXXXXX | str trim)
	^chmod 700 $dir
	let ports = {api: $p.0, buildkit: ($dir | path join bk.sock), registry: $p.1}
	if ($ports.buildkit | str length) > 103 {
		rm -rf $dir
		error make {msg: $"the buildkitd's socket path is too long for a unix socket \(($ports.buildkit | str length) bytes, 103 at most\): ($ports.buildkit); RUNNER_TEMP must be a shorter folder"}
	}
	let t = try { open-tunnel $api $build $ports } catch {|e| rm -rf $dir; error make $e.raw }
	with-opened $api $t $ports $dir $body
}

# The body of `with-tunnel` once ssh is started: waits for every forward, runs `body` and closes the tunnel (and `dir`, the socket's folder, when there is one).
def with-opened [api: record, t: record, ports: record, dir: string, body: closure]: nothing -> any {
	try {
		wait-open $api $ports $t
		try { do $body ($ports | insert pid $t.pid) } catch {|e|
			if (alive $t.pid) { error make $e.raw }
			let said = (ssh-said $t.log)
			error make {msg: $"the ssh tunnel to ($api.ssh) died while it was in use \(ssh said: (if ($said | is-empty) { 'nothing: it gave no reason' } else { $said })\); the release's own error was: ($e.msg)"}
		}
	} finally {
		close-tunnel $t $dir
	}
}

# A kubeconfig of this release's own: the node's context, flattened, its server the release's tunnel.
export def kubeconfig [context: string, port: int]: nothing -> string {
	let r = (^kubectl config view --minify --flatten --context $context | complete)
	if $r.exit_code != 0 { error make {msg: $"kubectl config view --context ($context): ($r.stderr | str trim)"} }
	let file = (mktemp --tmpdir-path (scratch temp-dir) kubeconfig.XXXXXX | str trim)
	^chmod 600 $file
	$r.stdout | from yaml | update clusters {|c| $c.clusters | each {|x| $x | upsert cluster.server $"https://127.0.0.1:($port)" } } | to yaml | save -f $file
	$file
}
