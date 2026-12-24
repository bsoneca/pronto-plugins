package releasecron

import (
	"encoding/json"
	"strings"
)

_t: #Host & {package: "myapp"}

// An opt-in writes the driver, its rules and the schema, and seeds the app's own release_cron.cue.
written: [for p, f in _t.files if !f.seed {p}] & ["release-cron/release-cron.ts", "release-cron/cron.js", "release-cron/causes.js", "release_cron_plugin.cue"]
seeded: [for p, f in _t.files if f.seed {p}] & ["release_cron.cue"]

// The schema and the opt-in join the app's package, and the schema holds releaseCron to #Cron.
inPackage:   strings.Contains(_t.files["release_cron_plugin.cue"].text, "\npackage myapp\n") & true
heldToCron:  strings.Contains(_t.files["release_cron_plugin.cue"].text, "\nreleaseCron: #Cron\n") & true
seedPackage: strings.HasPrefix(_t.files["release_cron.cue"].text, "package myapp\n") & true

// The defaults: an hour after a release, a wake every ten minutes.
_defaults: #Cron & {watch: ["x"], probes: {}}
defaults: {gap: _defaults.gap, poll: _defaults.poll, ready: _defaults.ready, holder: _defaults.holder} & {gap: 60, poll: 10, ready: [], holder: "verify@local"}

// An app may shorten the gap, widen the wake.
_own: #Cron & {gap: 30, poll: 5, watch: ["x"], probes: {}}
own: {gap: _own.gap, poll: _own.poll} & {gap: 30, poll: 5}


// An app may name its slot holder and the services besides its own that must be ready.
_holder2: #Cron & {watch: ["x"], probes: {}, ready: ["a-render"], holder: "./saytw integrate@local"}
holderApp: {ready: _holder2.ready, holder: _holder2.holder} & {ready: ["a-render"], holder: "./saytw integrate@local"}

// A failed run is bisected by this check, and nobody is told unless the app names who (notify).
bisectDefaults: _defaults.bisect & {command: "./saytw integrate@local"}
notifyDefault: _defaults.notify & {kind: "none"}
// A lead still set in bisect is a claude-session's, with the notes folder's default; the schema holds no lead of its own.
_lead: #Cron & {watch: ["x"], probes: {}, bisect: lead: "local_a"}
legacyLead: _lead.notify & {kind: "claude-session", lead: "local_a", notes: "Library/Application Support/Claude/side-session-notes"}
_notes: #Cron & {watch: ["x"], probes: {}, bisect: {lead: "local_a", notes: "n"}}
legacyNotes: _notes.notify.notes & "n"
// A notify of its own: a claude-session names its lead, a github-comment nothing more.
_session: #Cron & {watch: ["x"], probes: {}, notify: {kind: "claude-session", lead: "L"}}
session: _session.notify & {kind: "claude-session", lead: "L", notes: "Library/Application Support/Claude/side-session-notes"}
_comment: #Cron & {watch: ["x"], probes: {}, notify: kind: "github-comment"}
comment: _comment.notify & {kind: "github-comment"}
// The notify is bound first: cue 0.18 does not finish evaluating `(#Cron & {...}).notify.lead` in the comprehension's own condition (it never ends, in gigabytes).
_noLead: (#Cron & {watch: ["x"], probes: {}, notify: kind: "claude-session"}).notify
// `json.Marshal` fails on a required field that is not set and succeeds if it is only optional or a string, so noLead stops being a refusal when `lead!` is loosened (as devflow/workflow_notify.cue's noDedup).
noLead: (json.Marshal(_noLead) == _|_) & true
_okLead: (#Cron & {watch: ["x"], probes: {}, notify: {kind: "claude-session", lead: "L"}}).notify
okLead: (json.Marshal(_okLead) == _|_) & false

// With no target the release is Cloud Run's; a target that names no kind is a command's (Bonk Chess's, Book a time's), and
// one that names `kind: "command"` is the same.
noTarget: _defaults.target & {kind: "cloud-run"}
_old: #Cron & {watch: ["x"], probes: {}, target: {release: ["./r.sh"], serving: ["./s.sh"], origin: "https://x.example"}}
oldTarget: _old.target & {kind: "command", release: ["./r.sh"]}
_kind: #Cron & {watch: ["x"], probes: {}, target: {kind: "command", release: ["./r.sh"], serving: ["./s.sh"], origin: "https://x.example"}}
kindTarget: _kind.target & {kind: "command"}
// The ssh-255 rescue is off unless the target says its serving ref is written after the release (PRONTO-758).
rescueOff: _kind.target.servingAfterRelease & false
_after: #Cron & {watch: ["x"], probes: {}, target: {release: ["./r.sh"], serving: ["./s.sh"], origin: "https://x.example", servingAfterRelease: true}}
rescueOn: _after.target.servingAfterRelease & true
// A cloud-run target has nothing of a command's.
cloudWithRelease: [if (#Cron & {watch: ["x"], probes: {}, target: {kind: "cloud-run", release: ["r"]}}) == _|_ {"refused"}, "accepted"][0] & "refused"

// The rehearsal is verify@local in a slot, its holder the top-level holder's default; the top-level holder still works.
rehearsalDefault: _defaults.rehearsal & {command: ["./saytw", "verify@local"], slot: true, holder: "verify@local"}
rehearsalOfHolder: _holder2.rehearsal & {holder: "./saytw integrate@local"}
_none: #Cron & {watch: ["x"], probes: {}, rehearsal: {command: null, slot: false, holder: "h"}}
rehearsalNone: _none.rehearsal & {command: null, slot: false, holder: "h"}
_cmd: #Cron & {watch: ["x"], probes: {}, rehearsal: command: ["./check.sh", "fast"]}
rehearsalCommand: _cmd.rehearsal & {command: ["./check.sh", "fast"], slot: true}

// The scheduler is launchd's unless the app names systemd or actions; a hook runs on `released`.
schedulerDefault: _defaults.scheduler & {kind: "launchd"}
_systemd: #Cron & {watch: ["x"], probes: {}, scheduler: kind: "systemd"}
schedulerSystemd: _systemd.scheduler & {kind: "systemd"}
_actions: #Cron & {watch: ["x"], probes: {}, scheduler: kind: "actions"}
schedulerActions: _actions.scheduler & {kind: "actions"}
hooksDefault: _defaults.hooks & []
_hook: #Cron & {watch: ["x"], probes: {}, hooks: [{on: "released", command: ["deno", "run", "hook.ts"]}]}
hook: _hook.hooks[0].command & ["deno", "run", "hook.ts"]
// The command that records the served release's flags (pronto-flags `released`) is none unless the app names it.
flagsReleasedDefault: _defaults.flagsReleased & null
_flagsReleased: #Cron & {watch: ["x"], probes: {}, flagsReleased: ["pronto-flags", "released"]}
flagsReleasedNamed: _flagsReleased.flagsReleased & ["pronto-flags", "released"]
noFlagsCommand: [if (#Cron & {watch: ["x"], probes: {}, flagsReleased: []}) == _|_ {"refused"}, "accepted"][0] & "refused"
noEvent: [if (#Cron & {watch: ["x"], probes: {}, hooks: [{on: "never", command: ["x"]}]}) == _|_ {"refused"}, "accepted"][0] & "refused"

// An app off Cloud Run names a target: the commands that release and read what serves, and the https address the probes ask.
_aprende: #Cron & {watch: ["x"], probes: {}, target: {release: ["./release.sh"], serving: ["./serving.sh", "prod"], origin: "https://aprende.example"}}
target: {release: _aprende.target.release, origin: _aprende.target.origin} & {release: ["./release.sh"], origin: "https://aprende.example"}
// A target whose origin is not https is refused.
noHttp: [if (#Cron & {watch: ["x"], probes: {}, target: {release: ["r"], serving: ["s"], origin: "http://x"}}) == _|_ {"refused"}, "accepted"][0] & "refused"

// The whole of an old app's releaseCron, as `cue export -e releaseCron` hands it to the driver: its target without a kind a
// command, its top-level holder the rehearsal's, its bisect.lead a claude-session's, the rest the defaults.
_legacy: #Cron & {
	watch: ["x"], probes: {}, holder: "./saytw integrate@local"
	target: {release: ["./r.sh"], serving: ["./s.sh"], origin: "https://x.example"}
	bisect: lead: "local_a"
}
legacyExport: {
	target:    _legacy.target
	rehearsal: _legacy.rehearsal
	notify:    _legacy.notify
	hooks:     _legacy.hooks
	scheduler: _legacy.scheduler
} & {
	target: {kind: "command", release: ["./r.sh"], serving: ["./s.sh"], origin: "https://x.example"}
	rehearsal: {command: ["./saytw", "verify@local"], slot: true, holder: "./saytw integrate@local"}
	notify: {kind: "claude-session", lead: "local_a", notes: "Library/Application Support/Claude/side-session-notes"}
	hooks: []
	scheduler: kind: "launchd"
}
// The rehearsal's own holder wins over the top-level one.
_both: #Cron & {watch: ["x"], probes: {}, holder: "a", rehearsal: holder: "b"}
rehearsalHolderWins: _both.rehearsal.holder & "b"

// The driver and its rules are written verbatim (PRONTO-202): an app's copy is the plugin's file byte for byte,
// so a plain diff against release-cron/ finds a change made in the app instead of here.
verbatim: (_t.files["release-cron/release-cron.ts"].text == _driver && _t.files["release-cron/cron.js"].text == _rules) & true

// An ssh in a target's command carries ServerAliveInterval, in the release, the serving, and each of the preview's.
_aliveOpts: "-o ServerAliveInterval=30 -o ServerAliveCountMax=6"
_aliveCron: #Cron & {watch: ["x"], probes: {}, target: {
	release: ["sh", "-c", "ssh \(_aliveOpts) h './r.sh'"]
	serving: ["ssh", "-o", "ServerAliveInterval=30", "h", "git rev-parse HEAD"]
	origin:  "https://x.example"
	preview: {up: ["sh", "-c", "ssh \(_aliveOpts) h up"], reach: ["sh", "-c", "ssh -L 1:1:1 \(_aliveOpts) h"], down: ["sh", "-c", "ssh \(_aliveOpts) h down"]}
}}
sshAliveAccepted: _aliveCron.target._alive & [true, true, true, true, true]
// The pre-release check is held to it too (PRONTO-933): an ssh without ServerAliveInterval could wait for ever, and the check has no time limit.
_aliveOk: #Cron & {watch: ["x"], probes: {}, target: {release: ["./r.sh"], serving: ["./s.sh"], origin: "https://x.example", preRelease: ["sh", "-c", "ssh \(_aliveOpts) h check"]}}
preReleaseAliveAccepted: _aliveOk.target._alive & [true, true, true]
preReleaseNoAliveRefused: [if (#Cron & {watch: ["x"], probes: {}, target: {release: ["./r.sh"], serving: ["./s.sh"], origin: "https://x.example", preRelease: ["sh", "-c", "ssh h check"]}}) == _|_ {"refused"}, "accepted"][0] & "refused"
// A preview against a long-lived https origin (PRONTO-740): no `reach`, the probes go straight to it.
_prevT: {release: ["./r.sh"], serving: ["./s.sh"], origin: "https://x.example"}
_httpsPreview: #Cron & {watch: ["x"], probes: {}, target: _prevT & {preview: {up: ["./u.sh"], down: ["./d.sh"], origin: "https://rc.bonkchess.com"}}}
httpsNoReachAccepted: _httpsPreview.target.preview.origin & "https://rc.bonkchess.com"
_httpsPort: #Cron & {watch: ["x"], probes: {}, target: _prevT & {preview: {up: ["./u.sh"], down: ["./d.sh"], origin: "https://rc.example:8443"}}}
httpsPortAccepted: _httpsPort.target.preview.origin & "https://rc.example:8443"
httpsPathRefused: [if (#Cron & {watch: ["x"], probes: {}, target: _prevT & {preview: {up: ["./u.sh"], down: ["./d.sh"], origin: "https://rc.example/app"}}}) == _|_ {"refused"}, "accepted"][0] & "refused"
httpsSlashRefused: [if (#Cron & {watch: ["x"], probes: {}, target: _prevT & {preview: {up: ["./u.sh"], down: ["./d.sh"], origin: "https://rc.example/"}}}) == _|_ {"refused"}, "accepted"][0] & "refused"
httpsQueryRefused: [if (#Cron & {watch: ["x"], probes: {}, target: _prevT & {preview: {up: ["./u.sh"], down: ["./d.sh"], origin: "https://rc.example?x=1"}}}) == _|_ {"refused"}, "accepted"][0] & "refused"
httpsFragmentRefused: [if (#Cron & {watch: ["x"], probes: {}, target: _prevT & {preview: {up: ["./u.sh"], down: ["./d.sh"], origin: "https://rc.example#x"}}}) == _|_ {"refused"}, "accepted"][0] & "refused"
httpsUserinfoRefused: [if (#Cron & {watch: ["x"], probes: {}, target: _prevT & {preview: {up: ["./u.sh"], down: ["./d.sh"], origin: "https://u:p@rc.example"}}}) == _|_ {"refused"}, "accepted"][0] & "refused"
localhostNoReachRefused: [if (#Cron & {watch: ["x"], probes: {}, target: _prevT & {preview: {up: ["./u.sh"], down: ["./d.sh"], origin: "http://localhost:18080"}}}) == _|_ {"refused"}, "accepted"][0] & "refused"
defaultOriginNoReachRefused: [if (#Cron & {watch: ["x"], probes: {}, target: _prevT & {preview: {up: ["./u.sh"], down: ["./d.sh"]}}}) == _|_ {"refused"}, "accepted"][0] & "refused"
remoteHttpRefused: [if (#Cron & {watch: ["x"], probes: {}, target: _prevT & {preview: {up: ["./u.sh"], down: ["./d.sh"], reach: ["./f.sh"], origin: "http://rc.example"}}}) == _|_ {"refused"}, "accepted"][0] & "refused"
httpsUpperSchemeRefused: [if (#Cron & {watch: ["x"], probes: {}, target: _prevT & {preview: {up: ["./u.sh"], down: ["./d.sh"], origin: "HTTPS://rc.example"}}}) == _|_ {"refused"}, "accepted"][0] & "refused"
httpsBareRefused: [if (#Cron & {watch: ["x"], probes: {}, target: _prevT & {preview: {up: ["./u.sh"], down: ["./d.sh"], origin: "https://"}}}) == _|_ {"refused"}, "accepted"][0] & "refused"
httpsSpaceRefused: [if (#Cron & {watch: ["x"], probes: {}, target: _prevT & {preview: {up: ["./u.sh"], down: ["./d.sh"], origin: "https://rc .example"}}}) == _|_ {"refused"}, "accepted"][0] & "refused"
httpsPercentRefused: [if (#Cron & {watch: ["x"], probes: {}, target: _prevT & {preview: {up: ["./u.sh"], down: ["./d.sh"], origin: "https://rc%2eexample"}}}) == _|_ {"refused"}, "accepted"][0] & "refused"
httpsIpv6Refused: [if (#Cron & {watch: ["x"], probes: {}, target: _prevT & {preview: {up: ["./u.sh"], down: ["./d.sh"], origin: "https://[2001:db8::1]"}}}) == _|_ {"refused"}, "accepted"][0] & "refused"
httpsEmptyPortRefused: [if (#Cron & {watch: ["x"], probes: {}, target: _prevT & {preview: {up: ["./u.sh"], down: ["./d.sh"], origin: "https://rc.example:"}}}) == _|_ {"refused"}, "accepted"][0] & "refused"
httpsEmptyLabelRefused: [if (#Cron & {watch: ["x"], probes: {}, target: _prevT & {preview: {up: ["./u.sh"], down: ["./d.sh"], origin: "https://rc..example"}}}) == _|_ {"refused"}, "accepted"][0] & "refused"
httpsPortTooLongRefused: [if (#Cron & {watch: ["x"], probes: {}, target: _prevT & {preview: {up: ["./u.sh"], down: ["./d.sh"], origin: "https://rc.example:123456"}}}) == _|_ {"refused"}, "accepted"][0] & "refused"
httpsLocalhostRefused: [if (#Cron & {watch: ["x"], probes: {}, target: _prevT & {preview: {up: ["./u.sh"], down: ["./d.sh"], origin: "https://localhost"}}}) == _|_ {"refused"}, "accepted"][0] & "refused"
httpsLocalhostPortRefused: [if (#Cron & {watch: ["x"], probes: {}, target: _prevT & {preview: {up: ["./u.sh"], down: ["./d.sh"], origin: "https://localhost:8443"}}}) == _|_ {"refused"}, "accepted"][0] & "refused"
httpsLocalhostUpperRefused: [if (#Cron & {watch: ["x"], probes: {}, target: _prevT & {preview: {up: ["./u.sh"], down: ["./d.sh"], origin: "https://LocalHost"}}}) == _|_ {"refused"}, "accepted"][0] & "refused"
httpsSubLocalhostRefused: [if (#Cron & {watch: ["x"], probes: {}, target: _prevT & {preview: {up: ["./u.sh"], down: ["./d.sh"], origin: "https://a.localhost"}}}) == _|_ {"refused"}, "accepted"][0] & "refused"
httpsLoopbackRefused: [if (#Cron & {watch: ["x"], probes: {}, target: _prevT & {preview: {up: ["./u.sh"], down: ["./d.sh"], origin: "https://127.0.0.1:8443"}}}) == _|_ {"refused"}, "accepted"][0] & "refused"
httpsLoopbackRangeRefused: [if (#Cron & {watch: ["x"], probes: {}, target: _prevT & {preview: {up: ["./u.sh"], down: ["./d.sh"], origin: "https://127.1.2.3"}}}) == _|_ {"refused"}, "accepted"][0] & "refused"
httpsIpv6LoopbackRefused: [if (#Cron & {watch: ["x"], probes: {}, target: _prevT & {preview: {up: ["./u.sh"], down: ["./d.sh"], origin: "https://[::1]"}}}) == _|_ {"refused"}, "accepted"][0] & "refused"
_httpsLocalhostReach: #Cron & {watch: ["x"], probes: {}, target: _prevT & {preview: {up: ["./u.sh"], down: ["./d.sh"], reach: ["./f.sh"], origin: "http://localhost:18081"}}}
httpsLikeNamesAccepted: [for o in ["https://localhost.example", "https://notlocalhost.example", "https://1270.example", "https://a-b.c-d.example:65535"] {(#Cron & {watch: ["x"], probes: {}, target: _prevT & {preview: {up: ["./u.sh"], down: ["./d.sh"], origin: o}}}).target.preview.origin}] & ["https://localhost.example", "https://notlocalhost.example", "https://1270.example", "https://a-b.c-d.example:65535"]
_localReach: #Cron & {watch: ["x"], probes: {}, target: _prevT & {preview: {up: ["./u.sh"], down: ["./d.sh"], reach: ["./f.sh"]}}}
localhostReachDefault: _localReach.target.preview.origin & "http://localhost:18080"
// A command with no ssh needs nothing.
_noSsh: #Cron & {watch: ["x"], probes: {}, target: {release: ["./r.sh"], serving: ["./s.sh"], origin: "https://x.example"}}
noSshAccepted: _noSsh.target._alive & [true, true]
// A release, a serving, or any of the preview's that ssh without it is refused.
sshReleaseBare: [if (#Cron & {watch: ["x"], probes: {}, target: {release: ["sh", "-c", "ssh h r"], serving: ["./s.sh"], origin: "https://x.example"}}) == _|_ {"refused"}, "accepted"][0] & "refused"
sshServingBare: [if (#Cron & {watch: ["x"], probes: {}, target: {release: ["./r.sh"], serving: ["ssh", "h", "x"], origin: "https://x.example"}}) == _|_ {"refused"}, "accepted"][0] & "refused"
sshPreviewBare: [if (#Cron & {watch: ["x"], probes: {}, target: {release: ["./r.sh"], serving: ["./s.sh"], origin: "https://x.example", preview: {up: ["./u.sh"], reach: ["sh", "-c", "ssh -A -L 1:1:1 h"], down: ["./d.sh"]}}}) == _|_ {"refused"}, "accepted"][0] & "refused"

// The android step is none by default, and a declared one names its command.
noAndroid: [if _defaults.android == _|_ {"none"}, "some"][0] & "none"
_android: #Cron & {watch: ["x"], probes: {}, android: command: ["sh", "-c", "./saytw integrate@android"]}
androidDeclared: _android.android.command & ["sh", "-c", "./saytw integrate@android"]

// The step names runs.jsonl carries are written once, here, and never change under an app: the combined step is "rehearse+preview".
stepNames: _defaults.steps & {prepare: "prepare", slot: "slot", rehearse: "rehearse", android: "android", preview: "preview", beside: "rehearse+preview", preRelease: "pre-release", release: "release", confirm: "confirm", error: "error"}
errorStep: _defaults.steps.error & "error"
besideStep: _defaults.steps.beside & "rehearse+preview"
noRenamedStep: [if (#Cron & {watch: ["x"], probes: {}, steps: beside: "both"}) == _|_ {"refused"}, "accepted"][0] & "refused"

// The phrases a run's `why` carries are written once, here, and never change under an app: runs.jsonl and its readers carry them.
causeNames: _defaults.causes & {noVerdict: "the rehearsal gave no verdict", rehearsalFailed: "the rehearsal failed", rehearsalStopped: "the rehearsal was stopped", previewFailed: "the release preview failed", previewStopped: "the preview was stopped", previewNotStarted: "the preview could not be started", endedBeforeSlot: "ended before its slot", signal: "stopped by a signal", treeMoved: "the run's tree moved", androidFailed: "the android step failed", preReleaseRefused: "the pre-release check refused", hung: "the rehearsal outran its ceiling"}
// The rehearsal's ceiling is optional (unset: none) and is 10 minutes at the least.
noCeiling: (#Cron & {watch: ["x"], probes: {}}).rehearsal.ceiling == _|_
ceilingTen: (#Cron & {watch: ["x"], probes: {}, rehearsal: ceiling: 10}).rehearsal.ceiling & 10
ceilingBig: (#Cron & {watch: ["x"], probes: {}, rehearsal: ceiling: 160.5}).rehearsal.ceiling & 160.5
noCeilingUnderTen: [if (#Cron & {watch: ["x"], probes: {}, rehearsal: ceiling: 9.9}) == _|_ {"refused"}, "accepted"][0] & "refused"
noCeilingZero: [if (#Cron & {watch: ["x"], probes: {}, rehearsal: ceiling: 0}) == _|_ {"refused"}, "accepted"][0] & "refused"
noRenamedCause: [if (#Cron & {watch: ["x"], probes: {}, causes: noVerdict: "no verdict"}) == _|_ {"refused"}, "accepted"][0] & "refused"
noNewCause: [if (#Cron & {watch: ["x"], probes: {}, causes: other: "x"}) == _|_ {"refused"}, "accepted"][0] & "refused"
// causes.js, which cron.js and release-cron.ts import, holds releaseCron.causes, releaseCron.outcomes and the defaults of releaseCron.stop, emitted from the schema: the committed file is that text, and an app's copy too.
causesModule: (_causesFile == _causesJS && _t.files["release-cron/causes.js"].text == _causesJS) & true
// The outcome names are fixed (records on disk carry them) and closed like the causes.
outcomeNames: _defaults.outcomes & {released: "released", failed: "failed", skipped: "skipped", dry: "dry", bisect: "bisect", stopped: "stopped"}
noNewOutcome: [if (#Cron & {watch: ["x"], probes: {}, outcomes: other: "x"}) == _|_ {"refused"}, "accepted"][0] & "refused"

// A target may name a check to run right before the release (PRONTO-933); one without it is as before, and an empty command is refused.
_preT: #Cron & {watch: ["x"], probes: {}, target: {release: ["./r.sh"], serving: ["./s.sh"], origin: "https://x.example"}}
preReleaseNone: (_preT.target.preRelease == _|_) & true
preReleaseSet:  (#Cron & {watch: ["x"], probes: {}, target: {release: ["./r.sh"], serving: ["./s.sh"], origin: "https://x.example", preRelease: ["sh", "-c", "check"]}}).target.preRelease & ["sh", "-c", "check"]
preReleaseEmptyRefused: [if (#Cron & {watch: ["x"], probes: {}, target: {release: ["./r.sh"], serving: ["./s.sh"], origin: "https://x.example", preRelease: []}}) == _|_ {"refused"}, "accepted"][0] & "refused"

// The stop's limits are written once (PRONTO-1182): the defaults are today's 60, 300 and 600 s; the exit timeout is derived from the grace, the teardown and the margin.
_stopDefault: #Cron & {watch: ["x"], probes: {}}
stopDefaults: _stopDefault.stop & {grace: 60, teardown: 300, margin: 240, exitTimeout: 600}
_stopOwn: #Cron & {watch: ["x"], probes: {}, stop: {grace: 30, teardown: 100, margin: 120}}
stopDerived: _stopOwn.stop.exitTimeout & 250
// An exit timeout shorter than the sum, or any other than the derived one, is refused.
stopShortRefused: [if (#Cron & {watch: ["x"], probes: {}, stop: exitTimeout: 400}) == _|_ {"refused"}, "accepted"][0] & "refused"
stopLongerRefused: [if (#Cron & {watch: ["x"], probes: {}, stop: {grace: 30, teardown: 100, margin: 120, exitTimeout: 251}}) == _|_ {"refused"}, "accepted"][0] & "refused"
stopZeroGraceRefused: [if (#Cron & {watch: ["x"], probes: {}, stop: grace: 0}) == _|_ {"refused"}, "accepted"][0] & "refused"
stopMarginLeastRefused: [if (#Cron & {watch: ["x"], probes: {}, stop: margin: 119}) == _|_ {"refused"}, "accepted"][0] & "refused"
stopMarginLeastAccepted: (#Cron & {watch: ["x"], probes: {}, stop: margin: 120}).stop.exitTimeout & 480
