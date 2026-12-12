#!/usr/bin/env bash
# Runs a command that may make mise download a tool, and runs it again, up to four times, when it
# failed because a downloaded archive did not match its checksum.
#
# On GitHub's hosted runners github.com's release downloads now and then answer with HTTP status 618,
# which mise 2026.8.11 took for a success: it kept the reply's body as the archive, so its checksum
# differed on every try and the install failed with "Checksum mismatch for file ...". The next download
# was usually fine. The pins now carry mise 2026.12.0, whose handling of that status was not checked; the
# retry stays, and costs nothing when no download mismatches. The checksum stays checked: a wrong pin, or an archive that is wrong every time,
# fails all four tries and so fails the step. Any other failure ends at once. (The workflows' own
# curl downloads get the same 618, as curl error 22, and retry it with curl --retry-all-errors.)
#
# usage: retry-mise.sh <command> [args...]
set -uo pipefail

attempts=4
pause=${RETRY_MISE_PAUSE:-5}
[[ $pause =~ ^[0-9]+$ ]] || pause=5
base="$HOME/.local/share/mise"
log=$(mktemp)
trap 'rm -f "$log"' EXIT

for n in $(seq 1 "$attempts"); do
  "$@" 2>&1 | tee "$log"
  rc=${PIPESTATUS[0]}
  [ "$rc" -eq 0 ] && exit 0
  mismatches=$(sed -E 's/\x1b\[[0-9;]*m//g' "$log" | grep -o 'Checksum mismatch for file [^ ]*' | sed -E 's/^Checksum mismatch for file //; s/:$//' | sort -u)
  [ -n "$mismatches" ] || exit "$rc"
  [ "$n" -lt "$attempts" ] || { echo "retry-mise: all $attempts attempts failed a download checksum" >&2; exit "$rc"; }
  echo "retry-mise: attempt $n of $attempts failed a download checksum; clearing it and trying again" >&2
  while IFS= read -r f; do
    f="${f/#\~/$HOME}"
    case "$f" in
      *..*) ;;
      "$base"/downloads/*/*/*)
        rel=$(dirname "${f#"$base"/downloads/}")
        rm -rf -- "$base/downloads/$rel" "$base/installs/$rel"
        ;;
    esac
  done <<< "$mismatches"
  sleep $((n * pause))
done
