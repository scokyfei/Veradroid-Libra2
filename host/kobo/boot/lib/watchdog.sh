# SPDX-License-Identifier: GPL-3.0-or-later
# 看门狗：每 10 秒看一次容器还在不在。桌面的命令全部走 lib/cmd.sh 的 FIFO（$X/ctl/cmd，即时）；
# 退出 / 关机 / 重启 / 诊断日志只接受该 FIFO 上经过鉴权的命令，不再轮询 ctl/ 命令文件。
# 诊断日志：存进 Android 存储的 Diagnostics/<时间>/，不含书的文件
diag_save() {
    log_persist || t "diagnostics: could not persist $LOG"
    d=$SYS/data/media/0/Diagnostics/$(date +%Y%m%d-%H%M%S)
    mkdir -p $d && chmod 777 $SYS/data/media/0/Diagnostics $d 2>/dev/null
    {
        echo "VeraDroid diagnostics (Kobo Libra 2)"
        date
        echo "model=$(cat $SYS/model 2>/dev/null)"
        echo "version=$(cat $SYS/version 2>/dev/null)"
        echo "firmware=$(kobo_firmware 2>/dev/null)"
        echo "mode=$(cat $W/mode 2>/dev/null || echo chroot)"
        echo "kernel=$(uname -a 2>/dev/null)"
        echo "cmdline=$(cat /proc/cmdline 2>/dev/null)"
        echo "soc=$(cat /proc/device-tree/compatible 2>/dev/null | tr '\0' ' ')"
        echo "fb=$(cat /sys/class/graphics/fb0/virtual_size 2>/dev/null)"
        echo "battery=$(kobo_batt_cap 2>/dev/null)"
    } > $d/README.txt 2>/dev/null
    [ ! -f "$LOG" ] || tail -c 262144 "$LOG" > "$d/veradroid.log" 2>/dev/null
    cp $W/epd.log $d/epd.log 2>/dev/null
    cp $W/input.log $d/input.log 2>/dev/null
    # Include the separate stop and installer logs from older installations.
    tail -c 65536 /tmp/veradroid-stop.log > $d/stop.log 2>/dev/null
    # 诊断包里的文件名照旧（veradroid-install.log 等）：新位置 veradroid/logs/ 没有就取根目录老版本写的那份   (root-legacy: 只是诊断包里的名字)
    for f in install install-detail uninstall autoupdate fsck localupdate; do
        dsl=$VD/logs/$f.log
        [ -f "$dsl" ] && tail -c 65536 "$dsl" | tr '\r' '\n' | grep -av '下载中' > "$d/veradroid-$f.log" 2>/dev/null
    done
    ls -la $VD/apps $VD/update 2>/dev/null > $d/kobo-apps-folder.txt
    # Full host-side picture, not a 300-line tail.
    dmesg > $d/kobo-dmesg.txt 2>/dev/null
    cat /proc/last_kmsg > $d/kobo-last_kmsg.txt 2>/dev/null
    cat /proc/meminfo > $d/kobo-meminfo.txt 2>/dev/null
    cat /proc/loadavg > $d/kobo-loadavg.txt 2>/dev/null
    cat /proc/interrupts > $d/kobo-interrupts.txt 2>/dev/null
    cat /proc/diskstats > $d/kobo-diskstats.txt 2>/dev/null
    cat /proc/mounts > $d/kobo-mounts.txt 2>/dev/null
    ps > $d/kobo-ps.txt 2>/dev/null
    df -h > $d/kobo-df.txt 2>/dev/null
    free > $d/kobo-free.txt 2>/dev/null
    for f in version cmdline cpuinfo partitions filesystems modules devices buddyinfo vmstat zoneinfo slabinfo pagetypeinfo softirqs locks keys; do
        cat /proc/$f > $d/kobo-proc-$f.txt 2>/dev/null
    done
    cp -a /sys/fs/pstore "$d/kobo-pstore" 2>/dev/null || true
    for f in /var/log/messages /var/log/syslog; do
        [ -f "$f" ] && cp "$f" "$d/host-$(basename $f).txt" 2>/dev/null || true
    done
    # Android crash/ANR state is more useful than another summary dump.
    for x in anr tombstones system/dropbox log; do
        if [ -e "$SYS/data/$x" ]; then
            cp -a "$SYS/data/$x" "$d/android-$(echo $x | tr / -)" 2>/dev/null || true
        fi
    done
    if kill -0 "$P" 2>/dev/null && [ ! -f $W/frozen ]; then
        # Full Android state: all logcat buffers (main/system/crash/events/
        # kernel/radio), every dumpsys service, props, settings, network.
        # Never raise the logcat buffer to 8 MB just before -d: evicted lines are gone and
        # it only reserves 8 MB on a 512 MB device.
        adb_sh 'export PATH=/system/bin:/system/xbin; logcat -b all -d -v threadtime' > $d/android-logcat-all.txt 2>&1
        adb_sh 'export PATH=/system/bin:/system/xbin; logcat -b events -d -v threadtime' > $d/android-logcat-events.txt 2>&1
        adb_sh 'export PATH=/system/bin:/system/xbin; logcat -b crash -d -v threadtime' > $d/android-logcat-crash.txt 2>&1
        adb_sh 'export PATH=/system/bin:/system/xbin; getprop' > $d/android-getprop.txt 2>&1
        # 没开机完成（system_server 起不来、binder 不通）时 dumpsys / settings / pm 每条都只会留下一行
        # "Aborted"（用户诊断：几十个 23 字节的文件）。日志和属性上面已经有了，这里只记一句。
        if ! grep -q '^\[sys.boot_completed\]: \[1\]' $d/android-getprop.txt 2>/dev/null; then
            echo "android has not finished booting: dumpsys skipped (see android-logcat-all.txt and android-tombstones)" > $d/android-NOT-BOOTED.txt
        else
            adb_sh 'export PATH=/system/bin:/system/xbin; dumpsys' > $d/android-dumpsys-all.txt 2>&1
            adb_sh 'export PATH=/system/bin:/system/xbin; dumpsys meminfo' > $d/android-meminfo.txt 2>&1
            adb_sh 'export PATH=/system/bin:/system/xbin; dumpsys activity activities' > $d/android-activities.txt 2>&1
            adb_sh 'export PATH=/system/bin:/system/xbin; dumpsys activity processes' > $d/android-processes.txt 2>&1
            adb_sh 'export PATH=/system/bin:/system/xbin; dumpsys window' > $d/android-window.txt 2>&1
            adb_sh 'export PATH=/system/bin:/system/xbin; dumpsys input' > $d/android-input.txt 2>&1
            adb_sh 'export PATH=/system/bin:/system/xbin; dumpsys battery' > $d/android-battery.txt 2>&1
            adb_sh 'export PATH=/system/bin:/system/xbin; dumpsys power' > $d/android-power.txt 2>&1
            adb_sh 'export PATH=/system/bin:/system/xbin; dumpsys connectivity' > $d/android-connectivity.txt 2>&1
            adb_sh 'export PATH=/system/bin:/system/xbin; dumpsys wifi' > $d/android-wifi.txt 2>&1
            adb_sh 'export PATH=/system/bin:/system/xbin; dumpsys display' > $d/android-display.txt 2>&1
            adb_sh 'export PATH=/system/bin:/system/xbin; dumpsys SurfaceFlinger' > $d/android-surfaceflinger.txt 2>&1
            adb_sh 'export PATH=/system/bin:/system/xbin; dumpsys package com.tencent.weread.eink' > $d/android-weread-package.txt 2>&1
            adb_sh 'export PATH=/system/bin:/system/xbin; settings list global' > $d/android-settings-global.txt 2>&1
            adb_sh 'export PATH=/system/bin:/system/xbin; settings list secure' > $d/android-settings-secure.txt 2>&1
            adb_sh 'export PATH=/system/bin:/system/xbin; ip addr' > $d/android-ip.txt 2>&1
            adb_sh 'export PATH=/system/bin:/system/xbin; netstat -tunlp' > $d/android-netstat.txt 2>&1
            adb_sh 'export PATH=/system/bin:/system/xbin; top -n 1 -d 1 -m 40' > $d/android-top.txt 2>&1
            adb_sh 'export PATH=/system/bin:/system/xbin; top -H -n 1 -d 1 -m 60' > $d/android-top-threads.txt 2>&1
            adb_sh 'export PATH=/system/bin:/system/xbin; ps -A -o USER,PID,PPID,VSZ,RSS,STAT,NAME' > $d/android-ps-all.txt 2>&1
            adb_sh 'export PATH=/system/bin:/system/xbin; dumpsys -l' > $d/android-dumpsys-list.txt 2>&1
            adb_sh 'export PATH=/system/bin:/system/xbin; dumpsys cpuinfo' > $d/android-cpuinfo.txt 2>&1
            adb_sh 'export PATH=/system/bin:/system/xbin; dumpsys meminfo -a' > $d/android-meminfo-all.txt 2>&1
            adb_sh 'export PATH=/system/bin:/system/xbin; dumpsys procstats --hours 6' > $d/android-procstats.txt 2>&1
            adb_sh 'export PATH=/system/bin:/system/xbin; dumpsys batterystats --charged' > $d/android-batterystats.txt 2>&1
            adb_sh 'export PATH=/system/bin:/system/xbin; dumpsys alarm' > $d/android-alarm.txt 2>&1
            adb_sh 'export PATH=/system/bin:/system/xbin; dumpsys jobscheduler' > $d/android-jobscheduler.txt 2>&1
            adb_sh 'export PATH=/system/bin:/system/xbin; dumpsys package' > $d/android-package-all.txt 2>&1
            adb_sh 'export PATH=/system/bin:/system/xbin; dumpsys activity top' > $d/android-activity-top.txt 2>&1
            adb_sh 'export PATH=/system/bin:/system/xbin; dumpsys gfxinfo com.veradroid.home' > $d/android-gfx-home.txt 2>&1
            adb_sh 'export PATH=/system/bin:/system/xbin; dumpsys gfxinfo com.tencent.weread.eink' > $d/android-gfx-weread.txt 2>&1
            adb_sh 'export PATH=/system/bin:/system/xbin; dumpsys media.audio_flinger' > $d/android-audio.txt 2>&1
            adb_sh 'export PATH=/system/bin:/system/xbin; dumpsys thermalservice' > $d/android-thermal.txt 2>&1
            adb_sh 'export PATH=/system/bin:/system/xbin; dumpsys sensorservice' > $d/android-sensors.txt 2>&1
            adb_sh 'export PATH=/system/bin:/system/xbin; dumpsys deviceidle' > $d/android-deviceidle.txt 2>&1
            adb_sh 'export PATH=/system/bin:/system/xbin; dumpsys usagestats' > $d/android-usagestats.txt 2>&1
            adb_sh 'export PATH=/system/bin:/system/xbin; dumpsys diskstats' > $d/android-diskstats.txt 2>&1
            adb_sh 'export PATH=/system/bin:/system/xbin; df -h' > $d/android-df.txt 2>&1
            adb_sh 'export PATH=/system/bin:/system/xbin; mount' > $d/android-mounts.txt 2>&1
        fi
    fi
    t "diagnostics saved: $d"
}

# Compact one-tap diagnostic archive written directly to /mnt/onboard/veradroid-diag-YYYYMMDD-HHMMSS.tar.gz
# so users can grab it over USB MTP (Kobo Onboard root) without needing SSH.
diag_export() {
    log_persist || t "diagnostics: could not persist $LOG"
    _ts=$(date +%Y%m%d-%H%M%S)
    _name="veradroid-diag-${_ts}"
    _stage="/tmp/${_name}"
    _out="/mnt/onboard/${_name}.tar.gz"
    rm -rf "$_stage"
    mkdir -p "$_stage" 2>/dev/null || {
        { echo "ok=0"; echo "error=无法创建临时目录"; } | kfb_atomic_write "$X/ctl/diag.export" 0644
        return 1
    }
    {
        echo "VeraDroid-Libra2 Diagnostic Bundle"
        echo "time=$(date '+%F %T')"
        echo "version=$(head -1 "$VD/VERSION" 2>/dev/null)"
        echo "firmware=$(kobo_firmware 2>/dev/null)"
        echo "kernel=$(uname -a 2>/dev/null)"
        echo "uptime=$(cat /proc/uptime 2>/dev/null)"
        echo "battery=$(kobo_battery 2>/dev/null)% charging=$(kobo_is_charging && echo 1 || echo 0)"
    } > "$_stage/README.txt" 2>/dev/null
    [ ! -f "$LOG" ] || tail -c 262144 "$LOG" > "$_stage/veradroid.log" 2>/dev/null
    for _f in "$VD/logs/last-stop.log" "$VD/logs/fsck.log" "$VD/logs/resize.log" "$VD/logs/localupdate.log" /tmp/veradroid-stop.log; do
        [ -f "$_f" ] && tail -c 131072 "$_f" > "$_stage/${_f##*/}" 2>/dev/null || true
    done
    for _f in "$W/epd.log" "$W/input.log" "$W/input.err" "$W/umtprd.log" "$W/bt.log" "$W/bt-hci.log" "$W/bluetoothd.log" "$W/bt-pair.log" "$W/bt-audio.log" "$W/bluealsa.log" "$W/bt.state" "$X/ctl/status" "$X/ctl/bt.list" "$X/settings" "$X/gestures" "$SYS/settings.conf"; do
        [ -f "$_f" ] && tail -c 65536 "$_f" > "$_stage/run-${_f##*/}" 2>/dev/null || true
    done
    dmesg 2>/dev/null | tail -n 500 > "$_stage/dmesg.txt" 2>/dev/null || true
    cat /proc/meminfo > "$_stage/meminfo.txt" 2>/dev/null || true
    cat /proc/mounts > "$_stage/mounts.txt" 2>/dev/null || true
    cat /proc/modules > "$_stage/modules.txt" 2>/dev/null || true
    cat /sys/block/zram0/mm_stat > "$_stage/zram.txt" 2>/dev/null || true
    cat /proc/net/rtl8723ds/wlan0/ps_info > "$_stage/wifi-ps.txt" 2>/dev/null || true
    cat /proc/bus/input/devices > "$_stage/input-devices.txt" 2>/dev/null || true
    cat /proc/interrupts > "$_stage/interrupts.txt" 2>/dev/null || true
    ls -la /sys/class/power_supply /sys/class/backlight /sys/class/leds /sys/class/rtc > "$_stage/sysfs-hw.txt" 2>/dev/null || true
    df -h > "$_stage/df.txt" 2>/dev/null || true
    ps > "$_stage/ps.txt" 2>/dev/null || true
    hciconfig -a > "$_stage/hciconfig.txt" 2>/dev/null || true

    _cpid=$(cat "$W/pid" 2>/dev/null)
    if [ -n "$_cpid" ] && kill -0 "$_cpid" 2>/dev/null && [ ! -f "$W/frozen" ]; then
        # adb_sh is a shell function and cannot be executed by vd_timeout; ashell.sh is the
        # executable equivalent (it enters the live container and sets the Android env).
        type vd_timeout_init >/dev/null 2>&1 && vd_timeout_init
        if [ -f "$VD/boot/ashell.sh" ]; then
            vd_timeout 8 sh "$VD/boot/ashell.sh" 'logcat -d -t 500 -v threadtime' > "$_stage/android-logcat.txt" 2>&1 || true
            vd_timeout 6 sh "$VD/boot/ashell.sh" 'logcat -b crash -d -v threadtime' > "$_stage/android-crash.txt" 2>&1 || true
            vd_timeout 8 sh "$VD/boot/ashell.sh" 'dumpsys media.audio_flinger' > "$_stage/android-audio.txt" 2>&1 || true
            vd_timeout 8 sh "$VD/boot/ashell.sh" 'dumpsys meminfo' > "$_stage/android-meminfo.txt" 2>&1 || true
            vd_timeout 6 sh "$VD/boot/ashell.sh" 'getprop' > "$_stage/android-getprop.txt" 2>&1 || true
        elif type adb_sh >/dev/null 2>&1; then
            # Old bundles without ashell.sh: call the function directly (no timeout).
            adb_sh 'export PATH=/system/bin:/system/xbin; logcat -d -t 500 -v threadtime' > "$_stage/android-logcat.txt" 2>&1 || true
            adb_sh 'export PATH=/system/bin:/system/xbin; logcat -b crash -d -v threadtime' > "$_stage/android-crash.txt" 2>&1 || true
            adb_sh 'export PATH=/system/bin:/system/xbin; dumpsys media.audio_flinger' > "$_stage/android-audio.txt" 2>&1 || true
            adb_sh 'export PATH=/system/bin:/system/xbin; dumpsys meminfo' > "$_stage/android-meminfo.txt" 2>&1 || true
            adb_sh 'export PATH=/system/bin:/system/xbin; getprop' > "$_stage/android-getprop.txt" 2>&1 || true
        fi
    fi

    if tar -czf "$_out.tmp" -C /tmp "$_name" 2>/dev/null && mv -f "$_out.tmp" "$_out" 2>/dev/null; then
        # Keep only the 3 newest diagnostic archives on /mnt/onboard
        _cnt=0
        for _old in $(ls -1t /mnt/onboard/veradroid-diag-*.tar.gz 2>/dev/null); do
            _cnt=$((_cnt + 1))
            [ "$_cnt" -gt 3 ] && rm -f "$_old" 2>/dev/null || true
        done
        _kb=$(( ($(wc -c < "$_out" 2>/dev/null || echo 0) + 1023) / 1024 ))
        {
            echo "ok=1"
            echo "file=${_name}.tar.gz"
            echo "path=${_out}"
            echo "size_kb=${_kb}"
            echo "ts=$(date +%s)"
        } | kfb_atomic_write "$X/ctl/diag.export" 0644
        t "diag_export: wrote $_out (${_kb} KB)"
    else
        rm -f "$_out.tmp" 2>/dev/null || true
        { echo "ok=0"; echo "error=打包失败（检查 Kobo 存储空间）"; } | kfb_atomic_write "$X/ctl/diag.export" 0644
        t "diag_export: failed writing $_out"
    fi
    rm -rf "$_stage" 2>/dev/null || true
}

# 返回 Kobo：始终完整退出并释放全部挂载，确保 Nickel 与 USB 存储正常工作。
do_exit() {
    t "return to kobo requested"
    log_release; sh $VD/boot/stop.sh >/dev/null 2>&1
    exit 0
}
do_stop() { t "stop requested"; log_release; sh $VD/boot/stop.sh >/dev/null 2>&1; exit 0; }
do_restart() {
    t "restart requested"; touch $W/restarting
    log_release; sh $VD/boot/stop.sh >/dev/null 2>&1
    sh $VD/boot/veradroid.sh </dev/null >/dev/null 2>&1 &
    exit 0
}
do_reboot() {
    t "device reboot requested"; touch "$W/restarting"
    log_release; sh "$VD/boot/stop.sh" >/dev/null 2>&1
    sync
    /sbin/reboot 2>/dev/null || reboot
    exit 0
}
do_poweroff() {
    t "device poweroff requested"; touch "$W/restarting"
    log_release; sh "$VD/boot/stop.sh" >/dev/null 2>&1
    kobo_light_set 0 2>/dev/null || true
    sync
    /sbin/poweroff 2>/dev/null || poweroff
    exit 0
}

# /tmp tmpfs 日志限额：显示桥每刷一次写一行，超过上限就留后一半
log_cap() {   # log_cap <文件> <字节>
    [ -f "$1" ] || return 0
    sz=$(wc -c < "$1" 2>/dev/null || echo 0)
    [ "$sz" -gt "$2" ] 2>/dev/null || return 0
    tail -c $(($2 / 2)) "$1" > "$1.tmp" 2>/dev/null && cat "$1.tmp" > "$1"; rm -f "$1.tmp"
}

helpers_supervise() {
    if [ -x "$VD/bin/veradroid-epd" ] && [ -f $W/epd.pid ] && ! alive $W/epd.pid; then
        n=$(cat $W/epd.restarts 2>/dev/null || echo 0)
        if [ "$n" -lt 3 ]; then
            echo $((n + 1)) > $W/epd.restarts
            t "display bridge (pid $(cat $W/epd.pid)) gone, restarting it ($((n + 1))/3); last log: $(tail -n 2 $W/epd.log 2>/dev/null | tr '\n' ' ')"
            cp $W/epd.log $W/epd.log.crashed 2>/dev/null
            display_start; epd_send REDRAW
        fi
    fi
    if [ -f $W/input.pid ] && ! alive $W/input.pid && [ ! -f $W/frozen ]; then
        n=$(cat $W/input.restarts 2>/dev/null || echo 0)
        if [ "$n" -lt 3 ]; then
            echo $((n + 1)) > $W/input.restarts
            t "touch front end (pid $(cat $W/input.pid)) gone, restarting it ($((n + 1))/3); last log: $(tail -n 2 $W/input.log 2>/dev/null | tr '\n' ' ')"
            cp $W/input.log $W/input.log.crashed 2>/dev/null
            if input_touch_start; then
                # 容器里的 /dev/input/event0、event1 是开机时绑进去的；Android 的 EventHub 在旧设备挂断时把它们删了，
                # 只有目录里出现新文件（inotify）才会再打开。按新设备的设备号在容器的 /dev/input 里建两个新节点
                ci=/proc/$(cat $W/pid 2>/dev/null)/root/dev/input   # 容器自己的 /dev（挂载命名空间里的 tmpfs），宿主的 $R/dev 看不到
                rm -f $ci/event1[0-9] 2>/dev/null
                k=0; for d in $KFB_TOUCH $KFB_KEYS_VIRT; do
                    dn=$(cat /sys/class/input/${d##*/}/dev 2>/dev/null)
                    [ -n "$dn" ] && mknod -m 666 $ci/event1$((n * 2 + k)) c ${dn%%:*} ${dn##*:} 2>/dev/null   # 建出来就要是 666：EventHub 收到 inotify 立刻打开，晚一步 chmod 就是 Permission denied
                    k=$((k + 1))
                done
                t "touch front end restarted: $KFB_TOUCH / $KFB_KEYS_VIRT handed to android as $(ls $ci | grep '^event1[0-9]' | tr '\n' ' ')"
            else t "touch front end: restart failed"; fi
        fi
    fi
}

# Battery uevent poke: after vdnocap strips CAP_WAKE_ALARM from healthd, healthd stops arming
# 10-min CLOCK_BOOTTIME_ALARM wakeups and relies solely on uevents. Poke change every 60s while
# awake (and right after thaw) so Android's BatteryService stays fresh without wakeup alarms.
bat_poke_tick() {
    read -r bp_now _ < "${BAT_UPTIME:-/proc/uptime}" 2>/dev/null || bp_now=0
    bp_now=${bp_now%%.*}
    [ $((bp_now - ${BAT_POKE_T:-0})) -ge ${BAT_POKE_S:-60} ] || return 0
    BAT_POKE_T=$bp_now
    for bp_d in ${BAT_PS_DIR:-/sys/class/power_supply}/*; do
        [ -r "$bp_d/type" ] || continue
        read -r _bpt < "$bp_d/type" 2>/dev/null || continue
        [ "$_bpt" = Battery ] && [ -w "$bp_d/uevent" ] && echo change > "$bp_d/uevent" 2>/dev/null
    done
    return 0
}

# Protect tiny host daemon processes from being picked by OOM/LMK alongside Android foreground apps.
# Pure-shell read (zero forks when scores are already set).
host_oom_protect() {
    [ -n "${HOST_OOM_ADJ--800}" ] || return 0
    for ho_n in cmd watchdog sleep input epd umtprd bt bluealsa; do
        [ -r "$W/$ho_n.pid" ] || continue
        read -r ho_p < "$W/$ho_n.pid" 2>/dev/null || continue
        case "$ho_p" in ''|*[!0-9]*) continue ;; esac
        [ -r "/proc/$ho_p/oom_score_adj" ] || continue
        { read -r ho_cur < "/proc/$ho_p/oom_score_adj"; } 2>/dev/null || continue
        [ "$ho_cur" = "${HOST_OOM_ADJ--800}" ] || echo "${HOST_OOM_ADJ--800}" > "/proc/$ho_p/oom_score_adj" 2>/dev/null
    done
    return 0
}

# settings.conf changes are detected by mtime + size + inode, never by -nt: vfat has 1 s
# timestamp resolution and settings_conf_set replaces the file (new inode) in the same second.
settings_seen_stamp() { stat -c '%Y %s %i' "$1" 2>/dev/null || stat -f '%m %z %i' "$1" 2>/dev/null || true; }

watchdog() {
    # Poll every 10s while awake or running MTP, and every 60s otherwise.
    # Run the main loop every 30s awake or 60s frozen.
    # Heavy housekeeping (log_cap, oom_protect, bgnice, st_auto_tick) runs on staggered 60s/120s cadences.
    # Mutual supervision: sleep_watch restarts watchdog if it dies, eliminating a separate wd_guard shell.
    last_st_bat=
    last_st_chg=
    last_st_ext=
    last_st_mtp=
    last_st_usb=
    last_st_ip=
    last_st_wop=
    last_st_wcc=
    last_bg_fg=
    last_ss=
    _wt=0
    _wd_elapsed=0
    rm -f "$W/ss.pid" 2>/dev/null || true
    [ -f "$SYS/settings.conf" ] && settings_seen_stamp "$SYS/settings.conf" > "$W/settings.seen" 2>/dev/null || true
    while :; do
        _wd_interval=10
        if { [ -f "$W/saver_frozen" ] || [ -f "$W/frozen" ]; } &&
            ! { type usb_mtp_running >/dev/null 2>&1 && usb_mtp_running; }; then
            _wd_interval=60
        fi
        sleep "$_wd_interval"
        _wd_elapsed=$((_wd_elapsed + _wd_interval))
        type usb_mtp_tick >/dev/null 2>&1 && usb_mtp_tick
        kobo_is_charging && cur_st_chg=1 || cur_st_chg=0
        kobo_ext_power && cur_st_ext=1 || cur_st_ext=0
        if [ "$cur_st_ext" = 1 ] || [ -f "$W/frozen" ] || [ -f "$W/saver_frozen" ] || [ -f "$W/sleeping" ]; then
            bat_detail_previous=
            [ -s "$W/bat-detail.buf" ] && type bat_detail_flush >/dev/null 2>&1 && bat_detail_flush || true
        fi
        cur_st_mtp=0
        cur_st_usb=0
        if type usb_mtp_running >/dev/null 2>&1 && usb_mtp_running; then
            cur_st_mtp=1
            usb_mtp_active && cur_st_usb=1
        fi
        if [ "$cur_st_chg" != "$last_st_chg" ] || [ "$cur_st_ext" != "$last_st_ext" ] ||
            [ "$cur_st_mtp" != "$last_st_mtp" ] || [ "$cur_st_usb" != "$last_st_usb" ]; then
            last_st_chg=$cur_st_chg; last_st_ext=$cur_st_ext
            last_st_mtp=$cur_st_mtp; last_st_usb=$cur_st_usb
            type status_write >/dev/null 2>&1 && status_write 2>/dev/null || true
        fi
        if [ -f "$W/saver_frozen" ] || [ -f "$W/frozen" ]; then sleep_for=60; else sleep_for=30; fi
        [ "$_wd_elapsed" -ge "$sleep_for" ] || continue
        _wd_elapsed=0
        _wt=$((_wt + 1))
        bat_detail_tick "$cur_st_ext"
        _log_size=$(stat -c %s "$LOG" 2>/dev/null)
        if [ "${_log_size:-0}" -gt 262144 ]; then
            tail -c 131072 "$LOG" > "$LOG.trim" && cat "$LOG.trim" > "$LOG"
            rm -f "$LOG.trim"
        fi
        pid_alive "$P" || { t "system exited"; sh "$VD/boot/stop.sh" >/dev/null 2>&1; break; }
        _sc_now=
        [ -f "$SYS/settings.conf" ] && _sc_now=$(settings_seen_stamp "$SYS/settings.conf")
        _sc_seen=
        [ -f "$W/settings.seen" ] && read -r _sc_seen < "$W/settings.seen" 2>/dev/null || true
        if [ -f "$SYS/settings.conf" ] && [ "$_sc_now" != "$_sc_seen" ]; then
            printf '%s\n' "$_sc_now" > "$W/settings.seen" 2>/dev/null || true
            type settings_load >/dev/null 2>&1 && settings_load 2>/dev/null || true
        fi
        if [ $((_wt % 4)) -eq 0 ]; then
            host_oom_protect
            log_cap "$W/epd.log" 262144; log_cap "$W/input.log" 131072; log_cap "$W/input.err" 65536
            log_cap "$W/umtprd.log" 131072; log_cap "$W/bt.log" 65536; log_cap "$W/bt-audio.log" 65536; log_cap "$W/bluealsa.log" 65536
        fi
        if [ ! -f "$W/saver_frozen" ] && [ ! -f "$W/frozen" ]; then
            alive "$W/cmd.pid" || { t "cmd listener gone, restarting it"; cmd_listen & echo $! > "$W/cmd.pid"; host_oom_protect; }
            alive "$W/sleep.pid" || { t "sleep_watch gone, restarting it"; sleep_watch & echo $! > "$W/sleep.pid"; host_oom_protect; }
            helpers_supervise
            # Zero-fork fast path while saved system_server PID is still alive; only call pidof if it died/restarted.
            if [ -z "$last_ss" ] || ! kill -0 "$last_ss" 2>/dev/null; then
                ss=$(pidof system_server 2>/dev/null || true)
                ss=${ss%% *}
                if [ -n "$ss" ]; then
                    _prev_ss=
                    [ -r "$W/ss.pid" ] && read -r _prev_ss < "$W/ss.pid" 2>/dev/null || true
                    if [ -n "$_prev_ss" ] && [ "$ss" != "$_prev_ss" ] && [ -f "$W/booted" ]; then
                        t "system_server restarted ($_prev_ss -> $ss): refreshing post-boot settings"
                        ( ( sleep 20; lmk_tune; i=0; while [ $i -lt 30 ] && [ "$(adb_sh 'getprop sys.boot_completed' 2>/dev/null | tr -d '\r\n')" != 1 ]; do sleep 5; i=$((i+1)); done; trust_unlock ) </dev/null >>"$LOG" 2>&1 & )
                    fi
                    echo "$ss" > "$W/ss.pid"
                    last_ss=$ss
                fi
            fi
            [ -f "$X/ctl/settings.new" ] && settings_apply
            if type wifi_ps_tick >/dev/null 2>&1 && wifi_ps_tick && [ "$_wifi_ps_changed" = 1 ]; then
                type status_write >/dev/null 2>&1 && status_write 2>/dev/null || true
            fi
            if [ $((_wt % 2)) -eq 0 ]; then
                [ -f "$W/booted" ] && type compile_watch >/dev/null 2>&1 && compile_watch
                [ -f "$W/booted" ] && type appslim_tick >/dev/null 2>&1 && appslim_tick
            fi
            # Pressure-aware dedup self-paces: CACHE_DEDUP_S awake, CACHE_DEDUP_PRESSURE_S
            # under low MemFree, and defers while a page turn is in flight.
            type dedup_tick >/dev/null 2>&1 && dedup_tick
            # 桌面 -700、前台微信读书主进程 -500：每个清醒 tick 都看一眼（只上调，绝不下调）
            [ -f "$W/booted" ] && [ ! -f "$W/sleeping" ] && type weread_fg_protect >/dev/null 2>&1 && weread_fg_protect
            if [ -f "$W/booted" ] && type bgnice_tick >/dev/null 2>&1; then
                cur_bg_fg=
                [ -f "$X/home/fg" ] && [ ! -L "$X/home/fg" ] &&
                    read -r cur_bg_fg < "$X/home/fg" 2>/dev/null || true
                if [ "$cur_bg_fg" != "$last_bg_fg" ] || [ $((_wt % 4)) -eq 0 ]; then
                    last_bg_fg=$cur_bg_fg
                    bgnice_tick
                fi
            fi
            kobo_battery_read; cur_st_bat=$_KB_CAP
            _wop=down
            { read -r _wop < /sys/class/net/wlan0/operstate; } 2>/dev/null || _wop=down
            _wcc=
            { read -r _wcc < /sys/class/net/wlan0/carrier_changes; } 2>/dev/null || _wcc=
            _wcc_due=0
            if [ -n "$_wcc" ]; then
                [ $((_wt % 10)) -eq 0 ] && _wcc_due=1
            else
                [ $((_wt % 4)) -eq 0 ] && _wcc_due=1
            fi
            if [ "$_wop" != "$last_st_wop" ] ||
                { [ -n "$_wcc" ] && [ "$_wcc" != "$last_st_wcc" ]; } ||
                { [ "$_wop" != down ] && [ -z "$last_st_ip" ]; } ||
                [ "$_wcc_due" = 1 ]; then
                last_st_wop=$_wop
                last_st_wcc=$_wcc
                if [ "$_wop" = down ]; then
                    cur_st_ip=
                else
                    cur_st_ip=$(kobo_wifi_ip 2>/dev/null)
                fi
            else
                cur_st_ip=$last_st_ip
            fi
            if type bt_is_on >/dev/null 2>&1 && bt_is_on; then
                type bt_audio_sync >/dev/null 2>&1 && bt_audio_sync
            fi
            cur_st_bta=
            [ -r "$W/bt.audio.name" ] && read -r cur_st_bta < "$W/bt.audio.name" 2>/dev/null || true
            if [ "$cur_st_bat" != "$last_st_bat" ] || [ "$cur_st_ip" != "$last_st_ip" ] || [ "$cur_st_bta" != "${last_st_bta:-}" ]; then
                last_st_bat=$cur_st_bat; last_st_ip=$cur_st_ip; last_st_bta=$cur_st_bta
                type status_write >/dev/null 2>&1 && status_write 2>/dev/null || true
            fi
            [ $((_wt % 2)) -eq 0 ] && bat_poke_tick
            [ $((_wt % 4)) -eq 0 ] && { type st_auto_tick >/dev/null 2>&1 && st_auto_tick; }
        else
            BAT_POKE_T=0
        fi
        [ $((_wt % 2)) -eq 0 ] && { type bat_log >/dev/null 2>&1 && bat_log; }
    done
}
