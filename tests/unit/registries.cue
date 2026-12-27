package unit

// The node host's k3s registries (node/host/registries.nu, PRONTO-896): a mirror and a host with a key in a file. tests/unit/registries.js runs the real script in nu on a fake node (ssh, sudo, systemctl, k3s):
// a restart takes the live file as what k3s runs, and k3s does not answer while that names `broken.example`.

// A key as GCP writes it compact: one line, `\n` escapes (a backslash and an n) inside.
_secret: #"{"type":"service_account","private_key_id":"SEKRET-ID","private_key":"-----BEGIN PRIVATE KEY-----\nSEKRET-BODY\n-----END PRIVATE KEY-----\n"}"#
_key:    "/etc/pronto/registry-reader.json"

// Example values: a mirror of the node's own registry and a host, signing in as _svc_user with the key in a file.
_example: {
	mirrors: "127.0.0.1:5005": endpoint: ["http://127.0.0.1:5005"]
	configs: "registry.example": auth: {username: "_svc_user", passwordFile: _key}
}

// The file for a password scalar, as apply writes it (which `quoted` is already: a single-quoted scalar, quotes doubled).
_fileOf: {
	quoted: string
	text:   "mirrors:\n  \"127.0.0.1:5005\":\n    endpoint: [\"http://127.0.0.1:5005\"]\nconfigs:\n  \"registry.example\":\n    auth:\n      username: _svc_user\n      password: " + quoted + "\n"
}
_exampleFile: (_fileOf & {quoted: "'" + _secret + "'"}).text

// What it writes for a node with no mirror: only the credentials.
_old: "mirrors:\n  \"127.0.0.1:5005\":\n    endpoint: [\"http://127.0.0.1:5005\"]\n"

cases: "the file, byte for byte, from the values: the placeholder where the key goes": {
	suite: "registries"
	steps: [
		{call: "registries.render", args: [{values: _example}], holds: {code: 0, out: "mirrors:\n  \"127.0.0.1:5005\":\n    endpoint: [\"http://127.0.0.1:5005\"]\nconfigs:\n  \"registry.example\":\n    auth:\n      username: _svc_user\n      password: '@@PW:0@@'\n"}, why: "the same values always give the same bytes, with a placeholder where the password goes"},
	]
}

cases: "mirrors and configs are written sorted, several endpoints in order, one password file once, tls beside auth": {
	suite: "registries"
	steps: [
		{call: "registries.render", args: [{values: {
			mirrors: {
				"docker.io": endpoint: ["https://mirror-b.example", "https://mirror-a.example"]
				"127.0.0.1:5005": endpoint: ["http://127.0.0.1:5005"]
			}
			configs: {
				"registry2.example": auth: {username: "_svc_user", passwordFile: "/etc/pronto/b.json"}
				"registry.example": auth: {username: "_svc_user", passwordFile: "/etc/pronto/b.json"}
				"registry.local:5000": tls: insecureSkipVerify: true
			}
		}}], holds: {code: 0, out: "mirrors:\n  \"127.0.0.1:5005\":\n    endpoint: [\"http://127.0.0.1:5005\"]\n  \"docker.io\":\n    endpoint: [\"https://mirror-b.example\",\"https://mirror-a.example\"]\nconfigs:\n  \"registry.example\":\n    auth:\n      username: _svc_user\n      password: '@@PW:0@@'\n  \"registry.local:5000\":\n    tls:\n      insecure_skip_verify: true\n  \"registry2.example\":\n    auth:\n      username: _svc_user\n      password: '@@PW:0@@'\n"}, why: "byte-stable whatever order the values were written in; both hosts name one file, so one placeholder"
		},
	]
}

// One registry, mirrored and signed in to, with each field a case changes alone: every refusal below starts from this (which is valid:
// its own case says so) and changes one field, so a rule that is loosened makes exactly its case fail.
_with: {
	host: *"a.example:5000" | string
	user: *"_svc_user" | string
	file: *"/etc/pronto/k.json" | string
	ep:   *"https://a.example:5000" | string
	skip: *null | bool
	out: {
		mirrors: (host): endpoint: [ep]
		configs: (host): {
			auth: {username: user, passwordFile: file}
			if skip != null {tls: insecureSkipVerify: skip}
		}
	}
}

// nu wraps a long error message at a space, with `| ` at the start of the next line: a match across a wrap allows both.
_w: "(?:\\s|\\|)+"

// What a dropped ssh after the install prints (plain stderr lines, so nu does not wrap them): what was left, that nothing is lost, to run the same command again, and no command for the node.
_steps: "^(?=[\\s\\S]*Nothing is lost)(?=[\\s\\S]*Without it, either the install had not begun)(?=[\\s\\S]*with no marker and k3s down, this script did not install a file)(?=[\\s\\S]*yaml\\.pending(?:\\s|\\|)+names what was left)(?=[\\s\\S]*run(?:\\s|\\|)+the(?:\\s|\\|)+same(?:\\s|\\|)+command(?:\\s|\\|)+again)(?=[\\s\\S]*untouched(?:\\s|\\|)+for(?:\\s|\\|)+10(?:\\s|\\|)+minutes)(?=[\\s\\S]*max-pods\\.yaml\\.pending(?:\\s|\\|)+exists(?:\\s|\\|)+too,(?:\\s|\\|)+run(?:\\s|\\|)+kubelet\\.nu(?:\\s|\\|)+first)(?!(?:(?!Error: )[\\s\\S])*(?:rm -|systemctl|install -m|\\x60|STEP|BLOCK))"

_registriesRefused: "the host's registries are not what #Registries allows"

cases: "the values every refusal starts from are valid, and the usernames and hosts k3s takes are not refused": {
	suite: "registries"
	steps: [
		{call: "registries.render", args: [{values: (_with).out}], holds: {code: 0}, why: "the base of every refusal below"},
		{call: "registries.render", args: [{values: (_with & {user: "robot$ci"}).out}], holds: {code: 0}, why: "a username with a dollar sign (Harbor robots) is written plain"},
		{pick: ["out"], matches: "username: robot\\$ci\n"},
		{call: "registries.render", args: [{values: (_with & {user: "org+bot"}).out}], holds: {code: 0}},
		{pick: ["out"], matches: "username: org\\+bot\n"},
		{call: "registries.render", args: [{values: (_with & {host: "a.example:65535", ep: "https://a.example:65535"}).out}], holds: {code: 0}, why: "the highest port there is"},
		{call: "registries.render", args: [{values: {configs: "*": tls: insecureSkipVerify: false}}], holds: {code: 0}, why: "the wildcard is the one name with a star"},
		{call: "registries.render", args: [{values: (_with & {host: "127.0.0.1:5005", ep: "http://127.0.0.1:5005"}).out}], holds: {code: 0}, why: "plain http with credentials, to the node itself: nothing leaves it"},
	]
}

cases: "usernames that are not plain, a bare word YAML reads as a boolean, or hold a placeholder's @ are refused, one field changed": {
	suite: "registries"
	steps: [
		{call: "registries.render", args: [{values: (_with & {user: "a@b"}).out}], holds: {code: 1}, why: "no @: the template's placeholders are made of it"},
		{pick: ["err"], matches: "auth\\.username: invalid value"},
		{call: "registries.render", args: [{values: (_with & {user: "True"}).out}], holds: {code: 1}, why: "written plain, YAML reads it as a boolean"},
		{pick: ["err"], matches: "auth\\.username: invalid value"},
		{call: "registries.render", args: [{values: (_with & {user: "1abc"}).out}], holds: {code: 1}, why: "starts with a letter or _"},
		{pick: ["err"], matches: "auth\\.username: invalid value"},
		{call: "registries.render", args: [{values: (_with & {user: "u\"x"}).out}], holds: {code: 1}, why: "a quote"},
		{pick: ["err"], matches: "auth\\.username: invalid value"},
		{call: "registries.render", args: [{values: (_with & {user: "u x"}).out}], holds: {code: 1}, why: "a space"},
		{pick: ["err"], matches: "auth\\.username: invalid value"},
	]
}

cases: "password files outside /etc/pronto or written with a trick are refused, one field changed": {
	suite: "registries"
	steps: [
		{call: "registries.render", args: [{values: (_with & {file: "/etc/other/k.json"}).out}], holds: {code: 1}, why: "only /etc/pronto: the folder's modes are checked on the node, and k3s's own files are not a place for a secret"},
		{pick: ["err"], matches: "auth\\.passwordFile: invalid value"},
		{call: "registries.render", args: [{values: (_with & {file: "/etc/rancher/k3s/registries.yaml"}).out}], holds: {code: 1}, why: "not the registries file itself"},
		{pick: ["err"], matches: "auth\\.passwordFile: invalid value"},
		{call: "registries.render", args: [{values: (_with & {file: "/home/user/k.json"}).out}], holds: {code: 1}},
		{pick: ["err"], matches: "auth\\.passwordFile: invalid value"},
		{call: "registries.render", args: [{values: (_with & {file: "/etc/pronto/../shadow"}).out}], holds: {code: 1}, why: "no .. segment"},
		{pick: ["err"], matches: "auth\\.passwordFile: invalid value"},
		{call: "registries.render", args: [{values: (_with & {file: "/etc/pronto//k.json"}).out}], holds: {code: 1}, why: "no empty segment"},
		{pick: ["err"], matches: "auth\\.passwordFile: invalid value"},
		{call: "registries.render", args: [{values: (_with & {file: "/etc/pronto/"}).out}], holds: {code: 1}, why: "a folder is not a file"},
		{pick: ["err"], matches: "auth\\.passwordFile: invalid value"},
		{call: "registries.render", args: [{values: {configs: "a.example": auth: {username: "_svc_user", password: "hunter2"}}}], holds: {code: 1}, why: "there is no password field: a secret cannot be written into the values"},
		{pick: ["err"], matches: "auth\\.(password|passwordFile): "},
	]
}

cases: "endpoints with credentials, another scheme or a space are refused, and so is a mirror with none": {
	suite: "registries"
	steps: [
		{call: "registries.render", args: [{values: (_with & {ep: "https://user:pass@a.example"}).out}], holds: {code: 1}, why: "no credentials in an endpoint"},
		{pick: ["err"], matches: "endpoint\\.0: invalid value"},
		{call: "registries.render", args: [{values: (_with & {ep: "ftp://a.example"}).out}], holds: {code: 1}},
		{pick: ["err"], matches: "endpoint\\.0: invalid value"},
		{call: "registries.render", args: [{values: (_with & {ep: "https://a.example/a b"}).out}], holds: {code: 1}},
		{pick: ["err"], matches: "endpoint\\.0: invalid value"},
		{call: "registries.render", args: [{values: {mirrors: "a.example": endpoint: []}}], holds: {code: 1}, why: "a mirror with no endpoint says nothing"},
		{pick: ["err"], matches: "endpoint: "},
	]
}

cases: "registry names k3s would not match are refused, one field changed": {
	suite: "registries"
	steps: [
		{call: "registries.render", args: [{values: (_with & {host: "*.example"}).out}], holds: {code: 1}, why: "k3s matches a wildcard as the whole name: a suffix pattern would be a config that applies to nothing"},
		{pick: ["err"], matches: "field not allowed"},
		{call: "registries.render", args: [{values: (_with & {host: "a:b:c"}).out}], holds: {code: 1}, why: "a second colon"},
		{pick: ["err"], matches: "field not allowed"},
		{call: "registries.render", args: [{values: (_with & {host: "a.example:0"}).out}], holds: {code: 1}, why: "port 0 does not exist"},
		{pick: ["err"], matches: "field not allowed"},
		{call: "registries.render", args: [{values: (_with & {host: "a.example:65536"}).out}], holds: {code: 1}, why: "one past the last port"},
		{pick: ["err"], matches: "field not allowed"},
		{call: "registries.render", args: [{values: (_with & {host: "a b"}).out}], holds: {code: 1}, why: "a space"},
		{pick: ["err"], matches: "field not allowed"},
	]
}

cases: "docker.io and registry-1.docker.io are one registry to k3s: the alias is no registry name, and plain http through it is docker.io's": {
	suite: "registries"
	steps: [
		{call: "registries.render", args: [{values: {configs: "registry-1.docker.io": tls: insecureSkipVerify: true}}], holds: {code: 1}, why: "skip-verify on one name and credentials on the other would pass both TLS rules"},
		{pick: ["err"], matches: "field not allowed"},
		{call: "registries.render", args: [{values: {mirrors: "docker.io": endpoint: ["http://registry-1.docker.io"], configs: "docker.io": auth: {username: "u", passwordFile: "/etc/pronto/k"}}}], holds: {code: 1}, why: "k3s reads that endpoint as docker.io, whose credentials would go out in the clear"},
		{pick: ["err"], matches: "_cleartext: invalid value"},
		{call: "registries.render", args: [{values: {mirrors: "docker.io": endpoint: ["https://registry-1.docker.io"], configs: "docker.io": auth: {username: "u", passwordFile: "/etc/pronto/k"}}}], holds: {code: 0}, why: "over https it is Docker Hub's own address"},
	]
}

cases: "endpoints k3s could not use are refused, and a password field beside passwordFile": {
	suite: "registries"
	steps: [
		{call: "registries.render", args: [{values: (_with & {ep: "http://:::"}).out}], holds: {code: 1}, why: "no host"},
		{pick: ["err"], matches: "endpoint\\.0: invalid value"},
		{call: "registries.render", args: [{values: (_with & {ep: "https://a.example:99999999/"}).out}], holds: {code: 1}, why: "a port that does not exist"},
		{pick: ["err"], matches: "endpoint\\.0: invalid value"},
		{call: "registries.render", args: [{values: (_with & {ep: "https://a.example:8443/v2/path"}).out}], holds: {code: 0}, why: "a port and a path are fine"},
		{call: "registries.render", args: [{values: (_with).out & {configs: "a.example:5000": auth: password: "hunter2"}}], holds: {code: 1}, why: "the base is valid: only the extra password field is refused, a secret never goes into the values"},
		{pick: ["err"], matches: "auth\\.password: field not allowed"},
	]
}

cases: "an empty set of values, of mirrors, or of one config is refused: nothing to write is not a file": {
	suite: "registries"
	steps: [
		{call: "registries.render", args: [{values: {}}], holds: {code: 1}, why: "a node that keeps its file says no registries"},
		{pick: ["err"], matches: "MinFields\\(1\\)"},
		{call: "registries.render", args: [{values: {mirrors: {}}}], holds: {code: 1}},
		{pick: ["err"], matches: "mirrors: invalid value"},
		{call: "registries.render", args: [{values: {configs: {}}}], holds: {code: 1}},
		{pick: ["err"], matches: "configs: invalid value"},
		{call: "registries.render", args: [{values: {configs: "a.example": {}}}], holds: {code: 1}, why: "a registry that says nothing about it"},
		{pick: ["err"], matches: "configs\\.\"<redacted>\": invalid value"},
	]
}

cases: "credentials never go beside switched-off verification or over plain http to anything but the node itself": {
	suite: "registries"
	steps: [
		{call: "registries.render", args: [{values: (_with & {skip: true}).out}], holds: {code: 1}, why: "whoever answers would be trusted with the key"},
		{pick: ["err"], matches: "tls\\.insecureSkipVerify: conflicting values"},
		{call: "registries.render", args: [{values: (_with & {skip: false}).out}], holds: {code: 0}, why: "verification explicitly on is the default said out loud"},
		{call: "registries.render", args: [{values: (_with & {host: "a.example", ep: "http://a.example"}).out}], holds: {code: 1}, why: "the key would cross the network in the clear"},
		{pick: ["err"], matches: "_cleartext: invalid value"},
		{call: "registries.render", args: [{values: {mirrors: "b.example": endpoint: ["http://b.example"], configs: "a.example": auth: {username: "u", passwordFile: "/etc/pronto/k"}}}], holds: {code: 0}, why: "plain http to a host that has no credentials is the operator's call"},
		{call: "registries.render", args: [{values: {configs: "a.example": tls: insecureSkipVerify: true}}], holds: {code: 0}, why: "without credentials it is allowed, and said"},
		{pick: ["err"], matches: "warning: a.example skips TLS verification"},
	]
}

cases: "a node with no file gets it, with the key from its file, one restart, and nothing left behind": {
	suite: "registries"
	steps: [
		{call: "registries.run", args: [{live: null}], holds: {code: 0, live: _exampleFile, mode: "600", pending: null, prev: null, staged: false, lock: false, restarts: 1, leaked: false, hashed: false, commandLeak: false, logins: 12}, why: "twelve logins, each one command: the lock, the marker, the stage, the health read, the install, the invocation read, the restart's heartbeat and restart, the poll's heartbeat and read, the settle, the release. The key is in the file the node writes, never in a command, an output or this machine's files"},
	]
}

cases: "a key with quotes, a backslash, an ampersand, a placeholder and shell words round-trips exactly": {
	suite: "registries"
	steps: [
		{call: "registries.run", args: [{live: null, key: #"it's "SEKRET" \1 & \n @@PW:0@@ $HOME `id` ''"#}], holds: {code: 0, live: (_fileOf & {quoted: #"'it''s "SEKRET" \1 & \n @@PW:0@@ $HOME `id` '''''"#}).text, mode: "600", restarts: 1, leaked: false}, why: "single quotes doubled and nothing else touched: the text read back by YAML is the key; the placeholder inside it is not filled again"},
	]
}

cases: "a file that is already as the values say restarts nothing and writes nothing": {
	suite: "registries"
	steps: [
		{call: "registries.run", args: [{live: _exampleFile}], holds: {code: 0, live: _exampleFile, mode: "600", restarts: 0, staged: false, prev: null, pending: null, lock: false}},
		{pick: ["out"], matches: "is as #Host says"},
	]
}

cases: "content right and mode wider than 0600: set to 0600, no restart": {
	suite: "registries"
	steps: [
		{call: "registries.run", args: [{live: _exampleFile, liveMode: 420}], holds: {code: 0, live: _exampleFile, mode: "600", restarts: 0, staged: false, lock: false}, why: "a file with the key must not be readable by others; k3s reads it at its start, so fixing the mode needs no restart"},
		{pick: ["out"], matches: "mode is now 0600"},
	]
}

cases: "a changed file keeps the previous one until k3s answers, then removes it; the node is restarted once": {
	suite: "registries"
	steps: [
		{call: "registries.run", args: [{live: _old, liveMode: 420}], holds: {code: 0, live: _exampleFile, mode: "600", prev: null, pending: null, staged: false, lock: false, restarts: 1, leaked: false}},
	]
}

cases: "a k3s that does not take the file gets the previous one back, and is restarted again": {
	suite: "registries"
	steps: [
		{call: "registries.run", args: [{live: _old, liveMode: 420, values: _example & {mirrors: "broken.example": endpoint: ["http://broken.example"]}}], holds: {code: 1, live: _old, prev: null, pending: null, staged: false, lock: false, restarts: 2, leaked: false}, why: "the check failed after the first restart: the old file is back, k3s restarted and answers, the marker and the backup are gone"},
		{pick: ["err"], matches: "put the previous file back and restarted k3s(\\n|$)"},
	]
}

cases: "with no previous file the rollback removes the new one": {
	suite: "registries"
	steps: [
		{call: "registries.run", args: [{live: null, values: _example & {mirrors: "broken.example": endpoint: ["http://broken.example"]}}], holds: {code: 1, live: null, prev: null, pending: null, restarts: 2, lock: false}},
		{pick: ["err"], matches: "the new file was removed \\(there was no previous file\\) and k3s was restarted(\\n|$)"},
	]
}

cases: "a rollback whose restart is never answered keeps the marker and the backup, and says so": {
	suite: "registries"
	steps: [
		{call: "registries.run", args: [{live: _old, mode: "rollbackdead", values: _example & {mirrors: "broken.example": endpoint: ["http://broken.example"]}}], holds: {code: 1, live: _old, prev: _old, pending: "rollback-had", restarts: 2, lock: false}, why: "k3s is down after the rollback: nothing is settled, the next run finishes it"},
		{pick: ["err"], matches: "the previous file is back but k3s did not restart or the container runtime does not answer; [^\\n ]*registries.yaml.pending and [^\\n ]*registries.yaml.prev are kept: apply again once k3s is up; if [^\\n ]*max-pods.yaml.pending exists too, run kubelet.nu first(\\n|$)"},
	]
}

cases: "a rollback with no previous file whose restart is never answered says the new file is removed, and names no backup": {
	suite: "registries"
	steps: [
		{call: "registries.run", args: [{live: null, mode: "rollbackdead", values: _example & {mirrors: "broken.example": endpoint: ["http://broken.example"]}}], holds: {code: 1, live: null, prev: null, pending: "rollback-none", restarts: 2, lock: false}, why: "k3s is down after the rollback and there was no previous file: the marker is kept, there is no backup"},
		{pick: ["err"], matches: "(^|\\n)[^\\n]*the new file is removed \\(there was no previous file\\) but k3s did not restart or the container runtime does not answer; [^\\n ]*registries.yaml.pending is kept: apply again once k3s is up; if [^\\n ]*max-pods.yaml.pending exists too, run kubelet.nu first(\\n|$)"},
	]
}

cases: "a k3s that answers before the install and never after its restart is rolled back, not left on the new file": {
	suite: "registries"
	steps: [
		{call: "registries.run", args: [{live: _old, mode: "deadafter"}], holds: {code: 1, live: _old, pending: "rollback-had", prev: _old, restarts: 2, lock: false}, why: "the rollback's restart is not answered either: the marker and the backup are kept for the next run"},
		{pick: ["err"], matches: "k3s does not answer with the new file"},
	]
}

cases: "a k3s that is not healthy is not restarted into a new file: refused before the install, nothing left": {
	suite: "registries"
	steps: [
		{call: "registries.run", args: [{live: _old, mode: "never"}], holds: {code: 1, live: _old, restarts: 0, staged: false, pending: null, prev: null, lock: false, leaked: false}, why: "a rollback would be to a k3s that never answered"},
		{pick: ["err"], matches: "k3s is not healthy"},
		{call: "registries.run", args: [{live: null, mode: "never"}], holds: {code: 1, live: null, restarts: 0, staged: false, pending: null}, why: "with no file at all too"},
		{call: "registries.run", args: [{live: _exampleFile, mode: "never"}], holds: {code: 0, live: _exampleFile, restarts: 0}, why: "a file already as #Host says needs no k3s: nothing to install"},
	]
}

cases: "a restart command that fails while k3s keeps answering is not taken as loaded: the marker stays, the next run restarts again": {
	suite: "registries"
	steps: [
		{call: "registries.run", args: [{live: _old, mode: "restartfail"}], holds: {code: 1, live: _exampleFile, pending: "had", prev: _old, restarts: 1, lock: false, leaked: false}, why: "the check is polled whatever the restart returned, but a k3s that answers may be the process that never read the file"},
		{pick: ["err"], matches: "the restart command failed, though k3s answers"},
		{call: "registries.run", args: [{live: _exampleFile, prev: _old, pending: "had", mode: "restartfail"}], holds: {code: 1, live: _exampleFile, pending: "had", prev: _old, restarts: 1}, why: "a second failing restart changes nothing more"},
		{pick: ["err"], matches: "the restart command failed, though k3s answers"},
	]
}

cases: "a password file that is missing, a link, loose, empty, of two lines or with a control character, or in an unsafe folder, is refused: nothing changed, nothing restarted": {
	suite: "registries"
	steps: [
		{call: "registries.run", args: [{live: _old, key: null}], holds: {code: 1, live: _old, restarts: 0, staged: false, pending: null, lock: false}},
		{pick: ["err"], matches: "the password file /etc/pronto/registry-reader.json is missing or not a regular file"},
		{call: "registries.run", args: [{live: _old, keyLink: true}], holds: {code: 1, live: _old, restarts: 0, staged: false}, why: "a link could name another file"},
		{call: "registries.run", args: [{live: _old, keyMode: 420}], holds: {code: 1, live: _old, restarts: 0, staged: false, leaked: false}},
		{pick: ["err"], matches: "is not mode 0600 and root-owned"},
		{call: "registries.run", args: [{live: _old, key: ""}], holds: {code: 1, live: _old, restarts: 0, staged: false}},
		{pick: ["err"], matches: "is empty"},
		{call: "registries.run", args: [{live: _old, key: "SEKRET-ONE\nSEKRET-TWO\n"}], holds: {code: 1, live: _old, restarts: 0, staged: false, leaked: false}, why: "a newline cannot be written into a single-quoted scalar and read back as it was"},
		{pick: ["err"], matches: "holds more than one line"},
		{call: "registries.run", args: [{live: _old, key: "SEKRET-\u0007BELL"}], holds: {code: 1, live: _old, restarts: 0, staged: false, leaked: false}, why: "a control character is refused before anything is staged"},
		{pick: ["err"], matches: "holds a control character"},
		{call: "registries.run", args: [{live: _old, dirMode: 0o775}], holds: {code: 1, live: _old, restarts: 0, staged: false, leaked: false}, why: "a folder the group can write to lets another user swap the file"},
		{pick: ["err"], matches: "the folder of the password file /etc/pronto/registry-reader.json is not root-owned, or the group or others can write to it"},
		{call: "registries.run", args: [{live: _old, dirMode: 0o757}], holds: {code: 1, live: _old, restarts: 0, staged: false}, why: "or others"},
		{call: "registries.run", args: [{live: _old, dirMode: 0o700}], holds: {code: 0, live: _exampleFile, restarts: 1}, why: "a private folder is fine"},
	]
}

cases: "a write that fails halfway leaves the live file as it was and no staged file": {
	suite: "registries"
	steps: [
		{call: "registries.run", args: [{live: _old, mode: "fulldisk"}], holds: {code: 1, live: _old, staged: false, pending: null, prev: null, restarts: 0, lock: false}},
		{pick: ["err"], matches: "the new file could not be written"},
	]
}

cases: "a sync that fails after the rename keeps the marker and the backup for the next run": {
	suite: "registries"
	steps: [
		{call: "registries.run", args: [{live: _old, liveMode: 420, mode: "syncfail"}], holds: {code: 1, live: _exampleFile, pending: "had", prev: _old, prevMode: "600", restarts: 0, lock: false}, why: "the old file's mode was wider than 0600: its backup is 0600 from its first byte (a plain cp under umask 077, not cp -p)"},
		{pick: ["err"], matches: "installed but could not be synced"},
	]
}

cases: "an earlier apply that stopped before its check: this one restarts k3s to load the file, checks, and settles": {
	suite: "registries"
	steps: [
		{call: "registries.run", args: [{live: _exampleFile, prev: _old, pending: "had"}], holds: {code: 0, live: _exampleFile, pending: null, prev: null, restarts: 1, lock: false}},
		{pick: ["out"], matches: "was not checked: restarting k3s to load it"},
	]
}

cases: "an interrupted rollback is finished before anything is installed": {
	suite: "registries"
	steps: [
		{call: "registries.run", args: [{live: _exampleFile, prev: _old, pending: "rollback-had"}], holds: {code: 1, live: _old, pending: null, prev: null, restarts: 1, lock: false}},
		{pick: ["out"], matches: "an earlier rollback did not finish"},
	]
}

cases: "a marker that is none of ours stops the run with everything kept": {
	suite: "registries"
	steps: [
		{call: "registries.run", args: [{live: _old, pending: "oops"}], holds: {code: 1, live: _old, pending: "oops", restarts: 0, lock: false}},
		{pick: ["err"], matches: "none of had, none, rollback-had, rollback-none"},
	]
}

cases: "another apply holding the lock stops this one: nothing changed, the lock is the one kubelet.nu takes": {
	suite: "registries"
	steps: [
		{call: "registries.run", args: [{live: _old, lock: ""}], holds: {code: 1, live: _old, restarts: 0, staged: false, lock: true}, why: "the lock is k3s's one (pronto-host.lock beside k3s's files): a kubelet apply holds the same, so the two never restart k3s over each other; left as it is"},
		{pick: ["err"], matches: "another apply holds .*pronto-host\\.lock"},
		{call: "registries.run", args: [{live: _old, lock: "", lockAge: 5}], holds: {code: 1, live: _old, restarts: 0, lock: true}, why: "untouched for five minutes is still a live run (a restart alone takes up to three)"},
	]
}

cases: "a lock left before a reboot is taken over": {
	suite: "registries"
	steps: [
		{call: "registries.run", args: [{live: _old, lock: "0000-another-boot 2026-01-01T00:00:00Z\n"}], holds: {code: 0, live: _exampleFile, restarts: 1, lock: false}, why: "the lock names a boot id that is not this one: its run died with the node"},
	]
}

cases: "a lock nobody has touched for much longer than a restart takes is taken over": {
	suite: "registries"
	steps: [
		{call: "registries.run", args: [{live: _old, lock: "", lockAge: 30}], holds: {code: 0, live: _exampleFile, restarts: 1, lock: false}, why: "the heartbeat touches it at every poll and restart, so a lock this old belongs to a run that is gone"},
	]
}

cases: "the lock is touched before the restart and at every poll, and a heartbeat that fails stops the run with the file kept for the next one": {
	suite: "registries"
	steps: [
		{call: "registries.run", args: [{live: _old}], holds: {code: 0, restarts: 1, beats: 2, oldBeats: 2, lock: false}, why: "one before the restart, one at the poll that answered"},
		{call: "registries.run", args: [{live: _old, mode: "touchfail"}], holds: {code: 1, live: _exampleFile, pending: "had", prev: _old, restarts: 0, lock: false}, why: "a lock that cannot be kept alive is one the next apply could take over mid-restart: nothing is restarted"},
		{pick: ["err"], matches: "the lock heartbeat failed"},
	]
}

cases: "--check says \"differs\" or \"is as #Host says\" and nothing else: no hash, no content, writes nothing": {
	suite: "registries"
	steps: [
		{call: "registries.run", args: [{live: _old, check: true}], holds: {code: 1, live: _old, staged: false, pending: null, prev: null, lock: false, restarts: 0, leaked: false, hashed: false, commandLeak: false}, why: "the node compares the two files and says which; a hash of a file that holds a key would let anyone who sees the log test guesses"},
		{pick: ["out"], matches: "registries.yaml differs\n"},
		{call: "registries.run", args: [{live: _exampleFile, check: true}], holds: {code: 0, restarts: 0, staged: false, leaked: false, hashed: false}, why: "drift 0 against the file as the values would write it: the first apply then changes nothing"},
		{call: "registries.run", args: [{live: _exampleFile, liveMode: 420, check: true}], holds: {code: 1, restarts: 0, leaked: false, hashed: false}, why: "the content is right, the mode is wider than 0600: drift"},
		{pick: ["out"], matches: "its mode is not 0600"},
		{call: "registries.run", args: [{live: null, check: true}], holds: {code: 1, live: null, staged: false, restarts: 0}, why: "no file at all is drift"},
		{call: "registries.run", args: [{live: _old, check: true, key: null}], holds: {code: 1, restarts: 0, staged: false}, why: "a missing password file is a refusal in --check too, never a clean check"},
	]
}

cases: "--check with a marker left by an earlier apply says so and restarts nothing": {
	suite: "registries"
	steps: [
		{call: "registries.run", args: [{live: _exampleFile, prev: _old, pending: "had", check: true}], holds: {code: 1, live: _exampleFile, prev: _old, pending: "had", restarts: 0, staged: false, lock: false}, why: "the file is as #Host says, but k3s was never checked to have loaded it: not a clean check"},
		{pick: ["out"], matches: "an earlier apply was not checked"},
	]
}

cases: "a failed login stops the run: no second login, the lock is left to expire": {
	suite: "registries"
	steps: [
		{call: "registries.run", args: [{live: _old, mode: "ssh255stage"}], holds: {code: 1, live: _old, restarts: 0, staged: false, lock: true, leaked: false, logins: 3}, why: "ssh's own failure is never retried and opens no login to release the lock (it expires): the lock, the marker and the stage are the three logins"},
		{pick: ["err"], matches: "^(?=[\\s\\S]*yaml\\.new)(?=[\\s\\S]*staged(?:\\s|\\|)+key)"},
	]
}

cases: "a login that fails at the restart stops the run, says what was left and to run it again, makes no further login": {
	suite: "registries"
	steps: [
		{call: "registries.run", args: [{live: _old, mode: "ssh255restart"}], holds: {code: 1, live: _exampleFile, pending: "had", prev: _old, restarts: 0, lock: true, leaked: false, logins: 8}, why: "the new file is live and unchecked, and nobody is left to roll it back: the marker and the backup stay for the next apply; eight logins (lock, marker, stage, health, install, invocation read, heartbeat, the restart that failed) and none to release the lock"},
		{pick: ["err"], matches: "^(?=[\\s\\S]*ssh(?:\\s|\\|)+failed(?:\\s|\\|)+while(?:\\s|\\|)+restarting)\(_steps)"},
	]
}

cases: "a login that fails while polling for health stops the run the same way": {
	suite: "registries"
	steps: [
		{call: "registries.run", args: [{live: _old, mode: "ssh255poll"}], holds: {code: 1, live: _exampleFile, pending: "had", prev: _old, restarts: 1, lock: true, leaked: false, logins: 10}, why: "the restart was made, the poll's first read failed: ten logins, then none"},
		{pick: ["err"], matches: "^(?=[\\s\\S]*ssh(?:\\s|\\|)+failed,(?:\\s|\\|)+stopping)\(_steps)"},
	]
}

cases: "a dropped ssh at the install, or while finishing an earlier marker or an interrupted rollback, prints the same text": {
	suite: "registries"
	steps: [
		{call: "registries.run", args: [{live: _old, mode: "ssh255install"}], holds: {code: 1, live: _old, restarts: 0, lock: true, leaked: false, staged: true}, why: "the install may have finished before the connection dropped: nobody can tell, so what was left is said, and the staged file (it holds the key) is named and left for the next run to remove first"},
		{pick: ["err"], matches: "^(?=[\\s\\S]*ssh(?:\\s|\\|)+failed(?:\\s|\\|)+while(?:\\s|\\|)+writing)\(_steps)"},
		{call: "registries.run", args: [{live: _exampleFile, prev: _old, pending: "had", mode: "ssh255restart"}], holds: {code: 1, live: _exampleFile, pending: "had", prev: _old, restarts: 0, lock: true}, why: "the marker run restarts k3s to load an earlier file: the same drop, the same text"},
		{pick: ["err"], matches: "\(_steps)"},
		{call: "registries.run", args: [{live: _exampleFile, prev: _old, pending: "rollback-had", mode: "ssh255restart"}], holds: {code: 1, pending: "rollback-had", restarts: 0, lock: true}, why: "and the rollback's, the old file already back"},
		{pick: ["err"], matches: "\(_steps)"},
	]
}

cases: "a restart cut short by timeout 180 that did start k3s on the file settles, without another restart": {
	suite: "registries"
	steps: [
		{call: "registries.run", args: [{live: _old, mode: "slow"}], holds: {code: 0, live: _exampleFile, pending: null, prev: null, restarts: 1, lock: false, leaked: false}, why: "the restart exits 124, k3s is a new process (a new InvocationID) and answers: it read the file the rename put in place"},
		{call: "registries.run", args: [{live: _exampleFile, prev: _old, pending: "had", mode: "slow"}], holds: {code: 0, live: _exampleFile, pending: null, prev: null, restarts: 1, lock: false}, why: "the same for the run that finds an earlier marker"},
		{call: "registries.run", args: [{live: _old, mode: "restartfail"}], holds: {code: 1, pending: "had", restarts: 1}, why: "a restart that never began leaves the same invocation: the marker stays"},
	]
}

cases: "a rollback whose restart is cut short but starts k3s is polled and settled (--poll-anyway)": {
	suite: "registries"
	steps: [
		{call: "registries.run", args: [{live: _old, mode: "slowrollback", values: _example & {mirrors: "broken.example": endpoint: ["http://broken.example"]}}], holds: {code: 1, live: _old, pending: null, prev: null, restarts: 2, lock: false}, why: "the rollback's restart exits 124 and k3s then answers on the old file: without the poll it would keep the marker and say k3s did not restart"},
		{pick: ["err"], matches: "put the previous file back and restarted k3s(\\n|$)"},
	]
}

cases: "an unfinished apply of kubelet.nu refuses this one, and the older kubelet.nu lock is taken as well as the new one": {
	suite: "registries"
	steps: [
		{call: "registries.run", args: [{live: _old, kubeletPending: "had"}], holds: {code: 1, live: _old, restarts: 0, staged: false, pending: null, lock: false, oldLock: false}, why: "its file was installed and never checked: this restart would load it, and a bad one would be blamed on this file"},
		{pick: ["err"], matches: "kubelet\\.nu's earlier apply is unfinished"},
		{call: "registries.run", args: [{live: _old, oldLock: ""}], holds: {code: 1, live: _old, restarts: 0, staged: false, lock: false, oldLock: true}, why: "an older copy of kubelet.nu holds max-pods.yaml.lock and cannot see the new lock: left as it is, and the new lock is not taken"},
		{pick: ["err"], matches: "another apply holds"},
		{call: "registries.run", args: [{live: _old, lock: ""}], holds: {code: 1, restarts: 0, lock: true, oldLock: false}, why: "the new lock held: the old one, taken first, is released"},
		{call: "registries.run", args: [{live: _old}], holds: {code: 0, live: _exampleFile, lock: false, oldLock: false}, why: "both are released at the end"},
		{call: "registries.run", args: [{live: _old, oldLock: "", oldLockAge: 30}], holds: {code: 0, live: _exampleFile, lock: false, oldLock: false}, why: "an old lock nobody has touched for 30 minutes is taken over like the new one"},
		{call: "registries.run", args: [{live: _old, mode: "touchfail"}], holds: {code: 1, lock: false, oldLock: false}, why: "both are released on every exit"},
	]
}

cases: "both scripts' markers existing is no deadlock: each finishes its own file, and a marker of the other alone still refuses": {
	suite: "registries"
	steps: [
		{call: "registries.run", args: [{live: _exampleFile, prev: _old, pending: "had", kubeletPending: "had"}], holds: {code: 0, restarts: 1, pending: null, prev: null, lock: false, oldLock: false}, why: "this script's own earlier file is loaded and settled although kubelet.nu's marker exists too"},
		{call: "registries.run", args: [{live: _old, kubeletPending: "had"}], holds: {code: 1, restarts: 0, pending: null, lock: false}, why: "the other's marker alone refuses"},
	]
}

cases: "a rollback that does not finish, or whose login drops, or whose clean-up drops, says only what is known": {
	suite: "registries"
	steps: [
		{call: "registries.run", args: [{live: _exampleFile, pending: "rollback-none", mode: "syncfail"}], holds: {code: 1, live: _exampleFile, pending: "rollback-none", prev: null, restarts: 0, lock: false}, why: "the marker's own sync fails: the rollback stops before it changes the file, and does not say what is on disk"},
		{pick: ["err"], matches: "the rollback did not finish: [^\\n]*; [^\\n ]*registries.yaml.pending is kept(\\n|$)"},
		{call: "registries.run", args: [{live: _exampleFile, pending: "rollback-none", mode: "ssh255rollback"}], holds: {code: 1, live: _exampleFile, pending: "rollback-none", restarts: 0, lock: true}, why: "the login of the rollback command drops: it is an ssh failure, so the run stops with no further login"},
		{pick: ["err"], matches: "ssh(?:\\s|\\|)+failed(?:\\s|\\|)+during(?:\\s|\\|)+the(?:\\s|\\|)+rollback,(?:\\s|\\|)+stopping:(?:\\s|\\|)+ssh:(?:\\s|\\|)+connection(?:\\s|\\|)+reset"},
		{call: "registries.run", args: [{live: _exampleFile, pending: "rollback-none", mode: "ssh255settle"}], holds: {code: 1, live: null, pending: "rollback-none", prev: null, restarts: 1, lock: true}, why: "the login that settles after the rollback drops: no backup is named, there was none"},
		{pick: ["err"], matches: "stopping(?:\\s|\\|)+\\(removing[\\s\\S]*?yaml\\.pending(?:\\s|\\|)+after(?:\\s|\\|)+the(?:\\s|\\|)+rollback\\)"},
		{call: "registries.run", args: [{live: _exampleFile, prev: _old, pending: "rollback-had", mode: "ssh255settle"}], holds: {code: 1, live: _old, pending: "rollback-had", prev: _old, restarts: 1, lock: true}, why: "with a previous file the text is as it was"},
		{pick: ["err"], matches: "stopping(?:\\s|\\|)+\\(removing[\\s\\S]*?yaml\\.pending(?:\\s|\\|)+and(?:\\s|\\|)+[\\s\\S]*?yaml\\.prev(?:\\s|\\|)+after(?:\\s|\\|)+the(?:\\s|\\|)+rollback\\)"},
	]
}

cases: "a rollback whose restart command failed settles only when k3s is a new process": {
	suite: "registries"
	steps: [
		{call: "registries.run", args: [{live: _exampleFile, prev: _old, pending: "rollback-had", mode: "restartfail"}], holds: {code: 1, live: _old, pending: "rollback-had", prev: _old, restarts: 1, lock: false}, why: "k3s answers, but it is the process that ran the rejected file: the marker and the backup stay"},
		{pick: ["err"], matches: "whether(?:\\s|\\|)+it(?:\\s|\\|)+loaded(?:\\s|\\|)+the(?:\\s|\\|)+previous(?:\\s|\\|)+file(?:\\s|\\|)+is(?:\\s|\\|)+not(?:\\s|\\|)+known:(?:\\s|\\|)+\\S*registries\\.yaml\\.pending(?:\\s|\\|)+and(?:\\s|\\|)+\\S*registries\\.yaml\\.prev(?:\\s|\\|)+are(?:\\s|\\|)+kept:(?:\\s|\\|)+apply(?:\\s|\\|)+again(\\n|$)"},
		{call: "registries.run", args: [{live: _exampleFile, prev: _old, pending: "rollback-had", mode: "slow"}], holds: {code: 1, live: _old, pending: null, prev: null, restarts: 1}, why: "the rollback's restart cut short by timeout 180 began: the same invocation read twice would not say so, a new one does"},
		{call: "registries.run", args: [{live: _exampleFile, pending: "rollback-none", mode: "restartfail"}], holds: {code: 1, live: null, pending: "rollback-none", prev: null, restarts: 1, lock: false}, why: "no previous file: k3s answers but may still run the new file; the marker stays and no backup is named"},
		{pick: ["err"], matches: "(^|\\n)[^\\n]*whether k3s still uses the new file is not known: [^\\n ]*registries.yaml.pending is kept: apply again(\\n|$)"},
		{call: "registries.run", args: [{live: _exampleFile, pending: "rollback-none", mode: "slow"}], holds: {code: 1, live: null, pending: null, prev: null, restarts: 1}, why: "no previous file, the rollback's restart cut short by timeout 180 began: settled"},
		{pick: ["err"], matches: "the new file was removed \\(there was no previous file\\) and k3s was restarted(\\n|$)"},
	]
}

cases: "an invocation that could not be read before the restart is never a new process": {
	suite: "registries"
	steps: [
		{call: "registries.run", args: [{live: _old, mode: "blindbefore"}], holds: {code: 1, live: _exampleFile, pending: "had", prev: _old, restarts: 1, lock: false}, why: "nothing says k3s is another process than before: the marker stays"},
	]
}

// What a dropped ssh leaves, rerun on a fake node: the marker and the backup say what to do, and the same command settles every state. Asserted: the file on disk,
// the file k3s runs, the marker, the backup, the staged file, the restarts. `_bad` is a file k3s does not answer on; `running` is the file k3s runs at the start.
_bad: _old + "  \"broken.example\":\n    endpoint: [\"http://broken.example\"]\n"

cases: "a rerun settles every state a dropped ssh leaves when a restart can bring k3s up, with a good or a bad file and with k3s up or down at the start; when it never answers the marker and the backup are kept": {
	suite: "registries"
	steps: [
		{call: "registries.run", args: [{live: _exampleFile, prev: _old, pending: "had", running: _old}], holds: {code: 0, live: _exampleFile, running: _exampleFile, pending: null, prev: null, staged: false, restarts: 1, lock: false, oldLock: false}, why: "marker had, a good file, k3s up: one restart, settled"},
		{call: "registries.run", args: [{live: _exampleFile, prev: _old, pending: "had", down: true}], holds: {code: 0, live: _exampleFile, running: _exampleFile, pending: null, prev: null, staged: false, restarts: 1, lock: false, oldLock: false}, why: "marker had, a good file, k3s down: one restart, settled"},
		{call: "registries.run", args: [{live: _bad, prev: _old, pending: "had", running: _old}], holds: {code: 1, live: _old, running: _old, pending: null, prev: null, staged: false, restarts: 2, lock: false}, why: "marker had, a bad file, k3s up: restarted, not answering, rolled back, answering on the previous state"},
		{call: "registries.run", args: [{live: _bad, prev: _old, pending: "had", down: true}], holds: {code: 1, live: _old, running: _old, pending: null, prev: null, staged: false, restarts: 2, lock: false}, why: "marker had, a bad file, k3s down: restarted, not answering, rolled back, answering on the previous state"},
		{call: "registries.run", args: [{live: _exampleFile, pending: "none", running: ""}], holds: {code: 0, live: _exampleFile, running: _exampleFile, pending: null, prev: null, staged: false, restarts: 1, lock: false, oldLock: false}, why: "marker none, a good file, k3s up: one restart, settled"},
		{call: "registries.run", args: [{live: _exampleFile, pending: "none", down: true}], holds: {code: 0, live: _exampleFile, running: _exampleFile, pending: null, prev: null, staged: false, restarts: 1, lock: false, oldLock: false}, why: "marker none, a good file, k3s down: one restart, settled"},
		{call: "registries.run", args: [{live: _bad, pending: "none", running: ""}], holds: {code: 1, live: null, running: "", pending: null, prev: null, staged: false, restarts: 2, lock: false}, why: "marker none, a bad file, k3s up: restarted, not answering, rolled back, answering on the previous state"},
		{call: "registries.run", args: [{live: _bad, pending: "none", down: true}], holds: {code: 1, live: null, running: "", pending: null, prev: null, staged: false, restarts: 2, lock: false}, why: "marker none, a bad file, k3s down: restarted, not answering, rolled back, answering on the previous state"},
		{call: "registries.run", args: [{live: _exampleFile, prev: _old, pending: "rollback-had", running: _old}], holds: {code: 1, live: _old, running: _old, pending: null, prev: null, staged: false, restarts: 1, lock: false}, why: "marker rollback-had, a good file, k3s up: the rollback is finished"},
		{call: "registries.run", args: [{live: _exampleFile, prev: _old, pending: "rollback-had", down: true}], holds: {code: 1, live: _old, running: _old, pending: null, prev: null, staged: false, restarts: 1, lock: false}, why: "marker rollback-had, a good file, k3s down: the rollback is finished"},
		{call: "registries.run", args: [{live: _bad, prev: _old, pending: "rollback-had", running: _old}], holds: {code: 1, live: _old, running: _old, pending: null, prev: null, staged: false, restarts: 1, lock: false}, why: "marker rollback-had, a bad file, k3s up: the rollback is finished"},
		{call: "registries.run", args: [{live: _bad, prev: _old, pending: "rollback-had", down: true}], holds: {code: 1, live: _old, running: _old, pending: null, prev: null, staged: false, restarts: 1, lock: false}, why: "marker rollback-had, a bad file, k3s down: the rollback is finished"},
		{call: "registries.run", args: [{live: _exampleFile, pending: "rollback-none", running: ""}], holds: {code: 1, live: null, running: "", pending: null, prev: null, staged: false, restarts: 1, lock: false}, why: "marker rollback-none, a good file, k3s up: the rollback is finished"},
		{call: "registries.run", args: [{live: _exampleFile, pending: "rollback-none", down: true}], holds: {code: 1, live: null, running: "", pending: null, prev: null, staged: false, restarts: 1, lock: false}, why: "marker rollback-none, a good file, k3s down: the rollback is finished"},
		{call: "registries.run", args: [{live: _bad, pending: "rollback-none", running: ""}], holds: {code: 1, live: null, running: "", pending: null, prev: null, staged: false, restarts: 1, lock: false}, why: "marker rollback-none, a bad file, k3s up: the rollback is finished"},
		{call: "registries.run", args: [{live: _bad, pending: "rollback-none", down: true}], holds: {code: 1, live: null, running: "", pending: null, prev: null, staged: false, restarts: 1, lock: false}, why: "marker rollback-none, a bad file, k3s down: the rollback is finished"},
		{call: "registries.run", args: [{live: _old, staleNew: "SEKRET-STALE\n", running: _old}], holds: {code: 0, live: _exampleFile, running: _exampleFile, pending: null, prev: null, staged: false, restarts: 1, lock: false}, why: "a drop before the marker left only a staged file: it is removed and a good new file installed"},
		{call: "registries.run", args: [{live: _old, staleNew: "SEKRET-STALE\n", running: _old, values: _example & {mirrors: "broken.example": endpoint: ["http://broken.example"]}}], holds: {code: 1, live: _old, running: _old, pending: null, prev: null, staged: false, restarts: 2, lock: false}, why: "the same with a bad new file: rolled back"},
		{call: "registries.run", args: [{live: _old, staleNew: "SEKRET-STALE\n", down: true}], holds: {code: 1, live: _old, running: _old, pending: null, prev: null, staged: false, restarts: 0, lock: false}, why: "the same with k3s down: refused before anything is installed, the staged file gone"},
		{pick: ["err"], matches: "this(?:\\s|\\|)+script(?:\\s|\\|)+did(?:\\s|\\|)+not(?:\\s|\\|)+install(?:\\s|\\|)+a(?:\\s|\\|)+file:(?:\\s|\\|)+find(?:\\s|\\|)+why(?:\\s|\\|)+k3s(?:\\s|\\|)+is(?:\\s|\\|)+down,(?:\\s|\\|)+start(?:\\s|\\|)+it,(?:\\s|\\|)+then(?:\\s|\\|)+run(?:\\s|\\|)+this(?:\\s|\\|)+again"},
		{call: "registries.run", args: [{live: _exampleFile, prev: _old, pending: "had", mode: "never"}], holds: {code: 1, live: _old, pending: "rollback-had", prev: _old, staged: false, restarts: 2, lock: false}, why: "k3s never answers, whatever file it runs: the old file is back and the marker and the backup stay for whoever starts k3s"},
		{call: "registries.run", args: [{live: _exampleFile, prev: _old, pending: "rollback-had", mode: "never"}], holds: {code: 1, live: _old, pending: "rollback-had", prev: _old, staged: false, restarts: 1, lock: false}, why: "the same for a rollback that began"},
	]
}

cases: "the compare is made on the node and an error is never \"same\": failed hashes or a failed cmp refuse": {
	suite: "registries"
	steps: [
		{call: "registries.run", args: [{live: _exampleFile, check: true, mode: "nosha"}], holds: {code: 1, restarts: 0, staged: false, hashed: false}, why: "two failed hashes are two empty strings, which compare equal: that must be an error"},
		{pick: ["err"], matches: "could not be hashed"},
		{call: "registries.run", args: [{live: _old, mode: "cmpfail"}], holds: {code: 1, live: _old, restarts: 0, staged: false, pending: null, prev: null, lock: false}, why: "the write path compares the bytes with cmp: exit 2 is an error, the staged file is removed"},
		{pick: ["err"], matches: "could not(?:\\s|\\|)+be(?:\\s|\\|)+compared"},
	]
}

cases: "a staged file an earlier run left (it holds the key) is removed at the start of the next, whatever stops it": {
	suite: "registries"
	steps: [
		{call: "registries.run", args: [{live: _old, staleNew: "SEKRET-STALE\n", key: null}], holds: {code: 1, live: _old, staged: false, restarts: 0, lock: false}, why: "the password file is missing: refused, and the stale copy is gone all the same"},
	]
}

cases: "a refusal after a marker run says k3s was restarted once, not that nothing changed": {
	suite: "registries"
	steps: [
		{call: "registries.run", args: [{live: _exampleFile, prev: _old, pending: "had", key: null}], holds: {code: 1, pending: null, prev: null, restarts: 1, staged: false}, why: "the earlier file was loaded and settled; the new one was refused"},
		{pick: ["err"], matches: "k3s was restarted to load the earlier file"},
		{call: "registries.run", args: [{live: _exampleFile, prev: _old, pending: "had", liveMode: 420}], holds: {code: 0, mode: "600", pending: null, restarts: 1}, why: "the mode fix after a marker run says no further restart"},
		{pick: ["out"], matches: "no further restart"},
	]
}

cases: "a password with a Unicode line break or control character (U+0085) is refused": {
	suite: "registries"
	steps: [
		{call: "registries.run", args: [{live: _old, key: "SEKRET-\u0085NEL"}], holds: {code: 1, live: _old, restarts: 0, staged: false, leaked: false}, why: "YAML may read it back as a line break"},
		{pick: ["err"], matches: "holds a control character"},
	]
}

cases: "extract moves the password of a file with it inline into a file of its own, mode 0600, never printing it": {
	suite: "registries"
	steps: [
		{call: "registries.extract", args: [{}], holds: {code: 0, file: _secret + "\n", mode: "600", scraps: 0, leaked: false, folderMode: "700"}, why: "the key leaves the file for its own, on the node, so apply can name it; its folder, made here, is private"},
		{call: "registries.extract", args: [{live: _exampleFile, host: "registry.example"}], holds: {code: 0, file: _secret + "\n"}},
		{call: "registries.extract", args: [{live: (_fileOf & {quoted: #"'it''s \1 & "SEKRET"'"#}).text}], holds: {code: 0, file: #"it's \1 & "SEKRET""# + "\n", leaked: false}, why: "doubled quotes are undoubled and nothing else is touched"},
	]
}

cases: "extract leaves the mode of a folder that is already there alone": {
	suite: "registries"
	steps: [
		{call: "registries.extract", args: [{folder: 0o750}], holds: {code: 0, file: _secret + "\n", mode: "600", folderMode: "750", scraps: 0}, why: "a folder the operator made is theirs: no chmod"},
	]
}

cases: "extract never overwrites, and reads only the one-line single-quoted form": {
	suite: "registries"
	steps: [
		{call: "registries.extract", args: [{exists: "other\n"}], holds: {code: 1, file: "other\n", leaked: false, scraps: 0}, why: "a password file already there is not replaced"},
		{pick: ["err"], matches: "never overwritten"},
		{call: "registries.extract", args: [{host: "registry3.example"}], holds: {code: 1, file: null, scraps: 0}, why: "the host named is not in the file; the temporary file made first is removed"},
		{pick: ["err"], matches: "no one-line single-quoted password for registry3.example"},
		{call: "registries.extract", args: [{noLive: true}], holds: {code: 1, file: null}},
		{pick: ["err"], matches: "there is no registries file on the node"},
		{call: "registries.extract", args: [{live: "configs:\n  \"registry.example\":\n    auth:\n      username: _svc_user\n      password: \"SEKRET-DQ\"\n"}], holds: {code: 1, file: null, scraps: 0, leaked: false}, why: "a form this module does not write is not guessed at"},
		{pick: ["err"], matches: "no one-line single-quoted password for registry.example"},
		{call: "registries.extract", args: [{live: (_fileOf & {quoted: "'SEKRET-\u0007BELL'"}).text}], holds: {code: 1, file: null, scraps: 0, leaked: false}, why: "a password apply would refuse is not written out"},
		{pick: ["err"], matches: "the password holds a control character"},
		{call: "registries.extract", args: [{to: "/home/user/key.json"}], holds: {code: 1}, why: "only under /etc/pronto"},
		{pick: ["err"], matches: "is not a path this writes"},
		{call: "registries.extract", args: [{to: "/etc/rancher/k3s/registries.yaml.key"}], holds: {code: 1}, why: "not beside k3s's own files"},
		{pick: ["err"], matches: "is not a path this writes"},
		{call: "registries.extract", args: [{host: "a b"}], holds: {code: 1}},
		{pick: ["err"], matches: "is not a registry host"},
	]
}
