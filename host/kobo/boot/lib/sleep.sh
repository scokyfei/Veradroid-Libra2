# SPDX-License-Identifier: GPL-3.0-or-later
# Sleep / screensaver manager for Kobo Libra 2.
# Driven by hardware KEY_POWER (via veradroid-input -> action.sh power -> $W/power.fifo),
# VeraHome "sleep" command, and optional idle timeout ($SLEEP_TIMEOUT).

# 透明息屏：每次休眠实时读设置（sleep_watch 是开机时 fork 的独立子进程，不能只靠启动时的环境变量）。
saver_trans_on() {
    _st=
    [ -r "$X/settings" ] && _st=$(sed -n 's/^KFB_SAVER_TRANS=\([01]\)$/\1/p' "$X/settings" 2>/dev/null | tail -1)
    [ -n "$_st" ] || case "${KFB_SAVER_TRANS:-}" in 0|1) _st=$KFB_SAVER_TRANS ;; esac
    [ -n "$_st" ] || { [ -r "$SYS/settings.conf" ] && _st=$(sed -n 's/^KFB_SAVER_TRANS=\([01]\)$/\1/p' "$SYS/settings.conf" 2>/dev/null | tail -1); }
    [ "$_st" = 1 ]
}

# PNG 是否带透明通道：文件头第 26 字节是颜色类型，4 / 6 带 alpha；3（调色板）含 tRNS 块也带透明。
saver_png_alpha() {
    case "$(dd if="$1" bs=1 skip=1 count=3 2>/dev/null)" in PNG) ;; *) return 1 ;; esac
    ct=$(dd if="$1" bs=1 skip=25 count=1 2>/dev/null | od -An -tu1 2>/dev/null | tr -d ' ')
    case "$ct" in
        4|6) return 0 ;;
        3) dd if="$1" bs=4096 count=1 2>/dev/null | grep -q tRNS && return 0 ;;
    esac
    return 1
}

saver_resolve_img() {
    case "$1" in
        "$SYS/data/media/0/Screensaver/"*)
            c="$SYS/data/media/0/Screensaver/.vd-cache/sd-${1##*/}.png"
            [ -f "$c" ] && { echo "$c"; return 0; } ;;
        "$VD/screensaver/"*)
            c="$SYS/data/media/0/Screensaver/.vd-cache/vd-${1##*/}.png"
            [ -f "$c" ] && { echo "$c"; return 0; } ;;
    esac
    echo "$1"
}

screensaver_show() {
    list=$W/saver.list
    : > "$list"
    smode=; sone=
    type saver_choice >/dev/null 2>&1 && saver_choice
    if [ "$smode" = one ] && [ -n "$sone" ]; then
        echo "$sone" >> "$list"
    elif [ "$smode" = kindle ]; then
        for d in /mnt/onboard/.kobo/screensaver /mnt/onboard/.adds/koreader/screensaver; do
            [ -d "$d" ] || continue
            for f in "$d"/*.[pP][nN][gG] "$d"/*.[jJ][pP][gG] "$d"/*.[jJ][pP][eE][gG] "$d"/*.[bB][mM][pP] "$d"/*.[gG][iI][fF]; do
                [ -f "$f" ] && [ ! -L "$f" ] && echo "$f" >> "$list"
            done
            [ -s "$list" ] && break
        done
    else
        for d in "$VD/screensaver" "$SYS/data/media/0/Screensaver" /mnt/onboard/.kobo/screensaver; do
            [ -d "$d" ] || continue
            for f in "$d"/*.[pP][nN][gG] "$d"/*.[jJ][pP][gG] "$d"/*.[jJ][pP][eE][gG] "$d"/*.[bB][mM][pP] "$d"/*.[gG][iI][fF] "$d"/*.[wW][eE][bB][pP]; do
                [ -f "$f" ] && [ ! -L "$f" ] || continue
                case "$f" in */default.png|*/default.PNG) continue ;; esac
                echo "$f" >> "$list"
            done
        done
    fi
    n=$(wc -l < "$list" 2>/dev/null | tr -d ' ')
    fb_img="$VD/bin/fbink-img"
    [ -x "$fb_img" ] || fb_img="$FBINK"
    if [ "${n:-0}" -gt 0 ] && [ -x "$fb_img" ]; then
        i=$(cat "$W/saver.index" 2>/dev/null || echo 0)
        case "$i" in ''|*[!0-9]*) i=0 ;; esac
        i=$(( (i % n) + 1 ))
        echo "$i" > "$W/saver.index"
        img=$(sed -n "${i}p" "$list")
        draw_img=$(saver_resolve_img "$img")
        if [ -f "$draw_img" ]; then
            # 透明息屏只对用户自己的图生效：带 alpha 的 PNG 不清屏、不整屏闪，直接叠在当前阅读画面上。
            trans=0
            case "$img" in
                "$VD/screensaver/"*|"$SYS/data/media/0/Screensaver/"*)
                    type saver_trans_on >/dev/null 2>&1 && saver_trans_on && saver_png_alpha "$draw_img" && trans=1 ;;
            esac
            if [ "$trans" = 1 ]; then
                if "$fb_img" -q -i "$draw_img" -g w=-2,h=-2,halign=CENTER,valign=CENTER,dither >/dev/null 2>&1; then
                    t "screensaver: $img (transparent, over the page)"
                    return 0
                fi
                t "screensaver: transparent fbink failed for $draw_img, keeping the page"
                return 0
            fi
            if "$fb_img" -q -c -f -i "$draw_img" -g w=-2,h=-2,halign=CENTER,valign=CENTER,dither >/dev/null 2>&1; then
                t "screensaver: $img"
                return 0
            fi
            t "screensaver: fbink failed for $draw_img"
        fi
    fi
    splash "已休眠 · 按电源键唤醒" 40 || true
}

kobo_rtc_wakeup_set() { # $1 = enabled|disabled
    want=$1
    _rtc_sys=${RTC_SYS:-/sys/class/rtc}
    if [ "$want" = disabled ]; then
        for _wa in "$_rtc_sys"/rtc*/wakealarm; do
            [ -w "$_wa" ] && echo 0 > "$_wa" 2>/dev/null || true
        done
    fi
    # One generic pass covers snvs-rtc-lp, rtc_ricoh619 and bd71828/bd71827-rtc.
    _rtc_covered=0
    for _wf in "$_rtc_sys"/rtc*/device/power/wakeup; do
        [ -e "$_wf" ] || continue
        _rtc_covered=1
        [ -w "$_wf" ] && echo "$want" > "$_wf" 2>/dev/null || true
    done
    # Legacy platform paths only when the generic class walk found no wakeup node.
    if [ "$_rtc_covered" = 0 ]; then
        for _wf in /sys/devices/platform/soc/2100000.aips-bus/21a8000.i2c/i2c-2/2-0032/rtc_ricoh619/power/wakeup \
                   /sys/devices/platform/soc/2000000.aips-bus/20cc000.snvs/20cc000.snvs:snvs-rtc-lp/power/wakeup; do
            [ -w "$_wf" ] && echo "$want" > "$_wf" 2>/dev/null || true
        done
    fi
}

kobo_wake_irq_sum() {
    _hall_on=${1:-1}
    if [ "$_hall_on" = 0 ]; then
        # SleepCover wakeups are disabled (HALL_COVER=0): ignore Hall / lid IRQs, count only real keys.
        awk '
            $NF == "Power" || $NF == "PageUp" || $NF == "PageDown" { s += $2; next }
            tolower($NF) ~ /(pwr|power)[-_]?(key|btn|button)/ { s += $2 }
            END { print s + 0 }
        ' "${WAKE_INTERRUPTS:-/proc/interrupts}" 2>/dev/null
        return 0
    fi
    awk '
        $NF == "Power" || $NF == "Hall" || $NF == "PageUp" || $NF == "PageDown" { s += $2; next }
        tolower($NF) ~ /(pwr|power)[-_]?(key|btn|button)|hall|lid/ { s += $2 }
        END { print s + 0 }
    ' "${WAKE_INTERRUPTS:-/proc/interrupts}" 2>/dev/null
}

# Read one raw setting from settings.conf (no _ST_CACHED: a live suspend must see the latest toggle).
sleep_setting_get() {
    _ssg_key=$1; _ssg_def=$2; _ssg_val=
    if [ -r "$SYS/settings.conf" ]; then
        while IFS='=' read -r _ssg_k _ssg_v; do
            [ "$_ssg_k" = "$_ssg_key" ] && _ssg_val=$_ssg_v
        done < "$SYS/settings.conf" 2>/dev/null
    fi
    [ -n "$_ssg_val" ] || _ssg_val=$_ssg_def
    echo "$_ssg_val"
}

# 磁吸保护壳休眠：控制 Hall 传感器是否能把机器从 mem 深度休眠里唤醒。
kobo_hall_wakeup_set() {
    want=$1
    _hw=${HALL_WAKE_NODE:-/sys/devices/platform/gpio-keys/Hall.deepslp_wake_en}
    [ -w "$_hw" ] && echo "$want" > "$_hw" 2>/dev/null || true
}

kobo_hall_wakeup_sync() {
    _hs=$(sleep_setting_get HALL_COVER 1)
    case "$_hs" in 0) ;; *) _hs=1 ;; esac
    kobo_hall_wakeup_set "$_hs"
}

# mtime + size + inode: settings_conf_set replaces settings.conf atomically, and vfat's
# 1 s mtime resolution alone would miss two changes in the same second.
sleep_cfg_stamp() { stat -c '%Y %s %i' "$SYS/settings.conf" 2>/dev/null || stat -f '%m %z %i' "$SYS/settings.conf" 2>/dev/null || true; }

sleep_timeout_get() {
    _cfg_now=$(sleep_cfg_stamp)
    _cfg_seen=
    [ -f "$W/sleep.cfg.seen" ] && read -r _cfg_seen < "$W/sleep.cfg.seen" 2>/dev/null || true
    if [ -n "${_ST_CACHED:-}" ] && [ -f "$W/sleep.cfg.seen" ] && [ "$_cfg_now" = "$_cfg_seen" ]; then
        echo "$_ST_CACHED"
        return 0
    fi
    _to=
    if [ -r "$SYS/settings.conf" ]; then
        while IFS='=' read -r _sk _sv; do
            [ "$_sk" = SLEEP_TIMEOUT ] && _to=$_sv
        done < "$SYS/settings.conf" 2>/dev/null
        printf '%s\n' "$_cfg_now" > "$W/sleep.cfg.seen" 2>/dev/null || true
    fi
    case "$_to" in
        ''|*[!0-9]*) _to=${SLEEP_TIMEOUT:-600} ;;
    esac
    _ST_CACHED=$_to
    echo "$_to"
}

sleep_wait_1s() {
    # Interruptible 1s wait: wakes immediately if user presses power/wake while waiting for EPDC VEE stable.
    if [ "${SLEEP_FIFO_READY:-0}" = 1 ]; then
        if read -t 1 -r _ev <&4 2>/dev/null; then
            case "$_ev" in
                wake|power|toggle) return 2 ;;
            esac
        fi
    else
        sleep 1
    fi
    return 0
}

sleep_ext_power() {
    if type kobo_ext_power >/dev/null 2>&1; then
        kobo_ext_power
    else
        kobo_is_charging
    fi
}

sleep_stop_idle_mtp() {
    type usb_mtp_running >/dev/null 2>&1 && usb_mtp_running || return 0
    usb_mtp_active && return 1
    usb_mtp_stop idle || return 1
    USB_MTP=0
    (
        type settings_load >/dev/null 2>&1 && settings_load
        type settings_publish >/dev/null 2>&1 && settings_publish
        type status_write >/dev/null 2>&1 && status_write
    )
    return 0
}

kobo_deep_suspend() {
    # Enter true Linux mem suspend on Kobo Libra 2 (drops standby draw from ~1.8%/h / 34mA to ~0.1%/h).
    # Skip while on external power to keep charging and SSH available.
    # Spurious RTC/PMIC wakeups (e.g. Android 10-min healthd/AlarmManager alarmtimer) are filtered by
    # checking hardware Power/Hall IRQ counters in /proc/interrupts and immediately re-suspending.
    # Return codes:
    #   0 = resumed by real user wakeup (Power key / Hall sleepcover)
    #   2 = cancelled by user power/wake press during pre-suspend wait
    #   1 = skipped or failed (caller stays in screensaver fallback)
    [ -w /sys/power/state ] && grep -qw mem /sys/power/state 2>/dev/null || return 1
    sleep_ext_power && return 1
    [ -f "$W/saver_nofreeze" ] && return 1

    sleep_stop_idle_mtp || return 1
    # HALL_COVER=0 disables magnetic SleepCover sleep/wake (including mem suspend wakeups).
    hall_on=$(sleep_setting_get HALL_COVER 1)
    case "$hall_on" in 0) ;; *) hall_on=1 ;; esac
    # Pause Bluetooth radio before mem suspend.
    if type bt_is_on >/dev/null 2>&1 && bt_is_on; then
        echo 1 > "$W/sleep.bt"
        bt_radio_off 2>/dev/null || true
    else
        rm -f "$W/sleep.bt"
    fi

    # Power off SDIO Wi-Fi (8723ds + sdio_wifi_pwr) so the radio cannot block suspend or leak current.
    if [ "$(kobo_wifi_enabled)" = 1 ]; then
        echo 1 > "$W/sleep.wifi"
        kobo_wifi_set 0
        t "sleep: wifi powered off for deep suspend"
    elif [ ! -f "$W/sleep.wifi" ]; then
        rm -f "$W/sleep.wifi"
    fi

    sync

    # Kobo Libra 2 (1264x1680) mxc_epdc_v2_fb enforces dwSafeTicksEP3V3 = 900 ticks (9.0s @ HZ=100)
    # after epdc_powerdown() for VEE rail stabilization; earlier /sys/power/state writes fail with -2.
    # Wait interruptibly until >= 10s have elapsed since screensaver draw (and EPDC power_state is off).
    t0=$(cat "$W/saver.t0" 2>/dev/null || echo 0)
    case "$t0" in ''|*[!0-9]*) t0=0 ;; esac
    w=0
    while [ $w -lt 12 ]; do
        if sleep_ext_power; then
            [ -w /sys/power/state-extended ] && echo 0 > /sys/power/state-extended 2>/dev/null || true
            t "sleep: deep suspend aborted (charger connected)"
            return 1
        fi
        now=$(date +%s)
        pstate=$(cat /sys/class/graphics/fb0/power_state 2>/dev/null || echo off)
        if [ "$pstate" = off ] && { [ "$t0" -eq 0 ] || [ $((now - t0)) -ge 10 ] || [ "$now" -lt "$t0" ]; }; then
            break
        fi
        sleep_wait_1s
        if [ $? -eq 2 ]; then
            [ -w /sys/power/state-extended ] && echo 0 > /sys/power/state-extended 2>/dev/null || true
            t "sleep: deep suspend cancelled by user wakeup"
            return 2
        fi
        w=$((w + 1))
    done

    rc=1
    spurious_burst=0
    spurious_t0=0
    while :; do
        sleep_ext_power && { rc=1; break; }
        i=0
        mem_ok=0
        rm -f "$W/suspend.err"
        [ -w /sys/power/state-extended ] && echo 1 > /sys/power/state-extended 2>/dev/null || true
        # Disable hardware RTC wakeups across mem suspend; also guard against kernel alarmtimer
        # re-arming rtc_ricoh619 inside suspend_devices_and_enter() via Power/Hall IRQ check below.
        kobo_rtc_wakeup_set disabled
        irq_before=$(kobo_wake_irq_sum "$hall_on")
        while [ $i -lt 8 ]; do
            sleep_ext_power && break
            i=$((i + 1))
            input_before=$(stat -c %Y "$W/lastinput" 2>/dev/null || echo 0)
            kobo_hall_wakeup_set "$hall_on"
            if echo mem > /sys/power/state 2>"$W/suspend.err"; then
                mem_ok=1
                break
            fi
            sleep_wait_1s
            if [ $? -eq 2 ]; then
                kobo_rtc_wakeup_set enabled
                [ -w /sys/power/state-extended ] && echo 0 > /sys/power/state-extended 2>/dev/null || true
                t "sleep: deep suspend cancelled by user wakeup (after $i tries)"
                return 2
            fi
        done

        if [ "$mem_ok" -ne 1 ]; then
            rc=1
            break
        fi

        # Give evdev/PMIC IRQ accounting a moment to settle, then check whether the
        # power key/Hall sensor (or veradroid-input's lastinput stamp) woke us.
        usleep 200000
        irq_after=$(kobo_wake_irq_sum "$hall_on")
        input_after=$(stat -c %Y "$W/lastinput" 2>/dev/null || echo 0)
        if [ "${irq_after:-0}" != "${irq_before:-0}" ] || [ "${input_after:-0}" -gt "${input_before:-0}" ]; then
            rc=0
            t "sleep: real user wakeup from mem suspend (tries=$i irq $irq_before->$irq_after input $input_before->$input_after)"
            break
        fi

        # If a charger was plugged in during mem suspend, stay in charging screensaver (do not light up screen).
        if sleep_ext_power; then
            rc=1
            t "sleep: mem suspend ended on charger connect, staying in charging screensaver"
            break
        fi

        # One last 1 s look before declaring a spurious wakeup: on BD71828 the power key
        # may only reach us through evdev -> veradroid-input -> $W/power.fifo (fd 4), while
        # its IRQ line name is filtered out above. Never re-suspend before checking both.
        sleep_wait_1s
        _fifo_wake=$?
        irq_after=$(kobo_wake_irq_sum "$hall_on")
        input_after=$(stat -c %Y "$W/lastinput" 2>/dev/null || echo 0)
        if [ "$_fifo_wake" -eq 2 ]; then
            rc=0
            t "sleep: real user wakeup from mem suspend (tries=$i fifo)"
            break
        fi
        if [ "${irq_after:-0}" != "${irq_before:-0}" ] || [ "${input_after:-0}" -gt "${input_before:-0}" ]; then
            rc=0
            t "sleep: real user wakeup from mem suspend (tries=$i irq $irq_before->$irq_after input $input_before->$input_after)"
            break
        fi

        # Spurious wakeup (e.g. kernel alarmtimer / rtc_ricoh61x 10-min alarm or PMIC noise): re-suspend silently.
        now_s=$(date +%s)
        if [ "$spurious_t0" -eq 0 ] || [ $((now_s - spurious_t0)) -gt 30 ]; then
            spurious_t0=$now_s
            spurious_burst=1
        else
            spurious_burst=$((spurious_burst + 1))
        fi
        t "sleep: ignoring spurious mem wakeup (tries=$i irq=$irq_after burst=$spurious_burst), re-suspending"
        if [ "$spurious_burst" -ge 5 ]; then
            t "sleep: spurious wakeup burst limit reached, falling back to screensaver"
            rc=1
            break
        fi
    done

    # Resume subsystems immediately on real wakeup or fallback.
    kobo_rtc_wakeup_set enabled
    [ -w /sys/power/state-extended ] && echo 0 > /sys/power/state-extended 2>/dev/null || true
    usleep 250000
    if [ "$rc" -ne 0 ]; then
        err=$(tr '\n' ' ' < "$W/suspend.err" 2>/dev/null)
        t "sleep: left deep suspend (rc=$rc err=${err:-charger_or_retry})"
    fi
    return $rc
}

audio_active() {
    [ -f "$X/audio.active" ] || return 1
    _am=$(stat -c %Y "$X/audio.active" 2>/dev/null || echo 0)
    _an=$(date +%s)
    [ "$_am" -gt 0 ] && [ $((_an - _am)) -lt 10 ]
}

sleep_transfer_busy() {
    [ -f "$W/fwd.id" ] || alive "$W/installing" || [ -f "$W/compile.lock" ] || alive "$W/compile.guard" \
        || audio_active \
        || { type usb_mtp_active >/dev/null 2>&1 && usb_mtp_active; }
}

# A WeRead speed-profile refresh may keep Android unfrozen but must not block the idle
# sleep timeout (frontlight off / screensaver). Only the actual freeze/suspend decision
# waits for the refresh (pid or an in-flight spawn holding the lock).
sleep_freeze_busy() {
    sleep_transfer_busy || alive "$W/weread.prof.pid" || [ -d "$W/weread.prof.lock" ]
}

kobo_enter_sleep() {
    [ -f "$W/saver_frozen" ] || [ -f "$W/sleeping" ] && return 0
    touch "$W/sleeping"
    kfb_sleep_flag_set
    type lock_request >/dev/null 2>&1 && lock_request
    usleep 250000
    cur_fl=$(kobo_light_get)
    if [ "${cur_fl:-0}" -eq 0 ] && [ -f "$W/fl.dimmed" ]; then
        dim_fl=$(tr -cd '0-9' < "$W/fl.dimmed" 2>/dev/null)
        [ "${dim_fl:-0}" -gt 0 ] && cur_fl=$dim_fl
        rm -f "$W/fl.dimmed"
    fi
    echo "${cur_fl:-0}" > "$W/sleep.fl"
    kobo_light_set 0
    screensaver_show
    # Persist buffered battery detail rows before Android freezes and/or mem-suspends.
    type bat_detail_flush >/dev/null 2>&1 && bat_detail_flush || true
    # Charging sleep: let the WeRead speed-profile refresh run before deciding to freeze.
    # It publishes $W/weread.prof.pid (or holds weread.prof.lock mid-spawn), so
    # sleep_freeze_busy below keeps Android unfrozen until the refresh finishes.
    if sleep_ext_power && type weread_prof_refresh_try >/dev/null 2>&1; then
        weread_prof_refresh_try sleep || true
    fi
    if ! sleep_stop_idle_mtp || sleep_freeze_busy; then
        touch "$W/saver_nofreeze"
        if alive "$W/weread.prof.pid" || [ -d "$W/weread.prof.lock" ]; then
            t "sleep: WeRead speed-profile refresh in progress, leaving android running"
        else
            t "sleep: transfer/install in progress, leaving android running"
        fi
    else
        android_freeze && touch "$W/saver_frozen"
        type wifi_ps_restore >/dev/null 2>&1 && wifi_ps_restore
    fi
    date +%s > "$W/saver.t0"
    t "sleep: entered screensaver (saved frontlight=$cur_fl)"

    kobo_deep_suspend
    ds_rc=$?
    if [ "$ds_rc" -eq 0 ]; then
        kobo_exit_sleep
        MEM_WAKE_TS=$(date +%s)
        date +%s > "$W/wake.ts" 2>/dev/null || true
    elif [ "$ds_rc" -eq 2 ]; then
        kobo_exit_sleep
    fi
}

kobo_exit_sleep() {
    [ -f "$W/sleeping" ] || [ -f "$W/saver_frozen" ] || return 0
    # Tell action.sh a wakeup just happened, so a trailing KEY_POWER release cannot fire POWER_SHORT.
    date +%s > "$W/wake.ts" 2>/dev/null || true
    [ -w /sys/power/state-extended ] && echo 0 > /sys/power/state-extended 2>/dev/null || true
    if [ -f "$W/saver_nofreeze" ]; then
        rm -f "$W/saver_nofreeze"
    else
        android_thaw 2>/dev/null || true
    fi
    rm -f "$W/saver_frozen" "$W/sleeping"
    if [ -f "$W/sleep.fl" ]; then
        kobo_light_set "$(cat "$W/sleep.fl" 2>/dev/null)"
        rm -f "$W/sleep.fl"
    fi
    touch "$W/lastinput" 2>/dev/null || true
    kfb_touch_lasttouch
    rm -f "$X/ctl/sleep"
    # Reset vinput slot state again after opening the sleep gate so any stale Elan resume event is cleared.
    type vinput_reset >/dev/null 2>&1 && vinput_reset thaw
    epd_send REDRAW
    type status_write >/dev/null 2>&1 && status_write 2>/dev/null || true
    if [ -f "$W/sleep.wifi" ]; then
        rm -f "$W/sleep.wifi"
        ( (
            kobo_wifi_set 1
            type hostnet_write >/dev/null 2>&1 && hostnet_write
            type wifi_ps_set >/dev/null 2>&1 && wifi_ps_set on
            type status_write >/dev/null 2>&1 && status_write 2>/dev/null || true
            t "sleep: wifi restored after wakeup"
        ) </dev/null >>"$LOG" 2>&1 & )
    fi
    if [ -f "$W/sleep.bt" ]; then
        rm -f "$W/sleep.bt"
        ( (
            if type bt_radio_on >/dev/null 2>&1 && bt_radio_on; then
                type bt_bridge_start >/dev/null 2>&1 && bt_bridge_start
                type bt_audio_sync >/dev/null 2>&1 && bt_audio_sync
                type status_write >/dev/null 2>&1 && status_write 2>/dev/null || true
                t "sleep: bluetooth restored after wakeup"
            fi
        ) </dev/null >>"$LOG" 2>&1 & )
    fi
    t "sleep: woke up and redrew screen"
}

sleep_watch() {
    pf=$W/power.fifo
    rm -f "$pf"; mkfifo "$pf" 2>/dev/null || return 1
    chmod 666 "$pf"
    touch "$W/lastinput" 2>/dev/null || true
    kfb_touch_lasttouch
    exec 4<>"$pf"
    SLEEP_FIFO_READY=1
    MEM_WAKE_TS=0
    SUSPEND_BACKOFF_UNTIL=0
    WD_CHK_TICK=0
    WD_RESTARTS=0
    while :; do
        # Recheck active transfers promptly while the screensaver is up.
        sw_timeout=30
        [ -f "$W/saver_nofreeze" ] && sw_timeout=5
        if read -t "$sw_timeout" -r ev <&4 2>/dev/null; then
            case "$ev" in
                toggle|power)
                    if [ -f "$W/sleeping" ] || [ -f "$W/saver_frozen" ]; then
                        SUSPEND_BACKOFF_UNTIL=0
                        kobo_exit_sleep
                    else
                        now=$(date +%s)
                        if [ "${MEM_WAKE_TS:-0}" -gt 0 ] && [ $((now - MEM_WAKE_TS)) -lt 2 ]; then
                            t "sleep: ignoring trailing $ev right after mem wakeup"
                            continue
                        fi
                        SUSPEND_BACKOFF_UNTIL=0
                        kobo_enter_sleep
                    fi ;;
                sleep) SUSPEND_BACKOFF_UNTIL=0; kobo_enter_sleep ;;
                wake)  SUSPEND_BACKOFF_UNTIL=0; kobo_exit_sleep ;;
            esac
            continue
        fi
        # Mutual supervision: check watchdog every ~30s while awake (replaces separate wd_guard shell).
        if [ ! -f "$W/frozen" ] && [ ! -f "$W/saver_frozen" ] && [ ! -f "$W/restarting" ]; then
            _sw_stop=
            [ -r /tmp/veradroid-stop.pid ] && read -r _sw_stop < /tmp/veradroid-stop.pid 2>/dev/null || true
            if { [ -z "$_sw_stop" ] || ! kill -0 "$_sw_stop" 2>/dev/null; } && kill -0 "$P" 2>/dev/null && ! alive "$W/watchdog.pid"; then
                if [ "$WD_RESTARTS" -lt 5 ]; then
                    WD_RESTARTS=$((WD_RESTARTS + 1))
                    t "sleep: watchdog (pid $(cat "$W/watchdog.pid" 2>/dev/null)) is gone, restarting it ($WD_RESTARTS/5)"
                    watchdog &
                    echo $! > "$W/watchdog.pid"
                    type host_oom_protect >/dev/null 2>&1 && host_oom_protect
                fi
            fi
        fi
        # While sleeping in screensaver fallback (e.g. unplugged after charging sleep or transient suspend failure),
        # automatically upgrade to true mem deep suspend once not charging.
        if [ -f "$W/sleeping" ]; then
            if [ -f "$W/saver_nofreeze" ] && ! sleep_ext_power &&
                { alive "$W/weread.prof.pid" || [ -d "$W/weread.prof.lock" ]; }; then
                t "sleep: charger unplugged during WeRead speed-profile refresh, aborting refresh to enter suspend"
                if type weread_prof_abort >/dev/null 2>&1; then
                    weread_prof_abort
                else
                    _wp=$(cat "$W/weread.prof.pid" 2>/dev/null)
                    [ -n "$_wp" ] && kill -TERM "$_wp" 2>/dev/null || true
                    rm -f "$W/weread.prof.pid"
                    rm -rf "$W/weread.prof.lock" 2>/dev/null || true
                fi
            fi
            if [ -f "$W/saver_nofreeze" ] && ! sleep_freeze_busy; then
                [ -f "$W/sleeping" ] || continue
                rm -f "$W/saver_nofreeze"
                [ -f "$W/sleeping" ] || continue
                if android_freeze; then
                    touch "$W/saver_frozen"
                    type wifi_ps_restore >/dev/null 2>&1 && wifi_ps_restore
                elif [ -f "$W/sleeping" ]; then
                    touch "$W/saver_nofreeze"
                fi
            fi
            [ -f "$W/sleeping" ] || continue
            now=$(date +%s)
            if ! sleep_ext_power && [ ! -f "$W/saver_nofreeze" ] && [ "$now" -ge "${SUSPEND_BACKOFF_UNTIL:-0}" ]; then
                kobo_deep_suspend
                ds_rc=$?
                if [ "$ds_rc" -eq 0 ]; then
                    SUSPEND_BACKOFF_UNTIL=0
                    kobo_exit_sleep
                    MEM_WAKE_TS=$(date +%s)
                elif [ "$ds_rc" -eq 2 ]; then
                    SUSPEND_BACKOFF_UNTIL=0
                    kobo_exit_sleep
                elif ! sleep_ext_power; then
                    SUSPEND_BACKOFF_UNTIL=$(( $(date +%s) + 120 ))
                fi
            fi
            continue
        fi
        # Check idle time on battery and on external power.
        to=$(sleep_timeout_get)
        case "$to" in ''|0|*[!0-9]*) continue ;; esac
        last=$(stat -c %Y "$W/lastinput" 2>/dev/null || echo 0)
        now=$(date +%s)
        if [ "$last" -gt "$now" ]; then
            touch "$W/lastinput" 2>/dev/null || true
            kfb_touch_lasttouch
            last=$now
        fi
        if [ "$last" -gt 0 ] && [ $((now - last)) -ge "$to" ]; then
            if sleep_transfer_busy; then
                touch "$W/lastinput" 2>/dev/null || true
                kfb_touch_lasttouch
                continue
            fi
            t "sleep: idle ${to}s reached (extpwr=$(sleep_ext_power && echo 1 || echo 0))"
            kobo_enter_sleep
        fi
    done
}
