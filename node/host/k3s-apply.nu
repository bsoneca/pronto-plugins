# What kubelet.nu and registries.nu share (README.md, "The node host"): both write one file k3s reads once, at its start, restart k3s
# for a change, and must never leave the only node with a file its k3s did not take. The parts that are the same are here, once:
#
# - one lock for every apply that restarts k3s (a directory beside k3s's files holding the node's boot id and the apply's own token,
#   touched at every poll and restart, taken over after a reboot or when untouched for twice the longest gap; the taking, the touching
#   and the releasing each hold a node-side flock for their own few commands, so two takeovers of one stale lock never both win, and the
#   token is checked on every touch and release, so an apply that lost its lock stops and never releases the winner's), so a kubelet apply and a registries apply never
#   restart k3s over each other, and one more check: an apply refuses to start while the other script's pending marker exists (its
#   file was installed and never checked, and a restart now would load it), naming the script to run first;
# - the heartbeat, the restart (under `timeout 180`), the install (backup and pending marker made first, each by a temporary file,
#   synced, then renamed; the new file renamed over the live one; a failed sync after the rename keeps both) and the settle (the
#   marker goes first, then the backup);
# - the rollback (the marker first says `rollback-had` or `rollback-none`, so a run stopped halfway finishes it; the previous file is
#   put back by a copy beside it and a rename, k3s restarts and must answer; the backup stays until it does).
#
# What differs is passed in: the label the messages carry, the file, what makes the new file (kubelet.nu sends its text, registries.nu
# has staged one), whether the files are private, and the closure that says whether k3s took the file. Every ssh has a connect timeout
# and none is retried: ssh's own failure (255) stops the run, which makes no further login.

use host.nu [sh must]

# The one k3s lock. Under --root like every path.
export const lock_file = "/etc/rancher/k3s/pronto-host.lock"

# The lock older copies of kubelet.nu take (beside max-pods.yaml, before this module existed). They do not see the one above, so both
# scripts take this one as well, always first, and release both: an old copy and a new one then exclude each other. It can go once no
# copy of kubelet.nu older than this module is in use anywhere (pronto's tools/machine/node-host pins one).
export const old_kubelet_lock = "/etc/rancher/k3s/config.yaml.d/max-pods.yaml.lock"

# host.nu's must, with ssh's own failure (255) kept as its own error for every remote operation.
export def rmust [label: string, r: record, what: string]: nothing -> string {
	if $r.exit_code == 255 { error make {msg: $"($label): ssh failed, stopping \(($what)\): ($r.stderr | str trim)"} }
	must $r $what
}

# The flock every command that takes, touches or releases the locks runs under, held on a descriptor for the few commands that
# follow and dropped when the script ends (a flock of the whole apply would have to outlive the ssh logins, each one its own script).
# Exit 6: no flock on the node, or the flock could not be taken.
def serialized [lock: string]: nothing -> string {
	$"command -v flock >/dev/null 2>&1 || { echo 'flock is not installed on the node' >&2; exit 6; }; exec 9>>'($lock).takeover' && flock -w 30 9 || { echo 'could not take ($lock).takeover' >&2; exit 6; }; "
}

# The lock's mtime is its heartbeat: touched on every poll and before each restart, so a live apply is never taken over. The old
# kubelet lock is touched with it (one touch), because an old copy reads its age. Only while the lock still carries this apply's
# token (exit 9 otherwise: another apply took it over, and this one stops).
export def beat [label: string, node: string, lock: any] {
	if $lock == "" { return }
	let old = ($lock.path | str replace $lock_file $old_kubelet_lock)
	let script = ((serialized $lock.path) + $"[ \"$\(cut -d' ' -f3 '($lock.path)/owner' 2>/dev/null\)\" = '($lock.token)' ] || { echo 'the lock now belongs to another apply' >&2; exit 9; }; touch '($lock.path)' '($old)'")
	let r = (sh $node $script)
	# 255 is ssh's own failure: it stops the run (a failed login is never retried, a ban cuts the operator off), the lock is left to expire.
	if $r.exit_code == 255 { error make {msg: $"($label): ssh failed, stopping: ($r.stderr | str trim)"} }
	if $r.exit_code == 9 { error make {msg: $"($label): another apply took the lock ($lock.path) over while this one ran \(it was untouched too long\): stopping, the lock is that apply's"} }
	# Any other failure of the touch is a lock that is not being kept alive (a read-only filesystem, a lock taken away): stop.
	if $r.exit_code != 0 { error make {msg: $"($label): the lock heartbeat failed \(touch exited ($r.exit_code)\), stopping: ($r.stderr | str trim)"} }
}

# The acquire script: both locks, the old one first (a fixed order, so two applies never wait on each other crosswise), each taken
# over after a reboot or when untouched for @MIN@ minutes; then the other script's pending marker is looked for, and only when this script's own marker does not exist (exit 5, locks released): with both, each script can finish or roll back its own file.
# It runs under the flock (@FLOCK@), so the judging of a lock as stale and its replacement are one step: a second takeover of the same
# stale lock waits, then finds the winner's fresh one and refuses. Each lock's owner file holds the boot id, the time and this apply's token.
const acquire = r#'mkdir -p '@DIR@' '@OLDDIR@' || exit 3
@FLOCK@tok='@TOKEN@'
grab() { l="$1"; if ! mkdir "$l" 2>/dev/null; then b=$(cut -d' ' -f1 "$l/owner" 2>/dev/null); cur=$(cat /proc/sys/kernel/random/boot_id 2>/dev/null); if { [ -n "$b" ] && [ "$b" != "$cur" ]; } || [ -n "$(find "$l" -maxdepth 0 -mmin +@MIN@ 2>/dev/null)" ]; then mv "$l" "$l.old.$$" 2>/dev/null && mkdir "$l" || return 1; rm -rf "$l.old.$$"; else return 1; fi; fi; echo "$(cat /proc/sys/kernel/random/boot_id 2>/dev/null) $(date -u +%FT%TZ) $tok" >"$l/owner"; }
grab '@OLD@' || exit 1
grab '@LOCK@' || { rm -rf '@OLD@'; exit 1; }
if [ -e '@OTHER@' ] && [ ! -e '@OWN@' ]; then rm -rf '@LOCK@' '@OLD@'; exit 5; fi'#

# The release script: each lock is removed only while it carries this apply's token, under the flock (exit 9 when one does not: another
# apply took it over, and what it holds is left alone; exit 2 when a lock that is ours cannot be removed).
const release = r#'@FLOCK@rc=0; for l in '@OLD@' '@LOCK@'; do if [ "$(cut -d' ' -f3 "$l/owner" 2>/dev/null)" = '@TOKEN@' ]; then rm -rf "$l" || rc=2; else echo "$l now belongs to another apply (or is gone): left alone" >&2; [ $rc != 0 ] || rc=9; fi; done; exit $rc'#

# Runs `body` (given the lock it holds, {path, token}: what beat, restarter and the settle closures take) holding the node's k3s locks,
# and releases them: returns the body's record, or {code: 1} when
# another apply holds a lock, or when the other script's apply is unfinished and this script's own is not (`other_pending` and `own_pending` are the markers, `other_script` what to run
# first). `dir` is created first (the folder the file lives in). An apply that finds its lock taken over (its heartbeat or its release) stops with an error and leaves that lock alone.
export def with-lock [label: string, node: string, root: string, dir: string, pause: duration, own_pending: string, other_pending: string, other_script: string, body: closure]: nothing -> record {
	let path = $"($root)($lock_file)"
	let old = $"($root)($old_kubelet_lock)"
	let token = (random uuid)
	# Taken over when the node rebooted since (its boot id is in the lock), or when untouched for twice the longest gap between
	# touches: a restart (180 s) and a read (about 25 s) and a pause. Never under 10 minutes.
	let gap = (180 + 25 + ($pause / 1sec))
	let takeover = ([10 (($gap * 2 / 60) | math ceil)] | math max)
	let fill = {|t| $t | str replace --all '@FLOCK@' (serialized $path) | str replace --all '@TOKEN@' $token | str replace --all '@OLD@' $old | str replace --all '@LOCK@' $path }
	let script = (do $fill $acquire | str replace --all '@DIR@' $dir | str replace --all '@OLDDIR@' ($old | path dirname) | str replace --all '@MIN@' ($takeover | into string) | str replace --all '@OTHER@' $other_pending | str replace --all '@OWN@' $own_pending)
	let release_script = (do $fill $release)
	let got = (sh $node $script)
	if $got.exit_code == 255 { error make {msg: $"($label): ssh failed, nothing changed: ($got.stderr | str trim)"} }
	if $got.exit_code == 3 { error make {msg: $"($label): cannot create ($dir) on the node, nothing changed: ($got.stderr | str trim)"} }
	if $got.exit_code == 6 { error make {msg: $"($label): the lock cannot be taken safely, nothing changed: ($got.stderr | str trim)"} }
	if $got.exit_code == 5 {
		print --stderr $"($label): ($other_script)'s earlier apply is unfinished \(($other_pending) exists: its file was installed and never checked, and a restart now would load it\): run ($other_script) first; nothing changed"
		return {code: 1}
	}
	if $got.exit_code != 0 {
		print --stderr $"($label): another apply holds ($path) or ($old) \(taken over after a reboot, or ($takeover) minutes untouched\): nothing changed"
		return {code: 1}
	}
	let r = (try { do $body {path: $path, token: $token} } catch {|e|
		# Both are said: what stopped the run, and, when the locks could not be released either, that, with their paths.
		# After a failed login no second one is made to release the locks (a failed login is never retried): they expire.
		if ($e.msg | str starts-with $"($label): ssh failed") { error make {msg: $"($e.msg); the lock ($path) is left to expire"} }
		let rel = (sh $node $release_script)
		let also = if $rel.exit_code != 0 { $"; releasing the lock ($path) also failed \(exit ($rel.exit_code)\): ($rel.stderr | str trim)" } else { "" }
		error make {msg: $"($e.msg)($also)"}
	})
	let rel = (sh $node $release_script)
	if $rel.exit_code == 9 { error make {msg: $"($label): another apply took the lock ($path) over while this one ran, so it was not released \(it is that apply's\): ($rel.stderr | str trim)"} }
	rmust $label $rel $"releasing the lock ($path)" | ignore
	$r
}

# The settled state: the marker goes first, synced, then the backup and the scratch files, so a run that dies in between leaves
# a backup with no marker (the next unmarked install removes it), never a marker (above all a rollback's) whose backup is gone.
export def settle-script [live: string]: nothing -> string {
	$"rm -f '($live).pending' && sync && rm -f '($live).prev' '($live).new' '($live).prev.tmp' '($live).pending.tmp' && sync"
}

# Restarts k3s under a timeout, after a heartbeat. Answers whether the command succeeded. Said on stdout; a failure on stderr.
export def restarter [label: string, node: string, lock: any]: nothing -> closure {
	{||
		beat $label $node $lock
		let r = (sh $node "timeout 180 systemctl restart k3s")
		if $r.exit_code == 255 { error make {msg: $"($label): ssh failed while restarting k3s, stopping: ($r.stderr | str trim)"} }
		if $r.exit_code != 0 { print --stderr $"($label): the restart failed \(($r.exit_code)\): ($r.stderr | str trim)" } else { print "k3s restarted" }
		$r.exit_code == 0
	}
}

# The install script: the backup and the marker first, each made by a temporary file, synced, then renamed (so either is absent
# or whole), the backup before the marker, and only when no earlier run left them (its backup is the good one); `make` then
# produces `<live>.new` (a shell command list that fails when it cannot) and it is renamed over the live file. A run that fails before the rename
# removes what it made, the new file included. Once the rename has happened the new file is live: a failed sync then (exit 4) keeps the
# marker and the backup, and the run stops, for the next one to verify or roll back. `private` makes every file 0600.
export def install-script [live: string, make: string, --private]: nothing -> string {
	let tmp = $"($live).new"
	let prev = $"($live).prev"
	let pending = $"($live).pending"
	let pre = if $private { "umask 077; " } else { "" }
	# Private: a plain cp under umask 077 makes the backup 0600 and the invoking user's from its first byte (`cp -p` would give it the old file's mode and owner).
	let cp = if $private { "cp" } else { "cp -p" }
	$"($pre)made=0; undo\(\) { rm -f '($tmp)' '($prev).tmp' '($pending).tmp'; [ \"$made\" != 1 ] || rm -f '($pending)' '($prev)'; }; mkdir -p '($live | path dirname)' || exit 1; rm -f '($prev).tmp' '($pending).tmp'; if ! test -e '($pending)'; then rm -f '($prev)' && made=1 || { undo; exit 1; }; if test -e '($live)'; then ($cp) '($live)' '($prev).tmp' && sync && mv -f '($prev).tmp' '($prev)' && k=had || { undo; exit 1; }; else k=none; fi; echo $k >'($pending).tmp' && sync && mv -f '($pending).tmp' '($pending)' && sync || { undo; exit 1; }; fi; \(($make)\) || { undo; exit 1; }; mv -f '($tmp)' '($live)' || { undo; exit 1; }; sync || { echo 'the new file is installed but sync failed' >&2; exit 4; }"
}

# What identifies the k3s process: its invocation and when its main process started. Empty when systemd does not say.
export def invocation [label: string, node: string]: nothing -> string {
	let r = (sh $node "systemctl show k3s -p InvocationID -p ExecMainStartTimestampMonotonic")
	if $r.exit_code == 255 { error make {msg: $"($label): ssh failed, stopping: ($r.stderr | str trim)"} }
	if $r.exit_code != 0 { "" } else { $r.stdout | str trim }
}

# Whether k3s is now another process than `before` (read before the restart): it started after the file was in place, so it
# read it, whatever the restart command said (a restart over `timeout 180` that was cut short still began). Never true when either
# read said nothing.
export def new-process [label: string, node: string, before: string]: nothing -> bool {
	let after = (invocation $label $node)
	$before != "" and $after != "" and $before != $after
}

# The rollback closure: the previous file is put back, k3s restarts and `answers` says whether it is up; true leaves the previous
# file in place, settled, and false keeps the marker and the backup. `subject` names what must answer in the messages. `poll_anyway`: the answer
# is waited for whatever the restart command returned (a slow start is not a failed one).
export def roll-backer [label: string, subject: string, node: string, live: string, other_pending: string, other_script: string, restart: closure, answers: closure, --poll-anyway]: nothing -> closure {
	{||
		let tmp = $"($live).new"
		let prev = $"($live).prev"
		let pending = $"($live).pending"
		let back = (sh $node $"case \"$\(cat '($pending)' 2>/dev/null\)\" in had|rollback-had) k=rollback-had ;; none|rollback-none) k=rollback-none ;; *) echo 'the pending marker holds none of had, none, rollback-had, rollback-none' >&2; exit 1 ;; esac; echo $k >'($pending).tmp' && sync && mv -f '($pending).tmp' '($pending)' && sync && case $k in rollback-had) cp -p '($prev)' '($tmp)' && sync && mv -f '($tmp)' '($live)' && sync ;; rollback-none) rm -f '($live)' && sync ;; esac && echo $k")
		if $back.exit_code == 255 { error make {msg: $"($label): ssh failed during the rollback, stopping: ($back.stderr | str trim)"} }
		if $back.exit_code != 0 {
			print --stderr $"($label): the rollback did not finish: ($back.stderr | str trim); ($pending) is kept"
			return {code: 1}
		}
		# The rollback command's only output is the phase it ran: rollback-had (the previous file put back) or rollback-none (the new file
		# removed, there was no previous file and so no ($prev)).
		let none = ($back.stdout | lines | any {|l| ($l | str trim) == "rollback-none"})
		let before = if $poll_anyway { invocation $label $node } else { "" }
		let restarted = (do $restart)
		let up = if $restarted or $poll_anyway { do $answers } else { false }
		# With --poll-anyway a failed restart command settles only when k3s is a new process, as after an install.
		if $up and ($restarted or (new-process $label $node $before)) {
			rmust $label (sh $node (settle-script $live)) (if $none { $"removing ($pending) after the rollback" } else { $"removing ($pending) and ($prev) after the rollback" }) | ignore
			print --stderr (if $none { $"($label): the new file was removed \(there was no previous file\) and k3s was restarted" } else { $"($label): put the previous file back and restarted k3s" })
			return {code: 1}
		}
		if $up {
			print --stderr (if $none { $"($label): the restart command failed, though k3s answers; whether k3s still uses the new file is not known: ($pending) is kept: apply again" } else { $"($label): the restart command failed, though k3s answers; whether it loaded the previous file is not known: ($pending) and ($prev) are kept: apply again" })
			return {code: 1}
		}
		let left = if $none { $"the new file is removed \(there was no previous file\) but k3s did not restart or the ($subject) does not answer; ($pending) is kept" } else { $"the previous file is back but k3s did not restart or the ($subject) does not answer; ($pending) and ($prev) are kept" }
		print --stderr $"($label): ($left): apply again once k3s is up; if ($other_pending) exists too, run ($other_script) first"
		{code: 1}
	}
}

# What a dropped ssh once the new file may be installed leaves: the new file live (or put back), k3s not checked, nobody to roll back.
# Printed on stderr before the error: what was left, that nothing is lost, and to run the same command again, which reads the marker and
# finishes the apply or puts the old file back. No command is printed for the node. `other_pending` and `other_script`: the other script's
# marker, which a rerun refuses beside, and what to run first.
export def print-recovery [label: string, live: string, lock: string, other_pending: string, other_script: string] {
	let prev = $"($live).prev"
	let pending = $"($live).pending"
	let old = ($lock | str replace $lock_file $old_kubelet_lock)
	print --stderr $"($label): the connection dropped after the new file may have been installed, so k3s was not checked. Nothing is lost: the old file is kept as ($prev) when there was one."
	print --stderr $"($label): ($pending) names what was left: had or none after the install, rollback-had or rollback-none after a rollback that began. Without it, either the install had not begun, and a staged ($live).new may remain, or the run had already finished."
	print --stderr $"($label): the exception: with no marker and k3s down, this script did not install a file: find why k3s is down, start it, then run the same command again."
	print --stderr $"($label): run the same command again once the locks ($lock) and ($old) have been untouched for 10 minutes: it finishes the apply or puts the old file back."
	print --stderr $"($label): if ($other_pending) exists too, run ($other_script) first."
}
