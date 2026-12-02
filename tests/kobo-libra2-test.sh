#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Source and host-side regression checks for the Kobo Libra 2 port.
set -eu

TOP=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
T=$(mktemp -d "${TMPDIR:-/tmp}/vd-kobo-tests.XXXXXX")
trap 'rm -rf "$T"' EXIT
FAIL=0
ok()   { echo "PASS: $*"; }
fail() { echo "FAIL: $*" >&2; FAIL=$((FAIL + 1)); }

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
grep -q 'libkobo_madvise.so' "$TOP/host/kobo/boot/lib/afterboot.sh" \
    && grep -q 'libkobo_madvise.so' "$TOP/host/kobo/boot/ashell.sh" \
    && ok "adb_sh and ashell.sh export libkobo_madvise.so LD_PRELOAD" || fail "missing LD_PRELOAD in adb_sh/ashell.sh"
grep -q 'state/kobo-screen.raw' "$TOP/host/kobo/boot/lib/framework.sh" \
    && ok "framework.sh stores kobo-screen.raw on disk" || fail "framework.sh still uses tmpfs for screen backup"
check_koreader() {
    plugin=$TOP/host/kobo/koplugin/$1.koplugin
    grep -Eq "^[[:space:]]*name[[:space:]]*=[[:space:]]*\"$1\"[[:space:]]*,?[[:space:]]*$" "$plugin/_meta.lua" &&
        grep -Fxq "local VD = \"/mnt/onboard/.adds/$2\"" "$plugin/main.lua" &&
        grep -Fxq 'local BOOT = VD .. "/boot/veradroid.sh"' "$plugin/main.lua"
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
if python3 - "$TOP/android/packages/VeraHome/src" > "$T/kindle-java" <<'PY'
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
        grep -Fq "\"dalvik.vm.heapminfree\")) setting = \"$WEREAD_HEAP_MINFREE\";" "$TOP/tools/kobo/libkobo_madvise.c" &&
        grep -Fq "\"dalvik.vm.heapmaxfree\")) setting = \"$WEREAD_HEAP_MAXFREE\";" "$TOP/tools/kobo/libkobo_madvise.c" &&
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
    printf '%s\n' SLEEP_TIMEOUT=900 > "$SYS/settings.conf"
    touch -t 200001010000 "$W/sleep.cfg.seen" || exit 1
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
    awk '/^static int (str_has|skip_weread_log_sync)\(/ || /^int (fsync|fdatasync)\(/ { copy = 1 }
         copy { print; if ($0 == "}") copy = 0 }' \
        "$TOP/tools/kobo/libkobo_madvise.c" >> "$T/weread-sync.c" || return 1
    cat >> "$T/weread-sync.c" <<'C'

int main(void)
{
    const struct { int app; const char *path; int expected; } cases[] = {
        { 1, "/data/weread/logs/wr-book.log", 0 },
        { 1, "/data/weread/logs/wr-book.db-wal", -1 },
        { 1, "/data/weread/databases/WRBook", -1 },
        { 0, "/data/other/logs/wr-book.log", -1 },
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
    ${CC:-cc} -std=c99 -Werror=implicit-function-declaration "$T/weread-sync.c" -o "$T/weread-sync" &&
        "$T/weread-sync"
}
check_weread_sync && ok "WeRead log sync opt-out preserves SQLite WAL and database sync" ||
    fail "unexpected WeRead fsync/fdatasync behavior"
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
if ${CC:-cc} -std=c99 -Wall -Wextra -Werror "$TOP/tools/kobo/wifi-scan.c" -o "$T/vdwifiscan" 2>"$T/vdwifiscan.log"; then
    ok "wifi-scan.c compiles cleanly with -std=c99 -Wall -Wextra -Werror"
else
    fail "wifi-scan.c strict host compile failed: $(cat "$T/vdwifiscan.log")"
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
    && grep -q 'WRTimeReport' "$T/tune-weread-threads.c" \
    && grep -q 'Profile Saver' "$T/tune-weread-threads.c" \
    && grep -q 'setpriority(PRIO_PROCESS, tid, 19)' "$T/tune-weread-threads.c" \
    && grep -q 'setpriority(PRIO_PROCESS, tid, 15)' "$T/tune-weread-threads.c"; then
    ok "WeRead autoflush/BuglyThread/WRTimeReport (nice 19) + Profile Saver (nice 15) demoted"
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
    && grep -q 'OUD_RESULT.tmp.$OUD_PID' "$CMD" \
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
    && grep -qF 'inst.$iname.tmp.$iwpid' "$CMD" \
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
    stat() { if [ "$1" = "-c" ] && [ "$2" = "%Y" ]; then command stat -f %m "$3"; else command stat "$@"; fi; }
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

[ "$FAIL" -eq 0 ] || exit 1
echo "ALL KOBO LIBRA 2 STATIC CHECKS PASSED"
