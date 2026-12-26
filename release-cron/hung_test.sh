#!/usr/bin/env bash
# Checks the rehearsal's ceiling (PRONTO-990): bash release-cron/hung_test.sh (deno, git; no network). An app may set `rehearsal.ceiling` (minutes of running time after the rehearsal holds its slot; none
# unless set). Past it the driver ends the rehearsal's process tree and the run fails as `hung`: nothing released, never bisected, its last lines kept in runs.jsonl, and the run ends in time even when a
# child ignores TERM and outlives its parent. A wait for the slot, a sleep and no ceiling are not hung. Run as an app's copy is, in a scratch repository, with a fresh mktemp HOME, STACK_POOL and
# RELEASE_ACTIVE, stub rehearsals, a stub `mise` and RELEASE_CRON_NO_BISECT=1: it never reads or writes the real state directory (~/.cache/pronto/release-cron), and nothing is released.
# Each fake rehearsal outlasts its case (60 s or more) and a case that must end hung also checks its elapsed time, so a driver that never stops the rehearsal fails it.
# The graces a stopped child gets before KILL (60 s, and 5 minutes for a rehearsal) are 6 s and 2 s here, set by the config the stub `mise` prints (releaseCron.stop; its margin of 2 is below the schema's least, which the config does not go through), as latchDir is rewritten in the app's copy (the signal's is the longer, so a driver that stops waiting for the children early shows).
set -euo pipefail
unset TZ RELEASE_CRON_PUBLISH RELEASE_CRON_REF RELEASE_CRON_AGAIN PRONTO_REHEARSE_AS GH_TOKEN GITHUB_TOKEN
here=$(cd "$(dirname "$0")" && pwd -P)
T=$(cd "$(mktemp -d)" && pwd -P); trap 'rm -rf "$T"' EXIT
cd "$T"; git init -q -b main repo; cd repo; mkdir -p apps/demo/release-cron apps/demo/tests/scenarios
cp "$here/causes.js" "$here/cron.js" apps/demo/release-cron/
sed -e "s|^const latchDir = .*;|const latchDir = \"$T/latch/pause\";|" "$here/release-cron.ts" > apps/demo/release-cron/release-cron.ts
printf 'export const hotSql=()=>[];export const touched=()=>[];\n' > apps/demo/tests/scenarios/select.ts
printf 'export const readVerdict=()=>null;\n' > apps/demo/tests/scenarios/verdict.ts
printf '[env]\nX = "1"\n' > apps/demo/.mise.toml; echo one > apps/demo/tracked.txt
git add -A; git -c user.email=t@t -c user.name=t commit -qm x
head=$(git rev-parse HEAD)
git clone -q --bare . "$T/origin.git"; git remote add origin "$T/origin.git"
mkdir -p "$T/bin" "$T/pool"
cat > "$T/bin/release.sh" <<'EOS'
#!/bin/sh
echo release >> "$CALLS"; echo "$HEAD_SHA" > "$SERVED"; exit 0
EOS
cat > "$T/bin/serving.sh" <<'EOS'
#!/bin/sh
cat "$SERVED" 2>/dev/null || echo 0000000000000000000000000000000000000000
EOS
cat > "$T/bin/mise" <<'EOS'
#!/bin/sh
case "$*" in *"cue export"*) cat "$CONFIG" ;; *) exit 1 ;; esac
EOS
# `ps` and `kill` as the driver sees them (a stub in front of the real ones, which they call): both do nothing unless a case asks. PSFAIL: a file whose number is how many more reads of `ps` fail
# (nothing on stdout, exit 1). REUSE: a file with a pid: once no process has that pid, `ps` shows another process in its place (a pid taken again), and a signal to it is written to STALE,
# whatever it is sent to, since it was never the run's. Every signal is also appended to KILLLOG. ZONEFILE: a file with a time zone: once it is not empty, a `ps` that was given no TZ prints its
# start times in that zone (the machine's zone changed); one that was given TZ keeps it. PSHANG: a file that is not empty: `ps` never answers (it sleeps). PSDOWN: a file with a time (epoch seconds):
# until then `ps` fails. PSLATE: a file that is not empty: `ps` answers, but 7 s late (past the sampler's 5 s, within the stop's retry).
realps=$(type -P ps); realkill=$(type -P kill || echo /bin/kill)
cat > "$T/bin/ps" <<EOS
#!/bin/sh
if [ -n "\${PSFAIL:-}" ] && [ -s "\$PSFAIL" ]; then c=\$(cat "\$PSFAIL"); if [ "\$c" -gt 0 ]; then echo \$((c - 1)) > "\$PSFAIL"; echo "ps: failed (stub)" >&2; exit 1; fi; fi
if [ -n "\${PSHANG:-}" ] && [ -s "\$PSHANG" ]; then exec sleep 120; fi
if [ -n "\${PSLATE:-}" ] && [ -s "\$PSLATE" ]; then sleep 7 >/dev/null 2>&1; fi
if [ -s "\${PSDOWN:-}" ] && [ "\$(date +%s)" -lt "\$(cat "\$PSDOWN")" ]; then echo "ps: failed (stub)" >&2; exit 1; fi
if [ -z "\${TZ:-}" ] && [ -s "\${ZONEFILE:-}" ]; then export TZ=\$(cat "\$ZONEFILE"); fi
$realps "\$@"; rc=\$?
if [ -n "\${REUSE:-}" ] && [ -s "\$REUSE" ]; then p=\$(cat "\$REUSE"); kill -0 "\$p" 2>/dev/null || printf '%s     1 %s %s\n' "\$p" "\$p" "Mon Jan  1 00:00:01 2001"; fi
exit \$rc
EOS
cat > "$T/bin/kill" <<EOS
#!/bin/sh
echo "\$*" >> "\${KILLLOG:-/dev/null}"
if [ -n "\${REUSE:-}" ] && [ -s "\$REUSE" ]; then
  r=\$(cat "\$REUSE")
  for a in "\$@"; do n=\${a#-}; [ "\$n" = "\$r" ] && ! kill -0 "\$r" 2>/dev/null && echo "\$*" >> "\$STALE"; done
fi
exec $realkill "\$@"
EOS
chmod +x "$T/bin/"*
# The fake rehearsals take their slot as the driver reads it (a pool slot whose owner line names them and whose pid is their own), after HOLD_AFTER seconds, and leave every pid they start in $PIDFILE.
slot='echo "$$" > "$PIDFILE"; sleep "${HOLD_AFTER:-0}"; mkdir -p "$STACK_POOL/slot-1"; echo "$$" > "$STACK_POOL/slot-1/pid"; echo "$$ 2026-12-01T00:00:00Z $(pwd -P) x (weight 10)" > "$STACK_POOL/slot-1/owner"'
fake() { printf '#!/bin/sh\n%s\n%s\n' "$slot" "$1" > "$T/bin/rehearse.sh"; chmod +x "$T/bin/rehearse.sh"; }
fail() { echo "FAIL $1" >&2; exit 1; }
pass=0; n=0
# case <name> <ceiling in minutes, or "" for none> <HOLD_AFTER> <hung|released|signal|failed> <the most seconds the run may take>; PV: a preview, JSON, for the cases that run one beside; SIGNAL_AFTER: seconds after which the driver is sent TERM;
# SIGNAL_ON: a text, instead: the driver is sent TERM as soon as its output holds it
runcase() {
  n=$((n + 1)); local name=$1 ceiling=$2 hold=$3 want=$4 most=$5
  export HOME=$T/home$n RELEASE_ACTIVE=$T/active$n CALLS=$T/calls$n SERVED=$T/served$n CONFIG=$T/config$n HEAD_SHA=$head PIDFILE=$T/pids$n STACK_POOL=$T/pool$n HOLD_AFTER=$hold
  export ESCAPED=$T/escaped$n CLEAN=$T/clean$n
  export KILLLOG=$T/killlog$n STALE=$T/stale$n REUSE=$T/reuse$n PSFAIL=$T/psfail$n ZONEFILE=$T/zone$n PSHANG=$T/pshang$n PSDOWN=$T/psdown$n PSLATE=$T/pslate$n
  mkdir -p "$HOME" "$STACK_POOL"; : > "$CALLS"
  local state=$HOME/.cache/pronto/release-cron/demo; mkdir -p "$state"
  local nk='{"kind": "none"}'; [ -z "${NOTIFY:-}" ] || nk=$NOTIFY
  local c="" pv=""; [ -z "$ceiling" ] || c=", \"ceiling\": $ceiling"; [ -z "${PV:-}" ] || pv=", \"preview\": $PV"
  cat > "$CONFIG" <<EOJ
{"cron": {"steps": {"prepare":"prepare","slot":"slot","rehearse":"rehearse","android":"android","preview":"preview","beside":"rehearse+preview","preRelease":"pre-release","release":"release","confirm":"confirm","error":"error"},
 "scheduler": {"kind": "launchd"}, "target": {"kind": "command", "release": ["$T/bin/release.sh"], "serving": ["$T/bin/serving.sh"], "servingAfterRelease": false, "origin": "https://x.example"$pv},
 "rehearsal": {"command": ["$T/bin/rehearse.sh"], "slot": true, "holder": "x"$c}, "notify": $nk, "hooks": [], "flagsReleased": null, "gap": 60, "poll": 10, "stop": {"grace": 6, "teardown": 2, "margin": 2, "exitTimeout": 10}, "watch": [], "ready": [], "holder": "x", "bisect": {"command": "x"}, "probes": {}}}
EOJ
  [ -z "${SIGNAL_AFTER:-}${SIGNAL_ON:-}" ] || ( until [ -s "$PIDFILE" ]; do sleep 0.2; done; d=$(ps -o ppid= -p "$(head -1 "$PIDFILE")" | tr -d ' ')
    if [ -n "${SIGNAL_ON:-}" ]; then w=0; until grep -q "$SIGNAL_ON" "$T/out$n" 2>/dev/null || [ $w -ge 1200 ]; do sleep 0.05; w=$((w + 1)); done; else sleep "$SIGNAL_AFTER"; fi; kill -TERM "$d" ) &
  local out=$T/out$n code=0 s; s=$(date +%s)
  (cd apps/demo && env PATH="$T/bin:$PATH" RELEASE_CRON_NO_BISECT=1 RELEASE_CRON_NOW=1 perl -e 'alarm shift; exec @ARGV' 120 deno run -A release-cron/release-cron.ts demo run > "$out" 2>&1) || code=$?
  local took=$(( $(date +%s) - s )) last; last=$(grep '^{' "$state/runs.jsonl" | tail -1)
  [ ! -e "$state/lock" ] || fail "$name: the run's lock is still held"
  [ ! -s "$STALE" ] || { cat "$STALE" >&2; fail "$name: a signal went to a pid that was no longer the child's (it may be another process's now)"; }
  [ "$took" -le "$most" ] || { cat "$out" >&2; fail "$name: the run took $took s, over the $most s it may take"; }
  if [ "$want" = hung ]; then
    [ "$code" -eq 1 ] || { cat "$out" >&2; fail "$name: the run must exit 1, not $code"; }
    echo "$last" | grep -q '"cause":"hung"' || { echo "$last" >&2; cat "$out" >&2; fail "$name: the run records the cause hung"; }
    echo "$last" | grep -q '"outcome":"failed"' || fail "$name: the run failed"
    echo "$last" | grep -q '"lastLines":\[' || fail "$name: the rehearsal's last lines are kept in the record"
    [ ! -s "$CALLS" ] || fail "$name: nothing is released (the release stub ran)"
    # the tree is gone: every pid the rehearsal left, a child that ignored TERM included
    while read -r p; do kill -0 "$p" 2>/dev/null && fail "$name: process $p of the rehearsal's tree is still running"; done < "$PIDFILE" || true
    awk '{print $3, $4}' "$state/last" | grep -q "$head $head" || fail "$name: last keeps the failed commit"
    grep -q "past its ceiling" "$out" || fail "$name: the log says the ceiling ended it"
  elif [ "$want" = signal ]; then
    [ "$code" -eq 130 ] || { cat "$out" >&2; fail "$name: a run stopped by a signal exits 130, not $code"; }
    while read -r p; do kill -0 "$p" 2>/dev/null && fail "$name: process $p of the rehearsal's tree is still running"; done < "$PIDFILE" || true
    ! grep -q "^release" "$CALLS" || fail "$name: nothing is released"
  elif [ "$want" = failed ]; then
    [ "$code" -ne 0 ] || fail "$name: the run must not exit 0"
    echo "$last" | grep -q '"outcome":"failed"' || { echo "$last" >&2; cat "$out" >&2; fail "$name: the run is recorded as failed"; }
    ! grep -q "Unhandled\|unhandled" "$out" || { cat "$out" >&2; fail "$name: the driver crashed on an unhandled error"; }
    while read -r p; do kill -0 "$p" 2>/dev/null && fail "$name: process $p of the rehearsal's tree is still running"; done < "$PIDFILE" || true
    [ ! -s "$CALLS" ] || ! grep -q release "$CALLS" || fail "$name: nothing is released"
  else
    [ "$code" -eq 0 ] || { cat "$out" >&2; fail "$name: the run must exit 0, not $code"; }
    echo "$last" | grep -q '"outcome":"released"' || { echo "$last" >&2; fail "$name: the run is released"; }
    echo "$last" | grep -q '"cause":"hung"' && fail "$name: the rehearsal must not be ended"
    [ -s "$CALLS" ] || fail "$name: the release ran"
  fi
  # a process the run could not reach is ended here, not left to the machine
  if [ -s "$ESCAPED" ]; then while read -r p; do kill -KILL "$p" 2>/dev/null || true; done < "$ESCAPED"; fi
  echo "ok $n $name ($took s)"
  pass=$((pass + 1))
}
# 1. A wrapper that prints a heartbeat each second for a minute: output is no sign of progress, the ceiling (6 s) ends it.
fake 'sleep 60 & w=$!; echo $w >> "$PIDFILE"; while kill -0 $w 2>/dev/null; do echo "... verify local still running"; sleep 1; done; exit 0'
runcase "a heartbeat that keeps printing is ended at the ceiling" 0.1 0 hung 30
# 2. A frozen driver: one line, then nothing, for a minute.
fake 'echo "rehearse: waiting on the browser"; sleep 60 & echo $! >> "$PIDFILE"; wait; exit 0'
runcase "a frozen driver is ended at the ceiling" 0.1 0 hung 30
# 3. A child that ignores TERM and outlives its parent, holding the output open: the parent dies of TERM, the child only of KILL, and the run does not wait for it.
fake 'echo start; /bin/sh -c '"'"'trap "" TERM; i=0; while [ $i -lt 100 ]; do sleep 1; i=$((i+1)); done'"'"' & echo $! >> "$PIDFILE"; wait'
runcase "a child that ignores TERM and outlives its parent does not hold the run" 0.1 0 hung 40
# 4. The root ignores TERM and starts a child in a session of its own while it is being stopped, after the tree was read: the KILL, while the root shows it, reaches the child.
fake 'trap '"'"'perl -MPOSIX -e "POSIX::setsid(); exec q(sleep), q(100)" & echo $! >> "$PIDFILE"'"'"' TERM; echo start; while :; do sleep 1; done'
runcase "a child started during the stop, out of the group, is killed" 0.1 0 hung 40
# 5. The parent exits on TERM after starting such a child: nothing of this run can find it (out of the tree, out of the group), and the run still ends once the pipes' wait is over.
fake 'trap '"'"'perl -MPOSIX -e "POSIX::setsid(); exec q(sleep), q(100)" & echo $! >> "$ESCAPED"; exit 0'"'"' TERM; echo start; while :; do sleep 1; done'
runcase "a stray out of reach does not hold the run past the pipes' wait" 0.1 0 hung 45
# 5b. Group kill: a child that ignores TERM was started before it (in the group), and the parent's TERM handler starts a second at once and exits. The second is in no reading
# of the tree, so only the group's KILL reaches it, which the first one's survival licenses.
fake 'sh -c '"'"'trap "" TERM; i=0; while [ $i -lt 100 ]; do sleep 1; i=$((i+1)); done'"'"' >/dev/null 2>&1 & echo $! >> "$PIDFILE"; trap '"'"'sh -c "trap \"\" TERM; i=0; while [ \$i -lt 100 ]; do sleep 1; i=\$((i+1)); done" >/dev/null 2>&1 & echo $! >> "$PIDFILE"; exit 0'"'"' TERM; echo start; while :; do sleep 1; done'
runcase "a child started during the stop, in the group, is killed" 0.1 0 hung 40
# 5c. A child in a group of its own before TERM, which ignores TERM, does not hold the output and outlives its parent: only the reading before TERM (pid and start time) reaches it,
# and it is killed after the grace although nothing waits on its output.
fake 'perl -e '"'"'setpgrp(0,0); $SIG{TERM}="IGNORE"; sleep 100'"'"' >/dev/null 2>&1 & echo $! >> "$PIDFILE"; echo start; wait'
runcase "a child of its own group that ignores TERM and holds no output is killed" 0.1 0 hung 40
# 5d. The same child, the run stopped by a signal instead of the ceiling (no ceiling set): killed after the grace, before the run ends and its lock goes. A second child of its own
# group tears down for 3 s on TERM, inside the grace, and must be let finish (it writes $CLEAN), not be killed with the first.
fake 'perl -e '"'"'setpgrp(0,0); $SIG{TERM}="IGNORE"; sleep 100'"'"' >/dev/null 2>&1 & echo $! >> "$PIDFILE"; perl -e '"'"'setpgrp(0,0); $SIG{TERM}=sub { sleep 3; open F, ">$ENV{CLEAN}"; close F; exit 0 }; sleep 100'"'"' >/dev/null 2>&1 & echo $! >> "$PIDFILE"; echo start; wait'
SIGNAL_AFTER=8 runcase "a signal ends a child that ignores TERM and holds no output, after the grace the others had" "" 0 signal 40
[ -e "$CLEAN" ] || fail "a signal: the child that tears down on TERM was killed before it finished"
# 5e. The ceiling's own stop gives a rehearsal its teardown grace: a child tears down for 1 s on TERM (the grace here is 2 s) and must be let finish (it writes $CLEAN), as the signal's does.
# A grace of 0 kills it at once, and this case fails.
fake 'perl -e '"'"'setpgrp(0,0); $SIG{TERM}=sub { sleep 1; open F, ">$ENV{CLEAN}"; close F; exit 0 }; sleep 100'"'"' >/dev/null 2>&1 & echo $! >> "$PIDFILE"; echo start; wait'
runcase "the ceiling lets a rehearsal's teardown finish inside its grace" 0.1 0 hung 40
[ -e "$CLEAN" ] || fail "the ceiling: the child that tears down on TERM was killed before it finished (the teardown grace is 0?)"
# 5f. A child the root starts while it is being stopped, out of its group and its session, and the root lives on for a second: the 250 ms re-read of the tree finds it, so it is killed after the grace.
fake 'trap '"'"'perl -MPOSIX -e "POSIX::setsid(); exec q(sleep), q(100)" >/dev/null 2>&1 & echo $! >> "$PIDFILE"; sleep 1; exit 0'"'"' TERM; echo start; while :; do sleep 0.1; done'
runcase "a child started during the stop, out of group and session, is found by the re-read and killed" 0.1 0 hung 40
# 5g. A child (O) that outlives the root and starts another (G, a session of its own) when it is stopped, after the root has gone: only a walk from the processes already read (O) finds G.
fake 'sh -c '"'"'trap "perl -MPOSIX -e \"POSIX::setsid(); exec q(sleep), q(100)\" >/dev/null 2>&1 & echo \$! >> \"$PIDFILE\"; trap \"\" TERM" TERM; while :; do sleep 1; done'"'"' >/dev/null 2>&1 & echo $! >> "$PIDFILE"; trap "exit 0" TERM; echo start; while :; do sleep 0.1; done'
runcase "a child started during the stop by one that outlived the root is found and killed" 0.1 0 hung 40
# 5h. A signal while the ceiling's stop is under way replaces its timers: the child tears down for 4 s from the ceiling's TERM, after the ceiling's grace (2 s) and inside the signal's (6 s from its own
# TERM), and must be let finish. The first stop's timer would KILL it at 2 s. The signal is sent as soon as the driver says the ceiling ended the rehearsal, so a slow runner moves both together.
fake 'perl -e '"'"'setpgrp(0,0); $SIG{TERM}=sub { unless ($d++) { sleep 4; open F, ">$ENV{CLEAN}"; close F; exit 0 } }; sleep 100'"'"' >/dev/null 2>&1 & echo $! >> "$PIDFILE"; echo start; wait'
SIGNAL_ON="past its ceiling" runcase "a signal during the ceiling's stop replaces its timers" 0.1 0 signal 40
[ -e "$CLEAN" ] || fail "a second stop: the child that tears down was killed by the first stop's timer"
# 5i. The root exits (0) before the ceiling and a child it left holds the output: the ceiling still ends the run, with the grace and the pipes' wait, not when the child ends by itself (80 s).
fake 'sleep 80 & echo $! >> "$ESCAPED"; echo start; sleep 7; exit 0'
runcase "a root that has exited and a child holding its output: the ceiling still ends the run" 0.1 0 hung 45
# 5j. The root exits (0) at once and a child it left holds the output: the tree was read while the root ran, so a signal's stop ends the child too (it is in $PIDFILE: a pid left running fails the case).
fake 'sleep 80 & echo $! >> "$PIDFILE"; echo start; sleep 2; exit 0'
SIGNAL_AFTER=6 runcase "a child left by a root that has exited is ended by a signal's stop" "" 0 signal 45
# 6. No ceiling set: the rehearsal runs to its verdict, however long (here 14 s).
fake 'echo one; sleep 14; echo two; exit 0'
runcase "no ceiling: the rehearsal runs to its verdict" "" 0 released 60
# 7. A wait for the slot is not running time: 10 s before the slot, 3 s after it, ceiling 6 s.
fake 'echo one; sleep 3; exit 0'
runcase "a wait for the slot is not running time" 0.1 10 released 60
# 8. A machine asleep (here: the driver and the rehearsal stopped for 15 s) is not running time: 20 s of rehearsal and 15 of sleep against a ceiling of 24 s, which the sleep would pass if it counted.
fake 'i=0; while [ $i -lt 20 ]; do echo "line $i"; sleep 1; i=$((i+1)); done; exit 0'
( until [ -s "$T/pids11" ]; do sleep 0.2; done; sleep 6; r=$(head -1 "$T/pids11"); d=$(ps -o ppid= -p "$r" | tr -d ' '); kill -STOP "$r" "$d"; sleep 15; kill -CONT "$r" "$d" ) &
runcase "a sleep is not running time" 0.4 0 released 80
wait
# 9. The run's log cannot be written (disk full) while a preview runs beside the rehearsal: child() throws at once, as it did before the pipes were waited for after the status; the
# driver must not crash on an unhandled rejection, but record the run, give the lock back, run the preview's `down` and stop the rehearsal. The app's copy is made to fail on a line.
printf '#!/bin/sh\necho up >> "$CALLS"; sleep 12; echo upend >> "$CALLS"\n' > "$T/bin/up.sh"; printf '#!/bin/sh\necho down >> "$CALLS"\n' > "$T/bin/down.sh"; chmod +x "$T/bin/up.sh" "$T/bin/down.sh"
perl -0pi -e 's/try \{ log\(chunk\); \}/try { if (dec.decode(chunk).includes("DISKFULL")) throw new Error("No space left on device (os error 28)"); log(chunk); }/' apps/demo/release-cron/release-cron.ts
grep -q DISKFULL apps/demo/release-cron/release-cron.ts || { echo "FAIL the fault is not injected: the relay moved" >&2; exit 1; }
git add -A; git -c user.email=t@t -c user.name=t commit -qm y; git push -q origin main; head=$(git rev-parse HEAD)
fake 'sleep 7; echo DISKFULL; sleep 60 & echo $! >> "$PIDFILE"; wait'
PV="{\"up\":[\"$T/bin/up.sh\"],\"down\":[\"$T/bin/down.sh\"],\"origin\":\"http://127.0.0.1:59431\",\"when\":\"beside\"}" runcase "a log that cannot be written ends the run recorded, with the preview's down run" "" 0 failed 60
grep -q '^down$' "$CALLS" || fail "the preview's down did not run after the log failed"
# 9b. The same with no preview: nothing else stops the rehearsal, so the driver does, and settles it, before it gives up the run.
fake 'sleep 7; echo DISKFULL; sleep 60 & echo $! >> "$PIDFILE"; wait'
PV= runcase "a log that cannot be written, with no preview, stops the rehearsal" "" 0 failed 60
# 9c. The log fails on a line of the preview's `up`: `up` is not stopped (a signal never stops it), it runs to its end, and `down` follows; the error ends the run, recorded, with nothing released.
printf '#!/bin/sh\necho up >> "$CALLS"; sleep 2; echo DISKFULL; sleep 6; echo upend >> "$CALLS"\n' > "$T/bin/up.sh"
fake 'echo start; sleep 20'
PV="{\"up\":[\"$T/bin/up.sh\"],\"down\":[\"$T/bin/down.sh\"],\"origin\":\"http://127.0.0.1:59431\",\"when\":\"beside\"}" runcase "a log that cannot be written leaves the preview's up to finish" "" 0 failed 60
grep -q '^upend$' "$CALLS" || fail "the log failed on the preview's up: it was stopped before its end"
grep -q '^down$' "$CALLS" || fail "the preview's down did not run after the log failed on its up"
# 9d. The preview's `up` sees the run's cancel marker (PRONTO-1076): the rehearsal fails first, which cancels the preview; `up` (standing for the app's, whose one command that may be cancelled sets
# STACK_CANCEL_FILE from RELEASE_CRON_PREVIEW_CANCEL, and exits 75 as a slot claim that gave up does) finds the marker its environment names, and that is no new failure of the preview. The driver sets no
# STACK_CANCEL_FILE and passes none the run inherited (/elsewhere here), `down` is told no marker, and the run sets no slot wait of its own (STACK_WAIT_MINUTES is the run's environment's: 33 here).
# The marker is gone once the run has ended, and the marker a dead run left (pid 999999) before it starts.
export STACK_WAIT_MINUTES=33 STACK_CANCEL_FILE=/elsewhere
mkdir -p "$T/home$((n + 1))/.cache/pronto/release-cron/demo"; : > "$T/home$((n + 1))/.cache/pronto/release-cron/demo/preview.cancel.999999"
printf '#!/bin/sh\necho "wait $STACK_WAIT_MINUTES" >> "$CALLS"; echo "up cancel=${STACK_CANCEL_FILE:-none}" >> "$CALLS"; sleep 6; if [ -e "$RELEASE_CRON_PREVIEW_CANCEL" ]; then echo "marker yes" >> "$CALLS"; exit 75; else echo "marker no" >> "$CALLS"; fi\n' > "$T/bin/up.sh"
printf '#!/bin/sh\necho "down cancel=${STACK_CANCEL_FILE:-none} marker=${RELEASE_CRON_PREVIEW_CANCEL:-none}" >> "$CALLS"; echo down >> "$CALLS"\n' > "$T/bin/down.sh"
fake 'echo start; sleep 2; exit 1'
PV="{\"up\":[\"$T/bin/up.sh\"],\"down\":[\"$T/bin/down.sh\"],\"origin\":\"http://127.0.0.1:59431\",\"when\":\"beside\"}" runcase "a cancelled preview's up finds the cancel marker" "" 0 failed 60
grep -q '^marker yes$' "$CALLS" || fail "the cancelled preview's up did not find the cancel marker (RELEASE_CRON_PREVIEW_CANCEL)"
grep -q '^up cancel=none$' "$CALLS" || fail "the preview's up was given a STACK_CANCEL_FILE (the driver's, or the one the run inherited)"
[ -z "$(ls "$HOME/.cache/pronto/release-cron/demo" | grep '^preview.cancel')" ] || fail "a cancel marker is left after the run (the run's own, or a dead run's)"
grep -q '^wait 33$' "$CALLS" || fail "the run changed the preview's slot wait"
grep -q '^down cancel=none marker=none$' "$CALLS" || fail "the preview's down was told a cancel marker"
grep -q 'gave up its queued slot claim' "$T/out$n" || fail "an up that gave up for the cancel is not said so"
! grep -q 'failed (exit 75)' "$T/out$n" || fail "an up that gave up for the cancel is reported as a failure"
# 9e. With no cancel (`up` fails at once, so the rehearsal is the one stopped) there is no marker, and 75 is an exit like another.
printf '#!/bin/sh\nif [ -e "$RELEASE_CRON_PREVIEW_CANCEL" ]; then echo "marker yes" >> "$CALLS"; else echo "marker no" >> "$CALLS"; fi; exit 75\n' > "$T/bin/up.sh"
fake 'echo start; sleep 20'
PV="{\"up\":[\"$T/bin/up.sh\"],\"down\":[\"$T/bin/down.sh\"],\"origin\":\"http://127.0.0.1:59431\",\"when\":\"beside\"}" runcase "a preview nothing cancelled has no cancel marker" "" 0 failed 60
grep -q '^marker no$' "$CALLS" || fail "a preview nothing cancelled finds a cancel marker"
grep -q 'failed (exit 75)' "$T/out$n" || fail "an exit 75 of an up nothing cancelled is not a failure"
unset STACK_WAIT_MINUTES STACK_CANCEL_FILE
# 9f. A signal ends the preview as a cancel does: `up` finds the marker.
printf '#!/bin/sh\nsleep 6; if [ -e "$RELEASE_CRON_PREVIEW_CANCEL" ]; then echo "marker yes" >> "$CALLS"; else echo "marker no" >> "$CALLS"; fi\n' > "$T/bin/up.sh"
fake 'sleep 60 & echo $! >> "$PIDFILE"; echo start; wait'
SIGNAL_AFTER=2 PV="{\"up\":[\"$T/bin/up.sh\"],\"down\":[\"$T/bin/down.sh\"],\"origin\":\"http://127.0.0.1:59431\",\"when\":\"beside\"}" runcase "a signal leaves the cancel marker for the preview's up" "" 0 signal 60
grep -q '^marker yes$' "$CALLS" || fail "a signal: the preview's up did not find the cancel marker"
# 9g. The preview's port-forward exits at once (the ssh dropped) and its pid is another process's by the time the preview ends it (the stub `ps` shows one in its place): nothing is signalled to that pid.
printf '#!/bin/sh\necho "$$" > "$REUSE"; exit 1\n' > "$T/bin/reach.sh"; chmod +x "$T/bin/reach.sh"
printf '#!/bin/sh\nexit 0\n' > "$T/bin/up.sh"
fake 'sleep 20 & echo $! >> "$PIDFILE"; echo start; wait'
PV="{\"up\":[\"$T/bin/up.sh\"],\"down\":[\"$T/bin/down.sh\"],\"reach\":[\"$T/bin/reach.sh\"],\"origin\":\"http://127.0.0.1:59431\",\"when\":\"beside\"}" runcase "a port-forward that has exited is never signalled" "" 0 failed 80
# 10. `ps` fails for a while after the stop (it gives nothing: not the same as "nothing is running"): a child that ignores TERM, holds no output and outlives the root is still waited for, and killed when
# `ps` answers again and the grace is over, not given up on with the lock freed.
fake 'perl -e '"'"'setpgrp(0,0); $SIG{TERM}="IGNORE"; sleep 100'"'"' >/dev/null 2>&1 & echo $! >> "$PIDFILE"; trap '"'"'echo 9 > "$PSFAIL"; exit 0'"'"' TERM; echo start; while :; do sleep 0.1; done'
runcase "a failed ps is not read as nothing left to wait for" 0.1 0 hung 40
# 10b. The machine's time zone changes as the stop begins (a `ps` given no TZ now prints other start times): the processes read before are still the same ones, and the child that ignores TERM is killed.
fake 'perl -e '"'"'setpgrp(0,0); $SIG{TERM}="IGNORE"; sleep 100'"'"' >/dev/null 2>&1 & echo $! >> "$PIDFILE"; trap '"'"'echo Pacific/Kiritimati > "$ZONEFILE"; exit 0'"'"' TERM; echo start; while :; do sleep 0.1; done'
runcase "a change of time zone does not make the driver disown what it started" 0.1 0 hung 40
# 11. A signal ends the rehearsal while a preview's `up` runs on: the rehearsal's pid is another process's by then (the stub `ps` shows one in its place, as a pid taken again would be). The wait
# for `up` goes on for longer than the grace, and no signal goes to that pid.
printf '#!/bin/sh\necho up >> "$CALLS"; sleep 12; echo upend >> "$CALLS"\n' > "$T/bin/up.sh"
fake 'echo "$$" > "$REUSE"; sleep 60 & echo $! >> "$PIDFILE"; echo start; wait'
SIGNAL_AFTER=2 PV="{\"up\":[\"$T/bin/up.sh\"],\"down\":[\"$T/bin/down.sh\"],\"origin\":\"http://127.0.0.1:59431\",\"when\":\"beside\"}" runcase "a signal never goes to the pid of a child that has ended" "" 0 signal 60
# 12. The log fails after the root has exited (the stray it left prints the faulting line, holding the output open): the child is stopped and settled all the same, and the run's lock is not given up with it running.
fake '(sleep 8; echo DISKFULL; exec sleep 60 >/dev/null 2>&1) & echo $! >> "$PIDFILE"; echo start; sleep 2; exit 0'
runcase "a log that cannot be written after the root has exited does not leave its child running" "" 0 failed 60
# 13. A `ps` that does not answer for 8 s (the root's TERM handler starts that) holds each read for PS_LIMIT seconds only, not three times the old thirty: the run ends hung in a bounded time.
fake 'perl -e '"'"'setpgrp(0,0); $SIG{TERM}="IGNORE"; sleep 100'"'"' >/dev/null 2>&1 & echo $! >> "$PIDFILE"; trap '"'"'echo 1 > "$PSHANG"; perl -e "setpgrp(0,0); sleep 8; open F, q(>), \$ENV{PSHANG}; close F" >/dev/null 2>&1 & exit 0'"'"' TERM; echo start; while :; do sleep 0.1; done'
runcase "a ps that does not answer for 8 s holds the stop for seconds, not minutes" 0.1 0 hung 35
# 13b. A `ps` that answers 7 s late (past the sampler's 5 s, so it never sees the tree) until 14 s after the stop starts; within the stop's retry of 15 s: the stop's own read finds the child that ignored TERM and left its group, and ends it.
fake 'echo 1 > "$PSLATE"; perl -e '"'"'setpgrp(0,0); $SIG{TERM}="IGNORE"; sleep 100'"'"' >/dev/null 2>&1 & echo $! >> "$PIDFILE"; trap '"'"'perl -e "setpgrp(0,0); sleep 14; open F, q(>), \$ENV{PSLATE}; close F" >/dev/null 2>&1 & exit 0'"'"' TERM; echo start; while :; do sleep 0.1; done'
runcase "a ps that answers late is read again for the stop" 0.1 0 hung 100
# 14. `ps` fails from the stop until 3 s after it: the KILL at the end of the grace misses, and is sent again within the 3 s after, when `ps` is back, so the child that ignores TERM does not survive.
fake 'perl -e '"'"'setpgrp(0,0); $SIG{TERM}="IGNORE"; sleep 100'"'"' >/dev/null 2>&1 & echo $! >> "$PIDFILE"; trap '"'"'echo $(( $(date +%s) + 3 )) > "$PSDOWN"; exit 0'"'"' TERM; echo start; while :; do sleep 0.1; done'
runcase "a KILL that misses because ps fails is sent again" 0.1 0 hung 60
# 14b. `ps` stays down past the retries: what could not be ended is said (the stray is in $ESCAPED, ended by the case).
fake 'perl -e '"'"'setpgrp(0,0); $SIG{TERM}="IGNORE"; sleep 100'"'"' >/dev/null 2>&1 & echo $! >> "$ESCAPED"; trap '"'"'echo $(( $(date +%s) + 60 )) > "$PSDOWN"; exit 0'"'"' TERM; echo start; while :; do sleep 0.1; done'
runcase "what a KILL could not reach is said" 0.1 0 hung 60
grep -q "still running after the kill" "$T/out$n" || fail "what is left after the retries is not said"
# 14c. Notices come after the run's record (PRONTO-1836): a flake is told to the PR that changed its scenario with `gh`, which can take minutes, so a run killed meanwhile must already have left
# its record (holding `flaked`, which the bisect reads) and `last`. The stub `gh` writes what it finds at each comment: the record, `last`, and the lock. Gold's PR (#7) fails to comment and must not
# stop online's (#8); online alone reaches the ledger, which gold's must not enter. A scenario with no PR (a merge naming none, pr null) is told to no one.
mkdir -p apps/demo/tests/scenarios
echo gold > apps/demo/tests/scenarios/gold.cue; git add -A; git -c user.email=t@t -c user.name=t commit -qm "gold (#7)"
echo online > apps/demo/tests/scenarios/online.cue; git add -A; git -c user.email=t@t -c user.name=t commit -qm "online (#8)"
echo orphan > apps/demo/tests/scenarios/orphan.cue; git add -A; git -c user.email=t@t -c user.name=t commit -qm "orphan with no pr"
git push -q origin main; head=$(git rev-parse HEAD)
cat > "$T/bin/gh" <<'EOS'
#!/bin/sh
s=$HOME/.cache/pronto/release-cron/demo
case "$*" in
  *"pr view"*) if [ "${VIEWNULL:-}" = "$3" ]; then echo null; else echo '{"body":"","url":"","title":""}'; fi ;;
  *"pr comment"*)
    n=$3
    echo "comment $n record=$(grep -c '"flaked":\["gold","online","orphan"\]' "$s/runs.jsonl" 2>/dev/null) last=$([ -s "$s/last" ] && echo yes || echo no) lock=$([ -e "$s/lock" ] && echo yes || echo no)" >> "$GHLOG"
    [ "$n" = 7 ] && exit 1 ;;
esac
exit 0
EOS
chmod +x "$T/bin/gh"; export GHLOG=$T/ghlog; : > "$GHLOG"
fake 'echo "rehearse: 12s scenarios, pass 2: failed (flaked, passed on its one retry: gold, online, orphan)"; exit 1'
NOTIFY='{"kind": "github-comment"}' runcase "a failed run's flakes are told after its record is written" "" 0 failed 60
grep -q '^comment 7 record=1 last=yes lock=yes$' "$GHLOG" || { cat "$GHLOG" >&2; fail "a notice went out before the run's record and last were written"; }
grep -q '^comment 8 record=1 last=yes lock=yes$' "$GHLOG" || { cat "$GHLOG" >&2; fail "a notice that failed stopped the next one"; }
[ "$(wc -l < "$GHLOG")" -eq 2 ] || { cat "$GHLOG" >&2; fail "the scenario with no PR was told, or a notice was repeated"; }
fl=$HOME/.cache/pronto/release-cron/demo/flaked.jsonl
grep -q '"scenario":"online"' "$fl" && ! grep -q '"scenario":"gold"' "$fl" || { cat "$fl" >&2; fail "the ledger holds a notice that failed, or lacks the one that went"; }
# 14d. The ledger takes a notice that reached anyone besides the log: with a claude-session notify, gold's PR comment fails but its note is written, so gold is in the ledger (a rule that needs
# the comment tells it again on every run). osascript is stubbed: no toast reaches the machine.
printf '#!/bin/sh\nexit 0\n' > "$T/bin/osascript"; chmod +x "$T/bin/osascript"
: > "$GHLOG"
NOTIFY='{"kind": "claude-session", "lead": "lead"}' runcase "a notice that only wrote its note is in the ledger" "" 0 failed 60
fl=$HOME/.cache/pronto/release-cron/demo/flaked.jsonl
grep -q '"scenario":"gold"' "$fl" && grep -q '"scenario":"online"' "$fl" || { cat "$fl" >&2; fail "a notice whose comment failed but whose note was written is not in the ledger"; }
# 14e. A notice that throws (gh gives `null` for PR #7's `pr view`, and the claude-session note reads its body) leaves the next PR told and the run ended normally, recorded, its lock dropped.
: > "$GHLOG"
VIEWNULL=7 NOTIFY='{"kind": "claude-session", "lead": "lead"}' runcase "a notice that throws stops no other" "" 0 failed 60
fl=$HOME/.cache/pronto/release-cron/demo/flaked.jsonl
grep -q '^comment 8 ' "$GHLOG" && grep -q '"scenario":"online"' "$fl" || { cat "$GHLOG" "$fl" >&2; fail "a notice that threw stopped the next PR's"; }
grep -q 'flaked scenario gold not told' "$T/out$n" || { cat "$T/out$n" >&2; fail "a notice that threw is not said"; }
# 14f. A run stopped by a signal after it printed flakes keeps its record (with them) and tells no one.
: > "$GHLOG"
fake 'echo "rehearse: 12s scenarios, pass 2: running (flaked, passed on its one retry: gold, online, orphan)"; sleep 60 & echo $! >> "$PIDFILE"; wait'
SIGNAL_AFTER=4 NOTIFY='{"kind": "github-comment"}' runcase "a run stopped by a signal tells no flake and keeps its record" "" 0 signal 60
[ ! -s "$GHLOG" ] || { cat "$GHLOG" >&2; fail "a run stopped by a signal told a flake"; }
grep '^{' "$HOME/.cache/pronto/release-cron/demo/runs.jsonl" | tail -1 | grep -q '"flaked":\["gold","online","orphan"\]' || fail "the stopped run's record lacks its flakes"

# 15. `install` and `uninstall` refuse while a run holds the lock (a stop of theirs gives the run only ExitTimeOut seconds), and touch neither launchd nor the plist.
cat > "$T/bin/launchctl" <<'EOS'
#!/bin/sh
echo "$*" >> "$LAUNCHLOG"
EOS
chmod +x "$T/bin/launchctl"
export LAUNCHLOG=$T/launchlog; : > "$LAUNCHLOG"
mkdir -p "$HOME/.cache/pronto/release-cron/demo/lock"; sleep 30 & busy=$!; echo "$busy" > "$HOME/.cache/pronto/release-cron/demo/lock/pid"
for verb in install uninstall; do
  rc=0; (cd apps/demo && env PATH="$T/bin:$PATH" perl -e 'alarm shift; exec @ARGV' 60 deno run -A release-cron/release-cron.ts demo $verb > "$T/$verb.out" 2>&1) || rc=$?
  [ "$rc" -ne 0 ] || fail "$verb: a run is under way and it was done"
  grep -q "kill $busy" "$T/$verb.out" && grep -q " pause)" "$T/$verb.out" || { cat "$T/$verb.out" >&2; fail "$verb: the refusal does not say how to stop the run"; }
  grep -q "a run is under way" "$T/$verb.out" || { cat "$T/$verb.out" >&2; fail "$verb: not refused for the run under way"; }
done
[ ! -s "$LAUNCHLOG" ] || fail "launchctl was called while a run was under way"
[ -z "$(ls "$HOME/Library/LaunchAgents" 2>/dev/null)" ] || fail "a plist was written while a run was under way"
kill "$busy" 2>/dev/null || true
pass=$((pass + 1)); echo "ok 15 install and uninstall refuse while a run holds the lock"
echo "hung_test.sh: $pass passed"
