# SPDX-License-Identifier: GPL-3.0-or-later
# System image storage inspection & resize manager for Kobo Libra 2 (/mnt/onboard/.adds/veradroid-libra2/veradroid-sys.img).
# Always uses offline resize on Kobo Linux 4.1.15 (online resize2fs on 4.1.15 ext4 loops can hang).

ST_STATE=$VD/state/resize.state
ST_PENDING=$VD/state/resize.pending
ST_LAST=$VD/state/resize.last
ST_NOTIFY=$VD/state/resize.notify
ST_LOG=$VD/logs/resize.log
ST_LOCK=$W/resize.lock
ST_KEEP=256
ST_LOW=200
ST_STEP=512
ST_FATCAP=4095
ST_HARDMAX=32768
ST_MINIMUM=768

st_log() { mkdir -p "$VD/logs" 2>/dev/null || true; echo "[$(date '+%F %T')] $*" >> "$ST_LOG" 2>/dev/null; type t >/dev/null 2>&1 && t "storage: $*" >&2; return 0; }

st_tool() {
    command -v "$1" 2>/dev/null && return 0
    [ -x "$VD/bin/$1" ] && { echo "$VD/bin/$1"; return 0; }
    return 1
}

st_num() { case "$1" in ''|*[!0-9]*) return 1 ;; esac; [ ${#1} -le 10 ]; }
st_img_mb() { stat -c %s "$SYSTEM_IMG" 2>/dev/null | awk '{ printf "%d", $1 / 1048576 }'; }
st_img_kb() { stat -c %s "$SYSTEM_IMG" 2>/dev/null | awk '{ printf "%d", $1 / 1024 }'; }
st_alloc_mb() { du -k "$SYSTEM_IMG" 2>/dev/null | awk '{ printf "%d", $1 / 1024 }'; }
st_kfs() { awk '$2 == "/mnt/onboard" { print $3; exit }' /proc/mounts 2>/dev/null; }
st_isfat() { case "$(st_kfs)" in vfat|msdos|fat) return 0 ;; esac; return 1; }
st_mounted() { grep -q " $SYS " /proc/mounts; }

st_sb() { dd if="$SYSTEM_IMG" bs=1 skip=$((1024 + $1)) count=4 2>/dev/null | od -An -tu4 2>/dev/null | tr -d ' \n'; }
st_fs_kb() {
    magic=$(dd if="$SYSTEM_IMG" bs=1 skip=1080 count=2 2>/dev/null | od -An -tu2 2>/dev/null | tr -d ' \n')
    [ "$magic" = 61267 ] || return 1
    b=$(st_sb 4); l=$(st_sb 24)
    st_num "$b" || [ ${#b} -le 10 ] || return 1
    case "$l" in 0|1|2|3|4|5|6) ;; *) return 1 ;; esac
    awk -v b="$b" -v l="$l" 'BEGIN { printf "%d", b * (2 ^ l) }'
}
st_fstype() { awk -v m="$SYS" '$2 == m { print $3 }' /proc/mounts | tail -1; }

st_battery_ok() {
    kobo_is_charging && return 0
    b=$(kobo_battery 2>/dev/null)
    st_num "$b" || return 1
    [ "$b" -ge 15 ]
}

st_auto_on() { ! grep -q '^STORAGE_AUTO=0' "$SYS/settings.conf" 2>/dev/null; }

# On Kobo Linux 4.1.15 always use safe offline resize (unmounted e2fsck + resize2fs).
st_online_ok() { return 1; }

st_calc() {
    ST_IMG=$(st_img_mb); ST_ALLOC=$(st_alloc_mb)
    set -- $(df -kP /mnt/onboard 2>/dev/null | awk 'NR == 2 { printf "%d %d", $2 / 1024, $4 / 1024 }')
    ST_KTOTAL=${1:-0}; ST_KFREE=${2:-0}
    if st_mounted; then
        set -- $(df -kP "$SYS" 2>/dev/null | awk 'NR == 2 { printf "%d %d %d", $2 / 1024, $3 / 1024, $4 / 1024 }')
        ST_FS_TOTAL=${1:-0}; ST_FS_USED=${2:-0}; ST_FS_FREE=${3:-0}
    else
        ST_FS_TOTAL=$(( $(st_fs_kb || echo 0) / 1024 ))
        fb=$(st_sb 12); l=$(st_sb 24)
        ST_FS_FREE=$(awk -v b="${fb:-0}" -v l="${l:-2}" 'BEGIN { printf "%d", b * (2 ^ l) / 1024 }')
        ST_FS_USED=$((ST_FS_TOTAL - ST_FS_FREE)); [ $ST_FS_USED -ge 0 ] || ST_FS_USED=0
    fi
    ST_MIN=$(( (ST_FS_USED * 103 / 100 + 128 + 200 + 63) / 64 * 64 ))
    [ $ST_MIN -ge $ST_MINIMUM ] || ST_MIN=$ST_MINIMUM
    [ $ST_MIN -le $ST_IMG ] || ST_MIN=$ST_IMG
    ST_MAX=$((ST_ALLOC + ST_KFREE - ST_KEEP)); ST_CAP=space
    if st_isfat && [ $ST_MAX -ge $ST_FATCAP ]; then ST_MAX=$ST_FATCAP; ST_CAP=fat; fi
    [ $ST_MAX -le $ST_HARDMAX ] || { ST_MAX=$ST_HARDMAX; ST_CAP=hard; }
    [ $ST_MAX -ge $ST_IMG ] || ST_MAX=$ST_IMG
}

# Note: keep st.kindle_total / st.kindle_free keys for VeraHome StorageActivity & web.html compatibility.
st_info() {
    if [ ! -f "$SYSTEM_IMG" ]; then
        echo "st.mode=shared"
        df -kP /mnt/onboard 2>/dev/null | awk 'NR == 2 { printf "st.kindle_total=%d\nst.kindle_used=%d\nst.kindle_free=%d\n", $2 / 1024, $3 / 1024, $4 / 1024 }'
        echo "st.kfs=$(st_kfs | tr -cd 'a-z0-9/')"
        return 0
    fi
    st_calc
    echo "st.mode=image"
    echo "st.image=$ST_IMG"; echo "st.alloc=$ST_ALLOC"
    echo "st.total=$ST_FS_TOTAL"; echo "st.used=$ST_FS_USED"; echo "st.free=$ST_FS_FREE"
    echo "st.kindle_total=$ST_KTOTAL"; echo "st.kindle_free=$ST_KFREE"
    echo "st.min=$ST_MIN"; echo "st.max=$ST_MAX"; echo "st.cap=$ST_CAP"; echo "st.keep=$ST_KEEP"
    echo "st.kfs=$(st_kfs | tr -cd 'a-z0-9/')"; echo "st.fs=$(st_fstype | tr -cd 'a-z0-9')"
    st_online_ok && echo "st.online=1" || echo "st.online=0"
    st_auto_on && echo "st.auto=1" || echo "st.auto=0"
    [ -d "$ST_LOCK" ] && echo "st.busy=1" || echo "st.busy=0"
    [ -f "$ST_PENDING" ] && echo "st.pending=$(head -c 8 "$ST_PENDING" | tr -cd '0-9')"
    [ -f "$ST_LAST" ] && sed -n 's/^\(time\|op\|from\|to\|result\|reason\)=\([A-Za-z0-9 :._-]*\)$/st.last.\1=\2/p' "$ST_LAST"
    return 0
}

# Count allocated blocks inside the Android image without crossing nested mounts.
st_detail() (
    [ -f "$SYSTEM_IMG" ] && st_mounted && [ ! -d "$ST_LOCK" ] || exit 0
    lock="$W/storage.detail.lock"
    mkdir "$lock" 2>/dev/null || exit 0
    tmp=
    trap '[ -z "$tmp" ] || rm -f "$tmp"; rmdir "$lock"' EXIT
    tmp=$(mktemp "$W/storage.detail.XXXXXX") || exit 0

    nice -n 15 du -skx "$R/system" "$SYS/data/media" "$SYS/data/dalvik-cache" \
        "$SYS"/data/app/* "$SYS"/data/data/* "$SYS"/data/user_de/0/* 2>/dev/null |
        awk -v sys="$SYS" -v systemPath="$R/system" '
            {
                kb = $1 + 0
                path = substr($0, index($0, "\t") + 1)
                if (path == systemPath) { print "system=" kb; next }
                if (path == sys "/data/media") { print "files=" kb; next }
                if (path == sys "/data/dalvik-cache") { print "compiled=" kb; next }
                short = substr(path, length(sys) + 1)
                pkg = path
                sub(/^.*\//, "", pkg)
                if (short ~ /^\/data\/app\// && !sub(/-[0-9]+$/, "", pkg)) next
                if (pkg ~ /^[A-Za-z0-9_]+(\.[A-Za-z0-9_]+)+$/) apps[pkg] += kb
            }
            END {
                for (i = 1; i <= 3; i++) {
                    largest = ""
                    kb = 0
                    for (pkg in apps) {
                        if (apps[pkg] > kb || (apps[pkg] == kb && kb > 0 && pkg < largest)) {
                            largest = pkg
                            kb = apps[pkg]
                        }
                    }
                    if (largest == "") break
                    print "app." i ".pkg=" largest
                    print "app." i ".kb=" kb
                    delete apps[largest]
                }
            }
        ' > "$tmp"
    [ -s "$tmp" ] && kfb_replace_file "$tmp" "$X/ctl/storage.detail" 0644
)

st_last() {
    mkdir -p "$VD/state" 2>/dev/null || true
    _sl_t="$ST_LAST.tmp.$$"
    { echo "time=$(date '+%F %T')"; echo "result=$1"; echo "op=$2"; echo "from=$3"; echo "to=$4"; echo "reason=$5"; } > "$_sl_t" 2>/dev/null && mv -f "$_sl_t" "$ST_LAST" || rm -f "$_sl_t" 2>/dev/null
    st_log "result: $1 $2 $3 -> $4 $5"
}

st_notify() { mkdir -p "$VD/state" 2>/dev/null || true; _sn_t="$ST_NOTIFY.tmp.$$"; echo "$*" > "$_sn_t" 2>/dev/null && mv -f "$_sn_t" "$ST_NOTIFY" || rm -f "$_sn_t" 2>/dev/null; st_notify_flush; }
st_notify_last() { st_notify "result $(sed -n 's/^result=//p' "$ST_LAST" | tr -cd 'a-z') $(sed -n 's/^op=//p' "$ST_LAST" | tr -cd 'a-z') $(sed -n 's/^from=//p' "$ST_LAST" | tr -cd '0-9') $(sed -n 's/^to=//p' "$ST_LAST" | tr -cd '0-9')"; }

st_notify_flush() {
    local message
    [ -f "$ST_NOTIFY" ] && [ -d "$X/ctl" ] && [ -f "$W/booted" ] || return 0
    { IFS= read -r message < "$ST_NOTIFY"; } 2>/dev/null || return 0
    if ctl_emit storage.notice "$message" 2>/dev/null; then
        rm -f "$ST_NOTIFY"
    fi
}

st_check() {
    st_num "$1" || { echo nan; return 1; }
    d=$(($1 - ST_IMG)); [ $d -lt 0 ] && d=$((-d))
    [ $d -ge 16 ] || { echo same; return 1; }
    if [ "$1" -lt "$ST_IMG" ]; then
        [ "$1" -ge "$ST_MIN" ] || { echo small; return 1; }
        return 0
    fi
    if st_isfat && [ "$1" -gt $ST_FATCAP ]; then echo fatlimit; return 1; fi
    [ "$1" -le $ST_HARDMAX ] || { echo toobig; return 1; }
    [ "$1" -le "$ST_MAX" ] || { echo nospace; return 1; }
    return 0
}

st_extend() {
    cur=$(st_img_mb); tgt=$1
    [ "$tgt" -gt "$cur" ] || return 0
    need=$((tgt - cur))
    # Verify host partition free space (keep at least 64 MB safety reserve) before writing
    free_kb=$(df -Pk "${SYSTEM_IMG%/*}" 2>/dev/null | awk 'NR==2{print $4}')
    case "$free_kb" in
        ''|*[!0-9]*) ;;
        *) [ $((free_kb / 1024)) -ge $((need + 64)) ] || { st_log "extend refused: only $((free_kb / 1024)) MB free, need $((need + 64)) MB"; return 1; } ;;
    esac
    # Extend in safe 16 MB chunks so FAT32 writes stay responsive and low-space errors fail early
    while [ "$cur" -lt "$tgt" ]; do
        step=$((tgt - cur))
        [ "$step" -gt 16 ] && step=16
        dd if=/dev/zero of="$SYSTEM_IMG" bs=1M seek=$cur count=$step conv=notrunc 2>/dev/null || return 1
        cur=$((cur + step))
    done
    [ "$(st_img_mb)" = "$tgt" ]
}

st_cut() {
    fk=$(st_fs_kb) || return 1
    [ -n "$fk" ] && [ "$fk" -le $(($1 * 1024)) ] || { st_log "cut to $1 MB refused: filesystem is $fk KB"; return 1; }
    [ "$(st_img_mb)" -gt "$1" ] || return 0
    truncate -s "${1}M" "$SYSTEM_IMG" 2>/dev/null || dd if=/dev/null of="$SYSTEM_IMG" bs=1M seek=$1 2>/dev/null
    [ "$(st_img_mb)" = "$1" ]
}

st_fsck() {
    f=$(st_tool e2fsck) || { st_log "no e2fsck"; return 9; }
    "$f" -f -y "$SYSTEM_IMG" >> "$ST_LOG" 2>&1; rc=$?
    if [ $rc -ge 4 ]; then echo "-- e2fsck -f -y rc=$rc, once more" >> "$ST_LOG"; "$f" -f -y "$SYSTEM_IMG" >> "$ST_LOG" 2>&1; rc=$?; fi
    echo "-- $(date '+%F %T') e2fsck -f -y rc=$rc" >> "$ST_LOG"
    [ $rc -lt 4 ]
}

st_state() { mkdir -p "$VD/state" 2>/dev/null || true; printf 'op=%s\nfrom=%s\nto=%s\nphase=%s\n' "$1" "$2" "$3" "$4" > "$ST_STATE.tmp" && mv -f "$ST_STATE.tmp" "$ST_STATE" && sync; }
st_lock() {
    mkdir -p "${ST_LOCK%/*}" 2>/dev/null || return 1
    pid_lock_acquire "$ST_LOCK" 5 1 atomic-dir "${1:-}" || return 1
    _st_owner=$_pl_me
}
st_unlock() {
    [ -z "${_st_owner:-}" ] || pid_lock_release "$ST_LOCK" "$_st_owner" 2>/dev/null || true
    _st_owner=
}
st_locked_by_other() {
    [ -d "$ST_LOCK" ] || return 1
    { IFS= read -r _st_lock_pid < "$ST_LOCK/pid"; } 2>/dev/null || return 0
    [ "$_st_lock_pid" != "${_st_owner:-}" ] && pid_alive "$_st_lock_pid"
}

st_needs_fill() {
    fk=$(st_fs_kb) || return 1
    ik=$(st_img_kb); [ -n "$ik" ] && [ $((ik - fk)) -gt 8192 ]
}
st_fill() {
    r=$(st_tool resize2fs) || return 1
    "$r" "$SYSTEM_IMG" >> "$ST_LOG" 2>&1
}

st_recover() {
    [ -f "$SYSTEM_IMG" ] || return 0
    # storage_mount holds this lock through loop attachment, including recovery.
    { IFS= read -r _st_lock_pid < "$ST_LOCK/pid"; } 2>/dev/null || return 1
    [ -n "${_st_owner:-}" ] && [ "$_st_lock_pid" = "$_st_owner" ] || return 1
    if st_mounted || [ -n "$(img_loops)" ]; then return 1; fi
    mkdir -p "$VD/state" "$VD/logs" 2>/dev/null
    [ -f "$ST_STATE" ] || [ -f "$ST_PENDING" ] || return 0
    if [ -f "$ST_STATE" ]; then
        op=$(sed -n 's/^op=//p' "$ST_STATE" | tr -cd 'a-z'); from=$(sed -n 's/^from=//p' "$ST_STATE" | tr -cd '0-9')
        to=$(sed -n 's/^to=//p' "$ST_STATE" | tr -cd '0-9'); ph=$(sed -n 's/^phase=//p' "$ST_STATE" | tr -cd 'a-z')
        st_log "interrupted $op $from -> $to MB (phase ${ph:-?}): recovering"
        type splash >/dev/null 2>&1 && splash "VeraDroid：正在检查存储空间，请稍候…" 36
        if ! st_num "$to" || ! st_num "$from"; then
            st_fsck; rm -f "$ST_STATE"; st_last failed "${op:-resize}" "$from" "$to" badstate
        elif [ "$ph" = check ]; then
            rm -f "$ST_STATE"; st_last rolledback "$op" "$from" "$to" interrupted
        elif ! st_fsck; then
            st_last failed "$op" "$from" "$to" fsck
            st_notify_last
            return 1
        elif [ "$op" = shrink ]; then
            fk=$(st_fs_kb)
            if [ -n "$fk" ] && [ "$fk" -le $((to * 1024)) ] && st_cut "$to"; then
                if ! st_fsck; then
                    st_last failed shrink "$from" "$(st_img_mb)" recover
                    st_notify_last
                    return 1
                fi
                rm -f "$ST_STATE"; st_last ok shrink "$from" "$to" finished-after-interruption
            else
                if st_needs_fill && ! { st_fill && st_fsck; }; then
                    st_last failed shrink "$from" "$(st_img_mb)" recover
                    st_notify_last
                    return 1
                fi
                rm -f "$ST_STATE"; st_last rolledback shrink "$from" "$(st_img_mb)" interrupted
            fi
        else
            rec_ok=1; rec_err=; rec_fill_failed=0
            cur_mb=$(st_img_mb)
            if [ "${cur_mb:-0}" -lt "$to" ]; then
                kf=$(df -kP /mnt/onboard 2>/dev/null | awk 'NR == 2 { printf "%d", $4 / 1024 }')
                if [ $((to - cur_mb + ST_KEEP)) -gt "${kf:-0}" ]; then
                    st_log "grow recovery: only ${kf:-0} MB free, need $((to - cur_mb + ST_KEEP)) MB"
                    rec_ok=0; rec_err=nospace
                elif ! st_extend "$to"; then
                    st_log "grow recovery: could not extend image to $to MB"
                    rec_ok=0; rec_err=extend
                fi
            fi
            if st_needs_fill; then
                if ! st_fill; then
                    st_log "grow recovery: resize2fs failed"
                    rec_ok=0; rec_err=${rec_err:-resize}; rec_fill_failed=1
                fi
                if ! st_fsck; then
                    st_log "grow recovery: filesystem check after resize failed"
                    rec_ok=0; rec_err=fsck
                fi
            fi
            fk=$(st_fs_kb || echo 0)
            fs_mb=$((fk / 1024))
            cur_mb=$(st_img_mb || echo 0)
            if [ "$rec_ok" = 1 ] && [ "$fk" -gt 0 ] && [ "${cur_mb:-0}" -ge "$to" ] &&
                [ "$fs_mb" -ge $((to - 8)) ] && ! st_needs_fill; then
                rm -f "$ST_STATE"; st_last ok grow "$from" "$fs_mb" finished-after-interruption
            else
                st_last failed grow "$from" "$fs_mb" "${rec_err:-recover}"
                st_notify_last
                if [ "$rec_err" = fsck ] || [ "$rec_fill_failed" = 1 ] || [ "$fk" -le 0 ] || st_needs_fill; then
                    return 1
                fi
                # Retry this marker on the next boot before processing another grow.
                return 0
            fi
        fi
        st_notify_last
    fi
    if [ -f "$ST_PENDING" ] && [ "${ST_START:-}" = 1 ]; then
        to=$(cat "$ST_PENDING") || return 0
        if ! st_num "$to" || [ "$to" -gt "$ST_HARDMAX" ] ||
                { st_isfat && [ "$to" -gt "$ST_FATCAP" ]; }; then
            rm -f "$ST_PENDING"
            return 0
        fi
        # Normalize decimal strings before using them in shell arithmetic.
        while [ "${to#0}" != "$to" ]; do to=${to#0}; done
        to=${to:-0}
        st_calc
        st_num "$ST_IMG" || return 1
        if [ "$ST_IMG" -ge "$to" ]; then
            rm -f "$ST_PENDING"
            return 0
        fi
        [ "$to" -le "$ST_MAX" ] && [ "$ST_KFREE" -ge $((to - ST_IMG + ST_KEEP)) ] ||
            { st_log "pending grow deferred: insufficient free space"; return 0; }
        st_battery_ok || { st_log "pending grow deferred: battery low"; return 0; }
        st_tool resize2fs >/dev/null && st_tool e2fsck >/dev/null || return 0
        from=$ST_IMG
        st_log "pending grow $from -> $to MB"
        type splash >/dev/null 2>&1 && splash "VeraDroid：正在扩大存储空间，请稍候…" 36
        st_state grow "$from" "$to" extend || return 1
        if st_fsck && st_extend "$to" && st_fill && st_fsck; then
            sync
            rm -f "$ST_PENDING"
            st_last ok grow "$from" "$to" auto; st_notify "grown $from $to"
        else
            st_last failed grow "$from" "$to" offline
            if ! { st_cut "$from" && st_fsck; }; then
                st_notify_last
                return 1
            fi
        fi
        rm -f "$ST_STATE"
    fi
    return 0
}

st_request() {
    [ -f "$SYSTEM_IMG" ] || { echo "ok=0"; echo "error=shared"; return 0; }
    st_num "$1" || { echo "ok=0"; echo "error=nan"; return 0; }
    [ -d "$ST_LOCK" ] && st_locked_by_other && { echo "ok=0"; echo "error=busy"; return 0; }
    st_tool resize2fs >/dev/null && st_tool e2fsck >/dev/null || { echo "ok=0"; echo "error=notool"; return 0; }
    st_calc
    e=$(st_check "$1")
    if [ -n "$e" ]; then
        echo "ok=0"; echo "error=$e"; echo "min=$ST_MIN"; echo "max=$ST_MAX"; echo "image=$ST_IMG"
        st_log "resize $ST_IMG -> $1 MB refused: $e"
        return 0
    fi
    from=$ST_IMG
    st_battery_ok || { echo "ok=0"; echo "error=battery"; st_log "offline resize refused: battery low"; return 0; }
    [ -f "$VD/boot/resize.sh" ] || { echo "ok=0"; echo "error=notool"; return 0; }
    ( cd / && setsid sh "$VD/boot/resize.sh" "$1" ) </dev/null >/dev/null 2>&1 &
    echo "ok=1"; echo "mode=offline"; echo "from=$from"; echo "to=$1"
}

st_auto_tick() {
    [ -f "$SYSTEM_IMG" ] || return 0
    st_notify_flush
    st_auto_on || return 0
    [ -d "$ST_LOCK" ] && return 0
    [ -f "$ST_PENDING" ] && return 0
    f=$(df -kP "$SYS" 2>/dev/null | awk 'NR == 2 { printf "%d", $4 / 1024 }')
    st_num "$f" || return 0
    [ "$f" -lt $ST_LOW ] || { rm -f "$W/st.full"; return 0; }
    if [ -f "$W/st.wait" ]; then
        now=$(cut -d. -f1 /proc/uptime); [ $((now - $(cat "$W/st.wait" 2>/dev/null || echo 0))) -lt 600 ] && return 0
        rm -f "$W/st.wait"
    fi
    st_tool resize2fs >/dev/null || return 0
    st_calc
    to=$((ST_IMG + ST_STEP)); [ $to -le $ST_MAX ] || to=$ST_MAX
    if [ $((to - ST_IMG)) -lt 64 ]; then
        [ -f "$W/st.full" ] || { touch "$W/st.full"; st_log "auto: image low ($f MB free) but cannot grow"; st_notify "full $ST_CAP"; }
        return 0
    fi
    printf '%s\n' "$to" > "$ST_PENDING.tmp.$$" && mv -f "$ST_PENDING.tmp.$$" "$ST_PENDING" ||
        { rm -f "$ST_PENDING.tmp.$$"; return 0; }
    st_notify "pending $to"
}

st_cmd() {
    case "$1" in
    info)   _st_tmp=$(mktemp "$W/storage.XXXXXX") || return 0
            if st_info > "$_st_tmp" 2>/dev/null; then
                kfb_replace_file "$_st_tmp" "$X/ctl/storage" 0644 || rm -f "$_st_tmp"
            else
                rm -f "$_st_tmp"
            fi ;;
    detail) st_detail ;;
    resize) rm -f "$X/ctl/storage.result"
            st_request "$2" 2>/dev/null | kfb_atomic_write "$X/ctl/storage.result" 0644
            st_cmd info ;;
    auto)   case "$2" in on|1) v=1 ;; off|0) v=0 ;; *) return 0 ;; esac
            touch "$SYS/settings.conf"
            grep -v "^STORAGE_AUTO=" "$SYS/settings.conf" > "$SYS/settings.conf.tmp" 2>/dev/null
            echo "STORAGE_AUTO=$v" >> "$SYS/settings.conf.tmp"; mv -f "$SYS/settings.conf.tmp" "$SYS/settings.conf"
            [ "$v" = 0 ] && rm -f "$ST_PENDING"
            st_log "auto grow $v"; st_cmd info ;;
    esac
}
