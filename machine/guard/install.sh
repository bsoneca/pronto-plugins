#!/bin/sh
# Builds, installs, checks or restores the cue guard, the root daemon dev.pronto.cue-guard (README.md).
#
#   bin/pronto-machine guard install   build guard.c, keep the installed binary and plist, put the new ones in
#                                      place, check that the new version is the one running; else put the old back
#   bin/pronto-machine guard restore   put the files `install` kept back in place, and check them the same way
#   bin/pronto-machine guard check     whether the installed guard is this checkout's (exit 0 current, 1 stale or
#                                      running another version, 3 not installed); needs no sudo
#   bin/pronto-machine guard build     only the build; prints the folder it made
#   bin/pronto-machine guard limits    the limit, the pool's budget and what this Mac has left; exit 1 when they do not fit
#
# Run as the owner, never with sudo: sudo is asked for here, and only for fixed system commands (install, mv,
# rm, launchctl) on fixed paths. Nothing from this checkout is ever run as root, and the daemon reads and
# runs nothing a user can write: its binary and plist are root:wheel and reached only through folders that
# nobody but root can write to, which `owned` and `chain` check before and after every change.
#
# Test hooks (GUARD_TEST=<folder>, refused for root): every path moves under <folder>, the owner is the caller,
# sudo is not used and launchctl is GUARD_LAUNCHCTL. Nothing else changes.
set -eu
PATH=/usr/bin:/bin:/usr/sbin:/sbin
export PATH

here=$(cd "$(dirname "$0")" && pwd)
label=dev.pronto.cue-guard
owner=root:wheel
stop=/
sudo=1
launchctl=/bin/launchctl
root=
cflags=
if [ -n "${GUARD_TEST:-}" ]; then
  [ "$(id -u)" != 0 ] || { echo "guard: GUARD_TEST is for tests, not for root" >&2; exit 2; }
  root=$(cd -P "$GUARD_TEST" && pwd -P)
  owner=$(id -un):$(id -gn)
  stop=$root
  sudo=
  launchctl=${GUARD_LAUNCHCTL:?GUARD_TEST needs GUARD_LAUNCHCTL}
  cflags=${GUARD_CFLAGS:-}
fi
bindir=$root/Library/PrivilegedHelperTools
plistdir=$root/Library/LaunchDaemons
bin=$bindir/$label
plist=$plistdir/$label.plist
state=$root/private/var/db/$label
log=$root/var/log/$label.log
user=${owner%%:*}
group=${owner##*:}

die() { echo "guard: $*" >&2; exit 1; }
as_root() { if [ -n "$sudo" ]; then /usr/bin/sudo "$@"; else "$@"; fi; }
sha() { shasum -a 256 -- "$1" | cut -d' ' -f1; }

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

# plistcheck <file>: the plist starts $bin by its own path, with no environment, no other program, no other user and
# no folder of its own; its error output goes to the log the guard writes.
plistcheck() {
  plutil -lint "$1" >/dev/null || die "$1 is not a valid plist"
  [ "$(plutil -extract Label raw -- "$1")" = "$label" ] || die "$1: the label is not $label"
  [ "$(plutil -extract ProgramArguments raw -- "$1")" = 1 ] || die "$1: ProgramArguments is not one argument"
  [ "$(plutil -extract ProgramArguments.0 raw -- "$1")" = "${bin#"$root"}" ] || die "$1: it does not start ${bin#"$root"}"
  [ "$(plutil -extract StandardErrorPath raw -- "$1")" = "${log#"$root"}" ] || die "$1: its log is not ${log#"$root"}"
  for k in Program EnvironmentVariables UserName GroupName WorkingDirectory RootDirectory WatchPaths QueueDirectories StandardOutPath; do
    ! plutil -extract "$k" raw -- "$1" >/dev/null 2>&1 || die "$1 sets $k"
  done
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
  from_file=$(tr -d ' \t\r\n' < "$file" 2>/dev/null || true)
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

# The version is the digest of what is built (the source and the limit), so a changed guard.c or limit is a changed version.
version() { { cat "$here/guard.c"; echo "limit=$limit"; } | shasum -a 256 | cut -c1-12; }

verifyfiles() {
  chain "$bindir"; chain "$plistdir"
  owned "$bin" 'Regular File' 755
  owned "$plist" 'Regular File' 644
  plistcheck "$plist"
}

# status: what launchd says of the daemon, "<state> <pid> <program>" ("- 0 -" when it holds none).
status() {
  out=$("$launchctl" print "system/$label" 2>/dev/null) || { echo "- 0 -"; return 0; }
  field() { printf '%s\n' "$out" | sed -n "s/^[[:space:]]*$1 = //p" | head -n 1; }
  echo "$(field state) $(field pid) $(field program)" | awk '{ print ($1 ? $1 : "-"), ($2 ? $2 : 0), ($3 ? $3 : "-") }'
}

# running <seconds> <pid it must not be> : waits for launchd to run a live process of $bin other than that one; prints its pid.
running() {
  tries=$(( $1 * 4 ))
  while [ "$tries" -gt 0 ]; do
    set -- "$2" $(status)
    if [ "$2" = running ] && [ "$3" != 0 ] && [ "$3" != "$1" ] && [ "$4" = "$bin" ] && ps -p "$3" >/dev/null 2>&1; then echo "$3"; return 0; fi
    tries=$(( tries - 1 )); sleep 0.25
  done
  return 1
}

# started <pid> <version> <epoch> [tries]: the log says that process started that version at or after that time.
started() {
  tries=${4:-40}
  while [ "$tries" -gt 0 ]; do
    if [ -r "$log" ] && tail -n 50 "$log" | awk -v pid="$1" -v v="$2" -v since="$3" '
      { t = 0; for (i = 1; i <= NF; i++) if ($i ~ /^t=/) t = substr($i, 3) + 0 }
      t >= since && index($0, " started version=" v " pid=" pid " ") { found = 1 }
      END { exit !found }'; then return 0; fi
    tries=$(( tries - 1 )); sleep 0.25
  done
  return 1
}

# build: guard.c into a private folder (printed), checked to run and to say its version.
build() {
  v=$(version)
  work=$(mktemp -d "${TMPDIR:-/tmp}/cue-guard.XXXXXX") || die "no temporary folder"
  # shellcheck disable=SC2086
  cc -O2 -Wall -Wextra -Werror -DVERSION="\"$v\"" -DLIMIT_GIB="$limit" $cflags -o "$work/guard" "$here/guard.c" || { rm -rf "$work"; die "the build failed"; }
  cp "$here/$label.plist" "$work/$label.plist"
  # One look that kills nothing, as the old installer did.
  out=$("$work/guard" --audit) || { rm -rf "$work"; die "the new guard does not run (--audit)"; }
  case $out in "version=$v "*) ;; *) rm -rf "$work"; die "the new guard says '$out', not version $v" ;; esac
  [ "$("$work/guard" --version)" = "$v" ] || { rm -rf "$work"; die "the new guard's --version is not $v"; }
  printf '%s\n' "$work"
}

# put <source> <name> <mode> <folder>: a root-owned copy beside the target, checked against its source, then
# renamed into place, so the daemon never starts from half a file.
put() {
  new=$4/.$2.new
  as_root /usr/bin/install -o "$user" -g "$group" -m "$3" "$1" "$new"
  [ "$(sha "$new")" = "$(sha "$1")" ] || { as_root /bin/rm -f "$new"; die "the copy of $2 differs from its source"; }
  owned "$new" 'Regular File' "$3"
  as_root /bin/mv -f "$new" "$4/$2"
}

# load <plist changed: 1 or 0>: starts the daemon from the files in place. launchd reads a plist only when it loads the job, so a
# changed plist is booted out and bootstrapped again; otherwise the running process is restarted where it is (kickstart -k).
load() {
  if [ "$(status | cut -d' ' -f1)" = - ]; then as_root "$launchctl" bootstrap system "$plist"
  elif [ "$1" = 1 ]; then
    as_root "$launchctl" bootout "system/$label" || true
    # bootout returns before the job is gone: bootstrap again until it takes.
    n=0
    until as_root "$launchctl" bootstrap system "$plist"; do n=$((n + 1)); [ "$n" -lt 10 ] || return 1; sleep 0.5; done
  else as_root "$launchctl" kickstart -k "system/$label"; fi
}

# restore_previous: the files `install` kept, back in place and running; prints the pid.
restore_previous() {
  chain "$state"; owned "$state" Directory 755; owned "$state/previous" Directory 755
  owned "$state/previous/guard" 'Regular File' 755
  owned "$state/previous/plist" 'Regular File' 644
  plistcheck "$state/previous/plist"
  start=$(date +%s)
  oldpid=$(status | cut -d' ' -f2)
  changed=0; [ "$(sha "$plist")" = "$(sha "$state/previous/plist")" ] || changed=1
  put "$state/previous/guard" "$label" 755 "$bindir"
  put "$state/previous/plist" "$label.plist" 644 "$plistdir"
  verifyfiles
  load "$changed"
  pid=$(running 20 "$oldpid") || return 1
  [ "$(sha "$bin")" = "$(sha "$state/previous/guard")" ] || return 1
  # The first guard did not say its version; one that does is held to it.
  prev=$("$bin" --version 2>/dev/null || true)
  if [ -n "$prev" ]; then started "$pid" "$prev" "$start" || return 1; fi
  echo "$pid"
}

cmd=${1:-}
case $cmd in
  build) build; exit 0 ;;
  limits)
    echo "pool budget $(poolbudget) GiB; guard limit $limit GiB; peak at 3.5 GiB/s per cue $(( limit + overshoot )) GiB; ceiling $(( $(ramgib) - others )) GiB ($(ramgib) GiB RAM less $others)"
    limitcheck; exit 0 ;;
  check)
    [ -e "$bin" ] || { echo "guard: not installed"; exit 3; }
    verifyfiles
    v=$(version)
    set -- $(status)
    [ "$1" = running ] || { echo "guard: installed, not running"; exit 1; }
    now=$("$bin" --version 2>/dev/null || true)
    [ "$now" = "$v" ] || { echo "guard: installed ${now:-the first version}, this checkout is $v"; exit 1; }
    started "$2" "$v" 0 1 || { echo "guard: the running process (pid $2) has not said it runs $v"; exit 1; }
    echo "guard: current ($v, pid $2)"
    exit 0 ;;
  install|restore) ;;
  *) echo "usage: pronto-machine guard install|restore|check|build" >&2; exit 2 ;;
esac

[ "$(id -u)" != 0 ] || die "run as the owner, without sudo (it asks for sudo itself)"
[ "$cmd" != install ] || limitcheck
if [ -n "$sudo" ]; then /usr/bin/sudo -k -v; fi
work=
trap '[ -z "$work" ] || rm -rf "$work"; [ -z "$sudo" ] || /usr/bin/sudo -k' EXIT

if [ "$cmd" = restore ]; then
  [ -e "$state/previous/guard" ] || die "nothing to go back to: $state/previous has no guard (install keeps one)"
  pid=$(restore_previous) || die "the restored guard does not run: see $log, then run restore or install again"
  echo "guard: restored the previous guard (sha256 $(sha "$bin")), running as pid $pid"
  exit 0
fi

work=$(build)
v=$(version)
newsha=$(sha "$work/guard"); newplist=$(sha "$work/$label.plist")
plistcheck "$work/$label.plist"
echo "guard: built $v: guard sha256 $newsha, plist sha256 $newplist"

chain "$bindir"; chain "$plistdir"; chain "${state%/*}"
cur=
if [ -e "$bin" ]; then
  verifyfiles
  cur=$("$bin" --version 2>/dev/null || true)
  if [ "$cur" = "$v" ] && [ "$(sha "$bin")" = "$newsha" ] && [ "$(sha "$plist")" = "$newplist" ]; then
    set -- $(status)
    if [ "$1" = running ] && started "$2" "$v" 0 1; then echo "guard: $v is already installed and running (pid $2)"; exit 0; fi
  fi
fi

# What stands there goes aside, root-owned, before anything changes. Not when it is this very version (installing
# again after a failed start must not replace the old guard with the new one).
if [ -e "$bin" ] && [ "$cur" != "$v" ]; then
  as_root /usr/bin/install -d -o "$user" -g "$group" -m 755 "$state" "$state/previous"
  owned "$state" Directory 755; owned "$state/previous" Directory 755
  put "$bin" guard 755 "$state/previous"
  put "$plist" plist 644 "$state/previous"
  [ "$(sha "$state/previous/guard")" = "$(sha "$bin")" ] || die "the copy of the old guard differs"
  echo "guard: kept the old guard (sha256 $(sha "$bin")) in $state/previous"
  kept=1
else
  kept=
fi

start=$(date +%s)
oldpid=$(status | cut -d' ' -f2)
changed=0; [ ! -e "$plist" ] || [ "$(sha "$plist")" = "$newplist" ] || changed=1
put "$work/guard" "$label" 755 "$bindir"
put "$work/$label.plist" "$label.plist" 644 "$plistdir"
verifyfiles
load "$changed"
if pid=$(running 20 "$oldpid") && started "$pid" "$v" "$start" && [ "$(sha "$bin")" = "$newsha" ]; then
  echo "guard: $v installed and running as pid $pid"
  [ -z "$kept" ] || echo "guard: the old guard is kept in $state/previous; go back with: bin/pronto-machine guard restore"
  exit 0
fi

echo "guard: the guard that runs is not the new one; putting the old one back" >&2
if [ -n "$kept" ]; then
  if pid=$(restore_previous); then die "the old guard is back (pid $pid): the new one did not start or did not say version $v; see $log"; fi
  die "the new guard failed and the old one could not be checked running: run 'bin/pronto-machine guard restore'; see $log"
fi
as_root "$launchctl" bootout "system/$label" 2>/dev/null || true
die "the new guard did not start and there was no old one; $log says why"
