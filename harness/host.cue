// The harness host: the test files every pronto app holds the same (README.md). They are written
// into the app byte for byte as files/ holds them, with no header, so an app's copy, another app's
// and this one compare with cmp. The scenarios' runner, its schema, selector and helpers only go to an
// app that runs scenarios.
@extern(embed)

package harness

import "encoding/json"

_slot:       _ @embed(file="files/tests/slot.ts", type=text)
_unit:       _ @embed(file="files/tests/unit.ts", type=text)
_impact:     _ @embed(file="files/tests/impact.js", type=text)
_unitImpact: _ @embed(file="files/tests/unit/impact.js", type=text)
_scenImpact: _ @embed(file="files/tests/scenarios/impact.js", type=text)
_select:     _ @embed(file="files/tests/unit/select.js", type=text)
_shadow:     _ @embed(file="files/tests/unit/shadow.js", type=text)
_pick:       _ @embed(file="files/tests/unit/pick.ts", type=text)
_schema:     _ @embed(file="files/tests/unit/schema.cue", type=text)
_browser:    _ @embed(file="files/tests/browser.ts", type=text)
_lint:       _ @embed(file="files/tests/lint.ts", type=text)
_scenarios:  _ @embed(file="files/tests/scenarios/select.ts", type=text)
_runner:     _ @embed(file="files/tests/scenarios.ts", type=text)
_scenSchema: _ @embed(file="files/tests/scenarios/schema.cue", type=text)
_early:      _ @embed(file="files/tests/scenarios/early.ts", type=text)
_gate:       _ @embed(file="files/tests/scenarios/gate.ts", type=text)
_flakes:     _ @embed(file="files/tests/scenarios/flakes.ts", type=text)
_pageErrors: _ @embed(file="files/tests/scenarios/pageerrors.ts", type=text)
_verdict:    _ @embed(file="files/tests/scenarios/verdict.ts", type=text)
_load:       _ @embed(file="files/tests/scenarios/load.ts", type=text)
_gap:        _ @embed(file="files/tests/scenarios/gap.ts", type=text)
_gpu:        _ @embed(file="files/tests/scenarios/gpu.ts", type=text)
_session:    _ @embed(file="files/tests/scenarios/session.ts", type=text)
_blocked:    _ @embed(file="files/tests/scenarios/blocked.ts", type=text)
_answer:     _ @embed(file="files/tests/scenarios/answer.ts", type=text)
_redirect:   _ @embed(file="files/tests/scenarios/redirect.ts", type=text)
_stack:      _ @embed(file="files/tests/scenarios/stack.ts", type=text)
_migrations: _ @embed(file="files/tests/scenarios/migrations.ts", type=text)
_slow:       _ @embed(file="files/tests/slow.ts", type=text)
_upgrade:    _ @embed(file="files/tests/gate/upgrade-from-released.ts", type=text)

_say: _ @embed(file="files/.say.cue", type=text)

#Host: H={
	// Whether the app runs scenarios (tests/scenarios.ts): only then does it get their runner, schema,
	// selector and helpers.
	scenarios: *false | bool

	files: {
		".say.cue": {seed: false, text: _say}
		"tests/slot.ts": {seed: false, text: _slot}
		"tests/unit.ts": {seed: false, text: _unit}
		"tests/impact.js": {seed: false, text: _impact}
		"tests/unit/impact.js": {seed: false, text: _unitImpact}
		"tests/unit/select.js": {seed: false, text: _select}
		"tests/unit/shadow.js": {seed: false, text: _shadow}
		"tests/unit/shadow.json": {seed: false, text: json.Marshal(shadow) + "\n"}
		"tests/unit/schema.cue": {seed: false, text: _schema}
		"tests/browser.ts": {seed: false, text: _browser}
		"tests/lint.ts": {seed: false, text: _lint}
		"tests/gate/upgrade-from-released.ts": {seed: false, text: _upgrade}
		if H.scenarios {
			"tests/scenarios/impact.js": {seed: false, text: _scenImpact}
			"tests/unit/pick.ts": {seed: false, text: _pick}
			"tests/scenarios.ts": {seed: false, text: _runner}
			"tests/scenarios/schema.cue": {seed: false, text: _scenSchema}
			"tests/scenarios/select.ts": {seed: false, text: _scenarios}
			"tests/scenarios/early.ts": {seed: false, text: _early}
			"tests/scenarios/gate.ts": {seed: false, text: _gate}
			"tests/scenarios/flakes.ts": {seed: false, text: _flakes}
			"tests/scenarios/pageerrors.ts": {seed: false, text: _pageErrors}
			"tests/scenarios/verdict.ts": {seed: false, text: _verdict}
			"tests/scenarios/load.ts": {seed: false, text: _load}
			"tests/scenarios/gap.ts": {seed: false, text: _gap}
			"tests/scenarios/gpu.ts": {seed: false, text: _gpu}
			"tests/scenarios/session.ts": {seed: false, text: _session}
			"tests/scenarios/blocked.ts": {seed: false, text: _blocked}
			"tests/scenarios/answer.ts": {seed: false, text: _answer}
			"tests/scenarios/redirect.ts": {seed: false, text: _redirect}
			"tests/scenarios/stack.ts": {seed: false, text: _stack}
			"tests/scenarios/migrations.ts": {seed: false, text: _migrations}
			"tests/slow.ts": {seed: false, text: _slow}
		}
	}
}
