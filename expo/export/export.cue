package export

import "github.com/bsoneca/pronto-plugins/expo"

_app: string @tag(app)
files: (expo.#Host & {app: _app}).files
