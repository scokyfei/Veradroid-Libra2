# SPDX-License-Identifier: GPL-3.0-or-later
# Privileged host request handler (`wa <32-hex-id>`) for VeraHome Web Admin & WifiActivity on Kobo Libra 2.

WA_PKG=com.veradroid.home
WA_OUT=$X/wa

wa_log() { t "$@" >&2; }
wa_uid() { awk -v p=$WA_PKG '$1 == p { print $2; exit }' "$SYS/data/system/packages.list" 2>/dev/null; }

wa_request() {
    n=$1
    case "$n" in ''|*[!0-9a-f]*) t "wa: bad id"; return 1 ;; esac
    [ ${#n} -eq 32 ] || { t "wa: bad id"; return 1; }
    u=$(wa_uid)
    case "$u" in ''|*[!0-9]*) t "wa: VeraHome uid unknown"; return 1 ;; esac
    # 两种写法都收：Android 里 /data/user/0 和 /data/data 都指向同一个地方，VeraHome 因版本而异
    f=; why=missing
    for cand in "$SYS/data/user/0/$WA_PKG/files/hostreq/$n.req" "$SYS/data/data/$WA_PKG/files/hostreq/$n.req"; do
        if [ -L "$cand" ]; then why="symlink"; continue; fi
        [ -f "$cand" ] || continue
        fu=$(stat -c %u "$cand" 2>/dev/null)
        if [ "$fu" != "$u" ]; then why="uid mismatch"; continue; fi
        f=$cand; break
    done
    if [ -z "$f" ]; then
        t "wa: request $n rejected ($why)"
        # 不静默丢弃：桌面 / 网页等 .out，写一条拒绝原因（编号已确认是 32 位十六进制）
        if mkdir -p "$WA_OUT" 2>/dev/null && chown 0:0 "$WA_OUT" 2>/dev/null && chmod 711 "$WA_OUT" 2>/dev/null; then
            printf 'error=rejected:%s\n' "$why" | wa_put "$n" "$u" 2>/dev/null || true
        fi
        return 1
    fi
    req=$(head -c 9000 "$f" 2>/dev/null)
    rm -f "$f"
    raw1=$(printf '%s\n' "$req" | sed -n 1p | tr -d '\r')
    l1=$(printf '%s\n' "$raw1" | tr -cd 'A-Za-z0-9 ._-' | cut -c1-160)
    l2=$(printf '%s\n' "$req" | sed -n 2p | tr -d '\r')
    verb=${l1%% *}; arg=
    [ "$verb" = "$l1" ] || arg=${l1#* }
    # 屏保文件名可能是中文 / 空格：saverdel 的 arg 不能用上面的 ASCII 过滤，只去掉控制字符；
    # 路径 / .. / 软链 / 扩展名由 saver.sh 的 saver_delete 严格校验（行首动词已经过 ASCII 过滤）。
    if [ "$verb" = saverdel ]; then
        arg=$(printf '%s\n' "$raw1" | sed -n 's/^saverdel //p' | tr -d '\000-\037\177' | cut -c1-200)
    fi
    mkdir -p "$WA_OUT" && chown 0:0 "$WA_OUT" && chmod 711 "$WA_OUT" || return 1
    # 只清理已完成的结果（*.out）；正在写的 *.tmp* 一个都不碰
    ls -t "$WA_OUT"/*.out 2>/dev/null | tail -n +13 | while read -r o; do
        b=${o##*/}
        case "${b%.out}" in ''|*[!0-9a-f]*) ;; *) [ "${b%.out}.out" = "$b" ] && rm -f "$WA_OUT/$b" ;; esac
    done
    ( ( exec 3>&- 3<&- 2>&1; wa_do "$n" "$u" "$verb" "$arg" "$l2" ) </dev/null & )
}

# 原子写 $X/ctl/apkinst.status（不依赖外部 progress.sh / vp_kvw，$W 临时文件防并发覆盖）
wa_apkinst_status() { # state name [key=val ...]
    _as_s=$1; _as_n=$2; shift 2
    [ -n "${X:-}" ] && [ -d "$X/ctl" ] || return 0
    _as_t=$(mktemp "$W/apkinst.status.XXXXXX") || return 0
    {
        printf 'state=%s\nname=%s\n' "$_as_s" "$_as_n"
        for _as_kv in "$@"; do
            printf '%s\n' "$_as_kv" | tr '\r\n' '  '
            printf '\n'
        done
        printf 'time=%s\n' "$(date +%s)"
    } > "$_as_t" 2>/dev/null &&
        kfb_replace_file "$_as_t" "$X/ctl/apkinst.status" 0644 ||
        rm -f "$_as_t" 2>/dev/null
    return 0
}

wa_put() {
    o=$WA_OUT/$1
    head -c 4194304 > "$o.tmp" && chown "$2" "$o.tmp" && chmod 400 "$o.tmp" && mv -f "$o.tmp" "$o.out" || rm -f "$o.tmp"
}

wa_do() {
    n=$1; u=$2; verb=$3; arg=$4; data=$5
    case "$verb" in
    sysinfo)       wa_sysinfo | wa_put "$n" "$u" ;;
    du)            wa_du | wa_put "$n" "$u" ;;
    logtail)       wa_logtail "$arg" | wa_put "$n" "$u" ;;
    shot)          wa_shot "$n" "$u" ;;
    sshstate)      wa_sshstate | wa_put "$n" "$u" ;;
    storage)       { echo "ok=1"; type st_info >/dev/null 2>&1 && st_info; } | wa_put "$n" "$u" ;;
    storageresize) case "$arg" in ''|*[!0-9]*) echo "error=nan" ;; *) type st_request >/dev/null 2>&1 && st_request "$arg" || echo "error=notool" ;; esac | wa_put "$n" "$u" ;;
    storageauto)   case "$arg" in 0|1) type st_cmd >/dev/null 2>&1 && st_cmd auto "$arg" >/dev/null 2>&1; echo "ok=1"; type st_info >/dev/null 2>&1 && st_info ;; *) echo "error=bad value" ;; esac | wa_put "$n" "$u" ;;
    wifipsk)       wa_wifipsk "$arg" "$data" | wa_put "$n" "$u" ;;
    saverdel)      { case "$arg" in '') echo "error=name" ;; *) type saver_delete >/dev/null 2>&1 && saver_delete "$arg" || echo "error=unknown" ;; esac; } | wa_put "$n" "$u" ;;
    libput)        wa_libput "$arg" "$u" "$data" | wa_put "$n" "$u" ;;
    diagget)       wa_diagget "$n" "$u" ;;
    adbstart)      echo "adb.error=noipv6" | wa_put "$n" "$u" ;;
    adbstop|adbstate) echo "ok=1" | wa_put "$n" "$u" ;;
    *)             wa_log "wa: unsupported request '$verb'"; echo "error=unsupported" | wa_put "$n" "$u" ;;
    esac
}

wa_clean() { tr -cd 'A-Za-z0-9 ._:/()+,=@#%-' | cut -c1-"${1:-120}"; }
wa_df() {
    [ -e "$2" ] || return 0
    l=$(df -kP "$2" 2>/dev/null | tail -1)
    [ -n "$l" ] || l=$(df -k "$2" 2>/dev/null | tail -1)
    set -- "$1" $l
    [ $# -ge 5 ] && echo "df.$1=$3 $4 $5"
}

wa_sysinfo() {
    echo "ok=1"
    echo "kobo=1"
    echo "model=Kobo Libra 2 (N418)"
    echo "firmware=$(kobo_firmware 2>/dev/null | wa_clean 80)"
    echo "vdversion=$(cat "$VD/VERSION" 2>/dev/null | wa_clean 32)"
    echo "kernel=$(uname -r | wa_clean 60)"
    up=$(cut -d' ' -f1 /proc/uptime); up=${up%%.*}
    echo "uptime=$up"
    p=$(cat "$W/pid" 2>/dev/null)
    if [ -n "$p" ] && [ -r "/proc/$p/stat" ]; then
        st=$(awk '{ print int($22 / 100) }' "/proc/$p/stat" 2>/dev/null)
        [ -n "$st" ] && echo "androidup=$((up - st))"
    fi
    echo "mode=$(cat "$W/mode" 2>/dev/null | wa_clean 12)"
    [ -f "$W/frozen" ] && echo "frozen=1" || echo "frozen=0"
    [ -f "$W/fw/paused" ] && echo "fwpaused=1" || echo "fwpaused=0"
    echo "autoupdate=0"
    echo "autoupdaterun=0"
    wa_df kindle /mnt/onboard
    wa_df android "$SYS"
    wa_df root /
    [ -f "$SYSTEM_IMG" ] && echo "sysimg=$(stat -c %s "$SYSTEM_IMG" 2>/dev/null)"
    type st_info >/dev/null 2>&1 && st_info
    [ -f "$W/wa.du" ] && cat "$W/wa.du"
    cat /proc/[0-9]*/status 2>/dev/null | awk '
        function out() { if (n ~ /^(veradroid-.*|pivot_init|dropbear|luajit|nickel|sickel|hindenburg|wpa_supplicant|vdloopdio|umtprd|vdbtkeys|bluetoothd|bluealsa|rtk_hciattach)$/ && p != "") {
                             gsub(/[^A-Za-z0-9._-]/, "", n); printf "hp=%s|%s|%s|%d\n", p, substr(n, 1, 24), st, r } }
        /^Name:/ { out(); n = $2; st = "?"; r = 0; p = "" }
        /^State:/ { st = $2 } /^Pid:/ { p = $2 } /^VmRSS:/ { r = $2 }
        END { out() }'
    for k in cmd watchdog sleep; do
        p=$(cat "$W/$k.pid" 2>/dev/null)
        [ -n "$p" ] && [ -r "/proc/$p/status" ] || continue
        s=$(sed -n 's/^State:[[:space:]]*\([A-Z]\).*/\1/p' "/proc/$p/status" 2>/dev/null)
        r=$(sed -n 's/^VmRSS:[[:space:]]*\([0-9]*\).*/\1/p' "/proc/$p/status" 2>/dev/null)
        echo "hs=$p|$k|${s:-?}|${r:-0}"
    done
    wa_sshstate
}

wa_dusum() { du -sk "$@" 2>/dev/null | awk '{ s += $1 } END { print s + 0 }'; }
wa_du() {
    # PID 唯一的临时名：同时来的两次 du（状态页 + 存储页）以前共用一个 tmp，先完成的把后一个的中间文件改名走
    _du_p=$$; [ -r /proc/self/stat ] && read -r _du_p _ < /proc/self/stat 2>/dev/null || true
    _du_t="$W/wa.du.tmp.$_du_p"
    {
        echo "du.system=$(wa_dusum "$R/system")"
        echo "du.apps=$(wa_dusum "$SYS/data/app" "$SYS/data/app-lib" "$SYS/data/dalvik-cache")"
        echo "du.appdata=$(wa_dusum "$SYS/data/data")"
        m=0
        for d in "$SYS"/data/media/0/* "$SYS"/data/media/0/.[!.]*; do
            [ -e "$d" ] || continue
            case "${d##*/}" in KindleLibrary|KindleFonts|KoboBooks|KoboFonts) continue ;; esac
            m=$((m + $(wa_dusum "$d")))
        done
        echo "du.media=$m"
        echo "du.program=$(wa_dusum "$VD")"
        echo "du.kindledocs=$(wa_dusum "$DOCS_DIR")"
        echo "du.time=$(date +%s)"
    } > "$_du_t" && mv -f "$_du_t" "$W/wa.du" || rm -f "$_du_t" 2>/dev/null
    echo "ok=1"; cat "$W/wa.du"
}

wa_logtail() {
    nl=${1%% *}; w=main
    [ "$nl" = "$1" ] || w=${1#* }
    case "$nl" in ''|*[!0-9]*) nl=200 ;; esac
    [ "$nl" -ge 1 ] && [ "$nl" -le 2000 ] || nl=200
    case "$w" in
        main)        lf=$LOG ;;
        localupdate|update) lf=$VD/logs/localupdate.log ;;
        fsck)        lf=$VD/logs/fsck.log ;;
        resize)      lf=$VD/logs/resize.log ;;
        usb)         lf=$W/umtprd.log ;;
        epd)         lf=$W/epd.log ;;
        stop)        [ -s /tmp/veradroid-stop.log ] && lf=/tmp/veradroid-stop.log || lf=$VD/logs/last-stop.log ;;
        bt)
            {
                for _bf in "$W/bt.log" "$W/bt-hci.log" "$W/bluetoothd.log" "$W/bluealsa.log" "$W/bt-audio.log"; do
                    [ -s "$_bf" ] || continue
                    echo "=== ${_bf##*/} ==="
                    tail -n "$nl" "$_bf" 2>/dev/null
                done
            } | tr -d '\000' | tail -c 524288
            return 0 ;;
        *)           lf=$LOG ;;
    esac
    [ -f "$lf" ] && [ ! -L "$lf" ] || { echo "(暂无日志)"; return; }
    tail -n "$nl" "$lf" 2>/dev/null | tr -d '\000' | tail -c 524288
}

wa_diagget() {
    o=$WA_OUT/$1
    df=$(sed -n 's/^path=//p' "$X/ctl/diag.export" 2>/dev/null)
    case "$df" in
        /mnt/onboard/veradroid-diag-*.tar.gz) ;;
        *) df=$(ls -1t /mnt/onboard/veradroid-diag-*.tar.gz 2>/dev/null | head -1) ;;
    esac
    if [ -n "$df" ] && [ -f "$df" ] && [ ! -L "$df" ]; then
        head -c 4194304 "$df" > "$o.tmp" && chown "$2" "$o.tmp" && chmod 400 "$o.tmp" && mv -f "$o.tmp" "$o.out" || rm -f "$o.tmp"
    else
        echo "error=notfound" | wa_put "$1" "$2"
    fi
}

wa_shot() {
    o=$WA_OUT/$1
    fbd=/sys/class/graphics/fb0
    bpp=$(cat "$fbd/bits_per_pixel" 2>/dev/null)
    stride=$(cat "$fbd/stride" 2>/dev/null)
    pany=$(cut -d, -f2 "$fbd/pan" 2>/dev/null)
    xres=1264; yres=1680
    if [ "$bpp" = 8 ] && [ -n "$stride" ] && [ "$xres" -le "$stride" ] 2>/dev/null; then
        { echo "fb $xres $yres $stride"; dd if=/dev/fb0 bs="$stride" skip="${pany:-0}" count="$yres" 2>/dev/null; } > "$o.tmp"
    else
        epd_send SHOT "$o.tmp"
        i=0; while [ ! -s "$o.tmp" ] && [ $i -lt 20 ]; do usleep 100000; i=$((i + 1)); done
    fi
    if [ -s "$o.tmp" ]; then chown "$2" "$o.tmp" && chmod 400 "$o.tmp" && mv -f "$o.tmp" "$o.out"
    else rm -f "$o.tmp"; echo "error=screenshot failed" | wa_put "$1" "$2"; fi
}

wa_sshstate() {
    echo "ok=1"
    echo "ssh.kobo=1"
    dp=$(pidof dropbear 2>/dev/null | awk '{print $1}')
    if [ -n "$dp" ]; then
        echo "ssh.running=1"
        echo "ssh.port=2222"
    else
        echo "ssh.running=0"
    fi
    echo "ssh.script=1"
    echo "ssh.ip=$(kobo_wifi_ip)"
}

# Store Wi-Fi hex SSID + hex PSK securely in root-only $W/wifi.psk for immediate wificonnect
wa_wifipsk() {
    hn=$1; hp=$2
    case "$hn" in ''|*[!0-9a-f]*) echo "ok=0"; echo "error=bad_ssid"; return 0 ;; esac
    case "$hp" in ''|*[!0-9a-f]*) echo "ok=0"; echo "error=bad_psk"; return 0 ;; esac
    ( umask 077; printf '%s %s\n' "$hn" "$hp" > "$W/wifi.psk.tmp" && mv -f "$W/wifi.psk.tmp" "$W/wifi.psk" )
    echo "ok=1"
}

wa_libput() {
    id=$1; lu=$2; name=$(printf '%s' "$3" | tr -d '\000-\037\177' | head -c 200)
    case "$id" in ''|*[!0-9a-f]*) echo "error=badid"; return 0 ;; esac
    src=$SYS/data/data/$WA_PKG/files/libput/$id.part
    if [ ! -f "$src" ] || [ -L "$src" ] || [ "$(stat -c %u "$src" 2>/dev/null)" != "$lu" ]; then
        echo "error=source"; return 0
    fi
    case "$name" in ''|.*|*/*) rm -f "$src"; echo "error=name"; return 0 ;; esac
    mkdir -p "$DOCS_DIR" 2>/dev/null || true
    final=$name; base=${name%.*}; ext=; [ "$base" != "$name" ] && ext=.${name##*.}; k=2
    while [ -e "$DOCS_DIR/$final" ] && [ $k -le 99 ]; do
        final="$base ($k)$ext"; k=$((k + 1))
    done
    if [ -e "$DOCS_DIR/$final" ]; then
        rm -f "$src"
        echo "error=exists"
        return 0
    fi
    sz=$(stat -c %s "$src" 2>/dev/null)
    if cp "$src" "$DOCS_DIR/$final" 2>/dev/null; then
        rm -f "$src"
        echo "ok=1"; echo "name=$final"; echo "size=${sz:-0}"
    else
        rm -f "$src"
        echo "error=write"
    fi
}
