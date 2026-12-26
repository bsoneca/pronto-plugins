// The release engine of a pronto app on the Contabo node (README.md, "The node release engine"):
// release@k8s for an app whose release.cue holds Node: node.#Release, upstream pronto's manifests
// patched and released to the node's k3s over an ssh tunnel, the images built on the node's own buildkitd
// and pushed to its registry. Each
// file is written byte for byte as this directory holds it, with no header, so the app's copy and
// this one compare with cmp. build.nu is gcp/engine/build.nu (a symlink here: one source, and pronto's harness.sh
// compares both copies); the node engine reads only its `stamp` from it.
//
// The rule runs before the runtime's own `k8s` rule and stops it (priority -1, stop), as the gcp
// engine's does: sayt unifies .say.json with the runtime's .say.yaml, so a rule of the same name
// could not replace it. PRONTO_RUNTIME tells the engine where the runtime the app pins is
// (runtime.nu), for the six helpers of its k8s release it calls.
//
// The rule is written only for an app that asks for it (`bin/pronto-node --engine --release-rule`, the
// `releaseRule` tag of ./export): it takes over `./saytw release@k8s`, which an app that releases to the node by
// another path (Bonk Chess's release-cron, until P5-H) must not have changed by a regeneration (PRONTO-1891).
// Without it `.say.json` is not written at all; an app that keeps the rule in its own `.say.yaml` is not
// rewritten: bin/pronto-node compares that rule with this one and fails when it is stale (PRONTO-1893).
@extern(embed)

package engine

import "encoding/json"

_release:  _ @embed(file="release.nu", type=text)
_render:   _ @embed(file="render.nu", type=text)
_runtime:  _ @embed(file="runtime.nu", type=text)
_build:    _ @embed(file="build.nu", type=text)
_tunnel:   _ @embed(file="tunnel.nu", type=text)
_scratch:  _ @embed(file="scratch.nu", type=text)
_access:   _ @embed(file="access.nu", type=text)
_push:     _ @embed(file="push.nu", type=text)
_registry: _ @embed(file="registry.nu", type=text)
_nslease:  _ @embed(file="nslease.nu", type=text)
_tenant:   _ @embed(file="tenant.nu", type=text)
_rollback: _ @embed(file="rollback.nu", type=text)
_restore:  _ @embed(file="restore.nu", type=text)
_cluster:  _ @embed(file="cluster.nu", type=text)
_layout:   _ @embed(file="layout.nu", type=text)
_mask:     _ @embed(file="mask.nu", type=text)
_schema:   _ @embed(file="schema/node.cue", type=text)

// The engine's files, from the app's root.
#Files: {
	"node/release.nu":      _release
	"node/render.nu":       _render
	"node/runtime.nu":      _runtime
	"node/build.nu":        _build
	"node/tunnel.nu":       _tunnel
	"node/scratch.nu":      _scratch
	"node/access.nu":       _access
	"node/push.nu":         _push
	"node/registry.nu":     _registry
	"node/nslease.nu":      _nslease
	"node/tenant.nu":       _tenant
	"node/rollback.nu":     _rollback
	"node/restore.nu":      _restore
	"node/cluster.nu":      _cluster
	"node/layout.nu":       _layout
	"node/mask.nu":         _mask
	"node/schema/node.cue": _schema
}

// sayt appends the verb's flags to a rule's last command, so the engine's call ends it.
_run: {
	#script: string
	out:     "use tools.nu [run-mise]; $env.PRONTO_RUNTIME = (run-mise where github:bonisoft3/pronto | str trim); run-mise exec -- nu \(#script)"
}

#Host: {
	releaseRule: *false | bool
	rules: {
		if releaseRule {
			// "deploy-node" sorts before upstream 1.28's "deployment-k8s" at the same priority (sayt sorts equal priorities by key: '-' < 'm'), so the engine runs first and stops.
			release: "deploy-node": {platform: "k8s", priority: -1, stop: true, cmds: [{do: (_run & {#script: "node/release.nu"}).out}]}
		}
		// No verify rule: the runtime's own verify@k8s (verify/verify.ts) checks the app's public address (--target,
		// APP_URL, or, from upstream 1.32, the k8s deployment's own `domain` in config.json, not meta.domain), which must be what a release on the node serves:
		// the engine refuses a release whose deployment's domain is not the host it serves, Node.host (hosts.production, or a tenant's host) (release.nu `refuse`).
	}
	files: {
		for path, body in #Files {(path): {seed: false, text: body}}
		if releaseRule {
			".say.json": {
				seed:  false
				merge: true
				text:  json.Indent(json.Marshal({say: {for verb, rs in rules {(verb): rulemap: rs}}}), "", "  ") + "\n"
			}
		}
	}
}
