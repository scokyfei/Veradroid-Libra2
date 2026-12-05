# SPDX-License-Identifier: GPL-3.0-or-later
# Status reporter for VeraHome / panel on Kobo Libra 2.

# Keep version handling 100% consistent with lib/localupdate.sh: strip only the
# Kobo platform suffix, keep pre-release tags, and order 1.3.0 > 1.3.0-dev.
vd_norm_ver() {
    _vnv=$1
    case "$_vnv" in
        *-kobo-*) _vnv=${_vnv%%-kobo-*} ;;
    esac
    printf '%s' "$_vnv"
}

vd_ver_gt() { # returns 0 if $1 > $2 (SemVer: release outranks its pre-releases)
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

# Stat-keyed cache of offline-package signature/manifest results. Repeated status_write
# calls do zero unzipping while path|version|mtime|ctime|size|ino|pub_mtime|pub_size is
# unchanged. exact-line keys keep one path from substring-matching another.
offline_upd_sig_ok() { # $1 = zip path, $2 = expected version
    _os_f=$1
    _os_v=$2
    [ -f "$_os_f" ] && [ ! -L "$_os_f" ] || return 1
    [ -x "$VD/bin/vdsign" ] && [ -f "$VD/boot/release.pub" ] && [ ! -L "$VD/boot/release.pub" ] || return 1
    # Actively-written (growing) download: do not verify and do NOT cache "bad".
    _os_mt=$(stat -c '%Y' "$_os_f" 2>/dev/null) || return 1
    case "$_os_mt" in ''|*[!0-9]*) return 1 ;; esac
    _os_now=$(date +%s 2>/dev/null) || _os_now=
    _os_settle=${OFFLINE_UPD_SETTLE_S:-5}
    case "$_os_settle" in ''|*[!0-9]*) _os_settle=5 ;; esac
    if [ -n "$_os_now" ] && [ $((_os_now - _os_mt)) -ge 0 ] && [ $((_os_now - _os_mt)) -lt "$_os_settle" ]; then
        return 1
    fi
    _os_st=$(stat -c '%Y|%Z|%s|%i' "$_os_f" 2>/dev/null) || return 1
    _os_pub=$(stat -c '%Y|%s' "$VD/boot/release.pub" 2>/dev/null) || return 1
    _os_key="$_os_f|$_os_v|$_os_st|$_os_pub"
    # A '|' in the path would break the pipe-delimited cache key: bypass the cache.
    _os_nocache=0
    case "$_os_f" in *'|'*) _os_nocache=1 ;; esac
    if [ "$_os_nocache" = 0 ] && [ -f "$W/ou.sig.cache" ] && [ ! -L "$W/ou.sig.cache" ]; then
        if grep -Fx "ok|$_os_key" "$W/ou.sig.cache" >/dev/null 2>&1; then return 0; fi
        if grep -Fx "bad|$_os_key" "$W/ou.sig.cache" >/dev/null 2>&1; then return 1; fi
    fi
    _os_dir=$(mktemp -d "$W/ou.status.XXXXXX" 2>/dev/null) || return 1
    _os_rc=1
    _os_have=
    for _os_pref in ".adds/Veradroid-Libra2" ".adds/veradroid-libra2"; do
        # Cap zip-bomb extraction into tmpfs; validate sizes because the pipe
        # status is head's, not unzip's.
        unzip -p "$_os_f" "$_os_pref/SHA256SUMS" 2>/dev/null | head -c 1048577 > "$_os_dir/SHA256SUMS"
        _os_ssz=$(wc -c < "$_os_dir/SHA256SUMS" 2>/dev/null | tr -d ' ')
        if [ -z "$_os_ssz" ] || [ "$_os_ssz" -lt 1 ] || [ "$_os_ssz" -gt 1048576 ]; then
            continue
        fi
        _os_has_sig=0
        if unzip -l "$_os_f" 2>/dev/null |
            awk -v m="$_os_pref/SHA256SUMS.sig" '$NF == m { found=1 } END { exit !found }'; then
            _os_has_sig=1
        fi
        unzip -p "$_os_f" "$_os_pref/SHA256SUMS.sig" 2>/dev/null | head -c 513 > "$_os_dir/SHA256SUMS.sig"
        _os_gsz=$(wc -c < "$_os_dir/SHA256SUMS.sig" 2>/dev/null | tr -d ' ')
        _os_sig_ok=0
        if [ "$_os_has_sig" = 1 ]; then
            # Present (even empty/oversized): never fall back to README.
            [ -n "$_os_gsz" ] && [ "$_os_gsz" -ge 1 ] && [ "$_os_gsz" -le 512 ] && _os_sig_ok=1
        elif [ "$_os_gsz" = 0 ]; then
            # Absent SRC signature: accept the single README trailer instead.
            unzip -p "$_os_f" "README-INSTALL.txt" 2>/dev/null | head -c 65537 > "$_os_dir/README-INSTALL.txt"
            _os_rsz=$(wc -c < "$_os_dir/README-INSTALL.txt" 2>/dev/null | tr -d ' ')
            if [ -n "$_os_rsz" ] && [ "$_os_rsz" -ge 1 ] && [ "$_os_rsz" -le 65536 ]; then
                _os_rlines=$(grep -cE '^SHA256SUMS-Ed25519-Sig: [0-9a-f]{128}$' "$_os_dir/README-INSTALL.txt" 2>/dev/null)
                if [ "$_os_rlines" = 1 ]; then
                    grep -E '^SHA256SUMS-Ed25519-Sig: [0-9a-f]{128}$' "$_os_dir/README-INSTALL.txt" |
                        sed 's/^SHA256SUMS-Ed25519-Sig: //' > "$_os_dir/SHA256SUMS.sig"
                    _os_sig_ok=1
                fi
            fi
        fi
        [ "$_os_sig_ok" = 1 ] || continue
        if "$VD/bin/vdsign" verify "$VD/boot/release.pub" "$_os_dir/SHA256SUMS" "$_os_dir/SHA256SUMS.sig" >/dev/null 2>&1; then
            _os_have=1
            break
        fi
    done
    if [ "$_os_have" = 1 ]; then
        # Bind manifest.json to the signed SHA256SUMS and the filename version.
        unzip -p "$_os_f" "$_os_pref/manifest.json" 2>/dev/null | head -c 65537 > "$_os_dir/manifest.json"
        _os_msz=$(wc -c < "$_os_dir/manifest.json" 2>/dev/null | tr -d ' ')
        _os_msha=$(sha256sum "$_os_dir/manifest.json" 2>/dev/null | awk '{print $1}')
        _os_want_msha=$(LC_ALL=C awk -v want="manifest.json" '
            {
                h = substr($0, 1, 64); m = substr($0, 65, 2); n = substr($0, 67)
                if (length($0) != 66 + length(n) || h ~ /[^0-9a-fA-F]/ ||
                    (m != "  " && m != " *")) next
                if (n == want) {
                    if (found) bad = 1
                    found = 1
                    print h
                }
            }
            END { if (!found || bad) exit 1 }
        ' "$_os_dir/SHA256SUMS" 2>/dev/null) || _os_want_msha=
        _os_prod=$(grep -cE '"product"[[:space:]]*:[[:space:]]*"veradroid-kobo-libra2"' "$_os_dir/manifest.json" 2>/dev/null || true)
        _os_mver=$(sed -n 's/.*"version"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$_os_dir/manifest.json" 2>/dev/null | head -n 1)
        _os_mver=$(vd_norm_ver "$_os_mver")
        if [ -n "$_os_msz" ] && [ "$_os_msz" -ge 1 ] && [ "$_os_msz" -le 65536 ] &&
            [ -n "$_os_msha" ] && [ -n "$_os_want_msha" ] && [ "$_os_msha" = "$_os_want_msha" ] &&
            [ "$_os_prod" = 1 ] && [ -n "$_os_mver" ] && [ "$_os_mver" = "$_os_v" ]; then
            _os_rc=0
        fi
    fi
    rm -rf "$_os_dir" 2>/dev/null
    _os_cres=bad
    [ "$_os_rc" = 0 ] && _os_cres=ok
    _os_tmp=
    if [ "$_os_nocache" = 0 ]; then
        _os_tmp=$(mktemp "$W/ou.sig.cache.XXXXXX" 2>/dev/null) || _os_tmp=
    fi
    if [ -n "$_os_tmp" ]; then
        if [ -f "$W/ou.sig.cache" ] && [ ! -L "$W/ou.sig.cache" ]; then
            grep -Fv "|$_os_f|" "$W/ou.sig.cache" > "$_os_tmp" 2>/dev/null || true
        fi
        printf '%s|%s\n' "$_os_cres" "$_os_key" >> "$_os_tmp" 2>/dev/null
        chmod 644 "$_os_tmp" 2>/dev/null
        mv -f "$_os_tmp" "$W/ou.sig.cache" 2>/dev/null || rm -f "$_os_tmp"
    fi
    return "$_os_rc"
}

# Scan $VD/update/ and /sdcard/Download/ for Veradroid-Libra2-*.zip offline upgrade packages.
# Prints: "<fullpath>\t<version>\t<src>" (src = update|download) or empty if none.
offline_upd_find() {
    _best=; _bestv=; _bestsrc=
    _ou_check_all=0
    { [ -x "$VD/bin/vdsign" ] && [ -f "$VD/boot/release.pub" ] && [ ! -L "$VD/boot/release.pub" ]; } && _ou_check_all=1
    for _dir_spec in "update:$VD/update" "download:$SYS/data/media/0/Download"; do
        _src=${_dir_spec%%:*}
        _dir=${_dir_spec#*:}
        [ -d "$_dir" ] || continue
        for _f in "$_dir"/Veradroid-Libra2-*.zip "$_dir"/VeraDroid-Kobo-Libra2-*.zip "$_dir"/veradroid-kobo-libra2-*.zip; do
            [ -f "$_f" ] && [ ! -L "$_f" ] || continue
            _bn=${_f##*/}
            _v=$(printf '%s' "$_bn" | sed -n 's/^[Vv]era[Dd]roid-\([Kk]obo-\)\{0,1\}[Ll]ibra2-\([0-9][0-9.]*\(-[a-zA-Z0-9][a-zA-Z0-9._]*\)\{0,1\}\)-upgrade\.zip$/\2/p')
            [ -n "$_v" ] || _v=$(printf '%s' "$_bn" | sed -n 's/^[Vv]era[Dd]roid-\([Kk]obo-\)\{0,1\}[Ll]ibra2-\([0-9][0-9.]*\(-[a-zA-Z0-9][a-zA-Z0-9._]*\)\{0,1\}\)-full\.zip$/\2/p')
            [ -n "$_v" ] || _v=$(printf '%s' "$_bn" | sed -n 's/^[Vv]era[Dd]roid-\([Kk]obo-\)\{0,1\}[Ll]ibra2-\([0-9][0-9.]*\(-[a-zA-Z0-9][a-zA-Z0-9._]*\)\{0,1\}\)\.zip$/\2/p')
            [ -n "$_v" ] || continue
            # Download/ is untrusted (any app can write there): never show a "new version"
            # badge for an unsigned/forged zip. update/ is checked too when vdsign exists.
            if [ "$_ou_check_all" = 1 ] || [ "$_src" = download ]; then
                offline_upd_sig_ok "$_f" "$_v" || continue
            fi
            if [ -z "$_best" ] || vd_ver_gt "$_v" "$_bestv"; then
                _best=$_f; _bestv=$_v; _bestsrc=$_src
            fi
        done
    done
    [ -n "$_best" ] && printf '%s\t%s\t%s\n' "$_best" "$_bestv" "$_bestsrc"
}

status_write() {
    local status_pid ext
    { read -r status_pid _ < /proc/self/stat; } 2>/dev/null || status_pid=$$
    bat=$(kobo_battery)
    kobo_is_charging && chg=1 || chg=0
    kobo_ext_power && ext=1 || ext=0
    fl=$(kobo_light_get)
    warm=$(kobo_warmth_get)
    wifi=$(kobo_wifi_enabled)
    slp=$(sed -n 's/^SLEEP_TIMEOUT=//p' "$SYS/settings.conf" 2>/dev/null | tail -n 1)
    case "$slp" in ''|*[!0-9]*) slp=${SLEEP_TIMEOUT:-600} ;; esac
    lan=$(kobo_wifi_ip)
    sshp=$(kobo_ssh_port)
    inv=$(sed -n 's/^KFB_INVERT=//p' "$X/settings" 2>/dev/null)
    sver=$(head -1 "$VD/VERSION" 2>/dev/null | tr -d '\r')
    sver=$(vd_norm_ver "$sver")
    ou_v=; ou_f=; ou_s=; ou_new=0
    ou_hit=$(offline_upd_find || true)
    if [ -n "$ou_hit" ]; then
        _ou_p=${ou_hit%%	*}; _ou_rest=${ou_hit#*	}
        ou_v=${_ou_rest%%	*}; ou_s=${_ou_rest#*	}
        ou_f=${_ou_p##*/}
        if [ -z "$sver" ] || vd_ver_gt "$ou_v" "$sver"; then ou_new=1; fi
    fi
    _stmp=$(mktemp "$W/status.XXXXXX") || return 1
    {
        echo "battery=${bat:-0}"
        echo "charging=${chg:-0}"
        echo "extpwr=$ext"
        echo "light=${fl:-0}"
        echo "lightmax=${KOBO_BL_MAX:-100}"
        echo "warmth=${warm:-0}"
        echo "wifi=${wifi:-1}"
        echo "invert=${inv:-0}"
        echo "sleep=${slp:-600}"
        echo "lanip=$lan"
        echo "ssh=${sshp:-0}"
        lowmem && echo "lowmem=1" || echo "lowmem=0"
        echo "sysversion=${sver}"
        echo "imageclass=kobo-libra2"
        echo "instance=${VD##*/}"
        echo "autoupdate=0"
        echo "update_available="
        echo "offline_upd=${ou_v}"
        echo "offline_upd_file=${ou_f}"
        echo "offline_upd_src=${ou_s}"
        echo "offline_upd_newer=${ou_new}"
        echo "memtotal_mb=$(awk '/^MemTotal:/{print int($2/1024)}' /proc/meminfo)"
        echo "memavail_mb=$(awk '/^MemAvailable:/{a=$2} /^MemFree:/{f=$2} /^Cached:/{c=$2} END{print int((a ? a : f + c) / 1024)}' /proc/meminfo)"
        kobo_has_warmth && echo "haswarmth=1" || echo "haswarmth=0"
        echo "hassleeptime=1"
        kobo_has_light && echo "haslight=1" || echo "haslight=0"
        echo "haslightauto=0"
        type bat_status_lines >/dev/null 2>&1 && bat_status_lines
        type bt_status_lines >/dev/null 2>&1 && bt_status_lines
        type usb_mtp_running >/dev/null 2>&1 && { usb_mtp_running && echo "usbmtp=1" || echo "usbmtp=0"; }
        type usb_mtp_active >/dev/null 2>&1 && { usb_mtp_active && echo "usbconn=1" || echo "usbconn=0"; }
        ps=$(type wifi_ps_state >/dev/null 2>&1 && wifi_ps_state)
        [ -n "$ps" ] && echo "wifips=$ps"
        echo "wifipsmode=${WIFI_PS:-auto}"
        echo "model=libra2"
    } > "$_stmp" && kfb_replace_file "$_stmp" "$X/ctl/status" 0644 || rm -f "$_stmp"
}
