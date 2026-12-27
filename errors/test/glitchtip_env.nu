# The environment variables the GlitchTip that errors/metal.nu pins reads, and the ones it retired,
# written to errors/test/glitchtip_env.json for metal_test.nu to hold metal.nu to. The image, digest
# included, is read from metal.nu, and the source is read at its version's tag. Run it again whenever
# metal.nu's image changes:
#   ./saytw --script tools.nu nu errors/test/glitchtip_env.nu
# The list is what a regex finds in glitchtip/settings.py (names given to `env`, `os.getenv` and
# `os.environ`) and glitchtip/startup.py (RETIRED_ENV_VARS). It is not exactly what GlitchTip reads: a
# name read through a helper or in a loop, a `<NAME>_FILE` form, or a name read in another module, the
# Rust ingest or bin/start.sh is not found. One that GlitchTip does read goes into `extra` below, with
# where it is read, so that a rerun keeps it.
const extra = [
]

# The list of names in `settings` and `startup`; it fails on an answer that is not those files.
def build [image: string, settings: string, startup: string] {
	let n = '([A-Z][A-Z0-9_]*)'
	let known = ([
		...($settings | parse --regex ('\benv(?:\.\w+)?\(\s*"' ++ $n ++ '"'))
		...($settings | parse --regex ('os\.(?:getenv|environ\.get|environ)[(\[]\s*"' ++ $n ++ '"'))
		...($settings | parse --regex ('"' ++ $n ++ '" in os\.environ'))
	] | get capture0 | append $extra | uniq | sort)
	let retired = ($startup | parse --regex ('(?m)^    "' ++ $n ++ '": \(') | get capture0 | sort)
	if ($known | length) <= 100 or ($retired | is-empty) {
		error make {msg: $"not GlitchTip's settings.py and startup.py: ($known | length) names it reads, ($retired | length) retired; nothing written"}
	}
	{image: $image, known: $known, retired: $retired}
}

def main [] {
	let image = (open --raw ($env.FILE_PWD | path join ../metal.nu) | parse --regex '(?m)^const glitchtip_image = "(?<image>[^"]+)"' | get image.0)
	let version = ($image | parse --regex 'glitchtip/glitchtip:(?<version>[0-9][^@]*)@sha256:' | get version.0)
	let raw = {|file: string| http get $"https://gitlab.com/glitchtip/glitchtip-backend/-/raw/v($version)/glitchtip/($file)" }
	build $image (do $raw settings.py) (do $raw startup.py) | to json --indent 1 | $in ++ "\n" | save --force ($env.FILE_PWD | path join glitchtip_env.json)
}
