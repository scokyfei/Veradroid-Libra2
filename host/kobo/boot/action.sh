#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Gesture & hardware-key action handler for VeraDroid on Kobo Libra 2.
# Called by veradroid-input: sh action.sh <action> [arg]

W=/tmp/veradroid
X=$W/kfb

# Keep these helpers in sync with lib/common.sh without loading it for actions.
kfb_replace_file() {
    chmod "${3:-0644}" "$1" || { rm -f "$1"; return 1; }
    if [ -L "$2" ] || [ -d "$2" ]; then
        rm -rf "$2" || { rm -f "$1"; return 1; }
    fi
    mv -f "$1" "$2" || { rm -f "$1"; return 1; }
    return 0
}

kfb_touch_lasttouch() {
    if [ -f "$X/lasttouch" ] && [ ! -L "$X/lasttouch" ] &&
        [ "$(stat -c '%u' "$X/lasttouch" 2>/dev/null)" = 0 ]; then
        touch "$X/lasttouch" 2>/dev/null || true
        return 0
    fi
    local lt
    lt=$(mktemp "$W/lt.XXXXXX") || return 0
    kfb_replace_file "$lt" "$X/lasttouch" 0644
    return 0
}

# Ultra-fast path for periodic touch/key poke (every 20s during reading):
# skips loading Kobo helpers and reading settings on single-core Cortex-A9.
if [ "$1" = poke ]; then
    touch "$W/lastinput" 2>/dev/null || true
    kfb_touch_lasttouch
    exit 0
fi

AL=/tmp/veradroid-actions.log
log_action() {
    if [ -f "$AL" ] && [ "$(wc -c < "$AL" 2>/dev/null || echo 0)" -gt 65536 ]; then
        tail -c 32768 "$AL" > "$AL.tmp" 2>/dev/null && mv -f "$AL.tmp" "$AL"
    fi
    printf '[%s] action %s %s\n' "$(date +%T)" "$1" "$2" >> "$AL"
}

# Keep this helper in sync with lib/common.sh without loading it for actions.
ctl_emit() {
    local vh_uid mode tmp
    CTL_EMIT_INO=
    [ -d "$X/ctl" ] || return 1
    vh_uid=
    { IFS= read -r vh_uid < "$W/verahome.uid"; } 2>/dev/null || vh_uid=
    case "$vh_uid" in
        ''|*[!0-9]*) vh_uid=$(stat -c '%g' "$X/ctl/cmd" 2>/dev/null) ;;
        *) [ "$vh_uid" -gt 0 ] 2>/dev/null || vh_uid=$(stat -c '%g' "$X/ctl/cmd" 2>/dev/null) ;;
    esac
    tmp=$(umask 077; mktemp "$W/.ctl.$1.XXXXXX") || return 1
    if [ "$#" -ge 2 ] && ! printf '%s\n' "$2" > "$tmp"; then
        rm -f "$tmp"
        return 1
    fi
    mode=0644
    case "$vh_uid" in
        ''|*[!0-9]*) ;;
        *) [ "$vh_uid" -gt 0 ] 2>/dev/null && mode=0660 ;;
    esac
    if chmod "$mode" "$tmp" && { [ "$mode" = 0644 ] || chown "$vh_uid:$vh_uid" "$tmp"; }; then
        # Capture the inode before VeraHome can consume the published file.
        CTL_EMIT_INO=$(stat -c '%i' "$tmp" 2>/dev/null) || CTL_EMIT_INO=
        kfb_replace_file "$tmp" "$X/ctl/$1" "$mode" && return 0
    fi
    CTL_EMIT_INO=
    rm -f "$tmp"
    return 1
}

fast_gesture_hint() {
    local line value
    GESTURE_HINT=all
    [ -f "$SYS/settings.conf" ] && [ ! -L "$SYS/settings.conf" ] || return 0
    while IFS= read -r line || [ -n "$line" ]; do
        case "$line" in
            GESTURE_HINT=*)
                value=${line#GESTURE_HINT=}
                case "$value" in *[!0-9A-Za-z._,+-]*) ;; *) GESTURE_HINT=${value:-all} ;; esac
                ;;
        esac
    done < "$SYS/settings.conf"
}

# Skip the optional badge if neither timeout syntax is available.
fifo_put() {
    [ -p "$X/epd.fifo" ] || return 0
    if timeout 1 true 2>/dev/null; then
        timeout 1 sh -c 'printf "%s\n" "$1" > "$2"' _ "$1" "$X/epd.fifo" 2>/dev/null || true
    elif timeout -t 1 true 2>/dev/null; then
        timeout -t 1 sh -c 'printf "%s\n" "$1" > "$2"' _ "$1" "$X/epd.fifo" 2>/dev/null || true
    fi
}
badge() {
    [ -p "$X/epd.fifo" ] && kill -0 "$(cat "$W/epd.pid" 2>/dev/null)" 2>/dev/null || return 0
    fifo_put "BADGE $1 $2 $3 $4"
}
hint() { [ "${GESTURE_HINT:-all}" = all ] && badge 800 "$POS" "$1" "$2"; return 0; }

watch_ctl() {
    local target=$1 ino=${2:-} vh_uid _ack
    [ "${GESTURE_HINT:-all}" = off ] && return 0
    (
        sleep 4
        [ -e "$X/ctl/$target" ] || exit 0
        [ -z "$ino" ] || [ "$(stat -c '%i' "$X/ctl/$target" 2>/dev/null)" = "$ino" ] || exit 0
        # VeraHome 收到手势后先写 $X/home/act.ack（动作名 + 发布时的 inode）再删请求（HostService.writeActAck）。
        # 删除失败时请求文件还在，但 ack 的 inode 对得上就说明 Android 已经处理过，不要误报“没有响应”。
        # $X/home 归 VeraHome（0700）；再核对 ack 属主，别的应用伪造的 ack 不算数。
        vh_uid=
        { IFS= read -r vh_uid < "$W/verahome.uid"; } 2>/dev/null || vh_uid=
        case "$vh_uid" in
            ''|*[!0-9]*) vh_uid=$(stat -c '%g' "$X/ctl/cmd" 2>/dev/null) ;;
            *) [ "$vh_uid" -gt 0 ] 2>/dev/null || vh_uid=$(stat -c '%g' "$X/ctl/cmd" 2>/dev/null) ;;
        esac
        case "$vh_uid" in
            ''|*[!0-9]*) vh_uid= ;;
            *) [ "$vh_uid" -gt 0 ] 2>/dev/null || vh_uid= ;;
        esac
        _ack=
        if [ -f "$X/home/act.ack" ] && [ ! -L "$X/home/act.ack" ] &&
            { [ -z "$vh_uid" ] || [ "$(stat -c '%u' "$X/home/act.ack" 2>/dev/null)" = "$vh_uid" ]; }; then
            _ack=$(head -n 1 "$X/home/act.ack" 2>/dev/null)
            if [ -n "$ino" ]; then
                # Exact inode match: a same-named request published 1 s later (rapid double trigger) is NOT this ack.
                [ "$_ack" = "$target $ino" ] && exit 0
            else
                # Only when the host could not capture an inode: name (optionally + inode) and a not-newer request.
                case "$_ack" in
                    "$target"|"$target "[0-9]*) [ ! "$X/ctl/$target" -nt "$X/home/act.ack" ] && exit 0 ;;
                esac
            fi
        fi
        echo "[$(date +%T)] no response: $target" >> "$AL"
        badge 3000 "$POS" stuck "NO RESPONSE|没有响应|长按左下角返回 Kobo"
    ) </dev/null >/dev/null 2>&1 &
}

is_verahome() {
    local name=
    # BusyBox ash reads the NUL-terminated Android process name into name.
    { IFS= read -r name < "$1"; } 2>/dev/null || true
    [ "$name" = com.veradroid.home ]
}

boost_verahome() {
    local pid cmdline tmp comm name tid
    { IFS= read -r pid < "$W/verahome.pid"; } 2>/dev/null || pid=
    case "$pid" in ''|*[!0-9]*) pid= ;; esac
    if [ -z "$pid" ] || ! is_verahome "/proc/$pid/cmdline"; then
        pid=
        for cmdline in /proc/[0-9]*/cmdline; do
            is_verahome "$cmdline" || continue
            pid=${cmdline#/proc/}
            pid=${pid%/cmdline}
            break
        done
        [ -n "$pid" ] || return 0
        if tmp=$(mktemp "$W/.verahome.pid.XXXXXX"); then
            printf '%s\n' "$pid" > "$tmp" && mv -f "$tmp" "$W/verahome.pid" || rm -f "$tmp"
        fi
    fi

    # A positional priority is absolute in BusyBox renice.
    renice -4 -p "$pid" || true
    for comm in "/proc/$pid"/task/*/comm; do
        { IFS= read -r name < "$comm"; } 2>/dev/null || continue
        case "$name" in
            FileObserver|hostlink-epd)
                tid=${comm%/comm}
                tid=${tid##*/}
                [ "$tid" = "$pid" ] || renice -4 -p "$tid" || true
                ;;
        esac
    done
}

POS=t
if [ "$1" = panel ]; then
    ctl_emit act.panel || { log_action "$@"; exit 0; }
    ( boost_verahome ) </dev/null >/dev/null 2>&1 &
    log_action "$@"
    if [ -z "$SYS" ]; then
        case "$0" in */*) boot_dir=${0%/*} ;; *) boot_dir=. ;; esac
        SYS=${VD:-$boot_dir/..}/sys
    fi
    fast_gesture_hint
    ( hint panel "PANEL|面板" ) </dev/null >/dev/null 2>&1 &
    watch_ctl act.panel "$CTL_EMIT_INO"
    exit 0
fi

VD=${VD:-$(cd "$(dirname "$0")/.." && pwd)}
SYS=${SYS:-$VD/sys}
[ -f "$VD/boot/lib/kobo.sh" ] && . "$VD/boot/lib/kobo.sh"
log_action "$@"
if [ -f "$SYS/settings.conf" ] && [ -f "$VD/boot/lib/settings.sh" ]; then
    . "$VD/boot/lib/settings.sh" && settings_read "$SYS/settings.conf"
fi

send() { kill -0 "$(cat "$W/cmd.pid" 2>/dev/null)" 2>/dev/null || return 0; ( echo "$1" > "$X/ctl/cmd" ) & }
power_send() { [ -p "$W/power.fifo" ] && ( echo "$1" > "$W/power.fifo" ) & }

# True for 2 s after kobo_exit_sleep/kobo_enter_sleep: a KEY_POWER release trailing a wakeup must not
# run POWER_SHORT (frontlight / clear / panel would fire by surprise).
recent_wake() {
    [ -f "$W/wake.ts" ] || return 1
    _rw_ts=$(cat "$W/wake.ts" 2>/dev/null)
    case "$_rw_ts" in ''|*[!0-9]*) return 1 ;; esac
    [ $(( $(date +%s) - _rw_ts )) -lt 2 ]
}

frontlight() {
    cur=$(kobo_light_get)
    case "$1" in
        lightoff) want=off ;;
        lighton)  want=on ;;
        *) [ "${cur:-0}" -gt 0 ] && want=off || want=on ;;
    esac
    if [ "$want" = off ]; then
        [ "${cur:-0}" -gt 0 ] && echo "$cur" > "$W/fl.saved"
        kobo_light_set 0
    else
        [ "${cur:-0}" -gt 0 ] && return 0
        n=$(cat "$W/fl.saved" 2>/dev/null)
        case "$n" in ''|*[!0-9]*|0) n=35 ;; esac
        kobo_light_set "$n"
    fi
}

step_light() {
    cur=$(kobo_light_get)
    [ "$1" = "+" ] && n=$((cur + 10)) || n=$((cur - 10))
    [ "$n" -lt 0 ] && n=0; [ "$n" -gt 100 ] && n=100
    kobo_light_set "$n"
    hint light "LIGHT|亮度 ${n}%"
}

step_warmth() {
    cur=$(kobo_warmth_get)
    [ "$1" = "+" ] && n=$((cur + 3)) || n=$((cur - 3))
    [ "$n" -lt 0 ] && n=0; [ "$n" -gt 24 ] && n=24
    kobo_warmth_set "$n"
    hint warm "WARMTH|暖光 $((n * 100 / 24))%"
}

run_action() {
    case "$1" in
        ''|none) ;;
        back|home|panel|switch|appopt)
            ctl_emit "act.$1" || return
            ( boost_verahome ) </dev/null >/dev/null 2>&1 &
            (
                case "$1" in
                    back) hint back "BACK|返回" ;;
                    home) hint home "HOME|桌面" ;;
                    panel) hint panel "PANEL|面板" ;;
                    switch) hint switch "SWITCH APPS|切换" ;;
                esac
            ) </dev/null >/dev/null 2>&1 &
            watch_ctl "act.$1" "$CTL_EMIT_INO" ;;
        kindle|return) hint kindle "KOBO|返回 Kobo"; send exit ;;
        clear|refresh) hint clear "REFRESH|清残影"; [ -p "$X/epd.fifo" ] && kill -0 "$(cat "$W/epd.pid" 2>/dev/null)" 2>/dev/null && fifo_put FULL ;;
        invert) hint invert "INVERT|反色"; send invert ;;
        stop) hint power "STOP|关闭 Android"; send stop ;;
        restart) hint restart "RESTART|重启 Android"; send restart ;;
        poweroff) hint power "POWER OFF|正在关机"; send poweroff ;;
        reboot)   hint restart "REBOOT|正在重启"; send reboot ;;
        screenshot) hint camera "SCREENSHOT|截图"; send screenshot ;;
        frontlight|lighton|lightoff)
            frontlight "$1"
            [ "$(kobo_light_get)" = 0 ] && hint light "LIGHT|前光 关" || hint light "LIGHT|前光 开" ;;
        light+) step_light "+" ;;
        light-) step_light "-" ;;
        sleep) power_send sleep ;;
        wake)  power_send wake ;;
        power) power_send toggle ;;
        wifi)
            if [ "$(kobo_wifi_enabled)" = 1 ]; then hint wifi "WI-FI|Wi-Fi 关"; send "wifi 0"
            else hint wifi "WI-FI|Wi-Fi 开"; send "wifi 1"; fi ;;
        app.*)
            pkg=${1#app.}
            case "$pkg" in
                ''|*[!A-Za-z0-9._]*) ;;
                *) hint app "OPEN APP|打开应用"; ctl_emit app "$pkg" && watch_ctl app "$CTL_EMIT_INO" ;;
            esac ;;
    esac
}

case "$1" in
    clear)  POS=t; run_action "${G_TWO_TAP_ACT:-clear}" ;;
    invert) POS=t; run_action "${G_TWO_LONG_ACT:-invert}" ;;
    light)  POS=l; step_light "$2" ;;
    warmth) POS=r; step_warmth "$2" ;;
    panel)  POS=t; run_action panel ;;
    tl) POS=tl; run_action "${G_TL:-none}" ;;
    tr) POS=tr; run_action "${G_TR:-none}" ;;
    bl) POS=bl; run_action "${G_BL:-kindle}" ;;
    br) POS=br; run_action "${G_BR:-none}" ;;
    eb) POS=b; run_action "$2" ;;
    keylong) POS=r; run_action "$2" ;;
    rotate) echo "$2" > "$W/rotate"; send "autorot $2" ;;
    power)
        if [ -f "$W/sleeping" ] || [ -f "$W/saver_frozen" ]; then
            power_send wake
        elif recent_wake; then
            : # ignore trailing KEY_POWER release right after wakeup (prevents misfiring frontlight/etc.)
        else
            POS=t; run_action "${POWER_SHORT:-power}"
        fi ;;
    powerlong)
        if [ -f "$W/sleeping" ] || [ -f "$W/saver_frozen" ]; then
            power_send wake
        elif recent_wake; then
            :
        else
            POS=t; run_action "${2:-${POWER_LONG:-none}}"
        fi ;;
    sleep)  power_send sleep ;;
    wake)   power_send wake ;;
    hint)   case "$2" in back) POS=b; hint back "BACK|返回" ;; esac ;;
    poke)   touch "$W/lastinput" 2>/dev/null || true
            kfb_touch_lasttouch ;;
esac
