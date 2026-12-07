# SPDX-License-Identifier: GPL-3.0-or-later
# Container lifecycle for VeraDroid on Kobo Libra 2:
#   - Private mount namespace via `busybox unshare -m` + `pivot_init` into $R
#   - Shared host network (HOSTNS=1 / androidboot.vdhostnet=1)
#   - Out-of-tree /dev/binder bound into container /dev/binder

input_find() { # $1 = regex matching N: Name=...
    awk -v pat="$1" '/^N: Name=/ { m = ($0 ~ pat) }
        m && /^H: Handlers=/ { for (i = 1; i <= NF; i++) if (match($i, /event[0-9]+$/)) { print "/dev/input/" substr($i, RSTART); exit } }' /proc/bus/input/devices
}

touch_setup() {
    # Physical keys on Kobo Libra 2 (gpio-keys) are grabbed & mapped by veradroid-input (--keydev).
    KFB_KEYS=
    export KFB_KEYS
}

# PackageManager records the app ID as userId (or sharedUserId for a shared UID).
verahome_uid() {
    local packages
    packages=$SYS/data/system/packages.xml
    if [ ! -f "$packages" ]; then
        packages=$packages.bak
        if [ ! -f "$packages" ]; then
            # Same exact package-name lookup as webadmin.sh during an XML rewrite.
            awk '$1 == "com.veradroid.home" && $2 ~ /^[0-9]+$/ && $2 > 0 { print $2; exit }' \
                "$SYS/data/system/packages.list" 2>/dev/null
            return
        fi
    fi
    awk '
        /<package[[:space:]]/ && /[[:space:]]name="com[.]veradroid[.]home"/ {
            if (match($0, /[[:space:]](userId|sharedUserId)="[0-9]+"/)) {
                uid = substr($0, RSTART, RLENGTH)
                sub(/^[^"]*"/, "", uid)
                sub(/"$/, "", uid)
                if (uid + 0 > 0) print uid + 0
            }
            exit
        }
    ' "$packages" 2>/dev/null
}

cmd_fifo_permissions() {
    local vh_uid uid_tmp trigger entry e_uid cmd_uid cmd_gid cmd_mode cached_uid
    [ -p "$X/ctl/cmd" ] && [ ! -L "$X/ctl/cmd" ] &&
        [ "$(stat -c %u "$X/ctl/cmd" 2>/dev/null)" = 0 ] || return 1
    # A listener (re)start can overlap a freshly published first-boot request.
    if [ "$1" != listen ]; then
        for trigger in "$X"/ctl/act.* "$X/ctl/app" "$X/ctl/lock.reset" \
                       "$X"/ctl/notice.* "$X/ctl/storage.notice"; do
            [ -f "$trigger" ] && [ ! -L "$trigger" ] || continue
            if [ "$(stat -c '%u' "$trigger" 2>/dev/null)" = 0 ]; then
                rm -f "$trigger" || return 1
            fi
        done
    fi
    vh_uid=$(verahome_uid)
    # packages.xml is rewritten by PackageManager on install/update; during that
    # window verahome_uid is empty. Trust the root-owned cache instead of blinding
    # VeraHome (or reopening ctl to 1777) on listen/booted.
    if [ -z "$vh_uid" ] && { [ "$1" = listen ] || [ "$1" = booted ]; }; then
        cached_uid=
        if [ -f "$W/verahome.uid" ] && [ ! -L "$W/verahome.uid" ] &&
            [ "$(stat -c '%u' "$W/verahome.uid" 2>/dev/null)" = 0 ]; then
            { IFS= read -r cached_uid < "$W/verahome.uid"; } 2>/dev/null || cached_uid=
        fi
        case "$cached_uid" in
            ''|*[!0-9]*) ;;
            *) [ "$cached_uid" -gt 0 ] 2>/dev/null && vh_uid=$cached_uid ;;
        esac
    fi
    if [ -n "$vh_uid" ]; then
        # $X/ctl is private to root and VeraHome only. Tighten the directory before the sweep so a
        # process that raced the first-boot 1777 window can no longer add entries while we clean up.
        if [ -d "$X/ctl" ] && [ ! -L "$X/ctl" ]; then
            chown "$vh_uid:$vh_uid" "$X/ctl" && chmod 0700 "$X/ctl" || return 1
            for entry in "$X/ctl"/* "$X/ctl"/.[!.]* "$X/ctl"/..?*; do
                [ -e "$entry" ] || [ -L "$entry" ] || continue
                # Never remove the authenticated root-owned command FIFO.
                [ "$entry" != "$X/ctl/cmd" ] || continue
                if [ -L "$entry" ]; then
                    rm -rf "$entry" || return 1
                    continue
                fi
                e_uid=$(stat -c '%u' "$entry" 2>/dev/null)
                case "$e_uid" in
                    0|"$vh_uid") ;;
                    *) rm -rf "$entry" || return 1 ;;
                esac
            done
        fi
        # $X/home is VeraHome's private dir: only its own regular files (act.ack, fg) may exist.
        # A symlink, a FIFO planted at fg, a directory or a foreign-owned file is removed.
        if [ -d "$X/home" ] && [ ! -L "$X/home" ]; then
            chown "$vh_uid:$vh_uid" "$X/home" && chmod 0700 "$X/home" || return 1
            for entry in "$X/home"/* "$X/home"/.[!.]* "$X/home"/..?*; do
                [ -e "$entry" ] || [ -L "$entry" ] || continue
                if [ -L "$entry" ] || [ ! -f "$entry" ] ||
                    [ "$(stat -c '%u' "$entry" 2>/dev/null)" != "$vh_uid" ]; then
                    rm -rf "$entry" || return 1
                fi
            done
        fi
        # Secure the FIFO only after the directories are private. If it already has the final
        # 0:$vh_uid 0660 mode, do not bounce it through 0600 (HostLink.cmd would see EACCES).
        cmd_uid=$(stat -c '%u' "$X/ctl/cmd" 2>/dev/null)
        cmd_gid=$(stat -c '%g' "$X/ctl/cmd" 2>/dev/null)
        cmd_mode=$(stat -c '%a' "$X/ctl/cmd" 2>/dev/null)
        if [ "$cmd_uid" != 0 ] || [ "$cmd_gid" != "$vh_uid" ] ||
            { [ "$cmd_mode" != 660 ] && [ "$cmd_mode" != 0660 ]; }; then
            chmod 0600 "$X/ctl/cmd" || return 1
        fi
        chown "0:$vh_uid" "$X/ctl/cmd" && chmod 0660 "$X/ctl/cmd" || return 1
        uid_tmp=$(mktemp "$W/verahome.uid.XXXXXX") || return 1
        printf '%s\n' "$vh_uid" > "$uid_tmp" && chmod 0644 "$uid_tmp" &&
            mv -f "$uid_tmp" "$W/verahome.uid" && return 0
        rm -f "$uid_tmp"
        return 1
    elif { [ "$1" = prepare ] || [ "$1" = listen ]; } && [ ! -f "$W/boot_completed" ] &&
        [ ! -e "$SYS/data/system/packages.xml" ] &&
        [ ! -e "$SYS/data/system/packages.xml.bak" ] &&
        [ ! -s "$SYS/data/system/packages.list" ]; then
        rm -f "$W/verahome.uid" && chmod 0666 "$X/ctl/cmd" || return 1
        # First boot: VeraHome's uid is not known yet, so it must still be able to create act.ack in $X/home
        # and publish settings.new / delete its triggers in $X/ctl. after_boot calls
        # cmd_fifo_permissions booted, which sweeps and tightens both to 0700 $vh_uid:$vh_uid.
        [ ! -d "$X/ctl" ] || [ -L "$X/ctl" ] || { chmod 1777 "$X/ctl" || return 1; }
        [ ! -d "$X/home" ] || [ -L "$X/home" ] || { chmod 1777 "$X/home" || return 1; }
    else
        rm -f "$W/verahome.uid" || return 1
        chown 0:0 "$X/ctl/cmd" && chmod 0600 "$X/ctl/cmd" || return 1
        # UID unavailable: ctl is root-only but readable/traversable so VeraHome can keep
        # watching status/settings; nothing but root may write into it.
        if [ -d "$X/ctl" ] && [ ! -L "$X/ctl" ]; then
            chown 0:0 "$X/ctl" && chmod 0755 "$X/ctl" || return 1
        fi
        if [ -d "$X/home" ] && [ ! -L "$X/home" ]; then
            chown 0:0 "$X/home" && chmod 0700 "$X/home" || return 1
        fi
        rm -f "$X/home/fg" || return 1
        t "cmd: VeraHome UID unavailable; FIFO/ctl restricted to root"
    fi
}

overlay_root_owned() {
    [ ! -L "$1" ] || return 1
    case "$(stat -c '%u:%a' "$1" 2>/dev/null)" in
        0:*[0145][0145]) return 0 ;;
        *) return 1 ;;
    esac
}

display_prepare() {
    rm -rf "$X"
    rm -rf "$W"/saver.* 2>/dev/null || true
    mkdir -p "$X/ctl" && mkdir -p "$X/home" && mkdir -m 0711 "$X/wa" || return 1
    # $X/home is VeraHome's own scratch dir (act.ack). It must stay separate from $X/ctl:
    # CtlWatch scans ctl/ and would otherwise see act.ack as a gesture request in a loop.
    # Kobo Libra 2 native portrait panel is 1264x1680 (stride 1280).
    # FBInk -e reports viewWidth/viewHeight = 1264/1680.
    viewWidth=; viewHeight=; viewVisWidth=; deviceName="Kobo Libra 2"
    if [ -x "$FBINK" ]; then
        eval "$("$FBINK" -e 2>/dev/null)" || true
    fi
    if [ -z "$viewWidth" ] || [ -z "$viewHeight" ]; then
        m=$(sed -n 's/.*U:\([0-9][0-9]*\)x\([0-9][0-9]*\)p.*/\1 \2/p' $FB/modes 2>/dev/null | awk '$2 >= $1 { print; exit }')
        if [ -n "$m" ]; then
            set -- $m; viewWidth=$1; viewHeight=$2
        fi
    fi
    viewWidth=${viewWidth:-1264}
    viewHeight=${viewHeight:-1680}
    viewVisWidth=${viewWidth}
    case "$(rot_deg)" in
        90|270) echo "${viewHeight} ${viewVisWidth} ${deviceName}" > "$X/info" ;;
        *)      echo "${viewWidth} ${viewHeight} ${deviceName}" > "$X/info" ;;
    esac
    echo "libra2" > "$X/model"
    hwc_prepare
    rm -f "$X/audio.fifo" "$X/audio.active"
    mkfifo -m 666 "$X/audio.fifo" 2>/dev/null || true
    # VeraHome creates a unique settings.<n>.tmp and renames it to settings.new in ctl.
    if ! mkfifo -m 0600 "$X/ctl/cmd" || ! cmd_fifo_permissions prepare; then
        t "cmd: failed to prepare trusted FIFO"
        return 1
    fi
    # Pre-create the files every app can otherwise plant in the sticky 1777 $X/:
    #   lasttouch  root-owned 0644, updated by action/input without following symlinks.
    #   fb2/page   0 bytes, system:graphics 0660: tmpfs costs no RAM until hwcomposer ftruncates them.
    : > "$X/lasttouch" && chown 0:0 "$X/lasttouch" && chmod 0644 "$X/lasttouch" || return 1
    : > "$X/fb2" && chown 1000:1003 "$X/fb2" && chmod 0660 "$X/fb2" || return 1
    : > "$X/page" && chown 1000:1003 "$X/page" && chmod 0660 "$X/page" || return 1
    # Root-owned entries in sticky 1777 $X can never be unlinked/replaced by an app, so every
    # publisher's mv -f is a zero-TOCTOU rename(2) onto a known regular file.
    for _pf in appknobs.pkg appprof appknobs density.apps density.fg hostnet settings wrmaint.txt; do
        : > "$X/$_pf" && chown 0:0 "$X/$_pf" && chmod 0644 "$X/$_pf" || return 1
    done
    mkdir -m 0755 "$X/saver" && chown 0:0 "$X/saver" || return 1
    # cmd_fifo_permissions() exclusively owns $X/ctl permissions (like $X/home); only $X itself is sticky.
    chmod 1777 "$X"
    chmod 0644 "$X/info" "$X/model" "$X/hz" "$X/hwc.dim"
    chmod 0666 "$X/audio.fifo"
    t "display: prepared ${viewWidth}x${viewHeight} (${deviceName}), rot=$(rot_deg)"
}

hwc_prepare() {
    if [ -f "$VD/bin/hwcomposer.kindle.so" ] && [ -d "$R/system/lib/hw" ]; then
        if ! cmp -s "$VD/bin/hwcomposer.kindle.so" "$R/system/lib/hw/hwcomposer.kindle.so"; then
            cp "$VD/bin/hwcomposer.kindle.so" "$R/system/lib/hw/hwcomposer.kindle.so.new" \
                && chmod 644 "$R/system/lib/hw/hwcomposer.kindle.so.new" \
                && mv -f "$R/system/lib/hw/hwcomposer.kindle.so.new" "$R/system/lib/hw/hwcomposer.kindle.so" \
                && t "display: hwcomposer.kindle.so installed"
        fi
    fi
    if [ "${KFB_HWC:-1}" = 1 ] && [ -f "$R/system/lib/hw/hwcomposer.kindle.so" ]; then
        rm -f "$X/hwc.off"
    else
        touch "$X/hwc.off" && chmod 0644 "$X/hwc.off"
    fi
    if [ "${KFB_Y8:-1}" = 0 ]; then
        touch "$X/y8.off" && chmod 0644 "$X/y8.off"
    else
        rm -f "$X/y8.off"
    fi
    case "$KFB_HZ" in 60|20|15) echo "$KFB_HZ" > "$X/hz" ;; *) echo 30 > "$X/hz" ;; esac
    case "${KFB_DIM:-20}" in
        off) echo -1 > "$X/hwc.dim" ;;
        ''|*[!0-9]*) echo 51 > "$X/hwc.dim" ;;
        *) d=${KFB_DIM}; [ "$d" -gt 100 ] && d=100; echo $((d * 255 / 100)) > "$X/hwc.dim" ;;
    esac
}

rot_deg() { case "$KFB_ROTATE" in 90|180|270) echo "$KFB_ROTATE" ;; *) echo 0 ;; esac; }

rot_args() {
    r=$(rot_deg); ra=
    if [ "$r" != 0 ]; then
        ra="--rotate $r"
    fi
    echo "$ra"
}

display_start() {
    [ -x "$VD/bin/veradroid-epd" ] || { t "display: veradroid-epd missing"; return 1; }
    : > "$W/epd.log"
    "$VD/bin/veradroid-epd" run "$X/fb" "$X/epd.fifo" "$X/ctl" \
        --w "${viewWidth:-1264}" --h "${viewHeight:-1680}" \
        --contrast "${KFB_CONTRAST:-1.3}" --dither "${KFB_DITHER:-3}" \
        --flash "${KFB_FLASH:-8}" --invert "${KFB_INVERT:-0}" \
        --lightf "${KFB_LIGHTF:-0}" --darken "${KFB_DARKEN:-0}" \
        --mode "${KFB_MODE:-0}" --settle "${KFB_SETTLE:-50}" --hold "${KFB_HOLD:-70}" \
        --reagl-min "${KFB_REAGL_MIN:-35}" --pace "${KFB_PACE:-0}" --clean "${KFB_CLEAN:-0}" \
        --scroll-du "${KFB_SCROLLDU:-0}" --img-gray "${KFB_IMG:-0}" \
        --anim-mode "${KFB_ANIM_MODE:-1}" --anim-dir "${KFB_ANIM_DIR:-2}" \
        --anim-steps "${KFB_ANIM_STEPS:-8}" --anim-min "${KFB_ANIM_MIN:-45}" \
        --scroll-delay "${KFB_SCROLLDELAY:-500}" \
        --scroll-style "${KFB_SCROLLSTYLE:-1}" --scroll-wfm "${KFB_SCROLLWFM:-a2}" \
        --gcn "${KFB_GCN:-0}" \
        --eclipse "${KFB_ECLIPSE:-1}" --dark-crush "${KFB_DARKCRUSH:-36}" --heavy-flash "${KFB_HEAVY_FLASH:-1}" \
        --nice "${KFB_EPD_NICE:--8}" $(rot_args) >>"$W/epd.log" 2>&1 &
    echo $! > "$W/epd.pid"
    rot_deg > "$W/rotate"
    touch "$W/rotate.live"
    _ei=0
    while [ $_ei -lt 15 ]; do
        [ -p "$X/epd.fifo" ] && [ -f "$X/fb2.ok" ] && break
        usleep 50000
        _ei=$((_ei + 1))
    done
    local framebuffer
    for framebuffer in "$X/fb" "$X/fb-y8"; do
        [ -e "$framebuffer" ] || [ -L "$framebuffer" ] || continue
        [ -f "$framebuffer" ] && [ ! -L "$framebuffer" ] &&
            [ "$(stat -c %u "$framebuffer" 2>/dev/null)" = 0 ] &&
            chown 0:1003 "$framebuffer" && chmod 0664 "$framebuffer" || return 1
    done
    t "display: bridge pid $(cat "$W/epd.pid")"
}

display_stop() {
    alive "$W/epd.pid" && kill -TERM "$(cat "$W/epd.pid")" 2>/dev/null || true
    rm -f "$W/epd.pid" "$W/rotate" "$W/rotate.live"
}

# Kobo 4.1.15 has no PID/net namespaces; always runs in mount-ns chroot + hostnet mode.
hostns() { return 0; }

root_id() { stat -L -c %d:%i "$1/." 2>/dev/null; }
chroot_root() { ip=$(cat "$W/pid" 2>/dev/null); [ -n "$ip" ] && root_id "/proc/$ip/root"; }
chroot_pids() {
    r=${1:-$(chroot_root)}
    [ "$r" = "$(root_id /)" ] && r=
    cp_devs=" "
    for cp_l in $(img_loops); do
        cp_d=$(cat "/sys/block/$cp_l/dev" 2>/dev/null)
        [ -n "$cp_d" ] && cp_devs="$cp_devs$(( ${cp_d%%:*} * 256 + ${cp_d##*:} )) "
    done
    [ -n "$r" ] || [ "$cp_devs" != " " ] || return 0
    stat -L -c '%d %i %n' /proc/[0-9]*/root 2>/dev/null | awk -v devs="$cp_devs" -v r="$r" '
        { split($3, a, "/"); if (index(devs, " " $1 " ") > 0 || (r != "" && ($1 ":" $2) == r)) print a[3] }' | sort -un
}

fstrim_defuse() {
    [ -d "$SYS/data/system" ] || return 0
    touch "$SYS/data/system/last-fstrim" 2>/dev/null && chown 1000:1000 "$SYS/data/system/last-fstrim" 2>/dev/null || true
    return 0
}

# VeraHome / VeraIME 自己的数据目录主人不是 packages.list 里的 uid（系统重装后应用 uid 变了、或目录被 root 动过）：
# installd 的 create_app_data 用 fs_prepare_dir_strict，主人 / 权限不对就直接失败，应用写不了偏好、请求文件和设置。
# 开机前按 packages.list 把它们交还给当前的 uid（只改这两个自己的目录，不跟随软链）。
appdata_owner_fix() {
    for ad_p in com.veradroid.home com.veradroid.ime; do
        ad_u=$(awk -v p="$ad_p" '$1 == p { print $2; exit }' "$SYS/data/system/packages.list" 2>/dev/null)
        case "$ad_u" in ''|*[!0-9]*) continue ;; esac
        # 只走真实目录：/data/user/0 在这版系统上是指向 /data/data 的软链（再列一遍会重复 chown，也给软链留了逃逸口）。
        for ad_rel in "data/data/$ad_p" "data/user_de/0/$ad_p"; do
            ad_d=$SYS/$ad_rel
            [ ! -L "$ad_d" ] && [ -d "$ad_d" ] || continue
            # 任何一个父目录是软链，下面的 chown/chmod 就可能跑出 $SYS；chown/chmod 自身也不跟随软链。
            if type safe_path_no_symlink >/dev/null 2>&1; then
                safe_path_no_symlink "$SYS" "$ad_rel" || continue
            fi
            # installd（这版系统）要求顶层目录严格 0700，子目录 uid:uid 且属主可写；files/hostreq 只属于 data/data。
            ad_bad=
            for ad_x in "$ad_d" "$ad_d/cache" "$ad_d/code_cache" "$ad_d/files" "$ad_d/shared_prefs"; do
                [ ! -L "$ad_x" ] && [ -d "$ad_x" ] || continue
                ad_o=$(stat -c '%u:%g' "$ad_x" 2>/dev/null)
                [ "$ad_o" = "$ad_u:$ad_u" ] || ad_bad="$ad_bad $ad_x(${ad_o:-?})"
                ad_m=$(stat -c '%a' "$ad_x" 2>/dev/null)
                if [ "$ad_x" = "$ad_d" ]; then
                    [ "$ad_m" = 700 ] || ad_bad="$ad_bad $ad_x(mode=${ad_m:-?})"
                else
                    case "$ad_m" in 7??|[0-7]7??) ;; *) ad_bad="$ad_bad $ad_x(mode=${ad_m:-?})" ;; esac
                fi
            done
            # files/hostreq 只存在于主数据目录：user_de/0 下绝不能创建或“修复”它；files 本身是软链时也不碰（可能指向 $SYS 外）。
            ad_hr=
            if [ "$ad_p" = com.veradroid.home ] && [ "$ad_rel" = "data/data/$ad_p" ] &&
                [ ! -L "$ad_d/files" ]; then
                ad_hr=$ad_d/files/hostreq
                if [ -L "$ad_hr" ]; then
                    ad_bad="$ad_bad $ad_hr(symlink)"
                elif [ -e "$ad_hr" ] && [ ! -d "$ad_hr" ]; then
                    ad_bad="$ad_bad $ad_hr(not-a-dir)"
                elif [ ! -d "$ad_hr" ]; then
                    ad_bad="$ad_bad $ad_hr(missing)"
                else
                    ad_o=$(stat -c '%u:%g' "$ad_hr" 2>/dev/null)
                    [ "$ad_o" = "$ad_u:$ad_u" ] || ad_bad="$ad_bad $ad_hr(${ad_o:-?})"
                    ad_m=$(stat -c '%a' "$ad_hr" 2>/dev/null)
                    case "$ad_m" in 7??|[0-7]7??) ;; *) ad_bad="$ad_bad $ad_hr(mode=${ad_m:-?})" ;; esac
                fi
            fi
            [ -n "$ad_bad" ] || continue
            ad_chown_ok=0
            ad_chmod_ok=1
            if [ -n "$ad_hr" ]; then
                if [ -L "$ad_hr" ] || { [ -e "$ad_hr" ] && [ ! -d "$ad_hr" ]; }; then
                    rm -f "$ad_hr" 2>/dev/null || true
                fi
                mkdir -p "$ad_hr" 2>/dev/null || ad_chmod_ok=0
            fi
            # 绝不跟随软链：只 chown 目录树里非软链的条目（-P 不被旧 BusyBox 支持时退回默认 find）。
            # BusyBox find 的 `+` / `-P` 支持不一致：三种写法逐个试，只有 chown 真正成功才算修好。
            if find -P "$ad_d" ! -type l -exec chown "$ad_u:$ad_u" {} + 2>/dev/null; then
                ad_chown_ok=1
            elif find "$ad_d" ! -type l -exec chown "$ad_u:$ad_u" {} + 2>/dev/null; then
                ad_chown_ok=1
            elif find "$ad_d" ! -type l -exec chown "$ad_u:$ad_u" {} ';' 2>/dev/null; then
                ad_chown_ok=1
            fi
            chmod 0700 "$ad_d" 2>/dev/null || ad_chmod_ok=0
            if [ ! -L "$ad_d/files" ] && [ -d "$ad_d/files" ]; then
                chmod 0700 "$ad_d/files" 2>/dev/null || ad_chmod_ok=0
            fi
            if [ -n "$ad_hr" ] && [ ! -L "$ad_hr" ] && [ -d "$ad_hr" ]; then
                chmod 0700 "$ad_hr" 2>/dev/null || ad_chmod_ok=0
            fi
            for ad_x in "$ad_d/cache" "$ad_d/code_cache" "$ad_d/shared_prefs"; do
                [ ! -L "$ad_x" ] && [ -d "$ad_x" ] && chmod u+rwx "$ad_x" 2>/dev/null
            done
            if [ "$ad_chown_ok" = 1 ] && [ "$ad_chmod_ok" = 1 ]; then
                t "app data: $ad_d repaired:$ad_bad -> $ad_u:$ad_u"
            else
                t "app data: $ad_d repair failed:$ad_bad -> $ad_u:$ad_u"
            fi
        done
    done
    return 0
}

# Free KiB on the filesystem holding $1; 0 when df is unavailable (fail safe).
vd_free_kb() {
    df -Pk "$1" 2>/dev/null | awk 'END { print $4 + 0 }'
}

# /data/media/0/Fonts must stay on the shared ext4 /data tree: Kobo mounts the
# VFAT /mnt/onboard with dmask=0022 and ignores chmod, so a bind-mounted
# $VD/fonts would stay 0755 root:root and VeraHome (u0_a4) could never create or
# delete fonts there. Seed the store from $VD/fonts once, then let Android own
# it. $VD/fonts is import-once per boot: seeded names live in
# $SYS/data/.vd-fonts-seeded (outside the 0777 dir) and a recorded name is never
# re-copied, so user deletions and edits are respected.
fonts_dir_prepare() {
    mkdir -p "$SYS/data" || return 0
    safe_path_no_symlink "$SYS/data" media/0/Fonts || { t "fonts: unsafe symlink in $SYS/data/media/0/Fonts"; return 0; }
    # Android's init owns /data/media and /data/media/0: create the whole path
    # with mkdir -p and only chmod Fonts itself. 0777 (not 1777) lets u0_a4
    # delete root-seeded fonts, matching /data/media/0/Download.
    mkdir -p "$SYS/data/media/0/Fonts" 2>/dev/null || true
    [ -d "$SYS/data/media/0/Fonts" ] && [ ! -L "$SYS/data/media/0/Fonts" ] || return 0
    chmod 777 "$SYS/data/media/0/Fonts" 2>/dev/null || true
    [ -d "$VD/fonts" ] && [ ! -L "$VD/fonts" ] || return 0
    fd_dst="$SYS/data/media/0/Fonts"
    fd_log="$SYS/data/.vd-fonts-seeded"
    [ -L "$fd_log" ] && return 0
    # Stage temp files in a root-only 0700 dir on the same ext4 filesystem:
    # never create .seed.*.tmp inside the app-writable 0777 Fonts dir, where a
    # pre-planted symlink could hijack cp/chmod and overwrite a foreign file.
    fd_stage="$SYS/data/.vd-fonts-stage"
    if [ -L "$fd_stage" ] || ! mkdir -p "$fd_stage" 2>/dev/null || ! chmod 0700 "$fd_stage" 2>/dev/null; then
        [ -L "$fd_stage" ] || rm -rf "$fd_stage" 2>/dev/null || true
        return 0
    fi
    rm -f "$fd_stage"/.seed.* "$fd_stage"/.seed-meta.* 2>/dev/null || true
    fd_floor=${FONTS_SEED_MIN_FREE_KB:-131072}
    case "$fd_floor" in ''|*[!0-9]*) fd_floor=131072 ;; esac
    for fd_src in "$VD/fonts"/*; do
        [ -f "$fd_src" ] && [ ! -L "$fd_src" ] || continue
        fd_n=${fd_src##*/}
        case "$fd_n" in
            *.ttf|*.otf|*.ttc|*.TTF|*.OTF|*.TTC) ;;
            *) continue ;;
        esac
        # A real ext4 file is import-once: record it and never overwrite it
        # (also preserves user edits). A symlink/dir is a blocked entry: leave it
        # alone and do not record it, so removing it allows seeding later.
        if [ -f "$fd_dst/$fd_n" ] && [ ! -L "$fd_dst/$fd_n" ]; then
            grep -Fxq -e "$fd_n" "$fd_log" 2>/dev/null || printf '%s\n' "$fd_n" >> "$fd_log" 2>/dev/null || true
            continue
        fi
        if [ -e "$fd_dst/$fd_n" ] || [ -L "$fd_dst/$fd_n" ]; then
            continue
        fi
        grep -Fxq -e "$fd_n" "$fd_log" 2>/dev/null && continue
        # Keep 128 MiB headroom on the shared ext4 image; a skipped font is not
        # recorded so it can seed on a later boot once space is freed.
        fd_kb=$(( ($(wc -c < "$fd_src" 2>/dev/null || echo 0) + 1023) / 1024 ))
        fd_avail_kb=$(vd_free_kb "$SYS/data")
        if [ "$fd_avail_kb" -lt $((fd_kb + fd_floor)) ] 2>/dev/null; then
            t "fonts: skip seeding $fd_n (low ext4 space: ${fd_avail_kb}KB avail, need $((fd_kb + fd_floor))KB)"
            continue
        fi
        rm -f "$fd_stage/.seed.$$.tmp" 2>/dev/null || true
        if cp "$fd_src" "$fd_stage/.seed.$$.tmp" 2>/dev/null &&
            chmod 644 "$fd_stage/.seed.$$.tmp" 2>/dev/null &&
            [ ! -e "$fd_dst/$fd_n" ] && [ ! -L "$fd_dst/$fd_n" ] &&
            mv -f "$fd_stage/.seed.$$.tmp" "$fd_dst/$fd_n" 2>/dev/null; then
            if [ -f "$fd_dst/$fd_n" ] && [ ! -L "$fd_dst/$fd_n" ]; then
                printf '%s\n' "$fd_n" >> "$fd_log" 2>/dev/null || true
            fi
        else
            rm -f "$fd_stage/.seed.$$.tmp" 2>/dev/null || true
        fi
    done
    # .store.json is import-once too. A real ext4 file is recorded; a
    # symlink/dir is left alone without recording so it can be replaced later.
    if [ -f "$fd_dst/.store.json" ] && [ ! -L "$fd_dst/.store.json" ]; then
        grep -Fxq -e '.store.json' "$fd_log" 2>/dev/null || printf '%s\n' '.store.json' >> "$fd_log" 2>/dev/null || true
    elif [ ! -e "$fd_dst/.store.json" ] && [ ! -L "$fd_dst/.store.json" ]; then
        fd_src="$VD/fonts/.store.json"
        if [ -f "$fd_src" ] && [ ! -L "$fd_src" ] &&
            ! grep -Fxq -e '.store.json' "$fd_log" 2>/dev/null; then
            rm -f "$fd_stage/.seed-meta.$$.tmp" 2>/dev/null || true
            if cp "$fd_src" "$fd_stage/.seed-meta.$$.tmp" 2>/dev/null &&
                chmod 666 "$fd_stage/.seed-meta.$$.tmp" 2>/dev/null &&
                [ ! -e "$fd_dst/.store.json" ] && [ ! -L "$fd_dst/.store.json" ] &&
                mv -f "$fd_stage/.seed-meta.$$.tmp" "$fd_dst/.store.json" 2>/dev/null; then
                if [ -f "$fd_dst/.store.json" ] && [ ! -L "$fd_dst/.store.json" ]; then
                    printf '%s\n' '.store.json' >> "$fd_log" 2>/dev/null || true
                fi
            else
                rm -f "$fd_stage/.seed-meta.$$.tmp" 2>/dev/null || true
            fi
        fi
    fi
    rm -rf "$fd_stage" 2>/dev/null || true
    return 0
}

SYSFONT_REF=../../dev/vdfont/system.ttf
sysfont_host() {
    sf_n=${1##*/}
    case "$sf_n" in ''|.*|*..*) return 1 ;; esac
    case "${1%/*}" in
        /data/media/0/Fonts|/sdcard/Fonts|/storage/emulated/0/Fonts)
            # Never follow a symlinked path component, and never silently fall
            # back to $VD/fonts when the ext4 store is unsafe.
            if [ -n "${SYS:-}" ]; then
                for sf_p in "$SYS/data" "$SYS/data/media" "$SYS/data/media/0" \
                            "$SYS/data/media/0/Fonts" "$SYS/data/media/0/Fonts/$sf_n"; do
                    [ ! -L "$sf_p" ] || return 1
                done
                # Already imported: the ext4 copy is authoritative.
                if [ -f "$SYS/data/media/0/Fonts/$sf_n" ]; then
                    echo "$SYS/data/media/0/Fonts/$sf_n"
                    return 0
                fi
                # Recorded as seeded means the user deleted it: never resurrect
                # the VFAT seed copy. sysfont_ok later rejects the missing file.
                if grep -Fxq -e "$sf_n" "$SYS/data/.vd-fonts-seeded" 2>/dev/null; then
                    echo "$SYS/data/media/0/Fonts/$sf_n"
                    return 0
                fi
                # Not imported yet (e.g. skipped for low ext4 space): keep using
                # the VFAT source until a later boot has room to seed it.
                if [ -f "$VD/fonts/$sf_n" ] && [ ! -L "$VD/fonts/$sf_n" ]; then
                    echo "$VD/fonts/$sf_n"
                    return 0
                fi
                # Store exists but this name never came from $VD/fonts: report
                # the ext4 path so sysfont_ok rejects it cleanly.
                if [ -d "$SYS/data/media/0/Fonts" ]; then
                    echo "$SYS/data/media/0/Fonts/$sf_n"
                    return 0
                fi
            fi
            echo "$VD/fonts/$sf_n"
            ;;
        /data/media/0/KoboFonts|/sdcard/KoboFonts|/storage/emulated/0/KoboFonts) echo "/mnt/onboard/fonts/$sf_n" ;;
        /data/media/0/KindleFonts|/sdcard/KindleFonts|/storage/emulated/0/KindleFonts) echo "/usr/local/Trolltech/QtEmbedded-4.6.2-arm/lib/fonts/$sf_n" ;;
        /system/fonts) echo "$R/system/fonts/$sf_n" ;;
        *) return 1 ;;
    esac
}
sysfont_ok() {
    [ -f "$1" ] && [ ! -L "$1" ] && [ -r "$1" ] || return 1
    [ "$(wc -c < "$1" 2>/dev/null || echo 0)" -ge 16384 ] || return 1
    # od -v：重复的 16 字节行不能被压成 '*'（否则 4 KB 里的表标签会被吞掉）。
    # 字节之间统一成一个空格：od 的换行会插在任意字节位置，表标签可能正好跨行。
    sf_sp=$(head -c 4096 "$1" 2>/dev/null | od -An -v -tx1 | tr '\n\r\t' '   ' | tr -s ' ')
    sf_hdr=$(printf '%s' "$sf_sp" | tr -d ' ')
    case "$sf_hdr" in 00010000*|4f54544f*|74727565*|74746366*) ;; *) return 1 ;; esac
    # 可变字体（fvar）/ CFF2：Android 7.1 的 FreeType 2.6 不支持，会白屏。按空格分隔的字节查标签，避免半字节错位误判。
    case " $sf_sp " in *" 66 76 61 72 "*|*" 43 46 46 32 "*) return 1 ;; esac
    return 0
}
# Drop the pinned ext4 system-font copy (created by sysfont_mount) whenever no
# font is in use, so a stale 10-20 MB copy never lingers on the shared image.
sysfont_pin_clear() {
    [ -n "${SYS:-}" ] || return 0
    [ -L "$SYS/data/.vd-sysfont" ] || rm -rf "$SYS/data/.vd-sysfont" 2>/dev/null || true
}
sysfont_prepare() {
    rm -rf "$W/sysfont"
    case "${SYSTEM_FONT:-}" in ''|default|none) rm -f "$SYS/sysfont.try"; sysfont_pin_clear; return 0 ;; esac
    sf_src=$(sysfont_host "$SYSTEM_FONT") || { t "sysfont: ignored (not in a font folder): $SYSTEM_FONT"; sysfont_pin_clear; return 0; }
    # 2 次开机保护：带着这个字体连续两次没等到 boot_completed（afterboot.sh 启动成功后删 sysfont.try），
    # 就记进 sysfont.bad，不再拿它赌白屏；用户重新选一次字体时 settings_apply 会清掉。
    if [ -f "$SYS/sysfont.bad" ] && [ ! -L "$SYS/sysfont.bad" ] &&
        [ "$(cat "$SYS/sysfont.bad" 2>/dev/null)" = "$SYSTEM_FONT" ]; then
        t "sysfont: $SYSTEM_FONT failed to boot twice before, using stock fonts (pick it again to retry)"
        sysfont_pin_clear
        return 0
    fi
    sf_try=0
    if [ -f "$SYS/sysfont.try" ] && [ ! -L "$SYS/sysfont.try" ] &&
        [ "$(sed -n 2p "$SYS/sysfont.try" 2>/dev/null)" = "$SYSTEM_FONT" ]; then
        sf_try=$(sed -n 1p "$SYS/sysfont.try" 2>/dev/null)
        case "$sf_try" in ''|*[!0-9]*) sf_try=0 ;; esac
    fi
    if [ "$sf_try" -ge 2 ]; then
        printf '%s\n' "$SYSTEM_FONT" > "$SYS/sysfont.bad.tmp.$$" &&
            mv -f "$SYS/sysfont.bad.tmp.$$" "$SYS/sysfont.bad"
        rm -f "$SYS/sysfont.try"
        t "sysfont: Android did not finish booting twice with $SYSTEM_FONT, using stock fonts"
        sysfont_pin_clear
        return 0
    fi
    sysfont_ok "$sf_src" || { t "sysfont: $sf_src missing, unreadable, variable/CFF2 or not a font: stock fonts"; sysfont_pin_clear; return 0; }
    sf_xml=$R/system/etc/fonts.xml
    [ -f "$sf_xml" ] || { sysfont_pin_clear; return 0; }
    case "${sf_src##*.}" in
        ttc|TTC) sf_ext=ttc ;;
        otf|OTF) sf_ext=otf ;;
        *) sf_ext=ttf ;;
    esac
    sf_idx=
    case "$(head -c 4 "$sf_src" 2>/dev/null | od -An -v -tx1 | tr -d ' \n\r\t')" in
        74746366) sf_ext=ttc; sf_idx=' index="0"' ;;
    esac
    sf_name="system.$sf_ext"
    SYSFONT_REF="../../dev/vdfont/$sf_name"
    mkdir -p "$W/sysfont" || { sysfont_pin_clear; return 0; }
    awk -v ref="$SYSFONT_REF" -v idx="$sf_idx" '
        function fam(attr) { return "    <family" attr ">\n        <font weight=\"400\" style=\"normal\"" idx ">" ref "</font>\n    </family>" }
        st == 0 && /<family[^>]*name="sans-serif"[ >\/]/ && !/<\/family>/ {
            st = 1; print "    <family name=\"sans-serif\">"
            print "        <font weight=\"400\" style=\"normal\"" idx ">" ref "</font>"
            print "        <font weight=\"400\" style=\"normal\">Roboto-Regular.ttf</font>"
            print "    </family>"
            print "    <family>"; next
        }
        st == 1 { print; if (/<\/family>/) { st = 2; print fam(" lang=\"zh-Hans\""); print fam(" lang=\"zh-Hant\""); print fam(" lang=\"ja\"") } next }
        { print }
        END { if (st != 2) exit 1 }' "$sf_xml" > "$W/sysfont/fonts.xml" 2>/dev/null || {
        rm -rf "$W/sysfont"; t "sysfont: could not rewrite fonts.xml, using stock fonts"; sysfont_pin_clear; return 0
    }
    grep -q '</familyset>' "$W/sysfont/fonts.xml" || {
        rm -rf "$W/sysfont"; t "sysfont: could not rewrite fonts.xml, using stock fonts"; sysfont_pin_clear; return 0
    }
    chmod 644 "$W/sysfont/fonts.xml"
    printf '%s\n' "$sf_src" > "$W/sysfont/src"
    printf '%s\n' "$sf_name" > "$W/sysfont/name"
    printf '%s\n' "$SYSTEM_FONT" > "$W/sysfont/android"
    printf '%s\n%s\n' $((sf_try + 1)) "$SYSTEM_FONT" > "$SYS/sysfont.try.tmp.$$" &&
        mv -f "$SYS/sysfont.try.tmp.$$" "$SYS/sysfont.try"
    t "sysfont: $SYSTEM_FONT -> all apps (try $((sf_try + 1)))"
}
# KOBO RED LINE 4: never remount this bind read-only, and never modify KoboFonts
# / /mnt/onboard/fonts (they may be the read-only source). Both are vfat;
# BusyBox remounting read-only drops MS_BIND and read-onlys the whole onboard
# superblock. If the bind is impossible (FAT32 without a world-readable bit, or
# a mount failure), copy into the container tmpfs.
sysfont_mount() {
    # 只有真正绑上（字体 + fonts.xml）才留 mounted；先清掉上次可能留下的标记。
    rm -f "$W/sysfont/mounted" 2>/dev/null
    [ -s "$W/sysfont/fonts.xml" ] && [ -s "$W/sysfont/src" ] || return 0
    sf_src=$(cat "$W/sysfont/src")
    sf_name=$(cat "$W/sysfont/name" 2>/dev/null)
    case "$sf_name" in ''|*/*) sf_name=system.ttf ;; esac
    sf_dst="$R/dev/vdfont/$sf_name"
    mkdir -p "$R/dev/vdfont" && chmod 755 "$R/dev/vdfont" || return 0
    [ -f "$sf_src" ] && [ ! -L "$sf_src" ] || return 0
    # The font bind source. Ext4 /data/media/0/Fonts is writable by VeraHome
    # (u0_a4) and umtprd, so it is never bind-mounted directly: an in-place
    # rewrite of an mmap'ed font would SIGBUS zygote/apps. Pin a root-owned copy
    # outside /data/media/0 first; a failed pin falls through to the tmpfs copy.
    sf_bind_src=$sf_src
    case "$sf_src" in
        "$SYS/data/media/0/Fonts/"*)
            [ ! -L "$SYS/data" ] && [ ! -L "$SYS/data/media" ] &&
                [ ! -L "$SYS/data/media/0" ] && [ ! -L "$SYS/data/media/0/Fonts" ] &&
                [ ! -L "$sf_src" ] || return 0
            sf_bind_src=
            sf_pin_dir="$SYS/data/.vd-sysfont"
            if [ ! -L "$sf_pin_dir" ] && mkdir -p "$sf_pin_dir" 2>/dev/null &&
                chmod 755 "$sf_pin_dir" 2>/dev/null; then
                rm -f "$sf_pin_dir"/.pin.* 2>/dev/null || true
                for sf_old in "$sf_pin_dir"/system.*; do
                    [ -e "$sf_old" ] || [ -L "$sf_old" ] || continue
                    [ "${sf_old##*/}" = "$sf_name" ] || rm -f "$sf_old" 2>/dev/null || true
                done
                sf_pin="$sf_pin_dir/$sf_name"
                if [ -f "$sf_pin" ] && [ ! -L "$sf_pin" ] &&
                    cmp -s "$sf_src" "$sf_pin" 2>/dev/null; then
                    chmod 644 "$sf_pin" 2>/dev/null || true
                    sf_bind_src=$sf_pin
                else
                    # Never follow a planted symlink/dir at the pin path.
                    if [ -L "$sf_pin" ] || { [ -e "$sf_pin" ] && [ ! -f "$sf_pin" ]; }; then
                        rm -rf "$sf_pin" 2>/dev/null || true
                    fi
                    sf_kb=$(( ($(wc -c < "$sf_src" 2>/dev/null || echo 0) + 1023) / 1024 ))
                    sf_pin_floor=${SYSFONT_PIN_MIN_FREE_KB:-65536}
                    case "$sf_pin_floor" in ''|*[!0-9]*) sf_pin_floor=65536 ;; esac
                    sf_avail_kb=$(vd_free_kb "$SYS/data")
                    if [ "$sf_avail_kb" -ge $((sf_kb + sf_pin_floor)) ] 2>/dev/null; then
                        if cp "$sf_src" "$sf_pin_dir/.pin.$$.tmp" 2>/dev/null &&
                            chmod 644 "$sf_pin_dir/.pin.$$.tmp" 2>/dev/null &&
                            [ ! -L "$sf_src" ] &&
                            [ "$(wc -c < "$sf_pin_dir/.pin.$$.tmp" 2>/dev/null)" = "$(wc -c < "$sf_src" 2>/dev/null)" ] &&
                            mv -f "$sf_pin_dir/.pin.$$.tmp" "$sf_pin" 2>/dev/null; then
                            sf_bind_src=$sf_pin
                        else
                            rm -f "$sf_pin_dir/.pin.$$.tmp" 2>/dev/null || true
                        fi
                    else
                        echo "veradroid: sysfont pin skipped for $sf_src (low ext4 space: ${sf_avail_kb}KB avail, need $((sf_kb + sf_pin_floor))KB), using tmpfs copy" >&2
                    fi
                fi
            fi
            ;;
        *) sysfont_pin_clear ;;
    esac
    # Allowlist: only the writable $VD/fonts dir is chmod'ed. Never invoke on
    # the ext4 app-writable Fonts dir, the read-only Kobo onboard vfat or the
    # stock firmware font tree (root reads $sf_src directly for the pin/copy).
    case "$sf_src" in "$VD/fonts/"*) chmod a+r "$sf_src" 2>/dev/null || true ;; esac
    sf_wr=0
    if [ -n "$sf_bind_src" ]; then
        case "$(ls -l "$sf_bind_src" 2>/dev/null)" in ???????r*) sf_wr=1 ;; esac
    fi
    sf_mounted=0
    if [ "$sf_wr" = 1 ]; then
        if touch "$sf_dst" 2>/dev/null && mount --bind "$sf_bind_src" "$sf_dst" 2>/dev/null &&
            [ ! -L "$sf_src" ] &&
            [ "$(wc -c < "$sf_dst" 2>/dev/null)" = "$(wc -c < "$sf_src" 2>/dev/null)" ]; then
            sf_mounted=1
        else
            umount "$sf_dst" 2>/dev/null || true
        fi
    fi
    if [ "$sf_mounted" = 0 ]; then
        if [ -L "$sf_src" ]; then
            echo "veradroid: sysfont $sf_src became a symlink during mount, stock fonts" >&2
            rm -f "$sf_dst" 2>/dev/null
        else
            rm -f "$sf_dst" 2>/dev/null
            sf_sz=$(wc -c < "$sf_src" 2>/dev/null || echo 0)
            # 512 MB Kobo 的容器 tmpfs 很小：超过 20 MiB 的字体不复制，宁可 stock fonts。
            if [ "$sf_sz" -le 20971520 ] 2>/dev/null; then
                if cp "$sf_src" "$sf_dst" 2>/dev/null && chmod 644 "$sf_dst" 2>/dev/null &&
                    [ "$(wc -c < "$sf_dst" 2>/dev/null)" = "$(wc -c < "$sf_src" 2>/dev/null)" ]; then
                    sf_mounted=1
                else
                    rm -f "$sf_dst" 2>/dev/null
                fi
            else
                echo "veradroid: sysfont $sf_src too large for tmpfs copy (${sf_sz}B), stock fonts" >&2
                rm -f "$sf_dst" 2>/dev/null
            fi
        fi
    fi
    if [ "$sf_mounted" = 1 ]; then
        if mount --bind "$W/sysfont/fonts.xml" "$R/system/etc/fonts.xml"; then
            : > "$W/sysfont/mounted" 2>/dev/null
            return 0
        fi
        umount "$sf_dst" 2>/dev/null || true
        rm -f "$sf_dst" 2>/dev/null || true
    fi
    return 0
}
hosts_prepare() {     # 屏蔽容器内腾讯 RDelivery/RConfig 远程配置与热更域名（容器级 /system/etc/hosts，不动 weread.qq.com / i.weread.qq.com）
    _hs=$R/system/etc/hosts
    rm -f "$W/hosts" 2>/dev/null
    [ -f "$_hs" ] && [ ! -L "$_hs" ] || return 0
    _ht="$W/hosts.tmp.$$"
    cp "$_hs" "$_ht" 2>/dev/null || { rm -f "$_ht" 2>/dev/null; return 0; }
    # Ensure trailing newline before appending so the last existing line (e.g. localhost) is never corrupted
    if [ -s "$_ht" ] && [ -n "$(tail -c 1 "$_ht" 2>/dev/null)" ]; then
        printf '\n' >> "$_ht" || { rm -f "$_ht" 2>/dev/null; return 0; }
    fi
    for _hd in rdelivery.qq.com p.rdelivery.qq.com t.rdelivery.qq.com content.rconfig.qq.com t.rconfig.qq.com; do
        awk -v h="$_hd" '{ gsub(/\r$/, ""); sub(/#.*/, ""); for (i = 2; i <= NF; i++) if (tolower($i) == h) found = 1 } END { exit !found }' "$_ht" 2>/dev/null \
            || printf '0.0.0.0 %s\n' "$_hd" >> "$_ht" || { rm -f "$_ht" 2>/dev/null; return 0; }
    done
    chmod 644 "$_ht" 2>/dev/null || { rm -f "$_ht" 2>/dev/null; return 0; }
    mv -f "$_ht" "$W/hosts" || { rm -f "$_ht" 2>/dev/null; return 0; }
}
hosts_mount() {
    [ -s "$W/hosts" ] && [ -f "$R/system/etc/hosts" ] && [ ! -L "$R/system/etc/hosts" ] || return 0
    mount --bind "$W/hosts" "$R/system/etc/hosts" 2>/dev/null || true
}

# AlarmManager timerfd patch (without CAP_WAKE_ALARM, Android 7.1 falls back to uptime Handler
# causing TIME_TICK drift; EPOLLWAKEUP also holds kernel wakeup sources while frozen).
# Only patches when exact byte signatures match; ALARM_FIX=0 disables.
ALARMFIX_LIB=system/lib/libandroid_servers.so
ALARMFIX_TAB=154856; ALARMFIX_TAB_OLD=080000000000000009000000070000000100000000000000; ALARMFIX_TAB_NEW=000000000000000007000000070000000100000000000000
ALARMFIX_EPW=52736;  ALARMFIX_EPW_OLD=c2f20005; ALARMFIX_EPW_NEW=aff30080
alarmfix_hex() { dd if="$1" bs=1 skip="$2" count="$3" 2>/dev/null | od -An -v -tx1 | tr -d ' \n'; }
alarmfix_put() { printf "$(printf '%s' "$3" | sed 's/../\\x&/g')" | dd of="$1" bs=1 seek="$2" conv=notrunc 2>/dev/null; }
alarmfix_prepare() {
    rm -rf "$W/alarmfix"
    [ "${ALARM_FIX:-1}" = 0 ] && return 0
    af_src=$R/$ALARMFIX_LIB; [ -f "$af_src" ] || return 0
    [ "$(alarmfix_hex "$af_src" $ALARMFIX_TAB 24)" = $ALARMFIX_TAB_OLD ] && [ "$(alarmfix_hex "$af_src" $ALARMFIX_EPW 4)" = $ALARMFIX_EPW_OLD ] || return 0
    mkdir -p "$W/alarmfix" && cp "$af_src" "$W/alarmfix/lib.so" || { rm -rf "$W/alarmfix"; return 0; }
    alarmfix_put "$W/alarmfix/lib.so" $ALARMFIX_TAB $ALARMFIX_TAB_NEW
    alarmfix_put "$W/alarmfix/lib.so" $ALARMFIX_EPW $ALARMFIX_EPW_NEW
    if [ "$(alarmfix_hex "$W/alarmfix/lib.so" $ALARMFIX_TAB 24)" = $ALARMFIX_TAB_NEW ] && [ "$(alarmfix_hex "$W/alarmfix/lib.so" $ALARMFIX_EPW 4)" = $ALARMFIX_EPW_NEW ] &&
       [ "$(wc -c < "$W/alarmfix/lib.so")" = "$(wc -c < "$af_src")" ]; then
        chmod 644 "$W/alarmfix/lib.so"; t "alarmfix: AlarmManager timerfd clocks without CAP_WAKE_ALARM"
    else
        rm -rf "$W/alarmfix"; t "alarmfix: patching copy failed, AlarmManager left as is"
    fi
    return 0
}
alarmfix_mount() {
    [ -s "$W/alarmfix/lib.so" ] || return 0
    mkdir -p "$R/dev/vdlib" && cp "$W/alarmfix/lib.so" "$R/dev/vdlib/libandroid_servers.so" && chmod 644 "$R/dev/vdlib/libandroid_servers.so" &&
        mount --bind "$R/dev/vdlib/libandroid_servers.so" "$R/$ALARMFIX_LIB"
    [ "$(alarmfix_hex "$R/$ALARMFIX_LIB" $ALARMFIX_TAB 24)" = $ALARMFIX_TAB_NEW ] && return 0
    umount "$R/$ALARMFIX_LIB" 2>/dev/null; rm -f "$R/dev/vdlib/libandroid_servers.so"
    echo "veradroid: AlarmManager fix not mounted" >&2
    return 0
}

# Single-page virtual framebuffer (/dev/kfb/onepage): both SurfaceFlinger FB buffers alias page 0
# of /dev/kfb/fb so page 1 is never faulted in tmpfs, saving 8.1 MB of locked RAM on 512 MB Kobo.
# Supports native one-page gralloc.default.so or exact-byte-verified Thumb-2 patch (same safety model
# as alarmfix_prepare). Controlled by KFB_ONEPAGE=1 (0 disables cleanly).
ONEPAGE_LIB=system/lib/hw/gralloc.default.so
ONEPAGE_OFF1=5362; ONEPAGE_OLD1=09f10109a844a145; ONEPAGE_NEW1=09f1010900bfa145
ONEPAGE_OFF2=6638; ONEPAGE_OLD2=3146ff22fff7c6eb; ONEPAGE_NEW2=7108ff22fff7c6eb
onepage_prepare() {
    rm -rf "$W/onepage" "$X/onepage"
    [ "${KFB_ONEPAGE:-1}" = 0 ] && return 0
    [ "${KFB_HWC:-1}" = 1 ] && [ ! -f "$X/hwc.off" ] || return 0
    [ -f "$R/system/lib/hw/hwcomposer.kindle.so" ] && grep -q '/dev/kfb/onepage' "$R/system/lib/hw/hwcomposer.kindle.so" 2>/dev/null || return 0
    op_src=$R/$ONEPAGE_LIB; [ -f "$op_src" ] || return 0
    if grep -q '/dev/kfb/onepage' "$op_src" 2>/dev/null; then
        touch "$X/onepage" 2>/dev/null && chmod 644 "$X/onepage" 2>/dev/null || true
        t "onepage: native gralloc support enabled (saves 8.1 MB tmpfs RAM)"
        return 0
    fi
    [ "$(alarmfix_hex "$op_src" $ONEPAGE_OFF1 8)" = $ONEPAGE_OLD1 ] && [ "$(alarmfix_hex "$op_src" $ONEPAGE_OFF2 8)" = $ONEPAGE_OLD2 ] || return 0
    mkdir -p "$W/onepage" && cp "$op_src" "$W/onepage/gralloc.so" || { rm -rf "$W/onepage"; return 0; }
    alarmfix_put "$W/onepage/gralloc.so" $ONEPAGE_OFF1 $ONEPAGE_NEW1
    alarmfix_put "$W/onepage/gralloc.so" $ONEPAGE_OFF2 $ONEPAGE_NEW2
    if [ "$(alarmfix_hex "$W/onepage/gralloc.so" $ONEPAGE_OFF1 8)" = $ONEPAGE_NEW1 ] &&
       [ "$(alarmfix_hex "$W/onepage/gralloc.so" $ONEPAGE_OFF2 8)" = $ONEPAGE_NEW2 ] &&
       [ "$(wc -c < "$W/onepage/gralloc.so")" = "$(wc -c < "$op_src")" ]; then
        chmod 755 "$W/onepage/gralloc.so"
        touch "$X/onepage" 2>/dev/null && chmod 644 "$X/onepage" 2>/dev/null || true
        t "onepage: gralloc.default.so patched for single-page /dev/kfb/fb (saves 8.1 MB tmpfs RAM)"
    else
        rm -rf "$W/onepage" "$X/onepage"
        t "onepage: patching copy failed, falling back to double-buffered fb"
    fi
    return 0
}
onepage_mount() {
    [ -s "$W/onepage/gralloc.so" ] || return 0
    mkdir -p "$R/dev/vdlib" && cp "$W/onepage/gralloc.so" "$R/dev/vdlib/gralloc.default.so" && chmod 755 "$R/dev/vdlib/gralloc.default.so" &&
        mount --bind "$R/dev/vdlib/gralloc.default.so" "$R/$ONEPAGE_LIB"
    if [ "$(alarmfix_hex "$R/$ONEPAGE_LIB" $ONEPAGE_OFF1 8)" = $ONEPAGE_NEW1 ] &&
       [ "$(alarmfix_hex "$R/$ONEPAGE_LIB" $ONEPAGE_OFF2 8)" = $ONEPAGE_NEW2 ]; then
        return 0
    fi
    umount "$R/$ONEPAGE_LIB" 2>/dev/null || true
    rm -f "$R/dev/vdlib/gralloc.default.so" "$X/onepage"
    echo "veradroid: onepage gralloc patch not mounted, reverting to double-buffered fb" >&2
    return 0
}

# 16-bit RGB_565 opaque window surfaces (/dev/kfb/rgb565): changes PIXEL_FORMAT_OPAQUE (-1) default
# in SurfaceFlinger::createNormalLayer() from RGBX_8888 (2, 4 Bpp) to RGB_565 (4, 2 Bpp).
# On 16-gray e-ink RGB_565 (5-6-5 bits = 64 green levels) is visually lossless while cutting every
# opaque app's BufferQueue RAM (2-3 buffers) and software Skia/HWC pixel bandwidth in half (~20-24 MB saved).
# Supports native /dev/kfb/rgb565 or exact-byte-verified Thumb-2 patch. Controlled by KFB_RGB565=1 (0 disables).
RGB565_LIB=system/lib/libsurfaceflinger.so
RGB565_OFF=157898; RGB565_OLD=b0f1ff3f02d10220cbf80000; RGB565_NEW=b0f1ff3f02d10420cbf80000
rgb565_prepare() {
    rm -rf "$W/rgb565" "$X/rgb565"
    [ "${KFB_RGB565:-1}" = 0 ] && return 0
    [ "${KFB_HWC:-1}" = 1 ] && [ ! -f "$X/hwc.off" ] || return 0
    sf_src=$R/$RGB565_LIB; [ -f "$sf_src" ] || return 0
    if grep -q '/dev/kfb/rgb565' "$sf_src" 2>/dev/null; then
        touch "$X/rgb565" 2>/dev/null && chmod 644 "$X/rgb565" 2>/dev/null || true
        t "rgb565: native SurfaceFlinger RGB_565 support enabled"
        return 0
    fi
    [ "$(alarmfix_hex "$sf_src" $RGB565_OFF 12)" = $RGB565_OLD ] || return 0
    mkdir -p "$W/rgb565" && cp "$sf_src" "$W/rgb565/libsf.so" || { rm -rf "$W/rgb565"; return 0; }
    alarmfix_put "$W/rgb565/libsf.so" $RGB565_OFF $RGB565_NEW
    if [ "$(alarmfix_hex "$W/rgb565/libsf.so" $RGB565_OFF 12)" = $RGB565_NEW ] &&
       [ "$(wc -c < "$W/rgb565/libsf.so")" = "$(wc -c < "$sf_src")" ]; then
        chmod 644 "$W/rgb565/libsf.so"
        touch "$X/rgb565" 2>/dev/null && chmod 644 "$X/rgb565" 2>/dev/null || true
        t "rgb565: libsurfaceflinger.so patched for 16-bit RGB_565 opaque surfaces (halves app surface RAM)"
    else
        rm -rf "$W/rgb565" "$X/rgb565"
        t "rgb565: patching copy failed, falling back to RGBX_8888"
    fi
    return 0
}
rgb565_mount() {
    [ -s "$W/rgb565/libsf.so" ] || return 0
    mkdir -p "$R/dev/vdlib" && cp "$W/rgb565/libsf.so" "$R/dev/vdlib/libsurfaceflinger.so" && chmod 644 "$R/dev/vdlib/libsurfaceflinger.so" &&
        mount --bind "$R/dev/vdlib/libsurfaceflinger.so" "$R/$RGB565_LIB"
    if [ "$(alarmfix_hex "$R/$RGB565_LIB" $RGB565_OFF 12)" = $RGB565_NEW ]; then
        return 0
    fi
    umount "$R/$RGB565_LIB" 2>/dev/null || true
    rm -f "$R/dev/vdlib/libsurfaceflinger.so" "$X/rgb565"
    echo "veradroid: rgb565 SurfaceFlinger patch not mounted, reverting to RGBX_8888" >&2
    return 0
}

# Skip audioserver when Kobo has no active Bluetooth A2DP audio (VD_AUDIO=auto|1|0):
# Kobo Libra 2 has no speaker or headphone jack; audio is only used over BlueALSA A2DP.
# Patches exact Thumb-2 service-getter prologues in libmedia.so, libsoundtrigger.so, and libradio.so
# so AudioService / SoundTrigger / Radio return immediately instead of spinning in getService() loops.
# Fail-safe: $X/noaudio is created ONLY after all 3 patched libs are bind-mounted and verified; if
# anything mismatches or fails, $X/noaudio is absent and slim.sh's vd_audio starts audioserver normally.
NOAUDIO_MEDIA_LIB=system/lib/libmedia.so
NOAUDIO_AF_OFF=410716;  NOAUDIO_AF_OLD=2de9f04f8bb0064685488649;  NOAUDIO_AF_NEW=00210160704700bf00bf00bf
NOAUDIO_AP_OFF=417848;  NOAUDIO_AP_OLD=2de9f04f8bb0054680488149;  NOAUDIO_AP_NEW=00210160704700bf00bf00bf
NOAUDIO_CHK_OFF=411916; NOAUDIO_CHK_OLD=70b584b01c48784400680068; NOAUDIO_CHK_NEW=0020704700bf00bf00bf00bf
NOAUDIO_ST_LIB=system/lib/libsoundtrigger.so
NOAUDIO_ST_OFF=26208;   NOAUDIO_ST_OLD=2de9f04f89b004466f487844;  NOAUDIO_ST_NEW=00210160704700bf00bf00bf
NOAUDIO_RAD_LIB=system/lib/libradio.so
NOAUDIO_RAD_OFF=25028;  NOAUDIO_RAD_OLD=2de9f04f89b004466f487844; NOAUDIO_RAD_NEW=00210160704700bf00bf00bf

noaudio_want() {
    [ "${SLIM:-1}" = 1 ] || return 1
    case "${VD_AUDIO:-auto}" in
        0) return 0 ;;
        1) return 1 ;;
    esac
    # VD_AUDIO=auto: keep audioserver if Bluetooth is enabled or an A2DP sink is paired
    [ "$(cat "$SYS/bt.enabled" 2>/dev/null)" = 1 ] && return 1
    type bt_has_a2dp_paired >/dev/null 2>&1 && bt_has_a2dp_paired && return 1
    return 0
}
noaudio_prepare() {
    rm -rf "$W/noaudio" "$X/noaudio"
    noaudio_want || return 0
    na_m=$R/$NOAUDIO_MEDIA_LIB; na_s=$R/$NOAUDIO_ST_LIB; na_r=$R/$NOAUDIO_RAD_LIB
    [ -f "$na_m" ] && [ -f "$na_s" ] && [ -f "$na_r" ] || return 0
    if grep -q '/dev/kfb/noaudio' "$na_m" 2>/dev/null; then
        touch "$X/noaudio" 2>/dev/null && chmod 644 "$X/noaudio" 2>/dev/null || true
        t "noaudio: native libmedia /dev/kfb/noaudio enabled (audioserver skipped)"
        return 0
    fi
    [ "$(alarmfix_hex "$na_m" $NOAUDIO_AF_OFF 12)" = $NOAUDIO_AF_OLD ] &&
    [ "$(alarmfix_hex "$na_m" $NOAUDIO_AP_OFF 12)" = $NOAUDIO_AP_OLD ] &&
    [ "$(alarmfix_hex "$na_m" $NOAUDIO_CHK_OFF 12)" = $NOAUDIO_CHK_OLD ] &&
    [ "$(alarmfix_hex "$na_s" $NOAUDIO_ST_OFF 12)" = $NOAUDIO_ST_OLD ] &&
    [ "$(alarmfix_hex "$na_r" $NOAUDIO_RAD_OFF 12)" = $NOAUDIO_RAD_OLD ] || return 0
    mkdir -p "$W/noaudio" &&
        cp "$na_m" "$W/noaudio/libmedia.so" &&
        cp "$na_s" "$W/noaudio/libsoundtrigger.so" &&
        cp "$na_r" "$W/noaudio/libradio.so" || { rm -rf "$W/noaudio"; return 0; }
    alarmfix_put "$W/noaudio/libmedia.so" $NOAUDIO_AF_OFF $NOAUDIO_AF_NEW
    alarmfix_put "$W/noaudio/libmedia.so" $NOAUDIO_AP_OFF $NOAUDIO_AP_NEW
    alarmfix_put "$W/noaudio/libmedia.so" $NOAUDIO_CHK_OFF $NOAUDIO_CHK_NEW
    alarmfix_put "$W/noaudio/libsoundtrigger.so" $NOAUDIO_ST_OFF $NOAUDIO_ST_NEW
    alarmfix_put "$W/noaudio/libradio.so" $NOAUDIO_RAD_OFF $NOAUDIO_RAD_NEW
    if [ "$(alarmfix_hex "$W/noaudio/libmedia.so" $NOAUDIO_AF_OFF 12)" = $NOAUDIO_AF_NEW ] &&
       [ "$(alarmfix_hex "$W/noaudio/libmedia.so" $NOAUDIO_AP_OFF 12)" = $NOAUDIO_AP_NEW ] &&
       [ "$(alarmfix_hex "$W/noaudio/libmedia.so" $NOAUDIO_CHK_OFF 12)" = $NOAUDIO_CHK_NEW ] &&
       [ "$(alarmfix_hex "$W/noaudio/libsoundtrigger.so" $NOAUDIO_ST_OFF 12)" = $NOAUDIO_ST_NEW ] &&
       [ "$(alarmfix_hex "$W/noaudio/libradio.so" $NOAUDIO_RAD_OFF 12)" = $NOAUDIO_RAD_NEW ] &&
       [ "$(wc -c < "$W/noaudio/libmedia.so")" = "$(wc -c < "$na_m")" ] &&
       [ "$(wc -c < "$W/noaudio/libsoundtrigger.so")" = "$(wc -c < "$na_s")" ] &&
       [ "$(wc -c < "$W/noaudio/libradio.so")" = "$(wc -c < "$na_r")" ]; then
        chmod 644 "$W/noaudio/libmedia.so" "$W/noaudio/libsoundtrigger.so" "$W/noaudio/libradio.so"
        t "noaudio: patched libmedia/libsoundtrigger/libradio (audioserver skipped, VD_AUDIO=${VD_AUDIO:-auto})"
    else
        rm -rf "$W/noaudio" "$X/noaudio"
        t "noaudio: patching copy failed, keeping audioserver"
    fi
    return 0
}
noaudio_mount() {
    [ -s "$W/noaudio/libmedia.so" ] && [ -s "$W/noaudio/libsoundtrigger.so" ] && [ -s "$W/noaudio/libradio.so" ] || return 0
    mkdir -p "$R/dev/vdlib" &&
        cp "$W/noaudio/libmedia.so" "$R/dev/vdlib/libmedia.so" &&
        cp "$W/noaudio/libsoundtrigger.so" "$R/dev/vdlib/libsoundtrigger.so" &&
        cp "$W/noaudio/libradio.so" "$R/dev/vdlib/libradio.so" &&
        chmod 644 "$R/dev/vdlib/libmedia.so" "$R/dev/vdlib/libsoundtrigger.so" "$R/dev/vdlib/libradio.so" &&
        mount --bind "$R/dev/vdlib/libmedia.so" "$R/$NOAUDIO_MEDIA_LIB" &&
        mount --bind "$R/dev/vdlib/libsoundtrigger.so" "$R/$NOAUDIO_ST_LIB" &&
        mount --bind "$R/dev/vdlib/libradio.so" "$R/$NOAUDIO_RAD_LIB"
    if [ "$(alarmfix_hex "$R/$NOAUDIO_MEDIA_LIB" $NOAUDIO_AF_OFF 12)" = $NOAUDIO_AF_NEW ] &&
       [ "$(alarmfix_hex "$R/$NOAUDIO_MEDIA_LIB" $NOAUDIO_AP_OFF 12)" = $NOAUDIO_AP_NEW ] &&
       [ "$(alarmfix_hex "$R/$NOAUDIO_MEDIA_LIB" $NOAUDIO_CHK_OFF 12)" = $NOAUDIO_CHK_NEW ] &&
       [ "$(alarmfix_hex "$R/$NOAUDIO_ST_LIB" $NOAUDIO_ST_OFF 12)" = $NOAUDIO_ST_NEW ] &&
       [ "$(alarmfix_hex "$R/$NOAUDIO_RAD_LIB" $NOAUDIO_RAD_OFF 12)" = $NOAUDIO_RAD_NEW ]; then
        touch "$X/noaudio" 2>/dev/null && chmod 644 "$X/noaudio" 2>/dev/null || true
        return 0
    fi
    umount "$R/$NOAUDIO_RAD_LIB" 2>/dev/null || true
    umount "$R/$NOAUDIO_ST_LIB" 2>/dev/null || true
    umount "$R/$NOAUDIO_MEDIA_LIB" 2>/dev/null || true
    rm -f "$R/dev/vdlib/libmedia.so" "$R/dev/vdlib/libsoundtrigger.so" "$R/dev/vdlib/libradio.so" "$X/noaudio"
    echo "veradroid: noaudio patch not mounted, keeping audioserver" >&2
    return 0
}

# Slim Zygote preloaded-classes (drops 267 telephony/NFC/camera/print/SIP/HDMI/OpenGL classes).
preloaded_slim_mount() {
    [ "${SLIM:-1}" = 1 ] && [ "${SLIM_PRELOAD:-1}" != 0 ] || return 0
    [ -s "$VD/boot/preloaded-classes-slim" ] && [ -f "$R/system/etc/preloaded-classes" ] || return 0
    mkdir -p "$R/dev/vdlib" && cp "$VD/boot/preloaded-classes-slim" "$R/dev/vdlib/preloaded-classes" &&
        chmod 644 "$R/dev/vdlib/preloaded-classes" &&
        mount --bind "$R/dev/vdlib/preloaded-classes" "$R/system/etc/preloaded-classes" 2>/dev/null || {
        rm -f "$R/dev/vdlib/preloaded-classes"
    }
    return 0
}

# Drop CAP_BLOCK_SUSPEND and CAP_WAKE_ALARM from healthd so it cannot arm 10-min CLOCK_BOOTTIME_ALARM
# wakeups or hold EPOLLWAKEUP wakeup sources while frozen. NOCAP_FIX=0 disables.
nocap_mount() {
    [ "${NOCAP_FIX:-1}" = 0 ] && return 0
    [ -f "$VD/bin/vdnocap" ] && [ -f "$R/sbin/healthd" ] && [ ! -L "$R/sbin/healthd" ] || return 0
    mkdir -p "$R/dev/vdlib" && cp "$VD/bin/vdnocap" "$R/dev/vdlib/vdnocap" && chmod 755 "$R/dev/vdlib/vdnocap" &&
        : > "$R/dev/vdlib/healthd.real" && mount --bind "$R/sbin/healthd" "$R/dev/vdlib/healthd.real" || {
        umount "$R/dev/vdlib/healthd.real" 2>/dev/null; rm -f "$R/dev/vdlib/vdnocap" "$R/dev/vdlib/healthd.real"; return 0; }
    if "$R/dev/vdlib/vdnocap" /bin/sh -c 'exit 0' 2>/dev/null; then
        mount --bind "$R/dev/vdlib/vdnocap" "$R/sbin/healthd" && return 0
    fi
    umount "$R/dev/vdlib/healthd.real" 2>/dev/null; rm -f "$R/dev/vdlib/vdnocap" "$R/dev/vdlib/healthd.real"
    echo "veradroid: healthd capability wrapper not mounted" >&2
    return 0
}

# Recursively clean one matched entry. A real directory is descended into with a shell
# glob (never `rm -rf`/follow), while every symlink is unlinked and never traversed.
wr_purge_entry() {
    local _wrp_e=$1 _wrp_c
    if [ -L "$_wrp_e" ]; then
        rm -f "$_wrp_e" 2>/dev/null || true
        return 0
    fi
    if [ -d "$_wrp_e" ]; then
        for _wrp_c in "$_wrp_e"/* "$_wrp_e"/.[!.]* "$_wrp_e"/..?*; do
            [ -e "$_wrp_c" ] || [ -L "$_wrp_c" ] || continue
            wr_purge_entry "$_wrp_c"
        done
        rmdir "$_wrp_e" 2>/dev/null || true
        return 0
    fi
    [ -f "$_wrp_e" ] && rm -f "$_wrp_e" 2>/dev/null || true
}

# Delete matched entries inside a WeRead-owned directory. safe_path_no_symlink() rejects a
# symlinked path component, and wr_purge_entry() never descends through a symlink, so an
# app-planted link can never make root delete outside WeRead's data dir.
wr_purge_files() {
    local _wrp_base=$1 _wrp_rel=$2 _wrp_pat=$3 _wrp_dir _wrp_f
    case "$_wrp_rel" in ''|/*|..|../*|*/..|*/../*) return 0 ;; esac
    safe_path_no_symlink "$_wrp_base" "$_wrp_rel" || return 0
    _wrp_dir="$_wrp_base/$_wrp_rel"
    [ -d "$_wrp_dir" ] && [ ! -L "$_wrp_dir" ] || return 0
    for _wrp_f in "$_wrp_dir"/$_wrp_pat; do
        [ -e "$_wrp_f" ] || [ -L "$_wrp_f" ] || continue
        wr_purge_entry "$_wrp_f"
    done
}

container_start() {
    # Reset oom_score_adj to 0 so restarted Android container never inherits -800 from watchdog/cmd.
    echo 0 > /proc/self/oom_score_adj 2>/dev/null || true
    # Keep $SYS/version in sync with $VD/VERSION across fresh installs and incremental upgrades
    if [ -f "$VD/VERSION" ] && [ -d "$SYS" ]; then
        if ! cmp -s "$VD/VERSION" "$SYS/version" 2>/dev/null; then
            cp "$VD/VERSION" "$SYS/version.tmp" 2>/dev/null && mv -f "$SYS/version.tmp" "$SYS/version" 2>/dev/null || true
        fi
    fi
    # Prevent Android init.rc `mount rootfs rootfs / ro remount` from flipping the
    # shared ext4 loop superblock (/dev/loop0 holding both rootfs and /data) read-only!
    if [ -w "$R/init.rc" ] && grep -q '^[[:space:]]*mount rootfs rootfs / ro remount' "$R/init.rc" 2>/dev/null; then
        sed -i 's|^[[:space:]]*mount rootfs rootfs / ro remount|# disabled for kobo shared loop: &|' "$R/init.rc" \
            && t "container: patched init.rc (disabled ro remount of shared loop superblock)"
    fi
    if grep -q '^[[:space:]]*chmod 0777 /dev/kfb$' "$R/init.kindle.rc" 2>/dev/null; then
        sed -i 's|^\([[:space:]]*chmod \)0777 /dev/kfb$|\11777 /dev/kfb|' "$R/init.kindle.rc" \
            && t "container: preserved sticky bit on /dev/kfb in init.kindle.rc"
    fi
    # Install Bionic madvise shim and wire into init.kindle.rc LD_PRELOAD ahead of
    # libvdshim.so so this shim's open() interposer sees every WeRead log open.
    if [ -f "$VD/bin/libkobo_madvise.so" ] && [ -d "$R/system/lib" ] \
        && [ ! -L "$R/system" ] && [ ! -L "$R/system/lib" ]; then
        if [ -L "$R/system/lib/libkobo_madvise.so" ] || [ -d "$R/system/lib/libkobo_madvise.so" ]; then
            t "container: unsafe libkobo_madvise.so destination"
        else
            if ! cmp -s "$VD/bin/libkobo_madvise.so" "$R/system/lib/libkobo_madvise.so"; then
                _lm_new=$(mktemp "$R/system/lib/.libkobo_madvise.XXXXXX") || _lm_new=
                if [ -n "$_lm_new" ] && cp "$VD/bin/libkobo_madvise.so" "$_lm_new" \
                    && chmod 644 "$_lm_new" \
                    && mv -f "$_lm_new" "$R/system/lib/libkobo_madvise.so"; then
                    t "container: installed libkobo_madvise.so"
                else
                    if [ -n "$_lm_new" ]; then rm -f "$_lm_new"; fi
                    t "container: libkobo_madvise.so install failed"
                fi
            fi
            if [ -f "$R/system/lib/libkobo_madvise.so" ] && [ -w "$R/init.kindle.rc" ]; then
                if grep -q '^\([[:blank:]]*export LD_PRELOAD \)/system/lib/libvdshim\.so[[:space:]]*$' "$R/init.kindle.rc" 2>/dev/null; then
                    sed -i 's|^\([[:blank:]]*export LD_PRELOAD \)/system/lib/libvdshim\.so[[:space:]]*$|\1/system/lib/libkobo_madvise.so:/system/lib/libvdshim.so|' "$R/init.kindle.rc" \
                        && t "container: enabled libkobo_madvise.so in init.kindle.rc LD_PRELOAD"
                elif grep -q '^\([[:blank:]]*export LD_PRELOAD \)/system/lib/libvdshim\.so:/system/lib/libkobo_madvise\.so[[:space:]]*$' "$R/init.kindle.rc" 2>/dev/null; then
                    sed -i 's|^\([[:blank:]]*export LD_PRELOAD \)/system/lib/libvdshim\.so:/system/lib/libkobo_madvise\.so[[:space:]]*$|\1/system/lib/libkobo_madvise.so:/system/lib/libvdshim.so|' "$R/init.kindle.rc" \
                        && t "container: reordered libkobo_madvise.so before libvdshim.so in init.kindle.rc"
                elif ! grep -q '^[[:blank:]]*export LD_PRELOAD /system/lib/libkobo_madvise\.so:/system/lib/libvdshim\.so[[:space:]]*$' "$R/init.kindle.rc" 2>/dev/null; then
                    t "container: init.kindle.rc LD_PRELOAD line not recognized"
                fi
            fi
        fi
    fi
    # Install Kobo BlueALSA primary Audio HAL so AudioFlinger can stream 44.1kHz PCM to /dev/kfb/audio.fifo
    if [ -f "$VD/bin/audio.primary.kindle.so" ] && [ -d "$R/system/lib/hw" ]; then
        if ! cmp -s "$VD/bin/audio.primary.kindle.so" "$R/system/lib/hw/audio.primary.kindle.so"; then
            cp "$VD/bin/audio.primary.kindle.so" "$R/system/lib/hw/audio.primary.kindle.so.new" \
                && chmod 644 "$R/system/lib/hw/audio.primary.kindle.so.new" \
                && mv -f "$R/system/lib/hw/audio.primary.kindle.so.new" "$R/system/lib/hw/audio.primary.kindle.so" \
                && t "container: installed audio.primary.kindle.so (BlueALSA A2DP HAL)"
        fi
    fi
    # Install Kobo-rebranded VeraHome.apk when staged in $VD/bin/VeraHome.apk
    if [ -f "$VD/bin/VeraHome.apk" ] && [ -d "$R/system/priv-app/VeraHome" ]; then
        if ! cmp -s "$VD/bin/VeraHome.apk" "$R/system/priv-app/VeraHome/VeraHome.apk"; then
            cp "$VD/bin/VeraHome.apk" "$R/system/priv-app/VeraHome/VeraHome.apk.new" \
                && chmod 644 "$R/system/priv-app/VeraHome/VeraHome.apk.new" \
                && mv -f "$R/system/priv-app/VeraHome/VeraHome.apk.new" "$R/system/priv-app/VeraHome/VeraHome.apk" \
                && rm -rf "$R/system/priv-app/VeraHome/oat" \
                && rm -f "$SYS/data/dalvik-cache/arm/system@priv-app@VeraHome@VeraHome.apk@classes.dex" \
                && t "container: installed Kobo VeraHome.apk (cleared stale odex)"
        fi
    fi
    # Install Kobo VeraIME.apk when staged in $VD/bin/VeraIME.apk
    if [ -f "$VD/bin/VeraIME.apk" ] && [ -d "$R/system/app/VeraIME" ]; then
        if ! cmp -s "$VD/bin/VeraIME.apk" "$R/system/app/VeraIME/VeraIME.apk"; then
            cp "$VD/bin/VeraIME.apk" "$R/system/app/VeraIME/VeraIME.apk.new" \
                && chmod 644 "$R/system/app/VeraIME/VeraIME.apk.new" \
                && mv -f "$R/system/app/VeraIME/VeraIME.apk.new" "$R/system/app/VeraIME/VeraIME.apk" \
                && rm -rf "$R/system/app/VeraIME/oat" \
                && rm -f "$SYS/data/dalvik-cache/arm/system@app@VeraIME@VeraIME.apk@classes.dex" \
                && t "container: installed Kobo VeraIME.apk (cleared stale odex)"
        fi
    fi
    # Install Wi-Fi-transport-enabled ethernet-service.jar so apps (WeRead offline book
    # download, etc.) see TYPE_WIFI + TRANSPORT_WIFI on shared hostnet wlan0
    if [ -f "$VD/bin/ethernet-service-wifi.jar" ] && [ -d "$R/system/framework" ]; then
        if ! cmp -s "$VD/bin/ethernet-service-wifi.jar" "$R/system/framework/ethernet-service.jar"; then
            cp "$VD/bin/ethernet-service-wifi.jar" "$R/system/framework/ethernet-service.jar.new" \
                && chmod 644 "$R/system/framework/ethernet-service.jar.new" \
                && mv -f "$R/system/framework/ethernet-service.jar.new" "$R/system/framework/ethernet-service.jar" \
                && rm -f "$R/system/framework/oat/arm/ethernet-service.odex" \
                && rm -f "$SYS/data/dalvik-cache/arm/system@framework@ethernet-service.jar@classes.dex" \
                && t "container: installed Wi-Fi-transport ethernet-service.jar"
        fi
    fi
    # Install WeRead-only runtime optimizer DEX (FontSizeCache + ReaderPageRelease + SegDictRelease)
    if [ -f "$VD/bin/kobo-weread-opt.jar" ] && [ -d "$R/system/framework" ]; then
        if ! cmp -s "$VD/bin/kobo-weread-opt.jar" "$R/system/framework/kobo-weread-opt.jar"; then
            cp "$VD/bin/kobo-weread-opt.jar" "$R/system/framework/kobo-weread-opt.jar.new" \
                && chmod 644 "$R/system/framework/kobo-weread-opt.jar.new" \
                && mv -f "$R/system/framework/kobo-weread-opt.jar.new" "$R/system/framework/kobo-weread-opt.jar" \
                && t "container: installed kobo-weread-opt.jar"
        fi
    fi
    # Declare unavailable hardware features (camera/GPS/NFC/telephony) so apps skip probing them
    if [ -f "$VD/boot/veradroid_eink_unavailable_features.xml" ] && [ -d "$R/system/etc/permissions" ]; then
        uf_dst="$R/system/etc/permissions/veradroid_eink_unavailable_features.xml"
        if ! cmp -s "$VD/boot/veradroid_eink_unavailable_features.xml" "$uf_dst" 2>/dev/null; then
            cp "$VD/boot/veradroid_eink_unavailable_features.xml" "$uf_dst.new" \
                && chmod 644 "$uf_dst.new" \
                && mv -f "$uf_dst.new" "$uf_dst" \
                && t "container: installed veradroid_eink_unavailable_features.xml"
        fi
    fi
    alarmfix_prepare
    onepage_prepare
    rgb565_prepare
    noaudio_prepare
    fonts_dir_prepare
    sysfont_prepare
    hosts_prepare
    type skia_opt_sync >/dev/null 2>&1 && skia_opt_sync
    fstrim_defuse
    appdata_owner_fix      # VeraHome / VeraIME 的数据目录属主要和 packages.list 一致，否则 installd 不让它有数据目录
    # Purge any cached WeRead self-update metadata (KVAppUpdate/KVAppUpdateFile), downloaded update APKs,
    # and queued telemetry/crash upload spools (BusReport / Bugly uploads / oversized bugly_db_).
    # WeRead owns these dirs, so every path is symlink-checked and only regular files are unlinked.
    wr_app=data/data/com.tencent.weread.eink
    wr_purge_files "$SYS" "$wr_app/databases/kv" 'KVAppUpdate*'
    for _wr_kv in "$SYS/$wr_app/databases"/*/kv; do
        [ -d "$_wr_kv" ] && [ ! -L "$_wr_kv" ] || continue
        _wr_rel=${_wr_kv#"$SYS/"}
        wr_purge_files "$SYS" "$_wr_rel" 'KVAppUpdate*'
    done
    wr_purge_files "$SYS" "$wr_app/cache/downloader" '*.apk'
    wr_purge_files "$SYS" "$wr_app/files/BusReport" '*'
    wr_purge_files "$SYS" "$wr_app/files/bugly_upload_file" '*'
    wr_purge_files "$SYS" "$wr_app/files/bugly_upload_zip" '*'
    bdb="$SYS/data/data/com.tencent.weread.eink/databases/bugly_db_"
    if [ -f "$bdb" ] && [ ! -L "$bdb" ] &&
        safe_path_no_symlink "$SYS" "data/data/com.tencent.weread.eink/databases" &&
        [ "$(wc -c < "$bdb" 2>/dev/null || echo 0)" -gt 524288 ]; then
        rm -f "$bdb" "${bdb}-journal" "${bdb}-wal" "${bdb}-shm" 2>/dev/null || true
    fi
    # Koboweread: extract WeRead's bundled 11.3 MB SourceHanSerifCN-Medium OTF once for mmap Typeface caching
    # (avoids inflating 11 MB into un-reclaimable anonymous RAM on first book open).
    wr_font="$SYS/data/local/tmp/kobo-fonts/SourceHanSerifCN-Medium_FDK_motify_strip.otf"
    wr_dir="$SYS/data/local/tmp/kobo-fonts"
    # Harden the extraction target before touching the font: never write through a symlinked
    # tmp dir, an app-owned kobo-fonts dir, or a pre-planted font symlink.
    if [ -L "$SYS/data/local/tmp" ] || [ ! -d "$SYS/data/local/tmp" ]; then
        rm -rf "$SYS/data/local/tmp" 2>/dev/null || true
    fi
    mkdir -p "$SYS/data/local/tmp" 2>/dev/null || true
    chown 0:0 "$SYS/data/local/tmp" 2>/dev/null || true
    chmod 755 "$SYS/data/local/tmp" 2>/dev/null || true
    # Sweep entries a pre-hardening install (or an app) could have planted: any top-level
    # symlink or non-root-owned entry is untrusted and must not survive the 0755 tightening.
    for _lt in "$SYS/data/local/tmp"/* "$SYS/data/local/tmp"/.[!.]* "$SYS/data/local/tmp"/..?*; do
        [ -e "$_lt" ] || [ -L "$_lt" ] || continue
        if [ -L "$_lt" ] || [ "$(stat -c '%u' "$_lt" 2>/dev/null)" != 0 ]; then
            rm -rf "$_lt" 2>/dev/null || true
        fi
    done
    # Root-owned but orphaned temp files from interrupted atomic writes.
    rm -f "$SYS/data/local/tmp"/.vdinst.* "$SYS/data/local/tmp"/.wv.* \
          "$SYS/data/local/tmp"/.kobo.* "$SYS/data/local/tmp"/.wprof.* \
          "$SYS/data/local/tmp/kobo-fonts"/.font.* 2>/dev/null || true
    if [ -L "$wr_dir" ] || [ ! -d "$wr_dir" ] ||
        [ "$(stat -c '%u' "$wr_dir" 2>/dev/null)" != 0 ]; then
        rm -rf "$wr_dir" 2>/dev/null || true
    fi
    mkdir -p "$wr_dir" 2>/dev/null || true
    chown 0:0 "$wr_dir" 2>/dev/null || true
    chmod 755 "$wr_dir" 2>/dev/null || true
    [ -L "$wr_font" ] && rm -f "$wr_font" 2>/dev/null
    if safe_path_no_symlink "$SYS/data" local/tmp/kobo-fonts &&
        { [ ! -f "$wr_font" ] || [ "$(wc -c < "$wr_font" 2>/dev/null || echo 0)" != 11373656 ]; }; then
        for wr_apk in "$SYS"/data/app/com.tencent.weread.eink-*/base.apk; do
            [ -f "$wr_apk" ] || continue
            wr_tmp=$(mktemp "$wr_dir/.font.XXXXXX" 2>/dev/null) || wr_tmp=
            [ -n "$wr_tmp" ] || continue
            if unzip -p "$wr_apk" assets/fonts/SourceHanSerifCN-Medium_FDK_motify_strip.otf > "$wr_tmp" 2>/dev/null \
                && [ "$(wc -c < "$wr_tmp" 2>/dev/null || echo 0)" = 11373656 ]; then
                chmod 644 "$wr_tmp" && mv -f "$wr_tmp" "$wr_font" \
                    && t "container: extracted WeRead bundled font for mmap (11.3 MB)"
            else
                rm -f "$wr_tmp" 2>/dev/null || true
            fi
            break
        done
    fi
    # WeRead SQLite WAL conversion & periodic checkpoint run inside run_in_ns() using Android's
    # built-in /system/xbin/sqlite3 (no dependency on KOReader luajit).
    if [ -f "$SYS/data/system/uiderrors.txt" ]; then
        wc -l < "$SYS/data/system/uiderrors.txt" 2>/dev/null | tr -d ' ' > "$W/uiderr.lines"
    else
        echo 0 > "$W/uiderr.lines"
    fi
    freezer_setup
    setsid busybox unshare -m sh "$VD/boot/veradroid.sh" --in-chroot "$KFB_TOUCH" "$KFB_KEYS_VIRT" "$KFB_KEYS" "$KFB_BTKEYS" </dev/null >>"$LOG" 2>&1 &
    P=$!
    echo "$P" > "$W/pid"
    echo chroot > "$W/mode"
    t "container started (mount-ns + hostnet): init=$P"
    return 0
}

binder_repair() {
    [ -c /dev/binder ] && chmod 666 /dev/binder 2>/dev/null
    return 0
}

weread_sqlite() (
    ulimit -s 8192 2>/dev/null
    chroot "$R" /system/bin/sh -c '
        export PATH=/system/bin:/system/xbin ANDROID_DATA=/data ANDROID_ROOT=/system
        export LD_PRELOAD=/system/lib/libkobo_madvise.so:/system/lib/libvdshim.so
        exec /system/xbin/sqlite3 -batch -bail -cmd ".timeout 5000" "$1" "$2"
    ' sh "$1" "$2"
) 2>/dev/null

run_in_ns() {
    TOUCH=$1 KEYS=$2 PTKEYS=$3 BTKEYS=$4
    mount --make-rprivate / 2>/dev/null || true
    mkdir -p "$R$KLIB_MP" 2>/dev/null || true
    mount --bind "$R" "$R" || exit 1
    # NOTE: Do NOT call `mount -o remount,ro,bind "$R"` with Kobo BusyBox mount:
    # BusyBox drops MS_BIND on remount and turns the entire veradroid-sys.img ext4 superblock read-only!

    mount -t tmpfs -o nosuid,mode=755 tmpfs "$R/dev" || exit 1
    for n in null zero full tty random urandom kmsg fuse; do
        [ -e "/dev/$n" ] && touch "$R/dev/$n" && mount --bind "/dev/$n" "$R/dev/$n"
    done

    # Bind Kobo's out-of-tree /dev/binder and /dev/kobo_madvise into container /dev
    if [ -c /dev/binder ]; then
        chmod 666 /dev/binder 2>/dev/null || true
        touch "$R/dev/binder"
        mount --bind /dev/binder "$R/dev/binder" || { echo "veradroid: failed to bind /dev/binder" >&2; exit 1; }
        chmod 666 "$R/dev/binder" 2>/dev/null || true
    else
        echo "veradroid: /dev/binder missing (binder_linux.ko not loaded)" >&2
        exit 1
    fi
    if [ -c /dev/kobo_madvise ]; then
        chmod 666 /dev/kobo_madvise 2>/dev/null || true
        touch "$R/dev/kobo_madvise"
        mount --bind /dev/kobo_madvise "$R/dev/kobo_madvise" || true
        chmod 666 "$R/dev/kobo_madvise" 2>/dev/null || true
    fi

    touch "$R/dev/vdchroot"
    mkdir -p "$R/dev/socket" "$R/dev/input" "$R/dev/kfb" "$R/dev/pts" "$R/dev/__properties__"
    mkdir -p "$R/dev/vdshm" && chmod 1777 "$R/dev/vdshm"

    for d in "$TOUCH" "$KEYS" "$PTKEYS" "$BTKEYS"; do [ -c "$d" ] && chmod 666 "$d" 2>/dev/null || true; done
    [ -n "$TOUCH" ]  && { touch "$R/dev/input/event0"; mount --bind "$TOUCH"  "$R/dev/input/event0"; }
    [ -n "$KEYS" ]   && { touch "$R/dev/input/event1"; mount --bind "$KEYS"   "$R/dev/input/event1"; }
    [ -n "$PTKEYS" ] && { touch "$R/dev/input/event2"; mount --bind "$PTKEYS" "$R/dev/input/event2"; }
    [ -n "$BTKEYS" ] && { touch "$R/dev/input/event3"; mount --bind "$BTKEYS" "$R/dev/input/event3"; }

    mount --bind "$X" "$R/dev/kfb"
    [ -e /dev/fb0 ] && { touch "$R/dev/epd" "$R/dev/fb0"; mount --bind /dev/fb0 "$R/dev/epd"; mount --bind /dev/fb0 "$R/dev/fb0"; }
    mount -t devpts -o mode=620,ptmxmode=666,newinstance devpts "$R/dev/pts" && ln -s pts/ptmx "$R/dev/ptmx"

    mount -t proc proc "$R/proc" || exit 1
    [ -f "$W/cmdline" ] && mount --bind "$W/cmdline" "$R/proc/cmdline"
    mkdir -p "$R/acct" 2>/dev/null || true
    # Only mount /acct tmpfs when kernel has cgroups; Kobo 4.1.15 has CONFIG_CGROUPS=n.
    [ -f /proc/cgroups ] && mount -t tmpfs -o size=4m,mode=755 tmpfs "$R/acct" 2>/dev/null || true

    mount -t sysfs -o ro sysfs "$R/sys" || exit 1
    for d in sys/fs/selinux sys/fs/bpf sys/fs/pstore sys/kernel/tracing; do
        [ -d "$R/$d" ] && mount -t tmpfs -o ro,size=4k tmpfs "$R/$d" 2>/dev/null || true
    done
    # Provide a valid read-only /sys/kernel/debug/wakeup_sources (standard header + placeholder row)
    # so BatteryStatsService's KernelWakelockReader stops flooding /data/system/dropbox with Slog.wtf traces.
    # Mount writable first for BusyBox compatibility, then remount read-only.
    if [ -d "$R/sys/kernel/debug" ]; then
        if mount -t tmpfs -o size=4k tmpfs "$R/sys/kernel/debug" 2>/dev/null; then
            if [ ! -e /proc/wakelocks ]; then
                printf 'name\t\tactive_count\tevent_count\twakeup_count\texpire_count\tactive_since\ttotal_time\tmax_time\tlast_change\tprevent_suspend_time\nveradroid\t\t0\t\t0\t\t0\t\t0\t\t0\t\t0\t\t0\t\t0\t\t0\n' \
                    > "$R/sys/kernel/debug/wakeup_sources" 2>/dev/null || true
                chmod 444 "$R/sys/kernel/debug/wakeup_sources" 2>/dev/null || true
            fi
            mount -o remount,ro "$R/sys/kernel/debug" 2>/dev/null || true
        fi
    fi

    for rel in data/cache data/media/0/Books data/local/tmp storage/emulated/0; do
        safe_path_no_symlink "$R" "$rel" || { t "container: unsafe rootfs path $rel"; return 1; }
    done
    for rel in cache media/0/Books local/tmp; do
        safe_path_no_symlink "$SYS/data" "$rel" || { t "container: unsafe data path $rel"; return 1; }
    done
    mkdir -p "$SYS/data" && mount --bind "$SYS/data" "$R/data" || return 1
    mount -o remount,bind,nosuid,nodev,noatime "$R/data" 2>/dev/null || true
    mkdir -p "$R/data/cache" "$R/data/media/0/Books" "$R/data/local/tmp" || return 1
    chmod 777 "$R/data/media" "$R/data/media/0" "$R/data/media/0/Books" 2>/dev/null || true
    # Apps only need read + traverse here. A root-owned 0755 tmp keeps a planted symlink
    # or world-writable directory from redirecting font/skia writes.
    chown 0:0 "$R/data/local/tmp" 2>/dev/null && chmod 755 "$R/data/local/tmp" 2>/dev/null || true
    upload_dir_fix 2>/dev/null || true

    # Bind Kobo Books / Documents safely outside /data/media/0 (preserving KindleLibrary compat + clean KoboBooks alias)
    _kdoc=
    if [ -d "$DOCS_DIR" ]; then _kdoc=$DOCS_DIR
    elif [ -d /mnt/onboard/Books ]; then _kdoc=/mnt/onboard/Books
    fi
    if [ -n "$_kdoc" ] && [ -d "$R$KLIB_MP" ]; then
        if klib_link "$R/data"; then
            mount --bind "$_kdoc" "$R$KLIB_MP" 2>/dev/null || true
        fi
    fi
    if [ -d /mnt/onboard/Books ]; then
        mkdir -p "$R/kobo_books" 2>/dev/null || true
        mount --bind /mnt/onboard/Books "$R/kobo_books" 2>/dev/null || true
        if [ -L "$R/data/media/0/KoboBooks" ] || [ ! -e "$R/data/media/0/KoboBooks" ]; then
            ln -sfn /kobo_books "$R/data/media/0/KoboBooks" 2>/dev/null || true
        fi
    elif [ -n "$_kdoc" ]; then
        if [ -L "$R/data/media/0/KoboBooks" ] || [ ! -e "$R/data/media/0/KoboBooks" ]; then
            ln -sfn "$KLIB_MP" "$R/data/media/0/KoboBooks" 2>/dev/null || true
        fi
    fi

    # Bind Kobo fonts & user fonts into Android
    if safe_path_no_symlink "$R/data" media/0/KindleFonts &&
        mkdir -p "$R/data/media/0/KindleFonts" &&
        [ -d /usr/local/Trolltech/QtEmbedded-4.6.2-arm/lib/fonts ]; then
        mount --bind /usr/local/Trolltech/QtEmbedded-4.6.2-arm/lib/fonts "$R/data/media/0/KindleFonts" 2>/dev/null || true
    fi
    # /data/media/0/Fonts stays on the shared ext4 /data tree (bind-mounted from
    # $SYS/data) instead of bind-mounting the VFAT $VD/fonts: Kobo mounts
    # /mnt/onboard with dmask=0022 and ignores chmod, so a VFAT-backed Fonts
    # would stay 0755 root:root and VeraHome (u0_a4) would keep getting EACCES.
    # fonts_dir_prepare() already seeded $VD/fonts into $SYS/data before the
    # container started, so host umtprd (USB MTP) serves the very same files.
    if safe_path_no_symlink "$R/data" media/0/Fonts && mkdir -p "$R/data/media/0/Fonts"; then
        chmod 777 "$R/data/media/0/Fonts" 2>/dev/null || true
    fi
    # Kobo custom fonts (/mnt/onboard/fonts) get their own bind mount.
    # CRITICAL: never remount this read-only. BusyBox mount drops MS_BIND on remount
    # and turns the whole /mnt/onboard vfat superblock read-only. The UI/WebAdmin
    # enforce read-only instead, just like KindleFonts.
    if [ -d /mnt/onboard/fonts ] && safe_path_no_symlink "$R/data" media/0/KoboFonts &&
        mkdir -p "$R/data/media/0/KoboFonts"; then
        mount --bind /mnt/onboard/fonts "$R/data/media/0/KoboFonts" 2>/dev/null || true
    fi

    sysfont_mount
    hosts_mount
    alarmfix_mount
    onepage_mount
    rgb565_mount
    noaudio_mount
    nocap_mount
    preloaded_slim_mount
    # Patched libs are bind-mounted from $R/dev/vdlib; drop the duplicate host /tmp staging copies.
    rm -rf "$W/alarmfix" "$W/onepage" "$W/rgb565" "$W/noaudio" 2>/dev/null || true

    # Switch WeRead WRBook & WRReader SQLite DBs to WAL mode and run periodic offline checkpoint
    # using Android's built-in /system/xbin/sqlite3 (no KOReader dependency).
    if [ -x "$R/system/xbin/sqlite3" ]; then
        for wr_db in "$R"/data/data/com.tencent.weread.eink/databases/[0-9]*/WRBook \
                     "$R"/data/data/com.tencent.weread.eink/databases/[0-9]*/WRReader; do
            [ -f "$wr_db" ] || continue
            wr_rel=${wr_db#$R}
            if ! safe_path_no_symlink "$R" "${wr_rel#/}" ||
                [ -L "${wr_db}-wal" ] || [ -L "${wr_db}-shm" ] || [ -L "${wr_db}-journal" ]; then
                t "container: SQLite maintenance $wr_rel skipped (unsafe path)"
                continue
            fi
            wr_name=${wr_db##*/}
            wr_jm=$(dd if="$wr_db" bs=1 skip=18 count=1 2>/dev/null | od -An -tu1 | tr -d ' \n')
            if [ "$wr_jm" = 2 ]; then
                wr_wal_sz=0
                [ -f "${wr_db}-wal" ] && wr_wal_sz=$(wc -c < "${wr_db}-wal" 2>/dev/null || echo 0)
                wr_stamp="$R/data/local/tmp/kobo-db-maint.$wr_name.stamp"
                wr_now=$(date +%s 2>/dev/null || echo 0)
                wr_last=$(stat -c %Y "$wr_stamp" 2>/dev/null || echo 0)
                if [ "${wr_wal_sz:-0}" -lt 2097152 ] && [ $((wr_now - wr_last)) -lt 604800 ]; then
                    continue
                fi
                # Android 7.1's /system/xbin/sqlite3 is 3.9.3, which silently ignores
                # the 3.18+ optimize pragma; never substitute ANALYZE here.
                wr_sql='PRAGMA wal_checkpoint(TRUNCATE);'
                wr_expected='0|'
            else
                # Defer to WeRead if SQLite may need to recover a rollback journal.
                if [ -s "${wr_db}-journal" ]; then
                    t "container: SQLite WAL $wr_rel deferred (rollback journal present)"
                    continue
                fi
                if ! wr_qc=$(weread_sqlite "$wr_rel" 'PRAGMA quick_check;') || [ "$wr_qc" != ok ]; then
                    t "container: SQLite WAL $wr_rel skipped (quick_check failed: ${wr_qc:-no result})"
                    continue
                fi
                wr_bk="$R/data/local/tmp/wal-backup/$wr_name"
                if safe_path_no_symlink "$R/data" "local/tmp/wal-backup/$wr_name" && [ ! -e "$wr_bk" ]; then
                    mkdir -p "$R/data/local/tmp/wal-backup" 2>/dev/null &&
                        wr_tmp=$(mktemp "$wr_bk.XXXXXX") &&
                        { cp "$wr_db" "$wr_tmp" && mv -f "$wr_tmp" "$wr_bk" || rm -f "$wr_tmp"; }
                fi
                wr_sql='PRAGMA journal_mode=wal;'
                wr_expected=wal
            fi
            wr_new_sidecars=
            for wr_suffix in -wal -shm; do
                [ -e "$wr_db$wr_suffix" ] || [ -L "$wr_db$wr_suffix" ] ||
                    wr_new_sidecars="$wr_new_sidecars $wr_suffix"
            done
            if ! wr_res=$(weread_sqlite "$wr_rel" "$wr_sql"); then wr_res=; fi
            case "$wr_expected:$wr_res" in
                wal:wal|'0|:0|'*) ;;
                *)
                    t "container: SQLite maintenance $wr_rel failed (${wr_res:-no result})"
                    continue ;;
            esac
            wr_own=$(stat -c '%u:%g' "$wr_db" 2>/dev/null) || continue
            wr_mod=$(stat -c '%a' "$wr_db" 2>/dev/null) || continue
            for wr_suffix in $wr_new_sidecars; do
                wr_sidecar=$wr_db$wr_suffix
                if [ -f "$wr_sidecar" ] && [ ! -L "$wr_sidecar" ]; then
                    chown "$wr_own" "$wr_sidecar" 2>/dev/null || true
                    chmod "$wr_mod" "$wr_sidecar" 2>/dev/null || true
                fi
            done
            if [ "$wr_jm" = 2 ] && safe_path_no_symlink "$R/data" "local/tmp/${wr_stamp##*/}"; then
                touch "$wr_stamp" 2>/dev/null || true
            fi
            t "container: SQLite maintenance $wr_rel succeeded ($wr_res)"
        done
    fi

    # Optional rebuilt non-debuggable boot image (tools/kobo/compile-boot-nodebug.sh):
    # bind-mount over /system/framework/arm/boot*.{art,oat} unless disabled.
    bn="$SYS/veradroid/boot-nodebug"
    if [ -d "$SYS/veradroid" ] && overlay_root_owned "$SYS/veradroid" &&
        [ -d "$bn" ] && overlay_root_owned "$bn" &&
        [ -f "$bn/boot.oat" ] && [ -s "$bn/boot.oat" ] && overlay_root_owned "$bn/boot.oat" &&
        [ -f "$bn/boot.art" ] && [ -s "$bn/boot.art" ] && overlay_root_owned "$bn/boot.art" &&
        [ ! -e "$SYS/data/local/tmp/kobo-bootnodebug-disabled" ]; then
        for bf in "$bn"/boot*.art "$bn"/boot*.oat; do
            [ -f "$bf" ] && [ -s "$bf" ] && overlay_root_owned "$bf" || continue
            bt="$R/system/framework/arm/${bf##*/}"
            [ -f "$bt" ] && mount --bind "$bf" "$bt" 2>/dev/null || true
        done
        for of in "$bn"/*.odex; do
            [ -f "$of" ] && [ -s "$of" ] && overlay_root_owned "$of" || continue
            ot="$R/system/framework/oat/arm/${of##*/}"
            [ -f "$ot" ] && mount --bind "$of" "$ot" 2>/dev/null || true
        done
    fi

    # Kobo 4.1.15 kernel lacks CONFIG_FUSE_FS (/dev/fuse); bind-mount zero-FUSE kobo-sdcard
    # over /system/bin/sdcard so vold completes EmulatedVolume::doMount() cleanly without
    # spinning forever on FUSE or stalling apps' getExternalFilesDir() for 60s timeouts.
    if [ ! -c /dev/fuse ] && [ -x "$VD/bin/kobo-sdcard" ] && [ -f "$R/system/bin/sdcard" ]; then
        mount --bind "$VD/bin/kobo-sdcard" "$R/system/bin/sdcard" 2>/dev/null || true
    fi

    umount -l "$R/storage/emulated" 2>/dev/null || true
    mkdir -p "$R/storage/emulated/0"
    safe_path_no_symlink "$R/data" media/0 || return 1
    mount --bind "$R/data/media/0" "$R/storage/emulated/0"

    vd_art_stack "$R/system/build.prop"
    exec "$VD/bin/pivot_init" "$R" mnt /init --second-stage
}
