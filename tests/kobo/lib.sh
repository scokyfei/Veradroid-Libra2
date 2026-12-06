#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Shared helpers for the Kobo host-side test harness.
#
# Sourced by tests/kobo-libra2-test.sh (the full static + behavioral suite) and
# by every tests/kobo/*-test.sh module, so a module also runs standalone:
#
#   sh tests/kobo/audio-kobo-test.sh
#
# This file only defines helpers. It must not run tests or create files.

# Counters are private to this process: always start from zero, even if the
# environment happens to carry PASS/FAIL/SKIP (a stale export must never hide a
# failure or make a suite look green).
PASS=0
FAIL=0
SKIP=0

ok()   { echo "PASS: $*"; PASS=$((PASS + 1)); }
fail() { echo "FAIL: $*" >&2; FAIL=$((FAIL + 1)); }
skip() { echo "SKIP: $*"; SKIP=$((SKIP + 1)); }

# ---------------------------------------------------------------------------
# stat(1) portability
#
# Kobo is BusyBox: stat -c is the only form the device scripts see. macOS/BSD
# stat has no -c, so on a developer Mac we install a shell function named stat
# that maps exactly the formats the harness uses onto BSD stat -f.
#
# Only installed when `stat -c %Y /` fails, so Linux (GNU coreutils/BusyBox)
# keeps the real binary and no wrapper is defined there.
# ---------------------------------------------------------------------------
kobo_stat_shim() {
    if stat -c %Y / >/dev/null 2>&1; then
        return 0
    fi
    # POSIX sh has no local functions; this definition is global, which is what
    # later `stat -c ...` calls in the harness need.
    stat() {
        if [ "$1" = "-c" ]; then
            case "$2" in
                %Y)      command stat -f %m "$3" ;;
                %a)      _m=$(command stat -f '%Mp%Lp' "$3"); printf '%s\n' "${_m#0}" ;;
                %u)      command stat -f %u "$3" ;;
                %g)      command stat -f %g "$3" ;;
                %u:%g)   printf '%s:%s\n' "$(command stat -f %u "$3")" "$(command stat -f %g "$3")" ;;
                %i)      command stat -f %i "$3" ;;
                %h)      command stat -f %l "$3" ;;
                *)       command stat "$@" ;;
            esac
        else
            command stat "$@"
        fi
    }
}

# Backwards-compatible name used by the P2 brief and older fixtures.
vd_stat_init() {
    kobo_stat_shim
}

# Install the shim as soon as the library is sourced. Safe/idempotent: on
# Linux the wrapper is never defined, and a second call is a cheap probe.
vd_stat_init

# ---------------------------------------------------------------------------
# Tool discovery
#
# Both functions set a KOBO_* variable (empty when the tool is unusable) and
# return 0 only when a working tool was found. This keeps `set -e` callers
# simple: `kobo_find_jdk || skip "..."`.
# ---------------------------------------------------------------------------
kobo_find_jdk() {
    KOBO_JAVAC=
    KOBO_JAVA=

    _kfj_cand=${JAVAC:-}
    if [ -n "$_kfj_cand" ] && ! "$_kfj_cand" -version >/dev/null 2>&1; then
        _kfj_cand=
    fi
    if [ -z "$_kfj_cand" ]; then
        _kfj_cand=$TOP/build/tools/jdk17/Contents/Home/bin/javac
        if [ ! -x "$_kfj_cand" ] || ! "$_kfj_cand" -version >/dev/null 2>&1; then
            _kfj_cand=$(command -v javac 2>/dev/null || true)
        fi
    fi
    if [ -z "$_kfj_cand" ] || ! "$_kfj_cand" -version >/dev/null 2>&1; then
        return 1
    fi
    KOBO_JAVAC=$_kfj_cand

    _kfj_java=${JAVA:-}
    if [ -n "$_kfj_java" ] && ! "$_kfj_java" -version >/dev/null 2>&1; then
        _kfj_java=
    fi
    if [ -z "$_kfj_java" ]; then
        case "$KOBO_JAVAC" in
            */*) _kfj_java=${KOBO_JAVAC%/*}/java ;;
            *)   _kfj_java=$(command -v java 2>/dev/null || true) ;;
        esac
        if [ -z "$_kfj_java" ] || [ ! -x "$_kfj_java" ] ||
            ! "$_kfj_java" -version >/dev/null 2>&1; then
            _kfj_java=$TOP/build/tools/jdk17/Contents/Home/bin/java
        fi
    fi
    if [ -z "$_kfj_java" ] || [ ! -x "$_kfj_java" ] ||
        ! "$_kfj_java" -version >/dev/null 2>&1; then
        _kfj_java=$(command -v java 2>/dev/null || true)
    fi
    if [ -n "$_kfj_java" ] && "$_kfj_java" -version >/dev/null 2>&1; then
        KOBO_JAVA=$_kfj_java
    fi
    [ -n "$KOBO_JAVA" ]
}

kobo_find_zig() {
    KOBO_ZIG=
    for _kfz_cand in ${ZIG:-} "$TOP/build/tools/ziglang/zig" "$(command -v zig 2>/dev/null || true)"; do
        [ -n "$_kfz_cand" ] || continue
        if [ -x "$_kfz_cand" ] && "$_kfz_cand" version >/dev/null 2>&1; then
            KOBO_ZIG=$_kfz_cand
            return 0
        fi
    done
    return 1
}

# ---------------------------------------------------------------------------
# Module names
#
# One place maps tests/kobo/<file>-test.sh to the short KOBO_TEST_ONLY name.
# ---------------------------------------------------------------------------
kobo_module_name() {
    case "$1" in
        audio-kobo-test.sh)    echo audio ;;
        fonts-validate-test.sh) echo fonts ;;
        legacy-vinput-test.sh) echo vinput ;;
        *-test.sh)             echo "${1%-test.sh}" ;;
        *)                     return 1 ;;
    esac
}

# ---------------------------------------------------------------------------
# Module selection
#
# KOBO_TEST_ONLY is a comma-separated list of module names:
#   KOBO_TEST_ONLY=audio,fonts,vinput  -> only those three
#   KOBO_TEST_ONLY=core                -> only the big in-file suite
# Unset/empty means "run everything" (core + every module).
# ---------------------------------------------------------------------------
kobo_test_want() {
    _ktw_want=$1
    [ -z "${KOBO_TEST_ONLY:-}" ] && return 0
    _ktw_rest=$KOBO_TEST_ONLY,
    while [ -n "$_ktw_rest" ]; do
        _ktw_item=${_ktw_rest%%,*}
        _ktw_rest=${_ktw_rest#*,}
        [ "$_ktw_item" = "$_ktw_want" ] && return 0
    done
    return 1
}

# ---------------------------------------------------------------------------
# Timing (KOBO_TEST_TIMING=1)
# ---------------------------------------------------------------------------
kobo_now_ms() {
    if command -v python3 >/dev/null 2>&1; then
        python3 -c 'import time; print(int(time.time() * 1000))' 2>/dev/null ||
            printf '%s000\n' "$(date +%s)"
    else
        printf '%s000\n' "$(date +%s)"
    fi
}

kobo_timing_begin() {
    [ "${KOBO_TEST_TIMING:-0}" = 1 ] || return 0
    KOBO_TIMING_T0=$(kobo_now_ms)
}

kobo_timing_report() {
    [ "${KOBO_TEST_TIMING:-0}" = 1 ] || return 0
    _ktr_now=$(kobo_now_ms)
    _ktr_ms=$((_ktr_now - ${KOBO_TIMING_T0:-_ktr_now}))
    [ "$_ktr_ms" -ge 0 ] || _ktr_ms=0
    printf 'TIMING: %s %d.%03ds\n' "$1" "$((_ktr_ms / 1000))" "$((_ktr_ms % 1000))"
}

# ---------------------------------------------------------------------------
# Module summary
#
# Modules print one machine-readable summary line so the top-level runner can
# aggregate their counters while still letting a developer run a module alone.
# ---------------------------------------------------------------------------
kobo_summary() {
    _ks_name=${1:-module}
    printf 'SUMMARY: %s PASS=%d FAIL=%d SKIP=%d\n' "$_ks_name" "$PASS" "$FAIL" "$SKIP"
    [ "$FAIL" -eq 0 ]
}

# Parse a "SUMMARY: name PASS=n FAIL=n SKIP=n" line into "n n n".
kobo_summary_counts() {
    _ksc_pass=0 _ksc_fail=0 _ksc_skip=0
    for _ksc_w in $1; do
        case "$_ksc_w" in
            PASS=*) _ksc_pass=${_ksc_w#PASS=} ;;
            FAIL=*) _ksc_fail=${_ksc_w#FAIL=} ;;
            SKIP=*) _ksc_skip=${_ksc_w#SKIP=} ;;
        esac
    done
    printf '%s %s %s\n' "$_ksc_pass" "$_ksc_fail" "$_ksc_skip"
}
