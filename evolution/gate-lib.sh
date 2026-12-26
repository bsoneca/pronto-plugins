#!/bin/bash
cache_key() {
  cat "$1" "${1%.json}"{,-runtime}.lock evolution/{gate,gate-lib,materialize,prepare,graphs}.sh | shasum -a 256 | cut -d' ' -f1
}

print_log() {
  if [[ -f $1 ]]; then
    cat "$1" >&3
    printf '\n' >&3
    rm "$1"
  fi
}

# slot.ts owns the queue ticket and the entire child tree. Only clean up
# after it has returned both, including when the shell's wait is interrupted.
cancel_slot() {
  if [[ -z $slot_pid ]]; then pending=$1; return; fi
  trap '' INT TERM HUP
  kill -TERM -- "${group_prefix:-}$slot_pid" 2>/dev/null || :
  if [[ ${group_prefix:-} == - ]]; then
    for _ in {1..20}; do
      kill -0 -- "-$slot_pid" 2>/dev/null || break
      sleep 0.1
    done
    if kill -0 -- "-$slot_pid" 2>/dev/null; then kill -KILL -- "-$slot_pid" 2>/dev/null || :; fi
  fi
  wait "$slot_pid" || :
  exit "$1"
}

run_slot() {
  local slot_pid='' pending='' status=0
  trap 'cancel_slot 130' INT
  trap 'cancel_slot 143' TERM
  trap 'cancel_slot 129' HUP
  "$@" 3>&- &
  slot_pid=$!
  if [[ -n $pending ]]; then cancel_slot "$pending"; fi
  wait "$slot_pid" || status=$?
  trap - INT TERM HUP
  return "$status"
}

# Bash job control puts the background job in its own process group. Only
# bootstrap needs this: the scheduler manages its own children.
run_setup() {
  local group_prefix=-
  set -m
  run_slot "$@"
  set +m
}

check_rules() {
  local spec=$1 log=$2 dir=$3
  jq -er '.rules | to_entries[] | .key as $verb | .value[] | "\($verb) \(.)"' "$spec" | LC_ALL=C sort > "$dir/expected" || return 1
  # Sayt prints no tick for its builtin. Its invocation and the successful
  # Bayt fingerprint together establish completion after a zero exit.
  awk '
    /^✓ (generate|lint|test) / {print $2, $3}
    /\/\.\/test\.nu/ {builtin=1}
    /bayt:test:default.*bayt fingerprint/ && builtin {print "test builtin"}
  ' "$log" | LC_ALL=C sort -u > "$dir/observed"
  diff -u "$dir/expected" "$dir/observed"
}
