# scratch.nu: where the engine's scratch files go: the job runner's own folder when it has one (RUNNER_TEMP, which its cleanup
# reaps after a SIGTERM), else the system's. A lease keeps its TTL as the reaper of what a killed release held; no trap.
# The folder is put into command text elsewhere (buildx's `type=oci,dest=...`), so one that is not an absolute path, or holds a quote, a backtick or a newline, is refused.
export def temp-dir []: nothing -> string {
	let runner = ($env.RUNNER_TEMP? | default "")
	if $runner == "" { return $nu.temp-dir }
	if not ($runner | str starts-with "/") or ($runner =~ "['\"`\n]") {
		error make {msg: $"RUNNER_TEMP must be an absolute path with no quote, backtick or newline in it: ($runner | to json --raw)"}
	}
	$runner
}
