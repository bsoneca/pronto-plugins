// CI commands have a closed set of repository inputs, unlike arbitrary unit
// subprocesses. Runtime and action pins live in ci.yml and install-sayt.
package checks

import "list"

// The engine's release test alone can outlast a unit lease. Each check job
// owns a private snapshot for at most GitHub's hosted job limit.
leaseMs: 6 * 60 * 60 * 1000
common: [".github/workflows/ci.yml", ".github/actions/install-sayt", ".github/scripts", ".mise.toml", "mise.lock", "saytw", "cue.mod", "harness", "tests/unit.ts", "tests/unit/select.js", "tests/unit/shadow.js", "tests/unit/shadow.json", "tests/unit/schema.cue"]

// The registry imports all namespaces eagerly. Include indirect modules as
// well as the cases and the files each suite's subprocesses open themselves.
_unit: ["tests", "*.js", "*.ts", "*.json", "vault/deno.lock"]
_engineShared: ["common", "gcp/engine", "identity", "bin"]
// Only independent plugin trees may change without rechecking the release.
// Before any release reads evolution/, bin/pronto-evolution or tests/unit/evolution_disk.js,
// remove the corresponding entry from independent or independentFiles below.
// The engine imports tests/unit/{select,shadow}.js, not the app templates in harness.
independent: ["ads", "alerts", "analytics", "android", "api", "assetlinks", "billing", "devflow", "docs", "errors", "evolution", "examples", "factory", "firebase", "flags", "fleet", "graph", "harness", "infra", "ios", "ir-md", "journeys", "machine", "migrations", "modular-design", "native", "perf", "probe", "prod-watch", "react-native", "release-notes", "runners", "skills", "status", "unity", "usage", "vault"]
// Exact files outside those trees that no release group reads.
// New siblings need review, even if they have the same prefix.
independentFiles: ["README.md", "bin/pronto-evolution", "bin/pronto-factory", "release-cron/typecheck_test.sh", for file in [
	"machine.cue", "machine.js", "impact.cue",
	"harness.js", "harness.cue", "harness_rehearsal.cue", "harness_select.cue", "harness_shadow.cue",
	"factory.js", "factory_attempts.cue", "factory_comparison.cue", "factory_controller.cue", "factory_controller.js",
	"evolution_disk.js", "android.cue", "android.js", "native.cue", "native.js", "daprheal.cue", "daprheal.js", "factory_evolution.cue", "factory_gateway.cue", "factory_ledger.cue", "factory_meter.cue", "factory_meter.js",
	"factory_meter_service.cue", "factory_publish.cue", "factory_registry.cue", "factory_run.cue",
	"factory_spike.cue", "factory_substrate.cue", "factory_vm.cue",
	"devflow.cue", "devflow.js", "devflow_alerts.cue", "devflow_alerts_workflow.cue",
	"devflow_buzz.cue", "devflow_buzz.js", "devflow_events.cue", "devflow_flags.cue",
	"devflow_flags.js", "devflow_inbox.cue", "devflow_mcp.cue", "devflow_notify.cue",
	"devflow_queue.cue", "devflow_release.cue", "devflow_route.cue", "devflow_stats.cue",
	"devflow_usage.cue", "devflow_whatif.cue", "devflow_why.cue", "devflow_workflow.cue",
] {"tests/unit/\(file)"}]
inputs: {
	packages: ["native", "android", "assetlinks", "ios", "firebase", "gcp", "common", "journeys", "perf", "analytics", "errors", "identity", "migrations", "devflow", "factory", "graph", "release-cron"]
	services: ["prod-watch", "status", "alerts", "common", "probe", "release-notes", "runners", "fleet"]
	infra: ["unity", "assetlinks", "infra", "examples/infra"]
	hung: ["release-cron"]
	engine: list.Concat([_engineShared, ["node/engine"]])
	// The plan supplies the engine files. All other unreviewed paths are shared.
	group: [".", ":!node/engine"]
	wrapper: ["machine", "bin/pronto-machine"]
	devflow: ["."] // workflow quotes also read documentation and skills
	machine: list.Concat([_unit, ["machine", "gcp/engine", "bin", "devflow/schema.cue"]])
	registries: list.Concat([_unit, ["node/host"]])
}
