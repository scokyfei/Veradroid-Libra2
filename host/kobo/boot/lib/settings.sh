# SPDX-License-Identifier: GPL-3.0-or-later
# Settings management for VeraDroid on Kobo Libra 2.

settings_defaults() {
    ZRAM_MB=256
    SLIM=1
    APP_SLIM=auto          # 应用瘦身（appslim.sh / appslim.conf）：auto = 按每个应用的选择；0/off = 全部恢复原样
    SYSTEM_APP=home
    ANDROID_DNS="223.5.5.5 223.6.6.6"
    KFB_CONTRAST=1.3
    KFB_DITHER=0
    KFB_FLASH=6
    KFB_INVERT=0
    KFB_LIGHTF=0
    KFB_DARKEN=0
    KFB_SETTLE=50
    KFB_MODE=0
    KFB_HOLD=70
    KFB_ANIM_MODE=0
    KFB_ANIM_DIR=2
    KFB_ANIM_STEPS=8
    KFB_ANIM_MIN=45
    KFB_ROTATE=0
    KFB_AUTO_ROTATE=0
    PAGE_KEYS_MAP=volume
    PAGE_KEYS_SWAP=0
    G_TL=none; G_TR=none; G_BL=kindle; G_BR=none
    BOOST_MS=400
    BOOST_KHZ=0
    KFB_SCROLLDELAY=500
    KFB_SCROLLSTYLE=1
    KFB_SCROLLWFM=a2
    FAST_DRAG=1
    KFB_EPD_NICE=-8
    BG_NICE=10
    INPUT_RT=5
    KFB_GESTURES=1
    KFB_EDGE_BACK=1
    G_EDGE_BACK=1
    G_EDGE_PANEL=1
    G_EDGE_LIGHT=1
    G_EDGE_LIGHT_SWAP=0
    G_TWO_TAP=1
    G_TWO_LONG=1
    G_TWO_BACK=1
    G_TWO_SLIDE=1
    G_EDGE_SENS=1
    G_EDGE_THIRDS=0
    G_EB_L=appopt; G_EB_M=home; G_EB_R=back
    G_EB_HOLD=switch; G_EB_HOLD_MS=500
    G_BACK_EXCLUDE=com.tencent.weread.eink
    DNS_MODE=auto
    G_WINDOW=60
    G_TWO_TAP_ACT=clear
    G_TWO_LONG_ACT=invert
    SLEEP_TIMEOUT=600
    STORAGE_AUTO=1
    KFB_HWC=1
    KFB_ONEPAGE=1
    KFB_RGB565=1
    KFB_HZ=20
    KFB_DIM=off
    KFB_IMG=0
    KFB_SMOOTH=0
    KFB_PACE=1
    KFB_CLEAN=0
    KFB_REAGL_MIN=35
    KFB_SCROLLDU=0
    KFB_GCN=0
    KFB_NEWWIN=0
    KFB_ECLIPSE=1
    KFB_DARKCRUSH=36
    KFB_HEAVY_FLASH=1
    KFB_IMG_DITHER=1
    KFB_SKIA_OPT=1
    KFB_FONT_GAMMA=2
    KFB_SAVER_TRANS=0      # 透明息屏：1 = 带透明通道的自定义 PNG 叠加在当前画面上，不清屏；0 = 先清白底再画（默认）
    IDLE_CAP_MS=10000
    IDLE_CAP_KHZ=792000
    FL_TIMEOUT=0
    HALL_COVER=1
    KEY_NEXT_LONG=clear
    KEY_PREV_LONG=back
    KEY_LONG_MS=500
    KEY_SEND_ON_PRESS=1
    POWER_SHORT=power
    POWER_LONG=none
    POWER_LONG_MS=1500
    USB_MTP=0
    BT_BRIDGE=auto
    VD_AUDIO=auto
    BT_PT_MAP=volume
    BT_PT_SWAP=0
    WIFI_PS=auto
    APP_COMPILE=auto
    WEREAD_FONT_LOAD=off
    COMPILE_RUNNING=auto
    TIME_12_24=auto
    GESTURE_HINT=all
    SYSTEM_FONT=
}

lowmem_ram() { _mt=$(awk '/^MemTotal:/{print $2}' /proc/meminfo); [ -n "$_mt" ] && [ "$_mt" -lt 700000 ]; }
lowmem() { lowmem_ram; }
model_sub() { echo libra2; }

smooth_apply() {
    case "$KFB_SMOOTH" in
        1) KFB_PACE=1; KFB_HOLD=0;  KFB_CLEAN=500; KFB_REAGL_MIN=85; KFB_MODE=0 ;;                 # 流畅优先：马上快刷（DU），跟着面板走，停下来再补一遍灰度
        2) KFB_PACE=1; KFB_HOLD=70; KFB_CLEAN=0;   KFB_REAGL_MIN=35; KFB_MODE=0 ;;                 # 均衡：按钮高亮和整页合成一次刷新；变化超过 35% 直接用 REAGL
        3) KFB_PACE=1; KFB_HOLD=70; KFB_CLEAN=0;   KFB_REAGL_MIN=35; KFB_MODE=3; KFB_SETTLE=120 ;; # 画质优先：驱动自动选波形（整页 REAGL / 灰度 GC16），防碰撞合并中间帧
        *) KFB_SMOOTH=0 ;;
    esac
}

settings_conf_lock() {
    _scl_me=
    pid_lock_acquire "$W/settings.conf.lock" 100 20 || return 1
    _scl_me=$_pl_me
}

settings_conf_unlock() {
    [ -n "${_scl_me:-}" ] || return 0
    pid_lock_release "$W/settings.conf.lock" "$_scl_me" allow-empty 2>/dev/null || true
    _scl_me=
}

settings_conf_set() {
    _scs_k=$1; _scs_v=$2
    settings_conf_lock || return 1
    touch "$SYS/settings.conf" 2>/dev/null || { settings_conf_unlock; return 1; }
    _scs_tmp="$SYS/settings.conf.tmp.$$.$(cut -d' ' -f1 /proc/uptime 2>/dev/null | tr -d '.')"
    _scs_ok=1
    if [ -s "$SYS/settings.conf" ]; then
        grep -v "^${_scs_k}=" "$SYS/settings.conf" > "$_scs_tmp" 2>/dev/null
        _g=$?
        [ "$_g" -le 1 ] && [ -f "$_scs_tmp" ] || _scs_ok=0
    else
        : > "$_scs_tmp" 2>/dev/null || _scs_ok=0
    fi
    if [ "$_scs_ok" = 1 ] && [ "$_scs_v" != default ] && [ -n "$_scs_v" ]; then
        if [ "$_scs_k" = SYSTEM_FONT ]; then
            printf "SYSTEM_FONT='%s'\n" "$_scs_v" >> "$_scs_tmp" 2>/dev/null || _scs_ok=0
        else
            printf '%s=%s\n' "$_scs_k" "$_scs_v" >> "$_scs_tmp" 2>/dev/null || _scs_ok=0
        fi
    fi
    if [ "$_scs_ok" = 1 ] && [ -f "$_scs_tmp" ]; then
        mv -f "$_scs_tmp" "$SYS/settings.conf" 2>/dev/null || { rm -f "$_scs_tmp" 2>/dev/null; _scs_ok=0; }
    else
        rm -f "$_scs_tmp" 2>/dev/null || true
    fi
    settings_conf_unlock
    [ "$_scs_ok" = 1 ]
}

# Accept the assignment format used by settings_conf_set, including quoted fonts
# and older quoted DNS lists. Never interpret the file as shell code.
settings_parse_line() {
    case "$1" in *=*) ;; *) return 1 ;; esac
    k=${1%%=*}
    v=${1#*=}
    case "$k" in [A-Z]*) ;; *) return 1 ;; esac
    case "$k" in *[!A-Z0-9_]*) return 1 ;; esac
    case "$k" in
        WEREAD_FONT_LOAD) case "$v" in off|background|full) ;; *) return 1 ;; esac ;;
        KFB_SAVER_TRANS) case "$v" in 0|1) ;; *) return 1 ;; esac ;;
        HALL_COVER) case "$v" in 0|1) ;; *) return 1 ;; esac ;;
        POWER_SHORT) case "$v" in power|frontlight|clear|home|panel|none) ;; *) return 1 ;; esac ;;
        POWER_LONG) case "$v" in none|poweroff|reboot|kindle|sleep|frontlight|clear|screenshot) ;; *) return 1 ;; esac ;;
        POWER_LONG_MS) case "$v" in ''|*[!0-9]*) return 1 ;; esac ;;
        APP_SLIM) case "$v" in auto|0|off|1|on) ;; *) return 1 ;; esac ;;
        SYSTEM_FONT|ANDROID_DNS)
            if [ "$2" = file ]; then
                case "$v" in
                    "'"*"'") v=${v#\'}; v=${v%\'} ;;
                    '"'*'"') v=${v#\"}; v=${v%\"} ;;
                esac
            fi
            case "$v" in *[[:cntrl:]]*|*[\'\"\$\`\\\;\&\|\<\>\(\)\{\}\[\]\*\?\!\~\#]*) return 1 ;; esac
            if [ "$k" = ANDROID_DNS ]; then
                case "$v" in *[!0-9A-Fa-f.:\ ]*) return 1 ;; esac
            fi ;;
        *) case "$v" in *[!0-9A-Za-z._,+-]*) return 1 ;; esac ;;
    esac
}

settings_read() {
    local k v line
    [ -f "$1" ] && [ ! -L "$1" ] || return 0
    while IFS= read -r line || [ -n "$line" ]; do
        settings_parse_line "$line" file || continue
        # Limit assignments to configuration variables (e.g. never PATH or SYS).
        case "$k" in
        ANDROID_DNS|APP_COMPILE|APP_SLIM|BG_NICE|BOOST_KHZ|BOOST_MS|BOOT_TRACE|BT_BRIDGE|BT_PT_MAP|BT_PT_SWAP|\
        CACHE_DEDUP_S|CACHE_DEDUP_PRESSURE_S|CACHE_DEDUP_FREE_KB|CACHE_DEDUP_AVAIL_KB|CACHE_DEDUP_QUIET_S|\
        COMPILE_BATT_MIN|COMPILE_CHARGING_ONLY|COMPILE_RUNNING|CPU_CORE|CPU_CORES|\
        DALVIK_GCTYPE|DEX2OAT_THREADS|DEX2OAT_XMS|DEX2OAT_XMX|DNS_MODE|FAST_DRAG|FL_COLD|FL_MAX|\
        FL_TIMEOUT|FL_WARM|GESTURE_HINT|G_BACK_EXCLUDE|G_BL|G_BR|G_EB_HOLD|G_EB_HOLD_MS|G_EB_L|G_EB_M|\
        G_EB_R|G_EDGE_BACK|G_EDGE_LIGHT|G_EDGE_LIGHT_SWAP|G_EDGE_PANEL|G_EDGE_SENS|G_EDGE_THIRDS|G_TL|\
        G_TR|G_TWO_BACK|G_TWO_LONG|G_TWO_LONG_ACT|G_TWO_SLIDE|G_TWO_TAP|G_TWO_TAP_ACT|G_WINDOW|\
        HALL_COVER|HEAP_GROWTH|HEAP_MAXFREE|HEAP_MINFREE|HEAP_SIZE|HEAP_START|HEAP_TARGET_UTIL|IDLE_CAP_KHZ|\
        IDLE_CAP_MS|INPUT_RT|JANKREC|KEY_LONG_MS|KEY_NEXT_LONG|KEY_PREV_LONG|KEY_SEND_ON_PRESS|KFB_ANIM_DIR|KFB_ANIM_MIN|\
        KFB_ANIM_MODE|KFB_ANIM_STEPS|KFB_AUTO_ROTATE|KFB_BOOT_TIMEOUT|KFB_CLEAN|KFB_CONTRAST|\
        KFB_DARKCRUSH|KFB_DARKEN|KFB_DIM|KFB_DITHER|KFB_ECLIPSE|KFB_EDGE_BACK|KFB_EPD_NICE|KFB_FLASH|\
        KFB_FLIPINPUT|KFB_FONT_GAMMA|KFB_GCN|KFB_GESTURES|KFB_HEAVY_FLASH|KFB_HOLD|KFB_HWC|KFB_HZ|\
        KFB_IMG|KFB_IMG_DITHER|KFB_INVERT|KFB_LIGHTF|KFB_MAXDEFER|KFB_MODE|KFB_MONO|KFB_NEWWIN|\
        KFB_ONEPAGE|KFB_PACE|KFB_REAGL_MIN|KFB_RGB565|KFB_ROTATE|KFB_SCROLLDELAY|KFB_SCROLLDU|\
        KFB_SCROLLSTYLE|KFB_SCROLLWFM|KFB_SETTLE|KFB_SETTLE2|KFB_SKIA_OPT|KFB_SMOOTH|KFB_TOUCH_RAW|\
        KFB_SAVER_TRANS|KFB_Y8|LCD_DENSITY|LOGD_SIZE|LOOP_READAHEAD_KB|MAX_STARTING_BG|MODEL_ID|PAGE_KEYS|PAGE_KEYS_MAP|\
        PAGE_KEYS_SWAP|POWER_LONG|POWER_LONG_MS|POWER_SHORT|PROC_LIMIT|RAM_MB|READAHEAD_KB|SLEEP_TIMEOUT|SLIM|SOC|SQUEEZE_MB|STORAGE_AUTO|\
        SWAPFILE_MB|SYSTEM_APP|SYSTEM_FONT|TIME_12_24|TOUCH_EDGE_PX|TOUCH_SWAP_XY|USE_EPD|\
        VD_AUDIO|VD_UPDATE_BACKUP|VM_DIRTY_BG_RATIO|VM_DIRTY_EXPIRE_CS|VM_DIRTY_RATIO|VM_DIRTY_WRITEBACK_CS|VM_MIN_FREE_KB|VM_SWAPPINESS|\
        VM_VFS_CACHE_PRESSURE|\
        WEREAD_FONT_LOAD|WEREAD_GCTYPE|WEREAD_HEAP_GROWTH|WEREAD_HEAP_MAXFREE|WEREAD_HEAP_MINFREE|WIFI_PS|ZRAM_MB) export "$k=$v" ;;
        esac
    done < "$1"
}

settings_load() {
    settings_defaults
    MODEL_SUB=libra2
    [ -f "$VD/models/libra2.conf" ] && . "$VD/models/libra2.conf"
    settings_read "$SYS/settings.conf"
    [ -f "$VD/settings.test" ] && . "$VD/settings.test"
    for k in KFB_CONTRAST KFB_DITHER KFB_FLASH KFB_INVERT KFB_LIGHTF KFB_DARKEN KFB_MODE KFB_SETTLE KFB_HOLD KFB_SMOOTH KFB_PACE KFB_CLEAN KFB_REAGL_MIN KFB_SCROLLDU KFB_IMG KFB_ANIM_MODE KFB_ANIM_DIR KFB_ANIM_STEPS KFB_ANIM_MIN KFB_GCN KFB_NEWWIN KFB_ECLIPSE KFB_DARKCRUSH KFB_HEAVY_FLASH KFB_IMG_DITHER KFB_SCROLLWFM; do
        eval "GLOB_$k=\$$k"
    done
    # Save pre-smooth values so per-app overrides of KFB_MODE/KFB_SMOOTH never inherit unrelated global smooth parameters
    for k in KFB_PACE KFB_CLEAN KFB_REAGL_MIN KFB_HOLD KFB_MODE KFB_SETTLE; do
        eval "_PRE_$k=\$$k"
    done
    smooth_apply
    if [ -f "$SYS/settings.app" ] && [ ! -L "$SYS/settings.app" ]; then
        _app_has_sm=0; _app_has_mode=0
        grep -q '^KFB_SMOOTH=' "$SYS/settings.app" 2>/dev/null && _app_has_sm=1
        grep -q '^KFB_MODE=' "$SYS/settings.app" 2>/dev/null && _app_has_mode=1
        if [ "$_app_has_sm" = 1 ] || [ "$_app_has_mode" = 1 ]; then
            for k in KFB_PACE KFB_CLEAN KFB_REAGL_MIN KFB_HOLD KFB_MODE KFB_SETTLE; do
                eval "$k=\$_PRE_$k"
            done
        fi
        settings_read "$SYS/settings.app"
        if [ "$_app_has_sm" = 1 ]; then
            smooth_apply
            settings_read "$SYS/settings.app"
        fi
    fi
    # Ignore legacy MTP settings on disk. Only a live session can enable MTP here.
    if type usb_mtp_running >/dev/null 2>&1 && usb_mtp_running; then
        USB_MTP=1
    else
        USB_MTP=0
    fi
}

settings_publish() {
    # 只有字体文件和改过的 fonts.xml 都真的绑上了，才告诉桌面 SYSTEM_FONT_LIVE；
    # 否则桌面会以为其他应用已经用上新字体，实际上宿主仍是 stock fonts。
    _sf_live=
    if [ -f "$W/sysfont/mounted" ]; then _sf_live=$(cat "$W/sysfont/android" 2>/dev/null); fi
    _sptmp=$(mktemp "$W/settings.XXXXXX") || return 1
    { for k in KFB_CONTRAST KFB_DITHER KFB_FLASH KFB_INVERT KFB_LIGHTF KFB_DARKEN KFB_MODE KFB_SETTLE KFB_HOLD KFB_ANIM_MODE KFB_ANIM_DIR KFB_ANIM_STEPS KFB_ANIM_MIN KFB_IMG KFB_SMOOTH KFB_REAGL_MIN KFB_SCROLLDU KFB_GCN KFB_NEWWIN KFB_ECLIPSE KFB_DARKCRUSH KFB_HEAVY_FLASH KFB_IMG_DITHER KFB_SKIA_OPT KFB_FONT_GAMMA KFB_SAVER_TRANS IDLE_CAP_MS IDLE_CAP_KHZ FL_TIMEOUT HALL_COVER KFB_GESTURES KFB_ROTATE KFB_AUTO_ROTATE PAGE_KEYS_MAP PAGE_KEYS_SWAP KEY_NEXT_LONG KEY_PREV_LONG KEY_LONG_MS KEY_SEND_ON_PRESS POWER_SHORT POWER_LONG POWER_LONG_MS DNS_MODE G_TL G_TR G_BL G_BR G_EDGE_BACK G_EDGE_PANEL G_EDGE_LIGHT G_EDGE_LIGHT_SWAP G_EDGE_THIRDS G_EB_L G_EB_M G_EB_R G_EB_HOLD G_EB_HOLD_MS G_TWO_TAP G_TWO_LONG G_TWO_BACK G_TWO_SLIDE G_EDGE_SENS G_BACK_EXCLUDE G_TWO_TAP_ACT G_TWO_LONG_ACT STORAGE_AUTO WIFI_PS APP_COMPILE WEREAD_FONT_LOAD TIME_12_24 GESTURE_HINT BOOST_MS BOOST_KHZ KFB_SCROLLDELAY KFB_SCROLLSTYLE KFB_SCROLLWFM FAST_DRAG; do
          eval "echo $k=\${GLOB_$k:-\$$k}"
      done
      if type usb_mtp_running >/dev/null 2>&1 && usb_mtp_running; then
          echo USB_MTP=1
      else
          echo USB_MTP=0
      fi; } > "$_sptmp" \
        && printf 'SYSTEM_FONT=%s\nSYSTEM_FONT_LIVE=%s\n' "$SYSTEM_FONT" "$_sf_live" >> "$_sptmp" \
        && kfb_replace_file "$_sptmp" "$X/settings" 0644 \
        || rm -f "$_sptmp" 2>/dev/null
    return 0
}

settings_apply() {
    local line k v mtp_request= hall_node hall_on su vh_uid= sfile_ok sn _su
    # 注入 UPTIME_FILE（macOS 测试/调试）：Kobo 上 /proc/uptime 永远存在，read 是内建，不 fork cut。
    # 文件缺失/不可读时静默退回 0；2>/dev/null 必须写在 < 前面，否则 shell 的打开失败信息会先于重定向输出。
    _su=
    read -r _su _ 2>/dev/null < "${UPTIME_FILE:-/proc/uptime}" || true
    # Zero-fork: /proc/uptime is "<seconds>.<centiseconds>"; drop the decimal
    # point with parameter expansion (BusyBox sh: no external printf/tr fork).
    case $_su in *.*) _su=${_su%%.*}${_su#*.} ;; esac
    case "$_su" in ''|*[!0-9]*) _su=0 ;; esac
    sfile=$W/settings.apply.$$.$_su
    mv -f "$X/ctl/settings.new" "$sfile" 2>/dev/null || return 0
    # Only root or VeraHome may change settings. The request is moved into root-owned
    # $W first, then checked there, so a swapped ctl/settings.new cannot race the test.
    su=
    sn=
    sfile_ok=0
    if [ -f "$sfile" ] && [ ! -L "$sfile" ]; then
        sfile_ok=1
        su=$(stat -c '%u' "$sfile" 2>/dev/null)
        sn=$(stat -c '%h' "$sfile" 2>/dev/null)
    fi
    if [ -f "$W/verahome.uid" ] && [ ! -L "$W/verahome.uid" ]; then
        vh_uid=$(head -n 1 "$W/verahome.uid" 2>/dev/null)
        case "$vh_uid" in ''|*[!0-9]*) vh_uid= ;; esac
    fi
    if [ -z "$vh_uid" ] && type verahome_uid >/dev/null 2>&1; then
        vh_uid=$(verahome_uid 2>/dev/null)
        case "$vh_uid" in ''|*[!0-9]*) vh_uid= ;; esac
    fi
    if [ "$sfile_ok" != 1 ] || [ "$sn" != 1 ] ||
        { [ "$su" != 0 ] && { [ -z "$vh_uid" ] || [ "$su" != "$vh_uid" ]; }; }; then
        t "settings: rejected untrusted settings.new (uid=${su:-?})"
        rm -f "$sfile"
        return 1
    fi
    dns_changed=0
    tf_changed=0
    mode_changed=0
    smooth_in_batch=0
    appprof_key_changed=0
    while IFS= read -r line || [ -n "$line" ]; do
        settings_parse_line "$line" update || continue
        case "$k" in
            USB_MTP)
                case "$v" in 0|1) mtp_request=$v ;; esac ;;
            KFB_CONTRAST|KFB_DITHER|KFB_FLASH|KFB_INVERT|KFB_LIGHTF|KFB_DARKEN|KFB_MODE|KFB_SETTLE|KFB_HOLD|KFB_ANIM_MODE|KFB_ANIM_DIR|KFB_ANIM_STEPS|KFB_ANIM_MIN|KFB_IMG|KFB_SMOOTH|KFB_REAGL_MIN|KFB_SCROLLDU|KFB_GCN|KFB_NEWWIN|KFB_ECLIPSE|KFB_DARKCRUSH|KFB_HEAVY_FLASH|KFB_IMG_DITHER|KFB_SKIA_OPT|KFB_FONT_GAMMA|KFB_SAVER_TRANS|IDLE_CAP_MS|IDLE_CAP_KHZ|FL_TIMEOUT|HALL_COVER|KFB_GESTURES|KFB_ROTATE|KFB_AUTO_ROTATE|PAGE_KEYS_MAP|PAGE_KEYS_SWAP|KEY_NEXT_LONG|KEY_PREV_LONG|KEY_LONG_MS|KEY_SEND_ON_PRESS|POWER_SHORT|POWER_LONG|POWER_LONG_MS|DNS_MODE|G_TL|G_TR|G_BL|G_BR|G_EDGE_BACK|G_EDGE_PANEL|G_EDGE_LIGHT|G_EDGE_LIGHT_SWAP|G_EDGE_THIRDS|G_EB_L|G_EB_M|G_EB_R|G_EB_HOLD|G_EB_HOLD_MS|G_TWO_TAP|G_TWO_LONG|G_TWO_BACK|G_TWO_SLIDE|G_EDGE_SENS|G_BACK_EXCLUDE|G_TWO_TAP_ACT|G_TWO_LONG_ACT|STORAGE_AUTO|WIFI_PS|APP_COMPILE|WEREAD_FONT_LOAD|TIME_12_24|GESTURE_HINT|BOOST_MS|BOOST_KHZ|KFB_SCROLLDELAY|KFB_SCROLLSTYLE|KFB_SCROLLWFM|FAST_DRAG|SLEEP_TIMEOUT)
                [ -n "$v" ] || continue
                settings_conf_set "$k" "$v" || t "settings: failed writing $k (disk full?)"
                [ "$k" = DNS_MODE ] && dns_changed=1
                [ "$k" = TIME_12_24 ] && tf_changed=1
                [ "$k" = KFB_MODE ] && mode_changed=1
                [ "$k" = KFB_SMOOTH ] && smooth_in_batch=1
                [ "$k" = KFB_FLASH ] && appprof_key_changed=1
                ;;
            SYSTEM_FONT)
                case "$v" in
                    ''|default|none) v= ;;
                    *) case "$v" in *[\'\"\$\`\\]*) v=bad ;; *) sysfont_host "$v" >/dev/null 2>&1 || v=bad ;; esac ;;
                esac
                if [ "$v" != bad ]; then
                    if settings_conf_set SYSTEM_FONT "$v"; then
                        # 重新选一次字体 = 解除 2 次开机失败留下的隔离。
                        rm -f "$SYS/sysfont.bad" "$SYS/sysfont.try"
                    else
                        t "settings: failed writing SYSTEM_FONT (disk full?)"
                    fi
                fi ;;
        esac
    done < "$sfile"
    # Switching KFB_MODE manually exits KFB_SMOOTH preset so preset parameters never linger
    if [ "$mode_changed" = 1 ] && [ "$smooth_in_batch" = 0 ]; then
        settings_conf_set KFB_SMOOTH 0 || true
    fi
    if [ -n "$mtp_request" ]; then
        settings_conf_set USB_MTP 0 || t "settings: failed writing USB_MTP (disk full?)"
    fi
    rm -f "$sfile"
    # 全局 KFB_FLASH 变了：当前前台应用的 settings.app 里被内置推荐盖住的 KFB_FLASH 要重新算一遍；
    # 紧接着的 settings_load / settings_publish / epd_send 会把新值一起发布、只闪一次。
    if [ "$appprof_key_changed" = 1 ] && type appprof_rebuild_fg >/dev/null 2>&1; then appprof_rebuild_fg; fi
    settings_load
    case "$mtp_request" in
        0) type usb_mtp_stop >/dev/null 2>&1 && usb_mtp_stop ;;
        1) type usb_mtp_start >/dev/null 2>&1 && USB_MTP=1 usb_mtp_start ;;
    esac
    if type usb_mtp_running >/dev/null 2>&1 && usb_mtp_running; then
        USB_MTP=1
    else
        USB_MTP=0
    fi
    settings_publish
    epd_send ANIM "$KFB_ANIM_MODE" "$KFB_ANIM_DIR" "$KFB_ANIM_STEPS" "$KFB_ANIM_MIN"
    epd_send SET "$KFB_CONTRAST" "$KFB_DITHER" "$KFB_FLASH" "$KFB_INVERT" "$KFB_MODE" "$KFB_SETTLE" "${KFB_LIGHTF:-0}" "${KFB_DARKEN:-0}"
    epd_send HOLD "${KFB_HOLD:-70}"
    [ -n "${KFB_REAGL_MIN:-}" ] && epd_send REAGL "$KFB_REAGL_MIN"
    epd_send_scroll
    if [ "$KFB_GESTURES" = 0 ]; then touch "$W/nogestures"; else rm -f "$W/nogestures"; fi
    skia_opt_sync
    gestures_write
    # Magnetic SleepCover toggle: apply the hardware wake node at once (sleep.sh owns the node helper).
    if type kobo_hall_wakeup_sync >/dev/null 2>&1; then
        kobo_hall_wakeup_sync
    else
        hall_node=${HALL_WAKE_NODE:-/sys/devices/platform/gpio-keys/Hall.deepslp_wake_en}
        hall_on=${HALL_COVER:-1}
        case "$hall_on" in 0) ;; *) hall_on=1 ;; esac
        [ -w "$hall_node" ] && echo "$hall_on" > "$hall_node" 2>/dev/null || true
    fi
    [ "$dns_changed" = 1 ] && ( ( dns_apply ) </dev/null >>"$LOG" 2>&1 & )
    [ "$tf_changed" = 1 ] && type time_format_apply >/dev/null 2>&1 && ( ( time_format_apply ) </dev/null >>"$LOG" 2>&1 & )
    rotate_apply
    status_write
}

epd_send_smooth() {
    epd_send PACE "${KFB_PACE:-0}"
    epd_send CLEAN "${KFB_CLEAN:-0}"
    epd_send REAGL "${KFB_REAGL_MIN:-35}"
    epd_send SCROLLDU "${KFB_SCROLLDU:-0}"
    epd_send IMG "${KFB_IMG:-0}"
    epd_send SCROLLDELAY "${KFB_SCROLLDELAY:-500}"
    epd_send SCROLLSTYLE "${KFB_SCROLLSTYLE:-1}"
    epd_send SCROLLWFM "${KFB_SCROLLWFM:-a2}"
    epd_send GCN "${KFB_GCN:-0}"
    epd_send MONO "${KFB_MONO:-0}"
    epd_send MAXDEFER "${KFB_MAXDEFER:-1200}"
    epd_send FLIPINPUT "${KFB_FLIPINPUT:-1000}"
    epd_send ECLIPSE "${KFB_ECLIPSE:-1}"
    epd_send DARKCRUSH "${KFB_DARKCRUSH:-36}"
    epd_send HEAVYFLASH "${KFB_HEAVY_FLASH:-1}"
    epd_send IMGDITHER "${KFB_IMG_DITHER:-1}"
}

epd_send_scroll() { epd_send_smooth; }

skia_opt_sync() {
    [ -L "$SYS/data/local/tmp" ] && rm -f "$SYS/data/local/tmp" 2>/dev/null
    mkdir -p "$SYS/data/local/tmp" 2>/dev/null || true
    chown 0:0 "$SYS/data/local/tmp" 2>/dev/null || true
    chmod 755 "$SYS/data/local/tmp" 2>/dev/null || true
    if [ "${KFB_SKIA_OPT:-1}" = 0 ]; then
        rm -rf "$SYS/data/local/tmp/kobo-skia-all" 2>/dev/null || true
    else
        skia_tmp=$(mktemp "$SYS/data/local/tmp/.kobo.XXXXXX" 2>/dev/null) || skia_tmp=
        if [ -n "$skia_tmp" ]; then
            printf '1\n' > "$skia_tmp" 2>/dev/null && chmod 644 "$skia_tmp" 2>/dev/null
            if [ -L "$SYS/data/local/tmp/kobo-skia-all" ] || [ -d "$SYS/data/local/tmp/kobo-skia-all" ]; then
                rm -rf "$SYS/data/local/tmp/kobo-skia-all" 2>/dev/null
            fi
            mv -f "$skia_tmp" "$SYS/data/local/tmp/kobo-skia-all" 2>/dev/null || rm -f "$skia_tmp" 2>/dev/null
        fi
    fi
    fg_val="${KFB_FONT_GAMMA:-2}"
    case "$fg_val" in 0|1|2|3) ;; *) fg_val=2 ;; esac
    skia_tmp=$(mktemp "$SYS/data/local/tmp/.kobo.XXXXXX" 2>/dev/null) || skia_tmp=
    if [ -n "$skia_tmp" ]; then
        printf '%s\n' "$fg_val" > "$skia_tmp" 2>/dev/null && chmod 644 "$skia_tmp" 2>/dev/null
        if [ -L "$SYS/data/local/tmp/kobo-font-gamma" ] || [ -d "$SYS/data/local/tmp/kobo-font-gamma" ]; then
            rm -rf "$SYS/data/local/tmp/kobo-font-gamma" 2>/dev/null
        fi
        mv -f "$skia_tmp" "$SYS/data/local/tmp/kobo-font-gamma" 2>/dev/null || rm -f "$skia_tmp" 2>/dev/null
    fi
}

gestures_write() {
    gc=
    for c in tl:G_TL tr:G_TR bl:G_BL br:G_BR; do
        eval "a=\$${c#*:}"
        case "$a" in ''|none) ;; *) gc="${gc:+$gc,}${c%%:*}" ;; esac
    done
    {
        for k in G_EDGE_BACK G_EDGE_PANEL G_EDGE_LIGHT G_EDGE_LIGHT_SWAP G_EDGE_THIRDS G_EB_L G_EB_M G_EB_R G_EB_HOLD G_EB_HOLD_MS G_TWO_TAP G_TWO_LONG G_TWO_BACK G_TWO_SLIDE G_EDGE_SENS G_BACK_EXCLUDE BOOST_MS BOOST_KHZ FAST_DRAG; do
            eval "echo $k=\$$k"
        done
        echo "G_CORNERS=${gc:-none}"
        echo "AUTO_ROTATE=${KFB_AUTO_ROTATE:-0}"
        echo "KEY_MAP=${PAGE_KEYS_MAP:-volume}"
        echo "KEY_SWAP=${PAGE_KEYS_SWAP:-0}"
        echo "KEY_NEXT_LONG=${KEY_NEXT_LONG:-clear}"
        echo "KEY_PREV_LONG=${KEY_PREV_LONG:-back}"
        echo "KEY_LONG_MS=${KEY_LONG_MS:-500}"
        echo "KEY_SEND_ON_PRESS=${KEY_SEND_ON_PRESS:-1}"
        echo "IDLE_CAP_MS=${IDLE_CAP_MS:-10000}"
        echo "IDLE_CAP_KHZ=${IDLE_CAP_KHZ:-792000}"
        echo "FL_TIMEOUT=${FL_TIMEOUT:-0}"
        echo "HALL_COVER=${HALL_COVER:-1}"
        echo "POWER_SHORT=${POWER_SHORT:-power}"
        echo "POWER_LONG=${POWER_LONG:-none}"
        echo "POWER_LONG_MS=${POWER_LONG_MS:-1500}"
        echo "ROTATE=$(rot_deg)"
    } > "$W/gestures.tmp" && mv -f "$W/gestures.tmp" "$W/gestures"
}

dns_apply() {
    case "$DNS_MODE" in
        aliyun)  ANDROID_DNS="223.5.5.5 223.6.6.6"; d1=223.5.5.5; d2=223.6.6.6 ;;
        tencent) ANDROID_DNS="119.29.29.29 182.254.116.116"; d1=119.29.29.29; d2=182.254.116.116 ;;
        google)  ANDROID_DNS="8.8.8.8 8.8.4.4"; d1=8.8.8.8; d2=8.8.4.4 ;;
        *)       ANDROID_DNS="223.5.5.5 223.6.6.6"; d1=223.5.5.5; d2=223.6.6.6 ;;
    esac
    hostnet_write 2>/dev/null || true
    pid=$(cat "$W/pid" 2>/dev/null)
    if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null && type vd_in >/dev/null 2>&1; then
        P=$pid; $(vd_in) /system/bin/sh -c "export ANDROID_DATA=/data ANDROID_ROOT=/system PATH=/system/bin; ndc resolver setnetdns 100 '' $d1 $d2" >/dev/null 2>&1 || true
    fi
}
