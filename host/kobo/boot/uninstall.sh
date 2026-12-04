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
    release_lock
    [ "$CLEAN_W" = 1 ] && rm -rf "$W" 2>/dev/null || true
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

if pid_alive || has_active_mounts; then
    if [ -f "$VD/boot/stop.sh" ]; then
        mkdir -p "$W" 2>/dev/null || true
        touch "$W/restarting" 2>/dev/null || true
        sh "$VD/boot/stop.sh" >/dev/null 2>&1 || true
        rm -f "$W/restarting" 2>/dev/null || true
    fi
fi

# Hard barrier: never delete anything while Android or its bind mounts are alive.
if pid_alive || has_active_mounts; then
    echo "卸载中止：检测到 Android 仍在运行或存在未释放的挂载点，请重启 Kobo 后重试。"
    exit 1
fi

# ------------------------------------------------------- scoped deletion only

CLEAN_W=1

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
release_lock
rm -rf "$W" 2>/dev/null || true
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
