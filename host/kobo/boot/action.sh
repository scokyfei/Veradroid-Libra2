#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Gesture & hardware-key action handler for VeraDroid on Kobo Libra 2.
# Called by veradroid-input: sh action.sh <action> [arg]

W=/tmp/veradroid
X=$W/kfb

# Ultra-fast path for periodic touch/key poke (every 20s during reading):
# skips loading Kobo helpers and reading settings on single-core Cortex-A9.
if [ "$1" = poke ]; then
    touch "$W/lastinput" "$X/lasttouch" 2>/dev/null || true
    chmod 644 "$X/lasttouch" 2>/dev/null || true
    exit 0
fi

VD=${VD:-$(cd "$(dirname "$0")/.." && pwd)}
SYS=${SYS:-$VD/sys}
[ -f "$VD/boot/lib/kobo.sh" ] && . "$VD/boot/lib/kobo.sh"

AL=/tmp/veradroid-actions.log
[ -f "$AL" ] && [ "$(wc -c < "$AL" 2>/dev/null || echo 0)" -gt 65536 ] && { tail -c 32768 "$AL" > "$AL.tmp" 2>/dev/null && mv -f "$AL.tmp" "$AL"; }
echo "[$(date +%T)] action $1 $2" >> "$AL"
if [ -f "$SYS/settings.conf" ] && [ -f "$VD/boot/lib/settings.sh" ]; then
    . "$VD/boot/lib/settings.sh" && settings_read "$SYS/settings.conf"
fi

send() { kill -0 "$(cat "$W/cmd.pid" 2>/dev/null)" 2>/dev/null || return 0; ( echo "$1" > "$X/ctl/cmd" ) & }
power_send() { [ -p "$W/power.fifo" ] && ( echo "$1" > "$W/power.fifo" ) & }

# Keep this helper in sync with lib/common.sh without loading it for actions.
ctl_emit() {
    local vh_uid mode tmp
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
    chmod "$mode" "$tmp" &&
        { [ "$mode" = 0644 ] || chown "$vh_uid:$vh_uid" "$tmp"; } &&
        mv -f "$tmp" "$X/ctl/$1" && return 0
    rm -f "$tmp"
    return 1
}

POS=t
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
    [ "${GESTURE_HINT:-all}" = off ] && return 0
    ( sleep 2; [ -e "$X/ctl/$1" ] && { echo "[$(date +%T)] no response: $1" >> "$AL"; badge 3000 "$POS" stuck "NO RESPONSE|没有响应|长按左下角返回 Kobo"; } ) </dev/null >/dev/null 2>&1 &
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
            case "$1" in back) hint back "BACK|返回" ;; home) hint home "HOME|桌面" ;; panel) hint panel "PANEL|面板" ;; switch) hint switch "SWITCH APPS|切换" ;; esac
            ctl_emit "act.$1" && watch_ctl "act.$1" ;;
        kindle|return) hint kindle "KOBO|返回 Kobo"; send exit ;;
        clear|refresh) hint clear "REFRESH|清残影"; [ -p "$X/epd.fifo" ] && kill -0 "$(cat "$W/epd.pid" 2>/dev/null)" 2>/dev/null && fifo_put FULL ;;
        invert) hint invert "INVERT|反色"; send invert ;;
        stop) hint power "STOP|关闭 Android"; send stop ;;
        restart) hint restart "RESTART|重启 Android"; send restart ;;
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
            case "$pkg" in ''|*[!A-Za-z0-9._]*) ;; *) hint app "OPEN APP|打开应用"; ctl_emit app "$pkg" && watch_ctl app ;; esac ;;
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
    power)  power_send toggle ;;
    sleep)  power_send sleep ;;
    wake)   power_send wake ;;
    hint)   case "$2" in back) POS=b; hint back "BACK|返回" ;; esac ;;
    poke)   touch "$W/lastinput" "$X/lasttouch" 2>/dev/null || true
            chmod 644 "$X/lasttouch" 2>/dev/null || true ;;
esac
