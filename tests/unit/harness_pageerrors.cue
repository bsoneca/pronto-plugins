// What the scenario runner counts as a page error (harness/files/tests/scenarios/pageerrors.ts, PRONTO-4724), in a real
// Chromium on a stand-in page, with SES's lockdown and without it. SES calls preventDefault on `error` and
// `unhandledrejection`, so Playwright's own `pageerror` says nothing under it; each case below ran green on the runner as it
// was only by counting nothing. The same cases hold without SES, where `pageerror` itself counts them.
package unit

_throw:  "setTimeout(() => { throw new Error(\"uncaught\") }, 20)"
_frame:  "const f = document.createElement(\"iframe\"); f.src = \"/frame\"; document.body.append(f)"

// script: what the page runs; reported: what the runner counts, in order; why: only when not plain.
_pageErrors: {
	"an uncaught throw": {script: _throw, reported: ["uncaught"]}
	"an error reported on purpose with reportError": {script: "setTimeout(() => reportError(new TypeError(\"handled\")), 20)", reported: ["handled"], why: "a handled error that is reported looks like a crash, as it does without SES"}
	"an unhandled rejection": {script: "Promise.reject(new Error(\"rejected\"))", reported: ["rejected"]}
	"a rejection handled a moment later": {script: "const p = Promise.reject(new Error(\"late\")); setTimeout(() => p.catch(() => {}), 20)", reported: ["late"], why: "Chromium reports it without SES, and so does the runner"}
	"two separate errors of one message": {script: "setTimeout(() => { throw new Error(\"same\") }, 20); setTimeout(() => { throw new Error(\"same\") }, 40)", reported: ["same", "same"], why: "one event counts once, two events count twice"}
	"a thrown string": {script: "setTimeout(() => { throw \"a string\" }, 20)", reported: ["a string"]}
	"a thrown undefined": {script: "setTimeout(() => { throw undefined }, 20)", reported: ["undefined"]}
	"a rejection with undefined": {script: "Promise.reject(undefined)", reported: ["undefined"]}
	"a thrown null": {script: "setTimeout(() => { throw null }, 20)", reported: ["null"]}
	"a thrown object whose message getter throws": {script: "setTimeout(() => { throw { get message() { throw new Error(\"getter\") } } }, 20)", reported: ["Object"]}
	"a rejection with a string": {script: "Promise.reject(\"plain\")", reported: ["plain"]}
	"an error in an iframe": {script: _frame, reported: ["frame"], why: "SES locks the top page only; pageerror and the listener both see it and it counts once"}
	"an error in a worker": {script: "new Worker(\"/worker.js\")", reported: ["worker"], why: "SES traps errors only where there is a window, so a worker's reaches pageerror itself"}
	"an error after the app deleted the binding": {script: "delete globalThis.__prontoPageError; \(_throw)", reported: ["uncaught"], why: "the listener holds the binding in its own closure"}
	"an error of a frame on another port of the app's host that hides it": {script: "const f = document.createElement(\"iframe\"); f.src = `http://127.0.0.1:__OTHER__/handled`; document.body.append(f)", reported: ["handled by its frame"], why: "a preview or a game on another port is the app's own page; its SES-style handler hides the error from pageerror"}
	"an error of a srcdoc frame inside a page on another port that hides it": {script: "const f = document.createElement(\"iframe\"); f.src = `http://127.0.0.1:__OTHER__/srcdocframe`; document.body.append(f)", reported: ["srcdoc on another port"], why: "a srcdoc frame has no host of its own: the one of the origin it inherits counts"}
	"an error of a srcdoc frame that hides it": {script: "const f = document.createElement(\"iframe\"); f.srcdoc = `<script>addEventListener(\"error\", (e) => e.preventDefault()); setTimeout(() => { throw new Error(\"handled in srcdoc\") }, 10)</` + `script>`; document.body.append(f)", reported: ["handled in srcdoc"], why: "a srcdoc frame inherits the app's origin"}
	"an error of a frame of another origin that handles it itself": {script: "const f = document.createElement(\"iframe\"); f.src = location.href.replace(\"127.0.0.1\", \"localhost\").replace(/\\/$/, \"/handled\"); document.body.append(f)", reported: [], why: "a handled error does not reach pageerror, and the listener runs on the app's own origin only: another origin's is its own"}
	// The controls: what pageerror never says stays unsaid.
	"a broken image and a broken script": {script: "for (const [t, a] of [[\"img\", \"/missing.png\"], [\"script\", \"/missing.js\"]]) { const e = document.createElement(t); e.src = a; document.body.append(e) }", reported: [], why: "a failed resource load fires `error` at its element, not at the window"}
	"an error event fired at an element, not at the window": {script: "const i = document.createElement(\"img\"); document.body.append(i); i.dispatchEvent(new ErrorEvent(\"error\", {error: new Error(\"elt\"), message: \"elt\"}))", reported: [], why: "only the window's own error event is a page error; the capture phase also sees an element's"}
	"a ResizeObserver loop notice": {script: "const el = document.body.appendChild(document.createElement(\"div\")); let n = 0; new ResizeObserver(() => { el.style.height = (++n % 2 ? 10 : 20) + \"px\" }).observe(el); el.style.height = \"5px\"", reported: [], why: "Chromium raises it as an error event that pageerror never reports, with or without SES"}
}

_pageErrors: [string]: {script: string, reported: [...string], why?: string}

cases: {
	for name, c in _pageErrors for under in ["under SES", "without SES"] {
		"\(name), \(under)": {suite: "harness", steps: [
			{call: "harness.pageErrors", args: [{script: c.script, ses: under == "under SES", want: len(c.reported)}]},
			{get: "reported", expect: c.reported, if c.why != _|_ {why: c.why}},
		]}
	}
	// An error thrown as the page navigates away or closes is counted. These two do not isolate the flush's ordering (a report sent by a script
	// reaches the runner before that script's own answer), only that nothing is lost on the way out.
	"an error thrown as the page navigates away is counted, under SES": {suite: "harness", steps: [
		{call: "harness.pageErrors", args: [{script: "throw new Error(\"uncaught\")", ses: true, nav: true, want: 1}]},
		{get: "reported", expect: ["uncaught"]},
	]}
	"an error thrown as the page is closed is counted, under SES": {suite: "harness", steps: [
		{call: "harness.pageErrors", args: [{script: "throw new Error(\"last\")", ses: true, close: true, want: 1}]},
		{get: "reported", expect: ["last"]},
	]}
	// What Playwright's pageerror alone says, which is all the runner counted: nothing, under SES.
	"Playwright's pageerror alone says nothing of a throw under SES": {suite: "harness", steps: [
		{call: "harness.pageErrors", args: [{script: _throw, ses: true}]},
		{get: "native", expect: [], why: "the blindness PRONTO-4724 is about; the listener is what counts the error"},
	]}
	// A page that does not answer may have thrown what the runner cannot know: it is said, and the runner fails the scenario.
	"a page that does not answer is silent": {suite: "harness", steps: [
		{call: "harness.pageErrors", args: [{script: _throw, ses: true, hang: true}]},
		{get: "flush", expect: "silent"},
	]}
	"a page that answers is not": {suite: "harness", steps: [
		{call: "harness.pageErrors", args: [{script: _throw, ses: true}]},
		{get: "flush", expect: "answered"},
	]}

	// A deliberate throw that names its run: {run} is this run's id, exactly.
	"a declared error with {run} matches the throw of this run": {suite: "harness", steps: [
		{call: "harness.declaredMatches", args: [["scenario-throw-{run}"], "r1", "scenario-throw-r1"], expect: true},
	]}
	"the same text with another run's id is not the declared error": {suite: "harness", steps: [
		{call: "harness.declaredMatches", args: [["scenario-throw-{run}"], "r1", "scenario-throw-r2"], expect: false, why: "it stays an undeclared page error, red"},
		{call: "harness.declaredMatches", args: [["scenario-.*"], "r1", "scenario-throw-r1"], expect: false, why: "no pattern: a regular expression is text"},
	]}
	"a declared error that never comes is left over": {suite: "harness", steps: [
		{call: "harness.declaredNever", args: [["scenario-throw-{run}"], "r1", []], expect: ["scenario-throw-r1"], why: "the runner fails the scenario for each left over"},
		{call: "harness.declaredNever", args: [["scenario-throw-{run}"], "r1", ["scenario-throw-r1"]], expect: []},
	]}

	// What a run does with the errors it counted: by default each fails its scenario; an app that maps issue keys to the exact messages behind them only reports those.
	_thrown: {id: "s1", kind: "thrown", message: "boom", line: "s1/ana: boom"}
	_other: {id: "s3", kind: "thrown", message: "bang", line: "s3/bo: bang"}
	_missing: {id: "s2", kind: "missing", line: "s2/tess: the page error it declares did not occur: x"}
	"an app by default: a page error fails its scenario, under the heading rehearse-plan reads": {suite: "harness", steps: [
		{call: "harness.pageErrorsSettled", args: [[_thrown]]},
		{keep: "r"},
		{get: "failedIds", expect: ["s1"]},
		{use: "r"}, {get: "blocking", expect: ["s1/ana: boom"]},
		{use: "r"}, {get: "printed", expect: "page errors:\ns1/ana: boom"},
	]}
	"a listed message is printed with its key and fails nothing": {suite: "harness", steps: [
		{call: "harness.pageErrorsSettled", args: [[_thrown], {"PRONTO-4801": "boom"}]},
		{keep: "r"},
		{get: "failedIds", expect: []},
		{use: "r"}, {get: "blocking", expect: []},
		{use: "r"}, {get: "printed", expect: "page errors (report only, not failing):\ns1/ana: boom [PRONTO-4801]"},
	]}
	"an unlisted message fails beside a listed one, under its own heading, after the printed one": {suite: "harness", steps: [
		{call: "harness.pageErrorsSettled", args: [[_other, _thrown], {"PRONTO-4801": "boom"}]},
		{keep: "r"},
		{get: "failedIds", expect: ["s3"], why: "s1 is only printed"},
		{use: "r"}, {get: "blocking", expect: ["s3/bo: bang"]},
		{use: "r"}, {get: "printed", expect: "page errors (report only, not failing):\ns1/ana: boom [PRONTO-4801]\npage errors:\ns3/bo: bang", why: "the failing block is last: rehearse-plan reads every line after `page errors:` as a failure"},
	]}
	"a message is matched whole: a longer, shorter or other-case message is not listed": {suite: "harness", steps: [
		{call: "harness.pageErrorsSettled", args: [[{id: "a", kind: "thrown", message: "boom!", line: "a/x: boom!"}, {id: "b", kind: "thrown", message: "boo", line: "b/x: boo"}, {id: "c", kind: "thrown", message: "BOOM", line: "c/x: BOOM"}, {id: "d", kind: "thrown", message: "bo.m", line: "d/x: bo.m"}], {"PRONTO-4801": "bo.m", "PRONTO-4802": "boom"}]},
		{keep: "r"},
		{get: "failedIds", expect: ["a", "b", "c"], why: "only d, the whole text of a listed message, is printed: the dot is no pattern"},
	]}
	"a report-only app still fails a declared error that never came, under the failing heading": {suite: "harness", steps: [
		{call: "harness.pageErrorsSettled", args: [[_missing, _thrown], {"PRONTO-4801": "boom"}]},
		{keep: "r"},
		{get: "failedIds", expect: ["s2"], why: "the thrown one, s1, is only reported"},
		{use: "r"}, {get: "printed", expect: "page errors (report only, not failing):\ns1/ana: boom [PRONTO-4801]\npage errors:\ns2/tess: the page error it declares did not occur: x"},
	]}
	"a missing declared error is never listed away, even when its text is a listed message": {suite: "harness", steps: [
		{call: "harness.pageErrorsSettled", args: [[{id: "s4", kind: "missing", line: "s4/tess: the page error it declares did not occur: boom"}], {"PRONTO-4801": "boom"}]},
		{keep: "r"},
		{get: "failedIds", expect: ["s4"], why: "a missing entry carries no message, so listing the same text never lets it pass"},
	]}
	"a message with more after a newline, or a space in front, is not the listed one": {suite: "harness", steps: [
		{call: "harness.pageErrorsSettled", args: [[{id: "a", kind: "thrown", message: "boom\nmore", line: "a/x: boom\nmore"}, {id: "b", kind: "thrown", message: " boom", line: "b/x:  boom"}], {"PRONTO-4801": "boom"}]},
		{keep: "r"},
		{get: "failedIds", expect: ["a", "b"], why: "the whole message is compared: not a line of it, not a trim"},
	]}
	"a missing entry never passes, even carrying a listed message": {suite: "harness", steps: [
		{call: "harness.pageErrorsSettled", args: [[{id: "m", kind: "missing", message: "boom", line: "m/x: the page error it declares did not occur: boom"}], {"PRONTO-4801": "boom"}]},
		{keep: "r"},
		{get: "failedIds", expect: ["m"]},
	]}
	"an error with the second key's message passes with that key": {suite: "harness", steps: [
		{call: "harness.pageErrorsSettled", args: [[{id: "s5", kind: "thrown", message: "bang", line: "s5/bo: bang"}], {"PRONTO-4801": "boom", "PRONTO-4802": "bang"}]},
		{keep: "r"},
		{get: "failedIds", expect: []},
		{use: "r"}, {get: "printed", expect: "page errors (report only, not failing):\ns5/bo: bang [PRONTO-4802]"},
	]}
	"reportOnly maps issue keys to messages: a map passes, an empty map, a word for a key, an empty message or a list is refused": {suite: "harness", steps: [
		{call: "harness.reportOnlyRefused", args: [{"PRONTO-4801": "boom", "PRONTO-4802": "bang"}], expect: null},
		{call: "harness.reportOnlyRefused", args: [{}], matches: "pageErrors", why: "an empty map hides nothing and names nothing"},
		{call: "harness.reportOnlyRefused", args: [{soon: "boom"}], matches: "pageErrors"},
		{call: "harness.reportOnlyRefused", args: [{"PRONTO-4801": ""}], matches: "pageErrors"},
		{call: "harness.reportOnlyRefused", args: [["PRONTO-4801"]], matches: "pageErrors", why: "the old list of keys no longer says which errors"},
		{call: "harness.reportOnlyRefused", args: [{"PRONTO-4801": "boom", "PRONTO-4802": "boom"}], matches: "pageErrors", why: "one message, one key"},
	]}

	// A failed scenario is run again alone for a flake unless a page error blocks the run.
	"a report-only app with a listed error still reruns its failed scenarios for a flake": {suite: "harness", steps: [
		{call: "harness.flakeRerun", args: [[_thrown], {"PRONTO-4801": "boom"}], expect: true, why: "the error is only printed"},
	]}
	"a blocking page error prevents the flake rerun, by default and in a report-only app": {suite: "harness", steps: [
		{call: "harness.flakeRerun", args: [[_thrown]], expect: false},
		{call: "harness.flakeRerun", args: [[_other], {"PRONTO-4801": "boom"}], expect: false},
		{call: "harness.flakeRerun", args: [[_missing], {"PRONTO-4801": "boom"}], expect: false},
		{call: "harness.flakeRerun", args: [[]], expect: true},
	]}

	// The runner's own use of it, on a scratch app (tests/unit/harness.js declaredRunOutput): three scenarios declare "boom".
	"a scenario that fails before its declared throw is not also reported for the throw it never reached": {suite: "harness", steps: [
		{call: "harness.declaredRunOutput"},
		{keep: "r"},
		{get: "missing", expect: ["neverThrows/ana: the page error it declares did not occur: boom"], why: "only the scenario that passed without it: failsFirst failed at step 2 (its failure is the step's), skips and skippedThrow skipped the step, throws and throwStep threw it"},
		{use: "r"}, {get: "summary", matches: "^scenarios: 4 passed \\(0 cached\\), 2 failed", why: "failsFirst by its step and neverThrows by its missing error; the other four pass"},
	]}
	"a failed scenario is still run again alone for a flake when only a failure of its own step stands": {suite: "harness", steps: [
		{call: "harness.declaredRunOutput", args: [["failsFirst", "throws"]]},
		{get: "rerunAlone", expect: true, why: "a missing entry of the failed scenario itself must not stop the rerun of failsFirst"},
	]}

	// The runner with reportOnly set: the page throws "boom" (listed) in one scenario and "bang" (not listed) in another.
	"the runner prints a listed page error with its key and fails an unlisted one under page errors:": {suite: "harness", steps: [
		{call: "harness.declaredRunOutput", args: [["listedThrow", "unlistedThrow"], {}, "pageErrors: reportOnly: {\"PRONTO-4801\": \"boom\"}\n"]},
		{keep: "r"},
		{get: "reported", expect: ["listedThrow/ana: boom [PRONTO-4801]"]},
		{use: "r"}, {get: "errors", expect: ["unlistedThrow/ana: bang"]},
		{use: "r"}, {get: "summary", matches: "^scenarios: 1 passed \\(0 cached\\), 1 failed", why: "the listed one passes, the unlisted one fails"},
		{use: "r"}, {get: "exit", expect: 1},
	]}

	// A scenario run again (a throttled wedge) is judged on its last attempt: what the first provoked never satisfies the second.
	"a declared error thrown in the first attempt does not satisfy the second": {suite: "harness", steps: [
		{call: "harness.secondAttemptMissing", args: [["boom"], ["boom"], []]},
		{keep: "r"},
		{get: "first", expect: []},
		{use: "r"}, {get: "second", expect: ["s1/ana: the page error it declares did not occur: boom"], why: "the second attempt never threw it"},
	]}

	// Which attempts are held to their declared errors.
	"a declared error is required only of an attempt whose every step passed, and of a throw whose step ran": {suite: "harness", steps: [
		{call: "harness.missingWhen", args: [["boom"], {}], expect: ["s1/ana: the page error it declares did not occur: boom"]},
		{call: "harness.missingWhen", args: [["boom"], {passed: false}], expect: [], why: "it failed before it could throw it: the failure is the step's"},
		{call: "harness.missingWhen", args: [["boom"], {}, false], expect: [], why: "the step that throws it did not run (a flag off, another place)"},
		{call: "harness.missingWhen", args: [["boom"], {unknown: true}], expect: [], why: "a silent or crashed page: what it threw is unknown, and it fails on its own"},
	]}
	"a browser that is gone is silent, not answered": {suite: "harness", steps: [
		{call: "harness.pageErrors", args: [{script: "1", dead: true}]},
		{get: "flush", expect: "silent"},
	]}

	// The flush before a page closes waits as long as the runner waits for any page (a minute), not 5 s: a page busy for 7 s after its last step answers.
	"a page busy for 7 s still answers the flush": {suite: "harness", steps: [
		{call: "harness.pageErrors", args: [{script: "1", busy: 7000}]},
		{get: "flush", expect: "answered"},
	]}

	// A declared message is matched to the step that throws it by that step's `throw` field only, also inside `when`, `together` and `any`.
	"a declared message is required by its own throw step: it ran, or it did not": {suite: "harness", steps: [
		{call: "harness.requiredOf", args: ["boom", [{throw: "boom"}, {see: "#a"}], [[1]]], expect: true, why: "its step ran; another step was skipped"},
		{call: "harness.requiredOf", args: ["boom", [{throw: "boom"}, {see: "boom"}], [[0]]], expect: false, why: "its step was skipped, and an unrelated see holds the text"},
		{call: "harness.requiredOf", args: ["boom", [{throw: "boom"}, {see: "boom"}], [[1]]], expect: true, why: "its step ran; a skipped see only holds the text"},
		{call: "harness.requiredOf", args: ["no \"x\"", [{response: {when: {throw: "no \"x\""}}}, {see: "#a"}], [[1]]], expect: true, why: "a message with quotes, in a response's when, its step ran"},
		{call: "harness.requiredOf", args: ["boom", [{together: [{response: {when: {throw: "boom"}}}, {see: "#a"}]}], [[0, "together", 1]]], expect: true, why: "inside together: its own step ran, its sibling was skipped"},
		{call: "harness.requiredOf", args: ["boom", [{together: [{response: {when: {throw: "boom"}}}, {see: "#a"}]}], [[0, "together", 0]]], expect: false, why: "inside together: its own step was skipped"},
		{call: "harness.requiredOf", args: ["boom", [{open: "/"}, {see: "#a"}], [[1]]], expect: false, why: "no step names it: a skipped step may be the one that throws it"},
		{call: "harness.requiredOf", args: ["boom", [{open: "/"}], []], expect: true},
	]}
	// The last step clicks a button whose async handler rejects: the page reports it in a later task than the click's answer, and the runner still counts it (or finds it, declared).
	"the final flush waits for the errors queued in the page": {suite: "harness", steps: [
		{call: "harness.declaredRunOutput", args: [["rejectUndeclared", "rejectDeclared"]]},
		{keep: "r"},
		{get: "errors", expect: ["rejectUndeclared/ana: boom"], why: "the undeclared one is counted, the declared one is provoked"},
		{use: "r"}, {get: "summary", matches: "^scenarios: 1 passed \\(0 cached\\), 1 failed"},
	]}
	"an actor that never opened a page is held to its declared errors too": {suite: "harness", steps: [
		{call: "harness.declaredRunOutput", args: [["noPage"]]},
		{keep: "r"},
		{get: "summary", matches: "^scenarios: 0 passed \\(0 cached\\), 1 failed", why: "the runner ran and failed the scenario; a runner that died has no such line"},
		{use: "r"}, {get: "missing", expect: ["noPage/ana: the page error it declares did not occur: boom"]},
	]}
	"a detail check on a page whose detail flag could not be read fails at once, naming it": {suite: "harness", steps: [
		{call: "harness.declaredRunOutput", args: [["detailFailed"]]},
		{keep: "r"},
		{get: "summary", matches: "^scenarios: 0 passed \\(0 cached\\), 1 failed"},
		{use: "r"}, {get: "detailFailed", expect: true, why: "the throw step reads data-error-detail=failed and says the detail flag could not be read, not a timeout on a beacon that never comes"},
	]}
	// The end of a scenario whose page is busy, or loops for ever, when its last step ends (SLOW=1 throttles the page).
	"a page busy for 7 s when the last step ends is no failure": {suite: "harness", steps: [
		{call: "harness.declaredRunOutput", args: [["busyEnd"]]},
		{get: "summary", matches: "^scenarios: 1 passed \\(0 cached\\), 0 failed"},
	]}
	"a page that loops for ever when the last step ends fails within the timeout, and says where, under SLOW=1": {suite: "harness", steps: [
		{call: "harness.declaredRunOutput", args: [["loopEnd"], {SLOW: "1"}]},
		{keep: "r"},
		{get: "timedOut", expect: false, why: "the throttle is turned off under a bound, the flush gives up after a minute"},
		{use: "r"}, {get: "looped", expect: true, why: "the silent page is paused for its frames, so a loop in the app's own code is never run again as a wedge"},
		{use: "r"}, {get: "summary", matches: "^scenarios: 0 passed \\(0 cached\\), 1 failed"},
	]}

	// Errors queued in the page are reported before `open` or `reload` leaves it, not only at a revisit and the end.
	"a click that rejects, then open: counted when undeclared, provoked when declared": {suite: "harness", steps: [
		{call: "harness.declaredRunOutput", args: [["openUndeclared", "openDeclared"]]},
		{keep: "r"},
		{get: "errors", expect: ["openUndeclared/ana: boom"]},
		{use: "r"}, {get: "summary", matches: "^scenarios: 1 passed \\(0 cached\\), 1 failed"},
	]}
	"a click that rejects, then reload: counted when undeclared, provoked when declared": {suite: "harness", steps: [
		{call: "harness.declaredRunOutput", args: [["reloadUndeclared", "reloadDeclared"]]},
		{keep: "r"},
		{get: "errors", expect: ["reloadUndeclared/ana: boom"]},
		{use: "r"}, {get: "summary", matches: "^scenarios: 1 passed \\(0 cached\\), 1 failed"},
	]}
	"a page whose setTimeout never fires still answers the flush": {suite: "harness", steps: [
		{call: "harness.pageErrors", args: [{script: "globalThis.setTimeout = () => 0", ses: true}]},
		{get: "flush", expect: "answered", why: "the flush uses a message, not a timer"},
	]}
	"a declared throw is the actor's own: another actor's skipped step does not require it": {suite: "harness", steps: [
		{call: "harness.requiredOf", args: ["boom", [{by: "ana", throw: "boom"}, {by: "bob", throw: "boom", on: "production"}], [[1]], "bob"], expect: false, why: "bob's own step was skipped"},
		{call: "harness.requiredOf", args: ["boom", [{by: "ana", throw: "boom"}, {by: "bob", throw: "boom"}], [[1]], "ana"], expect: true, why: "ana's ran; bob's was skipped"},
		{call: "harness.requiredOf", args: ["boom", [{by: "ana", throw: "boom"}, {by: "bob", response: {when: {throw: "boom"}}}], [[1]], "bob"], expect: false, why: "a throw inside a response takes the step's by"},
	]}

	// An error thrown by a 0 ms timer that another 0 ms timer started: one message turn is too early for it, the flush's second turn after 10 ms is not.
	"an error from two nested 0 ms timers is counted by the flush": {suite: "harness", steps: [
		{call: "harness.nestedTimerMisses", args: [30]},
		{get: "missed", expect: 0, why: "on one message turn alone it was missed in about nine of ten clicks"},
	]}

	// A click whose handler fetches and then navigates, the server answering /nav after 50 ms: the page's own navigation rejects a turn of the flush, and the next `open` or `reload` must not collide with it.
	"a flush during the page's own slow navigation does not make the next goto fail": {suite: "harness", steps: [
		{call: "harness.flushThenNavigate", args: [{delay: 50, then: "goto"}]},
		{get: "failures", expect: 0, why: "on one retry-less turn after the sleep, every goto was interrupted by the page's navigation"},
	]}
	"a flush during the page's own slow navigation does not make the next reload fail": {suite: "harness", steps: [
		{call: "harness.flushThenNavigate", args: [{delay: 50, then: "reload"}]},
		{get: "failures", expect: 0},
	]}
	// What the asking does when the page goes away. Before the flush (closed, crashed) or while the page navigates to a page the server HOLDS until the flush has returned (closedDuring, crashedDuring, the flush started after the request, pending when the page goes away). A gone browser (covered above) is silent.
	"a closed page answers the flush at once": {suite: "harness", steps: [
		{call: "harness.flushOfGone", args: ["closed"]},
		{keep: "r"}, {get: "answer", expect: "answered"},
		{use: "r"}, {get: "quick", expect: true},
	]}
	"a crashed page answers the flush without waiting for its limit": {suite: "harness", steps: [
		{call: "harness.flushOfGone", args: ["crashed"]},
		{keep: "r"}, {get: "answer", expect: "answered"},
		{use: "r"}, {get: "quick", expect: true},
	]}

	// Two navigations in a row (the page navigates again from the page it navigated to): the page rejects turns for as long as it navigates, so the asking goes on until it stops.
	"a flush during two navigations in a row does not make the next goto fail": {suite: "harness", steps: [
		{call: "harness.flushThenNavigate", args: [{delay: 50, delay2: 50, chain: true, times: 10}]},
		{get: "failures", expect: 0, why: "a single retry failed 10 of 10 here"},
	]}
	"a flush during two navigations in a row, the second answered at once, does not make the next goto fail": {suite: "harness", steps: [
		{call: "harness.flushThenNavigate", args: [{delay: 50, delay2: 0, chain: true, times: 10}]},
		{get: "failures", expect: 0, why: "a single retry failed 9 of 10 here"},
	]}
	// Probabilistic: a page slowed 6 times, as SLOW=1 slows it more mildly. A single retry failed this in about 1 of 20 runs here (10 of 30 in the review), so it can pass on the old code by chance.
	"a flush on a slowed page, the navigation answered at once, does not make the next goto fail": {suite: "harness", steps: [
		{call: "harness.flushThenNavigate", args: [{delay: 0, throttle: 6, times: 40}]},
		{get: "failures", expect: 0},
	]}
	"a page that closes while the flush waits on its navigation still answers": {suite: "harness", steps: [
		{call: "harness.flushOfGone", args: ["closedDuring"]},
		{keep: "r"}, {get: "answer", expect: "answered"},
		{use: "r"}, {get: "at.pendingAtTrigger", expect: true, why: "the flush had to wait for the page to go away"},
		{use: "r"}, {get: "quick", expect: true},
	]}
	"a page that crashes while the flush waits on its navigation still answers": {suite: "harness", steps: [
		{call: "harness.flushOfGone", args: ["crashedDuring"]},
		{keep: "r"}, {get: "answer", expect: "answered"},
		{use: "r"}, {get: "at.pendingAtTrigger", expect: true, why: "the flush had to wait for the page to go away"},
		{use: "r"}, {get: "quick", expect: true},
	]}
}
