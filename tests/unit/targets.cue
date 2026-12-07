// `gcp/release_target.ts`: whether a program needs a server, the program with a release target
// among its meta.targets, and whether a release.cue releases into the shared project. A hosted builder loads
// this module from a clone of these plugins to give an app a server and a release.
package unit

cases: {
	// An app that keeps rows on a server, or signs people in, needs a cloud; one whose rows stay in
	// the browser is a web app.
	"a program needs a server when it keeps rows on one or signs people in": {suite: "targets", steps: [
		{call: "targets.needsCloud", args: ["code: state: entities: Booking: {durability: \"server\"}"], expect: true},
		{call: "targets.needsCloud", args: ["code: state: entities: Slot: {durability: \"live\"}"], expect: true},
		{call: "targets.needsCloud", args: ["code: capabilities: {\n\t\tauth: {required: false}\n}"], expect: true},
		{call: "targets.needsCloud", args: ["code: state: entities: Note: {durability: \"tab\"}"], expect: false},
	]}
	// pronto emits release@gcp only for a target the program lists: gcp joins the list, keeping the
	// others, a program that has it is left alone, and none listed is said as null.
	"gcp joins the program's targets, the others kept, once": {suite: "targets", steps: [
		{call: "targets.withTarget", args: ["code: meta: {\n\t\ttargets: []\n}\n", "gcp"], expect: "code: meta: {\n\t\ttargets: [\"gcp\"]\n}\n"},
		{call: "targets.withTarget", args: ["\t\ttargets: [\"pages\"]\n", "gcp"], expect: "\t\ttargets: [\"pages\", \"gcp\"]\n"},
		{call: "targets.withTarget", args: ["\t\ttargets: [\"gcp\"]\n", "gcp"], expect: "\t\ttargets: [\"gcp\"]\n"},
		{call: "targets.withTarget", args: ["code: meta: i18n: {}\n", "gcp"], expect: null},
	]}
	// An app in the shared project goes out without the warm preview: its checks ran, and a preview
	// kept warm would be a second database for every app. One elsewhere keeps its gate.
	"an app in the shared project releases without the warm preview, one elsewhere with it": {suite: "targets", steps: [
		{call: "targets.inShared", args: ["GCP: schema.#Release & {\n\tproject: \"example-shared-123\"\n}", {project: "example-shared-123", region: "us-central1"}], expect: true},
		{call: "targets.inShared", args: ["GCP: schema.#Release & {\n\tproject: \"example-other-456\"\n}", {project: "example-shared-123", region: "us-central1"}], expect: false},
		{call: "targets.inShared", args: ["GCP: schema.#Release & {\n\tproject: \"example-shared-123\"\n}", null], expect: false},
	]}
	// The release.cue it writes: release@gcp in the cloud's project, in the program's package, named
	// after the app as Cloud SQL and Cloud Run both take it.
	"the release written for an app is its own service and database in the project": {suite: "targets", steps: [
		{call: "targets.releaseCue", args: ["package myapp\n\ncode: {}\n", "my-app", {project: "example-shared-123", region: "us-central1"}], matches: "name:    \"my-app\""},
		{call: "targets.releaseCue", args: ["code: {}\n", "nameless", {project: "example-shared-123", region: "us-central1"}], throws: "names no package"},
	]}
	// The file is kept import-free as a simple rule: a consumer loads it from a checkout of these plugins under a lock of its own, and a
	// module outside that lock would fail to load there. `deno info` lists what it names; a computed `import(name)` is not listed.
	"the release target file imports nothing": {suite: "targets", steps: [
		{call: "targetsFile.releaseTargetDependencies", expect: [], why: "gcp/release_target.ts names a module: it is kept import-free, because a module outside a consumer's lock would fail to load there; write what it needs in the file, or put the module in the consumer's lock first"},
	]}
	// What the check lists: each way of naming a module, and not the text that only looks like one.
	"the check lists the modules a file names, in code only": {suite: "targets", steps: [
		{call: "targetsFile.dependenciesOf", args: ["import { a } from \"./a.ts\";\nexport const b = a;\n"], expect: ["./a.ts"], why: "a static import"},
		{call: "targetsFile.dependenciesOf", args: ["export * from \"./a.ts\";\n"], expect: ["./a.ts"], why: "a re-export"},
		{call: "targetsFile.dependenciesOf", args: ["import type { A } from \"./a.ts\";\nexport type B = A;\n"], expect: ["./a.ts"], why: "a type-only import"},
		{call: "targetsFile.dependenciesOf", args: ["export const lazy = () => import(\"./a.ts\");\n"], expect: ["./a.ts"], why: "a lazy import"},
		{call: "targetsFile.dependenciesOf", args: ["export const lazy = { ...import(\"./a.ts\") };\n"], expect: ["./a.ts"], why: "one inside an object"},
		{call: "targetsFile.dependenciesOf", args: ["// import \"./a.ts\"\nexport const t = `import \"github.com/x\"\\n${1}`, r = /`import`/;\n"], expect: [], why: "a comment, a template's CUE and a regular expression name no module"},
		{call: "targetsFile.dependenciesOf", args: ["export const m = import.meta.url;\n"], expect: [], why: "import.meta names no module"},
	]}
}
