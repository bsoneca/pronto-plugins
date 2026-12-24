package tests

import (
	"list"
	"strings"
)

// What a release prints when a Deployment's rollout wait fails (release.nu `rollout-wait`, PRONTO-4872): for each pod that is not ready, the new ReplicaSet's first, its
// conditions, its containers' state and last state, its events and the server's usage, read before anything is rolled back and bounded; the app's own text (logs, termination
// messages) never in the output but in a file only the release user can read; a credential masked wherever the API's text is printed; a part that could not be read, or that the limits
// left out, said so. `release_test.nu` runs each case as a whole release whose aprende-electric rollout fails (the fake kubectl's `rollout_fail`), with `scenario` as what the
// cluster answers (fixtures/fake-kubectl, "Rollout evidence"). The pods' JSON carries an environment value on purpose: the engine uses a pod's status, never its environment, so it never reaches the output.

_secretUrl: "postgres://app:Zq9straddlePasswordValue1234567890abcd@db:5432/x"

#Pod: {
	name:       string
	dep:        *"aprende-electric" | string
	hash:       *"6d5f" | string
	created:    *"2026-01-01T00:00:00Z" | string
	deleted?:   string
	restarts:   *0 | int
	ready:      *false | bool
	phase:      *"Running" | string
	names:      *["electric"] | [...string]
	// the containers' state and last state, as the API says them
	state:     *close({running: startedAt: "2026-01-01T00:00:06Z"}) | close({waiting: {reason: string, message: string}})
	lastState: *{} | {...}
	out: {
		metadata: {"name": name, creationTimestamp: created, labels: {app: dep, "pod-template-hash": hash}, if deleted != _|_ {deletionTimestamp: deleted}}
		spec: {
			nodeName: "node-1"
			containers: [for c in names {name: c, env: [{name: "DATABASE_URL", value: "postgres://app:envsecret@db:5432/app"}], envFrom: [{secretRef: name: "app-secrets"}]}]
		}
		status: {
			"phase":   phase
			startTime: "2026-01-01T00:00:05Z"
			conditions: [
				{type: "Initialized", status: "True", lastTransitionTime: "2026-01-01T00:00:06Z"},
				{type: "Ready", status: [if ready {"True"}, "False"][0], lastTransitionTime: "2026-01-01T00:00:07Z", if !ready {reason: "ContainersNotReady", message: "containers with unready status: [electric]"}},
			]
			containerStatuses: [for c in names {
				name:         c
				"ready":      ready
				restartCount: restarts
				image:        "registry.example/electric:1"
				"state":      state
				"lastState":  lastState
			}]
		}
	}
}

#Ev: {
	msg:  string
	ts:   *"2026-01-01T00:01:00Z" | string
	kind: *"Warning" | string
	out: {type: kind, reason: "Failed", count: 1, lastTimestamp: ts, message: msg}
}

#Scenario: {
	dep: *"aprende-electric" | string
	deployment: {
		metadata: {name: dep, annotations: "deployment.kubernetes.io/revision": "4"}
		spec: {
			replicas: 1
			selector: matchLabels: app: dep
			template: spec: containers: [{name: "electric", env: [{name: "DATABASE_URL", value: "postgres://app:envsecret@db:5432/app"}]}]
		}
		status: {
			replicas: 1, updatedReplicas: 1, unavailableReplicas: 1
			conditions: [{type: "Progressing", status: "False", reason: "ProgressDeadlineExceeded", message: "ReplicaSet \"\(dep)-6d5f\" has timed out progressing."}]
		}
	}
	replicasets: *[
		{metadata: {name: "\(dep)-6d5f", labels: {app: dep, "pod-template-hash": "6d5f"}, annotations: "deployment.kubernetes.io/revision": "4"}},
		{metadata: {name: "\(dep)-5c4a", labels: {app: dep, "pod-template-hash": "5c4a"}, annotations: "deployment.kubernetes.io/revision": "3"}},
	] | [...]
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

#RolloutEvidence: {
	why:      string
	scenario: #Scenario
	// the time bounds of the run in seconds (PRONTO_EVIDENCE_SECONDS and PRONTO_EVIDENCE_CALL_SECONDS), none for the engine's own
	bounds: *{} | {seconds: int, call: int}
	// the run takes no longer than this
	maxSeconds: *60 | int
	// the release has no home to keep the app's logs in (a tenant's release pod)
	noHome: *false | bool
	// text the output has, and text it has not; `order` appears in that order
	says: [...string]
	silent: [...string]
	order: *[] | [...string]
	// the file of the app's text: what it holds and what it does not, none made when `noFile`
	fileSays: *[] | [...string]
	fileSilent: *[] | [...string]
	noFile: *false | bool
}

rolloutEvidence: [string]: #RolloutEvidence

rolloutEvidence: "a pod that never becomes ready": {
	why: "a pod that runs and fails its readiness probe: its conditions, events and log say why, the release still fails with kubectl's error and is rolled back; the log is in the file, not the output"
	scenario: {
		pods: [(#Pod & {name: "aprende-electric-aaa"}).out]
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
		"pods: 1, not ready: 1, 1 of the new ReplicaSet",
		"pod aprende-electric-aaa [new ReplicaSet]: phase Running, node node-1",
		"condition Ready=False (ContainersNotReady)",
		"container electric (main): ready false, restarts 0",
		"state: running since 2026-01-01T00:00:06Z",
		"Warning Unhealthy x12: Readiness probe failed: HTTP probe failed with statuscode: 503",
		"log (current): 2 lines read",
		"log (previous run): none, the container has not restarted",
		"server load: the load average is NOT READ",
		"node-1 3900m 97%",
		"container logs and termination messages: 3 lines, masked, mode 0600, in",
		"the evidence of deployment/aprende-electric is complete: every part was read and none left out",
	]
	silent: ["INCOMPLETE", "envsecret", "app-secrets", "waiting for the database connection", "retrying in 5s"]
	fileSays: ["waiting for the database connection", "retrying in 5s", "aprende-electric-aaa/electric log (current)"]
}

rolloutEvidence: "a pod that crashes": {
	why: "a container in a restart loop: its state, its last state with the exit code, and the log of the run that died; its termination message goes to the file"
	scenario: {
		pods: [(#Pod & {
			name: "aprende-electric-bbb", restarts: 4
			state: waiting: {reason: "CrashLoopBackOff", message: "back-off 2m40s restarting failed container=electric"}
			lastState: terminated: {exitCode: 1, reason: "Error", startedAt: "2026-01-01T00:01:00Z", finishedAt: "2026-01-01T00:01:02Z", message: "fatal: the termination message of the app"}
		}).out]
		logs: {
			"aprende-electric-bbb/electric":          "starting\n"
			"aprende-electric-bbb/electric/previous": "starting\nFATAL: could not connect: connection refused\nexiting\n"
		}
	}
	says: [
		"restarts 4",
		"state: waiting (CrashLoopBackOff): back-off 2m40s restarting failed container=electric",
		"last state: terminated (exit 1, Error, signal 0), started 2026-01-01T00:01:00Z, finished 2026-01-01T00:01:02Z",
		"log (previous run): 3 lines read",
		"events: none recorded",
	]
	silent: ["INCOMPLETE", "envsecret", "FATAL: could not connect", "the termination message of the app"]
	fileSays: ["FATAL: could not connect: connection refused", "the termination message of the app", "log (previous run)"]
}

rolloutEvidence: "evidence that cannot be read": {
	why: "events, logs and the usage refused by the API: each says NOT READ with the reason, the total says INCOMPLETE, and the release still fails and rolls back"
	scenario: {
		pods: [(#Pod & {name: "aprende-electric-ccc"}).out]
		refuse: ["events", "logs", "top"]
	}
	says: [
		"pod aprende-electric-ccc [new ReplicaSet]: phase Running",
		"events: NOT READ: exit 1: Error from server (Forbidden): events is forbidden",
		"log (current): NOT READ: exit 1: Error from server (Forbidden): logs is forbidden",
		"server load: NOT READ: kubectl top nodes: exit 1: Error from server (Forbidden): top is forbidden",
		"the evidence of deployment/aprende-electric is INCOMPLETE: 3 part(s) NOT READ and 0 item(s) LEFT OUT",
		"exceeded its progress deadline",
	]
	silent: ["is complete: every part was read"]
	noFile: true
}

rolloutEvidence: "pods that cannot be read": {
	why: "the pod list refused: the Deployment's own state is still printed, the pods are said not to be known"
	scenario: {
		pods: [(#Pod & {name: "aprende-electric-ddd"}).out]
		refuse: ["pods"]
	}
	says: [
		"deployment: replicas 1, updated 1, ready 0, available 0, unavailable 1",
		"NOT READ: the pods (-l app=aprende-electric): exit 1: Error from server (Forbidden): pods is forbidden",
		"INCOMPLETE: 1 part(s) NOT READ",
		"exceeded its progress deadline",
	]
	silent: ["pod aprende-electric-ddd", "is complete: every part was read"]
	noFile: true
}

rolloutEvidence: "a ReplicaSet list that cannot be read": {
	why: "the ReplicaSets refused: the pods still come, newest first, and the evidence says it does not know the new one"
	scenario: {
		pods: [(#Pod & {name: "aprende-electric-rrr"}).out]
		logs: "aprende-electric-rrr/electric": "x\n"
		refuse: ["replicasets"]
	}
	says: [
		"NOT READ: the ReplicaSets (-l app=aprende-electric): exit 1: Error from server (Forbidden): replicasets is forbidden",
		"pod aprende-electric-rrr: phase Running",
		"INCOMPLETE: 1 part(s) NOT READ",
	]
	silent: ["[new ReplicaSet]", "is complete: every part was read"]
}

rolloutEvidence: "a Deployment that cannot be read": {
	why: "the Deployment refused: nothing else can be found, and that is said"
	scenario: {
		pods: [(#Pod & {name: "aprende-electric-eee"}).out]
		refuse: ["deployment"]
	}
	says: [
		"NOT READ: deployment/aprende-electric: exit 1: Error from server (Forbidden): deployment is forbidden",
		"the evidence of deployment/aprende-electric is INCOMPLETE: the Deployment was not read, so its pods are not known",
		"exceeded its progress deadline",
	]
	silent: ["pod aprende-electric-eee", "is complete: every part was read"]
	noFile: true
}

rolloutEvidence: "a read that never answers": {
	why: "a log read that hangs is killed at its own bound, the rest is still read, and the release fails and rolls back"
	scenario: {
		pods: [(#Pod & {name: "aprende-electric-fff"}).out]
		hang: ["logs"]
	}
	bounds: {seconds: 30, call: 2}
	maxSeconds: 60
	says: [
		"log (current): NOT READ: exit 124: no answer in 2",
		"events: none recorded",
		"server load: the load average is NOT READ",
		"the evidence of deployment/aprende-electric is INCOMPLETE: 1 part(s) NOT READ and 0 item(s) LEFT OUT",
		"exceeded its progress deadline",
	]
	silent: ["is complete: every part was read"]
	noFile: true
}

rolloutEvidence: "evidence past its time budget": {
	why: "every read hangs: the budget ends the evidence after a few calls, the parts left are said to be skipped, and the release fails and rolls back"
	scenario: {
		pods: [(#Pod & {name: "aprende-electric-ggg"}).out]
		hang: ["logs", "events", "top"]
	}
	bounds: {seconds: 3, call: 2}
	maxSeconds: 30
	says: [
		"log (current): NOT READ: exit 124: no answer in 2",
		"events: NOT READ: exit 124: no answer in",
		"server load: NOT READ: kubectl top nodes: exit 125: skipped: the evidence's time budget was spent",
		"INCOMPLETE: 3 part(s) NOT READ",
		"exceeded its progress deadline",
	]
	silent: ["is complete: every part was read"]
	noFile: true
}

// One event for each form a credential has been seen to take, each its own event: a mask that hides the rest of a line would hide the forms after the first.
_forms1: [
	"probe body {\"msg\":\"{\\\"password\\\":\\\"jsonsecret1\\\"}\"}",
	"\"password\" => \"arrowsecret2\"",
	"headers: [[\"Authorization\",\"Bearer hdrsecret3value\"]]",
	"login password=\"unterm4secret and more",
	"dial postgres://app:sl/ash5secret@db:5432/x refused",
	"Cookie: sid=cookiesecret6; theme=x",
	"AWS_SECRET_ACCESS_KEY=awssecret7",
	"DB_KEY=dbkeysecret8",
]
_forms2: [
	"ran with --password clipassword9",
	"seen token ghp_abcdefghijklmnopqrstuvwxyz0123456789 here",
	"key block -----BEGIN PRIVATE KEY-----\nprivkeybody10\n-----END PRIVATE KEY----- after",
	"session=sess11secret",
	"dsn: https://pub12secret@o1.ingest.example/1",
	"signature=sig13secret",
	"x-api-key: apikey14secret",
	"{\"Set-Cookie\":[\"id=cookie15secret\"]}",
]
_formEvents1: [for m in _forms1 {(#Ev & {msg: m}).out}]
_formEvents2: [for m in _forms2 {(#Ev & {msg: m}).out}]
_formSecrets: ["jsonsecret1", "arrowsecret2", "hdrsecret3value", "unterm4secret", "sl/ash5secret", "ash5secret", "cookiesecret6", "awssecret7", "dbkeysecret8", "clipassword9", "ghp_abcdefghijklmnop", "privkeybody10", "sess11secret", "pub12secret", "sig13secret", "apikey14secret", "cookie15secret"]

rolloutEvidence: "a credential in an event, a log and a termination message": {
	why: "sixteen forms of a credential in events, the log and the termination message are masked or kept to the file, in the file too; the pod's environment and Secret names are never printed"
	scenario: {
		pods: [
			(#Pod & {
				name: "aprende-electric-hhh", restarts: 1, created: "2026-01-01T00:00:03Z"
				state: waiting: {reason: "CrashLoopBackOff", message: "back-off 40s restarting failed container=electric"}
				lastState: terminated: {exitCode: 1, reason: "Error", message: "dial postgres://app:termsecret@db:5432/app failed\nsecond line"}
			}).out,
			(#Pod & {name: "aprende-electric-hhi", created: "2026-01-01T00:00:02Z"}).out,
		]
		events: {
			"aprende-electric-hhh": _formEvents1
			"aprende-electric-hhi": _formEvents2
		}
		logs: {
			"aprende-electric-hhh/electric":          "connecting to postgres://app:hunter2@db:5432/app?sslmode=disable\nDATABASE_PASSWORD=hunter2 host=db\n{\"token\":\"tok-abcdef123456\",\"msg\":\"auth\"}\nAuthorization: Bearer abcdefghijklmnop\n"
			"aprende-electric-hhh/electric/previous": "password: \"two words\" rejected\n\(strings.Join(_forms1, "\n"))\n"
			"aprende-electric-hhi/electric":          "-----BEGIN RSA PRIVATE KEY-----\nrsabody16\n-----END RSA PRIVATE KEY-----\n\(strings.Join(_forms2, "\n"))\n"
		}
	}
	says: [
		"the evidence of deployment/aprende-electric is complete",
		"log (current): 4 lines read",
		"Warning Failed x1: probe body {\"msg\":\"{\\\"password\\\":***",
		"Warning Failed x1: \"password\" => ***",
		"Warning Failed x1: dial postgres://***@db:5432/x refused",
		"Warning Failed x1: session=***",
		"container logs and termination messages:",
	]
	silent: list.Concat([_formSecrets, ["hunter2", "tok-abcdef123456", "abcdefghijklmnop", "two words", "termsecret", "envsecret", "app-secrets", "rsabody16", "dial postgres://app", "second line"]])
	fileSays: ["connecting to postgres://***@db:5432/app", "DATABASE_PASSWORD=***", "Authorization: ***", "password: ***", "***private key***", "dial postgres://***@db:5432/app failed"]
	fileSilent: list.Concat([_formSecrets, ["hunter2", "tok-abcdef123456", "abcdefghijklmnop", "two words", "termsecret", "rsabody16"]])
}

rolloutEvidence: "a credential across the column the line is cut at": {
	why: "a URL whose password begins before column 240 and whose @ comes after it: the line is masked before it is cut, so no part of the password is left"
	scenario: {
		pods: [(#Pod & {name: "aprende-electric-jjj"}).out]
		logs: "aprende-electric-jjj/electric": "x\n"
		events: "aprende-electric-jjj": [(#Ev & {msg: strings.Repeat("a ", 80) + "dial " + _secretUrl + " failed"}).out]
	}
	says: ["Warning Failed x1: a a a a", "..."]
	silent: ["Zq9strad", "dial postgres://app"]
}

rolloutEvidence: "text the CI runner reads as a command": {
	why: "##[ and :: in an event are broken up, so the runner reads no command in the output"
	scenario: {
		pods: [(#Pod & {name: "aprende-electric-kkk"}).out]
		logs: "aprende-electric-kkk/electric": "x\n"
		events: "aprende-electric-kkk": [
			(#Ev & {msg: "##[error]x ::set-output name=a::b ::stop-commands::tok ###[group]"}).out,
		]
	}
	says: ["# #[error]x : :set-output name=a: :b : :stop-commands: :tok"]
	silent: ["##[error]", "###[group]", "name=a::b", "::stop-commands", "::set-output"]
}

rolloutEvidence: "pods that are ready are left out": {
	why: "a Deployment that fails with every pod ready (its own condition) says so; a ready pod is never described"
	scenario: {
		pods: [(#Pod & {name: "aprende-electric-iii", ready: true}).out]
	}
	says: [
		"pods: 1, not ready: 0",
		"every pod of the Deployment is ready now: the failure is the Deployment's own",
		"deployment condition: Progressing=False (ProgressDeadlineExceeded)",
		"the evidence of deployment/aprende-electric is complete",
	]
	silent: ["pod aprende-electric-iii", "INCOMPLETE"]
	noFile: true
}

rolloutEvidence: "a Deployment with no pods": {
	why: "no pod at all is not 'every pod is ready'"
	scenario: pods: []
	says: [
		"pods: 0, not ready: 0",
		"the Deployment has no pods",
		"deployment condition: Progressing=False (ProgressDeadlineExceeded)",
	]
	silent: ["every pod of the Deployment is ready", "pod aprende-electric-"]
	noFile: true
}

rolloutEvidence: "more pods, containers and events than the limits": {
	why: "five pods not ready show four, a pod of eight containers shows six and one with twelve events shows eight; what the limits left out is counted, so the evidence never says it is complete"
	scenario: {
		pods: [
			(#Pod & {name: "aprende-electric-m1", created: "2026-01-01T00:00:09Z", names: ["c1", "c2", "c3", "c4", "c5", "c6", "c7", "c8"]}).out,
			for i in list.Range(2, 6, 1) {(#Pod & {name: "aprende-electric-m\(i)", created: "2026-01-01T00:00:0\(i)Z"}).out},
		]
		events: "aprende-electric-m1": [for i in list.Range(10, 22, 1) {(#Ev & {msg: "event \(i)", ts: "2026-01-01T00:01:\(i)Z"}).out}]
		logs: {
			for c in ["c1", "c2", "c3", "c4", "c5", "c6"] {"aprende-electric-m1/\(c)": "line of \(c)\n"}
			for i in list.Range(2, 6, 1 ) {"aprende-electric-m\(i)/electric": "line\n"}
		}
	}
	says: [
		"pods: 5, not ready: 5, 5 of the new ReplicaSet, the first 4 follow: the new ReplicaSet's pods first, then the newest",
		"1 more pod(s) that are not ready LEFT OUT by the limit",
		"only the first 6 of 8 containers are shown: 2 LEFT OUT by the limit",
		"events (the last 8 of 12, 4 older LEFT OUT by the limit):",
		"event 21", "event 14",
		"the evidence of deployment/aprende-electric is INCOMPLETE: 0 part(s) NOT READ and 7 item(s) LEFT OUT by the limits",
	]
	silent: ["event 13", "event 10", "is complete: every part was read", "pod aprende-electric-m2"]
}

rolloutEvidence: "the new pod is shown first, terminating old ones marked": {
	why: "four pods of the old ReplicaSet, newer than the new pod, do not push it out of the output; the ones going away are marked"
	scenario: {
		pods: [
			(#Pod & {name: "aprende-electric-new", created: "2026-01-01T00:00:01Z"}).out,
			(#Pod & {name: "aprende-electric-old1", hash: "5c4a", created: "2026-01-01T00:00:10Z", deleted: "2026-01-01T00:02:00Z"}).out,
			(#Pod & {name: "aprende-electric-old2", hash: "5c4a", created: "2026-01-01T00:00:11Z", deleted: "2026-01-01T00:02:00Z"}).out,
			(#Pod & {name: "aprende-electric-old3", hash: "5c4a", created: "2026-01-01T00:00:12Z"}).out,
			(#Pod & {name: "aprende-electric-old4", hash: "5c4a", created: "2026-01-01T00:00:13Z"}).out,
		]
		logs: {
			"aprende-electric-new/electric":  "new\n"
			"aprende-electric-old4/electric": "old\n"
			"aprende-electric-old3/electric": "old\n"
			"aprende-electric-old2/electric": "old\n"
		}
	}
	says: [
		"pods: 5, not ready: 5, 1 of the new ReplicaSet",
		"pod aprende-electric-new [new ReplicaSet]: phase Running",
		"pod aprende-electric-old2 [older ReplicaSet] TERMINATING since 2026-01-01T00:02:00Z",
		"pod aprende-electric-old3 [older ReplicaSet]: phase Running",
	]
	order: ["pod aprende-electric-new [new ReplicaSet]", "pod aprende-electric-old4 [older ReplicaSet]", "pod aprende-electric-old3 [older ReplicaSet]", "pod aprende-electric-old2 [older ReplicaSet] TERMINATING"]
	silent: ["pod aprende-electric-old1"]
}

rolloutEvidence: "a log of a thousand lines and a very long one": {
	why: "a log is kept as its last lines and bytes only; the long line is cut in the file by the byte limit and nothing of it is in the output"
	scenario: {
		pods: [(#Pod & {name: "aprende-electric-lll"}).out]
		logs: "aprende-electric-lll/electric": strings.Join([for i in list.Range(1, 1001, 1) {"line \(i)"}], "\n") + "\n" + strings.Repeat("x", 400) + "\n"
	}
	says: ["log (current): 200 lines read", "container logs and termination messages: 201 lines, masked, mode 0600, in"]
	silent: ["line 1000", strings.Repeat("x", 100)]
	fileSays: ["line 1000", "line 802"]
	fileSilent: ["line 801\n", "line 800"]
}

rolloutEvidence: "a release with nowhere to keep the logs": {
	why: "a tenant's release runs in a pod: the logs are not kept, the output says so, and the evidence is not complete"
	scenario: {
		pods: [(#Pod & {name: "aprende-electric-nnn"}).out]
		logs: "aprende-electric-nnn/electric": "secret app text\n"
	}
	noHome: true
	says: [
		"container logs and termination messages: NOT KEPT, this release has nowhere lasting to write them",
		"the evidence of deployment/aprende-electric is INCOMPLETE: 0 part(s) NOT READ and 1 item(s) LEFT OUT by the limits",
	]
	silent: ["secret app text", "is complete: every part was read"]
	noFile: true
}

// Each wait of the flow that waits for a Deployment's rollout, with a Deployment only it waits for failing. `world` is how the test builds the release.
#Wait: {
	world: "ticker" | "plain" | "clock" | "handover"
	dep:   string
	// the pod that does not become ready
	scenario: #Scenario & {
		"dep": dep
		pods: [(#Pod & {name: "\(dep)-aaa", "dep": dep}).out]
		logs: "\(dep)-aaa/electric": "app text\n"
	}
}

rolloutWaits: [string]: #Wait

rolloutWaits: "the runtime services' wait": {world: "ticker", dep: "aprende-ticker"}
rolloutWaits: "the components' wait":       {world: "plain", dep: "aprende-caddy"}
rolloutWaits: "the clocks' wait":           {world: "clock", dep: "aprende-flagd-clock"}
rolloutWaits: "a clock's handover wait":    {world: "handover", dep: "aprende-flagd-clock"}
