#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# VeraDroid for Kobo Libra 2 (N418) — CLI / SSH Installer & Upgrader.
# Automatically detects Fresh Install vs Incremental Upgrade, and configures
# both NickelMenu and KOReader entry points.
#
# Usage (run on Kobo Libra 2 via SSH):
#   sh /mnt/onboard/.adds/Veradroid-Libra2/install.sh [options]
# Options:
#   --auto            Install NickelMenu & KOReader entries if present (default)
#   --both            Install both NickelMenu & KOReader entries unconditionally
#   --nm              Install NickelMenu entry only
#   --koreader        Install KOReader plugin only
#   --size-mb <N>     Fresh image size in MB (default: 2048)
#   --force-fresh     Rebuild veradroid-sys.img from scratch (WIPES Android /data!)
set -eu

VD=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
W=/tmp/veradroid
LOCK=$W/localupdate.lock
NM_DIR=/mnt/onboard/.adds/nm
KO_DIR=/mnt/onboard/.adds/koreader
KO_PLUGINS=$KO_DIR/plugins
ENTRY_MODE=auto
SIZE_MB=2048
FORCE_FRESH=0

while [ $# -gt 0 ]; do
    case "$1" in
        --auto)        ENTRY_MODE=auto ;;
        --both)        ENTRY_MODE=both ;;
        --nm)          ENTRY_MODE=nm ;;
        --koreader)    ENTRY_MODE=koreader ;;
        --size-mb)     SIZE_MB=${2:?missing size}; shift ;;
        --force-fresh) FORCE_FRESH=1 ;;
        -h|--help)
            sed -n '2,16p' "$0" | sed 's/^# \{0,1\}//'
            exit 0 ;;
        *) echo "install.sh: unknown option: $1" >&2; exit 2 ;;
    esac
    shift
done

VD_COMMON_HELPERS_ONLY=1
. "$VD/boot/lib/common.sh"
unset VD_COMMON_HELPERS_ONLY
mkdir -p "$W"
if ! pid_lock_acquire "$LOCK" 20 10; then
    echo "ERROR: Another VeraDroid update is already running." >&2
    exit 1
fi
lock_pid=$_pl_me
trap 'pid_lock_release "$LOCK" "$lock_pid" 2>/dev/null || true' EXIT
trap 'exit 1' HUP INT TERM

echo "=== VeraDroid for Kobo Libra 2 Installer ==="
echo "Install dir: $VD"
echo "Version:     $(cat "$VD/VERSION" 2>/dev/null || echo unknown)"

# 1. Report kernel info. Do not block installation on stock firmware version:
#    Linux 4.1.15 with CONFIG_MODVERSIONS=y loads the bundled modules across
#    ABI-compatible Kobo Libra 2 firmware releases without requiring an exact
#    uname -r directory match.
KREL=$(uname -r 2>/dev/null || echo unknown)
kmod_exact=0
if [ ! -L "$VD/kmod" ] && [ ! -L "$VD/kmod/$KREL" ] &&
    [ -f "$VD/kmod/$KREL/binder_linux.ko" ]; then
    kmod_exact=1
fi
if [ "$kmod_exact" = 1 ]; then
    echo "Kernel OK:   $KREL (exact bundled modules)"
else
    kmod_fallback=0
    case "$KREL" in
        4.1.15|4.1.15-*)
            if [ ! -L "$VD/kmod" ]; then
                for kd in "$VD/kmod"/4.1.15-*; do
                    if [ -d "$kd" ] && [ ! -L "$kd" ] &&
                        [ -f "$kd/binder_linux.ko" ]; then
                        kmod_fallback=1
                        break
                    fi
                done
            fi
            ;;
    esac
    if [ "$kmod_fallback" = 1 ]; then
        echo "Kernel:      $KREL (unverified 4.1.15 release; will use bundled fallback modules at boot)"
    else
        echo "WARNING:     kernel $KREL has no matching 4.1.15 modules in $VD/kmod (install continues; boot may fail if incompatible)" >&2
    fi
fi

# 2. Stop VeraDroid safely if running (without restarting Nickel to preserve SSH/Wi-Fi)
if [ -f /tmp/veradroid/pid ] && kill -0 "$(cat /tmp/veradroid/pid 2>/dev/null)" 2>/dev/null; then
    echo "Stopping running VeraDroid safely ..."
    mkdir -p /tmp/veradroid
    touch /tmp/veradroid/restarting
    sh "$VD/boot/stop.sh" || true
    rm -f /tmp/veradroid/restarting
fi

# 3. Ensure executable permissions
chmod 755 "$VD/bin/"* "$VD/boot/"*.sh "$VD/install.sh" 2>/dev/null || true
[ -f "$VD/launch.sh" ] && chmod 755 "$VD/launch.sh" 2>/dev/null || true
mkdir -p "$VD/apps" "$VD/fonts" "$VD/logs" "$VD/screensaver" "$VD/state" "$VD/update"

# 4. Install entry points (NickelMenu & KOReader)
inst_nm=0
inst_ko=0
case "$ENTRY_MODE" in
    both)     inst_nm=1; inst_ko=1 ;;
    nm)       inst_nm=1 ;;
    koreader) inst_ko=1 ;;
    auto)
        [ -d "$NM_DIR" ] && inst_nm=1
        [ -d "$KO_DIR" ] && inst_ko=1
        # If neither directory exists yet, stage NickelMenu entry by default
        [ "$inst_nm" = 0 ] && [ "$inst_ko" = 0 ] && inst_nm=1
        ;;
esac

if [ "$inst_nm" = 1 ] && [ -f "$VD/nm/Veradroid-Libra2" ]; then
    mkdir -p "$NM_DIR"
    cp -f "$VD/nm/Veradroid-Libra2" "$NM_DIR/Veradroid-Libra2.tmp"
    mv -f "$NM_DIR/Veradroid-Libra2.tmp" "$NM_DIR/Veradroid-Libra2"
    echo "Entry OK:    NickelMenu -> $NM_DIR/Veradroid-Libra2"
fi

if [ "$inst_ko" = 1 ] && [ -d "$VD/koplugin/Veradroid-Libra2.koplugin" ]; then
    plugin=$KO_PLUGINS/Veradroid-Libra2.koplugin
    if [ -e "$plugin.old" ] && [ ! -e "$plugin" ]; then
        mv -f "$plugin.old" "$plugin"
    fi
    rm -rf "$plugin.new"
    mkdir -p "$plugin.new"
    cp -rf "$VD/koplugin/Veradroid-Libra2.koplugin/." "$plugin.new/"
    rm -rf "$plugin.old"
    if [ -e "$plugin" ]; then
        mv -f "$plugin" "$plugin.old"
    fi
    if ! mv -f "$plugin.new" "$plugin"; then
        if [ -e "$plugin.old" ]; then mv -f "$plugin.old" "$plugin"; fi
        exit 1
    fi
    rm -rf "$plugin.old"
    echo "Entry OK:    KOReader   -> $plugin"
fi

# 5. Fresh install vs Incremental upgrade
IMG=$VD/veradroid-sys.img
if [ "$FORCE_FRESH" = 1 ] && [ -f "$IMG" ]; then
    echo "Removing existing $IMG (--force-fresh) ..."
    rm -f "$IMG"
fi

if [ ! -f "$IMG" ]; then
    echo "Mode:        FRESH INSTALL"
    if [ ! -f "$VD/rootfs.tar.gz" ]; then
        echo "ERROR: Fresh install requires $VD/rootfs.tar.gz (please use the -full.zip package)." >&2
        exit 2
    fi
    sh "$VD/boot/init-sysimg.sh" "$VD/rootfs.tar.gz" "$SIZE_MB"
    rm -f "$VD/rootfs.tar.gz"
    echo "Fresh install complete! Launch from NickelMenu or KOReader."
else
    echo "Mode:        INCREMENTAL UPGRADE (preserving existing $IMG & all user data)"
    if [ -f "$VD/rootfs.tar.gz" ]; then
        # Check whether rootfs changed. Never delete the tarball unless the probe
        # succeeded (or a verified upgrade completed): it may be the only copy.
        want_sha=$(sha256sum "$VD/rootfs.tar.gz" 2>/dev/null | awk '{print $1}')
        have_sha=
        probe_ok=0
        legacy_ok=0
        fsck_ok=1
        sys_mounted=0
        if [ -f "${MOUNTS_FILE:-/proc/mounts}" ] &&
            awk -v m="$VD/sys" '$2 == m { found = 1 } END { exit !found }' \
                "${MOUNTS_FILE:-/proc/mounts}" 2>/dev/null; then
            sys_mounted=1
        fi
        if [ "$sys_mounted" = 1 ]; then
            echo "WARNING: $VD/sys is still mounted; skipping e2fsck/probe and keeping $VD/rootfs.tar.gz untouched." >&2
        else
            if [ -x "$VD/bin/e2fsck" ]; then
                fsck_rc=0
                "$VD/bin/e2fsck" -p "$IMG" >/dev/null 2>&1 || fsck_rc=$?
                if [ "$fsck_rc" -ge 4 ]; then
                    echo "WARNING: e2fsck -p failed on $IMG (rc=$fsck_rc); skipping rootfs probe." >&2
                    fsck_ok=0
                fi
            fi
            if [ "$fsck_ok" = 1 ] && mount -t ext4 -o loop,ro "$IMG" "$VD/sys" 2>/dev/null; then
                probe_ok=1
                have_sha=$(cat "$VD/sys/rootfs.sha256" 2>/dev/null | tr -cd '0-9a-f')
                if [ -e "$VD/sys/rootfs/init" ]; then
                    legacy_ok=1
                fi
                umount "$VD/sys" 2>/dev/null || true
            fi
        fi
        if [ "$probe_ok" = 0 ]; then
            [ "$sys_mounted" = 1 ] ||
                echo "WARNING: could not probe $IMG; keeping $VD/rootfs.tar.gz for a later retry." >&2
        elif [ -n "$want_sha" ] && [ -n "$have_sha" ] && [ "$want_sha" != "$have_sha" ]; then
            echo "Detected updated rootfs.tar.gz — upgrading rootfs while keeping /data ..."
            if sh "$VD/boot/init-sysimg.sh" --upgrade-rootfs "$VD/rootfs.tar.gz"; then
                rm -f "$VD/rootfs.tar.gz"
            else
                echo "WARNING: rootfs upgrade failed; keeping $VD/rootfs.tar.gz for a later retry." >&2
            fi
        elif { [ -n "$want_sha" ] && [ -n "$have_sha" ] && [ "$want_sha" = "$have_sha" ]; } ||
            { [ -z "$have_sha" ] && [ "$legacy_ok" = 1 ]; }; then
            echo "Android rootfs unchanged — keeping existing system image and /data."
            rm -f "$VD/rootfs.tar.gz"
        else
            echo "WARNING: Android rootfs state is inconclusive; keeping $VD/rootfs.tar.gz for a later retry." >&2
        fi
    fi
    echo "Incremental upgrade complete! Launch from NickelMenu or KOReader."
fi
sync
