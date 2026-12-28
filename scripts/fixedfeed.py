#!/usr/bin/env python3
"""A small Internet Archive on this Mac for `swipetest.py run --fixed`: always the same videos, delays and speeds.

  scripts/fixedfeed.py clips [DIR] [--kinds K,K]    make the videos (once, about 350 MB, needs ffmpeg with libx264 and libx265)
  scripts/fixedfeed.py serve [DIR] [--kinds K,K]    serve them on 127.0.0.1, and print the address and the ports of the servers
  scripts/fixedfeed.py list [--kinds K,K]           show the entries: video, delays in seconds, MB a second for each connection

DIR is .build/fixedfeed, or $FIXED_CLIPS. A Debug build that is launched with `-FixedFeed http://127.0.0.1:PORT` asks this server
for everything that it would ask archive.org for. The first folder of a path is the host that was meant.

Every entry is on two servers and at the permanent address, like most items of the Archive. All its properties follow from its
number, so two runs differ only in what the app does. The speeds are those of the Archive on good days: 0.5 to 3 MB a
second for each connection. One entry in twelve is on a first server that hardly sends anything.

With --kinds the list is another one: the named kinds in turn, for films that the app plays from its byte store. They are
ordinary, soundApart, largeIndex, heavy, relabelled, silentSound and middle, most called like the causes in `MethodRouter`, transport and
oldAVI for the packager library, and bars. That one is a set of short films with and without black bars that are part of the file, each with the
small pictures that the Archive would have, see docs/black_bars.md. A thin green line runs along the edge of every picture. An entry has its kind in its name. The first list never changes for this, so that new builds can still be compared with old ones. The entries of a list of kinds
are spread over 21 servers, each with a port of its own, because the byte store counts connections and trouble by host and port.
soundApart, largeIndex, heavy and middle are recognised by their metadata, relabelled and silentSound only by the app's look into
the file. So are transport and oldAVI: by their names and metadata they are videos that the app offers today, and cannot play.

When a list changes, change VERSION or KINDS_VERSION as well: only runs with the same version can be compared.
"""
import argparse, asyncio, json, os, random, re, subprocess, sys

VERSION = 1
KINDS_VERSION = 1
COUNT = 400
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DIR = os.environ.get("FIXED_CLIPS") or f"{ROOT}/.build/fixedfeed"
# seconds, kbit/s, seconds between keyframes. Sizes, rates and keyframes like those of the copies that the Archive makes.
CLIPS = [(180, 700, 4), (300, 900, 3), (420, 600, 8), (600, 1100, 5), (240, 1500, 4), (900, 500, 8), (1200, 400, 6), (360, 1200, 2)]
# The same, one film for each kind, and its format in the metadata of the Archive.
FILMS = {
    "soundApart": (600, 700, 4, "HiRes MPEG4"),  # all pictures, then all sound: 45 MB between the two
    "largeIndex": (7200, 250, 6, "h.264"),       # two hours, with an index of more than 5 MB in front
    "heavy": (90, 9500, 2, "h.264"),             # more than 8 Mbit/s
    "relabelled": (300, 800, 4, "h.264"),        # HEVC marked hev1, which AVPlayer does not show
    "middle": (120, 6000, 4, "h.264"),           # 4 to 8 Mbit/s, for `swipetest.py --heavy-from`
    "silentSound": (300, 800, 4, "MPEG4"),       # MP3 sound, which AVPlayer leaves out
    "transport": (300, 800, 4, "h.264"),         # a transport stream that somebody named .mp4: copied by the packager
    "oldAVI": (300, 800, 4, "MPEG4"),            # MPEG-4 advanced simple and MP3 in AVI, under the format word MPEG4: converted
}
# Kinds that are not MP4 inside, and the type in their names
TYPES = {"oldAVI": "avi"}
KINDS = ("ordinary", *FILMS, "bars")
# Size of the file, size of the picture in the middle of it, brightness of the bars, size of the small pictures, and what else there is.
# Small pictures of 160 by 110 keep the shape of the film, with dark grey around it.
BARS = {
    "letterbox": ((640, 360), (640, 254), 0, (160, 110), None),
    "pillarbox": ((854, 480), (640, 480), 0, (720, 404), None),
    "allsides": ((854, 480), (700, 300), 0, (720, 404), None),
    "text": ((640, 360), (640, 254), 0, (720, 404), "text"),         # white marks in the lower bar for ten seconds
    "opening": ((640, 360), (640, 254), 0, (720, 404), "opening"),   # a higher picture in the first 15 seconds
    "dark": ((640, 360), (640, 254), 0, (720, 404), "dark"),         # begins with black, and stays dark
    "wide": ((854, 364), (854, 364), 0, (720, 306), None),
    "plain169": ((640, 360), (640, 360), 0, (720, 404), None),
    "plain43": ((640, 480), (640, 480), 0, (640, 480), None),
    "grey": ((640, 360), (640, 254), 30, (720, 404), None),
    "captions": ((640, 360), (640, 254), 0, (160, 110), "captions"),  # a subtitle track of its own
}
BARS_SECONDS = 60
SMALL_TIMES = range(1, BARS_SECONDS, 5)
PART = 24  # seconds that are encoded. The rest repeats them, which takes no time.


def name(clip):
    return "clip-%d-%d-%d.mp4" % CLIPS[clip]


def film_name(kind):
    return f"film-{kind}-%d-%d-%d.{TYPES.get(kind, 'mp4')}" % FILMS[kind][:3]


def ff(*args):
    subprocess.run(["ffmpeg", "-y", "-loglevel", "error", "-fflags", "+bitexact", *map(str, args)], check=True, stdin=subprocess.DEVNULL)


def make(path, n, seconds, rate, gap, kind=None):
    if os.path.exists(path):
        return
    kept = TYPES.get(kind, "mp4")
    part, whole = f"{path}.part.{kept}", f"{path}.tmp.{kept}"
    picture = ["-c:v", "libx264", "-preset", "veryfast", "-b:v", f"{rate - 64}k", "-maxrate", f"{(rate - 64) * 1.3:.0f}k", "-bufsize", f"{rate * 2}k",
               "-g", gap * 30, "-keyint_min", gap * 30, "-sc_threshold", 0]
    if kind == "relabelled":
        picture = ["-c:v", "libx265", "-preset", "veryfast", "-b:v", f"{rate - 64}k", "-tag:v", "hev1", "-x265-params",
                   f"log-level=error:keyint={gap * 30}:min-keyint={gap * 30}:scenecut=0:pools=1:frame-threads=1"]
    sound = ["-c:a", "aac", "-b:a", "64k", "-ac", 1, "-flags:a", "+bitexact"]
    if kind == "oldAVI":
        # As DivX and Xvid wrote them: pictures that lean on later ones, and a profile that no iPhone decodes
        picture = ["-c:v", "mpeg4", "-vtag", "XVID", "-profile:v", 15, "-level", 5, "-b:v", f"{rate - 64}k", "-g", gap * 30, "-bf", 2]
        sound = ["-c:a", "libmp3lame", "-b:a", "64k", "-ac", 1, "-flags:a", "+bitexact"]
    # Noise, because a plain test picture needs far less data than a film
    noise = 60 if kind == "heavy" else 40 if kind == "middle" else 14
    ff("-f", "lavfi", "-i", f"testsrc2=size=640x480:rate=30:duration={PART},hue=h={n * 45},noise=alls={noise}:allf=t:all_seed={n + 1},format=yuv420p",
       "-f", "lavfi", "-i", f"sine=frequency={220 + n * 60}:sample_rate=44100:duration={PART}",
       *picture, "-threads", 1, "-flags:v", "+bitexact", *sound, part)
    if kind == "silentSound":  # joined as it is, MP3 would have a gap at each repeat
        subprocess.run(["ffmpeg", "-y", "-loglevel", "error", "-fflags", "+bitexact", "-stream_loop", "-1", "-i", part, "-f", "lavfi", "-i",
                        f"sine=frequency=520:sample_rate=44100:duration={seconds}", "-map", "0:v", "-map", "1:a", "-t", str(seconds), "-c:v", "copy",
                        "-c:a", "libmp3lame", "-b:a", "64k", "-flags:a", "+bitexact", "-movflags", "+faststart", whole], check=True, stdin=subprocess.DEVNULL)
        os.remove(part)
        os.rename(whole, path)
        return
    tag = ["-tag:v", "hev1"] if kind == "relabelled" else []
    if kind == "transport":
        ff("-stream_loop", -1, "-i", part, "-t", seconds, "-c", "copy", "-f", "mpegts", whole)
    elif kind == "oldAVI":
        ff("-stream_loop", -1, "-i", part, "-t", seconds, "-c", "copy", whole)
    else:
        ff("-stream_loop", -1, "-i", part, "-t", seconds, "-c", "copy", *tag, "-movflags", "+faststart", whole)
    if kind == "soundApart":
        subprocess.run([sys.executable, f"{ROOT}/scripts/testclips/relayout.py", whole, part, "--chunks", "split"], check=True)
        os.replace(part, whole)
    else:
        os.remove(part)
    os.rename(whole, path)


def small_names(shape):
    return [f"bars-{shape}.thumbs/bars-{shape}_{at:06d}.jpg" for at in SMALL_TIMES]


def make_bars(folder, shape):
    path = f"{folder}/bars-{shape}.mp4"
    (width, height), (inner, high), grey, small, extra = BARS[shape]
    if not os.path.exists(path):
        whole, captions = f"{path}.tmp.mp4", f"{path}.srt"

        def picture(high, name):
            dim = "eq=brightness=-0.42:contrast=0.35," if extra == "dark" else ""
            line = "" if extra == "dark" else f",drawbox=0:0:{inner}:{high}:0x00ff00:2"
            return (f"testsrc2=size={inner}x{high}:rate=25:duration={BARS_SECONDS},{dim}noise=alls=8:allf=t:all_seed=1,format=yuv444p{line},"
                    f"pad={width}:{height}:(ow-iw)/2:(oh-ih)/2:0x{grey:02x}{grey:02x}{grey:02x}[{name}]")
        graph = picture(high, "film")
        if extra == "opening":
            graph += ";" + picture(300, "first") + ";[film][first]overlay=enable='lt(t,15)'[both]"
        elif extra == "text":
            marks = ",".join(f"drawbox={x}:322:14:16:white:fill:enable='between(t,20,30)'" for x in range(200, 440, 20))
            graph += f";[film]{marks}[both]"
        elif extra == "dark":
            graph += ";[film]fade=in:st=3:d=1[both]"
        else:
            graph += ";[film]null[both]"
        inputs, words = ["-f", "lavfi", "-i", f"sine=frequency=330:sample_rate=44100:duration={BARS_SECONDS}"], []
        if extra == "captions":
            with open(captions, "w") as f:
                f.write(f"1\n00:00:00,000 --> 00:00:{BARS_SECONDS - 1},000\nOh, please, Peter.\n")
            inputs += ["-i", captions]
            words = ["-map", "1:s", "-c:s", "mov_text", "-metadata:s:s:0", "language=eng", "-disposition:s:0", "default"]
        ff(*inputs, "-filter_complex", graph, "-map", "[both]", "-map", "0:a", *words, "-pix_fmt", "yuv420p", "-c:v", "libx264", "-preset", "veryfast",
           "-crf", 23, "-g", 50, "-c:a", "aac", "-b:a", "64k", "-movflags", "+faststart", whole)
        if words:
            os.remove(captions)
        os.rename(whole, path)
    os.makedirs(f"{folder}/bars-{shape}.thumbs", exist_ok=True)
    fit = f"scale={small[0]}:{small[1]}"
    if small == (160, 110):
        fit += ":force_original_aspect_ratio=decrease,pad=160:110:(ow-iw)/2:(oh-ih)/2:0x101010"
    for at, picture in zip(SMALL_TIMES, small_names(shape)):
        if not os.path.exists(f"{folder}/{picture}"):
            ff("-ss", at, "-i", path, "-frames:v", 1, "-vf", fit, "-q:v", 4, f"{folder}/{picture}")


def clips(folder, kinds=()):
    os.makedirs(folder, exist_ok=True)
    if not kinds or "ordinary" in kinds:
        for n, (seconds, rate, gap) in enumerate(CLIPS):
            make(f"{folder}/{name(n)}", n, seconds, rate, gap)
    for n, kind in enumerate(FILMS):
        if kind in kinds:
            make(f"{folder}/{film_name(kind)}", n, *FILMS[kind][:3], kind)
    if "bars" in kinds:
        for shape in BARS:
            make_bars(folder, shape)
    if not os.path.exists(f"{folder}/picture.jpg"):
        ff("-f", "lavfi", "-i", "color=gray:size=160x120", "-frames:v", 1, f"{folder}/picture.jpg")


def servers(r):
    def server():
        return {"delay": round(r.uniform(0.1, 0.5), 2), "rate": round(0.5 * 6 ** r.uniform(0, 1), 2)}
    return {"lookup": round(r.uniform(0.15, 0.6), 2), "us": server(), "ca": server(), "org": {"delay": 0.8, "rate": 0.3}}


def entry(n):
    """All about one entry, from its number alone."""
    clip = n % len(CLIPS)
    e = {"id": f"fixed-{n:03d}", "file": name(clip), "seconds": CLIPS[clip][0], "format": "h.264", **servers(random.Random(f"{VERSION}-{n}"))}
    if n % 12 == 11:
        e["us"] = {"delay": 2.0, "rate": 0.06}
    return e


def film_entry(n, kinds):
    """The same for a list of kinds."""
    kind, turn = kinds[n % len(kinds)], n // len(kinds)
    clip = turn % len(CLIPS)
    if kind == "bars":
        shape = list(BARS)[turn % len(BARS)]
        file, seconds, form = f"bars-{shape}.mp4", BARS_SECONDS, "h.264"
    else:
        file, seconds, form = (name(clip), CLIPS[clip][0], "h.264") if kind == "ordinary" else (film_name(kind), FILMS[kind][0], FILMS[kind][3])
    e = {"id": f"{kind}-{n:03d}", "file": file, "seconds": seconds, "format": form, **servers(random.Random(f"{KINDS_VERSION}-{kind}-{turn}"))}
    if kind == "bars":
        e.update(id=f"bars-{n:03d}-{shape}", small=small_names(shape))
    e["hosts"] = {"us": f"ia8001{n % 10:02d}.us.archive.org", "ca": f"dn7107{turn % 10:02d}.ca.archive.org"}
    if turn % 12 == 11:  # by the turn, so that every kind gets its share of the bad server
        e["us"], e["hosts"]["us"] = {"delay": 2.0, "rate": 0.06}, "ia800199.us.archive.org"
    return e


def entries(kinds=()):
    return {e["id"]: e for e in (film_entry(n, kinds) if kinds else entry(n) for n in range(COUNT))}


def version(kinds=()):
    """What a run says about its list."""
    return f"{KINDS_VERSION}:{','.join(kinds)}" if kinds else VERSION


def kinds_of(text):
    kinds = tuple(text.split(",")) if text else ()
    unknown = [k for k in kinds if k not in KINDS]
    if unknown:
        raise argparse.ArgumentTypeError(f"no such kind: {', '.join(unknown)}. There are {', '.join(KINDS)}")
    return kinds


HOSTS = {"us": "ia800100.us.archive.org", "ca": "dn710701.ca.archive.org"}


def hosts_of(e):
    return e.get("hosts", HOSTS)


def metadata(e, folder):
    places = [{"server": h, "dir": f"/1/items/{e['id']}"} for h in hosts_of(e).values()]
    title = f"Fixed video {e['id'][6:]}" if e["id"].startswith("fixed-") else e["id"]
    return {"server": places[0]["server"], "dir": places[0]["dir"], "alternate_locations": {"workable": places},
            "metadata": {"identifier": e["id"], "title": title, "description": "A generated video"},
            "files": [{"name": e["file"], "format": e["format"], "source": "derivative", "size": str(os.path.getsize(f"{folder}/{e['file']}")),
                       "length": str(e["seconds"])}]
            + [{"name": small, "format": "Thumbnail", "source": "derivative", "original": e["file"]} for small in e.get("small", ())]}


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


async def answer(folder, known, method, path, headers, writer):
    def plain(body, kind="application/json", status="200 OK"):
        writer.write(f"HTTP/1.1 {status}\r\nContent-Type: {kind}\r\nContent-Length: {len(body)}\r\n\r\n".encode() + body)
    if path == "/list":
        return plain(json.dumps(list(known)).encode())
    _, host, *rest = path.split("/")
    e = next((known[p] for p in rest if p in known), None)
    if not e:
        return plain(b"{}", status="404 Not Found")
    if rest[0] == "metadata":
        await asyncio.sleep(e["lookup"])
        return plain(json.dumps(metadata(e, folder)).encode())
    if rest[0] == "services":
        await asyncio.sleep(0.2)
        return plain(open(f"{folder}/picture.jpg", "rb").read(), "image/jpeg")
    small = next((s for s in e.get("small", ()) if path.endswith("/" + s)), None)
    if rest[-1] != e["file"] and not small:
        return plain(b"", status="404 Not Found")
    place = e[next((k for k, h in hosts_of(e).items() if h == host), "org")]
    await asyncio.sleep(place["delay"])
    if small:
        return plain(open(f"{folder}/{small}", "rb").read(), "image/jpeg")
    await send_file(writer, f"{folder}/{rest[-1]}", headers.get("range"), place, method == "HEAD")


async def client(folder, known, reader, writer):
    writer.transport.set_write_buffer_limits(high=65536)
    try:
        while True:
            head = (await reader.readuntil(b"\r\n\r\n")).decode("latin-1").split("\r\n")
            method, path, _ = head[0].split(" ")
            headers = {k.lower(): v.strip() for k, _, v in (line.partition(":") for line in head[1:])}
            await answer(folder, known, method, path, headers, writer)
            await writer.drain()
    except (asyncio.IncompleteReadError, ConnectionError, ValueError):
        pass  # the player hangs up when it has enough
    finally:
        writer.close()


async def serve(folder, known):
    async def listen():
        server = await asyncio.start_server(lambda r, w: client(folder, known, r, w), "127.0.0.1", 0)
        return server, server.sockets[0].getsockname()[1]
    server, port = await listen()
    own = {host: await listen() for host in sorted({h for e in known.values() for h in e.get("hosts", {}).values()})}
    print(f"http://127.0.0.1:{port}", ",".join(f"{host}={at[1]}" for host, at in own.items()), flush=True)
    async with server:
        await server.serve_forever()


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("command", choices=["clips", "serve", "list"])
    p.add_argument("folder", nargs="?", default=DIR)
    p.add_argument("--kinds", type=kinds_of, default=())
    args = p.parse_args()
    known = entries(args.kinds)
    if args.command == "list":
        for e in known.values():
            print(e["id"], e["file"], "lookup", e["lookup"], *(f"{k} {e[k]['delay']} s {e[k]['rate']} MB/s" for k in ("us", "ca")))
        return
    clips(args.folder, args.kinds)
    if args.command == "serve":
        try:
            asyncio.run(serve(args.folder, known))
        except KeyboardInterrupt:
            pass


if __name__ == "__main__":
    main()
