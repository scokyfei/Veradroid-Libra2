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
command -v sha256sum >/dev/null 2>&1 || fail "系统缺少 sha256sum 命令"
if [ -f "$ZIP.sha256" ]; then
    want=$(awk 'NF {print $1; exit}' "$ZIP.sha256")
    got=$(sha256sum "$ZIP") || fail "无法读取压缩包以校验 SHA-256"
    [ "${got%% *}" = "$want" ] || fail "压缩包 SHA-256 校验失败"
fi

# BusyBox unzip -l strips unsafe prefixes before printing names. Check the raw
# ZIP32 directory and the local names BusyBox extracts. Releases are single-disk
# ZIPs produced by zip -X, with stored/deflated entries and no extra fields
# that could override the paths or sizes validated here.
zip_paths_safe() (
    export LC_ALL=C
    size=$(stat -c %s "$ZIP") || return 1
    end=$(tail -c 22 "$ZIP" | od -An -v -tu1 | awk '
        { for (i = 1; i <= NF; i++) b[n++] = $i }
        function u16(i) { return b[i] + 256 * b[i+1] }
        function u32(i) { return u16(i) + 65536 * u16(i+2) }
        END {
            if (n != 22 || b[0] != 80 || b[1] != 75 || b[2] != 5 || b[3] != 6 ||
                u32(4) || !u16(10) || u16(8) != u16(10) || u16(20)) exit 1
            printf "%.0f %.0f %d\n", u32(16), u32(12), u16(10)
        }') || return 1
    set -- $end
    [ "$#" = 3 ] && [ "$(($1 + $2 + 22))" = "$size" ] &&
        [ "$2" -le 1048576 ] || return 1

    dd if="$ZIP" bs=1 skip="$1" count="$2" 2>/dev/null | od -An -v -tu1 |
        awk -v count="$3" -v size="$2" -v offset="$1" '
        function u16(i) { return b[i] + 256 * b[i+1] }
        function u32(i) { return u16(i) + 65536 * u16(i+2) }
        {
            for (j = 1; j <= NF; j++) {
                b[n++] = $j; seen++
                if (n == 46) {
                    len = u16(28); record = 46 + len
                    flags = u16(8); method = u16(10)
                    # Only compression level bits and the UTF-8 bit are accepted.
                    if (b[0] != 80 || b[1] != 75 || b[2] != 1 || b[3] != 2 ||
                        !len || len > 4095 || u16(30) || u16(32) || u16(34) ||
                        (flags % 2048 != 0 && flags % 2048 != 2 &&
                         flags % 2048 != 4 && flags % 2048 != 6) || flags >= 4096 ||
                        (method != 0 && method != 8) || u32(42) >= offset) exit 1
                }
                if (n >= 46 && n == record) {
                    name = ""
                    for (k = 46; k < 46 + len; k++) {
                        if (b[k] < 32 || b[k] == 127) exit 1
                        name = name sprintf("%c", b[k])
                    }
                    dir = name ~ /\/$/
                    mode = int(b[41] / 16)
                    if ((mode && mode != (dir ? 4 : 8)) || int(b[41] / 2) % 8 ||
                        name ~ /[\\:*?"<>|]/ || name ~ /(^|\/)[.]([.])?(\/|$)|\/\/|^\// ||
                        name ~ /[. ](\/|$)/ ||
                        (name !~ /^\.adds\/[Vv]eradroid-[Ll]ibra2\// &&
                         name !~ /^\.adds\/koreader\/plugins\/Veradroid-Libra2[.]koplugin\// &&
                         name !~ /^\.adds\/nm\/(Veradroid-Libra2)?$/ &&
                         name != ".adds/koreader/" && name != ".adds/koreader/plugins/" &&
                         name != ".adds/" && name != "README-INSTALL.txt")) exit 1
                    key = tolower(name)
                    sub(/\/$/, "", key)
                    if (names[key]++) exit 1
                    printf "%.0f\t%d\t%d\t%d\t%.0f\t%.0f\t%.0f\t%s\n",
                        u32(42), len, flags, method, u32(16), u32(20), u32(24), name
                    n = 0; entries++
                }
            }
        }
        END { if (n || seen != size || entries != count) exit 1 }
        ' > "$STAGE/zip.entries" || return 1

    tab=$(printf '\t')
    next=0
    while IFS="$tab" read -r off len flags method crc packed unpacked name; do
        [ "$off" = "$next" ] || return 1
        if ! dd if="$ZIP" bs=1 skip="$off" count="$((30 + len))" 2>/dev/null |
            od -An -v -tu1 |
            awk -v len="$len" -v flags="$flags" -v method="$method" -v crc="$crc" \
                -v packed="$packed" -v unpacked="$unpacked" -v name="$name" '
                { for (i = 1; i <= NF; i++) b[n++] = $i }
                function u16(i) { return b[i] + 256 * b[i+1] }
                function u32(i) { return u16(i) + 65536 * u16(i+2) }
                END {
                    if (n != 30 + len || b[0] != 80 || b[1] != 75 || b[2] != 3 || b[3] != 4 ||
                        u16(6) != flags || u16(8) != method || u32(14) != crc ||
                        u32(18) != packed || u32(22) != unpacked || u16(26) != len || u16(28)) exit 1
                    local_name = ""
                    for (i = 30; i < n; i++) local_name = local_name sprintf("%c", b[i])
                    if (local_name != name) exit 1
                }'; then return 1; fi
        next=$((off + 30 + len + packed))
        [ "$next" -le "$1" ] || return 1
    done < "$STAGE/zip.entries"
    [ "$next" = "$1" ]
)

rm -rf "$STAGE"
stage=$STAGE/tree
mkdir -p "$stage" || fail "无法创建临时解压目录"
zip_paths_safe || fail "升级包路径或 ZIP 结构不安全"
unzip -o -q "$ZIP" -d "$stage" 2>/dev/null || fail "解压升级包失败（存储空间不足？）"
links=$(find "$stage" -type l) || fail "无法检查升级包目录"
[ -z "$links" ] || fail "升级包中包含符号链接"

SRC=
for cand in "$stage/.adds/Veradroid-Libra2" "$stage/.adds/veradroid-libra2"; do
    [ -d "$cand" ] && { SRC=$cand; break; }
done
[ -n "$SRC" ] || fail "升级包目录结构无效（缺少 .adds/Veradroid-Libra2）"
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

[ -f "$SRC/SHA256SUMS" ] || fail "升级包缺少 SHA256SUMS"
# The outer README is documentation. Manual-install launchers outside SRC
# must be byte-identical to their verified copies inside the install payload.
find "$stage" -type f > "$STAGE/payload.paths" || fail "无法列出升级包文件"
while IFS= read -r file; do
    case "$file" in
        "$stage/README-INSTALL.txt"|"$SRC/SHA256SUMS") ;;
        "$SRC/"*) printf '%s\n' "${file#"$SRC/"}" ;;
        "$stage/.adds/nm/Veradroid-Libra2")
            cmp -s "$file" "$SRC/nm/Veradroid-Libra2" || fail "NickelMenu 入口文件与校验副本不一致" ;;
        "$stage/.adds/koreader/plugins/Veradroid-Libra2.koplugin/"*)
            cmp -s "$file" "$SRC/koplugin/${file#"$stage/.adds/koreader/plugins/"}" ||
                fail "KOReader 插件文件与校验副本不一致" ;;
        *) fail "升级包含有未预期的文件" ;;
    esac
done < "$STAGE/payload.paths" > "$STAGE/actual.paths" || fail "无法记录升级包文件"
# Parse the standard sha256sum format and compare path sets, including manifest.json.
LC_ALL=C awk '
    {
        hash = substr($0, 1, 64); marker = substr($0, 65, 2); name = substr($0, 67)
        if (length(hash) != 64 || hash ~ /[^0-9a-fA-F]/ ||
            (marker != "  " && marker != " *") || name == "" || seen[name]++) exit 1
        print name
    }
' "$SRC/SHA256SUMS" > "$STAGE/listed.paths" || fail "SHA256SUMS 格式无效"
LC_ALL=C sort "$STAGE/actual.paths" > "$STAGE/actual.sorted" &&
    LC_ALL=C sort "$STAGE/listed.paths" > "$STAGE/listed.sorted" &&
    cmp -s "$STAGE/actual.sorted" "$STAGE/listed.sorted" || fail "SHA256SUMS 文件清单与升级包不一致"
(cd "$SRC" && sha256sum -c SHA256SUMS) >> "$LOG" 2>&1 || fail "升级包文件 SHA-256 校验失败"
lg "SHA256SUMS verified ok"

[ -f "$SRC/VERSION" ] &&
    [ "$(head -1 "$SRC/VERSION" | sed 's/-.*//' | tr -cd '0-9.')" = "$mver" ] ||
    fail "VERSION 与 manifest.json 版本不匹配"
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
payload='boot bin models kmod koplugin nm seed rootfs.tar.gz install.sh LICENSE NOTICE THIRD_PARTY.md'
metadata='manifest.json VERSION'
items="$payload $metadata"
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
    # Make the old version durable before rolling back any payload files.
    if [ -f "$BAK/VERSION" ]; then
        cp "$BAK/VERSION" "$STAGE/VERSION.rollback" &&
            mv -f "$STAGE/VERSION.rollback" "$VD/VERSION" &&
            sync || fail "$1；无法恢复 VERSION"
    else
        rm -f "$VD/VERSION" && sync || fail "$1；无法移除 VERSION"
    fi
    restore_failed=
    for item in $payload manifest.json; do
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
for item in $payload; do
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

# VERSION is the commit marker. Persist payload and manifest before publishing it.
sync || rollback "无法同步升级文件"
for item in $metadata; do
    cp "$SRC/$item" "$STAGE/$item.tmp" &&
        [ ! -d "$VD/$item" ] &&
        mv -f "$STAGE/$item.tmp" "$VD/$item" &&
        sync || rollback "无法提交 $item"
done
trap 'exit 1' HUP INT TERM
rm -rf "$BAK" "$STAGE"
rm -f "$ZIP" "$ZIP.sha256" 2>/dev/null || true
write_result "result=ok" "file=$BN" "from=${CURVER:-0}" "to=$NEWVER" "entries=${updated_entries:-none}"
say "升级成功：${CURVER:-旧版} -> $NEWVER（已保留全部应用与数据，入口同步：${updated_entries:-保持原样}）。"
exit 0
