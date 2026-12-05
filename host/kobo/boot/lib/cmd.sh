# SPDX-License-Identifier: GPL-3.0-or-later
# Host command listener ($X/ctl/cmd) for VeraDroid on Kobo Libra 2.

input_launch_uncap() {
    [ -p "$W/inject" ] && alive "$W/input.pid" || return 0
    (
        vd_timeout_init
        [ "$VD_TMO_STYLE" != none ] || exit 0
        vd_timeout 1 sh -c 'printf "%s\n" "launch 20000" > "$1"' sh "$W/inject"
    ) </dev/null >/dev/null 2>&1 &
}

numeric() { case "$1" in ''|*[!0-9]*) return 1 ;; esac; }
[ -f "$VD/boot/lib/appprof.sh" ] && . "$VD/boot/lib/appprof.sh"

fwd_off() { rm -f "$W/fwd.id"; }
fwd_on() {
    upload_dir_fix 2>/dev/null || true
    # Shared host network (wlan0) has no firewall blocking LAN ports on Kobo
    echo "host:$1" > "$W/fwd.id"
    t "fwd: port $1 reachable directly on $(kobo_wifi_ip):$1 (hostnet)"
}

rotate_apply() {
    [ -f "$W/rotate" ] || return 0
    rnew=$(rot_deg); rold=$(cat "$W/rotate" 2>/dev/null); [ -n "$rold" ] || rold=0
    [ "$rnew" = "$rold" ] && return 0
    if [ $((rnew % 180)) = $((rold % 180)) ] && [ -f "$W/rotate.live" ] && alive "$W/input.pid" && alive "$W/epd.pid"; then
        gestures_write
        epd_send ROT "$rnew"
        echo "$rnew" > "$W/rotate"
        t "rotate $rold -> $rnew (live)"
    else
        t "rotate $rold -> $rnew: restarting Android"
        do_restart
    fi
}

_subpid() {
    _sp=
    [ -r /proc/self/stat ] && read -r _sp _ < /proc/self/stat 2>/dev/null || true
    echo "${_sp:-$$}"
}

wifi_list() {
    _tp=$(mktemp "$W/wifi.list.XXXXXX") || return 0
    cur=$(kobo_wifi_current)
    kobo_wifi_saved | while IFS= read -r n; do
        if [ -n "$cur" ] && [ "$n" = "$cur" ]; then printf '*%s\n' "$n"; else printf ' %s\n' "$n"; fi
    done > "$_tp"
    kfb_replace_file "$_tp" "$X/ctl/wifi.list" 0644
}

wifi_result() {
    _tp=$(mktemp "$W/wifi.result.XXXXXX") || return 0
    printf '%s\n' "$@" > "$_tp" &&
        kfb_replace_file "$_tp" "$X/ctl/wifi.result" 0644 || rm -f "$_tp"
}

wifi_scan() {
    rm -f "$X/ctl/wifi.result" 2>/dev/null || true
    _tp=$(mktemp "$W/wifi.scan.XXXXXX") || return 0
    kobo_wifi_scan > "$_tp" 2>/dev/null || : > "$_tp"
    kfb_replace_file "$_tp" "$X/ctl/wifi.scan" 0644
}

wifi_connect() {
    rm -f "$X/ctl/wifi.result" 2>/dev/null || true
    hex=$1
    case "$hex" in ''|*[!0-9a-f]*) wifi_result ok=0 "error=bad name"; return 1 ;; esac
    want=$(printf "$(printf '%s' "$hex" | sed 's/../\\x&/g')")
    psk=
    if [ -f "$W/wifi.psk" ]; then
        read -r phn php < "$W/wifi.psk" 2>/dev/null || true
        rm -f "$W/wifi.psk"
        if [ "$phn" = "$hex" ] && [ -n "$php" ]; then
            psk=$(printf "$(printf '%s' "$php" | sed 's/../\\x&/g')")
        fi
    fi
    ok_sel=0
    if [ -n "$psk" ]; then
        kobo_wifi_connect_new "$want" "$psk" && ok_sel=1
    elif kobo_wifi_select "$want"; then
        ok_sel=1
    else
        # Open network not yet saved
        kobo_wifi_connect_new "$want" "" && ok_sel=1
    fi
    if [ "$ok_sel" = 1 ]; then
        i=0
        while [ $i -lt 25 ]; do
            sleep 1; i=$((i + 1))
            [ "$(kobo_wifi_current)" = "$want" ] && [ -n "$(kobo_wifi_ip)" ] && break
        done
        cur=$(kobo_wifi_current)
        ip=$(kobo_wifi_ip)
        if [ "$cur" = "$want" ] && [ -n "$ip" ]; then
            hostnet_write 2>/dev/null || true
            wifi_result ok=1 "essid=$hex"
        elif [ "$cur" = "$want" ]; then
            wifi_result ok=0 "error=dhcp" "essid=$hex"
        else
            wifi_result ok=0 "error=timeout" "essid=$hex"
        fi
    else
        wifi_result ok=0 "error=create" "essid=$hex"
    fi
    wifi_list; status_write
}

opt_run() {
    r=$X/ctl/optimize.result
    b=$(awk '/^MemAvailable:/{print int($2/1024)}' /proc/meminfo)
    sync
    echo 1 > /proc/sys/vm/drop_caches 2>/dev/null || true
    [ -w /proc/sys/vm/compact_memory ] && echo 1 > /proc/sys/vm/compact_memory 2>/dev/null || true
    a=$(awk '/^MemAvailable:/{print int($2/1024)}' /proc/meminfo)
    zo=; zc=
    if [ -r /sys/block/zram0/mm_stat ]; then
        set -- $(cat /sys/block/zram0/mm_stat)
        zo=$(( ${1:-0} / 1048576 )); zc=$(( ${2:-0} / 1048576 ))
    fi
    cp=0; [ -s "$W/compile.queue" ] && cp=$(wc -l < "$W/compile.queue" | tr -d ' ')
    ck=0
    if [ "$cp" -gt 0 ] && kobo_is_charging && type compile_kick >/dev/null 2>&1; then compile_kick; ck=1; fi
    _r_tmp=$(mktemp "$W/optimize.result.XXXXXX") || return 0
    { echo "before=$b"; echo "after=$a"; echo "zram_orig_mb=$zo"; echo "zram_compr_mb=$zc"
      echo "compile_pending=$cp"; echo "compile_kicked=$ck"; } > "$_r_tmp" &&
        kfb_replace_file "$_r_tmp" "$r" 0644 || rm -f "$_r_tmp"
    t "optimize: MemAvailable $b -> $a MB, zram ${zo:-?}/${zc:-?} MB"
}

# 重建 / 打开命令 FIFO。display_prepare 建好以后可能被解冻竞态里的普通文件顶掉、或被删掉（Java 先建普通文件，
# mkfifo 随之 File exists），监听进程必须自己会恢复，否则 watchdog 只会一遍遍重启一个永远打不开 FIFO 的监听。
# 权限只走 container.sh 的 cmd_fifo_permissions（0:$vh_uid 0660 / 0600 兜底），绝不放宽成 0622。
cmd_fifo_open() {
    cmdfifo=${cmdfifo:-$X/ctl/cmd}
    mkdir -p "$X/ctl" 2>/dev/null || true
    cf_i=0
    while [ ! -p "$cmdfifo" ] && [ "$cf_i" -lt 20 ]; do
        rm -f "$cmdfifo" 2>/dev/null || true
        mkfifo -m 0600 "$cmdfifo" 2>/dev/null || true
        [ -p "$cmdfifo" ] || usleep 100000
        cf_i=$((cf_i + 1))
    done
    [ -p "$cmdfifo" ] || { t "cmd: cannot create $cmdfifo"; return 1; }
    cmd_fifo_permissions listen || { t "cmd: cannot secure $cmdfifo"; return 1; }
    # 关掉旧的 fd 3（重开路径上会走到）：包在复合命令里，免得 2>/dev/null 永久改掉本进程的 stderr
    { exec 3>&-; } 2>/dev/null || true
    { exec 3<>"$cmdfifo"; } 2>/dev/null || { t "cmd: cannot open $cmdfifo"; return 1; }
    return 0
}

# ---- 离线升级：结果写 $X/ctl/offlineupd.result（ok=1|ok=0 + error），桌面 500ms 轮询 ----
# 复制 / 校验上百 MB 的包要几十秒，放在监听循环里会挡住 status / install / wa 等命令，所以整段在后台子 shell 里跑。
# 结果先在 $W 里用 mktemp 建好，再 mv 原子替换到 ctl/：VeraHome 永远读不到写了一半的文件。
OUD_RESULT=
OUD_PID=

offlineupd_result_write() { # ok [key=value ...]
    _od_ok=$1; shift
    OUD_RESULT=${OUD_RESULT:-$X/ctl/offlineupd.result}
    OUD_PID=${OUD_PID:-$$}
    _od_tmp=$(mktemp "$W/offlineupd.result.XXXXXX") || return 1
    {
        printf 'ok=%s\n' "$_od_ok"
        for _od_kv in "$@"; do printf '%s\n' "$_od_kv"; done
    } > "$_od_tmp" 2>/dev/null && kfb_replace_file "$_od_tmp" "$OUD_RESULT" 0644 2>/dev/null \
        || rm -f "$_od_tmp" 2>/dev/null
    return 0
}

# 只释放自己拿到的锁（另一个升级可能已经接手）
offlineupd_cleanup() {
    [ -n "$OUD_PID" ] || return 0
    _od_lock="$W/offlineupd.lock"
    _od_owner=$(cat "$_od_lock/pid" 2>/dev/null) || _od_owner=
    [ "$_od_owner" = "$OUD_PID" ] || return 0
    if type pid_lock_release >/dev/null 2>&1; then
        pid_lock_release "$_od_lock" "$OUD_PID" 2>/dev/null || true
    else
        rm -f "$_od_lock/pid" 2>/dev/null || true
        rmdir "$_od_lock" 2>/dev/null || true
    fi
    return 0
}

# Keep the version normalization identical to lib/localupdate.sh / lib/status.sh.
cmd_norm_ver() {
    _cnv=$1
    case "$_cnv" in
        *-kobo-*) _cnv=${_cnv%%-kobo-*} ;;
    esac
    printf '%s' "$_cnv"
}

# Fail-closed signature + manifest binding for an offline package BEFORE staging,
# deleting the source or restarting. Signature sources: SHA256SUMS.sig inside the
# payload (R2 layout) or one README-INSTALL.txt Ed25519 trailer (1.2.0-compatible).
# Always verifies against the INSTALLED $VD/boot/release.pub, never the zip's copy.
offlineupd_verify_zip() { # $1 = zip path, $2 = expected version
    _ov_want=$2
    [ -f "$1" ] && [ ! -L "$1" ] || { t "offlineupd: rejected missing/symlinked package: $1"; return 1; }
    [ -x "$VD/bin/vdsign" ] || { t "offlineupd: vdsign is missing"; return 1; }
    [ -f "$VD/boot/release.pub" ] && [ ! -L "$VD/boot/release.pub" ] || {
        t "offlineupd: release.pub is missing or unsafe"; return 1; }
    _ov_t=$(mktemp -d "$W/ou.XXXXXX") || return 1
    _ov_rc=1
    _ov_have=
    for _ov_pref in ".adds/Veradroid-Libra2" ".adds/veradroid-libra2"; do
        # Cap zip-bomb extraction into tmpfs: 1 MiB + 1 and 512 B + 1. The pipe
        # status is head's, so validate sizes explicitly before vdsign.
        unzip -p "$1" "$_ov_pref/SHA256SUMS" 2>/dev/null | head -c 1048577 > "$_ov_t/SHA256SUMS"
        _ov_ssz=$(wc -c < "$_ov_t/SHA256SUMS" 2>/dev/null | tr -d ' ')
        if [ -z "$_ov_ssz" ] || [ "$_ov_ssz" -lt 1 ] || [ "$_ov_ssz" -gt 1048576 ]; then
            continue
        fi
        _ov_has_sig=0
        if unzip -l "$1" 2>/dev/null |
            awk -v m="$_ov_pref/SHA256SUMS.sig" '$NF == m { found=1 } END { exit !found }'; then
            _ov_has_sig=1
        fi
        unzip -p "$1" "$_ov_pref/SHA256SUMS.sig" 2>/dev/null | head -c 513 > "$_ov_t/SHA256SUMS.sig"
        _ov_gsz=$(wc -c < "$_ov_t/SHA256SUMS.sig" 2>/dev/null | tr -d ' ')
        _ov_sig_ok=0
        if [ "$_ov_has_sig" = 1 ]; then
            # Present (even empty/oversized): it must be the signature we use.
            # Never fall back to README when the member exists but is invalid.
            [ -n "$_ov_gsz" ] && [ "$_ov_gsz" -ge 1 ] && [ "$_ov_gsz" -le 512 ] && _ov_sig_ok=1
        elif [ "$_ov_gsz" = 0 ]; then
            # Absent SRC signature: accept the single README trailer instead.
            unzip -p "$1" "README-INSTALL.txt" 2>/dev/null | head -c 65537 > "$_ov_t/README-INSTALL.txt"
            _ov_rsz=$(wc -c < "$_ov_t/README-INSTALL.txt" 2>/dev/null | tr -d ' ')
            if [ -n "$_ov_rsz" ] && [ "$_ov_rsz" -ge 1 ] && [ "$_ov_rsz" -le 65536 ]; then
                _ov_rlines=$(grep -cE '^SHA256SUMS-Ed25519-Sig: [0-9a-f]{128}$' "$_ov_t/README-INSTALL.txt" 2>/dev/null)
                if [ "$_ov_rlines" = 1 ]; then
                    grep -E '^SHA256SUMS-Ed25519-Sig: [0-9a-f]{128}$' "$_ov_t/README-INSTALL.txt" |
                        sed 's/^SHA256SUMS-Ed25519-Sig: //' > "$_ov_t/SHA256SUMS.sig"
                    _ov_sig_ok=1
                fi
            fi
        fi
        [ "$_ov_sig_ok" = 1 ] || continue
        if "$VD/bin/vdsign" verify "$VD/boot/release.pub" "$_ov_t/SHA256SUMS" "$_ov_t/SHA256SUMS.sig"; then
            _ov_have=1
            break
        fi
    done
    if [ "$_ov_have" = 1 ]; then
        # Bind manifest.json to the signed SHA256SUMS and the filename version.
        unzip -p "$1" "$_ov_pref/manifest.json" 2>/dev/null | head -c 65537 > "$_ov_t/manifest.json"
        _ov_msz=$(wc -c < "$_ov_t/manifest.json" 2>/dev/null | tr -d ' ')
        _ov_msha=$(sha256sum "$_ov_t/manifest.json" 2>/dev/null | awk '{print $1}')
        _ov_want_msha=$(LC_ALL=C awk -v want="manifest.json" '
            {
                h = substr($0, 1, 64); m = substr($0, 65, 2); n = substr($0, 67)
                if (length($0) != 66 + length(n) || h ~ /[^0-9a-fA-F]/ ||
                    (m != "  " && m != " *")) next
                if (n == want) {
                    if (found) bad = 1
                    found = 1
                    print h
                }
            }
            END { if (!found || bad) exit 1 }
        ' "$_ov_t/SHA256SUMS" 2>/dev/null) || _ov_want_msha=
        _ov_prod=$(grep -cE '"product"[[:space:]]*:[[:space:]]*"veradroid-kobo-libra2"' "$_ov_t/manifest.json" 2>/dev/null || true)
        _ov_mver=$(sed -n 's/.*"version"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$_ov_t/manifest.json" 2>/dev/null | head -n 1)
        _ov_mver=$(cmd_norm_ver "$_ov_mver")
        if [ -n "$_ov_msz" ] && [ "$_ov_msz" -ge 1 ] && [ "$_ov_msz" -le 65536 ] &&
            [ -n "$_ov_msha" ] && [ -n "$_ov_want_msha" ] && [ "$_ov_msha" = "$_ov_want_msha" ] &&
            [ "$_ov_prod" = 1 ] && [ -n "$_ov_mver" ] && [ "$_ov_mver" = "$_ov_want" ]; then
            _ov_rc=0
        else
            t "offlineupd: manifest hash/version does not match signed SHA256SUMS (want ${_ov_want:-?})"
        fi
    fi
    rm -rf "$_ov_t" 2>/dev/null
    return "$_ov_rc"
}

offlineupd_worker() { # apply|force
    OUD_RESULT=$X/ctl/offlineupd.result
    OUD_PID=
    { read -r OUD_PID _ < /proc/self/stat; } 2>/dev/null || OUD_PID=$$
    [ -n "$OUD_PID" ] || OUD_PID=$$
    if ! pid_lock_acquire "$W/offlineupd.lock" 2 20; then
        t "offlineupd: another upgrade is already being prepared, request ignored"
        return 0
    fi
    trap 'offlineupd_cleanup' EXIT
    od_a=$1
    od_hit=$(offline_upd_find || true)
    if [ -z "$od_hit" ]; then
        t "offlineupd: no offline package found"
        offlineupd_result_write 0 "error=未检测到离线升级包"
        status_write
        return 0
    fi
    od_p=${od_hit%%	*}; od_rest=${od_hit#*	}
    od_v=${od_rest%%	*}; od_src=${od_rest#*	}
    od_bn=${od_p##*/}
    mkdir -p "$VD/update" 2>/dev/null || true
    od_dst="$VD/update/$od_bn"
    od_ok=1; od_err=
    # Verify the Download source before copying anything into $VD/update.
    if ! offlineupd_verify_zip "$od_p" "$od_v"; then
        od_ok=0
        od_err="升级包数字签名无效或未签名"
    fi
    if [ "$od_ok" = 1 ] && [ "$od_src" != update ]; then
        t "offlineupd: staging $od_p -> $od_dst"
        if ! cp "$od_p" "$od_dst.tmp" 2>/dev/null || ! mv -f "$od_dst.tmp" "$od_dst" 2>/dev/null; then
            rm -f "$od_dst.tmp" 2>/dev/null || true
            od_ok=0
            od_err="复制升级包失败（存储空间不足？）"
        elif ! offlineupd_verify_zip "$od_dst" "$od_v"; then
            # Re-check the staged copy: a bad copy must never reach do_restart.
            rm -f "$od_dst" 2>/dev/null || true
            od_ok=0
            od_err="升级包数字签名无效或未签名"
        fi
    fi
    if [ "$od_ok" = 1 ] && command -v unzip >/dev/null 2>&1 && ! unzip -lq "$od_dst" >/dev/null 2>&1; then
        [ "$od_src" != update ] && rm -f "$od_dst" 2>/dev/null || true
        od_ok=0
        od_err="压缩包损坏或下载不完整"
    fi
    if [ "$od_ok" != 1 ]; then
        t "offlineupd: failed: $od_err"
        offlineupd_result_write 0 "error=$od_err"
        status_write
        return 0
    fi
    [ "$od_a" = force ] && touch "$VD/update/.force" 2>/dev/null || rm -f "$VD/update/.force" 2>/dev/null || true
    # Pin the exact package we verified: localupdate installs .target verbatim
    # instead of re-running find_best_zip (which could prefer a newer forged zip).
    _od_target_tmp="$VD/update/.target.tmp"
    if printf '%s\n' "$od_bn" > "$_od_target_tmp" 2>/dev/null &&
        mv -f "$_od_target_tmp" "$VD/update/.target" 2>/dev/null; then
        chmod 644 "$VD/update/.target" 2>/dev/null || true
    else
        rm -f "$_od_target_tmp" 2>/dev/null || true
        t "offlineupd: cannot record verified target $od_bn"
        offlineupd_result_write 0 "error=无法记录升级包目标"
        status_write
        return 0
    fi
    [ "$od_src" != update ] && rm -f "$od_p" 2>/dev/null || true
    t "offlineupd: applying $od_bn (v$od_v, mode=$od_a) via restart"
    offlineupd_result_write 1 "state=restarting"
    # 让监听进程走正常的 restart（它知道停 Android 的顺序）；监听不在 / 不响应时自己重启，升级不会静默卡住。
    # 写 FIFO 用一个后台写手：监听刚好退出时 open(O_WRONLY) 会永远等读端，卡在这里就再也不会重启。
    if alive "$W/cmd.pid" && [ -p "$X/ctl/cmd" ]; then
        ( printf 'restart\n' > "$X/ctl/cmd" 2>/dev/null ) </dev/null >/dev/null 2>&1 &
        od_i=0
        while [ "$od_i" -lt 20 ]; do
            alive "$W/cmd.pid" || return 0
            usleep 100000 2>/dev/null || sleep 1
            od_i=$((od_i + 1))
        done
        t "offlineupd: command listener did not restart within 2s, restarting directly"
    else
        t "offlineupd: command listener is gone, restarting directly"
    fi
    do_restart
    return 0
}

cmd_listen() {
    cmdfifo=$X/ctl/cmd
    cmd_fifo_open || return 1
    trap 'exec 3>&- 3<&- 2>/dev/null; exit 0' TERM INT
    { [ -f "$X/home/fg" ] && [ ! -L "$X/home/fg" ]; } &&
        { IFS= read -r _bgtrim_fg < "$X/home/fg"; } 2>/dev/null || _bgtrim_fg=
    while :; do
        [ -z "${_bgtrim_watch_until:-}${_bgtrim_pending:-}${_bgtrim_child:-}" ] || bgnice_trim_tick
        if [ -n "${_bgtrim_watch_until:-}${_bgtrim_pending:-}${_bgtrim_child:-}" ]; then
            # BusyBox ash builtin. Keep the listener blocking when idle.
            if ! read -r -t 1 c a <&3; then
                # 超时是常态（没有命令），但路径被换掉 / fd 指向旧 inode 时重建并重开
                if [ ! -p "$cmdfifo" ] || { [ -e /proc/self/fd/3 ] && ! [ "$cmdfifo" -ef /proc/self/fd/3 ]; }; then
                    cmd_fifo_open || { usleep 300000; continue; }
                fi
                continue
            fi
        else
            if ! read -r c a <&3; then
                usleep 300000
                cmd_fifo_open || true
                continue
            fi
        fi
        case "$c" in
        exit)    do_exit ;;
        stop)    do_stop ;;
        restart) do_restart ;;
        reboot)  do_reboot ;;
        poweroff) do_poweroff ;;
        sleep|sleepnow)   [ -p "$W/power.fifo" ] && ( ( echo sleep > "$W/power.fifo" ) </dev/null >/dev/null 2>&1 3>&- & ) ;;
        diag)    ( ( diag_save
                    if _dd=$(mktemp "$W/diag.done.XXXXXX"); then
                        kfb_replace_file "$_dd" "$X/ctl/diag.done" 0644 || rm -f "$_dd"
                    fi
                  ) </dev/null >>"$LOG" 2>&1 & ) ;;
        diagexport) ( ( diag_export ) </dev/null >>"$LOG" 2>&1 & ) ;;
        cfgbackup)  ( ( cfg_backup_cmd "$a" ) </dev/null >>"$LOG" 2>&1 & ) ;;
        offlineupd)
            case "$a" in
                check|'') status_write ;;
                apply|force)
                    # 旧的 ok=0 是上一次的结论（$X/ctl 是 $vh_uid:$vh_uid 0700，桌面删不掉 root 的结果文件）：先 root 删掉，
                    # 后台工作进程再把新的结论原子写回来。
                    rm -f "$X/ctl/offlineupd.result" "$X/ctl/offlineupd.result.tmp"* "$W"/offlineupd.result.* 2>/dev/null || true
                    ( ( exec 3>&-; offlineupd_worker "$a" ) </dev/null >>"$LOG" 2>&1 & ) ;;
            esac ;;
        clear)   epd_send FULL ;;
        screenshot)
            stamp=$(date +%Y%m%d-%H%M%S)
            sf="$SYS/data/media/0/Screenshots/screen-$stamp.png"
            safe_path_no_symlink "$SYS" "data/media/0/Screenshots/screen-$stamp.png" &&
                mkdir -p "${sf%/*}" || continue
            shot="$W/shot-$stamp-$$.png"
            if epd_send SHOT "$shot"; then
                i=0
                while [ ! -s "$shot" ] && [ "$i" -lt 20 ]; do usleep 100000; i=$((i + 1)); done
                if [ -s "$shot" ] && mv -f "$shot" "$sf"; then
                    chmod 0644 "$sf"
                    t "screenshot saved: $sf"
                else
                    rm -f "$shot"
                    t "screenshot failed"
                fi
            fi ;;
        fg)      case "$a" in
                     ''|home|com.veradroid.home) ;;
                     *) [ "$a" = "$(cat "$W/appprof.pkg" 2>/dev/null)" ] || input_launch_uncap ;;
                 esac
                 type bgnice_fg_watch >/dev/null 2>&1 && bgnice_fg_watch "$a"
                 type appprof_fg >/dev/null 2>&1 && appprof_fg "$a"
                 type bgnice_tick >/dev/null 2>&1 && bgnice_tick ;;
        appset)  type appprof_set >/dev/null 2>&1 && appprof_set "$a" ;;
        appdisp)
            if [ "$a" = home ] && type appprof_fg >/dev/null 2>&1; then appprof_fg home; continue; fi
            apkg=${a%%|*}; aspec=${a#*|}
            rm -f "$SYS/settings.app"
            if [ "$apkg" != home ] && [ -n "$aspec" ] && [ "$aspec" != "$a" ]; then
                printf '%s\n' "$aspec" | tr ';' '\n' | grep -E '^(KFB_(CONTRAST|DITHER|FLASH|INVERT|LIGHTF|DARKEN|MODE|SETTLE|HOLD|SMOOTH|PACE|CLEAN|REAGL_MIN|SCROLLDU|IMG|SCROLLDELAY|SCROLLSTYLE|GCN|NEWWIN|MONO|MAXDEFER|FLIPINPUT|ECLIPSE|DARKCRUSH|HEAVY_FLASH|IMG_DITHER|ANIM_MODE|ANIM_DIR|ANIM_STEPS|ANIM_MIN)=[0-9.]{1,6}|KFB_SCROLLWFM=(a2|du))$' > "$SYS/settings.app.tmp.$$"
                [ -s "$SYS/settings.app.tmp.$$" ] && mv -f "$SYS/settings.app.tmp.$$" "$SYS/settings.app" || rm -f "$SYS/settings.app.tmp.$$"
            fi
            settings_load 2>/dev/null || true
            settings_publish
            epd_send SET "$KFB_CONTRAST" "$KFB_DITHER" "$KFB_FLASH" "$KFB_INVERT" "$KFB_MODE" "$KFB_SETTLE" "${KFB_LIGHTF:-0}" "${KFB_DARKEN:-0}"
            epd_send HOLD "${KFB_HOLD:-70}"
            epd_send_scroll
            echo "$apkg" > "$W/appprof.pkg" ;;
        status)  status_write ;;
        apply)   settings_apply ;;
        rotate)
            case "$a" in 0|90|180|270)
                settings_conf_set KFB_ROTATE "$a" || true
                settings_load; settings_publish; rotate_apply ;;
            esac ;;
        autorot)
            case "$a" in 0|90|180|270)
                settings_conf_set KFB_ROTATE "$a" || true
                echo "$a" > "$W/rotate"
                settings_load; settings_publish; gestures_write ;;
            esac ;;
        invert)
            cur=$(sed -n 's/^KFB_INVERT=//p' "$X/settings" 2>/dev/null); [ "$cur" = 1 ] && n=0 || n=1
            settings_conf_set KFB_INVERT "$n" || true
            settings_load; settings_publish
            epd_send SET "$KFB_CONTRAST" "$KFB_DITHER" "$KFB_FLASH" "$KFB_INVERT" "$KFB_MODE" "$KFB_SETTLE" "${KFB_LIGHTF:-0}" "${KFB_DARKEN:-0}"
            status_write ;;
        light)   numeric "$a" && kobo_light_set "$a" && status_write ;;
        warmth)  numeric "$a" && kobo_warmth_set "$a" && status_write ;;
        sleeptime)
            if numeric "$a"; then
                settings_conf_set SLEEP_TIMEOUT "$a" || true
                SLEEP_TIMEOUT=$a; status_write
            fi ;;
        fwd)     numeric "$a" && fwd_on "$a" ;;
        fwdoff)  fwd_off ;;
        appdirs)
            case "$a" in ''|*[!A-Za-z0-9._]*) ;; *)
                mkdir -p "$SYS/data/media/0/WeRead" "$SYS/data/media/0/Download" "$SYS/data/media/0/Android/data/$a" 2>/dev/null
                chmod 777 "$SYS/data/media/0" "$SYS/data/media/0/WeRead" "$SYS/data/media/0/Download" "$SYS/data/media/0/Android/data/$a" 2>/dev/null ;;
            esac ;;
        uninstallapp)
            case "$a" in ''|*[!A-Za-z0-9._]*) ;; *)
                rm -f "$X/ctl/uninst.$a" "$X/ctl/uninst.$a.tmp"* 2>/dev/null || true
                ( ( type compile_hold >/dev/null 2>&1 && compile_hold
                    r=$(adb_sh "cmd package uninstall --user 0 $a" 2>&1 | tr '\n' ' ')
                    type compile_release >/dev/null 2>&1 && compile_release
                    if _ut=$(mktemp "$W/uninst.$a.XXXXXX"); then
                        printf '%s\n' "$r" > "$_ut" &&
                            kfb_replace_file "$_ut" "$X/ctl/uninst.$a" 0644 || rm -f "$_ut"
                    fi
                ) </dev/null >>"$LOG" 2>&1 & ) ;;
            esac ;;
        install)
            # 传书网页 / 商店 / 本地安装：root 身份 pm install。路径只接受白名单目录（两种 VeraHome 写法）或纯文件名。
            case "$a" in
                /sdcard/*) a=/data/media/0/${a#/sdcard/} ;;
                /storage/emulated/0/*) a=/data/media/0/${a#/storage/emulated/0/} ;;
            esac
            case "$a" in
              /data/local/tmp/*|/data/media/0/.upload/*|/data/data/com.veradroid.home/files/upload/*|/data/user/0/com.veradroid.home/files/upload/*) ipath=$a ;;
              ''|*[!A-Za-z0-9._-]*) ipath= ;;
              *) ipath=/data/media/0/.upload/$a ;;
            esac
            case "$ipath" in *[!A-Za-z0-9._/-]*|*..*) ipath= ;; esac
            iname=${ipath##*/}
            # 路径被拒时 ipath 已经空了：名字仍从原始参数取（只用于显示 / 安全的名字才写 inst.*）
            [ -n "$iname" ] || iname=${a##*/}
            ihpath=
            if [ -n "$ipath" ]; then
                ihpath=$SYS$ipath
                case "$ipath" in
                    /data/user/0/com.veradroid.home/files/upload/*|/data/data/com.veradroid.home/files/upload/*)
                        irel=${ipath#*/com.veradroid.home/files/upload/}
                        for icand in "$SYS/data/user/0/com.veradroid.home/files/upload/$irel" \
                                     "$SYS/data/data/com.veradroid.home/files/upload/$irel"; do
                            if [ -f "$icand" ] && [ ! -L "$icand" ]; then ihpath=$icand; break; fi
                        done ;;
                esac
                if [ -L "$ihpath" ] || ! [ -f "$ihpath" ]; then ihpath=; fi
            fi
            # 装不上也要有结论：以前路径 / 文件不对就静默丢掉，桌面和传书网页只能等到超时
            if [ -z "$ipath" ] || [ -z "$ihpath" ]; then
                case "$ipath" in
                    '') ierr="安装包路径不在允许目录内，或文件名含不支持的字符，请重命名为英文或数字后重试" ;;
                    *)  ierr="找不到安装包（可能上传没有完成，请重新上传）" ;;
                esac
                # 状态文件里的名字只用来显示：去掉控制字符和 = ，限制长度（它不再参与任何路径）
                iname_s=$(printf '%s' "$iname" | tr -d '\000-\037\177' | tr '=' '_' | cut -c1-80)
                t "install: refused ${iname_s:-?}: $ierr"
                type wa_apkinst_status >/dev/null 2>&1 && wa_apkinst_status error "${iname_s:-?}" "result=$ierr"
                # inst.<名字> 只在名字能安全当文件名时写（空 / . / .. / 带斜杠的一律不碰）
                case "$iname" in
                    ''|.|..|*/*|*[!A-Za-z0-9._-]*) ;;
                    *) itmp=$(mktemp "$W/inst.$iname.XXXXXX") || continue
                       { printf '%s\n' "$ierr" > "$itmp" && kfb_replace_file "$itmp" "$X/ctl/inst.$iname" 0644 2>/dev/null; } || rm -f "$itmp" 2>/dev/null ;;
                esac
                continue
            fi
            rm -f "$X/ctl/inst.$iname" "$X/ctl/inst.$iname.tmp".* 2>/dev/null || true
            # PM 之前先 ack：TaskCards 立刻显示“正在安装”，不用等 copy / dexopt
            type wa_apkinst_status >/dev/null 2>&1 && wa_apkinst_status installing "$iname" "start=$(date +%s)"
            ( ( exec 3>&-
                iwpid=
                { read -r iwpid _ < /proc/self/stat; } 2>/dev/null || iwpid=$(_subpid)
                [ -n "$iwpid" ] || iwpid=$(_subpid)
                iheld=0
                # 每条出口（成功 / 失败 / 被 kill）都要放开 compile 的安装让路标记；没拿过就不要替别的安装松开
                install_cleanup() {
                    [ "$iheld" = 1 ] && type compile_release >/dev/null 2>&1 && compile_release
                    [ "$(cat "$W/installing" 2>/dev/null)" = "$iwpid" ] && rm -f "$W/installing"
                    return 0
                }
                install_result() { # 输出一行到 ctl/inst.<名字>（$W 临时文件 + chmod 644 + mv）
                    _ir_tmp=$(mktemp "$W/inst.$iname.XXXXXX") || return 0
                    { printf '%s\n' "$1" > "$_ir_tmp" && kfb_replace_file "$_ir_tmp" "$X/ctl/inst.$iname" 0644 2>/dev/null; } || rm -f "$_ir_tmp" 2>/dev/null
                    return 0
                }
                install_status() { # state 结果
                    if type wa_apkinst_status >/dev/null 2>&1; then
                        wa_apkinst_status "$1" "$iname" "result=$2"
                    elif type vp_kvw >/dev/null 2>&1; then
                        vp_kvw "$X/ctl/apkinst.status" "state=$1" "name=$iname" "result=$2"
                    fi
                }
                trap 'install_cleanup' EXIT
                upload_dir_fix 2>/dev/null || true
                # Keep /data/local/tmp root-owned 0755 (Batch A / S5): pm reads the APK as root,
                # so a world-writable tmp is never needed and must not be restored here.
                chown 0:0 "$SYS/data/local/tmp" 2>/dev/null
                chmod 755 "$SYS/data/local/tmp" 2>/dev/null || true
                # 不是 APK（空文件 / 网页 / 没下载完）：不用起 pm，直接把原因给网页 / 商店
                if type apk_precheck >/dev/null 2>&1 && ibad=$(apk_precheck "$ihpath"); then
                    install_result "$ibad"
                    install_status error "$ibad"
                    t "install: $iname refused before pm: $ibad"
                    exit 0
                fi
                # 只有真的拿到 compile 的让路标记才在退出时松开：apk_precheck 早退时不能替同时进行的安装 / 卸载松手
                if type compile_hold >/dev/null 2>&1; then compile_hold; iheld=1; fi
                # 装的时候屏保不冻结 Android（sleep.sh 看这个标记）
                alive "$W/installing" || echo "$iwpid" > "$W/installing"
                sz=$(stat -c%s "$ihpath" 2>/dev/null)
                case "$sz" in
                    ''|*[!0-9]*|0)
                        ierr="安装包为空或读不到大小（可能上传没有完成，请重新上传）"
                        install_result "$ierr"
                        install_status error "$ierr"
                        t "install: $iname refused: $ierr"
                        exit 0 ;;
                esac
                # PackageManager 刚起来 / 正在重启时 cmd package 会 "Can't find service"
                ipi=0
                while [ "$ipi" -lt 15 ]; do
                    adb_sh "cmd package path android" >/dev/null 2>&1 && break
                    sleep 1; ipi=$((ipi + 1))
                done
                r=$(adb_sh "cmd package install -r -d -g -S $sz < $ipath" 2>&1 | tr '\n' ' ')
                case "$r" in
                    *"Unknown option"*"-g"*|*"Unknown argument"*"-g"*|*"Bad option"*"-g"*)
                        t "install: $iname retrying without -g"
                        r=$(adb_sh "cmd package install -r -d -S $sz < $ipath" 2>&1 | tr '\n' ' ') ;;
                esac
                # PM / Binder 短暂不可用：等 3 秒重试一次（不是包的问题，不能记成安装失败）
                case "$r" in
                    *"Can't find service"*|*Binder*|*"timed out"*|*"Timed out"*|*"broken pipe"*|*"Broken pipe"*|*"Try again"*)
                        t "install: $iname transient error ($r), retrying in 3s"
                        sleep 3
                        r=$(adb_sh "cmd package install -r -d -g -S $sz < $ipath" 2>&1 | tr '\n' ' ')
                        case "$r" in
                            *"Unknown option"*"-g"*|*"Unknown argument"*"-g"*|*"Bad option"*"-g"*)
                                r=$(adb_sh "cmd package install -r -d -S $sz < $ipath" 2>&1 | tr '\n' ' ') ;;
                        esac ;;
                esac
                # 把 PackageManager 的错误码换成看得懂的原因放在前面（网页显示“安装失败：”加这一行）
                case "$r" in
                    *Success*) ;;
                    '') r="Failure [未知错误]" ;;
                    *) type apk_fail_reason >/dev/null 2>&1 && r="$(apk_fail_reason "$r" "$ihpath")（$r）" ;;
                esac
                adb_sh 'cmd package set-home-activity com.veradroid.home/.HomeActivity' >/dev/null 2>&1 || true
                install_result "$r"
                case "$r" in *Success*) ist=done ;; *) ist=error ;; esac
                install_status "$ist" "$r"
                t "install: done $iname -> $ist"
                case "$r" in *Success*) type compile_watch >/dev/null 2>&1 && compile_watch ;; esac
                case "$r" in *Success*) type appslim_all >/dev/null 2>&1 && ( appslim_lowprio; appslim_all install ) </dev/null >>"$LOG" 2>&1 3>&- & ;; esac
            ) </dev/null >>"$LOG" 2>&1 & ) ;;
        saver)   type saver_cmd >/dev/null 2>&1 && saver_cmd "$a" ;;
        storage)
            type st_cmd >/dev/null 2>&1 && case "$a" in
                info|detail) ( ( st_cmd "$a" ) </dev/null >>"$LOG" 2>&1 & ) ;;
                "resize "*) sa=${a#resize }; st_num "$sa" && ( ( st_cmd resize "$sa" ) </dev/null >>"$LOG" 2>&1 & ) ;;
                "auto on"|"auto off") st_cmd auto "${a#auto }" ;;
            esac ;;
        wa)      type wa_request >/dev/null 2>&1 && wa_request "$a" ;;
        compile) type compile_cmd >/dev/null 2>&1 && compile_cmd "$a" ;;
        appslim) type appslim_cmd >/dev/null 2>&1 && ( appslim_lowprio; appslim_cmd "$a" ) </dev/null >>"$LOG" 2>&1 3>&- & ;;   # appslim <包> | all | restore
        wrmaint) ( ( wrmaint_cmd "$a" ) </dev/null >>"$LOG" 2>&1 & ) ;;
        optimize) ( ( opt_run ) </dev/null >>"$LOG" 2>&1 & ) ;;
        poke)    touch "$W/lastinput" 2>/dev/null || true; kfb_touch_lasttouch ;;
        wifi)
            case "$a" in
                0|1) ( ( kobo_wifi_set "$a"; [ "$a" = 1 ] && { hostnet_write 2>/dev/null || true; dns_apply 2>/dev/null || true; }; status_write ) </dev/null >>"$LOG" 2>&1 & ) ;;
                *)   status_write ;;
            esac ;;
        wifilist) ( ( wifi_list ) </dev/null >>"$LOG" 2>&1 & ) ;;
        wifiscan) ( ( wifi_scan ) </dev/null >>"$LOG" 2>&1 & ) ;;
        wificonnect) ( ( wifi_connect "$a" ) </dev/null >>"$LOG" 2>&1 & ) ;;
        bt)      type bt_cmd >/dev/null 2>&1 && bt_cmd "$a" ;;
        dns)
            case "$a" in
                auto|aliyun|tencent|google)
                    settings_conf_set DNS_MODE "$a" || true
                    settings_load; settings_publish; dns_apply ;;
            esac ;;
        esac
    done
}

wrmaint_status() {
    _status_tmp=$(mktemp "$W/wrmaint.txt.XXXXXX") || return 1
    _ma=$(awk '/^MemAvailable:/{printf "%.1f MB", $2/1024}' /proc/meminfo 2>/dev/null)
    _zr=$(awk '{printf "%.1f MB", $1/1024/1024}' /sys/block/zram0/compr_data_size 2>/dev/null)
    _cf=$(awk '{printf "%d MHz", $1/1000}' /sys/devices/system/cpu/cpu0/cpufreq/scaling_max_freq 2>/dev/null)
    _lps=$(awk '/LPS mode:/{sub(/.*LPS mode:[[:space:]]*/, ""); sub(/[[:space:]]*\(.*/, ""); print; exit}' /proc/net/rtl8723ds/wlan0/ps_info 2>/dev/null)
    _usb="已关闭"
    if type usb_mtp_active >/dev/null 2>&1 && usb_mtp_active; then
        _usb="已连接电脑"
    elif type usb_mtp_running >/dev/null 2>&1 && usb_mtp_running; then
        _usb="已就绪"
    fi
    _bt="关"
    if type bt_is_on >/dev/null 2>&1 && bt_is_on; then
        _ba=$(cat "$W/bt.audio.name" 2>/dev/null)
        if [ -n "$_ba" ] && alive "$W/bt-audio.pid"; then
            _bt="开（音频：$_ba）"
        else
            _bt="开"
        fi
    fi
    _wr="$SYS/data/data/com.tencent.weread.eink"
    _has_wr=0
    [ -d "$_wr" ] && _has_wr=1
    {
        echo "可用内存：${_ma:-?}（ZRAM 已压缩：${_zr:-0 MB}）"
        echo "当前 CPU 上限：${_cf:-?}（静止限频：${IDLE_CAP_MS:-10000}ms / $(( ${IDLE_CAP_KHZ:-792000} / 1000 ))MHz）"
        echo "USB MTP：${_usb}　|　蓝牙：${_bt}　|　Wi-Fi LPS：${_lps:-auto}"
        echo "笔锋加黑档位：${KFB_FONT_GAMMA:-2}　|　插图智能抖动：${KFB_IMG_DITHER:-1}　|　息灯超时：${FL_TIMEOUT:-0} 秒"
        if [ "$_has_wr" = 1 ]; then
            _odex=$(ls -lh "$SYS"/data/app/com.tencent.weread.eink-*/oat/arm/base.odex 2>/dev/null | awk 'NR==1{print $5}')
            _wal_b=0
            for _wf in "$_wr"/databases/*-wal "$_wr"/databases/*/*-wal; do
                [ -f "$_wf" ] || continue
                _sz=$(wc -c < "$_wf" 2>/dev/null || echo 0)
                _wal_b=$((_wal_b + _sz))
            done
            _wal_kb=$((_wal_b / 1024))
            _log_mb=$(du -sm "$_wr/files/log" 2>/dev/null | awk '{print $1}')
            _zip_mb=$(du -sm "$_wr/cache/downloader" 2>/dev/null | awk '{print $1}')
            echo "微信读书热点包 (base.odex)：${_odex:-未编译}"
            echo "微信读书 WAL：${_wal_kb} KB　|　日志：${_log_mb:-0} MB　|　残包：${_zip_mb:-0} MB"
        fi
    } > "$_status_tmp" && kfb_replace_file "$_status_tmp" "$X/wrmaint.txt" 0644 ||
        { rm -f "$_status_tmp"; return 1; }
}

wrmaint_clean() {
    _wr="$SYS/data/data/com.tencent.weread.eink"
    [ -d "$_wr" ] || return 1
    type wr_purge_files >/dev/null 2>&1 || { t "wrmaint: wr_purge_files missing"; return 1; }
    wr_purge_files "$SYS" "data/data/com.tencent.weread.eink/files/log" '*'
    wr_purge_files "$SYS" "data/data/com.tencent.weread.eink/files/logs" '*'
    wr_purge_files "$SYS" "data/data/com.tencent.weread.eink/files/BusReport" '*'
    wr_purge_files "$SYS" "data/data/com.tencent.weread.eink/files" 'wr.log.*'
    wr_purge_files "$SYS" "data/data/com.tencent.weread.eink/cache/downloader" '*.zip'
    adb_sh '
        failed=0
        for f in /data/data/com.tencent.weread.eink/databases/WRAccount \
                 /data/data/com.tencent.weread.eink/databases/*/WRBook \
                 /data/data/com.tencent.weread.eink/databases/*/WRReader \
                 /data/data/com.tencent.weread.eink/databases/WRBook \
                 /data/data/com.tencent.weread.eink/databases/WRReader; do
            [ -f "$f" ] || continue
            if result=$(/system/xbin/sqlite3 -batch -bail -list -noheader -cmd ".timeout 1500" "$f" \
                    "PRAGMA optimize; PRAGMA wal_checkpoint(TRUNCATE);"); then
                case "$result" in "0|0|0"|"0|-1|-1") continue ;; esac
            fi
            echo "wrmaint: checkpoint failed for $f (${result:-no result})" >&2
            failed=1
        done
        exit "$failed"'
}

wrmaint_profile() {
    if [ -f "$VD/boot/weread-speed-profile.sh" ]; then
        sh "$VD/boot/weread-speed-profile.sh"
    else
        sh "$VD/tools/weread-speed-profile.sh"
    fi
}

wrmaint_result() {
    _result_tmp=$(mktemp "$W/wrmaint.$1.XXXXXX") || return 1
    printf 'request=%s\nstate=%s\n' "$2" "$3" > "$_result_tmp" &&
        kfb_replace_file "$_result_tmp" "$X/ctl/wrmaint.$1.result" 0644 ||
        { rm -f "$_result_tmp"; return 1; }
}

wrmaint_cmd() {
    _job=${1%% *}
    case "$_job" in
        wal|profile) ;;
        *) wrmaint_status; return ;;
    esac
    _request=${1#* }
    [ "$_request" != "$1" ] || _request=0
    numeric "$_request" || return 1
    _lock="$W/wrmaint.$_job.lock"
    if ! pid_lock_acquire "$_lock" 2 1; then
        # Never clobber the active worker's request=/state=running receipt; only write busy
        # when the existing file is not already an active run of this job.
        _active_state=$(sed -n 's/^state=//p' "$X/ctl/wrmaint.$_job.result" 2>/dev/null | tail -n 1)
        [ "$_active_state" = running ] || wrmaint_result "$_job" "$_request" busy
        return 0
    fi
    _lock_pid=$(cat "$_lock/pid" 2>/dev/null) || _lock_pid=
    _done=0
    # A TERM/INT-killed worker must exit AND release the lock; if it dies before publishing the
    # final state, the EXIT trap writes failed first so the web UI never stays on "running".
    trap '[ "$_done" = 1 ] || wrmaint_result "$_job" "$_request" failed; pid_lock_release "$_lock" "$_lock_pid"' EXIT
    trap 'exit 143' TERM
    trap 'exit 130' INT
    wrmaint_result "$_job" "$_request" running || return 1
    _state=failed
    case "$_job" in
        wal) wrmaint_clean && _state=complete ;;
        profile) wrmaint_profile && _state=complete ;;
    esac
    wrmaint_status || true
    if wrmaint_result "$_job" "$_request" "$_state"; then _done=1; fi
}

# ---- One-tap Configuration Backup & Restore ($VD/backup/veradroid-cfg-*.tar.gz) ----

cfg_backup_write_result() {
    _tmp=$(mktemp "$W/cfgbackup.result.XXXXXX") || return 0
    : > "$_tmp"
    for _kv in "$@"; do printf '%s\n' "$_kv" >> "$_tmp"; done
    kfb_replace_file "$_tmp" "$X/ctl/cfgbackup.result" 0644 2>/dev/null || rm -f "$_tmp"
}

cfg_backup_list() {
    mkdir -p "$VD/backup" 2>/dev/null || true
    _tmp=$(mktemp "$W/cfgbackup.list.XXXXXX") || return 0
    : > "$_tmp"
    for _f in $(ls -1t "$VD/backup"/veradroid-cfg-*.tar.gz 2>/dev/null); do
        [ -f "$_f" ] || continue
        _bn=${_f##*/}
        _kb=$(( ($(wc -c < "$_f" 2>/dev/null || echo 0) + 1023) / 1024 ))
        _dt=$(printf '%s' "$_bn" | sed -n 's/^veradroid-cfg-\([0-9]\{4\}\)\([0-9]\{2\}\)\([0-9]\{2\}\)-\([0-9]\{2\}\)\([0-9]\{2\}\)[0-9]\{2\}\.tar\.gz$/\1-\2-\3 \4:\5/p')
        printf '%s\t%s\t%s\n' "$_bn" "$_kb" "${_dt:-$_bn}" >> "$_tmp"
    done
    kfb_replace_file "$_tmp" "$X/ctl/cfgbackup.list" 0644 2>/dev/null || rm -f "$_tmp"
}

cfg_backup_save() {
    mkdir -p "$VD/backup" 2>/dev/null || true
    _ts=$(date +%Y%m%d-%H%M%S)
    _bn="veradroid-cfg-${_ts}.tar.gz"
    _st="/tmp/vd-cfg-save.$$"
    rm -rf "$_st"
    mkdir -p "$_st/prefs" 2>/dev/null || { cfg_backup_write_result ok=0 op=save "error=无法创建临时目录"; return 1; }
    {
        echo "time=$(date '+%F %T')"
        echo "version=$(head -1 "$VD/VERSION" 2>/dev/null)"
        echo "model=libra2"
    } > "$_st/meta.txt"
    [ -f "$SYS/settings.conf" ] && cp "$SYS/settings.conf" "$_st/settings.conf" 2>/dev/null || true
    [ -f "$SYS/settings.apps" ] && cp "$SYS/settings.apps" "$_st/settings.apps" 2>/dev/null || true
    [ -f "$SYS/data/media/0/Screensaver/.vd-saver" ] && cp "$SYS/data/media/0/Screensaver/.vd-saver" "$_st/vd-saver" 2>/dev/null || true
    _sp="$SYS/data/data/com.veradroid.home/shared_prefs"
    if [ -d "$_sp" ]; then
        for _xml in "$_sp"/*.xml; do
            [ -f "$_xml" ] || continue
            case "${_xml##*/}" in
                *token*|*lock*|*pin*) continue ;;
            esac
            cp "$_xml" "$_st/prefs/" 2>/dev/null || true
        done
    fi
    _out="$VD/backup/$_bn"
    if tar -czf "$_out.tmp" -C "$_st" . 2>/dev/null && mv -f "$_out.tmp" "$_out" 2>/dev/null; then
        # Keep newest 10 config backups
        _cnt=0
        for _old in $(ls -1t "$VD/backup"/veradroid-cfg-*.tar.gz 2>/dev/null); do
            _cnt=$((_cnt + 1))
            [ "$_cnt" -gt 10 ] && rm -f "$_old" 2>/dev/null || true
        done
        _kb=$(( ($(wc -c < "$_out" 2>/dev/null || echo 0) + 1023) / 1024 ))
        cfg_backup_list
        cfg_backup_write_result ok=1 op=save "file=$_bn" "size_kb=$_kb" "ts=$(date +%s)"
        t "cfgbackup: saved $_out (${_kb} KB)"
    else
        rm -f "$_out.tmp" 2>/dev/null || true
        cfg_backup_write_result ok=0 op=save "error=保存配置备份失败（检查存储空间）"
        t "cfgbackup: failed to write $_out"
    fi
    rm -rf "$_st" 2>/dev/null || true
}

cfg_backup_name_ok() {
    printf '%s\n' "$1" | grep -qE '^veradroid-cfg-[0-9]{8}-[0-9]{6}\.tar\.gz$'
}

cfg_backup_restore() {
    _bn=$1
    if ! cfg_backup_name_ok "$_bn" || [ ! -f "$VD/backup/$_bn" ]; then
        cfg_backup_write_result ok=0 op=restore "error=备份文件不存在或名称无效"
        return 1
    fi
    _st="/tmp/vd-cfg-restore.$$"
    rm -rf "$_st" && mkdir -p "$_st"
    if ! tar -xzf "$VD/backup/$_bn" -C "$_st" 2>/dev/null; then
        rm -rf "$_st"
        cfg_backup_write_result ok=0 op=restore "error=解压备份失败（文件已损坏）"
        return 1
    fi
    [ -f "$_st/settings.conf" ] && cp -f "$_st/settings.conf" "$SYS/settings.conf" 2>/dev/null || true
    [ -f "$_st/settings.apps" ] && cp -f "$_st/settings.apps" "$SYS/settings.apps" 2>/dev/null || true
    if [ -f "$_st/vd-saver" ]; then
        mkdir -p "$SYS/data/media/0/Screensaver" 2>/dev/null || true
        cp -f "$_st/vd-saver" "$SYS/data/media/0/Screensaver/.vd-saver" 2>/dev/null || true
        chmod 644 "$SYS/data/media/0/Screensaver/.vd-saver" 2>/dev/null || true
    fi
    _sp="$SYS/data/data/com.veradroid.home/shared_prefs"
    if [ -d "$_st/prefs" ] && [ -d "$_sp" ]; then
        _own=$(stat -c '%u:%g' "$_sp" 2>/dev/null || true)
        for _xml in "$_st/prefs"/*.xml; do
            [ -f "$_xml" ] || continue
            case "${_xml##*/}" in *token*|*lock*|*pin*|*/*) continue ;; esac
            cp -f "$_xml" "$_sp/${_xml##*/}" 2>/dev/null || true
            [ -n "$_own" ] && chown "$_own" "$_sp/${_xml##*/}" 2>/dev/null || true
            chmod 660 "$_sp/${_xml##*/}" 2>/dev/null || true
        done
    fi
    rm -rf "$_st" 2>/dev/null || true
    # Apply restored host settings immediately
    settings_load 2>/dev/null || true
    settings_publish 2>/dev/null || true
    type appprof_publish >/dev/null 2>&1 && appprof_publish
    epd_send ANIM "$KFB_ANIM_MODE" "$KFB_ANIM_DIR" "$KFB_ANIM_STEPS" "$KFB_ANIM_MIN" 2>/dev/null || true
    epd_send SET "$KFB_CONTRAST" "$KFB_DITHER" "$KFB_FLASH" "$KFB_INVERT" "$KFB_MODE" "$KFB_SETTLE" "${KFB_LIGHTF:-0}" "${KFB_DARKEN:-0}" 2>/dev/null || true
    epd_send HOLD "${KFB_HOLD:-70}" 2>/dev/null || true
    epd_send_scroll 2>/dev/null || true
    skia_opt_sync 2>/dev/null || true
    gestures_write 2>/dev/null || true
    status_write 2>/dev/null || true
    cfg_backup_write_result ok=1 op=restore "file=$_bn" "ts=$(date +%s)"
    t "cfgbackup: restored $_bn"
}

cfg_backup_delete() {
    _bn=$1
    if ! cfg_backup_name_ok "$_bn" || [ ! -f "$VD/backup/$_bn" ]; then
        cfg_backup_write_result ok=0 op=delete "error=备份文件不存在"
        return 1
    fi
    rm -f "$VD/backup/$_bn" 2>/dev/null || true
    cfg_backup_list
    cfg_backup_write_result ok=1 op=delete "file=$_bn" "ts=$(date +%s)"
    t "cfgbackup: deleted $_bn"
}

cfg_backup_cmd() {
    set -- $1
    case "$1" in
        save)    cfg_backup_save ;;
        list)    cfg_backup_list ;;
        restore) cfg_backup_restore "$2" ;;
        delete)  cfg_backup_delete "$2" ;;
        *)       cfg_backup_list ;;
    esac
}
