# The packager library

`LostArchiveTV/Packager.xcframework` holds FFmpeg, dav1d and our own C code. It reads the films for which iOS has no
reader or decoder. It is **not in git**. Without it the app builds and tests as usual, and
`PackagerLibrary.isIncluded` is false.

```bash
scripts/packager/build.sh          # about 2 minutes the first time, less than a second when nothing changed
scripts/packager/build.sh --mac    # the same library for this Mac, for trying C code quickly
```

It needs Xcode and the Internet, nothing else: meson and ninja go into a Python environment in `.build/packager`.

| File | What it is |
| --- | --- |
| `build.sh` | The recipe. FFmpeg and dav1d are kept in `.build/packager/parts`, so a change in `src/` takes seconds |
| `components.txt` | The parts of FFmpeg that are used |
| `src/`, `include/` | Our C code, and the header and module map that Swift sees. New `.c` files are found by themselves |
| `ffmpeg-without-gpl/` | Replacements for three files of FFmpeg that are under the GPL |
| `licences.py` | Stops the build when a compiled file is under the GPL, or has terms that `LostArchiveTV/NOTICE.md` does not name |
| `check.py` | Stops the build when the library calls something that `PrivacyInfo.xcprivacy` must declare, or something not public |
| `tools/` | For the Mac: `film` packages a file and describes every piece, `fuzz` gives damaged films to the C code |
| `requirements.txt`, `ThirdParty/sources.lock` | Build tools and source code, with checksums |

After a change in `src/`, let damaged films try to break it (every line must say `opened`, with no seed before it that says more than "slow"):

```bash
scripts/packager/build.sh --mac && scripts/packager/tools/make.sh fuzz
.build/packager/tools/fuzz 1000 1 LostArchiveTVTests/Clips/*
```

`tools/make.sh trouble` makes a second one: it lets memory run out at one moment after the other, also on the threads
of the encoder and the decoder, lets the encoder hang, and expects that the next call works as if nothing had happened. Every film given to it must be one that is converted:

```bash
scripts/packager/tools/make.sh trouble && .build/packager/tools/trouble LostArchiveTVTests/Clips/wmv2.wmv
```

Releases (`scripts/testflight.sh`, `ci_scripts/ci_pre_xcodebuild.sh`) run `build.sh` and stop when it fails.

**A new version of FFmpeg or dav1d**: change `sources.lock` (check the signature), run `build.sh`, and follow what
`licences.py` says; `licences.py --notices` prints the texts for `NOTICE.md`. Look again whether the files in
`ffmpeg-without-gpl` are still needed.

**Before a version with the library goes to the App Store**, publish the two source archives and the built library as
release assets of the repository. The LGPL asks for the source of exactly what was shipped.
