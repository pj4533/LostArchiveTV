#!/usr/bin/env python3
"""Unattended swipe test for LostArchiveTV on an iOS simulator.

  scripts/swipetest.py build                     build Debug into .build for the chosen simulator
  scripts/swipetest.py launch                    install + launch only
  scripts/swipetest.py run [options]             install, launch, swipe, log, screenshot, report
  scripts/swipetest.py report OUTDIR             re-parse an earlier run (writes metrics.json)
  scripts/swipetest.py gate OLD NEW              compare runs of two builds (gate F). Each side is one run or several with commas
  scripts/swipetest.py g1 RUN                    judge the films from the byte store (gate G1). One run or several with commas

run options:
  --feed home|search|favorites|similar   feed to drive (default home); search and similar need keys in the Dev scheme.
                                 similar opens the list from the first home video
  --plan "n*30 p*5 n*3"          n = next (swipe up), p = previous (swipe down), w = wait a second, * repeats
  --mode wait|pace|flick         wait:  swipe once the target is ready (or after --max-wait)
                                 pace:  swipe every --every seconds whether ready or not
                                 flick: like pace, default 0.35 s
  --every S   --max-wait S       seconds between swipes / give-up time (defaults 3 and 60)
  --rest S                       seconds to wait before the first swipe, and before the tap that opens a list entry
                                 (default 0), so that the app can load its stock of videos
  --out DIR                      output folder (default: a new one in $TMPDIR)
  --query TEXT                   search text (default "train")
  --ids a,b,c                    play only these archive.org identifiers: home gets a custom preset,
                                 favorites get these items (default: a small known-good set).
                                 For favorites, id/file.mp4 uses that exact file, so id/none.mp4 is a 404,
                                 and id/file.mp4@600 starts ten minutes into it
  --keep                         do not uninstall first (default is a clean install every run)
  --fixed                        play a fixed list of generated videos from a server on this Mac, with set delays and speeds, in
                                 the same order every time (see scripts/fixedfeed.py). Needs a Debug build, no internet and no
                                 keys. Only for home. Unless told otherwise it rests 25 s and then flicks 240 times, both ways, one
                                 swipe every 0.6 s
  --kinds K,K                    with --fixed: play another list, of these kinds of film in turn: ordinary, soundApart, largeIndex,
                                 heavy, middle, relabelled, silentSound, bars, and for the packager library transport and oldAVI. Unless told
                                 otherwise it flicks 156 times in runs of 6, 12 and 8, two swipes a second, with a rest after each run
  --methods M,M                  let the app play in these ways: direct, indexed, packagedCopy ... (Debug builds only; default:
                                 what the build has switched on)
  --indexed C,C                  play these kinds through their index first: soundApart, largeIndex, heavy, relabelled, silentSound ...
                                 (Debug builds only)
  --heavy-from N                 megabits a second from which a film is heavy (Debug builds only; default: that of the build)
  --app PATH                     test this LATV.app instead of the one in .build, to compare two builds
  --network wifi|cellular|low    make the app believe it is on such a network (Debug builds only). Without it the app sees the network of
                                 the Mac, and with --fixed it is always wifi
  --video                        record the screen to run.mp4, to look at the page animation

The run turns the app's own buffer display on, so the screenshots can be compared with the report: previous, current
and next video, where green and yellow mean ready.

What the report means (every figure is split into next and prev):
  accepted / blocked   a swipe that did / did not move the feed; at_end are swipes past the end of a list
  lost                 swipes sent that the app never saw as a swipe
  unready              landings on a video that was not loaded yet
  states               what the landings found: ready, primed (first seconds loaded, no player yet), loading, waiting ...
  unready_landings     each landing that was neither ready nor primed: how long that video had been loading (age_ms), and
                       whether the app had called it slow or had to retry it
  within_500ms         landings with the picture within 500 ms. A video the user left before that counts as a miss
  peak_mem_mb          the most memory the app used, read at every landing
  primed               videos primed, their size in MB and the time it took
  picture_ms           finger up until the new video moves, for all landings and for ready ones only
  moving_ms            the landing itself until the playhead moves
  stalls_15s           videos that stood still again within 15 s after they began to move, and for how long
  by_kind              the landings by kind of file and by the way it reaches the player. In a list of --kinds: the kind of film
  by_method            the landings by the way the file reaches the player, those on prepared videos apart: with a player or
                       without one at the landing, with one that is not ready yet, first seconds loaded with a player or without one, and from the fourth swipe
                       of a quick run on. A video left before it moved counts with the time the user waited
  films                the most sessions and ports of stored films at a landing, landings on films that lacked bytes, players that
                       had to be replaced for that, and direct loads that got the other method beside them. With
                       SIMCTL_CHILD_MAIN_STALLS=1 also how long the main thread did not answer, each time
  every_s              the real time between two swipes, at the median
  start_picture_ms     from the first landing (the end of the loading screen, or the tap on a list entry) until it moves
  launch_to_picture_s  the same from the start of the app, for home
  left_waiting         landings the user left before the video moved, with the time waited
  ready_s              landing until the video on that side was ready or primed. A neighbour that has loaded enough gives
                       its player up and counts as primed, until a finger touches the video
  failed               videos the app gave up on, with the reason: check each one on archive.org

Gate F: run old and new build in turn with --fixed, at least 200 landings each, then `gate`. The new one passes when its median
picture_ms is at most 10% and its 95th percentile at most 20% higher, and at most 2% more of its landings were left before the video
moved. Those count with the time that the user waited. Runs with another list, another pace or a missing half are refused.

Gate G1: run with --fixed --kinds K,K --methods direct,indexed --indexed K,K until there are 200 landings on prepared films, then
`g1`. Each stored method passes when their median is 200 ms or less and their 95th percentile 430 ms or less, also from the fourth
swipe of a quick run on: the next two videos have a player anyway, so slow swiping never tests the others.

Needs Xcode, and axe 2.x (brew install cameroncooke/axe/axe; 1.2.1 cannot drive Xcode 27). Set AXE to
use a particular axe binary. The simulator is a booted iPhone if there
is one, else the newest available iPhone; override with SIM_UDID.

API keys are read from the gitignored LostArchiveTV-Dev scheme and handed to the app as SIMCTL_CHILD_*
variables. They are never printed. MIXPANEL_TOKEN is deliberately not passed.

Log lines containing request headers are filtered out of the capture: the app logs its Pinecone key there.

Parsing relies on the `EVT ...` lines written by LostArchiveTV/Services/SwipeMetrics.swift.
"""
import argparse, glob, json, math, os, re, signal, statistics, subprocess, sys, tempfile, time, urllib.parse, urllib.request
import xml.etree.ElementTree as ET
from datetime import datetime

import fixedfeed

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BUNDLE_SUBSYSTEM = "com.saygoodnight.LostArchiveTV"
APP = f"{ROOT}/.build/Build/Products/Debug-iphonesimulator/LATV.app"
KEYS = ("OPENAI_API_KEY", "PINECONE_API_KEY", "PINECONE_HOST", "ARCHIVE_COOKIE")
_AXE = os.path.expanduser("~/.local/share/lostarchivetv/axe/axe")
AXE = os.environ.get("AXE") or (_AXE if os.path.exists(_AXE) else "axe")
STALL = 10.0


def sh(*cmd, check=True, **kw):
    return subprocess.run(cmd, check=check, capture_output=True, text=True, **kw).stdout


# ---------- simulator ----------
def pick_sim():
    if os.environ.get("SIM_UDID"):
        return os.environ["SIM_UDID"]
    runtimes = json.loads(sh("xcrun", "simctl", "list", "devices", "available", "-j"))["devices"]
    found = []
    for runtime, devices in runtimes.items():
        m = re.search(r"iOS-(\d+)-(\d+)", runtime)
        for d in devices if m else []:
            if d["name"].startswith("iPhone"):
                number = re.search(r"\d+", d["name"])
                found.append((d["state"] == "Booted", int(m[1]), int(m[2]), int(number[0]) if number else 0,
                              -len(d["name"]), d["udid"]))
    if not found:
        sys.exit("no available iPhone simulator")
    return max(found)[-1]


def build(udid):
    log = f"{ROOT}/.build/swipetest-build.log"
    os.makedirs(f"{ROOT}/.build", exist_ok=True)
    with open(log, "w") as f:
        code = subprocess.run(["xcodebuild", "-scheme", "LostArchiveTV", "-destination", f"platform=iOS Simulator,id={udid}",
                               "-derivedDataPath", ".build", "build"], cwd=ROOT, stdout=f, stderr=f).returncode
    if code:
        print("\n".join(l.rstrip() for l in open(log) if " error: " in l))
        sys.exit(f"build failed, see {log}")
    print("build ok")


def launch(udid, fresh=False, defaults=(), network=None, fixed=None, switches=()):
    bundle = sh("/usr/libexec/PlistBuddy", "-c", "Print CFBundleIdentifier", f"{APP}/Info.plist").strip()
    subprocess.run(["xcrun", "simctl", "boot", udid], capture_output=True)
    sh("xcrun", "simctl", "bootstatus", udid, "-b")
    if fresh:
        subprocess.run(["xcrun", "simctl", "uninstall", udid, bundle], capture_output=True)
        # seeded values live in a device-level plist that an uninstall leaves behind
        subprocess.run(["xcrun", "simctl", "spawn", udid, "defaults", "delete", bundle], capture_output=True)
    sh("xcrun", "simctl", "install", udid, APP)
    for key, kind, value in defaults:
        sh("xcrun", "simctl", "spawn", udid, "defaults", "write", bundle, key, kind, value)
    env, passed = dict(os.environ), []
    schemes = [] if fixed else glob.glob(f"{ROOT}/LostArchiveTV.xcodeproj/xcuserdata/*/xcschemes/LostArchiveTV-Dev.xcscheme")
    for path in schemes:
        for var in ET.parse(path).iter("EnvironmentVariable"):
            if var.get("key") in KEYS and var.get("value") and var.get("isEnabled") == "YES":
                env["SIMCTL_CHILD_" + var.get("key")] = var.get("value")
                passed.append(var.get("key"))
    # A Mac on the hotspot of a phone would make the app save data, and the runs of the fixed list would not compare
    if network or fixed:
        env["SIMCTL_CHILD_SIMULATED_NETWORK"] = network or "wifi"
    r = subprocess.run(["xcrun", "simctl", "launch", "--terminate-running-process", udid, bundle,
                        *(["-FixedFeed", fixed[0]] if fixed else []), *(["-FixedHosts", fixed[1]] if fixed and fixed[1] else []),
                        *switches], env=env, capture_output=True)
    if r.returncode:
        sys.exit("launch failed")  # stderr withheld: the environment holds secrets
    print("launched, keys passed:", ", ".join(passed) or "none")


# ---------- seeding ----------
GOOD_IDS = "case_of_the_phenomenal_weather,1972Highlights,RhythmicExercises,GreatSilence,HardwareWars,TheInvader"


def seed_defaults(feed, ids):
    """UserDefaults entries (key, type, value) that make the app play exactly these items."""
    items = []
    for item in ids.split(","):
        ident, _, name = item.partition("/")
        name, _, start = name.partition("@")
        if feed == "favorites" and not name:
            with urllib.request.urlopen(f"https://archive.org/metadata/{ident}", timeout=60) as r:
                files = [f["name"] for f in json.load(r).get("files", []) if f["name"].endswith(".mp4")]
            name = files[0] if files else "none.mp4"
        items.append((ident, name, float(start or 0)))
    if feed in ("home", "similar"):
        saved = [{"id": i, "identifier": i, "title": i, "collection": "avgeeks", "fileCount": 1} for i, _, _ in items]
        data = [{"id": "swipetest", "name": "swipetest", "enabledCollections": [], "savedIdentifiers": saved, "isSelected": True}]
        return [("FeedPresets", "-data", json.dumps(data).encode().hex()), ("UseDefaultCollections", "-bool", "NO")]
    data = [{"identifier": i, "collection": "avgeeks", "title": i, "description": i, "startPosition": at,
             "videoURLString": f"https://archive.org/download/{i}/{urllib.parse.quote(n)}", "timestamp": 1000 - k}
            for k, (i, n, at) in enumerate(items)]
    return [("com.lostarchivetv.favorites", "-data", json.dumps(data).encode().hex())]


# ---------- driving ----------
class Driver:
    def __init__(self, udid, out, feed):
        self.udid, self.out, self.feed, self.shots = udid, out, feed, 0
        self.path = f"{out}/app.log"
        self.video = None
        self.proc = subprocess.Popen(
            ["xcrun", "simctl", "spawn", udid, "log", "stream", "--level", "debug", "--style", "compact",
             "--predicate", f'subsystem == "{BUNDLE_SUBSYSTEM}" AND NOT eventMessage CONTAINS[c] "api-key"'
             ' AND NOT eventMessage CONTAINS "Headers"'], stdout=open(self.path, "w"), stderr=subprocess.DEVNULL)
        frame = json.loads(sh(AXE, "describe-ui", "--udid", udid))[0]["frame"]
        self.w, self.h = frame["width"], frame["height"]

    def axe(self, *args, check=False):
        return subprocess.run([AXE, *map(str, args), "--udid", self.udid], capture_output=True, text=True, check=check)

    def note(self, text):
        with open(f"{self.out}/driver.log", "a") as f:
            f.write(f"{datetime.now():%Y-%m-%d %H:%M:%S.%f} {text}\n")

    def record(self):
        self.video = subprocess.Popen(["xcrun", "simctl", "io", self.udid, "recordVideo", "--codec", "h264", "--force",
                                       f"{self.out}/run.mp4"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        time.sleep(1.5)

    def stop(self):
        if self.video:
            self.video.send_signal(signal.SIGINT)
            self.video.wait(20)
        self.proc.terminate()
        self.proc.wait(10)

    def shot(self, name):
        self.shots += 1
        sh("xcrun", "simctl", "io", self.udid, "screenshot", f"{self.out}/{self.shots:03d}-{name}.png", check=False)

    def swipe_args(self, direction):
        # x is left of centre so the drag starts clear of the button column and the seek/info panels
        a, b = (0.62, 0.25) if direction == "next" else (0.25, 0.62)
        x = round(self.w * 0.4)
        return f"swipe --start-x {x} --end-x {x} --start-y {round(self.h * a)} --end-y {round(self.h * b)} --duration 0.12"

    def swipe(self, direction):
        self.note(f"swipe {direction}")
        self.axe(*self.swipe_args(direction).split())

    def events(self):
        return for_feed(parse_events(self.path), self.feed)

    def wait(self, test, timeout, every=0.2):
        end = time.time() + timeout
        while time.time() < end:
            if test(self.events()):
                return True
            time.sleep(every)
        return False


FEEDS = {"home": "VideoPlayerViewModel", "search": "SearchViewModel", "favorites": "FavoritesViewModel",
         "similar": "SimilarViewModel"}


def for_feed(events, feed):
    """Drop events of the other feeds: home can still be busy after its tab is left."""
    return [e for e in events if e["evt"] == "swipe" or e.get("feed", FEEDS[feed]) == FEEDS[feed]]


def swipes_at_once(e):
    return e["value"] == "true" or e.get("primed") == "true"


def start_fixed(kinds):
    """Starts the server of the fixed list. It makes the videos first when they are not there."""
    server = subprocess.Popen([sys.executable, f"{ROOT}/scripts/fixedfeed.py", "serve", *(["--kinds", ",".join(kinds)] if kinds else [])],
                              stdout=subprocess.PIPE, text=True)
    address, _, hosts = server.stdout.readline().strip().partition(" ")
    if not address.startswith("http://127.0.0.1:"):
        sys.exit("the server of the fixed list did not start")
    return server, (address, hosts)


def is_ready(events, direction):
    return next((swipes_at_once(e) for e in reversed(events) if e["evt"] == "ready" and e["dir"] == direction), False)


def switches(args):
    """Launch arguments that `PlaybackSwitches` reads."""
    return [*(["-Methods", args.methods] if args.methods else []), *(["-Indexed", args.indexed] if args.indexed is not None else []),
            *(["-HeavyFrom", str(args.heavy_from)] if args.heavy_from else [])]


def run(args):
    udid = pick_sim()
    out = args.out or tempfile.mkdtemp(prefix="swipetest-")
    os.makedirs(out, exist_ok=True)
    ids = args.ids or (GOOD_IDS if args.feed == "favorites" else None)
    server, address = start_fixed(args.kinds) if args.fixed else (None, None)
    try:
        launch(udid, not args.keep, (seed_defaults(args.feed, ids) if ids else []) + [("ShowBufferIndicators", "-bool", "YES")],
               args.network, address, switches(args))
        drive(args, udid, out)
    finally:
        if server:
            server.terminate()
            server.wait(10)
    report(out)


def drive(args, udid, out):
    launched = time.time()
    drv = Driver(udid, out, args.feed)
    try:
        # The stream may attach after the first landing, so any event or 25 s counts as started
        drv.wait(lambda ev: any(e["evt"] in ("landed", "player_set") for e in ev), 25)
        drv.shot("home")
        if args.feed != "home":
            open_feed(drv, args)
        if args.video:
            drv.record()
        drv.note("begin " + json.dumps({"feed": args.feed, "mode": args.mode, "plan": args.plan, "every": args.every, "app": APP,
                                         "fixed": fixedfeed.version(args.kinds) if args.fixed else None,
                                         "methods": args.methods, "indexed": args.indexed, "heavy_from": args.heavy_from, "load": round(os.getloadavg()[0], 1),
                                         "launched": launched}))
        time.sleep(args.rest)
        steps = [s for tok in args.plan.split() for s in [tok[0]] * int((tok.split("*") + ["1"])[1])]
        every = args.every if args.every is not None else (0.35 if args.mode == "flick" else 3)
        if args.mode == "flick":  # one axe session, so process start-up does not space the flicks out
            batch = []
            for step in steps:
                if step == "w":
                    batch += ["--step", "sleep 1"]
                    continue
                direction = "next" if step == "n" else "prev"
                drv.note(f"swipe {direction}")
                batch += ["--step", drv.swipe_args(direction), "--step", f"sleep {every}"]
            drv.wait(lambda ev: is_ready(ev, "next"), args.max_wait)
            drv.axe("batch", *batch)
            steps = []
        for i, step in enumerate(steps):
            if step == "w":
                time.sleep(1)
                continue
            direction = "next" if step == "n" else "prev"
            before = sum(e["evt"] == "landed" for e in drv.events())
            if args.mode == "wait":
                ok = drv.wait(lambda ev: is_ready(ev, direction), args.max_wait)
                if not ok:
                    drv.note(f"stuck {direction} after {args.max_wait}s")
                    drv.shot(f"stuck-{i}")
            else:
                time.sleep(every)
            if i % 5 == 0:
                drv.shot(f"before-{i}")
            drv.swipe(direction)
            if args.mode == "wait":
                if not drv.wait(lambda ev: sum(e["evt"] == "landed" for e in ev) > before, 3, 0.1):
                    drv.shot(f"no-landing-{i}")
                time.sleep(0.3)
        drv.wait(lambda ev: is_ready(ev, "next"), args.max_wait)  # does the feed recover afterwards?
        time.sleep(1)
        drv.shot("end")
        drv.note(f"load {os.getloadavg()[0]:.1f}")
    finally:
        drv.stop()


def open_feed(drv, args):
    if args.feed == "similar":
        drv.axe("tap", "-x", round(drv.w * 0.904), "-y", round(drv.h * 0.751))
        time.sleep(8)
    else:
        tab = {"search": 0.5, "favorites": 0.714}[args.feed]
        drv.axe("tap", "-x", round(drv.w * tab), "-y", round(drv.h - 50))
        time.sleep(2)
    if args.feed == "search":
        drv.axe("tap", "-x", round(drv.w * 0.4), "-y", 185)
        time.sleep(3)  # typing before the keyboard is up loses letters
        for letter in args.query:
            drv.axe("type", letter)
            time.sleep(0.15)
        drv.axe("key", 40)  # return
        time.sleep(8)
    drv.shot(args.feed + "-list")
    time.sleep(args.rest)
    drv.note("open player")
    before = sum(e["evt"] == "landed" for e in drv.events())
    drv.axe("tap", "-x", round(drv.w * 0.42), "-y", round(drv.h * {"search": 0.443, "favorites": 0.38, "similar": 0.32}[args.feed]))  # 2nd row
    if not drv.wait(lambda ev: sum(e["evt"] == "landed" for e in ev) > before, 30):
        drv.shot("no-player")
        sys.exit(f"{args.feed} player did not open, see {drv.out}")
    time.sleep(1)
    drv.shot(args.feed + "-player")


# ---------- parsing ----------
def parse_events(path):
    out = []
    for line in open(path, errors="replace"):
        m = re.match(r"(\d{4}-\d\d-\d\d \d\d:\d\d:\d\d\.\d+).*? EVT (\w+) ?(.*)", line)
        if m:
            out.append({"t": datetime.strptime(m[1], "%Y-%m-%d %H:%M:%S.%f").timestamp(), "evt": m[2],
                        **dict(kv.split("=", 1) for kv in m[3].split() if "=" in kv)})
    return out


def share(ordered, part):
    """The value that this part of the landings does not exceed."""
    return ordered[math.ceil(part * len(ordered)) - 1]


def stats(values):
    v = sorted(values)
    return {"n": len(v), "median": round(statistics.median(v), 2), "p90": share(v, 0.9), "p95": share(v, 0.95), "max": v[-1]} if v else {"n": 0}


def same(e, land):
    """Both events are about the same place in the feed. One video can have several places."""
    return e["id"] == land["id"] and e.get("slot") == land.get("slot")


def numbered(landings):
    """Gives each landing its place in a quick run of swipes in one direction. The first after a pause is 1."""
    before, place = None, 0
    for land in landings:
        drag = land.get("swipe")
        goes_on = drag and before and drag["dir"] == before["dir"] and drag["t"] - before["t"] <= QUICK
        place = place + 1 if goes_on else 1 if drag else 0
        land["run"], before = place, drag


def primed_how(events, land):
    """Whether the first seconds of the video were loaded with a player or without one. None when nobody loaded just those."""
    e = next((e for e in reversed(events[:land["n"]]) if e["evt"] == "slot_primed" and same(e, land)), None)
    # With a player, `why` tells what it had to say
    return None if e is None else e.get("why") != "stored"


def report(out):
    events, begin, sent, load = parse_events(f"{out}/app.log"), 0, [], None
    for line in open(f"{out}/driver.log"):
        t = datetime.strptime(line[:26], "%Y-%m-%d %H:%M:%S.%f").timestamp()
        if " begin " in line:
            begin, meta, sent = t, json.loads(line.split(" begin ", 1)[1]), []
        elif " load " in line:
            load = float(line.split()[-1])
        elif " swipe " in line:
            sent.append(line.split()[-1])
    end = events[-1]["t"] if events else begin
    events = for_feed(events, meta["feed"])
    for order, e in enumerate(events):  # several events can share one millisecond
        e["n"] = order
    landings, replaced = [], 0
    for e in (e for e in events if e["evt"] == "landed"):
        # Feeds without a queue: the same video landing twice within 1 s means the preloaded player was rebuilt
        if "dir" not in e and landings and landings[-1]["id"] == e["id"] and e["t"] - landings[-1]["t"] < 1:
            landings[-1]["replaced"] = True
            replaced += e["t"] > begin
        else:
            landings.append(e)
    # keep the landing that was on screen when the scenario began
    first = max([i for i, l in enumerate(landings) if l["t"] <= begin], default=0)
    landings = landings[first:]

    # The app logs each finished drag. It was accepted if a landing follows within 1 s, otherwise blocked.
    accepted, blocked, at_end = {"next": 0, "prev": 0}, {"next": 0, "prev": 0}, {"next": 0, "prev": 0}
    drags = [e for e in events if e["evt"] == "swipe" and e["t"] >= begin]
    for i, drag in enumerate(drags):
        until = drags[i + 1]["n"] if i + 1 < len(drags) else len(events)
        land = next((l for l in landings if drag["n"] < l["n"] < until and l["t"] - drag["t"] <= 1), None)
        if drag["transitioning"] == "false" and land:
            accepted[drag["dir"]] += 1
            land["swipe"] = drag
        elif any(drag["n"] < e["n"] < until and e["evt"] == "refused" and e.get("reason") == "end" for e in events):
            at_end[drag["dir"]] += 1
        else:
            blocked[drag["dir"]] += 1

    numbered(landings)

    # Logged when the user has left, which is after the next landing
    watched = {e.get("landing"): e for e in events if e["evt"] == "watched"}

    rows = []
    for i, land in enumerate(landings):
        stop_n = landings[i + 1]["n"] if i + 1 < len(landings) else len(events)
        stop = landings[i + 1]["t"] if i + 1 < len(landings) else end
        window = events[land["n"]:stop_n]
        # Feeds without a queue log ready=false when the old player is handed over; count only readiness after that
        reset = land["n"] if "ready" in land else next(
            (e["n"] for e in window if e["evt"] == "ready" and e["dir"] == "next" and e["value"] == "false"), land["n"])

        def first_ready(d):
            t = next((e["t"] for e in window if e["evt"] == "ready" and e["dir"] == d and swipes_at_once(e)
                      and (e["n"] >= reset or d == "prev")), None)
            return None if t is None else round(t - land["t"], 2)
        drag = land.get("swipe")
        since = drag["t"] if drag else land["t"]
        moving = next((e["t"] for e in window if e["evt"] == "playing" and same(e, land)), None)
        # The picture also has to be on screen. That usually happened long before the swipe.
        shown = [e["t"] for e in events[:stop_n] if e["evt"] == "displayed" and same(e, land)]
        has_displayed = "slot" in land  # feeds without a queue do not log it
        if moving and has_displayed:
            moving = max(moving, min(shown, key=lambda t: abs(t - moving))) if shown else None
        # ready=true for a different video than the one in the player slot
        bad = sum(e["evt"] == "ready" and e["value"] == "true" and e["id"] != e.get("player") for e in window)
        ready = land["ready"] == "true" if "ready" in land else True  # without a queue, only ready videos are reached
        after = watched.get(land.get("landing"), {}) if "landing" in land else {}
        number = lambda key: int(after[key]) if after.get(key, "-") != "-" else None
        known = lambda key: next((e[key] for e in (after, land) if e.get(key, "-") != "-"), None)
        playing = next((e for e in window if e["evt"] == "playing" and same(e, land)), {})
        rows.append({"n": i, "dir": drag["dir"] if drag else "-", "id": land["id"], "ready": ready,
                     "state": land.get("state", "ready" if ready else "unready"), "age_ms": land.get("age_ms"), "host": land.get("host"),
                     # Known better at the end: the file can have changed
                     "kind": known("kind"), "method": known("method"),
                     "prepared": land.get("prepared") == "true" if "prepared" in land else None,
                     # The method at the landing: that is the one whose start is measured
                     "landed_method": land.get("method"), "player": land.get("player") == "true" if "player" in land else None,
                     "starved": land.get("starved") == "true", "run": land["run"], "primed_with_player": primed_how(events, land),
                     "moving_ms": number("moving_ms") or (int(playing["ms"]) if "ms" in playing else None), "stalls": number("stalls"), "stalled_ms": number("stalled_ms"),
                     "slow": any(e["evt"] == "slot_slow" and e["id"] == land["id"] and e["t"] <= stop for e in events),
                     "retried": any(e["evt"] == "slot_retry" and e["id"] == land["id"] and e["t"] <= stop for e in events),
                     "picture_ms": round((moving - since) * 1000) if moving else None,
                     "on_screen_s": round(stop - land["t"], 2), "next_ready_s": first_ready("next"),
                     "prev_ready_s": first_ready("prev"), "buffered_at_landing_s": float(land["buffered"]),
                     "player_replaced": land.get("replaced", False), "wrong_ready": bad})

    def split(select):
        return {d: select([r for r in rows if r["dir"] == d]) for d in ("next", "prev")}
    # a stall is a landing whose next video took over STALL seconds, or never came while on screen that long
    stalls = [r for r in rows if (r["next_ready_s"] or 0) > STALL or (r["next_ready_s"] is None and r["on_screen_s"] > STALL)]
    during = [e for e in events if e["t"] >= begin]
    gaps = [b["t"] - a["t"] for a, b in zip(drags, drags[1:])]
    stood = [r for r in rows if r["stalls"]]

    def group(g):
        return {"landings": len(g), "prepared": sum(bool(r["prepared"]) for r in g), "never_moved": sum(r["picture_ms"] is None for r in g),
                "picture_ms": stats([r["picture_ms"] for r in g if r["picture_ms"] is not None]), "stalls": sum(r["stalls"] or 0 for r in g)}
    groups = {}
    for r in rows:
        if r["dir"] != "-":
            groups.setdefault(f"{listed_kind(r['id']) or r['kind']} {r['method']}", []).append(r)
    count = lambda key: max((int(e.get(key, 0)) for e in events if e["evt"] == "landed"), default=0)
    summary = {
        **meta, "swipes_sent": {d: sent.count(d) for d in ("next", "prev")},
        "lost": {d: sent.count(d) - sum(e["dir"] == d for e in drags) for d in ("next", "prev")},
        "accepted": accepted, "blocked": blocked, "at_end": at_end,
        "unready": split(lambda g: f"{sum(not r['ready'] for r in g)} of {len(g)}"),
        "states": split(lambda g: {s: sum(r["state"] == s for r in g) for s in sorted({r["state"] for r in g})}),
        "within_500ms": split(lambda g: f"{sum(r['picture_ms'] is not None and r['picture_ms'] <= 500 for r in g)} of {len(g)}"),
        "over_500ms": [f"{r['n']} {r['dir']} {r['id']} {r['picture_ms']} ms, {r['state']}, on screen {r['on_screen_s']} s"
                       for r in rows if r["dir"] != "-" and (r["picture_ms"] is None or r["picture_ms"] > 500)],
        "unready_landings": [{k: r[k] for k in ("n", "dir", "id", "state", "age_ms", "slow", "retried", "host", "picture_ms")}
                             for r in rows if r["dir"] != "-" and r["state"] not in ("ready", "primed")],
        "peak_mem_mb": max((int(e.get("mem", 0)) for e in events if e["evt"] == "queue_depth"), default=0),
        "primed": {"mb": stats([float(e["mb"]) for e in events if e["evt"] == "slot_primed"]),
                   "ms": stats([int(e["ms"]) for e in events if e["evt"] == "slot_primed"])},
        "picture_ms": split(lambda g: stats([r["picture_ms"] for r in g if r["picture_ms"] is not None])),
        "picture_ms_when_ready": split(lambda g: stats([r["picture_ms"] for r in g if r["ready"] and r["picture_ms"] is not None])),
        "moving_ms": split(lambda g: stats([r["moving_ms"] for r in g if r["moving_ms"] is not None])),
        "stalls_15s": {"videos": len(stood), "stalls": sum(r["stalls"] for r in stood), "seconds": round(sum(r["stalled_ms"] or 0 for r in stood) / 1000, 1)},
        "by_kind": {k: group(g) for k, g in sorted(groups.items())},
        "by_method": by_method(rows),
        "films": {"most_sessions": count("sessions"), "most_ports": count("ports"), "landed_starved": sum(r["starved"] for r in rows),
                  "main_stalled_ms": [int(e["ms"]) for e in during if e["evt"] == "main_stalled"],
                  "reopened": sum(e["evt"] == "slot_starved" for e in events), "method_rivals": sum(e["evt"] == "rival_start" and e.get("method", "direct") != "direct" for e in events)},
        "every_s": round(statistics.median(gaps), 2) if gaps else None, "load_at_end": load,
        "start_picture_ms": rows[0]["picture_ms"] if rows else None,
        "launch_to_picture_s": round(landings[0]["t"] + rows[0]["picture_ms"] / 1000 - meta["launched"], 2)
        if meta["feed"] == "home" and rows and rows[0]["picture_ms"] and "launched" in meta else None,
        "waits_over_2s": [f"{r['id']} {r['picture_ms']} ms" for r in rows if (r["picture_ms"] or 0) > 2000],
        "left_waiting": split(lambda g: [f"{r['id']} {r['on_screen_s']} s" for r in g if r["picture_ms"] is None]),
        "next_ready_s": stats([r["next_ready_s"] for r in rows if r["next_ready_s"] is not None]),
        "prev_ready_s": stats([r["prev_ready_s"] for r in rows if r["prev_ready_s"] is not None]),
        "stalls_over_10s": len(stalls),
        "failed": [{k: e.get(k) for k in ("id", "reason", "attempts")} for e in events if e["evt"] == "slot_failed"],
        "set_aside": [{k: e.get(k) for k in ("id", "kind", "reason")} for e in events if e["evt"] == "set_aside"],
        "slow": sorted({e["id"] for e in during if e["evt"] == "slot_slow"}),
        "retries": sum(e["evt"] == "slot_retry" for e in during),
        "refused_after_gate": sum(e["evt"] == "refused" and e.get("reason") != "end" for e in during),
        "wrong_ready": sum(r["wrong_ready"] for r in rows), "preloaded_player_replaced": replaced,
        "landings": len(rows), "distinct_ids": len({r["id"] for r in rows}), "out": out}
    json.dump({"summary": summary, "rows": rows}, open(f"{out}/metrics.json", "w"), indent=1)
    print(f"{'#':>3} {'dir':>4} {'state':>8} {'picture_ms':>10} {'next_ready':>10} {'prev_ready':>10} {'buffered':>8} {'on_screen':>9}  id")
    for r in rows:
        print(f"{r['n']:>3} {r['dir']:>4} {r['state']:>8} {str(r['picture_ms']):>10} {str(r['next_ready_s']):>10} "
              f"{str(r['prev_ready_s']):>10} {r['buffered_at_landing_s']:>8} {r['on_screen_s']:>9}  {r['id'][:50]}")
    print(json.dumps(summary, indent=1))


# ---------- by method ----------
QUICK = 0.75  # seconds between two swipes of one run


def listed_kind(ident):
    """The kind of film in a list of --kinds."""
    kind = ident.rpartition("-")[0]
    return kind if kind in fixedfeed.KINDS else None


def waited(rows):
    """How long the user waited for each picture. One left before it moved counts with the time on screen."""
    return [round(r["on_screen_s"] * 1000) if r["picture_ms"] is None else r["picture_ms"] for r in rows]


def timed(rows):
    v = sorted(waited(rows))
    return {"landings": len(v), "never_moved": sum(r["picture_ms"] is None for r in rows),
            **({"median": share(v, 0.5), "p95": share(v, 0.95), "max": v[-1]} if v else {})}


def prepared_groups(rows):
    """The landings on prepared videos, and parts of them that can differ."""
    g = [r for r in rows if r["prepared"]]
    return {"prepared": timed(g), "with a player": timed([r for r in g if r["player"]]),
            "without a player": timed([r for r in g if r["player"] is False]),
            "not ready yet": timed([r for r in g if not r["ready"]]),
            "primed through a player": timed([r for r in g if r["primed_with_player"]]),
            "primed without a player": timed([r for r in g if r["primed_with_player"] is False]),
            f"swipe {RUN} of a run on": timed([r for r in g if r["run"] >= RUN])}


def by_method(rows):
    methods = {}
    for r in rows:
        if r["dir"] != "-" and r["landed_method"]:
            methods.setdefault(r["landed_method"], []).append(r)
    return {m: {"all": timed(g), **prepared_groups(g), "starved": sum(r["starved"] for r in g)} for m, g in sorted(methods.items())}


# ---------- gates ----------
FIXED_PLAN = "n*20 p*10 " * 8
KINDS_PLAN = "n*6 w*8 n*12 w*10 p*8 w*6 " * 6  # the long run gets ahead of the videos that have a player
RUN, G1_MEDIAN, G1_P95, G1_RUNS = 4, 200, 430, 40
LEAST, MEDIAN, P95, MISSED = 200, 1.10, 1.20, 0.02


def read_runs(folders):
    """The landings of one build, from one run or several, and in which ways these were made."""
    rows, about = [], set()
    for folder in folders.split(","):
        run = json.load(open(f"{folder}/metrics.json"))
        s = run["summary"]
        about.add((s.get("fixed"), s["plan"], s["mode"], s.get("every")))
        lost = sum(s["lost"].values()) + sum(s["blocked"].values())
        if lost > 0.05 * sum(s["swipes_sent"].values()):
            sys.exit(f"gate: {folder} lost {lost} swipes, run it again")
        rows += [r for r in run["rows"] if r["dir"] != "-"]
    return rows, about


def gate_side(folders):
    rows, about = read_runs(folders)
    never, values = sum(r["picture_ms"] is None for r in rows), waited(rows)
    if len(about) > 1 or not next(iter(about))[0]:
        sys.exit(f"gate: only runs with --fixed that were made in the same way can be compared: {folders}")
    if len(values) < LEAST:
        sys.exit(f"gate: {folders} has {len(values)} landings, and {LEAST} are needed")
    v = sorted(values)
    return {"landings": len(v), "never_moved": never, "median": share(v, 0.5), "p95": share(v, 0.95)}, about


def gate(old, new):
    (a, how), (b, how_new) = gate_side(old), gate_side(new)
    if how != how_new:
        sys.exit("gate: the two sides were made in different ways")
    passed = (b["median"] <= a["median"] * MEDIAN and b["p95"] <= a["p95"] * P95
              and b["never_moved"] / b["landings"] <= a["never_moved"] / a["landings"] + MISSED)
    print(json.dumps({"old": a, "new": b, "passed": passed}, indent=1))
    sys.exit(0 if passed else 1)


def g1(folders):
    rows, about = read_runs(folders)
    if len(about) > 1 or not next(iter(about))[0]:
        sys.exit(f"g1: only runs with --fixed that were made in the same way can be put together: {folders}")
    methods = by_method(rows)
    stored = [m for m in methods if m != "direct"]
    if not stored:
        sys.exit("g1: no film was played from the byte store. Were --methods and --indexed given?")
    print(f"{'':44} {'landings':>8} {'median':>7} {'p95':>6} {'max':>6} {'never moved':>12}")
    def line(what, t):
        print(f"{what:44} {t['landings']:>8} {t.get('median', '-'):>7} {t.get('p95', '-'):>6} {t.get('max', '-'):>6} {t['never_moved']:>12}")
    for m, groups in methods.items():
        for what, t in groups.items():
            if what != "starved":
                line(f"{m}, {what}", t)
    for kind in sorted({listed_kind(r["id"]) or "-" for r in rows}):
        for m in methods:
            g = [r for r in rows if (listed_kind(r["id"]) or "-") == kind and r["landed_method"] == m]
            if g:
                line(f"{kind}, {m}, all", timed(g))
                line(f"{kind}, {m}, prepared", timed([r for r in g if r["prepared"]]))
    verdicts = {}
    for m in stored:
        whole, runs = methods[m]["prepared"], methods[m][f"swipe {RUN} of a run on"]
        if whole["landings"] < LEAST or runs["landings"] < G1_RUNS:
            verdicts[m] = f"not decided: {whole['landings']} of {LEAST} landings on prepared films, {runs['landings']} of {G1_RUNS} deep in a run"
        else:
            verdicts[m] = "passed" if all(t["median"] <= G1_MEDIAN and t["p95"] <= G1_P95 for t in (whole, runs)) else "failed"
    print(json.dumps(verdicts, indent=1))
    sys.exit(0 if all(v == "passed" for v in verdicts.values()) else 1)


def main():
    global APP
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("command", choices=["build", "launch", "run", "report", "gate", "g1"])
    p.add_argument("dir", nargs="?")
    p.add_argument("other", nargs="?")
    p.add_argument("--feed", choices=["home", "search", "favorites", "similar"], default="home")
    p.add_argument("--plan")
    p.add_argument("--mode", choices=["wait", "pace", "flick"])
    p.add_argument("--every", type=float)
    p.add_argument("--max-wait", type=float, default=60)
    p.add_argument("--rest", type=float)
    p.add_argument("--out")
    p.add_argument("--query", default="train")
    p.add_argument("--ids")
    p.add_argument("--network", choices=["wifi", "cellular", "low"])
    p.add_argument("--keep", action="store_true")
    p.add_argument("--fixed", action="store_true")
    p.add_argument("--kinds", type=fixedfeed.kinds_of, default=())
    p.add_argument("--methods")
    p.add_argument("--indexed")
    p.add_argument("--heavy-from", type=float)
    p.add_argument("--app")
    p.add_argument("--video", action="store_true")
    args = p.parse_args()
    if args.fixed and (args.feed != "home" or args.ids):
        p.error("--fixed is a home feed of its own")
    if args.kinds and not args.fixed:
        p.error("--kinds needs --fixed")
    if args.kinds and args.every is None and args.mode in (None, "flick"):
        args.every = 0.26  # two swipes a second
    if args.fixed and args.every is None and args.mode in (None, "flick"):
        args.every = 0.36  # about 0.6 s from swipe to swipe, with the swipe itself
    args.plan = args.plan or (KINDS_PLAN if args.kinds else FIXED_PLAN if args.fixed else "n*30 p*5 n*3")
    args.mode = args.mode or ("flick" if args.fixed else "wait")
    args.rest = args.rest if args.rest is not None else 25 if args.fixed else 0
    APP = os.path.abspath(args.app) if args.app else APP
    if args.command == "build":
        build(pick_sim())
    elif args.command == "launch":
        launch(pick_sim(), not args.keep, switches=switches(args))
    elif args.command == "report":
        report(args.dir)
    elif args.command == "g1":
        g1(args.dir) if args.dir else p.error("g1 needs one run or several")
    elif args.command == "gate":
        gate(args.dir, args.other) if args.dir and args.other else p.error("gate needs the runs of the old and of the new build")
    else:
        run(args)


if __name__ == "__main__":
    main()
