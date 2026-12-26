#!/bin/bash
# Makes the test clips again. Every picture and sound is generated, nothing comes from a real video.
# Needs ffmpeg with libx264, libx265 and libvorbis, and python3. Usage: make.sh [folder]
# The clips are described in docs/clip_types.md.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"; out="${1:-$here/../../LostArchiveTVTests/Clips}"; mkdir -p "$out"; cd "$out"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
ff() { ffmpeg -y -loglevel error -fflags +bitexact "$@" </dev/null; }
picture() { echo "testsrc=size=128x96:rate=10:duration=$1,format=yuv420p"; }
sound() { echo "sine=frequency=440:sample_rate=8000:duration=$1"; }
x264=(-c:v libx264 -preset veryslow -crf 36 -sc_threshold 0 -flags:v +bitexact -threads 1)
aac=(-c:a aac -b:a 8k -ac 1 -flags:a +bitexact)

# Like the copies the Archive makes: a keyframe every few seconds, sound next to the picture, index in front
ff -f lavfi -i "$(picture 40)" -f lavfi -i "$(sound 40)" "${x264[@]}" -g 40 "${aac[@]}" -movflags +faststart ordinary.mp4
# One keyframe, at the very start
ff -f lavfi -i "$(picture 40)" -f lavfi -i "$(sound 40)" "${x264[@]}" -g 9999 -keyint_min 9999 "${aac[@]}" -movflags +faststart one-keyframe.mp4
# A keyframe every 10.4 s, at times that are not whole 600ths of a second. The third is at 20.802493 s.
ff -f lavfi -i "testsrc=size=128x96:rate=12835/1335:duration=40,format=yuv420p" -f lavfi -i "$(sound 40)" "${x264[@]}" -g 100 -keyint_min 100 "${aac[@]}" -video_track_timescale 12835 -movflags +faststart uneven-keyframes.mp4
# The same streams as ordinary.mp4 in another order: all pictures, then all sound
python3 "$here/relayout.py" ordinary.mp4 sound-apart.mp4 --chunks split
# The index behind the data
python3 "$here/relayout.py" ordinary.mp4 index-at-end.mp4 --index end
# The upload broke off: the index promises 40 s, the data ends after about a third
python3 "$here/relayout.py" ordinary.mp4 "$tmp/whole.mp4"
python3 - "$tmp/whole.mp4" cut-off.mp4 <<'P'
import sys
b = open(sys.argv[1], 'rb').read(); d = b.index(b'mdat')
open(sys.argv[2], 'wb').write(b[:d + (len(b) - d) // 3])
P
# MPEG-4 Part 2, as in old uploads
ff -f lavfi -i "$(picture 20)" -f lavfi -i "$(sound 20)" -c:v mpeg4 -q:v 20 -g 40 -flags:v +bitexact "${aac[@]}" -movflags +faststart mpeg4-part2.mp4
# Sound that iOS cannot decode (Vorbis in MP4), with a good picture
ff -f lavfi -i "$(picture 20)" -f lavfi -i "$(sound 20)" "${x264[@]}" -g 40 -c:a libvorbis -ac 2 -b:a 48k -flags:a +bitexact -strict -2 -movflags +faststart unknown-sound.mp4
# H.264 in the 4:4:4 profile
ff -f lavfi -i "testsrc=size=128x96:rate=10:duration=20,format=yuv444p" -f lavfi -i "$(sound 20)" -c:v libx264 -profile:v high444 -crf 36 -g 40 -flags:v +bitexact -threads 1 "${aac[@]}" -movflags +faststart h264-444.mp4
# HEVC marked hev1, which AVFoundation refuses to show
ff -f lavfi -i "$(picture 20)" -f lavfi -i "$(sound 20)" -c:v libx265 -x265-params log-level=error:pools=1:frame-threads=1 -crf 36 -g 40 -tag:v hev1 -flags:v +bitexact "${aac[@]}" -movflags +faststart hevc-hev1.mp4
# 45 minutes of a still picture: next to no data, a large index
ff -f lavfi -i "color=gray:size=64x48:rate=2:duration=2700,format=yuv420p" -c:v libx264 -preset veryfast -crf 45 -bf 0 -g 60 -flags:v +bitexact -threads 1 -an -movflags +faststart large-index.mp4
# A keyframe every 8 s and enough data that the first 64 kB behind one do not reach the next
ff -f lavfi -i "testsrc2=size=160x120:rate=15:duration=30,noise=alls=14:allf=t:all_seed=1,format=yuv420p" -f lavfi -i "sine=frequency=440:sample_rate=22050:duration=30" -c:v libx264 -preset veryfast -b:v 200k -maxrate 260k -bufsize 400k -g 120 -keyint_min 120 -sc_threshold 0 -flags:v +bitexact -threads 1 -c:a aac -b:a 24k -ac 1 -flags:a +bitexact -movflags +faststart late-start.mp4
ls -l *.mp4 | awk '{print $5, $NF; s += $5} END {print s, "in total"}'
