// What a repository's `.github/graph.json` may say: how each part of its CI reads the graph, and the
// files that no app reads. `cue vet -d '#Graph' graph/schema.cue .github/graph.json` holds a file to it.
package graph

#Graph: {
	// A part of an app's CI (`generate`, `lint`, `unit`, ...), keyed by the paths its closure holds.
	parts: [string]: #Part
	// Globs of files no app reads (docs/**, **/*.md, .claude/**): a change to one checks nothing. Any other
	// changed file that no node holds checks every app.
	inert: [...string]
}

#Part: {
	// Paths left out of the closure, with what is under them: plugins/acme, for a part that only reads
	// the plugin's file below.
	except?: [...#Path]
	// Paths added: a file, a folder, or `.` for the whole tree.
	plus?: [...#Path]
}

// A path as git names it, from the repository's root (`scripts`, never `scripts/` or `./scripts`), or `.`.
#Path: "." | (=~"^[^/]+(/[^/]+)*$" & !~"(^|/)\\.\\.?(/|$)")
