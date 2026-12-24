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
	readyMessage: *"containers with unready status: [electric]" | string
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
				{type: "Ready", status: [if ready {"True"}, "False"][0], lastTransitionTime: "2026-01-01T00:00:07Z", if !ready {reason: "ContainersNotReady", message: readyMessage}},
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
	depMessage: *"ReplicaSet \"\(dep)-6d5f\" has timed out progressing." | string
	deployment: {
		metadata: {name: dep, annotations: "deployment.kubernetes.io/revision": "4"}
		spec: {
			replicas: 1
			selector: matchLabels: app: dep
			template: spec: containers: [{name: "electric", env: [{name: "DATABASE_URL", value: "postgres://app:envsecret@db:5432/app"}]}]
		}
		status: {
			replicas: 1, updatedReplicas: 1, unavailableReplicas: 1
			conditions: [{type: "Progressing", status: "False", reason: "ProgressDeadlineExceeded", message: depMessage}]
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
	// what a refusal adds to its message (stderr), and the reads that answer something that is not JSON, or over 1 MiB
	refuseText: *"" | string
	garble: *[] | [...string]
	big: *[] | [...string]
	// the reads that answer `{}`, which is not a list of items
	empty: *[] | [...string]
	// what the failed `rollout status` adds to its message
	rolloutText: *"" | string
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
	// the program that bounds the reads (PRONTO_EVIDENCE_PYTHON), none for the engine's own
	python: *"" | string
	// a `cat` that never ends: the file's write hangs
	slowCat: *false | bool
	// the program that masks the app's text dies at once (exit 101, as the regex engine's panic does)
	maskChildDies: *false | bool
	// text the first line of the evidence (the one that quotes kubectl's error) does not have
	firstLineSilent: *[] | [...string]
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
		"events: NOT READ: exit 124: no answer in 2",
		"server load: NOT READ: kubectl top nodes: exit 124: no answer in",
		"log (current): NOT READ: exit 125: skipped: the evidence's time budget was spent",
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
_forms3: [
	"auth=auth17secret and rest",
	"x_auth: xauth18secret",
	"{\"jwt\":\"jwt19secret\"}",
	"sig=sig20secret",
	"password%3Dpct21secret",
]
_forms4: [
	"login password \"quo22secret\" done",
	"dial root:userinfo23secret@dbhost:5432",
	"mailed bob.mail24secret@example.com today",
	"first line\nPASSWORD=join25secret\nthen laterline26secret",
]
_formEvents1: [for m in _forms1 {(#Ev & {msg: m}).out}]
_formEvents2: [for m in _forms2 {(#Ev & {msg: m}).out}]
_formEvents3: [for m in _forms3 {(#Ev & {msg: m}).out}]
_formEvents4: [for m in _forms4 {(#Ev & {msg: m}).out}]
_formSecrets: ["auth17secret", "xauth18secret", "jwt19secret", "sig20secret", "pct21secret", "quo22secret", "userinfo23secret", "mail24secret", "join25secret", "jsonsecret1", "arrowsecret2", "hdrsecret3value", "unterm4secret", "sl/ash5secret", "ash5secret", "cookiesecret6", "awssecret7", "dbkeysecret8", "clipassword9", "ghp_abcdefghijklmnop", "privkeybody10", "sess11secret", "pub12secret", "sig13secret", "apikey14secret", "cookie15secret"]

rolloutEvidence: "a credential in an event, a log and a termination message": {
	why: "sixteen forms of a credential in events, the log and the termination message are masked or kept to the file, in the file too; the pod's environment and Secret names are never printed"
	scenario: {
		pods: [
			(#Pod & {
				name: "aprende-electric-hhh", restarts: 1, created: "2026-01-01T00:00:03Z"
				state: waiting: {reason: "CrashLoopBackOff", message: "back-off 40s restarting failed container=electric"}
				lastState: terminated: {exitCode: 1, reason: "Error", message: "dial postgres://app:termsecret@db:5432/app failed\nPASSWORD=termpw8\nlater termtail9"}
			}).out,
			(#Pod & {name: "aprende-electric-hhi", created: "2026-01-01T00:00:02Z"}).out,
			(#Pod & {name: "aprende-electric-hhj", created: "2026-01-01T00:00:01Z"}).out,
			(#Pod & {name: "aprende-electric-hhk", created: "2026-01-01T00:00:00Z"}).out,
		]
		events: {
			"aprende-electric-hhh": _formEvents1
			"aprende-electric-hhi": _formEvents2
			"aprende-electric-hhj": _formEvents3
			"aprende-electric-hhk": _formEvents4
		}
		logs: {
			"aprende-electric-hhh/electric":          "connecting to postgres://app:hunter2@db:5432/app?sslmode=disable\nDATABASE_PASSWORD=hunter2 host=db\n{\"token\":\"tok-abcdef123456\",\"msg\":\"auth\"}\nAuthorization: Bearer abcdefghijklmnop\n"
			"aprende-electric-hhh/electric/previous": "password: \"two words\" rejected\n\(strings.Join(_forms1, "\n"))\n"
			"aprende-electric-hhi/electric":          "-----BEGIN RSA PRIVATE KEY-----\nrsabody16\n-----END RSA PRIVATE KEY-----\n\(strings.Join(_forms2, "\n"))\n"
			"aprende-electric-hhj/electric":          strings.Join(_forms3, "\n") + "\n"
			"aprende-electric-hhk/electric":          strings.Join(_forms4, "\n") + "\n"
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
	silent: list.Concat([_formSecrets, ["termpw8", "termtail9", "laterline26secret", "hunter2", "tok-abcdef123456", "abcdefghijklmnop", "two words", "termsecret", "envsecret", "app-secrets", "rsabody16", "dial postgres://app", "second line"]])
	fileSays: ["connecting to postgres://***@db:5432/app", "DATABASE_PASSWORD=***", "Authorization: ***", "password: ***", "***private key***", "dial postgres://***@db:5432/app failed"]
	fileSilent: list.Concat([_formSecrets, ["termpw8", "termtail9", "hunter2", "tok-abcdef123456", "abcdefghijklmnop", "two words", "termsecret", "rsabody16"]])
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

rolloutEvidence: "events come before logs, and logs that hang do not take them away": {
	why: "three containers whose log reads each hang use the whole time bound; the events, read first, are already printed, and the node usage too"
	scenario: {
		pods: [(#Pod & {name: "aprende-electric-ooo", names: ["c1", "c2", "c3"]}).out]
		events: "aprende-electric-ooo": [(#Ev & {msg: "probe event first"}).out]
		hang: ["logs"]
	}
	bounds: {seconds: 5, call: 2}
	maxSeconds: 40
	says: [
		"Warning Failed x1: probe event first",
		"node-1 3900m 97%",
		"container c1 log (current): NOT READ: exit 124: no answer in 2",
		"INCOMPLETE",
	]
	order: ["Warning Failed x1: probe event first", "server load: the load average", "logs of pod aprende-electric-ooo", "container c1 log (current): NOT READ"]
	silent: ["is complete: every part was read"]
	noFile: true
}

rolloutEvidence: "an answer that is broken or too big": {
	why: "events that are not JSON and ReplicaSets over 1 MiB are each NOT READ; the pods, the logs and the file still come"
	scenario: {
		pods: [(#Pod & {name: "aprende-electric-ppp"}).out]
		logs: "aprende-electric-ppp/electric": "the app said hello\n"
		garble: ["events"]
		big: ["replicasets"]
	}
	says: [
		"events: NOT READ: the answer was not JSON, so it was not read",
		"NOT READ: the ReplicaSets (-l app=aprende-electric): exit 126: the answer was over 1 MiB, so it was not read",
		"pod aprende-electric-ppp: phase Running",
		"container electric log (current): 1 lines read",
		"container logs and termination messages: 2 lines, masked, mode 0600, in",
		"INCOMPLETE: 2 part(s) NOT READ and 0 item(s) LEFT OUT",
	]
	silent: ["is complete: every part was read", "the app said hello"]
	fileSays: ["the app said hello"]
}

rolloutEvidence: "a credential in a condition, a waiting message and a refused read": {
	why: "a made-up secret in a pod condition, in a waiting message, in a Deployment condition and in the stderr of a refused read is masked wherever the API's own text is printed"
	scenario: {
		depMessage: "rollout stuck, key=depsecret4 was rejected"
		pods: [(#Pod & {
			name: "aprende-electric-qqq", readyMessage: "probe said token=condsecret1"
			state: waiting: {reason: "CrashLoopBackOff", message: "back-off password=waitsecret2"}
		}).out]
		refuse: ["events"]
		refuseText: ": request id apikey=refusesecret3"
	}
	says: [
		"deployment condition: Progressing=False (ProgressDeadlineExceeded): rollout stuck, key=***",
		"condition Ready=False (ContainersNotReady) since 2026-01-01T00:00:07Z: probe said token=***",
		"state: waiting (CrashLoopBackOff): back-off password=***",
		"events: NOT READ: exit 1: Error from server (Forbidden): events is forbidden: User cannot list resource: request id apikey=***",
	]
	silent: ["depsecret4", "condsecret1", "waitsecret2", "refusesecret3"]
	noFile: true
}

rolloutEvidence: "no python3 to bound the reads": {
	why: "without the program that bounds a read, no read can be made: the evidence says so, plainly, and the release still fails and rolls back"
	scenario: pods: [(#Pod & {name: "aprende-electric-sss"}).out]
	python: "python3-absent-for-the-test"
	says: [
		"NOT READ: deployment/aprende-electric: exit 127: python3-absent-for-the-test is missing, so no read can be bounded",
		"the evidence of deployment/aprende-electric is INCOMPLETE: the Deployment was not read",
	]
	silent: ["is complete: every part was read"]
	noFile: true
}

// What a tenant's release does when a rollout fails: it reads the Deployment and its pods (a publisher may) and says what it left out. It does not ask for the node's usage, it reads no log and writes no file, even where
// PRONTO_EVIDENCE_DIR names a real folder.
tenantEvidence: [string]: {
	scenario: #Scenario
	says: [...string]
	silent: [...string]
}

tenantEvidence: "a tenant's failed rollout": {
	scenario: {
		dep: "game-crud"
		pods: [(#Pod & {name: "game-crud-aaa", dep: "game-crud"}).out]
		logs: "game-crud-aaa/electric": "tenant app text\n"
	}
	says: [
		"deployment/game-crud in",
		"did not finish its rollout",
		"pod game-crud-aaa [new ReplicaSet]: phase Running",
		"server load: LEFT OUT: a tenant's release does not read the node's usage",
		"container logs and termination messages: NOT KEPT, this release has nowhere lasting to write them",
		"INCOMPLETE: 0 part(s) NOT READ and 2 item(s) LEFT OUT",
	]
	silent: ["tenant app text", "node-1 3900m", "is complete: every part was read"]
}

// The evidence folder of a release (`evidence-keep`): how it is found and what is left after a write of the file `ns-x-20260101T000000-1.log`.
#Keep: {
	why: string
	folder: "new" | "mode0755" | "symlink" | "symlinkSlash" | "symlinkDot" | "relative" | "others"
	// files already in the folder (or in what a symlink points at), and how many days old
	old: *[] | [...{name: string, days: int}]
	// a `cat` that writes part of the file and fails
	failingCat: *false | bool
	ok:         bool
	says:       *"" | string
	// afterwards: the mode of the folder (or what the link points at), of the new file, whether it is there, and the files left besides it
	dirMode:  string
	fileMode: *"" | string
	newFile:  bool
	files:    *[] | [...string]
}

evidenceKeep: [string]: #Keep

evidenceKeep: "a new folder": {
	why: "made mode 0700, the file mode 0600"
	folder: "new", ok: true, dirMode: "700", fileMode: "600", newFile: true
}
evidenceKeep: "a folder that is mode 0755": {
	why: "an existing folder of the release user's is brought to 0700"
	folder: "mode0755", ok: true, dirMode: "700", fileMode: "600", newFile: true
}
evidenceKeep: "a symbolic link": {
	why: "refused, and what it points at keeps its mode: chmod would have followed it"
	folder: "symlink", ok: false, says: "the folder is a symbolic link", dirMode: "755", newFile: false
}
evidenceKeep: "a relative path": {
	why: "refused"
	folder: "relative", ok: false, says: "the folder is not an absolute path", dirMode: "", newFile: false
}
evidenceKeep: "a write that fails part-way": {
	why: "the partial file is removed"
	folder: "mode0755", failingCat: true, ok: false, says: "the write failed", dirMode: "700", newFile: false
}
evidenceKeep: "old files of ours": {
	why: "only our own pronto-evidence- files older than 14 days go: one 13 days old, a recent one, a .log of another name (even one in our date form) and any other file stay"
	folder: "mode0755"
	old: [
		{name: "pronto-evidence-ns-deployment-aprende-electric-20250101T000000-1.log", days: 15},
		{name: "pronto-evidence-ns-deployment-aprende-crud-20250101T000000-2.log", days: 13},
		{name: "pronto-evidence-ns-deployment-aprende-auth-20250101T000000-3.log", days: 3},
		{name: "backup-20250101T000000-1.log", days: 30},
		{name: "notes.log", days: 30},
		{name: "other.txt", days: 30},
		{name: "pronto-evidence-ns-x-2025-01-01-1.log", days: 30},
	]
	ok: true, dirMode: "700", fileMode: "600", newFile: true
	files: ["backup-20250101T000000-1.log", "notes.log", "other.txt", "pronto-evidence-ns-deployment-aprende-auth-20250101T000000-3.log", "pronto-evidence-ns-deployment-aprende-crud-20250101T000000-2.log", "pronto-evidence-ns-x-2025-01-01-1.log"]
}
evidenceKeep: "a symbolic link with a slash after it": {
	why: "refused: `link/` does not get past the test for a link"
	folder: "symlinkSlash", ok: false, says: "the folder is a symbolic link", dirMode: "755", newFile: false
}
evidenceKeep: "a symbolic link with a dot after it": {
	why: "refused: `link/.` neither"
	folder: "symlinkDot", ok: false, says: "the folder is a symbolic link", dirMode: "755", newFile: false
}
evidenceKeep: "a folder of another user": {
	why: "refused before anything is changed (a folder the release user does not own)"
	folder: "others", ok: false, says: "the folder is not a folder of the release user", dirMode: "755", newFile: false
}

// Where the folder is (`evidence-dir`): the variable, its "off", else the release user's state folder, and none where there is no absolute home.
evidenceDir: [string]: {env: {[string]: string}, want: string}
evidenceDir: "the variable": {env: {PRONTO_EVIDENCE_DIR: "/x/y", HOME: "/h"}, want: "/x/y"}
evidenceDir: "off": {env: {PRONTO_EVIDENCE_DIR: "off", HOME: "/h"}, want: ""}
evidenceDir: "the state folder": {env: {PRONTO_EVIDENCE_DIR: "", HOME: "/h"}, want: "/h/.local/state/pronto-release/evidence"}
evidenceDir: "no home": {env: {PRONTO_EVIDENCE_DIR: "", HOME: ""}, want: ""}
evidenceDir: "a relative home": {env: {PRONTO_EVIDENCE_DIR: "", HOME: "relative/home"}, want: ""}

rolloutEvidence: "a secret on an earlier line of a refused read's stderr": {
	why: "the name is on a line before the last two: the whole of stderr is masked before it is shortened, so the value two lines later is not printed"
	scenario: {
		pods: [(#Pod & {name: "aprende-electric-ttt"}).out]
		refuse: ["events"]
		refuseText: ":\nAuthorization:\n  abcshort99\n  second line"
	}
	says: ["events: NOT READ: exit 1:", "Authorization:***"]
	silent: ["abcshort99", "second line"]
	noFile: true
}

rolloutEvidence: "a stderr longer than 4 KiB": {
	why: "kubectl's stderr is kept as its last 4 KiB without its partial first line (here the only line, whose name is gone), and the output says it was cut"
	scenario: {
		pods: [(#Pod & {name: "aprende-electric-uuu"}).out]
		refuse: ["events"]
		refuseText: ": Authorization: " + strings.Repeat("partialsecret ", 400)
	}
	says: ["events: NOT READ: exit 1: [stderr was cut to its last 4 KiB]"]
	silent: ["partialsecret"]
	noFile: true
}

_digest: "3636" + strings.Repeat("ab", 30)

rolloutEvidence: "a failed image pull keeps the image name and tag readable": {
	why: "the userinfo rule must not take the registry host, the name and the tag of an image for user:pass; the digest alone is masked"
	scenario: {
		pods: [(#Pod & {name: "aprende-electric-vvv"}).out]
		events: "aprende-electric-vvv": [(#Ev & {msg: "Failed to pull image \"127.0.0.1:5000/brawl-chess-database:18@sha256:\(_digest)\": rpc error: not found"}).out]
		logs: "aprende-electric-vvv/electric": "x\n"
	}
	says: ["Failed to pull image \"127.0.0.1:5000/brawl-chess-database:18@sha256:***\": rpc error: not found"]
	silent: [_digest, "/***@sha256"]
}

rolloutEvidence: "an answer that is not a list of items": {
	why: "`{}` for the pods is not an empty list: it is NOT READ, and the evidence is not complete"
	scenario: {
		pods: [(#Pod & {name: "aprende-electric-www"}).out]
		empty: ["pods"]
	}
	says: [
		"NOT READ: the pods (-l app=aprende-electric): the answer had no list of items, so it was not read",
		"INCOMPLETE: 1 part(s) NOT READ",
	]
	silent: ["is complete: every part was read", "the Deployment has no pods"]
	noFile: true
}

rolloutEvidence: "a secret in kubectl's own error": {
	why: "the first line of the evidence quotes kubectl's error: it is masked (the final account of the failure keeps kubectl's message whole)"
	scenario: {
		pods: [(#Pod & {name: "aprende-electric-xxx"}).out]
		rolloutText: " password=firstsecret5"
	}
	says: ["did not finish its rollout"]
	firstLineSilent: ["firstsecret5"]
}

rolloutEvidence: "a name and its value on the next line": {
	why: "an environment dump names DB_PASSWORD on one line and gives its value on the next, in an event and in a log"
	scenario: {
		pods: [(#Pod & {name: "aprende-electric-yyy"}).out]
		events: "aprende-electric-yyy": [(#Ev & {msg: "dump: name: DB_PASSWORD\nvalue: pairsecret10"}).out, (#Ev & {msg: "{\"name\":\"API_TOKEN\",\"value\":\"pairsecret12\"}", ts: "2026-01-01T00:01:01Z"}).out]
		logs: "aprende-electric-yyy/electric": "- name: DB_PASSWORD\n  value: pairlogsecret11\n"
	}
	says: ["the evidence of deployment/aprende-electric is complete"]
	silent: ["pairsecret10", "pairsecret12", "pairlogsecret11"]
	fileSays: ["name: DB_PASSWORD"]
	fileSilent: ["pairlogsecret11"]
}

rolloutEvidence: "a write of the file that never ends": {
	why: "a stuck disk: the write is stopped at the time bound with its partial file removed, the output says it was not kept, and the release still fails and rolls back"
	scenario: {
		pods: [(#Pod & {name: "aprende-electric-zzz"}).out]
		logs: "aprende-electric-zzz/electric": "the app said hello\n"
	}
	slowCat: true
	bounds: {seconds: 3, call: 2}
	maxSeconds: 40
	says: ["container logs and termination messages: NOT KEPT, writing", "the write took longer than its time bound", "INCOMPLETE: 1 part(s) NOT READ"]
	silent: ["the app said hello", "is complete: every part was read"]
	noFile: true
}

// What an engineer needs stays readable: each of these comes out of the mask exactly as it went in.
maskReadable: [
	"failed to start container \"auth\": Error response from daemon: failed to create task: exec: \"/app/auth\": executable file not found in $PATH",
	"deployment/aprende-auth in aprende did not finish its rollout (kubectl rollout status deployment/aprende-auth: error: deployment \"aprende-auth\" exceeded its progress deadline)",
	"Failed to pull image \"127.0.0.1:5000/aprende-auth:release\": rpc error: code = NotFound desc = failed to pull and unpack image",
	"Error: secret \"aprende-service-token\" not found",
	"Error from server (NotFound): secrets \"aprende-service-token\" not found",
	"signal: killed, author: bob, design: x, signature algorithm unsupported",
	"MountVolume.SetUp failed for volume \"jwt-config\": secret \"aprende-jwt\" not found",
]

// Masking a long run that holds no secret takes milliseconds: a log of 256 KiB in each shape that made a rule slow, under `seconds`.
maskTimed: [string]: {unit: string, times: int, seconds: int}
maskTimed: "dashes":   {unit: "a-a-a-", times: 43000, seconds: 3}
maskTimed: "colons":   {unit: "a:a:a:", times: 43000, seconds: 3}
maskTimed: "dots":     {unit: "a.b.c.", times: 43000, seconds: 3}
maskTimed: "key runs": {unit: "a-key-", times: 43000, seconds: 3}
maskTimed: "ats":      {unit: "a@a@", times: 65000, seconds: 3}
// the lines that made the regex engine panic (its backtracking limit; no `try` catches that) in a rule of 618f4f3b
maskTimed: "a column log":   {unit: strings.Repeat("name: a_key ", 100) + "\n", times: 200, seconds: 3}
maskTimed: "json name lists": {unit: strings.Repeat("{\"name\": \"a_key\", \"name\": \"b_key\"}, ", 30) + "\n", times: 200, seconds: 3}

rolloutEvidence: "a masking child that dies": {
	why: "the program that masks the app's text exits 101: the logs and the termination message are NOT READ and none of their text is printed or kept, and the release still rolls back, frees its lease and ends with kubectl's own error"
	scenario: {
		pods: [(#Pod & {
			name: "aprende-electric-mmm", restarts: 2
			state: waiting: {reason: "CrashLoopBackOff", message: "back-off 40s restarting failed container=electric"}
			lastState: terminated: {exitCode: 1, reason: "Error", message: "termination text of the app"}
		}).out]
		logs: {
			"aprende-electric-mmm/electric":          "current text of the app\n"
			"aprende-electric-mmm/electric/previous": "previous text of the app\n"
		}
	}
	maskChildDies: true
	says: [
		"termination message of aprende-electric-mmm/electric: NOT READ: the masking failed (exit 101), so the text was not kept",
		"container electric log (current): NOT READ: the masking failed (exit 101), so the text was not kept",
		"container electric log (previous run): NOT READ: the masking failed (exit 101), so the text was not kept",
		"INCOMPLETE: 3 part(s) NOT READ",
	]
	silent: ["text of the app", "is complete: every part was read"]
	noFile: true
}

rolloutEvidence: "a very large log of columns": {
	why: "a log of 200 lines of 100 `name: a_key` each (240 KB) took the whole release down before its rollback when masked in the release's own process; masked in a child, the release rolls back with the log kept and masked in the file"
	scenario: {
		pods: [(#Pod & {name: "aprende-electric-ccd"}).out]
		logs: "aprende-electric-ccd/electric": strings.Join([for i in list.Range(0, 200, 1) {strings.Repeat("name: a_key ", 100)}], "\n") + "\n"
	}
	says: ["container electric log (current): 200 lines read", "the evidence of deployment/aprende-electric is complete"]
	fileSays: ["name: a_key"]
	fileSilent: []
}
