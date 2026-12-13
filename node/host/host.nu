#!/usr/bin/env nu
# The host files of a pronto node (README.md, "The node host"), rendered from a node's #Host values, and
# applied to the node or only checked against it:
#
#   nu node/host/host.nu render <host.json>                        # the files as JSON: path, mode, text
#   nu node/host/host.nu apply <host.json> [--check] [--move-k3s] [--node user@host]
#
# <host.json> is the node's #Host exported (`cue export -e host --out json`). Without --node it works on this
# machine (as the node itself would), with it over ssh and sudo: each read, write and systemctl call is an ssh login of
# its own (BatchMode, with a connect timeout), none retried, because a failed login gets the Mac banned by the node's
# CrowdSec. --check changes nothing and exits 1 on any drift.
# --root <dir> puts every path under it (for the tests; then the owner compared is the user's alone, as a group may come
# from the folder). Needs `cue` on the PATH, which vets the values against #Host before anything is written.

const here = path self | path dirname

const gc_script = "/usr/local/lib/pronto/docker-gc.sh"
const gc_env = "/etc/pronto/docker-gc.env"
const gc_service = "/etc/systemd/system/pronto-docker-gc.service"
const gc_timer = "/etc/systemd/system/pronto-docker-gc.timer"
const gc_unit = "pronto-docker-gc.timer"

const heal_script = "/usr/local/lib/pronto/dapr-heal.sh"
const heal_env = "/etc/pronto/dapr-heal.env"
const heal_service = "/etc/systemd/system/pronto-dapr-heal.service"
const heal_timer = "/etc/systemd/system/pronto-dapr-heal.timer"
const heal_unit = "pronto-dapr-heal.timer"
const heal_service_unit = "pronto-dapr-heal.service"

export const critical_note = "not set by apply"

# Where a retired image cron file is kept (apply never deletes it): the same path under this folder.
const retired_dir = "/var/lib/pronto/retired"

const watch_script = "/usr/local/lib/pronto/disk-watch.sh"
const watch_env = "/etc/pronto/disk-watch.env"
const watch_service = "/etc/systemd/system/pronto-disk-watch.service"
const watch_timer = "/etc/systemd/system/pronto-disk-watch.timer"
const watch_unit = "pronto-disk-watch.timer"
const watch_service_unit = "pronto-disk-watch.service"

# k3s's own slice and the drop-in that puts k3s.service in it (PRONTO-3783). system.slice is never touched.
# The name holds no dash: systemd nests a slice on every `-` of its name, so a `pronto-k3s.slice` would land under
# pronto.slice at its own weight and the weight here would never compete with kubepods at the root.
const k3s_slice = "/etc/systemd/system/k3sguard.slice"
const k3s_dropin = "/etc/systemd/system/k3s.service.d/50-pronto-slice.conf"
const k3s_unit = "k3s.service"
# Where k3s.service lands when the drop-in took effect (systemctl show -p ControlGroup).
const k3s_cgroup = "/k3sguard.slice/k3s.service"
# What the move waits for, off the node itself: its own name as k3s names it, and the Ready condition of that node. Both are literal
# (`$(...)`, a `{...}` jsonpath with quotes of its own), so they are pieces of the command, no interpolation of nushell's.
const k3s_node_name = "$(hostname)"
const k3s_ready_jsonpath = '{.status.conditions[?(@.type=="Ready")].status}'

# Whether the drop-in took effect: the cgroup k3s.service runs in must be the slice's. "" when it is, else what is
# said of it (the value systemd gave, or that it gave none). Pure: the node's answer is read by apply.
export def k3s-cgroup-drift [got: string, want: string]: nothing -> string {
	let g = ($got | str trim)
	if $g == $want { return "" }
	if $g == "" { "k3s.service runs outside its slice (systemctl showed no ControlGroup), needs a restart and a daemon-reload" } else { $"k3s.service runs in ($g), not ($want): the slice or the drop-in did not take, needs a restart and a daemon-reload" }
}

# The command each supported launcher runs as: fixed, absolute, root's (a value of the host JSON is never a path).
def heal-kubectl [launcher: string]: nothing -> string {
	match $launcher {
		"k3s kubectl" => "/usr/local/bin/k3s kubectl"
		"kubectl" => "/usr/local/bin/kubectl"
		_ => { error make {msg: $"node-host: daprHeal.kubectl ($launcher) is not a supported launcher"} }
	}
}

# The timers a host holds: the cleanup's always, the Dapr sidecar's when #Host says daprHeal.
def timers [host: record]: nothing -> list<string> {
	[$gc_unit] ++ (if ($host.daprHeal? != null) { [$heal_unit] } else { [] }) ++ (if ($host.diskWatch? != null) { [$watch_unit] } else { [] })
}

# One text file's body, ending in one newline.
def lines [text: string]: nothing -> string { ($text | str trim --right --char "\n") + "\n" }

# The values must be what #Host allows: they are written into a script's settings and a unit file, so a hand-edited
# json must not carry a quote or a newline into them. Only the section this module sets is vetted (a repository's host
# holds others of its own); the schema is the one beside this file.
# `value` vetted against the schema's `def`, as JSON on cue's standard input: no temporary file, so an interrupt leaves none (a section
# holds the channel's URL, which is its key). Returns the error text, every quoted literal redacted (cue echoes a value it refuses, in Go quotes, whatever the scheme or the text after a quote), or "" when it holds.
def vet-section [value: any, def: string]: nothing -> string {
	let r = (try { $value | to json | do { ^cue vet -c ($here | path join schema host.cue) json: - -d $def } | complete } catch {
		error make {msg: "node-host: cue is required (it vets the values against #Host) and could not be run"}
	})
	if $r.exit_code == 0 { return "" }
	$r.stderr | str trim | str replace --all --regex '"(?:[^"\\]|\\.)*"' '"<redacted>"'
}

export def vet [host: record] {
	let r = (vet-section $host.dockerGC '#DockerGC')
	if $r != "" { error make {msg: $"node-host: the host's dockerGC is not what #Host allows: ($r)"} }
	if ($host.imageCron? != null) {
		let c = (vet-section $host.imageCron '#ImageCron')
		if $c != "" { error make {msg: $"node-host: the host's imageCron is not what #Host allows: ($c)"} }
	}
	if ($host.daprHeal? != null) {
		let v = (vet-section $host.daprHeal '#DaprHeal')
		if $v != "" { error make {msg: $"node-host: the host's daprHeal is not what #Host allows: ($v)"} }
	}
	# The alarm must ring before the kubelet evicts: #Host holds that across the two sections, so both are vetted whole when both are set.
	if ($host.kubelet? != null) and ($host.diskWatch? != null) {
		let b = (vet-section {dockerGC: $host.dockerGC, kubelet: $host.kubelet, diskWatch: $host.diskWatch} '#Host')
		if $b != "" { error make {msg: $"node-host: the host's kubelet and diskWatch are not what #Host allows together: ($b)"} }
	}
	for sec in [[key def]; ["diskWatch" "#DiskWatch"] ["critical" "#Critical"] ["k3sSlice" "#K3sSlice"]] {
		let v = ($host | get --optional $sec.key)
		if $v == null { continue }
		let e = (vet-section $v $sec.def)
		if $e != "" { error make {msg: $"node-host: the host's ($sec.key) is not what #Host allows: ($e)"} }
	}
	# The pattern is run by bash on the node (docker-gc.sh): an invalid ERE is status 2 there, which the cleanup loop would
	# read as "no tag matches" and keep every image. It is checked here by the operator's bash, not the node's (the node's
	# script checks it again before its loop and fails the unit); the two differ only in the regex library's version.
	let ere = (do { ^bash -c '[[ "" =~ $1 ]]; [ $? -ne 2 ]' _ $host.dockerGC.refPattern } | complete)
	if $ere.exit_code != 0 { error make {msg: $"node-host: the host's dockerGC refPattern is not a valid bash ERE: ($host.dockerGC.refPattern)"} }
}

# The files the host holds, from its #Host values: [{path, mode, text}], in the order they are written: the settings
# before the script that reads them, so a run that stops between the two leaves a pair the old script (which ignores
# the settings) and the new one both work with.
export def render [host: record]: nothing -> list<record> {
	vet $host
	let gc = $host.dockerGC
	let head = "# pronto-plugins node/host (docker cleanup): Docker's disk kept bounded."
	let gc_files = [
		{path: $gc_env, mode: "644", text: (lines ([
			"# pronto-plugins node/host (docker cleanup): what docker-gc.sh reads, from the node's #Host dockerGC."
			$"PATTERN='($gc.refPattern)'"
			$"MIN_AGE_HOURS=($gc.minAgeHours)"
			$"BUILD_CACHE_GB=($gc.buildCacheGB)"
			$"CAP_GB=($gc.capGB)"
		] | str join "\n"))}
		{path: $gc_script, mode: "755", text: (lines (open --raw ($here | path join docker-gc.sh)))}
		{path: $gc_service, mode: "644", text: (lines ([
			$head "[Unit]" "Description=Remove the node's old Docker images and build cache" "After=docker.service" ""
			"[Service]" "Type=oneshot" $"ExecStart=/bin/bash ($gc_script)" "Nice=19" "IOSchedulingClass=idle"
		] | str join "\n"))}
		{path: $gc_timer, mode: "644", text: (lines ([
			$head "[Unit]" "Description=Run pronto-docker-gc.service" ""
			"[Timer]" $"OnCalendar=($gc.onCalendar)" "Persistent=true" "" "[Install]" "WantedBy=timers.target"
		] | str join "\n"))}
	]
	# k3s and the system's own slice (PRONTO-3783): on 2026-12-11 kine's SQLite was CPU-starved. k3s.service runs outside kubepods, so
	# it competes for CPU only through the root of the cgroup tree; a slice of its own at a weight guarantees it a share when the node is
	# contended, and at the root its weight competes with system.slice, user.slice and kubepods' alike. The drop-in puts k3s.service in
	# that slice; system.slice is left alone, since k3s's own unit is what the node's k3s package owns. A host that says no k3sSlice
	# renders neither file, so an existing node's render is byte for byte what it was, and apply removes the two where it finds them.
	let k3s_files = if ($host.k3sSlice? == null) { [] } else {
		# PRONTO-3783/3727: on 12-11 kine/SQLite was CPU-starved; k3s.service runs outside kubepods, and its own slice at weight 400
		# competes at the root with system.slice, user.slice and kubepods when the node is contended.
		let k3s_head = "# pronto-plugins node/host (k3s slice): k3s keeps a share of the CPU when the node is contended."
		[
			{path: $k3s_slice, mode: "644", text: (lines ([
				$k3s_head "[Slice]" $"CPUWeight=($host.k3sSlice.cpuWeight)"
			] | str join "\n"))}
			{path: $k3s_dropin, mode: "644", text: (lines ([
				$k3s_head "[Service]" $"Slice=($k3s_slice | path basename)"
			] | str join "\n"))}
		]
	}
	let watch_files = if ($host.diskWatch? == null) { [] } else {
		let w = $host.diskWatch
		let watch_head = "# pronto-plugins node/host (disk watch): a filesystem filling is posted to the operator's channel."
		[
			# 600: the URL is the channel's key.
			{path: $watch_env, mode: "600", text: (lines ([
				"# pronto-plugins node/host (disk watch): what disk-watch.sh reads, from the node's #Host diskWatch."
				$"MOUNTS='($w.mounts | str join ' ')'"
				$"THRESHOLD_PERCENT=($w.thresholdPercent)"
				$"RENOTIFY_MINUTES=($w.renotifyMinutes)"
				$"NOTIFY_URL='($w.notifyUrl)'"
			] | str join "\n"))}
			{path: $watch_script, mode: "755", text: (lines (open --raw ($here | path join disk-watch.sh)))}
			{path: $watch_service, mode: "644", text: (lines ([
				$watch_head "[Unit]" "Description=Post to the operator when a filesystem of the node is filling" "After=local-fs.target network-online.target" "Wants=network-online.target" ""
				# Not root: it reads df and posts. The settings come from the manager (EnvironmentFile is read as root), the marks live in StateDirectory.
				"[Service]" "Type=oneshot" $"EnvironmentFile=($watch_env)" $"ExecStart=/bin/bash ($watch_script)" "Nice=19" "TimeoutStartSec=120"
				"DynamicUser=yes" "StateDirectory=pronto/disk-watch" "NoNewPrivileges=yes" "ProtectSystem=strict" "ProtectHome=yes" "PrivateTmp=yes" "PrivateDevices=yes"
				"CapabilityBoundingSet=" "RestrictAddressFamilies=AF_INET AF_INET6 AF_UNIX" "ProtectKernelTunables=yes" "ProtectControlGroups=yes"
			] | str join "\n"))}
			{path: $watch_timer, mode: "644", text: (lines ([
				$watch_head "[Unit]" "Description=Run pronto-disk-watch.service" ""
				"[Timer]" $"OnCalendar=($w.onCalendar)" "" "[Install]" "WantedBy=timers.target"
			] | str join "\n"))}
		]
	}
	if ($host.daprHeal? == null) { return ($gc_files ++ $watch_files ++ $k3s_files) }
	let heal = $host.daprHeal
	let heal_head = "# pronto-plugins node/host (Dapr sidecar): a pod that asks for one and runs none is rolled."
	$gc_files ++ [
		{path: $heal_env, mode: "644", text: (lines ([
			"# pronto-plugins node/host (Dapr sidecar): what dapr-heal.sh reads, from the node's #Host daprHeal."
			$"KUBECTL='(heal-kubectl $heal.kubectl)'"
			$"NAMESPACES='($heal.namespaces | str join ' ')'"
			$"GRACE_SECONDS=($heal.graceSeconds)"
			$"COOLDOWN_MINUTES=($heal.cooldownMinutes)"
		] | str join "\n"))}
		{path: $heal_script, mode: "755", text: (lines (open --raw ($here | path join dapr-heal.sh)))}
		{path: $heal_service, mode: "644", text: (lines ([
			$heal_head "[Unit]" "Description=Roll the workloads whose pods run no Dapr sidecar" "After=k3s.service" ""
			"[Service]" "Type=oneshot" $"ExecStart=/bin/bash ($heal_script)" "Nice=19"
		] | str join "\n"))}
		{path: $heal_timer, mode: "644", text: (lines ([
			$heal_head "[Unit]" "Description=Run pronto-dapr-heal.service" ""
			"[Timer]" $"OnCalendar=($heal.onCalendar)" "Persistent=true" "" "[Install]" "WantedBy=timers.target"
		] | str join "\n"))}
	] ++ $watch_files ++ $k3s_files
}

# Runs a shell script on the node (ssh, as root through sudo unless --plain) or here. $stdin, when given, is its
# standard input. The script reaches the node's shell single-quoted, so the login shell expands nothing in it.
export def sh [node: string, script: string, stdin?: string, --plain]: nothing -> record {
	if $node == "" {
		if $stdin == null { return (do { ^bash -c $script } | complete) }
		return ($stdin | do { ^bash -c $script } | complete)
	}
	let quoted = ($script | str replace --all "'" "'\\''")
	let remote = if $plain { $script } else { $"sudo bash -c '($quoted)'" }
	let opts = [-o BatchMode=yes -o ConnectTimeout=10 -o ServerAliveInterval=5 -o ServerAliveCountMax=2]
	if $stdin == null { do { ^ssh ...$opts $node $remote } | complete } else { $stdin | do { ^ssh ...$opts $node $remote } | complete }
}

export def must [r: record, what: string]: nothing -> string {
	if $r.exit_code != 0 { error make {msg: $"node-host: ($what) failed: ($r.stderr | str trim)"} }
	$r.stdout
}

# What a cgroup systemd gave is said as in a message: its value, or "(none)" when it gave none.
def cgroup-said [got: string]: nothing -> string {
	let g = ($got | str trim)
	if $g == "" { "(none)" } else { $g }
}

# What is said of a k3s.service the drop-in has not moved: where it runs, where it wants to, and the flag that moves it.
def k3s-pending [got: string]: nothing -> string {
	$"k3s restart pending: k3s is in (cgroup-said $got), wants ($k3s_cgroup); rerun with --move-k3s"
}

# One step of the move, said as it runs: `timeout 180 systemctl <args>`. 255 is ssh's own failure (a lost login) and stops the run;
# any other non-zero is the command's own, and stops it too, so the node's k3s is never left in a step half done.
def k3s-step [node: string, said: string, args: string]: nothing -> record {
	print $said
	let r = (sh $node $"timeout 180 systemctl ($args)")
	if $r.exit_code == 255 { error make {msg: $"node-host: ($said): ssh failed, stopping: ($r.stderr | str trim)"} }
	if $r.exit_code != 0 { error make {msg: $"node-host: ($said) failed \(exit ($r.exit_code)\): ($r.stderr | str trim)"} }
	$r
}

# The rollback of a move that did not take: the drop-in goes, systemd reads the units again, and k3s starts in the slice it was in
# before. Every step of it is a `must`, so a rollback that cannot start k3s errors as loudly as the move that failed.
def roll-back-k3s-move [node: string, root: string] {
	let dropin = $root + $k3s_dropin
	must (sh $node $"rm -f '($dropin)'") $"removing ($dropin)" | ignore
	print $"removed ($dropin)"
	must (sh $node "timeout 180 systemctl daemon-reload") "systemctl daemon-reload" | ignore
	print "systemctl daemon-reload"
	must (sh $node $"timeout 180 systemctl start ($k3s_unit)") $"starting ($k3s_unit) again" | ignore
	print $"started ($k3s_unit) again"
}

# A move that ended with k3s down: the old state is put back and the run stops there, the node's k3s running as it did before.
def fail-k3s-move [node: string, root: string] {
	print --stderr "node-host: rolling the move back: the drop-in goes, systemd reads the units again, and k3s starts in the slice it was in"
	roll-back-k3s-move $node $root
	error make {msg: "node-host: k3s did not come back after moving it into /k3sguard.slice: the drop-in is removed and k3s is started again in its old slice; read journalctl -u k3s"}
}

# Whether k3s is up now and its node Ready: the unit is asked first (no kubectl against a k3s that is not running), then the node's
# own condition. Every call carries a timeout; an ssh that failed (255) is an error, never "not ready".
def k3s-up [node: string, kubectl: string]: nothing -> record {
	let a = (sh $node $"timeout 30 systemctl is-active --quiet ($k3s_unit)")
	if $a.exit_code == 255 { error make {msg: $"node-host: asking whether ($k3s_unit) is active: ($a.stderr | str trim)"} }
	if $a.exit_code != 0 { return {active: false, ready: false} }
	let r = (sh $node $"timeout 60 ($kubectl) get node ($k3s_node_name) -o jsonpath='($k3s_ready_jsonpath)'")
	if $r.exit_code == 255 { error make {msg: $"node-host: asking whether the node is Ready: ($r.stderr | str trim)"} }
	if $r.exit_code != 0 { return {active: true, ready: false} }
	{active: true, ready: (($r.stdout | str trim) == "True")}
}

# The start that puts k3s back after a failed reload between the stop and the start of a move. It is a `must` like the rollback's: a
# k3s that will not start is said as loudly as the move that failed, and it is said before, so the operator reads both.
def restart-k3s-after-failed-reload [node: string, code: int, stderr: string] {
	let start = (sh $node $"timeout 180 systemctl start ($k3s_unit)")
	must $start $"starting ($k3s_unit) again" | ignore
	let back = if $start.exit_code == 0 { "" } else { $"; ($k3s_unit) did not start either \(exit ($start.exit_code)\)" }
	let why = if $code == 255 { "ssh failed" } else { $"it failed \(exit ($code)\)" }
	error make {msg: $"node-host: systemctl daemon-reload after stopping ($k3s_unit) $why: ($stderr | str trim)$back. k3s was restarted in its old cgroup, not in ($k3s_cgroup); the drop-in is still in place, so rerun with --move-k3s"}
}

# Moving k3s.service into its slice, which only a stop and a start do: systemd ignores a new Slice= for a unit that already has a
# cgroup, so the drop-in, a daemon-reload and even a restart all leave it in the slice it started in. Asked for by --move-k3s, never
# by --check. What the move must end in is read again off systemd: the unit active and the node Ready, then the cgroup it is in.
def move-k3s [node: string, root: string] {
	# KillMode=process means stopping k3s leaves the pods' containerd-shims running, so the pods are not killed; only k3s's own process restarts.
	k3s-step $node "stopping k3s" $"stop ($k3s_unit)" | ignore
	# The reload between the stop and the start is the one step that can fail with k3s already down, so a failure here starts k3s again
	# rather than leave the node without its only kubernetes process: k3s comes back in the cgroup it stopped in, and the drop-in stays
	# for the next --move-k3s.
	let reloaded = (sh $node "timeout 180 systemctl daemon-reload")
	if $reloaded.exit_code != 0 {
		restart-k3s-after-failed-reload $node $reloaded.exit_code $reloaded.stderr
	}
	print "starting k3s"
	let started = (sh $node $"timeout 180 systemctl start ($k3s_unit)")
	if $started.exit_code == 255 { error make {msg: $"node-host: starting ($k3s_unit): ssh failed, stopping: ($started.stderr | str trim)"} }
	if $started.exit_code != 0 {
		print --stderr $"node-host: ($k3s_unit) did not start \(exit ($started.exit_code)\): ($started.stderr | str trim)"
		fail-k3s-move $node $root
	}
	# Active and Ready within the bound; only then is the cgroup asked.
	let kubectl = $root + (heal-kubectl "k3s kubectl")
	mut active = false
	mut ready = false
	let until = (date now) + 120sec
	while not $ready {
		let st = (k3s-up $node $kubectl)
		if $st.active { $active = true }
		if $st.ready { $ready = true; break }
		if (date now) >= $until { break }
		sleep 5sec
	}
	if not $active {
		print --stderr $"node-host: ($k3s_unit) never became active within 120 s of the move"
		fail-k3s-move $node $root
	}
	if not $ready { error make {msg: $"node-host: ($k3s_unit) is up but the node is not Ready 120 s after being moved into ($k3s_cgroup): it is left running, nothing more done"} }
	let again = (must (sh $node $"systemctl show -p ControlGroup --value ($k3s_unit)") $"reading the cgroup of ($k3s_unit) again")
	if (k3s-cgroup-drift $again $k3s_cgroup) != "" {
		error make {msg: $"node-host: ($k3s_unit) is still in (cgroup-said $again) after being moved into ($k3s_cgroup): it is left running, nothing more done"}
	}
	print $"k3s moved into ($k3s_cgroup)"
}

# Sets what drifted, or with $check only says; returns the drift said.
export def apply [host: record, --check, --node: string = "", --root: string = "", --move-k3s]: nothing -> list<string> {
	mut drift = []
	mut changed = false
	# Who the files belong to: root on the node (sudo), whoever runs it for --root, as the tests do.
	let owner = (must (sh $node "echo $(id -un):$(id -gn)") "asking who the files belong to" | str trim)
	for f in (render $host) {
		let path = $root + $f.path
		# Absent reads as empty; a failed ssh or sudo is an error, never "absent". The mode and owner are the file's too: a
		# 0666 settings file, or one a user owns, is drift (the script sources it as root).
		let now = (must (sh $node $"if [ -e '($path)' ]; then cat '($path)'; fi") $"reading ($path)")
		let meta = (must (sh $node $"if [ -e '($path)' ]; then stat -c '%a %U:%G' '($path)' 2>/dev/null || stat -f '%Lp %Su:%Sg' '($path)'; fi") $"reading the mode of ($path)" | str trim)
		# Under --root (the tests) the group may come from the folder: the user alone is compared.
		let have = if $root == "" { $meta } else { $meta | split row ":" | first }
		let want = if $root == "" { $"($f.mode) ($owner)" } else { $"($f.mode) ($owner | split row ':' | first)" }
		if $now == $f.text and $have == $want { continue }
		let what = if $now == $f.text { $"has mode and owner ($meta), not ($f.mode) ($owner)" } else { "differs" }
		$drift = ($drift | append $"($path) ($what)")
		print $"drift: ($path) ($what)"
		if not $check {
			# Whole beside the file, then renamed over it: a full disk leaves the old file.
			let dir = ($path | path dirname)
			let tmp = $"($path).new"
			must (sh $node $"mkdir -p '($dir)' && rm -f '($tmp)' && \(umask 077 && cat > '($tmp)'\) && chmod ($f.mode) '($tmp)' && mv -f '($tmp)' '($path)' || { rm -f '($tmp)'; exit 1; }" $f.text) $"writing ($path)" | ignore
			print $"wrote ($path)"
			$changed = true
		}
	}
	# The image's cron files the host retires: moved, never deleted, to the same path under the retired folder (mode kept), so that
	# a path no longer listed is moved back. A listed path already retired is as declared; one that is in neither place is too (the
	# image never had it).
	let listed = ($host.imageCron?.remove? | default [])
	for p in $listed {
		let path = $root + $p
		let there = ((must (sh $node $"if [ -e '($path)' ] || [ -L '($path)' ]; then echo yes; fi") $"looking for ($path)" | str trim) == "yes")
		if not $there { continue }
		let to = $root + $retired_dir + $p
		# Only a plain file is retired: a link or a folder could not be told apart from a file when it is moved back.
		let plain = (sh $node $"[ -f '($path)' ] && [ ! -L '($path)' ]")
		if $plain.exit_code == 255 { error make {msg: $"node-host: checking ($path): ($plain.stderr | str trim)"} }
		if $plain.exit_code != 0 { error make {msg: $"node-host: ($path) is not a plain file: it is not retired"} }
		# An earlier retired copy is never overwritten.
		let held = ((must (sh $node $"if [ -e '($to)' ] || [ -L '($to)' ]; then echo yes; fi") $"looking for ($to)" | str trim) == "yes")
		if $held { error make {msg: $"node-host: ($path) cannot be retired: a retired copy is already at ($to)"} }
		$drift = ($drift | append $"($path) is an image cron file the host retires")
		print $"drift: ($path) is an image cron file the host retires"
		if not $check {
			must (sh $node $"mkdir -p '($to | path dirname)' && mv -n '($path)' '($to)'") $"retiring ($path)" | ignore
			print $"retired ($path) to ($to)"
		}
	}
	let kept = (must (sh $node $"if [ -d '($root + $retired_dir)/etc' ]; then find '($root + $retired_dir)/etc' -mindepth 2 -maxdepth 2 ! -type d; fi") "listing the retired cron files" | split row "\n" | where {|l| $l != ""})
	for k in $kept {
		let p = ($k | str replace ($root + $retired_dir) "")
		if ($p =~ '^/etc/cron\.(hourly|daily|weekly)/[A-Za-z0-9._-]+$') and ($p not-in $listed) {
			let back = $root + $p
			$drift = ($drift | append $"($back) is retired but the host no longer lists it")
			print $"drift: ($back) is retired but the host no longer lists it"
			if not $check {
				# One script, so the check and the move are not two logins: nothing is overwritten.
				let r = (sh $node $"mkdir -p '($back | path dirname)' && { [ -e '($back)' ] || [ -L '($back)' ]; } && exit 3; mv -n '($k)' '($back)'")
				if $r.exit_code == 3 { error make {msg: $"node-host: ($back) exists again: the retired copy is kept at ($k)"} }
				must $r $"restoring ($back)" | ignore
				print $"restored ($back)"
			}
		}
	}
	# A host that no longer says daprHeal (or never did) holds none of its files: a repair timer left from when it did would go on rolling
	# workloads of namespaces nobody lists any more. It is drift; apply stops and disables it, removes the four files and (below) reloads systemd.
	# The same for diskWatch (its timer would go on posting to a channel nobody lists any more).
	for sec in [
		{key: "daprHeal", timer: $heal_timer, service: $heal_service, script: $heal_script, env: $heal_env, unit: $heal_unit, service_unit: $heal_service_unit}
		{key: "diskWatch", timer: $watch_timer, service: $watch_service, script: $watch_script, env: $watch_env, unit: $watch_unit, service_unit: $watch_service_unit}
	] {
	if ($host | get --optional $sec.key) == null {
		let left = ([$sec.timer $sec.service $sec.script $sec.env] | where {|f|
			let path = $root + $f
			(must (sh $node $"if [ -e '($path)' ]; then echo yes; fi") $"looking for ($path)" | str trim) == "yes"
		})
		if ($left | is-not-empty) {
			for f in $left {
				$drift = ($drift | append $"($root + $f) is installed but the host has no ($sec.key)")
				print $"drift: ($root + $f) is installed but the host has no ($sec.key)"
			}
			if not $check {
				# The timer is disabled and stopped and its service (a sweep that may be running) stopped; the files are removed only once systemd says
				# so: both inactive, the timer disabled or absent. A failed stop, or a state that cannot be read, is an error with the files kept, so the
				# next apply finds the drift again.
				let off = (sh $node $"systemctl disable --now ($sec.unit)")
				if $off.exit_code == 255 { error make {msg: $"node-host: disabling ($sec.unit): ($off.stderr | str trim)"} }
				let stop = (sh $node $"systemctl stop ($sec.service_unit)")
				if $stop.exit_code == 255 { error make {msg: $"node-host: stopping ($sec.service_unit): ($stop.stderr | str trim)"} }
				for unit in [$sec.unit $sec.service_unit] {
					let active = (sh $node $"systemctl is-active ($unit)")
					if $active.exit_code == 255 { error make {msg: $"node-host: asking whether ($unit) is active: ($active.stderr | str trim)"} }
					let a = ($active.stdout | str trim)
					if $a in ["active" "activating" "reloading" "deactivating"] { error make {msg: $"node-host: ($unit) is still ($a) after being stopped: its files are kept"} }
					if $a not-in ["inactive" "failed" "unknown"] { error make {msg: $"node-host: the state of ($unit) is unreadable \(($a), ($active.stderr | str trim)\): its files are kept"} }
				}
				let enabled = (sh $node $"systemctl is-enabled ($sec.unit)")
				if $enabled.exit_code == 255 { error make {msg: $"node-host: asking whether ($sec.unit) is enabled: ($enabled.stderr | str trim)"} }
				let e = ($enabled.stdout | str trim)
				# Absent is a fact about the file, not systemd's wording (newer versions say not-found): with the timer's file already gone, no state
				# or `not-found` is what a unit that is not loaded gives.
				let timer_there = ((must (sh $node $"if [ -e '($root + $sec.timer)' ]; then echo yes; fi") $"looking for ($root + $sec.timer)" | str trim) == "yes")
				let absent = (not $timer_there and $e in ["" "not-found"])
				if not ($absent or $e in ["disabled" "masked" "masked-runtime"]) { error make {msg: $"node-host: ($sec.unit) is not disabled \(($e), ($enabled.stderr | str trim)\): its files are kept"} }
				for f in $left { must (sh $node $"rm -f '($root + $f)'") $"removing ($root + $f)" | ignore; print $"removed ($root + $f)" }
				$changed = true
			}
		}
	}
	}
	# A host that no longer says k3sSlice (or never did) holds no slice and no drop-in: k3s.service left in one would go on holding
	# the weight the host no longer asks for. Both are drift; apply removes them and (below) reloads systemd. Neither is a unit of its
	# own, so there is nothing to disable or stop: the files are only removed.
	if ($host.k3sSlice? == null) {
		let left = ([$k3s_slice $k3s_dropin] | where {|f|
			let path = $root + $f
			(must (sh $node $"if [ -e '($path)' ]; then echo yes; fi") $"looking for ($path)" | str trim) == "yes"
		})
		if ($left | is-not-empty) {
			for f in $left {
				$drift = ($drift | append $"($root + $f) is installed but the host has no k3sSlice")
				print $"drift: ($root + $f) is installed but the host has no k3sSlice"
			}
			if not $check {
				for f in $left { must (sh $node $"rm -f '($root + $f)'") $"removing ($root + $f)" | ignore; print $"removed ($root + $f)" }
				$changed = true
			}
		}
	}
	# systemd runs the units it last loaded: files that match on disk are not the units running. A run that stopped between
	# writing a unit and reloading leaves every file matching, so a pending reload is asked of systemd itself, for the
	# service and the timer, and is drift (--check) or is done (apply) whatever this run wrote.
	mut reload_pending = false
	# k3s.service is one of ours once the host says k3sSlice: its drop-in is a unit file too, and a pending reload is what says
	# systemd has not read it yet.
	let reload_units = ((timers $host) | each {|t| [($t | str replace ".timer" ".service") $t] } | flatten)
		| append (if ($host.k3sSlice? != null) { [$k3s_unit] } else { [] })
	for unit in $reload_units {
		let q = (sh $node $"systemctl show -p NeedDaemonReload --value ($unit)")
		if $q.exit_code != 0 { error make {msg: $"node-host: asking whether ($unit) needs a daemon-reload: ($q.stderr | str trim)"} }
		if ($q.stdout | str trim) == "yes" {
			$reload_pending = true
			if not $changed {
				$drift = ($drift | append $"($unit) needs a daemon-reload")
				print $"drift: ($unit) needs a daemon-reload"
			}
		}
	}
	if not $check and ($changed or $reload_pending) { must (sh $node "systemctl daemon-reload") "systemctl daemon-reload" | ignore; print "systemctl daemon-reload" }
	# And one that does say it: the drop-in on disk is not the unit running. systemd ignores a new Slice= for a unit that already has a
	# cgroup, so the drop-in, the reload above and even a restart leave k3s.service in the slice it started in: only a stop and a start
	# moves it. Asked of systemd here, after the reload, so the cgroup read is the one it has now (--check runs no reload, and the unit
	# running is what is asked). Without --move-k3s it is drift the operator is told of; with it, and never under --check, the move is
	# done and the cgroup read again (below, in move-k3s) is what decides.
	if ($host.k3sSlice? != null) {
		let got = (must (sh $node $"systemctl show -p ControlGroup --value ($k3s_unit)") $"reading the cgroup of ($k3s_unit)")
		if (k3s-cgroup-drift $got $k3s_cgroup) != "" {
			if $move_k3s and not $check {
				move-k3s $node $root
			} else {
				let pending = (k3s-pending $got)
				$drift = ($drift | append $pending)
				print $"drift: ($pending)"
			}
		}
	}
	# Each timer starts at boot and is running now, and its job's last run did not fail (setting the timer
	# again does not clear that: the operator reads journalctl -u).
	for timer in (timers $host) {
		let service = ($timer | str replace ".timer" ".service")
		# 255 is ssh's own failure, not an answer: a login that failed must not read as "not failed" or "not enabled".
		let failed = (sh $node $"systemctl is-failed --quiet ($service)")
		if $failed.exit_code == 255 { error make {msg: $"node-host: asking whether ($service) failed: ($failed.stderr | str trim)"} }
		if $failed.exit_code == 0 {
			print $"drift: ($service) failed its last run"
			if $changed {
				# The files it failed on are set right: run it again (a oneshot, under a timeout) and ask again, so a repair is not
				# reported as a failure.
				print $"running ($service) again"
				let started = (sh $node $"timeout 600 systemctl start ($service)")
				if $started.exit_code == 255 { error make {msg: $"node-host: running ($service) again: ($started.stderr | str trim)"} }
				if $started.exit_code == 124 {
					# Still running after 600 s: not repaired, and not failed either; it is drift and the run exits 1.
					print $"($service) is still running after 600 s"
					$drift = ($drift | append $"($service) is still running after 600 s: its last run failed")
				} else {
					let again = (sh $node $"systemctl is-failed --quiet ($service)")
					if $again.exit_code == 255 { error make {msg: $"node-host: asking whether ($service) failed again: ($again.stderr | str trim)"} }
					# 0 from start and not failed any more: repaired. Anything else (start's own failure, or still failed) still fails.
					if $started.exit_code == 0 and $again.exit_code != 0 {
						print $"($service) ran again and did not fail"
						$drift = ($drift | append $"($service) failed its last run and was run again")
					} else {
						$drift = ($drift | append $"($service) failed its last run")
					}
				}
			} else {
				$drift = ($drift | append $"($service) failed its last run")
			}
		}
		let state = (sh $node $"systemctl is-enabled --quiet ($timer) && systemctl is-active --quiet ($timer)")
		if $state.exit_code == 255 { error make {msg: $"node-host: asking whether ($timer) runs: ($state.stderr | str trim)"} }
		let on = ($state.exit_code == 0)
		if not $on {
			$drift = ($drift | append $"($timer) is not enabled and active")
			print $"drift: ($timer) is not enabled and active"
			if not $check {
				must (sh $node $"systemctl enable --now ($timer)") $"enabling ($timer)" | ignore
				print $"enabled ($timer)"
			}
		}
	}
	# The workloads the host says must outlive an eviction run under a system-*-critical class. Only read: the class is set by each
	# workload's own manifest, so apply cannot repair this and says so. An unreadable cluster is an error, never "no drift".
	if ($host.critical? != null) {
		let kubectl = $root + (heal-kubectl $host.critical.kubectl)
		for w in $host.critical.workloads {
			let what = $"($w.namespace)/($w.kind | str lowercase)/($w.name)"
			let got = (must (sh $node $"($kubectl) get ($w.kind | str lowercase) ($w.name) -n ($w.namespace) --ignore-not-found --request-timeout=20s -o jsonpath='{.metadata.name}/{.spec.template.spec.priorityClassName}'") $"reading ($what)" | str trim)
			let class = if $got == "" { null } else { $got | split row "/" | skip 1 | str join "/" }
			let bad = if $class == null { "does not exist" } else if ($class =~ '^system-(cluster|node)-critical$') { "" } else { $"runs under priority class '($class)', not system-cluster-critical or system-node-critical" }
			if $bad != "" {
				$drift = ($drift | append $"($what) ($bad) \(#Host critical; ($critical_note)\)")
				print $"drift: ($what) ($bad) \(#Host critical; ($critical_note)\)"
			}
		}
	}
	$drift
}

def "main render" [host: path] {
	render (open $host) | to json
}

# Whether the job's last run failed, which writing files does not clear (the operator reads journalctl -u).
export def failed-service [drift: list<string>]: nothing -> bool {
	$drift | any {|d| ($d | str ends-with "failed its last run") or ($d | str ends-with "its last run failed") }
}

def "main apply" [host: path, --check, --node: string = "", --root: string = "", --move-k3s] {
	let drift = (apply (open $host) --check=$check --node $node --root $root --move-k3s=$move_k3s)
	if ($drift | is-empty) { print "node-host: as #Host says"; return }
	if $check { exit 1 }
	# A workload outside a system critical class is set by its own manifest, not by this: apply wrote what it could and says it is not clean.
	if ($drift | any {|d| $d | str ends-with $"($critical_note))" }) {
		print --stderr "node-host: a #Host critical workload is not at a system critical priority class: set it in the workload's own manifest"
		exit 1
	}
	# A failed job that still fails (after being run again when files were written) is not set right by writing: exit non-zero,
	# so the run is not read as clean. "set" is said only when something was written.
	if (failed-service $drift) {
		let wrote = ($drift | any {|d| not (($d | str ends-with "failed its last run") or ($d | str ends-with "its last run failed")) })
		print --stderr (if $wrote { "node-host: set, but the job's last run still fails: read journalctl -u on the failed job (pronto-docker-gc or pronto-dapr-heal)" } else { "node-host: nothing to write, but the job's last run failed: read journalctl -u on the failed job (pronto-docker-gc or pronto-dapr-heal)" })
		exit 1
	}
	# A k3s.service the drop-in has not moved is not a failure of this run: everything else is set, and moving k3s is the operator's,
	# since it stops the node's only kubernetes process (--move-k3s).
	let pending = ($drift | where {|d| $d | str starts-with "k3s restart pending:" })
	if ($pending | is-not-empty) {
		print --stderr "node-host: set; k3s restart pending: rerun with --move-k3s"
		exit 0
	}
	print "node-host: set as #Host says"
}

def main [] {
	print "usage: host.nu render <host.json> | apply <host.json> [--check] [--move-k3s] [--node user@host]"
	exit 2
}
