#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Run every static test (tests/*-test.sh): shell + python only, no device, no AOSP build.
#   sh tests/run-static.sh            # all static tests
#   SKIP_SLOW=1 sh tests/run-static.sh  # skip the slow non-Kobo input/vinput replay
#   SKIP_KOBO=1 sh tests/run-static.sh  # skip kobo-libra2 (already run by the dedicated CI job)
#   LIVE=1 sh tests/run-static.sh     # also the tests that talk to the live update server (live-release-test.sh)
#   sh tests/run-static.sh home-ui kpm-package   # only these
set -u
cd "$(dirname "$0")/.."

# JVM tests only run when javac/java are on PATH. Local macOS checkouts keep the JDK under build/tools
# (gitignored): use it instead of silently skipping those tests. A broken platform javac stub counts as missing.
if ! command -v javac >/dev/null 2>&1 || ! javac -version >/dev/null 2>&1; then
    if [ -x "$PWD/build/tools/jdk17/Contents/Home/bin/javac" ] &&
        [ -x "$PWD/build/tools/jdk17/Contents/Home/bin/java" ]; then
        PATH=$PWD/build/tools/jdk17/Contents/Home/bin:$PATH
        export PATH
    fi
fi

NETWORK_TESTS="live-release"
# vinput replays input/vinput.c (not the legacy input/legacy/vinput.c shipped for Kobo) and takes ~6 minutes.
if [ $# -gt 0 ]; then LIST=$*; else LIST=$(for f in tests/*-test.sh; do n=${f##*/}; echo "${n%-test.sh}"; done); fi
pass=0; skipped=0; failed=
for n in $LIST; do
    case " $NETWORK_TESTS " in *" $n "*) [ "${LIVE:-0}" = 1 ] || { echo "---- $n: skipped (network; LIVE=1 to run)"; skipped=$((skipped + 1)); continue; } ;; esac
    if [ "${SKIP_SLOW:-0}" = 1 ] && [ "$n" = vinput ]; then
        echo "---- $n: skipped (SKIP_SLOW=1)"
        skipped=$((skipped + 1))
        continue
    fi
    if [ "${SKIP_KOBO:-0}" = 1 ] && [ "$n" = kobo-libra2 ]; then
        echo "---- $n: skipped (SKIP_KOBO=1; covered by the dedicated kobo job)"
        skipped=$((skipped + 1))
        continue
    fi
    out=$(sh "tests/$n-test.sh" 2>&1); rc=$?
    if [ $rc = 0 ]; then
        pass=$((pass + 1)); echo "ok   $n"
    else
        failed="$failed $n"; echo "FAIL $n (exit $rc)"
        # Long tests (kobo-libra2, reader-notes) put FAIL lines far above the tail: show every FAIL first,
        # then the tail only as context for crashes that never printed a FAIL line.
        printf '%s\n' "$out" | grep -E 'FAIL' | head -30 | sed 's/^/     /'
        printf '%s\n' "$out" | tail -10 | sed 's/^/     | /'
    fi
done
echo "----"
summary="$pass passed"
if [ "$skipped" -gt 0 ]; then summary="$summary, $skipped skipped"; fi
echo "$summary${failed:+, failed:$failed}"
[ -z "$failed" ]
