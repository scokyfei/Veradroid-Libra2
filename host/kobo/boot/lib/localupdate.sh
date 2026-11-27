#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Offline incremental updater for VeraDroid on Kobo Libra 2 (N418).
#
# Drop Veradroid-Libra2-<ver>-upgrade.zip (or -full.zip) into:
#   /mnt/onboard/.adds/Veradroid-Libra2/update/
# It will be applied automatically on next launch (NickelMenu or KOReader),
# or manually via:
#   sh /mnt/onboard/.adds/Veradroid-Libra2/boot/lib/localupdate.sh check
#   sh /mnt/onboard/.adds/Veradroid-Libra2/boot/lib/localupdate.sh install [--force] [--quiet]
#
# Preserves 100% of user data: veradroid-sys.img (/data), settings.conf,
# apps/, fonts/, screensaver/, logs/. Updates boot/, bin/, models/, kmod/,
# VERSION, NickelMenu entry (if .adds/nm exists), and KOReader plugin (if .adds/koreader exists).

PATH=/usr/bin:/bin:/usr/sbin:/sbin:$PATH; export PATH
VD=${VD:-$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)}
W=/tmp/veradroid
LOCK=$W/localupdate.lock
UPD=$VD/update
STAGE=$VD/state/update.stage
BAK=$VD/state/upgrade.bak
LOG=$VD/logs/localupdate.log
NM_DIR=/mnt/onboard/.adds/nm
KO_PLUGINS=/mnt/onboard/.adds/koreader/plugins

MODE=${1:-check}
shift 2>/dev/null || true
FORCE=0
QUIET=0
for arg in "$@"; do
    case "$arg" in
        --force) FORCE=1 ;;
        --quiet) QUIET=1 ;;
    esac
done

lg() { echo "[$(date '+%F %T')] $*" 2>/dev/null >> "$LOG" || true; }
say() { [ "$QUIET" = 1 ] || echo "$*"; lg "$*"; }

cur_ver() {
    head -1 "$VD/VERSION" 2>/dev/null | sed 's/-.*//' | tr -cd '0-9.'
}

ver_gt() { # returns 0 if $1 > $2
    [ "$1" = "$2" ] && return 1
    printf '%s\n%s\n' "$1" "$2" | awk -F. '
        NR == 1 { n1 = split($0, a, ".") }
        NR == 2 { n2 = split($0, b, ".") }
        END {
            n = n1 > n2 ? n1 : n2
            for (i = 1; i <= n; i++) {
                x = a[i] + 0; y = b[i] + 0
                if (x > y) exit 0
                if (x < y) exit 1
            }
            exit 1
        }'
}

write_result() {
    {
        echo "time=$(date '+%F %T')"
        for kv in "$@"; do printf '%s\n' "$kv"; done
    } > "$UPD/result.txt.tmp" 2>/dev/null && mv -f "$UPD/result.txt.tmp" "$UPD/result.txt" 2>/dev/null || true
}

find_best_zip() {
    best=
    bestver=
    for f in "$UPD"/Veradroid-Libra2-*.zip "$UPD"/VeraDroid-Kobo-Libra2-*.zip "$UPD"/veradroid-kobo-libra2-*.zip; do
        [ -f "$f" ] || continue
        bn=${f##*/}
        v=$(printf '%s' "$bn" | sed -n 's/.*-\([0-9][0-9.]*\)\(-[a-zA-Z0-9_]*\)\{0,1\}\.zip$/\1/p')
        [ -n "$v" ] || continue
        if [ -z "$best" ] || ver_gt "$v" "$bestver"; then
            best=$f
            bestver=$v
        fi
    done
    [ -n "$best" ] && printf '%s\t%s\n' "$best" "$bestver"
}

if [ "$MODE" = check ]; then
    cv=$(cur_ver)
    echo "installed=${cv:-unknown}"
    found=$(find_best_zip || true)
    if [ -n "$found" ]; then
        f=${found%%	*}; v=${found#*	}
        st=ready
        if [ "$FORCE" = 0 ] && [ -n "$cv" ] && ! ver_gt "$v" "$cv"; then
            st=not-newer
        fi
        echo "candidate=${f##*/} $v $st"
    else
        echo "candidate=none"
    fi
    [ -f "$UPD/result.txt" ] && sed 's/^/last./' "$UPD/result.txt"
    exit 0
fi

[ "$MODE" = install ] || { echo "usage: localupdate.sh check | install [--force] [--quiet]"; exit 2; }

VD_COMMON_HELPERS_ONLY=1
. "$VD/boot/lib/common.sh" || exit 1
unset VD_COMMON_HELPERS_ONLY
mkdir -p "$W" || exit 1
if ! pid_lock_acquire "$LOCK" 20 10; then
    say "另一个更新任务正在进行中。"
    exit 1
fi
lock_pid=$_pl_me
cleanup() {
    if [ "$(cat "$LOCK/pid" 2>/dev/null)" = "$lock_pid" ]; then
        rm -rf "$STAGE"
        pid_lock_release "$LOCK" "$lock_pid" 2>/dev/null || true
    fi
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM

# Refuse live overwrite while Android container is running
pid=$(cat "$W/pid" 2>/dev/null || true)
if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; then
    say "VeraDroid 正在运行，请先停止后再应用升级包。"
    exit 1
fi

found=$(find_best_zip || true)
if [ -z "$found" ]; then
    say "未在 update/ 目录发现升级包（Veradroid-Libra2-*.zip）。"
    exit 3
fi

ZIP=${found%%	*}
NEWVER=${found#*	}
CURVER=$(cur_ver)
BN=${ZIP##*/}

move_update_aside() {
    if mv -f "$ZIP" "$ZIP.$1" 2>/dev/null && [ -f "$ZIP.sha256" ]; then
        mv -f "$ZIP.sha256" "$ZIP.$1.sha256" 2>/dev/null || true
    fi
}

fail() {
    say "升级失败：$1"
    write_result "result=failed" "file=$BN" "from=$CURVER" "to=$NEWVER" "reason=$1"
    move_update_aside failed
    exit 1
}

mkdir -p "$VD/logs" 2>/dev/null || true
lg "starting offline update: $BN ($CURVER -> $NEWVER)"
command -v unzip >/dev/null 2>&1 || fail "系统缺少 unzip 命令"
have_sha256=0
if command -v sha256sum >/dev/null 2>&1; then
    have_sha256=1
    if [ -f "$ZIP.sha256" ]; then
        want=$(awk 'NF {print $1; exit}' "$ZIP.sha256")
        got=$(sha256sum "$ZIP") || fail "无法读取压缩包以校验 SHA-256"
        [ "${got%% *}" = "$want" ] || fail "压缩包 SHA-256 校验失败"
    fi
fi
# Kobo BusyBox unzip does not support -t; verify central directory via -lq (extraction checks CRC32 + SHA256SUMS below)
unzip -lq "$ZIP" >/dev/null 2>&1 || fail "压缩包损坏或下载不完整"

rm -rf "$STAGE"
mkdir -p "$STAGE" || fail "无法创建临时解压目录"
unzip -o -q "$ZIP" -d "$STAGE" 2>/dev/null || fail "解压升级包失败（存储空间不足？）"

SRC=
for cand in "$STAGE/.adds/Veradroid-Libra2" "$STAGE/.adds/veradroid-libra2"; do
    [ -d "$cand" ] && { SRC=$cand; break; }
done
[ -n "$SRC" ] || fail "升级包目录结构无效（缺少 .adds/Veradroid-Libra2）"
links=$(find "$SRC" -type l) || fail "无法检查升级包目录"
[ -z "$links" ] || fail "升级包中包含符号链接"
[ -f "$SRC/manifest.json" ] || fail "升级包缺少 manifest.json"
grep -q '"product"[[:space:]]*:[[:space:]]*"veradroid-kobo-libra2"' "$SRC/manifest.json" || fail "非 Kobo Libra 2 专用安装包"
mver=$(sed -n 's/.*"version"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$SRC/manifest.json" | head -n 1)
mver=${mver%%-*}
[ -n "$mver" ] && [ "$mver" = "$NEWVER" ] || fail "manifest.json 版本与文件名不匹配"

if [ "$FORCE" = 0 ] && [ -n "$CURVER" ] && ! ver_gt "$mver" "$CURVER"; then
    if [ "$NEWVER" = "$CURVER" ]; then
        say "已是当前版本 $CURVER，跳过 $BN（如需覆盖请使用 --force）。"
    else
        say "升级包版本 $NEWVER 不高于当前版本 $CURVER，已跳过 $BN。"
    fi
    move_update_aside skipped
    write_result "result=skipped" "file=$BN" "from=$CURVER" "to=$NEWVER" "reason=not-newer"
    exit 3
fi

if [ "$have_sha256" = 1 ]; then
    [ -f "$SRC/SHA256SUMS" ] || fail "升级包缺少 SHA256SUMS"
    verified=0
    while read -r want rel || [ -n "$want$rel" ]; do
        [ -n "$want$rel" ] || continue
        rel=${rel#\*}
        case "$rel" in ''|/*|*..*) fail "非法路径 $rel" ;; esac
        [ -f "$SRC/$rel" ] || fail "缺少文件 $rel"
        got=$(sha256sum "$SRC/$rel") || fail "无法读取 $rel"
        [ "${got%% *}" = "$want" ] || fail "SHA-256 校验失败: $rel"
        verified=1
    done < "$SRC/SHA256SUMS"
    [ "$verified" = 1 ] || fail "SHA256SUMS 无校验记录"
    lg "SHA256SUMS verified ok"
fi

[ -f "$SRC/boot/veradroid.sh" ] || fail "升级包缺少启动脚本"
for script in "$SRC"/boot/*.sh "$SRC"/boot/lib/*.sh; do
    [ -f "$script" ] || continue
    sh -n "$script" || fail "启动脚本语法检查失败: ${script#"$SRC/"}"
done

vfat_copy_dir() {
    mkdir -p "$2" && cp -rf "$1/." "$2/"
}

vfat_copy_item() {
    if [ -d "$1" ]; then
        vfat_copy_dir "$1" "$2"
    else
        [ ! -d "$2" ] && cp -f "$1" "$2"
    fi
}

# Include a staged rootfs from a full bundle in the same backup.
items='VERSION manifest.json install.sh LICENSE NOTICE THIRD_PARTY.md boot bin models kmod koplugin nm seed rootfs.tar.gz'
rm -rf "$BAK" && mkdir -p "$BAK" || fail "无法创建回滚备份目录"
for item in $items; do
    if [ -e "$VD/$item" ]; then
        vfat_copy_item "$VD/$item" "$BAK/$item" || fail "备份 $item 失败"
    fi
done
sync || fail "无法同步回滚备份"

rollback() {
    trap '' HUP INT TERM
    lg "rolling back from $BAK ($1)"
    restore_failed=
    for item in $items; do
        if ! rm -rf "$VD/$item" ||
            { [ -e "$BAK/$item" ] && ! vfat_copy_item "$BAK/$item" "$VD/$item"; }; then
            lg "rollback failed for $item (backup: $BAK)"
            restore_failed="$restore_failed $item"
        fi
    done
    sync
    [ -z "$restore_failed" ] || fail "$1；回滚失败:$restore_failed"
    fail "$1"
}

# Apply only release payload files and directories.
trap 'rollback "升级已中断"' HUP INT TERM
for item in $items; do
    [ -e "$SRC/$item" ] || continue
    case "$item" in
        boot)
            # The launcher and updater may still be reading scripts from the old directory.
            if [ -d "$BAK/boot" ]; then
                vfat_copy_dir "$BAK/boot" "$STAGE/boot.new" || rollback "复制 boot 备份失败"
            fi
            vfat_copy_dir "$SRC/boot" "$STAGE/boot.new" || rollback "复制 boot 目录失败"
            if [ -e "$VD/boot" ]; then
                mv "$VD/boot" "$STAGE/boot.old" || rollback "暂存旧 boot 目录失败"
            fi
            mv "$STAGE/boot.new" "$VD/boot" || rollback "替换 boot 目录失败"
            ;;
        rootfs.tar.gz)
            mv -f "$SRC/$item" "$VD/$item" || rollback "暂存 $item 失败"
            ;;
        *)
            vfat_copy_item "$SRC/$item" "$VD/$item" || rollback "复制 $item 失败"
            ;;
    esac
done
trap 'exit 1' HUP INT TERM

# Install bundled fonts only where there is no user file.
if [ -d "$SRC/fonts" ] && mkdir -p "$VD/fonts"; then
    for ff in "$SRC/fonts"/*; do
        [ -f "$ff" ] || continue
        dest="$VD/fonts/${ff##*/}"
        [ -e "$dest" ] || [ -L "$dest" ] || cp -f "$ff" "$dest" || {
            rm -f "$dest"
            lg "could not install bundled font ${ff##*/}"
        }
    done
fi

chmod 755 "$VD/bin/"* "$VD/boot/"*.sh 2>/dev/null || true
[ -f "$VD/install.sh" ] && chmod 755 "$VD/install.sh" 2>/dev/null || true

install_koreader_entry() {
    plugin=$KO_PLUGINS/Veradroid-Libra2.koplugin
    # Recover the prior entry if an earlier swap stopped after moving it aside.
    if [ -e "$plugin.old" ] && [ ! -e "$plugin" ]; then
        mv -f "$plugin.old" "$plugin" || return 1
    fi
    rm -rf "$plugin.new" || return 1
    vfat_copy_dir "$VD/koplugin/Veradroid-Libra2.koplugin" "$plugin.new" || return 1
    rm -rf "$plugin.old" || return 1
    if [ -e "$plugin" ]; then
        mv -f "$plugin" "$plugin.old" || return 1
    fi
    if ! mv -f "$plugin.new" "$plugin"; then
        [ ! -e "$plugin.old" ] || mv -f "$plugin.old" "$plugin"
        return 1
    fi
    rm -rf "$plugin.old"
}

# Sync both launcher entries when present.
updated_entries=
if [ -d "$NM_DIR" ] && [ -f "$VD/nm/Veradroid-Libra2" ]; then
    if cp -f "$VD/nm/Veradroid-Libra2" "$NM_DIR/Veradroid-Libra2.tmp" &&
        mv -f "$NM_DIR/Veradroid-Libra2.tmp" "$NM_DIR/Veradroid-Libra2"; then
        updated_entries="${updated_entries}NickelMenu "
    else
        lg "could not replace NickelMenu entry"
    fi
fi
if [ -d "/mnt/onboard/.adds/koreader" ] && [ -d "$VD/koplugin/Veradroid-Libra2.koplugin" ]; then
    if install_koreader_entry; then
        updated_entries="${updated_entries}KOReader "
    else
        lg "could not replace KOReader entry"
    fi
fi

sync
rm -rf "$BAK" "$STAGE"
rm -f "$ZIP" "$ZIP.sha256" 2>/dev/null || true
write_result "result=ok" "file=$BN" "from=${CURVER:-0}" "to=$NEWVER" "entries=${updated_entries:-none}"
say "升级成功：${CURVER:-旧版} -> $NEWVER（已保留全部应用与数据，入口同步：${updated_entries:-保持原样}）。"
exit 0
