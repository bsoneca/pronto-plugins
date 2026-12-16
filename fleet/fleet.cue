// fleet: an app's sayt verbs run on a pool of runners instead of the machine the agent's session runs on
// (README.md). What the pool is, written once: the runner image's pins (the Dockerfile is emitted from them),
// what a request may ask, the hosts and their replicas, and the files an app and its repository hold.
@extern(embed)

package fleet

import (
	"encoding/json"
	"strings"
)

_run:        _ @embed(file="run.ts", type=text)
_plan:       _ @embed(file="plan.js", type=text)
_entrypoint: _ @embed(file="runner/entrypoint.sh", type=text)

// The runner image: Ubuntu by digest, its packages from one dated snapshot of Ubuntu's archive (so a rebuild of
// the same commit installs the same versions), GitHub's runner, gh and deno by sha256 of their release assets.
// linux/amd64 only: every host is x64.
image: {
	repo:   "ghcr.io/bsoneca/pronto-fleet-runner"
	ubuntu: "ubuntu:24.04@sha256:168a88cc61bdd95c8f871e3903d4e0a525e340c2b28a70dadd6d1503ecc7c391"
	// snapshot.ubuntu.com's id (`apt-get update --snapshot`), Ubuntu 24.04's apt.
	aptSnapshot: =~"^[0-9]{8}T[0-9]{6}Z$" & "20261215T000000Z"
	// The snapshot is served over https, which the bare base cannot check: its CA bundle first, at noble's release-pocket
	// version (that pocket never changes), from the plain archive, verified by apt's signatures.
	caCertificates: "20240203"
	packages: ["ca-certificates", "curl", "git", "jq", "unzip", "xz-utils", "zstd", "bzip2", "procps", "psmisc",
		"python3", "openssh-client", "tzdata", "libicu74", "libkrb5-3", "liblttng-ust1t64", "libssl3t64", "zlib1g", "build-essential"]
	runner: {version: "2.338.2", sha256: "baebf204307bac6193480852732f0aba2ae97b6c5597c244f4d5558390147c40"}
	gh: {version: "2.106.0", sha256: "a476449fa9625413c54a3734eded62e9e480e49f421ff08e7f3b3879c059a033"}
	deno: {version: "2.9.9", sha256: "96d071a7efe3104f3aab665ea4cfd7be8268a9b0e1ecdb4648b0108da91dd909"}
	// What the pool runs: a digest fleet-image.yml pushed (its summary prints it), never a tag. Built by fleet-image.yml from 1cec80fb.
	pin: =~"^sha256:[0-9a-f]{64}$" & "sha256:a6c3c6f149c7263e88678440467ddfac2b1296b048c8be9c87a3b53366147e7a"
	ref: "\(repo)@\(pin)"
}

// A request names a sayt verb of an app and nothing else: never a command line, so a runner runs only what the
// app's own `.say` rules say. Its env is the variables below, none of them a secret (they are committed with the
// request and printed in the job's log). The weight is what the verb claims of the runner's machine (tests/slot.ts).
request: {
	verbs: {test: {weight: 2}, lint: {weight: 1}}
	env: ["UNIT_ALL", "UNIT_SUITES", "CUE_BUDGET"]
	timeoutMin: 60
	// The branch a request is pushed to: `fleet/<on>/<id>`; `on` picks the runners (runsOn).
	on: ["mac", "linux", "any"]
	label: "pronto-tools"
	// The client gives up after this many failed `gh` calls in a row (5 s apart), and deletes its branch.
	pollLimit: 24
}

// The Linux hosts each setup keeps replicas on (launch.ts). A host is made one by runner/host-setup.sh; adding
// capacity is a line here. CUE holds the replicas to three quarters of the host's cores and memory.
#Host: {
	ssh:       =~"^pronto-tools@[a-z0-9.-]+$"
	cores:     int & >0
	memoryGiB: int & >0
	cpus:      int & >0 // each replica's --cpus
	memGiB:    int & >0 // each replica's --memory
	replicas:  int & >=0 & <=div(cores*3, cpus*4) & <=div(memoryGiB*3, memGiB*4)
}
#Setup: {
	repo: =~"^[A-Za-z0-9-]+/[A-Za-z0-9._-]+$"
	hosts: [string]: #Host
}
setups: [string]: #Setup
// bsoneca's Ubuntu machine (x64), also the host of cd's Linux release runners: the pool's account cannot read
// theirs (host-setup.sh), and each job runs in a fresh rootless container.
setups: bsoneca: {
	repo: "bsoneca/pronto"
	hosts: lenovo: {ssh: "pronto-tools@lenovo.local", cores: 12, memoryGiB: 62, cpus: 4, memGiB: 16, replicas: 2}
}

// The Dockerfile, emitted from `image` (fleet-image.yml writes it before building; nothing commits it).
dockerfile: """
	FROM \(image.ubuntu)
	RUN apt-get update -qq && apt-get install -y -qq --no-install-recommends ca-certificates=\(image.caCertificates) \\
	  && apt-get update --snapshot \(image.aptSnapshot) \\
	  && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends --snapshot \(image.aptSnapshot) \(strings.Join(image.packages, " ")) \\
	  && rm -rf /var/lib/apt/lists/*
	RUN set -eu; cd /tmp; \\
	  curl -fsSLo gh.tgz https://github.com/cli/cli/releases/download/v\(image.gh.version)/gh_\(image.gh.version)_linux_amd64.tar.gz; \\
	  echo "\(image.gh.sha256)  gh.tgz" | sha256sum -c -; tar -xzf gh.tgz; install -m 755 gh_\(image.gh.version)_linux_amd64/bin/gh /usr/local/bin/gh; \\
	  curl -fsSLo deno.zip https://github.com/denoland/deno/releases/download/v\(image.deno.version)/deno-x86_64-unknown-linux-gnu.zip; \\
	  echo "\(image.deno.sha256)  deno.zip" | sha256sum -c -; unzip -q deno.zip -d /usr/local/bin; \\
	  userdel -r ubuntu 2>/dev/null || true; useradd -m -u 1000 -s /bin/bash runner; mkdir /opt/runner; \\
	  curl -fsSLo runner.tgz https://github.com/actions/runner/releases/download/v\(image.runner.version)/actions-runner-linux-x64-\(image.runner.version).tar.gz; \\
	  echo "\(image.runner.sha256)  runner.tgz" | sha256sum -c -; tar -xzf runner.tgz -C /opt/runner; \\
	  mkdir /opt/runner/_work; chown -R runner:runner /opt/runner; rm -rf /tmp/*
	COPY --chmod=755 entrypoint.sh /usr/local/bin/entrypoint.sh
	USER runner
	ENV HOME=/home/runner LANG=C.UTF-8
	WORKDIR /opt/runner
	ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]

	"""
entrypoint: _entrypoint

// The repository's workflow (bin/pronto-fleet writes it at the repository's root): a push of `fleet/<on>/<id>`
// runs the request's verb in its folder, under the machine's budget. It holds no secret; its token reads.
_runsOn: {
	mac:   ["self-hosted", "macOS", request.label]
	linux: ["self-hosted", "Linux", request.label]
	any:   ["self-hosted", request.label]
}
workflow: """
	# Written by pronto-plugins' bin/pronto-fleet from fleet/fleet.cue: do not edit. An app's `./saytw <verb>@fleet`
	# pushes a snapshot of the working tree to fleet/<on>/<id> with .fleet/request.json; this runs that verb there.
	name: fleet

	on:
	  push:
	    branches: ['fleet/**']

	permissions:
	  contents: read

	jobs:
	  run:
	    runs-on: ${{ startsWith(github.ref, 'refs/heads/fleet/mac/') && fromJSON('\(json.Marshal(_runsOn.mac))') || startsWith(github.ref, 'refs/heads/fleet/linux/') && fromJSON('\(json.Marshal(_runsOn.linux))') || fromJSON('\(json.Marshal(_runsOn.any))') }}
	    timeout-minutes: \(request.timeoutMin + 30)
	    steps:
	      - uses: actions/checkout@11d5960a326750d5838078e36cf38b85af677262 # v4.4.0
	        with:
	          fetch-depth: 0
	          persist-credentials: false
	      - name: main, for comparisons
	        run: git branch -f main origin/main
	      - name: request
	        id: req
	        env:
	          VERBS: '\(json.Marshal(request.verbs))'
	          ALLOWED: '\(json.Marshal(request.env))'
	        run: |
	          r=.fleet/request.json
	          dir=$(jq -r '.dir' "$r"); verb=$(jq -r '.verb' "$r")
	          case "$dir" in /*|*..*|'') echo "::error::dir $dir is not a folder of the repository"; exit 1 ;; esac
	          [ -x "$dir/saytw" ] || { echo "::error::$dir has no saytw"; exit 1; }
	          weight=$(jq -r --arg v "$verb" '.[$v].weight // empty' <<< "$VERBS")
	          [ -n "$weight" ] || { echo "::error::verb $verb is not one fleet runs"; exit 1; }
	          jq -e --argjson ok "$ALLOWED" '(.env // {}) | keys - $ok | length == 0' "$r" >/dev/null || { echo "::error::env outside $ALLOWED"; exit 1; }
	          { echo "dir=$dir"; echo "verb=$verb"; echo "weight=$weight"; } >> "$GITHUB_OUTPUT"
	          echo "host: ${PRONTO_FLEET_HOST:-$(hostname)} $(uname -sm), runner $RUNNER_NAME, $verb in $dir"
	      - name: run
	        env:
	          DIR: ${{ steps.req.outputs.dir }}
	          VERB: ${{ steps.req.outputs.verb }}
	          WEIGHT: ${{ steps.req.outputs.weight }}
	        run: |
	          r="$GITHUB_WORKSPACE/.fleet/request.json"
	          while IFS= read -r -d '' kv; do export "${kv?}"; done < <(jq -j '(.env // {}) | to_entries[] | "\\(.key)=\\(.value)\\u0000"' "$r")
	          cd "$DIR"
	          slot=tests/slot.ts
	          [ -f "$slot" ] || slot="$GITHUB_WORKSPACE/apps/brawl-chess/tests/slot.ts"
	          set +e
	          deno run -A "$slot" --weight "$WEIGHT" --what "fleet $VERB $DIR" -- timeout -k 60 \(request.timeoutMin)m ./saytw "$VERB"
	          code=$?
	          echo "fleet-exit=$code"
	          exit "$code"

	"""

// What an app holds (bin/pronto-fleet <repo> <app>): a rule per verb on the `fleet` platform, run by the client.
#App: A={
	app!: string
	// The app's folder from the repository's root, which the request names.
	dir!: string & !~"^/" & !~"\\.\\."
	// The runners its verbs go to unless PRONTO_FLEET_ON says otherwise: mac for an app with a suite that needs macOS.
	on: *"any" | or(request.on)
	files: {
		".say.json": {
			seed:  false
			merge: true
			text:  json.Indent(json.Marshal({say: {for verb, _ in request.verbs {(verb): rulemap: fleet: {
				platform: "fleet"
				cmds: [{do: "use tools.nu [run-mise]; run-mise exec -- deno run -A fleet/run.ts \(verb) \(A.dir) \(A.on)"}]
			}}}}), "", "  ") + "\n"
		}
		"fleet/run.ts": {seed: false, text: _run}
		"fleet/plan.js": {seed: false, text: _plan}
		"fleet/policy.json": {seed: false, text: json.Indent(json.Marshal(request), "", "  ") + "\n"}
	}
}
#Repo: files: ".github/workflows/fleet.yml": {seed: false, text: workflow}

// The controller as a LaunchAgent on the Mac holding the gh login (`cue export ./fleet/export -t home=… -t checkout=…
// -t path=… -e agent --out text` into ~/Library/LaunchAgents/dev.pronto.fleet.plist): `../saytw launch@fleet` from
// the checkout's fleet/, at login and again whenever it exits. The checkout must stay (one that tracks main).
#Agent: G={
	home!:     string
	checkout!: string
	path!:     string
	label:     "dev.pronto.fleet"
	_logs:     "\(G.home)/Library/Logs/\(G.label)"
	text: """
		<?xml version="1.0" encoding="UTF-8"?>
		<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
		<plist version="1.0">
		<dict>
			<key>Label</key><string>\(G.label)</string>
			<key>ProgramArguments</key><array><string>\(G.checkout)/saytw</string><string>launch@fleet</string></array>
			<key>WorkingDirectory</key><string>\(G.checkout)/fleet</string>
			<key>EnvironmentVariables</key><dict><key>PATH</key><string>\(G.path)</string><key>HOME</key><string>\(G.home)</string><key>LC_ALL</key><string>C</string></dict>
			<key>RunAtLoad</key><true/>
			<key>KeepAlive</key><true/>
			<key>ThrottleInterval</key><integer>60</integer>
			<key>ProcessType</key><string>Background</string>
			<key>StandardOutPath</key><string>\(G._logs)/stdout.log</string>
			<key>StandardErrorPath</key><string>\(G._logs)/stderr.log</string>
		</dict>
		</plist>

		"""
}
