#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Cross-compile static ARMv7 (Cortex-A9 + NEON) host binaries for Kobo Libra 2 using Zig.
# Usage:
#   ZIG=/path/to/zig FBINK_DIR=/path/to/fbink sh tools/kobo/build-kobo-bin.sh [OUT_DIR]
set -eu

TOP=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
TOP_REAL=$(CDPATH= cd -- "$TOP" && pwd -P)
OUT=${1:-$TOP/build/kobo-bin}
case "$OUT" in /*) ;; *) OUT=$PWD/$OUT ;; esac
ZIG=${ZIG:-$(command -v zig 2>/dev/null || true)}
FBINK_DIR=${FBINK_DIR:-$TOP/third_party/fbink}

[ -n "$ZIG" ] && [ -x "$ZIG" ] || { echo "build-kobo-bin: set ZIG=/path/to/zig (0.13.x)" >&2; exit 2; }
[ -f "$FBINK_DIR/fbink.c" ] || { echo "build-kobo-bin: FBInk sources not found at $FBINK_DIR (set FBINK_DIR)" >&2; exit 2; }

# Always re-stage into a clean tree on request, and never trust an output left by a
# failed/older compile: every target is removed before it is rebuilt below.
if [ "${CLEAN_OUT:-0}" = 1 ]; then
    case "$OUT" in
        *"/../"*|*/..|..|../*) echo "build-kobo-bin: refusing CLEAN_OUT=1 with '..' in path: $OUT" >&2; exit 2 ;;
    esac
    case "$OUT" in
        "$TOP"/build/*) ;;
        *) echo "build-kobo-bin: refusing CLEAN_OUT=1 outside $TOP/build: $OUT" >&2; exit 2 ;;
    esac
    # Resolve symlinked parents before deleting so CLEAN_OUT can never escape build/.
    if [ -d "$OUT" ]; then
        OUT=$(CDPATH= cd -- "$OUT" && pwd -P) || { echo "build-kobo-bin: cannot resolve $OUT" >&2; exit 2; }
    elif [ -d "$(dirname "$OUT")" ]; then
        OUT="$(CDPATH= cd -- "$(dirname "$OUT")" && pwd -P)/$(basename "$OUT")" || {
            echo "build-kobo-bin: cannot resolve $OUT" >&2; exit 2
        }
    fi
    BUILD_REAL=$TOP_REAL/build
    [ -d "$BUILD_REAL" ] && BUILD_REAL=$(CDPATH= cd -- "$BUILD_REAL" && pwd -P)
    case "$OUT" in
        "$BUILD_REAL"/*) ;;
        *) echo "build-kobo-bin: refusing CLEAN_OUT=1 outside $TOP/build: $OUT" >&2; exit 2 ;;
    esac
    rm -rf "$OUT"
fi
mkdir -p "$OUT"
CACHE=${ZIG_CACHE_DIR:-$TOP/build/zig-cache}
mkdir -p "$CACHE"
export ZIG_GLOBAL_CACHE_DIR="$CACHE"
export ZIG_LOCAL_CACHE_DIR="$CACHE"

TARGET="-target arm-linux-musleabihf -mcpu=cortex_a9 -mfpu=neon -static -O2"
# Never embed absolute host build paths in DWARF; the release audit rejects /Users|/home.
# -fdebug-compilation-dir=. keeps DW_AT_comp_dir relative even when called outside $TOP.
cc_arm() { "$ZIG" cc -target arm-linux-musleabihf -mcpu=cortex_a9 -mfpu=neon -static -O2 -Wall -ffile-prefix-map="$TOP"=. -ffile-prefix-map="$FBINK_DIR"=third_party/fbink -fdebug-compilation-dir=. "$@"; }
# Strip an ELF in place via a sibling temp file; -Wl,-s is avoided because cc_arm
# must stay usable for the -E NEON probe (it would warn on unused linker args).
# On any objcopy/mv failure remove both the original and temp so no unstripped
# binary or stray .strip file can survive in $OUT.
strip_elf() {
    _se_mode=$1
    _se_f=$2
    rm -f "$_se_f.strip"
    if "$ZIG" objcopy "$_se_mode" "$_se_f" "$_se_f.strip" && mv -f "$_se_f.strip" "$_se_f"; then
        return 0
    fi
    rm -f "$_se_f.strip" "$_se_f"
    return 1
}

# veradroid-epd's fast blit/convert paths are `#ifdef __ARM_NEON`; never let a toolchain
# change silently produce a NEON-less binary for the Libra 2.
if ! printf '#ifndef __ARM_NEON\n#error NEON missing\n#endif\n' | cc_arm -x c -E - >/dev/null 2>&1; then
    echo "build-kobo-bin: ARM NEON is not enabled for the Cortex-A9 target" >&2
    exit 2
fi

if [ -z "${BIONIC_LIBC:-}" ] || [ ! -f "${BIONIC_LIBC:-}" ]; then
    if [ "${REQUIRE_SO:-0}" = 1 ]; then
        echo "build-kobo-bin: REQUIRE_SO=1 but BIONIC_LIBC is unset or missing (set BIONIC_LIBC=/path/to/libc.so)" >&2
        exit 2
    fi
    echo "build-kobo-bin: WARN BIONIC_LIBC unset/missing; skipping libkobo_madvise.so, audio.primary.kindle.so and hwcomposer.kindle.so" >&2
fi

echo "[1/5] veradroid-epd (FBINK_FOR_KOBO + NEON)"
rm -f "$OUT/veradroid-epd"
cc_arm -pthread \
    -DFBINK_FOR_KOBO -DFBINK_MINIMAL -DFBINK_WITH_IMAGE -DFBINK_WITH_DRAW \
    -I"$TOP/display" -I"$FBINK_DIR" -I"$FBINK_DIR/i2c-tools/include" \
    "$TOP/display/legacy/epd.c" \
    "$FBINK_DIR/fbink.c" \
    "$FBINK_DIR/qimagescale/qimagescale.c" \
    "$FBINK_DIR/i2c-tools/lib/smbus.c" \
    -lm -o "$OUT/veradroid-epd"
strip_elf --strip-all "$OUT/veradroid-epd"

echo "[2/5] veradroid-input & vdbtkeys"
rm -f "$OUT/veradroid-input"; cc_arm "$TOP/input/legacy/vinput.c" -lm -o "$OUT/veradroid-input"
strip_elf --strip-all "$OUT/veradroid-input"
rm -f "$OUT/vdbtkeys"; cc_arm "$TOP/bluetooth/vdbtkeys.c" -o "$OUT/vdbtkeys"
strip_elf --strip-all "$OUT/vdbtkeys"

echo "[2b/5] vdsign (Ed25519 release signature verifier)"
rm -f "$OUT/vdsign"
"$ZIG" build-exe "$TOP/tools/kobo/vdsign.zig" \
    -target arm-linux-musleabihf -mcpu=cortex_a9 -OReleaseSmall -fstrip \
    -femit-bin="$OUT/vdsign"
rm -f "$OUT/vdsign.o"

echo "[3/5] pivot_init, vdlmk, vdloopdio, vdmkswap, vdsqueeze, vdnocap, vdwdhold, vdwifiscan"
for p in pivot_init vdlmk vdloopdio vdmkswap vdsqueeze; do
    rm -f "$OUT/$p"; cc_arm "$TOP/tools/src/$p.c" -o "$OUT/$p"
    strip_elf --strip-all "$OUT/$p"
done
rm -f "$OUT/vdnocap"; cc_arm "$TOP/tools/vdnocap/vdnocap.c" -o "$OUT/vdnocap"
strip_elf --strip-all "$OUT/vdnocap"
rm -f "$OUT/vdwdhold"; cc_arm "$TOP/tools/kobo/vdwdhold.c" -o "$OUT/vdwdhold"
strip_elf --strip-all "$OUT/vdwdhold"
rm -f "$OUT/vdwifiscan"; cc_arm "$TOP/tools/kobo/wifi-scan.c" -o "$OUT/vdwifiscan"
strip_elf --strip-all "$OUT/vdwifiscan"

if [ -n "${BIONIC_LIBC:-}" ] && [ -f "$BIONIC_LIBC" ]; then
    echo "[3b/5] libkobo_madvise.so (Bionic LD_PRELOAD shim)"
    BIONIC_LIBDL=${BIONIC_LIBDL:-$(dirname "$BIONIC_LIBC")/libdl.so}
    EXTRA_DL=
    [ -f "$BIONIC_LIBDL" ] && EXTRA_DL=$BIONIC_LIBDL
    rm -f "$OUT/libkobo_madvise.so"
    "$ZIG" cc -target arm-linux-gnueabi -mcpu=cortex_a9 -mfloat-abi=softfp -mfpu=neon -O2 \
        -ffile-prefix-map="$TOP"=. -ffile-prefix-map="$FBINK_DIR"=third_party/fbink -fdebug-compilation-dir=. \
        -shared -fPIC -nostdlib -fno-stack-protector -fno-unwind-tables \
        -fno-asynchronous-unwind-tables -Wl,-soname,libkobo_madvise.so \
        "$TOP/tools/kobo/libkobo_madvise.c" "$BIONIC_LIBC" $EXTRA_DL \
        -o "$OUT/libkobo_madvise.so"
    strip_elf --strip-all "$OUT/libkobo_madvise.so"
    if [ -n "${AOSP_HDR:-}" ] && [ -f "$AOSP_HDR/hardware/audio.h" ]; then
        echo "[3c/5] audio.primary.kindle.so (Android 7.1 BlueALSA A2DP HAL)"
        rm -f "$OUT/audio.primary.kindle.so"
        "$ZIG" cc -target arm-linux-gnueabi -mcpu=cortex_a9 -mfloat-abi=softfp -mfpu=neon -O2 \
            -ffile-prefix-map="$TOP"=. -ffile-prefix-map="$FBINK_DIR"=third_party/fbink -fdebug-compilation-dir=. \
            -fPIC -fno-stack-protector -fno-unwind-tables -fno-asynchronous-unwind-tables \
            -I"$AOSP_HDR" -Wno-gnu-designator \
            -c "$TOP/tools/kobo/audio_kobo.c" -o "$OUT/.audio_kobo.o"
        "$ZIG" cc -target arm-linux-gnueabi -mcpu=cortex_a9 -mfloat-abi=softfp -mfpu=neon \
            -shared -nostdlib -Wl,-soname,audio.primary.kindle.so -Wl,--no-undefined \
            "$OUT/.audio_kobo.o" "$BIONIC_LIBC" \
            -o "$OUT/audio.primary.kindle.so"
        strip_elf --strip-all "$OUT/audio.primary.kindle.so"
        rm -f "$OUT/.audio_kobo.o"
    fi
    BIONIC_LIBLOG=${BIONIC_LIBLOG:-$(dirname "$BIONIC_LIBC")/liblog.so}
    # AOSP_HDR alone is enough: the canonical hardware/hwcomposer.h lives there
    # (never point this at tests/hwc/include, whose stand-in is host-only).
    HWC_HDR=${HWC_HDR:-${AOSP_HDR:-}}
    if [ -n "${AOSP_HDR:-}" ] && [ -f "$AOSP_HDR/hardware/hardware.h" ] && \
       [ -n "$HWC_HDR" ] && [ -f "$HWC_HDR/hardware/hwcomposer.h" ] && \
       [ -f "$BIONIC_LIBLOG" ]; then
        echo "[3d/5] hwcomposer.kindle.so (NEON RGB565 + premult blend)"
        rm -f "$OUT/hwcomposer.kindle.so"
        "$ZIG" cc -target arm-linux-gnueabi -mcpu=cortex_a9 -mfloat-abi=softfp -mfpu=neon -O2 \
            -D__VD_BIONIC_ZIG__ -fPIC -fno-builtin -fno-stack-protector -fno-unwind-tables -fno-asynchronous-unwind-tables \
            -ffile-prefix-map="$TOP"=. -ffile-prefix-map="$FBINK_DIR"=third_party/fbink -fdebug-compilation-dir=. \
            -I"$AOSP_HDR" -I"$HWC_HDR" \
            -c "$TOP/android/hwcomposer/hwc_kindle.c" -o "$OUT/.hwc_kindle.o"
        "$ZIG" cc -target arm-linux-gnueabi -mcpu=cortex_a9 -mfloat-abi=softfp -mfpu=neon \
            -shared -nostdlib -nodefaultlibs -Wl,-s -Wl,-soname,hwcomposer.kindle.so -Wl,--no-undefined \
            "$OUT/.hwc_kindle.o" "$BIONIC_LIBC" "$BIONIC_LIBLOG" \
            -o "$OUT/hwcomposer.kindle.so"
        rm -f "$OUT/.hwc_kindle.o"
    fi
fi

if [ -n "${E2FSPROGS_TAR:-}" ] && [ -f "$E2FSPROGS_TAR" ]; then
    echo "[4/5] static mke2fs, e2fsck & resize2fs (e2fsprogs)"
    EW=$TOP/build/e2fs-kobo
    if [ ! -x "$OUT/mke2fs" ] || [ ! -x "$OUT/e2fsck" ] || [ ! -x "$OUT/resize2fs" ]; then
        rm -f "$OUT/mke2fs" "$OUT/e2fsck" "$OUT/resize2fs"
        rm -rf "$EW" && mkdir -p "$EW"
        tar -xJf "$E2FSPROGS_TAR" -C "$EW"
        ED=$(find "$EW" -mindepth 1 -maxdepth 1 -type d | head -n 1)
        WRAP=$EW/zig-arm-cc
        printf '#!/bin/sh\nexec "%s" cc %s "$@"\n' "$ZIG" "$TARGET" > "$WRAP"
        chmod 755 "$WRAP"
        ARW=$EW/zig-ar
        printf '#!/bin/sh\nexec "%s" ar "$@"\n' "$ZIG" > "$ARW"
        chmod 755 "$ARW"
        RANW=$EW/zig-ranlib
        printf '#!/bin/sh\nexec "%s" ranlib "$@"\n' "$ZIG" > "$RANW"
        chmod 755 "$RANW"
        ( cd "$ED" && \
          ac_cv_func_lseek64=yes CC="$WRAP" AR="$ARW" RANLIB="$RANW" \
          CFLAGS="-O2 -D_LARGEFILE64_SOURCE" LDFLAGS="-static" PKG_CONFIG="" \
          ./configure --host=arm-linux-musleabihf --disable-nls --disable-fuse2fs \
            --disable-defrag --disable-imager --disable-debugfs --disable-uuidd \
            --disable-tdb --disable-fsck --disable-e2initrd-helper --disable-elf-shlibs \
            --without-libarchive >"$EW/configure.log" 2>&1 && \
          make -j4 libs >"$EW/make.log" 2>&1 && \
          make -j4 -C misc mke2fs.static >>"$EW/make.log" 2>&1 && \
          make -j4 -C e2fsck e2fsck.static >>"$EW/make.log" 2>&1 && \
          make -j4 -C resize resize2fs >>"$EW/make.log" 2>&1 )
        "$ZIG" objcopy --strip-all "$ED/misc/mke2fs.static" "$OUT/mke2fs"
        "$ZIG" objcopy --strip-all "$ED/e2fsck/e2fsck.static" "$OUT/e2fsck"
        "$ZIG" objcopy --strip-all "$ED/resize/resize2fs" "$OUT/resize2fs"
    fi
else
    echo "[4/5] skipping e2fsprogs (set E2FSPROGS_TAR to build static mke2fs/e2fsck/resize2fs)"
fi

echo "[5/5] done"
chmod 755 "$OUT"/*
ls -lh "$OUT"
