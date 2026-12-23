#!/bin/bash
# The hard backstop of the cue memory budget: it kills a runaway `cue` so one can never take the
# machine down. Once a Mac ran out of memory and swap when many cue processes
# held more than its memory between them. macOS has no cgroups and does not enforce ulimit -v,
# so nothing stopped them; admission control (the cue memory budget, CUE_MEM_GB, which the cue wrapper
# claims from before it starts an evaluation) keeps this from happening, and this script catches
# whatever gets past it: a claim that was too small, an evaluation grown past it.
#
# launchd runs one pass of it every 10 seconds (dev.pronto.cue-watchdog.plist). A pass looks at
# the current user's processes whose executable is named exactly `cue` (the wrapper script runs
# under sh, so its own name is not `cue` and it is never a target) and does these things:
#   over      kills with SIGKILL every cue whose resident memory is above CUE_WATCHDOG_MAX_GB.
#   pressure  when the share of memory still available (kern.memorystatus_level) is below
#             CUE_WATCHDOG_MIN_FREE_PCT and swap in use is above CUE_WATCHDOG_MAX_SWAP_GB,
#             kills the single largest cue (when it holds over CUE_WATCHDOG_PRESSURE_MIN_GB), and at most one per pass, so the next pass sees
#             whether that was enough.
# A third thing is the total: the cues together. Each cue under the ceiling can be fine while forty of them are
# not. A pass adds up the resident memory of every cue left after the two rules above and holds it to the
# cue memory budget (CUE_MEM_GB: the variable, else ~/.config/pronto/cue-mem-gb, else half the RAM less
# CUE_VM_RESERVE_GB, as slot.ts reads it) when the cues the pool admitted are within it, and to the ceiling
# whatever the pool admitted. A cue is admitted when a live pool holder with a cue memory claim (a weight record
# saying `cue` or `mem=`) is above it in the process tree; one under a holder of weight only (a gate, a launch)
# is not. Every kill of this rule goes by size, largest first, and as many as it takes in the same pass:
#   total over the budget, admitted cues alone within it   the unadmitted cues go until the total is within it.
#   total over the ceiling                                 the unadmitted go first, then the admitted, until it is within it.
#   admitted cues alone over the budget, total within the ceiling   nothing: the pool admits the oldest claim whatever its size.
# A pool, or a live holder's record, that cannot be read says nothing: the cues concerned count as admitted, and the
# line of a kill says class=unknown. An absent pool is an empty one. `ps` reports resident memory without what
# macOS has compressed, so under heavy pressure the total can read lower than the machine feels.
# A fourth thing, which kills nothing: a `cue` that no pool holder is above in the process tree (one
# the budget never admitted: started by a shim, an absolute path or a copy of the wrapper that was
# not first) and that has used more than CUE_WATCHDOG_HOT_PCT (200) of CPU in two passes in a row
# is moved to background priority (`taskpolicy -b`: the efficiency cores), so one that keeps nine
# cores busy cannot starve the rehearsals beside it. One line in the log, like a kill's, once.
# Each kill is one line in the log, written before the kill, with the process's working
# directory and command line, so whoever lost a cue can see which one and why. It also leaves
# a marker file killed/<pid> holding the reason and the size, which the cue wrapper reads to
# tell why its child died. Markers older than a day are removed on each pass.
#
# Settings (environment, all optional):
#   CUE_WATCHDOG_MAX_GB        ceiling for one cue, in GB (default RAM - 32)
#   CUE_WATCHDOG_MIN_FREE_PCT  pressure threshold on memorystatus_level (default 10)
#   CUE_WATCHDOG_MAX_SWAP_GB   pressure threshold on swap used, in GB (default 8; macOS grows swap as it needs it)
#   CUE_WATCHDOG_PRESSURE_MIN_GB  under pressure, only a cue above this is killed (default 2)
#   CUE_WATCHDOG_LOG           log file (default ~/Library/Logs/pronto/cue-watchdog.log)
#   CUE_WATCHDOG_DIR           state directory (default ~/.cache/pronto/cue-watchdog)
#   CUE_WATCHDOG_HOT_PCT       CPU a cue outside the pool uses to be slowed, in % of one core (default 200)
#   CUE_WATCHDOG_POOLS         pool folders whose holders count (default $STACK_POOL, /tmp/pronto-stacks and ~/.cache/pronto-stacks)
#   CUE_WATCHDOG_DRY=1         log "would kill" and "would slow" and do neither
#   CUE_MEM_GB, PRONTO_CUE_MEM_FILE, CUE_VM_RESERVE_GB   the budget the total is held to (see above; launchd passes no shell environment, so the file is the usual way)
# Test hooks, used by the tests and by nothing else:
#   CUE_WATCHDOG_LEVEL         replaces the measured memorystatus_level
#   CUE_WATCHDOG_SWAP_GB_NOW   replaces the measured swap used, in GB
#   CUE_WATCHDOG_ONLY_PIDS     space-separated pids; no other process is considered
#   CUE_WATCHDOG_NAME          executable name to match instead of `cue`
#   CUE_WATCHDOG_PS_FILE       the process table as data (pid ppid rss-KB cpu% name per line) instead of ps; with it nothing real is
#                              looked at or signalled, and a kill goes only to the command in CUE_WATCHDOG_KILL, called with the pid
#                              (without one the pass is a dry one)

PATH=/usr/bin:/bin:/usr/sbin:/sbin
# The ceiling is the memory budget itself (RAM minus STACK_MEM_RESERVE and any CUE_VM_RESERVE_GB): a
# cue the budget admits alone may grow to it; one past it cannot be evaluated on this machine.
# Computed in awk so fractional values (which slot.ts accepts) never break bash arithmetic or leave max_gb empty.
if [ -n "${CUE_WATCHDOG_MAX_GB:-}" ]; then
  max_gb="$CUE_WATCHDOG_MAX_GB"
else
  mem_bytes=$(sysctl -n hw.memsize 2>/dev/null || echo 0)
  max_gb=$(awk -v b="$mem_bytes" -v sr="${STACK_MEM_RESERVE:-32}" -v vr="${CUE_VM_RESERVE_GB:-0}" 'BEGIN {
    r = (sr ~ /^[0-9]+(\.[0-9]+)?$/) ? sr + 0 : 32
    v = (vr ~ /^[0-9]+(\.[0-9]+)?$/) ? vr + 0 : 0
    g = int((b / 1073741824) - r - v)
    if (g < 1) g = 1
    print g
  }')
fi
case "$max_gb" in
  ''|*[!0-9.]*) echo "cue-watchdog: invalid max_gb=$max_gb" >&2; exit 1 ;;
esac
min_free=${CUE_WATCHDOG_MIN_FREE_PCT:-10}
max_swap=${CUE_WATCHDOG_MAX_SWAP_GB:-8}
log=${CUE_WATCHDOG_LOG:-$HOME/Library/Logs/pronto/cue-watchdog.log}
dir=${CUE_WATCHDOG_DIR:-$HOME/.cache/pronto/cue-watchdog}
name=${CUE_WATCHDOG_NAME:-cue}
only=" ${CUE_WATCHDOG_ONLY_PIDS:-} "

mkdir -p "$(dirname "$log")" "$dir/killed" || exit 1
find "$dir/killed" -type f -mtime +1 -delete 2>/dev/null

level=${CUE_WATCHDOG_LEVEL:-$(sysctl -n kern.memorystatus_level 2>/dev/null)}
level=${level:-100}
swap=${CUE_WATCHDOG_SWAP_GB_NOW:-$(sysctl -n vm.swapusage 2>/dev/null | awk '{
  for (i = 1; i <= NF; i++) if ($i == "used") { v = $(i + 2); u = substr(v, length(v)); sub(/[A-Za-z]$/, "", v)
    printf "%.2f", (u == "G" ? v : u == "T" ? v * 1024 : u == "K" ? v / 1048576 : v / 1024) } }')}
swap=${swap:-0}

# The process table, once: pid, parent, resident KB, CPU % and name of every process of this user. The test hook
# CUE_WATCHDOG_PS_FILE gives it as data, in the same columns. With it set nothing real is looked at or signalled:
# a pid is alive when it is in the table, no lsof or taskpolicy runs, and a kill goes only to the command
# CUE_WATCHDOG_KILL (called with the pid); without one the pass is a dry one.
fake=${CUE_WATCHDOG_PS_FILE:-}
dry=${CUE_WATCHDOG_DRY:-}
[ -z "$fake" ] || [ -n "${CUE_WATCHDOG_KILL:-}" ] || dry=1
if [ -n "$fake" ]; then table=$(cat "$fake" 2>/dev/null); else table=$(ps -U "$(id -u)" -o pid=,ppid=,rss=,%cpu=,comm= 2>/dev/null); fi

# pid and RSS in KB of every candidate, largest first.
cands=$(printf '%s\n' "$table" | awk -v n="$name" -v only="$only" '{
  c = $5; for (i = 6; i <= NF; i++) c = c " " $i
  sub(/.*\//, "", c)
  if (c == "(" n ")") c = n   # ps prints some processes as (name)
  if (c == n && (only == "  " || index(only, " " $1 " "))) print $1, $3 }' | sort -k2,2nr)
[ -n "$cands" ] || { rm -rf "$dir/hot"; exit 0; }

# Under pressure only a cue that holds a share of it: a small one is not why the machine swaps.
floor_kb=$(awk -v g="${CUE_WATCHDOG_PRESSURE_MIN_GB:-2}" 'BEGIN { printf "%d", g * 1048576 }')
over_kb=$(awk -v g="$max_gb" 'BEGIN { printf "%d", g * 1048576 }')
case "$over_kb" in ''|0|*[!0-9]*) echo "cue-watchdog: invalid ceiling over_kb=$over_kb" >&2; exit 1 ;; esac
# A cue under this runs outside the pool on purpose (the wrapper's CUE_DIRECT_GB): killing one for the budget frees almost nothing.
direct_kb=$(awk -v g="${CUE_DIRECT_GB:-1}" 'BEGIN { if (g !~ /^[0-9]+(\.[0-9]+)?$/) g = 1; printf "%d", g * 1048576 }')
pressure=0
if [ "$(awk -v l="$level" -v m="$min_free" -v s="$swap" -v x="$max_swap" 'BEGIN { print (l < m && s > x) ? 1 : 0 }')" = 1 ]; then
  pressure=1
fi

# The cue memory budget, as slot.ts resolves it: CUE_MEM_GB, then the machine's file, then half the RAM less
# CUE_VM_RESERVE_GB. With the RAM unreadable there is no budget to hold the total to: only the ceiling applies.
positive() { awk -v v="$1" 'BEGIN { exit !(v ~ /^[0-9]+(\.[0-9]+)?$/ && v + 0 > 0) }'; }
budget_gb=
if positive "${CUE_MEM_GB:-}"; then
  budget_gb=$CUE_MEM_GB
else
  v=$(tr -d '[:space:]' < "${PRONTO_CUE_MEM_FILE:-$HOME/.config/pronto/cue-mem-gb}" 2>/dev/null)
  if positive "$v"; then
    budget_gb=$v
  else
    budget_gb=$(awk -v b="$(sysctl -n hw.memsize 2>/dev/null)" -v vr="${CUE_VM_RESERVE_GB:-0}" 'BEGIN {
      if (b !~ /^[0-9]+$/ || b + 0 <= 0) exit
      v = (vr ~ /^[0-9]+(\.[0-9]+)?$/) ? vr + 0 : 0
      g = int(((b / 1073741824 / 2) - v) * 10) / 10
      print (g < 0.1 ? 0.1 : g) }')
  fi
fi
budget_kb=$(awk -v g="$budget_gb" 'BEGIN { if (g !~ /^[0-9]+(\.[0-9]+)?$/) print 0; else printf "%d", g * 1048576 }')
case "$budget_kb" in ''|*[!0-9]*) budget_kb=0 ;; esac

is_cue() { # pid: still a cue, just before a signal
  local c
  if [ -n "$fake" ]; then
    c=$(printf '%s\n' "$table" | awk -v p="$1" '$1 == p { c = $5; for (i = 6; i <= NF; i++) c = c " " $i; print c }')
  else
    c=$(ps -o comm= -p "$1" 2>/dev/null)
  fi
  c=${c##*/}
  [ "$c" = "$name" ] || [ "$c" = "($name)" ]   # ps prints some processes as (name)
}

kill_one() { # pid rss_kb reason [class]: 1 when the pid is no longer a cue and nothing was done
  local pid=$1 kb=$2 reason=$3 class=${4:-} gb cwd cmd verb=killed
  is_cue "$pid" || return 1
  gb=$(awk -v k="$kb" 'BEGIN { printf "%.1f", k / 1048576 }')
  # Its folder costs an lsof, which can take seconds while the machine swaps: not under pressure, and not for a total.
  case "$reason" in pressure|total) ;; *) [ -n "$fake" ] || cwd=$(lsof -a -p "$pid" -d cwd -Fn 2>/dev/null | sed -n 's/^n//p' | head -n 1) ;; esac
  [ -n "$fake" ] || cmd=$(ps -o command= -p "$pid" 2>/dev/null | cut -c1-300)
  [ "$dry" = 1 ] && verb="would kill"
  printf '%s %s pid=%s rss=%sGB reason=%s%s level=%s swap=%sGB cwd=%s cmd=%s\n' \
    "$(TZ=America/Sao_Paulo date '+%Y-%m-%d %H:%M:%S BRT')" "$verb" "$pid" "$gb" "$reason" "${class:+ class=$class}" "$level" "$swap" \
    "${cwd:-?}" "${cmd:-?}" >> "$log"
  [ "$dry" = 1 ] && return 0
  printf '%s %s\n' "$reason" "$gb" > "$dir/killed/$pid"
  if [ -n "$fake" ]; then "$CUE_WATCHDOG_KILL" "$pid"; else kill -9 "$pid" 2>/dev/null; fi
  return 0
}

first=1
killed=" "
while read -r pid kb; do
  [ -n "$pid" ] || continue
  if [ "$kb" -gt "$over_kb" ]; then
    kill_one "$pid" "$kb" over && killed="$killed$pid "
  elif [ "$first" = 1 ] && [ "$pressure" = 1 ] && [ "$kb" -gt "$floor_kb" ]; then
    kill_one "$pid" "$kb" pressure && killed="$killed$pid "
    pressure=0
  fi
  first=0
done <<EOF2
$cands
EOF2

# The live holders of the pool (slot-<n> and job-<pid> folders). A cue under one that holds a cue memory claim
# (its weight record says `cue` or `mem=`, as slot.ts's weightOf reads it) was admitted by the budget; one under a
# holder of weight only (a gate, a launch) was not. A pool, or a live holder's record, that cannot be read says
# nothing: the cues concerned count as admitted, and only the ceiling applies to them. An absent pool is empty.
anyholders=" "   # every live holder: what the slowing below goes by
holders=" "      # the live holders with a cue claim
loose=" "        # the live holders whose record cannot be read
allloose=0       # a pool, or a holder's pid, cannot be read: any cue may be under a holder
if [ -n "${CUE_WATCHDOG_POOLS:-}" ]; then
  # shellcheck disable=SC2206
  pools=($CUE_WATCHDOG_POOLS)
else
  pools=("${STACK_POOL:-/tmp/pronto-stacks}" /tmp/pronto-stacks "$HOME/.cache/pronto-stacks")
fi
alive() { # pid
  if [ -n "$fake" ]; then printf '%s\n' "$table" | awk -v p="$1" '$1 == p { f = 1 } END { exit !f }'; else kill -0 "$1" 2>/dev/null; fi
}
for p in "${pools[@]}"; do
  [ -d "$p" ] || continue
  if [ ! -r "$p" ] || [ ! -x "$p" ]; then allloose=1; continue; fi
  for d in "$p"/slot-* "$p"/job-*; do
    [ -e "$d/pid" ] || continue
    h=$(cat "$d/pid" 2>/dev/null) || { [ -e "$d/pid" ] && allloose=1; continue; }
    case "$h" in ''|*[!0-9]*) continue ;; esac
    [ "$h" -gt 1 ] && alive "$h" || continue
    anyholders="$anyholders$h "
    w=$(cat "$d/weight" 2>/dev/null) || { loose="$loose$h "; continue; }
    if [ "$(printf '%s\n' "$w" | awk -v pid="$h" '$1 == pid && $2 ~ /^[0-9]+(\.[0-9]+)?$/ { for (i = 3; i <= NF; i++) if ($i == "cue" || index($i, "mem=") == 1) { print 1; exit } }')" = 1 ]; then
      holders="$holders$h "
    fi
  done
done

# The total: every cue still there holds its RSS together. Over the budget, with the admitted ones alone within it,
# the cues no holder admitted go, largest first, until it is. Over the ceiling (what one cue may hold) the
# unadmitted go first and then the admitted, largest first, until it is within it. Admitted cues alone over the
# budget, with the total within the ceiling, are left: the pool admits the oldest claim whatever its size.
rem=
while read -r pid kb; do
  [ -n "$pid" ] || continue
  case "$killed" in *" $pid "*) continue ;; esac
  rem="$rem$pid $kb
"
done <<EOF4
$cands
EOF4
plan=$(printf '%s\n' "$table" | REM="$rem" awk -v holders="$holders" -v loose="$loose" -v allloose="$allloose" -v budget="$budget_kb" -v ceil="$over_kb" -v direct="$direct_kb" '
  { par[$1] = $2 }
  function drop(i) { gone[i] = 1; total -= kb[i]; if (cls[i] != "unadmitted") adm -= kb[i]; print pid[i], kb[i], cls[i] }
  END {
    n = split(ENVIRON["REM"], lines, "\n"); m = 0
    for (i = 1; i <= n; i++) {
      split(lines[i], f, " "); if (f[1] == "") continue
      m++; pid[m] = f[1]; kb[m] = f[2]; cls[m] = allloose ? "unknown" : "unadmitted"
      p = par[f[1]]; d = 0
      while (p > 1 && d++ < 64) {
        if (index(holders, " " p " ")) { cls[m] = "admitted"; break }
        if (index(loose, " " p " ")) cls[m] = "unknown"
        p = par[p]
      }
      total += kb[m]; if (cls[m] != "unadmitted") adm += kb[m]
    }
    if (total > ceil) {
      for (i = 1; i <= m && total > ceil; i++) if (cls[i] == "unadmitted") drop(i)
      for (i = 1; i <= m && total > ceil; i++) if (!gone[i]) drop(i)
    }
    # The cues under the direct-run size are spared while together they hold a tenth of the budget at most: killing
    # a few frees almost nothing, but many of them are a budget of their own.
    for (i = 1; i <= m; i++) if (cls[i] == "unadmitted" && !gone[i] && kb[i] < direct) small += kb[i]
    spare = small <= budget / 10
    if (budget > 0 && total > budget && adm <= budget)
      for (i = 1; i <= m && total > budget; i++) if (cls[i] == "unadmitted" && !gone[i] && (kb[i] >= direct || !spare)) drop(i)
  }')
while read -r pid kb cls; do
  [ -n "$pid" ] || continue
  kill_one "$pid" "$kb" total "$cls" && killed="$killed$pid "
done <<EOF5
$plan
EOF5

# A fourth thing, which kills nothing: a cue that no pool holder is above and that keeps many cores busy for two
# passes in a row is moved to background priority (see above).
hot=
mkdir -p "$dir/hot"
while read -r pid kb; do
  case "$killed" in *" $pid "*) continue ;; esac
  cpu=$(printf '%s\n' "$table" | awk -v p="$pid" '$1 == p { print $4 }')
  [ "$(awk -v c="${cpu:-0}" -v m="${CUE_WATCHDOG_HOT_PCT:-200}" 'BEGIN { print (c + 0 > m + 0) ? 1 : 0 }')" = 1 ] || continue
  # Its ancestors: a pool holder among them admitted it.
  under=$(printf '%s\n' "$table" | awk -v start="$pid" -v holders="$anyholders" '{ par[$1] = $2 } END {
    for (p = par[start]; p > 1 && n++ < 64; p = par[p]) if (index(holders, " " p " ")) { print 1; exit } }')
  [ -z "$under" ] || continue
  hot="$hot$pid "
  # Seen hot in the last pass too: slowed now, once (the marker says slowed).
  case "$(cat "$dir/hot/$pid" 2>/dev/null)" in
    slowed) continue ;;
    hot) ;;
    *) echo hot > "$dir/hot/$pid"; continue ;;
  esac
  verb=slowed; [ "$dry" = 1 ] && verb="would slow"
  [ -n "$fake" ] || cwd=$(lsof -a -p "$pid" -d cwd -Fn 2>/dev/null | sed -n 's/^n//p' | head -n 1)
  [ -n "$fake" ] || cmd=$(ps -o command= -p "$pid" 2>/dev/null | cut -c1-300)
  printf '%s %s pid=%s rss=%sGB reason=hot cpu=%s%% level=%s swap=%sGB cwd=%s cmd=%s\n' \
    "$(TZ=America/Sao_Paulo date '+%Y-%m-%d %H:%M:%S BRT')" "$verb" "$pid" "$(awk -v k="$kb" 'BEGIN { printf "%.1f", k / 1048576 }')" "$cpu" "$level" "$swap" \
    "${cwd:-?}" "${cmd:-?}" >> "$log"
  echo slowed > "$dir/hot/$pid"
  [ "$dry" = 1 ] || [ -n "$fake" ] || taskpolicy -b -p "$pid" 2>/dev/null
done <<EOF3
$cands
EOF3
# Forget the ones no longer hot (or gone): a pid is two passes in a row, and a new process may take it.
for f in "$dir"/hot/*; do
  [ -e "$f" ] || continue
  case "$hot" in *" ${f##*/} "*|"${f##*/} "*) ;; *) rm -f "$f" ;; esac
done
exit 0
