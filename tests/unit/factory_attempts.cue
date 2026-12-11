// The meter's attempt ledger and the run lock (PRONTO-3374; factory/meter.cue `attempts`, meter.js, ledger.ts, meter.ts state API, factory/state.ts):
// the table of moves, one active attempt per issue, terminal states final, the transcript limits and the state API's refusals, run over a temporary SQLite ledger
// and transcript folder. Every issue, run id, token and byte count is an invented placeholder.
package unit

import (
	"list"
	"strings"
)

_aOpenReq: {method: "POST", path: "/v1/attempts"}
_aOpen: {_aOpenReq, body: {issue: "PRONTO-1", kind: "implement", runId: "run-aaaaaaaa-0001", capUsd: 3}}
_aOpen2: {method: "POST", path: "/v1/attempts", body: {issue: "PRONTO-1", kind: "implement", runId: "run-aaaaaaaa-0002", capUsd: 3}}
_aOther: {method: "POST", path: "/v1/attempts", body: {issue: "PRONTO-2", kind: "implement", runId: "run-bbbbbbbb-0001", capUsd: 3}}
_aTo: {method: "POST", path: "/v1/attempts/PRONTO-1/1/transition"}
_aT0: "2026-12-10T15:00:00Z"
// the meter waits 1800 s before it ends a silent attempt
_aT1: "2026-12-10T15:29:00Z"
_aT2: "2026-12-10T15:31:00Z"
_aT3: "2026-12-10T15:58:00Z"

_aReg: {method: "POST", path: "/v1/runs", body: {runId: "run-aaaaaaaa-0001", issue: "PRONTO-1", key: "attempt-run-key-0123456789abcdefghij", caps: {attempt: 1, issue: 2, week: 5}}}

cases: {
	"factory attempts: the table allows open > running > publishing > closed, and stopped or failed from any state before": {suite: "factory", steps: [
		{call: "factoryrun.attemptMoves", args: [], holds: {
			allowed: ["open>running", "open>stopped", "open>failed", "running>publishing", "running>closed", "running>stopped", "running>failed", "publishing>closed", "publishing>stopped", "publishing>failed"]
			statuses: [409]
		}, why: "the ten moves of the design (running>closed is a run that does not publish); every other pair, a state to itself included, is 409"
		},
		{get: "refused.length", expect: 26},
	]}
	"factory attempts: an exit code means a terminal state": {suite: "factory", steps: [
		{call: "factoryrun.exitStates", args: [[0, 5, 7, 1, 3, 6, 8, 9, 130]], expect: {"0": "closed", "5": "stopped", "7": "stopped", "1": "failed", "3": "failed", "6": "failed", "8": "failed", "9": "failed", "130": "failed"}},
	]}
	"factory attempts: a second open attempt for the same issue is refused 409, another issue is not, and a closed one frees the lock": {suite: "factory", steps: [
		{call: "factoryrun.attemptsRun", args: [{steps: [
			_aOpen,
			_aOpen2,
			_aOther,
			{_aTo, body: {to: "running"}},
			{_aTo, body: {to: "closed", exit: 0}},
			_aOpen2,
		]}], holds: {
			steps: [
				{status: 201, json: {key: "PRONTO-1", n: 1, kind: "implement", state: "open", runId: "run-aaaaaaaa-0001", active: true, takenOver: null}},
				{status: 409, json: {error: {type: "invalid_request_error", active: {n: 1, state: "open", runId: "run-aaaaaaaa-0001", kind: "implement"}}}},
				{status: 201, json: {key: "PRONTO-2", n: 1}},
				{status: 200, json: {state: "running"}},
				{status: 200, json: {state: "closed", active: false}},
				{status: 201, json: {n: 2, runId: "run-aaaaaaaa-0002", state: "open"}},
			]
			attempts: [
				{key: "PRONTO-1", n: 1, state: "closed", ended: 1, exit: 0},
				{key: "PRONTO-1", n: 2, state: "open", ended: 0},
				{key: "PRONTO-2", n: 1, state: "open", ended: 0},
			]
		}, why: "the refused open wrote nothing: PRONTO-1 has the one row until its first attempt is closed, then n=2"
		},
	]}
	"factory attempts: the ledger itself refuses a second active attempt of an issue (a unique partial index)": {suite: "factory", steps: [
		{call: "factoryrun.activeIndexRefuses", args: [], holds: {error: "UNIQUE constraint failed: attempts.key", other: null, mac: null}, why: "two closed or failed rows and one active are fine; a Mac row with no state is not held to it"},
		{call: "factoryrun.attemptsRun", args: [{steps: []}]},
		{get: "index", matches: "CREATE UNIQUE INDEX attempts_one_active ON attempts \\(key\\) WHERE state IN \\('open', 'running', 'publishing'\\)"},
	]}
	"factory attempts: a terminal state is final (no move, no heartbeat, no transcript)": {suite: "factory", steps: [
		{call: "factoryrun.attemptsRun", args: [{steps: [
			_aOpen,
			{_aTo, body: {to: "running"}},
			{_aTo, body: {to: "stopped", exit: 5, reason: "stopped by the meter: cap: attempt"}},
			{_aTo, body: {to: "running"}},
			{_aTo, body: {to: "closed", exit: 0}},
			{_aTo, body: {to: "stopped", reason: "again"}},
			{method: "POST", path: "/v1/attempts/PRONTO-1/1/heartbeat"},
			{method: "PUT", path: "/v1/attempts/PRONTO-1/1/transcripts/s.jsonl", bytes: 10},
			{method: "GET", path: "/v1/attempts/PRONTO-1/1"},
		]}], holds: {
			steps: [
				{status: 201}, {status: 200}, {status: 200, json: {state: "stopped", exit: 5, active: false}},
				{status: 409, json: {state: "stopped", error: {message: "the attempt is stopped, which is final"}}},
				{status: 409, json: {state: "stopped"}},
				{status: 409, json: {state: "stopped"}},
				{status: 409}, {status: 409},
				{status: 200, json: {state: "stopped", exit: 5}},
			]
			attempts: [{state: "stopped", ended: 1, exit: 5}]
			files: []
		}},
	]}
	"factory attempts: GET /v1/attempts lists the active attempts of every issue and none that ended": {suite: "factory", steps: [
		{call: "factoryrun.attemptsRun", args: [{steps: [
			_aOpen,
			_aOther,
			{method: "GET", path: "/v1/attempts"},
			{_aTo, body: {to: "running"}},
			{_aTo, body: {to: "stopped", exit: 5, reason: "stopped by the meter: cap: attempt"}},
			{method: "GET", path: "/v1/attempts"},
		]}], holds: {
			steps: [{status: 201}, {status: 201}, {status: 200, json: {attempts: [{runId: "run-aaaaaaaa-0001", active: true}, {runId: "run-bbbbbbbb-0001", active: true}]}}, {status: 200}, {status: 200}, {status: 200, json: {attempts: [{runId: "run-bbbbbbbb-0001", active: true}]}}]
		}},
	]}
	"factory attempts: an attempt cannot skip a state, and failed or stopped must say why": {suite: "factory", steps: [
		{call: "factoryrun.attemptsRun", args: [{steps: [
			_aOpen,
			{_aTo, body: {to: "publishing"}},
			{_aTo, body: {to: "closed"}},
			{_aTo, body: {to: "failed"}},
			{_aTo, body: {to: "stopped", exit: 5}},
			{_aTo, body: {to: "elsewhere"}},
			{_aTo, body: {to: "running", exit: 999}},
			{_aTo, body: {to: "running", pr: 0}},
			{_aTo, body: {to: "running", head: "not a sha"}},
			{_aTo, body: {to: "running", reason: ""}},
			{_aTo, body: "not json"},
			{method: "POST", path: "/v1/attempts/PRONTO-1/1/transition", body: {to: "running"}},
			{_aTo, body: {to: "failed", exit: 6, reason: "Actor 1 git setup failed"}},
		]}], holds: {
			steps: [
				{status: 201},
				{status: 409, json: {state: "open", error: {message: "an attempt cannot move from open to publishing"}}},
				{status: 409, json: {state: "open"}},
				{status: 400, json: {error: {message: "a move to failed must say why (reason)"}}},
				{status: 400},
				{status: 400, json: {error: {message: "to is not an attempt state"}}},
				{status: 400}, {status: 400}, {status: 400},
				{status: 200, json: {state: "running", reason: ""}},
				{status: 400},
				{status: 409, json: {state: "running"}},
				{status: 200, json: {state: "failed", exit: 6, reason: "Actor 1 git setup failed"}},
			]
			attempts: [{state: "failed", exit: 6, ended: 1}]
		}},
	]}
	"factory attempts: an issue's attempt numbers go on from the Mac's rows, and only the meter's own attempts are moved": {suite: "factory", steps: [
		{call: "factoryrun.attemptsRun", args: [{seed: [{key: "PRONTO-1", n: 1}, {key: "PRONTO-1", n: 2, kind: "fix"}], steps: [
			_aOpen,
			{method: "POST", path: "/v1/attempts/PRONTO-1/2/transition", body: {to: "running"}},
			{method: "GET", path: "/v1/attempts/PRONTO-1"},
		]}], holds: {steps: [{status: 201, json: {n: 3}}, {status: 404}, {status: 200}]}, why: "a row with no state was recorded whole by the Mac: it is listed, never moved"
		},
		{get: "steps.2.json.attempts.length", expect: 3},
	]}
	"factory attempts: a silent attempt is ended failed and its lock taken over; a heartbeat or a run status poll keeps it": {suite: "factory", steps: [
		{call: "factoryrun.attemptsRun", args: [{steps: [
			_aOpen,
			{_aOpen2, at: _aT1},
			{_aOpen2, at: _aT2},
		]}], holds: {
			steps: [{status: 201}, {status: 409}, {status: 201, json: {n: 2, takenOver: 1, state: "open"}}]
			attempts: [{n: 1, state: "failed", ended: 1, exit: 6}, {n: 2, state: "open", ended: 0}]
		}, why: "29 minutes of silence still holds the lock; past 30 it does not"
		},
		{call: "factoryrun.attemptsRun", args: [{steps: [
			_aOpen,
			{method: "POST", path: "/v1/attempts/PRONTO-1/1/heartbeat", at: _aT1},
			{_aOpen2, at: _aT3},
		]}], holds: {steps: [{status: 201}, {status: 204}, {status: 409}]}, why: "a heartbeat at 29 minutes moves the window: 58 minutes after the open is 29 after it"
		},
		{call: "factoryrun.attemptsRun", args: [{steps: [
			_aOpen,
			_aReg,
			{method: "GET", path: "/v1/runs/run-aaaaaaaa-0001", at: _aT1},
			{_aOpen2, at: _aT3},
		]}], holds: {steps: [{status: 201}, {status: 201}, {status: 200}, {status: 409}]}, why: "the controller's status poll of its run counts as a sign of life"
		},
		{call: "factoryrun.attemptsRun", args: [{steps: [
			_aOpen,
			{_aTo, body: {to: "running"}, at: _aT1},
			{_aOpen2, at: _aT3},
		]}], holds: {steps: [{status: 201}, {status: 200}, {status: 409}]}, why: "so does a move"
		},
	]}
	"factory attempts: the ledger and the transcripts persist across a meter restart": {suite: "factory", steps: [
		{call: "factoryrun.attemptsRun", args: [{steps: [
			_aOpen,
			{_aTo, body: {to: "running"}},
			{method: "PUT", path: "/v1/attempts/PRONTO-1/1/transcripts/s1.jsonl", bytes: 40},
			{restart: true},
			_aOpen2,
			{method: "GET", path: "/v1/attempts/PRONTO-1/1"},
			{method: "GET", path: "/v1/attempts/PRONTO-1/1/transcripts/s1.jsonl"},
			{_aTo, body: {to: "closed", exit: 0}},
		]}], holds: {
			steps: [{status: 201}, {status: 200}, {status: 201, json: {bytes: 40}}, {status: 409, json: {error: {active: {n: 1, state: "running"}}}}, {status: 200, json: {state: "running"}}, {status: 200, text: "xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx"}, {status: 200, json: {state: "closed"}}]
			files: [{name: "run-aaaaaaaa-0001/s1.jsonl", size: 40}]
			attempts: [{state: "closed", exit: 0}]
		}, why: "after the restart the run is still locked, and its transcript is still there"
		},
	]}
	"factory attempts: a transcript is stored once, replaced whole, and limited in size, count and total": {suite: "factory", steps: [
		{call: "factoryrun.attemptsRun", args: [{limits: {maxBytes: 100, maxFiles: 2, maxTotalBytes: 150}, steps: [
			_aOpen,
			{method: "PUT", path: "/v1/attempts/PRONTO-1/1/transcripts/a.jsonl", bytes: 100},
			{method: "PUT", path: "/v1/attempts/PRONTO-1/1/transcripts/a.jsonl", bytes: 60},
			{method: "PUT", path: "/v1/attempts/PRONTO-1/1/transcripts/b.jsonl", bytes: 101},
			{method: "PUT", path: "/v1/attempts/PRONTO-1/1/transcripts/b.jsonl", bytes: 91},
			{method: "PUT", path: "/v1/attempts/PRONTO-1/1/transcripts/b.jsonl", bytes: 90},
			{method: "PUT", path: "/v1/attempts/PRONTO-1/1/transcripts/c.jsonl", bytes: 1},
			{method: "GET", path: "/v1/attempts/PRONTO-1/1/transcripts/c.jsonl"},
			{method: "PUT", path: "/v1/attempts/PRONTO-1/9/transcripts/a.jsonl", bytes: 1},
		]}], holds: {
			steps: [
				{status: 201},
				{status: 201, json: {bytes: 100}},
				{status: 200, json: {bytes: 60}},
				{status: 413, json: {error: {type: "request_too_large"}}},
				{status: 413, json: {error: {message: "an attempt's transcripts may total at most 150 bytes"}}},
				{status: 201, json: {bytes: 90}},
				{status: 413, json: {error: {message: "an attempt may hold at most 2 transcripts"}}},
				{status: 404},
				{status: 404},
			]
			files: [{name: "run-aaaaaaaa-0001/a.jsonl", size: 60}, {name: "run-aaaaaaaa-0001/b.jsonl", size: 90}]
		}, why: "a 101-byte file is over the per-file limit, 60 + 91 is over the total, 60 + 90 is the total exactly, a third file is over the count; a replaced file counts at its new size"
		},
		{call: "factoryrun.transcriptVerdict", args: ["s.jsonl", 16777216], expect: {ok: true, status: 200}, why: "the shipped per-file limit is 16 MiB, and a file of exactly that is stored"},
		{call: "factoryrun.transcriptVerdict", args: ["s.jsonl", 16777217], expect: {ok: false, status: 413}},
		{call: "factoryrun.transcriptVerdict", args: ["c.jsonl", 16777216, {"a.jsonl": 16777216, "b.jsonl": 16777216, "d.jsonl": 16777216, "e.jsonl": 1}], expect: {ok: false, status: 413}, why: "the shipped total is 64 MiB"},
		{call: "factoryrun.transcriptVerdict", args: ["c.jsonl", 16777216, {"a.jsonl": 16777216, "b.jsonl": 16777216, "d.jsonl": 16777216}], expect: {ok: true, status: 200}},
	]}
	"factory attempts: the transcript store has a budget below the volume, and a PUT past it is refused 507": {suite: "factory", steps: [
		{call: "factoryrun.transcriptVerdict", args: ["c.jsonl", 100, {}, 805306268], expect: {ok: true, status: 200}, why: "the budget is 768 MiB of the 1 GiB volume (256 MiB stay for SQLite): 100 bytes fit exactly"},
		{call: "factoryrun.transcriptVerdict", args: ["c.jsonl", 101, {}, 805306268], expect: {ok: false, status: 507}},
		{call: "factoryrun.transcriptVerdict", args: ["c.jsonl", 100, {"c.jsonl": 50}, 805306318], expect: {ok: true, status: 200}, why: "a replaced file counts at its new size"},
		{call: "factoryrun.attemptsRun", args: [{limits: {storeBytes: 100}, steps: [
			_aOpen,
			_aOther,
			{method: "PUT", path: "/v1/attempts/PRONTO-1/1/transcripts/a.jsonl", bytes: 60},
			{method: "PUT", path: "/v1/attempts/PRONTO-2/1/transcripts/a.jsonl", bytes: 50},
			{method: "PUT", path: "/v1/attempts/PRONTO-2/1/transcripts/a.jsonl", bytes: 40},
		]}], holds: {steps: [{status: 201}, {status: 201}, {status: 201}, {status: 507, json: {error: {type: "api_error"}}}, {status: 201}], files: [{name: "run-aaaaaaaa-0001/a.jsonl", size: 60}, {name: "run-bbbbbbbb-0001/a.jsonl", size: 40}]}, why: "the store counts every run's files: 60 + 50 is over 100, 60 + 40 is exactly 100"
		},
		{call: "factoryrun.attemptsRun", args: [{blockNames: ["run-aaaaaaaa-0001/a.jsonl"], steps: [
			_aOpen,
			{method: "PUT", path: "/v1/attempts/PRONTO-1/1/transcripts/a.jsonl", bytes: 10},
		]}], holds: {steps: [{status: 201}, {status: 507, json: {error: {message: "the transcript could not be stored"}}}], files: []}, why: "a write that fails (here the rename, onto a directory) removes its temporary file and says 507"
		},
	]}
	"factory attempts: finished attempts' transcripts are deleted past 7 days and past the newest 8, and a stale temporary file goes": {suite: "factory", steps: [
		{call: "factoryrun.retentionDeletes", args: [[
							{runId: "run-old-00000001", ended: "2026-12-03T14:59:00Z"},
							{runId: "run-edge-0000001", ended: "2026-12-03T15:00:00Z"},
							{runId: "run-new-00000001", ended: "2026-12-10T14:00:00Z"},
		]], expect: ["run-old-00000001"], why: "7 days to the second is kept, a minute older is not"
		},
		{call: "factoryrun.retentionDeletes", args: [[for v in list.Range(0, 11, 1) {{runId: "run-n-\(v+10000000)", ended: "2026-12-10T14:\(v+10):00Z"}}]], expect: ["run-n-10000000", "run-n-10000001", "run-n-10000002"], why: "eleven recent ones: only the newest eight stay"},
		{call: "factoryrun.sweepRun", args: [{
			attempts: [
				{runId: "run-aaaaaaaa-0001", state: "closed", endedAt: "2026-11-01T00:00:00Z"},
				{runId: "run-bbbbbbbb-0001", state: "failed", endedAt: "2026-12-10T10:00:00Z"},
				{runId: "run-cccccccc-0001", state: "running"},
			]
			files: [
				{run: "run-aaaaaaaa-0001", name: "s.jsonl", bytes: 5},
				{run: "run-bbbbbbbb-0001", name: "s.jsonl", bytes: 5},
				{run: "run-bbbbbbbb-0001", name: ".s.jsonl.x.tmp", bytes: 5, ageS: 7200},
				{run: "run-bbbbbbbb-0001", name: ".t.jsonl.y.tmp", bytes: 5, ageS: 60},
				{run: "run-cccccccc-0001", name: "s.jsonl", bytes: 5},
			]
		}], holds: {gone: ["run-aaaaaaaa-0001"], left: ["run-bbbbbbbb-0001/.t.jsonl.y.tmp", "run-bbbbbbbb-0001/s.jsonl", "run-cccccccc-0001/s.jsonl"]}, why: "an old finished attempt's folder goes, a recent one's stays, a running one's stays, a temporary file older than an hour goes"
		},
	]}
	"factory attempts: a transcript name is one safe path segment, and nothing is stored under any other": {suite: "factory", steps: [
		{call: "factoryrun.attemptsRun", args: [{steps: [
			_aOpen,
			{method: "PUT", path: "/v1/attempts/PRONTO-1/1/transcripts/.hidden", bytes: 5},
			{method: "PUT", path: "/v1/attempts/PRONTO-1/1/transcripts/..", bytes: 5},
			{method: "PUT", path: "/v1/attempts/PRONTO-1/1/transcripts/a%2F..%2Fb", bytes: 5},
			{method: "PUT", path: "/v1/attempts/PRONTO-1/1/transcripts/a/b.jsonl", bytes: 5},
			{method: "PUT", path: "/v1/attempts/PRONTO-1/1/transcripts/a b", bytes: 5},
			{method: "DELETE", path: "/v1/attempts/PRONTO-1/1/transcripts/ok.jsonl"},
			{method: "PUT", path: "/v1/attempts/PRONTO-1/1/transcripts/ok.jsonl", bytes: 5},
		]}], holds: {
			steps: [{status: 201}, {status: 404}, {status: 404}, {status: 404}, {status: 404}, {status: 404}, {status: 404}, {status: 201}]
			files: [{name: "run-aaaaaaaa-0001/ok.jsonl", size: 5}]
		}},
		{call: "factoryrun.transcriptName", args: ["abc/subagents/agent-1.jsonl"], matches: "^abc__subagents__agent-1\\.jsonl-[0-9a-f]{8}$"},
		{call: "factoryrun.transcriptName", args: ["s.jsonl"], expect: "s.jsonl-7d576c2e", why: "a name is its path as written and a tag of the whole path"},
		{call: "factoryrun.transcriptName", args: ["a b/c$d.jsonl"], matches: "^a_b__c_d\\.jsonl-[0-9a-f]{8}$"},
		{call: "factoryrun.transcriptName", args: ["/"], expect: null},
		{call: "factoryrun.transcriptName", args: ["x/\(strings.Repeat("y", 200)).jsonl"], matches: "^y{113}\\.jsonl-[0-9a-f]{8}$", why: "a long name keeps its end, 128 characters at most with the tag"},
		{call: "factoryrun.transcriptName", args: ["a/b"], expect: "a__b-3a8e75c1"},
		{call: "factoryrun.transcriptName", args: ["a__b"], expect: "a__b-749bc500", why: "a/b and a__b read alike and are not the same name"},
		{call: "factoryrun.transcriptName", args: ["a b"], expect: "a_b-10a3f9f2"},
		{call: "factoryrun.transcriptName", args: ["a_b"], expect: "a_b-1ba46871"},
		{call: "factoryrun.transcriptName", args: ["\(strings.Repeat("h", 150))1/tail.jsonl"], matches: "^h*1__tail\\.jsonl-[0-9a-f]{8}$"},
		{call: "factoryrun.transcriptDistinct", args: [["\(strings.Repeat("h", 150))1/tail.jsonl", "\(strings.Repeat("h", 150))2/tail.jsonl"]], expect: true, why: "two long paths with the same tail are two names"},
	]}
	"factory attempts: the attempt routes need a reviewed controller token, and a refused call writes nothing": {suite: "factory", steps: [
		{call: "factoryrun.attemptsRun", args: [{
			reviews: {
				"other-audience": {authenticated: true, audiences: ["somebody-else"], username: "system:serviceaccount:pronto-factory:factory-controller"}
				"other-account": {authenticated: true, audiences: ["factory-meter"], username: "system:serviceaccount:pronto-factory:factory-actor"}
				"expired": {authenticated: false}
			}
			steps: [
				{_aOpen, headers: {}},
				{_aOpen, headers: {authorization: "Bearer other-audience"}},
				{_aOpen, headers: {authorization: "Bearer other-account"}},
				{_aOpen, headers: {authorization: "Bearer expired"}},
				{_aOpen, headers: {authorization: "Bearer unknown"}},
				{method: "GET", path: "/v1/attempts/PRONTO-1", headers: {}},
				{method: "PUT", path: "/v1/attempts/PRONTO-1/1/transcripts/s.jsonl", bytes: 3, headers: {authorization: "Bearer other-account"}},
				{method: "GET", path: "/v1/attempts/PRONTO-1/1/transcripts/s.jsonl", headers: {authorization: "Bearer other-audience"}},
				{_aTo, body: {to: "running"}, headers: {authorization: "Bearer expired"}},
			]
		}], holds: {
			steps: [{status: 401}, {status: 403}, {status: 403}, {status: 403}, {status: 403}, {status: 401}, {status: 403}, {status: 403}, {status: 403}]
			attempts: []
			files: []
		}, why: "the same refusals as the run routes: no token 401; wrong audience, another account, an unauthenticated or unknown token 403"
		},
	]}
	"factory attempts: an opening is validated and a lookup that matches nothing is 404": {suite: "factory", steps: [
		{call: "factoryrun.attemptsRun", args: [{steps: [
			{_aOpenReq, body: {issue: "pronto-1", kind: "implement", runId: "run-aaaaaaaa-0001", capUsd: 3}},
			{_aOpenReq, body: {issue: "PRONTO-1", kind: "deploy", runId: "run-aaaaaaaa-0001", capUsd: 3}},
			{_aOpenReq, body: {issue: "PRONTO-1", kind: "implement", runId: "short", capUsd: 3}},
			{_aOpenReq, body: {issue: "PRONTO-1", kind: "implement", runId: "run-aaaaaaaa-0001", capUsd: 0}},
			{_aOpenReq, body: {issue: "PRONTO-1", kind: "implement", runId: "run-aaaaaaaa-0001", capUsd: 100000}},
			{_aOpenReq, body: []},
			{_aOpenReq, body: "{"},
			{method: "GET", path: "/v1/attempts/pronto-1"},
			{method: "GET", path: "/v1/attempts/PRONTO-1/1"},
			{method: "GET", path: "/v1/attempts/PRONTO-1"},
			{method: "PATCH", path: "/v1/attempts/PRONTO-1/1"},
			{method: "GET", path: "/v1/attempts"},
			{method: "POST", path: "/v1/attempts/PRONTO-1/x/transition", body: {to: "running"}},
		]}], holds: {
			steps: [{status: 400}, {status: 400}, {status: 400}, {status: 400}, {status: 400}, {status: 400}, {status: 400}, {status: 404}, {status: 404}, {status: 200, json: {attempts: []}}, {status: 404}, {status: 200, json: {attempts: []}}, {status: 404}]
			attempts: []
		}},
	]}
	"factory attempts: the controller's StateClient holds the lock, ends the attempt in the state its exit means, and fails closed": {suite: "factory", steps: [
		{call: "factoryrun.stateClientRun", args: [{ops: [
			{op: "open", as: "a", issue: "PRONTO-1", runId: "run-aaaaaaaa-0001"},
			{op: "open", as: "b", issue: "PRONTO-1", runId: "run-aaaaaaaa-0002"},
			{op: "open", as: "c", issue: "PRONTO-2", runId: "run-bbbbbbbb-0001"},
			{op: "move", as: "a", to: "running", fields: {claudeStarted: 1}},
			{op: "move", as: "a", to: "publishing"},
			{op: "move", as: "a", to: "open"},
			{op: "close", as: "a", exit: 0, fields: {pr: 7, head: "abcdef0123456789", session: "sess-1", claudeCostUsd: 0.5}},
			{op: "close", as: "a", exit: 6, reason: "late"},
			{op: "open", as: "b", issue: "PRONTO-1", runId: "run-aaaaaaaa-0002"},
			{op: "move", as: "b", to: "running"},
			{op: "close", as: "b", exit: 5, reason: "stopped by the meter: cap: issue"},
			{op: "close", as: "c", exit: 9, reason: "cleanup leaked 1 resource(s)"},
		]}], holds: {
			ops: [
				{op: "open", ok: true, n: 1, takenOver: null}, {op: "state", state: "open", held: true},
				{op: "open", ok: false, why: "held", status: 409}, {op: "state", held: false},
				{op: "open", ok: true, n: 1}, {op: "state"},
				{op: "move", ok: true, state: "running"}, {op: "state"},
				{op: "move", ok: true, state: "publishing"}, {op: "state"},
				{op: "move", ok: false, state: "publishing"}, {op: "state"},
				{op: "close", ok: true, state: "closed"}, {op: "state", state: "closed", held: false},
				{op: "close", ok: true, state: "closed"}, {op: "state", state: "closed"},
				{op: "open", ok: true, n: 2}, {op: "state"},
				{op: "move", ok: true}, {op: "state"},
				{op: "close", ok: true, state: "stopped"}, {op: "state"},
				{op: "close", ok: true, state: "failed"}, {op: "state"},
			]
			attempts: [
				{key: "PRONTO-1", n: 1, state: "closed", exit: 0, reason: null, run_id: "run-aaaaaaaa-0001"},
				{key: "PRONTO-1", n: 2, state: "stopped", exit: 5, reason: "stopped by the meter: cap: issue"},
				{key: "PRONTO-2", n: 1, state: "failed", exit: 9, reason: "cleanup leaked 1 resource(s)"},
			]
		}, why: "the second client for PRONTO-1 is refused while the first holds it; a close is made once (the second says the state it already is); exit 0 closed, 5 stopped, 9 failed"
		},
		{call: "factoryrun.stateClientRun", args: [{down: true, ops: [{op: "open", issue: "PRONTO-1", runId: "run-aaaaaaaa-0001"}, {op: "close", exit: 0}]}], holds: {
			ops: [{op: "open", ok: false, why: "error", status: null}, {op: "state", state: null, held: false}, {op: "close", ok: true}, {op: "state"}]
			attempts: []
		}, why: "a meter that cannot be reached is no lock: nothing starts (a close with nothing held is a no-op)"
		},
	]}
	"factory attempts: a client keeps a transcript's name valid, and a refused upload is logged, never thrown": {suite: "factory", steps: [
		{call: "factoryrun.stateClientRun", args: [{ops: [
			{op: "open", issue: "PRONTO-1", runId: "run-aaaaaaaa-0001"},
			{op: "move", to: "running"},
			{op: "put", rel: "sess-1.jsonl", bytes: 12},
			{op: "put", rel: "sess-1/subagents/agent-a.jsonl", bytes: 7},
			{op: "put", rel: "///", bytes: 7},
			{op: "get", name: "sess-1__subagents__agent-a.jsonl-11101c3e"},
			{op: "get", name: "missing.jsonl"},
			{op: "close", exit: 0},
			{op: "put", rel: "late.jsonl", bytes: 1},
		]}], holds: {
			ops: [
				{op: "open", ok: true}, {op: "state"},
				{op: "move", ok: true}, {op: "state"},
				{op: "put", ok: true}, {op: "state"},
				{op: "put", ok: true}, {op: "state"},
				{op: "put", ok: false}, {op: "state"},
				{op: "get", size: 7}, {op: "state"},
				{op: "get", size: null}, {op: "state"},
				{op: "close", ok: true, state: "closed"}, {op: "state"},
				{op: "put", ok: false}, {op: "state"},
			]
			files: ["run-aaaaaaaa-0001/sess-1.jsonl-c4b599c5", "run-aaaaaaaa-0001/sess-1__subagents__agent-a.jsonl-11101c3e"]
			logs: ["transcript ///: no valid name; not uploaded", "transcript late.jsonl-97580165: the meter answered 409: the attempt is closed, which is final"]
		}, why: "a closed attempt takes no more transcripts"
		},
	]}
	"factory attempts: opening the same run again returns its attempt, and a body past the limit is 413": {suite: "factory", steps: [
		{call: "factoryrun.attemptsRun", args: [{steps: [
			_aOpen,
			_aOpen,
			_aOpen2,
			{_aOpenReq, body: {issue: "PRONTO-1", kind: "implement", runId: "run-aaaaaaaa-0001", capUsd: 3, pad: strings.Repeat("x", 20000)}},
			{_aTo, body: {to: "failed", reason: strings.Repeat("r", 20000)}},
			{_aTo, body: {to: "running"}},
		]}], holds: {
			steps: [{status: 201, json: {n: 1}}, {status: 200, json: {n: 1, state: "open", takenOver: null}}, {status: 409}, {status: 413}, {status: 413}, {status: 200, json: {state: "running"}}]
			attempts: [{key: "PRONTO-1", n: 1, state: "running"}]
		}, why: "a retry of the open the answer to which was lost is the same attempt, not a clash; another run is still 409; the 16 KiB body limit holds for both routes"
		},
	]}
	"factory attempts: an attempt taken over for silence stops its run at the meter, so the old controller's relay calls end": {suite: "factory", steps: [
		{call: "factoryrun.attemptsRun", args: [{steps: [
			_aOpen,
			_aReg,
			{method: "GET", path: "/v1/runs/run-aaaaaaaa-0001"},
			{_aOpen2, at: _aT2},
			{method: "GET", path: "/v1/runs/run-aaaaaaaa-0001", at: _aT2},
			{method: "POST", path: "/v1/attempts/PRONTO-1/1/heartbeat", at: _aT2},
		]}], holds: {
			steps: [{status: 201}, {status: 201}, {status: 200, json: {stopped: false}}, {status: 201, json: {takenOver: 1}}, {status: 200, json: {stopped: true, stopReason: "attempt 1 lost its lock: no sign of life"}}, {status: 409}]
			attempts: [{n: 1, state: "failed", exit: 6}, {n: 2, state: "open"}]
			runs: [{run_id: "run-aaaaaaaa-0001", stopped: 1, stop_reason: "attempt 1 lost its lock: no sign of life"}]
		}, why: "the old run is `stopped`, which the relay answers 402 and the controller's status poll reads as a stop (exit 5); its heartbeat now gets 409"
		},
	]}
	"factory attempts: a heartbeat that finds the lock gone tells the controller once": {suite: "factory", steps: [
		{call: "factoryrun.stateClientRun", args: [{ops: [
			{op: "open", issue: "PRONTO-1", runId: "run-aaaaaaaa-0001"},
			{op: "beat"},
			{op: "external", method: "POST", path: "/v1/attempts/PRONTO-1/1/transition", body: {to: "failed", reason: "ended from outside"}},
			{op: "beat"},
		]}], holds: {ops: [{op: "open", ok: true}, {op: "state"}, {op: "beat", lost: 0}, {op: "state"}, {op: "external", status: 200}, {op: "state"}, {op: "beat", lost: 1}, {op: "state"}]}, why: "the first beat is answered 204, the second finds the attempt failed (409): `onLost` ran once, however many beats follow"
		},
		{get: "lost.length", expect: 1},
	]}
	"factory attempts: a move that does not land never leaves the attempt open": {suite: "factory", steps: [
		{call: "factoryrun.stateClientRun", args: [{failMoves: ["running"], ops: [
			{op: "open", issue: "PRONTO-1", runId: "run-aaaaaaaa-0001"},
			{op: "move", to: "running"},
			{op: "close", exit: 0, reason: "claude finished"},
		]}], holds: {
			ops: [{op: "open", ok: true}, {op: "state"}, {op: "move", ok: false, state: "open"}, {op: "state", state: "open"}, {op: "close", ok: true, state: "failed"}, {op: "state", state: "failed", held: false}]
			attempts: [{key: "PRONTO-1", n: 1, state: "failed", exit: 0, reason: "exit 0: claude finished; could not be recorded as closed: an attempt cannot move from open to closed"}]
		}, why: "the client never got to running, so closed is not a move from open: the attempt ends failed with the real exit 0 and says why"
		},
		{call: "factoryrun.stateClientRun", args: [{failMoves: ["closed"], ops: [
			{op: "open", issue: "PRONTO-1", runId: "run-aaaaaaaa-0001"},
			{op: "move", to: "running"},
			{op: "close", exit: 0},
		]}], holds: {
			ops: [{op: "open"}, {op: "state"}, {op: "move", ok: true}, {op: "state"}, {op: "close", ok: true, state: "failed"}, {op: "state", held: false}]
			attempts: [{state: "failed", exit: 0}]
		}, why: "the move the exit means is lost on the wire: the attempt is ended failed, with exit 0 recorded, rather than left running"
		},
		{call: "factoryrun.stateClientRun", args: [{ops: [
			{op: "open", issue: "PRONTO-1", runId: "run-aaaaaaaa-0001"},
			{op: "move", to: "running"},
			{op: "put", rel: "///", bytes: 3},
			{op: "close", exit: 0},
		]}], holds: {attempts: [{state: "closed", exit: 0, reason: "closed; 1 transcript file(s) not stored"}]}, why: "files that were not stored are counted in the closing record"
		},
	]}
}
