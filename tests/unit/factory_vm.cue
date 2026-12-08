// Phase 1 VM configuration, Colima start/YAML generation, foreign VM detection, macOS memory/swap parsing,
// and VM mount isolation checks (factory/config.cue, factory/vm.js). All paths and fixtures are invented.
package unit

import fy "github.com/bsoneca/pronto-plugins/factory"

cases: {
	"factory vm: the config committed is the one factory/config.cue exports": {suite: "factory", steps: [
		{call: "factoryrun.configSame", args: [fy.config], expect: true},
	]}
	"factory vm: dockerContextName maps default to colima and named profiles to colima-<name>": {suite: "factory", steps: [
		{call: "factoryvm.dockerContextName", args: ["factory"], expect: "colima-factory"},
		{call: "factoryvm.dockerContextName", args: ["android"], expect: "colima-android"},
		{call: "factoryvm.dockerContextName", args: ["default"], expect: "colima"},
	]}
	"factory vm: colimaStartArgs builds exact vz/aarch64/docker command with explicit read-only empty mount": {suite: "factory", steps: [
		{call: "factoryvm.colimaStartArgs", args: [fy.config.vm.factory, "/home/dev/.cache/pronto/factory/empty-mount"], expect: [
			"start", "--profile", "factory", "--vm-type", "vz", "--arch", "aarch64",
			"--cpu", "4", "--memory", "12", "--disk", "60", "--runtime", "docker",
			"--mount", "/home/dev/.cache/pronto/factory/empty-mount:r",
		]},
		{call: "factoryvm.colimaStartArgs", args: [fy.config.vm.factory, "/Users/dev"], throws: "refusing to mount a home directory"},
		{call: "factoryvm.colimaStartArgs", args: [fy.config.vm.factory, "/"], throws: "unsafe empty mount directory"},
	]}
	"factory vm: colimaConfigYaml registers runsc systrap under docker key and mounts only the empty dir read-only": {suite: "factory", steps: [
		{call: "factoryvm.colimaConfigYaml", args: [fy.config.vm.factory, "/home/dev/.cache/pronto/factory/empty-mount"]},
		{matches: "autoActivate: false"},
		{matches: "forwardAgent: false"},
		{matches: "hostAddresses: false"},
		{matches: "location: \"/home/dev/.cache/pronto/factory/empty-mount\"\\n    writable: false"},
		{matches: "provision:\\n  - mode: system"},
		{matches: "if command -v runsc >/dev/null 2>&1; then exit 0; fi"},
		{matches: "docker:\\n  runtimes:\\n    runsc:\\n      path: /usr/bin/runsc\\n      runtimeArgs:\\n        - --platform=systrap"},
	]}
	"factory vm: parseColimaList separates own factory profiles from foreign running VMs (JSON and tabular)": {suite: "factory", steps: [
		{call: "factoryvm.parseColimaList", args: [
			"{\"name\":\"default\",\"status\":\"Stopped\"}\n{\"name\":\"other-vm\",\"status\":\"Running\"}\n{\"name\":\"factory\",\"status\":\"Running\"}\n",
			["factory"],
		], holds: {ownRunning: ["factory"], foreignRunning: ["other-vm"]}},
		{call: "factoryvm.parseColimaList", args: [
			"PROFILE         STATUS     ARCH       CPUS    MEMORY    DISK      RUNTIME\ndefault         Stopped    aarch64    2       4GiB      40GiB     docker\nother-vm        Stopped    aarch64    2       4GiB      40GiB     docker\n",
			["factory"],
		], holds: {ownRunning: [], foreignRunning: []}},
		{call: "factoryvm.parseColimaList", args: [
			"PROFILE         STATUS     ARCH\ndefault         Running    aarch64\n",
			["factory"],
		], holds: {ownRunning: [], foreignRunning: ["default"]}},
	]}
	"factory vm: parseMacMemory reads kern.memorystatus_level and vm.swapusage across units": {suite: "factory", steps: [
		{call: "factoryvm.parseMacMemory", args: ["42\n", "total = 4096.00M  used = 1536.00M  free = 2560.00M  (encrypted)\n"]},
		{get: "freeMemFrac", near: {value: 0.42, within: 0.0001}},
		{call: "factoryvm.parseMacMemory", args: ["42\n", "total = 4096.00M  used = 1536.00M  free = 2560.00M  (encrypted)\n"]},
		{get: "swapGB", near: {value: 1.5, within: 0.0001}},
		{call: "factoryvm.parseMacMemory", args: ["12", "total = 10.00G  used = 8.50G  free = 1.50G"]},
		{get: "swapGB", near: {value: 8.5, within: 0.0001}},
		{call: "factoryvm.parseMacMemory", args: ["bad", "bad"], expect: {freeMemFrac: null, swapGB: null}},
	]}
	"factory vm: checkMountIsolation accepts only the read-only empty mount and flags any Mac host share": {suite: "factory", steps: [
		{call: "factoryvm.checkMountIsolation", args: [
			"/dev/vda1 / ext4 rw,relatime 0 0\nmount0 /home/dev/.cache/pronto/factory/empty-mount virtiofs ro,relatime 0 0\n",
			"/home/dev/.cache/pronto/factory/empty-mount",
		], expect: {isolated: true, violations: []}},
		{call: "factoryvm.checkMountIsolation", args: [
			"mount0 /Users/dev virtiofs rw,relatime 0 0\n",
			"/home/dev/.cache/pronto/factory/empty-mount",
		], holds: {isolated: false}},
		{call: "factoryvm.checkMountIsolation", args: [
			"mount0 /home/dev/.cache/pronto/factory/empty-mount virtiofs rw,relatime 0 0\n",
			"/home/dev/.cache/pronto/factory/empty-mount",
		], holds: {isolated: false}, why: "writable empty mount violates read-only requirement"},
	]}
	"factory vm: hasDockerRuntime checks registered runtimes JSON": {suite: "factory", steps: [
		{call: "factoryvm.hasDockerRuntime", args: ["{\"runc\":{\"path\":\"runc\"},\"runsc\":{\"path\":\"/usr/bin/runsc\"}}", "runsc"], expect: true},
		{call: "factoryvm.hasDockerRuntime", args: ["{\"runc\":{\"path\":\"runc\"}}", "runsc"], expect: false},
		{call: "factoryvm.hasDockerRuntime", args: ["not-json", "runsc"], expect: false},
	]}
}
