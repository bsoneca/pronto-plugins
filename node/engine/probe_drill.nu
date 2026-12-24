#!/usr/bin/env nu
# The probe drill (PRONTO-4900): shows on a live cluster that the probes the engine renders do what their numbers say.
#
#   nu node/engine/probe_drill.nu stop  --node user@host --kubeconfig <path> -n <namespace> --deployment <name> --container <name>
#   nu node/engine/probe_drill.nu stall --node user@host --kubeconfig <path> -n <namespace> --deployment <name> --container <name> [--seconds 2]
#
# `stop` freezes the container's main process with SIGSTOP, from the node (a process cannot stop its own pid 1 from inside its pid namespace), and
# times from that moment: the pod leaving its Service (the pod's Ready condition false), and the container being restarted by its liveness probe (its
# restartCount rising). Each is printed with the window its probe's numbers allow, read from the Deployment itself:
#   a probe that misses `threshold` times in a row, asked every `period`, each ask waiting at most `timeout`, fires between
#   (threshold - 1) x period + timeout and threshold x period + timeout seconds after the stop (the first ask may come up to one period after it).
#   A liveness probe then sends SIGTERM, which the frozen process ignores, so the container is killed (and restarted) only when its grace ends: the probe's own
#   terminationGracePeriodSeconds, else the pod's (30 s where it sets none), never longer than the pod's. The restart's window is the probe's plus that grace.
# `stall` freezes it for a few seconds only (2 by default) and says whether the pod stayed Ready and the container was never restarted.
#
# It acts on one pod of one Deployment and only in the namespace it is given, and refuses a namespace that does not end in `-rc` unless it is run with
# --allow-namespace (a preview is where it belongs; a production pod frozen long enough is restarted by design). It continues the process before it
# ends, whatever happened, and never deletes anything. It needs ssh to the node and a passwordless `sudo` for `crictl` there (as the engine's own
# node-side steps). It prints the numbers and fails (exit 1) when `stop` finds a time outside its window or `stall` finds the pod disturbed.
#
# The timing is not proved until this has run on a node: the unit cases of tests/scale_database.cue hold the render, not the timing.

def node [ssh: string, kubeconfig: string, script: string]: nothing -> string {
	let full = $"export KUBECONFIG=($kubeconfig)\nset -e\n($script)"
	let r = (do { $full | ^ssh -o BatchMode=yes -o ConnectTimeout=20 $ssh bash -l -s } | complete)
	if $r.exit_code != 0 { error make {msg: $"on the node ($ssh): exit ($r.exit_code): ($r.stderr | str trim)"} }
	$r.stdout
}

# The window of one probe, `grace` the seconds a frozen container is waited for after the probe fires (0 for a readiness probe, which kills nothing).
def window [probe: record, grace: int]: nothing -> record {
	let p = ($probe.periodSeconds? | default 10)
	let t = ($probe.timeoutSeconds? | default 1)
	let f = ($probe.failureThreshold? | default 3)
	{period: $p, timeout: $t, threshold: $f, grace: $grace, least: (($f - 1) * $p + $t + $grace), most: ($f * $p + $t + $grace)}
}

def main [
	mode: string                 # stop | stall
	--node: string               # user@host of the node
	--kubeconfig: string         # the kubeconfig on the node
	--namespace (-n): string
	--deployment: string
	--container: string
	--seconds: int = 2           # stall only
	--allow-namespace            # a namespace that is not a preview's
] {
	if $mode not-in ["stop", "stall"] { error make {msg: "the mode is stop or stall"} }
	if ($node | is-empty) or ($kubeconfig | is-empty) or ($namespace | is-empty) or ($deployment | is-empty) or ($container | is-empty) {
		error make {msg: "--node, --kubeconfig, --namespace, --deployment and --container are all needed"}
	}
	if not $allow_namespace and not ($namespace | str ends-with "-rc") {
		error make {msg: $"($namespace) is not a preview's namespace (it does not end in -rc): pass --allow-namespace to freeze a pod there"}
	}
	let dep = (node $node $kubeconfig $"kubectl get deployment ($deployment) -n ($namespace) -o json" | from json)
	let spec = ($dep.spec.template.spec.containers | where name == $container | first)
	let pod_grace = ($dep.spec.template.spec.terminationGracePeriodSeconds? | default 30)
	let ready = (window $spec.readinessProbe 0)
	let live = if ($spec.livenessProbe? | is-empty) { null } else {
		window $spec.livenessProbe ([$pod_grace ($spec.livenessProbe.terminationGracePeriodSeconds? | default $pod_grace)] | math min)
	}
	print $"readiness: every ($ready.period) s, ($ready.timeout) s, ($ready.threshold) misses: the pod leaves its Service ($ready.least) to ($ready.most) s after the stop"
	if $live == null { print "liveness: none on this container, so it is never restarted" } else {
		print $"liveness: every ($live.period) s, ($live.timeout) s, ($live.threshold) misses, then ($live.grace) s of grace for a process that ignores SIGTERM: the container is restarted ($live.least) to ($live.most) s after the stop"
	}
	# One ready pod of the Deployment, and its container's process on the node (crictl's pid), by the pod's own name: nothing else is touched.
	let sel = ($dep.spec.selector.matchLabels | transpose k v | each {|r| $"($r.k)=($r.v)" } | str join ",")
	let pods = (node $node $kubeconfig $"kubectl get pods -n ($namespace) -l ($sel) -o json" | from json).items
	let ok = ($pods | where {|p| ($p.metadata.deletionTimestamp? | is-empty) and ($p.status.conditions? | default [] | any {|c| $c.type == "Ready" and $c.status == "True" }) })
	if ($ok | is-empty) { error make {msg: $"no ready pod of ($deployment) in ($namespace)"} }
	let pod = ($ok | first)
	let name = $pod.metadata.name
	let restarts0 = ($pod.status.containerStatuses | where name == $container | first | get restartCount)
	let cid = ($pod.status.containerStatuses | where name == $container | first | get containerID | str replace "containerd://" "")
	let pid = (node $node $kubeconfig $"sudo -n k3s crictl inspect --output go-template --template '{{.info.pid}}' ($cid)" | str trim | into int)
	print $"pod ($name), container ($container), pid ($pid) on the node, restarts so far ($restarts0)"
	# The freeze and every read happen in one ssh session on the node, so the clock is the node's and the SIGCONT cannot be left behind: the shell continues
	# the process on every way out (trap).
	let hold = if $mode == "stop" { 240 } else { $seconds }
	let script = (r#'
pid=@PID@
trap 'sudo -n kill -CONT $pid 2>/dev/null || true' EXIT
now() { date +%s.%N; }
t0=$(now)
sudo -n kill -STOP $pid
echo stopped $t0
dropped=; restarted=
while true; do
  t=$(now)
  el=$(echo "$t - $t0" | bc)
  if [ "$(echo "$el > @HOLD@" | bc)" = 1 ]; then break; fi
  st=$(kubectl get pod @POD@ -n @NS@ -o json)
  r=$(echo "$st" | jq -r '[.status.conditions[] | select(.type=="Ready") | .status][0]')
  n=$(echo "$st" | jq -r '[.status.containerStatuses[] | select(.name=="@CONTAINER@") | .restartCount][0]')
  if [ -z "$dropped" ] && [ "$r" != True ]; then dropped=$el; echo dropped $el; fi
  if [ -z "$restarted" ] && [ "$n" -gt @RESTARTS@ ]; then restarted=$el; echo restarted $el; break; fi
  sleep 0.5
done
sudo -n kill -CONT $pid 2>/dev/null || true
echo continued
'# | str replace "@PID@" $"($pid)" | str replace "@HOLD@" $"($hold)" | str replace "@POD@" $name | str replace "@NS@" $namespace | str replace "@CONTAINER@" $container | str replace "@RESTARTS@" $"($restarts0)")
	let out = (node $node $kubeconfig $script)
	print $out
	let dropped = ($out | lines | where {|l| $l starts-with "dropped " } | each {|l| $l | split row " " | get 1 | into float } | get -o 0)
	let restarted = ($out | lines | where {|l| $l starts-with "restarted " } | each {|l| $l | split row " " | get 1 | into float } | get -o 0)
	if $mode == "stall" {
		let bad = ($dropped != null or $restarted != null)
		print $"a ($seconds) s stall: left the Service: ($dropped), restarted: ($restarted)"
		if $bad { error make --unspanned {msg: "a stall shorter than the probes' windows disturbed the pod"} }
		print "ok: nothing changed"
		return
	}
	mut failed = false
	if $dropped == null or $dropped < $ready.least - 1.0 or $dropped > $ready.most + 1.5 {
		print $"FAILED: the pod left its Service at ($dropped) s, outside ($ready.least) to ($ready.most) s"; $failed = true
	} else { print $"ok: left its Service at ($dropped) s, within ($ready.least) to ($ready.most) s" }
	if $live != null {
		if $restarted == null or $restarted < $live.least - 1.0 or $restarted > $live.most + 1.5 {
			print $"FAILED: restarted at ($restarted) s, outside ($live.least) to ($live.most) s"; $failed = true
		} else { print $"ok: restarted at ($restarted) s, within ($live.least) to ($live.most) s" }
	}
	if $failed { exit 1 }
}
