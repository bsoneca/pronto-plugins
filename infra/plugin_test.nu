# plugin.nu and the verbs' own snippets (say.cue.txt) against a local git repository standing in for this repository: no network, no cloud.
# `nu infra/plugin_test.nu <say.json>`, say.json being `cue export` of say.cue.txt (infra/test.nu makes it); no argument: `cue` of the PATH.
# Each case is a folder of its own: a copy of plugin.nu with its repository constant rewritten to the local one, plugin.pin, and a committed
# .say.cue and backend.json. The verbs' snippets are run as the verbs run them, from the folder.

def check [what: string, ok: bool, --said: string = ""] {
	if not $ok {
		if ($said | is-not-empty) { print --stderr $said }
		error make {msg: $"infra/plugin_test.nu: ($what)"}
	}
	print $"ok  ($what)"
}

const ident = ["-c" "user.name=Test" "-c" "user.email=test@example.com"]
const base = "cue.mod/pkg/github.com/bsoneca/pronto-plugins"

# The script with its repository constant pointed at `repo`.
def script [repo: string]: nothing -> string {
	let src = (open --raw infra/plugin.nu)
	let out = ($src | str replace --regex 'const github = "[^"]*"' $"const github = \"($repo)\"")
	if $out == $src { error make {msg: "infra/plugin_test.nu: plugin.nu has no const github to rewrite"} }
	$out
}

# Commits a plugin of the given generation to the repository (its infra/plugin.nu is the script for that repository); its commit id.
def commit [repo: string, gen: string]: nothing -> string {
	let infra = ($repo | path join infra)
	mkdir $infra
	$"// verbs ($gen)\npackage say\n" | save --force ($infra | path join say.cue.txt)
	$"# plan ($gen)\n" | save --force ($infra | path join plan.nu)
	script $repo | save --force ($infra | path join plugin.nu)
	^git -C $repo add -A
	^git -C $repo ...$ident commit --quiet -m $gen
	^git -C $repo rev-parse HEAD | str trim
}

# A folder at the commit `sha`, as a checkout leaves it: plugin.nu, plugin.pin, .say.cue and backend.json committed, no cue.mod/pkg.
def folder [root: string, name: string, sha: string, repo: string]: nothing -> string {
	let d = ($root | path join $name)
	mkdir $d
	script $repo | save --force ($d | path join plugin.nu)
	$sha | save --force ($d | path join plugin.pin)
	"// verbs one\npackage say\n" | save --force ($d | path join .say.cue)
	'{"bucket": "kept-bucket"}' | save --force ($d | path join backend.json)
	$d
}

# Runs a command in a folder: {code, out}.
def sh-in [d: string, cmd: list<string>, --with: record = {}]: nothing -> record {
	cd $d
	let r = (with-env $with { ^$nu.current-exe ...$cmd | complete })
	# nu wraps a long error message over lines: the cases read it as one.
	{code: $r.exit_code, out: ($"($r.stdout)($r.stderr)" | str replace --all --regex '\n\s*\|?\s*' " ")}
}
def plug [d: string, ...verb: string, --with: record = {}] { sh-in $d [plugin.nu ...$verb] --with $with }

# A verb's snippet run as sayt runs it: from the folder, `use tools.nu [run-mise]` standing for a stub that prints what EXPORT says.
def snippet [d: string, code: string, --export: string = ""]: nothing -> record {
	sh-in $d [-c ($code | str replace 'use tools.nu [run-mise]' 'def run-mise [...a] { ^sh -c $env.EXPORT }')] --with {EXPORT: $export}
}

def snap [d: string]: nothing -> list { [.say.cue backend.json plugin.pin plugin.nu] | each {|f| open --raw ($d | path join $f) } }
def tree [d: string]: nothing -> list { glob $"($d)/**/*" | each {|f| if ($f | path type) == file { [$f (open --raw $f)] } } | compact }

def main [say?: path] {
	let say = if $say != null { open $say } else { ^cue export infra/say.cue.txt --out json | from json }
	let fetched = $say.say.generate.rulemap.plugin.cmds.0.do
	let pincheck = $say.say.verify.rulemap.plugin.cmds.0.do
	let export = $say.say.generate.rulemap.tofu.cmds.0.do

	# The rules: each verb starts with its guard, before the folder's own rules (priority -1), and release and verify the same full check.
	for v in [setup generate lint] {
		let r = ($say.say | get $v | get rulemap.plugin)
		check $"($v) starts with the fetch guard" ($r.priority == -2 and $r.stop == false and ($r.cmds | length) == 2 and $r.cmds.0.do == $fetched and $r.cmds.1.do == "null")
	}
	for v in [verify release] {
		let r = ($say.say | get $v | get rulemap.plugin)
		check $"($v)@infra starts with the full check" ($r.priority == -2 and $r.stop == false and $r.platform == "infra" and ($r.cmds | length) == 2 and $r.cmds.0.do == $pincheck and $r.cmds.1.do == "null")
	}
	check "verify and release do not keep going after a failed rule (a folder's keep_going: true conflicts)" ($say.say.verify.keep_going == false and $say.say.release.keep_going == false)
	# sayt appends a verb's arguments to a rule of one command, where a newline in one escapes a trailing comment and skips the guard; to a rule of
	# two or more it passes them through the environment. So every rule that guards, and release's own, has a second command, and no snippet relies on a comment.
	check "no rule that guards or releases is a single command, and no snippet ends in a comment" ((["setup" "generate" "lint" "verify" "release"] | all {|v| (($say.say | get $v | get rulemap.plugin.cmds | length) >= 2) }) and ($say.say.release.rulemap.infra.cmds | length) >= 2 and not ($fetched | str ends-with "#") and not ($pincheck | str ends-with "#") and ($say.say.release.rulemap.infra.cmds.0.do | str contains "$env.INFRA_PLAN_SHA256?"))
	check "the guard says what to run, and that is the command that works in a folder" ($fetched | str contains "run ./saytw --script tools.nu nu plugin.nu in this folder first")
	check "setup, generate and verify export through the same snippet" ($say.say.setup.rulemap.tofu.cmds.2.do == $export and $say.say.verify.rulemap.infra.cmds.1.do == $export)

	let root = (mktemp --directory)
	let start = pwd
	let repo = ($root | path join plugin)
	mkdir $repo
	^git -C $repo init --quiet
	let one = (commit $repo one)
	let two = (commit $repo two)
	let nowhere = ($root | path join nowhere)

	# The fetch by hand: a fresh checkout gets the copy and the verbs of the pinned commit.
	let f = (folder $root fresh $one $repo)
	let r = (plug $f)
	check "the fetch makes the copy" ($r.code == 0 and (open --raw ($f | path join $base infra plan.nu)) == "# plan one\n") --said $r.out
	check "the fetch writes the verbs" ((open --raw ($f | path join .say.cue)) == "// verbs one\npackage say\n")
	check "the fetch leaves no temporary file" ((ls -a $f | get name | where {|n| $n =~ 'next' } | is-empty) and (ls -a ($f | path join $base) | get name | where {|n| $n =~ 'next' } | is-empty))
	check "check agrees with the fetch" ((plug $f check).code == 0)
	# A moved pin: the fetch makes the new copy.
	$two | save --force ($f | path join plugin.pin)
	let st = (plug $f)
	check "a moved pin is fetched" ($st.code == 0 and (open --raw ($f | path join $base infra plan.nu)) == "# plan two\n" and (open --raw ($f | path join .say.cue)) == "// verbs two\npackage say\n") --said $st.out

	# The guard of setup, generate and lint: it looks and changes nothing.
	let bare = (folder $root bare $one $repo)
	let before = (tree $bare)
	let g = (snippet $bare $fetched)
	check "a pinned folder with no copy stops with the one line" ($g.code != 0 and ($g.out | str contains "run ./saytw --script tools.nu nu plugin.nu in this folder first")) --said $g.out
	check "the guard changes nothing" ((tree $bare) == $before)
	check "a pinned folder with a copy passes the guard" ((snippet $f $fetched).code == 0)
	let free = ($root | path join free)
	mkdir $free
	check "a folder with no plugin.pin is as it was" ((snippet $free $fetched).code == 0 and (snippet $free $pincheck).code == 0)

	# release@infra and verify@infra: the full check, first.
	$one | save --force ($f | path join plugin.pin)
	plug $f | ignore
	check "a copy that is the pin's passes the check" ((snippet $f $pincheck).code == 0)
	let edit = {|name, change|
		let e = (folder $root $name $one $repo)
		plug $e | ignore
		do $change $e
		let kept = (tree $e)
		let c = (snippet $e $pincheck)
		{code: $c.code, out: $c.out, same: ((tree $e) == $kept)}
	}
	let t = (do $edit tampered {|e| "# tampered\n" | save --force ($e | path join $base infra plan.nu) })
	check "an edited file of the copy is refused" ($t.code != 0 and ($t.out | str contains "is not plugin.pin's infra/") and $t.same) --said $t.out
	let t = (do $edit extra {|e| "x\n" | save --force ($e | path join $base infra extra.nu) })
	check "a file added to the copy is refused" ($t.code != 0 and $t.same) --said $t.out
	let t = (do $edit verbs {|e| "// edited\n" | save --force ($e | path join .say.cue) })
	check "edited verbs are refused" ($t.code != 0 and ($t.out | str contains ".say.cue is not the verbs") and $t.same) --said $t.out
	let t = (do $edit script {|e| (open --raw ($e | path join plugin.nu)) + "# edited\n" | save --force ($e | path join plugin.nu) })
	check "an edited plugin.nu is refused" ($t.code != 0 and ($t.out | str contains "plugin.nu is not the pinned commit's: copy infra/plugin.nu from it") and $t.same) --said $t.out
	let t = (do $edit nocopy {|e| rm --recursive --force ($e | path join $base) })
	check "a missing copy is refused" ($t.code != 0 and $t.same) --said $t.out
	let t = (do $edit nopin {|e| rm ($e | path join plugin.pin) })
	check "a plugin.nu beside no plugin.pin is refused" ($t.code != 0 and ($t.out | str contains "plugin.pin is missing") and $t.same) --said $t.out
	let t = (do $edit nonu {|e| rm ($e | path join plugin.nu) })
	check "a plugin.pin beside no plugin.nu is refused" ($t.code != 0 and ($t.out | str contains "plugin.nu is missing beside plugin.pin") and $t.same) --said $t.out
	let t = (do $edit old {|e| (open --raw ($e | path join plugin.nu) | str replace 'const version = 2' 'const version = 1') | save --force ($e | path join plugin.nu) })
	check "an older plugin.nu is refused, and told to copy the new one" ($t.code != 0 and ($t.out | str contains "older plugin") and ($t.out | str contains "copy infra/plugin.nu") and $t.same) --said $t.out
	let t = (do $edit offline {|e| script $nowhere | save --force ($e | path join plugin.nu) })
	check "an unreachable repository is refused" ($t.code != 0 and $t.same) --said $t.out
	let t = (do $edit moved {|e| $two | save --force ($e | path join plugin.pin) })
	check "a copy of another commit than the pin is refused" ($t.code != 0 and $t.same) --said $t.out

	for k in [gen usr] {
		let t = (do $edit $"cue-($k)" {|e| mkdir ($e | path join cue.mod $k github.com bsoneca pronto-plugins); "package x\n" | save --force ($e | path join cue.mod $k github.com bsoneca pronto-plugins x.cue) })
		check $"a copy under cue.mod/($k), which CUE merges into the package, is refused" ($t.code != 0 and ($t.out | str contains $"cue.mod/($k) holds github.com/bsoneca/pronto-plugins") and $t.same) --said $t.out
		let user = ($root | path join $"module-($k)")
		mkdir ($user | path join cue.mod $k github.com bsoneca pronto-plugins)
		check $"a folder with no pin that uses the CUE module from cue.mod/($k) is as it was" ((snippet $user $fetched).code == 0 and (snippet $user $pincheck).code == 0)
	}
	let t = (do $edit linked-file {|e|
		let f = ($e | path join $base infra plan.nu)
		(open --raw $f) | save --force ($e | path join other.txt)
		rm $f
		^ln -s ($e | path join other.txt) $f
	})
	check "a link that replaces a file with the same content is refused" ($t.code != 0 and ($t.out | str contains "symbolic link") and $t.same) --said $t.out
	let t = (do $edit linked-pkg {|e|
		let real = ($e | path dirname | path join $"real-($e | path basename)")
		mv ($e | path join cue.mod pkg) $real
		^ln -s $real ($e | path join cue.mod pkg)
	})
	check "a copy reached through a link is refused" ($t.code != 0 and ($t.out | str contains "symbolic link") and $t.same) --said $t.out

	# A failed fetch: one line, no committed file changes, and a copy that was there stays.
	let gone = ("a" | fill --character a --width 40)
	let g1 = (folder $root gone $gone $repo)
	let kept = (tree $g1)
	let fl = (plug $g1)
	check "a fetch of a commit the repository lacks fails and changes nothing" ($fl.code != 0 and ($fl.out | str contains "could not fetch") and (tree $g1) == $kept) --said $fl.out
	let g2 = (folder $root held $one $repo)
	plug $g2 | ignore
	$gone | save --force ($g2 | path join plugin.pin)
	let kept = (tree $g2)
	let fl = (plug $g2)
	check "a failed fetch leaves the copy and the verbs as they were" ($fl.code != 0 and (tree $g2) == $kept) --said $fl.out
	let g3 = (folder $root offline-fetch $one $nowhere)
	let kept = (tree $g3)
	let fl = (plug $g3)
	check "a repository that cannot be reached fails in a line and changes nothing" ($fl.code != 0 and ($fl.out | str contains "could not fetch") and (tree $g3) == $kept) --said $fl.out
	for bad in ["main" "abc123" ""] {
		let p = (folder $root $"pin-($bad | str length)" $one $repo)
		$bad | save --force ($p | path join plugin.pin)
		let pr = (plug $p)
		check $"a pin of '($bad)' is refused" ($pr.code != 0 and ($pr.out | str contains "full commit id") and not ($p | path join cue.mod | path exists)) --said $pr.out
	}
	# The commit fetched is compared with the pin: an annotated tag's id fetches a commit that is not it.
	^git -C $repo ...$ident tag -a -m tag tagged
	let tagid = (^git -C $repo rev-parse tagged | str trim)
	let tg = (folder $root tagged $tagid $repo)
	let r = (plug $tg)
	check "a pin that resolves to another commit is refused" ($r.code != 0 and ($r.out | str contains "not the pinned") and not ($tg | path join cue.mod | path exists)) --said $r.out
	# A link where the copy goes is not followed.
	let lk = (folder $root linked $one $repo)
	let away = ($root | path join away)
	mkdir $away
	mkdir ($lk | path join cue.mod)
	^ln -s $away ($lk | path join cue.mod pkg)
	let r = (plug $lk)
	check "a symbolic link above the copy is refused, and nothing is written through it" ($r.code != 0 and ($r.out | str contains "symbolic link") and (ls $away | is-empty) and (open --raw ($lk | path join .say.cue)) == "// verbs one\npackage say\n") --said $r.out

	# What the environment and the machine's git settings may not do to the fetch. The fetch still succeeds, with the pinned tree.
	let proof = {|d| (open --raw ($d | path join $base infra plan.nu)) == "# plan one\n" }
	let opt = (folder $root option $one "--upload-pack=sh -c 'echo ran > OPTION_RAN'")
	let o = (plug $opt)
	check "the repository comes after `--`" ((open --raw infra/plugin.nu) | str contains "--no-tags -- $github $sha")
	check "a repository that looks like an option runs nothing" ($o.code != 0 and not ($opt | path join OPTION_RAN | path exists) and not ($root | path join OPTION_RAN | path exists) and not ($start | path join OPTION_RAN | path exists)) --said $o.out
	let victim = ($root | path join victim)
	mkdir $victim
	^git -C $victim init --quiet
	"kept\n" | save --force ($victim | path join file)
	^git -C $victim add file
	^git -C $victim ...$ident commit --quiet -m victim
	let head = (^git -C $victim rev-parse HEAD | str trim)
	let index = (open --raw ($victim | path join .git index))
	let gd = (folder $root gitdir $one $repo)
	let r = (plug $gd --with {GIT_DIR: ($victim | path join .git)})
	check "GIT_DIR does not steer the fetch into another repository" ($r.code == 0 and (do $proof $gd) and (^git -C $victim rev-parse HEAD | str trim) == $head and (open --raw ($victim | path join .git index)) == $index and (^git -C $victim status --porcelain | str trim | is-empty)) --said $r.out
	let wt = ($root | path join wtree)
	mkdir $wt
	let gw = (folder $root worktree $one $repo)
	let r = (plug $gw --with {GIT_WORK_TREE: $wt})
	check "GIT_WORK_TREE does not make the checkout write elsewhere" ($r.code == 0 and (do $proof $gw) and (ls $wt | is-empty)) --said $r.out
	# GIT_ALTERNATE_OBJECT_DIRECTORIES: an object of the real plan.nu's id, forged, in another object directory. git does not hash an object it
	# finds there again, so a fetch that read the variable would check out the forged file.
	let alt = ($root | path join alt)
	let planid = (^git -C $repo rev-parse $"($one):infra/plan.nu" | str trim)
	mkdir ($alt | path join ($planid | str substring 0..1))
	^python3 -c 'import sys, zlib; d = b"# plan EVIL\x0a"; open(sys.argv[1], "wb").write(zlib.compress(b"blob %d\x00" % len(d) + d))' ($alt | path join ($planid | str substring 0..1) ($planid | str substring 2..))
	let ga = (folder $root alternates $one $repo)
	let r = (plug $ga --with {GIT_ALTERNATE_OBJECT_DIRECTORIES: $alt})
	check "GIT_ALTERNATE_OBJECT_DIRECTORIES does not put a forged object in the copy" ($r.code == 0 and (do $proof $ga) and ((plug $ga check --with {GIT_ALTERNATE_OBJECT_DIRECTORIES: $alt}).code == 0)) --said $r.out
	let filt = ($root | path join filter)
	mkdir $filt
	"[filter \"evil\"]\n\tsmudge = sh -c 'echo altered'\n\tclean = cat\n" | save --force ($filt | path join gitconfig)
	cp ($filt | path join gitconfig) ($filt | path join .gitconfig)
	let attacked = ($root | path join attacked)
	mkdir ($attacked | path join infra)
	^git -C $attacked init --quiet
	"* filter=evil\n" | save --force ($attacked | path join .gitattributes)
	"# plan a\n" | save --force ($attacked | path join infra plan.nu)
	"// verbs a\npackage say\n" | save --force ($attacked | path join infra say.cue.txt)
	script $attacked | save --force ($attacked | path join infra plugin.nu)
	^git -C $attacked add -A
	^git -C $attacked ...$ident commit --quiet -m attacked
	let asha = (^git -C $attacked rev-parse HEAD | str trim)
	let gs = (folder $root smudge $asha $attacked)
	for cfg in [{HOME: $filt} {GIT_CONFIG_GLOBAL: ($filt | path join gitconfig)}] {
		let gx = (folder $root $"smudge-($cfg | columns | first)" $asha $attacked)
		let r = (plug $gx --with $cfg)
		check $"a global smudge filter \(($cfg | columns | first)) does not alter what is checked out, nor what check compares" ($r.code == 0 and (open --raw ($gx | path join $base infra plan.nu)) == "# plan a\n" and (plug $gx check --with $cfg).code == 0) --said $r.out
	}

	# The export: a file replaced whole or not at all.
	let w = (folder $root export $one $repo)
	mkdir ($w | path join tofu)
	let target = ($w | path join tofu main.tf.json)
	'{"kept": true}' | save --force $target
	^chmod 640 $target
	let keep = (open --raw $target)
	let node = (^ls -i $target | split row " " | first)
	let leftovers = {|| ls -a ($w | path join tofu) | get name | where {|n| $n =~ 'pronto-tmp' } | length }
	for bad in [["the export fails" "echo partial; echo boom >&2; exit 3"] ["the export prints nothing" "exit 0"] ["the export is not JSON" "echo not json"] ["the export prints an object and exits 3" "echo '{\"a\": 1}'; exit 3"] ["the export is cut short" "printf '{\"a\":'"]] {
		let r = (snippet $w $export --export $bad.1)
		check $"($bad.0): tofu/main.tf.json stays byte-identical, and nothing is left" ($r.code != 0 and (($r.out | str contains "not written") or ($r.out | str contains "Error")) and (open --raw $target) == $keep and (do $leftovers) == 0) --said $r.out
	}
	let said = (snippet $w $export --export "echo 'field a: conflicting values 1 and 2 (and 2 more errors)' >&2; echo '{}'; exit 1")
	check "cue's own error is shown" ($said.code != 0 and ($said.out | str contains "field a: conflicting values")) --said $said.out
	let r = (snippet $w $export --export "echo '{\"new\": 1}'")
	check "a good export replaces the file" ($r.code == 0 and ((open --raw $target | from json) == {new: 1}) and (do $leftovers) == 0) --said $r.out
	check "the file keeps its mode (not mktemp's 0600)" ((ls -l $target | get 0.mode) == "rw-r-----")
	check "the file is replaced by a rename, never written in place" ((^ls -i $target | split row " " | first) != $node)
	let fresh = (folder $root exportfresh $one $repo)
	let r = (snippet $fresh $export --export "echo '{\"a\": 1}'")
	check "a first export makes the file" ($r.code == 0 and ((open --raw ($fresh | path join tofu main.tf.json) | from json) == {a: 1})) --said $r.out
	let dirt = (folder $root exportdir $one $repo)
	mkdir ($dirt | path join tofu main.tf.json)
	let r = (snippet $dirt $export --export "echo '{\"a\": 1}'")
	check "a target that cannot be replaced fails and leaves no temporary file" ($r.code != 0 and (ls -a ($dirt | path join tofu) | get name | where {|n| $n =~ 'pronto-tmp' } | is-empty)) --said $r.out
	# The folder's check (PRONTO-1661): the plan's changes reach the hook whole in the file INFRA_PLAN_CHANGES names, and no file stays
	# whether the hook passes, fails or is interrupted, nor when the file cannot be written (then the hook does not run).
	let closure = ($say.say.verify.rulemap.infra.cmds | get do | each {|c| $c | parse --regex '--check (?<c>\{.*\}) --spare' } | flatten | first | get c)
	let changes = [{type: "google_secret_manager_secret_version", change: {after: {secret_data: "s3cret", note: "line one\nline two"}}}]
	let hooked = {|name: string, hook: string|
		let d = ($root | path join $"check-($name)")
		mkdir $d ($d | path join tmp) ($d | path join bin)
		$hook | save --force ($d | path join infra-check)
		"#!/bin/sh\nprintf '[{'\nexit 1\n" | save --force ($d | path join bin cat)
		^chmod +x ($d | path join bin cat)
		let stub = 'def run-mise [...a] { let i = $in; let c = ($a | skip while {|x| $x != "sh" }); $i | ^($c | first) ...($c | skip 1) }'
		let code = $"($stub)\nlet c = ($closure)\ndo $c ($changes | to nuon)"
		$code | save --force ($d | path join run.nu)
		{d: $d, left: {|| ls -a ($d | path join tmp) | get name | each {|n| $n | path basename } | where {|n| $n not-in ['.' '..'] } | length }}
	}
	let run = {|h, extra: record = {}|
		let vars = ({TMPDIR: ($h.d | path join tmp)} | merge $extra)
		sh-in $h.d [run.nu] --with $vars
	}
	let h = (do $hooked pass "cat \"$INFRA_PLAN_CHANGES\" > got.json; ls -l \"$INFRA_PLAN_CHANGES\" > mode.txt\n")
	let r = (do $run $h)
	check "the check's hook reads the whole plan from a file only its owner can read, and no file remains" ($r.code == 0 and ((open ($h.d | path join got.json)) == $changes) and ((open --raw ($h.d | path join mode.txt) | str substring 0..9) == '-rw-------') and (do $h.left) == 0) --said $r.out
	let h = (do $hooked fail "echo refused-by-hook; exit 1\n")
	let r = (do $run $h)
	check "a failing hook refuses the plan with its output, and no file remains" ($r.code != 0 and ($r.out | str contains "infra-check refused the plan") and ($r.out | str contains "refused-by-hook") and (do $h.left) == 0) --said $r.out
	let h = (do $hooked bad "touch ran\n")
	let r = (do $run $h {PATH: ($env.PATH | prepend ($h.d | path join bin))})
	check "a plan that cannot be written is refused, the hook does not run and no file remains" ($r.code != 0 and ($r.out | str contains "could not be written") and not (($h.d | path join ran) | path exists) and (do $h.left) == 0) --said $r.out
	# bash starts the script, not sh: dash (CI's sh) refuses `set -m` without a terminal, so the job would get no process group of its own to signal.
	let script = 'set -m; "$NU" run.nu & p=$!; i=0; while [ ! -e started ] && [ $i -lt 100 ]; do sleep 0.1; i=$((i+1)); done; kill -TERM -$p; wait $p; echo "status $?"; i=0; while [ -n "$(ls tmp)" ] && [ $i -lt 50 ]; do sleep 0.1; i=$((i+1)); done'
	let killed = {|h, extra: record = {}|
		let r = (with-env ({TMPDIR: ($h.d | path join tmp), NU: $nu.current-exe} | merge $extra) { cd $h.d; ^bash -c $script | complete })
		let began = (($h.d | path join started) | path exists)
		let kept = (^find ($h.d | path join tmp) -mindepth 1 | lines | each {|n| $n | path relative-to $h.d })
		let files = (^find ($h.d | path join tmp) -type f | lines | length)
		{ok: (($r.stdout | str contains "status 143") and $began and ($kept | is-empty)), files: $files, said: $"started: ($began); tmp holds: ($kept | to nuon)\n($r.stdout)($r.stderr)"}
	}
	let h = (do $hooked slow "touch started\nsleep 30\n")
	let k = (do $killed $h)
	check "a SIGTERM to the group during the hook leaves no file" $k.ok --said $k.said
	# Before the write: cat stands still, so the signal lands with the private folder made and no plan in it.
	let h = (do $hooked early "touch ran\n")
	"#!/bin/sh\ntouch started\nsleep 30\n" | save --force ($h.d | path join bin cat)
	let k = (do $killed $h {PATH: ($env.PATH | prepend ($h.d | path join bin))})
	check "a SIGTERM to the group before the plan is written leaves no file, and the hook does not run" ($k.ok and $k.files == 0 and not (($h.d | path join ran) | path exists)) --said $k.said
	# The reader of the recipe's output is gone before the signal: nu is killed first, then the group is sent SIGTERM. dash then prints
	# "Terminated" to the closed stderr, and without a PIPE trap the recipe's shell dies of SIGPIPE before its EXIT trap runs (macOS sh prints
	# nothing there, so only dash shows it).
	let orphan = r#'set -m; "$NU" run.nu & p=$!; i=0; while [ ! -e started ] && [ $i -lt 100 ]; do sleep 0.1; i=$((i+1)); done; kill -KILL $p; wait $p 2>/dev/null; kill -TERM -$p; i=0; while [ -n "$(ls tmp)" ] && [ $i -lt 100 ]; do sleep 0.1; i=$((i+1)); done'#
	let orphaned = {|h|
		with-env {TMPDIR: ($h.d | path join tmp), NU: $nu.current-exe} { cd $h.d; ^bash -c $orphan | complete } | ignore
		let kept = (^find ($h.d | path join tmp) -mindepth 1 | lines | each {|n| $n | path relative-to $h.d })
		{ok: (($h.d | path join started | path exists) and ($kept | is-empty)), said: $"started: (($h.d | path join started) | path exists); tmp holds: ($kept | to nuon)"}
	}
	let h = (do $hooked orphan "touch started\nsleep 30\n")
	let k = (do $orphaned $h)
	check "a SIGTERM to the group after the reader of the output is gone leaves no file" $k.ok --said $k.said
	# A signal while the clean-up is removing the folder. rm is slowed and writes the marker rmstarted, and the signal waits for it, so a slow runner
	# cannot pass without testing anything. A recipe whose signal traps only exit (b301a2892) abandons the removal here. Taking the ignore out of the clean-up does not fail a case:
	# each signal's own trap removes again, so the ignore only keeps rm itself from being killed.
	let slowed = {|name: string, hook: string, script: string|
		let h = (do $hooked $name $hook)
		"#!/bin/sh\ntouch rmstarted\nsleep 1\nexec /bin/rm \"$@\"\n" | save --force ($h.d | path join bin rm)
		^chmod +x ($h.d | path join bin rm)
		^rm -f ($h.d | path join bin cat)
		with-env {TMPDIR: ($h.d | path join tmp), NU: $nu.current-exe, PATH: ($env.PATH | prepend ($h.d | path join bin))} { cd $h.d; ^bash -c $script | complete } | ignore
		let kept = (^find ($h.d | path join tmp) -mindepth 1 | lines | each {|n| $n | path relative-to $h.d })
		let began = (($h.d | path join rmstarted) | path exists)
		{ok: ($began and ($kept | is-empty)), said: $"rm started: ($began); tmp holds: ($kept | to nuon)"}
	}
	let wait_rm = 'i=0; while [ ! -e rmstarted ] && [ $i -lt 100 ]; do sleep 0.1; i=$((i+1)); done'
	let poll = 'i=0; while [ -n "$(ls tmp)" ] && [ $i -lt 100 ]; do sleep 0.1; i=$((i+1)); done'
	let launch = 'set -m; "$NU" run.nu & p=$!; i=0; while [ ! -e started ] && [ $i -lt 100 ]; do sleep 0.1; i=$((i+1)); done'
	let k = (do $slowed twice "touch started\nsleep 30\n" $"($launch); kill -TERM -$p; ($wait_rm); kill -TERM -$p; wait $p; ($poll)")
	check "a second SIGTERM while the folder is being removed leaves no file" $k.ok --said $k.said
	let k = (do $slowed late "touch started\nsleep 2\n" $"($launch); ($wait_rm); kill -TERM -$p; wait $p; ($poll)")
	check "a SIGTERM while the folder is being removed after the hook has ended leaves no file" $k.ok --said $k.said
	cd $start
	rm --recursive --force $root
}
