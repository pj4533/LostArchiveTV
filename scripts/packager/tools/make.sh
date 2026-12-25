#!/bin/bash
# Compiles a tool for this Mac with our own C code under the sanitizers. Needs `scripts/packager/build.sh --mac` first.
#   scripts/packager/tools/make.sh film|fuzz [folder for the program]
# With PACKAGER_WORK, the FFmpeg from another folder is used, for example one that was built under the sanitizers too.
set -euo pipefail
HERE="$(cd "$(dirname "$0")/.." && pwd)"
WORK="${PACKAGER_WORK:-$HERE/../../.build/packager}"
READY="$(ls -td "$WORK"/parts/*/macosx/ready 2>/dev/null | head -1)"
[ -n "$READY" ] || { echo "first: scripts/packager/build.sh --mac" >&2; exit 1; }
PARTS="$(dirname "$READY")/packager"
OUT="${2:-$WORK/tools}"
mkdir -p "$OUT"
xcrun clang -std=c17 -O1 -g -Wall -Wextra -Wno-unused-parameter -target arm64-apple-macosx15.0 \
    -fsanitize=address,undefined -fno-sanitize-recover=undefined -I"$HERE/include" -I"$PARTS/include" \
    "$HERE"/src/*.c "$HERE/tools/$1.c" "$PARTS"/lib/lib{avfilter,avformat,avcodec,swresample,swscale,avutil,dav1d}.a \
    -lz -framework AudioToolbox -framework CoreFoundation -framework CoreMedia -framework CoreVideo -framework VideoToolbox -o "$OUT/$1"
echo "$OUT/$1"
