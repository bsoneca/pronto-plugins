# release.nu: release@k8s for a pronto app on the Contabo node (README.md, "The node release engine").
# It replaces upstream's k8s/release.nu `main` for the node's existing k3s: the images are built on the
# node's own buildkitd and pushed to the node's registry (push.nu), which is where the node pulls them
# from (127.0.0.1:5000), the manifests are upstream's own
# (#BuildManifests) patched by the app's Node (schema/node.cue), and the order is upstream's, with the
# engine's extra steps marked below. It runs on the Mac, never on the node; kubectl reaches the node
# over an ssh tunnel (tunnel.nu).
#
#   nu node/release.nu [--app <dir>] [--preview <name>] [--check [--build]] [--delete]
#   nu node/release.nu --access [--app <dir>] [--preview <name>]   report where the database's policies and grants differ from the app's files (access.nu)
#   nu node/release.nu --unquiesce [--app <dir>] [--preview <name>]   put back the replicas of a release that died quiesced
#   nu node/release.nu --tenant <namespace> --host <host> [--push-kubeconfig <file>] [--check [--build]]   a tenant's release (tenant.nu)
#
# The steps (design section 3), each a function below:
#   0  the app, the tunnel, a kubeconfig pinned to the node's context
#   1  preflight: the operators' versions, CRDs, GatewayClass; refusals (airlock, TRUSTED_JWKS, a folder
#      that is not the app's name, a preview in the release's namespace)
#   2  build: the node's buildkitd, pushed to the node's registry                 (none with --check)
#      (`build.builder: "local"`: built on this machine before the tunnel opens, pushed with crane)
#   3  release data, and CUE's render
#   4  the Namespace; a server dry run of the rest, which stops the release on a rejection
#   4b the app's cluster part (Node.clusterPart; cluster.nu): read, classified, applied, the leftovers retired; live release only   (engine)
#   5  SOPS secrets, the OIDC secret                                                              (engine)
#   6  every object but the Deployments and Jobs; first, a clock that goes back to its CronJob: its Deployment to 0, its CronJob applied running
#   8  wait for the database's primary on its image
#   8b quiesce.when asked, before the first write; 8c the named Deployments scaled to 0 (their replicas recorded); 8d hooks.beforeJobs   (engine)
#   9  the Jobs, by jobOrder
#  10  hooks.afterJobs                                                                            (engine)
#  11  the database's roles reconciled, the service token
#  12  the Deployments (crud always rolls; each one that names a Dapr Configuration carries its live uid and generation), their rollouts; a clock's Deployment is
#      waited for too, held at 0 while an earlier engine's CronJob still pokes (PRONTO-3841)
#  13  the Dapr sidecar of every pod
#  13a Electric answers `active` on /v1/health, for `waits.rollout` at most (PRONTO-5348; not a tenant's release)
#  14  retire                                                                                     (engine)
#  14b the handover of a clock from an earlier engine's CronJob: suspend, scale the pod up, wait, delete    (engine); a clock back on its CronJob: its Deployment at 0 deleted
#  15  the ConfigMap pronto-release                                                               (engine)
#  16  prune: the node registry's garbage collection, a warning when it fails                     (engine)
# A failure at or after step 6 puts back the quiesced Deployments' replicas, then the Deployments it changed (rollback.nu). `--check` is steps
# 0 to 4 with every write replaced by a server dry run; `--check --build` also builds and pushes under
# the tag `check` (registry writes only, never the cluster).

use scratch.nu
use runtime.nu
use runtime.nu [validated_pins]
use access.nu
use restore.nu [bootstrap-of]
use render.nu
use tunnel.nu
use rollback.nu
use build.nu [stamp]
use push.nu
use registry.nu
use nslease.nu
use tenant.nu
use cluster.nu
export use mask.nu [mask-credentials mask-message]
const mask_module = (path self mask.nu)

# The operators the preflight reads: where each runs and the image tag that states its version.
const operator_pods = [
	{operator: dapr, namespace: dapr-system, deployment: dapr-operator}
	{operator: cnpg, namespace: cnpg-system, deployment: cnpg-controller-manager}
	{operator: externalSecrets, namespace: external-secrets, deployment: external-secrets}
	{operator: envoyGateway, namespace: envoy-gateway-system, deployment: envoy-gateway}
	{operator: barmanCloud, namespace: cnpg-system, deployment: barman-cloud}
]

# The CRDs an app's render needs, as upstream's release checks them for GKE (and the backups' store).
const crds = [clusters.postgresql.cnpg.io externalsecrets.external-secrets.io configurations.dapr.io gateways.gateway.networking.k8s.io backendtrafficpolicies.gateway.envoyproxy.io]

# kubectl, failing with its own message; what it prints is printed.
def --wrapped kubectl-ok [...args: string]: any -> nothing {
	let input = $in
	let r = ($input | ^kubectl ...$args | complete)
	if $r.exit_code != 0 { error make {msg: $"kubectl ($args | first 3 | str join ' '): ($r.stderr | str trim)"} }
	if ($r.stdout | str trim | is-not-empty) { print ($r.stdout | str trim --right) }
}

# kubectl's JSON answer.
def --wrapped kubectl-json [...args: string]: nothing -> any {
	let r = (^kubectl ...$args -o json | complete)
	if $r.exit_code != 0 { error make {msg: $"kubectl ($args | first 3 | str join ' '): ($r.stderr | str trim)"} }
	$r.stdout | from json
}

# --- what a rollout that did not finish leaves behind (PRONTO-4872) ---
# A rollout wait that fails is followed by the rollback, which deletes the pods that did not become ready, so without this nothing says whether the node
# was slow or the pod had a fault. `rollout-wait` is every wait of a Deployment's rollout in the flow: when it fails it first reads what the Deployment's pods that
# are not ready say (`rollout-evidence`, which only reads), then fails with kubectl's own error, unchanged.
# What goes to the CI output: the Deployment's and the pods' conditions and states, reasons, exit codes, restart counts, events and the node usage the metrics
# API answers. Never what the app wrote: its logs and a container's termination message go to a file the release user alone can read (mode 0600, in a folder of
# mode 0700 outside the repository; `evidence-keep`), masked, and the output says its path and line count. A release with nowhere lasting to write (a tenant's,
# which runs in a pod) does not read the logs and says so. An event can quote the app (a failed probe's body), so events are masked, and so is every message taken
# from the API (`mask-message`), before a line is cut. Nothing is read from a Secret, and no environment value is printed: the pod's JSON is read whole, and only
# its node name, container names, status and labels are used.
# Order: the Deployment, its ReplicaSets, its pods and each pod's events first (the cheapest and the most useful), then the node usage, the logs last: a log read that
# hangs uses up the time bound, and what is read before it is already printed.
# Bounds (`evidence-limits`): all reads together take `seconds` at most, each one `call` seconds at most (a process of its own, killed when it hangs), an answer is read
# up to 1 MiB; at most `pods` pods and `containers` containers each are described, `events` events a pod, and a line is cut at `width` characters; a log is read as its
# last `logLines` lines and at most `logBytes` bytes (`kubectl logs --tail --limit-bytes`). The two time bounds can be shortened by PRONTO_EVIDENCE_SECONDS and
# PRONTO_EVIDENCE_CALL_SECONDS, and the program that runs kubectl bounded named by PRONTO_EVIDENCE_PYTHON (python3) and the program that copies the file (PRONTO_EVIDENCE_CAT, cat): the tests use them. Each answer is parsed on its
# own, so one that is broken or too big is NOT READ and the rest goes on. A read that fails, times out or is skipped prints `NOT READ`, a part the bounds left out
# says so, and the closing line counts both: "complete" is said only when nothing was missed.
const evidence_seconds = 60
const evidence_call_seconds = 10
const evidence_pods = 4
const evidence_containers = 6
const evidence_log_lines = 200
const evidence_log_bytes = 262144
const evidence_events = 8
const evidence_width = 240

export def evidence-limits []: nothing -> record {
	{seconds: $evidence_seconds, call: $evidence_call_seconds, pods: $evidence_pods, containers: $evidence_containers, events: $evidence_events, width: $evidence_width, logLines: $evidence_log_lines, logBytes: $evidence_log_bytes}
}

def evidence-bound [name: string, default: int]: nothing -> int { $env | get -o $name | default $default | into int }

# Where a release's evidence files go: PRONTO_EVIDENCE_DIR ("off": nowhere), else the release user's state folder; "" when there is no home to keep it in.
export def evidence-dir []: nothing -> string {
	let set = ($env.PRONTO_EVIDENCE_DIR? | default "")
	if $set == "off" { return "" }
	if $set != "" { return $set }
	let home = ($env.HOME? | default "")
	if not ($home | str starts-with "/") { return "" }
	$home | path join .local state pronto-release evidence
}

# Writes `text` as the new file `name` in the evidence folder `dir`: {ok, why}. The folder must be an absolute path, not a symbolic link (chmod would change what it
# points at; a trailing `/` or `/.` is taken off before that test) and the release user's own; it is made mode 0700 and the file is mode 0600. A write that fails
# or takes longer than `seconds` leaves no partial file. Then the folder's own evidence files (this exact name: pronto-evidence-<namespace>-<what>-<yyyymmddThhmmss>-<pid>.log)
# older than 14 days are deleted, and nothing else.
export def evidence-keep [dir: string, name: string, text: string, seconds: float = 10.0]: nothing -> record {
	let script = 'd="$1"
while :; do case "$d" in ?*/) d="${d%/}" ;; ?*/.) d="${d%/.}" ;; *) break ;; esac; done
case "$d" in /*) ;; *) echo "the folder is not an absolute path" >&2; exit 3 ;; esac
if [ -L "$d" ]; then echo "the folder is a symbolic link" >&2; exit 3; fi
umask 077
mkdir -p "$d" || exit 4
if [ ! -d "$d" ] || [ ! -O "$d" ]; then echo "the folder is not a folder of the release user" >&2; exit 3; fi
chmod 700 "$d" || exit 4
f="$d/$2"
if ! ${PRONTO_EVIDENCE_CAT:-cat} > "$f"; then rm -f "$f"; echo "the write failed" >&2; exit 5; fi
find "$d" -maxdepth 1 -type f -mtime +14 -name "pronto-evidence-*.log" 2>/dev/null | grep -E "/pronto-evidence-[a-z0-9._-]+-[0-9]{8}T[0-9]{6}-[0-9]+[.]log$" | while IFS= read -r old; do rm -f "$old"; done
exit 0'
	# the write has the evidence's time bound too (a folder on a stuck disk): a process of its own, killed with its children, its partial file removed
	let runner = 'import subprocess,sys,os,signal
t=float(sys.argv[1]); d=sys.argv[3]; n=sys.argv[4]
p=subprocess.Popen(["sh","-c",sys.argv[2],"sh",d,n],stdin=subprocess.PIPE,stderr=subprocess.PIPE,start_new_session=True)
try:
    _,err=p.communicate(sys.stdin.buffer.read(),timeout=t)
except subprocess.TimeoutExpired:
    os.killpg(p.pid,signal.SIGKILL); p.communicate()
    try: os.remove(os.path.join(d.rstrip("/"),n))
    except OSError: pass
    sys.stderr.write("the write took longer than its time bound and was stopped"); sys.exit(124)
sys.stderr.write(err.decode("utf-8","replace")); sys.exit(p.returncode)'
	let python = ($env.PRONTO_EVIDENCE_PYTHON? | default "python3")
	let w = if (which $python | is-empty) {
		$text | ^sh -c $script sh $dir $name | complete
	} else {
		$text | ^$python -I -c $runner ($seconds | into string) $script $dir $name | complete
	}
	{ok: ($w.exit_code == 0), why: (mask-message ($w.stderr | str trim))}
}

# The text with what the CI runner would read as a command broken up: `##[` (read anywhere in a line) and `::`.
def break-commands [text: string]: nothing -> string {
	$text | str replace -a '##[' '# #[' | str replace -r -a ':{2,}' ': :'
}

# kubectl, run in a process that is killed after `seconds` (124 and a word of it) or when the evidence's deadline has passed (125); an answer over 1 MiB is not read (126); no
# python3 is 127. The last 4 KiB of stderr are kept (the first, partial line dropped, and a line says so).
def --wrapped bounded-kubectl [deadline: datetime, ...args: string]: nothing -> record {
	let left = (($deadline - (date now)) / 1sec)
	if $left <= 0 { return {exit_code: 125, stdout: "", stderr: $"skipped: the evidence's time budget was spent"} }
	let python = ($env.PRONTO_EVIDENCE_PYTHON? | default "python3")
	if (which $python | is-empty) { return {exit_code: 127, stdout: "", stderr: $"($python) is missing, so no read can be bounded"} }
	let secs = ([$left (evidence-bound PRONTO_EVIDENCE_CALL_SECONDS $evidence_call_seconds)] | math min | into string)
	let script = 'import subprocess,sys
t=float(sys.argv[1])
try:
    r=subprocess.run(["kubectl"]+sys.argv[2:],capture_output=True,timeout=t,stdin=subprocess.DEVNULL)
except subprocess.TimeoutExpired:
    sys.stderr.write("no answer in %s s: killed" % sys.argv[1]); sys.exit(124)
if len(r.stdout)>1048576:
    sys.stderr.write("the answer was over 1 MiB, so it was not read"); sys.exit(126)
err=r.stderr
cut=len(err)>4096
if cut:
    err=err[-4096:]
    i=err.find(b"\n")
    err=err[i+1:] if i>=0 else b""
sys.stdout.write(r.stdout.decode("utf-8","replace")); sys.stderr.write(err.decode("utf-8","replace")+("\n[stderr was cut to its last 4 KiB]" if cut else "")); sys.exit(r.returncode)'
	^$python -I -c $script $secs ...$args | complete
}

# One line of evidence on stderr (where the release's own account of a failure goes). Any text taken from the API or the app was masked before it got here
# (`mask-message`), so the cut can never leave half a secret that its mask no longer recognises. Line breaks are joined, the line is cut, then broken up for the runner.
def evidence-line [text: string] {
	let one = ($text | str replace -r -a '\s*[\r\n]+\s*' ' / ')
	print -e (break-commands (if ($one | str length -g) > $evidence_width { $"($one | str substring -g 0..<$evidence_width)..." } else { $one }))
}

# What a failed read said, in a line (masked before it is cut).
def evidence-why [r: record]: nothing -> string {
	# the whole of stderr is masked first (a name on an earlier line hides what follows it), and only then shortened to its last two lines; the word that it was cut is added after
	let marker = "[stderr was cut to its last 4 KiB]"
	let all = ($r.stderr | str trim | lines | where {|l| $l | str trim | is-not-empty })
	let cut = ($all | any {|l| $l == $marker })
	let said = ($all | where {|l| $l != $marker } | str join " / ")
	let masked = (if ($said | is-empty) { "" } else { mask-message $said })
	let short = ($masked | split row " / " | last 2 | str join " / ")
	let short = (if $cut { ([$short $marker] | where {|t| $t != "" } | str join " / ") } else { $short })
	$"exit ($r.exit_code)(if ($short | is-empty) { '' } else { ': ' + $short })"
}

# The app's text masked in a child process (nu, or PRONTO_EVIDENCE_NU), bounded like a read: {ok, text, why}. A regex that fails inside it (the regex engine's backtracking limit is a panic,
# which no `try` catches) ends the child, never the release; a child that fails, takes too long or cannot be started gives no text at all, so none of the unmasked text is ever printed or kept.
def mask-child [text: string, mode: string, deadline: datetime]: nothing -> record {
	let left = (($deadline - (date now)) / 1sec)
	if $left <= 0 { return {ok: false, text: "", why: "skipped: the evidence's time budget was spent"} }
	let python = ($env.PRONTO_EVIDENCE_PYTHON? | default "python3")
	if (which $python | is-empty) { return {ok: false, text: "", why: $"($python) is missing, so the masking cannot be bounded"} }
	let child = ($env.PRONTO_EVIDENCE_NU? | default $nu.current-exe)
	let secs = ([$left (evidence-bound PRONTO_EVIDENCE_CALL_SECONDS $evidence_call_seconds)] | math min | into string)
	let fn = if $mode == "message" { "mask-message" } else { "mask-credentials" }
	let script = $"use '($mask_module)' ($fn); let t = \(open --raw /dev/stdin | decode utf-8); ($fn) $t"
	let runner = 'import subprocess,sys,os,signal
t=float(sys.argv[1])
p=subprocess.Popen(sys.argv[2:],stdin=subprocess.PIPE,stdout=subprocess.PIPE,stderr=subprocess.DEVNULL,start_new_session=True)
try:
    out,_=p.communicate(sys.stdin.buffer.read(),timeout=t)
except subprocess.TimeoutExpired:
    os.killpg(p.pid,signal.SIGKILL)
    try: p.communicate(timeout=2)
    except Exception: pass
    sys.exit(124)
sys.stdout.buffer.write(out); sys.exit(p.returncode)'
	let r = (try { $text | ^$python -I -c $runner $secs $child --no-config-file -c $script | complete } catch { {exit_code: 127, stdout: "", stderr: ""} })
	if $r.exit_code == 0 { {ok: true, text: ($r.stdout | str trim --right), why: ""} } else if $r.exit_code == 124 { {ok: false, text: "", why: "the masking took longer than its time bound and was stopped"} } else { {ok: false, text: "", why: $"the masking failed \(exit ($r.exit_code)), so the text was not kept"} }
}

# A read's answer as JSON, parsed on its own: {ok, value, why}. A read that failed, or an answer that is not JSON, is not read.
def evidence-answer [r: record, --items]: nothing -> record {
	if $r.exit_code != 0 { return {ok: false, value: null, why: (evidence-why $r)} }
	let v = (try { {value: ($r.stdout | from json)} } catch { null })
	if $v == null { return {ok: false, value: null, why: "the answer was not JSON, so it was not read"} }
	# a list answer must be a record that holds a list of items: `{}` is not an empty list
	if $items and not ((($v.value | describe) | str starts-with "record") and (($v.value | get -o items | describe) =~ '^(list|table)')) {
		return {ok: false, value: null, why: "the answer had no list of items, so it was not read"}
	}
	{ok: true, value: $v.value, why: ""}
}

# A container's state or last state in a line: its kind, reason, exit code and times. A termination message is the app's own text and goes to the file (`state-message`).
def evidence-state [s: any]: nothing -> string {
	if ($s | describe) !~ '^record' or ($s | is-empty) { return "none" }
	let kind = ($s | columns | first)
	let d = ($s | get $kind)
	match $kind {
		"waiting" => $"waiting \(($d.reason? | default '?')): (mask-message ($d.message? | default ''))"
		"running" => $"running since ($d.startedAt? | default '?')"
		"terminated" => $"terminated \(exit ($d.exitCode? | default '?'), ($d.reason? | default 'no reason'), signal ($d.signal? | default 0)), started ($d.startedAt? | default '?'), finished ($d.finishedAt? | default '?')"
		_ => $kind
	}
}

# The termination message of a container's state, or "".
def state-message [s: any]: nothing -> string {
	if ($s | describe) !~ '^record' or ($s | is-empty) { return "" }
	$s | get -o terminated.message | default ""
}

# Whether a pod is ready (its Ready condition is True).
def pod-ready [pod: record]: nothing -> bool {
	(($pod.status?.conditions? | default []) | where type == "Ready" | get -o 0.status | default "") == "True"
}

# Prints what the Deployment's pods that are not ready say, never failing and never waiting past its bounds; answers nothing. `ev` is {keep: the folder for the app's logs, "" where
# there is none, tenant: whether this is a tenant's release}.
def rollout-evidence [target: string, ns: string, why: string, ev: record] {
	try { rollout-evidence-read $target $ns $why $ev } catch {|e|
		evidence-line $"node: (stamp) the evidence of ($target) stopped early and is INCOMPLETE: (mask-message $e.msg)"
	}
}

def rollout-evidence-read [target: string, ns: string, why: string, ev: record] {
	let keep = $ev.keep
	let deadline = ((date now) + ((evidence-bound PRONTO_EVIDENCE_SECONDS $evidence_seconds) * 1sec))
	mut unread = 0
	mut left = 0
	mut file = []
	mut described = []
	evidence-line $"node: (stamp) ($target) in ($ns) did not finish its rollout \((mask-message ($why | str trim | lines | get -o 0 | default ''))): what its pods that are not ready say, read before anything is rolled back or deleted"
	let d = (evidence-answer (bounded-kubectl $deadline get $target -n $ns -o json))
	if not $d.ok {
		evidence-line $"  NOT READ: ($target): ($d.why)"
		evidence-line $"node: (stamp) the evidence of ($target) is INCOMPLETE: the Deployment was not read, so its pods are not known"
		return
	}
	let dep = $d.value
	let st = ($dep.status? | default {})
	evidence-line $"  deployment: replicas ($dep.spec?.replicas? | default '?'), updated ($st.updatedReplicas? | default 0), ready ($st.readyReplicas? | default 0), available ($st.availableReplicas? | default 0), unavailable ($st.unavailableReplicas? | default 0)"
	for c in ($st.conditions? | default []) { evidence-line $"  deployment condition: ($c.type)=($c.status) \(($c.reason? | default '')): (mask-message ($c.message? | default ''))" }
	let revision = (($dep.metadata?.annotations? | default {}) | get -o "deployment.kubernetes.io/revision" | default "")
	let labels = ($dep.spec?.selector?.matchLabels? | default {})
	if ($labels | is-empty) {
		evidence-line "  NOT READ: the pods: the Deployment has no matchLabels selector"
		$unread += 1
	} else {
		let sel = ($labels | items {|k, v| $"($k)=($v)" } | str join ",")
		# the new ReplicaSet is the one at the Deployment's revision: its pods are the ones the failed rollout made, and come first
		let rs = (evidence-answer --items (bounded-kubectl $deadline get replicasets -n $ns -l $sel -o json))
		let new_hash = if $rs.ok {
			try { $rs.value | get -o items | default [] | where {|r| $revision != "" and ((($r.metadata?.annotations? | default {}) | get -o "deployment.kubernetes.io/revision" | default "") == $revision) } | get -o 0 | default {} | get -o metadata.labels | default {} | get -o "pod-template-hash" | default "" } catch { "" }
		} else { "" }
		if not $rs.ok {
			evidence-line $"  NOT READ: the ReplicaSets \(-l ($sel)): ($rs.why); the pods follow newest first, the new ReplicaSet's not known"
			$unread += 1
		} else if $new_hash == "" {
			evidence-line "  NOT READ: the new ReplicaSet was not found among the Deployment's ReplicaSets; the pods follow newest first"
			$unread += 1
		}
		let nh = $new_hash
		let p = (evidence-answer --items (bounded-kubectl $deadline get pods -n $ns -l $sel -o json))
		if not $p.ok {
			evidence-line $"  NOT READ: the pods \(-l ($sel)): ($p.why)"
			$unread += 1
		} else {
			let all = ($p.value | get -o items | default [])
			let waiting = ($all | where {|x| ($x.status?.phase? | default "") != "Succeeded" and not (pod-ready $x) })
			let is_new = {|x| $nh != "" and ((($x.metadata?.labels? | default {}) | get -o "pod-template-hash" | default "") == $nh) }
			let fresh = ($waiting | where {|x| do $is_new $x } | sort-by {|x| $x.metadata.creationTimestamp? | default "" } --reverse)
			let older = ($waiting | where {|x| not (do $is_new $x) } | sort-by {|x| $x.metadata.creationTimestamp? | default "" } --reverse)
			let ordered = ($fresh | append $older)
			let of_new = if $nh != "" { $", ($fresh | length) of the new ReplicaSet" } else { "" }
			let capped = if ($waiting | length) > $evidence_pods { $", the first ($evidence_pods) follow: the new ReplicaSet's pods first, then the newest" } else { "" }
			evidence-line $"  pods: ($all | length), not ready: ($waiting | length)($of_new)($capped)"
			if ($all | is-empty) {
				evidence-line "  the Deployment has no pods"
			} else if ($waiting | is-empty) {
				evidence-line "  every pod of the Deployment is ready now: the failure is the Deployment's own (see its conditions above)"
			}
			if ($waiting | length) > $evidence_pods {
				$left += (($waiting | length) - $evidence_pods)
				evidence-line $"  (($waiting | length) - $evidence_pods) more pod\(s) that are not ready LEFT OUT by the limit"
			}
			for pod in ($ordered | first $evidence_pods) {
				let r = (try { pod-evidence $pod $ns $deadline (do $is_new $pod) ($nh != "") } catch {|e|
					evidence-line $"  pod ($pod.metadata?.name? | default '?'): NOT READ: its account stopped early: (mask-message $e.msg)"
					{unread: 1, left: 0, terms: [], containers: [], name: ($pod.metadata?.name? | default "")}
				})
				$unread += $r.unread
				$left += $r.left
				$described = ($described | append $r)
			}
		}
	}
	# the server: its load average is not read (the release has no login on it but the tunnel); what the metrics API answers is, where the release may ask
	if $ev.tenant {
		evidence-line "  server load: LEFT OUT: a tenant's release does not read the node's usage (its publisher has no right to)"
		$left += 1
	} else {
		let top = (bounded-kubectl $deadline top nodes --no-headers)
		if $top.exit_code == 0 {
			evidence-line "  server load: the load average is NOT READ (the release has no shell on the server); node usage by the metrics API (name, CPU, CPU%, memory, memory%):"
			for l in ($top.stdout | lines | where {|l| $l | str trim | is-not-empty }) { evidence-line $"    ($l)" }
		} else {
			evidence-line $"  server load: NOT READ: kubectl top nodes: (evidence-why $top)"
			$unread += 1
		}
	}
	# what the app wrote comes last, in a file, never in the output; with nowhere to keep it, it is not read at all
	if ($described | is-not-empty) {
		if $keep == "" {
			evidence-line "  container logs and termination messages: NOT KEPT, this release has nowhere lasting to write them (a tenant's release runs in a pod, or the folder is off), so they were not read"
			$left += 1
		} else {
			for pd in $described {
				for t in ($pd.terms? | default []) {
					let tm = (mask-child $t.text "message" $deadline)
					if $tm.ok { $file = ($file | append $"=== ($t.who) termination message\n($tm.text)") } else {
						evidence-line $"    termination message of ($t.who): NOT READ: ($tm.why)"
						$unread += 1
					}
				}
				if ($pd.containers | is-empty) { continue }
				evidence-line $"  logs of pod ($pd.name):"
				for c in $pd.containers {
					let cur = (bounded-kubectl $deadline logs $pd.name -n $ns -c $c.name $"--tail=($evidence_log_lines)" $"--limit-bytes=($evidence_log_bytes)")
					let got = (evidence-log $"container ($c.name) log \(current)" $cur $deadline)
					$unread += $got.unread
					if $got.text != "" { $file = ($file | append $"=== ($pd.name)/($c.name) log \(current)\n($got.text)") }
					if $c.restarts > 0 {
						let prev = (bounded-kubectl $deadline logs $pd.name -n $ns -c $c.name --previous $"--tail=($evidence_log_lines)" $"--limit-bytes=($evidence_log_bytes)")
						let gone = (evidence-log $"container ($c.name) log \(previous run)" $prev $deadline)
						$unread += $gone.unread
						if $gone.text != "" { $file = ($file | append $"=== ($pd.name)/($c.name) log \(previous run)\n($gone.text)") }
					} else {
						evidence-line $"    container ($c.name) log \(previous run): none, the container has not restarted"
					}
				}
			}
			if ($file | is-not-empty) {
				let name = $"pronto-evidence-($ns)-($target | str replace -a '/' '-')-(date now | format date '%Y%m%dT%H%M%S')-($nu.pid).log"
				let text = ($file | str join "\n")
				let w = (evidence-keep $keep $name $text ([(($deadline - (date now)) / 1sec) 2.0] | math max))
				if $w.ok {
					evidence-line $"  container logs and termination messages: ($text | lines | length) lines, masked, mode 0600, in ($keep | path join $name)"
				} else {
					evidence-line $"  container logs and termination messages: NOT KEPT, writing ($keep) failed: ($w.why)"
					$unread += 1
				}
			}
		}
	}
	if $unread == 0 and $left == 0 {
		evidence-line $"node: (stamp) the evidence of ($target) is complete: every part was read and none left out"
	} else {
		evidence-line $"node: (stamp) the evidence of ($target) is INCOMPLETE: ($unread) part\(s) NOT READ and ($left) item\(s) LEFT OUT by the limits, listed above"
	}
}

# One pod's account: its conditions, containers (state and last state) and recent events. The termination messages of its containers go to the returned `file` lines, and the
# containers whose logs are read after (`containers`: name and restarts). Answers {name, unread, left, file, containers}: the parts not read, the items the limits left out.
def pod-evidence [pod: record, ns: string, deadline: datetime, is_new: bool, known: bool]: nothing -> record {
	let name = $pod.metadata.name
	mut unread = 0
	mut left = 0
	mut terms = []
	mut containers = []
	let which = if not $known { "" } else if $is_new { " [new ReplicaSet]" } else { " [older ReplicaSet]" }
	let ending = if ($pod.metadata?.deletionTimestamp? | default null) != null { $" TERMINATING since ($pod.metadata.deletionTimestamp)" } else { "" }
	evidence-line $"  pod ($name)($which)($ending): phase ($pod.status?.phase? | default '?'), node ($pod.spec?.nodeName? | default 'none yet'), created ($pod.metadata.creationTimestamp? | default '?'), started ($pod.status?.startTime? | default 'never')"
	for c in ($pod.status?.conditions? | default []) {
		evidence-line $"    condition ($c.type)=($c.status)(if ($c.reason? | default '' | is-empty) { '' } else { ' (' + $c.reason + ')' }) since ($c.lastTransitionTime? | default '?')(if ($c.message? | default '' | is-empty) { '' } else { ': ' + (mask-message $c.message) })"
	}
	let statuses = (($pod.status?.initContainerStatuses? | default []) | each {|s| $s | insert kind init } | append (($pod.status?.containerStatuses? | default []) | each {|s| $s | insert kind main }))
	let names = (($pod.spec?.initContainers? | default [] | each {|c| {name: $c.name, kind: init} }) | append ($pod.spec?.containers? | default [] | each {|c| {name: $c.name, kind: main} }))
	if ($names | length) > $evidence_containers {
		$left += (($names | length) - $evidence_containers)
		evidence-line $"    only the first ($evidence_containers) of ($names | length) containers are shown: (($names | length) - $evidence_containers) LEFT OUT by the limit"
	}
	for c in ($names | first $evidence_containers) {
		let s = ($statuses | where name == $c.name | get -o 0)
		if $s == null {
			evidence-line $"    container ($c.name) \(($c.kind)): no status yet"
			$containers = ($containers | append {name: $c.name, restarts: 0})
		} else {
			evidence-line $"    container ($c.name) \(($c.kind)): ready ($s.ready? | default false), restarts ($s.restartCount? | default 0), image ($s.image? | default '?')"
			evidence-line $"      state: (evidence-state ($s.state? | default {}))"
			evidence-line $"      last state: (evidence-state ($s.lastState? | default {}))"
			for m in [(state-message ($s.state? | default {})) (state-message ($s.lastState? | default {}))] {
				if $m != "" { $terms = ($terms | append {who: $"($name)/($c.name)", text: $m}) }
			}
			$containers = ($containers | append {name: $c.name, restarts: ($s.restartCount? | default 0)})
		}
	}
	let ev = (evidence-answer --items (bounded-kubectl $deadline get events -n $ns --field-selector $"involvedObject.kind=Pod,involvedObject.name=($name)" -o json))
	if not $ev.ok {
		evidence-line $"    events: NOT READ: ($ev.why)"
		$unread += 1
	} else {
		let events = (try { $ev.value | get -o items | default [] | sort-by {|e| $e.lastTimestamp? | default ($e.eventTime? | default ($e | get -o metadata.creationTimestamp | default "")) } } catch { null })
		if $events == null {
			evidence-line "    events: NOT READ: the answer was not a list of events"
			$unread += 1
		} else if ($events | is-empty) {
			evidence-line "    events: none recorded"
		} else {
			let older = ([(($events | length) - $evidence_events) 0] | math max)
			$left += $older
			evidence-line $"    events \(the last ([($events | length) $evidence_events] | math min) of ($events | length)(if $older > 0 { ', ' + ($older | into string) + ' older LEFT OUT by the limit' } else { '' })):"
			for e in ($events | last $evidence_events) {
				evidence-line $"      ($e.lastTimestamp? | default ($e.eventTime? | default '?')) ($e.type? | default '') ($e.reason? | default '') x($e.count? | default 1): (mask-message ($e.message? | default ''))"
			}
		}
	}
	{name: $name, unread: $unread, left: $left, terms: $terms, containers: $containers}
}

# A log read: {unread: 1 when it was not read, text: its masked text for the file}. The output says only whether it was read and how long.
def evidence-log [label: string, r: record, deadline: datetime]: nothing -> record {
	if $r.exit_code != 0 {
		evidence-line $"    ($label): NOT READ: (evidence-why $r)"
		return {unread: 1, text: ""}
	}
	let lines = ($r.stdout | lines | where {|l| $l | str trim | is-not-empty })
	if ($lines | is-empty) { evidence-line $"    ($label): read, and empty"; return {unread: 0, text: ""} }
	let m = (mask-child ($lines | str join "\n") "log" $deadline)
	if not $m.ok {
		evidence-line $"    ($label): NOT READ: ($m.why)"
		return {unread: 1, text: ""}
	}
	evidence-line $"    ($label): ($lines | length) lines read \(their text is in the file named below)"
	{unread: 0, text: $m.text}
}

# `kubectl rollout status` of a Deployment (or a pod's workload) with the evidence of a failure printed first: the error is kubectl's own, as `kubectl-ok` makes it.
# `ev` is {keep, tenant} (`rollout-evidence`).
def rollout-wait [target: string, ns: string, seconds: int, ev: record] {
	try { kubectl-ok rollout status $target -n $ns $"--timeout=($seconds)s" } catch {|e|
		# its own try: nothing it does (a stderr that cannot be written to) may replace kubectl's error
		try { rollout-evidence $target $ns $e.msg $ev } catch { null }
		error make {msg: $e.msg}
	}
}

# A clock's CronJob of an earlier engine (PRONTO-3841), or null when there is none: {suspended, active} (the pokes running now). A failed read is an
# error, never "absent".
def clock-cronjob [name: string, namespace: string]: nothing -> any {
	let r = (^kubectl get cronjob.batch $name -n $namespace --ignore-not-found -o json | complete)
	if $r.exit_code != 0 { error make {msg: $"kubectl get cronjob.batch ($name): ($r.stderr | str trim)"} }
	if ($r.stdout | str trim | is-empty) { return null }
	let c = ($r.stdout | from json)
	{suspended: ($c.spec?.suspend? | default false), active: (($c.status?.active? | default []) | length)}
}

# The clocks, of these, that an earlier engine's CronJob still pokes for: {clock, suspended, desired, available}: the pod Deployment's replicas asked for and the
# pods available (0 for both when it does not exist yet). A pod counts as running only when it is available: one that never started is not a clock.
def clock-cronjobs [app: string, namespace: string, clocks: list<string>]: nothing -> list<record<clock: string, suspended: bool, desired: int, available: int>> {
	# a `for` loop, never `each`: an error raised inside `each` loses its text
	mut found = []
	for c in $clocks {
		let name = $"($app)-($c)-clock"
		let cj = try { clock-cronjob $name $namespace } catch {|e|
			error make {msg: $"the clock ($c): could not read cronjob/($name) before the release held it: ($e.msg); nothing was changed here, and the clock may not be running: read cronjob/($name) and deployment/($name)"}
		}
		if $cj == null { continue }
		let d = (^kubectl get deployment $name -n $namespace --ignore-not-found -o json | complete)
		if $d.exit_code != 0 { error make {msg: $"the clock ($c): could not read deployment/($name) before the release held it: ($d.stderr | str trim); nothing was changed here, and the clock may not be running: read cronjob/($name) and deployment/($name)"} }
		let dep = (if ($d.stdout | str trim | is-empty) { {} } else { $d.stdout | from json })
		$found = ($found | append {clock: $c, suspended: $cj.suspended, desired: ($dep | get -o spec.replicas | default (if ($dep | is-empty) { 0 } else { 1 })), available: ($dep | get -o status.availableReplicas | default 0)})
	}
	$found
}

# The release's Lease renewed before a write of the handover (an error when another release has the namespace, as everywhere else).
def clock-lease [namespace: string, lease: string] {
	if $lease != "" { nslease renew $namespace $lease }
}

# Before the release does anything that can stop it (right after the leftover quiesce is put back, ahead of `quiesce.when`, the dry run and every write): every clock held
# for a handover has its pod at 0 (scaled down first, retried as a revert's is, so the two are never up together) and its CronJob running, so that a release that
# stops early leaves the earlier clock. Every clock is tried; the failures are listed together at the end, with the clocks that may have none running. A clock whose
# scale-down fails keeps its CronJob as it is. The Lease being lost is not a failure of a clock: it stops the release at once.
def clock-hold [app: string, namespace: string, held: list<record>, lease: string] {
	mut failures = []
	mut none = []
	for c in $held {
		let name = $"($app)-($c.clock)-clock"
		let lost = (try { clock-lease $namespace $lease; "" } catch {|e| $e.msg })
		if $lost != "" {
			let so_far = if ($failures | is-empty) { "" } else { $"; clocks already failed before this: ($failures | str join '; ')" }
			error make {msg: $"the clock ($c.clock): ($lost)($so_far); no clock was changed from here on, read cronjob/($name) and deployment/($name) of each clock left"}
		}
		if $c.desired > 0 {
			mut down = {exit_code: 1, stderr: ""}
			for attempt in 1..3 {
				$down = (^kubectl scale $"deployment/($name)" -n $namespace --replicas=0 | complete)
				if $down.exit_code == 0 { break }
				sleep 2sec
			}
			if $down.exit_code != 0 {
				$failures = ($failures | append $"the clock ($c.clock): deployment/($name) could not be scaled down \(($down.stderr | str trim)\), so cronjob/($name) is left as it is \(suspended: ($c.suspended)\) and the pod may run")
				if $c.suspended and $c.available == 0 { $none = ($none | append $c.clock) }
				continue
			}
		}
		if $c.suspended {
			let resumed = (^kubectl patch cronjob.batch $name -n $namespace --type merge -p '{"spec":{"suspend":false}}' | complete)
			if $resumed.exit_code != 0 {
				$failures = ($failures | append $"the clock ($c.clock): deployment/($name) is at 0 and cronjob/($name) could not be resumed \(($resumed.stderr | str trim)\): resume it with kubectl -n ($namespace) patch cronjob.batch ($name) --type merge -p '{\"spec\":{\"suspend\":false}}'")
				$none = ($none | append $c.clock)
			}
		}
	}
	if ($failures | is-not-empty) {
		let tail = if ($none | is-not-empty) { $"; ($none | str join ', ') may have no clock running: scale its pod to 0 first, and only then resume its CronJob, or two clocks run" } else { "; the other clocks were put as they should be" }
		error make {msg: $"the clocks could not all be held before the release: ($failures | str join '; ')($tail)"}
	}
}

# The poke in flight, if any, is let finish (a Job's deadline is 60 s).
def clock-wait-idle [name: string, namespace: string] {
	let deadline = ((date now) + 70sec)
	loop {
		let cj = (clock-cronjob $name $namespace)
		if $cj == null or $cj.active == 0 { return }
		if (date now) > $deadline { error make {msg: $"a poke of cronjob/($name) is still running after 70 s"} }
		sleep 2sec
	}
}

# The handover of a clock from an earlier engine's CronJob to the Deployment, which the release holds at 0 until now (step 14b). Reversible until the CronJob is
# deleted: the CronJob is suspended, its poke in flight is let finish, the pod is scaled to 1 and waited for, and only then is the CronJob deleted. The Lease is
# renewed before every step and before the delete (an error, and nothing more written, when another release has the namespace). A step that fails puts the pod
# back to 0 (retried) and, only when that worked, the CronJob back to running, and the error says which clock runs; when the Lease is no longer ours nothing is
# reverted. A CronJob already gone (a `retire` named it) needs no suspend: the pod is scaled up and waited for. If the delete fails, the pod runs and the CronJob
# stays suspended: one clock.
def clock-handover [app: string, namespace: string, clock: string, rollout_seconds: int, lease: string, evidence: record] {
	let name = $"($app)-($clock)-clock"
	let pod = $"deployment/($name)"
	let present = try { (clock-cronjob $name $namespace) != null } catch {|e|
		error make {msg: $"the clock ($clock): could not read cronjob/($name) at the handover: ($e.msg); nothing was changed here, read cronjob/($name) and ($pod) before anything else"}
	}
	let up = [
		{what: "scale the pod to 1", run: {|| kubectl-ok scale $pod -n $namespace --replicas=1 }}
		{what: "wait for the pod", run: {|| rollout-wait $pod $namespace $rollout_seconds $evidence }}
	]
	let steps = if $present {
		[
			{what: "suspend the CronJob", run: {|| kubectl-ok patch cronjob.batch $name -n $namespace --type merge -p '{"spec":{"suspend":true}}' }}
			{what: "wait for its poke in flight", run: {|| clock-wait-idle $name $namespace }}
		] | append $up
	} else { $up }
	for step in $steps {
		try { clock-lease $namespace $lease; do $step.run } catch {|e|
			let verdict = if $lease == "" { "ours" } else { nslease verdict $namespace $lease }
			if $verdict != "ours" {
				error make {msg: $"the clock ($clock): could not ($step.what): ($e.msg); the release no longer holds the namespace \(($verdict)\), so nothing was put back: read cronjob/($name) \(suspend\) and ($pod) \(replicas\)"}
			}
			mut down = {exit_code: 1, stderr: ""}
			for attempt in 1..3 {
				$down = (^kubectl scale $pod -n $namespace --replicas=0 | complete)
				if $down.exit_code == 0 { break }
				sleep 2sec
			}
			if $down.exit_code != 0 {
				error make {msg: $"the clock ($clock): could not ($step.what): ($e.msg); the pod could not be scaled down \(($down.stderr | str trim)\), so cronjob/($name) was NOT resumed: it stays as it is \(suspended unless the suspend itself failed\) and the pod may run: read both"}
			}
			if not $present {
				error make {msg: $"the clock ($clock): could not ($step.what): ($e.msg); the pod ($pod) is at 0 again and the CronJob is gone: NO CLOCK RUNS until a release or `kubectl -n ($namespace) scale ($pod) --replicas=1`"}
			}
			let resumed = (^kubectl patch cronjob.batch $name -n $namespace --type merge -p '{"spec":{"suspend":false}}' | complete)
			let state = if $resumed.exit_code == 0 { $"the earlier clock, cronjob/($name), runs again and the pod ($pod) is at 0" } else { $"the pod ($pod) is at 0 but cronjob/($name) could not be resumed \(($resumed.stderr | str trim)\): NO CLOCK RUNS until it is resumed: kubectl -n ($namespace) patch cronjob.batch ($name) --type merge -p '{\"spec\":{\"suspend\":false}}'" }
			error make {msg: $"the clock ($clock): could not ($step.what): ($e.msg); ($state)"}
		}
	}
	clock-finish $app $namespace $clock $lease
}

# The CronJob of a clock whose pod runs is deleted (the last step of a handover, and all of a finished one). A failure leaves the pod running and the CronJob
# suspended: one clock.
def clock-finish [app: string, namespace: string, clock: string, lease: string] {
	let name = $"($app)-($clock)-clock"
	try { clock-lease $namespace $lease; kubectl-ok delete cronjob.batch $name -n $namespace --ignore-not-found } catch {|e|
		let verdict = if $lease == "" { "ours" } else { nslease verdict $namespace $lease }
		if $verdict != "ours" {
			error make {msg: $"the clock ($clock): ($e.msg); the release no longer holds the namespace \(($verdict)\), so nothing was changed here: read cronjob/($name) \(suspend\) and deployment/($name) \(replicas\) before deleting anything"}
		}
		error make {msg: $"the clock ($clock): the pod deployment/($name) runs, but cronjob/($name) could not be deleted \(it stays suspended, so one clock pokes\): ($e.msg); delete it by hand or release again"}
	}
}

# The way back of a clock (`clock.deployment` turned off again, PRONTO-1982): the clocks of these whose Deployment `<app>-<clock>-clock` is still there, from a release that had it on.
# Read before anything is written. A failed read stops the release.
def clock-deployments [app: string, namespace: string, clocks: list<string>]: nothing -> list<string> {
	mut found = []
	for c in $clocks {
		let name = $"($app)-($c)-clock"
		let d = (^kubectl get deployment $name -n $namespace --ignore-not-found -o json | complete)
		if $d.exit_code != 0 { error make {msg: $"the clock ($c): could not read deployment/($name) before the release: ($d.stderr | str trim); nothing was changed here, and the clock may not be running: read deployment/($name) and cronjob/($name)"} }
		if ($d.stdout | str trim | is-not-empty) { $found = ($found | append $c) }
	}
	$found
}

# The pods of a clock's Deployment are gone (a terminating pod still counts: it may still poke). Pods a Job made carry the same component label and are not the Deployment's: the
# finished one a CronJob keeps is left out by `!batch.kubernetes.io/job-name`. A failed read is asked again until the deadline.
def clock-wait-gone [name: string, namespace: string, clock: string] {
	let deadline = ((date now) + 70sec)
	mut last = ""
	loop {
		let r = (^kubectl get pods -n $namespace -l $"app.kubernetes.io/component=($clock)-clock,!batch.kubernetes.io/job-name" -o json | complete)
		if $r.exit_code == 0 {
			if (($r.stdout | from json | get -o items | default []) | length) == 0 { return }
			$last = $"a pod of deployment/($name) is still there"
		} else {
			$last = $"kubectl get pods of ($name): ($r.stderr | str trim)"
		}
		if (date now) > $deadline { error make {msg: $"the wait for the pods of deployment/($name) to end failed: ($last) after 70 s"} }
		sleep 2sec
	}
}

const quiesced_annotation = "pronto.dev/quiesced-replicas"

# What the way back of a clock found, read from the cluster: its CronJob (null when there is none: {suspended}) and its Deployment (null when there is none: {desired, available}).
# A failed read is an error.
def clock-back-read [name: string, namespace: string]: nothing -> record {
	let cj = (clock-cronjob $name $namespace)
	let d = (^kubectl get deployment $name -n $namespace --ignore-not-found -o json | complete)
	if $d.exit_code != 0 { error make {msg: $"kubectl get deployment ($name): ($d.stderr | str trim)"} }
	let dep = if ($d.stdout | str trim | is-empty) { null } else { $d.stdout | from json | {desired: ($in | get -o spec.replicas | default 1), available: ($in | get -o status.availableReplicas | default 0)} }
	{cronjob: $cj, deployment: $dep}
}

# clock-back-read, asked again when it fails (five reads, 3 s apart, as the Lease's is): {read} or {err}.
def clock-back-read-retry [name: string, namespace: string]: nothing -> record {
	mut err = ""
	for attempt in 1..5 {
		let r = (try { {read: (clock-back-read $name $namespace)} } catch {|e| {err: $e.msg} })
		if ($r | get -o read) != null { return $r }
		$err = $r.err
		if $attempt < 5 { sleep 3sec }
	}
	{err: $err}
}

# What was read of a Deployment, in words: it asks for N replicas and M are available.
def clock-asks [dep: any]: nothing -> string {
	if $dep == null { "no Deployment is left" } else { $"the Deployment asks for ($dep.desired), ($dep.available) available" }
}

# The pods of a clock's Deployment that are left now, or null when they could not be read.
def clock-pods-left [name: string, namespace: string, clock: string]: nothing -> any {
	let r = (^kubectl get pods -n $namespace -l $"app.kubernetes.io/component=($clock)-clock,!batch.kubernetes.io/job-name" -o json | complete)
	if $r.exit_code != 0 { return null }
	$r.stdout | from json | get -o items | default [] | length
}

# The pod of a clock put back to 1 after a step of the way back failed, and what is known of the clock. Only while the Lease is ours (read, and asked again when the read fails), and only
# when the CronJob is confirmed absent or suspended: a CronJob that runs is the one clock, and the pod is left as it is. {state, why}, `why` what was read:
# `up` (the Deployment asks for 1 or more and no CronJob runs), `runs` (the CronJob runs and the Deployment asks for 0 or is gone), `both` (the CronJob runs and the Deployment asks for 1
# or more: both may poke), `nocron` (no CronJob runs and the pod was scaled back to 0 here), `taken` (another release holds the Lease, or it is gone), `leaseunknown` (the Lease could not
# be read), `unknown` (the objects could not be read, or the Deployment is gone with no CronJob running), `askedunread` (a scale was asked for here and the result could not be read),
# `failed` (the CronJob is absent or suspended and the Deployment still asks for 0 after three tries). A scale-up that lands and reports a failure is found by reading the Deployment again.
# A CronJob found running after this function scaled the pod up is the one clock: the Lease is asked again, the pod is scaled back to 0, and the state is chosen from what is read after.
def clock-pod-back [name: string, namespace: string, lease: string]: nothing -> record<state: string, why: string> {
	let pod = $"deployment/($name)"
	let verdict = if $lease == "" { "ours" } else { nslease verdict $namespace $lease }
	if $verdict == "taken" { return {state: "taken", why: "another release holds the namespace, or its Lease is gone, so this release put nothing back"} }
	if $verdict != "ours" { return {state: "leaseunknown", why: "the Lease could not be read, so nothing was put back and whether the last write of the way back landed is not known"} }
	mut now = (clock-back-read-retry $name $namespace)
	if ($now | get -o err) != null { return {state: "unknown", why: $"could not read the clock: ($now.err)"} }
	mut read = $now.read
	if $read.cronjob != null and not $read.cronjob.suspended {
		let both = $read.deployment != null and $read.deployment.desired > 0
		return {state: (if $both { "both" } else { "runs" }), why: $"cronjob/($name) runs, (clock-asks $read.deployment)"}
	}
	if $read.deployment == null { return {state: "unknown", why: $"deployment/($name) is gone and cronjob/($name) is (if $read.cronjob == null { 'absent' } else { 'suspended' })"} }
	if $read.deployment.desired > 0 { return {state: "up", why: $"(clock-asks $read.deployment), (clock-no-cron $read.cronjob)"} }
	mut why = ""
	for attempt in 1..3 {
		let up = (^kubectl scale $pod -n $namespace --replicas=1 | complete)
		if $up.exit_code != 0 { $why = ($up.stderr | str trim) }
		$now = (clock-back-read-retry $name $namespace)
		if ($now | get -o err) != null { return {state: "askedunread", why: $"a scale to 1 was asked for and its result was not read: ($now.err)"} }
		$read = $now.read
		if $read.cronjob != null and not $read.cronjob.suspended {
			# the CronJob runs after all (resumed by a hand, an apply that landed late): it is the one clock, so the pod goes back to 0, if the Lease is still ours
			let asked = $"cronjob/($name) runs after the pod was asked for 1, (clock-asks $read.deployment)"
			let again = if $lease == "" { "ours" } else { nslease verdict $namespace $lease }
			if $again != "ours" { return {state: (if $again == "taken" { "taken" } else { "leaseunknown" }), why: $"($asked); the Lease is no longer known to be ours, so the pod was left as it is and both may poke"} }
			let down = (^kubectl scale $pod -n $namespace --replicas=0 | complete)
			let after = (clock-back-read-retry $name $namespace)
			if ($after | get -o err) != null { return {state: "askedunread", why: $"($asked); a scale to 0 was asked for and its result was not read: ($after.err)"} }
			let cj = $after.read.cronjob
			let dep = $after.read.deployment
			let said = $"($asked); then a scale to 0 was asked for(if $down.exit_code != 0 { ' and failed: ' + ($down.stderr | str trim) } else { '' }) and (clock-asks $dep)"
			if $cj != null and not $cj.suspended {
				return {state: (if $dep != null and $dep.desired > 0 { "both" } else { "runs" }), why: $said}
			}
			if $dep != null and $dep.desired > 0 { return {state: "up", why: $said} }
			return {state: "nocron", why: $"($said), (clock-no-cron $cj)"}
		}
		if $read.deployment != null and $read.deployment.desired > 0 { return {state: "up", why: $"(clock-asks $read.deployment), (clock-no-cron $read.cronjob)"} }
		sleep 2sec
	}
	{state: "failed", why: $"(clock-asks $read.deployment), (clock-no-cron $read.cronjob), after three scale-ups asked for(if $why != '' { '; a scale-up failed: ' + $why } else { '' })"}
}

# What the CronJob read, in words, when it is not running.
def clock-no-cron [cj: any]: nothing -> string {
	if $cj == null { "no CronJob exists" } else { "the CronJob is suspended" }
}

# What a state of clock-pod-back says, for an error. `old` is true when the pods of the Deployment were not seen gone (the wait failed or was not reached), so a pod may still be stopping.
def clock-back-said [back: record, name: string, namespace: string, clock: string, old: bool]: nothing -> string {
	let pod = $"deployment/($name)"
	let scale = $"kubectl -n ($namespace) scale ($pod) --replicas=1"
	match $back.state {
		"up" => $"($back.why)(if $old { '; a pod of it may still be running or stopping' } else { '' }): read ($pod) and its pods; a release again repeats the way back"
		"runs" => $"($back.why)(if $old { '; whether a pod of it still pokes beside the CronJob is not known' } else { '' }): read both"
		"both" => $"($back.why): both the CronJob and the pod may poke: read both, and scale the pod to 0 \(kubectl -n ($namespace) scale ($pod) --replicas=0\)"
		"nocron" => $"($back.why): no CronJob runs and the pod is at 0, so no clock runs unless a pod that was stopping still pokes: ($scale), or a release again applies the CronJob"
		"failed" => (
			match (clock-pods-left $name $namespace $clock) {
				0 => $"($back.why): NO CLOCK RUNS: a release again applies the CronJob, or ($scale)"
				null => $"($back.why); the pods could not be read, so an old pod may still run: read the pods; a release again applies the CronJob, or ($scale)"
				_ => $"($back.why); a pod of it is still there and may poke: read the pods; a release again applies the CronJob, or ($scale)"
			}
		)
		"askedunread" => $"($back.why): read cronjob/($name) and ($pod) \(replicas\) before touching either"
		"taken" => $"($back.why): read cronjob/($name) \(suspend\) and ($pod) \(replicas\)"
		"leaseunknown" => $"($back.why): read cronjob/($name) \(suspend\) and ($pod) \(replicas\)"
		_ => $"the state is unknown \(($back.why)\) and nothing was put back: read cronjob/($name) and ($pod) \(replicas\) before touching either"
	}
}

# The way back of a clock (`clock.deployment` turned off while its Deployment is still there), the part before the CronJob: the Deployment's quiesce annotation is dropped (so no
# `--unquiesce` brings the pod back), its pod is taken to 0 and waited for to be gone, and its CronJob is applied, running and never suspended. From that apply on exactly one clock
# runs, whatever fails later, and the Deployment at 0 is only deleted at 14b (clock-drop). A step that fails before the apply puts the pod back (clock-pod-back) and says what was read.
def clock-back-start [app: string, namespace: string, clock: string, cronjob: any, lease: string] {
	let name = $"($app)-($clock)-clock"
	let pod = $"deployment/($name)"
	if $cronjob == null { error make {msg: $"the clock ($clock): the render has no CronJob ($name) to take the place of ($pod)"} }
	let down = try {
		clock-lease $namespace $lease
		kubectl-ok patch deployment $name -n $namespace --type merge -p ({metadata: {annotations: {($quiesced_annotation): null}}} | to json --raw)
		kubectl-ok scale $pod -n $namespace --replicas=0
		clock-wait-gone $name $namespace $clock
		{err: null, gone: true}
	} catch {|e| {err: $e.msg, gone: false} }
	let applied = if $down.err == null {
		try { clock-lease $namespace $lease; apply-objects [$cronjob] $namespace; {err: null} } catch {|e| {err: $e.msg} }
	} else { $down }
	if $applied.err != null {
		let back = (clock-pod-back $name $namespace $lease)
		error make {msg: $"the clock ($clock): could not hand ($pod) back to its CronJob: ($applied.err); (clock-back-said $back $name $namespace $clock (not $down.gone))"}
	}
}

# The Deployment of a clock that went back to its CronJob is deleted (14b), after every rollout and check, and only when its CronJob is read (five reads, as the Lease's) and found running: a
# CronJob that a `retire` entry or a hand took away, or that is suspended, would leave no clock. Then the pod is put back by clock-pod-back and the error says what was read. The Lease is
# asked before an error that tells someone to act.
def clock-drop [app: string, namespace: string, clock: string, lease: string] {
	let name = $"($app)-($clock)-clock"
	let now = (clock-back-read-retry $name $namespace)
	if ($now | get -o err) != null {
		error make {msg: $"the clock ($clock): cronjob/($name) and deployment/($name) could not be read \(($now.err)\), so the Deployment was not deleted: read both; a release again repeats the delete"}
	}
	let cj = $now.read.cronjob
	if $cj == null or $cj.suspended {
		let back = (clock-pod-back $name $namespace $lease)
		let said = match $back.state {
			"runs" => $"cronjob/($name) is running now \(($back.why)\) and the Deployment was left in place; a release again deletes it"
			_ => $"cronjob/($name) (if $cj == null { 'was absent' } else { 'was suspended' }) when first read, so deployment/($name) was not deleted; (clock-back-said $back $name $namespace $clock false)"
		}
		error make {msg: $"the clock ($clock): ($said)"}
	}
	let asks = (clock-asks $now.read.deployment)
	try { clock-lease $namespace $lease; kubectl-ok delete deployment.apps $name -n $namespace --ignore-not-found } catch {|e|
		let verdict = if $lease == "" { "ours" } else { nslease verdict $namespace $lease }
		if $verdict == "taken" {
			error make {msg: $"the clock ($clock): deployment/($name) could not be deleted: ($e.msg); the release no longer holds the namespace, so another release may own it now: read it before deleting anything"}
		}
		if $verdict == "unknown" {
			error make {msg: $"the clock ($clock): deployment/($name) could not be deleted: ($e.msg); the Lease could not be read, so whether the delete landed is not known: read deployment/($name) \(read before: ($asks); cronjob/($name) runs\)"}
		}
		error make {msg: $"the clock ($clock): cronjob/($name) runs, but deployment/($name) could not be deleted: ($e.msg) \(read before: ($asks)\); a release again deletes it"}
	}
}

# Objects as one List, which `kubectl apply -f -` takes.
def as-list [objects: list]: nothing -> string {
	{apiVersion: "v1", kind: "List", items: $objects} | to json
}

# The objects applied, always server-side and forced as pronto-release (PRONTO-2624): one field manager for every object, so a release never
# flips an object between client-side and server-side apply, and takes the fields of one another manager (the old fork's engine, a hand's apply) set.
# `--adopt` is about a namespace's ownership alone (check-ownership), never about how objects are written.
def apply-objects [objects: list, namespace: string = ""] {
	recreate-strategies $objects $namespace
	as-list $objects | kubectl-ok apply --server-side --force-conflicts --field-manager=pronto-release -f -
}

# The rendered Deployments whose strategy is Recreate and whose node object still carries `rollingUpdate` (an older apply's, client-side, which a
# forced server-side apply leaves, as it is not this manager's): the apiserver refuses the apply, "rollingUpdate may not be specified when type is
# Recreate" (an app's metrics export). Each answers {name, namespace}; a failed read stops here, as a missing object is no migration.
export def recreate-migrations [objects: list, default_namespace: string]: nothing -> list {
	$objects | where {|o| $o.kind? == "Deployment" and ($o | get -o spec.strategy.type) == "Recreate" } | each {|o|
		let ns = ($o.metadata.namespace? | default $default_namespace)
		if ($ns | is-empty) { error make {msg: $"deployment/($o.metadata.name) names no namespace and none was given: its strategy cannot be read"} }
		let r = (^kubectl get deployment $o.metadata.name -n $ns --ignore-not-found -o json | complete)
		if $r.exit_code != 0 { error make {msg: $"reading deployment/($o.metadata.name) in ($ns) failed: ($r.stderr | str trim)"} }
		if ($r.stdout | str trim | is-empty) { null } else if (($r.stdout | from json | get -o spec.strategy.rollingUpdate) != null) { {name: $o.metadata.name, namespace: $ns} } else { null }
	} | compact
}

# The JSON patch that makes a node Deployment's strategy Recreate alone: one request, so the object is never left with a type and a rollingUpdate
# that disagree. The pod template is untouched, so nothing rolls.
export def recreate-patch []: nothing -> string {
	[{op: "replace", path: "/spec/strategy", value: {type: "Recreate"}}] | to json --raw
}

# Each migration patched (or, `--dry`, asked of the server), before the objects are applied.
def recreate-strategies [objects: list, namespace: string, --dry] {
	let flags = if $dry { ["--dry-run=server"] } else { [] }
	for m in (recreate-migrations $objects $namespace) {
		print $"node: (stamp) deployment/($m.name): strategy Recreate without the rollingUpdate an older apply left(if $dry { ' (server dry run)' } else { '' })"
		kubectl-ok patch deployment $m.name -n $m.namespace --type=json -p (recreate-patch) ...$flags
	}
}

# A generator-backed ExternalSecret (a dataFrom entry that draws a generator) or a Password generator: what the external-secrets controller draws a
# password from. Applied again with a different label, annotation or manager, ESO 0.10.5 draws a new password (PRONTO-2624, the 2026-12-03 sign-in outage),
# so these are created once and never sent again.
def generator-backed [o: record]: nothing -> bool {
	match ($o.kind? | default "") {
		"Password" => true
		"ExternalSecret" => ($o | get -o spec.dataFrom | default [] | any {|e| ($e | get -o sourceRef.generatorRef) != null })
		_ => false
	}
}

def generated-resource [o: record]: nothing -> string {
	if $o.kind == "Password" { "password.generators.external-secrets.io" } else { "externalsecret.external-secrets.io" }
}

# The objects split by what the node holds (PRONTO-2624): `rest` is applied as ever; of the generator-backed ones, `fresh` are missing on the node
# (created) and `held` exist there (`live` is the node's object): never applied, never dry-run applied. A tenant's publisher reads and creates them in its namespace.
export def split-generated [objects: list, namespace: string, --no-namespace]: nothing -> record {
	let generated = ($objects | where {|o| generator-backed $o })
	let rest = ($objects | where {|o| not (generator-backed $o) })
	mut fresh = []
	mut held = []
	for o in $generated {
		let ns = ($o.metadata.namespace? | default $namespace)
		let live = if not $no_namespace {
			let r = (^kubectl get (generated-resource $o) $o.metadata.name -n $ns --ignore-not-found -o json | complete)
			if $r.exit_code != 0 { error make {msg: $"reading ($o.kind)/($o.metadata.name) in ($ns) failed, so the release cannot tell whether it exists: ($r.stderr | str trim)"} }
			if ($r.stdout | str trim | is-empty) { null } else { $r.stdout | from json }
		} else { null }
		if $live == null { $fresh = ($fresh | append $o) } else { $held = ($held | append {object: $o, live: $live}) }
	}
	# Passwords first: the ExternalSecret that draws one is created after it
	{rest: $rest, fresh: ($fresh | sort-by {|o| if $o.kind == "Password" { 0 } else { 1 } }), held: $held}
}

# Whether everything `want` (the render) says, `have` (the node's object) says too: the node adds defaults the render never names, so extra keys there are no drift.
def holds [want: any, have: any]: nothing -> bool {
	let t = ($want | describe | split row "<" | first)
	match $t {
		"record" => { if ($have | describe | split row "<" | first) != "record" { return false }; $want | columns | all {|k| ($have | get -o $k) != null and (holds ($want | get $k) ($have | get $k)) } }
		"list" | "table" => { if not (($have | describe | split row "<" | first) in ["list" "table"]) or ($have | length) != ($want | length) { return false }; $want | zip $have | all {|p| holds $p.0 $p.1 } }
		_ => ($want == $have)
	}
}

# Where a held object's render differs from the node's, said and never applied. Compared here, never asked of the server: nothing that
# names a held object is sent to it at all, not even as a dry run.
def held-drift [held: record]: nothing -> list<string> {
	let o = $held.object
	[{p: "spec", w: ($o.spec? | default {}), h: ($held.live.spec? | default {})}
	 {p: "metadata.labels", w: ($o.metadata.labels? | default {}), h: ($held.live.metadata?.labels? | default {})}
	 {p: "metadata.annotations", w: ($o.metadata.annotations? | default {}), h: ($held.live.metadata?.annotations? | default {})}]
	| where {|c| not (holds $c.w $c.h) } | get p
}

def report-held [held: list, namespace: string] {
	for h in $held {
		let o = $h.object
		let drift = (held-drift $h)
		if ($drift | is-empty) {
			print $"node: (stamp) ($o.kind)/($o.metadata.name) exists: created once, not applied"
		} else {
			print $"node: (stamp) ($o.kind)/($o.metadata.name) exists and the render differs in ($drift | str join ', '): created once, not applied; delete it to draw it again"
		}
	}
}

# Creates what the node lacks, as pronto-release.
def create-fresh [objects: list, --dry] {
	if ($objects | is-empty) { return }
	let flags = if $dry { ["--dry-run=server"] } else { [] }
	print $"node: (stamp) creating ($objects | each {|o| $'($o.kind)/($o.metadata.name)' } | str join ', ')(if $dry { ' (server dry run)' } else { '' })"
	as-list $objects | kubectl-ok create --field-manager=pronto-release ...$flags -f -
}

# The rendered objects of a release's step 6: what is held is left alone, what is missing is created (first, as upstream's render orders them), the rest applied.
def apply-rendered [objects: list, namespace: string] {
	let s = (split-generated $objects $namespace)
	create-fresh $s.fresh
	apply-objects $s.rest $namespace
}

def of-kind [objects: list, kind: string]: nothing -> list { $objects | where kind == $kind }

# The PriorityClass a preview's pods run under (Release.previewYield): below every other pod's, and never preempting one (a preview that yields evicts nothing).
export def preview-priority-class [yield: record]: nothing -> record {
	{apiVersion: "scheduling.k8s.io/v1", kind: "PriorityClass", metadata: {name: $yield.priorityClass, labels: {"app.kubernetes.io/managed-by": "pronto-release"}}, value: $yield.priority, globalDefault: false, preemptionPolicy: "Never", description: "A release preview: it yields to production's pods (Release.previewYield)"}
}

# --- 1. preflight ---

# The image tag that states an operator's version, `v` dropped.
def image-version [image: string]: nothing -> string {
	$image | split row "@" | first | split row ":" | last | str replace -r "^v" ""
}

# A storage quantity in bytes (`10Gi`, `10240Mi`, `10G`, a plain number), or null where it is not one this reads: two spellings of one size compare equal.
export def quantity-bytes [q: string]: nothing -> any {
	let m = ($q | parse --regex '^(?<n>[0-9]+(?:\.[0-9]+)?)(?<u>Ki|Mi|Gi|Ti|Pi|Ei|k|M|G|T|P|E)?$')
	if ($m | is-empty) { return null }
	let unit = {Ki: (2 ** 10), Mi: (2 ** 20), Gi: (2 ** 30), Ti: (2 ** 40), Pi: (2 ** 50), Ei: (2 ** 60), k: 1000, M: 1000000, G: 1000000000, T: 1000000000000, P: 1000000000000000, E: 1000000000000000000}
	let u = ($m.0.u | default "")
	(($m.0.n | into float) * (if $u == "" { 1 } else { $unit | get $u })) | math round | into int
}

# A render's volume claim whose live one asks for another size: refused, naming both, with nothing written (a claim is bound for good, and the node's local-path storage cannot resize it).
# One the namespace lacks is created at its size. The sizes are compared as quantities, so `10240Mi` is `10Gi`. Reads only.
export def check-volume-sizes [objects: list, namespace: string] {
	let wrong = (of-kind $objects PersistentVolumeClaim | each {|o|
		let at = ($o.metadata.namespace? | default $namespace)
		let live = (^kubectl get $"persistentvolumeclaim/($o.metadata.name)" -n $at --ignore-not-found -o json | complete)
		if $live.exit_code != 0 { error make {msg: $"reading the volume claim ($o.metadata.name) failed, so its size is unknown: ($live.stderr | str trim)"} }
		if ($live.stdout | str trim | is-not-empty) {
			let have = ($live.stdout | from json | get -o spec.resources.requests.storage | default "")
			let want = ($o.spec.resources.requests.storage? | default "")
			let same = if $have == $want { true } else {
				let hb = (quantity-bytes $have)
				$hb != null and $hb == (quantity-bytes $want)
			}
			if not $same { $"($o.metadata.name): the node holds ($have), the render asks for ($want)" }
		}
	} | compact)
	if ($wrong | is-not-empty) { error make {msg: $"a volume claim cannot be resized by a release: ($wrong | str join '; '). Keep its size, or move the data and delete the claim first"} }
}

# The operators running on the node must be the versions the schema was written for (#Operators):
# a mismatch refuses before any write. Reads only.
export def check-operators [node: record] {
	let wrong = ($operator_pods | each {|o|
		let want = ($node.operators | get $o.operator)
		let d = (kubectl-json get deployment $o.deployment -n $o.namespace)
		let have = (image-version ($d.spec.template.spec.containers | first | get image))
		if $have != $want { $"($o.operator): the node runs ($have), the engine's schema is written for ($want)" }
	} | compact)
	if ($wrong | is-not-empty) { error make {msg: $"operator versions differ from #Operators:\n($wrong | str join "\n")\nbumping one is a change of the engine's pin: node/engine/schema/node.cue"} }
	kubectl-ok get crd ...$crds -o name
	if ($node.backups? | default null) != null { kubectl-ok get crd objectstores.barmancloud.cnpg.io -o name }
	let bundle = (kubectl-json get crd gateways.gateway.networking.k8s.io | get metadata.annotations."gateway.networking.k8s.io/bundle-version"? | default "" | str replace -r "^v" "")
	if $bundle != $node.operators.gatewayAPI { error make {msg: $"the node's Gateway API CRDs are ($bundle), the engine's schema is written for ($node.operators.gatewayAPI)"} }
	let gc = (kubectl-json get gatewayclass $node.environment.gatewayClassName)
	let accepted = ($gc.status?.conditions? | default [] | any {|c| $c.type == "Accepted" and $c.status == "True" })
	if not $accepted { error make {msg: $"GatewayClass ($node.environment.gatewayClassName) is not Accepted"} }
}

# Why this release refuses before anything is built or written.
export def refuse [app_info: record, node: record, meta: record, compose: record, has_render: bool] {
	if $node.name != $app_info.name { error make {msg: $"the app's folder is ($app_info.name), but its Node is named ($node.name)"} }
	if $meta.name != $node.name { error make {msg: $"App.name is ($meta.name), but Node.name is ($node.name)"} }
	# From upstream 1.29 App.namespace is App.name, whatever the Node's (a preview's or a tenant's): the engine moves upstream's objects to Node.namespace (node.cue's #Manifests).
	if $meta.namespace != $node.namespace and $meta.namespace != $meta.name { error make {msg: $"App.namespace is ($meta.namespace), but Node.namespace is ($node.namespace): set it to Node.namespace, or leave it to App.name"} }
	if $meta.type != "pronto" { error make {msg: $"Only Pronto applications are supported for k8s release: ($app_info.name)"} }
	if ($node.preview | is-not-empty) and $node.namespace == $node.name { error make {msg: $"the preview ($node.preview) would release into the production namespace ($node.name)"} }
	# From upstream 1.32 verify@k8s probes the k8s deployment's own `domain` (config.json), not meta.domain, so a release (the operator's production one) serves the host that deployment names: Node.host,
	# which is hosts.production there. A tenant's release (Studio Publish) runs no verify@k8s, but its host is the one its game's domain must name too; a preview is verified elsewhere and is not held to it.
	if ($node.preview | is-empty) {
		let domain = (runtime deployment-domain $app_info.dir)
		let served = ($node.host? | default "")
		if ($domain | is-not-empty) and ($served | is-not-empty) and $domain != $served {
			error make {msg: $"the k8s deployment's domain in config.json is ($domain), but the release is served at ($served), Node.host: verify@k8s probes the deployment's domain, so a release served at one and verified at the other proves nothing; make them equal"}
		}
	}
	let refused = (render refusals $compose)
	if ($refused | is-not-empty) { error make {msg: $"($app_info.cue_path): ($refused | str join '; ')"} }
	# The caddy image proxies its SSR routes to `render` whenever the app builds one.
	let compose_render = ("render" in ($compose.services | columns))
	if $compose_render != $has_render {
		error make {msg: $"($app_info.cue_path): render.enabled is ($has_render) but the app's compose project (if $compose_render { 'defines' } else { 'lacks' }) a render service"}
	}
}

# What the program refuses to every release (the app's facts, `releaseRefusals`: upstream's `release-refusals`). An older generate writes no such field: nothing is refused.
export def check-release-refusals [facts: record] {
	let refused = ($facts.releaseRefusals? | default [])
	if ($refused | is-not-empty) { error make {msg: ($refused | str join "\n")} }
	# Realm subdomains need a listener and certificate per realm, which the node engine does not render or release yet.
	if ($facts.realms? | default [] | is-not-empty) { error make {msg: "the node engine does not release realm subdomains yet: the program declares realms"} }
}

# --- 5. secrets ---

# The key file of a job that cannot read the login Keychain (a cd runner's launchd job: a fresh security session where it is locked,
# PRONTO-2540): the file PRONTO_CD_AGE_KEY_FILE names, and only when that is set (there is no default path, so another account's job
# cannot plant one that blocks a Keychain release). null when unset. It must be a regular file (not a link), owned by the user running
# the engine, mode rw------- or r--------, with no ACL, in a directory that user owns and that neither group nor others can write (a
# writable directory lets a rename swap the file between this check and the read). Anything else is refused, naming the file and the
# problem, never its content.
def age-key-file []: nothing -> any {
	let named = ($env.PRONTO_CD_AGE_KEY_FILE? | default "")
	if ($named | is-empty) { return null }
	# a relative path is made absolute first (its folder is then the one checked), without following a link in it
	let f = ($named | path expand --no-symlink)
	let me = (^id -un | str trim)
	if not ($f | path exists) and not (($f | path type) == "symlink") { error make {msg: $"PRONTO_CD_AGE_KEY_FILE names ($f), which does not exist"} }
	let st = (ls --long --directory --full-paths $f | first)
	if $st.type != "file" { error make {msg: $"the age key file ($f) is a ($st.type), not a regular file"} }
	if $st.user != $me { error make {msg: $"the age key file ($f) is owned by ($st.user), not by this user"} }
	if $st.mode not-in ["rw-------", "r--------"] { error make {msg: $"the age key file ($f) has mode ($st.mode); only its owner may read it \(chmod 600\)"} }
	let dir = ($f | path dirname)
	let dst = (ls --long --directory --full-paths $dir | first)
	if $dst.user != $me { error make {msg: $"the age key file's folder ($dir) is owned by ($dst.user), not by this user"} }
	if (($dst.mode | split chars | get 4) == "w") or (($dst.mode | split chars | get 7) == "w") { error make {msg: $"the age key file's folder ($dir) is writable by its group or others"} }
	# An ACL shows as an extra line of BSD `ls -led` (macOS: the cd runners are Macs; GNU ls has no -e, so elsewhere this refuses the file).
	if $nu.os-info.name == "macos" {
		if (^ls -led $f | lines | length) > 1 { error make {msg: $"the age key file ($f) has an ACL"} }
		if (^ls -led $dir | lines | length) > 1 { error make {msg: $"the age key file's folder ($dir) has an ACL"} }
	}
	let key = (open --raw $f | str trim)
	if not ($key =~ '(?m)^AGE-SECRET-KEY-') { error make {msg: $"the age key file ($f) holds no age secret key"} }
	$key
}

# The age key SOPS decrypts with: the environment's, else the cd key file's (when PRONTO_CD_AGE_KEY_FILE names one), else the Mac's Keychain. The value only ever goes into the
# environment of the one `sops` that decrypts (decrypt-secrets), never of the engine itself or anything else it runs.
def age-key []: nothing -> string {
	if ($env.SOPS_AGE_KEY? | is-not-empty) { return $env.SOPS_AGE_KEY }
	let file_key = (age-key-file)
	if $file_key != null { return $file_key }
	# Either identity may be absent during migration. Only exit 44 means absent, never a locked Keychain.
	let keys = ([pronto-sops-age pronto-sops-age-pq] | each {|service|
		let key = (do { ^security find-generic-password -s $service -w } | complete)
		if $key.exit_code == 44 { return null }
		if $key.exit_code != 0 { error make {msg: $"cannot read the Keychain item ($service) \(security exit ($key.exit_code): ($key.stderr | str trim)\)"} }
		$key.stdout | str trim
	})
	if ($keys | is-empty) { error make {msg: "neither pronto-sops-age nor pronto-sops-age-pq found in Keychain (security exit 44) and no SOPS_AGE_KEY is set"} }
	$keys | str join "\n"
}

# The SOPS file's Secrets, in memory, each in `namespace` (a preview's is not production's).
export def decrypt-secrets [file: string, namespace: string, --without: list<string> = []]: nothing -> list {
	let r = (with-env {SOPS_AGE_KEY: (age-key)} { ^sops -d $file | complete })
	if $r.exit_code != 0 { error make {msg: $"sops -d ($file): ($r.stderr | str trim)"} }
	$r.stdout | split row --regex '(?m)^---\s*$' | where {|d| $d | str trim | is-not-empty }
		| each {|d| $d | from yaml }
		| where {|d| $d.kind? == "Secret" and ($d.metadata.name not-in $without) }
		| each {|d| $d | upsert metadata.namespace $namespace }
}

# The file the app's secrets are in, or null. A preview reads its own `secrets.<preview>.enc.yaml` and nothing else (PRONTO-2271):
# it refuses any `Node.secrets` (production's setting), a preview whose own file is production's (`--preview metal`) or the file production reads
# (`Node.secrets`, or its default, even through a link), and a file that is a link (out of the app's folder or inside it), all before sops runs. A guard against accidents:
# one age key decrypts every file.
def secrets-file [app_info: record, node: record]: nothing -> any {
	let app_dir = $app_info.dir
	let preview = ($node.preview? | default "")
	if ($preview | is-empty) {
		let f = ($app_dir | path join ($node.secrets? | default "secrets.metal.enc.yaml"))
		return (if ($f | path exists) { $f } else if ($node.secrets? | is-not-empty) { error make {msg: $"Node.secrets names ($node.secrets), which is not in ($app_dir)"} } else { null })
	}
	let own = $"secrets.($preview).enc.yaml"
	if ($node.secrets? | is-not-empty) {
		error make {msg: $"the preview ($preview) reads only ($own): Node.secrets is production's setting and a preview never decrypts another release's file"}
	}
	if $own == "secrets.metal.enc.yaml" {
		error make {msg: $"the preview ($preview) would read ($own), production's SOPS file: name the preview otherwise"}
	}
	# An app sets Node.secrets for production alone, so the preview's own render never shows it: production's is read here, with its default
	# (the file production reads), and both paths are expanded so `./x` and a link to the preview's file are the same file.
	let production = (try { render node-config $app_info.cue_path "" | get -o secrets | default "secrets.metal.enc.yaml" } catch {|e| error make {msg: $"reading production's Node.secrets for the preview ($preview): ($e.msg)"} })
	if ($app_dir | path join $production | path expand) == ($app_dir | path join $own | path expand) {
		error make {msg: $"the preview ($preview) would read ($own), the file production reads: name the preview otherwise"}
	}
	let f = ($app_dir | path join $own)
	if not ($f | path exists) { return null }
	if (is-link $f) or (($f | path expand) != ($app_dir | path expand | path join $own)) {
		error make {msg: $"the preview ($preview)'s secrets file ($own) is a link (or resolves outside ($app_dir)): it is refused"}
	}
	$f
}

# Applies the Secrets server-side as pronto-sops, so one made by hand before is taken over.
def apply-secrets [secrets: list] {
	if ($secrets | is-empty) { return }
	print $"node: (stamp) applying ($secrets | length) secret\(s\) from SOPS"
	as-list $secrets | kubectl-ok apply --server-side --force-conflicts --field-manager=pronto-sops -f -
}

# `<name>-oidc`, as upstream's auth-provider-secret.
def oidc-secret [name: string, namespace: string, values: record]: nothing -> record {
	{
		apiVersion: "v1", kind: "Secret"
		metadata: {name: $"($name)-oidc", namespace: $namespace}
		type: "Opaque"
		data: ($values | items {|key, value| [$key ($value | into string | encode base64)] } | into record)
	}
}

# --- helpers of the flow ---

# The Namespace's objects and the rest, from the render.
def namespace-split [objects: list]: nothing -> record {
	{namespace: (of-kind $objects Namespace), rest: ($objects | where kind != Namespace)}
}

# A server dry run of the objects, which stops the release on a rejection. Where the namespace does not
# exist yet (a first release), they are asked in `default`: admission reads the objects, not where they go.
export def dry-run [objects: list, namespace: string, --tenant] {
	# Absent is a successful, empty answer; a failed read (denied, API down) stops here, it is not "asked in default". A tenant's
	# publisher cannot read a namespace: its namespace is its provisioner's, and exists.
	let ns_read = if $tenant { {exit_code: 0, stdout: $namespace, stderr: ""} } else { ^kubectl get namespace $namespace --ignore-not-found -o name | complete }
	if $ns_read.exit_code != 0 { error make {msg: $"reading namespace ($namespace) failed, so the server dry run cannot tell where to ask: ($ns_read.stderr | str trim)"} }
	let there = ($ns_read.stdout | str trim | is-not-empty)
	# What the node holds is neither applied nor dry-run applied (PRONTO-2624): its drift is read and said, the missing are asked as creates
	let s = (split-generated $objects $namespace --no-namespace=(not $there))
	report-held $s.held $namespace
	let items = if $there { $s.rest } else { $s.rest | each {|o| if $o.kind == "Namespace" { $o } else { $o | upsert metadata.namespace "default" } } }
	let fresh = if $there { $s.fresh } else { $s.fresh | each {|o| $o | upsert metadata.namespace "default" } }
	if not $there { print $"node: (stamp) namespace ($namespace) does not exist yet: the server dry run asks the objects in default" }
	# A Job a release left holds its template immutably: the new one is asked under a name of its own, created, not applied.
	let jobs = ($items | where kind == Job | each {|j| $j | upsert metadata.name $"($j.metadata.name)-dryrun" })
	# A Deployment whose strategy a release migrates first (recreate-strategies) is asked as that patch: the server cannot be asked the patch and
	# the apply after it in one dry run, and the apply before it is refused for the rollingUpdate the patch removes.
	let migrating = (recreate-migrations $items $namespace | get name)
	recreate-strategies $items $namespace --dry
	# A Cluster applied in two steps (cluster-steps) is asked as its first, on the live image; the second depends on the first having settled, so it is said, not asked.
	let steps = (cluster-steps ($items | where kind == Cluster | get -o 0) (live-cluster $items $namespace $there))
	if $tenant and ($steps | length) > 1 { tenant check-proxy-right $namespace }
	let items = if ($steps | length) > 1 {
		let c = ($steps | first)
		print $"node: (stamp) cluster/($c.metadata.name): its parameters first, on its live image ($c.spec.imageName); then, once every instance runs them, a second apply of its image ($steps | last | get spec.imageName)"
		$items | each {|o| if $o.kind == Cluster { $c } else { $o } }
	} else { $items }
	as-list ($items | where kind != Job | where {|o| not ($o.kind == "Deployment" and $o.metadata.name in $migrating) }) | kubectl-ok apply --dry-run=server --server-side --force-conflicts --field-manager=pronto-release -f -
	create-fresh $fresh --dry
	if ($jobs | is-not-empty) { as-list $jobs | kubectl-ok create --dry-run=server -f - }
}

# The node's database Cluster of the render, or null: none rendered, a namespace that does not exist yet, or none there. A failed read stops the check.
def live-cluster [items: list, namespace: string, there: bool]: nothing -> any {
	let c = ($items | where kind == Cluster | get -o 0)
	if $c == null or not $there { return null }
	let r = (^kubectl get $"cluster.postgresql.cnpg.io/($c.metadata.name)" -n $namespace --ignore-not-found -o json | complete)
	if $r.exit_code != 0 { error make {msg: $"reading the database cluster ($c.metadata.name) failed: ($r.stderr | str trim)"} }
	if ($r.stdout | str trim | is-empty) { null } else { $r.stdout | from json }
}

# --- secret hashes (PRONTO-2624) ---

# The Secrets a Deployment's pods read, by env, envFrom or volume (init containers too), sorted.
export def read-secrets [d: record]: nothing -> list<string> {
	let spec = ($d | get -o spec.template.spec | default {})
	let cs = (($spec.containers? | default []) | append ($spec.initContainers? | default []))
	let envs = ($cs | each {|c| ($c.env? | default []) | each {|e| $e | get -o valueFrom.secretKeyRef.name } } | flatten)
	let from = ($cs | each {|c| ($c.envFrom? | default []) | each {|e| $e | get -o secretRef.name } } | flatten)
	let vols = (($spec.volumes? | default []) | each {|v| [($v | get -o secret.secretName)] | append (($v | get -o projected.sources | default []) | each {|p| $p | get -o secret.name }) } | flatten)
	$envs | append $from | append $vols | where {|n| $n != null } | uniq | sort
}

# The Deployments with `pronto.dev/secrets` on their pod template: the digest of the Secrets they read, so a Secret that changed rolls the pods that read
# it and no other (a Secret changed under a pod never restarts it by itself). `digests` is each Secret's name and the digest of what it holds.
export def stamp-secret-hashes [deployments: list, digests: record]: nothing -> list {
	$deployments | each {|d|
		let names = (read-secrets $d)
		if ($names | is-empty) { $d } else {
			let hash = ($names | each {|n| $"($n)=($digests | get -o $n | default 'unknown')" } | str join "\n" | hash sha256)
			let ann = ($d | get -o spec.template.metadata.annotations | default {} | upsert "pronto.dev/secrets" $hash)
			$d | upsert spec.template.metadata.annotations $ann
		}
	}
}

# The Dapr Configuration a Deployment's pods read (`dapr.io/config`) is read live, after step 6 applied it, and its uid and generation are
# stamped on the pod template (`pronto.dev/dapr-config`): a Configuration that drifted and was put back by the apply has a new generation,
# and one deleted and made again a new uid, so the pods that started during the drift (and loaded its policy) roll. With no drift the stamp is the
# same release to release and nothing extra rolls; the generation, not the resourceVersion, so the operator's own writes do not roll them. A
# Configuration a template names that is not there fails the release before the apply, naming it. A Deployment that names none is left as it is.
export def stamp-dapr-config [deployments: list, namespace: string]: nothing -> list {
	let named = {|d| $d | get -o spec.template.metadata.annotations | default {} | get -o "dapr.io/config" }
	mut live: any = {}
	for n in ($deployments | each {|d| do $named $d } | where {|n| $n != null } | uniq) {
		let r = (read-dapr-config $n $namespace)
		let at = ($r.stdout | str trim)
		if $r.exit_code != 0 or $at in ["" "/"] { error make {msg: $"the Dapr Configuration ($n) that a Deployment names \(dapr.io/config) cannot be read in ($namespace): ($r.stderr | str trim)"} }
		$live = ($live | upsert $n $at)
	}
	let found = $live
	$deployments | each {|d|
		let n = (do $named $d)
		if $n == null { $d } else {
			$d | upsert spec.template.metadata.annotations (($d | get -o spec.template.metadata.annotations | default {}) | upsert "pronto.dev/dapr-config" ($found | get $n))
		}
	}
}

# A Dapr Configuration's `uid/generation`, read with a 20 s request timeout and up to three attempts when the API fails for a reason that may
# pass (a dropped connection, a timeout); a Configuration that is not there (NotFound) or a read that is refused (Forbidden) is answered at once.
def read-dapr-config [name: string, namespace: string]: nothing -> record {
	mut r: any = null
	for i in 1..3 {
		$r = (^kubectl get configurations.dapr.io $name -n $namespace --request-timeout=20s -o "jsonpath={.metadata.uid}/{.metadata.generation}" | complete)
		if $r.exit_code == 0 or ($r.stderr =~ '(?i)notfound|not found|forbidden') or $i == 3 { break }
		sleep 1sec
	}
	$r
}

def data-digest [o: record]: nothing -> string {
	{data: ($o.data? | default {}), stringData: ($o.stringData? | default {})} | to json --raw | hash sha256
}

# The digest of each Secret the Deployments read. A Secret the release writes (the SOPS file's, the engine's own, a Secret object of the render) by its
# data; one an ExternalSecret owns by what the controller says it synced (status.syncedResourceVersion and refreshTime), read once the ExternalSecret is
# Ready, which is waited for first (no sleep: kubectl's own wait, to the deadline); any other by the Secret's resourceVersion, or `unreadable` with a warning.
export def secret-digests [namespace: string, deployments: list, objects: list, written: list, wait: int]: nothing -> record {
	let names = ($deployments | each {|d| read-secrets $d } | flatten | uniq | sort)
	let own = ($written | append ($objects | where kind == Secret) | reduce --fold {} {|o, acc| $acc | upsert $o.metadata.name (data-digest $o) })
	let owned = ($objects | where kind == ExternalSecret | each {|o| {es: $o.metadata.name, secret: ($o | get -o spec.target.name | default $o.metadata.name)} })
	mut out = {}
	for n in $names {
		if $n in ($own | columns) { $out = ($out | upsert $n ($own | get $n)); continue }
		let es = ($owned | where secret == $n)
		if ($es | is-not-empty) {
			let e = ($es | first).es
			kubectl-ok wait $"externalsecret.external-secrets.io/($e)" -n $namespace --for=condition=Ready $"--timeout=($wait)s"
			let st = (kubectl-json get externalsecret.external-secrets.io $e -n $namespace | get -o status | default {})
			$out = ($out | upsert $n ({v: ($st.syncedResourceVersion? | default ""), t: ($st.refreshTime? | default "")} | to json --raw | hash sha256))
			continue
		}
		let r = (^kubectl get secret $n -n $namespace -o json | complete)
		if $r.exit_code != 0 {
			print -e $"node: (stamp) warning: the Secret ($n) cannot be read, so a change to it will not roll the pods that read it: ($r.stderr | str trim)"
			$out = ($out | upsert $n "unreadable")
		} else {
			$out = ($out | upsert $n ($r.stdout | from json | get -o metadata.resourceVersion | default "" | hash sha256))
		}
	}
	$out
}

# Waits for the database's primary to run the image the release names and be ready: the cluster's
# status names a new image as soon as it starts rolling onto it, and Ready stays true through the restart.
# A single instance is restarted in place, so the old pod must stop before the new image can start (Studio, 2026-12-03:
# the old primary sat Terminating for its whole 30-minute grace, and the 5-minute wait below put the old image back
# while the operator was mid-restart). The wait for a ready primary therefore starts when no old-image instance pod is
# stopping, whether or not a standby already runs the new image (Brawl Chess has three instances): a stop is bounded by
# the pod's own grace (kubelet kills it there). Only an old-image pod's stop extends the wait: a new-image pod replaced
# again and again never resets the deadline.
# Answers {outcome: "ready" | "timeout" | "stuck", msg}: "timeout" is the one outcome that may put the old image back,
# "stuck" an old pod still stopping 30 s after its grace ended (not a failed image). A lease lost during the wait is not an
# outcome: `nslease renew` throws. The first wait's throw ends the release; the put-back's wait is called inside a try, which makes
# it {outcome: "error"} and says that it is unknown whether the database came back.
# What the Cluster itself says, for the message of a wait that gave up: its phase, its Ready condition and how many of its instances are ready. "" when it cannot be read.
export def cluster-state [c: any]: nothing -> string {
	if $c == null { return "" }
	let ready = ($c | get -o status.conditions | default [] | where type == "Ready" | get -o 0)
	let cond = if $ready == null { "no Ready condition" } else { $"Ready=($ready.status) ($ready.reason? | default '')" | str trim }
	$" \(cluster phase '($c | get -o status.phase | default '')', ($cond), ($c | get -o status.readyInstances | default 0) of ($c | get -o spec.instances | default 1) instances ready\)"
}

def wait-primary [app: string, namespace: string, image: string, seconds: int, ns_lease: string = ""] {
	print $"node: (stamp) waiting for CloudNativePG cluster ($app)-db in ($namespace) on ($image)"
	mut deadline = ((date now) + ($seconds * 1sec))
	loop {
		# a read that fails is a poll that saw nothing: a lasting outage ends in the timeout, one API error does not abort the wait
		let primary = (try { kubectl-json get pods -n $namespace -l $"cnpg.io/cluster=($app)-db,cnpg.io/instanceRole=primary" | get items
			| where {|p| $p.metadata.deletionTimestamp? == null and ($p.spec.containers | where name == "postgres" | first | get image) == $image and ($p.status.conditions? | default [] | any {|c| $c.type == "Ready" and $c.status == "True" }) } } catch {|e| print -e $"node: (stamp) warning: reading the primary of ($app)-db failed: ($e.msg)"; [] })
		if ($primary | is-not-empty) { return {outcome: "ready", msg: ""} }
		let pods = (try { kubectl-json get pods -n $namespace -l $"cnpg.io/cluster=($app)-db,cnpg.io/podRole=instance" | get items } catch {|e| print -e $"node: (stamp) warning: reading the instances of ($app)-db failed: ($e.msg)"; [] })
		let stopping = ($pods | where {|p| $p.metadata.deletionTimestamp? != null and ($p.spec.containers | where name == "postgres" | first | get image) != $image })
		if ($stopping | is-not-empty) {
			# the new image has not had a chance to start on the primary: its time begins when the old pod is gone
			# a pod's deletionTimestamp is already the end of its grace period (the request time plus the grace)
			let ends = ($stopping | each {|p| $p.metadata.deletionTimestamp | into datetime } | math max)
			if (date now) > ($ends + 30sec) {
				return {outcome: "stuck", msg: $"cluster/($app)-db: ($stopping | first | get metadata.name) is still stopping 30 s after its grace ended; the new image ($image) has not started, so the old one is not put back"}
			}
			# the wait outlasts the namespace lease's single-wait allowance (nslease duration-for), so it is renewed while it lasts
			if $ns_lease != "" { nslease renew $namespace $ns_lease }
			$deadline = ((date now) + ($seconds * 1sec))
		} else if (date now) > $deadline {
			let c = (try { kubectl-json get $"cluster.postgresql.cnpg.io/($app)-db" -n $namespace } catch { null })
			return {outcome: "timeout", msg: $"cluster/($app)-db has no ready primary on ($image)(cluster-state $c)"}
		}
		sleep 3sec
	}
}

# With standbys: every instance ready on the image, in a wait of its own after the primary's. The primary is up and
# serving by now, so a slow standby (a volume being cloned) is no reason to put the old image back: it only stops the release.
def wait-standbys [app: string, namespace: string, image: string, instances: int, seconds: int] {
	print $"node: (stamp) waiting for the ($instances) instances of ($app)-db in ($namespace) on ($image)"
	let deadline = ((date now) + ($seconds * 1sec))
	loop {
		let ready = (kubectl-json get pods -n $namespace -l $"cnpg.io/cluster=($app)-db,cnpg.io/podRole=instance" | get items
			| where {|p| $p.metadata.deletionTimestamp? == null and ($p.spec.containers | where name == "postgres" | first | get image) == $image and ($p.status.conditions? | default [] | any {|c| $c.type == "Ready" and $c.status == "True" }) })
		if ($ready | length) >= $instances { return }
		if (date now) > $deadline { error make {msg: $"cluster/($app)-db has ($ready | length) of its ($instances) instances ready on ($image) after ($seconds) s; the primary is up, so the database image stays"} }
		sleep 3sec
	}
}

# PRONTO-2918: what a Cluster switchover waits for the old primary's fast shutdown is `spec.switchoverDelay` (CloudNativePG's default is 3600 s; a database waited that long on it). A render that changes the image or a parameter (parameters count as restart-needing, as in cluster-steps) is refused over a live
# multi-instance Cluster that still has more than #SwitchoverDelayGuardSeconds of it (300): lower it first. Single instances have no switchover.
export def guard-switchover [rendered: any, live: any] {
	if $rendered == null or $live == null { return }
	if ($live | get -o spec.instances | default 1) <= 1 { return }
	# a render that does not switch over (one instance, or no switchover method) restarts in place: no delay applies
	if ($rendered | get -o spec.instances | default 1) <= 1 or ($rendered | get -o spec.primaryUpdateMethod) != "switchover" { return }
	let delay = ($live | get -o spec.switchoverDelay | default 3600)
	if $delay <= 300 { return }
	let image_changes = ($live | get -o spec.imageName) != null and ($rendered | get -o spec.imageName) != ($live | get -o spec.imageName)
	let want = ($rendered | get -o spec.postgresql.parameters | default {})
	let have = ($live | get -o spec.postgresql.parameters | default {})
	let params_change = ($want | columns | any {|k| ($have | get -o $k) != ($want | get $k) })
	if $image_changes or $params_change {
		error make {msg: $"cluster/($live.metadata.name) has ($live.spec.instances) instances and spec.switchoverDelay ($delay) s, and this release changes its image or a parameter that restarts it: the switchover would wait up to ($delay) s for the old primary to stop. Lower switchoverDelay first \(120 s, PRONTO-2918\), then release again"}
	}
}

# The phases a CloudNativePG Cluster does not leave by itself: its operator stopped on an error (a plugin it cannot reach, objects it cannot create) or on a full disk.
# Every other phase that is not healthy (a switchover, a failover, a replica being created, a configuration or an upgrade being applied) clears in time, and a single
# read of one must not refuse a release that would pass.
const stuck_phases = ["Cluster cannot proceed to reconciliation" "Unable to" "Not enough disk space"]

# Whether the render's plugins differ from the live Cluster's: another count, or a rendered field another than the live one's (the live object carries defaults the render
# does not write, such as `enabled`, so only the rendered fields are compared, as the parameters are).
def plugins-change [rendered: any, live: any]: nothing -> bool {
	let want = ($rendered | get -o spec.plugins | default [])
	let have = ($live | get -o spec.plugins | default [])
	if ($want | length) != ($have | length) { return true }
	$want | any {|w| let h = ($have | where name == $w.name | get -o 0); $h == null or ($w | columns | any {|k| ($h | get -o $k) != ($w | get $k) }) }
}

# A Cluster in one of those phases is not rolled by its operator, so a new image or a restart-needing parameter written onto it never reached a pod: the release waited
# `waits.primary` for nothing, put the old image back and said only "no ready primary". A render that changes the image or a parameter (the same changes cluster-steps
# counts as restarting) is refused over such a live Cluster, before any write. The ready count is in the message and is waited for after the primary (wait-standbys), not
# judged by one read. A render that changes neither passes whatever the Cluster's state, and so does one that changes `spec.plugins`: that can be the repair of the
# plugin fault itself. A check that built nothing (`--check`) renders placeholder digests, so its image is taken as changing: it asks whether a release could roll the database now.
export def guard-cluster-healthy [rendered: any, live: any] {
	if $rendered == null or $live == null { return }
	let image_changes = ($live | get -o spec.imageName) != null and ($rendered | get -o spec.imageName) != ($live | get -o spec.imageName)
	let want = ($rendered | get -o spec.postgresql.parameters | default {})
	let have = ($live | get -o spec.postgresql.parameters | default {})
	let params_change = ($want | columns | any {|k| ($have | get -o $k) != ($want | get $k) })
	if not ($image_changes or $params_change) { return }
	if (plugins-change $rendered $live) { return }
	let phase = ($live | get -o status.phase | default "")
	if not ($stuck_phases | any {|p| $phase | str starts-with $p }) { return }
	let instances = ($live | get -o spec.instances | default 1)
	let ready = ($live | get -o status.readyInstances | default 0)
	let name = ($live | get -o metadata.name | default "")
	error make {msg: $"cluster/($name) is stuck \(phase '($phase)', ($ready) of ($instances) instances ready\), and this release changes its (if $image_changes { 'image' } else { 'parameters' }): its operator does not roll a Cluster in that state, so the change would never reach a pod. Nothing was written. Repair the database first \(kubectl describe cluster/($name), its instance pods), then release again"}
}

# PRONTO-2918: the switchoverDelay to set before anything else, or null. When the live multi-instance Cluster holds one past the guard, the render lowers it,
# and the render also changes the image or a parameter, the switchover must not run under the old delay: the release patches that one field first
# (patch-switchover-delay), with no wait, since a switchoverDelay is read when a switchover starts and nothing restarts for it. cluster-steps then judges the
# live Cluster as having the new delay.
export def delay-step [rendered: any, live: any]: nothing -> any {
	if $rendered == null or $live == null { return null }
	if ($live | get -o spec.instances | default 1) <= 1 { return null }
	let want_delay = ($rendered | get -o spec.switchoverDelay)
	if $want_delay == null or $want_delay > 300 { return null }
	if ($live | get -o spec.switchoverDelay | default 3600) <= 300 { return null }
	let want = ($rendered | get -o spec.postgresql.parameters | default {})
	let have = ($live | get -o spec.postgresql.parameters | default {})
	let params_change = ($want | columns | any {|k| ($have | get -o $k) != ($want | get $k) })
	let image_changes = ($live | get -o spec.imageName) != null and ($rendered | get -o spec.imageName) != ($live | get -o spec.imageName)
	if $image_changes or $params_change { $want_delay } else { null }
}

# The one-field patch delay-step asks for.
def patch-switchover-delay [app: string, namespace: string, delay: int] {
	let r = (^kubectl patch $"cluster.postgresql.cnpg.io/($app)-db" -n $namespace --type merge -p ({spec: {switchoverDelay: $delay}} | to json --raw) | complete)
	if $r.exit_code != 0 { error make {msg: $"lowering switchoverDelay of cluster/($app)-db to ($delay) s failed, so its image and parameters are not changed: ($r.stderr | str trim)"} }
}

# The database Cluster's applies, in order. CloudNativePG's webhook refuses a change of `imageName` and of the configuration in one request while
# `primaryUpdateMethod` is switchover ("Can't change image name and configuration at the same time", an app's database). When the live
# Cluster's image differs from the render's and a rendered `postgresql.parameters` value differs from the live one (CloudNativePG fills its own
# defaults into the live list, so only the render's keys are compared), the render is applied twice: first with the live image, then whole.
# Otherwise once. No live Cluster (a first release) is one apply.
export def cluster-steps [rendered: any, live: any]: nothing -> list {
	if $rendered == null { return [] }
	if $live == null { return [$rendered] }
	# PRONTO-2918: the render's switchoverDelay is patched first, on its own (delay-step), so the live Cluster is judged as having it.
	let live = if (delay-step $rendered $live) != null { $live | upsert spec.switchoverDelay ($rendered | get spec.switchoverDelay) } else { $live }
	guard-switchover $rendered $live
	guard-cluster-healthy $rendered $live
	let live_image = ($live | get -o spec.imageName)
	let want = ($rendered | get -o spec.postgresql.parameters | default {})
	let have = ($live | get -o spec.postgresql.parameters | default {})
	let params_differ = ($want | columns | any {|k| ($have | get -o $k) != ($want | get $k) })
	if $live_image == null or $live_image == ($rendered | get -o spec.imageName) or not $params_differ { return [$rendered] }
	[($rendered | upsert spec.imageName $live_image) $rendered]
}

# The seconds a pod of the Cluster has to stop: spec.stopDelay, which CloudNativePG (v1.30.1, pkg/specs/pods.go and GetMaxStopDelay) copies to each instance
# pod's terminationGracePeriodSeconds; absent or 0 is its default, 1800.
export def effective-stop-delay [cluster: any]: nothing -> int {
	let d = ($cluster | get -o spec.stopDelay | default 0)
	if $d > 0 { $d } else { 1800 }
}

# Whether the render names a parameter that differs from the live Cluster's (a parameter the render does not name is not one: the live object carries defaults).
def parameters-differ [rendered: any, live: any]: nothing -> bool {
	let want = ($rendered | get -o spec.postgresql.parameters | default {})
	let have = ($live | get -o spec.postgresql.parameters | default {})
	$want | columns | any {|k| ($have | get -o $k) != ($want | get $k) }
}

# Whether applying the rendered Cluster over the live one restarts Postgres or rolls its pod: a new image, a parameter the render names that differs (parameters count as
# restart-needing, as in cluster-steps), or another effective stopDelay (adding or removing `smartShutdown` writes or removes it): CloudNativePG copies it to the pod's
# terminationGracePeriodSeconds, a field of the pod it cannot change in place, so it deletes and recreates the pod (PRONTO-4722). No live Cluster (a first release) has nothing to restart.
export def restarts-database [rendered: any, live: any]: nothing -> bool {
	if $rendered == null or $live == null { return false }
	let live_image = ($live | get -o spec.imageName)
	($live_image != null and ($rendered | get -o spec.imageName) != $live_image) or (parameters-differ $rendered $live) or ((effective-stop-delay $rendered) != (effective-stop-delay $live)) or (pod-fields-differ $rendered $live)
}

# Whether a value the render names differs from the live one: only what the render names is compared, since the server fills defaults into the live object (a record is
# judged key by key, a list element by element and by length). An empty string is the same as none: CloudNativePG leaves it out of the pod it writes.
def named-differs [want: any, have: any]: nothing -> bool {
	let kind = {|v| let t = ($v | describe); if ($t | str starts-with "record") { "record" } else if ($t | str starts-with "list") or ($t | str starts-with "table") { "list" } else { "value" } }
	match (do $kind $want) {
		"record" => { (do $kind $have) != "record" or ($want | columns | any {|k| named-differs ($want | get $k) ($have | get -o $k) }) }
		"list" => { (do $kind $have) != "list" or ($want | length) != ($have | length) or ($want | zip $have | any {|p| named-differs $p.0 $p.1 }) }
		_ => { $want != $have and not ($want in [null ""] and $have in [null ""]) }
	}
}

# A Cluster's projectedVolumeTemplate as CloudNativePG compares it (v1.30.1, checkProjectedVolumeIsOutdated): none and one with no sources are the same, and a missing
# defaultMode is 420.
def projected-template [cluster: any]: nothing -> any {
	let t = ($cluster | get -o spec.projectedVolumeTemplate)
	if $t == null or ($t | get -o sources | default [] | is-empty) { null } else { {defaultMode: 420} | merge $t }
}

# Whether the barman plugin adds its sidecar (`plugin-barman-cloud`) to the Cluster's instance pods. CloudNativePG (v1.30.1, getPluginsNeededForReconcile) asks the plugin when
# `spec.plugins` or an external cluster names it enabled, and the plugin (v0.15.1, internal/cnpgi/operator/lifecycle.go, shouldInjectBarmanSidecar, and config/config.go) then adds the sidecar when
# its entry in `spec.plugins` has a `barmanObjectName`, or the external cluster `spec.replica.source` names has one (a recovery-only store counts only until the Cluster has a primary,
# which a live Cluster has). The store's name does not reach the pod, so a change of the name alone recreates nothing. What the ObjectStore itself puts in the pod
# (`instanceSidecarConfiguration`'s env and resources, `endpointCA`) and any other plugin are not judged (node/README.md says so).
const barman_plugin = "barman-cloud.cloudnative-pg.io"
const barman_sidecar = "plugin-barman-cloud"
def barman-injected [cluster: any]: nothing -> bool {
	let spec = ($cluster | get -o spec | default {})
	let own = ($spec.plugins? | default [] | where name == $barman_plugin)
	let external = ($spec.externalClusters? | default [] | where {|e| $e.plugin?.name? == $barman_plugin })
	let asked = ($own | append ($external | each {|e| $e.plugin }) | any {|p| $p.enabled? | default true })
	let source = ($spec.replica?.source? | default "")
	let stores = ($own | last 1 | append ($external | where name == $source | each {|e| $e.plugin }) | each {|p| $p.parameters?.barmanObjectName? | default "" })
	$asked and ($stores | any {|n| $n != "" })
}

# The environment variables CloudNativePG (v1.30.1, CreatePodEnvConfig) gives the postgres container itself, beside `spec.env`. It refuses the reserved ones in `spec.env`
# (IsReservedEnvironmentVariable) but not PSQL_HISTORY and TMPDIR, so both sides of a comparison leave them all out: a change of only those two is not seen in the pod.
def without-operator-env [vars: list]: nothing -> list {
	$vars | where {|v| not (($v.name | str starts-with "PG") or ($v.name | str starts-with "CNPG_") or $v.name in [POD_NAME NAMESPACE CLUSTER_NAME PSQL_HISTORY TMPDIR]) }
}

# PRONTO-4951: whether the render changes a field of the Cluster that CloudNativePG copies into each instance pod, so that it recreates the pod (v1.30.1,
# internal/controller/cluster_upgrade.go, isPodNeedingRollout): `projectedVolumeTemplate` ("pod projected volume is outdated" is a check of its own), and, through
# the pod spec it stores on the pod and compares with the one it would build now (checkPodSpecIsOutdated, ComparePodSpecs), the volumes, the containers
# (image, environment, probes, resources, ports, mounts) and the init containers: `spec.env` and `spec.envFrom` are the postgres container's environment, and
# `spec.plugins` is what the plugins' lifecycle hook adds to it (barman-injected). Only what the render names counts (named-differs).
export def pod-fields-differ [rendered: any, live: any]: nothing -> bool {
	if $rendered == null or $live == null { return false }
	let want_volume = (projected-template $rendered)
	let have_volume = (projected-template $live)
	let volume = if $want_volume == null or $have_volume == null { $want_volume != $have_volume } else { named-differs $want_volume $have_volume }
	let rendered_list = {|c k| $c | get -o spec | default {} | get -o $k | default [] }
	$volume or ((barman-injected $rendered) != (barman-injected $live)) or (["env" "envFrom"] | any {|k| named-differs (do $rendered_list $rendered $k) (do $rendered_list $live $k) })
}

# Why an instance pod is not the one the Cluster asks for in a field of `pod-fields-differ`, or null: its projected volume, its postgres container's environment (the same variables in the same
# order, as CloudNativePG compares them, but for its own) or the backup plugin's sidecar is not the Cluster's. Each such field shows in the pod, one the Cluster no longer names included, so
# the pod alone says whether it has still to be recreated: a pod that already matches never is, whatever the Cluster said before.
def pod-fields-outdated [pod: record, cluster: any]: nothing -> any {
	let name = $pod.metadata.name
	let want_volume = (projected-template $cluster)
	let have_volume = (projected-template {spec: {projectedVolumeTemplate: ($pod.spec.volumes? | default [] | where name == "projected" | get -o 0.projected)}})
	if ($want_volume == null) != ($have_volume == null) or ($want_volume != null and (named-differs $want_volume $have_volume)) { return $"($name) has not the Cluster's projected volume" }
	let postgres = ($pod.spec.containers? | default [] | where name == "postgres" | get -o 0 | default {})
	if (named-differs (without-operator-env ($cluster | get -o spec.env | default [])) (without-operator-env ($postgres.env? | default []))) { return $"($name) has not the Cluster's environment" }
	if (named-differs ($cluster | get -o spec.envFrom | default []) ($postgres.envFrom? | default [])) { return $"($name) has not the Cluster's environment sources" }
	let has_sidecar = ($pod.spec.containers? | default [] | append ($pod.spec.initContainers? | default []) | any {|c| $c.name == $barman_sidecar })
	if $has_sidecar != (barman-injected $cluster) { return $"($name) (if $has_sidecar { 'has' } else { 'lacks' }) the backup plugin's sidecar the Cluster (if $has_sidecar { 'no longer asks for' } else { 'asks for' })" }
	null
}

# Whether an instance pod of the Cluster is terminating, has a grace other than its stopDelay's (a pod that names no grace is not stale), or is not the Cluster's in its projected volume, environment
# or backup sidecar (pod-fields-outdated). A read that fails stops the release, before anything is written (as config-hashes does): taking it for "no" would bring the stall back on a retry, the
# time the node's API stalls most.
def stale-pods [app: string, namespace: string, cluster: record]: nothing -> bool {
	let grace = (effective-stop-delay $cluster)
	let read = (try { {items: (kubectl-json get pods -n $namespace -l $"cnpg.io/cluster=($app)-db,cnpg.io/podRole=instance" | get items), error: ""} } catch {|e| {items: [], error: $e.msg} })
	if $read.error != "" {
		# only now (a failed read) is Electric's held state asked: the extra read is no cost to a release whose pods read fine
		let held = (try { let d = (kubectl-json get deployment $"($app)-electric" -n $namespace); if (held-value $d) != null and ($d | get -o spec.replicas) == 0 { true } else { null } } catch { null })
		let held_note = if $held != null { $"; ($app)-electric is still stopped \(held at 0 by an earlier release\): once no other release is running, `release.nu --unquiesce` puts it back" } else { "" }
		error make {msg: $"the instance pods of cluster/($app)-db in ($namespace) could not be read, so whether one has still to roll for its stopDelay is unknown, and Electric cannot be left running or stopped on a guess: ($read.error)($held_note)"}
	}
	$read.items | any {|p| $p.metadata.deletionTimestamp? != null or (($p.spec.terminationGracePeriodSeconds? | default $grace) != $grace) or ((pod-fields-outdated $p $cluster) != null) }
}

# One instance's own status, as CloudNativePG's instance manager reports it (`kubectl cnpg status` reads the same, through the API server's pod proxy):
# `pendingRestart` and `loadedConfigurationHash` (CloudNativePG 1.30.1, read on the node 2026-12-03). {status, error}: a failed read answers its
# trimmed stderr as `error` and a null status.
def instance-status [namespace: string, pod: string]: nothing -> record {
	let r = (^kubectl get --raw $"/api/v1/namespaces/($namespace)/pods/https:($pod):8000/proxy/pg/status" | complete)
	if $r.exit_code != 0 { return {status: null, error: ($r.stderr | str trim)} }
	try { {status: ($r.stdout | from json), error: ""} } catch { {status: null, error: "its status is not JSON"} }
}

# Each instance's loaded configuration hash, before the Cluster's configuration changes: what the wait after it compares against. A read that
# fails, or an instance that reports no hash (a CloudNativePG that does not say it, against which the wait could never tell old from new), stops
# the release here, before anything is written.
export def config-hashes [app: string, namespace: string]: nothing -> record {
	let c = (kubectl-json get $"cluster.postgresql.cnpg.io/($app)-db" -n $namespace)
	let pods = ($c | get -o status.instanceNames | default [])
	if ($pods | is-empty) { error make {msg: $"cluster/($app)-db names no instances \(status.instanceNames\), so the database's configuration change cannot be waited for"} }
	$pods | reduce --fold {} {|pod, acc|
		let st = (instance-status $namespace $pod)
		if $st.status == null { error make {msg: $"reading the status of ($pod) \(cluster/($app)-db\) failed, so the database's configuration change cannot be waited for: ($st.error)"} }
		let hash = ($st.status | get -o loadedConfigurationHash | default "")
		if $hash == "" { error make {msg: $"($pod) \(cluster/($app)-db\) reports no loadedConfigurationHash: this CloudNativePG reports no loadedConfigurationHash, so the database's configuration change cannot be waited for"} }
		$acc | upsert $pod $hash
	}
}

# What the configuration step still waits on, read once: [] when the Cluster is healthy, every instance ready, and each instance on a configuration
# it had not loaded before (`before`; an instance that was not there then is new, so on the new one; null: no parameter changed, so no new configuration is required, and
# an unreadable hash is no reason to wait) with no restart pending, and every instance pod not terminating, on the grace the Cluster's stopDelay asks and with the live Cluster's projected volume, environment and backup sidecar (PRONTO-4951; PRONTO-4722:
# a reload gives the old pod a new hash and a healthy phase before the operator has deleted it, and that pod's own grace is the old one).
def cluster-config-waits [app: string, namespace: string, before: any, rolls: bool]: nothing -> list<string> {
	let c = (kubectl-json get $"cluster.postgresql.cnpg.io/($app)-db" -n $namespace)
	let phase = ($c | get -o status.phase | default "")
	let want = ($c | get -o spec.instances | default 1)
	let ready = ($c | get -o status.readyInstances | default 0)
	let pods = ($c | get -o status.instanceNames | default [])
	let prior = if $before == null { {} } else { $before }
	let per_pod = ($pods | each {|pod|
		let st = (instance-status $namespace $pod)
		if $st.status == null { $"($pod)'s status unreadable \(($st.error)\)" } else if ($st.status | get -o pendingRestart | default false) { $"($pod) pending a restart" } else if $before != null and ($st.status | get -o loadedConfigurationHash | default "") in ["" ($prior | get -o $pod | default "")] { $"($pod) still on its old configuration" } else { null }
	} | compact)
	let grace = (effective-stop-delay $c)
	let per_grace = if not $rolls { [] } else { try { kubectl-json get pods -n $namespace -l $"cnpg.io/cluster=($app)-db,cnpg.io/podRole=instance" | get items | each {|p|
		let name = $p.metadata.name
		if $p.metadata.deletionTimestamp? != null { $"($name) is terminating" } else if ($p.spec.terminationGracePeriodSeconds? | default 0) != $grace { $"($name) has a grace of ($p.spec.terminationGracePeriodSeconds? | default 'none') s, the Cluster's stopDelay is ($grace) s: its pod is not rolled yet" } else { pod-fields-outdated $p $c }
	} | compact } catch {|e| [$"the instance pods are unreadable \(($e.msg)\)"] } }
	[(if $phase != "Cluster in healthy state" { $"phase '($phase)'" }) (if $ready < $want or ($pods | length) < $want { $"($ready) of ($want) instances ready" })] | compact | append $per_pod | append $per_grace
}

# After the configuration step, polled to a deadline: done when cluster-config-waits is empty on two reads in a row (one read can land between the
# operator's restarts of two instances). The error names what it still waits on; the image step is never applied after it.
def wait-cluster-config [app: string, namespace: string, before: any, seconds: int, rolls: bool] {
	print $"node: (stamp) waiting for cluster ($app)-db in ($namespace) to run its new configuration on every instance"
	let deadline = ((date now) + ($seconds * 1sec))
	mut settled = 0
	loop {
		let waiting = (cluster-config-waits $app $namespace $before $rolls)
		$settled = if ($waiting | is-empty) { $settled + 1 } else { 0 }
		if $settled >= 2 { return }
		if (date now) > $deadline {
			let what = if ($waiting | is-empty) { "a second settled read" } else { $waiting | str join ', ' }
			error make {msg: (if $rolls { $"cluster/($app)-db did not settle on its new configuration within ($seconds) s: waiting on ($what). The new settings \(parameters, stopDelay\) are applied and stay; the database image was not changed" } else { $"cluster/($app)-db did not settle on its new parameters within ($seconds) s: waiting on ($what). The new parameters are applied and stay; the database image was not changed" })}
		}
		sleep 3sec
	}
}

# The commands of hooks.afterJobs, in the app's folder, told where the release is.
export def run-hooks [hooks: list, app_dir: string, context: string, namespace: string, app: string, --lease: string = ""] {
	for h in $hooks {
		print $"node: (stamp) hook: ($h | str join ' ')"
		let r = (with-env {NODE_CONTEXT: $context, NODE_NAMESPACE: $namespace, NODE_APP: $app} { do { cd $app_dir; ^$h.0 ...($h | skip 1) } | complete })
		if ($r.stdout | str trim | is-not-empty) { print ($r.stdout | str trim --right) }
		if $r.exit_code != 0 { error make {msg: $"hook ($h | str join ' ') failed: ($r.stderr | str trim)"} }
		# the namespace's Lease renewed after each hook (a hook has no time limit of its own)
		if $lease != "" { nslease renew $namespace $lease }
	}
}

# --- quiesce (PRONTO-740 S4c): the writers held at 0 while the schema moves ---


# What a Deployment's annotation recorded, as written, or null when it carries none.
def held-value [d: record]: nothing -> any {
	let held = ($d | get -o metadata.annotations | default {} | transpose key value | where key == $quiesced_annotation)
	if ($held | is-empty) { null } else { $held | first | get value }
}

# A recorded replica count: a non-negative integer, else an error naming the Deployment.
def parse-held [name: string, value: string]: nothing -> int {
	let n = (try { $value | into int } catch { null })
	if $n == null or $n < 0 { error make {msg: $"deployment/($name) records '($value)' in ($quiesced_annotation), not a replica count"} }
	$n
}

# `quiesce.when`'s word, asked in the app's folder like a hook: exactly one of quiesce, skip or busy; anything else, or a failed
# command, fails the release before anything is scaled.
export def quiesce-ask [when: list<string>, app_dir: string, context: string, namespace: string, app: string]: nothing -> string {
	print $"node: (stamp) quiesce: asking ($when | str join ' ')"
	let r = (with-env {NODE_CONTEXT: $context, NODE_NAMESPACE: $namespace, NODE_APP: $app} { do { cd $app_dir; ^$when.0 ...($when | skip 1) } | complete })
	if $r.exit_code != 0 { error make {msg: $"quiesce.when ($when | str join ' ') failed: ($r.stderr | str trim)"} }
	let word = ($r.stdout | str trim)
	if $word not-in [quiesce skip busy] { error make {msg: $"quiesce.when ($when | str join ' ') answered '($word)', not one of quiesce, skip or busy"} }
	$word
}

# Records each named Deployment's replicas in its annotation, in the same patch that sets them to 0, then waits (one deadline of
# `seconds` for all) until no pod of any is left. A Deployment that is absent is neither scaled nor waited for. Answers the names
# it scaled. Every Deployment is read before any is written, so a failed read scales nothing; a failure part-way leaves the
# annotations that were written, which `unquiesce` puts back.
export def quiesce-stop [names: list<string>, namespace: string, seconds: int]: nothing -> list<string> {
	# for loops, not `each`: an error raised inside an `each` closure loses its message
	mut checked = []
	for n in $names {
		let r = (^kubectl get deployment $n -n $namespace --ignore-not-found -o json | complete)
		if $r.exit_code != 0 { error make {msg: $"reading deployment/($n) in ($namespace) failed: ($r.stderr | str trim)"} }
		if ($r.stdout | str trim | is-empty) {
			print $"node: (stamp) quiesce: deployment/($n) is not in ($namespace): nothing to stop"
			continue
		}
		let d = ($r.stdout | from json)
		# one a failed release left held keeps its record: the 0 it reads now is ours, not the app's
		let held = (held-value $d)
		let replicas = if $held != null { parse-held $n $held } else { $d.spec.replicas }
		let selector = ($d | get -o spec.selector.matchLabels | default {} | items {|k, v| $"($k)=($v)" } | str join ",")
		# an empty selector would list every pod of the namespace: the Deployment cannot be waited for
		if ($selector | is-empty) { error make {msg: $"deployment/($n) has no spec.selector.matchLabels, so its pods cannot be told from the namespace's"} }
		$checked = ($checked | append {name: $n, replicas: $replicas, selector: $selector})
	}
	let live = $checked
	if ($live | is-empty) { return [] }
	print $"node: (stamp) quiescing ($live | get name | str join ', ') \(($live | get replicas | str join ', ')\)"
	for d in $live {
		let patch = ({metadata: {annotations: {($quiesced_annotation): ($d.replicas | into string)}}, spec: {replicas: 0}} | to json --raw)
		kubectl-ok patch deployment $d.name -n $namespace --type merge -p $patch
	}
	let deadline = ((date now) + ($seconds * 1sec))
	for d in $live {
		loop {
			let pods = (kubectl-json get pods -n $namespace -l $d.selector | get items)
			if ($pods | is-empty) { break }
			if (date now) > $deadline { error make {msg: $"deployment/($d.name) still has ($pods | length) pod\(s\) after ($seconds) s of quiesce"} }
			sleep 2sec
		}
	}
	$live | get name
}

# Puts each Deployment of the namespace that carries the annotation back to its recorded replicas, and drops the annotation in
# the same patch. `only` limits it to those names (a release's own); empty, every annotated one. Every one is tried even when
# one fails (or records something that is no count); answers the names put back, or fails naming those that were not.
export def unquiesce [namespace: string, --only: list<string> = []]: nothing -> list<string> {
	let held = (kubectl-json get deployments -n $namespace | get items
		| where {|d| ($only | is-empty) or $d.metadata.name in $only }
		| each {|d| {name: $d.metadata.name, value: (held-value $d)} } | where value != null)
	let results = ($held | each {|h|
		try {
			let replicas = (parse-held $h.name $h.value)
			print $"node: (stamp) putting deployment/($h.name) back to ($replicas) replicas"
			let patch = ({metadata: {annotations: {($quiesced_annotation): null}}, spec: {replicas: $replicas}} | to json --raw)
			let p = (^kubectl patch deployment $h.name -n $namespace --type merge -p $patch | complete)
			{name: $h.name, ok: ($p.exit_code == 0), why: ($p.stderr | str trim)}
		} catch {|e| {name: $h.name, ok: false, why: $e.msg} }
	})
	let failed = ($results | where not ok)
	if ($failed | is-not-empty) { error make {msg: $"could not put back the replicas of ($failed | each {|f| $'($f.name): ($f.why)' } | str join '; ')"} }
	$results | each {|r| $r.name }
}

# `unquiesce` again while the API answers badly: a failure of the release is likely a dropped tunnel or API, and the restore is
# idempotent. The last failure is the error.
def unquiesce-retry [namespace: string, only: list<string>, --tries: int = 5, --wait: duration = 3sec]: nothing -> any {
	mut last = ""
	for i in 1..$tries {
		let r = (try { {ok: true, back: (unquiesce $namespace --only $only)} } catch {|e| {ok: false, msg: $e.msg} })
		if $r.ok { return $r.back }
		$last = $r.msg
		print -e $"node: (stamp) putting the quiesced Deployments back failed \(($i) of ($tries)\): ($last)"
		if $i < $tries { sleep $wait }
	}
	error make {msg: $last}
}

# After step 12's apply: a quiesced Deployment the render gave no replicas stays at 0 under a client-side apply, so one at 0 goes
# back to its recorded count (the record stays until its rollout has passed).
def ensure-replicas [names: list<string>, namespace: string] {
	for n in $names {
		let d = (kubectl-json get deployment $n -n $namespace)
		let held = (held-value $d)
		if $held != null and ($d.spec.replicas? | default 0) == 0 and (parse-held $n $held) > 0 {
			print $"node: (stamp) deployment/($n) came out of the apply at 0 replicas: putting back ($held)"
			kubectl-ok patch deployment $n -n $namespace --type merge -p ({spec: {replicas: (parse-held $n $held)}} | to json --raw)
		}
	}
}

# The database's roles, reconciled by CloudNativePG: crud logs in as authenticator, whose memberships
# name the schema's token roles, which the Jobs create. An attempt made before they stood gave up and
# is made again only when the Cluster changes, so the release changes it.
#
# `also` names the managed roles beyond authenticator that must stand too: the lake writer's login (events), which CloudNativePG reconciles from a Secret the External Secrets Operator makes,
# so one that came first can stand in `cannotReconcile` while the pending list is empty; the writer started on it would restart on a failed login until its rollout timed out.
def wait-roles [app: string, namespace: string, seconds: int, --also: list<string> = []] {
	let cluster = $"cluster.postgresql.cnpg.io/($app)-db"
	kubectl-ok annotate $cluster -n $namespace --overwrite $"pronto.dev/roles-restated=(date now | into int)"
	print $"node: (stamp) waiting for ($cluster) to reconcile its managed roles"
	let deadline = ((date now) + ($seconds * 1sec))
	loop {
		let roles = (kubectl-json get $cluster -n $namespace | get status.managedRolesStatus? | default {})
		let reconciled = ($roles.byStatus?.reconciled? | default [])
		if (runtime roles-reconciled $roles) and ($also | all {|r| $r in $reconciled }) { return }
		if (date now) > $deadline { error make {msg: $"($cluster) has not reconciled its managed roles: ($roles | to nuon)"} }
		sleep 3sec
	}
}

# The service role's token, for the runtime services that read one: signed with the stack's own secret.
def apply-service-token [app: string, namespace: string] {
	kubectl-ok wait --for=condition=Ready $"externalSecret/($app)-auth-secrets" -n $namespace --timeout=120s
	let secret = (kubectl-json get secret $"($app)-auth-secrets" -n $namespace | get data.PGRST_JWT_SECRET | decode base64 | decode)
	let token = ($secret | ^deno run --no-config (runtime dir | path join k8s service-token.ts) | str trim)
	{apiVersion: "v1", kind: "Secret", metadata: {name: $"($app)-service-token", namespace: $namespace}, data: {SERVICE_JWT: ($token | encode base64)}}
		| to json | kubectl-ok apply --server-side --field-manager=pronto-runtime -f -
}

# Every pod of the release's components runs with its Dapr sidecar: one the injector let through bare is a failed release.
def check-daprd [app: string, namespace: string, components: list<string>] {
	let bare = (kubectl-json get pods -n $namespace -l $"app.kubernetes.io/name=($app),app.kubernetes.io/component in \(($components | str join ',')\)" --field-selector=status.phase=Running | get items
		| where {|p| $p.metadata.deletionTimestamp? == null and not ($p.spec.containers.name | any {|c| $c == "daprd" }) }
		| get metadata.name)
	if ($bare | is-not-empty) { error make {msg: $"Pods running without their Dapr sidecar: ($bare | str join ', ')"} }
}

# The door is public and dials its own Dapr sidecar, with `dapr-app-id` set on every route (Dapr takes the target from that
# header before it reads a `/v1.0/invoke/<id>/` path, so the path never picks a service). Its `/crud/v1.0/metadata` must be
# the doorguard's own 404 (not PostgREST's `PGRST125`), never the sidecar's metadata (a 200 JSON body with `"runtimeVersion"`), and no Dapr API
# path may reach the sidecar or another service: explicit invocation of the door's own service (`/crud/v1.0/invoke/caddy/method/health`,
# which would answer `ok`), the same path spelled with encoded dots and slashes, a `..` out of the prefix (sent as is), and the
# other prefixes that strip and pass the rest on (`/img`, `/blobs`), also spelled in upper case (the door's matchers ignore case). Every guarded probe must answer the doorguard's own 404 (its `doorguard` body, or empty from an older doorguard); the others
# fail on a 200 with the sidecar's metadata or a service's bare `ok`. A curl failure, a timeout or any 5xx fails the release
# (inconclusive is a failure). Nothing here depends on DNS: the probes dial the Envoy Gateway data-plane Service of the release's
# Gateway through a `kubectl port-forward` and plain HTTP with the public `Host` (the way the node's cloudflared dials it; the
# Gateway has no HTTPS listener). A preview with no public host of its own has nothing to ask.
export def door-probes [] {
	[
		{path: "/crud/v1.0/metadata", as_is: false, strict: true, guard: true}
		{path: "/crud/v1.0/invoke/caddy/method/health", as_is: false, strict: true, guard: true}
		{path: "/crud/v1.0/invoke/auth/method/auth/health", as_is: false, strict: true, guard: true}
		{path: "/crud/v1.0/%2e/invoke/caddy/method/health", as_is: false, strict: false}
		{path: "/crud/v1.0%2Finvoke%2Fcaddy%2Fmethod%2Fhealth", as_is: false, strict: false}
		{path: "/crud/x/../v1.0/invoke/caddy/method/health", as_is: true, strict: false}
		{path: "/crud/%2e%2e/v1.0/metadata", as_is: true, strict: false}
		{path: "/img/v1.0/metadata", as_is: false, strict: false, guard: true}
		{path: "/img/v1.0-alpha1/metadata", as_is: false, strict: false, guard: true}
		{path: "/blobs/v1.0/metadata", as_is: false, strict: false, guard: true}
		{path: "/blobs/v1.0-alpha1/metadata", as_is: false, strict: false, guard: true}
		{path: "/electric/v1.0/metadata", as_is: false, strict: false, guard: true}
		# Caddy's path matchers ignore case, so the upper-case spellings must meet the guard too (PRONTO-916): a case-sensitive guard
		# lets `/CRUD/v1.0/metadata` through to the sidecar as `/v1.0/metadata`. Each must be the door's own 404.
		{path: "/CRUD/v1.0/metadata", as_is: false, strict: true, guard: true}
		{path: "/Img/v1.0-alpha1/metadata", as_is: false, strict: false, guard: true}
		{path: "/BLOBS/v1.0/metadata", as_is: false, strict: false, guard: true}
	]
}

# Waits until the port-forward `pid` answers on `port`; fails with kubectl's message when it died or never did.
def wait-forward [pid: int, port: int, log: string, --seconds: int = 30] {
	let deadline = ((date now) + ($seconds * 1sec))
	loop {
		let up = ((^kill -0 $pid | complete).exit_code == 0)
		if $up and (tunnel answers $port) { return }
		if not $up { error make {msg: $"the door check's kubectl port-forward closed: (open --raw $log | str trim)"} }
		if (date now) > $deadline { error make {msg: $"the door check's kubectl port-forward did not answer on 127.0.0.1:($port) in ($seconds) s: (open --raw $log | str trim)"} }
		sleep 250ms
	}
}

# What a guard probe's 404 body must be (PRONTO-1462): the doorguard's own, `doorguard`, or empty, which a door built from an app whose
# doorguard pin is older still answers (an app takes the new body only when its pin moves, so a release must not fail on the old one).
# PostgREST's PGRST125 (a JSON body) or any proxied 404 is neither: the guard did not answer. Returns why not, or "" when it did.
export def guard-body-refusal [body: string]: nothing -> string {
	let text = ($body | str trim)
	if $text in ["" "doorguard"] { "" } else { "that is not the doorguard's 404 (its body is `doorguard`, or empty from an older doorguard)" }
}

# The probes, each through `http://127.0.0.1:<port>` with the public Host; the first that fails ends the check.
def run-door-probes [node: record, port: int, --address: string = "127.0.0.1"]: nothing -> int {
	let file = (mktemp --tmpdir-path (scratch temp-dir) door.XXXXXX | str trim)
	mut asked = 0
	try {
		for probe in (door-probes) {
			let url = $"http://($address):($port)($probe.path)"
			let args = (if $probe.as_is { ["--path-as-is"] } else { [] })
			let r = (^curl -s -m 20 ...$args -H $"Host: ($node.host)" -o $file -w "%{http_code}" $url | complete)
			if $r.exit_code != 0 { error make {msg: $"the door check could not ask ($probe.path) of ($node.host): curl exit ($r.exit_code), so the door cannot be certified"} }
			let body = (try { open --raw $file } catch { "" })
			let status = ($r.stdout | str trim)
			# /img and /blobs are the door's routes to imgproxy and the blob store, which an app may not run: there Caddy answers a 5xx for the
			# upstream that is absent, which reaches neither the sidecar nor a service (the leak check below still runs on any answer).
			let lenient = ($probe.lenient? | default false)
			if ($status =~ '^5\d\d$' and not $lenient) or $status !~ '^\d{3}$' { error make {msg: $"the door check could not ask ($probe.path) of ($node.host): it answered ($status), so the door cannot be certified"} }
			if $status == "200" and (($body =~ '"runtimeVersion"') or ($body =~ '"appConnectionProperties"') or (($body | str trim) == "ok")) {
				error make {msg: $"the door reaches the Dapr API: ($node.host)($probe.path) answered 200 with ($body | str substring 0..200); the caddy Dapr configuration did not take"}
			}
			# The plain spellings answer 404, and the guarded ones (every `guard: true` probe, /crud's included) the doorguard's own, body
			# checked below: a door without the guard cannot be built (push.nu), so PostgREST's PGRST125 is no longer taken for it.
			# The normalized ones are cleaned by Caddy before they route (a redirect to the clean path, or the file server): they only
			# must not reach the sidecar or a service.
			if $probe.strict and $status != "404" {
				error make {msg: $"the door's ($probe.path) answered ($status), not the doorguard's 404: ($body | str substring 0..200)"}
			}
			# A Dapr API path under any guarded prefix is the door's own 404 (doorguard): never a proxied answer, whatever the app runs.
			if ($probe.guard? | default false) and $status != "404" {
				error make {msg: $"the door's ($probe.path) answered ($status), not the door's own 404: the doorguard block is missing from its Caddyfile"}
			}
			if ($probe.guard? | default false) {
				let why = (guard-body-refusal $body)
				if ($why | is-not-empty) { error make {msg: $"the door's ($probe.path) answered 404, ($why): ($body | str substring 0..200)"} }
			}
			$asked = $asked + 1
		}
	} catch {|e|
		rm -f $file
		error make {msg: $e.msg}
	}
	rm -f $file
	$asked
}

export def check-door [node: record, gateway: string, --direct] {
	if ($node.preview | is-not-empty) and (($node.hosts | get -o $node.preview | default "") | is-empty) { return }
	# The Gateway's own data-plane Service where Envoy Gateway makes one per Gateway; on the node the Gateways of every app are
	# merged into the one Service of the GatewayClass (`pronto-gateway`, owning-gatewayclass=eg), which then serves this host.
	let own = $"gateway.envoyproxy.io/owning-gateway-name=($gateway),gateway.envoyproxy.io/owning-gateway-namespace=($node.namespace)"
	let shared = $"gateway.envoyproxy.io/owning-gatewayclass=($node.environment.gatewayClassName)"
	let by_gateway = (kubectl-json get service -n envoy-gateway-system -l $own | get items)
	let selector = (if ($by_gateway | is-empty) { $shared } else { $own })
	let services = (if ($by_gateway | is-empty) { kubectl-json get service -n envoy-gateway-system -l $shared | get items } else { $by_gateway })
	if ($services | is-empty) { error make {msg: $"the door check found no Envoy Gateway Service for Gateway ($gateway) in ($node.namespace) \(envoy-gateway-system, ($selector)\), so the door cannot be certified"} }
	let service = ($services | first)
	let remote = ($service.spec.ports | first | get port)
	# In the builder pod (--direct) the Service's ClusterIP is dialled as it is: no port-forward, so no right to forward into the gateway's namespace.
	if $direct {
		let ip = ($service.spec.clusterIP? | default "")
		if not ($ip =~ '^[0-9.]+$') { error make {msg: $"the door check found no ClusterIP on the Envoy Gateway Service ($service.metadata.name): it cannot be dialled from the pod"} }
		let asked = (run-door-probes $node $remote --address $ip)
		print $"node: (stamp) the door's Dapr API is closed: ($asked) probes under /crud, /img, /blobs and /electric answer no sidecar and no service"
		return
	}
	let local = (tunnel free-ports 1 | first)
	let log = (mktemp --tmpdir-path (scratch temp-dir) door-forward.XXXXXX | str trim)
	let started = (^sh -c 'kubectl port-forward -n envoy-gateway-system "$1" "$2:$3" >"$4" 2>&1 & echo $!' sh $"service/($service.metadata.name)" $local $remote $log | complete)
	if $started.exit_code != 0 { rm -f $log; error make {msg: $"kubectl port-forward did not start: ($started.stderr | str trim)"} }
	let pid = ($started.stdout | str trim | into int)
	let asked = (try {
		wait-forward $pid $local $log
		run-door-probes $node $local
	} catch {|e|
		^kill $pid | complete | ignore
		rm -f $log
		error make {msg: $e.msg}
	})
	^kill $pid | complete | ignore
	rm -f $log
	print $"node: (stamp) the door's Dapr API is closed: ($asked) probes under /crud, /img, /blobs and /electric answer no sidecar and no service"
}

# The commit an app's folder is, "" when it is none: a dirty one (modified or untracked files under the app) was not built from
# HEAD, and its record would make cd skip a release of what HEAD is.
def tree-commit [app_dir: string]: nothing -> string {
	let dirty = (do { cd $app_dir; ^git status --porcelain -- . } | complete | if $in.exit_code == 0 { $in.stdout | str trim | is-not-empty } else { true })
	if $dirty { "" } else { do { cd $app_dir; ^git rev-parse HEAD } | complete | if $in.exit_code == 0 { $in.stdout | str trim } else { "" } }
}

# What the namespace records of its release (`pronto-release`), {} where nothing was recorded.
def recorded-release [ns: string]: nothing -> record {
	let r = (^kubectl get configmap pronto-release -n $ns --ignore-not-found -o json | complete)
	if $r.exit_code != 0 { error make {msg: $"reading the recorded release of ($ns) failed: ($r.stderr | str trim)"} }
	if ($r.stdout | str trim | is-empty) { {} } else { $r.stdout | from json | get -o data | default {} }
}

# The record of what runs: `sha` (what `--serving` prints, empty for a tree that was not a commit), and `verified`, empty
# until the app's cd has checked the public site for it (`--verified`).
export def record-release [app_dir: string, node: record, pushed: record, --tenant] {
	let git_root = (do { cd $app_dir; ^git rev-parse --show-toplevel } | complete)
	let sha = (tree-commit $app_dir)
	let pin = if $git_root.exit_code == 0 { $git_root.stdout | str trim | path join .github node-engine.pin } else { "" }
	# The pin is a regular file in a real `.github` folder (a link at either place would carry whatever it points at into the namespace's ConfigMap, which a tenant reads)
	# and a commit's 40 hex digits: anything else records nothing.
	let pin_dir = if ($pin | is-not-empty) { $pin | path dirname } else { "" }
	let engine = if ($pin | is-not-empty) and ($pin_dir | path type) == "dir" and ($pin | path type) == "file" { (open --raw $pin | str trim) | if $in =~ '^[0-9a-f]{40}$' { $in } else { "" } } else { "" }
	let images = ($pushed | items {|svc, p| [$svc $"($p.tag)@($p.digest)"] } | into record)
	apply-objects [{
		apiVersion: "v1", kind: "ConfigMap"
		metadata: {name: "pronto-release", namespace: $node.namespace}
		# a tenant's release says which app it is (`app`): the namespace's one app, which the next release of it checks (tenant.nu check-namespace)
		data: ({sha: $sha, verified: "", pruned: "", prune_error: "", pin: (runtime version), enginePin: $engine, images: ($images | to json --raw), at: (date now | format date "%Y-%m-%dT%H:%M:%S%z")} | merge (if $tenant { {app: $node.name} } else { {} }))
	}]
}

# `verified` emptied in the namespace's record before a release changes what serves; an absent record needs none.
def invalidate-verified [ns: string] {
	let r = (^kubectl patch configmap pronto-release -n $ns --type merge -p '{"data":{"verified":""}}' | complete)
	if $r.exit_code != 0 and not ($r.stderr =~ "NotFound") { error make {msg: $"invalidating the verified record of ($ns) failed: ($r.stderr | str trim)"} }
}

# The registry lease renewed. Before the push (and until the images are pushed) a failure stops the release, as nothing is live; after
# the release is applied a failure is a warning, never a failure of a release that is live (the
# lease's hour is the margin, and the next renewal tries again).
def renew-lease [node: record, lease: string, --before-live] {
	if $lease == "" { return }
	if $before_live {
		# Nothing is live yet: a lease that cannot be renewed would let a collector take this release for dead mid-push, so it stops
		# here, after the tries registry.nu's `lease-renew-tries` makes.
		registry lease-renew-tries $node.build $lease
		return
	}
	try { registry lease-renew $node.build $lease } catch {|e| print -e $"node: (stamp) warning: the registry lease ($lease) was not renewed: ($e.msg)" }
}

# What the prune did, in the release's ConfigMap: `pruned` "true", "false" or "pending" (the collection was deferred, to be retried), and `prune_error` (empty on success).
export def record-prune [node: record, failure: any, pending: string = ""] {
	let data = if $failure != null { {pruned: "false", prune_error: ($failure | into string | str substring 0..499)} } else if ($pending | is-not-empty) { {pruned: "pending", prune_error: $"collection deferred: ($pending)" } } else { {pruned: "true", prune_error: ""} }
	kubectl-ok patch configmap pronto-release -n $node.namespace --type merge -p ({data: $data} | to json --raw) --request-timeout=20s
}

# --- the release ---

# Builds the images on the node's buildkitd and answers what was pushed by service: {tag, digest}, the
# database's tag being its Postgres major. The tag is `release`, a preview's name, or `check`.
def build-images [app_info: record, node: record, fwd: record, services: list<string>, tag: string, lease: string]: nothing -> record {
	push images $app_info.dir $node $fwd $services $tag $lease
}

# The tools a release runs, which an app pins in its mise (kubectl, sops, crane, docker, buildx): a missing
# one fails here, before anything is built, not halfway.
export def require-tools [tools: list<string>] {
	let missing = ($tools | where {|t| which $t | is-empty })
	if ($missing | is-not-empty) { error make {msg: $"missing on the PATH: ($missing | str join ', '): the app's mise pins them, see node/README.md"} }
}

# A namespace that exists is the release's own only if it says so: `pronto.dev/release=<app>`, and the
# preview's name for a preview. An unlabelled one (made by hand, or by another tool) is refused for
# --delete always, and for a release unless `adopt` says the release may take it (its Namespace object
# then labels it).
export def check-ownership [app: string, node: record, --adopt, --delete] {
	# Absent is a successful, empty answer; a failed read (timeout, denied, API down) is never taken for absent,
	# since the write that follows would then change or delete a namespace whose owner was not looked at.
	let r = (^kubectl get namespace $node.namespace --ignore-not-found -o json | complete)
	if $r.exit_code != 0 { error make {msg: $"reading namespace ($node.namespace) failed, so its owner is unknown: ($r.stderr | str trim)"} }
	if ($r.stdout | str trim | is-empty) { return }
	let labels = ($r.stdout | from json | get metadata.labels? | default {})
	let owned = (($labels | get -o "pronto.dev/release") == $app) and (($node.preview | is-empty) or (($labels | get -o "pronto.dev/preview") == $node.preview))
	if $owned { return }
	if $adopt and not $delete { print $"node: (stamp) adopting namespace ($node.namespace): the release labels it"; return }
	error make {msg: $"namespace ($node.namespace) exists but is not labelled pronto.dev/release=($app)(if ($node.preview | is-not-empty) { $' and pronto.dev/preview=($node.preview)' } else { '' }): it is not this release's to (if $delete { 'delete' } else { 'change; --adopt takes it' })"}
}

# `--schema-from <namespace>` reads the live database there: a namespace that is not the preview's own and not another
# preview, holding the app's database cluster with a primary. Read-only. (Bonk's production namespace never carried the
# release's label, so the label is not asked.) Answers the cluster.
export def check-schema-source [app: string, node: record, from: string] {
	if $from == $node.namespace { error make {msg: $"--schema-from ($from) is the preview's own namespace: name the live one"} }
	let ns = (^kubectl get namespace $from --ignore-not-found -o json | complete)
	if $ns.exit_code != 0 { error make {msg: $"reading namespace ($from) failed, so the schema to copy is unknown: ($ns.stderr | str trim)"} }
	if ($ns.stdout | str trim | is-empty) { error make {msg: $"--schema-from names the namespace ($from), which does not exist"} }
	let preview_of = ($ns.stdout | from json | get metadata.labels? | default {} | get -o "pronto.dev/preview")
	if $preview_of != null { error make {msg: $"--schema-from names ($from), a preview's namespace: name the live one"} }
	let cluster = (^kubectl get $"cluster.postgresql.cnpg.io/($app)-db" -n $from --ignore-not-found -o json | complete)
	if $cluster.exit_code != 0 { error make {msg: $"reading the database cluster ($app)-db in ($from) failed: ($cluster.stderr | str trim)"} }
	if ($cluster.stdout | str trim | is-empty) { error make {msg: $"--schema-from names ($from), which has no database cluster ($app)-db"} }
	let primary = ($cluster.stdout | from json | get -o status.currentPrimary | default "")
	if ($primary | is-empty) { error make {msg: $"the database cluster ($app)-db in ($from) names no primary to read the schema from"} }
}

# What the remote shell of a database call prints after the command's own output: `<done> <status>` on a line of its own.
# `kubectl exec` drops the tail of a call's stdout, with exit 0, when the process exits while the client is still reading:
# the apiserver and kubelet close the stream with output unsent (a large pg_dump arrived short on every try
# with a client that pauses between reads, over both protocols, from this Mac and from the node; a client reading at full
# speed lost nothing). Bonk's rc copy took it on its whole pgroll dump: the cut fell in the last row, the next statement of the
# copy became that row's tail, and psql refused the JSON. What is lost is the end, so an output that does not end in this line
# is a short one.
export const db_exec_done = "pronto-db-exec-done"

# The remote shell's script: the command ("$@"), then the closing line with its status, then two seconds with the stream open
# (the loss is of what was unread when the process exits, so the process outlives the end of the output), then the status as
# kubectl's own exit.
export const db_exec_script = "\"$@\"; s=$?; printf '\\n%s %s\\n' pronto-db-exec-done \"$s\"; sleep 2; exit \"$s\""

# The same shell for a dump, with two changes. The command's output is gzipped and base64'd in the pod before it crosses kubectl
# exec (the command's own status kept: a pipe would hide it), and the shell does not exit after its closing line: it waits for
# its stdin to end, which the client closes only after it has read that line (db_dump_client). The loss the comment above
# describes is of what the client has not read when the remote process exits; with the exit held until the client has the last
# line there is nothing unread to lose, so no sleep and no guess at how long to wait. The gzip is kept for what it adds: a
# tenth of the bytes, and a CRC and length that say a stream was damaged as well as cut.
export const db_exec_pack_script = "for c in gzip base64 tr; do command -v $c >/dev/null || exit 127; done; exec 4>&1; s=$( { { \"$@\"; echo $? >&3; } | gzip -c | base64 | tr -d '\\n' >&4; } 3>&1 ); s=${s:-255}; printf '\\n%s %s\\n' pronto-db-exec-done \"$s\"; cat >/dev/null; exit \"$s\""

# The client side of a dump, a POSIX sh script (`sh -c <script> sh <namespace> <pod> <remote script> <ticks> <grace> <command>...`):
# kubectl exec writes to a file while its stdin is a waiter that ends when the closing line is in that file, or kubectl is gone, or the
# directory is gone, or <ticks> sleeps of 0.2 s have passed (then the remote reads EOF, exits, and what arrived is judged as any short
# read is). The waiter then touches `closed`, and a kubectl that has not exited <grace> sleeps of 0.2 s after that (counted from the
# waiter's end, so a slow tail and grep in the waiter never shorten it) is killed by its saved pid, with KILL a few ticks after TERM:
# the stall a closed stdin does not end, so the attempt is a short read too. kubectl keeps the pipe as its stdin through fd 5, since a
# background command in dash or ash is given /dev/null before an explicit `<&0` applies. Prints what arrived, kubectl's stderr on its
# own, and exits with kubectl's status. The output, the error and the status live in one private directory (mktemp -d under
# TMPDIR: nothing in it exists before kubectl runs, so no other account can plant a link there), removed on every exit, and on HUP,
# INT and TERM, so a cancelled release leaves no dump on the runner.
export const db_dump_client = "d=$(mktemp -d \"${TMPDIR:-/tmp}/pronto-dump.XXXXXX\") || exit 1; trap 'p=$(cat \"$d/pid\" 2>/dev/null); [ -e \"$d/fin\" ] || [ -z \"$p\" ] || kill \"$p\" 2>/dev/null; rm -rf \"$d\"' EXIT; trap 'exit 129' HUP; trap 'exit 130' INT; trap 'exit 143' TERM; out=$d/out; err=$d/err; fin=$d/fin; ns=$1; pod=$2; script=$3; lim=$4; grace=$5; shift 5; { n=0; while [ ! -e \"$fin\" ] && [ -d \"$d\" ] && [ $n -lt $lim ] && ! tail -c 64 \"$out\" 2>/dev/null | grep -q 'pronto-db-exec-done [0-9]'; do sleep 0.2; n=$((n+1)); done; : > \"$d/closed\"; } | { exec 5<&0; kubectl exec -i -n \"$ns\" \"$pod\" -c postgres -- sh -c \"$script\" sh \"$@\" <&5 5<&- >\"$out\" 2>\"$err\" & echo $! >\"$d/pid\"; wait $!; { echo $? >\"$fin\"; } 2>/dev/null; } & pipe=$!; ( while [ ! -e \"$fin\" ] && [ -d \"$d\" ] && [ ! -e \"$d/closed\" ]; do sleep 0.2; done; n=0; while [ ! -e \"$fin\" ] && [ -d \"$d\" ] && [ $n -lt $grace ]; do sleep 0.2; n=$((n+1)); done; [ -d \"$d\" ] && [ ! -e \"$fin\" ] || exit 0; p=$(cat \"$d/pid\" 2>/dev/null); kill \"$p\" 2>/dev/null; n=0; while [ ! -e \"$fin\" ] && kill -0 \"$p\" 2>/dev/null && [ $n -lt 10 ]; do sleep 0.2; n=$((n+1)); done; [ -e \"$fin\" ] || kill -9 \"$p\" 2>/dev/null ) & wait $pipe; rc=$(cat \"$fin\") || exit 1; cat \"$out\"; cat \"$err\" >&2; exit \"$rc\""

# PRONTO-5348: a pod of Electric 1.8.1 whose database login is refused stays Ready (its probe takes any answer from 200 to 399, and Electric answers 202 {"status":"waiting"} until it
# is connected), so `rollout status` passes while players get no live updates. Step 13a asks Electric itself; pronto's probe is left alone, since a stricter one would take Electric out
# of its Service at each short database break. Every call is bounded like the evidence's reads: python3 kills a kubectl that hangs, and without python3 the step fails at once, since
# kubectl's own --request-timeout does not bound an exec that the server keeps open. A call whose answer is not whole (kubectl exec loses the end of a stream with exit 0, see
# db_exec_script) is an answer not read. What the pod wrote is never printed, stderr of the exec included: only its length, kubectl's exit code and a few of kubectl's own words.
def --wrapped electric-kubectl [deadline: datetime, ...args: string]: nothing -> record {
	bounded-kubectl $deadline ...$args
}

def --wrapped electric-json [deadline: datetime, ...args: string]: nothing -> any {
	let r = (electric-kubectl $deadline ...$args -o json)
	if $r.exit_code != 0 { error make {msg: $"kubectl ($args | first 3 | str join ' '): (evidence-why $r)"} }
	$r.stdout | from json
}

# One Electric pod's answer: {pod, active, said}. Only a whole answer (the remote shell's closing line with status 0 after it) whose JSON has the status `active` is active.
def electric-ask [pod: string, namespace: string, deadline: datetime]: nothing -> record {
	let r = (electric-kubectl $deadline exec -n $namespace $pod -c electric --request-timeout=20s -- sh -c $db_exec_script sh curl -s -m 5 localhost:3000/v1/health)
	if $r.exit_code != 0 {
		let words = ([{p: 'container not found', w: "container not found"} {p: '(?i)forbidden', w: "forbidden"} {p: '(?i)unable to upgrade', w: "the connection could not be upgraded"}] | where {|x| $r.stderr =~ $x.p } | get w | str join ", ")
		return {pod: $pod, active: false, said: $"the read of the pod failed \(exit ($r.exit_code)(if $words == "" { "" } else { ": " + $words })\)"}
	}
	let out = $r.stdout
	let done = $"\n($db_exec_done) 0\n"
	if not ($out | str ends-with $done) {
		let n = ($out | lines | where {|l| $l | str starts-with $"($db_exec_done) " } | last 1 | get -o 0 | default "" | parse --regex '(\d+)' | get -o 0.capture0 | default "")
		return {pod: $pod, active: false, said: (if $n == "" { "the answer was not whole (kubectl exec lost its end), so it was not read" } else { $"curl failed in the pod \(status ($n)\)" })}
	}
	let body = ($out | str substring 0..<(($out | str length) - ($done | str length)))
	let status = (try { $body | from json | get status } catch { null })
	if $status == "active" { {pod: $pod, active: true, said: "active"} } else if ($status | describe) == "string" {
		{pod: $pod, active: false, said: (if $status in [waiting starting sleeping] { $"status '($status)'" } else { $"a status of ($status | str length) characters that is not one Electric names" })}
	} else { {pod: $pod, active: false, said: $"an answer of ($body | str length) characters that is not a status"} }
}

# One poll: {done, fatal, paused, said, pods}. `pods` are the ones not active. A Deployment at 0 replicas has no pod to ask: it passes only where nothing stopped it and nobody
# asked for a pod (the render asks for none, `asked`); one that carries the quiesce record, or that the render asks to run, was stopped by a release and not put back, which is the fault
# this step is for (`fatal`: waiting does not mend it). Otherwise the pods that are Running and not ending are asked (an old pod still ending beside the new one never is), and
# one active pod is enough: with a second replica Electric 1.8.1 answers `waiting` for as long as the first holds the database's advisory lock, by design (status_monitor.ex).
def electric-poll [name: string, namespace: string, app: string, asked: int, deadline: datetime]: nothing -> record {
	let d = (electric-json $deadline get deployment $name -n $namespace --request-timeout=20s)
	if ($d.spec?.replicas? | default 1) == 0 {
		let held = ($d.metadata?.annotations? | default {} | get -o $quiesced_annotation)
		if $held != null { return {done: false, fatal: true, paused: false, said: $"it is at 0 replicas and still carries ($quiesced_annotation)=(if ($held | into string) =~ '^\d{1,6}$' { $held } else { '(not a number)' }): a release stopped it and did not put it back, `release.nu --unquiesce` does", pods: []} }
		if $asked > 0 { return {done: false, fatal: true, paused: false, said: $"it is at 0 replicas but the render asks for ($asked): something stopped it that this release did not put back", pods: []} }
		return {done: true, fatal: false, paused: true, said: "0 replicas", pods: []}
	}
	let pods = (electric-json $deadline get pods -n $namespace -l $"app.kubernetes.io/name=($app),app.kubernetes.io/component=electric" --field-selector=status.phase=Running --request-timeout=20s | get items
		| where {|p| $p.metadata.deletionTimestamp? == null } | get metadata.name)
	if ($pods | is-empty) { return {done: false, fatal: false, paused: false, said: "no running pod of it that is not ending", pods: []} }
	let answers = ($pods | each {|p| electric-ask $p $namespace $deadline })
	{done: ($answers | any {|a| $a.active }), fatal: false, paused: false, said: ($answers | each {|a| $"($a.pod): ($a.said)" } | str join "; "), pods: ($answers | where {|a| not $a.active } | get pod)}
}

# What Electric's log says, for the failure's message: never the text. What an app wrote is not printed (a shape's `where` clause holds the reader's values, which no mask knows), so the
# last 20 lines go masked to the evidence folder (`evidence-keep`, mode 0600) and the message holds the path and the line count; where that cannot be done it says so and prints none.
# Whether the lines show a refused login is decided here and only that one fact leaves: the words of the refusal, or its SQLSTATE beside FATAL, pg_code or SQLSTATE.
def electric-log [pod: string, namespace: string, deadline: datetime, evidence: record]: nothing -> record {
	if $evidence.keep == "" { return {text: "its log was not read: the evidence is off or this release has nowhere lasting to write", refused: false} }
	let r = (electric-kubectl $deadline logs $pod -n $namespace -c electric --tail=20 --request-timeout=20s)
	if $r.exit_code != 0 { return {text: $"its log could not be read: (evidence-why $r)", refused: false} }
	let lines = ($r.stdout | lines | where {|l| $l | str trim | is-not-empty })
	if ($lines | is-empty) { return {text: "its log is empty", refused: false} }
	let refused = ($lines | any {|l| $l =~ '(?i)not permitted to log in|password authentication failed|\b(?:FATAL|pg_code|PG code|SQLSTATE)\b\D{0,12}\b(?:28000|28P01)\b|no pg_hba\.conf entry' })
	let m = (mask-child ($lines | str join "\n") "log" ((date now) + 20sec))
	if not $m.ok { return {text: $"its log was not kept: ($m.why), so no log text is printed", refused: $refused} }
	let name = $"pronto-evidence-($namespace)-($pod)-(date now | format date '%Y%m%dT%H%M%S')-($nu.pid).log"
	let w = (evidence-keep $evidence.keep $name $m.text 10.0)
	if $w.ok { {text: $"its last ($lines | length) log lines are in ($evidence.keep | path join $name) \(masked, mode 0600)", refused: $refused} } else { {text: $"its log was not kept \(writing ($evidence.keep) failed: ($w.why)), so no log text is printed", refused: $refused} }
}

# Step 13a, after the rollouts: Electric answers `active` on /v1/health, for `seconds` at most (polled every 3 s). Otherwise the release fails, naming Electric's last status and the
# file its last log lines were kept in, and the failure path undoes the Deployments and puts the quiesced ones back as it does for a rollout that did not finish: it does not repair a login, which is
# the Cluster's, and the message says so when the log shows one refused. A tenant's release is not asked (its publisher has no known right to exec in a pod, and is not widened). The
# Lease is renewed before and after; it lasts at least 2 * (5 * waits.rollout) + 300 s (nslease duration-for), so the wait fits in it.
export def check-electric [app: string, namespace: string, seconds: int, lease: string, evidence: record, deployments: list] {
	let name = $"($app)-electric"
	# an app whose render has no Electric: nothing is asked, no call is made
	let rendered = ($deployments | where {|d| $d.metadata.name == $name })
	if ($rendered | is-empty) { return }
	let asked = ($rendered | first | get -o spec.replicas | default 1)
	if $evidence.tenant { print $"node: (stamp) ($name): not asked whether it is active: a tenant's publisher has no right to read inside a pod"; return }
	let python = ($env.PRONTO_EVIDENCE_PYTHON? | default "python3")
	if (which $python | is-empty) { error make {msg: $"($name) cannot be asked whether it is active: ($python) is missing, so no call to the pod can be bounded"} }
	if $lease != "" { nslease renew $namespace $lease }
	print $"node: (stamp) waiting for ($name) to answer active on /v1/health"
	let started = (date now)
	let deadline = ($started + ($seconds * 1sec))
	mut last = {done: false, fatal: false, paused: false, said: "not asked", pods: []}
	loop {
		# a call may start up to the limit and still has its own bound (`evidence_call_seconds`), so the wait ends at the limit, a poll and a sleep at most after it
		$last = (try { electric-poll $name $namespace $app $asked ($deadline + (evidence-bound PRONTO_EVIDENCE_CALL_SECONDS $evidence_call_seconds) * 1sec) } catch {|e| {done: false, fatal: false, paused: false, said: $"could not be read: (mask-message $e.msg | str substring 0..<([($e.msg | str length) 200] | math min))", pods: []} })
		if $last.done { break }
		if $last.fatal { error make {msg: (break-commands $"($name) is not running: ($last.said)")} }
		sleep 3sec
		if (date now) > $deadline {
			let log = if ($last.pods | is-empty) { {text: "no pod to read a log of", refused: false} } else { (try { electric-log ($last.pods | first) $namespace ((date now) + 20sec) $evidence } catch { {text: "its log could not be read", refused: false} }) }
			let hint = if $log.refused { "; its log shows a refused database login: the login must be repaired (it is the database Cluster's, which a rollback does not touch), and releasing again alone will not help" } else { "" }
			error make {msg: (break-commands $"($name) did not answer active on /v1/health within ($seconds) s \(a pod that is Ready is not enough\): last status: ($last.said); ($log.text)($hint)")}
		}
	}
	let took = (((date now) - $started) / 1sec | math round | into int)
	if $last.paused { print $"node: (stamp) ($name) has 0 replicas and nothing asks for one: there is no pod to ask" } else { print $"node: (stamp) ($name) answers active after ($took) s \(($last.said)\)" }
	if $lease != "" { nslease renew $namespace $lease }
}

# What an external command printed, as text: `complete` hands back binary for output that is not UTF-8, which the transport's
# own noise can be. Bytes that are not text read as nothing.
def text-of []: any -> string {
	let v = $in
	if ($v | describe) == "binary" { try { $v | decode utf-8 } catch { "" } } else { $v }
}

# A dump in a database pod's postgres container: pg_dump's output, as db-exec reads it, packed in the pod (db_exec_pack_script)
# and unpacked here. An output without the closing line is a short one; one with it whose payload is not base64 or not a whole
# gzip stream (gzip checks its CRC and length) is a damaged one. Either is read again, up to three times, then refused saying
# which. Nothing is written by a dump, so reading again is safe.
export def --wrapped db-dump [namespace: string, pod: string, ...args: string]: nothing -> string {
	let name = ($args | first 1 | str join ' ')
	mut why = ""
	mut out = ""
	mut whole = false
	for attempt in 1..3 {
		let r = (^sh -c $db_dump_client sh $namespace $pod $db_exec_pack_script 3000 150 ...$args | complete)
		let bytes = (if ($r.stdout | describe) == "binary" { $r.stdout | bytes length } else { $r.stdout | str length -b })
		let stdout = ($r.stdout | text-of)
		let stderr = ($r.stderr | text-of | str trim)
		let done = $"\n($db_exec_done) 0\n"
		if $r.exit_code != 0 or not ($stdout | str ends-with $done) {
			# A closing line with a status other than 0 is the command's own failure: not read again. No closing line is a
			# lost transfer (kubectl's exit says how), read again.
			let closing = ($stdout | parse --regex ('\n' + $db_exec_done + ' (?<status>[0-9]+)\n$'))
			if ($closing | is-not-empty) and $closing.0.status == "255" {
				error make {msg: $"($name) in ($pod) failed: the remote shell was killed before it reported a status: ($stderr)"}
			}
			if ($closing | is-not-empty) and ($closing.0.status != "0") {
				error make {msg: $"($name) in ($pod) failed with status ($closing.0.status): ($stderr)"}
			}
			$why = if ($stdout | str ends-with $done) {
				$"kubectl exited ($r.exit_code) after a complete dump \(($bytes) bytes\): ($stderr)"
			} else {
				$"it gave a short output \(($bytes) bytes, no closing line, kubectl exited ($r.exit_code): ($stderr)\)"
			}
		} else {
			let packed = ($stdout | str replace --regex $"\n($db_exec_done) 0\n$" "")
			let raw = (try { $packed | decode base64 } catch { null })
			if $raw == null {
				$why = $"its output was damaged \(($bytes) bytes, not base64\)"
			} else {
				let plain = ($raw | ^gzip -dc | complete)
				if $plain.exit_code == 0 {
					# pg_dump's output is text; bytes that are not UTF-8 are refused, not handed on as another type
					$out = (if ($plain.stdout | describe) == "binary" {
						let text = (try { $plain.stdout | decode utf-8 } catch { null })
						# decode may replace bad bytes: only text that encodes back to the same bytes is taken
						if $text == null or ($text | encode utf-8) != $plain.stdout { error make {msg: $"($name) in ($pod) gave output that is not valid UTF-8"} }
						$text
					} else { $plain.stdout })
					$whole = true
					break
				}
				$why = $"its output was damaged \(($bytes) bytes, gzip refused it: ($plain.stderr | text-of | str trim)\)"
			}
		}
		if $attempt < 3 { print -e $"node: (stamp) ($name) in ($pod): ($why): reading it again" }
	}
	if not $whole { error make {msg: $"($name) in ($pod) was read three times and not whole \(the last: ($why)\): kubectl exec lost or damaged it"} }
	$out
}

# One call under the remote shell: {whole, stdout, bytes}. `whole` is whether the closing line arrived, `stdout` the output
# without it, `bytes` what arrived. A command that fails is an error naming the call (kubectl exits with its status).
def --wrapped db-run [namespace: string, pod: string, ...args: string]: any -> record {
	let input = $in
	let r = ($input | ^kubectl exec -i -n $namespace $pod -c postgres -- sh -c $db_exec_script sh ...$args | complete)
	if $r.exit_code != 0 { error make {msg: $"($args | first 1 | str join ' ') in ($pod) failed: ($r.stderr | str trim)"} }
	let bytes = ($r.stdout | str length -b)
	let done = $"\n($db_exec_done) 0\n"
	if ($r.stdout | str ends-with $done) {
		{whole: true, stdout: ($r.stdout | str replace --regex $"\n($db_exec_done) 0\n$" ""), bytes: $bytes}
	} else {
		{whole: false, stdout: $r.stdout, bytes: $bytes}
	}
}

# psql or pg_dump in a database pod's postgres container, `$in` on its stdin; its output, or an error naming the call. A call that
# reads: its output must end in the remote shell's closing line, and a short one is read again, up to three times, then refused.
# Calls that write go through db-write.
def --wrapped db-exec [namespace: string, pod: string, ...args: string]: any -> string {
	let input = $in
	let name = ($args | first 1 | str join ' ')
	mut got = 0
	mut out = ""
	mut whole = false
	for attempt in 1..3 {
		let r = ($input | db-run $namespace $pod ...$args)
		if $r.whole {
			$out = $r.stdout
			$whole = true
			break
		}
		$got = $r.bytes
		if $attempt < 3 { print -e $"node: (stamp) ($name) in ($pod) gave a short output \(($got) bytes, no closing line\): reading it again" }
	}
	if not $whole { error make {msg: $"($name) in ($pod) gave a short output three times \(the last ended after ($got) bytes without the remote shell's closing line\): kubectl exec lost the end of it"} }
	$out
}

# psql in a database pod's postgres container, `$in` on its stdin: a write, run once (never read again). Its output, without the
# closing line; the caller's stdin ends in an `\echo` that says whether psql got to its end (see copy-schema). With no closing line
# what psql did is unknown: it is the caller's to release again, which a committed copy's mark answers.
def --wrapped db-write [namespace: string, pod: string, ...args: string]: any -> string {
	let r = ($in | db-run $namespace $pod ...$args)
	if not $r.whole { error make {msg: $"($args | first 1 | str join ' ') in ($pod) gave an output of ($r.bytes) bytes without the remote shell's closing line \(kubectl exec lost the end of it\): the write may have committed; release again \(a committed copy is recognised by its pronto.schema_from mark\)"} }
	$r.stdout
}

# The roles the live database has beyond CloudNativePG's own, as SQL: each created where absent (no password: the
# managed ones get theirs from the operator) with the attributes that change what a policy or grant does, and their
# memberships (in predefined roles too). A role CloudNativePG creates at the same moment is the same as one that was there.
const live_roles_sql = "WITH r AS (SELECT oid, rolname, rolcanlogin, rolinherit, rolbypassrls FROM pg_roles WHERE rolname !~ '^pg_' AND rolname !~ '^cnpg_' AND rolname NOT IN ('postgres', 'streaming_replica')) SELECT format('DO $x$ BEGIN CREATE ROLE %I %s %s %s; EXCEPTION WHEN duplicate_object OR unique_violation THEN NULL; END $x$;', rolname, CASE WHEN rolcanlogin THEN 'LOGIN' ELSE 'NOLOGIN' END, CASE WHEN rolinherit THEN 'INHERIT' ELSE 'NOINHERIT' END, CASE WHEN rolbypassrls THEN 'BYPASSRLS' ELSE 'NOBYPASSRLS' END) FROM r UNION ALL SELECT format('GRANT %I TO %I%s;', g.rolname, m.rolname, CASE WHEN a.admin_option THEN ' WITH ADMIN OPTION' ELSE '' END) FROM pg_auth_members a JOIN pg_roles g ON g.oid = a.roleid AND g.rolname !~ '^cnpg_' AND g.rolname <> 'streaming_replica' JOIN r m ON m.oid = a.member"

# What a read of the live database runs as: a session that cannot write, whatever the SQL says.
const read_only = ["env" "PGOPTIONS=-c default_transaction_read_only=on"]

# Who may read and write what in the namespace's database, read from its primary in a session that cannot write (access.nu).
export def live-access [app: string, ns: string]: nothing -> list<string> {
	let r = (^kubectl get $"cluster.postgresql.cnpg.io/($app)-db" -n $ns --ignore-not-found -o json | complete)
	if $r.exit_code != 0 { error make {msg: $"reading the database cluster ($app)-db in ($ns) failed: ($r.stderr | str trim)"} }
	if ($r.stdout | str trim | is-empty) { error make {msg: $"($ns) has no database cluster ($app)-db to read"} }
	let cluster = ($r.stdout | from json)
	let primary = ($cluster | get -o status.currentPrimary | default "")
	if ($primary | is-empty) { error make {msg: $"the database cluster ($app)-db in ($ns) names no primary to read"} }
	let lines = ($access.sql | db-exec $ns $primary ...$read_only psql -U postgres -d ((bootstrap-of $cluster).database | default "app") -XAtq -v ON_ERROR_STOP=1 -f - | lines | where {|l| $l != "" })
	if ($lines | is-empty) { error make {msg: $"($primary) in ($ns) answered no policy or grant at all"} }
	$lines
}

# What psql prints once the copy is committed (see copy-schema).
const copy_committed = "pronto-schema-copy-committed"

# What psql prints once the live comment is given to the preview (see carry-comment).
const comment_set = "pronto-comment-set"

# The `pgroll` schema's backup tables (`migrations_before_cleanup`, `migrations_before_cleanup_20261104`: what a pgroll cleanup
# kept of its migrations, read by nothing, and 98% of Bonk's dump: 1.15 GB of 1.18) are created in the preview, empty. The
# schema dump has them; the rows are not copied.
const pgroll_backup_tables = "pgroll.*_before_cleanup*"

# The `pgroll` schema's rows as a mark (how many, and what they say): equal before and after the dumps, or the live schema
# moved between them and the two copies would disagree.
const pgroll_mark_sql = "SELECT count(*) || ' ' || md5(coalesce(string_agg(m::text, ',' ORDER BY m::text), '')) FROM pgroll.migrations m"

# The live database's comment as the SQL that gives it to the preview's database, or "": `COMMENT ON DATABASE` statement. pg_dump --schema-only does not carry a database's comment, and
# upstream's initdb Job reads it (`pronto initdb` marks a database initdb built): a preview without it takes the Job's fresh path, running every init file on tables the copy made
# (Bonk's rc preview, 2026-12-01: job/brawl-chess-initdb failed in 22 s). The comment is quoted as a literal (a quote doubled; a backslash is literal under standard_conforming_strings,
# which is on), the database's name as an identifier (a double quote doubled). Read in the live namespace's read-only session.
def live-comment-sql [from: string, live_pod: string, live_db: string, db: string]: nothing -> string {
	let comment = ("SELECT coalesce(shobj_description(oid, 'pg_database'), '') FROM pg_database WHERE datname = current_database()" | db-exec $from $live_pod ...$read_only psql -U postgres -d $live_db -XAtq -f - | str trim)
	if ($comment | is-empty) { return "" }
	$"COMMENT ON DATABASE \"($db | str replace --all '"' '""')\" IS '($comment | str replace --all "'" "''")';\n"
}

# A preview copied by an earlier release that found no comment on the live database, or before the comment was carried, is given it now, once: where the preview has none and the
# live one has. The only write is that one statement, on the preview.
def carry-comment [from: string, source: record, ns: string, pod: string, db: string] {
	let has = ("SELECT coalesce(shobj_description(oid, 'pg_database'), '') FROM pg_database WHERE datname = current_database()" | db-exec $ns $pod psql -U postgres -d $db -XAtq -f - | str trim)
	if ($has | is-not-empty) { return }
	let live_db = ((bootstrap-of $source).database | default "app")
	let sql = (live-comment-sql $from ($source.status.currentPrimary) $live_db $db)
	if ($sql | is-empty) { return }
	print $"node: (stamp) giving ($ns)'s database the comment of ($from)'s"
	let set = ($"($sql)\\echo ($comment_set)\n" | db-write $ns $pod psql -U postgres -d $db -Xq -v ON_ERROR_STOP=1 -f -)
	if not ($set | lines | any {|l| $l == $comment_set }) { error make {msg: $"the comment of ($from)'s database was not given to ($ns)'s: psql did not reach the end of what it was sent"} }
}

# The preview database starts as the live one's schema without its rows: its roles, a `pg_dump --schema-only` (owners and
# privileges kept, so row-level security and grants behave as they do live; no publications, which Electric makes for itself)
# and the rows of the `pgroll` schema (so the release's migrate applies only what is new on a schema that already has the
# rest). Read-only on the live namespace (a read-only session, a lock wait of ten seconds so a live migration is never held
# up behind a dump). All of it is read before anything is written, and written in one transaction, so a cut-off copy leaves
# nothing; the transaction also marks the database (`pronto.schema_from`), and the Cluster is annotated after it. A release
# that finds either copies nothing: an annotate that failed after the commit is made again, not refused as a foreign database.
export def copy-schema [app: string, from: string, ns: string] {
	let cluster = $"cluster.postgresql.cnpg.io/($app)-db"
	let target = (kubectl-json get $cluster -n $ns)
	let source = (kubectl-json get $cluster -n $from)
	let live_db = ((bootstrap-of $source).database | default "app")
	let live_pod = $source.status.currentPrimary
	let pod = ($target | get -o status.currentPrimary | default $"($app)-db-1")
	let db = ((bootstrap-of $target).database | default $live_db)
	if (($target | get -o metadata.annotations | default {} | get -o "pronto.dev/schema-from") == $from) {
		print $"node: (stamp) the schema of ($from) is already in ($ns)"
		carry-comment $from $source $ns $pod $db
		return
	}
	let tables = ("SELECT count(*) FROM information_schema.tables WHERE table_schema NOT IN ('pg_catalog', 'information_schema') AND table_type = 'BASE TABLE'" | db-exec $ns $pod psql -U postgres -d $db -XAtq -f - | str trim | into int)
	if $tables > 0 {
		let marked = ("SELECT coalesce(current_setting('pronto.schema_from', true), '')" | db-exec $ns $pod psql -U postgres -d $db -XAtq -f - | str trim)
		if $marked != $from { error make {msg: $"the database of ($ns) already has ($tables) tables and was not copied from ($from): delete the preview \(--delete\) and release it again"} }
		print $"node: (stamp) the schema of ($from) was copied into ($ns) by a release that did not record it on the Cluster: recording it"
		kubectl-ok annotate $cluster -n $ns --overwrite $"pronto.dev/schema-from=($from)"
		carry-comment $from $source $ns $pod $db
		return
	}
	print $"node: (stamp) copying the schema of ($from)/($live_pod) into ($ns)/($pod)"
	let has_pgroll = ("SELECT 1 FROM pg_namespace WHERE nspname = 'pgroll'" | db-exec $from $live_pod ...$read_only psql -U postgres -d $live_db -XAtq -f - | str trim | is-not-empty)
	let mark = if $has_pgroll { $pgroll_mark_sql | db-exec $from $live_pod ...$read_only psql -U postgres -d $live_db -XAtq -f - | str trim } else { "" }
	let roles = ($live_roles_sql | db-exec $from $live_pod ...$read_only psql -U postgres -d $live_db -XAtq -f -)
	let schema = (db-dump $from $live_pod pg_dump -U postgres -d $live_db --lock-wait-timeout=10s --schema-only --no-publications --no-subscriptions)
	let pgroll = if $has_pgroll { db-dump $from $live_pod pg_dump -U postgres -d $live_db --lock-wait-timeout=10s --data-only --schema=pgroll ($"--exclude-table=($pgroll_backup_tables)") } else { "" }
	if $has_pgroll and ($pgroll_mark_sql | db-exec $from $live_pod ...$read_only psql -U postgres -d $live_db -XAtq -f - | str trim) != $mark {
		error make {msg: $"the migrations of ($from) changed while its schema was being read: nothing was copied, release again"}
	}
	let commenting = (live-comment-sql $from $live_pod $live_db $db)
	let marking = $"($commenting)ALTER DATABASE \"($db | str replace --all '"' '""')\" SET pronto.schema_from = '($from)';"
	# BEGIN and COMMIT are in the stream, not `--single-transaction`'s (which commits at the end of the input, so a stream
	# cut at a statement would commit what arrived): a cut stream never reaches COMMIT, and psql's own `\echo` after it is what
	# tells this release the copy was committed.
	let copied = (["BEGIN;" $roles $schema $pgroll $marking "COMMIT;" $"\\echo ($copy_committed)" ""] | str join "\n" | db-write $ns $pod psql -U postgres -d $db -Xq -v ON_ERROR_STOP=1 -f -)
	if not ($copied | lines | any {|l| $l == $copy_committed }) { error make {msg: $"the copy of the schema of ($from) into ($ns)/($pod) was not confirmed: psql did not reach the end of what it was sent \(nothing is committed unless it did\)"} }
	kubectl-ok annotate $cluster -n $ns --overwrite $"pronto.dev/schema-from=($from)"
}

# Whether the node has pulled from the registry's host before: an image of it among its nodes'. A read
# cannot prove a pull works (that is the first rollout, which the database's old image survives), so a
# node that never pulled from it is said, not refused.
def check-registry-pull [node: record] {
	let host = ($node.environment.registry | split row "/" | first)
	let images = (kubectl-json get nodes | get items | each {|n| $n.status?.images? | default [] | get names | flatten } | flatten)
	if not ($images | any {|i| $i | str starts-with $"($host)/" }) {
		print $"node: (stamp) no node has pulled from ($host) yet: its k3s registries.yaml must carry it, or the first rollout waits on ImagePullBackOff"
	}
}

# What a build needs from the node, read before anything is built: the operator's buildkitd (a local build has none) and the registry
# run, the registry answers through the tunnel (the way the build's push is read back), and the buildkitd
# answers and builds for the environment's platform. Writes nothing. The services themselves are pronto's
# (services/buildkit, services/registry): a release never creates or changes them.
export def check-node-build [node: record, fwd: record] {
	let local = ($node.build.builder? | default "node") == "local"
	for s in ([
		{what: "builder", ns: $node.build.buildkit.namespace, name: $node.build.buildkit.deployment}
		{what: "registry", ns: $node.build.registry.namespace, name: $node.build.registry.deployment}
	] | where {|s| not ($local and $s.what == "builder") }) {
		let d = (^kubectl get deployment $s.name -n $s.ns -o json | complete)
		let ready = if $d.exit_code == 0 { $d.stdout | from json | get status?.availableReplicas? | default 0 } else { 0 }
		if $ready < 1 { error make {msg: $"the node's ($s.what) is not running: deployment ($s.name) in ($s.ns) has no available replica: its manifests are pronto's services/buildkit and services/registry"} }
	}
	let code = (^curl -s -o /dev/null -w "%{http_code}" --max-time 10 $"http://127.0.0.1:($fwd.registry)/v2/" | complete)
	let status = ($code.stdout | str trim)
	if $status != "200" { error make {msg: $"the node's registry does not answer through the tunnel on 127.0.0.1:($fwd.registry)/v2/ \(HTTP $status\)"} }
	# a local build asked its own builder for the platform before it built (push.nu with-local-builder), and has no buildkitd here
	if $local { return }
	let work = (mktemp -d --tmpdir-path (scratch temp-dir) node-preflight.XXXXXX | str trim)
	try {
		let have = (push with-builder $work $fwd {|builder| push platforms $builder })
		if $node.environment.platform not-in $have { error make {msg: $"the node's buildkitd builds for ($have | str join ', '), not ($node.environment.platform)"} }
	} finally {
		rm -rf $work
	}
}

# The Secret a release reads for its backups' store, and what to leave out of the SOPS decrypt: a production release reads it (none for a store that
# signs in with the token alone), a preview writes no backups and so reads none and leaves the file's out.
export def backups-secret [node: record]: nothing -> record {
	let on = (($node.backups? | default null) != null and ($node.preview | is-empty))
	let reads = if ($node.backups? | default null) != null { $node.backups.credentials? | default null } else { null }
	{on: $on, reads: $reads, skip: (if $reads != null and not $on { [$reads] } else { [] })}
}

# Whether the namespace holds the Secret. A read that fails (permission denied, the API down) is an error that carries kubectl's own words:
# only a read that succeeds and finds none answers false, so a release never tells its person to provision a Secret that exists.
export def secret-live [name: string, namespace: string]: nothing -> bool {
	let r = (^kubectl get secret $name -n $namespace --ignore-not-found -o name | complete)
	if $r.exit_code != 0 { error make {msg: $"reading the Secret ($name) in ($namespace): ($r.stderr | str trim)"} }
	($r.stdout | str trim | is-not-empty)
}

# Why the backups' Secret cannot be read, or null: a production release reads it from the SOPS file or from the namespace, and a store that signs in
# with the token alone reads none. `live` says whether the namespace already holds a Secret of that name.
export def backups-secret-missing [b: record, secrets: list, live: closure, namespace: string]: nothing -> any {
	if (not $b.on) or $b.reads == null { return null }
	if ($secrets | where {|s| $s.metadata.name == $b.reads } | is-not-empty) { return null }
	if (do $live $b.reads) { return null }
	$"Node.backups reads the Secret ($b.reads), which is neither in the SOPS file nor in ($namespace)"
}

# What stops a keyless store from being applied now, as a list of reasons: the store and the pods never change in one release. `cluster` is the live
# Cluster (null when there is none: a new database may start keyless), `pods` its instance pods. A live Cluster that archives through the plugin must
# already carry the token volume, and so must every running pod, since the Cluster's spec alone does not prove they have rolled.
export def keyless-blockers [node: record, cluster: any, pods: list]: nothing -> list<string> {
	let google = ($node.backups?.google? | default null)
	if $google == null or ($google.keyless? | default false) != true or ($node.preview | is-not-empty) or $cluster == null { return [] }
	let archives = ($cluster.spec?.plugins? | default [] | any {|p| $p.name == "barman-cloud.cloudnative-pg.io" })
	if not $archives { return [] }
	# The operator's own volume, `projected`: Kubernetes gives nearly every pod a `kube-api-access-…` token volume too, which proves nothing about Google.
	let has_volume = {|v| ($v.name? == "projected") and ($v.projected?.sources? | default [] | any {|x| ($x.serviceAccountToken? | default null) != null }) }
	[
		...(if ($cluster.spec?.projectedVolumeTemplate? | default null) == null { [$"the live Cluster ($cluster.metadata.name) archives through the plugin but has no projectedVolumeTemplate: apply the token step first \(google.token, without keyless\), roll its pods, and only then keyless"] } else { [] })
		...($pods | where {|p| not ($p.spec?.volumes? | default [] | any $has_volume) } | each {|p| $"pod ($p.metadata.name) has no token volume yet: the token step has not rolled it" })
	]
}

export def check-token-before-keyless [name: string, node: record] {
	let google = ($node.backups?.google? | default null)
	if $google == null or ($google.keyless? | default false) != true or ($node.preview | is-not-empty) { return }
	let db = $"($name)-db"
	let r = (^kubectl get $"cluster.postgresql.cnpg.io/($db)" -n $node.namespace --ignore-not-found -o json | complete)
	if $r.exit_code != 0 { error make {msg: $"reading the Cluster ($db): ($r.stderr | str trim)"} }
	if ($r.stdout | str trim | is-empty) { return }
	let pods = (kubectl-json get pods -n $node.namespace -l $"cnpg.io/cluster=($db),cnpg.io/podRole=instance" | get items)
	let why = (keyless-blockers $node ($r.stdout | from json) $pods)
	if ($why | is-not-empty) { error make {msg: $"Node.backups.google.keyless is refused: ($why | str join '; '). The token step and keyless are separate releases: confirm the token step has rolled every pod before merging keyless."} }
}

# Everything that is read before anything is built or written: the pin, the tools, the operators, the node's builder and registry, who owns
# the namespace, the SOPS file, the backups' credentials. Answers the file's Secrets, decrypted, for the
# release to apply (a preview's without the backups' credentials).
export def preflight [app_info: record, node: record, fwd: record, --check, --adopt, --build, --schema-from: string = ""]: nothing -> list {
	let pin = (runtime version)
	if $pin not-in $validated_pins {
		error make {msg: $"the pronto runtime is ($pin); this engine is validated against ($validated_pins | str join ', '), see node/engine/contract_test.nu: move the pin there first"}
	}
	let secrets_file = (secrets-file $app_info $node)
	require-tools (["kubectl" "docker"] | append (if $secrets_file != null { ["sops"] } else { [] }) | append (if $check and not $build { [] } else { ["crane"] }))
	check-operators $node
	check-registry-pull $node
	check-node-build $node $fwd
	check-ownership $app_info.name $node --adopt=$adopt
	if ($schema_from | is-not-empty) { check-schema-source $app_info.name $node $schema_from }
	let b = (backups-secret $node)
	let backups_on = $b.on
	let reads = $b.reads
	let skip = $b.skip
	let secrets = if $secrets_file == null { [] } else { decrypt-secrets $secrets_file $node.namespace --without $skip }
	let missing = (backups-secret-missing $b $secrets {|name| secret-live $name $node.namespace } $node.namespace)
	if $missing != null { error make {msg: $missing} }
	check-token-before-keyless $app_info.name $node
	# the files the services seed, before anything is built or written
	seed-files $app_info.dir $node | ignore
	# the Secrets the services read are checked over a placeholder render before the build (early-secret-check) and again after the real one (check-read-secrets): the render may make them
	$secrets
}

# The Secrets the services read, checked after the render (before any write, `--check` included): each is in the SOPS file, made by the
# render (a Secret object, an ExternalSecret's `spec.target.name`, or the engine's own `<app>-oidc`, named in `engine_made`), or already
# live in the namespace. A fresh namespace has none live, so a Secret the render makes must not be asked of it.
export def check-read-secrets [node: record, objects: list, secrets: list, engine_made: list<string>, --tenant] {
	let made = ($objects | where kind == Secret | each {|o| $o.metadata.name })
		| append ($objects | where kind == ExternalSecret | each {|o| $o | get -o spec.target.name | default $o.metadata.name })
		| append ($secrets | each {|s| $s.metadata.name })
		| append $engine_made
	for name in ($node.services? | default {} | values | each {|s| $s.secrets? | default {} | values } | flatten | uniq) {
		if $name in $made { continue }
		if (secret-live $name $node.namespace) { continue }
		if $tenant { error make {msg: $"Node.services read the Secret ($name), which is not in ($node.namespace) nor made by the render: a tenant's release decrypts none, so its provisioner puts it there"} }
		error make {msg: $"Node.services read the Secret ($name), which is neither in the SOPS file nor in ($node.namespace) nor made by the render"}
	}
}

# The Postgres major a check's placeholder database image carries: the one the live Cluster runs
# (`status.pgDataImageInfo.majorVersion`, or the tag of its `spec.imageName` while the status is still empty; a read-only get, in
# the first of `namespaces` that has a Cluster), else the pinned base's PG_MAJOR (`#TenantDatabaseImages`). A real release reads the base image's own, so only a check needs this.
# The fallback is the first entry's major, not the stage's own: right while every approved image is the same major (18), so whoever approves another major must pass the stage's entry here.
export def placeholder-database-major [app: string, namespaces: list<string>]: nothing -> string {
	for ns in ($namespaces | uniq) {
		let r = (^kubectl get $"cluster.postgresql.cnpg.io/($app)-db" -n $ns --ignore-not-found -o json | complete)
		if $r.exit_code != 0 { error make {msg: $"reading the database cluster ($app)-db in ($ns) failed, so the check cannot tell its Postgres major: ($r.stderr | str trim)"} }
		if ($r.stdout | str trim | is-empty) { continue }
		let cluster = ($r.stdout | from json)
		let major = ($cluster | get -o status.pgDataImageInfo.majorVersion)
		if $major != null { return ($major | into string) }
		let tag = ($cluster | get -o spec.imageName | default "" | parse -r ':(?<major>[0-9]+)(?:@|$)' | get -o major.0)
		if $tag != null { return $tag }
	}
	(tenant database-images | first).major
}

# The same check as `check-read-secrets` (for a tenant, all of `check-render`), before anything is built, pushed, leased or registered: over a render with placeholder digests and no origin (what
# `--check` renders, which writes and registers nothing), so a Secret that no render can make and the namespace and the SOPS file lack is refused at the start,
# not after the images are built and pushed. The check after the real render stays (it is the authoritative one).
# `--database-base` (a tenant's) is the approved entry its database stage sits on (`push tenant-database-base`), the one the live release copies.
export def early-secret-check [app_info: record, node: record, compose: record, facts: record, services: list<string>, secrets: list, --tenant, --database-base: any] {
	let major = (placeholder-database-major $app_info.name (if $tenant { [$node.namespace] } else { [$node.namespace $node.name] }))
	let placeholders = (render placeholder-pushed $services "release" $major)
	let pushed = if $tenant and $database_base != null { $placeholders | insert "database-base" {tag: $database_base.major, digest: $database_base.digest} } else { $placeholders }
	let data = (render release-data $app_info.dir $compose $facts $pushed "" --auth-oidc ($node.auth?.oidc? | default {}) --auth-door (auth-door $node $tenant) --name $node.name)
	let objects = if $tenant { render objects $app_info.cue_path $data $node.preview --tenant $node.namespace --host $node.host } else { render objects $app_info.cue_path $data $node.preview }
	# A tenant's render is held to every refusal of check-render, not the Secrets alone: a render it refuses must leave nothing in the registry.
	if $tenant { check-render $app_info $node $compose $secrets $objects --tenant | ignore; return }
	let engine_made = if ((render oidc-secrets $compose $app_info.dir) | is-not-empty) { [$"($app_info.name)-oidc"] } else { [] }
	check-read-secrets $node $objects $secrets $engine_made --tenant=$tenant
}

# Whether the path itself is a link. `path type` follows links on some nushell builds (Linux ci's accepted a seed link), so ask test(1).
def is-link [path: string]: nothing -> bool {
	(do { ^test -L $path } | complete | get exit_code) == 0
}

# The files the services' `seed` names, by ConfigMap: each in the app's folder (a link out of it is refused) and present, and
# one ConfigMap seeded from one file only.
export def seed-files [app_dir: string, node: record]: nothing -> list {
	let root = ($app_dir | path expand)
	let seeds = ($node.services? | default {} | items {|n, s| $s.seed? | default {} | transpose name path | insert service $n } | flatten)
	let clash = ($seeds | group-by name | items {|name, g| {name: $name, paths: ($g | get path | uniq)} } | where {|g| ($g.paths | length) > 1 })
	if ($clash | is-not-empty) { error make {msg: $"Node.services seed the ConfigMap ($clash.0.name) from more than one file: ($clash.0.paths | str join ', ')"} }
	# A loop, not `each`: an error inside a lazy `each` stream is a value that `length` or `ignore` counts or drops instead of raising it.
	mut found = []
	for s in ($seeds | uniq-by name) {
		# No part of the path may be a link or climb out of the folder: that is decided by looking at each part, not by where `path expand` ends up.
		let parts = ($s.path | path split)
		if ($s.path | str starts-with "/") or (".." in $parts) { error make {msg: $"Node.services seeds the ConfigMap ($s.name) from ($s.path), which resolves outside ($app_dir)"} }
		mut walked = $root
		for part in $parts {
			$walked = ($walked | path join $part)
			if (is-link $walked) { error make {msg: $"Node.services seeds the ConfigMap ($s.name) from ($s.path), which resolves outside ($app_dir): ($part) is a link"} }
		}
		let file = ($root | path join $s.path | path expand)
		if not ($file | path exists) { error make {msg: $"Node.services seeds the ConfigMap ($s.name) from ($s.path), which is not in ($app_dir): generate the app first"} }
		if not ($file | str starts-with $"($root)/") { error make {msg: $"Node.services seeds the ConfigMap ($s.name) from ($s.path), which resolves outside ($app_dir)"} }
		if ($file | path type) != "file" { error make {msg: $"Node.services seeds the ConfigMap ($s.name) from ($s.path), which is not a regular file"} }
		$found = ($found | append {name: $s.name, path: $s.path, file: $file})
	}
	$found
}

# The ConfigMaps a service's `seed` names, made from the app's file (its key the file's name) where the namespace has none:
# once, on the release that finds it missing. One that exists is never written over, whoever made it (a push owns it after).
export def seed-configmaps [app_dir: string, node: record] {
	for s in (seed-files $app_dir $node) {
		let there = (^kubectl get configmap $s.name -n $node.namespace --ignore-not-found -o name | complete)
		if $there.exit_code != 0 { error make {msg: $"reading the ConfigMap ($s.name) failed, so whether to seed it is unknown: ($there.stderr | str trim)"} }
		if ($there.stdout | str trim | is-not-empty) { continue }
		print $"node: (stamp) seeding the ConfigMap ($s.name) from ($s.path)"
		{apiVersion: "v1", kind: "ConfigMap", metadata: {name: $s.name, namespace: $node.namespace}, data: {($s.file | path basename): (open --raw $s.file)}} | to json | kubectl-ok create -f -
	}
}

# What refuses a render before anything is written, in the order release-app has always run it, and what it reads while it does: the tenant's objects
# hardened (a container that leaves allowPrivilegeEscalation unset is made to say false first) and held to what its publisher may write, the Clusters the
# namespace holds, the Secrets the services read, the Jobs against jobOrder and the volume claims' sizes. Answers {objects, live_clusters, retire}:
# the hardened objects, the Clusters read (for the migration), and what the release will retire (the engine's decision for a tenant, before any write).
# Nothing here needs the images' digests, but their shape (and the approved database base's own digest, which is known before the build): a tenant's release runs it over a placeholder render before it builds (early-secret-check) and again
# over the real one. What only the real render can answer stays after the push: each image's own digest and the database's Postgres major read from
# the pushed image, the server's dry run of the final objects, and the registry's check that no pushed image was lost.
export def check-render [app_info: record, node: record, compose: record, secrets: list, objects: list, --tenant] {
	let app = $app_info.name
	let objects = if $tenant { tenant harden-objects $objects } else { $objects }
	# the Clusters the namespace holds, read once: what the check and the migration below both go by
	let live_clusters = if $tenant { tenant live-cluster-items $node.namespace } else { [] }
	if $tenant { tenant check-objects $objects $node (tenant publisher-kinds) (tenant cluster-names $live_clusters) (tenant live-superuser-secrets $live_clusters) (tenant migrating-secrets $live_clusters $objects) }
	if $tenant { tenant check-live-owners $objects $live_clusters }
	let retire = if $tenant { tenant check-retire $node (tenant retire-kinds) $objects } else { $node.retire }
	let engine_made = if ((render oidc-secrets $compose $app_info.dir) | is-not-empty) { [$"($app)-oidc"] } else { [] }
	check-read-secrets $node $objects $secrets $engine_made --tenant=$tenant
	let stray = ($objects | where kind == Job | get metadata.name | where {|n| $n not-in ($node.jobOrder | each {|j| $"($app)-($j)" }) })
	if ($stray | is-not-empty) { error make {msg: $"Jobs ($stray | str join ', ') are not in jobOrder"} }
	# A volume claim that exists is never resized here (the node's local-path storage cannot grow one): a render that asks for another size stops the release, a check too, before any write.
	check-volume-sizes $objects $node.namespace
	{objects: $objects, live_clusters: $live_clusters, retire: $retire}
}

# The release itself, with the node reachable and the kubeconfig pinned, over what `preflight`
# answered and what was pushed (by service: {tag, digest}; placeholders for a check).
export def release-app [app_info: record, node: record, meta: record, compose: record, facts: record, secrets: list, pushed: record, --check, --adopt, --schema-from: string = "", --tenant, --push-kubeconfig: string = ""] {
	let app = $app_info.name
	let ns = $node.namespace
	let tenant_ns = (if $tenant { $node.namespace } else { "" })
	let tenant_host = (if $tenant { $node.host } else { "" })
	# where the logs of pods that fail a rollout are kept (a tenant's release runs in a pod: nowhere lasting)
	let evidence = {keep: (if $tenant { "" } else { evidence-dir }), tenant: $tenant}
	# The app's cluster part (4b) is the live release's alone: the schema refuses it for a preview or a tenant, and this refuses it again
	let clustered = (($node.clusterPart? | default null) != null)
	if $clustered and ($tenant or ($node.preview | is-not-empty)) { error make {msg: "Node.clusterPart is applied by the live release alone, never a preview's or a tenant's"} }
	# 3. data and render
	# A tenant's issuers are the engine's list alone, said before release-data registers a client at any of them.
	if $tenant { check-tenant-issuers $app_info.dir $compose ($node.auth?.oidc? | default {}) }
	# A tenant's clients are registered at the operator's host (--host, which the binding checked against the Node), never at an origin the Node names.
	let origin = if $check { '' } else if $tenant { $"https://($node.host)" } else { $node.origin }
	# PRONTO-1823: the manifests are rendered and validated before any client is registered, over the settings as registration will leave them but for each client's id (still
	# "origin"), so a release that is refused leaves no client registered for an origin that never deployed. The registration is below, in the release's try, after the server's dry run and before the first write of its objects (the Namespace and the Lease, idempotent, come first).
	let planned = (render release-data $app_info.dir $compose $facts $pushed $origin --plan=(not $check) --auth-oidc ($node.auth?.oidc? | default {}) --auth-door (auth-door $node $tenant) --name $node.name)
	let objects = (render objects $app_info.cue_path $planned $node.preview --tenant $tenant_ns --host $tenant_host)
	# The game's own release.cue rendered these: what a tenant's publisher may write is checked again here, whatever schema it loaded, and the render's other refusals, before any write.
	let checked = (check-render $app_info $node $compose $secrets $objects --tenant=$tenant)
	let objects = $checked.objects
	let live_clusters = $checked.live_clusters
	let retire = $checked.retire
	let parts = (namespace-split $objects)
	# 4. the namespace, and the server's word on the rest
	if $check {
		print $"node: (stamp) check: server dry run of ($objects | length) objects in ($ns)"
		dry-run $objects $ns --tenant=$tenant
		# 4b, as a check: the same reads and refusals, every write a server dry run
		if $clustered { cluster apply-cluster-part $node.clusterPart $app --check | ignore }
		print $"node: (stamp) check passed: nothing was written"
		return
	}
	# What the release must know before it writes anything: the database's image (the way back if the new one never
	# serves) and each Deployment's revision. A read that fails stops it here, with nothing written.
	let deployments = (of-kind $objects Deployment)
	let jobs = (of-kind $objects Job)
	# Only a confirmed absence (an empty, successful answer) means no database to put back: a failed read stops the
	# release before it changes anything.
	let cluster_read = (^kubectl get $"cluster.postgresql.cnpg.io/($app)-db" -n $ns --ignore-not-found -o json | complete)
	if $cluster_read.exit_code != 0 { error make {msg: $"reading the database cluster ($app)-db failed, so its image to put back is unknown: ($cluster_read.stderr | str trim)"} }
	let previous_image = if ($cluster_read.stdout | str trim | is-empty) { null } else { $cluster_read.stdout | from json | get -o spec.imageName }
	# The Cluster's applies (cluster-steps): with two, each instance's configuration hash is read now, before any write, for the wait between them.
	let live_cluster = if ($cluster_read.stdout | str trim | is-empty) { null } else { $cluster_read.stdout | from json }
	let cluster_steps = (cluster-steps (of-kind $objects Cluster | get -o 0) $live_cluster)
	if $tenant and ($cluster_steps | length) > 1 { tenant check-proxy-right $ns }
	# PRONTO-4323: `database.stopElectric` stops Electric around a restart of the database. A restart that changes no image has no new image to wait for
	# (the old primary is already "ready" on it), so there Electric is put back only once the instances run the new configuration: its hashes are read now too.
	let stops_electric = ($node | get -o database.stopElectric | default false)
	let electric = $"($app)-electric"
	# PRONTO-4722: a retry after a release that applied the new stopDelay and died before the pods rolled: render and live Cluster agree, but an instance pod still has the old grace
	# (or is terminating), and that stop is as long as it was. Judged from the pods, only where Electric is stopped.
	let cluster_rendered = (of-kind $objects Cluster | get -o 0)
	let pods_stale = if $stops_electric and $live_cluster != null and $cluster_rendered != null { stale-pods $app $ns $cluster_rendered } else { false }
	let electric_restart = $stops_electric and ((restarts-database $cluster_rendered $live_cluster) or $pods_stale)
	let config_only = $electric_restart and ($live_cluster | get -o spec.imageName) == (of-kind $objects Cluster | first | get spec.imageName)
	# A change of stopDelay alone loads no new configuration (the hash is of the Postgres parameters only), so only a parameter that differs makes the wait require a new hash.
	# A changed stopDelay rolls the pods with no image (so do resources, affinity, priorityClassName and a removed parameter, which this does not cover): where Electric is stopped, the wait also requires the recreated pods.
	# An app that does not stop Electric keeps the old wait: a pod that takes its grace (up to 1800 s) to stop must not fail its release.
	# PRONTO-4951: so does a change of the Cluster's plugins, projected volume or environment (pod-fields-differ). Which pods have still to be recreated is read from the pods, never from what the
	# Cluster said before: a release that takes back a change no pod received recreates nothing, and must not wait for it.
	let pods_roll = $stops_electric and ($pods_stale or ($live_cluster != null and $cluster_rendered != null and ((effective-stop-delay $cluster_rendered) != (effective-stop-delay $live_cluster) or (pod-fields-differ $cluster_rendered $live_cluster))))
	let config_before = if ($cluster_steps | length) > 1 or ($config_only and (parameters-differ (of-kind $objects Cluster | first) $live_cluster)) { config-hashes $app $ns } else if $config_only { null } else { {} }
	# One release of a namespace at a time (nslease.nu): the Lease is taken before the first write, so a second release is refused with nothing written.
	# A namespace that does not exist yet has none to take: its Namespace is applied (it is idempotent) and the Lease taken then. A tenant's Role that
	# cannot hold the Lease releases without it (the Role is the provisioner's).
	let leasing = if $tenant { tenant lease-rights $ns } else { true }
	if not $leasing { print $"node: (stamp) the publisher may not hold the pronto-release Lease of ($ns): releasing without the per-namespace lock" }
	let seconds = (nslease duration-for $node.waits $node.quiesce.seconds)
	let first = if $leasing { nslease acquire $ns --seconds $seconds --fresh-ok=(not $tenant) } else { "" }
	let ns_lease = if $leasing and $first == "" { apply-objects $parts.namespace; nslease acquire $ns --seconds $seconds } else { $first }
	try {
		# One a release that died left quiesced is put back before the Deployments' revisions are read and anything is applied: its replicas, not 0,
		# are what this release starts from. Only the Node's own names; `--unquiesce` puts back every annotated one.
		# (This and the Namespace apply below come before the invalidation on purpose: neither changes what the record vouches for. The
		# unquiesce puts back replicas an earlier release scaled down, and the Namespace apply is create-or-adopt of the namespace itself;
		# the invalidation waits for the server's word on the render, so a render it refuses leaves a record that is still true.)
		let quiescing = ($node.quiesce.deployments | is-not-empty)
		# PRONTO-4323: Electric, which `database.stopElectric` stops around a restart of the database, is put back the same way.
		# A release that stops Electric again (electric_restart) leaves the one a dead release held at 0 until its own stop: putting it back here would let the operator delete the pod in the window before that stop.
		# The failure path below puts back every name in `held_names`, Electric included; only this first put-back leaves it out.
		let held_names = ($node.quiesce.deployments | append (if $stops_electric { [$electric] } else { [] }))
		let early_names = ($node.quiesce.deployments | append (if $stops_electric and not $electric_restart { [$electric] } else { [] }))
		if ($early_names | is-not-empty) and (unquiesce $ns --only $early_names | is-not-empty) { print $"node: (stamp) put back what an earlier release left quiesced" }
		# The services' clocks (PRONTO-3841), and those an earlier engine's CronJob still pokes for (read here, right after the leftover quiesce is put back and before anything can stop the release).
		let clocks = ($node.services? | default {} | transpose name svc | where {|r| ($r.svc.clock? | default null) != null and ($r.svc.clock?.deployment? | default false) } | get name)
		let legacy_clocks = (clock-cronjobs $app $ns $clocks)
		# A clock whose pod is available and whose CronJob is suspended (a handover killed after the scale-up) is finished at 14b, never resumed and never held: the two do
		# not run together at any point of this release. The others are held: pod at 0 (scaled down first), CronJob running, before the quiesce is asked, the dry run or any write, so that a
		# release that stops early leaves the earlier clock.
		let finishing_clocks = ($legacy_clocks | where {|c| $c.suspended and $c.available > 0 })
		let held_clocks = ($legacy_clocks | where {|c| not ($c.suspended and $c.available > 0) })
		clock-hold $app $ns $held_clocks $ns_lease
		# A clock that has gone back to its CronJob (`clock.deployment` off) while an earlier release's Deployment still pokes (read under the Lease, so no other release moves it between
		# this read and the apply): at step 6 its pod is taken to 0 and its CronJob applied running (clock-back-start), so the two never poke together and one clock runs from the apply on; the Deployment at 0 is deleted at 14b (clock-drop).
		let back_names = ($node.services? | default {} | transpose name svc | where {|r| ($r.svc.clock? | default null) != null and not ($r.svc.clock?.deployment? | default false) } | get name)
		let back_clocks = (clock-deployments $app $ns $back_names)
		let back_cronjobs = ($back_clocks | each {|c| $"($app)-($c)-clock" })
		# 8b. quiesce.when is asked before the first write (the Namespace, the invalidated record, the secrets, the objects), so `busy` stops the
		# release with nothing written; `skip` goes on without scaling. Never under --check, which returned above.
		let word = if $quiescing { quiesce-ask $node.quiesce.when $app_info.dir $node.context $ns $app } else { "skip" }
		if $word == "busy" { error make {msg: "quiesce.when says busy: nothing of the release was applied, and no Deployment was quiesced; a clock held for a handover may have been scaled to 0 or its CronJob resumed, which only leaves the earlier clock, the release stops here"} }
		if $ns_lease != "" { nslease renew $ns $ns_lease }
		let before = (rollback revisions ($deployments | get metadata.name) $ns)
		# A tenant's render has no Namespace: its provisioner made it.
		if ($parts.namespace | is-not-empty) { apply-objects $parts.namespace }
		# A preview's pods name a PriorityClass below every other pod's (Release.previewYield): it is applied before the objects that name it.
		if ($node.preview | is-not-empty) { apply-objects [(preview-priority-class $node.previewYield)] }
		dry-run $parts.rest $ns --tenant=$tenant
		# 3b. PRONTO-1823: the clients are registered now, after every refusal that can be known before a write (the checks above, the live reads, the lease, quiesce.when, the server's
		# dry run of the validated render), at the effective issuers (Node.auth.oidc is merged before registration). A failure here leaves the way out of any other failure of this try.
		# The manifests applied are the ones validated but for the clients' ids: the data may differ in those alone (`registered-ids`), and the render over it in the leaves they fill
		# (`same-but-clients`, which refuses any other difference, such as a hash made from the settings, before anything is applied). With no client to register the data is the
		# planned data and the manifests are the validated ones. What is applied below is read from the final objects.
		# The two refusals of the writes below that are known without writing (the part's foreign objects, a tenant's patch the server refuses) are asked first, as their dry passes.
		if $tenant { tenant migrate-superuser $ns $objects $live_clusters --dry-only | ignore }
		if $clustered { cluster apply-cluster-part $node.clusterPart $app --check | ignore }
		let objects = if ($origin | is-empty) { $objects } else {
			let registered = (render release-data $app_info.dir $compose $facts $pushed $origin --auth-oidc ($node.auth?.oidc? | default {}) --auth-door (auth-door $node $tenant) --name $node.name)
			let ids = (render registered-ids $planned $registered)
			if ($ids | is-empty) { $objects } else {
				let final = (render objects $app_info.cue_path $registered $node.preview --tenant $tenant_ns --host $tenant_host)
				let final = if $tenant { tenant harden-objects $final } else { $final }
				render same-but-clients $objects $final $ids
				$final
			}
		}
		# The suspend is set on the objects that are applied (the ones the registration rendered again included), not on the ones that were checked: `same-but-clients` refuses any difference.
		# The CronJob of a clock whose Deployment is still there says `suspend: false`, so one an earlier switch-on suspended and died is running. One whose Deployment never existed says nothing, as before: a CronJob paused by hand stays paused.
		let objects = ($objects | each {|o| if ($o.kind? == "CronJob") and ($o.metadata.name in $back_cronjobs) { $o | upsert spec.suspend false } else { $o } })
		let parts = (namespace-split $objects)
		let deployments = (of-kind $objects Deployment)
		let jobs = (of-kind $objects Job)
		# What serves is about to change (the server accepted the render): the record of the public site's verification, which cd
		# trusts, is invalidated before the first write that can change it, the cluster's permissions and policies (4b) and its
		# superuser included, so a release that fails halfway can never leave an old commit marked verified over a cluster that no
		# longer matches it. A first release has no record.
		invalidate-verified $ns
		# A legacy tenant Cluster that still has the postgres superuser on is taken off it first (PRONTO-2260), so the Secrets this release writes never meet a login.
		# Both live tenant databases (Studio) are such Clusters, and their auth Deployment and initdb and migrate Jobs connect as `postgres` through `<app>-db-postgres` (read on the
		# node): CloudNativePG drops that password once the Cluster is patched, so a release that fails after this point cannot put those pods back, and a tenant's Cluster
		# may not have the superuser back (the admission policy refuses enableSuperuserAccess: true). The way back is forward: the next Publish rolls out workloads on the app login.
		let migrated = if $tenant { tenant migrate-superuser $ns $objects $live_clusters } else { [] }
		for n in $migrated { print $"node: (stamp) the database cluster ($n) is off the postgres superuser" }
		# 4b. the app's cluster part: after the server's word on the render and the invalidated record, before step 5
		if $clustered { cluster apply-cluster-part $node.clusterPart $app | ignore; if $ns_lease != "" { nslease renew $ns $ns_lease } }
		# 5. secrets
		apply-secrets $secrets
		let oidc = (render oidc-secrets $compose $app_info.dir)
		if ($oidc | is-not-empty) {
			oidc-secret $app $ns $oidc | to json | kubectl-ok apply --server-side --field-manager=pronto-oidc -f -
		}
		seed-configmaps $app_info.dir $node
		# 6. everything but the Deployments and Jobs, after the Deployments' revisions are recorded
		try {
			# a clock that goes back to its CronJob: its Deployment is taken to 0 and its CronJob applied running, first (clock-back-start), so one clock runs from there on whatever fails below
			for c in $back_clocks { clock-back-start $app $ns $c ($objects | where {|o| $o.kind? == "CronJob" and $o.metadata.name == $"($app)-($c)-clock" } | get -o 0) $ns_lease }
			print $"node: (stamp) applying manifests for ($app)"
			let manifests = ($objects | where {|o| $o.kind not-in [Deployment Job Namespace] })
			# PRONTO-2918: a switchoverDelay the render lowers is patched before any switchover, on its own (delay-step)
			let delay_first = (delay-step (of-kind $objects Cluster | get -o 0) $live_cluster)
			if $delay_first != null {
				print $"node: (stamp) cluster/($app)-db: switchoverDelay to ($delay_first) s first, before its image or parameters change"
				patch-switchover-delay $app $ns $delay_first
				if $ns_lease != "" { nslease renew $ns $ns_lease }
			}
			# PRONTO-4323: a fast shutdown waits for Electric's logical walsender for as long as Electric stays connected, so Electric goes first.
			# It is put back once the database is ready (below), or by the failure path.
			let electric_stopped = if $electric_restart {
				print $"node: (stamp) ($electric): stopped while the database restarts: its walsender would hold the fast shutdown"
				quiesce-stop [$electric] $ns $node.quiesce.seconds
			} else { [] }
			if $ns_lease != "" { nslease renew $ns $ns_lease }
			if ($cluster_steps | length) > 1 {
				# 8a. the database's parameters first, on its live image; its image only once every instance runs them (cluster-steps)
				print $"node: (stamp) cluster/($app)-db changes both its image and its parameters: the parameters first, on ($previous_image)"
				apply-rendered ($manifests | where kind != Cluster | append ($cluster_steps | first)) $ns
				if $ns_lease != "" { nslease renew $ns $ns_lease }
				wait-cluster-config $app $ns $config_before ($node.waits.primary + $node.waits.standbys) $pods_roll
				if $ns_lease != "" { nslease renew $ns $ns_lease }
				print $"node: (stamp) cluster/($app)-db: its parameters are in effect; now its image"
				apply-objects [($cluster_steps | last)] $ns
			} else {
				apply-rendered $manifests $ns
			}
			# 8. the database, on its image
			let db_image = (of-kind $objects Cluster | first | get spec.imageName)
			let db_instances = (of-kind $objects Cluster | first | get spec.instances? | default 1)
			let waited = (wait-primary $app $ns $db_image $node.waits.primary $ns_lease)
			mut after_put = ""
			if $waited.outcome != "ready" {
				if $waited.outcome == "stuck" {
					# the old primary still stopping is not the new image failing: the operator is mid-restart, and patching the image back
					# now only changes what it restarts onto (its instance manager logs "Detected drift between the bootstrap images")
					print -e $"node: (stamp) the old database pod is still stopping: the image stays ($db_image)"
				} else if $previous_image == $db_image {
					print -e $"node: (stamp) the database did not come up on ($db_image), which is the image it had before: there is nothing to put back"
				} else if $previous_image != null and (not $tenant or (tenant approved-cluster-image $previous_image $node)) {
					# only a readiness timeout puts the image back, and only while the namespace is still this release's: another release's rollout is not ours to undo
					# a tenant's database is put back only on an image the engine approves (what a live Cluster says is not the tenant's to choose)
					let verdict = if $ns_lease == "" { "ours" } else { nslease verdict $ns $ns_lease }
					if $verdict == "ours" {
						# the Lease is renewed before the patch, not after it: a release that stalled past its Lease may have lost the namespace in the
						# meantime, and a patch made then would be another release's Cluster put back to this one's image
						if $ns_lease != "" {
							let renewed = (try { nslease renew $ns $ns_lease; null } catch {|e| $e.msg })
							if $renewed != null { error make {msg: $"($waited.msg); the pronto-release Lease of ($ns) could not be renewed, so ($previous_image) was not put back: ($renewed)"} }
						}
						print -e $"node: (stamp) the database did not come up on the new image: putting back ($previous_image)"
						let put = (^kubectl patch $"cluster.postgresql.cnpg.io/($app)-db" -n $ns --type merge -p ({spec: {imageName: $previous_image}} | to json --raw) | complete)
						if $put.exit_code != 0 { error make {msg: $"($waited.msg); putting back the database image ($previous_image) failed: ($put.stderr | str trim)"} }
						# the patch only asks: the operator restarts the primary onto the old image, and whether it came back is said with the error
						# the Lease is renewed just before the wait, and a Lease lost there (the renew throws) is said, not thrown over the error above
						let back = (try { if $ns_lease != "" { nslease renew $ns $ns_lease }; wait-primary $app $ns $previous_image $node.waits.primary $ns_lease } catch {|e| {outcome: "error", msg: $e.msg} })
						$after_put = if $back.outcome == "ready" {
							$"; the database is back on ($previous_image)"
						} else if $back.outcome == "stuck" {
							$"; ($previous_image) was put back in the spec, and the old database pod is still stopping: the operator has not finished restarting onto it"
						} else if $back.outcome == "error" {
							$"; ($previous_image) was put back in the spec, but whether the database came back on it is unknown: ($back.msg)"
						} else {
							$"; it did not come back on ($previous_image) either: ($back.msg)"
						}
					} else if $verdict == "taken" {
						print -e $"node: (stamp) the database did not come up on the new image, and another release holds the pronto-release Lease of ($ns): the image is not put back"
					} else {
						print -e $"node: (stamp) the database did not come up on the new image, and the pronto-release Lease of ($ns) could not be read: the image is not put back"
					}
				}
				error make {msg: $"($waited.msg)($after_put)"}
			}
			if $ns_lease != "" { nslease renew $ns $ns_lease }
			# PRONTO-4323: the primary is up on its new image: Electric comes back, before the standbys are waited for (it dials the primary, and the
			# instances still restarting hold no walsender of Electric's). Step 12 applies its Deployment at the render's replicas again.
			if $config_only { wait-cluster-config $app $ns $config_before ($node.waits.primary + $node.waits.standbys) $pods_roll; if $ns_lease != "" { nslease renew $ns $ns_lease } }
			if ($electric_stopped | is-not-empty) { unquiesce-retry $ns $electric_stopped | ignore }
			if $db_instances > 1 { wait-standbys $app $ns $db_image $db_instances $node.waits.standbys; if $ns_lease != "" { nslease renew $ns $ns_lease } }
			if ($schema_from | is-not-empty) { copy-schema $app $schema_from $ns; if $ns_lease != "" { nslease renew $ns $ns_lease } }
			# 8c. on `quiesce` (asked before the first write) the writers stop, their replicas recorded; 8d the hooks that move the data
			let quiesced_at = (date now)
			let quiesced = if $word == "quiesce" { quiesce-stop $node.quiesce.deployments $ns $node.quiesce.seconds } else { [] }
			if $ns_lease != "" { nslease renew $ns $ns_lease }
			run-hooks $node.hooks.beforeJobs $app_info.dir $node.context $ns $app --lease $ns_lease
			# 9. the schema Jobs, in jobOrder
			for j in $node.jobOrder {
				let job = ($jobs | where {|o| $o.metadata.name == $"($app)-($j)" })
				if ($job | is-not-empty) {
					runtime run-job ($job | first | to json) $"($app)-($j)" $ns --timeout-s $node.waits.job
					if $ns_lease != "" { nslease renew $ns $ns_lease }
				}
			}
			# 10. hooks
			run-hooks $node.hooks.afterJobs $app_info.dir $node.context $ns $app --lease $ns_lease
			# 11. roles, the service token
			wait-roles $app $ns $node.waits.primary --also (if ("vector" in ($compose.services | columns)) { ["lake"] } else { [] })
			let runtime_services = (runtime runtime-services $compose $facts)
			let own = (render own-images $node)
			if ($runtime_services | values | any {|r| $r.serviceToken }) or (($node.services? | default {} | columns) | is-not-empty) { apply-service-token $app $ns }
			# 12. the Deployments: crud rolls after the schema Jobs even with an unchanged image
			let rolled = ($deployments | each {|d| if $d.metadata.name == $"($app)-crud" { runtime fresh-schema-runtime ($d | to json) | from yaml } else { $d } })
			# 11b. what each Deployment reads is stamped on its pod template, so a changed Secret rolls the pods that read it
			let oidc_written = if ($oidc | is-not-empty) { [(oidc-secret $app $ns $oidc)] } else { [] }
			let digests = (secret-digests $ns $rolled $objects ($secrets | append $oidc_written) $node.waits.primary)
			let stamped = (stamp-dapr-config (stamp-secret-hashes $rolled $digests) $ns)
			# the clocks an earlier engine's CronJob still pokes for are applied at 0 replicas: the pod never starts beside the CronJob
			let held_clock_names = ($held_clocks | each {|c| $"($app)-($c.clock)-clock" })
			let stamped = ($stamped | each {|o| if ($o.kind? == "Deployment") and ($o.metadata.name in $held_clock_names) { $o | upsert spec.replicas 0 } else { $o } })
			apply-objects $stamped $ns
			# a held clock is never put back by a quiesce's record: step 14b raises it
			ensure-replicas ($quiesced | where {|n| $n not-in $held_clock_names }) $ns
			let runtime_names = ($runtime_services | columns)
			for name in $runtime_names {
				rollout-wait $"deployment/($app)-($name)" $ns ($node.waits.rollout * 5) $evidence
				if $ns_lease != "" { nslease renew $ns $ns_lease }
			}
			# Where the app runs events, upstream's own `rollouts` names what is waited on: vector beside its sidecar, the lake writer (which only vector dials) bare.
			let has_events = ("vector" in ($compose.services | columns))
			let rolled_out = if $has_events { runtime rollouts $runtime_names $meta.render.enabled true } else { {meshed: (["crud" "electric" "auth" "caddy"] | append ($runtime_names | where {|s| $s in ["ticker" "rclone-s3" "imgproxy"] }) | append (if $meta.render.enabled { ["render"] } else { [] })), bare: []} }
			let components = ($rolled_out.meshed | append $own | uniq)
			# the metrics export has no sidecar: its rollout alone
			for d in ($components | append $rolled_out.bare | each {|c| $"deployment/($app)-($c)" } | append (if ($node.metricsExport? | default null) != null { [$"deployment/($app)-metrics-export"] } else { [] })) {
				print $"node: (stamp) waiting for ($d) rollout"
				rollout-wait $d $ns $node.waits.rollout $evidence
				if $ns_lease != "" { nslease renew $ns $ns_lease }
			}
			# a clock has no sidecar and no probe: its pod running is all there is to wait for (one held at 0 for a CronJob is waited for at step 14b)
			for c in ($clocks | where {|c| $c not-in ($held_clocks | each {|l| $l.clock }) }) {
				print $"node: (stamp) waiting for deployment/($app)-($c)-clock rollout"
				rollout-wait $"deployment/($app)-($c)-clock" $ns $node.waits.rollout $evidence
				if $ns_lease != "" { nslease renew $ns $ns_lease }
			}
			# the Deployments are out at the render's replicas: their record is spent
			for n in $quiesced { kubectl-ok annotate deployment $n -n $ns $"($quiesced_annotation)-" }
			if ($quiesced | is-not-empty) { print $"node: (stamp) quiesced ($quiesced | str join ', ') for (((date now) - $quiesced_at) / 1sec | math round | into int) s" }
			# 13. the mesh is intrinsic: a pod without its sidecar is a failed release
			check-daprd $app $ns $components
			# 13a. Electric answers `active`, where the render has one (PRONTO-5348)
			check-electric $app $ns $node.waits.rollout $ns_lease $evidence $deployments
			# 13b. the public door must not answer the Dapr sidecar's own API
			let gateways = (of-kind $objects Gateway)
			if ($gateways | is-empty) { error make {msg: "the render has no Gateway, so the door cannot be checked"} }
			# The door check reaches the Envoy Gateway data plane: a tenant's publisher may not, the push identity may.
			if $tenant {
				tenant with-push $push_kubeconfig { check-door $node ($gateways | first | get metadata.name) --direct=($push_kubeconfig | is-empty) }
			} else {
				check-door $node ($gateways | first | get metadata.name)
			}
		} catch {|e|
			print -e $"node: (stamp) the release failed: ($e.msg)"
			# Whether the namespace is still this release's comes first (five reads, 3 s apart): another release may have taken it (this one's Lease expired, or was
			# deleted), and what is there is then its. Its quiesced writers are not scaled back up and nothing is undone. A Lease that cannot be read is not known to
			# be another's, and is not acted on either.
			let verdict = if $ns_lease == "" { "ours" } else { nslease verdict $ns $ns_lease }
			let ours = ($verdict == "ours")
			let lost = match $verdict {
				"taken" => "; another release holds the pronto-release Lease of this namespace: its Deployments were not scaled back up and nothing was rolled back"
				"unknown" => "; could not read the pronto-release Lease of this namespace: its Deployments were not scaled back up and nothing was rolled back"
				_ => ""
			}
			if $verdict == "taken" { print -e $"node: (stamp) another release holds the pronto-release Lease of ($ns): nothing is rolled back" }
			if $verdict == "unknown" { print -e $"node: (stamp) could not read the pronto-release Lease of ($ns): nothing is rolled back" }
			# the writers come back first, so they return even if the undo throws
			let unheld = if ($held_names | is-not-empty) and $ours { try { unquiesce-retry $ns $held_names | ignore; "" } catch {|q| $"; the quiesced Deployments were not put back: ($q.msg)" } } else { "" }
			let back = if not $ours { {undone: [], failed: []} } else { try { rollback undo $before $ns } catch {|r| {undone: [], failed: [{name: "(all)", why: $r.msg}]} } }
			if ($migrated | is-not-empty) { print -e $"node: (stamp) the database cluster\(s\) ($migrated | str join ', ') stay off the postgres superuser: a Deployment or Job that connects as postgres cannot log in again, publish again to roll out workloads on the app login" }
			error make {msg: ($e.msg + $lost + $unheld + (if ($back.undone | is-not-empty) { $"; rolled back ($back.undone | str join ', ')" } else { "" }) + (if ($back.failed | is-not-empty) { $"; could not roll back ($back.failed | each {|f| $'($f.name): ($f.why)' } | str join '; ')" } else { "" }))}
		}
		# 14. retire what an earlier release left (the Lease renewed first: the record is the release's last write)
		if $ns_lease != "" { nslease renew $ns $ns_lease }
		for r in $retire {
			kubectl-ok delete $r.resource $r.name -n $ns --ignore-not-found
		}
		# 14b. a clock that replaces an earlier engine's CronJob: the handover (clock-handover), a clock at a time
		for c in $held_clocks { clock-handover $app $ns $c.clock $node.waits.rollout $ns_lease $evidence }
		for c in $finishing_clocks { clock-finish $app $ns $c.clock $ns_lease }
		# 14b, the other way: a clock back on its CronJob has its Deployment (at 0 since step 6) deleted
		for c in $back_clocks { clock-drop $app $ns $c $ns_lease }
		# 15. record
		record-release $app_info.dir $node $pushed --tenant=$tenant
	} catch {|e|
		# An exit before the database step (the clocks, quiesce.when, the dry run, the secrets) leaves an Electric an earlier release held at 0, which the failure path of the database step never sees:
		# it is put back here, when the namespace is still this release's. After that step the failure path has done it already, and this finds nothing held. A restore that does not happen or fails is said.
		let note = if $stops_electric and $electric_restart {
			let verdict = if $ns_lease == "" { "ours" } else { try { nslease verdict $ns $ns_lease } catch { "unknown" } }
			if $verdict != "ours" {
				print -e $"node: (stamp) warning: ($electric) may still be stopped: the pronto-release Lease of ($ns) is not this release's, so it was not put back; once the other release has ended, `release.nu --unquiesce` puts it back if it is still at 0"
				$"; ($electric) may still be stopped \(the namespace is not this release's\): once the other release has ended, `release.nu --unquiesce` puts it back if it is still at 0"
			} else {
				try { unquiesce-retry $ns [$electric] | ignore; "" } catch {|q|
					print -e $"node: (stamp) warning: ($electric) was not put back: ($q.msg); `release.nu --unquiesce` puts it back"
					# the failure path of the database step has said it already: once is enough
					if ($e.msg | str contains "the quiesced Deployments were not put back") { "" } else { $"; ($electric) was not put back, `release.nu --unquiesce` puts it back: ($q.msg)" }
				}
			}
		} else { "" }
		if $note == "" { error make $e.raw } else { error make {msg: ((error-text $e) + $note)} }
	} finally {
		# the Lease goes whatever happened (after the undo, and after the record): nothing but this release's own is deleted
		if $ns_lease != "" { try { nslease free $ns $ns_lease } catch {|d| print -e $"node: (stamp) warning: the release Lease of ($ns) was not deleted, it expires in ($seconds) s: ($d.msg)" } }
	}
	print $"\n[SUCCESS] Released ($app) to ($node.context): https://($node.host)/"
}

# --- a tenant's release (PRONTO-740 S2; tenant.nu) ---

# What a tenant's release reads before anything is built or written, as its publisher and its pusher: the pin, the tools, who the
# KUBECONFIG is and whose the namespace is, the push identity's rights, the tenants' buildkitd (it answers and builds for the
# platform), the files the services seed, and the Secrets they read (in the namespace already: a tenant's release decrypts none).
def tenant-preflight [app_info: record, node: record, push_kubeconfig: string, --check, --build] {
	let pin = (runtime version)
	if $pin not-in $validated_pins {
		error make {msg: $"the pronto runtime is ($pin); this engine is validated against ($validated_pins | str join ', '), see node/engine/contract_test.nu: move the pin there first"}
	}
	let building = ((not $check) or $build)
	# tar: `--check` stages the app too, to read its database stage (push.nu stage-context).
	require-tools (["kubectl" "tar"] | append (if $building { ["docker" "crane" "bash"] } else { [] }))
	tenant check-namespace $node
	if $building {
		tenant check-push-rights $node $push_kubeconfig --door=(not $check)
		let work = (mktemp -d --tmpdir-path (scratch temp-dir) node-preflight.XXXXXX | str trim)
		try {
			let have = (push with-remote-builder $work $node.tenant.buildkit {|builder| push platforms $builder })
			if $node.environment.platform not-in $have { error make {msg: $"the tenants' buildkitd builds for ($have | str join ', '), not ($node.environment.platform)"} }
		} finally {
			rm -rf $work
		}
	}
	let seeds = (seed-files $app_info.dir $node)
	tenant check-seeds $seeds
	check-tracked-seeds $app_info.dir $seeds
}

# A tenant's seed is copied into a ConfigMap by this process from the checkout, where an ignored or untracked file is whatever the machine
# holds (a `.certs/` private key, a `.env`, a key). So a seed source is a regular file git tracks (`git ls-files --error-unmatch`, run in the
# checkout with the engine's cleared environment), whatever the ignore rules say; the path checks of `seed-files` stand.
export def check-tracked-seeds [app_dir: string, seeds: list] {
	let root = ($app_dir | path expand)
	let git = (which git | first | get path)
	for s in $seeds {
		let rel = ($s.file | path expand | path relative-to $root)
		if ($s.file | path type) != "file" { error make {msg: $"Node.services seeds the ConfigMap ($s.name) from ($s.path), which is not a regular file"} }
		# literal pathspecs: the name is a file's, never a glob or a magic pathspec
		let tracked = (do { cd $root; ^env -i ...(render tenant-env) GIT_LITERAL_PATHSPECS=1 $git ls-files --error-unmatch -- $rel } | complete)
		if $tracked.exit_code != 0 { error make {msg: $"Node.services seeds the ConfigMap ($s.name) from ($s.path), which is not a file git tracks: a seed is never an ignored or untracked file"} }
		# …as the commit holds it: content written over a tracked file is not what was reviewed (a failed comparison, with no commit to hold it to, refuses too)
		let same = (do { cd $root; ^env -i ...(render tenant-env) GIT_LITERAL_PATHSPECS=1 $git diff --quiet HEAD -- $rel } | complete)
		if $same.exit_code != 0 { error make {msg: $"Node.services seeds the ConfigMap ($s.name) from ($s.path), which differs from the commit: a seed is the file as the release's commit holds it"} }
	}
}

# The dev door of Node.auth (PRONTO-2503), re-checked here in trusted code: a tenant's release.cue may export a Node of its own that skips the schema, so what
# the schema holds is held again before it reaches the release data. Only `origin` and `rpId` are taken (never `oidcSecrets` or anything else a Node's auth names),
# and naming either is an error unless the release is no tenant's, its preview is `rc`, the origin is `https://localhost:*` and the rpId is `localhost`.
export def auth-door [node: record, tenant: bool]: nothing -> record {
	let door = ($node.auth? | default {} | select -o origin rpId | compact)
	if ($door | is-empty) { return {} }
	if $tenant { error make {msg: "a tenant's release names Node.auth.origin or rpId: the dev door is the engine's own rc's alone"} }
	if ($node.preview? | default "") != "rc" { error make {msg: $"Node.auth.origin or rpId on the preview '($node.preview? | default '')': the dev door is the rc's alone"} }
	if ($door.origin? | default null) != "https://localhost:*" or ($door.rpId? | default null) != "localhost" {
		error make {msg: "Node.auth.origin and rpId are the dev door's alone: origin https://localhost:* and rpId localhost, both"}
	}
	$door
}

# Every issuer the tenant's auth names (the auth provider environment's OIDC settings, Node.auth.oidc's over them, and the compose auth service's own) is on the engine's list.
def check-tenant-issuers [dir: string, compose: record, auth_oidc: record = {}] {
	let environment = ($compose.services.auth?.environment? | default {})
	let provided = (runtime auth-provider-environment $environment (render release-providers $dir))
	# From 1.28 the deployment's broker (its section of config.json, the tenant's own) is where the clients are registered and the service signs in: an issuer like any other.
	let brokered = if ($provided.broker? | default "" | is-empty) { {} } else { {IDENTITY_BROKER_ISSUER: $provided.broker} }
	tenant check-issuers ($provided.oidc | merge $auth_oidc | merge $brokered) $environment (tenant tenant-issuers)
}

# A tenant's release: the app released into the namespace its provisioner made, at the one host it was given, with the KUBECONFIG it is
# given (the namespace's publisher: rights in it alone), no ssh tunnel and no operator's step. The images are built on the tenants'
# sandboxed buildkitd and pushed as the push identity (push.nu tenant-images); the registry's lease, held while it pushes, is the push
# identity's too, and so is the door check. Nothing is pruned or collected, and nothing is written outside the namespace.
def release-tenant [app_info: record, tenant: string, host: string, push_kubeconfig: string, --check, --build] {
	tenant check-tenant-name $tenant
	tenant check-engine-copy $app_info.dir
	let node = (try { render node-config $app_info.cue_path "" --tenant $tenant --host $host } catch {|e|
		if ($e.msg =~ 'no tag for') { error make {msg: "the app's release.cue declares no @tag(tenant) and @tag(tenantHost): a tenant's release.cue binds them into Node.tenant"} }
		error make {msg: $e.msg}
	})
	tenant check-binding $node $tenant $host
	tenant check-pins $node
	tenant check-names $node
	let meta = (render app-meta $app_info.cue_path "" --tenant $tenant --host $host)
	# Before anything resolves the tenant's compose files: `docker compose config` reads what they name with this process's rights.
	tenant check-compose-sources $app_info.dir
	let compose = (render compose-config $app_info.dir --tenant)
	check-tenant-issuers $app_info.dir $compose ($node.auth?.oidc? | default {})
	refuse $app_info $node $meta $compose $meta.render.enabled
	tenant tenant-refusals $app_info.dir $node
	let facts = (render facts $app_info.dir)
	check-release-refusals $facts
	tenant-preflight $app_info $node $push_kubeconfig --check=$check --build=$build
	let services = (render build-services $compose $meta.render.enabled (render own-images $node) $facts)
	# The database stage is read the way the live release reads it, in a check too: a base the engine does not approve is refused here, before a lease or a build.
	let database_base = (push tenant-database-base $app_info.dir $node $services)
	early-secret-check $app_info $node $compose $facts $services [] --tenant --database-base $database_base
	let building = ((not $check) or $build)
	# The registry's lease, as the push identity: no other release collects the registry's garbage under this release's pushes.
	let lease = if $building { tenant with-push $push_kubeconfig { registry lease-acquire $node.build $node.name $node.namespace } } else { "" }
	let body_failure = (try {
		# A dry run with no build holds no lease: no push identity is asked for.
		if $lease != "" { tenant with-push $push_kubeconfig { renew-lease $node $lease --before-live } }
		let pushed = if $check and not $build {
			let placeholders = (render placeholder-pushed $services "release" (placeholder-database-major $app_info.name [$node.namespace]))
			if $database_base != null { $placeholders | insert "database-base" {tag: $database_base.major, digest: $database_base.digest} } else { $placeholders }
		} else {
			print $"node: (stamp) building ($services | str join ', ') for ($app_info.name) on the tenants' buildkitd"
			push tenant-images $app_info.dir $node $services (if $check { "check" } else { "release" }) $push_kubeconfig $lease
		}
		if $lease != "" { tenant with-push $push_kubeconfig { renew-lease $node $lease --before-live } }
		release-app $app_info $node $meta $compose $facts [] $pushed --check=$check --tenant --push-kubeconfig $push_kubeconfig
		if $lease != "" { tenant with-push $push_kubeconfig { renew-lease $node $lease } }
		null
	} catch {|e| (error-text $e) })
	let lease_failure = if $lease != "" { try { tenant with-push $push_kubeconfig { registry lease-release $node.build $lease }; null } catch {|e| (error-text $e) } } else { null }
	if $body_failure != null {
		error make {msg: (if $lease_failure != null { $"($body_failure); the registry lease ($lease) was not released either: ($lease_failure)" } else { $body_failure })}
	}
	# The rollout is done and the lease is not released: the release says so as a failure (the stale lease holds the registry's collection until it expires).
	if $lease_failure != null {
		if $check { error make {msg: $"the check completed and released nothing, but the registry lease ($lease) was not released: ($lease_failure)"} }
		error make {msg: $"the release completed, but the registry lease ($lease) was not released: ($lease_failure)"}
	}
}

# The text of a caught error: its msg and, for an external command's failure, what nushell keeps outside msg. A command that could not
# start (not found, not executable) has the bare msg "External command failed" and the command's name only in `details.labels`, with the
# reason in `details.help`; one that ran and failed has the exit code in its labels. The command's stderr is in neither: it went to the
# log as the command ran. Any other error is its msg, as it was.
export def error-text [e: record]: nothing -> string {
	let code = ($e.details?.code? | default "")
	if $code not-in ["nu::shell::external_command" "nu::shell::non_zero_exit_code"] { return $e.msg }
	let labels = ($e.details?.labels? | default [] | each {|l| $l.text? | default "" } | where {|t| $t != "" } | str join "; ")
	let help = ($e.details?.help? | default "")
	[$e.msg (if $labels != "" { $": ($labels)" } else { "" }) (if $help != "" { $" \(($help)\)" } else { "" })] | str join ""
}

# Whether the node's API answers through the KUBECONFIG in the environment: one request, 15 s at most (a tunnel whose ssh lives
# but is hung answers nothing, and ssh's own check of its process does not see it).
def api-answers []: nothing -> bool {
	(^kubectl get --raw /readyz --request-timeout=15s | complete).exit_code == 0
}

# `body` run where the node's API answers: through the release's own tunnel (the KUBECONFIG in the environment) when it does, else
# through one new tunnel of its own, opened once. A new tunnel whose API does not answer either fails the call, with no third try.
def with-answering-api [node: record, body: closure]: nothing -> any {
	if (api-answers) { return (do $body) }
	print -e $"node: (stamp) the node's API does not answer through the release's tunnel: opening a new one, once"
	tunnel with-tunnel $node.api $node.build {|again|
		let kubeconfig = (tunnel kubeconfig $node.context $again.api)
		try {
			with-env {KUBECONFIG: $kubeconfig} {
				if not (api-answers) { error make {msg: "the node's API does not answer through a new tunnel either"} }
				do $body
			}
		} finally { rm -f $kubeconfig }
	}
}

# The bookkeeping that follows a prune of a release that is live and whose own record is written (record-release): the collector's
# lock freed after a failed prune, the release's registry lease deleted, the prune's outcome recorded. It is never a failure of the
# release: what could not be done is answered, as text for the MAINTENANCE FAILED status (empty when all was done), and the
# outcome is recorded with it. Every step runs over an API that answers (`with-answering-api`).
export def settle-maintenance [node: record, lease: string, holder: string, failure: any, pending: string]: nothing -> string {
	let steps = {||
		# A lock the prune kept on purpose (its work may still run) is never freed here: it expires.
		let lock = if $failure != null and not (registry lock-kept $failure) { try { registry lock-release $node.build $holder; null } catch {|e| $"the registry's collection lock ($holder) was not released: (error-text $e)" } } else { null }
		let gone = if $lease != "" { try { registry lease-release $node.build $lease; null } catch {|e| $"the registry lease ($lease) was not released: (error-text $e)" } } else { null }
		# The recorded text is cut to 500 characters: the prune's own error is cut first so the notes after it fit.
		let found = ([(($failure | default "") | str substring 0..249) ($lock | default "") ($gone | default "")] | where {|t| $t != "" })
		let unrecorded = (try { if ($found | is-not-empty) { record-prune $node ($found | str join "; ") } else { record-prune $node null $pending }; null } catch {|e| $"the prune's outcome could not be recorded: ($e.msg)" })
		($found | append $unrecorded | compact | where {|t| $t != "" })
	}
	let notes = (try { with-answering-api $node $steps } catch {|e| [(($failure | default "") | str substring 0..249) $"the registry's bookkeeping was not done \(the collection lock, the release's lease, the prune's outcome\): ($e.msg)"] | where {|t| $t != "" } })
	$notes | str join "; "
}

# A lease that could not be deleted because the release's tunnel died: kubectl through a dead tunnel cannot reach the node, and a
# lease left behind blocks every other release's registry maintenance for an hour, so it is deleted over a tunnel of its own
# (one login, as the release's). A failure for any other reason is `why`, as it was; answers null once the lease is gone.
export def release-lease-after-tunnel-death [node: record, fwd: record, lease: string, why: string]: nothing -> any {
	if (tunnel alive $fwd.pid) { return $why }
	try {
		tunnel with-tunnel $node.api $node.build {|again|
			let kubeconfig = (tunnel kubeconfig $node.context $again.api)
			try { with-env {KUBECONFIG: $kubeconfig} { registry lease-release $node.build $lease } } finally { rm -f $kubeconfig }
		}
		null
	} catch {|e| $"($why); and over a new tunnel: ($e.msg)" }
}

# Releases the app in the folder (or `--app`), to production or `--preview <name>`.
def main [
	--app: string              # the app's directory, or its name in the monorepo
	--preview: string = ""     # the preview's name: its own namespace beside the release's
	--check                    # steps 0 to 4 only, every write a server dry run, nothing built (unless --build)
	--build                    # with --check: build and push the images under the tag `check`, then dry-run with their digests
	--delete                   # delete the preview's namespace (a preview only)
	--serving                  # print `serving <sha>`: the commit the release recorded in the namespace (empty when none); writes nothing
	--access                   # only report where the live database's policies, row security and grants differ from what the app's files build (access.nu); writes nothing. Exit 5: they differ
	--unquiesce                # only put back the replicas of Deployments a release left quiesced (Node.quiesce); releases nothing
	--prune                    # only the registry maintenance: prune and collect, and record the outcome (a release's retry); releases nothing. Exit 4: deferred (recorded pending), not a failure
	--verified: string = ""    # the commit cd's public checks passed for: recorded as verified when it is the one the node serves, refused when not (`--serving` then prints it as verified)
	--adopt                    # take an existing namespace the release did not label (its Namespace object labels it)
	--schema-from: string = "" # a preview's database starts as the schema (no rows) of the live namespace's database, read from its primary
	--tenant: string = ""      # a tenant's release (tenant.nu): into this namespace, which its provisioner made, as its publisher: the KUBECONFIG given, no ssh tunnel, no operator's step
	--host: string = ""        # with --tenant: the one address the namespace was given
	--push-kubeconfig: string = "" # with --tenant: who pushes the images and checks the door (the registry pod's and the gateway's port-forwards), never the publisher; empty, the pod's own account
] {
	$env.GCP_T0 = (date now)
	if ($tenant | is-not-empty) or ($host | is-not-empty) or ($push_kubeconfig | is-not-empty) {
		if ($tenant | is-empty) { error make {msg: "--host and --push-kubeconfig are a tenant's: name its namespace with --tenant"} }
		if ($host | is-empty) { error make {msg: "--tenant needs --host, the one address its namespace was given"} }
		if ($preview | is-not-empty) or $delete or ($schema_from | is-not-empty) { error make {msg: "a tenant's release is never a preview, a deletion or a schema copy: --tenant goes without --preview, --delete and --schema-from"} }
		if $adopt { error make {msg: "a tenant's namespace is its provisioner's: --adopt is not a tenant's"} }
		if $serving or ($verified | is-not-empty) or $prune or $unquiesce or $access { error make {msg: "--serving, --verified, --prune, --unquiesce and --access are the operator's: not with --tenant"} }
		if ($env.KUBECONFIG? | default "" | is-empty) or not ($env.KUBECONFIG | path exists) { error make {msg: "a tenant's release runs with the KUBECONFIG it is given: none is set (or the file is missing)"} }
	}
	let verifying = ($verified | is-not-empty)
	if ([$serving $verifying $prune $unquiesce $access] | where {|f| $f } | length) > 1 or (([$serving $verifying $prune $unquiesce $access] | any {|f| $f }) and ($check or $build or $delete or $adopt)) { error make {msg: "--serving, --verified, --prune, --unquiesce and --access go with no other flag, and one at a time"} }
	if $check and $delete { error make {msg: "--check and --delete cannot be given together: a check writes nothing, a delete is a write"} }
	if $build and not $check { error make {msg: "--build only goes with --check: a release always builds"} }
	if ($schema_from | is-not-empty) {
		if ($preview | is-empty) { error make {msg: "--schema-from copies a database's schema into a preview: it needs --preview"} }
		if $delete or $serving or $verifying or $prune or $unquiesce or $access { error make {msg: "--schema-from goes with a release of a preview, not --delete, --serving, --verified, --prune, --unquiesce or --access"} }
	}
	let app_info = (runtime resolve-app $app)
	if ($tenant | is-not-empty) {
		release-tenant $app_info $tenant $host $push_kubeconfig --check=$check --build=$build
		return
	}
	let node = (render node-config $app_info.cue_path $preview)
	if $delete {
		if ($preview | is-empty) or $node.namespace == $node.name { error make {msg: $"--delete removes a preview's namespace; ($node.namespace) is the release's"} }
	}
	if $serving {
		# What cd asks before it releases: what the node's namespace records (an absent record, or namespace, is empty):
		# `serving <sha> verified <sha> maintenance <ok|failed|pending|unknown>`.
		tunnel with-tunnel $node.api $node.build {|fwd|
			let kubeconfig = (tunnel kubeconfig $node.context $fwd.api)
			try {
				with-env {KUBECONFIG: $kubeconfig} {
					let data = (recorded-release $node.namespace)
					let maintenance = match ($data | get -o pruned | default "") { "true" => "ok", "false" => "failed", "pending" => "pending", _ => "unknown" }
					print $"serving (($data | get -o sha | default '') | str trim) verified (($data | get -o verified | default '') | str trim) maintenance ($maintenance)"
				}
			} finally {
				rm -f $kubeconfig
			}
		}
		return
	}
	if $access {
		let head = (tree-commit $app_info.dir)
		if $head == "" { error make {msg: $"($app_info.dir) is not a clean commit: --access compares the live database with the files of the commit it serves"} }
		let live = (tunnel with-tunnel $node.api $node.build {|fwd|
			let kubeconfig = (tunnel kubeconfig $node.context $fwd.api)
			try { with-env {KUBECONFIG: $kubeconfig} {
				# Other files would call an old policy put back by hand the same, or a released one a difference.
				let served = (recorded-release $node.namespace | get -o sha | default "" | str trim)
				if $served != $head { error make {msg: $"($node.namespace) serves (if $served == "" { "no recorded commit" } else { $served }) and this folder is ($head): check that commit out and run --access there"} }
				live-access $node.name $node.namespace
			} } finally { rm -f $kubeconfig }
		})
		let stated = (access stated $app_info.dir ($node | get -o database.logins | default {}))
		let diff = (access compare $live $stated)
		access text $diff $node.namespace | each {|l| print $l } | ignore
		if ($diff.live_only | is-not-empty) or ($diff.stated_only | is-not-empty) { exit 5 }
		return
	}
	if $unquiesce {
		# A release that died while its writers were quiesced (Node.quiesce) left them at 0: each goes back to the replicas recorded
		# on it. Writes nothing else.
		tunnel with-tunnel $node.api $node.build {|fwd|
			let kubeconfig = (tunnel kubeconfig $node.context $fwd.api)
			try {
				with-env {KUBECONFIG: $kubeconfig} {
					let back = (unquiesce $node.namespace)
					print (if ($back | is-empty) { $"nothing is quiesced in ($node.namespace)" } else { $"unquiesced ($back | str join ', ')" })
				}
			} finally {
				rm -f $kubeconfig
			}
		}
		return
	}
	if $prune {
		# The registry maintenance of a release that was live when its own failed: the same prune and collection, outcome recorded.
		# Exit 0: done. Exit 4: deferred (another release or collector is at the registry), recorded `pending`, to be retried
		# by the next run, not a failure. Any other failure is an error.
		let pending = (tunnel with-tunnel $node.api $node.build {|fwd|
			let kubeconfig = (tunnel kubeconfig $node.context $fwd.api)
			try {
				with-env {KUBECONFIG: $kubeconfig} {
					mut deferred = ""
					let failure = (try { $deferred = (registry prune $"127.0.0.1:($fwd.registry)" $node.build ""); null } catch {|e| $e.msg })
					record-prune $node $failure $deferred
					if $failure != null { error make {msg: $"the registry maintenance failed: ($failure)"} }
					if ($deferred | is-empty) { print $"node: (stamp) the node's registry maintenance passed" }
					$deferred
				}
			} finally {
				rm -f $kubeconfig
			}
		})
		if ($pending | is-not-empty) {
			print -e $"node: (stamp) the registry maintenance was deferred, not done \(($pending)\); recorded pending, the next run retries it"
			exit 4
		}
		return
	}
	if $verifying {
		# cd's word that the public site passed its checks for `verified`: recorded when the node serves exactly that commit, as a
		# compare-and-set on the record's resourceVersion. A conflict (the record was rewritten, by the maintenance's outcome or
		# a release) is retried while the record still names the commit; one that names another is refused.
		tunnel with-tunnel $node.api $node.build {|fwd|
			let kubeconfig = (tunnel kubeconfig $node.context $fwd.api)
			try {
				with-env {KUBECONFIG: $kubeconfig} {
					mut done = false
					mut attempt = 0
					while not $done {
						$attempt += 1
						let r = (^kubectl get configmap pronto-release -n $node.namespace --ignore-not-found -o json | complete)
						if $r.exit_code != 0 { error make {msg: $"reading the recorded release of ($node.namespace) failed: ($r.stderr | str trim)"} }
						let record = if ($r.stdout | str trim | is-empty) { {} } else { $r.stdout | from json }
						let sha = ($record | get -o data.sha | default "")
						let version = ($record | get -o metadata.resourceVersion | default "")
						if ($sha | is-empty) { error make {msg: $"($node.namespace) records no commit to mark verified (a release of a dirty tree records none)"} }
						# cd's checks were of the commit it names: a release since then (another run's) is not what they saw.
						if $sha != $verified { error make {msg: $"the node now serves ($sha), not ($verified) which the checks passed for: it is not marked verified"} }
						let p = (^kubectl patch configmap pronto-release -n $node.namespace --type merge -p ({metadata: {resourceVersion: $version}, data: {verified: $verified}} | to json --raw) | complete)
						if $p.exit_code == 0 { $done = true } else if ($p.stderr =~ "Conflict") and $attempt < 4 { print -e $"node: (stamp) the record changed while it was being marked; trying again" } else {
							error make {msg: $"marking ($verified) verified failed: ($p.stderr | str trim)"}
						}
					}
					print $"verified ($verified)"
				}
			} finally {
				rm -f $kubeconfig
			}
		}
		return
	}
	let compose = if $delete { {services: {}} } else { render compose-config $app_info.dir }
	let meta = (render app-meta $app_info.cue_path $preview)
	if not $delete { refuse $app_info $node $meta $compose $meta.render.enabled }
	let facts = if $delete { {} } else { render facts $app_info.dir }
	check-release-refusals $facts
	# `build.builder: "local"`: the images are built here, before the tunnel is open and before the registry's lease is asked, so a slow
	# build holds neither; the push (with the lease) comes after. Everything the build reads is local (the app, the rendered compose).
	let local_build = if (not $delete) and ($node.build.builder? | default "node") == "local" and ((not $check) or $build) {
		require-tools ["docker" "crane"]
		let services = (render build-services $compose $meta.render.enabled (render own-images $node) $facts)
		let tag = if $check { "check" } else if ($node.preview | is-empty) { "release" } else { $node.preview }
		print $"node: (stamp) building ($services | str join ', ') for ($app_info.name) on this machine"
		push build-local $app_info.dir $node $services $tag
	} else { null }
	let maintenance_failure = (try { tunnel with-tunnel $node.api $node.build {|fwd|
		let kubeconfig = (tunnel kubeconfig $node.context $fwd.api)
		try {
			with-env {KUBECONFIG: $kubeconfig} {
				if $delete {
					check-ownership $app_info.name $node --delete
					print $"node: (stamp) deleting namespace ($node.namespace)"
					kubectl-ok delete namespace $node.namespace --ignore-not-found --wait=true
				} else {
					let secrets = (preflight $app_info $node $fwd --check=$check --adopt=$adopt --build=$build --schema-from $schema_from)
					let services = (render build-services $compose $meta.render.enabled (render own-images $node) $facts)
					early-secret-check $app_info $node $compose $facts $services $secrets
					# The registry's lease (a release, and a check that builds: both push): held while this release pushes and until it ends, so
					# no other release collects the registry's garbage under its pushes (registry.nu).
					let lease = if (not $check) or $build { registry lease-acquire $node.build $node.name $node.namespace } else { "" }
					mut maintenance = ""
					mut live = false
					mut pruned: any = {failure: null, pending: ""}
					let holder = (registry collector-name)
					let body_failure = (try {
						# 2. build, or placeholders for a check
						renew-lease $node $lease --before-live
						let preview_tag = if ($node.preview | is-empty) { "release" } else { $node.preview }
						let pushed = if $check and not $build {
							render placeholder-pushed $services $preview_tag (placeholder-database-major $app_info.name [$node.namespace $node.name])
						} else if $local_build != null {
							print $"node: (stamp) pushing ($services | str join ', ') for ($app_info.name) to the node's registry"
							push push-built $local_build $node $fwd $services (if $check { "check" } else { $preview_tag }) $lease
						} else {
							print $"node: (stamp) building ($services | str join ', ') for ($app_info.name) on the node's buildkitd"
							build-images $app_info $node $fwd $services (if $check { "check" } else { $preview_tag }) $lease
						}
						# the lease renewed after the push, and again after the long phases that follow
						renew-lease $node $lease --before-live
						release-app $app_info $node $meta $compose $facts $secrets $pushed --check=$check --adopt=$adopt --schema-from $schema_from
						renew-lease $node $lease
						# 16. prune: the release is live and its record written, so a failure here does not undo it: it is recorded beside
						# the release (`--serving` reports it) and ends the command with a distinct status once the tunnel is closed. The
						# bookkeeping after it (the lock, the lease, the record of the outcome) is `settle-maintenance`, below.
						if not $check {
							$live = true
							mut pending = ""
							let failure = (try { $pending = (registry prune $"127.0.0.1:($fwd.registry)" $node.build $lease --holder $holder); null } catch {|e|
								print -e $"node: (stamp) MAINTENANCE FAILED: the node's registry was not pruned, the release is live: ($e.msg)"
								$e.msg
							})
							$pruned = {failure: $failure, pending: $pending}
						}
						null
					} catch {|e| (error-text $e) })
					# The lease goes whatever happened, and its release is checked (one left behind blocks the next collection for an
					# hour) without turning a live release into a plain failure. A release that is live (`$live`, set after its own
					# record was written in release-app) leaves the lock, the lease and the outcome to `settle-maintenance`: "released,
					# maintenance failed" (status 3). A body that failed (nothing is live) says its lease too.
					let lease_failure = if $lease != "" and not ($live and $body_failure == null) { try { registry lease-release $node.build $lease; null } catch {|e| release-lease-after-tunnel-death $node $fwd $lease (error-text $e) } } else { null }
					if $body_failure != null {
						# one line, whole, for the driver that reads the output (release-cron): nu wraps an error's own text at the terminal's width
						print -e $"node: (stamp) the release failed: (if $lease_failure != null { $"($body_failure); the registry lease ($lease) was not released either: ($lease_failure)" } else { $body_failure })"
						error make {msg: (if $lease_failure != null { $"($body_failure); the registry lease ($lease) was not released either: ($lease_failure)" } else { $body_failure })}
					}
					if $lease_failure != null {
						let why = $"the registry lease ($lease) was not released: ($lease_failure)"
						$maintenance = $why
						# a check released nothing: the live release's record says nothing of it, so no outcome is written there
					}
					if $live and $body_failure == null {
						$maintenance = (settle-maintenance $node $lease $holder $pruned.failure $pruned.pending)
					}
					if ($maintenance | is-empty) { null } else { $maintenance }
				}
			}
		} finally {
			rm -f $kubeconfig
		}
	} } finally { push discard-local $local_build })
	if $maintenance_failure != null {
		if $check {
			print -e $"node: (stamp) MAINTENANCE FAILED: the check released nothing, but its registry lease was left behind, which blocks the registry's maintenance for an hour: ($maintenance_failure)"
		} else {
			print -e $"node: (stamp) MAINTENANCE FAILED: released, but the registry maintenance failed, which pronto-release records, when that write landed, and --serving reports: ($maintenance_failure)"
		}
		exit 3
	}
}
