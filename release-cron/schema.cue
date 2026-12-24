// What release-cron (README.md) reads besides an app's release.cue: the app's opt-in, its
// schedule, each step's limit and what production must answer. Written once here and in the app's
// releaseCron, never in the script. bin/pronto-release-cron writes it into the app's own package
// (release_cron_plugin.cue), where the app's release_cron.cue gives releaseCron its values.
@experiment(aliasv2)

package releasecron

import "strings"

releaseCron: #Cron

#Cron: {
	// Minutes to wait after a run that released (or failed) before the next starts: release, wait,
	// release again. A run that skipped waits only for the next wake.
	gap: *60 | (number & >=0)
	// Minutes between the scheduler's wakes (launchd's StartInterval, the systemd timer's OnUnitActiveSec): each
	// wake starts a run once the gap is over.
	poll: *10 | (int & >=1)
	// What a stop is given, in seconds, written once: the grace a child the driver stops gets before KILL (`grace`: on a signal, every child's, the
	// rehearsal's too), the rehearsal's grace when the driver itself stops it (`teardown`: the ceiling, a failed preview or a failed log; on a signal it only
	// extends how long the driver waits), and the scheduler's wait before it KILLs the driver after its TERM (`exitTimeout`: launchd's ExitTimeOut, the
	// systemd unit's TimeoutStopSec), which is derived, never set: grace and teardown run one after the other, and `margin` is the room round them for the
	// keyless wrapper's stop (60 s, before the grace clock starts) and the end of the run (an allowance of 60 s, not a limit: nothing enforces it), so it is 120 at the least. A preview's `up` and `down` have no limit of their own, so a stop that comes
	// while one runs can pass `exitTimeout`: the scheduler KILLs the driver, its record (`<state>/lock.preview`) stays, and the next run stops on it.
	stop: {
		grace:       *60 | (int & >=1)
		teardown:    *300 | (int & >=1)
		margin:      *240 | (int & >=120)
		exitTimeout: int & grace+teardown+margin
	}
	// What wakes the run: `launchd` (a LaunchAgent on a Mac, today's), `systemd` (a user timer and service on
	// Linux) or `actions` (nothing is installed: the app's workflow runs `release-cron.ts <app> run` itself).
	scheduler: *#Launchd | #Systemd | #Actions
	// The paths whose change since the last run that released makes a release, relative to the
	// repository; the app's own folder when not named. Nothing changed: the run skips.
	watch: [...string]
	// Where the app is released. `cloud-run` (the default, no target named): release.cue's GCP, `./saytw release@gcp`
	// and Cloud Run's traffic. `command`: an app released elsewhere (aprende, on Cloudflare Pages, with no release.cue;
	// Bonk Chess, on a k3s node): the command that releases the checked-out tree and the one that prints the
	// commit production serves, both run in the app's folder, and the address the probes ask. A target that names no
	// `kind` is a command's.
	target: *#CloudRun | #Command
	// What the rehearsal is, run before the release on the tree it releases. `command` is run in the app's folder
	// (its exit says pass or fail; null: no rehearsal, the release follows the schedule alone) and, with `slot`, the
	// run waits until it holds a slot of the machine's pool (tests/slot.ts) whose owner line is `holder`: the `what` the
	// app's rehearsal claims its main slot as. An app's verify@local may run generate, lint and test, then
	// `./saytw integrate@local`, which claims it. `slot: false` runs it without waiting for a slot. GCP.rehearsal (the
	// cloud's) replaces it. The top-level `holder` below is still read, as rehearsal.holder. For an app with a command
	// target the command's env carries REHEARSE_LIVE=<the commit that serves, read when the rehearsal is started, before its slot wait> and
	// REHEARSE_COMMIT=<the commit it rehearses, for every app>, both provided for the rehearsal's selection (nothing reads them yet).
	rehearsal: {
		command: *["./saytw", "verify@local"] | [...string] | null
		slot:    *true | bool
		holder:  *_holder | string
		// A ceiling on the rehearsal's running time, in minutes (10 at the least: a ceiling is a guard against a hang, never a pace), counted from the moment it holds its slot
		// (PRONTO-990; README, step 3). Past it the driver ends the rehearsal's process tree and the run fails as `hung`: no verdict, never released, never bisected. Unset: no ceiling.
		ceiling?: number & >=10
		// How the rehearsal picks its scenarios (PRONTO-3381): "off" runs every one, as before; "shadow" has the rehearse command compute and
		// log which it would skip and still run every one (REHEARSE_SELECT=shadow in its env), counting what the selection would have missed.
		// "on" is accepted but behaves as "shadow" until the follow-up change that lets a selection skip scenarios.
		select: *"off" | "shadow" | "on"
	}
	// A Mac-side step run after the rehearsal passes and before the preview and the release: the app's phone scenarios on an
	// emulator. Run in the app's folder; its exit says pass or fail. Skipped, and said in the run's log, where release-cron
	// does not run on a Mac. None by default.
	android?: {command!: [string, ...string]}
	// The names of the steps a run writes into runs.jsonl's `steps`, written once here: release-cron.ts reads them from this
	// config, and so does whatever reads runs.jsonl (pronto's tools/metrics). `beside` is the one step the rehearsal and the
	// preview share while they overlap (preview `when: "beside"`). A name is fixed: the records on disk carry it.
	steps: {
		prepare:  "prepare"
		slot:     "slot"
		rehearse: "rehearse"
		android:  "android"
		preview:  "preview"
		beside:   "rehearse+preview"
		preRelease: "pre-release"
		release:  "release"
		confirm:  "confirm"
		error:    "error"
	}
	// The phrases a run's `why` carries for the failures release-cron itself names, written once here: release-cron.ts and cron.js
	// build `why` from them and recognise it by them, and so does whatever reads runs.jsonl (pronto's tools/metrics). Each is
	// also the value of the key in the run's `cause` (`run.cause: "noVerdict"`), so a reader can match the key, not the text. A
	// phrase is fixed: the records on disk carry it.
	causes: {
		noVerdict:        "the rehearsal gave no verdict"
		rehearsalFailed:  "the rehearsal failed"
		rehearsalStopped: "the rehearsal was stopped"
		previewFailed:    "the release preview failed"
		previewStopped:   "the preview was stopped"
		previewNotStarted: "the preview could not be started"
		endedBeforeSlot:  "ended before its slot"
		signal:           "stopped by a signal"
		treeMoved:        "the run's tree moved"
		androidFailed:    "the android step failed"
		preReleaseRefused: "the pre-release check refused"
		hung:              "the rehearsal outran its ceiling"
	}
	// The names a run's `outcome` takes in runs.jsonl and release-cron.log, written once here and exported with the causes
	// (causes.js, the export package): release-cron.ts and cron.js build every outcome from them, and pronto's metrics imports
	// them. A name is fixed: the records on disk carry it.
	outcomes: {
		released: "released"
		failed:   "failed"
		skipped:  "skipped"
		dry:      "dry"
		bisect:   "bisect"
		stopped:  "stopped"
	}
	// The top-level `holder`, kept for the apps that set it: the default of rehearsal.holder.
	holder:  *"verify@local" | string
	_holder: holder
	// Cloud Run services, besides GCP.service, that must be Ready in confirm (Bonk Chess: its renderer).
	ready: [...string]
	// There is no per-step limit: no step is stopped for its time. A step that runs long shows in the
	// run's log (a line every 5 minutes while it runs); its minutes are in runs.jsonl and `report`.
	// Accepted and ignored, so an app that still sets its old step limits keeps loading; delete them.
	minutes?: {...}
	// A failed run is bisected (README.md, "A failed run is bisected"): main between the last run that
	// released and the failing commit, by the records first, else by running the failing check on
	// the commits left. It runs apart from the run, as a low-priority claim on the machine's slots
	// (tests/slot.ts, waiting for release-active like any job); it never releases.
	bisect: {
		// There is no limit on the bisect or on one check: nothing is stopped for its time, a line every
		// 5 minutes in the bisect's log says a check is still running. Accepted and ignored, so an app
		// that still sets its old bisect limits (minutes, check) keeps loading; delete them.
		minutes?: number
		check?:   number
		// The check run in a commit's tree, in the app's folder, with ONLY=<the failed scenarios>
		// and SLOW=1 set; its exit says good or bad.
		command: *"./saytw integrate@local" | string
		// Who is told of a culprit, and the folder session notes go in, as notify below. Still read, for the apps that set
		// them: a `lead` is a claude-session notify (the schema holds no lead of its own).
		lead?:  string
		notes?: string
	}
	// Who is told of what release-cron finds (a bisect's culprit, the scenarios that flaked or failed new): the log alone
	// (`none`, the default), a comment on the pull request (`github-comment`), or that comment, a notes file in a Claude
	// Desktop session's folder (the author's when the pull request's body names its `local_<uuid>`, else `lead`'s, under
	// HOME/`notes`) and, on a Mac, a notification (`claude-session`).
	notify: *#NoNotify | #ClaudeSession | #GithubComment
	if bisect.lead != _|_ {
		notify: {kind: "claude-session", lead: bisect.lead}
	}
	if bisect.notes != _|_ {
		notify: {kind: "claude-session", notes: bisect.notes}
	}

	// Commands run when something happens, each in the run's worktree with `<worktree> <app> <commit>` appended: `released`,
	// after the release is confirmed. A hook that fails is logged and never changes the run's outcome.
	// (The dev flow's board: ["deno", "run", "-A", "--reload=https://raw.githubusercontent.com/bsoneca/pronto-plugins/main/devflow/",
	// "https://raw.githubusercontent.com/bsoneca/pronto-plugins/main/devflow/hook.ts", "released"].)
	hooks: [...#Hook]
	// The command that records which flags the served release reads (pronto-flags: `released`, which writes released.json beside the
	// live flags, so a `pronto-flags push` keeps a flag the release still reads: PRONTO-680), run in the run's worktree with the app's
	// folder appended: once production serves the release's commit, and when a run finds main already serving. A command that fails
	// is logged and never changes the run's outcome. Null (the default): none.
	flagsReleased: *null | [string, ...string]
	// What production must answer once the release is serving, each fetched from the release's domain.
	probes: [string]~(Name,_): #Probe
}

#Launchd: {kind: "launchd"}
#Systemd: {kind: "systemd"}
#Actions: {kind: "actions"}

#CloudRun: {kind: "cloud-run"}

// A command that opens an ssh connection says how it learns the other end is gone: ServerAliveInterval. A step has no time
// limit (a release takes as long as it takes), so a connection to a node that rebooted, its TCP state lost with it, would be
// waited on for ever: a rc preview once sat for hours on a dead ssh to a node that had restarted, and the
// run was recorded only once the ssh was killed by hand. With it ssh ends with 255 after interval x count seconds and
// the run records the failure itself.
#SshAlive: {
	cmd:   [string, ...string]
	_text: strings.Join(cmd, " ")
	ok:    !strings.Contains(_text, "ssh ") || strings.Contains(_text, "ServerAliveInterval=")
	ok:    true
}
#Command: {
	kind:     *"command" | "command"
	release!: [string, ...string]
	serving!: [string, ...string]
	// True only when `serving` reads a ref the release command writes after the release finished (Studio's
	// refs/released/studio, written once release@k8s succeeded). Only then may an ssh exit 255 be rescued as "landed"
	// (PRONTO-758) by what `serving` prints. A `serving` that reads a worktree's HEAD does not qualify: the release
	// moves that HEAD first, so a drop after the checkout would count as released while the old pods still serve.
	servingAfterRelease: *false | true
	// A check run right before the release, on the tree the rehearsal passed (Studio: its apt snapshot age, PRONTO-854, PRONTO-933). Any
	// non-zero exit means nothing is released and gives no verdict on the tree: the run ends `preReleaseRefused` and its bisect never
	// takes it up. It is its own step, never the release command's exit 3, which the node engine uses after a release that landed.
	preRelease?: [string, ...string]
	// After the production probes pass, append the serving commit to this command. It must
	// refuse a changed deployment. `serving` prints the verified commit as its second word.
	markVerified?: [string, ...string]
	origin!:             string & =~"^https://"
	// A release preview (rc) proven before the release: `up` releases it (the node's release@k8s --preview=rc), `reach`
	// makes it answer at `origin` for as long as it runs (a port-forward, killed when the check is done), `down`
	// removes it, always. The probes below that do not say `preview: false` are asked of it, and it must answer them
	// all before the release goes ahead: its images, migrations and config proven on the node, before traffic moves.
	// `origin` is `http://localhost:<port>` (the default), which answers only through `reach`, so `reach` is required;
	// or a long-lived https origin, already reachable, which has no `reach`: scheme, host and optional port, with no
	// userinfo, path, query or fragment, and no loopback host (localhost, 127.0.0.0/8: those need `reach`).
	preview?: {
		up!:    [string, ...string]
		reach?: [string, ...string]
		down!:  [string, ...string]
		origin: *"http://localhost:18080" | (string & =~"^http://localhost:[0-9]+$") | (string & =~_httpsOrigin & !~_loopbackHttps)
		// A localhost origin answers only through a forward: refused without one, whatever the check is run with.
		_reachOfLocalhost: [if origin =~ "^http://localhost:[0-9]+$" && reach == _|_ {_|_}, true][0]
		_httpsOrigin:      "^https://[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?(\\.[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?)*(:[0-9]{1,5})?$"
		_loopbackHttps:    "(?i)^https://(([^:/]*\\.)?localhost|127(\\.[0-9]+){3})(:|$)"
		// When the preview runs in a run. "after" (the default): once the rehearsal and the android step passed, as before.
		// "first": before the rehearsal takes its slot, so a preview that fails costs no rehearsal. "beside": at the same
		// time as the rehearsal, the first to fail stopping the other (README, "When the preview runs").
		when: *"after" | "first" | "beside"
	}
	_alive: [
		(#SshAlive & {cmd: release}).ok,
		(#SshAlive & {cmd: serving}).ok,
		if preview != _|_ {(#SshAlive & {cmd: preview.up}).ok},
		if preview != _|_ if preview.reach != _|_ {(#SshAlive & {cmd: preview.reach}).ok},
		if preview != _|_ {(#SshAlive & {cmd: preview.down}).ok},
		if preRelease != _|_ {(#SshAlive & {cmd: preRelease}).ok},
		if markVerified != _|_ {(#SshAlive & {cmd: markVerified}).ok},
	]
}

#NoNotify:      {kind: "none"}
#GithubComment: {kind: "github-comment"}
#ClaudeSession: {
	kind:  "claude-session"
	lead!: string
	notes: *"Library/Application Support/Claude/side-session-notes" | string
}

#Hook: {
	on!:      "released"
	command!: [string, ...string]
}

#Probe: {
	path!:  string & =~"^/"
	agent?: string
	status: int | *200
	// Text the body holds, when the status alone does not prove the right server answered.
	has: [...string]
	// Where a redirect must send the probe (the Location's start): the probe is asked without
	// following it, so the address the app sends to is what is checked (PRONTO-6's Google start).
	location?: string & =~"^https://"
	// `false`: the release preview is not asked this probe (it holds no production rows, say).
	preview?: false
	why?:     string
}
