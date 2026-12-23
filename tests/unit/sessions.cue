// The unit harness's `sessions` step (tests/unit.ts, tests/unit/schema.cue): real Postgres sessions that overlap, each case on a
// cluster of its own. Each claim below is stated in its case alone; the "unlocked" cases show what the step says when the locking
// a claim rests on is missing, which is how a claim that loses its locking fails.
package unit

_rows: {
	places: "CREATE TABLE job (id int PRIMARY KEY, done boolean NOT NULL DEFAULT false); INSERT INTO job (id) VALUES (1), (2);"
	// What a backfill does: it takes the rows nobody holds and leaves the held ones for the next run.
	backfill: "CREATE FUNCTION backfill() RETURNS int LANGUAGE sql AS $$ WITH c AS (SELECT id FROM job WHERE NOT done ORDER BY id FOR UPDATE SKIP LOCKED), u AS (UPDATE job SET done = true FROM c WHERE job.id = c.id RETURNING 1) SELECT count(*)::int FROM u $$;"
	unskipped: "CREATE FUNCTION backfill() RETURNS int LANGUAGE sql AS $$ WITH c AS (SELECT id FROM job WHERE NOT done ORDER BY id FOR UPDATE), u AS (UPDATE job SET done = true FROM c WHERE job.id = c.id RETURNING 1) SELECT count(*)::int FROM u $$;"
	hold: "BEGIN; SELECT id FROM job WHERE id = 1 FOR UPDATE;"
}

cases: {
	"sessions: two claims of one seat at once settle one place, the second waiting for the first": {suite: "harness", steps: [
		{sessions: {
			setup: files: ["tests/unit/sessions/seats.sql"]
			steps: [
				{as: "a", sql: "BEGIN; INSERT INTO seat VALUES (1, 'ana'); -- a comment may end a statement"},
				{as: "b", sql: "BEGIN; INSERT INTO seat VALUES (1, 'bia');", until: "blocked"},
				{as: "a", sql: "COMMIT;"},
				{as: "b", sql: "COMMIT;"},
			]
			read: "SELECT n || ':' || who FROM seat ORDER BY n"
		}},
		{holds: {
			halted: null
			steps: [{as: "a", state: "done"}, {as: "b", state: "blocked", blockedBy: ["a"]}, {as: "a", errors: []}, {as: "b", state: "done"}]
			errors: "23505": ["b"]
			read: ["1:ana"]
		}, why: "b waited for a, a's seat stayed, and b's claim was refused by the index (SQLSTATE 23505), not by its message"},
	]}
	"sessions: a backfill beside a held row does not wait and leaves the held row": {suite: "harness", steps: [
		{sessions: {
			setup: sql: _rows.places + _rows.backfill
			steps: [
				{as: "holder", sql: _rows.hold},
				{as: "fill", sql: "SELECT backfill();"},
				{as: "holder", sql: "COMMIT;"},
				{as: "fill", sql: "SELECT backfill();"},
			]
			read: "SELECT id || ':' || done FROM job ORDER BY id"
		}},
		{holds: {halted: null, steps: [{state: "done"}, {state: "done", out: ["1"]}, {state: "done"}, {state: "done", out: ["1"]}], read: ["1:true", "2:true"]}, why: "the first run took row 2 only and was never seen waiting, the second took the row the holder let go"},
	]}
	"sessions: the same backfill without SKIP LOCKED waits, and the step says which step and for whom": {suite: "harness", steps: [
		{sessions: {
			halts: true
			setup: sql: _rows.places + _rows.unskipped
			steps: [
				{as: "holder", sql: _rows.hold},
				{as: "fill", sql: "SELECT backfill();"},
			]
		}},
		{holds: {halted: {step: 1, as: "fill", wanted: "done", got: "blocked"}, steps: [{state: "done"}, {state: "blocked", blockedBy: ["holder"]}]}},
	]}
	"sessions: two transfers that take their rows crossed end in exactly one deadlock, whichever side Postgres aborts": {suite: "harness", steps: [
		{sessions: {
			setup: sql: _rows.places
			steps: [
				{as: "a", sql: "BEGIN; SELECT id FROM job WHERE id = 1 FOR UPDATE;"},
				{as: "b", sql: "BEGIN; SELECT id FROM job WHERE id = 2 FOR UPDATE;"},
				{as: "a", sql: "SELECT id FROM job WHERE id = 2 FOR UPDATE;", until: "blocked"},
				{as: "b", sql: "SELECT id FROM job WHERE id = 1 FOR UPDATE;", until: "settled"},
				{as: "a", sql: "COMMIT;"},
				{as: "b", sql: "COMMIT;"},
			]
		}},
		{get: "errors.40P01.length", expect: 1, why: "one of the two was aborted; which one is Postgres's to choose"},
	]}
	"sessions: a lock the statement asks not to wait for is refused at once with SQLSTATE 55P03": {suite: "harness", steps: [
		{sessions: {
			setup: sql: _rows.places
			steps: [
				{as: "holder", sql: _rows.hold},
				{as: "nowait", sql: "SELECT id FROM job WHERE id = 1 FOR UPDATE NOWAIT;"},
			]
		}},
		{get: "errors", expect: {"55P03": ["nowait"]}},
	]}
	"sessions: a row that is empty is a row, and a session sees its own statement's rows as lines": {suite: "harness", steps: [
		{sessions: {
			setup: sql: _rows.places
			steps: [{as: "a", sql: "SELECT id FROM job ORDER BY id"}]
			read: "SELECT ''"
		}},
		{holds: {halted: null, steps: [{out: ["1", "2"]}], read: [""]}},
	]}
	"sessions: nested parentheses, a failing statement and a BEGIN ATOMIC body are each ended and run": {suite: "harness", steps: [
		{sessions: {
			setup: sql: "CREATE TABLE t (n int); CREATE FUNCTION two() RETURNS int LANGUAGE sql BEGIN ATOMIC SELECT 2; END;"
			steps: [
				{as: "a", sql: "INSERT INTO t VALUES (((1) + two())); -- ends here"},
				{as: "a", sql: "SELECT nope"},
				{as: "a", sql: "SELECT count(*) FROM t"},
			]
			read: "SELECT n FROM t"
		}},
		{holds: {halted: null, steps: [{}, {errors: ["42703"]}, {out: ["1"]}], read: ["3"]}},
	]}
}
