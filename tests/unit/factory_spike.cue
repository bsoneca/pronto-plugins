// Phase 1 gVisor vs runc spike threshold evaluation and reporting (factory/spike/checks.cue, factory/spike/spike.js).
package unit

import sp "github.com/bsoneca/pronto-plugins/factory/spike"

_ten: [10, 10, 10, 10, 10, 10, 10, 10, 10, 10]
_tenPass: [14, 14, 14, 14, 14, 14, 14, 14, 14, 14]
_tenMid: [20, 20, 20, 20, 20, 20, 20, 20, 20, 20]
_tenBad: [30, 30, 30, 30, 30, 30, 30, 30, 30, 30]
_tenMemBase: [4, 4, 4, 4, 4, 4, 4, 4, 4, 4]
_tenMemPass: [4.8, 4.9, 5, 4.8, 4.9, 5, 4.8, 4.9, 5, 4.8]
_tenMemMid: [5.5, 5.5, 5.5, 5.5, 5.5, 5.5, 5.5, 5.5, 5.5, 5.5]
_tenMemOver: [8.5, 8.2, 8.1, 8.3, 8.4, 8.2, 8.1, 8.3, 8.2, 8.5]

cases: {
	"factory spike: the checks committed are the ones factory/spike/checks.cue exports": {suite: "factory", steps: [
		{call: "factoryrun.spikeChecksSame", args: [sp.checks], expect: true},
	]}
	"factory spike: median handles odd, even and empty inputs": {suite: "factory", steps: [
		{call: "factoryspike.median", args: [[9, 1, 5]], expect: 5},
		{call: "factoryspike.median", args: [[10, 2, 4, 8]], expect: 6},
		{call: "factoryspike.median", args: [[]], expect: null},
	]}
	"factory spike: ratio check passes <= passMax, falls back to runc between thresholds, rejects above rejectAbove and marks failed baseline incomplete": {suite: "factory", steps: [
		{call: "factoryspike.evaluateCheck", args: [sp.checks[0], {runscSeconds: _tenPass, runcSeconds: _ten}], holds: {verdict: "pass"}},
		{call: "factoryspike.evaluateCheck", args: [sp.checks[0], {runscSeconds: _tenMid, runcSeconds: _ten}], holds: {verdict: "fallback-runc"}},
		{call: "factoryspike.evaluateCheck", args: [sp.checks[0], {runscSeconds: _tenBad, runcSeconds: _ten}], holds: {verdict: "reject-gvisor"}},
		{call: "factoryspike.evaluateCheck", args: [sp.checks[0], {runscSeconds: [10, 10], runcSeconds: [10, 10]}], holds: {verdict: "incomplete"}, why: "fewer than 10 runs"},
		{call: "factoryspike.evaluateCheck", args: [sp.checks[0], {runscSeconds: _tenPass, runcSeconds: _ten, runcFailures: 1}], holds: {verdict: "incomplete"}, why: "runc baseline failed"},
		{call: "factoryspike.evaluateCheck", args: [sp.checks[0], {runscSeconds: _tenPass, runcSeconds: _ten, runscFailures: 1}], holds: {verdict: "reject-gvisor"}, why: "runsc failed while runc passed"},
	]}
	"factory spike: same-results requires 10 of 10 matches on passing baseline": {suite: "factory", steps: [
		{call: "factoryspike.evaluateCheck", args: [sp.checks[2], {total: 10, matches: 10, runcFailures: 0}], holds: {verdict: "pass"}},
		{call: "factoryspike.evaluateCheck", args: [sp.checks[2], {total: 10, matches: 9, runcFailures: 0}], holds: {verdict: "reject-gvisor"}},
		{call: "factoryspike.evaluateCheck", args: [sp.checks[2], {total: 10, matches: 10, runcFailures: 10}], holds: {verdict: "incomplete"}, why: "10 matching failures must not pass"},
	]}
	"factory spike: peak-memory requires 10 positive samples and rejects missing/zero memory": {suite: "factory", steps: [
		{call: "factoryspike.evaluateCheck", args: [sp.checks[3], {runscPeakGiB: _tenMemPass, runcPeakGiB: _tenMemBase}], holds: {verdict: "pass"}},
		{call: "factoryspike.evaluateCheck", args: [sp.checks[3], {runscPeakGiB: _tenMemMid, runcPeakGiB: _tenMemBase}], holds: {verdict: "fallback-runc"}},
		{call: "factoryspike.evaluateCheck", args: [sp.checks[3], {runscPeakGiB: _tenMemOver, runcPeakGiB: _tenMemBase}], holds: {verdict: "reject-gvisor"}},
		{call: "factoryspike.evaluateCheck", args: [sp.checks[3], {runscPeakGiB: [0], runcPeakGiB: [4]}], holds: {verdict: "incomplete"}, why: "missing or zero memory never passes"},
	]}
	"factory spike: 72h soak hang rejects Colima, not gVisor, and workload failures mark incomplete": {suite: "factory", steps: [
		{call: "factoryspike.evaluateCheck", args: [sp.checks[4], {hangs: 0, workloadFailures: 0, completedIterations: 100, completedHours: 72}], holds: {verdict: "pass"}},
		{call: "factoryspike.evaluateCheck", args: [sp.checks[4], {hangs: 0, workloadFailures: 5, completedIterations: 0, completedHours: 72}], holds: {verdict: "incomplete"}, why: "failed workloads never pass soak"},
		{call: "factoryspike.evaluateCheck", args: [sp.checks[4], {hangs: 1, completedHours: 14}], holds: {verdict: "reject-colima"}},
		{call: "factoryspike.evaluateCheck", args: [sp.checks[4], {hangs: 0, completedHours: 24}], holds: {verdict: "incomplete"}},
	]}
	"factory spike: privileges and network isolation require runsc measurement/control and reject leaks": {suite: "factory", steps: [
		{call: "factoryspike.evaluateCheck", args: [sp.checks[5], {runtime: "runsc", measured: true, addedCapabilities: 0, privileged: false, hostNetwork: false}], holds: {verdict: "pass"}},
		{call: "factoryspike.evaluateCheck", args: [sp.checks[5], {runtime: "runc", measured: true, addedCapabilities: 0, privileged: false, hostNetwork: false}], holds: {verdict: "incomplete"}, why: "runc result never counts as runsc proof"},
		{call: "factoryspike.evaluateCheck", args: [sp.checks[5], {measured: false, addedCapabilities: null, privileged: null, hostNetwork: null}], holds: {verdict: "incomplete"}},
		{call: "factoryspike.evaluateCheck", args: [sp.checks[5], {runtime: "runsc", measured: true, addedCapabilities: 1, privileged: false, hostNetwork: false}], holds: {verdict: "reject-gvisor"}},
		{call: "factoryspike.evaluateCheck", args: [sp.checks[6], {runtime: "runsc", controlOk: true, blocked: {"host-mac": true, "private-rfc1918": true, "metadata-169-254-169-254": true, "outside-dns": true}}], holds: {verdict: "pass"}},
		{call: "factoryspike.evaluateCheck", args: [sp.checks[6], {runtime: "runc", controlOk: true, blocked: {"host-mac": true, "private-rfc1918": true, "metadata-169-254-169-254": true, "outside-dns": true}}], holds: {verdict: "incomplete"}},
		{call: "factoryspike.evaluateCheck", args: [sp.checks[6], {runtime: "runsc", controlOk: false, blocked: {"host-mac": true, "private-rfc1918": true, "metadata-169-254-169-254": true, "outside-dns": true}}], holds: {verdict: "incomplete"}, why: "failed positive control invalidates network probe"},
		{call: "factoryspike.evaluateCheck", args: [sp.checks[6], {runtime: "runsc", controlOk: true, blocked: {"host-mac": true, "private-rfc1918": true, "metadata-169-254-169-254": false, "outside-dns": true}}], holds: {verdict: "reject-gvisor"}},
	]}
	"factory spike: overallVerdict prioritizes reject-colima > reject-gvisor > incomplete > fallback-runc > pass-gvisor": {suite: "factory", steps: [
		{call: "factoryspike.overallVerdict", args: [[{verdict: "pass"}, {verdict: "pass"}]], expect: "pass-gvisor"},
		{call: "factoryspike.overallVerdict", args: [[{verdict: "pass"}, {verdict: "fallback-runc"}]], expect: "fallback-runc"},
		{call: "factoryspike.overallVerdict", args: [[{verdict: "fallback-runc"}, {verdict: "reject-gvisor"}]], expect: "reject-gvisor"},
		{call: "factoryspike.overallVerdict", args: [[{verdict: "reject-gvisor"}, {verdict: "reject-colima"}]], expect: "reject-colima"},
		{call: "factoryspike.overallVerdict", args: [[{verdict: "pass"}, {verdict: "incomplete"}]], expect: "incomplete"},
	]}
}
