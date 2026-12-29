#!/usr/bin/env python3
"""A TCP forwarder that counts bytes, standing in for the ssh tunnel between the release machine and the node's buildkitd.

    proxy.py --listen PORT --target PORT --out FILE

Writes {"to_server": n, "to_client": n} to FILE every 0.2 s and on SIGTERM. `to_client` is what the build client received
from the buildkitd: the progress stream, and (with a docker output) the image as a tar.
"""
import argparse, asyncio, json, os, signal

counts = {"to_server": 0, "to_client": 0}


async def pipe(reader, writer, key):
    try:
        while True:
            data = await reader.read(65536)
            if not data:
                break
            counts[key] += len(data)
            writer.write(data)
            await writer.drain()
    except (ConnectionError, asyncio.CancelledError):
        pass
    finally:
        try:
            writer.close()
        except Exception:
            pass


async def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--listen", type=int, required=True)
    ap.add_argument("--target", type=int, required=True)
    ap.add_argument("--out", required=True)
    a = ap.parse_args()

    def write():
        tmp = a.out + ".tmp"
        with open(tmp, "w") as f:
            json.dump(counts, f)
        os.replace(tmp, a.out)

    async def handle(cr, cw):
        try:
            sr, sw = await asyncio.open_connection("127.0.0.1", a.target)
        except OSError:
            cw.close()
            return
        await asyncio.gather(pipe(cr, sw, "to_server"), pipe(sr, cw, "to_client"))

    server = await asyncio.start_server(handle, "127.0.0.1", a.listen)
    stop = asyncio.Event()
    loop = asyncio.get_running_loop()
    for s in (signal.SIGTERM, signal.SIGINT):
        loop.add_signal_handler(s, stop.set)
    write()
    while not stop.is_set():
        try:
            await asyncio.wait_for(stop.wait(), 0.2)
        except asyncio.TimeoutError:
            write()
    write()
    server.close()


asyncio.run(main())
