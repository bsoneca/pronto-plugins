# `flags upstream` (flags/app/flags.nu): flags.flagd.json for upstream pronto's built-in flags, written only where the app
# opted in (`flagsUpstream: true`), refused for a client flag that names accounts. Needs cue and deno on PATH.
#   ./saytw --script tools.nu nu flags/test/upstream_test.nu

const here = path self .

def check [what: string, ok: bool] {
	if not $ok { error make {msg: $"flags/test/upstream_test.nu: ($what)"} }
	print $"ok  ($what)"
}

# An app with the plugin installed and these flags (and this extra CUE, the opt-in), and `flags upstream` run in it.
def upstream-in [spec: string, extra: string]: nothing -> record {
	let app = (mktemp --directory)
	"package shop\n" | save ($app | path join program.cue)
	^deno run --no-config --allow-read --allow-write ($here | path join .. install.ts | path expand) $app | ignore
	$"package shop\n($spec)\n" | save --force ($app | path join flags_spec.cue)
	if ($extra | is-not-empty) { $"package shop\n($extra)\n" | save ($app | path join extra.cue) }
	# mise as sayt runs it: `mise exec -- cue ...`, here the cue on PATH.
	let mise = ($app | path join mise.sh)
	"#!/bin/sh\nshift 2\nexec \"$@\"\n" | save $mise
	^chmod +x $mise
	let script = ($here | path join .. app flags.nu | path expand)
	cd $app
	let r = (with-env {SAYT_MISE_BIN: $mise} { do { ^$nu.current-exe -c $"use ($script); flags upstream" } | complete })
	let out = ($app | path join flags.flagd.json)
	{app: $app, exit: $r.exit_code, stderr: $r.stderr, written: ($out | path exists), doc: (if ($out | path exists) { open $out } else { null })}
}

const spec = "flags: {
  premium: {default: false, local: true, accounts: [\"u1\"]}
  ads: {default: true, local: false, client: true}
  banner: {default: \"off\", local: \"on\"}
  quiet: {default: false}
}"

def main [] {
	let off = (upstream-in $spec "")
	check "an app that did not opt in gets no flags.flagd.json" (($off.exit == 0) and not $off.written)

	let on = (upstream-in $spec "flagsUpstream: true")
	check "an app that opted in gets it" (($on.exit == 0) and $on.written)
	check "in flagd's schema" ($on.doc."$schema" == "https://flagd.dev/schema/v0/flags.json")
	check "with a variant per value: on and off for a boolean flag" (($on.doc.flags.ads.variants == {on: true, off: false}) and ($on.doc.flags.ads.defaultVariant == "on"))
	check "default and local for the others" (($on.doc.flags.banner.variants == {default: "off", local: "on"}) and ($on.doc.flags.banner.defaultVariant == "default"))
	check "a client flag is marked client, a server flag is not" (($on.doc.flags.ads.metadata.flagSetId == "client") and ("metadata" not-in ($on.doc.flags.quiet | columns)))
	check "accounts become a rule with no else, which reads the default variant for anyone else" ($on.doc.flags.premium.targeting == {if: [{in: [{var: "targetingKey"}, ["u1"]]}, "on"]})
	check "a flag with no accounts has no targeting, so an override is the whole story" (("targeting" not-in ($on.doc.flags.banner | columns)) and ("targeting" not-in ($on.doc.flags.ads | columns)))
	let tier = (cd $on.app; ^cue export . -e meta.tiers.dev.flags --out json | from json)
	check "the dev tier's defaults are the local values that differ" ($tier == {premium: "on", ads: "off", banner: "local"})
	cd $on.app
	let stamp = (ls flags.flagd.json | get 0.modified)
	^$nu.current-exe -c $"use ($here | path join .. app flags.nu | path expand); flags upstream" | ignore
	check "a run that changes nothing leaves the file alone" ((ls flags.flagd.json | get 0.modified) == $stamp)

	let bad = (upstream-in ($spec | str replace "premium: {default: false, local: true, accounts: [\"u1\"]}" "premium: {default: false, local: true, accounts: [\"u1\"], client: true}") "flagsUpstream: true")
	check "a client flag that names accounts is refused" (($bad.exit != 0) and not $bad.written)
	check "saying which, and why" (($bad.stderr | str contains "premium") and ($bad.stderr | str contains "client flag with accounts would send those account ids to every page"))
}
