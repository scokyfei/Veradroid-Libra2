#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Initialize or upgrade the ext4 system image (veradroid-sys.img) on Kobo Libra 2
# from a clean VeraDroid legacy rootfs.tar.gz + scrubbed user0 seed.
#
# Usage:
#   sh init-sysimg.sh <rootfs.tar.gz> [size_mb=2048]          (fresh install; preserves /data if img exists)
#   sh init-sysimg.sh --upgrade-rootfs <rootfs.tar.gz>        (replace rootfs only, keep all /data & settings)
set -eu

VD=${VD:-$(cd "$(dirname "$0")/.." && pwd)}
VD_COMMON_HELPERS_ONLY=1
. "$VD/boot/lib/common.sh"
unset VD_COMMON_HELPERS_ONLY
UPGRADE_ONLY=0
if [ "${1:-}" = "--upgrade-rootfs" ]; then
    UPGRADE_ONLY=1
    shift
fi

ROOTFS_TAR=${1:?usage: init-sysimg.sh [--upgrade-rootfs] <rootfs.tar.gz> [size_mb]}
SIZE_MB=${2:-2048}
IMG=$VD/veradroid-sys.img
MP=$VD/sys

[ -f "$ROOTFS_TAR" ] || { echo "init-sysimg: missing $ROOTFS_TAR" >&2; exit 2; }
[ -x "$VD/bin/mke2fs" ] || { echo "init-sysimg: missing $VD/bin/mke2fs" >&2; exit 2; }

# Ensure not mounted
if grep -q " $MP " /proc/mounts; then
    echo "init-sysimg: $MP is mounted, stop VeraDroid first" >&2
    exit 1
fi

mkdir -p "$MP" "$VD/logs" "$VD/apps" "$VD/fonts" "$VD/screensaver" "$VD/state" "$VD/update"

FRESH_IMG=0
if [ ! -f "$IMG" ]; then
    if [ "$UPGRADE_ONLY" = 1 ]; then
        echo "init-sysimg: --upgrade-rootfs requested but $IMG does not exist" >&2
        exit 2
    fi
    # Require SIZE_MB + 256 MB free on /mnt/onboard before allocating
    free_mb=$(df -kP /mnt/onboard 2>/dev/null | awk 'NR==2 { printf "%d", $4 / 1024 }')
    need_mb=$((SIZE_MB + 256))
    if [ -n "$free_mb" ] && [ "$free_mb" -lt "$need_mb" ] 2>/dev/null; then
        echo "init-sysimg: insufficient space on /mnt/onboard (${free_mb}MB free, need ${need_mb}MB)" >&2
        exit 21
    fi
    FRESH_IMG=1
    echo "[init-sysimg] allocating ${SIZE_MB}MB ext4 image at $IMG ..."
    dd if=/dev/zero of="$IMG.tmp" bs=1048576 count=0 seek="$SIZE_MB" 2>/dev/null || \
        dd if=/dev/zero of="$IMG.tmp" bs=1048576 count="$SIZE_MB"
    echo "[init-sysimg] formatting ext4 ..."
    "$VD/bin/mke2fs" -t ext4 -F -q -L veradroid -O ^metadata_csum,^64bit "$IMG.tmp"
    mv -f "$IMG.tmp" "$IMG"
fi

# Journal replay / corruption check BEFORE any rw mount. A brand-new image was
# just formatted by mke2fs (FRESH_IMG=1), but every existing image (upgrade or
# non-upgrade mode) preserves /data and is rw-mounted, so it must be checked.
# e2fsck -p exits 0/1 when clean or corrected; >=4 means it could not fix it.
if [ "$FRESH_IMG" = 0 ] && [ -x "$VD/bin/e2fsck" ]; then
    fsck_rc=0
    "$VD/bin/e2fsck" -p "$IMG" >>"$VD/logs/fsck.log" 2>&1 || fsck_rc=$?
    echo "-- $(date) init-sysimg e2fsck rc=$fsck_rc" >>"$VD/logs/fsck.log"
    if [ "$fsck_rc" -ge 4 ]; then
        echo "init-sysimg: e2fsck -p failed (rc=$fsck_rc); refusing to rw-mount $IMG" >&2
        exit 4
    fi
fi

echo "[init-sysimg] mounting $IMG -> $MP ..."
mount -t ext4 -o loop,rw,noatime "$IMG" "$MP"
ROOTFS_SWAPPED=0
# Clean a half-extracted rootfs.new before sync/umount. A failure after the new
# rootfs was moved into place is post-swap: report the distinct exit code 23 so
# veradroid.sh keeps the tarball and refuses to boot the half-configured image.
trap 'rc=$?; rm -rf "$MP/rootfs.new" 2>/dev/null || true; sync; umount "$MP" 2>/dev/null || umount -l "$MP" 2>/dev/null || true; if [ "$rc" -ne 0 ] && [ "$ROOTFS_SWAPPED" = 1 ]; then exit 23; fi' EXIT

for rel in media/0/Books local/tmp cache; do
    safe_path_no_symlink "$MP/data" "$rel" || {
        echo "init-sysimg: unsafe data path $rel" >&2
        exit 3
    }
done

# Recover an interrupted swap before extracting again.
if [ -e "$MP/rootfs.old" ] && [ ! -e "$MP/rootfs" ]; then
    mv "$MP/rootfs.old" "$MP/rootfs"
fi

# Refuse a rootfs upgrade that cannot possibly fit, BEFORE touching the existing
# rootfs. The check runs inside the mounted ext4 so it measures the real target.
if [ "$UPGRADE_ONLY" = 1 ]; then
    free_mb=$(df -kP "$MP" 2>/dev/null | awk 'NR==2 {print int($4 / 1024)}')
    ROOTFS_MIN_FREE_MB=${ROOTFS_MIN_FREE_MB:-220}
    case "$free_mb" in
        ''|*[!0-9]*) ;;
        *)
            if [ "$free_mb" -lt "$ROOTFS_MIN_FREE_MB" ]; then
                echo "init-sysimg: insufficient space inside $IMG for rootfs upgrade (${free_mb}MB free, need ${ROOTFS_MIN_FREE_MB}MB)" >&2
                exit 22
            fi
            ;;
    esac
fi

echo "[init-sysimg] extracting $ROOTFS_TAR ..."
rm -rf "$MP/rootfs.new"
mkdir -p "$MP/rootfs.new"
tar -xzf "$ROOTFS_TAR" -C "$MP/rootfs.new"
for required in init system/build.prop system/bin/sh; do
    if [ ! -e "$MP/rootfs.new/$required" ]; then
        echo "init-sysimg: invalid rootfs (missing /$required)" >&2
        rm -rf "$MP/rootfs.new"
        exit 3
    fi
done
rm -rf "$MP/rootfs.old"
# Mark the sha as pending BEFORE the swap. A power cut after this point leaves
# have_sha=pending (non-empty, non-matching), so veradroid.sh/install.sh can
# never take the legacy [ -z "$have_sha" ] shortcut and delete rootfs.tar.gz.
if [ "$UPGRADE_ONLY" = 1 ] || [ -e "$MP/rootfs" ]; then
    if ! { echo "pending" > "$MP/rootfs.sha256" && sync; }; then
        exit 3
    fi
fi
if [ -e "$MP/rootfs" ]; then mv "$MP/rootfs" "$MP/rootfs.old"; fi
if mv "$MP/rootfs.new" "$MP/rootfs"; then
    ROOTFS_SWAPPED=1
else
    if [ -e "$MP/rootfs.old" ]; then mv "$MP/rootfs.old" "$MP/rootfs"; fi
    exit 3
fi
rm -rf "$MP/rootfs.old"

# Prepare /data skeleton and seed user0 ONLY if fresh (never clobber existing user data)
mkdir -p "$MP/data/system/users/0" "$MP/data/media/0/Books" "$MP/data/local/tmp" "$MP/data/cache"
chmod 777 "$MP/data/media" "$MP/data/media/0" "$MP/data/media/0/Books" 2>/dev/null || true
# Apps only need read + traverse; keep ctl/font/skia staging root-owned and 0755.
chown 0:0 "$MP/data/local/tmp" 2>/dev/null && chmod 755 "$MP/data/local/tmp" 2>/dev/null || true

if [ -d "$VD/seed/user0" ] && [ ! -f "$MP/data/system/users/0/settings_global.xml" ]; then
    echo "[init-sysimg] seeding clean Android user 0 settings ..."
    cp -a "$VD/seed/user0"/* "$MP/data/system/users/0/"
    # Generate a unique random 16-hex android_id per device instead of reusing a static seed ID
    if [ -f "$MP/data/system/users/0/settings_secure.xml" ] && [ -r /dev/urandom ]; then
        new_aid=$(dd if=/dev/urandom bs=8 count=1 2>/dev/null | od -An -v -tx1 | tr -d ' \n' | cut -c1-16)
        if [ "${#new_aid}" = 16 ]; then
            sed -i "s/\(name=\"android_id\" value=\"\)[0-9a-fA-F]*\"/\1${new_aid}\"/" \
                "$MP/data/system/users/0/settings_secure.xml" 2>/dev/null || true
        fi
    fi
    chown -R 1000:1000 "$MP/data/system/users/0" 2>/dev/null || true
fi
if [ -f "$VD/seed/user0.xml" ] && [ ! -f "$MP/data/system/users/0.xml" ]; then
    cp -a "$VD/seed/user0.xml" "$MP/data/system/users/0.xml"
    chown 1000:1000 "$MP/data/system/users/0.xml" 2>/dev/null || true
fi

# On rootfs upgrade, clear stale dalvik-cache so ART cleanly re-dexopts against the new system image
if [ "$UPGRADE_ONLY" = 1 ] || [ "$FRESH_IMG" = 0 ]; then
    rm -rf "$MP/data/dalvik-cache/arm/"* "$MP/data/dalvik-cache/profiles/"* 2>/dev/null || true
    echo "[init-sysimg] cleared stale dalvik-cache for rootfs upgrade"
fi
if [ "$FRESH_IMG" = 1 ] || [ "$UPGRADE_ONLY" = 1 ]; then
    touch "$VD/state/boot.dexopt.grace"
fi

# Disable `mount rootfs rootfs / ro remount` so Android init does not flip the shared ext4 loop superblock read-only
if [ -f "$MP/rootfs/init.rc" ]; then
    sed -i 's|^[[:space:]]*mount rootfs rootfs / ro remount|# disabled for kobo shared loop: &|' "$MP/rootfs/init.rc"
fi

# Install hwcomposer.kindle.so into rootfs
if [ -f "$VD/bin/hwcomposer.kindle.so" ] && [ -d "$MP/rootfs/system/lib/hw" ]; then
    cp "$VD/bin/hwcomposer.kindle.so" "$MP/rootfs/system/lib/hw/hwcomposer.kindle.so"
    chmod 644 "$MP/rootfs/system/lib/hw/hwcomposer.kindle.so"
fi

# Record rootfs SHA-256 so future boots know whether rootfs.tar.gz is already installed
if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$ROOTFS_TAR" | awk '{print $1}' > "$MP/rootfs.sha256" 2>/dev/null || true
fi

echo "libra2" > "$MP/model"
[ -f "$VD/VERSION" ] && cp "$VD/VERSION" "$MP/version" 2>/dev/null || true
echo "[init-sysimg] done! $(df -h "$MP" | tail -1)"
sync
