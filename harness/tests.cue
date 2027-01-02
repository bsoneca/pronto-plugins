package harness

import "strings"
import "list"

_plain: #Host
_scen:  #Host & {scenarios: true}

// Every app gets the unit harness; one that runs scenarios gets their runner, schema, selector and helpers too.
plain: [for p, _ in _plain.files {p}] & [".say.cue", "tests/slot.ts", "tests/unit.ts", "tests/impact.js", "tests/unit/impact.js", "tests/unit/select.js", "tests/unit/shadow.js", "tests/unit/shadow.json", "tests/unit/schema.cue", "tests/browser.ts", "tests/lint.ts", "tests/gate/upgrade-from-released.ts"]
withScenarios: [for p, _ in _scen.files {p}] & list.Concat([plain, ["tests/scenarios/impact.js", "tests/unit/pick.ts", "tests/scenarios.ts", "tests/scenarios/schema.cue", "tests/scenarios/select.ts", "tests/scenarios/early.ts", "tests/scenarios/gate.ts", "tests/scenarios/flakes.ts", "tests/scenarios/pageerrors.ts", "tests/scenarios/verdict.ts", "tests/scenarios/load.ts", "tests/scenarios/gap.ts", "tests/scenarios/gpu.ts", "tests/scenarios/session.ts", "tests/scenarios/blocked.ts", "tests/scenarios/answer.ts", "tests/scenarios/redirect.ts", "tests/scenarios/stack.ts", "tests/scenarios/migrations.ts", "tests/slow.ts"]])

// Each is regenerated, never seeded: an app never makes them its own.
neverSeeded: [for _, f in _scen.files if f.seed {f}] & []

// Written as files/ holds them: no header in front.
noHeader: strings.HasPrefix(_plain.files["tests/unit.ts"].text, "// The unit cases") & true
