# common/sops.nu and common/secrets/ with no pronto checkout (PRONTO-2085): a SOPS file encrypted for a throwaway age
# identity made here, in a folder that is a git repository holding no tools/secrets, decrypts through common/sops.nu's
# `decrypt` and reads and writes through get.nu, put.nu and get.sh. The real pinned sops and age-keygen run (fetched once
# into ${XDG_CACHE_HOME:-~/.cache}/pronto/, checked against their sha256); SOPS_AGE_KEY is always set, so the Keychain
# is never read, and the identity never leaves this process's memory and the nu children's environment.
#   ./saytw --script tools.nu nu common/secrets/test.nu          (from the repository's root)

use age.nu [age-keygen-bin]
use sops.nu [sops-bin]

def check [what: string, ok: bool] {
	if not $ok { error make {msg: $"common/secrets/test.nu: ($what)"} }
	print $"ok  ($what)"
}

def main [] {
	let here = ($env.PWD | path join common secrets)
	let sops = ($env.PWD | path join common sops.nu)
	let work = (mktemp --directory)
	^git -C $work init -q
	check "the folder holds no pronto tools" (not ($work | path join tools secrets | path exists))

	let keygen = (age-keygen-bin)
	let new_identity = {|| do { ^$keygen } | complete | get stdout | lines | where {|l| $l | str starts-with "AGE-SECRET-KEY-1" } | first }
	let identity = (do $new_identity)
	let recipient = ($identity | do { ^$keygen -y } | str trim)
	let env_key = {SOPS_AGE_KEY: $identity}

	# put.nu encrypts by the .sops.yaml of the directory it runs in, as an app repository's names its recipients.
	$"creation_rules:\n  - path_regex: \\.enc\\.yaml$\n    age: ($recipient)\n" | save ($work | path join .sops.yaml)
	let file = ($work | path join secrets.metal.enc.yaml)
	let plain = "apiVersion: v1\nkind: Secret\nmetadata:\n  name: svc\ntype: Opaque\ndata:\n  TOKEN: dG9rZW4=\n  OTHER: b3RoZXI=\n"
	$plain | ^(sops-bin) encrypt --age $recipient --filename-override $file --input-type yaml --output-type yaml /dev/stdin | save -f $file
	check "the file is encrypted" (not (open --raw $file | str contains "dG9rZW4="))

	# common/sops.nu's decrypt, from a working directory in that repository: its sibling does the work.
	let decrypted = (with-env $env_key { cd $work; ^$nu.current-exe -c $"use ($sops); sops decrypt ($file)" | from yaml })
	check "common/sops.nu decrypts it with no tools/secrets in the checkout" ($decrypted.data == {TOKEN: "dG9rZW4=", OTHER: "b3RoZXI="})
	let manifest = (with-env $env_key { cd $work; ^$nu.current-exe -c $"use ($sops); sops decrypt ($file) | sops secret-manifests svc ns [TOKEN OTHER]" | from yaml })
	check "and its manifests are held to the Secret the service reads" ($manifest.metadata == {name: "svc", namespace: "ns"})
	let missing = (with-env $env_key { cd $work; do { ^$nu.current-exe -c $"use ($sops); sops decrypt ($work | path join absent.enc.yaml)" } | complete })
	check "a file that is not there is refused" ($missing.exit_code != 0 and ($missing.stderr | str contains "no "))

	# get.nu: the value byte for byte; exit 3 for a Secret or a key the file lacks, and for nothing else.
	let get = {|secret: string, key: string| with-env $env_key { do { ^$nu.current-exe ($here | path join get.nu) $file $secret $key } | complete } }
	let token = (do $get svc TOKEN)
	check "get.nu prints one value byte for byte" ($token.exit_code == 0 and $token.stdout == "token")
	check "a key the Secret lacks exits 3" ((do $get svc NOPE).exit_code == 3)
	check "a Secret the file lacks exits 3" ((do $get nope TOKEN).exit_code == 3)
	check "a file that does not decrypt is not 3" ((with-env {SOPS_AGE_KEY: (do $new_identity)} { do { ^$nu.current-exe ($here | path join get.nu) $file svc TOKEN } | complete }).exit_code not-in [0 3])

	# put.nu: a value from stdin, into a Secret the file has and one it lacks, keeping what else it held.
	let put = {|secret: string, key: string, value: string| with-env $env_key { cd $work; $value | do { ^$nu.current-exe ($here | path join put.nu) $file $secret $key } | complete } }
	check "put.nu adds a key to a Secret" ((do $put svc ADDED "a b\nc").exit_code == 0 and (do $get svc ADDED).stdout == "a b\nc")
	check "it keeps the Secret's other keys" ((do $get svc TOKEN).stdout == "token")
	check "put.nu makes a Secret the file lacks" ((do $put fresh K v).exit_code == 0 and (do $get fresh K).stdout == "v" and (do $get svc OTHER).stdout == "other")
	check "put.nu refuses a file that is no secrets file" ((with-env $env_key { cd $work; "x" | do { ^$nu.current-exe ($here | path join put.nu) ($work | path join plain.yaml) s k } | complete }).exit_code != 0)

	# get.sh finds the nu on the PATH.
	let via_sh = (with-env ($env_key | merge {PATH: ($env.PATH | prepend ($nu.current-exe | path dirname))}) { do { ^sh ($here | path join get.sh) $file svc TOKEN } | complete })
	check "get.sh runs get.nu" ($via_sh.exit_code == 0 and $via_sh.stdout == "token")

	rm -rf $work
	print "common/secrets: ok"
}
