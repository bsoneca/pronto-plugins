#!/bin/bash
# The pool's runner (pronto-plugins fleet/README.md): one job, then the container ends and launch.ts starts the
# next. The just-in-time registration arrives in RUNNER_JITCONFIG and goes to the runner in its environment
# (ACTIONS_RUNNER_INPUT_JITCONFIG), never in an argument a host's ps would show.
set -eu
export ACTIONS_RUNNER_INPUT_JITCONFIG="${RUNNER_JITCONFIG:?set RUNNER_JITCONFIG to a just-in-time runner config}"
unset RUNNER_JITCONFIG
exec /opt/runner/run.sh
