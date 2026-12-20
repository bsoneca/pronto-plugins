package unit

// pronto-flags' check before a push writes (flags/live.nu `mirror-check`, run first by `push`): the flagd Deployments of a mirror's
// namespace are read, and the push fails at once, writing nothing, unless one mounts the mirror's ConfigMap and reads the mirror's key
// from the mount. Without it a push wrote the bucket, applied the ConfigMap, waited syncSec for a flagd that could never read it
// and rolled itself back (PRONTO-2258: the release that carried the mount was never served). tests/unit/flags_mirror.js runs the real
// check in nu on stand-ins of ssh and kubectl that answer the read with the Deployments each case describes and record what they
// were sent: `reads` is the Deployment reads, `writes` the `apply`s, so a refused push shows none.

cases: "a flagd with no volume for the mirror's ConfigMap fails the push at once, writing nothing": {
	suite: "flags"
	steps: [
		{call: "flagsmirror.check", args: [{deployments: [{configMap: null}]}], holds: {ok: false, reads: 1, writes: 0}, why: "the live Deployment has no volume mounting aprende-flags, as when the release carrying the mirror was never served"},
		{get: "err", matches: "flags: release carrying the mirror not served: no flagd Deployment in aprende mounts the ConfigMap aprende-flags"},
	]
}

cases: "a mount whose flagd sources do not read it fails the same way": {
	suite: "flags"
	steps: [
		{call: "flagsmirror.check", args: [{deployments: [{sources: ["/etc/baked/flags.json"]}]}], holds: {ok: false, reads: 1, writes: 0}, why: "the ConfigMap is mounted at /etc/flags-live, but flagd reads a file baked into its image"},
		{get: "err", matches: "release carrying the mirror not served"},
		{call: "flagsmirror.check", args: [{deployments: [{sources: null}]}], holds: {ok: false, writes: 0}, why: "a flagd told no source at all reads nothing from the mount"},
		{get: "err", matches: "release carrying the mirror not served"},
		{call: "flagsmirror.check", args: [{deployments: [{sources: ["/etc/flags-live/other.json"]}]}], holds: {ok: false, writes: 0}, why: "the mount is read, but not the key the push writes"},
		{get: "err", matches: "release carrying the mirror not served"},
	]
}

cases: "a Deployment that mounts another ConfigMap, or no flagd in the namespace, fails too": {
	suite: "flags"
	steps: [
		{call: "flagsmirror.check", args: [{deployments: [{configMap: "other-flags"}]}], holds: {ok: false, writes: 0}, why: "flagd reads a mount, of a ConfigMap the push does not write"},
		{get: "err", matches: "release carrying the mirror not served"},
		{call: "flagsmirror.check", args: [{deployments: []}], holds: {ok: false, reads: 1, writes: 0}},
		{get: "err", matches: "release carrying the mirror not served"},
	]
}

cases: "a flagd that mounts the ConfigMap and reads its key lets the push go on, having only read": {
	suite: "flags"
	steps: [
		{call: "flagsmirror.check", args: [{deployments: [{}]}], holds: {ok: true, err: "", reads: 1, writes: 0, via: "ssh"}, why: "everything in place: no error, and the check wrote nothing itself"},
		{call: "flagsmirror.check", args: [{deployments: [{name: "aprende-flagd-old", configMap: null}, {}]}], holds: {ok: true, writes: 0}, why: "one serving flagd is enough, whatever else runs in the namespace"},
	]
}

cases: "the sources may be given as flagd's --sources argument, and the mount as the file alone": {
	suite: "flags"
	steps: [
		{call: "flagsmirror.check", args: [{deployments: [{via: "args"}]}], holds: {ok: true, writes: 0}},
		{call: "flagsmirror.check", args: [{deployments: [{mountPath: "/etc/flags-live/flags.json", subPath: "flags.json"}]}], holds: {ok: true, writes: 0}, why: "a subPath mount puts the key itself at mountPath"},
	]
}

cases: "the key is the mirror's: a flagd that reads flags.json does not serve a mirror that writes live.json": {
	suite: "flags"
	steps: [
		{call: "flagsmirror.check", args: [{mirror: {key: "live.json"}, deployments: [{}]}], holds: {ok: false, writes: 0}},
		{get: "err", matches: "reads live.json from it"},
		{call: "flagsmirror.check", args: [{mirror: {key: "live.json"}, deployments: [{sources: ["/etc/flags-live/live.json"]}]}], holds: {ok: true, writes: 0}},
	]
}

cases: "a kubeconfig mirror is read through kubectl on its identity, and refused the same way": {
	suite: "flags"
	steps: [
		{call: "flagsmirror.check", args: [{kubeconfig: true, mirror: {required: true}, deployments: [{configMap: null}]}], holds: {ok: false, reads: 1, writes: 0, via: "kubectl"}, why: "no flip waits on a kubeconfig mirror (the site's /ofrep/ is asked), so only a required one refuses"},
		{get: "err", matches: "release carrying the mirror not served"},
		{call: "flagsmirror.check", args: [{kubeconfig: true, mirror: {required: true}, deployments: [{}]}], holds: {ok: true, reads: 1, writes: 0, via: "kubectl"}},
		{call: "flagsmirror.check", args: [{kubeconfig: true, deployments: [{configMap: null}]}], holds: {ok: true, unserved: true, writes: 0}, why: "an optional kubeconfig mirror that is not served only warns"},
	]
}

cases: "only the mirror the push waits on, or a required one, refuses: another optional mirror that is not served warns": {
	suite: "flags"
	steps: [
		{call: "flagsmirror.check", args: [{others: [{}]}], holds: {ok: true, unserved: true, reads: 2, writes: 0}, why: "the first ssh mirror is served; a second optional one (a staging node) is not, and must not block the push"},
		{call: "flagsmirror.check", args: [{others: [{required: true}]}], holds: {ok: false, writes: 0}, why: "the same mirror, required: the push depends on it"},
		{get: "err", matches: "mounts the ConfigMap stg-flags"},
		{call: "flagsmirror.check", args: [{deployments: [{configMap: "stg-flags"}], others: [{}]}], holds: {ok: false, writes: 0}, why: "the first ssh mirror is the one await-live asks: when it is not served the push refuses, whatever follows"},
		{get: "err", matches: "mounts the ConfigMap aprende-flags"},
	]
}

cases: "a namespace that cannot be read warns where the mirror is optional, and fails where it is required": {
	suite: "flags"
	steps: [
		{call: "flagsmirror.check", args: [{unreadable: true}], holds: {ok: true, warned: true, writes: 0}, why: "an optional mirror (a staging node) whose failure only warns, warns here too"},
		{call: "flagsmirror.check", args: [{unreadable: true, mirror: {required: true}}], holds: {ok: false, writes: 0}},
		{get: "err", matches: "could not be read: forbidden; nothing was written"},
	]
}
