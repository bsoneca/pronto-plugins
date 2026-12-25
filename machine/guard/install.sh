#!/bin/sh
# Builds, installs, checks or restores the cue guard, the root daemon dev.pronto.cue-guard (README.md).
#
#   bin/pronto-machine guard install   build guard.c, start the new guard beside the one that runs, and only when it has proved itself
#                                      (the same process alive for longer than launchd's throttle, its start line in the log) stop the old
#   bin/pronto-machine guard restore   the same with the version `install` kept
#   bin/pronto-machine guard check     whether the installed guard is this checkout's (exit 0 current, 1 stale or
#                                      running another version, 3 not installed); needs no sudo
#   bin/pronto-machine guard build     only the build; prints the folder it made
#   bin/pronto-machine guard limits    the limit, the pool's budget and what this Mac has left; exit 1 when they do not fit
#
# TWO LABELS. The guard is one of two launchd jobs, dev.pronto.cue-guard and dev.pronto.cue-guard.b, each with its own binary and plist and
# the same log. An install or a restore puts the new guard under the label that is not the current one, starts it, waits until it has proved
# itself, records it as current, and only then stops the old one and removes its files. Until then the old guard has never stopped, so a
# failure, a signal or a kill at any step leaves a guard running; the way back is to stop and remove the new one. Two guards overlapping for
# seconds do no harm to the Mac: each stops the largest cue while the sum is over its own limit, so the stricter limit applies while both run, and one that
# finds its victim gone skips it. A leftover guard of an older version keeps its own, older limits until the next install or restore removes it. `current` (in the state folder, root-owned) names the guard known good; the other label is a leftover of an install that did not
# finish, and the next install or restore removes it first.
#
# Run as the owner, never with sudo: sudo is asked for here, and only for fixed system commands (install, mv,
# rm, launchctl) on fixed paths. Nothing from this checkout is ever run as root, and the daemon reads and
# runs nothing a user can write: its binary and plist are root:wheel and reached only through folders that
# nobody but root can write to, which `owned` and `chain` check before and after every change.
#
# Test hooks (GUARD_TEST=<folder>, refused for root): every path moves under <folder>, the owner is the caller, sudo is not used and launchctl is
# GUARD_LAUNCHCTL; GUARD_WAIT and GUARD_STABLE shorten the waits; a file <folder>/hook/<step> holding signal names sends them to this script at that step.
set -eu
PATH=/usr/bin:/bin:/usr/sbin:/sbin
export PATH

here=$(cd "$(dirname "$0")" && pwd)
base=dev.pronto.cue-guard
labels="$base $base.b"
owner=root:wheel
stop=/
sudo=1
launchctl=/bin/launchctl
root=
cflags=
wait_s=20
stable_s=3
if [ -n "${GUARD_TEST:-}" ]; then
  [ "$(id -u)" != 0 ] || { echo "guard: GUARD_TEST is for tests, not for root" >&2; exit 2; }
  root=$(cd -P "$GUARD_TEST" && pwd -P)
  owner=$(id -un):$(id -gn)
  stop=$root
  sudo=
  launchctl=${GUARD_LAUNCHCTL:?GUARD_TEST needs GUARD_LAUNCHCTL}
  # Test mode builds only a stand-in guard, and takes nothing but its name (GUARD_FIXTURE_NAME: cue-t- and six of 0-9a-f): the flags are made here, so no flag
  # of a caller can build the production guard (the name cue, the user's uid, the limit), which would run as the user and stop real cue runs.
  case ${GUARD_FIXTURE_NAME:-} in
    cue-t-[0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f]) ;;
    *) echo "guard: GUARD_TEST builds only with GUARD_FIXTURE_NAME=cue-t-<six of 0-9a-f>: refusing to build a guard that could be the production one" >&2; exit 2 ;;
  esac
  cflags="-DFIXTURE -DFIXTURE_NAME=\"$GUARD_FIXTURE_NAME\""
  wait_s=${GUARD_WAIT:-20}
  stable_s=${GUARD_STABLE:-3}
fi
bindir=$root/Library/PrivilegedHelperTools
plistdir=$root/Library/LaunchDaemons
state=$root/private/var/db/$base
log=$root/var/log/$base.log
user=${owner%%:*}
group=${owner##*:}
bin_of() { echo "$bindir/$1"; }
plist_of() { echo "$plistdir/$1.plist"; }
other_of() { if [ "$1" = "$base" ]; then echo "$base.b"; else echo "$base"; fi; }

die() { echo "guard: $*" >&2; exit 1; }
as_root() { if [ -n "$sudo" ]; then /usr/bin/sudo "$@" 9>&-; else "$@" 9>&-; fi; }
sha() { shasum -a 256 -- "$1" | cut -d' ' -f1; }
# hook <step>: in a test, the signals the test asked for at this step.
hook() {
  [ -n "$root" ] && [ -f "$root/hook/$1" ] || return 0
  h_sigs=$(cat "$root/hook/$1"); rm -f "$root/hook/$1"
  for h_sig in $h_sigs; do
    case $h_sig in
      append-src) printf x >> "$work/guard" ;;
      append-copy) printf x >> "$p_new" ;;
      pause:*) sleep "${h_sig#pause:}" ;;
      break-launchctl) printf '1\n' > "$root/fake/print-error" ;;
      stop-target) as_root "$launchctl" bootout "system/$target"; sleep 0.3 ;;
      *) kill -s "$h_sig" $$ ;;
    esac
  done
  return 0
}

# owned <path> <Regular File|Directory> <mode>: a file or folder a root-run thing may use: owned by root:wheel,
# exactly that mode (so no setuid, no write for the group or others; a folder may also be sticky), no ACL, and not a link.
owned() {
  got=$(stat -f '%Su:%Sg %Mp%Lp %HT' -- "$1" 2>/dev/null) || die "$1 is not there"
  [ "$got" = "$owner 0$3 $2" ] || { [ "$2" = Directory ] && [ "$got" = "$owner 1$3 $2" ]; } ||
    die "$1 is '$got', not '$owner 0$3 $2': not installing over it"
  [ -z "$(ls -lde -- "$1" | sed -n 2p)" ] || die "$1 has an ACL"
}

# chain <folder>: the folder and every folder above it, up to the top, is owned by root and cannot be written by its
# group or others, so no other user can swap anything under it. Links are resolved first.
chain() {
  d=$(cd -P "$1" 2>/dev/null && pwd -P) || die "$1 is not a folder"
  while :; do
    got=$(stat -f '%Su %Lp %HT' -- "$d") || die "cannot read $d"
    set -- $got
    [ "$3" = Directory ] || die "$d is not a folder"
    [ "$1" = "$user" ] || die "$d is owned by $1, not $user: not installing under it"
    [ $(( 0$2 & 022 )) = 0 ] || die "$d (mode $2) can be written by its group or others"
    if [ "$d" = "$stop" ] || [ "$d" = / ]; then break; fi
    d=${d%/*}
    [ -n "$d" ] || d=/
  done
}

# plistcheck <file> <label>: the plist starts that label's binary by its own path, with no environment, no other program, no other user and
# no folder of its own; its error output goes to the log the guard writes.
plistcheck() {
  plutil -lint "$1" >/dev/null || die "$1 is not a valid plist"
  [ "$(plutil -extract Label raw -- "$1")" = "$2" ] || die "$1: the label is not $2"
  [ "$(plutil -extract ProgramArguments raw -- "$1")" = 1 ] || die "$1: ProgramArguments is not one argument"
  [ "$(plutil -extract ProgramArguments.0 raw -- "$1")" = "$(bin_of "$2" | sed "s|^$root||")" ] || die "$1: it does not start $(bin_of "$2" | sed "s|^$root||")"
  [ "$(plutil -extract StandardErrorPath raw -- "$1")" = "${log#"$root"}" ] || die "$1: its log is not ${log#"$root"}"
  for k in Program EnvironmentVariables UserName GroupName WorkingDirectory RootDirectory WatchPaths QueueDirectories StandardOutPath; do
    ! plutil -extract "$k" raw -- "$1" >/dev/null 2>&1 || die "$1 sets $k"
  done
}
# plist_for <label> <plist of any label> <out>: the same plist under that label, its binary and nothing else changed.
plist_for() {
  cp "$2" "$3"
  plutil -replace Label -string "$1" "$3"
  plutil -replace ProgramArguments -json "[\"$(bin_of "$1" | sed "s|^$root||")\"]" "$3"
}

# The numbers (limits): the limit is compiled in; the others are what the install checks it against.
limitof() { sed -n "s/^$1=\([0-9][0-9]*\)\$/\1/p" "$here/limits" | head -n 1; }
limit=$(limitof limit); others=$(limitof others); overshoot=$(limitof overshoot)
[ -n "$limit" ] && [ -n "$others" ] && [ -n "$overshoot" ] || die "$here/limits has no limit=, others= and overshoot= (whole GiB)"

# The pool's cue memory budget (GiB), as slot.ts reads it (cueMemBudget): CUE_MEM_GB when it is a number above 0, else the same in
# ~/.config/pronto/cue-mem-gb, else half the RAM less CUE_VM_RESERVE_GB (at least 0.1).
ramgib() { if [ -n "${GUARD_MEMSIZE_GIB:-}" ] && [ -n "$root" ]; then echo "$GUARD_MEMSIZE_GIB"; else echo $(( $(sysctl -n hw.memsize) / 1073741824 )); fi; }
poolbudget() {
  file=${PRONTO_CUE_MEM_FILE:-${HOME:-}/.config/pronto/cue-mem-gb}
  from_file=
  [ ! -r "$file" ] || from_file=$(tr -d ' \t\r\n' < "$file" 2>/dev/null || true)
  LC_ALL=C awk -v env="${CUE_MEM_GB:-}" -v file="$from_file" -v ram="$(ramgib)" -v reserve="${CUE_VM_RESERVE_GB:-}" '
    function positive(v) { return v ~ /^[0-9]+(\.[0-9]+)?$/ && v + 0 > 0 }
    BEGIN {
      if (positive(env)) print env + 0
      else if (positive(file)) print file + 0
      else { r = positive(reserve) ? reserve + 0 : 0; m = int(((ram / 2) - r) * 10) / 10; print (m > 0.1 ? m : 0.1) }
    }'
}
# limitcheck: the limit is above the pool's budget and its peak fits the Mac.
limitcheck() {
  pool=$(poolbudget); ram=$(ramgib)
  LC_ALL=C awk -v l="$limit" -v p="$pool" 'BEGIN { exit !(l + 0 > p + 0) }' ||
    die "the limit ($limit GiB, $here/limits) is not above the pool's cue memory budget ($pool GiB: CUE_MEM_GB, else ~/.config/pronto/cue-mem-gb, else half the RAM): the guard would stop work the pool admitted"
  [ $(( limit + overshoot )) -le $(( ram - others )) ] ||
    die "the limit ($limit GiB) plus the overshoot ($overshoot GiB) is over what this Mac has left for cue: $ram GiB RAM less $others GiB for everything else = $(( ram - others )) GiB"
}

# versionof <installed binary>: the version it was built as, read from the file and never by running it (root's binary is not run by
# a user script on a guess). The first guard, which did not say its version, is known by its SHA-256 (pinned by its own installer, and its source
# returns 2 on any argument but --audit before it looks at a process); a file that is neither prints nothing and counts as an unknown version.
first_guard=09691c206236634562949b9326c1996fdae17c09e5f3fafa5d49c66fff1bd9df
versionof() {
  [ "$(sha "$1")" != "$first_guard" ] || { echo first; return 0; }
  grep -a -o 'cue-guard-version=[0-9a-f]\{12\}' "$1" 2>/dev/null | head -n 1 | cut -d= -f2 || true
}

# The version is the digest of what is built (the source and the limit), so a changed guard.c or limit is a changed version.
version() { { cat "$here/guard.c"; echo "limit=$limit"; } | shasum -a 256 | cut -c1-12; }

# build: guard.c into a private folder (printed), checked to run and to say its version.
build() {
  v=$(version)
  work=$(mktemp -d "${TMPDIR:-/tmp}/cue-guard.XXXXXX") || die "no temporary folder"
  # shellcheck disable=SC2086
  cc -O2 -Wall -Wextra -Werror -DVERSION="\"$v\"" -DLIMIT_GIB="$limit" $cflags -o "$work/guard" "$here/guard.c" || { rm -rf "$work"; die "the build failed"; }
  cp "$here/$base.plist" "$work/source.plist"
  # One look that kills nothing, as the old installer did.
  out=$("$work/guard" --audit) || { rm -rf "$work"; die "the new guard does not run (--audit)"; }
  case $out in "version=$v "*) ;; *) rm -rf "$work"; die "the new guard says '$out', not version $v" ;; esac
  [ "$("$work/guard" --version)" = "$v" ] || { rm -rf "$work"; die "the new guard's --version is not $v"; }
  printf '%s\n' "$work"
}

# plist_current <label>: the plist installed under that label is the one this checkout builds for it.
plist_current() {
  pcu_tmp=$(mktemp "${TMPDIR:-/tmp}/cue-guard-plist.XXXXXX") || return 1
  plist_for "$1" "$here/$base.plist" "$pcu_tmp"
  pcu_same=0; [ "$(sha "$pcu_tmp")" = "$(sha "$(plist_of "$1")")" ] || pcu_same=1
  rm -f "$pcu_tmp"
  return "$pcu_same"
}

# verify_label <label>: the label's files are what a root-run thing may use.
verify_label() {
  chain "$bindir"; chain "$plistdir"
  owned "$(bin_of "$1")" 'Regular File' 755
  owned "$(plist_of "$1")" 'Regular File' 644
  plistcheck "$(plist_of "$1")" "$1"
}

# status <label>: what launchd says of the job, "<state> <pid> <program>" ("- 0 -" when it holds none).
status() {
  # Only launchctl's "no such service" (exit 113) says the job is not there; any other failure of the read says nothing of it, and callers stop.
  s_rc=0
  s_out=$("$launchctl" print "system/$1" 2>/dev/null) || s_rc=$?
  if [ "$s_rc" = 113 ]; then echo "- 0 -"; return 0; fi
  if [ "$s_rc" != 0 ]; then echo "unreadable 0 -"; return 0; fi
  s_field() { printf '%s\n' "$s_out" | sed -n "s/^[[:space:]]*$1 = //p" | head -n 1; }
  # launchctl says "state = not running" for a job that is loaded and idle: one word.
  echo "$(s_field state | tr ' ' '_') $(s_field pid) $(s_field program)" | awk '{ print ($1 ? $1 : "-"), ($2 ? $2 : 0), ($3 ? $3 : "-") }'
}
loaded() {
  l_s=$(status "$1" | cut -d' ' -f1)
  [ "$l_s" != unreadable ] || die "launchctl could not be read for $1 (not 'no such service'): not touching anything"
  [ "$l_s" != - ]
}
# is_running <label>: launchd holds it, runs it as a live process of that label's binary.
is_running() {
  read -r ir_state ir_pid ir_prog <<EOF
$(status "$1")
EOF
  [ "$ir_state" != unreadable ] || die "launchctl could not be read for $1 (not 'no such service'): not touching anything"
  [ "$ir_state" = running ] && [ "$ir_pid" != 0 ] && [ "$ir_prog" = "$(bin_of "$1")" ] && ps -p "$ir_pid" >/dev/null 2>&1
}
# proved <label>: waits for the job to run, then for that same process to stay alive for $stable_s seconds, longer than the
# ThrottleInterval (2 s) after which launchd would start a guard that died; prints its pid. A process that died and came back is not proved.
proved() {
  pv_tries=$(( wait_s * 4 )); pv_pid=
  while [ "$pv_tries" -gt 0 ] && [ -z "$pv_pid" ]; do
    if is_running "$1"; then pv_pid=$(status "$1" | cut -d' ' -f2); else pv_tries=$(( pv_tries - 1 )); sleep 0.25; fi
  done
  [ -n "$pv_pid" ] || return 1
  pv_n=$(( stable_s * 4 ))
  while [ "$pv_n" -gt 0 ]; do
    is_running "$1" && [ "$(status "$1" | cut -d' ' -f2)" = "$pv_pid" ] || return 1
    pv_n=$(( pv_n - 1 )); sleep 0.25
  done
  echo "$pv_pid"
}

# started <pid> <version> <epoch> [tries] [all]: the log says that process started that version at or after that time. It looks at the last
# 50 lines, which a start just made is in; with `all` at the whole log, which a guard that has run for long is in, however many stops came after it.
started() {
  tries=${4:-$(( wait_s * 2 ))}
  while [ "$tries" -gt 0 ]; do
    if [ -r "$log" ] && { if [ "${5:-}" = all ]; then cat "$log"; else tail -n 50 "$log"; fi; } | awk -v pid="$1" -v v="$2" -v since="$3" '
      { t = 0; for (i = 1; i <= NF; i++) if ($i ~ /^t=/) t = substr($i, 3) + 0 }
      t >= since && index($0, " started version=" v " pid=" pid " ") { found = 1 }
      END { exit !found }'; then return 0; fi
    tries=$(( tries - 1 )); sleep 0.25
  done
  return 1
}

# put <source> <name> <mode> <folder> <sha256 it must have>: a root-owned copy beside the target, checked against the digest (the one the
# install printed for the owner), then renamed into place, so the daemon never starts from half a file.
put() {
  [ "$(sha "$1")" = "$5" ] || die "$1 is not what was checked (sha256 $5): not copying it"
  p_new=$4/.$2.new
  as_root /usr/bin/install -o "$user" -g "$group" -m "$3" "$1" "$p_new" || return 1
  hook copy
  [ "$(sha "$p_new")" = "$5" ] || { as_root /bin/rm -f "$p_new"; die "the copy of $2 is not sha256 $5"; }
  owned "$p_new" 'Regular File' "$3"
  as_root /bin/mv -f "$p_new" "$4/$2"
}

# retire <label>: stops the job and removes its files. Never the current guard's: callers pass the other label.
retire() {
  if [ -f "$state/current" ] && [ "$(cat "$state/current" 2>/dev/null)" = "$1" ]; then
    echo "guard: $1 is the current guard: not removing it" >&2
    return 1
  fi
  as_root "$launchctl" bootout "system/$1" 2>/dev/null || true
  rt_n=20
  while [ "$rt_n" -gt 0 ] && loaded "$1"; do rt_n=$(( rt_n - 1 )); sleep 0.25; done
  # A job that would not stop keeps its files: removing them would leave a loaded job with nothing to run or to put back. The result is the delete's.
  ! loaded "$1" || return 1
  as_root /bin/rm -f "$(bin_of "$1")" "$(plist_of "$1")"
}
# load_label <label>: bootstraps the job; bootout of an earlier one returns before it is gone, so it is asked again until it takes.
load_label() {
  l_n=0
  until as_root "$launchctl" bootstrap system "$(plist_of "$1")"; do l_n=$(( l_n + 1 )); [ "$l_n" -lt 10 ] || return 1; sleep 0.5; done
}

# current_label: the guard known good: the one the state folder names, or, before any install, the first guard under the base label.
current_label() {
  if [ -e "$state/current" ]; then
    owned "$state/current" 'Regular File' 644
    cl=$(cat "$state/current")
    case $cl in "$base"|"$base.b") ;; *) die "$state/current names '$cl', not a guard label" ;; esac
    # A label with no files and no job is no guard (an install that did not finish, or files removed by hand): the record is stale.
    if [ -e "$(bin_of "$cl")" ] || [ -e "$(plist_of "$cl")" ] || loaded "$cl"; then echo "$cl"; fi
    return 0
  fi
  # Before any install: the first guard, if it runs. Files that do not run are debris, not a guard.
  if [ -e "$(bin_of "$base")" ] && [ -e "$(plist_of "$base")" ] && is_running "$base"; then echo "$base"; fi
}

# previous_check: what `install` kept is there and as root-owned as it must be; dies, saying what is wrong, when it is not.
previous_check() {
  chain "$state/previous"; owned "$state" Directory 755; owned "$state/previous" Directory 755
  owned "$state/previous/guard" 'Regular File' 755
  owned "$state/previous/plist" 'Regular File' 644
  pc_label=$(plutil -extract Label raw -- "$state/previous/plist" 2>/dev/null || true)
  case $pc_label in "$base"|"$base.b") ;; *) die "$state/previous/plist has the label '$pc_label'" ;; esac
  plistcheck "$state/previous/plist" "$pc_label"
}

# recover_hint <label that is loaded>: how to go on when nothing is touched. Whether the guard under that label is kept or stopped depends on whether it can be kept:
# one that runs with both its files is the guard there is (it may be the only one), so it is not stopped: the record is made to name it, and the install that
# follows keeps it running until its replacement has proved itself. One that runs without both files cannot be kept (it could not be copied aside, or put back),
# and one that does not run is idle or not a guard: those are stopped first.
recover_hint() {
  rh_other=
  if [ -f "$state/current" ]; then
    rh_cur=$(cat "$state/current" 2>/dev/null || true)
    case $rh_cur in "$base"|"$base.b") [ "$rh_cur" = "$1" ] || { [ -e "$(bin_of "$rh_cur")" ] && [ -e "$(plist_of "$rh_cur")" ]; } || rh_other=$rh_cur ;; esac
  fi
  rh_rec=
  [ -z "$rh_other" ] || rh_rec=" and remove the record of $rh_other (sudo rm -f $state/current)"
  if ! is_running "$1"; then
    # Loaded, and not running its own binary: idle, or a process of another program under the label. A guard that died a moment ago looks idle until
    # launchd starts it again (ThrottleInterval, 2 s), so look again before stopping it. Whether another label runs is not known here.
    echo "$1 is loaded and is not running its own binary (idle, or another program; a guard launchd is about to restart looks the same for 2 seconds, so check again first): then stop it (sudo launchctl bootout system/$1)$rh_rec, and run: bin/pronto-machine guard install"
  elif [ ! -e "$(bin_of "$1")" ] || [ ! -e "$(plist_of "$1")" ]; then
    echo "$1 runs, but its binary or its plist is missing, so it cannot be kept: stop it (sudo launchctl bootout system/$1; no guard runs until the next step)$rh_rec, then run: bin/pronto-machine guard install"
  elif [ "$1" = "$base" ]; then
    echo "$1 may be the only guard there is: do not stop it. Remove the record of the other one (sudo rm -f $state/current), then run: bin/pronto-machine guard install, which keeps $1 running until its replacement has proved itself"
  else
    echo "$1 may be the only guard there is: do not stop it. Record it as the current one (sudo /usr/bin/install -d -o $user -g $group -m 755 $state && echo $1 | sudo tee $state/current >/dev/null && sudo chmod 644 $state/current), then run: bin/pronto-machine guard install, which keeps $1 running until its replacement has proved itself"
  fi
}

# settle: the other label than the current one is the leftover of an install that did not finish: stopped and removed first, while the
# current guard runs. When the current guard does not run, nothing is touched.
settle() {
  cur=$(current_label)
  for st_l in $labels; do
    [ "$st_l" != "$cur" ] || continue
    if loaded "$st_l" || [ -e "$(bin_of "$st_l")" ] || [ -e "$(plist_of "$st_l")" ]; then
      if [ -z "$cur" ]; then
        # No guard is recorded: files without a job are what an install killed on a Mac with no guard left behind; a job is not touched.
        ! loaded "$st_l" || die "$st_l is loaded and no guard is recorded as current: not touching it. To go on: $(recover_hint "$st_l")"
        echo "guard: removing the files of $st_l, left by an install that did not finish"
        retire "$st_l" || die "$st_l could not be stopped or removed"
        continue
      fi
      # The current guard is down. Leftover files with no job are what an install killed on the way left: they are removed, and the install that
      # follows is what repairs. A leftover that runs is not touched, since it may be the only guard there is.
      if ! is_running "$cur" && loaded "$st_l"; then
        die "the current guard ($cur) does not run and $st_l is loaded: not touching either. To go on: $(recover_hint "$st_l"); see $log"
      fi
      echo "guard: removing $st_l, left over by an install that did not finish"
      retire "$st_l" || die "$st_l could not be stopped or removed"
    fi
  done
  cur=$(current_label)
  # A `current` that names a guard with no files and no job is stale: removed, so that nothing later takes a label for a guard that never proved itself.
  if [ -z "$cur" ] && [ -e "$state/current" ]; then as_root /bin/rm -f "$state/current"; fi
  # The old guard that an install staged in previous/ as a pair (guard.next, plist.next) is kept if the install recorded its new guard as current before
  # it died (the staged plist is of another label than the current one's), and dropped if it did not (it is the current guard's own copy). Whichever
  # of the two is left is handled, and each by itself.
  if [ -n "$cur" ] && { [ -e "$state/previous/guard.next" ] || [ -e "$state/previous/plist.next" ]; }; then
    if [ -e "$state/previous/plist.next" ]; then
      [ "$(plutil -extract Label raw -- "$state/previous/plist.next" 2>/dev/null || true)" != "$cur" ] && st_kept=1 || st_kept=0
    else
      [ "$(sha "$state/previous/guard.next")" != "$(sha "$(bin_of "$cur")")" ] && st_kept=1 || st_kept=0
    fi
    for st_f in guard plist; do
      [ -e "$state/previous/$st_f.next" ] || continue
      if [ "$st_kept" = 1 ]; then as_root /bin/mv -f "$state/previous/$st_f.next" "$state/previous/$st_f"; else as_root /bin/rm -f "$state/previous/$st_f.next"; fi
    done
  fi
  target=$base
  [ -z "$cur" ] || target=$(other_of "$cur")
}

# activate <binary> <sha256> <plist> <sha256> <version or empty>: the files under the target label, loaded, and proved running. One condition, whose failure reaches the rollback.
activate() {
  put "$1" "$target" 755 "$bindir" "$2" || return 1
  hook put-bin
  put "$3" "$target.plist" 644 "$plistdir" "$4" || return 1
  hook put-plist
  verify_label "$target" || return 1
  load_label "$target" || return 1
  hook bootstrap
  act_pid=$(proved "$target") || return 1
  if [ -n "$5" ]; then started "$act_pid" "$5" "$since" || return 1; fi
  hook proved
  [ "$(sha "$(bin_of "$target")")" = "$2" ]
}
# promote: the target proved itself: the guard it replaces is kept, the target is recorded as current, then the old one stops. A signal from the
# recording on finds nothing to roll back.
promote() {
  # Signals wait from here: the old guard is kept, the new one recorded and the old one stopped as one piece, or the rollback runs on a guard already recorded.
  trap '' INT TERM HUP
  # The new guard must still run, the same process, before anything of the old is touched.
  is_running "$target" && [ "$(status "$target" | cut -d' ' -f2)" = "$act_pid" ] || { echo "guard: the new guard is not running any more" >&2; return 1; }
  # The guard it replaces is staged under another name, so that what a restore goes back to is only replaced once the new one is recorded.
  if [ -n "$cur" ]; then
    put "$work/old.guard" guard.next 755 "$state/previous" "$old_sha" || return 1
    put "$work/old.plist" plist.next 644 "$state/previous" "$old_plist_sha" || return 1
  fi
  hook previous
  printf '%s\n' "$target" > "$work/current"
  put "$work/current" current 644 "$state" "$(sha "$work/current")" || return 1
  hook recorded
  swapping=0
  if [ -n "$cur" ]; then
    as_root /bin/mv -f "$state/previous/guard.next" "$state/previous/guard" || echo "guard: could not keep the old guard in previous/" >&2
    as_root /bin/mv -f "$state/previous/plist.next" "$state/previous/plist" || echo "guard: could not keep the old plist in previous/" >&2
  fi
  hook current
  if [ -n "$cur" ]; then
    hook retire-old
    if ! is_running "$target"; then
      echo "guard: the new guard stopped running: the old one ($cur) is left running and is the current guard again" >&2
      printf '%s\n' "$cur" > "$work/current.back"
      put "$work/current.back" current 644 "$state" "$(sha "$work/current.back")" || true
      trap 'exit 130' INT; trap 'exit 143' TERM HUP
      return 1
    fi
    retire "$cur" || echo "guard: the old guard ($cur) could not be stopped or removed; the next install removes it" >&2
  fi
  trap 'exit 130' INT; trap 'exit 143' TERM HUP
  return 0
}

# rollback: the new guard comes out; the current one was never stopped. Signals are ignored while it runs, so a second one cannot cut it short.
rollback() {
  swapping=0
  set +e
  hook rollback
  # A signal between the recording of `current` and the end of the promotion finds the target already the current guard: it stays.
  if [ -f "$state/current" ] && [ "$(cat "$state/current" 2>/dev/null)" = "$target" ]; then
    echo "guard: the new guard ($target) was already recorded as current: keeping it; the next install or restore removes the old one" >&2
    return 0
  fi
  if retire "$target"; then
    if [ -z "$cur" ]; then echo "guard: the new guard is removed and nothing was installed before it; see $log" >&2
    elif is_running "$cur"; then echo "guard: the new guard is removed; the old one ($cur) keeps running; see $log" >&2
    else echo "guard: the new guard is removed; the old one ($cur) is not running either: no guard is running; run bin/pronto-machine guard install again; see $log" >&2; fi
  else
    echo "guard: the new guard ($target) could not be stopped or removed: it is still there${cur:+ beside the old one}; the next install or restore removes it; see $log" >&2
  fi
}
work=
swapping=0
finish() {
  rc=$?
  trap '' INT TERM HUP
  trap - EXIT
  set +e
  if [ "$swapping" = 1 ]; then
    echo "guard: the install stopped before the new guard was proved; taking it out" >&2
    ( rollback ) || true
    swapping=0
    [ "$rc" != 0 ] || rc=1
  fi
  [ -z "$work" ] || rm -rf "$work"
  [ -z "$sudo" ] || /usr/bin/sudo -k
  exit "$rc"
}

cmd=${1:-}
case $cmd in
  build) build; exit 0 ;;
  limits)
    echo "pool budget $(poolbudget) GiB; guard limit $limit GiB; peak at 3.5 GiB/s per cue $(( limit + overshoot )) GiB; ceiling $(( $(ramgib) - others )) GiB ($(ramgib) GiB RAM less $others)"
    limitcheck; exit 0 ;;
  check)
    cur=$(current_label)
    [ -n "$cur" ] || { echo "guard: not installed"; exit 3; }
    verify_label "$cur"
    v=$(version)
    is_running "$cur" || { echo "guard: installed ($cur), not running"; exit 1; }
    now=$(versionof "$(bin_of "$cur")")
    [ "$now" = "$v" ] || { echo "guard: installed ${now:-an unknown version}, this checkout is $v"; exit 1; }
    plist_current "$cur" || { echo "guard: the plist installed under $cur is not the one this checkout builds"; exit 1; }
    pid=$(status "$cur" | cut -d' ' -f2)
    started "$pid" "$v" 0 1 all || { echo "guard: the running process (pid $pid) has not said it runs $v"; exit 1; }
    for l in $labels; do
      [ "$l" = "$cur" ] || ! { loaded "$l" || [ -e "$(bin_of "$l")" ] || [ -e "$(plist_of "$l")" ]; } || { echo "guard: current ($v, pid $pid), and $l is left over by an install that did not finish"; exit 1; }
    done
    echo "guard: current ($v, $cur, pid $pid)"
    exit 0 ;;
  install|restore) ;;
  *) echo "usage: pronto-machine guard install|restore|check|limits|build" >&2; exit 2 ;;
esac

[ "$(id -u)" != 0 ] || die "run as the owner, without sudo (it asks for sudo itself)"
# One install or restore at a time, by a lock this script holds itself: an exclusive flock on a file in a folder only the owner can write, taken on
# descriptor 9 (perl: macOS's lockf takes a path and runs a command, which would leave the work in a process a TERM to this one does not stop). The lock
# belongs to the open file, so the kernel releases it whenever this script ends, however it ends; the commands this script runs get descriptor 9 closed.
# A second run is refused at once, before it has changed anything: it would settle on the same label as the first and its rollback would take out the guard the first proved.
lockdir=${HOME:?HOME is not set}/.cache/pronto/cue-guard
mkdir -p "$lockdir" && chmod 700 "$lockdir" || die "cannot make $lockdir"
[ "$(stat -f %u "$lockdir")" = "$(id -u)" ] || die "$lockdir is not the owner's"
exec 9>>"$lockdir/cue-guard-install.lock"
lock_rc=0
/usr/bin/perl -MFcntl=:flock -e 'open(F, "<&=9") or exit 1; flock(F, LOCK_EX | LOCK_NB) or exit 75' || lock_rc=$?
[ "$lock_rc" != 75 ] || die "another install or restore is running: not starting a second one"
[ "$lock_rc" = 0 ] || die "could not take the install lock"
[ "$cmd" != install ] || limitcheck
# `sudo -v` alone does not keep the password for the steps after it; -k first, then -v, asks once and caches it.
if [ -n "$sudo" ]; then /usr/bin/sudo -k; /usr/bin/sudo -v; fi
trap finish EXIT
trap 'exit 130' INT
trap 'exit 143' TERM HUP

if [ "$cmd" = install ]; then
  work=$(build)
  v=$(version)
  src_bin=$work/guard; src_bin_sha=$(sha "$src_bin"); version_wanted=$v
else
  work=$(mktemp -d "${TMPDIR:-/tmp}/cue-guard.XXXXXX") || die "no temporary folder"
fi
chain "$bindir"; chain "$plistdir"; chain "${state%/*}"
settle
if [ "$cmd" = restore ]; then
  # After settle: it may have finished the staging of an interrupted run, which fills or replaces previous/.
  [ -e "$state/previous/guard" ] || die "nothing to go back to: $state/previous has no guard (install keeps one)"
  previous_check
  src_bin=$state/previous/guard; src_bin_sha=$(sha "$src_bin")
  version_wanted=$(versionof "$src_bin"); [ "$version_wanted" != first ] || version_wanted=
fi

if [ "$cmd" = install ] && [ -n "$cur" ]; then
  verify_label "$cur"
  if [ "$(versionof "$(bin_of "$cur")")" = "$v" ] && [ "$(sha "$(bin_of "$cur")")" = "$src_bin_sha" ] && plist_current "$cur" && is_running "$cur" &&
     started "$(status "$cur" | cut -d' ' -f2)" "$v" 0 1 all; then
    echo "guard: $v is already installed and running ($cur)"; exit 0
  fi
fi

# The plist of the target label, from this checkout's (install) or from the one kept (restore).
if [ "$cmd" = install ]; then plist_src=$work/source.plist; else plist_src=$state/previous/plist; fi
plist_for "$target" "$plist_src" "$work/plist"
plistcheck "$work/plist" "$target"
plist_sha=$(sha "$work/plist")
echo "guard: $cmd $(if [ -n "$version_wanted" ]; then echo "$version_wanted"; else echo "the first guard"; fi) as $target: guard sha256 $src_bin_sha, plist sha256 $plist_sha"

# What stands there now is copied aside (to be kept once the new guard has proved itself).
if [ -n "$cur" ]; then
  verify_label "$cur"
  cp "$(bin_of "$cur")" "$work/old.guard"; cp "$(plist_of "$cur")" "$work/old.plist"
  old_sha=$(sha "$work/old.guard"); old_plist_sha=$(sha "$work/old.plist")
  [ "$old_sha" = "$(sha "$(bin_of "$cur")")" ] || die "the copy of the current guard differs"
fi
as_root /usr/bin/install -d -o "$user" -g "$group" -m 755 "$state" "$state/previous"
owned "$state" Directory 755; owned "$state/previous" Directory 755
hook settled

since=$(date +%s)
swapping=1
if activate "$src_bin" "$src_bin_sha" "$work/plist" "$plist_sha" "$version_wanted" && promote; then
  swapping=0
  echo "guard: ${version_wanted:-the first guard} is running as $target (pid $act_pid)"
  [ -z "$cur" ] || echo "guard: the guard it replaces is kept in $state/previous; go back with: bin/pronto-machine guard restore"
  exit 0
fi
if [ "$swapping" = 1 ]; then
  echo "guard: the new guard did not prove itself" >&2
  ( rollback ) || true
  swapping=0
else
  echo "guard: the new guard runs; the install could not finish tidying up (see above)" >&2
fi
exit 1
