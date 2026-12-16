// The files fleet writes, by tag: `cue export ./fleet/export -t app=<name> -t dir=<folder> -e files --out json` for an
// app (its `<verb>@fleet` rules and fleet/run.ts, paths from the app's root), `-e repo` for the repository (its
// .github/workflows/fleet.yml, from the repository's root), `-e dockerfile --out text` for the runner image.
package export

import "github.com/bsoneca/pronto-plugins/fleet"

_app: *"app" | string @tag(app)
_dir: *"apps/app" | string @tag(dir)

files:      (fleet.#App & {app: _app, dir: _dir}).files
repo:       fleet.#Repo.files
dockerfile: fleet.dockerfile
