// release-cron's rehearsal ceiling (PRONTO-990, ../../release-cron/cron.js): running time added up a tick at a time, each tick capped, the cause `hung`.
package unit

import (
	"list"
	"strings"
)

cases: {
	"running time adds a tick at a time and a tick counts for twice its length at most": {suite: "cron", steps: [
		{call: "cron.ranAfter", args: [0, 5000, 5000], expect: 5000},
		{call: "cron.ranAfter", args: [5000, 10000, 5000], expect: 15000, why: "a tick that came twice as late as it should counts in full"},
		{call: "cron.ranAfter", args: [5000, 10001, 5000], expect: 15000, why: "past twice the tick it is a sleep or a clock jump: only 2 ticks count"},
		{call: "cron.ranAfter", args: [5000, 8 * 3600 * 1000, 5000], expect: 15000, why: "a Mac asleep for 8 hours adds 10 s, not 8 hours"},
		{call: "cron.ranAfter", args: [5000, -3600000, 5000], expect: 5000, why: "a clock set back adds nothing"},
	]}
	"the tick follows the ceiling: 5 s, shorter for a ceiling the scratch tests set, 250 ms at least": {suite: "cron", steps: [
		{call: "cron.ceilingTick", args: [90], expect: 5000},
		{call: "cron.ceilingTick", args: [0.5], expect: 3000},
		{call: "cron.ceilingTick", args: [0.05], expect: 300},
		{call: "cron.ceilingTick", args: [0.001], expect: 250},
	]}
	"the last lines of the output are kept, 40 at most and 200 characters each": {suite: "cron", steps: [
		{call: "cron.hungTail", args: [["a", "b", "c"]], expect: ["a", "b", "c"]},
		{call: "cron.hungTail", args: [[for i in list.Range(0, 50, 1) {"line \(i)"}]], expect: [for i in list.Range(10, 50, 1) {"line \(i)"}]},
		{call: "cron.hungTail", args: [[strings.Repeat("y", 300)]], expect: [strings.Repeat("y", 200)]},
	]}
	"a rehearsal ended past its ceiling is the cause hung, no verdict of the tree, and is never bisected": {suite: "cron", steps: [
		{call: "cron.failureOf", args: ["hung", {ranMin: 61.5, ceilingMin: 60}], expect: {why: "the rehearsal outran its ceiling (it ran 61.5 min after its slot, the ceiling is 60 min) and was ended: nothing released", cause: "hung"}},
		{call: "cron.failureOf", args: ["hung", {ranMin: 61.5, ceilingMin: 60, downFailed: "; removing the preview failed"}], expect: {why: "the rehearsal outran its ceiling (it ran 61.5 min after its slot, the ceiling is 60 min) and was ended: nothing released; removing the preview failed", cause: "hung"}},
		{call: "cron.noVerdictRun", args: ["x", "hung"], expect: true, why: "by its cause"},
		{call: "cron.noVerdictRun", args: ["the rehearsal outran its ceiling (it ran 61.5 min after its slot, the ceiling is 60 min) and was ended: nothing released", null], expect: true, why: "an older record, read by its why"},
		{call: "cron.noVerdictRun", args: ["the rehearsal failed (exit 1): nothing released", "rehearsalFailed"], expect: false, why: "a failure the rehearsal gave is still bisected"},
	]}
	"a process read before a stop is still there only with the same pid and the same start time: a pid taken again is not it": {suite: "cron", steps: [
		{call: "cron.stillThere", args: [[{pid: 10, start: "Mon Jan  1 00:00:01 2001"}, {pid: 11, start: "Mon Jan  1 00:00:02 2001"}], [{pid: 10, start: "Mon Jan  1 00:00:01 2001"}, {pid: 12, start: "Mon Jan  1 00:00:03 2001"}]], expect: [{pid: 10, start: "Mon Jan  1 00:00:01 2001"}], why: "10 is the same process; 11 has ended"},
		{call: "cron.stillThere", args: [[{pid: 10, start: "Mon Jan  1 00:00:01 2001"}], [{pid: 10, start: "Mon Jan  1 00:07:45 2001"}]], expect: [], why: "pid 10 is another process now: never signalled"},
		{call: "cron.stillThere", args: [[{pid: 10, start: "Mon Jan  1 00:00:01 2001", pgid: 7}], [{pid: 10, start: "Mon Jan  1 00:00:01 2001", pgid: 7, ppid: 1}]], expect: [{pid: 10, start: "Mon Jan  1 00:00:01 2001", pgid: 7}], why: "the other fields the reading carries are kept"},
		{call: "cron.stillThere", args: [null, [{pid: 10, start: "x"}]], expect: [], why: "nothing was read"},
		{call: "cron.stillThere", args: [[{pid: 10, start: "x"}], []], expect: []},
	]}
	"a failed reading says nothing is gone: every process read before is still taken as there": {suite: "cron", steps: [
		{call: "cron.stillThere", args: [[{pid: 10, start: "Mon Jan  1 00:00:01 2001"}], null], expect: [{pid: 10, start: "Mon Jan  1 00:00:01 2001"}], why: "ps failed: the processes are not gone, they are unknown, and the run waits for them until the grace is over"},
		{call: "cron.stillThere", args: [null, null], expect: [], why: "nothing was read and nothing can be read: still nothing to wait for"},
	]}
	"a child's root is the child's to signal only while it runs, and while it has the start time it was spawned with": {suite: "cron", steps: [
		{call: "cron.rootOurs", args: [{ended: false, was: "Mon Jan  1 00:00:01 2001", pid: 10}, [{pid: 10, start: "Mon Jan  1 00:00:01 2001"}]], expect: true, why: "running, same start time"},
		{call: "cron.rootOurs", args: [{ended: false, pid: 10}, [{pid: 10, start: "Mon Jan  1 00:00:01 2001"}]], expect: true, why: "running, the start time could not be read at spawn: a child not yet waited for still holds its pid"},
		{call: "cron.rootOurs", args: [{ended: false, was: "Mon Jan  1 00:00:01 2001", pid: 10}, null], expect: true, why: "running, ps failed: the pid cannot be another's while the child has not been waited for"},
		{call: "cron.rootOurs", args: [{ended: false, was: "Mon Jan  1 00:00:01 2001", pid: 10}, [{pid: 10, start: "Mon Jan  1 00:07:45 2001"}]], expect: false, why: "another start time: another process"},
		{call: "cron.rootOurs", args: [{ended: true, was: "Mon Jan  1 00:00:01 2001", pid: 10}, [{pid: 10, start: "Mon Jan  1 00:00:01 2001"}]], expect: false, why: "ended: the pid is free for any process, whatever it shows"},
		{call: "cron.rootOurs", args: [{ended: true, pid: 10}, [{pid: 10, start: "Mon Jan  1 00:07:45 2001"}]], expect: false, why: "ended, no start time kept: never signalled"},
		{call: "cron.rootOurs", args: [{ended: true, pid: 10}, null], expect: false, why: "ended, ps failed: never signalled"},
	]}
}
