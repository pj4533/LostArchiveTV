#!/usr/bin/env python3
"""Unattended swipe test for LostArchiveTV on an iOS simulator.

  scripts/swipetest.py build                     build Debug into .build for the chosen simulator
  scripts/swipetest.py launch                    install + launch only
  scripts/swipetest.py run [options]             install, launch, swipe, log, screenshot, report
  scripts/swipetest.py report OUTDIR             re-parse an earlier run (writes metrics.json)

run options:
  --feed home|search|favorites   feed to drive (default home); search needs keys in the Dev scheme
  --plan "n*30 p*5 n*3"          n = next (swipe up), p = previous (swipe down), * repeats
  --mode wait|pace|flick         wait:  swipe once the target is ready (or after --max-wait)
                                 pace:  swipe every --every seconds whether ready or not
                                 flick: like pace, default 0.35 s
  --every S   --max-wait S       seconds between swipes / give-up time (defaults 3 and 60)
  --out DIR                      output folder (default: a new one in $TMPDIR)
  --query TEXT                   search text (default "train")
  --ids a,b,c                    play only these archive.org identifiers: home gets a custom preset,
                                 favorites get these items (default: a small known-good set).
                                 For favorites, id/file.mp4 uses that exact file, so id/none.mp4 is a 404
  --keep                         do not uninstall first (default is a clean install every run)

Needs Xcode, and axe 2.x (brew install cameroncooke/axe/axe; 1.2.1 cannot drive Xcode 27). Set AXE to
use a particular axe binary. The simulator is a booted iPhone if there
is one, else the newest available iPhone; override with SIM_UDID.

API keys are read from the gitignored LostArchiveTV-Dev scheme and handed to the app as SIMCTL_CHILD_*
variables. They are never printed. MIXPANEL_TOKEN is deliberately not passed.

Log lines containing request headers are filtered out of the capture: the app logs its Pinecone key there.

Parsing relies on the `EVT ...` lines written by LostArchiveTV/Services/SwipeMetrics.swift.
"""
import argparse, glob, json, math, os, re, statistics, subprocess, sys, tempfile, time, urllib.parse, urllib.request
import xml.etree.ElementTree as ET
from datetime import datetime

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


def launch(udid, fresh=False, defaults=()):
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
    for path in glob.glob(f"{ROOT}/LostArchiveTV.xcodeproj/xcuserdata/*/xcschemes/LostArchiveTV-Dev.xcscheme"):
        for var in ET.parse(path).iter("EnvironmentVariable"):
            if var.get("key") in KEYS and var.get("value") and var.get("isEnabled") == "YES":
                env["SIMCTL_CHILD_" + var.get("key")] = var.get("value")
                passed.append(var.get("key"))
    r = subprocess.run(["xcrun", "simctl", "launch", "--terminate-running-process", udid, bundle], env=env, capture_output=True)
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
        if feed == "favorites" and not name:
            with urllib.request.urlopen(f"https://archive.org/metadata/{ident}", timeout=60) as r:
                files = [f["name"] for f in json.load(r).get("files", []) if f["name"].endswith(".mp4")]
            name = files[0] if files else "none.mp4"
        items.append((ident, name))
    if feed == "home":
        saved = [{"id": i, "identifier": i, "title": i, "collection": "avgeeks", "fileCount": 1} for i, _ in items]
        data = [{"id": "swipetest", "name": "swipetest", "enabledCollections": [], "savedIdentifiers": saved, "isSelected": True}]
        return [("FeedPresets", "-data", json.dumps(data).encode().hex()), ("UseDefaultCollections", "-bool", "NO")]
    data = [{"identifier": i, "collection": "avgeeks", "title": i, "description": i, "startPosition": 0,
             "videoURLString": f"https://archive.org/download/{i}/{urllib.parse.quote(n)}", "timestamp": 1000 - k}
            for k, (i, n) in enumerate(items)]
    return [("com.lostarchivetv.favorites", "-data", json.dumps(data).encode().hex())]


# ---------- driving ----------
class Driver:
    def __init__(self, udid, out, feed):
        self.udid, self.out, self.feed, self.shots = udid, out, feed, 0
        self.path = f"{out}/app.log"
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


FEEDS = {"home": "VideoPlayerViewModel", "search": "SearchViewModel", "favorites": "FavoritesViewModel"}


def for_feed(events, feed):
    """Drop readiness of the other feeds: home keeps preloading after its tab is left."""
    return [e for e in events if e["evt"] not in ("ready", "player_set") or e.get("feed", FEEDS[feed]) == FEEDS[feed]]


def is_ready(events, direction):
    return next((e["value"] == "true" for e in reversed(events) if e["evt"] == "ready" and e["dir"] == direction), False)


def run(args):
    udid = pick_sim()
    out = args.out or tempfile.mkdtemp(prefix="swipetest-")
    os.makedirs(out, exist_ok=True)
    ids = args.ids or (GOOD_IDS if args.feed == "favorites" else None)
    launch(udid, not args.keep, seed_defaults(args.feed, ids) if ids else ())
    drv = Driver(udid, out, args.feed)
    try:
        # The stream may attach after the first landing, so any event or 25 s counts as started
        drv.wait(lambda ev: any(e["evt"] in ("landed", "player_set") for e in ev), 25)
        drv.shot("home")
        if args.feed != "home":
            open_feed(drv, args)
        drv.note("begin " + json.dumps({"feed": args.feed, "mode": args.mode, "plan": args.plan}))
        steps = [s for tok in args.plan.split() for s in [tok[0]] * int((tok.split("*") + ["1"])[1])]
        every = args.every if args.every is not None else (0.35 if args.mode == "flick" else 3)
        if args.mode == "flick":  # one axe session, so process start-up does not space the flicks out
            batch = []
            for step in steps:
                direction = "next" if step == "n" else "prev"
                drv.note(f"swipe {direction}")
                batch += ["--step", drv.swipe_args(direction), "--step", f"sleep {every}"]
            drv.wait(lambda ev: is_ready(ev, "next"), args.max_wait)
            drv.axe("batch", *batch)
            steps = []
        for i, step in enumerate(steps):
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
    finally:
        drv.proc.terminate()
    report(out)


def open_feed(drv, args):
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
    drv.note("open player")
    before = sum(e["evt"] == "landed" for e in drv.events())
    drv.axe("tap", "-x", round(drv.w * 0.42), "-y", round(drv.h * (0.443 if args.feed == "search" else 0.38)))  # 2nd row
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


def report(out):
    events, begin, end, sent = parse_events(f"{out}/app.log"), 0, None, []
    for line in open(f"{out}/driver.log"):
        t = datetime.strptime(line[:26], "%Y-%m-%d %H:%M:%S.%f").timestamp()
        if " begin " in line:
            begin, meta, sent = t, json.loads(line.split(" begin ", 1)[1]), []
        elif " swipe " in line:
            sent.append((t, line.split()[-1]))
    end = events[-1]["t"] if events else begin
    events = for_feed(events, meta["feed"])
    landings, replaced = [], 0
    for e in (e for e in events if e["evt"] == "landed"):
        # the same video landing twice within 1 s means the preloaded player was thrown away and rebuilt
        if landings and landings[-1]["id"] == e["id"] and e["t"] - landings[-1]["t"] < 1:
            landings[-1]["replaced"] = True
            replaced += e["t"] > begin
        else:
            landings.append(e)
    # keep the landing that was on screen when the scenario began
    first = max([i for i, l in enumerate(landings) if l["t"] <= begin], default=0)
    landings = landings[first:]
    rows = []
    for i, land in enumerate(landings):
        stop = landings[i + 1]["t"] if i + 1 < len(landings) else end
        window = [e for e in events if land["t"] <= e["t"] <= stop]
        # ready=false is logged when the old player is handed over; count only readiness after that
        reset = next((e["t"] for e in window if e["evt"] == "ready" and e["dir"] == "next" and e["value"] == "false"), land["t"])

        def first_ready(d):
            t = next((e["t"] for e in window if e["evt"] == "ready" and e["dir"] == d and e["value"] == "true"
                      and (e["t"] >= reset or d == "prev")), None)
            return None if t is None else round(t - land["t"], 2)
        playing = next((round((e["t"] - land["t"]) * 1000) for e in window if e["evt"] == "playing" and e["id"] == land["id"]), None)
        # ready=true for a different video than the one in the player slot, or with nothing buffered
        bad = sum(e["evt"] == "ready" and e["value"] == "true" and e["id"] != e.get("player") for e in window)
        rows.append({"n": i, "id": land["id"], "on_screen_s": round(stop - land["t"], 2), "next_ready_s": first_ready("next"),
                     "prev_ready_s": first_ready("prev"), "first_frame_ms": playing, "buffered_at_landing_s": float(land["buffered"]),
                     "player_replaced": land.get("replaced", False),
                     "blocked_swipes": 0, "wrong_ready": bad})
    # The app logs each finished drag. It was accepted if a landing follows within 1 s, otherwise blocked.
    accepted, blocked = {"next": 0, "prev": 0}, {"next": 0, "prev": 0}
    drags = [e for e in events if e["evt"] == "swipe" and e["t"] >= begin]
    for i, drag in enumerate(drags):
        until = min(drags[i + 1]["t"] if i + 1 < len(drags) else end, drag["t"] + 1)
        if drag["transitioning"] == "false" and any(drag["t"] < l["t"] <= until for l in landings):
            accepted[drag["dir"]] += 1
        else:
            blocked[drag["dir"]] += 1
            row = [r for r, l in zip(rows, landings) if l["t"] <= drag["t"]]
            if row:
                row[-1]["blocked_swipes"] += 1
    ready = [r["next_ready_s"] for r in rows if r["next_ready_s"] is not None]
    # a stall is a landing whose next video took over STALL seconds, or never came while on screen that long
    stalls = [r for r in rows if (r["next_ready_s"] or 0) > STALL or (r["next_ready_s"] is None and r["on_screen_s"] > STALL)]
    frames = [r["first_frame_ms"] for r in rows if r["first_frame_ms"] is not None]

    def stats(v):
        v = sorted(v)
        return {"n": len(v), "median": statistics.median(v), "p90": v[math.ceil(0.9 * len(v)) - 1], "max": v[-1]} if v else {"n": 0}
    summary = {**meta, "swipes_sent": len(sent), "swipes_seen_by_app": len(drags), "accepted": accepted, "blocked": blocked, "landings": len(rows),
               "next_ready_s": stats(ready), "first_frame_ms": stats(frames), "stalls_over_10s": len(stalls),
               "never_ready": sum(r["next_ready_s"] is None and r["on_screen_s"] > STALL for r in rows),
               "refused_after_gate": sum(e["evt"] == "refused" and e["t"] >= begin for e in events),
               "wrong_ready": sum(r["wrong_ready"] for r in rows), "preloaded_player_replaced": replaced, "distinct_ids": len({r["id"] for r in rows}), "out": out}
    json.dump({"summary": summary, "rows": rows}, open(f"{out}/metrics.json", "w"), indent=1)
    print(f"{'#':>3} {'next_ready':>10} {'prev_ready':>10} {'frame_ms':>8} {'buffered':>8} {'on_screen':>9} {'blocked':>7}  id")
    for r in rows:
        print(f"{r['n']:>3} {str(r['next_ready_s']):>10} {str(r['prev_ready_s']):>10} {str(r['first_frame_ms']):>8} "
              f"{r['buffered_at_landing_s']:>8} {r['on_screen_s']:>9} {r['blocked_swipes']:>7}  {r['id'][:50]}")
    print(json.dumps(summary, indent=1))


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("command", choices=["build", "launch", "run", "report"])
    p.add_argument("dir", nargs="?")
    p.add_argument("--feed", choices=["home", "search", "favorites"], default="home")
    p.add_argument("--plan", default="n*30 p*5 n*3")
    p.add_argument("--mode", choices=["wait", "pace", "flick"], default="wait")
    p.add_argument("--every", type=float)
    p.add_argument("--max-wait", type=float, default=60)
    p.add_argument("--out")
    p.add_argument("--query", default="train")
    p.add_argument("--ids")
    p.add_argument("--keep", action="store_true")
    args = p.parse_args()
    if args.command == "build":
        build(pick_sim())
    elif args.command == "launch":
        launch(pick_sim(), not args.keep)
    elif args.command == "report":
        report(args.dir)
    else:
        run(args)


if __name__ == "__main__":
    main()
