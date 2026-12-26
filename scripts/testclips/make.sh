#!/bin/bash
# Makes the test clips again. Every picture and sound is generated, nothing comes from a real video.
# Needs ffmpeg with libx264, libx265, libvorbis, libvpx, libopus, libtheora, libxvid, libmp3lame and libsvtav1, python3,
# and hdiutil and afconvert (macOS) for the disc image and HE-AAC. Usage: make.sh [folder]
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
# ---- One small clip for every further kind of file that the app is to play ----
p6="$(picture 6)"; s6="$(sound 6)"
mux=(-f lavfi -i "$p6" -f lavfi -i "$s6")
index=(-movflags +faststart)
h264=("${x264[@]}" -g 20)
# Two fields in one picture, taken at different times
ff -f lavfi -i "testsrc=size=128x96:rate=20:duration=6,tinterlace=interleave_top,format=yuv420p" -f lavfi -i "$s6" "${h264[@]}" -flags:v +ildct+ilme+bitexact -x264-params tff=1 "${aac[@]}" "${index[@]}" h264-interlaced.mp4
# One picture every four seconds
ff -f lavfi -i "testsrc=size=128x96:rate=1/4:duration=24,format=yuv420p" -f lavfi -i "$(sound 24)" "${x264[@]}" -g 2 "${aac[@]}" "${index[@]}" slow-pictures.mp4
# A transport stream under an MP4 name, and one with a keyframe only every 10 s
ff "${mux[@]}" "${h264[@]}" "${aac[@]}" -f mpegts ts-as-mp4.mp4
ff -f lavfi -i "$(picture 30)" -f lavfi -i "$(sound 30)" "${x264[@]}" -g 100 -keyint_min 100 "${aac[@]}" -f mpegts ts-keyframes-10s.mp4
# MPEG-4 Part 2, advanced simple profile (B frames)
ff "${mux[@]}" -c:v mpeg4 -q:v 20 -g 20 -bf 2 -flags:v +bitexact "${aac[@]}" "${index[@]}" mpeg4-asp.mp4
# H.264 that phones have no hardware for
ff "${mux[@]}" -c:v libx264 -preset veryslow -qp 0 -g 20 -flags:v +bitexact -threads 1 "${aac[@]}" "${index[@]}" h264-lossless.mp4
ff -f lavfi -i "testsrc=size=128x96:rate=10:duration=6,format=yuv420p10le" -f lavfi -i "$s6" "${h264[@]}" -profile:v high10 "${aac[@]}" "${index[@]}" h264-10bit.mp4
# H.264 marked avc3, with its parameter sets in the data
ff "${mux[@]}" "${h264[@]}" -bsf:v dump_extra=freq=keyframe -tag:v avc3 "${aac[@]}" "${index[@]}" h264-avc3.mp4
# HEVC marked hev1 with Opus sound
ff "${mux[@]}" -c:v libx265 -x265-params log-level=error:pools=1:frame-threads=1 -crf 36 -g 20 -tag:v hev1 -flags:v +bitexact -c:a libopus -ac 2 -b:a 16k -flags:a +bitexact -strict -2 "${index[@]}" hevc-hev1-opus.mp4
# AV1 in fragments, as video sites cut it (the brand is "dash")
ff "${mux[@]}" -c:v libsvtav1 -preset 6 -crf 50 -g 20 -svtav1-params lp=1 "${aac[@]}" -movflags +frag_keyframe+empty_moov+default_base_moof -brand dash av1-fragments.mp4
# MP3 sound in MP4
ff "${mux[@]}" "${h264[@]}" -c:a libmp3lame -ar 22050 -b:a 16k -flags:a +bitexact "${index[@]}" mp3-in-mp4.mp4
# QuickTime
ff "${mux[@]}" "${h264[@]}" "${aac[@]}" "${index[@]}" mov-h264.mov
ff "${mux[@]}" -c:v mjpeg -q:v 25 -pix_fmt yuvj420p -flags:v +bitexact -c:a pcm_mulaw -ar 8000 -ac 1 "${index[@]}" mov-mjpeg-ulaw.mov
ff "${mux[@]}" -c:v cinepak -q:v 300 -g 20 -flags:v +bitexact -c:a adpcm_ima_qt -ar 8000 -ac 1 "${index[@]}" mov-cinepak.mov
ff -f lavfi -i "testsrc=size=128x96:rate=1/2:duration=6" -f lavfi -i "$s6" -c:v tiff -pix_fmt rgb24 -compression_algo deflate -c:a pcm_s16le "${index[@]}" mov-tiff.mov
ff -f lavfi -i "testsrc=size=128x96:rate=5:duration=6" -f lavfi -i "$s6" -c:v prores_ks -profile:v lt -pix_fmt yuv422p10le -qscale:v 30 -threads 1 -flags:v +bitexact -c:a pcm_s16le "${index[@]}" prores.mov
# Other containers
ff "${mux[@]}" "${h264[@]}" "${aac[@]}" -fflags +bitexact mkv-h264.mkv
# Not named .ts: Xcode takes that for TypeScript and leaves it out of the test bundle
ff "${mux[@]}" -c:v libx265 -x265-params log-level=error:pools=1:frame-threads=1 -crf 36 -g 20 -flags:v +bitexact "${aac[@]}" -mpegts_flags +latm -f mpegts ts-hevc-latm.m2ts
# Sound that begins long after the picture, for its last 10 s. At the beginning of these films nobody can tell what it is like.
late() { local from="$1"; shift; ff -f lavfi -i "$(picture $((from + 10)))" -itsoffset "$from" -f lavfi -i "sine=frequency=440:sample_rate=48000:duration=10" "${h264[@]}" -ac 1 -flags:a +bitexact "$@"; }
late 20 -c:a aac -b:a 16k -mpegts_m2ts_mode 0 -f mpegts ts-late-aac.m2ts
late 35 -c:a ac3 -b:a 64k -mpegts_m2ts_mode 0 -f mpegts ts-late-ac3.m2ts
# As on Blu-ray discs, where the list of tracks calls it "private data"
late 35 -c:a mp2 -b:a 64k -mpegts_m2ts_mode 1 -f mpegts ts-late-mp2.m2ts
late 20 -c:a eac3 -b:a 64k -fflags +bitexact mkv-late-eac3.mkv
late 35 -c:a ac3 -b:a 64k -fflags +bitexact mkv-late-ac3.mkv
# The same with pictures that must be converted
late 20 -c:v mpeg2video -r 25 -q:v 31 -g 50 -flags:v +bitexact -c:a ac3 -b:a 64k -mpegts_m2ts_mode 0 -f mpegts ts-late-ac3-mpeg2.m2ts
late 35 -c:v mpeg4 -q:v 20 -g 20 -flags:v +bitexact -c:a ac3 -b:a 64k -fflags +bitexact mkv-late-ac3-mpeg4.mkv
# The sound is announced and never comes
ff -f lavfi -i "$p6" -itsoffset 20 -f lavfi -i "$s6" "${h264[@]}" "${aac[@]}" -t 6 -mpegts_m2ts_mode 0 -f mpegts ts-no-sound.m2ts
ff -f lavfi -i "testsrc=size=128x96:rate=50:duration=6,tinterlace=interleave_top,format=yuv420p" -f lavfi -i "$s6" -c:v mpeg2video -b:v 150k -g 12 -bf 2 -flags:v +ildct+ilme+bitexact -c:a mp2 -ar 22050 -b:a 16k -flags:a +bitexact -f vob mpeg2-ps.mpg
ff "${mux[@]}" -c:v libxvid -q:v 15 -g 20 -bf 2 -flags:v +bitexact -c:a libmp3lame -ar 22050 -b:a 16k -flags:a +bitexact avi-xvid.avi
ff "${mux[@]}" -c:v flv1 -q:v 15 -g 20 -flags:v +bitexact -c:a libmp3lame -ar 22050 -b:a 16k -flags:a +bitexact flv-h263.flv
ff "${mux[@]}" "${h264[@]}" "${aac[@]}" flv-h264.flv
ff "${mux[@]}" -c:v libvpx-vp9 -deadline good -b:v 60k -g 20 -threads 1 -flags:v +bitexact -c:a libopus -b:a 16k -flags:a +bitexact -fflags +bitexact vp9-webm.webm
ff "${mux[@]}" -c:v libtheora -q:v 3 -g 20 -flags:v +bitexact -c:a libvorbis -ac 2 -b:a 48k -flags:a +bitexact -fflags +bitexact theora-ogv.ogv
ff "${mux[@]}" -c:v wmv2 -b:v 100k -g 20 -flags:v +bitexact -c:a wmav2 -ar 22050 -b:a 32k -flags:a +bitexact wmv2.wmv
ff "${mux[@]}" -c:v rv10 -b:v 100k -g 20 -flags:v +bitexact -c:a real_144 -ar 8000 -ac 1 rm-rv10.rm
# More kinds whose pictures must be converted
ff "${mux[@]}" -c:v msmpeg4 -q:v 15 -g 20 -flags:v +bitexact -c:a libmp3lame -ar 22050 -b:a 16k -flags:a +bitexact -avoid_negative_ts disabled avi-msmpeg4.avi
ff "${mux[@]}" -c:v wmv1 -b:v 100k -g 20 -flags:v +bitexact -c:a wmav1 -ar 22050 -b:a 32k -flags:a +bitexact wmv1.wmv
ff "${mux[@]}" -c:v svq1 -q:v 15 -g 20 -flags:v +bitexact -c:a pcm_mulaw -ar 8000 -ac 1 "${index[@]}" mov-svq1.mov
ff "${mux[@]}" -c:v libvpx -deadline good -b:v 60k -g 20 -threads 1 -flags:v +bitexact -c:a libvorbis -ac 2 -b:a 48k -flags:a +bitexact -fflags +bitexact vp8-webm.webm
# MPEG-1 knows no 10 pictures per second
ff -f lavfi -i "testsrc=size=128x96:rate=25:duration=6,format=yuv420p" -f lavfi -i "$s6" -c:v mpeg1video -b:v 150k -g 12 -bf 2 -flags:v +bitexact -c:a mp2 -ar 22050 -b:a 16k -flags:a +bitexact -f mpeg mpeg1-ps.mpg
# Dots that are 4/3 as wide as high, in a film that is to be turned by a quarter
ff "${mux[@]}" -c:v mpeg4 -q:v 20 -g 20 -aspect 16:9 -flags:v +bitexact "${aac[@]}" "$tmp/wide.mp4"
ff -display_rotation:v 90 -i "$tmp/wide.mp4" -c copy "${index[@]}" mpeg4-turned.mp4
# White for a moment and a beep at each full second, to see whether picture and sound stay together
ff -f lavfi -i "color=black:size=128x96:rate=25:duration=12,drawbox=color=white:thickness=fill:enable='lt(mod(t,1),0.039)',format=yuv420p" -f lavfi -i "aevalsrc='if(lt(mod(t,1),0.04),0.8*sin(2*PI*1000*t),0)':s=22050:d=12" -c:v wmv2 -b:v 100k -g 50 -flags:v +bitexact -c:a wmav2 -b:a 32k -flags:a +bitexact flash-and-beep.wmv
# The same, with nothing to convert
ff -i flash-and-beep.wmv -f lavfi -i "aevalsrc='if(lt(mod(t,1),0.04),0.8*sin(2*PI*1000*t),0)':s=22050:d=12" -map 0:v -map 1:a -vf "setpts=PTS-STARTPTS" -c:v libx264 -preset veryslow -crf 30 -g 50 -flags:v +bitexact -threads 1 -c:a aac -b:a 24k -flags:a +bitexact -fflags +bitexact flash-and-beep.mkv
# The same with HE-AAC, which FFmpeg cannot make. In Matroska the header says what it is, in a transport stream nothing does
ff -f lavfi -i "aevalsrc='if(lt(mod(t,1),0.04),0.8*sin(2*PI*1000*t),0)|if(lt(mod(t,1),0.04),0.8*sin(2*PI*1000*t),0)':s=48000:d=12" "$tmp/beep.wav"
afconvert -f mp4f -d aach -b 64000 "$tmp/beep.wav" "$tmp/beep.m4a"
ff -i flash-and-beep.wmv -an -vf "setpts=PTS-STARTPTS" "${x264[@]}" -g 50 "$tmp/flash.mp4"
he=(-i "$tmp/flash.mp4" -i "$tmp/beep.m4a" -map 0:v -map 1:a -map_metadata -1 -c copy -fflags +bitexact)
ff "${he[@]}" mkv-he-aac.mkv
ff "${he[@]}" -mpegts_m2ts_mode 0 -f mpegts ts-he-aac.m2ts
# VP6 in Flash, which FFmpeg cannot make either. Both the encoder and the decoder of MP3 delay the sound, together by 1105 samples
ff -f lavfi -i "aevalsrc='between(mod(t+1105/22050,2),1,1.2)*0.5*sin(2*PI*1000*(t+1105/22050))':s=22050:d=12" -c:a libmp3lame -b:a 16k -write_xing 0 -id3v2_version 0 -write_id3v1 0 -flags:a +bitexact "$tmp/tones.mp3"
python3 "$here/vp6.py" "$tmp/tones.mp3" flv-vp6.flv
# A DVD image. hdiutil writes the date into it, so this one file differs from run to run.
mkdir -p "$tmp/dvd/VIDEO_TS"
ff "${mux[@]}" -c:v mpeg2video -b:v 100k -g 12 -bf 2 -flags:v +bitexact -c:a mp2 -ar 48000 -b:a 32k -flags:a +bitexact -f vob "$tmp/dvd/VIDEO_TS/VTS_01_1.VOB"
rm -f dvd-image.iso; hdiutil makehybrid -quiet -iso -joliet -default-volume-name TESTDVD -o dvd-image.iso "$tmp/dvd"
# Damage, made from a QuickTime file with the index at the end
ff "${mux[@]}" "${h264[@]}" "${aac[@]}" "$tmp/film.mov"
python3 "$here/relayout.py" "$tmp/film.mov" end-only.mov --keep-end 0.66
python3 "$here/relayout.py" "$tmp/film.mov" start-overwritten.mov --error-page 325
python3 "$here/relayout.py" ordinary.mp4 no-index.mp4 --index none
# The index says 5 % more than the data holds
python3 "$here/relayout.py" ordinary.mp4 wrong-length.mp4 --length 1.05
# ---- What the app may hand to AVPlayer in fragments ----
# A grey picture that turns white after 1 and after 3 s for a fifth of a second, with a tone at the same moments
flash="color=gray:size=128x96:rate=10:duration=4,format=yuv420p,drawbox=enable='between(t,1,1.19)+between(t,3,3.19)':color=white:t=fill"
tone() { echo "aevalsrc='(between(t,1,1.2)+between(t,3,3.2))*0.5*sin(2*PI*1000*t)':s=$1:d=4"; }
carriedsound() { n="$1"; r="$2"; shift 2; ff -f lavfi -i "$flash" -f lavfi -i "$(tone "$r")" "${h264[@]}" "$@" -flags:a +bitexact "${index[@]}" "carried-$n"; }
carriedpicture() { n="$1"; shift; ff -f lavfi -i "$flash" -f lavfi -i "$(tone 16000)" "$@" -flags:v +bitexact -c:a aac -b:a 16k -flags:a +bitexact "${index[@]}" "carried-$n"; }
carriedsound aac.mp4 16000 -c:a aac -b:a 16k
carriedsound aac-surround.mp4 48000 -c:a aac -ac 6 -b:a 48k
carriedsound aac.mov 16000 -c:a aac -b:a 16k
# HE-AAC, which FFmpeg cannot make, and the one for two channels. The header says what it is
for kind in "aach 48000 he-aac" "aacp 32000 he-aac-v2"; do
  read -r code bits name <<< "$kind"
  ff -f lavfi -i "$(tone 48000)" -ac 2 "$tmp/$name.wav"; afconvert -f mp4f -d $code -b $bits "$tmp/$name.wav" "$tmp/$name.m4a"
  ff -f lavfi -i "$flash" -i "$tmp/$name.m4a" "${h264[@]}" -c:a copy -map_metadata -1 "${index[@]}" "carried-$name.mp4"
done
# Twice as long, and between the tones packets of the sound are missing: two of every five
ff -stream_loop 1 -i carried-he-aac.mp4 -map 0:v -an -c copy "$tmp/twice.mp4"
ff -f lavfi -i "aevalsrc='between(mod(t,2),1,1.2)*0.5*sin(2*PI*1000*t)':s=48000:d=8" -ac 2 "$tmp/twice.wav"; afconvert -f mp4f -d aach -b 48000 "$tmp/twice.wav" "$tmp/twice.m4a"
ff -i "$tmp/twice.mp4" -i "$tmp/twice.m4a" -map 0:v -map 1:a -c copy -bsf:a "noise=drop='(lt(mod(n*2048/48000,2),0.85)+gt(mod(n*2048/48000,2),1.4))*lt(mod(n,5),2)*gt(n,6)'" -map_metadata -1 "${index[@]}" he-aac-holes.mp4
carriedsound ac3.mp4 32000 -c:a ac3 -b:a 32k
carriedsound eac3.mp4 32000 -c:a eac3 -b:a 32k
carriedsound mp3.mp4 44100 -c:a libmp3lame -b:a 32k
carriedsound mp3-half.mp4 22050 -c:a libmp3lame -b:a 16k
carriedsound mp3.mov 44100 -c:a libmp3lame -b:a 32k
carriedsound mp2.mp4 32000 -c:a mp2 -b:a 32k
carriedsound alac.mp4 8000 -c:a alac
carriedsound opus.mp4 48000 -c:a libopus -b:a 16k -strict -2
carriedsound flac.mp4 8000 -c:a flac -strict -2
carriedsound little.mov 8000 -c:a pcm_s16le
carriedsound big.mov 8000 -c:a pcm_s16be
carriedsound ulaw.mov 8000 -c:a pcm_mulaw
carriedsound alaw.mov 8000 -c:a pcm_alaw
carriedsound ima.mov 8000 -c:a adpcm_ima_qt
carriedsound none.mp4 8000 -an
# The same sound twice as long as the picture, half as long, and without the edit list that says where it begins
ff -f lavfi -i "$flash" -f lavfi -i "$(tone 16000),apad=whole_dur=16" "${h264[@]}" -c:a aac -b:a 16k -flags:a +bitexact "${index[@]}" carried-long-sound.mp4
ff -f lavfi -i "$flash,tpad=stop_mode=clone:stop_duration=12" -f lavfi -i "$(tone 16000)" "${h264[@]}" -c:a aac -b:a 16k -flags:a +bitexact "${index[@]}" carried-short-sound.mp4
ff -f lavfi -i "$flash,tpad=stop_mode=clone:stop_duration=12" -f lavfi -i "$(tone 32000)" "${h264[@]}" -c:a ac3 -b:a 32k -flags:a +bitexact "${index[@]}" carried-short-ac3.mp4
ff -f lavfi -i "$flash" -f lavfi -i "$(tone 16000)" "${h264[@]}" -bf 0 -c:a aac -b:a 16k -flags:a +bitexact -use_editlist 0 "${index[@]}" carried-no-edit.mp4
carriedpicture hevc.mp4 -c:v libx265 -x265-params log-level=error:pools=1:frame-threads=1 -crf 36 -g 20 -tag:v hvc1
carriedpicture mpeg4.mp4 -c:v mpeg4 -q:v 10 -g 20
carriedpicture mjpeg.mov -c:v mjpeg -q:v 10 -pix_fmt yuvj420p
carriedpicture mjpeg.mp4 -c:v mjpeg -q:v 10 -pix_fmt yuvj420p
ls -l -- *.* | awk '{print $5, $NF; s += $5} END {print s, "in total"}'
