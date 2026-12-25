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

# A registry with one repository holding one stale keep- tag, for as long as `body` runs: it answers the catalog and the tag list,
# accepts any DELETE and writes each request line to `requests` in the sandbox's folder.
def with-recording-registry [w: record, body: closure]: nothing -> any {
	let script = ($w.dir | path join recording.py)
	r#'
import http.server
class H(http.server.BaseHTTPRequestHandler):
    def reply(self, code, text=''):
        self.send_response(code); self.send_header('Content-Type', 'application/json'); self.send_header('Content-Length', str(len(text))); self.end_headers(); self.wfile.write(text.encode())
    def note(self):
        open('@DIR@/requests', 'a').write(self.command + ' ' + self.path + '\n')
    def do_GET(self):
        self.note()
        if self.path.startswith('/v2/_catalog'): self.reply(200, '{"repositories":["app"]}')
        elif self.path.endswith('/tags/list'): self.reply(200, '{"name":"app","tags":["keep-0000000000000000"]}')
        else: self.reply(404)
    def do_DELETE(self):
        self.note(); self.reply(202)
    def log_message(self, *a): pass
s = http.server.HTTPServer(('127.0.0.1', 0), H)
open('@DIR@/port', 'w').write(str(s.server_address[1]))
s.serve_forever()
'# | str replace -a '@DIR@' $w.dir | save -f $script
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

# What the recording registry was asked, one request per line ("" when nothing).
def requests-seen [w: record]: nothing -> string {
	let f = ($w.dir | path join requests)
	if ($f | path exists) { open --raw $f } else { "" }
}
