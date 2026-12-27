package unit

// The node host's Dapr sidecar repair (node/host/dapr-heal.sh, PRONTO-2191): aprende's flagd pod was created while the Dapr injector
// was down (a disk outage), annotated dapr.io/enabled=true and running flagd alone, so Dapr's calls to it were refused
// and every OFREP evaluation answered 500. tests/unit/daprheal.js runs the real script on a stand-in kubectl: a pod that asks for
// a sidecar and has none rolls its owner, once the injector can add it.

_bare: {ns: *"aprende" | string, name: *"aprende-flagd-6898744c57-m6m77" | string, owner: *"ReplicaSet/aprende-flagd-6898744c57" | string, containers: *["flagd"] | [...string], phase?: string, deleting?: bool, ageSec?: int, init?: [...string], uid?: string}
_rs: {"aprende/aprende-flagd-6898744c57": "Deployment/aprende-flagd"}

cases: "a pod that asks for a sidecar and runs none rolls its Deployment": {
	suite: "daprheal"
	steps: [
		{call: "daprheal.run", args: [{pods: [_bare], rs: _rs}], holds: {code: 0, rolled: ["aprende/Deployment/aprende-flagd"], marked: ["aprende.Deployment.aprende-flagd"]}, why: "the ReplicaSet's owner is the Deployment: that is what is rolled"},
	]
}

cases: "a pod that runs its daprd is left alone": {
	suite: "daprheal"
	steps: [
		{call: "daprheal.run", args: [{pods: [(_bare & {containers: ["flagd", "daprd"]})], rs: _rs}], holds: {code: 0, rolled: [], out: "dapr-heal: every pod that asks for a Dapr sidecar runs one\n"}},
	]
}

cases: "no pod asks for a sidecar: nothing is read past the pods": {
	suite: "daprheal"
	steps: [
		{call: "daprheal.run", args: [{}], holds: {code: 0, rolled: []}},
	]
}

cases: "pods of one Deployment are rolled once, and each workload of its own": {
	suite: "daprheal"
	steps: [
		{call: "daprheal.run", args: [{pods: [_bare, (_bare & {name: "aprende-flagd-6898744c57-zzzzz"}), (_bare & {ns: "bonk", name: "bonk-crud-0", owner: "StatefulSet/bonk-crud", containers: ["crud"]})], rs: _rs}], holds: {code: 0, rolled: ["aprende/Deployment/aprende-flagd", "bonk/StatefulSet/bonk-crud"]}},
	]
}

cases: "a pod that is being deleted, finished or younger than the grace is not judged": {
	suite: "daprheal"
	steps: [
		{call: "daprheal.run", args: [{pods: [(_bare & {deleting: true}), (_bare & {name: "done", phase: "Succeeded"}), (_bare & {name: "new", ageSec: 30})], rs: _rs}], holds: {code: 0, rolled: []}},
	]
}

cases: "the injector without a ready replica rolls nothing and fails the run, naming the pod": {
	suite: "daprheal"
	steps: [
		{call: "daprheal.run", args: [{pods: [_bare], rs: _rs, injector: ""}], holds: {code: 1, rolled: [], marked: []}},
		{pick: ["err"], matches: "no ready replica.*\n  aprende\\|aprende-flagd-6898744c57-m6m77"},
	]
}

cases: "a workload rolled inside the cooldown is waited for, not rolled again, and the run is clean": {
	suite: "daprheal"
	steps: [
		{call: "daprheal.run", args: [{pods: [_bare], rs: _rs, marks: {"aprende.Deployment.aprende-flagd": 5}}], holds: {code: 0, rolled: []}},
	]
}

cases: "a workload rolled longer ago than the cooldown with a pod still bare, of any age, is an error and is not rolled again": {
	suite: "daprheal"
	steps: [
		{call: "daprheal.run", args: [{pods: [_bare], rs: _rs, marks: {"aprende.Deployment.aprende-flagd": 45}}], holds: {code: 1, rolled: [], marked: ["aprende.Deployment.aprende-flagd"]}, why: "an old bare pod: the rollout did not replace it (OnDelete, paused, a stuck ordered StatefulSet, a Pending pod): another roll would not either, and it must not stay green"},
		{pick: ["err"], matches: "past the cooldown of 30 minutes, a pod it covered is still without its sidecar: not rolled again"},
		{call: "daprheal.run", args: [{pods: [(_bare & {ageSec: 600})], rs: _rs, marks: {"aprende.Deployment.aprende-flagd": 45}}], holds: {code: 1, rolled: []}, why: "a pod created after the roll: the injector injects nothing for it"},
	]
}

cases: "the mark of a workload with no bare pod is removed, so a later outage is repaired, not failed": {
	suite: "daprheal"
	steps: [
		{call: "daprheal.run", args: [{pods: [(_bare & {containers: ["flagd", "daprd"]})], rs: _rs, marks: {"aprende.Deployment.aprende-flagd": 45}}], holds: {code: 0, rolled: [], marked: []}, why: "all of its pods run their sidecar: the incident is over"},
		{call: "daprheal.run", args: [{pods: [(_bare & {ns: "bonk", name: "bonk-crud-0", owner: "StatefulSet/bonk-crud", containers: ["crud"]})], marks: {"aprende.Deployment.aprende-flagd": 45, "bonk.StatefulSet.bonk-crud": 5}}], holds: {code: 0, rolled: [], marked: ["bonk.StatefulSet.bonk-crud"]}, why: "a bare pod elsewhere: only its own workload's mark stays"},
		{call: "daprheal.run", args: [{pods: [(_bare & {ageSec: 30})], rs: _rs, marks: {"aprende.Deployment.aprende-flagd": 45}}], holds: {code: 0, rolled: [], marked: ["aprende.Deployment.aprende-flagd"]}, why: "a young bare pod is not judged, but its workload is not healthy: its mark stays, or the roll would repeat every grace"},
		{call: "daprheal.run", args: [{pods: [_bare], rs: _rs, marks: {"aprende.Deployment.aprende-flagd": 45}, args: ["--dry-run"]}], holds: {marked: ["aprende.Deployment.aprende-flagd"]}, why: "a dry run removes nothing"},
	]
}

cases: "only the operator's namespaces are swept: a tenant's pod is never rolled nor makes the run fail": {
	suite: "daprheal"
	steps: [
		{call: "daprheal.run", args: [{pods: [(_bare & {ns: "studio-ana-game-1a2b3c", owner: "Job/x"}), (_bare & {ns: "dapr-system"})], rs: _rs}], holds: {code: 0, rolled: [], out: "dapr-heal: every pod that asks for a Dapr sidecar runs one\n"}},
		{call: "daprheal.run", args: [{pods: [(_bare & {ns: "studio-ana-game-1a2b3c"})], rs: {"studio-ana-game-1a2b3c/aprende-flagd-6898744c57": "Deployment/x"}, namespaces: ["studio-ana-game-1a2b3c"]}], holds: {rolled: ["studio-ana-game-1a2b3c/Deployment/x"]}, why: "the script rolls what it is told to sweep: the schema is what refuses a tenant's namespace"},
	]
}

cases: "a daprd among the init containers (a native sidecar) is a sidecar": {
	suite: "daprheal"
	steps: [
		{call: "daprheal.run", args: [{pods: [(_bare & {init: ["daprd"]})], rs: _rs}], holds: {code: 0, rolled: []}},
	]
}

cases: "a Job's pod, a pod of its own and a ReplicaSet with no Deployment are not rolled, and the run fails": {
	suite: "daprheal"
	steps: [
		{call: "daprheal.run", args: [{pods: [(_bare & {owner: "Job/migrate"}), (_bare & {name: "solo", owner: ""}), (_bare & {name: "orphan", owner: "ReplicaSet/gone"})], rs: {"aprende/gone": ""}}], holds: {code: 1, rolled: []}},
	]
}

cases: "a roll the API refused fails the run, keeps its mark, and the other workloads are still rolled": {
	suite: "daprheal"
	steps: [
		{call: "daprheal.run", args: [{pods: [_bare, (_bare & {ns: "bonk", name: "bonk-crud-0", owner: "StatefulSet/bonk-crud", containers: ["crud"]})], rs: _rs, failRoll: ["aprende/Deployment/aprende-flagd"]}], holds: {code: 1, rolled: ["bonk/StatefulSet/bonk-crud"], marked: ["aprende.Deployment.aprende-flagd", "bonk.StatefulSet.bonk-crud"]}, why: "no error text is read: the next sweep reads whether the restart landed"},
	]
}

cases: "a roll whose answer was a timeout keeps its mark and fails the run, whatever the text": {
	suite: "daprheal"
	steps: [
		{call: "daprheal.run", args: [{pods: [_bare], rs: _rs, failRoll: ["aprende/Deployment/aprende-flagd"], rollError: "error: Timeout: request did not complete within requested timeout"}], holds: {code: 1, rolled: [], marked: ["aprende.Deployment.aprende-flagd"]}},
	]
}

cases: "a mark that cannot be written stops the roll: nothing is restarted that nothing remembers": {
	suite: "daprheal"
	steps: [
		{call: "daprheal.run", args: [{pods: [_bare], rs: _rs, readonlyState: true}], holds: {code: 1, rolled: [], marked: []}},
		{pick: ["err"], matches: "cannot be written: not rolled"},
	]
}

cases: "--dry-run says what it would roll and rolls and marks nothing": {
	suite: "daprheal"
	steps: [
		{call: "daprheal.run", args: [{pods: [_bare], rs: _rs, args: ["--dry-run"]}], holds: {code: 0, rolled: [], marked: [], out: "dapr-heal: would roll aprende/Deployment/aprende-flagd\n"}},
	]
}

cases: "an argument it does not know is refused": {
	suite: "daprheal"
	steps: [
		{call: "daprheal.run", args: [{args: ["--now"]}], holds: {code: 2}},
	]
}

cases: "a ReplicaSet that cannot be read leaves every mark in place: the inventory is incomplete, nothing is pruned, the run fails": {
	suite: "daprheal"
	steps: [
		{call: "daprheal.run", args: [{pods: [_bare], rs: _rs, failRs: true, marks: {"aprende.Deployment.aprende-flagd": 5, "aprende.Deployment.other": 45}}], holds: {code: 1, rolled: [], marked: ["aprende.Deployment.aprende-flagd", "aprende.Deployment.other"]}, why: "its mark was the live rollout's cooldown: pruned, the next sweep would restart the Deployment again"},
		{pick: ["err"], matches: "its ReplicaSet could not be read: not pruning marks"},
	]
}

cases: "marks that cannot be removed fail the run, healthy or not, so the host check shows it": {
	suite: "daprheal"
	steps: [
		{call: "daprheal.run", args: [{pods: [(_bare & {containers: ["flagd", "daprd"]})], rs: _rs, readonlyState: true, marks: {"aprende.Deployment.aprende-flagd": 45}}], holds: {code: 1, rolled: [], marked: ["aprende.Deployment.aprende-flagd"]}, why: "a mark left over would be read as the previous incident by the next outage"},
		{pick: ["err"], matches: "could not be removed"},
		{call: "daprheal.run", args: [{pods: [(_bare & {ns: "bonk", name: "bonk-crud-0", owner: "StatefulSet/bonk-crud", containers: ["crud"]})], readonlyState: true, marks: {"aprende.Deployment.aprende-flagd": 45, "bonk.StatefulSet.bonk-crud": 5}}], holds: {code: 1, marked: ["aprende.Deployment.aprende-flagd", "bonk.StatefulSet.bonk-crud"]}, why: "the stale mark of another workload cannot be removed while a bare pod is waiting: the run says so"},
	]
}

cases: "--dry-run makes no state folder and still says what it would roll": {
	suite: "daprheal"
	steps: [
		{call: "daprheal.run", args: [{pods: [_bare], rs: _rs, args: ["--dry-run"], noStateDir: true}], holds: {code: 0, stateCreated: false, out: "dapr-heal: would roll aprende/Deployment/aprende-flagd\n"}},
	]
}

cases: "a mark whose attempt is not on the workload (a reboot between the two) has the same patch sent again, cooldown or not, whatever else restarted it": {
	suite: "daprheal"
	steps: [
		{call: "daprheal.run", args: [{pods: [_bare], rs: _rs, marks: {"aprende.Deployment.aprende-flagd": 5}, markGeneration: {"aprende.Deployment.aprende-flagd": null}, attempt: {"aprende/Deployment/aprende-flagd": null}}], holds: {code: 0, rolled: ["aprende/Deployment/aprende-flagd"], ids: {"aprende/Deployment/aprende-flagd": "20260101T000000Z-1"}, marked: ["aprende.Deployment.aprende-flagd"]}, why: "the id patched is the mark's own: sending it twice changes nothing"},
		{pick: ["out"], matches: "attempt 20260101T000000Z-1 had not landed and was sent again"},
		{call: "daprheal.run", args: [{pods: [_bare], rs: _rs, marks: {"aprende.Deployment.aprende-flagd": 45}, markGeneration: {"aprende.Deployment.aprende-flagd": null}, attempt: {"aprende/Deployment/aprende-flagd": "someone-elses"}}], holds: {code: 0, rolled: ["aprende/Deployment/aprende-flagd"], ids: {"aprende/Deployment/aprende-flagd": "20260101T000000Z-1"}}, why: "another client's attempt, or restart, on the template is not this attempt: no clock is read"},
		{call: "daprheal.run", args: [{pods: [_bare], rs: _rs, marks: {"aprende.Deployment.aprende-flagd": 5}}], holds: {code: 0, rolled: []}, why: "the attempt is on the workload: it landed, the cooldown is waited out"},
		{call: "daprheal.run", args: [{pods: [_bare], rs: _rs, marks: {"aprende.Deployment.aprende-flagd": 5}, markGeneration: {"aprende.Deployment.aprende-flagd": null}, attempt: {"aprende/Deployment/aprende-flagd": null}, args: ["--dry-run"]}], holds: {code: 0, rolled: [], marked: ["aprende.Deployment.aprende-flagd"]}, why: "a dry run says it and sends nothing"},
	]
}

cases: "bare pods that none of the last attempt's covered are a new incident: they are rolled once the cooldown is out, though no sweep saw the healthy interval": {
	suite: "daprheal"
	steps: [
		{call: "daprheal.run", args: [{pods: [(_bare & {name: "new-pod", ageSec: 300})], rs: _rs, marks: {"aprende.Deployment.aprende-flagd": 45}, markPods: {"aprende.Deployment.aprende-flagd": ["gone-pod"]}}], holds: {code: 0, rolled: ["aprende/Deployment/aprende-flagd"]}, why: "made 5 minutes ago, after the 15 minutes ago the attempt's cooldown ended (the mark is 45 minutes old, the cooldown 30): not the roll's product, and the pod the mark covered is gone"},
		{pick: ["out"], matches: "attempt 2"},
		{call: "daprheal.run", args: [{pods: [(_bare & {name: "new-pod", ageSec: 120})], rs: _rs, marks: {"aprende.Deployment.aprende-flagd": 5}, markPods: {"aprende.Deployment.aprende-flagd": ["gone-pod"]}}], holds: {code: 0, rolled: []}, why: "within the cooldown a new incident waits too"},
		{call: "daprheal.run", args: [{pods: [_bare, (_bare & {name: "new-pod"})], rs: _rs, marks: {"aprende.Deployment.aprende-flagd": 45}, markPods: {"aprende.Deployment.aprende-flagd": ["aprende-flagd-6898744c57-m6m77"]}}], holds: {code: 1, rolled: []}, why: "a pod it covered is still bare: the same incident, an error, not another roll"},
	]
}

cases: "a grep that fails stops the sweep before anything is rolled or any mark is deleted": {
	suite: "daprheal"
	steps: [
		{call: "daprheal.run", args: [{pods: [_bare], rs: _rs, failGrep: true}], holds: {code: 1, rolled: []}, why: "grep's status 2 was read as no match: a live mark deleted, the injector's readiness skipped"},
		{pick: ["err"], matches: "grep failed"},
		{call: "daprheal.run", args: [{pods: [(_bare & {ns: "bonk", name: "bonk-crud-0", owner: "StatefulSet/bonk-crud", containers: ["crud"]})], marks: {"aprende.Deployment.aprende-flagd": 5}, failGrep: true}], holds: {code: 1, rolled: [], marked: ["aprende.Deployment.aprende-flagd"]}, why: "the prune does not delete what it could not compare"},
	]
}

cases: "a workload that is not the one the pod's owner reference names is never restarted": {
	suite: "daprheal"
	steps: [
		{call: "daprheal.run", args: [{pods: [_bare], rs: _rs, uidMismatch: ["aprende/Deployment/aprende-flagd"]}], holds: {code: 1, rolled: [], marked: []}, why: "a pod writer's reference to a workload of the same name that was replaced"},
		{pick: ["err"], matches: "is not the workload the pod's owner reference names"},
		{call: "daprheal.run", args: [{pods: [(_bare & {ns: "bonk", name: "bonk-crud-0", owner: "StatefulSet/bonk-crud", containers: ["crud"]})], uidMismatch: ["bonk/StatefulSet/bonk-crud"]}], holds: {code: 1, rolled: []}},
	]
}

cases: "a workload whose template does not ask for a sidecar is never restarted": {
	suite: "daprheal"
	steps: [
		{call: "daprheal.run", args: [{pods: [_bare], rs: _rs, noDaprTemplate: ["aprende/Deployment/aprende-flagd"]}], holds: {code: 1, rolled: []}},
		{pick: ["err"], matches: "does not ask for a Dapr sidecar"},
	]
}

cases: "a workload that cannot be read is not rolled and fails the run": {
	suite: "daprheal"
	steps: [
		{call: "daprheal.run", args: [{pods: [_bare], rs: _rs, failLive: true}], holds: {code: 1, rolled: []}},
	]
}

cases: "a sort that fails is a failed sweep, not an empty one": {
	suite: "daprheal"
	steps: [
		{call: "daprheal.run", args: [{pods: [_bare], rs: _rs, failSort: true}], holds: {code: 1, rolled: []}},
		{pick: ["err"], matches: "could not be sorted"},
	]
}

cases: "the injector is read only when a pod is old enough to roll, and a failed read is its own error": {
	suite: "daprheal"
	steps: [
		{call: "daprheal.run", args: [{pods: [_bare], rs: _rs, injectorError: true}], holds: {code: 1, rolled: []}},
		{pick: ["err"], matches: "injector .* could not be read"},
		{call: "daprheal.run", args: [{pods: [(_bare & {ageSec: 30})], rs: _rs, injectorError: true}], holds: {code: 0, rolled: []}, why: "a young pod is not judged: the injector is not asked"},
	]
}

cases: "a forged line of the inventory cannot point a restart outside the swept namespaces nor at a malformed workload": {
	suite: "daprheal"
	steps: [
		{call: "daprheal.run", args: [{pods: [], extraOut: "other-ns|forged|Running||2020-01-01T00:00:00Z|StatefulSet/victim@11111111-2222-3333-4444-555555555555|app,|66666666-7777-8888-9999-000000000000\n"}], holds: {code: 1, rolled: []}, why: "an owner name with a newline in it ends a line and starts another, in a namespace nobody listed"},
		{pick: ["err"], matches: "'other-ns' is not a swept namespace"},
		{call: "daprheal.run", args: [{pods: [], extraOut: "aprende|forged|Running||2020-01-01T00:00:00Z|StatefulSet/Bad_Name@11111111-2222-3333-4444-555555555555|app,|66666666-7777-8888-9999-000000000000\n"}], holds: {code: 1, rolled: []}, why: "a name Kubernetes would not write"},
		{call: "daprheal.run", args: [{pods: [], extraOut: "aprende|forged|Running||2020-01-01T00:00:00Z|StatefulSet/ok@not-a-uid|app,|66666666-7777-8888-9999-000000000000\n"}], holds: {code: 1, rolled: []}, why: "a uid that is not 36 characters of hex and dashes"},
		{pick: ["err"], matches: "an owner or uid that is not a workload's name and a uid"},
	]
}

cases: "a pod the attempt covered, still bare past the cooldown, is an error, not a roll every cooldown; a pod it did not cover is a new attempt, whatever its age against the first cooldown": {
	suite: "daprheal"
	steps: [
		{call: "daprheal.run", args: [{pods: [_bare], rs: _rs, marks: {"aprende.Deployment.aprende-flagd": 45}}], holds: {code: 1, rolled: [], marked: ["aprende.Deployment.aprende-flagd"]}, why: "the pod the attempt covered is still bare: the roll landed and did not fix it"},
		{pick: ["err"], matches: "a pod it covered is still without its sidecar"},
		{call: "daprheal.run", args: [{pods: [(_bare & {name: "replacement", ageSec: 1200})], rs: _rs, marks: {"aprende.Deployment.aprende-flagd": 45}, markPods: {"aprende.Deployment.aprende-flagd": ["old-pod"]}}], holds: {code: 0, rolled: ["aprende/Deployment/aprende-flagd"]}, why: "a repaired pod evicted and replaced bare 20 minutes ago, 25 minutes after the first attempt (inside its cooldown): with the cooldown over and the injector ready it is repaired, not suppressed for ever"},
		{call: "daprheal.run", args: [{pods: [(_bare & {name: "replacement", ageSec: 1200})], rs: _rs, marks: {"aprende.Deployment.aprende-flagd": 45}, markPods: {"aprende.Deployment.aprende-flagd": ["old-pod"]}, injector: ""}], holds: {code: 1, rolled: []}, why: "the injector must be ready: a restart while it is down only makes more bare pods"},
	]
}

cases: "an older mark (no attempt in it) is honoured by its time: waited out inside the cooldown, replaced after it": {
	suite: "daprheal"
	steps: [
		{call: "daprheal.run", args: [{pods: [_bare], rs: _rs, oldMarks: {"aprende.Deployment.aprende-flagd": 5}}], holds: {code: 0, rolled: []}, why: "rolled 5 minutes ago by the version before this one"},
		{pick: ["out"], matches: "older mark, rolled less than 30 minutes ago: waiting"},
		{call: "daprheal.run", args: [{pods: [_bare], rs: _rs, oldMarks: {"aprende.Deployment.aprende-flagd": 45}}], holds: {code: 0, rolled: ["aprende/Deployment/aprende-flagd"]}},
	]
}

cases: "a mark that cannot be read is no mark that is dropped: the workload is left alone and the run fails": {
	suite: "daprheal"
	steps: [
		{call: "daprheal.run", args: [{pods: [_bare], rs: _rs, markIsDir: ["aprende.Deployment.aprende-flagd"]}], holds: {code: 1, rolled: []}, why: "sed could not read it: that was read as an old mark, dropped, and the workload rolled"},
		{pick: ["err"], matches: "could not be read: not rolled"},
	]
}

cases: "a mark's file is flushed before it is renamed and the folder after, and its temporary name is no workload's": {
	suite: "daprheal"
	steps: [
		{call: "daprheal.run", args: [{pods: [_bare], rs: _rs}], holds: {code: 0, rolled: ["aprende/Deployment/aprende-flagd"], marked: ["aprende.Deployment.aprende-flagd"]}},
		{pick: ["syncs.length", "syncs.0", "syncs.1"], matches: "^4,<dir>/state/\\.tmp\\.[0-9]+,<dir>/state$"},
	]
}

cases: "an attempt sent again refreshes the mark's time, so its cooldown starts when it landed": {
	suite: "daprheal"
	steps: [
		{call: "daprheal.run", args: [{pods: [_bare], rs: _rs, marks: {"aprende.Deployment.aprende-flagd": 45}, markGeneration: {"aprende.Deployment.aprende-flagd": null}, attempt: {"aprende/Deployment/aprende-flagd": null}}], holds: {code: 0, rolled: ["aprende/Deployment/aprende-flagd"], markAges: {"aprende.Deployment.aprende-flagd": 0}}, why: "45 minutes old before, now"},
	]
}

cases: "a mark whose id is not one of ours is never patched, and a sweep that finds the lock held ends clean": {
	suite: "daprheal"
	steps: [
		{call: "daprheal.run", args: [{pods: [_bare], rs: _rs, marks: {"aprende.Deployment.aprende-flagd": 45}, markAttempt: {"aprende.Deployment.aprende-flagd": "x\"y"}, attempt: {"aprende/Deployment/aprende-flagd": null}}], holds: {code: 1, rolled: []}},
		{pick: ["err"], matches: "not one of ours"},
		{call: "daprheal.run", args: [{pods: [_bare], rs: _rs, lockHeld: true}], holds: {code: 0, rolled: []}, why: "another sweep runs: this one reads and rolls nothing"},
		{pick: ["out"], matches: "another sweep holds"},
	]
}

cases: "bare pods of a later revision (the template changed since the attempt) are a new incident, though made inside the cooldown and carrying its annotation": {
	suite: "daprheal"
	steps: [
		{call: "daprheal.run", args: [{pods: [(_bare & {name: "later", ageSec: 1200})], rs: _rs, marks: {"aprende.Deployment.aprende-flagd": 45}, generation: {"aprende/Deployment/aprende-flagd": 9}, template: {"aprende/Deployment/aprende-flagd": "t2"}}], holds: {code: 0, rolled: ["aprende/Deployment/aprende-flagd"]}, why: "the template is another one than the attempt acknowledged: another rollout since. Made 20 minutes ago, inside the attempt's window by the clock: the old rule failed this for ever"},
		{pick: ["out"], matches: "template changed since its last attempt"},
		{call: "daprheal.run", args: [{pods: [(_bare & {name: "later", ageSec: 120})], rs: _rs, marks: {"aprende.Deployment.aprende-flagd": 5}, generation: {"aprende/Deployment/aprende-flagd": 9}, template: {"aprende/Deployment/aprende-flagd": "t2"}}], holds: {code: 0, rolled: []}, why: "the cooldown is the clock's only part: inside it, wait"},
		{call: "daprheal.run", args: [{pods: [_bare], rs: _rs, marks: {"aprende.Deployment.aprende-flagd": 5}, attempt: {"aprende/Deployment/aprende-flagd": null}, generation: {"aprende/Deployment/aprende-flagd": 9}, template: {"aprende/Deployment/aprende-flagd": "t2"}}], holds: {code: 0, rolled: []}, why: "a rollback that took the annotation off an acknowledged attempt is not an undelivered request: it is not sent again"},
	]
}

cases: "an attempt that landed but was never acknowledged is acknowledged at the workload's template, and keeps its time": {
	suite: "daprheal"
	steps: [
		{call: "daprheal.run", args: [{pods: [_bare], rs: _rs, marks: {"aprende.Deployment.aprende-flagd": 5}, markGeneration: {"aprende.Deployment.aprende-flagd": null}}], holds: {code: 0, rolled: []}},
		{pick: ["acknowledged"], expect: [["aprende.Deployment.aprende-flagd"]]},
	]
}

cases: "a workload that has no bare pod but is still rolling out keeps its mark; a recovered or removed one loses it; an unreadable one keeps it and fails the run": {
	suite: "daprheal"
	steps: [
		{call: "daprheal.run", args: [{pods: [], rs: _rs, marks: {"aprende.Deployment.aprende-flagd": 5}, rollout: {"aprende/Deployment/aprende-flagd": "pending"}}], holds: {code: 0, rolled: [], marked: ["aprende.Deployment.aprende-flagd"]}, why: "a Recreate rollout: the old pod is terminating (not counted) and its replacement does not exist yet"},
		{pick: ["out"], matches: "still rolling out"},
		{call: "daprheal.run", args: [{pods: [(_bare & {ns: "bonk", name: "bonk-crud-0", owner: "StatefulSet/bonk-crud", containers: ["crud"]})], marks: {"aprende.Deployment.aprende-flagd": 5, "bonk.StatefulSet.bonk-crud": 5}, rollout: {"aprende/Deployment/aprende-flagd": "pending"}}], holds: {marked: ["aprende.Deployment.aprende-flagd", "bonk.StatefulSet.bonk-crud"]}, why: "the per-workload prune is the same: another workload being bare is not recovery"},
		{call: "daprheal.run", args: [{pods: [], rs: _rs, marks: {"aprende.Deployment.aprende-flagd": 5}}], holds: {code: 0, marked: []}, why: "ready and updated as wanted: recovered"},
		{call: "daprheal.run", args: [{pods: [], rs: _rs, marks: {"aprende.Deployment.aprende-flagd": 5}, rollout: {"aprende/Deployment/aprende-flagd": "gone"}}], holds: {code: 0, marked: []}, why: "the workload is gone: its mark goes"},
		{call: "daprheal.run", args: [{pods: [], rs: _rs, marks: {"aprende.Deployment.aprende-flagd": 5}, rollout: {"aprende/Deployment/aprende-flagd": "unreadable"}}], holds: {code: 1, marked: ["aprende.Deployment.aprende-flagd"]}},
	]
}

cases: "a mark of a live workload goes only when the pods read now are the wanted number, each with daprd": {
	suite: "daprheal"
	steps: [
		{call: "daprheal.run", args: [{pods: [], marks: {"aprende.Deployment.aprende-flagd": 5}, live: {"aprende/Deployment/aprende-flagd": ["Running|flagd,daprd,", "Running|flagd,"]}}], holds: {code: 0, marked: ["aprende.Deployment.aprende-flagd"]}, why: "the controller's counts say Ready, but a replacement the first pod list never held runs without daprd"},
		{pick: ["out"], matches: "1 without daprd, in the pods read now: its mark stays"},
		{call: "daprheal.run", args: [{pods: [], marks: {"aprende.Deployment.aprende-flagd": 5}, live: {"aprende/Deployment/aprende-flagd": ["deleting|flagd,daprd,", "deleting|flagd,daprd,"]}}], holds: {code: 0, marked: ["aprende.Deployment.aprende-flagd"]}, why: "only terminating pods: the replacements are not observed"},
		{call: "daprheal.run", args: [{pods: [], marks: {"aprende.Deployment.aprende-flagd": 5}, live: {"aprende/Deployment/aprende-flagd": ["Running|flagd,daprd,"]}}], holds: {code: 0, marked: ["aprende.Deployment.aprende-flagd"]}, why: "one live pod of two wanted"},
		{call: "daprheal.run", args: [{pods: [], marks: {"aprende.Deployment.aprende-flagd": 5}, live: {"aprende/Deployment/aprende-flagd": "unreadable"}}], holds: {code: 1, marked: ["aprende.Deployment.aprende-flagd"]}, why: "a pod list that cannot be read keeps the mark and fails the run"},
		{call: "daprheal.run", args: [{pods: [], marks: {"aprende.Deployment.aprende-flagd": 5}, live: {"aprende/Deployment/aprende-flagd": "expressions"}}], holds: {code: 1, marked: ["aprende.Deployment.aprende-flagd"]}, why: "a selector the sweep cannot turn into a label query is not confirmation"},
		{call: "daprheal.run", args: [{pods: [], marks: {"aprende.Deployment.aprende-flagd": 5}, live: {"aprende/Deployment/aprende-flagd": ["Running|flagd,", "Running|init,flagd,daprd,"]}}], holds: {code: 0, marked: ["aprende.Deployment.aprende-flagd"]}, why: "one of the two still has no daprd"},
		{call: "daprheal.run", args: [{pods: [], marks: {"aprende.Deployment.aprende-flagd": 5}, live: {"aprende/Deployment/aprende-flagd": ["Running|flagd,daprd,", "Running|flagd,", "Succeeded|job,"]}}], holds: {code: 0, marked: ["aprende.Deployment.aprende-flagd"]}, why: "a finished pod is not counted, so the two live ones are one bare"},
		{call: "daprheal.run", args: [{pods: [], marks: {"aprende.Deployment.aprende-flagd": 5}, live: {"aprende/Deployment/aprende-flagd": ["Running|flagd,daprd,", "Running|flagd,daprd,", "deleting|flagd,"]}}], holds: {code: 0, marked: []}, why: "two live pods with daprd and a terminating one: recovered"},
	]
}

cases: "a surge rollout (ready and updated as wanted, one old pod still counted in status.replicas) keeps the mark and is no error": {
	suite: "daprheal"
	steps: [
		{call: "daprheal.run", args: [{pods: [], marks: {"aprende.Deployment.aprende-flagd": 5}, rollout: {"aprende/Deployment/aprende-flagd": "surge"}}], holds: {code: 0, marked: ["aprende.Deployment.aprende-flagd"], err: ""}, why: "replicas 2, maxSurge 1: readyReplicas 2, updatedReplicas 2, replicas 3"},
		{pick: ["out"], matches: "still rolling out"},
	]
}

cases: "only the pods the workload owns are counted: another workload's, matched by an overlapping selector, is not; more pods than wanted fail the run": {
	suite: "daprheal"
	steps: [
		{call: "daprheal.run", args: [{pods: [], marks: {"bonk.StatefulSet.bonk-crud": 5}, live: {"bonk/StatefulSet/bonk-crud": ["Running|crud,daprd,|StatefulSet@OWN", "Running|crud,daprd,|StatefulSet@OWN", "Running|other,|StatefulSet@11111111-2222-3333-4444-555555555555"]}}], holds: {code: 0, marked: []}, why: "another StatefulSet's pod is not this one's: two own pods with daprd, as wanted"},
		{call: "daprheal.run", args: [{pods: [], marks: {"aprende.Deployment.aprende-flagd": 5}, live: {"aprende/Deployment/aprende-flagd": ["Running|flagd,daprd,", "Running|flagd,daprd,", "Running|flagd,daprd,"]}}], holds: {code: 1, marked: ["aprende.Deployment.aprende-flagd"]}, why: "three live pods for two wanted: said, not silent"},
		{pick: ["err"], matches: "3 live pod\\(s\\) its selector names, 2 wanted"},
		{call: "daprheal.run", args: [{pods: [], marks: {"aprende.Deployment.aprende-flagd": 5}, live: {"aprende/Deployment/aprende-flagd": ["Running|flagd,daprd,", "Running|flagd,daprd,", "Running|x,|Job@abc"]}}], holds: {code: 0, marked: []}, why: "a pod a Job owns is not a Deployment's"},
	]
}

cases: "an incident is rolled twice at most: a replacement the roll made, bare with a ready injector, fails the run on the third sweep": {
	suite: "daprheal"
	steps: [
		{call: "daprheal.run", args: [{pods: [(_bare & {name: "replacement", ageSec: 1200})], rs: _rs, marks: {"aprende.Deployment.aprende-flagd": 45}, markPods: {"aprende.Deployment.aprende-flagd": ["old-pod"]}, markAttempts: {"aprende.Deployment.aprende-flagd": 2}}], holds: {code: 1, rolled: [], marked: ["aprende.Deployment.aprende-flagd"]}, why: "the mark covers only the pods from before the roll; the bare pod is the roll's replacement; two attempts made: no third"},
		{pick: ["err"], matches: "rolled 2 times for this incident"},
		{call: "daprheal.run", args: [{pods: [(_bare & {name: "replacement", ageSec: 1200})], rs: _rs, marks: {"aprende.Deployment.aprende-flagd": 45}, markPods: {"aprende.Deployment.aprende-flagd": ["old-pod"]}, markAttempts: {"aprende.Deployment.aprende-flagd": 1}}], holds: {code: 0, rolled: ["aprende/Deployment/aprende-flagd"]}, why: "the first attempt: a second is allowed"},
		{pick: ["attempts"], expect: [{"aprende.Deployment.aprende-flagd": 2}]},
		{call: "daprheal.run", args: [{pods: [(_bare & {name: "replacement", ageSec: 1200})], rs: _rs, marks: {"aprende.Deployment.aprende-flagd": 45}, markPods: {"aprende.Deployment.aprende-flagd": ["old-pod"]}, markAttempts: {"aprende.Deployment.aprende-flagd": 2}, generation: {"aprende/Deployment/aprende-flagd": 9}, template: {"aprende/Deployment/aprende-flagd": "t2"}}], holds: {code: 0, rolled: ["aprende/Deployment/aprende-flagd"]}, why: "a later revision starts its own count"},
		{pick: ["attempts"], expect: [{"aprende.Deployment.aprende-flagd": 1}]},
	]
}

cases: "a lock error is an error and only contention is a clean skip; a creation time that cannot be read fails the sweep and prunes nothing": {
	suite: "daprheal"
	steps: [
		{call: "daprheal.run", args: [{pods: [_bare], rs: _rs, lockError: true}], holds: {code: 1, rolled: []}},
		{pick: ["err"], matches: "flock on .* failed"},
		{call: "daprheal.run", args: [{pods: [(_bare & {name: "odd", created: "yesterday"})], rs: _rs, marks: {"aprende.Deployment.aprende-flagd": 5}}], holds: {code: 1, rolled: [], marked: ["aprende.Deployment.aprende-flagd"]}, why: "an age that cannot be read was read as 'old enough to roll'"},
		{pick: ["err"], matches: "creation time 'yesterday' cannot be read"},
	]
}

cases: "a ReplicaSet name that is not a name is never an argument, and the ReplicaSet found must be the one the pod names": {
	suite: "daprheal"
	steps: [
		{call: "daprheal.run", args: [{pods: [(_bare & {owner: "ReplicaSet/--all"})], rs: _rs}], holds: {code: 1, rolled: []}},
		{pick: ["err"], matches: "its ReplicaSet name is not a name"},
		{call: "daprheal.run", args: [{pods: [(_bare & {ownerUid: "11111111-2222-3333-4444-555555555555"})], rs: _rs}], holds: {code: 1, rolled: []}, why: "a stale reference, or one a pod writer supplied: the ReplicaSet now of that name is another's"},
		{pick: ["err"], matches: "is not the one the pod names"},
	]
}

cases: "a sweep that finds the lock held is clean while the holder is young and an error once it has held the lock past the cooldown": {
	suite: "daprheal"
	steps: [
		{call: "daprheal.run", args: [{pods: [_bare], rs: _rs, lockHeld: true, lockAge: 5}], holds: {code: 0, rolled: []}, why: "a sweep that runs long is not an error"},
		{pick: ["out"], matches: "another sweep holds"},
		{call: "daprheal.run", args: [{pods: [_bare], rs: _rs, lockHeld: true, lockAge: 45}], holds: {code: 1, rolled: []}, why: "the cooldown is 30 minutes: a holder this old is hung, and every later run saying 'nothing to do' hid it"},
		{pick: ["err"], matches: "held .* for 45 minutes, past the cooldown of 30: it is hung"},
		{call: "daprheal.run", args: [{pods: [_bare], rs: _rs, lockHeld: true, lockAge: 45, cooldown: 60}], holds: {code: 0, rolled: []}, why: "the cooldown is the node's: 45 minutes is young for a 60 minute one"},
	]
}

cases: "the sweep that takes the lock stamps it, so the next one reads the holder's start and not the last sweep's": {
	suite: "daprheal"
	steps: [
		{call: "daprheal.run", args: [{pods: [_bare], rs: _rs, lockAge: 600}], holds: {code: 0, rolled: ["aprende/Deployment/aprende-flagd"], lockMinutes: 0}, why: "ten hours since the last sweep: a contender would have read that and called this one hung"},
	]
}

cases: "a temporary mark left by a cut write is removed, and one that cannot be removed fails the run": {
	suite: "daprheal"
	steps: [
		{call: "daprheal.run", args: [{pods: [], strayTmp: [".tmp.4242"]}], holds: {code: 0, marked: []}, why: "the marks' globs skip dot files: it would stay for ever"},
		{call: "daprheal.run", args: [{pods: [(_bare & {ns: "bonk", name: "bonk-crud-0", owner: "StatefulSet/bonk-crud", containers: ["crud"]})], strayTmp: [".tmp.4242", ".tmp.77"], marks: {"aprende.Deployment.aprende-flagd": 45, "bonk.StatefulSet.bonk-crud": 5}}], holds: {code: 0, rolled: [], marked: ["bonk.StatefulSet.bonk-crud"]}, why: "with a bare pod elsewhere too: the stale mark is pruned, the live one stays, the temporaries go"},
		{call: "daprheal.run", args: [{pods: [], strayTmp: [".tmp.4242"], readonlyState: true}], holds: {code: 1, marked: [".tmp.4242"]}},
		{pick: ["err"], matches: "temporary marks .* could not be removed"},
	]
}

cases: "--dry-run leaves a temporary mark where it is": {
	suite: "daprheal"
	steps: [
		{call: "daprheal.run", args: [{pods: [], strayTmp: [".tmp.4242"], args: ["--dry-run"]}], holds: {code: 0, marked: [".tmp.4242"]}, why: "a dry run changes nothing"},
	]
}

cases: "a failed sync of a mark's file fails the write, and only a sync that takes no files falls back to a plain one": {
	suite: "daprheal"
	steps: [
		{call: "daprheal.run", args: [{pods: [_bare], rs: _rs, syncFails: true}], holds: {code: 1, rolled: [], marked: []}, why: "an I/O error on the file was covered by a plain sync that worked: the mark was renamed over a name it was not on the disk for"},
		{pick: ["err"], matches: "Input/output error(.|\n)*cannot be written: not rolled"},
		{call: "daprheal.run", args: [{pods: [_bare], rs: _rs, syncFolderFails: true}], holds: {code: 1, rolled: [], marked: ["aprende.Deployment.aprende-flagd"]}, why: "the file is flushed and the folder is not: the rename is not known to be on the disk, so nothing is rolled"},
		{pick: ["err"], matches: "syncing the folder(.|\n)*cannot be written: not rolled"},
		{call: "daprheal.run", args: [{pods: [_bare], rs: _rs, syncPlain: true}], holds: {code: 0, rolled: ["aprende/Deployment/aprende-flagd"], marked: ["aprende.Deployment.aprende-flagd"]}, why: "BSD's sync takes no file: a plain one is all there is"},
		{pick: ["syncs"], expect: [[""]], why: "every flush was a plain sync, none was given a file"},
	]
}

cases: "a pod whose uid is not a uid is not judged, fails the run and prunes nothing": {
	suite: "daprheal"
	steps: [
		{call: "daprheal.run", args: [{pods: [_bare, (_bare & {name: "odd", uid: "not-a-uid"})], rs: _rs}], holds: {code: 1, rolled: ["aprende/Deployment/aprende-flagd"]}, why: "the pod that cannot be judged fails the run; a good bare pod beside it is still repaired"},
		{call: "daprheal.run", args: [{pods: [(_bare & {uid: "not-a-uid"})], rs: _rs, marks: {"aprende.Deployment.aprende-flagd": 5}}], holds: {code: 1, rolled: [], marked: ["aprende.Deployment.aprende-flagd"]}, why: "its mark covers pods by uid: a text that is no uid is compared with nothing"},
		{pick: ["err"], matches: "its uid 'not-a-uid' is not a uid"},
	]
}

_sidecarID: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
cases: "only the previously ready sidecar stalled across sweeps is stopped": {
	suite: "daprheal"
	steps: [
		{call: "daprheal.sweeps", args: [[{ready: true}, {}, {at: 419}]], holds: {codes: [0, 0, 0], stops: []}},
		{call: "daprheal.sweeps", args: [[{ready: true}, {}, {at: 420}, {id: "b", ready: true}, {id: "b"}, {id: "b"}]], holds: {codes: [0, 0, 0, 0, 0, 0], stops: [_sidecarID]}, why: "the grace elapsed, and the replacement inherits the workload cooldown"},
		{call: "daprheal.sweeps", args: [[{ready: true}, {}, {dry: true}, {}]], holds: {codes: [0, 0, 0, 0], events: ["flush - 0 100900", "stop"], stops: [_sidecarID]}},
		{pick: ["output", 2], matches: "would stop sample/demo-abc-x daprd"},
		{call: "daprheal.sweeps", args: [[{ready: true}, {}, {}, {at: 3000}, {at: 3300}]], holds: {stops: [_sidecarID]}, why: "no second stop of the same incident after cooldown"},
	]
}

cases: "startup, opt-out, transient errors and a changed sidecar do not qualify": {
	suite: "daprheal"
	steps: [
		{call: "daprheal.sweeps", args: [[{}, {}, {}]], holds: {codes: [0, 0, 0], stops: []}},
		for guard in [{off: true}, {deleting: true}, {id: "b"}, {ready: true}, {http: 204}, {errorCode: "OTHER"}, {message: "dapr is not ready: [placement]"}] {
			{call: "daprheal.sweeps", args: [[{ready: true}, {}, guard]], holds: {codes: [0, 0, 0], stops: []}}
		},
	]
}

cases: "an ineligible snapshot breaks the streak without failing the sweep": {
	suite: "daprheal"
	steps: [
		for guard in [{appDown: true}, {rolling: true}, {surge: true}, {scale: 2}, {disabled: true}, {replaced: true}, {restarted: true}] {
			{call: "daprheal.sweeps", args: [[{ready: true}, {}, guard, {}]], holds: {codes: [0, 0, 0, 0], stops: []}}
		},
		{call: "daprheal.sweeps", args: [[{ready: true}, {}, {newPod: true, rolling: true}, {newPod: true}, {newPod: true}]], holds: {codes: [0, 0, 0, 0, 0], stops: []}, why: "resetting a streak never transfers readiness to another pod"},
	]
}

cases: "a damaged observation forgets readiness and starts a fresh cooldown": {
	suite: "daprheal"
	steps: [for damage in [{record: ""}, {record: "broken record 08 0\n"}, {unreadable: true}] {
		{call: "daprheal.sweeps", args: [[{ready: true}, {}, damage, {ready: true}, {}, {}, {at: 2400}, {at: 2520}]], holds: {codes: [0, 0, 0, 0, 0, 0, 0, 0], events: ["flush - 0 102520", "stop"], stops: [_sidecarID]}}
	}]
}

cases: "a failed cross-check blocks the sidecar stop and reports the uncertainty": {
	suite: "daprheal"
	steps: [for guard in [{unavailable: true}, {invalid: true}, {outage: true}, {timeout: true}, {wrong: true}, {wrongUid: true}, {wrongNamespace: true}, {stale: true}] {
		{call: "daprheal.sweeps", args: [[{ready: true}, {}, guard, {}]], holds: {codes: [0, 0, 1, 0], stops: []}}
	}]
}

// PRONTO-2235: a workload's template is what tells a new revision from the roll's own replacements, its uid what tells it from a workload of the
// same name that was deleted, and a rollout is over when no old pod is left.
_hw: "aprende.Deployment.aprende-flagd"
_hwk: "aprende/Deployment/aprende-flagd"
_sts: "bonk.StatefulSet.bonk-crud"
_stsk: "bonk/StatefulSet/bonk-crud"
_stslive: {(_stsk): ["Running|crud,daprd,|StatefulSet@OWN", "Running|crud,daprd,|StatefulSet@OWN"]}

cases: "scaling a workload is no new template: replicas and generation move on, the bare pods the roll covered are still an error, and nothing is restarted": {
	suite: "daprheal"
	steps: [
		{call: "daprheal.run", args: [{pods: [_bare], rs: _rs, marks: {(_hw): 45}, generation: {(_hwk): 9}, replicas: {(_hwk): 5}}], holds: {code: 1, rolled: [], marked: [_hw]}, why: "a manual scale or an HPA moves spec.replicas and metadata.generation; the pod template is the one the attempt was made on, so this is not a later revision and not a reason to roll again"},
		{pick: ["err"], matches: "not rolled again"},
		{call: "daprheal.run", args: [{pods: [_bare], rs: _rs, marks: {(_hw): 45}, template: {(_hwk): "t2"}}], holds: {code: 1, rolled: []}, why: "a digest that differs while the generation does not (a default field a Kubernetes upgrade added) is no new revision either"},
		{call: "daprheal.run", args: [{pods: [_bare], rs: _rs, marks: {(_hw): 45}, generation: {(_hwk): 12}, template: {(_hwk): "t2"}}], holds: {code: 0, rolled: [_hwk]}, why: "both moved: a later revision, an attempt of its own"},
		{pick: ["out"], matches: "template changed since its last attempt"},
	]
}

cases: "an acknowledged mark whose attempt annotation is gone from the workload is judged by its template, not sent again": {
	suite: "daprheal"
	steps: [
		{call: "daprheal.run", args: [{pods: [_bare], rs: _rs, marks: {(_hw): 45}, attempt: {(_hwk): null}}], holds: {code: 1, rolled: [], ids: {}}, why: "a rollback took the annotation off: the same template, a covered pod still bare: the same error, and no patch"},
		{pick: ["err"], matches: "not rolled again"},
		{call: "daprheal.run", args: [{pods: [_bare], rs: _rs, marks: {(_hw): 5}, attempt: {(_hwk): null}}], holds: {code: 0, rolled: [], ids: {}}, why: "inside the cooldown it waits"},
	]
}

cases: "the script's own patch is no new template, even when the attempt annotation is rolled back: its attempt count goes up, and the third sweep fails instead of rolling a third time": {
	suite: "daprheal"
	steps: [
		{call: "daprheal.run", args: [{pods: [_bare], rs: _rs, again: [{age: 45, rollback: true, pods: [(_bare & {name: "replacement-1", ageSec: 1200})]}, {age: 45, pods: [(_bare & {name: "replacement-2", ageSec: 1200})]}]}], holds: {code: 1, rolled: [], marked: [_hw]}, why: "the patch writes pronto.dev/dapr-heal-attempt into the template and a rollback takes it off, moving the generation: if the annotation counted, the digest and the generation would both move and the count would start again for ever"},
		{pick: ["rounds"], expect: [[{code: 0, rolled: [_hwk], attempts: {(_hw): 1}}, {code: 0, rolled: [_hwk], attempts: {(_hw): 2}}, {code: 1, rolled: [], attempts: {(_hw): 2}}]]},
	]
}

cases: "a template's identity does not depend on the order its keys come in; a template that cannot be digested rolls nothing and fails the run; a sweep with no jq or cksum fails before it reads a pod": {
	suite: "daprheal"
	steps: [
		{call: "daprheal.run", args: [{pods: [_bare], rs: _rs, marks: {(_hw): 45}, templateOrder: "reverse", generation: {(_hwk): 9}}], holds: {code: 1, rolled: []}, why: "the same template served with its keys the other way round is the same template (the generation moved, as in a scale): the covered pod is an error, not a new incident"},
		{pick: ["err"], matches: "not rolled again"},
		{call: "daprheal.run", args: [{pods: [_bare], rs: _rs, noTemplate: [_hwk]}], holds: {code: 1, rolled: [], marked: []}},
		{pick: ["err"], matches: "could not be digested: not rolled"},
		{call: "daprheal.run", args: [{pods: [], failJq: true}], holds: {code: 1, rolled: []}, why: "no bare pod at all: the sweep still fails, so a node without jq shows before an outage and not in it"},
		{pick: ["err"], matches: "jq and cksum are needed"},
		{call: "daprheal.run", args: [{pods: [_bare], rs: _rs, failCksum: true}], holds: {code: 1, rolled: [], marked: []}},
		{pick: ["err"], matches: "jq and cksum are needed"},
	]
}

cases: "a patch that lands while its answer cannot be read leaves the attempt unacknowledged, fails the run, and the next sweep acknowledges it without rolling again": {
	suite: "daprheal"
	steps: [
		{call: "daprheal.run", args: [{pods: [_bare], rs: _rs, patchNoTemplate: true, again: [{age: 5, pods: [_bare]}]}], holds: {code: 0, rolled: [], acknowledged: [_hw], attempts: {(_hw): 1}}},
		{pick: ["rounds"], expect: [[{code: 1, rolled: [_hwk], attempts: {(_hw): 1}}, {code: 0, rolled: [], attempts: {(_hw): 1}}]]},
	]
}

cases: "a workload deleted and made again under the same name does not read the old mark": {
	suite: "daprheal"
	steps: [
		{call: "daprheal.run", args: [{pods: [_bare], rs: _rs, marks: {(_hw): 5}, markUid: {(_hw): "Deployment/an-earlier-one"}, markPods: {(_hw): ["old-pod"]}}], holds: {code: 0, rolled: [_hwk], ownedMarks: [_hw]}, why: "inside the cooldown of the old workload's roll: the new one is not waited for, and its mark is its own"},
		{pick: ["out"], matches: "is of an earlier workload of that name"},
		{call: "daprheal.run", args: [{pods: [_bare], rs: _rs, marks: {(_hw): 45}, markUid: {(_hw): "Deployment/an-earlier-one"}, markPods: {(_hw): ["old-pod"]}, markAttempts: {(_hw): 2}}], holds: {code: 0, rolled: [_hwk]}, why: "the old workload had used its two attempts: the new one starts its own count"},
		{pick: ["attempts"], expect: [{(_hw): 1}]},
		{call: "daprheal.run", args: [{pods: [_bare], rs: _rs, marks: {(_hw): 5}, markUid: {(_hw): "Deployment/an-earlier-one"}, args: ["--dry-run"]}], holds: {code: 0, rolled: [], marked: [_hw], ownedMarks: []}, why: "a dry run says it would drop the mark and drops nothing"},
		{call: "daprheal.run", args: [{pods: [_bare], rs: _rs, marks: {(_hw): 5}}], holds: {code: 0, rolled: [], ownedMarks: [_hw]}, why: "the same workload's mark is waited for, as before"},
	]
}

cases: "a mark written by the version before (a generation, no template or uid) is adopted at the workload's template, with its time and attempt count, and restarts nothing": {
	suite: "daprheal"
	steps: [
		{call: "daprheal.run", args: [{pods: [_bare], rs: _rs, marks: {(_hw): 45}, markLegacy: [_hw], markAttempts: {(_hw): 2}, generation: {(_hwk): 9}}], holds: {code: 1, rolled: [], acknowledged: [_hw], ownedMarks: [_hw], markTimes: {(_hw): 45}, attempts: {(_hw): 2}}, why: "the workload was scaled since (generation 9, the mark says 7): the old version would roll it; the adopted mark judges it by its template"},
		{pick: ["out"], matches: "of an older format: adopted"},
		{call: "daprheal.run", args: [{pods: [_bare], rs: _rs, marks: {(_hw): 5}, markLegacy: [_hw], generation: {(_hwk): 9}}], holds: {code: 0, rolled: [], acknowledged: [_hw], ownedMarks: [_hw], markTimes: {(_hw): 5}}, why: "inside the cooldown it waits, as it did"},
		{call: "daprheal.run", args: [{pods: [_bare], rs: _rs, marks: {(_hw): 5}, markLegacy: [_hw], args: ["--dry-run"]}], holds: {code: 0, rolled: [], acknowledged: [], ownedMarks: []}, why: "a dry run adopts nothing"},
	]
}

cases: "a rollout is over only when no old pod is left and the pods are available: old ready pods, pods not yet available, a DaemonSet's availability and a StatefulSet's revisions keep the mark": {
	suite: "daprheal"
	steps: [
		{call: "daprheal.run", args: [{pods: [], marks: {(_hw): 5}, rollout: {(_hwk): "oldready"}}], holds: {code: 0, marked: [_hw], err: ""}, why: "updated 2 of 2, but 3 pods counted and 3 ready: an old one is still running"},
		{call: "daprheal.run", args: [{pods: [], marks: {(_hw): 5}, rollout: {(_hwk): "unavailable"}}], holds: {code: 0, marked: [_hw], err: ""}, why: "ready 2 and updated 2, but one is not available yet (minReadySeconds)"},
		{pick: ["out"], matches: "still rolling out"},
		{call: "daprheal.run", args: [{pods: [], marks: {"bonk.DaemonSet.bonk-agent": 5}, rollout: {"bonk/DaemonSet/bonk-agent": "dsunavailable"}, live: {"bonk/DaemonSet/bonk-agent": ["Running|agent,daprd,|DaemonSet@OWN", "Running|agent,daprd,|DaemonSet@OWN"]}}], holds: {code: 0, marked: ["bonk.DaemonSet.bonk-agent"]}, why: "two pods updated and ready on two nodes, one not available"},
		{call: "daprheal.run", args: [{pods: [], marks: {"bonk.DaemonSet.bonk-agent": 5}, rollout: {"bonk/DaemonSet/bonk-agent": "dsok"}, live: {"bonk/DaemonSet/bonk-agent": ["Running|agent,daprd,|DaemonSet@OWN", "Running|agent,daprd,|DaemonSet@OWN"]}}], holds: {code: 0, marked: []}, why: "available: the mark goes"},
		{call: "daprheal.run", args: [{pods: [], marks: {(_sts): 5}, rollout: {(_stsk): "revisions"}, live: _stslive}], holds: {code: 0, marked: [_sts]}, why: "every pod updated and ready and its own, but a RollingUpdate StatefulSet's current revision is not its update revision yet"},
		{call: "daprheal.run", args: [{pods: [], marks: {(_sts): 5}, rollout: {(_stsk): "ondelete"}, live: _stslive}], holds: {code: 0, marked: []}, why: "OnDelete: the controller never moves currentRevision, so the revisions are not compared and the mark does not stay for ever"},
		{call: "daprheal.run", args: [{pods: [], marks: {(_sts): 5}, rollout: {(_stsk): "stsnoavail"}, live: _stslive}], holds: {code: 0, marked: []}, why: "a StatefulSet's availability is not read: a cluster that leaves the field empty does not keep the mark"},
		{call: "daprheal.run", args: [{pods: [], marks: {(_sts): 5}, live: _stslive}], holds: {code: 0, marked: []}, why: "settled: the mark goes"},
	]
}

// What the script itself writes into a mark: its count, its uid, its template and its generation, read back by later sweeps.
cases: "with every patch answer lost, an incident is still rolled twice at most, and then the run fails": {
	suite: "daprheal"
	steps: [
		{call: "daprheal.run", args: [{pods: [_bare], rs: _rs, patchNoTemplate: true, again: [{age: 45, pods: [(_bare & {name: "replacement-1", ageSec: 1200})]}, {age: 45, pods: [(_bare & {name: "replacement-2", ageSec: 1200})]}, {age: 45, pods: [(_bare & {name: "replacement-3", ageSec: 1200})]}, {age: 45, pods: [(_bare & {name: "replacement-4", ageSec: 1200})]}]}], holds: {code: 1, rolled: []}, why: "each roll's mark stays unacknowledged, and carries its count all the same: the next sweep acknowledges it at the workload's template and counts on from it"},
		{pick: ["rounds"], expect: [[{code: 1, rolled: [_hwk], attempts: {(_hw): 1}}, {code: 1, rolled: [_hwk], attempts: {(_hw): 2}}, {code: 1, rolled: [], attempts: {(_hw): 2}}, {code: 1, rolled: [], attempts: {(_hw): 2}}, {code: 1, rolled: [], attempts: {(_hw): 2}}]]},
	]
}

cases: "a change of the template alone, with no new generation, is no restart after the script's own patch, after a resend, and after the adoption of an old mark": {
	suite: "daprheal"
	steps: [
		{call: "daprheal.run", args: [{pods: [_bare], rs: _rs, again: [{age: 45, template: {(_hwk): "t2"}}]}], holds: {code: 1, rolled: []}, why: "the first acknowledgement holds the generation the patch made, not the one before it"},
		{pick: ["rounds"], expect: [[{code: 0, rolled: [_hwk], attempts: {(_hw): 1}}, {code: 1, rolled: [], attempts: {(_hw): 1}}]]},
		{call: "daprheal.run", args: [{pods: [_bare], rs: _rs, marks: {(_hw): 45}, markGeneration: {(_hw): null}, attempt: {(_hwk): null}, again: [{age: 45, template: {(_hwk): "t2"}}]}], holds: {code: 1, rolled: []}, why: "a resend is acknowledged at the generation its own patch made"},
		{pick: ["rounds"], expect: [[{code: 0, rolled: [_hwk], attempts: {(_hw): 1}}, {code: 1, rolled: [], attempts: {(_hw): 1}}]]},
		{call: "daprheal.run", args: [{pods: [_bare], rs: _rs, marks: {(_hw): 45}, markLegacy: [_hw], generation: {(_hwk): 9}, again: [{age: 1, template: {(_hwk): "t2"}}]}], holds: {code: 1, rolled: []}, why: "an adopted mark holds the generation the workload has, not the old one"},
		{pick: ["rounds"], expect: [[{code: 1, rolled: [], attempts: {(_hw): 1}}, {code: 1, rolled: [], attempts: {(_hw): 1}}]]},
	]
}

cases: "an unacknowledged mark holds its workload's uid and the right count, after a roll and after a resend; a resend whose answer cannot be read fails the run": {
	suite: "daprheal"
	steps: [
		{call: "daprheal.run", args: [{pods: [_bare], rs: _rs, patchNoTemplate: true}], holds: {code: 1, rolled: [_hwk], ownedMarks: [_hw], attempts: {(_hw): 1}, acknowledged: []}, why: "the answer is lost: the mark is the one written before the patch"},
		{call: "daprheal.run", args: [{pods: [(_bare & {name: "replacement", ageSec: 1200})], rs: _rs, marks: {(_hw): 45}, markPods: {(_hw): ["old-pod"]}, markAttempts: {(_hw): 1}, patchNoTemplate: true}], holds: {code: 1, rolled: [_hwk], ownedMarks: [_hw], attempts: {(_hw): 2}, acknowledged: []}, why: "the second attempt: its count is 2 even before it is acknowledged"},
		{call: "daprheal.run", args: [{pods: [_bare], rs: _rs, marks: {(_hw): 5}, markGeneration: {(_hw): null}, markAttempts: {(_hw): 2}, attempt: {(_hwk): null}}], holds: {code: 0, rolled: [_hwk], ownedMarks: [_hw], attempts: {(_hw): 2}, acknowledged: [_hw]}, why: "a resend keeps the incident's count and its uid"},
		{call: "daprheal.run", args: [{pods: [_bare], rs: _rs, marks: {(_hw): 5}, markGeneration: {(_hw): null}, markAttempts: {(_hw): 2}, attempt: {(_hwk): null}, patchNoTemplate: true}], holds: {code: 1, rolled: [_hwk], ownedMarks: [_hw], attempts: {(_hw): 2}, acknowledged: []}, why: "the resend landed and its answer is lost: not clean, not acknowledged"},
		{pick: ["err"], matches: "was sent again to aprende/Deployment/aprende-flagd, but the answer of the patch could not be read"},
	]
}

cases: "a dry run without jq fails like any other sweep": {
	suite: "daprheal"
	steps: [
		{call: "daprheal.run", args: [{pods: [_bare], rs: _rs, failJq: true, args: ["--dry-run"]}], holds: {code: 1, rolled: []}},
		{pick: ["err"], matches: "jq and cksum are needed"},
	]
}
