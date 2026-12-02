package status

import "strings"

_t: #Host & {package: "myapp"}

// An opt-in writes the driver, its rules and the schema, and seeds the project's own status.cue.
written: [for p, f in _t.files if !f.seed {p}] & ["status/status.ts", "status/status.js", "status_plugin.cue"]
seeded: [for p, f in _t.files if f.seed {p}] & ["status.cue"]

// The schema joins the project's package and holds `status` to #Status; the seed is in the package too.
inPackage:   strings.Contains(_t.files["status_plugin.cue"].text, "\npackage myapp\n") & true
heldToStatus: strings.Contains(_t.files["status_plugin.cue"].text, "\nstatus: #Status\n") & true
seedPackage: strings.HasPrefix(_t.files["status.cue"].text, "package myapp\n") & true
// The seed names the webhook by a file, never by a value.
seedNoUrl: strings.Contains(_t.files["status.cue"].text, "://") & false

// A project that says only where the message goes gets Brasília, Discord's limit and a schedule that is off.
_own: #Status & {target: {kind: "discord", secret: file: "~/.config/pronto/discord-webhook"}}
defaults: {zone: _own.zone, label: _own.zoneLabel, limit: _own.target.limit, every: _own.schedule.every, enabled: _own.schedule.enabled, sections: _own.sections} & {
	zone: "America/Sao_Paulo"
	label: "BRT"
	limit: 2000
	every: "1h"
	enabled: false
	sections: ["board", "releases", "merged", "flags_changed", "flags_off", "pending", "prs_open", "load"]
}
// An app's release log defaults to where release-cron writes it.
_app: #App & {name: "brawl-chess"}
appLog: _app.releaseLog & "~/.cache/pronto/release-cron/brawl-chess/release-cron.log"
// The webhook may be a Keychain item; the limit may be lower, never higher than Discord's.
_keychain: #Status & {target: {kind: "discord", secret: keychain: "pronto-discord-webhook", limit: 1500}}
keychain: _keychain.target.limit & 1500

// The schema's own `status` needs a target to be concrete (an app's status.cue gives it): this is a stand-in.
status: target: {kind: "discord", secret: file: "~/.config/pronto/discord-webhook"}
