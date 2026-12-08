# The generate rule for upstream pronto's built-in flags (pronto/flags.cue's "flags-upstream", `flags upstream` in flags/app/flags.nu)
# on an app: flags.flagd.json only where the app opted in (`flagsUpstream: true`, a root .cue file of its own), the dev tier's
# defaults in its `code`, a client flag that names accounts refused, and the first generate after opting in, or after adding
# a flag, while upstream's own list of the flags (program_flags.cue) is missing or old. Needs cue, deno and git on PATH.
#   ./saytw --script tools.nu nu flags/test/upstream_test.nu
#
# The app's `code` is a stand-in for upstream's #App, the part the dev tier's flags meet: its refusal of a tier default
# naming a flag the program's list lacks ("tiers.dev: unknown flag", upstream's deployments.cue). Upstream's own writer
# (priority 1, which turns flags.flagd.json into program_flags.cue before it evaluates) is simulated by `write-list`.

const here = path self .

def check [what: string, ok: bool] {
	if not $ok { error make {msg: $"flags/test/upstream_test.nu: ($what)"} }
	print $"ok  ($what)"
}

const spec = "flags: {
  premium: {default: false, local: true, accounts: [\"u1\"]}
  ads: {default: true, local: false, client: true}
  banner: {default: \"off\", local: \"on\"}
  quiet: {default: false}
}"

const standin = "package shop

// A stand-in for upstream's #App: what deployments.cue refuses of the dev tier's flags.
#App: {
	flagDefinitions?: {flags: [string]: {variants: [string]: _, ...}, ...}
	meta: {tiers: [string]: {flags?: [string]: string, ...}, ...}
	refusals: [for t, l in meta.tiers if l.flags != _|_ for k, v in l.flags if flagDefinitions == _|_ || flagDefinitions.flags[k] == _|_ || flagDefinitions.flags[k].variants[v] == _|_ {\"tiers.\\(t): unknown flag \\(k)\"}]
	...
}
code: #App
"

# An app with the plugin installed, and the mise sayt runs it with: `mise exec -- cue ...`, here the cue on PATH.
def make-app [spec: string, optin: bool]: nothing -> string {
	let app = (mktemp --directory)
	"package shop\n" | save ($app | path join program.cue)
	^deno run --no-config --allow-read --allow-write ($here | path join .. install.ts | path expand) $app | ignore
	$"package shop\n($spec)\n" | save --force ($app | path join flags_spec.cue)
	$standin | save ($app | path join standin.cue)
	if $optin { "package shop\nflagsUpstream: true\n" | save ($app | path join optin.cue) }
	"#!/bin/sh\nshift 2\nexec \"$@\"\n" | save ($app | path join mise.sh)
	^chmod +x ($app | path join mise.sh)
	^git -C $app init -q
	$app
}

# The rule as pronto/flags.cue says it, run as sayt runs it: in the app, with its mise.
def generate [app: string]: nothing -> record {
	let do = (cd $app; ^cue export pronto/flags.cue -e 'pronto.say.say.generate.rulemap."flags-upstream".cmds[0].do' --out json | from json)
	cd $app
	with-env {SAYT_MISE_BIN: ($app | path join mise.sh), SAYT_LOG_DIR: (mktemp --directory)} {
		do { ^$nu.current-exe -c $do } | complete
	}
}

# The rule that writes flags.sql, as pronto/flags.cue says it.
def generate-sql [app: string]: nothing -> record {
	let do = (cd $app; ^cue export pronto/flags.cue -e 'pronto.say.say.generate.rulemap."flags-sql".cmds[0].do' --out json | from json)
	cd $app
	with-env {SAYT_MISE_BIN: ($app | path join mise.sh), SAYT_LOG_DIR: (mktemp --directory)} {
		do { ^$nu.current-exe -c $do } | complete
	}
}

def sql-files [app: string]: nothing -> list<string> {
	ls ($app | path join flags) | get name | path basename | where {|n| $n | str ends-with ".sql" } | sort
}

# What upstream's writer does with flags.flagd.json: the list the program's `code` carries, derived before it evaluates, then
# the dev tier's defaults it evaluates into config.json.
def write-list [app: string] {
	let doc = (open ($app | path join flags.flagd.json) | to json)
	$"package shop\ncode: flagDefinitions: ($doc)\n" | save --force ($app | path join program_flags.cue)
	cd $app
	^cue export . -e code.meta.tiers.dev.flags --out json | save --force config.json
}

# What a rule that reads `code` before upstream's writer meets: all of it, evaluated.
def reads-code [app: string]: nothing -> bool {
	cd $app
	(do { ^cue export . -e code --out json } | complete | get exit_code) == 0
}

def dev-flags [app: string]: nothing -> record {
	cd $app
	^cue export . -e code.meta.tiers.dev.flags --out json | from json
}

def refusals [app: string]: nothing -> list<string> {
	cd $app
	^cue export . -e code.refusals --out json | from json
}

def main [] {
	let plain = (make-app $spec false)
	let r = (generate $plain)
	check "an app that did not opt in gets no flags.flagd.json, and the rule passes" (($r.exit_code == 0) and not ($plain | path join flags.flagd.json | path exists))
	check "its program says flagd.upstream is null" ((cd $plain; ^cue export . -e flagd.upstream --out json | from json) == null)

	let app = (make-app $spec true)
	check "before the first generate upstream's list of the flags does not exist" (not ($app | path join program_flags.cue | path exists))
	let first = (generate $app)
	check "the first generate after opting in writes flags.flagd.json (cue export of flagd.upstream does not need upstream's list)" (($first.exit_code == 0) and ($app | path join flags.flagd.json | path exists))
	let doc = (open ($app | path join flags.flagd.json))
	check "in flagd's schema" ($doc."$schema" == "https://flagd.dev/schema/v0/flags.json")
	check "with on and off for a boolean flag" (($doc.flags.ads.variants == {on: true, off: false}) and ($doc.flags.ads.defaultVariant == "on"))
	check "default and local for the others" (($doc.flags.banner.variants == {default: "off", local: "on"}) and ($doc.flags.banner.defaultVariant == "default"))
	check "a client flag is marked client, a server flag is not" (($doc.flags.ads.metadata.flagSetId == "client") and ("metadata" not-in ($doc.flags.quiet | columns)))
	check "accounts become a rule with no else, which reads the default variant for anyone else" ($doc.flags.premium.targeting == {if: [{in: [{var: "targetingKey"}, ["u1"]]}, "on"]})
	check "a flag with no accounts has no targeting, so an override is the whole story" (("targeting" not-in ($doc.flags.banner | columns)) and ("targeting" not-in ($doc.flags.ads | columns)))
	check "the dev tier's defaults are in the app's code, the local values that differ, for the flags upstream's list holds" ((dev-flags $app) == {})
	check "nothing sits at the package's top level where upstream never reads it" ((cd $app; do { ^cue export . -e meta --out json } | complete | get exit_code) != 0)
	check "a rule that reads `code` after the first opt-in, before upstream's list exists, evaluates it" (reads-code $app)
	check "and nothing is refused" ((refusals $app) == [])
	write-list $app
	check "after upstream's writer every dev default is in code" ((dev-flags $app) == {premium: "on", ads: "off", banner: "local"})
	check "and in the config.json it derives in that run" ((open ($app | path join config.json)) == {premium: "on", ads: "off", banner: "local"})
	check "and nothing is refused" ((refusals $app) == [])

	# A flag added: upstream's list is old when the rule runs.
	cd $app
	$"package shop\n($spec | str replace "quiet: {default: false}" "quiet: {default: false}\n  extra: {default: false, local: true}")\n" | save --force ($app | path join flags_spec.cue)
	let second = (generate $app)
	check "a flag added: the rule still passes against an old list" ($second.exit_code == 0)
	check "and writes the new flag" ("extra" in (open ($app | path join flags.flagd.json) | get flags | columns))
	check "a rule that reads `code` after the flag is added, before upstream's writer, still evaluates it" (reads-code $app)
	check "naming only the flags upstream's list holds" ((dev-flags $app) == {premium: "on", ads: "off", banner: "local"})
	check "and nothing is refused" ((refusals $app) == [])
	write-list $app
	check "after upstream's writer the new flag's dev default is in code and in config.json" (((dev-flags $app).extra == "on") and ((open ($app | path join config.json)).extra == "on"))
	check "and nothing is refused" ((refusals $app) == [])

	let stamp = (ls ($app | path join flags.flagd.json) | get 0.modified)
	let again = (generate $app)
	check "a run that changes nothing passes" ($again.exit_code == 0)
	check "and leaves the file alone" ((ls ($app | path join flags.flagd.json) | get 0.modified) == $stamp)

	let bad = (make-app ($spec | str replace "premium: {default: false, local: true, accounts: [\"u1\"]}" "premium: {default: false, local: true, accounts: [\"u1\"], client: true}") true)
	let refused = (generate $bad)
	check "a client flag that names accounts where local differs is refused, nothing written" (($refused.exit_code != 0) and not ($bad | path join flags.flagd.json | path exists))
	check "saying which, and why" (($refused.stderr | str contains "premium") and ($refused.stderr | str contains "client flag with accounts would send those account ids to every page"))

	let same = (make-app ($spec | str replace "premium: {default: false, local: true, accounts: [\"u1\"]}" "premium: {default: false, local: false, accounts: [\"u1\"], client: true}") true)
	let allowed = (generate $same)
	check "accounts on a flag whose local value is its default say nothing, so they are not refused" (($allowed.exit_code == 0) and not ("targeting" in (open ($same | path join flags.flagd.json) | get flags.premium | columns)))

	# The raw migration upstream wants the flags' SQL as: named by the app, file named as the migration is.
	let named = (make-app $spec false)
	"package shop\nflagsMigration: \"680_flags.sql\"\n" | save ($named | path join migration.cue)
	let wrote = (generate-sql $named)
	check "an app that names its flags migration gets flags/<name> as well as flags/flags.sql" (($wrote.exit_code == 0) and ((sql-files $named) == ["680_flags.sql" "flags.sql"]))
	check "the same SQL" ((open --raw ($named | path join flags 680_flags.sql)) == (open --raw ($named | path join flags flags.sql)))
	let unnamed = (make-app $spec false)
	let plainsql = (generate-sql $unnamed)
	check "an app that does not name one gets flags/flags.sql alone, as ever" (($plainsql.exit_code == 0) and ((sql-files $unnamed) == ["flags.sql"]))
	for bad in ["flags.sql" "800_flags.sql" "80_flags.sql" "680_Flags.sql" "680_flags.txt" "../680_flags.sql" "680_flags/x.sql"] {
		let app = (make-app $spec false)
		$"package shop\nflagsMigration: \"($bad)\"\n" | save ($app | path join migration.cue)
		let r = (cd $app; do { ^cue export . -e flagd.migration --out json } | complete)
		check $"a flags migration named ($bad) is refused" ($r.exit_code != 0)
		# The rule itself, as generate runs it: non-zero, and no SQL written anywhere.
		let gen = (generate-sql $app)
		check $"the generate rule exits non-zero for a flags migration named ($bad), writing nothing" (($gen.exit_code != 0) and ((sql-files $app) == []))
	}
}
