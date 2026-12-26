#!/usr/bin/env python3
"""Reads the licence at the top of every file of FFmpeg that was compiled into the library.
Usage: licences.py BUILD_FOLDER SOURCE_FOLDER NOTICE.md    stops the build when
         - a file is under the GPL. FFmpeg's configure does not notice all of them.
         - a file has terms of its own and NOTICE.md does not name it.
       licences.py --notices BUILD_FOLDER SOURCE_FOLDER    prints those terms, for NOTICE.md"""
import pathlib, re, sys

printing = sys.argv[1] == "--notices"
build, source = map(pathlib.Path, sys.argv[2:4] if printing else sys.argv[1:3])

files = set()
for listing in build.rglob("*.d"):
    for word in listing.read_text().replace("\\\n", " ").split():
        if word.startswith("src/"):
            files.add(word[4:])
assert len(files) > 500, "the lists of compiled files are missing"

OWN_TERMS = re.compile(r"Redistribution and use in|Permission is (hereby )?granted|Permission is hereby|Permission to use, copy|"
                       r"BSD Licen[sc]e", re.I)
problems, notices = [], {}
for name in sorted(files):
    path = source / name
    if not path.is_file():
        continue
    comments = re.findall(r"/\*.*?\*/", path.read_text(errors="replace")[:12000], re.S)
    flat = [re.sub(r"[\s*]+", " ", comment) for comment in comments]
    if any("GNU General Public License" in text for text in flat):
        problems.append(f"{name} is under the GPL")
    own = [comment for comment, text in zip(comments, flat) if OWN_TERMS.search(text)]
    if own:
        words = "\n\n".join("\n".join(re.sub(r"^\s?\*? ?", "", line).rstrip() for line in comment[2:-2].splitlines()).strip("\n *")
                            for comment in own)
        notices.setdefault(words, []).append(name)

if printing:
    for words, names in notices.items():
        print(f"### {', '.join(names)}\n\n```\n{words}\n```\n")
    sys.exit()
known = pathlib.Path(sys.argv[3]).read_text()
problems += [f"{name} has terms of its own that NOTICE.md does not name"
             for names in notices.values() for name in names if name not in known]
for problem in problems:
    print(f"packager: ERROR: {problem}")
sys.exit(1 if problems else 0)
