#!/usr/bin/env nu
# Run with: nu node/engine/release_test.nu   (needs `cue` and the CUE registry, and `PRONTO_RUNTIME` or
# mise's github:bonisoft3/pronto@1.21.0: the seven helpers imported from upstream run for real)
#
# The release flow (release.nu) over fakes of kubectl, sops, ssh, nc, curl, docker (with buildx) and crane on
# the PATH: kubectl keeps a cluster's state in files and logs every call and the objects it was given, docker
# logs its calls and answers a build's metadata file. Nothing here reaches a cluster, a registry or a project.

const engine_dir = path self .

use std/assert

# The newest validated module (runtime.nu) the fixture renders with, and the runtime an app that pins it runs
# (its distribution config's tool version; contract_test.nu holds that).
const pin = "1.21.1"
const runtime_pin = "1.21.0"
const release_nu = (path self release.nu)

# The runtime upstream pronto 1.21.0 is installed as.
def runtime-dir []: nothing -> string {
	if ($env.PRONTO_RUNTIME? | is-not-empty) { $env.PRONTO_RUNTIME } else { ^mise where $"github:bonisoft3/pronto@($runtime_pin)" | str trim }
}

# Check dynamic reads where they happen, including calls through shared helpers.
def release-input [file: string, --members: string] {
	let path = ($engine_dir | path join $file)
	let files = if $members == null { [$path] } else { glob $"($path)/($members)" --no-dir }
	for f in $files {
		let relative = ($f | path relative-to $engine_dir)
		assert ($env.RELEASE_EXCLUDED | all {|pattern| $relative !~ $pattern }) $"undeclared release input: ($relative)"
	}
	$path
}

def test-data [expression: string, --external] {
	# The tests package imports externalsecret too.
	let cases = (release-input tests/externalsecret --members '*.cue')
	let package = if $external { $cases } else { release-input tests --members '*.cue' }
	do { cd $package; ^cue export . -e $expression --out json } | complete
}

# A scratch world: the fake tools, their state, and the fixture app with the engine's schema written
# into it as the engine writes it into an app.
# `--held` leaves the engine's own setting, the registry clean-up held for every app: the other tests of a release run the clean-up (their copy of the
# schema says `on`, the one place that setting can be changed from), since what they hold is the clean-up's own behaviour.
def sandbox [--fixture: string = "aprende", --held]: nothing -> record {
	let d = (mktemp -d -t node-test.XXXXXX | str trim)
	for p in [bin state state/revision $fixture] { mkdir ($d | path join $p) }
	^cp -R (release-input $"fixtures/($fixture)/." --members '**/*') ($d | path join $fixture)
	# the build's context is the app as git sees it
	do { cd ($d | path join $fixture); ^git init -q . } | ignore
	let mod = ($d | path join $fixture cue.mod module.cue)
	open $mod | str replace -r 'pronto@v1": v: "[^"]+"' $'pronto@v1": v: "v($pin)"' | save -f $mod
	mkdir ($d | path join $fixture node schema)
	cp ($engine_dir | path join schema node.cue) ($d | path join $fixture node schema node.cue)
	if not $held { let f = ($d | path join $fixture node schema node.cue); open --raw $f | str replace 'collect: "held"' 'collect: "on"' | save -f $f }
	cp (release-input fixtures/fake-kubectl) ($d | path join bin kubectl)
	r#'
#!/bin/sh
d="$(dirname "$0")/.."
echo "$*" >> "$d/sops.log"
echo "${SOPS_AGE_KEY:-}" > "$d/sops.key"
case "$*" in
  "-d "*) cat "$d/sops.yaml" ;;
  *) echo "sops: unexpected $*" >&2; exit 1 ;;
esac
'# | str trim --left | save -f ($d | path join bin sops)
	# No test of a sandbox reaches the real Keychain: its `security` finds no item.
	r#'
#!/bin/sh
echo "security: item not found" >&2
exit 44
'# | str trim --left | save -f ($d | path join bin security)
	^chmod +x ($d | path join bin security)
	# nc answers once the fake ssh has started.
	r#'
#!/bin/sh
d="$(dirname "$0")/.."
[ -f "$d/ssh_started" ] || [ -f "$d/state/portforward.pid" ]
'# | str trim --left | save -f ($d | path join bin nc)
	r#'
#!/bin/sh
d="$(dirname "$0")/.."
echo "$*" >> "$d/ssh.log"
printf '%s\n' "$@" > "$d/ssh.argv"
if [ -f "$d/ssh_denied" ]; then echo "user@node: Permission denied (publickey)." >&2; exit 255; fi
echo $$ > "$d/ssh.pid"
[ ! -f "$d/ssh_noise" ] || echo "setsockopt TCP_NODELAY: Operation not supported on socket" >&2
# a -L whose local end is a socket: listen on it while this ssh lives, as ssh does
for a in "$@"; do
  case "$a" in
    /*.sock:*)
      p="${a%%:*}"
      python3 -I -c 'import os,socket,sys;pp=os.getppid();s=socket.socket(socket.AF_UNIX);s.bind(sys.argv[1]);s.listen(5);s.settimeout(0.3)
while os.getppid()==pp:
  try: s.accept()
  except socket.timeout: pass' "$p" &
      while [ ! -S "$p" ]; do sleep 0.05; done ;;
  esac
done
if [ -f "$d/ssh_dies" ]; then
  # a tunnel that dies when the test kills it, saying what ssh says; ssh_dies_once makes only this ssh die, the next lives.
  # The trap is set and the markers are gone before ssh_started shows, so the test never kills it before it can answer.
  [ ! -f "$d/ssh_dies_once" ] || rm -f "$d/ssh_dies" "$d/ssh_dies_once"
  sleep 60 & s=$!
  trap 'kill $s; echo "Timeout, server not responding." >&2; exit 255' TERM
  touch "$d/ssh_started"
  wait
fi
touch "$d/ssh_started"
exec sleep 60
'# | str trim --left | save -f ($d | path join bin ssh)
	# docker: compose config, and buildx as a remote builder would answer. A bake writes its metadata file (a
	# digest per target, the hash of its name) and keeps the tree it ran in, the compose it read and its builder.
	r#'
#!/bin/sh
d="$(dirname "$0")/.."
echo "$*" >> "$d/docker.log"
case "$*" in
  *"compose"*"config --format json"*) env > "$d/compose_env"; [ -z "$DOCKER_CONFIG" ] || readlink "$DOCKER_CONFIG/cli-plugins/docker-compose" >> "$d/compose_plugins"; cat "$d/compose.json" ;;
  *"compose"*"config"*) env > "$d/staged_compose_env"
    # a staged game with a database stage (fixtures/game/Dockerfile.database) answers the stage a tenant's database build is: copy-only, on the base `base_ref` names
    if [ -f "$PWD/Dockerfile.database" ]; then
      ref=$(cat "$d/base_ref" 2>/dev/null || echo "bonitao/mecha-database:0.36.1@sha256:5d6f9f38a065c1c001656b4e667f875145a3179c92af0bd07f6f414c75788598")
      printf 'services:\n  database:\n    build:\n      context: %s\n      dockerfile: Dockerfile.database\n      target: database\n      additional_contexts:\n        base: docker-image://%s\n' "$PWD" "$ref"
    else echo "services: {}"; fi ;;
  "buildx version") echo "github.com/docker/buildx v0 fake" ;;
  "buildx create "*) if [ -f "$d/create_exists" ]; then touch "$d/builder_made"; echo "ERROR: existing instance for pronto-node-build but no append mode" >&2; exit 1; fi; echo "$DOCKER_CONFIG" > "$d/docker_config"; echo "$BUILDX_CONFIG" > "$d/buildx_config"; ls -A "$BUILDX_CONFIG" > "$d/buildx_config_files" 2>/dev/null; [ ! -f "$BUILDX_CONFIG/.buildNodeID" ] || cp "$BUILDX_CONFIG/.buildNodeID" "$d/buildx_node_id"; name=""; prev=""; for a in "$@"; do [ "$prev" = --name ] && name="$a"; prev="$a"; done; mkdir -p "${BUILDX_CONFIG:-$DOCKER_CONFIG/buildx}/instances" && touch "${BUILDX_CONFIG:-$DOCKER_CONFIG/buildx}/instances/$name"; touch "$d/builder_made" ;;
  "buildx inspect "*) if [ -f "$d/builder_absent" ] && [ ! -f "$d/builder_made" ]; then echo "ERROR: no builder" >&2; exit 1; fi; if [ -f "$d/platform_arm" ]; then echo "Platforms:        linux/arm64"; else echo "Platforms:        linux/amd64, linux/amd64/v2, linux/386"; fi ;;
  "buildx rm "*) ;;
  "buildx bake "*)
    pwd > "$d/bake_pwd"
    env > "$d/bake_env"
    # a build before the tunnel and the registry's lease: neither exists yet when a local build bakes
    [ -f "$d/ssh.log" ] && echo yes > "$d/bake_after_tunnel"
    grep -c "registry-lease-" "$d/state/calls.jsonl" > "$d/bake_lease_calls" 2>/dev/null
    cat > "$d/bake_compose"
    find . -type f | sort > "$d/bake_tree"
    if [ -f "$d/bake_fail" ]; then { echo "ERROR: failed to solve"; cat "$d/bake_fail"; } >&2; exit 1; fi
    meta=""; targets=""; skip=0; builder=""
    for a in "$@"; do
      if [ $skip = 1 ]; then
        skip=0
        [ "$prev" = --metadata-file ] && meta="$a"
        [ "$prev" = --builder ] && builder="$a"
        # a tenant's bake writes each target as an OCI archive (--set <t>.output=type=oci,dest=<file>) and pushes nothing
        case "$prev$a" in --set*.output=type=oci,dest=*) tar -cf "${a#*dest=}" -T /dev/null ;; esac
        continue
      fi
      case "$a" in
        buildx|bake) ;;
        -f|--builder|--metadata-file|--set) skip=1; prev="$a" ;;
        -*) ;;
        *) targets="$targets $a" ;;
      esac
    done
    # buildx finds the builder in the config folder the bake runs with, as create made it there: a bake whose environment lacks the BUILDX_CONFIG
    # the builder was made in answers what buildx answers (the remote builders are the `node-` ones; the local one is made by an earlier release)
    case "$builder" in node-*) [ -e "${BUILDX_CONFIG:-$DOCKER_CONFIG/buildx}/instances/$builder" ] || { echo "ERROR: no builder \"$builder\" found" >&2; exit 1; } ;; esac
    # bake_plan: one word per bake call, in order: lost (buildx's last line says the buildkitd lost the job, after a metadata file written in part: the status stream's form),
    # ping (the same, in the gateway's Ping form), buildsolve and buildreturn (the gateway's other calls, which buildkit's client wraps in "failed to run Build function"), pingview (Ping's line, then buildx's build-details line), other (the last line is another error
    # that holds the words), step (a step prints that line and the bake fails for the step's own reason), dead (ssh dies, then lost), hang; ok or no word: it builds.
    # The refusals, whose last line is not a lost job: pingother (the Ping fails for another reason), pingafter (another error that holds the Ping's words at its end), pingmethod (a call the gateway does not have), pingend (the Ping line with more after the job's ID), pingstep (the Ping line behind a step's `#9 3.1 ` prefix), pingtail (the Ping line, then another last line), pingviewother (the Ping line, then a build-details line of another kind of address), term (a lost-job last line, but the process is ended with TERM: exit 143), buildresolve (ResolveImageConfig).
    # With a plan the digests are of the target and the number of the call, to tell which try's they are.
    n=$(cat "$d/bake_n" 2>/dev/null || echo 0); n=$((n + 1)); echo $n > "$d/bake_n"
    plan=""; salt=""
    if [ -f "$d/bake_plan" ]; then plan=$(sed -n "${n}p" "$d/bake_plan"); salt=$n; fi
    # buildx names the target only when the bake has more than one
    if [ "$(echo $targets | wc -w)" -gt 1 ]; then pfx="target crud: "; spfx="target auth: "; else pfx=""; spfx=""; fi
    lostline="ERROR: ${spfx}failed to receive status: rpc error: code = NotFound desc = no such job a1b2c3d4e5f6g7h8i9j0k1l2m"
    pingline="ERROR: ${pfx}NotFound: forwarding Ping: no such job z9y8x7w6v5u4t3s2r1q0p9o8n"
    case "$plan" in
      ping) lostline="$pingline"; plan=lost ;;
      buildsolve) lostline="ERROR: ${pfx}failed to run Build function: NotFound: forwarding Solve: no such job z9y8x7w6v5u4t3s2r1q0p9o8n"; plan=lost ;;
      buildreturn) lostline="ERROR: ${pfx}failed to run Build function: NotFound: forwarding Return: no such job z9y8x7w6v5u4t3s2r1q0p9o8n"; plan=lost ;;
      pingview) lostline="$pingline
View build details: docker-desktop://dashboard/build/node-x/node-x0/zzzzzzzzzzzzzzzzzzzzzzzzz"; plan=lost ;;
      pingend) lostline="$pingline: exit code: 2"; plan=lost ;;
      buildresolve) lostline="ERROR: ${pfx}failed to run Build function: NotFound: forwarding ResolveImageConfig: no such job z9y8x7w6v5u4t3s2r1q0p9o8n"; plan=lost ;;
      pingstep) lostline="#9 3.1 $pingline"; plan=lost ;;
      pingtail) lostline="$pingline
some other trailing line"; plan=lost ;;
      pingviewother) lostline="$pingline
View build details: https://example.invalid/build/zzzzzzzzzzzzzzzzzzzzzzzzz"; plan=lost ;;
      term) lostline="$pingline" ;;
      pingother) lostline="ERROR: ${pfx}NotFound: forwarding Ping: context deadline exceeded"; plan=lost ;;
      pingafter) lostline="ERROR: ${pfx}failed to solve: process \"/bin/sh -c make\" did not complete successfully: exit code: 2: NotFound: forwarding Ping: no such job z9y8x7w6v5u4t3s2r1q0p9o8n"; plan=lost ;;
      pingmethod) lostline="ERROR: ${pfx}NotFound: forwarding Dial: no such job z9y8x7w6v5u4t3s2r1q0p9o8n"; plan=lost ;;
    esac
    case "$plan" in
      lost|dead|hang|term) [ -z "$meta" ] || printf '{"%s":{"containerimage.dig' "${targets# }" > "$meta" ;;
    esac
    case "$plan" in
      lost) echo "#6 0.5 resolving" >&2; echo "$lostline" >&2; exit 1 ;;
      dead) kill "$(cat "$d/ssh.pid")"; sleep 0.5; echo "$lostline" >&2; exit 1 ;;
      hang) sleep 60; exit 1 ;;
      term) echo "#6 0.5 resolving" >&2; echo "$lostline" >&2; exit 143 ;;
      other) echo "#9 ERROR: process did not complete successfully: exit code: 1" >&2; echo "ERROR: failed to solve: no such job k3x9w0q" >&2; exit 1 ;;
      step) echo "$lostline" >&2; echo "#9 3.1 rpc error: code = NotFound desc = no such job k3x9w0q" >&2; echo "#9 ERROR: process \"/bin/sh -c make\" did not complete successfully: exit code: 2" >&2; echo "ERROR: failed to solve: process \"/bin/sh -c make\" did not complete successfully: exit code: 2" >&2; exit 1 ;;
    esac
    [ -n "$meta" ] || exit 0
    printf '{' > "$meta"; sep=""
    for t in $targets; do
      printf '%s"%s":{"containerimage.digest":"sha256:%s"}' "$sep" "$t" "$(printf %s "$t$salt" | shasum -a 256 | cut -d' ' -f1)" >> "$meta"; sep=","
    done
    printf '}' >> "$meta" ;;
esac
'# | str trim --left | save -f ($d | path join bin docker)
	# crane reads the database image's config from the node's registry
	r#'
#!/bin/sh
d="$(dirname "$0")/.."
echo "$*" >> "$d/crane.log"
# `crane push <layout> <ref>`: the pinned reference it answers, the digest the hash of the reference
case "$1" in
  push) if [ -f "$d/crane_push_fail" ]; then echo "UNAUTHORIZED: fake" >&2; exit 1; fi; grep -c "registry-lease-" "$d/state/calls.jsonl" >> "$d/crane_lease_calls" 2>/dev/null; for a; do ref="$a"; done; printf '%s@sha256:%s\n' "${ref%:*}" "$(printf %s "$ref" | shasum -a 256 | cut -d' ' -f1)"; exit 0 ;;
  copy) exit 0 ;;
  digest) cat "$d/crane_digest" 2>/dev/null || echo "sha256:5d6f9f38a065c1c001656b4e667f875145a3179c92af0bd07f6f414c75788598"; exit 0 ;;
esac
if [ -f "$d/crane_nopg" ]; then echo '{"config":{"Env":["PATH=/bin"]}}'; else echo '{"config":{"Env":["PATH=/bin","PG_MAJOR=17"]}}'; fi
'# | str trim --left | save -f ($d | path join bin crane)
	# curl: the registry answers 200 through the tunnel, unless it is down
	r#'
#!/bin/sh
d="$(dirname "$0")/.."
case "$*" in
  *"/v1.0"*)
    out=""; prev=""; for a in "$@"; do [ "$prev" = "-o" ] && out="$a"; prev="$a"; done
    echo "$*" >> "$d/door_curl.log"
    if [ -f "$d/host_unreachable" ]; then printf 000; exit 6; fi
    if [ -f "$d/probe_502" ]; then echo "bad gateway" > "$out"; printf 502; exit 0; fi
    if [ -f "$d/probe_timeout" ]; then printf 000; exit 28; fi
    case "$*" in
      *"/CRUD/v1.0/metadata"*) if [ -f "$d/upper_open" ]; then echo '{"id":"caddy","runtimeVersion":"1.16.21","components":[]}' > "$out"; printf 200; exit 0; fi ;;
      *"/Img/v1.0-alpha1/metadata"*) if [ -f "$d/upper_img_proxied" ]; then echo 'upstream' > "$out"; printf 403; exit 0; fi ;;
    esac
    case "$*" in
      *"/img/v1.0/metadata"*) if [ -f "$d/img_500" ]; then echo 'ERR_DIRECT_INVOKE failed to resolve address' > "$out"; printf 500; exit 0; fi ;;
      *"/blobs/v1.0-alpha1/metadata"*) if [ -f "$d/blobs_alpha_proxied" ]; then echo 'upstream' > "$out"; printf 403; exit 0; fi ;;
    esac
    case "$*" in
      *"/crud/v1.0/metadata"*) if [ -f "$d/metadata_open" ]; then echo '{"id":"caddy","runtimeVersion":"1.16.21","components":[]}' > "$out"; printf 200; exit 0; fi ;;
      *"/invoke/"*) if [ -f "$d/invoke_by_path" ]; then echo ok > "$out"; printf 200; exit 0; fi ;;
      *"/img/v1.0/metadata"*) if [ -f "$d/img_open" ]; then echo '{"id":"imgproxy","runtimeVersion":"1.16.21"}' > "$out"; printf 200; exit 0; fi ;;
    esac
    case "$*" in
      *"--path-as-is"*) echo "$*" >> "$d/path_as_is.log"; if [ -f "$d/dotdot_open" ]; then echo '{"id":"caddy","runtimeVersion":"1.16.21"}' > "$out"; printf 200; exit 0; fi ;;
    esac
    case "$*" in
      *"/crud/v1.0/"*|*"/CRUD/v1.0/"*|*"/img/v1.0"*|*"/Img/v1.0"*|*"/blobs/v1.0"*|*"/BLOBS/v1.0"*|*"/electric/v1.0"*)
        # a guarded path: the doorguard's own 404 and its body; guard_old is a door whose doorguard pin is older (an empty body), guard_postgrest one with no guard
        if [ -f "$d/guard_postgrest" ]; then echo '{"code":"PGRST125","message":"Invalid path specified in request URL"}' > "$out"; printf 404; exit 0; fi
        # guard_other_404: a proxied 404 of another body on /img, /blobs and /electric only (the /crud paths keep the guard's answer)
        case "$*" in *"/crud/"*|*"/CRUD/"*) ;; *) if [ -f "$d/guard_other_404" ]; then echo 'not found' > "$out"; printf 404; exit 0; fi ;; esac
        if [ -f "$d/guard_old" ]; then : > "$out"; printf 404; exit 0; fi
        printf doorguard > "$out"; printf 404; exit 0 ;;
      *"/crud/"*) echo '{"code":"PGRST125","message":"Invalid path specified in request URL"}' > "$out"; printf 404; exit 0 ;;
    esac
    echo "404 page not found" > "$out"; printf 404; exit 0 ;;
esac
if [ -f "$d/registry_dead" ]; then printf 000; exit 7; fi
case "$*" in
  *"/blobs/sha256:"*)
    echo "$*" >> "$d/blob_curl.log"
    # What `-w "\n%{http_code} %{size_download}"` makes: a line with the status and the bytes that came. blob_500 / blob_404 /
    # blob_200 / blob_timeout (curl exit 28): every blob answers so. blob_cutoff: 206 with no body, curl exit 18, as distribution
    # <= 3.1.2 answers for a layer its cache lists and the collector deleted; blob_404_once: the same until the registry is restarted.
    # blob_416: the layer (by its digest) answers 416, the answer for an empty blob. A ranged GET otherwise answers 206 and one byte.
    cut() { echo "curl: (18) transfer closed with outstanding read data remaining" >&2; printf '\n206 0'; exit 18; }
    if [ -f "$d/blob_500" ]; then printf '\n500 0'; exit 0; fi
    if [ -f "$d/blob_404" ]; then printf '\n404 0'; exit 0; fi
    if [ -f "$d/blob_200" ]; then printf '\n200 100'; exit 0; fi
    if [ -f "$d/blob_timeout" ]; then echo "curl: (28) Operation timed out" >&2; exit 28; fi
    if [ -f "$d/blob_cutoff" ]; then cut; fi
    if [ -f "$d/blob_404_once" ] && [ ! -f "$d/state/registry_restarted" ]; then cut; fi
    if [ -f "$d/blob_416" ]; then case "$*" in *"blobs/sha256:dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd"*) printf '\n416 0'; exit 0 ;; esac; fi
    printf '\n206 1'; exit 0 ;;
  *"/manifests/sha256:"*)
    echo "$*" >> "$d/manifest_curl.log"
    # the body, then a line with the status: what `-w "\n%{http_code}"` makes. manifest_500, manifest_cutoff (curl exit 18),
    # manifest_404 (always), manifest_404_for (a repo's name: always, for it only), manifest_404_once (until the registry is restarted)
    if [ -f "$d/manifest_cutoff" ]; then echo "curl: (18) transfer closed with outstanding read data remaining" >&2; exit 18; fi
    if [ -f "$d/manifest_500" ]; then printf '\n500'; exit 0; fi
    if [ -f "$d/manifest_404" ]; then printf '\n404'; exit 0; fi
    if [ -f "$d/manifest_404_for" ]; then case "$*" in *"/v2/$(cat "$d/manifest_404_for")/"*) printf '\n404'; exit 0 ;; esac; fi
    if [ -f "$d/manifest_404_once" ] && [ ! -f "$d/state/registry_restarted" ]; then printf '\n404'; exit 0; fi
    if [ -f "$d/manifest_index" ]; then case "$*" in *"manifests/sha256:1111111111111111111111111111111111111111111111111111111111111111") printf '{"manifests":[{"digest":"sha256:2222222222222222222222222222222222222222222222222222222222222222"}]}\n200'; exit 0 ;; esac; fi
    layer_size=20; [ -f "$d/zero_layer" ] && layer_size=0
    printf '{"config":{"digest":"sha256:cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc","size":10},"layers":[{"digest":"sha256:dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd","size":%s}]}\n200' "$layer_size"; exit 0 ;;
esac
printf 200
'# | str trim --left | save -f ($d | path join bin curl)
	# deno registers the OIDC clients (register.ts: it answers the settings it was given, as for a provider whose client id is
	# not "origin") and signs the service token; it is not run for real here, and every call is logged. Two stand-ins a test opts into by writing the file:
	# register.nu (the answer: the settings with the ids a registration gave, from a script that reads the settings on stdin), and always shape.nu, which is
	# upstream's brokeredSettings (`deno eval` of the engine's shaped-clients) written in nu (a file eval_fails makes that eval fail, as a runtime without the export does). What register.ts was given is kept in register_in.log.
	r#'
#!/bin/sh
d="$(dirname "$0")/.."
echo "$*" >> "$d/deno.log"
case "$1" in eval) if [ -f "$d/eval_fails" ]; then echo "error: The requested module does not provide an export named 'brokeredSettings'" >&2; exit 1; fi; case "$*" in *registerClients*) ;; *) NO_REGISTER_CLIENTS=1; export NO_REGISTER_CLIENTS ;; esac; exec NU_EXE --no-config-file "$d/shape.nu" ;; esac
case "$*" in
	*register.ts*)
		in=$(cat); printf '%s\n' "$in" | tr -d '\n' >> "$d/register_in.log"; echo >> "$d/register_in.log"
		# register.ts's main shapes the settings by the broker (brokeredSettings) before it registers
		broker=$(echo "$*" | sed -n 's/.*--broker \([^ ]*\).*/\1/p')
		in=$(printf '{"settings":%s,"broker":"%s"}' "$in" "$broker" | NU_EXE --no-config-file "$d/shape.nu")
		if [ -f "$d/register.nu" ]; then printf '%s' "$in" | NU_EXE --no-config-file "$d/register.nu"; else printf '%s' "$in"; fi ;;
	*) cat >/dev/null; echo fake.service.token ;;
esac
'# | str replace NU_EXE ($nu.current-exe | to nuon) --all | str trim --left | save -f ($d | path join bin deno)
	r#'
const here = (path self .)
let p = (open --raw /dev/stdin | from json)
let broker = ($p.broker? | default "")
mut out = $p.settings
for prov in ($p.settings.OIDC_PROVIDERS? | default "" | split row "," | each { str trim } | where {|x| $x != "" and $x != "bluesky" }) {
	let up = ($prov | str upcase)
	let own = ($p.settings | get -o $"OIDC_($up)_ISSUER" | default "")
	if $broker == "" or ($own != "" and not (($p.settings | get -o $"OIDC_($up)_CLIENT_ID") == "origin" and ($p.settings | get -o $"OIDC_($up)_AUTHORIZE_PARAMS") == $"provider=($prov)")) { continue }
	$out = ($out | reject -o $"OIDC_($up)_INTERNAL" $"OIDC_($up)_CLIENT_SECRET" $"OIDC_($up)_CREDENTIAL" | merge {$"OIDC_($up)_ISSUER": $broker, $"OIDC_($up)_CLIENT_ID": "origin", $"OIDC_($up)_SCOPE": "openid profile email", $"OIDC_($up)_AUTHORIZE_PARAMS": $"provider=($prov)"})
}
# registerClients (the eval's script says so, or it is register.ts's main): a provider whose issuer is a pronto broker (those listed, one a line, in the file `brokers` beside the fakes) and whose client is still "origin" is marked brokered, from 1.54
let brokers = (if ($here | path join brokers | path exists) { open --raw ($here | path join brokers) | lines } else { [] })
for prov in (if ($env.NO_REGISTER_CLIENTS? | is-empty) { $out.OIDC_PROVIDERS? | default "" | split row "," | each { str trim } | where {|x| $x != "" } } else { [] }) {
	let up = ($prov | str upcase)
	if ($out | get -o $"OIDC_($up)_CLIENT_ID") == "origin" and ($out | get -o $"OIDC_($up)_ISSUER") in $brokers { $out = ($out | upsert $"OIDC_($up)_BROKERED" "true") }
}
$out | to json --raw
'# | save -f ($d | path join shape.nu)
	# tools the preflight wants on the PATH: they are not run here
	"#!/bin/sh\nexit 0\n" | save -f ($d | path join bin docker-buildx)
	for t in [kubectl sops nc ssh docker crane curl docker-buildx deno] { ^chmod +x ($d | path join bin $t) }
	let compose = {services: {
		database: {}, crud: {}, electric: {}, caddy: {}
		auth: {environment: {OIDC_PROVIDERS: "google"}}
		migrate: {environment: {DATABASE_URL: "postgres://x", REQUIRED_TABLES: "a,b"}}
	}}
	$compose | to json | save -f ($d | path join compose.json)
	{dir: $d, app: ($d | path join $fixture), state: ($d | path join state)}
}

# The environment a run has: the fakes first on the PATH, the fakes' state, upstream's runtime.
def --wrapped in-world [w: record, --runtime: string = "", ...rest]: nothing -> record {
	let path = ([($w.dir | path join bin)] | append $env.PATH)
	with-env {PATH: $path, FAKE_DIR: $w.state, PRONTO_RUNTIME: (if ($runtime | is-empty) { runtime-dir } else { $runtime }), PRONTO_NODE_BUILD_HOME: ($w.dir | path join builder-home), SOPS_AGE_KEY: "AGE-SECRET-KEY-FAKE"} {
		do { cd $w.app; ^$nu.current-exe --no-config-file ...$rest } | complete
	}
}

# What the fake kubectl was asked, one line a call, objects expanded to kind/name.
def calls [w: record]: nothing -> list<string> {
	let f = ($w.state | path join calls.jsonl)
	if not ($f | path exists) { return [] }
	open --raw $f | lines | each {|l| $l | from json } | each {|c|
		let objs = ($c.objects | each {|o| $"($o.kind)/($o.name)" })
		$"($c.args | str join ' ')(if ($objs | is-not-empty) { ' <- ' + ($objs | str join ',') } else { '' })"
	}
}

# The calls that change the cluster, as verb and what: no reads, no dry runs.
def writes [w: record]: nothing -> list<string> {
	calls $w | where {|c| ($c | split row " " | first) in [apply delete annotate rollout] and not ($c | str contains "--dry-run") and not ($c | str contains "rollout status") and not ($c | str contains "registry-lease-") and not ($c | str contains "pronto-release -n") and not ($c | str contains "/leases/pronto-release") and not ($c | str contains "registry-gc-lock") and not ($c | str contains "restart-pending") }
}

def script [w: record, body: string]: nothing -> string {
	$"use ($engine_dir | path join release.nu) *; use ($engine_dir | path join render.nu); use ($engine_dir | path join runtime.nu); ($body)"
}

# The release's inputs, as main reads them.
def inputs [w: record, --preview: string = ""]: nothing -> string {
	$"let app_info = \(runtime resolve-app '($w.app)'\); let node = \(render node-config $app_info.cue_path '($preview)'\); let meta = \(render app-meta $app_info.cue_path '($preview)'\); let compose = \(render compose-config $app_info.dir\); let facts = \(render facts $app_info.dir\); let fwd = {api: 1, buildkit: 2, registry: 3};"
}

def pushed-json [...extra: string]: nothing -> string {
	let digest = "sha256:" + ("a" | fill -c "a" -w 64)
	let svcs = [database crud electric auth caddy migrate] | append $extra
	($svcs | each {|s| [$s {tag: (if $s == "database" { "17" } else { "release" }), digest: $digest}] } | into record) | to nuon
}

def main [
	--plan          # Print the validated group inputs for CI, without running cases
	--group: string # Run only this group; omit to run the whole inventory
] {
	let inventory = (^cue export ($engine_dir | path join release_groups.cue) | from json)
	let groups = ($inventory.groups | transpose name spec)
	let extra = (scope commands | where name =~ '^test_' | get name)
	assert ($extra | is-empty) $"release coverage: missing ($extra)"
	let owned = ($groups | get spec.cases | flatten)
	let duplicate = ($owned | uniq --repeated)
	assert ($duplicate | is-empty) $"release coverage: duplicate ($duplicate)"
	if $group != null and $group not-in $groups.name { error make {msg: $"unknown release group: ($group)"} }
	let leaves = ($groups | each {|g| $"tests/release/($g.name).nu" })
	let files = (glob $"($engine_dir)/tests/release/*.nu" | each {|f| $f | path relative-to $engine_dir })
	let unowned = ($files | where {|f| $f not-in $leaves })
	assert ($unowned | is-empty) $"release coverage: unowned files ($unowned)"
	# Ask the parser that actually loads each group. This includes source-env,
	# multiline imports and transitive imports, even through a shared helper.
	let selected = ($groups | where {|g| $plan or $group == null or $g.name == $group })
	let checked = ($selected | each {|g|
		let file = ($engine_dir | path join tests release $"($g.name).nu")
		assert ($file | path exists) $"release coverage: unknown ($g.spec.cases)"
		let inspect = "{cases: (scope commands | where name =~ '^test_' | get name), files: (view files | get filename)} | to json --raw"
		let loaded = (^$nu.current-exe -n -c $"source ($file | to nuon); ($inspect)" | from json)
		let defined = $loaded.cases
		let missing = ($defined | where {|t| $t not-in $g.spec.cases })
		let unknown = ($g.spec.cases | where {|t| $t not-in $defined })
		assert ($missing | is-empty) $"release coverage: missing ($missing)"
		assert ($unknown | is-empty) $"release coverage: unknown ($unknown)"
		let modules = ($loaded.files | where {|p| $p | str starts-with '/' } | each {|p| $p | path expand --no-symlink | path relative-to $engine_dir })
		{name: $g.name, modules: $modules}
	})
	if $plan {
		# Only release-input checks a read of data the inventory guards. A read
		# that skips it lets the group reuse a stale pass when that data changes.
		let sources = (glob $"($engine_dir)/{release_test.nu,tests/release/*.nu,tests/helpers/*.nu}" --no-dir | sort)
		# The brackets keep these patterns from matching their own lines.
		let direct = ($sources | each {|f|
			open --raw $f | lines | enumerate | where {|l| ($l.item =~ 'node/engine/tes[t]s|path[ ]join (fixtures|host[.]cue|tests)') and not ($l.item | str contains release-input) and not ($l.item =~ 'path[ ]join tests release ') } | each {|l| $"($f | path relative-to $engine_dir):($l.index + 1)" }
		} | flatten)
		assert ($direct | is-empty) $"release data read outside release-input: ($direct)"
		# Unknown paths and shared data (including SQL) always invalidate all.
		let paths = (do { cd $engine_dir; ^git ls-files -z --cached --others --exclude-standard -- . }
			| split row (char nul) | compact --empty | sort)
		let imports = ($checked.modules | flatten | uniq)
		for f in ($inventory.required | append $imports | append $leaves) {
			assert ($f in $paths) $"missing engine input: ($f)"
		}
		let rules = ($inventory.readers | transpose pattern readers)
		for name in ($rules.readers | flatten | uniq) {
			assert ($name in $groups.name) $"unknown release reader: ($name)"
		}
		# A dynamic read can add readers even to a statically imported file.
		let data = ($paths | each {|p|
			let readers = ($rules | where {|r| $p =~ $r.pattern } | get readers | flatten)
			if ($readers | is-not-empty) or $p not-in $imports { {file: $p, readers: $readers} }
		})
		return ($checked | each {|g|
			let reads = ($data | where {|d| ($d.readers | is-empty) or $g.name in $d.readers } | get file | append $inventory.required)
			let files = ($reads | append $g.modules | uniq | sort | each {|f| $"node/engine/($f)" })
			{name: $g.name, paths: $files}
		} | to json --raw)
	}
	for g in $selected {
		# Nu resolves commands at parse time. Source the definitions in a fresh
		# process per group and call only the checked names, never CLI text.
		let calls = ($g.spec.cases | each {|t| $"($t); print 'PASS ($t)'" } | str join (char nl))
		let start = (date now)
		let file = ($engine_dir | path join tests release $"($g.name).nu")
		let excluded = ($inventory.readers | transpose pattern readers | where {|r| $g.name not-in $r.readers } | get pattern)
		^$nu.current-exe -n -c $"source ($file | to nuon); $env.RELEASE_EXCLUDED = ($excluded | to nuon); ($calls)"
		print $"Group ($g.name): ($g.spec.cases | length) passed in ((date now) - $start)"
	}
	if $group == null { print "All node release tests passed." }
}

# Each apply that carried the database Cluster, in order: whether it was a server dry run, and the image it named.
def cluster-applies [w: record]: nothing -> list {
	if not ($w.state | path join all_objects.jsonl | path exists) { return [] }
	let calls = (open --raw ($w.state | path join calls.jsonl) | lines | each {|l| $l | from json } | where {|c| ($c.objects | is-not-empty) })
	let sent = (open --raw ($w.state | path join all_objects.jsonl) | lines | each {|l| $l | from json })
	$calls | zip $sent | where {|p| ($p.0.args | first) == "apply" and ($p.1 | any {|o| $o.kind? == "Cluster" }) } | each {|p|
		{dry: ($p.0.args | any {|a| $a | str starts-with "--dry-run" }), image: ($p.1 | where kind == Cluster | first | get spec.imageName)}
	}
}

# The rendered Cluster's postgresql.parameters, as a check sends them, written as the node's (cluster_params) with `change` applied.
def seed-cluster-params [w: record, change: closure] {
	let probe = (in-world $w $release_nu --app $w.app --check)
	assert equal $probe.exit_code 0 $"($probe.stdout)\n($probe.stderr)"
	let c = (open --raw ($w.state | path join all_objects.jsonl) | lines | each {|l| $l | from json } | flatten | where kind == Cluster | last)
	do $change $c.spec.postgresql.parameters | to json --raw | save -f ($w.state | path join cluster_params)
	rm -f ($w.state | path join calls.jsonl) ($w.state | path join all_objects.jsonl)
}

# A world whose database changes both its image and its parameters: the node's Cluster runs an older image, with max_wal_senders other than the render's.
def two-step-world [--instances: int = 1]: nothing -> record {
	let w = (sandbox)
	if $instances > 1 { $"\nNode: database: instances: ($instances)\n" | save --append ($w.app | path join release.cue) }
	seed-cluster-params $w {|p| $p | upsert max_wal_senders "1" }
	"reg/aprende-database:17@sha256:old" | save -f ($w.state | path join previous_image)
	$w
}

def release-of [w: record, --waits: int = 0, ...extra: string]: nothing -> record {
	let release = $"release-app $app_info $node $meta $compose $facts [] (pushed-json ...$extra)"
	let body = if $waits > 0 { with-node $w $"upsert waits.primary ($waits) | upsert waits.standbys ($waits)" $release } else { $"(inputs $w) ($release)" }
	in-world $w -c (script $w $body)
}

def status-reads [w: record]: nothing -> int { calls $w | where {|l| $l | str contains "/proxy/pg/status" } | length }

# A world where aprende-crud (3 replicas) and aprende-auth (2) already run, at revision 5.
def quiesce-world []: nothing -> record {
	let w = (sandbox)
	mkdir ($w.state | path join replicas)
	for r in [[n rep]; [crud "3"] [auth "2"]] {
		"5" | save -f ($w.state | path join revision $"aprende-($r.n)")
		$r.rep | save -f ($w.state | path join replicas $"aprende-($r.n)")
	}
	$w
}

def at [log: list<string>, pat: string]: nothing -> int {
	let hit = ($log | enumerate | where {|e| $e.item =~ $pat } | get index)
	if ($hit | is-empty) { -1 } else { $hit | first }
}

def patches [w: record]: nothing -> list<string> { calls $w | where {|c| $c | str starts-with "patch deployment" } }

def replicas-of [w: record, n: string]: nothing -> string { open --raw ($w.state | path join replicas $"aprende-($n)") | str trim }

def held-by [w: record, n: string]: nothing -> bool { $w.state | path join quiesced $"aprende-($n)" | path exists }

const put_back_crud = 'patch deployment aprende-crud -n aprende --type merge -p {"metadata":{"annotations":{"pronto.dev/quiesced-replicas":null}},"spec":{"replicas":3}}'
# Whether `text` holds `needle`, nushell's error rendering having wrapped its lines.
def has [text: string, needle: string]: nothing -> bool {
	let flat = {|t| $t | str replace -a -r '[|\s]+' '' }
	(do $flat $text) | str contains (do $flat $needle)
}

# What the tunnel tests give it: api.ssh and the node-side ports of the build's forwards.
const api = {ssh: "deploy@node.example", remotePort: 6443}
const build = {buildkit: {port: 1234}, registry: {port: 5000}}

def alive [pid: int]: nothing -> bool { (^kill -0 $pid | complete).exit_code == 0 }

# What the 1.28 runtime's k8s release reads (config.json's deployments), as the generated app holds it: a dev one on compose and the live one on k8s.
def deployments-config [--k8s: record = {tier: "production", target: "k8s", identity: {providers: ["google"], broker: "https://id.example.com"}}]: nothing -> record {
	{deployments: {dev: {tier: "dev", target: "compose", identity: {providers: []}}, k8s: $k8s}}
}

# The 1.28 runtime and module (module x.y.3 names the x.y.2 tool): PRONTO_RUNTIME_1_28 (ci installs it), else mise's.
def runtime-dir-1-28 []: nothing -> string {
	let d = if ($env.PRONTO_RUNTIME_1_28? | is-not-empty) { $env.PRONTO_RUNTIME_1_28 } else { ^mise where "github:bonisoft3/pronto@1.28.2" | str trim }
	assert ($d | path join k8s release.nu | path exists) $"no pronto runtime 1.28.2 at ($d): set PRONTO_RUNTIME_1_28 or install github:bonisoft3/pronto@1.28.2"
	$d
}

# An app on module v1.28.3: config.json, and an auth service whose environment is the one 1.28's generate writes (the deployment's configuration, no OIDC_PROVIDERS).
def sandbox-1-28 [--config: record = {}, --auth-env: record = {}]: nothing -> record {
	let w = (sandbox)
	let mod = ($w.app | path join cue.mod module.cue)
	open $mod | str replace -r 'pronto@v1": v: "[^"]+"' 'pronto@v1": v: "v1.28.3"' | save -f $mod
	(if ($config | is-empty) { deployments-config } else { $config }) | to json | save -f ($w.app | path join config.json)
	let compose = (open ($w.dir | path join compose.json) | update services.auth {environment: ({PRONTO_CONFIG: "{\"deployments\":{}}", OIDC_GOOGLE_CLIENT_ID: "client-1", OIDC_GOOGLE_CLIENT_SECRET: "client-secret-value"} | merge $auth_env)})
	$compose | to json | save -f ($w.dir | path join compose.json)
	$w
}

# A fake of upstream's register.ts that registers: each client id still "origin" becomes `registered-<provider>`, and `extra` (a nu pipe) may change more.
def registering [w: record, --extra: string = ""] {
	$"let s = \(open --raw /dev/stdin | from json\); mut o = $s; for k in \($s | columns | where {|c| $c =~ '^OIDC_[A-Z0-9_]*_CLIENT_ID$' and \($s | get $c\) == 'origin' }\) { $o = \($o | upsert $k $\"registered-\(\($k | split row '_' | get 1 | str downcase\)\)\"\) }; $o ($extra) | to json --raw" | save -f ($w.dir | path join register.nu)
}

def register-lines [w: record]: nothing -> list<string> {
	let f = ($w.dir | path join register_in.log)
	if ($f | path exists) { open --raw $f | lines } else { [] }
}

def with-node [w: record, change: string, then: string]: nothing -> string {
	$"(inputs $w) let node = \($node | ($change)\); ($then)"
}

# The docker calls of a world, one line each.
def docker-calls [w: record]: nothing -> list<string> {
	let f = ($w.dir | path join docker.log)
	if ($f | path exists) { open --raw $f | lines } else { [] }
}

# The local ports ssh was asked to forward: api, buildkit, registry.
# A release that went through: exit 0, or 3 where only its registry maintenance failed (the sandbox's registry answers nothing).
def released [r: record]: nothing -> bool {
	$r.exit_code == 0 or ($r.exit_code == 3 and ($r.stderr | str contains "MAINTENANCE FAILED"))
}

def forwarded [w: record]: nothing -> record {
	let p = (open --raw ($w.dir | path join ssh.log) | lines | first | parse --regex '-L (?<p>[^ :]+):' | get p)
	{api: $p.0, buildkit: $p.1, registry: $p.2}
}

def bakes [w: record]: nothing -> int {
	docker-calls $w | where {|l| $l | str starts-with "buildx bake" } | length
}

# The fake curl's log, one entry per call: the status format `-w "\n%{http_code}"` holds a newline, so a call spans two lines.
def curl-log [w: record, file: string]: nothing -> list<string> {
	open --raw ($w.dir | path join $file) | str replace -a "\n" " " | split row "-sS" | each {|e| $e | str trim } | where {|e| $e != "" }
}

def restarts [w: record]: nothing -> int {
	calls $w | where {|c| $c | str starts-with "rollout restart -n pronto-registry deploy/registry" } | length
}

# Every `use X.nu` (or `source`) of a module in the engine, in any directory under it, names a file host.cue writes as `node/<path>`, so
# `pronto-node --engine` writes it: a module it does not write is a parse error in every app's release.
def used-modules [files: list] {
	$files | each {|f|
		let dir = ($f | path dirname)
		open --raw $f | lines
		| each {|l| $l | parse --regex '^\s*(?:export\s+)?(?:overlay\s+)?(?:use|source)\s+["'']?(?:\./)?(?<m>[\w./-]+\.nu)' }
		| flatten | get -o m
		| each {|m| $dir | path join $m | path expand --no-symlink | path relative-to $engine_dir }
	} | flatten | uniq
}

const tenant_ns = "studio-owner-game-1a2b3c4d"
const tenant_host = "game-game.example.com"

# A world for a tenant's release: the game fixture, and the two kubeconfigs of its two actors (files the fake kubectl names its callers by).
def tenant-world [--upstream]: nothing -> record {
	let w = (sandbox --fixture game)
	for f in [publisher.kubeconfig push.kubeconfig] { "" | save -f ($w.dir | path join $f) }
	# the render as PRONTO-2066 leaves it (fixtures/fake-cue), unless `--upstream`: upstream 1.18's, which a tenant's release refuses
	if not $upstream { cp (release-input fixtures/fake-cue) ($w.dir | path join bin cue) }
	$w | insert publisher ($w.dir | path join publisher.kubeconfig) | insert pusher ($w.dir | path join push.kubeconfig)
}
