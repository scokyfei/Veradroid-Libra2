#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Outer recovery launcher for VeraDroid on Kobo Libra 2.
#
# This file lives at $VD/launch.sh, OUTSIDE $VD/boot/, so an interrupted
# boot/ swap (localupdate.sh moves boot -> state/update.stage/boot.old before
# installing boot.new) can never remove the entry point itself.  On every
# launch it repairs a missing/incomplete boot/ directory and rolls back a
# half-applied upgrade before handing control to boot/veradroid.sh.
VD=${VD:-$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)}
W=${W:-/tmp/veradroid}
INPROG=$VD/state/upgrade.in_progress
STAGE=$VD/state/update.stage
BAK=$VD/state/upgrade.bak

lgl() {
    [ -d "$VD/logs" ] || mkdir -p "$VD/logs" 2>/dev/null || true
    echo "[$(date '+%F %T')] $*" 2>/dev/null >> "$VD/logs/launch.log" || true
}

# Never race a live installer or boot: another launch already owns boot/.
_l_live=
for _l_pf in "$W/localupdate.lock/pid" "$W/starting/pid"; do
    _l_p=$(cat "$_l_pf" 2>/dev/null || true)
    case "$_l_p" in ''|*[!0-9]*|0|1) _l_p= ;; esac
    [ -n "$_l_p" ] && [ "$_l_p" -gt 1 ] 2>/dev/null || _l_p=
    if [ -n "$_l_p" ] && kill -0 "$_l_p" 2>/dev/null; then
        _l_live=$_l_p
        break
    fi
done
if [ -n "$_l_live" ]; then
    lgl "launch: install/boot already in progress (pid $_l_live)"
    exit 0
fi

# Keep this predicate identical to localupdate.sh's boot_complete(): a usable
# boot/ tree must also be syntactically valid (truncated writes must not pass).
boot_complete() {
    [ -n "$1" ] &&
        [ -f "$1/veradroid.sh" ] &&
        [ -f "$1/lib/common.sh" ] &&
        [ -f "$1/lib/localupdate.sh" ] &&
        sh -n "$1/veradroid.sh" 2>/dev/null &&
        sh -n "$1/lib/common.sh" 2>/dev/null &&
        sh -n "$1/lib/localupdate.sh" 2>/dev/null
}

# Restore boot/ from the first complete candidate (stage boot.old, then $BAK).
if ! boot_complete "$VD/boot"; then
    _l_cand=
    for _l_try in "$STAGE/boot.old" "$BAK/boot"; do
        if boot_complete "$_l_try"; then
            _l_cand=$_l_try
            break
        fi
    done
    if [ -n "$_l_cand" ]; then
        if rm -rf "$VD/boot" &&
            mkdir -p "$VD/boot" &&
            cp -rf "$_l_cand/." "$VD/boot/" &&
            chmod 755 "$VD/boot/"*.sh 2>/dev/null &&
            sync; then
            lgl "recovered interrupted boot swap from $_l_cand"
        else
            lgl "failed to restore $VD/boot from $_l_cand"
        fi
    else
        lgl "boot/ is incomplete and no complete boot.old/upgrade.bak candidate exists"
    fi
fi

# A half-applied upgrade must be rolled back on the next tap, before Android
# starts, so the user always boots a complete (old or new) payload. If boot/ is
# too broken to run its own updater, retry once with the backup's updater.
if [ -f "$INPROG" ]; then
    lgl "upgrade.in_progress present; running localupdate.sh recover"
    _l_rec=1
    if [ -f "$VD/boot/lib/localupdate.sh" ]; then
        _l_rec=0
        sh "$VD/boot/lib/localupdate.sh" recover --quiet || _l_rec=$?
    fi
    if { [ "$_l_rec" != 0 ] || [ -f "$INPROG" ]; } && [ -f "$BAK/boot/lib/localupdate.sh" ]; then
        lgl "retrying recovery with upgrade.bak/boot/lib/localupdate.sh"
        VD="$VD" sh "$BAK/boot/lib/localupdate.sh" recover --quiet || lgl "backup recover failed"
    fi
    [ "$_l_rec" = 0 ] || lgl "localupdate.sh recover returned rc=$_l_rec (backup preserved)"
    if [ -f "$INPROG" ]; then
        lgl "ERROR: recovery failed; refusing to boot a half-applied upgrade"
        if [ -x "$VD/bin/fbink" ]; then
            _l_font=
            for _l_f in "$VD/fonts/"*.ttf /mnt/onboard/fonts/*.ttf \
                /usr/local/Kobo/fonts/*.ttf \
                /usr/local/Trolltech/QtEmbedded-4.6.2-arm/lib/fonts/*.ttf; do
                [ -f "$_l_f" ] && [ -r "$_l_f" ] && { _l_font=$_l_f; break; }
            done
            if [ -n "$_l_font" ]; then
                "$VD/bin/fbink" -q -c -m -M -t "regular=$_l_font,px=38" \
                    "VeraDroid：上次升级中断恢复失败，请通过 USB 重装或检查 logs/localupdate.log" 2>/dev/null || true
            else
                "$VD/bin/fbink" -q -c -m -M \
                    "VeraDroid: upgrade recovery failed. Reinstall via USB or check logs/localupdate.log" 2>/dev/null || true
            fi
        fi
        exit 1
    fi
fi

exec sh "$VD/boot/veradroid.sh" "$@"
