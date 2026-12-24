package tests

import (
	"list"
	"strings"
)

// What a release prints when a Deployment's rollout wait fails (release.nu `rollout-wait`, PRONTO-4872): for each pod that is not ready its conditions, its
// containers' state and last state, its events, the tail of each log (current and previous run) and the server's usage, read before anything is rolled back,
// bounded, with a credential masked and a part that could not be read said to be unread. `release_test.nu` runs each case as a whole release whose
// aprende-electric rollout fails (the fake kubectl's `rollout_fail`), with `scenario` as what the cluster answers (fixtures/fake-kubectl, "Rollout evidence").
// The pods' JSON carries an environment value on purpose: the engine reads a pod's status, never its spec, so it never reaches the output.

#Pod: {
	name:     string
	created:  *"2026-01-01T00:00:00Z" | string
	restarts: *0 | int
	ready:    *false | bool
	phase:    *"Running" | string
	// the container's state and last state, as the API says them
	state:     {...}
	lastState: *{} | {...}
	out: {
		metadata: {"name": name, creationTimestamp: created}
		spec: {
			nodeName: "node-1"
			containers: [{name: "electric", env: [{name: "DATABASE_URL", value: "postgres://app:envsecret@db:5432/app"}], envFrom: [{secretRef: name: "app-secrets"}]}]
		}
		status: {
			"phase":   phase
			startTime: "2026-01-01T00:00:05Z"
			conditions: [
				{type: "Initialized", status: "True", lastTransitionTime: "2026-01-01T00:00:06Z"},
				{type: "Ready", status: [if ready {"True"}, "False"][0], lastTransitionTime: "2026-01-01T00:00:07Z", if !ready {reason: "ContainersNotReady", message: "containers with unready status: [electric]"}},
			]
			containerStatuses: [{
				name:         "electric"
				"ready":      ready
				restartCount: restarts
				image:        "registry.example/electric:1"
				"state":      state
				"lastState":  lastState
			}]
		}
	}
}

#RolloutEvidence: {
	why: string
	scenario: {
		deployment: {
			metadata: name: "aprende-electric"
			spec: {
				replicas: 1
				selector: matchLabels: app: "aprende-electric"
				template: spec: containers: [{name: "electric", env: [{name: "DATABASE_URL", value: "postgres://app:envsecret@db:5432/app"}]}]
			}
			status: {
				replicas: 1, updatedReplicas: 1, unavailableReplicas: 1
				conditions: [{type: "Progressing", status: "False", reason: "ProgressDeadlineExceeded", message: "ReplicaSet \"aprende-electric-6d5f\" has timed out progressing."}]
			}
		}
		pods: [...]
		// by pod name
		events: {[string]: [...]}
		// "<pod>/<container>" and "<pod>/<container>/previous"
		logs: {[string]: string}
		top: *"node-1   3900m   97%   6100Mi   40%" | string
		// the reads the API refuses, and the ones that never answer
		refuse: *[] | [...string]
		hang: *[] | [...string]
	}
	// the time bounds of the run in seconds (PRONTO_EVIDENCE_SECONDS and PRONTO_EVIDENCE_CALL_SECONDS), none for the engine's own
	bounds: *{} | {seconds: int, call: int}
	// the run takes no longer than this
	maxSeconds: *60 | int
	// text the output has, and text it has not
	says: [...string]
	silent: [...string]
}

rolloutEvidence: [string]: #RolloutEvidence

rolloutEvidence: "a pod that never becomes ready": {
	why: "a pod that runs and fails its readiness probe: its conditions, events and log say why, the release still fails with kubectl's error and is rolled back"
	scenario: {
		pods: [(#Pod & {name: "aprende-electric-aaa", state: running: startedAt: "2026-01-01T00:00:06Z"}).out]
		events: "aprende-electric-aaa": [
			{type: "Warning", reason: "Unhealthy", count: 12, lastTimestamp: "2026-01-01T00:02:00Z", message: "Readiness probe failed: HTTP probe failed with statuscode: 503"},
			{type: "Normal", reason: "Started", count: 1, lastTimestamp: "2026-01-01T00:00:06Z", message: "Started container electric"},
		]
		logs: "aprende-electric-aaa/electric": "waiting for the database connection\nretrying in 5s\n"
	}
	says: [
		"deployment/aprende-electric in aprende did not finish its rollout",
		"exceeded its progress deadline",
		"deployment condition: Progressing=False (ProgressDeadlineExceeded)",
		"pod aprende-electric-aaa: phase Running, node node-1",
		"condition Ready=False (ContainersNotReady)",
		"container electric (main): ready false, restarts 0",
		"state: running since 2026-01-01T00:00:06Z",
		"Warning Unhealthy x12: Readiness probe failed: HTTP probe failed with statuscode: 503",
		"| waiting for the database connection",
		"log (previous run): none, the container has not restarted",
		"server load: the load average is NOT READ",
		"node-1 3900m 97%",
		"the evidence of deployment/aprende-electric is complete: every part was read",
	]
	silent: ["INCOMPLETE", "envsecret", "app-secrets"]
}

rolloutEvidence: "a pod that crashes": {
	why: "a container in a restart loop: its state, its last state with the exit code, and the log of the run that died"
	scenario: {
		pods: [(#Pod & {
			name: "aprende-electric-bbb", restarts: 4
			state: waiting: {reason: "CrashLoopBackOff", message: "back-off 2m40s restarting failed container=electric"}
			lastState: terminated: {exitCode: 1, reason: "Error", startedAt: "2026-01-01T00:01:00Z", finishedAt: "2026-01-01T00:01:02Z"}
		}).out]
		logs: {
			"aprende-electric-bbb/electric":          "starting\n"
			"aprende-electric-bbb/electric/previous": "starting\nFATAL: could not connect: connection refused\nexiting\n"
		}
	}
	says: [
		"restarts 4",
		"state: waiting (CrashLoopBackOff): back-off 2m40s restarting failed container=electric",
		"last state: terminated (exit 1, Error, signal 0)",
		"log (previous run), last 3 lines:",
		"| FATAL: could not connect: connection refused",
		"events: none recorded",
	]
	silent: ["INCOMPLETE", "envsecret"]
}

rolloutEvidence: "evidence that cannot be read": {
	why: "events, logs and the usage refused by the API: each says NOT READ with the reason, the total says INCOMPLETE, and the release still fails and rolls back"
	scenario: {
		pods: [(#Pod & {name: "aprende-electric-ccc", state: running: startedAt: "2026-01-01T00:00:06Z"}).out]
		refuse: ["events", "logs", "top"]
	}
	says: [
		"pod aprende-electric-ccc: phase Running",
		"events: NOT READ: exit 1: Error from server (Forbidden): events is forbidden",
		"log (current): NOT READ: exit 1: Error from server (Forbidden): logs is forbidden",
		"server load: NOT READ: kubectl top nodes: exit 1: Error from server (Forbidden): top is forbidden",
		"the evidence of deployment/aprende-electric is INCOMPLETE: 3 part(s) NOT READ, listed above",
		"exceeded its progress deadline",
	]
	silent: ["is complete: every part was read"]
}

rolloutEvidence: "pods that cannot be read": {
	why: "the pod list refused: the Deployment's own state is still printed, the pods are said not to be known"
	scenario: {
		pods: [(#Pod & {name: "aprende-electric-ddd", state: running: startedAt: "2026-01-01T00:00:06Z"}).out]
		refuse: ["pods"]
	}
	says: [
		"deployment: replicas 1, updated 1, ready 0, available 0, unavailable 1",
		"NOT READ: the pods (-l app=aprende-electric): exit 1: Error from server (Forbidden): pods is forbidden",
		"INCOMPLETE: 1 part(s) NOT READ",
		"exceeded its progress deadline",
	]
	silent: ["pod aprende-electric-ddd", "is complete: every part was read"]
}

rolloutEvidence: "a Deployment that cannot be read": {
	why: "the Deployment refused: nothing else can be found, and that is said"
	scenario: {
		pods: [(#Pod & {name: "aprende-electric-eee", state: running: startedAt: "2026-01-01T00:00:06Z"}).out]
		refuse: ["deployment"]
	}
	says: [
		"NOT READ: deployment/aprende-electric: exit 1: Error from server (Forbidden): deployment is forbidden",
		"the evidence of deployment/aprende-electric is INCOMPLETE: the Deployment was not read, so its pods are not known",
		"exceeded its progress deadline",
	]
	silent: ["pod aprende-electric-eee", "is complete: every part was read"]
}

rolloutEvidence: "a read that never answers": {
	why: "a log read that hangs is killed at its own bound, the rest is still read, and the release fails and rolls back"
	scenario: {
		pods: [(#Pod & {name: "aprende-electric-fff", state: running: startedAt: "2026-01-01T00:00:06Z"}).out]
		hang: ["logs"]
	}
	bounds: {seconds: 30, call: 2}
	maxSeconds: 60
	says: [
		"log (current): NOT READ: exit 124: no answer in 2",
		"events: none recorded",
		"server load: the load average is NOT READ",
		"the evidence of deployment/aprende-electric is INCOMPLETE: 1 part(s) NOT READ, listed above",
		"exceeded its progress deadline",
	]
	silent: ["is complete: every part was read"]
}

rolloutEvidence: "evidence past its time budget": {
	why: "every read hangs: the budget ends the evidence after a few calls, the parts left are said to be skipped, and the release fails and rolls back"
	scenario: {
		pods: [(#Pod & {name: "aprende-electric-ggg", state: running: startedAt: "2026-01-01T00:00:06Z"}).out]
		hang: ["logs", "events", "top"]
	}
	bounds: {seconds: 3, call: 2}
	maxSeconds: 30
	says: [
		"log (current): NOT READ: exit 124: no answer in 2",
		"events: NOT READ: exit 124: no answer in",
		"server load: NOT READ: kubectl top nodes: exit 125: skipped: the evidence's time budget was spent",
		"INCOMPLETE: 3 part(s) NOT READ, listed above",
		"exceeded its progress deadline",
	]
	silent: ["is complete: every part was read"]
}

rolloutEvidence: "a credential in a log and an event": {
	why: "a connection string, a password, a token and a bearer header in a log line and an event are masked; the pod's environment and Secret names are never printed"
	scenario: {
		pods: [(#Pod & {
			name: "aprende-electric-hhh", restarts: 1
			state: waiting: {reason: "CrashLoopBackOff", message: "back-off 40s restarting failed container=electric"}
			lastState: terminated: {exitCode: 1, reason: "Error", message: "dial postgres://app:termsecret@db:5432/app failed\nsecond line"}
		}).out]
		events: "aprende-electric-hhh": [
			{type: "Warning", reason: "Failed", count: 1, lastTimestamp: "2026-01-01T00:01:00Z", message: "connect postgres://eventuser:eventsecret@db:5432/app refused"},
		]
		logs: {
			"aprende-electric-hhh/electric":          "connecting to postgres://app:hunter2@db:5432/app?sslmode=disable\nDATABASE_PASSWORD=hunter2 host=db\n{\"token\":\"tok-abcdef123456\",\"msg\":\"auth\"}\nAuthorization: Bearer abcdefghijklmnop\n"
			"aprende-electric-hhh/electric/previous": "password: \"two words\" rejected\n"
		}
	}
	says: [
		"| connecting to postgres://***@db:5432/app?sslmode=disable",
		"| DATABASE_PASSWORD=*** host=db",
		"\"token\":***",
		"| Authorization: ***",
		"password: *** rejected",
		"dial postgres://***@db:5432/app failed / second line",
		"connect postgres://***@db:5432/app refused",
		"the evidence of deployment/aprende-electric is complete",
	]
	silent: ["hunter2", "tok-abcdef123456", "abcdefghijklmnop", "two words", "termsecret", "eventsecret", "envsecret", "eventuser", "app-secrets"]
}

rolloutEvidence: "pods that are ready are left out": {
	why: "a Deployment that fails with every pod ready (its own condition) says so; a ready pod is never described"
	scenario: {
		pods: [(#Pod & {name: "aprende-electric-iii", ready: true, state: running: startedAt: "2026-01-01T00:00:06Z"}).out]
	}
	says: [
		"pods: 1, not ready: 0",
		"every pod of the Deployment is ready now: the failure is the Deployment's own",
		"deployment condition: Progressing=False (ProgressDeadlineExceeded)",
	]
	silent: ["pod aprende-electric-iii:", "INCOMPLETE"]
}

rolloutEvidence: "a long log and many pods are cut": {
	why: "six pods that are not ready show the newest four, a hundred log lines show the last twenty, and a long line is cut"
	scenario: {
		pods: [
			for i, n in ["a", "b", "c", "d", "e", "f"] {
				(#Pod & {name: "aprende-electric-\(n)", created: "2026-01-01T00:00:0\(i)Z", state: running: startedAt: "2026-01-01T00:00:06Z"}).out
			},
		]
		logs: {
			for n in ["c", "d", "e", "f"] {
				"aprende-electric-\(n)/electric": strings.Join([for i in list.Range(1, 101, 1) {"line \(i)"}], "\n") + "\n" + strings.Repeat("x", 400) + "\n"
			}
		}
	}
	says: [
		"pods: 6, not ready: 6, the newest 4 follow",
		"pod aprende-electric-f:", "pod aprende-electric-e:", "pod aprende-electric-d:", "pod aprende-electric-c:",
		"last 20 lines:",
		"| line 100",
		"| line 82",
		"...",
	]
	silent: ["pod aprende-electric-b:", "pod aprende-electric-a:", "line 81", "line 5", strings.Repeat("x", 300)]
}
