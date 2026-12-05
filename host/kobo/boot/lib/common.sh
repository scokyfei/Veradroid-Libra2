# SPDX-License-Identifier: GPL-3.0-or-later
# Common definitions for VeraDroid on Kobo Libra 2.

pid_lock_acquire() {
    # $1 = lock path, $2 = retry limit, $3 = empty-lock grace, $4 = publication mode, $5 = optional owner.
    _pl_me=
    read -r _pl_me _pl_rest 2>/dev/null < /proc/self/stat || _pl_me=$$
    _pl_me=${5:-${_pl_me:-$$}}
    _pl_tries=0
    _pl_empty=0
    while [ "$_pl_tries" -lt "$2" ]; do
        if [ "${4:-}" = atomic-dir ]; then
            if [ ! -d "$1" ] && (
                _pl_stage=$(mktemp -d "$1.tmp.XXXXXX") || exit 1
                _pl_name=${1##*/}
                trap 'rm -rf "$_pl_stage"' 0
                # Move under the parent using the final basename. rename cannot
                # replace an existing non-empty lock directory on this filesystem.
                mkdir "$_pl_stage/$_pl_name" &&
                    printf '%s\n' "$_pl_me" > "$_pl_stage/$_pl_name/pid" &&
                    mv -f "$_pl_stage/$_pl_name" "${1%/*}/"
            ) 2>/dev/null; then
                return 0
            fi
        elif mkdir "$1" 2>/dev/null; then
            if (
                cd "$1" || exit 1
                # Publish a complete PID atomically so readers never see a partial write.
                _pl_tmp=$(mktemp "$1.pid.XXXXXX") || exit 1
                printf '%s\n' "$_pl_me" > "$_pl_tmp" &&
                    [ ! -e pid ] && ln "$_pl_tmp" pid
                _pl_rc=$?
                rm -f "$_pl_tmp"
                exit "$_pl_rc"
            ) 2>/dev/null; then
                return 0
            fi
            rmdir "$1" 2>/dev/null || true
        fi
        if [ -s "$1/pid" ]; then _pl_empty=0; else _pl_empty=$((_pl_empty + 1)); fi
        _pl_tries=$((_pl_tries + 1))
        if (
            # Pin the directory while reading/removing its PID. rmdir can only
            # remove an empty directory, even if another caller reclaimed it.
            cd "$1" || exit 0
            _pl_owner=$(cat pid 2>/dev/null) || _pl_owner=
            case "$_pl_owner" in
                '') [ "$_pl_empty" -ge "$3" ] || exit 1 ;;
                *[!0-9]*|0) ;;
                *) pid_alive "$_pl_owner" && exit 1 ;;
            esac
            rm -f pid && rmdir "$1"
        ) 2>/dev/null; then
            _pl_empty=0
            continue
        fi
        usleep 100000 2>/dev/null || sleep 0.1 2>/dev/null || sleep 1
    done
    return 1
}

pid_lock_release() (
    cd "$1" 2>/dev/null || exit 0
    _pl_owner=$(cat pid 2>/dev/null) || _pl_owner=
    if [ "$_pl_owner" = "$2" ] || { [ -z "$_pl_owner" ] && [ "${3:-}" = allow-empty ]; }; then
        rm -f pid && rmdir "$1"
    fi
)

safe_path_no_symlink() {
    case "$2" in /*) return 1 ;; esac
    # Walk the absolute base as well, so a symlink in its parents is rejected.
    case "$1" in
        /*) sp_rest=${1#/}/$2 ;;
        *)  sp_rest=${PWD#/}/$1/$2 ;;
    esac
    sp_path=
    while [ -n "$sp_rest" ]; do
        sp_part=${sp_rest%%/*}
        case "$sp_rest" in */*) sp_rest=${sp_rest#*/} ;; *) sp_rest= ;; esac
        case "$sp_part" in
            ''|.) continue ;;
            ..) return 1 ;;
        esac
        sp_path=$sp_path/$sp_part
        [ ! -L "$sp_path" ] || return 1
    done
}

# Install a fully-written temp file at <dest>. A symlink or a directory planted
# at <dest> is removed first: mv -f would otherwise move the temp file *inside* a
# directory (or follow a symlink to one) instead of replacing the entry itself.
kfb_replace_file() { # <tmp> <dest> [mode]
    chmod "${3:-0644}" "$1" || { rm -rf "$1"; return 1; }
    if [ -L "$2" ] || [ -d "$2" ]; then
        rm -rf "$2" || { rm -rf "$1"; return 1; }
    fi
    mv -f "$1" "$2" || { rm -rf "$1"; return 1; }
    return 0
}

# Publish a complete file in a 1777 $X/ (or $X/ctl/) without ever following a
# symlink planted at <dest>: $W and $X are on the same tmpfs, so mv -f is an
# atomic POSIX rename(2) that replaces the directory entry itself.
kfb_atomic_write() { # <dest> [mode]  (content on stdin)
    _kfb_tmp=$(mktemp "$W/kfb.XXXXXX") || return 1
    if ! cat > "$_kfb_tmp"; then
        rm -f "$_kfb_tmp"
        return 1
    fi
    kfb_replace_file "$_kfb_tmp" "$1" "${2:-0644}" || return 1
    return 0
}

# Update $X/lasttouch without following a symlink or changing a foreign file.
# A root-owned regular file is touched in place; anything else is replaced by
# a fresh $W-staged file through an atomic rename.
kfb_touch_lasttouch() {
    if [ -f "$X/lasttouch" ] && [ ! -L "$X/lasttouch" ] &&
        [ "$(stat -c '%u' "$X/lasttouch" 2>/dev/null)" = 0 ]; then
        touch "$X/lasttouch" 2>/dev/null || true
        return 0
    fi
    _kfb_lt=$(mktemp "$W/lt.XXXXXX") || return 0
    kfb_replace_file "$_kfb_lt" "$X/lasttouch" 0644
    return 0
}

# Install the screensaver / boot-splash gate as a root-owned 0644 regular file.
# Existing foreign files, symlinks and directories are replaced atomically.
kfb_sleep_flag_set() {
    [ -d "$X/ctl" ] && [ ! -L "$X/ctl" ] || return 0
    _kfb_sf=$(mktemp "$W/sleep.XXXXXX") || return 1
    chown 0:0 "$_kfb_sf" || { rm -f "$_kfb_sf"; return 1; }
    kfb_replace_file "$_kfb_sf" "$X/ctl/sleep" 0644
}

[ "${VD_COMMON_HELPERS_ONLY:-0}" = 1 ] && return 0

PATH=/usr/bin:/bin:/usr/sbin:/sbin:$PATH; export PATH

VD=${VD:-/mnt/onboard/.adds/Veradroid-Libra2}
SYS=${SYS:-$VD/sys}
SYSTEM_IMG=${SYSTEM_IMG:-$VD/veradroid-sys.img}
W=/tmp/veradroid
R=$SYS/rootfs
X=$W/kfb
FZ=$W/freezer/vd
LOG=$W/veradroid.log
FB=/sys/class/graphics/fb0
DOCS_DIR=/mnt/onboard/Documents
KLIB_MP=/kindle_library

# Publish a complete VeraHome-owned trigger into the sticky ctl directory.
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
        kfb_replace_file "$tmp" "$X/ctl/$1" "$mode" && return 0
    rm -f "$tmp"
    return 1
}

[ -f "$VD/boot/lib/kobo.sh" ] && . "$VD/boot/lib/kobo.sh"

# ART virtual address layout: legacy 0.8.7+ images set ro.vd.artbase=0x30000000.
vd_art_stack() {
    case "$(uname -r)" in 3.*|4.1.*) ;; *) return 0 ;; esac
    if grep -q '^ro.vd.artbase=' "${1:-$R/system/build.prop}" 2>/dev/null; then
        ulimit -s 8192 2>/dev/null
    else
        ulimit -s unlimited 2>/dev/null
    fi
}
vd_art_stack

LOOPOPT=rw,noatime
loop_mount() { # img dir
    # LOOP_COMMIT (ext4 commit=, seconds) only ever goes to an ext4 mount. Keep
    # the ext2 fallback commit-free as a forward-looking guard: ext2 has no
    # journal, and mount(8) rejects the option, so passing it there would break
    # the recovery fallback.
    _lm_ext4_opt=$LOOPOPT
    case "${LOOP_COMMIT:-}" in ''|*[!0-9]*|0) ;; *) _lm_ext4_opt="$LOOPOPT,commit=$LOOP_COMMIT" ;; esac
    mount -t ext4 -o loop,$_lm_ext4_opt "$1" "$2" 2>/dev/null && return 0
    if [ "$_lm_ext4_opt" != "$LOOPOPT" ]; then
        mount -t ext4 -o loop,$LOOPOPT "$1" "$2" 2>/dev/null && return 0
    fi
    for d in /dev/loop[0-9]* /dev/loop/[0-9]*; do
        [ -b "$d" ] || continue
        losetup "$d" >/dev/null 2>&1 && continue
        losetup "$d" "$1" 2>/dev/null || continue
        if mount -t ext4 -o $_lm_ext4_opt "$d" "$2" 2>/dev/null; then return 0; fi
        if [ "$_lm_ext4_opt" != "$LOOPOPT" ] &&
            mount -t ext4 -o $LOOPOPT "$d" "$2" 2>/dev/null; then return 0; fi
        if mount -t ext2 -o $LOOPOPT "$d" "$2" 2>/dev/null; then return 0; fi
        losetup -d "$d" 2>/dev/null
    done
    return 1
}

img_loops() {
    base=${SYSTEM_IMG##*/}
    for b in /sys/block/loop*/loop/backing_file; do
        case "$(cat "$b" 2>/dev/null)" in *"$base") d=${b%/loop/backing_file}; echo "${d##*/}" ;; esac
    done
}

loop_dev() {
    n=${1#loop}
    [ -b /dev/loop$n ] && echo /dev/loop$n || echo /dev/loop/$n
}

e2fsck_bin() {
    for b in "$VD/bin/e2fsck" /sbin/e2fsck /usr/sbin/e2fsck; do
        [ -x "$b" ] && { echo "$b"; return 0; }
    done
    return 1
}

storage_mount() (
    [ -f "$SYSTEM_IMG" ] || return 0
    if type st_lock >/dev/null 2>&1; then
        st_lock || return 1
        trap 'st_unlock' 0
    fi
    if grep -q " $SYS " /proc/mounts; then return 0; fi
    mkdir -p "$SYS" "$VD/logs" 2>/dev/null || true
    i=0
    while [ -n "$(img_loops)" ]; do
        for l in $(img_loops); do losetup -d "$(loop_dev $l)" 2>/dev/null; done
        [ -z "$(img_loops)" ] && break
        i=$((i + 1))
        [ $i -ge 25 ] && { t "storage: system image still attached to $(img_loops | tr '\n' ' ')"; return 1; }
        usleep 200000
    done
    ef=$(e2fsck_bin 2>/dev/null || true)
    if type st_recover >/dev/null 2>&1; then
        st_recover || return 1
    fi
    if [ -n "$ef" ]; then
        rc=0
        "$ef" -p "$SYSTEM_IMG" >"$VD/logs/fsck.log" 2>&1 || rc=$?
        if [ $rc -ge 4 ]; then
            echo "-- e2fsck -p rc=$rc, retry with -y" >>"$VD/logs/fsck.log"
            rc=0
            "$ef" -y "$SYSTEM_IMG" >>"$VD/logs/fsck.log" 2>&1 || rc=$?
        fi
        echo "-- $(date) e2fsck rc=$rc" >>"$VD/logs/fsck.log"
        if [ "$rc" -ge 4 ]; then
            t "storage: e2fsck failed (rc=$rc); refusing to mount $SYSTEM_IMG"
            return 1
        fi
    fi
    loop_mount "$SYSTEM_IMG" "$SYS" || return 1
)

sys_holders_kill() {
    sk_anc=" $$ "; sk_p=$$
    while [ -n "$sk_p" ] && [ "$sk_p" -gt 1 ] 2>/dev/null; do
        read -r sk_l < /proc/$sk_p/stat 2>/dev/null || break
        sk_l=${sk_l##*) }; set -- $sk_l; sk_p=$2; sk_anc="$sk_anc$sk_p "
    done
    sk_k=
    for sk_d in /proc/[0-9]*; do
        sk_p=${sk_d#/proc/}
        case "$sk_anc" in *" $sk_p "*) continue ;; esac
        [ -r "$sk_d/cmdline" ] || continue
        sk_c=$(tr '\000' ' ' < $sk_d/cmdline 2>/dev/null) || continue
        case "$sk_c" in *"$VD/boot/"*|sleep\ *|usleep\ *|/bin/sleep\ *) ;; *) continue ;; esac
        ls -l $sk_d/cwd $sk_d/root $sk_d/fd 2>/dev/null | grep -q -- "-> $SYS\(/\|\$\)" || continue
        kill -9 "$sk_p" 2>/dev/null && sk_k="$sk_k $sk_p:$(echo "$sk_c" | cut -c1-60)"
    done
    [ -n "$sk_k" ] && t "stop: killed leftover processes holding $SYS:$sk_k"
    return 0
}

storage_umount() {
    awk -v d="$SYS" 'index($2, d "/") == 1 {print length($2), $2}' /proc/mounts | sort -rn | while read _ m; do
        umount -l "$m" 2>/dev/null || true
    done
    dev=$(awk -v m="$SYS" '$2==m {print $1}' /proc/mounts | tail -1)
    [ -n "$dev" ] || {
        for l in $(img_loops); do losetup -d "$(loop_dev $l)" 2>/dev/null || true; done
        return 0
    }
    i=0
    while ! umount "$SYS" 2>/dev/null; do
        awk -v d="$SYS" 'index($2, d "/") == 1 {print length($2), $2}' /proc/mounts | sort -rn | while read _ m; do
            umount -l "$m" 2>/dev/null || true
        done
        i=$((i + 1)); [ $i -ge 25 ] && break
        usleep 200000
    done
    if awk -v m="$SYS" '$2 == m { found = 1 } END { exit !found }' /proc/mounts; then
        t "storage: $SYS still busy, left mounted"
        return 1
    fi
    case "$dev" in /dev/loop*) losetup -d "$dev" 2>/dev/null || true ;; esac
    for l in $(img_loops); do losetup -d "$(loop_dev $l)" 2>/dev/null || true; done
    return 0
}

# FBInk discovery (prefer bundled Kobo fbink or KOReader's fbink)
FBINK=
fbink_probe() {
    if [ -n "$FBINK" ] && [ -x "$FBINK" ]; then
        "$FBINK" -e >/dev/null 2>&1 && return 0
        FBINK=
    fi
    for f in "$VD/bin/fbink" /mnt/onboard/.adds/koreader/fbink /usr/bin/fbink; do
        [ -x "$f" ] || continue
        if "$f" -e >/dev/null 2>&1; then
            FBINK=$f
            return 0
        fi
    done
    return 1
}
fbink_probe || true

KFONT=
for f in "$VD/fonts/LXGWWenKai-Regular.ttf" /mnt/onboard/fonts/LXGWWenKai-Regular.ttf /usr/local/Trolltech/QtEmbedded-4.6.2-arm/lib/fonts/KoboNickel.ttf; do
    [ -f "$f" ] && KFONT=$f && break
done

[ -f "$VD/boot/lib/progress.sh" ] && . "$VD/boot/lib/progress.sh"
[ -f "$VD/boot/lib/lock.sh" ] && . "$VD/boot/lib/lock.sh"
[ -f "$VD/boot/lib/saver.sh" ] && . "$VD/boot/lib/saver.sh"

t() {
    read -r _tu _ < /proc/uptime 2>/dev/null || _tu=0
    echo "[$(date +%H:%M:%S) up=$_tu] $*"
}
alive() {
    { IFS= read -r _al_p < "$1"; } 2>/dev/null || return 1
    pid_alive "$_al_p"
}

pid_alive() {
    case "$1" in ''|0|*[!0-9]*) return 1 ;; esac
    kill -0 "$1" 2>/dev/null || return 1
    { IFS= read -r _al_stat < "/proc/$1/stat"; } 2>/dev/null || return 1
    case "${_al_stat##*) }" in Z*|X*) return 1 ;; esac
    return 0
}
log_release() { :; }

log_persist() (
    [ -f "$LOG" ] || exit 0
    mkdir -p "$VD/logs" || exit 1
    lp_tmp=$(mktemp "$VD/logs/veradroid.log.XXXXXX") || exit 1
    trap 'rm -f "$lp_tmp"' 0
    tail -c 262144 "$LOG" > "$lp_tmp" && mv -f "$lp_tmp" "$VD/logs/veradroid.log"
)

vd_timeout_init() {
    if [ -z "${VD_TMO_STYLE:-}" ]; then
        if timeout 5 true 2>/dev/null; then VD_TMO_STYLE=new
        elif timeout -t 5 true 2>/dev/null; then VD_TMO_STYLE=old
        else VD_TMO_STYLE=none; fi
    fi
}

vd_timeout() {
    vt_s=$1; shift
    vd_timeout_init
    case $VD_TMO_STYLE in new) timeout "$vt_s" "$@" ;; old) timeout -t "$vt_s" "$@" ;; *) "$@" ;; esac
}

epd_send() {
    [ -p "$X/epd.fifo" ] && alive "$W/epd.pid" || return 1
    vd_timeout_init
    [ "$VD_TMO_STYLE" != none ] || return 1
    vd_timeout 2 sh -c 'printf "%s\n" "$1" > "$2"' _ "$*" "$X/epd.fifo" 2>/dev/null
}

vd_in() {
    p=$(cat $W/pid 2>/dev/null)
    if ! { [ -n "$p" ] && kill -0 "$p" 2>/dev/null; }; then
        p=$P
        if ! { [ -n "$p" ] && kill -0 "$p" 2>/dev/null; }; then return 1; fi
    fi
    P=$p
    echo "chroot /proc/$p/root"
}

splash() {
    [ -x "$FBINK" ] && [ -f "$KFONT" ] && "$FBINK" -q -c -m -M -t "regular=$KFONT,px=${2:-44}" "$1" 2>/dev/null
}

upload_dir_fix() {
    ud=$SYS/data/media/0/.upload
    safe_path_no_symlink "$SYS/data" media/0/.upload || return 1
    [ -d "$SYS/data" ] || return 0
    if [ -e "$ud" ] && [ ! -d "$ud" ]; then rm -f "$ud"; fi
    mkdir -p "$ud" 2>/dev/null
    chmod 777 "$SYS/data/media" "$SYS/data/media/0" "$ud" 2>/dev/null
    [ -d "$ud" ]
}

mounts_under() {
    awk -v d="${1%/}" -v self="${2:-0}" '($2 == d && self == 1) || index($2, d "/") == 1 { f = 1 } END { exit !f }' /proc/mounts && return 0
    mounts_under_ns "$1" "${2:-0}"
}

mounts_under_ns() {
    for mu_p in $(cat $W/pid 2>/dev/null); do
        [ -r /proc/$mu_p/mounts ] || continue
        awk -v d="${1%/}" -v self="${2:-0}" -v r="$R" -v sd="$SYS/data" '
            function hit(h) { return (h == d && self == 1) || index(h, d "/") == 1 }
            { m = $2; if (m == "/") m = ""
              if (hit(r m)) f = 1
              if (m == "/data" || index(m, "/data/") == 1) { if (hit(sd substr(m, 6))) f = 1 } }
            END { exit !f }' /proc/$mu_p/mounts && return 0
    done
    return 1
}

klib_link() {
    kl_m=$1/media/0; kl=$kl_m/KindleLibrary
    mkdir -p "$kl_m" 2>/dev/null || return 1
    if [ -L "$kl" ]; then
        [ "$(readlink "$kl")" = "$KLIB_MP" ] && return 0
        rm -f "$kl"
    elif [ -d "$kl" ]; then
        if mounts_under "$kl" 1; then t "klib: $kl is still a mount point"; return 1; fi
        rmdir "$kl" 2>/dev/null || mv "$kl" "$kl.stray-$(date +%Y%m%d-%H%M%S)" || return 1
    elif [ -e "$kl" ]; then
        mv "$kl" "$kl.stray-$(date +%Y%m%d-%H%M%S)" || return 1
    fi
    ln -s "$KLIB_MP" "$kl"
}

docs_list() {
    [ -d "$DOCS_DIR" ] || return 0
    ( cd "$DOCS_DIR/.." 2>/dev/null && find Documents -type f 2>/dev/null ) | sort
}
docs_snapshot() { docs_list > $W/docs.before 2>/dev/null; }
docs_verify() {
    [ -s "$1" ] || return 0
    dv_m=$W/docs.missing; : > $dv_m
    while IFS= read -r f; do [ -e "$DOCS_DIR/../$f" ] || printf '%s\n' "$f" >> $dv_m; done < "$1"
    [ -s $dv_m ] || return 0
    t "!!! DOCUMENTS LOSS: $(wc -l < $dv_m | tr -d ' ') files missing ($2)"
    return 1
}

userstore_check() {
    uc_mode=${1:-stop}; uc_bad=
    if [ "$uc_mode" = stop ]; then
        uc_m=$(awk -v d="$SYS" '$2 == d || index($2, d "/") == 1 { n++ } END { print n + 0 }' /proc/mounts)
        [ "$uc_m" -gt 0 ] && uc_bad="$uc_bad mounts-under-sys=$uc_m"
        uc_l=$(img_loops | tr '\n' ' '); [ -n "$uc_l" ] && uc_bad="$uc_bad loop-still-attached=$uc_l"
    fi
    uc_line="[$(date '+%F %T') up=$(cut -d' ' -f1 /proc/uptime)] after $uc_mode: ${uc_bad:-clean}"
    t "$uc_line"
    mkdir -p "$VD/logs" 2>/dev/null
    echo "$uc_line" >> "$VD/logs/last-stop.log" 2>/dev/null
    [ -z "$uc_bad" ]
}
