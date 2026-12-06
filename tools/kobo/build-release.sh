#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Build clean, privacy-scrubbed release packages for Veradroid-Libra2 (Kobo Libra 2 / N418):
#   1. Veradroid-Libra2-<ver>-full.zip     (Fresh install; also safe over existing install)
#   2. Veradroid-Libra2-<ver>-upgrade.zip  (Incremental upgrade; preserves all /data & settings)
#
# Install path on Kobo: /mnt/onboard/.adds/Veradroid-Libra2
# Dual entry points:
#   - NickelMenu: /mnt/onboard/.adds/nm/Veradroid-Libra2
#   - KOReader:   /mnt/onboard/.adds/koreader/plugins/Veradroid-Libra2.koplugin/
#
# Usage:
#   BIN_DIR=build/kobo-bin \
#   EXTRA_BIN_DIR=/path/to/extra-bins \
#   LEGACY_DIR=/path/to/veradroid-pw6 \
#   KMOD_DIR=/path/to/Koboweread/kernels \
#   sh tools/kobo/build-release.sh [OUT_DIR]
set -eu

export COPYFILE_DISABLE=1

TOP=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
OUT_DIR=${1:-$TOP/dist}
case "$OUT_DIR" in /*) ;; *) OUT_DIR="$PWD/$OUT_DIR" ;; esac
BIN_DIR=${BIN_DIR:-$TOP/build/kobo-bin}
EXTRA_BIN_DIR=${EXTRA_BIN_DIR:-}
LEGACY_DIR=${LEGACY_DIR:-}
KMOD_DIR=${KMOD_DIR:-}

PKG_NAME=Veradroid-Libra2
RAW_VER=$(head -1 "$TOP/host/kobo/VERSION" | tr -d '\r\n')
# Strip only the -kobo-* platform suffix: pre-release tags (-dev/-alpha/-beta/-rc)
# are part of the real version and must survive into names and manifest.json.
VER=$(printf '%s' "$RAW_VER" | sed 's/-kobo-.*$//')
[ -n "$VER" ] || { echo "build-release: cannot read version from host/kobo/VERSION" >&2; exit 2; }
if ! printf '%s' "$VER" | grep -Eq '^[0-9][0-9.]*(-[A-Za-z0-9][A-Za-z0-9._]*)?$'; then
    echo "build-release: invalid version '$VER' (must match ^[0-9][0-9.]*(-[A-Za-z0-9][A-Za-z0-9._]*)?$)" >&2
    exit 2
fi
case "$VER" in
    *-*)
        if [ "${ALLOW_DEV:-0}" != 1 ]; then
            echo "build-release: refusing to package pre-release version '$VER'." >&2
            echo "  Set ALLOW_DEV=1 to build a clearly-marked dev/prerelease zip." >&2
            exit 2
        fi
        ;;
esac
BUILD_DATE=$(date '+%Y-%m-%d')

# Never package untracked or gitignored scratch files from the tracked Kobo trees: they
# would silently leak into a release zip. ALLOW_DIRTY=1 is the explicit dev/test override.
if [ "${ALLOW_DIRTY:-0}" != 1 ] && command -v git >/dev/null 2>&1 &&
    git -C "$TOP" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    dirty_untracked=
    dirty_untracked=$(git -C "$TOP" status --porcelain --ignored -- host/kobo/boot host/kobo/models host/kobo/koplugin host/kobo/nm 2>/dev/null | awk '$1 == "??" || $1 == "!!"') || dirty_untracked=
    if [ -n "$dirty_untracked" ]; then
        echo "build-release: refusing to package untracked or gitignored files under host/kobo/{boot,models,koplugin,nm}:" >&2
        printf '%s\n' "$dirty_untracked" >&2
        echo "  move scratch files out of the release tree, or set ALLOW_DIRTY=1 for a deliberate dev build." >&2
        exit 2
    fi
fi

[ -n "$LEGACY_DIR" ] && [ -f "$LEGACY_DIR/rootfs.tar.gz" ] || {
    echo "build-release: set LEGACY_DIR to clean legacy bundle containing rootfs.tar.gz" >&2
    exit 2
}
[ -n "$KMOD_DIR" ] && [ -d "$KMOD_DIR/4.1.15-00868-g58a2758be07" ] || {
    echo "build-release: set KMOD_DIR to directory containing Kobo 4.1.15 kernel modules" >&2
    exit 2
}

# Only these genuinely platform-neutral ARMv7 static host tools may come from the legacy
# payload. Every Kobo-specific binary (fbink, fbdepth, fbink-img, veradroid-epd, ...) must
# be built for the Kobo in BIN_DIR / EXTRA_BIN_DIR; a PW6 fallback would boot the wrong ABI.
find_bin() {
    name=$1
    if [ -f "$BIN_DIR/$name" ]; then
        echo "$BIN_DIR/$name"
    elif [ -n "$EXTRA_BIN_DIR" ] && [ -f "$EXTRA_BIN_DIR/$name" ]; then
        echo "$EXTRA_BIN_DIR/$name"
    elif [ -f "$LEGACY_DIR/bin/$name" ]; then
        case "$name" in
            umtprd|e2fsck|mke2fs|resize2fs) echo "$LEGACY_DIR/bin/$name" ;;
            *) return 1 ;;
        esac
    else
        return 1
    fi
}

WORK=$TOP/build/release-work
rm -rf "$WORK"
mkdir -p "$WORK" "$OUT_DIR"

# Required binaries (must all exist — no silent omissions)
REQ_BINS="
VeraHome.apk
VeraIME.apk
veradroid-epd
veradroid-input
pivot_init
vdlmk
vdloopdio
vdmkswap
vdnocap
vdsqueeze
vdwdhold
vdwifiscan
e2fsck
mke2fs
resize2fs
fbink
fbdepth
fbink-img
kobo-sdcard
umtprd
vdbtkeys
vdsign
hwcomposer.kindle.so
audio.primary.kindle.so
libkobo_madvise.so
kobo-weread-opt.jar
ethernet-service-wifi.jar
"

echo "=== [1/5] Verifying required binaries & host scripts (${PKG_NAME} v${VER}) ==="
for b in $REQ_BINS; do
    p=$(find_bin "$b") || { echo "build-release: MISSING required binary: $b" >&2; exit 2; }
    printf '  OK  %-28s <- %s\n' "$b" "$p"
done

for s in "$TOP"/host/kobo/install.sh "$TOP"/host/kobo/launch.sh "$TOP"/host/kobo/boot/*.sh "$TOP"/host/kobo/boot/lib/*.sh \
         "$TOP"/tools/kobo/weread-speed-profile.sh "$TOP"/tools/kobo/compile-boot-nodebug.sh; do
    [ -f "$s" ] || continue
    sh -n "$s" || { echo "build-release: shell syntax error in $s" >&2; exit 2; }
done
echo "  OK  All host shell scripts passed sh -n syntax check"

stage_common() {
    root=$1
    pkg_type=$2
    vd="$root/.adds/${PKG_NAME}"
    mkdir -p "$vd/bin" "$vd/boot" "$vd/models" "$vd/kmod" "$vd/koplugin" "$vd/nm" \
             "$vd/apps" "$vd/screensaver" "$vd/update" \
             "$root/.adds/nm" "$root/.adds/koreader/plugins"

    # Host scripts & configs + open-source compliance notices
    cp "$TOP/host/kobo/VERSION" "$vd/VERSION"
    cp "$TOP/host/kobo/install.sh" "$vd/install.sh"
    cp "$TOP/host/kobo/launch.sh" "$vd/launch.sh"
    for lf in LICENSE NOTICE THIRD_PARTY.md; do
        [ -f "$TOP/$lf" ] && cp "$TOP/$lf" "$vd/$lf"
    done
    cp -a "$TOP/host/kobo/boot/." "$vd/boot/"
    cp "$TOP/tools/kobo/weread-speed-profile.sh" "$vd/boot/weread-speed-profile.sh"
    cp "$TOP/tools/kobo/compile-boot-nodebug.sh" "$vd/boot/compile-boot-nodebug.sh"
    cp -a "$TOP/host/kobo/models/." "$vd/models/"
    cp -a "$TOP/host/kobo/koplugin/${PKG_NAME}.koplugin" "$vd/koplugin/"
    cp "$TOP/host/kobo/nm/${PKG_NAME}" "$vd/nm/${PKG_NAME}"

    # Dual entry points installed directly into .adds/nm and .adds/koreader/plugins
    cp "$TOP/host/kobo/nm/${PKG_NAME}" "$root/.adds/nm/${PKG_NAME}"
    cp -a "$TOP/host/kobo/koplugin/${PKG_NAME}.koplugin" "$root/.adds/koreader/plugins/"

    # Binaries
    for b in $REQ_BINS; do
        p=$(find_bin "$b")
        cp "$p" "$vd/bin/$b"
    done

    # Kernel modules (both verified Kobo Libra 2 firmware kernels)
    for kver in 4.1.15-00868-g58a2758be07 4.1.15-00838-g349fbf5767c; do
        if [ -d "$KMOD_DIR/$kver" ]; then
            mkdir -p "$vd/kmod/$kver"
            cp "$KMOD_DIR/$kver"/*.ko "$vd/kmod/$kver/"
        fi
    done

    # update/ README
    cat > "$vd/update/README.txt" <<'EOF'
Veradroid-Libra2 — 离线升级目录

将增量升级包（Veradroid-Libra2-<版本>-upgrade.zip）放入本目录，
然后通过以下任一方式即可自动完成升级（保留全部已安装应用、书籍与设置）：
  1. 在 Android 桌面「设置 → 系统与维护 → 离线系统升级」中一键检测并升级；
  2. 或直接启动 Veradroid-Libra2（启动时自动应用本目录中的升级包）。
卸载入口：NickelMenu「Veradroid-Libra2 卸载」，或 KOReader「工具 → Veradroid-Libra2 → 卸载 Veradroid-Libra2 (Android)」。
EOF

    # Permissions
    chmod 755 "$vd/install.sh" "$vd/launch.sh" "$vd/boot/"*.sh "$vd/boot/lib/localupdate.sh"
    chmod 755 "$vd/bin/veradroid-epd" "$vd/bin/veradroid-input" "$vd/bin/pivot_init" \
              "$vd/bin/vdlmk" "$vd/bin/vdloopdio" "$vd/bin/vdmkswap" "$vd/bin/vdnocap" \
              "$vd/bin/vdsqueeze" "$vd/bin/vdwdhold" "$vd/bin/vdwifiscan" "$vd/bin/e2fsck" "$vd/bin/mke2fs" "$vd/bin/resize2fs" \
              "$vd/bin/fbink" "$vd/bin/fbdepth" "$vd/bin/fbink-img" "$vd/bin/kobo-sdcard" \
              "$vd/bin/umtprd" "$vd/bin/vdbtkeys" "$vd/bin/vdsign"
    chmod 644 "$vd/bin/VeraHome.apk" "$vd/bin/VeraIME.apk" "$vd/bin/hwcomposer.kindle.so" "$vd/bin/audio.primary.kindle.so" \
              "$vd/bin/libkobo_madvise.so" "$vd/bin/kobo-weread-opt.jar" "$vd/bin/ethernet-service-wifi.jar"

    # Root README for end users (ASCII filename avoids Windows/BusyBox unzip mojibake)
    cat > "$root/README-INSTALL.txt" <<EOF
================================================================
${PKG_NAME} (Kobo Libra 2 / N418)  v${VER} (${pkg_type})
构建日期：${BUILD_DATE}
支持固件：不限制 Kobo Libra 2 原系统固件版本（兼容 4.1.15 内核 MODVERSIONS 自动加载）
支持启动入口：NickelMenu（无需 KOReader）与 KOReader 插件
================================================================

一、全新安装（使用 full 完整包）
----------------------------------------------------------------
1. 确保 Kobo Libra 2 剩余空间 >= 2.5 GB。
2. 用数据线将 Kobo 连接电脑，打开 Kobo U 盘根目录。
3. 将本压缩包内的「.adds」文件夹完整解压合并到 Kobo 根目录：
   - .adds/${PKG_NAME}/                                （主程序与纯净 Android 镜像）
   - .adds/nm/${PKG_NAME}                              （NickelMenu 菜单入口）
   - .adds/koreader/plugins/${PKG_NAME}.koplugin/      （KOReader 插件入口）
4. 安全弹出 USB，直接从以下任一入口启动：
   - NickelMenu 入口：右下角 NickelMenu → ${PKG_NAME} (Android)
   - KOReader 入口：顶部菜单 → 工具 → ${PKG_NAME} → 启动 ${PKG_NAME} (Android)
5. 首次启动会自动创建 2 GB ext4 系统镜像（约 1–2 分钟，屏幕有进度提示，请勿关机），
   完成后自动进入 Android 桌面，并自动删除临时的 rootfs.tar.gz 释放空间。
   （若习惯 SSH 安装，也可运行：sh /mnt/onboard/.adds/${PKG_NAME}/install.sh）

二、增量升级（使用 upgrade 升级包，保留全部应用/书籍/设置）
----------------------------------------------------------------
方式 A（推荐，无需覆盖目录）：
  将 ${PKG_NAME}-${VER}-upgrade.zip 通过 USB MTP 或网页传书放入：
    .adds/${PKG_NAME}/update/  或  VeraDroid/Download/
  在桌面「设置 → 系统与维护 → 离线系统升级」即可一键检测并重启升级；
  也可直接启动 ${PKG_NAME}（启动时自动应用 update/ 中的升级包；自动校验 SHA-256，失败自动回滚）。

方式 B（USB 直接覆盖）：
  将升级包内的「.adds」目录直接解压覆盖到 Kobo 根目录即可。
  升级包不含 veradroid-sys.img，不会清除已安装的微信读书、书籍、设置或阅读记录。

三、安装第三方应用（如微信读书墨水屏版）
----------------------------------------------------------------
- 本安装包为纯净系统，不含任何个人数据或第三方应用。
- 安装应用方式：
  1. 进入桌面 → 应用商店直接下载安装；或
  2. 将 32 位 ARM（armeabi-v7a）APK 放入 .adds/${PKG_NAME}/apps/ 后启动自动安装；或
  3. 使用桌面「传书与安装」网页通过局域网上传安装。

四、退出与常用操作
----------------------------------------------------------------
- 返回 Kobo / KOReader：长按屏幕左下角 2 秒，或在下拉面板点击「返回 Kobo」。
- 实体翻页键：上键下一页、下键上一页；长按上键全刷去残影、长按下键返回。
- 电源键：短按休眠进入深度待机（省电），再按唤醒。
- Kobo 自定义字体：把 .ttf / .otf 放入 Kobo 根目录的 fonts 文件夹（/mnt/onboard/fonts），
  Android 字体列表会以「（Kobo）」标注并只读显示，可一键设为系统字体或阅读字体。
- 卸载：NickelMenu「${PKG_NAME} 卸载」或 KOReader「工具 → ${PKG_NAME} → 卸载 Veradroid-Libra2 (Android)」，
  按提示确认（NickelMenu 需在 60 秒内再点一次）。只删除 Android 系统目录与启动入口，
  Kobo 书籍、自定义字体与 KOReader 均保留。
EOF
}

# Internal Ed25519 tool for the build host. Never copied into a release payload.
vdsign_host() {
    if [ -n "${VDSIGN_HOST:-}" ]; then
        [ -x "$VDSIGN_HOST" ] || { echo "build-release: VDSIGN_HOST is not executable: $VDSIGN_HOST" >&2; exit 2; }
        return 0
    fi
    VDSIGN_HOST=$WORK/vdsign-host
    ZIG_BIN=${ZIG:-$TOP/build/tools/ziglang/zig}
    [ -x "$ZIG_BIN" ] || { echo "build-release: set ZIG=/path/to/zig-0.13 (or VDSIGN_HOST)" >&2; exit 2; }
    mkdir -p "$WORK/zig-cache"
    ZIG_GLOBAL_CACHE_DIR=${ZIG_GLOBAL_CACHE_DIR:-$WORK/zig-cache} \
    ZIG_LOCAL_CACHE_DIR=${ZIG_LOCAL_CACHE_DIR:-$WORK/zig-cache} \
        "$ZIG_BIN" build-exe -OReleaseSmall "$TOP/tools/kobo/vdsign.zig" -femit-bin="$VDSIGN_HOST" || exit 2
    [ -x "$VDSIGN_HOST" ] || { echo "build-release: failed to build $VDSIGN_HOST" >&2; exit 2; }
}

sign_sums() {
    root=$1
    vd="$root/.adds/${PKG_NAME}"
    sig_tmp=$root/SHA256SUMS.sig.tmp
    # Kept OUTSIDE $vd: every file inside $vd must be listed in SHA256SUMS, otherwise
    # v1.2.0's localupdate rejects the package ("SHA256SUMS 文件清单与升级包不一致").
    rm -f "$vd/SHA256SUMS.sig" "$sig_tmp"
    if [ "${ALLOW_UNSIGNED:-0}" = 1 ]; then
        echo "  WARN  ALLOW_UNSIGNED=1: SHA256SUMS is NOT signed" >&2
        return 0
    fi
    SIGN_KEY=${SIGN_KEY:-$HOME/.config/veradroid/kobo-release.key}
    if [ ! -f "$SIGN_KEY" ] || [ ! -r "$SIGN_KEY" ]; then
        echo "build-release: release signing key is missing or unreadable: $SIGN_KEY" >&2
        echo "  set SIGN_KEY=/path/to/kobo-release.key, or ALLOW_UNSIGNED=1 for a local test build" >&2
        exit 2
    fi
    if [ ! -f "$vd/boot/release.pub" ] || [ -L "$vd/boot/release.pub" ]; then
        echo "build-release: missing or unsafe $vd/boot/release.pub" >&2
        exit 2
    fi
    vdsign_host
    "$VDSIGN_HOST" sign "$SIGN_KEY" "$vd/SHA256SUMS" "$sig_tmp" || {
        echo "build-release: signing SHA256SUMS failed" >&2
        exit 2
    }
    "$VDSIGN_HOST" verify "$vd/boot/release.pub" "$vd/SHA256SUMS" "$sig_tmp" || {
        echo "build-release: SHA256SUMS signature does not match boot/release.pub (wrong signing key?)" >&2
        rm -f "$sig_tmp"
        exit 2
    }
    sig_hex=$(tr -d '\r\n' < "$sig_tmp") || sig_hex=
    case "$sig_hex" in
        ''|*[!0-9a-f]*) echo "build-release: malformed SHA256SUMS signature" >&2; rm -f "$sig_tmp"; exit 2 ;;
    esac
    if [ "${#sig_hex}" != 128 ]; then
        echo "build-release: malformed SHA256SUMS signature length" >&2
        rm -f "$sig_tmp"
        exit 2
    fi
    if [ -f "$root/README-INSTALL.txt" ] && grep -q '^SHA256SUMS-Ed25519-Sig: ' "$root/README-INSTALL.txt"; then
        grep -v '^SHA256SUMS-Ed25519-Sig: ' "$root/README-INSTALL.txt" > "$root/README-INSTALL.txt.tmp" || true
        mv -f "$root/README-INSTALL.txt.tmp" "$root/README-INSTALL.txt" || { rm -f "$sig_tmp"; exit 2; }
    fi
    printf 'SHA256SUMS-Ed25519-Sig: %s\n' "$sig_hex" >> "$root/README-INSTALL.txt" || {
        rm -f "$sig_tmp"
        exit 2
    }
    rm -f "$sig_tmp"
    echo "  OK  SHA256SUMS signed; Ed25519 trailer added to README-INSTALL.txt"
}

write_manifest_and_sums() {
    root=$1
    pkg_type=$2
    vd="$root/.adds/${PKG_NAME}"
    rootfs_sha=""
    if [ -f "$vd/rootfs.tar.gz" ]; then
        rootfs_sha=$(shasum -a 256 "$vd/rootfs.tar.gz" | awk '{print $1}')
    fi
    cat > "$vd/manifest.json" <<EOF
{
  "product": "veradroid-kobo-libra2",
  "name": "${PKG_NAME}",
  "model": "libra2",
  "version": "${VER}",
  "raw_version": "${RAW_VER}",
  "type": "${pkg_type}",
  "build_date": "${BUILD_DATE}",
  "entries": ["nickelmenu", "koreader"],
  "rootfs_sha256": "${rootfs_sha}"
}
EOF
    find "$root" \( -name '.DS_Store' -o -name '._*' -o -name '*.idsig' \) -delete
    (
        cd "$vd"
        # The install payload includes manifest.json. Only the checksum file
        # itself is excluded; README-INSTALL.txt lives outside this payload.
        find . -type f ! -path './SHA256SUMS' ! -path './SHA256SUMS.sig' > "$root/payload.paths"
        LC_ALL=C sort "$root/payload.paths" > "$root/payload.sorted"
        while IFS= read -r rel; do
            shasum -a 256 "${rel#./}" || exit 1
        done < "$root/payload.sorted" > SHA256SUMS
        rm -f "$root/payload.paths" "$root/payload.sorted"
    )
    sign_sums "$root"
}

# Scan one file (or expanded-archive stream) for personal host paths. Returns 0 when
# clean, or 1 after printing AUDIT FAILED for an unsafe hit or a scan error. The
# caller sets bin_pat/bin_safe/bin_err and owns temp cleanup + exit 11.
audit_scan_binary() {
    _as_label=$1
    _as_display=$2
    _as_target=$3
    _as_grc=0
    _as_hits=$(LC_ALL=C grep -a -o -E "$bin_pat" "$_as_target" 2>"$bin_err") || _as_grc=$?
    if [ "$_as_grc" = 1 ]; then
        return 0
    elif [ "$_as_grc" != 0 ]; then
        echo "AUDIT FAILED ($_as_label): binary scan error on $_as_display (rc=$_as_grc)" >&2
        cat "$bin_err" >&2
        return 1
    fi
    # Drop known-safe Kobo/Android /home strings (e.g. /dev/kfb/home, app IDs).
    # Length-prefixed dex/class paths such as F/Users/... remain unsafe.
    _as_frc=0
    _as_unsafe=$(printf '%s\n' "$_as_hits" | LC_ALL=C grep -Ev "$bin_safe" 2>"$bin_err") || _as_frc=$?
    if [ "$_as_frc" = 0 ]; then
        echo "AUDIT FAILED ($_as_label): personal path detected in binary $_as_display:" >&2
        printf '%s\n' "$_as_unsafe" | head -n 3 >&2
        return 1
    elif [ "$_as_frc" != 1 ]; then
        echo "AUDIT FAILED ($_as_label): binary scan error on $_as_display (rc=$_as_frc)" >&2
        cat "$bin_err" >&2
        return 1
    fi
    return 0
}

audit_stage() {
    root=$1
    label=$2
    vd="$root/.adds/${PKG_NAME}"
    echo "=== Auditing $label for personal data & forbidden files ==="
    world_writable=$(find "$vd" \( -type f -o -type d \) -perm -0002) || exit 14
    if [ -n "$world_writable" ]; then
        echo "AUDIT FAILED ($label): world-writable files or directories:" >&2
        echo "$world_writable" >&2
        exit 14
    fi
    bad_files=$(find "$root" \( \
        -name 'veradroid-sys.img' -o -name 'battery.log' -o -name 'settings.conf' -o \
        -name 'settings.apps' -o -name 'kobo-screen.raw' -o -name '*.log' -o \
        -name '.DS_Store' -o -name '._*' -o -name 'wpa_supplicant*' -o \
        -name '*weread*.apk' -o -name 'WRBook*' -o -name 'WRReader*' -o -name 'WRAccount*' -o \
        -name '*.key' \
    \) 2>/dev/null || true)
    if [ -n "$bad_files" ]; then
        echo "AUDIT FAILED ($label): forbidden files found:" >&2
        echo "$bad_files" >&2
        exit 10
    fi

    extra_apks=$(find "$root" -name '*.apk' ! -name 'VeraHome.apk' ! -name 'VeraIME.apk' 2>/dev/null || true)
    if [ -n "$extra_apks" ]; then
        echo "AUDIT FAILED ($label): unexpected APK(s) found:" >&2
        echo "$extra_apks" >&2
        exit 10
    fi

    # A real absolute /Users/... or /home/... path is personal data, but the release's own
    # shell variable "$X/home/..." is not: only match when the slash is not part of $X.
    personal_pat='192\.168\.[0-9]+\.[0-9]+|(^|[^$[:alnum:]_])/Users/[^/[:space:]]+|(^|[^$[:alnum:]_])/home/[^/[:space:]]+'
    [ -n "${AUDIT_EXTRA_PATTERNS:-}" ] && personal_pat="${personal_pat}|${AUDIT_EXTRA_PATTERNS}"
    personal_hits=$(grep -rnI -E "$personal_pat" \
        "$vd/boot" \
        "$vd/models" \
        "$vd/nm" \
        "$vd/koplugin" \
        "$vd/install.sh" \
        "$vd/manifest.json" \
        "$root/.adds/nm" \
        "$root/.adds/koreader" \
        "$root/README-INSTALL.txt" 2>/dev/null || true)
    if [ -n "$personal_hits" ]; then
        echo "AUDIT FAILED ($label): personal string detected:" >&2
        echo "$personal_hits" >&2
        exit 11
    fi

    # grep -I above skips binaries, whose DWARF/debug sections can still embed the
    # builder's absolute workdir. grep -a scans every byte (including .debug_str and
    # .debug_line_str) and needs no binutils, so the scan cannot silently skip.
    # The optional 0..16-char ASCII prefix catches length-prefixed dex/class paths
    # (e.g. F/Users/...); bin_safe drops known-safe Kobo/Android /home substrings.
    bin_pat='[A-Za-z0-9_./$-]{0,16}(/Users/[^/[:space:]]+|/home/[^/[:space:]]+)'
    [ -n "${AUDIT_EXTRA_PATTERNS:-}" ] && bin_pat="${bin_pat}|(${AUDIT_EXTRA_PATTERNS})"
    bin_safe='(/dev/kfb/home/|veradroid/home/|\$X/home/)[^/[:space:]]*$'
    set --
    [ -d "$vd/bin" ] && set -- "$@" "$vd/bin"
    [ -d "$vd/kmod" ] && set -- "$@" "$vd/kmod"
    if [ "$#" -gt 0 ]; then
        bin_list="$WORK/bin-audit.list"
        bin_err="$WORK/bin-audit.err"
        bin_raw="$WORK/bin-audit.raw"
        if ! find "$@" -type f > "$bin_list" 2>"$bin_err"; then
            echo "AUDIT FAILED ($label): binary scan error: cannot enumerate $*" >&2
            cat "$bin_err" >&2
            rm -f "$bin_list" "$bin_raw" "$bin_err"
            exit 11
        fi
        while IFS= read -r bf; do
            if ! audit_scan_binary "$label" "$bf" "$bf"; then
                rm -f "$bin_list" "$bin_raw" "$bin_err"
                exit 11
            fi
            case "$bf" in
                *.apk|*.jar)
                    # Compressed entries are invisible to the raw grep above; expand
                    # the archive and fail closed if unzip cannot read it.
                    if ! unzip -p "$bf" </dev/null > "$bin_raw" 2>"$bin_err"; then
                        echo "AUDIT FAILED ($label): binary scan error on $bf (unzip failed)" >&2
                        cat "$bin_err" >&2
                        rm -f "$bin_list" "$bin_raw" "$bin_err"
                        exit 11
                    fi
                    if ! audit_scan_binary "$label" "$bf" "$bin_raw"; then
                        rm -f "$bin_list" "$bin_raw" "$bin_err"
                        exit 11
                    fi
                    rm -f "$bin_raw"
                    ;;
            esac
        done < "$bin_list"
        rm -f "$bin_list" "$bin_raw" "$bin_err"
    fi

    if [ -d "$vd/seed" ]; then
        seed_hits=$(grep -rnI -iE 'weread|6307b89fb17c2462' "$vd/seed" 2>/dev/null || true)
        if [ -n "$seed_hits" ]; then
            echo "AUDIT FAILED ($label): un-scrubbed entry in seed/:" >&2
            echo "$seed_hits" >&2
            exit 12
        fi
    fi

    if [ -f "$vd/rootfs.tar.gz" ]; then
        rfs_hits=$(tar -tzf "$vd/rootfs.tar.gz" | grep -iE 'weread|WRBook|WRReader|WRAccount|/data/app/|/data/data/' || true)
        if [ -n "$rfs_hits" ]; then
            echo "AUDIT FAILED ($label): unexpected data in rootfs.tar.gz:" >&2
            echo "$rfs_hits" >&2
            exit 13
        fi
    fi

    if [ -e "$vd/SHA256SUMS.sig" ] || [ -L "$vd/SHA256SUMS.sig" ]; then
        echo "AUDIT FAILED ($label): SHA256SUMS.sig must not live inside the v1.2.0-compatible payload" >&2
        exit 10
    fi

    if [ "${ALLOW_UNSIGNED:-0}" != 1 ]; then
        if [ ! -f "$root/README-INSTALL.txt" ] || [ -L "$root/README-INSTALL.txt" ]; then
            echo "AUDIT FAILED ($label): README-INSTALL.txt is missing or unsafe" >&2
            exit 10
        fi
        sig_line=$(sed -n 's/^SHA256SUMS-Ed25519-Sig: \([0-9a-f]\{128\}\)$/\1/p' "$root/README-INSTALL.txt")
        sig_count=$(printf '%s\n' "$sig_line" | grep -cE '^[0-9a-f]{128}$' || true)
        if [ "$sig_count" != 1 ]; then
            echo "AUDIT FAILED ($label): README-INSTALL.txt must have exactly one SHA256SUMS-Ed25519-Sig trailer (got $sig_count)" >&2
            exit 10
        fi
        sig_check=$(mktemp "$WORK/audit-sig.XXXXXX") || { echo "AUDIT FAILED ($label): cannot create signature temp" >&2; exit 10; }
        if ! printf '%s\n' "$sig_line" > "$sig_check"; then
            rm -f "$sig_check"
            echo "AUDIT FAILED ($label): cannot write signature temp" >&2
            exit 10
        fi
        vdsign_host
        if ! "$VDSIGN_HOST" verify "$vd/boot/release.pub" "$vd/SHA256SUMS" "$sig_check"; then
            rm -f "$sig_check"
            echo "AUDIT FAILED ($label): README SHA256SUMS-Ed25519-Sig does not verify with boot/release.pub" >&2
            exit 10
        fi
        rm -f "$sig_check"
        echo "  PASS  $label README SHA256SUMS-Ed25519-Sig verified against boot/release.pub"
    else
        echo "  WARN  ALLOW_UNSIGNED=1: $label audit skipped signature verification" >&2
    fi

    echo "  PASS  $label privacy & hygiene audit clean!"
}

# ==============================================================================
# Build 1: FULL package (Fresh Install + safe over existing install)
# ==============================================================================
echo "=== [2/5] Staging FULL package (Fresh Install) ==="
FULL_STAGE=$WORK/full
stage_common "$FULL_STAGE" "full"
FULL_VD="$FULL_STAGE/.adds/${PKG_NAME}"

mkdir -p "$FULL_VD/fonts" "$FULL_VD/seed/user0"
cp "$LEGACY_DIR/rootfs.tar.gz" "$FULL_VD/rootfs.tar.gz"
[ -f "$LEGACY_DIR/fonts/LXGWWenKai-Regular.ttf" ] && cp "$LEGACY_DIR/fonts/LXGWWenKai-Regular.ttf" "$FULL_VD/fonts/"
[ -f "$LEGACY_DIR/fonts/OFL.txt" ] && cp "$LEGACY_DIR/fonts/OFL.txt" "$FULL_VD/fonts/"

# Copy and scrub clean user0 seed (strip WeRead stubs & static android_id; init-sysimg.sh generates fresh random ID)
cp "$LEGACY_DIR/user0.xml" "$FULL_VD/seed/user0.xml"
cp "$LEGACY_DIR/user0/"*.xml "$FULL_VD/seed/user0/"
python3 - "$FULL_VD/seed/user0" <<'PY'
import os, re, sys
d = sys.argv[1]
for fn in os.listdir(d):
    if not fn.endswith('.xml'):
        continue
    p = os.path.join(d, fn)
    s = open(p, 'r', encoding='utf-8').read()
    s = re.sub(r'[ \t]*<pkg\s+name="com\.tencent\.weread\.eink"[^>]*>.*?</pkg>\r?\n?', '', s, flags=re.S)
    s = re.sub(r'[ \t]*<(?:pkg|package)\s+name="com\.tencent\.weread\.eink"[^/>]*/>\r?\n?', '', s)
    s = re.sub(r'(name="android_id"\s+value=")[0-9a-fA-F]+(")', r'\g<1>0000000000000000\g<2>', s)
    open(p, 'w', encoding='utf-8').write(s)
PY
chmod 644 "$FULL_VD/seed/user0.xml" "$FULL_VD/seed/user0/"*.xml

write_manifest_and_sums "$FULL_STAGE" "full"
audit_stage "$FULL_STAGE" "FULL"

# ==============================================================================
# Build 2: UPGRADE package (Lightweight Incremental Upgrade)
# ==============================================================================
echo "=== [3/5] Staging UPGRADE package (Incremental Upgrade) ==="
UPG_STAGE=$WORK/upgrade
stage_common "$UPG_STAGE" "upgrade"
write_manifest_and_sums "$UPG_STAGE" "upgrade"
audit_stage "$UPG_STAGE" "UPGRADE"

# ==============================================================================
# Zip archives cleanly (no macOS resource forks / extended attributes)
# ==============================================================================
echo "=== [4/5] Creating ZIP archives in $OUT_DIR ==="
FULL_ZIP="$OUT_DIR/${PKG_NAME}-${VER}-full.zip"
UPG_ZIP="$OUT_DIR/${PKG_NAME}-${VER}-upgrade.zip"
rm -f "$FULL_ZIP" "$UPG_ZIP" "$OUT_DIR/SHA256SUMS.txt"

( cd "$FULL_STAGE" && zip -q -r -X "$FULL_ZIP" .adds README-INSTALL.txt )
( cd "$UPG_STAGE"  && zip -q -r -X "$UPG_ZIP"  .adds README-INSTALL.txt )

(
    cd "$OUT_DIR"
    shasum -a 256 "${PKG_NAME}-${VER}-full.zip" "${PKG_NAME}-${VER}-upgrade.zip" > SHA256SUMS.txt
)

echo "=== [5/5] Verifying ZIP integrity ==="
unzip -tq "$FULL_ZIP"
unzip -tq "$UPG_ZIP"
rm -rf "$WORK"

echo ""
echo "Release packages built successfully:"
ls -lh "$FULL_ZIP" "$UPG_ZIP" "$OUT_DIR/SHA256SUMS.txt"
cat "$OUT_DIR/SHA256SUMS.txt"
