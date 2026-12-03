#!/bin/sh
# Transfer web server DoS (hunt 2026-11-26): it started one thread per connection from an unbounded cached pool and waited 60 s
# for each byte of the request head, so a handful of idle or slow-dripping connections used up threads and memory on a small
# Kindle. Now ConnGate bounds concurrent connections (total and per address), the request head must arrive within a short
# deadline with a short per-read timeout, and the long read timeout applies only after the head. JVM part needs a JDK.
cd "$(dirname "$0")/.." || exit 2
S=android/packages/VeraHome/src/com/veradroid/home
fail=0
need()   { grep -qE "$2" "$1" || { echo "FAIL $(basename "$1"): $3"; fail=1; }; }
forbid() { grep -qE "$2" "$1" && { echo "FAIL $(basename "$1"): $3"; fail=1; } || true; }
[ -f $S/ConnGate.java ] || { echo "FAIL ConnGate.java missing"; fail=1; }
need   $S/Transfer.java 'gate\.tryAcquire\(ip\)' 'accept loop asks the gate before handing out a thread'
need   $S/Transfer.java 'finally \{ gate\.release\(ip\); \}' 'every handled connection is released'
need   $S/Transfer.java 'HEAD_READ_MS = 10000, HEAD_DEADLINE_MS = 20000' 'short head timeouts'
need   $S/Transfer.java 's\.setSoTimeout\(HEAD_READ_MS\)' 'head read timeout set before reading'
need   $S/Transfer.java 'readHead\(in, System\.nanoTime\(\) \+ HEAD_DEADLINE_MS' 'head has a total deadline'
need   $S/Transfer.java 's\.setSoTimeout\(BODY_READ_MS\)' 'long timeout only after the head'
forbid $S/Transfer.java 's\.setSoTimeout\(60000\);\s*$' 'old 60 s timeout while reading the head'
if command -v javac >/dev/null 2>&1 && javac -version >/dev/null 2>&1 && [ -f $S/ConnGate.java ]; then
    o=$(mktemp -d); mkdir -p $o/com/veradroid/home; cp $S/ConnGate.java $o/com/veradroid/home/
    cat > $o/com/veradroid/home/ConnGateT.java <<'JEOF'
package com.veradroid.home;
public class ConnGateT {
    static int bad;
    static void chk(boolean c, String m) { if (!c) { System.out.println("FAIL " + m); bad = 1; } }
    public static void main(String[] a) throws Exception {
        ConnGate g = new ConnGate(16, 10);
        int ok = 0; for (int i = 0; i < 100; i++) if (g.tryAcquire("10.0.0.5")) ok++;
        chk(ok == 10, "one address gets at most 10, got " + ok);
        int ok2 = 0; for (int i = 0; i < 100; i++) if (g.tryAcquire("10.0.0." + (i % 50 + 10))) ok2++;
        chk(g.active() == 16 && ok2 == 6, "total capped at 16, active " + g.active());
        for (int i = 0; i < 10; i++) g.release("10.0.0.5");
        chk(g.active() == 6, "release frees slots");
        chk(g.tryAcquire("10.0.0.5"), "slot reusable after release");
        for (int i = 0; i < 50; i++) g.release("never-acquired");
        chk(g.active() == 7, "releasing an unknown address changes nothing");
        // many threads hammering: never above the cap
        final ConnGate h = new ConnGate(16, 10);
        final int[] max = { 0 };
        Thread[] ts = new Thread[64];
        for (int t = 0; t < ts.length; t++) {
            final String ip = "10.0.1." + (t % 8);
            ts[t] = new Thread() { public void run() { for (int i = 0; i < 2000; i++) if (h.tryAcquire(ip)) { synchronized (max) { if (h.active() > max[0]) max[0] = h.active(); } h.release(ip); } } };
            ts[t].start();
        }
        for (Thread t : ts) t.join();
        chk(max[0] <= 16, "concurrent peak " + max[0]);
        chk(h.active() == 0, "all released, active " + h.active());
        System.exit(bad);
    }
}
JEOF
    javac -encoding UTF-8 -nowarn -d $o $o/com/veradroid/home/*.java 2>&1 | grep -v '^Note'
    java -cp $o com.veradroid.home.ConnGateT || fail=1
    rm -rf $o
else
    echo "no JDK or no ConnGate: JVM part skipped"
fi
[ $fail = 0 ] && echo "transfer-conn-limit-test OK"
exit $fail
