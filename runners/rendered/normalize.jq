# What makes runners/rendered/bsoneca-mac.json the same on every machine: run as `jq -S -f runners/rendered/normalize.jq` over `cue export … -e plan --out json`.
# cue orders a struct's fields by declaration in one version and alphabetically in another (a Mac's sayt and ci's differ), so the keys are sorted (-S); the two lists
# built by walking a map (`files`, `accounts`) are put in order here. Every other list is a list written out in the CUE and keeps its order (ProgramArguments, admits, argv).
.files |= sort_by(.runner, .path) | .accounts |= sort_by(.login)
