#!/bin/bash
cache_key() {
  cat "$1" "${1%.json}"{,-runtime}.lock evolution/{gate,materialize,prepare}.sh | shasum -a 256 | cut -d' ' -f1
}

# slot.ts owns the queue ticket and the entire child tree. Only clean up
# after it has returned both, including when the shell's wait is interrupted.
cancel_slot() {
  trap '' INT TERM HUP
  kill -TERM "$slot_pid" 2>/dev/null || :
  wait "$slot_pid" || :
  exit "$1"
}

run_slot() {
  local slot_pid status=0
  "$@" &
  slot_pid=$!
  trap 'cancel_slot 130' INT
  trap 'cancel_slot 143' TERM
  trap 'cancel_slot 129' HUP
  wait "$slot_pid" || status=$?
  trap - INT TERM HUP
  return "$status"
}

check_rules() {
  local spec=$1 log=$2 dir=$3
  jq -er '.rules | to_entries[] | .key as $verb | .value[] | "\($verb) \(.)"' "$spec" | LC_ALL=C sort > "$dir/expected"
  # Sayt prints no tick for its builtin. Its invocation and the successful
  # Bayt fingerprint together establish completion after a zero exit.
  awk '
    /^✓ (generate|lint|test) / {print $2, $3}
    /\/\.\/test\.nu/ {builtin=1}
    /bayt:test:default.*bayt fingerprint/ && builtin {print "test builtin"}
  ' "$log" | LC_ALL=C sort -u > "$dir/observed"
  diff -u "$dir/expected" "$dir/observed"
}
