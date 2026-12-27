#!/bin/bash
# Builds LostArchiveTV/Packager.xcframework: FFmpeg (LGPL 2.1 or later), dav1d (BSD) and the C code in src/,
# static, for iPhone and for the simulator on Apple silicon. The library is not in git; the app builds without it.
#   scripts/packager/build.sh          build what changed and put the library into the app's folder
#   scripts/packager/build.sh --mac    the same library for this Mac, for trying C code quickly; prints its folder
# PACKAGER_WORK is the folder for downloads, build tools and finished parts. Default: .build/packager
# PACKAGER_JOBS is the number of compilers at a time. Default: all cores.
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
WORK="${PACKAGER_WORK:-$ROOT/.build/packager}"
JOBS="${PACKAGER_JOBS:-$(sysctl -n hw.ncpu)}"
RESULT="$ROOT/LostArchiveTV/Packager.xcframework"
MIN_IOS=26.0
MIN_MAC=15.0
case "${1:-}" in "") MAC=0 ;; --mac) MAC=1 ;; *) echo "usage: $0 [--mac]" >&2; exit 2 ;; esac

# Settings of the caller, such as Xcode's or Homebrew's, must not get into the library.
unset SDKROOT CPATH C_INCLUDE_PATH LIBRARY_PATH CFLAGS CPPFLAGS LDFLAGS CC PKG_CONFIG_PATH PKG_CONFIG_LIBDIR MAKEFLAGS
unset IPHONEOS_DEPLOYMENT_TARGET MACOSX_DEPLOYMENT_TARGET
export LC_ALL=C ZERO_AR_DATE=1

say() { echo "packager: $*" >&2; }
fail() { say "ERROR: $*"; exit 1; }
digest() { shasum -a 256 | cut -c1-16; }
contents() { ( cd "$HERE"; find "$@" -type f ! -name '.*' | sort | while read -r f; do echo "$f"; cat "$f"; done ); }
# Runs a noisy command and shows its last lines only when it fails.
quiet() { local log="$1"; shift; "$@" >"$log" 2>&1 || { tail -40 "$log" >&2; fail "failed, see $log"; }; }

# Bash turns "set -e" off inside $(...), so every function that is used that way turns it on again.

mkdir -p "$WORK"
WORK="$(cd "$WORK" && pwd)"

# ---- Has anything changed? -------------------------------------------------------------------------------
# Finished parts are kept under a name made from everything that went into them.
TOOLS="$(xcodebuild -version | tr '\n' ' ')"
PARTS_KEY="$({ echo "$TOOLS"; cat "$HERE/build.sh" "$HERE/components.txt" "$HERE/requirements.txt" \
    "$ROOT/ThirdParty/sources.lock"; contents ffmpeg-without-gpl; } | digest)"
KEY="$({ echo "$PARTS_KEY"; contents src include check.py licences.py
    cat "$ROOT/LostArchiveTV/PrivacyInfo.xcprivacy" "$ROOT/LostArchiveTV/NOTICE.md"; } | digest)"
if [ "$MAC" -eq 0 ] && [ "$(cat "$RESULT/build-key" 2>/dev/null)" = "$KEY" ]; then
    say "up to date ($KEY)"; exit 0
fi

# ---- Sources and build tools -----------------------------------------------------------------------------
locked() { awk -v n="$1" -v c="$2" '$1 == n { print $c }' "$ROOT/ThirdParty/sources.lock"; }

fetch() {   # name -> unpacked folder
    set -e
    local version sum url archive folder
    version="$(locked "$1" 2)"; sum="$(locked "$1" 3)"; url="$(locked "$1" 4)"
    [ -n "$url" ] || fail "$1 is not in sources.lock"
    archive="$WORK/downloads/${url##*/}"; folder="$WORK/sources/$sum/$1-$version"
    mkdir -p "$WORK/downloads"
    if ! echo "$sum  $archive" | shasum -a 256 -c - >/dev/null 2>&1; then
        say "loading $url"
        curl --fail --silent --show-error --location --proto '=https' --retry 5 --retry-delay 3 -o "$archive.part" "$url" \
            || fail "could not load $url"
        echo "$sum  $archive.part" | shasum -a 256 -c - >/dev/null 2>&1 || fail "$url does not have the checksum in sources.lock"
        mv "$archive.part" "$archive"
    fi
    if [ ! -d "$folder" ]; then
        rm -rf "$WORK/sources/$sum"; mkdir -p "$WORK/sources/$sum.part"
        tar -xf "$archive" -C "$WORK/sources/$sum.part"
        mv "$WORK/sources/$sum.part" "$WORK/sources/$sum"
    fi
    [ -d "$folder" ] || fail "$archive does not contain $1-$version"
    echo "$folder"
}

tools() {   # meson and ninja in a Python environment of their own; nothing is installed on the Mac
    set -e
    local env; env="$WORK/tools-$(digest <"$HERE/requirements.txt")"
    if [ ! -f "$env/ready" ]; then
        rm -rf "$env"; /usr/bin/python3 -m venv "$env"
        quiet "$env/pip.log" "$env/bin/python3" -m pip --disable-pip-version-check install --no-deps \
            --only-binary :all: --require-hashes -r "$HERE/requirements.txt"
        touch "$env/ready"
    fi
    echo "$env/bin"
}

# ---- FFmpeg and dav1d for one platform -------------------------------------------------------------------
target() { case "$1" in
    iphoneos) echo "arm64-apple-ios$MIN_IOS" ;;
    iphonesimulator) echo "arm64-apple-ios$MIN_IOS-simulator" ;;
    macosx) echo "arm64-apple-macosx$MIN_MAC" ;;
esac; }

# The compilers and pkg-config under plain names. FFmpeg writes its configure line into the library, and this
# way no folder of this Mac is in it. It also means that pkg-config need not be installed.
write_wrappers() {   # sdk folder
    local clang; clang="$(xcrun -f clang)"; mkdir -p "$2/bin"
    printf '#!/bin/sh\nexec "%s" -target %s -isysroot "%s" "$@"\n' "$clang" "$(target "$1")" \
        "$(xcrun --sdk "$1" --show-sdk-path)" >"$2/bin/target-clang"
    printf '#!/bin/sh\nexec "%s" -isysroot "%s" "$@"\n' "$clang" "$(xcrun --sdk macosx --show-sdk-path)" >"$2/bin/host-clang"
    cat >"$2/bin/dav1d-config" <<SH
#!/bin/sh
case "\$*" in --version) echo 2.0; exit ;; *dav1d*) ;; *) exit 1 ;; esac
case "\$*" in
    *--cflags*) echo "-I$2/packager/include" ;;
    *--libs*) echo "-L$2/packager/lib -ldav1d" ;;
    *--variable=includedir*) echo "$2/packager/include" ;;
esac
SH
    chmod +x "$2"/bin/*
}

build_dav1d() {   # sdk folder
    cat >"$2/cross.txt" <<X
[binaries]
c = '$2/bin/target-clang'
ar = '$(xcrun -f ar)'
strip = '$(xcrun -f strip)'
[host_machine]
system = 'darwin'
cpu_family = 'aarch64'
cpu = 'arm64'
endian = 'little'
X
    quiet "$2/dav1d-setup.log" meson setup "$2/dav1d" "$DAV1D" --cross-file "$2/cross.txt" --prefix /packager --libdir lib \
        --default-library static --buildtype release -Denable_tools=false -Denable_tests=false
    quiet "$2/dav1d-build.log" ninja -j "$JOBS" -C "$2/dav1d"
    DESTDIR="$2" quiet "$2/dav1d-install.log" ninja -C "$2/dav1d" install
}

build_ffmpeg() {   # sdk folder
    local kind names; local -a parts=()
    while read -r kind names; do
        case "$kind" in ""|\#*) continue ;; esac
        parts+=("--enable-$kind=${names// /,}")
    done <"$HERE/components.txt"
    # A copy of the source without the files that are under the GPL.
    rm -rf "$2/ffmpeg-source"; mkdir -p "$2/ffmpeg"
    cp -Rc "$FFMPEG" "$2/ffmpeg-source"
    cp -R "$HERE/ffmpeg-without-gpl/" "$2/ffmpeg-source/"
    # No --enable-gpl, --enable-nonfree or --enable-version3: the library must stay under LGPL 2.1 or later.
    ( cd "$2/ffmpeg" && quiet "$2/ffmpeg-configure.log" ../ffmpeg-source/configure --prefix=/packager \
        --enable-cross-compile --target-os=darwin --arch=arm64 --cc=target-clang --host-cc=host-clang --pkg-config=dav1d-config \
        --enable-static --disable-shared --enable-pic --disable-debug --disable-programs --disable-doc \
        --disable-everything --disable-autodetect --disable-network --disable-avdevice \
        --disable-arm-crc --disable-pmull --disable-eor3 \
        --enable-zlib --enable-libdav1d --enable-videotoolbox --enable-audiotoolbox "${parts[@]}" )
    grep -q '^License: LGPL version 2.1 or later' "$2/ffmpeg-configure.log" || fail "FFmpeg is not under LGPL 2.1 or later"
    ! grep 'WARNING' "$2/ffmpeg-configure.log" >&2 || fail "FFmpeg does not know a part in components.txt, or lacks what it needs"
    quiet "$2/ffmpeg-build.log" make -C "$2/ffmpeg" -j "$JOBS"
    quiet "$2/ffmpeg-install.log" make -C "$2/ffmpeg" install DESTDIR="$2"
}

parts() {   # sdk -> folder with the finished parts
    set -e
    local folder="$WORK/parts/$PARTS_KEY/$1"
    if [ ! -f "$folder/ready" ]; then
        say "building FFmpeg and dav1d for $1"
        rm -rf "$folder"; mkdir -p "$folder"
        write_wrappers "$1" "$folder"
        PATH="$folder/bin:$MESON:$PATH"
        build_dav1d "$1" "$folder"
        build_ffmpeg "$1" "$folder"
        touch "$folder/ready"
    fi
    echo "$folder"
}

# ---- The library: the parts and our own code in one archive ----------------------------------------------
library() {   # sdk -> folder with libPackager.a
    set -e
    local from out source; local -a objects=()
    from="$(parts "$1")"; out="$WORK/library/$1"
    rm -rf "$out"; mkdir -p "$out"
    for source in "$HERE"/src/*.c; do
        objects+=("$out/packager_$(basename "$source" .c).o")
        "$from/bin/target-clang" -std=c17 -O2 -g -fPIC -Wall -Wextra -Wno-unused-parameter \
            "-ffile-prefix-map=$ROOT=." "-ffile-prefix-map=$from=." \
            -I"$HERE/include" -I"$from/packager/include" -c "$source" -o "${objects[${#objects[@]}-1]}" || fail "$source"
    done
    quiet "$out/libtool.log" xcrun libtool -static -no_warning_for_no_symbols -o "$out/libPackager.a" \
        "${objects[@]}" "$from"/packager/lib/lib{avfilter,avformat,avcodec,swresample,swscale,avutil,dav1d}.a
    /usr/bin/python3 -I "$HERE/licences.py" "$from/ffmpeg" "$from/ffmpeg-source" "$ROOT/LostArchiveTV/NOTICE.md" >&2 \
        || fail "a licence is not dealt with"
    # Linking everything against the public SDK shows that nothing is missing and nothing private is used.
    quiet "$out/link.log" "$from/bin/target-clang" -dynamiclib -Wl,-all_load "$out/libPackager.a" -o "$out/whole.dylib" -lz \
        -framework AudioToolbox -framework CoreFoundation -framework CoreMedia -framework CoreVideo -framework VideoToolbox
    /usr/bin/python3 -I "$HERE/check.py" "$1" "$out/whole.dylib" "$ROOT/LostArchiveTV/PrivacyInfo.xcprivacy" "$HOME" >&2 \
        || fail "the library must not go into the app"
    rm "$out/whole.dylib"
    echo "$out"
}

FFMPEG="$(fetch ffmpeg)"; DAV1D="$(fetch dav1d)"; MESON="$(tools)"
if [ "$MAC" -eq 1 ]; then library macosx; exit 0; fi

PHONE="$(library iphoneos)"; SIMULATOR="$(library iphonesimulator)"
rm -rf "$WORK/Packager.xcframework"
quiet "$WORK/xcframework.log" xcodebuild -create-xcframework -library "$PHONE/libPackager.a" -headers "$HERE/include" \
    -library "$SIMULATOR/libPackager.a" -headers "$HERE/include" -output "$WORK/Packager.xcframework"
echo "$KEY" >"$WORK/Packager.xcframework/build-key"
rm -rf "$RESULT"; ditto "$WORK/Packager.xcframework" "$RESULT"
say "built $RESULT ($KEY)"
