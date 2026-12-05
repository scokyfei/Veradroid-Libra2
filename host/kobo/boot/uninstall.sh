#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Uninstall the VeraDroid instance that owns this script from Kobo Libra 2
# (N418): release Veradroid-Libra2 or side-by-side Dev veradroid-libra2-dev.
#
# Entry points:
#   NickelMenu: uninstall.sh --nm   (two taps inside 60 s via $CONFIRM_FILE)
#   KOReader:   uninstall.sh --yes  (native ConfirmBox runs before this script)
#   SSH:        uninstall.sh --yes
#
# Only paths owned by this instance are removed. Kobo books, /mnt/onboard/fonts,
# the Kobo system partition, KOReader itself, other NickelMenu entries and the
# other VeraDroid instance stay.
#
# Environment overrides ($VD/$W/$NM_FILE/... ) exist so the behaviour can be
# tested hermetically on a desktop; on the device the defaults apply.

PATH=/usr/bin:/bin:/usr/sbin:/sbin:$PATH; export PATH

# Resolve the install directory from this script's own location when VD is not
# explicitly set. NickelMenu and KOReader both invoke uninstall.sh by absolute
# path, so $0/.. is the instance that owns this script.
# VD must be exported before the /tmp self-stage below: the staged copy has a
# different $0 and must inherit this exact resolved instance.
if [ -z "${VD:-}" ]; then
    VD=$(CDPATH= cd -- "$(dirname -- "$0")/.." 2>/dev/null && pwd)
    export VD
fi

# Normalize a trailing slash before choosing instance-specific defaults.
case "$VD" in
    */) VD=${VD%/} ;;
esac
export VD

# Dev and release instances live side-by-side on one Kobo. Scope every default
# path and marker to this instance so uninstalling Dev never removes release
# entries or release README-INSTALL.txt (and vice versa).
case "$VD" in
    */veradroid-libra2-dev)
        IS_DEV=1
        APP_LABEL="VeraDroid Dev (Android)"
        MENU_LABEL="VeraDroid Dev 卸载"
        ENTRY_MARKER="veradroid-libra2-dev"
        NM_FILE=${NM_FILE:-/mnt/onboard/.adds/nm/veradroid_libra2_dev}
        KO_PLUGIN_DIR=${KO_PLUGIN_DIR:-/mnt/onboard/.adds/koreader/plugins/veradroid_libra2_dev.koplugin}
        README_FILE=${README_FILE:-}
        ;;
    *)
        IS_DEV=0
        APP_LABEL="Veradroid-Libra2 (Android)"
        MENU_LABEL="Veradroid-Libra2 卸载"
        ENTRY_MARKER="Veradroid-Libra2"
        NM_FILE=${NM_FILE:-/mnt/onboard/.adds/nm/Veradroid-Libra2}
        KO_PLUGIN_DIR=${KO_PLUGIN_DIR:-/mnt/onboard/.adds/koreader/plugins/Veradroid-Libra2.koplugin}
        README_FILE=${README_FILE:-/mnt/onboard/README-INSTALL.txt}
        ;;
esac

W=${W:-/tmp/veradroid}
CONFIRM_FILE=${CONFIRM_FILE:-/tmp/veradroid-uninstall.confirm}
MOUNTS_FILE=${MOUNTS_FILE:-/proc/mounts}
UNINSTALL_NO_STAGE=${UNINSTALL_NO_STAGE:-0}

YES=0
STAGED=0
for arg in "$@"; do
    case "$arg" in
        --nm) ;;          # NickelMenu mode: default two-tap confirmation below
        --yes) YES=1 ;;   # KOReader already showed its native ConfirmBox
        --staged) STAGED=1 ;;
    esac
done

# Self-stage into /tmp. rm -rf "$VD" must never unlink this script while BusyBox
# is still reading it from the vfat Kobo partition.
if [ "$STAGED" = 0 ] && [ "$UNINSTALL_NO_STAGE" != 1 ]; then
    _stage=/tmp/veradroid-uninstall.$$.sh
    cp "$0" "$_stage" 2>/dev/null || {
        echo "卸载失败：无法把卸载脚本复制到 /tmp。" >&2
        exit 1
    }
    chmod 755 "$_stage" 2>/dev/null || true
    exec /bin/sh "$_stage" --staged "$@"
fi

cd / 2>/dev/null || exit 1

# The lock and all temporary state live outside $VD so they survive its deletion.
LOCK=$W/localupdate.lock
LOCK_OWNED=0
CLEAN_CONFIRM=0
CLEAN_W=0
FW_STAGE=
NEED_FW_RESTORE=0

release_lock() {
    [ "$LOCK_OWNED" = 1 ] || return 0
    if [ "$(cat "$LOCK/pid" 2>/dev/null)" = "$$" ]; then
        rm -f "$LOCK/pid" 2>/dev/null || true
        rmdir "$LOCK" 2>/dev/null || true
    fi
    LOCK_OWNED=0
}

cleanup() {
    _rc=$?
    [ "$STAGED" = 1 ] && rm -f "$0" 2>/dev/null || true
    [ "$CLEAN_CONFIRM" = 1 ] && rm -f "$CONFIRM_FILE" 2>/dev/null || true
    # Always restore Nickel if Android was stopped, even if the hard barrier or
    # a failed deletion aborts the script before the normal restore point.
    [ "$NEED_FW_RESTORE" = 1 ] && uninst_fw_restore
    release_lock
    [ "$CLEAN_W" = 1 ] && rm -rf "$W" 2>/dev/null || true
    [ -z "$FW_STAGE" ] || rm -rf "$FW_STAGE" 2>/dev/null || true
    exit "$_rc"
}
trap cleanup EXIT

# ------------------------------------------------------------------ guardrails

case "$W" in
    ''|'/'|'/mnt'|'/mnt/onboard'|'/mnt/onboard/.adds')
        echo "卸载中止：临时目录不安全（$W），未删除任何文件。" >&2
        exit 1 ;;
esac
case "$VD" in
    ''|'/'|'/mnt'|'/mnt/onboard'|'/mnt/onboard/.adds')
        echo "卸载中止：安装目录不安全（$VD），未删除任何文件。" >&2
        exit 1 ;;
esac
if [ -L "$VD" ]; then
    echo "卸载中止：安装目录是符号链接（$VD），未删除任何文件。" >&2
    exit 1
fi
if [ -d "$VD" ]; then
    if [ ! -f "$VD/boot/veradroid.sh" ] && [ ! -f "$VD/VERSION" ] && [ ! -f "$VD/veradroid-sys.img" ]; then
        echo "卸载中止：$VD 不像 $APP_LABEL 安装目录，未删除任何文件。" >&2
        exit 1
    fi
fi

# --------------------------------------------------------- two-tap confirmation

if [ "$YES" != 1 ]; then
    now=$(date +%s 2>/dev/null || echo 0)
    ts=$(cat "$CONFIRM_FILE" 2>/dev/null || true)
    case "$ts" in
        ''|*[!0-9]*) ts= ;;
    esac
    if [ -n "$ts" ] && [ $((now - ts)) -ge 0 ] && [ $((now - ts)) -le 60 ]; then
        rm -f "$CONFIRM_FILE" 2>/dev/null || true
        CLEAN_CONFIRM=1
    else
        printf '%s\n' "$now" > "$CONFIRM_FILE" 2>/dev/null || {
            echo "卸载失败：无法写入确认文件 $CONFIRM_FILE。" >&2
            exit 1
        }
        cat <<EOF
确认卸载 $APP_LABEL？
将删除该实例的 Android 系统镜像、应用及启动入口（保留 Kobo 书籍与自定义字体）。
请在 60 秒内再次点击「$MENU_LABEL」确认删除。
EOF
        exit 0
    fi
else
    CLEAN_CONFIRM=1
fi

# ------------------------------------------------------------------------ lock

acquire_lock() {
    mkdir -p "$W" 2>/dev/null || return 1
    _i=0
    while [ "$_i" -lt 15 ]; do
        if mkdir "$LOCK" 2>/dev/null; then
            printf '%s\n' "$$" > "$LOCK/pid" 2>/dev/null || true
            LOCK_OWNED=1
            return 0
        fi
        _lp=$(cat "$LOCK/pid" 2>/dev/null || true)
        case "$_lp" in
            ''|*[!0-9]*) ;;
            *)
                if ! kill -0 "$_lp" 2>/dev/null; then
                    rm -rf "$LOCK" 2>/dev/null || true
                    continue
                fi ;;
        esac
        _i=$((_i + 1))
        sleep 1
    done
    return 1
}

if ! acquire_lock; then
    echo "卸载中止：另一个更新或卸载任务正在进行中，请稍后重试。" >&2
    exit 1
fi

# ------------------------------------------------------ stop & mount barrier

pid_alive() {
    _p=$(cat "$W/pid" 2>/dev/null) || return 1
    case "$_p" in
        ''|*[!0-9]*) return 1 ;;
    esac
    kill -0 "$_p" 2>/dev/null
}

has_active_mounts() {
    [ -f "$MOUNTS_FILE" ] || return 1
    awk -v vd="$VD" '$2 == vd || index($2, vd "/") == 1 { found = 1 } END { exit found ? 0 : 1 }' "$MOUNTS_FILE"
}

# Mounts owned by the OTHER side-by-side VeraDroid instance (release vs dev).
has_other_instance_mounts() {
    [ -f "$MOUNTS_FILE" ] || return 1
    awk -v vd="$VD" '
        $2 == vd || index($2, vd "/") == 1 { next }
        {
            i = index($2, "/.adds/")
            if (!i) next
            p = substr($2, i + 7)
            split(p, a, "/")
            if (a[1] ~ /^[Vv]eradroid-[Ll]ibra2/) found = 1
        }
        END { exit found ? 0 : 1 }
    ' "$MOUNTS_FILE"
}

# Android is running under a DIFFERENT instance: its pid is alive, this instance
# owns no mount, and either $W/instance names another install or $MOUNTS_FILE
# shows a mount under another .adds/Veradroid-Libra2* path.
other_instance_running() {
    pid_alive || return 1
    has_active_mounts && return 1
    if [ -f "$W/instance" ]; then
        _oi=$(cat "$W/instance" 2>/dev/null || true)
        if [ -n "$_oi" ] && [ "$_oi" != "$VD" ]; then
            return 0
        fi
    fi
    has_other_instance_mounts
}

# This instance owns the running Android (mounts or a pid that is not another
# instance's). Only then may uninstall.sh stop it.
this_instance_running() {
    has_active_mounts && return 0
    pid_alive || return 1
    other_instance_running && return 1
    return 0
}

# Restore Nickel/KOReader from the libraries staged before $VD is deleted. Runs
# in a subshell: sourcing common.sh resets W/VD/X, and on-device the original
# $VD/bin/fbdepth would already be gone when framework_start needs it.
uninst_fw_restore() {
    [ "$NEED_FW_RESTORE" = 1 ] || return 0
    # At most once: cleanup() may call this after the normal restore point.
    NEED_FW_RESTORE=0
    [ -n "$FW_STAGE" ] || return 0
    [ -f "$FW_STAGE/lib/common.sh" ] && [ -f "$FW_STAGE/lib/framework.sh" ] || return 0
    (
        _uw=$W
        _uvd=$VD
        . "$FW_STAGE/lib/common.sh" || exit 1
        W=$_uw
        VD=$_uvd
        X=$W/kfb
        LOG=$W/veradroid.log
        SYS=$VD/sys
        R=$SYS/rootfs
        [ -f "$FW_STAGE/lib/kobo.sh" ] && . "$FW_STAGE/lib/kobo.sh"
        . "$FW_STAGE/lib/framework.sh" || exit 1
        [ -x "$FW_STAGE/bin/fbdepth" ] && FBDEPTH=$FW_STAGE/bin/fbdepth
        [ -x "$FW_STAGE/bin/fbink" ] && FBINK=$FW_STAGE/bin/fbink
        framework_start
    ) >/dev/null 2>&1 || true
}

# Stage everything needed to restore the Kobo UI after $VD is deleted, then stop
# Android WITHOUT letting stop.sh restart Nickel (restarting marker), so SSH is
# not dropped mid-delete and the UI returns only after the deletion is durable.
trap '' HUP
if this_instance_running; then
    FW_STAGE=/tmp/vd-uninst-fw.$$
    rm -rf "$FW_STAGE" 2>/dev/null || true
    if mkdir -p "$FW_STAGE/lib" "$FW_STAGE/bin" 2>/dev/null; then
        for _fl in common.sh kobo.sh framework.sh; do
            [ -f "$VD/boot/lib/$_fl" ] && cp -f "$VD/boot/lib/$_fl" "$FW_STAGE/lib/$_fl" 2>/dev/null || true
        done
        for _fb in fbdepth fbink; do
            [ -x "$VD/bin/$_fb" ] && cp -f "$VD/bin/$_fb" "$FW_STAGE/bin/$_fb" 2>/dev/null || true
        done
    fi
    if [ -f "$VD/boot/stop.sh" ]; then
        mkdir -p "$W" 2>/dev/null || true
        touch "$W/restarting" 2>/dev/null || true
        sh "$VD/boot/stop.sh" >/dev/null 2>&1 || true
        rm -f "$W/restarting" 2>/dev/null || true
        if [ -d "$W/fw" ] && [ -f "$FW_STAGE/lib/common.sh" ] && [ -f "$FW_STAGE/lib/framework.sh" ]; then
            NEED_FW_RESTORE=1
        fi
    fi
fi

# Hard barrier: never delete anything while Android or its bind mounts are alive.
if this_instance_running; then
    echo "卸载中止：检测到 Android 仍在运行或存在未释放的挂载点，请重启 Kobo 后重试。"
    exit 1
fi

# ------------------------------------------------------- scoped deletion only

if [ -d "$VD" ]; then
    rm -rf "$VD" || {
        echo "卸载失败：无法完整删除 $VD。" >&2
        exit 1
    }
fi

if [ -f "$NM_FILE" ] && [ ! -L "$NM_FILE" ] && grep -Fq -- "$ENTRY_MARKER" "$NM_FILE" 2>/dev/null; then
    rm -f "$NM_FILE"
fi

if [ -d "$KO_PLUGIN_DIR" ] && [ ! -L "$KO_PLUGIN_DIR" ] &&
    { grep -Fq -- "$ENTRY_MARKER" "$KO_PLUGIN_DIR/main.lua" 2>/dev/null ||
      grep -Fq -- "$ENTRY_MARKER" "$KO_PLUGIN_DIR/_meta.lua" 2>/dev/null; }; then
    rm -rf "$KO_PLUGIN_DIR" "$KO_PLUGIN_DIR.old" "$KO_PLUGIN_DIR.new"
fi

if [ -n "$README_FILE" ] && [ -f "$README_FILE" ] && [ ! -L "$README_FILE" ] &&
    grep -Fq -- "$ENTRY_MARKER" "$README_FILE" 2>/dev/null; then
    rm -f "$README_FILE"
fi

rm -f "$CONFIRM_FILE" 2>/dev/null || true
# Make the deletion durable BEFORE restarting Nickel; SSH stays alive throughout.
sync
if [ "$NEED_FW_RESTORE" = 1 ] && [ -d "$W/fw" ]; then
    uninst_fw_restore
fi
# Uninstalling Dev while release Veradroid-Libra2 is running must never delete
# release's live pid/instance/state under the shared $W.
if other_instance_running; then
    CLEAN_W=0
else
    CLEAN_W=1
fi
release_lock
[ "$CLEAN_W" = 1 ] && rm -rf "$W" 2>/dev/null || true
[ -z "$FW_STAGE" ] || rm -rf "$FW_STAGE" 2>/dev/null || true
sync

cat <<EOF
$APP_LABEL 已卸载。
已删除该实例的 Android 系统目录与启动入口（Kobo 书籍与字体不受影响）。
EOF
if [ "$IS_DEV" = 1 ]; then
    echo "正式版 Veradroid-Libra2 的启动入口与 README-INSTALL.txt 未受影响。"
fi
cat <<'EOF'
请重启 Kobo 以刷新菜单并彻底释放内核模块。
EOF
exit 0
