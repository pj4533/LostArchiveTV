#!/usr/bin/env python3
"""Checks a linked copy of the packager before it may go into the app.
Usage: check.py SDK DYLIB PRIVACY_MANIFEST HOME_FOLDER

1. Calls for which Apple asks for a declared reason need their category in the app's privacy manifest:
   a static library has no manifest of its own.
2. Nothing in it starts programs. Names it looks up while running must be public ones.
3. It is for the right platform, and no folder of the person who built it is inside."""
import plistlib, re, subprocess, sys

# https://sosumi.ai/documentation/bundleresources/describing-use-of-required-reason-api
REASONS = {
    "NSPrivacyAccessedAPICategoryFileTimestamp":
        "getattrlist getattrlistbulk fgetattrlist getattrlistat stat fstat fstatat lstat",
    "NSPrivacyAccessedAPICategorySystemBootTime": "mach_absolute_time",
    "NSPrivacyAccessedAPICategoryDiskSpace":
        "statfs statvfs fstatfs fstatvfs getattrlist fgetattrlist getattrlistat",
    "NSPrivacyAccessedAPICategoryUserDefaults": "OBJC_CLASS_$_NSUserDefaults",
}
FORBIDDEN = "system popen fork vfork execv execve execvp posix_spawn posix_spawnp dlopen".split()
PLATFORMS = {"iphoneos": "IOS", "iphonesimulator": "IOSSIMULATOR", "macosx": "MACOS"}

sdk, library, manifest, home = sys.argv[1:]


def run(*command):
    return subprocess.run(command, check=True, capture_output=True, text=True, errors="replace").stdout


problems = []
used = {re.sub(r"\$(INODE64|DARWIN_EXTSN)$", "", line.strip()[1:]) for line in run("xcrun", "nm", "-u", "-j", library).splitlines()}
with open(manifest, "rb") as file:
    declared = {entry["NSPrivacyAccessedAPIType"] for entry in plistlib.load(file).get("NSPrivacyAccessedAPITypes", [])}
for category, names in REASONS.items():
    # Some calls are in two lists. One declared list that has the call is enough.
    found = {name for name in names.split() if name in used
             and not any(name in REASONS.get(other, "").split() for other in declared)}
    if found and category not in declared:
        problems.append(f"{', '.join(sorted(found))} need {category} in PrivacyInfo.xcprivacy")
problems += [f"calls {name}" for name in FORBIDDEN if name in used]

text = run("xcrun", "strings", "-a", library)
if "dlsym" in used:
    # The encoder looks up constants that older systems lack. Each must be in Apple's public headers.
    headers = run("xcrun", "--sdk", sdk, "--show-sdk-path").strip() + "/System/Library/Frameworks"
    public = run("grep", "-rhoE", "--include=*.h", r"\bk(VT|CV|CM)[A-Za-z0-9_]+", headers + "/VideoToolbox.framework",
                 headers + "/CoreVideo.framework", headers + "/CoreMedia.framework").split()
    looked_up = set(re.findall(r"^k(?:VT|CV|CM)\w+$", text, re.M))
    problems += [f"looks up {name}, which is not in the public headers" for name in sorted(looked_up - set(public))]
if home in text:
    problems.append("contains the path of the home folder")
if not re.search(rf"platform {PLATFORMS[sdk]}\n", run("xcrun", "vtool", "-show-build", library)):
    problems.append(f"is not for {sdk}")

for problem in problems:
    print(f"packager: ERROR: {problem}")
reasoned = sorted(used & {name for names in REASONS.values() for name in names.split()})
print(f"packager: {sdk}: calls that need a declared reason: {', '.join(reasoned) or 'none'}")
sys.exit(1 if problems else 0)
