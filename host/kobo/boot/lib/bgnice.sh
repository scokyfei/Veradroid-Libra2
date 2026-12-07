# 后台应用降优先级（BG_NICE，docs/legacy-perf.md）。
# Android 平时把后台应用放进 cpu cgroup 的 bg_non_interactive（cpu.shares 52，前台 1024：后台最多分到约 5 %），
# 文石的老固件（i.MX6 + 512 MB）也是这么配的。老机型的 3.0 / 4.1 内核没有 CONFIG_CGROUP_SCHED（模拟器 /proc/cgroups：
# PW3 一个子系统都没有，PW4 只有 memory），Android 的 set_sched_policy 退回 SCHED_BATCH，后台进程和前台在单核上平分 CPU：
# 后台同步、下载、刚切走的应用还在收尾，前台的滑动和翻页就跟着慢。
# 这里在宿主上补一个近似：zygote 生出来的应用进程里，oom_score_adj >= BG_NICE_ADJ（500 = 服务及以下：后台服务、
# 上一个应用、桌面不在前台时、缓存进程）的，所有线程 nice 设成 BG_NICE（10：CFS 权重 110 对 1024，约 1/10）；
# 回到前台 / 可见（adj 变小）时每个线程放回原来的 nice（记在 $W/bgnice/<pid>）。看门狗每 20 秒一次、前台一换就一次。
# 前台（0）、可见（100）、可感知（200，输入法）、备份（300）、重量级（400）不动。BG_NICE=0 关掉（并全部放回）。
# Pure-shell zero-fork helpers to read VmRSS (kB) and nice from /proc without spawning awk/cat/tr per PID/TID.
_bgnice_rss_kb() {
    _bn_rss=0
    [ -r "$1/status" ] || return 0
    { while read -r _bn_k _bn_v _; do
        if [ "$_bn_k" = "VmRSS:" ]; then _bn_rss=$_bn_v; break; fi
    done < "$1/status"; } 2>/dev/null
}

_bgnice_tid_nice() {
    _bn_nice=
    [ -r "$1/stat" ] || return 1
    { read -r _bn_ts < "$1/stat"; } 2>/dev/null || return 1
    set -- ${_bn_ts##*) }
    [ $# -ge 17 ] || return 1
    shift 16
    _bn_nice=$1
}

# The command listener owns this state. Its FIFO read only has a timeout while
# confirming a foreground notification or waiting on a trim candidate.
_bgtrim_clock() {
    local up whole fraction
    read -r up _ < /proc/uptime || return 1
    whole=${up%%.*}; fraction=${up#*.}
    case "$whole" in ''|*[!0-9]*) return 1 ;; esac
    case "$fraction" in [0-9][0-9]) ;; *) return 1 ;; esac
    _bgtrim_now=$((whole * 1000 + (1$fraction - 100) * 10))
}

_bgtrim_package() {
    # Never COMPLETE-trim WeRead (main and :seg): KoboWeReadOpt.MemoryTrim applies
    # its own gentle CMS trims and a host COMPLETE would defeat its quiet gates.
    case "$1" in
        com.veradroid.home|com.veradroid.ime|android|com.android.*|com.google.android.gms*|\
        com.tencent.weread.eink|com.tencent.weread.eink:*) return 1 ;;
        ''|*[!A-Za-z0-9_.]*|.*|*.|*..*|[!A-Za-z]*|*.[!A-Za-z]*) return 1 ;;
        *.*) return 0 ;;
        *) return 1 ;;
    esac
}

_bgtrim_third_party() {
    # PackageManager's active record must be a data APK without SYSTEM or
    # UPDATED_SYSTEM_APP flags. Ignore the separate updated-package records.
    awk -v pkg="$1" '
        $1 == "<package" {
            name = path = flags = status = ""
            for (i = 2; i <= NF; i++) {
                split($i, attr, "\"")
                if (attr[1] == "name=") name = attr[2]
                if (attr[1] == "codePath=") path = attr[2]
                if (attr[1] == "publicFlags=") flags = attr[2]
                if (attr[1] == "installStatus=") status = attr[2]
            }
            if (name == pkg && status != "false" && path ~ /^\/data\/app\// && flags ~ /^-?[0-9]+$/ &&
                    flags % 2 == 0 && int((flags % 256 + 256) % 256 / 128) == 0) found = 1
        }
        END { exit !found }
    ' "$SYS/data/system/packages.xml" 2>/dev/null
}

_bgtrim_quiet() {
    local active stamp extra
    [ ! -f "$W/frozen" ] && [ ! -f "$W/saver_frozen" ] && [ ! -f "$W/sleeping" ] || return 1
    [ -e "$W/input.state" ] || [ -L "$W/input.state" ] || return 0
    [ -f "$W/input.state" ] || return 1
    { read -r active stamp extra < "$W/input.state"; } 2>/dev/null || return 1
    [ "$active" = active=0 ] && [ -z "$extra" ] || return 1
    case "$stamp" in ms=*) stamp=${stamp#ms=} ;; *) return 1 ;; esac
    case "$stamp" in ''|*[!0-9]*|0[0-9]*) return 1 ;; esac
    [ "$stamp" -le "$((_bgtrim_now - 2000))" ] 2>/dev/null
}

_bgtrim_demoted() {
    local pid proc prefix length adj found
    # pidof can also match comm or the executable name. Verify the exact
    # NUL-terminated argv[0] as bytes since this ash read skips NUL.
    prefix=$(printf '%s\000' "$1" | od -An -tx1 -v)
    length=$((${#1} + 1))
    found=
    for pid in $(pidof "$1" 2>/dev/null); do
        proc=/proc/$pid
        [ "$(head -c "$length" "$proc/cmdline" 2>/dev/null | od -An -tx1 -v)" = "$prefix" ] || continue
        [ -z "$found" ] || return 1
        { read -r adj < "$proc/oom_score_adj"; } 2>/dev/null || return 1
        case "$adj" in ''|*[!0-9]*) return 1 ;; esac
        [ "$adj" -ge 500 ] 2>/dev/null || return 1
        found=$proc
    done
    [ -n "$found" ] &&
        [ "$(head -c "$length" "$found/cmdline" 2>/dev/null | od -An -tx1 -v)" = "$prefix" ]
}

_bgtrim_worker() {
    vd_timeout_init
    [ "$VD_TMO_STYLE" != none ] || return 0
    # timeout needs an executable. Load the existing adb_sh wrapper in its
    # own session so a BusyBox timeout also stops adb_sh's child processes.
    if vd_timeout 6 env VD="$VD" SYS="$SYS" setsid sh -c '
        trap "trap \"\" TERM; kill -TERM 0; exit 124" TERM
        . "$VD/boot/lib/common.sh"
        . "$VD/boot/lib/afterboot.sh"
        . "$VD/boot/lib/bgnice.sh"
        _bgtrim_third_party "$1" || exit 1
        _bgtrim_demoted "$1" || exit 1
        [ -f "$X/home/fg" ] && [ ! -L "$X/home/fg" ] || exit 1
        { IFS= read -r current < "$X/home/fg"; } 2>/dev/null && [ "$current" = "$2" ] && [ "$current" != "$1" ] || exit 1
        _bgtrim_clock && _bgtrim_quiet || exit 1
        (
            _out=$(adb_sh "am send-trim-memory $1 COMPLETE" 2>&1) || exit 1
            case "$_out" in *Error:*|*Exception*) exit 1 ;; esac
        ) &
        wait "$!"
    ' sh "$1" "$2" >/dev/null 2>&1; then
        t "bgtrim: trimmed $1"
    fi
}

bgnice_fg_watch() {
    _bgtrim_clock || return 0
    _bgtrim_watch_until=$((_bgtrim_now + 10000))
    # fg commands can precede launch or the atomic fg file update.
    case "$1" in home) _bgtrim_expected=com.veradroid.home ;; *) _bgtrim_expected=$1 ;; esac
}

bgnice_trim_tick() {
    if [ -n "${_bgtrim_child:-}" ] && ! pid_alive "$_bgtrim_child"; then
        wait "$_bgtrim_child" 2>/dev/null || true
        _bgtrim_child=
        rm -f "$W/bgtrim.pid"
    fi
    [ -n "${_bgtrim_watch_until:-}${_bgtrim_pending:-}" ] || return 0
    local current previous pending last
    _bgtrim_clock || return 0
    if [ "$_bgtrim_now" -ge "${_bgtrim_watch_until:-0}" ]; then
        _bgtrim_watch_until= _bgtrim_expected=
    fi
    if ! [ -f "$X/home/fg" ] || [ -L "$X/home/fg" ] ||
        ! { IFS= read -r current < "$X/home/fg"; } 2>/dev/null || [ -z "$current" ]; then
        _bgtrim_pending= _bgtrim_fg=
        return 0
    fi
    [ "$current" != "${_bgtrim_expected:-}" ] || _bgtrim_expected=
    if [ "$current" != "${_bgtrim_fg:-}" ]; then
        previous=${_bgtrim_fg:-}
        pending=${_bgtrim_pending:-}
        _bgtrim_fg=$current _bgtrim_since=$_bgtrim_now _bgtrim_pending=
        if [ "$current" != "$pending" ] && _bgtrim_package "$previous" && _bgtrim_third_party "$previous"; then
            _bgtrim_pending=$previous
        fi
    fi
    pending=${_bgtrim_pending:-}
    [ -n "$pending" ] || return 0
    if [ "$((_bgtrim_now - _bgtrim_since))" -ge 15000 ]; then _bgtrim_pending=; return 0; fi
    [ -z "${_bgtrim_expected:-}" ] && [ "$((_bgtrim_now - _bgtrim_since))" -ge 2000 ] || return 0
    _bgtrim_quiet || return 0
    { [ -n "${_bgtrim_child:-}" ] || alive "$W/bgtrim.pid"; } && return 0
    { read -r last < "$W/bgtrim/$pending"; } 2>/dev/null || last=
    case "$last" in
        ''|*[!0-9]*) ;;
        *) [ "$((_bgtrim_now - last))" -ge 15000 ] || { _bgtrim_pending=; return 0; } ;;
    esac
    # AMS may still be demoting the process. Keep the candidate until it
    # qualifies or expires, without spawning a worker just to retry.
    _bgtrim_demoted "$pending" || return 0
    [ -d "$W/bgtrim" ] || mkdir -p "$W/bgtrim" || return 0
    printf '%s\n' "$_bgtrim_now" > "$W/bgtrim/$pending" || return 0
    _bgtrim_pending=
    _bgtrim_worker "$pending" "$current" 3<&- </dev/null >>"$LOG" 2>&1 &
    _bgtrim_child=$!
    printf '%s\n' "$_bgtrim_child" > "$W/bgtrim.pid"
}

bgnice_tick() {
    { read -r _bn_now _ < /proc/uptime; } 2>/dev/null || _bn_now=0
    _bn_now=${_bn_now%%.*}
    bn=${BG_NICE:-10}; ba=${BG_NICE_ADJ:-500}
    case "$bn" in ''|*[!0-9]*) bn=0 ;; esac
    case "$ba" in ''|*[!0-9]*) ba=500 ;; esac
    [ "$bn" -gt 19 ] && bn=19
    [ "$bn" -gt 0 ] && BG_NICE_SET=$bn
    [ -d "$W/bgnice" ] || mkdir -p "$W/bgnice" 2>/dev/null || return 0
    # Cache zygote PID in shell variable so idle ticks never fork pidof.
    if [ -z "${BGNICE_ZY:-}" ] || ! kill -0 "$BGNICE_ZY" 2>/dev/null; then
        BGNICE_ZY=$(pidof zygote 2>/dev/null || true)
        BGNICE_ZY=${BGNICE_ZY%% *}
    fi
    zy=${BGNICE_ZY:-}
    fg_now=
    [ -f "$X/home/fg" ] && [ ! -L "$X/home/fg" ] && read -r fg_now < "$X/home/fg" 2>/dev/null || true
    # 记过的进程：没了就删记录；adj 变小了（或关掉了）就放回
    for f in "$W"/bgnice/*; do
        [ -f "$f" ] || continue
        bp=${f##*/}
        [ -d "/proc/$bp" ] || { rm -f "$f"; continue; }
        { read -r badj < "/proc/$bp/oom_score_adj"; } 2>/dev/null || badj=
        if [ "$bn" = 0 ] || [ -z "$badj" ] || [ "$badj" -lt "$ba" ] 2>/dev/null || {
            [ "$fg_now" = "com.tencent.weread.eink" ] && {
                cm=
                { read -r cm < "/proc/$bp/cmdline"; } 2>/dev/null || true
                [ "${cm%% *}" = "com.tencent.weread.eink:seg" ]
            }
        }; then
            _bn_seen=" "
            while read -r bt bo; do
                _bn_seen="${_bn_seen}${bt} "
                [ -d "/proc/$bp/task/$bt" ] && renice "$bo" -p "$bt" >/dev/null 2>&1
            done < "$f"
            # 降着的时候新开的线程继承了 BG_NICE，没有记录：放回 0
            for tt in /proc/$bp/task/[0-9]*; do
                [ -d "$tt" ] || continue
                bt=${tt##*/}
                case "$_bn_seen" in *" $bt "*) continue ;; esac
                _bgnice_tid_nice "$tt" || continue
                [ "$_bn_nice" = "${BG_NICE_SET:-10}" ] && renice 0 -p "$bt" >/dev/null 2>&1
            done
            rm -f "$f"
        fi
    done
    [ "$bn" = 0 ] && return 0
    [ -n "$zy" ] || return 0
    for d in /proc/[0-9]*; do
        bp=${d#/proc/}
        { read -r bs < "$d/stat"; } 2>/dev/null || continue
        bpp=${bs##*) }; bpp=${bpp#* }; bpp=${bpp%% *}     # 第 4 个字段 ppid（命令名里可能有空格，从 ") " 后面数）
        [ "$bpp" = "$zy" ] || continue
        # Reclaim idle cached helper processes (zygote children only, zero forks on fast path).
        # BusyBox ash `read` stops at first NUL in /proc/<pid>/cmdline -> exact argv[0] with zero forks!
        cm=
        { read -r cm < "$d/cmdline"; } 2>/dev/null || true
        if [ -n "$cm" ]; then
            cm=${cm%% *}
            case "$cm" in
                com.tencent.weread.eink:seg)
                    [ "$fg_now" = "com.tencent.weread.eink" ] && continue ;;
                android.process.media)
                    { read -r madj < "$d/oom_score_adj"; } 2>/dev/null || madj=0
                    if [ "${madj:-0}" -ge 800 ] 2>/dev/null; then
                        _bgnice_rss_kb "$d"
                        if [ "${_bn_rss:-0}" -gt 12288 ] 2>/dev/null; then
                            kill "$bp" 2>/dev/null || true
                            continue
                        fi
                    fi ;;
                com.veradroid.ime)
                    { read -r iadj < "$d/oom_score_adj"; } 2>/dev/null || iadj=0
                    if [ "${iadj:-0}" -lt 200 ] 2>/dev/null; then
                        rm -f "$W/ime.trimmed" "$W/ime.idle" 2>/dev/null || true
                    else
                        { read -r _ime_tr < "$W/ime.trimmed"; } 2>/dev/null || _ime_tr=
                        if [ "$_ime_tr" != "$bp" ]; then
                            _ime_eligible=0
                            if [ "$fg_now" = "com.tencent.weread.eink" ]; then
                                _ime_eligible=1
                            else
                                { read -r _ime_since < "$W/ime.idle"; } 2>/dev/null || _ime_since=
                                case "$_ime_since" in
                                    ''|*[!0-9]*) echo "$_bn_now" > "$W/ime.idle" ;;
                                    *) [ $((_bn_now - _ime_since)) -ge "${IME_TRIM_IDLE_S:-30}" ] 2>/dev/null && _ime_eligible=1 ;;
                                esac
                            fi
                            if [ "$_ime_eligible" = 1 ]; then
                                _bgnice_rss_kb "$d"
                                if [ "${_bn_rss:-0}" -gt 8192 ] 2>/dev/null; then
                                    echo "$bp" > "$W/ime.trimmed"
                                    ( ( adb_sh "am send-trim-memory com.veradroid.ime COMPLETE" >/dev/null 2>&1 || true ) </dev/null >/dev/null 2>&1 & )
                                fi
                            fi
                        fi
                    fi ;;
                com.android.defcontainer|com.android.statementservice|com.android.externalstorage)
                    if [ "$fg_now" = "com.tencent.weread.eink" ]; then
                        { read -r hadj < "$d/oom_score_adj"; } 2>/dev/null || hadj=0
                        [ "${hadj:-0}" -ge 700 ] 2>/dev/null && { kill "$bp" 2>/dev/null || true; continue; }
                    fi ;;
            esac
        fi
        [ -f "$W/bgnice/$bp" ] && continue
        { read -r badj < "$d/oom_score_adj"; } 2>/dev/null || badj=
        [ -n "$badj" ] && [ "$badj" -ge "$ba" ] 2>/dev/null || continue
        : > "$W/bgnice/$bp.tmp"
        for tt in $d/task/[0-9]*; do
            [ -d "$tt" ] || continue
            bt=${tt##*/}
            _bgnice_tid_nice "$tt" || continue
            bo=$_bn_nice
            case "$bo" in ''|*[!0-9-]*) continue ;; esac
            [ "$bo" -ge "$bn" ] 2>/dev/null && continue     # 本来就更低（后台线程 THREAD_PRIORITY_BACKGROUND = 10）
            renice "$bn" -p "$bt" >/dev/null 2>&1 && echo "$bt $bo" >> "$W/bgnice/$bp.tmp"
        done
        mv -f "$W/bgnice/$bp.tmp" "$W/bgnice/$bp"
    done
    return 0
}
# 停止 / 冻结前：全部放回（BG_NICE=0 的那一次 tick）
bgnice_restore() {
    BG_NICE=0 bgnice_tick
    rm -rf $W/bgnice
    rm -f "$W/ime.trimmed" "$W/ime.idle" 2>/dev/null || true
}
