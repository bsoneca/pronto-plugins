# The environment variables GlitchTip's pinned version reads and the ones it retired, written to
# errors/test/glitchtip_env.json for metal_test.nu to hold errors/metal.nu to. Run it again, with the
# new version, whenever metal.nu's image tag changes:
#   ./saytw --script tools.nu nu errors/test/glitchtip_env.nu 7.0.0
# It reads glitchtip/settings.py (every name its `env` and `os.environ` read) and glitchtip/startup.py
# (RETIRED_ENV_VARS) at that tag of GlitchTip's backend. A name read anywhere else (another module, the
# Rust ingest, bin/start.sh) is not found: add it by hand and say where it is read.
def main [version: string] {
	let raw = {|file: string| http get $"https://gitlab.com/glitchtip/glitchtip-backend/-/raw/v($version)/glitchtip/($file)" }
	let settings = (do $raw settings.py)
	let startup = (do $raw startup.py)
	let n = '([A-Z][A-Z0-9_]*)'
	{
		version: $version
		known: ([
			# env("X"), env.int("X"), and a call wrapped onto the next line
			...($settings | parse --regex ('\benv(?:\.\w+)?\(\s*"' ++ $n ++ '"'))
			# the defaults handed to environ.Env(X=(type, default))
			...($settings | parse --regex ('(?m)^    ' ++ $n ++ '=\('))
			# os.getenv("X"), os.environ.get("X"), os.environ["X"], "X" in os.environ
			...($settings | parse --regex ('os\.(?:getenv|environ\.get|environ)[(\[]\s*"' ++ $n ++ '"'))
			...($settings | parse --regex ('"' ++ $n ++ '" in os\.environ'))
		] | get capture0 | uniq | sort)
		retired: ($startup | parse --regex ('(?m)^    "' ++ $n ++ '": \(') | get capture0 | sort)
	} | to json --indent 1 | $in ++ "\n" | save --force ($env.FILE_PWD | path join glitchtip_env.json)
}
