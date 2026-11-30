// The graph host: what a repository of pronto apps holds to infer its dependency graph (README.md).
// The files are written into the repository byte for byte as the plugin holds them, with no header,
// so a repository's copy and this one compare with cmp. select.js is the harness's own file: its
// `reach` is the walk the graph's closure is.
@extern(embed)

package graph

_graph:  _ @embed(file="graph.js", type=text)
_cli:    _ @embed(file="cli.ts", type=text)
_select: _ @embed(file="select.js", type=text)

#Host: {
	files: {
		".github/graph/graph.js":  {seed: false, text: _graph}
		".github/graph/cli.ts":    {seed: false, text: _cli}
		".github/graph/select.js": {seed: false, text: _select}
	}
}
