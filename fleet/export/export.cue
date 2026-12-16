// The files fleet writes, by tag: `cue export ./fleet/export -t app=<name> -t dir=<folder> [-t on=mac|linux] -e files --out json` for an
// app (its `<verb>@fleet` rules and fleet/run.ts, paths from the app's root), `-e repo` for the repository (its
// .github/workflows/fleet.yml, from the repository's root), `-e dockerfile --out text` for the runner image, `-t home= -t checkout= -t path= -e agent --out text` for the controller's LaunchAgent.
package export

import "github.com/bsoneca/pronto-plugins/fleet"

_app: *"app" | string @tag(app)
_dir: *"apps/app" | string @tag(dir)
_on:  *"any" | string @tag(on)
_home:     *"/Users/check" | string @tag(home)
_checkout: *"/Users/check/pronto-plugins" | string @tag(checkout)
_path:     *"/usr/bin:/bin" | string @tag(path)

files:      (fleet.#App & {app: _app, dir: _dir, on: _on}).files
repo:       fleet.#Repo.files
dockerfile: fleet.dockerfile
agent:      (fleet.#Agent & {home: _home, checkout: _checkout, path: _path}).text
