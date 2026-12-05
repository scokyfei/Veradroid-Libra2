#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Cleanly stop VeraDroid on Kobo Libra 2, unmount system image, and resume KOReader/Nickel.

VD=${VD:-$(cd "$(dirname "$0")/.." && pwd)}
export VD
. "$VD/boot/lib/common.sh"
for m in settings memory freeze framework container bt input network usb energy; do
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

# A stale $W/pid may have been reused by Nickel/KOReader. Only the real
# pre-pivot container/namespace leader may be PGID-killed.
cpid_is_veradroid() {
    _cv=$1
    [ -n "$_cv" ] || return 1
    [ -r "/proc/$_cv/cmdline" ] || return 1
    _cc=$(tr '\000' ' ' < "/proc/$_cv/cmdline" 2>/dev/null) || _cc=
    case "$_cc" in
        *--in-chroot*|*pivot_init*|*/system/bin/init*|*"busybox unshare"*) return 0 ;;
    esac
    case "$_cc" in
        "/init "|"/init") return 0 ;;
    esac
    _ns=$(readlink "/proc/$_cv/ns/mnt" 2>/dev/null) || _ns=
    _ns1=$(readlink /proc/1/ns/mnt 2>/dev/null) || _ns1=
    [ -n "$_ns" ] && [ "$_ns" != "$_ns1" ] || return 1
    if [ -n "${croot:-}" ]; then
        # croot is a stat -L %d:%i root identity (see chroot_root), not a path.
        _rt=$(stat -L -c '%d:%i' "/proc/$_cv/root/." 2>/dev/null) || _rt=
        [ -n "$_rt" ] && [ "$_rt" = "$croot" ] && return 0
    fi
    _cst=$(cat "/proc/$_cv/stat" 2>/dev/null) || return 1
    _cpg=$(printf '%s\n' "${_cst##*) }" | awk '{print $3}')
    [ "$_cpg" = "$_cv" ] && return 0
    return 1
}

# Only the instance that owns this stop (never --stale) may clear $W/instance.
stop_clear_instance() {
    [ -z "$STALE" ] || return 0
    [ -f "$W/instance" ] || return 0
    [ "$(cat "$W/instance" 2>/dev/null || true)" = "$VD" ] || return 0
    rm -f "$W/instance" 2>/dev/null || true
}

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
for f in watchdog guard sleep cmd boot afterboot homeaot prefetch compile weread.prof diagboot; do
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
for f in watchdog guard sleep cmd boot afterboot homeaot prefetch compile weread.prof diagboot; do rm -f "$W/$f.pid"; done
# Drop refresh/flush serialization locks after their owners are gone.
rm -rf "$W/weread.prof.lock" "$W/bat-detail.lock" 2>/dev/null || true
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

# The pre-pivot namespace shell is a session/process-group leader: container.sh
# launches it via `setsid busybox unshare -m ...`. Read it BEFORE removing pid.
cpid=$(cat "$W/pid" 2>/dev/null || true)
case "$cpid" in ''|*[!0-9]*|0|1) cpid= ;; esac
[ -n "$cpid" ] && [ "$cpid" -gt 1 ] 2>/dev/null || cpid=
[ "$cpid" = "$$" ] && cpid=

rm -f "$W/fwd.id" "$W/epd.log" "$W/pid" "$W/frozen" "$W/saver_frozen" "$W/saver_nofreeze" "$W/sleeping" "$W/wake.ts" "$W/fl.dimmed" "$W/resolv.conf" "$W/input.log" "$W/input.err" "$W/power.fifo"
stop_clear_instance

# Kill the entire pre-pivot namespace process group first, so a slow sqlite/WAL
# operation cannot continue to pivot_init behind Nickel's back after stop.sh.
if [ -n "$cpid" ] && kill -0 "$cpid" 2>/dev/null; then
    if cpid_is_veradroid "$cpid"; then
        kill -CONT "-$cpid" 2>/dev/null || kill -CONT "$cpid" 2>/dev/null || true
        kill -9 "-$cpid" 2>/dev/null || kill -9 "$cpid" 2>/dev/null || true
        _cw=0
        while [ "$_cw" -lt 20 ] && kill -0 "$cpid" 2>/dev/null; do
            usleep 100000 2>/dev/null || sleep 0.1 2>/dev/null || sleep 1
            _cw=$((_cw + 1))
        done
        t "stop: killed pre-pivot namespace process group $cpid"
    else
        t "stop: skipping stale/non-veradroid pid $cpid"
    fi
fi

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
    # Persist buffered battery detail rows before the stale unmount as well.
    type bat_detail_flush >/dev/null 2>&1 && bat_detail_flush || true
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
# Persist buffered battery detail rows while $SYS/data is still mounted.
type bat_detail_flush >/dev/null 2>&1 && bat_detail_flush || true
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
