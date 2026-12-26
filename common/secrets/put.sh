#!/bin/sh
# put.nu, beside this file, for a shell script: one value, from stdin, into a SOPS file's Secret, byte
# for byte (PRONTO-155). nu is the one on the PATH, else the one mise keeps for sayt.
#
#   <command> | sh <this folder>/put.sh <file> <secret> <key>
set -eu
nu=$(command -v nu || ls -d "$HOME"/.local/share/mise/installs/github-nushell-nushell/*/nu 2>/dev/null | sort | tail -n 1)
[ -n "$nu" ] || { echo "put.sh: no nu on the PATH or in mise's installs" >&2; exit 1; }
exec "$nu" "$(cd "$(dirname "$0")" && pwd)/put.nu" "$@"
