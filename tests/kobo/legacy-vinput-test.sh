#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Kobo shipped input/legacy/vinput.c tests.
#
# Part A: cross-compile the real vinput.c for ARMv7 Cortex-A9 with Zig
#         (arm-linux-musleabihf, same target flags as tools/kobo/build-kobo-bin.sh).
#         Compile-only, so a syntax/type/ARM-target regression is caught on macOS
#         and Ubuntu without linking the whole static Kobo binary.
# Part B: extract the pure page-key/axis-transform helpers from the same source
#         and exercise them in a host C harness:
#           - pk_long_safe_on_press(): only "clear" may fire on key-down
#           - pk_is_next(): rotation (0/90/180/270) + KEY_SWAP direction matrix
#           - xform_event(): --swap-xy coordinate mapping/flips/clamping
#           - edge_hold_for(): top-edge hold floor (250 ms, 500 ms on a down drag)
#
# Run standalone:  sh tests/kobo/legacy-vinput-test.sh
# Via the suite:   KOBO_TEST_ONLY=vinput sh tests/kobo-libra2-test.sh
set -eu

TOP=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
T=$(mktemp -d "${TMPDIR:-/tmp}/vd-kobo-vinput.XXXXXX")
trap 'rm -rf "$T"' EXIT
. "$TOP/tests/kobo/lib.sh"

SRC=$TOP/input/legacy/vinput.c
if [ ! -f "$SRC" ]; then
    fail "legacy-vinput: input/legacy/vinput.c is missing"
    kobo_summary vinput
    exit $?
fi

# ---------------------------------------------------------------------------
# Part A: ARMv7 cross-compile (Zig)
# ---------------------------------------------------------------------------
if kobo_find_zig; then
    mkdir -p "$T/zig-cache"
    if ZIG_GLOBAL_CACHE_DIR="$T/zig-cache" ZIG_LOCAL_CACHE_DIR="$T/zig-cache" \
        "$KOBO_ZIG" cc -target arm-linux-musleabihf -mcpu=cortex_a9 -mfpu=neon -O2 \
        -Wall -Wextra -Werror=implicit-function-declaration \
        -c "$SRC" -o "$T/vinput-arm.o" 2>"$T/zig.err"; then
        # Verify a real 32-bit little-endian ARM relocatable object was produced
        # (ELF magic, ELFCLASS32, ELFDATA2LSB, ET_REL, EM_ARM=0x28).
        set -- $(od -An -v -tx1 -N24 "$T/vinput-arm.o")
        if [ "${1:-}" = 7f ] && [ "${2:-}" = 45 ] && [ "${3:-}" = 4c ] && [ "${4:-}" = 46 ] &&
            [ "${5:-}" = 01 ] && [ "${6:-}" = 01 ] &&
            [ "${17:-}" = 01 ] && [ "${18:-}" = 00 ] &&
            [ "${19:-}" = 28 ] && [ "${20:-}" = 00 ] && [ -s "$T/vinput-arm.o" ]; then
            ok "legacy-vinput: ARMv7 Cortex-A9 cross-compile of input/legacy/vinput.c succeeds (ELF32 ARM object)"
        else
            fail "legacy-vinput: ARMv7 compile produced a non-ARM/non-ELF32 object"
        fi
    else
        cat "$T/zig.err" >&2
        fail "legacy-vinput: ARMv7 Cortex-A9 cross-compile of input/legacy/vinput.c failed"
    fi
else
    skip "legacy-vinput: Zig not available (ARMv7 cross-compile skipped)"
fi

# ---------------------------------------------------------------------------
# Part B: host behavioral tests for the pure helpers
# ---------------------------------------------------------------------------
CC_BIN=${CC:-cc}
if ! command -v "$CC_BIN" >/dev/null 2>&1; then
    skip "legacy-vinput: host C compiler not available (behavioral tests skipped)"
    kobo_summary vinput
    exit $?
fi

# Copy exactly the shipped implementation, not a reimplementation.
extract_fn() {
    awk -v start="$1" '
        $0 == start { found = 1 }
        found { print }
        found && $0 == "}" { exit }
    ' "$SRC"
}

{
    cat <<'CEOF'
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

/* Minimal linux/input.h surface used by the extracted helpers. */
#define KEY_PAGEUP        104
#define KEY_PAGEDOWN      109
#define EV_ABS            3
#define ABS_X             0x00
#define ABS_Y             0x01
#define ABS_MT_POSITION_X 0x35
#define ABS_MT_POSITION_Y 0x36

struct input_event {
    unsigned short type;
    unsigned short code;
    int value;
};

static int ROT = 0, KEY_SWAP = 0;

/* Minimal enum/global surface for the extracted edge_hold_for(). */
enum mode { IDLE, PENDING, PASS, EDGE_B, EDGE_T, EDGE_L, TWO, SWALLOW, EDGE_FWD, EDGE_ARM };
static int EDGE_HOLD_MS = 60;

/* ---- extracted verbatim from input/legacy/vinput.c ---- */
CEOF
    extract_fn 'static int pk_is_next(int code)'
    printf '\n'
    extract_fn 'static int pk_long_safe_on_press(const char *act)'
    printf '\n'
    extract_fn 'static int edge_hold_for(enum mode m, int dy)'
    printf '\n'
    cat <<'CEOF'

static int SWAP_XY = 0, FLIP_X = 0, FLIP_Y = 0, PW = 1264, PH = 1680;
CEOF
    extract_fn 'static void xform_event(struct input_event *e)'
    cat <<'CEOF'
/* ---- test harness ---- */
static int failures;

static void expect(int cond, const char *what) {
    if (!cond) {
        fprintf(stderr, "vinput host: FAIL: %s\n", what);
        failures++;
    }
}

/* Production only passes key->long_action (a gconf string), never NULL, so
 * pk_long_safe_on_press() is only exercised with real NUL-terminated strings
 * here: no undefined-behaviour child-crash probe. */
static void policy_tests(void) {
    expect(pk_long_safe_on_press("clear") == 1, "\"clear\" is safe on press");
    expect(pk_long_safe_on_press("back") == 0, "\"back\" must wait for release");
    expect(pk_long_safe_on_press("home") == 0, "\"home\" must wait for release");
    expect(pk_long_safe_on_press("kindle") == 0, "\"kindle\" must wait for release");
    expect(pk_long_safe_on_press("sleep") == 0, "\"sleep\" must wait for release");
    expect(pk_long_safe_on_press("invert") == 0, "\"invert\" must wait for release");
    expect(pk_long_safe_on_press("") == 0, "empty long action is not on-press safe");
    expect(pk_long_safe_on_press("CLEAR") == 0, "\"CLEAR\" is not the gconf action");
    expect(pk_long_safe_on_press("clear ") == 0, "\"clear \" is not the gconf action");
}

static void edgehold_tests(void) {
    EDGE_HOLD_MS = 60;
    expect(edge_hold_for(EDGE_B, 0) == 60, "EDGE_B returns EDGE_HOLD_MS=60");
    expect(edge_hold_for(EDGE_B, 40) == 60, "EDGE_B ignores dy and returns EDGE_HOLD_MS=60");
    expect(edge_hold_for(EDGE_T, 0) == 250, "EDGE_T dy=0 floors at 250 ms (EDGE_HOLD_MS=60)");
    expect(edge_hold_for(EDGE_T, 12) == 250, "EDGE_T dy=12 floors at 250 ms (EDGE_HOLD_MS=60)");
    EDGE_HOLD_MS = 140;
    expect(edge_hold_for(EDGE_T, 0) == 250, "EDGE_T dy=0 floors at 250 ms (EDGE_HOLD_MS=140)");
    expect(edge_hold_for(EDGE_T, 12) == 250, "EDGE_T dy=12 floors at 250 ms (EDGE_HOLD_MS=140)");
    expect(edge_hold_for(EDGE_T, 13) == 500, "EDGE_T dy=13 raises 140 to 500 ms");
    EDGE_HOLD_MS = 300;
    expect(edge_hold_for(EDGE_T, 0) == 300, "EDGE_T dy=0 keeps EDGE_HOLD_MS=300");
    expect(edge_hold_for(EDGE_T, 12) == 300, "EDGE_T dy=12 keeps EDGE_HOLD_MS=300");
    expect(edge_hold_for(EDGE_T, 13) == 500, "EDGE_T dy=13 raises 300 to 500 ms");
    EDGE_HOLD_MS = 600;
    expect(edge_hold_for(EDGE_T, 12) == 600, "EDGE_T dy=12 keeps EDGE_HOLD_MS=600");
    expect(edge_hold_for(EDGE_T, 20) == 600, "EDGE_T dy=20 keeps EDGE_HOLD_MS=600");
    EDGE_HOLD_MS = 60;
}

/* Hard-coded expected next-page result for [ROT 0/90/180/270][KEY_SWAP 0/1]. */
static const int next_expected[4][2] = {
    { 1, 0 },   /* ROT 0   */
    { 1, 0 },   /* ROT 90  */
    { 0, 1 },   /* ROT 180 */
    { 0, 1 }    /* ROT 270 */
};

static void rotation_tests(void) {
    static const int rot[4] = { 0, 90, 180, 270 };
    static const int codes_next[] = { 193, KEY_PAGEDOWN };
    static const int codes_prev[] = { 194, KEY_PAGEUP };
    char what[160];
    for (int ri = 0; ri < 4; ri++) {
        for (int sw = 0; sw < 2; sw++) {
            ROT = rot[ri];
            KEY_SWAP = sw;
            for (size_t i = 0; i < sizeof(codes_next) / sizeof(codes_next[0]); i++) {
                int want = next_expected[ri][sw];
                int got = pk_is_next(codes_next[i]);
                snprintf(what, sizeof(what),
                         "pk_is_next(%d) rot=%d swap=%d -> %d (want %d)",
                         codes_next[i], ROT, KEY_SWAP, got, want);
                expect(got == want, what);
            }
            for (size_t i = 0; i < sizeof(codes_prev) / sizeof(codes_prev[0]); i++) {
                int want = !next_expected[ri][sw];
                int got = pk_is_next(codes_prev[i]);
                snprintf(what, sizeof(what),
                         "pk_is_next(%d) rot=%d swap=%d -> %d (want %d)",
                         codes_prev[i], ROT, KEY_SWAP, got, want);
                expect(got == want, what);
            }
        }
    }
    ROT = 0;
    KEY_SWAP = 0;
}

static struct input_event ev(unsigned short type, unsigned short code, int value) {
    struct input_event e;
    e.type = type;
    e.code = code;
    e.value = value;
    return e;
}

static void expect_ev(struct input_event e, unsigned short type,
                      unsigned short code, int value, const char *what) {
    expect(e.type == type && e.code == code && e.value == value, what);
}

static void swapxy_tests(void) {
    /* Kobo Libra 2 Elan: raw X (0..1679) -> portrait Y, raw Y (0..1263) -> X. */
    PW = 1264;
    PH = 1680;
    SWAP_XY = 1; FLIP_X = 0; FLIP_Y = 0;

    struct input_event e = ev(EV_ABS, ABS_MT_POSITION_X, 100);
    xform_event(&e);
    expect_ev(e, EV_ABS, ABS_MT_POSITION_Y, 100, "swap-xy: MT raw X -> logical Y");

    e = ev(EV_ABS, ABS_MT_POSITION_Y, 200);
    xform_event(&e);
    expect_ev(e, EV_ABS, ABS_MT_POSITION_X, 200, "swap-xy: MT raw Y -> logical X");

    e = ev(EV_ABS, ABS_X, 100);
    xform_event(&e);
    expect_ev(e, EV_ABS, ABS_Y, 100, "swap-xy: single-touch raw X -> logical Y");

    e = ev(EV_ABS, ABS_Y, 200);
    xform_event(&e);
    expect_ev(e, EV_ABS, ABS_X, 200, "swap-xy: single-touch raw Y -> logical X");

    e = ev(EV_ABS, ABS_MT_POSITION_Y, 2000);
    xform_event(&e);
    expect_ev(e, EV_ABS, ABS_MT_POSITION_X, PW - 1, "swap-xy: raw Y clamps to PW-1");

    e = ev(EV_ABS, ABS_MT_POSITION_X, -5);
    xform_event(&e);
    expect_ev(e, EV_ABS, ABS_MT_POSITION_Y, 0, "swap-xy: negative raw X clamps to 0");

    SWAP_XY = 1; FLIP_X = 1; FLIP_Y = 0;
    e = ev(EV_ABS, ABS_MT_POSITION_Y, 100);
    xform_event(&e);
    expect_ev(e, EV_ABS, ABS_MT_POSITION_X, PW - 1 - 100, "swap-xy: FLIP_X mirrors logical X");

    SWAP_XY = 1; FLIP_X = 0; FLIP_Y = 1;
    e = ev(EV_ABS, ABS_MT_POSITION_X, 100);
    xform_event(&e);
    expect_ev(e, EV_ABS, ABS_MT_POSITION_Y, PH - 1 - 100, "swap-xy: FLIP_Y mirrors logical Y");

    SWAP_XY = 0; FLIP_X = 0; FLIP_Y = 0;
    e = ev(EV_ABS, ABS_MT_POSITION_X, 777);
    xform_event(&e);
    expect_ev(e, EV_ABS, ABS_MT_POSITION_X, 777, "no transform leaves axes untouched");

    SWAP_XY = 1;
    e = ev(1 /* EV_KEY */, ABS_MT_POSITION_X, 55);
    xform_event(&e);
    expect_ev(e, 1, ABS_MT_POSITION_X, 55, "swap-xy ignores non-ABS events");
    SWAP_XY = 0;
}

int main(int argc, char **argv) {
    if (argc != 2) {
        fprintf(stderr, "usage: %s policy|rotation|swapxy\n", argv[0]);
        return 2;
    }
    if (strcmp(argv[1], "policy") == 0) policy_tests();
    else if (strcmp(argv[1], "rotation") == 0) rotation_tests();
    else if (strcmp(argv[1], "swapxy") == 0) swapxy_tests();
    else if (strcmp(argv[1], "edgehold") == 0) edgehold_tests();
    else {
        fprintf(stderr, "unknown scenario: %s\n", argv[1]);
        return 2;
    }
    if (failures) {
        fprintf(stderr, "vinput host: %d check(s) failed in %s\n", failures, argv[1]);
        return 1;
    }
    return 0;
}
CEOF
} > "$T/vinput_host_test.c"

if ! "$CC_BIN" -std=c11 -Wall -Wextra -O1 \
    -o "$T/vinput-host-test" "$T/vinput_host_test.c" 2>"$T/cc.err"; then
    cat "$T/cc.err" >&2
    fail "legacy-vinput: host behavioral harness failed to extract/compile vinput.c helpers"
    kobo_summary vinput
    exit 1
fi

vinput_case() {
    _vc_name=$1
    _vc_desc=$2
    if "$T/vinput-host-test" "$_vc_name"; then
        ok "$_vc_desc"
    else
        fail "$_vc_desc"
    fi
}

vinput_case policy \
    "legacy-vinput: pk_long_safe_on_press accepts only \"clear\" (back/home/kindle/sleep/invert/empty rejected)"
vinput_case rotation \
    "legacy-vinput: pk_is_next page direction matches 0/90/180/270 rotation with KEY_SWAP=0 and =1"
vinput_case swapxy \
    "legacy-vinput: --swap-xy maps raw X/Y to logical Y/X, applies flips and clamps to panel bounds"
vinput_case edgehold \
    "legacy-vinput: edge_hold_for keeps EDGE_B at EDGE_HOLD_MS; EDGE_T floors at 250 ms, 500 ms on dy>12, keeps longer configured holds"

kobo_summary vinput
