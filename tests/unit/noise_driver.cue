// prod-watch's driver run whole (tests/unit/driverruns.js): stand-in gcloud, ssh and cue on a PATH that holds nothing else, a fake
// log, a state folder of its own. The lifecycle lookback (PRONTO-1012) on each source, and what it must never do: end a run, count a
// line before the range, or leave a line whose marker was not read looking explained. Times are microseconds from T0, a whole second
// some minutes back, where the cursor is (`frac` after it); `limit` is the entries a read takes at most.
package unit

_stop: {us: -10_000_000, text: "SIGTERM received"}
_err: {text: "stream closed error", severity: "ERROR"}
_nerr: {text: "stream closed error", level: "error"}
_unparseable: "unparseable timestamp"
_incomplete: "lifecycle lookback incomplete: lines near the start may alert"

cases: {
	"a marker before the cursor explains the lines after it on Cloud Logging, and a line before the range is not counted": {suite: "noise", steps: [
		{call: "driverruns.run", args: [{frac: 0, cloud: [
			_stop,
			{us: -9_000_000, text: "real error before the range", severity: "ERROR"},
			_err & {us: 5_000_000},
			_err & {us: 6_000_000, id: "i2"},
			_err & {us: 40_000_000},
		]}], expect: [{code: 0, error: "", incomplete: false, note: "", report: [["stream closed error", 2, "new"], ["stream closed error", 1, "noise"]], advanced: true}],
			why: "the instance's line 5 s after its marker is noise; another instance's, and its own 50 s after the marker, are bugs; the error before the range was counted by an earlier run"},
	]}
	"Container terminated on signal, an app's own marker and a JSON marker open a window": {suite: "noise", steps: [
		{call: "driverruns.run", args: [{frac: 0, cloud: [{us: -10_000_000, text: "Container terminated on signal 15."}, _err & {us: 5_000_000}]}], expect: [{code: 0, error: "", incomplete: false, note: "", report: [["stream closed error", 1, "noise"]], advanced: true}], why: "the default marker the hard-coded clause missed"},
		{call: "driverruns.run", args: [{frac: 0, lifecycle: {start: {marker: "^Starting new instance", within: 60}, shutdown: {marker: "drain started|SIGTERM", within: 30}}, cloud: [{us: -10_000_000, json: {message: "drain started now"}}, _err & {us: 5_000_000}]}], expect: [{code: 0, error: "", incomplete: false, note: "", report: [["stream closed error", 1, "noise"]], advanced: true}], why: "the app's own marker, said in a JSON payload"},
	]}
	"a marker at the cursor to the microsecond, or one microsecond before it, is read": {suite: "noise", steps: [
		{call: "driverruns.run", args: [{frac: 123456, cloud: [
			{us: 123456, text: "SIGTERM received"},
			{us: 123455, text: "SIGTERM received", id: "i2"},
			_err & {us: 5_123_456},
			_err & {us: 5_123_456, id: "i2"},
		]}], expect: [{code: 0, error: "", incomplete: false, note: "", report: [["stream closed error", 2, "noise"]], advanced: true}], why: "the lookback ends at the cursor as written, microseconds and all: cut to the millisecond it ended before the marker, and the range reads strictly after it"},
	]}
	"a marker before the cursor explains the lines after it on the node, and the same line of another pod alerts": {suite: "noise", steps: [
		{call: "driverruns.run", args: [{frac: 0, node: [
			{us: -9_000_000, text: "SIGTERM received"},
			{us: -8_000_000, text: "real error before the range", level: "error"},
			_nerr & {us: 5_000_000},
			_nerr & {us: 6_000_000, pod: "app-web-abcdef12-zzzzz"},
		]}], expect: [{code: 0, error: "", incomplete: false, note: "", report: [["stream closed error", 1, "new"], ["stream closed error", 1, "noise"]], advanced: true}]},
	]}
	"a lookback cut at its limit uses the markers it read, says so, and the run reports and moves its cursor": {suite: "noise", steps: [
		{call: "driverruns.run", args: [{frac: 0, limit: 3, cloud: [
			_stop,
			{us: -50_000_000, text: "SIGTERM received", id: "i3"},
			{us: -49_000_000, text: "SIGTERM received", id: "i4"},
			{us: -48_000_000, text: "SIGTERM received", id: "i5"},
			_err & {us: 5_000_000},
		]}], expect: [{code: 0, error: "", incomplete: true, note: _incomplete, report: [["stream closed error", 1, "noise"]], advanced: true}], why: "newest first: the marker nearest the range is among the three read"},
		{call: "driverruns.run", args: [{frac: 0, text: true, failLookback: true, cloud: [_err & {us: 5_000_000}]}], expect: [{code: 0, error: "", incomplete: null, note: "", report: [], advanced: true, head: ["services svc (p), released: by hand", _incomplete]}], why: "the header says it"},
	]}
	"a lookback that fails does not end the run: the line alerts, the run says why and moves its cursor, on each source": {suite: "noise", steps: [
		{call: "driverruns.run", args: [{frac: 0, failLookback: true, cloud: [_stop, _err & {us: 5_000_000}]}], expect: [{code: 0, error: "", incomplete: true, note: _incomplete, report: [["stream closed error", 1, "new"]], advanced: true}], why: "an error in the range is reported though its marker was not read"},
		{call: "driverruns.run", args: [{frac: 0, failLookback: true, node: [{us: -9_000_000, text: "SIGTERM received"}, _nerr & {us: 5_000_000}]}], expect: [{code: 0, error: "", incomplete: true, note: _incomplete, report: [["stream closed error", 1, "new"]], advanced: true}]},
	]}
	"an error flood that cuts every read is read to its end, each error counted once, no run failing": {suite: "noise", steps: [
		{call: "driverruns.run", args: [{frac: 0, limit: 3, runs: 6, node: [
			for i in [1, 2, 3, 4, 5, 6, 7, 8] {{us: i * 1_000_000, text: "database is down", level: "error"}},
			for i in [1, 2, 3, 4] {{us: -i * 1_000_000, text: "SIGTERM received", pod: "app-web-abcdef12-p\(i)"}},
		]}], expect: [
			{code: 0, error: "", incomplete: true, note: _incomplete, report: [["database is down", 2, "new"]], advanced: true},
			{code: 0, error: "", incomplete: true, note: _incomplete, report: [["database is down", 2, "open"]], advanced: true},
			{code: 0, error: "", incomplete: true, note: _incomplete, report: [["database is down", 2, "open"]], advanced: true},
			{code: 0, error: "", incomplete: true, note: _incomplete, report: [["database is down", 2, "open"]], advanced: true},
			{code: 0, error: "", incomplete: false, note: "", report: [], advanced: true},
			{code: 0, error: "", incomplete: false, note: "", report: [], advanced: true},
		], why: "eight errors in four runs: a lookback that threw at its limit would have stopped the watcher at the second"},
	]}
	"a marker at ERROR before the cursor is context: it is no line of the report, on either source": {suite: "noise", steps: [
		{call: "driverruns.run", args: [{frac: 0, cloud: [{us: -10_000_000, text: "worker failed on SIGTERM", severity: "ERROR"}]}], expect: [{code: 0, error: "", incomplete: false, note: "", report: [], advanced: true}], why: "an earlier run counted it: counted again, it would be a bug of this one"},
		{call: "driverruns.run", args: [{frac: 0, node: [{us: -9_000_000, text: "worker failed on SIGTERM", level: "error"}]}], expect: [{code: 0, error: "", incomplete: false, note: "", report: [], advanced: true}]},
	]}
	"a cursor that is no time stops the run before any gcloud or ssh call": {suite: "noise", steps: [
		{call: "driverruns.run", args: [{cursorAt: "2026-11-02T13:51:00Z; touch /tmp/x", calls: true, cloud: [_err & {us: 5_000_000}]}], expect: [{code: 1, error: _unparseable, calls: 0, incomplete: null, note: "", report: [], advanced: false}]},
		{call: "driverruns.run", args: [{cursorAt: "2026-11-02T13:51:00Z [x]", calls: true, node: [_nerr & {us: 5_000_000}]}], expect: [{code: 1, error: _unparseable, calls: 0, incomplete: null, note: "", report: [], advanced: false}]},
	]}
	"a Cloud lookback that succeeds with no JSON is incomplete, as a failed one is, and the run goes on": {suite: "noise", steps: [
		{call: "driverruns.run", args: [{frac: 0, badLookback: true, cloud: [_stop, _err & {us: 5_000_000}]}], expect: [{code: 0, error: "", incomplete: true, note: _incomplete, report: [["stream closed error", 1, "new"]], advanced: true}]},
	]}
	"an INFO entry that matches the marker clause only through a field messageOf does not read is not reported": {suite: "noise", steps: [
		{call: "driverruns.run", args: [{frac: 0, cloud: [{us: 5_000_000, json: {message: "hello", error: "SIGTERM"}}]}], expect: [{code: 0, error: "", incomplete: false, note: "", report: [], advanced: true}], why: "the query returns it for jsonPayload.error; its message says nothing"},
	]}
}
