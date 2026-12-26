# age's key tools for the post-quantum identities (PRONTO-3862): age v1.3.1's `age-keygen`, fetched once into
# ${XDG_CACHE_HOME:-~/.cache}/pronto/age/ and checked against the sha256 below, as sops.nu does for sops. sops v3.13.3
# embeds the same age (1.3.1), so an `age1pq1...` recipient (ML-KEM-768 + X25519 hybrid) made here is one sops encrypts to.

const age_version = "v1.3.1"
# The release tarballs' sha256, as GitHub publishes them for each asset (checked against the downloads too).
const tarball_sha256 = {
	"darwin-amd64": "2b233301ad21ab7b1eabd9ae1198a164005fa4928fcdd745d47c39f8593209d7"
	"darwin-arm64": "01120ea2cbf0463d4c6bd767f99f3271bbed1cdc8a9aa718a76ba1fe4f01998b"
	"linux-amd64": "bdc69c09cbdd6cf8b1f333d372a1f58247b3a33146406333e30c0f26e8f51377"
	"linux-arm64": "c6878a324421b69e3e20b00ba17c04bc5c6dab0030cfe55bf8f68fa8d9e9093a"
}
# The extracted age-keygen's sha256: what the cache is checked against before each use, so a cached file is never trusted unchecked.
const keygen_sha256 = {
	"darwin-amd64": "cc40c527f3d3bd15018f29d08298f72ba529770ad99449a466de7c34cc914dee"
	"darwin-arm64": "37c4b509d86f233d8dd065f5a905e11d2e1d5549d59445a9bc52da9235a622ad"
	"linux-amd64": "c56ef69834e18ca4d3b953117f4481522c35fb6862a5d2871685aa4685893664"
	"linux-arm64": "8d6ae68268f2ba9f469a85e460a7e9bb3218c451db050e29c294d6d1bcac2dbd"
}

export def age-keygen-bin []: nothing -> string {
	let os = if $nu.os-info.name == "macos" { "darwin" } else { "linux" }
	let arch = if $nu.os-info.arch in ["aarch64" "arm64"] { "arm64" } else { "amd64" }
	let platform = $"($os)-($arch)"
	let want = ($keygen_sha256 | get $platform)
	let cache = ($env.XDG_CACHE_HOME? | default ($env.HOME | path join ".cache") | path join pronto age)
	let bin = ($cache | path join $"age-keygen-($age_version).($platform)")
	if ($bin | path exists) and ((open --raw $bin | hash sha256) == $want) { return $bin }
	mkdir $cache
	let work = (mktemp --directory --tmpdir-path $cache fetch.XXXXXX)
	let tarball = ($work | path join age.tar.gz)
	let url = $"https://github.com/FiloSottile/age/releases/download/($age_version)/age-($age_version)-($platform).tar.gz"
	let got = (do { ^curl -fsSL -o $tarball $url } | complete)
	if $got.exit_code != 0 { rm -rf $work; error make {msg: $"download of ($url) failed: ($got.stderr)"} }
	let have = (open --raw $tarball | hash sha256)
	let want_tar = ($tarball_sha256 | get $platform)
	if $have != $want_tar { rm -rf $work; error make {msg: $"age checksum mismatch for ($url): got ($have), want ($want_tar)"} }
	let un = (do { ^tar -xzf $tarball -C $work age/age-keygen } | complete)
	if $un.exit_code != 0 { rm -rf $work; error make {msg: $"age tarball does not unpack: ($un.stderr)"} }
	let extracted = ($work | path join age age-keygen)
	let have_bin = (open --raw $extracted | hash sha256)
	if $have_bin != $want { rm -rf $work; error make {msg: $"age-keygen checksum mismatch: got ($have_bin), want ($want)"} }
	chmod +x $extracted
	mv -f $extracted $bin
	rm -rf $work
	$bin
}
