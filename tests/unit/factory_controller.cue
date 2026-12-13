// The controller as a Kubernetes Job (factory/controller.js, factory/actorproxy.ts's pure protocol, PRONTO-3374). Every name, token and path is an invented
// placeholder or a fact of factory/substrate.cue.
package unit

import (
	"strings"
	fy "github.com/bsoneca/pronto-plugins/factory"
)

_cRun: "11111111-2222-4333-8444-555555555555"
_cJobPending: {controllerJob: image: "localhost:30500/pronto-factory-controller@sha256:" + strings.Repeat("0", 64)}
_cSpiffe: "spiffe://cluster.local/ns/pronto-factory/sa/factory-controller"
_cRouter: {spec: template: spec: containers: [{name: "envoy", args: ["--x"]}, {name: "atenet-router", args: ["--listen=:8444", "--ingress-allowed-spiffe-ids=spiffe://cluster.local/ns/ate-system/sa/atenet-client"]}]}
_cJob: {metadata: {name: "factory-pronto-1", annotations: "pronto.dev/factory-run": _cRun}, status: {}}
_cPem: """
	-----BEGIN PRIVATE KEY-----
	AAAA
	-----END PRIVATE KEY-----
	-----BEGIN CERTIFICATE-----
	BBBB
	-----END CERTIFICATE-----
	-----BEGIN CERTIFICATE-----
	CCCC
	-----END CERTIFICATE-----
	"""

cases: {
	"factory controller: the Job's name is fixed per issue, whatever the case of the key": {suite: "factory", steps: [
		{call: "factoryrun.controllerJobName", args: ["PRONTO-3374"], expect: "factory-pronto-3374"},
		{call: "factoryrun.controllerJobName", args: ["pronto-3374"], expect: "factory-pronto-3374", why: "the same Job: a second submit for the issue is refused by the API"},
		{call: "factoryrun.controllerJobName", args: ["PRONTO-1; rm"], throws: "not an issue key"},
		{call: "factoryrun.controllerJobName", args: ["../x"], throws: "not an issue key"},
	]}
	"factory controller: the Job is the controller role, with no hostPath and no Claude Secret": {suite: "factory", steps: [
		{call: "factoryrun.controllerJobView", args: ["PRONTO-1", _cRun], holds: {
			name: "factory-pronto-1", namespace: "pronto-factory", serviceAccount: "factory-controller"
			role: "controller", podRole: "controller"
			hostPaths: 0, claudeSecret: false, tokenInEnv: false
			secretVolumes: ["github-token-bsoneca-pronto"]
			meterAudience: "factory-meter"
		}, why: "the meter's NetworkPolicy admits the label; the pod's only Secret is the scoped GitHub token"},
	]}
	"factory controller: the GitHub token is mounted read-only as a file, and the Job names the file": {suite: "factory", steps: [
		{call: "factoryrun.controllerJobView", args: ["PRONTO-1", _cRun], holds: {
			githubMount: {name: "github-token", mountPath: "/run/secrets/github", readOnly: true}
			githubKeys: [{key: "token", path: "token"}]
			tokenFileEnv: "/run/secrets/github/token"
		}},
		{call: "factoryrun.controllerJobView", args: ["PRONTO-1", _cRun, "someone/else"], holds: {secretVolumes: ["github-token-someone-else"], tokenFileEnv: "/run/secrets/github/token"}, why: "each repo has its own token Secret"},
	]}
	"factory controller: the Job is non-root, read-only, capability-free, limited, run once, and cleaned up": {suite: "factory", steps: [
		{call: "factoryrun.controllerJobView", args: ["PRONTO-1", _cRun], holds: {
			nonRoot: true, readOnlyRoot: true, noEscalation: true, dropsAll: ["ALL"]
			limits: ["cpu", "memory"], requests: ["cpu", "memory"]
			backoffLimit: 0, restartPolicy: "Never", ttl: true
			emptyDirs: ["work", "tmp"]
			ateAudience: "api.ate-system.svc"
		}},
	]}
	"factory controller: the Job runs `run` for the issue on the cloned repo and passes the submit flags through": {suite: "factory", steps: [
		{call: "factoryrun.controllerJobView", args: ["pronto-7", _cRun, "bsoneca/pronto", ["--cap", "2", "--dry-admit"]], holds: {
			args: ["run", "PRONTO-7", "--repo-slug", "bsoneca/pronto", "--skip-devflow", "--cap", "2", "--dry-admit"]
			annotatedRun: _cRun
		}},
	]}
	"factory controller: a Job is refused for a bad run id, repo name or image host": {suite: "factory", steps: [
		{call: "factoryrun.controllerJobError", args: ["PRONTO-1", "run id", "bsoneca/pronto"], expect: "invalid run id: run id"},
		{call: "factoryrun.controllerJobError", args: ["PRONTO-1", _cRun, "bsoneca/pronto/../x"], expect: "not a GitHub repo name (owner/name): bsoneca/pronto/../x"},
		{call: "factoryrun.controllerJobError", args: ["PRONTO-1", _cRun, "bsoneca/pronto", "evil.example/x@sha256:" + strings.Repeat("a", 64)], expect: "controller image: evil.example/x@sha256:\(strings.Repeat("a", 64)) must start with localhost:30500/ (the in-cluster registry)", why: "a registry other than the factory's is refused"},
	]}
	"factory controller: the placeholder image is pending, a pinned digest is not": {suite: "factory", steps: [
		{call: "factoryrun.controllerImagePending", args: [_cJobPending], expect: true},
		{call: "factoryrun.controllerImagePending", args: [{controllerJob: image: "localhost:30500/pronto-factory-controller@sha256:" + strings.Repeat("a", 64)}], expect: false},
	]}
	"factory controller: the transport is the pod's in the cluster, else a host kubectl, else the VM's": {suite: "factory", steps: [
		{call: "factoryrun.selectTransport", args: [{inCluster: true, hostOk: true, vmOk: true}], expect: "incluster", why: "no colima ssh, no port-forward in the pod"},
		{call: "factoryrun.selectTransport", args: [{inCluster: false, hostOk: true, vmOk: true}], expect: "host"},
		{call: "factoryrun.selectTransport", args: [{inCluster: false, hostOk: false, vmOk: true}], expect: "colima"},
		{call: "factoryrun.selectTransport", args: [{inCluster: false}], expect: null},
		{call: "factoryrun.inClusterObject", args: [{PRONTO_FACTORY_INCLUSTER: "1", KUBERNETES_SERVICE_HOST: "10.0.0.1"}], expect: true},
		{call: "factoryrun.inClusterObject", args: [{PRONTO_FACTORY_INCLUSTER: "1"}], expect: false, why: "the flag alone is not a cluster"},
		{call: "factoryrun.inClusterObject", args: [{KUBERNETES_SERVICE_HOST: "10.0.0.1"}], expect: false, why: "a cluster alone is not the controller"},
	]}
	"factory controller: the ate CLI gets the API address and the projected token in the pod, and nothing else changes": {suite: "factory", steps: [
		{call: "factoryrun.inclusterArgs", args: [["ate", "get", "actors", "-a", "pronto-factory"], "/run/factory/ate/token"], expect: ["ate", "--endpoint=api.ate-system.svc:443", "--token-file=/run/factory/ate/token", "get", "actors", "-a", "pronto-factory"]},
		{call: "factoryrun.inclusterArgs", args: [["get", "pods", "-n", "pronto-factory"], "/run/factory/ate/token"], expect: ["get", "pods", "-n", "pronto-factory"]},
		{call: "factoryrun.inclusterMeterUrl", args: [], expect: "http://factory-meter.pronto-factory.svc.cluster.local:8081"},
	]}
	"factory controller: the controller's RBAC is namespaced, with Secrets only in the run keys' namespace": {suite: "factory", steps: [
		{call: "factoryrun.rbacView", args: [], holds: {
			kinds: ["Role", "RoleBinding", "ServiceAccount"], clusterWide: 0
			secretsOutsideRunKeys: 0, wildcards: false
			runKeysSecretVerbs: ["create", "delete", "get", "list"]
			bindings: [{namespace: "pronto-factory-runkeys", role: "factory-controller-run-keys", subjects: ["pronto-factory/factory-controller"]}, {namespace: "pronto-factory", role: "factory-controller-issue-board", subjects: ["pronto-factory/factory-controller"]}, {namespace: "pronto-factory", role: "factory-controller-meter-and-pools", subjects: ["pronto-factory/factory-controller"]}, {namespace: "pronto-factory", role: "factory-controller-worker-pods", subjects: ["pronto-factory/factory-controller"]}]
		}, why: "TokenReview stays the meter's; nothing in ate-system; no nodes"},
		{call: "factoryrun.rbacView", args: [], holds: {roles: [
			{namespace: "pronto-factory-runkeys", rules: [{apiGroups: [""], resources: ["secrets"], verbs: ["get", "list", "create", "delete"]}]},
			{namespace: "pronto-factory", rules: [{apiGroups: [""], resources: ["configmaps"], verbs: ["get"]}]},
			{namespace: "pronto-factory", rules: [
				{apiGroups: ["apps"], resources: ["deployments"], verbs: ["get"], resourceNames: ["factory-meter"]},
				{apiGroups: ["ate.dev"], resources: ["workerpools"], verbs: ["get", "list"]},
			]},
			{namespace: "pronto-factory", rules: [{apiGroups: [""], resources: ["pods"], verbs: ["get", "list"]}]},
		]}},
		{call: "factoryrun.rbacView", args: [], holds: {wildcards: false, secretsOutsideRunKeys: 0, clusterWide: 0}, why: "the worker-pods Role (PRONTO-3764) reads pods by get and list only: no pods/log, no exec, no wildcard"},
	]}
	"factory controller: the board gate reads one ConfigMap verb, get, in the controller's namespace, and no wildcard (PRONTO-3642)": {suite: "factory", steps: [
		{call: "factoryrun.rbacView", args: [], holds: {wildcards: false, secretsOutsideRunKeys: 0, clusterWide: 0}},
		{call: "factoryrun.rbacView", args: [], holds: {roles: [{namespace: "pronto-factory-runkeys", rules: [{apiGroups: [""], resources: ["secrets"], verbs: ["get", "list", "create", "delete"]}]}, {namespace: "pronto-factory", rules: [{apiGroups: [""], resources: ["configmaps"], verbs: ["get"]}]}, {namespace: "pronto-factory", rules: [{apiGroups: ["apps"], resources: ["deployments"], resourceNames: ["factory-meter"], verbs: ["get"]}, {apiGroups: ["ate.dev"], resources: ["workerpools"], verbs: ["get", "list"]}]}, {namespace: "pronto-factory", rules: [{apiGroups: [""], resources: ["pods"], verbs: ["get", "list"]}]}]}, why: "the whole of what the gate may read; a `*` anywhere would show as wildcards"},
	]}
	"factory controller: the board gate starts no actor until submit says moved, ends on lost, failed, or silence past the limit (PRONTO-3642)": {suite: "factory", steps: [
		{call: "factoryrun.boardGate", args: ["moved", 0, 600], expect: {action: "go"}},
		{call: "factoryrun.boardGate", args: ["lost", 10, 600], holds: {action: "end"}, why: "another session holds the issue"},
		{call: "factoryrun.boardGate", args: ["failed", 10, 600], holds: {action: "end"}},
		{call: "factoryrun.boardGate", args: [null, 5, 600], expect: {action: "wait"}, why: "submit has not said yet"},
		{call: "factoryrun.boardGate", args: ["", 599, 600], expect: {action: "wait"}},
		{call: "factoryrun.boardGate", args: [null, 600, 600], holds: {action: "end"}, why: "past the limit: submit never answered"},
		{call: "factoryrun.boardMoveOutcome", args: [{ok: true, stdout: "ACME-1 Ready → Implementing"}], expect: "moved"},
		{call: "factoryrun.boardMoveOutcome", args: [{ok: false, stdout: "ACME-1 is no longer Ready (Implementing): another pull took it", stderr: ""}], expect: "lost"},
		{call: "factoryrun.boardMoveOutcome", args: [{ok: false, stdout: "ACME-1 waits: lane full", stderr: ""}], expect: "other"},
	]}
	"factory controller: a refusal is read only from its marker line, and a Backlog move needs a moved board and no PR (PRONTO-3642)": {suite: "factory", steps: [
		{call: "factoryrun.refusalLine", args: ["attempt-limit", "implement attempt limit reached (3/3)"], expect: "PRONTO_FACTORY_REFUSED {\"reason\":\"attempt-limit\",\"text\":\"implement attempt limit reached (3/3)\"}"},
		{call: "factoryrun.parseRefusal", args: ["PRONTO_FACTORY_REFUSED {\"reason\":\"issue-cap\",\"text\":\"issue cap exhausted\"}"], expect: {reason: "issue-cap", text: "issue cap exhausted"}},
		{call: "factoryrun.parseRefusal", args: ["[pod] PRONTO_FACTORY_REFUSED {\"reason\":\"other\",\"text\":\"x\"}"], expect: {reason: "other", text: "x"}},
		{call: "factoryrun.parseRefusal", args: ["PRONTO_FACTORY_REFUSED {not json"], expect: null, why: "a line whose JSON does not parse is ignored"},
		{call: "factoryrun.parseRefusal", args: ["PRONTO_FACTORY_REFUSED {\"reason\":\"weird\",\"text\":\"x\"}"], expect: null},
		{call: "factoryrun.parseRefusal", args: ["admit refused: implement attempt limit reached (3/3)"], expect: null, why: "the prose is no longer matched"},
		{call: "factoryrun.publishedLine", args: ["  \"pr\": 123,"], expect: true},
		{call: "factoryrun.publishedLine", args: ["  \"pr\": null,"], expect: false},
		{call: "factoryrun.publishedLine", args: ["{\"key\":\"A-1\",\"pr\":7,\"published\":true}"], expect: true},
		{call: "factoryrun.publishedLine", args: ["  \"published\": false,"], expect: false},
		{call: "factoryrun.backlogMoveAllowed", args: [{boardState: "moved", prSeen: false}], expect: true},
		{call: "factoryrun.backlogMoveAllowed", args: [{boardState: "moved", prSeen: true}], expect: false, why: "a run that published a PR is not put back"},
		{call: "factoryrun.backlogMoveAllowed", args: [{boardState: null, prSeen: false}], expect: false, why: "the board was never moved by this submit"},
		{call: "factoryrun.backlogMoveAllowed", args: [{boardState: "lost", prSeen: false}], expect: false},
	]}
	"factory controller: a caps file without the unstarted ceiling gets the default of 10 (PRONTO-3642)": {suite: "factory", steps: [
		{call: "factoryrun.parseCapsConfig", args: ["{\"caps\":{\"attempt\":1,\"issue\":2,\"week\":5},\"job\":{\"maxImplementAttempts\":2,\"maxFixAttempts\":2}}"], holds: {job: {maxUnstartedAttempts: 10}}},
		{call: "factoryrun.parseCapsConfig", args: ["{\"caps\":{\"attempt\":1,\"issue\":2,\"week\":5},\"job\":{\"maxImplementAttempts\":2,\"maxFixAttempts\":2,\"maxUnstartedAttempts\":4}}"], holds: {job: {maxUnstartedAttempts: 4}}},
		{call: "factoryrun.parseCapsConfig", args: ["{\"caps\":{\"attempt\":1,\"issue\":2,\"week\":5},\"job\":{\"maxImplementAttempts\":2,\"maxFixAttempts\":2,\"maxUnstartedAttempts\":0}}"], throws: "maxUnstartedAttempts"},
	]}
	"factory controller: the caps ConfigMap holds the owner's config and nothing is accepted without caps and limits": {suite: "factory", steps: [
		{call: "factoryrun.capsConfigMap", args: [{caps: {attempt: 1, issue: 2, week: 5}, job: {maxImplementAttempts: 2, maxFixAttempts: 2}}], holds: {kind: "ConfigMap", metadata: {name: "factory-caps", namespace: "pronto-factory"}}},
		{call: "factoryrun.parseCapsConfig", args: ["{\"caps\":{\"attempt\":1,\"issue\":2,\"week\":5},\"job\":{\"maxImplementAttempts\":2,\"maxFixAttempts\":2}}"], holds: {caps: {attempt: 1, issue: 2, week: 5}}},
		{call: "factoryrun.parseCapsConfig", args: ["{}"], throws: "no caps.attempt", why: "an empty file is not no limits"},
		{call: "factoryrun.parseCapsConfig", args: ["{\"caps\":{\"attempt\":1,\"issue\":2,\"week\":5}}"], throws: "no job.maxImplementAttempts"},
		{call: "factoryrun.parseCapsConfig", args: ["not json"], throws: "not JSON"},
	]}
	"factory controller: the atespace's access policy makes the controller an editor and keeps every other binding": {suite: "factory", steps: [
		{call: "factoryrun.accessPolicyPlan", args: [null], expect: {action: "create", policy: {metadata: name: "default", bindings: [{role: "editor", members: ["user:system:serviceaccount:pronto-factory:factory-controller"]}]}}},
		{call: "factoryrun.accessPolicyPlan", args: [{metadata: {uid: "u1", version: "3"}, bindings: [{role: "owner", members: ["user:alice"]}]}], expect: {action: "update", policy: {metadata: {uid: "u1", version: "3"}, bindings: [{role: "owner", members: ["user:alice"]}, {role: "editor", members: ["user:system:serviceaccount:pronto-factory:factory-controller"]}]}}},
		{call: "factoryrun.accessPolicyPlan", args: [{bindings: [{role: "editor", members: ["user:bob"]}]}], holds: {action: "update", policy: bindings: [{role: "editor", members: ["user:bob", "user:system:serviceaccount:pronto-factory:factory-controller"]}]}},
		{call: "factoryrun.accessPolicyPlan", args: [{bindings: [{role: "editor", members: ["user:system:serviceaccount:pronto-factory:factory-controller"]}]}], holds: {action: "keep"}, why: "idempotent"},
	]}
	"factory controller: the router's allow-list gains the controller's SPIFFE ID once, the others stay": {suite: "factory", steps: [
		{call: "factoryrun.routerAllowPatch", args: [_cRouter], expect: {changed: true, patch: [
			{op: "test", path: "/spec/template/spec/containers/1/args", value: ["--listen=:8444", "--ingress-allowed-spiffe-ids=spiffe://cluster.local/ns/ate-system/sa/atenet-client"]},
			{op: "replace", path: "/spec/template/spec/containers/1/args", value: ["--listen=:8444", "--ingress-allowed-spiffe-ids=spiffe://cluster.local/ns/ate-system/sa/atenet-client,\(_cSpiffe)"]},
		]}, why: "the patch tests the args it read, so a concurrent edit makes it fail instead of being overwritten"},
		{call: "factoryrun.routerAllowPatch", args: [{spec: template: spec: containers: [{name: "atenet-router", args: ["--ingress-allowed-spiffe-ids=spiffe://cluster.local/ns/ate-system/sa/atenet-client,\(_cSpiffe)"]}]}, fy.substrate, {remove: true}], holds: {changed: true, patch: [{op: "test"}, {op: "replace", value: ["--ingress-allowed-spiffe-ids=spiffe://cluster.local/ns/ate-system/sa/atenet-client"]}]}, why: "removal leaves the other IDs"},
		{call: "factoryrun.routerAllowPatch", args: [_cRouter, fy.substrate, {remove: true}], expect: {changed: false, patch: []}, why: "removing what is not there changes nothing"},
		{call: "factoryrun.routerAllowPatch", args: [{spec: template: spec: containers: [{name: "atenet-router", args: ["--ingress-allowed-spiffe-ids=spiffe://cluster.local/ns/ate-system/sa/atenet-client,\(_cSpiffe)"]}]}], expect: {changed: false, patch: []}, why: "idempotent"},
		{call: "factoryrun.routerAllowPatch", args: [{spec: template: spec: containers: [{name: "envoy", args: ["--x"]}]}], throws: "has no container with --ingress-allowed-spiffe-ids"},
	]}
	"factory controller: submit's flags are passed through, its own are taken, and the Mac-only ones are refused by name": {suite: "factory", steps: [
		{call: "factoryrun.submitFlagsView", args: [["--repo", "/x/pronto", "--cap", "3", "--dry-admit", "--dry-lock", "--repo-slug", "bsoneca/pronto"]], expect: {pass: ["--cap", "3", "--dry-admit", "--dry-lock"], repo: "/x/pronto", repoSlug: "bsoneca/pronto", dryAdmit: true, dryLock: true, errors: 0}},
		{call: "factoryrun.submitFlagsView", args: [["--from-head"]], holds: {errors: 1}},
		{call: "factoryrun.submitFlagsView", args: [["--dry-lock"]], holds: {errors: 1, dryLock: true}, why: "--dry-lock alone would start a real, paid run"},
		{call: "factoryrun.submitFlagsView", args: [["--title", "a title", "--description", "words"]], holds: {pass: [], errors: 0}, why: "the issue's words go in a ConfigMap, not in the Job's arguments"},
		{call: "factoryrun.submitFlagsView", args: [["--ledger-db", "x"]], holds: {errors: 2}, why: "the flag is refused, and its value is then an unknown argument"},
		{call: "factoryrun.submitFlagsView", args: [["--cap"]], holds: {errors: 1}},
		{call: "factoryrun.submitFlagsView", args: [["--bogus"]], holds: {errors: 1}},
	]}
	"factory controller: a second submit is refused while the Job runs, replaces a finished one, creates when none exists": {suite: "factory", steps: [
		{call: "factoryrun.submitStep", args: [null], expect: {action: "create", reason: null}},
		{call: "factoryrun.submitStep", args: [_cJob], holds: {action: "refuse"}},
		{call: "factoryrun.submitStep", args: [_cJob & {status: conditions: [{type: "Complete", status: "True"}]}], holds: {action: "replace"}},
		{call: "factoryrun.submitStep", args: [_cJob & {status: conditions: [{type: "Failed", status: "True"}]}], holds: {action: "replace"}},
		{call: "factoryrun.submitStep", args: [_cJob & {status: conditions: [{type: "Failed", status: "False"}]}], holds: {action: "refuse"}},
	]}
	"factory controller: a finished Job's exit is the controller's own, and the cluster's endings map to non-zero codes": {suite: "factory", steps: [
		{call: "factoryrun.jobOutcome", args: [{status: {}}, {items: []}], expect: {done: false, code: null, reason: null}},
		{call: "factoryrun.jobOutcome", args: [{status: {succeeded: 1, conditions: [{type: "Complete", status: "True"}]}}, {items: []}], expect: {done: true, code: 0, reason: null}},
		{call: "factoryrun.jobOutcome", args: [{status: conditions: [{type: "Failed", status: "True", reason: "BackoffLimitExceeded"}]}, {items: [{metadata: creationTimestamp: "2026-12-10T10:00:00Z", status: containerStatuses: [{name: "controller", state: terminated: {exitCode: 5, reason: "Error"}}]}]}], holds: {done: true, code: 5}, why: "a cap stop stays 5"},
		{call: "factoryrun.jobOutcome", args: [{status: conditions: [{type: "Failed", status: "True"}]}, {items: [{metadata: creationTimestamp: "2026-12-10T10:00:00Z", status: containerStatuses: [{name: "controller", state: terminated: {exitCode: 137, reason: "OOMKilled"}}]}]}], holds: {done: true, code: 6}, why: "out of memory"},
		{call: "factoryrun.jobOutcome", args: [{status: conditions: [{type: "Failed", status: "True", reason: "DeadlineExceeded"}]}, {items: []}], holds: {done: true, code: 7}},
		{call: "factoryrun.jobOutcome", args: [{status: conditions: [{type: "Failed", status: "True", reason: "BackoffLimitExceeded"}]}, {items: [{metadata: creationTimestamp: "2026-12-10T10:00:00Z", status: {reason: "Evicted", message: "node pressure", containerStatuses: []}}]}], holds: {done: true, code: 6}, why: "an evicted pod has no exit code: still non-zero"},
		{call: "factoryrun.jobOutcome", args: [{status: conditions: [{type: "Failed", status: "True"}]}, {items: []}], holds: {done: true, code: 6}, why: "a Job that failed with no pod at all"},
		{call: "factoryrun.jobOutcome", args: [null, {items: []}], holds: {done: true, code: 6}, why: "a Job that is gone (submit ended it, cancel, ttl) never finishes: follow it no longer (PRONTO-3639, run f8dccd5c followed a deleted Job for 43 min)"},
	]}
	"factory controller: the router's CONNECT names the actor in its atespace, and refuses names that could split the header": {suite: "factory", steps: [
		{call: "factoryrun.connectRequest", args: ["pronto-factory", "fa-abc-implement", 8080], expect: "CONNECT fa-abc-implement:8080 HTTP/1.1\r\nHost: fa-abc-implement:8080\r\nate-target-actor: pronto-factory/fa-abc-implement\r\n\r\n"},
		{call: "factoryrun.connectRequest", args: ["pronto-factory", "a\r\nX: y", 8080], throws: "not an atespace or actor name"},
		{call: "factoryrun.connectRequest", args: ["pronto-factory", "a", 0], throws: "not a port"},
		{call: "factoryrun.connectAnswer", args: ["HTTP/1.1 200 OK\r\n\r\nrest"], holds: {complete: true, status: 200, ok: true, headerLength: 19}},
		{call: "factoryrun.connectAnswer", args: ["HTTP/1.1 403 Forbidden\r\n\r\nnot allowed"], holds: {complete: true, status: 403, ok: false, message: "not allowed"}},
		{call: "factoryrun.connectAnswer", args: ["HTTP/1.1 200 OK\r\n"], holds: {complete: false}, why: "the header has not ended"},
	]}
	"factory controller: a pod certificate's bundle splits into its key and its chain": {suite: "factory", steps: [
		{call: "factoryrun.bundleShape", args: [_cPem], expect: {keyBlocks: 1, chainBlocks: 2, keyFirst: true}},
		{call: "factoryrun.splitCredentialBundle", args: ["-----BEGIN CERTIFICATE-----\nX\n-----END CERTIFICATE-----"], throws: "no private key"},
	]}
	"factory controller: in the cluster admission checks the config and the cap, and never a Mac's memory, swap or VMs": {suite: "factory", steps: [
		{call: "factoryjob.checkAdmission", args: [{configExists: true, cap: 5}, fy.config.admit, {inCluster: true}], expect: {admitted: true, reasons: []}, why: "no memory or swap reading exists in a pod"},
		{call: "factoryjob.checkAdmission", args: [{configExists: true, cap: 0, capReason: "issue cap spent"}, fy.config.admit, {inCluster: true}], expect: {admitted: false, reasons: ["issue cap spent"]}},
		{call: "factoryjob.checkAdmission", args: [{configExists: false, cap: 5}, fy.config.admit, {inCluster: true}], holds: {admitted: false}},
		{call: "factoryjob.checkAdmission", args: [{configExists: true, cap: 5}, fy.config.admit], holds: {admitted: false}, why: "on a Mac, an unread memory still refuses"},
	]}
	"factory controller: the grace period covers the teardown, which kills actors first, and fits inside the Job's deadline": {suite: "factory", steps: [
		{call: "factoryrun.graceView", args: [], holds: {grace: 300}, why: "30 s pending + 12 kubectl calls of 20 s + 30 s margin"},
		{call: "factoryrun.controllerJobView", args: ["PRONTO-1", _cRun], holds: {grace: 300}, why: "the pod's default 30 s would cut the teardown and leak actors"},
		{call: "factoryrun.runBudgetProblem", args: [[]], expect: null},
		{call: "factoryrun.runBudgetProblem", args: [["--timeout-min", "45", "--verify-timeout-min", "100"]], expect: null},
		{call: "factoryrun.runBudgetProblem", args: [["--timeout-min", "200"]], expect: "--timeout-min 200 and the verify budget 90 min need 21300 s with setup and teardown, past the Job's 14400 s deadline", why: "a timeout past the Job's deadline is refused by name"},
		{call: "factoryrun.runBudgetProblem", args: [["--timeout-min", "0"]], expect: "the timeouts are not positive numbers"},
	]}
	"factory controller: the issue's words are files of a ConfigMap the Job owns, mounted read-only": {suite: "factory", steps: [
		{call: "factoryrun.issueView", args: ["PRONTO-1", "Fix the thing", "Longer words"], holds: {name: "factory-pronto-1-issue", data: {title: "Fix the thing", description: "Longer words", board: ""}, owner: {kind: "Job", name: "factory-pronto-1", uid: "uid-1"}, argsHaveWords: false}},
		{call: "factoryrun.jobWithIssue", args: ["PRONTO-1"], holds: {volume: {name: "issue", configMap: {name: "factory-pronto-1-issue"}}, mount: {mountPath: "/run/factory/issue", readOnly: true}, env: {value: "/run/factory/issue"}}},
	]}
	"factory controller: the pinned image is the checkout's code (guard like generate's: re-pin when it fails)": {suite: "factory", steps: [
		{call: "factoryrun.sourceHashPinned", args: [], holds: {match: true}, why: "a baked file changed since the pinned image was built: build, push, and set controllerJob.image and sourceHash (factory/README.md)"},
		{call: "factoryrun.sourceHashMoves", args: [], expect: {repinNeutral: true, editMoves: true}, why: "a re-pin must not change the hash it records; any other edit must"},
	]}
	"factory controller: the Dockerfile sets the env the controller reads, pins its packages and copies the hash tool": {suite: "factory", steps: [
		{call: "factoryrun.dockerfileView", args: [], expect: {setsInclusterEnv: true, unpinnedApk: [], copiesHashTool: true, copiesController: true}},
	]}
}
