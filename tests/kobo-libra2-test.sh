#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Source and host-side regression checks for the Kobo Libra 2 port.
set -eu

TOP=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
T=$(mktemp -d "${TMPDIR:-/tmp}/vd-kobo-tests.XXXXXX")
trap 'rm -rf "$T"' EXIT

# Shared PASS/FAIL/SKIP counters, macOS/BusyBox stat shim, JDK/Zig discovery,
# module selection (KOBO_TEST_ONLY) and timing (KOBO_TEST_TIMING) live in the
# modular harness library. Keep this file's variables (TOP/T) set before it.
. "$TOP/tests/kobo/lib.sh"

# Reject KOBO_TEST_ONLY typos before running anything: an unknown name would
# otherwise select no tests at all and still print "ALL ... PASSED".
if [ -n "${KOBO_TEST_ONLY:-}" ]; then
    kobo_known=core
    for kobo_m in "$TOP"/tests/kobo/*-test.sh; do
        [ -f "$kobo_m" ] || continue
        kobo_mod=$(kobo_module_name "${kobo_m##*/}") || continue
        kobo_known="$kobo_known $kobo_mod"
    done
    kobo_only_rest=$KOBO_TEST_ONLY,
    while [ -n "$kobo_only_rest" ]; do
        kobo_only_tok=${kobo_only_rest%%,*}
        kobo_only_rest=${kobo_only_rest#*,}
        kobo_only_ok=0
        for kobo_valid in $kobo_known; do
            [ "$kobo_valid" = "$kobo_only_tok" ] && { kobo_only_ok=1; break; }
        done
        [ "$kobo_only_ok" = 1 ] || fail "unknown KOBO_TEST_ONLY module: $kobo_only_tok"
    done
    [ "$FAIL" -eq 0 ] || exit 1
fi

# The big in-file suite is module "core". With KOBO_TEST_ONLY set and "core"
# not listed we skip straight to the tests/kobo/*-test.sh modules below.
if kobo_test_want core; then
kobo_timing_begin

# Optional host C compiler: a real Kobo has no compiler. Probe once, silently,
# so the compile-backed fixtures can SKIP cleanly instead of leaking a shell
# "not found" diagnostic on a compiler-less device. Prefer an explicit $CC.
kobo_find_host_cc() (
    _kfhc_cand=${CC:-}
    if [ -n "$_kfhc_cand" ] && command -v "$_kfhc_cand" >/dev/null 2>&1; then
        printf '%s\n' "$_kfhc_cand"
        return 0
    fi
    for _kfhc_cand in cc gcc clang; do
        if command -v "$_kfhc_cand" >/dev/null 2>&1; then
            printf '%s\n' "$_kfhc_cand"
            return 0
        fi
    done
    return 1
)
HOST_CC=$(kobo_find_host_cc) || HOST_CC=

# 1. Shell syntax check on all Kobo host & build scripts
bad_sh=
for f in $(find "$TOP/host/kobo" "$TOP/tools/kobo" -name '*.sh' | sort); do
    sh -n "$f" 2>/dev/null || bad_sh="$bad_sh $f"
done
if [ -z "$bad_sh" ]; then ok "all Kobo shell scripts pass sh -n"
else fail "sh -n failed:$bad_sh"; fi

# 2. No active Kindle-only runtime calls in host/kobo/boot (ignore comment lines)
hits=$(grep -rnE '^[[:space:]]*[^#]*\b(lipc-get-prop|lipc-set-prop|lipc-wait-event|lipc-hash-prop|initctl|powerd_test)\b' "$TOP/host/kobo/boot" || true)
if [ -z "$hits" ]; then ok "no active Kindle lipc/initctl calls in host/kobo/boot"
else fail "unexpected Kindle calls in host/kobo/boot: $hits"; fi

# 3. No /dev/shm or /mnt/base-us active runtime paths in Kobo core scripts
hits2=$(grep -rnE '^[[:space:]]*[^#]*(/dev/shm/|/mnt/base-us/)' \
        "$TOP/host/kobo/boot/veradroid.sh" \
        "$TOP/host/kobo/boot/stop.sh" \
        "$TOP/host/kobo/boot/action.sh" \
        "$TOP/host/kobo/boot/ashell.sh" \
        "$TOP/host/kobo/boot/lib/common.sh" \
        "$TOP/host/kobo/boot/lib/kobo.sh" \
        "$TOP/host/kobo/boot/lib/kmod.sh" \
        "$TOP/host/kobo/boot/lib/framework.sh" \
        "$TOP/host/kobo/boot/lib/container.sh" \
        "$TOP/host/kobo/boot/lib/input.sh" \
        "$TOP/host/kobo/boot/lib/network.sh" \
        "$TOP/host/kobo/boot/lib/memory.sh" \
        "$TOP/host/kobo/boot/lib/settings.sh" \
        "$TOP/host/kobo/boot/lib/status.sh" \
        "$TOP/host/kobo/boot/lib/sleep.sh" \
        "$TOP/host/kobo/boot/lib/cmd.sh" || true)
if [ -z "$hits2" ]; then ok "no /dev/shm or /mnt/base-us paths in Kobo core scripts"
else fail "unexpected Kindle paths in Kobo core scripts: $hits2"; fi

# 4. C source adaptations present
grep -q 'FBINK_FOR_KOBO' "$TOP/display/legacy/epd.c" && ok "epd.c has FBINK_FOR_KOBO support" || fail "epd.c missing FBINK_FOR_KOBO"
grep -q 'kobo_wipe_y8' "$TOP/display/legacy/epd.c" && ok "epd.c has Kobo strip-wipe page-turn animation" || fail "epd.c missing kobo_wipe_y8"
grep -q 'SCROLLDU' "$TOP/display/legacy/epd.c" \
    && grep -q 'gray_share' "$TOP/display/legacy/epd.c" \
    && grep -q 'smooth_apply' "$TOP/host/kobo/boot/lib/settings.sh" \
    && grep -q -- '--reagl-min' "$TOP/host/kobo/boot/lib/container.sh" \
    && ok "display refresh modes (smooth_apply/PACE/CLEAN/REAGL/SCROLLDU/IMG) wired end-to-end" \
    || fail "missing display refresh mode wiring"
grep -q -- '--swap-xy' "$TOP/input/legacy/vinput.c" && ok "vinput.c has --swap-xy support" || fail "vinput.c missing --swap-xy"
grep -q -- '--keydev' "$TOP/input/legacy/vinput.c" && ok "vinput.c has --keydev support" || fail "vinput.c missing --keydev"
grep -q 'input_event_sec' "$TOP/input/legacy/vinput.c" && ok "vinput.c handles musl 64-bit time_t input_event_sec" || fail "vinput.c missing input_event_sec"
grep -q 'sl\[cur_slot\].tid != e->value' "$TOP/input/legacy/vinput.c" \
    && grep -q 'G_EDGE_THIRDS' "$TOP/input/legacy/vinput.c" \
    && grep -q 'G_EDGE_THIRDS' "$TOP/host/kobo/boot/lib/settings.sh" \
    && grep -q 'appopt' "$TOP/host/kobo/boot/action.sh" \
    && grep -qE '^[[:space:]]*eb\)' "$TOP/host/kobo/boot/action.sh" \
    && ok "vinput.c + Kobo host handle Elan repeated tracking-id and bottom-edge thirds" \
    || fail "missing Elan repeated tracking-id fix or G_EDGE_THIRDS wiring"
grep -q 'MSC_RAW_PORTRAIT_DOWN' "$TOP/input/legacy/vinput.c" \
    && grep -q 'G_AUTO_ROTATE' "$TOP/input/legacy/vinput.c" \
    && grep -q 'KFB_AUTO_ROTATE' "$TOP/host/kobo/boot/lib/settings.sh" \
    && grep -q 'PAGE_KEYS_SWAP' "$TOP/host/kobo/boot/lib/settings.sh" \
    && grep -qE '^[[:space:]]*autorot\)' "$TOP/host/kobo/boot/lib/cmd.sh" \
    && grep -q 'KFB_AUTO_ROTATE' "$TOP/android/packages/VeraHome/src/com/veradroid/home/BlocksSettings.java" \
    && grep -q 'PAGE_KEYS_SWAP' "$TOP/android/packages/VeraHome/src/com/veradroid/home/BlocksSettings.java" \
    && grep -q 'KEY_NEXT_LONG' "$TOP/input/legacy/vinput.c" \
    && grep -q 'KEY_PREV_LONG' "$TOP/host/kobo/boot/lib/settings.sh" \
    && grep -q 'KEY_NEXT_LONG' "$TOP/android/packages/VeraHome/src/com/veradroid/home/BlocksSettings.java" \
    && grep -qE '^[[:space:]]*keylong\)' "$TOP/host/kobo/boot/action.sh" \
    && ok "gyro auto-rotate (with page-key follow), page-key swap & customizable long-press wired end-to-end" \
    || fail "missing gyro auto-rotate or page-key swap wiring"

# 5. Kobo Libra 2 model profile, slimming/memory optimizations & launcher files
[ -f "$TOP/host/kobo/models/libra2.conf" ] \
    && grep -q 'TOUCH_SWAP_XY=1' "$TOP/host/kobo/models/libra2.conf" \
    && grep -q 'KFB_DIM=off' "$TOP/host/kobo/models/libra2.conf" \
    && grep -q 'KFB_HZ=20' "$TOP/host/kobo/models/libra2.conf" \
    && grep -q 'PROC_LIMIT=2' "$TOP/host/kobo/models/libra2.conf" \
    && ok "libra2.conf model & memory profile present" || fail "libra2.conf invalid"
grep -qF 'LD_PRELOAD=/system/lib/libkobo_madvise.so:/system/lib/libvdshim.so' "$TOP/host/kobo/boot/lib/afterboot.sh" \
    && grep -qF 'LD_PRELOAD=/system/lib/libkobo_madvise.so:/system/lib/libvdshim.so' "$TOP/host/kobo/boot/ashell.sh" \
    && grep -qF 'LD_PRELOAD=/system/lib/libkobo_madvise.so:/system/lib/libvdshim.so' "$TOP/host/kobo/boot/lib/bootwatch.sh" \
    && ! grep -qF 'LD_PRELOAD=/system/lib/libvdshim.so:/system/lib/libkobo_madvise.so' "$TOP/host/kobo/boot/lib/afterboot.sh" \
    && ok "adb_sh/ashell.sh/bootwatch.sh put libkobo_madvise.so before libvdshim.so in LD_PRELOAD" \
    || fail "wrong LD_PRELOAD order in adb_sh/ashell.sh/bootwatch.sh"
grep -q 'state/kobo-screen.raw' "$TOP/host/kobo/boot/lib/framework.sh" \
    && ok "framework.sh stores kobo-screen.raw on disk" || fail "framework.sh still uses tmpfs for screen backup"
check_koreader() {
    plugin=$TOP/host/kobo/koplugin/$1.koplugin
    grep -Eq "^[[:space:]]*name[[:space:]]*=[[:space:]]*\"$1\"[[:space:]]*,?[[:space:]]*$" "$plugin/_meta.lua" &&
        grep -Fxq "local VD = \"/mnt/onboard/.adds/$2\"" "$plugin/main.lua" &&
        grep -Fxq 'local BOOT = VD .. "/boot/veradroid.sh"' "$plugin/main.lua" &&
        grep -Fxq 'local LAUNCH = VD .. "/launch.sh"' "$plugin/main.lua" &&
        grep -Fq 'local launch = fileExists(LAUNCH) and LAUNCH or BOOT' "$plugin/main.lua" &&
        grep -Fq 'os.execute("setsid /bin/sh " .. launch .. " home </dev/null >/dev/null 2>&1 &")' "$plugin/main.lua"
}
check_koreader Veradroid-Libra2 Veradroid-Libra2 &&
    ok "KOReader release entry targets the installed instance" || fail "KOReader release entry missing or incorrect"
check_koreader veradroid_libra2_dev veradroid-libra2-dev &&
    ok "KOReader development entry targets the development instance" || fail "KOReader development entry missing or incorrect"

# 6. UI Kobo rebranding checks (no user-facing Kindle strings in host/kobo or VeraHome)
kh_host=$(grep -rn 'Kindle' "$TOP/host/kobo/boot" | grep -vE 'KindleLibrary|KindleFonts|appprofiles\.conf|:[0-9]+:[[:space:]]*#' || true)
if [ -z "$kh_host" ]; then ok "zero user-facing Kindle strings in host/kobo/boot"
else fail "user-facing Kindle strings in host/kobo/boot: $kh_host"; fi

kh_assets=$(grep -rIn 'Kindle' "$TOP/android/packages/VeraHome/assets" \
    | grep -vE 'KindleLibrary|KindleFonts|isKindleRoot' || true)
if ! command -v python3 >/dev/null 2>&1; then
    if [ -n "$kh_assets" ]; then
        fail "user-facing Kindle strings in VeraHome assets: $kh_assets"
    else
        skip "VeraHome Java branding scan skipped (python3 unavailable)"
    fi
elif python3 - "$TOP/android/packages/VeraHome/src" > "$T/kindle-java" <<'PY'
import re
import sys
from pathlib import Path

# Consume Java comments and quoted values as whole tokens. A URL inside a string
# stays a string, and a comment beside executable code cannot trigger a match.
tokens = re.compile(r"""//[^\n]*|/\*.*?\*/|"(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'""", re.S)
brand = re.compile(r"Kindle(?!Library|Fonts)")
for path in sorted(Path(sys.argv[1]).rglob("*.java")):
    source = path.read_text(encoding="utf-8")
    for token in tokens.finditer(source):
        literal = token.group()
        if literal.startswith('"') and brand.search(literal.replace("isKindleRoot", "")):
            line = source.count("\n", 0, token.start()) + 1
            print(f"{path}:{line}: {literal}")
PY
then
    kh_java=$(cat "$T/kindle-java")
    if [ -z "$kh_java$kh_assets" ]; then ok "zero user-facing Kindle strings in VeraHome APK/web UI"
    else fail "user-facing Kindle strings in VeraHome:
$kh_java
$kh_assets"; fi
else
    fail "could not scan VeraHome Java branding"
fi

grep -q 'static boolean isKobo()' "$TOP/android/packages/VeraHome/src/com/veradroid/home/HostLink.java" \
    && ok "VeraHome HostLink.isKobo() present" || fail "HostLink.isKobo() missing"

# 7. Settings/commands wiring checks (saver, lock, storage, webadmin, wifiscan, SYSTEM_FONT)
for mod in saver lock storage webadmin progress; do
    grep -q "\b$mod\b" "$TOP/host/kobo/boot/veradroid.sh" \
        || fail "veradroid.sh missing module $mod"
done
for verb in wifiscan storage wa saver; do
    grep -qE "^[[:space:]]*$verb\)" "$TOP/host/kobo/boot/lib/cmd.sh" \
        || fail "cmd.sh missing command $verb"
done
grep -q 'SYSTEM_FONT=' "$TOP/host/kobo/boot/lib/settings.sh" \
    && grep -q 'time_format_apply' "$TOP/host/kobo/boot/lib/settings.sh" \
    && grep -q 'epd_send_smooth()' "$TOP/host/kobo/boot/lib/settings.sh" \
    && grep -q 'kobo_wifi_set()' "$TOP/host/kobo/boot/lib/kobo.sh" \
    && grep -q 'kobo_wifi_set' "$TOP/host/kobo/boot/lib/cmd.sh" \
    && ok "Kobo host settings & commands fully wired (saver/lock/storage/webadmin/wifiscan/wifi-toggle/appprof/font/time)" \
    || fail "settings.sh/kobo.sh/cmd.sh missing required wiring"

# 8. WeRead runtime optimizations (zero-FUSE sdcard, ART heap, cpufreq, readahead, per-app EPD)
[ -f "$TOP/host/kobo/src/kobo-sdcard.c" ] \
    && grep -q 'MS_BIND' "$TOP/host/kobo/src/kobo-sdcard.c" \
    && grep -q 'kobo-sdcard' "$TOP/host/kobo/boot/lib/container.sh" \
    && grep -q '/dev/fuse' "$TOP/host/kobo/boot/lib/container.sh" \
    && ok "kobo-sdcard zero-FUSE vold helper present and bind-mounted over /system/bin/sdcard" \
    || fail "kobo-sdcard missing or not wired in container.sh"
check_heap_profile() (
    . "$TOP/host/kobo/models/libra2.conf"
    . "$TOP/host/kobo/boot/lib/memory.sh"
    R="$T/rootfs"
    mkdir -p "$R/system" || exit 1
    : > "$R/system/build.prop"
    t() { :; }
    heap_fix
    grep -Fxq "dalvik.vm.heapminfree=$HEAP_MINFREE" "$R/system/build.prop" &&
        grep -Fxq "dalvik.vm.heapmaxfree=$HEAP_MAXFREE" "$R/system/build.prop" &&
        grep -Fxq "dalvik.vm.heaptargetutilization=$HEAP_TARGET_UTIL" "$R/system/build.prop" &&
        grep -Fxq "dalvik.vm.gctype=$DALVIK_GCTYPE" "$R/system/build.prop" &&
        [ "$SQUEEZE_MB" -eq 0 ] &&
        [ "$WEREAD_GCTYPE" = CMS ] &&
        grep -Fq "\"dalvik.vm.heapminfree\")) setting = seg ? \"4m\" : \"$WEREAD_HEAP_MINFREE\";" "$TOP/tools/kobo/libkobo_madvise.c" &&
        grep -Fq "\"dalvik.vm.heapmaxfree\")) setting = seg ? \"8m\" : \"$WEREAD_HEAP_MAXFREE\";" "$TOP/tools/kobo/libkobo_madvise.c" &&
        grep -Fq '"dalvik.vm.backgroundgctype")) setting = "CMS";' "$TOP/tools/kobo/libkobo_madvise.c" &&
        grep -Fq '"dalvik.vm.heapstartsize")) setting = seg ? "8m" : "16m";' "$TOP/tools/kobo/libkobo_madvise.c" &&
        grep -q 'configure_weread_art_heap' "$TOP/tools/kobo/libkobo_madvise.c" &&
        grep -q 'PAGE_QUIET_MS' "$TOP/tools/kobo/weread-opt/KoboWeReadOpt.java"
)
check_heap_profile && ok "Kobo ART settings applied; WeRead heap profile matches its native property overrides" ||
    fail "Kobo ART settings or WeRead heap profile diverged"
grep -q 'cpufreq.interactive.state' "$TOP/host/kobo/boot/lib/memory.sh" \
    && grep -q 'io_is_busy' "$TOP/host/kobo/boot/lib/memory.sh" \
    && ok "interactive governor tuning saved/restored" || fail "interactive governor tuning missing"
grep -q '^LOOP_READAHEAD_KB=' "$TOP/host/kobo/models/libra2.conf" \
    && grep -q 'LOOP_READAHEAD_KB' "$TOP/host/kobo/boot/lib/memory.sh" \
    && ok "per-device readahead (eMMC / loop) wired" || fail "LOOP_READAHEAD_KB missing"
grep -qE '^com\.tencent\.weread\.eink .*KFB_SETTLE=30' "$TOP/host/kobo/boot/appprofiles.conf" \
    && awk '/^settings_load\(\)/,/^}/' "$TOP/host/kobo/boot/lib/settings.sh" | awk '/smooth_apply/{if(!s)s=NR} /settings\.app/{if(!a)a=NR} END{exit !(s && a && s<a)}' \
    && ok "WeRead EPD profile + smooth_apply runs before per-app overrides" \
    || fail "WeRead EPD profile or settings_load ordering wrong"
grep -q 'ethernet-service-wifi.jar' "$TOP/host/kobo/boot/lib/container.sh" \
    && grep -q 'rtl8723ds' "$TOP/host/kobo/boot/lib/network.sh" \
    && grep -q 'rmem_max' "$TOP/host/kobo/boot/lib/network.sh" \
    && [ -f "$TOP/tools/kobo/patch-ethernet-wifi.py" ] \
    && ok "Wi-Fi transport reporting (ethernet-service-wifi.jar) + RTL8723DS LPS disable + TCP rmem_max wired" \
    || fail "missing ethernet-service-wifi.jar or RTL8723DS LPS / rmem_max tuning"
grep -q 'SSL_write' "$TOP/tools/kobo/libkobo_madvise.c" \
    && grep -q 'KVAppUpdate' "$TOP/host/kobo/boot/lib/container.sh" \
    && ok "WeRead update popup & APK auto-download suppressed without modifying WeRead APK" \
    || fail "missing WeRead update popup suppression in libkobo_madvise.c/container.sh"
grep -q 'kobo_deep_suspend' "$TOP/host/kobo/boot/lib/sleep.sh" \
    && grep -q 'state-extended' "$TOP/host/kobo/boot/lib/sleep.sh" \
    && grep -q 'rx_bytes' "$TOP/host/kobo/boot/lib/network.sh" \
    && grep -q '^CACHE_DEDUP_S=30' "$TOP/host/kobo/models/libra2.conf" \
    && grep -q 'kobo_wake_irq_sum' "$TOP/host/kobo/boot/lib/sleep.sh" \
    && grep -q 'sleep_timeout_get' "$TOP/host/kobo/boot/lib/sleep.sh" \
    && grep -q 'KEY_F1' "$TOP/input/legacy/vinput.c" \
    && grep -q 'fl.dimmed' "$TOP/host/kobo/boot/lib/sleep.sh" \
    && grep -Eq 'alive[[:space:]]+"?\$W/sleep\.pid"?[[:space:]]*\|\|.*sleep_watch[[:space:]]*&' "$TOP/host/kobo/boot/lib/watchdog.sh" \
    && grep -q 's/\^SLEEP_TIMEOUT=//p' "$TOP/host/kobo/boot/lib/status.sh" \
    && ! grep -q 'kobo_is_charging && continue' "$TOP/host/kobo/boot/lib/sleep.sh" \
    && ok "Power optimization wired (deep mem suspend + spurious RTC wakeup filter + charging auto-sleep + dynamic SLEEP_TIMEOUT + Hall cover + fl.dimmed)" \
    || fail "missing power optimization hooks in sleep.sh/network.sh/libra2.conf"
check_sleep_timeout() (
    W="$T/sleep-run"
    SYS="$T/sleep-system"
    mkdir -p "$W" "$SYS" || exit 1
    unset _ST_CACHED
    SLEEP_TIMEOUT=600
    . "$TOP/host/kobo/boot/lib/sleep.sh"
    printf '%s\n' SLEEP_TIMEOUT=300 > "$SYS/settings.conf"
    sleep_timeout_get > "$W/result"
    [ "$(cat "$W/result")" = 300 ] || exit 1
    # settings_conf_set replaces the file atomically: same second, same size, NEW inode.
    # A plain -nt check (1 s vfat mtime) would keep the cached 300 here.
    printf '%s\n' SLEEP_TIMEOUT=900 > "$SYS/settings.conf.tmp"
    mv -f "$SYS/settings.conf.tmp" "$SYS/settings.conf"
    sleep_timeout_get > "$W/result"
    [ "$(cat "$W/result")" = 900 ]
)
check_sleep_timeout && ok "Sleep timeout reloads when settings change" || fail "Sleep timeout did not reload"
grep -q 'SetFontCacheLimit' "$TOP/tools/kobo/libkobo_madvise.c" \
    && grep -q 'WRWebViewPool' "$TOP/tools/kobo/libkobo_madvise.c" \
    && grep -q 'tune_weread_threads' "$TOP/tools/kobo/libkobo_madvise.c" \
    && grep -q 'neon_blit_mask' "$TOP/tools/kobo/libkobo_madvise.c" \
    && grep -q 'deadline' "$TOP/host/kobo/boot/lib/memory.sh" \
    && grep -q 'journal_mode=wal' "$TOP/host/kobo/boot/lib/container.sh" \
    && grep -q 'boot-nodebug' "$TOP/host/kobo/boot/lib/container.sh" \
    && [ -f "$TOP/tools/kobo/compile-boot-nodebug.sh" ] \
    && grep -q 'kobo-fonts' "$TOP/host/kobo/boot/lib/container.sh" \
    && ok "Koboweread native optimizations wired (Skia blitters, glyph cache, SQLite WAL, mapped fonts, WebView defer, pool priority, deadline IO, boot-nodebug)" \
    || fail "missing Koboweread native WeRead optimizations"

# Compile the production policy and both wrappers against fake descriptor paths
# and a fake syscall, so the regression test also runs outside Android.
check_weread_sync() {
    cat > "$T/weread-sync.c" <<'C'
#include <stdio.h>
#include <string.h>

static int weread;
static const char *fd_path;

static int is_weread_proc(void) { return weread; }
static int str_starts(const char *s, const char *prefix)
{
    return strncmp(s, prefix, strlen(prefix)) == 0;
}
static long readlink(const char *link, char *out, size_t size)
{
    if (strcmp(link, "/proc/self/fd/7") != 0) return -1;
    size_t n = strlen(fd_path);
    if (n > size) return -1;
    memcpy(out, fd_path, n);
    return (long)n;
}
static long syscall(long nr, int fd)
{
    (void)nr;
    (void)fd;
    return -1;
}
#define fsync test_fsync
#define fdatasync test_fdatasync
C
    awk '/^static int (str_eq|str_has|skip_weread_log_sync)\(/ || /^int (fsync|fdatasync)\(/ { copy = 1 }
         copy { print; if ($0 == "}") copy = 0 }' \
        "$TOP/tools/kobo/libkobo_madvise.c" >> "$T/weread-sync.c" || return 1
    cat >> "$T/weread-sync.c" <<'C'

int main(void)
{
    const struct { int app; const char *path; int expected; } cases[] = {
        { 1, "/data/weread/logs/wr-book.log", 0 },
        { 1, "/data/weread/logs/wr-book.log (deleted)", 0 },
        { 1, "/data/weread/logs/wr-book.db-wal", -1 },
        { 1, "/data/weread/logs/wr-book.db-wal (deleted)", -1 },
        { 1, "/data/weread/logs/wr-book.log.db-shm", -1 },
        { 1, "/data/weread/logs/wr-book.log.db-journal", -1 },
        { 1, "/data/weread/logs/wr-book.log.db", -1 },
        { 1, "/data/weread/logs/wr-book.db3", -1 },
        { 1, "/data/weread/logs/wr-book.sqlite", -1 },
        { 1, "/data/weread/databases/WRBook (deleted)", -1 },
        { 1, "/data/weread/databases/WRBook", -1 },
        { 1, "/dev/null", 0 },
        { 0, "/data/other/logs/wr-book.log", -1 },
        { 0, "/dev/null", -1 },
    };
    for (size_t i = 0; i < sizeof(cases) / sizeof(cases[0]); i++) {
        weread = cases[i].app;
        fd_path = cases[i].path;
        if (test_fsync(7) != cases[i].expected ||
            test_fdatasync(7) != cases[i].expected) {
            fprintf(stderr, "unexpected sync policy for %s\n", fd_path);
            return 1;
        }
    }
    return 0;
}
C
    "$HOST_CC" -std=c99 -Werror=implicit-function-declaration "$T/weread-sync.c" -o "$T/weread-sync" &&
        "$T/weread-sync"
}
if [ -n "$HOST_CC" ]; then
    check_weread_sync && ok "WeRead log sync opt-out handles (deleted) names while preserving SQLite WAL/SHM/journal/db/db3/sqlite sync" ||
        fail "unexpected WeRead fsync/fdatasync behavior"
else
    skip "WeRead log sync opt-out skipped (host C compiler not available)"
fi

# bgtrim must never send am send-trim-memory COMPLETE to WeRead (main or :seg):
# KoboWeReadOpt.MemoryTrim owns its gentler CMS/Glide trimming.
awk '/^_bgtrim_package\(\) \{/,/^\}/' "$TOP/host/kobo/boot/lib/bgnice.sh" > "$T/l3a-bgtrim.sh"
if . "$T/l3a-bgtrim.sh" \
    && ! _bgtrim_package com.tencent.weread.eink \
    && ! _bgtrim_package 'com.tencent.weread.eink:seg' \
    && ! _bgtrim_package com.veradroid.home \
    && ! _bgtrim_package com.android.systemui \
    && _bgtrim_package com.example.reader; then
    ok "bgtrim excludes WeRead main/:seg from COMPLETE trims (own MemoryTrim policy)"
else
    fail "bgtrim would COMPLETE-trim WeRead or rejects a normal third-party package"
fi

# Compile the pure redirect policy: only exact WeRead log paths and plain
# O_WRONLY opens may be redirected to /dev/null; SQLite/LevelDB never are.
check_weread_log_redirect() {
    {
        printf '%s\n' '#include <stdio.h>' ''
        sed -n '/^#define ARM_NR_OPENAT/,/^#define ARM_O_TMPFILE/p' \
            "$TOP/tools/kobo/libkobo_madvise.c" || exit 1
        echo
        for fn in kobo_span_eq kobo_span_len kobo_log_leaf_ok kobo_after_prefix \
                  is_weread_blocked_log_path is_weread_log_redirect_flags; do
            awk -v fn="$fn" '$0 ~ "^static .*" fn "\\(" { copy = 1 }
                 copy { print; if (copy && $0 == "}") exit }' \
                "$TOP/tools/kobo/libkobo_madvise.c" || exit 1
        done
        cat <<'C'
#define TEST_O_EXCL     0200
#define TEST_O_NOFOLLOW 0100000

int main(void)
{
    static const char *const blocked[] = {
        "/data/data/com.tencent.weread.eink/files/log/wr.log",
        "/data/data/com.tencent.weread.eink/files/log/wr.log.1",
        "/data/data/com.tencent.weread.eink/files/log/wr-20260101.log",
        "/data/user/0/com.tencent.weread.eink/files/log/wr.log",
        "/data/user/0/com.tencent.weread.eink/files/log/wr-book.log",
        "/data/data/com.tencent.weread.eink/files/BusReport/wr-BusReport.log",
        "/data/data/com.tencent.weread.eink/files/BusReport/wr-BusReport.log.2",
        "/data/data/com.tencent.weread.eink/app_bugly/sys_log_123.txt",
        "/data/user/0/com.tencent.weread.eink/app_bugly/sys_log_x.txt",
    };
    static const char *const allowed[] = {
        "/data/data/com.tencent.weread.eink/databases/WRBook/000001.log",
        "/data/data/com.tencent.weread.eink/files/log/wr.log.db-wal",
        "/data/data/com.tencent.weread.eink/files/log/wr.log.db-shm",
        "/data/data/com.tencent.weread.eink/files/log/wr.log.db-journal",
        "/data/data/com.tencent.weread.eink/files/log/wr.log.foo.db",
        "/data/data/com.tencent.weread.eink/files/log/wr.log...",
        "/data/data/com.tencent.weread.eink/files/log/wr.log.a/b",
        "/data/data/com.tencent.weread.eink/files/log/wr.log.",
        "/data/data/com.tencent.weread.eink/files/log/wr-.log",
        "/data/data/com.tencent.weread.eink/app_bugly/sys_log_.txt",
        "/data/data/com.tencent.weread.eink/app_bugly/sys_log_1.db.txt",
        "/data/data/com.tencent.weread.eink/app_bugly/sys_log_a...txt",
        "/data/data/com.tencent.weread.eink/app_bugly/sys_log_a.b/c.txt",
        "/data/data/com.tencent.weread.eink/files/BusReport/wr-BusReport.log.",
        "/data/data/com.tencent.weread.eink.evil/files/log/wr.log",
        "/data/user/1/com.tencent.weread.eink/files/log/wr.log",
        "/data/local/tmp/files/log/wr.log",
        "/data/data/com.tencent.weread.eink/files/log/WR.LOG",
        "/data/data/com.tencent.weread.eink/files/log/wr.logx",
        "",
    };
    static const int redirect_yes[] = {
        ARM_O_WRONLY,
        ARM_O_WRONLY | ARM_O_CREAT | ARM_O_TRUNC,
        ARM_O_WRONLY | ARM_O_APPEND | ARM_O_CLOEXEC | ARM_O_LARGEFILE | ARM_O_NONBLOCK,
        ARM_O_WRONLY | ARM_O_CREAT | ARM_O_TRUNC | ARM_O_APPEND | ARM_O_CLOEXEC,
    };
    static const int redirect_no[] = {
        0,                                          /* O_RDONLY */
        2,                                          /* O_RDWR */
        ARM_O_WRONLY | TEST_O_EXCL,
        ARM_O_WRONLY | TEST_O_NOFOLLOW,
        ARM_O_WRONLY | ARM_O_DIRECTORY,
        ARM_O_WRONLY | ARM_O_TMPFILE,
        2 | ARM_O_CREAT,
        ARM_O_WRONLY | 04000000,
        -1,
    };
    for (unsigned i = 0; i < sizeof(blocked) / sizeof(*blocked); i++)
        if (!is_weread_blocked_log_path(blocked[i])) {
            fprintf(stderr, "expected redirect, rejected: %s\n", blocked[i]);
            return 1;
        }
    for (unsigned i = 0; i < sizeof(allowed) / sizeof(*allowed); i++)
        if (is_weread_blocked_log_path(allowed[i])) {
            fprintf(stderr, "expected pass-through, matched: %s\n", allowed[i]);
            return 2;
        }
    for (unsigned i = 0; i < sizeof(redirect_yes) / sizeof(*redirect_yes); i++)
        if (!is_weread_log_redirect_flags(redirect_yes[i])) {
            fprintf(stderr, "expected redirect flags: 0%o\n", redirect_yes[i]);
            return 3;
        }
    for (unsigned i = 0; i < sizeof(redirect_no) / sizeof(*redirect_no); i++)
        if (is_weread_log_redirect_flags(redirect_no[i])) {
            fprintf(stderr, "expected pass-through flags: 0%o\n", redirect_no[i]);
            return 4;
        }
    return 0;
}
C
    } > "$T/weread-redirect.c" || return 1
    "$HOST_CC" -std=c99 -Wall -Wextra -Werror "$T/weread-redirect.c" \
        -o "$T/weread-redirect" && "$T/weread-redirect"
}
if [ -n "$HOST_CC" ]; then
    check_weread_log_redirect && ok "WeRead log redirect policy: exact log paths/O_WRONLY only; SQLite/sidecars/flags pass through" ||
        fail "WeRead log redirect path or flag policy is wrong"
else
    skip "WeRead log redirect policy skipped (host C compiler not available)"
fi

# init.kindle.rc migration must put libkobo_madvise.so first, be idempotent, and
# never write through a symlinked /system/lib. Exercise the real container_start
# block against a fake root instead of copying the sed logic into the test.
check_libkobo_preload_migration() (
    set +eu
    CT=$TOP/host/kobo/boot/lib/container.sh
    D=$T/preload-migrate; rm -rf "$D"
    mkdir -p "$D/vd/bin" "$D/r/system/lib" "$D/outside" || exit 1
    VD=$D/vd; R=$D/r
    t() { printf '%s\n' "$*" >> "$D/t.log"; }
    # The real block uses BusyBox `sed -i` (no backup suffix); BSD sed on a
    # developer Mac requires an extension argument, so emulate the device form.
    sed() {
        if [ "$1" = "-i" ]; then
            _s=$2; shift 2
            for _f in "$@"; do
                command sed "$_s" "$_f" > "$_f.tmp.$$" && mv -f "$_f.tmp.$$" "$_f" || return 1
            done
            return 0
        fi
        command sed "$@"
    }
    grep -qF '[ ! -L "$R/system" ]' "$CT" || exit 1
    grep -qF '[ ! -L "$R/system/lib" ]' "$CT" || exit 1
    grep -qF 'unsafe libkobo_madvise.so destination' "$CT" || exit 1
    grep -qF 'libkobo_madvise.so install failed' "$CT" || exit 1
    grep -qF 'init.kindle.rc LD_PRELOAD line not recognized' "$CT" || exit 1
    grep -qF 'mktemp "$R/system/lib/.libkobo_madvise.XXXXXX"' "$CT" || exit 1
    grep -qF 'if [ -f "$R/system/lib/libkobo_madvise.so" ] && [ -w "$R/init.kindle.rc" ]' "$CT" || exit 1
    grep -qF 'export LD_PRELOAD=/system/lib/libkobo_madvise.so:/system/lib/libvdshim.so' "$CT" || exit 1
    for _s in ashell.sh lib/afterboot.sh lib/bootwatch.sh; do
        grep -qF 'LD_PRELOAD=/system/lib/libkobo_madvise.so:/system/lib/libvdshim.so' \
            "$TOP/host/kobo/boot/$_s" || exit 1
        ! grep -qF 'LD_PRELOAD=/system/lib/libvdshim.so:/system/lib/libkobo_madvise.so' \
            "$TOP/host/kobo/boot/$_s" || exit 1
    done
    printf 'madvise-shim\n' > "$VD/bin/libkobo_madvise.so" || exit 1
    block=$(awk '
        /^    # Install Bionic madvise shim and wire into init.kindle.rc LD_PRELOAD ahead of/ { f = 1 }
        f && /^    # Install Kobo BlueALSA primary Audio HAL/ { exit }
        f { print }
    ' "$CT")
    [ -n "$block" ] || exit 1
    # (a) fresh install: single-lib line gains the shim in front, no temp left.
    printf 'export PATH /system/bin\nexport LD_PRELOAD /system/lib/libvdshim.so\n' > "$R/init.kindle.rc" || exit 1
    eval "$block" || exit 1
    grep -qx 'export PATH /system/bin' "$R/init.kindle.rc" || exit 1
    grep -qx 'export LD_PRELOAD /system/lib/libkobo_madvise.so:/system/lib/libvdshim.so' "$R/init.kindle.rc" || exit 1
    cmp -s "$VD/bin/libkobo_madvise.so" "$R/system/lib/libkobo_madvise.so" || exit 1
    for _tmp in "$R/system/lib"/.libkobo_madvise.*; do
        [ -e "$_tmp" ] && exit 1
    done
    # (b) live Kobo form: 4-space indented single-lib line keeps its indentation.
    printf '    export PATH /system/bin\n    export LD_PRELOAD /system/lib/libvdshim.so\n' > "$R/init.kindle.rc" || exit 1
    eval "$block" || exit 1
    grep -qx '    export LD_PRELOAD /system/lib/libkobo_madvise.so:/system/lib/libvdshim.so' "$R/init.kindle.rc" || exit 1
    # (c) 4-space indented legacy two-lib order is reordered, indentation kept.
    printf '    export LD_PRELOAD /system/lib/libvdshim.so:/system/lib/libkobo_madvise.so\n' > "$R/init.kindle.rc" || exit 1
    eval "$block" || exit 1
    grep -qx '    export LD_PRELOAD /system/lib/libkobo_madvise.so:/system/lib/libvdshim.so' "$R/init.kindle.rc" || exit 1
    ! grep -q 'libvdshim.so:/system/lib/libkobo_madvise.so' "$R/init.kindle.rc" || exit 1
    # (d) trailing space + CR and indented legacy form are normalized cleanly.
    printf '    export LD_PRELOAD /system/lib/libvdshim.so:/system/lib/libkobo_madvise.so \r\n' > "$R/init.kindle.rc" || exit 1
    eval "$block" || exit 1
    grep -qx '    export LD_PRELOAD /system/lib/libkobo_madvise.so:/system/lib/libvdshim.so' "$R/init.kindle.rc" || exit 1
    if grep -q "$(printf '\r')" "$R/init.kindle.rc"; then exit 1; fi
    # (e) second boot is a no-op (idempotent), including the indented form.
    _before=$(cat "$R/init.kindle.rc")
    eval "$block" || exit 1
    [ "$(cat "$R/init.kindle.rc")" = "$_before" ] || exit 1
    # (f) unrecognized LD_PRELOAD forms are logged and left untouched.
    printf 'export LD_PRELOAD /system/lib/libvdshim.so:/system/lib/libother.so\n' > "$R/init.kindle.rc" || exit 1
    : > "$D/t.log"
    eval "$block" || exit 1
    grep -q 'init.kindle.rc LD_PRELOAD line not recognized' "$D/t.log" || exit 1
    grep -qx 'export LD_PRELOAD /system/lib/libvdshim.so:/system/lib/libother.so' "$R/init.kindle.rc" || exit 1
    # (g) destination symlink is refused: never follow it, never migrate.
    rm -f "$R/system/lib/libkobo_madvise.so"
    printf 'outside\n' > "$D/outside/victim" || exit 1
    ln -s "$D/outside/victim" "$R/system/lib/libkobo_madvise.so" || exit 1
    printf 'export LD_PRELOAD /system/lib/libvdshim.so\n' > "$R/init.kindle.rc" || exit 1
    : > "$D/t.log"
    eval "$block" || exit 1
    grep -qx 'outside' "$D/outside/victim" || exit 1
    grep -qx 'export LD_PRELOAD /system/lib/libvdshim.so' "$R/init.kindle.rc" || exit 1
    grep -q 'unsafe libkobo_madvise.so destination' "$D/t.log" || exit 1
    # (h) destination directory is refused too.
    rm -f "$R/system/lib/libkobo_madvise.so"
    mkdir "$R/system/lib/libkobo_madvise.so" || exit 1
    : > "$D/t.log"
    eval "$block" || exit 1
    [ -d "$R/system/lib/libkobo_madvise.so" ] || exit 1
    grep -qx 'export LD_PRELOAD /system/lib/libvdshim.so' "$R/init.kindle.rc" || exit 1
    grep -q 'unsafe libkobo_madvise.so destination' "$D/t.log" || exit 1
    # (i) symlinked /system/lib is never followed, even when the shim is missing there.
    rm -rf "$R/system/lib"
    ln -s "$D/outside" "$R/system/lib" || exit 1
    eval "$block" || exit 1
    [ ! -e "$D/outside/libkobo_madvise.so" ] || exit 1
    grep -qx 'export LD_PRELOAD /system/lib/libvdshim.so' "$R/init.kindle.rc" || exit 1
    exit 0
)
if check_libkobo_preload_migration; then
    ok "init.kindle.rc LD_PRELOAD migration: shim first on fresh/legacy, idempotent, symlink-safe"
else
    fail "init.kindle.rc LD_PRELOAD migration or boot-script order regressed"
fi
grep -q 'kobo-weread-opt.jar' "$TOP/host/kobo/boot/lib/container.sh" \
    && grep -q 'load_weread_opt_jar' "$TOP/tools/kobo/libkobo_madvise.c" \
    && grep -q 'other_app_skia_opt_thread' "$TOP/tools/kobo/libkobo_madvise.c" \
    && grep -q 'KFB_SKIA_OPT' "$TOP/host/kobo/boot/lib/settings.sh" \
    && grep -q 'KFB_FONT_GAMMA' "$TOP/host/kobo/boot/lib/settings.sh" \
    && grep -q 'font_gamma_lut' "$TOP/tools/kobo/libkobo_madvise.c" \
    && grep -q 'KFB_SKIA_OPT' "$TOP/android/packages/VeraHome/src/com/veradroid/home/BlocksSettings.java" \
    && grep -q 'KFB_FONT_GAMMA' "$TOP/android/packages/VeraHome/src/com/veradroid/home/BlocksSettings.java" \
    && grep -q 'SegPrestart' "$TOP/tools/kobo/weread-opt/KoboWeReadOpt.java" \
    && grep -q 'FontSizeCache' "$TOP/tools/kobo/weread-opt/KoboWeReadOpt.java" \
    && grep -q 'FontMap' "$TOP/tools/kobo/weread-opt/KoboWeReadOpt.java" \
    && grep -q 'SyncThrottle' "$TOP/tools/kobo/weread-opt/KoboWeReadOpt.java" \
    && grep -q '"LoadBookChapterReviewList", "0,1,2"' "$TOP/tools/kobo/weread-opt/KoboWeReadOpt.java" \
    && grep -q 'PAGING_MS' "$TOP/tools/kobo/weread-opt/KoboWeReadOpt.java" \
    && grep -q 'doOnNext' "$TOP/tools/kobo/weread-opt/KoboWeReadOpt.java" \
    && grep -q 'MarkUsersCache' "$TOP/tools/kobo/weread-opt/KoboWeReadOpt.java" \
    && grep -q 'ChapterPrefetch' "$TOP/tools/kobo/weread-opt/KoboWeReadOpt.java" \
    && grep -q 'MemoryTrim' "$TOP/tools/kobo/weread-opt/KoboWeReadOpt.java" \
    && grep -q 'ReaderPageRelease' "$TOP/tools/kobo/weread-opt/KoboWeReadOpt.java" \
    && grep -q 'SegDictRelease' "$TOP/tools/kobo/weread-opt/KoboWeReadOpt.java" \
    && grep -q 'speed-profile' "$TOP/host/kobo/boot/lib/compile.sh" \
    && grep -q 'weread_boot_prefetch' "$TOP/host/kobo/boot/lib/afterboot.sh" \
    && ok "WeRead opt JAR (SegPrestart + FontSizeCache + FontMap + SyncThrottle + MarkUsersCache + ChapterPrefetch + MemoryTrim + ReaderPageRelease + SegDictRelease) + KFB_SKIA_OPT + speed-profile + boot-prefetch wired" \
    || fail "missing WeRead opt JAR / KFB_SKIA_OPT / speed-profile / boot-prefetch hooks"
grep -q 'WFM_GLKW16' "$TOP/display/legacy/epd.c" \
    && grep -q 'WFM_GCK16' "$TOP/display/legacy/epd.c" \
    && grep -q 'kobo_polish_dark_y8' "$TOP/display/legacy/epd.c" \
    && grep -q 'prev_has_heavy' "$TOP/display/legacy/epd.c" \
    && grep -q 'coll_dirty' "$TOP/display/legacy/epd.c" \
    && grep -q '^KFB_GCN=0' "$TOP/host/kobo/models/libra2.conf" \
    && grep -q '^KFB_NEWWIN=0' "$TOP/host/kobo/models/libra2.conf" \
    && grep -q '^KFB_ECLIPSE=1' "$TOP/host/kobo/models/libra2.conf" \
    && grep -q 'KFB_DARKCRUSH' "$TOP/host/kobo/boot/lib/settings.sh" \
    && grep -q 'KFB_HEAVY_FLASH' "$TOP/host/kobo/boot/lib/appprof.sh" \
    && grep -q 'KFB_ECLIPSE' "$TOP/android/packages/VeraHome/src/com/veradroid/home/BlocksSettings.java" \
    && grep -q 'KFB_ECLIPSE' "$TOP/android/packages/VeraHome/src/com/veradroid/home/HostSettingsActivity.java" \
    && ok "Kobo Libra 2 Eclipse nightmode (GLKW16/GCK16 + dark crush) and KOReader-style ghosting control wired end-to-end" \
    || fail "missing Kobo Eclipse nightmode or ghosting control wiring"
grep -q 'G_EDGE_LIGHT' "$TOP/input/legacy/vinput.c" \
    && grep -q 'G_EDGE_LIGHT_SWAP' "$TOP/input/legacy/vinput.c" \
    && grep -q 'el_begin' "$TOP/input/legacy/vinput.c" \
    && grep -q 'G_EDGE_LIGHT_SWAP' "$TOP/host/kobo/boot/lib/settings.sh" \
    && grep -q '^G_EDGE_LIGHT=1' "$TOP/host/kobo/models/libra2.conf" \
    && grep -q '^G_EDGE_LIGHT_SWAP=0' "$TOP/host/kobo/models/libra2.conf" \
    && grep -q 'G_EDGE_LIGHT_SWAP' "$TOP/android/packages/VeraHome/src/com/veradroid/home/BlocksSettings.java" \
    && grep -q 'G_EDGE_LIGHT_SWAP' "$TOP/android/packages/VeraHome/src/com/veradroid/home/HomeActivity.java" \
    && ! grep -q 'G_EDGE_LIGHT\|KEY_NEXT_LONG' "$TOP/android/packages/VeraHome/src/com/veradroid/home/HostSettingsActivity.java" \
    && ok "Left/right edge swipe brightness & warmth (G_EDGE_LIGHT + G_EDGE_LIGHT_SWAP, rotation-aware, cleanly separated from display) wired end-to-end" \
    || fail "missing G_EDGE_LIGHT wiring"
grep -q 'g_reader_mode' "$TOP/display/legacy/epd.c" \
    && grep -q 'READER' "$TOP/display/legacy/epd.c" \
    && grep -q 'isReaderActivity' "$TOP/android/packages/VeraHome/src/com/veradroid/home/HostService.java" \
    && ok "Page-turn animation gated strictly to reading-page turns (READER + fresh DIR)" \
    || fail "missing reader-only page-turn animation gate"
grep -q 'kobo_smart_img_dither' "$TOP/display/legacy/epd.c" \
    && grep -q 'n_spinner_skip' "$TOP/display/legacy/epd.c" \
    && grep -q 'idle_cap_begin' "$TOP/input/legacy/vinput.c" \
    && grep -q 'FL_TIMEOUT' "$TOP/input/legacy/vinput.c" \
    && grep -q 'wrmaint_cmd' "$TOP/host/kobo/boot/lib/cmd.sh" \
    && grep -q 'wrMaintDialog' "$TOP/android/packages/VeraHome/src/com/veradroid/home/BlocksSettings.java" \
    && ! grep -q 'AlertDialog' "$TOP/android/packages/VeraHome/src/com/veradroid/home/BlocksSettings.java" \
    && grep -q 'KFB_IMG_DITHER' "$TOP/host/kobo/boot/lib/settings.sh" \
    && grep -q 'KFB_IMG_DITHER' "$TOP/host/kobo/boot/lib/appprof.sh" \
    && grep -q '\[!0-9A-Za-z\._,+-\]' "$TOP/host/kobo/boot/lib/settings.sh" \
    && ok "Spinner throttle, Smart Image Dither (KFB_IMG_DITHER), Reading Idle CPU Cap, FL_TIMEOUT, and WeRead Maintenance Dashboard wired end-to-end" \
    || fail "missing spinner/img-dither/idle-cap/fl-timeout/wrmaint wiring"
grep -q 'S_CONTROLS' "$TOP/android/packages/VeraHome/src/com/veradroid/home/BlocksHome.java" \
    && grep -q 'S_UI' "$TOP/android/packages/VeraHome/src/com/veradroid/home/BlocksHome.java" \
    && grep -q 'S_DISPLAY_ADV' "$TOP/android/packages/VeraHome/src/com/veradroid/home/BlocksHome.java" \
    && grep -q 'displayAdv()' "$TOP/android/packages/VeraHome/src/com/veradroid/home/BlocksSettings.java" \
    && grep -q 'controls()' "$TOP/android/packages/VeraHome/src/com/veradroid/home/BlocksSettings.java" \
    && grep -q 'appearance()' "$TOP/android/packages/VeraHome/src/com/veradroid/home/BlocksSettings.java" \
    && grep -q 'case 3: tab = -1; openSettingsEntry();' "$TOP/android/packages/VeraHome/src/com/veradroid/home/HomeActivity.java" \
    && grep -q 'else if (tab < 0) { showBlocks(BlocksHome.ME); }' "$TOP/android/packages/VeraHome/src/com/veradroid/home/HomeActivity.java" \
    && ok "VeraHome 6-category settings IA (display/displayAdv/controls/power/storage/appearance/about) wired" \
    || fail "missing VeraHome 6-category settings IA"

# 9. vdwifiscan client build/deploy/runtime wiring and strict host compile
if grep -q 'wifi-scan\.c' "$TOP/tools/kobo/build-kobo-bin.sh" \
    && grep -q 'vdwifiscan' "$TOP/tools/kobo/build-kobo-bin.sh" \
    && grep -q 'vdwifiscan' "$TOP/tools/kobo/build-release.sh" \
    && grep -q 'vdwifiscan' "$TOP/tools/kobo/deploy-kobo.sh" \
    && grep -q 'vdwifiscan' "$TOP/host/kobo/boot/lib/kobo.sh"; then
    ok "vdwifiscan wired into build-kobo-bin/build-release/deploy-kobo/kobo.sh"
else
    fail "vdwifiscan missing from build/deploy/runtime wiring"
fi
if [ -n "$HOST_CC" ]; then
    if "$HOST_CC" -std=c99 -Wall -Wextra -Werror "$TOP/tools/kobo/wifi-scan.c" -o "$T/vdwifiscan" 2>"$T/vdwifiscan.log"; then
        ok "wifi-scan.c compiles cleanly with -std=c99 -Wall -Wextra -Werror"
    else
        fail "wifi-scan.c strict host compile failed: $(cat "$T/vdwifiscan.log")"
    fi
else
    skip "wifi-scan.c strict host compile skipped (host C compiler not available)"
fi

# 10. WeRead speed-profile script is staged into boot/ for dev deploys too
if grep -Fq 'cp "$TOP/tools/kobo/weread-speed-profile.sh" "$vd/boot/weread-speed-profile.sh"' "$TOP/tools/kobo/build-release.sh" \
    && grep -Fq 'cp "$TOP/tools/kobo/weread-speed-profile.sh" "$STAGE/boot/weread-speed-profile.sh"' "$TOP/tools/kobo/deploy-kobo.sh"; then
    ok "weread-speed-profile.sh staged into boot/ by build-release and deploy-kobo"
else
    fail "weread-speed-profile.sh not staged into boot/"
fi

# 11. WEREAD_FONT_LOAD wiring, including the reset-to-default list
if grep -q 'WEREAD_FONT_LOAD' "$TOP/host/kobo/boot/lib/settings.sh" \
    && grep -q 'WEREAD_FONT_LOAD' "$TOP/tools/kobo/weread-opt/KoboWeReadOpt.java" \
    && grep -q 'WEREAD_FONT_LOAD' "$TOP/android/packages/VeraHome/src/com/veradroid/home/BlocksSettings.java" \
    && awk '/RESET_KEYS = \{/,/\};/' "$TOP/android/packages/VeraHome/src/com/veradroid/home/HomeActivity.java" \
        | grep -q 'WEREAD_FONT_LOAD'; then
    ok "WEREAD_FONT_LOAD wired through settings, opt JAR, BlocksSettings and RESET_KEYS"
else
    fail "WEREAD_FONT_LOAD wiring or RESET_KEYS entry missing"
fi

# 12. Battery detail sampler and storage detail command wiring
if grep -qE '^bat_detail_tick\(\)' "$TOP/host/kobo/boot/lib/energy.sh" \
    && grep -Fq 'bat_detail_tick "$cur_st_ext"' "$TOP/host/kobo/boot/lib/watchdog.sh" \
    && grep -qE '^st_detail\(\)' "$TOP/host/kobo/boot/lib/storage.sh" \
    && grep -Fq 'detail) st_detail' "$TOP/host/kobo/boot/lib/storage.sh" \
    && grep -Fq 'storage)' "$TOP/host/kobo/boot/lib/cmd.sh" \
    && grep -Fq 'st_cmd "$a"' "$TOP/host/kobo/boot/lib/cmd.sh"; then
    ok "bat_detail_tick and st_detail wired through watchdog/energy/storage/cmd"
else
    fail "bat_detail_tick or st_detail wiring missing"
fi

# 13. WeRead dynamic active-font discovery and background I/O thread demotion
if grep -q 'kobo-active-font.txt' "$TOP/tools/kobo/weread-opt/KoboWeReadOpt.java" \
    && grep -q '/proc/self/maps' "$TOP/tools/kobo/weread-opt/KoboWeReadOpt.java" \
    && grep -q 'resolveFontFile' "$TOP/tools/kobo/weread-opt/KoboWeReadOpt.java" \
    && grep -q 'WINDOW_MS = 15000L' "$TOP/tools/kobo/weread-opt/KoboWeReadOpt.java" \
    && grep -q 'BG_WINDOW_MS = 45000L' "$TOP/tools/kobo/weread-opt/KoboWeReadOpt.java" \
    && grep -q 'FULL_CHUNK = 256 \* 1024' "$TOP/tools/kobo/weread-opt/KoboWeReadOpt.java" \
    && grep -q 'BG_CHUNK = 128 \* 1024' "$TOP/tools/kobo/weread-opt/KoboWeReadOpt.java"; then
    ok "WeRead dynamic active-font tracking + 45s background warming wired"
else
    fail "missing dynamic active-font tracking or background warming"
fi
if awk '/^static void tune_weread_threads\(void\)/,/^}/' "$TOP/tools/kobo/libkobo_madvise.c" > "$T/tune-weread-threads.c" \
    && grep -q 'autoflush' "$T/tune-weread-threads.c" \
    && grep -q 'BuglyThread' "$T/tune-weread-threads.c" \
    && grep -q 'BUGLY_' "$T/tune-weread-threads.c" \
    && grep -q 'WRTimeReport' "$T/tune-weread-threads.c" \
    && grep -q 'RMonitor' "$T/tune-weread-threads.c" \
    && grep -q 'Beacon' "$T/tune-weread-threads.c" \
    && grep -q 'TPNS' "$T/tune-weread-threads.c" \
    && grep -q 'Profile Saver' "$T/tune-weread-threads.c" \
    && grep -q 'setpriority(PRIO_PROCESS, tid, 19)' "$T/tune-weread-threads.c" \
    && grep -q 'setpriority(PRIO_PROCESS, tid, 15)' "$T/tune-weread-threads.c"; then
    ok "WeRead autoflush/Bugly/BUGLY_/WRTimeReport/RMonitor/Beacon/TPNS (nice 19) + Profile Saver (nice 15) demoted"
else
    fail "missing background I/O thread demotion in tune_weread_threads"
fi

# 14. Batch 1 upstream reliability / concurrency fixes (cmd.sh FIFO self-heal, async offlineupd, hardened APK
#     install, afterboot /data/app AOT, compile.lock grace + dex2oat crash guard, EINTR, VeraHome install/upgrade).
VH=$TOP/android/packages/VeraHome/src/com/veradroid/home
CMD=$TOP/host/kobo/boot/lib/cmd.sh
AFTER=$TOP/host/kobo/boot/lib/afterboot.sh
COMPILE=$TOP/host/kobo/boot/lib/compile.sh
WEB=$TOP/host/kobo/boot/lib/webadmin.sh
STOP=$TOP/host/kobo/boot/stop.sh
HOSTLINK=$VH/HostLink.java
BSET=$VH/BlocksSettings.java
BHOME=$VH/BlocksHome.java
TRANSFER=$VH/Transfer.java
DL=$VH/Dl.java
STORE=$VH/StoreActivity.java

if grep -q '^cmd_fifo_open()' "$CMD" \
    && grep -q 'mkfifo -m 0600' "$CMD" \
    && grep -q 'cmd_fifo_permissions listen' "$CMD" \
    && ! grep -q 'chmod 622' "$CMD" \
    && grep -q '/proc/self/fd/3' "$CMD" \
    && grep -q 'trap .*TERM INT' "$CMD"; then
    ok "cmd.sh: FIFO self-heal recreates 0600 FIFO, re-secures via cmd_fifo_permissions, detects swapped inode"
else
    fail "cmd.sh: FIFO self-heal missing (mkfifo -m 0600 / cmd_fifo_permissions listen / /proc/self/fd/3 / TERM trap)"
fi
if grep -q '^offlineupd_worker()' "$CMD" \
    && grep -q 'pid_lock_acquire "$W/offlineupd.lock" 2 20' "$CMD" \
    && grep -q 'pid_lock_release' "$CMD" \
    && grep -qF 'rm -f "$X/ctl/offlineupd.result" "$X/ctl/offlineupd.result.tmp"*' "$CMD" \
    && grep -q 'mktemp "$W/offlineupd.result.XXXXXX"' "$CMD" \
    && grep -q 'state=restarting' "$CMD" \
    && grep -q 'restarting directly' "$CMD"; then
    ok "cmd.sh: offlineupd runs detached under a pid lock with atomic ok=0/ok=1 receipts and a restart fallback"
else
    fail "cmd.sh: async offlineupd worker / lock / atomic result / restart fallback missing"
fi
if grep -q 'wa_apkinst_status installing' "$CMD" \
    && grep -q 'apk_precheck' "$CMD" \
    && grep -q 'apk_fail_reason' "$CMD" \
    && grep -q 'cmd package path android' "$CMD" \
    && grep -q 'Unknown option' "$CMD" \
    && grep -q 'transient error' "$CMD" \
    && grep -q 'storage/emulated/0/' "$CMD" \
    && grep -qF 'mktemp "$W/inst.$iname.XXXXXX"' "$CMD" \
    && grep -q 'Failure \[未知错误\]' "$CMD" \
    && grep -q 'iheld=0' "$CMD" \
    && grep -qF '[ "$iheld" = 1 ]' "$CMD" \
    && grep -qF "''|*[!0-9]*|0)" "$CMD"; then
    ok "cmd.sh: install normalizes sdcard paths, rejects with receipts, acks installing, waits for PM, retries -g/transient"
else
    fail "cmd.sh: hardened APK install (path normalization, receipts, PM wait, -g/transient retry) missing"
fi
if grep -q '^wa_apkinst_status()' "$WEB" \
    && grep -q 'error=rejected' "$WEB" \
    && grep -q 'data/user/0/' "$WEB" \
    && grep -qF 'ls -t "$WA_OUT"/*.out' "$WEB" \
    && grep -q 'wa.du.tmp.$_du_p' "$WEB" \
    && ! grep -q 'wa_adb_tick' "$WEB" \
    && grep -q 'adb.error=noipv6' "$WEB"; then
    ok "webadmin.sh: accepts /data/user/0 + /data/data, writes error=rejected receipts, *.out-only cleanup, PID-unique du tmp"
else
    fail "webadmin.sh: rejected receipts / dual request paths / *.out cleanup / PID-unique wa.du missing"
fi
if grep -q 'wa.lock.' "$STOP" \
    && grep -q 'offlineupd.lock' "$STOP" \
    && grep -qF '"$W/wa.du" "$W/wa.du.tmp".* "$W/installing" "$W/aot.pid"' "$STOP"; then
    ok "stop.sh: clears wa.lock.* / offlineupd.lock / wa.du tmp / installing / aot.pid"
else
    fail "stop.sh: async lock/temp cleanup missing"
fi
awk '/^home_aot\(\)/,/^}/' "$AFTER" > "$T/home_aot.txt"
if grep -q 'packages.xml' "$T/home_aot.txt" \
    && grep -q 'codePath' "$T/home_aot.txt" \
    && grep -q '/data/app/' "$T/home_aot.txt" \
    && grep -q 'oat/arm/base.odex' "$T/home_aot.txt" \
    && grep -q -- '-nt' "$T/home_aot.txt" \
    && grep -q 'stale' "$T/home_aot.txt" \
    && grep -qF 'compile_babysit "$ac" "${ap#*:}" "${ap%%:*}"' "$T/home_aot.txt" \
    && ! grep -q 'idlefz' "$T/home_aot.txt"; then
    ok "afterboot.sh: home_aot resolves packages.xml/overlay APK, checks /data/app oat, keeps Kobo wait + 3-arg babysit"
else
    fail "afterboot.sh: home_aot overlay AOT detection or Kobo wait/babysit call regressed"
fi
if grep -q '^compile_dex2oat_crashed()' "$COMPILE" \
    && grep -q 'r=crash' "$COMPILE" \
    && grep -q 'compile_needed "$p" stale || continue' "$COMPILE" \
    && grep -q 'compile_enqueue "$p" stale' "$COMPILE" \
    && ! grep -q 'compile_enqueue "$p" force' "$COMPILE" \
    && grep -q -- '-lt 10' "$COMPILE" \
    && grep -q 'cw_pid' "$COMPILE" \
    && grep -q 'com.veradroid.home|com.veradroid.ime) return 1' "$COMPILE"; then
    ok "compile.sh: crash guard, stale scan mode, 10s lock grace, PID-owned worker trap, home/ime skip"
else
    fail "compile.sh: Batch-1 crash guard / stale scan / lock grace / PID-owned trap missing"
fi
if grep -q 'errno == EAGAIN || errno == EINTR' "$TOP/bluetooth/vdbtkeys.c" \
    && grep -q 'bluetooth/vdbtkeys.c' "$TOP/tools/kobo/build-kobo-bin.sh" \
    && grep -q 'vdbtkeys' "$TOP/tools/kobo/build-release.sh"; then
    ok "vdbtkeys.c retries read() on EINTR and stays wired into build/release"
else
    fail "vdbtkeys.c EINTR retry or build wiring missing"
fi
if grep -q 'CMD_TIMEOUT_MS = 10000L' "$HOSTLINK" \
    && grep -q 'OsConstants.S_ISFIFO(android.system.Os.fstat(fd).st_mode)' "$HOSTLINK" \
    && grep -q 'isFifo(fd)' "$HOSTLINK" \
    && ! grep -q 'isFifo(CTL' "$HOSTLINK" \
    && grep -q 'we.errno == android.system.OsConstants.EPIPE' "$HOSTLINK" \
    && grep -q 'static boolean cmdSync' "$HOSTLINK" \
    && grep -q 'HostLink.cmdSync' "$TRANSFER" \
    && grep -q 'Transfer.INSTALL_WAIT_MS' "$BHOME" \
    && grep -q 'Transfer.installedNow' "$BHOME"; then
    ok "HostLink 10s timeout + in-loop fstat FIFO guard + EPIPE reopen + cmdSync; Transfer/BlocksHome verify installs"
else
    fail "HostLink/Transfer/BlocksHome install-link hardening missing"
fi
if ! grep -q '}, 3500);' "$BSET" \
    && grep -q 'postDelayed(this, 500)' "$BSET" \
    && grep -q '120000L' "$BSET" \
    && grep -qF 'prevMtime' "$BSET" \
    && grep -qF 'prevIno' "$BSET" \
    && grep -qF 'HostLink.inode(resFile.getPath())' "$BSET" \
    && grep -qF '!existed' "$BSET" \
    && ! grep -q 'lastModified() >= clicked' "$BSET"; then
    ok "BlocksSettings polls offlineupd.result every 500ms (120s cap, mtime+inode snapshot guard, stops on ok=0/ok=1)"
else
    fail "BlocksSettings offline upgrade polling still one-shot or missing mtime+inode guard"
fi
if grep -q 'fallback200' "$DL" \
    && grep -q 'new HttpError(code, h, mirror, url)' "$DL" \
    && grep -q 'forceSingle' "$DL" \
    && grep -qF 'new Meter(usable(cands, slow).size() > 1)' "$DL" \
    && ! grep -q 'new Meter(true)' "$DL" \
    && grep -qF 'ts.add(t);' "$DL" \
    && ! grep -qF 't.start(); ts.add(t);' "$DL" \
    && grep -qF 'for (Thread t : ts) t.start();' "$DL" \
    && grep -q 'fails >= 3' "$STORE"; then
    ok "Dl HTTP-200 fallback keeps canSwitch from usable() and starts segments only after the thread list is complete"
else
    fail "Dl/StoreActivity HTTP-200 Range fallback, canSwitch or thread-list ordering missing"
fi

# Fake-root behavioural check: a VeraHome overlay under /data/app with an old (speed) odex must be recompiled.
check_home_aot_overlay() (
    set +eu
    SYS=$T/aot-sys; X=$T/aot-x; W=$T/aot-w
    rm -rf "$SYS" "$X" "$W"
    mkdir -p "$SYS/data/system" "$SYS/data/app/com.veradroid.home-1/oat/arm" "$X/ctl" "$W" || exit 1
    printf '<packages>\n<package name="com.veradroid.home" codePath="/data/app/com.veradroid.home-1" />\n</packages>\n' > "$SYS/data/system/packages.xml" || exit 1
    : > "$SYS/data/app/com.veradroid.home-1/base.apk" || exit 1
    printf 'compiler-filter\nspeed\n' > "$SYS/data/app/com.veradroid.home-1/oat/arm/base.odex" || exit 1
    touch -t 200001010000 "$SYS/data/app/com.veradroid.home-1/oat/arm/base.odex" || exit 1
    . "$TOP/host/kobo/boot/lib/afterboot.sh" || exit 1
    pidof() { return 1; }
    t() { :; }
    adb_sh() { printf '%s\n' "$*" >> "$T/aot-calls"; printf 'Success\n' > "$W/aot.out"; }
    : > "$T/aot-calls"
    home_aot >/dev/null 2>&1 || exit 1
    # system odex speed + newer apk -> stale -> must compile the overlay package (an odex-only check would skip it)
    [ "$(cat "$T/aot-calls")" = "cmd package compile -m speed -f com.veradroid.home" ] || exit 1
    exit 0
)
check_home_aot_overlay && ok "home_aot fake-root fixture: stale /data/app overlay odex triggers a speed compile" ||
    fail "home_aot fake-root fixture: stale overlay odex not detected"

# Fake-root behavioural check: compile_needed stale bypasses the filter but still honours the crash guard, and a
# freshly created compile.lock is not stolen inside the 10s grace window.
check_compile_guards() (
    set +eu
    SYS=$T/cl-sys; X=$T/cl-x; W=$T/cl-w; LOG=$T/cl.log
    rm -rf "$SYS" "$X" "$W"
    mkdir -p "$SYS/data/app/com.test.app-1/oat/arm" "$X/ctl" "$W" || exit 1
    printf 'compiler-filter\nspeed\n' > "$SYS/data/app/com.test.app-1/oat/arm/base.odex" || exit 1
    : > "$SYS/data/app/com.test.app-1/base.apk" || exit 1
    . "$TOP/host/kobo/boot/lib/compile.sh" || exit 1
    compile_needed com.test.app >/dev/null 2>&1 && exit 1        # odex already speed: normal scan skips
    compile_needed com.test.app stale || exit 1                  # stale must still queue it
    printf 'com.test.app com.test.app-1 crash speed 12s 20260101-000000\n' > "$CLOG" || exit 1
    compile_needed com.test.app stale && exit 1                  # hardened app: no per-boot dex2oat crash loop
    compile_needed com.test.app force || exit 1                  # explicit compile still forces
    compile_enqueue com.veradroid.home force && exit 1           # Home / IME belong to home_aot()
    compile_enqueue com.veradroid.ime force && exit 1
    CQ=$W/compile.queue; printf 'com.test.app\n' > "$CQ" || exit 1
    # 真工作进程会用 10 秒锁宽限期：用桩替换，直接观察它有没有被叫起来
    compile_worker() { : > "$W/worker-started"; }
    wait_worker() { # 次数（每次约 100ms）
        ww_i=0
        while [ "$ww_i" -lt "$1" ]; do
            [ -e "$W/worker-started" ] && return 0
            sleep 0.1 2>/dev/null || sleep 1
            ww_i=$((ww_i + 1))
        done
        [ -e "$W/worker-started" ]
    }
    alive() { return 1; }
    if ! stat -c %Y / >/dev/null 2>&1; then
        stat() { if [ "$1" = "-c" ] && [ "$2" = "%Y" ]; then command stat -f %m "$3"; else command stat "$@"; fi; }
    fi
    mkdir "$W/compile.lock" || exit 1
    compile_kick || exit 1
    wait_worker 5 && exit 1                                      # fresh lock: grace window, do not steal
    [ -d "$W/compile.lock" ] || exit 1
    touch -t 200001010000 "$W/compile.lock" || exit 1
    compile_kick || exit 1
    wait_worker 20 || exit 1                                     # stale lock is still reclaimed
    exit 0
)
check_compile_guards && ok "compile.sh fake-root fixture: stale bypasses the filter, crash guard holds, lock grace then reclaim" ||
    fail "compile.sh fake-root fixture: crash guard or compile.lock grace/reclaim wrong"

# 15. Batch 2: fast-mode (ui_mode=2) idle 16-gray auto-clean, per-app appslim, expanded appprofiles.
EPD=$TOP/display/legacy/epd.c
AS_CONF=$TOP/host/kobo/boot/appslim.conf
AS=$TOP/host/kobo/boot/lib/appslim.sh
SET=$TOP/host/kobo/boot/lib/settings.sh
APPF=$TOP/host/kobo/boot/lib/appprof.sh
VERADR=$TOP/host/kobo/boot/veradroid.sh
WD=$TOP/host/kobo/boot/lib/watchdog.sh
ADA=$TOP/android/packages/VeraHome/src/com/veradroid/home/AppDisplayActivity.java
PROFILES=$TOP/host/kobo/boot/appprofiles.conf

if grep -q '^static inline int clean_active(void)' "$EPD" \
    && grep -q '^static inline int clean_delay_ms(void)' "$EPD" \
    && grep -qF 'return clean_ms > 0 || burst_dirty || ui_mode == 2' "$EPD" \
    && grep -qF 'return ui_mode == 2 ? 1200 : burst_du_ms;' "$EPD" \
    && grep -qF 'ui_mode == 2 && clean_ms == 0 && !burst_dirty' "$EPD" \
    && grep -qF 'min_clean_area = (long)W * H * 15 / 100' "$EPD" \
    && grep -qF 'if (was_coll) min_clean_area = 0;' "$EPD" \
    && grep -qF 'clean_active() && cl_valid && !scroll_dirty && !scroll_active(nowt)' "$EPD" \
    && grep -qF '!(clean_active() && cl_valid)' "$EPD" \
    && grep -qF 'if (!clean_active()) cl_valid = 0;' "$EPD" \
    && grep -qF 'qpass_ms <= 0 || g_cleaning || ui_mode == 2' "$EPD" \
    && grep -qF 'epd: 16-gray pass %dx%d+%d+%d (mode=%d)' "$EPD" \
    && grep -qF 'const uint8_t *csrc = (last_fmt == VD_Y8_FMT_Y8 && prev_valid) ? prev_y8 : cur_y8;' "$EPD" \
    && grep -qF 'push_region_from(csrc, x0, y0, x1, y1, qin ? M_QPASS : M_CLEAN)' "$EPD" \
    && grep -q 'WFM_GLKW16' "$EPD" \
    && grep -q 'int was_coll = coll_dirty && !burst_dirty && clean_ms <= 0;' "$EPD"; then
    ok "epd.c: fast-mode clean_active/clean_delay_ms, 1200ms+15% threshold, scroll guards, Kobo coll repair, csrc prev_y8"
else
    fail "epd.c: Batch-2 fast-mode idle 16-gray auto-clean incomplete or Kobo behavior regressed"
fi
if awk '/^static inline int clean_delay_ms/,/^}/' "$EPD" | grep -q 'return ui_mode == 2 ? 1200 : burst_du_ms;' \
    && awk '/} else if \(clean_active\(\) && cl_valid/,/continue;/' "$EPD" | grep -q 'if (cl_area < min_clean_area) continue;' \
    && awk '/int was_coll = coll_dirty/,/cl_valid = 0; burst_dirty = 0;/' "$EPD" | grep -q 'min_clean_area'; then
    ok "epd.c: clean delay/threshold ordering keeps was_coll + burst_dirty semantics before clearing flags"
else
    fail "epd.c: clean delay/threshold ordering wrong"
fi

AS_WR_COMPS=$(awk '/^[ \t]*(#|$)/ {next} $1 == "com.tencent.weread.eink" && $3 !~ /^@default=/ {c++} END {print c+0}' "$AS_CONF" 2>/dev/null) || AS_WR_COMPS=0
if [ -f "$AS_CONF" ] && [ -f "$AS" ] \
    && awk '/^[ \t]*(#|$)/ {next} {print $1}' "$AS_CONF" | grep -qx 'com.tencent.weread.eink' \
    && [ "$AS_WR_COMPS" = 11 ] \
    && [ "$(awk '/^[ \t]*(#|$)/ {next} {print $1}' "$AS_CONF" | sort -u | wc -l | tr -d ' ')" = 13 ] \
    && [ "$(awk '/^[ \t]*(#|$)/ {next} {print $3}' "$AS_CONF" | grep -v '^@default=' | grep -c .)" -ge 298 ] \
    && ! awk '/^[ \t]*(#|$)/ {next} $1 == "com.tencent.weread.eink" { line=$0; sub(/[ \t]*#.*/, "", line); if (line ~ /[Ss]egment/) found=1 } END { exit !found }' "$AS_CONF" \
    && ! grep -q 'appslim_bloat_plugins' "$AS" \
    && ! grep -q 'chmod 000' "$AS" \
    && grep -q '^APPSLIM_GET=87' "$AS" \
    && grep -q '^APPSLIM_SET=86' "$AS" \
    && grep -q 'setComponentEnabledSetting' "$AS" \
    && awk '/^appslim_all\(\)/,/^}/' "$AS" | grep -q 'appslim_knobs' \
    && awk '/^appslim_cmd\(\)/,/^}/' "$AS" | grep -qF 'APPSLIM_FORCE_OFF=1; appslim_apply "$ar_p" restore; APPSLIM_FORCE_OFF=0' \
    && grep -q '^appslim_lowprio()' "$AS" \
    && awk '/^appslim_lowprio\(\)/,/^}/' "$AS" | grep -qF '/proc/self/stat' \
    && awk '/^appslim_lowprio\(\)/,/^}/' "$AS" | grep -qF 'renice -n 19 -p' \
    && ! grep -rqE 'nice .*appslim_' "$TOP/host/kobo/boot" \
    && awk '/^appslim_tick\(\)/,/^}/' "$AS" | grep -qF 'appslim_lowprio; appslim_all update 0'; then
    ok "appslim: Kobo-safe conf (13 pkgs, WeRead 11 push/telemetry/Tinker components, no :seg/SegmentService) + reversible PM-only slimming, knobs refreshed by appslim_all"
else
    fail "appslim: conf/shape unsafe, WeRead :seg component present, or bloat-removal present"
fi
if grep -q 'appslim slim' "$VERADR" \
    && grep -q '^    APP_SLIM=auto' "$SET" \
    && grep -q 'APP_SLIM) case "$v" in auto|0|off|1|on)' "$SET" \
    && grep -q 'ANDROID_DNS|APP_COMPILE|APP_SLIM|BG_NICE' "$SET" \
    && grep -q 'SLIM=\[01\]' "$APPF" \
    && grep -qF 'apc_new=$(appprof_lines "$apc_spec" | grep -v' "$APPF" \
    && grep -qF 'appslim_lowprio; appslim_apply "$ap_p" setting ) </dev/null >>"$LOG" 2>&1 3>&- &' "$APPF" \
    && grep -qF 'appslim_lowprio; appslim_all setting ) </dev/null >>"$LOG" 2>&1 3>&- &' "$APPF" \
    && grep -qF 'appslim_lowprio; appslim_all boot' "$AFTER" \
    && grep -qF 'appslim_lowprio; appslim_all install ) </dev/null >>"$LOG" 2>&1 3>&- &' "$CMD" \
    && grep -qF 'appslim_lowprio; appslim_cmd "$a" ) </dev/null >>"$LOG" 2>&1 3>&- &' "$CMD" \
    && grep -q 'appslim_tick' "$WD" \
    && grep -q 'appslim.lock' "$STOP" \
    && grep -q 'appslim.sig' "$STOP" \
    && grep -q 'appslim.mtime' "$STOP" \
    && ! grep -qF 'rm -rf "$SYS/appslim"' "$STOP"; then
    ok "appslim hooks wired: veradroid/settings/appprof/afterboot/cmd/watchdog/stop (records preserved)"
else
    fail "appslim host wiring incomplete"
fi
if grep -q 'KNOBS_PKG = HostLink.KFB + "appknobs.pkg"' "$ADA" \
    && grep -q 'static List<String> pkgLines' "$ADA" \
    && grep -q 'pkgLines(readLines(KNOBS_PKG), pkg)' "$ADA" \
    && grep -q '"SLIM".equals(x.key)' "$ADA"; then
    ok "VeraHome: reads appknobs.pkg and shows per-app SLIM in the background knob group"
else
    fail "VeraHome: appknobs.pkg / SLIM placement missing"
fi

# Fake-root behavioural check for appslim rows/defaults/want/knobs and appprof_fg SLIM stripping.
check_appslim_behaviour() (
    set +eu
    VD=$TOP/host/kobo; SYS=$T/as-sys; X=$T/as-x; W=$T/as-w
    rm -rf "$SYS" "$X" "$W"
    mkdir -p "$SYS/data/system" "$X" "$W" || exit 1
    VD_COMMON_HELPERS_ONLY=1 . "$TOP/host/kobo/boot/lib/common.sh" || exit 1
    cat > "$SYS/data/system/packages.xml" <<'XML'
<packages>
<package name="com.dragon.read" codePath="/data/app/com.dragon.read-1" version="74532" />
<package name="com.jjwxc.reader" codePath="/data/app/com.jjxw.reader-1" version="520" />
</packages>
XML
    . "$AS" || exit 1
    lowmem_ram() { return 0; }
    t() { :; }
    # rows: real package/component, version range outside -> nothing
    [ -n "$(appslim_rows com.dragon.read 74532 | head -n 1)" ] || exit 1
    [ -z "$(appslim_rows com.jjwxc.reader 999)" ] || exit 1
    # default: on / off, and lowmem=on for a <700 MB device
    [ "$(appslim_default com.dragon.read 74532)" = on ] || exit 1
    [ "$(appslim_default com.douban.book.reader 516)" = off ] || exit 1
    printf 'com.test.lowmem * @default=lowmem\ncom.test.lowmem * com.test.KeepAliveService\n' > "$T/as-low.conf" || exit 1
    APPSLIM_CONF=$T/as-low.conf
    [ "$(appslim_default com.test.lowmem 1)" = on ] || exit 1
    lowmem_ram() { return 1; }
    [ "$(appslim_default com.test.lowmem 1)" = off ] || exit 1
    lowmem_ram() { return 0; }
    APPSLIM_CONF=$VD/boot/appslim.conf
    # WeRead: 11 push/telemetry/Tinker components, default on, :seg/SegmentService strictly excluded
    [ "$(appslim_rows com.tencent.weread.eink 1090700 | grep -v '^@' | wc -l | tr -d ' ')" = 11 ] || exit 1
    [ "$(appslim_default com.tencent.weread.eink 1090700)" = on ] || exit 1
    appslim_rows com.tencent.weread.eink 1090700 | grep -q 'SegmentService' && exit 1
    # want: APP_SLIM=0 / per-app SLIM=0 and SLIM=1
    [ "$(appslim_want com.dragon.read 74532)" = on ] || exit 1
    printf 'com.dragon.read b SLIM=0;KFB_FLASH=6\ncom.jjwxc.reader b SLIM=1\n' > "$X/appprof" || exit 1
    [ "$(appslim_want com.dragon.read 74532)" = off ] || exit 1
    [ "$(appslim_want com.jjwxc.reader 520)" = on ] || exit 1
    APP_SLIM=0; [ "$(appslim_want com.jjwxc.reader 520)" = off ] || exit 1; APP_SLIM=auto
    # knobs output only for installed packages
    appslim_knobs || exit 1
    grep -q '^com.dragon.read SLIM|' "$X/appknobs.pkg" || exit 1
    grep -q '^com.jjwxc.reader SLIM|' "$X/appknobs.pkg" || exit 1
    # appslim_all still refreshes appknobs.pkg when none of the listed packages is installed
    printf '<packages/>\n' > "$SYS/data/system/packages.xml" || exit 1
    rm -f "$X/appknobs.pkg"
    appslim_all boot 0 >/dev/null 2>&1 || exit 1
    [ -f "$X/appknobs.pkg" ] && [ ! -s "$X/appknobs.pkg" ] || exit 1
    # appprof_fg must not write SLIM= into settings.app / trigger EPD redraws
    . "$APPF" || exit 1
    appprof_density_fg() { :; }
    appprof_ack() { :; }
    settings_load() { :; }
    printf 'com.test.app u SLIM=1;KFB_FLASH=6;KFB_SCROLLDU=300\n' > "$X/appprof" || exit 1
    appprof_fg com.test.app >/dev/null 2>&1 || exit 1
    [ "$(cat "$SYS/settings.app")" = "KFB_FLASH=6
KFB_SCROLLDU=300" ] || exit 1
    ! grep -q '^SLIM=' "$SYS/settings.app" || exit 1
    exit 0
)
check_appslim_behaviour && ok "appslim fake-root: rows/default(lowmem)/want(APP_SLIM+SLIM)/knobs + appprof_fg strips SLIM" ||
    fail "appslim fake-root behaviour wrong"

# 15b. Batch 2 P0-3: top-edge hold / EDGE_T horizontal-upward bailout static guards.
VIN=$TOP/input/legacy/vinput.c
VIN_HF=$(sed -n '/^static void handle_frame(struct input_event \*fr, int n, int physical)$/,/^}$/p' "$VIN")
VIN_POLL=$(sed -n '/Exact deadline poll timeout/,/int pr = poll/p' "$VIN")
VIN_IDLE=$(sed -n '/if (pr == 0) {/,/stuck_watchdog();/p' "$VIN")
VIN_FLUSH=$(sed -n '/^static void flush_held(void)$/,/^}$/p' "$VIN")
if grep -q '^static int edge_hold_for(enum mode m, int dy)$' "$VIN" \
    && grep -qF 'int top_hold = EDGE_HOLD_MS < 250 ? 250 : EDGE_HOLD_MS;' "$VIN" \
    && grep -qF 'if (dy > 12) return top_hold > 500 ? top_hold : 500;' "$VIN" \
    && printf '%s\n' "$VIN_HF" | grep -qF 'if (active >= 2 && !corner_fired) {' \
    && printf '%s\n' "$VIN_HF" | grep -qF 'if (md == EDGE_T && ((abs(dx) > 12 && abs(dx) > abs(dy)) || dy < -12)) {' \
    && printf '%s\n' "$VIN_HF" | grep -qF 'else { action("panel", NULL); md = SWALLOW; }' \
    && printf '%s\n' "$VIN_HF" | grep -qF 'edge_hold_for(md, dy)' \
    && printf '%s\n' "$VIN_HF" | grep -qF 'md = active == 0 ? IDLE : SWALLOW;' \
    && printf '%s\n' "$VIN_POLL" | grep -qF 'edge_hold_for(md, dy)' \
    && printf '%s\n' "$VIN_IDLE" | grep -qF 'edge_hold_for(md, dy)' \
    && printf '%s\n' "$VIN_FLUSH" | grep -qF 'if (!used[i]) continue;' \
    && printf '%s\n' "$VIN_FLUSH" | grep -qF 'int x0 = -1, y0 = -1, cs = hw_slot >= 0 && hw_slot < MAXSLOT ? hw_slot : 0, seen = 0;' \
    && ! printf '%s\n' "$VIN_FLUSH" | grep -qF '!used[i] || !lifted[i]' \
    && [ "$(grep -c 'edge_hold_for(md, dy)' "$VIN")" -ge 3 ]; then
    ok "P0-3 vinput static: top-edge edge_hold_for(md,dy) 250/500 ms floor, EDGE_T horizontal/upward bailout, panel swipe SWALLOW, EDGE_FWD pre-forward swipe, hold deadline + idle tick, flush_held slop check covers still-down contacts with hw_slot start"
else
    fail "P0-3 vinput static: top-edge hold / EDGE_T bailout / EDGE_FWD / poll deadline / idle tick / flush_held slop regression"
fi

if [ -f "$PROFILES" ] \
    && [ "$(awk '/^[ \t]*(#|$)/ {next} {print $1}' "$PROFILES" | wc -l | tr -d ' ')" -ge 175 ] \
    && [ -z "$(awk '/^[ \t]*(#|$)/ {next} {print $1}' "$PROFILES" | sort | uniq -d)" ] \
    && ! grep -q 'OEC_' "$PROFILES" \
    && grep -q '^com.tencent.weread.eink KFB_MODE=1;KFB_FLASH=10;KFB_SETTLE=30;KFB_HOLD=40' "$PROFILES" \
    && grep -q '^com.gongzicp.loves ' "$PROFILES" \
    && grep -q '^com.jd.app.reader.pro ' "$PROFILES" \
    && grep -q '^com.jjwxc.reader KFB_SMOOTH=2;KFB_FLASH=12;KFB_REAGL_MIN=55;KFB_HOLD=90' "$PROFILES" \
    && grep -q '^com.dragon.read KFB_SMOOTH=2;KFB_FLASH=12' "$PROFILES" \
    && grep -q '^net.cpwxw.cpfiction ' "$PROFILES" \
    && grep -q '^com.jingdong.app.reader\* ' "$PROFILES" \
    && grep -q '^app.reeden.eink ' "$PROFILES" \
    && grep -q '^com.artifex.mupdf.viewer.app ' "$PROFILES" \
    && ! grep -qE ';;|;[[:space:]]*(#|$)|=[[:space:]]*;' "$PROFILES"; then
    ok "appprofiles.conf: >=175 unique entries, no OEC_*, Kobo keys only, WeRead + jjwxc/dragon upgrades + new apps"
else
    fail "appprofiles.conf: count/duplicates/OEC_/specs/upgrades/new entries wrong"
fi
check_profile_keys() (
    set +eu
    . "$APPF" || exit 1
    bad=0
    while IFS= read -r line; do
        case "$line" in ''|'#'*) continue ;; esac
        spec=$(printf '%s\n' "$line" | sed 's/[[:space:]]*#.*//' | awk '{print $2}')
        [ -n "$spec" ] || { bad=1; continue; }
        oldifs=$IFS; IFS=';'
        for tok in $spec; do
            [ -n "$tok" ] || { bad=1; continue; }
            case "$tok" in
                DENSITY=*) case "${tok#DENSITY=}" in auto1080|[0-9]*) ;; *) bad=1 ;; esac ;;
                *) printf '%s\n' "$tok" | grep -qxE "$APPPROF_RE" || bad=1 ;;
            esac
        done
        IFS=$oldifs
    done < "$PROFILES"
    [ "$bad" -eq 0 ]
)
if check_profile_keys; then
    ok "appprofiles.conf: every key matches APPPROF_RE / DENSITY=, no empty tokens"
else
    fail "appprofiles.conf: unsupported key or empty token"
fi

# 16. Batch 3 regression: reader import (3A), VeraIME (3B), Kobo integration + saver delete / transparent (3C-2).
b3_need() { grep -qE "$2" "$1" || fail "Batch 3: $3 (missing in ${1#$TOP/})"; }
b3_file() { [ -f "$1" ] || fail "Batch 3: missing ${1#$TOP/}"; }
J=$TOP/android/packages/VeraHome/src/com/veradroid/home

# -- 3A reader import
b3_file "$J/Mobi.java"
b3_need "$J/Epub.java" 'readLimitedEntry' 'Epub.readLimitedEntry lost'
b3_need "$J/Epub.java" 'decodeText' 'Epub.decodeText lost'
b3_need "$J/Epub.java" 'withVolumes' 'Epub.withVolumes lost'
b3_need "$J/ReaderActivity.java" 'Ui\.lowExecutor' 'Reader Ui.lowExecutor lost'
b3_need "$J/ReaderActivity.java" 'vmarginDp' 'Reader vmarginDp lost'
b3_need "$J/ReaderActivity.java" 'footStatus' 'Reader footStatus lost'
b3_need "$J/ReaderActivity.java" 'showImage' 'Reader showImage lost'
b3_need "$J/ReaderTurn.java" 'prevStartNear' 'ReaderTurn.prevStartNear lost'
b3_need "$J/ReaderTurn.java" 'markerLimit' 'ReaderTurn.markerLimit lost'

# -- 3B VeraIME
b3_need "$TOP/android/packages/VeraIME/AndroidManifest.xml" 'versionCode="73"' 'VeraIME versionCode != 73'
b3_need "$TOP/android/packages/VeraIME/AndroidManifest.xml" 'versionName="0\.26\.1"' 'VeraIME versionName != 0.26.1'
I=$TOP/android/packages/VeraIME/src/com/veradroid/ime
b3_need "$I/VeraImeService.java" 'onTrimMemory' 'VeraImeService.onTrimMemory lost'
b3_need "$I/VeraImeService.java" 'pinyin\.tsv' 'VeraIME pinyin.tsv fallback lost'
b3_need "$I/VeraImeService.java" 'onShiftClick' 'VeraIME onShiftClick lost'
b3_need "$I/VeraImeService.java" 'rowH = Math\.max\(dp\(38\), kbH / 4\)' 'VeraIME landscape 4-row sizing lost'
b3_need "$I/PinyinDict.java" 'checkRange' 'PinyinDict.checkRange lost'
b3_need "$I/PinyinDict.java" 'fromTsv' 'PinyinDict.fromTsv lost'
b3_file "$TOP/tools/kobo/build-veraime.sh"
sh -n "$TOP/tools/kobo/build-veraime.sh" || fail "Batch 3: tools/kobo/build-veraime.sh syntax"

# -- 3B-2 VeraIME.apk wired into container boot sync, deploy staging and release audit
wired() { grep -qF -- "$2" "$1" || fail "Batch 3: $3 (missing in ${1#$TOP/})"; }
VC=$TOP/host/kobo/boot/lib/container.sh
VB=$TOP/tools/kobo/build-release.sh
wired "$VC" '[ -f "$VD/bin/VeraIME.apk" ] && [ -d "$R/system/app/VeraIME" ]' 'container.sh VeraIME.apk install guard'
wired "$VC" 'rm -rf "$R/system/app/VeraIME/oat"' 'container.sh VeraIME stale oat cleanup'
wired "$VC" 'rm -f "$SYS/data/dalvik-cache/arm/system@app@VeraIME@VeraIME.apk@classes.dex"' 'container.sh VeraIME dalvik-cache cleanup'
wired "$VC" 't "container: installed Kobo VeraIME.apk (cleared stale odex)"' 'container.sh VeraIME install log'
wired "$TOP/tools/kobo/deploy-kobo.sh" '[ -f "$BIN_DIR/VeraIME.apk" ] && cp "$BIN_DIR/VeraIME.apk" "$STAGE/bin/VeraIME.apk"' 'deploy-kobo.sh VeraIME.apk staging'
awk '/^REQ_BINS="$/,/^"$/' "$VB" | grep -qxF 'VeraIME.apk' || fail "Batch 3: build-release.sh REQ_BINS missing VeraIME.apk"
wired "$VB" 'chmod 644 "$vd/bin/VeraHome.apk" "$vd/bin/VeraIME.apk"' 'build-release.sh chmod 644 VeraIME.apk'
wired "$VB" "! -name 'VeraIME.apk'" 'build-release.sh extra_apks allows VeraIME.apk'

# -- 3C Kobo integration
b3_need "$J/BlocksFiles.java" 'migrateReaderPrefs' 'BlocksFiles.migrateReaderPrefs lost'
b3_need "$J/BlocksFiles.java" 'copyTree' 'BlocksFiles.copyTree lost'
b3_need "$J/BlocksFiles.java" 'deleteTree' 'BlocksFiles.deleteTree lost'
b3_need "$J/Lib.java" 'removeFromRecent' 'Lib.removeFromRecent lost'
b3_need "$J/Panel.java" 'sleepnow' 'Panel sleepnow lost'
b3_need "$J/BlocksPanel.java" 'sleepnow' 'BlocksPanel sleepnow lost'
b3_need "$TOP/host/kobo/boot/lib/cmd.sh" 'sleep\|sleepnow' 'cmd.sh sleep/sleepnow lost'
b3_need "$J/VeraDialog.java" 'Gravity\.TOP' 'VeraDialog top gravity lost'
b3_file "$J/ConnGate.java"
b3_need "$J/Transfer.java" 'ConnGate' 'Transfer does not use ConnGate'
# MiniStatus ("角落小状态") is gone: no floating badge can come back from a stale mini_on=true pref.
for mf in "$J/BlocksSettings.java" "$J/HomeActivity.java" "$TOP/android/packages/VeraHome/AndroidManifest.xml"; do
    if grep -qE '角落小状态|MiniStatusService|MiniLogic' "$mf"; then
        fail "Batch 3: MiniStatus residue in ${mf#$TOP/}"
    fi
done
if grep -rqE 'MiniStatusService|MiniLogic|角落小状态' "$J" "$TOP/android/packages/VeraHome/AndroidManifest.xml"; then
    fail "Batch 3: MiniStatus still referenced anywhere in VeraHome"
fi
[ ! -e "$J/MiniStatusService.java" ] || fail "Batch 3: MiniStatusService.java still present"
[ ! -e "$J/MiniLogic.java" ] || fail "Batch 3: MiniLogic.java still present"
[ ! -e "$TOP/tests/mini-status-test.sh" ] || fail "Batch 3: removed MiniStatus test still present"
b3_file "$J/SaverDelete.java"
b3_need "$J/StatusBarService.java" 'setSuppressed\(String owner, boolean' 'StatusBarService.setSuppressed(owner) lost'
b3_need "$J/StatusBarService.java" 'setSuppressed\(boolean' 'StatusBarService.setSuppressed(boolean) lost'
b3_need "$J/StatusBarService.java" 'policy_control' 'StatusBarService immersive policy sync lost'
b3_need "$J/StatusBarService.java" 'TYPE_STATUS_BAR' 'StatusBarService status-bar reserve lost'
b3_need "$J/SaverDelete.java" 'deletable' 'SaverDelete.deletable lost'
b3_need "$TOP/host/kobo/boot/lib/settings.sh" 'KFB_SAVER_TRANS=0' 'settings.sh KFB_SAVER_TRANS default lost'
b3_need "$TOP/host/kobo/boot/lib/webadmin.sh" 'saverdel' 'webadmin.sh saverdel verb lost'
b3_need "$TOP/host/kobo/boot/lib/sleep.sh" 'KFB_SAVER_TRANS' 'sleep.sh transparent screensaver lost'

# Fake-root behavioural check: saver_delete deletes a valid image + its cache, and refuses ../ and symlinks.
check_b3_saver_delete() (
    set +eu
    D=$T/b3-saver; VD=$D/vd; X=$D/x; SYS=$D/sys
    rm -rf "$D"; mkdir -p "$VD/screensaver" "$X/saver" "$X/ctl" "$SYS/data/media/0/Screensaver/.vd-cache" || exit 1
    . "$TOP/host/kobo/boot/lib/saver.sh" || exit 1
    t() { :; }
    printf 'x' > "$VD/screensaver/a.jpg"
    printf 'x' > "$VD/screensaver/keep.png"
    printf 'x' > "$VD/screensaver/victim.png"
    ln -s "$D/outside" "$VD/screensaver/link.png"; printf 'outside' > "$D/outside"
    printf 'c' > "$SYS/data/media/0/Screensaver/.vd-cache/vd-a.jpg.png"
    printf '1 2' > "$SYS/data/media/0/Screensaver/.vd-cache/vd-a.jpg.png.src"
    printf 'x' > "$X/saver/a.jpg"
    printf 'a.jpg\nkeep.png\n' > "$X/saver/.cached"
    printf 'a.jpg\t9\tsize\nkeep.png\t3\tsize\n' > "$X/saver/.skipped"
    [ "$(saver_delete a.jpg)" = "ok=1" ] || exit 1
    [ ! -e "$VD/screensaver/a.jpg" ] || exit 1
    [ ! -e "$SYS/data/media/0/Screensaver/.vd-cache/vd-a.jpg.png" ] || exit 1
    [ ! -e "$SYS/data/media/0/Screensaver/.vd-cache/vd-a.jpg.png.src" ] || exit 1
    [ ! -e "$X/saver/a.jpg" ] || exit 1
    ! grep -q '^a.jpg' "$X/saver/.cached" || exit 1
    ! grep -q '^a.jpg' "$X/saver/.skipped" || exit 1
    [ -f "$VD/screensaver/keep.png" ] && grep -q '^keep.png' "$X/saver/.cached" || exit 1
    case "$(saver_delete ../victim.png)" in error=name*) ;; *) exit 1 ;; esac
    [ -f "$VD/screensaver/victim.png" ] || exit 1
    case "$(saver_delete link.png)" in error=name*) ;; *) exit 1 ;; esac
    [ -f "$D/outside" ] || exit 1
    exit 0
)
if check_b3_saver_delete; then ok "Batch 3C: saver_delete fake-root deletes image+cache, rejects ../ and symlinks"
else fail "Batch 3C: saver_delete fake-root behaviour wrong"; fi

# 17. Kobo Libra 2 memory suite: Linux 4.1 memfd COW shim, kobo_pagecache vfat drop,
#     bookshelf/reader RGB_565 (+ NEON_BLIT16), background VMRuntime trim, and /tmp
#     staging cleanup.
MADV=$TOP/tools/kobo/libkobo_madvise.c
spaces_ok=1
for s in "main space" "large object space" "zygote space" "non moving space" \
         "LinearAlloc" "allocspace " "card table" "large marked objects" "rosalloc " \
         "indirect ref table" "mod union bitmap" "live stack" "allocation stack" \
         "mark stack" "free list large object space"; do
    grep -qF "\"$s\"" "$MADV" || spaces_ok=0
done
if grep -q 'is_safe_dalvik_anon_memfd' "$MADV" \
    && grep -q '#define ARM_NR_MMAP2' "$MADV" \
    && grep -q '#define ARM_NR_FSTAT64' "$MADV" \
    && grep -q '^void \*mmap(' "$MADV" \
    && grep -q '^void \*mmap64(' "$MADV" \
    && grep -q 'syscall(ARM_NR_MMAP2' "$MADV" \
    && grep -q 'syscall(ARM_NR_FSTAT64' "$MADV" \
    && grep -q 'uint64_t st_buf\[16\]' "$MADV" \
    && grep -q 'st_buf\[8\] == 0' "$MADV" \
    && [ "$spaces_ok" -eq 1 ] \
    && ! grep -q 'classes\.dex' "$MADV" \
    && ! grep -q 'jit-code-cache' "$MADV"; then
    ok "Linux 4.1 memfd COW shim maps only empty Dalvik anon spaces; reader/JIT mappings untouched"
else
    fail "memfd COW shim missing strict Dalvik allowlist or mmap2/fstat64 wiring"
fi

KMOD=$TOP/host/kobo/boot/lib/kmod.sh
km_line=$(grep -n 'kobo_madvise.ko' "$KMOD" | head -1 | cut -d: -f1)
pc_line=$(grep -n 'kobo_pagecache.ko' "$KMOD" | head -1 | cut -d: -f1)
if grep -q 'kmod_load_one kobo_pagecache "$d/kobo_pagecache.ko"' "$KMOD" \
    && grep -q 'mknod /dev/kobo_pagecache c 10' "$KMOD" \
    && grep -q 'chmod 600 /dev/kobo_pagecache' "$KMOD" \
    && grep -Fq 'cache dedup: skipped (kernel lacks posix_fadvise and /dev/kobo_pagecache)' \
        "$TOP/host/kobo/boot/lib/memory.sh" \
    && [ -n "$km_line" ] && [ -n "$pc_line" ] && [ "$pc_line" -gt "$km_line" ] \
    && ! grep -q 'kobo_pagecache' "$TOP/host/kobo/boot/lib/container.sh"; then
    ok "kmod.sh loads kobo_pagecache after kobo_madvise, creates root-only /dev/kobo_pagecache (chmod 600, host-only)"
else
    fail "kobo_pagecache module load / mknod / chmod 600 wiring missing"
fi

VDIO=$TOP/tools/src/vdloopdio.c
if grep -q '#define KOBO_PAGECACHE_DROP 0x40046b50UL' "$VDIO" \
    && grep -q 'posix_fadvise(fd, 0, 0, POSIX_FADV_DONTNEED)' "$VDIO" \
    && grep -q 'e == ENOSYS' "$VDIO" \
    && grep -q '/dev/kobo_pagecache' "$VDIO" \
    && grep -q 'ioctl(kfd, KOBO_PAGECACHE_DROP, (unsigned long)fd)' "$VDIO" \
    && grep -q 'O_CLOEXEC' "$VDIO"; then
    ok "vdloopdio --drop falls back to KOBO_PAGECACHE_DROP ioctl on ENOSYS"
else
    fail "vdloopdio kobo_pagecache ENOSYS fallback missing"
fi

WOPT=$TOP/tools/kobo/weread-opt/KoboWeReadOpt.java
awk '/^static void \*weread_opt_thread/{copy = 1} copy { print; if ($0 == "}") exit }' \
    "$MADV" > "$T/weread-opt-thread.txt"
awk '/^static void \*other_app_skia_opt_thread/{copy = 1} copy { print; if ($0 == "}") exit }' \
    "$MADV" > "$T/other-app-skia-thread.txt"
if grep -q 'neon_blit16_matches' "$MADV" \
    && grep -qF '_ZTV22SkRGB16_Opaque_Blitter' "$MADV" \
    && grep -qF '_ZTV15SkRGB16_Blitter' "$MADV" \
    && grep -qF '_ZN22SkRGB16_Opaque_Blitter8blitMaskERK6SkMaskRK7SkIRect' "$MADV" \
    && grep -qF '_ZN15SkRGB16_Blitter8blitMaskERK6SkMaskRK7SkIRect' "$MADV" \
    && grep -q 'mprotect' "$MADV" \
    && grep -q 'neonBlit16Ready' "$MADV" \
    && grep -q 'install_neon_blit16' "$T/weread-opt-thread.txt" \
    && grep -q 'install_neon_blit16' "$T/other-app-skia-thread.txt"; then
    ok "NEON_BLIT16 patches RGB16 opaque/translucent vtables via verified mprotect + gates Java reader"
else
    fail "NEON_BLIT16 vtable hooks / bit-exact self-test / both install sites / Java readiness flag missing"
fi

awk '/static final class BookshelfRgb565 implements/{copy = 1} copy { print; if ($0 == "    }") exit }' \
    "$WOPT" > "$T/bookshelf-rgb565.java"
# ActivityInfo.FLAG_HARDWARE_ACCELERATED must be cleared inside apply() BEFORE the
# window-attribute early return, because handleResumeActivity() re-adds the window
# flag from ActivityInfo AFTER onActivityResumed() returns.
info_order_ok=0
if awk '
    /private static void apply\(Activity a\)/ { in_apply = 1 }
    in_apply && /clearActivityHwAccel\(a\);/ && !cleared { cleared = NR }
    in_apply && /if \(lp != null/ && !early { early = NR }
    END { exit !(cleared && early && cleared < early) }
' "$T/bookshelf-rgb565.java"; then
    info_order_ok=1
fi
# onActivityResumed() must re-apply once on the main looper via a weak Activity ref.
resume_repost_ok=0
if awk '
    /onActivityResumed\(final Activity a\)/ { in_resume = 1 }
    in_resume && /WeakReference<Activity>/ { weak = 1 }
    in_resume && /new Handler\(main\)\.post\(/ { posted = 1 }
    END { exit !(weak && posted) }
' "$T/bookshelf-rgb565.java"; then
    resume_repost_ok=1
fi
if grep -q 'WeReadFragmentActivity' "$T/bookshelf-rgb565.java" \
    && grep -q 'ReaderFragmentActivity' "$T/bookshelf-rgb565.java" \
    && grep -q 'neonBlit16Ready' "$T/bookshelf-rgb565.java" \
    && grep -q 'kobo-reader-rgba8888' "$T/bookshelf-rgb565.java" \
    && grep -q 'kobo-rgb565-disabled' "$T/bookshelf-rgb565.java" \
    && grep -Fq 'w.clearFlags(WindowManager.LayoutParams.FLAG_HARDWARE_ACCELERATED);' \
        "$T/bookshelf-rgb565.java" \
    && grep -q 'FLAG_HARDWARE_ACCELERATED' "$T/bookshelf-rgb565.java" \
    && grep -q 'PixelFormat.RGB_565' "$T/bookshelf-rgb565.java" \
    && grep -Fq 'readerEnabled && READER.equals(cn)' "$T/bookshelf-rgb565.java" \
    && grep -Fq 'private static void clearActivityHwAccel(Activity a)' \
        "$T/bookshelf-rgb565.java" \
    && grep -Fq 'findField(Activity.class, "mActivityInfo")' \
        "$T/bookshelf-rgb565.java" \
    && grep -Fq '((ActivityInfo) info).flags &= ~ActivityInfo.FLAG_HARDWARE_ACCELERATED;' \
        "$T/bookshelf-rgb565.java" \
    && grep -Fq 'WeakReference<Activity> ref = new WeakReference<Activity>(a);' \
        "$T/bookshelf-rgb565.java" \
    && grep -Fq 'new Handler(main).post(new Runnable()' "$T/bookshelf-rgb565.java" \
    && [ "$info_order_ok" -eq 1 ] && [ "$resume_repost_ok" -eq 1 ] \
    && grep -q '^import android.content.pm.ActivityInfo;' "$WOPT" \
    && grep -q 'BookshelfRgb565.start(app)' "$WOPT"; then
    ok "BookshelfRgb565 clears ActivityInfo HW-accel before early return + weak main-looper re-apply, RGB_565 via NEON_BLIT16"
else
    fail "BookshelfRgb565 ActivityInfo/mActivityInfo clear ordering, resume re-apply, RGB_565 gate or fallback markers missing"
fi

HOME_JAVA=$TOP/android/packages/VeraHome/src/com/veradroid/home/HomeActivity.java
IME_JAVA=$TOP/android/packages/VeraIME/src/com/veradroid/ime/VeraImeService.java
if grep -q 'lastTrimHeapMs' "$HOME_JAVA" \
    && grep -q 'postDelayed(trimHeapLater, 1500)' "$HOME_JAVA" \
    && grep -q 'removeCallbacks(trimHeapLater)' "$HOME_JAVA" \
    && grep -q '"verahome-trim"' "$HOME_JAVA" \
    && grep -q 'VMRuntime' "$HOME_JAVA" \
    && grep -q 'concurrentGC' "$HOME_JAVA" \
    && grep -q 'trimHeap' "$HOME_JAVA" \
    && grep -q 'Thread.MIN_PRIORITY' "$HOME_JAVA" \
    && grep -q 'scheduleTrimHeap' "$IME_JAVA" \
    && grep -q '"veraime-trim"' "$IME_JAVA" \
    && grep -q 'isInputViewShown()' "$IME_JAVA" \
    && grep -q 'VMRuntime' "$IME_JAVA" \
    && grep -q 'concurrentGC' "$IME_JAVA" \
    && grep -q 'trimHeap' "$IME_JAVA" \
    && grep -q 'Thread.MIN_PRIORITY' "$IME_JAVA"; then
    ok "VeraHome/VeraIME background trim runs daemon VMRuntime concurrentGC + trimHeap (30s throttled)"
else
    fail "VeraHome/VeraIME background VMRuntime trim missing"
fi

# VeraIME idle trim: hidden window schedules a 60s Runnable; shown/destroy cancel
# it, and the Runnable re-checks isInputViewShown() before onTrimMemory.
sed -n '/@Override public void onWindowHidden()/,/^    }$/p' "$IME_JAVA" > "$T/l3a-ime-hidden.java"
sed -n '/@Override public void onWindowShown()/,/^    }$/p' "$IME_JAVA" > "$T/l3a-ime-shown.java"
sed -n '/@Override public void onDestroy()/,/^    }$/p' "$IME_JAVA" > "$T/l3a-ime-destroy.java"
sed -n '/private final Runnable idleTrim = new Runnable()/,/^    };$/p' "$IME_JAVA" > "$T/l3a-ime-idle.java"
if grep -qF 'IDLE_TRIM_DELAY_MS = 60000L' "$IME_JAVA" \
    && grep -qF 'ui.removeCallbacks(idleTrim)' "$T/l3a-ime-hidden.java" \
    && grep -qF 'ui.postDelayed(idleTrim, IDLE_TRIM_DELAY_MS)' "$T/l3a-ime-hidden.java" \
    && grep -qF 'ui.removeCallbacks(idleTrim)' "$T/l3a-ime-shown.java" \
    && grep -qF 'ui.removeCallbacks(idleTrim)' "$T/l3a-ime-destroy.java" \
    && grep -qF '!isInputViewShown()' "$T/l3a-ime-idle.java" \
    && grep -qF 'onTrimMemory(TRIM_MEMORY_UI_HIDDEN)' "$T/l3a-ime-idle.java"; then
    ok "VeraIME 60s idle trim: onWindowHidden schedules, onWindowShown/onDestroy cancel, hidden re-check guarded"
else
    fail "VeraIME 60s idle trim scheduling/cancel or isInputViewShown re-check regressed"
fi

CT=$TOP/host/kobo/boot/lib/container.sh
ps_line=$(grep -n '^    preloaded_slim_mount$' "$CT" | head -1 | cut -d: -f1)
rm_line=$(grep -n 'rm -rf "$W/alarmfix" "$W/onepage" "$W/rgb565" "$W/noaudio"' "$CT" | head -1 | cut -d: -f1)
if grep -Fq 'rm -rf "$W/alarmfix" "$W/onepage" "$W/rgb565" "$W/noaudio"' "$CT" \
    && [ -n "$ps_line" ] && [ -n "$rm_line" ] && [ "$rm_line" -gt "$ps_line" ]; then
    ok "container.sh removes /tmp .so staging copies after bind mounts"
else
    fail "container.sh /tmp staging cleanup missing or placed before mount"
fi

# 18. P0-1/P0-2: VM/zRAM profile, pressure-aware dedup, single-core thread policy,
#     smart MemoryTrim and persistent NEON status marker.
P0_CONF=$TOP/host/kobo/models/libra2.conf
P0_MEM=$TOP/host/kobo/boot/lib/memory.sh
P0_SET=$TOP/host/kobo/boot/lib/settings.sh
P0_WD=$TOP/host/kobo/boot/lib/watchdog.sh
P0_JAVA=$TOP/tools/kobo/weread-opt/KoboWeReadOpt.java

if grep -qx 'VM_SWAPPINESS=100' "$P0_CONF" \
    && grep -qx 'VM_MIN_FREE_KB=16384' "$P0_CONF" \
    && grep -qx 'VM_VFS_CACHE_PRESSURE=120' "$P0_CONF" \
    && grep -qx 'CACHE_DEDUP_S=30' "$P0_CONF" \
    && grep -qx 'CACHE_DEDUP_PRESSURE_S=15' "$P0_CONF" \
    && grep -qx 'CACHE_DEDUP_FREE_KB=28672' "$P0_CONF" \
    && grep -qx 'CACHE_DEDUP_AVAIL_KB=98304' "$P0_CONF" \
    && grep -qx 'CACHE_DEDUP_QUIET_S=5' "$P0_CONF" \
    && grep -qx 'ZRAM_MB=256' "$P0_CONF" \
    && grep -qx 'SQUEEZE_MB=0' "$P0_CONF" \
    && grep -qx 'VM_DIRTY_BG_RATIO=5' "$P0_CONF" \
    && grep -qx 'VM_DIRTY_RATIO=8' "$P0_CONF" \
    && grep -q 'CACHE_DEDUP_PRESSURE_S' "$P0_SET" \
    && grep -q 'CACHE_DEDUP_FREE_KB' "$P0_SET" \
    && grep -q 'CACHE_DEDUP_AVAIL_KB' "$P0_SET" \
    && grep -q 'CACHE_DEDUP_QUIET_S' "$P0_SET" \
    && grep -q 'VM_VFS_CACHE_PRESSURE' "$P0_SET" \
    && grep -qF 'echo 0 > /proc/sys/vm/page-cluster' "$P0_MEM"; then
    ok "P0-1 profile: swappiness=100, min_free=16MB, vfs pressure=120, pressure-aware dedup knobs allowlisted, page-cluster=0"
else
    fail "P0-1 profile: libra2.conf VM/dedup values, settings allowlist or page-cluster=0 regressed"
fi

# Behavioural dedup_tick: fresh page turns defer, pressure shortens the interval,
# ample MemAvailable skips the drop, and the 16 MB emergency floor bypasses the
# quiet window. DEDUP_UPTIME/DEDUP_MEMINFO keep this runnable on the macOS host.
check_dedup_tick() (
    set +eu
    D=$T/dedup; W=$D/w; X=$D/x; VD=$D/vd
    rm -rf "$D"; mkdir -p "$W" "$X" "$VD/bin" || exit 1
    printf '#!/bin/sh\nprintf r >> "%s/runs"\n' "$D" > "$VD/bin/vdloopdio" || exit 1
    chmod 755 "$VD/bin/vdloopdio" || exit 1
    : > "$D/sys.img" || exit 1
    printf '1000.00 1.00\n' > "$D/uptime" || exit 1
    printf 'MemTotal: 495000 kB\nMemFree: 40000 kB\n' > "$D/meminfo" || exit 1
    # macOS stat has no -c; production BusyBox does. Shim the two fields we use.
    if ! stat -c %Y / >/dev/null 2>&1; then
        stat() {
            if [ "$1" = "-c" ] && [ "$2" = "%Y" ]; then command stat -f %m "$3"
            else command stat "$@"; fi
        }
    fi
    SYSTEM_IMG=$D/sys.img
    DEDUP_MEMINFO=$D/meminfo
    DEDUP_UPTIME=$D/uptime
    . "$P0_MEM" || exit 1
    meminfo_set() {
        printf 'MemTotal: 495000 kB\nMemFree: %s kB\nMemAvailable: %s kB\n' "$1" "$2" > "$DEDUP_MEMINFO"
    }
    memfree() { meminfo_set "$1" 0; }
    uptime_set() { printf '%s.00 1.00\n' "$1" > "$DEDUP_UPTIME"; }
    runs() { if [ -f "$D/runs" ]; then wc -c < "$D/runs" | tr -d ' '; else echo 0; fi; }

    # 1. Fresh page turn + comfortable MemFree: defer without consuming the slot.
    touch "$X/lasttouch"
    memfree 40000; uptime_set 1000; DEDUP_LAST_T=900
    dedup_tick
    [ "$(runs)" = 0 ] || exit 1

    # 2. Stale touch + MemFree < 28672: 15s pressure interval gates the drop.
    touch -t 200001010000 "$X/lasttouch"
    memfree 20000; uptime_set 1100; DEDUP_LAST_T=1090
    dedup_tick
    [ "$(runs)" = 0 ] || exit 1
    uptime_set 1106; DEDUP_LAST_T=1090
    dedup_tick
    [ "$(runs)" = 1 ] || exit 1

    # 3. Fresh touch but MemFree < 16384: emergency drops immediately.
    touch "$X/lasttouch"
    memfree 8000; uptime_set 1200; DEDUP_LAST_T=1180
    dedup_tick
    [ "$(runs)" = 2 ] || exit 1

    # 4. Same 16s age without pressure keeps the 30s interval.
    touch -t 200001010000 "$X/lasttouch"
    memfree 100000; uptime_set 1300; DEDUP_LAST_T=1280
    dedup_tick
    [ "$(runs)" = 2 ] || exit 1

    # 5. No lasttouch: fall back to $W/lastinput for the quiet window.
    rm -f "$X/lasttouch"; touch "$W/lastinput"
    memfree 40000; uptime_set 1400; DEDUP_LAST_T=1360
    dedup_tick
    [ "$(runs)" = 2 ] || exit 1

    # 6. Ample MemAvailable (>= 98304) and MemFree above the free floor: skip the
    #    sys.img cache drop even with a stale touch and a long-expired interval.
    touch -t 200001010000 "$X/lasttouch"
    meminfo_set 40000 200000; uptime_set 1500; DEDUP_LAST_T=1400
    dedup_tick
    [ "$(runs)" = 2 ] || exit 1

    # 7. Exactly at the 98304 kB availability floor still skips.
    meminfo_set 30000 98304; uptime_set 1530; DEDUP_LAST_T=1430
    dedup_tick
    [ "$(runs)" = 2 ] || exit 1

    # 8. One kB below the floor is not healthy: the normal interval expires.
    meminfo_set 30000 98303; uptime_set 1560; DEDUP_LAST_T=1460
    dedup_tick
    [ "$(runs)" = 3 ] || exit 1

    # 9. High MemAvailable with MemFree below CACHE_DEDUP_FREE_KB is not healthy:
    #    MemFree 20000 is above the emergency floor, so the stale touch still drops.
    meminfo_set 20000 200000; uptime_set 1590; DEDUP_LAST_T=1490
    dedup_tick
    [ "$(runs)" = 4 ] || exit 1

    # 10. MemFree=0 (unreadable) must not take the healthy-RAM skip even when
    #     MemAvailable is huge: free 0 falls through to the normal path.
    meminfo_set 0 200000; uptime_set 1620; DEDUP_LAST_T=1520
    dedup_tick
    [ "$(runs)" = 5 ] || exit 1

    # 11. Emergency floor is 16384: 16000 bypasses a fresh touch ...
    touch "$X/lasttouch"
    memfree 16000; uptime_set 1650; DEDUP_LAST_T=1550
    dedup_tick
    [ "$(runs)" = 6 ] || exit 1

    # 12. ... while 18000 waits for the quiet window.
    touch "$X/lasttouch"
    memfree 18000; uptime_set 1680; DEDUP_LAST_T=1580
    dedup_tick
    [ "$(runs)" = 6 ] || exit 1

    # 13. CACHE_DEDUP_AVAIL_KB=0 disables the availability skip (drops normally).
    touch -t 200001010000 "$X/lasttouch"
    meminfo_set 40000 200000; uptime_set 1710; DEDUP_LAST_T=1610
    CACHE_DEDUP_AVAIL_KB=0 dedup_tick
    [ "$(runs)" = 7 ] || exit 1

    # 14. A non-numeric availability limit also disables the skip.
    meminfo_set 40000 200000; uptime_set 1740; DEDUP_LAST_T=1640
    CACHE_DEDUP_AVAIL_KB=abc dedup_tick
    [ "$(runs)" = 8 ] || exit 1

    # 15. Restoring a valid limit re-enables the skip.
    meminfo_set 40000 200000; uptime_set 1770; DEDUP_LAST_T=1670
    CACHE_DEDUP_AVAIL_KB=98304 dedup_tick
    [ "$(runs)" = 8 ] || exit 1
    exit 0
)
if check_dedup_tick; then
    ok "P0-1 dedup_tick: fresh-touch defer, 15s pressure interval, 16MB emergency bypass, 96MB MemAvailable skip (0/invalid disables)"
else
    fail "P0-1 dedup_tick quiet guard / pressure interval / availability skip / emergency bypass behavior wrong"
fi

# Behavioural deadline iosched tune/restore. memory.sh is copied with its eMMC
# sysfs prefix redirected into $T so the real scheduler is never touched.
check_deadline_iosched() (
    set +eu
    D=$T/iosched; rm -rf "$D"
    mkdir -p "$D/sys/block/mmcblk0/queue/iosched" "$D/w" "$D/root" || return 1
    sed "s|/sys/block/mmcblk0|$D/sys/block/mmcblk0|g" "$P0_MEM" > "$D/memory.sh" || return 1
    W=$D/w; R=$D/root
    sf=$D/sys/block/mmcblk0/queue/scheduler
    id=$D/sys/block/mmcblk0/queue/iosched
    t() { :; }
    kobo_firmware() { echo test; }
    . "$D/memory.sh" || return 1
    TUNE_VM=
    set_iosched() {
        printf '%s\n' "$1" > "$id/read_expire"
        printf '%s\n' "$2" > "$id/write_expire"
        printf '%s\n' "$3" > "$id/writes_starved"
        printf '%s\n' "$4" > "$id/fifo_batch"
    }

    # 1. cfq -> deadline: save originals once, switch, tune all four knobs.
    printf '[cfq] deadline noop\n' > "$sf"
    set_iosched 6 1000 2 16
    tune_apply 2>/dev/null || return 1
    [ "$(cat "$sf")" = deadline ] || return 1
    [ "$(cat "$id/read_expire")" = 100 ] || return 1
    [ "$(cat "$id/write_expire")" = 5000 ] || return 1
    [ "$(cat "$id/writes_starved")" = 4 ] || return 1
    [ "$(cat "$id/fifo_batch")" = 8 ] || return 1
    [ "$(cat "$W/iosched.state")" = cfq ] || return 1
    grep -qx 'read_expire 6' "$W/iosched.deadline.state" || return 1
    grep -qx 'fifo_batch 16' "$W/iosched.deadline.state" || return 1

    # 2. tune_restore puts deadline's knobs back before the scheduler itself, then
    #    drops both state files.
    tune_restore || return 1
    [ "$(cat "$sf")" = cfq ] || return 1
    [ "$(cat "$id/read_expire")" = 6 ] || return 1
    [ "$(cat "$id/write_expire")" = 1000 ] || return 1
    [ "$(cat "$id/writes_starved")" = 2 ] || return 1
    [ "$(cat "$id/fifo_batch")" = 16 ] || return 1
    [ ! -e "$W/iosched.state" ] && [ ! -e "$W/iosched.deadline.state" ] || return 1

    # 3. Already deadline: no scheduler switch/state, but the knobs are still saved
    #    and tuned; restore leaves the scheduler alone.
    rm -f "$W/iosched.state" "$W/iosched.deadline.state"
    printf 'noop [deadline] cfq\n' > "$sf"
    set_iosched 7 2000 3 17
    tune_apply 2>/dev/null || return 1
    [ ! -e "$W/iosched.state" ] || return 1
    grep -qx 'read_expire 7' "$W/iosched.deadline.state" || return 1
    [ "$(cat "$sf")" = 'noop [deadline] cfq' ] || return 1
    [ "$(cat "$id/read_expire")" = 100 ] || return 1
    tune_restore || return 1
    [ "$(cat "$id/read_expire")" = 7 ] || return 1
    [ "$(cat "$id/fifo_batch")" = 17 ] || return 1
    [ "$(cat "$sf")" = 'noop [deadline] cfq' ] || return 1

    # 4. A tampered state file cannot write unknown keys or non-numeric values.
    rm -f "$W/iosched.state" "$W/iosched.deadline.state"
    set_iosched 9 3000 5 19
    printf 'read_expire abc\n../../evil 123\nbogus 7\nfifo_batch 4x\n' > "$W/iosched.deadline.state"
    tune_restore || return 1
    [ "$(cat "$id/read_expire")" = 9 ] || return 1
    [ "$(cat "$id/fifo_batch")" = 19 ] || return 1
    [ ! -e "$W/iosched.deadline.state" ] || return 1

    # 5. The restore source must restore iosched knobs while the scheduler still
    #    exposes them, i.e. before writing the old scheduler name, and must
    #    whitelist keys/values. tune_apply must log only after a successful write.
    awk '/^tune_restore\(\) \{/,/^\}/' "$D/memory.sh" > "$D/restore.sh"
    _io_knobs=$(grep -n 'iosched.deadline.state' "$D/restore.sh" | head -1 | cut -d: -f1)
    _io_sched=$(grep -n 'cat "$W/iosched.state"' "$D/restore.sh" | head -1 | cut -d: -f1)
    [ -n "$_io_knobs" ] && [ -n "$_io_sched" ] && [ "$_io_knobs" -lt "$_io_sched" ] || return 1
    grep -qF 'case "$k" in read_expire|write_expire|writes_starved|fifo_batch) ;; *) continue ;; esac' \
        "$D/restore.sh" || return 1
    grep -qF "case \"\$v\" in ''|*[!0-9]*) continue ;; esac" "$D/restore.sh" || return 1
    grep -qF '_ta_ok=1' "$P0_MEM" || return 1
    grep -qF '[ "$_ta_ok" = 1 ] && t "io: deadline iosched' "$P0_MEM" || return 1
    exit 0
)
if check_deadline_iosched; then
    ok "P0-1 io: deadline scheduler saves/tunes read_expire=100 write_expire=5000 writes_starved=4 fifo_batch=8 and restores before scheduler"
else
    fail "P0-1 io: deadline iosched tune/restore or already-deadline state handling wrong"
fi

if awk '
    /if \[ \$\(\(_wt % 2\)\) -eq 0 \]; then$/ { inblk = 1; next }
    inblk && /^            fi$/ { inblk = 0; next }
    inblk && /dedup_tick/ { inside = 1 }
    inblk && /compile_watch/ { cw = 1 }
    inblk && /appslim_tick/ { at = 1 }
    /^            type dedup_tick >\/dev\/null 2>&1 && dedup_tick$/ { outside = 1 }
    END { exit !(outside && !inside && cw && at) }
' "$P0_WD"; then
    ok "P0-1 watchdog: dedup_tick runs every 30s awake tick; compile_watch/appslim_tick stay on the 60s block"
else
    fail "P0-1 watchdog: dedup_tick still inside _wt % 2 or compile/appslim moved out"
fi

awk '/^static void tune_weread_threads\(void\)/,/^}/' "$TOP/tools/kobo/libkobo_madvise.c" > "$T/p0-tune.c"
p0_nice_for() {
    awk -v pat="$1" '
        index($0, pat) { found = 1 }
        found && /setpriority\(PRIO_PROCESS, tid, -?[0-9]+\)/ {
            s = $0
            sub(/.*setpriority\(PRIO_PROCESS, tid, /, "", s)
            sub(/\).*/, "", s)
            print s
            exit
        }
    ' "$T/p0-tune.c"
}
if [ "$(p0_nice_for 'str_starts(comm, "autoflush")')" = 19 ] \
    && [ "$(p0_nice_for 'str_starts(comm, "BuglyThread")')" = 19 ] \
    && [ "$(p0_nice_for 'str_starts(comm, "BUGLY_")')" = 19 ] \
    && [ "$(p0_nice_for 'str_starts(comm, "WRTimeReport")')" = 19 ] \
    && [ "$(p0_nice_for 'str_starts(comm, "RMonitor")')" = 19 ] \
    && [ "$(p0_nice_for 'str_starts(comm, "Beacon")')" = 19 ] \
    && [ "$(p0_nice_for 'str_starts(comm, "TPNS")')" = 19 ] \
    && [ "$(p0_nice_for 'str_starts(comm, "Profile Saver")')" = 15 ] \
    && [ "$(p0_nice_for 'str_starts(comm, "glide-")')" = 14 ] \
    && [ "$(p0_nice_for 'str_starts(comm, "WRNetworkPool")')" = 12 ] \
    && [ "$(p0_nice_for 'str_starts(comm, "MPool")')" = 12 ] \
    && [ "$(p0_nice_for 'str_starts(comm, "OkHttp")')" = 12 ] \
    && [ "$(p0_nice_for 'str_starts(comm, "RxIoScheduler")')" = 12 ] \
    && [ "$(p0_nice_for 'str_starts(comm, "RxComputation")')" = 12 ] \
    && [ "$(p0_nice_for 'str_starts(comm, "WRLowPriorityPo")')" = 12 ] \
    && [ "$(p0_nice_for 'str_starts(comm, "WRCommonPool")')" = 6 ] \
    && [ "$(p0_nice_for 'str_starts(comm, "TypeSetting")')" = 1 ] \
    && grep -qF 'int step = (ticks < 20) ? 2 : (ticks < 60) ? 10 : 30;' "$TOP/tools/kobo/libkobo_madvise.c" \
    && grep -qF 'get_sfid(e, opt_cls, "neonBlitReady", "Z")' "$TOP/tools/kobo/libkobo_madvise.c" \
    && grep -qF '__atomic_store_n(&neon_blit_installed, 1, __ATOMIC_RELEASE);' "$TOP/tools/kobo/libkobo_madvise.c"; then
    ok "P0-2 native policy: glide=14, network/Rx=12, WRCommonPool=6, TypeSetting=1, 30s refresh, neonBlitReady published"
else
    fail "P0-2 native thread policy / refresh interval / neonBlitReady plumbing wrong"
fi
if awk '/^static void lower_seg_worker_priorities\(void\)/,/^}/' "$TOP/tools/kobo/libkobo_madvise.c" \
    | grep -q 'setpriority(PRIO_PROCESS, tid, 12)' \
    && awk '/^static void lower_seg_worker_priorities\(void\)/,/^}/' "$TOP/tools/kobo/libkobo_madvise.c" \
    | grep -q 'str_starts(comm, "Binder:")' \
    && awk '/^static void lower_seg_worker_priorities\(void\)/,/^}/' "$TOP/tools/kobo/libkobo_madvise.c" \
    | grep -q 'str_starts(comm, "HeapTaskDaemon")'; then
    ok "P0-2 :seg policy untouched: workers nice 12, Binder/GC threads skipped"
else
    fail "P0-2 :seg worker policy or Binder/GC guard regressed"
fi

awk '/static final class OpenBoost implements/{copy = 1} copy { print; if ($0 == "    }") exit }' \
    "$P0_JAVA" > "$T/p0-openboost.java"
if grep -q 'public static volatile boolean neonBlitReady;' "$P0_JAVA" \
    && grep -qF 'new File(app.getFilesDir(), "kobo-neon.status")' "$P0_JAVA" \
    && grep -qF 'new File(app.getFilesDir(), "kobo-neon.status.tmp")' "$P0_JAVA" \
    && grep -q 'renameTo' "$P0_JAVA" \
    && grep -qF 'postDelayed' "$P0_JAVA" \
    && grep -qF '}, 1500);' "$P0_JAVA" \
    && grep -qF '"pid=" + Process.myPid()' "$P0_JAVA" \
    && grep -qF 'NEON_BLIT=" + (neonBlitReady ? 1 : 0)' "$P0_JAVA" \
    && grep -qF 'NEON_BLIT16=" + (neonBlit16Ready ? 1 : 0)' "$P0_JAVA" \
    && grep -qF 'TOUCH_QUIET_MS = 15000' "$P0_JAVA" \
    && grep -qF 'MAIN_RSS_HIGH_KB = 195 * 1024' "$P0_JAVA" \
    && grep -qF 'MAIN_RSS_AVAIL_MAX_KB = 175 * 1024' "$P0_JAVA" \
    && grep -qF 'MAIN_RSS_AVAIL_MAX_KB && rss > MAIN_RSS_HIGH_KB' "$P0_JAVA" \
    && grep -qF 'HEAP_EMERGENCY_KB = 60 * 1024' "$P0_JAVA" \
    && grep -qF 'APP_BELOW_KB = 75 * 1024' "$P0_JAVA"; then
    ok "P0-2 Java: persistent kobo-neon.status marker + 15s quiet window + bounded RSS trigger"
else
    fail "P0-2 Java: NEON marker, MemoryTrim constants or periodic trigger regressed"
fi
# P0-3: speed/stability profile values and the P1 MemoryTrim guards that use them.
P03_CONF=$TOP/host/kobo/models/libra2.conf
P03_JAVA=$TOP/tools/kobo/weread-opt/KoboWeReadOpt.java
if grep -qx 'VM_SWAPPINESS=100' "$P03_CONF" \
    && grep -qx 'READAHEAD_KB=64' "$P03_CONF" \
    && grep -qx 'BOOST_MS=2000' "$P03_CONF" \
    && grep -qx 'WEREAD_HEAP_MAXFREE=12m' "$P03_CONF" \
    && grep -q 'ACTIVE_TRIM_AVAIL_KB' "$P03_JAVA" \
    && grep -q 'ACTIVE_TRIM_RSS_KB' "$P03_JAVA" \
    && grep -q 'REVIEW_RETURN_RSS_KB' "$P03_JAVA" \
    && grep -q 'landingOverReader' "$P03_JAVA" \
    && grep -q 'tryClearGlideMemory' "$P03_JAVA" \
    && grep -q 'pruneWeReadLogs' "$P03_JAVA" \
    && grep -q 'Os.ftruncate' "$P03_JAVA" \
    && grep -q 'O_NOFOLLOW' "$P03_JAVA" \
    && ! grep -q 'pruneImageCache' "$P03_JAVA" \
    && sed -n '/private static void pruneWeReadLogs(Application app)/,/^        }$/p' "$P03_JAVA" | grep -q 'Os.lstat'; then
    ok "P0-3 profile: swappiness=100, readahead=64, boost=2000ms, maxfree=12m; MemoryTrim active/review/log-prune guards present"
else
    fail "P0-3 profile or MemoryTrim active-reading/review-return/log-prune guards regressed"
fi

# Review return must not read /proc on the UI thread. The outer worker gates the
# delayed trim, then ONE main-thread runnable re-checks the reader generation,
# clears Glide synchronously, and only then starts the GC/trim daemon.
awk '/^        @Override public void onActivityStopped\(Activity a\) \{$/ { on = 1 }
     on { print; if ($0 == "        }") exit }' "$P03_JAVA" > "$T/l3a-review-stopped.java"
awk '/new Thread\(new Runnable\(\)/ { exit } { print }' \
    "$T/l3a-review-stopped.java" > "$T/l3a-review-ui.java"
_l3a_ui=$T/l3a-review-ui.java
_l3a_full=$T/l3a-review-stopped.java
_l3a_gen=$(grep -n 'final int gen = readerGeneration;' "$_l3a_ui" | head -1 | cut -d: -f1)
_l3a_rv=$(grep -n 'reviewTrim = new Runnable()' "$_l3a_ui" | head -1 | cut -d: -f1)
_l3a_post=$(grep -n 'main.post(new Runnable()' "$_l3a_full" | head -1 | cut -d: -f1)
_l3a_lrt=$(grep -n 'lastReviewTrim = SystemClock.uptimeMillis();' "$_l3a_full" | head -1 | cut -d: -f1)
_l3a_clear=$(grep -n 'tryClearGlideMemory(app);' "$_l3a_full" | head -1 | cut -d: -f1)
_l3a_gcdecl=$(grep -n 'Thread gc = new Thread(new Runnable()' "$_l3a_full" | head -1 | cut -d: -f1)
_l3a_gcstart=$(grep -n 'gc.start();' "$_l3a_full" | head -1 | cut -d: -f1)
_l3a_trim=$(grep -n 'trimHeapReview(avail);' "$_l3a_full" | head -1 | cut -d: -f1)
_l3a_genchecks=$(grep -cF 'readerGeneration != gen' "$_l3a_full" || true)
_l3a_posts=$(grep -cF 'main.post(new Runnable()' "$_l3a_full" || true)
if grep -qF 'REVIEW_RETURN_RSS_KB = 205 * 1024' "$P03_JAVA" \
    && grep -qF 'REVIEW_RETURN_AVAIL_KB = 140 * 1024' "$P03_JAVA" \
    && grep -qF 'now - lastReviewTrim < REVIEW_TRIM_EVERY_MS' "$_l3a_ui" \
    && grep -qF 'if (reviewTrim != null) return;' "$_l3a_ui" \
    && grep -qF 'final int gen = readerGeneration;' "$_l3a_ui" \
    && [ -n "$_l3a_gen" ] && [ -n "$_l3a_rv" ] && [ "$_l3a_gen" -lt "$_l3a_rv" ] \
    && ! grep -qF 'readSelfRssKb()' "$_l3a_ui" \
    && ! grep -qF 'readMemAvailableKb()' "$_l3a_ui" \
    && ! grep -qF 'tryClearGlideMemory(app)' "$_l3a_ui" \
    && grep -qF 'readSelfRssKb()' "$_l3a_full" \
    && grep -qF 'readMemAvailableKb()' "$_l3a_full" \
    && grep -qF 'openReaders <= 0' "$_l3a_full" \
    && grep -qF 'recentlyTouched(REVIEW_QUIET_MS)' "$_l3a_full" \
    && [ "$_l3a_genchecks" -ge 2 ] \
    && [ "$_l3a_posts" -eq 1 ] \
    && [ -n "$_l3a_post" ] && [ -n "$_l3a_lrt" ] && [ -n "$_l3a_clear" ] \
    && [ -n "$_l3a_gcdecl" ] && [ -n "$_l3a_gcstart" ] && [ -n "$_l3a_trim" ] \
    && [ "$_l3a_post" -lt "$_l3a_lrt" ] && [ "$_l3a_lrt" -lt "$_l3a_clear" ] \
    && [ "$_l3a_clear" -lt "$_l3a_gcdecl" ] && [ "$_l3a_gcdecl" -lt "$_l3a_trim" ] \
    && [ "$_l3a_trim" -lt "$_l3a_gcstart" ] \
    && grep -qF '"kobo-review-trim"' "$_l3a_full" \
    && grep -qF 'kobo-review-trim-gc' "$_l3a_full" \
    && grep -qF 'gc.setDaemon(true);' "$_l3a_full" \
    && grep -qF 'gc.setPriority(Thread.MIN_PRIORITY);' "$_l3a_full"; then
    ok "P0-3 Java: review return gates on readerGeneration, clears Glide on main, then starts kobo-review-trim-gc; 205MB trigger"
else
    fail "P0-3 Java: review-return gen race, Glide-before-GC ordering, or 205MB/140MB gate regressed"
fi

if grep -qF 'applyPoolNice(6, 12, 14)' "$T/p0-openboost.java" \
    && grep -qF 'applyPoolNice(12, 16, 16)' "$T/p0-openboost.java" \
    && grep -qF 'startsWith("glide-")' "$T/p0-openboost.java" \
    && grep -qF 'Process.setThreadPriority(tid, glideNice)' "$T/p0-openboost.java" \
    && grep -qF 'startsWith("WRLowPriorityPo")' "$T/p0-openboost.java" \
    && grep -qF 'startsWith("RxComputation") || comm.startsWith("RxIoScheduler")' "$T/p0-openboost.java" \
    && grep -qF 'comm.startsWith("autoflush")' "$T/p0-openboost.java" \
    && grep -qF 'comm.startsWith("Bugly-")' "$T/p0-openboost.java" \
    && grep -qF 'comm.startsWith("BuglyThread")' "$T/p0-openboost.java" \
    && grep -qF 'comm.startsWith("BUGLY_")' "$T/p0-openboost.java" \
    && grep -qF 'comm.startsWith("WRTimeReport")' "$T/p0-openboost.java" \
    && grep -qF 'comm.startsWith("RMonitor")' "$T/p0-openboost.java" \
    && grep -qF 'comm.startsWith("Beacon")' "$T/p0-openboost.java" \
    && grep -qF 'comm.startsWith("TPNS")' "$T/p0-openboost.java"; then
    ok "P0-2 OpenBoost: restore/boost match native policy (glide 14/16, pools 12/16, WRCommonPool 6/12, telemetry 19)"
else
    fail "P0-2 OpenBoost pool priorities not aligned with native tune_weread_threads"
fi

# 19. P1-1 / P1-2 / P2-1 regression: :seg ART/JIT cap, HWC 1.2 planeAlpha + reject counters,
#     and the NetlinkListener log silence.
P11_MADV=$TOP/tools/kobo/libkobo_madvise.c
P11_JAVA=$TOP/tools/kobo/weread-opt/KoboWeReadOpt.java
P12_HWC=$TOP/android/hwcomposer/hwc_kindle.c
P12_DEPLOY=$TOP/tools/kobo/deploy-kobo.sh
P12_BUILD=$TOP/tools/kobo/build-kobo-bin.sh

p11_ok=1
grep -q '^static int is_weread_seg_proc(void)' "$P11_MADV" || p11_ok=0
for needle in \
    '"dalvik.vm.heapminfree")) setting = seg ? "4m" : "10m";' \
    '"dalvik.vm.heapmaxfree")) setting = seg ? "8m" : "12m";' \
    '"dalvik.vm.heaptargetutilization")) setting = seg ? "0.78" : "0.70";' \
    '"dalvik.vm.heapgrowthlimit")) setting = seg ? "56m" : "96m";' \
    '"dalvik.vm.jitinitialsize")) setting = seg ? "128K" : "256K";' \
    '"dalvik.vm.jitmaxsize")) setting = seg ? "2M" : "8M";' \
    'heap[0xec / 4] == (192u << 20)' \
    'heap[0xf0 / 4] == (96u << 20)' \
    'heap[0xf0 / 4] == (64u << 20)' \
    'heap[0xf0 / 4] == (128u << 20)' \
    'heap[0xf0 / 4] == (56u << 20)' \
    'uint32_t minfree = (is_main ? 10u : 4u) << 20;' \
    'uint32_t maxfree = (is_main ? 12u : 8u) << 20;' \
    'float util = is_main ? 0.70f : 0.78f;' \
    'heap[0x2d8 / 4] = minfree;' \
    'heap[0x2dc / 4] = maxfree;' \
    'if (!is_main && heap[0xf0 / 4] > (56u << 20)) heap[0xf0 / 4] = 56u << 20;' \
    'growth=%um' \
    'str_starts(comm, "Binder:")'; do
    grep -Fq "$needle" "$P11_MADV" || p11_ok=0
done
if [ "$p11_ok" -eq 1 ]; then
    ok "P1-1 native: :seg 56m cap / 4m-8m / 0.78 / 2M JIT, main 96m/10m-12m/0.70, Binder/GC guard kept"
else
    fail "P1-1 native: :seg ART property/heap override or thread guard regressed"
fi

seg_init="$T/p11-seg-init.java"
awk '/OPT_INIT proc=seg/{f=1} f{print} f && $0 == "        }"{exit}' "$P11_JAVA" > "$seg_init"
if grep -Fq 'SegDictRelease.start(app);' "$seg_init" \
    && grep -Fq 'RMonitorStopper.start(app);' "$seg_init" \
    && grep -Fq 'MemoryTrim.start(app, false);' "$seg_init"; then
    ok "P1-1 Java: :seg init wires SegDictRelease + RMonitorStopper + MemoryTrim(seg)"
else
    fail "P1-1 Java: :seg init missing RMonitorStopper/SegDictRelease/MemoryTrim wiring"
fi

if grep -Fq 'kobo-segprestart-enabled' "$P11_JAVA" \
    && grep -Fq 'kobo-segprestart-disabled' "$P11_JAVA" \
    && grep -Fq 'SEG_PRESTART skipped=default_off' "$P11_JAVA" \
    && grep -Fq 'app.startService(intent)' "$P11_JAVA"; then
    ok "P1-1 Java: SegPrestart default-off (opt-in marker) with startService body kept"
else
    fail "P1-1 Java: SegPrestart default-off policy or opt-in body regressed"
fi

if grep -Fq 'START_DELAY_MS = 5000' "$P11_JAVA" \
    && grep -Fq 'POLL_LOADED_MS = 1500' "$P11_JAVA" \
    && grep -Fq 'POLL_IDLE_MS = 5000' "$P11_JAVA" \
    && grep -Fq 'IDLE_CHECKS_NEEDED = 2' "$P11_JAVA" \
    && grep -Fq 'idleChecks + 1 >= IDLE_CHECKS_NEEDED' "$P11_JAVA" \
    && grep -Fq 'return s == null && !segBusy;' "$P11_JAVA" \
    && grep -Fq 'SEG_DICT nulled' "$P11_JAVA" \
    && grep -Fq 'IDLE_EXIT_MS = 45000' "$P11_JAVA" \
    && grep -Fq 'IDLE_EXIT_MIN_OOM_ADJ = 900' "$P11_JAVA" \
    && grep -Fq 'readSelfOomScoreAdj' "$P11_JAVA" \
    && grep -Fq 'kobo-segexit-disabled' "$P11_JAVA" \
    && grep -Fq 'Process.killProcess(Process.myPid())' "$P11_JAVA"; then
    ok "P1-1 Java: SegDictRelease 2nd-poll fast null (s==null guard) + main-looper 45s/oom900 SEG_IDLE_EXIT"
else
    fail "P1-1 Java: SegDictRelease fast null, null safety or idle-exit guard regressed"
fi

if grep -Fq 'SEG_HEAP_BELOW_KB = 90 * 1024' "$P11_JAVA" \
    && grep -Fq 'SEG_RSS_HIGH_KB = 85 * 1024' "$P11_JAVA" \
    && grep -Fq 'avail < SEG_HEAP_BELOW_KB' "$P11_JAVA" \
    && grep -Fq 'rss > SEG_RSS_HIGH_KB && !recentlyTouched(10000)' "$P11_JAVA" \
    && grep -Fq 'emergency || !SegDictRelease.isBusy()' "$P11_JAVA"; then
    ok "P1-1 Java: :seg MemoryTrim 90 MiB heap / 85 MiB RSS thresholds + dict-busy guard"
else
    fail "P1-1 Java: :seg MemoryTrim thresholds or SegDictRelease.isBusy guard regressed"
fi

if grep -q 'private static int readMemAvailableKb()' "$HOME_JAVA" \
    && grep -Fq 'availKb > 0 && availKb < 92160' "$HOME_JAVA" \
    && grep -Fq 'usedKb >= 4096' "$HOME_JAVA" \
    && grep -q 'private static int readMemAvailableKb()' "$IME_JAVA" \
    && grep -Fq 'level >= TRIM_MEMORY_RUNNING_CRITICAL || (availKb > 0 && availKb < 112640)' "$IME_JAVA" \
    && grep -Fq 'usedKb >= 6144' "$IME_JAVA" \
    && grep -q 'scheduleTrimHeap(level)' "$IME_JAVA"; then
    ok "P1-1 VeraHome/VeraIME: explicit GC gated on MemAvailable (90/110 MiB) and own heap (4/6 MiB)"
else
    fail "P1-1 VeraHome/VeraIME memory-pressure GC gating missing"
fi

p12_ok=1
for needle in \
    'HWC_DEVICE_API_VERSION_1_2' \
    '#define KFB_API11' \
    'n_rej_skip, n_rej_scale, n_rej_xform, n_rej_blend' \
    'n_rej_alpha, n_rej_fmt, n_rej_handle, n_rej_layers, n_rej_crop' \
    ', rej(skip=%lu scale=%lu xform=%lu blend=%lu alpha=%lu fmt=%lu handle=%lu layers=%lu crop=%lu)' \
    'HWC_BLENDING_COVERAGE' \
    'l->planeAlpha == 255' \
    'pa == 255' \
    'blend_coverage_row' \
    'blend565_pa_row'; do
    grep -Fq "$needle" "$P12_HWC" || p12_ok=0
done
grep -Fq 'HWC_DEVICE_API_VERSION_1_2' "$TOP/tests/hwc/include/hardware/hwcomposer.h" || p12_ok=0
grep -q 'planeAlpha' "$TOP/tests/hwc/run.c" || p12_ok=0
grep -q 'COVERAGE' "$TOP/tests/hwc/run.c" || p12_ok=0
grep -q 'rej(skip=' "$TOP/tests/hwc/run.c" || p12_ok=0
if [ "$p12_ok" -eq 1 ]; then
    ok "P1-2 HWC source/tests: 1.2 planeAlpha + COVERAGE + RGB565 PREMULT + rej() counters + rollback knob"
else
    fail "P1-2 HWC source or host unit tests missing 1.2/reject coverage"
fi
legacy_line=$(grep -n 'LEGACY_DIR/bin/hwcomposer.kindle.so' "$P12_DEPLOY" | head -1 | cut -d: -f1)
bin_line=$(grep -n '\$BIN_DIR/hwcomposer.kindle.so' "$P12_DEPLOY" | tail -1 | cut -d: -f1)
if [ -n "$legacy_line" ] && [ -n "$bin_line" ] && [ "$bin_line" -gt "$legacy_line" ] \
    && grep -Fq 'HWC_HDR=${HWC_HDR:-${AOSP_HDR:-}}' "$P12_BUILD"; then
    ok "P1-2 build/deploy: AOSP_HDR alone builds HWC; \$BIN_DIR module overrides the legacy fallback"
else
    fail "P1-2 build/deploy: HWC_HDR default or \$BIN_DIR/hwcomposer.kindle.so priority missing"
fi

if grep -Fq '_prop log.tag.NetlinkListener S' "$P0_MEM" \
    && grep -Fq "adb_sh 'setprop log.tag.NetlinkListener S'" "$AFTER"; then
    ok "P2-1: NetlinkListener=S written to build.prop and re-applied every boot"
else
    fail "P2-1: NetlinkListener log.tag silence missing from memory.sh/afterboot.sh"
fi
check_netlink_silence() (
    set +eu
    . "$TOP/host/kobo/models/libra2.conf" || exit 1
    . "$TOP/host/kobo/boot/lib/memory.sh" || exit 1
    R="$T/netlink-rootfs"
    mkdir -p "$R/system" || exit 1
    : > "$R/system/build.prop" || exit 1
    t() { :; }
    heap_fix
    grep -Fxq 'log.tag.NetlinkListener=S' "$R/system/build.prop" &&
        ! grep -q '^log.tag.NetlinkListener= ' "$R/system/build.prop"
)
if check_netlink_silence; then
    ok "P2-1 behavioural: heap_fix writes log.tag.NetlinkListener=S once to a clean build.prop"
else
    fail "P2-1 behavioural: heap_fix did not write the NetlinkListener tag"
fi

# --- Kobo Libra 2 rev B (BD71828 PMIC + AW99703 frontlight) regressions ---

# 1. Generic key-device discovery: gpio-keys + BD71828 pwrkey, never the touch
#    panel, accelerometer, USB/BT keyboards or our own uinput device.
check_input_keydevs() (
    SYS=$T/input-sys
    rm -rf "$SYS"
    mk_input() { # $1=index $2=name $3=bustype $4=event-node $5=key-bitmap [$6=sw-bitmap]
        d="$SYS/input$1"
        mkdir -p "$d/id" "$d/capabilities" || exit 1
        printf '%s\n' "$2" > "$d/name" || exit 1
        printf '%s\n' "$3" > "$d/id/bustype" || exit 1
        : > "$d/$4" || exit 1
        printf '%s\n' "$5" > "$d/capabilities/key" || exit 1
        if [ -n "${6:-}" ]; then
            printf '%s\n' "$6" > "$d/capabilities/sw" || exit 1
        fi
    }
    mk_input 0 "Elan Touchscreen" 0018 event0 "400 0 0 0 0 0 0 0 0 0 0"
    mk_input 1 "kx122-accel" 0018 event1 "0"
    mk_input 2 "P15USB30216C" 0018 event2 "0" "22"
    mk_input 3 "gpio-keys" 0019 event3 "6 0 0 0 0 8000000 0"
    mk_input 4 "bd71828-pwrkey" 0019 event4 "100000 0 0 0"
    mk_input 5 "Bluetooth Keyboard" 0005 event5 "100000 0 0 0"
    mk_input 6 "veradroid-keys" 0006 event6 "100000 0 0 0"
    . "$TOP/host/kobo/boot/lib/input.sh" || exit 1
    set -- $(INPUT_SYS="$SYS" input_keydevs /dev/input/event0)
    [ "$#" -eq 2 ] && [ "$1" = /dev/input/event3 ] && [ "$2" = /dev/input/event4 ] || exit 1
    # Capability-bit path for non-gpio-keys names: KEY_H (35) and KEY_F1 (59),
    # PageUp/PageDown (193/194) and SW_LID (0). A USB keyboard stays excluded,
    # and P15USB30216C's sw=22 must not match SW_LID (bit 0 is clear).
    mk_input 7 "hall-keyh" 0019 event7 "8 0" "0"
    mk_input 8 "hall-lid" 0019 event8 "0" "1"
    mk_input 9 "kobo-caps" 0019 event9 "6 0 0 0 0 8000000 0" "0"
    mk_input 10 "USB Keyboard" 0003 event10 "100000 0 0 0" "0"
    set -- $(INPUT_SYS="$SYS" input_keydevs /dev/input/event0)
    [ "$#" -eq 5 ] && [ "$1" = /dev/input/event3 ] && [ "$2" = /dev/input/event4 ] \
        && [ "$3" = /dev/input/event7 ] && [ "$4" = /dev/input/event8 ] \
        && [ "$5" = /dev/input/event9 ]
)
if check_input_keydevs; then
    ok "rev B input_keydevs: gpio-keys + bd71828-pwrkey + KEY_H/SW_LID selected, touch/USB/BT/virtual excluded, capability bits honoured"
else
    fail "rev B input_keydevs did not select KEY_H/SW_LID and pwrkey while excluding touch/USB/BT/virtual (or bit tests regressed)"
fi

# 2. Generic wake IRQ matching (BD71828 pwrkey counted, parent PMIC/RTC not) and
#    RTC wakeup toggling across every rtcN in a mocked sysfs.
check_wake_irq_and_rtc() (
    IRQ=$T/wake-interrupts
    cat > "$IRQ" <<'EOF'
           CPU0       CPU1
 32:         10         20  gpio-keys  1  Power
 33:          5          6  gpio-keys  2  Hall
 34:          7          8  gpio-keys  3  PageUp
 35:          9         10  gpio-keys  4  PageDown
 36:         11         12  bd71828-pwrkey
 37:        100        200  bd71828
 38:         13         14  ricoh619
 39:          1          2  bd71828-rtc
 40:          3          4  BD71828-PWRKEY
 41:          2          3  gpio-keys  hall
 42:          6          7  gpio-keys  hall_sensor
EOF
    . "$TOP/host/kobo/boot/lib/sleep.sh" || exit 1
    [ "$(WAKE_INTERRUPTS="$IRQ" kobo_wake_irq_sum)" = 53 ] || exit 1
    [ "$(WAKE_INTERRUPTS="$IRQ" kobo_wake_irq_sum 1)" = 53 ] || exit 1
    # HALL_COVER=0: Hall / hall / hall_sensor (5+2+6) are excluded from the wake accounting.
    [ "$(WAKE_INTERRUPTS="$IRQ" kobo_wake_irq_sum 0)" = 40 ] || exit 1
    printf ' 50: 9 0 gpio-keys Hall\n 51: 4 0 gpio-keys lid\n 52: 6 0 gpio-keys Power\n' > "$IRQ.hall"
    [ "$(WAKE_INTERRUPTS="$IRQ.hall" kobo_wake_irq_sum 1)" = 19 ] || exit 1
    [ "$(WAKE_INTERRUPTS="$IRQ.hall" kobo_wake_irq_sum 0)" = 6 ] || exit 1

    RTC=$T/rtc-sys
    rm -rf "$RTC"
    for n in 0 1; do
        mkdir -p "$RTC/rtc$n/device/power" || exit 1
        printf '999\n' > "$RTC/rtc$n/wakealarm" || exit 1
        printf 'old\n' > "$RTC/rtc$n/device/power/wakeup" || exit 1
    done
    RTC_SYS="$RTC" kobo_rtc_wakeup_set disabled || exit 1
    for n in 0 1; do
        [ "$(cat "$RTC/rtc$n/wakealarm")" = 0 ] || exit 1
        [ "$(cat "$RTC/rtc$n/device/power/wakeup")" = disabled ] || exit 1
    done
    RTC_SYS="$RTC" kobo_rtc_wakeup_set enabled || exit 1
    for n in 0 1; do
        [ "$(cat "$RTC/rtc$n/device/power/wakeup")" = enabled ] || exit 1
    done
)
if check_wake_irq_and_rtc; then
    ok "rev B wake IRQ sum matches pwrkey/Power/Hall/hall_sensor/page keys only (HALL_COVER=0 excludes Hall/lid); RTC wakeup toggles all rtcN nodes"
else
    fail "rev B wake IRQ classification (HALL_COVER gating) or generic RTC wakeup handling regressed"
fi

# 3. Rev B HAL: AW99703 warmth node and bd71827_bat/bd71827_ac fallbacks.
check_kobo_revb() (
    C=$T/kobo-revb
    rm -rf "$C"
    mkdir -p "$C/backlight/mxc_msp430.0" "$C/leds/aw99703-bl_FL1" \
             "$C/power_supply/bd71827_bat" "$C/power_supply/bd71827_ac" || exit 1
    printf '40\n' > "$C/backlight/mxc_msp430.0/brightness" || exit 1
    printf '10\n' > "$C/leds/aw99703-bl_FL1/color" || exit 1
    printf '77\n' > "$C/power_supply/bd71827_bat/capacity" || exit 1
    printf 'Battery\n' > "$C/power_supply/bd71827_bat/type" || exit 1
    printf 'Charging\n' > "$C/power_supply/bd71827_bat/status" || exit 1
    printf 'Mains\n' > "$C/power_supply/bd71827_ac/type" || exit 1
    printf '1\n' > "$C/power_supply/bd71827_ac/online" || exit 1
    KOBO_SYS_CLASS=$C
    unset KOBO_PS_DIR KOBO_BL_COLOR KOBO_BL_BRIGHT
    export KOBO_SYS_CLASS
    . "$TOP/host/kobo/boot/lib/kobo.sh" || exit 1
    [ "$KOBO_BL_COLOR" = "$C/leds/aw99703-bl_FL1/color" ] || exit 1
    kobo_has_warmth || exit 1
    [ "$(kobo_light_get)" = 40 ] || exit 1
    [ "$(kobo_battery)" = 77 ] || exit 1
    kobo_charge_status || exit 1
    kobo_is_charging || exit 1
    kobo_ext_power || exit 1
    kobo_warmth_set 12 || exit 1
    [ "$(cat "$KOBO_BL_COLOR")" = 5 ] || exit 1
    [ "$(kobo_warmth_get)" = 12 ] || exit 1
    kobo_warmth_set 24 || exit 1
    [ "$(cat "$KOBO_BL_COLOR")" = 0 ] || exit 1
    [ "$(kobo_warmth_get)" = 24 ] || exit 1
    # No Mains/USB online: ext_power falls back to the generic Battery status.
    printf '0\n' > "$C/power_supply/bd71827_ac/online" || exit 1
    kobo_ext_power || exit 1
    printf 'Discharging\n' > "$C/power_supply/bd71827_bat/status" || exit 1
    if kobo_ext_power || kobo_is_charging; then exit 1; fi
    exit 0
)
if check_kobo_revb; then
    ok "rev B kobo.sh: AW99703 warmth round-trip + bd71827_bat/ac capacity/charging/ext-power"
else
    fail "rev B kobo.sh warmth or generic power_supply fallback regressed"
fi

# 4. diag_export must not run the adb_sh shell function through vd_timeout and
#    must capture input/IRQ/sysfs hardware state.
diag_body=$(awk '/^diag_export\(\)/{f=1} f{print} f&&/^}/{exit}' "$TOP/host/kobo/boot/lib/watchdog.sh")
wd_ok=1
printf '%s\n' "$diag_body" | grep -Eq 'vd_timeout[[:space:]]+[0-9]+[[:space:]]+sh[[:space:]]+"\$VD/boot/ashell\.sh"' || wd_ok=0
printf '%s\n' "$diag_body" | grep -q 'input-devices.txt' || wd_ok=0
printf '%s\n' "$diag_body" | grep -q 'interrupts.txt' || wd_ok=0
printf '%s\n' "$diag_body" | grep -q 'sysfs-hw.txt' || wd_ok=0
if printf '%s\n' "$diag_body" | grep -Eq 'vd_timeout[[:space:]]+[0-9]+[[:space:]]+adb_sh'; then wd_ok=0; fi
if [ "$wd_ok" -eq 1 ]; then
    ok "watchdog diag_export: ashell.sh via vd_timeout (no adb_sh function bug) + input/interrupts/sysfs dumps"
else
    fail "watchdog diag_export still wraps adb_sh with vd_timeout or misses hardware dumps"
fi

# 5. vinput static shape: 4-slot multi-keydev, per-slot state, OR-resync,
#    and Hall cover handling for KEY_F1 / KEY_H / SW_LID without hall_down gating.
V="$TOP/input/legacy/vinput.c"
vin_ok=1
for needle in \
    '#define MAX_KEYDEVS 4' \
    'struct keydev_slot {' \
    'static struct keydev_slot keydevs[MAX_KEYDEVS];' \
    'static int n_keydevs = 0;' \
    'keydev_cancel_all' \
    'keydev_cancel_slot' \
    'keydev_resync_pk' \
    'keydev_resync_slot' \
    'keydev_open(struct keydev_slot *kd)' \
    'keydev_read(struct keydev_slot *kd)' \
    'struct pollfd pf[3 + MAX_KEYDEVS]' \
    'poll(pf, 3 + n_keydevs, pto)' \
    'keydevs[k].power_armed' \
    'keydevs[k].reopen_at' \
    'int new_down[sizeof(pk_down) / sizeof(pk_down[0])] = {0};' \
    'else if (!pk_down[i].down)' \
    'keydev_add(argv[++i])' \
    'for (int k = 0; k < n_keydevs; k++)' \
    'static void hall_cover_event(const char *kind, int closed)' \
    'ev.type == EV_SW && ev.code == SW_LID' \
    'hall_cover_event("SW_LID", ev.value)' \
    'ev.code == KEY_F1 || ev.code == KEY_H' \
    'hall_cover_event(ev.code == KEY_F1 ? "KEY_F1" : "KEY_H", ev.value)' \
    'action(closed ? "sleep" : "wake", NULL)'; do
    grep -Fq "$needle" "$V" || vin_ok=0
done
hall_body=$(awk '/^static void hall_cover_event\(const char \*kind, int closed\)/{f=1} f{print} f&&/^}/{exit}' "$V")
printf '%s\n' "$hall_body" | grep -Fq 'input_state(state_active);' || vin_ok=0
printf '%s\n' "$hall_body" | grep -Fq 'touch_stamps();' || vin_ok=0
printf '%s\n' "$hall_body" | grep -Fq 'action(closed ? "sleep" : "wake", NULL);' || vin_ok=0
# HALL_COVER=0 must not stamp lastinput through the shared press path: the KEY_F1/KEY_H
# branch has to sit before input_state()/touch_stamps() inside keydev_read().
keydev_body=$(awk '/^static void keydev_read\(struct keydev_slot \*kd\)/{f=1} f{print} f&&/^}/{exit}' "$V")
printf '%s\n' "$keydev_body" | awk '/ev.code == KEY_F1 \|\| ev.code == KEY_H/{h=NR} /touch_stamps\(\);/{t=NR} END{exit !(h && t && h<t)}' || vin_ok=0
if grep -Fq 'hall_down' "$V" || grep -Fq 'ev.value != kd->' "$V"; then vin_ok=0; fi
if [ "$vin_ok" -eq 1 ]; then
    ok "vinput multi-keydev: MAX_KEYDEVS slots, per-slot power_armed/reopen state, KEY_F1/KEY_H/SW_LID Hall cover handled before press stamps, no hall_down gating, OR-resync and slot poll loop"
else
    fail "vinput multi-keydev structure, Hall cover ordering before press stamps, or hall_down gating removal missing"
fi

# 5b. Magnetic SleepCover (HALL_COVER): settings plumbing, vinput gating, deep-suspend
#     wake node + IRQ accounting, and the stop.sh restore for Nickel.
check_hall_cover() (
    set +eu
    VD_COMMON_HELPERS_ONLY=1 . "$TOP/host/kobo/boot/lib/common.sh" || exit 1
    ST=$TOP/host/kobo/boot/lib/settings.sh
    SL=$TOP/host/kobo/boot/lib/sleep.sh
    SOP=$TOP/host/kobo/boot/stop.sh
    V=$TOP/input/legacy/vinput.c
    . "$ST" || exit 1
    settings_defaults
    [ "${HALL_COVER:-}" = 1 ] || exit 1
    settings_parse_line HALL_COVER=0 || exit 1
    settings_parse_line HALL_COVER=1 || exit 1
    if settings_parse_line HALL_COVER=2 || settings_parse_line HALL_COVER= || settings_parse_line HALL_COVER=on; then exit 1; fi
    for fn in settings_read settings_publish settings_apply; do
        body=$(sed -n "/^$fn()/,/^}/p" "$ST")
        printf '%s\n' "$body" | grep -q 'HALL_COVER' || exit 1
    done
    app=$(awk '/^settings_apply\(\)/{f=1} f{print} f&&/^}/{exit}' "$ST")
    printf '%s\n' "$app" | grep -q 'kobo_hall_wakeup_sync' || exit 1
    gw=$(awk '/^gestures_write\(\)/{f=1} f{print} f&&/^}/{exit}' "$ST")
    printf '%s\n' "$gw" | grep -qF 'echo "HALL_COVER=${HALL_COVER:-1}"' || exit 1

    D=$T/hall-cover
    rm -rf "$D"; mkdir -p "$D/w" "$D/x/ctl" "$D/sys" || exit 1
    W=$D/w; X=$D/x; SYS=$D/sys
    printf 'HALL_COVER=0\n' > "$SYS/settings.conf" || exit 1
    HALL_COVER=1
    settings_read "$SYS/settings.conf" || exit 1
    [ "$HALL_COVER" = 0 ] || exit 1
    # gestures.tmp -> gestures carries HALL_COVER for vinput/sleep.
    HALL_COVER=0
    rot_deg() { echo 0; }
    gestures_write || exit 1
    grep -qx 'HALL_COVER=0' "$W/gestures" || exit 1
    # settings_publish exposes HALL_COVER to VeraHome.
    rm -rf "$D/pub"; mkdir -p "$D/pub/x" "$D/pub/w" || exit 1
    X=$D/pub/x; W=$D/pub/w
    HALL_COVER=0
    settings_publish || exit 1
    grep -qx 'HALL_COVER=0' "$X/settings" || exit 1

    # settings_apply persists HALL_COVER and updates the hardware wake node even without sleep.sh loaded.
    rm -rf "$D/apply"; mkdir -p "$D/apply/w" "$D/apply/x/ctl" "$D/apply/sys" || exit 1
    W=$D/apply/w; X=$D/apply/x; SYS=$D/apply/sys
    # settings_apply now only trusts root or VeraHome (Batch A / S2). The fixture file is
    # owned by the test user, so publish that uid and reproduce BusyBox stat -c on macOS.
    printf '%s\n' "$(id -u)" > "$W/verahome.uid" || exit 1
    if ! stat -c '%u' / >/dev/null 2>&1; then
        stat() { case "$1:$2" in
            -c:%u) command stat -f '%u' "$3" ;;
            -c:%g) command stat -f '%g' "$3" ;;
            -c:%h) command stat -f '%l' "$3" ;;
            *) command stat "$@" ;;
        esac; }
    fi
    HALL_WAKE_NODE=$D/apply/hall; printf '1\n' > "$HALL_WAKE_NODE" || exit 1
    settings_conf_set() { printf '%s=%s\n' "$1" "$2" >> "$SYS/settings.conf"; }
    settings_load() { settings_read "$SYS/settings.conf"; }; settings_publish() { :; }
    epd_send() { :; }; epd_send_scroll() { :; }
    skia_opt_sync() { :; }; gestures_write() { :; }; rotate_apply() { :; }; status_write() { :; }
    t() { :; }; dns_apply() { :; }
    unset -f kobo_hall_wakeup_sync 2>/dev/null || true
    printf 'HALL_COVER=0\n' > "$X/ctl/settings.new" || exit 1
    settings_apply 2>/dev/null || exit 1
    [ "$HALL_COVER" = 0 ] || exit 1
    grep -qx 'HALL_COVER=0' "$SYS/settings.conf" || exit 1
    [ "$(cat "$HALL_WAKE_NODE")" = 0 ] || exit 1

    # sleep_setting_get reads settings.conf raw (no _ST_CACHED); kobo_hall_wakeup_set writes the node.
    . "$SL" || exit 1
    rm -rf "$D/sleep"; mkdir -p "$D/sleep/sys" "$D/sleep/w" || exit 1
    SYS=$D/sleep/sys; W=$D/sleep/w
    printf 'HALL_COVER=0\n' > "$SYS/settings.conf"
    [ "$(sleep_setting_get HALL_COVER 1)" = 0 ] || exit 1
    printf 'SLEEP_TIMEOUT=300\n' > "$SYS/settings.conf"
    [ "$(sleep_setting_get HALL_COVER 1)" = 1 ] || exit 1
    [ "$(sleep_setting_get SLEEP_TIMEOUT 600)" = 300 ] || exit 1
    rm -f "$SYS/settings.conf"
    [ "$(sleep_setting_get HALL_COVER 1)" = 1 ] || exit 1
    HALL_WAKE_NODE=$D/sleep/hall; printf '1\n' > "$HALL_WAKE_NODE"
    kobo_hall_wakeup_set 0 || exit 1
    [ "$(cat "$HALL_WAKE_NODE")" = 0 ] || exit 1
    printf 'HALL_COVER=0\n' > "$SYS/settings.conf"
    kobo_hall_wakeup_sync || exit 1
    [ "$(cat "$HALL_WAKE_NODE")" = 0 ] || exit 1
    HALL_WAKE_NODE=$D/sleep/missing/hall
    kobo_hall_wakeup_set 0 || exit 1   # unwritable node must be a silent no-op

    # kobo_deep_suspend reads the toggle, programs the node before mem, and passes it to every IRQ sum.
    ds=$(awk '/^kobo_deep_suspend\(\)/{f=1} f{print} f&&/^}/{exit}' "$SL")
    printf '%s\n' "$ds" | grep -Fq 'hall_on=$(sleep_setting_get HALL_COVER 1)' || exit 1
    printf '%s\n' "$ds" | grep -Fq 'kobo_hall_wakeup_set "$hall_on"' || exit 1
    [ "$(printf '%s\n' "$ds" | grep -c 'kobo_wake_irq_sum "$hall_on"')" -eq 3 ] || exit 1
    if printf '%s\n' "$ds" | grep -Fq 'kobo_wake_irq_sum)'; then exit 1; fi
    printf '%s\n' "$ds" | awk '/kobo_hall_wakeup_set "\$hall_on"/{h=NR} /echo mem > \/sys\/power\/state/{m=NR} END{exit !(h && m && h<m)}' || exit 1
    # A local HALL_COVER other than 0 must normalize to 1 (backward compatible, cover wakeups on).
    printf '%s\n' "$ds" | grep -Fq 'case "$hall_on" in 0) ;; *) hall_on=1 ;; esac' || exit 1

    # stop.sh restores the node to 1 on every exit path (before the --stale exit and Nickel start).
    grep -Fq '[ -w /sys/devices/platform/gpio-keys/Hall.deepslp_wake_en ] && echo 1 > /sys/devices/platform/gpio-keys/Hall.deepslp_wake_en 2>/dev/null || true' "$SOP" || exit 1
    awk '/Hall\.deepslp_wake_en/{h=NR} /if \[ -n "\$STALE" \]/{s=NR} /^[[:space:]]*framework_start/{f=NR} END{exit !(h && s && f && h<s && h<f)}' "$SOP" || exit 1

    # vinput: default, gconf reset/parse/log, and the gate right after the range check,
    # before any sleep/wake action (the existing hall invariants stay in check 5).
    grep -Fq 'static int HALL_COVER = 1;' "$V" || exit 1
    gc=$(awk '/^static void gconf_load\(void\)/{f=1} f{print} f&&/^}/{exit}' "$V")
    printf '%s\n' "$gc" | grep -Fq 'HALL_COVER = 1;' || exit 1
    printf '%s\n' "$gc" | grep -Fq 'strcmp(line, "HALL_COVER")' || exit 1
    printf '%s\n' "$gc" | grep -Fq 'hall_cover=%d' || exit 1
    hb=$(awk '/^static void hall_cover_event\(const char \*kind, int closed\)/{f=1} f{print} f&&/^}/{exit}' "$V")
    printf '%s\n' "$hb" | awk '/if \(closed != 0 && closed != 1\) return;/{c=NR} /gconf_load\(\);/{g=NR} /if \(!HALL_COVER\)/{h=NR} /input_state\(state_active\);/{i=NR} /action\(closed \? "sleep" : "wake", NULL\);/{a=NR} END{exit !(c && g && h && i && a && c<g && g<h && h<i && i<a)}' || exit 1
    printf '%s\n' "$hb" | grep -Fq 'ignored (HALL_COVER=0)' || exit 1
    exit 0
)
if check_hall_cover; then
    ok "HALL_COVER: default 1 / strict 0|1, read+publish+apply+gestures, settings_apply node sync, sleep.sh raw getter + wake node, kobo_wake_irq_sum 0 excludes Hall/lid, vinput gate precedes sleep/wake, stop.sh restores =1"
else
    fail "HALL_COVER settings/plumbing/vinput/sleep/stop plumbing regressed"
fi

# 5c. Power button mapping (POWER_SHORT / POWER_LONG / POWER_LONG_MS): settings plumbing,
#     vinput long-press timer with wake safety, action.sh dispatch + recent_wake guard, UI wiring.
check_power_buttons() (
    set +eu
    VD_COMMON_HELPERS_ONLY=1 . "$TOP/host/kobo/boot/lib/common.sh" || exit 1
    ST=$TOP/host/kobo/boot/lib/settings.sh
    SL=$TOP/host/kobo/boot/lib/sleep.sh
    AC=$TOP/host/kobo/boot/action.sh
    BS=$J/BlocksSettings.java
    HA=$J/HomeActivity.java
    V=$TOP/input/legacy/vinput.c
    . "$ST" || exit 1
    settings_defaults
    [ "$POWER_SHORT" = power ] || exit 1
    [ "$POWER_LONG" = none ] || exit 1
    [ "$POWER_LONG_MS" = 1500 ] || exit 1
    for v in power frontlight clear home panel none; do settings_parse_line "POWER_SHORT=$v" || exit 1; done
    if settings_parse_line POWER_SHORT=poweroff || settings_parse_line POWER_SHORT=; then exit 1; fi
    for v in none poweroff reboot kindle sleep frontlight clear screenshot; do settings_parse_line "POWER_LONG=$v" || exit 1; done
    if settings_parse_line POWER_LONG=lock || settings_parse_line POWER_LONG=; then exit 1; fi
    settings_parse_line POWER_LONG_MS=400 || exit 1
    settings_parse_line POWER_LONG_MS=5000 || exit 1
    if settings_parse_line POWER_LONG_MS= || settings_parse_line POWER_LONG_MS=1x || settings_parse_line POWER_LONG_MS=-1; then exit 1; fi
    for fn in settings_read settings_publish settings_apply; do
        body=$(sed -n "/^$fn()/,/^}/p" "$ST")
        for k in POWER_SHORT POWER_LONG POWER_LONG_MS; do
            printf '%s\n' "$body" | grep -q "$k" || exit 1
        done
    done
    gw=$(awk '/^gestures_write\(\)/{f=1} f{print} f&&/^}/{exit}' "$ST")
    printf '%s\n' "$gw" | grep -qF 'echo "POWER_SHORT=${POWER_SHORT:-power}"' || exit 1
    printf '%s\n' "$gw" | grep -qF 'echo "POWER_LONG=${POWER_LONG:-none}"' || exit 1
    printf '%s\n' "$gw" | grep -qF 'echo "POWER_LONG_MS=${POWER_LONG_MS:-1500}"' || exit 1

    D=$T/power-settings
    rm -rf "$D"; mkdir -p "$D/w" "$D/x/ctl" "$D/sys" || exit 1
    W=$D/w; X=$D/x; SYS=$D/sys
    rot_deg() { echo 0; }
    POWER_SHORT=frontlight; POWER_LONG=reboot; POWER_LONG_MS=900
    gestures_write || exit 1
    grep -qx 'POWER_SHORT=frontlight' "$W/gestures" || exit 1
    grep -qx 'POWER_LONG=reboot' "$W/gestures" || exit 1
    grep -qx 'POWER_LONG_MS=900' "$W/gestures" || exit 1
    # settings_publish exposes all three to VeraHome's classic settings.
    rm -rf "$D/pub"; mkdir -p "$D/pub/x" "$D/pub/w" || exit 1
    X=$D/pub/x; W=$D/pub/w
    POWER_SHORT=home; POWER_LONG=screenshot; POWER_LONG_MS=2500
    settings_publish || exit 1
    grep -qx 'POWER_SHORT=home' "$X/settings" || exit 1
    grep -qx 'POWER_LONG=screenshot' "$X/settings" || exit 1
    grep -qx 'POWER_LONG_MS=2500' "$X/settings" || exit 1
    W=$D/w; X=$D/x
    # Batch A / S2: settings.new is only trusted from root or VeraHome's uid.
    printf '%s\n' "$(id -u)" > "$W/verahome.uid" || exit 1
    if ! stat -c '%u' / >/dev/null 2>&1; then
        stat() { case "$1:$2" in
            -c:%u) command stat -f '%u' "$3" ;;
            -c:%g) command stat -f '%g' "$3" ;;
            -c:%h) command stat -f '%l' "$3" ;;
            *) command stat "$@" ;;
        esac; }
    fi
    settings_conf_set() { printf '%s=%s\n' "$1" "$2" >> "$SYS/settings.conf"; }
    settings_load() { settings_read "$SYS/settings.conf"; }; settings_publish() { :; }
    epd_send() { :; }; epd_send_scroll() { :; }
    skia_opt_sync() { :; }; gestures_write() { :; }; rotate_apply() { :; }; status_write() { :; }
    t() { :; }; dns_apply() { :; }; kobo_hall_wakeup_sync() { :; }
    printf 'POWER_SHORT=none\nPOWER_LONG=poweroff\nPOWER_LONG_MS=2000\n' > "$X/ctl/settings.new" || exit 1
    settings_apply 2>/dev/null || exit 1
    [ "$POWER_SHORT" = none ] && [ "$POWER_LONG" = poweroff ] && [ "$POWER_LONG_MS" = 2000 ] || exit 1
    grep -qx 'POWER_SHORT=none' "$SYS/settings.conf" || exit 1
    grep -qx 'POWER_LONG=poweroff' "$SYS/settings.conf" || exit 1
    grep -qx 'POWER_LONG_MS=2000' "$SYS/settings.conf" || exit 1

    # vinput: gconf defaults/parse, long-press timer folded into poll, dedupe, wake-safety and release dispatch.
    grep -Fq 'static char POWER_LONG[32] = "none";' "$V" || exit 1
    grep -Fq 'static int POWER_LONG_MS = 1500;' "$V" || exit 1
    grep -Fq 'static long long power_deadline = 0;' "$V" || exit 1
    grep -Fq 'static int power_woke = 0;' "$V" || exit 1
    grep -Fq 'static char power_long_action[32] = "";' "$V" || exit 1
    grep -Fq 'static void power_key_check(void)' "$V" || exit 1
    gc=$(awk '/^static void gconf_load\(void\)/{f=1} f{print} f&&/^}/{exit}' "$V")
    printf '%s\n' "$gc" | grep -Fq 'snprintf(POWER_LONG, sizeof(POWER_LONG), "none");' || exit 1
    printf '%s\n' "$gc" | grep -Fq 'POWER_LONG_MS = 1500;' || exit 1
    printf '%s\n' "$gc" | grep -Fq 'strcmp(line, "POWER_LONG")' || exit 1
    printf '%s\n' "$gc" | grep -Fq 'strcmp(line, "POWER_LONG_MS")' || exit 1
    printf '%s\n' "$gc" | grep -Fq 'POWER_LONG_MS < 400 || POWER_LONG_MS > 5000' || exit 1
    pkc=$(awk '/^static void power_key_check\(void\)/{f=1} f{print} f&&/^}/{exit}' "$V")
    printf '%s\n' "$pkc" | grep -Fq 'if (paused || key_sleeping || !power_deadline) return;' || exit 1
    printf '%s\n' "$pkc" | grep -Fq 'if (now < power_deadline) return;' || exit 1
    printf '%s\n' "$pkc" | grep -Fq 'keydevs[k].power_armed = 0;' || exit 1
    printf '%s\n' "$pkc" | grep -Fq 'logf_("hw key: KEY_POWER long-press -> %s", power_long_action);' || exit 1
    printf '%s\n' "$pkc" | grep -Fq 'idle_thaw();' || exit 1
    printf '%s\n' "$pkc" | grep -Fq 'activity_touch();' || exit 1
    printf '%s\n' "$pkc" | grep -Fq 'boost_begin();' || exit 1
    printf '%s\n' "$pkc" | grep -Fq 'action("powerlong", power_long_action);' || exit 1
    grep -Fq 'if (pr >= 0 && !want_release) { keydev_sleep_check(); pk_check(); power_key_check(); }' "$V" || exit 1
    awk '/if \(power_deadline\)/{p=NR} /long long left = power_deadline - now_t;/{l=NR} END{exit !(p && l && p<l)}' "$V" || exit 1
    kr=$(awk '/^static void keydev_read\(struct keydev_slot \*kd\)/{f=1} f{print} f&&/^}/{exit}' "$V")
    printf '%s\n' "$kr" | grep -Fq 'kd->power_armed = 1;' || exit 1
    printf '%s\n' "$kr" | grep -Fq 'power_woke = 1;' || exit 1
    printf '%s\n' "$kr" | grep -Fq 'POWER_LONG[0] && strcmp(POWER_LONG, "none") != 0' || exit 1
    printf '%s\n' "$kr" | grep -Fq 'snprintf(power_long_action, sizeof(power_long_action), "%s", POWER_LONG);' || exit 1
    printf '%s\n' "$kr" | grep -Fq 'power_deadline = now_ms() + POWER_LONG_MS;' || exit 1
    printf '%s\n' "$kr" | grep -Fq 'hw key: KEY_POWER release (wake) -> action wake' || exit 1
    printf '%s\n' "$kr" | grep -Fq 'action("wake", NULL);' || exit 1
    printf '%s\n' "$kr" | grep -Fq 'hw key: KEY_POWER release -> action power' || exit 1
    printf '%s\n' "$kr" | grep -Fq 'action("power", NULL);' || exit 1
    printf '%s\n' "$kr" | grep -Fq 'if (armed) continue;' || exit 1
    ck=$(awk '/^static void keydev_cancel_all\(void\)/{f=1} f{print} f&&/^}/{exit}' "$V")
    printf '%s\n' "$ck" | grep -Fq 'power_deadline = 0;' || exit 1
    printf '%s\n' "$ck" | grep -Fq 'power_woke = 0;' || exit 1
    printf '%s\n' "$ck" | grep -Fq "power_long_action[0] = '\\0';" || exit 1
    grep -Fq 'static void power_forget_if_idle(void)' "$V" || exit 1
    grep -Fq 'power_forget_if_idle();' "$V" || exit 1

    # action.sh: poweroff/reboot actions, recent_wake helper and guarded power/powerlong dispatch.
    grep -Fq 'poweroff) hint power "POWER OFF|正在关机"; send poweroff ;;' "$AC" || exit 1
    grep -Fq 'reboot)   hint restart "REBOOT|正在重启"; send reboot ;;' "$AC" || exit 1
    rw=$(awk '/^recent_wake\(\)/{f=1} f{print} f&&/^}/{exit}' "$AC")
    printf '%s\n' "$rw" | grep -Fq '[ -f "$W/wake.ts" ]' || exit 1
    printf '%s\n' "$rw" | grep -Fq -- '-lt 2' || exit 1
    grep -Fq 'POS=t; run_action "${POWER_SHORT:-power}"' "$AC" || exit 1
    grep -Fq 'POS=t; run_action "${2:-${POWER_LONG:-none}}"' "$AC" || exit 1
    ex=$(awk '/^kobo_exit_sleep\(\)/{f=1} f{print} f&&/^}/{exit}' "$SL")
    printf '%s\n' "$ex" | grep -Fq 'date +%s > "$W/wake.ts"' || exit 1
    en=$(awk '/^kobo_enter_sleep\(\)/{f=1} f{print} f&&/^}/{exit}' "$SL")
    printf '%s\n' "$en" | grep -Fq 'date +%s > "$W/wake.ts"' || exit 1

    # UI wiring in both settings styles.
    grep -Fq 'static final String[] PWRSHORT_L = { "休眠 / 唤醒", "开关前光", "全局刷新", "回到桌面", "快捷面板", "无" };' "$BS" || exit 1
    grep -Fq 'static final String[] PWRSHORT_V = { "power", "frontlight", "clear", "home", "panel", "none" };' "$BS" || exit 1
    grep -Fq 'static final String[] PWRLONG_L  = { "无（同短按）", "关机", "重启设备", "返回 Kobo", "立即休眠", "开关前光", "全局刷新", "截屏" };' "$BS" || exit 1
    grep -Fq 'static final String[] PWRLONG_V  = { "none", "poweroff", "reboot", "kindle", "sleep", "frontlight", "clear", "screenshot" };' "$BS" || exit 1
    grep -Fq 'LinearLayout pg = group(c, "电源键");' "$BS" || exit 1
    grep -Fq '"磁吸保护壳休眠"' "$BS" || exit 1
    grep -Fq 'host("HALL_COVER=" + (on ? "1" : "0"))' "$BS" || exit 1
    grep -Fq 'host("POWER_SHORT=" + PWRSHORT_V[i])' "$BS" || exit 1
    grep -Fq 'host("POWER_LONG=" + PWRLONG_V[i])' "$BS" || exit 1
    grep -Fq '"休眠状态下按电源键始终唤醒设备；长按约 1.5 秒触发。"' "$BS" || exit 1
    awk '/"磁吸保护壳休眠"/{h=NR} /group\(c, "电源键"\)/{p=NR} /group\(c, kobo \? "锁屏"/{b=NR} END{exit !(h && p && b && h<p && p<b)}' "$BS" || exit 1
    grep -Fq '"HALL_COVER", "POWER_SHORT", "POWER_LONG", "POWER_LONG_MS"' "$HA" || exit 1
    grep -Fq 'hostSwitch(list, host, "磁吸保护壳休眠"' "$HA" || exit 1
    grep -Fq '"POWER_SHORT", BlocksSettings.PWRSHORT_L, BlocksSettings.PWRSHORT_V, "power"' "$HA" || exit 1
    grep -Fq '"POWER_LONG", BlocksSettings.PWRLONG_L, BlocksSettings.PWRLONG_V, "none"' "$HA" || exit 1

    # Behavioural: drive the real action.sh with temp W/X and stubbed settings (no device access).
    A=$T/power-action
    rm -rf "$A"; mkdir -p "$A/w/kfb/ctl" "$A/vd/boot/lib" "$A/vd/sys" || exit 1
    sed -e "s#^W=/tmp/veradroid#W=$A/w#" -e "s#^AL=/tmp/veradroid-actions.log#AL=$A/actions.log#" \
        "$TOP/host/kobo/boot/action.sh" > "$A/vd/boot/action.sh" || exit 1
    cp "$TOP/host/kobo/boot/lib/settings.sh" "$A/vd/boot/lib/settings.sh" || exit 1
    printf 'POWER_SHORT=power\nPOWER_LONG=none\nPOWER_LONG_MS=1500\n' > "$A/vd/sys/settings.conf" || exit 1
    mkfifo "$A/w/power.fifo" || exit 1
    sleep 30 >/dev/null 2>&1 & _spid=$!
    trap '[ -n "${_spid:-}" ] && kill "$_spid" 2>/dev/null || true' EXIT
    echo "$_spid" > "$A/w/cmd.pid"
    wait_cmd() { _i=0; while [ ! -s "$A/w/kfb/ctl/cmd" ] && [ "$_i" -lt 5 ]; do sleep 1; _i=$((_i+1)); done; [ -s "$A/w/kfb/ctl/cmd" ]; }
    run_power() {
        : > "$A/w/power.out"
        cat "$A/w/power.fifo" > "$A/w/power.out" 2>/dev/null & _cpid=$!
        sh "$A/vd/boot/action.sh" "$@" >/dev/null 2>&1
        sleep 1
        kill "$_cpid" 2>/dev/null || true
        wait "$_cpid" 2>/dev/null || true
    }
    # POWER_LONG=none: nothing dispatched.
    sh "$A/vd/boot/action.sh" powerlong >/dev/null 2>&1 || exit 1
    [ ! -e "$A/w/kfb/ctl/cmd" ] || exit 1
    # Long press -> explicit arg, then the POWER_LONG setting.
    sh "$A/vd/boot/action.sh" powerlong poweroff >/dev/null 2>&1 || exit 1
    wait_cmd || exit 1
    [ "$(cat "$A/w/kfb/ctl/cmd")" = poweroff ] || exit 1
    rm -f "$A/w/kfb/ctl/cmd"
    sh "$A/vd/boot/action.sh" powerlong reboot >/dev/null 2>&1 || exit 1
    wait_cmd || exit 1
    [ "$(cat "$A/w/kfb/ctl/cmd")" = reboot ] || exit 1
    rm -f "$A/w/kfb/ctl/cmd"
    printf 'POWER_SHORT=power\nPOWER_LONG=poweroff\nPOWER_LONG_MS=1500\n' > "$A/vd/sys/settings.conf" || exit 1
    rm -f "$A/w/wake.ts"
    sh "$A/vd/boot/action.sh" powerlong >/dev/null 2>&1 || exit 1
    wait_cmd || exit 1
    [ "$(cat "$A/w/kfb/ctl/cmd")" = poweroff ] || exit 1
    rm -f "$A/w/kfb/ctl/cmd"
    # Short press -> POWER_SHORT=power -> sleep fifo "toggle".
    run_power power
    [ "$(cat "$A/w/power.out")" = toggle ] || exit 1
    # A fresh wake.ts swallows the trailing release; an old one does not.
    date +%s > "$A/w/wake.ts"
    rm -f "$A/w/kfb/ctl/cmd"
    run_power power
    [ ! -s "$A/w/power.out" ] || exit 1
    echo "$(( $(date +%s) - 5 ))" > "$A/w/wake.ts"
    run_power power
    [ "$(cat "$A/w/power.out")" = toggle ] || exit 1
    rm -f "$A/w/wake.ts"
    # Sleep priority: while sleeping a short press is always a wake.
    : > "$A/w/sleeping"
    run_power power
    [ "$(cat "$A/w/power.out")" = wake ] || exit 1
    rm -f "$A/w/sleeping"
    # POWER_SHORT=none from settings.conf (settings_read whitelist) must dispatch nothing.
    printf 'POWER_SHORT=none\nPOWER_LONG=none\nPOWER_LONG_MS=1500\n' > "$A/vd/sys/settings.conf" || exit 1
    run_power power
    [ ! -s "$A/w/power.out" ] || exit 1
    kill "$_spid" 2>/dev/null || true
    wait "$_spid" 2>/dev/null || true
    _spid=
    trap - EXIT
    exit 0
)
if check_power_buttons; then
    ok "POWER_SHORT/POWER_LONG/POWER_LONG_MS: defaults+strict validation, read/publish/apply/gestures, vinput long-press timer with sleeping wake-safety and dedupe, action.sh power/powerlong + recent_wake guard + poweroff/reboot, Blocks+classic UI"
else
    fail "Power-button settings, vinput long-press state machine, action.sh dispatch or UI wiring regressed"
fi

# 6. Kobo custom fonts: /mnt/onboard/fonts bind mount, sysfont mapping, and
#    read-only handling in Books/FontStore/WebAdmin/WeRead.
check_kobofonts() (
    C=$TOP/host/kobo/boot/lib/container.sh
    B=$TOP/android/packages/VeraHome/src/com/veradroid/home/Books.java
    F=$TOP/android/packages/VeraHome/src/com/veradroid/home/FontStoreActivity.java
    WA=$TOP/android/packages/VeraHome/src/com/veradroid/home/WebAdmin.java
    WR=$TOP/tools/kobo/weread-opt/KoboWeReadOpt.java
    grep -Fq '/data/media/0/KoboFonts|/sdcard/KoboFonts|/storage/emulated/0/KoboFonts) echo "/mnt/onboard/fonts/$sf_n" ;;' "$C" || exit 1
    # /data/media/0/Fonts must be a real ext4 dir seeded by fonts_dir_prepare(),
    # never a bind mount of the VFAT $VD/fonts (dmask=0022 ignores chmod).
    if grep -Fq 'mount --bind "$VD/fonts" "$R/data/media/0/Fonts"' "$C"; then exit 1; fi
    grep -Fq 'fonts_dir_prepare() {' "$C" || exit 1
    kb_fdp=$(grep -n '^    fonts_dir_prepare$' "$C" | head -1 | cut -d: -f1)
    kb_sfp=$(grep -n '^    sysfont_prepare$' "$C" | head -1 | cut -d: -f1)
    [ -n "$kb_fdp" ] && [ -n "$kb_sfp" ] && [ "$kb_fdp" -lt "$kb_sfp" ] || exit 1
    kb_rin=$(awk '/^run_in_ns\(\) \{/{f=1} f{print} f&&/^}$/{exit}' "$C")
    printf '%s\n' "$kb_rin" | grep -Fq 'chmod 777 "$R/data/media/0/Fonts"' || exit 1
    grep -Fq '[ -d /mnt/onboard/fonts ] && safe_path_no_symlink "$R/data" media/0/KoboFonts' "$C" || exit 1
    grep -Fq 'mount --bind /mnt/onboard/fonts "$R/data/media/0/KoboFonts"' "$C" || exit 1
    # The old fallback exposed /mnt/onboard/fonts as the writable Fonts folder.
    if grep -Fq 'elif [ -d /mnt/onboard/fonts ]' "$C"; then exit 1; fi
    # BusyBox remount,ro drops MS_BIND and read-onlys the whole vfat superblock.
    if grep -Eq 'remount,ro.*KoboFonts|KoboFonts.*remount,ro' "$C"; then exit 1; fi
    kb=$(sed -n '/mount --bind \/mnt\/onboard\/fonts "\$R\/data\/media\/0\/KoboFonts"/,/^[[:space:]]*fi$/p' "$C")
    [ -n "$kb" ] || exit 1
    if printf '%s\n' "$kb" | grep -q 'remount,ro'; then exit 1; fi
    grep -Fq 'new String[] { "/data/media/0/Fonts", "/data/media/0/KoboFonts" }' "$B" || exit 1
    grep -Fq '!label.endsWith("（Kobo）")' "$B" || exit 1
    grep -Fq 'static final String KOBO_DIR = "/data/media/0/KoboFonts";' "$F" || exit 1
    grep -Fq 'boolean readOnly;' "$F" || exit 1
    grep -Fq 'it.readOnly = KOBO_DIR.equals(parent)' "$F" || exit 1
    grep -Fq 'Kobo 自定义字体 · ' "$F" || exit 1
    grep -Fq 'Kobo 自定义字体（只读，' "$F" || exit 1
    grep -Fq 'if (it == null || it.readOnly || it.local == null) return;' "$F" || exit 1
    grep -Fq 'new String[] { "设为系统字体", "设为阅读字体" }' "$F" || exit 1
    grep -Fq 'rel.equals("KoboFonts") || rel.startsWith("KoboFonts/")' "$WA" || exit 1
    grep -Fq 'n.equals("KoboFonts")' "$WA" || exit 1
    grep -Fq 'return new String[] { files, "/data/media/0/Fonts/", "/data/media/0/KoboFonts/", "/data/local/tmp/kobo-fonts/" };' "$WR" || exit 1
    exit 0
)
if check_kobofonts; then
    ok "Kobo custom fonts: vfat bind mount (no remount,ro), sysfont mapping, Books （Kobo） labels, FontStore read-only/no-delete, WebAdmin lock, WeRead font root"
else
    fail "Kobo custom fonts wiring missing (bind mount/sysfont mapping/read-only guard)"
fi

# 7. NickelMenu + KOReader now expose uninstall and no longer expose update actions.
check_uninstall_menus() (
    N=$TOP/host/kobo/nm/Veradroid-Libra2
    P=$TOP/host/kobo/koplugin/Veradroid-Libra2.koplugin/main.lua
    if grep -q '检查更新\|localupdate.sh' "$N"; then exit 1; fi
    grep -Fq "cmd_spawn:/bin/sh -c '[ -f /mnt/onboard/.adds/Veradroid-Libra2/launch.sh ] && exec sh /mnt/onboard/.adds/Veradroid-Libra2/launch.sh home || exec sh /mnt/onboard/.adds/Veradroid-Libra2/boot/veradroid.sh home'" "$N" || exit 1
    grep -Fq 'menu_item:main:Veradroid-Libra2 停止:cmd_spawn:/bin/sh /mnt/onboard/.adds/Veradroid-Libra2/boot/stop.sh' "$N" || exit 1
    grep -Fq 'menu_item:main:Veradroid-Libra2 卸载:cmd_output:9000:/bin/sh /mnt/onboard/.adds/Veradroid-Libra2/boot/uninstall.sh --nm' "$N" || exit 1
    if grep -q '应用离线升级包\|localupdate.sh' "$P"; then exit 1; fi
    grep -Fq 'local ConfirmBox = require("ui/widget/confirmbox")' "$P" || exit 1
    grep -Fq 'local UNINSTALL = VD .. "/boot/uninstall.sh"' "$P" || exit 1
    grep -Fq 'confirmUninstall' "$P" || exit 1
    grep -Fq 'io.popen("/bin/sh " .. UNINSTALL .. " --yes 2>&1")' "$P" || exit 1
    grep -Fq 'text = _("卸载 Veradroid-Libra2 (Android)")' "$P" || exit 1
    if grep -q 'applyUpdate\|UPDATER' "$P"; then exit 1; fi
    exit 0
)
if check_uninstall_menus; then
    ok "NickelMenu + KOReader uninstall entries present; legacy update menu items removed"
else
    fail "uninstall menu entries missing or legacy offline-update menu items still present"
fi

# 7b. Dev instance exposes its own scoped uninstall entry (never the release one).
check_dev_uninstall_menus() (
    N=$TOP/host/kobo/nm/veradroid_libra2_dev
    P=$TOP/host/kobo/koplugin/veradroid_libra2_dev.koplugin/main.lua
    if grep -q '检查更新\|localupdate.sh' "$N"; then exit 1; fi
    grep -Fq "cmd_spawn:/bin/sh -c '[ -f /mnt/onboard/.adds/veradroid-libra2-dev/launch.sh ] && exec sh /mnt/onboard/.adds/veradroid-libra2-dev/launch.sh home || exec sh /mnt/onboard/.adds/veradroid-libra2-dev/boot/veradroid.sh home'" "$N" || exit 1
    grep -Fq 'menu_item:main:VeraDroid Dev 卸载:cmd_output:9000:/bin/sh /mnt/onboard/.adds/veradroid-libra2-dev/boot/uninstall.sh --nm' "$N" || exit 1
    grep -Fq 'local ConfirmBox = require("ui/widget/confirmbox")' "$P" || exit 1
    grep -Fq 'local UNINSTALL = VD .. "/boot/uninstall.sh"' "$P" || exit 1
    grep -Fq 'confirmUninstall' "$P" || exit 1
    grep -Fq 'io.popen("/bin/sh " .. UNINSTALL .. " --yes 2>&1")' "$P" || exit 1
    grep -Fq 'text = _("卸载 VeraDroid Dev (Android)")' "$P" || exit 1
    grep -Fq '正式版 Veradroid-Libra2' "$P" || exit 1
    exit 0
)
if check_dev_uninstall_menus; then
    ok "Dev NickelMenu + KOReader uninstall entries present and scoped to the Dev instance"
else
    fail "Dev uninstall menu entries missing, malformed or not scoped to the Dev instance"
fi

# 8. uninstall.sh behavioural tests (hermetic, UNINSTALL_NO_STAGE=1, temp dirs).
check_uninstall_two_tap() (
    set +e
    R=$T/uninstall-nm
    rm -rf "$R"
    mkdir -p "$R/vd/boot" "$R/nm" "$R/ko/Veradroid-Libra2.koplugin" \
             "$R/ko/Veradroid-Libra2.koplugin.old" "$R/ko/Other.koplugin" "$R/books" "$R/fonts"
    printf '#!/bin/sh\n' > "$R/vd/boot/veradroid.sh"
    printf '#!/bin/sh\nexit 0\n' > "$R/vd/boot/stop.sh"
    printf 'Veradroid-Libra2 nm\n' > "$R/nm/Veradroid-Libra2"
    printf 'menu_item:main:Other:cmd_spawn:/bin/true\n' > "$R/nm/Other"
    printf 'Veradroid-Libra2 plugin\n' > "$R/ko/Veradroid-Libra2.koplugin/main.lua"
    printf 'name = "Veradroid-Libra2"\n' > "$R/ko/Veradroid-Libra2.koplugin/_meta.lua"
    printf 'Veradroid-Libra2 old\n' > "$R/ko/Veradroid-Libra2.koplugin.old/main.lua"
    printf 'other plugin\n' > "$R/ko/Other.koplugin/main.lua"
    printf 'Veradroid-Libra2 readme\n' > "$R/README-INSTALL.txt"
    printf 'book\n' > "$R/books/book.epub"
    printf 'font\n' > "$R/fonts/custom.ttf"
    printf 'unrelated\n' > "$R/README-other.txt"

    UNINSTALL_NO_STAGE=1 VD=$R/vd W=$R/w NM_FILE=$R/nm/Veradroid-Libra2 \
        KO_PLUGIN_DIR=$R/ko/Veradroid-Libra2.koplugin README_FILE=$R/README-INSTALL.txt \
        CONFIRM_FILE=$R/confirm MOUNTS_FILE=$R/mounts \
        sh "$TOP/host/kobo/boot/uninstall.sh" --nm > "$R/out1" 2>&1
    [ $? -eq 0 ] || exit 1
    [ -f "$R/confirm" ] || exit 1
    [ -f "$R/vd/boot/veradroid.sh" ] || exit 1
    [ -f "$R/nm/Veradroid-Libra2" ] || exit 1

    : > "$R/mounts"
    UNINSTALL_NO_STAGE=1 VD=$R/vd W=$R/w NM_FILE=$R/nm/Veradroid-Libra2 \
        KO_PLUGIN_DIR=$R/ko/Veradroid-Libra2.koplugin README_FILE=$R/README-INSTALL.txt \
        CONFIRM_FILE=$R/confirm MOUNTS_FILE=$R/mounts \
        sh "$TOP/host/kobo/boot/uninstall.sh" --nm > "$R/out2" 2>&1
    [ $? -eq 0 ] || exit 1
    [ ! -e "$R/vd" ] || exit 1
    [ ! -e "$R/nm/Veradroid-Libra2" ] || exit 1
    [ ! -e "$R/ko/Veradroid-Libra2.koplugin" ] || exit 1
    [ ! -e "$R/ko/Veradroid-Libra2.koplugin.old" ] || exit 1
    [ ! -e "$R/README-INSTALL.txt" ] || exit 1
    [ ! -e "$R/confirm" ] || exit 1
    [ ! -e "$R/w" ] || exit 1
    [ -f "$R/nm/Other" ] || exit 1
    [ -f "$R/ko/Other.koplugin/main.lua" ] || exit 1
    [ -f "$R/books/book.epub" ] || exit 1
    [ -f "$R/fonts/custom.ttf" ] || exit 1
    [ -f "$R/README-other.txt" ] || exit 1
    grep -q '已卸载' "$R/out2" || exit 1
    exit 0
)
if check_uninstall_two_tap; then
    ok "uninstall.sh --nm: first tap only arms the 60 s token; second tap deletes owned paths and preserves books/fonts/other entries"
else
    fail "uninstall.sh --nm two-tap flow or scoped deletion failed"
fi

# 8b. Dev-scoped uninstall: fake dev instance side-by-side with a fake release.
# Uninstalling Dev must delete only Dev paths and leave every release entry and
# README-INSTALL.txt untouched.
check_uninstall_dev_scoped() (
    set +e
    R=$T/uninstall-dev
    DEV=$R/.adds/veradroid-libra2-dev
    REL=$R/.adds/Veradroid-Libra2

    seed_dev_release() {
        rm -rf "$R"
        mkdir -p "$DEV/boot" "$REL/boot" "$R/nm" \
                 "$R/ko/veradroid_libra2_dev.koplugin" "$R/ko/veradroid_libra2_dev.koplugin.old" \
                 "$R/ko/Veradroid-Libra2.koplugin" "$R/ko/Veradroid-Libra2.koplugin.old" \
                 "$R/books" "$R/fonts"
        printf '#!/bin/sh\n' > "$DEV/boot/veradroid.sh"
        printf '#!/bin/sh\nexit 0\n' > "$DEV/boot/stop.sh"
        printf '#!/bin/sh\n' > "$REL/boot/veradroid.sh"
        printf '#!/bin/sh\nexit 0\n' > "$REL/boot/stop.sh"
        printf 'menu_item:main:VeraDroid Dev (Android):cmd_spawn:/bin/sh /mnt/onboard/.adds/veradroid-libra2-dev/boot/veradroid.sh home\n' \
            > "$R/nm/veradroid_libra2_dev"
        printf 'menu_item:main:Veradroid-Libra2 (Android):cmd_spawn:/bin/sh /mnt/onboard/.adds/Veradroid-Libra2/boot/veradroid.sh home\n' \
            > "$R/nm/Veradroid-Libra2"
        printf 'menu_item:main:Other:cmd_spawn:/bin/true\n' > "$R/nm/Other"
        printf 'local VD = "/mnt/onboard/.adds/veradroid-libra2-dev"\n' \
            > "$R/ko/veradroid_libra2_dev.koplugin/main.lua"
        printf 'name = "veradroid_libra2_dev"\n' > "$R/ko/veradroid_libra2_dev.koplugin/_meta.lua"
        printf 'dev plugin old\n' > "$R/ko/veradroid_libra2_dev.koplugin.old/main.lua"
        printf 'local VD = "/mnt/onboard/.adds/Veradroid-Libra2"\n' \
            > "$R/ko/Veradroid-Libra2.koplugin/main.lua"
        printf 'name = "Veradroid-Libra2"\n' > "$R/ko/Veradroid-Libra2.koplugin/_meta.lua"
        printf 'release plugin old\n' > "$R/ko/Veradroid-Libra2.koplugin.old/main.lua"
        printf 'README installed by Veradroid-Libra2 release.\n' > "$R/README-INSTALL.txt"
        printf 'book\n' > "$R/books/book.epub"
        printf 'font\n' > "$R/fonts/custom.ttf"
        : > "$R/mounts"
    }

    assert_dev_only_removed() {
        [ "$1" -eq 0 ] || exit 1
        [ ! -e "$DEV" ] || exit 1
        [ ! -e "$R/nm/veradroid_libra2_dev" ] || exit 1
        [ ! -e "$R/ko/veradroid_libra2_dev.koplugin" ] || exit 1
        [ ! -e "$R/ko/veradroid_libra2_dev.koplugin.old" ] || exit 1
        [ -f "$R/nm/Veradroid-Libra2" ] || exit 1
        [ -f "$R/ko/Veradroid-Libra2.koplugin/main.lua" ] || exit 1
        [ -f "$R/ko/Veradroid-Libra2.koplugin.old/main.lua" ] || exit 1
        [ -f "$R/README-INSTALL.txt" ] || exit 1
        grep -Fq 'Veradroid-Libra2 release' "$R/README-INSTALL.txt" || exit 1
        [ -f "$R/nm/Other" ] || exit 1
        [ -f "$R/books/book.epub" ] || exit 1
        [ -f "$R/fonts/custom.ttf" ] || exit 1
        grep -Fq 'VeraDroid Dev (Android) 已卸载' "$2" || exit 1
        grep -Fq '正式版 Veradroid-Libra2' "$2" || exit 1
    }

    # Explicit VD with a trailing slash: normalization must still select Dev.
    seed_dev_release
    UNINSTALL_NO_STAGE=1 VD=$DEV/ W=$R/w NM_FILE=$R/nm/veradroid_libra2_dev \
        KO_PLUGIN_DIR=$R/ko/veradroid_libra2_dev.koplugin README_FILE= \
        CONFIRM_FILE=$R/confirm MOUNTS_FILE=$R/mounts \
        sh "$TOP/host/kobo/boot/uninstall.sh" --yes > "$R/out1" 2>&1
    assert_dev_only_removed $? "$R/out1"

    # Without VD, uninstall.sh must resolve the Dev instance from its own $0.
    seed_dev_release
    cp "$TOP/host/kobo/boot/uninstall.sh" "$DEV/boot/uninstall.sh"
    UNINSTALL_NO_STAGE=1 W=$R/w NM_FILE=$R/nm/veradroid_libra2_dev \
        KO_PLUGIN_DIR=$R/ko/veradroid_libra2_dev.koplugin README_FILE= \
        CONFIRM_FILE=$R/confirm MOUNTS_FILE=$R/mounts \
        sh "$DEV/boot/uninstall.sh" --yes > "$R/out2" 2>&1
    assert_dev_only_removed $? "$R/out2"

    exit 0
)
if check_uninstall_dev_scoped; then
    ok "uninstall.sh Dev instance: deletes only veradroid-libra2-dev paths, leaves release NM/KOReader/README-INSTALL.txt untouched (trailing slash and \$0 resolution)"
else
    fail "uninstall.sh Dev uninstall leaked into release paths or failed to resolve the Dev instance"
fi

check_uninstall_mount_barrier() (
    set +e
    R=$T/uninstall-mount
    rm -rf "$R"
    mkdir -p "$R/vd/boot" "$R/vd/sys"
    printf '#!/bin/sh\n' > "$R/vd/boot/veradroid.sh"
    printf '#!/bin/sh\nexit 0\n' > "$R/vd/boot/stop.sh"
    printf 'keep\n' > "$R/vd/sys/marker"
    printf '/dev/loop0 %s/sys ext4 rw,relatime 0 0\n' "$R/vd" > "$R/mounts"
    UNINSTALL_NO_STAGE=1 VD=$R/vd W=$R/w NM_FILE=$R/nm/Veradroid-Libra2 \
        KO_PLUGIN_DIR=$R/ko/Veradroid-Libra2.koplugin README_FILE=$R/README-INSTALL.txt \
        CONFIRM_FILE=$R/confirm MOUNTS_FILE=$R/mounts \
        sh "$TOP/host/kobo/boot/uninstall.sh" --yes > "$R/out" 2>&1
    [ $? -eq 1 ] || exit 1
    [ -d "$R/vd" ] || exit 1
    [ -f "$R/vd/boot/veradroid.sh" ] || exit 1
    [ -f "$R/vd/sys/marker" ] || exit 1
    [ -d "$R/w" ] || exit 1
    [ ! -e "$R/w/localupdate.lock" ] || exit 1
    grep -q '卸载中止' "$R/out" || exit 1
    exit 0
)
if check_uninstall_mount_barrier; then
    ok "uninstall.sh mount barrier aborts with exit 1 and leaves \$VD untouched when Android mounts remain"
else
    fail "uninstall.sh deleted files despite an active mount under \$VD"
fi

check_uninstall_expired_confirm() (
    set +e
    R=$T/uninstall-expired
    rm -rf "$R"
    mkdir -p "$R/vd/boot" "$R/nm"
    printf '#!/bin/sh\n' > "$R/vd/boot/veradroid.sh"
    printf 'Veradroid-Libra2 nm\n' > "$R/nm/Veradroid-Libra2"
    now=$(date +%s)
    printf '%s\n' $((now - 120)) > "$R/confirm"
    UNINSTALL_NO_STAGE=1 VD=$R/vd W=$R/w NM_FILE=$R/nm/Veradroid-Libra2 \
        KO_PLUGIN_DIR=$R/ko/Veradroid-Libra2.koplugin README_FILE=$R/README-INSTALL.txt \
        CONFIRM_FILE=$R/confirm MOUNTS_FILE=$R/mounts \
        sh "$TOP/host/kobo/boot/uninstall.sh" --nm > "$R/out" 2>&1
    [ $? -eq 0 ] || exit 1
    [ -f "$R/vd/boot/veradroid.sh" ] || exit 1
    [ -f "$R/nm/Veradroid-Libra2" ] || exit 1
    nts=$(cat "$R/confirm" 2>/dev/null)
    case "$nts" in ''|*[!0-9]*) exit 1 ;; esac
    age=$(( $(date +%s) - nts ))
    [ "$age" -ge 0 ] && [ "$age" -le 5 ] || exit 1
    exit 0
)
if check_uninstall_expired_confirm; then
    ok "uninstall.sh --nm re-arms an expired (>60 s) confirmation token instead of deleting"
else
    fail "uninstall.sh expired confirmation token handling failed"
fi

# 16b. Batch 4A + 4B upstream-port regressions (Kobo Libra 2).
b4_need() { grep -qE "$2" "$1" || fail "Batch 4: $3 (missing in ${1#$TOP/})"; }
b4_fixed() { grep -qF -- "$2" "$1" || fail "Batch 4: $3 (missing in ${1#$TOP/})"; }
b4_count() { grep -cF -- "$2" "$1" 2>/dev/null || true; }
AB=$TOP/host/kobo/boot/lib/afterboot.sh
CT=$TOP/host/kobo/boot/lib/container.sh
AC=$TOP/host/kobo/boot/action.sh
MM=$TOP/host/kobo/boot/lib/memory.sh
WG=$TOP/host/kobo/boot/lib/watchdog.sh
HS=$J/HostService.java
HR=$J/HostReq.java
DL=$J/Dl.java
BT=$TOP/bluetooth/vdbtkeys.c
AS_CONF4=$TOP/host/kobo/boot/appslim.conf

# -- 4A-1 show_ime_with_hard_keyboard=1 once per install/upgrade (never overrides a user's 0) + keep a default IME
b4_fixed "$AB" 'name="show_ime_with_hard_keyboard" value="1"' 'show_ime secure-setting check lost'
b4_fixed "$AB" "settings put secure show_ime_with_hard_keyboard 1" 'show_ime is not written'
b4_fixed "$AB" 'kept default $cur_def' 'VeraIME block no longer preserves a user default IME'
b4_fixed "$AB" 'settings get secure enabled_input_methods' 'VeraIME enabled-input-methods merge lost'
b4_fixed "$AB" '-kobo7"' 'afterboot ABV is not bumped to -kobo7'
if grep -qF -- '-kobo6"' "$AB"; then
    fail "Batch 4: afterboot ABV is still -kobo6 (show_ime block would re-run after the upgrade)"
fi
b4_ime=$(grep -nF "settings put secure show_ime_with_hard_keyboard 1" "$AB" | cut -d: -f1 | head -1)
b4_ime=${b4_ime:-0}
b4_ime0=$((b4_ime - 6)); [ "$b4_ime0" -ge 1 ] || b4_ime0=1
if [ "$b4_ime" -le 0 ] ||
    ! sed -n "${b4_ime0},${b4_ime}p" "$AB" | grep -qF 'AB_ONCE'; then
    fail "Batch 4: show_ime_with_hard_keyboard is still re-applied on every boot (no AB_ONCE gate)"
fi

# -- 4A-2 ctl trust (root OR VeraHome uid + inode) + act.ack in kfb/home + fresh act.lock/act.panel
b4_fixed "$CT" 'mkdir -p "$X/home"' 'container does not create kfb/home'
b4_fixed "$CT" 'chmod 1777 "$X"' 'display_prepare no longer leaves kfb sticky/writable'
if grep -qF 'chmod 1777 "$X" "$X/ctl"' "$CT" ||
    grep -qF 'chmod 1777 "$X" "$X/ctl" "$X/home"' "$CT"; then
    fail "Batch 4: display_prepare resets kfb/home to 1777 (undoes cmd_fifo_permissions 0700)"
fi
b4_fixed "$CT" 'chown "$vh_uid:$vh_uid" "$X/home"' 'cmd_fifo_permissions does not give kfb/home to VeraHome'
b4_fixed "$CT" 'chmod 0700 "$X/home"' 'kfb/home is never tightened to 0700'
b4_fixed "$CT" 'chmod 1777 "$X/home"' 'first boot cannot give VeraHome a writable kfb/home'
b4_fixed "$CT" 'chown 0:0 "$X/home"' 'UID-unavailable fallback leaves kfb/home unrestricted'
b4_fixed "$CT" '[ -L "$entry" ] || [ ! -f "$entry" ]' 'home sweep does not reject symlinks / non-regular entries'
b4_fixed "$CT" 'rm -rf "$entry"' 'home sweep does not drop foreign/non-regular entries'
b4_fixed "$HS" 'new File(HostLink.KFB + "home/act.ack")' 'HostService does not write home/act.ack'
b4_fixed "$HS" 'android.system.StructStat statTrustedCtl(File f)' 'HostService lost statTrustedCtl()'
b4_fixed "$HS" 'st.st_uid == android.system.Os.getuid()' 'HostService does not accept its own uid for ctl files'
b4_fixed "$HS" 'st.st_uid == 0' 'HostService no longer accepts root-owned ctl files'
b4_fixed "$HS" 'S_ISREG(st.st_mode)' 'HostService lost the regular-file check'
b4_fixed "$HS" '(ino > 0 ? (name + " " + ino + "\n") : (name + "\n"))' 'act.ack payload lost the request inode'
b4_fixed "$HS" 'writeActAck(n, st.st_ino)' 'startup scan does not ack the request inode'
b4_fixed "$HS" 'writeActAck(name, st.st_ino)' 'handle() does not ack the request inode'
b4_fixed "$HS" 'long age = System.currentTimeMillis() - lf.lastModified();' 'act.lock startup scan lost its freshness check'
b4_fixed "$HS" 'long age = System.currentTimeMillis() - pf.lastModified();' 'act.panel startup scan lost its freshness check'
if [ "$(b4_count "$HS" 'age >= -3000L && age < 3000L')" -lt 2 ]; then
    fail "Batch 4: the 3 s freshness window is not applied to both act.lock and act.panel"
fi
b4_fixed "$HS" 'if (panelReq && !LockScreen.showing()) Panel.open(HostService.this);' 'startup act.panel no longer opens the panel'
if grep -qF 'else if (panelReq' "$HS"; then
    fail "Batch 4: startup act.panel is still chained with else-if after act.lock (a no-PIN lock swallows it)"
fi
b4_fixed "$HS" 'statTrustedCtl(f);' 'handle() does not trust-check act.* requests'
b4_fixed "$HS" 'if (st == null) return;' 'handle() continues with a rejected act.* request'
if grep -qF 'isRootRegularFile' "$HS"; then fail "Batch 4: isRootRegularFile still present in HostService"; fi
if grep -qE 'CTL *\+ *"act\.ack"' "$HS"; then
    fail "Batch 4: act.ack must live in kfb/home, never kfb/ctl (CtlWatch loop)"
fi
b4_fixed "$AC" '"$X/home/act.ack"' 'watch_ctl does not check home/act.ack'
b4_fixed "$AC" 'head -n 1 "$X/home/act.ack"' 'watch_ctl does not read the ack'
b4_fixed "$AC" "stat -c '%u' \"\$X/home/act.ack\"" 'watch_ctl does not reject acks from another uid'
b4_fixed "$AC" 'verahome.uid' 'watch_ctl does not read the VeraHome uid'
b4_fixed "$AC" '[ "$_ack" = "$target $ino" ]' 'watch_ctl lost the exact inode match'
b4_fixed "$AC" '"$target "[0-9]*)' 'watch_ctl lost the legacy name+inode fallback'
b4_fixed "$AC" '长按左下角返回 Kobo' 'watch_ctl lost the Kobo no-response badge text'
b4_need "$AC" 'sleep 4' 'watch_ctl no longer keeps the 4 s Kobo wait'
check_b4_watch_ctl() (
    set -e
    R=$T/b4-watchctl
    rm -rf "$R"; mkdir -p "$R/w" "$R/x/ctl" "$R/x/home"
    : > "$R/x/ctl/cmd"   # live trees have the cmd FIFO; watch_ctl reads its gid as a uid fallback
    id -u > "$R/w/verahome.uid" || exit 1
    if ! stat -c %Y / >/dev/null 2>&1; then
        stat() {
            case "$1:$2" in
                -c:%i) command stat -f %i "$3" ;;
                -c:%u) command stat -f %u "$3" ;;
                -c:%g) command stat -f %g "$3" ;;
                *) command stat "$@" ;;
            esac
        }
    fi
    X=$R/x; W=$R/w; AL=$R/actions.log; POS=t; GESTURE_HINT=all
    sed -n '/^watch_ctl() {$/,/^}$/p' "$AC" | sed 's/^        sleep 4$/        :/' > "$R/fn.sh"
    . "$R/fn.sh"
    badge() { echo "$*" >> "$R/badges"; }
    : > "$R/badges"
    # 1. exact "<target> <inode>" ack: handled, no badge
    printf '' > "$X/ctl/act.panel"
    ino=$(stat -c '%i' "$X/ctl/act.panel")
    printf 'act.panel %s\n' "$ino" > "$X/home/act.ack"
    watch_ctl act.panel "$ino"
    wait
    if [ -s "$R/badges" ]; then exit 1; fi
    # 2. same target published again with another inode (rapid double trigger): stale ack must NOT count
    printf 'act.panel %s\n' "$((ino + 1))" > "$X/home/act.ack"
    watch_ctl act.panel "$ino"
    wait
    [ "$(wc -l < "$R/badges")" -eq 1 ] || exit 1
    # 3. ack owned by another uid than verahome.uid: forged, must NOT count
    vh=$(( $(id -u) + 1 ))
    printf '%s\n' "$vh" > "$W/verahome.uid"
    printf 'act.panel %s\n' "$ino" > "$X/home/act.ack"
    watch_ctl act.panel "$ino"
    wait
    [ "$(wc -l < "$R/badges")" -eq 2 ] || exit 1
    exit 0
)
if check_b4_watch_ctl; then
    ok "watch_ctl ack fixture: exact inode passes; stale inode and foreign-uid ack fire the badge"
else
    fail "watch_ctl ack fixture: inode matching or uid rejection is wrong"
fi

# -- 4A-3 appdata_owner_fix: no /data/user/0 walk, symlink-safe, hostreq only in data/data, strict modes
b4_fixed "$CT" 'appdata_owner_fix() {' 'container appdata_owner_fix missing'
b4_fixed "$CT" 'for ad_p in com.veradroid.home com.veradroid.ime' 'appdata_owner_fix package list wrong'
b4_fixed "$CT" 'for ad_rel in "data/data/$ad_p" "data/user_de/0/$ad_p"; do' 'appdata_owner_fix still walks unexpected data dirs'
if grep -qF 'data/user/0/$ad_p' "$CT"; then
    fail "Batch 4: appdata_owner_fix still walks /data/user/0 (symlink to /data/data: double chown + escape)"
fi
b4_fixed "$CT" 'safe_path_no_symlink "$SYS" "$ad_rel"' 'appdata_owner_fix does not verify every parent component'
b4_fixed "$CT" 'if [ "$ad_p" = com.veradroid.home ] && [ "$ad_rel" = "data/data/$ad_p" ]' 'files/hostreq is not restricted to data/data/com.veradroid.home'
b4_fixed "$CT" 'for ad_x in "$ad_d" "$ad_d/cache" "$ad_d/code_cache" "$ad_d/files" "$ad_d/shared_prefs"; do' 'appdata_owner_fix scans hostreq outside data/data'
b4_fixed "$CT" '[ "$ad_m" = 700 ]' 'appdata_owner_fix does not require exact 700 on the top-level data dir'
b4_fixed "$CT" 'find -P "$ad_d" ! -type l -exec chown' 'appdata_owner_fix follows symlinks'
b4_fixed "$CT" 'ad_chown_ok=1' 'appdata_owner_fix does not track chown success'
b4_fixed "$CT" 'ad_chmod_ok=1' 'appdata_owner_fix does not track chmod success'
b4_fixed "$CT" "{} ';'" 'appdata_owner_fix has no POSIX find -exec chown {} ; fallback'
b4_fixed "$CT" 'repair failed' 'appdata_owner_fix always logs repaired even when chown failed'
b4_fixed "$CT" 'appdata_owner_fix      #' 'container_start does not call appdata_owner_fix'
b4_fixed "$AB" 'type appdata_owner_fix >/dev/null 2>&1 && appdata_owner_fix' 'afterboot does not call appdata_owner_fix'
b4_fixed "$HR" '!dir.isDirectory() && !dir.mkdirs() && !dir.isDirectory()' 'HostReq mkdirs race window still open'
check_b4_appdata_fix() (
    set -e
    R=$T/b4-appdata
    rm -rf "$R"; mkdir -p "$R"
    # safe_path_no_symlink walks every component from /: macOS /tmp and /var are symlinks, so canonicalise the fixture.
    R=$(CDPATH= cd -- "$R" && pwd -P)
    S=$R/sys
    mkdir -p "$S/data/system" "$S/data/data/com.veradroid.home/files" \
             "$S/data/user_de/0/com.veradroid.home/files"
    printf 'com.veradroid.home 4242 0 0\n' > "$S/data/system/packages.list"
    chmod 755 "$S/data/data/com.veradroid.home" "$S/data/user_de/0/com.veradroid.home"
    if ! stat -c %Y / >/dev/null 2>&1; then
        stat() {
            case "$1:$2" in
                -c:%a) command stat -f %Lp "$3" ;;
                -c:%u) command stat -f %u "$3" ;;
                -c:%g) command stat -f %g "$3" ;;
                -c:%u:%g) printf '%s:%s\n' "$(command stat -f %u "$3")" "$(command stat -f %g "$3")" ;;
                *) command stat "$@" ;;
            esac
        }
    fi
    SYS=$S
    LOG=$R/log; : > "$LOG"
    t() { echo "$*" >> "$LOG"; }
    sed -n '/^safe_path_no_symlink() {$/,/^}$/p' "$TOP/host/kobo/boot/lib/common.sh" > "$R/fn.sh"
    sed -n '/^appdata_owner_fix() {$/,/^}$/p' "$CT" >> "$R/fn.sh"
    . "$R/fn.sh"
    # chown succeeds (the real chown cannot cross uids in the unprivileged test run)
    FIND_RC=0
    find() { return "$FIND_RC"; }
    appdata_owner_fix
    [ "$(stat -c '%a' "$S/data/data/com.veradroid.home")" = 700 ] || exit 1
    [ -d "$S/data/data/com.veradroid.home/files/hostreq" ] || exit 1
    [ ! -e "$S/data/user_de/0/com.veradroid.home/files/hostreq" ] || exit 1
    grep -qF 'data/data/com.veradroid.home(mode=755)' "$LOG" || exit 1
    grep -qF 'app data:' "$LOG" || exit 1
    grep -qF 'repaired' "$LOG" || exit 1
    grep -qF 'user_de/0/com.veradroid.home' "$LOG" || exit 1
    # chown fails: must be reported as repair failed, never as repaired
    FIND_RC=1
    chmod 755 "$S/data/data/com.veradroid.home"
    : > "$LOG"
    appdata_owner_fix
    grep -qF 'repair failed' "$LOG" || exit 1
    exit 0
)
if check_b4_appdata_fix; then
    ok "appdata_owner_fix fixture: 755 flagged, repaired -> 700; hostreq only in data/data; chown failure -> repair failed"
else
    fail "appdata_owner_fix fixture: mode 755 not flagged, hostreq leaked into user_de, or chown failure logged as repaired"
fi

# -- 4A-4 foreground WeRead -500 + VeraHome -700 floor; -800 and :seg untouched
b4_fixed "$MM" 'weread_fg_protect() {' 'memory.sh weread_fg_protect missing'
b4_fixed "$MM" '"$_wfp_cur" -gt -700' 'VeraHome floor no longer only raises the score'
b4_fixed "$MM" 'echo -700 > "/proc/$_wfp_id/oom_score_adj"' 'VeraHome -700 write lost'
b4_fixed "$MM" 'echo -500 > "/proc/$_wfp_id/oom_score_adj"' 'WeRead -500 write lost'
b4_fixed "$MM" '[ "$_wfp_cm" = com.tencent.weread.eink ] || continue' 'WeRead cmdline is not checked exactly'
b4_fixed "$MM" '"$_wfp_cur" -gt -500' 'WeRead floor can downgrade an existing protection'
b4_fixed "$MM" '"$_wfp_cur" -le 100' 'background WeRead is wrongly promoted to -500'
if grep -qF ':seg*' "$MM"; then
    fail "Batch 4: weread_fg_protect must never match a :seg* suffix"
fi
b4_fixed "$WG" '[ -f "$W/booted" ] && [ ! -f "$W/sleeping" ] && type weread_fg_protect' 'watchdog never calls weread_fg_protect on an awake booted tick'
check_b4_oom_protect() (
    set -e
    R=$T/b4-oom
    rm -rf "$R"
    mkdir -p "$R/proc/101" "$R/proc/201" "$R/proc/202" "$R/proc/203"
    # Real /proc/<pid>/cmdline is NUL-terminated with NO trailing newline: BusyBox `read` fills the
    # variable but returns 1 at EOF. Keep the fixtures byte-identical so `|| continue` would fail here.
    printf '%s\0' 'com.veradroid.home' > "$R/proc/101/cmdline"; echo -800 > "$R/proc/101/oom_score_adj"
    printf '%s\0' 'com.veradroid.home' > "$R/proc/203/cmdline"; echo 0 > "$R/proc/203/oom_score_adj"
    printf '%s\0' 'com.tencent.weread.eink' > "$R/proc/201/cmdline"; echo 0 > "$R/proc/201/oom_score_adj"
    printf '%s\0' 'com.tencent.weread.eink:seg' > "$R/proc/202/cmdline"; echo 0 > "$R/proc/202/oom_score_adj"
    pidof() {
        case "$1" in
            com.veradroid.home) echo '101 203' ;;
            com.tencent.weread.eink) echo '201 202' ;;
            *) return 1 ;;
        esac
    }
    sed -n '/^weread_fg_protect()/,/^}/p' "$MM" | sed "s#/proc/#$R/proc/#g" > "$R/fn.sh"
    . "$R/fn.sh"
    weread_fg_protect
    [ "$(cat "$R/proc/101/oom_score_adj")" = -800 ] || exit 1   # never downgrade Kobo's -800
    [ "$(cat "$R/proc/203/oom_score_adj")" = -700 ] || exit 1
    [ "$(cat "$R/proc/201/oom_score_adj")" = -500 ] || exit 1
    [ "$(cat "$R/proc/202/oom_score_adj")" = 0 ] || exit 1      # :seg untouched
    echo 500 > "$R/proc/201/oom_score_adj"
    weread_fg_protect
    [ "$(cat "$R/proc/201/oom_score_adj")" = 500 ] || exit 1    # background WeRead untouched
    exit 0
)
if check_b4_oom_protect; then
    ok "weread_fg_protect: -800 kept, VeraHome -> -700, foreground WeRead -> -500, :seg and background WeRead untouched"
else
    fail "weread_fg_protect behavioural fixture: wrong oom_score_adj transition"
fi

# -- 4B-1 epd.c live ROT clear + big_streak/last_big_ms committed only after a successful push
b4_fixed "$EPD" 'if (cur_y8) memset(cur_y8, 0xff, (size_t)W * H);' 'ROT no longer clears cur_y8 on every live rotation'
if grep -qF 'r == 180 && VW < W' "$EPD"; then
    fail "Batch 4: ROT clear still limited to 180/VW<W"
fi
b4_fixed "$EPD" 'qp_valid = 0; qp_n = 0; qp_lowq = 0;' 'ROT does not reset the quality-pass state'
b4_fixed "$EPD" 'scroll_dirty = 0; scroll_raw_y8 = 0;' 'ROT does not reset scroll state'
b4_fixed "$EPD" 'static int big_streak = 0;' 'big_streak counter missing'
b4_fixed "$EPD" 'int next_big_streak = big_streak;' 'epd does not stage big_streak before pacing/hold/flash checks'
b4_fixed "$EPD" 'next_big_streak = big_streak + 1;' 'epd big_streak never advances'
b4_fixed "$EPD" 'next_big_streak >= 2' 'DU burst no longer requires 3+ large frames'
b4_fixed "$EPD" 'last_big_ms > 0 && t - last_big_ms < flip_gap_ms && next_big_streak >= 2' 'epd burst no longer checks the previous large frame'
if grep -qF 'big_streak++' "$EPD"; then
    fail "Batch 4: epd big_streak is still mutated before the frame is actually pushed"
fi
if grep -qE '^    if \(mode != M_FULL && big\) last_big_ms = t;$' "$EPD"; then
    fail "Batch 4: epd last_big_ms is still primed before pacing/hold/flash early returns"
fi
b4_pace=$(grep -n 'if (ov \* 2 >= total) return 2;' "$EPD" | cut -d: -f1 | head -1)
b4_push=$(grep -n 'big_streak = next_big_streak;' "$EPD" | cut -d: -f1 | head -1)
if [ -z "$b4_pace" ] || [ -z "$b4_push" ] || [ "$b4_push" -le "$b4_pace" ]; then
    fail "Batch 4: epd commits big_streak before the pace return 2 / hold return 1 early exits"
fi
if [ "$(b4_count "$EPD" 'big_streak = next_big_streak;')" -lt 3 ]; then
    fail "Batch 4: epd is missing a post-push big_streak commit (Kobo anim / MTK anim / main loop)"
fi
if [ "$(b4_count "$EPD" 'if (mode != M_FULL && big) last_big_ms = t;')" -lt 3 ]; then
    fail "Batch 4: epd is missing a post-push last_big_ms commit (Kobo anim / MTK anim / main loop)"
fi
b4_fixed "$EPD" 'int rc = push_region(0, 0, W, H, M_FULL);' 'epd NEWWIN full flash no longer checks the push result'
b4_fixed "$EPD" 'frame_big = 0; g_burst = 0; g_scroll = 0;' 'epd main loop lost its frame-state reset'
b4_fixed "$EPD" 'kobo_wipe_y8' 'Kobo strip-wipe lost'
b4_fixed "$EPD" 'g_has_eclipse' 'Kobo Eclipse waveform logic lost'
b4_fixed "$EPD" 'prev_has_heavy' 'Kobo heavy-page flash logic lost'
b4_fixed "$EPD" '#include <arm_neon.h>' 'Kobo NEON conversion lost'

# -- 4B-2 VeraIME 0.26.1: surrogate backspace, per-app DPI/fontScale, one-tap 收起
IME=$TOP/android/packages/VeraIME
b4_fixed "$IME/AndroidManifest.xml" 'android:versionCode="73"' 'VeraIME versionCode != 73'
b4_fixed "$IME/AndroidManifest.xml" 'android:versionName="0.26.1"' 'VeraIME versionName != 0.26.1'
VIS=$IME/src/com/veradroid/ime/VeraImeService.java
CB=$IME/src/com/veradroid/ime/CandidateBar.java
b4_fixed "$VIS" 'Character.isSurrogatePair(before.charAt(0), before.charAt(1))' 'surrogate-pair safe backspace lost'
b4_fixed "$VIS" 'lastDensityDpi = dm.densityDpi;' 'per-app density tracking lost'
b4_fixed "$VIS" 'Float.compare(fontScale, lastFontScale) == 0' 'fontScale rebuild detection lost'
b4_fixed "$VIS" 'bar.setOnHide(new Runnable()' 'candidate bar hide callback not wired'
b4_fixed "$VIS" 'requestHideSelf(0)' '收起 does not hide the IME'
b4_fixed "$VIS" 'pinyin.tsv' 'Kobo pinyin.tsv fallback lost'
b4_fixed "$VIS" 'onTrimMemory' 'Kobo onTrimMemory lost'
b4_fixed "$VIS" 'private void onShiftClick()' 'Kobo onShiftClick lost'
b4_fixed "$CB" 'HIDE = -4' 'CandidateBar HIDE target missing'
b4_fixed "$CB" 'private float hideW()' 'CandidateBar 收起 width missing'
b4_fixed "$CB" 'private float hideRight(int w)' 'CandidateBar right-edge alignment missing'
b4_fixed "$CB" '"收起"' 'CandidateBar 收起 label missing'

# -- 4B-3 universal Bluetooth page-turner protocols + pass-through / double-flip / held-key fixes
for b4_t in EV_REL REL_WHEEL REL_HWHEEL EV_ABS ABS_MT_POSITION_X BTN_TOUCH emit_turn mono_ms '#ifdef BTN_SOUTH' '--no-kindle-pt' '--map' '--swap' '--conf' '--action' '--state'; do
    b4_fixed "$BT" "$b4_t" "vdbtkeys missing $b4_t"
done
if grep -qF 'now_ms' "$BT"; then
    fail "Batch 4: vdbtkeys still defines/uses now_ms alongside mono_ms"
fi
b4_fixed "$BT" 'static long long last = 1;' 'vdbtkeys mono_ms does not preserve the last good timestamp'
b4_fixed "$BT" 'long long rel_ts_ms;' 'vdbtkeys rel_ts_ms is not long long'
b4_fixed "$BT" 'long long last_swipe_ms;' 'vdbtkeys last_swipe_ms is not long long'
b4_fixed "$BT" 'dv->abs_touch = 0;' 'vdbtkeys does not clear abs state on release/close'
b4_fixed "$BT" 'dv->rel_x = dv->rel_y = 0;' 'vdbtkeys does not clear rel state on release/close'
b4_fixed "$BT" 'dv->rel_btn = 0;' 'vdbtkeys does not clear rel_btn on release/close'
b4_fixed "$BT" 'int rel_btn;' 'vdbtkeys has no rel_btn state'
b4_fixed "$BT" 'if (!dv->rel_btn) continue;' 'vdbtkeys still turns pages on plain mouse movement'
b4_fixed "$BT" 'if (c == BTN_LEFT) {' 'vdbtkeys does not arm rel_btn from BTN_LEFT'
b4_fixed "$BT" 'if (c == BTN_RIGHT) continue;' 'vdbtkeys forwards unadvertised BTN_RIGHT to Android'
b4_fixed "$BT" 'btkeys_ref[m] != 0' 'vdbtkeys emit_turn can emit an EV_KEY 0 that cuts off a held key'
b4_fixed "$BT" 'held, skipped' 'vdbtkeys emit_turn lost the held-key skip log'
b4_fixed "$BT" 'm < 0 || m >= KEY_CNT' 'vdbtkeys emit_turn does not bound-check the remapped key'
for b4_kskip in KEY_BACK KEY_PLAYPAUSE BTN_LEFT BTN_RIGHT; do
    if sed -n '/^static int direction(int code) {$/,/^}$/p' "$BT" |
        grep -qE "(^|[^A-Za-z0-9_])$b4_kskip([^A-Za-z0-9_]|$)"; then
        fail "Batch 4: vdbtkeys direction() still swallows $b4_kskip instead of passing it through"
    fi
done
for b4_pk in KEY_PLAYPAUSE KEY_BACK; do
    sed -n '/^static const int pt_keys\[\] =/,/};/p' "$BT" | grep -qF -- "$b4_pk" ||
        fail "Batch 4: vdbtkeys pt_keys[] no longer declares $b4_pk"
done

# -- 4B-4 Tomato Novel login / long-link fix (rules kept but commented out)
for b4_c in com.a.d.DpProvider com.bytedance.common.wschannel.server.WsChannelService com.bytedance.common.wschannel.client.WsClientService; do
    grep -qE "^# com\.dragon\.read \* $b4_c([[:space:]]|$)" "$AS_CONF4" || fail "Batch 4: $b4_c is not commented out"
    if awk '/^[ \t]*(#|$)/ {next} {print $3}' "$AS_CONF4" | grep -qxF "$b4_c"; then
        fail "Batch 4: $b4_c is still active"
    fi
done
b4_fixed "$AS_CONF4" '# 保留：避免影响字节登录/会话初始化' 'Tomato DpProvider reason comment lost'
b4_fixed "$AS_CONF4" '# 保留：避免影响字节登录/长连接会话' 'Tomato WsChannel reason comment lost'
if awk '/^[ \t]*(#|$)/ {next} $1 == "com.tencent.weread.eink" { line=$0; sub(/[ \t]*#.*/, "", line); if (line ~ /[Ss]egment/) found=1 } END { exit !found }' "$AS_CONF4"; then
    fail "Batch 4: WeRead SegmentService/:seg must never be added to appslim.conf"
fi

# -- 4B-5 Dl.java: capped adaptive segments, retry, 30 s read timeout, fallbacks kept
b4_fixed "$DL" 'static final int MAX_SEGS = 4;' 'Dl MAX_SEGS is not capped at 4'
if grep -qF 'MAX_SEGS = 8' "$DL"; then fail "Batch 4: Dl MAX_SEGS=8 breaks the 512 MB Kobo cap"; fi
b4_fixed "$DL" 'static final int SEG_RETRIES = 2;' 'Dl per-segment retry count missing'
b4_fixed "$DL" 'static final long SEG_MIN = 1L << 20;' 'Dl SEG_MIN is not 1 MB'
b4_fixed "$DL" 'static int segCount(long size)' 'Dl segCount missing'
b4_fixed "$DL" 'if (planned > MAX_SEGS) { clear(out); planned = 0; }' 'Dl can resume a >MAX_SEGS plan'
b4_fixed "$DL" 'Math.min(segs, segCount(size))' 'Dl does not apply the adaptive segment count'
b4_fixed "$DL" 'h.setReadTimeout(30000);' 'Dl range read timeout is not 30 s'
b4_fixed "$DL" 'fallback200[0]' 'Dl HTTP 200 (no-Range) fallback lost'
b4_fixed "$DL" 'ts.add(t);' 'Dl no longer completes the thread list before starting segments'
b4_fixed "$DL" 'new Meter(usable(cands, slow).size() > 1)' 'Dl canSwitch from usable() lost'


# 16c. Batch A: P0 security & release-versioning regressions (S1-S5, R1).
SET=$TOP/host/kobo/boot/lib/settings.sh
LU=$TOP/host/kobo/boot/lib/localupdate.sh
ST=$TOP/host/kobo/boot/lib/status.sh
CMD=$TOP/host/kobo/boot/lib/cmd.sh
BR=$TOP/tools/kobo/build-release.sh

# -- A-S1: HostService authenticates EVERY ctl/ request at handle() entry -------------
a_h_handle=$(awk '/^    private void handle\(String name\) \{/{f=1} f{print} f&&/^    \}$/{exit}' "$HS")
a_h_stat=$(printf '%s\n' "$a_h_handle" | grep -n 'statTrustedCtl(f);' | head -1 | cut -d: -f1)
a_h_tmp=$(printf '%s\n' "$a_h_handle" | grep -n 'name.endsWith(".tmp")' | head -1 | cut -d: -f1)
a_h_app=$(printf '%s\n' "$a_h_handle" | grep -n 'if (name.equals("app"))' | head -1 | cut -d: -f1)
a_h_storage=$(printf '%s\n' "$a_h_handle" | grep -n '} else if (name.equals("storage.notice"))' | head -1 | cut -d: -f1)
a_h_notice=$(printf '%s\n' "$a_h_handle" | grep -n '} else if (name.startsWith("notice."))' | head -1 | cut -d: -f1)
a_h_usb=$(printf '%s\n' "$a_h_handle" | grep -n '} else if (name.equals("usb.ask"))' | head -1 | cut -d: -f1)
a_h_usbg=$(printf '%s\n' "$a_h_handle" | grep -n '} else if (name.equals("usb.gone"))' | head -1 | cut -d: -f1)
a_h_lock=$(printf '%s\n' "$a_h_handle" | grep -n '} else if (name.equals("lock.reset"))' | head -1 | cut -d: -f1)
a_h_act=$(printf '%s\n' "$a_h_handle" | grep -n '} else if (name.startsWith("act."))' | head -1 | cut -d: -f1)
a_s1=1
for a_h_x in "$a_h_stat" "$a_h_tmp" "$a_h_app" "$a_h_storage" "$a_h_notice" "$a_h_usb" "$a_h_usbg" "$a_h_lock" "$a_h_act"; do
    [ -n "$a_h_x" ] || a_s1=0
done
if [ "$a_s1" = 1 ] && [ "$a_h_stat" -gt "$a_h_tmp" ] &&
    [ "$a_h_stat" -lt "$a_h_app" ] && [ "$a_h_stat" -lt "$a_h_storage" ] &&
    [ "$a_h_stat" -lt "$a_h_notice" ] && [ "$a_h_stat" -lt "$a_h_usb" ] &&
    [ "$a_h_stat" -lt "$a_h_usbg" ] && [ "$a_h_stat" -lt "$a_h_lock" ] &&
    [ "$a_h_stat" -lt "$a_h_act" ]; then
    ok "S1 HostService: statTrustedCtl(f) runs at handle() entry before every ctl branch"
else
    fail "S1 HostService: a ctl branch (app/storage.notice/notice.*/usb.*/lock.reset/act.*) runs before the trust check"
fi
a_h_allow=$(printf '%s\n' "$a_h_handle" | grep -n 'if (!handled) return;' | head -1 | cut -d: -f1)
a_h_file=$(printf '%s\n' "$a_h_handle" | grep -n 'File f = new File(HostLink.CTL + name);' | head -1 | cut -d: -f1)
if [ -n "$a_h_allow" ] && [ -n "$a_h_file" ] && [ -n "$a_h_stat" ] &&
    [ "$a_h_allow" -lt "$a_h_file" ] && [ "$a_h_allow" -lt "$a_h_stat" ]; then
    ok "S1 HostService: non-consumed ctl names (cmd FIFO, status, settings.new, ...) return before exists/lstat"
else
    fail "S1 HostService: handle() still stats/deletes unhandled ctl names (cmd FIFO would be rejected/deleted)"
fi
if printf '%s' "$a_h_handle" | grep -qE 'name\.equals\("(cmd|status|storage|bt\.status|offlineupd\.result)"\)'; then
    fail "S1 HostService: handle() allowlist includes a ctl name it does not consume"
else
    ok "S1 HostService: handle() allowlist is limited to the requests it actually consumes"
fi
a_h_null=$(printf '%s\n' "$a_h_handle" | grep -n 'if (st == null) return;' | head -1 | cut -d: -f1)
if [ -n "$a_h_null" ] && [ "$a_h_null" -eq "$((a_h_stat + 1))" ]; then
    ok "S1 HostService: a rejected ctl request returns before dispatch"
else
    fail "S1 HostService: a rejected ctl request is not returned on"
fi
if printf '%s' "$a_h_handle" | grep -q 'f.delete();'; then
    fail "S1 HostService: handle() still uses bare f.delete() instead of deleteCtl(f)"
elif [ "$(printf '%s\n' "$a_h_handle" | grep -cF 'statTrustedCtl(f);')" -eq 1 ] &&
    printf '%s' "$a_h_handle" | grep -qF 'writeActAck(name, st.st_ino);'; then
    ok "S1 HostService: deleteCtl() used consistently and act.* reuses the entry stat for the ack inode"
else
    fail "S1 HostService: act.* does not reuse the handle() stat for the ack inode"
fi
grep -qF 'handle("lock.reset");' "$HS" &&
    ok "S1 HostService: startup lock.reset still goes through the authenticated handle()" ||
    fail "S1 HostService: startup lock.reset dispatch lost"

# -- A-S2: no legacy ctl triggers; settings.new is type/owner checked ------------------
if grep -Eq '\$X/ctl/(diag|stop|restart|exit)([^.]|$)' "$WG"; then
    fail "S2 watchdog: legacy ctl/diag|stop|restart|exit file triggers are still present"
else
    ok "S2 watchdog: exit/stop/restart/diag only via the authenticated cmd FIFO (no ctl file triggers)"
fi
grep -qF '[ -f "$X/ctl/settings.new" ] && settings_apply' "$WG" &&
    ok "S2 watchdog: ctl/settings.new is still routed through settings_apply" ||
    fail "S2 watchdog: ctl/settings.new handling lost"
a_s_body=$(awk '/^settings_apply\(\) \{/{f=1} f{print} f&&/^}$/{exit}' "$SET")
a_s_mv=$(printf '%s\n' "$a_s_body" | grep -n 'mv -f "$X/ctl/settings.new" "$sfile"' | head -1 | cut -d: -f1)
a_s_type=$(printf '%s\n' "$a_s_body" | grep -n 'sfile_ok=1' | head -1 | cut -d: -f1)
a_s_stat=$(printf '%s\n' "$a_s_body" | grep -n "su=\$(stat -c '%u' \"\$sfile\"" | head -1 | cut -d: -f1)
a_s_uid=$(printf '%s\n' "$a_s_body" | grep -n 'W/verahome.uid' | head -1 | cut -d: -f1)
a_s_log=$(printf '%s\n' "$a_s_body" | grep -n 'rejected untrusted settings.new' | head -1 | cut -d: -f1)
if [ -n "$a_s_mv" ] && [ -n "$a_s_type" ] && [ -n "$a_s_stat" ] && [ -n "$a_s_uid" ] && [ -n "$a_s_log" ] &&
    [ "$a_s_mv" -lt "$a_s_type" ] && [ "$a_s_type" -lt "$a_s_stat" ] && [ "$a_s_stat" -lt "$a_s_log" ]; then
    ok "S2 settings_apply: request moved into root-owned \$W before regular-file/owner checks"
else
    fail "S2 settings_apply: settings.new is still trusted before the type/owner check (TOCTOU)"
fi
grep -qF 'type verahome_uid >/dev/null 2>&1' "$SET" &&
    grep -qE "case \"\\\$vh_uid\" in ''\\|\\*\\[!0-9\\]\\*\\)" "$SET" &&
    ok "S2 settings_apply: VeraHome UID read from verahome.uid with numeric validation + verahome_uid fallback" ||
    fail "S2 settings_apply: VeraHome UID resolution/validation missing"
grep -qF "sn=\$(stat -c '%h' \"\$sfile\"" "$SET" &&
    grep -qF '[ "$sn" != 1 ]' "$SET" &&
    grep -qF 'st.st_nlink == 1' "$HS" &&
    ok "R3: settings_apply and statTrustedCtl reject hardlinked requests (nlink != 1)" ||
    fail "R3: hardlink protection (st_nlink / stat %h) missing"

check_a_settings_apply() (
    set +eu
    R=$T/settings-apply; W=$R/w; X=$R/x; SYS=$R/sys
    rm -rf "$R"; mkdir -p "$W" "$X/ctl" "$SYS" || exit 1
    . "$SET" || exit 1
    LOG=$R/log; : > "$LOG"
    t() { echo "$*" >> "$LOG"; }
    settings_conf_set() { return 0; }
    settings_load() { :; }
    settings_publish() { :; }
    epd_send() { :; }
    epd_send_scroll() { :; }
    skia_opt_sync() { :; }
    gestures_write() { :; }
    rotate_apply() { :; }
    status_write() { :; }
    FAKE_UID=0
    FAKE_NLINK=1
    stat() {
        if [ "$1" = "-c" ] && [ "$2" = "%u" ]; then printf '%s\n' "$FAKE_UID"; return 0; fi
        if [ "$1" = "-c" ] && [ "$2" = "%h" ]; then printf '%s\n' "$FAKE_NLINK"; return 0; fi
        command stat "$@"
    }
    mk_settings() { printf 'KFB_CONTRAST=1.5\n' > "$X/ctl/settings.new"; }
    # 1. symlink -> type rejection, logged with an unknown uid.
    printf 'KFB_CONTRAST=1.5\n' > "$R/evil"
    ln -s "$R/evil" "$X/ctl/settings.new"
    settings_apply 2>/dev/null && exit 1
    grep -qF 'rejected untrusted settings.new (uid=?)' "$LOG" || exit 1
    [ ! -e "$W/settings.apply."* ] 2>/dev/null || exit 1
    : > "$LOG"
    # 2. regular file, foreign uid (9999) vs verahome.uid=4242 -> rejected.
    mk_settings; printf '4242\n' > "$W/verahome.uid"; FAKE_UID=9999
    settings_apply 2>/dev/null && exit 1
    grep -qF 'rejected untrusted settings.new (uid=9999)' "$LOG" || exit 1
    : > "$LOG"
    # 3. host root (uid 0) -> accepted.
    mk_settings; FAKE_UID=0
    settings_apply 2>/dev/null || exit 1
    # 3b. root-owned but hardlinked (nlink=2) -> rejected.
    mk_settings; FAKE_UID=0; FAKE_NLINK=2
    settings_apply 2>/dev/null && exit 1
    grep -qF 'rejected untrusted settings.new (uid=0)' "$LOG" || exit 1
    FAKE_NLINK=1
    : > "$LOG"
    # 4. VeraHome's own uid 4242 (from verahome.uid) -> accepted.
    mk_settings; FAKE_UID=4242
    settings_apply 2>/dev/null || exit 1
    # 5. verahome.uid missing -> verahome_uid() fallback accepted.
    rm -f "$W/verahome.uid"; verahome_uid() { printf '4242\n'; }
    mk_settings; FAKE_UID=4242
    settings_apply 2>/dev/null || exit 1
    # 6. no trusted UID source at all -> only root accepted.
    unset -f verahome_uid
    mk_settings; FAKE_UID=4242
    settings_apply 2>/dev/null && exit 1
    grep -qF 'rejected untrusted settings.new (uid=4242)' "$LOG" || exit 1
    # 7. non-numeric verahome.uid is ignored, not trusted.
    printf 'not-a-uid\n' > "$W/verahome.uid"
    mk_settings; FAKE_UID=4242
    settings_apply 2>/dev/null && exit 1
    mk_settings; FAKE_UID=0
    settings_apply 2>/dev/null || exit 1
    exit 0
)
if check_a_settings_apply; then
    ok "S2 settings_apply fixture: symlink/foreign uid/hardlink rejected; root + VeraHome uid accepted; invalid uid ignored"
else
    fail "S2 settings_apply fixture: trust check accepted a symlink/foreign owner or rejected a trusted request"
fi

# -- A-S3: epd.c D-parser bounds, int64 clipping, malloc overflow guards ---------------
a_d_block=$(awk '/sscanf\(line, "D %d %d %d %d %c"/{f=1} f{print} f&&/^            }$/{exit}' "$EPD")
a_d_wh=$(printf '%s\n' "$a_d_block" | grep -n 'if (w <= 0 || h <= 0)' | head -1 | cut -d: -f1)
a_d_i64=$(printf '%s\n' "$a_d_block" | grep -n 'long long dx0 = 0, dy0 = 0, dx1 = 0, dy1 = 0;' | head -1 | cut -d: -f1)
a_d_clamp=$(printf '%s\n' "$a_d_block" | grep -n 'if (dx1 > LW) dx1 = LW;' | head -1 | cut -d: -f1)
a_d_empty=$(printf '%s\n' "$a_d_block" | grep -n 'if (dx1 <= dx0 || dy1 <= dy0) d_bad = 1;' | head -1 | cut -d: -f1)
a_d_box=$(printf '%s\n' "$a_d_block" | grep -n 'bx0 = cx0' | head -1 | cut -d: -f1)
if [ -n "$a_d_wh" ] && [ -n "$a_d_i64" ] && [ -n "$a_d_clamp" ] && [ -n "$a_d_empty" ] && [ -n "$a_d_box" ] &&
    [ "$a_d_i64" -lt "$a_d_clamp" ] && [ "$a_d_clamp" -lt "$a_d_empty" ] &&
    [ "$a_d_empty" -lt "$a_d_box" ] &&
    ! printf '%s' "$a_d_block" | grep -qE 'bx1 = x \+ w|if \(x \+ w > bx1\)'; then
    ok "S3 epd.c: D rejects only w/h<=0, int64-clamps partial/stride-wide rects and merges clipped bounds"
else
    fail "S3 epd.c: D still drops partial rects or merges with overflowing x + w"
fi
grep -qF 'long long x0 = x, y0 = y, x1 = (long long)x + w, y1 = (long long)y + h;' "$EPD" &&
    grep -qF 'if (x1 <= x0 || y1 <= y0) return 0;' "$EPD" &&
    ok "S3 epd.c: push() clips with int64 x0/y0/x1/y1 before converting back to int" ||
    fail "S3 epd.c: push() still clips with int x + w (signed overflow)"
if [ "$(grep -cF 'SIZE_MAX / (size_t)h' "$EPD")" -ge 3 ]; then
    ok "S3 epd.c: all three (size_t)w*h allocations have a SIZE_MAX overflow guard"
else
    fail "S3 epd.c: a malloc((size_t)w * (size_t)h) path is missing its overflow guard"
fi
grep -qF 'if (a < 0) a = 0;' "$EPD" && grep -qF 'if (b > LH) b = LH;' "$EPD" &&
    ok "S3 epd.c: P command clamps ry0/ry1 to [0, LH] defensively" ||
    fail "S3 epd.c: P command ry0/ry1 clamping lost"
A_ZIG=$TOP/build/tools/ziglang/zig
[ -x "$A_ZIG" ] || A_ZIG=$(command -v zig 2>/dev/null || true)
A_FB=${FBINK_DIR:-$TOP/third_party/fbink}
if [ -n "$A_ZIG" ] && [ -x "$A_ZIG" ] && [ -f "$A_FB/fbink.h" ]; then
    mkdir -p "$T/zig-cache"
    if ZIG_GLOBAL_CACHE_DIR="$T/zig-cache" ZIG_LOCAL_CACHE_DIR="$T/zig-cache" \
        "$A_ZIG" cc -target arm-linux-musleabihf -mcpu=cortex_a9 -mfpu=neon -static -O2 -pthread \
        -DFBINK_FOR_KOBO -DFBINK_MINIMAL -DFBINK_WITH_IMAGE -DFBINK_WITH_DRAW \
        -I "$TOP/display" -I "$A_FB" -I "$A_FB/i2c-tools/include" \
        -Wall -Wextra -c "$EPD" -o "$T/epd-arm.o" 2>"$T/epd-warn.txt"; then
        if [ -s "$T/epd-warn.txt" ]; then
            fail "S3 epd.c ARM compile emitted warnings: $(head -3 "$T/epd-warn.txt" | tr '\n' ' ')"
        else
            ok "S3 epd.c compiles warning-free for ARMv7 Cortex-A9 with Zig"
        fi
    else
        fail "S3 epd.c ARM compile failed: $(head -3 "$T/epd-warn.txt" 2>/dev/null | tr '\n' ' ')"
    fi
else
    skip "S3 epd.c ARM compile skipped (Zig/FBInk checkout not available)"
fi

# -- A-S5: /data/local/tmp + WeRead font extraction hardening --------------------------
if grep -qE 'chmod 777 .*data/local/tmp' "$CT" "$SET" "$CMD"; then
    fail "S5: a host script still chmods /data/local/tmp 777"
else
    ok "S5: /data/local/tmp is never chmod 777 (container/install/settings)"
fi
if grep -qF 'chown 0:0 "$R/data/local/tmp"' "$CT" &&
    grep -qF 'chmod 755 "$R/data/local/tmp"' "$CT" &&
    grep -qF 'chown 0:0 "$SYS/data/local/tmp"' "$CT" &&
    grep -qF 'chmod 755 "$SYS/data/local/tmp"' "$CT"; then
    ok "S5 container.sh: container /data/local/tmp forced root-owned 0755 (media dirs stay 777)"
else
    fail "S5 container.sh: /data/local/tmp ownership/mode hardening missing"
fi
grep -qF 'for _lt in "$SYS/data/local/tmp"/*' "$CT" &&
    grep -qF 'rm -rf "$_lt"' "$CT" &&
    grep -qF '"$SYS/data/local/tmp"/.vdinst.*' "$CT" &&
    grep -qF '"$SYS/data/local/tmp"/.wv.*' "$CT" &&
    grep -qF '"$SYS/data/local/tmp"/.kobo.*' "$CT" &&
    grep -qF '"$SYS/data/local/tmp"/.wprof.*' "$CT" &&
    grep -qF '"$SYS/data/local/tmp/kobo-fonts"/.font.*' "$CT" &&
    ok "R3/R4 container.sh: sweeps planted entries + orphaned .vdinst/.wv/.kobo/.wprof/.font temps" ||
    fail "R3/R4 container.sh: planted entries or orphaned temp files are not swept"
IS=$TOP/host/kobo/boot/init-sysimg.sh
if grep -qF 'chown 0:0 "$MP/data/local/tmp"' "$IS" &&
    ! grep -qE 'chmod 777 .*data/local/tmp' "$IS"; then
    ok "R3 init-sysimg.sh: /data/local/tmp root-owned 0755 (media dirs stay 777)"
else
    fail "R3 init-sysimg.sh: still creates a world-writable /data/local/tmp"
fi
if grep -qF 'mktemp "$SYS/data/local/tmp/.wv.XXXXXX"' "$AB" &&
    grep -qF 'mktemp "$SYS/data/local/tmp/.vdinst.XXXXXX"' "$AB" &&
    ! grep -qE '> \$SYS/data/local/tmp/webview-command-line|cp "\$f" \$SYS/data/local/tmp/vdinst.apk' "$AB"; then
    ok "R3 afterboot.sh: webview-command-line and vdinst.apk use mktemp + chmod 644 + mv"
else
    fail "R3 afterboot.sh: fixed-path writes into /data/local/tmp remain"
fi
CP=$TOP/host/kobo/boot/lib/compile.sh
if grep -qF 'mktemp "$SYS/data/local/tmp/.wprof.XXXXXX"' "$CP" &&
    ! grep -qF 'touch "$wp_st"' "$CP"; then
    ok "R3 compile.sh: WeRead profile stamp is replaced via mktemp + mv, not bare touch"
else
    fail "R3 compile.sh: profile stamp can follow a planted symlink/dir"
fi
if grep -qF '[ -L "$wr_dir" ] || [ ! -d "$wr_dir" ] ||' "$CT" &&
    grep -qF 'stat -c '\''%u'\'' "$wr_dir"' "$CT" &&
    grep -qF 'rm -rf "$wr_dir"' "$CT" &&
    grep -qF '[ -L "$wr_font" ] && rm -f "$wr_font"' "$CT" &&
    grep -qF 'mktemp "$wr_dir/.font.XXXXXX"' "$CT" &&
    grep -qF 'rm -f "$wr_tmp"' "$CT"; then
    ok "S5 container.sh: symlinked/app-owned kobo-fonts + font symlink purged, unique mktemp extraction"
else
    fail "S5 container.sh: WeRead font extraction can follow a planted symlink or use a fixed tmp name"
fi
if grep -qF 'chown 0:0 "$SYS/data/local/tmp"' "$SET" &&
    grep -qF 'chmod 755 "$SYS/data/local/tmp"' "$SET" &&
    [ "$(grep -cF 'mktemp "$SYS/data/local/tmp/.kobo.XXXXXX"' "$SET")" -ge 2 ] &&
    grep -qF 'mv -f "$skia_tmp" "$SYS/data/local/tmp/kobo-skia-all"' "$SET" &&
    grep -qF 'mv -f "$skia_tmp" "$SYS/data/local/tmp/kobo-font-gamma"' "$SET" &&
    grep -qF 'rm -rf "$SYS/data/local/tmp/kobo-skia-all"' "$SET" &&
    grep -qF '[ -d "$SYS/data/local/tmp/kobo-font-gamma" ]' "$SET"; then
    ok "S5 settings.sh: root-owned 0755 tmp and atomic kobo-skia-all/kobo-font-gamma writes (dirs too)"
else
    fail "S5 settings.sh: skia/font-gamma files are still written through a fixed/symlinked path"
fi
check_a_skia() (
    set +eu
    R=$T/skia-sync; SYS=$R/sys
    rm -rf "$R"; mkdir -p "$SYS/data/local/tmp" "$R/victim" || exit 1
    a_smode() { if stat -c '%a' "$1" >/dev/null 2>&1; then stat -c '%a' "$1"; else stat -f '%Lp' "$1"; fi; }
    chmod 777 "$SYS/data/local/tmp"
    printf 'victim\n' > "$R/victim/target"
    ln -s "$R/victim/target" "$SYS/data/local/tmp/kobo-skia-all"
    ln -s "$R/victim/target" "$SYS/data/local/tmp/kobo-font-gamma"
    . "$SET" || exit 1
    KFB_SKIA_OPT=1; KFB_FONT_GAMMA=3
    skia_opt_sync 2>/dev/null || exit 1
    [ "$(cat "$R/victim/target")" = victim ] || exit 1
    [ ! -L "$SYS/data/local/tmp/kobo-skia-all" ] || exit 1
    [ ! -L "$SYS/data/local/tmp/kobo-font-gamma" ] || exit 1
    [ "$(cat "$SYS/data/local/tmp/kobo-skia-all")" = 1 ] || exit 1
    [ "$(cat "$SYS/data/local/tmp/kobo-font-gamma")" = 3 ] || exit 1
    [ "$(a_smode "$SYS/data/local/tmp/kobo-skia-all")" = 644 ] || exit 1
    [ "$(a_smode "$SYS/data/local/tmp/kobo-font-gamma")" = 644 ] || exit 1
    [ "$(a_smode "$SYS/data/local/tmp")" = 755 ] || exit 1
    # Planted directories must be replaced by regular 0644 files.
    rm -f "$SYS/data/local/tmp/kobo-skia-all" "$SYS/data/local/tmp/kobo-font-gamma"
    mkdir -p "$SYS/data/local/tmp/kobo-skia-all/sub" "$SYS/data/local/tmp/kobo-font-gamma/sub" || exit 1
    KFB_SKIA_OPT=1; KFB_FONT_GAMMA=1
    skia_opt_sync 2>/dev/null || exit 1
    [ -f "$SYS/data/local/tmp/kobo-skia-all" ] && [ ! -d "$SYS/data/local/tmp/kobo-skia-all" ] || exit 1
    [ -f "$SYS/data/local/tmp/kobo-font-gamma" ] && [ ! -d "$SYS/data/local/tmp/kobo-font-gamma" ] || exit 1
    [ "$(cat "$SYS/data/local/tmp/kobo-skia-all")" = 1 ] || exit 1
    [ "$(cat "$SYS/data/local/tmp/kobo-font-gamma")" = 1 ] || exit 1
    # KFB_SKIA_OPT=0 must remove a planted directory too.
    rm -f "$SYS/data/local/tmp/kobo-skia-all"; mkdir -p "$SYS/data/local/tmp/kobo-skia-all/sub" || exit 1
    KFB_SKIA_OPT=0; KFB_FONT_GAMMA=2
    skia_opt_sync 2>/dev/null || exit 1
    [ ! -e "$SYS/data/local/tmp/kobo-skia-all" ] || exit 1
    [ "$(cat "$SYS/data/local/tmp/kobo-font-gamma")" = 2 ] || exit 1
    exit 0
)
if check_a_skia; then
    ok "S5 skia_opt_sync fixture: 0755 tmp, symlink/dir targets replaced, atomic 0644 writes, KFB_SKIA_OPT=0 removes dirs"
else
    fail "S5 skia_opt_sync fixture: symlink replacement/mode/atomic write misbehaves"
fi

# -- A-S4/R1: vdsign Ed25519 + pre-release versioning end-to-end ----------------------
grep -qF 'build-exe "$TOP/tools/kobo/vdsign.zig"' "$TOP/tools/kobo/build-kobo-bin.sh" &&
    grep -qF -- '-target arm-linux-musleabihf -mcpu=cortex_a9 -OReleaseSmall -fstrip' "$TOP/tools/kobo/build-kobo-bin.sh" &&
    ok "S4 build-kobo-bin.sh cross-compiles vdsign for ARMv7" ||
    fail "S4 build-kobo-bin.sh does not cross-compile vdsign"
if sed -n '/^for b in /p' "$TOP/tools/kobo/deploy-kobo.sh" | grep -qw vdsign &&
    ! grep -qF '[ -x "$BIN_DIR/vdsign" ]' "$TOP/tools/kobo/deploy-kobo.sh"; then
    ok "R4 deploy-kobo.sh requires vdsign in the required-binary loop"
else
    fail "R4 deploy-kobo.sh still treats vdsign as optional"
fi
if sed -n '/^REQ_BINS="/,/^"$/p' "$BR" | grep -qx 'vdsign' &&
    grep -qF '"$vd/bin/vdsign"' "$BR"; then
    ok "S4 build-release.sh requires vdsign and installs it 0755"
else
    fail "S4 build-release.sh REQ_BINS/chmod does not cover vdsign"
fi
grep -qF "! -path './SHA256SUMS.sig'" "$BR" &&
    grep -qF "*.key" "$BR" &&
    ok "S4 build-release.sh excludes SHA256SUMS.sig from the sum and '*.key' from releases" ||
    fail "S4 build-release.sh can leak a private key or checksum the signature file"
grep -qF 'sig_tmp=$root/SHA256SUMS.sig.tmp' "$BR" &&
    grep -qF '"$VDSIGN_HOST" sign "$SIGN_KEY" "$vd/SHA256SUMS" "$sig_tmp"' "$BR" &&
    grep -qF '"$VDSIGN_HOST" verify "$vd/boot/release.pub" "$vd/SHA256SUMS" "$sig_tmp"' "$BR" &&
    grep -qF 'SHA256SUMS-Ed25519-Sig: %s' "$BR" &&
    grep -qF '>> "$root/README-INSTALL.txt"' "$BR" &&
    grep -qF 'must not live inside the v1.2.0-compatible payload' "$BR" &&
    ok "R3 build-release.sh signs outside \$vd, appends the README Ed25519 trailer, and audits both" ||
    fail "R3 build-release.sh can put SHA256SUMS.sig inside the 1.2.0-incompatible payload"
grep -qF 'ALLOW_UNSIGNED=0' "$LU" &&
    ! grep -qF 'ALLOW_UNSIGNED=${ALLOW_UNSIGNED' "$LU" &&
    grep -qx '        --allow-unsigned) ALLOW_UNSIGNED=1 ;;' "$LU" &&
    ok "S4 localupdate.sh: signature bypass is CLI-flag only (never inherited from the launcher env)" ||
    fail "S4 localupdate.sh: ALLOW_UNSIGNED can be inherited from the environment"
grep -qF '[ -x "$VD/bin/vdsign" ]' "$LU" &&
    grep -qF '[ ! -L "$VD/boot/release.pub" ]' "$LU" &&
    grep -qF 'SHA256SUMS-Ed25519-Sig: [0-9a-f]{128}' "$LU" &&
    grep -qF '"$VD/bin/vdsign" verify "$VD/boot/release.pub" "$SRC/SHA256SUMS" "$_lu_sig"' "$LU" &&
    grep -qF 'never fall back to README' "$LU" &&
    ok "R3 localupdate.sh accepts SRC-sig or README trailer, never falling back from an invalid SRC-sig" ||
    fail "R3 localupdate.sh signature policy is missing the README fallback/no-fallback rule"
if grep -qF '"$SRC/boot/release.pub"' "$LU" "$CMD"; then
    fail "S4 localupdate/cmd verifies against the untrusted zip's release.pub"
else
    ok "S4 localupdate/cmd never trust the zip's own release.pub"
fi
grep -qF 'offlineupd_verify_zip() { # $1 = zip path, $2 = expected version' "$CMD" &&
    grep -qF 'if ! offlineupd_verify_zip "$od_p" "$od_v"; then' "$CMD" &&
    grep -qF '"$_ov_msha" = "$_ov_want_msha"' "$CMD" &&
    grep -qF '"$_ov_mver" = "$_ov_want"' "$CMD" &&
    ok "R3 cmd.sh verifies signatures + manifest hash/version before staging or restart" ||
    fail "R3 cmd.sh offlineupd_verify_zip gate/manifest binding missing"
a_ov_call=$(grep -n 'if ! offlineupd_verify_zip "$od_p" "$od_v"' "$CMD" | head -1 | cut -d: -f1)
a_ov_cp=$(grep -n 'cp "$od_p" "$od_dst.tmp"' "$CMD" | head -1 | cut -d: -f1)
a_ov_rs=$(grep -n '^    do_restart$' "$CMD" | head -1 | cut -d: -f1)
if [ -n "$a_ov_call" ] && [ -n "$a_ov_cp" ] && [ -n "$a_ov_rs" ] &&
    [ "$a_ov_call" -lt "$a_ov_cp" ] && [ "$a_ov_call" -lt "$a_ov_rs" ]; then
    ok "S4 cmd.sh signature gate runs before copying from Download and before do_restart"
else
    fail "S4 cmd.sh signature gate is after staging/restart"
fi
grep -qF 'ou.sig.cache' "$ST" &&
    grep -qF 'stat -c '\''%Y|%Z|%s|%i'\''' "$ST" &&
    grep -qF 'offline_upd_sig_ok "$_f" "$_v" || continue' "$ST" &&
    grep -qF '_os_key="$_os_f|$_os_v|$_os_st|$_os_pub"' "$ST" &&
    grep -qF '"$_os_msha" = "$_os_want_msha"' "$ST" &&
    grep -qF '"$_os_mver" = "$_os_v"' "$ST" &&
    ok "R3 status.sh binds manifest hash+version and keys the cache on version/mtime/ctime/size/ino" ||
    fail "R3 status.sh offline_upd_find signature/manifest/cache policy missing"
grep -qF 'head -c 1048577' "$CMD" && grep -qF 'head -c 513' "$CMD" &&
    grep -qF 'head -c 1048577' "$ST" && grep -qF 'head -c 513' "$ST" &&
    ok "R2: unzip -p output is capped at 1 MiB + 1 / 512 B + 1 in cmd.sh and status.sh" ||
    fail "R2: zip-bomb cap missing from cmd.sh/status.sh signature extraction"
grep -qF 'grep -Fx "ok|$_os_key"' "$ST" &&
    grep -qF 'grep -Fx "bad|$_os_key"' "$ST" &&
    grep -qF '_os_nocache=1' "$ST" &&
    grep -qF "in *'|'*)" "$ST" &&
    ok "R2: signature cache uses exact-line matches and bypasses paths containing '|'" ||
    fail "R2: signature cache is still substring-matched or cannot handle '|' paths"

# pre-release version semantics (localupdate + status must agree)
eval "$(awk '/^norm_ver\(\)/,/^}/' "$LU")"
eval "$(awk '/^ver_gt\(\)/,/^}/' "$LU")"
eval "$(awk '/^vd_norm_ver\(\)/,/^}/' "$ST")"
eval "$(awk '/^vd_ver_gt\(\)/,/^}/' "$ST")"
a_r1=1
[ "$(norm_ver 1.3.0-dev-kobo-libra2)" = "1.3.0-dev" ] || a_r1=0
[ "$(norm_ver 1.3.0-kobo-libra2)" = "1.3.0" ] || a_r1=0
[ "$(norm_ver 1.3.0)" = "1.3.0" ] || a_r1=0
[ "$(vd_norm_ver 1.3.0-dev-kobo-libra2)" = "1.3.0-dev" ] || a_r1=0
ver_gt 1.3.0 1.3.0-dev || a_r1=0
ver_gt 1.3.0-dev 1.3.0 && a_r1=0
ver_gt 1.3.0 1.3.0 && a_r1=0
vd_ver_gt 1.3.0 1.3.0-dev || a_r1=0
vd_ver_gt 1.3.0-dev 1.3.0 && a_r1=0
vd_ver_gt 1.3.0 1.3.0 && a_r1=0
ver_gt 1.3.0-dev 1.2.9 || a_r1=0
ver_gt 1.3.0-rc.1 1.3.0-rc || a_r1=0
[ "$a_r1" = 1 ] &&
    ok "R1 ver_gt/vd_ver_gt: 1.3.0 > 1.3.0-dev, !(1.3.0-dev > 1.3.0), 1.3.0 == 1.3.0, pre-release tags kept" ||
    fail "R1 pre-release ordering/normalization is wrong or inconsistent between localupdate.sh and status.sh"
for a_zipn in Veradroid-Libra2-1.3.0-upgrade.zip Veradroid-Libra2-1.3.0-dev-upgrade.zip \
              Veradroid-Libra2-1.3.0-20261204-upgrade.zip Veradroid-Libra2-1.3.0-full.zip; do
    a_zv=$(printf '%s' "$a_zipn" | sed -n 's/^[Vv]era[Dd]roid-\([Kk]obo-\)\{0,1\}[Ll]ibra2-\([0-9][0-9.]*\(-[a-zA-Z0-9][a-zA-Z0-9._]*\)\{0,1\}\)-upgrade\.zip$/\2/p')
    [ -n "$a_zv" ] || a_zv=$(printf '%s' "$a_zipn" | sed -n 's/^[Vv]era[Dd]roid-\([Kk]obo-\)\{0,1\}[Ll]ibra2-\([0-9][0-9.]*\(-[a-zA-Z0-9][a-zA-Z0-9._]*\)\{0,1\}\)-full\.zip$/\2/p')
    [ -n "$a_zv" ] || a_zv=$(printf '%s' "$a_zipn" | sed -n 's/^[Vv]era[Dd]roid-\([Kk]obo-\)\{0,1\}[Ll]ibra2-\([0-9][0-9.]*\(-[a-zA-Z0-9][a-zA-Z0-9._]*\)\{0,1\}\)\.zip$/\2/p')
    case "$a_zipn:$a_zv" in
        *1.3.0-upgrade.zip:1.3.0|*1.3.0-dev-upgrade.zip:1.3.0-dev|\
        *1.3.0-20261204-upgrade.zip:1.3.0-20261204|*1.3.0-full.zip:1.3.0) ;;
        *) fail "R1 find_best_zip version parsing wrong for $a_zipn (got '$a_zv')" ;;
    esac
done
grep -qF 'mver=$(norm_ver "$mver")' "$LU" &&
    ! grep -qF 'mver=${mver%%-*}' "$LU" &&
    ok "R1 localupdate.sh normalizes manifest version without truncating pre-release tags" ||
    fail "R1 localupdate.sh still truncates the manifest pre-release tag"

# build-release must refuse 1.3.0-dev unless ALLOW_DEV=1, then keep the exact VER.
# Use an isolated fixture: the live VERSION is now the 1.3.0 release.
R1_DEV=$T/r1-dev-repo
rm -rf "$R1_DEV"; mkdir -p "$R1_DEV/tools/kobo" "$R1_DEV/host/kobo" || fail "R1 build-release fixture setup failed"
cp "$BR" "$R1_DEV/tools/kobo/build-release.sh" || fail "R1 build-release copy failed"
printf '1.3.0-dev-kobo-libra2\n' > "$R1_DEV/host/kobo/VERSION"
if ALLOW_DEV=0 sh "$R1_DEV/tools/kobo/build-release.sh" "$T/rel-out" >"$T/br.log" 2>&1; then
    fail "R1 build-release.sh packaged the dev pre-release without ALLOW_DEV=1"
elif grep -qF "refusing to package pre-release version '1.3.0-dev'" "$T/br.log"; then
    ok "R1 build-release.sh refuses pre-release 1.3.0-dev unless ALLOW_DEV=1"
else
    fail "R1 build-release.sh pre-release refusal message missing: $(head -2 "$T/br.log" | tr '\n' ' ')"
fi
if ALLOW_DEV=1 sh "$R1_DEV/tools/kobo/build-release.sh" "$T/rel-out" >"$T/br2.log" 2>&1; then
    fail "R1 build-release.sh unexpectedly succeeded without LEGACY_DIR/KMOD_DIR"
elif grep -q 'set LEGACY_DIR' "$T/br2.log"; then
    ok "R1 build-release.sh ALLOW_DEV=1 keeps VER=1.3.0-dev and proceeds to payload checks"
else
    fail "R1 build-release.sh ALLOW_DEV=1 did not reach the LEGACY_DIR check: $(head -2 "$T/br2.log" | tr '\n' ' ')"
fi

# R1 privacy: audit_stage must reject host paths embedded in shipped binaries,
# including length-prefixed dex/class strings and deflated .jar entries, while
# allowing the known-safe Kobo/Android /home substrings.
A_AUD=$T/r1-bin-audit
rm -rf "$A_AUD"
mkdir -p "$A_AUD/stage/.adds/Veradroid-Libra2/bin" \
         "$A_AUD/stage/.adds/Veradroid-Libra2/boot" "$A_AUD/work" ||
    fail "R1 binary-audit fixture setup failed"
a_audit_run() {
    a_ar_rc=0
    ( eval "$(awk '/^audit_scan_binary\(\)/,/^}/' "$BR")"
      eval "$(awk '/^audit_stage\(\)/,/^}/' "$BR")"
      PKG_NAME=Veradroid-Libra2 WORK="$A_AUD/work" ALLOW_UNSIGNED=1 \
          audit_stage "$A_AUD/stage" "BINAUDIT" ) >"$1" 2>&1 || a_ar_rc=$?
    return "$a_ar_rc"
}
a_jar_with() {
    python3 - "$2" "$1" <<'PY'
import sys
import zipfile

with zipfile.ZipFile(sys.argv[2], "w", zipfile.ZIP_DEFLATED) as z:
    z.write(sys.argv[1], "payload.txt")
PY
}
printf '\177ELF\001\001\001\000\000\000\000\000\000\000\000\000\000\000\000/Users/alice/secret\n' \
    > "$A_AUD/stage/.adds/Veradroid-Libra2/bin/leaky-tool"
chmod 755 "$A_AUD/stage/.adds/Veradroid-Libra2/bin/leaky-tool"
a_aud_rc=0
a_audit_run "$A_AUD/audit.log" || a_aud_rc=$?
if [ "$a_aud_rc" = 11 ] &&
    grep -qF 'AUDIT FAILED (BINAUDIT): personal path detected in binary' "$A_AUD/audit.log" &&
    grep -qF 'leaky-tool' "$A_AUD/audit.log"; then
    ok "R1 audit_stage rejects /Users/alice/secret embedded in a bin/ binary (exit 11)"
elif [ "$a_aud_rc" = 0 ]; then
    fail "R1 audit_stage accepted a bin/ binary containing /Users/alice/secret"
else
    fail "R1 binary-path audit wrong (rc=$a_aud_rc): $(head -3 "$A_AUD/audit.log" | tr '\n' ' ')"
fi

if command -v python3 >/dev/null 2>&1; then
    # Deflated jars are invisible to the raw byte scan; audit_stage must expand them.
    rm -f "$A_AUD/stage/.adds/Veradroid-Libra2/bin/leaky-tool"
    printf '/Users/alice/secret-in-jar\n' > "$A_AUD/jar-entry.txt"
    a_jar_with "$A_AUD/stage/.adds/Veradroid-Libra2/bin/leaky.jar" "$A_AUD/jar-entry.txt"
    a_aud_jar_rc=0
    a_audit_run "$A_AUD/audit-jar.log" || a_aud_jar_rc=$?
    if [ "$a_aud_jar_rc" = 11 ] &&
        grep -qF 'AUDIT FAILED (BINAUDIT): personal path detected in binary' "$A_AUD/audit-jar.log" &&
        grep -qF 'leaky.jar' "$A_AUD/audit-jar.log"; then
        ok "R1 audit_stage expands .jar entries and rejects /Users/alice/secret (exit 11)"
    elif [ "$a_aud_jar_rc" = 0 ]; then
        fail "R1 audit_stage accepted a deflated .jar entry containing /Users/alice/secret"
    else
        fail "R1 jar binary-path audit wrong (rc=$a_aud_jar_rc): $(head -3 "$A_AUD/audit-jar.log" | tr '\n' ' ')"
    fi

    # A length-prefixed dex/class string has no separator before /Users or /home.
    rm -f "$A_AUD/stage/.adds/Veradroid-Libra2/bin/leaky.jar"
    printf 'F/Users/alice/x\nF/home/alice/x\n' > "$A_AUD/jar-entry.txt"
    a_jar_with "$A_AUD/stage/.adds/Veradroid-Libra2/bin/leaky-dex.jar" "$A_AUD/jar-entry.txt"
    a_aud_dex_rc=0
    a_audit_run "$A_AUD/audit-dex.log" || a_aud_dex_rc=$?
    if [ "$a_aud_dex_rc" = 11 ] &&
        grep -qF 'personal path detected in binary' "$A_AUD/audit-dex.log" &&
        grep -qF 'leaky-dex.jar' "$A_AUD/audit-dex.log"; then
        ok "R1 audit_stage rejects length-prefixed F/Users and F/home paths in .jar entries (exit 11)"
    elif [ "$a_aud_dex_rc" = 0 ]; then
        fail "R1 audit_stage missed length-prefixed F/Users or F/home paths in a .jar"
    else
        fail "R1 length-prefixed jar audit wrong (rc=$a_aud_dex_rc): $(head -3 "$A_AUD/audit-dex.log" | tr '\n' ' ')"
    fi

    # Known-safe /home substrings must not fail the audit.
    rm -f "$A_AUD/stage/.adds/Veradroid-Libra2/bin/leaky-dex.jar"
    printf 'Lcom/veradroid/home/AdbWifi\n/dev/kfb/home/fg\n$X/home/foo\n' > "$A_AUD/jar-entry.txt"
    a_jar_with "$A_AUD/stage/.adds/Veradroid-Libra2/bin/safe-home.jar" "$A_AUD/jar-entry.txt"
    a_aud_safe_rc=0
    a_audit_run "$A_AUD/audit-safe.log" || a_aud_safe_rc=$?
    if [ "$a_aud_safe_rc" = 0 ] &&
        grep -qF 'PASS  BINAUDIT privacy & hygiene audit clean!' "$A_AUD/audit-safe.log"; then
        ok "R1 audit_stage allows known-safe /dev/kfb/home, veradroid/home and \$X/home strings"
    else
        fail "R1 audit_stage falsely rejected known-safe /home strings (rc=$a_aud_safe_rc): $(head -3 "$A_AUD/audit-safe.log" | tr '\n' ' ')"
    fi
else
    skip "R1 deflated .jar audit skipped (python3 unavailable)"
fi

# R3 nit: VER must match the updater's parser (no '-' inside a pre-release / '+build').
A_BR=$T/r3-build-release
rm -rf "$A_BR"; mkdir -p "$A_BR/tools/kobo" "$A_BR/host/kobo" || fail "R3 build-release fixture setup failed"
cp "$BR" "$A_BR/tools/kobo/build-release.sh" || fail "R3 build-release copy failed"
for a_badver in 1.3.0-rc-1 1.3.0+exp; do
    printf '%s-kobo-libra2\n' "$a_badver" > "$A_BR/host/kobo/VERSION"
    if ALLOW_DEV=1 sh "$A_BR/tools/kobo/build-release.sh" "$A_BR/out" >"$A_BR/bad.log" 2>&1; then
        fail "R3 build-release.sh accepted unparseable version $a_badver"
    elif grep -q "invalid version '$a_badver'" "$A_BR/bad.log"; then
        ok "R3 build-release.sh rejects unparseable version $a_badver"
    else
        fail "R3 build-release.sh did not report invalid version $a_badver: $(head -2 "$A_BR/bad.log" | tr '\n' ' ')"
    fi
done

A=$T/batch-a
if [ -n "$A_ZIG" ] && [ -x "$A_ZIG" ] && command -v zip >/dev/null 2>&1 && command -v unzip >/dev/null 2>&1 &&
    command -v sha256sum >/dev/null 2>&1; then
    rm -rf "$A"; mkdir -p "$A/zips" "$A/vd/update" "$A/vd/boot/lib" "$A/vd/bin" "$A/vd/logs" "$A/w"
    A_BUILD=0
    if ZIG_GLOBAL_CACHE_DIR="$T/zig-cache" ZIG_LOCAL_CACHE_DIR="$T/zig-cache" \
        "$A_ZIG" build-exe -OReleaseSmall "$TOP/tools/kobo/vdsign.zig" -femit-bin="$A/vdsign-host" 2>"$A/vdsign.err"; then
        A_BUILD=1
    else
        fail "S4 vdsign.zig host compile failed: $(head -3 "$A/vdsign.err" | tr '\n' ' ')"
    fi
    if [ "$A_BUILD" = 1 ]; then
        a_mode() { if stat -c '%a' "$1" >/dev/null 2>&1; then stat -c '%a' "$1"; else stat -f '%Lp' "$1"; fi; }
        a_okgen=1
        "$A/vdsign-host" keygen "$A/key1" "$A/key1.pub" || a_okgen=0
        "$A/vdsign-host" keygen "$A/key2" "$A/key2.pub" || a_okgen=0
        [ "$(wc -c < "$A/key1" | tr -d ' ')" = 65 ] || a_okgen=0
        [ "$(wc -c < "$A/key1.pub" | tr -d ' ')" = 65 ] || a_okgen=0
        [ "$(a_mode "$A/key1")" = 600 ] || a_okgen=0
        [ "$(a_mode "$A/key1.pub")" = 644 ] || a_okgen=0
        case "$(head -c 64 "$A/key1")" in *[!0-9a-f]*) a_okgen=0 ;; esac
        [ "$a_okgen" = 1 ] &&
            ok "S4 vdsign keygen: 32-byte seed/public key as 64 lowercase hex, 0600/0644 modes" ||
            fail "S4 vdsign keygen output format/mode is wrong"
        a_kg=0
        "$A/vdsign-host" keygen "$A/key1" "$A/key1.pub" >/dev/null 2>&1 || a_kg=$?
        a_kgf=0
        "$A/vdsign-host" keygen --force "$A/key1" "$A/key1.pub" >/dev/null 2>&1 || a_kgf=$?
        [ "$a_kg" = 2 ] && [ "$a_kgf" = 0 ] &&
            ok "S4 vdsign keygen refuses overwrite without --force and replaces with --force" ||
            fail "S4 vdsign keygen overwrite policy is wrong (rc=$a_kg/$a_kgf)"
        printf 'batch-a payload\n' > "$A/msg"
        printf 'batch-a payload!\n' > "$A/msg-bad"
        "$A/vdsign-host" sign "$A/key1" "$A/msg" "$A/sig" || fail "S4 vdsign sign failed"
        [ "$(wc -c < "$A/sig" | tr -d ' ')" = 129 ] &&
            ok "S4 vdsign sign writes a 64-byte signature as 128 lowercase hex + newline" ||
            fail "S4 vdsign signature encoding length is wrong"
        a_rv=0; "$A/vdsign-host" verify "$A/key1.pub" "$A/msg" "$A/sig" >/dev/null 2>&1 || a_rv=$?
        a_rt=0; "$A/vdsign-host" verify "$A/key1.pub" "$A/msg-bad" "$A/sig" >/dev/null 2>&1 || a_rt=$?
        a_rw=0; "$A/vdsign-host" verify "$A/key2.pub" "$A/msg" "$A/sig" >/dev/null 2>&1 || a_rw=$?
        head -c 64 "$A/sig" > "$A/sig.short"
        a_rf=0; "$A/vdsign-host" verify "$A/key1.pub" "$A/msg" "$A/sig.short" >/dev/null 2>&1 || a_rf=$?
        printf '%0128d\n' 0 > "$A/sig.zeros"
        a_rz=0; "$A/vdsign-host" verify "$A/key1.pub" "$A/msg" "$A/sig.zeros" >/dev/null 2>&1 || a_rz=$?
        if [ "$a_rv" = 0 ] && [ "$a_rt" = 1 ] && [ "$a_rw" = 1 ] && [ "$a_rf" = 2 ] && [ "$a_rz" = 1 ]; then
            ok "S4 vdsign verify: valid=0, tampered/wrong-key/invalid=1, malformed=2"
        else
            fail "S4 vdsign verify exit codes wrong (valid=$a_rv tampered=$a_rt wrongkey=$a_rw malformed=$a_rf zeros=$a_rz)"
        fi

        # --- localupdate install E2E on a mock $VD ---
        cp "$TOP/host/kobo/boot/lib/common.sh" "$A/vd/boot/lib/common.sh"
        printf '1.3.0-dev-kobo-libra2\n' > "$A/vd/VERSION"
        printf '#!/bin/sh\necho old\n' > "$A/vd/boot/veradroid.sh"
        cp "$A/vdsign-host" "$A/vd/bin/vdsign"; chmod 755 "$A/vd/bin/vdsign"
        cp "$A/key1.pub" "$A/vd/boot/release.pub"
        sed "s#^W=/tmp/veradroid#W=$A/w#" "$LU" > "$A/localupdate.sh"
        cat > "$A/run-localupdate.sh" <<'AEOF'
#!/bin/sh
A=$1; shift
stat() {
    if [ "$1" = "-c" ] && [ "$2" = "%s" ]; then
        wc -c < "$3" | tr -d ' '
    else
        command stat "$@"
    fi
}
. "$A/localupdate.sh"
AEOF
        a_sha() { if command -v sha256sum >/dev/null 2>&1; then sha256sum "$@"; else shasum -a 256 "$@"; fi; }
        a_mkzip() { # $1 = tree, $2 = version
            rm -rf "$1"
            mkdir -p "$1/.adds/Veradroid-Libra2/boot" || return 1
            printf '{"product":"veradroid-kobo-libra2","version":"%s"}\n' "$2" > "$1/.adds/Veradroid-Libra2/manifest.json" || return 1
            printf '%s-kobo-libra2\n' "$2" > "$1/.adds/Veradroid-Libra2/VERSION" || return 1
            printf '#!/bin/sh\necho %s\n' "$2" > "$1/.adds/Veradroid-Libra2/boot/veradroid.sh" || return 1
            printf 'Veradroid installer readme (test fixture)\n' > "$1/README-INSTALL.txt" || return 1
            ( cd "$1/.adds/Veradroid-Libra2" &&
              find . -type f ! -name SHA256SUMS ! -name SHA256SUMS.sig | LC_ALL=C sort |
              while IFS= read -r a_f; do a_sha "${a_f#./}"; done > SHA256SUMS ) || return 1
        }
        a_sign_readme() { # $1 = tree, $2 = key
            _asig_tmp=$1/.readme-sig.tmp
            _asig_hex=
            "$A/vdsign-host" sign "$2" "$1/.adds/Veradroid-Libra2/SHA256SUMS" "$_asig_tmp" || return 1
            _asig_hex=$(tr -d '\r\n' < "$_asig_tmp") || return 1
            rm -f "$_asig_tmp"
            case "$_asig_hex" in ''|*[!0-9a-f]*) return 1 ;; esac
            [ "${#_asig_hex}" = 128 ] || return 1
            printf 'SHA256SUMS-Ed25519-Sig: %s\n' "$_asig_hex" >> "$1/README-INSTALL.txt" || return 1
        }
        a_sign_src() { # $1 = tree, $2 = key
            "$A/vdsign-host" sign "$2" "$1/.adds/Veradroid-Libra2/SHA256SUMS" \
                "$1/.adds/Veradroid-Libra2/SHA256SUMS.sig" || return 1
        }
        a_pkg() { # $1 = version, $2 = key, $3 = zip name, $4 = readme|srcsig|none
            a_mkzip "$A/tree-$1-$3" "$1" || return 1
            case "$4" in
                readme) a_sign_readme "$A/tree-$1-$3" "$2" || return 1 ;;
                srcsig) a_sign_src "$A/tree-$1-$3" "$2" || return 1 ;;
                emptysig) a_sign_readme "$A/tree-$1-$3" "$2" &&
                    : > "$A/tree-$1-$3/.adds/Veradroid-Libra2/SHA256SUMS.sig" || return 1 ;;
                none) ;;
                *) return 1 ;;
            esac
            ( cd "$A/tree-$1-$3" && zip -q -r -X "$A/zips/$3" .adds README-INSTALL.txt ) || return 1
        }
        a_pkg 1.3.1 "" "Veradroid-Libra2-1.3.1-upgrade.zip" none &&
        a_pkg 1.3.2 "$A/key2" "Veradroid-Libra2-1.3.2-upgrade.zip" readme &&
        a_pkg 1.3.0 "$A/key1" "Veradroid-Libra2-1.3.0-upgrade.zip" readme &&
        a_pkg 1.3.3 "$A/key1" "Veradroid-Libra2-1.3.3-upgrade.zip" srcsig &&
        a_pkg 1.4.0 "" "Veradroid-Libra2-1.4.0-upgrade.zip" none &&
        a_pkg 1.3.6 "$A/key1" "Veradroid-Libra2-1.3.6-upgrade.zip" readme &&
        a_pkg 1.3.7 "$A/key1" "Veradroid-Libra2-1.3.7-upgrade.zip" emptysig &&
        cp "$A/zips/Veradroid-Libra2-1.3.0-upgrade.zip" "$A/zips/Veradroid-Libra2-9.9.9-upgrade.zip" &&
        a_mkzip "$A/tree-tamper" 1.3.4 &&
        a_sign_readme "$A/tree-tamper" "$A/key1" &&
        printf '{"product":"veradroid-kobo-libra2","version":"1.3.5"}\n' > "$A/tree-tamper/.adds/Veradroid-Libra2/manifest.json" &&
        ( cd "$A/tree-tamper" && zip -q -r -X "$A/zips/Veradroid-Libra2-1.3.4-upgrade.zip" .adds README-INSTALL.txt ) ||
            fail "R3 fixture packaging failed"

        # 1.2.0 compatibility: every payload file is listed in SHA256SUMS and no
        # SHA256SUMS.sig hides inside $vd.
        a_zip0=$A/zips/Veradroid-Libra2-1.3.0-upgrade.zip
        if unzip -Z1 "$a_zip0" | grep -q '^\.adds/Veradroid-Libra2/SHA256SUMS\.sig$'; then
            fail "R3 packaging: SHA256SUMS.sig is inside the 1.2.0-incompatible payload"
        else
            unzip -Z1 "$a_zip0" | sed -n 's#^\.adds/Veradroid-Libra2/##p' | grep -v '/$' | grep -v '^$' | grep -v '^SHA256SUMS$' |
                LC_ALL=C sort > "$A/layout.files"
            cut -c67- "$A/tree-1.3.0-Veradroid-Libra2-1.3.0-upgrade.zip/.adds/Veradroid-Libra2/SHA256SUMS" |
                LC_ALL=C sort > "$A/layout.listed"
            cmp -s "$A/layout.files" "$A/layout.listed" &&
                ok "R3 packaging: 1.2.0-compatible \$vd file set (README trailer, no SHA256SUMS.sig inside)" ||
                fail "R3 packaging: \$vd files do not match SHA256SUMS (v1.2.0 would reject)"
        fi

        a_install() { # $1 = zip
            rm -f "$A/vd/update"/Veradroid-Libra2-*.zip* "$A/vd/update"/.target*
            cp "$1" "$A/vd/update/" || return 1
            ( cd "$A" && VD="$A/vd" sh "$A/run-localupdate.sh" "$A" install --quiet ) >/dev/null 2>&1
        }
        a_install_target() { # $1 = basename, $2 = zip file
            rm -f "$A/vd/update"/Veradroid-Libra2-*.zip* "$A/vd/update"/.target*
            cp "$2" "$A/vd/update/$1" || return 1
            printf '%s\n' "$1" > "$A/vd/update/.target" || return 1
            ( cd "$A" && VD="$A/vd" sh "$A/run-localupdate.sh" "$A" install --quiet ) >/dev/null 2>&1
        }
        a_e2e=1
        a_rc=0; a_install_target "Veradroid-Libra2-1.3.1-upgrade.zip" \
            "$A/zips/Veradroid-Libra2-1.3.1-upgrade.zip" || a_rc=$?
        [ "$a_rc" = 1 ] || a_e2e=0
        grep -q '^result=failed$' "$A/vd/update/result.txt" 2>/dev/null || a_e2e=0
        grep -q 'reason=升级包数字签名无效或缺失' "$A/vd/update/result.txt" 2>/dev/null || a_e2e=0
        [ "$(cat "$A/vd/VERSION")" = "1.3.0-dev-kobo-libra2" ] || a_e2e=0
        # An inherited ALLOW_UNSIGNED=1 (launcher environment) must NOT bypass the check.
        rm -f "$A/vd/update"/Veradroid-Libra2-*.zip* "$A/vd/update"/.target*
        cp "$A/zips/Veradroid-Libra2-1.3.1-upgrade.zip" "$A/vd/update/" || a_e2e=0
        printf 'Veradroid-Libra2-1.3.1-upgrade.zip\n' > "$A/vd/update/.target" || a_e2e=0
        a_rc=0
        ( cd "$A" && ALLOW_UNSIGNED=1 VD="$A/vd" sh "$A/run-localupdate.sh" "$A" install --quiet ) >/dev/null 2>&1 || a_rc=$?
        [ "$a_rc" = 1 ] || a_e2e=0
        [ "$(cat "$A/vd/VERSION")" = "1.3.0-dev-kobo-libra2" ] || a_e2e=0
        a_rc=0; a_install_target "Veradroid-Libra2-1.3.2-upgrade.zip" \
            "$A/zips/Veradroid-Libra2-1.3.2-upgrade.zip" || a_rc=$?
        [ "$a_rc" = 1 ] || a_e2e=0
        grep -q '^result=failed$' "$A/vd/update/result.txt" 2>/dev/null || a_e2e=0
        [ "$(cat "$A/vd/VERSION")" = "1.3.0-dev-kobo-libra2" ] || a_e2e=0
        [ "$a_e2e" = 1 ] &&
            ok "R3 E2E: unsigned + wrong-key README-trailer zips rejected; VERSION untouched" ||
            fail "R3 E2E: unsigned/wrong-key package was not rejected before touching \$VD"
        a_rc=0; a_install "$A/zips/Veradroid-Libra2-1.3.0-upgrade.zip" || a_rc=$?
        a_ok=1
        [ "$a_rc" = 0 ] || a_ok=0
        grep -q '^result=ok$' "$A/vd/update/result.txt" 2>/dev/null || a_ok=0
        [ "$(cat "$A/vd/VERSION")" = "1.3.0-kobo-libra2" ] || a_ok=0
        grep -q '1.3.0' "$A/vd/boot/veradroid.sh" 2>/dev/null || a_ok=0
        [ "$a_ok" = 1 ] &&
            ok "R3 E2E: README-trailer signed 1.3.0 upgrades 1.3.0-dev-kobo-libra2 -> 1.3.0" ||
            fail "R3 E2E: README-trailer signed 1.3.0 did not upgrade the dev install"
        a_rc=0; a_install "$A/zips/Veradroid-Libra2-1.3.0-upgrade.zip" || a_rc=$?
        [ "$a_rc" = 3 ] && grep -q '^result=skipped$' "$A/vd/update/result.txt" 2>/dev/null &&
            ok "R1 E2E: re-running the same signed 1.3.0 returns exit 3 (skipped, not-newer)" ||
            fail "R1 E2E: same-version re-run did not skip with exit 3 (rc=$a_rc)"
        # R4: build the signed 1.3.1 (the unsigned one was already tested above), then
        # pin it via .target while an unsigned 1.4.0 sits in update/.
        a_pkg 1.3.1 "$A/key1" "Veradroid-Libra2-1.3.1-upgrade.zip" readme ||
            fail "R4 fixture: signed 1.3.1 packaging failed"
        rm -f "$A/vd/update"/Veradroid-Libra2-*.zip* "$A/vd/update"/.target*
        cp "$A/zips/Veradroid-Libra2-1.3.1-upgrade.zip" "$A/vd/update/" &&
        cp "$A/zips/Veradroid-Libra2-1.4.0-upgrade.zip" "$A/vd/update/" &&
        printf 'Veradroid-Libra2-1.3.1-upgrade.zip\n' > "$A/vd/update/.target"
        a_rc=0
        ( cd "$A" && VD="$A/vd" sh "$A/run-localupdate.sh" "$A" install --quiet ) >/dev/null 2>&1 || a_rc=$?
        [ "$a_rc" = 0 ] && [ "$(cat "$A/vd/VERSION")" = "1.3.1-kobo-libra2" ] &&
            [ ! -e "$A/vd/update/.target" ] &&
            ok "R4 E2E: .target installs exactly 1.3.1 (unsigned 1.4.0 present) and is one-shot" ||
            fail "R4 E2E: .target was ignored or not consumed (rc=$a_rc, ver=$(cat "$A/vd/VERSION"))"
        a_rc=0; a_install "$A/zips/Veradroid-Libra2-1.3.3-upgrade.zip" || a_rc=$?
        [ "$a_rc" = 0 ] && grep -q '^result=ok$' "$A/vd/update/result.txt" 2>/dev/null &&
            [ "$(cat "$A/vd/VERSION")" = "1.3.3-kobo-libra2" ] &&
            ok "R3 E2E: SRC/SHA256SUMS.sig layout still installs (1.3.0 -> 1.3.3)" ||
            fail "R3 E2E: SRC/SHA256SUMS.sig layout no longer installs (rc=$a_rc)"
        a_rc=0; a_install_target "Veradroid-Libra2-1.3.4-upgrade.zip" \
            "$A/zips/Veradroid-Libra2-1.3.4-upgrade.zip" || a_rc=$?
        [ "$a_rc" = 1 ] && [ "$(cat "$A/vd/VERSION")" = "1.3.3-kobo-libra2" ] &&
            ok "R3 E2E: manifest version tampered after signing is rejected; VERSION untouched" ||
            fail "R3 E2E: tampered manifest was not rejected (rc=$a_rc)"
        # R4: without .target, find_best_zip skips the unsigned 1.4.0 and picks 1.3.6.
        rm -f "$A/vd/update"/Veradroid-Libra2-*.zip* "$A/vd/update"/.target*
        cp "$A/zips/Veradroid-Libra2-1.3.6-upgrade.zip" "$A/vd/update/" &&
        cp "$A/zips/Veradroid-Libra2-1.4.0-upgrade.zip" "$A/vd/update/"
        a_rc=0
        ( cd "$A" && VD="$A/vd" sh "$A/run-localupdate.sh" "$A" install --quiet ) >/dev/null 2>&1 || a_rc=$?
        [ "$a_rc" = 0 ] && [ "$(cat "$A/vd/VERSION")" = "1.3.6-kobo-libra2" ] &&
            ok "R4 E2E: find_best_zip skips unsigned 1.4.0 and installs signed 1.3.6" ||
            fail "R4 E2E: unsigned 1.4.0 shadowed signed 1.3.6 (rc=$a_rc, ver=$(cat "$A/vd/VERSION"))"
        # R4: present-but-empty SRC sig must not fall back to the valid README trailer.
        a_rc=0; a_install_target "Veradroid-Libra2-1.3.7-upgrade.zip" \
            "$A/zips/Veradroid-Libra2-1.3.7-upgrade.zip" || a_rc=$?
        [ "$a_rc" = 1 ] && [ "$(cat "$A/vd/VERSION")" = "1.3.6-kobo-libra2" ] &&
            ok "R4 E2E: present-but-empty SHA256SUMS.sig never falls back to README (localupdate)" ||
            fail "R4 E2E: empty SHA256SUMS.sig fell back to README in localupdate (rc=$a_rc)"

        # status.sh offline_upd_find: signed Download shows up; unsigned is skipped;
        # the stat-keyed cache makes the second scan do zero unzipping.
        check_a_status_sig() (
            set +eu
            A3=$T/batch-a-status
            rm -rf "$A3"
            mkdir -p "$A3/w" "$A3/vd/bin" "$A3/vd/boot" "$A3/vd/update" "$A3/vd/sys/data/media/0/Download" || exit 1
            cp "$A/vdsign-host" "$A3/vd/bin/vdsign" && chmod 755 "$A3/vd/bin/vdsign" || exit 1
            cp "$A/key1.pub" "$A3/vd/boot/release.pub" || exit 1
            A3_D=$A3/vd/sys/data/media/0/Download
            cp "$A/zips/Veradroid-Libra2-1.3.0-upgrade.zip" "$A3_D/" || exit 1
            cp "$A/zips/Veradroid-Libra2-1.4.0-upgrade.zip" "$A3_D/" || exit 1
            cp "$A/zips/Veradroid-Libra2-9.9.9-upgrade.zip" "$A3_D/" || exit 1
            W=$A3/w; VD=$A3/vd; SYS=$A3/vd/sys
            if ! stat -c '%Y|%Z|%s|%i' / >/dev/null 2>&1; then
                stat() {
                    if [ "$1" = "-c" ]; then
                        case "$2" in
                            '%Y|%Z|%s|%i') printf '%s|%s|%s|%s\n' "$(command stat -f '%m' "$3")" "$(command stat -f '%c' "$3")" "$(command stat -f '%z' "$3")" "$(command stat -f '%i' "$3")" ;;
                            '%Y|%s') printf '%s|%s\n' "$(command stat -f '%m' "$3")" "$(command stat -f '%z' "$3")" ;;
                            '%Y') command stat -f '%m' "$3" ;;
                            *) command stat "$@" ;;
                        esac
                    else command stat "$@"; fi
                }
            fi
            unzip() { printf x >> "$A3/unzip.count"; command unzip "$@"; }
            OFFLINE_UPD_SETTLE_S=0
            . "$ST" || exit 1
            A3_VALID=$A3_D/Veradroid-Libra2-1.3.0-upgrade.zip
            A3_FORGED=$A3_D/Veradroid-Libra2-9.9.9-upgrade.zip
            # Version binding: same valid file accepted for 1.3.0, rejected for 9.9.9.
            offline_upd_sig_ok "$A3_VALID" 1.3.0 >/dev/null 2>&1 || exit 1
            offline_upd_sig_ok "$A3_VALID" 9.9.9 >/dev/null 2>&1 && exit 1
            offline_upd_sig_ok "$A/zips/Veradroid-Libra2-1.3.3-upgrade.zip" 1.3.3 >/dev/null 2>&1 || exit 1
            # R4: present-but-empty SRC sig must not fall back to the valid README trailer.
            offline_upd_sig_ok "$A/zips/Veradroid-Libra2-1.3.7-upgrade.zip" 1.3.7 >/dev/null 2>&1 && exit 1
            # R4: a file modified <5s ago is skipped without caching "bad".
            cp "$A/zips/Veradroid-Libra2-1.3.0-upgrade.zip" "$A3/fresh.zip" || exit 1
            OFFLINE_UPD_SETTLE_S=5
            offline_upd_sig_ok "$A3/fresh.zip" 1.3.0 >/dev/null 2>&1 && exit 1
            grep -qF "|$A3/fresh.zip|" "$W/ou.sig.cache" 2>/dev/null && exit 1
            touch -t 202001010000 "$A3/fresh.zip" 2>/dev/null || exit 1
            offline_upd_sig_ok "$A3/fresh.zip" 1.3.0 >/dev/null 2>&1 || exit 1
            OFFLINE_UPD_SETTLE_S=0
            : > "$A3/unzip.count"
            offline_upd_find > "$A3/hit1" || exit 1
            [ -s "$A3/unzip.count" ] || exit 1
            grep -q "$(printf 'Veradroid-Libra2-1.3.0-upgrade.zip\t1.3.0\tdownload')" "$A3/hit1" || exit 1
            grep -q '^ok|' "$W/ou.sig.cache" 2>/dev/null || exit 1
            grep -q '^bad|' "$W/ou.sig.cache" 2>/dev/null || exit 1
            : > "$A3/unzip.count"
            offline_upd_find > "$A3/hit2" || exit 1
            [ ! -s "$A3/unzip.count" ] || exit 1
            cmp -s "$A3/hit1" "$A3/hit2" || exit 1
            # Only a forged 9.9.9 copy left: must not produce a fake badge.
            rm -f "$A3_VALID" "$A3_D/Veradroid-Libra2-1.4.0-upgrade.zip"
            offline_upd_find > "$A3/hit3" || true
            [ ! -s "$A3/hit3" ] || exit 1
            exit 0
        )
        if check_a_status_sig; then
            ok "R3/R4 status.sh: README/SRC-sig verified, forged 9.9.9 hidden, empty sig/too-fresh skipped, version-bound cache (0 unzip)"
        else
            fail "R3/R4 status.sh: offline_upd_find signature/manifest/version/settle/cache misbehaves"
        fi

        check_a_cmd_verify() (
            set +eu
            W=$T/r3-cmd-w; VD=$T/r3-cmd-vd
            rm -rf "$W" "$VD"; mkdir -p "$W" "$VD/bin" "$VD/boot" || exit 1
            cp "$A/vdsign-host" "$VD/bin/vdsign" && chmod 755 "$VD/bin/vdsign" || exit 1
            cp "$A/key1.pub" "$VD/boot/release.pub" || exit 1
            t() { :; }
            eval "$(awk '/^cmd_norm_ver\(\) \{/{f=1} f{print} f&&/^}$/{exit}' "$CMD")"
            eval "$(awk '/^offlineupd_verify_zip\(\) \{/{f=1} f{print} f&&/^}$/{exit}' "$CMD")"
            offlineupd_verify_zip "$A/zips/Veradroid-Libra2-1.3.0-upgrade.zip" 1.3.0 >/dev/null 2>&1 || exit 1
            offlineupd_verify_zip "$A/zips/Veradroid-Libra2-1.3.3-upgrade.zip" 1.3.3 >/dev/null 2>&1 || exit 1
            offlineupd_verify_zip "$A/zips/Veradroid-Libra2-1.3.2-upgrade.zip" 1.3.2 >/dev/null 2>&1 && exit 1
            offlineupd_verify_zip "$A/zips/Veradroid-Libra2-9.9.9-upgrade.zip" 9.9.9 >/dev/null 2>&1 && exit 1
            offlineupd_verify_zip "$A/zips/Veradroid-Libra2-1.3.0-upgrade.zip" 9.9.9 >/dev/null 2>&1 && exit 1
            offlineupd_verify_zip "$A/zips/Veradroid-Libra2-1.3.4-upgrade.zip" 1.3.4 >/dev/null 2>&1 && exit 1
            offlineupd_verify_zip "$A/zips/Veradroid-Libra2-1.3.7-upgrade.zip" 1.3.7 >/dev/null 2>&1 && exit 1
            exit 0
        )
        if check_a_cmd_verify; then
            ok "R3/R4 cmd.sh: valid README/SRC-sig pass; wrong-key, forged 9.9.9, manifest mismatch, empty sig rejected"
        else
            fail "R3/R4 cmd.sh: offlineupd_verify_zip accepts a forged/tampered/empty-sig package or rejects a valid one"
        fi

        check_a_sign_sums() (
            set +eu
            R3=$T/r3-sign
            rm -rf "$R3"; mkdir -p "$R3/root/.adds/Veradroid-Libra2/boot" "$R3/work" || exit 1
            printf '0123456789abcdef  manifest.json\n' > "$R3/root/.adds/Veradroid-Libra2/SHA256SUMS" || exit 1
            printf 'Veradroid installer readme\n' > "$R3/root/README-INSTALL.txt" || exit 1
            cp "$A/key1.pub" "$R3/root/.adds/Veradroid-Libra2/boot/release.pub" || exit 1
            PKG_NAME=Veradroid-Libra2
            WORK=$R3/work
            SIGN_KEY=$A/key1
            VDSIGN_HOST=$A/vdsign-host
            ALLOW_UNSIGNED=0
            eval "$(awk '/^vdsign_host\(\) \{/{f=1} f{print} f&&/^}$/{exit}' "$BR")"
            eval "$(awk '/^sign_sums\(\) \{/{f=1} f{print} f&&/^}$/{exit}' "$BR")"
            sign_sums "$R3/root" >/dev/null 2>&1 || exit 1
            [ ! -e "$R3/root/.adds/Veradroid-Libra2/SHA256SUMS.sig" ] || exit 1
            [ "$(grep -cE '^SHA256SUMS-Ed25519-Sig: [0-9a-f]{128}$' "$R3/root/README-INSTALL.txt")" = 1 ] || exit 1
            grep -E '^SHA256SUMS-Ed25519-Sig: ' "$R3/root/README-INSTALL.txt" |
                sed 's/^SHA256SUMS-Ed25519-Sig: //' > "$R3/check.sig" || exit 1
            "$A/vdsign-host" verify "$R3/root/.adds/Veradroid-Libra2/boot/release.pub" \
                "$R3/root/.adds/Veradroid-Libra2/SHA256SUMS" "$R3/check.sig" >/dev/null 2>&1 || exit 1
            exit 0
        )
        if check_a_sign_sums; then
            ok "R3 build-release sign_sums fixture: signature stays outside \$vd; single README trailer verifies"
        else
            fail "R3 build-release sign_sums fixture: layout or README trailer signature is wrong"
        fi
    fi
else
    skip "S4 vdsign/localupdate E2E skipped (Zig, zip, unzip or sha256sum not available)"
fi

# 16d. Batch B: trust-boundary hardening (S6-S10): private ctl/, atomic W-staged
#      writes, symlink-safe lasttouch/fg/settings, authenticated fb2/sleep flags.
CTB=$TOP/host/kobo/boot/lib/container.sh
COMB=$TOP/host/kobo/boot/lib/common.sh
STOR=$TOP/host/kobo/boot/lib/storage.sh
ASLIM=$TOP/host/kobo/boot/lib/appslim.sh
WGB=$TOP/host/kobo/boot/lib/watchdog.sh
BTS=$TOP/host/kobo/boot/lib/bt.sh
STB=$TOP/host/kobo/boot/lib/status.sh
SLP=$TOP/host/kobo/boot/lib/sleep.sh
ACTB=$TOP/host/kobo/boot/action.sh
HWC=$TOP/android/hwcomposer/hwc_kindle.c
EPDB=$TOP/display/legacy/epd.c
VINB=$TOP/input/legacy/vinput.c
HLB=$J/HostLink.java
HSB=$J/HostService.java
HAB=$J/HomeActivity.java

bB_fixed() { grep -qF -- "$2" "$1" || fail "Batch B: $3 (missing in ${1#$TOP/})"; }
bB_none()  { if grep -qF -- "$2" "$1"; then fail "Batch B: $3 (still in ${1#$TOP/})"; fi; }
bB_mode()  { ls -ld "$1" 2>/dev/null | awk '{print $1}' | sed 's/[@+]//g'; }

# -- B-S6a: display_prepare pre-creates the two 1777-race targets, and the only
#           1777 directory it resets is $X (cmd_fifo_permissions owns ctl/home).
if grep -qF 'chmod 1777 "$X" "$X/ctl"' "$CTB" || grep -qF 'chmod 1777 "$X" "$X/ctl" "$X/home"' "$CTB"; then
    fail "Batch B: display_prepare still resets \$X/ctl (or home) to 1777"
else
    ok "Batch B: display_prepare resets only sticky \$X; ctl/home stay owned by cmd_fifo_permissions"
fi
bB_fixed "$CTB" ': > "$X/lasttouch" && chown 0:0 "$X/lasttouch" && chmod 0644 "$X/lasttouch"' \
    'display_prepare does not pre-create root:root 0644 lasttouch'
bB_fixed "$CTB" ': > "$X/fb2" && chown 1000:1003 "$X/fb2" && chmod 0660 "$X/fb2"' \
    'display_prepare does not pre-create system:graphics 0660 fb2'
bB_fixed "$CTB" ': > "$X/page" && chown 1000:1003 "$X/page" && chmod 0660 "$X/page"' \
    'display_prepare does not pre-create system:graphics 0660 page'
bB_fixed "$CTB" 'for _pf in appknobs.pkg appprof appknobs density.apps density.fg hostnet settings wrmaint.txt; do' \
    'display_prepare does not pre-create the host-published root files'
bB_fixed "$CTB" ': > "$X/$_pf" && chown 0:0 "$X/$_pf" && chmod 0644 "$X/$_pf"' \
    'pre-created host files are not root-owned 0644'
bB_fixed "$CTB" 'mkdir -m 0755 "$X/saver" && chown 0:0 "$X/saver"' \
    'display_prepare does not pre-create root-owned 0755 X/saver'
bB_fixed "$CTB" 'rm -rf "$W"/saver.* 2>/dev/null || true' \
    'display_prepare does not clean stale W/saver.* staging dirs'

# -- B-S6b: cmd_fifo_permissions tightens + sweeps ctl, keeps first-boot 1777,
#           and locks ctl+home to 0:0 0700 when the VeraHome uid is unavailable.
bB_fixed "$CTB" 'chown "$vh_uid:$vh_uid" "$X/ctl" && chmod 0700 "$X/ctl"' \
    'known uid does not tighten ctl to 0700 $vh_uid:$vh_uid'
bB_fixed "$CTB" 'for entry in "$X/ctl"/* "$X/ctl"/.[!.]* "$X/ctl"/..?*' \
    'ctl sweep does not cover dotfiles'
bB_fixed "$CTB" 'if [ -L "$entry" ]; then' 'ctl sweep never rejects symlinks'
bB_fixed "$CTB" 'rm -rf "$entry" || return 1' 'ctl sweep does not rm -rf untrusted entries'
bB_fixed "$CTB" '0|"$vh_uid") ;;' 'ctl sweep does not accept root / VeraHome owners'
bB_fixed "$CTB" '[ "$entry" != "$X/ctl/cmd" ] || continue' \
    'ctl sweep can remove the authenticated cmd FIFO'
bB_fixed "$CTB" 'chown "0:$vh_uid" "$X/ctl/cmd" && chmod 0660 "$X/ctl/cmd"' \
    'cmd FIFO is not root:VeraHome 0660'
bB_fixed "$CTB" '[ ! -d "$X/ctl" ] || [ -L "$X/ctl" ] || { chmod 1777 "$X/ctl" || return 1; }' \
    'first boot does not leave ctl at 1777 for VeraHome'
bB_fixed "$CTB" 'chown 0:0 "$X/ctl" && chmod 0755 "$X/ctl"' \
    'UID-unavailable fallback does not lock ctl to 0:0 0755'
bB_fixed "$CTB" 'chown 0:0 "$X/ctl/cmd" && chmod 0600 "$X/ctl/cmd"' \
    'UID-unavailable fallback does not lock the FIFO to 0:0 0600'
bB_fixed "$CTB" 'rm -f "$X/home/fg" || return 1' \
    'UID-unavailable fallback leaves a stale home/fg'
bB_fixed "$CTB" 'for entry in "$X/home"/* "$X/home"/.[!.]* "$X/home"/..?*' \
    'home sweep does not cover dotfiles'
bB_fixed "$CTB" '[ -L "$entry" ] || [ ! -f "$entry" ]' \
    'home sweep does not reject symlinks / non-regular entries'
bB_fixed "$CTB" 'cmd_uid=$(stat -c '\''%u'\'' "$X/ctl/cmd"' \
    'FIFO ownership is not read before the mode change'
bB_fixed "$CTB" 'cmd_mode=$(stat -c '\''%a'\'' "$X/ctl/cmd"' \
    'FIFO mode is not read before the mode change'
bB_fixed "$CTB" '[ "$cmd_mode" != 660 ] && [ "$cmd_mode" != 0660 ]' \
    'already-secured FIFO still bounces through 0600'
bB_fixed "$CTB" '[ "$cached_uid" -gt 0 ]' 'cached VeraHome uid is not validated numeric > 0'
bB_fixed "$CTB" 'IFS= read -r cached_uid < "$W/verahome.uid"' \
    'listen/booted do not fall back to $W/verahome.uid'
b_ctl_fn=$(awk '/^cmd_fifo_permissions\(\) \{/{f=1} f{print} f&&/^}$/{exit}' "$CTB")
b_ctl_sweep=$(printf '%s\n' "$b_ctl_fn" | grep -n 'for entry in "$X/ctl"' | head -1 | cut -d: -f1)
b_home_sweep=$(printf '%s\n' "$b_ctl_fn" | grep -n 'for entry in "$X/home"' | head -1 | cut -d: -f1)
b_cmd_mode=$(printf '%s\n' "$b_ctl_fn" | grep -n 'cmd_uid=$(stat' | head -1 | cut -d: -f1)
if [ -n "$b_ctl_sweep" ] && [ -n "$b_home_sweep" ] && [ -n "$b_cmd_mode" ] &&
    [ "$b_ctl_sweep" -lt "$b_cmd_mode" ] && [ "$b_home_sweep" -lt "$b_cmd_mode" ]; then
    ok "Batch B: ctl/home sweeps run before the cmd FIFO mode change"
else
    fail "Batch B: cmd FIFO mode is changed before the ctl/home sweeps"
fi
bB_fixed "$AB" 'chmod 1777 "$X" 2>/dev/null || true' \
    'after_boot does not leave only $X sticky'
bB_none "$AB" 'chmod 1777 "$X" "$X/ctl"' 'after_boot still reopens ctl to 1777'

check_b_ctl_permissions() (
    set +eu
    R=$T/b-ctl; rm -rf "$R"
    mkdir -p "$R/w" "$R/x/ctl" "$R/x/home" "$R/sys/data/system" || exit 1
    W=$R/w; X=$R/x; SYS=$R/sys
    VH_UID=10004
    t() { :; }
    eval "$(sed -n '/^cmd_fifo_permissions() {$/,/^}$/p' "$CTB")" || exit 1
    verahome_uid() { echo "$VH_UID"; }
    chown() { printf '%s %s\n' "$1" "$2" >> "$R/chown.log"; return 0; }
    chmod() { printf '%s %s\n' "$1" "$2" >> "$R/chmod.log"; command chmod "$@"; }
    stat() {
        if [ "$1" = "-c" ]; then
            case "$2" in
                %u)
                    case "$3" in
                        "$X/ctl/cmd") echo 0 ;;
                        "$X/ctl/foreign"|"$X/home/foreign") echo 1234 ;;
                        "$W/verahome.uid") echo 0 ;;
                        *) echo "$VH_UID" ;;
                    esac
                    return 0 ;;
                %g)
                    case "$3" in
                        "$X/ctl/cmd") echo "$VH_UID" ;;
                        *) command stat -c %g "$3" 2>/dev/null || command stat -f %g "$3" ;;
                    esac
                    return 0 ;;
                %a)
                    command stat -c %a "$3" 2>/dev/null || command stat -f %Lp "$3"
                    return 0 ;;
            esac
        fi
        command stat "$@"
    }
    mkfifo "$X/ctl/cmd" || exit 1
    printf 'keep\n' > "$X/ctl/status" || exit 1
    printf 'target\n' > "$R/target" || exit 1
    ln -s "$R/target" "$X/ctl/evil.link" || exit 1
    printf 'foreign\n' > "$X/ctl/foreign" || exit 1
    printf 'ack\n' > "$X/home/act.ack" || exit 1
    printf 'foreign\n' > "$X/home/foreign" || exit 1
    ln -s "$R/target" "$X/home/evil.link" || exit 1
    mkfifo "$X/home/fg" || exit 1
    cmd_fifo_permissions booted || exit 1
    [ -p "$X/ctl/cmd" ] || exit 1
    [ -f "$X/ctl/status" ] || exit 1
    [ ! -e "$X/ctl/evil.link" ] && [ ! -L "$X/ctl/evil.link" ] || exit 1
    [ "$(cat "$R/target")" = target ] || exit 1
    [ ! -e "$X/ctl/foreign" ] || exit 1
    [ -f "$X/home/act.ack" ] || exit 1
    [ ! -e "$X/home/foreign" ] || exit 1
    [ ! -e "$X/home/evil.link" ] && [ ! -L "$X/home/evil.link" ] || exit 1
    [ ! -e "$X/home/fg" ] && [ ! -p "$X/home/fg" ] || exit 1
    [ "$(bB_mode "$X/ctl")" = "drwx------" ] || exit 1
    [ "$(bB_mode "$X/home")" = "drwx------" ] || exit 1
    grep -qF -- "$VH_UID:$VH_UID $X/ctl" "$R/chown.log" || exit 1
    grep -qF -- "0:$VH_UID $X/ctl/cmd" "$R/chown.log" || exit 1
    # cached uid on listen: no 1777 reopen, and an already-secured FIFO is not bounced through 0600.
    rm -f "$R/chmod.log"
    verahome_uid() { :; }
    cmd_fifo_permissions listen || exit 1
    [ "$(bB_mode "$X/ctl")" = "drwx------" ] || exit 1
    if grep -qF -- "0600 $X/ctl/cmd" "$R/chmod.log"; then exit 1; fi
    # first boot: no uid + no cache -> ctl + home stay 1777, FIFO 0666 until after_boot.
    rm -rf "$X/ctl" "$X/home"; mkdir -p "$X/ctl" "$X/home" || exit 1
    mkfifo "$X/ctl/cmd" || exit 1
    : > "$SYS/data/system/packages.list"
    rm -f "$W/boot_completed"
    cmd_fifo_permissions prepare || exit 1
    [ "$(bB_mode "$X/ctl")" = "drwxrwxrwt" ] || exit 1
    [ "$(bB_mode "$X/home")" = "drwxrwxrwt" ] || exit 1
    case "$(bB_mode "$X/ctl/cmd")" in prw-rw-rw-*) ;; *) exit 1 ;; esac
    # true UID unavailable after boot: ctl 0755, home 0700, FIFO 0600, stale fg removed.
    printf 'com.stale.fg\n' > "$X/home/fg" || exit 1
    : > "$W/boot_completed"
    cmd_fifo_permissions booted || exit 1
    [ ! -e "$X/home/fg" ] && [ ! -L "$X/home/fg" ] || exit 1
    [ "$(bB_mode "$X/ctl")" = "drwxr-xr-x" ] || exit 1
    [ "$(bB_mode "$X/home")" = "drwx------" ] || exit 1
    case "$(bB_mode "$X/ctl/cmd")" in prw-------*) ;; *) exit 1 ;; esac
    grep -qF -- "0:0 $X/ctl" "$R/chown.log" || exit 1
    exit 0
)
if check_b_ctl_permissions; then
    ok "Batch B ctl fixture: cached-uid listen, 0700 ctl/home sweep (FIFO/symlink/foreign), no 0600 bounce, first boot 1777, uid-down ctl 0755/FIFO 0600"
else
    fail "Batch B ctl fixture: tighten/sweep/cache/first-boot/uid-unavailable behaviour is wrong"
fi

# -- B-S6c: kfb_atomic_write / kfb_touch_lasttouch never follow a symlink at <dest>.
check_b_kfb_helpers() (
    set +eu
    R=$T/b-helpers; rm -rf "$R"; mkdir -p "$R/w" "$R/x/ctl" || exit 1
    W=$R/w; X=$R/x
    VD_COMMON_HELPERS_ONLY=1 . "$COMB" || exit 1
    chown() { return 0; }
    mtime() { stat -c %Y "$1" 2>/dev/null || stat -f %m "$1"; }
    ino() { stat -c %i "$1" 2>/dev/null || stat -f %i "$1"; }
    links() { stat -c %h "$1" 2>/dev/null || stat -f %l "$1"; }
    printf 'original\n' > "$R/target" || exit 1
    ln -s "$R/target" "$X/ctl/out" || exit 1
    printf 'replacement\n' | kfb_atomic_write "$X/ctl/out" 0640 || exit 1
    [ ! -L "$X/ctl/out" ] && [ -f "$X/ctl/out" ] || exit 1
    [ "$(cat "$X/ctl/out")" = replacement ] || exit 1
    [ "$(cat "$R/target")" = original ] || exit 1
    [ "$(bB_mode "$X/ctl/out")" = "-rw-r-----" ] || exit 1
    # planted directory at <dest>: removed, never moved into.
    mkdir -p "$X/ctl/destdir" || exit 1
    printf 'inside\n' > "$X/ctl/destdir/inside" || exit 1
    printf 'dir-replacement\n' | kfb_atomic_write "$X/ctl/destdir" 0644 || exit 1
    [ -f "$X/ctl/destdir" ] && [ ! -L "$X/ctl/destdir" ] || exit 1
    [ "$(cat "$X/ctl/destdir")" = dir-replacement ] || exit 1
    [ ! -e "$X/ctl/destdir/inside" ] || exit 1
    # symlink to a directory: link removed, target directory untouched.
    mkdir -p "$R/dirtarget" || exit 1
    printf 'keep-dir\n' > "$R/dirtarget/keep" || exit 1
    ln -s "$R/dirtarget" "$X/ctl/linkdir" || exit 1
    printf 'link-replacement\n' | kfb_atomic_write "$X/ctl/linkdir" 0644 || exit 1
    [ -f "$X/ctl/linkdir" ] && [ ! -L "$X/ctl/linkdir" ] || exit 1
    [ "$(cat "$X/ctl/linkdir")" = link-replacement ] || exit 1
    [ "$(cat "$R/dirtarget/keep")" = keep-dir ] || exit 1
    # lasttouch symlink -> target: replaced atomically, target mtime untouched.
    ln -s "$R/target" "$X/lasttouch" || exit 1
    before=$(mtime "$R/target") || exit 1
    sleep 1
    kfb_touch_lasttouch || exit 1
    [ ! -L "$X/lasttouch" ] && [ -f "$X/lasttouch" ] || exit 1
    [ "$(cat "$R/target")" = original ] || exit 1
    [ "$(mtime "$R/target")" = "$before" ] || exit 1
    # root-owned regular file: touched in place (same inode) instead of replaced.
    first=$(ino "$X/lasttouch") || exit 1
    stat() {
        if [ "$1" = "-c" ] && [ "$2" = "%u" ]; then echo 0; return 0; fi
        command stat "$@"
    }
    kfb_touch_lasttouch || exit 1
    [ "$(ino "$X/lasttouch")" = "$first" ] || exit 1
    # sleep flag: foreign file, symlink and directory are all replaced by an empty regular file.
    printf 'foreign-sleep\n' > "$X/ctl/sleep" || exit 1
    kfb_sleep_flag_set || exit 1
    [ -f "$X/ctl/sleep" ] && [ ! -L "$X/ctl/sleep" ] && [ ! -s "$X/ctl/sleep" ] || exit 1
    [ "$(links "$X/ctl/sleep")" = 1 ] || exit 1
    rm -f "$X/ctl/sleep"; mkdir "$X/ctl/sleep" || exit 1
    kfb_sleep_flag_set || exit 1
    [ -f "$X/ctl/sleep" ] && [ ! -d "$X/ctl/sleep" ] && [ ! -s "$X/ctl/sleep" ] || exit 1
    rm -f "$X/ctl/sleep"; ln -s "$R/target" "$X/ctl/sleep" || exit 1
    kfb_sleep_flag_set || exit 1
    [ -f "$X/ctl/sleep" ] && [ ! -L "$X/ctl/sleep" ] && [ ! -s "$X/ctl/sleep" ] || exit 1
    [ "$(cat "$R/target")" = original ] || exit 1
    # no temp files left behind in X
    [ -z "$(ls -A "$X/ctl" | grep -Ev '^(out|destdir|linkdir|sleep)$')" ] || exit 1
    exit 0
)
if check_b_kfb_helpers; then
    ok "Batch B helpers: atomic writes replace symlinks, planted dirs and symlink-to-dirs; sleep flag replaces foreign/symlink/dir"
else
    fail "Batch B helpers: atomic replace, symlink-safe lasttouch or sleep-flag install is wrong"
fi

# -- B-R3: saver dir staging/cleanup and storage detail/info publishing.
SAVERB=$TOP/host/kobo/boot/lib/saver.sh
bB_fixed "$SAVERB" '_saver_tmp=$(mktemp -d "$W/saver.XXXXXX")' \
    'saver list does not stage in W'
bB_fixed "$SAVERB" "trap 'rm -rf \"\$_saver_tmp\"' EXIT INT TERM" \
    'saver staging has no EXIT/INT/TERM cleanup trap'
bB_fixed "$SAVERB" 'rm -rf "$X/saver"/* "$X/saver"/.[!.]* "$X/saver"/..?*' \
    'saver does not clear only the contents of X/saver'
bB_fixed "$SAVERB" 'rm -rf "$W"/saver.* "$X/ctl/saver.listed"' \
    'saver done does not clean W/saver.* + saver.listed'
bB_fixed "$STOP" 'rm -rf "$W"/saver.*' \
    'stop.sh does not clean W/saver.* staging dirs'
b_saver_done=$(sed -n '/^    done)/p' "$SAVERB")
if printf '%s\n' "$b_saver_done" | grep -qF 'rm -rf "$X/saver"/*' &&
    ! printf '%s\n' "$b_saver_done" | grep -qE 'rm -rf "\$X/saver"([^/]|$)'; then
    ok "Batch B: saver done keeps X/saver itself and only clears its contents"
else
    fail "Batch B: saver done deletes/replaces X/saver itself"
fi
if grep -qF 'rm -rf "$X/saver" && mkdir -m 0755 "$X/saver" && chown 0:0 "$X/saver"' "$SAVERB" &&
    grep -qF '[ -L "$X/saver" ] || [ ! -d "$X/saver" ]' "$SAVERB"; then
    ok "Batch B: saver repairs a foreign/symlinked X/saver before staging"
else
    fail "Batch B: saver does not authenticate/repair X/saver"
fi
bB_fixed "$STOR" 'tmp=$(mktemp "$W/storage.detail.XXXXXX") || exit 0' \
    'storage.detail is not W-staged'
bB_fixed "$STOR" 'kfb_replace_file "$tmp" "$X/ctl/storage.detail" 0644' \
    'storage.detail install is not guarded'
bB_fixed "$STOR" '_st_tmp=$(mktemp "$W/storage.XXXXXX") || return 0' \
    'storage info is not W-staged'
bB_fixed "$STOR" 'if st_info > "$_st_tmp" 2>/dev/null; then' \
    'storage info publishes even when st_info fails'
bB_fixed "$COMB" 'chmod "${3:-0644}" "$1" || { rm -rf "$1"; return 1; }' \
    'kfb_replace_file failure cleanup does not rm -rf a directory temp'

# -- B-S6d: no fixed-name *.tmp writes left directly in $X or $X/ctl.
b_tmp_bad=$(grep -nE '\$X/[^" ]*\.tmp' \
    "$STOR" "$ASLIM" "$WGB" "$CMD" "$BTS" "$STB" "$TOP/host/kobo/boot/lib/appprof.sh" \
    "$TOP/host/kobo/boot/lib/network.sh" "$TOP/host/kobo/boot/lib/settings.sh" \
    "$TOP/host/kobo/boot/lib/saver.sh" "$TOP/host/kobo/boot/lib/compile.sh" \
    "$TOP/host/kobo/boot/lib/webadmin.sh" "$TOP/host/kobo/boot/lib/progress.sh" |
    grep -Ev 'rm -f|rm -rf' || true)
if [ -z "$b_tmp_bad" ]; then
    ok "Batch B: no fixed-name *.tmp write remains under \$X/ or \$X/ctl/ (only rm cleanup)"
else
    fail "Batch B: fixed-name tmp write still under \$X: $b_tmp_bad"
fi
bB_fixed "$STOR" 'kfb_replace_file "$_st_tmp" "$X/ctl/storage" 0644' 'storage info is not W-staged atomic'
bB_fixed "$STOR" 'kfb_atomic_write "$X/ctl/storage.result" 0644' 'storage resize result is not W-staged atomic'
bB_fixed "$ASLIM" 'kfb_atomic_write "$X/appknobs.pkg" 0644' 'appknobs.pkg is not W-staged atomic'
bB_fixed "$WGB" '| kfb_atomic_write "$X/ctl/diag.export" 0644' 'diag.export is not W-staged atomic'
bB_fixed "$CMD" 'mktemp "$W/offlineupd.result.XXXXXX"' 'offlineupd receipt is not W-staged'
bB_fixed "$CMD" 'mktemp "$W/inst.$iname.XXXXXX"' 'install receipt is not W-staged'
bB_fixed "$CMD" 'mktemp "$W/uninst.$a.XXXXXX"' 'uninstall receipt is not W-staged'
bB_fixed "$CMD" 'mktemp "$W/cfgbackup.result.XXXXXX"' 'cfgbackup result is not W-staged'
bB_fixed "$CMD" 'mktemp "$W/cfgbackup.list.XXXXXX"' 'cfgbackup list is not W-staged'
bB_fixed "$CMD" 'kfb_replace_file "$_dd" "$X/ctl/diag.done" 0644' 'diag.done is not W-staged'
bB_fixed "$BTS" 'mktemp "$W/bt.result.XXXXXX"' 'bt.result is not W-staged'
bB_fixed "$BTS" 'mktemp "$W/bt.list.XXXXXX"' 'bt.list is not W-staged'
bB_fixed "$STB" 'mktemp "$W/status.XXXXXX"' 'status is not W-staged'
bB_none "$STB" 'status.tmp.$status_pid' 'status still uses a ctl/-local fixed temp'
bB_fixed "$TOP/host/kobo/boot/lib/appprof.sh" 'kfb_atomic_write "$X/appprof" 0644' 'appprof is not W-staged'
bB_fixed "$TOP/host/kobo/boot/lib/appprof.sh" 'kfb_atomic_write "$X/appknobs.d/epd" 0644' 'appknobs.d/epd is not W-staged'
bB_fixed "$TOP/host/kobo/boot/lib/appprof.sh" 'kfb_atomic_write "$X/appknobs" 0644' 'appknobs is not W-staged'
bB_fixed "$TOP/host/kobo/boot/lib/appprof.sh" 'kfb_atomic_write "$X/density.apps" 0644' 'density.apps is not W-staged'
bB_fixed "$TOP/host/kobo/boot/lib/appprof.sh" 'kfb_replace_file "$_df_tmp" "$X/density.fg" 0644' 'density.fg is not W-staged'
bB_fixed "$TOP/host/kobo/boot/lib/network.sh" 'mktemp "$W/hostnet.XXXXXX"' 'hostnet is not W-staged'
bB_fixed "$TOP/host/kobo/boot/lib/network.sh" 'kfb_replace_file "$_hn_tmp" "$X/hostnet" 0644' 'hostnet install is not guarded'
bB_fixed "$TOP/host/kobo/boot/lib/settings.sh" 'mktemp "$W/settings.XXXXXX"' 'settings publish is not W-staged'
bB_fixed "$TOP/host/kobo/boot/lib/settings.sh" 'kfb_replace_file "$_sptmp" "$X/settings" 0644' 'settings install is not guarded'
bB_fixed "$TOP/host/kobo/boot/lib/saver.sh" 'mktemp -d "$W/saver.XXXXXX"' 'saver dir is not W-staged'
bB_fixed "$TOP/host/kobo/boot/lib/saver.sh" 'mv -f "$_sf" "$X/saver/"' 'saver does not move staged files into X/saver'
bB_fixed "$TOP/host/kobo/boot/lib/saver.sh" 'kfb_atomic_write "$X/ctl/saver.listed" 0644' 'saver.listed is not W-staged'
bB_fixed "$TOP/host/kobo/boot/lib/compile.sh" 'mktemp "$W/compile.status.XXXXXX"' 'compile.status is not W-staged'
bB_fixed "$TOP/host/kobo/boot/lib/compile.sh" 'kfb_replace_file "$_cst_tmp" "$CST" 0644' 'compile.status install is not guarded'
bB_fixed "$TOP/host/kobo/boot/lib/webadmin.sh" 'mktemp "$W/apkinst.status.XXXXXX"' 'apkinst.status is not W-staged'
bB_fixed "$TOP/host/kobo/boot/lib/webadmin.sh" 'kfb_replace_file "$_as_t" "$X/ctl/apkinst.status" 0644' 'apkinst.status install is not guarded'
bB_fixed "$TOP/host/kobo/boot/lib/progress.sh" 'mktemp "$W/vp.XXXXXX"' 'vp_kvw is not W-staged'
bB_fixed "$TOP/host/kobo/boot/lib/progress.sh" 'kfb_replace_file "$_vp_tmp" "$kf" 0644' 'vp_kvw install is not guarded'
bB_none "$SLP" 'chmod 644 "$X/lasttouch"' 'sleep.sh still chmods lasttouch (follows a symlink)'
if [ "$(grep -c 'kfb_touch_lasttouch' "$SLP")" -ge 4 ] &&
    [ "$(grep -c 'kfb_touch_lasttouch' "$ACTB")" -ge 2 ]; then
    ok "Batch B: sleep.sh/action.sh use kfb_touch_lasttouch (never touch+chmod a symlink)"
else
    fail "Batch B: sleep.sh/action.sh still touch/chmod lasttouch directly"
fi
bB_fixed "$COMB" 'kfb_replace_file() { # <tmp> <dest> [mode]' 'shared kfb_replace_file missing'
bB_fixed "$COMB" 'kfb_atomic_write() { # <dest> [mode]  (content on stdin)' 'shared kfb_atomic_write missing'
bB_fixed "$COMB" 'kfb_touch_lasttouch() {' 'shared kfb_touch_lasttouch missing'
bB_fixed "$COMB" 'kfb_sleep_flag_set() {' 'shared kfb_sleep_flag_set missing'
bB_fixed "$COMB" 'chown 0:0 "$_kfb_sf"' 'sleep flag temp is not made root-owned'
bB_fixed "$ACTB" 'kfb_replace_file() {' 'action.sh does not guard its atomic publishers'
bB_fixed "$ACTB" '[ ! -L "$X/lasttouch" ]' 'action.sh fast path does not reject a lasttouch symlink'
bB_fixed "$TOP/host/kobo/boot/lib/input.sh" '--touch-stamp2 "$X/lasttouch"' 'vinput touch-stamp2 is not $X/lasttouch'
for b_sf in "$SLP" "$TOP/host/kobo/boot/lib/splash.sh" "$TOP/host/kobo/boot/veradroid.sh" "$TOP/host/kobo/boot/resize.sh"; do
    bB_fixed "$b_sf" 'kfb_sleep_flag_set' "sleep flag writer not atomic in ${b_sf#$TOP/}"
done
bB_none "$SLP" 'touch "$W/sleeping" "$X/ctl/sleep"' 'sleep.sh still touches ctl/sleep directly'
bB_none "$TOP/host/kobo/boot/lib/splash.sh" 'touch $X/ctl/sleep' 'splash.sh still touches ctl/sleep directly'
bB_none "$TOP/host/kobo/boot/veradroid.sh" 'touch "$X/ctl/sleep"' 'veradroid.sh still touches ctl/sleep directly'
bB_none "$TOP/host/kobo/boot/resize.sh" 'touch "$X/ctl/sleep"' 'resize.sh still touches ctl/sleep directly'

# -- B-S7/S8: fb2 and fb2.ok are opened O_NOFOLLOW, 0660 (never 0666), and epd
#              authenticates uid / nlink / regular-file / non-world-writable.
b_hwc_fb2=$(awk '/^static int fb2_map\(struct ctx \*c\)/{f=1} f{print} f&&/^}$/{exit}' "$HWC")
b_hwc_bad=0
printf '%s\n' "$b_hwc_fb2" | grep -qF 'O_RDWR | O_NOFOLLOW | O_CLOEXEC' || b_hwc_bad=1
printf '%s\n' "$b_hwc_fb2" | grep -qF 'O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0660' || b_hwc_bad=1
printf '%s\n' "$b_hwc_fb2" | grep -qF 'errno == ENOENT' || b_hwc_bad=1
printf '%s\n' "$b_hwc_fb2" | grep -qF 'S_ISREG(sb.st_mode)' || b_hwc_bad=1
printf '%s\n' "$b_hwc_fb2" | grep -qF '(sb.st_mode & 0002) != 0' || b_hwc_bad=1
printf '%s\n' "$b_hwc_fb2" | grep -q '0666' && b_hwc_bad=1
if [ "$b_hwc_bad" -eq 0 ]; then
    ok "Batch B hwc: fb2 opened O_NOFOLLOW, created 0660 only on ENOENT, host fstat regular/non-world-writable (no 0666)"
else
    fail "Batch B hwc: fb2_map no longer O_NOFOLLOW/0660/ENOENT-only or still uses 0666"
fi

b_epd_fb2=$(awk '/^static int fb2_ok\(void\)/{f=1} f{print} f&&/^}$/{exit}' "$EPDB")
b_epd_sleep=$(awk '/^static int sleep_active\(const char \*sleepf\)/{f=1} f{print} f&&/^}$/{exit}' "$EPDB")
b_epd_punch=$(awk '/^static int punch_rgbx\(int sfd\)/{f=1} f{print} f&&/^}$/{exit}' "$EPDB")
b_epd_page=$(awk '/char \*sl = strrchr\(pf, .\/.\);/{f=1} f{print} f&&/^    }$/{exit}' "$EPDB")
b_epd_bad=0
printf '%s\n' "$b_epd_fb2" | grep -qF 'O_RDWR | O_NOFOLLOW | O_CLOEXEC' || b_epd_bad=1
printf '%s\n' "$b_epd_fb2" | grep -qF 'PROT_READ, MAP_SHARED, fd, 0' || b_epd_bad=1
printf '%s\n' "$b_epd_fb2" | grep -qF 'S_ISREG(sb.st_mode)' || b_epd_bad=1
printf '%s\n' "$b_epd_fb2" | grep -qF 'sb.st_nlink == 1' || b_epd_bad=1
printf '%s\n' "$b_epd_fb2" | grep -qF '(sb.st_uid == 0 || sb.st_uid == 1000)' || b_epd_bad=1
printf '%s\n' "$b_epd_fb2" | grep -qF '(sb.st_mode & 0002) == 0' || b_epd_bad=1
printf '%s\n' "$b_epd_punch" | grep -qF 'if (fb2_fd < 0) fb2_ok();' || b_epd_bad=1
printf '%s\n' "$b_epd_punch" | grep -qF 'FALLOC_FL_PUNCH_HOLE | FALLOC_FL_KEEP_SIZE' || b_epd_bad=1
if printf '%s\n' "$b_epd_punch" | grep -q 'EBADF'; then b_epd_bad=1; fi
b_epd_fb2ok=$(awk '/if \(fb2_ready\[0\]\)/{f=1} f{print} f&&/^    }$/{exit}' "$EPDB")
printf '%s\n' "$b_epd_fb2ok" | grep -qF 'O_WRONLY | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0644' || b_epd_bad=1
printf '%s\n' "$b_epd_fb2ok" | grep -qF 'fstat(okfd, &okst) != 0 || !S_ISREG(okst.st_mode)' || b_epd_bad=1
printf '%s\n' "$b_epd_fb2ok" | grep -qF 'okst.st_uid != 0 || okst.st_nlink != 1' || b_epd_bad=1
printf '%s\n' "$b_epd_fb2ok" | grep -qF 'unlink(fb2_ready);' || b_epd_bad=1
printf '%s\n' "$b_epd_fb2ok" | grep -qF 'O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0644' || b_epd_bad=1
printf '%s\n' "$b_epd_fb2ok" | grep -qF 'cannot create %s' || b_epd_bad=1
printf '%s\n' "$b_epd_sleep" | grep -qF 'lstat(sleepf, &st) == 0' || b_epd_bad=1
printf '%s\n' "$b_epd_sleep" | grep -qF 'st.st_uid == 0 && st.st_nlink == 1' || b_epd_bad=1
printf '%s\n' "$b_epd_page" | grep -qF 'O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC' || b_epd_bad=1
printf '%s\n' "$b_epd_page" | grep -qF 'S_ISREG(psb.st_mode)' || b_epd_bad=1
printf '%s\n' "$b_epd_page" | grep -qF 'psb.st_nlink == 1' || b_epd_bad=1
printf '%s\n' "$b_epd_page" | grep -qF '(psb.st_uid == 0 || psb.st_uid == 1000)' || b_epd_bad=1
if grep -q 'access(sleepf' "$EPDB"; then b_epd_bad=1; fi
if [ "$b_epd_bad" -eq 0 ]; then
    ok "Batch B epd: fb2 O_RDWR|O_NOFOLLOW (PROT_READ mmap) + punch fb2_ok, page O_RDONLY|O_NOFOLLOW auth, fb2.ok O_EXCL, sleep_active lstat uid0 nlink1"
else
    fail "Batch B epd: fb2/punch/page/fb2.ok/sleep authentication regressed"
fi

b_hwc_page=$(awk '/^static void notify\(struct ctx \*c, int page, int y0, int y1\)/{f=1} f{print} f&&/^}$/{exit}' "$HWC")
b_page_bad=0
printf '%s\n' "$b_hwc_page" | grep -qF 'O_WRONLY | O_NOFOLLOW | O_TRUNC | O_NONBLOCK | O_CLOEXEC' || b_page_bad=1
printf '%s\n' "$b_hwc_page" | grep -qF 'O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC, 0660' || b_page_bad=1
printf '%s\n' "$b_hwc_page" | grep -qF 'errno == ENOENT' || b_page_bad=1
if [ "$b_page_bad" -eq 0 ]; then
    ok "Batch B hwc: page is written O_WRONLY|O_NOFOLLOW|O_TRUNC, created 0660 only on ENOENT"
else
    fail "Batch B hwc: page write is not O_NOFOLLOW or lacks the ENOENT-only 0660 create"
fi

b_v_sleep=$(awk '/^static int is_sleeping\(void\)/{f=1} f{print} f&&/^}$/{exit}' "$VINB")
b_v_stamp=$(awk '/^static void touch_stamp\(const char \*path\)/{f=1} f{print} f&&/^}$/{exit}' "$VINB")
b_v_bad=0
printf '%s\n' "$b_v_sleep" | grep -qF 'lstat(SLEEP_FLAG, &st) == 0' || b_v_bad=1
printf '%s\n' "$b_v_sleep" | grep -qF 'S_ISREG(st.st_mode)' || b_v_bad=1
printf '%s\n' "$b_v_sleep" | grep -qF 'st.st_uid == 0 && st.st_nlink == 1' || b_v_bad=1
printf '%s\n' "$b_v_stamp" | grep -qF 'O_WRONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK' || b_v_bad=1
printf '%s\n' "$b_v_stamp" | grep -qF 'fstat(fd, &st) == 0 && S_ISREG(st.st_mode)' || b_v_bad=1
printf '%s\n' "$b_v_stamp" | grep -qF 'futimens(fd, NULL)' || b_v_bad=1
b_v_fg=$(awk '/^static int back_excluded\(void\)/{f=1} f{print} f&&/^}$/{exit}' "$VINB")
printf '%s\n' "$b_v_fg" | grep -qF 'O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC' || b_v_bad=1
printf '%s\n' "$b_v_fg" | grep -qF 'fstat(fd, &st) == 0 && S_ISREG(st.st_mode)' || b_v_bad=1
printf '%s\n' "$b_v_fg" | grep -qF 'close(fd);' || b_v_bad=1
if [ "$b_v_bad" -eq 0 ]; then
    ok "Batch B vinput: is_sleeping lstat regular root single-link; --touch-stamp2 and --fg open O_NOFOLLOW on regular fds"
else
    fail "Batch B vinput: sleep flag, touch-stamp or fg FIFO/symlink handling regressed"
fi
b_fg_guard_bad=
for b_fg_f in "$TOP/host/kobo/boot/lib/bgnice.sh" "$CMD" "$TOP/host/kobo/boot/lib/compile.sh" \
              "$TOP/host/kobo/boot/lib/energy.sh" "$WGB"; do
    grep -qF '[ -f "$X/home/fg" ] && [ ! -L "$X/home/fg" ]' "$b_fg_f" ||
        b_fg_guard_bad="$b_fg_guard_bad ${b_fg_f##*/}"
done
if [ -z "$b_fg_guard_bad" ]; then
    ok "Batch B: all host fg readers require a regular non-symlink \$X/home/fg (FIFO cannot block)"
else
    fail "Batch B: unguarded fg reader:$b_fg_guard_bad"
fi

# -- B-S9: settings.tmp/fg are unique O_EXCL|O_NOFOLLOW files; fg lives in the
#           private $X/home and every host reader follows it there.
b_hl_settings=$(awk '/static synchronized boolean settings\(String lines\)/{f=1} f{print} f&&/^    }$/{exit}' "$HLB")
b_hl_bad=0
printf '%s\n' "$b_hl_settings" | grep -qF 'O_CREAT' || b_hl_bad=1
printf '%s\n' "$b_hl_settings" | grep -qF 'O_EXCL | android.system.OsConstants.O_NOFOLLOW' || b_hl_bad=1
printf '%s\n' "$b_hl_settings" | grep -qF 'android.system.Os.lstat(cur.getPath())' || b_hl_bad=1
printf '%s\n' "$b_hl_settings" | grep -qF 'S_ISREG(st.st_mode)' || b_hl_bad=1
printf '%s\n' "$b_hl_settings" | grep -qF 'st.st_uid == android.system.Os.getuid()' || b_hl_bad=1
printf '%s\n' "$b_hl_settings" | grep -qF 'st.st_nlink == 1' || b_hl_bad=1
if grep -qF 'CTL + "settings.tmp"' "$HLB"; then b_hl_bad=1; fi
bB_fixed "$HLB" 'static final String HOME = KFB + "home/";' 'HostLink.HOME is missing'
bB_fixed "$HSB" 'new File(HostLink.HOME + "fg." + System.nanoTime() + ".tmp")' 'HostService fg temp is not in HOME'
bB_fixed "$HSB" 'O_WRONLY' 'HostService fg open lacks O_WRONLY'
bB_fixed "$HSB" '| android.system.OsConstants.O_EXCL' 'HostService fg open lacks O_EXCL'
bB_fixed "$HSB" '| android.system.OsConstants.O_NOFOLLOW' 'HostService fg open lacks O_NOFOLLOW'
bB_fixed "$HSB" 'fgTmp.renameTo(new File(HostLink.HOME + "fg"))' 'HostService does not publish HOME/fg atomically'
bB_fixed "$HAB" 'new java.io.FileReader(HostLink.HOME + "fg")' 'HomeActivity still reads KFB/fg'
b_fg_bad=$(grep -rn '\$X/fg\b\|KFB + "fg"\|KFB + "fg.tmp"' "$TOP/host/kobo" "$J" 2>/dev/null || true)
if [ -z "$b_fg_bad" ]; then
    ok "Batch B: ctl settings unique O_EXCL|O_NOFOLLOW + settings.new lstat merge; fg writers/readers all use HOME/fg"
else
    fail "Batch B: stale \$X/fg or KFB/fg reference: $b_fg_bad"
fi
if [ "$b_hl_bad" -eq 0 ]; then
    ok "Batch B settings(): unique ctl temp, O_CREAT|O_EXCL|O_NOFOLLOW 0600, own regular single-link merge only"
else
    fail "Batch B settings(): fixed settings.tmp or missing O_EXCL|O_NOFOLLOW/lstat checks"
fi

# 16e. Batch C: upgrade/boot/uninstall reliability (R2, R3, R4, R5, R6, R7, M17).
LAUNCH=$TOP/host/kobo/launch.sh
IS=$TOP/host/kobo/boot/init-sysimg.sh
INS=$TOP/host/kobo/install.sh
VER=$TOP/host/kobo/boot/veradroid.sh
UNIN=$TOP/host/kobo/boot/uninstall.sh
NMREL=$TOP/host/kobo/nm/Veradroid-Libra2
DEP=$TOP/tools/kobo/deploy-kobo.sh

# -- R2 static: outer launcher, entry points, packaging and commit-marker order.
if [ -x "$LAUNCH" ] &&
    grep -qF 'if ! boot_complete "$VD/boot"; then' "$LAUNCH" &&
    grep -qF 'if boot_complete "$_l_try"; then' "$LAUNCH" &&
    grep -qF '"$STAGE/boot.old"' "$LAUNCH" &&
    grep -qF '"$BAK/boot"' "$LAUNCH" &&
    grep -qF 'rm -rf "$VD/boot" &&' "$LAUNCH" &&
    grep -qF 'chmod 755 "$VD/boot/"*.sh' "$LAUNCH" &&
    grep -qF 'sh "$VD/boot/lib/localupdate.sh" recover --quiet' "$LAUNCH" &&
    grep -qF 'VD="$VD" sh "$BAK/boot/lib/localupdate.sh" recover --quiet' "$LAUNCH" &&
    grep -qF 'refusing to boot a half-applied upgrade' "$LAUNCH" &&
    grep -qF 'exit 1' "$LAUNCH" &&
    grep -qF 'exec sh "$VD/boot/veradroid.sh" "$@"' "$LAUNCH"; then
    ok "R2 launch.sh (0755): boot_complete() restore (stage then BAK), localupdate recover with BAK fallback, and INPROG-still-present refusal before exec"
else
    fail "R2 launch.sh missing/broken (boot_complete restore, BAK updater fallback or half-upgrade refusal)"
fi
if grep -Fq "cmd_spawn:/bin/sh -c '[ -f /mnt/onboard/.adds/Veradroid-Libra2/launch.sh ] && exec sh /mnt/onboard/.adds/Veradroid-Libra2/launch.sh home || exec sh /mnt/onboard/.adds/Veradroid-Libra2/boot/veradroid.sh home'" "$NMREL" &&
    grep -Fq 'menu_item:main:Veradroid-Libra2 停止:cmd_spawn:/bin/sh /mnt/onboard/.adds/Veradroid-Libra2/boot/stop.sh' "$NMREL" &&
    grep -Fq 'menu_item:main:Veradroid-Libra2 卸载:cmd_output:9000:/bin/sh /mnt/onboard/.adds/Veradroid-Libra2/boot/uninstall.sh --nm' "$NMREL"; then
    ok "R2 NickelMenu: launch entry prefers \$VD/launch.sh and falls back to boot/veradroid.sh (v1.2.0 upgrade safe); stop and uninstall entries kept"
else
    fail "R2 NickelMenu launch entry lost its launch.sh -> boot/veradroid.sh fallback or dropped stop/uninstall"
fi
if grep -qF 'cp "$TOP/host/kobo/launch.sh" "$vd/launch.sh"' "$BR" &&
    grep -qF '"$vd/launch.sh"' "$BR" &&
    grep -qF 'cp "$TOP/host/kobo/launch.sh" "$STAGE/launch.sh"' "$DEP" &&
    grep -qF '"$STAGE/launch.sh"' "$DEP"; then
    ok "R2 build-release.sh + deploy-kobo.sh ship launch.sh 0755 outside boot/"
else
    fail "R2 build/deploy do not copy+chmod host/kobo/launch.sh"
fi
lu_rec=$(grep -n '^recover_interrupted || exit 1$' "$LU" | head -1 | cut -d: -f1)
lu_rmstage=$(grep -n '^rm -rf "\$STAGE"$' "$LU" | head -1 | cut -d: -f1)
lu_rmbak=$(grep -n '^rm -rf "\$BAK" && mkdir -p "\$BAK"' "$LU" | head -1 | cut -d: -f1)
lu_syncbak=$(grep -n '^sync || fail "无法同步回滚备份"$' "$LU" | head -1 | cut -d: -f1)
lu_inprog=$(grep -n '^: > "\$INPROG" || fail' "$LU" | head -1 | cut -d: -f1)
lu_apply=$(grep -n '^for item in \$payload; do$' "$LU" | head -1 | cut -d: -f1)
lu_inprog_done=$(grep -n '^rm -f "\$INPROG" && sync || rollback' "$LU" | head -1 | cut -d: -f1)
lu_rec_fn=$(awk '/^recover_interrupted\(\) \{/{f=1} f{print} f&&/^}$/{exit}' "$LU")
if [ -n "$lu_rec" ] && [ -n "$lu_rmstage" ] && [ -n "$lu_rmbak" ] &&
    [ -n "$lu_syncbak" ] && [ -n "$lu_inprog" ] && [ -n "$lu_apply" ] && [ -n "$lu_inprog_done" ] &&
    [ "$lu_rec" -lt "$lu_rmstage" ] && [ "$lu_rec" -lt "$lu_rmbak" ] &&
    [ "$lu_syncbak" -lt "$lu_inprog" ] && [ "$lu_inprog" -lt "$lu_apply" ] &&
    [ "$lu_inprog_done" -gt "$lu_apply" ] &&
    grep -qF 'recovered interrupted upgrade from $BAK' "$LU" &&
    grep -qF 'rm -f "$INPROG" && sync || fail' "$LU" &&
    grep -qF "payload='boot bin models kmod koplugin nm seed rootfs.tar.gz install.sh launch.sh" "$LU" &&
    grep -qF '[ -f "$VD/launch.sh" ] && chmod 755 "$VD/launch.sh"' "$LU" &&
    grep -q '^boot_complete() {' "$LU" &&
    grep -qF 'if ! boot_complete "$VD/boot"; then' "$LU" &&
    grep -qF 'if boot_complete "$_ri_try"; then' "$LU" &&
    grep -q '^restore_external_entries_from_bak() {' "$LU" &&
    grep -qF 'restore_external_entries_from_bak || _ri_failed=' "$LU" &&
    grep -qF 'restore_external_entries_from_bak || restore_failed=' "$LU" &&
    ! printf '%s\n' "$lu_rec_fn" | grep -qF 'rm -rf "$BAK"'; then
    ok "R2 localupdate.sh: INPROG written after backup sync/before payload and cleared after commit/rollback; recover runs before STAGE/BAK deletion and never wipes BAK"
else
    fail "R2 localupdate.sh commit-marker/recovery ordering or BAK preservation is wrong"
fi
if grep -qF '[ "$MODE" = install ] || [ "$MODE" = recover ]' "$LU" &&
    grep -qF 'usage: localupdate.sh check | install' "$LU" &&
    grep -qF 'sh "$VD/boot/lib/localupdate.sh" recover --quiet' "$LAUNCH"; then
    ok "R2 localupdate.sh: 'recover [--quiet]' mode accepted alongside check/install"
else
    fail "R2 localupdate.sh recover mode or usage is missing"
fi

check_c_launch_recovery() (
    set +eu
    for where in stage bak; do
        R=$T/c-launch-$where; VD=$R/vd
        rm -rf "$R"; mkdir -p "$VD/logs" "$VD/boot" || exit 1
        # Incomplete boot/: launcher only, no lib/ — boot_complete() must reject it.
        printf '#!/bin/sh\nexit 0\n' > "$VD/boot/veradroid.sh" || exit 1
        if [ "$where" = stage ]; then
            cand=$VD/state/update.stage/boot.old
        else
            cand=$VD/state/upgrade.bak/boot
        fi
        mkdir -p "$cand/lib" || exit 1
        printf '#!/bin/sh\nprintf "%%s\\n" "$*" > "%s/booted"\n' "$R" > "$cand/veradroid.sh" || exit 1
        printf 'complete common\n' > "$cand/lib/common.sh" || exit 1
        printf 'complete updater\n' > "$cand/lib/localupdate.sh" || exit 1
        printf '%s\n' "$where" > "$cand/marker" || exit 1
        chmod 755 "$cand/veradroid.sh" || exit 1
        VD=$VD sh "$LAUNCH" home >/dev/null 2>&1 || exit 1
        [ -x "$VD/boot/veradroid.sh" ] || exit 1
        [ -f "$VD/boot/lib/common.sh" ] && [ -f "$VD/boot/lib/localupdate.sh" ] || exit 1
        [ "$(cat "$VD/boot/marker")" = "$where" ] || exit 1
        [ "$(cat "$R/booted")" = home ] || exit 1
    done
    exit 0
)
if check_c_launch_recovery; then
    ok "R2 launch.sh fixture: missing boot/ restored from stage/boot.old first, then upgrade.bak/boot, and boots veradroid.sh home"
else
    fail "R2 launch.sh fixture: boot/ recovery order or exec handoff failed"
fi

check_c_launch_recover_order() (
    set +eu
    R=$T/c-launch-recover; VD=$R/vd
    rm -rf "$R"; mkdir -p "$VD/boot/lib" "$VD/state" "$VD/logs" || exit 1
    : > "$VD/state/upgrade.in_progress" || exit 1
    : > "$VD/boot/lib/common.sh" || exit 1
    printf '#!/bin/sh\necho "localupdate $*" >> "%s/order"\nrm -f "%s/state/upgrade.in_progress"\n' "$R" "$VD" > "$VD/boot/lib/localupdate.sh" || exit 1
    printf '#!/bin/sh\necho veradroid >> "%s/order"\n' "$R" > "$VD/boot/veradroid.sh" || exit 1
    VD=$VD sh "$LAUNCH" home >/dev/null 2>&1 || exit 1
    [ "$(sed -n '1p' "$R/order")" = "localupdate recover --quiet" ] || exit 1
    [ "$(sed -n '2p' "$R/order")" = "veradroid" ] || exit 1
    exit 0
)
if check_c_launch_recover_order; then
    ok "R2 launch.sh fixture: localupdate.sh recover --quiet runs before veradroid.sh when upgrade.in_progress exists"
else
    fail "R2 launch.sh fixture: recover does not run before Android boot"
fi

check_c_launch_full_recovery() (
    set +eu
    R=$T/c-launch-full; VD=$R/vd
    rm -rf "$R"
    mkdir -p "$VD/state/update.stage/boot.old/lib" "$VD/state/upgrade.bak/boot/lib" "$VD/logs" "$R/w" || exit 1
    # boot.old: the payload boot moved aside mid-swap (new veradroid + new updater).
    printf '#!/bin/sh\necho new-boot >> "%s/order"\n' "$R" > "$VD/state/update.stage/boot.old/veradroid.sh" || exit 1
    cp "$TOP/host/kobo/boot/lib/common.sh" "$VD/state/update.stage/boot.old/lib/common.sh" || exit 1
    sed "s#^W=/tmp/veradroid#W=$R/w#" "$LU" > "$VD/state/update.stage/boot.old/lib/localupdate.sh" || exit 1
    chmod 755 "$VD/state/update.stage/boot.old/veradroid.sh" || exit 1
    # Half-updated $VD + intact $BAK + INPROG.
    printf '2.0.0-kobo-libra2\n' > "$VD/VERSION" || exit 1
    printf 'new manifest\n' > "$VD/manifest.json" || exit 1
    printf 'new launch\n' > "$VD/launch.sh" || exit 1
    : > "$VD/state/upgrade.in_progress" || exit 1
    printf '1.0.0-kobo-libra2\n' > "$VD/state/upgrade.bak/VERSION" || exit 1
    printf 'old manifest\n' > "$VD/state/upgrade.bak/manifest.json" || exit 1
    printf 'old install\n' > "$VD/state/upgrade.bak/install.sh" || exit 1
    printf '#!/bin/sh\necho old-boot >> "%s/order"\n' "$R" > "$VD/state/upgrade.bak/boot/veradroid.sh" || exit 1
    printf 'old common\n' > "$VD/state/upgrade.bak/boot/lib/common.sh" || exit 1
    printf 'old updater\n' > "$VD/state/upgrade.bak/boot/lib/localupdate.sh" || exit 1
    chmod 755 "$VD/state/upgrade.bak/boot/veradroid.sh" || exit 1
    VD=$VD sh "$LAUNCH" home >/dev/null 2>&1 || exit 1
    [ "$(cat "$R/order")" = "old-boot" ] || exit 1
    [ "$(cat "$VD/VERSION")" = "1.0.0-kobo-libra2" ] || exit 1
    [ -f "$VD/state/upgrade.bak/VERSION" ] || exit 1
    [ ! -e "$VD/state/upgrade.in_progress" ] || exit 1
    [ ! -e "$VD/state/update.stage" ] || exit 1
    [ ! -e "$VD/launch.sh" ] || exit 1
    exit 0
)
if check_c_launch_full_recovery; then
    ok "R2 integration fixture: missing boot/ + INPROG + intact BAK -> launch restores stage boot, recover rolls \$VD back, then the OLD veradroid boots"
else
    fail "R2 integration fixture: full launch->recover->old-rootfs handoff failed"
fi

check_c_launch_bak_updater() (
    set +eu
    R=$T/c-launch-bak-updater; VD=$R/vd
    rm -rf "$R"
    mkdir -p "$VD/boot" "$VD/state/upgrade.bak/boot/lib" "$VD/logs" "$R/w" || exit 1
    printf '#!/bin/sh\necho booted > "%s/veradroid-ran"\n' "$R" > "$VD/boot/veradroid.sh" || exit 1
    : > "$VD/state/upgrade.in_progress" || exit 1
    printf '#!/bin/sh\necho old\n' > "$VD/state/upgrade.bak/boot/veradroid.sh" || exit 1
    cat > "$VD/state/upgrade.bak/boot/lib/localupdate.sh" <<EOF
#!/bin/sh
echo bak-updater > "$R/bak-updater-ran"
rm -f "\$VD/state/upgrade.in_progress"
exit 0
EOF
    chmod 755 "$VD/state/upgrade.bak/boot/lib/localupdate.sh" || exit 1
    VD=$VD sh "$LAUNCH" home >/dev/null 2>&1 || exit 1
    [ -f "$R/bak-updater-ran" ] || exit 1
    [ -f "$R/veradroid-ran" ] || exit 1
    [ ! -e "$VD/state/upgrade.in_progress" ] || exit 1
    exit 0
)
if check_c_launch_bak_updater; then
    ok "R2 launch.sh fixture: an incomplete boot/ runs recover from \$BAK/boot/lib/localupdate.sh when \$VD/boot has no updater"
else
    fail "R2 launch.sh fixture: BAK updater fallback was not invoked or handoff failed"
fi

check_c_launch_half_refuse() (
    set +eu
    R=$T/c-launch-half; VD=$R/vd
    rm -rf "$R"; mkdir -p "$VD/boot/lib" "$VD/state" "$VD/bin" "$VD/logs" || exit 1
    printf '#!/bin/sh\necho booted > "%s/veradroid-ran"\n' "$R" > "$VD/boot/veradroid.sh" || exit 1
    : > "$VD/boot/lib/common.sh" || exit 1
    printf '#!/bin/sh\nexit 1\n' > "$VD/boot/lib/localupdate.sh" || exit 1
    : > "$VD/state/upgrade.in_progress" || exit 1
    printf '#!/bin/sh\necho fbink > "%s/fbink-ran"\n' "$R" > "$VD/bin/fbink" || exit 1
    chmod 755 "$VD/bin/fbink" || exit 1
    VD=$VD sh "$LAUNCH" home >/dev/null 2>&1
    [ $? -eq 1 ] || exit 1
    [ ! -e "$R/veradroid-ran" ] || exit 1
    [ -f "$R/fbink-ran" ] || exit 1
    [ -f "$VD/state/upgrade.in_progress" ] || exit 1
    exit 0
)
if check_c_launch_half_refuse; then
    ok "R2 launch.sh fixture: INPROG still present after failed recovery -> fbink warning + exit 1, veradroid.sh is never exec'd"
else
    fail "R2 launch.sh fixture: half-applied payload was booted or no warning/exit 1"
fi

check_c_localupdate_recover() (
    set +eu
    R=$T/c-localupdate-recover; VD=$R/vd
    rm -rf "$R"; mkdir -p "$VD/boot/lib" "$VD/state" "$VD/logs" "$R/w" "$R/nm" \
        "$R/ko/plugins/Veradroid-Libra2.koplugin" || exit 1
    cp "$TOP/host/kobo/boot/lib/common.sh" "$VD/boot/lib/common.sh" || exit 1
    sed -e "s#^W=/tmp/veradroid#W=$R/w#" -e "s#^NM_DIR=.*#NM_DIR=$R/nm#" \
        -e "s#^KO_PLUGINS=.*#KO_PLUGINS=$R/ko/plugins#" "$LU" > "$R/localupdate.sh" || exit 1
    chmod 755 "$R/localupdate.sh" || exit 1
    # Half-applied new payload.
    printf '2.0.0-kobo-libra2\n' > "$VD/VERSION" || exit 1
    printf 'new boot\n' > "$VD/boot/veradroid.sh" || exit 1
    printf 'new manifest\n' > "$VD/manifest.json" || exit 1
    printf 'new install\n' > "$VD/install.sh" || exit 1
    printf 'new launch\n' > "$VD/launch.sh" || exit 1
    printf 'new nm entry\n' > "$R/nm/Veradroid-Libra2" || exit 1
    printf 'new ko entry\n' > "$R/ko/plugins/Veradroid-Libra2.koplugin/main.lua" || exit 1
    : > "$VD/state/upgrade.in_progress" || exit 1
    # Intact old backup (payload items + external entry sources).
    mkdir -p "$VD/state/upgrade.bak/boot/lib" "$VD/state/upgrade.bak/bin" \
        "$VD/state/upgrade.bak/nm" "$VD/state/upgrade.bak/koplugin/Veradroid-Libra2.koplugin" || exit 1
    printf '1.0.0-kobo-libra2\n' > "$VD/state/upgrade.bak/VERSION" || exit 1
    printf 'old boot\n' > "$VD/state/upgrade.bak/boot/veradroid.sh" || exit 1
    printf 'old common\n' > "$VD/state/upgrade.bak/boot/lib/common.sh" || exit 1
    printf 'old lib\n' > "$VD/state/upgrade.bak/boot/lib/localupdate.sh" || exit 1
    printf 'old manifest\n' > "$VD/state/upgrade.bak/manifest.json" || exit 1
    printf 'old install\n' > "$VD/state/upgrade.bak/install.sh" || exit 1
    printf 'old launch\n' > "$VD/state/upgrade.bak/launch.sh" || exit 1
    chmod 644 "$VD/state/upgrade.bak/launch.sh" || exit 1
    printf 'old nm entry\n' > "$VD/state/upgrade.bak/nm/Veradroid-Libra2" || exit 1
    printf 'old ko entry\n' > "$VD/state/upgrade.bak/koplugin/Veradroid-Libra2.koplugin/main.lua" || exit 1
    VD=$VD sh "$R/localupdate.sh" recover --quiet >/dev/null 2>&1 || exit 1
    [ "$(cat "$VD/VERSION")" = "1.0.0-kobo-libra2" ] || exit 1
    [ "$(cat "$VD/boot/veradroid.sh")" = "old boot" ] || exit 1
    [ "$(cat "$VD/manifest.json")" = "old manifest" ] || exit 1
    [ "$(cat "$VD/install.sh")" = "old install" ] || exit 1
    [ "$(cat "$R/nm/Veradroid-Libra2")" = "old nm entry" ] || exit 1
    [ "$(cat "$R/ko/plugins/Veradroid-Libra2.koplugin/main.lua")" = "old ko entry" ] || exit 1
    [ ! -e "$R/ko/plugins/Veradroid-Libra2.koplugin.old" ] || exit 1
    [ ! -e "$R/ko/plugins/Veradroid-Libra2.koplugin.new" ] || exit 1
    [ "$(cat "$VD/launch.sh")" = "old launch" ] && [ -x "$VD/launch.sh" ] || exit 1
    [ ! -e "$VD/launch.sh.tmp" ] || exit 1
    [ ! -e "$VD/state/upgrade.in_progress" ] || exit 1
    [ -f "$VD/state/upgrade.bak/VERSION" ] || exit 1
    [ -f "$VD/state/upgrade.bak/boot/veradroid.sh" ] || exit 1
    [ ! -e "$VD/state/update.stage" ] || exit 1
    grep -q 'recovered interrupted upgrade from' "$VD/logs/localupdate.log" || exit 1
    exit 0
)
if check_c_localupdate_recover; then
    ok "R2 localupdate.sh recover fixture: restores VERSION+payload+external NM/KOReader entries from \$BAK, keeps \$BAK intact, clears INPROG and only then removes the stage"
else
    fail "R2 localupdate.sh recover fixture: half-applied upgrade was not rolled back safely, external entries were stale, or \$BAK was lost"
fi

check_c_install_autorecover() (
    set +eu
    R=$T/c-install-recover; VD=$R/vd
    rm -rf "$R"; mkdir -p "$VD/boot/lib" "$VD/state" "$VD/logs" "$R/w" || exit 1
    cp "$TOP/host/kobo/boot/lib/common.sh" "$VD/boot/lib/common.sh" || exit 1
    sed -e "s#^W=/tmp/veradroid#W=$R/w#" -e "s#^NM_DIR=.*#NM_DIR=$R/nm#" \
        -e "s#^KO_PLUGINS=.*#KO_PLUGINS=$R/ko/plugins#" "$LU" > "$R/localupdate.sh" || exit 1
    chmod 755 "$R/localupdate.sh" || exit 1
    printf '2.0.0-kobo-libra2\n' > "$VD/VERSION" || exit 1
    printf 'new boot\n' > "$VD/boot/veradroid.sh" || exit 1
    printf 'new manifest\n' > "$VD/manifest.json" || exit 1
    : > "$VD/state/upgrade.in_progress" || exit 1
    mkdir -p "$VD/state/upgrade.bak/boot" || exit 1
    printf '1.0.0-kobo-libra2\n' > "$VD/state/upgrade.bak/VERSION" || exit 1
    printf 'old boot\n' > "$VD/state/upgrade.bak/boot/veradroid.sh" || exit 1
    printf 'old manifest\n' > "$VD/state/upgrade.bak/manifest.json" || exit 1
    VD=$VD sh "$R/localupdate.sh" install --quiet >/dev/null 2>&1
    [ $? -eq 3 ] || exit 1
    [ "$(cat "$VD/VERSION")" = "1.0.0-kobo-libra2" ] || exit 1
    [ "$(cat "$VD/boot/veradroid.sh")" = "old boot" ] || exit 1
    [ "$(cat "$VD/manifest.json")" = "old manifest" ] || exit 1
    [ ! -e "$VD/state/upgrade.in_progress" ] || exit 1
    [ -f "$VD/state/upgrade.bak/VERSION" ] || exit 1
    grep -q 'recovered interrupted upgrade from' "$VD/logs/localupdate.log" || exit 1
    exit 0
)
if check_c_install_autorecover; then
    ok "R2 localupdate.sh install fixture: a half-applied upgrade is rolled back (BAK kept) before the no-package early exit"
else
    fail "R2 localupdate.sh install fixture: automatic recovery before package selection did not restore \$VD or lost \$BAK"
fi

check_c_recover_missing_boot() (
    set +eu
    for mode in missing incomplete; do
        R=$T/c-recover-boot-$mode; VD=$R/vd
        rm -rf "$R"; mkdir -p "$VD/state/update.stage/boot.old/lib" "$VD/logs" "$R/w" || exit 1
        if [ "$mode" = incomplete ]; then
            # A launcher-only boot/ must also be rejected by boot_complete().
            mkdir -p "$VD/boot" || exit 1
            printf '#!/bin/sh\nexit 0\n' > "$VD/boot/veradroid.sh" || exit 1
        fi
        printf '#!/bin/sh\nexit 0\n' > "$VD/state/update.stage/boot.old/veradroid.sh" || exit 1
        printf 'old common\n' > "$VD/state/update.stage/boot.old/lib/common.sh" || exit 1
        printf 'old lib\n' > "$VD/state/update.stage/boot.old/lib/localupdate.sh" || exit 1
        chmod 755 "$VD/state/update.stage/boot.old/veradroid.sh" || exit 1
        sed -e "s#^W=/tmp/veradroid#W=$R/w#" -e "s#^NM_DIR=.*#NM_DIR=$R/nm#" \
            -e "s#^KO_PLUGINS=.*#KO_PLUGINS=$R/ko/plugins#" "$LU" > "$R/localupdate.sh" || exit 1
        chmod 755 "$R/localupdate.sh" || exit 1
        VD=$VD sh "$R/localupdate.sh" recover --quiet >/dev/null 2>&1 || exit 1
        [ -f "$VD/boot/veradroid.sh" ] || exit 1
        [ -f "$VD/boot/lib/common.sh" ] && [ -f "$VD/boot/lib/localupdate.sh" ] || exit 1
        [ ! -e "$VD/state/update.stage" ] || exit 1
    done
    exit 0
)
if check_c_recover_missing_boot; then
    ok "R2 localupdate.sh recover fixture: missing OR launcher-only boot/ is restored from a complete stage/boot.old before the stage is removed"
else
    fail "R2 localupdate.sh recover fixture: incomplete boot/ could not be restored before STAGE was removed"
fi

check_c_recover_failure() (
    set +eu
    R=$T/c-recover-fail; VD=$R/vd; STAGE=$R/stage; BAK=$R/bak; INPROG=$VD/state/upgrade.in_progress
    rm -rf "$R"; mkdir -p "$VD/boot/lib" "$VD/state" "$BAK/boot" "$STAGE" "$R/w" || exit 1
    printf '1.0.0\n' > "$BAK/VERSION" || exit 1
    printf 'old\n' > "$BAK/boot/veradroid.sh" || exit 1
    printf 'new\n' > "$VD/boot/veradroid.sh" || exit 1
    : > "$INPROG" || exit 1
    payload='boot install.sh launch.sh'; PRESERVE_STAGE=0
    NM_DIR=$R/nm; KO_PLUGINS=$R/ko/plugins
    lg() { echo "$*" >> "$R/log"; }
    vfat_copy_dir() { mkdir -p "$2" && cp -rf "$1/." "$2/"; }
    vfat_copy_item() { if [ -d "$1" ]; then vfat_copy_dir "$1" "$2"; else [ ! -d "$2" ] && cp -f "$1" "$2"; fi; }
    eval "$(awk '/^boot_complete\(\) \{/{f=1} f{print} f&&/^}$/{exit}' "$LU")"
    eval "$(awk '/^restore_external_entries_from_bak\(\) \{/{f=1} f{print} f&&/^}$/{exit}' "$LU")"
    eval "$(awk '/^recover_interrupted\(\) \{/{f=1} f{print} f&&/^}$/{exit}' "$LU")"
    vfat_copy_item() { return 1; }
    recover_interrupted && exit 1
    [ -f "$INPROG" ] || exit 1
    [ -f "$BAK/VERSION" ] && [ -f "$BAK/boot/veradroid.sh" ] || exit 1
    [ "$PRESERVE_STAGE" = 1 ] || exit 1
    exit 0
)
if check_c_recover_failure; then
    ok "R2 recover failure fixture: a failed item restore leaves \$BAK + INPROG intact, sets PRESERVE_STAGE and fails loudly"
else
    fail "R2 recover failure fixture: failed restore wiped/cleared the only backup or returned success"
fi

check_c_recover_no_version() (
    set +eu
    R=$T/c-recover-nover; VD=$R/vd
    rm -rf "$R"; mkdir -p "$VD/boot/lib" "$VD/state" "$VD/logs" "$R/w" || exit 1
    cp "$TOP/host/kobo/boot/lib/common.sh" "$VD/boot/lib/common.sh" || exit 1
    sed -e "s#^W=/tmp/veradroid#W=$R/w#" -e "s#^NM_DIR=.*#NM_DIR=$R/nm#" \
        -e "s#^KO_PLUGINS=.*#KO_PLUGINS=$R/ko/plugins#" "$LU" > "$R/localupdate.sh" || exit 1
    chmod 755 "$R/localupdate.sh" || exit 1
    printf '2.0.0-kobo-libra2\n' > "$VD/VERSION" || exit 1
    printf 'new boot\n' > "$VD/boot/veradroid.sh" || exit 1
    printf 'new manifest\n' > "$VD/manifest.json" || exit 1
    : > "$VD/state/upgrade.in_progress" || exit 1
    mkdir -p "$VD/state/upgrade.bak/boot/lib" || exit 1
    printf 'old boot\n' > "$VD/state/upgrade.bak/boot/veradroid.sh" || exit 1
    printf 'old common\n' > "$VD/state/upgrade.bak/boot/lib/common.sh" || exit 1
    printf 'old updater\n' > "$VD/state/upgrade.bak/boot/lib/localupdate.sh" || exit 1
    VD=$VD sh "$R/localupdate.sh" recover --quiet >/dev/null 2>&1 || exit 1
    [ ! -e "$VD/VERSION" ] || exit 1
    [ "$(cat "$VD/boot/veradroid.sh")" = "old boot" ] || exit 1
    [ ! -e "$VD/state/upgrade.in_progress" ] || exit 1
    [ -f "$VD/state/upgrade.bak/boot/veradroid.sh" ] || exit 1
    exit 0
)
if check_c_recover_no_version; then
    ok "R2 localupdate.sh recover fixture: BAK/boot/veradroid.sh (no BAK/VERSION) is usable; VERSION is removed like rollback()"
else
    fail "R2 localupdate.sh recover fixture: missing BAK/VERSION was rejected or left a stale \$VD/VERSION"
fi

check_c_recover_running_refuse() (
    set +eu
    R=$T/c-recover-running; VD=$R/vd
    rm -rf "$R"; mkdir -p "$VD/boot/lib" "$VD/state" "$VD/logs" "$R/w" || exit 1
    cp "$TOP/host/kobo/boot/lib/common.sh" "$VD/boot/lib/common.sh" || exit 1
    sed -e "s#^W=/tmp/veradroid#W=$R/w#" -e "s#^NM_DIR=.*#NM_DIR=$R/nm#" \
        -e "s#^KO_PLUGINS=.*#KO_PLUGINS=$R/ko/plugins#" "$LU" > "$R/localupdate.sh" || exit 1
    chmod 755 "$R/localupdate.sh" || exit 1
    printf '2.0.0-kobo-libra2\n' > "$VD/VERSION" || exit 1
    printf 'new boot\n' > "$VD/boot/veradroid.sh" || exit 1
    : > "$VD/state/upgrade.in_progress" || exit 1
    mkdir -p "$VD/state/upgrade.bak/boot" || exit 1
    printf '1.0.0-kobo-libra2\n' > "$VD/state/upgrade.bak/VERSION" || exit 1
    printf 'old boot\n' > "$VD/state/upgrade.bak/boot/veradroid.sh" || exit 1
    sleep 300 & live=$!
    trap '[ -n "${live:-}" ] && kill "$live" 2>/dev/null || true' EXIT
    echo "$live" > "$R/w/pid" || exit 1
    VD=$VD sh "$R/localupdate.sh" recover --quiet >/dev/null 2>&1
    [ $? -eq 1 ] || exit 1
    [ "$(cat "$VD/VERSION")" = "2.0.0-kobo-libra2" ] && [ -f "$VD/state/upgrade.in_progress" ] || exit 1
    VD=$VD sh "$R/localupdate.sh" install --quiet >/dev/null 2>&1
    [ $? -eq 1 ] || exit 1
    [ "$(cat "$VD/VERSION")" = "2.0.0-kobo-libra2" ] && [ -f "$VD/state/upgrade.in_progress" ] || exit 1
    exit 0
)
if check_c_recover_running_refuse; then
    ok "R2 localupdate.sh fixture: recover AND install both refuse to touch \$VD while the Android pid is alive"
else
    fail "R2 localupdate.sh fixture: recovery ran underneath a live Android pid or install did not refuse first"
fi

# -- R3 static: early-exit cleanup trap + explicit failure-path unmounts.
c_ho0=$(grep -n '^BOOT_HANDED_OFF=0$' "$VER" | head -1 | cut -d: -f1)
c_ho1=$(grep -n '^BOOT_HANDED_OFF=1$' "$VER" | head -1 | cut -d: -f1)
c_ds=$(grep -n '^display_start ||' "$VER" | head -1 | cut -d: -f1)
c_kmod_line=$(grep -F 'kmod_load     || {' "$VER" | head -1)
c_root_line=$(grep -F 'no Android rootfs at' "$VER" | head -1)
c_fw_line=$(grep -F 'framework_stop || { t "cannot pause kobo ui";' "$VER" | head -1)
c_cleanup_fn=$(awk '/^veradroid_early_cleanup\(\) \{/{f=1} f{print} f&&/^}$/{exit}' "$VER")
c_r3=1
[ -n "$c_ho0" ] && [ -n "$c_ho1" ] && [ -n "$c_ds" ] || c_r3=0
[ -n "$c_ho0" ] && [ "$c_ho0" -lt "$c_ho1" ] 2>/dev/null || c_r3=0
[ -n "$c_ho1" ] && [ "$c_ho1" -lt "$c_ds" ] 2>/dev/null || c_r3=0
grep -qF "trap 'veradroid_early_cleanup' 0" "$VER" || c_r3=0
printf '%s\n' "$c_cleanup_fn" | grep -qF 'storage_umount 2>/dev/null || true' || c_r3=0
printf '%s\n' "$c_cleanup_fn" | grep -qF 'if [ "$BOOT_HANDED_OFF" = 0 ]; then' || c_r3=0
printf '%s\n' "$c_cleanup_fn" | grep -qF 'rm -f "$W/instance"' || c_r3=0
case "$c_kmod_line" in *storage_umount*) ;; *) c_r3=0 ;; esac
case "$c_root_line" in *storage_umount*) ;; *) c_r3=0 ;; esac
case "$c_fw_line" in *storage_umount*) ;; *) c_r3=0 ;; esac
grep -qF '> "$W/instance"' "$VER" || c_r3=0
if [ "$c_r3" = 1 ]; then
    ok "R3 veradroid.sh: BOOT_HANDED_OFF flips just before display_start; EXIT trap unmounts \$SYS/clears own \$W/instance while pre-handoff, plus explicit unmounts on kmod/rootfs/framework_stop failures"
else
    fail "R3 veradroid.sh: early-exit storage_umount trap, instance marker or explicit failure-path unmounts missing/misordered"
fi
c_inst_line=$(grep -n '^printf .* > "\$W/instance"' "$VER" | head -1 | cut -d: -f1)
c_inst_count=$(grep -cF '> "$W/instance"' "$VER" || true)
c_vd_line=$(grep -nF 'echo "$VD" > "$W/vd"' "$VER" | head -1 | cut -d: -f1)
c_stop_inst=$(awk '/^stop_clear_instance\(\) \{/{f=1} f{print} f&&/^}$/{exit}' "$TOP/host/kobo/boot/stop.sh")
if [ -n "$c_inst_line" ] && [ -n "$c_vd_line" ] && [ "$c_inst_count" = 1 ] &&
    [ "$c_inst_line" -eq "$((c_vd_line - 1))" ] &&
    printf '%s\n' "$c_stop_inst" | grep -qF '[ -z "$STALE" ]' &&
    printf '%s\n' "$c_stop_inst" | grep -qF 'rm -f "$W/instance"' &&
    grep -qx 'stop_clear_instance' "$TOP/host/kobo/boot/stop.sh"; then
    ok "R6 veradroid.sh writes \$W/instance exactly once, next to \$W/vd (after stop.sh --stale); stop.sh clears it only for its own non-stale instance"
else
    fail "R6 \$W/instance marker is written too early/duplicated or stop.sh can clear another/live instance"
fi

# -- R4/M17 static: corrupt-image guard, trap cleanup, free-space exit 22,
#    e2fsck-before-rw-mount, failed-tarball rename and old-rootfs continuation.
c_m17_block=$(awk '/if ! storage_mount 2>\/dev\/null; then/{f=1} f{print} f&&/^        fi$/{exit}' "$VER")
c_up_branch=$(awk '/if \[ "\$init_mode" = upgrade \]; then/{f=1} f{print} f&&/^            else$/{exit}' "$VER")
c_fresh_branch=$(awk '/if \[ "\$init_mode" = upgrade \]; then/{u=1} u&&/^            else$/{f=1} f{print} f&&/^            fi$/{exit}' "$VER")
c_up_unmount=0
if awk '/need_init=1/{n=NR} /^[[:space:]]*storage_umount 2>\/dev\/null \|\| true$/{if (n && NR==n+2) found=1} END{exit !found}' "$VER"; then
    c_up_unmount=1
fi
c_r4=1
printf '%s\n' "$c_m17_block" | grep -qF 'storage_mount failed while checking rootfs.tar.gz; refusing unverified rootfs upgrade' || c_r4=0
printf '%s\n' "$c_m17_block" | grep -qF 'splash' || c_r4=0
printf '%s\n' "$c_m17_block" | grep -qF 'sleep 5' || c_r4=0
printf '%s\n' "$c_m17_block" | grep -qF 'exit 1' || c_r4=0
if grep -qF 'storage_mount 2>/dev/null || true' "$VER"; then c_r4=0; fi
[ "$c_up_unmount" = 1 ] || c_r4=0
c_rc23=$(awk '/if \[ "\$init_rc" = 23 \]; then/{f=1} f{print} f&&/^                fi$/{exit}' "$VER")
c_rc23_line=$(grep -n 'if \[ "\$init_rc" = 23 \]; then' "$VER" | head -1 | cut -d: -f1)
c_rename_line=$(grep -n 'rootfs.tar.gz.failed' "$VER" | head -1 | cut -d: -f1)
printf '%s\n' "$c_rc23" | grep -qF 'VeraDroid：rootfs 升级中断，请重启重试（代码 23）' || c_r4=0
printf '%s\n' "$c_rc23" | grep -qF 'sleep 6' || c_r4=0
printf '%s\n' "$c_rc23" | grep -qF 'framework_start' || c_r4=0
printf '%s\n' "$c_rc23" | grep -qF 'exit 1' || c_r4=0
[ -n "$c_rc23_line" ] && [ -n "$c_rename_line" ] && [ "$c_rc23_line" -lt "$c_rename_line" ] 2>/dev/null || c_r4=0
printf '%s\n' "$c_up_branch" | grep -qF 'mv -f "$VD/rootfs.tar.gz" "$VD/rootfs.tar.gz.failed" 2>/dev/null || true' || c_r4=0
printf '%s\n' "$c_up_branch" | grep -qF '镜像剩余空间不足，已保留原系统继续启动' || c_r4=0
printf '%s\n' "$c_up_branch" | grep -qF 'rootfs 升级失败（代码 $init_rc），已保留原系统继续启动' || c_r4=0
printf '%s\n' "$c_up_branch" | grep -qF 'sleep 4' || c_r4=0
printf '%s\n' "$c_fresh_branch" | grep -qF 'framework_start' || c_r4=0
printf '%s\n' "$c_fresh_branch" | grep -qF 'exit 1' || c_r4=0
# init-sysimg.sh: trap order, free-space check, FRESH_IMG=0 e2fsck and post-swap 23.
i_trap=$(grep -n '^trap .rc=\$?; rm -rf "\$MP/rootfs.new"' "$IS" | head -1 | cut -d: -f1)
i_free=$(grep -n 'df -kP "\$MP"' "$IS" | head -1 | cut -d: -f1)
i_min=$(grep -n 'ROOTFS_MIN_FREE_MB:-220' "$IS" | head -1 | cut -d: -f1)
i_e22=$(grep -n '^                exit 22$' "$IS" | head -1 | cut -d: -f1)
i_tar=$(grep -n '^tar -xzf "\$ROOTFS_TAR"' "$IS" | head -1 | cut -d: -f1)
i_fsck=$(grep -n '"\$VD/bin/e2fsck" -p "\$IMG"' "$IS" | head -1 | cut -d: -f1)
i_mount=$(grep -n '^mount -t ext4 -o loop,rw,noatime' "$IS" | head -1 | cut -d: -f1)
i_swapped=$(grep -n '^ROOTFS_SWAPPED=0$' "$IS" | head -1 | cut -d: -f1)
[ -n "$i_trap" ] && [ -n "$i_swapped" ] && [ "$i_swapped" -lt "$i_trap" ] 2>/dev/null || c_r4=0
grep -qF 'rm -rf "$MP/rootfs.new" 2>/dev/null || true; sync; umount' "$IS" || c_r4=0
grep -qF 'if [ "$rc" -ne 0 ] && [ "$ROOTFS_SWAPPED" = 1 ]; then exit 23; fi' "$IS" || c_r4=0
grep -qF 'ROOTFS_SWAPPED=1' "$IS" || c_r4=0
grep -qF 'if [ "$FRESH_IMG" = 0 ] && [ -x "$VD/bin/e2fsck" ]; then' "$IS" || c_r4=0
grep -qF 'int($4 / 1024)' "$IS" || c_r4=0
[ -n "$i_free" ] && [ -n "$i_min" ] && [ -n "$i_e22" ] && [ -n "$i_tar" ] || c_r4=0
[ -n "$i_free" ] && [ "$i_free" -lt "$i_tar" ] 2>/dev/null || c_r4=0
[ -n "$i_e22" ] && [ "$i_e22" -lt "$i_tar" ] 2>/dev/null || c_r4=0
[ -n "$i_fsck" ] && [ -n "$i_mount" ] && [ "$i_fsck" -lt "$i_mount" ] 2>/dev/null || c_r4=0
grep -qF 'if [ "$fsck_rc" -ge 4 ]' "$IS" || c_r4=0
if [ "$c_r4" = 1 ]; then
    ok "R4/M17: storage_mount failure refuses upgrade; rc=23 keeps the tarball + exits 1 while pre-swap failures rename .failed and boot the old rootfs; init-sysimg e2fsck runs whenever FRESH_IMG=0, uses df -kP, cleans rootfs.new and exits 23 after a swap"
else
    fail "R4/M17: corrupt-image guard, rc=23 pre/post-swap split, rootfs.new trap, free-space exit 22, df -kP or FRESH_IMG=0 e2fsck ordering is missing"
fi

check_c_init_sysimg() (
    set +eu
    # safe_path_no_symlink() rejects a symlinked /tmp or /var (macOS); resolve $T first.
    R=$(CDPATH= cd -- "$T" && pwd -P)/c-init; VD=$R/vd; MP=$VD/sys
    rm -rf "$R"
    mkdir -p "$VD/bin" "$VD/boot/lib" "$R/rootfs/system/bin" "$MP/rootfs" "$VD/logs" || exit 1
    cp "$TOP/host/kobo/boot/lib/common.sh" "$VD/boot/lib/common.sh" || exit 1
    printf '#!/bin/sh\nexit 0\n' > "$VD/bin/mke2fs" || exit 1
    cat > "$VD/bin/e2fsck" <<EOF
#!/bin/sh
echo fsck >> "$R/order"
exit "\${FAKE_FSCK_RC:-0}"
EOF
    chmod 755 "$VD/bin/mke2fs" "$VD/bin/e2fsck" || exit 1
    : > "$VD/veradroid-sys.img" || exit 1
    printf 'old-init\n' > "$MP/rootfs/init" || exit 1
    printf 'new-init\n' > "$R/rootfs/init" || exit 1
    printf 'new-prop\n' > "$R/rootfs/system/build.prop" || exit 1
    printf '#!/bin/sh\n' > "$R/rootfs/system/bin/sh" || exit 1
    ( cd "$R/rootfs" && tar -czf "$R/rootfs.tar.gz" . ) || exit 1
    cat > "$R/run.sh" <<EOF
#!/bin/sh
R=$R
export R
mount() { echo mount >> "\$R/order"; return 0; }
umount() { return 0; }
df() {
    if [ "\${1:-}" = "-kP" ]; then
        printf 'Filesystem 1024-blocks Used Available Capacity Mounted on\n/dev/loop0 300000 100000 %s 34%% %s\n' "\$(( \${FAKE_FREE:-300} * 1024 ))" "\$2"
    else
        printf 'Filesystem Size Used Avail Use%% Mounted on\n/dev/loop0 300M 100M 200M 34%% %s\n' "\$1"
    fi
}
. "$IS" "\$@"
EOF
    : > "$R/order"
    FAKE_FREE=200 FAKE_FSCK_RC=0 VD=$VD sh "$R/run.sh" --upgrade-rootfs "$R/rootfs.tar.gz" >"$R/out-low" 2>&1
    [ $? -eq 22 ] || exit 1
    [ "$(cat "$MP/rootfs/init")" = "old-init" ] || exit 1
    [ ! -e "$MP/rootfs.new" ] && [ ! -e "$MP/rootfs.old" ] || exit 1
    grep -q 'insufficient space' "$R/out-low" || exit 1
    [ "$(cat "$R/order")" = "$(printf 'fsck\nmount')" ] || exit 1
    : > "$R/order"
    FAKE_FREE=300 FAKE_FSCK_RC=4 VD=$VD sh "$R/run.sh" --upgrade-rootfs "$R/rootfs.tar.gz" >"$R/out-fsck" 2>&1
    [ $? -ne 0 ] || exit 1
    [ "$(cat "$R/order")" = "fsck" ] || exit 1
    grep -q 'refusing to rw-mount' "$R/out-fsck" || exit 1
    [ "$(cat "$MP/rootfs/init")" = "old-init" ] || exit 1
    : > "$R/order"
    FAKE_FREE=300 FAKE_FSCK_RC=1 VD=$VD sh "$R/run.sh" --upgrade-rootfs "$R/rootfs.tar.gz" >"$R/out-ok" 2>&1
    [ $? -eq 0 ] || exit 1
    [ "$(cat "$MP/rootfs/init")" = "new-init" ] || exit 1
    [ ! -e "$MP/rootfs.new" ] || exit 1
    [ "$(cat "$R/order")" = "$(printf 'fsck\nmount')" ] || exit 1
    # Non-upgrade mode against an existing image also preserves /data and must fsck.
    : > "$R/order"
    FAKE_FREE=300 FAKE_FSCK_RC=0 VD=$VD sh "$R/run.sh" "$R/rootfs.tar.gz" 2048 >"$R/out-existing" 2>&1
    [ $? -eq 0 ] || exit 1
    [ "$(cat "$R/order")" = "$(printf 'fsck\nmount')" ] || exit 1
    # Post-swap failure (model is a directory): explicit rootfs is in place but the
    # script must report exit 23, not a generic 1/3.
    printf 'old-init\n' > "$MP/rootfs/init" || exit 1
    rm -f "$MP/model"; mkdir -p "$MP/model" || exit 1
    : > "$R/order"
    FAKE_FREE=300 FAKE_FSCK_RC=0 VD=$VD sh "$R/run.sh" --upgrade-rootfs "$R/rootfs.tar.gz" >"$R/out-swapped" 2>&1
    [ $? -eq 23 ] || exit 1
    [ "$(cat "$MP/rootfs/init")" = "new-init" ] || exit 1
    [ ! -e "$MP/rootfs.new" ] || exit 1
    [ "$(cat "$R/order")" = "$(printf 'fsck\nmount')" ] || exit 1
    # Power-cut/post-swap failure BEFORE the final sha write: rootfs.sha256 must
    # still say "pending" so the legacy empty-hash branch can never skip it.
    printf 'old-init\n' > "$MP/rootfs/init" || exit 1
    rm -rf "$MP/model" "$MP/data" || exit 1
    printf 'not-a-dir\n' > "$MP/data" || exit 1
    : > "$R/order"
    FAKE_FREE=300 FAKE_FSCK_RC=0 VD=$VD sh "$R/run.sh" --upgrade-rootfs "$R/rootfs.tar.gz" >"$R/out-pending" 2>&1
    [ $? -eq 23 ] || exit 1
    [ "$(cat "$MP/rootfs.sha256")" = "pending" ] || exit 1
    [ "$(cat "$MP/rootfs/init")" = "new-init" ] || exit 1
    rm -rf "$MP/data"
    exit 0
)
if check_c_init_sysimg; then
    ok "R4 init-sysimg.sh fixture: low space exits 22 without touching rootfs; e2fsck rc>=4 refuses the rw mount; rc=1/0 proceeds; existing-image non-upgrade mode also fsck's; post-swap failure exits 23 and leaves rootfs.sha256=pending before the final hash"
else
    fail "R4 init-sysimg.sh fixture: free-space gate, FRESH_IMG=0 e2fsck guard, df -kP or post-swap exit 23 misbehaves"
fi

c_fail_block=$(awk '/^        if \[ "\$init_rc" != 0 \]; then/{f=1} f{print} f&&/^        fi$/{exit}' "$VER")
check_c_veradroid_fail() (
    set +eu
    R=$T/c-vd-fail; VD=$R/vd
    rm -rf "$R"; mkdir -p "$VD" || exit 1
    c_run() {
        : > "$R/log"
        (
            init_mode=upgrade; init_rc=$1; VD=$VD
            t() { :; }
            splash() { echo "splash:$1" >> "$R/log"; }
            sleep() { :; }
            framework_start() { echo fw >> "$R/log"; }
            eval "$c_fail_block"
        )
        echo $? > "$R/rc"
    }
    printf 'tar\n' > "$VD/rootfs.tar.gz"
    c_run 23
    [ "$(cat "$R/rc")" = 1 ] || exit 1
    [ -f "$VD/rootfs.tar.gz" ] || exit 1
    [ ! -e "$VD/rootfs.tar.gz.failed" ] || exit 1
    grep -q '代码 23' "$R/log" && grep -q '^fw$' "$R/log" || exit 1
    printf 'tar\n' > "$VD/rootfs.tar.gz"
    c_run 22
    [ "$(cat "$R/rc")" = 0 ] || exit 1
    [ ! -e "$VD/rootfs.tar.gz" ] || exit 1
    [ -f "$VD/rootfs.tar.gz.failed" ] || exit 1
    grep -q '镜像剩余空间不足' "$R/log" || exit 1
    if grep -q '^fw$' "$R/log"; then exit 1; fi
    exit 0
)
if check_c_veradroid_fail; then
    ok "R4 veradroid.sh fixture: rc=23 keeps rootfs.tar.gz, splashes retry + framework_start + exit 1; rc=22 renames .failed and continues without restarting the UI"
else
    fail "R4 veradroid.sh fixture: rc=23/22 failure handling is wrong"
fi

# -- R5 static: e2fsck before the read-only probe; probe_ok/legacy_ok gating.
i_fsck_ins=$(grep -n '"\$VD/bin/e2fsck" -p "\$IMG"' "$INS" | head -1 | cut -d: -f1)
i_mount_ins=$(grep -n 'mount -t ext4 -o loop,ro' "$INS" | head -1 | cut -d: -f1)
i_probe=$(grep -n 'probe_ok=1' "$INS" | head -1 | cut -d: -f1)
i_legacy=$(grep -n 'legacy_ok=1' "$INS" | head -1 | cut -d: -f1)
i_probe_fail=$(awk '/if \[ "\$probe_ok" = 0 \]; then/{f=1} f{print} f&&/^        elif /{exit}' "$INS")
i_up_branch=$(awk '/elif \[ -n "\$want_sha" \] && \[ -n "\$have_sha" \] && \[ "\$want_sha" != "\$have_sha" \]; then/{f=1} f{print} f&&/^        elif \{/{exit}' "$INS")
c_r5=1
[ -n "$i_fsck_ins" ] && [ -n "$i_mount_ins" ] && [ "$i_fsck_ins" -lt "$i_mount_ins" ] 2>/dev/null || c_r5=0
[ -n "$i_probe" ] && [ -n "$i_legacy" ] && [ "$i_probe" -lt "$i_legacy" ] 2>/dev/null || c_r5=0
printf '%s\n' "$i_probe_fail" | grep -qF 'could not probe' || c_r5=0
if printf '%s\n' "$i_probe_fail" | grep -qF 'rm -f "$VD/rootfs.tar.gz"'; then c_r5=0; fi
printf '%s\n' "$i_up_branch" | grep -qF 'if sh "$VD/boot/init-sysimg.sh" --upgrade-rootfs "$VD/rootfs.tar.gz"; then' || c_r5=0
printf '%s\n' "$i_up_branch" | grep -qF 'rm -f "$VD/rootfs.tar.gz"' || c_r5=0
grep -qF '[ -z "$have_sha" ] && [ "$legacy_ok" = 1 ]' "$INS" || c_r5=0
if [ "$c_r5" = 1 ]; then
    ok "R5 install.sh: e2fsck -p runs before the ro probe; probe failure keeps rootfs.tar.gz; upgrade success is the only delete in the changed branch and legacy delete needs legacy_ok"
else
    fail "R5 install.sh: probe/legacy tracking, e2fsck ordering or rootfs.tar.gz retention is wrong"
fi

check_c_install_rootfs() (
    set +eu
    if ! command -v sha256sum >/dev/null 2>&1; then
        exit 0
    fi
    R=$T/c-install; VD=$R/vd
    rm -rf "$R"
    mkdir -p "$VD/boot/lib" "$VD/bin" "$VD/sys/rootfs" "$R/bin" "$R/w" || exit 1
    mkdir -p "$VD/kmod/$(uname -r)" || exit 1
    : > "$VD/kmod/$(uname -r)/binder_linux.ko" || exit 1
    cp "$TOP/host/kobo/boot/lib/common.sh" "$VD/boot/lib/common.sh" || exit 1
    sed "s#/tmp/veradroid#$R/w#g" "$INS" > "$VD/install.sh" || exit 1
    chmod 755 "$VD/install.sh" || exit 1
    : > "$VD/veradroid-sys.img" || exit 1
    : > "$VD/sys/rootfs/init" || exit 1
    cat > "$VD/bin/e2fsck" <<EOF
#!/bin/sh
echo fsck >> "$R/fsck-called"
exit "\${FAKE_FSCK_RC:-0}"
EOF
    cat > "$VD/boot/init-sysimg.sh" <<EOF
#!/bin/sh
echo upgrade >> "$R/upgrade-called"
exit "\${FAKE_UPGRADE_RC:-0}"
EOF
    cat > "$R/bin/mount" <<EOF
#!/bin/sh
echo mount >> "$R/mount-called"
exit "\${FAKE_MOUNT_RC:-0}"
EOF
    cat > "$R/bin/umount" <<'EOF'
#!/bin/sh
exit 0
EOF
    chmod 755 "$VD/bin/e2fsck" "$VD/boot/init-sysimg.sh" "$R/bin/mount" "$R/bin/umount" || exit 1
    c_run() {
        PATH="$R/bin:$PATH" FAKE_FSCK_RC="${1:-0}" FAKE_MOUNT_RC="${2:-0}" \
            FAKE_UPGRADE_RC="${3:-0}" MOUNTS_FILE="${4:-}" \
            sh "$VD/install.sh" >"$R/out" 2>&1
    }
    c_reset() {
        : > "$R/fsck-called"; : > "$R/mount-called"; : > "$R/upgrade-called"
        printf 'tar payload\n' > "$VD/rootfs.tar.gz"
        printf 'deadbeef\n' > "$VD/sys/rootfs.sha256"
        mkdir -p "$VD/sys/rootfs"; : > "$VD/sys/rootfs/init"
    }
    # 0. $VD/sys still mounted: refuse fsck+probe and keep the tarball.
    mount_vd=$(CDPATH= cd -- "$VD" && pwd)
    printf '/dev/loop0 %s/sys ext4 rw 0 0\n' "$mount_vd" > "$R/mounts"
    c_reset; c_run 0 0 0 "$R/mounts"; [ $? -eq 0 ] || exit 1
    [ -f "$VD/rootfs.tar.gz" ] || exit 1
    [ ! -s "$R/fsck-called" ] && [ ! -s "$R/mount-called" ] || exit 1
    grep -q 'still mounted' "$R/out" || exit 1
    rm -f "$R/mounts"
    # 1. probe failure: keep the tarball, still run e2fsck first.
    c_reset; c_run 0 1 0; [ $? -eq 0 ] || exit 1
    [ -f "$VD/rootfs.tar.gz" ] || exit 1
    [ -s "$R/fsck-called" ] && [ -s "$R/mount-called" ] || exit 1
    grep -q 'could not probe' "$R/out" || exit 1
    # 2. e2fsck rc>=4: skip the mount entirely and keep the tarball.
    c_reset; c_run 4 0 0; [ $? -eq 0 ] || exit 1
    [ -f "$VD/rootfs.tar.gz" ] || exit 1
    [ -s "$R/fsck-called" ] || exit 1
    [ ! -s "$R/mount-called" ] || exit 1
    grep -q 'e2fsck -p failed' "$R/out" || exit 1
    # 3. changed rootfs + failed upgrade: keep the tarball.
    c_reset; c_run 0 0 1; [ $? -eq 0 ] || exit 1
    [ -f "$VD/rootfs.tar.gz" ] || exit 1
    [ -s "$R/upgrade-called" ] || exit 1
    grep -q 'rootfs upgrade failed' "$R/out" || exit 1
    # 4. changed rootfs + successful upgrade (e2fsck rc=1 accepted): delete tarball.
    c_reset; c_run 1 0 0; [ $? -eq 0 ] || exit 1
    [ ! -e "$VD/rootfs.tar.gz" ] || exit 1
    [ -s "$R/upgrade-called" ] || exit 1
    # 5. unchanged SHA: delete the tarball.
    c_reset
    c_sha=$(sha256sum "$VD/rootfs.tar.gz" | awk '{print $1}')
    printf '%s\n' "$c_sha" > "$VD/sys/rootfs.sha256"
    c_run 0 0 0; [ $? -eq 0 ] || exit 1
    [ ! -e "$VD/rootfs.tar.gz" ] || exit 1
    # 6. legacy image (no hash, rootfs/init present): delete the tarball.
    c_reset; rm -f "$VD/sys/rootfs.sha256"
    c_run 0 0 0; [ $? -eq 0 ] || exit 1
    [ ! -e "$VD/rootfs.tar.gz" ] || exit 1
    # 7. probe OK but inconclusive: keep the tarball.
    c_reset; rm -f "$VD/sys/rootfs.sha256"; rm -rf "$VD/sys/rootfs"
    c_run 0 0 0; [ $? -eq 0 ] || exit 1
    [ -f "$VD/rootfs.tar.gz" ] || exit 1
    grep -q 'inconclusive' "$R/out" || exit 1
    exit 0
)
if ! command -v sha256sum >/dev/null 2>&1; then
    skip "R5 install.sh fixture skipped (sha256sum not available)"
elif check_c_install_rootfs; then
    ok "R5 install.sh fixture: mounted \$VD/sys skips fsck+probe; probe failure / e2fsck rc>=4 / failed upgrade all keep rootfs.tar.gz; success and verified-unchanged/legacy delete it"
else
    fail "R5 install.sh fixture: rootfs.tar.gz was deleted without a verified probe/upgrade or kept when it should be removed"
fi

# -- R6 static: instance-aware stop decisions, restarting marker, framework restore, shared-$W guard.
c_r6=1
grep -q '^other_instance_running() {' "$UNIN" || c_r6=0
grep -q '^this_instance_running() {' "$UNIN" || c_r6=0
grep -q '^uninst_fw_restore() {' "$UNIN" || c_r6=0
grep -qF 'if this_instance_running; then' "$UNIN" || c_r6=0
grep -qF "trap '' HUP" "$UNIN" || c_r6=0
grep -qF 'touch "$W/restarting" 2>/dev/null || true' "$UNIN" || c_r6=0
grep -qF 'rm -f "$W/restarting" 2>/dev/null || true' "$UNIN" || c_r6=0
grep -qF 'NEED_FW_RESTORE=1' "$UNIN" || c_r6=0
grep -qF 'cp -f "$VD/bin/$_fb" "$FW_STAGE/bin/$_fb"' "$UNIN" || c_r6=0
c_rmvd=$(grep -nF 'rm -rf "$VD" || {' "$UNIN" | head -1 | cut -d: -f1)
c_fwcall=$(grep -n '^    uninst_fw_restore$' "$UNIN" | head -1 | cut -d: -f1)
c_rmw=$(grep -nF '[ "$CLEAN_W" = 1 ] && rm -rf "$W"' "$UNIN" | tail -1 | cut -d: -f1)
[ -n "$c_rmvd" ] && [ -n "$c_fwcall" ] && [ -n "$c_rmw" ] || c_r6=0
[ -n "$c_rmvd" ] && [ "$c_rmvd" -lt "$c_fwcall" ] 2>/dev/null || c_r6=0
[ -n "$c_fwcall" ] && [ "$c_fwcall" -lt "$c_rmw" ] 2>/dev/null || c_r6=0
# The final $W removal must still be inside the shared-$W guard.
c_tail=$(awk '/^if other_instance_running; then$/{n++} n==1{f=1} f{print}' "$UNIN")
printf '%s\n' "$c_tail" | grep -qF 'rm -rf "$W"' || c_r6=0
printf '%s\n' "$c_tail" | grep -qF 'CLEAN_W=0' || c_r6=0
if [ "$c_r6" = 1 ]; then
    ok "R6 uninstall.sh: HUP ignored, restarting marker holds stop.sh during delete, framework restore runs after \$VD deletion and before \$W removal; instance/shared-\$W guards present"
else
    fail "R6 uninstall.sh: HUP/restarting/pre-staged framework restore ordering or shared-\$W guard is missing"
fi

check_c_stop_instance() (
    set +eu
    R=$T/c-stop-instance; W=$R/w; VD=$R/adds/Veradroid-Libra2
    rm -rf "$R"; mkdir -p "$W" || exit 1
    eval "$(awk '/^stop_clear_instance\(\) \{/{f=1} f{print} f&&/^}$/{exit}' "$STOP")"
    printf 'other-instance\n' > "$W/instance"
    STALE=1; stop_clear_instance; [ -f "$W/instance" ] || exit 1
    printf '%s\n' "$VD" > "$W/instance"
    STALE=1; stop_clear_instance; [ -f "$W/instance" ] || exit 1
    printf 'other-instance\n' > "$W/instance"
    STALE=; stop_clear_instance; [ -f "$W/instance" ] || exit 1
    printf '%s\n' "$VD" > "$W/instance"
    STALE=; stop_clear_instance; [ ! -e "$W/instance" ] || exit 1
    rm -f "$W/instance"
    stop_clear_instance || exit 1
    exit 0
)
if check_c_stop_instance; then
    ok "R6 stop.sh fixture: --stale never clears \$W/instance; a live instance clears only its own marker (never another instance's)"
else
    fail "R6 stop.sh fixture: --stale or a foreign instance can clear \$W/instance"
fi

check_c_uninstall_running() (
    set +eu
    R=$T/c-uninstall-running; VD=$R/adds/Veradroid-Libra2
    rm -rf "$R"; mkdir -p "$VD/boot" "$R/w" "$R/nm" || exit 1
    printf '#!/bin/sh\n' > "$VD/boot/veradroid.sh" || exit 1
    cat > "$VD/boot/stop.sh" <<EOF
#!/bin/sh
[ -f "$R/w/restarting" ] && echo seen > "$R/restarting-seen"
echo called > "$R/stop-called"
rm -f "$R/w/pid" "$R/w/instance"
exit 0
EOF
    chmod 755 "$VD/boot/stop.sh" || exit 1
    printf 'menu_item:main:Veradroid-Libra2 卸载:cmd_output:9000:/bin/sh x\n' > "$R/nm/Veradroid-Libra2" || exit 1
    sleep 300 & live=$!
    trap '[ -n "${live:-}" ] && kill "$live" 2>/dev/null || true' EXIT
    echo "$live" > "$R/w/pid" || exit 1
    printf '%s\n' "$VD" > "$R/w/instance" || exit 1
    : > "$R/mounts" || exit 1
    UNINSTALL_NO_STAGE=1 VD=$VD W=$R/w NM_FILE=$R/nm/Veradroid-Libra2 \
        KO_PLUGIN_DIR=$R/ko/Veradroid-Libra2.koplugin README_FILE=$R/README-INSTALL.txt \
        CONFIRM_FILE=$R/confirm MOUNTS_FILE=$R/mounts \
        sh "$UNIN" --yes >"$R/out" 2>&1
    [ $? -eq 0 ] || exit 1
    [ -f "$R/stop-called" ] || exit 1
    [ "$(cat "$R/restarting-seen" 2>/dev/null)" = "seen" ] || exit 1
    [ ! -e "$R/w/restarting" ] || exit 1
    [ ! -e "$VD" ] || exit 1
    [ ! -e "$R/w" ] || exit 1
    exit 0
)
if check_c_uninstall_running; then
    ok "R6 uninstall.sh fixture (this instance running): \$W/restarting is held during stop.sh and removed after, then the owned install and \$W are deleted"
else
    fail "R6 uninstall.sh fixture: restarting marker was not held during stop.sh or deletion cleanup failed"
fi

check_c_uninstall_fw_restore() (
    set +eu
    R=$T/c-uninstall-fw; VD=$R/adds/Veradroid-Libra2
    rm -rf "$R"; mkdir -p "$VD/boot/lib" "$VD/bin" "$R/w" "$R/nm" || exit 1
    printf '#!/bin/sh\n' > "$VD/boot/veradroid.sh" || exit 1
    cp "$TOP/host/kobo/boot/lib/common.sh" "$VD/boot/lib/common.sh" || exit 1
    : > "$VD/boot/lib/kobo.sh" || exit 1
    cat > "$VD/boot/lib/framework.sh" <<EOF
framework_start() {
    [ ! -e "$VD" ] && echo restored > "$R/fw-restored"
    return 0
}
EOF
    cat > "$VD/boot/stop.sh" <<EOF
#!/bin/sh
mkdir -p "$R/w/fw"
echo seen > "$R/restarting-seen"
rm -f "$R/w/pid" "$R/w/instance"
exit 0
EOF
    chmod 755 "$VD/boot/stop.sh" || exit 1
    sleep 300 & live=$!
    trap '[ -n "${live:-}" ] && kill "$live" 2>/dev/null || true' EXIT
    echo "$live" > "$R/w/pid" || exit 1
    printf '%s\n' "$VD" > "$R/w/instance" || exit 1
    : > "$R/mounts" || exit 1
    UNINSTALL_NO_STAGE=1 VD=$VD W=$R/w NM_FILE=$R/nm/Veradroid-Libra2 \
        KO_PLUGIN_DIR=$R/ko/Veradroid-Libra2.koplugin README_FILE=$R/README-INSTALL.txt \
        CONFIRM_FILE=$R/confirm MOUNTS_FILE=$R/mounts \
        sh "$UNIN" --yes >"$R/out" 2>&1
    [ $? -eq 0 ] || exit 1
    [ "$(cat "$R/restarting-seen" 2>/dev/null)" = "seen" ] || exit 1
    [ ! -e "$VD" ] || exit 1
    [ "$(cat "$R/fw-restored" 2>/dev/null)" = "restored" ] || exit 1
    [ ! -e "$R/w" ] || exit 1
    exit 0
)
if check_c_uninstall_fw_restore; then
    ok "R6 uninstall.sh fixture: staged framework_start restores Nickel only AFTER \$VD is gone and BEFORE shared \$W is removed"
else
    fail "R6 uninstall.sh fixture: framework restore did not run after deletion / before \$W removal"
fi

check_c_uninstall_hup() (
    set +eu
    R=$T/c-uninstall-hup; VD=$R/adds/Veradroid-Libra2
    rm -rf "$R"; mkdir -p "$VD/boot" "$R/w" "$R/nm" || exit 1
    printf '#!/bin/sh\n' > "$VD/boot/veradroid.sh" || exit 1
    cat > "$VD/boot/stop.sh" <<EOF
#!/bin/sh
: > "$R/stopped"
sleep 1
rm -f "$R/w/pid" "$R/w/instance"
exit 0
EOF
    chmod 755 "$VD/boot/stop.sh" || exit 1
    sleep 300 & live=$!
    trap '[ -n "${live:-}" ] && kill "$live" 2>/dev/null || true' EXIT
    echo "$live" > "$R/w/pid" || exit 1
    printf '%s\n' "$VD" > "$R/w/instance" || exit 1
    : > "$R/mounts" || exit 1
    UNINSTALL_NO_STAGE=1 VD=$VD W=$R/w NM_FILE=$R/nm/Veradroid-Libra2 \
        KO_PLUGIN_DIR=$R/ko/Veradroid-Libra2.koplugin README_FILE=$R/README-INSTALL.txt \
        CONFIRM_FILE=$R/confirm MOUNTS_FILE=$R/mounts \
        sh "$UNIN" --yes >"$R/out" 2>&1 &
    upid=$!
    i=0
    while [ ! -f "$R/stopped" ] && [ "$i" -lt 50 ]; do
        sleep 0.1 2>/dev/null || sleep 1
        i=$((i + 1))
    done
    [ -f "$R/stopped" ] || exit 1
    kill -HUP "$upid" 2>/dev/null
    wait "$upid"
    [ $? -eq 0 ] || exit 1
    [ ! -e "$VD" ] || exit 1
    [ ! -e "$R/w" ] || exit 1
    exit 0
)
if check_c_uninstall_hup; then
    ok "R6 uninstall.sh fixture: a SIGHUP mid-stop.sh is ignored and the uninstall still completes (VD/W deleted, exit 0)"
else
    fail "R6 uninstall.sh fixture: SIGHUP killed uninstall mid-delete or HUP was not ignored"
fi

check_c_uninstall_other() (
    set +eu
    R=$T/c-uninstall-other
    DEV=$R/.adds/veradroid-libra2-dev
    REL=$R/.adds/Veradroid-Libra2
    c_live=
    trap '[ -z "$c_live" ] || kill "$c_live" 2>/dev/null || true' EXIT
    c_seed() {
        rm -rf "$R"
        mkdir -p "$DEV/boot" "$REL/boot" "$R/w" "$R/nm" "$R/ko/dev" "$R/ko/rel" || return 1
        printf '#!/bin/sh\n' > "$DEV/boot/veradroid.sh" || return 1
        printf '#!/bin/sh\n' > "$REL/boot/veradroid.sh" || return 1
        printf '#!/bin/sh\necho STOPPED > "%s/dev-stop-called"\nexit 0\n' "$R" > "$DEV/boot/stop.sh" || return 1
        printf '#!/bin/sh\necho STOPPED > "%s/rel-stop-called"\nexit 0\n' "$R" > "$REL/boot/stop.sh" || return 1
        chmod 755 "$DEV/boot/stop.sh" "$REL/boot/stop.sh" || return 1
        printf 'menu_item:main:VeraDroid Dev 卸载:cmd_output:9000:/bin/sh veradroid-libra2-dev\n' \
            > "$R/nm/veradroid_libra2_dev" || return 1
        printf '/dev/loop0 %s/sys ext4 rw,relatime 0 0\n' "$REL" > "$R/mounts" || return 1
        sleep 300 & c_live=$!
        echo "$c_live" > "$R/w/pid" || return 1
        printf '%s\n' "$REL" > "$R/w/instance" || return 1
    }
    c_uninstall() {
        UNINSTALL_NO_STAGE=1 VD=$DEV W=$R/w NM_FILE=$R/nm/veradroid_libra2_dev \
            KO_PLUGIN_DIR=$R/ko/dev README_FILE= CONFIRM_FILE=$R/confirm MOUNTS_FILE=$R/mounts \
            sh "$UNIN" --yes >"$R/out" 2>&1
    }
    # (a) W/instance names Release: Dev uninstall must neither stop Release nor delete $W.
    c_seed || exit 1
    c_uninstall || exit 1
    [ ! -e "$DEV" ] || exit 1
    [ -f "$REL/boot/veradroid.sh" ] || exit 1
    [ ! -e "$R/dev-stop-called" ] && [ ! -e "$R/rel-stop-called" ] || exit 1
    [ -s "$R/w/pid" ] || exit 1
    [ "$(cat "$R/w/instance")" = "$REL" ] || exit 1
    kill "$c_live" 2>/dev/null || true
    wait "$c_live" 2>/dev/null || true
    c_live=
    # (b) No $W/instance (older boot): the same decision must come from MOUNTS_FILE.
    c_seed || exit 1
    rm -f "$R/w/instance" || exit 1
    c_uninstall || exit 1
    [ ! -e "$DEV" ] || exit 1
    [ -f "$REL/boot/veradroid.sh" ] || exit 1
    [ ! -e "$R/dev-stop-called" ] || exit 1
    [ -s "$R/w/pid" ] || exit 1
    exit 0
)
if check_c_uninstall_other; then
    ok "R6 uninstall.sh fixture (Dev while Release active): Release is never stopped, its \$W/pid survives; detection works via \$W/instance and via foreign mounts"
else
    fail "R6 uninstall.sh fixture: uninstalling Dev killed/altered the running Release instance or its shared \$W"
fi

# -- R7: pre-pivot namespace shell process group killed only after ownership check.
c_pid_read=$(grep -nF 'cpid=$(cat "$W/pid"' "$STOP" | head -1 | cut -d: -f1)
c_pid_rm=$(grep -nF 'rm -f "$W/fwd.id"' "$STOP" | head -1 | cut -d: -f1)
c_pg_kill=$(grep -nF 'kill -9 "-$cpid"' "$STOP" | head -1 | cut -d: -f1)
c_chroot=$(grep -n '^# Kill all Android container processes sharing the rootfs mount' "$STOP" | head -1 | cut -d: -f1)
c_cpid_fn=$(awk '/^cpid_is_veradroid\(\) \{/{f=1} f{print} f&&/^}$/{exit}' "$STOP")
c_r7=1
[ -n "$c_pid_read" ] && [ -n "$c_pid_rm" ] && [ "$c_pid_read" -lt "$c_pid_rm" ] 2>/dev/null || c_r7=0
[ -n "$c_pg_kill" ] && [ -n "$c_chroot" ] && [ "$c_pg_kill" -lt "$c_chroot" ] 2>/dev/null || c_r7=0
c_guard=$(grep -nF 'if cpid_is_veradroid "$cpid"; then' "$STOP" | head -1 | cut -d: -f1)
[ -n "$c_guard" ] && [ "$c_guard" -lt "$c_pg_kill" ] 2>/dev/null || c_r7=0
grep -qF "case \"\$cpid\" in ''|*[!0-9]*|0|1) cpid= ;; esac" "$STOP" || c_r7=0
grep -qF '[ "$cpid" = "$$" ] && cpid=' "$STOP" || c_r7=0
grep -q '^cpid_is_veradroid() {' "$STOP" || c_r7=0
grep -qF 'if cpid_is_veradroid "$cpid"; then' "$STOP" || c_r7=0
grep -qF 'stop: skipping stale/non-veradroid pid $cpid' "$STOP" || c_r7=0
printf '%s\n' "$c_cpid_fn" | grep -qF -- '--in-chroot' || c_r7=0
printf '%s\n' "$c_cpid_fn" | grep -qF 'pivot_init' || c_r7=0
printf '%s\n' "$c_cpid_fn" | grep -qF 'ns/mnt' || c_r7=0
printf '%s\n' "$c_cpid_fn" | grep -qF 'stat -L -c '\''%d:%i'\'' "/proc/$_cv/root/."' || c_r7=0
printf '%s\n' "$c_cpid_fn" | grep -qF 'awk '\''{print $3}'\''' || c_r7=0
grep -qF 'kill -CONT "-$cpid"' "$STOP" || c_r7=0
grep -qF 'kill -9 "-$cpid"' "$STOP" || c_r7=0
grep -qF 'stop_clear_instance' "$STOP" || c_r7=0
if [ "$c_r7" = 1 ]; then
    ok "R7 stop.sh: reads/validates \$W/pid before rm, only PGID-kills a verified --in-chroot/namespace leader (cmdline, ns/mnt+root/PGID), skips stale foreign PIDs and drops only its own \$W/instance"
else
    fail "R7 stop.sh: pid validation/capture, cpid_is_veradroid ownership gate or pre-pivot group kill is missing"
fi

check_c_cpid_verify() (
    set +eu
    P=$T/c-proc; rm -rf "$P"; mkdir -p "$P/1/ns" "$P/200/ns" "$P/201/ns" "$P/202/ns" "$P/203/ns" "$P/204/ns" || exit 1
    ln -s hostns "$P/1/ns/mnt" || exit 1
    printf 'luajit\000reader.lua\000' > "$P/200/cmdline" || exit 1
    ln -s hostns "$P/200/ns/mnt" || exit 1
    printf 'sh\000--in-chroot\000' > "$P/201/cmdline" || exit 1
    ln -s androidns "$P/201/ns/mnt" || exit 1
    printf 'sh\000' > "$P/202/cmdline" || exit 1
    ln -s androidns "$P/202/ns/mnt" || exit 1
    printf 'sh\000' > "$P/203/cmdline" || exit 1
    ln -s androidns "$P/203/ns/mnt" || exit 1
    printf '203 (sh) S 1 203 1 0 -1 0 0 0 0 0 0\n' > "$P/203/stat" || exit 1
    printf 'sh\000' > "$P/204/cmdline" || exit 1
    ln -s androidns "$P/204/ns/mnt" || exit 1
    printf '204 (sh) S 1 999 1 0 -1 0 0 0 0 0 0\n' > "$P/204/stat" || exit 1
    stat() {
        case "$*" in
            *"$P/202/root/."*) echo "253:42"; return 0 ;;
            *"$P/204/root/."*) echo "253:77"; return 0 ;;
            *"/root/."*) echo "253:99"; return 0 ;;
        esac
        command stat "$@"
    }
    eval "$(printf '%s\n' "$c_cpid_fn" | sed "s#/proc/#$P/#g")"
    croot=
    cpid_is_veradroid 200 && exit 1
    cpid_is_veradroid 201 || exit 1
    croot=253:42
    cpid_is_veradroid 202 || exit 1
    croot=
    cpid_is_veradroid 203 || exit 1
    croot=253:42
    cpid_is_veradroid 204 && exit 1
    exit 0
)
if check_c_cpid_verify; then
    ok "R7 stop.sh fixture: cpid_is_veradroid accepts --in-chroot / namespace+root / namespace+PGID leaders and rejects a foreign luajit process"
else
    fail "R7 stop.sh fixture: cpid_is_veradroid accepted a foreign process or rejected a real container leader"
fi
check_c_pid_validate() (
    set +eu
    R=$T/c-pid-validate; W=$R/w
    rm -rf "$R"; mkdir -p "$W" || exit 1
    c_val=$(sed -n "${c_pid_read},$((c_pid_read + 3))p" "$STOP")
    [ -n "$c_val" ] || exit 1
    c_expect() {
        printf '%s\n' "$1" > "$W/pid"
        cpid=
        eval "$c_val" >/dev/null 2>&1
        [ "$cpid" = "$2" ] || exit 1
    }
    c_expect "" ""
    c_expect 0 ""
    c_expect 1 ""
    c_expect 01 ""
    c_expect abc ""
    c_expect "12x" ""
    c_expect "$$" ""
    c_expect 4242 "4242"
    c_expect 999999 "999999"
    exit 0
)
if check_c_pid_validate; then
    ok "R7 stop.sh fixture: \$W/pid validation rejects empty/0/1/leading-zero/non-numeric/self and keeps real PIDs"
else
    fail "R7 stop.sh fixture: unsafe pid passed validation (empty/0/1/self/non-numeric)"
fi

# 16g. Batch C R3 reviewer fixes (atomic launch.sh, INPROG guards, pending SHA,
#      launch locks/retry/fbink, dev NM, mounted-sys probe refusal, cleanup restore).
lu_atomic_fn=$(awk '/^install_launch_atomic\(\) \{/{f=1} f{print} f&&/^}$/{exit}' "$LU")
check_c_launch_atomic() (
    set +eu
    R=$T/c-atomic-launch; VD=$R/vd
    rm -rf "$R"; mkdir -p "$VD" || exit 1
    printf 'one\n' > "$R/src1" || exit 1
    printf 'two\n' > "$R/src2" || exit 1
    eval "$lu_atomic_fn"
    install_launch_atomic "$R/src1" || exit 1
    [ "$(cat "$VD/launch.sh")" = "one" ] && [ -x "$VD/launch.sh" ] || exit 1
    [ ! -e "$VD/launch.sh.tmp" ] || exit 1
    install_launch_atomic "$R/src2" || exit 1
    [ "$(cat "$VD/launch.sh")" = "two" ] || exit 1
    install_launch_atomic "$R/missing" && exit 1
    [ "$(cat "$VD/launch.sh")" = "two" ] || exit 1
    exit 0
)
if check_c_launch_atomic; then
    ok "R3 localupdate.sh fixture: install_launch_atomic stages/chmods/syncs launch.sh.tmp then renames; failure never removes the live launch.sh"
else
    fail "R3 localupdate.sh fixture: atomic launch.sh publish leaves a gap or loses the live copy"
fi
c_r3fix=1
grep -q '^install_launch_atomic() {' "$LU" || c_r3fix=0
grep -qF 'install_launch_atomic "$SRC/$item"' "$LU" || c_r3fix=0
[ "$(grep -cF 'install_launch_atomic "$BAK/launch.sh"' "$LU")" -ge 2 ] || c_r3fix=0
[ "$(grep -cF 'elif ! rm -f "$VD/launch.sh"' "$LU")" -ge 2 ] || c_r3fix=0
if grep -qF 'rm -rf "$VD/launch.sh"' "$LU"; then c_r3fix=0; fi
grep -qF 'sh -n "$1/veradroid.sh"' "$LU" && grep -qF 'sh -n "$1/lib/localupdate.sh"' "$LU" || c_r3fix=0
grep -q '^recover_pending_upgrade() {' "$VER" || c_r3fix=0
[ "$(grep -cx 'recover_pending_upgrade' "$VER")" = 2 ] || c_r3fix=0
grep -qF 'VD="$VD" sh "$VD/state/upgrade.bak/boot/lib/localupdate.sh" recover --quiet' "$VER" || c_r3fix=0
grep -qF 'splash "VeraDroid：上次升级中断恢复失败，请通过 USB 重装" 32' "$VER" || c_r3fix=0
grep -qF 'VD="$cur_vd" sh "$cur_vd/boot/stop.sh"' "$VER" || c_r3fix=0
grep -qF 'VD="$cur_vd" sh "$VD/boot/stop.sh"' "$VER" || c_r3fix=0
i_pending=$(grep -nF 'echo "pending" > "$MP/rootfs.sha256" && sync' "$IS" | head -1 | cut -d: -f1)
i_swap=$(grep -nF 'if mv "$MP/rootfs.new" "$MP/rootfs"; then' "$IS" | head -1 | cut -d: -f1)
[ -n "$i_pending" ] && [ -n "$i_swap" ] && [ "$i_pending" -lt "$i_swap" ] 2>/dev/null || c_r3fix=0
grep -qF 'if [ "$UPGRADE_ONLY" = 1 ] || [ -e "$MP/rootfs" ]; then' "$IS" || c_r3fix=0
grep -qF 'install/boot already in progress (pid $_l_live)' "$LAUNCH" || c_r3fix=0
grep -qF '{ [ "$_l_rec" != 0 ] || [ -f "$INPROG" ]; }' "$LAUNCH" || c_r3fix=0
grep -qF 'retrying recovery with upgrade.bak/boot/lib/localupdate.sh' "$LAUNCH" || c_r3fix=0
grep -qF 'sh -n "$1/veradroid.sh"' "$LAUNCH" && grep -qF 'sh -n "$1/lib/localupdate.sh"' "$LAUNCH" || c_r3fix=0
grep -qF -- '-t "regular=$_l_font,px=38"' "$LAUNCH" || c_r3fix=0
grep -qF 'Reinstall via USB or check logs/localupdate.log' "$LAUNCH" || c_r3fix=0
grep -qF 'sys_mounted=1' "$INS" || c_r3fix=0
grep -qF "'\$2 == m { found = 1 } END { exit !found }'" "$INS" || c_r3fix=0
grep -qF 'skipping e2fsck/probe and keeping' "$INS" || c_r3fix=0
c_cleanup_fn=$(awk '/^cleanup\(\) \{/{f=1} f{print} f&&/^}$/{exit}' "$UNIN")
printf '%s\n' "$c_cleanup_fn" | grep -qF '[ "$NEED_FW_RESTORE" = 1 ] && uninst_fw_restore' || c_r3fix=0
c_fwfn=$(awk '/^uninst_fw_restore\(\) \{/{f=1} f{print} f&&/^}$/{exit}' "$UNIN")
printf '%s\n' "$c_fwfn" | grep -qF 'NEED_FW_RESTORE=0' || c_r3fix=0
if [ "$c_r3fix" = 1 ]; then
    ok "R3 static: atomic launch.sh (install/recover/rollback), veradroid INPROG recovery+refusal, pending SHA before swap, launch lock/sh -n/BAK retry/fbink, dev NM fallback, mounted-sys probe refusal, cleanup framework restore"
else
    fail "R3 static: one of the 10 reviewer fixes is missing or misordered"
fi

check_c_launch_corrupt_boot() (
    set +eu
    R=$T/c-launch-corrupt; VD=$R/vd; W=$R/w
    rm -rf "$R"
    mkdir -p "$VD/boot/lib" "$VD/state/update.stage/boot.old/lib" "$VD/logs" "$W" || exit 1
    printf '#!/bin/sh\necho corrupt > "%s/corrupt-booted"\n' "$R" > "$VD/boot/veradroid.sh" || exit 1
    printf 'if\n' > "$VD/boot/lib/common.sh" || exit 1
    : > "$VD/boot/lib/localupdate.sh" || exit 1
    printf '#!/bin/sh\necho stage > "%s/stage-booted"\n' "$R" > "$VD/state/update.stage/boot.old/veradroid.sh" || exit 1
    printf '#!/bin/sh\nexit 0\n' > "$VD/state/update.stage/boot.old/lib/common.sh" || exit 1
    printf '#!/bin/sh\nexit 0\n' > "$VD/state/update.stage/boot.old/lib/localupdate.sh" || exit 1
    W=$W VD=$VD sh "$LAUNCH" home >/dev/null 2>&1 || exit 1
    [ -f "$R/stage-booted" ] && [ ! -e "$R/corrupt-booted" ] || exit 1
    exit 0
)
if check_c_launch_corrupt_boot; then
    ok "R3 launch.sh fixture: boot_complete() sh -n rejects a truncated/corrupt boot tree and restores the complete stage copy"
else
    fail "R3 launch.sh fixture: corrupt boot scripts passed boot_complete()"
fi

check_c_launch_retry_bak() (
    set +eu
    R=$T/c-launch-retry; VD=$R/vd; W=$R/w
    rm -rf "$R"
    mkdir -p "$VD/boot/lib" "$VD/state/upgrade.bak/boot/lib" "$VD/logs" "$W" || exit 1
    printf '#!/bin/sh\necho booted > "%s/veradroid-ran"\n' "$R" > "$VD/boot/veradroid.sh" || exit 1
    printf '#!/bin/sh\nexit 0\n' > "$VD/boot/lib/common.sh" || exit 1
    printf '#!/bin/sh\nexit 1\n' > "$VD/boot/lib/localupdate.sh" || exit 1
    cat > "$VD/state/upgrade.bak/boot/lib/localupdate.sh" <<EOF
#!/bin/sh
echo retried > "$R/bak-retried"
rm -f "$VD/state/upgrade.in_progress"
exit 0
EOF
    : > "$VD/state/upgrade.in_progress" || exit 1
    W=$W VD=$VD sh "$LAUNCH" home >/dev/null 2>&1 || exit 1
    [ -f "$R/bak-retried" ] && [ -f "$R/veradroid-ran" ] || exit 1
    [ ! -e "$VD/state/upgrade.in_progress" ] || exit 1
    exit 0
)
if check_c_launch_retry_bak; then
    ok "R3 launch.sh fixture: a failed first recover is retried once through upgrade.bak/boot/lib/localupdate.sh before boot proceeds"
else
    fail "R3 launch.sh fixture: BAK updater retry did not run after the primary recover failed"
fi

check_c_launch_live_lock() (
    set +eu
    for lockdir in localupdate.lock starting; do
        R=$T/c-launch-lock-$lockdir; VD=$R/vd; W=$R/w
        rm -rf "$R"
        mkdir -p "$VD/state/update.stage/boot.old/lib" "$VD/logs" "$W/$lockdir" || exit 1
        printf '#!/bin/sh\necho booted > "%s/booted"\n' "$R" > "$VD/state/update.stage/boot.old/veradroid.sh" || exit 1
        printf '#!/bin/sh\nexit 0\n' > "$VD/state/update.stage/boot.old/lib/common.sh" || exit 1
        printf '#!/bin/sh\nexit 0\n' > "$VD/state/update.stage/boot.old/lib/localupdate.sh" || exit 1
        sleep 300 >/dev/null 2>&1 & live=$!
        trap '[ -n "${live:-}" ] && kill "$live" 2>/dev/null || true' EXIT
        echo "$live" > "$W/$lockdir/pid" || exit 1
        W=$W VD=$VD sh "$LAUNCH" home >/dev/null 2>&1 || exit 1
        [ ! -e "$VD/boot" ] && [ ! -e "$R/booted" ] || exit 1
        grep -q 'already in progress' "$VD/logs/launch.log" || exit 1
        kill "$live" 2>/dev/null || true
        wait "$live" 2>/dev/null || true
        live=
        trap - EXIT
        # Non-numeric lock content must not block the next launch.
        printf 'not-a-pid\n' > "$W/$lockdir/pid" || exit 1
        W=$W VD=$VD sh "$LAUNCH" home >/dev/null 2>&1 || exit 1
        [ -f "$R/booted" ] || exit 1
    done
    exit 0
)
if check_c_launch_live_lock; then
    ok "R3 launch.sh fixture: a live localupdate.lock/pid or starting/pid exits 0 without touching boot/; non-numeric lock content is ignored"
else
    fail "R3 launch.sh fixture: launch raced a live install/boot or rejected a non-numeric stale lock"
fi

check_c_launch_fbink() (
    set +eu
    R=$T/c-launch-fbink; VD=$R/vd; W=$R/w
    rm -rf "$R"
    mkdir -p "$VD/boot/lib" "$VD/state" "$VD/bin" "$VD/fonts" "$VD/logs" "$W" || exit 1
    printf '#!/bin/sh\necho booted > "%s/booted"\n' "$R" > "$VD/boot/veradroid.sh" || exit 1
    printf '#!/bin/sh\nexit 0\n' > "$VD/boot/lib/common.sh" || exit 1
    printf '#!/bin/sh\nexit 1\n' > "$VD/boot/lib/localupdate.sh" || exit 1
    : > "$VD/state/upgrade.in_progress" || exit 1
    printf '#!/bin/sh\nprintf "%%s\\n" "$*" > "%s/fbink-args"\n' "$R" > "$VD/bin/fbink" || exit 1
    chmod 755 "$VD/bin/fbink" || exit 1
    printf 'ttf\n' > "$VD/fonts/test.ttf" || exit 1
    # launch.sh also probes the real device font trees, which exist on a Kobo
    # and would defeat the no-TTF fallback assertion. Run an isolated copy whose
    # font search can only see (non-existent) paths under this fixture.
    R_sed=$(printf '%s' "$R" | sed -e 's/\\/\\\\/g' -e 's/[&#]/\\&/g') || exit 1
    sed \
        -e "s#/mnt/onboard/fonts#$R_sed/no-onboard-fonts#g" \
        -e "s#/usr/local/Kobo/fonts#$R_sed/no-kobo-fonts#g" \
        -e "s#/usr/local/Trolltech/QtEmbedded-4.6.2-arm/lib/fonts#$R_sed/no-qt-fonts#g" \
        "$LAUNCH" > "$R/launch.sh" || exit 1
    grep -qF -- "$R/no-onboard-fonts" "$R/launch.sh" &&
        grep -qF -- "$R/no-kobo-fonts" "$R/launch.sh" &&
        grep -qF -- "$R/no-qt-fonts" "$R/launch.sh" || exit 1
    if grep -qF -- '/mnt/onboard/fonts' "$R/launch.sh" ||
        grep -qF -- '/usr/local/Kobo/fonts' "$R/launch.sh" ||
        grep -qF -- '/usr/local/Trolltech/QtEmbedded-4.6.2-arm/lib/fonts' "$R/launch.sh"; then
        exit 1
    fi
    W=$W VD=$VD sh "$R/launch.sh" home >/dev/null 2>&1
    [ $? -eq 1 ] || exit 1
    grep -qF -- "regular=$VD/fonts/test.ttf,px=38" "$R/fbink-args" || exit 1
    grep -q '上次升级中断恢复失败' "$R/fbink-args" || exit 1
    rm -rf "$VD/fonts"
    W=$W VD=$VD sh "$R/launch.sh" home >/dev/null 2>&1
    [ $? -eq 1 ] || exit 1
    grep -qF -- '-m -M' "$R/fbink-args" && grep -qF 'Reinstall via USB' "$R/fbink-args" || exit 1
    exit 0
)
if check_c_launch_fbink; then
    ok "R3 launch.sh fixture: fbink failure splash uses -m -M -t regular=<ttf>,px=38 when a TTF exists and ASCII bitmap fallback otherwise"
else
    fail "R3 launch.sh fixture: fbink error splash invocation is invalid or missing the ASCII fallback"
fi

check_c_recover_pending() (
    set +eu
    R=$T/c-recover-pending; VD=$R/vd
    rm -rf "$R"; mkdir -p "$VD/boot/lib" "$VD/state/upgrade.bak/boot/lib" || exit 1
    eval "$(awk '/^recover_pending_upgrade\(\) \{/{f=1} f{print} f&&/^}$/{exit}' "$VER")"
    t() { :; }
    splash() { echo "splash:$1" >> "$R/log"; }
    sleep() { :; }
    FW_PAUSED=0
    framework_paused() { [ "$FW_PAUSED" = 1 ]; }
    framework_start() { echo fw >> "$R/log"; }
    # Primary recover succeeds.
    : > "$VD/state/upgrade.in_progress"
    printf '#!/bin/sh\nrm -f "%s/state/upgrade.in_progress"\nexit 0\n' "$VD" > "$VD/boot/lib/localupdate.sh" || exit 1
    recover_pending_upgrade || exit 1
    [ ! -e "$VD/state/upgrade.in_progress" ] || exit 1
    # Primary fails, BAK retry succeeds.
    : > "$VD/state/upgrade.in_progress"
    printf '#!/bin/sh\nexit 1\n' > "$VD/boot/lib/localupdate.sh" || exit 1
    printf '#!/bin/sh\necho bak > "%s/bak-retried"\nrm -f "%s/state/upgrade.in_progress"\nexit 0\n' "$R" "$VD" \
        > "$VD/state/upgrade.bak/boot/lib/localupdate.sh" || exit 1
    recover_pending_upgrade || exit 1
    [ -f "$R/bak-retried" ] && [ ! -e "$VD/state/upgrade.in_progress" ] || exit 1
    # Both fail: splash + exit 1 (and framework_start when paused).
    : > "$VD/state/upgrade.in_progress"
    printf '#!/bin/sh\nexit 1\n' > "$VD/state/upgrade.bak/boot/lib/localupdate.sh" || exit 1
    : > "$R/log"
    ( FW_PAUSED=1; recover_pending_upgrade ) >/dev/null 2>&1
    [ $? -eq 1 ] || exit 1
    grep -q '上次升级中断恢复失败，请通过 USB 重装' "$R/log" || exit 1
    grep -q '^fw$' "$R/log" || exit 1
    exit 0
)
if check_c_recover_pending; then
    ok "R3 veradroid.sh fixture: recover_pending_upgrade retries the BAK updater and refuses to boot (splash + framework_start + exit 1) while INPROG remains"
else
    fail "R3 veradroid.sh fixture: direct-start INPROG recovery/refusal is wrong"
fi

check_c_uninstall_barrier_restore() (
    set +eu
    R=$T/c-uninstall-barrier-fw; VD=$R/adds/Veradroid-Libra2
    rm -rf "$R"; mkdir -p "$VD/boot/lib" "$R/w" "$R/nm" || exit 1
    printf '#!/bin/sh\n' > "$VD/boot/veradroid.sh" || exit 1
    cp "$TOP/host/kobo/boot/lib/common.sh" "$VD/boot/lib/common.sh" || exit 1
    : > "$VD/boot/lib/kobo.sh" || exit 1
    printf 'framework_start() { echo restored > "%s/fw-restored"; }\n' "$R" > "$VD/boot/lib/framework.sh" || exit 1
    cat > "$VD/boot/stop.sh" <<EOF
#!/bin/sh
mkdir -p "$R/w/fw"
exit 0
EOF
    chmod 755 "$VD/boot/stop.sh" || exit 1
    sleep 300 & live=$!
    trap '[ -n "${live:-}" ] && kill "$live" 2>/dev/null || true' EXIT
    echo "$live" > "$R/w/pid" || exit 1
    printf '%s\n' "$VD" > "$R/w/instance" || exit 1
    printf '/dev/loop0 %s/sys ext4 rw 0 0\n' "$VD" > "$R/mounts" || exit 1
    UNINSTALL_NO_STAGE=1 VD=$VD W=$R/w NM_FILE=$R/nm/Veradroid-Libra2 \
        KO_PLUGIN_DIR=$R/ko/Veradroid-Libra2.koplugin README_FILE=$R/README-INSTALL.txt \
        CONFIRM_FILE=$R/confirm MOUNTS_FILE=$R/mounts \
        sh "$UNIN" --yes >"$R/out" 2>&1
    [ $? -eq 1 ] || exit 1
    [ -f "$R/fw-restored" ] || exit 1
    [ -d "$VD" ] && [ -d "$R/w" ] || exit 1
    exit 0
)
if check_c_uninstall_barrier_restore; then
    ok "R3 uninstall.sh fixture: hard-barrier exit restores Nickel from cleanup() (framework_start) while keeping \$VD and shared \$W"
else
    fail "R3 uninstall.sh fixture: cleanup() did not restore Nickel on barrier failure"
fi

# 16h. Batch D: remaining reliability & polish (R8-R15, M1-M23).
#     VeraHome (R8/R9/R10/R11/R12, M4-M10, M14, M16), native (M11-M13),
#     host shell/tooling (R13-R15, M2/M3/M15/M18-M23) and the true build->install E2E (M1).
VH=$TOP/android/packages/VeraHome/src/com/veradroid/home
D_TRANSFER=$VH/Transfer.java
D_WEBFILES=$VH/WebFiles.java
D_DL=$VH/Dl.java
D_EPUB=$VH/Epub.java
D_READER=$VH/ReaderActivity.java
D_BLOCKSFILES=$VH/BlocksFiles.java
D_SAVER=$VH/ScreensaverActivity.java
D_STATS=$VH/Stats.java
D_BLOCKSETTINGS=$VH/BlocksSettings.java
D_WD=$TOP/host/kobo/boot/lib/watchdog.sh
D_SLEEP=$TOP/host/kobo/boot/lib/sleep.sh
D_CMD=$TOP/host/kobo/boot/lib/cmd.sh
D_WEBADMIN=$TOP/host/kobo/boot/lib/webadmin.sh
D_CONTAINER=$TOP/host/kobo/boot/lib/container.sh
D_BUILDBIN=$TOP/tools/kobo/build-kobo-bin.sh
D_DEPLOY=$TOP/tools/kobo/deploy-kobo.sh
D_BOOTNODEBUG=$TOP/tools/kobo/compile-boot-nodebug.sh
D_WRPROF=$TOP/tools/kobo/weread-speed-profile.sh
D_WROPT=$TOP/tools/kobo/build-weread-opt.sh
D_COMB=$TOP/host/kobo/boot/lib/common.sh
bd_need() { grep -qF -- "$2" "$1" || fail "Batch D: $3 (missing in ${1#$TOP/})"; }
bd_re()   { grep -qE -- "$2" "$1" || fail "Batch D: $3 (missing in ${1#$TOP/})"; }
bd_none() { if grep -qF -- "$2" "$1"; then fail "Batch D: $3 (still in ${1#$TOP/})"; fi; }
bd_fn()   { awk -v pat="$2" 'index($0, pat "(") {f=1} f{print} f&&/^    }$/{exit}' "$1"; }

# -- R8 / M14 / M16: dedicated install/link executors, login body deadline, pre-auth per-IP cap, volatile secrets
d_r8=1
grep -qF 'installPool = Executors.newSingleThreadExecutor()' "$D_TRANSFER" || d_r8=0
grep -qF 'linkPool = new ThreadPoolExecutor(2, 2, 30L, TimeUnit.SECONDS' "$D_TRANSFER" || d_r8=0
grep -qF 'new LinkedBlockingQueue<Runnable>(32)' "$D_TRANSFER" || d_r8=0
grep -qF 'installPool.execute(' "$D_TRANSFER" || d_r8=0
grep -qF 'linkPool.execute(' "$D_TRANSFER" || d_r8=0
grep -qF 'RejectedExecutionException' "$D_TRANSFER" || d_r8=0
bd_need "$D_TRANSFER" 'LOGIN_DEADLINE_MS = 10000' 'login body total deadline missing'
bd_need "$D_TRANSFER" 'MAX_UNAUTH_PER_IP = 4' 'pre-auth per-IP cap missing'
bd_need "$D_TRANSFER" 'new ConnGate(MAX_CONN - 4, MAX_UNAUTH_PER_IP)' 'unauthenticated gate does not reserve 4 threads'
d_accept=$(bd_fn "$D_TRANSFER" 'private void acceptLoop' || true)
case "$d_accept" in *unauthGate*) d_r8=0 ;; esac
d_handle=$(bd_fn "$D_TRANSFER" 'private void handle' || true)
printf '%s\n' "$d_handle" | awk '/readHead\(/ {r=NR} /!authed\(r\)/ {a=NR} /unauthGate\.tryAcquire/ {u=NR} END { exit !(r && a && u && r < a && a < u) }' || d_r8=0
case "$d_handle" in *'unauthHeld = false;'*) ;; *) d_r8=0 ;; esac
case "$d_handle" in *'json(out, 429'*) ;; *) d_r8=0 ;; esac
bd_need "$D_TRANSFER" 'BodyDeadline(in, s, LOGIN_DEADLINE_MS)' '/login body is not deadline-wrapped'
d_arm=$(bd_fn "$D_TRANSFER" 'private void arm' || true)
case "$d_arm" in *'Math.min(left, (long) Integer.MAX_VALUE)'*) ;; *) d_r8=0 ;; esac
case "$d_arm" in *1000L*) d_r8=0 ;; esac
bd_need "$D_TRANSFER" 'private volatile String pin' 'pin is not volatile'
bd_need "$D_TRANSFER" 'private volatile String session' 'session is not volatile'
bd_need "$D_TRANSFER" 'private volatile String csrf' 'csrf is not volatile'
d_stop=$(bd_fn "$D_TRANSFER" 'synchronized void stop' || true)
case "$d_stop" in *shutdown*) d_r8=0 ;; esac
[ "$d_r8" = 1 ] && ok "R8/M14/M16: install/link executors separated and restart-safe, /login 10 s body deadline, 4 pre-auth conns/IP, volatile pin/session/csrf" \
    || fail "R8/M14/M16: executor separation, login deadline, pre-auth cap or volatile secrets missing"

# -- R9: /api/theme/reset must reach Transfer's Theme.reset() route
bd_need "$D_WEBFILES" 'p.equals("/api/theme/icon/clear") || p.equals("/api/theme/reset")' 'WebFiles still swallows /api/theme/reset'

# -- R10: forceSingle preserves existing .seg progress and runs missing pieces sequentially
d_r10=1
grep -qF 'int maxWorkers = planned > 1 && segs == 1 ? 1 : n;' "$D_DL" || d_r10=0
grep -qF 'awaitSegments(ts, maxWorkers' "$D_DL" || d_r10=0
grep -qF 'private static void joinFinished(Thread t, boolean[] interrupted)' "$D_DL" || d_r10=0
[ "$(grep -cF 'joinFinished(t, interrupted);' "$D_DL")" -ge 2 ] || d_r10=0
grep -qF 'if (fallback200[0])' "$D_DL" || d_r10=0
if grep -qF 'if (planned > 1 && segs == 1) { clear(out); planned = 0; }' "$D_DL"; then d_r10=0; fi
[ "$d_r10" = 1 ] && ok "R10: Dl forceSingle resumes the existing .seg plan with maxWorkers=1 (clear only on HTTP 200 fallback / size change / >MAX_SEGS)" \
    || fail "R10: Dl still clears .seg progress on forceSingle or lost the sequential path"

# -- R11 / R12: bounded EPUB memory and no internal sentinel leakage
bd_need "$D_EPUB" 'MAX_CHARS = 16_000_000' 'Epub.MAX_CHARS is not 16M'
bd_need "$D_EPUB" 'MAX_ENTRY = 3 * 1024 * 1024' 'Epub.MAX_ENTRY is not 3 MB'
bd_need "$D_EPUB" 'cp == MK || cp == MK_END || cp == 0xFFFC' 'Epub numeric entities still emit internal sentinels'

# -- M4 / M7 / M8: reader clock, opening release, provisional intra-chapter links
d_reader=1
grep -qF 'SystemClock.uptimeMillis() - readStarted' "$D_READER" || d_reader=0
if grep -qF 'SystemClock.elapsedRealtime() - readStarted' "$D_READER"; then d_reader=0; fi
bd_need "$D_READER" 'else showProv(ch, provIndex, off);' 'provisional intra-chapter link still silently ignored'
d_ondestroy=$(bd_fn "$D_READER" 'protected void onDestroy' || true)
case "$d_ondestroy" in *'if (!framed) opening = false;'*) ;; *) d_reader=0 ;; esac
grep -qF 'if (path == null) { opening = false; finish(); return; }' "$D_READER" || d_reader=0
[ "$d_reader" = 1 ] && ok "M4/M7/M8: reader uses uptimeMillis durations, opening=false on early finish/onDestroy, provisional link jump fixed" \
    || fail "M4/M7/M8: reader clock, opening release or provisional link jump still wrong"

# -- M5 / M6: bookmark chapter entry + stale p:/t:/st:/fl: cleanup
d_bm=1
d_openat=$(bd_fn "$D_BLOCKSFILES" 'private void openAt' || true)
for d_key in '.remove("p:" + b.path)' '.remove("t:" + b.path)' '.remove("st:" + b.path)' '.remove("fl:" + b.path)'; do
    case "$d_openat" in *"$d_key"*) ;; *) d_bm=0 ;; esac
done
grep -qF 'bookmarkEntryEncode(chapters.get(p.chapter).entry)' "$D_READER" || d_bm=0
grep -qF "sep2 = key.indexOf(':', sep + 1)" "$D_READER" || d_bm=0
grep -qF 'entry.equals(chapters.get(i).entry)' "$D_READER" || d_bm=0
grep -qF 'ReaderActivity.bookmarkEntryDecode(f[2])' "$D_BLOCKSFILES" || d_bm=0
grep -qF 'f.length >= 3' "$D_BLOCKSFILES" || d_bm=0
grep -qF 'final boolean fresh = !(p.contains("p:" + path) || p.contains("c:" + path) || p.contains("o:" + path));' "$D_READER" || d_bm=0
grep -qF 'else if (hasPos) {' "$D_READER" || d_bm=0
grep -qF 'if (c0 >= 0 && c0 < all.size()) { first = all.get(c0); firstIdx = c0; from = o0; }' "$D_READER" || d_bm=0
case "$d_openat" in *'.remove("e:" + b.path)'*) ;; *) d_bm=0 ;; esac
[ "$d_bm" = 1 ] && ok "M5/M6: openAt clears stale p/t/st/fl and bookmarks carry <chapter>:<offset>:<entry> with old-format fallback" \
    || fail "M5/M6: stale footer prefs or chapter-entry bookmarks missing"

# -- M9 / M10: RGB_565 previews + recycled grid bitmaps, synchronized stats RMW
d_mem=1
grep -qF 'Bitmap.Config.RGB_565' "$D_SAVER" || d_mem=0
grep -qF 'bm.recycle(); bm = gray;' "$D_SAVER" || d_mem=0
grep -qF 'gridThumbs' "$D_SAVER" || d_mem=0
grep -qF 'recycleThumbs();' "$D_SAVER" || d_mem=0
d_addapp=$(bd_fn "$D_STATS" 'static void addAppReading' || true)
case "$d_addapp" in *'synchronized (FG_LOCK)'*) ;; *) d_mem=0 ;; esac
[ "$d_mem" = 1 ] && ok "M9/M10: screensaver previews are RGB_565 with recycled grid bitmaps, Stats.addAppReading is under FG_LOCK" \
    || fail "M9/M10: preview RAM/recycle or Stats race still present"

# -- M11 / M12 / M13: native fixes
d_native=1
d_resync=$(awk '/^static void keydev_resync_pk\(void\)/{f=1} f{print} f&&/^}$/{exit}' "$TOP/input/legacy/vinput.c")
case "$d_resync" in *'int new_down[sizeof(pk_down) / sizeof(pk_down[0])] = {0};'*) ;; *) d_native=0 ;; esac
case "$d_resync" in *'memset(&pk_down[i], 0, sizeof(pk_down[i]));'*) ;; *) d_native=0 ;; esac
case "$d_resync" in *'memset(pk_down, 0, sizeof(pk_down));'*) d_native=0 ;; esac
grep -qF 'ioctl(fd, EVIOCGRAB, 0);' "$TOP/bluetooth/vdbtkeys.c" || d_native=0
grep -qF 'dev_close(dv, "keyboard clone failed");' "$TOP/bluetooth/vdbtkeys.c" || d_native=0
grep -qF '#include <math.h>' "$TOP/display/legacy/epd.c" || d_native=0
grep -qF 'if (!isfinite(gamma)) gamma = 1.0;' "$TOP/display/legacy/epd.c" || d_native=0
grep -qF 'if (!isfinite(gm)) gm = isfinite(g_gamma) ? g_gamma : 1.0;' "$TOP/display/legacy/epd.c" || d_native=0
[ "$d_native" = 1 ] && ok "M11/M12/M13: vinput preserves held-key deadlines, vdbtkeys ungrabs on clone failure, epd rejects non-finite gamma" \
    || fail "M11/M12/M13: native resync/grab/gamma fix missing"

# -- R15 / M2: no 8 MB logcat bump; stat-keyed settings/sleep reload
d_wd=1
if grep -qF 'logcat -G 8M' "$D_WD"; then d_wd=0; fi
grep -qF "stat -c '%Y %s %i'" "$D_WD" || d_wd=0
if grep -qF -- '"$SYS/settings.conf" -nt "$W/settings.seen"' "$D_WD"; then d_wd=0; fi
grep -qF 'sleep_cfg_stamp()' "$D_SLEEP" || d_wd=0
if grep -qF -- '"$SYS/settings.conf" -nt "$W/sleep.cfg.seen"' "$D_SLEEP"; then d_wd=0; fi
[ "$d_wd" = 1 ] && ok "R15/M2: watchdog no longer raises logcat to 8 MB; settings/sleep reload uses stat %Y %s %i stamps" \
    || fail "R15/M2: logcat -G 8M or mtime -nt comparison still present"

# -- M3: pid lock + EXIT/INT/TERM release around wrmaint
d_m3=1
grep -qF 'pid_lock_acquire "$_lock" 2 1' "$D_CMD" || d_m3=0
grep -qF 'wrmaint_result "$_job" "$_request" busy' "$D_CMD" || d_m3=0
grep -qF '_done=0' "$D_CMD" || d_m3=0
grep -qF '_done=1' "$D_CMD" || d_m3=0
grep -qF '[ "$_done" = 1 ] || wrmaint_result "$_job" "$_request" failed' "$D_CMD" || d_m3=0
grep -qF 'pid_lock_release "$_lock" "$_lock_pid"' "$D_CMD" || d_m3=0
grep -qF "trap 'exit 143' TERM" "$D_CMD" || d_m3=0
grep -qF "trap 'exit 130' INT" "$D_CMD" || d_m3=0
grep -qF '"busy".equals(state)' "$D_BLOCKSETTINGS" || d_m3=0
grep -qF 'else if ("running".equals(result.get("state")))' "$D_BLOCKSETTINGS" || d_m3=0
grep -qF '维护任务正在后台运行，请稍后再试' "$D_BLOCKSETTINGS" || d_m3=0
if grep -qF 'mkdir "$_lock" 2>/dev/null' "$D_CMD"; then d_m3=0; fi
[ "$d_m3" = 1 ] && ok "M3: cmd.sh wrmaint uses pid_lock_acquire/release with a busy receipt and EXIT/INT/TERM cleanup" \
    || fail "M3: cmd.sh wrmaint still uses a bare mkdir lock or has no signal cleanup"

# -- M15: never overwrite the (99) name
d_m15=1
grep -qF 'if [ -e "$DOCS_DIR/$final" ]; then' "$D_WEBADMIN" || d_m15=0
grep -qF 'echo "error=exists"' "$D_WEBADMIN" || d_m15=0
[ "$d_m15" = 1 ] && ok "M15: webadmin libput refuses to overwrite the 99th dedup name (error=exists)" \
    || fail "M15: webadmin still silently overwrites the 99th uploaded name"

# -- M18: symlink-safe WeRead cache purge
d_m18=1
grep -qF 'wr_purge_files()' "$D_CONTAINER" || d_m18=0
grep -qF 'safe_path_no_symlink "$_wrp_base" "$_wrp_rel"' "$D_CONTAINER" || d_m18=0
grep -qF 'wr_purge_entry()' "$D_CONTAINER" || d_m18=0
grep -qF 'rmdir "$_wrp_e"' "$D_CONTAINER" || d_m18=0
grep -qF 'wr_purge_files "$SYS" "$wr_app/cache/downloader" ' "$D_CONTAINER" || d_m18=0
grep -qF 'for _wr_kv in "$SYS/$wr_app/databases"/*/kv; do' "$D_CONTAINER" || d_m18=0
if grep -qF 'for _wr_kv in "$SYS/data/$wr_app/databases"' "$D_CONTAINER"; then d_m18=0; fi
if grep -qF 'rm -rf "$SYS"/data/data/com.tencent.weread.eink' "$D_CONTAINER"; then d_m18=0; fi
grep -qF 'wr_purge_files "$SYS" "data/data/com.tencent.weread.eink/files/BusReport"' "$D_CMD" || d_m18=0
[ "$d_m18" = 1 ] && ok "M18: WeRead purge is symlink-guarded and unlinks only regular files inside each target dir" \
    || fail "M18: WeRead purge still follows a planted symlink or uses root rm -rf"

# -- R13 / M19: build-release allowlist + untracked-file refusal
d_r13=1
grep -qF 'umtprd|e2fsck|mke2fs|resize2fs) echo "$LEGACY_DIR/bin/$name"' "$BR" || d_r13=0
if grep -qF 'fbink|umtprd' "$BR"; then d_r13=0; fi
grep -qF 'ALLOW_DIRTY' "$BR" || d_r13=0
grep -qF 'status --porcelain --ignored -- host/kobo/boot host/kobo/models host/kobo/koplugin host/kobo/nm' "$BR" || d_r13=0
grep -qF '$1 == "??" || $1 == "!!"' "$BR" || d_r13=0
[ "$d_r13" = 1 ] && ok "R13/M19: legacy bin allowlist is only umtprd/e2fsck/mke2fs/resize2fs; untracked/ignored Kobo files abort release builds" \
    || fail "R13/M19: build-release still falls back to arbitrary PW6 binaries or ignores untracked/ignored files"

# -- M23 / R13: quoted cc_arm, hardened strip_elf, clean outputs, REQUIRE_SO guard
d_m23=1
grep -qF 'cc_arm() { "$ZIG" cc -target arm-linux-musleabihf -mcpu=cortex_a9 -mfpu=neon -static -O2 -Wall -ffile-prefix-map="$TOP"=. -ffile-prefix-map="$FBINK_DIR"=third_party/fbink -fdebug-compilation-dir=. "$@"; }' "$D_BUILDBIN" || d_m23=0
grep -qF 'strip_elf() {' "$D_BUILDBIN" || d_m23=0
grep -qF '_se_mode=$1' "$D_BUILDBIN" || d_m23=0
grep -qF '_se_f=$2' "$D_BUILDBIN" || d_m23=0
grep -qF 'rm -f "$_se_f.strip" "$_se_f"' "$D_BUILDBIN" || d_m23=0
grep -qF 'strip_elf --strip-all "$OUT/veradroid-epd"' "$D_BUILDBIN" || d_m23=0
grep -qF 'strip_elf --strip-all "$OUT/libkobo_madvise.so"' "$D_BUILDBIN" || d_m23=0
grep -qF '__ARM_NEON' "$D_BUILDBIN" || d_m23=0
grep -qF '#error NEON missing' "$D_BUILDBIN" || d_m23=0
if grep -qF '$CC' "$D_BUILDBIN"; then d_m23=0; fi
grep -qF 'CLEAN_OUT' "$D_BUILDBIN" || d_m23=0
grep -qF 'rm -f "$OUT/veradroid-epd"' "$D_BUILDBIN" || d_m23=0
grep -qF 'REQUIRE_SO' "$D_BUILDBIN" || d_m23=0
grep -qF 'refusing CLEAN_OUT=1 outside' "$D_BUILDBIN" || d_m23=0
[ "$d_m23" = 1 ] && ok "M23/R13: build-kobo-bin uses quoted cc_arm() with source/comp-dir maps and fail-closed strip_elf(), removes stale outputs/CLEAN_OUT and fails on REQUIRE_SO without BIONIC_LIBC" \
    || fail "M23/R13: build-kobo-bin still word-splits \$CC, keeps stale outputs, or lacks the hardened strip_elf()"

# -- R14: only the optional NickelMenu copy is error-tolerant and paths are quoted
d_r14=1
grep -qF '{ [ ! -d /mnt/onboard/.adds/nm ] || cp -f \"$REMOTE_VD/nm/veradroid_libra2_dev\"' "$D_DEPLOY" || d_r14=0
grep -qF 'chmod 755 \"$REMOTE_VD/bin/\"* \"$REMOTE_VD/boot/\"*.sh' "$D_DEPLOY" || d_r14=0
if grep -qF '|| true && chmod' "$D_DEPLOY"; then d_r14=0; fi
[ "$d_r14" = 1 ] && ok "R14: deploy-kobo.sh only tolerates a missing NickelMenu dir; tar/cp/chmod failures are no longer swallowed" \
    || fail "R14: deploy-kobo.sh still wraps the whole remote command in || true"

# -- M20 / M21: offline chroot dex2oat and space-separated --base= extraction
d_m20=1
grep -qF 'chroot "$R" /system/bin/dex2oat "$@"' "$D_BOOTNODEBUG" || d_m20=0
grep -qF 'DEX2OAT_MODE=chroot' "$D_BOOTNODEBUG" || d_m20=0
grep -qF 'offline root $R has no executable /system/bin/dex2oat' "$D_BOOTNODEBUG" || d_m20=0
grep -qF 'mount -t proc proc "$R/proc"' "$D_BOOTNODEBUG" || d_m20=0
grep -qF 'mount --bind /dev "$R/dev"' "$D_BOOTNODEBUG" || d_m20=0
grep -qF 'mount --bind "$SYS/data" "$R/data"' "$D_BOOTNODEBUG" || d_m20=0
grep -qF 'MOUNTED_DATA' "$D_BOOTNODEBUG" || d_m20=0
grep -qF 'umount "$R/data"' "$D_BOOTNODEBUG" || d_m20=0
grep -qF '"$R$SRC_DIR/$sj.jar"' "$D_BOOTNODEBUG" || d_m20=0
grep -qF 'offline_mount_cleanup()' "$D_BOOTNODEBUG" || d_m20=0
grep -qF 'offline_mount_cleanup; rm -rf "$OUT_NEW"' "$D_BOOTNODEBUG" || d_m20=0
grep -qF "tr '\\0 ' '\\n\\n'" "$D_BOOTNODEBUG" || d_m20=0
[ "$d_m20" = 1 ] && ok "M20/M21: offline compile-boot-nodebug chroots to dex2oat (or fails clearly) and splits space-separated cmdlines for --base=" \
    || fail "M20/M21: offline dex2oat path or --base= extraction still wrong"

# -- M20/R3 behavioural: offline chroot cleanup unmounts only the mounts it created
check_d_offline_umount() (
    set +eu
    BD=$T/bd-umount; rm -rf "$BD"; mkdir -p "$BD/r" || exit 1
    R=$BD/r
    eval "$(awk '/^offline_mount_cleanup\(\) \{/{f=1} f{print} f&&/^}$/{exit}' "$D_BOOTNODEBUG")"
    umount() { printf '%s\n' "$1" >> "$BD/umounts"; return 0; }
    : > "$BD/umounts"
    MOUNTED_DATA=1; MOUNTED_DEV=0; MOUNTED_PROC=1
    offline_mount_cleanup
    grep -qx "$R/data" "$BD/umounts" || exit 1
    grep -qx "$R/proc" "$BD/umounts" || exit 1
    grep -qx "$R/dev" "$BD/umounts" && exit 1
    : > "$BD/umounts"
    MOUNTED_DATA=0; MOUNTED_DEV=1; MOUNTED_PROC=0
    offline_mount_cleanup
    grep -qx "$R/dev" "$BD/umounts" || exit 1
    grep -qx "$R/data" "$BD/umounts" && exit 1
    grep -qx "$R/proc" "$BD/umounts" && exit 1
    exit 0
)
if check_d_offline_umount; then
    ok "M20 fixture: offline chroot cleanup unmounts only data/dev/proc mounts it created"
else
    fail "M20 fixture: offline chroot cleanup unmounts a pre-existing mount or misses its own"
fi

# -- M22 / M23: exact WeRead process match and Android-7.1 javac/D8
d_m22=1
grep -qF '$NF == "com.tencent.weread.eink"' "$D_WRPROF" || d_m22=0
if grep -qF 'grep "com\.tencent\.weread\.eink"' "$D_WRPROF"; then d_m22=0; fi
grep -qF -- '-source 1.8 -target 1.8 -bootclasspath "$ANDROID_JAR"' "$D_WROPT" || d_m22=0
grep -qF 'D8 --release --min-api 25' "$D_WROPT" || d_m22=0
[ "$d_m22" = 1 ] && ok "M22/M23: SIGUSR1 matches only the exact WeRead process; build-weread-opt uses Android bootclasspath + D8 --release" \
    || fail "M22/M23: :seg can still receive SIGUSR1 or javac/D8 target the wrong runtime"

# -- R13 behavioural: arbitrary binaries may not silently come from the PW6 LEGACY_DIR
check_d_find_bin() (
    set +eu
    BD=$T/bd-findbin; rm -rf "$BD"
    mkdir -p "$BD/bin" "$BD/extra" "$BD/legacy/bin" || exit 1
    : > "$BD/legacy/bin/fbink"; : > "$BD/legacy/bin/umtprd"; : > "$BD/legacy/bin/veradroid-epd"
    BIN_DIR=$BD/bin; EXTRA_BIN_DIR=$BD/extra; LEGACY_DIR=$BD/legacy
    eval "$(awk '/^find_bin\(\) \{/{f=1} f{print} f&&/^}$/{exit}' "$BR")"
    [ "$(find_bin umtprd)" = "$BD/legacy/bin/umtprd" ] || exit 1
    find_bin fbink >/dev/null 2>&1 && exit 1
    find_bin veradroid-epd >/dev/null 2>&1 && exit 1
    exit 0
)
if check_d_find_bin; then
    ok "R13 fixture: find_bin allows umtprd from LEGACY_DIR but rejects fbink/veradroid-epd"
else
    fail "R13 fixture: find_bin accepted a Kobo-specific binary from LEGACY_DIR"
fi

# -- M23 nit behavioural: CLEAN_OUT may delete only below $TOP/build
check_d_clean_guard() (
    set +eu
    BD=$T/bd-clean; rm -rf "$BD"; mkdir -p "$BD/fbink" || exit 1
    : > "$BD/fbink/fbink.c"
    printf '#!/bin/sh\nexit 0\n' > "$BD/true"; chmod 755 "$BD/true"
    TRUECMD=$BD/true
    CLEAN_OUT=1 ZIG=$TRUECMD FBINK_DIR=$BD/fbink \
        sh "$D_BUILDBIN" "$BD/outside" >"$BD/out" 2>"$BD/err"
    [ $? -eq 2 ] || exit 1
    grep -q 'refusing CLEAN_OUT=1 outside' "$BD/err" || exit 1
    [ ! -e "$BD/outside" ] || exit 1
    CLEAN_OUT=1 ZIG=$TRUECMD FBINK_DIR=$BD/fbink \
        sh "$D_BUILDBIN" "$TOP/build" >"$BD/out2" 2>"$BD/err2"
    [ $? -eq 2 ] || exit 1
    grep -q 'refusing CLEAN_OUT=1 outside' "$BD/err2" || exit 1
    exit 0
)
if check_d_clean_guard; then
    ok "M23 fixture: CLEAN_OUT=1 refuses paths outside \$TOP/build (and build/ itself)"
else
    fail "M23 fixture: CLEAN_OUT=1 can delete outside \$TOP/build"
fi

# -- M19 behavioural: untracked files abort before staging, ALLOW_DIRTY=1 bypasses
check_d_dirty() (
    set +eu
    BD=$T/bd-dirty; rm -rf "$BD"; mkdir -p "$BD/fakebin" || exit 1
    export BD
    cat > "$BD/fakebin/git" <<'GEOF'
#!/bin/sh
[ "$1" = "-C" ] && shift 2
case "$1" in
    rev-parse) exit 0 ;;
    status) cat "$BD/status" 2>/dev/null ;;
esac
exit 0
GEOF
    chmod 755 "$BD/fakebin/git" || exit 1
    printf '?? host/kobo/boot/scratch.tmp\n' > "$BD/status"
    PATH=$BD/fakebin:$PATH ALLOW_DEV=1 sh "$BR" >"$BD/out" 2>"$BD/err" && exit 1
    grep -q 'refusing to package untracked or gitignored files' "$BD/err" || exit 1
    printf '!! host/kobo/boot/scratch.log\n' > "$BD/status"
    PATH=$BD/fakebin:$PATH ALLOW_DEV=1 sh "$BR" >"$BD/out-ignored" 2>"$BD/err-ignored" && exit 1
    grep -q 'refusing to package untracked or gitignored files' "$BD/err-ignored" || exit 1
    PATH=$BD/fakebin:$PATH ALLOW_DEV=1 ALLOW_DIRTY=1 sh "$BR" >"$BD/out2" 2>"$BD/err2" && exit 1
    grep -q 'LEGACY_DIR' "$BD/err2" || exit 1
    grep -q 'refusing to package' "$BD/err2" && exit 1
    exit 0
)
if check_d_dirty; then
    ok "M19 fixture: untracked AND gitignored Kobo files abort release staging; ALLOW_DIRTY=1 bypasses"
else
    fail "M19 fixture: untracked-file refusal or ALLOW_DIRTY bypass is broken"
fi

# -- M3 behavioural: contention writes busy and the lock is released on subshell exit
check_d_wrmaint_lock() (
    set +eu
    BD=$T/bd-wrmaint; rm -rf "$BD"; mkdir -p "$BD/w" "$BD/x/ctl" || exit 1
    W=$BD/w; X=$BD/x
    eval "$(awk '/^wrmaint_cmd\(\) \{/{f=1} f{print} f&&/^}$/{exit}' "$D_CMD")"
    eval "$(awk '/^pid_lock_acquire\(\) \{/{f=1} f{print} f&&/^}$/{exit}' "$D_COMB")"
    eval "$(awk '/^pid_lock_release\(\) \(/{f=1} f{print} f&&/^\)$/{exit}' "$D_COMB")"
    wrmaint_result() {
        printf 'request=%s\nstate=%s\n' "$2" "$3" > "$X/ctl/wrmaint.$1.result"
        cp "$X/ctl/wrmaint.$1.result" "$BD/result"
    }
    put_result() {
        printf 'request=%s\nstate=%s\n' "$1" "$2" > "$X/ctl/wrmaint.wal.result"
        cp "$X/ctl/wrmaint.wal.result" "$BD/result"
    }
    wrmaint_status() { :; }
    wrmaint_clean() { :; }
    wrmaint_profile() { :; }
    numeric() { case "$1" in ''|*[!0-9]*) return 1 ;; esac; }
    # macOS has no /proc/PID/stat; use kill -0 so the live-contention assertion is meaningful here.
    pid_alive() { case "$1" in ''|0|*[!0-9]*) return 1 ;; esac; kill -0 "$1" 2>/dev/null; }
    sleep 300 >/dev/null 2>&1 & holder=$!
    trap '[ -n "${holder:-}" ] && kill "$holder" 2>/dev/null || true' EXIT
    mkdir -p "$W/wrmaint.wal.lock" || exit 1
    printf '%s\n' "$holder" > "$W/wrmaint.wal.lock/pid" || exit 1
    # Contention must never clobber the active worker's running receipt.
    put_result 7 running
    wrmaint_cmd "wal 7" || exit 1
    grep -q '^request=7$' "$BD/result" || exit 1
    grep -q '^state=running$' "$BD/result" || exit 1
    # ...but a finished/stale result is replaced by busy.
    put_result 7 complete
    wrmaint_cmd "wal 8" || exit 1
    [ "$(cat "$BD/result")" = "request=8
state=busy" ] || exit 1
    kill "$holder" 2>/dev/null; wait "$holder" 2>/dev/null
    holder=
    trap - EXIT
    rm -rf "$W/wrmaint.wal.lock"
    ( wrmaint_cmd "wal 9" ) >/dev/null 2>&1
    [ ! -e "$W/wrmaint.wal.lock" ] || exit 1
    # A crashed worker leaves a lock whose pid is dead: retry >= 2 must reclaim it
    # on the first call instead of reporting busy until the web UI times out.
    sh -c 'exit 0' & stale=$!
    wait "$stale" 2>/dev/null
    mkdir -p "$W/wrmaint.wal.lock" || exit 1
    printf '%s\n' "$stale" > "$W/wrmaint.wal.lock/pid" || exit 1
    ( wrmaint_cmd "wal 10" ) >/dev/null 2>&1
    [ "$(cat "$BD/result")" != busy ] || exit 1
    [ ! -e "$W/wrmaint.wal.lock" ] || exit 1
    # TERM before the final receipt: EXIT trap must publish failed and release the lock.
    wrmaint_clean() { while :; do sleep 0.2; done; }
    ( wrmaint_cmd "wal 11" ) & worker=$!
    i=0
    while ! grep -q '^state=running$' "$BD/result" 2>/dev/null; do
        i=$((i + 1)); [ "$i" -lt 50 ] || exit 1
        sleep 0.1
    done
    kill -TERM "$worker" 2>/dev/null
    wait "$worker" 2>/dev/null
    grep -q '^state=failed$' "$BD/result" || exit 1
    [ ! -e "$W/wrmaint.wal.lock" ] || exit 1
    exit 0
)
if check_d_wrmaint_lock; then
    ok "M3 fixture: busy/running contention, stale-lock reclaim, and TERM-kill failed receipt + lock release"
else
    fail "M3 fixture: wrmaint contention, stale reclaim, TERM failed receipt or lock release is broken"
fi

# -- M18 behavioural: symlinked WeRead dir/file cannot escape the purge
check_d_purge() (
    set +eu
    BD=$(CDPATH= cd -- "$T" && pwd -P)/bd-purge; rm -rf "$BD"
    mkdir -p "$BD/sys/data/data/com.tencent.weread.eink/cache/downloader" "$BD/out" || exit 1
    SYS=$BD/sys
    eval "$(awk '/^wr_purge_entry\(\) \{/{f=1} f{print} f&&/^}$/{exit}' "$D_CONTAINER")"
    eval "$(awk '/^wr_purge_files\(\) \{/{f=1} f{print} f&&/^}$/{exit}' "$D_CONTAINER")"
    . "$D_COMB" || exit 1
    : > "$BD/sys/data/data/com.tencent.weread.eink/cache/downloader/a.apk"
    ln -s "$BD/out" "$BD/sys/data/data/com.tencent.weread.eink/cache/downloader/evil.apk"
    : > "$BD/out/keep"
    wr_purge_files "$SYS" "data/data/com.tencent.weread.eink/cache/downloader" '*.apk'
    [ ! -e "$BD/sys/data/data/com.tencent.weread.eink/cache/downloader/a.apk" ] || exit 1
    [ -f "$BD/out/keep" ] || exit 1
    rm -rf "$BD/sys/data/data/com.tencent.weread.eink/cache"
    ln -s "$BD/out" "$BD/sys/data/data/com.tencent.weread.eink/cache"
    : > "$BD/out/victim.apk"
    wr_purge_files "$SYS" "data/data/com.tencent.weread.eink/cache/downloader" '*.apk'
    [ -f "$BD/out/victim.apk" ] || exit 1
    # Per-account WeRead KV store must be purged without a doubled data/data path.
    mkdir -p "$BD/sys/data/data/com.tencent.weread.eink/databases/12345/kv" || exit 1
    : > "$BD/sys/data/data/com.tencent.weread.eink/databases/12345/kv/KVAppUpdate"
    wr_purge_files "$SYS" "data/data/com.tencent.weread.eink/databases/12345/kv" 'KVAppUpdate*'
    [ ! -e "$BD/sys/data/data/com.tencent.weread.eink/databases/12345/kv/KVAppUpdate" ] || exit 1
    # Run the real container_start block (not a copy): a doubled data/data prefix
    # made this glob miss the per-account KV stores entirely.
    : > "$BD/sys/data/data/com.tencent.weread.eink/databases/12345/kv/KVAppUpdate"
    eval "$(awk '/^    wr_app=data\/data\/com.tencent.weread.eink$/{f=1} f{print} f&&/^    done$/{exit}' "$D_CONTAINER")"
    [ ! -e "$BD/sys/data/data/com.tencent.weread.eink/databases/12345/kv/KVAppUpdate" ] || exit 1
    # Real nested dirs are emptied and rmdir'd; a symlinked subdir is unlinked, never followed.
    WRD=$BD/sys/data/data/com.tencent.weread.eink
    mkdir -p "$WRD/files/BusReport/backup/rep1" "$BD/out2" || exit 1
    : > "$WRD/files/BusReport/backup/rep1/report.txt"
    ln -s "$BD/out2" "$WRD/files/BusReport/evil"
    : > "$BD/out2/keep"
    wr_purge_files "$SYS" "data/data/com.tencent.weread.eink/files/BusReport" '*'
    [ ! -e "$WRD/files/BusReport/backup/rep1/report.txt" ] || exit 1
    [ ! -d "$WRD/files/BusReport/backup/rep1" ] || exit 1
    [ ! -e "$WRD/files/BusReport/evil" ] || exit 1
    [ -f "$BD/out2/keep" ] || exit 1
    # wrmaint_clean must use the same safe helper for its WeRead spool dirs.
    eval "$(awk '/^wrmaint_clean\(\) \{/{f=1} f{print} f&&/^}$/{exit}' "$D_CMD")"
    t() { :; }
    adb_sh() { return 0; }
    rm -f "$WRD/cache"   # the earlier symlink fixture must not shadow the real cache dir
    mkdir -p "$WRD/files/log" "$WRD/cache/downloader" || exit 1
    : > "$WRD/files/log/old.log"
    : > "$WRD/cache/downloader/a.zip"
    wrmaint_clean || exit 1
    [ ! -e "$WRD/files/log/old.log" ] || exit 1
    [ ! -e "$WRD/cache/downloader/a.zip" ] || exit 1
    exit 0
)
if check_d_purge; then
    ok "M18 fixture: nested BusReport dirs purged, symlinks never followed, wrmaint_clean safe"
else
    fail "M18 fixture: WeRead purge followed a planted symlink outside the data dir"
fi

# -- M21 behavioural: NUL and space separated boot.oat cmdlines both yield --base=
check_d_base() (
    set +eu
    BD=$T/bd-base; rm -rf "$BD"; mkdir -p "$BD" || exit 1
    printf '\0--base=0x11111111\0--instruction-set=arm\0' > "$BD/oat-nul"
    printf ' --base=0x22222222 --instruction-set=arm' > "$BD/oat-space"
    get_base() { dd if="$1" bs=8192 count=1 2>/dev/null | tr '\0 ' '\n\n' | grep -a '^--base=' | head -n 1; }
    [ "$(get_base "$BD/oat-nul")" = '--base=0x11111111' ] || exit 1
    [ "$(get_base "$BD/oat-space")" = '--base=0x22222222' ] || exit 1
    exit 0
)
if check_d_base; then
    ok "M21 fixture: NUL- and space-separated boot.oat cmdlines both extract --base="
else
    fail "M21 fixture: space-separated boot.oat cmdline does not yield --base="
fi

# -- R12 JVM: numeric internal sentinels become spaces in visible text
D_JAVAC=${JAVAC:-}
if [ -z "$D_JAVAC" ] || ! "$D_JAVAC" -version >/dev/null 2>&1; then
    D_JAVAC=$TOP/build/tools/jdk17/Contents/Home/bin/javac
fi
if [ -z "$D_JAVAC" ] || ! "$D_JAVAC" -version >/dev/null 2>&1; then
    D_JAVAC=$(command -v javac 2>/dev/null || true)
    if [ -n "$D_JAVAC" ] && ! "$D_JAVAC" -version >/dev/null 2>&1; then D_JAVAC=; fi
fi
D_JAVA=${JAVA:-}
if [ -z "$D_JAVA" ] || ! "$D_JAVA" -version >/dev/null 2>&1; then
    D_JAVA=$TOP/build/tools/jdk17/Contents/Home/bin/java
fi
if [ -z "$D_JAVA" ] || ! "$D_JAVA" -version >/dev/null 2>&1; then
    D_JAVA=$(command -v java 2>/dev/null || true)
    if [ -n "$D_JAVA" ] && ! "$D_JAVA" -version >/dev/null 2>&1; then D_JAVA=; fi
fi
if [ -x "$D_JAVAC" ] && [ -x "$D_JAVA" ]; then
    check_d_epub_entities() (
        set +eu
        BD=$T/bd-epub; rm -rf "$BD"; mkdir -p "$BD/com/veradroid/home" || exit 1
        cat > "$BD/com/veradroid/home/EpubEntityT.java" <<'JEOF'
package com.veradroid.home;
public class EpubEntityT {
    public static void main(String[] a) {
        String s = Epub.htmlToText("a&#xE000;b&#xE001;c&#xFFFC;d");
        if (!"a b c d".equals(s)) { System.err.println("got: " + s); System.exit(1); }
    }
}
JEOF
        "$D_JAVAC" -encoding UTF-8 -nowarn -d "$BD" "$D_EPUB" "$VH/Mobi.java" "$BD/com/veradroid/home/EpubEntityT.java" 2>"$BD/javac.err" || exit 1
        "$D_JAVA" -cp "$BD" com.veradroid.home.EpubEntityT 2>"$BD/run.err" || exit 1
        exit 0
    )
    if check_d_epub_entities; then
        ok "R12 JVM: &#xE000;/&#xE001;/&#xFFFC; decode to spaces, never to internal sentinels"
    else
        fail "R12 JVM: numeric internal sentinel was emitted into visible EPUB text"
    fi
else
    skip "R12 JVM skipped (host javac/java not available)"
fi

# -- M1: true release build -> localupdate install (1.3.0-dev -> 1.3.0) -> same-version skip (3)
if [ -n "${A_ZIG:-}" ] && [ -x "${A_ZIG:-/nonexistent}" ] && [ -x "${A:-/nonexistent}/vdsign-host" ] &&
    [ -f "${A:-/nonexistent}/key1" ] && command -v zip >/dev/null 2>&1 && command -v unzip >/dev/null 2>&1 &&
    command -v sha256sum >/dev/null 2>&1; then
    check_d_release_e2e() (
        set +eu
        BD=$T/bd-release; rm -rf "$BD"
        R=$BD/repo
        mkdir -p "$R/tools/kobo" "$R/host/kobo/boot" "$R/host/kobo/models" "$R/host/kobo/koplugin" "$R/host/kobo/nm" || exit 1
        cp "$BR" "$R/tools/kobo/" || exit 1
        cp "$TOP/tools/kobo/weread-speed-profile.sh" "$TOP/tools/kobo/compile-boot-nodebug.sh" "$R/tools/kobo/" || exit 1
        cp "$TOP/host/kobo/VERSION" "$TOP/host/kobo/install.sh" "$TOP/host/kobo/launch.sh" "$R/host/kobo/" || exit 1
        cp -a "$TOP/host/kobo/boot/." "$R/host/kobo/boot/" || exit 1
        cp -a "$TOP/host/kobo/models/." "$R/host/kobo/models/" || exit 1
        cp -a "$TOP/host/kobo/koplugin/." "$R/host/kobo/koplugin/" || exit 1
        cp -a "$TOP/host/kobo/nm/." "$R/host/kobo/nm/" || exit 1
        printf '1.3.0-kobo-libra2\n' > "$R/host/kobo/VERSION" || exit 1
        cp "$A/key1.pub" "$R/host/kobo/boot/release.pub" || exit 1
        B=$BD/bin; mkdir -p "$B" || exit 1
        req=$(awk '/^REQ_BINS="$/,/^"$/' "$R/tools/kobo/build-release.sh" | sed '1d;$d') || exit 1
        for x in $req; do printf 'stub\n' > "$B/$x" || exit 1; done
        # audit_stage expands every .apk/.jar and fails closed on a non-zip payload,
        # so the fake archives must be valid (deflated) zip containers.
        python3 - "$B" <<'PY' || exit 1
import os
import sys
import zipfile

for name in ("VeraHome.apk", "VeraIME.apk",
             "kobo-weread-opt.jar", "ethernet-service-wifi.jar"):
    with zipfile.ZipFile(os.path.join(sys.argv[1], name), "w", zipfile.ZIP_DEFLATED) as z:
        z.writestr("stub.txt", "stub\n")
PY
        cp "$A/vdsign-host" "$B/vdsign" || exit 1
        chmod 755 "$B"/* 2>/dev/null
        L=$BD/legacy; mkdir -p "$L/user0" "$L/fonts" "$L/bin" "$BD/empty" || exit 1
        tar -czf "$L/rootfs.tar.gz" -C "$BD/empty" . || exit 1
        printf '<settings/>\n' > "$L/user0.xml"; printf '<settings/>\n' > "$L/user0/settings.xml"
        K=$BD/kmod; mkdir -p "$K/4.1.15-00868-g58a2758be07" || exit 1
        : > "$K/4.1.15-00868-g58a2758be07/x.ko"
        ALLOW_DEV=1 ALLOW_DIRTY=1 SIGN_KEY="$A/key1" VDSIGN_HOST="$A/vdsign-host" \
            BIN_DIR="$B" LEGACY_DIR="$L" KMOD_DIR="$K" \
            sh "$R/tools/kobo/build-release.sh" "$BD/dist" >"$BD/build.log" 2>&1 || exit 1
        [ -f "$BD/dist/Veradroid-Libra2-1.3.0-upgrade.zip" ] || exit 1
        VD=$BD/vd; mkdir -p "$VD/boot" "$VD/bin" "$VD/update" "$VD/logs" "$BD/w" || exit 1
        cp -a "$R/host/kobo/boot/." "$VD/boot/" || exit 1
        printf '1.3.0-dev-kobo-libra2\n' > "$VD/VERSION" || exit 1
        cp "$A/vdsign-host" "$VD/bin/vdsign"; chmod 755 "$VD/bin/vdsign" || exit 1
        sed "s#^W=/tmp/veradroid#W=$BD/w#" "$VD/boot/lib/localupdate.sh" > "$BD/localupdate-run.sh" || exit 1
        cat > "$BD/run-localupdate.sh" <<'LEOF'
#!/bin/sh
BD=$1; shift
stat() { if [ "$1" = "-c" ] && [ "$2" = "%s" ]; then wc -c < "$3" | tr -d ' '; else command stat "$@"; fi; }
. "$BD/localupdate-run.sh"
LEOF
        chmod 755 "$BD/run-localupdate.sh"
        cp "$BD/dist/Veradroid-Libra2-1.3.0-upgrade.zip" "$VD/update/" || exit 1
        ( cd "$BD" && VD="$VD" sh "$BD/run-localupdate.sh" "$BD" install --quiet ) >/dev/null 2>&1 || exit 1
        [ "$(cat "$VD/VERSION")" = '1.3.0-kobo-libra2' ] || exit 1
        grep -q '^result=ok$' "$VD/update/result.txt" 2>/dev/null || exit 1
        cp "$BD/dist/Veradroid-Libra2-1.3.0-upgrade.zip" "$VD/update/" || exit 1
        ( cd "$BD" && VD="$VD" sh "$BD/run-localupdate.sh" "$BD" install --quiet ) >/dev/null 2>&1
        [ $? -eq 3 ] || exit 1
        grep -q '^result=skipped$' "$VD/update/result.txt" 2>/dev/null || exit 1
        exit 0
    )
    if check_d_release_e2e; then
        ok "M1 E2E: build-release.sh produces a signed 1.3.0 package that upgrades 1.3.0-dev; re-running it skips with exit 3"
    else
        fail "M1 E2E: signed build-release package did not install or same-version re-run did not skip (rc/3)"
    fi
else
    skip "M1 E2E skipped (Zig/vdsign/zip/unzip/sha256sum not available)"
fi

# 9. Release version bump: only the -kobo-* platform suffix is stripped and the
#    -dev pre-release tag is still preserved by the normalizers.
A_VER=$(cat "$TOP/host/kobo/VERSION")
if [ "$A_VER" = "1.3.2-kobo-libra2" ] &&
    [ "$(printf '%s' "$A_VER" | sed 's/-kobo-.*$//')" = "1.3.2" ] &&
    [ "$(norm_ver "$A_VER")" = "1.3.2" ] &&
    [ "$(norm_ver 1.3.0-dev-kobo-libra2)" = "1.3.0-dev" ] &&
    grep -Fq 'android:versionCode="132"' "$TOP/android/packages/VeraHome/AndroidManifest.xml" &&
    grep -Fq 'android:versionName="1.3.2"' "$TOP/android/packages/VeraHome/AndroidManifest.xml"; then
    ok "release version bumped to 1.3.2 (manifest versionCode 132; -dev pre-release still normalized)"
else
    fail "release version bump missing or pre-release tag truncated (host/kobo/VERSION or VeraHome AndroidManifest.xml)"
fi

# Step 1 performance optimizations: press-immediate physical page keys + zero-fork
# poke, ART "Jit thread pool" nice 12, NEON zero/solid-mask glyph fast paths,
# ext4 commit=30 + relaxed VM dirty writeback, and SQLite 3.9 PRAGMA cleanup.
VIN1=$TOP/input/legacy/vinput.c
MADV1=$TOP/tools/kobo/libkobo_madvise.c
CONF1=$TOP/host/kobo/models/libra2.conf
COMMON1=$TOP/host/kobo/boot/lib/common.sh
MEM1=$TOP/host/kobo/boot/lib/memory.sh
SET1=$TOP/host/kobo/boot/lib/settings.sh
CTR1=$TOP/host/kobo/boot/lib/container.sh
CMD1=$TOP/host/kobo/boot/lib/cmd.sh
AFTER1=$TOP/host/kobo/boot/lib/afterboot.sh

poke_outside=$(awk '
    /^static void do_poke\(void\)/ { in_poke = 1 }
    in_poke && /^}/ { in_poke = 0; next }
    !in_poke && /action\("poke", NULL\)/ { print NR }
' "$VIN1")
safe_actions=$(awk '/^static int pk_long_safe_on_press\(const char \*act\)/,/^}/' "$VIN1")
if grep -qE '^static int KEY_SEND_ON_PRESS = 1;' "$VIN1" \
    && grep -qF 'int send = key->deadline != 0 && !key->sent_on_press;' "$VIN1" \
    && grep -qF 'if (KEY_SEND_ON_PRESS && pk_long_safe_on_press(act))' "$VIN1" \
    && grep -qF 'if (!TOUCH_STAMP && !TOUCH_STAMP2) do_poke();' "$VIN1" \
    && grep -qF 'if (TOUCH_STAMP || TOUCH_STAMP2) { touch_stamps(); return; }' "$VIN1" \
    && grep -qF 'key->sent_on_press = 1;' "$VIN1" \
    && [ -z "$poke_outside" ] \
    && printf '%s\n' "$safe_actions" | grep -qF '"clear"' \
    && ! printf '%s\n' "$safe_actions" | grep -qE '"(back|panel|home|switch|kindle|sleep|screenshot|wifi|frontlight|invert)"'; then
    ok "Step 1: page-key press-immediate limited to clear only + zero-fork do_poke()"
else
    fail "Step 1: KEY_SEND_ON_PRESS/sent_on_press/pk_long_safe_on_press/do_poke() wiring wrong"
fi

check_step1_pk_actions() (
    set +eu
    {
        printf '%s\n' '#include <stdio.h>' '#include <string.h>' ''
        awk '/^static int pk_long_safe_on_press\(const char \*act\)/,/^}/' "$VIN1" || exit 1
        cat <<'C'

int main(void)
{
    static const char *const safe_actions[] = { "clear" };
    static const char *const unsafe_actions[] = {
        "invert", "back", "panel", "home", "switch", "frontlight", "light+", "light-",
        "screenshot", "wifi", "sleep", "kindle", "none", "", "unknown", "Clear", "clear "
    };
    for (unsigned i = 0; i < sizeof(safe_actions) / sizeof(*safe_actions); i++)
        if (!pk_long_safe_on_press(safe_actions[i])) return 1;
    for (unsigned i = 0; i < sizeof(unsafe_actions) / sizeof(*unsafe_actions); i++)
        if (pk_long_safe_on_press(unsafe_actions[i])) return 2;
    return 0;
}
C
    } > "$T/pk-actions.c" || exit 1
    "$HOST_CC" -std=c99 -Wall -Wextra -Werror "$T/pk-actions.c" -o "$T/pk-actions" &&
        "$T/pk-actions"
)
if [ -n "$HOST_CC" ]; then
    if check_step1_pk_actions; then
        ok "Step 1 unit: pk_long_safe_on_press() accepts clear only"
    else
        fail "Step 1 unit: pk_long_safe_on_press() rejected clear or accepted invert/another action"
    fi
else
    skip "Step 1 unit: pk_long_safe_on_press() skipped (host C compiler not available)"
fi

jit_nice=$(awk '/^static void tune_weread_threads\(void\)/,/^}/' "$MADV1" | awk '
    /str_starts\(comm, "Jit thread pool"\)/ { found = 1 }
    found && /setpriority\(PRIO_PROCESS, tid, -?[0-9]+\)/ {
        s = $0
        sub(/.*setpriority\(PRIO_PROCESS, tid, /, "", s)
        sub(/\).*/, "", s)
        print s
        exit
    }')
zero_skips=$(grep -cF 'if ((m0 | m1) == 0u) continue;' "$MADV1" || true)
neon_loads=$(grep -cF 'vld1_u8(mp);' "$MADV1" || true)
if [ "$jit_nice" = 10 ] \
    && grep -qF '"OkHttp|RxIoScheduler|RxComputation|WRLowPriorityPo|Jit thread pool|' "$MADV1" \
    && [ "${zero_skips:-0}" -ge 3 ] && [ "${neon_loads:-0}" -eq 3 ] \
    && ! grep -q 'vget_lane_u64' "$MADV1" \
    && grep -qF 'vst1q_u32(dst + x, pm_v)' "$MADV1" \
    && grep -qF 'vst1q_u16(dst + x, raw16_v)' "$MADV1" \
    && grep -qF 'm[41 + 8 + i] = 0xFF;' "$MADV1" \
    && grep -qF 'm[43 + 41 + 8 + i] = 0xFF;' "$MADV1"; then
    ok "Step 1: Jit thread pool nice 10 + ARM-core NEON mask fast paths with self-test runs"
else
    fail "Step 1: JIT priority or NEON fast-path/self-test mask wiring missing"
fi

# Live Kobo Android 7.1 runs Bugly-ThreadMon at nice 0: the old "BuglyThread"
# prefix never matched the hyphenated comm. Both spellings must stay demoted.
bugly_nice=$(awk '/^static void tune_weread_threads\(void\)/,/^}/' "$MADV1" | awk '
    /str_starts\(comm, "Bugly-"\)/ { found = 1 }
    found && /setpriority\(PRIO_PROCESS, tid, -?[0-9]+\)/ {
        s = $0
        sub(/.*setpriority\(PRIO_PROCESS, tid, /, "", s)
        sub(/\).*/, "", s)
        print s
        exit
    }')
if [ "$bugly_nice" = 19 ] \
    && grep -qF 'str_starts(comm, "Bugly-")' "$MADV1" \
    && grep -qF 'str_starts(comm, "BuglyThread")' "$MADV1" \
    && grep -qF '"autoflush|Bugly-|BuglyThread|' "$MADV1" \
    && grep -qF '|BUGLY_|' "$MADV1" \
    && grep -qF '|RMonitor|' "$MADV1" \
    && grep -qF '|Beacon|' "$MADV1" \
    && grep -qF '|TPNS|' "$MADV1"; then
    ok "Step 1: Bugly-/BuglyThread/BUGLY_/RMonitor/Beacon/TPNS demoted to nice 19"
else
    fail "Step 1: Bugly- (live comm) / BuglyThread nice 19 demotion missing"
fi

read_body=$(awk '/^settings_read\(\)/,/^}/' "$SET1")
pub_body=$(awk '/^settings_publish\(\)/,/^}/' "$SET1")
apply_body=$(awk '/^settings_apply\(\)/,/^}/' "$SET1")
# LOOP_COMMIT must NOT be readable from $SYS/settings.conf: that file lives inside
# the image loop_mount() is mounting, so the cold-boot value only comes from libra2.conf.
read_loop_commit=0
printf '%s\n' "$read_body" | grep -q 'LOOP_COMMIT' && read_loop_commit=1
if grep -qx 'VM_DIRTY_WRITEBACK_CS=1500' "$CONF1" \
    && grep -qx 'VM_DIRTY_EXPIRE_CS=3000' "$CONF1" \
    && grep -qx 'LOOP_COMMIT=30' "$CONF1" \
    && grep -qx 'KEY_SEND_ON_PRESS=1' "$CONF1" \
    && grep -q 'dirty_writeback_centisecs:VM_DIRTY_WRITEBACK_CS' "$MEM1" \
    && grep -q 'dirty_expire_centisecs:VM_DIRTY_EXPIRE_CS' "$MEM1" \
    && printf '%s\n' "$read_body" | grep -q 'VM_DIRTY_WRITEBACK_CS' \
    && printf '%s\n' "$read_body" | grep -q 'VM_DIRTY_EXPIRE_CS' \
    && [ "$read_loop_commit" = 0 ] \
    && printf '%s\n' "$read_body" | grep -q 'KEY_SEND_ON_PRESS' \
    && printf '%s\n' "$pub_body" | grep -q 'KEY_SEND_ON_PRESS' \
    && printf '%s\n' "$apply_body" | grep -q 'KEY_SEND_ON_PRESS' \
    && grep -qF 'echo "KEY_SEND_ON_PRESS=${KEY_SEND_ON_PRESS:-1}"' "$SET1" \
    && grep -qF '_lm_ext4_opt="$LOOPOPT,commit=$LOOP_COMMIT"' "$COMMON1" \
    && grep -qF 'mount -t ext4 -o loop,$_lm_ext4_opt' "$COMMON1" \
    && grep -qF 'mount -t ext2 -o $LOOPOPT' "$COMMON1" \
    && awk '/mount -t ext2/ { if ($0 ~ /commit=|_lm_ext4_opt/) bad = 1 } END { exit (bad ? 1 : 0) }' "$COMMON1"; then
    ok "Step 1: VM dirty writeback, loop commit=30 (ext4-only, cold-boot from libra2.conf) and KEY_SEND_ON_PRESS settings wired"
else
    fail "Step 1: VM_DIRTY_*/LOOP_COMMIT/KEY_SEND_ON_PRESS wiring or ext2 commit guard wrong"
fi

if ! grep -q 'PRAGMA optimize' "$CTR1" && ! grep -q 'PRAGMA optimize' "$CMD1" \
    && grep -q 'PRAGMA wal_checkpoint(TRUNCATE);' "$CTR1" \
    && grep -q 'PRAGMA wal_checkpoint(TRUNCATE);' "$CMD1"; then
    ok "Step 1: SQLite 3.9 PRAGMA optimize removed, WAL checkpoint kept"
else
    fail "Step 1: PRAGMA optimize still present or WAL checkpoint removed"
fi

# Android /init.rc rewrites vm.dirty_expire_centisecs=200 during container boot.
# tune_vm_reapply() must be wired after boot_completed and must not touch the
# saved pre-VeraDroid state files (tune_restore() still restores them).
reapply_body=$(awk '/^tune_vm_reapply\(\)/,/^}/' "$MEM1")
if printf '%s\n' "$reapply_body" | grep -q 'tune_vm_reapply' \
    && printf '%s\n' "$reapply_body" | grep -qF 't "vm: $k=$v (re-applied after init, was $cur)"' \
    && ! printf '%s\n' "$reapply_body" | grep -q '\.state' \
    && awk '/^[[:space:]]*lmk_tune[[:space:]]/{l=NR}
            /^[[:space:]]*proc_limit_apply[[:space:]]/{p=NR}
            /^[[:space:]]*tune_vm_reapply[[:space:]]/{r=NR}
            END{exit !(l && p && r && r>p)}' "$AFTER1"; then
    ok "Step 1: tune_vm_reapply wired after boot_completed and keeps vm.*.state intact"
else
    fail "Step 1: tune_vm_reapply missing from memory.sh/afterboot.sh or it touches vm.*.state"
fi

check_step1_vm_reapply() (
    set +eu
    D=$T/step1-vm; rm -rf "$D"; mkdir -p "$D/vm" "$D/w" || exit 1
    W=$D/w
    TUNE_VM="dirty_expire_centisecs:VM_DIRTY_EXPIRE_CS dirty_ratio:VM_DIRTY_RATIO"
    VM_DIRTY_EXPIRE_CS=3000
    VM_DIRTY_RATIO=8
    t() { printf '%s\n' "$*" >> "$D/log"; }
    # Only the /proc/sys/vm prefix is redirected; the function body itself is untouched.
    awk '/^tune_vm_reapply\(\)/,/^}/' "$MEM1" | sed "s#/proc/sys/vm#$D/vm#g" > "$D/reapply.sh" || exit 1
    . "$D/reapply.sh" || exit 1
    printf '200\n' > "$D/vm/dirty_expire_centisecs" || exit 1
    printf '8\n' > "$D/vm/dirty_ratio" || exit 1
    printf '500\n' > "$W/vm.dirty_expire_centisecs.state" || exit 1
    printf '20\n' > "$W/vm.dirty_ratio.state" || exit 1
    tune_vm_reapply || exit 1
    [ "$(cat "$D/vm/dirty_expire_centisecs")" = 3000 ] || exit 1
    [ "$(cat "$D/vm/dirty_ratio")" = 8 ] || exit 1
    [ "$(cat "$W/vm.dirty_expire_centisecs.state")" = 500 ] || exit 1
    [ "$(cat "$W/vm.dirty_ratio.state")" = 20 ] || exit 1
    grep -q 'dirty_expire_centisecs=3000 (re-applied after init, was 200)' "$D/log" || exit 1
    # Already-correct knobs are left alone: no rewrite, no log.
    : > "$D/log"
    tune_vm_reapply || exit 1
    [ ! -s "$D/log" ] || exit 1
    [ ! -e "$W/vm.dirty_background_ratio.state" ]
)
if check_step1_vm_reapply; then
    ok "Step 1 unit: tune_vm_reapply rewrites only changed vm knobs and preserves vm.*.state"
else
    fail "Step 1 unit: tune_vm_reapply behaviour or state-file preservation wrong"
fi

# Host-runnable behavioural unit tests for the production shell helpers.
check_step1_loop_mount() (
    set +eu
    D=$T/step1-loop; rm -rf "$D"; mkdir -p "$D/img" "$D/sys" || exit 1
    { echo 'LOOPOPT=rw,noatime'
      awk '/^loop_mount\(\)/,/^}/' "$COMMON1"; } > "$D/loop-mount.sh" || exit 1
    . "$D/loop-mount.sh" || exit 1
    mount() {
        printf '%s\n' "$*" >> "$D/mount.log"
        if [ "${FAIL_COMMIT:-0}" = 1 ]; then
            case "$*" in *commit=*) return 32 ;; esac
        fi
        return 0
    }
    losetup() { return 1; }

    : > "$D/mount.log"
    LOOP_COMMIT=30
    loop_mount "$D/img" "$D/sys" || exit 1
    [ "$(wc -l < "$D/mount.log" | tr -d ' ')" = 1 ] || exit 1
    grep -q -- '-o loop,rw,noatime,commit=30' "$D/mount.log" || exit 1

    # A kernel that rejects commit= must fall back to plain ext4 rw,noatime.
    : > "$D/mount.log"
    LOOP_COMMIT=30
    FAIL_COMMIT=1
    loop_mount "$D/img" "$D/sys" || exit 1
    FAIL_COMMIT=0
    [ "$(wc -l < "$D/mount.log" | tr -d ' ')" = 2 ] || exit 1
    sed -n '1p' "$D/mount.log" | grep -q 'commit=30' || exit 1
    sed -n '2p' "$D/mount.log" | grep -q 'commit=' && exit 1
    sed -n '2p' "$D/mount.log" | grep -q -- '-o loop,rw,noatime' || exit 1

    for bad in '' 0 abc 30x; do
        : > "$D/mount.log"
        LOOP_COMMIT=$bad
        loop_mount "$D/img" "$D/sys" || exit 1
        [ "$(wc -l < "$D/mount.log" | tr -d ' ')" = 1 ] || exit 1
        grep -q 'commit=' "$D/mount.log" && exit 1
    done
    exit 0
)
if check_step1_loop_mount; then
    ok "Step 1 unit: loop_mount adds ext4 commit=30, falls back without it, ignores bad values"
else
    fail "Step 1 unit: loop_mount commit= handling wrong"
fi

check_step1_settings() (
    set +eu
    . "$SET1" || exit 1
    D=$T/step1-settings; rm -rf "$D"; mkdir -p "$D/w" || exit 1
    W=$D/w
    printf '%s\n' 'KEY_SEND_ON_PRESS=0' 'LOOP_COMMIT=30' \
        'VM_DIRTY_WRITEBACK_CS=1500' 'VM_DIRTY_EXPIRE_CS=3000' > "$D/settings.conf" || exit 1
    KEY_SEND_ON_PRESS=1; LOOP_COMMIT=keepme; VM_DIRTY_WRITEBACK_CS=; VM_DIRTY_EXPIRE_CS=
    export KEY_SEND_ON_PRESS LOOP_COMMIT VM_DIRTY_WRITEBACK_CS VM_DIRTY_EXPIRE_CS
    settings_read "$D/settings.conf" || exit 1
    [ "$KEY_SEND_ON_PRESS" = 0 ] || exit 1
    # $SYS/settings.conf is inside the image being mounted, so LOOP_COMMIT must be
    # ignored here (cold boot takes it from libra2.conf) rather than half-applied.
    [ "$LOOP_COMMIT" = keepme ] || exit 1
    [ "$VM_DIRTY_WRITEBACK_CS" = 1500 ] || exit 1
    [ "$VM_DIRTY_EXPIRE_CS" = 3000 ] || exit 1
    # gestures_write is what vinput reads on the device.
    rot_deg() { echo 0; }
    gestures_write || exit 1
    grep -qx 'KEY_SEND_ON_PRESS=0' "$W/gestures" || exit 1
    KEY_SEND_ON_PRESS=1
    gestures_write || exit 1
    grep -qx 'KEY_SEND_ON_PRESS=1' "$W/gestures"
)
if check_step1_settings; then
    ok "Step 1 unit: settings allowlist/gestures_write updated and LOOP_COMMIT not read from settings.conf"
else
    fail "Step 1 unit: settings_read/gestures_write wiring wrong or LOOP_COMMIT leaked from settings.conf"
fi

# Step 2 Option A: charging-sleep WeRead profile refresh, eMMC detail buffering and zero-fork HAL/status reads.
S2_COMPILE=$TOP/host/kobo/boot/lib/compile.sh
S2_SLEEP=$TOP/host/kobo/boot/lib/sleep.sh
S2_STOP=$TOP/host/kobo/boot/stop.sh
S2_ENERGY=$TOP/host/kobo/boot/lib/energy.sh
S2_KOBO=$TOP/host/kobo/boot/lib/kobo.sh
S2_WD=$TOP/host/kobo/boot/lib/watchdog.sh

s2_energy_ok=1
if ! awk '/^bat_detail_flush\(\)/,/^}/' "$S2_ENERGY" > "$T/s2-flush.sh"; then s2_energy_ok=0; fi
grep -qF 'read -r _bdf_pid _ < /proc/self/stat' "$T/s2-flush.sh" || s2_energy_ok=0
grep -qF 'pid_lock_acquire "$W/bat-detail.lock" 5 1 atomic-dir' "$T/s2-flush.sh" || s2_energy_ok=0
grep -qF 'pid_lock_release "$W/bat-detail.lock" "$_bdf_lock_pid"' "$T/s2-flush.sh" || s2_energy_ok=0
grep -qF '$W/bat-detail.flush.$_bdf_pid' "$T/s2-flush.sh" || s2_energy_ok=0
grep -qF '$file.rot.$_bdf_pid' "$T/s2-flush.sh" || s2_energy_ok=0
if ! awk '/^bat_detail_tick\(\)/,/^}/' "$S2_ENERGY" > "$T/s2-tick.sh"; then s2_energy_ok=0; fi
grep -qF 'bat_detail_buf_n=0' "$T/s2-flush.sh" || s2_energy_ok=0
grep -qF '[ -s "$W/bat-detail.buf" ] || bat_detail_buf_n=0' "$T/s2-tick.sh" || s2_energy_ok=0
grep -qF '[ -f "$W/bat-detail.buf" ] || (umask 077; : >> "$W/bat-detail.buf")' "$T/s2-tick.sh" || s2_energy_ok=0
grep -qF 'BAT_DETAIL_FLUSH_ROWS:-10' "$T/s2-tick.sh" || s2_energy_ok=0
grep -qF '[ -r "$W/verahome.uid" ] && bat_detail_flush' "$T/s2-tick.sh" || s2_energy_ok=0
if grep -qF '(umask 077; printf' "$T/s2-tick.sh"; then s2_energy_ok=0; fi
s2_stop_flush=$(grep -cF 'type bat_detail_flush >/dev/null 2>&1 && bat_detail_flush' "$S2_STOP" || true)
[ "${s2_stop_flush:-0}" -ge 2 ] || s2_energy_ok=0
grep -qF 'rm -rf "$W/weread.prof.lock" "$W/bat-detail.lock"' "$S2_STOP" || s2_energy_ok=0
grep -q 'for m in .*energy' "$S2_STOP" || s2_energy_ok=0
if [ "$s2_energy_ok" -eq 1 ]; then
    ok "Step 2A: energy flush uses real-PID lock serialization, tick buffers without per-tick subshell, flush on both stop paths"
else
    fail "Step 2A: energy flush real-PID/lock, no-subshell tick, 10-row default, or stop.sh dual-path flush missing"
fi

s2_compile_ok=1
grep -qE '^weread_prof_refresh_try\(\)' "$S2_COMPILE" || s2_compile_ok=0
if ! awk '/^weread_prof_refresh_try\(\)/,/^}/' "$S2_COMPILE" > "$T/s2-wrprof.sh"; then s2_compile_ok=0; fi
grep -qF 'read -r _up _ < /proc/uptime' "$T/s2-wrprof.sh" || s2_compile_ok=0
grep -qF 'mkdir "$W/weread.prof.lock" 2>/dev/null' "$T/s2-wrprof.sh" || s2_compile_ok=0
grep -qF '> "$W/weread.prof.lock/t"' "$T/s2-wrprof.sh" || s2_compile_ok=0
grep -qF 'read -r _wpr_lock_t < "$W/weread.prof.lock/t"' "$T/s2-wrprof.sh" || s2_compile_ok=0
if grep -qF 'stat -c %Y "$W/weread.prof.lock"' "$T/s2-wrprof.sh"; then s2_compile_ok=0; fi
grep -qF -- '-ge 30' "$T/s2-wrprof.sh" || s2_compile_ok=0
grep -qF 'rm -rf "$W/weread.prof.lock" 2>/dev/null' "$T/s2-wrprof.sh" || s2_compile_ok=0
grep -qF 'com.tencent.weread.eink' "$T/s2-wrprof.sh" || s2_compile_ok=0
grep -qF 'compile_idle_s' "$T/s2-wrprof.sh" || s2_compile_ok=0
grep -qF 'wait "$_wpr_child"' "$T/s2-wrprof.sh" || s2_compile_ok=0
grep -qF 'kill -TERM "$_wpr_child"' "$T/s2-wrprof.sh" || s2_compile_ok=0
grep -qF 'kobo_is_charging' "$T/s2-wrprof.sh" || s2_compile_ok=0
grep -qF '86400' "$T/s2-wrprof.sh" || s2_compile_ok=0
grep -qF '2048' "$T/s2-wrprof.sh" || s2_compile_ok=0
grep -qF 'charging+${mode}' "$T/s2-wrprof.sh" || s2_compile_ok=0
if ! awk '/^weread_prof_abort\(\)/,/^}/' "$S2_COMPILE" > "$T/s2-wrabort.sh"; then s2_compile_ok=0; fi
grep -qF 'pgrep -P "$p"' "$T/s2-wrabort.sh" || s2_compile_ok=0
grep -qF 'kill -TERM "$p"' "$T/s2-wrabort.sh" || s2_compile_ok=0
grep -qF 'kill -KILL "$p"' "$T/s2-wrabort.sh" || s2_compile_ok=0
grep -qF '/proc/[0-9]*/cmdline' "$T/s2-wrabort.sh" || s2_compile_ok=0
grep -qF '*dex2oat*com.tencent.weread.eink*' "$T/s2-wrabort.sh" || s2_compile_ok=0
grep -qF 'rm -rf "$W/weread.prof.lock"' "$T/s2-wrabort.sh" || s2_compile_ok=0
if ! awk '/^compile_watch\(\)/,/^}/' "$S2_COMPILE" > "$T/s2-compile-watch.sh"; then s2_compile_ok=0; fi
grep -qF 'weread_prof_refresh_try idle' "$T/s2-compile-watch.sh" || s2_compile_ok=0
if ! awk '/^kobo_enter_sleep\(\)/,/^}/' "$S2_SLEEP" > "$T/s2-enter-sleep.sh"; then s2_compile_ok=0; fi
grep -qF 'weread_prof_refresh_try sleep' "$T/s2-enter-sleep.sh" || s2_compile_ok=0
grep -qF 'bat_detail_flush' "$T/s2-enter-sleep.sh" || s2_compile_ok=0
grep -qF 'WeRead speed-profile refresh in progress, leaving android running' "$T/s2-enter-sleep.sh" || s2_compile_ok=0
grep -qF '[ -d "$W/weread.prof.lock" ]' "$T/s2-enter-sleep.sh" || s2_compile_ok=0
if ! awk '/weread_prof_refresh_try sleep/{wr=NR} /bat_detail_flush/{bf=NR} /if ! sleep_stop_idle_mtp \|\| sleep_freeze_busy/{tb=NR} /kobo_deep_suspend/{ds=NR} END{exit !(wr&&bf&&tb&&ds&&bf<ds&&wr<tb)}' "$T/s2-enter-sleep.sh"; then s2_compile_ok=0; fi
if ! awk '/^sleep_transfer_busy\(\)/,/^}/' "$S2_SLEEP" > "$T/s2-transfer-busy.sh"; then s2_compile_ok=0; fi
if grep -qF 'weread.prof.pid' "$T/s2-transfer-busy.sh"; then s2_compile_ok=0; fi
if ! awk '/^sleep_freeze_busy\(\)/,/^}/' "$S2_SLEEP" > "$T/s2-freeze-busy.sh"; then s2_compile_ok=0; fi
grep -qF 'sleep_transfer_busy' "$T/s2-freeze-busy.sh" || s2_compile_ok=0
grep -qF 'alive "$W/weread.prof.pid"' "$T/s2-freeze-busy.sh" || s2_compile_ok=0
grep -qF '[ -d "$W/weread.prof.lock" ]' "$T/s2-freeze-busy.sh" || s2_compile_ok=0
if ! awk '/^sleep_watch\(\)/,/^}/' "$S2_SLEEP" > "$T/s2-sleep-watch.sh"; then s2_compile_ok=0; fi
grep -qF '! sleep_ext_power' "$T/s2-sleep-watch.sh" || s2_compile_ok=0
grep -qF 'alive "$W/weread.prof.pid" || [ -d "$W/weread.prof.lock" ]' "$T/s2-sleep-watch.sh" || s2_compile_ok=0
grep -qF 'weread_prof_abort' "$T/s2-sleep-watch.sh" || s2_compile_ok=0
grep -qF 'charger unplugged during WeRead speed-profile refresh, aborting refresh to enter suspend' "$T/s2-sleep-watch.sh" || s2_compile_ok=0
grep -qF '[ -f "$W/saver_nofreeze" ] && ! sleep_freeze_busy; then' "$T/s2-sleep-watch.sh" || s2_compile_ok=0
grep -qF 'if sleep_transfer_busy; then' "$T/s2-sleep-watch.sh" || s2_compile_ok=0
s2_stop_kills=$(grep -c 'for f in .*weread\.prof' "$S2_STOP" || true)
[ "${s2_stop_kills:-0}" -ge 2 ] || s2_compile_ok=0
grep -qF 'rm -rf "$W/weread.prof.lock" "$W/bat-detail.lock"' "$S2_STOP" || s2_compile_ok=0
grep -qF 'rm -rf "$W/weread.prof.lock"' "$S2_STOP" || s2_compile_ok=0
if [ "$s2_compile_ok" -eq 1 ]; then
    ok "Step 2A: WeRead advisory lock + abort helper, foreground-reader guard, charger-unplug abort, specific sleep log, stop cleanup"
else
    fail "Step 2A: WeRead lock/abort, foreground guard, charger-unplug abort, log message, or stop cleanup missing"
fi

check_step2_bat_detail() (
    set +eu
    D=$T/step2-bat; rm -rf "$D"
    mkdir -p "$D/w" "$D/sys/data" "$D/ps/mc13892_bat" "$D/bl" "$D/net/wlan0" "$D/x/home" || exit 1
    W=$D/w; SYS=$D/sys; X=$D/x
    KOBO_BL_BRIGHT=$D/bl/brightness; KOBO_BL_COLOR=$D/bl/color
    printf '3700000\n' > "$D/ps/mc13892_bat/voltage_now" || exit 1
    printf '80\n' > "$KOBO_BL_BRIGHT" || exit 1
    printf '5\n' > "$KOBO_BL_COLOR" || exit 1
    printf '0x1003\n' > "$D/net/wlan0/flags" || exit 1
    printf 'com.tencent.weread.eink\n' > "$X/home/fg" || exit 1
    printf '1000\n' > "$W/verahome.uid" || exit 1
    : > "$D/uptime"
    numeric() { case "$1" in ''|*[!0-9]*) return 1 ;; esac; }
    bt_is_on() { return 0; }
    chown() { return 0; }
    pid_lock_acquire() { : > "$D/lock.acquired"; return 0; }
    pid_lock_release() { : > "$D/lock.released"; return 0; }
    date() { printf '%s\n' "$FAKE_NOW"; }
    {
        awk '/^bat_detail_flush\(\)/,/^}/' "$S2_ENERGY"
        awk '/^bat_detail_tick\(\)/,/^}/' "$S2_ENERGY"
    } | sed -e "s#/sys/class/power_supply/mc13892_bat#$D/ps/mc13892_bat#g" \
              -e "s#/proc/uptime#$D/uptime#g" \
              -e "s#/sys/class/net/wlan0#$D/net/wlan0#g" > "$D/fn.sh" || exit 1
    . "$D/fn.sh" || exit 1
    tick_row() {
        _tr_now=$1; _tr_up=$2; _tr_cap=$3
        FAKE_NOW=$_tr_now
        printf '%s 0.0\n' "$_tr_up" > "$D/uptime" || return 1
        printf '%s\n' "$_tr_cap" > "$D/ps/mc13892_bat/current_now" || return 1
        bat_detail_previous="$((_tr_now - 30)) $((_tr_up - 30)) $((_tr_cap + 10)) 80 5 1 1 com.tencent.weread.eink 3700000"
        bat_detail_tick 0
    }
    bd_mode() { if stat -c '%a' "$1" >/dev/null 2>&1; then stat -c '%a' "$1"; else stat -f '%Lp' "$1"; fi; }

    # 1st tick buffers in tmpfs; the ext4 detail log must not be created yet.
    BAT_DETAIL_FLUSH_ROWS=20
    bat_detail_file_ready=0
    bat_detail_buf_n=0
    rm -f "$SYS/data/.vd-battery-detail.log" "$W/bat-detail.buf" "$D/lock.acquired" "$D/lock.released"
    tick_row 1000030 1030 4990 || exit 1
    [ -s "$W/bat-detail.buf" ] || exit 1
    [ "$(bd_mode "$W/bat-detail.buf")" = 600 ] || exit 1
    [ ! -e "$SYS/data/.vd-battery-detail.log" ] || exit 1
    [ "$(wc -l < "$W/bat-detail.buf" | tr -d ' ')" = 1 ] || exit 1
    # Entering charging/sleeping flushes the pending buffer promptly under the mkdir lock.
    bat_detail_tick 1 || exit 1
    [ -f "$D/lock.acquired" ] && [ -f "$D/lock.released" ] || exit 1
    [ ! -e "$W/bat-detail.buf" ] || exit 1
    [ -f "$SYS/data/.vd-battery-detail.log" ] || exit 1
    [ "$(wc -l < "$SYS/data/.vd-battery-detail.log" | tr -d ' ')" = 1 ] || exit 1
    [ "$(bd_mode "$SYS/data/.vd-battery-detail.log")" = 640 ] || exit 1
    [ "$bat_detail_buf_n" = 0 ] || exit 1
    # A second flush with no buffer is a no-op and never duplicates rows.
    rm -f "$D/lock.acquired" "$D/lock.released"
    bat_detail_flush || exit 1
    [ -f "$D/lock.acquired" ] && [ -f "$D/lock.released" ] || exit 1
    [ "$(wc -l < "$SYS/data/.vd-battery-detail.log" | tr -d ' ')" = 1 ] || exit 1

    # BAT_DETAIL_FLUSH_ROWS=2: the second row flushes both atomically (0640, buffer cleared).
    rm -f "$SYS/data/.vd-battery-detail.log" "$W/bat-detail.buf"
    BAT_DETAIL_FLUSH_ROWS=2
    bat_detail_file_ready=0
    bat_detail_buf_n=0
    tick_row 1000090 1090 4975 || exit 1
    [ -s "$W/bat-detail.buf" ] || exit 1
    [ ! -e "$SYS/data/.vd-battery-detail.log" ] || exit 1
    tick_row 1000120 1120 4965 || exit 1
    [ ! -e "$W/bat-detail.buf" ] || exit 1
    [ "$(wc -l < "$SYS/data/.vd-battery-detail.log" | tr -d ' ')" = 2 ] || exit 1
    [ "$(bd_mode "$SYS/data/.vd-battery-detail.log")" = 640 ] || exit 1
    [ "$bat_detail_buf_n" = 0 ] || exit 1
    bat_detail_flush || exit 1
    [ "$(wc -l < "$SYS/data/.vd-battery-detail.log" | tr -d ' ')" = 2 ] || exit 1

    # Missing verahome.uid suppresses the flush; the counter stays accurate and the
    # next tick flushes normally once the uid cache exists again.
    rm -f "$SYS/data/.vd-battery-detail.log" "$W/bat-detail.buf" "$W/verahome.uid"
    BAT_DETAIL_FLUSH_ROWS=1
    bat_detail_file_ready=0
    bat_detail_buf_n=0
    tick_row 1000150 1150 4955 || exit 1
    [ ! -e "$SYS/data/.vd-battery-detail.log" ] || exit 1
    [ "$bat_detail_buf_n" = 1 ] || exit 1
    printf '1000\n' > "$W/verahome.uid" || exit 1
    tick_row 1000180 1180 4945 || exit 1
    [ -f "$SYS/data/.vd-battery-detail.log" ] || exit 1
    [ "$bat_detail_buf_n" = 0 ] || exit 1
    exit 0
)
if check_step2_bat_detail; then
    ok "Step 2A unit: bat_detail_tick buffers in tmpfs, row threshold/charging flush atomically, no duplicate rows"
else
    fail "Step 2A unit: bat_detail_tick/flush buffering, mode 0640 or no-duplicate behaviour wrong"
fi

check_step2_kobo_power() (
    set +eu
    D=$T/step2-kobo; rm -rf "$D"
    K=$D/libra
    mkdir -p "$K/power_supply/acpwr" "$K/power_supply/usbpwr" "$K/power_supply/mc13892_bat" \
             "$K/power_supply/generic_ac" || exit 1
    printf '0\n' > "$K/power_supply/acpwr/online" || exit 1
    printf '0\n' > "$K/power_supply/usbpwr/online" || exit 1
    printf 'Discharging\n' > "$K/power_supply/mc13892_bat/status" || exit 1
    printf '42\n' > "$K/power_supply/mc13892_bat/capacity" || exit 1
    # A generic Mains supply online must be ignored once a known Libra 2 node exists.
    printf 'Mains\n' > "$K/power_supply/generic_ac/type" || exit 1
    printf '1\n' > "$K/power_supply/generic_ac/online" || exit 1
    unset KOBO_PS_DIR KOBO_BL_COLOR KOBO_BL_BRIGHT
    KOBO_SYS_CLASS=$K
    export KOBO_SYS_CLASS
    . "$S2_KOBO" || exit 1
    kobo_battery_read || exit 1
    [ "$_KB_CAP" = 42 ] || exit 1
    [ "$(kobo_battery)" = 42 ] || exit 1
    if kobo_ext_power; then exit 1; fi
    printf '1\n' > "$K/power_supply/usbpwr/online" || exit 1
    kobo_ext_power || exit 1
    printf '0\n' > "$K/power_supply/usbpwr/online" || exit 1

    # Generic Rev B bd71827_ac path still works after the Libra 2 fast path.
    R=$D/revb
    mkdir -p "$R/power_supply/bd71827_bat" "$R/power_supply/bd71827_ac" \
             "$R/backlight/mxc_msp430.0" "$R/leds/aw99703-bl_FL1" || exit 1
    printf '77\n' > "$R/power_supply/bd71827_bat/capacity" || exit 1
    printf 'Battery\n' > "$R/power_supply/bd71827_bat/type" || exit 1
    printf 'Charging\n' > "$R/power_supply/bd71827_bat/status" || exit 1
    printf 'Mains\n' > "$R/power_supply/bd71827_ac/type" || exit 1
    printf '1\n' > "$R/power_supply/bd71827_ac/online" || exit 1
    unset KOBO_PS_DIR KOBO_BL_COLOR KOBO_BL_BRIGHT
    KOBO_SYS_CLASS=$R
    export KOBO_SYS_CLASS
    . "$S2_KOBO" || exit 1
    kobo_battery_read || exit 1
    [ "$_KB_CAP" = 77 ] || exit 1
    kobo_ext_power || exit 1
    kobo_is_charging || exit 1
    printf '0\n' > "$R/power_supply/bd71827_ac/online" || exit 1
    printf 'Discharging\n' > "$R/power_supply/bd71827_bat/status" || exit 1
    if kobo_ext_power || kobo_is_charging; then exit 1; fi
    exit 0
)
if check_step2_kobo_power; then
    ok "Step 2A unit: kobo_battery_read sets _KB_CAP; Libra 2 ext-power fast path skips generic loop; Rev B bd71827 works"
else
    fail "Step 2A unit: kobo_battery_read/_KB_CAP or kobo_ext_power Libra 2/Rev B behaviour wrong"
fi

s2_zero_ok=1
for s2_fn in kobo_ext_power kobo_charge_status kobo_is_charging; do
    if ! awk "/^$s2_fn\(\)/,/^}/" "$S2_KOBO" > "$T/s2-$s2_fn.sh"; then s2_zero_ok=0; fi
    [ -s "$T/s2-$s2_fn.sh" ] || s2_zero_ok=0
    if grep -Fq '$(cat ' "$T/s2-$s2_fn.sh"; then s2_zero_ok=0; fi
done
if ! awk '/kobo_battery_read; cur_st_bat=/{f=1} f{print} f&&/cur_st_ip=\$last_st_ip/{exit}' "$S2_WD" > "$T/s2-wd-block.sh"; then s2_zero_ok=0; fi
grep -qF 'kobo_battery_read; cur_st_bat=$_KB_CAP' "$T/s2-wd-block.sh" || s2_zero_ok=0
grep -qF '/sys/class/net/wlan0/operstate' "$T/s2-wd-block.sh" || s2_zero_ok=0
grep -qF '/sys/class/net/wlan0/carrier_changes' "$T/s2-wd-block.sh" || s2_zero_ok=0
grep -qF 'read -r _wcc < /sys/class/net/wlan0/carrier_changes' "$T/s2-wd-block.sh" || s2_zero_ok=0
grep -qF '[ -n "$_wcc" ] && [ "$_wcc" != "$last_st_wcc" ]' "$T/s2-wd-block.sh" || s2_zero_ok=0
grep -qF 'last_st_wcc=$_wcc' "$T/s2-wd-block.sh" || s2_zero_ok=0
grep -qF 'last_st_wcc=' "$S2_WD" || s2_zero_ok=0
grep -qF '[ $((_wt % 10)) -eq 0 ]' "$T/s2-wd-block.sh" || s2_zero_ok=0
grep -qF '[ $((_wt % 4)) -eq 0 ]' "$T/s2-wd-block.sh" || s2_zero_ok=0
grep -qF 'if [ "$_wop" = down ]; then' "$T/s2-wd-block.sh" || s2_zero_ok=0
grep -qF 'cur_st_ip=' "$T/s2-wd-block.sh" || s2_zero_ok=0
grep -qF 'kobo_wifi_ip' "$T/s2-wd-block.sh" || s2_zero_ok=0
grep -qF 'last_st_wop=$_wop' "$T/s2-wd-block.sh" || s2_zero_ok=0
s2_gate_line=$(grep -nF 'if [ "$_wop" != "$last_st_wop" ]' "$T/s2-wd-block.sh" | cut -d: -f1 | head -1)
s2_fork_line=$(grep -nF 'kobo_wifi_ip' "$T/s2-wd-block.sh" | cut -d: -f1 | head -1)
[ -n "$s2_gate_line" ] && [ -n "$s2_fork_line" ] && [ "$s2_gate_line" -lt "$s2_fork_line" ] || s2_zero_ok=0
if [ "$s2_zero_ok" -eq 1 ]; then
    ok "Step 2A: kobo power helpers are fork-free (no \$(cat)); watchdog uses kobo_battery_read + operstate/carrier_changes-gated kobo_wifi_ip"
else
    fail "Step 2A: kobo.sh generic power loops still fork cat, or watchdog status reads are not zero-fork/carrier-gated"
fi


# ---------------------------------------------------------------------------
# 20. Firmware-version-independent modules: no install-time kernel gate and a
#     direct bundled CONFIG_MODVERSIONS fallback in kmod_dir().
# ---------------------------------------------------------------------------
KMOD=$TOP/host/kobo/boot/lib/kmod.sh
VER=$TOP/host/kobo/boot/veradroid.sh
km_static=1
if grep -qF 'Unsupported Kobo kernel' "$INS"; then km_static=0; fi
if grep -qF 'vdkmodpatch' "$TOP/tools/kobo/build-kobo-bin.sh" \
        "$TOP/tools/kobo/build-release.sh" "$TOP/tools/kobo/deploy-kobo.sh" \
        "$KMOD" "$INS" "$VER" "$TOP/README.md" "$TOP/host/kobo/README.md"; then
    km_static=0
fi
if sed -n '/^REQ_BINS="/,/^"$/p' "$BR" | grep -qx 'vdkmodpatch'; then km_static=0; fi
grep -qF '支持固件：不限制 Kobo Libra 2 原系统固件版本（兼容 4.1.15 内核 MODVERSIONS 自动加载）' "$BR" || km_static=0
grep -qF '不限制 Kobo Libra 2 原系统固件版本' "$TOP/README.md" || km_static=0
grep -qF 'CONFIG_MODVERSIONS' "$TOP/README.md" || km_static=0
grep -qF 'CONFIG_MODVERSIONS' "$TOP/host/kobo/README.md" || km_static=0
grep -qF '不限制原系统固件版本' "$TOP/host/kobo/README.md" || km_static=0
if grep -qF '**4.38.23852**' "$TOP/README.md"; then km_static=0; fi
if grep -qF '当前固件内核暂不支持' "$VER"; then km_static=0; fi
grep -qF '内核模块加载失败' "$VER" || km_static=0
grep -qF 'CONFIG_MODVERSIONS' "$KMOD" || km_static=0
grep -qF 'if [ "$d" != "$VD/kmod/$rel" ]; then' "$KMOD" || km_static=0
grep -qF 'kmod: WARNING unverified 4.1.15 kernel $rel; using fallback modules from $d' "$KMOD" || km_static=0
grep -qF 'for d in "$VD/kmod"/4.1.15-*' "$KMOD" || km_static=0
if awk '/^kmod_dir\(\)/,/^}/' "$KMOD" | grep -qE '(^|[^A-Za-z0-9_])t[[:space:]]'; then km_static=0; fi
if [ "$km_static" = 1 ]; then
    ok "no install-time kernel gate or vdkmodpatch requirement; docs/runtime describe the direct CONFIG_MODVERSIONS fallback"
else
    fail "firmware lock-in or vdkmodpatch remnants remain in installer/build/docs/runtime"
fi

# install.sh must accept an unbundled 4.1.15 kernel instead of aborting.
check_km_install_unknown() (
    set +eu
    R=$T/km-install; VD=$R/vd
    rm -rf "$R"
    mkdir -p "$VD/boot/lib" "$VD/bin" "$VD/kmod/4.1.15-00868-g58a2758be07" "$R/bin" "$R/w" || exit 1
    cp "$TOP/host/kobo/boot/lib/common.sh" "$VD/boot/lib/common.sh" || exit 1
    : > "$VD/kmod/4.1.15-00868-g58a2758be07/binder_linux.ko" || exit 1
    : > "$VD/veradroid-sys.img" || exit 1
    sed "s#/tmp/veradroid#$R/w#g" "$INS" > "$VD/install.sh" || exit 1
    chmod 755 "$VD/install.sh" || exit 1
    cat > "$R/bin/uname" <<'EOF'
#!/bin/sh
case "$1" in
    -r) printf '%s\n' "${KM_TEST_UNAME_R:-4.1.15-99999-gabcdef012345}" ;;
    *)  printf 'Linux\n' ;;
esac
EOF
    chmod 755 "$R/bin/uname" || exit 1

    PATH="$R/bin:$PATH" KM_TEST_UNAME_R=4.1.15-99999-gabcdef012345 \
        sh "$VD/install.sh" >"$R/out-unknown" 2>&1 || exit 1
    grep -qF 'Kernel:      4.1.15-99999-gabcdef012345 (unverified 4.1.15 release; will use bundled fallback modules at boot)' \
        "$R/out-unknown" || exit 1
    if grep -qF 'Unsupported Kobo kernel' "$R/out-unknown"; then exit 1; fi

    mkdir -p "$VD/kmod/4.1.15-99999-gabcdef012345" || exit 1
    : > "$VD/kmod/4.1.15-99999-gabcdef012345/binder_linux.ko" || exit 1
    PATH="$R/bin:$PATH" KM_TEST_UNAME_R=4.1.15-99999-gabcdef012345 \
        sh "$VD/install.sh" >"$R/out-known" 2>&1 || exit 1
    grep -qF 'Kernel OK:   4.1.15-99999-gabcdef012345 (exact bundled modules)' "$R/out-known" || exit 1

    # A foreign kernel series must warn but never abort, even with 4.1.15 modules.
    PATH="$R/bin:$PATH" KM_TEST_UNAME_R=4.9.113-kobo \
        sh "$VD/install.sh" >"$R/out-foreign" 2>&1 || exit 1
    grep -qF 'WARNING:     kernel 4.9.113-kobo has no matching 4.1.15 modules' "$R/out-foreign" || exit 1

    # An empty kmod/ for a 4.1.15 release must warn but still exit 0.
    rm -rf "$VD/kmod" || exit 1
    PATH="$R/bin:$PATH" KM_TEST_UNAME_R=4.1.15-99999-gabcdef012345 \
        sh "$VD/install.sh" >"$R/out-empty" 2>&1 || exit 1
    grep -qF 'WARNING:     kernel 4.1.15-99999-gabcdef012345 has no matching 4.1.15 modules' "$R/out-empty" || exit 1
    exit 0
)
if check_km_install_unknown; then
    ok "install.sh fixture: unknown 4.1.15 kernel exits 0 with the fallback notice; exact bundle uses the exact notice; foreign kernel and empty kmod/ warn but exit 0"
else
    fail "install.sh fixture: unknown kernel still aborts or the kernel status notices are wrong"
fi

# kmod_dir(): exact fast path, direct bundled fallback, symlink safety, one line.
check_km_kmod_dir() (
    set +eu
    R=$T/km-kmod
    rm -rf "$R"
    VD=$R/vd
    REL=4.1.15-99999-gabcdef012345
    BASE=4.1.15-00868-g58a2758be07
    ALT=4.1.15-00000-gaaaaaaaaaaa
    mkdir -p "$VD/kmod/$BASE" "$R/bin" || exit 1
    : > "$VD/kmod/$BASE/binder_linux.ko" || exit 1
    cat > "$R/bin/uname" <<'EOF'
#!/bin/sh
case "$1" in
    -r) printf '%s\n' "${KM_TEST_UNAME_R:-4.1.15-99999-gabcdef012345}" ;;
    *)  printf 'Linux\n' ;;
esac
EOF
    chmod 755 "$R/bin/uname" || exit 1
    PATH="$R/bin:$PATH"
    KM_TEST_UNAME_R=$REL
    export PATH KM_TEST_UNAME_R

    . "$TOP/host/kobo/boot/lib/kmod.sh" || exit 1
    t() { echo "LOG-POLLUTION:$*"; }

    # Exact bundled uname -r uses the fast path.
    mkdir -p "$VD/kmod/$REL" || exit 1
    : > "$VD/kmod/$REL/binder_linux.ko" || exit 1
    OUT=$(kmod_dir) || exit 1
    [ "$OUT" = "$VD/kmod/$REL" ] || exit 1
    [ "$(printf '%s\n' "$OUT" | wc -l | tr -d ' ')" = 1 ] || exit 1
    rm -rf "$VD/kmod/$REL"

    # Unknown 4.1.15 release falls back directly to the verified 00868 set.
    OUT=$(kmod_dir) || exit 1
    [ "$OUT" = "$VD/kmod/$BASE" ] || exit 1
    [ "$(printf '%s\n' "$OUT" | wc -l | tr -d ' ')" = 1 ] || exit 1
    case "$OUT" in *LOG-POLLUTION*) exit 1 ;; esac

    # A stray non-4.1.15 dir with a binder module must never win.
    mkdir -p "$VD/kmod/0old" || exit 1
    : > "$VD/kmod/0old/binder_linux.ko" || exit 1
    OUT=$(kmod_dir) || exit 1
    [ "$OUT" = "$VD/kmod/$BASE" ] || exit 1
    rm -rf "$VD/kmod/0old"

    # The fallback is restricted to the 4.1.15 series.
    KM_TEST_UNAME_R=4.9.113-kobo
    if kmod_dir > "$R/foreign.out" 2>&1; then exit 1; fi
    [ ! -s "$R/foreign.out" ] || exit 1
    KM_TEST_UNAME_R=$REL

    # With 00868 absent (or a symlink), the first non-symlink 4.1.15 dir wins.
    mv "$VD/kmod/$BASE" "$VD/kmod/$ALT" || exit 1
    ln -s "$VD/kmod/$ALT" "$VD/kmod/$BASE" || exit 1
    OUT=$(kmod_dir) || exit 1
    [ "$OUT" = "$VD/kmod/$ALT" ] || exit 1
    [ ! -L "$OUT" ] || exit 1
    rm -f "$VD/kmod/$BASE" || exit 1

    # A symlinked exact-match leaf dir must fail, not silently fall back.
    SVD=$R/vd-exact-link
    mkdir -p "$SVD/kmod" "$R/exact-target" || exit 1
    : > "$R/exact-target/binder_linux.ko" || exit 1
    ln -s "$R/exact-target" "$SVD/kmod/$REL" || exit 1
    VD=$SVD
    if kmod_dir > "$R/exactlink.out" 2>&1; then exit 1; fi
    [ ! -s "$R/exactlink.out" ] || exit 1

    # A single symlinked 4.1.15 leaf dir must not be followed.
    LVD=$R/vd-linkonly
    mkdir -p "$LVD/kmod" "$R/outside" || exit 1
    : > "$R/outside/binder_linux.ko" || exit 1
    ln -s "$R/outside" "$LVD/kmod/4.1.15-99999-link" || exit 1
    VD=$LVD
    if kmod_dir > "$R/linkonly.out" 2>&1; then exit 1; fi
    [ ! -s "$R/linkonly.out" ] || exit 1

    # A symlinked $VD/kmod root blocks even an exact-rel tree behind it.
    RVD=$R/vd-rootlink
    mkdir -p "$R/realroot/$REL" "$RVD" || exit 1
    : > "$R/realroot/$REL/binder_linux.ko" || exit 1
    ln -s "$R/realroot" "$RVD/kmod" || exit 1
    VD=$RVD
    if kmod_dir > "$R/rootlink.out" 2>&1; then exit 1; fi
    [ ! -s "$R/rootlink.out" ] || exit 1
    exit 0
)
if check_km_kmod_dir; then
    ok "kmod_dir fixture: exact fast path; symlinked root/exact/leaf dirs refused; non-4.1.15 fallback refused; stray 0old ignored; first non-symlink 4.1.15 dir used; only one path line printed"
else
    fail "kmod_dir series-gated direct CONFIG_MODVERSIONS fallback fixture failed"
fi

# ===========================================================================
# Batch 1 P0-1: system-font white-screen guard + 2-boot auto-fallback (Kobo)
# ===========================================================================
CT=$TOP/host/kobo/boot/lib/container.sh
SFM_BODY=$(awk '/^sysfont_mount\(\) \{/{f=1} f{print} f&&/^}$/{exit}' "$CT")
sfm_bind=$(printf '%s\n' "$SFM_BODY" | grep -n 'mount --bind "$W/sysfont/fonts.xml"' | head -1 | cut -d: -f1)
sfm_marker=$(printf '%s\n' "$SFM_BODY" | grep -n ': > "$W/sysfont/mounted"' | head -1 | cut -d: -f1)
if grep -qF '[ ! -L "$1" ] && [ -r "$1" ]' "$CT" \
    && grep -qF 'od -An -v -tx1' "$CT" \
    && grep -qF '" 66 76 61 72 "' "$CT" \
    && grep -qF '" 43 46 46 32 "' "$CT" \
    && grep -qF 'sysfont.bad.tmp.$$' "$CT" \
    && grep -qF 'sysfont.try.tmp.$$' "$CT" \
    && grep -qF 'index="0"' "$CT" \
    && grep -qF 'Roboto-Regular.ttf' "$CT" \
    && grep -qF 'chmod 755 "$R/dev/vdfont"' "$CT" \
    && grep -qF 'case "$sf_src" in "$VD/fonts/"*) chmod a+r "$sf_src" 2>/dev/null || true ;; esac' "$CT" \
    && [ "$(grep -c 'chmod a+r "$sf_src"' "$CT")" = 1 ] \
    && grep -qF 'sf_sz=$(wc -c < "$sf_src" 2>/dev/null || echo 0)' "$CT" \
    && grep -qF '20971520' "$CT" \
    && grep -qF '[ ! -L "$sf_src" ] &&' "$CT" \
    && grep -qF ': > "$W/sysfont/mounted"' "$CT" \
    && grep -qF 'cp "$sf_src" "$sf_dst"' "$CT" \
    && [ -n "$SFM_BODY" ] && [ -n "$sfm_bind" ] && [ -n "$sfm_marker" ] && [ "$sfm_bind" -lt "$sfm_marker" ] \
    && ! printf '%s\n' "$SFM_BODY" | grep -q 'remount,ro' \
    && ! printf '%s\n' "$SFM_BODY" | grep -q 'KoboFonts'; then
    ok "P0-1 container.sh static: 16 KB/magic/fvar-CFF2 guard, TTC/Roboto fallbacks, 2-boot files, chmod only ext4 Fonts + \$VD/fonts, 20 MiB copy cap, post-bind symlink recheck, mounted marker after fonts.xml bind, no ro-remount"
else
    fail "P0-1 container.sh static guard/fallback wiring missing or ro-remount/chmod/copy-cap regressed"
fi

if grep -qF '[ -f "$W/sysfont/mounted" ]' "$SET" \
    && grep -qF '"$_sf_live" >> "$_sptmp"' "$SET" \
    && [ "$(grep -c 'cat "$W/sysfont/android"' "$SET")" = 1 ]; then
    ok "P0-1 settings_publish static: SYSTEM_FONT_LIVE only comes from sysfont/android when the sysfont/mounted marker exists"
else
    fail "P0-1 settings_publish static: SYSTEM_FONT_LIVE is not gated by the mounted marker"
fi

check_sysfont_ok() (
    set +eu
    D=$T/p01-ok; rm -rf "$D"; mkdir -p "$D" || exit 1
    . "$CT" || exit 1
    sf_mk() { # <path> <size> <printf-magic>
        dd if=/dev/zero of="$1" bs="$2" count=1 2>/dev/null || exit 1
        printf "$3" | dd of="$1" bs=1 seek=0 conv=notrunc 2>/dev/null || exit 1
    }
    sf_put() { printf "$2" | dd of="$1" bs=1 seek="$3" conv=notrunc 2>/dev/null || exit 1; }
    sf_mk "$D/ttf" 16384 '\000\001\000\000' && sysfont_ok "$D/ttf" || exit 1
    sf_mk "$D/otf" 16384 'OTTO' && sysfont_ok "$D/otf" || exit 1
    sf_mk "$D/true" 16384 'true' && sysfont_ok "$D/true" || exit 1
    sf_mk "$D/ttc" 16384 'ttcf' && sysfont_ok "$D/ttc" || exit 1
    sf_mk "$D/small" 16000 '\000\001\000\000'
    sysfont_ok "$D/small" && exit 1
    sf_mk "$D/junk" 16384 'JUNK'
    sysfont_ok "$D/junk" && exit 1
    # fvar starting at byte 13 crosses od's 16-byte line boundary.
    sf_mk "$D/fvar" 16384 '\000\001\000\000' && sf_put "$D/fvar" 'fvar' 13
    sysfont_ok "$D/fvar" && exit 1
    sf_mk "$D/cff2" 16384 'OTTO' && sf_put "$D/cff2" 'CFF2' 1000
    sysfont_ok "$D/cff2" && exit 1
    # Nibble-shifted false positive: bytes are 36 67 76 61 72, so a space-stripped
    # hex grep would see 66766172 at offset 1 and wrongly reject this valid font.
    sf_mk "$D/nibble" 16384 '\000\001\000\000' && sf_put "$D/nibble" '\066\147\166\141\162' 200
    sysfont_ok "$D/nibble" || exit 1
    ln -s "$D/ttf" "$D/link" || exit 1
    sysfont_ok "$D/link" && exit 1
    exit 0
)
if check_sysfont_ok; then
    ok "P0-1 sysfont_ok fixture: TTF/OTTO/true/TTC >=16 KB accepted; small/non-font/symlink/fvar/CFF2 rejected; nibble-shifted tag not a false positive"
else
    fail "P0-1 sysfont_ok fixture: guard accepted a bad font or rejected a valid one"
fi

check_sysfont_prepare() (
    set +eu
    D=$T/p01-prep; rm -rf "$D"; mkdir -p "$D/vd/fonts" "$D/sys" "$D/w" "$D/r/system/etc" || exit 1
    . "$CT" || exit 1
    t() { printf '%s\n' "$*" >> "$D/log"; }
    VD=$D/vd; SYS=$D/sys; W=$D/w; R=$D/r
    SYSTEM_FONT=/data/media/0/Fonts/MyFont.ttc
    export VD SYS W R SYSTEM_FONT
    dd if=/dev/zero of="$VD/fonts/MyFont.ttc" bs=16384 count=1 2>/dev/null || exit 1
    printf 'ttcf' | dd of="$VD/fonts/MyFont.ttc" bs=1 seek=0 conv=notrunc 2>/dev/null || exit 1
    cat > "$R/system/etc/fonts.xml" <<'XML'
<?xml version="1.0" encoding="utf-8"?>
<familyset version="21">
    <family name="sans-serif">
        <font weight="400" style="normal">Roboto-Regular.ttf</font>
        <font weight="700" style="normal">Roboto-Bold.ttf</font>
    </family>
    <family name="serif">
        <font weight="400" style="normal">NotoSerif.ttf</font>
    </family>
</familyset>
XML
    # 1st boot: fonts.xml rewrite, TTC index, Roboto fallback, try=1.
    sysfont_prepare || exit 1
    [ -f "$W/sysfont/fonts.xml" ] || exit 1
    [ "$(cat "$W/sysfont/name")" = system.ttc ] || exit 1
    [ "$(cat "$W/sysfont/android")" = "$SYSTEM_FONT" ] || exit 1
    grep -q 'index="0">../../dev/vdfont/system.ttc' "$W/sysfont/fonts.xml" || exit 1
    grep -q '<font weight="400" style="normal">Roboto-Regular.ttf</font>' "$W/sysfont/fonts.xml" || exit 1
    grep -q 'lang="zh-Hans"' "$W/sysfont/fonts.xml" || exit 1
    grep -q 'lang="zh-Hant"' "$W/sysfont/fonts.xml" || exit 1
    grep -q 'lang="ja"' "$W/sysfont/fonts.xml" || exit 1
    [ "$(sed -n 1p "$SYS/sysfont.try")" = 1 ] || exit 1
    [ "$(sed -n 2p "$SYS/sysfont.try")" = "$SYSTEM_FONT" ] || exit 1
    # 2nd boot without afterboot clearing sysfont.try: try=2.
    sysfont_prepare || exit 1
    [ "$(sed -n 1p "$SYS/sysfont.try")" = 2 ] || exit 1
    # 3rd boot: quarantine the font, drop try, keep stock fonts.
    sysfont_prepare || exit 1
    [ -f "$SYS/sysfont.bad" ] || exit 1
    [ "$(cat "$SYS/sysfont.bad")" = "$SYSTEM_FONT" ] || exit 1
    [ ! -e "$SYS/sysfont.try" ] || exit 1
    [ ! -d "$W/sysfont" ] || exit 1
    # 4th boot with the same quarantined font: stays on stock fonts.
    : > "$D/log"
    sysfont_prepare || exit 1
    [ ! -d "$W/sysfont" ] || exit 1
    grep -q 'failed to boot twice before' "$D/log" || exit 1
    exit 0
)
if check_sysfont_prepare; then
    ok "P0-1 sysfont_prepare fixture: .ttc index + Roboto/lang fallbacks, try 1->2, third boot writes sysfont.bad and stock fonts, quarantined font stays off"
else
    fail "P0-1 sysfont_prepare fixture: 2-boot fallback or fonts.xml rewrite wrong"
fi

# ===========================================================================
# Batch 2 P0-4b: RDelivery/RConfig hosts block — static wiring + fake-root
# ===========================================================================
CT=$TOP/host/kobo/boot/lib/container.sh
HOSTS_PREP_BODY=$(awk '/^hosts_prepare\(\) \{/{f=1} f{print} f&&/^}$/{exit}' "$CT")
HOSTS_MNT_BODY=$(awk '/^hosts_mount\(\) \{/{f=1} f{print} f&&/^}$/{exit}' "$CT")
CS_BODY=$(awk '/^container_start\(\) \{/{f=1} f{print} f&&/^}$/{exit}' "$CT")
RIN_BODY=$(awk '/^run_in_ns\(\) \{/{f=1} f{print} f&&/^}$/{exit}' "$CT")
cs_sf=$(printf '%s\n' "$CS_BODY" | grep -n '^    sysfont_prepare$' | head -1 | cut -d: -f1)
cs_hs=$(printf '%s\n' "$CS_BODY" | grep -n '^    hosts_prepare$' | head -1 | cut -d: -f1)
rin_sf=$(printf '%s\n' "$RIN_BODY" | grep -n '^    sysfont_mount$' | head -1 | cut -d: -f1)
rin_hs=$(printf '%s\n' "$RIN_BODY" | grep -n '^    hosts_mount$' | head -1 | cut -d: -f1)
hp_rm=$(printf '%s\n' "$HOSTS_PREP_BODY" | grep -n 'rm -f "$W/hosts"' | head -1 | cut -d: -f1)
hp_src=$(printf '%s\n' "$HOSTS_PREP_BODY" | grep -n '\[ -f "$_hs" \]' | head -1 | cut -d: -f1)
if [ -n "$HOSTS_PREP_BODY" ] && [ -n "$HOSTS_MNT_BODY" ] \
    && [ -n "$cs_sf" ] && [ -n "$cs_hs" ] && [ "$cs_sf" -lt "$cs_hs" ] \
    && [ -n "$rin_sf" ] && [ -n "$rin_hs" ] && [ "$rin_sf" -lt "$rin_hs" ] \
    && [ -n "$hp_rm" ] && [ -n "$hp_src" ] && [ "$hp_rm" -lt "$hp_src" ] \
    && printf '%s\n' "$HOSTS_PREP_BODY" | grep -qF '远程配置与热更域名' \
    && printf '%s\n' "$HOSTS_PREP_BODY" | grep -qF '[ ! -L "$_hs" ]' \
    && printf '%s\n' "$HOSTS_PREP_BODY" | grep -qF '_ht="$W/hosts.tmp.$$"' \
    && printf '%s\n' "$HOSTS_PREP_BODY" | grep -qF 'cp "$_hs" "$_ht"' \
    && printf '%s\n' "$HOSTS_PREP_BODY" | grep -qF 'tail -c 1 "$_ht"' \
    && printf '%s\n' "$HOSTS_PREP_BODY" | grep -qF 'gsub(/\r$/, "")' \
    && printf '%s\n' "$HOSTS_PREP_BODY" | grep -qF 'sub(/#.*/, "")' \
    && printf '%s\n' "$HOSTS_PREP_BODY" | grep -qF 'for (i = 2; i <= NF; i++) if (tolower($i) == h) found = 1' \
    && printf '%s\n' "$HOSTS_PREP_BODY" | grep -qF 'rdelivery.qq.com p.rdelivery.qq.com t.rdelivery.qq.com content.rconfig.qq.com t.rconfig.qq.com' \
    && printf '%s\n' "$HOSTS_PREP_BODY" | grep -qF '0.0.0.0 %s' \
    && printf '%s\n' "$HOSTS_PREP_BODY" | grep -qF 'chmod 644 "$_ht"' \
    && printf '%s\n' "$HOSTS_PREP_BODY" | grep -qF 'mv -f "$_ht" "$W/hosts"' \
    && [ "$(printf '%s\n' "$HOSTS_PREP_BODY" | grep -c 'rm -f "$_ht"')" -ge 5 ] \
    && printf '%s\n' "$HOSTS_MNT_BODY" | grep -qF '[ ! -L "$R/system/etc/hosts" ]' \
    && ! printf '%s\n' "$HOSTS_PREP_BODY" | grep -q 'remount' \
    && ! printf '%s\n' "$HOSTS_PREP_BODY" | grep -qE 'grep .*\$W/hosts'; then
    ok "P0-4b hosts static: staged hosts.tmp.\$\$ + atomic mv, stale cleanup first, trailing-newline repair, BusyBox awk comment-stripping case-insensitive exact dedupe, symlink guards, wired after sysfont_prepare/sysfont_mount, no ro-remount"
else
    fail "P0-4b hosts static: hosts_prepare/hosts_mount staging, dedupe/newline, stale cleanup, unwired, or ro-remount"
fi

check_hosts_prepare() (
    set +eu
    D=$T/p04-hosts; rm -rf "$D"; mkdir -p "$D/w" "$D/r/system/etc" || exit 1
    W=$D/w; R=$D/r
    export W R
    . "$CT" || exit 1
    # (a) source without a trailing newline: keep localhost intact, append all 5 domains
    printf '127.0.0.1 localhost' > "$R/system/etc/hosts" || exit 1
    hosts_prepare || exit 1
    [ -f "$W/hosts" ] || exit 1
    grep -qx '127.0.0.1 localhost' "$W/hosts" || exit 1
    for _h in rdelivery.qq.com p.rdelivery.qq.com t.rdelivery.qq.com content.rconfig.qq.com t.rconfig.qq.com; do
        [ "$(grep -cx "0.0.0.0 $_h" "$W/hosts")" = 1 ] || exit 1
    done
    [ "$(grep -c '^0\.0\.0\.0 ' "$W/hosts")" = 5 ] || exit 1
    # (b) second run is idempotent (no duplicate 0.0.0.0 lines, byte-identical)
    cp "$W/hosts" "$D/hosts.first" || exit 1
    hosts_prepare || exit 1
    cmp -s "$D/hosts.first" "$W/hosts" || exit 1
    [ "$(grep -c '^0\.0\.0\.0 ' "$W/hosts")" = 5 ] || exit 1
    # exact-field dedupe: a pre-existing mapping is kept once, not appended again
    printf '127.0.0.1 localhost\n0.0.0.0 rdelivery.qq.com\n' > "$R/system/etc/hosts" || exit 1
    hosts_prepare || exit 1
    [ "$(grep -cx '0.0.0.0 rdelivery.qq.com' "$W/hosts")" = 1 ] || exit 1
    [ "$(grep -c '^0\.0\.0\.0 ' "$W/hosts")" = 5 ] || exit 1
    # a commented-out mapping is not a block: rdelivery.qq.com must still be appended
    printf '127.0.0.1 localhost\n# 0.0.0.0 rdelivery.qq.com\n' > "$R/system/etc/hosts" || exit 1
    hosts_prepare || exit 1
    [ "$(grep -cx '0.0.0.0 rdelivery.qq.com' "$W/hosts")" = 1 ] || exit 1
    [ "$(grep -c '^0\.0\.0\.0 ' "$W/hosts")" = 5 ] || exit 1
    # CRLF + uppercase existing mapping counts as present (case-insensitive, no duplicate)
    printf '127.0.0.1 localhost\n0.0.0.0 RDelivery.QQ.com\r\n' > "$R/system/etc/hosts" || exit 1
    hosts_prepare || exit 1
    [ "$(grep -ci '^0\.0\.0\.0 rdelivery\.qq\.com' "$W/hosts")" = 1 ] || exit 1
    [ "$(grep -c '^0\.0\.0\.0 ' "$W/hosts")" = 5 ] || exit 1
    # (c) missing source file: stale $W/hosts is removed, no replacement created
    rm -f "$R/system/etc/hosts"
    printf '0.0.0.0 stale.example\n' > "$W/hosts" || exit 1
    hosts_prepare || exit 1
    [ ! -e "$W/hosts" ] || exit 1
    # a symlinked source hosts is refused (never copy through a planted link)
    printf '127.0.0.1 localhost\n' > "$D/decoy" || exit 1
    ln -s "$D/decoy" "$R/system/etc/hosts" || exit 1
    hosts_prepare || exit 1
    [ ! -e "$W/hosts" ] || exit 1
    rm -f "$R/system/etc/hosts"
    # hosts_mount: nothing prepared -> no mount; prepared -> one bind; symlinked target -> refused
    printf '127.0.0.1 localhost\n' > "$R/system/etc/hosts" || exit 1
    mount() { printf '%s\n' "$*" >> "$D/mount.log"; }
    hosts_mount || exit 1
    [ ! -s "$D/mount.log" ] || exit 1
    hosts_prepare || exit 1
    : > "$D/mount.log"
    hosts_mount || exit 1
    [ "$(cat "$D/mount.log")" = "--bind $W/hosts $R/system/etc/hosts" ] || exit 1
    rm -f "$R/system/etc/hosts"
    ln -s "$D/decoy" "$R/system/etc/hosts" || exit 1
    : > "$D/mount.log"
    hosts_mount || exit 1
    [ ! -s "$D/mount.log" ] || exit 1
    exit 0
)
if check_hosts_prepare; then
    ok "P0-4b hosts fixture: missing trailing newline keeps localhost, adds exactly 5 RDelivery/RConfig domains, idempotent exact dedupe, missing/symlink source no-op, bind only for a prepared regular hosts"
else
    fail "P0-4b hosts fixture: hosts_prepare/hosts_mount newline, dedupe, missing-file or bind guard wrong"
fi

check_settings_sysfont() (
    set +eu
    D=$T/p01-set; rm -rf "$D"; mkdir -p "$D/w" "$D/x/ctl" "$D/sys" "$D/r" || exit 1
    # Injectable uptime clock: exercises the real settings.apply.<pid>.<uptime> staging path
    # (and keeps stderr clean on macOS, where /proc/uptime does not exist).
    printf '1234.56 1000.00\n' > "$D/uptime" || exit 1
    UPTIME_FILE=$D/uptime; export UPTIME_FILE
    . "$CT" || exit 1
    . "$SET" || exit 1
    W=$D/w; X=$D/x; SYS=$D/sys; R=$D/r; VD=$D/vd
    export W X SYS R VD
    t() { :; }
    stat() {
        if [ "$1" = "-c" ] && [ "$2" = "%u" ]; then echo 0; return 0; fi
        if [ "$1" = "-c" ] && [ "$2" = "%h" ]; then echo 1; return 0; fi
        command stat "$@"
    }
    settings_conf_set() {
        _k=$1; _v=$2
        printf '%s\n' "$sfile" >> "$D/sfile.seen"
        touch "$SYS/settings.conf"
        grep -v "^$_k=" "$SYS/settings.conf" > "$SYS/settings.conf.tmp" 2>/dev/null || :
        case "$_v" in ''|default) ;; *) printf '%s=%s\n' "$_k" "$_v" >> "$SYS/settings.conf.tmp" ;; esac
        mv -f "$SYS/settings.conf.tmp" "$SYS/settings.conf"
        return 0
    }
    settings_load() { :; }; settings_publish() { :; }; epd_send() { :; }; epd_send_scroll() { :; }
    skia_opt_sync() { :; }; gestures_write() { :; }; rotate_apply() { :; }; status_write() { :; }
    kobo_hall_wakeup_sync() { :; }
    printf '/data/media/0/Fonts/new.ttf\n' > "$SYS/sysfont.bad" || exit 1
    printf '2\n/data/media/0/Fonts/new.ttf\n' > "$SYS/sysfont.try" || exit 1
    printf 'SYSTEM_FONT=/data/media/0/Fonts/new.ttf\n' > "$X/ctl/settings.new" || exit 1
    settings_apply || exit 1
    [ "$(head -n 1 "$D/sfile.seen" 2>/dev/null)" = "$W/settings.apply.$$.123456" ] || exit 1
    [ ! -e "$SYS/sysfont.bad" ] || exit 1
    [ ! -e "$SYS/sysfont.try" ] || exit 1
    grep -qx 'SYSTEM_FONT=/data/media/0/Fonts/new.ttf' "$SYS/settings.conf" || exit 1
    # Shell metacharacters are rejected before sysfont_host; quarantine stays.
    printf '/data/media/0/Fonts/new.ttf\n' > "$SYS/sysfont.bad" || exit 1
    printf '2\n/data/media/0/Fonts/new.ttf\n' > "$SYS/sysfont.try" || exit 1
    printf "SYSTEM_FONT=/data/media/0/Fonts/a'b.ttf\n" > "$X/ctl/settings.new" || exit 1
    settings_apply 2>/dev/null || true
    [ -f "$SYS/sysfont.bad" ] || exit 1
    [ -f "$SYS/sysfont.try" ] || exit 1
    grep -q "a'b" "$SYS/settings.conf" && exit 1
    # Not a known font folder: rejected, quarantine untouched, host never told.
    printf 'SYSTEM_FONT=/etc/passwd\n' > "$X/ctl/settings.new" || exit 1
    settings_apply 2>/dev/null || true
    [ -f "$SYS/sysfont.bad" ] || exit 1
    [ -f "$SYS/sysfont.try" ] || exit 1
    grep -q '^SYSTEM_FONT=/etc/passwd' "$SYS/settings.conf" && exit 1
    # Choosing "default" also clears the quarantine.
    printf 'SYSTEM_FONT=default\n' > "$X/ctl/settings.new" || exit 1
    settings_apply || exit 1
    [ ! -e "$SYS/sysfont.bad" ] || exit 1
    [ ! -e "$SYS/sysfont.try" ] || exit 1
    exit 0
)
if check_settings_sysfont; then
    ok "P0-1 settings_apply fixture: a new SYSTEM_FONT clears sysfont.bad/sysfont.try; metachar and non-font-folder values are rejected and keep quarantine"
else
    fail "P0-1 settings_apply fixture: re-select does not reset quarantine or metachar values leak through"
fi

check_settings_publish_font_live() (
    set +eu
    D=$T/p01-live; rm -rf "$D"; mkdir -p "$D/w/sysfont" "$D/x" "$D/sys" || exit 1
    W=$D/w; X=$D/x; SYS=$D/sys; VD=$D/vd
    export W X SYS VD
    VD_COMMON_HELPERS_ONLY=1 . "$TOP/host/kobo/boot/lib/common.sh" || exit 1
    . "$SET" || exit 1
    printf '/data/media/0/Fonts/a.ttf\n' > "$W/sysfont/android" || exit 1
    settings_publish || exit 1
    grep -qx 'SYSTEM_FONT_LIVE=' "$X/settings" || exit 1
    : > "$W/sysfont/mounted" || exit 1
    settings_publish || exit 1
    grep -qx 'SYSTEM_FONT_LIVE=/data/media/0/Fonts/a.ttf' "$X/settings" || exit 1
    exit 0
)
if check_settings_publish_font_live; then
    ok "P0-1 settings_publish fixture: fine without sysfont/mounted, SYSTEM_FONT_LIVE empty; with the marker it reports the mounted font path"
else
    fail "P0-1 settings_publish fixture: SYSTEM_FONT_LIVE not gated by the mounted marker"
fi

# Cold boot: veradroid.sh's boot-time settings_publish runs before the async
# sysfont_mount (container_start, mount namespace) writes $W/sysfont/mounted.
# The republish lives in afterboot_sysfont_done(); after_boot must call it at
# the original post-boot spot (after the dexopt grace clear, before lock reset).
AB_BODY=$(awk '/^after_boot\(\)/,/^}/' "$AFTER")
AB_SFD_BODY=$(awk '/^afterboot_sysfont_done\(\) \{/{f=1} f{print} f&&/^}$/{exit}' "$AFTER")
ab_sfd_try=$(printf '%s\n' "$AB_SFD_BODY" | grep -nF 'rm -f "$SYS/sysfont.try"' | head -n 1 | cut -d: -f1)
ab_sfd_live=$(printf '%s\n' "$AB_SFD_BODY" | grep -nF '[ -f "$W/sysfont/mounted" ]' | head -n 1 | cut -d: -f1)
ab_sfd_pub=$(printf '%s\n' "$AB_SFD_BODY" | grep -nE '^[[:space:]]*settings_publish[[:space:]]*$' | head -n 1 | cut -d: -f1)
ab_call=$(printf '%s\n' "$AB_BODY" | grep -nE '^[[:space:]]*afterboot_sysfont_done[[:space:]]*$' | head -n 1 | cut -d: -f1)
ab_grace=$(printf '%s\n' "$AB_BODY" | grep -nF 'rm -f "$VD/state/boot.dexopt.grace"' | head -n 1 | cut -d: -f1)
ab_lock=$(printf '%s\n' "$AB_BODY" | grep -nF 'lock_reset_check' | head -n 1 | cut -d: -f1)
if [ -n "$AB_SFD_BODY" ] && [ -n "$ab_sfd_try" ] && [ -n "$ab_sfd_live" ] && [ -n "$ab_sfd_pub" ] \
    && [ "$ab_sfd_live" -gt "$ab_sfd_try" ] && [ "$ab_sfd_pub" -gt "$ab_sfd_try" ] \
    && [ -n "$ab_call" ] && [ -n "$ab_grace" ] && [ -n "$ab_lock" ] \
    && [ "$ab_call" -gt "$ab_grace" ] && [ "$ab_call" -lt "$ab_lock" ] \
    && printf '%s\n' "$AB_SFD_BODY" | grep -qF 'type settings_publish >/dev/null 2>&1' \
    && printf '%s\n' "$AB_SFD_BODY" | grep -qF 'settings_load 2>/dev/null || true'; then
    ok "P0-1 afterboot.sh static: after_boot calls afterboot_sysfont_done() at the post-boot spot; helper clears sysfont.try then republishes when sysfont/mounted exists"
else
    fail "P0-1 afterboot.sh static: afterboot_sysfont_done call/helper or its sysfont.try + republish ordering is wrong"
fi

# Real cold-boot sequence: sysfont_prepare writes sysfont.try, veradroid.sh's
# boot-time settings_publish runs before async sysfont_mount, then after_boot's
# helper republishes once $W/sysfont/mounted appears. Exercise both mount success
# and mount failure (marker absent -> SYSTEM_FONT_LIVE stays empty).
check_afterboot_sysfont_done() (
    set +eu
    D=$T/p01-ab-sysfont; rm -rf "$D"
    mkdir -p "$D/vd/fonts" "$D/sys" "$D/w" "$D/x" "$D/r/system/etc" || exit 1
    . "$CT" || exit 1
    t() { printf '%s\n' "$*" >> "$D/log"; }
    VD=$D/vd; SYS=$D/sys; W=$D/w; X=$D/x; R=$D/r
    VD_COMMON_HELPERS_ONLY=1 . "$TOP/host/kobo/boot/lib/common.sh" || exit 1
    . "$SET" || exit 1
    . "$AFTER" || exit 1
    SYSTEM_FONT=/data/media/0/Fonts/MyFont.ttf
    export VD SYS W X R SYSTEM_FONT
    dd if=/dev/zero of="$VD/fonts/MyFont.ttf" bs=20480 count=1 2>/dev/null || exit 1
    printf '\000\001\000\000' | dd of="$VD/fonts/MyFont.ttf" bs=1 seek=0 conv=notrunc 2>/dev/null || exit 1
    cat > "$R/system/etc/fonts.xml" <<'XML'
<?xml version="1.0" encoding="utf-8"?>
<familyset version="21">
    <family name="sans-serif">
        <font weight="400" style="normal">Roboto-Regular.ttf</font>
    </family>
</familyset>
XML
    settings_load() { :; }
    sysfont_prepare || exit 1
    [ -f "$SYS/sysfont.try" ] || exit 1
    [ "$(sed -n 1p "$SYS/sysfont.try")" = 1 ] || exit 1
    [ ! -e "$W/sysfont/mounted" ] || exit 1
    # veradroid.sh boot-time publish: async sysfont_mount has not run yet.
    settings_publish || exit 1
    grep -qx 'SYSTEM_FONT_LIVE=' "$X/settings" || exit 1
    # async sysfont_mount succeeded after the boot publish -> after_boot republishes.
    : > "$W/sysfont/mounted" || exit 1
    afterboot_sysfont_done || exit 1
    [ ! -e "$SYS/sysfont.try" ] || exit 1
    grep -qx "SYSTEM_FONT_LIVE=$SYSTEM_FONT" "$X/settings" || exit 1
    # Failure case: async mount never wrote the marker. The boot publish and the
    # after_boot helper must both keep SYSTEM_FONT_LIVE empty while still clearing
    # the 2-boot failure counter.
    rm -f "$W/sysfont/mounted" || exit 1
    printf '1\n%s\n' "$SYSTEM_FONT" > "$SYS/sysfont.try" || exit 1
    settings_publish || exit 1
    grep -qx 'SYSTEM_FONT_LIVE=' "$X/settings" || exit 1
    afterboot_sysfont_done || exit 1
    [ ! -e "$SYS/sysfont.try" ] || exit 1
    grep -qx 'SYSTEM_FONT_LIVE=' "$X/settings" || exit 1
    exit 0
)
if check_afterboot_sysfont_done; then
    ok "P0-1 afterboot_sysfont_done fixture: cold boot (try -> boot publish empty -> mounted -> helper reports font + clears try); absent marker clears try and stays empty"
else
    fail "P0-1 afterboot_sysfont_done fixture: cold-boot republish race or mount-failure path wrong"
fi

check_sysfont_mount_copy() (
    set +eu
    D=$T/p01-mount; rm -rf "$D"; mkdir -p "$D/w/sysfont" "$D/r/dev" "$D/r/system/etc" "$D/vd/fonts" || exit 1
    W=$D/w; R=$D/r; SYS=$D/s; VD=$D/vd
    export W R SYS VD
    . "$CT" || exit 1
    printf '<familyset></familyset>\n' > "$W/sysfont/fonts.xml" || exit 1
    printf '<familyset></familyset>\n' > "$R/system/etc/fonts.xml" || exit 1
    # >20 MiB: never copied into tmpfs, no mounted marker.
    dd if=/dev/zero of="$VD/fonts/big.ttf" bs=22020096 count=1 2>/dev/null || exit 1
    printf '\000\001\000\000' | dd of="$VD/fonts/big.ttf" bs=1 seek=0 conv=notrunc 2>/dev/null || exit 1
    printf '%s\n' "$VD/fonts/big.ttf" > "$W/sysfont/src" || exit 1
    printf 'system.ttf\n' > "$W/sysfont/name" || exit 1
    mount() { case "$*" in *fonts.xml*) return 0 ;; *) return 1 ;; esac; }
    umount() { return 1; }
    sysfont_mount 2>"$D/err" || exit 1
    [ ! -e "$R/dev/vdfont/system.ttf" ] || exit 1
    [ ! -e "$W/sysfont/mounted" ] || exit 1
    grep -q 'too large for tmpfs copy' "$D/err" || exit 1
    # Small font: tmpfs copy fallback succeeds, then fonts.xml bind sets the marker.
    dd if=/dev/zero of="$VD/fonts/small.ttf" bs=16384 count=1 2>/dev/null || exit 1
    printf '\000\001\000\000' | dd of="$VD/fonts/small.ttf" bs=1 seek=0 conv=notrunc 2>/dev/null || exit 1
    printf '%s\n' "$VD/fonts/small.ttf" > "$W/sysfont/src" || exit 1
    printf 'system.ttf\n' > "$W/sysfont/name" || exit 1
    sysfont_mount || exit 1
    [ -f "$R/dev/vdfont/system.ttf" ] || exit 1
    [ -f "$W/sysfont/mounted" ] || exit 1
    cmp "$VD/fonts/small.ttf" "$R/dev/vdfont/system.ttf" || exit 1
    exit 0
)
if check_sysfont_mount_copy; then
    ok "P0-1 sysfont_mount fixture: >20 MiB tmpfs copy refused with stderr + no marker; small copy succeeds and only then creates sysfont/mounted"
else
    fail "P0-1 sysfont_mount fixture: copy cap fallback or mounted marker wrong"
fi

# Ext4 /data/media/0/Fonts: seed from $VD/fonts once, respect user deletions,
# never follow symlinks, and keep sysfont_host/sysfont_mount on the ext4 store.
check_fonts_dir_prepare() (
    set +eu
    umask 022
    D=$T/p01-fontsdir; rm -rf "$D"
    mkdir -p "$D/vd/fonts" "$D/sys" "$D/w/sysfont" "$D/r/system/etc" || exit 1
    # safe_path_no_symlink walks from /: macOS /var and $TMPDIR are symlinked.
    D=$(CDPATH= cd -- "$D" && pwd -P) || exit 1
    . "$CT" || exit 1
    sed -n '/^safe_path_no_symlink() {$/,/^}$/p' "$TOP/host/kobo/boot/lib/common.sh" > "$D/fn.sh"
    . "$D/fn.sh" || exit 1
    t() { printf '%s\n' "$*" >> "$D/log"; }
    VD=$D/vd; SYS=$D/sys; W=$D/w; R=$D/r
    export VD SYS W R
    fd_fonts=$SYS/data/media/0/Fonts
    fd_log=$SYS/data/.vd-fonts-seeded
    fd_stage=$SYS/data/.vd-fonts-stage
    fd_mk() { printf 'font-%s\n' "$2" > "$1" || exit 1; }
    fd_mk "$VD/fonts/Alpha.ttf" alpha
    fd_mk "$VD/fonts/Beta.otf" beta
    fd_mk "$VD/fonts/Gamma.ttc" gamma
    fd_mk "$VD/fonts/-Dash.ttf" dash
    printf 'not a font\n' > "$VD/fonts/OFL.txt" || exit 1
    printf '{"v":1}\n' > "$VD/fonts/.store.json" || exit 1
    ln -s "$VD/fonts/Alpha.ttf" "$VD/fonts/Linked.ttf" || exit 1
    # 1. First boot seeds ttf/otf/ttc + .store.json (0666), skips OFL/symlinks.
    #    Only Fonts is 0777; the media parents keep the umask default 0755.
    fonts_dir_prepare || exit 1
    [ -d "$fd_fonts" ] && [ ! -L "$fd_fonts" ] || exit 1
    [ "$(stat -c '%a' "$fd_fonts")" = 777 ] || exit 1
    [ "$(stat -c '%a' "$SYS/data/media")" = 755 ] || exit 1
    [ "$(stat -c '%a' "$SYS/data/media/0")" = 755 ] || exit 1
    [ ! -e "$fd_stage" ] && [ ! -L "$fd_stage" ] || exit 1
    for fd_n in Alpha.ttf Beta.otf Gamma.ttc -Dash.ttf; do
        [ -f "$fd_fonts/$fd_n" ] && [ ! -L "$fd_fonts/$fd_n" ] || exit 1
        [ "$(stat -c '%a' "$fd_fonts/$fd_n")" = 644 ] || exit 1
        grep -Fxq -e "$fd_n" "$fd_log" || exit 1
    done
    # A leading-dash name must be recorded exactly once via grep -e, never
    # parsed as grep options.
    [ "$(grep -Fxc -e '-Dash.ttf' "$fd_log")" = 1 ] || exit 1
    cmp "$VD/fonts/Alpha.ttf" "$fd_fonts/Alpha.ttf" || exit 1
    [ ! -e "$fd_fonts/OFL.txt" ] || exit 1
    [ ! -e "$fd_fonts/Linked.ttf" ] && [ ! -L "$fd_fonts/Linked.ttf" ] || exit 1
    [ -f "$fd_fonts/.store.json" ] && [ ! -L "$fd_fonts/.store.json" ] || exit 1
    [ "$(stat -c '%a' "$fd_fonts/.store.json")" = 666 ] || exit 1
    cmp "$VD/fonts/.store.json" "$fd_fonts/.store.json" || exit 1
    grep -Fxq '.store.json' "$fd_log" || exit 1
    grep -Fxq OFL.txt "$fd_log" && exit 1
    grep -Fxq Linked.ttf "$fd_log" && exit 1
    # 2. User deletion is respected (also for .store.json and leading-dash
    #    names); only new fonts seed.
    rm -f "$fd_fonts/Alpha.ttf" "$fd_fonts/.store.json" "$fd_fonts/-Dash.ttf" || exit 1
    fd_mk "$VD/fonts/Delta.otf" delta
    fonts_dir_prepare || exit 1
    [ ! -e "$fd_fonts/Alpha.ttf" ] || exit 1
    [ ! -e "$fd_fonts/.store.json" ] || exit 1
    [ ! -e "$fd_fonts/-Dash.ttf" ] || exit 1
    grep -Fxq -e '-Dash.ttf' "$fd_log" || exit 1
    [ -f "$fd_fonts/Delta.otf" ] && [ ! -L "$fd_fonts/Delta.otf" ] || exit 1
    [ "$(stat -c '%a' "$fd_fonts/Delta.otf")" = 644 ] || exit 1
    grep -Fxq Delta.otf "$fd_log" || exit 1
    # 2b. Temp files are staged in root-only $SYS/data/.vd-fonts-stage, never in
    #     the 0777 Fonts dir: pre-planted .seed.*.tmp symlinks are not followed
    #     and a stale stage temp is discarded.
    printf 'seed victim\n' > "$D/seed-victim" || exit 1
    printf 'meta victim\n' > "$D/meta-victim" || exit 1
    printf 'stage victim\n' > "$D/stage-victim" || exit 1
    ln -s "$D/seed-victim" "$fd_fonts/.seed.$$.tmp" || exit 1
    ln -s "$D/meta-victim" "$fd_fonts/.seed-meta.$$.tmp" || exit 1
    mkdir -p "$fd_stage" && chmod 0777 "$fd_stage" || exit 1
    ln -s "$D/stage-victim" "$fd_stage/.seed.$$.tmp" || exit 1
    fd_mk "$VD/fonts/Epsilon.ttf" epsilon
    grep -Fxv '.store.json' "$fd_log" > "$fd_log.tmp" && mv -f "$fd_log.tmp" "$fd_log" || exit 1
    fonts_dir_prepare || exit 1
    [ "$(cat "$D/seed-victim")" = 'seed victim' ] || exit 1
    [ "$(cat "$D/meta-victim")" = 'meta victim' ] || exit 1
    [ "$(cat "$D/stage-victim")" = 'stage victim' ] || exit 1
    [ -L "$fd_fonts/.seed.$$.tmp" ] || exit 1
    [ -L "$fd_fonts/.seed-meta.$$.tmp" ] || exit 1
    [ ! -e "$fd_stage" ] && [ ! -L "$fd_stage" ] || exit 1
    [ -f "$fd_fonts/Epsilon.ttf" ] && [ ! -L "$fd_fonts/Epsilon.ttf" ] || exit 1
    [ -f "$fd_fonts/.store.json" ] && [ ! -L "$fd_fonts/.store.json" ] || exit 1
    [ "$(stat -c '%a' "$fd_fonts/.store.json")" = 666 ] || exit 1
    grep -Fxq Epsilon.ttf "$fd_log" || exit 1
    grep -Fxq '.store.json' "$fd_log" || exit 1
    rm -f "$fd_fonts/.seed.$$.tmp" "$fd_fonts/.seed-meta.$$.tmp" || exit 1
    # 3. Low-space guard: the skipped font is not recorded, so it seeds later.
    fd_mk "$VD/fonts/Low.otf" low
    FONTS_SEED_MIN_FREE_KB=999999999999
    : > "$D/log"
    fonts_dir_prepare || exit 1
    [ ! -e "$fd_fonts/Low.otf" ] || exit 1
    grep -Fxq Low.otf "$fd_log" && exit 1
    grep -q 'low ext4 space' "$D/log" || exit 1
    # An unseeded (low-space skipped) font still resolves to the VFAT source;
    # only a recorded (deleted) font stays pinned to the ext4 path.
    [ "$(sysfont_host /data/media/0/Fonts/Low.otf)" = "$VD/fonts/Low.otf" ] || exit 1
    FONTS_SEED_MIN_FREE_KB=0
    fonts_dir_prepare || exit 1
    unset FONTS_SEED_MIN_FREE_KB
    [ -f "$fd_fonts/Low.otf" ] || exit 1
    grep -Fxq Low.otf "$fd_log" || exit 1
    # 4. A symlink planted inside Fonts is not followed or recorded. sysfont_host
    #    refuses; after the link is removed the font seeds on the next call.
    printf 'evil victim\n' > "$D/evil-victim" || exit 1
    ln -s "$D/evil-victim" "$fd_fonts/evil.ttf" || exit 1
    fd_mk "$VD/fonts/evil.ttf" evil
    if sysfont_host /data/media/0/Fonts/evil.ttf > "$D/out" 2>/dev/null; then exit 1; fi
    [ ! -s "$D/out" ] || exit 1
    fonts_dir_prepare || exit 1
    [ "$(cat "$D/evil-victim")" = 'evil victim' ] || exit 1
    [ -L "$fd_fonts/evil.ttf" ] || exit 1
    grep -Fxq evil.ttf "$fd_log" && exit 1
    rm -f "$fd_fonts/evil.ttf" || exit 1
    fonts_dir_prepare || exit 1
    [ -f "$fd_fonts/evil.ttf" ] && [ ! -L "$fd_fonts/evil.ttf" ] || exit 1
    cmp "$VD/fonts/evil.ttf" "$fd_fonts/evil.ttf" || exit 1
    grep -Fxq evil.ttf "$fd_log" || exit 1
    # 5. Fonts itself swapped to a symlink: refuse to follow it, and never fall
    #    back to $VD/fonts from sysfont_host.
    mkdir -p "$D/outside" || exit 1
    mv "$fd_fonts" "$D/fonts-real" || exit 1
    ln -s "$D/outside" "$fd_fonts" || exit 1
    : > "$D/log"
    fonts_dir_prepare || exit 1
    [ -z "$(ls -A "$D/outside")" ] || exit 1
    grep -q 'unsafe symlink' "$D/log" || exit 1
    if sysfont_host /data/media/0/Fonts/Beta.otf > "$D/out" 2>/dev/null; then exit 1; fi
    [ ! -s "$D/out" ] || exit 1
    rm -f "$fd_fonts" && mv "$D/fonts-real" "$fd_fonts" || exit 1
    # 6. The ext4 store is authoritative once it exists: the deleted Alpha.ttf
    #    resolves to the (missing) ext4 path, so sysfont_ok fails instead of
    #    resurrecting $VD/fonts/Alpha.ttf. A missing store keeps the legacy path.
    [ "$(sysfont_host /data/media/0/Fonts/Beta.otf)" = "$fd_fonts/Beta.otf" ] || exit 1
    [ "$(sysfont_host /sdcard/Fonts/Gamma.ttc)" = "$fd_fonts/Gamma.ttc" ] || exit 1
    [ "$(sysfont_host /data/media/0/Fonts/Alpha.ttf)" = "$fd_fonts/Alpha.ttf" ] || exit 1
    [ ! -e "$fd_fonts/Alpha.ttf" ] || exit 1
    sysfont_host /data/media/0/Fonts/Alpha.ttf >/dev/null 2>&1 || exit 1
    sysfont_ok "$fd_fonts/Alpha.ttf" && exit 1
    ( SYS=$D/legacy; export SYS
      [ "$(sysfont_host /data/media/0/Fonts/Missing.ttf)" = "$VD/fonts/Missing.ttf" ] ) || exit 1
    # 7. sysfont_mount pins an ext4 source to root-only .vd-sysfont (0644) and
    #    bind-mounts THAT path, never the app-writable Fonts inode.
    printf '<familyset></familyset>\n' > "$W/sysfont/fonts.xml" || exit 1
    printf '<familyset></familyset>\n' > "$R/system/etc/fonts.xml" || exit 1
    mkdir -p "$SYS/data/.vd-sysfont" || exit 1
    fd_mk "$SYS/data/.vd-sysfont/system.ttf" stale
    : > "$D/mounts"
    mount() {
        printf '%s\n' "$*" >> "$D/mounts"
        case "$*" in
            *fonts.xml*) return 0 ;;
            --bind\ *) cp "$2" "$3" 2>/dev/null; return $? ;;
            *) return 1 ;;
        esac
    }
    umount() { return 1; }
    printf '%s\n' "$fd_fonts/Beta.otf" > "$W/sysfont/src" || exit 1
    printf 'system.otf\n' > "$W/sysfont/name" || exit 1
    sysfont_mount || exit 1
    fd_pin=$SYS/data/.vd-sysfont/system.otf
    [ -f "$fd_pin" ] && [ ! -L "$fd_pin" ] || exit 1
    [ "$(stat -c '%a' "$fd_pin")" = 644 ] || exit 1
    [ "$(stat -c '%a' "$SYS/data/.vd-sysfont")" = 755 ] || exit 1
    [ ! -e "$SYS/data/.vd-sysfont/system.ttf" ] && [ ! -L "$SYS/data/.vd-sysfont/system.ttf" ] || exit 1
    cmp "$fd_fonts/Beta.otf" "$fd_pin" || exit 1
    grep -Fq -e "--bind $fd_pin $R/dev/vdfont/system.otf" "$D/mounts" || exit 1
    grep -Fq -e "--bind $fd_fonts/Beta.otf" "$D/mounts" && exit 1
    [ -f "$R/dev/vdfont/system.otf" ] || exit 1
    cmp "$fd_fonts/Beta.otf" "$R/dev/vdfont/system.otf" || exit 1
    [ -f "$W/sysfont/mounted" ] || exit 1
    fd_ino=$(stat -c '%i' "$fd_pin") || exit 1
    sysfont_mount || exit 1
    [ "$(stat -c '%i' "$fd_pin")" = "$fd_ino" ] || exit 1
    # 7b. Pin failure (low ext4 space) must not bind the app-writable source; it
    #     falls back to the existing tmpfs copy path.
    printf '%s\n' "$fd_fonts/Gamma.ttc" > "$W/sysfont/src" || exit 1
    printf 'system.ttc\n' > "$W/sysfont/name" || exit 1
    SYSFONT_PIN_MIN_FREE_KB=999999999999
    sysfont_mount 2>"$D/err" || exit 1
    unset SYSFONT_PIN_MIN_FREE_KB
    grep -q 'pin skipped' "$D/err" || exit 1
    [ ! -e "$SYS/data/.vd-sysfont/system.ttc" ] && [ ! -L "$SYS/data/.vd-sysfont/system.ttc" ] || exit 1
    grep -Fq -e "--bind $fd_fonts/Gamma.ttc" "$D/mounts" && exit 1
    [ -f "$R/dev/vdfont/system.ttc" ] || exit 1
    cmp "$fd_fonts/Gamma.ttc" "$R/dev/vdfont/system.ttc" || exit 1
    [ -f "$W/sysfont/mounted" ] || exit 1
    # 7c. A symlinked Fonts path is still refused before pinning/copying.
    mkdir -p "$D/outside2" || exit 1
    fd_mk "$D/outside2/Swap.otf" swap
    mv "$fd_fonts" "$D/fonts-real2" || exit 1
    ln -s "$D/outside2" "$fd_fonts" || exit 1
    printf '%s\n' "$fd_fonts/Swap.otf" > "$W/sysfont/src" || exit 1
    printf 'system2.otf\n' > "$W/sysfont/name" || exit 1
    : > "$D/mounts"
    sysfont_mount || exit 1
    [ ! -e "$R/dev/vdfont/system2.otf" ] || exit 1
    [ ! -e "$W/sysfont/mounted" ] || exit 1
    [ ! -s "$D/mounts" ] || exit 1
    rm -f "$fd_fonts" && mv "$D/fonts-real2" "$fd_fonts" || exit 1
    # 7d. Switching to a non-ext4 source ($VD/fonts) clears any stale pin.
    printf '%s\n' "$VD/fonts/Alpha.ttf" > "$W/sysfont/src" || exit 1
    printf 'system.ttf\n' > "$W/sysfont/name" || exit 1
    sysfont_mount || exit 1
    [ ! -e "$SYS/data/.vd-sysfont" ] && [ ! -L "$SYS/data/.vd-sysfont" ] || exit 1
    [ -f "$R/dev/vdfont/system.ttf" ] || exit 1
    # 8. No pinned font in use -> sysfont_prepare with SYSTEM_FONT=default drops
    #    the root-only .vd-sysfont copy so no 10-20 MB file lingers on ext4.
    printf '%s\n' "$fd_fonts/Beta.otf" > "$W/sysfont/src" || exit 1
    printf 'system.otf\n' > "$W/sysfont/name" || exit 1
    sysfont_mount || exit 1
    [ -f "$SYS/data/.vd-sysfont/system.otf" ] || exit 1
    SYSTEM_FONT=default
    sysfont_prepare || exit 1
    [ ! -e "$SYS/data/.vd-sysfont" ] && [ ! -L "$SYS/data/.vd-sysfont" ] || exit 1
    exit 0
)
if check_fonts_dir_prepare; then
    ok "fonts_dir_prepare fixture: Fonts-only 0777, staged 0700 seeds (leading-dash name safe, no seed-symlink follow), 128 MiB floor skip/reseed with VFAT fallback for unseeded fonts while deleted ones stay ext4-missing, deletion + blocked-symlink rules, sysfont_mount pins to root-only .vd-sysfont (0644), low-space tmpfs fallback, non-ext4 switch clears the pin, and default clears it"
else
    fail "fonts_dir_prepare fixture: staging/free-space/permission/symlink/pin wiring wrong"
fi

J=$TOP/android/packages/VeraHome/src/com/veradroid/home
VR_BODY=$(awk '/static boolean validateRender\(File f\)/{f=1} f{print} f&&/^    }$/{exit}' "$J/Fonts.java")
vr_metrics=$(printf '%s\n' "$VR_BODY" | grep -n 'getFontMetrics' | head -1 | cut -d: -f1)
vr_alloc=$(printf '%s\n' "$VR_BODY" | grep -n 'Bitmap.createBitmap' | head -1 | cut -d: -f1)
if grep -q 'static boolean validateRender(File f)' "$J/Fonts.java" \
    && grep -q 'INVALID_FONT_MSG' "$J/Fonts.java" \
    && grep -q 'static boolean isSafePath(String path)' "$J/Fonts.java" \
    && grep -q 'static boolean setSystem' "$J/Fonts.java" \
    && grep -q 'static boolean setReader' "$J/Fonts.java" \
    && grep -q '!Fonts.setSystem(this, it.local.getAbsolutePath(), it.name)' "$J/FontStoreActivity.java" \
    && grep -q '!Fonts.setReader(this, it.local.getAbsolutePath(), it.name)' "$J/FontStoreActivity.java" \
    && grep -q 'Fonts.isSafePath' "$J/HomeActivity.java" \
    && grep -q 'Fonts.validateRender' "$J/HomeActivity.java" \
    && grep -q 'say("字体文件名无效")' "$J/HomeActivity.java" \
    && grep -q 'say(Fonts.INVALID_FONT_MSG)' "$J/HomeActivity.java" \
    && grep -q 'putBoolean("system_font_all", false)' "$J/HomeActivity.java" \
    && grep -q 'boolean systemFontAll(String path)' "$J/HomeActivity.java" \
    && grep -q 'if (!systemFontAll(' "$J/HomeActivity.java" \
    && grep -q 'if (!a.systemFontAll(' "$J/BlocksSettings.java" \
    && grep -q 'reloadBlocks(BlocksHome.S_FONT_MANAGEMENT)' "$J/BlocksSettings.java" \
    && grep -q 'bmp.getPixels(px, 0, 96, 0, 0, 96, 48)' "$J/Fonts.java" \
    && grep -q 'Float.isInfinite(baseline)' "$J/Fonts.java" \
    && grep -q 'KINDLE_FONT_DIRS' "$J/Fonts.java" \
    && grep -q 'if (!HostLink.isKobo())' "$J/Fonts.java" \
    && grep -q '"/sdcard/KindleFonts"' "$J/Fonts.java" \
    && ! grep -q 'bmp.getPixel(' "$J/Fonts.java" \
    && [ -n "$vr_metrics" ] && [ -n "$vr_alloc" ] && [ "$vr_metrics" -lt "$vr_alloc" ]; then
    ok "P0-1 VeraHome static: metrics-before-bitmap + bulk getPixels; setReader/setSystem boolean gates; systemFontAll distinguishes bad path vs bad render, reverts and refreshes classic + blocks toggles"
else
    fail "P0-1 VeraHome static: validation API, reader gate, or apply-all toggle refresh missing"
fi

# ===========================================================================
# Batch 1 P0-2: KFB_FLASH global override + Panel 10/20 steps
# ===========================================================================
APR_BODY=$(awk '/^appprof_rebuild_fg\(\) \{/{f=1} f{print} f&&/^}$/{exit}' "$APPF")
AF_BODY=$(awk '/^appprof_fg\(\) \{/{f=1} f{print} f&&/^}$/{exit}' "$APPF")
af_unlock=$(printf '%s\n' "$AF_BODY" | grep -n '_appprof_unlock' | tail -1 | cut -d: -f1)
af_send=$(printf '%s\n' "$AF_BODY" | grep -n 'appprof_send;' | head -1 | cut -d: -f1)
if grep -q '^_appprof_now()' "$APPF" \
    && grep -qF '_apu=${UPTIME_FILE:-/proc/uptime}' "$APPF" \
    && grep -qF 'read -r _apn _ 2>/dev/null < "$_apu"' "$APPF" \
    && grep -qF '_apn=$(date +%s 2>/dev/null)' "$APPF" \
    && grep -qF 'APPPROF_LOCK_TRIES:-40' "$APPF" \
    && grep -qF 'read -r _su _ 2>/dev/null < "${UPTIME_FILE:-/proc/uptime}"' "$SET" \
    && grep -qF 'sfile=$W/settings.apply.$$.$_su' "$SET" \
    && grep -q '^_appprof_dir_mtime()' "$APPF" \
    && grep -q "stat -c '%Y'" "$APPF" \
    && grep -q "stat -f '%m'" "$APPF" \
    && grep -q '^_appprof_lock()' "$APPF" \
    && grep -q '^_appprof_unlock()' "$APPF" \
    && grep -qF 'mkdir "$W/appprof.lock"' "$APPF" \
    && grep -q 'if ! _appprof_lock; then' "$APPF" \
    && grep -q '_appprof_lock || return 0' "$APPF" \
    && grep -qF '_appprof_lock_seq=$(( ${_appprof_lock_seq:-0} + 1 ))' "$APPF" \
    && grep -qF '_appprof_lock_tok="$$-${_apn}-${_appprof_lock_seq}"' "$APPF" \
    && grep -qF '[ "$_apl_pid" != "$$" ]' "$APPF" \
    && grep -qF -- '-ge 8' "$APPF" \
    && grep -qF 'applying density/ack only' "$APPF" \
    && [ "$(grep -c 'mktemp "$SYS/settings.app.XXXXXX"' "$APPF")" -ge 2 ] \
    && ! grep -qF 'settings.app.tmp.$$' "$APPF" \
    && grep -q '^appprof_rebuild_fg()' "$APPF" \
    && [ "$(grep -c 'ap_new=$(_appprof_compute_app_lines' "$APPF")" -ge 2 ] \
    && grep -qF "grep -q '^KFB_FLASH='" "$APPF" \
    && ! grep -q 'for apc_k' "$APPF" \
    && grep -qF 'type appprof_rebuild_fg >/dev/null 2>&1' "$SET" \
    && grep -qF '[ "$k" = KFB_FLASH ] && appprof_key_changed=1' "$SET" \
    && [ -n "$APR_BODY" ] && printf '%s\n' "$APR_BODY" | grep -q '_appprof_unlock' \
    && [ -n "$af_unlock" ] && [ -n "$af_send" ] && [ "$af_unlock" -lt "$af_send" ] \
    && ! printf '%s\n' "$APR_BODY" | grep -qE 'NEWWIN|appprof_density|appprof_ack|epd_send|settings_load'; then
    ok "P0-2 static: injectable UPTIME_FILE clock + zero-fork fast lock + mtime no-owner recovery + 8 s owned timeout, timeout still runs density/ack, unique settings.app mktemp, KFB_FLASH-only override, rebuild ordering/side-effect free"
else
    fail "P0-2 static: lock/mktemp/FLASH-only override/rebuild ordering missing"
fi
VDS=$TOP/host/kobo/boot/veradroid.sh
if [ "$(grep -c 'rm -rf "$W/appprof.lock"' "$VDS")" -ge 2 ]; then
    ok "P0-2 cold start: veradroid.sh clears W/appprof.lock alongside settings.app/appprof.pkg"
else
    fail "P0-2 cold start: veradroid.sh does not clear a crashed appprof.lock"
fi
rebuild_ln=$(awk '/^settings_apply\(\) \{/{f=1} f&&/appprof_rebuild_fg/{print NR; exit}' "$SET")
load_ln=$(awk '/^settings_apply\(\) \{/{f=1} f&&/^    settings_load$/{print NR; exit}' "$SET")
if [ -n "$rebuild_ln" ] && [ -n "$load_ln" ] && [ "$rebuild_ln" -lt "$load_ln" ]; then
    ok "P0-2 settings_apply: appprof_rebuild_fg runs before settings_load/settings_publish/EPD"
else
    fail "P0-2 settings_apply: rebuild does not run before settings_load"
fi

check_appprof_flash() (
    set +eu
    D=$T/p02-appprof; rm -rf "$D"; mkdir -p "$D/w" "$D/x/ctl" "$D/sys" || exit 1
    # Injectable uptime clock for settings_apply's real staging filename.
    printf '1234.56 1000.00\n' > "$D/uptime" || exit 1
    UPTIME_FILE=$D/uptime; export UPTIME_FILE
    W=$D/w; X=$D/x; SYS=$D/sys; VD=$TOP/host/kobo; R=$D/r
    export W X SYS VD R
    VD_COMMON_HELPERS_ONLY=1 . "$TOP/host/kobo/boot/lib/common.sh" || exit 1
    . "$APPF" || exit 1
    . "$SET" || exit 1
    t() { printf '%s\n' "$*" >> "$D/log"; }
    stat() {
        if [ "$1" = "-c" ] && [ "$2" = "%u" ]; then echo 0; return 0; fi
        if [ "$1" = "-c" ] && [ "$2" = "%h" ]; then echo 1; return 0; fi
        command stat "$@"
    }
    settings_conf_set() {
        _k=$1; _v=$2
        printf '%s\n' "$sfile" >> "$D/sfile.seen"
        touch "$SYS/settings.conf"
        grep -v "^$_k=" "$SYS/settings.conf" > "$SYS/settings.conf.tmp" 2>/dev/null || :
        case "$_v" in ''|default) ;; *) printf '%s=%s\n' "$_k" "$_v" >> "$SYS/settings.conf.tmp" ;; esac
        mv -f "$SYS/settings.conf.tmp" "$SYS/settings.conf"
        return 0
    }
    appprof_density_fg() { printf 'density\n' >> "$D/calls"; }
    appprof_ack() { printf 'ack\n' >> "$D/calls"; }
    appprof_send() { printf 'send\n' >> "$D/calls"; }
    settings_load() { printf 'load\n' >> "$D/calls"; cp "$SYS/settings.app" "$SYS/settings.app.seen" 2>/dev/null || :; }
    settings_publish() { :; }
    epd_send() { printf '%s\n' "$*" >> "$D/epd"; }
    epd_send_scroll() { :; }; skia_opt_sync() { :; }; gestures_write() { :; }
    rotate_apply() { :; }; status_write() { :; }; kobo_hall_wakeup_sync() { :; }
    appprof_publish
    appprof_fg com.tencent.weread.eink >/dev/null 2>&1 || exit 1
    # A. No KFB_FLASH in settings.conf: built-in WeRead FLASH=10 and tuned Kobo keys survive.
    grep -qx 'KFB_FLASH=10' "$SYS/settings.app" || exit 1
    grep -qx 'KFB_MODE=1' "$SYS/settings.app" || exit 1
    grep -qx 'KFB_HOLD=40' "$SYS/settings.app" || exit 1
    grep -qx 'KFB_SETTLE=30' "$SYS/settings.app" || exit 1
    grep -qx 'KFB_PACE=1' "$SYS/settings.app" || exit 1
    # B. Global KFB_FLASH=6 (plus deliberately different MODE/HOLD/SETTLE/PACE):
    #    global FLASH wins, but the built-in Kobo MODE/HOLD/SETTLE/PACE are preserved.
    printf 'KFB_FLASH=6\nKFB_MODE=2\nKFB_HOLD=70\nKFB_SETTLE=0\nKFB_PACE=0\n' > "$SYS/settings.conf" || exit 1
    : > "$D/epd"
    printf 'KFB_FLASH=6\n' > "$X/ctl/settings.new" || exit 1
    settings_apply >/dev/null 2>&1 || exit 1
    [ "$(head -n 1 "$D/sfile.seen" 2>/dev/null)" = "$W/settings.apply.$$.123456" ] || exit 1
    ! grep -q '^KFB_FLASH=' "$SYS/settings.app" || exit 1
    grep -qx 'KFB_MODE=1' "$SYS/settings.app" || exit 1
    grep -qx 'KFB_HOLD=40' "$SYS/settings.app" || exit 1
    grep -qx 'KFB_SETTLE=30' "$SYS/settings.app" || exit 1
    grep -qx 'KFB_PACE=1' "$SYS/settings.app" || exit 1
    ! grep -q '^KFB_FLASH=' "$SYS/settings.app.seen" || exit 1
    [ "$(grep -c '^SET ' "$D/epd")" = 1 ] || exit 1
    # C. Explicit per-app override still beats the global value.
    printf 'com.tencent.weread.eink KFB_FLASH=20\n' > "$SYS/settings.apps" || exit 1
    appprof_publish || exit 1
    [ "$(appprof_src com.tencent.weread.eink)" = ub ] || exit 1
    rm -f "$W/appprof.pkg"
    appprof_fg com.tencent.weread.eink >/dev/null 2>&1 || exit 1
    grep -qx 'KFB_FLASH=20' "$SYS/settings.app" || exit 1
    # D. appprof_rebuild_fg updates settings.app with no NEWWIN/density/ack/send/load/EPD.
    rm -f "$SYS/settings.apps"
    appprof_publish || exit 1
    printf 'KFB_MODE=1\nKFB_FLASH=10\nKFB_SETTLE=30\nKFB_HOLD=40\nKFB_PACE=1\n' > "$SYS/settings.app" || exit 1
    : > "$D/calls"; : > "$D/epd"
    appprof_rebuild_fg || exit 1
    ! grep -q '^KFB_FLASH=' "$SYS/settings.app" || exit 1
    grep -qx 'KFB_MODE=1' "$SYS/settings.app" || exit 1
    [ ! -s "$D/calls" ] || exit 1
    [ ! -s "$D/epd" ] || exit 1
    [ "$(cat "$W/appprof.pkg")" = com.tencent.weread.eink ] || exit 1
    # E. Only FLASH is overridden. CONTRAST/LIGHTF/DARKEN are built-in tuned
    # values for this app and must survive a global settings change.
    printf 'com.test.visual b KFB_FLASH=10;KFB_CONTRAST=1.9;KFB_LIGHTF=3;KFB_DARKEN=2;KFB_MODE=1\n' > "$X/appprof" || exit 1
    printf 'KFB_FLASH=6\nKFB_CONTRAST=1.3\nKFB_LIGHTF=1\nKFB_DARKEN=0\nKFB_MODE=2\n' > "$SYS/settings.conf" || exit 1
    printf 'com.test.visual\n' > "$W/appprof.pkg" || exit 1
    : > "$D/calls"
    appprof_rebuild_fg || exit 1
    ! grep -q '^KFB_FLASH=' "$SYS/settings.app" || exit 1
    grep -qx 'KFB_CONTRAST=1.9' "$SYS/settings.app" || exit 1
    grep -qx 'KFB_LIGHTF=3' "$SYS/settings.app" || exit 1
    grep -qx 'KFB_DARKEN=2' "$SYS/settings.app" || exit 1
    grep -qx 'KFB_MODE=1' "$SYS/settings.app" || exit 1
    [ ! -s "$D/calls" ] || exit 1
    # F. A global CONTRAST change must NOT trigger the app-profile rebuild.
    # settings.conf still has KFB_FLASH=6, so a rebuild would strip FLASH=10.
    printf 'KFB_MODE=1\nKFB_FLASH=10\nKFB_CONTRAST=1.9\nKFB_LIGHTF=3\nKFB_DARKEN=2\n' > "$SYS/settings.app" || exit 1
    printf 'KFB_CONTRAST=1.5\n' > "$X/ctl/settings.new" || exit 1
    settings_apply >/dev/null 2>&1 || exit 1
    grep -qx 'KFB_FLASH=10' "$SYS/settings.app" || exit 1
    grep -qx 'KFB_CONTRAST=1.9' "$SYS/settings.app" || exit 1
    grep -qx 'KFB_CONTRAST=1.5' "$SYS/settings.conf" || exit 1
    exit 0
)
if check_appprof_flash; then
    ok "P0-2 appprof fixture: builtin FLASH=10 kept by default; global FLASH=6 wins while MODE/HOLD/SETTLE/PACE stay; CONTRAST/LIGHTF/DARKEN never stripped; per-app FLASH=20 wins; non-FLASH apply does not rebuild; rebuild_fg is side-effect-free"
else
    fail "P0-2 appprof fixture: override is not FLASH-only, Kobo tuned keys clobbered, per-app lost, or rebuild caused side effects"
fi

check_appprof_lock() (
    set +eu
    D=$T/p02-lock; rm -rf "$D"; mkdir -p "$D/w" || exit 1
    W=$D/w
    . "$APPF" || exit 1
    _appprof_lock || exit 1
    [ -d "$W/appprof.lock" ] || exit 1
    [ -n "$_appprof_lock_tok" ] || exit 1
    _appprof_unlock || exit 1
    [ ! -d "$W/appprof.lock" ] || exit 1
    # Stale owner (old timestamp, dead pid) is reclaimed instead of blocking fg.
    mkdir "$W/appprof.lock" || exit 1
    printf '999999 %s stale-owner\n' "$(( $(date +%s) - 10 ))" > "$W/appprof.lock/owner" || exit 1
    _appprof_lock || exit 1
    _appprof_unlock || exit 1
    [ ! -d "$W/appprof.lock" ] || exit 1
    exit 0
)
if check_appprof_lock; then
    ok "P0-2 appprof lock fixture: mkdir lock + unique token, unlock removes it, stale owner timestamp reclaimed"
else
    fail "P0-2 appprof lock fixture: lock create/unlock/stale recovery broken"
fi

check_appprof_lock_no_owner() (
    set +eu
    D=$T/p02-lock-noowner; rm -rf "$D"; mkdir -p "$D/w" || exit 1
    W=$D/w
    . "$APPF" || exit 1
    mkdir "$W/appprof.lock" || exit 1
    touch -t 200001010000 "$W/appprof.lock" || exit 1
    t0=$(date +%s)
    _appprof_lock || exit 1
    t1=$(date +%s)
    [ -n "$_appprof_lock_tok" ] || exit 1
    [ $((t1 - t0)) -le 1 ] || exit 1
    _appprof_unlock || exit 1
    [ ! -d "$W/appprof.lock" ] || exit 1
    exit 0
)
if check_appprof_lock_no_owner; then
    ok "P0-2 appprof lock fixture: empty ownerless lock with backdated dir mtime is reclaimed immediately from mtime, not after the 2 s wait"
else
    fail "P0-2 appprof lock fixture: no-owner stale directory still deadlocks/times out"
fi

# Behavioral 8 s timeout test: the owner pid is a real live process, so only the
# injected UPTIME_FILE clock can decide stale (>=8 s) vs fresh (<8 s).
check_appprof_lock_live_pid() (
    set +eu
    D=$T/p02-lock-live; rm -rf "$D"; mkdir -p "$D/w" || exit 1
    W=$D/w
    . "$APPF" || exit 1
    printf '100.00 50.00\n' > "$D/uptime" || exit 1
    UPTIME_FILE=$D/uptime; export UPTIME_FILE
    sleep 30 >/dev/null 2>&1 &
    holder=$!
    trap '[ -n "${holder:-}" ] && kill "$holder" 2>/dev/null || true' EXIT
    # 1. Stale owned lock (91 -> now 100 = 9 s) with a LIVE pid: must be reclaimed
    #    immediately and re-owned with the current token.
    mkdir "$W/appprof.lock" || exit 1
    printf '%s 91 tok-old\n' "$holder" > "$W/appprof.lock/owner" || exit 1
    _appprof_lock || exit 1
    [ -n "$_appprof_lock_tok" ] || exit 1
    read -r _ll_pid _ll_ts _ll_tok _ll_rest < "$W/appprof.lock/owner" || exit 1
    [ "$_ll_pid" = "$$" ] || exit 1
    [ "$_ll_ts" = 100 ] || exit 1
    [ "$_ll_tok" = "$_appprof_lock_tok" ] || exit 1
    _appprof_unlock || exit 1
    [ ! -d "$W/appprof.lock" ] || exit 1
    # 2. Fresh owned lock (95 -> now 100 = 5 s) with the same LIVE pid: a contender
    #    must NOT steal it. APPPROF_LOCK_TRIES=2 keeps the failed wait at ~0.05 s.
    mkdir "$W/appprof.lock" || exit 1
    printf '%s 95 tok-fresh\n' "$holder" > "$W/appprof.lock/owner" || exit 1
    APPPROF_LOCK_TRIES=2
    _appprof_lock && exit 1
    [ -z "${_appprof_lock_tok:-}" ] || exit 1
    read -r _ll_pid _ll_ts _ll_tok _ll_rest < "$W/appprof.lock/owner" || exit 1
    [ "$_ll_pid" = "$holder" ] || exit 1
    [ "$_ll_ts" = 95 ] || exit 1
    [ "$_ll_tok" = tok-fresh ] || exit 1
    rm -rf "$W/appprof.lock"
    kill "$holder" 2>/dev/null || true
    wait "$holder" 2>/dev/null || true
    holder=
    trap - EXIT
    exit 0
)
if check_appprof_lock_live_pid; then
    ok "P0-2 appprof lock fixture: live-pid owner reclaimed at 9 s (injected UPTIME_FILE), fresh 5 s lock not stolen with APPPROF_LOCK_TRIES=2"
else
    fail "P0-2 appprof lock fixture: live-pid 8 s stale reclaim or fresh-lock protection broken"
fi

check_appprof_lock_timeout_density() (
    set +eu
    D=$T/p02-timeout; rm -rf "$D"; mkdir -p "$D/w" "$D/x" "$D/s" || exit 1
    W=$D/w; X=$D/x; SYS=$D/s
    export W X SYS
    VD_COMMON_HELPERS_ONLY=1 . "$TOP/host/kobo/boot/lib/common.sh" || exit 1
    . "$APPF" || exit 1
    t() { :; }
    _appprof_lock() { return 1; }
    appprof_density_fg() { printf '%s\n' "$1" > "$D/density"; }
    appprof_fg com.test.app >/dev/null 2>&1 || exit 1
    [ "$(cat "$D/density")" = com.test.app ] || exit 1
    [ "$(cat "$X/density.fg")" = com.test.app ] || exit 1
    [ ! -e "$SYS/settings.app" ] || exit 1
    exit 0
)
if check_appprof_lock_timeout_density; then
    ok "P0-2 appprof lock fixture: fg lock timeout still runs appprof_density_fg and writes X/density.fg via appprof_ack"
else
    fail "P0-2 appprof lock fixture: fg lock timeout skips density/ack and can hang the launcher"
fi

if grep -q 'private static final String\[\] FLASH_V = { "0", "1", "3", "6", "8", "10", "20" };' "$J/Panel.java" \
    && grep -q '"10 页", "20 页"' "$J/Panel.java"; then
    ok "P0-2 Panel: FLASH_V and the segmented labels both carry 10/20-page steps"
else
    fail "P0-2 Panel: 10/20-page steps missing from FLASH_V or labels"
fi

kobo_timing_report core
fi  # kobo_test_want core

# ---------------------------------------------------------------------------
# Modular suites (P2): tests/kobo/*-test.sh
#
# Each module is a standalone POSIX-sh script that sources tests/kobo/lib.sh,
# prints PASS/FAIL/SKIP lines and ends with a machine-readable SUMMARY line.
# With no KOBO_TEST_ONLY the modules run after the core suite; with
# KOBO_TEST_ONLY=audio,fonts,vinput only those modules run (core only when
# "core" is listed), which keeps targeted Kobo checks to a few seconds.
# ---------------------------------------------------------------------------
for kobo_m in "$TOP"/tests/kobo/*-test.sh; do
    [ -f "$kobo_m" ] || continue
    kobo_file=${kobo_m##*/}
    kobo_mod=$(kobo_module_name "$kobo_file") || continue
    kobo_test_want "$kobo_mod" || continue

    kobo_out=$T/module-$kobo_mod.out
    kobo_err=$T/module-$kobo_mod.err
    kobo_rc=0
    kobo_timing_begin
    sh "$kobo_m" > "$kobo_out" 2> "$kobo_err" || kobo_rc=$?
    cat "$kobo_out"
    if [ -s "$kobo_err" ]; then cat "$kobo_err" >&2; fi
    kobo_timing_report "$kobo_mod"

    kobo_sum=$(grep '^SUMMARY: ' "$kobo_out" | tail -n 1 || true)
    _mp=0 _mf=0 _ms=0
    if [ -n "$kobo_sum" ]; then
        kobo_counts=$(kobo_summary_counts "$kobo_sum")
        _mp=${kobo_counts%% *}
        kobo_rest=${kobo_counts#* }
        _mf=${kobo_rest%% *}
        _ms=${kobo_rest#* }
        PASS=$((PASS + _mp))
        FAIL=$((FAIL + _mf))
        SKIP=$((SKIP + _ms))
    fi
    # A module that crashed/was interrupted before printing its summary must
    # fail the overall run even though its own counters never made it out.
    if [ "$kobo_rc" -ne 0 ] && { [ -z "$kobo_sum" ] || [ "$_mf" -eq 0 ]; }; then
        fail "module $kobo_mod failed (exit $kobo_rc)"
    fi
done

[ "$FAIL" -eq 0 ] || exit 1
if [ "${REQUIRE_ALL:-0}" = 1 ] && [ "$SKIP" -gt 0 ]; then
    echo "FAIL: REQUIRE_ALL=1 but $SKIP check group(s) were skipped" >&2
    exit 1
fi
if [ "$SKIP" -gt 0 ]; then
    echo "SUMMARY: $SKIP check group(s) SKIPPED (optional tooling unavailable; see SKIP lines above)"
fi
echo "ALL KOBO LIBRA 2 STATIC CHECKS PASSED"
