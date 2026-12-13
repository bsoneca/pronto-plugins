// The in-cluster registry's collection (PRONTO-3631; factory/registry.js, facts in factory/substrate.cue `registry.gc`). All digests and refs are invented.
package unit

import (
	"strings"
	fy "github.com/bsoneca/pronto-plugins/factory"
)

// `registry.gc.args` never carries the flag that deleted the layers of every pinned index.
_factGcArgsClean: true & and([for a in fy.substrate.registry.gc.args {a != "-m" && a != "--delete-untagged"}])

_rgNow: 1000000000000
_rgH:   3600000
_rgOld: 0

// A digest of 64 hex characters, from one.
_rgD: {
	i0: "sha256:" + strings.Repeat("0", 64)
	i1: "sha256:" + strings.Repeat("1", 64)
	c1: "sha256:" + strings.Repeat("2", 64)
	c2: "sha256:" + strings.Repeat("3", 64)
	c3: "sha256:" + strings.Repeat("4", 64)
	b1: "sha256:" + strings.Repeat("5", 64)
	b2: "sha256:" + strings.Repeat("6", 64)
	cf: "sha256:" + strings.Repeat("7", 64)
}

_rgRepo: "pronto-factory-actor"

_rgIdx: {digest: string, children: [...string], pushedAt: *_rgOld | int, repo: _rgRepo, mediaType: "application/vnd.oci.image.index.v1+json", blobs: []}
_rgMan: {digest: string, pushedAt: *_rgOld | int, repo: _rgRepo, mediaType: "application/vnd.oci.image.manifest.v1+json", children: [], blobs: [...string]}

_rgPin:   "localhost:30500/\(_rgRepo)@\(_rgD.i1)"
_rgKept:  [{repo: _rgRepo, digest: _rgD.i1}, {repo: _rgRepo, digest: _rgD.c1}, {repo: _rgRepo, digest: _rgD.c2}]
_rgItem1: {repo: "r", kind: "blob", digest: "sha256:" + strings.Repeat("a", 64), owner: "sha256:" + strings.Repeat("b", 64)}

cases: {
	"factory registry: the incident: a pinned index and its two untagged children are all kept, nothing of it deleted": {suite: "factory", steps: [
		{call: "factoryreg.registryPlan", args: [{
			revisions: [
				_rgIdx & {digest: _rgD.i1, children: [_rgD.c1, _rgD.c2]},
				_rgMan & {digest: _rgD.c1, blobs: [_rgD.cf, _rgD.b1]},
				_rgMan & {digest: _rgD.c2, blobs: [_rgD.cf, _rgD.b2]},
			]
			keep: [_rgPin], keepRecentH: 24, now: _rgNow
		}], expect: {keep: _rgKept, delete: [], missingPins: [], brokenPins: [], brokenDropped: []}},
	]}
	"factory registry: an old unpinned index is deleted and the child it shares with a pinned index is kept": {suite: "factory", steps: [
		{call: "factoryreg.registryPlan", args: [{
			revisions: [
				_rgIdx & {digest: _rgD.i1, children: [_rgD.c1, _rgD.c2]},
				_rgIdx & {digest: _rgD.i0, children: [_rgD.c1, _rgD.c3]},
				_rgMan & {digest: _rgD.c1, blobs: [_rgD.b1]},
				_rgMan & {digest: _rgD.c2, blobs: [_rgD.b2]},
				_rgMan & {digest: _rgD.c3, blobs: [_rgD.b2]},
			]
			keep: [_rgPin], keepRecentH: 24, now: _rgNow
		}], expect: {keep: _rgKept, delete: [{repo: _rgRepo, digest: _rgD.i0}, {repo: _rgRepo, digest: _rgD.c3}], missingPins: [], brokenPins: [], brokenDropped: []}},
	]}
	"factory registry: a revision pushed 2 h ago is kept, one pushed 30 h ago is not, and the host of a pin is ignored": {suite: "factory", steps: [
		{call: "factoryreg.registryPlan", args: [{
			revisions: [
				_rgMan & {digest: _rgD.c1, pushedAt: _rgNow - 2*_rgH, blobs: []},
				_rgMan & {digest: _rgD.c2, pushedAt: _rgNow - 30*_rgH, blobs: []},
				_rgMan & {digest: _rgD.c3, blobs: []},
			]
			keep: ["registry.example:5000/\(_rgRepo)@\(_rgD.c3)"], keepRecentH: 24, now: _rgNow
		}], expect: {keep: [{repo: _rgRepo, digest: _rgD.c1}, {repo: _rgRepo, digest: _rgD.c3}], delete: [{repo: _rgRepo, digest: _rgD.c2}], missingPins: [], brokenPins: [], brokenDropped: []}},
	]}
	"factory registry: a broken unpinned young revision is deleted, not refused; a healthy unpinned young one is kept": {suite: "factory", steps: [
		{call: "factoryreg.registryPlan", args: [{
			revisions: [
				_rgIdx & {digest: _rgD.i1, children: [_rgD.c1]},
				_rgMan & {digest: _rgD.c1, blobs: [_rgD.b1]},
				_rgMan & {digest: _rgD.c2, pushedAt: _rgNow - 2*_rgH, blobs: [_rgD.cf]},
				_rgMan & {digest: _rgD.c3, pushedAt: _rgNow - 2*_rgH, blobs: [_rgD.b2]},
			]
			keep: [_rgPin], keepRecentH: 24, now: _rgNow
			broken: {"\(_rgRepo)@\(_rgD.c2)": "blob 777777777777 missing"}
		}], expect: {
			keep: [{repo: _rgRepo, digest: _rgD.i1}, {repo: _rgRepo, digest: _rgD.c1}, {repo: _rgRepo, digest: _rgD.c3}]
			delete: [{repo: _rgRepo, digest: _rgD.c2}]
			missingPins: [], brokenPins: []
			brokenDropped: [{repo: _rgRepo, digest: _rgD.c2, reason: "blob 777777777777 missing"}]
		}},
	]}
	"factory registry: a broken pinned revision stays kept and is a broken pin, also when a child of the pinned index is the broken one": {suite: "factory", steps: [
		{call: "factoryreg.registryPlan", args: [{
			revisions: [
				_rgIdx & {digest: _rgD.i1, children: [_rgD.c1]},
				_rgMan & {digest: _rgD.c1, blobs: [_rgD.b1]},
			]
			keep: [_rgPin], keepRecentH: 24, now: _rgNow
			broken: {"\(_rgRepo)@\(_rgD.c1)": "blob 555555555555 missing"}
		}], expect: {keep: [{repo: _rgRepo, digest: _rgD.i1}, {repo: _rgRepo, digest: _rgD.c1}], delete: [], missingPins: [], brokenPins: [_rgPin], brokenDropped: []}},
	]}
	"factory registry: a broken pin of main or this checkout refuses, one only a pull request or a live object names is a warning": {suite: "factory", steps: [
		{call: "factoryreg.keepVerdict", args: [[], [{ref: "a", source: "main"}, {ref: "b", source: "pr"}, {ref: "c", source: "live"}, {ref: "d", source: "local"}], ["a", "b", "c", "d"]], expect: {refuse: ["a", "d"], warn: ["b", "c"]}},
		{call: "factoryreg.keepVerdict", args: [["m"], [{ref: "m", source: "pr"}, {ref: "a", source: "main"}], ["a"]], expect: {refuse: ["a"], warn: ["m"]}},
	]}
	"factory registry: the read-back names every revision that lists a broken item, by its first bad item, and not an unreadable one": {suite: "factory", steps: [
		{call: "factoryreg.brokenOf", args: [[
			{repo: _rgRepo, kind: "blob", digest: _rgD.b1, state: "ok", reason: ""},
			{repo: _rgRepo, kind: "blob", digest: _rgD.cf, state: "broken", reason: "missing"},
			{repo: _rgRepo, kind: "blob", digest: _rgD.b2, state: "unreadable", reason: "http 500"},
		], [
			_rgIdx & {digest: _rgD.i1, children: [_rgD.c1, _rgD.c2]},
			_rgMan & {digest: _rgD.c1, blobs: [_rgD.cf, _rgD.b1]},
			_rgMan & {digest: _rgD.c2, blobs: [_rgD.cf, _rgD.b2]},
			_rgMan & {digest: _rgD.c3, blobs: [_rgD.b1]},
		]], expect: {
			"\(_rgRepo)@\(_rgD.c1)": "blob 777777777777 missing"
			"\(_rgRepo)@\(_rgD.c2)": "blob 777777777777 missing"
		}},
	]}
	"factory registry: only a 404 or a whole body with another hash is broken; a 5xx, a throw, a short body or no body hash is unreadable": {suite: "factory", steps: [
		{call: "factoryreg.readOutcome", args: [{status: 404, digest: _rgD.b1}], expect: {state: "broken", reason: "missing"}},
		{call: "factoryreg.readOutcome", args: [{status: 200, bodyHash: _rgD.b2, digest: _rgD.b1}], expect: {state: "broken", reason: "sha256 666666666666"}},
		{call: "factoryreg.readOutcome", args: [{status: 200, bodyHash: _rgD.b1, digest: _rgD.b1, bytes: 10, length: 10}], expect: {state: "ok", reason: ""}},
		{call: "factoryreg.readOutcome", args: [{status: 200, bodyHash: _rgD.b1, digest: _rgD.b1}], expect: {state: "ok", reason: ""}},
		{call: "factoryreg.readOutcome", args: [{status: 500, digest: _rgD.b1}], expect: {state: "unreadable", reason: "http 500"}},
		{call: "factoryreg.readOutcome", args: [{status: 503, digest: _rgD.b1}], expect: {state: "unreadable", reason: "http 503"}},
		{call: "factoryreg.readOutcome", args: [{digest: _rgD.b1, error: "port-forward dropped"}], expect: {state: "unreadable", reason: "read failed (port-forward dropped)"}},
		{call: "factoryreg.readOutcome", args: [{status: 200, bodyHash: _rgD.b2, digest: _rgD.b1, bytes: 10, length: 100}], expect: {state: "unreadable", reason: "short body (10 of 100 bytes)"}},
		{call: "factoryreg.readOutcome", args: [{status: 200, digest: _rgD.b1}], expect: {state: "unreadable", reason: "no body hash"}},
	]}
	"factory registry: an unreadable item makes the run refuse, and names it; nothing unreadable gives null": {suite: "factory", steps: [
		{call: "factoryreg.unreadableOf", args: [[_rgItem1 & {state: "ok", reason: ""}, _rgItem1 & {state: "broken", reason: "missing"}]], expect: null},
		{call: "factoryreg.unreadableOf", args: [[_rgItem1 & {state: "ok", reason: ""}, _rgItem1 & {state: "unreadable", reason: "http 500"}]], expect: "r@bbbbbbbbbbbb: blob aaaaaaaaaaaa unreadable: http 500"},
	]}
	"factory registry: a missing blob shared by a pin of main and an unpinned young revision breaks both: the pin refuses and the young one is deleted": {suite: "factory", steps: [
		{call: "factoryreg.brokenOf", args: [[
			{repo: _rgRepo, kind: "blob", digest: _rgD.cf, state: "broken", reason: "missing"},
			{repo: _rgRepo, kind: "manifest", digest: _rgD.c1, state: "ok", reason: ""},
			{repo: _rgRepo, kind: "manifest", digest: _rgD.c2, state: "ok", reason: ""},
		], [
			_rgMan & {digest: _rgD.c1, blobs: [_rgD.cf]},
			_rgMan & {digest: _rgD.c2, pushedAt: _rgNow - 2*_rgH, blobs: [_rgD.cf]},
		]], expect: {
			"\(_rgRepo)@\(_rgD.c1)": "blob 777777777777 missing"
			"\(_rgRepo)@\(_rgD.c2)": "blob 777777777777 missing"
		}},
		{call: "factoryreg.registryPlan", args: [{
			revisions: [
				_rgMan & {digest: _rgD.c1, blobs: [_rgD.cf]},
				_rgMan & {digest: _rgD.c2, pushedAt: _rgNow - 2*_rgH, blobs: [_rgD.cf]},
			]
			keep: ["localhost:30500/\(_rgRepo)@\(_rgD.c1)"], keepRecentH: 24, now: _rgNow
			broken: {"\(_rgRepo)@\(_rgD.c1)": "blob 777777777777 missing", "\(_rgRepo)@\(_rgD.c2)": "blob 777777777777 missing"}
		}], expect: {
			keep: [{repo: _rgRepo, digest: _rgD.c1}]
			delete: [{repo: _rgRepo, digest: _rgD.c2}]
			missingPins: [], brokenPins: ["localhost:30500/\(_rgRepo)@\(_rgD.c1)"]
			brokenDropped: [{repo: _rgRepo, digest: _rgD.c2, reason: "blob 777777777777 missing"}]
		}},
		{call: "factoryreg.keepVerdict", args: [[], [{ref: "localhost:30500/\(_rgRepo)@\(_rgD.c1)", source: "main"}], ["localhost:30500/\(_rgRepo)@\(_rgD.c1)"]], expect: {refuse: ["localhost:30500/\(_rgRepo)@\(_rgD.c1)"], warn: []}},
	]}
	"factory registry: the verify after skips only the exact items that read broken before, and fails on any other bad or unreadable one": {suite: "factory", steps: [
		{call: "factoryreg.brokenItemsOf", args: [[_rgItem1 & {state: "ok", reason: ""}, {repo: "r", kind: "blob", digest: _rgD.cf, state: "broken", reason: "missing"}, {repo: "r", kind: "blob", digest: _rgD.b1, state: "unreadable", reason: "http 500"}]], expect: ["r\u0000blob\u0000\(_rgD.cf)"]},
		{call: "factoryreg.verifyVerdict", args: [[{repo: "r", kind: "blob", digest: _rgD.cf, owner: _rgD.c1, state: "broken", reason: "missing"}], ["r\u0000blob\u0000\(_rgD.cf)"]], expect: null},
		{call: "factoryreg.verifyVerdict", args: [[{repo: "r", kind: "blob", digest: _rgD.cf, owner: _rgD.c1, state: "broken", reason: "missing"}, {repo: "r", kind: "blob", digest: _rgD.b1, owner: _rgD.c1, state: "broken", reason: "missing"}], ["r\u0000blob\u0000\(_rgD.cf)"]], expect: "r@222222222222: blob 555555555555 missing", why: "a sibling item of the same revision that read fine before"},
		{call: "factoryreg.verifyVerdict", args: [[{repo: "r", kind: "blob", digest: _rgD.b1, owner: _rgD.c1, state: "unreadable", reason: "http 500"}], []], expect: "r@222222222222: blob 555555555555 unreadable: http 500"},
		{call: "factoryreg.verifyVerdict", args: [[{repo: "r", kind: "blob", digest: _rgD.b1, owner: _rgD.c1, state: "unreadable", reason: "http 500"}], ["r\u0000blob\u0000\(_rgD.b1)"]], expect: "r@222222222222: blob 555555555555 unreadable: http 500", why: "unreadable before was a refusal, never skipped"},
	]}
	"factory registry: a pin with no revision is a missing pin": {suite: "factory", steps: [
		{call: "factoryreg.registryPlan", args: [{
			revisions: [_rgMan & {digest: _rgD.c1, blobs: []}]
			keep: ["localhost:30500/\(_rgRepo)@\(_rgD.c2)", "localhost:30500/\(_rgRepo)@\(_rgD.c2)"], keepRecentH: 24, now: _rgNow
		}], holds: {missingPins: ["localhost:30500/\(_rgRepo)@\(_rgD.c2)"], delete: [{repo: _rgRepo, digest: _rgD.c1}]}},
		{get: "missingPins.length", expect: 1},
	]}
	"factory registry: the verifier reads every kept manifest, every child and every blob once": {suite: "factory", steps: [
		{call: "factoryreg.verifyPlan", args: [[
			_rgIdx & {digest: _rgD.i1, children: [_rgD.c1, _rgD.c2]},
			_rgMan & {digest: _rgD.c1, blobs: [_rgD.cf, _rgD.b1]},
			_rgMan & {digest: _rgD.c2, blobs: [_rgD.cf, _rgD.b2]},
		]]},
		{keep: "p"},
		{get: "length", expect: 6, why: "3 manifests (the index's children are revisions too), 3 distinct blobs"},
		{use: "p"},
		{pick: ["0.kind", "0.digest"], expect: ["blob", _rgD.b1], why: "sorted by repo, kind, digest: blobs before manifests"},
	]}
	"factory registry: the verdict names the first manifest or blob that is short, wrong or missing, and is null when all read ok": {suite: "factory", steps: [
		{call: "factoryreg.verifyVerdict", args: [[_rgItem1 & {state: "ok", reason: ""}]], expect: null},
		{call: "factoryreg.verifyVerdict", args: [[]], expect: null},
		{call: "factoryreg.verifyVerdict", args: [[_rgItem1 & {state: "ok", reason: ""}, _rgItem1 & {state: "broken", reason: "sha256 cccccccccccc"}]], expect: "r@bbbbbbbbbbbb: blob aaaaaaaaaaaa sha256 cccccccccccc"},
		{call: "factoryreg.verifyVerdict", args: [[_rgItem1 & {state: "broken", reason: "missing"}]], expect: "r@bbbbbbbbbbbb: blob aaaaaaaaaaaa missing"},
	]}
	"factory registry: every committed localhost:30500 ref in substrate.json and meter.json is kept, and the CUE's registryPins are the pins read from the fields": {suite: "factory", steps: [
		{call: "factoryrun.committedPinCoverage", args: [fy.substrate.registryPins], holds: {unkept: [], cuePinsMatch: true}},
		{get: "refs", why: "the files do pin images", matches: "^[1-9][0-9]*$"},
	]}
	"factory registry: pins are the actor, worker, controller and meter images, and a ref is found in any JSON text": {suite: "factory", steps: [
		{call: "factoryreg.pinsOf", args: [{actorImage: "localhost:30500/a@\(_rgD.c1)", workerImage: "localhost:30500/w@\(_rgD.c2)", controllerJob: image: "localhost:30500/c@\(_rgD.c3)"}, {deploy: image: "localhost:30500/m@\(_rgD.b1)"}], expect: ["localhost:30500/a@\(_rgD.c1)", "localhost:30500/w@\(_rgD.c2)", "localhost:30500/c@\(_rgD.c3)", "localhost:30500/m@\(_rgD.b1)"]},
		{call: "factoryreg.imageRefsIn", args: ["{\"image\":\"localhost:30500/a@\(_rgD.c1)\",\"x\":\"localhost:30500/a@\(_rgD.c1)\",\"y\":\"localhost:5001/b@\(_rgD.c2)\",\"z\":\"registry@\(_rgD.c3)\"}", "localhost:30500"], expect: ["localhost:30500/a@\(_rgD.c1)"]},
	]}
	"factory registry: the inventory a registry pod prints is read into revisions, children and blobs": {suite: "factory", steps: [
		{call: "factoryreg.parseInventory", args: ["noise\n@@REV\t\(_rgRepo)\t\(_rgD.i1)\t1700000000\teyJzY2hlbWFWZXJzaW9uIjoyLCJtZWRpYVR5cGUiOiJhcHBsaWNhdGlvbi92bmQub2NpLmltYWdlLmluZGV4LnYxK2pzb24iLCJtYW5pZmVzdHMiOlt7ImRpZ2VzdCI6InNoYTI1NjphYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhIn0seyJkaWdlc3QiOiJzaGEyNTY6YmJiYmJiYmJiYmJiYmJiYmJiYmJiYmJiYmJiYmJiYmJiYmJiYmJiYmJiYmJiYmJiYmJiYmJiYmJiYmJiYmJiYiJ9XX0=\n@@REV\t\(_rgRepo)\t\(_rgD.c1)\t1700000001\t\n"]},
		{keep: "inv"},
		{get: "length", expect: 2},
		{use: "inv"},
		{get: "0", holds: {repo: _rgRepo, digest: _rgD.i1, pushedAt: 1700000000000, children: ["sha256:" + strings.Repeat("a", 64), "sha256:" + strings.Repeat("b", 64)], blobs: []}},
		{use: "inv"},
		{get: "1.unreadable", expect: true, why: "a manifest blob that is gone"},
	]}
	"factory registry: the registry's DELETE API stays off and the collection arguments are the committed ones": {suite: "factory", steps: [
		{call: "factoryrun.registryManifests", args: [fy.substrate.registry]},
		{get: "2.spec.template.spec.containers.0.env", expect: [{name: "REGISTRY_HTTP_ADDR", value: ":5000"}]},
		{call: "factoryreg.parseRef", args: [_rgPin], expect: {repo: _rgRepo, digest: _rgD.i1}},
	]}
	"factory registry: a pinned revision whose manifest could not be read is a missing pin, and nothing else of it is kept": {suite: "factory", steps: [
		{call: "factoryreg.registryPlan", args: [{
			revisions: [_rgMan & {digest: _rgD.i1, blobs: [], unreadable: true}, _rgMan & {digest: _rgD.c1, blobs: []}]
			keep: [_rgPin], keepRecentH: 24, now: _rgNow
		}], holds: {missingPins: [_rgPin], keep: []}},
	]}
	"factory registry: a pin missing at main or in this checkout refuses; one only a pull request's head or a live object names is a warning": {suite: "factory", steps: [
		{call: "factoryreg.keepVerdict", args: [["a", "b", "c", "d"], [{ref: "a", source: "main"}, {ref: "b", source: "local"}, {ref: "b", source: "pr"}, {ref: "c", source: "pr"}, {ref: "d", source: "live"}, {ref: "d", source: "pr"}]], expect: {refuse: ["a", "b"], warn: ["c", "d"]}},
		{call: "factoryreg.keepVerdict", args: [[], [{ref: "a", source: "main"}]], expect: {refuse: [], warn: []}},
	]}
	"factory registry: the paths of a deleted revision are its link dir and its tag dirs, built from validated values only": {suite: "factory", steps: [
		{call: "factoryreg.revisionPaths", args: [_rgRepo, _rgD.i1, ["v2", "latest"]], expect: [
			"/var/lib/registry/docker/registry/v2/repositories/\(_rgRepo)/_manifests/revisions/sha256/" + strings.Repeat("1", 64),
			"/var/lib/registry/docker/registry/v2/repositories/\(_rgRepo)/_manifests/tags/latest",
			"/var/lib/registry/docker/registry/v2/repositories/\(_rgRepo)/_manifests/tags/v2",
		]},
		{call: "factoryreg.revisionPaths", args: ["team/app-1.x", _rgD.c1, []], expect: ["/var/lib/registry/docker/registry/v2/repositories/team/app-1.x/_manifests/revisions/sha256/" + strings.Repeat("2", 64)]},
		{call: "factoryreg.revisionPaths", args: ["../etc", _rgD.i1, []], throws: "invalid repository name"},
		{call: "factoryreg.revisionPaths", args: ["a/../b", _rgD.i1, []], throws: "invalid repository name"},
		{call: "factoryreg.revisionPaths", args: ["a b; rm", _rgD.i1, []], throws: "invalid repository name"},
		{call: "factoryreg.revisionPaths", args: [_rgRepo, "sha256:../x", []], throws: "invalid digest"},
		{call: "factoryreg.revisionPaths", args: [_rgRepo, "sha256:" + strings.Repeat("A", 64), []], throws: "invalid digest"},
		{call: "factoryreg.revisionPaths", args: [_rgRepo, _rgD.i1, ["ok", "../x"]], throws: "invalid tag"},
		{call: "factoryreg.revisionPaths", args: [_rgRepo, _rgD.i1, [".hidden"]], throws: "invalid tag"},
	]}
	"factory registry: a lock is held while its process lives and it is under 2 h old, else stale; an unwritten file is held for its first minute": {suite: "factory", steps: [
		{call: "factoryreg.lockVerdict", args: [{pid: 1, startedAt: _rgNow - _rgH}, _rgNow, true, 2*_rgH], expect: "held"},
		{call: "factoryreg.lockVerdict", args: [{pid: 1, startedAt: _rgNow - _rgH}, _rgNow, false, 2*_rgH], expect: "stale"},
		{call: "factoryreg.lockVerdict", args: [{pid: 1, startedAt: _rgNow - 3*_rgH}, _rgNow, true, 2*_rgH], expect: "stale"},
		{call: "factoryreg.lockVerdict", args: [null, _rgNow, false, 2*_rgH, 1000], expect: "held"},
		{call: "factoryreg.lockVerdict", args: [null, _rgNow, false, 2*_rgH, 120000], expect: "stale"},
	]}
	"factory registry: the inventory's tags are attached to the revisions they name": {suite: "factory", steps: [
		{call: "factoryreg.parseInventory", args: ["@@TAG\t\(_rgRepo)\tv1\t\(_rgD.c1)\n@@TAG\t\(_rgRepo)\tlatest\t\(_rgD.c1)\n@@REV\t\(_rgRepo)\t\(_rgD.c1)\t1700000001\t\n@@REV\t\(_rgRepo)\t\(_rgD.c2)\t1700000001\t\n"]},
		{keep: "inv"},
		{get: "0.tags", expect: ["latest", "v1"]},
		{use: "inv"},
		{get: "1.tags", expect: []},
	]}
	"factory registry: the committed gc settings are as set, with neither -m nor --delete-untagged": {suite: "factory", steps: [
		{call: "factoryrun.committedGc", expect: {keepRecentH: 24, minFreeGiB: 15, args: ["garbage-collect", "/etc/docker/registry/config.yml"]}},
		{get: "args", matches: "^(?![\\s\\S]*(-m|delete-untagged))", why: "the flag that deleted every pinned index's layers"},
	]}
	"factory registry: the disk admits at or above the floor and reads df's output": {suite: "factory", steps: [
		{call: "factoryreg.parseFreeGiB", args: ["Avail\n  41G\n"], expect: 41},
		{call: "factoryreg.parseFreeGiB", args: ["df: no such file"], expect: null},
		{call: "factoryreg.diskAdmission", args: [41, fy.substrate.registry, false], expect: {action: "admit"}},
		{call: "factoryreg.diskAdmission", args: [15, fy.substrate.registry, false], expect: {action: "admit"}, why: "exactly the floor is enough"},
	]}
	"factory registry: below the floor the disk asks for a collection once, then refuses with one line": {suite: "factory", steps: [
		{call: "factoryreg.diskAdmission", args: [14, fy.substrate.registry, false], expect: {action: "gc"}},
		{call: "factoryreg.diskAdmission", args: [14, fy.substrate.registry, true], expect: {action: "refuse", line: "admit refused: 14 GiB free on the factory VM, under 15"}},
		{call: "factoryreg.diskAdmission", args: [16, fy.substrate.registry, true], expect: {action: "admit"}, why: "the collection freed enough"},
		{call: "factoryreg.diskAdmission", args: [null, fy.substrate.registry, false], expect: {action: "gc"}},
		{call: "factoryreg.diskAdmission", args: [null, fy.substrate.registry, true], expect: {action: "refuse", line: "admit refused: unknown GiB free on the factory VM, under 15"}},
	]}
}
