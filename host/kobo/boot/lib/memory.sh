# SPDX-License-Identifier: GPL-3.0-or-later
# Memory, zram, ART heap, VM tuning, readahead, and loop page-cache deduplication for Kobo Libra 2 (512 MB RAM).

overcommit_on() {
    [ -f "$W/overcommit.state" ] || cat /proc/sys/vm/overcommit_memory > "$W/overcommit.state"
    echo 1 > /proc/sys/vm/overcommit_memory && t "memory: overcommit_memory=1"
}

overcommit_restore() {
    [ -f "$W/overcommit.state" ] || return 0
    cat "$W/overcommit.state" > /proc/sys/vm/overcommit_memory 2>/dev/null || true
    rm -f "$W/overcommit.state"
}

heap_values() {
    echo "${HEAP_GROWTH:-128m} ${HEAP_SIZE:-192m}"
}

heap_fix() {
    f=$R/system/build.prop
    [ -f "$f" ] || return 0
    _prop() {
        k=$1; v=$2
        ve=$(printf '%s' "$v" | sed 's/[&|\\]/\\&/g')
        if grep -q "^$k=" "$f"; then sed -i "s|^$k=.*|$k=$ve|" "$f"
        else echo "$k=$v" >> "$f"; fi
    }
    set -- $(heap_values); hg=$1; hs=$2
    _prop dalvik.vm.heapstartsize "${HEAP_START:-8m}"
    _prop dalvik.vm.heapgrowthlimit "$hg"
    _prop dalvik.vm.heapsize "$hs"
    _prop dalvik.vm.heapminfree "${HEAP_MINFREE:-2m}"
    _prop dalvik.vm.heapmaxfree "${HEAP_MAXFREE:-8m}"
    _prop dalvik.vm.heaptargetutilization "${HEAP_TARGET_UTIL:-0.75}"
    _prop dalvik.vm.dex2oat-Xms "${DEX2OAT_XMS:-32m}"
    _prop dalvik.vm.dex2oat-Xmx "${DEX2OAT_XMX:-224m}"
    _prop dalvik.vm.image-dex2oat-Xms 32m
    _prop dalvik.vm.image-dex2oat-Xmx 64m
    _prop dalvik.vm.dex2oat-threads "${DEX2OAT_THREADS:-1}"
    _prop dalvik.vm.image-dex2oat-threads "${DEX2OAT_THREADS:-1}"
    _prop ro.logd.size "${LOGD_SIZE:-64K}"
    # netd/vold retry a netlink socket that returns EIO on this 4.1.15 kernel and flood
    # the log every few seconds. SILENT (S) drops the tag before logd writes it; this was
    # verified live on Libra 2 not to affect healthd, Wi-Fi or USB.
    _prop log.tag.NetlinkListener S
    if [ -n "${DALVIK_GCTYPE:-}" ]; then
        _prop dalvik.vm.gctype "$DALVIK_GCTYPE"
    else
        sed -i '/^dalvik\.vm\.gctype=/d' "$f" 2>/dev/null || true
    fi
    _prop ro.config.low_ram true
    _prop ro.config.max_starting_bg "${MAX_STARTING_BG:-2}"
    _prop ro.sys.fw.bg_apps_limit "${PROC_LIMIT:-2}"
    _prop persist.sys.strictmode.disable true
    _prop ro.product.model "VeraDroid on Kobo Libra 2"
    _prop ro.product.board "libra2"
    t "memory: heap ${HEAP_START:-8m}/$hg/$hs, dex2oat ${DEX2OAT_XMS:-32m}/${DEX2OAT_XMX:-224m} (${DEX2OAT_THREADS:-1}T), logd ${LOGD_SIZE:-64K}"
}

zram_on() {
    overcommit_on
    heap_fix
    tune_apply
    Z=/sys/block/zram0
    [ -e "$Z/disksize" ] || { t "zram: /sys/block/zram0 not available"; return 0; }
    [ "${ZRAM_MB:-256}" -gt 0 ] || return 0
    [ "$ZRAM_MB" -gt 256 ] && ZRAM_MB=256
    if ! grep -q '^/dev/zram0 ' /proc/swaps; then
        [ "$(cat "$Z/disksize" 2>/dev/null)" != 0 ] && echo 1 > "$Z/reset" 2>/dev/null || true
        mksw=mkswap
        [ -x "$VD/bin/vdmkswap" ] && mksw="$VD/bin/vdmkswap"
        if echo $((ZRAM_MB * 1048576)) > "$Z/disksize" && "$mksw" /dev/zram0 >/dev/null 2>&1 && { swapon -p 100 /dev/zram0 2>/dev/null || swapon /dev/zram0 2>/dev/null; }; then
            t "zram: ${ZRAM_MB}MB active"
        else
            echo 1 > "$Z/reset" 2>/dev/null || true
            t "zram: activation failed"
            return 0
        fi
    fi
    [ -f "$W/zram.state" ] || echo "$(cat /proc/sys/vm/swappiness) $(cat /proc/sys/vm/page-cluster)" > "$W/zram.state"
    echo "${VM_SWAPPINESS:-100}" > /proc/sys/vm/swappiness
    echo 0 > /proc/sys/vm/page-cluster
    if [ "${SQUEEZE_MB:-0}" -gt 0 ] && [ -x "$VD/bin/vdsqueeze" ]; then
        set -- $(awk -v min="${SQUEEZE_MIN_AVAIL_MB:-180}" '
            BEGIN { avail = min }
            /^MemAvailable:/ { avail = int($2 / 1024) }
            /^SwapFree:/ { swap = int($2 / 1024) }
            END { print avail, swap + 0 }' /proc/meminfo)
        avail_mb=${1:-${SQUEEZE_MIN_AVAIL_MB:-180}}; swap_free_mb=${2:-0}
        if [ "$avail_mb" -lt "${SQUEEZE_MIN_AVAIL_MB:-180}" ] && [ "$swap_free_mb" -ge 32 ]; then
            sq_out=$("$VD/bin/vdsqueeze" "$SQUEEZE_MB" 2>/dev/null || true)
            [ -n "$sq_out" ] && t "$sq_out"
        else
            t "squeeze: skipped (MemAvailable=${avail_mb}MB, SwapFree=${swap_free_mb}MB, min_avail=${SQUEEZE_MIN_AVAIL_MB:-180}MB)"
        fi
    fi
}

zram_restore() {
    overcommit_restore
    tune_restore
    [ -f "$W/zram.state" ] || return 0
    read sw pc < "$W/zram.state"
    echo "$sw" > /proc/sys/vm/swappiness 2>/dev/null || true
    [ -n "$pc" ] && echo "$pc" > /proc/sys/vm/page-cluster 2>/dev/null || true
    rm -f "$W/zram.state"
}

cpu_gov_set() {
    want=$1; [ -n "$want" ] || return 0
    for g in /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor; do
        [ -f "$g" ] || continue
        [ -f "$W/cpu_gov.state" ] || cat "$g" > "$W/cpu_gov.state"
        echo "$want" > "$g" 2>/dev/null || true
    done
}

cpu_gov_restore() {
    [ -f "$W/cpu_gov.state" ] || return 0
    prev=$(cat "$W/cpu_gov.state")
    for g in /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor; do
        [ -f "$g" ] && echo "$prev" > "$g" 2>/dev/null || true
    done
    rm -f "$W/cpu_gov.state"
    # Switching back to interactive resets kernel tunables to defaults; re-apply our balanced profile.
    if [ "$prev" = interactive ] && [ -d /sys/devices/system/cpu/cpufreq/interactive ]; then
        ig=/sys/devices/system/cpu/cpufreq/interactive
        [ -w "$ig/go_hispeed_load" ] && echo 75 > "$ig/go_hispeed_load" 2>/dev/null || true
        [ -w "$ig/target_loads" ] && echo "65 396000:75 792000:80" > "$ig/target_loads" 2>/dev/null || true
        [ -w "$ig/io_is_busy" ] && echo 1 > "$ig/io_is_busy" 2>/dev/null || true
        [ -w "$ig/min_sample_time" ] && echo 20000 > "$ig/min_sample_time" 2>/dev/null || true
        [ -w "$ig/above_hispeed_delay" ] && echo 20000 > "$ig/above_hispeed_delay" 2>/dev/null || true
    fi
}

# READAHEAD_KB: eMMC; LOOP_READAHEAD_KB: loop over veradroid-sys.img (set exactly, may lower).
# Libra 2 WeRead cold start (drop_caches, 3-4 runs each): eMMC 256/loop 256 = 20.7 s avg, 290 MB read;
# eMMC 128/loop 64 = 18.6 s avg, 250 MB read (loop readahead stacks on eMMC readahead and wastes I/O on random .odex faults).
readahead_on() {
    : > "$W/readahead.saved"
    for b in /sys/block/mmcblk[0-9] /sys/block/loop[0-9]*; do
        f=$b/queue/read_ahead_kb
        [ -w "$f" ] || continue
        case "$b" in
            */loop*) [ -s "$b/loop/backing_file" ] || continue; want=${LOOP_READAHEAD_KB:-} ;;
            *) want=${READAHEAD_KB:-} ;;
        esac
        case "$want" in ''|*[!0-9]*|0) continue ;; esac
        old=$(cat "$f" 2>/dev/null); [ -n "$old" ] && [ "$old" != "$want" ] || continue
        echo "$b $old" >> "$W/readahead.saved"
        echo "$want" > "$f" 2>/dev/null || true
    done
}

readahead_restore() {
    [ -f "$W/readahead.saved" ] || return 0
    while read b old; do
        [ -w "$b/queue/read_ahead_kb" ] && echo "$old" > "$b/queue/read_ahead_kb" 2>/dev/null || true
    done < "$W/readahead.saved"
    rm -f "$W/readahead.saved"
}

# dirty_writeback_centisecs / dirty_expire_centisecs are saved to $W/vm.*.state and
# restored by tune_restore() exactly like the ratio knobs; fsync/fdatasync are untouched.
TUNE_VM="vfs_cache_pressure:VM_VFS_CACHE_PRESSURE min_free_kbytes:VM_MIN_FREE_KB \
dirty_background_ratio:VM_DIRTY_BG_RATIO dirty_ratio:VM_DIRTY_RATIO \
dirty_writeback_centisecs:VM_DIRTY_WRITEBACK_CS dirty_expire_centisecs:VM_DIRTY_EXPIRE_CS"
tune_apply() {
    t "profile: kobo libra2 ($(uname -r), fw $(kobo_firmware), MemTotal $(awk '/^MemTotal:/{print $2}' /proc/meminfo) kB)"
    for kv in $TUNE_VM; do
        k=${kv%%:*}; eval "v=\$${kv#*:}"
        f=/proc/sys/vm/$k
        case "$v" in ''|*[!0-9]*) continue ;; esac
        [ -w "$f" ] || continue
        [ -f "$W/vm.$k.state" ] || cat "$f" > "$W/vm.$k.state"
        echo "$v" > "$f" 2>/dev/null && t "vm: $k=$v (was $(cat "$W/vm.$k.state"))"
    done
    f=$R/system/build.prop
    case "${LCD_DENSITY:-300}" in
        ''|*[!0-9]*) ;;
        *) if [ -f "$f" ] && ! grep -q "^ro.sf.lcd_density=${LCD_DENSITY:-300}\$" "$f"; then
               if grep -q '^ro.sf.lcd_density=' "$f"; then sed -i "s|^ro.sf.lcd_density=.*|ro.sf.lcd_density=${LCD_DENSITY:-300}|" "$f"
               else echo "ro.sf.lcd_density=${LCD_DENSITY:-300}" >> "$f"; fi
               t "display: ro.sf.lcd_density=${LCD_DENSITY:-300}"
           fi ;;
    esac
    # Tune interactive governor for balanced responsiveness & battery life on single-core i.MX6:
    # Burst to 996 MHz under heavy load (85%), step smoothly through 396/792 MHz, and drop back to
    # 198 MHz quickly (20 ms) when reading static pages instead of pinning at 996 MHz on I/O waits.
    ig=/sys/devices/system/cpu/cpufreq/interactive
    if [ -d "$ig" ]; then
        [ -f "$W/cpufreq.interactive.state" ] || {
            for k in go_hispeed_load target_loads io_is_busy min_sample_time above_hispeed_delay; do
                [ -r "$ig/$k" ] && echo "$k $(cat "$ig/$k")"
            done > "$W/cpufreq.interactive.state"
        }
        [ -w "$ig/go_hispeed_load" ] && echo 75 > "$ig/go_hispeed_load" 2>/dev/null || true
        [ -w "$ig/target_loads" ] && echo "65 396000:75 792000:80" > "$ig/target_loads" 2>/dev/null || true
        [ -w "$ig/io_is_busy" ] && echo 1 > "$ig/io_is_busy" 2>/dev/null || true
        [ -w "$ig/min_sample_time" ] && echo 20000 > "$ig/min_sample_time" 2>/dev/null || true
        [ -w "$ig/above_hispeed_delay" ] && echo 20000 > "$ig/above_hispeed_delay" 2>/dev/null || true
        t "cpufreq: interactive tuned (go_hispeed=75 target=65/75/80 io_is_busy=1 min_sample=20ms)"
    fi
    # Switch flash eMMC scheduler from cfq to deadline (matches Koboweread io-tune; avoids rotational time-slices)
    sf=/sys/block/mmcblk0/queue/scheduler
    if [ -w "$sf" ] && grep -qw deadline "$sf" 2>/dev/null; then
        cur_s=$(sed -n 's/.*\[\([^]]*\)\].*/\1/p' "$sf" 2>/dev/null)
        if [ -n "$cur_s" ] && [ "$cur_s" != deadline ]; then
            [ -f "$W/iosched.state" ] || echo "$cur_s" > "$W/iosched.state"
            _ta_was=$cur_s
            if echo deadline > "$sf" 2>/dev/null; then
                cur_s=deadline
                t "io: mmcblk0 scheduler=deadline (was $_ta_was)"
            else
                cur_s=
            fi
        fi
        # A reader workload is latency-bound, not throughput-bound: expire reads
        # after 100 ms, batch 8 requests, and prefer reads over writes (4:1).
        # Save originals once so tune_restore() can put the stock cfq knobs back.
        if [ "$cur_s" = deadline ]; then
            _ta_isd=/sys/block/mmcblk0/queue/iosched
            if [ -d "$_ta_isd" ]; then
                [ -f "$W/iosched.deadline.state" ] || {
                    for k in read_expire write_expire writes_starved fifo_batch; do
                        [ -r "$_ta_isd/$k" ] && echo "$k $(cat "$_ta_isd/$k")"
                    done > "$W/iosched.deadline.state"
                }
                _ta_ok=0
                [ -w "$_ta_isd/read_expire" ] && echo 100 > "$_ta_isd/read_expire" 2>/dev/null && _ta_ok=1 || true
                [ -w "$_ta_isd/write_expire" ] && echo 5000 > "$_ta_isd/write_expire" 2>/dev/null && _ta_ok=1 || true
                [ -w "$_ta_isd/writes_starved" ] && echo 4 > "$_ta_isd/writes_starved" 2>/dev/null && _ta_ok=1 || true
                [ -w "$_ta_isd/fifo_batch" ] && echo 8 > "$_ta_isd/fifo_batch" 2>/dev/null && _ta_ok=1 || true
                [ "$_ta_ok" = 1 ] && t "io: deadline iosched read_expire=100 write_expire=5000 writes_starved=4 fifo_batch=8"
            fi
        fi
    fi
    return 0
}

# Android /init.rc re-writes some vm knobs (dirty_expire_centisecs=200 and friends)
# while the container boots, undoing tune_apply(). Re-assert the profile once
# sys.boot_completed=1. NEVER touch $W/vm.*.state here: tune_restore() must still
# restore the pre-VeraDroid values captured by tune_apply() before the rewrite.
tune_vm_reapply() {
    for kv in $TUNE_VM; do
        k=${kv%%:*}; eval "v=\$${kv#*:}"
        f=/proc/sys/vm/$k
        case "$v" in ''|*[!0-9]*) continue ;; esac
        [ -w "$f" ] || continue
        cur=$(cat "$f" 2>/dev/null) || continue
        [ "$cur" = "$v" ] && continue
        echo "$v" > "$f" 2>/dev/null && t "vm: $k=$v (re-applied after init, was $cur)"
    done
}

tune_restore() {
    for kv in $TUNE_VM; do
        k=${kv%%:*}
        [ -f "$W/vm.$k.state" ] || continue
        cat "$W/vm.$k.state" > "/proc/sys/vm/$k" 2>/dev/null || true
        rm -f "$W/vm.$k.state"
    done
    ig=/sys/devices/system/cpu/cpufreq/interactive
    if [ -f "$W/cpufreq.interactive.state" ] && [ -d "$ig" ]; then
        while read -r k v; do
            [ -w "$ig/$k" ] && echo "$v" > "$ig/$k" 2>/dev/null || true
        done < "$W/cpufreq.interactive.state"
        rm -f "$W/cpufreq.interactive.state"
    fi
    # Restore deadline's own knobs before switching the scheduler back: once the
    # scheduler is cfq, /sys/block/mmcblk0/queue/iosched/ no longer exposes them.
    if [ -f "$W/iosched.deadline.state" ]; then
        isd=/sys/block/mmcblk0/queue/iosched
        while read -r k v; do
            case "$k" in read_expire|write_expire|writes_starved|fifo_batch) ;; *) continue ;; esac
            case "$v" in ''|*[!0-9]*) continue ;; esac
            [ -w "$isd/$k" ] && echo "$v" > "$isd/$k" 2>/dev/null || true
        done < "$W/iosched.deadline.state"
        rm -f "$W/iosched.deadline.state"
    fi
    if [ -f "$W/iosched.state" ] && [ -w /sys/block/mmcblk0/queue/scheduler ]; then
        cat "$W/iosched.state" > /sys/block/mmcblk0/queue/scheduler 2>/dev/null || true
        rm -f "$W/iosched.state"
    fi
}

proc_limit_apply() {
    case "$PROC_LIMIT" in ''|*[!0-9]*) return 0 ;; esac
    r=$(adb_sh "service call activity 51 i32 $PROC_LIMIT" 2>/dev/null | tr -d '\r\n')
    t "am: background process limit $PROC_LIMIT (${r:-no reply})"
}

# 保护桌面（com.veradroid.home，最多 -700）和前台运行中的微信读书主进程（com.tencent.weread.eink，-500）：
# 降低 512 MB 机型 LMK 误杀风险。只往上调，绝不下调（Kobo 可能已经把桌面设成 -800）。
# 微信读书必须严格核对 /proc/<pid>/cmdline 的 argv[0]：:seg（阅读核心）和主进程同名不同后缀，
# 误匹配会让后台 :seg 也拿到 -500，破坏 WeRead 的 ANR/回收策略；后台主进程则交给 Android AMS 与 bgnice.sh。
weread_fg_protect() {
    for _wfp_id in $(pidof com.veradroid.home 2>/dev/null); do
        case "$_wfp_id" in ''|*[!0-9]*) continue ;; esac
        [ -r "/proc/$_wfp_id/cmdline" ] && [ -w "/proc/$_wfp_id/oom_score_adj" ] || continue
        _wfp_cm=
        # /proc/<pid>/cmdline is NUL-terminated with no trailing newline: BusyBox read returns 1
        # at EOF even though it filled the variable. Same pattern as bgnice.sh.
        { read -r _wfp_cm < "/proc/$_wfp_id/cmdline"; } 2>/dev/null || true
        [ -n "$_wfp_cm" ] && [ "${_wfp_cm%% *}" = com.veradroid.home ] || continue
        _wfp_cur=
        { read -r _wfp_cur < "/proc/$_wfp_id/oom_score_adj"; } 2>/dev/null || continue
        case "$_wfp_cur" in ''|*[!0-9-]*) continue ;; esac
        [ "$_wfp_cur" -gt -700 ] 2>/dev/null || continue
        echo -700 > "/proc/$_wfp_id/oom_score_adj" 2>/dev/null || true
    done
    _wfp_pids=$(pidof com.tencent.weread.eink 2>/dev/null)
    [ -n "$_wfp_pids" ] || return 0
    for _wfp_id in $_wfp_pids; do
        case "$_wfp_id" in ''|*[!0-9]*) continue ;; esac
        [ -r "/proc/$_wfp_id/cmdline" ] && [ -w "/proc/$_wfp_id/oom_score_adj" ] || continue
        _wfp_cm=
        # Same NUL-terminated cmdline EOF rule as above: never skip a valid process just because read() returns 1.
        { read -r _wfp_cm < "/proc/$_wfp_id/cmdline"; } 2>/dev/null || true
        [ -n "$_wfp_cm" ] && [ "$_wfp_cm" = com.tencent.weread.eink ] || continue   # never :seg / any :suffix
        _wfp_cur=
        { read -r _wfp_cur < "/proc/$_wfp_id/oom_score_adj"; } 2>/dev/null || continue
        case "$_wfp_cur" in ''|*[!0-9-]*) continue ;; esac
        if [ "$_wfp_cur" -gt -500 ] 2>/dev/null && [ "$_wfp_cur" -le 100 ] 2>/dev/null; then
            echo -500 > "/proc/$_wfp_id/oom_score_adj" 2>/dev/null || true
        fi
    done
    return 0
}

# Drop duplicate vfat backing page cache for veradroid-sys.img on 4.1 kernel.
# Runs inline inside watchdog() on every awake 30s tick. The interval tightens to
# CACHE_DEDUP_PRESSURE_S under low MemFree, and drops defer during an active page
# turn unless memory is already at the emergency floor. A comfortable MemAvailable
# skips the drop entirely (the sys.img cache is not what is pressuring RAM).
# Uptime/MemFree/MemAvailable reads use zero forks; DEDUP_UPTIME/DEDUP_MEMINFO
# keep the path testable on the host.
dedup_tick() {
    [ -f "$W/dedup.off" ] && return 0
    [ "${CACHE_DEDUP:-1}" = 1 ] && [ -x "$VD/bin/vdloopdio" ] && [ -f "$SYSTEM_IMG" ] || return 0
    read -r _dt_now _ < "${DEDUP_UPTIME:-/proc/uptime}" 2>/dev/null || _dt_now=0
    _dt_now=${_dt_now%%.*}
    case "$_dt_now" in ''|*[!0-9]*) _dt_now=0 ;; esac
    _dt_free=0
    _dt_avail=0
    _dt_mi=${DEDUP_MEMINFO:-/proc/meminfo}
    if [ -r "$_dt_mi" ]; then
        while read -r _mk _mv _; do
            case "$_mk" in
                MemFree:) _dt_free=$_mv ;;
                MemAvailable:) _dt_avail=$_mv; break ;;
            esac
        done < "$_dt_mi"
    fi
    case "$_dt_free" in ''|*[!0-9]*) _dt_free=0 ;; esac
    case "$_dt_avail" in ''|*[!0-9]*) _dt_avail=0 ;; esac
    # Plenty of available RAM: do not evict veradroid-sys.img backing pages, which
    # would throw away hot .oat/framework pages for no reclaim gain. An unreadable
    # MemFree (0) falls through to the normal quiet-guarded path, and 0/invalid
    # CACHE_DEDUP_AVAIL_KB disables the skip entirely.
    _dt_avail_lim=${CACHE_DEDUP_AVAIL_KB:-98304}
    case "$_dt_avail_lim" in ''|0|*[!0-9]*) _dt_avail_lim=0 ;; esac
    if [ "$_dt_avail_lim" -gt 0 ] &&
        [ "$_dt_avail" -ge "$_dt_avail_lim" ] &&
        [ "$_dt_free" -gt 0 ] &&
        [ "$_dt_free" -ge "${CACHE_DEDUP_FREE_KB:-28672}" ]; then
        return 0
    fi
    _dt_int=${CACHE_DEDUP_S:-30}
    if [ "$_dt_free" -gt 0 ] && [ "$_dt_free" -lt "${CACHE_DEDUP_FREE_KB:-28672}" ]; then
        _dt_int=${CACHE_DEDUP_PRESSURE_S:-15}
    fi
    [ $((_dt_now - ${DEDUP_LAST_T:-0})) -lt "$_dt_int" ] && return 0
    # A page turn rewrites the vfat cache we are about to drop; wait for a quiet
    # window unless MemFree is below the emergency floor (16384 kB, matching
    # min_free_kbytes) or cannot be read.
    if [ "$_dt_free" -eq 0 ] || [ "$_dt_free" -ge 16384 ]; then
        _dt_quiet=${CACHE_DEDUP_QUIET_S:-5}
        if [ "$_dt_quiet" -gt 0 ]; then
            _dt_stamp=${X:-/tmp/veradroid/kfb}/lasttouch
            [ -e "$_dt_stamp" ] || _dt_stamp=${W:-/tmp/veradroid}/lastinput
            if [ -e "$_dt_stamp" ]; then
                _dt_mt=$(stat -c %Y "$_dt_stamp" 2>/dev/null) || _dt_mt=
                _dt_ep=$(date +%s 2>/dev/null) || _dt_ep=
                case "$_dt_mt$_dt_ep" in
                    ''|*[!0-9]*) ;;
                    *)
                        _dt_age=$((_dt_ep - _dt_mt))
                        [ "$_dt_age" -ge 0 ] && [ "$_dt_age" -lt "$_dt_quiet" ] && return 0
                        ;;
                esac
            fi
        fi
    fi
    DEDUP_LAST_T=$_dt_now
    "$VD/bin/vdloopdio" --drop "$SYSTEM_IMG" 2>/dev/null || true
}

dedup_start() {
    rm -f "$W/dedup.off"
    [ "${CACHE_DEDUP:-1}" = 1 ] && [ -x "$VD/bin/vdloopdio" ] && [ -f "$SYSTEM_IMG" ] || return 0
    if "$VD/bin/vdloopdio" --drop "$SYSTEM_IMG" >/dev/null 2>&1; then
        t "cache dedup: active inside watchdog (interval ${CACHE_DEDUP_S:-30}s, pressure ${CACHE_DEDUP_PRESSURE_S:-15}s below ${CACHE_DEDUP_FREE_KB:-28672}kB)"
    else
        touch "$W/dedup.off"
        t "cache dedup: skipped (kernel lacks posix_fadvise and /dev/kobo_pagecache)"
    fi
}

dedup_stop() {
    p=$(cat "$W/dedup.pid" 2>/dev/null); rm -f "$W/dedup.pid"
    [ -n "$p" ] && kill "$p" 2>/dev/null || true
}
