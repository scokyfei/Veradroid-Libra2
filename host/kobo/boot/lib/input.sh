# SPDX-License-Identifier: GPL-3.0-or-later
# Input front end for Kobo Libra 2:
#   - Grabs Elan Touchscreen (MT-B, raw 1680x1264 -> --swap-xy -> 1264x1680)
#   - Grabs gpio-keys (193 upper page, 194 lower page, 116 power button)
#   - Exposes virtual uinput devices veradroid-touch and veradroid-keys to Android

type bt_start >/dev/null 2>&1 || { bt_start() { :; }; bt_release() { :; }; bt_grab() { :; }; bt_stop() { :; }; }

input_sysname() {
    for d in /sys/class/input/input*; do
        [ "$(cat "$d/name" 2>/dev/null)" = "$1" ] && { ls "$d" | grep '^event' | head -1; return; }
    done
}

# List physical key devices that veradroid-input should grab.
# Selects gpio-keys by name and any non-USB/BT/virtual evdev with KEY_POWER,
# KEY_F1, KEY_H, PageUp or PageDown, or SW_LID. The touchscreen passed as $1
# is always skipped.
# Uses only POSIX/BusyBox awk string matching (no strtonum / bitwise and) so it
# runs identically on macOS awk and Kobo BusyBox awk.
input_keydevs() {
    _ik_exclude=${1:-}
    _ik_sys=${INPUT_SYS:-/sys/class/input}
    for _ik_d in "$_ik_sys"/input*; do
        [ -d "$_ik_d" ] || continue
        _ik_ev=
        for _ik_e in "$_ik_d"/event*; do
            [ -e "$_ik_e" ] || continue
            _ik_ev=${_ik_e##*/}
            break
        done
        [ -n "$_ik_ev" ] || continue
        _ik_name=$(cat "$_ik_d/name" 2>/dev/null) || continue
        case "$_ik_name" in veradroid-*) continue ;; esac
        [ "/dev/input/$_ik_ev" = "$_ik_exclude" ] && continue
        # Never hijack external USB (0003), Bluetooth (0005) or uinput (0006) devices.
        _ik_bus=$(cat "$_ik_d/id/bustype" 2>/dev/null)
        case "$_ik_bus" in 0003|0005|0006) continue ;; esac
        if [ "$_ik_name" = gpio-keys ]; then
            printf '%s\n' "/dev/input/$_ik_ev"
            continue
        fi
        if [ -r "$_ik_d/capabilities/key" ] && awk '
            {
                for (i = 1; i <= NF; i++) w[++n] = $i
            }
            END {
                if (n == 0) exit 1
                if (n >= 4) {
                    x = w[n - 3]; x = "00000000" x; x = substr(x, length(x) - 7)
                    if (substr(x, 3, 1) ~ /[13579bdfBDF]/) exit 0
                }
                if (n >= 2) {
                    x = w[n - 1]; x = "00000000" x; x = substr(x, length(x) - 7)
                    if (substr(x, 2, 1) ~ /[89abcdefABCDEF]/) exit 0
                    if (substr(x, 8, 1) ~ /[89abcdefABCDEF]/) exit 0
                }
                if (n >= 7) {
                    x = w[n - 6]; x = "00000000" x; x = substr(x, length(x) - 7)
                    if (substr(x, 8, 1) ~ /[2367abefABEF]/) exit 0
                    if (substr(x, 8, 1) ~ /[4567cdefCDEF]/) exit 0
                }
                exit 1
            }
        ' "$_ik_d/capabilities/key" 2>/dev/null; then
            printf '%s\n' "/dev/input/$_ik_ev"
            continue
        fi
        if [ -r "$_ik_d/capabilities/sw" ] && awk '
            {
                for (i = 1; i <= NF; i++) w[++n] = $i
            }
            END {
                if (n == 0) exit 1
                x = w[n]; x = "00000000" x; x = substr(x, length(x) - 7)
                if (substr(x, 8, 1) ~ /[13579bdfBDF]/) exit 0
                exit 1
            }
        ' "$_ik_d/capabilities/sw" 2>/dev/null; then
            printf '%s\n' "/dev/input/$_ik_ev"
        fi
    done | awk '!seen[$0]++'
}

input_start() { input_touch_start || return 1; bt_start; return 0; }

input_touch_start() {
    REAL=$(input_find 'Elan Touchscreen|elan|touch|cyttsp|goodix|fts_ts')
    [ -n "$REAL" ] || { t "input: no touch screen found"; return 1; }
    HW_KEYS_LIST=$(input_keydevs "$REAL" | tr '\n' ' ')
    HW_KEYS_LIST=${HW_KEYS_LIST% }
    [ -n "$HW_KEYS_LIST" ] || HW_KEYS_LIST=$(input_find '"gpio-keys"')
    t "input: real touch=$REAL hw_keys=${HW_KEYS_LIST:-none}"

    [ -x "$VD/bin/veradroid-input" ] || {
        t "input: veradroid-input missing, raw passthrough $REAL"
        KFB_TOUCH=$REAL; chmod 666 "$KFB_TOUCH" 2>/dev/null
        export KFB_TOUCH
        return 0
    }

    chmod 666 /dev/uinput /dev/input/uinput 2>/dev/null || true
    : > "$W/input.log"
    : > "$W/input.state"
    if [ "${KFB_GESTURES:-1}" = 0 ]; then touch "$W/nogestures"; else rm -f "$W/nogestures"; fi
    gestures_write

    ge=${TOUCH_EDGE_PX:-120}; case "$ge" in ''|*[!0-9]*) ge=120 ;; esac
    getop=${TOUCH_EDGE_TOP_PX:-120}; case "$getop" in ''|*[!0-9]*) getop=120 ;; esac
    gehold=${TOUCH_EDGE_HOLD_MS:-140}; case "$gehold" in ''|*[!0-9]*) gehold=140 ;; esac
    extra=
    [ "${TOUCH_SWAP_XY:-1}" = 1 ] && extra="$extra --swap-xy"
    [ "${TOUCH_FLIP_X:-0}" = 1 ] && extra="$extra --flip-x"
    [ "${TOUCH_FLIP_Y:-0}" = 1 ] && extra="$extra --flip-y"
    if [ -n "$HW_KEYS_LIST" ]; then
        for kd in $HW_KEYS_LIST; do extra="$extra --keydev $kd"; done
        extra="$extra --key-map ${PAGE_KEYS_MAP:-volume}"
    fi
    [ "${PAGE_KEYS_SWAP:-0}" = 1 ] && extra="$extra --key-swap"

    "$VD/bin/veradroid-input" "$REAL" "$W/input.log" "$VD/boot/action.sh" \
        --w "${viewWidth:-1264}" --h "${viewHeight:-1680}" \
        --edge "$ge" --edge-top "$getop" --window "${G_WINDOW:-25}" \
        --edge-hold "$gehold" --edge-swipe $((ge * 2 / 3)) \
        --edge-back "${KFB_EDGE_BACK:-1}" --corner-ms 2000 \
        --flag "$W/nogestures" --inject "$W/inject" \
        --gconf "$W/gestures" --fg "$X/home/fg" \
        --epd-fifo "$X/epd.fifo" --sleep-flag "$X/ctl/sleep" \
        --touch-stamp "$W/lastinput" --touch-stamp2 "$X/lasttouch" --state "$W/input.state" \
        --rt "${INPUT_RT:-5}" $(input_cpufreq_arg) $(rot_args) $extra >"$W/input.err" 2>&1 &
    echo $! > "$W/input.pid"

    i=0
    while [ $i -lt 25 ]; do
        vt=$(input_sysname veradroid-touch)
        vk=$(input_sysname veradroid-keys)
        [ -n "$vt" ] && [ -n "$vk" ] && break
        usleep 200000; i=$((i + 1))
    done

    if [ -z "$vt" ]; then
        t "input: virtual touch device did not appear (err: $(cat "$W/input.err" 2>/dev/null | tr '\n' ' '))"
        input_touch_stop
        KFB_TOUCH=$REAL; KFB_KEYS_VIRT=
        chmod 666 "$KFB_TOUCH" 2>/dev/null
        export KFB_TOUCH KFB_KEYS_VIRT
        return 0
    fi

    KFB_TOUCH=/dev/input/$vt
    KFB_KEYS_VIRT=/dev/input/$vk
    for n in $vt $vk; do
        [ -e "/dev/input/$n" ] && continue
        dev=$(cat "/sys/class/input/$n/dev" 2>/dev/null)
        [ -n "$dev" ] && mknod "/dev/input/$n" c "${dev%%:*}" "${dev##*:}"
    done
    chmod 666 "$KFB_TOUCH" "$KFB_KEYS_VIRT" 2>/dev/null || true
    export KFB_TOUCH KFB_KEYS_VIRT
    t "input: touch $REAL -> $KFB_TOUCH, keys ${HW_KEYS_LIST:-none} -> $KFB_KEYS_VIRT"
}

input_release() { bt_release; alive "$W/input.pid" && kill -USR1 "$(cat "$W/input.pid")" 2>/dev/null || true; }
input_grab()    { bt_grab; alive "$W/input.pid" && kill -USR2 "$(cat "$W/input.pid")" 2>/dev/null || true; }
input_stop()    { bt_stop; input_touch_stop; }
input_touch_stop() { alive "$W/input.pid" && kill "$(cat "$W/input.pid")" 2>/dev/null || true; rm -f "$W/input.pid"; }

input_cpufreq_arg() {
    for d in /sys/devices/system/cpu/cpu0/cpufreq /sys/devices/system/cpu/cpufreq/policy0; do
        [ -w "$d/scaling_min_freq" ] && { echo "--cpufreq $d"; return 0; }
    done
}
