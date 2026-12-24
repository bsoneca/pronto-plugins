#!/bin/sh
set -eu
case "$*" in
  '-d /tmp/'*) exec /opt/homebrew/bin/gmktemp -d --tmpdir="$TMPDIR" "${2##*/}" ;;
  *) exec /opt/homebrew/bin/gmktemp "$@" ;;
esac
