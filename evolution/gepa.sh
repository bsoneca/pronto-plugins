#!/bin/sh
# The pinned GEPA environment for skill.py, apart from the OpenEvolve one.
#   evolution/gepa.sh install [--offline]   build it from gepa.txt (wheel hash pinned)
#   evolution/gepa.sh check                 run skill.py in it; exit 3 when it is missing
# verify.nu does not run this. --offline reads only uv's cache.
set -eu
root=$(cd "$(dirname "$0")/.." && pwd -P)
env=${PRONTO_EVOLUTION_GEPA_ENV:-$HOME/Library/Caches/pronto-evolution/gepa-0.1.4}
case $env in /*) ;; *) env=$PWD/$env ;; esac
usage() { echo 'usage: evolution/gepa.sh install [--offline]|check' >&2; exit 2; }
[ $# -le 2 ] || usage
case ${1:-} in
  install)
    [ $# -eq 1 ] || [ "${2:-}" = --offline ] || usage
    # --clear lets a failed install be retried. A directory that is not a venv is not removed.
    uv venv --clear ${2:+"$2"} --python 3.12 "$env" || { echo "If $env is an old GEPA environment, delete it and run install again" >&2; exit 1; }
    uv pip install --python "$env/bin/python" --require-hashes --only-binary :all: ${2:+"$2"} -r "$root/evolution/gepa.txt"
    ;;
  check)
    [ $# -eq 1 ] || usage
    if [ ! -x "$env/bin/python" ]; then
      echo "GEPA environment missing at $env: run evolution/gepa.sh install" >&2
      exit 3
    fi
    cd "$root"
    exec ./saytw --script tools.nu mise exec deno@2.5.0 github:cue-lang/cue@0.16.1 -- "$env/bin/python" -B evolution/skill.py
    ;;
  *) usage ;;
esac
