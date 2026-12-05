# SPDX-License-Identifier: GPL-3.0-or-later
# 电量统计：
#  - 容器启动时记下电量和时间（$W/bat.start），状态里给出“自 Android 启动以来每小时掉多少电”（batdrain，%/h）；
#    充电或电量回升时重新起算。少于 10 分钟或掉电不到 1 % 时不给（数字没意义）。
#  - $SYS/battery.log：最多每 10 分钟一行“时间 电量 是否充电 状态(run/frozen/saver)”，看门狗顺手写；
#    以后桌面可以据此画按天的耗电、分 Android 前台 / 冻结 / 屏保统计。超过 64 KB 截掉前一半。
bat_level() {
    b=$(kobo_battery 2>/dev/null)
    case "$b" in ''|*[!0-9]*) b=$(cat /sys/class/power_supply/*/capacity 2>/dev/null | head -1) ;; esac
    echo "$b"
}
bat_charging() { kobo_is_charging; }
bat_baseline() { # 起算点：uptime 秒 电量
    b=$(bat_level); case "$b" in ''|*[!0-9]*) return 0 ;; esac
    echo "$(cut -d. -f1 /proc/uptime) $b" > $W/bat.start
}
bat_state() { if [ -f $W/saver_frozen ]; then echo saver; elif [ -f $W/frozen ]; then echo frozen; else echo run; fi; }
bat_log() {
    read -r now _ < /proc/uptime 2>/dev/null || now=0
    now=${now%%.*}
    _bl_prev=-9999
    [ -r "$W/bat.logt" ] && read -r _bl_prev < "$W/bat.logt" 2>/dev/null || true
    [ $((now - ${_bl_prev:--9999})) -ge 600 ] || return 0
    echo "$now" > "$W/bat.logt"
    b=$(bat_level); case "$b" in ''|*[!0-9]*) return 0 ;; esac
    c=0; bat_charging && c=1
    f=$SYS/battery.log
    [ "$( { wc -c < $f; } 2>/dev/null || echo 0)" -gt 65536 ] && { tail -c 32768 $f > $f.tmp 2>/dev/null && mv -f $f.tmp $f; }
    echo "$(date +%s) $b $c $(bat_state)" >> $f
    # 充电或者电量回升：起算点重设
    set -- $(cat $W/bat.start 2>/dev/null)
    if [ $c = 1 ] || [ -z "$2" ] || [ "$b" -gt "$2" ]; then bat_baseline; fi
}
bat_status_lines() { # status_write 调用
    b=$(bat_level); set -- $(cat $W/bat.start 2>/dev/null)
    [ -n "$2" ] || return 0
    now=$(cut -d. -f1 /proc/uptime); el=$((now - $1))
    echo "batstart=$2"; echo "batmins=$((el / 60))"
    case "$b" in ''|*[!0-9]*) return 0 ;; esac
    if bat_charging || [ "$b" -gt "$2" ]; then bat_baseline; return 0; fi
    [ $el -ge 600 ] && [ $(($2 - b)) -ge 1 ] && awk -v d=$(($2 - b)) -v s=$el 'BEGIN { printf "batdrain=%.1f\n", d * 3600 / s }'
    return 0
}

# Drain buffered battery-detail rows into $SYS/data/.vd-battery-detail.log.
# BusyBox ash subshells inherit the parent's $$, so use /proc/self/stat for a unique
# per-process claim/rotation name. A mkdir lock serializes flush+rotation across
# watchdog, sleep_watch and stop.sh. Returns 0 as a no-op when the buffer is empty,
# the image is unmounted, or another process is already flushing.
bat_detail_flush() {
    local f file rot uid gid sz _bdf_pid _bdf_lock_pid _bdf_lock=0 _bdf_ready=1
    # Any flush attempt (successful or not) starts a fresh row count; the caller's
    # tick counter must not make us retry a fruitless flush on every 30s tick.
    bat_detail_buf_n=0
    { read -r _bdf_pid _ < /proc/self/stat; } 2>/dev/null || _bdf_pid=$$
    case "$_bdf_pid" in ''|*[!0-9]*) _bdf_pid=$$ ;; esac
    _bdf_lock_pid=$_bdf_pid
    if type pid_lock_acquire >/dev/null 2>&1; then
        pid_lock_acquire "$W/bat-detail.lock" 5 1 atomic-dir "$_bdf_lock_pid" || return 0
        _bdf_lock=1
    fi
    f="$W/bat-detail.flush.$_bdf_pid"
    if mv -f "$W/bat-detail.buf" "$f" 2>/dev/null && [ -s "$f" ] && [ -d "$SYS/data" ]; then
        file="$SYS/data/.vd-battery-detail.log"
        if [ "${bat_detail_file_ready:-0}" != 1 ] || [ ! -f "$file" ]; then
            _bdf_ready=0
            { read -r uid < "$W/verahome.uid"; } 2>/dev/null || uid=
            case "$uid" in
                ''|*[!0-9]*) ;;
                *) [ "$uid" -gt 0 ] && _bdf_ready=1 ;;
            esac
            if [ "$_bdf_ready" = 1 ] &&
                (umask 077; : >> "$file") && chown "0:$uid" "$file" && chmod 640 "$file"; then
                bat_detail_file_ready=1
            else
                _bdf_ready=0
            fi
        fi
        if [ "$_bdf_ready" = 1 ] && cat "$f" >> "$file" 2>/dev/null; then
            rm -f "$f"
            sz=$(wc -c < "$file" 2>/dev/null || echo 0)
            set -- $sz; sz=${1:-0}
            case "$sz" in ''|*[!0-9]*) sz=0 ;; esac
            if [ "$sz" -gt 524288 ]; then
                gid=$(stat -c %g "$file" 2>/dev/null || echo 0)
                case "$gid" in ''|*[!0-9]*) gid=0 ;; esac
                rot="$file.rot.$_bdf_pid"
                if (umask 077; tail -c 262144 "$file" > "$rot") &&
                    chown "0:$gid" "$rot" && chmod 640 "$rot"; then
                    mv -f "$rot" "$file" || rm -f "$rot"
                else
                    rm -f "$rot"
                fi
            fi
        fi
    fi
    rm -f "$f"
    [ "$_bdf_lock" = 1 ] && pid_lock_release "$W/bat-detail.lock" "$_bdf_lock_pid"
    return 0
}

# Libra 2's ricoh619 driver exposes RE_CAP (remaining mAh) as current_now.
# Keep uninterrupted battery-only intervals, using a dash for a state that changed.
bat_detail_tick() {
    local now up capacity voltage light color flags wifi bt pkg step drain
    if [ "$1" != 0 ] || [ -f "$W/frozen" ] || [ -f "$W/saver_frozen" ] || [ -f "$W/sleeping" ]; then
        bat_detail_previous=
        [ -s "$W/bat-detail.buf" ] && type bat_detail_flush >/dev/null 2>&1 && bat_detail_flush || true
        return 0
    fi
    if ! { read -r capacity < /sys/class/power_supply/mc13892_bat/current_now; } 2>/dev/null ||
       ! numeric "$capacity" || [ "$capacity" -gt 32767 ]; then
        bat_detail_previous=
        return 0
    fi
    read -r up _ < /proc/uptime || return 0
    up=${up%%.*}
    now=$(date +%s)
    voltage=-
    { read -r voltage < /sys/class/power_supply/mc13892_bat/voltage_now; } 2>/dev/null || true
    numeric "$voltage" && [ "$voltage" -ge 2500000 ] && [ "$voltage" -le 5000000 ] || voltage=-
    light=-; color=-; flags=; wifi=0; bt=0; pkg=-
    # The color attribute has no trailing newline on the Libra 2.
    { read -r light < "$KOBO_BL_BRIGHT"; } 2>/dev/null || true
    { read -r color < "$KOBO_BL_COLOR"; } 2>/dev/null || true
    numeric "$light" || light=-
    numeric "$color" || color=-
    [ "$light" != 0 ] || color=0
    if [ -d /sys/class/net/wlan0 ]; then
        wifi=-
        { read -r flags < /sys/class/net/wlan0/flags; } 2>/dev/null || flags=
        case "${flags#0x}" in ''|*[!0-9a-fA-F]*) ;; *) wifi=$((flags & 1)) ;; esac
    fi
    bt_is_on && bt=1
    { [ -f "$X/home/fg" ] && [ ! -L "$X/home/fg" ]; } &&
        { read -r pkg < "$X/home/fg"; } 2>/dev/null || pkg=-
    case "$pkg" in ''|*[!A-Za-z0-9._]*) pkg=- ;; esac
    [ "${#pkg}" -le 100 ] || pkg=-

    set -- ${bat_detail_previous:-}
    bat_detail_previous="$now $up $capacity $light $color $wifi $bt $pkg $voltage"
    [ "$#" -eq 9 ] || return 0
    step=$((up - $2))
    [ "$step" -ge 20 ] && [ "$step" -le 75 ] &&
        [ "$((now - $1 - step))" -ge -2 ] && [ "$((now - $1 - step))" -le 2 ] || return 0
    drain=$(($3 - capacity))
    # Ignore gauge reinitializations, but keep small increases to avoid rounding bias.
    [ "$drain" -ge -2 ] && [ "$drain" -le "$((step / 3 + 2))" ] || return 0
    [ "$4" = "$light" ] || light=-
    [ "$5" = "$color" ] || color=-
    [ "$6" = "$wifi" ] || wifi=-
    [ "$7" = "$bt" ] || bt=-
    [ "$8" = "$pkg" ] || pkg=-
    # Average the endpoints when both battery voltage readings are available.
    if [ "$9" != - ] && [ "$voltage" != - ]; then
        voltage=$((($9 + voltage) / 2))
    fi

    # Buffer in tmpfs: one flush per ~5 minutes instead of a direct ext4 append every 30s.
    # Create the 0600 buffer once; subsequent appends are pure shell builtins (no subshell).
    [ -s "$W/bat-detail.buf" ] || bat_detail_buf_n=0
    [ -f "$W/bat-detail.buf" ] || (umask 077; : >> "$W/bat-detail.buf")
    printf '%s %s %s %s %s %s %s %s %s\n' "$now" "$step" "$drain" "$light" "$color" "$wifi" "$bt" "$pkg" "$voltage" >> "$W/bat-detail.buf"
    bat_detail_buf_n=$(( ${bat_detail_buf_n:-0} + 1 ))
    [ "$bat_detail_buf_n" -ge "${BAT_DETAIL_FLUSH_ROWS:-10}" ] && [ -r "$W/verahome.uid" ] && bat_detail_flush || true
    return 0
}
