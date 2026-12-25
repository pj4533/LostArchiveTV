#!/usr/bin/env python3
"""A small Internet Archive on this Mac for `swipetest.py run --fixed`: always the same videos, delays and speeds.

  scripts/fixedfeed.py clips [DIR]          make the videos (once, about 350 MB, needs ffmpeg with libx264)
  scripts/fixedfeed.py serve [DIR]          serve them on 127.0.0.1, and print the address
  scripts/fixedfeed.py list                 show the entries: video, delays in seconds, MB a second for each connection

DIR is .build/fixedfeed, or $FIXED_CLIPS. A Debug build that is launched with `-FixedFeed http://127.0.0.1:PORT` asks this server
for everything that it would ask archive.org for. The first folder of a path is the host that was meant.

Every entry is on two servers and at the permanent address, like most items of the Archive. All its properties follow from its
number, so two runs differ only in what the app does. The speeds are those of the Archive on good days: 0.5 to 3 MB a
second for each connection. One entry in twelve is on a first server that hardly sends anything.

When the list changes, change VERSION as well: only runs with the same version can be compared.
"""
import asyncio, json, os, random, re, subprocess, sys

VERSION = 1
COUNT = 400
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DIR = os.environ.get("FIXED_CLIPS") or f"{ROOT}/.build/fixedfeed"
# seconds, kbit/s, seconds between keyframes. Sizes, rates and keyframes like those of the copies that the Archive makes.
CLIPS = [(180, 700, 4), (300, 900, 3), (420, 600, 8), (600, 1100, 5), (240, 1500, 4), (900, 500, 8), (1200, 400, 6), (360, 1200, 2)]
PART = 24  # seconds that are encoded. The rest repeats them, which takes no time.


def name(clip):
    return "clip-%d-%d-%d.mp4" % CLIPS[clip]


def clips(folder):
    os.makedirs(folder, exist_ok=True)
    def ff(*args):
        subprocess.run(["ffmpeg", "-y", "-loglevel", "error", "-fflags", "+bitexact", *map(str, args)], check=True, stdin=subprocess.DEVNULL)
    for n, (seconds, rate, gap) in enumerate(CLIPS):
        path = f"{folder}/{name(n)}"
        if os.path.exists(path):
            continue
        part = f"{path}.part.mp4"
        # Noise, because a plain test picture needs far less data than a film
        ff("-f", "lavfi", "-i", f"testsrc2=size=640x480:rate=30:duration={PART},hue=h={n * 45},noise=alls=14:allf=t:all_seed={n + 1},format=yuv420p",
           "-f", "lavfi", "-i", f"sine=frequency={220 + n * 60}:sample_rate=44100:duration={PART}",
           "-c:v", "libx264", "-preset", "veryfast", "-b:v", f"{rate - 64}k", "-maxrate", f"{(rate - 64) * 1.3:.0f}k", "-bufsize", f"{rate * 2}k",
           "-g", gap * 30, "-keyint_min", gap * 30, "-sc_threshold", 0, "-threads", 1, "-flags:v", "+bitexact",
           "-c:a", "aac", "-b:a", "64k", "-ac", 1, "-flags:a", "+bitexact", part)
        ff("-stream_loop", -1, "-i", part, "-t", seconds, "-c", "copy", "-movflags", "+faststart", f"{path}.tmp.mp4")
        os.remove(part)
        os.rename(f"{path}.tmp.mp4", path)
    if not os.path.exists(f"{folder}/picture.jpg"):
        ff("-f", "lavfi", "-i", "color=gray:size=160x120", "-frames:v", 1, f"{folder}/picture.jpg")


def entry(n):
    """All about one entry, from its number alone."""
    r = random.Random(f"{VERSION}-{n}")
    def server():
        return {"delay": round(r.uniform(0.1, 0.5), 2), "rate": round(0.5 * 6 ** r.uniform(0, 1), 2)}
    e = {"id": f"fixed-{n:03d}", "clip": n % len(CLIPS), "lookup": round(r.uniform(0.15, 0.6), 2),
         "us": server(), "ca": server(), "org": {"delay": 0.8, "rate": 0.3}}
    if n % 12 == 11:
        e["us"] = {"delay": 2.0, "rate": 0.06}
    return e


ENTRIES = {e["id"]: e for e in map(entry, range(COUNT))}
HOSTS = {"us": "ia800100.us.archive.org", "ca": "dn710701.ca.archive.org"}


def metadata(e, folder):
    file = name(e["clip"])
    places = [{"server": h, "dir": f"/1/items/{e['id']}"} for h in HOSTS.values()]
    return {"server": places[0]["server"], "dir": places[0]["dir"], "alternate_locations": {"workable": places},
            "metadata": {"identifier": e["id"], "title": f"Fixed video {e['id'][6:]}", "description": "A generated video"},
            "files": [{"name": file, "format": "h.264", "source": "derivative", "size": str(os.path.getsize(f"{folder}/{file}")),
                       "length": str(CLIPS[e["clip"]][0])}]}


async def send_file(writer, path, wanted, place, only_head):
    size = os.path.getsize(path)
    first, last, m = 0, size - 1, re.match(r"bytes=(\d+)-(\d*)", wanted or "")
    if m:
        first, last = int(m[1]), min(int(m[2]) if m[2] else size - 1, size - 1)
    if first > last:
        writer.write(b"HTTP/1.1 416 Range\r\nContent-Length: 0\r\n\r\n")
        return
    head = f"HTTP/1.1 {'206 Partial Content' if m else '200 OK'}\r\nContent-Type: video/mp4\r\nAccept-Ranges: bytes\r\nContent-Length: {last - first + 1}\r\n"
    writer.write((head + (f"Content-Range: bytes {first}-{last}/{size}\r\n" if m else "") + "\r\n").encode())
    if only_head:
        return
    loop = asyncio.get_running_loop()
    begun, sent, rate = loop.time(), 0, place["rate"] * 1e6
    with open(path, "rb") as f:
        f.seek(first)
        while sent <= last - first:
            data = f.read(min(max(4096, int(rate / 25)), last - first + 1 - sent))
            writer.write(data)
            await writer.drain()  # the player stops reading when it has enough
            sent += len(data)
            behind = loop.time() - begun - sent / rate
            if behind < 0:
                await asyncio.sleep(-behind)
            else:
                begun += behind  # what the player did not want then is not sent faster later


async def answer(folder, method, path, headers, writer):
    def plain(body, kind="application/json", status="200 OK"):
        writer.write(f"HTTP/1.1 {status}\r\nContent-Type: {kind}\r\nContent-Length: {len(body)}\r\n\r\n".encode() + body)
    if path == "/list":
        return plain(json.dumps(list(ENTRIES)).encode())
    _, host, *rest = path.split("/")
    e = next((ENTRIES[p] for p in rest if p in ENTRIES), None)
    if not e:
        return plain(b"{}", status="404 Not Found")
    if rest[0] == "metadata":
        await asyncio.sleep(e["lookup"])
        return plain(json.dumps(metadata(e, folder)).encode())
    if rest[0] == "services":
        await asyncio.sleep(0.2)
        return plain(open(f"{folder}/picture.jpg", "rb").read(), "image/jpeg")
    if rest[-1] != name(e["clip"]):
        return plain(b"", status="404 Not Found")
    place = e[next((k for k, h in HOSTS.items() if h == host), "org")]
    await asyncio.sleep(place["delay"])
    await send_file(writer, f"{folder}/{rest[-1]}", headers.get("range"), place, method == "HEAD")


async def client(folder, reader, writer):
    writer.transport.set_write_buffer_limits(high=65536)
    try:
        while True:
            head = (await reader.readuntil(b"\r\n\r\n")).decode("latin-1").split("\r\n")
            method, path, _ = head[0].split(" ")
            headers = {k.lower(): v.strip() for k, _, v in (line.partition(":") for line in head[1:])}
            await answer(folder, method, path, headers, writer)
            await writer.drain()
    except (asyncio.IncompleteReadError, ConnectionError, ValueError):
        pass  # the player hangs up when it has enough
    finally:
        writer.close()


async def serve(folder):
    server = await asyncio.start_server(lambda r, w: client(folder, r, w), "127.0.0.1", 0)
    print(f"http://127.0.0.1:{server.sockets[0].getsockname()[1]}", flush=True)
    async with server:
        await server.serve_forever()


def main():
    if len(sys.argv) < 2 or sys.argv[1] not in ("clips", "serve", "list"):
        sys.exit(__doc__)
    folder = sys.argv[2] if len(sys.argv) > 2 else DIR
    if sys.argv[1] == "list":
        for e in ENTRIES.values():
            print(e["id"], name(e["clip"]), "lookup", e["lookup"], *(f"{k} {e[k]['delay']} s {e[k]['rate']} MB/s" for k in ("us", "ca")))
        return
    clips(folder)
    if sys.argv[1] == "serve":
        try:
            asyncio.run(serve(folder))
        except KeyboardInterrupt:
            pass


if __name__ == "__main__":
    main()
