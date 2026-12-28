source ../../release_test.nu
source ../helpers/flow.nu
source ../helpers/seed-lease.nu

# A bake's images go to the registry alone: each of `services` has its own `--set <service>.output=type=registry` (the compose project's default
# `docker` output would also load a tar into the local daemon), no other output is set, and nothing is loaded.
def only-registry-outputs [bake: string, services: list<string>] {
	let sets = ($bake | split row "--set " | skip 1 | each {|x| $x | split row " " | first } | where {|x| $x =~ '\.(output|load|push)\+?=' })
	assert equal ($sets | sort) ($services | each {|s| $"($s).output=type=registry" } | sort) $"one registry output per service and nothing else: ($bake)"
	assert (not ($bake =~ ' --load\b')) $"nothing is loaded into the local daemon: ($bake)"
}

def test_a_release_builds_on_the_nodes_buildkitd_and_pushes_to_its_registry [] {
	print "test a release builds through a remote builder on the tunnel's buildkitd socket, tags the node registry's names, reads the database's major, and a failed prune ends it with status 3, the release live..."
	let w = (sandbox)
	let r = (in-world $w $release_nu --app $w.app)
	assert (released $r)
	let fwd = (forwarded $w)
	let docker = (docker-calls $w)
	let create = ($docker | where {|l| $l | str starts-with "buildx create" })
	assert equal ($create | length) 2 "one builder for the preflight, one for the build"
	assert ($create | all {|l| $l =~ $"^buildx create --name node-[a-z0-9]{6} --driver remote unix://($fwd.buildkit)$" }) ($create | str join "\n")
	let bake = ($docker | where {|l| $l | str starts-with "buildx bake" })
	assert equal ($bake | length) 1
	assert (has $bake.0 "--push --provenance=false")
	assert (has $bake.0 "--set *.platform=linux/amd64")
	assert ($bake.0 =~ '--builder node-[a-z0-9]{6} ')
	assert ($bake.0 =~ '--allow=fs.read=\S+/app')
	for svc in [database crud electric auth caddy migrate] {
		assert (has $bake.0 $"--set ($svc).tags=127.0.0.1:5000/aprende-($svc):release") $"($svc) is tagged as the node names it"
	}
	only-registry-outputs $bake.0 [database crud electric auth caddy migrate]
	# the buildkitd's own cache, not a registry's: bake is told to empty the lists the compose project names (PRONTO-740), and names no source
	assert (has $bake.0 "--set *.cache-from= --set *.cache-to=") "the project's cache-from and cache-to are emptied"
	assert (not ($bake.0 =~ 'cache-(from|to)=\S')) "the buildkitd's own cache, not the registry's"
	# the database's tag is its PG_MAJOR, read from the registry through the tunnel
	let crane = (open --raw ($w.dir | path join crane.log) | lines)
	assert ($crane.0 =~ $"^config --insecure 127.0.0.1:($fwd.registry)/aprende-database@sha256:[0-9a-f]{64}$") $crane.0
	assert ((open --raw ($w.state | path join cluster_image) | str trim) =~ '^127.0.0.1:5000/aprende-database:17@sha256:[0-9a-f]{64}$')
	# the builders are gone
	assert equal ($docker | where {|l| $l | str starts-with "buildx rm node-" } | length) 2
	assert (not ((open --raw ($w.dir | path join docker_config) | str trim) | path exists)) "the release's docker config is gone"
	assert (has $r.stdout "[SUCCESS] Released aprende")
	# the build's builder was made with the ID the engine keeps for the app, put back after the build
	let ids = ($w.dir | path join builder-home upload-ids)
	let prod_id = (open --raw ($w.dir | path join buildx_node_id) | str trim)
	assert ($prod_id =~ '^[0-9a-f]{16}$') $"the build's builder has a node ID: ($prod_id)"
	assert equal (ls $ids | get name | each {|f| open --raw $f | str trim }) [$prod_id] "one ID is kept, the one the build used"
	# no listener behind the registry's forward: the prune fails, the release is live all the same, and the command says so
	# with its own status (3), after the tunnel is closed
	assert equal $r.exit_code 3 $r.stderr
	assert (has $r.stderr "MAINTENANCE FAILED: the node's registry was not pruned") $r.stderr
	assert (not ((open --raw ($w.dir | path join ssh.log) | str contains "-L 5000:")))
	# a preview is tagged for itself
	let p = (in-world $w $release_nu --app $w.app --preview rc)
	assert (released $p) $"($p.stdout)\n($p.stderr)"
	let pbake = (docker-calls $w | where {|l| $l | str starts-with "buildx bake" } | last)
	assert (has $pbake "--set crud.tags=127.0.0.1:5000/aprende-crud:rc")
	only-registry-outputs $pbake [database crud electric auth caddy migrate]
	# a preview has an ID of its own, and production's is as it was
	let preview_id = (open --raw ($w.dir | path join buildx_node_id) | str trim)
	assert ($preview_id =~ '^[0-9a-f]{16}$' and $preview_id != $prod_id) $"the preview's ID ($preview_id) is not production's ($prod_id)"
	assert equal (ls $ids | get name | each {|f| open --raw $f | str trim } | sort) ([$prod_id $preview_id] | sort) "production's ID and the preview's are both kept"
	# another app, with the engine's folder as it is now: its own ID, and neither of the first app's is used or touched
	let other = (sandbox --fixture game)
	mkdir ($other.dir | path join builder-home)
	^cp -R $ids ($other.dir | path join builder-home upload-ids)
	in-world $other $release_nu --app $other.app | ignore
	let other_id = (open --raw ($other.dir | path join buildx_node_id) | str trim)
	assert ($other_id =~ '^[0-9a-f]{16}$' and $other_id not-in [$prod_id $preview_id]) $"the second app's ID ($other_id) is neither production's nor the preview's"
	assert equal (ls ($other.dir | path join builder-home upload-ids) | get name | each {|f| open --raw $f | str trim } | sort) ([$prod_id $preview_id $other_id] | sort) "the first app's two IDs are kept as they were beside the second's"
	rm -rf $w.dir $other.dir
}

def test_the_build_context_is_the_tree_git_sees [] {
	print "test the build context is the app as git sees it: no ignored file, no .certs/..."
	let w = (sandbox)
	"ignored.txt\n" | save -f ($w.app | path join .gitignore)
	"x" | save -f ($w.app | path join ignored.txt)
	"x" | save -f ($w.app | path join kept.txt)
	mkdir ($w.app | path join .certs)
	"KEY" | save -f ($w.app | path join .certs key.pem)
	let r = (in-world $w $release_nu --app $w.app --check --build)
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	let tree = (open --raw ($w.dir | path join bake_tree) | lines)
	assert ("./kept.txt" in $tree) ($tree | str join "\n")
	assert ("./.gitignore" in $tree)
	assert (not ("./ignored.txt" in $tree)) "an ignored file is not uploaded"
	assert (not ($tree | any {|f| $f | str starts-with "./.certs/" })) "no certificate pair"
	assert ((open --raw ($w.dir | path join bake_pwd) | str trim) | str ends-with "/app") "bake runs in the staged tree"
	rm -rf $w.dir
}

def test_the_door_image_is_built_only_with_the_dapr_guard [] {
	print "test a build refuses a docker/Caddyfile without the doorguard block, naming the plugin, and accepts one with it..."
	let w = (sandbox)
	mkdir ($w.app | path join docker)
	"(app) {\n  handle /img/* {\n    respond 200\n  }\n}\n" | save -f ($w.app | path join docker Caddyfile)
	let bad = (in-world $w $release_nu --app $w.app --check --build)
	assert ($bad.exit_code != 0) "a Caddyfile without the guard fails the build"
	assert (has $bad.stderr "lacks the Dapr guard") $bad.stderr
	assert (has $bad.stderr "doorguard") $bad.stderr
	"(app) {\n  # PRONTO-1307: no public prefix reaches a Dapr API path of its sidecar\n  @daprapi path_regexp daprapi (?i)^/(crud|img|blobs|electric)/v1\\.0(-alpha1)?(/|$)\n  handle @daprapi {\n    respond 404\n  }\n  handle /img/* {\n    respond 200\n  }\n}\n\n:{$PORT:8080} {\n  bind {$PRONTO_DOOR_BIND:127.0.0.1 [::1]}\n  import app\n}\n" | save -f ($w.app | path join docker Caddyfile)
	let ok = (in-world $w $release_nu --app $w.app --check --build)
	assert equal $ok.exit_code 0 $"($ok.stdout)\n($ok.stderr)"
	# PRONTO-669: the door's listeners are asked of caddy with PRONTO_DOOR_BIND unset: any beyond loopback fails the build, whatever the
	# Caddyfile's shape, naming the plugin
	let guard = "(app) {\n  # PRONTO-1307: no public prefix reaches a Dapr API path of its sidecar\n  @daprapi path_regexp daprapi (?i)^/(crud|img|blobs|electric)/v1\\.0(-alpha1)?(/|$)\n  handle @daprapi {\n    respond 404\n  }\n  handle /img/* {\n    respond 200\n  }\n}\n\n"
	let bind = "  bind {$PRONTO_DOOR_BIND:127.0.0.1 [::1]}\n"
	let wide = {
		"a site with no bind": ":{$PORT:8080} {\n  import app\n}\n"
		"one site bound and another not": $":{$PORT:8080} {\n($bind)  import app\n}\n\nhttps://localhost:{$CADDY_DOOR_PORT:8443} {\n  import app\n}\n"
		"a site on one line": ":{$PORT:8080} { import app }\n"
		"a site with its brace on the next line": ":{$PORT:8080}\n{\n  import app\n}\n"
		"an indented site": "  :{$PORT:8080} {\n    import app\n  }\n"
		"a bind the app set by hand": $":{$PORT:8080} {\n($bind)  bind 0.0.0.0\n  import app\n}\n"
		"a bind by hand instead of the guard's": ":{$PORT:8080} {\n  bind 0.0.0.0\n  import app\n}\n"
		"a quoted bind": ":{$PORT:8080} {\n  \"bind\" {$LAN:127.0.0.1}\n  import app\n}\n"
		"a bind that reads another variable": ":{$PORT:8080} {\n  bind {$LAN:127.0.0.1}\n  import app\n}\n"
	}
	for c in ($wide | transpose name caddyfile) {
		($guard + $c.caddyfile) | save -f ($w.app | path join docker Caddyfile)
		let r = (in-world $w $release_nu --app $w.app --check --build)
		assert ($r.exit_code != 0) $"($c.name) fails the build"
		assert (has $r.stderr "PRONTO-669") $"($c.name): ($r.stderr)"
		assert (has $r.stderr "doorguard") $"($c.name): ($r.stderr)"
	}
	# bound, with the guard's own line, the door listens on loopback and the build goes on
	($guard + $":{$PORT:8080} {\n($bind)  import app\n}\n\nhttps://localhost:{$CADDY_DOOR_PORT:8443} {\n($bind)  import app\n}\n") | save -f ($w.app | path join docker Caddyfile)
	let bound = (in-world $w $release_nu --app $w.app --check --build)
	assert equal $bound.exit_code 0 $"($bound.stdout)\n($bound.stderr)"
	# A guard in the snippet only a development door imports (pronto 1.66 writes one above `(app)`) is missing from the released door: the build
	# refuses it, and takes the same file with the guard in `(app)`
	let matcher = '  # PRONTO-1307: no public prefix reaches a Dapr API path of its sidecar
  @daprapi path_regexp daprapi (?i)^/(crud|img|blobs|electric)/v1\.0(-alpha1)?(/|$)
  handle @daprapi {
    respond 404
  }
'
	let door = {|dev: string, app: string|
		"(sources-development) {\n" + $dev + "  handle /source {\n    reverse_proxy source:8080\n  }\n}\n\n(sources-release) {\n}\n\n(app) {\n" + $app + "  import sources-{$PRONTO_FILE_MODE:release}\n  handle /img/* {\n    reverse_proxy img:8080\n  }\n}\n\n:{$PORT:8080} {\n" + $bind + "  import app\n}\n"
	}
	do $door $matcher "" | save -f ($w.app | path join docker Caddyfile)
	let unrun = (in-world $w $release_nu --app $w.app --check --build)
	assert ($unrun.exit_code != 0) "a guard only a development door runs fails the build"
	assert (has $unrun.stderr "where a released door does not run it") $unrun.stderr
	assert (has $unrun.stderr "doorguard") $unrun.stderr
	do $door "" $matcher | save -f ($w.app | path join docker Caddyfile)
	let run = (in-world $w $release_nu --app $w.app --check --build)
	assert equal $run.exit_code 0 $"($run.stdout)\n($run.stderr)"
	# PRONTO-916: a guard whose pattern is case-sensitive is the bypass: the build refuses it, naming the refresh
	"(app) {\n  # PRONTO-1307: no public prefix reaches a Dapr API path of its sidecar\n  @daprapi path_regexp daprapi ^/(crud|img|blobs|electric)/v1\\.0(-alpha1)?(/|$)\n  handle @daprapi {\n    respond 404\n  }\n  handle /img/* {\n    respond 200\n  }\n}\n" | save -f ($w.app | path join docker Caddyfile)
	let stale = (in-world $w $release_nu --app $w.app --check --build)
	assert ($stale.exit_code != 0) "a case-sensitive guard fails the build"
	assert (has $stale.stderr "case-sensitive") $stale.stderr
	assert (has $stale.stderr "doorguard") $stale.stderr
	# An app that builds a door and has no Caddyfile on either layout fails closed: the check once passed it unseen (pronto 1.34 moved the file).
	rm -rf ($w.app | path join docker)
	let none = (in-world $w $release_nu --app $w.app --check --build)
	assert ($none.exit_code != 0) "an app with a door and no Caddyfile fails the build"
	assert (has $none.stderr "has no docker/Caddyfile") $none.stderr
	assert (has $none.stderr ".pronto/docker/Caddyfile") $none.stderr
	# On pronto 1.34's layout (the manifest lists the file under .pronto/) the door's Caddyfile is read there: a guarded one passes, one without the guard fails.
	mkdir ($w.app | path join .pronto docker)
	{written: [".pronto/docker/Caddyfile"]} | to json | save -f ($w.app | path join .pronto manifest.json)
	"(app) {\n  handle /img/* {\n    respond 200\n  }\n}\n" | save -f ($w.app | path join .pronto docker Caddyfile)
	let moved_bad = (in-world $w $release_nu --app $w.app --check --build)
	assert ($moved_bad.exit_code != 0) "a Caddyfile under .pronto/ without the guard fails the build"
	assert (has $moved_bad.stderr "lacks the Dapr guard") $moved_bad.stderr
	"(app) {\n  # PRONTO-1307: no public prefix reaches a Dapr API path of its sidecar\n  @daprapi path_regexp daprapi (?i)^/(crud|img|blobs|electric)/v1\\.0(-alpha1)?(/|$)\n  handle @daprapi {\n    respond 404\n  }\n  handle /img/* {\n    respond 200\n  }\n}\n\n:{$PORT:8080} {\n  bind {$PRONTO_DOOR_BIND:127.0.0.1 [::1]}\n  import app\n}\n" | save -f ($w.app | path join .pronto docker Caddyfile)
	let moved_ok = (in-world $w $release_nu --app $w.app --check --build)
	assert equal $moved_ok.exit_code 0 $"($moved_ok.stdout)\n($moved_ok.stderr)"
	rm -rf $w.dir
}

def test_check_build_pushes_under_check_and_writes_nothing_to_the_cluster [] {
	print "test --check --build builds under the tag check, dry-runs with the real digests and writes nothing to the cluster..."
	let w = (sandbox)
	let r = (in-world $w $release_nu --app $w.app --check --build)
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	let bake = (docker-calls $w | where {|l| $l | str starts-with "buildx bake" })
	assert equal ($bake | length) 1
	assert (has $bake.0 "--set crud.tags=127.0.0.1:5000/aprende-crud:check")
	assert equal (writes $w) []
	assert (has $r.stdout "check passed")
	let last = (open --raw ($w.state | path join all_objects.jsonl))
	assert ($last =~ 'aprende-crud:check@sha256:[0-9a-f]{64}') "the dry run names the pushed digest"
	assert (not ($last | str contains "0000000000000000")) "no placeholder digest"
	assert (not ((open --raw ($w.dir | path join ssh.log)) | str contains "garbage")) "nothing is pruned by a check"
	assert (not ((calls $w) | any {|c| $c | str starts-with "exec" })) "a check never runs the registry's garbage collector"
	only-registry-outputs $bake.0 [database crud electric auth caddy migrate]
	rm -rf $w.dir
	# seven services are baked in two batches (six, then one), and every batch's services have their registry output
	let seven = (sandbox)
	open ($seven.dir | path join compose.json) | upsert services.billing {} | to json | save -f ($seven.dir | path join compose.json)
	"\nNode: services: billing: {port: 8695}\n" | save --append ($seven.app | path join release.cue)
	let r7 = (in-world $seven $release_nu --app $seven.app --check --build)
	assert equal $r7.exit_code 0 $"($r7.stdout)\n($r7.stderr)"
	let bakes7 = (docker-calls $seven | where {|l| $l | str starts-with "buildx bake" })
	assert equal ($bakes7 | length) 2 "two batches"
	for b in $bakes7 { only-registry-outputs $b [database crud electric auth caddy migrate billing] }
	assert ($bakes7.0 | str ends-with " database crud electric auth caddy migrate") "the first batch is the six services"
	assert ($bakes7.1 | str ends-with " billing") "the second batch is the seventh"
	rm -rf $seven.dir
}

def test_build_alone_is_refused [] {
	print "test --build without --check is refused before the tunnel opens..."
	let w = (sandbox)
	let r = (in-world $w $release_nu --app $w.app --build)
	assert ($r.exit_code != 0)
	assert (has $r.stderr "--build only goes with --check: a release always builds") $r.stderr
	assert (not ($w.dir | path join ssh.log | path exists)) "ssh was not started"
	assert equal (writes $w) []
	rm -rf $w.dir
}

# A release whose Node builds on the machine that releases it (`Node: build: builder: "local"`).
def local-builder [w: record] {
	"\nNode: build: builder: \"local\"\n" | save --append ($w.app | path join release.cue)
}

def test_a_local_build_bakes_before_the_tunnel_and_the_lease_and_pushes_with_crane [] {
	print "test build.builder local bakes OCI archives on a docker-container builder before the tunnel opens and before the registry's lease, pushes each with crane through the registry's forward, forwards no buildkitd, and answers the same record; the default builder is unchanged..."
	let w = (sandbox)
	local-builder $w
	let r = (in-world $w $release_nu --app $w.app)
	assert (released $r) $"($r.stdout)\n($r.stderr)"
	let docker = (docker-calls $w)
	assert equal ($docker | where {|l| $l | str contains "--driver remote" } | length) 0 "no remote builder: the node's buildkitd is not used"
	assert equal ($docker | where {|l| $l | str starts-with "buildx inspect pronto-node-build --bootstrap" } | length) 1
	let bake = ($docker | where {|l| $l | str starts-with "buildx bake" })
	assert equal ($bake | length) 1 "one bake for every service"
	assert (has $bake.0 "--builder pronto-node-build ")
	assert (has $bake.0 "--provenance=false")
	assert (has $bake.0 "--set *.platform=linux/amd64")
	assert (not ($bake.0 | str contains "--push")) "the bake pushes nothing: crane does"
	for svc in [database crud electric auth caddy migrate] {
		assert (has $bake.0 $"--set ($svc).output=type=oci,dest=") $"($svc) is exported as an OCI archive"
		assert (has $bake.0 $"--set ($svc).tags=127.0.0.1:5000/aprende-($svc):release") $"($svc) is tagged as the node names it"
	}
	assert (open --raw ($w.dir | path join bake_env) | str contains "SOURCE_DATE_EPOCH=0") "a reproducible build"
	assert (not ($w.dir | path join bake_after_tunnel | path exists)) "the bake ran before the tunnel was opened"
	assert ((open --raw ($w.dir | path join bake_lease_calls) | str trim) in ["" "0"]) "the bake ran before the registry's lease"
	# the tunnel carries the API and the registry alone
	let ssh = (open --raw ($w.dir | path join ssh.log) | lines | first)
	assert equal ($ssh | split row " -L " | length) 3 "two forwards"
	assert (not ($ssh | str contains "bk.sock")) "no buildkitd socket is forwarded"
	# crane pushed each service to the registry's forward, with the lease held
	let pushes = (open --raw ($w.dir | path join crane.log) | lines | where {|l| $l | str starts-with "push " })
	assert equal ($pushes | length) 6
	for svc in [database crud electric auth caddy migrate] {
		assert ($pushes | any {|l| $l =~ $"^push --insecure \\S+ 127\\.0\\.0\\.1:\\d+/aprende-($svc):release$" }) $"($svc) was pushed: ($pushes | str join ' | ')"
	}
	assert (open --raw ($w.dir | path join crane_lease_calls) | lines | all {|n| ($n | into int) > 0 }) "every push held the lease"
	# the record's shape: the database's tag is its Postgres major, the digest the one crane reported
	assert ((open --raw ($w.state | path join cluster_image) | str trim) =~ '^127.0.0.1:5000/aprende-database:17@sha256:[0-9a-f]{64}$')
	let work = (open --raw ($w.dir | path join bake_pwd) | str trim | path dirname)
	assert (not ($work | path exists)) "the scratch folder is gone"
	# the default builder: the node's buildkitd, pushed by the bake
	let d = (sandbox)
	let rd = (in-world $d $release_nu --app $d.app)
	assert (released $rd)
	let dock = (docker-calls $d)
	assert equal ($dock | where {|l| $l | str contains "pronto-node-build" } | length) 0
	assert (has ($dock | where {|l| $l | str starts-with "buildx bake" } | first) "--push")
	assert equal (open --raw ($d.dir | path join crane.log) | lines | where {|l| $l | str starts-with "push " } | length) 0
	rm -rf $w.dir $d.dir
}

def test_a_local_build_creates_its_builder_when_it_is_missing [] {
	print "test a local build creates its docker-container builder when the docker context has none..."
	let w = (sandbox)
	local-builder $w
	"" | save -f ($w.dir | path join builder_absent)
	let r = (in-world $w $release_nu --app $w.app --check --build)
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	let docker = (docker-calls $w)
	assert equal ($docker | where {|l| $l =~ "^buildx create --name pronto-node-build --driver docker-container --driver-opt image=moby/buildkit:v0.29.0@sha256:[0-9a-f]{64}$" } | length) 1 ($docker | str join "\n")
	assert equal (bakes $w) 1
	# a stale builder is removed before it is made again
	let rm = ($docker | enumerate | where {|e| $e.item == "buildx rm pronto-node-build" } | get index)
	let mk = ($docker | enumerate | where {|e| $e.item | str starts-with "buildx create --name pronto-node-build" } | get index)
	assert (($rm | is-not-empty) and $rm.0 < $mk.0) "the stale builder was removed first"
	# a concurrent release made it first: an existing instance is no failure
	let v = (sandbox)
	local-builder $v
	"" | save -f ($v.dir | path join builder_absent)
	"" | save -f ($v.dir | path join create_exists)
	let rv = (in-world $v $release_nu --app $v.app --check --build)
	assert equal $rv.exit_code 0 $"($rv.stdout)\n($rv.stderr)"
	rm -rf $w.dir $v.dir
}

def test_a_failed_crane_push_releases_the_lease_and_removes_the_scratch_folder [] {
	print "test a crane push that fails ends the release with the lease deleted and no scratch folder..."
	let w = (sandbox)
	local-builder $w
	"" | save -f ($w.dir | path join crane_push_fail)
	let r = (in-world $w $release_nu --app $w.app)
	assert ($r.exit_code != 0)
	assert (has $r.stderr "crane push of aprende-") $"($r.stdout)|($r.stderr)"
	assert (calls $w | any {|c| $c =~ "^delete lease registry-lease-" }) (calls $w | str join "\n")
	assert (not (writes $w | any {|c| $c | str contains "deployment" })) "no deployment was written"
	let work = (open --raw ($w.dir | path join bake_pwd) | str trim | path dirname)
	assert (not ($work | path exists)) "the scratch folder is gone"
	rm -rf $w.dir
}

def test_a_local_builder_for_another_platform_fails_before_the_tunnel [] {
	print "test a local builder that does not offer the environment's platform fails the release before the tunnel opens, and builds nothing..."
	let w = (sandbox)
	local-builder $w
	"" | save -f ($w.dir | path join platform_arm)
	let r = (in-world $w $release_nu --app $w.app)
	assert ($r.exit_code != 0)
	assert (has $r.stderr "builds for linux/arm64, not linux/amd64") $r.stderr
	assert (not ($w.dir | path join ssh.log | path exists)) "no tunnel was opened"
	assert equal (bakes $w) 0
	assert equal (writes $w) []
	rm -rf $w.dir
}

def test_a_failed_local_bake_opens_no_tunnel_and_leaves_no_scratch_folder [] {
	print "test a local bake that fails opens no tunnel, pushes nothing and removes its scratch folder..."
	let w = (sandbox)
	local-builder $w
	"" | save -f ($w.dir | path join bake_fail)
	let r = (in-world $w $release_nu --app $w.app)
	assert ($r.exit_code != 0)
	assert (has $r.stderr "docker buildx bake on the local builder failed") $r.stderr
	assert (has $r.stderr "failed to solve") $r.stderr
	assert (not ($w.dir | path join ssh.log | path exists)) "no tunnel was opened"
	assert (not ($w.dir | path join crane.log | path exists)) "nothing was pushed"
	assert equal (writes $w) []
	let work = (open --raw ($w.dir | path join bake_pwd) | str trim | path dirname)
	assert (not ($work | path exists)) "the scratch folder is gone"
	rm -rf $w.dir
}

def test_a_local_check_build_pushes_under_the_tag_check [] {
	print "test a --check --build with a local builder builds here and pushes under the tag check, writing nothing..."
	let w = (sandbox)
	local-builder $w
	let r = (in-world $w $release_nu --app $w.app --check --build)
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	assert (has (docker-calls $w | where {|l| $l | str starts-with "buildx bake" } | first) "--set crud.tags=127.0.0.1:5000/aprende-crud:check")
	assert ((open --raw ($w.dir | path join crane.log)) =~ 'push --insecure \S+ 127\.0\.0\.1:\d+/aprende-crud:check')
	assert equal (writes $w) []
	rm -rf $w.dir
}

def test_a_failed_bake_leaves_no_builder_and_no_scratch_folder [] {
	print "test a bake that fails removes its builder and its scratch folder and writes nothing to the cluster..."
	let w = (sandbox)
	"" | save -f ($w.dir | path join bake_fail)
	let r = (in-world $w $release_nu --app $w.app)
	assert ($r.exit_code != 0)
	assert (has $r.stderr "failed to solve") $r.stderr
	assert equal (writes $w) []
	let docker = (docker-calls $w)
	assert equal ($docker | where {|l| $l | str starts-with "buildx rm node-" } | length) 2 "both builders removed"
	let work = (open --raw ($w.dir | path join bake_pwd) | str trim | path dirname)
	assert (not ($work | path exists)) "the scratch folder is gone"
	assert (not ((open --raw ($w.dir | path join docker_config) | str trim) | path exists)) "the docker config is gone"
	rm -rf $w.dir
}

def test_a_pushed_digest_the_registry_lost_restarts_it_and_pushes_again [] {
	print "test a digest the registry does not serve after the push restarts the registry, bakes once more, and the release goes on; each manifest is asked as a pull asks..."
	let w = (sandbox)
	"" | save -f ($w.dir | path join manifest_404_once)
	let r = (in-world $w $release_nu --app $w.app)
	assert (released $r) $"($r.stdout)\n($r.stderr)"
	assert (has $r.stderr "a stale blob cache") $r.stderr
	assert equal (bakes $w) 2 "baked again"
	for b in (docker-calls $w | where {|l| $l | str starts-with "buildx bake" }) { only-registry-outputs $b [database crud electric auth caddy migrate] }
	assert equal (restarts $w) 1 "restarted once"
	assert (has $r.stdout "[SUCCESS] Released aprende")
	# the manifest's URL and Accept header, and the time it is given
	let fwd = (forwarded $w)
	let asked = (curl-log $w manifest_curl.log)
	assert ($asked | all {|l| $l =~ $"http://127.0.0.1:($fwd.registry)/v2/aprende-[a-z]+/manifests/sha256:[0-9a-f]{64}$" }) ($asked | str join "\n")
	let accept = "-H Accept: application/vnd.oci.image.index.v1+json,application/vnd.oci.image.manifest.v1+json,application/vnd.docker.distribution.manifest.v2+json,application/vnd.docker.distribution.manifest.list.v2+json"
	assert ($asked | all {|l| (has $l $accept) and (has $l "--max-time 15") }) ($asked | str join "\n")
	rm -rf $w.dir
}

def test_a_digest_still_lost_after_the_restart_fails_before_the_rollout [] {
	print "test a digest still missing after the restart and the second bake fails the release before anything is applied, and the lease goes..."
	let w = (sandbox)
	"" | save -f ($w.dir | path join manifest_404)
	let r = (in-world $w $release_nu --app $w.app)
	assert ($r.exit_code != 0)
	assert (has $r.stderr "registry lost ") $r.stderr
	assert (has $r.stderr "still does not serve them after a restart and a second push") $r.stderr
	assert equal (bakes $w) 2
	assert equal (restarts $w) 1
	assert equal (writes $w) ["rollout restart -n pronto-registry deploy/registry --request-timeout=30s"] "only the registry was touched, nothing applied"
	assert (calls $w | any {|c| $c | str starts-with "delete lease registry-lease-aprende-" }) "the lease was deleted"
	rm -rf $w.dir
}

def test_a_layer_the_registry_lost_under_a_manifest_that_answers_is_found [] {
	print "test a layer that answers 206 with no body (curl 18) under a manifest that answers 200 restarts the registry and bakes again, and a blob is asked its first byte..."
	let w = (sandbox)
	"" | save -f ($w.dir | path join blob_404_once)
	let r = (in-world $w $release_nu --app $w.app)
	assert (released $r) $"($r.stdout)\n($r.stderr)"
	assert (has $r.stderr "a stale blob cache") $r.stderr
	assert (has $r.stderr $"@sha256:('d' | fill -c 'd' -w 64)") "the layer is named"
	assert equal (bakes $w) 2
	assert equal (restarts $w) 1
	let blobs = (curl-log $w blob_curl.log)
	assert ($blobs | all {|l| (has $l "-r 0-0") and (has $l "--max-time 15") and ($l =~ '/v2/aprende-[a-z]+/blobs/sha256:[0-9a-f]{64}$') }) ($blobs | str join "\n")
	rm -rf $w.dir
}

def test_a_blob_still_cut_off_after_the_restart_fails_the_release [] {
	print "test a blob that is still cut off after the restart and the second bake fails the release naming it, with one restart..."
	let w = (sandbox)
	"" | save -f ($w.dir | path join blob_cutoff)
	let r = (in-world $w $release_nu --app $w.app)
	assert ($r.exit_code != 0)
	assert (has $r.stderr "still does not serve them after a restart and a second push") $r.stderr
	assert (has $r.stderr $"@sha256:('d' | fill -c 'd' -w 64)") $r.stderr
	assert equal (bakes $w) 2
	assert equal (restarts $w) 1
	rm -rf $w.dir
}

def test_a_blob_that_answers_200_or_416_for_an_empty_one_is_served [] {
	print "test a blob that answers 200 (a registry that ignores the range) is served, and 416 is the answer of an empty blob only..."
	let w = (sandbox)
	"" | save -f ($w.dir | path join blob_200)
	let r = (in-world $w $release_nu --app $w.app)
	assert (released $r) $"($r.stdout)\n($r.stderr)"
	assert equal (restarts $w) 0
	assert equal (bakes $w) 1
	rm -rf $w.dir
	# an empty layer (size 0 in the manifest) answers 416
	let z = (sandbox)
	"" | save -f ($z.dir | path join zero_layer)
	"" | save -f ($z.dir | path join blob_416)
	let r2 = (in-world $z $release_nu --app $z.app)
	assert (released $r2) $"($r2.stdout)\n($r2.stderr)"
	assert equal (restarts $z) 0
	rm -rf $z.dir
}

def test_an_open_upload_or_a_held_lock_blocks_the_registry_restart [] {
	print "test a restart is refused while an upload is open (a push with no lease) or another collector holds the lock..."
	let w = (sandbox)
	"/var/lib/registry/docker/registry/v2/repositories/x/_uploads/u" | save -f ($w.state | path join uploads)
	"" | save -f ($w.dir | path join manifest_404_once)
	let r = (in-world $w $release_nu --app $w.app)
	assert ($r.exit_code != 0)
	assert (has $r.stderr "an upload is open (a push outside the leases), and a restart would cut it") $r.stderr
	assert equal (restarts $w) 0
	assert equal (bakes $w) 1
	rm -rf $w.dir
	# another collector holds the lock: the restart waits for nobody and is refused
	let l = (sandbox)
	seed-lease $l registry-gc-lock collector-other 5
	let build = "{registry: {host: '127.0.0.1:5000', namespace: 'pronto-registry', deployment: 'registry', collect: 'on'}}"
	let c = (in-world $l -c $"use ($engine_dir | path join registry.nu); registry restart-alone ($build) ''")
	assert equal $c.exit_code 0 $"($c.stdout)($c.stderr)"
	assert (has $c.stdout "another release is collecting") $c.stdout
	assert equal (restarts $l) 0
	assert (($l.state | path join lease registry-gc-lock) | path exists) "the other collector's lock is left alone"
	rm -rf $l.dir
}

def test_an_answer_that_is_not_a_404_fails_the_release_with_no_restart [] {
	print "test a 500, a cut-off manifest, a 500 or a timeout on a blob, and a 416 for a blob that is not empty fail the release at once: nothing is restarted, nothing baked again..."
	for marker in [manifest_500 manifest_cutoff blob_500 blob_timeout blob_416] {
		let w = (sandbox)
		"" | save -f ($w.dir | path join $marker)
		let r = (in-world $w $release_nu --app $w.app)
		assert ($r.exit_code != 0) $marker
		let said = match $marker { "manifest_cutoff" => "(curl exit 18)", "blob_timeout" => "(curl exit 28)", "blob_416" => "answered 416 for", _ => "answered 500 for" }
		assert (has $r.stderr $said) $"($marker): ($r.stderr)"
		assert equal (bakes $w) 1 $marker
		assert equal (restarts $w) 0 $marker
		assert (calls $w | any {|c| $c | str starts-with "delete lease registry-lease-aprende-" }) $"($marker): the lease was deleted"
		rm -rf $w.dir
	}
}

def test_another_releases_lease_blocks_the_registry_restart [] {
	print "test a restart is not made while another release holds a lease: the release fails naming it, and bakes once..."
	let w = (sandbox)
	seed-lease $w registry-lease-studio-other other-release 5 --labelled
	"" | save -f ($w.dir | path join manifest_404_once)
	let r = (in-world $w $release_nu --app $w.app)
	assert ($r.exit_code != 0)
	assert (has $r.stderr "other releases are in flight (registry-lease-studio-other)") $r.stderr
	assert equal (restarts $w) 0 "no restart under another's push"
	assert equal (bakes $w) 1
	assert (not (($w.state | path join lease registry-gc-lock) | path exists)) "the lock is released"
	assert (($w.state | path join lease registry-lease-studio-other) | path exists) "the other's lease is untouched"
	rm -rf $w.dir
}

def test_only_the_image_that_is_missing_is_named [] {
	print "test one missing image among several is the only one named, and a cache that is off is not restarted for..."
	let w = (sandbox)
	"aprende-crud" | save -f ($w.dir | path join manifest_404_for)
	let r = (in-world $w $release_nu --app $w.app)
	assert ($r.exit_code != 0)
	assert (has $r.stderr "aprende-crud@sha256:") $r.stderr
	assert (not (has $r.stderr "aprende-auth@")) $r.stderr
	assert (not (has $r.stderr "aprende-caddy@")) $r.stderr
	assert equal (restarts $w) 1
	rm -rf $w.dir
	# the cache disabled: a restart would change nothing, so there is none
	let off = (sandbox)
	'[{"name":"REGISTRY_STORAGE_CACHE_BLOBDESCRIPTOR","value":"disabled"}]' | save -f ($off.state | path join registry_env)
	"" | save -f ($off.dir | path join manifest_404)
	let r2 = (in-world $off $release_nu --app $off.app)
	assert ($r2.exit_code != 0)
	assert (has $r2.stderr "its blob descriptor cache is disabled, so a restart would not bring the images back") $r2.stderr
	assert equal (restarts $off) 0
	assert equal (bakes $off) 1
	rm -rf $off.dir
}

def test_a_broken_session_names_the_buildx_that_broke_it [] {
	print "test a bake whose session broke says why, and one that failed otherwise does not..."
	let w = (sandbox)
	"received prior goaway: code: PROTOCOL_ERROR\n" | save -f ($w.dir | path join bake_fail)
	let r = (in-world $w $release_nu --app $w.app)
	assert ($r.exit_code != 0)
	assert (has $r.stderr "header values and a buildx built with Go 1.27 caps them at 500") $r.stderr
	assert (has $r.stderr "docker-buildx") $r.stderr
	rm -rf $w.dir
	let w = (sandbox)
	"#7 0.4 getaddrinfo ENOTFOUND jsr.io\n#7 ERROR: process did not complete successfully: exit code: 255\n" | save -f ($w.dir | path join bake_fail)
	let r = (in-world $w $release_nu --app $w.app)
	assert (not (has $r.stderr "caps them at 500")) $r.stderr
	assert (has $r.stderr "the failed step, #7") $r.stderr
	assert (has $r.stderr "getaddrinfo ENOTFOUND jsr.io") $r.stderr
	rm -rf $w.dir
}

def test_untracked_secret_looking_files_are_not_staged [] {
	print "test an untracked file that looks like a secret is not in the build context, a tracked one or a SOPS file is..."
	let w = (sandbox)
	for f in [".env" ".env.local" "x.dec.yaml" "secrets.yaml" "secrets.metal.yaml" "k.pem" "id.key" "sub/tls.key"] {
		mkdir ($w.app | path join $f | path dirname)
		"S" | save -f ($w.app | path join $f)
	}
	for f in ["secrets.other.enc.yaml" "kept.txt" "keyboard.txt" "envelope.txt"] { "x" | save -f ($w.app | path join $f) }
	# tracked files are reviewed: kept whatever their name
	".env.sample" | save -f ($w.app | path join .env.sample)
	do { cd $w.app; ^git add -f .env.sample } | ignore
	let r = (in-world $w $release_nu --app $w.app --check --build)
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	let tree = (open --raw ($w.dir | path join bake_tree) | lines)
	for f in ["./secrets.other.enc.yaml" "./kept.txt" "./keyboard.txt" "./envelope.txt" "./.env.sample"] { assert ($f in $tree) $"($f) is staged: ($tree | str join ' ')" }
	for f in ["./.env" "./.env.local" "./x.dec.yaml" "./secrets.yaml" "./secrets.metal.yaml" "./k.pem" "./id.key" "./sub/tls.key"] { assert (not ($f in $tree)) $"($f) is not staged" }
	assert (has $r.stdout "untracked and secret-looking")
	rm -rf $w.dir
}

def test_build_include_stages_the_ignored_files_it_names [] {
	print "test build.include stages the ignored generated files it names, and a missing or secret-looking one fails before the build..."
	let w = (sandbox)
	mkdir ($w.app | path join gen)
	"gen/\n" | save -f ($w.app | path join .gitignore)
	"{}" | save -f ($w.app | path join gen index.json)
	"{}" | save -f ($w.app | path join gen other.json)
	let cue = ($w.app | path join release.cue)
	let base = (open --raw $cue)
	# ignored: not staged without the include
	let plain = (in-world $w $release_nu --app $w.app --check --build)
	assert equal $plain.exit_code 0 $"($plain.stdout)\n($plain.stderr)"
	assert (not ("./gen/index.json" in (open --raw ($w.dir | path join bake_tree) | lines))) "an ignored file is not staged by itself"
	# named: staged, and only it
	$"($base)\nNode: build: include: [\"gen/index.json\"]\n" | save -f $cue
	let r = (in-world $w $release_nu --app $w.app --check --build)
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	let tree = (open --raw ($w.dir | path join bake_tree) | lines)
	assert ("./gen/index.json" in $tree) $"the named file is staged: ($tree | str join ' ')"
	assert (not ("./gen/other.json" in $tree)) "a file it does not name is not"
	# missing: says so, builds nothing
	rm -f ($w.dir | path join bake_tree)
	$"($base)\nNode: build: include: [\"gen/gone.json\"]\n" | save -f $cue
	let m = (in-world $w $release_nu --app $w.app --check --build)
	assert ($m.exit_code != 0) "a missing file fails"
	assert (has $m.stderr "build.include names gen/gone.json, which is not a file") $m.stderr
	assert (not (($w.dir | path join bake_tree) | path exists)) "nothing was built"
	# secret-looking: refused
	"S" | save -f ($w.app | path join gen secrets.yaml)
	$"($base)\nNode: build: include: [\"gen/secrets.yaml\"]\n" | save -f $cue
	let k = (in-world $w $release_nu --app $w.app --check --build)
	assert ($k.exit_code != 0) "a secret-looking file fails"
	assert (has $k.stderr "looks like a secret") $k.stderr
	# not a path inside the app
	$"($base)\nNode: build: include: [\"../x\"]\n" | save -f $cue
	let o = (in-world $w $release_nu --app $w.app --check --build)
	assert ($o.exit_code != 0) "an escaping path fails the schema"
	rm -rf $w.dir
}

def test_a_staging_that_cannot_set_the_files_times_lends_and_makes_no_upload_id [] {
	print "test a build whose staged files could not all be given their times (a file named with a leading quote) is lent no stored ID and makes none, and the next build with times is lent the one that was kept..."
	let w = (sandbox)
	let ids = ($w.dir | path join builder-home upload-ids)
	let good = (in-world $w $release_nu --app $w.app --check --build)
	assert equal $good.exit_code 0 $"($good.stdout)\n($good.stderr)"
	let kept = (open --raw (ls $ids | get name | first) | str trim)
	rm -f ($w.dir | path join buildx_node_id)
	"x" | save -f ($w.app | path join '"quoted.txt')
	let odd = (in-world $w $release_nu --app $w.app --check --build)
	assert equal $odd.exit_code 0 $"($odd.stdout)\n($odd.stderr)"
	assert (open --raw ($w.dir | path join bake_tree) | str contains '"quoted.txt') "the file was staged"
	assert (has $odd.stderr "no stored upload identity") $odd.stderr
	assert (not ($w.dir | path join buildx_node_id | path exists)) "the builder was made with no ID in its config"
	assert equal (ls $ids | get name | each {|f| open --raw $f | str trim }) [$kept] "the stored ID was not taken, replaced or added to"
	rm -f ($w.app | path join '"quoted.txt')
	let again = (in-world $w $release_nu --app $w.app --check --build)
	assert equal $again.exit_code 0 $"($again.stdout)\n($again.stderr)"
	assert equal (open --raw ($w.dir | path join buildx_node_id) | str trim) $kept "with times again, the kept ID is lent"
	rm -rf $w.dir
}

def test_a_local_push_renews_the_lease_before_each_archive_and_the_base_copy [] {
	print "test a local build's push renews the registry lease before every archive it pushes, so a renewal refused after the first one stops it with the rest unpushed..."
	let w = (sandbox)
	local-builder $w
	# the first renewal is the one before the push, the second the one before the first archive, the third is refused
	"3" | save -f ($w.state | path join lease_patch_fail_from)
	let r = (in-world $w $release_nu --app $w.app)
	assert ($r.exit_code != 0) "the release stops"
	assert (has $r.stderr "kubectl patch lease") $r.stderr
	let pushes = (open --raw ($w.dir | path join crane.log) | lines | where {|l| $l | str starts-with "push " })
	assert equal ($pushes | length) 1 "one archive was pushed, not all six"
	rm -rf $w.dir
}

def test_a_local_push_renews_the_lease_before_it_copies_the_database_base [] {
	print "test a local build whose database stage sits on a pinned base renews the lease before it copies that base: a renewal refused there leaves the six images pushed and the base uncopied..."
	let w = (sandbox)
	local-builder $w
	# the staged app has a database stage that only copies SQL onto a base pinned by digest (the fake compose answers it, as for a tenant's)
	cp (release-input fixtures/game/Dockerfile.database) ($w.app | path join Dockerfile.database)
	# the renewal before the push, then one before each of the six archives, then the one before the base copy
	"8" | save -f ($w.state | path join lease_patch_fail_from)
	let r = (in-world $w $release_nu --app $w.app)
	assert ($r.exit_code != 0) $"($r.stdout)\n($r.stderr)"
	assert (has $r.stderr "kubectl patch lease") $r.stderr
	let crane = (open --raw ($w.dir | path join crane.log))
	assert equal ($crane | lines | where {|l| $l | str starts-with "push " } | length) 6 "every image was pushed"
	assert (not ($crane | str contains "copy --insecure")) "the base was not copied"
	rm -rf $w.dir
}
