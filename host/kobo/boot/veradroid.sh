#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# VeraDroid main launcher for Kobo Libra 2.
# Usage: sh veradroid.sh [home | <pkg> | stop | status]
{
case "$1" in --in-ns|--in-chroot) ;; *)
for n in $(ls /proc/$$/fd 2>/dev/null); do
    case "$n" in 0|1|2|*[!0-9]*) ;; *) eval "exec $n>&-" ;; esac
done ;;
esac

umask 022
VD=${VD:-$(cd "$(dirname "$0")/.." && pwd)}
export VD
. "$VD/boot/lib/common.sh"

case "$1" in
    stop)   exec sh "$VD/boot/stop.sh" ;;
    status)
        p=$(cat "$W/pid" 2>/dev/null)
        if [ -n "$p" ] && kill -0 "$p" 2>/dev/null; then
            echo "running pid=$p"
            exit 0
        else
            echo "stopped"
            exit 1
        fi ;;
esac

for m in settings memory appslim slim freeze kmod framework container bt input network usb sleep status cmd watchdog afterboot splash bootwatch diagboot compile energy tz bgnice saver lock storage webadmin progress; do
    [ -f "$VD/boot/lib/$m.sh" ] && . "$VD/boot/lib/$m.sh"
done

mkdir -p "$SYS" "$W" "$VD/logs"
if ! { [ -f "$W/frozen" ] && kill -0 "$(cat "$W/pid" 2>/dev/null)" 2>/dev/null; }; then
    rm -f "$SYS/settings.app" "$W/appprof.pkg"
    rm -rf "$W/appprof.lock"
fi
settings_load

if [ "$1" = "--in-chroot" ]; then HOSTNS=1 run_in_ns "$2" "$3" "$4" "$5"; exit 1; fi

exec >>"$LOG" 2>&1

if [ -z "${VERADROID_DETACHED:-}" ]; then
    echo 0 > /proc/$$/oom_score_adj 2>/dev/null || true
    exec env -i VERADROID_DETACHED=1 VERADROID_NO_AUTOUPDATE="${VERADROID_NO_AUTOUPDATE:-}" VD="$VD" PATH="$PATH" setsid sh "$0" "$@" </dev/null
fi

echo "== $(date) start (Kobo Libra 2) app=${1:-$SYSTEM_APP}"
APP=${1:-$SYSTEM_APP}
open_app() {
    if ctl_emit app "$APP"; then
        case "$APP" in home|com.veradroid.home) ;; *) input_launch_uncap ;; esac
        t "open: $APP"
    fi
}

start_helpers() {
    kill "$(cat "$W/cmd.pid" 2>/dev/null)" "$(cat "$W/guard.pid" 2>/dev/null)" 2>/dev/null || true
    rm -f "$W/guard.pid"
    watchdog &
    echo $! > "$W/watchdog.pid"
    sleep_watch &
    echo $! > "$W/sleep.pid"
    cmd_listen &
    echo $! > "$W/cmd.pid"
    host_oom_protect
}

# Direct veradroid.sh starts (old NickelMenu entry, SSH) bypass launch.sh: make
# them recover a half-applied upgrade or refuse to boot it.
recover_pending_upgrade() {
    [ -f "$VD/state/upgrade.in_progress" ] || return 0
    t "init: upgrade.in_progress present; recovering before boot"
    _up_rc=0
    if [ -f "$VD/boot/lib/localupdate.sh" ]; then
        sh "$VD/boot/lib/localupdate.sh" recover --quiet 2>/dev/null || _up_rc=$?
    else
        _up_rc=1
    fi
    if [ "$_up_rc" != 0 ] || [ -f "$VD/state/upgrade.in_progress" ]; then
        if [ -f "$VD/state/upgrade.bak/boot/lib/localupdate.sh" ]; then
            t "init: retrying recovery with upgrade.bak/boot/lib/localupdate.sh"
            VD="$VD" sh "$VD/state/upgrade.bak/boot/lib/localupdate.sh" recover --quiet 2>/dev/null || true
        fi
    fi
    if [ -f "$VD/state/upgrade.in_progress" ]; then
        t "init: upgrade recovery failed; refusing to boot a half-applied payload"
        splash "VeraDroid：上次升级中断恢复失败，请通过 USB 重装" 32 || true
        sleep 5
        framework_paused && framework_start
        exit 1
    fi
}

P=$(cat "$W/pid" 2>/dev/null)
if [ -n "$P" ] && kill -0 "$P" 2>/dev/null; then
    cur_vd=$(cat "$W/vd" 2>/dev/null || true)
    if [ -n "$cur_vd" ] && [ "$cur_vd" != "$VD" ]; then
        t "switching instance ($cur_vd -> $VD): stopping previous instance cleanly"
        if [ -f "$cur_vd/boot/stop.sh" ]; then
            VD="$cur_vd" sh "$cur_vd/boot/stop.sh" >/dev/null 2>&1 || true
        else
            VD="$cur_vd" sh "$VD/boot/stop.sh" >/dev/null 2>&1 || true
        fi
    elif [ ! -f "$W/frozen" ] && ! framework_paused && [ ! -d "$W/starting" ]; then
        t "inconsistent state (android running without paused kobo ui), restarting cleanly"
        sh "$VD/boot/stop.sh" >/dev/null 2>&1
        storage_mount
    else
        open_app
        exit 0
    fi
fi

if ! mkdir "$W/starting" 2>/dev/null; then
    op=$(cat "$W/starting/pid" 2>/dev/null)
    if [ -n "$op" ] && kill -0 "$op" 2>/dev/null; then
        t "already starting (pid $op), ignored"
        exit 0
    fi
    t "stale start lock (pid ${op:-?}), taking over"
fi
echo $$ > "$W/starting/pid"
# Once display_start/container_start hand off to stop.sh, stop.sh owns $SYS
# teardown. Before that, every early failure exit must release the ext4 image.
BOOT_HANDED_OFF=0
veradroid_early_cleanup() {
    boot_rc=$?
    if [ "$boot_rc" -ne 0 ]; then log_persist; fi
    if [ "$BOOT_HANDED_OFF" = 0 ]; then
        storage_umount 2>/dev/null || true
        _ve_inst=$(cat "$W/instance" 2>/dev/null || true)
        [ "$_ve_inst" = "$VD" ] && rm -f "$W/instance" 2>/dev/null || true
    fi
    rm -f "$W/starting/pid"
    rmdir "$W/starting" 2>/dev/null
    exit "$boot_rc"
}
trap 'veradroid_early_cleanup' 0
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM
if type st_locked_by_other >/dev/null 2>&1 && st_locked_by_other; then
    t "storage: offline resize is in progress"
    exit 1
fi

sp=$(cat /tmp/veradroid-stop.pid 2>/dev/null); i=0
while [ -n "$sp" ] && [ "$sp" != "$$" ] && [ "$sp" != "$PPID" ] && kill -0 "$sp" 2>/dev/null; do
    i=$((i + 1)); [ $i -gt 60 ] && break
    sleep 1
done

sh "$VD/boot/stop.sh" --stale >/dev/null 2>&1 || true
recover_pending_upgrade

# 1. Auto-apply pending offline upgrade ZIP in $VD/update/ before booting
if [ -z "${VERADROID_NO_AUTOUPDATE:-}" ] && [ -f "$VD/boot/lib/localupdate.sh" ]; then
    for _upz in "$VD/update"/Veradroid-Libra2-*.zip "$VD/update"/VeraDroid-Kobo-Libra2-*.zip "$VD/update"/veradroid-kobo-libra2-*.zip; do
        [ -f "$_upz" ] || continue
        t "update: applying offline package ${_upz##*/}"
        storage_umount 2>/dev/null || true
        _upf=
        if [ -f "$VD/update/.force" ]; then _upf=--force; rm -f "$VD/update/.force" 2>/dev/null || true; fi
        if sh "$VD/boot/lib/localupdate.sh" install $_upf --quiet; then
            t "update: applied successfully, re-executing updated veradroid.sh"
            rm -f "$W/starting/pid"; rmdir "$W/starting" 2>/dev/null || true
            trap - 0
            exec env -i VERADROID_DETACHED=1 VERADROID_NO_AUTOUPDATE=1 VD="$VD" PATH="$PATH" sh "$VD/boot/veradroid.sh" "$@"
        fi
        break
    done
fi
recover_pending_upgrade

# 2. First-boot auto-init (fresh install) OR staged rootfs upgrade (full bundle extracted over existing install)
if [ -f "$VD/rootfs.tar.gz" ]; then
    need_init=0
    init_mode=fresh
    if [ ! -f "$SYSTEM_IMG" ]; then
        need_init=1
        init_mode=fresh
    else
        # Existing veradroid-sys.img: skip rootfs re-extraction when SHA-256 already
        # matches. Never trust rootfs.sha256 (or a legacy rootfs/init) unless the
        # image mounts cleanly: a corrupt ext4 rejected by e2fsck must NOT fall
        # through to init-sysimg.sh --upgrade-rootfs, which would rw-mount it.
        if ! storage_mount 2>/dev/null; then
            t "init: storage_mount failed while checking rootfs.tar.gz; refusing unverified rootfs upgrade"
            splash "VeraDroid：系统镜像挂载/校验失败，已拒绝未验证的 rootfs 升级" 34 || true
            sleep 5
            exit 1
        fi
        want_sha=$(sha256sum "$VD/rootfs.tar.gz" 2>/dev/null | awk '{print $1}')
        have_sha=$(cat "$SYS/rootfs.sha256" 2>/dev/null | tr -cd '0-9a-f')
        if [ -n "$want_sha" ] && [ "$want_sha" = "$have_sha" ]; then
            t "init: rootfs.tar.gz matches installed image ($want_sha), removing duplicate tarball"
            rm -f "$VD/rootfs.tar.gz"
        elif [ -d "$R" ] && [ -e "$R/init" ] && [ -z "$have_sha" ]; then
            # Legacy pre-hash image with valid rootfs: preserve existing rootfs & data, record hash, skip rewrite
            t "init: existing system image already initialized, preserving /data and skipping rootfs.tar.gz"
            [ -n "$want_sha" ] && echo "$want_sha" > "$SYS/rootfs.sha256" 2>/dev/null || true
            rm -f "$VD/rootfs.tar.gz"
        else
            need_init=1
            init_mode=upgrade
            storage_umount 2>/dev/null || true
        fi
    fi
    if [ "$need_init" = 1 ]; then
        kmod_load || { t "kmod_load failed before init-sysimg"; splash "VeraDroid：内核模块加载失败 ($(uname -r))" 32; sleep 5; exit 1; }
        storage_umount 2>/dev/null || true
        FRAMEWORK_AFTER_SAVE=
        framework_stop || { t "cannot pause kobo ui for init-sysimg"; exit 1; }
        if [ "$init_mode" = fresh ]; then
            t "init: first-boot auto-initializing veradroid-sys.img from rootfs.tar.gz"
            splash "VeraDroid 首次安装：正在创建 Android 系统镜像（约 1–2 分钟，请勿关机）…" 34 || true
            init_rc=0
            sh "$VD/boot/init-sysimg.sh" "$VD/rootfs.tar.gz" 2048 || init_rc=$?
        else
            t "init: upgrading Android rootfs in veradroid-sys.img (preserving /data)"
            splash "VeraDroid 升级：正在更新系统镜像（保留全部应用与数据，请勿关机）…" 34 || true
            init_rc=0
            sh "$VD/boot/init-sysimg.sh" --upgrade-rootfs "$VD/rootfs.tar.gz" || init_rc=$?
        fi
        if [ "$init_rc" != 0 ]; then
            t "init: init-sysimg.sh failed (rc=$init_rc)"
            if [ "$init_mode" = upgrade ]; then
                # Post-swap failure: the new rootfs is in place but half-configured.
                # Keep the tarball for a retry and NEVER boot this image.
                if [ "$init_rc" = 23 ]; then
                    splash "VeraDroid：rootfs 升级中断，请重启重试（代码 23）" 32 || true
                    sleep 6
                    framework_start
                    exit 1
                fi
                # Pre-swap failure (22 low space, 4 e2fsck, 3 bad tar, ENOSPC...):
                # the old rootfs is intact. Rename the tarball so later boots do
                # not retry it forever, then continue booting the old rootfs.
                mv -f "$VD/rootfs.tar.gz" "$VD/rootfs.tar.gz.failed" 2>/dev/null || true
                if [ "$init_rc" = 22 ]; then
                    splash "镜像剩余空间不足，已保留原系统继续启动" 32 || true
                else
                    splash "rootfs 升级失败（代码 $init_rc），已保留原系统继续启动" 32 || true
                fi
                sleep 4
            else
                if [ "$init_rc" = 21 ]; then
                    splash "VeraDroid 安装失败：Kobo 存储空间不足（至少需要 2.3 GB 可用空间）" 32 || true
                else
                    splash "VeraDroid 系统镜像初始化失败（代码 $init_rc），详见 logs/veradroid.log" 32 || true
                fi
                sleep 6
                framework_start
                exit 1
            fi
        fi
        if [ "$init_rc" = 0 ]; then
            rm -f "$VD/rootfs.tar.gz"
            t "init: system image ready, continuing boot"
        fi
    fi
fi

rm -f "$SYS/settings.app" "$W/appprof.pkg"
rm -rf "$W/appprof.lock"

ST_START=1 storage_mount || { t "storage_mount failed"; splash "VeraDroid：系统镜像挂载失败" 36; sleep 4; framework_paused && framework_start; exit 1; }
vd_art_stack
settings_load
APP=${1:-$SYSTEM_APP}
kmod_load     || { t "kmod_load failed"; splash "VeraDroid：内核模块加载失败 ($(uname -r))" 34; sleep 4; framework_paused && framework_start; storage_umount 2>/dev/null || true; exit 1; }
[ -d "$R" ] && [ -e "$R/init" ] || { t "no Android rootfs at $R"; splash "VeraDroid：未找到 Android 系统镜像，请使用完整安装包" 34; sleep 4; framework_paused && framework_start; storage_umount 2>/dev/null || true; exit 1; }

FRAMEWORK_AFTER_SAVE='splash_begin 正在准备 3'
framework_stop || { t "cannot pause kobo ui"; storage_umount 2>/dev/null || true; exit 1; }
[ -f "$W/splash.on" ] || splash_begin 正在准备 3
splash_update 12

display_prepare
kfb_sleep_flag_set
rm -f "$W/epd.restarts" "$W/input.restarts"
# stop.sh owns teardown from here on (display/container handoff).
BOOT_HANDED_OFF=1
display_start || { t "display_start failed"; sh "$VD/boot/stop.sh" >/dev/null 2>&1; exit 1; }
settings_publish
type appprof_publish >/dev/null 2>&1 && appprof_publish
type appprof_density_boot >/dev/null 2>&1 && appprof_density_boot

touch_setup
input_start || { t "no usable touch screen: stopping"; sh "$VD/boot/stop.sh" >/dev/null 2>&1; exit 1; }

echo "androidboot.hardware=kindle androidboot.zygote=zygote32 androidboot.vdhostnet=1" > "$W/cmdline"

# Sync Kobo timezone into Android persist.sys.timezone (init requires 0600 on persist.* files)
tz_k=$(kobo_tz)
if [ -n "$tz_k" ] && [ -d "$SYS/data" ]; then
    mkdir -p "$SYS/data/property"
    chmod 700 "$SYS/data/property" 2>/dev/null || true
    printf '%s' "$tz_k" > "$SYS/data/property/persist.sys.timezone"
    chmod 600 "$SYS/data/property/persist.sys.timezone" 2>/dev/null || true
    echo "$tz_k" > "$W/tz.android"
    t "tz: synced Kobo timezone -> $tz_k"
fi

zram_on
slim_apply
readahead_on
net_setup
printf '%s\n' "$VD" > "$W/instance" 2>/dev/null || true
echo "$VD" > "$W/vd"
container_start || { sh "$VD/boot/stop.sh" >/dev/null 2>&1; exit 1; }
bat_baseline
net_start
type usb_mtp_stop >/dev/null 2>&1 && usb_mtp_stop
settings_publish
type bt_restore_boot >/dev/null 2>&1 && bt_restore_boot
open_app
splash_update 20
dedup_start

boot_watch &
echo $! > "$W/boot.pid"
start_helpers
[ -f "$VD/debugboot" ] && { diagboot & echo $! > "$W/diagboot.pid"; }
after_boot &
echo $! > "$W/afterboot.pid"

t "started (Kobo Libra 2)"
exit 0
}
