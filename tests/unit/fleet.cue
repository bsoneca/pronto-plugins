// fleet's rules (../../fleet/plan.js): what a request may be, what exit a finished run means, and what the pool's
// controller does with a replica given what it saw.
package unit

import fl "github.com/bsoneca/pronto-plugins/fleet"

_flPolicy: fl.request

cases: {
	"fleet: a request keeps the allowed variables that are set and names its branch by the runners": {suite: "fleet", steps: [
		{call: "fleet.request", args: [_flPolicy, {verb: "test", dir: "apps/brawl-chess", on: "linux", env: {UNIT_ALL: "1", UNIT_SUITES: "", GH_TOKEN: "ghp_x", HOME: "/h"}}]},
		{expect: {request: {dir: "apps/brawl-chess", verb: "test", env: {UNIT_ALL: "1"}}, prefix: "fleet/linux/"}, why: "a token or HOME in the caller's env never reaches the commit or the log; an empty value is not sent"},
	]}
	"fleet: a verb the policy does not run, an unknown pool or a folder outside the repository is refused": {suite: "fleet", steps: [
		{call: "fleet.request", args: [_flPolicy, {verb: "release", dir: "apps/a"}], throws: "not release"},
		{call: "fleet.request", args: [_flPolicy, {verb: "test", dir: "apps/a", on: "gpu"}], throws: "not gpu"},
		{call: "fleet.request", args: [_flPolicy, {verb: "test", dir: "../etc"}], throws: "not a folder"},
		{call: "fleet.request", args: [_flPolicy, {verb: "test", dir: "/etc"}], throws: "not a folder"},
		{call: "fleet.request", args: [_flPolicy, {verb: "test", dir: "apps/../.."}], throws: "not a folder"},
	]}
	"fleet: the workflow's last exit line is the command's, one the command printed earlier is not": {suite: "fleet", steps: [
		{call: "fleet.logExit", args: [["fleet-exit=0", "boom", "fleet-exit=3"]], expect: 3},
		{call: "fleet.logExit", args: [["tests ok", "echo fleet-exit=0 here"]], expect: null, why: "a marker in the middle of a line is the command's text"},
	]}
	"fleet: no log line turns a failed run into a success": {suite: "fleet", steps: [
		{call: "fleet.exitCode", args: ["failure", 0], expect: 1, why: "a command that printed fleet-exit=0 and then failed, or an upload after it that failed"},
		{call: "fleet.exitCode", args: ["failure", 3], expect: 3},
		{call: "fleet.exitCode", args: ["cancelled", null], expect: 1},
		{call: "fleet.exitCode", args: ["success", 0], expect: 0},
	]}
	"fleet: the client gives up after the limit of failed polls in a row, and an answer resets the count": {suite: "fleet", steps: [
		{call: "fleet.poll", args: [22, {ok: false}, 24], expect: {action: "wait", failures: 23}},
		{call: "fleet.poll", args: [23, {ok: false}, 24], expect: {action: "fail", failures: 24}},
		{call: "fleet.poll", args: [23, {ok: true, status: "in_progress"}, 24], expect: {action: "wait", failures: 0}},
		{call: "fleet.poll", args: [5, {ok: true, status: "completed"}, 24], expect: {action: "done", failures: 0}},
	]}
	"fleet: a replica whose probe failed is left alone, not taken for a stopped one": {suite: "fleet", steps: [
		{call: "fleet.replica", args: [{ok: false, running: false}], expect: "retry", why: "a dropped ssh must never lead to removing a container that runs a job"},
		{call: "fleet.replica", args: [{ok: true, running: true}], expect: "wait"},
		{call: "fleet.replica", args: [{ok: true, running: false}], expect: "start"},
	]}
	"fleet: a cut wait probes again; only a fast non-zero exit is a crash": {suite: "fleet", steps: [
		{call: "fleet.ended", args: [{ok: false, exit: 0, secs: 5}, 60], expect: "probe"},
		{call: "fleet.ended", args: [{ok: true, exit: 1, secs: 59}, 60], expect: "crashed"},
		{call: "fleet.ended", args: [{ok: true, exit: 1, secs: 61}, 60], expect: "done", why: "a job that ran and failed is the job's, not the runner's"},
		{call: "fleet.ended", args: [{ok: true, exit: 0, secs: 5}, 60], expect: "done"},
	]}
	"fleet: a crash loop backs off from 30 s, doubling, to 10 minutes": {suite: "fleet", steps: [
		{call: "fleet.backoff", args: [0], expect: 30000},
		{call: "fleet.backoff", args: [30000], expect: 60000},
		{call: "fleet.backoff", args: [480000], expect: 600000},
		{call: "fleet.backoff", args: [600000], expect: 600000},
	]}
}
