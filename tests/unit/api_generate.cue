// pronto-api's generator (api/generate.ts, PRONTO-324): from a stand-in app's api_spec.cue and
// program.cue (tests/unit/api-fixture/, three entities), the api_v1 views run on PGlite as the
// fixture's users, the door's routes in caddy in front of a stand-in PostgREST, the contract held
// to its release, and the lint that keeps every app's names, and the dropped gRPC words, out of
// the plugin.
package unit

import "list"

// Words that belong to an app, which nothing under api/ may name: the apps' names in pronto, and
// Bonk Chess's tables and events the design names (docs/pronto-api.md).
_apiAppWords: [
	"aprende", "birosca", "bonk", "brawl", "battlechess", "chess", "giselle", "guestbook", "mamaco", "openfoodfacts",
	"prontokeep", "prontoweeper", "reclaim", "solitaire", "starfall", "studio", "ume", "rental",
	"player_card", "player_game", "offer_draw", "accept_draw", "decline_draw", "resign",
]

// What the plugin no longer is (PRONTO-374): nothing under api/ speaks of it.
_apiWireWords: ["proto", "protobuf", "buf", "grpc", "connect", "descriptor"]

_ada: "0b0b0b0b-0000-4000-8000-00000000000a"
_bob: "0b0b0b0b-0000-4000-8000-00000000000b"
_n1:  "0b0b0b0b-0000-4000-8000-0000000000a1"
_n2:  "0b0b0b0b-0000-4000-8000-0000000000a2"

// A counter room (the fixture's stand-in machine).
_room_id: "0b0b0b0b-0000-4000-8000-0000000000c1"
_room:    "counters/" + _room_id

cases: {
	"each exported entity is a typed view in api_v1 with name, its public fields and etag, granted to app_user only": {suite: "api", steps: [
		{call: "apigen.app"}, {keep: "app"},
		{call: "apigen.generated", args: ["$app"]},
		{call: "apigen.files", args: ["$app"]}, {keep: "f"},
		{get: "sql", matches: #"CREATE OR REPLACE VIEW "api_v1"\."note" WITH \(security_invoker = true\) AS\n  SELECT \('notes/' \|\| t\."id"::text\) AS "name",\n         md5\(row\(t\."id", t\."body", t\."owner_id", t\."stars", t\."created"\)::text\) AS "etag",\n         t\."id" AS "id",\n         t\."body" AS "body",\n         t\."owner_id" AS "owner",\n         t\."stars" AS "stars",\n         t\."created" AS "create_time"\n  FROM public\."note" t;\nREVOKE ALL ON "api_v1"\."note" FROM PUBLIC, anon;\nGRANT SELECT, INSERT \("id", "body", "owner", "stars"\), UPDATE \("body", "owner", "stars"\), DELETE ON "api_v1"\."note" TO app_user;\nALTER VIEW "api_v1"\."note" ALTER COLUMN "create_time" SET DEFAULT now\(\);"#},
		{use: "f"}, {get: "sql", matches: #"GRANT SELECT ON "api_v1"\."tag" TO app_user;"#, why: "a read-only resource grants no write"},
		{use: "f"}, {get: "sql", matches: #"\('notes/' \|\| t\."note_id"::text\) AS "parent""#, why: "a nested resource is named under its parent"},
		{call: "apigen.db", args: ["$app"]}, {keep: "db"},
		{call: "apigen.as", args: ["$db", _ada, "SELECT name, label FROM api_v1.tag ORDER BY name"], expect: [
			{name: "tags/0b0b0b0b-0000-4000-8000-0000000000f1", label: "red"},
			{name: "tags/0b0b0b0b-0000-4000-8000-0000000000f2", label: "blue"},
		]},
		{call: "apigen.as", args: ["$db", _ada, "SELECT * FROM api_v1.tag WHERE old IS NULL"], throws: "42703", why: "a retired field is not in the view"},
		{call: "apigen.as", args: ["$db", "anon", "SELECT 1 FROM api_v1.tag"], throws: "42501", why: "anon has nothing in api_v1, though it may read the table"},
	]}
	"Create, Get, List, Update and Delete go through the view as the caller, and RLS shows a user only their own rows": {suite: "api", steps: [
		{call: "apigen.app"}, {keep: "app"},
		{call: "apigen.generated", args: ["$app"]},
		{call: "apigen.db", args: ["$app"]}, {keep: "db"},
		{call: "apigen.as", args: ["$db", _ada, "INSERT INTO api_v1.note (id, body, stars) VALUES ($1, 'first', 3) RETURNING name, owner, stars", [_n1]], expect: [{name: "notes/" + _n1, owner: _ada, stars: 3}], why: "Create with the client's id, the owner from the caller"},
		{call: "apigen.as", args: ["$db", _bob, "INSERT INTO api_v1.note (id, body) VALUES ($1, 'bob''s') RETURNING name", [_n2]], expect: [{name: "notes/" + _n2}]},
		{call: "apigen.as", args: ["$db", _ada, "SELECT name, body FROM api_v1.note WHERE name = $1", ["notes/" + _n1]], expect: [{name: "notes/" + _n1, body: "first"}], why: "Get by name"},
		{call: "apigen.as", args: ["$db", _ada, "SELECT name FROM api_v1.note WHERE name > '' ORDER BY name LIMIT 50"], expect: [{name: "notes/" + _n1}], why: "List: ada's notes, not bob's"},
		{call: "apigen.as", args: ["$db", _ada, "SELECT name FROM api_v1.note WHERE name = $1", ["notes/" + _n2]], expect: [], why: "bob's note by name is no row (PostgREST's 406), never says which"},
		{call: "apigen.as", args: ["$db", _ada, "SELECT etag FROM api_v1.note WHERE name = $1", ["notes/" + _n1]]}, {get: "0.etag"}, {keep: "e"},
		{call: "apigen.as", args: ["$db", _ada, "UPDATE api_v1.note SET body = 'edited' WHERE name = $1 AND etag = 'stale' RETURNING body", ["notes/" + _n1]], expect: [], why: "a stale If-Match matches no row"},
		{call: "apigen.as", args: ["$db", _ada, "UPDATE api_v1.note SET body = 'edited' WHERE name = $1 AND etag = $2 RETURNING body, etag <> $2 AS changed", ["notes/" + _n1, "$e"]], expect: [{body: "edited", changed: true}], why: "the current etag matches, and the write changes it"},
		{call: "apigen.as", args: ["$db", _ada, "UPDATE api_v1.note SET body = 'again' WHERE name = $1 AND etag = $2 RETURNING body", ["notes/" + _n1, "$e"]], expect: [], why: "the etag read before the write is stale after it"},
		{call: "apigen.as", args: ["$db", _ada, "UPDATE api_v1.note SET body = 'mine now' WHERE name = $1 RETURNING body", ["notes/" + _n2]], expect: [], why: "bob's row is not ada's to write"},
		{call: "apigen.as", args: ["$db", _ada, "DELETE FROM api_v1.note WHERE name = $1 RETURNING name", ["notes/" + _n1]], expect: [{name: "notes/" + _n1}]},
		{call: "apigen.as", args: ["$db", _bob, "SELECT count(*)::int AS n FROM api_v1.note"], expect: [{n: 1}]},
	]}
	"a write the table forbids is refused as the caller: RLS 42501, a CEL check 23514, a read-only field or the key 42501": {suite: "api", steps: [
		{call: "apigen.app"}, {keep: "app"},
		{call: "apigen.generated", args: ["$app"]},
		{call: "apigen.db", args: ["$app"]}, {keep: "db"},
		{call: "apigen.as", args: ["$db", _ada, "INSERT INTO api_v1.note (id, owner, body) VALUES ($1, $2, 'as bob')", [_n1, _bob]], throws: "42501", why: "RLS's WITH CHECK: ada cannot write a note as bob"},
		{call: "apigen.as", args: ["$db", _ada, "INSERT INTO api_v1.note (id, stars) VALUES ($1, 9)", [_n1]], throws: "23514"},
		{call: "apigen.as", args: ["$db", _ada, "INSERT INTO api_v1.note (id, create_time) VALUES ($1, now())", [_n1]], throws: "42501", why: "a stamp is not granted"},
		{call: "apigen.as", args: ["$db", _ada, "INSERT INTO api_v1.note (id) VALUES ($1)", [_n1]]},
		{call: "apigen.as", args: ["$db", _ada, "UPDATE api_v1.note SET id = $1 WHERE name = $2", [_n2, "notes/" + _n1]], throws: "42501", why: "the key is not updated"},
		{call: "apigen.as", args: ["$db", _ada, "INSERT INTO api_v1.tag (id, label) VALUES ($1, 'x')", [_n1]], throws: "42501", why: "tags export no Create"},
	]}
	"a spec that names no page size gets 50 and 200, in the door and in openapi.json, as before PRONTO-445": {suite: "api", steps: [
		{call: "apigen.app"}, {keep: "app"},
		{call: "apigen.generated", args: ["$app"]},
		{call: "apigen.files", args: ["$app"]}, {keep: "f"},
		{get: "door", matches: #"matches\('\^\(\[1-9\]\|\[1-9\]\[0-9\]\|1\[0-9\]\[0-9\]\|200\)\$'\)"#},
		{use: "f"}, {get: "door", matches: #"&limit=50\n"#},
		{use: "f"}, {get: "openapi", matches: #""minimum": 1,\n\s+"maximum": 200,\n\s+"default": 50"#},
	]}
	"a spec's page names the one size the door and openapi.json both use": {suite: "api", steps: [
		{call: "apigen.app"}, {keep: "app"},
		{call: "apigen.edit", args: ["$app", "api_spec.cue", "api: {\n", "api: {\n\tpage: {max: 20, default: 10}\n"]},
		{call: "apigen.generated", args: ["$app"]},
		{call: "apigen.files", args: ["$app"]}, {keep: "f"},
		{get: "door", matches: #"matches\('\^\(\[1-9\]\|1\[0-9\]\|20\)\$'\)"#},
		{use: "f"}, {get: "door", matches: #"&limit=10\n"#},
		{use: "f"}, {get: "openapi", matches: #""minimum": 1,\n\s+"maximum": 20,\n\s+"default": 10"#},
	]}
	"the door rewrites each route onto its view and drops the client's query grammar, Prefer and profile": {suite: "api", steps: [
		{call: "apigen.app"}, {keep: "app"},
		{call: "apigen.generated", args: ["$app"]},
		{call: "apigen.door", args: ["$app"]}, {keep: "d"},
		{call: "apigen.call", args: ["$d", "GET", "/api/v1/notes/abc?select=*,secret&or=(a.eq.1)", {Prefer: "count=exact", "Accept-Profile": "public"}], holds: {status: 200, seen: {method: "GET", path: "/api_v1_note", query: "?name=eq.notes/abc", accept_profile: null, content_profile: null, prefer: null, accept: "application/vnd.pgrst.object+json"}}},
		{call: "apigen.call", args: ["$d", "GET", "/api/v1/notes?page_size=20&after=notes/abc&select=body"], holds: {status: 200, seen: {path: "/api_v1_note", query: "?order=name.asc&name=gt.notes%2Fabc&limit=20", accept: "application/json"}}},
		{call: "apigen.call", args: ["$d", "GET", "/api/v1/notes?page_size=999"], holds: {status: 200, seen: {query: "?order=name.asc&name=gt.&limit=50"}}, why: "a page_size out of 1 to 200 is the default"},
		{call: "apigen.call", args: ["$d", "GET", "/api/v1/notes?after=x%26select%3Dbody"], holds: {status: 404, seen: null}, why: "a cursor that is not a name never reaches PostgREST"},
		{call: "apigen.call", args: ["$d", "GET", "/api/v1/notes/n_1/noteTags?page_size=5"], holds: {status: 200, seen: {path: "/api_v1_note_tag", query: "?order=name.asc&name=gt.&parent=eq.notes/n_1&limit=5"}}, why: "a child list filters on its parent, so an id's _ is no wildcard"},
		{call: "apigen.call", args: ["$d", "GET", "/api/v1/notes/n1/noteTags/t1", {Range: "0-0", "Range-Unit": "items"}], holds: {status: 200, seen: {path: "/api_v1_note_tag", query: "?name=eq.notes/n1/noteTags/t1", range: null}}},
		{call: "apigen.call", args: ["$d", "POST", "/api/v1/notes/n1/noteTags"], holds: {status: 404, seen: null}, why: "a nested resource exports no Create yet"},
		{call: "apigen.call", args: ["$d", "POST", "/api/v1/notes?columns=owner", {Prefer: "resolution=merge-duplicates", "Content-Type": "text/csv"}], holds: {status: 200, seen: {method: "POST", path: "/api_v1_note", query: "", content_profile: null, accept_profile: null, prefer: "return=representation", content_type: "application/json"}}},
		{call: "apigen.call", args: ["$d", "PATCH", "/api/v1/notes/abc", {"If-Match": "\"0123456789abcdef0123456789abcdef\""}], holds: {status: 200, seen: {method: "PATCH", query: "?name=eq.notes/abc&etag=eq.0123456789abcdef0123456789abcdef", prefer: "return=representation"}}},
		{call: "apigen.call", args: ["$d", "PATCH", "/api/v1/notes/abc"], holds: {status: 200, seen: {query: "?name=eq.notes/abc"}}},
		{call: "apigen.call", args: ["$d", "PATCH", "/api/v1/notes/abc", {"If-Match": "x&select=body"}], holds: {status: 404, seen: null}},
		{call: "apigen.call", args: ["$d", "DELETE", "/api/v1/notes/abc"], holds: {status: 200, seen: {method: "DELETE", query: "?name=eq.notes/abc", prefer: "return=minimal"}}},
		{call: "apigen.call", args: ["$d", "DELETE", "/api/v1/tags/x"], holds: {status: 404, seen: null}, why: "tags export no Delete"},
		{call: "apigen.call", args: ["$d", "GET", "/api/v1/note?id=eq.x"], holds: {status: 404, seen: null}, why: "a view by its own name is not a route"},
		{call: "apigen.call", args: ["$d", "GET", "/api/v1/notes/a%26b"], holds: {status: 404, seen: null}, why: "an id that could start a filter is no route"},
		{call: "apigen.stopped", args: ["$d"]},
	]}
	"the contract lists every resource, field, type and route, and openapi.json documents the routes": {suite: "api", steps: [
		{call: "apigen.app"}, {keep: "app"},
		{call: "apigen.generated", args: ["$app"]}, {keep: "out"},
		{get: "contract.routes", expect: [
			{method: "GET", path: "/api/v1/counters"},
			{method: "POST", path: "/api/v1/counters"},
			{method: "GET", path: "/api/v1/counters/{counter}"},
			{method: "POST", path: "/api/v1/counters/{counter}:add"},
			{method: "POST", path: "/api/v1/counters/{counter}:finish"},
			{method: "POST", path: "/api/v1/counters/{counter}:join"},
			{method: "GET", path: "/api/v1/notes"},
			{method: "POST", path: "/api/v1/notes"},
			{method: "DELETE", path: "/api/v1/notes/{note}"},
			{method: "GET", path: "/api/v1/notes/{note}"},
			{method: "PATCH", path: "/api/v1/notes/{note}"},
			{method: "GET", path: "/api/v1/notes/{note}/noteTags"},
			{method: "GET", path: "/api/v1/notes/{note}/noteTags/{note_tag}"},
			{method: "GET", path: "/api/v1/tags"},
			{method: "GET", path: "/api/v1/tags/{tag}"},
		]},
		{use: "out"}, {get: "contract.resources.2", expect: {collection: "tags", fields: [{name: "name", type: "string", writable: false}, {name: "etag", type: "string", writable: false}, {name: "id", type: "uuid", writable: true}, {name: "label", type: "string", writable: true}], methods: ["get", "list"]}},
		{use: "out"}, {get: "contract.machines.0", expect: {collection: "counters", fields: [{name: "name", type: "string"}, {name: "etag", type: "string"}, {name: "seat", type: "string"}, {name: "phase", type: "string"}, {name: "view", type: "json"}, {name: "public.total", type: "int32"}], events: ["add", "finish"], opens: ["create", "join"]}},
		{call: "apigen.files", args: ["$app"]}, {get: "openapi", matches: #""/api/v1/notes/\{note\}": \{"#},
		{call: "apigen.files", args: ["$app"]}, {get: "openapi", matches: #""/api/v1/counters/\{counter\}:add": \{\n      "post": \{\n        "operationId": "post_counter_command_add""#},
	]}
	"removing or retyping a released field fails the check; adding one does not, and its view replays over the release's": {suite: "api", steps: [
		{call: "apigen.app"}, {keep: "app"},
		{call: "apigen.generated", args: ["$app"]},
		{call: "apigen.db", args: ["$app"]}, {keep: "db"},
		{call: "apigen.release", args: ["$app"]},
		{call: "apigen.checked", args: ["$app"], expect: []},
		{call: "apigen.edit", args: ["$app", "api_spec.cue", "fields: {label: \"label\"}, methods", "fields: {label: \"label\", color: \"old\"}, methods"]},
		{call: "apigen.edit", args: ["$app", "program.cue", "name: \"old\", type: \"string\", retired: true", "name: \"old\", type: \"string\""]},
		{call: "apigen.generated", args: ["$app"]},
		{call: "apigen.checked", args: ["$app"], expect: [], why: "a new field is additive"},
		{call: "apigen.files", args: ["$app"]}, {get: "sql", matches: #"t\."created" AS "create_time"\n  FROM public\."note" t;"#, why: "a released view keeps its columns' order"},
		{call: "apigen.files", args: ["$app"]}, {get: "sql", matches: #"t\."label" AS "label",\n         t\."old" AS "color"\n  FROM public\."tag" t;"#, why: "a new column goes last"},
		{call: "apigen.replayed", args: ["$db", "$app"], expect: "replayed", why: "CREATE OR REPLACE VIEW takes a column added at the end"},
		{call: "apigen.edit", args: ["$app", "program.cue", "{ordinal: 4, name: \"stars\", type: \"int32\"}", "{ordinal: 4, name: \"stars\", type: \"string\"}"]},
		{call: "apigen.edit", args: ["$app", "api_spec.cue", "methods: [\"get\", \"list\", \"create\", \"update\", \"delete\"]", "methods: [\"get\", \"list\", \"create\", \"update\"]"]},
		{call: "apigen.edit", args: ["$app", "api_spec.cue", "fields: {label: \"label\", color: \"old\"}, methods", "fields: {color: \"old\"}, methods"]},
		{call: "apigen.generated", args: ["$app"]},
		{call: "apigen.checked", args: ["$app"], expect: [
			"notes: method delete removed",
			"notes.stars retyped: released as int32, now string",
			"tags.label removed",
			"route DELETE /api/v1/notes/{note} removed",
		]},
	]}
	"a dropped column the spec names, a write the entity's access forbids, or a machine's server-only event fails generate": {suite: "api", steps: [
		{call: "apigen.app"}, {keep: "app"},
		{call: "apigen.edit", args: ["$app", "program.cue", "{ordinal: 2, name: \"owner_id\", type: \"uuid\"},\n", ""]},
		{call: "apigen.generated", args: ["$app"], throws: "api: note has no field owner_id, which the spec's notes.owner names"},
		{call: "apigen.app"}, {keep: "other"},
		{call: "apigen.edit", args: ["$other", "api_spec.cue", "fields: {label: \"label\"}, methods: [\"get\", \"list\"]", "fields: {label: \"label\"}, methods: [\"get\", \"create\"]"]},
		{call: "apigen.generated", args: ["$other"], throws: "api: tag's access forbids writes, which the spec's tags exports"},
		{call: "apigen.app"}, {keep: "third"},
		{call: "apigen.edit", args: ["$third", "api_spec.cue", "events: [\"add\", \"finish\"]", "events: [\"add\", \"tick\"]"]},
		{call: "apigen.generated", args: ["$third"], throws: "api: counter's tick is server-only, which the spec's counters exports"},
		{call: "apigen.app"}, {keep: "sixth"},
		{call: "apigen.edit", args: ["$sixth", "api_spec.cue", "machine: \"counter\"", "machine: \"counted\""]},
		{call: "apigen.generated", args: ["$sixth"], throws: "api: no reducer counted, which the spec's counters names"},
		{call: "apigen.app"}, {keep: "fourth"},
		{call: "apigen.edit", args: ["$fourth", "api_spec.cue", "fields: {label: \"label\"}\n\t\tmethods: [\"get\", \"list\"]", "fields: {label: \"label\"}\n\t\tmethods: [\"get\", \"create\"]"]},
		{call: "apigen.generated", args: ["$fourth"], throws: "api: noteTags is nested; its Create and Update come with the parent from the path"},
		{call: "apigen.app"}, {keep: "fifth"},
		{call: "apigen.edit", args: ["$fifth", "api_spec.cue", "fields: {owner: \"owner_id\"", "fields: {etag: \"owner_id\""]},
		{call: "apigen.generated", args: ["$fifth"], throws: "etag"},
	]}
	"a machine's open view creates and joins a room, its seat view is the caller's seat, and its public view the List": {suite: "api", steps: [
		{call: "apigen.app"}, {keep: "app"},
		{call: "apigen.generated", args: ["$app"]},
		{call: "apigen.db", args: ["$app"]}, {keep: "db"},
		{call: "apigen.sent", args: ["$db", _ada, _room, "create", "INSERT INTO api_v1.counter_open (request_id) VALUES ('o1') RETURNING name, kind, outcome"], expect: [{name: _room, kind: "create", outcome: "accepted"}], why: "Create: the room's name from the door's X-Api-Name, its open row's outcome answered"},
		{call: "apigen.sent", args: ["$db", _ada, _room, "create", "INSERT INTO api_v1.counter_open (request_id) VALUES ('o1') RETURNING outcome"], expect: [{outcome: "accepted"}], why: "a retried Create is its stored row"},
		{call: "apigen.sent", args: ["$db", _ada, _room, "create", "INSERT INTO api_v1.counter_open (request_id, input) VALUES ('o1', '{\"x\": 1}')"], throws: "PT409: idempotency_conflict", why: "the same request_id with another body"},
		{call: "apigen.sent", args: ["$db", _bob, _room, "create", "INSERT INTO api_v1.counter_open (request_id) VALUES ('o2')"], throws: "P0001: rejected .room_taken.", why: "the machine's reason, in DETAIL"},
		{call: "apigen.sent", args: ["$db", _bob, _room, "join", "INSERT INTO api_v1.counter_open (request_id) VALUES ('j1') RETURNING kind, outcome"], expect: [{kind: "join", outcome: "accepted"}]},
		{call: "apigen.as", args: ["$db", _ada, "SELECT name, seat, phase, view, etag FROM api_v1.counter"], expect: [{name: _room, seat: "a", phase: "playing", view: {total: 0}, etag: "1"}], why: "Get: ada's seat, its etag the room's revision"},
		{call: "apigen.as", args: ["$db", _bob, "SELECT seat FROM api_v1.counter WHERE name = $1", [_room]], expect: [{seat: "b"}], why: "bob sees his own seat, never ada's"},
		{call: "apigen.as", args: ["$db", _ada, "SELECT name, total FROM api_v1.counter_public"], expect: [{name: _room, total: 0}], why: "List: the public table"},
		{call: "apigen.sent", args: ["$db", _ada, "counters/x", "create", "INSERT INTO api_v1.counter_open (request_id) VALUES ('o3')"], throws: "PT404", why: "a room that is not a uuid"},
		{call: "apigen.sent", args: ["$db", _ada, _room, "create", "INSERT INTO api_v1.counter_open (request_id) VALUES ('a/b')"], throws: "PT400: invalid_argument .request_id."},
		{call: "apigen.as", args: ["$db", _ada, "INSERT INTO api_v1.counter_open (request_id) VALUES ('o4')"], throws: "PT404", why: "no room or kind from the door, no write"},
		{call: "apigen.as", args: ["$db", "anon", "SELECT 1 FROM api_v1.counter"], throws: "42501"},
	]}
	"a machine event goes through the command view: accepted with the room's next etag, retried as its stored row, rejected with today's reasons and nothing stored": {suite: "api", steps: [
		{call: "apigen.app"}, {keep: "app"},
		{call: "apigen.generated", args: ["$app"]},
		{call: "apigen.db", args: ["$app"]}, {keep: "db"},
		{call: "apigen.sent", args: ["$db", _ada, _room, "create", "INSERT INTO api_v1.counter_open (request_id) VALUES ('o1')"]},
		{call: "apigen.sent", args: ["$db", _bob, _room, "join", "INSERT INTO api_v1.counter_open (request_id) VALUES ('j1')"]},
		{call: "apigen.sent", args: ["$db", _ada, _room, "add", "INSERT INTO api_v1.counter_command (request_id, etag, payload) VALUES ('r1', '1', '{\"n\": 2}') RETURNING name, event, payload, etag, outcome"], expect: [{name: _room, event: "add", payload: {n: 2}, etag: "2", outcome: "accepted"}], why: "one call answers the outcome and the room's next etag"},
		{call: "apigen.sent", args: ["$db", _ada, _room, "add", "INSERT INTO api_v1.counter_command (request_id, etag, payload) VALUES ('r1', '1', '{\"n\": 2}') RETURNING etag, outcome"], expect: [{etag: "2", outcome: "accepted"}], why: "a retry with the same request_id and body is the stored row"},
		{call: "apigen.as", args: ["$db", _ada, "SELECT count(*)::int AS n, max(total) AS total FROM api_v1.counter_command, api_v1.counter_public"], expect: [{n: 1, total: 2}], why: "the retry wrote no second command and added nothing"},
		{call: "apigen.sent", args: ["$db", _ada, _room, "add", "INSERT INTO api_v1.counter_command (request_id, etag, payload) VALUES ('r1', '1', '{\"n\": 3}')"], throws: "PT409: idempotency_conflict .request_id.", why: "the same request_id with another body"},
		{call: "apigen.sent", args: ["$db", _bob, _room, "add", "INSERT INTO api_v1.counter_command (request_id, etag, payload) VALUES ('b1', '1', '{\"n\": 1}')"], throws: "PT409: stale_revision", why: "an etag the room has moved past"},
		{call: "apigen.sent", args: ["$db", _bob, _room, "add", "INSERT INTO api_v1.counter_command (request_id, etag, payload) VALUES ('b2', '2', '{\"n\": 9}')"], throws: "P0001: rejected .too_big.", why: "the machine's own reason"},
		{call: "apigen.sent", args: ["$db", _bob, _room, "add", "INSERT INTO api_v1.counter_command (request_id, etag, payload) VALUES ('b2', '2', '{\"n\": 9}')"], throws: "P0001: rejected .too_big.", why: "a retried rejection is judged again"},
		{call: "apigen.as", args: ["$db", _bob, "SELECT count(*)::int AS n FROM api_v1.counter_command"], expect: [{n: 0}], why: "a rejection stores nothing"},
		{call: "apigen.sent", args: ["$db", _bob, _room, "tick", "INSERT INTO api_v1.counter_command (request_id, etag) VALUES ('b3', '2')"], throws: "PT404", why: "a server-only event is no event of the view's"},
		{call: "apigen.sent", args: ["$db", _bob, _room, "add", "INSERT INTO api_v1.counter_command (request_id, payload) VALUES ('b4', '{}')"], throws: "PT400: invalid_argument .etag.", why: "every event names the etag it was decided on"},
		{call: "apigen.sent", args: ["$db", _bob, _room, "add", "INSERT INTO api_v1.counter_command (request_id, etag, outcome) VALUES ('b5', '2', 'accepted')"], throws: "42501", why: "only payload, etag and request_id are the client's"},
		{call: "apigen.sent", args: ["$db", _bob, "counters/" + _n1, "add", "INSERT INTO api_v1.counter_command (request_id, etag) VALUES ('b6', '2')"], throws: "PT404", why: "no seat in that room"},
		{call: "apigen.sent", args: ["$db", _bob, _room, "finish", "INSERT INTO api_v1.counter_command (request_id, etag) VALUES ('b7', '2') RETURNING etag, outcome"], expect: [{etag: "3", outcome: "accepted"}]},
		{call: "apigen.as", args: ["$db", _ada, "SELECT phase, etag FROM api_v1.counter"], expect: [{phase: "finished", etag: "3"}], why: "the other seat reads the new etag on its next Get"},
		{call: "apigen.replayed", args: ["$db", "$app"], expect: "replayed", why: "the views and triggers replay"},
	]}
	"the door routes a machine's Create, join and exported events onto its views with the room and event in its own headers": {suite: "api", steps: [
		{call: "apigen.app"}, {keep: "app"},
		{call: "apigen.generated", args: ["$app"]},
		{call: "apigen.door", args: ["$app"]}, {keep: "d"},
		{call: "apigen.call", args: ["$d", "POST", "/api/v1/counters/c1:add", {"X-Api-Name": "counters/other", "X-Api-Event": "tick"}], holds: {status: 200, seen: {method: "POST", path: "/api_v1_counter_command", query: "", content_profile: null, prefer: "return=representation", accept: "application/vnd.pgrst.object+json", api_name: "counters/c1", api_event: "add"}}, why: "the client's X-Api headers are the door's"},
		{call: "apigen.call", args: ["$d", "POST", "/api/v1/counters/c1:tick"], holds: {status: 404, seen: null}, why: "a server-only event has no route"},
		{call: "apigen.call", args: ["$d", "POST", "/api/v1/counters/c1:join"], holds: {status: 200, seen: {path: "/api_v1_counter_open", api_name: "counters/c1", api_event: "join"}}},
		{call: "apigen.call", args: ["$d", "POST", "/api/v1/counters?counter_id=" + _room_id], holds: {status: 200, seen: {path: "/api_v1_counter_open", query: "", api_name: _room, api_event: "create"}}},
		{call: "apigen.call", args: ["$d", "POST", "/api/v1/counters?counter_id=x%26y"], holds: {status: 404, seen: null}, why: "a Create names its room by a uuid"},
		{call: "apigen.call", args: ["$d", "GET", "/api/v1/counters/c1"], holds: {status: 200, seen: {path: "/api_v1_counter", query: "?name=eq.counters/c1", api_name: null}}},
		{call: "apigen.call", args: ["$d", "GET", "/api/v1/counters?page_size=2"], holds: {status: 200, seen: {path: "/api_v1_counter_public", query: "?order=name.asc&name=gt.&limit=2"}}},
		{call: "apigen.call", args: ["$d", "GET", "/api/v1/notes/abc", {"X-Api-Name": "counters/c1"}], holds: {status: 200, seen: {api_name: null}}, why: "no route passes a client's X-Api header on"},
		{call: "apigen.stopped", args: ["$d"]},
	]}
	"every api_v1 view is also public.api_v1_<view>, same body, grants and gate, and the door calls those with no profile": {suite: "api", steps: [
		{call: "apigen.app"}, {keep: "app"},
		{call: "apigen.generated", args: ["$app"]},
		{call: "apigen.files", args: ["$app"]}, {keep: "f"},
		{get: "sql", matches: #"CREATE OR REPLACE VIEW "public"\."api_v1_note" WITH \(security_invoker = true\) AS\n  SELECT \('notes/' \|\| t\."id"::text\) AS "name",[\s\S]*REVOKE ALL ON "public"\."api_v1_note" FROM PUBLIC, anon;\nDO \$r\$[\s\S]*?END \$r\$;\nGRANT SELECT, INSERT \("id", "body", "owner", "stars"\), UPDATE \("body", "owner", "stars"\), DELETE ON "public"\."api_v1_note" TO app_user;"#},
		{use: "f"}, {get: "sql", matches: #"CREATE OR REPLACE TRIGGER "write" INSTEAD OF INSERT ON "public"\."api_v1_counter_command" FOR EACH ROW EXECUTE FUNCTION api_private\."counter_command"\(\);"#, why: "a public view fires the machine's one trigger function"},
		{use: "f"}, {get: "door", matches: #"rewrite \* /api_v1_note\?"#},
		{use: "f"}, {get: "door", matches: #"^(?:(?!Accept-Profile api_v1|Content-Profile api_v1)[\s\S])*$"#, why: "no route names the api_v1 profile"},
		{call: "apigen.db", args: ["$app"]}, {keep: "db"},
		{call: "apigen.as", args: ["$db", _ada, "INSERT INTO public.api_v1_note (id, body, stars) VALUES ($1, 'p', 3) RETURNING name, owner, stars, create_time IS NOT NULL AS stamped", [_n1]], expect: [{name: "notes/" + _n1, owner: _ada, stars: 3, stamped: true}], why: "Create through the public view, as the caller"},
		{call: "apigen.as", args: ["$db", _ada, "SELECT name FROM api_v1.note"], expect: [{name: "notes/" + _n1}], why: "it is the same table as the api_v1 view reads"},
		{call: "apigen.as", args: ["$db", _bob, "SELECT name FROM public.api_v1_note"], expect: [], why: "RLS still shows bob only his own"},
		{call: "apigen.as", args: ["$db", "anon", "SELECT 1 FROM public.api_v1_tag"], throws: "42501"},
		{call: "apigen.as", args: ["$db", _ada, "INSERT INTO public.api_v1_tag (id, label) VALUES ($1, 'x')", [_n2]], throws: "42501", why: "no write a resource does not export"},
		{call: "apigen.sent", args: ["$db", _ada, _room, "create", "INSERT INTO public.api_v1_counter_open (request_id) VALUES ('o1') RETURNING outcome"], expect: [{outcome: "accepted"}]},
		{call: "apigen.sent", args: ["$db", _ada, _room, "add", "INSERT INTO public.api_v1_counter_command (request_id, etag, payload) VALUES ('r1', '1', '{\"n\": 2}') RETURNING etag, outcome"], expect: [{etag: "2", outcome: "accepted"}], why: "a machine event through the public command view"},
		{call: "apigen.as", args: ["$db", _ada, "SELECT total FROM public.api_v1_counter_public"], expect: [{total: 2}]},
		{call: "apigen.replayed", args: ["$db", "$app"], expect: "replayed"},
	]}
	"an app's blanket grants on public reach no API view: a stamp, the key, a write the resource does not export are 42501 on the public copy, the exported writes work": {suite: "api", steps: [
		{call: "apigen.app"}, {keep: "app"},
		{call: "apigen.generated", args: ["$app"]},
		{call: "apigen.files", args: ["$app"]}, {get: "sql", matches: #"aclexplode\(c\.relacl\)[\s\S]*aclexplode\(t\.attacl\)[\s\S]*REVOKE ALL ON %s FROM %s', '"public"\."api_v1_note"', r\)"#},
		{call: "apigen.dbBlanket", args: ["$app"]}, {keep: "db"},
		{call: "apigen.as", args: ["$db", _ada, "INSERT INTO public.api_v1_note (id, body) VALUES ($1, 'x') RETURNING name", [_n1]], expect: [{name: "notes/" + _n1}], why: "an exported Create"},
		{call: "apigen.as", args: ["$db", _ada, "UPDATE public.api_v1_note SET body = 'y' WHERE name = $1 RETURNING body", ["notes/" + _n1]], expect: [{body: "y"}], why: "an exported Update"},
		{call: "apigen.as", args: ["$db", _ada, "UPDATE public.api_v1_note SET create_time = now() WHERE name = $1", ["notes/" + _n1]], throws: "42501", why: "a stamp is not the caller's"},
		{call: "apigen.as", args: ["$db", _ada, "UPDATE public.api_v1_note SET id = $1 WHERE name = $2", [_n2, "notes/" + _n1]], throws: "42501", why: "nor is the key"},
		{call: "apigen.as", args: ["$db", _ada, "INSERT INTO public.api_v1_tag (id, label) VALUES ($1, 'x')", [_n2]], throws: "42501", why: "tags export no Create"},
		{call: "apigen.as", args: ["$db", _ada, "DELETE FROM public.api_v1_tag"], throws: "42501", why: "nor a Delete"},
		{call: "apigen.as", args: ["$db", _ada, "UPDATE public.api_v1_tag SET label = 'z'"], throws: "42501", why: "nor an Update"},
		{call: "apigen.as", args: ["$db", "anon", "SELECT 1 FROM public.api_v1_note"], throws: "42501", why: "anon holds nothing on a view"},
		{call: "apigen.as", args: ["$db", _ada, "DELETE FROM public.api_v1_note WHERE name = $1 RETURNING name", ["notes/" + _n1]], expect: [{name: "notes/" + _n1}], why: "an exported Delete"},
		{call: "apigen.replayed", args: ["$db", "$app"], expect: "replayed"},
	]}
	"api_v1_grants.sql narrows the views' grants as soon as an earlier migration's blanket grants reapply them, and leaves a new database alone": {suite: "api", steps: [
		{call: "apigen.app"}, {keep: "app"},
		{call: "apigen.generated", args: ["$app"]},
		{call: "apigen.files", args: ["$app"]},
		{call: "apigen.dbReplay", args: ["$app", false]}, {keep: "blanket"},
		{call: "apigen.holds", args: ["$blanket", "app_user", "public.api_v1_tag", "INSERT"], expect: true, why: "without it a read-only view lets app_user INSERT between the blanket grants and the views' own migration"},
		{call: "apigen.holds", args: ["$blanket", "anon", "public.api_v1_note", "SELECT"], expect: true, why: "and anon reads"},
		{call: "apigen.dbReplay", args: ["$app", true]}, {keep: "narrow"},
		{call: "apigen.holds", args: ["$narrow", "app_user", "public.api_v1_tag", "INSERT"], expect: false, why: "with it a SELECT-only view refuses a write"},
		{call: "apigen.holds", args: ["$narrow", "app_user", "public.api_v1_tag", "SELECT"], expect: true},
		{call: "apigen.holds", args: ["$narrow", "app_user", "api_v1.tag", "INSERT"], expect: false, why: "in api_v1 too"},
		{call: "apigen.holds", args: ["$narrow", "app_user", "public.api_v1_note", "INSERT"], expect: true, why: "an exported Create stays granted"},
		{call: "apigen.holds", args: ["$narrow", "anon", "public.api_v1_note", "SELECT"], expect: false, why: "anon holds nothing on a view"},
		{call: "apigen.holds", args: ["$narrow", "service", "public.api_v1_note", "SELECT"], expect: false, why: "nor does a role the blanket granted"},
		{call: "apigen.as", args: ["$narrow", _ada, "INSERT INTO public.api_v1_tag (id, label) VALUES ($1, 'x')", [_n2]], throws: "42501", why: "the write is refused"},
		// A column the spec gained since the last release is not on the old view yet: the replay grants what the view holds and does not fail.
		{call: "apigen.dbReplay", args: ["$app", true, false, true]}, {keep: "older"},
		{call: "apigen.holds", args: ["$older", "app_user", "public.api_v1_note", "INSERT"], expect: true, why: "the columns the old view holds are granted"},
		{call: "apigen.dbReplay", args: ["$app", true, true]}, {keep: "fresh"},
		{call: "apigen.holds", args: ["$fresh", "app_user", "public.tag", "SELECT"], expect: true, why: "a database with no view yet is left alone: the grants ran and changed nothing"},
	]}
	"a name in public that is not a view of the API stops the release: a table, a function, never replaced": {suite: "api", steps: [
		{call: "apigen.app"}, {keep: "app"},
		{call: "apigen.generated", args: ["$app"]},
		{call: "apigen.clashed", args: ["$app", "CREATE TABLE public.api_v1_note (id int)"], expect: "42710: api: public.api_v1_note is not a view of the API"},
		{call: "apigen.clashed", args: ["$app", "CREATE FUNCTION public.api_v1_tag() RETURNS int LANGUAGE sql AS 'SELECT 1'"], expect: "42710: api: public.api_v1_tag is not a view of the API"},
		{call: "apigen.clashed", args: ["$app", "CREATE TABLE public.other (id int)"], expect: "replayed", why: "an unrelated name is no clash"},
	]}
	"the door's X-Api headers and profiles are stripped from /crud too, the block sitting after its handle": {suite: "api", steps: [
		{call: "apigen.app"}, {keep: "app"},
		{call: "apigen.generated", args: ["$app"]},
		{call: "apigen.routedDoor", args: ["$app"]}, {keep: "d"},
		{call: "apigen.call", args: ["$d", "GET", "/crud/api_v1_counter", {"X-Api-Name": "counters/x", "X-Api-Event": "add", "Accept-Profile": "api_v1"}], holds: {status: 200, seen: {path: "/crud/api_v1_counter", api_name: null, api_event: null, accept_profile: null}}, why: "a /crud client names neither a room, an event nor a schema"},
		{call: "apigen.call", args: ["$d", "GET", "/api/v1/counters/c1", {"X-Api-Name": "counters/x"}], holds: {status: 200, seen: {path: "/api_v1_counter", api_name: null}}},
		{call: "apigen.stopped", args: ["$d"]},
	]}
	"a public view name that is a table of the app's fails generate": {suite: "api", steps: [
		{call: "apigen.app"}, {keep: "app"},
		{call: "apigen.edit", args: ["$app", "program.cue", "table: \"tag\"", "table: \"api_v1_note\""]},
		{call: "apigen.edit", args: ["$app", "api_spec.cue", "table: \"tag\"", "table: \"api_v1_note\""]},
		{call: "apigen.generated", args: ["$app"], throws: "api: public.api_v1_note .a view of the API. is a table of the app's"},
	]}
	"the spec's flag gates every view per account: off, a view is empty and refuses a write; the keys and PostgREST follow": {suite: "api", steps: [
		{call: "apigen.app"}, {keep: "app"},
		{call: "apigen.edit", args: ["$app", "api_spec.cue", "api: {", "api: {\n\tflag: \"api_export\""]},
		{call: "apigen.generated", args: ["$app"]},
		{call: "apigen.files", args: ["$app"]}, {get: "sql", matches: #"WITH \(security_invoker = true, check_option = local\) AS[\s\S]*FROM public\."note" t\n  WHERE api_private\.api_on\(public\.auth_uid\(\)\);"#},
		{call: "apigen.db", args: ["$app"]}, {keep: "db"},
		{call: "apigen.as", args: ["$db", _ada, "INSERT INTO api_v1.note (id, body) VALUES ($1, 'off')", [_n1]], throws: "44000", why: "off for ada: the view's check option refuses her write"},
		{call: "apigen.as", args: ["$db", _ada, "SELECT count(*)::int AS n FROM api_v1.tag"], expect: [{n: 0}], why: "off, every view is empty to her"},
		{call: "apigen.sent", args: ["$db", _ada, _room, "create", "INSERT INTO api_v1.counter_open (request_id) VALUES ('o1')"], throws: "PT403: api_off", why: "off, a machine's trigger refuses her call"},
		{call: "apigen.flagOn", args: ["$db", _ada]},
		{call: "apigen.sent", args: ["$db", _ada, _room, "create", "INSERT INTO api_v1.counter_open (request_id) VALUES ('o1') RETURNING outcome"], expect: [{outcome: "accepted"}]},
		{call: "apigen.as", args: ["$db", _ada, "INSERT INTO api_v1.note (id, body) VALUES ($1, 'on') RETURNING name, create_time IS NOT NULL AS stamped", [_n1]], expect: [{name: "notes/" + _n1, stamped: true}], why: "on, she writes, and the view stamps create_time (the table has no default)"},
		{call: "apigen.as", args: ["$db", _ada, "SELECT count(*)::int AS n FROM api_v1.tag"], expect: [{n: 2}]},
		{call: "apigen.as", args: ["$db", _bob, "SELECT count(*)::int AS n FROM api_v1.tag"], expect: [{n: 0}], why: "per account: still off for bob"},
		{call: "apigen.as", args: ["$db", _bob, "SELECT pronto_flags.flag_on_strict('api_export', $1) AS on", [_ada]], throws: "42501", why: "the gate reads the flags as their owner; the caller cannot"},
		{call: "apigen.exported", args: ["$app", "code.capabilities.auth.apiKeysGate"], expect: "api_private.api_on", why: "the auth service asks the same gate for keys"},
		{call: "apigen.exported", args: ["$app", "cluster"], throws: "reference \"cluster\" not found", why: "the plugin sets no apiSchemas: PostgREST serves public alone, where the twins api_v1_<view> are (PRONTO-740)"},
		{call: "apigen.edit", args: ["$app", "api_spec.cue", "api: {", "api: {\n\tentities: categories: {table: \"tag\", fields: {label: \"label\"}, methods: [\"get\"]}"]},
		{call: "apigen.generated", args: ["$app"]},
		{call: "apigen.files", args: ["$app"]}, {get: "sql", matches: #"VIEW "api_v1"\."category" "#, why: "a collection in -ies is a view in -y"},
	]}
	"a machine's command and open views hold a key's token to machines:<collection> and refuse a guest, only where the spec's machineScopeGate answers true for the caller": {suite: "api", steps: [
		{call: "apigen.app"}, {keep: "app"},
		{call: "apigen.generated", args: ["$app"]},
		{call: "apigen.files", args: ["$app"]}, {get: "sql", matches: #"^(?:(?!machine_scope)[\s\S])*$"#, why: "no gate in the spec: nothing about scopes is generated, so the output is what it was"},
		{call: "apigen.edit", args: ["$app", "api_spec.cue", "api: {", "api: {\n\tmachineScopeGate: \"scope_gate.scopes_on\""]},
		{call: "apigen.generated", args: ["$app"]},
		{call: "apigen.files", args: ["$app"]}, {get: "sql", matches: #"coalesce\(scope_gate\.scopes_on\(public\.auth_uid\(\)\), false\)[\s\S]*'machines:' \|\| collection[\s\S]*CREATE OR REPLACE TRIGGER "api_machine_scope" BEFORE INSERT OR UPDATE OR DELETE ON public\."counter_command"[\s\S]*CREATE OR REPLACE TRIGGER "api_machine_scope" BEFORE INSERT OR UPDATE OR DELETE ON public\."counter_open""#},
		{call: "apigen.db", args: ["$app"]}, {keep: "db"},
		{call: "apigen.sent", args: ["$db", {sub: _ada, kid: "k1", scp: ["read", "write"]}, _room, "create", "INSERT INTO api_v1.counter_open (request_id) VALUES ('g1') RETURNING outcome"], expect: [{outcome: "accepted"}], why: "the gate answers false for her: a key without the scope still writes, as before"},
		{call: "apigen.sent", args: ["$db", {sub: _bob, guest: true}, "counters/" + _n2, "create", "INSERT INTO api_v1.counter_open (request_id) VALUES ('g1') RETURNING outcome"], expect: [{outcome: "accepted"}], why: "the gate off, a guest is not refused"},
		{call: "apigen.scopesOn", args: ["$db", _ada]},
		{call: "apigen.sent", args: ["$db", {sub: _ada, kid: "k1", scp: ["read", "write"]}, _room, "create", "INSERT INTO api_v1.counter_open (request_id) VALUES ('g2')"], throws: "PT403: permission_denied \\(machines:counters\\)", why: "on, a key without the machine's scope is refused an open"},
		{call: "apigen.sent", args: ["$db", {sub: _ada, kid: "k1"}, _room, "add", "INSERT INTO api_v1.counter_command (request_id, etag) VALUES ('g3', '1')"], throws: "PT403: permission_denied \\(machines:counters\\)", why: "and an event, a missing scp holding none"},
		{call: "apigen.sent", args: ["$db", {sub: _ada, kid: "k1", scp: ["write", "machines:other"]}, _room, "create", "INSERT INTO api_v1.counter_open (request_id) VALUES ('g4')"], throws: "PT403: permission_denied \\(machines:counters\\)", why: "another machine's scope is not this one's"},
		{call: "apigen.as", args: ["$db", {sub: _ada, kid: "k1", scp: ["write"]}, "INSERT INTO public.counter_open (id, instance_id, kind, input) VALUES ($1, $2, 'create', '{}')", ["x1", _n1]], throws: "PT403: permission_denied \\(machines:counters\\)", why: "/crud's way, straight to the open table, is refused the same"},
		{call: "apigen.as", args: ["$db", {sub: _ada, kid: "k1", scp: ["write"]}, "INSERT INTO public.counter_command (id, instance_id, request) VALUES ($1, $2, '{}')", ["x2", _room_id]], throws: "PT403: permission_denied \\(machines:counters\\)", why: "and to the command table"},
		{call: "apigen.as", args: ["$db", {sub: _ada, acr: "phr"}, "INSERT INTO public.counter_open (id, instance_id, kind, input) VALUES ($1, $2, 'create', '{}') RETURNING id", ["x3", _n1]], expect: [{id: "x3"}], why: "a session on /crud is as before"},
		{call: "apigen.as", args: ["$db", {sub: _ada, guest: true}, "INSERT INTO public.counter_open (id, instance_id, kind, input) VALUES ($1, $2, 'create', '{}') RETURNING id", ["x4", "0b0b0b0b-0000-4000-8000-0000000000a3"]], expect: [{id: "x4"}], why: "a guest plays through /crud: the tables refuse a key's token alone, never a guest"},
		{call: "apigen.asService", args: ["$db", "INSERT INTO public.counter_open (id, instance_id, kind, input, actor) VALUES ($1, $2, 'create', '{}', $3) RETURNING id", ["x5", "0b0b0b0b-0000-4000-8000-0000000000a5", _bob]], expect: [{id: "x5"}], why: "the app's own service role writes the table with no token, the gate on: the trigger asks nothing of it"},
		{call: "apigen.as", args: ["$db", {sub: _ada, kid: "k1", scp: ["write"]}, "UPDATE public.counter_open SET input = '{}' WHERE id = $1", ["x3"]], throws: "PT403: permission_denied \\(machines:counters\\)", why: "a key without the scope cannot update its rows through /crud"},
		{call: "apigen.as", args: ["$db", {sub: _ada, kid: "k1", scp: ["write"]}, "DELETE FROM public.counter_open WHERE id = $1", ["x3"]], throws: "PT403: permission_denied \\(machines:counters\\)", why: "nor delete them"},
		{call: "apigen.as", args: ["$db", {sub: _ada, acr: "phr"}, "DELETE FROM public.counter_open WHERE id = $1 RETURNING id", ["x3"]], expect: [{id: "x3"}], why: "a session does both, a delete returning the old row"},
		{call: "apigen.sent", args: ["$db", {sub: _ada, guest: true}, _room, "create", "INSERT INTO api_v1.counter_open (request_id) VALUES ('g5')"], throws: "PT403: permission_denied \\(guest\\)", why: "on the API's views a guest, in the fork's claim, is refused"},
		{call: "apigen.sent", args: ["$db", {sub: _ada, acr: "0"}, _room, "create", "INSERT INTO api_v1.counter_open (request_id) VALUES ('g6')"], throws: "PT403: permission_denied \\(guest\\)", why: "and in upstream's"},
		{call: "apigen.sent", args: ["$db", {sub: _ada, kid: "k1", scp: ["write", "machines:counters"]}, "counters/0b0b0b0b-0000-4000-8000-0000000000a4", "create", "INSERT INTO api_v1.counter_open (request_id) VALUES ('g7') RETURNING outcome"], expect: [{outcome: "accepted"}], why: "a key with the scope writes"},
		{call: "apigen.sent", args: ["$db", {sub: _ada, kid: "k1", scp: ["write", "machines:counters"]}, _room, "add", "INSERT INTO api_v1.counter_command (request_id, etag) VALUES ('g8', '1') RETURNING outcome"], expect: [{outcome: "accepted"}]},
		{call: "apigen.sent", args: ["$db", {sub: _ada, acr: "phr"}, _room, "add", "INSERT INTO api_v1.counter_command (request_id, etag) VALUES ('g9', '2') RETURNING outcome"], expect: [{outcome: "accepted"}], why: "a session token (no kid, not a guest) is unchanged"},
		{call: "apigen.edit", args: ["$app", "api_spec.cue", "scope_gate.scopes_on", "scopes_on"]},
		{call: "apigen.generated", args: ["$app"], throws: "machineScopeGate"},
	]}
	"the keys service and the generator take the same machine scopes": {suite: "api", steps: [
		{call: "apigen.scopePatterns", args: [["machines:counters", "machines:chessMatches", "machines:a_b1", "machines:" + "a" * 0 + "A", "machines:1a", "machines:", "machines:a-b", "machines:a.b"]], expect: [
			{text: "machines:counters", keys: true, generator: true},
			{text: "machines:chessMatches", keys: true, generator: true},
			{text: "machines:a_b1", keys: true, generator: true},
			{text: "machines:A", keys: false, generator: false},
			{text: "machines:1a", keys: false, generator: false},
			{text: "machines:", keys: false, generator: false},
			{text: "machines:a-b", keys: false, generator: false},
			{text: "machines:a.b", keys: false, generator: false},
		]},
	]}
	"a gated spec whose machine collection the keys service cannot issue as a scope fails generate": {suite: "api", steps: [
		{call: "apigen.app"}, {keep: "app"},
		{call: "apigen.edit", args: ["$app", "api_spec.cue", "api: {", "api: {\n\tmachineScopeGate: \"scope_gate.scopes_on\""]},
		{call: "apigen.edit", args: ["$app", "api_spec.cue", "machines: counters:", "machines: cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccs:"]},
		{call: "apigen.generated", args: ["$app"], throws: "the keys service cannot issue machines:"},
	]}
	"generate's route puts the API's block before /auth, after the other plugins' blocks, once however often it runs": {suite: "api", steps: [
		{call: "apigen.app"}, {keep: "app"},
		{call: "apigen.caddyRouted", args: ["$app"]}, {keep: "c"},
		{get: "once", matches: #"  # flags:end\n  # pronto-api:begin[^\n]*\n  request_header -Accept-Profile\n  request_header -Content-Profile\n  request_header -X-Api-Name\n  request_header -X-Api-Event\n  handle /api/v1/\* \{\n    route \{[\s\S]*\n  \}\n  # pronto-api:end\n  # The auth service\.\n  handle /auth/\*"#},
		{call: "apigen.caddyRouted", args: ["$app"]}, {get: "twice", matches: #"^(?:(?!pronto-api:begin)[\s\S])*pronto-api:begin(?:(?!pronto-api:begin)[\s\S])*$"#, why: "a second route replaces its block, never adds one"},
	]}
	"pronto-api installs its plugin, generator and rules, and seeds the spec once": {suite: "api", steps: [
		{call: "apigen.installed"}, {keep: "i"},
		{get: "first", expect: ["pronto-api: wrote api_plugin.cue", "pronto-api: wrote pronto/api.cue", "pronto-api: wrote api/generate.ts", "pronto-api: wrote api_spec.cue"]},
		{call: "apigen.installed", holds: {again: [], spec: "package fixture\n\napi: entities: {}\n", plugin: "package fixture", generator: "// copied by pronto-api from api/generate.ts — do not edit"}, why: "a second install writes nothing; the app's spec is its own"},
		{call: "apigen.installed"}, {get: "rules", matches: #""api-generate": \{"priority":0,[\s\S]*"api-route": \{"priority":4,"#},
	]}
	"nothing under api/ names an app or the dropped wire formats, and a name planted there is caught": {suite: "api", steps: [
		{call: "apigen.linted", args: [list.Concat([_apiAppWords, _apiWireWords])], expect: []},
		{call: "apigen.linted", args: [_apiAppWords, "player_card"], expect: [{file: "planted.ts", word: "player_card"}]},
		{call: "apigen.linted", args: [_apiWireWords, "grpc"], expect: [{file: "planted.ts", word: "grpc"}]},
	]}
}
