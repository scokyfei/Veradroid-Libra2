package com.veradroid.home;

import java.util.HashMap;
import java.util.Map;

/**
 * Bounds the number of connections the wireless-transfer web server handles at the same time (one thread each): in total
 * and per client address. The extra ones are refused at once instead of piling up threads on a 1 GB / 512 MB e-reader.
 * No Android classes here, so it can be tested on any JVM.
 */
final class ConnGate {
    private final int maxTotal, maxPerIp;
    private int total;
    private final Map<String, Integer> perIp = new HashMap<String, Integer>();

    ConnGate(int maxTotal, int maxPerIp) { this.maxTotal = maxTotal; this.maxPerIp = maxPerIp; }

    /** true = go ahead (call release(ip) when done); false = refuse this connection. */
    synchronized boolean tryAcquire(String ip) {
        if (ip == null) ip = "?";
        Integer n = perIp.get(ip);
        int cur = n == null ? 0 : n;
        if (total >= maxTotal || cur >= maxPerIp) return false;
        total++;
        perIp.put(ip, cur + 1);
        return true;
    }

    synchronized void release(String ip) {
        if (ip == null) ip = "?";
        Integer n = perIp.get(ip);
        if (n == null) return;
        if (n <= 1) perIp.remove(ip); else perIp.put(ip, n - 1);
        if (total > 0) total--;
    }

    synchronized int active() { return total; }
}
