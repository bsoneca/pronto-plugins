#!/usr/bin/env nu
# The host files of a pronto node (README.md, "The node host"), rendered from a node's #Host values, and
# applied to the node or only checked against it:
#
#   nu node/host/host.nu render <host.json>                        # the files as JSON: path, mode, text
#   nu node/host/host.nu apply <host.json> [--check] [--node user@host]
#
# <host.json> is the node's #Host exported (`cue export -e host --out json`). Without --node it works on this
# machine (as the node itself would), with it over ssh and sudo: each read, write and systemctl call is an ssh login of
# its own (BatchMode, with a connect timeout), none retried, because a failed login gets the Mac banned by the node's
# CrowdSec. --check changes nothing and exits 1 on any drift.
# The files belong to root (root's group as the machine names it: root on Linux, wheel on a Mac), here and over --node alike. Without
# --root and without --node, apply must run as root (--check too), and refuses before it reads or changes anything when it does not.
# --root <dir> puts every path under it (for the tests; then the owner is the user who runs it, and the user alone is compared, as a
# group may come from the folder). Needs `cue` on the PATH, which vets the values against #Host before anything is written.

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

# The folders the files above are installed into, and the mode they are kept at (the files' own modes are set in render).
const dir_mode = "755"
const pronto_dirs = [($gc_env | path dirname), ($gc_script | path dirname)]

export const critical_note = "not set by apply"

# Where a retired image cron file is kept (apply never deletes it): the same path under this folder.
const retired_dir = "/var/lib/pronto/retired"

const watch_script = "/usr/local/lib/pronto/disk-watch.sh"
const watch_env = "/etc/pronto/disk-watch.env"
const watch_service = "/etc/systemd/system/pronto-disk-watch.service"
const watch_timer = "/etc/systemd/system/pronto-disk-watch.timer"
const watch_unit = "pronto-disk-watch.timer"
const watch_service_unit = "pronto-disk-watch.service"

# system.slice's own weight (PRONTO-3783, PRONTO-3791). k3s.service runs in system.slice with the rest of the OS, and a unit's
# cgroup cannot be moved while it runs, so k3s stays where it is: the weight goes on system.slice, which competes with
# kubepods.slice at the root of the cgroup tree. systemd reads a slice's CPUWeight from a drop-in at a daemon-reload, live, with
# no unit restarted. The two files PRONTO-3783 wrote before this (a k3s slice of its own and a drop-in that would have moved
# k3s.service into it) are removed wherever a node still holds them.
const sys_dropin = "/etc/systemd/system/system.slice.d/50-pronto-cpu.conf"
const sys_unit = "system.slice"
const retired_slice = "/etc/systemd/system/k3sguard.slice"
const retired_dropin = "/etc/systemd/system/k3s.service.d/50-pronto-slice.conf"

# Whether the weight read for system.slice is the one the host asks for: "" when it is, else what is said of it (the value
# that was read, that it was not set, or that nothing could be read of it). $source names what was read — systemd's CPUWeight
# or the kernel's cpu.weight — so the drift says which of the two is out. Pure: the node's answer is read by apply.
export def system-slice-weight-drift [got: string, want: int, --source: string = "CPUWeight"]: nothing -> string {
	let g = ($got | str trim)
	let w = ($want | into string)
	if $g == $w { return "" }
	if $g == "" { return $"system.slice's ($source) could not be read: nothing was answered, the drop-in has not been read, needs a daemon-reload" }
	if $g == "[not set]" { return $"system.slice's ($source) is not set \(no weight of its own, not ($w)\): the drop-in did not take, needs a daemon-reload" }
	$"system.slice's ($source) is ($g), not ($w): the drop-in did not take, needs a daemon-reload"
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
	for sec in [[key def]; ["diskWatch" "#DiskWatch"] ["critical" "#Critical"] ["systemSlice" "#SystemSlice"]] {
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
	# system.slice's own weight (PRONTO-3783, PRONTO-3791): on 2026-12-11 kine's SQLite was CPU-starved. k3s.service runs in
	# system.slice, outside kubepods, and its cgroup cannot be moved while the unit runs, so the weight goes on system.slice itself:
	# at that weight the whole of it (k3s and the OS services) competes with kubepods.slice at the root when the node is contended.
	# systemd reads the drop-in at a daemon-reload, live, so no unit is restarted. A host that says no systemSlice renders nothing of
	# the kind, and apply removes the drop-in (and the two k3sguard files of PRONTO-3783) wherever a node still holds them.
	let sys_files = if ($host.systemSlice? == null) { [] } else {
		let sys_head = "# pronto-plugins node/host (system.slice): k3s and the OS keep a share of the CPU when the node is contended."
		[
			{path: $sys_dropin, mode: "644", text: (lines ([
				$sys_head "[Slice]" $"CPUWeight=($host.systemSlice.cpuWeight)"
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
	if ($host.daprHeal? == null) { return ($gc_files ++ $watch_files ++ $sys_files) }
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
			"[Service]" "Type=oneshot" $"ExecStart=/bin/bash ($heal_script)" "Nice=19" "TimeoutStartSec=10min"
		] | str join "\n"))}
		{path: $heal_timer, mode: "644", text: (lines ([
			$heal_head "[Unit]" "Description=Run pronto-dapr-heal.service" ""
			"[Timer]" $"OnCalendar=($heal.onCalendar)" "Persistent=true" "" "[Install]" "WantedBy=timers.target"
		] | str join "\n"))}
	] ++ $watch_files ++ $sys_files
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

# The weight the node runs system.slice at, said from both places it can be read: what systemd reports for the slice, and the
# kernel's own cgroup file (what systemd wrote at its last reload). One string per place that is not the weight the host asks
# for, "" per place that is. A failed read is an error; a file that is not there reads as empty, which the drift says as such.
def slice-weight-drift [node: string, root: string, want: int]: nothing -> list<string> {
	let kfile = ($root + "/sys/fs/cgroup/system.slice/cpu.weight")
	let said = (must (sh $node $"systemctl show -p CPUWeight --value ($sys_unit)") $"reading the CPUWeight of ($sys_unit)")
	let kernel = (must (sh $node $"if [ -e '($kfile)' ]; then cat '($kfile)'; fi") $"reading ($kfile)")
	[
		(system-slice-weight-drift $said $want)
		(system-slice-weight-drift $kernel $want --source "cpu.weight of the kernel's cgroup")
	] | where {|x| $x != "" }
}

# Whether a file or folder's `stat` ("<mode> <user>:<group>") is the mode and owner it should have. Under --root (the tests) the
# group may come from the folder, so the user alone is compared.
export def mode-and-owner-match [meta: string, mode: string, owner: string, root: string]: nothing -> bool {
	if $root == "" { $meta == $"($mode) ($owner)" } else { ($meta | split row ":" | first) == $"($mode) ($owner | split row ':' | first)" }
}

# Who the files belong to, as "user:group": root and root's group, as the machine (or the node, through sudo) names it, so the
# expected owner never depends on who runs this. Under --root (the tests) it is the user who runs it. Run on this machine
# without --root, as anyone but root, it is an error: the files belong to root, and an apply that is not root would stop half way.
export def files-owner [node: string, root: string]: nothing -> string {
	# Each id is asked with && so that one that fails fails the whole question: `echo $(id ...)` alone would say ":" and exit 0.
	if $root != "" { return (must (sh $node 'u=$(id -un) && g=$(id -gn) && echo "$u:$g"') "asking who the files belong to" | str trim) }
	let who = (must (sh $node 'u=$(id -u) && n=$(id -un 0) && g=$(id -gn 0) && echo "$u $n:$g"') "asking who the files belong to" | str trim | split row " ")
	if $node == "" and ($who | first) != "0" {
		error make {msg: "node-host: without --root or --node, apply changes root's files and must run as root (sudo); nothing was changed"}
	}
	$who | last
}

# A file's content and its "<mode> <user>:<group>", read in one login (each login that fails counts against the node's ssh limits).
# The script says "present" and the stat line before the content, and nothing at all for a file that is not there: absent reads as
# empty, but a failed ssh, sudo, stat or cat is an error (the script exits non-zero), never "absent".
export def read-file [node: string, path: string]: nothing -> record<text: string, meta: string> {
	let out = (must (sh $node $"if [ -e '($path)' ]; then m=$\(stat -c '%a %U:%G' '($path)' 2>/dev/null || stat -f '%Lp %Su:%Sg' '($path)'\) || exit 1; printf 'present\\n%s\\n' \"$m\"; cat '($path)'; fi") $"reading ($path)")
	if $out == "" { return {text: "", meta: ""} }
	let parts = ($out | split row --number 3 "\n")
	{text: ($parts | get 2? | default ""), meta: ($parts | get 1 | str trim)}
}

# Sets what drifted, or with $check only says; returns the drift said.
export def apply [host: record, --check, --node: string = "", --root: string = ""]: nothing -> list<string> {
	mut drift = []
	mut changed = false
	# A root that resolves to / names the real files but would expect the operator as their owner: refused before anything is read.
	if $root != "" and (if $node == "" { $root | path expand } else { $root | path expand --no-symlink }) == "/" {
		error make {msg: "node-host: --root resolves to /, the real files, which belong to root: leave --root out"}
	}
	# Who the files belong to (asked before anything else): root, or with --root the user who runs it, as the tests do.
	let owner = (files-owner $node $root)
	# The values are checked before anything is changed.
	let files = (render $host)
	# The folders the files are installed into, put right before any file is written into them: root's (the owner of the files), at
	# dir_mode. A folder that is not there yet is made here at dir_mode, whatever the umask, and says nothing of its own. A link or a
	# plain file at the path is refused first (--check says so too), before any folder is changed. The owner is set first and the
	# mode after it, written 00755 so that a setgid or setuid bit on the folder is cleared (GNU chmod keeps it for a plain 755).
	mut kinds = []
	for d in $pronto_dirs {
		let path = $root + $d
		let kind = (must (sh $node $"if [ -L '($path)' ]; then echo link; elif [ -d '($path)' ]; then echo folder; elif [ -e '($path)' ]; then echo other; fi") $"looking at ($path)" | str trim)
		if $kind == "link" { error make {msg: $"node-host: ($path) is a symbolic link, not a folder"} }
		if $kind == "other" { error make {msg: $"node-host: ($path) is not a folder"} }
		$kinds = ($kinds | append $kind)
	}
	mut folder_fixed = false
	for i in 0..<($pronto_dirs | length) {
		let path = $root + ($pronto_dirs | get $i)
		if ($kinds | get $i) == "" {
			if not $check { must (sh $node $"mkdir -p '($path)' && chown '($owner)' '($path)' && chmod 00($dir_mode) '($path)'") $"making ($path)" | ignore }
			continue
		}
		let meta = (must (sh $node $"stat -c '%a %U:%G' '($path)' 2>/dev/null || stat -f '%Lp %Su:%Sg' '($path)'") $"reading the mode of ($path)" | str trim)
		if (mode-and-owner-match $meta $dir_mode $owner $root) { continue }
		$drift = ($drift | append $"($path) has mode and owner ($meta), not ($dir_mode) ($owner)")
		print $"drift: ($path) has mode and owner ($meta), not ($dir_mode) ($owner)"
		if not $check {
			must (sh $node $"chown '($owner)' '($path)' && chmod 00($dir_mode) '($path)'") $"setting the mode and owner of ($path)" | ignore
			print $"set ($path) to ($dir_mode) ($owner)"
			$folder_fixed = true
		}
	}
	for f in $files {
		let path = $root + $f.path
		# Absent reads as empty; a failed ssh or sudo is an error, never "absent". The mode and owner are the file's too: a
		# 0666 settings file, or one a user owns, is drift (the script sources it as root).
		let read = (read-file $node $path)
		let now = $read.text
		let meta = $read.meta
		if $now == $f.text and (mode-and-owner-match $meta $f.mode $owner $root) { continue }
		let what = if $now == $f.text { $"has mode and owner ($meta), not ($f.mode) ($owner)" } else { "differs" }
		$drift = ($drift | append $"($path) ($what)")
		print $"drift: ($path) ($what)"
		if not $check {
			# Whole in a temp file of its own beside the destination (mktemp: two applies never share one, so neither renames the
			# other's half-written file), then renamed over it: a full disk leaves the old file, and a failed step removes the temp file.
			let dir = ($path | path dirname)
			let tmpl = $"($dir)/.(($path | path basename)).XXXXXX"
			must (sh $node $"tmp=; mkdir -p '($dir)' && tmp=$\(mktemp '($tmpl)'\) && { cat > \"$tmp\" && chmod ($f.mode) \"$tmp\" && mv -f \"$tmp\" '($path)'; } || { [ -z \"$tmp\" ] || rm -f \"$tmp\"; exit 1; }" $f.text) $"writing ($path)" | ignore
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
	# The two files PRONTO-3783 wrote for a k3s slice of its own, and the drop-in that would have moved k3s.service into it: a unit's
	# cgroup cannot be moved while it runs, so k3s never left system.slice and neither file holds anything the node runs at. Both are
	# removed wherever a node still has them, whatever the host says now. Neither is a unit of its own, so there is nothing to disable
	# or stop: the files are only removed, and systemd is reloaded below.
	for f in [$retired_slice $retired_dropin] {
		let path = $root + $f
		if ((must (sh $node $"if [ -e '($path)' ]; then echo yes; fi") $"looking for ($path)" | str trim) == "yes") {
			$drift = ($drift | append $"($path) is a slice file the host no longer writes")
			print $"drift: ($path) is a slice file the host no longer writes"
			if not $check {
				must (sh $node $"rm -f '($path)'") $"removing ($path)" | ignore
				print $"removed ($path)"
				$changed = true
			}
		}
	}
	# A host that says no systemSlice holds no drop-in: system.slice would go on running at a weight nobody asks for. It is drift;
	# apply removes it and (below) reloads systemd. It is a drop-in, not a unit of its own, so the files are only removed.
	if ($host.systemSlice? == null) {
		let path = $root + $sys_dropin
		if ((must (sh $node $"if [ -e '($path)' ]; then echo yes; fi") $"looking for ($path)" | str trim) == "yes") {
			$drift = ($drift | append $"($path) is installed but the host has no systemSlice")
			print $"drift: ($path) is installed but the host has no systemSlice"
			if not $check {
				must (sh $node $"rm -f '($path)'") $"removing ($path)" | ignore
				print $"removed ($path)"
				$changed = true
			}
		}
	}
	# systemd runs the units it last loaded: files that match on disk are not the units running. A run that stopped between
	# writing a unit and reloading leaves every file matching, so a pending reload is asked of systemd itself, for the
	# service and the timer, and for system.slice always (a run that wrote its drop-in and died before the reload, or one that
	# dropped systemSlice and removed it, must get the reload it never got), and is drift (--check) or is done (apply)
	# whatever this run wrote.
	mut reload_pending = false
	let reload_units = ((timers $host) | each {|t| [($t | str replace ".timer" ".service") $t] } | flatten) ++ [$sys_unit]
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
	# systemd reads a slice's CPUWeight from its drop-in at a daemon-reload, live: what systemd reports now and what the kernel's
	# cgroup file holds now are the weight the node runs at, and the two can part (a reload that failed half way). Either one not
	# being the weight the host asks for is drift (--check exits 1 on it too). Under apply the reload is run once more before the
	# drift is said, since the first may not have taken; nothing here restarts anything to fix it. A host that says no systemSlice
	# has no weight of its own to compare, and neither value is read.
	if ($host.systemSlice? != null) {
		mut wrong = (slice-weight-drift $node $root $host.systemSlice.cpuWeight)
		if (not $check) and ($wrong | is-not-empty) {
			must (sh $node "systemctl daemon-reload") "systemctl daemon-reload" | ignore
			print "systemctl daemon-reload"
			$wrong = (slice-weight-drift $node $root $host.systemSlice.cpuWeight)
		}
		for d in $wrong {
			$drift = ($drift | append $d)
			print $"drift: ($d)"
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
			if $changed or $folder_fixed {
				# The files or folders it failed on are set right: run it again (a oneshot, under a timeout) and ask again, so a repair is not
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

def "main apply" [host: path, --check, --node: string = "", --root: string = ""] {
	let drift = (apply (open $host) --check=$check --node $node --root $root)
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
	print "node-host: set as #Host says"
}

def main [] {
	print "usage: host.nu render <host.json> | apply <host.json> [--check] [--node user@host]"
	exit 2
}
