#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Cleanly stop VeraDroid on Kobo Libra 2, unmount system image, and resume KOReader/Nickel.

VD=${VD:-$(cd "$(dirname "$0")/.." && pwd)}
export VD
. "$VD/boot/lib/common.sh"
for m in settings memory freeze framework container bt input network usb; do
    [ -f "$VD/boot/lib/$m.sh" ] && . "$VD/boot/lib/$m.sh"
done
cd / 2>/dev/null || true

STALE=; [ "$1" = "--stale" ] && STALE=1
RS=; [ -f "$W/restarting" ] && RS=1
if [ -z "$STALE" ] && [ -f "$LOG" ]; then
    echo "[$(date +%H:%M:%S)] stop.sh called (parent $PPID)" >> "$LOG"
fi

# Collect full ancestor PID chain up to PID 1 so stop.sh never kills its own caller/grandparent mid-stop.
ANCESTORS=" $$ $PPID "
_ap=$PPID
_d=0
while [ -n "$_ap" ] && [ "$_ap" -gt 1 ] && [ $_d -lt 16 ]; do
    _stat=$(cat "/proc/$_ap/stat" 2>/dev/null) || break
    _pp=$(printf '%s\n' "${_stat##*) }" | awk '{print $2}')
    case "$_pp" in ''|*[!0-9]*) break ;; esac
    [ "$_pp" -le 1 ] && break
    case "$ANCESTORS" in *" $_pp "*) break ;; esac
    ANCESTORS="$ANCESTORS$_pp "
    _ap=$_pp
    _d=$((_d + 1))
done
is_ancestor() { case "$ANCESTORS" in *" $1 "*) return 0 ;; *) return 1 ;; esac; }

if [ -z "$STALE" ]; then
    echo $$ > /tmp/veradroid-stop.pid
    trap 'rm -f /tmp/veradroid-stop.pid' EXIT
    sp=$(cat "$W/starting/pid" 2>/dev/null)
    if [ -n "$sp" ] && ! is_ancestor "$sp" && kill -0 "$sp" 2>/dev/null; then
        kill "$sp" 2>/dev/null || true
        usleep 300000
        kill -9 "$sp" 2>/dev/null || true
        rm -f "$W/starting/pid"; rmdir "$W/starting" 2>/dev/null || true
    fi
fi

android_thaw 2>/dev/null || true

ps=
for f in watchdog guard sleep cmd boot afterboot homeaot prefetch compile diagboot; do
    p=$(cat "$W/$f.pid" 2>/dev/null)
    [ -n "$p" ] || continue
    is_ancestor "$p" && continue
    for c in $(pgrep -P "$p" 2>/dev/null); do
        is_ancestor "$c" && continue
        kill "$c" 2>/dev/null && ps="$ps $c"
    done
    kill "$p" 2>/dev/null && ps="$ps $p"
done
: > "$W/compile.quit" 2>/dev/null || true
p=$(cat "$W/compile.guard" 2>/dev/null); [ -n "$p" ] && kill "$p" 2>/dev/null && ps="$ps $p"
i=0
while [ -n "$ps" ] && [ $i -lt 10 ]; do
    a=; for p in $ps; do kill -0 "$p" 2>/dev/null && a=1; done
    [ -n "$a" ] || break
    usleep 100000; i=$((i + 1))
done
for p in $ps; do kill -9 "$p" 2>/dev/null || true; done
for f in watchdog guard sleep cmd boot afterboot homeaot prefetch compile diagboot; do rm -f "$W/$f.pid"; done
rm -rf "$W/compile.quit" "$W/compile.guard" "$W/compile.lock" "$W/compile.queue" "$W/booted" "$W/pkglist.stamp" "$W/wifi.rx" "$W/wifi.busy"
# appslim 运行状态（锁 / 版本签名 / mtime）：下次开机重新做。$SYS/appslim 的恢复记录要留着！
rm -rf "$W/appslim.lock" 2>/dev/null || true
rm -f "$W/appslim.sig" "$W/appslim.mtime" 2>/dev/null || true
# 异步任务留下的锁 / 临时文件：下次启动前清掉，免得离线升级 / 网页请求一直以为有人在跑
rm -rf "$W/wa.lock."* "$W/offlineupd.lock" 2>/dev/null || true
rm -rf "$W"/saver.* 2>/dev/null || true
rm -f "$W/wa.du" "$W/wa.du.tmp".* "$W/installing" "$W/aot.pid" 2>/dev/null || true

croot=$(chroot_root)
type usb_mtp_stop >/dev/null 2>&1 && usb_mtp_stop
input_stop
display_stop

# Restore frontlight if stopped while sleeping
if [ -f "$W/sleep.fl" ]; then
    kobo_light_set "$(cat "$W/sleep.fl" 2>/dev/null)" || true
    rm -f "$W/sleep.fl"
fi

# HALL_COVER=0 only applies to VeraDroid's mem suspend; Nickel's SleepCover must always work again.
[ -w /sys/devices/platform/gpio-keys/Hall.deepslp_wake_en ] && echo 1 > /sys/devices/platform/gpio-keys/Hall.deepslp_wake_en 2>/dev/null || true

rm -f "$W/fwd.id" "$W/epd.log" "$W/pid" "$W/frozen" "$W/saver_frozen" "$W/saver_nofreeze" "$W/sleeping" "$W/wake.ts" "$W/fl.dimmed" "$W/resolv.conf" "$W/input.log" "$W/input.err" "$W/power.fifo"

# Kill all Android container processes sharing the rootfs mount
i=0
while [ $i -lt 20 ]; do
    cp=$(chroot_pids "$croot"); [ -n "$cp" ] || break
    kill -CONT $cp 2>/dev/null || true
    kill -9 $cp 2>/dev/null || true
    usleep 200000; i=$((i + 1))
done
[ -n "$(chroot_pids "$croot")" ] && t "stop: remaining container pids: $(chroot_pids "$croot" | tr '\n' ' ')"

awk -v r="$R/" 'index($2, r) == 1 { print length($2), $2 }' /proc/mounts | sort -rn | while read -r _ m; do
    umount "$m" 2>/dev/null || umount -l "$m" 2>/dev/null || true
done
awk -v d="$SYS" 'index($2, d "/") == 1 {print length($2), $2}' /proc/mounts | sort -rn | while read _ m; do
    umount -l "$m" 2>/dev/null || true
done
while grep -q " $R " /proc/mounts; do umount -l "$R" || break; done
rm -f "$W/mode"

freezer_cleanup
if [ -f "$VD/boot/lib/appprof.sh" ] && . "$VD/boot/lib/appprof.sh"; then
    if [ -f "$LOG" ]; then
        appprof_density_scrub >> "$LOG" 2>&1 || true
    else
        appprof_density_scrub || true
    fi
fi

if [ -n "$STALE" ]; then
    rm -rf "$W/kfb"
    sys_holders_kill
    storage_umount
    exit $?
fi

readahead_restore 2>/dev/null || true
dedup_stop 2>/dev/null || true
zram_restore 2>/dev/null || true
wifi_ps_restore 2>/dev/null || true
rm -f "$W/cmdline"

# Release $SYS and detach loop device BEFORE restarting Nickel/udevadm so USB mass storage can mount cleanly.
rm -rf "$W/kfb"
sys_holders_kill
storage_rc=0
storage_umount || storage_rc=$?
[ -z "$RS" ] && userstore_check stop || true
log_persist || t "stop: could not persist $LOG"
sync

if [ -n "$RS" ]; then
    rm -f "$W/restarting"
else
    framework_start
fi
[ "$storage_rc" = 0 ] || exit "$storage_rc"
echo stopped
