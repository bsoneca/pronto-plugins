# The operator's side of PRONTO-155's secrets: SOPS files encrypted with age for every recipient
# in the repository's .sops.yaml, read on this Mac with its Keychain key (pronto-sops-age). A release
# applies an app's secrets.<environment>.enc.yaml by itself; these are for what no release makes (the
# import from Secret Manager, a Secret wanted before the next release). Moved here from bsoneca/pronto's
# tools/secrets (PRONTO-2085), which keeps what is its own: .sops.yaml, the *.enc.yaml files and the
# command that applies a file over its node's ssh. Nothing here reads a checkout of pronto.

# The sops these plugins pin (getsops v3.13.3), fetched once into ${XDG_CACHE_HOME:-~/.cache}/pronto/sops/
# and checked against the sha256 below before it is used.
const sops_version = "v3.13.3"
const sops_sha256 = {
	"darwin.amd64": "42162d5cef10b74fcf80a045a70e658d7ce6e63d6ea1be6f347e44015714468d"
	"darwin.arm64": "b97c0d434aab577dc40310e8d22ff9e45eef4c80638ab978daae9b4681c59286"
	"linux.amd64": "e5bec3346a873ae91d871550f3e698c1aad962aff462a080e40f25fde17fef6b"
	"linux.arm64": "53b0abacd38ef1b12a66d6c100956691b9cefce018d91f81e73ddf7438b94d77"
}

export def sops-bin []: nothing -> string {
	let os = if $nu.os-info.name == "macos" { "darwin" } else { "linux" }
	let arch = if $nu.os-info.arch in ["aarch64" "arm64"] { "arm64" } else { "amd64" }
	let platform = $"($os).($arch)"
	let want = ($sops_sha256 | get $platform)
	let cache = ($env.XDG_CACHE_HOME? | default ($env.HOME | path join ".cache") | path join pronto sops)
	let bin = ($cache | path join $"sops-($sops_version).($platform)")
	if ($bin | path exists) and ((open --raw $bin | hash sha256) == $want) { return $bin }
	mkdir $cache
	let tmp = (mktemp --tmpdir-path $cache sops.XXXXXX)
	let url = $"https://github.com/getsops/sops/releases/download/($sops_version)/sops-($sops_version).($platform)"
	let got = (do { ^curl -fsSL -o $tmp $url } | complete)
	if $got.exit_code != 0 { rm -f $tmp; error make {msg: $"download of ($url) failed: ($got.stderr)"} }
	let have = (open --raw $tmp | hash sha256)
	if $have != $want { rm -f $tmp; error make {msg: $"sops checksum mismatch for ($url): got ($have), want ($want)"} }
	chmod +x $tmp
	mv -f $tmp $bin
	$bin
}

# The Keychain items this Mac's age identities live in. The classical X25519 one is read by the node engine too
# (node/engine/release.nu); the post-quantum one (PRONTO-3862) is made by pronto's tools/secrets/pq-keygen.nu.
export const classic_service = "pronto-sops-age"
export const pq_service = "pronto-sops-age-pq"

# The Keychain item's value, or null when there is none (security's errSecItemNotFound, exit 44); any other failure (access
# denied, a locked or broken keychain) is an error, never read as "absent", so age-key never goes on with half the identities
# and pq-keygen never takes a failed read for leave to make a new one. One line, as stored. `keychain` is
# a keychain file to look in (a test's throwaway one); the default search list when empty.
export def keychain-item [service: string, keychain: string = ""]: nothing -> any {
	let tail = if $keychain == "" { [] } else { [$keychain] }
	let r = (do { ^security find-generic-password -s $service -w ...$tail } | complete)
	if $r.exit_code == 44 { return null }
	if $r.exit_code != 0 { error make {msg: $"the Keychain item ($service) could not be read \(security exit ($r.exit_code)\)"} }
	$r.stdout | str trim
}

# Store a value as a generic-password item of account "pronto" without it being in any process's argv (`ps` shows every
# argument of every process): `security -i` reads its commands from stdin, so the value travels in a pipe only. The value
# must be one plain token (no space, quote or backslash), as an age identity is; anything else is refused, not mis-parsed.
export def keychain-add [service: string, value: string, keychain: string = ""] {
	if ($value | is-empty) or ($value =~ r#'[\s"\\']'#) { error make {msg: "keychain-add: the value is not a single plain token"} }
	if ($service | is-empty) or ($service =~ r#'[\s"\\']'#) or ($keychain =~ r#'[\s"\\']'#) { error make {msg: "keychain-add: the service or keychain is not a single plain token"} }
	let tail = if $keychain == "" { "" } else { $" \"($keychain)\"" }
	let r = ($"add-generic-password -a pronto -s ($service) -w ($value)($tail)\n" | do { ^security -i } | complete)
	# security -i may report a failed command on its output and not in its exit status: the item must read back as stored.
	if $r.exit_code != 0 or (keychain-item $service $keychain) != $value { error make {msg: $"could not store the Keychain item ($service)"} }
}

# The age identities of this Mac, one per line, for SOPS_AGE_KEY (sops reads every line): the classical item, then the
# post-quantum one when it exists (PRONTO-3862). A SOPS_AGE_KEY already set wins. A missing post-quantum item is not an
# error; a missing classical one is, unless the post-quantum one is there, so the cut-over (no classical recipient left)
# works with the post-quantum item alone.
export def age-key [--keychain: string = ""]: nothing -> string {
	if ($env.SOPS_AGE_KEY? | is-not-empty) { return $env.SOPS_AGE_KEY }
	let keys = ([(keychain-item $classic_service $keychain) (keychain-item $pq_service $keychain)] | where {|k| $k != null and ($k | is-not-empty) })
	if ($keys | is-empty) { error make {msg: "no Keychain item pronto-sops-age on this Mac (and no SOPS_AGE_KEY)"} }
	$keys | str join "\n"
}

# The file's Secrets, decrypted, as YAML text: kept in memory, piped on, never saved.
export def decrypt [file: string]: nothing -> string {
	let bin = (sops-bin)
	with-env {SOPS_AGE_KEY: (age-key)} { ^$bin -d $file }
}
