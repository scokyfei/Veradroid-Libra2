#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Offline maintenance script (run when VeraDroid is stopped, or live into staging dir):
# Rebuilds /system/framework/arm/boot*.{art,oat} and /system/framework/oat/arm/services.odex
# without ART 7.0's forced debuggable flag (--non-debuggable, cortex-a9) into
# $SYS/veradroid/boot-nodebug/ so framework methods can be inlined across calls.
# container.sh automatically bind-mounts the rebuilt files on the next VeraDroid start.
set -eu

VD=${VD:-$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)}
SYS=$VD/sys
PARENT=$SYS/veradroid
OUT=$PARENT/boot-nodebug

secure_dir() {
    [ -d "$1" ] && [ ! -L "$1" ] || return 1
    case "$(stat -c '%u:%a' "$1" 2>/dev/null)" in
        0:*[0145][0145]) return 0 ;;
        *) return 1 ;;
    esac
}

JARS="core-oj core-libart conscrypt okhttp core-junit bouncycastle ext framework telephony-common voip-common ims-common apache-xml org.apache.http.legacy.boot"

# Locate container root (either running /proc/$ZPID/root or offline mount)
ZPID=$(ps | grep "zygote" | grep -v grep | awk '{print $1}' | head -n 1 || true)
if [ -n "$ZPID" ] && [ -d "/proc/$ZPID/root/system/framework" ]; then
    R=/proc/$ZPID/root
    DEX2OAT_MODE=ashell
elif [ -d "/tmp/veradroid/mnt/system/framework" ]; then
    R=/tmp/veradroid/mnt
    DEX2OAT_MODE=chroot
    [ -x "$R/system/bin/dex2oat" ] || {
        echo "compile-boot-nodebug: offline root $R has no executable /system/bin/dex2oat" >&2
        exit 2
    }
else
    echo "compile-boot-nodebug: container root not mounted" >&2
    exit 2
fi

# Online: enter the live container through ashell.sh (needs zygote). Offline: the root is
# only mounted at /tmp/veradroid/mnt, so chroot into it and run dex2oat directly.
run_dex2oat() {
    if [ "$DEX2OAT_MODE" = chroot ]; then
        ANDROID_ROOT=/system ANDROID_DATA=/data ANDROID_STORAGE=/storage \
            chroot "$R" /system/bin/dex2oat "$@"
    else
        sh "$VD/boot/ashell.sh" "nice -n 10 /system/bin/dex2oat $*"
    fi
}

for j in $JARS; do
    [ -f "$R/system/framework/$j.jar" ] || { echo "compile-boot-nodebug: missing $j.jar" >&2; exit 3; }
done

umask 022
if [ ! -e "$PARENT" ] && [ ! -L "$PARENT" ]; then mkdir -m 0755 "$PARENT"; fi
secure_dir "$PARENT" || { echo "compile-boot-nodebug: unsafe $PARENT" >&2; exit 3; }
if [ -e "$OUT" ] || [ -L "$OUT" ]; then
    secure_dir "$OUT" || { echo "compile-boot-nodebug: unsafe $OUT" >&2; exit 3; }
fi
OUT_NEW=$(mktemp -d "$PARENT/boot-nodebug.new.XXXXXX")
MOUNTED_PROC=0
MOUNTED_DEV=0
MOUNTED_DATA=0
offline_mount_cleanup() {
    [ "$MOUNTED_DATA" = 1 ] && umount "$R/data" 2>/dev/null || true
    [ "$MOUNTED_DEV" = 1 ] && umount "$R/dev" 2>/dev/null || true
    [ "$MOUNTED_PROC" = 1 ] && umount "$R/proc" 2>/dev/null || true
}
trap 'offline_mount_cleanup; rm -rf "$OUT_NEW"' EXIT
trap 'exit 1' HUP INT TERM
secure_dir "$OUT_NEW"

# Pass the root-owned staging directory into the chroot through an inherited fd.
exec 8<"$OUT_NEW"
DEX_OUT=/proc/self/fd/8

# Offline chroot has no /proc or /dev yet, but dex2oat needs /proc/self/fd/8 for the
# staging dir and /dev for its random/sync devices. Mount only what is missing and
# unmount exactly those mounts in the EXIT trap (never a pre-existing host mount).
if [ "$DEX2OAT_MODE" = chroot ]; then
    mkdir -p "$R/proc" "$R/dev" 2>/dev/null || {
        echo "compile-boot-nodebug: cannot create $R/proc and $R/dev" >&2
        exit 3
    }
    if ! awk -v t="$R/proc" '$2 == t { f = 1 } END { exit !f }' /proc/mounts 2>/dev/null; then
        mount -t proc proc "$R/proc" || {
            echo "compile-boot-nodebug: cannot mount proc on $R/proc" >&2
            exit 3
        }
        MOUNTED_PROC=1
    fi
    if ! awk -v t="$R/dev" '$2 == t { f = 1 } END { exit !f }' /proc/mounts 2>/dev/null; then
        mount --bind /dev "$R/dev" || {
            echo "compile-boot-nodebug: cannot bind /dev on $R/dev" >&2
            exit 3
        }
        MOUNTED_DEV=1
    fi
    if [ -d "$SYS/data" ] &&
        ! awk -v t="$R/data" '$2 == t { f = 1 } END { exit !f }' /proc/mounts 2>/dev/null; then
        mkdir -p "$R/data" 2>/dev/null || {
            echo "compile-boot-nodebug: cannot create $R/data" >&2
            exit 3
        }
        mount --bind "$SYS/data" "$R/data" || {
            echo "compile-boot-nodebug: cannot bind $SYS/data on $R/data" >&2
            exit 3
        }
        MOUNTED_DATA=1
    fi
fi

# Extract dex2oat command-line base address from existing boot.oat (default 0x30000000 on VeraDroid)
BASE_ADDR=$(dd if="$R/system/framework/arm/boot.oat" bs=8192 count=1 2>/dev/null | tr '\0 ' '\n\n' | grep -a '^--base=' | head -n 1 || true)
[ -n "$BASE_ADDR" ] || BASE_ADDR="--base=0x30000000"

SRC_DIR=${SRC_DIR:-/system/framework}
if [ -d "$SYS/data/local/tmp/boot-src" ] && [ -s "$SYS/data/local/tmp/boot-src/framework.jar" ]; then
    SRC_DIR=/data/local/tmp/boot-src
fi

# Guard against dex-stripped ROMs (e.g. 304-byte framework.jar with no classes.dex):
# Android 7.1.1 OAT embeds quickened DEX which cannot be fed directly back to dex2oat.
FW_SIZE=$(wc -c < "$R$SRC_DIR/framework.jar" 2>/dev/null || echo 0)
if [ "$FW_SIZE" -lt 100000 ]; then
    echo "compile-boot-nodebug: $SRC_DIR/framework.jar is dex-stripped (${FW_SIZE} bytes)." >&2
    echo "compile-boot-nodebug: provide unstripped AOSP javalib.jar files in \$SYS/data/local/tmp/boot-src/ (or rebuild AOSP without --debuggable)." >&2
    exit 5
fi

DEX_ARGS=
LOC_ARGS=
for j in $JARS; do
    DEX_ARGS="$DEX_ARGS --dex-file=$SRC_DIR/$j.jar"
    LOC_ARGS="$LOC_ARGS --dex-location=/system/framework/$j.jar"
done

PRELOAD_ARG=
[ -f "$R/system/etc/preloaded-classes" ] && PRELOAD_ARG="--image-classes=/system/etc/preloaded-classes"
COMPILED_ARG=
[ -f "$R/system/etc/compiled-classes" ] && COMPILED_ARG="--compiled-classes=/system/etc/compiled-classes"

echo "compile-boot-nodebug: building non-debuggable boot image ($BASE_ADDR, cortex-a9, src=$SRC_DIR) ..."
run_dex2oat \
    --runtime-arg -Xms64m --runtime-arg -Xmx64m \
    $PRELOAD_ARG $COMPILED_ARG \
    $DEX_ARGS $LOC_ARGS \
    --oat-file="$DEX_OUT/boot.oat" \
    --oat-location=/system/framework/arm/boot.oat \
    --image="$DEX_OUT/boot.art" \
    $BASE_ADDR --instruction-set=arm --instruction-set-variant=cortex-a9 \
    --android-root=/system --include-patch-information \
    --runtime-arg -Xnorelocate --no-generate-debug-info \
    --multi-image --no-inline-from=core-oj.jar --compile-pic \
    --compiler-filter=speed --swap-file="$DEX_OUT/dex2oat.swap" -j1

rm -f "$OUT_NEW/dex2oat.swap"
[ -s "$OUT_NEW/boot.oat" ] && [ -s "$OUT_NEW/boot.art" ] || { echo "compile-boot-nodebug: boot.oat build failed" >&2; exit 4; }

for sj in services wifi-service; do
    if [ -s "$R$SRC_DIR/$sj.jar" ]; then
        echo "compile-boot-nodebug: compiling $sj.odex against new boot.art ..."
        run_dex2oat \
            --runtime-arg -Xms32m --runtime-arg -Xmx64m \
            --boot-image="$DEX_OUT/boot.art" \
            --dex-file="$SRC_DIR/$sj.jar" --dex-location="/system/framework/$sj.jar" \
            --oat-file="$DEX_OUT/$sj.odex" \
            --instruction-set=arm --instruction-set-variant=cortex-a9 \
            --android-root=/system --no-generate-debug-info \
            --compiler-filter=speed --swap-file="$DEX_OUT/dex2oat.swap" -j1
        rm -f "$OUT_NEW/dex2oat.swap"
    fi
done

chmod 644 "$OUT_NEW"/boot*.art "$OUT_NEW"/boot*.oat "$OUT_NEW"/*.odex 2>/dev/null || true
chmod 0755 "$OUT_NEW"
rm -rf "$OUT"
mv "$OUT_NEW" "$OUT"
echo "compile-boot-nodebug: ready in $OUT (will be bind-mounted on next VeraDroid restart)"
