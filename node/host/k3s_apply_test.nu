#!/usr/bin/env nu
# Run with: nu node/host/k3s_apply_test.nu
#
# k3s-apply.nu's lock (PRONTO-2110), against a fake node: ssh runs the remote command here, with sudo stood in, a flock that locks a
# real descriptor (macOS has none; the node's is util-linux's), and, for the race, an mv that makes two takeovers meet. The node's
# files are a temp root. Nothing here touches a node.

use std/assert
use k3s-apply.nu [with-lock beat]

# What a lock that nobody keeps alive says: another boot's id, so the next apply takes it over.
const stale_owner = "stale-boot-id 2026-01-01T00:00:00Z\n"

def main [] {
	print "Running node k3s-apply tests...\n"
	test_two_takeovers_of_one_stale_lock_race_and_exactly_one_proceeds
	test_a_holder_that_lost_its_lock_stops_and_never_releases_the_winners
	test_a_lock_is_taken_over_and_released_by_the_apply_that_holds_it
	print "\nAll node k3s-apply tests passed."
}

# A fake node: a root with the k3s folders, and ssh, sudo, flock and mv on its PATH. `BARRIER` (an environment variable of the run, the
# test's own folder) makes every mv wait for the other takeover: both applies have judged a lock stale before either replaces it, and the
# second to replace it does so after the first has made its own. It waits at most a second for that other (when the flock keeps the other
# out, nobody comes), so a run that serializes takeovers is never held longer than that, per lock.
def fake-node []: nothing -> record {
	let dir = (mktemp --directory --tmpdir node-k3s-apply-XXXXXX)
	let root = ($dir | path join root)
	mkdir ($root | path join etc rancher k3s config.yaml.d)
	mkdir ($dir | path join bin)
	mkdir ($dir | path join nodebin)
	let shim = {|where, name, body| $"#!/usr/bin/env bash\n($body)\n" | save --raw ($dir | path join $where $name); chmod 755 ($dir | path join $where $name) }
	do $shim bin ssh 'd=$(dirname "$0")/..; while [ "$1" = -o ]; do shift 2; done; shift; export PATH="$d/nodebin:$PATH"; exec bash -c "$1"'
	do $shim nodebin sudo 'exec "$@"'
	do $shim nodebin flock 'exec perl -e "use Fcntl qw(:flock); open(my \$f, qq(>&=), \$ARGV[2]) or exit 1; \$SIG{ALRM}=sub{exit 1}; alarm \$ARGV[1]; flock(\$f, LOCK_EX) or exit 1" -- "$@"'
	do $shim nodebin mv 'b=$BARRIER; if [ -n "$b" ]; then k=$(basename "$1"); touch "$b/arrived.$k.$$"; i=0; while [ "$(ls "$b" | grep -c "^arrived.$k\.")" -lt 2 ] && [ $i -lt 10 ]; do sleep 0.1; i=$((i+1)); done; if ! mkdir "$b/first.$k" 2>/dev/null; then i=0; while ! { grep -q . "$1/owner" 2>/dev/null && ! grep -q "^stale-boot-id" "$1/owner"; } && [ $i -lt 50 ]; do sleep 0.1; i=$((i+1)); done; fi; fi; exec /bin/mv "$@"'
	{dir: $dir, root: $root, lock: ($root | path join etc rancher k3s pronto-host.lock), old: ($root | path join etc rancher k3s config.yaml.d max-pods.yaml.lock)}
}

# Runs `body` on the fake node.
def on-node [n: record, body: closure]: nothing -> any {
	with-env {PATH: ($env.PATH | prepend ($n.dir | path join bin)), BARRIER: ($n.dir)} { do $body }
}

# with-lock as kubelet.nu calls it, on the fake node.
def take [n: record, label: string, body: closure]: nothing -> record {
	let folder = ($n.root | path join etc rancher k3s config.yaml.d)
	with-lock $label fake $n.root $folder 0sec ($folder | path join max-pods.yaml.pending) ($n.root | path join etc rancher k3s registries.yaml.pending) "registries.nu" $body
}

# The lock an earlier run left, and nobody keeps alive: both locks, another boot's id in each.
def leave-stale [n: record] {
	for l in [$n.lock $n.old] {
		mkdir $l
		$stale_owner | save --raw ($l | path join owner)
	}
}

# Waits until `file` exists, at most `for` (the winner holds its lock until the loser has been refused).
def wait-for [file: string, limit: int] {
	for _ in 1..$limit {
		if ($file | path exists) { return }
		sleep 100ms
	}
}

def test_two_takeovers_of_one_stale_lock_race_and_exactly_one_proceeds [] {
	print "test two applies that both find one lock stale: one takes it over, the other is refused, and they never run together..."
	let n = (fake-node)
	leave-stale $n
	let results = (on-node $n {||
		[1 2] | par-each --threads 2 {|i|
			let r = (take $n $"apply-($i)" {|lock|
				# Held until the other apply has been told no (or, with no lock to tell it, for five seconds).
				wait-for ($n.dir | path join refused) 50
				{code: 0, who: $i}
			})
			if $r.code != 0 { "" | save --raw ($n.dir | path join refused) }
			$r
		}
	})
	let ran = ($results | where code == 0 | length)
	let refused = ($results | where code == 1 | length)
	let left = [($n.lock | path exists) ($n.old | path exists)]
	rm -rf $n.dir
	assert equal [$ran $refused] [1 1] "exactly one of the two takeovers ran its body"
	assert equal $left [false false] "the winner released both locks"
}

def test_a_holder_that_lost_its_lock_stops_and_never_releases_the_winners [] {
	print "test an apply whose lock another took over stops at its next heartbeat, and its release leaves the winner's lock alone..."
	let n = (fake-node)
	let taken_by_winner = "winner-boot-id 2026-01-02T00:00:00Z winner-token\n"
	# The heartbeat: the winner owns the lock, so the loser's touch is refused, and it does not touch the winner's lock.
	let released = (on-node $n {||
		try {
			take $n "loser" {|lock|
				$taken_by_winner | save --raw --force ($n.lock | path join owner)
				let said = (try { beat "loser" fake $lock; "" } catch {|e| $e.msg })
				$said | save --raw ($n.dir | path join said)
				{code: 0}
			} | ignore
			""
		} catch {|e| $e.msg }
	})
	let beat_said = (open --raw ($n.dir | path join said))
	let kept = ($n.lock | path exists)
	let owner = (if $kept { open --raw ($n.lock | path join owner) } else { "" })
	assert str contains $beat_said "took the lock"
	assert str contains $released "took the lock"
	assert equal $kept true "the winner's lock is still there after the loser's release"
	assert equal $owner $taken_by_winner "and it is the winner's, untouched"
	# An error that stopped the loser takes the same release path: still the winner's.
	rm -rf $n.lock
	let failed = (on-node $n {||
		try {
			take $n "loser" {|lock|
				$taken_by_winner | save --raw --force ($n.lock | path join owner)
				error make {msg: "the loser's own error"}
			} | ignore
			""
		} catch {|e| $e.msg }
	})
	let owner2 = (if ($n.lock | path exists) { open --raw ($n.lock | path join owner) } else { "" })
	rm -rf $n.dir
	assert str contains $failed "the loser's own error"
	assert equal $owner2 $taken_by_winner "an apply stopped by its own error leaves the winner's lock too"
}

def test_a_lock_is_taken_over_and_released_by_the_apply_that_holds_it [] {
	print "test the apply that holds the lock keeps it through its heartbeats and removes both locks when it is done..."
	let n = (fake-node)
	let r = (on-node $n {||
		take $n "holder" {|lock|
			beat "holder" fake $lock
			beat "holder" fake $lock
			{code: 0, held: [($n.lock | path exists) ($n.old | path exists)]}
		}
	})
	let after = [($n.lock | path exists) ($n.old | path exists)]
	rm -rf $n.dir
	assert equal $r.held [true true]
	assert equal $after [false false]
}
