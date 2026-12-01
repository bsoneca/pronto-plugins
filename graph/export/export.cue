// A repository's graph files: `cue export ./graph/export -e files --out json`, each path from the
// repository's root to {seed, text}.
package export

import "github.com/bsoneca/pronto-plugins/graph"

files: graph.#Host.files
