// The board this repository's pull requests move: bsoneca/pronto's PRONTO project, set up from that
// repository (its devflow/devflow.cue names the node and the team). Here the board, its token and
// the Ready queue's order, as pronto-plugins' devflow/schema.cue allows a repository that only
// reports to a board: the `plane` workflow's hook moves an issue whose key a pull request
// names (PRONTO-204).
package devflow

devFlow: {
	board: {
		host:      "plane.bsoneca.com"
		workspace: "pronto"
		project: {name: "pronto", identifier: "PRONTO"}
	}
	token: project: "brawl-chess"
	// The Ready queue as bsoneca/pronto runs it: by when each issue was filed, a design's children at their
	// umbrella's place (PRONTO-1538, PRONTO-1543).
	queue: {order: "filed", childrenAtUmbrella: true}
}
