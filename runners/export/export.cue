// One setup's plan, by tag: `cue export ./runners/export -t setup=<name> -t home=$HOME -t user=$USER -e plan
// --out json`, what runners.ts applies. The home is the person's: a host runner's paths are under it.
package export

import "github.com/bsoneca/pronto-plugins/runners"

_setup: string                   @tag(setup)
_home:  *"/Users/check" | string @tag(home)
_user:  *"" | string             @tag(user)

plan: runners.#Plan & {setup: runners.setups[_setup], home: _home, user: _user}

// What the owner's verification compares the installed hook, daemons and accounts with (committed as runners/rendered.json for bsoneca-mac: `cue export -t setup=bsoneca-mac
// ./runners/export -e rendered --out json > runners/rendered.json`, which ci checks is current). The digests and the daemon's environment are what `apply` installs; a root-owned clone of
// this repository at a known commit is the one place an owner can read them that apply's own tools (mise, cue, deno) did not render.
rendered: {
	hooks: {for n, h in plan.host if h.hook != _|_ {(n): {path: h.hook.path, sha256: h.hook.sha256}}}
	daemons: {for n, h in plan.host if h.user != _|_ {(n): {
		label:         h.service.plist.Label
		path:          h.service.path
		sha256:        h.service.sha256
		userName:      h.service.plist.UserName
		programArgs:   h.service.plist.ProgramArguments
		env:           h.service.plist.EnvironmentVariables
	}}}
	accounts: [for a in plan.accounts {a.login}]
}
