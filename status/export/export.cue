// One project's status files: `cue export ./status/export -t package=<pkg> -e files --out json`,
// each path from the project's root to {seed, text}.
package export

import "github.com/bsoneca/pronto-plugins/status:status"

_package: string @tag(package)

files: (status.#Host & {package: _package}).files
