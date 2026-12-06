# 每个应用的显示设置（per-app display profiles）。host/pw6、host/k49、host/legacy 三份完全相同（tests/run-static.sh 核对），
# 机型差别只在各自 settings.sh 里有没有那些键 / 显示桥认不认那些命令：认不了的键写进去也只是没人用。
#
# 前台信号：VeraHome 的 TaskStackListener（任务栈一变系统就通知，不轮询、不跑 dumpsys）发命令 "fg <包名>"；
#   桌面自己点开应用时在 startActivity 之前先发一次（应用画第一帧前就换好）。桌面 / 设置 = "fg home"。
#   同一个包重复发、或者换了应用但结果参数一样：什么都不做（不发 SET，显示桥不重画）。
# 文件：
#   $VD/boot/appprofiles.conf  内置推荐（随版本更新，只读）："<包名>[*] KEY=v;KEY=v  # 注释"，末尾 * = 前缀匹配
#   $SYS/settings.apps         用户自己的（和 settings.conf 放在一起，升级不动）："<包名> KEY=v;KEY=v"；"<包名> -" = 全跟随全局
#                              （有内置推荐的应用，用户选“全部跟随”时就是这一行）。用户的一行整体代替内置的那一行。
#   $X/appprof                 合并后的表，给桌面看（容器里 /dev/kfb/appprof）："<包名> b|u|ub <spec>"（b 内置、u 用户、ub 用户的盖住了内置的；spec 空 = -）
#   $SYS/settings.app          当前前台应用实际生效的参数（settings_load 最后读；以前 cmd.sh appdisp 写的就是它）
# 命令（cmd.sh）：
#   fg <pkg>|home              前台变了
#   appset <pkg>|<spec>        存用户的设置（spec 空 = 删掉这一行，回到内置推荐 / 全局；"-" = 全跟随）；"appset *|" 全部清掉
APPPROF_RE='^(KFB_(CONTRAST|DITHER|FLASH|INVERT|LIGHTF|DARKEN|MODE|SETTLE|HOLD|SMOOTH|PACE|CLEAN|REAGL_MIN|SETTLE2|SCROLLDU|IMG|SCROLLDELAY|SCROLLSTYLE|GCN|NEWWIN|MONO|MAXDEFER|FLIPINPUT|ECLIPSE|DARKCRUSH|HEAVY_FLASH|IMG_DITHER|ANIM_MODE|ANIM_DIR|ANIM_STEPS|ANIM_MIN)=[0-9.]{1,6}|KFB_SCROLLWFM=(a2|du))$|^SLIM=[01]$'

appprof_valid_pkg() { case "$1" in ''|*[!A-Za-z0-9._]*) return 1 ;; esac; [ ${#1} -le 200 ]; }

# 把 "K=v;K=v" 过滤成 settings.app 的行（只留白名单里的键和数字值）
appprof_lines() { printf '%s\n' "$1" | tr ';' '\n' | grep -E "$APPPROF_RE"; }

# 合并表：用户的一行盖掉内置的同名一行；内置的前缀行（com.foo.*）照原样列出，桌面自己按前缀匹配
appprof_publish() {
    set --; for ap_f in "$VD/boot/appprofiles.conf" "$SYS/settings.apps"; do [ -f "$ap_f" ] && set -- "$@" "$ap_f"; done
    [ $# -gt 0 ] || set -- /dev/null
    awk 'FNR == 1 { src = (FILENAME ~ /settings\.apps$/) ? "u" : "b" }
         /^[ \t]*(#|$)/ { next }
         { sub(/[ \t]*#.*/, ""); p = $1; s = $2; if (s == "") s = "-"
           if (src == "u") { u[p] = s; if (!(p in seen)) { seen[p] = 1; ord[++n] = p } }
           else { b[p] = s; if (!(p in seen)) { seen[p] = 1; ord[++n] = p } } }
         END { for (i = 1; i <= n; i++) { p = ord[i]; if (p in u) print p, (p in b ? "ub" : "u"), u[p]; else print p, "b", b[p] } }' \
        "$@" 2>/dev/null | kfb_atomic_write "$X/appprof" 0644
    # “应用优化”页（VeraHome）认的开关：KEY|标题|选项=值,...（页面自己加“跟随”；同名的盖掉页面内置的那一项）。
    # 每个模块写自己那一份 $X/appknobs.d/<模块>，这里合成 $X/appknobs。显示桥的是 appknobs.d/epd
    mkdir -p $X/appknobs.d
    printf '%s\n' \
        'KFB_SCROLLSTYLE|滚动方式|跟手快刷=1,停下再刷=2' \
        'KFB_SCROLLDELAY|滚动后补刷|0.5 秒后=500,1 秒后=1000,1.5 秒后=1500,不用触摸滚动=0' \
        'KFB_FLIPINPUT|按页全刷只算手动翻页|是=1000,否（画面自己变也算）=0' \
        'KFB_GCN|界面残影定时全刷|关=0,每 20 次刷新=20,每 30 次刷新=30,每 50 次刷新=50' \
        'KFB_NEWWIN|打开时整屏刷新|关=0,开=1' \
        'KFB_ECLIPSE|夜间原生波形（Eclipse）|开=1,关=0' \
        'KFB_DARKCRUSH|暗底压纯黑|关=0,轻=24,标准=36,强=48' \
        'KFB_HEAVY_FLASH|大图后自动清残影|开=1,关=0' \
        'KFB_IMG_DITHER|插图智能抖动|开=1,关=0' \
        'KFB_MONO|快刷黑白分明|关=0,开=128' \
        'KFB_MAXDEFER|画面最长等待|0.6 秒=600,1.2 秒=1200,不限=0' 2>/dev/null | kfb_atomic_write "$X/appknobs.d/epd" 0644
    cat $X/appknobs.d/* 2>/dev/null | grep -v '^[[:space:]]*$' | kfb_atomic_write "$X/appknobs" 0644
    # 要换显示密度的包（内置表里带 DENSITY 的规则，可以以 * 结尾）：桌面打开它们之前等宿主换好密度（/dev/kfb/density.apps）
    awk '/^[ \t]*(#|$)/ { next } { sub(/[ \t]*#.*/, "") } $2 ~ /(^|;)DENSITY=/ { print $1 }' "$VD/boot/appprofiles.conf" 2>/dev/null | kfb_atomic_write "$X/density.apps" 0644
}

# 这个包现在该用的 spec（没有 = 空）：用户的精确匹配 > 内置精确匹配 > 内置前缀匹配（最长的前缀）
appprof_spec() {
    [ -s $X/appprof ] || appprof_publish
    awk -v p="$1" '
        $1 == p { s = $3; exit }
        $1 ~ /\*$/ { pre = substr($1, 1, length($1) - 1); if (index(p, pre) == 1 && length(pre) > best) { best = length(pre); s = $3 } }
        END { if (s != "-") print s }' $X/appprof 2>/dev/null
}

# 这个包生效的那一行来自哪里：b 内置 / u、ub 用户的 / 空 = 没有（前缀行都是内置的）
appprof_src() {
    awk -v p="$1" '
        $1 == p { s = $2; exit }
        $1 ~ /\*$/ { pre = substr($1, 1, length($1) - 1); if (index(p, pre) == 1 && length(pre) > best) { best = length(pre); s = $2 } }
        END { print s }' $X/appprof 2>/dev/null
}

# 告诉桌面这次 fg 处理完了（密度已经换好）：桌面打开要换密度的应用时，先等到这一行再 startActivity（AppProf.launching）
appprof_ack() {
    _df_tmp=$(mktemp "$W/dfg.XXXXXX") || return 0
    printf '%s\n' "$1" > "$_df_tmp" &&
        kfb_replace_file "$_df_tmp" "$X/density.fg" 0644 ||
        rm -f "$_df_tmp"
}

# appprof_fg（cmd 命令循环）和 appprof_rebuild_fg（watchdog 的 settings_apply）都会改
# $W/appprof.pkg / $SYS/settings.app。ash 里后台子进程和父进程共用 $$，所以固定用 $$
# 命名 tmp 会撞；两边也必须在同一个临界区里读-改-写，否则 fg 可能被 rebuild 抢先写成
# “参数没变”而漏发 SET。锁是 $W/appprof.lock 目录，owner 里写 pid / 时间 / 唯一 token。
# 当前秒数：Kobo 上从 ${UPTIME_FILE:-/proc/uptime} 用 read 内建读，不 fork；文件不可读/
# 非数字（macOS 测试没注入时）才回退 date。测试注入 UPTIME_FILE 就能控制锁的 8 秒时钟域。
_appprof_now() {
    _apn=
    _apu=${UPTIME_FILE:-/proc/uptime}
    if [ -r "$_apu" ]; then
        read -r _apn _ 2>/dev/null < "$_apu" || true
    fi
    _apn=${_apn%%.*}
    case "$_apn" in ''|*[!0-9]*) _apn=$(date +%s 2>/dev/null) ;; esac
    case "$_apn" in ''|*[!0-9]*) _apn=0 ;; esac
}
# 锁目录自己的 mtime（epoch 秒）：BusyBox 用 stat -c，macOS 测试用 stat -f。
_appprof_dir_mtime() {
    _apm=$(stat -c '%Y' "$1" 2>/dev/null)
    case "$_apm" in ''|*[!0-9]*) _apm=$(stat -f '%m' "$1" 2>/dev/null) ;; esac
    case "$_apm" in ''|*[!0-9]*) _apm=0 ;; esac
}
# 已拿到锁目录：只做内建 read + printf 和一个 mkdir，不 fork date/mktemp/rm。
_appprof_lock_own() {
    _appprof_lock_seq=$(( ${_appprof_lock_seq:-0} + 1 ))
    _appprof_now
    _appprof_lock_tok="$$-${_apn}-${_appprof_lock_seq}"
    if ! printf '%s %s %s\n' "$$" "$_apn" "$_appprof_lock_tok" > "$W/appprof.lock/owner" 2>/dev/null; then
        rm -rf "$W/appprof.lock" 2>/dev/null || true
        _appprof_lock_tok=
        return 1
    fi
    return 0
}
_appprof_lock() {
    _appprof_lock_tok=
    if mkdir "$W/appprof.lock" 2>/dev/null; then
        _appprof_lock_own
        return $?
    fi
    _apl_tries=0
    while ! mkdir "$W/appprof.lock" 2>/dev/null; do
        _apl_pid=; _apl_ts=0; _apl_tok=; _apl_rest=
        if [ -f "$W/appprof.lock/owner" ] && [ ! -L "$W/appprof.lock/owner" ]; then
            read -r _apl_pid _apl_ts _apl_tok _apl_rest 2>/dev/null < "$W/appprof.lock/owner" || true
        fi
        case "$_apl_pid" in ''|*[!0-9]*) _apl_pid= ;; esac
        case "$_apl_ts" in ''|*[!0-9]*) _apl_ts=0 ;; esac
        _apl_stale=0
        if [ -n "$_apl_pid" ] && [ "$_apl_ts" -gt 0 ]; then
            # 有 owner：pid 不是自己且已死 -> 立即回收；否则按 8 秒超时（单核 zram 抖动更稳）。
            if [ "$_apl_pid" != "$$" ] && ! kill -0 "$_apl_pid" 2>/dev/null; then
                _apl_stale=1
            else
                _appprof_now
                if [ "$_apn" -gt 0 ] && [ $((_apn - _apl_ts)) -ge 8 ]; then
                    _apl_stale=1
                fi
            fi
        else
            # owner 不在 / 时间戳是空的：用锁目录自己的 mtime，不用“我等了多久”。
            _appprof_dir_mtime "$W/appprof.lock"
            _apl_epoch=$(date +%s 2>/dev/null)
            case "$_apl_epoch" in ''|*[!0-9]*) _apl_epoch=0 ;; esac
            if [ "$_apl_epoch" -gt 0 ] && [ "$_apm" -gt 0 ] &&
                [ $((_apl_epoch - _apm)) -ge 5 ]; then
                _apl_stale=1
            fi
        fi
        if [ "$_apl_stale" = 1 ]; then
            if [ -n "$_apl_pid" ] && [ "$_apl_ts" -gt 0 ]; then
                # 回收前再核对 owner，避免删掉别人刚拿到的新锁。
                _apl_cur=
                if [ -f "$W/appprof.lock/owner" ] && [ ! -L "$W/appprof.lock/owner" ]; then
                    _apl_cpid=; _apl_cts=; _apl_ctok=; _apl_crest=
                    read -r _apl_cpid _apl_cts _apl_ctok _apl_crest 2>/dev/null < "$W/appprof.lock/owner" || true
                    _apl_cur="$_apl_cpid $_apl_cts $_apl_ctok"
                fi
                [ "$_apl_cur" = "$_apl_pid $_apl_ts $_apl_tok" ] && rm -rf "$W/appprof.lock" 2>/dev/null
            else
                # 没 owner / 空时间戳：确认 owner 仍无效且目录 mtime 仍然老，才回收。
                _apl_cur_ok=0
                if [ -f "$W/appprof.lock/owner" ] && [ ! -L "$W/appprof.lock/owner" ]; then
                    _apl_cpid=; _apl_cts=; _apl_ctok=; _apl_crest=
                    read -r _apl_cpid _apl_cts _apl_ctok _apl_crest 2>/dev/null < "$W/appprof.lock/owner" || true
                    case "$_apl_cpid" in ''|*[!0-9]*) _apl_cpid= ;; esac
                    case "$_apl_cts" in ''|*[!0-9]*) _apl_cts=0 ;; esac
                    [ -n "$_apl_cpid" ] && [ "$_apl_cts" -gt 0 ] && _apl_cur_ok=1
                fi
                _appprof_dir_mtime "$W/appprof.lock"
                _apl_epoch2=$(date +%s 2>/dev/null)
                case "$_apl_epoch2" in ''|*[!0-9]*) _apl_epoch2=0 ;; esac
                if [ "$_apl_cur_ok" = 0 ] && [ "$_apl_epoch2" -gt 0 ] && [ "$_apm" -gt 0 ] &&
                    [ $((_apl_epoch2 - _apm)) -ge 5 ]; then
                    rm -rf "$W/appprof.lock" 2>/dev/null
                fi
            fi
        fi
        _apl_tries=$((_apl_tries + 1))
        # 默认 40 次（约 2 s）；测试可注入 APPPROF_LOCK_TRIES=2 快速验证“新鲜锁不被抢”。
        _apl_max=${APPPROF_LOCK_TRIES:-40}
        case "$_apl_max" in ''|*[!0-9]*) _apl_max=40 ;; esac
        [ "$_apl_tries" -ge "$_apl_max" ] && return 1
        # Kobo BusyBox 有 usleep（约 50 ms x 40 = 2 s）；macOS 测试用 sleep 的 0.05。
        usleep 50000 2>/dev/null || sleep 0.05 2>/dev/null || sleep 1
    done
    _appprof_lock_own
    return $?
}
_appprof_unlock() {
    [ -n "${_appprof_lock_tok:-}" ] || return 0
    _aul_pid=; _aul_ts=; _aul_tok=; _aul_rest=
    if [ -f "$W/appprof.lock/owner" ]; then
        read -r _aul_pid _aul_ts _aul_tok _aul_rest 2>/dev/null < "$W/appprof.lock/owner" || true
    fi
    if [ -n "$_aul_tok" ] && [ "$_aul_tok" = "$_appprof_lock_tok" ]; then
        rm -rf "$W/appprof.lock" 2>/dev/null || true
    fi
    _appprof_lock_tok=
    return 0
}

# 这个包当前生效的 settings.app 行：只留白名单键，SLIM= 不写进显示参数。
# 用户在 settings.conf 里明确设过全局 KFB_FLASH，内置推荐（b）里的 KFB_FLASH 就要让位：
# 全局 KFB_FLASH=6 必须盖住微信读书内置的 KFB_FLASH=10。其余全局视觉键不动内置值：
# KFB_CONTRAST / KFB_LIGHTF / KFB_DARKEN 往往是内置推荐专门给这个应用调过的，改全局时
# 不能把它们悄悄删掉。内置 tuned 的 KFB_MODE/HOLD/SETTLE/PACE 同样保持不动；
# 用户给这个应用存的设置（u / ub）整行盖住内置推荐，照样优先于全局。
_appprof_compute_app_lines() {
    apc_pkg=$1; apc_spec=$2
    apc_new=$(appprof_lines "$apc_spec" | grep -v '^SLIM=')
    [ -n "$apc_new" ] || return 0
    [ "$(appprof_src "$apc_pkg")" = b ] || { printf '%s\n' "$apc_new"; return 0; }
    if grep -q '^KFB_FLASH=' "$SYS/settings.conf" 2>/dev/null; then
        apc_new=$(printf '%s\n' "$apc_new" | grep -v '^KFB_FLASH=')
    fi
    [ -n "$apc_new" ] && printf '%s\n' "$apc_new"
}

appprof_fg() {
    ap_pkg=$1
    [ "$ap_pkg" = com.veradroid.home ] && ap_pkg=home
    [ "$ap_pkg" = home ] || appprof_valid_pkg "$ap_pkg" || return 0
    if ! _appprof_lock; then
        t "app display $ap_pkg: lock timeout, applying density/ack only"
        appprof_density_fg "$ap_pkg"
        appprof_ack "$ap_pkg"
        return 0
    fi
    # 同一个包：显示参数不动；换密度 / ack 是慢操作，放到锁外再做。
    if [ "$ap_pkg" = "$(cat "$W/appprof.pkg" 2>/dev/null)" ]; then
        _appprof_unlock
        appprof_density_fg "$ap_pkg"
        appprof_ack "$ap_pkg"
        return 0
    fi
    ap_spec=; [ "$ap_pkg" = home ] || ap_spec=$(appprof_spec "$ap_pkg")
    ap_new=$(_appprof_compute_app_lines "$ap_pkg" "$ap_spec")
    ap_old=$(cat "$SYS/settings.app" 2>/dev/null)
    ap_write_failed=0
    if [ "$ap_new" != "$ap_old" ]; then
        if [ -n "$ap_new" ]; then
            ap_tmp=$(mktemp "$SYS/settings.app.XXXXXX") || ap_tmp=
            if [ -n "$ap_tmp" ] && printf '%s\n' "$ap_new" > "$ap_tmp" &&
                mv -f "$ap_tmp" "$SYS/settings.app"; then
                :
            else
                [ -n "$ap_tmp" ] && rm -f "$ap_tmp"
                ap_write_failed=1
            fi
        else
            rm -f "$SYS/settings.app" 2>/dev/null
            [ -e "$SYS/settings.app" ] && ap_write_failed=1
        fi
    fi
    [ "$ap_write_failed" = 0 ] && printf '%s\n' "$ap_pkg" > "$W/appprof.pkg"
    _appprof_unlock
    # 显示密度先换（应用要在画第一帧之前拿到新的配置）；和显示桥参数互不相干。
    appprof_density_fg "$ap_pkg"
    appprof_ack "$ap_pkg"
    if [ "$ap_write_failed" = 1 ]; then
        t "app display $ap_pkg: settings.app write failed"
        return 0
    fi
    if [ "$ap_new" = "$ap_old" ]; then
        # 参数没变也算换了窗口：KFB_NEWWIN=1 时照样让新应用的第一屏闪刷一次；桌面 / 应用之间切换时数页开关（FLIPCOUNT）照样要换
        ap_msg=; [ "$ap_pkg" = home ] && ap_msg="FLIPCOUNT 0" || ap_msg="FLIPCOUNT 1"
        settings_load 2>/dev/null || true
        if [ "${KFB_NEWWIN:-0}" = 1 ]; then
            ap_msg="$ap_msg
NEWWIN"
        fi
        if [ -p $X/epd.fifo ] && alive $W/epd.pid; then
            if type vd_timeout >/dev/null 2>&1; then vd_timeout 3 sh -c 'printf "%s\n" "$1" > "$2"' sh "$ap_msg" $X/epd.fifo
            else printf '%s\n' "$ap_msg" > $X/epd.fifo; fi
        fi
        t "app display $ap_pkg: same as before (${ap_spec:-global})"; return 0
    fi
    ap_newpkg=1; appprof_send; ap_newpkg=0
    t "app display $ap_pkg: ${ap_spec:-global}"
}

# 全局 KFB_FLASH 变了以后，settings_apply 在 settings_load / settings_publish / epd_send
# 之前调用这里：只重算当前前台应用的 settings.app。不碰 $W/appprof.pkg、不触发 NEWWIN、
# 不换密度、不 ack、不发 EPD 命令（settings_apply 紧接着统一发一次）。
appprof_rebuild_fg() {
    _appprof_lock || return 0
    ap_pkg=$(cat "$W/appprof.pkg" 2>/dev/null)
    if [ -z "$ap_pkg" ] || { [ "$ap_pkg" != home ] && ! appprof_valid_pkg "$ap_pkg"; }; then
        _appprof_unlock
        return 0
    fi
    ap_spec=; [ "$ap_pkg" = home ] || ap_spec=$(appprof_spec "$ap_pkg")
    ap_new=$(_appprof_compute_app_lines "$ap_pkg" "$ap_spec")
    ap_old=$(cat "$SYS/settings.app" 2>/dev/null)
    if [ "$ap_new" != "$ap_old" ]; then
        if [ -n "$ap_new" ]; then
            ap_tmp=$(mktemp "$SYS/settings.app.XXXXXX") || ap_tmp=
            if [ -n "$ap_tmp" ] && printf '%s\n' "$ap_new" > "$ap_tmp" &&
                mv -f "$ap_tmp" "$SYS/settings.app"; then
                :
            else
                [ -n "$ap_tmp" ] && rm -f "$ap_tmp"
            fi
        else
            rm -f "$SYS/settings.app" 2>/dev/null
        fi
    fi
    _appprof_unlock
    return 0
}

# 把 settings.app（已经写好）发给显示桥
# 一次写进 FIFO（一次 open，一批命令；以前每条 epd_send 都要 fork 一次查进程，切换应用时多出约 100 ms）
appprof_send() {
    settings_load 2>/dev/null || true
    [ -p $X/epd.fifo ] && alive $W/epd.pid || return 0
    ap_msg=$({ echo "SET $KFB_CONTRAST $KFB_DITHER $KFB_FLASH $KFB_INVERT $KFB_MODE $KFB_SETTLE ${KFB_LIGHTF:-0} ${KFB_DARKEN:-0}"
      echo "HOLD ${KFB_HOLD:-70}"
      # 桌面在前台时不数页（桌面换页、切标签不是读书翻页，用不着按页数全刷）
      [ -n "$ap_pkg" ] && { [ "$ap_pkg" = home ] && echo "FLIPCOUNT 0" || echo "FLIPCOUNT 1"; }
      # 换了前台应用（KFB_NEWWIN=1，按新应用的设置）：新应用的第一屏整屏闪刷一次
      [ "${KFB_NEWWIN:-0}" = 1 ] && [ "$ap_newpkg" = 1 ] && echo NEWWIN
      # legacy 的显示桥没有 PACE/CLEAN/REAGL/SETTLE2/SCROLLDU/IMG：那里的 settings.sh 不定义 epd_send_smooth，这几条就不发
      if type epd_send_smooth >/dev/null 2>&1; then
          echo "PACE ${KFB_PACE:-0}"; echo "CLEAN ${KFB_CLEAN:-0}"; echo "REAGL ${KFB_REAGL_MIN:-35}"
          echo "SETTLE2 ${KFB_SETTLE2:-40}"; echo "SCROLLDU ${KFB_SCROLLDU:-0}"; echo "IMG ${KFB_IMG:-0}"
          echo "SCROLLDELAY ${KFB_SCROLLDELAY:-500}"; echo "SCROLLSTYLE ${KFB_SCROLLSTYLE:-1}"; echo "SCROLLWFM ${KFB_SCROLLWFM:-a2}"
          echo "GCN ${KFB_GCN:-0}"; echo "MONO ${KFB_MONO:-0}"; echo "MAXDEFER ${KFB_MAXDEFER:-1200}"; echo "FLIPINPUT ${KFB_FLIPINPUT:-1000}"
          echo "ECLIPSE ${KFB_ECLIPSE:-1}"; echo "DARKCRUSH ${KFB_DARKCRUSH:-36}"; echo "HEAVYFLASH ${KFB_HEAVY_FLASH:-1}"; echo "IMGDITHER ${KFB_IMG_DITHER:-1}"
      elif type epd_scroll_lines >/dev/null 2>&1; then
          epd_scroll_lines      # legacy：触摸滚动这几条它的显示桥也认（SCROLLWFM a2 / du 只有它有）
      fi
      echo "ANIM $KFB_ANIM_MODE $KFB_ANIM_DIR $KFB_ANIM_STEPS $KFB_ANIM_MIN"; })
    # 显示桥在上面的检查和这次写之间退出时，打开 FIFO 写会一直等读者：和 epd_send 一样限 3 秒（vd_timeout，common.sh），
    # 不让命令监听（fg / appset）卡死。没有 vd_timeout 的老宿主照旧直接写。
    if type vd_timeout >/dev/null 2>&1; then vd_timeout 3 sh -c 'printf "%s\n" "$1" > "$2"' sh "$ap_msg" $X/epd.fifo
    else printf '%s\n' "$ap_msg" > $X/epd.fifo; fi
}

# 合并表里这个包的 SLIM=（后台瘦身的选择；没有 = 空）
appprof_slimval() { awk -v p="$1" '$1 == p { print $3 }' $X/appprof 2>/dev/null | tr ';' '\n' | grep '^SLIM='; }

appprof_set() {
    ap_p=${1%%|*}; ap_s=${1#*|}; [ "$ap_s" = "$1" ] && ap_s=
    touch $SYS/settings.apps
    if [ "$ap_p" = '*' ]; then : > $SYS/settings.apps.tmp
    else
        appprof_valid_pkg "$ap_p" || return 0
        awk -v p="$ap_p" '$1 != p' $SYS/settings.apps > $SYS/settings.apps.tmp 2>/dev/null
        if [ "$ap_s" = - ]; then echo "$ap_p -" >> $SYS/settings.apps.tmp
        elif [ -n "$ap_s" ]; then
            ap_c=$(appprof_lines "$ap_s" | tr '\n' ';'); ap_c=${ap_c%;}
            echo "$ap_p ${ap_c:--}" >> $SYS/settings.apps.tmp
        fi
    fi
    mv -f $SYS/settings.apps.tmp $SYS/settings.apps
    ap_slim0=; [ "$ap_p" != '*' ] && ap_slim0=$(appprof_slimval "$ap_p")
    appprof_publish
    # 后台瘦身的选择变了（appslim.sh）：后台按新的选择停用 / 恢复这个应用的组件（"*" = 全部清掉，按默认重做一遍）
    if type appslim_apply >/dev/null 2>&1; then
        if [ "$ap_p" = '*' ]; then ( appslim_lowprio; appslim_all setting ) </dev/null >>"$LOG" 2>&1 3>&- &
        elif [ "$ap_slim0" != "$(appprof_slimval "$ap_p")" ]; then ( appslim_lowprio; appslim_apply "$ap_p" setting ) </dev/null >>"$LOG" 2>&1 3>&- &
        fi
    fi
    # 正在前台的就是它：马上换上（不用等下次切换）
    ap_cur=$(cat $W/appprof.pkg 2>/dev/null); rm -f $W/appprof.pkg
    [ -n "$ap_cur" ] && appprof_fg "$ap_cur"
    t "app display saved: $ap_p ${ap_s:-(default)}"
}

# 启动时：合并表发布出来；上次停在某个应用时留下的 settings.app 不带进新的一次（开机时前台是桌面）
appprof_init() { rm -f $SYS/settings.app $W/appprof.pkg; appprof_density_boot; appprof_publish; }

# ---- 显示密度：规则里的 DENSITY=auto1080 | <数字>（只认内置表 appprofiles.conf，用户的设置存不了这个键）----
# 多看（com.duokan.reader / com.duokan.einkreader）自己把阅读页的密度改成 320 × 屏宽 / 1080（PW6 1272 → 376），系统是 300：
# 字按 376 画、版面按 300 排，右边和下面的字出了屏幕。它在前台时把系统密度临时换成同一个值（auto1080），离开就换回默认。
# 实现：容器里 service call window（IWindowManager，原生程序，约 50 ms；wm density 要起 app_process，约 1 秒）
#   12 = setForcedDisplayDensityForUser(display, density, user)   13 = clearForcedDisplayDensityForUser(display, user)
#   10 = getInitialDisplayDensity(display)                         6 = getInitialDisplaySize(display, out Point)
# 系统会把强制密度存进 Settings.Secure display_density_forced（/data/system/users/0/settings_secure.xml），重启后还在：
# 开机前（appprof_density_boot，容器起来之前）和停止后（stop.sh）都把它从文件里抹掉——留下一个 376 别的应用就全都变样。
# $W/density.cur = 现在生效的强制密度（空 / 没有 = 默认）；只有值真的变了才调一次（一次前台变化最多一次密度变化）。
APPPROF_DENSITY_SETTINGS="$SYS/data/system/users/0/settings_secure.xml"

# 内置表里这个包的 DENSITY 值（精确匹配 > 最长前缀），没有就空
appprof_density_rule() {
    awk -v p="$1" '/^[ \t]*(#|$)/ { next }
        { sub(/[ \t]*#.*/, ""); k = $1; d = ""; n = split($2, a, ";")
          for (i = 1; i <= n; i++) if (a[i] ~ /^DENSITY=/) d = substr(a[i], 9)
          if (k == p) { ex = d; hit = 1 }
          else if (k ~ /\*$/) { pre = substr(k, 1, length(k) - 1); if (index(p, pre) == 1 && length(pre) > best) { best = length(pre); pd = d } } }
        END { print (hit ? ex : pd) }' "$VD/boot/appprofiles.conf" 2>/dev/null
}

# service call 的回复 "Result: Parcel(00000000 00000001 000004f8 000006a0 '....')" → 十进制的各个字（不含开头的异常码）
appprof_parcel_words() { sed -n 's/^Result: Parcel(\([0-9a-f ]*\).*/\1/p' | awk '{ for (i = 2; i <= NF; i++) print $i }' | while read -r w; do echo $((0x$w)); done; }
appprof_wm() { type vd_in >/dev/null 2>&1 || return 1; ad_in=$(vd_in) || return 1; vd_timeout 3 $ad_in /system/bin/service call window "$@" 2>/dev/null; }   # Android 没在跑：什么都不做

# 这个包要的密度（数字）；空 = 默认。auto1080 = 320 × 屏宽 / 1080 舍去小数（屏宽取 Android 的原始显示宽度，开机后算一次）
appprof_density_want() {
    ad_r=; [ "$1" = home ] || ad_r=$(appprof_density_rule "$1")
    case "$ad_r" in
        auto1080)
            ad_w=$(cat $W/density.width 2>/dev/null)
            if [ -z "$ad_w" ]; then
                ad_w=$(appprof_wm 6 i32 0 | appprof_parcel_words | sed -n 2p)   # 1 = Point 不为空，接着是 x y
                case "$ad_w" in ''|*[!0-9]*) return 0 ;; esac
                [ "$ad_w" -ge 400 ] 2>/dev/null || return 0
                echo "$ad_w" > $W/density.width
            fi
            ad_n=$(( 320 * ad_w / 1080 )) ;;   # 取整舍去小数：多看就是这样算的（PW6 实测 376 正好，377 时右边 / 下面各空出 3–4 像素黑边）
        ''|*[!0-9]*) return 0 ;;
        *) ad_n=$ad_r ;;
    esac
    [ "$ad_n" -ge 100 ] && [ "$ad_n" -le 640 ] 2>/dev/null || return 0
    # 和系统原本的密度一样：不用强制
    ad_i=$(cat $W/density.initial 2>/dev/null)
    if [ -z "$ad_i" ]; then ad_i=$(appprof_wm 10 i32 0 | appprof_parcel_words | head -1); case "$ad_i" in ''|*[!0-9]*) ad_i= ;; *) echo "$ad_i" > $W/density.initial ;; esac; fi
    [ "$ad_n" = "$ad_i" ] && return 0
    echo "$ad_n"
}

# 换密度时前台应用（和后台它自己的其它页面）要重建。打开应用 / 从“切换应用”回去时，桌面先发 fg、等宿主换好密度（density.fg）
# 再 startActivity / moveTaskToFront，应用直接按新密度建，不多重建一次；显示桥的 LAUNCH 挡住纯色的启动窗口。
# 桌面（VeraHome HomeActivity）自己处理密度变化、不重建（以前每次都重建一次，交出黑底和大一号的半张画面）。
# 把强制密度设成 $1（空 = 恢复默认）；和现在一样就什么都不做
appprof_density_set() {
    ad_cur=$(cat $W/density.cur 2>/dev/null)
    [ "$1" = "$ad_cur" ] && return 0
    if [ -n "$1" ]; then appprof_wm 12 i32 0 i32 "$1" i32 0 | grep -q '^Result: Parcel(00000000 ' || { t "density: setting $1 failed"; return 1; }
    else appprof_wm 13 i32 0 i32 0 | grep -q '^Result: Parcel(00000000 ' || { t "density: reset failed"; rm -f $W/density.cur; return 1; }; fi
    if [ -n "$1" ]; then echo "$1" > $W/density.cur; else rm -f $W/density.cur; fi
    t "density: ${1:-default}${ad_cur:+ (was $ad_cur)}"
}

appprof_density_fg() { appprof_density_set "$(appprof_density_want "$1")"; }

# 返回 Kindle（冻结之前，显示桥已经被 ctl/sleep 挡住）：恢复默认。解冻后桌面打开 ctl/app 里的应用 / 回桌面时发 fg，按那个应用再换。
appprof_density_reset() { [ -s $W/density.cur ] && appprof_density_set ""; return 0; }

# 从系统设置文件里抹掉强制密度（Android 没在跑的时候：开机前、停止后）。原子替换，保留属主 / 权限；AtomicFile 的 .bak 也一样处理
appprof_density_scrub() {
    rm -f $W/density.cur $W/density.width $W/density.initial
    for ad_f in "$APPPROF_DENSITY_SETTINGS" "$APPPROF_DENSITY_SETTINGS.bak"; do
        [ -f "$ad_f" ] && grep -q 'name="display_density_forced" value="[0-9]' "$ad_f" 2>/dev/null || continue
        # 属主（system 1000:1000）一定要保留：root 的 600 文件 system_server 读不了，整个 Secure 设置会被当成空的。
        # 老机型的 busybox 可能没有 stat：用 ls -ln；还拿不到就原地写回（同一个 inode，属主 / 权限不变）
        ad_o=$(stat -c '%u:%g' "$ad_f" 2>/dev/null) || ad_o=; ad_m=$(stat -c '%a' "$ad_f" 2>/dev/null) || ad_m=
        [ -n "$ad_o" ] || ad_o=$(ls -ln "$ad_f" 2>/dev/null | awk '$3 ~ /^[0-9]+$/ && $4 ~ /^[0-9]+$/ { print $3 ":" $4 }')
        if sed 's/\(name="display_density_forced" value="\)[0-9]*"/\1"/' "$ad_f" > "$ad_f.vdtmp" && [ -s "$ad_f.vdtmp" ] &&
           if [ -n "$ad_o" ]; then chown "$ad_o" "$ad_f.vdtmp" && chmod "${ad_m:-600}" "$ad_f.vdtmp" && mv -f "$ad_f.vdtmp" "$ad_f"
           else cat "$ad_f.vdtmp" > "$ad_f" && rm -f "$ad_f.vdtmp"; fi; then
            t "density: removed a saved forced density from ${ad_f##*/}"
        else rm -f "$ad_f.vdtmp"; t "density: could not clean ${ad_f##*/}"; fi
    done
    return 0
}
appprof_density_boot() { appprof_density_scrub; }
