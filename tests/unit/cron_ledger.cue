// The bisect's verdict ledger (bisect/verdicts.v2.jsonl, PRONTO-991) and release-cron's other JSON-lines files (runs.jsonl, bisects.jsonl, inconclusive.jsonl, flaked.jsonl): a line
// that cannot be read is reported and skipped, the readable records are kept, and a damaged line never counts as a verdict or a record; an append after a torn tail starts a line of its own (../../release-cron/cron.js).
package unit

import "strings"

_ledA: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
_ledB: "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
_ledLa: #"{"commit":"\#(_ledA)","kind":"rehearsal","names":[],"verdict":"good","at":"2026-12-06T17:34:07.784Z"}"#
_ledLb: #"{"commit":"\#(_ledB)","kind":"rehearsal","names":["x"],"verdict":"bad","at":"2026-12-06T17:34:10.649Z"}"#
_ledVa: {commit: _ledA, kind: "rehearsal", names: [], verdict: "good", at: "2026-12-06T17:34:07.784Z"}
_ledVb: {commit: _ledB, kind: "rehearsal", names: ["x"], verdict: "bad", at: "2026-12-06T17:34:10.649Z"}

cases: {
	"a ledger of whole lines is read as it is": {suite: "cron", steps: [
		{call: "cron.ledgerParse", args: ["\(_ledLa)\n\(_ledLb)\n"], expect: {verdicts: [_ledVa, _ledVb], damaged: []}},
		{call: "cron.ledgerParse", args: [""], expect: {verdicts: [], damaged: []}, why: "no verdicts yet"},
		{call: "cron.ledgerParse", args: ["\n\(_ledLa)\n\n"], expect: {verdicts: [_ledVa], damaged: []}, why: "blank lines are no damage"},
	]}
	"a torn last line is reported with its line number and the verdicts before it are kept": {suite: "cron", steps: [
		{call: "cron.ledgerParse", args: ["\(_ledLa)\n{\"commit\":\"\(_ledB)\",\"kind\":\"rehea"], expect: {verdicts: [_ledVa], damaged: [{line: 2, why: "not JSON", text: "{\"commit\":\"\(_ledB)\",\"kind\":\"rehea"}]}},
	]}
	"a torn line in the middle does not hide the verdicts after it": {suite: "cron", steps: [
		{call: "cron.ledgerParse", args: ["{\"commit\":\"x\",\"ki\n\(_ledLa)\n\(_ledLb)\n"], expect: {verdicts: [_ledVa, _ledVb], damaged: [{line: 1, why: "not JSON", text: "{\"commit\":\"x\",\"ki"}]}},
	]}
	"two records fused on one line, as an append after a torn tail wrote them, count for neither": {suite: "cron", steps: [
		{call: "cron.ledgerParse", args: ["\(_ledLa)\n{\"commit\":\"\(_ledB)\",\"ki\(_ledLb)\n"], expect: {verdicts: [_ledVa], damaged: [{line: 2, why: "not JSON", text: strings.SliceRunes("{\"commit\":\"\(_ledB)\",\"ki\(_ledLb)", 0, 120)}]}, why: "the whole line is skipped, nothing salvaged from it"},
	]}
	"a line that is JSON but no verdict never counts as good or bad": {suite: "cron", steps: [
		{call: "cron.ledgerParse", args: ["{\"commit\":\"\(_ledA)\",\"kind\":\"rehearsal\",\"verdict\":\"maybe\"}\n"], expect: {verdicts: [], damaged: [{line: 1, why: "not a verdict record", text: "{\"commit\":\"\(_ledA)\",\"kind\":\"rehearsal\",\"verdict\":\"maybe\"}"}]}, why: "only good and bad are verdicts"},
		{call: "cron.ledgerParse", args: ["{\"kind\":\"rehearsal\",\"verdict\":\"good\"}\n"], expect: {verdicts: [], damaged: [{line: 1, why: "not a verdict record", text: "{\"kind\":\"rehearsal\",\"verdict\":\"good\"}"}]}, why: "no commit"},
		{call: "cron.ledgerParse", args: ["[1]\n42\nnull\n"], expect: {verdicts: [], damaged: [{line: 1, why: "not a verdict record", text: "[1]"}, {line: 2, why: "not a verdict record", text: "42"}, {line: 3, why: "not a verdict record", text: "null"}]}},
		{call: "cron.ledgerParse", args: ["{\"commit\":\"\(_ledA)\",\"kind\":\"rehearsal\",\"names\":\"x\",\"verdict\":\"good\"}\n"], expect: {verdicts: [], damaged: [{line: 1, why: "not a verdict record", text: "{\"commit\":\"\(_ledA)\",\"kind\":\"rehearsal\",\"names\":\"x\",\"verdict\":\"good\"}"}]}, why: "names is a list"},
	]}
	"a damaged line shows in its report cut to 120 characters": {suite: "cron", steps: [
		{call: "cron.ledgerParse", args: ["{" + strings.Repeat("y", 200)], expect: {verdicts: [], damaged: [{line: 1, why: "not JSON", text: "{" + strings.Repeat("y", 119)}]}},
	]}
	"an append starts a line of its own after a tail that has no newline": {suite: "cron", steps: [
		{call: "cron.ledgerLine", args: ["", _ledVa], expect: "\(_ledLa)\n", why: "no file yet"},
		{call: "cron.ledgerLine", args: ["\n", _ledVa], expect: "\(_ledLa)\n", why: "the file ends a line"},
		{call: "cron.ledgerLine", args: ["a", _ledVa], expect: "\n\(_ledLa)\n", why: "a torn tail stays a line of its own, not a prefix of the new record"},
	]}
	"runs.jsonl: a torn or foreign line is skipped, the runs around it kept, and a line that is no run is no run": {suite: "cron", steps: [
		{call: "cron.jsonlParse", args: ["{\"started\":\"s1\",\"outcome\":\"released\",\"commit\":\"c1\"}\n{\"started\":\"s2\",\"outc\n{\"started\":\"s3\",\"outcome\":\"failed\"}\n", "runs"], expect: {records: [{started: "s1", outcome: "released", commit: "c1"}, {started: "s3", outcome: "failed"}], damaged: [{line: 2, why: "not JSON", text: "{\"started\":\"s2\",\"outc"}]}},
		{call: "cron.jsonlParse", args: ["{\"outcome\":\"released\",\"commit\":\"c1\"}\n{\"started\":\"s1\",\"outcome\":7}\n", "runs"], expect: {records: [], damaged: [{line: 1, why: "not a record", text: "{\"outcome\":\"released\",\"commit\":\"c1\"}"}, {line: 2, why: "not a record", text: "{\"started\":\"s1\",\"outcome\":7}"}]}, why: "a run with no start or no outcome is never read as a release"},
	]}
	"bisects.jsonl: a damaged line leaves the settled runs settled": {suite: "cron", steps: [
		{call: "cron.jsonlParse", args: ["{\"of\":\"s1\",\"culprit\":\"c2\"}\n{\"of\":\"s2\",\"cul\n{\"of\":\"s3\"}", "bisects"], expect: {records: [{of: "s1", culprit: "c2"}, {of: "s3"}], damaged: [{line: 2, why: "not JSON", text: "{\"of\":\"s2\",\"cul"}]}},
		{call: "cron.jsonlParse", args: ["{\"culprit\":\"c2\"}\n[]\n", "bisects"], expect: {records: [], damaged: [{line: 1, why: "not a record", text: "{\"culprit\":\"c2\"}"}, {line: 2, why: "not a record", text: "[]"}]}, why: "no run named, so it settles none"},
	]}
	"inconclusive.jsonl: a damaged line is skipped, the other tries still count toward the third": {suite: "cron", steps: [
		{call: "cron.jsonlParse", args: ["{\"of\":\"s1\",\"commit\":\"c1\",\"why\":\"w\"}\n{\"of\":\"s1\",\"com\n{\"of\":\"s1\",\"commit\":\"c2\",\"why\":\"w\"}\n", "inconclusive"], expect: {records: [{of: "s1", commit: "c1", why: "w"}, {of: "s1", commit: "c2", why: "w"}], damaged: [{line: 2, why: "not JSON", text: "{\"of\":\"s1\",\"com"}]}},
		{call: "cron.jsonlParse", args: ["{\"of\":\"s1\"}\n", "inconclusive"], expect: {records: [], damaged: [{line: 1, why: "not a record", text: "{\"of\":\"s1\"}"}]}, why: "a try names its commit"},
	]}
	"flaked.jsonl: a damaged line is skipped, the scenarios already told stay told": {suite: "cron", steps: [
		{call: "cron.jsonlParse", args: ["{\"scenario\":\"a\",\"pr\":1}\n{\"scenario\":\"b\",\"p\n", "flaked"], expect: {records: [{scenario: "a", pr: 1}], damaged: [{line: 2, why: "not JSON", text: "{\"scenario\":\"b\",\"p"}]}},
		{call: "cron.jsonlParse", args: ["{\"pr\":1}\n", "flaked"], expect: {records: [], damaged: [{line: 1, why: "not a record", text: "{\"pr\":1}"}]}},
	]}
	"the records of others' files (rehearsals, releases) are any objects, the damaged lines skipped": {suite: "cron", steps: [
		{call: "cron.jsonlParse", args: ["{\"commit\":\"c\",\"outcome\":\"passed\"}\n{\"commit\"\n3\n"], expect: {records: [{commit: "c", outcome: "passed"}], damaged: [{line: 2, why: "not JSON", text: "{\"commit\""}, {line: 3, why: "not a record", text: "3"}]}, why: "no shape named: any object"},
	]}
}
