# push.nu: the node engine's build. The images are built by the node's operator buildkitd and pushed by
# it to the node's own registry (127.0.0.1:5000 as the node names it): `docker buildx bake --push` on the
# Mac with a buildx `remote` builder at the buildkitd's unix socket, which tunnel.nu forwards over the release's
# ssh. No Docker daemon is asked: the Mac holds only the docker CLI with its buildx plugin, in a
# DOCKER_CONFIG of the release's own, so nothing of it is left in ~/.docker.
#
# The build context is the app as git sees it (what a clone has, minus the `.certs/` a machine's setup
# issued), staged in a scratch folder: buildx sends a local context from the client, and the whole folder
# would carry node_modules and keys into the upload. Images are not reused by source key: an unchanged
# service is a cache hit in the buildkitd, and a reproducible build pushes the digest it pushed before.
# The upload itself is incremental (PRONTO-5258): the buildkitd keeps the last context an app uploaded and takes only what differs
# in size or modification time, under a key made of the staged folder's name (`app` for every app) and an identity (`upload-id`)
# this engine keeps for each app and preview, and the staged files' times are made from their content (`stage-context`).
#
# `build.builder: "local"` (schema/node.cue) builds on the Mac instead: `build-local` bakes each service as an OCI archive on a
# persistent buildx docker-container builder, before any tunnel is open, and `push-built` pushes the archives with crane through
# the tunnel's registry port, the same tags, the same lost-image check and retry (a digest of an app's first local build differs from its node-built one: another BuildKit, so its Deployments roll once). The node builds nothing.

use scratch.nu
use layout.nu
use build.nu [stamp]
use render.nu
export use render.nu [nearest-on-path]
use runtime.nu
use registry.nu
use tenant.nu
use tunnel.nu

# The buildx plugin the app's mise pins: `docker-buildx`, `docker-cli-plugin-docker-buildx` (what aqua names
# docker/buildx's binary), or `buildx`. The one whose folder comes first on the PATH wins, not the first
# name tried: mise puts the app's pin ahead of the machine's, and a Homebrew `docker-buildx` (built with
# whatever Go is current, 0.38.0 with Go 1.27) must not shadow the pinned `docker-cli-plugin-docker-buildx`.
export def buildx-binary []: nothing -> string {
	let found = ([docker-buildx docker-cli-plugin-docker-buildx buildx] | each {|n| which --all $n } | flatten | get path | uniq)
	if ($found | is-not-empty) { return (nearest-on-path $found $env.PATH) }
	# none on the PATH: the plugin Docker itself installed (a builder image puts it in /usr/local/lib/docker/cli-plugins), found as `docker` finds it
	let dirs = ($env.PRONTO_DOCKER_PLUGIN_DIRS? | default "/usr/local/lib/docker/cli-plugins:/usr/lib/docker/cli-plugins:/usr/libexec/docker/cli-plugins:/usr/local/libexec/docker/cli-plugins" | split row ":")
	let installed = ($dirs | each {|d| $d | path join docker-buildx } | where {|p| ($p | path type) == "file" })
	if ($installed | is-empty) { error make {msg: "missing on the PATH: docker-buildx, and not in Docker's plugin folders: the app's mise pins it (github:docker/buildx), see node/README.md"} }
	$installed | first
}

# What the failed step printed: BuildKit's plain progress prefixes every line of a step with its number, and
# the error text that follows is the Dockerfile's own lines, which push the step's output out of a tail.
def failed-step [output: string]: nothing -> string {
	let lines = ($output | lines)
	let hit = ($lines | where {|l| $l =~ '^#[0-9]+ ERROR' } | first 1)
	if ($hit | is-empty) { return "" }
	let id = ($hit | first | parse --regex '^#(?<id>[0-9]+) ERROR' | get id.0)
	$"\nthe failed step, #($id):\n(($lines | where {|l| $l starts-with $"#($id) " } | last 30 | str join (char nl)))"
}

# Said after a failed bake whose session broke: buildx sends the Dockerfile's COPY sources to the buildkitd
# as gRPC header values, one per path (~7,900 for aprende's served image), and a buildx built with Go 1.27
# (Homebrew's 0.38.0, official 0.39.0) refuses more than 500 of them: 431, or a GOAWAY PROTOCOL_ERROR.
def buildx-hint [output: string]: nothing -> string {
	if not ($output =~ 'PROTOCOL_ERROR|431 \(Request Header Fields Too Large\)|Request Header Field') { return "" }
	$"\nthe session between buildx and the buildkitd broke: the Dockerfile's COPY sources travel as header values and a buildx built with Go 1.27 caps them at 500. buildx here: (buildx-binary), see node/README.md \(pin github:docker/buildx 0.39.1\)."
}

# Each service's OCI archive (`<out>/<svc>.tar`, what a bake with `output=type=oci` wrote) extracted and pushed with crane to
# `<registry>/<repo>:<tag>`. Answers [{svc, repo, digest}], the digest being the one crane reports for what it pushed.
def push-archives [out: string, registry: string, items: list, tag: string, renew: closure]: nothing -> list {
	# a loop, not `each`: an error raised in a closure reaches the caller as "Eval block failed", without its message
	mut pushed = []
	for i in $items {
		do $renew
		let layout = ($out | path join $i.svc)
		mkdir $layout
		^tar -xf ($out | path join $"($i.svc).tar") -C $layout
		let r = (^crane push --insecure $layout $"($registry)/($i.repo):($tag)" | complete)
		if $r.exit_code != 0 { error make {msg: $"crane push of ($i.repo) to the node's registry failed: ($r.stderr | str trim)"} }
		let digest = ($"($r.stdout)($r.stderr)" | lines | each {|l| $l | parse --regex '@(?<d>sha256:[0-9a-f]{64})' | get -o d.0 } | compact | last)
		$pushed = ($pushed | append {svc: $i.svc, repo: $i.repo, digest: $digest})
	}
	$pushed
}

# What a build answers: {<svc>: {tag, digest}} from [{svc, repo, digest}], the database's tag being its Postgres major (CloudNativePG reads
# it as one), every other service's `tag`.
def built-record [built: list, registry: string, tag: string]: nothing -> record {
	$built | each {|b|
		let final = if $b.svc == "database" { render database-tag $registry $b.repo $b.digest } else { $tag }
		[$b.svc {tag: $final, digest: $b.digest}]
	} | into record
}

# No bake of a release reads or writes a remote build cache: pronto 1.54's bayt names Depot's registry in every target's
# x-bake cache-from and cache-to, which a release machine holds no token for (a 401 fails the bake, PRONTO-740). The
# builders keep their own layer cache; these empty the lists bake would otherwise take from the compose project.
const no_remote_cache = ["--set" "*.cache-from=" "--set" "*.cache-to="]

# How long one batch of the node's bake may run. A frontend that starts and never speaks has no timer in the builder, and a release job has none
# either, so without this a stuck bake holds the release for as long as the job lives.
# 55 minutes, not 60: the registry lease holds 3600 s and a renewal is refused within 30 s of its end, so a batch that ran to 60 minutes would push its images
# and then fail at the next renewal. The limit and that margin must fit inside the lease, with room for the renewal before the try (a case holds it).
export const bake_limit = 55min

# Runs `bash -c` of this on a command, as `bounded <seconds> <flag file> <command...>`: the command in a process group of its own (job control), its stdin
# and both of its outputs as they come, then one last line, `@@bounded <exit code> <1 when the limit stopped it>`. After the limit the group
# is sent TERM, then KILL; when the command ends, however it ends, the group is sent KILL once more, so nothing it started outlives it.
# The flag file the limit's timer writes is made by the caller, in the runner's temp folder, before anything starts: a wrapper that finds it not writable starts nothing and answers `@@bounded 70 0` (a caller that cannot make it gets an error instead, naming the folder). The traps are set
# before the command starts. A TERM, INT or HUP to this shell (a cancelled job) stops the command's group and the timer's the same way.
# The timer holds none of the wrapper's pipes, and ticks each second: when the wrapper or its parent is gone (the release was killed) it
# stops the command's group itself, which job control moved out of the parent's group.
export const bounded_sh = r#'
limit=$1; flag=$2; shift 2
[ -w "$flag" ] || { printf '\n@@bounded 70 0\n'; exit 70; }
exec 2>/dev/null
pid=; timer=; me=$$; parent=$PPID
cleanup() { [ -z "$timer" ] || kill -KILL -- "-$timer"; [ -z "$pid" ] || kill -KILL -- "-$pid"; }
trap '[ -z "$pid" ] || kill -TERM -- "-$pid"; [ -z "$pid" ] || { ( sleep 5; kill -KILL -- "-$pid" ) </dev/null >/dev/null 2>&1 & k=$!; wait "$pid"; kill -KILL "$k"; }; cleanup; rm -f "$flag"; printf "\n@@bounded 143 0\n"; exit 143' TERM INT HUP
set -m
"$@" 2>&1 &
pid=$!
(
	i=0
	while [ "$i" -lt "$limit" ]; do
		sleep 1; i=$((i + 1))
		if ! kill -0 "$me" || ! kill -0 "$parent"; then kill -TERM -- "-$pid"; sleep 5; kill -KILL -- "-$pid"; rm -f "$flag"; exit; fi
	done
	echo 1 > "$flag"; kill -TERM -- "-$pid"; sleep 5; kill -KILL -- "-$pid"
) </dev/null >/dev/null 2>&1 &
timer=$!
wait "$pid"; rc=$?
cleanup
timed=0; [ -s "$flag" ] && timed=1
rm -f "$flag"
printf '\n@@bounded %s %s\n' "$rc" "$timed"
'#

# `command` (its first word the program) run through `bounded_sh` in the current folder, `input` on its stdin, each line of its output printed on stderr
# as it arrives, behind the release's own clock, and inside a collapsed group of the job's log when it runs in one. Answers
# {exit_code, timed_out, output}; `exit_code` is whatever the command returned (a signal's 128 + number after the limit stopped it, 70 when the
# wrapper found its flag file not writable and started nothing): trust `timed_out`, not the number, to know the limit did it.
export def run-bounded [limit: duration, input: string, command: list<string>]: nothing -> record {
	let flag = try {
		mktemp --tmpdir-path (scratch temp-dir) bounded.XXXXXX | str trim
	} catch {|e| error make {msg: $"the bake's limit needs a scratch file in ((scratch temp-dir)), which cannot be used: ($e.msg)"} }
	try {
		let group = ($env.GITHUB_ACTIONS? | is-not-empty)
		if $group { print -e $"::group::(($command | first 3 | str join ' '))" }
		let lines = ($input | ^bash -c $bounded_sh bounded ($limit / 1sec | into int | into string) $flag ...$command | lines | each {|l|
			if not ($l | str starts-with "@@bounded ") { print -e $"(stamp) ($l | str replace -a (char cr) '')" }
			$l
		})
		if $group { print -e "::endgroup::" }
		let verdict = ($lines | where {|l| $l | str starts-with "@@bounded " } | last 1)
		if ($verdict | is-empty) { return {exit_code: 1, timed_out: false, output: ($lines | str join (char nl))} }
		let v = ($verdict | first | split row " ")
		let out = ($lines | where {|l| not ($l | str starts-with "@@bounded ") })
		{exit_code: ($v | get 1 | into int), timed_out: (($v | get 2) == "1"), output: (($out | if ($in | last 1 | first | default "") == "" { $in | drop 1 } else { $in }) | str join (char nl))}
	} finally {
		rm -f $flag
	}
}

# The folder the local builder's docker config lives in: stable, so the builder (its container and its layer cache) outlives a release.
def local-home []: nothing -> string {
	$env.PRONTO_NODE_BUILD_HOME? | default ($env.XDG_CACHE_HOME? | default ($env.HOME | path join ".cache") | path join "pronto-node-build")
}

# The name of the persistent local builder.
const local_builder = "pronto-node-build"

# The BuildKit the builder runs, pinned (the node's own is v0.29): a moving tag would move every digest.
const local_buildkit = "moby/buildkit:v0.29.0@sha256:0039c1d47e8748b5afea56f4e85f14febaf34452bd99d9552d2daa82262b5cc5"

# `body` run with the local buildx builder (a `docker-container` builder on the current docker context, created when missing, and kept):
# `{|builder| ... }`. The docker config is the engine's own (the pinned buildx plugin), with the registry credentials helper of the
# user's own config and the current context's daemon, so nothing of it is left in ~/.docker.
export def with-local-builder [platform: string, body: closure]: nothing -> any {
	let plugin = (buildx-binary)
	let home = (local-home)
	let config = ($home | path join docker)
	mkdir ($config | path join cli-plugins)
	# Two releases on one Mac share this folder: the link is made only when it differs, through a temp name and an atomic `mv`.
	let link = ($config | path join cli-plugins docker-buildx)
	if (try { ^readlink $link | str trim } catch { "" }) != $plugin {
		let tmp = $"($link).(random chars --length 8)"
		^ln -s $plugin $tmp
		^mv -f $tmp $link
	}
	# the daemon the current context names, read before DOCKER_CONFIG moves; a DOCKER_HOST already set wins
	let ctx = if ($env.DOCKER_HOST? | is-not-empty) { {} } else {
		let h = (^docker context inspect --format '{{.Endpoints.docker.Host}}' | complete)
		if $h.exit_code == 0 and ($h.stdout | str trim | is-not-empty) { {DOCKER_HOST: ($h.stdout | str trim)} } else { {} }
	}
	# base images pull with the user's credentials helper, never with a secret copied here
	let mine = ($env.DOCKER_CONFIG? | default ($env.HOME | path join ".docker") | path join config.json)
	if not ($config | path join config.json | path exists) and ($mine | path exists) {
		let c = (try { open $mine } catch { {} })
		let tmp = ($config | path join $"config.json.(random chars --length 8)")
		mut keep = {}
		for k in [credsStore credHelpers] { if ($c | get -o $k) != null { $keep = ($keep | insert $k ($c | get $k)) } }
		$keep | to json | save -f $tmp
		^mv -f $tmp ($config | path join config.json)
	}
	with-env ({DOCKER_CONFIG: $config} | merge $ctx) {
		let v = (^docker buildx version | complete)
		if $v.exit_code != 0 { error make {msg: $"docker buildx does not run with ($plugin): ($v.stderr | str trim)"} }
		print -e $"node: (stamp) buildx ($v.stdout | str trim) at ($plugin), building here"
		let up = (^docker buildx inspect $local_builder --bootstrap | complete)
		let up = if $up.exit_code == 0 { $up } else {
			# a builder whose daemon is gone is dropped before it is made again (its failure is no matter); another release may make it
			# at the same moment: an existing instance is there, which is what is wanted
			do { ^docker buildx rm $local_builder } | complete | ignore
			let c = (^docker buildx create --name $local_builder --driver docker-container --driver-opt $"image=($local_buildkit)" | complete)
			if $c.exit_code != 0 and not ($c.stderr | str contains "existing instance") { error make {msg: $"docker buildx create of the local builder ($local_builder) failed: ($c.stderr | str trim); the Mac needs a running Docker daemon \(colima, Docker Desktop\)"} }
			let again = (^docker buildx inspect $local_builder --bootstrap | complete)
			if $again.exit_code != 0 { error make {msg: $"the local builder ($local_builder) does not start: ($again.stderr | str trim)"} }
			$again
		}
		let have = ($up.stdout | lines | where {|l| $l starts-with "Platforms:" } | each {|l| $l | str replace "Platforms:" "" | split row "," | each {|p| $p | str trim } } | flatten)
		if $platform not-in $have { error make {msg: $"the local builder ($local_builder) builds for ($have | str join ', '), not ($platform): the node runs ($platform), so a Mac without its emulation cannot build for it here"} }
		do $body $local_builder
	}
}

# `build.builder: "local"`: builds the services' images here, as OCI archives, and pushes nothing (`push-built` does). Answers what the
# push needs: {work, out, base}: the scratch folder (`discard-local` removes it), the archives' folder and the database's base the stage
# copies onto (or null). Run before any tunnel or registry lease: a slow build holds neither.
export def build-local [app_dir: string, node: record, services: list<string>, tag: string]: nothing -> record {
	let app = $node.name
	let host = $node.build.registry.host
	let odd = ($services | where {|s| not ($s =~ '^[a-z0-9]([-a-z0-9]*[a-z0-9])?$') })
	if ($odd | is-not-empty) { error make {msg: $"a build's targets are service names: ($odd | length) of them are not \(lowercase letters, digits and '-'\)"} }
	let dir = ($app_dir | path expand)
	let work = (mktemp -d --tmpdir-path (scratch temp-dir) node-build.XXXXXX | str trim | path expand)
	try {
		let staged = ($work | path join app)
		let count = (stage-context $dir $work $staged $node.build.include).count
		verify-door-guard $staged $services
		let kib = (^du -sk $staged | split row "\t" | first | into int)
		print $"node: (stamp) build context: ($count) files, ($kib) KiB"
		let compose = (render compose-run $staged --profile "*" config)
		if $compose.exit_code != 0 { error make {msg: $"docker compose config failed in ($dir): ($compose.stderr | str trim)"} }
		runtime release-tree $compose.stdout | save -f ($work | path join release.compose.yaml)
		let out = ($work | path join oci)
		mkdir $out
		let sets = ($services | each {|s| ["--set" $"($s).tags=($host)/($app)-($s):($tag)" "--set" $"($s).output=type=oci,dest=($out)/($s).tar"] } | flatten)
		with-local-builder $node.environment.platform {|builder|
			with-env {SOURCE_DATE_EPOCH: "0"} {
				let r = (do { cd $staged; open --raw ($work | path join release.compose.yaml) | ^docker buildx bake -f - --builder $builder --provenance=false --progress=plain $"--allow=fs.read=($staged)" $"--allow=fs.write=($out)" --set $"*.platform=($node.environment.platform)" ...$no_remote_cache ...$sets -- ...$services } | complete)
				if $r.exit_code != 0 { error make {msg: $"docker buildx bake on the local builder failed:\n(($r.stdout + $r.stderr) | lines | last 40 | str join (char nl))(failed-step ($r.stdout + $r.stderr))(buildx-hint ($r.stdout + $r.stderr))"} }
			}
		}
		{work: $work, out: $out, base: (if "database" in $services { $compose.stdout | render database-base } else { null })}
	} catch {|e|
		rm -rf $work
		error make $e.raw
	}
}

# The scratch folder of a local build, removed (a null build has none).
export def discard-local [built: any] {
	if $built != null { rm -rf $built.work }
}

# Pushes what `build-local` built to the node's registry (through the tunnel's `fwd.registry`), tagged `tag`: crane push per service, the
# database's base copied beside them, then each pushed manifest, config and layer asked of the registry (PRONTO-1868: a stale blob cache takes a
# reproducible push as already there). The first miss restarts the registry (`lease` is this release's own) and pushes once more. Answers
# {<svc>: {tag, digest}}, as `images` does.
export def push-built [built: record, node: record, fwd: record, services: list<string>, tag: string, lease: string = ""]: nothing -> record {
	let app = $node.name
	let registry = $"127.0.0.1:($fwd.registry)"
	# the release's lease renewed before each archive and before the base copy: a push of many images can outlive the hold (nothing when there is no lease)
	let renew = {|| if $lease != "" { registry lease-renew-tries $node.build $lease } }
	mut result = {}
	for attempt in 1..2 {
		let pushed = (push-archives $built.out $registry ($services | each {|s| {svc: $s, repo: $"($app)-($s)"} }) $tag $renew)
		let lost = (registry lost-images $registry ($pushed | each {|p| {repo: $p.repo, digest: $p.digest} }))
		if ($lost | is-empty) { $result = (built-record $pushed $registry $tag); break }
		let names = ($lost | each {|i| $"($i.repo)@($i.digest)" } | str join ", ")
		if $attempt == 2 { error make {msg: $"registry lost ($names): it still does not serve them after a restart and a second push, so nothing is rolled out"} }
		print -e $"node: (stamp) registry lost ($names) \(a stale blob cache\): restarting the registry and pushing again"
		let why = (registry restart-alone $node.build $lease)
		if $why != "" { error make {msg: $"registry lost ($names): ($why)"} }
	}
	# The primary runs the database's base where the stage only copies files onto it (PRONTO-615).
	if $built.base != null { do $renew }
	if $built.base == null { $result } else { $result | insert "database-base" (render database-base-copy $built.base $app $registry) }
}

# What buildkit keeps of an upload is found by a key made of the source's name, a hint and the session's shared key (buildkit's source/local
# `snapshot`), and buildx makes that shared key from the context folder's base name (`app`, whatever the app) and a node ID: the contents of
# `.buildNodeID` in its config folder, which it makes at random when the file is missing. A config folder of the release's own therefore
# starts every release from nothing. This engine keeps one ID for each app (and one for each of its previews, so that production and a
# preview never share an upload), in the engine's own folder, and hands a release only that file: the credentials, the builders and the rest
# of the config stay the release's.
#
# An ID is lent to one release at a time. A release TAKES it out of the folder when it starts and puts it back only when its build ended well
# (`keep-upload-id`): a release that is cut short (the buildkitd killed in the middle of an upload can leave what it saved under the key holding
# a new file with the old file's content hash) never lends its ID again, the next release starts from a new one and uploads in full, and a
# release that starts while another holds the ID starts from a new one too. A retried batch changes the ID for the same reason (`rotate-upload-id`).
const upload_id_form = '^[0-9a-f]{16}$'

# The key an app's upload ID is kept under: the app, and its preview when it is one. A JSON list, so that no app and preview pair spells another's.
export def upload-key [node: record]: nothing -> string {
	[$node.name ($node.preview? | default "")] | to json --raw
}

def fresh-upload-id []: nothing -> string {
	random uuid | str replace -a "-" "" | str substring 0..<16
}

# Where the ID of `key` is kept (a name for a person to read, then a hash of the whole key); it reads the environment, so it runs inside a `try`.
def upload-id-file [key: string]: nothing -> string {
	let name = ($key | str replace -a -r '[^A-Za-z0-9.-]+' '_' | str substring 0..<40)
	(local-home) | path join upload-ids $"($name)-($key | hash sha256 | str substring 0..<16)"
}

# The ID of `key`, taken out of the folder: the stored one when it is whole, else a new one. "" when the folder cannot be used (no HOME, a file
# in its place, no right to write): the release then has no ID of its own and uploads in full. The take is a rename, so of two releases that
# start together only one gets the stored ID. Seen on buildkit 0.35.2: after a SIGKILL a file that had fully arrived kept the old content hash, and
# a Dockerfile that copies that file in a step of its own then shipped the old one, so an ID that went through a kill is never used again.
export def take-upload-id [key: string]: nothing -> string {
	try {
		let file = (upload-id-file $key)
		mkdir ($file | path dirname)
		let taken = $"($file).taken.(random chars --length 8)"
		let moved = (^mv $file $taken | complete)
		let have = if $moved.exit_code == 0 { try { open --raw $taken | str trim } catch { "" } } else { "" }
		if $moved.exit_code == 0 { rm -rf $taken }
		if ($have =~ $upload_id_form) { $have } else { fresh-upload-id }
	} catch {
		""
	}
}

# `id` stored as the ID of `key`, for the next release. Answers whether it is kept.
export def keep-upload-id [key: string, id: string]: nothing -> bool {
	if not ($id =~ $upload_id_form) { return false }
	try {
		let file = (upload-id-file $key)
		mkdir ($file | path dirname)
		let tmp = $"($file).(random chars --length 8)"
		$id | save -f $tmp
		^mv -f $tmp $file
		(open --raw $file | str trim) == $id
	} catch {
		false
	}
}

# The release's own ID, changed: before a batch is baked again (its lost jobs may have ended with the buildkitd or the session cut in the middle of an upload).
def rotate-upload-id [] {
	let home = ($env.BUILDX_CONFIG? | default "")
	if $home == "" { return }
	let file = ($home | path join .buildNodeID)
	if ($file | path type | default "") == "file" { fresh-upload-id | save -f $file }
}

# `body` run with a remote builder at the node's buildkitd, given its name: `{|builder| ... }`. The builder
# and the docker config it lives in belong to this call (`work` holds the config), and go with it.
# With `upload_key` (`upload-key`), buildx's node ID is the one this engine lends for it, so a release uploads what differs from the app's last: it is
# put back when `body` ends well, and not otherwise. A body must RAISE when its build fails; as a second guard, a body that returns a record whose
# `exit_code` is not 0 (a `complete` result) is a failed build too: the ID is not put back, and the result is returned as it is, never raised here.
# Without a key, buildx makes a new ID, and the upload is in full.
export def with-builder [work: string, fwd: record, body: closure, --upload-key: string = ""]: nothing -> any {
	let plugin = (buildx-binary)
	let config = ($work | path join docker)
	mkdir ($config | path join cli-plugins)
	^ln -sf $plugin ($config | path join cli-plugins docker-buildx)
	let builder = $"node-(random chars --length 6 | str lowercase)"
	# buildx's config folder is set here, never left to a BUILDX_CONFIG in the environment: it holds the ID, and nothing else of the user's
	let buildx_home = ($work | path join buildx)
	mkdir $buildx_home
	let id = if $upload_key == "" { "" } else { take-upload-id $upload_key }
	if $upload_key != "" {
		if $id == "" {
			print -e $"node: (stamp) the app's upload identity cannot be read or made: this release sends its build context in full"
		} else {
			$id | save -f ($buildx_home | path join .buildNodeID)
			^chmod 600 ($buildx_home | path join .buildNodeID)
		}
	}
	let result = (with-env {DOCKER_CONFIG: $config, BUILDX_CONFIG: $buildx_home} {
		let v = (^docker buildx version | complete)
		if $v.exit_code != 0 { error make {msg: $"docker buildx does not run with ($plugin): ($v.stderr | str trim)"} }
		print -e $"node: (stamp) buildx ($v.stdout | str trim) at ($plugin)"
		let c = (^docker buildx create --name $builder --driver remote $"unix://($fwd.buildkit)" | complete)
		if $c.exit_code != 0 { error make {msg: $"docker buildx create at the node's buildkitd \(socket ($fwd.buildkit)\): ($c.stderr | str trim)"} }
		try {
			do $body $builder
		} finally {
			do { ^docker buildx rm $builder } | complete | ignore
		}
	})
	# a result that is a record (bodies also return lists, null, a string) with an exit code that is not 0 is a build that failed without raising
	let failed = (($result | describe | str starts-with "record") and (($result.exit_code? | default 0) != 0))
	if $id != "" and not $failed {
		# the ID the release ended with: a retried batch changed it
		let ended = (try { open --raw ($buildx_home | path join .buildNodeID) | str trim } catch { "" })
		if not (keep-upload-id $upload_key $ended) { print -e $"node: (stamp) the app's upload identity could not be kept: the next release sends its build context in full" }
	}
	$result
}

# `with-builder` at a buildkitd's own address (a tenant's build goes to the tenants' sandboxed buildkitd, which no tunnel reaches:
# the builder pod dials its Service), given `{|builder| ... }`; the builder and its docker config belong to this call.
# A tenant's build keeps no upload identity: buildx makes a new one in a config folder of this call's own (set here, so no BUILDX_CONFIG in the
# environment reaches it), and the tenants' buildkitd shares nothing between one build and the next, or between tenants.
export def with-remote-builder [work: string, address: string, body: closure]: nothing -> any {
	let plugin = (buildx-binary)
	let config = ($work | path join docker)
	mkdir ($config | path join cli-plugins)
	^ln -sf $plugin ($config | path join cli-plugins docker-buildx)
	let builder = $"node-(random chars --length 6 | str lowercase)"
	let buildx_home = ($work | path join buildx)
	mkdir $buildx_home
	with-env {DOCKER_CONFIG: $config, BUILDX_CONFIG: $buildx_home} {
		let v = (^docker buildx version | complete)
		if $v.exit_code != 0 { error make {msg: $"docker buildx does not run with ($plugin): ($v.stderr | str trim)"} }
		print -e $"node: (stamp) buildx ($v.stdout | str trim) at ($plugin)"
		let c = (^docker buildx create --name $builder --driver remote $address | complete)
		if $c.exit_code != 0 { error make {msg: $"docker buildx create at the tenants' buildkitd \(($address)\):($c.stderr | str trim)"} }
		try {
			do $body $builder
		} finally {
			do { ^docker buildx rm $builder } | complete | ignore
		}
	}
}

# The platforms the node's buildkitd builds for, read by starting the builder (it answers or fails here).
export def platforms [builder: string]: nothing -> list<string> {
	let r = (^docker buildx inspect $builder --bootstrap | complete)
	if $r.exit_code != 0 { error make {msg: $"the node's buildkitd does not answer: ($r.stderr | str trim)"} }
	$r.stdout | lines | where {|l| $l starts-with "Platforms:" } | each {|l| $l | str replace "Platforms:" "" | split row "," | each {|p| $p | str trim } } | flatten
}

# An untracked file that looks like a secret or a key: decrypted SOPS output, dotenv files, plaintext secrets
# files (SOPS' own `.enc.yaml` are fine), certificates and keys. Tracked files are reviewed; an untracked
# one is whatever the machine holds, so these are never staged.
export def looks-secret [path: string]: nothing -> bool {
	let name = ($path | path basename)
	($name =~ '\.dec\.') or ($name starts-with ".env") or ($name =~ '^secrets.*\.ya?ml$' and not ($name =~ '\.enc\.ya?ml$')) or ($name =~ '\.(pem|key)$')
}

# The app as git sees it, copied under `dest`: every tracked and untracked-but-not-ignored file, none of
# `.certs/`, none that is listed but gone, no untracked file that looks like a secret (said, not silent), and
# the ignored files the app's `build.include` names (generated files its Dockerfiles COPY), which must exist.
#
# Each file's modification time is then made from its content (`set-content-times`; not in a tenant's build, whose Dockerfiles are the
# tenant's own and keep the files' times). The buildkitd takes a file already uploaded as unchanged when its size, its mode, its owner, its
# link target and its time are the same, and never reads its content in that comparison; a checkout, a clone or a generate gives unchanged
# files new times, which would send them all again, and a changed file of the same size and the same time would be missed. With the time a
# function of the content, the same content always has the same time, and changed content has another one, except for a clash of two times
# in about 750 million (practically never, and only for a file of the same size). A link gets its own time, never its target's; folders'
# times are not compared. Every file of the staged tree gets one, found by walking the tree, so a folder `git ls-files` lists whole (a
# nested repository, a submodule) is covered too. Answers {count, timed}: `timed` is whether every staged file got its time; when it is not
# (or in a tenant's build) the release has no stored upload identity, since with the files' own times a changed file could be missed.
# THE LIMIT: these times are not the files' own. Nothing a browser is served shows them when a Dockerfile makes the served files (the
# apps' `served-source` stage `install`s them, without -p, so they carry the time of the build), but a generated Dockerfile that COPYs
# context files straight into a folder its door serves (examples/hello-journeys's caddy image does, with robots.txt, sitemap.xml and its
# docs) shows these times as Last-Modified and in the ETag, and a time that looks old lets a browser keep the file without asking again.
# Such an app has to make those files as `served-source` does.
# Whether `file` (relative to the app) really is under the app's folder: no absolute path, no `..`, and no symlink, in any component, that
# leads out (its real path is under the real root).
export def under-root [root: string, file: string]: nothing -> bool {
	if ($file | str starts-with "/") or ($file | path split | any {|c| $c == ".." }) { return false }
	($root | path join $file | path expand) | str starts-with $"($root)/"
}

export def stage-context [app_dir: string, work: string, dest: string, include: list<string>, --tenant] {
	let root = ($app_dir | path expand)
	let outside = ($include | where {|f| not (under-root $root $f) })
	if ($outside | is-not-empty) { error make {msg: $"build.include names ($outside | str join ', '), which is not under the app's own folder \(an absolute path, a `..`, or a link that leads out\): it is never staged"} }
	let missing = ($include | where {|f| ($app_dir | path join $f | path type) != "file" })
	if ($missing | is-not-empty) { error make {msg: $"build.include names ($missing | str join ', '), which is not a file in ($app_dir): the app's generate writes it"} }
	let secret = ($include | where {|f| looks-secret $f })
	if ($secret | is-not-empty) { error make {msg: $"build.include names ($secret | str join ', '), which looks like a secret and is never staged"} }
	# NUL-separated, so a file name with a newline in it is one name
	let untracked = (do { cd $app_dir; ^git ls-files -z -o --exclude-standard } | split row (char nul) | where {|f| $f != "" })
	let denied = ($untracked | where {|f| looks-secret $f })
	if ($denied | is-not-empty) { print $"node: (stamp) not in the build context, untracked and secret-looking: ($denied | str join ', ')" }
	let files = (do { cd $app_dir; ^git ls-files -z -co --exclude-standard } | split row (char nul) | where {|f| $f != "" }
		| where {|f| not ($f starts-with ".certs/") and ($f not-in $denied) and ($app_dir | path join $f | path exists) }
		| append $include | uniq)
	# A tenant's context is regular files that really are in the app: a link (a tracked one too) never carries what it points at into the build.
	let files = if $tenant { $files | where {|f| ($root | path join $f | path type) == "file" and (under-root $root $f) } } else { $files }
	$"($files | str join (char nul))(char nul)" | save -f ($work | path join files)
	mkdir $dest
	# macOS's bsdtar reads -T's list after every -C: one -C only.
	with-env {COPYFILE_DISABLE: "1"} { ^tar -cf - --null -C $app_dir -T ($work | path join files) | ^tar -xf - -C $dest }
	let timed = if $tenant { false } else {
		let t0 = (date now)
		try {
			let set = (set-content-times $dest)
			print $"node: (stamp) file times set from content: ($set) files in ((date now) - $t0)"
			true
		} catch {|e|
			print -e $"node: (stamp) the staged files keep their own times, so no stored upload identity is used \(a build on the node then sends its whole context; a local build keeps its builder's own ID\): ($e.msg)"
			false
		}
	}
	{count: ($files | length), timed: $timed}
}

# Times are whole seconds from 2001-01-01 up to 2025-01-01 UTC: never 0 or 1 (a file server answers no ETag for those) and never in the future.
const time_floor = 978307200
const time_span = 757382400

# The time, in seconds since the epoch, of a content's git blob id (hex): its first 32 bits folded into the window above.
export def content-time [blob: string]: nothing -> int {
	$time_floor + (($"0x($blob | str substring 0..<8)" | into int) mod $time_span)
}

# Every file and link under `staged` given the time its content makes. A regular file's content is hashed by one `git hash-object` for all of
# them (no repository needed, no filters); a link's own time comes from its target's text, and the file it points to is never touched.
# The times are set by nu itself, with no process for a file. Answers how many it set; an error leaves some of the times as they were.
export def set-content-times [staged: string]: nothing -> int {
	let found = (^find $staged "(" -type f -o -type l ")" -print0 | complete)
	if $found.exit_code != 0 { error make {msg: $"find in the staged folder failed: ($found.stderr | str trim)"} }
	let prefix = ($staged | str length) + 1
	let files = ($found.stdout | split row (char nul) | where {|f| $f != "" } | each {|f| $f | str substring $prefix.. })
	let kinds = ($files | each {|f| {f: $f, kind: ($staged | path join $f | path type)} })
	let regular = ($kinds | where kind == "file" | get f)
	let links = ($kinds | where kind == "symlink" | get f)
	if (($regular | length) + ($links | length)) != ($files | length) { error make {msg: "a staged file is neither a file nor a link"} }
	# `git hash-object --stdin-paths` takes one path a line, and reads one that starts with a quote as C-quoted
	if ($regular | any {|f| ($f =~ '[\r\n]') or ($f | str starts-with '"') }) { error make {msg: "a file name holds a line break or starts with a quote"} }
	let ids = if ($regular | is-empty) { [] } else {
		let r = (do { cd $staged; $regular | str join (char nl) | ^git hash-object --no-filters --stdin-paths } | complete)
		if $r.exit_code != 0 { error make {msg: $"git hash-object failed: ($r.stderr | str trim)"} }
		$r.stdout | lines
	}
	if ($ids | length) != ($regular | length) { error make {msg: $"git hash-object answered ($ids | length) ids for ($regular | length) files"} }
	for e in ($regular | zip $ids) {
		touch -m -c --timestamp ((content-time $e.1) * 1_000_000_000 | into datetime) ($staged | path join $e.0)
	}
	for l in $links {
		let path = ($staged | path join $l)
		touch -m -c -s --timestamp ((content-time (^readlink $path | str trim | hash sha256)) * 1_000_000_000 | into datetime) $path
	}
	($regular | length) + ($links | length)
}

# The door's Caddyfile must carry the Dapr guard doorguard splices in (PRONTO-1307): no public prefix may reach a Dapr API
# path of the sidecar. Verified, never patched: the Caddyfile is generated, so the fix belongs to the app's generate.
# The Caddyfile is where pronto's writer put it, on either layout (layout.nu: docker/Caddyfile, or .pronto/docker/Caddyfile from 1.34). An app that builds a
# door (`caddy` among the services) and has none is refused: the check passed silently on a layout it did not look in, and that is how a door without the
# guard would have shipped. An app with no door has nothing to check.
export def verify-door-guard [staged: string, services: list<string>] {
	let file = (try { layout caddyfile --app $staged } catch { "" })
	if ($file | is-empty) {
		if "caddy" in $services {
			error make {msg: "the app builds a door (a caddy image) but has no docker/Caddyfile (.pronto/docker/Caddyfile from pronto 1.34): the Dapr guard (PRONTO-1307) and the door's bind (PRONTO-669) cannot be checked, so the build is refused. Generate the app, and commit the Caddyfile it writes"}
		}
		return
	}
	let text = (open --raw $file)
	if not ($text | str contains "# PRONTO-1307: no public prefix reaches a Dapr API path of its sidecar") {
		error make {msg: "docker/Caddyfile lacks the Dapr guard (PRONTO-1307): /img, /blobs, /crud and /electric would proxy /v1.0 paths to the sidecar. Add the doorguard plugin (`bin/pronto-doorguard <app-dir>` in pronto-plugins, then the app's generate) and commit the Caddyfile"}
	}
	# A guard whose pattern is case-sensitive is the bypass of PRONTO-916: Caddy's `handle /crud/*` ignores case, so /CRUD/v1.0/metadata reaches the sidecar.
	if not ($text | str contains 'path_regexp daprapi (?i)^/(crud|img|blobs|electric)/v1\.0(-alpha1)?(/|$)') {
		error make {msg: "docker/Caddyfile carries an older Dapr guard whose pattern is case-sensitive (PRONTO-916): /CRUD/v1.0/metadata would reach the sidecar. Refresh the doorguard plugin (`bin/pronto-doorguard <app-dir>`, then the app's generate) and commit the Caddyfile it writes."}
	}
	# PRONTO-669: the door listens on loopback unless PRONTO_DOOR_BIND says otherwise. Asked of caddy, not read off the text: with the
	# variable unset every listener of the adapted config must be 127.0.0.1 or [::1], whatever the Caddyfile's shape (an indented site, a
	# `bind 0.0.0.0` the app carries). The engine's Deployment sets PRONTO_DOOR_BIND=0.0.0.0 (schema/node.cue's #AddUpstreams), so the
	# pod's door is reachable; a door built without doorguard's bind listens on every interface wherever it runs, a LAN included.
	let stray = ($text | lines | where {|l| ($l =~ r#'^\s*["'`]?bind["'`]?(\s|$)'#) and $l != "  bind {$PRONTO_DOOR_BIND:127.0.0.1 [::1]}" })
	if ($stray | is-not-empty) {
		error make {msg: ("docker/Caddyfile has a `bind` line that is not doorguard's (PRONTO-669): `" + ($stray | first | str trim) + "` sets the door's address. Refresh the doorguard plugin (`bin/pronto-doorguard <app-dir>`, then the app's generate) and commit the Caddyfile it writes.")}
	}
	if (which caddy | is-empty) {
		error make {msg: "caddy is not on the PATH: the door check asks it which addresses docker/Caddyfile listens on (PRONTO-669). The app's mise pins it (github:caddyserver/caddy)"}
	}
	# a placeholder with no default (`{$ORIGIN}`) is the image's entrypoint's to fill: any value adapts
	let fill = ($text | parse --regex '\{\$(?<n>[A-Z0-9_]+)\}' | get n | uniq | where {|n| $n != "PRONTO_DOOR_BIND" } | each {|n| $"($n)=x" })
	# Unset, every listener is loopback. Set to 127.0.0.2, every listener is exactly that: a bind that reads another variable
	# (`bind {$LAN:127.0.0.1}`), or none, answers 127.0.0.1 or every interface there and not what the variable says.
	for run in [{set: null, ok: '^((tcp|udp)/)?(127\.0\.0\.1|\[::1\]):[0-9]+(-[0-9]+)?$', what: "unset"}, {set: "127.0.0.2", ok: '^((tcp|udp)/)?127\.0\.0\.2:[0-9]+(-[0-9]+)?$', what: "127.0.0.2"}] {
		let assign = (if $run.set == null { [] } else { [$"PRONTO_DOOR_BIND=($run.set)"] })
		let adapted = (^env -u PRONTO_DOOR_BIND -u PRONTO_FILE_MODE ...$fill ...$assign caddy adapt --config $file --adapter caddyfile | complete)
		if $adapted.exit_code != 0 {
			error make {msg: $"caddy cannot adapt docker/Caddyfile \(PRONTO-669\), so the door's listeners are unknown; doorguard writes sites as `address {` at the start of a line: ($adapted.stderr | lines | last 3 | str join ' ')"}
		}
		let servers = ($adapted.stdout | from json | get -o apps.http.servers | default {} | values)
		# The guard's text can sit in a snippet a released door does not import (pronto 1.66's `(sources-development)`, chosen by PRONTO_FILE_MODE, whose
		# default is release): every server that proxies must hold the guard's matcher in the config a release runs.
		let open_doors = ($servers | where {|v| let j = ($v | to json --raw); ($j | str contains '"handler":"reverse_proxy"') and not ($j | str contains '"name":"daprapi"') })
		if ($open_doors | is-not-empty) {
			error make {msg: ("docker/Caddyfile has the Dapr guard (PRONTO-1307) where a released door does not run it: the door on " + ($open_doors | each {|v| $v.listen? | default [] } | flatten | str join ", ") + " proxies without it. Refresh the doorguard plugin (`bin/pronto-doorguard <app-dir>`, then the app's generate) and commit the Caddyfile it writes")}
		}
		let listens = ($servers | each {|v| $v.listen? | default [] } | flatten)
		let wide = ($listens | where {|a| not ($a =~ $run.ok) })
		if ($listens | is-empty) or ($wide | is-not-empty) {
			error make {msg: ("docker/Caddyfile's door listens beyond what PRONTO_DOOR_BIND says (" + $run.what + ") (PRONTO-669): " + (if ($listens | is-empty) { "it has no listener" } else { $wide | str join ", " }) + ". Refresh the doorguard plugin (`bin/pronto-doorguard <app-dir>`, then the app's generate) and commit the Caddyfile it writes; a site doorguard cannot read (indented, or `bind` set by hand) is written as `address {` at the start of a line.")}
		}
	}
}

# How many targets one bake builds at once (see `images`).
const bake_batch = 6

# The final line buildx prints when the buildkitd no longer knows a job of this build ("no such job <id>"): the connection to it was
# disturbed and it dropped the build's jobs, though it did not restart. Taken from the last line of the output and nowhere else,
# for a build step can print the same words (a step's lines all start with `#<n>`). `target <t>: ` is there only when the bake has more
# than one target (buildx build/build.go:767 and :1053).
# The words come from one error, buildkit v0.35.2's UnknownJobError (solver/errdefs/jobs.go:17-18, code NotFound), made in two places, and a line
# ends on it in two forms (buildx v0.39.1 and buildkit v0.35.2 both; the first of each is a line seen in a release):
#   - The status stream: Solver.Status (solver/llbsolver/solver.go:483, via solver/jobs.go:799) cannot find the job, and the client's
#     Recv of that stream (client/solve.go:406, "failed to receive status") prints the raw gRPC error, `rpc error: code = NotFound desc = `
#     (a stream's error is not converted back: util/grpcerrors/intercept.go:48-54 converts only the opening of one).
#   - The gateway: GatewayForwarder.lookupForwarder (control/gateway/gateway.go:46) cannot find the build, and every call it forwards
#     wraps that as `forwarding <call>` (gateway.go:56-189: 16 unary calls; ExecProcess, a stream, is left out). A unary call's error is converted back (intercept.go:40-46) into
#     `NotFound: <message>` (util/grpcerrors/grpcerrors.go:272-275). buildx's first gateway call is Ping, whose error client/build.go:49-52
#     returns as it is; the errors of the calls after it come out of the build function, which client/build.go:60 wraps in
#     `failed to run Build function: `.
# Another error that holds the words (`failed to solve: ...`, another `forwarding` ending, a call the gateway has not) does not count.
const lost_job_calls = [ResolveImageConfig ResolveSourceMeta Solve ReadFile Evaluate Ping Return Inputs ReadDir StatFile NewContainer ReleaseContainer ReadFileContainer ReadDirContainer StatFileContainer Warn]
# buildx may print `View build details: docker-desktop://...` after the error (util/desktop/desktop.go:40, :80-86, with Docker Desktop's build
# backend on): one such line at the end is dropped before the last line is taken.
def lost-jobs [output: string]: nothing -> bool {
	let all = ($output | lines | each {|l| $l | str replace -a (char cr) '' | str trim } | where {|l| $l != "" })
	let kept = if ($all | is-not-empty) and ($all | last) =~ '^View build details: docker-desktop://\S+$' { $all | drop 1 } else { $all }
	let last = ($kept | last 1)
	let calls = ($lost_job_calls | str join '|')
	let pattern = ('^ERROR: (target [A-Za-z0-9_.-]+: )?(failed to receive status: rpc error: code = NotFound desc = |(failed to run Build function: )?NotFound: forwarding (' + $calls + '): )no such job [A-Za-z0-9]+$')
	($last | is-not-empty) and ($last | first) =~ $pattern
}

# How many times one batch is baked at most when the buildkitd loses its jobs, and how long it waits between two tries.
const bake_tries = 3
const bake_retry_pause = 30sec

# Bakes each of `batches` (lists of targets) in turn on the node's buildkitd, `argv` being `{|metadata-file batch| ...}` the command of one.
# One batch whose bake ends on the lost-jobs line (`lost-jobs`) while the tunnel is still up is baked again after `pause`, up to `bake_tries` in
# all; building again is safe, nothing is deployed yet. Every other failure ends at once, and so does a dead tunnel (its error is the tunnel's to
# say, and a second try over it is useless). `limit` is the one clock of all of a batch's tries and pauses. A batch's metadata file is read only
# after the try that wrote it succeeded; a batch already built is not baked again. Answers {merged: the digests of all batches, output: the lines
# of the batches built and of the failed try}, or fails with the error `images` has always given.
# `renew` (a closure) renews the release's registry lease and is run before every try: the first of each batch and each one after a pause, so a
# batch begins on a hold of its own and a retry never runs on what the batches before it left. A release that cannot renew it (the lease is gone, another
# holds it, or its hold ran out: registry.nu's `lease-renew-tries`: three attempts for an API error, none for a lease lost) fails here, before another build, and says why.
export def bake-batches [work: string, staged: string, fwd: record, batches: list<list<string>>, argv: closure, limit: duration, pause: duration, renew: closure]: nothing -> record {
	mut merged = {}
	mut output = ""
	for batch in ($batches | enumerate) {
		let part = ($work | path join $"meta-($batch.index).json")
		let deadline = ((date now) + $limit)
		mut tries = 0
		mut lost_tail = ""
		loop {
			$tries += 1
			rm -f $part
			let try_number = $tries
			try { do $renew } catch {|e| error make {msg: $"the registry lease could not be renewed before try ($try_number) of batch ($batch.index + 1) of ($batches | length) \(($batch.item | str join ', ')\), so nothing more is built: ($e.msg)"} }
			let left = ($deadline - (date now))
			let rb = if $left < 2sec { {exit_code: 1, timed_out: true, output: ""} } else {
				do { cd $staged; run-bounded $left (open --raw ($work | path join release.compose.yaml)) (do $argv $part $batch.item) }
			}
			let text = ($output + $rb.output + (char nl))
			let tail = ($text | lines | last 40 | str join (char nl))
			if $rb.timed_out { error make {msg: $"docker buildx bake on the node's buildkitd did not finish in ($limit) and was stopped, with everything it had started. No verdict on this batch: nothing from it is confirmed as pushed, and a push may be partly done. The builder may still hold the work; run the release again.(if $lost_tail != '' { $"\nThe batch had already lost its build jobs \(no such job) on try ($tries - 1); that try's last lines:\n($lost_tail)" } else { '' })\n($tail)"} }
			if $rb.exit_code == 0 {
				$merged = ($merged | merge (open $part))
				$output = $text
				break
			}
			if $rb.exit_code == 1 and (lost-jobs $rb.output) and (tunnel alive $fwd.pid) and (tunnel answers $fwd.buildkit) {
				if $tries >= $bake_tries { error make {msg: $"docker buildx bake on the node's buildkitd lost its build jobs \(no such job\) on every one of its ($tries) tries of batch ($batch.index + 1) of ($batches | length) \(($batch.item | str join ', ')\), though the ssh tunnel is still up:\n($tail)"} }
				rotate-upload-id
				print -e $"node: (stamp) batch ($batch.index + 1) of ($batches | length) \(($batch.item | str join ', ')\) lost its build jobs on the buildkitd \(no such job; the ssh tunnel is still up\): baking it again in ($pause), try ($tries + 1) of ($bake_tries)"
				$lost_tail = ($rb.output | lines | last 40 | str join (char nl))
				sleep $pause
			} else {
				error make {msg: $"docker buildx bake on the node's buildkitd failed:\n($tail)(failed-step $text)(buildx-hint $text)"}
			}
		}
	}
	{merged: $merged, output: $output}
}

# Builds the services' images on the node's buildkitd and pushes them to its registry, tagged `tag`
# (`release`, a preview's name, or `check`). Answers {<svc>: {tag, digest}}, the database's tag being
# its Postgres major (CloudNativePG reads it as one). `fwd` is the tunnel's local ports.
export def images [app_dir: string, node: record, fwd: record, services: list<string>, tag: string, lease: string = ""]: nothing -> record {
	let app = $node.name
	let host = $node.build.registry.host
	let dir = ($app_dir | path expand)
	let work = (mktemp -d --tmpdir-path (scratch temp-dir) node-build.XXXXXX | str trim | path expand)
	try {
		let staged = ($work | path join app)
		let ctx = (stage-context $dir $work $staged $node.build.include)
		let count = $ctx.count
		verify-door-guard $staged $services
		let kib = (^du -sk $staged | split row "\t" | first | into int)
		print $"node: (stamp) build context: ($count) files, ($kib) KiB"
		let compose = (render compose-run $staged --profile "*" config)
		if $compose.exit_code != 0 { error make {msg: $"docker compose config failed in ($dir): ($compose.stderr | str trim)"} }
		runtime release-tree $compose.stdout | save -f ($work | path join release.compose.yaml)
		let meta = ($work | path join meta.json)
		# Each service's one output is the registry, named per service as its tags are. The compose project's x-bake.output defaults to a `docker`
		# output, which `--push` would keep and add its own push to: every image would also come down the tunnel as a tar and be loaded into the
		# local daemon.
		let sets = ($services | each {|s| ["--set" $"($s).tags=($host)/($app)-($s):($tag)" "--set" $"($s).output=type=registry"] } | flatten)
		with-builder $work $fwd --upload-key (if $ctx.timed { upload-key $node } else { "" }) {|builder|
			# Bake, then ask the registry for each pushed manifest, config and layer: a registry whose blob descriptor cache outlived a
			# garbage collection takes a reproducible build's push as already there and writes only links (PRONTO-1868), and the pods'
			# pull then fails minutes into the rollout. The first miss restarts the registry (an empty cache; `lease` is this release's own,
			# and no other may be in flight) and bakes once more.
			for attempt in 1..2 {
			with-env {SOURCE_DATE_EPOCH: "0"} {
				# In batches of `bake_batch` targets, not all at once: every target opens its own session to the buildkitd over the one ssh
				# tunnel, each sending its context through it. Eighteen at once on a node under load stretched a context's transfer from 1 s
				# to 50 s and ended in an http2 PROTOCOL_ERROR that cancelled every job ("no such job", 2026-12-10, twice). The batches' metadata are merged
				# into `meta`, as one bake would have written it.
				let argv = {|part batch| [docker buildx bake -f - --builder $builder --push --provenance=false --progress=plain --metadata-file $part $"--allow=fs.read=($staged)" --set $"*.platform=($node.environment.platform)" ...$no_remote_cache ...$sets ...$batch] }
				let built = (bake-batches $work $staged $fwd ($services | chunks $bake_batch) $argv $bake_limit $bake_retry_pause {|| if $lease != "" { registry lease-renew-tries $node.build $lease } })
				# the hold renewed again as the bake ends, so the check of what was pushed, a restart and the base copy start on a fresh one
				if $lease != "" { registry lease-renew-tries $node.build $lease }
				let r = {stdout: $built.output, stderr: ""}
				let merged = $built.merged
				$merged | to json | save -f $meta
				# what the client sent to the buildkitd, as buildx counted it
				let sent = (($r.stdout + $r.stderr) | lines | where {|l| $l =~ 'transferring context: [0-9.]+[kMG]?B ' } | each {|l| $l | str replace -r '^#[0-9]+ ' '' } | uniq)
				if ($sent | is-not-empty) { print $"node: (stamp) ($sent | str join '; ')" }
			}
			let pushed = (open $meta)
			let lost = (registry lost-images $"127.0.0.1:($fwd.registry)" ($services | each {|s| {repo: $"($app)-($s)", digest: ($pushed | get $s | get "containerimage.digest")} }))
			if ($lost | is-empty) { break }
			let names = ($lost | each {|i| $"($i.repo)@($i.digest)" } | str join ", ")
			if $attempt == 2 { error make {msg: $"registry lost ($names): it still does not serve them after a restart and a second push, so nothing is rolled out"} }
			print -e $"node: (stamp) registry lost ($names) \(a stale blob cache\): restarting the registry and baking again"
			let why = (registry restart-alone $node.build $lease)
			if $why != "" { error make {msg: $"registry lost ($names): ($why)"} }
			}
		}
		let digests = (open $meta)
		let built = (built-record ($services | each {|s| {svc: $s, repo: $"($app)-($s)", digest: ($digests | get $s | get "containerimage.digest")} }) $"127.0.0.1:($fwd.registry)" $tag)
		# The primary runs the database's base where the stage only copies files onto it (PRONTO-615): the image
		# CloudNativePG recreates the instance for then never moves with the app's SQL.
		let base = if "database" in $services { $compose.stdout | render database-base } else { null }
		if ($base | is-empty) { $built } else { $built | insert "database-base" (render database-base-copy $base $app $"127.0.0.1:($fwd.registry)") }
	} finally {
		rm -rf $work
	}
}

# `text` (a compose project) with every path that is `from` or under it spelled under `to`.
export def rebase-paths [text: string, from: string, to: string]: nothing -> string {
	let escaped = ($from | str replace -a -r '([^A-Za-z0-9_/-])' '\$1')
	$text | str replace -a -r ("(?m)" + $escaped + "([/\"'\\s]|$)") ($to + '${1}')
}

# What a tenant's release reads of its app before anything is built, written under `work`: the app staged (`<work>/app`), its compose project (`<work>/release.compose.yaml`), the
# Dockerfiles as the engine rewrites them, and the database stage's approved base (its entry of `#TenantDatabaseImages`, or null with no database service). It reads the
# app and writes only under `work`. The live release and `--check` both call it, so what the check approves is what the release builds. Answers {staged, approved_base}.
export def stage-tenant-build [dir: string, work: string, ns: string, node: record, services: list<string>]: nothing -> record {
	let staged = ($work | path join app)
	let count = (stage-context $dir $work $staged $node.build.include --tenant).count
	verify-door-guard $staged $services
	print $"node: (stamp) build context: ($count) files"
	let compose = (render compose-run-tenant $staged --profile "*" config)
	if $compose.exit_code != 0 { error make {msg: $"docker compose config failed in ($dir): ($compose.stderr | str trim)"} }
	# The staged copy is what bake may read: a path the project names inside the app's own folder (an absolute build context a flatten wrote)
	# is the staged copy's, so the grant below covers it and nothing outside the app is added to it.
	# The release tree first (it renames a served context to its -release service), then only the requested services and what they build from are read, staged and handed to bake (PRONTO-2206): an unrelated service's build options are not this release's.
	let rebased = (runtime release-tree (rebase-paths $compose.stdout $dir $staged) | tenant build-closure $services)
	# The tenants' buildkitd is shared: no build key that reaches past the context, and every Dockerfile's cache mounts are the namespace's own (PRONTO-1945), on the staged copy the
	# build reads and never on the author's files.
	$rebased | tenant check-build-keys
	mut staged_files = []
	for s in (($rebased | from yaml | get -o services | default {}) | transpose name v) {
		let build = ($s.v | get -o build)
		if $build == null or not ($build | describe | str starts-with "record") { continue }
		let file = ($build | get -o context | default "." | path join ($build | get -o dockerfile | default "Dockerfile") | path expand)
		if $file in $staged_files { continue }
		if not ($file | str starts-with $"(($staged | path expand))/") or not ($file | path exists) or (($file | path type) != "file") {
			error make {msg: $"a tenant's service ($s.name) builds from ($file), which is not a regular file inside the staged app"}
		}
		open --raw $file | tenant stage-dockerfile $ns | save -f $file
		$staged_files = ($staged_files | append $file)
	}
	$rebased | save -f ($work | path join release.compose.yaml)
	# The Cluster runs the engine's approved database base, never the tenant's: the database stage must only copy SQL onto a base the engine approves (#TenantDatabaseImages).
	# Said before anything is built; the engine's own ref is what is copied below.
	let approved_base = if "database" in $services {
		let base = ($rebased | render database-base --within $staged)
		let ok = (tenant approved-database-base $base (tenant database-images))
		if $ok == null {
			let what = if $base == null { "does more than copy SQL onto a base pinned by digest (a RUN, an ADD, an ENV, a copy from another stage or into postgres's own folders)" } else { $"sits on ($base.ref), which the engine does not approve" }
			error make {msg: $"a game's database stage ($what): a tenant's database runs an approved database image \(mecha's, by digest\) and its stage only copies SQL onto it. A new extension is a new mecha release the engine approves first."}
		}
		$ok
	} else { null }
	{staged: $staged, approved_base: $approved_base}
}

# The approved database base a tenant's `--check` without `--build` would release: the staging and read-only check the live release makes, in a folder removed after,
# with nothing built, pushed or written to the node. Null when `services` has no database.
export def tenant-database-base [app_dir: string, node: record, services: list<string>]: nothing -> any {
	if "database" not-in $services { return null }
	let work = (mktemp -d --tmpdir-path (scratch temp-dir) node-check.XXXXXX | str trim | path expand)
	try {
		let r = (stage-tenant-build ($app_dir | path expand) $work $node.namespace $node $services)
		rm -rf $work
		$r.approved_base
	} catch {|e|
		rm -rf $work
		error make $e.raw
	}
}

# A tenant's build (`release.nu --tenant`): the images built on the tenants' sandboxed buildkitd (`node.tenant.buildkit`), which writes each
# as an OCI archive and never pushes; then pushed, as the push identity (`push_kubeconfig`, or the pod's own account), through a
# port-forward to the registry pod, to `<registry>/<namespace>/<app>-<service>:<tag>`. An untrusted Dockerfile never reaches the operator's
# buildkitd, which has no sandbox and could overwrite any image in the registry. A lost image after the push is an error: a tenant's
# release cannot restart the registry. Answers {<svc>: {tag, digest}}, the database's tag being its Postgres major.
export def tenant-images [app_dir: string, node: record, services: list<string>, tag: string, push_kubeconfig: string, lease: string = ""]: nothing -> record {
	let app = $node.name
	let ns = $node.namespace
	# a service is a build target and a path under the staging folder: a name, never an option or a path (a Node a release.cue exports itself
	# skips the schema's service-name grammar)
	let odd = ($services | where {|s| not ($s =~ '^[a-z0-9]([-a-z0-9]*[a-z0-9])?$') })
	if ($odd | is-not-empty) { error make {msg: $"a tenant's build targets are service names: ($odd | length) of them are not \(lowercase letters, digits and '-'\)"} }
	let dir = ($app_dir | path expand)
	let work = (mktemp -d --tmpdir-path (scratch temp-dir) node-build.XXXXXX | str trim | path expand)
	try {
		let built = (stage-tenant-build $dir $work $ns $node $services)
		let staged = $built.staged
		let approved_base = $built.approved_base
		let out = ($work | path join oci)
		mkdir $out
		let sets = ($services | each {|s| ["--set" $"($s).output=type=oci,dest=($out)/($s).tar" "--set" $"($s).tags="] } | flatten)
		with-remote-builder $work $node.tenant.buildkit {|builder|
			with-env {SOURCE_DATE_EPOCH: "0"} {
				let argv = [env -i ...(render tenant-env) $"BUILDX_CONFIG=($env.BUILDX_CONFIG)" (which docker | first | get path) buildx bake -f - --builder $builder --provenance=false --progress=plain $"--allow=fs.read=($staged)" $"--allow=fs.write=($out)" --set $"*.platform=($node.environment.platform)" --set $"*.args.BUILDKIT_CACHE_MOUNT_NS=($ns)" ...$no_remote_cache ...$sets -- ...$services]
				let r = (do { cd $staged; run-bounded $bake_limit (open --raw ($work | path join release.compose.yaml)) $argv })
				let tail = ($r.output | lines | last 40 | str join (char nl))
				if $r.timed_out { error make {msg: $"docker buildx bake on the tenants' buildkitd did not finish in ($bake_limit) and was stopped, with everything it had started: run the release again.\n($tail)"} }
				if $r.exit_code != 0 { error make {msg: $"docker buildx bake on the tenants' buildkitd failed:\n($tail)(failed-step $r.output)"} }
			}
		}
		let pushed = (tenant with-registry-forward $push_kubeconfig {|port|
			let registry = $"127.0.0.1:($port)"
			# as the push identity (this runs inside the forward's): before each archive, since the bake may have taken most of the hold, and before the base copy
			let renew = {|| if $lease != "" { registry lease-renew-tries $node.build $lease } }
			let built = (push-archives $out $registry ($services | each {|svc| {svc: $svc, repo: $"($ns)/($app)-($svc)"} }) $tag $renew)
			# The approved base, the engine's own ref, copied to the tenant's path under its Postgres major, and read back at the digest the engine approved.
			let base_pushed = if $approved_base == null { null } else {
				do $renew
				let repo = $"($ns)/($app)-database-base"
				let copy = (^crane copy --insecure $approved_base.ref $"($registry)/($repo):($approved_base.major)" | complete)
				if $copy.exit_code != 0 { error make {msg: $"crane copy ($approved_base.ref) to the node's registry: ($copy.stderr | str trim)"} }
				let got = (^crane digest --insecure $"($registry)/($repo):($approved_base.major)" | complete)
				if $got.exit_code != 0 or ($got.stdout | str trim) != $approved_base.digest { error make {msg: $"the copied database base at ($repo):($approved_base.major) is ($got.stdout | str trim), not the approved ($approved_base.digest)"} }
				{repo: $repo, digest: $approved_base.digest, major: $approved_base.major}
			}
			let lost = (registry lost-images $registry (($built | each {|b| {repo: $b.repo, digest: $b.digest} }) | append (if $base_pushed == null { [] } else { [{repo: $base_pushed.repo, digest: $base_pushed.digest}] })))
			if ($lost | is-not-empty) {
				let names = ($lost | each {|i| $"($i.repo)@($i.digest)" } | str join ", ")
				error make {msg: $"registry lost ($names) after the push: a tenant's release cannot restart the registry, so nothing is rolled out; publish again"}
			}
			let result = (built-record $built $registry $tag)
			if $base_pushed == null { $result } else { $result | insert "database-base" {tag: $base_pushed.major, digest: $base_pushed.digest} }
		})
		$pushed
	} finally {
		rm -rf $work
	}
}
