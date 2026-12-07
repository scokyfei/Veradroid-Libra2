# SPDX-License-Identifier: GPL-3.0-or-later
# 看着 Android 开机：把它自己的 boot_progress 事件换成进度条和文字；开机完成（或超时）就放开显示桥。
boot_stage() {   # $1 = 最后一个 boot_progress 事件名（可为空）→ 设 PCT / TXT
    case "$1" in
    boot_progress_enable_screen)   PCT=92; TXT="正在显示桌面" ;;
    boot_progress_ams_ready)       PCT=86; TXT="准备桌面" ;;
    boot_progress_pms_ready)       PCT=78; TXT="准备桌面" ;;
    boot_progress_pms_scan_end)    PCT=72; TXT="应用已就绪" ;;
    boot_progress_pms_data_scan_start) PCT=64; TXT="扫描已安装的应用" ;;
    boot_progress_pms_system_scan_start) PCT=60; TXT="扫描系统应用" ;;
    boot_progress_pms_start)       PCT=57; TXT="启动包管理" ;;
    boot_progress_system_run)      PCT=52; TXT="启动系统服务" ;;
    boot_progress_preload_end)     PCT=48; TXT="启动系统服务" ;;
    boot_progress_preload_start)   PCT=34; TXT="加载常用类库" ;;
    boot_progress_start)           PCT=28; TXT="启动 Android" ;;
    *)                             PCT=20; TXT="正在启动 Android 内核服务" ;;
    esac
}

# 开机画面上“已用时间”每 5 秒走一次；PackageManager 在优化（dexopt）应用时写出是第几个、哪个应用
# （logcat 里 PackageManager.DexOptimizer 的 "Running dexopt … pkg=…"；只在包管理阶段看，过滤到这一个标签，很便宜）
boot_tick() {
    type splash_tick >/dev/null 2>&1 || return 0
    if [ -n "${_BW_DX:-}" ]; then
        dn=$(printf '%s\n' "$_BW_DX" | grep -c .)
        dp=$(printf '%s\n' "$_BW_DX" | tail -n 1 | sed -n 's/.* pkg=\([A-Za-z0-9._]*\).*/\1/p')
        echo "正在优化应用 第 $dn 个 · ${dp:-?}" > "$W/splash.dexopt"
    fi
    splash_tick
}
bw_now() {
    read -r bw_uptime bw_idle < /proc/uptime
    printf '%s\n' "${bw_uptime%%.*}"
}

boot_watch() {
    rm -f "$W/splash.dexopt" "$W/boot_completed"
    last=0; last_txt=; forced=; screen_since=
    base_stall=${KFB_BOOT_TIMEOUT:-300}
    case "$base_stall" in *[!0-9]*) base_stall=300 ;; esac
    grace_cap=900
    grace_mode=0
    if [ -f "$VD/state/boot.dexopt.grace" ] ||
        [ ! -e "$SYS/data/dalvik-cache/arm/system@framework@boot-framework.art" ]; then
        grace_mode=1
    fi
    started=$(bw_now)
    elapsed=0
    while kill -0 "$P" 2>/dev/null; do
        # Single chroot call per poll with LD_PRELOAD so Bionic jemalloc avoids madvise ENOSYS.
        # During PMS scan (PCT 57..85), fetch DexOptimizer progress in the same chroot instead of a second fork.
        _bw_cmd='export PATH=/system/bin LD_PRELOAD=/system/lib/libkobo_madvise.so:/system/lib/libvdshim.so; logcat -b events -d 2>/dev/null | grep boot_progress; echo "BC=$(getprop sys.boot_completed)"'
        if [ "${PCT:-0}" -ge 57 ] && [ "${PCT:-0}" -lt 86 ]; then
            _bw_cmd="$_bw_cmd; logcat -d -s PackageManager.DexOptimizer 2>/dev/null | grep 'Running dexopt' | sed 's/^/DX=/'"
        fi
        out=$($(vd_in) /system/bin/sh -c "$_bw_cmd" 2>/dev/null)
        elapsed=$(( $(bw_now) - started ))
        done_flag=$(printf '%s\n' "$out" | sed -n 's/^BC=//p' | tail -1)
        ev=$(printf '%s\n' "$out" | grep 'boot_progress' | tail -1 | sed 's/.* I \(boot_progress[a-z_]*\).*/\1/')
        _BW_DX=$(printf '%s\n' "$out" | sed -n 's/^DX=//p')
        case "$ev" in boot_progress*) ;; *) ev= ;; esac
        if [ "$done_flag" = 1 ]; then
            touch "$W/boot_completed"
            splash_update 100 "启动完成"
            rm -f "$W/boot.retry"
            break
        fi
        # Older images can enable the screen without setting sys.boot_completed.
        if [ "$ev" = boot_progress_enable_screen ] && [ -z "$forced" ]; then
            screen_since=${screen_since:-$elapsed}
            if [ $((elapsed - screen_since)) -ge 120 ]; then
                t "boot watch: screen enabled but sys.boot_completed never set: releasing the display"
                rm -f "$W/boot.retry"
                break
            fi
        fi

        boot_stage "$ev"
        if [ -z "$ev" ]; then
            PCT=$((20 + elapsed / 4))
            [ "$PCT" -le 45 ] || PCT=45
        fi
        if [ "$PCT" -lt 60 ] && [ "$last" -lt 60 ] && pidof dex2oat >/dev/null 2>&1; then
            # The container shares the host PID namespace. Keep grace across gaps between dex2oat processes.
            grace_mode=1
            [ "$PCT" -ge "$last" ] || PCT=$last
            TXT="正在首次优化系统，请稍候"
        fi
        if [ "$PCT" -ge "$last" ]; then
            if [ -z "$forced" ] && { [ "$PCT" -gt "$last" ] || [ "$TXT" != "$last_txt" ]; }; then
                splash_update "$PCT" "$TXT"
            fi
            last=$PCT
            last_txt=$TXT
        fi

        stall=$base_stall
        watch_limit=360
        [ "$stall" -le "$watch_limit" ] || watch_limit=$stall
        if [ "$grace_mode" = 1 ]; then
            stall=$grace_cap
            watch_limit=$grace_cap
        elif [ -z "$forced" ] && [ "$elapsed" -ge 120 ] && [ "$last" -lt 60 ]; then
            splash_update 90 "正在显示桌面"
            splash_end
            forced=1
            t "boot watch: forced splash end after ${elapsed}s (last=$last%)"
        fi

        if [ "$elapsed" -ge "$stall" ] && [ "$last" -lt 60 ]; then
            if [ -f "$W/boot.retry" ]; then
                t "boot stalled again at ${last}% after ${elapsed}s: return to Nickel"
                log_release
                sh "$VD/boot/stop.sh" >/dev/null 2>&1
            else
                touch "$W/boot.retry"
                t "boot stalled at ${last}% after ${elapsed}s: retry"
                ( log_release; sh "$VD/boot/stop.sh" >/dev/null 2>&1; setsid sh "$VD/boot/veradroid.sh" home </dev/null >/tmp/vdretry.out 2>&1 & ) &
            fi
            return
        fi
        [ "$elapsed" -lt "$watch_limit" ] || break
        [ -n "$forced" ] || boot_tick
        sleep 2
    done
    [ -n "$forced" ] || splash_end
    t "boot watch: done after ${elapsed}s (last=$last%)"
}
