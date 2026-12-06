# SPDX-License-Identifier: GPL-3.0-or-later
# Load Kobo Libra 2 4.1.15 out-of-tree kernel modules (binder, zsmalloc, zram, madvise, pagecache).
# Kobo Libra 2's stock 4.1.15 kernel is CONFIG_MODVERSIONS=y: Linux validates
# exported symbol CRCs and the ABI suffix (SMP/preempt/modversions/ARMv7). The
# fallback is restricted to the 4.1.15 series because binder_linux.ko and
# kobo_madvise.ko resolve internal 4.1.15 mm/fd helpers (e.g. zap_page_range,
# __alloc_fd) through kallsyms_lookup_name, which do not exist in other kernel
# series.

kmod_dir() {
    if [ -L "$VD/kmod" ]; then
        return 1
    fi

    rel=$(uname -r 2>/dev/null) || rel=

    # Fast path: modules bundled for this exact kernel release.
    case "$rel" in
        ''|*/*|*..*) ;;
        *)
            if [ ! -L "$VD/kmod/$rel" ] &&
                [ -f "$VD/kmod/$rel/binder_linux.ko" ]; then
                echo "$VD/kmod/$rel"
                return 0
            fi
            ;;
    esac

    # The fallback modules target 4.1.15 internals; never load them elsewhere.
    case "$rel" in
        4.1.15|4.1.15-*) ;;
        *) return 1 ;;
    esac

    base=$VD/kmod/4.1.15-00868-g58a2758be07
    if [ -d "$base" ] && [ ! -L "$base" ] && [ -f "$base/binder_linux.ko" ]; then
        echo "$base"
        return 0
    fi
    for d in "$VD/kmod"/4.1.15-*; do
        [ -d "$d" ] || continue
        if [ -L "$d" ]; then continue; fi
        if [ -f "$d/binder_linux.ko" ]; then
            echo "$d"
            return 0
        fi
    done
    return 1
}

kmod_load_one() { # mod_name ko_path [args...]
    m=$1; ko=$2; shift 2
    [ -f "$ko" ] || return 0
    grep -q "^$m " /proc/modules && return 0
    if insmod "$ko" "$@" 2>>"$LOG"; then
        t "kmod: loaded $m (${ko##*/})"
    else
        t "kmod: insmod ${ko##*/} failed"
        return 1
    fi
}

kmod_load() {
    rel=$(uname -r 2>/dev/null || echo unknown)
    d=$(kmod_dir) || { t "kmod: no modules found for kernel $rel"; return 1; }
    t "kmod: using $d (kernel $rel)"
    if [ "$d" != "$VD/kmod/$rel" ]; then
        t "kmod: WARNING unverified 4.1.15 kernel $rel; using fallback modules from $d"
    fi
    # 1. Binder IPC (/dev/binder)
    if ! grep -qw binder /proc/misc 2>/dev/null; then
        kmod_load_one binder_linux "$d/binder_linux.ko" || return 1
    fi
    if [ ! -c /dev/binder ]; then
        minor=$(awk '$2=="binder"{print $1}' /proc/misc 2>/dev/null)
        [ -n "$minor" ] && mknod /dev/binder c 10 "$minor" && t "kmod: mknod /dev/binder (10:$minor)"
    fi
    chmod 666 /dev/binder 2>/dev/null || true
    [ -c /dev/binder ] || { t "kmod: /dev/binder missing after insmod"; return 1; }

    # 2. Compressed swap (kobo_zsmalloc + kobo_zram)
    if [ ! -e /sys/block/zram0 ]; then
        kmod_load_one kobo_zsmalloc "$d/kobo_zsmalloc.ko" || true
        kmod_load_one kobo_zram "$d/kobo_zram.ko" || true
    fi

    # 3. kobo_madvise (/dev/kobo_madvise) — required by ART RosAlloc on stock 4.1.15 (CONFIG_ADVISE_SYSCALLS=n)
    if ! grep -qw kobo_madvise /proc/misc 2>/dev/null; then
        kmod_load_one kobo_madvise "$d/kobo_madvise.ko" || true
    fi
    if [ ! -c /dev/kobo_madvise ]; then
        minor=$(awk '$2=="kobo_madvise"{print $1}' /proc/misc 2>/dev/null)
        [ -n "$minor" ] && mknod /dev/kobo_madvise c 10 "$minor" && t "kmod: mknod /dev/kobo_madvise (10:$minor)"
    fi
    chmod 666 /dev/kobo_madvise 2>/dev/null || true

    # 3b. kobo_pagecache (/dev/kobo_pagecache) — drop clean vfat page cache of veradroid-sys.img (no posix_fadvise on 4.1.15)
    if ! grep -qw kobo_pagecache /proc/misc 2>/dev/null; then
        kmod_load_one kobo_pagecache "$d/kobo_pagecache.ko" || true
    fi
    if [ ! -c /dev/kobo_pagecache ]; then
        minor=$(awk '$2=="kobo_pagecache"{print $1}' /proc/misc 2>/dev/null)
        [ -n "$minor" ] && mknod /dev/kobo_pagecache c 10 "$minor" && t "kmod: mknod /dev/kobo_pagecache (10:$minor)"
    fi
    [ -c /dev/kobo_pagecache ] && chmod 600 /dev/kobo_pagecache 2>/dev/null || true

    # 4. Built-in uinput device check
    if [ ! -c /dev/uinput ]; then
        minor=$(awk '$2=="uinput"{print $1}' /proc/misc 2>/dev/null)
        [ -n "$minor" ] && mknod /dev/uinput c 10 "$minor" && t "kmod: mknod /dev/uinput (10:$minor)"
    fi
    chmod 666 /dev/uinput 2>/dev/null || true
    return 0
}
