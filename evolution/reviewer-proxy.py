"""The one way out of reviewer.sb: an HTTPS proxy that tunnels CONNECT to github.com and api.github.com on port 443
and refuses every other request, so the pinned review.sh can ask GitHub what its pinned-copy list needs and reach
nothing else, no model API included. It holds no credential. Writes its port to argv[1] and, to argv[2], one line per
request: allowed or refused, and the host asked for."""

import socket
import sys
import threading

ALLOWED = {"github.com:443", "api.github.com:443"}
lock = threading.Lock()


def log(line):
    with lock, open(sys.argv[2], "a") as f:
        f.write(line + "\n")


def pipe(src, dst):
    try:
        while data := src.recv(65536):
            dst.sendall(data)
    except OSError:
        pass
    for s in (src, dst):
        try:
            s.shutdown(socket.SHUT_RDWR)
        except OSError:
            pass


def handle(client):
    try:
        head = b""
        while b"\r\n\r\n" not in head and len(head) < 8192:
            data = client.recv(4096)
            if not data:
                return
            head += data
        parts = head.split(b"\r\n", 1)[0].decode("latin-1").split(" ")
        target = parts[1] if len(parts) == 3 else "?"
        if parts[0] != "CONNECT" or target not in ALLOWED:
            log(f"refused {parts[0]} {target.split('/')[2] if '://' in target else target}")
            client.sendall(b"HTTP/1.1 403 Forbidden\r\nContent-Length: 0\r\n\r\n")
            return
        upstream = socket.create_connection((target[:-4], 443), timeout=30)
        upstream.settimeout(None)
        log(f"allowed {target}")
        client.sendall(b"HTTP/1.1 200 Connection established\r\n\r\n")
        rest = head.split(b"\r\n\r\n", 1)[1]
        if rest:
            upstream.sendall(rest)
        threading.Thread(target=pipe, args=(upstream, client), daemon=True).start()
        pipe(client, upstream)
    except OSError:
        pass
    finally:
        client.close()


server = socket.socket()
server.bind(("127.0.0.1", 0))
server.listen(64)
with open(sys.argv[1], "w") as f:
    f.write(str(server.getsockname()[1]))
while True:
    conn, _ = server.accept()
    threading.Thread(target=handle, args=(conn,), daemon=True).start()
