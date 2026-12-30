// One app's host files, by tag: `cue export ./android/export -t app=<name> [-t label=<label>] [-t mode=terminal|vault] [-t base=<url>]
// [-t package=<program.cue's package>] [-t config=<the app's android/android.json>] -e files --out json`, each path from the
// app's root to {seed, text}.
package export

import (
	"encoding/json"

	"github.com/bsoneca/pronto-plugins/android"
)

_app:   string @tag(app)
_label: *_app | string @tag(label)
_mode:  *"terminal" | "vault" @tag(mode)
_base:  string | *"https://\(_app).invalid" @tag(base)
_package: *"" | string @tag(package)
_config:  *"{}" | string @tag(config)
_bayt:    *false | bool @tag(bayt,type=bool)
_renderer: [if json.Unmarshal(_config).renderer != _|_ {json.Unmarshal(_config).renderer}, "divkit"][0]
_signing: [if json.Unmarshal(_config).signing != _|_ {json.Unmarshal(_config).signing}, []][0]
_release: [if json.Unmarshal(_config).release != _|_ {json.Unmarshal(_config).release}, null][0]
_unlock:  [if json.Unmarshal(_config).unlock != _|_ {json.Unmarshal(_config).unlock}, "none"][0]
_health: [if json.Unmarshal(_config).health != _|_ {json.Unmarshal(_config).health}, null][0]
_bridges: [if json.Unmarshal(_config).bridges != _|_ {json.Unmarshal(_config).bridges}, {}][0]
_autofill: [if json.Unmarshal(_config).autofill != _|_ {json.Unmarshal(_config).autofill}, false][0]

files: (android.#Host & {app: _app, label: _label, mode: _mode, base: _base, package: _package, signing: _signing, release: _release, unlock: _unlock, autofill: _autofill, health: _health, bridges: _bridges, bayt: _bayt, renderer: _renderer}).files
