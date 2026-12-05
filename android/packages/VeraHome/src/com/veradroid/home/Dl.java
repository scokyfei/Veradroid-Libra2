package com.veradroid.home;

import java.io.File;
import java.io.FileOutputStream;
import java.io.InputStream;
import java.net.HttpURLConnection;
import java.net.URL;
import java.util.ArrayList;
import java.util.List;

/**
 * Fast downloads for the store (docs/download-speed.md): several Range connections at once and mirrors.
 *  - Mirrors: base URLs from the server ("mirrors" in /api/store/apps; missing = {@link #DEF_MIRRORS}, [] = none).
 *    A file on a mirror is base + the path of the main-site URL (e.g. https://dl.wenjin.jp/api/store/download/15).
 *    Only the main-site URL carries the device id / token; mirrors get the bare path.
 *  - Before each try every candidate gets a 256 KB Range request; the fastest one that answers 206 wins
 *    (the main site also counts with a plain 200, then without segments).
 *  - Files of 1 MB or more are split into up to {@link #MAX_SEGS} adaptive pieces (at most 4 on the single-core
 *    Libra 2), each on its own connection, kept in out.seg/N and resumed from where they stopped on the next try;
 *    the pieces are joined in order when all are complete.
 *  - The caller always checks SHA-256; on a mismatch it calls again with mirrors off.
 *  - Slow source (2026-11-21 field report: "einkbro 11%, 8 KB/s, 镜像"; measured: direct connections to dl.wenjin.jp from
 *    China in the evening had a median of 32 KB/s, via Cloudflare 142 KB/s): the 256 KB probe can pick a source that then
 *    crawls. After {@link #WARM_MS} of a try, if the last {@link #WINDOW_MS} averaged under {@link #SLOW_BPS} and another
 *    candidate is left, the try stops with {@link Slow}; the caller passes the same {@code slow} set to the next try, which
 *    then skips that source and resumes (Range) from the bytes already on the disk. The last remaining source is never dropped.
 */
final class Dl {
    static final String[] DEF_MIRRORS = {"https://dl.wenjin.jp"};
    static final int SEGS = 4;                 // legacy default; pick() returns MAX_SEGS and fetchFrom() adapts via segCount()
    static final int MAX_SEGS = 4;             // Kobo Libra 2: single-core / 512 MB -- never fan out wider than 4
    static final int SEG_RETRIES = 2;          // inline per-segment retries on transient IOException
    static final long SEG_MIN = 1L << 20;      // >= 1 MB uses adaptive segmented download
    static volatile long SLOW_BPS = 40L << 10;  // under this (bytes/s, over WINDOW_MS) another source is tried
    static volatile long WARM_MS = 15000, WINDOW_MS = 12000, STALL_MS = 60000;

    /** Adaptive segment count, capped for the Libra 2: <1MB -> 1, 1-16MB -> 4, >=16MB -> 4. */
    static int segCount(long size) {
        if (size < SEG_MIN) return 1;
        if (size < (16L << 20)) return 4;
        return MAX_SEGS;
    }

    /** This try was stopped because src was too slow while another source is left; resume with src in the slow set. */
    static final class Slow extends java.io.IOException {
        final String src; final long bps;
        Slow(String src, long bps) { super("下载太慢（" + (bps >> 10) + " KB/s），换一个下载源"); this.src = src; this.bps = bps; }
    }

    /** Throughput over a sliding window; slow() once warm and under SLOW_BPS, stalled() when 0 bytes for STALL_MS. */
    static final class Meter {
        final long t0 = android.os.SystemClock.elapsedRealtime();
        final boolean canSwitch;
        final long[] ts = new long[64], bs = new long[64]; int n;
        long lastProgAt = t0, lastBytes = -1;
        volatile boolean cancel, stallCancel;
        Meter(boolean canSwitch) { this.canSwitch = canSwitch; }
        synchronized void sample(long total) {
            long now = android.os.SystemClock.elapsedRealtime();
            if (total > lastBytes) { lastBytes = total; lastProgAt = now; }
            ts[n % 64] = now; bs[n % 64] = total; n++;
        }
        /** Bytes/s over the last WINDOW_MS, or -1 while still warming up / not enough samples. */
        synchronized long rate() {
            if (n < 2) return -1;
            long now = ts[(n - 1) % 64];
            if (now - t0 < WARM_MS) return -1;
            int i = n - 1;
            while (i > 0 && i > n - 64 && now - ts[(i - 1) % 64] <= WINDOW_MS) i--;
            long dt = now - ts[i % 64];
            if (dt < WINDOW_MS / 2) return -1;
            return (bs[(n - 1) % 64] - bs[i % 64]) * 1000 / dt;
        }
        boolean slow() { if (!canSwitch) return false; long r = rate(); return r >= 0 && r < SLOW_BPS; }
        synchronized boolean stalled() { return android.os.SystemClock.elapsedRealtime() - lastProgAt >= STALL_MS; }
    }

    interface Progress { void on(long done, long total, boolean mirror); }

    /** Candidate URLs: mirrors in order, the main site (with its query) last. */
    static List<String> candidates(String origin, String query, List<String> mirrors) {
        List<String> c = new ArrayList<String>();
        String path = origin.replaceFirst("^https?://[^/]+/", "");
        int q = path.indexOf('?'); if (q >= 0) path = path.substring(0, q);
        if (mirrors != null) for (String m : mirrors) {
            if (m == null || !m.startsWith("https://")) continue;
            String name = path.substring(path.lastIndexOf('/') + 1);
            c.add(m.contains("{name}") ? m.replace("{name}", name) : m.replaceAll("/+$", "") + "/" + path);
        }
        c.add(origin + (query == null || query.isEmpty() ? "" : (origin.contains("?") ? "&" : "?") + query));
        return c;
    }

    /** {url, segments}: segments is SEGS (Range works), 1 (no Range) or 0 (nothing answered: try the main site anyway). */
    static Object[] pick(List<String> cands) { return pick(cands, null); }

    /** Candidates not in slow (all of them when every one is in slow). */
    static List<String> usable(List<String> cands, java.util.Set<String> slow) {
        List<String> u = new ArrayList<String>();
        for (String c : cands) if (slow == null || !slow.contains(c)) u.add(c);
        if (u.isEmpty()) { if (slow != null) slow.clear(); u.addAll(cands); }
        return u;
    }

    static Object[] pick(List<String> all, java.util.Set<String> slow) {
        String best = null; long bestSpeed = -1; int segs = 0;
        String main = all.get(all.size() - 1);
        List<String> cands = usable(all, slow);
        for (String u : cands) {
            HttpURLConnection h = null;
            try {
                long t0 = System.nanoTime();
                h = (HttpURLConnection) new URL(u).openConnection();
                h.setConnectTimeout(8000); h.setReadTimeout(10000);
                h.setRequestProperty("User-Agent", "VeraDroid/Store");
                h.setRequestProperty("Range", "bytes=0-262143");
                int code = h.getResponseCode();
                if (code != 206 && !(code == 200 && u.equals(main))) { android.util.Log.i("VeraStore", "probe " + host(u) + " HTTP " + code); continue; }
                InputStream in = h.getInputStream();
                byte[] b = new byte[65536]; long n = 0; int r;
                while (n < 262144 && (r = in.read(b)) > 0) n += r;
                in.close();
                long sp = n * 1000000000L / Math.max(1, System.nanoTime() - t0);
                android.util.Log.i("VeraStore", "probe " + host(u) + " HTTP " + code + " " + (sp >> 10) + " KB/s");
                if (sp > bestSpeed) { bestSpeed = sp; best = u; segs = code == 206 ? MAX_SEGS : 1; }
            } catch (Exception e) {
                android.util.Log.i("VeraStore", "probe " + host(u) + " failed: " + e);
            } finally { if (h != null) h.disconnect(); }
        }
        if (best == null) return new Object[] {main, 0};
        return new Object[] {best, segs};
    }

    static String host(String u) { try { return new URL(u).getHost(); } catch (Exception e) { return u; } }

    /** Bytes already on the disk for out (the whole file plus any pieces). */
    static long have(File out) {
        long n = out.isFile() ? out.length() : 0;
        File[] s = new File(out.getPath() + ".seg").listFiles();
        if (s != null) for (File f : s) if (f.getName().matches("\\d+")) n += f.length();
        return n;
    }

    static void clear(File out) {
        out.delete();
        File d = new File(out.getPath() + ".seg");
        File[] s = d.listFiles();
        if (s != null) for (File f : s) f.delete();
        d.delete();
    }

    /** One try: pick a source, then download with one connection (resume) or with segments. Throws on failure; the
     *  caller retries (pieces and partial files stay for the next try). */
    static void fetchOnce(List<String> cands, final File out, final long size, final Progress p) throws Exception {
        fetchOnce(cands, out, size, p, null, false);
    }

    /** As above; slow (may be null) collects sources that were too slow: they are skipped by the next try. */
    static void fetchOnce(List<String> cands, final File out, final long size, final Progress p, java.util.Set<String> slow) throws Exception {
        fetchOnce(cands, out, size, p, slow, false);
    }

    /** As above; forceSingle skips multi-segment download and resumes on one connection (server ignores Range / repeated failures). */
    static void fetchOnce(List<String> cands, final File out, final long size, final Progress p, java.util.Set<String> slow, boolean forceSingle) throws Exception {
        Object[] pk = pick(cands, slow);
        final String src = (String) pk[0];
        int segs = forceSingle ? 1 : (Integer) pk[1];
        final boolean mirror = !src.equals(cands.get(cands.size() - 1));
        // another source left to switch to? Only then a slow source is given up; 60s 0-byte stall always reconnects.
        final Meter meter = new Meter(usable(cands, slow).size() > 1);
        try { fetchFrom(src, segs, mirror, out, size, p, meter, cands, slow); }
        catch (Slow e) { if (slow != null) slow.add(src); throw e; }
        catch (HttpError e) { if (mirror && (e.code == 404 || e.code == 403) && slow != null) slow.add(src); throw e; }
    }

    private static void fetchFrom(final String src, int segs, final boolean mirror, final File out, final long size, final Progress p, final Meter meter, final List<String> cands, final java.util.Set<String> slow) throws Exception {
        File dir = new File(out.getPath() + ".seg");
        File plan = new File(dir, "plan");
        int planned = 0;
        long plannedSize = -1;
        if (plan.isFile()) try {
            String[] ps = new String(read(plan), "UTF-8").trim().split(" ");
            if (ps.length >= 2) {
                plannedSize = Long.parseLong(ps[0]);
                planned = Integer.parseInt(ps[1]);
            }
        } catch (Exception e) { }
        if (planned > 0 && plannedSize != size) { clear(out); planned = 0; }  // cross-version file size changed: discard stale segments
        if (planned > MAX_SEGS) { clear(out); planned = 0; }                 // never resume a plan fanning out beyond the Kobo cap
        // StoreActivity switches to forceSingle after repeated failures. Keep the existing .seg plan:
        // the missing pieces are finished one connection at a time instead of throwing away ~90% progress.
        // Only a server that actually ignores Range (fallback200 below), a changed size or an oversized
        // plan may clear the segments.
        int n = planned > 1 ? planned : (segs > 1 && size >= SEG_MIN && !(out.isFile() && out.length() > 0)) ? Math.min(segs, segCount(size)) : 1;
        if (n <= 1) { single(src, out, size, p, mirror, meter); return; }
        final int maxWorkers = planned > 1 && segs == 1 ? 1 : n;

        if (!dir.isDirectory() && !dir.mkdirs()) throw new Exception("无法创建下载目录");
        if (planned != n) { clear(out); dir.mkdirs(); write(plan, (size + " " + n).getBytes("UTF-8")); }
        final long len = (size + n - 1) / n;
        final Exception[] err = new Exception[1];
        final boolean[] fallback200 = { false };
        final HttpURLConnection[] activeConns = new HttpURLConnection[n];
        List<Thread> ts = new ArrayList<Thread>();
        for (int i = 0; i < n; i++) {
            final int idx = i;
            final long a = i * len, b = Math.min(size, a + len) - 1;
            final File f = new File(dir, String.valueOf(i));
            if (f.length() > b - a + 1) f.delete();
            if (a + f.length() > b) continue;
            Thread t = new Thread(new Runnable() { @Override public void run() {
                int attempt = 0;
                while (true) {
                    try {
                        synchronized (err) {
                            // a piece already failed for good / the server ignored Range: do not start new connections
                            if (fallback200[0]) return;
                            if (err[0] instanceof HttpError) {
                                int c = ((HttpError) err[0]).code;
                                if (c == 401 || c == 403 || c == 404 || c == 429) return;
                            }
                        }
                        if (meter != null && meter.cancel) return;
                        if (a + f.length() > b) return;
                        range(src, f, a + f.length(), b, mirror, meter, activeConns, idx);
                        return;
                    } catch (Exception e) {
                        boolean retryable = (e instanceof java.io.IOException)
                            && !(e instanceof HttpError)
                            && !(meter != null && meter.cancel)
                            && !Thread.currentThread().isInterrupted()
                            && attempt < SEG_RETRIES;
                        if (retryable) {
                            synchronized (err) {
                                if (fallback200[0]) retryable = false;
                                else if (err[0] instanceof HttpError) {
                                    int c = ((HttpError) err[0]).code;
                                    if (c == 401 || c == 403 || c == 404 || c == 429) retryable = false;
                                }
                            }
                        }
                        if (retryable) {
                            attempt++;
                            try { Thread.sleep(500); } catch (InterruptedException ie) { Thread.currentThread().interrupt(); return; }
                            continue;
                        }
                        boolean abort = false;
                        synchronized (err) {
                            if (e instanceof HttpError) {
                                HttpError he = (HttpError) e;
                                if (he.code == 200) {
                                    fallback200[0] = true;      // proxy/server ignored Range: go single-connection below
                                    abort = true;
                                    if (err[0] == null) err[0] = he;
                                } else if (he.code == 401 || he.code == 403 || he.code == 404 || he.code == 429) {
                                    abort = true;
                                    if (!(err[0] instanceof HttpError)) err[0] = he;
                                } else if (err[0] == null) {
                                    err[0] = e;
                                }
                            } else if (err[0] == null) {
                                err[0] = e;
                            }
                        }
                        if (abort) abortActive(activeConns, ts);
                        return;
                    }
                }
            }}, "StoreSeg" + i);
            ts.add(t);      // build the whole list first: abortActive() may read it from any segment thread
        }
        awaitSegments(ts, maxWorkers, out, size, p, mirror, meter, activeConns);
        // 服务器 / 代理忽略 Range 直接回 200：分段连接拿到的都是从 0 开始的整包，拼起来一定是坏的。
        // 清掉分段，退成单连接（Range 断点续传）重新下，并换一个新的速度表：旧表里的热身样本会把单连接误判成“太慢”。
        if (fallback200[0]) {
            android.util.Log.i("VeraStore", "server ignored Range (HTTP 200) on " + host(src) + ", falling back to one connection");
            clear(out);
            // 只有一个源时 canSwitch=false：单连接不会被误判成“太慢”（否则没有备份源可换，只能一直 Slow 重试）
            single(src, out, size, p, mirror, meter != null ? new Meter(usable(cands, slow).size() > 1) : null);
            return;
        }
        if (meter != null && meter.stallCancel) {
            android.util.Log.i("VeraStore", "stalled 60s on " + host(src) + ", reconnecting (" + (have(out) >> 10) + " KB kept)");
            throw new java.io.IOException("下载卡在 0 KB/s 超过 60 秒，正在重连");
        }
        if (meter != null && meter.cancel) {
            long r = Math.max(0, meter.rate());
            android.util.Log.i("VeraStore", "slow source " + host(src) + " " + (r >> 10) + " KB/s, switching (" + (have(out) >> 10) + " KB kept)");
            throw new Slow(src, r);
        }
        for (int i = 0; i < n; i++) {
            long a = i * len, b = Math.min(size, a + len) - 1;
            if (new File(dir, String.valueOf(i)).length() != b - a + 1) {
                if (err[0] != null) throw err[0];
                throw new java.io.IOException("连接中断（" + (have(out) >> 20) + " / " + (size >> 20) + " MB）");
            }
        }
        // join: append the others to piece 0, deleting each after it is appended
        File first = new File(dir, "0");
        FileOutputStream fo = new FileOutputStream(first, true);
        try {
            byte[] buf = new byte[65536]; int r;
            for (int i = 1; i < n; i++) {
                File f = new File(dir, String.valueOf(i));
                InputStream in = new java.io.FileInputStream(f);
                try { while ((r = in.read(buf)) > 0) fo.write(buf, 0, r); } finally { in.close(); }
            }
        } finally { fo.close(); }
        if (first.length() != size) { clear(out); throw new Exception("文件大小不对"); }
        out.delete();
        if (!first.renameTo(out)) throw new Exception("无法保存下载的文件");
        File[] rest = dir.listFiles(); if (rest != null) for (File f : rest) f.delete();
        dir.delete();
    }

    /**
     * Wait for the segment workers. maxWorkers == 1 starts one connection at a time (forceSingle resume);
     * otherwise the whole fan-out runs concurrently as before. Always joins started workers, even after cancellation.
     */
    private static void awaitSegments(List<Thread> ts, int maxWorkers, File out, long size, Progress p,
                                      boolean mirror, Meter meter, HttpURLConnection[] activeConns) {
        boolean[] interrupted = new boolean[1];
        if (maxWorkers <= 1) {
            for (Thread t : ts) {
                t.start();
                boolean cancelled = false;
                do {
                    joinTick(t, interrupted);
                    if (monitorSegments(out, size, p, mirror, meter, activeConns, ts)) { cancelled = true; break; }
                } while (t.isAlive());
                // Never leave a segment thread writing into .seg/ after we return: on cancellation
                // abortActive() interrupts it, but the write/close still has to finish first.
                joinFinished(t, interrupted);
                if (cancelled || (meter != null && meter.cancel)) break;
            }
            if (interrupted[0]) Thread.currentThread().interrupt();
            return;
        }
        for (Thread t : ts) t.start();
        boolean alive = true;
        while (alive) {
            alive = false;
            for (Thread t : ts) { joinTick(t, interrupted); if (t.isAlive()) { alive = true; break; } }
            if (monitorSegments(out, size, p, mirror, meter, activeConns, ts)) break;
        }
        // The parallel branch may break out on slow/stall cancellation: all started workers
        // must be fully stopped before the caller may clear/rename the .seg files.
        for (Thread t : ts) joinFinished(t, interrupted);
        if (interrupted[0]) Thread.currentThread().interrupt();
    }

    /** One bounded join tick; an interrupt must not abandon a worker that is still writing. */
    private static void joinTick(Thread t, boolean[] interrupted) {
        try { t.join(1000); } catch (InterruptedException e) { interrupted[0] = true; Thread.interrupted(); }
    }

    /** Join a started worker even if the caller was interrupted; restore the flag in awaitSegments. */
    private static void joinFinished(Thread t, boolean[] interrupted) {
        while (t.isAlive()) joinTick(t, interrupted);
    }

    /** Sample speed/progress; true when this source has been cancelled (slow switch or 60 s stall). */
    private static boolean monitorSegments(File out, long size, Progress p, boolean mirror, Meter meter,
                                           HttpURLConnection[] activeConns, List<Thread> ts) {
        long h = have(out);
        if (p != null) p.on(h, size, mirror);
        if (meter == null || meter.cancel) return meter != null && meter.cancel;
        meter.sample(h);
        if (meter.slow()) {
            synchronized (activeConns) { meter.cancel = true; }
            abortActive(activeConns, ts);
            return true;
        }
        if (meter.stalled()) {
            synchronized (activeConns) { meter.cancel = true; meter.stallCancel = true; }
            abortActive(activeConns, ts);
            return true;
        }
        return false;
    }

    private static void abortActive(HttpURLConnection[] activeConns, List<Thread> ts) {
        HttpURLConnection[] snap;
        synchronized (activeConns) {
            snap = activeConns.clone();
        }
        for (HttpURLConnection c : snap) {
            if (c != null) try { c.disconnect(); } catch (Throwable ignored) { }
        }
        for (Thread t : ts) {
            try { t.interrupt(); } catch (Throwable ignored) { }
        }
    }

    /** Bytes from..to (inclusive) of url appended to f. */
    private static void range(String url, File f, long from, long to, boolean mirror, Meter meter, HttpURLConnection[] activeConns, int idx) throws Exception {
        if (meter != null && meter.cancel) return;
        HttpURLConnection h = (HttpURLConnection) new URL(url).openConnection();
        synchronized (activeConns) {
            if (meter != null && meter.cancel) {
                try { h.disconnect(); } catch (Throwable ignored) { }
                return;
            }
            activeConns[idx] = h;
        }
        try {
            h.setConnectTimeout(20000); h.setReadTimeout(30000);
            h.setRequestProperty("User-Agent", "VeraDroid/Store");
            h.setRequestProperty("Range", "bytes=" + from + "-" + to);
            int code = h.getResponseCode();
            // 200 = 服务器 / 代理忽略了 Range：交给 fetchFrom 清掉分段、退成单连接（typed，不能当成普通网络错误）
            if (code != 206) throw new HttpError(code, h, mirror, url);
            InputStream in = h.getInputStream();
            FileOutputStream fo = new FileOutputStream(f, true);
            long left = to - from + 1;
            try {
                byte[] buf = new byte[65536]; int r;
                while (left > 0 && (r = in.read(buf, 0, (int) Math.min(buf.length, left))) > 0) {
                    fo.write(buf, 0, r); left -= r;
                    if (meter != null && meter.cancel) return;      // the monitor gave up this source; the piece is resumed elsewhere
                }
            } finally {
                try { fo.close(); } catch (Exception ignored) { }
                try { in.close(); } catch (Exception ignored) { }
            }
            if (left > 0) throw new java.io.IOException("unexpected end of stream");
        } finally {
            synchronized (activeConns) { activeConns[idx] = null; }
            try { h.disconnect(); } catch (Throwable ignored) { }
        }
    }

    /** One connection, resuming after what out already holds. */
    private static void single(String url, File out, long size, Progress p, boolean mirror, Meter meter) throws Exception {
        long have = out.isFile() ? out.length() : 0;
        if (size > 0 && have == size) return;
        if (size > 0 && have > size) { out.delete(); have = 0; }   // stale file larger than target version: restart
        HttpURLConnection h = (HttpURLConnection) new URL(url).openConnection();
        try {
            h.setConnectTimeout(20000); h.setReadTimeout(60000);
            h.setRequestProperty("User-Agent", "VeraDroid/Store");
            if (have > 0) h.setRequestProperty("Range", "bytes=" + have + "-");
            int code = h.getResponseCode();
            if (code == 416 && have > 0) {
                // Range Not Satisfiable (e.g. file changed on server or stale partial): clear and retry whole once
                h.disconnect();
                out.delete();
                have = 0;
                h = (HttpURLConnection) new URL(url).openConnection();
                h.setConnectTimeout(20000); h.setReadTimeout(60000);
                h.setRequestProperty("User-Agent", "VeraDroid/Store");
                code = h.getResponseCode();
            }
            if (code != 200 && code != 206) throw new HttpError(code, h, mirror, url);
            boolean append = have > 0 && code == 206;
            if (!append) have = 0;   // server ignored the Range: start again from zero
            InputStream in = new java.io.BufferedInputStream(h.getInputStream(), 65536);
            FileOutputStream fo = new FileOutputStream(out, append);
            byte[] buf = new byte[65536]; int n; long done = have, last = 0;
            try {
                while ((n = in.read(buf)) > 0) {
                    fo.write(buf, 0, n); done += n;
                    long now = System.currentTimeMillis();
                    if (now - last >= 1000) {
                        last = now;
                        if (p != null) p.on(done, size, mirror);
                        if (meter != null) {
                            meter.sample(done);
                            // the bytes so far stay: the next source resumes after them (Range), or starts over if it cannot
                            if (meter.slow()) {
                                long r = Math.max(0, meter.rate());
                                android.util.Log.i("VeraStore", "slow source " + host(url) + " " + (r >> 10) + " KB/s, switching (" + (done >> 10) + " KB kept)");
                                throw new Slow(url, r);
                            }
                        }
                    }
                }
            } finally { fo.close(); in.close(); }
            if (size > 0 && out.length() > size) { out.delete(); throw new Exception("文件大小不对"); }
            if (size > 0 && out.length() < size) throw new java.io.IOException("连接中断（" + (out.length() >> 20) + " / " + (size >> 20) + " MB）");
        } finally { h.disconnect(); }
    }

    /** An HTTP error status from the server; the message is its JSON "error" when it sent one. */
    static final class HttpError extends Exception {
        final int code;
        final boolean mirror;
        final String src;
        final String errorCode;
        HttpError(int code, HttpURLConnection h, boolean mirror, String src) {
            this(code, parse(code, h), mirror, src);
        }
        private HttpError(int code, String[] parsed, boolean mirror, String src) {
            super(parsed[0]);
            this.code = code;
            this.errorCode = parsed[1];
            this.mirror = mirror;
            this.src = src;
        }
        boolean isBindRequired() {
            if (mirror) return false;
            if (code == 401 || "bind_required".equals(errorCode)) return true;
            String m = getMessage();
            return code == 403 && m != null && (m.contains("绑定") || m.contains("登录"));
        }
        private static String[] parse(int code, HttpURLConnection h) {
            try {
                InputStream in = h.getErrorStream();
                if (in == null) return new String[] { "HTTP " + code, "" };
                byte[] b = readAll(in);
                org.json.JSONObject j = new org.json.JSONObject(new String(b, "UTF-8"));
                return new String[] { j.optString("error", "HTTP " + code), j.optString("code", "") };
            } catch (Exception e) { return new String[] { "HTTP " + code, "" }; }
        }
    }

    static byte[] read(File f) throws Exception {
        InputStream in = new java.io.FileInputStream(f);
        try { return readAll(in); } finally { in.close(); }
    }
    static byte[] readAll(InputStream in) throws Exception {
        java.io.ByteArrayOutputStream bo = new java.io.ByteArrayOutputStream();
        byte[] b = new byte[8192]; int n;
        while ((n = in.read(b)) > 0) bo.write(b, 0, n);
        return bo.toByteArray();
    }
    static void write(File f, byte[] b) throws Exception {
        FileOutputStream fo = new FileOutputStream(f);
        try { fo.write(b); } finally { fo.close(); }
    }

    private Dl() { }
}
