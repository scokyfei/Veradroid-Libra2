#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Compile com.tencent.weread.eink with ART speed-profile using its recorded
# hot-method profile (/data/misc/profiles/cur/0/com.tencent.weread.eink/primary.prof).
# Keeps hot reading/rendering methods AOT-compiled while shrinking base.odex from
# ~70 MB (full speed) to ~15-30 MB to save page cache on 512 MB RAM.
# Zero modification to base.apk.
set -eu

VD=${VD:-$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)}
SYS=$VD/sys
PKG=com.tencent.weread.eink
PROF=$SYS/data/misc/profiles/cur/0/$PKG/primary.prof
REF_PROF=$SYS/data/misc/profiles/ref/$PKG/primary.prof

# Flush any live in-memory ART JIT hot-method profile via SIGUSR1 before checking $PROF
# Exact process name only: com.tencent.weread.eink:seg is the isolated reader process and
# must never receive SIGUSR1 (the ART profile flush is only valid for the main process).
for wpid in $(ps | awk '$NF == "com.tencent.weread.eink" {print $1}'); do
    kill -USR1 "$wpid" 2>/dev/null || true
done
sleep 1

[ -s "$PROF" ] || { echo "weread-speed-profile: no non-empty profile at $PROF" >&2; exit 2; }
mkdir -p "$(dirname "$REF_PROF")"
cp -f "$PROF" "$REF_PROF"
chmod 644 "$PROF" "$REF_PROF"

odex_filter() {
    dd if="$1" bs=4096 count=4 2>/dev/null | tr '\0' '\n' | sed -n '/^compiler-filter$/{n;p;q;}'
}

ODEX=
for o in "$SYS"/data/app/"$PKG"-*/oat/arm/base.odex; do
    [ -f "$o" ] && { ODEX=$o; break; }
done
[ -n "$ODEX" ] || { echo "weread-speed-profile: base.odex not found" >&2; exit 3; }

echo "Profile: $(ls -lh "$PROF" | awk '{print $5, $NF}')"
echo "Before:  $(ls -lh "$ODEX" | awk '{print $5}') filter=$(odex_filter "$ODEX")"

# Stop WeRead before recompiling so it never maps a half-written odex
sh "$VD/boot/ashell.sh" "am force-stop $PKG" >/dev/null
sleep 1

# Single-threaded dex2oat to keep peak RSS low on 512 MB RAM
rc=0
result=$(sh "$VD/boot/ashell.sh" "setprop dalvik.vm.dex2oat-threads 1; setprop dalvik.vm.dex2oat-flags --no-watch-dog; cmd package compile -m speed-profile -f $PKG") || rc=$?
printf '%s\n' "$result"
[ "$rc" -eq 0 ] && printf '%s\n' "$result" | grep -qx Success || exit 4

filter=$(odex_filter "$ODEX")
echo "After:   $(ls -lh "$ODEX" | awk '{print $5}') filter=$filter"
[ "$filter" = speed-profile ]
