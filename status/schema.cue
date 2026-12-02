// What status (README.md) reads of a project: the repositories whose pull requests it lists, the
// apps whose releases and flags it reports, the board, the zone its times are written in, where
// the message goes and the schedule it is meant to run on. Written once here and in the project's
// `status`, never in the script. bin/pronto-status writes it into the project's own package
// (status_plugin.cue), where the project's status.cue gives `status` its values.
package status

status: #Status

#Status: {
	// The GitHub repositories (owner/name) whose open and recently merged pull requests are listed.
	repos: [...(=~"^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$")]
	// The apps whose releases (release-cron's log) and production flags are reported.
	apps: [...#App]
	// The dev flow's board (pronto-plugins' devflow), read with `bin/pronto-devflow status`.
	board?: #Board
	// The sections of the message, in priority order: when the message does not fit the target's
	// limit, the last one is trimmed first.
	sections: [...#Section] | *["board", "releases", "merged", "flags_changed", "flags_off", "pending", "prs_open", "load"]
	// The IANA zone the message's times are written in, and the label after the time.
	zone:      *"America/Sao_Paulo" | string
	zoneLabel: *"BRT" | string
	target:    #Target
	// When the message is meant to go: `bin/pronto-status` never starts a schedule, the scheduler
	// (launchd, cron, a CI schedule) runs the driver with --scheduled, which does nothing while
	// `enabled` is false. Whoever turns it on says so here.
	schedule: {
		every:   *"1h" | (string & =~"^[0-9]+[mh]$")
		enabled: *false | bool
	}
}

#Section: "board" | "releases" | "merged" | "flags_changed" | "flags_off" | "pending" | "prs_open" | "load"

#App: {
	name!: =~"^[a-z][a-z0-9-]*$"
	// release-cron's log; the default is where release-cron writes it.
	releaseLog: *"~/.cache/pronto/release-cron/\(name)/release-cron.log" | string
	// The app's flags document in a bucket, read with `gsutil cat`; none, no flags reported for it.
	flags?: =~"^gs://[a-z0-9._/-]+$"
}

#Board: {
	// A pronto-plugins checkout, whose bin/pronto-devflow reads the board.
	plugins!: string & !=""
	// The repository with the devflow/devflow.cue.
	repo!: string & !=""
}

#Target: #Discord

// Slack and Telegram join here, each with its own limit and way of posting.
#Discord: {
	kind: "discord"
	// Where the webhook is kept: a file (mode 600) or a macOS Keychain item. Never the URL itself.
	secret: #Secret
	// A Discord message holds 2000 characters.
	limit: *2000 | (int & >0 & <=2000)
}

#Secret: {file: string & !="" & !~"://" & !~"discord(app)?\\.com|/webhooks/"} | {keychain: string & =~"^[A-Za-z0-9._-]+$"}
