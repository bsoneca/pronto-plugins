# A registry that answers every HEAD with `status`, for as long as `body` runs: {port, pid} to it.
def with-registry [w: record, status: int, body: closure]: nothing -> any {
	let script = ($w.dir | path join registry.py)
	r#'
import http.server
class H(http.server.BaseHTTPRequestHandler):
    def do_HEAD(self):
        self.send_response(@STATUS@); self.end_headers()
    def log_message(self, *a): pass
s = http.server.HTTPServer(('127.0.0.1', 0), H)
open('@DIR@/port', 'w').write(str(s.server_address[1]))
s.serve_forever()
'# | str replace '@STATUS@' ($status | into string) | str replace '@DIR@' $w.dir | save -f $script
	^sh -c $"python3 ($script) & echo $! > ($w.dir)/pid"
	mut tries = 0
	while not ($w.dir | path join port | path exists) and $tries < 50 { sleep 100ms; $tries += 1 }
	let pid = (open --raw ($w.dir | path join pid) | str trim)
	try {
		let r = (do $body (open --raw ($w.dir | path join port) | str trim))
		^kill $pid
		$r
	} catch {|e|
		^kill $pid
		error make {msg: $e.msg}
	}
}

# A registry over the state in `registry.json` of the sandbox's folder (see `registry-scene`), for as long as `body` runs: the tag list, manifests
# by tag or digest (HEAD and GET), the catalog, a manifest put under a tag and deletes by tag or digest. Every request is written to `requests`
# as "<method> <path> <status>"; a change is written back to the state, so a second run over the same sandbox goes on from it.
# State: {repos: {<name>: {tags: {<tag>: <digest>}, manifests: {<digest>: {type, body}}}}, delete: <bool>, fail_delete_at: <the Nth digest delete
# answers 500 once, 0 for none>, refuse: [<"repo/ref">: answers 503]}.
def with-fake-registry [w: record, body: closure]: nothing -> any {
	let script = ($w.dir | path join fake-registry.py)
	r#'
import hashlib, http.server, json
D = '@DIR@'
def load(): return json.load(open(D + '/registry.json'))
def save(s): json.dump(s, open(D + '/registry.json', 'w'))
class H(http.server.BaseHTTPRequestHandler):
    def reply(self, code, text='', typ='application/json', head=False, extra={}):
        data = text.encode()
        self.send_response(code); self.send_header('Content-Type', typ); self.send_header('Content-Length', str(len(data)))
        for k, v in extra.items(): self.send_header(k, v)
        self.end_headers()
        if not head: self.wfile.write(data)
        open(D + '/requests', 'a').write(self.command + ' ' + self.path + ' ' + str(code) + '\n')
    def parts(self):
        p = self.path.split('?')[0].split('/')
        if len(p) >= 5 and p[-2] == 'manifests': return '/'.join(p[2:-2]), 'manifest', p[-1]
        if len(p) >= 5 and p[-2:] == ['tags', 'list']: return '/'.join(p[2:-2]), 'tags', None
        return None, 'catalog' if self.path.startswith('/v2/_catalog') else 'other', None
    def manifest(self, head):
        s = load(); repo, kind, ref = self.parts()
        if f'{repo}/{ref}' in s.get('refuse', []): return self.reply(503, '{"errors":[{"code":"UNAVAILABLE"}]}', head=head)
        r = s['repos'].get(repo, {'tags': {}, 'manifests': {}})
        d = r['tags'].get(ref, ref if ref.startswith('sha256:') else None)
        if d is None or d not in r['manifests']: return self.reply(404, '{"errors":[{"code":"MANIFEST_UNKNOWN"}]}', head=head)
        m = r['manifests'][d]
        self.reply(200, m['body'], m['type'], head=head, extra={'Docker-Content-Digest': d})
    def do_HEAD(self): self.manifest(True)
    def do_GET(self):
        s = load(); repo, kind, ref = self.parts()
        if kind == 'catalog': return self.reply(200, json.dumps({'repositories': sorted(s['repos'])}))
        if kind == 'tags':
            t = s['repos'].get(repo, {}).get('tags')
            if not t: return self.reply(404, '{"errors":[{"code":"NAME_UNKNOWN"}]}')
            return self.reply(200, json.dumps({'name': repo, 'tags': sorted(t)}))
        if kind == 'manifest': return self.manifest(False)
        self.reply(404)
    def do_PUT(self):
        s = load(); repo, kind, ref = self.parts()
        body = self.rfile.read(int(self.headers.get('Content-Length', '0'))).decode()
        d = 'sha256:' + hashlib.sha256(body.encode()).hexdigest()
        r = s['repos'].setdefault(repo, {'tags': {}, 'manifests': {}})
        r['manifests'][d] = {'type': self.headers.get('Content-Type'), 'body': body}
        if not ref.startswith('sha256:'): r['tags'][ref] = d
        save(s); self.reply(201, '', extra={'Docker-Content-Digest': d})
    def do_DELETE(self):
        s = load(); repo, kind, ref = self.parts(); r = s['repos'].get(repo, {'tags': {}, 'manifests': {}})
        if not ref.startswith('sha256:'):
            if ref not in r['tags']: return self.reply(404, '{"errors":[{"code":"MANIFEST_UNKNOWN"}]}')
            del r['tags'][ref]; save(s); return self.reply(202)
        if not s.get('delete', True): return self.reply(405, '{"errors":[{"code":"UNSUPPORTED"}]}')
        if ref not in r['manifests']: return self.reply(404, '{"errors":[{"code":"MANIFEST_UNKNOWN"}]}')
        s['deletes'] = s.get('deletes', 0) + 1
        if s.get('fail_delete_at', 0) == s['deletes']:
            s['fail_delete_at'] = 0; save(s); return self.reply(500, '{"errors":[{"code":"UNKNOWN"}]}')
        del r['manifests'][ref]
        for t in [t for t, d in r['tags'].items() if d == ref]: del r['tags'][t]
        save(s); self.reply(202)
    def log_message(self, *a): pass
s = http.server.HTTPServer(('127.0.0.1', 0), H)
open(D + '/port', 'w').write(str(s.server_address[1]))
s.serve_forever()
'# | str replace -a '@DIR@' $w.dir | save -f $script
	rm -f ($w.dir | path join port)
	^sh -c $"python3 ($script) & echo $! > ($w.dir)/pid"
	mut tries = 0
	while not ($w.dir | path join port | path exists) and $tries < 50 { sleep 100ms; $tries += 1 }
	let pid = (open --raw ($w.dir | path join pid) | str trim)
	try {
		let r = (do $body (open --raw ($w.dir | path join port) | str trim))
		^kill $pid
		$r
	} catch {|e|
		^kill $pid
		error make {msg: $e.msg}
	}
}

# What the fake registry was asked, one request per line ("" when nothing).
def requests-seen [w: record]: nothing -> string {
	let f = ($w.dir | path join requests)
	if ($f | path exists) { open --raw $f } else { "" }
}

const docker_image = "application/vnd.docker.distribution.manifest.v2+json"
const docker_list = "application/vnd.docker.distribution.manifest.list.v2+json"

# A manifest of the fake registry: {digest, type, body}. An image is told apart by its name; an index holds the given children.
def registry-image [name: string]: nothing -> record {
	let body = ({schemaVersion: 2, mediaType: $docker_image, config: {mediaType: "application/vnd.docker.container.image.v1+json", size: 1, digest: $"sha256:($name | hash sha256)"}, layers: []} | to json --raw)
	{digest: $"sha256:($body | hash sha256)", type: $docker_image, body: $body}
}
def registry-index [children: list<record>]: nothing -> record {
	let body = ({schemaVersion: 2, mediaType: $docker_list, manifests: ($children | each {|c| {mediaType: $docker_image, size: 1, digest: $c.digest, platform: {architecture: "amd64", os: "linux"}} })} | to json --raw)
	{digest: $"sha256:($body | hash sha256)", type: $docker_list, body: $body}
}

# The state of the fake registry and the fake kubectl's listing of revisions (what `find` in the pod prints): `repos` is {<name>: {tags: {<tag>: <manifest>},
# manifests: [<manifest>, ...]}}, a manifest as `registry-image` and `registry-index` make it.
def registry-scene [w: record, repos: record, --delete = true, --fail-delete-at = 0, --refuse: list<string> = []] {
	let state = {
		repos: ($repos | items {|name, r| [$name {tags: ($r.tags | items {|t, m| [$t $m.digest] } | into record), manifests: ($r.manifests | each {|m| [$m.digest {type: $m.type, body: $m.body}] } | into record)}] } | into record)
		delete: $delete, fail_delete_at: $fail_delete_at, refuse: $refuse
	}
	$state | to json --raw | save -f ($w.dir | path join registry.json)
	let base = "/var/lib/registry/docker/registry/v2/repositories"
	$repos | items {|name, r| $r.manifests | each {|m| $"($base)/($name)/_manifests/revisions/sha256/($m.digest | str replace 'sha256:' '')/link" } } | flatten | str join "\n" | save -f ($w.state | path join revisions)
}

# The digests of the DELETEs by digest the fake registry answered, in order: [{repo, digest, status}].
def digest-deletes [w: record]: nothing -> list<record> {
	requests-seen $w | lines | parse --regex '^DELETE /v2/(?<repo>.+)/manifests/(?<digest>sha256:[0-9a-f]{64}) (?<status>\d+)$' | where digest != $"sha256:('0' | fill -c '0' -w 64)"
}
