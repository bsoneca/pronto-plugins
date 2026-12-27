#!/bin/bash
# The macOS account that proposed patches run as. It has no password, no login
# shell, no admin rights and no data, and only its owner may run commands as it.
#   account.sh plan          print what create would change; changes nothing
#   sudo account.sh create   make the account, its folder and its sudo rule
#   account.sh check         test the account from the owner's side; no admin
#   sudo account.sh remove   undo create
set -euo pipefail
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
umask 022

NAME=_pronto_evolution
REAL='Pronto Evolution patches'
HOME_DIR=/private/var/pronto-evolution
RULE=/etc/sudoers.d/pronto-evolution

die() { echo "account: $*" >&2; exit 1; }
has() { dscl . -read "/$1/$NAME" RecordName >/dev/null 2>&1; }
exists() { [ -e "$1" ] || [ -L "$1" ]; }
ours() { dscl . -read "/$1/$NAME" RealName 2>/dev/null | grep -qF "$REAL"; }
# Real or effective id: a setuid program keeps the real one. A failed read is no empty list.
pids() {
  local rows
  rows=$(ps -axo uid=,ruid=,pid=) && [ -n "$rows" ] || return 1
  awk -v uid="$1" '$1 == uid || $2 == uid { print $3 }' <<<"$rows"
}

# Ends every process of the account's own id, by pid, as root or as the account
# ("$2..."). A process may start another as it dies, so it looks again.
end_all() {
  local uid=$1 _ found
  shift
  [ "$uid" -ge 350 ] && [ "$uid" -lt 390 ] || die "unexpected id for $NAME"
  for _ in 1 2 3 4 5 6 7 8 9 10; do
    found=$(pids "$uid") || return 1
    [ -n "$found" ] || return 0
    # shellcheck disable=SC2086 # one word a pid
    "$@" /bin/kill -KILL $found 2>/dev/null || true
    sleep 0.2
  done
  found=$(pids "$uid") && [ -z "$found" ]
}

planned=''
status=0
rule_tmp=''
run() {
  if [ -n "$planned" ]; then printf '  '; printf '%q ' "$@"; echo; else "$@"; fi
}

# The rule gives the owner nothing but this account, and gives the account nothing.
rule() { printf '%s ALL=(%s) NOPASSWD: ALL\n' "$1" "$NAME"; }

owner_name() {
  local owner=$1
  [[ $owner =~ ^[a-z_][a-z0-9_-]*$ ]] || die "unsupported owner name"
  [ "$(id -u "$owner")" -ge 501 ] || die "the owner must be an ordinary user"
  echo "$owner"
}

# The lowest id that no user, group or process has, below the ordinary users.
free_id() {
  local id users groups running used
  users=$(dscl . -list /Users UniqueID) && [ -n "$users" ] || die "cannot list the users"
  groups=$(dscl . -list /Groups PrimaryGroupID) && [ -n "$groups" ] || die "cannot list the groups"
  running=$(ps -axo uid=,ruid=) && [ -n "$running" ] || die "cannot list the processes"
  used=$(printf '%s\n' "$users" "$groups" | awk '{ print $NF }'; tr -s ' ' '\n' <<<"$running")
  for ((id = 350; id < 390; id++)); do
    grep -qx "$id" <<<"$used" || { echo "$id"; return; }
  done
  die "no free id from 350 to 389"
}

undo() {
  # The rule goes first, so nothing new starts as the account.
  rm -f "$RULE" "$RULE.new" ${rule_tmp:+"$rule_tmp"}
  local uid
  if has Users; then
    # A user that create did not finish may have no id yet, and so no processes.
    uid=$(dscl . -read "/Users/$NAME" UniqueID 2>/dev/null | awk '{ print $2 }')
    # macOS restarts its own helpers for a user until that user's domain is gone.
    if [[ $uid =~ ^[0-9]+$ ]]; then launchctl bootout "user/$uid" 2>/dev/null || true; end_all "$uid" /usr/bin/env || die "processes of $NAME are still running; run remove again"; fi
    dscl . -delete "/Users/$NAME" || true
    ! has Users || die "macOS refused to delete the user: give this terminal Full Disk Access, then run remove again"
  fi
  if has Groups; then
    dscl . -delete "/Groups/$NAME" || true
    ! has Groups || die "macOS refused to delete the group: give this terminal Full Disk Access, then run remove again"
  fi
  # -x stays on this volume; rm never follows a link it finds.
  if [ -d "$HOME_DIR" ] && [ ! -L "$HOME_DIR" ]; then rm -rfx "$HOME_DIR"; fi
}

create() {
  local owner=$1 id
  if has Users || has Groups || exists "$HOME_DIR" || exists "$RULE"; then
    die "$NAME, its folder or its rule already exists; run check, or remove first"
  fi
  id=$(free_id)
  if [ -z "$planned" ]; then
    # From here a failure takes back what was made, and nothing interrupts that.
    trap 'status=$?; trap - EXIT; trap "" INT TERM HUP; echo "account: failed, undoing" >&2 || true; undo; exit "$status"' EXIT
    trap 'exit 130' INT TERM HUP
    trap '' PIPE
  fi

  run dscl . -create "/Groups/$NAME"
  run dscl . -create "/Groups/$NAME" RealName "$REAL"
  run dscl . -create "/Groups/$NAME" Password '*'
  run dscl . -create "/Groups/$NAME" PrimaryGroupID "$id"
  run dscl . -create "/Users/$NAME"
  run dscl . -create "/Users/$NAME" RealName "$REAL"
  run dscl . -create "/Users/$NAME" Password '*'
  run dscl . -create "/Users/$NAME" IsHidden 1
  run dscl . -create "/Users/$NAME" UserShell /usr/bin/false
  run dscl . -create "/Users/$NAME" NFSHomeDirectory "$HOME_DIR"
  run dscl . -create "/Users/$NAME" PrimaryGroupID "$id"
  run dscl . -create "/Users/$NAME" UniqueID "$id"

  run mkdir -m 700 "$HOME_DIR"
  run chown "$id:$id" "$HOME_DIR"

  if [ -n "$planned" ]; then
    echo "  write $RULE, root:wheel 0440:"
    printf '    '; rule "$owner"
    return
  fi
  rule_tmp=$(mktemp /private/tmp/pronto-evolution-rule.XXXXXX)
  rule "$owner" >"$rule_tmp"
  visudo -cqf "$rule_tmp" || die "the sudo rule does not parse"
  # sudo ignores a name with a dot, so the rule appears whole or not at all.
  install -o root -g wheel -m 0440 "$rule_tmp" "$RULE.new"
  rm -f "$rule_tmp"
  mv "$RULE.new" "$RULE"
  visudo -cq || die "sudo's own check fails with the new rule"
  dscacheutil -flushcache
  sudo -n -u "$owner" /usr/bin/sudo -n -u "$NAME" /usr/bin/true || die "the owner cannot run a command as $NAME"
  trap - EXIT INT TERM HUP PIPE
}

# Reads another process's arguments and environment, as hostile code would.
# shellcheck disable=SC2016 # perl's variables, not the shell's
PROCARGS='my $mib = pack("i3", 1, 49, $ARGV[0]); my $buf = "\0" x 65536; my $len = pack("Q", 65536);
  exit(syscall(202, $mib, 3, $buf, $len, 0, 0) == 0 && unpack("Q", $len) > 0 ? 0 : 1)'

check() {
  local uid me bad=0 groups private left
  has Users || die "$NAME does not exist; run create first"
  uid=$(id -u "$NAME") me=$(id -u)
  [ "$me" -ne 0 ] && [ "$uid" -ne "$me" ] || die "run check as the owner, without sudo"
  as() { sudo -n -u "$NAME" "$@"; }
  ok() { echo "ok    $1"; }
  no() { echo "FAIL  $1"; bad=1; }

  [ "$(cd / && as /usr/bin/id -u)" = "$uid" ] || die "cannot run a command as $NAME"
  cd /
  ok "the owner runs commands as the account"
  groups=" $(id -Gn "$NAME") "
  case $groups in *' admin '* | *' staff '* | *' wheel '*) no "the account is in admin, staff or wheel:$groups" ;; *) ok "the account is not in admin, staff or wheel" ;; esac
  if as /usr/bin/sudo -n /usr/bin/true 2>/dev/null; then no "the account can use sudo"; else ok "the account cannot use sudo"; fi
  if as /bin/ls "$HOME" >/dev/null 2>&1; then no "the account can list the owner's home"; else ok "the account cannot list the owner's home"; fi
  if ls "$HOME_DIR" >/dev/null 2>&1; then no "the owner can list the account's folder"; else ok "the account's folder is private"; fi

  if as /bin/kill -0 $$ 2>/dev/null; then no "the account can signal the owner's processes"; else ok "the account cannot signal the owner's processes"; fi

  # Patches run in a sandbox, which also refuses setuid tools. Outside one, ps
  # shows any account every process's arguments. Each read must first work for
  # the owner, or its failure as the account proves nothing.
  boxed() { as /usr/bin/sandbox-exec -p '(version 1)(allow default)' "$@"; }
  if boxed /usr/bin/true; then ok "a sandbox starts as the account"; else die "a sandbox does not start as the account"; fi
  if ! /usr/bin/perl -e "$PROCARGS" $$ || ! /bin/ps -o args= -p $$ >/dev/null; then die "the process reads do not work here"; fi
  # shellcheck disable=SC2016 # perl's variable, not the shell's
  boxed /usr/bin/perl -e '$ARGV[0] = $$; '"$PROCARGS" || die "the process read does not work as the account"
  if boxed /usr/bin/perl -e "$PROCARGS" $$ || boxed /bin/ps -o args= -p $$ >/dev/null 2>&1; then
    no "a sandboxed process of the account reads the owner's processes"
  else ok "a sandboxed process of the account cannot read the owner's processes"; fi
  # sudo leaves the owner's launchd session in place. hostile-launch.js drops it
  # before a step, and hostile-probe.js checks that before each patch.
  for private in "user/$me" "gui/$me" "user/$uid" system; do
    if boxed /bin/launchctl print "$private" >/dev/null 2>&1; then echo "note  launchd's $private is readable until hostile-launch.js drops the connection"; fi
  done

  # A process in its own session outlives its command. Ending all the account owns stops it.
  # shellcheck disable=SC2016 # perl's variables, not the shell's
  left=$(as /usr/bin/perl -MPOSIX -e '$| = 1; my $pid = fork; if ($pid) { print $pid; exit } POSIX::setsid(); $SIG{TERM} = "IGNORE"; open STDIN, "<", "/dev/null"; open STDOUT, ">", "/dev/null"; open STDERR, ">", "/dev/null"; sleep 60')
  sleep 0.3
  ps -p "$left" >/dev/null || die "the leftover process did not start"
  if end_all "$uid" as && ! ps -p "$left" >/dev/null; then ok "the owner can end everything the account runs"; else no "the owner cannot end a leftover process"; fi
  [ "$bad" -eq 0 ] || die "the account is not fit to run patches"
  echo "OK: the account is separate from its owner"
}

[ "$(uname -s)" = Darwin ] || die "macOS only"
[ $# -eq 1 ] || die "usage: account.sh plan|check, or sudo account.sh create|remove"
case $1 in
  plan)
    planned=1
    owner=$(owner_name "$(id -un)")
    echo "create would run, as root:"
    create "$owner"
    ;;
  create)
    [ "$(id -u)" -eq 0 ] || die "create needs sudo"
    owner=$(owner_name "${SUDO_USER:-}")
    create "$owner"
    echo "OK: made $NAME. Now run, without sudo: $0 check"
    ;;
  check) check ;;
  remove)
    [ "$(id -u)" -eq 0 ] || die "remove needs sudo"
    for kind in Users Groups; do
      if has "$kind" && ! ours "$kind"; then die "$NAME in $kind does not carry this script's name for it. If create was cut off, delete it with: sudo dscl . -delete /$kind/$NAME"; fi
    done
    undo
    echo "OK: removed $NAME, its folder and its rule"
    ;;
  *) die "usage: account.sh plan|check, or sudo account.sh create|remove" ;;
esac
