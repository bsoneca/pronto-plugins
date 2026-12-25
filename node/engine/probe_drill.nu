#!/usr/bin/env nu
# The probe drill (PRONTO-4900): shows on a live cluster that the probes the engine renders do what their numbers say.
#
#   nu node/engine/probe_drill.nu stop  --node user@host --kubeconfig <path> -n <namespace> --deployment <name> --container <name>
#   nu node/engine/probe_drill.nu stall --node user@host --kubeconfig <path> -n <namespace> --deployment <name> --container <name> [--seconds 2]
#
# `stop` freezes the container's main process with SIGSTOP, from the node (a process cannot stop its own pid 1 from inside its pid namespace), and
# times from that moment: the pod leaving its Service (the pod's Ready condition false), and the container being restarted by its liveness probe (its
# restartCount rising). Each is printed with the window its probe's numbers allow, read from the Deployment itself:
#   a probe that misses `threshold` times in a row, asked every max(`period`, `timeout`) (an ask that waits its whole timeout is followed by the next only when it ends), fires between
#   (threshold - 1) x max(period, timeout) + timeout and period + (threshold - 1) x max(period, timeout) + timeout seconds after the stop (the first ask may come up to one period after it).
#   A liveness probe then kills the container (kubelet's killContainer): it runs the container's preStop hook first and takes its time off the grace, then gives the stop
#   at least 2 s. The grace is the probe's own terminationGracePeriodSeconds, used as it is (the kubelet does not cap it at the pod's; the engine's render does), else the pod's
#   (30 s where it sets none). A frozen process ignores SIGTERM, so it is killed (and restarted) when that stop ends: with no preStop at `grace`; with a preStop sleep of `s` seconds
#   at min(s, grace) + max(grace - min(s, grace), 2), that is grace + 2 s when the sleep is at least the grace. The restart's window is the probe's plus that delay.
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

# The seconds from the probe firing to a frozen container being killed: its preStop sleep (`prestop`, 0 for none) runs first, bounded by the grace and taken off it, and the
# stop then gets at least 2 s (kubelet's killContainer).
def kill-delay [grace: int, prestop: int]: nothing -> int {
	let slept = ([$prestop $grace] | math min)
	$slept + ([($grace - $slept) 2] | math max)
}

# The window of one probe, `delay` the seconds a frozen container is waited for after the probe fires (0 for a readiness probe, which kills nothing). Misses come every
# max(period, timeout): a probe that takes its whole timeout is asked again only when it ends.
def window [probe: record, delay: int]: nothing -> record {
	let p = ($probe.periodSeconds? | default 10)
	let t = ($probe.timeoutSeconds? | default 1)
	let f = ($probe.failureThreshold? | default 3)
	let step = ([$p $t] | math max)
	{period: $p, timeout: $t, threshold: $f, delay: $delay, least: (($f - 1) * $step + $t + $delay), most: ($p + ($f - 1) * $step + $t + $delay)}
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
	let prestop = ($spec.lifecycle?.preStop? | default {})
	if ($prestop | is-not-empty) and ($prestop.sleep? | is-empty) { print "note: the container's preStop is not a sleep: its time is not modelled, the restart window assumes none" }
	let sleep_s = ($prestop.sleep?.seconds? | default 0)
	if ($spec.readinessProbe? | is-empty) { error make {msg: $"container ($container) of ($deployment) has no readiness probe: the drill has nothing to time its leaving the Service against"} }
	let ready = (window $spec.readinessProbe 0)
	let live = if ($spec.livenessProbe? | is-empty) { null } else {
		window $spec.livenessProbe (kill-delay ($spec.livenessProbe.terminationGracePeriodSeconds? | default $pod_grace) $sleep_s)
	}
	print $"readiness: every ($ready.period) s, ($ready.timeout) s, ($ready.threshold) misses: the pod leaves its Service ($ready.least) to ($ready.most) s after the stop"
	if $live == null { print "liveness: none on this container, so it is never restarted" } else {
		print $"liveness: every ($live.period) s, ($live.timeout) s, ($live.threshold) misses, then ($live.delay) s of preStop and grace for a process that ignores SIGTERM: the container is restarted ($live.least) to ($live.most) s after the stop"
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
	# stop: frozen until the restart is seen or the late end of its window (and 15 s) passes. stall: frozen `seconds`, then continued and watched for as long as a wrong
	# restart could still land (the kill delay and a probe period), so a stall that merely ends is not judged clean too early.
	let late = (if $live == null { $ready.most } else { [$ready.most $live.most] | math max })
	let hold = if $mode == "stop" { $late + 15 } else { $seconds }
	let tail = if $mode == "stop" { 0 } else { (if $live == null { 15 } else { $live.delay + $live.period + 5 }) }
	let script = (r#'
pid=@PID@
trap 'sudo -n kill -CONT $pid 2>/dev/null || true' EXIT
now() { date +%s.%N; }
t0=$(now)
sudo -n kill -STOP $pid
echo stopped $t0
dropped=; restarted=; cont=
while true; do
  t=$(now)
  el=$(echo "$t - $t0" | bc)
  if [ -z "$cont" ] && [ "$(echo "$el > @HOLD@" | bc)" = 1 ]; then sudo -n kill -CONT $pid 2>/dev/null || true; cont=$el; echo continued $el; fi
  if [ -n "$cont" ] && [ "$(echo "$el > @HOLD@ + @TAIL@" | bc)" = 1 ]; then break; fi
  st=$(kubectl get pod @POD@ -n @NS@ -o json)
  r=$(echo "$st" | jq -r '[.status.conditions[] | select(.type=="Ready") | .status][0]')
  n=$(echo "$st" | jq -r '[.status.containerStatuses[] | select(.name=="@CONTAINER@") | .restartCount][0]')
  if [ -z "$dropped" ] && [ "$r" != True ]; then dropped=$el; echo dropped $el; fi
  if [ -z "$restarted" ] && [ "$n" -gt @RESTARTS@ ]; then
    # judged from the new container's own start time (to the second), not from when this loop noticed it
    sa=$(echo "$st" | jq -r '[.status.containerStatuses[] | select(.name=="@CONTAINER@") | .state.running.startedAt // empty][0] // empty')
    if [ -n "$sa" ]; then restarted=$(echo "$(date -d "$sa" +%s) - $t0" | bc); else restarted=$el; fi
    echo restarted $restarted
    [ -z "$cont" ] && break
  fi
  sleep 0.5
done
sudo -n kill -CONT $pid 2>/dev/null || true
echo finished
'# | str replace --all "@PID@" $"($pid)" | str replace --all "@TAIL@" $"($tail)" | str replace --all "@HOLD@" $"($hold)" | str replace --all "@POD@" $name | str replace --all "@NS@" $namespace | str replace --all "@CONTAINER@" $container | str replace --all "@RESTARTS@" $"($restarts0)")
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
	# A readiness probe that is a tcpSocket (auth's), or one whose window opens only after the liveness restart, cannot see a frozen process: the pod stays Ready until the
	# container is restarted, and the drop coincides with the restart. Then a drop seen at the restart (or none seen before it) is the right answer, and it is said; with an HTTP
	# readiness that comes first, a pod that never drops still fails.
	let blind = ($spec.readinessProbe.tcpSocket? | is-not-empty) or ($live != null and $live.least < $ready.most)
	if $blind and $restarted != null and ($dropped == null or $dropped >= $ready.least - 1.0) {
		let why = if ($spec.readinessProbe.tcpSocket? | is-not-empty) { "a tcpSocket, which a frozen process still answers" } else { "asked only after the restart" }
		print $"ok: the pod stayed Ready until the restart at ($restarted) s, its readiness probe being ($why)"
	} else if $dropped == null or $dropped < $ready.least - 1.0 or $dropped > $ready.most + 1.5 {
		print $"FAILED: the pod left its Service at ($dropped) s, outside ($ready.least) to ($ready.most) s"; $failed = true
	} else { print $"ok: left its Service at ($dropped) s, within ($ready.least) to ($ready.most) s" }
	if $live != null {
		if $restarted == null or $restarted < $live.least - 1.0 or $restarted > $live.most + 1.5 {
			print $"FAILED: restarted at ($restarted) s, outside ($live.least) to ($live.most) s"; $failed = true
		} else { print $"ok: restarted at ($restarted) s, within ($live.least) to ($live.most) s" }
	}
	if $failed { exit 1 }
}
