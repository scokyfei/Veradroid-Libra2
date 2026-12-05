#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Offline incremental updater for VeraDroid on Kobo Libra 2 (N418).
#
# Drop Veradroid-Libra2-<ver>-upgrade.zip (or -full.zip) into:
#   /mnt/onboard/.adds/Veradroid-Libra2/update/
# It will be applied automatically on next launch (NickelMenu or KOReader),
# or manually via:
#   sh /mnt/onboard/.adds/Veradroid-Libra2/boot/lib/localupdate.sh check
#   sh /mnt/onboard/.adds/Veradroid-Libra2/boot/lib/localupdate.sh install [--force] [--quiet] [--allow-unsigned]
#   sh /mnt/onboard/.adds/Veradroid-Libra2/boot/lib/localupdate.sh recover [--quiet]
# --allow-unsigned is a manual SSH rescue override ONLY; veradroid.sh / offlineupd never pass it.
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
INPROG=$VD/state/upgrade.in_progress
LOG=$VD/logs/localupdate.log
NM_DIR=/mnt/onboard/.adds/nm
KO_PLUGINS=/mnt/onboard/.adds/koreader/plugins

MODE=${1:-check}
shift 2>/dev/null || true
FORCE=0
QUIET=0
# Never inherit this from the environment: veradroid.sh / offlineupd run with the
# launcher's env and must always enforce signatures. Only the explicit CLI flag
# (a manual SSH rescue) can turn verification off.
ALLOW_UNSIGNED=0
for arg in "$@"; do
    case "$arg" in
        --force) FORCE=1 ;;
        --quiet) QUIET=1 ;;
        --allow-unsigned) ALLOW_UNSIGNED=1 ;;
    esac
done

lg() { echo "[$(date '+%F %T')] $*" 2>/dev/null >> "$LOG" || true; }
say() { [ "$QUIET" = 1 ] || echo "$*"; lg "$*"; }

# Files/directories replaced by an upgrade. Defined before recover_interrupted()
# so an interrupted install can roll back to the intact $BAK copy.
payload='boot bin models kmod koplugin nm seed rootfs.tar.gz install.sh launch.sh LICENSE NOTICE THIRD_PARTY.md'
metadata='manifest.json VERSION'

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

# Publish launch.sh without ever unlinking the live copy: stage, sync, rename.
install_launch_atomic() {
    [ -f "$1" ] || return 1
    if ! cp -f "$1" "$VD/launch.sh.tmp"; then
        rm -f "$VD/launch.sh.tmp" 2>/dev/null || true
        return 1
    fi
    if ! chmod 755 "$VD/launch.sh.tmp" || ! sync; then
        rm -f "$VD/launch.sh.tmp" 2>/dev/null || true
        return 1
    fi
    if ! mv -f "$VD/launch.sh.tmp" "$VD/launch.sh"; then
        rm -f "$VD/launch.sh.tmp" 2>/dev/null || true
        return 1
    fi
    sync
}

# A boot/ tree is only usable with the launcher plus both libraries. Keep this
# predicate identical to host/kobo/launch.sh's boot_complete().
boot_complete() {
    [ -n "$1" ] &&
        [ -f "$1/veradroid.sh" ] &&
        [ -f "$1/lib/common.sh" ] &&
        [ -f "$1/lib/localupdate.sh" ] &&
        sh -n "$1/veradroid.sh" 2>/dev/null &&
        sh -n "$1/lib/common.sh" 2>/dev/null &&
        sh -n "$1/lib/localupdate.sh" 2>/dev/null
}

# Put the external NickelMenu/KOReader entries back from $BAK. A half-applied
# upgrade may already have published entries that belong to the new payload;
# recovery/rollback must restore the matching old entries too.
restore_external_entries_from_bak() {
    if [ -d "$NM_DIR" ] && [ -f "$BAK/nm/Veradroid-Libra2" ]; then
        _re_tmp="$NM_DIR/Veradroid-Libra2.recover.$$"
        if ! cp -f "$BAK/nm/Veradroid-Libra2" "$_re_tmp" 2>/dev/null ||
            ! mv -f "$_re_tmp" "$NM_DIR/Veradroid-Libra2" 2>/dev/null; then
            rm -f "$_re_tmp" 2>/dev/null || true
            lg "recovery failed: cannot restore $NM_DIR/Veradroid-Libra2"
            return 1
        fi
    fi
    if [ -d "$KO_PLUGINS" ] && [ -d "$BAK/koplugin/Veradroid-Libra2.koplugin" ]; then
        _re_plugin=$KO_PLUGINS/Veradroid-Libra2.koplugin
        rm -rf "$_re_plugin.new" "$_re_plugin.old" || return 1
        if ! vfat_copy_dir "$BAK/koplugin/Veradroid-Libra2.koplugin" "$_re_plugin.new"; then
            rm -rf "$_re_plugin.new" 2>/dev/null || true
            lg "recovery failed: cannot stage $KO_PLUGINS/Veradroid-Libra2.koplugin"
            return 1
        fi
        if [ -e "$_re_plugin" ] && ! mv -f "$_re_plugin" "$_re_plugin.old"; then
            rm -rf "$_re_plugin.new" 2>/dev/null || true
            lg "recovery failed: cannot move aside $_re_plugin"
            return 1
        fi
        if ! mv -f "$_re_plugin.new" "$_re_plugin"; then
            [ ! -e "$_re_plugin.old" ] || mv -f "$_re_plugin.old" "$_re_plugin"
            rm -rf "$_re_plugin.new" 2>/dev/null || true
            lg "recovery failed: cannot install $_re_plugin"
            return 1
        fi
        rm -rf "$_re_plugin.old"
    fi
    return 0
}

PRESERVE_STAGE=0

# Recover from a crash/power loss during install. Two independent windows:
#   1. boot/ was moved to $STAGE/boot.old but $STAGE/boot.new was never moved in.
#   2. upgrade.in_progress exists: payload was partially applied after the backup.
# $BAK is the only intact copy during window 2, so it is NEVER deleted here. If
# any restore step fails, leave $BAK and $INPROG intact and fail loudly.
recover_interrupted() {
    if ! boot_complete "$VD/boot"; then
        _ri_cand=
        for _ri_try in "$STAGE/boot.old" "$BAK/boot"; do
            if boot_complete "$_ri_try"; then
                _ri_cand=$_ri_try
                break
            fi
        done
        if [ -n "$_ri_cand" ]; then
            if rm -rf "$VD/boot" &&
                mkdir -p "$VD/boot" &&
                cp -rf "$_ri_cand/." "$VD/boot/" &&
                chmod 755 "$VD/boot/"*.sh 2>/dev/null &&
                sync; then
                lg "recovered interrupted boot swap from $_ri_cand"
            else
                lg "recovery failed: cannot restore $VD/boot from $_ri_cand"
                PRESERVE_STAGE=1
                return 1
            fi
        else
            lg "recovery: $VD/boot is incomplete and no boot.old/upgrade.bak candidate exists"
        fi
    fi

    if [ -f "$INPROG" ]; then
        if [ ! -d "$BAK" ] || [ ! -f "$BAK/boot/veradroid.sh" ]; then
            lg "recovery: $INPROG present but $BAK is not a usable backup; leaving both intact"
            PRESERVE_STAGE=1
            return 1
        fi
        mkdir -p "$STAGE" 2>/dev/null || true
        if [ -f "$BAK/VERSION" ]; then
            if ! cp "$BAK/VERSION" "$STAGE/VERSION.recover" 2>/dev/null ||
                ! mv -f "$STAGE/VERSION.recover" "$VD/VERSION" 2>/dev/null; then
                lg "recovery failed: cannot restore VERSION from $BAK"
                PRESERVE_STAGE=1
                return 1
            fi
        elif ! rm -f "$VD/VERSION" 2>/dev/null; then
            lg "recovery failed: cannot remove $VD/VERSION"
            PRESERVE_STAGE=1
            return 1
        fi
        sync
        _ri_failed=
        for _ri_item in $payload manifest.json; do
            if [ "$_ri_item" = launch.sh ]; then
                if [ -f "$BAK/launch.sh" ]; then
                    install_launch_atomic "$BAK/launch.sh" || _ri_failed="$_ri_failed launch.sh"
                elif ! rm -f "$VD/launch.sh"; then
                    _ri_failed="$_ri_failed launch.sh"
                fi
                continue
            fi
            if ! rm -rf "$VD/$_ri_item"; then
                _ri_failed="$_ri_failed $_ri_item"
                continue
            fi
            if [ -e "$BAK/$_ri_item" ] && ! vfat_copy_item "$BAK/$_ri_item" "$VD/$_ri_item"; then
                _ri_failed="$_ri_failed $_ri_item"
            fi
        done
        sync
        restore_external_entries_from_bak || _ri_failed="$_ri_failed external-entries"
        if [ -n "$_ri_failed" ]; then
            lg "recovery failed restoring:$_ri_failed (backup kept at $BAK)"
            PRESERVE_STAGE=1
            return 1
        fi
        sync
        if ! rm -f "$INPROG" 2>/dev/null; then
            lg "recovery failed: cannot remove $INPROG"
            PRESERVE_STAGE=1
            return 1
        fi
        sync
        lg "recovered interrupted upgrade from $BAK"
    fi
    return 0
}

# Strip ONLY the Kobo platform suffix (-kobo-libra2 / -kobo-*). Pre-release tags
# (-dev, -alpha*, -beta*, -rc*) are part of the version and are kept.
norm_ver() {
    _nv=$1
    case "$_nv" in
        *-kobo-*) _nv=${_nv%%-kobo-*} ;;
    esac
    printf '%s' "$_nv"
}

cur_ver() {
    _cv=$(head -1 "$VD/VERSION" 2>/dev/null | tr -d '\r')
    norm_ver "$_cv"
}

ver_gt() { # returns 0 if $1 > $2 (SemVer: release outranks its pre-releases)
    [ "$1" = "$2" ] && return 1
    printf '%s\n%s\n' "$1" "$2" | awk '
        NR == 1 { v1 = $0 }
        NR == 2 { v2 = $0 }
        END {
            p = index(v1, "-")
            if (p) { c1 = substr(v1, 1, p - 1); r1 = substr(v1, p + 1) } else { c1 = v1; r1 = "" }
            p = index(v2, "-")
            if (p) { c2 = substr(v2, 1, p - 1); r2 = substr(v2, p + 1) } else { c2 = v2; r2 = "" }
            n1 = split(c1, a, "."); n2 = split(c2, b, ".")
            n = n1 > n2 ? n1 : n2
            for (i = 1; i <= n; i++) {
                x = a[i] + 0; y = b[i] + 0
                if (x > y) exit 0
                if (x < y) exit 1
            }
            if (r1 == "" && r2 == "") exit 1
            if (r1 == "") exit 0
            if (r2 == "") exit 1
            n1 = split(r1, a, "."); n2 = split(r2, b, ".")
            n = n1 < n2 ? n1 : n2
            for (i = 1; i <= n; i++) {
                if (a[i] == b[i]) continue
                if (a[i] ~ /^[0-9]+$/ && b[i] ~ /^[0-9]+$/) {
                    if (a[i] + 0 > b[i] + 0) exit 0
                    exit 1
                }
                if (a[i] > b[i]) exit 0
                exit 1
            }
            if (n1 > n2) exit 0
            exit 1
        }'
}

write_result() {
    {
        echo "time=$(date '+%F %T')"
        for kv in "$@"; do printf '%s\n' "$kv"; done
    } > "$UPD/result.txt.tmp" 2>/dev/null && mv -f "$UPD/result.txt.tmp" "$UPD/result.txt" 2>/dev/null || true
}

# Extract the version from a supported package basename (anchored, keeps pre-release tags).
zip_ver_from_name() { # $1 = basename
    _zv=$(printf '%s' "$1" | sed -n 's/^[Vv]era[Dd]roid-\([Kk]obo-\)\{0,1\}[Ll]ibra2-\([0-9][0-9.]*\(-[a-zA-Z0-9][a-zA-Z0-9._]*\)\{0,1\}\)-upgrade\.zip$/\2/p')
    [ -n "$_zv" ] || _zv=$(printf '%s' "$1" | sed -n 's/^[Vv]era[Dd]roid-\([Kk]obo-\)\{0,1\}[Ll]ibra2-\([0-9][0-9.]*\(-[a-zA-Z0-9][a-zA-Z0-9._]*\)\{0,1\}\)-full\.zip$/\2/p')
    [ -n "$_zv" ] || _zv=$(printf '%s' "$1" | sed -n 's/^[Vv]era[Dd]roid-\([Kk]obo-\)\{0,1\}[Ll]ibra2-\([0-9][0-9.]*\(-[a-zA-Z0-9][a-zA-Z0-9._]*\)\{0,1\}\)\.zip$/\2/p')
    [ -n "$_zv" ] || return 1
    printf '%s' "$_zv"
}

# Lightweight install-mode pre-check: signature (SRC sig member if present, otherwise
# the single README trailer) + manifest hash/version binding against the installed
# release.pub. Used by find_best_zip so an unsigned newer zip never shadows a signed one.
zip_verify_candidate() { # $1 = zip, $2 = expected filename version
    _zvc_want=$2
    [ -f "$1" ] && [ ! -L "$1" ] || return 1
    [ -x "$VD/bin/vdsign" ] && [ -f "$VD/boot/release.pub" ] && [ ! -L "$VD/boot/release.pub" ] || return 1
    _zvc_t=$(mktemp -d "$W/ou.pre.XXXXXX" 2>/dev/null) || return 1
    _zvc_rc=1
    _zvc_have=
    for _zvc_pref in ".adds/Veradroid-Libra2" ".adds/veradroid-libra2"; do
        unzip -p "$1" "$_zvc_pref/SHA256SUMS" 2>/dev/null | head -c 1048577 > "$_zvc_t/SHA256SUMS"
        _zvc_ssz=$(wc -c < "$_zvc_t/SHA256SUMS" 2>/dev/null | tr -d ' ')
        if [ -z "$_zvc_ssz" ] || [ "$_zvc_ssz" -lt 1 ] || [ "$_zvc_ssz" -gt 1048576 ]; then
            continue
        fi
        _zvc_has_sig=0
        if unzip -l "$1" 2>/dev/null |
            awk -v m="$_zvc_pref/SHA256SUMS.sig" '$NF == m { found=1 } END { exit !found }'; then
            _zvc_has_sig=1
        fi
        unzip -p "$1" "$_zvc_pref/SHA256SUMS.sig" 2>/dev/null | head -c 513 > "$_zvc_t/SHA256SUMS.sig"
        _zvc_gsz=$(wc -c < "$_zvc_t/SHA256SUMS.sig" 2>/dev/null | tr -d ' ')
        _zvc_sigok=0
        if [ "$_zvc_has_sig" = 1 ]; then
            [ -n "$_zvc_gsz" ] && [ "$_zvc_gsz" -ge 1 ] && [ "$_zvc_gsz" -le 512 ] && _zvc_sigok=1
        elif [ "$_zvc_gsz" = 0 ]; then
            unzip -p "$1" "README-INSTALL.txt" 2>/dev/null | head -c 65537 > "$_zvc_t/README-INSTALL.txt"
            _zvc_rsz=$(wc -c < "$_zvc_t/README-INSTALL.txt" 2>/dev/null | tr -d ' ')
            if [ -n "$_zvc_rsz" ] && [ "$_zvc_rsz" -ge 1 ] && [ "$_zvc_rsz" -le 65536 ]; then
                _zvc_rlines=$(grep -cE '^SHA256SUMS-Ed25519-Sig: [0-9a-f]{128}$' "$_zvc_t/README-INSTALL.txt" 2>/dev/null)
                if [ "$_zvc_rlines" = 1 ]; then
                    grep -E '^SHA256SUMS-Ed25519-Sig: [0-9a-f]{128}$' "$_zvc_t/README-INSTALL.txt" |
                        sed 's/^SHA256SUMS-Ed25519-Sig: //' > "$_zvc_t/SHA256SUMS.sig"
                    _zvc_sigok=1
                fi
            fi
        fi
        [ "$_zvc_sigok" = 1 ] || continue
        if "$VD/bin/vdsign" verify "$VD/boot/release.pub" "$_zvc_t/SHA256SUMS" "$_zvc_t/SHA256SUMS.sig" >/dev/null 2>&1; then
            _zvc_have=1
            break
        fi
    done
    if [ "$_zvc_have" = 1 ]; then
        unzip -p "$1" "$_zvc_pref/manifest.json" 2>/dev/null | head -c 65537 > "$_zvc_t/manifest.json"
        _zvc_msz=$(wc -c < "$_zvc_t/manifest.json" 2>/dev/null | tr -d ' ')
        _zvc_msha=$(sha256sum "$_zvc_t/manifest.json" 2>/dev/null | awk '{print $1}')
        _zvc_want_msha=$(LC_ALL=C awk -v want="manifest.json" '
            {
                h = substr($0, 1, 64); m = substr($0, 65, 2); n = substr($0, 67)
                if (length($0) != 66 + length(n) || h ~ /[^0-9a-fA-F]/ ||
                    (m != "  " && m != " *")) next
                if (n == want) { if (found) bad = 1; found = 1; print h }
            }
            END { if (!found || bad) exit 1 }
        ' "$_zvc_t/SHA256SUMS" 2>/dev/null) || _zvc_want_msha=
        _zvc_prod=$(grep -cE '"product"[[:space:]]*:[[:space:]]*"veradroid-kobo-libra2"' "$_zvc_t/manifest.json" 2>/dev/null || true)
        _zvc_mver=$(sed -n 's/.*"version"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$_zvc_t/manifest.json" 2>/dev/null | head -n 1)
        _zvc_mver=$(norm_ver "$_zvc_mver")
        if [ -n "$_zvc_msz" ] && [ "$_zvc_msz" -ge 1 ] && [ "$_zvc_msz" -le 65536 ] &&
            [ -n "$_zvc_msha" ] && [ -n "$_zvc_want_msha" ] && [ "$_zvc_msha" = "$_zvc_want_msha" ] &&
            [ "$_zvc_prod" = 1 ] && [ -n "$_zvc_mver" ] && [ "$_zvc_mver" = "$_zvc_want" ]; then
            _zvc_rc=0
        fi
    fi
    rm -rf "$_zvc_t" 2>/dev/null
    return "$_zvc_rc"
}

find_best_zip() {
    best=
    bestver=
    for f in "$UPD"/Veradroid-Libra2-*.zip "$UPD"/VeraDroid-Kobo-Libra2-*.zip "$UPD"/veradroid-kobo-libra2-*.zip; do
        [ -f "$f" ] || continue
        bn=${f##*/}
        v=$(zip_ver_from_name "$bn") || continue
        # Install mode only: verify candidates so an unsigned/forged newer zip can
        # never shadow a valid signed one on automatic boot. check mode stays fast.
        if [ "${FINDBEST_VERIFY_SIG:-0}" = 1 ] && [ "$ALLOW_UNSIGNED" != 1 ] &&
            [ -x "$VD/bin/vdsign" ] && [ -f "$VD/boot/release.pub" ] && [ ! -L "$VD/boot/release.pub" ]; then
            zip_verify_candidate "$f" "$v" || { lg "find_best_zip: skipping unverified ${bn}"; continue; }
        fi
        if [ -z "$best" ] || ver_gt "$v" "$bestver"; then
            best=$f
            bestver=$v
        fi
    done
    [ -n "$best" ] && printf '%s\t%s\n' "$best" "$bestver"
}

if [ "$MODE" = check ]; then
    FINDBEST_VERIFY_SIG=0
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

[ "$MODE" = install ] || [ "$MODE" = recover ] ||
    { echo "usage: localupdate.sh check | install [--force] [--quiet] [--allow-unsigned] | recover [--quiet]"; exit 2; }

# Minimal lock fallback for `recover` when $VD/boot (and thus common.sh) is
# missing: recover_interrupted() must still be able to restore boot.old. A real
# common.sh (normal install / launch.sh path) overrides these two helpers.
_pl_me=$$
pid_lock_acquire() { mkdir "$1" 2>/dev/null && printf '%s\n' "$$" > "$1/pid" 2>/dev/null; }
pid_lock_release() { [ "$(cat "$1/pid" 2>/dev/null)" = "$2" ] && rm -rf "$1"; }
if [ -f "$VD/boot/lib/common.sh" ]; then
    VD_COMMON_HELPERS_ONLY=1
    # A non-interactive POSIX shell aborts when "." cannot open the file, so
    # check -f first; only recover mode may proceed with the fallback helpers.
    if ! . "$VD/boot/lib/common.sh" && [ "$MODE" != recover ]; then
        echo "localupdate: cannot load $VD/boot/lib/common.sh" >&2
        exit 1
    fi
    unset VD_COMMON_HELPERS_ONLY
elif [ "$MODE" != recover ]; then
    echo "localupdate: missing $VD/boot/lib/common.sh" >&2
    exit 1
fi
mkdir -p "$W" || exit 1
if ! pid_lock_acquire "$LOCK" 20 10; then
    say "另一个更新任务正在进行中。"
    exit 1
fi
lock_pid=$_pl_me
cleanup() {
    if [ "$(cat "$LOCK/pid" 2>/dev/null)" = "$lock_pid" ]; then
        # Never remove a staging area that still holds the only recoverable boot/
        # copy after a failed recovery.
        [ "$PRESERVE_STAGE" = 1 ] || rm -rf "$STAGE"
        pid_lock_release "$LOCK" "$lock_pid" 2>/dev/null || true
    fi
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM

# Refuse live overwrite while Android container is running. This MUST run before
# recovery: recover/install rewrite boot/, bin/ and kmod/ and must never touch
# them underneath a live container.
pid=$(cat "$W/pid" 2>/dev/null || true)
if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; then
    say "VeraDroid 正在运行，请先停止后再应用升级包。"
    exit 1
fi

# Roll back a crash/power-loss interruption BEFORE install deletes $STAGE or
# recreates $BAK. In recover mode this is the whole job.
if [ "$MODE" = recover ]; then
    recover_interrupted
    exit $?
fi
recover_interrupted || exit 1

# Honor the exact package cmd.sh verified (one-shot .target marker) before any
# best-effort scan. This prevents a newer forged/unsigned zip from being picked.
found=
if [ -f "$UPD/.target" ] && [ ! -L "$UPD/.target" ]; then
    target_bn=$(head -n 1 "$UPD/.target" 2>/dev/null | tr -d '\r\n')
    rm -f "$UPD/.target" 2>/dev/null || true
    case "$target_bn" in ''|.|..|*/*) target_bn= ;; esac
    if [ -n "$target_bn" ] && [ -f "$UPD/$target_bn" ] && [ ! -L "$UPD/$target_bn" ]; then
        target_ver=$(zip_ver_from_name "$target_bn") || target_ver=
        if [ -n "$target_ver" ]; then
            found=$(printf '%s\t%s\n' "$UPD/$target_bn" "$target_ver")
            lg "using requested update target $target_bn ($target_ver)"
        fi
    fi
fi
if [ -z "$found" ]; then
    FINDBEST_VERIFY_SIG=1
    found=$(find_best_zip || true)
fi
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

# FAIL CLOSED: verify SHA256SUMS against the CURRENTLY INSTALLED release.pub before
# any hash check, version decision or backup/install work. Never trust the zip's own
# boot/release.pub (that would let an attacker re-sign a forged package).
# Signature location: $SRC/SHA256SUMS.sig (newer layout) OR the single
# "SHA256SUMS-Ed25519-Sig: <128 hex>" trailer in README-INSTALL.txt (1.2.0-compatible
# layout; README lives outside $vd so old updaters accept the payload file list).
if [ "$ALLOW_UNSIGNED" != 1 ]; then
    _lu_sig=
    if [ -x "$VD/bin/vdsign" ] &&
        [ -f "$VD/boot/release.pub" ] && [ ! -L "$VD/boot/release.pub" ]; then
        if [ -e "$SRC/SHA256SUMS.sig" ] || [ -L "$SRC/SHA256SUMS.sig" ]; then
            # Present (even as a symlink/oversized file): never fall back to README.
            [ -f "$SRC/SHA256SUMS.sig" ] && [ ! -L "$SRC/SHA256SUMS.sig" ] && _lu_sig=$SRC/SHA256SUMS.sig
        elif [ -f "$stage/README-INSTALL.txt" ] && [ ! -L "$stage/README-INSTALL.txt" ] &&
            [ "$(wc -c < "$stage/README-INSTALL.txt" 2>/dev/null | tr -d ' ')" -le 65536 ]; then
            _lu_lines=$(grep -cE '^SHA256SUMS-Ed25519-Sig: [0-9a-f]{128}$' "$stage/README-INSTALL.txt" 2>/dev/null)
            if [ "$_lu_lines" = 1 ]; then
                if grep -E '^SHA256SUMS-Ed25519-Sig: [0-9a-f]{128}$' "$stage/README-INSTALL.txt" |
                    sed 's/^SHA256SUMS-Ed25519-Sig: //' > "$STAGE/readme.sig"; then
                    _lu_sig=$STAGE/readme.sig
                fi
            fi
        fi
        if [ -n "$_lu_sig" ] &&
            "$VD/bin/vdsign" verify "$VD/boot/release.pub" "$SRC/SHA256SUMS" "$_lu_sig"; then
            lg "SHA256SUMS signature verified against installed boot/release.pub"
        else
            fail "升级包数字签名无效或缺失"
        fi
    else
        fail "升级包数字签名无效或缺失"
    fi
else
    lg "ALLOW_UNSIGNED=1: signature verification skipped by manual override"
fi

[ -f "$SRC/manifest.json" ] || fail "升级包缺少 manifest.json"
grep -q '"product"[[:space:]]*:[[:space:]]*"veradroid-kobo-libra2"' "$SRC/manifest.json" || fail "非 Kobo Libra 2 专用安装包"
mver=$(sed -n 's/.*"version"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$SRC/manifest.json" | head -n 1)
mver=$(norm_ver "$mver")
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
        "$stage/README-INSTALL.txt"|"$SRC/SHA256SUMS"|"$SRC/SHA256SUMS.sig") ;;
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
    [ "$(norm_ver "$(head -1 "$SRC/VERSION" | tr -d '\r')")" = "$mver" ] ||
    fail "VERSION 与 manifest.json 版本不匹配"
[ -f "$SRC/boot/veradroid.sh" ] || fail "升级包缺少启动脚本"
for script in "$SRC"/boot/*.sh "$SRC"/boot/lib/*.sh; do
    [ -f "$script" ] || continue
    sh -n "$script" || fail "启动脚本语法检查失败: ${script#"$SRC/"}"
done

# Include a staged rootfs from a full bundle in the same backup.
items="$payload $metadata"
rm -rf "$BAK" && mkdir -p "$BAK" || fail "无法创建回滚备份目录"
for item in $items; do
    if [ -e "$VD/$item" ]; then
        vfat_copy_item "$VD/$item" "$BAK/$item" || fail "备份 $item 失败"
    fi
done
sync || fail "无法同步回滚备份"

# Commit marker: from this point on a power loss means "payload may be half
# applied". It is removed only after the new VERSION is committed (or after a
# complete rollback), so launch.sh/localupdate.sh can recover on the next tap.
: > "$INPROG" || fail "无法写入升级提交标记"
sync || fail "无法同步升级提交标记"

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
        if [ "$item" = launch.sh ]; then
            if [ -f "$BAK/launch.sh" ]; then
                install_launch_atomic "$BAK/launch.sh" || restore_failed="$restore_failed launch.sh"
            elif ! rm -f "$VD/launch.sh"; then
                restore_failed="$restore_failed launch.sh"
            fi
            continue
        fi
        if ! rm -rf "$VD/$item" ||
            { [ -e "$BAK/$item" ] && ! vfat_copy_item "$BAK/$item" "$VD/$item"; }; then
            lg "rollback failed for $item (backup: $BAK)"
            restore_failed="$restore_failed $item"
        fi
    done
    restore_external_entries_from_bak || restore_failed="$restore_failed external-entries"
    sync
    [ -z "$restore_failed" ] || fail "$1；回滚失败:$restore_failed"
    # Only clear the commit marker once the old payload is fully back in place.
    rm -f "$INPROG" && sync || fail "$1；无法移除升级提交标记"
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
        launch.sh)
            install_launch_atomic "$SRC/$item" || rollback "复制 $item 失败"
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
[ -f "$VD/launch.sh" ] && chmod 755 "$VD/launch.sh" 2>/dev/null || true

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
# VERSION + manifest are durable now; only then is the upgrade a committed fact.
rm -f "$INPROG" && sync || rollback "无法移除升级提交标记"
trap 'exit 1' HUP INT TERM
rm -rf "$BAK" "$STAGE"
rm -f "$ZIP" "$ZIP.sha256" 2>/dev/null || true
write_result "result=ok" "file=$BN" "from=${CURVER:-0}" "to=$NEWVER" "entries=${updated_entries:-none}"
say "升级成功：${CURVER:-旧版} -> $NEWVER（已保留全部应用与数据，入口同步：${updated_entries:-保持原样}）。"
exit 0
