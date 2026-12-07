// SPDX-License-Identifier: GPL-3.0-or-later
/*
 * KoboWeReadOpt — Zero-APK-modification runtime optimizer for WeRead e-ink 1.9.7
 * on Kobo Libra 2 (512 MB RAM, single-core Cortex-A9).
 *
 * Loaded via DexClassLoader from libkobo_madvise.so ONLY inside
 * com.tencent.weread.eink and com.tencent.weread.eink:seg processes.
 *
 * Adapted from scokyfei/Koboweread (GPL-3.0):
 *  1. FontSizeCache     — caches FontSizeManager.getCurrentFontSize() in layout/hierarchy
 *                         listeners (eliminates LevelDB + JSON reads on every TextView).
 *  2. ReaderPageRelease — unregisters leaked off-screen Page$1 observers from
 *                         BookProgressImpl.mChapterProgress every 30s (~0.2 MB/page).
 *  3. SegDictRelease    — releases the ~21 MB IK segmentation dictionary
 *                         (moai.ik.dic.Dictionary.singleton) in :seg when idle and
 *                         returns heap pages via concurrentGC() + trimHeap().
 */
import android.app.Activity;
import android.app.Application;
import android.content.ComponentName;
import android.content.Context;
import android.content.Intent;
import android.content.pm.ActivityInfo;
import android.database.DataSetObservable;
import android.database.DataSetObserver;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.os.Process;
import android.os.SystemClock;
import android.system.ErrnoException;
import android.system.Os;
import android.system.OsConstants;
import android.util.Log;
import android.util.SparseArray;
import android.view.View;
import android.view.ViewGroup;
import android.view.ViewTreeObserver;
import android.view.Window;
import android.view.WindowManager;
import android.content.res.AssetManager;
import android.graphics.PixelFormat;
import android.graphics.Typeface;
import android.util.LruCache;
import android.widget.TextView;
import java.io.BufferedReader;
import java.io.File;
import java.io.FileDescriptor;
import java.io.FileInputStream;
import java.io.FileOutputStream;
import java.io.FileReader;
import java.lang.ref.WeakReference;
import java.lang.reflect.Array;
import java.lang.reflect.Field;
import java.lang.reflect.InvocationHandler;
import java.lang.reflect.InvocationTargetException;
import java.lang.reflect.Method;
import java.lang.reflect.Modifier;
import java.lang.reflect.Proxy;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Collection;
import java.util.Comparator;
import java.util.HashMap;
import java.util.HashSet;
import java.util.IdentityHashMap;
import java.util.Iterator;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Set;
import java.util.concurrent.Callable;
import java.util.concurrent.FutureTask;

public final class KoboWeReadOpt {
    private static final String TAG = "KoboWeRead";
    private static volatile boolean started;
    /* Set by libkobo_madvise.so only after the NEON_BLIT16 self-test verified
       both SkRGB16 blitters bit-for-bit. Gates 16-bit reader surfaces. */
    public static volatile boolean neonBlit16Ready;
    /* Set by libkobo_madvise.so after the 32-bit A8 glyph blitter self-test.
       Persisted to kobo-neon.status so diagnostics survive log rotation. */
    public static volatile boolean neonBlitReady;

    public static void init(Application app, String procName) {
        if (started || app == null || procName == null) return;
        started = true;
        if ("com.tencent.weread.eink".equals(procName)) {
            Log.i(TAG, "OPT_INIT proc=main");
            writeNeonStatusWithRetry(app);
            StartupFontLoad.install(app);
            FontMap.start(app);
            FontSizeCache.start(app);
            SyncThrottle.start(app);
            MarkUsersCache.start(app);
            ReaderPageRelease.start(app);
            ChapterPrefetch.start(app);
            MemoryTrim.start(app, true);
            RMonitorStopper.start(app);
            SegPrestart.start(app);
            OpenBoost.start(app);
            BookshelfRgb565.start(app);
            ComposeChainFix.start(app);
        } else if ("com.tencent.weread.eink:seg".equals(procName)) {
            Log.i(TAG, "OPT_INIT proc=seg");
            SegDictRelease.start(app);
            RMonitorStopper.start(app);
            MemoryTrim.start(app, false);
        }
    }

    /* Persistent NEON status marker: written next to the app's private files so
       blitter state can still be verified after logcat rotates. getFilesDir()
       can be briefly unavailable during bindApplication, so retry once on the
       main looper after 1500 ms if the first write did not land. */
    private static void writeNeonStatusWithRetry(final Application app) {
        if (writeNeonStatus(app)) return;
        Looper main = Looper.getMainLooper();
        if (main == null) return;
        new Handler(main).postDelayed(new Runnable() {
            @Override public void run() {
                writeNeonStatus(app);
            }
        }, 1500);
    }

    /* Returns true only when the marker was atomically replaced for this process.
       A stale marker from a previous PID must never suppress the retry. */
    private static boolean writeNeonStatus(Application app) {
        try {
            if (app.getFilesDir() == null) return false;
            File out = new File(app.getFilesDir(), "kobo-neon.status");
            File tmp = new File(app.getFilesDir(), "kobo-neon.status.tmp");
            FileOutputStream fos = new FileOutputStream(tmp);
            try {
                String body = "pid=" + Process.myPid()
                        + "\nNEON_BLIT=" + (neonBlitReady ? 1 : 0)
                        + "\nNEON_BLIT16=" + (neonBlit16Ready ? 1 : 0) + "\n";
                fos.write(body.getBytes("UTF-8"));
                fos.flush();
            } finally {
                try { fos.close(); } catch (Throwable ignored) {}
            }
            boolean ok = tmp.renameTo(out);
            if (!ok) {
                out.delete();
                ok = tmp.renameTo(out);
            }
            if (!ok) tmp.delete();
            return ok;
        } catch (Throwable ignored) {
            return false;
        }
    }

    static boolean recentlyTouched(long quietMs) {
        try {
            long mt = new File("/dev/kfb/lasttouch").lastModified();
            if (mt <= 0) return false;
            long age = System.currentTimeMillis() - mt;
            return age >= 0 && age < quietMs;
        } catch (Throwable ignored) {
            return false;
        }
    }

    static final class StartupFontLoad implements Application.ActivityLifecycleCallbacks {
        private static final int FULL_CHUNK = 256 * 1024;
        private static final int BG_CHUNK = 128 * 1024;
        private static final long WINDOW_MS = 15000L;
        private static final long BG_WINDOW_MS = 45000L;
        private static final long MAX_FONT_BYTES = 64L * 1024 * 1024;
        private static final String ACTIVE_FONT_CACHE = "kobo-active-font.txt";
        private static final java.util.regex.Pattern IDLE_DISK = java.util.regex.Pattern.compile("\\s*0\\s+0\\s*");
        private final Application app;
        private final boolean full;
        private volatile Activity resumed;
        private volatile boolean finished;
        private boolean started;
        private long deadline;
        private final java.util.concurrent.CountDownLatch done = new java.util.concurrent.CountDownLatch(1);

        private StartupFontLoad(Application app, boolean full) {
            this.app = app;
            this.full = full;
        }

        static void install(Application app) {
            try {
                ActiveFontTracker.start(app);
            } catch (Throwable t) {
                Log.w(TAG, "FONT_TRACKER install " + t);
            }
            final String key = "WEREAD_FONT_LOAD=";
            try (BufferedReader in = new BufferedReader(new FileReader("/dev/kfb/settings"))) {
                String line;
                while ((line = in.readLine()) != null) {
                    if (!line.startsWith(key)) continue;
                    String mode = line.substring(key.length());
                    if ("full".equals(mode) || "background".equals(mode)) {
                        app.registerActivityLifecycleCallbacks(new StartupFontLoad(app, "full".equals(mode)));
                    }
                    return;
                }
            } catch (java.io.IOException ignored) {}
        }

        @Override public void onActivityResumed(Activity activity) {
            resumed = activity;
            boolean splash = "com.tencent.weread.LauncherActivity".equals(activity.getClass().getName());
            if (full) start();
            if (splash || finished || (!full && started)) return;
            View decor = activity.getWindow().getDecorView();
            decor.getViewTreeObserver().addOnPreDrawListener(new ViewTreeObserver.OnPreDrawListener() {
                @Override public boolean onPreDraw() {
                    if (full && !finished && resumed == activity && SystemClock.uptimeMillis() < deadline) {
                        long waitMs = Math.min(40L, deadline - SystemClock.uptimeMillis());
                        if (waitMs > 0) {
                            try { done.await(waitMs, java.util.concurrent.TimeUnit.MILLISECONDS); }
                            catch (InterruptedException ignored) {}
                        }
                        if (!finished && resumed == activity && SystemClock.uptimeMillis() < deadline) return false;
                    }
                    decor.getViewTreeObserver().removeOnPreDrawListener(this);
                    if (!full && resumed == activity) {
                        // Run after this traversal has handed off the first frame.
                        decor.postDelayed(new Runnable() {
                            @Override public void run() {
                                if (resumed == activity) start();
                            }
                        }, 500);
                    }
                    return true;
                }
            });
        }

        @Override public void onActivityPaused(Activity activity) {
            if (resumed == activity) resumed = null;
        }
        @Override public void onActivityCreated(Activity activity, Bundle state) {}
        @Override public void onActivityStarted(Activity activity) {}
        @Override public void onActivityStopped(Activity activity) {}
        @Override public void onActivitySaveInstanceState(Activity activity, Bundle state) {}
        @Override public void onActivityDestroyed(Activity activity) {}

        private void start() {
            if (started) return;
            started = true;
            deadline = SystemClock.uptimeMillis() + (full ? WINDOW_MS : BG_WINDOW_MS);
            Thread worker = new Thread(new Runnable() {
                @Override public void run() {
                    try {
                        if (!full) Process.setThreadPriority(Process.THREAD_PRIORITY_BACKGROUND);
                        loadFont();
                    } catch (Exception | LinkageError e) {
                        Log.w(TAG, "FONT_STARTUP skipped " + e);
                    } finally {
                        finished = true;
                        done.countDown();
                        app.unregisterActivityLifecycleCallbacks(StartupFontLoad.this);
                    }
                }
            }, "kobo-startup-font");
            worker.setDaemon(true);
            worker.start();
        }

        private boolean mayWarm() throws java.io.IOException {
            if (resumed == null || recentlyTouched(1000) || readMemAvailableKb() < 160 * 1024) {
                return false;
            }
            try (BufferedReader in = new BufferedReader(new FileReader("/sys/block/mmcblk0/inflight"))) {
                String line = in.readLine();
                return line != null && IDLE_DISK.matcher(line).matches();
            }
        }

        private void loadFont() throws Exception {
            final long began = SystemClock.uptimeMillis();
            final String mode = full ? "full" : "background";
            File font = resolveFontFile(app);
            if (font == null) {
                Log.i(TAG, "FONT_STARTUP mode=" + mode + " skipped=no_font");
                return;
            }
            final String name = font.getName();
            Log.i(TAG, "FONT_STARTUP mode=" + mode + " file=" + name + " begin");
            if (full && readMemAvailableKb() < 128 * 1024) {
                Log.i(TAG, "FONT_STARTUP mode=full file=" + name + " skipped=memory");
                return;
            }
            FileDescriptor fd = Os.open(font.getPath(), OsConstants.O_RDONLY | OsConstants.O_NOFOLLOW, 0);
            long loaded = 0;
            long size = 0;
            long offset = 0;
            try {
                android.system.StructStat stat = Os.fstat(fd);
                size = stat.st_size;
                if (!OsConstants.S_ISREG(stat.st_mode) || size <= 0 || size > MAX_FONT_BYTES) {
                    Log.i(TAG, "FONT_STARTUP mode=" + mode + " file=" + name + " skipped=invalid");
                    return;
                }
                int pageSize = (int) Os.sysconf(OsConstants._SC_PAGESIZE);
                if (pageSize <= 0) return;
                byte[] resident = null;
                if (!full) {
                    resident = new byte[(int) ((size + pageSize - 1) / pageSize)];
                    long address = Os.mmap(0, size, OsConstants.PROT_READ, OsConstants.MAP_SHARED, fd, 0);
                    try {
                        Os.mincore(address, size, resident);
                    } finally {
                        Os.munmap(address, size);
                    }
                }
                byte[] chunk = new byte[full ? FULL_CHUNK : BG_CHUNK];
                while (offset < size && SystemClock.uptimeMillis() < deadline) {
                    int end = (int) Math.min(size, offset + chunk.length);
                    if (resident != null) {
                        int page = (int) (offset / pageSize);
                        if ((resident[page] & 1) != 0) {
                            offset = (long) (page + 1) * pageSize;
                            continue;
                        }
                        for (page++; (long) page * pageSize < end; page++) {
                            if ((resident[page] & 1) != 0) {
                                end = page * pageSize;
                                break;
                            }
                        }
                        if (!mayWarm()) {
                            SystemClock.sleep(120);
                            continue;
                        }
                    } else if (readMemAvailableKb() < 96 * 1024) {
                        break;
                    }
                    int count = Os.pread(fd, chunk, 0, end - (int) offset, offset);
                    if (count <= 0) break;
                    loaded += count;
                    offset += count;
                }
            } finally {
                Os.close(fd);
            }
            Log.i(TAG, "FONT_STARTUP mode=" + mode + " file=" + name + " bytes=" + loaded + " size=" + size
                    + " complete=" + (offset >= size) + " elapsed_ms=" + (SystemClock.uptimeMillis() - began));
        }

        private static File resolveFontFile(Application app) {
            File cached = readActiveFont(app);
            if (cached != null) return cached;
            File available = newestAvailableFont(app);
            if (available != null) return available;
            File known = new File("/data/local/tmp/kobo-fonts/SourceHanSerifCN-Medium_FDK_motify_strip.otf");
            if (usableFont(known)) return known;
            return null;
        }

        private static File readActiveFont(Application app) {
            File cache = new File(app.getCacheDir(), ACTIVE_FONT_CACHE);
            String path = readTextFile(cache, 4096).trim();
            if (path.length() == 0) return null;
            File file = new File(path);
            if (!usableFont(file) || !allowedFont(file, app)) return null;
            return file;
        }

        private static File newestAvailableFont(Application app) {
            File[] files;
            try {
                files = new File(app.getFilesDir(), "fonts/available").listFiles();
            } catch (Throwable t) {
                return null;
            }
            if (files == null) return null;
            File best = null;
            long bestModified = Long.MIN_VALUE;
            long bestSize = -1;
            for (File file : files) {
                if (!usableFont(file) || !hasFontExt(file.getName()) || !allowedFont(file, app)) continue;
                long modified = file.lastModified();
                long size = file.length();
                if (best == null || modified > bestModified
                        || (modified == bestModified && isCejk(file) && !isCejk(best))
                        || (modified == bestModified && isCejk(file) == isCejk(best) && size > bestSize)) {
                    best = file;
                    bestModified = modified;
                    bestSize = size;
                }
            }
            return best;
        }

        private static boolean usableFont(File file) {
            try {
                if (!file.isFile()) return false;
                long size = file.length();
                return size > 0 && size <= MAX_FONT_BYTES;
            } catch (Throwable t) {
                return false;
            }
        }

        private static boolean allowedFont(File file, Application app) {
            String canonical;
            try {
                canonical = file.getCanonicalPath();
            } catch (Throwable t) {
                return false;
            }
            if (canonical.contains("..") || canonical.contains(" (deleted)")) return false;
            if (canonical.startsWith("/system/fonts/")) return false;
            for (String root : fontRoots(app)) {
                if (canonical.startsWith(root)) return true;
                try {
                    String canonicalRoot = new File(root).getCanonicalPath();
                    if (!canonicalRoot.endsWith("/")) canonicalRoot += "/";
                    if (canonical.startsWith(canonicalRoot)) return true;
                } catch (Throwable ignored) {}
            }
            return false;
        }

        private static String[] fontRoots(Application app) {
            String files = app.getFilesDir().getAbsolutePath();
            if (!files.endsWith("/")) files += "/";
            return new String[] { files, "/data/media/0/Fonts/", "/data/media/0/KoboFonts/", "/data/local/tmp/kobo-fonts/" };
        }

        private static String canonicalPrefix(File dir) {
            try {
                String path = dir.getCanonicalPath();
                return path.endsWith("/") ? path : path + "/";
            } catch (Throwable t) {
                return null;
            }
        }

        private static boolean hasFontExt(String name) {
            String lower = name.toLowerCase(Locale.US);
            return lower.endsWith(".ttf") || lower.endsWith(".otf") || lower.endsWith(".ttc");
        }

        private static boolean isCejk(File file) {
            return "cejk.ttf".equalsIgnoreCase(file.getName());
        }

        private static String readTextFile(File file, int max) {
            try {
                if (!file.isFile()) return "";
                long length = file.length();
                if (length <= 0) return "";
                int limit = (int) Math.min(length, max);
                byte[] buffer = new byte[limit];
                FileInputStream in = new FileInputStream(file);
                try {
                    int off = 0, read;
                    while (off < limit && (read = in.read(buffer, off, limit - off)) > 0) off += read;
                    return new String(buffer, 0, off, "UTF-8");
                } finally {
                    in.close();
                }
            } catch (Throwable t) {
                return "";
            }
        }

        static final class ActiveFontTracker implements Application.ActivityLifecycleCallbacks {
            private static final long SCAN_DELAY_MS = 1500L;
            private static final long SCAN_THROTTLE_MS = 60000L;
            private final Application app;
            private boolean scanning;
            private long lastScan;

            private ActiveFontTracker(Application app) { this.app = app; }

            static void start(Application app) {
                app.registerActivityLifecycleCallbacks(new ActiveFontTracker(app));
                Log.i(TAG, "FONT_TRACKER ready");
            }

            @Override public void onActivityResumed(Activity activity) {
                if (activity == null) return;
                if (!"com.tencent.weread.ReaderFragmentActivity".equals(activity.getClass().getName())) return;
                synchronized (this) {
                    long now = SystemClock.uptimeMillis();
                    if (scanning || (lastScan != 0 && now - lastScan < SCAN_THROTTLE_MS)) return;
                    scanning = true;
                    lastScan = now;
                }
                Thread worker = new Thread(new Runnable() {
                    @Override public void run() {
                        try {
                            Process.setThreadPriority(Process.THREAD_PRIORITY_BACKGROUND);
                            SystemClock.sleep(SCAN_DELAY_MS);
                            File font = scanActiveFont(app);
                            if (font != null) {
                                Log.i(TAG, "FONT_TRACKER active=" + font.getName() + " bytes=" + font.length());
                            }
                        } catch (Throwable t) {
                            Log.w(TAG, "FONT_TRACKER scan " + t);
                        } finally {
                            synchronized (ActiveFontTracker.this) { scanning = false; }
                        }
                    }
                }, "kobo-active-font");
                worker.setDaemon(true);
                worker.start();
            }

            private static File scanActiveFont(Application app) throws Exception {
                final String availablePrefix = canonicalPrefix(new File(app.getFilesDir(), "fonts/available"));
                File best = null;
                String bestPath = null;
                boolean bestAvailable = false;
                long bestSize = -1;
                Set<String> seen = new HashSet<String>();
                BufferedReader in = new BufferedReader(new FileReader("/proc/self/maps"));
                try {
                    String line;
                    while ((line = in.readLine()) != null) {
                        int slash = line.indexOf('/');
                        if (slash < 0) continue;
                        String path = line.substring(slash);
                        if (path.contains("..") || path.contains(" (deleted)")) continue;
                        if (path.startsWith("/system/fonts/")) continue;
                        if (!hasFontExt(path) || !seen.add(path)) continue;
                        File file = new File(path);
                        if (!usableFont(file) || !allowedFont(file, app)) continue;
                        String canonical;
                        try {
                            canonical = file.getCanonicalPath();
                        } catch (Throwable t) {
                            continue;
                        }
                        boolean available = availablePrefix != null && canonical.startsWith(availablePrefix);
                        long size = file.length();
                        if (best == null || (available && !bestAvailable)
                                || (available == bestAvailable && size > bestSize)) {
                            best = file;
                            bestPath = canonical;
                            bestAvailable = available;
                            bestSize = size;
                        }
                    }
                } finally {
                    try { in.close(); } catch (Throwable ignored) {}
                }
                if (best == null) return null;
                rememberActiveFont(app, bestPath);
                return best;
            }

            private static void rememberActiveFont(Application app, String canonical) {
                try {
                    File cache = new File(app.getCacheDir(), ACTIVE_FONT_CACHE);
                    if (canonical.equals(readTextFile(cache, 4096).trim())) return;
                    File tmp = new File(cache.getPath() + ".tmp");
                    FileOutputStream out = new FileOutputStream(tmp);
                    try {
                        out.write(canonical.getBytes("UTF-8"));
                        out.flush();
                    } finally {
                        out.close();
                    }
                    if (!tmp.renameTo(cache)) {
                        cache.delete();
                        if (!tmp.renameTo(cache)) {
                            tmp.delete();
                            Log.w(TAG, "FONT_TRACKER cache_rename_failed=" + canonical);
                            return;
                        }
                    }
                    Log.i(TAG, "FONT_TRACKER cached=" + canonical);
                } catch (Throwable t) {
                    Log.w(TAG, "FONT_TRACKER cache_err=" + t);
                }
            }

            @Override public void onActivityCreated(Activity activity, Bundle state) {}
            @Override public void onActivityStarted(Activity activity) {}
            @Override public void onActivityPaused(Activity activity) {}
            @Override public void onActivityStopped(Activity activity) {}
            @Override public void onActivitySaveInstanceState(Activity activity, Bundle state) {}
            @Override public void onActivityDestroyed(Activity activity) {}
        }
    }

    /* ========================================================================
     * 0. SegPrestart (adapted from Koboweread SegPrestart.java)
     *    Pre-starts WeRead's word-segmentation service (process :seg) ~4s after
     *    WeRead main starts, so :seg forks and initializes while idle on the
     *    bookshelf instead of competing for the single CPU core during the
     *    first book open.
     *    DEFAULT OFF: live A/B showed the prestarted :seg pins 39.6-44.5 MiB PSS
     *    at oom_score_adj=500 and slows cold bookshelf / first-book focus. It is
     *    now opt-in for benchmarking/rollback via kobo-segprestart-enabled.
     * ======================================================================== */
    static final class SegPrestart implements Runnable {
        private final Application app;

        private SegPrestart(Application app) {
            this.app = app;
        }

        static void start(Application app) {
            if (!new File("/data/local/tmp/kobo-segprestart-enabled").exists()
                    || new File("/data/local/tmp/kobo-segprestart-disabled").exists()) {
                Log.i(TAG, "SEG_PRESTART skipped=default_off");
                return;
            }
            Thread t = new Thread(new SegPrestart(app), "kobo-seg-prestart");
            t.setDaemon(true);
            t.start();
        }

        @Override
        public void run() {
            try {
                Process.setThreadPriority(19);
                Thread.sleep(4000);
                Intent intent = new Intent().setComponent(new ComponentName(
                        "com.tencent.weread.eink",
                        "com.tencent.weread.reader.segment.aidl.SegmentService"));
                ComponentName cn = app.startService(intent);
                Log.i(TAG, "SEG_PRESTART result=" + cn);
            } catch (Throwable t) {
                Log.w(TAG, "SEG_PRESTART err=" + t);
            }
        }
    }

    /* ========================================================================
     * 0b. OpenBoost — yield background pools for 2.5s when
     *     ReaderFragmentActivity is created so UI (0) and TypeSetting (1) own
     *     the single Cortex-A9 core during initial layout. The restore pass
     *     matches libkobo_madvise.so's steady-state policy exactly.
     * ======================================================================== */
    static final class OpenBoost implements Application.ActivityLifecycleCallbacks {
        private static final long BOOST_MS = 2500;
        private final Handler handler = new Handler(Looper.getMainLooper());
        private final Runnable restore = new Runnable() {
            @Override public void run() { applyPoolNice(6, 12, 14); }
        };

        static void start(Application app) {
            app.registerActivityLifecycleCallbacks(new OpenBoost());
            Log.i(TAG, "OPEN_BOOST ready ms=" + BOOST_MS);
        }

        /* commonNice: WRCommonPool; poolNice: network/DB/Rx pools; glideNice: glide-*. */
        private static void applyPoolNice(int commonNice, int poolNice, int glideNice) {
            File taskDir = new File("/proc/self/task");
            String[] tids = taskDir.list();
            if (tids == null) return;
            for (String s : tids) {
                int tid;
                try { tid = Integer.parseInt(s); } catch (NumberFormatException e) { continue; }
                BufferedReader br = null;
                try {
                    br = new BufferedReader(new FileReader("/proc/self/task/" + s + "/comm"));
                    String comm = br.readLine();
                    if (comm == null) continue;
                    if (comm.startsWith("autoflush") || comm.startsWith("Bugly-") ||
                        comm.startsWith("BuglyThread") || comm.startsWith("BUGLY_") ||
                        comm.startsWith("WRTimeReport") || comm.startsWith("RMonitor") ||
                        comm.startsWith("Beacon") || comm.startsWith("TPNS")) {
                        // Noisy background log/telemetry writers stay pinned at nice 19
                        // on both the boost and restore passes; never raise them back.
                        Process.setThreadPriority(tid, 19);
                    } else if (comm.startsWith("Profile Saver")) {
                        Process.setThreadPriority(tid, 15);
                    } else if (comm.startsWith("glide-")) {
                        Process.setThreadPriority(tid, glideNice);
                    } else if (comm.startsWith("WRNetworkPool") || comm.startsWith("MPool") ||
                        comm.startsWith("OkHttp") || comm.startsWith("WRLowPriorityPo") ||
                        comm.startsWith("RxComputation") || comm.startsWith("RxIoScheduler")) {
                        Process.setThreadPriority(tid, poolNice);
                    } else if (comm.startsWith("WRCommonPool")) {
                        Process.setThreadPriority(tid, commonNice);
                    }
                } catch (Throwable ignored) {
                } finally {
                    try { if (br != null) br.close(); } catch (Throwable ignored) {}
                }
            }
        }

        @Override public void onActivityCreated(Activity a, Bundle b) {
            if (a != null && "com.tencent.weread.ReaderFragmentActivity".equals(a.getClass().getName())) {
                applyPoolNice(12, 16, 16);
                handler.removeCallbacks(restore);
                handler.postDelayed(restore, BOOST_MS);
            }
        }
        @Override public void onActivityStarted(Activity a) {}
        @Override public void onActivityResumed(Activity a) {}
        @Override public void onActivityPaused(Activity a) {}
        @Override public void onActivityStopped(Activity a) {}
        @Override public void onActivitySaveInstanceState(Activity a, Bundle b) {}
        @Override public void onActivityDestroyed(Activity a) {}
    }

    /* ========================================================================
     * 0c. BookshelfRgb565 — WeRead's bookshelf only draws cover grids, so a
     *     16-bit surface is visually lossless and halves its launch/bookshelf
     *     buffer RAM (16.2 -> 8.1 MB). ReaderFragmentActivity is switched to
     *     RGB_565 ONLY when libkobo_madvise.so verified and installed
     *     NEON_BLIT16 (neonBlit16Ready == true) and the
     *     /data/local/tmp/kobo-reader-rgba8888 fallback marker is absent;
     *     otherwise the reader stays RGBA_8888 (safe fallback).
     *     /data/local/tmp/kobo-rgb565-disabled disables bookshelf 565 too.
     * ======================================================================== */
    static final class BookshelfRgb565 implements Application.ActivityLifecycleCallbacks {
        private static final String BOOKSHELF = "com.tencent.weread.WeReadFragmentActivity";
        private static final String READER = "com.tencent.weread.ReaderFragmentActivity";
        private static volatile boolean readerEnabled;
        private static Field activityInfoField;

        static void start(Application app) {
            readerEnabled = neonBlit16Ready
                    && !new File("/data/local/tmp/kobo-reader-rgba8888").exists();
            if (new File("/data/local/tmp/kobo-rgb565-disabled").exists()) return;
            try {
                app.registerActivityLifecycleCallbacks(new BookshelfRgb565());
                Log.i(TAG, "BOOKSHELF_RGB565 ready reader=" + readerEnabled);
            } catch (Throwable err) {
                Log.w(TAG, "BOOKSHELF_RGB565 start err=" + err);
            }
            Looper main = Looper.getMainLooper();
            if (main != null) {
                new Handler(main).post(new Runnable() {
                    @Override public void run() { applyExisting(); }
                });
            }
        }

        /* ActivityThread.handleResumeActivity() runs AFTER onActivityResumed() and
           copies ActivityInfo.FLAG_HARDWARE_ACCELERATED back into the window
           LayoutParams right before wm.addView(decor, l). Clearing the
           ActivityInfo bit is the only hook that survives that re-add. */
        private static void clearActivityHwAccel(Activity a) {
            try {
                if (activityInfoField == null) {
                    activityInfoField = findField(Activity.class, "mActivityInfo");
                }
                Object info = activityInfoField.get(a);
                if (info instanceof ActivityInfo) {
                    ((ActivityInfo) info).flags &= ~ActivityInfo.FLAG_HARDWARE_ACCELERATED;
                }
            } catch (Throwable ignored) {}
        }

        private static void apply(Activity a) {
            if (a == null) return;
            String cn = a.getClass().getName();
            if (!BOOKSHELF.equals(cn) && !(readerEnabled && READER.equals(cn))) return;
            /* Must run even when the window already looks correct: the early
               return below would otherwise skip clearing ActivityInfo on every
               resume after the first, and handleResumeActivity() would put the
               window flag back. */
            clearActivityHwAccel(a);
            try {
                Window w = a.getWindow();
                if (w == null) return;
                WindowManager.LayoutParams lp = w.getAttributes();
                if (lp != null
                        && (lp.flags & WindowManager.LayoutParams.FLAG_HARDWARE_ACCELERATED) == 0
                        && lp.format == PixelFormat.RGB_565) {
                    return;
                }
                w.clearFlags(WindowManager.LayoutParams.FLAG_HARDWARE_ACCELERATED);
                w.setFormat(PixelFormat.RGB_565);
                Log.i(TAG, "BOOKSHELF_RGB565 applied act=" + a.getClass().getSimpleName());
            } catch (Throwable err) {
                Log.w(TAG, "BOOKSHELF_RGB565 err=" + err);
            }
        }

        private static void applyExisting() {
            try {
                Object at = Class.forName("android.app.ActivityThread")
                        .getMethod("currentActivityThread").invoke(null);
                if (at == null) return;
                Object activities = findField(at.getClass(), "mActivities").get(at);
                if (!(activities instanceof Map)) return;
                for (Object rec : ((Map<?, ?>) activities).values().toArray()) {
                    if (rec == null) continue;
                    Object act = findField(rec.getClass(), "activity").get(rec);
                    if (act instanceof Activity) apply((Activity) act);
                }
            } catch (Throwable err) {
                Log.w(TAG, "BOOKSHELF_RGB565 scan err=" + err);
            }
        }

        @Override public void onActivityCreated(Activity a, Bundle b) {
            apply(a);
        }
        @Override public void onActivityStarted(Activity a) {
            apply(a);
        }
        @Override public void onActivityResumed(final Activity a) {
            apply(a);
            if (a == null) return;
            String cn = a.getClass().getName();
            if (!BOOKSHELF.equals(cn) && !(readerEnabled && READER.equals(cn))) return;
            /* Belt-and-suspenders: handleResumeActivity() re-adds the HW-accel
               window flag from ActivityInfo after this callback returns, so
               re-apply once on the next main-loop turn, holding the Activity
               weakly so a destroyed Activity is never leaked. */
            Looper main = Looper.getMainLooper();
            if (main == null) return;
            final WeakReference<Activity> ref = new WeakReference<Activity>(a);
            new Handler(main).post(new Runnable() {
                @Override public void run() { apply(ref.get()); }
            });
        }
        @Override public void onActivityPaused(Activity a) {}
        @Override public void onActivityStopped(Activity a) {}
        @Override public void onActivitySaveInstanceState(Activity a, Bundle b) {}
        @Override public void onActivityDestroyed(Activity a) {}
    }

    static Method findMethod(Class<?> c, String name, Class<?>... types) throws NoSuchMethodException {
        for (Class<?> k = c; k != null; k = k.getSuperclass()) {
            try {
                Method m = k.getDeclaredMethod(name, types);
                m.setAccessible(true);
                return m;
            } catch (NoSuchMethodException ignored) {
            }
        }
        throw new NoSuchMethodException(c.getName() + "." + name);
    }

    static int readMemAvailableKb() {
        BufferedReader in = null;
        try {
            in = new BufferedReader(new FileReader("/proc/meminfo"));
            String line;
            while ((line = in.readLine()) != null) {
                if (line.startsWith("MemAvailable:")) {
                    String[] parts = line.substring(13).trim().split("\\s+");
                    return Integer.parseInt(parts[0]);
                }
            }
        } catch (Throwable ignored) {
        } finally {
            try { if (in != null) in.close(); } catch (Throwable ignored) {}
        }
        return -1;
    }

    static Field findField(Class<?> c, String name) throws NoSuchFieldException {
        for (Class<?> k = c; k != null; k = k.getSuperclass()) {
            try {
                Field f = k.getDeclaredField(name);
                f.setAccessible(true);
                return f;
            } catch (NoSuchFieldException ignored) {
            }
        }
        throw new NoSuchFieldException(c.getName() + "." + name);
    }

    static int readSelfRssKb() {
        BufferedReader in = null;
        try {
            in = new BufferedReader(new FileReader("/proc/self/status"));
            String line;
            while ((line = in.readLine()) != null) {
                if (line.startsWith("VmRSS:")) {
                    String[] parts = line.substring(6).trim().split("\\s+");
                    return Integer.parseInt(parts[0]);
                }
            }
        } catch (Throwable ignored) {
        } finally {
            try { if (in != null) in.close(); } catch (Throwable ignored) {}
        }
        return -1;
    }

    /* ---------------------------------------------------------------------- */
    /* 1. FontSizeCache                                                       */
    /* ---------------------------------------------------------------------- */
    private static final class FontSizeCache implements Runnable {
        private static final String FSM = "com.tencent.weread.fontsize.FontSizeManager";
        private static final long TTL_MS = 2000;
        private static FontSizeCache instance;

        private final Application app;
        private final Handler handler;
        private Object fsm, oldLayout, oldHierarchy, changeListener;
        private Field layoutField, hierarchyField, listenerInfoField, layoutListenersField, groupHierarchyField;
        private Method getCurrent, hModeGetter, isFunctionOfArity, function1Invoke;
        private Object hModeHolder, hierarchyMode;
        private Class<?> qqFaceView;
        private int tagLogic, tagCurrent;
        private int cached = Integer.MIN_VALUE;
        private long cachedAt;
        private boolean active, failed;
        private long reads, hits;
        private int walks, quietWalks, polls;

        final View.OnLayoutChangeListener layout = new View.OnLayoutChangeListener() {
            public void onLayoutChange(View v, int l, int t, int r, int b, int ol, int ot, int or, int ob) {
                if (!active) {
                    ((View.OnLayoutChangeListener) oldLayout).onLayoutChange(v, l, t, r, b, ol, ot, or, ob);
                    return;
                }
                try {
                    if (!(v instanceof ViewGroup)) return;
                    ViewGroup g = (ViewGroup) v;
                    int n = g.getChildCount();
                    for (int i = 0; i < n; i++) {
                        View c = g.getChildAt(i);
                        if (c != null && !matches(c)) dispatch(c);
                    }
                } catch (Throwable err) {
                    fail(err);
                }
            }
        };

        final ViewGroup.OnHierarchyChangeListener hierarchy = new ViewGroup.OnHierarchyChangeListener() {
            public void onChildViewAdded(View parent, View child) {
                if (!active) {
                    ((ViewGroup.OnHierarchyChangeListener) oldHierarchy).onChildViewAdded(parent, child);
                    return;
                }
                try {
                    if (child != null && !matches(child)) dispatch(child);
                } catch (Throwable err) {
                    fail(err);
                }
            }
            public void onChildViewRemoved(View parent, View child) {}
        };

        private FontSizeCache(Application app, Handler handler) {
            this.app = app;
            this.handler = handler;
        }

        static void start(final Application app) {
            if (new File("/data/local/tmp/kobo-fontcache-disabled").exists()) {
                Log.i(TAG, "FONTSIZE_CACHE disabled");
                return;
            }
            Looper main = Looper.getMainLooper();
            if (main == null) return;
            Handler h = new Handler(main);
            instance = new FontSizeCache(app, h);
            h.postDelayed(instance, 500);
        }

        public void run() {
            if (failed) return;
            try {
                if (!active) {
                    if (++polls > 600) {
                        Log.i(TAG, "FONTSIZE_CACHE no_activity");
                        return;
                    }
                    Object at = Class.forName("android.app.ActivityThread")
                            .getMethod("currentActivityThread").invoke(null);
                    if (at == null) { handler.postDelayed(this, 100); return; }
                    Map<?, ?> acts = (Map<?, ?>) findField(at.getClass(), "mActivities").get(at);
                    if (acts == null || acts.isEmpty()) { handler.postDelayed(this, 100); return; }
                    install(app.getClassLoader());
                    handler.postDelayed(this, 5000);
                    return;
                }
                int replaced = walkWindows();
                walks++;
                quietWalks = (replaced == 0) ? (quietWalks + 1) : 0;
                Log.i(TAG, "FONTSIZE_CACHE walk=" + walks + " replaced=" + replaced
                        + " reads=" + reads + " hits=" + hits);
                if (quietWalks < 3) handler.postDelayed(this, walks < 2 ? 30000 : 60000);
            } catch (Throwable err) {
                fail(err);
            }
        }

        private void install(ClassLoader cl) throws Exception {
            Class<?> m = Class.forName(FSM, true, cl);
            fsm = findField(m, "INSTANCE").get(null);
            getCurrent = m.getMethod("getCurrentFontSize");
            getCurrent.setAccessible(true);
            layoutField = findField(m, "mOnLayoutChangeListener");
            hierarchyField = findField(m, "mOnHierarchyChangeListener");
            oldLayout = layoutField.get(null);
            oldHierarchy = hierarchyField.get(null);

            Class<?> ids = Class.forName("com.tencent.weread.fontsize.R$id", true, cl);
            tagLogic = ids.getField("weread_adaptive_text_size_logic").getInt(null);
            tagCurrent = ids.getField("weread_adaptive_current_text_size").getInt(null);
            qqFaceView = Class.forName("com.qmuiteam.qmui.qqface.QMUIQQFaceView", false, cl);

            Class<?> h = Class.forName("d2.h", true, cl);
            hModeHolder = findField(h, "j").get(null);
            hModeGetter = Class.forName("d2.h$e", false, cl).getMethod("a", ViewGroup.class);
            hModeGetter.setAccessible(true);
            hierarchyMode = findField(Class.forName("d2.h$d", true, cl), "LISTEN_ON_HIERARCHY_CHANGE").get(null);

            isFunctionOfArity = Class.forName("kotlin.jvm.internal.H", true, cl)
                    .getMethod("f", Object.class, int.class);
            isFunctionOfArity.setAccessible(true);
            function1Invoke = Class.forName("l4.l", false, cl).getMethod("invoke", Object.class);
            function1Invoke.setAccessible(true);

            listenerInfoField = findField(View.class, "mListenerInfo");
            layoutListenersField = findField(Class.forName("android.view.View$ListenerInfo"), "mOnLayoutChangeListeners");
            groupHierarchyField = findField(ViewGroup.class, "mOnHierarchyChangeListener");

            if (oldLayout == null || oldHierarchy == null || hModeHolder == null) {
                throw new IllegalStateException("listeners not set");
            }

            final Class<?> iface = Class.forName("com.tencent.weread.fontsize.OnFontSizeChangeListener", false, cl);
            changeListener = Proxy.newProxyInstance(cl, new Class<?>[] { iface }, new InvocationHandler() {
                public Object invoke(Object proxy, Method method, Object[] args) {
                    String n = method.getName();
                    if ("equals".equals(n)) return proxy == args[0];
                    if ("hashCode".equals(n)) return System.identityHashCode(proxy);
                    if ("toString".equals(n)) return "kobo-fontsize-cache";
                    cached = Integer.MIN_VALUE;
                    return null;
                }
            });
            m.getMethod("addFontSizeChangeListener", iface).invoke(fsm, changeListener);
            int size = font();
            layoutField.set(null, layout);
            hierarchyField.set(null, hierarchy);
            active = true;
            int replaced = walkWindows();
            Log.i(TAG, "FONTSIZE_CACHE ready size=" + size + " replaced=" + replaced);
        }

        private int font() throws Exception {
            long now = SystemClock.uptimeMillis();
            if (cached != Integer.MIN_VALUE && now - cachedAt < TTL_MS) {
                hits++;
                return cached;
            }
            reads++;
            cached = (Integer) getCurrent.invoke(fsm);
            cachedAt = now;
            return cached;
        }

        private boolean matches(View v) throws Exception {
            Object cur = v.getTag(tagCurrent);
            return cur instanceof Integer && ((Integer) cur).intValue() == font();
        }

        private void dispatch(View v) throws Exception {
            if (v instanceof ViewGroup) {
                ViewGroup g = (ViewGroup) v;
                if (hModeGetter.invoke(hModeHolder, g) == hierarchyMode) g.setOnHierarchyChangeListener(hierarchy);
                else g.addOnLayoutChangeListener(layout);
                int n = g.getChildCount();
                for (int i = 0; i < n; i++) {
                    View c = g.getChildAt(i);
                    if (c != null) dispatch(c);
                }
                return;
            }
            if (v instanceof TextView) {
                CharSequence cs = ((TextView) v).getText();
                if (cs != null && cs.length() >= 7 && cs.length() <= 14 && cs.toString().contains("上滑显示工具栏")) {
                    if (v.getVisibility() != View.GONE) v.setVisibility(View.GONE);
                    if (v.getParent() instanceof ViewGroup) {
                        ViewGroup p = (ViewGroup) v.getParent();
                        if (p.getChildCount() <= 2 && p.getVisibility() != View.GONE) p.setVisibility(View.GONE);
                    }
                    return;
                }
            }
            if (!(v instanceof TextView) && !qqFaceView.isInstance(v)) return;
            Object logic = v.getTag(tagLogic);
            Object cur = v.getTag(tagCurrent);
            int size = font();
            if (cur instanceof Integer && ((Integer) cur).intValue() == size) return;
            if (!(Boolean) isFunctionOfArity.invoke(null, logic, 1)) return;
            v.setTag(tagCurrent, Integer.valueOf(size));
            function1Invoke.invoke(logic, v);
            v.invalidate();
        }

        private int walkWindows() throws Exception {
            Class<?> wmg = Class.forName("android.view.WindowManagerGlobal");
            Object global = wmg.getMethod("getInstance").invoke(null);
            List<?> roots = (List<?>) findField(wmg, "mRoots").get(global);
            int n = 0;
            Object[] list;
            synchronized (findField(wmg, "mLock").get(global)) {
                list = roots.toArray();
            }
            for (Object root : list) {
                View v = (View) findField(root.getClass(), "mView").get(root);
                if (v != null) {
                    n += swap(v, active ? oldLayout : layout, active ? layout : oldLayout,
                            active ? oldHierarchy : hierarchy, active ? hierarchy : oldHierarchy);
                }
            }
            return n;
        }

        @SuppressWarnings("unchecked")
        private int swap(View v, Object fromL, Object toL, Object fromH, Object toH) throws Exception {
            int n = 0;
            Object info = listenerInfoField.get(v);
            if (info != null) {
                ArrayList<Object> ls = (ArrayList<Object>) layoutListenersField.get(info);
                if (ls != null) {
                    int i = ls.indexOf(fromL);
                    if (i >= 0) {
                        if (ls.contains(toL)) ls.remove(i);
                        else ls.set(i, toL);
                        n++;
                    }
                }
            }
            if (v instanceof ViewGroup) {
                ViewGroup g = (ViewGroup) v;
                if (groupHierarchyField.get(g) == fromH) {
                    groupHierarchyField.set(g, toH);
                    n++;
                }
                int c = g.getChildCount();
                for (int i = 0; i < c; i++) {
                    View child = g.getChildAt(i);
                    if (child != null) n += swap(child, fromL, toL, fromH, toH);
                }
            }
            return n;
        }

        private void fail(Throwable err) {
            Log.w(TAG, "FONTSIZE_CACHE error: " + err);
            if (failed) return;
            failed = true;
            if (!active) return;
            active = false;
            try {
                layoutField.set(null, oldLayout);
                hierarchyField.set(null, oldHierarchy);
                Log.i(TAG, "FONTSIZE_CACHE restored replaced=" + walkWindows());
            } catch (Throwable again) {
                Log.w(TAG, "FONTSIZE_CACHE restore failed: " + again);
            }
        }
    }

    /* ---------------------------------------------------------------------- */
    /* 2. ReaderPageRelease                                                   */
    /* ---------------------------------------------------------------------- */
    private static final class ReaderPageRelease implements Runnable {
        private static final long PERIOD_MS = 30000;
        private static final String PAGE_OBSERVER = "com.tencent.weread.reader.domain.Page$1";

        private final Application app;
        private final Handler handler;
        private Field holderField, actionRefField, delegateField, observersField, outerField, callbackField, progressField;
        private int failures;
        private long released;

        private ReaderPageRelease(Application app, Handler handler) {
            this.app = app;
            this.handler = handler;
        }

        static void start(Application app) {
            if (new File("/data/local/tmp/kobo-pagefix-disabled").exists()) {
                Log.i(TAG, "PAGE_RELEASE disabled");
                return;
            }
            Looper main = Looper.getMainLooper();
            if (main == null) return;
            Handler h = new Handler(main);
            h.postDelayed(new ReaderPageRelease(app, h), PERIOD_MS);
            Log.i(TAG, "PAGE_RELEASE ready period_ms=" + PERIOD_MS);
        }

        public void run() {
            try {
                prune();
                failures = 0;
            } catch (Throwable err) {
                Log.w(TAG, "PAGE_RELEASE error: " + err);
                if (++failures >= 3) {
                    Log.w(TAG, "PAGE_RELEASE stopped");
                    return;
                }
            }
            handler.postDelayed(this, PERIOD_MS);
        }

        private void pruneObservable(DataSetObservable obs, int[] stats) throws Exception {
            ArrayList<?> list = (ArrayList<?>) observersField.get(obs);
            if (list == null || list.isEmpty()) return;
            Object[] observers;
            synchronized (list) { observers = list.toArray(); }
            for (Object observer : observers) {
                if (observer == null) continue;
                String cn = observer.getClass().getName();
                if (!cn.startsWith("com.tencent.weread.reader.domain.Page$")) continue;
                Field outF;
                try { outF = findField(observer.getClass(), "this$0"); } catch (NoSuchFieldException e) { continue; }
                Object page = outF.get(observer);
                if (page == null) continue;
                if (callbackField == null) {
                    callbackField = findField(page.getClass(), "drawViewCallback");
                    try { progressField = findField(page.getClass(), "mChapterProgress"); } catch (NoSuchFieldException ignored) {}
                }
                if (callbackField.get(page) != null) { stats[1]++; continue; }
                obs.unregisterObserver((DataSetObserver) observer);
                if (progressField != null && progressField.get(page) == obs) progressField.set(page, null);
                stats[0]++;
            }
        }

        private void scanContainer(Object obj, int[] stats) throws Exception {
            if (obj == null) return;
            if (obj instanceof DataSetObservable) {
                pruneObservable((DataSetObservable) obj, stats);
                return;
            }
            if (obj instanceof SparseArray) {
                SparseArray<?> arr = (SparseArray<?>) obj;
                for (int i = 0; i < arr.size(); i++) {
                    Object v = arr.valueAt(i);
                    if (v instanceof DataSetObservable) pruneObservable((DataSetObservable) v, stats);
                }
            }
        }

        private void prune() throws Exception {
            if (observersField == null) {
                ClassLoader loader = app.getClassLoader();
                Class<?> plc = Class.forName("com.tencent.weread.reader.plugin.PluginLifecycle", false, loader);
                try {
                    holderField = findField(plc, "readerHolder");
                    Class<?> rhc = Class.forName("com.tencent.weread.reader.plugin.PluginLifecycle$ReaderHolder", false, loader);
                    actionRefField = findField(rhc, "actionDelegate");
                } catch (NoSuchFieldException fallback) {
                    delegateField = findField(plc, "mActionDelegate");
                }
                observersField = findField(android.database.Observable.class, "mObservers");
            }
            Object delegate = null;
            if (holderField != null) {
                Object holder = holderField.get(null);
                if (holder == null) return;
                Object ref = actionRefField.get(holder);
                if (ref instanceof java.lang.ref.WeakReference) {
                    delegate = ((java.lang.ref.WeakReference<?>) ref).get();
                } else {
                    delegate = ref;
                }
            } else if (delegateField != null) {
                delegate = delegateField.get(null);
            }
            if (delegate == null) return;
            Object fragment;
            try {
                fragment = findField(delegate.getClass(), "this$0").get(delegate);
            } catch (NoSuchFieldException other) {
                return;
            }
            if (fragment == null || !fragment.getClass().getName().endsWith(".BookFragment")) return;
            int[] stats = new int[2]; // [0]=pruned, [1]=kept
            for (Class<?> c = fragment.getClass(); c != null && c.getName().startsWith("com.tencent.weread."); c = c.getSuperclass()) {
                for (Field f : c.getDeclaredFields()) {
                    if ((f.getModifiers() & java.lang.reflect.Modifier.STATIC) != 0) continue;
                    f.setAccessible(true);
                    Object val = f.get(fragment);
                    if (val == null) continue;
                    if (val instanceof DataSetObservable || val instanceof SparseArray) {
                        scanContainer(val, stats);
                    } else if (val.getClass().getName().startsWith("com.tencent.weread.reader.")) {
                        for (Field f2 : val.getClass().getDeclaredFields()) {
                            if ((f2.getModifiers() & java.lang.reflect.Modifier.STATIC) != 0) continue;
                            Class<?> t2 = f2.getType();
                            if (DataSetObservable.class.isAssignableFrom(t2) || SparseArray.class.isAssignableFrom(t2)) {
                                f2.setAccessible(true);
                                scanContainer(f2.get(val), stats);
                            }
                        }
                    }
                }
            }
            if (stats[0] > 0) {
                released += stats[0];
                Log.i(TAG, "PAGE_RELEASE released=" + stats[0] + " on_screen=" + stats[1] + " total=" + released);
            }
        }
    }

    /* ---------------------------------------------------------------------- */
    /* 3. SegDictRelease                                                      */
    /* ---------------------------------------------------------------------- */
    private static final class SegDictRelease implements Runnable {
        private static final String SERVICE = "com.tencent.weread.reader.segment.aidl.SegmentService";
        private static final long START_DELAY_MS = 5000;
        /* Poll fast while the dictionary is loaded: 2 x 1.5 s idle checks after
           SegmentService unbinds nulls the static reference before ART's 5 s
           background HomogeneousSpaceCompact can copy the still-resident
           dictionary (+20-29 MiB RSS spike on the single Cortex-A9 core). */
        private static final long POLL_LOADED_MS = 1500;
        private static final long POLL_IDLE_MS = 5000;
        private static final int IDLE_CHECKS_NEEDED = 2;
        private static final long POST_NULL_WAIT_MS = 3000;
        private static final int POST_NULL_HEAP_KB = 12 * 1024;
        private static final int POST_NULL_RSS_KB = 75 * 1024;
        private static final long IDLE_EXIT_MS = 45000;       /* keep :seg warm across quick book switches */
        private static final long IDLE_EXIT_QUIET_MS = 10000;
        private static final int IDLE_EXIT_MIN_OOM_ADJ = 900;
        private enum DictionaryState {
            BUSY_NO_DICT, BUSY_WITH_DICT, IDLE_NO_DICT, IDLE_WITH_DICT, RELEASED, EXIT_READY
        }
        private static volatile boolean segBusy;
        private final Application app;
        private final Handler main = new Handler(Looper.getMainLooper());
        private Field singleton, services, loading, segmenting;
        private Object lastService;

        private SegDictRelease(Application app) {
            this.app = app;
        }

        static void start(Application app) {
            if (new File("/data/local/tmp/kobo-segdict-disabled").exists()) {
                Log.i(TAG, "SEG_DICT disabled");
                return;
            }
            Thread t = new Thread(new SegDictRelease(app), "kobo-seg-dict");
            t.setDaemon(true);
            t.start();
        }

        static boolean isBusy() { return segBusy; }

        private static long heapKb() {
            Runtime rt = Runtime.getRuntime();
            return (rt.totalMemory() - rt.freeMemory()) >> 10;
        }

        /* Fail-safe: any read/parse error must never make the idle exit eligible. */
        private static int readSelfOomScoreAdj() {
            BufferedReader in = null;
            try {
                in = new BufferedReader(new FileReader("/proc/self/oom_score_adj"));
                String line = in.readLine();
                if (line != null) return Integer.parseInt(line.trim());
            } catch (Throwable ignored) {
            } finally {
                try { if (in != null) in.close(); } catch (Throwable ignored) {}
            }
            return Integer.MIN_VALUE;
        }

        private Object currentService() throws Exception {
            Object at = Class.forName("android.app.ActivityThread")
                    .getMethod("currentActivityThread").invoke(null);
            if (at == null) return null;
            if (services == null) services = findField(at.getClass(), "mServices");
            Map<?, ?> m = (Map<?, ?>) services.get(at);
            if (m == null) return null;
            for (Object s : m.values().toArray()) {
                if (s != null && SERVICE.equals(s.getClass().getName())) return s;
            }
            return null;
        }

        private boolean busy(Object service) throws Exception {
            if (service == null) return false;
            if (segmenting == null) {
                Class<?> c = service.getClass();
                segmenting = findField(c, "segmentingSet");
                loading = findField(c, "loadingSet");
            }
            return !((Collection<?>) segmenting.get(service)).isEmpty()
                    || !((Collection<?>) loading.get(service)).isEmpty();
        }

        private boolean idle() throws Exception {
            Object s = currentService();
            if (s != null) lastService = s;
            segBusy = busy(s != null ? s : lastService);
            return s == null && !segBusy;
        }

        private DictionaryState checkDictionary(final boolean mayReleaseDict, final boolean mayIdleExit,
                final long idleMs) throws Exception {
            // Serialize with service creation/destruction on ActivityThread. The
            // dictionary is used from worker threads while the service is live, so
            // this is also what makes nulling Dictionary.singleton crash-safe.
            FutureTask<DictionaryState> check = new FutureTask<DictionaryState>(new Callable<DictionaryState>() {
                @Override public DictionaryState call() throws Exception {
                    boolean serviceIdle = idle();
                    boolean hasDict = singleton.get(null) != null;
                    if (!serviceIdle) {
                        return hasDict ? DictionaryState.BUSY_WITH_DICT : DictionaryState.BUSY_NO_DICT;
                    }
                    if (hasDict) {
                        if (!mayReleaseDict) return DictionaryState.IDLE_WITH_DICT;
                        singleton.set(null, null);
                        lastService = null;
                        return DictionaryState.RELEASED;
                    }
                    if (mayIdleExit) {
                        int oomAdj = readSelfOomScoreAdj();
                        if (oomAdj >= IDLE_EXIT_MIN_OOM_ADJ) {
                            /* Kill from ActivityThread's main Looper so handleCreateService/
                               handleBindService cannot interleave before the process dies. */
                            lastService = null;
                            Log.i(TAG, "SEG_IDLE_EXIT idle_ms=" + idleMs
                                    + " oom_adj=" + oomAdj + " rss_kb=" + readSelfRssKb());
                            Process.killProcess(Process.myPid());
                            return DictionaryState.EXIT_READY;
                        }
                    }
                    return DictionaryState.IDLE_NO_DICT;
                }
            });
            return main.post(check) ? check.get() : DictionaryState.BUSY_NO_DICT;
        }

        public void run() {
            try { Thread.sleep(START_DELAY_MS); } catch (InterruptedException stop) { return; }
            Log.i(TAG, "SEG_DICT ready");
            int failures = 0, idleChecks = 0;
            boolean wasLoaded = false;
            long idleSinceMs = 0;
            while (failures < 5) {
                try {
                    Thread.sleep(wasLoaded ? POLL_LOADED_MS : POLL_IDLE_MS);
                    if (singleton == null) {
                        ClassLoader cl = app.getClassLoader();
                        singleton = findField(Class.forName("moai.ik.dic.Dictionary", false, cl), "singleton");
                        Log.i(TAG, "SEG_DICT field_found");
                    }
                    long now = SystemClock.uptimeMillis();
                    long idleMs = idleSinceMs > 0 ? now - idleSinceMs : 0;
                    boolean mayIdleExit = idleSinceMs > 0 && idleMs >= IDLE_EXIT_MS
                            && !recentlyTouched(IDLE_EXIT_QUIET_MS)
                            && !new File("/data/local/tmp/kobo-segexit-disabled").exists();
                    DictionaryState state = checkDictionary(
                            idleChecks + 1 >= IDLE_CHECKS_NEEDED, mayIdleExit, idleMs);
                    boolean loaded = state == DictionaryState.BUSY_WITH_DICT
                            || state == DictionaryState.IDLE_WITH_DICT;
                    if (loaded && !wasLoaded) {
                        Log.i(TAG, "SEG_DICT loaded heap_kb=" + heapKb() + " rss_kb=" + readSelfRssKb());
                    }
                    wasLoaded = loaded;
                    if (state == DictionaryState.BUSY_NO_DICT || state == DictionaryState.BUSY_WITH_DICT) {
                        idleChecks = 0;
                        idleSinceMs = 0;
                    } else {
                        if (idleSinceMs == 0) idleSinceMs = SystemClock.uptimeMillis();
                        idleChecks = state == DictionaryState.IDLE_WITH_DICT
                                ? Math.min(idleChecks + 1, IDLE_CHECKS_NEEDED) : 0;
                    }
                    if (state == DictionaryState.RELEASED) {
                        long before = heapKb();
                        int rss = readSelfRssKb();
                        Log.i(TAG, "SEG_DICT nulled heap_kb=" + before + " rss_kb=" + rss);
                        /* Let ART's own 5 s background compaction sweep the dead
                           dictionary for free instead of forcing a copy spike. */
                        Thread.sleep(POST_NULL_WAIT_MS);
                        if (!segBusy && !recentlyTouched(3000)
                                && (heapKb() > POST_NULL_HEAP_KB || readSelfRssKb() > POST_NULL_RSS_KB)) {
                            Class<?> vm = Class.forName("dalvik.system.VMRuntime");
                            Object runtime = vm.getMethod("getRuntime").invoke(null);
                            try {
                                Process.setThreadPriority(0);
                                vm.getMethod("concurrentGC").invoke(runtime);
                                vm.getMethod("trimHeap").invoke(runtime);
                            } finally {
                                try { Process.setThreadPriority(12); } catch (Throwable ignored) {}
                            }
                            Log.i(TAG, "SEG_DICT released heap_kb=" + before + "->" + heapKb()
                                    + " rss_kb=" + rss + "->" + readSelfRssKb());
                        }
                    } else if (state == DictionaryState.EXIT_READY) {
                        /* The kill already happened inside checkDictionary() on the main
                           Looper, serialized against ActivityThread service creation. */
                        return;
                    }
                } catch (InterruptedException stop) {
                    break;
                } catch (Throwable err) {
                    failures++;
                    Log.w(TAG, "SEG_DICT error: " + err);
                    if (err instanceof NoSuchFieldException
                            || err instanceof ClassNotFoundException
                            || err instanceof ClassCastException) {
                        break;
                    }
                }
            }
            segBusy = false;
            Log.i(TAG, "SEG_DICT stopped");
        }
    }

    /* ---------------------------------------------------------------------- */
    /* 4. RMonitorStopper                                                     */
    /* ---------------------------------------------------------------------- */
    private static final class RMonitorStopper implements Runnable {
        private final Application app;
        private final Handler handler;
        private int pass;

        private RMonitorStopper(Application app) {
            this.app = app;
            this.handler = new Handler(Looper.getMainLooper());
        }

        static void start(Application app) {
            RMonitorStopper s = new RMonitorStopper(app);
            s.handler.postDelayed(s, 10000);
        }

        public void run() {
            pass++;
            try {
                ClassLoader cl = app.getClassLoader();
                Class<?> rm = Class.forName("com.tencent.rmonitor.RMonitor", false, cl);
                rm.getMethod("abolish").invoke(null);
                Log.i(TAG, "RMON_STOP pass=" + pass + " abolish=ok");
            } catch (Throwable err) {
                Log.w(TAG, "RMON_STOP pass=" + pass + " err=" + err);
            }
            if (pass < 2) {
                handler.postDelayed(this, 25000);
            }
        }
    }

    /* ---------------------------------------------------------------------- */
    /* 5. FontMap (Koboweread: mmap bundled 11.3 MB SourceHanSerifCN OTF)     */
    /* ---------------------------------------------------------------------- */
    private static final class FontMap implements Runnable {
        private static final String ASSET = "fonts/SourceHanSerifCN-Medium_FDK_motify_strip.otf";
        private static final String FILE_PATH = "/data/local/tmp/kobo-fonts/SourceHanSerifCN-Medium_FDK_motify_strip.otf";
        private static final long EXPECTED_BYTES = 11373656L;
        private final Application app;

        private FontMap(Application app) { this.app = app; }

        static void start(Application app) {
            Thread t = new Thread(new FontMap(app), "kobo-font-map");
            t.setDaemon(true);
            t.start();
        }

        @SuppressWarnings("unchecked")
        public void run() {
            try {
                File f = new File(FILE_PATH);
                if (!f.isFile() || f.length() != EXPECTED_BYTES) {
                    Log.i(TAG, "FONT_MAP skipped size=" + (f.isFile() ? f.length() : -1));
                    return;
                }
                AssetManager mgr = app.getAssets();
                Field cf = findField(Typeface.class, "sDynamicTypefaceCache");
                Method uidM = findMethod(Typeface.class, "createAssetUid", AssetManager.class, String.class);
                LruCache<String, Typeface> cache = (LruCache<String, Typeface>) cf.get(null);
                if (cache == null) { Log.i(TAG, "FONT_MAP cache_null"); return; }
                Typeface face = Typeface.createFromFile(f);
                if (face == null) { Log.i(TAG, "FONT_MAP create_failed"); return; }
                for (int tick = 0; tick < 900; tick++) {
                    String key = (String) uidM.invoke(null, mgr, ASSET);
                    if (key == null) return;
                    synchronized (cache) {
                        Typeface old = cache.get(key);
                        if (old == null) {
                            cache.put(key, face);
                            Log.i(TAG, "FONT_MAP mapped key=" + key);
                        } else if (old != face) {
                            Log.i(TAG, "FONT_MAP loaded_from_asset key=" + key);
                            return;
                        }
                    }
                    Thread.sleep(2000);
                }
            } catch (Throwable err) {
                Log.w(TAG, "FONT_MAP err=" + err);
            }
        }
    }

    /* ---------------------------------------------------------------------- */
    /* 6. SyncThrottle (Koboweread: 12h throttle on 3 heavy per-open syncs)   */
    /* ---------------------------------------------------------------------- */
    private static final class SyncThrottle implements Runnable, InvocationHandler {
        private static final long WINDOW_MS = 12L * 3600 * 1000;
        private static final long PAGING_MS = 30 * 1000L;
        private static final String[][] TARGETS = {
            { "holder:getBookDetailService", "com.tencent.weread.bookdetailservice.model.BaseBookDetailService", "LoadBookLightRead", "0" },
            { "of:com.tencent.weread.bestmarkcontentservice.model.BestMarkContentService", "com.tencent.weread.bestmarkcontentservice.model.BaseBestMarkContentService", "LoadBestBookMarks", "0" },
            { "holder:getBookReviewListService", "com.tencent.weread.bookreviewlistservice.model.BaseBookReviewListService", "LoadBookChapterReviewList", "0,1,2" },
        };
        private final Application app;
        private final Handler handler;
        private final Map<Object, String[]> targets = new IdentityHashMap<Object, String[]>();
        private final Map<Object, Object> real = new IdentityHashMap<Object, Object>();
        private final Map<String, Long> last = new HashMap<String, Long>();
        private File store;
        private ClassLoader loader;
        private Class<?> obsClass, action1Class;
        private Method emptyMethod, doOnNextMethod;
        private int polls, passed, skipped;

        private SyncThrottle(Application app, Handler h) { this.app = app; this.handler = h; }

        static void start(Application app) {
            if (new File("/data/local/tmp/kobo-syncthrottle-disabled").exists()) {
                Log.i(TAG, "SYNC_THROTTLE disabled");
                return;
            }
            Handler h = new Handler(Looper.getMainLooper());
            h.postDelayed(new SyncThrottle(app, h), 500);
        }

        public void run() {
            try {
                if (++polls > 600) return;
                Class<?> atc = Class.forName("android.app.ActivityThread");
                Object at = atc.getMethod("currentActivityThread").invoke(null);
                if (at == null) { handler.postDelayed(this, 100); return; }
                Map<?, ?> acts = (Map<?, ?>) findField(at.getClass(), "mActivities").get(at);
                if (acts == null || acts.isEmpty()) { handler.postDelayed(this, 150); return; }
                install(app.getClassLoader(), new File(app.getFilesDir(), "kobo-sync-throttle"));
            } catch (Throwable err) {
                Log.w(TAG, "SYNC_THROTTLE err=" + err);
            }
        }

        private void install(ClassLoader cl, File file) throws Exception {
            loader = cl;
            store = file;
            load();
            obsClass = Class.forName("rx.Observable", true, cl);
            emptyMethod = obsClass.getMethod("empty");
            try {
                action1Class = Class.forName("rx.functions.Action1", false, cl);
                doOnNextMethod = obsClass.getMethod("doOnNext", action1Class);
            } catch (Exception | LinkageError err) {
                action1Class = null;
                doOnNextMethod = null;
                Log.w(TAG, "SYNC_THROTTLE doOnNext unavailable err=" + err);
            }
            Object holder = Class.forName("com.tencent.weread.serviceholder.ServiceHolder", true, cl).getField("INSTANCE").get(null);
            Object companion = Class.forName("com.tencent.weread.network.WRKotlinService", true, cl).getField("Companion").get(null);
            int wrapped = 0;
            for (String[] row : TARGETS) {
                try {
                    Object service;
                    if (row[0].startsWith("holder:")) {
                        Object fn = holder.getClass().getMethod(row[0].substring(7)).invoke(holder);
                        service = fn.getClass().getMethod("invoke").invoke(fn);
                    } else {
                        service = companion.getClass().getMethod("of", Class.class)
                                .invoke(companion, Class.forName(row[0].substring(3), true, cl));
                    }
                    Class<?> iface = Class.forName(row[1], true, cl);
                    Field d = findField(service.getClass(), "$$delegate_0");
                    Object old = d.get(service);
                    if (old == null || !iface.isInterface() || !iface.isInstance(old)) continue;
                    if (Proxy.isProxyClass(old.getClass()) && Proxy.getInvocationHandler(old) == this) continue;
                    Object proxy = Proxy.newProxyInstance(cl, new Class<?>[] { iface }, this);
                    synchronized (this) { targets.put(proxy, row); real.put(proxy, old); }
                    d.set(service, proxy);
                    if (d.get(service) == proxy) wrapped++;
                } catch (Throwable err) {
                    Log.w(TAG, "SYNC_THROTTLE skip=" + row[2] + " err=" + err);
                }
            }
            Log.i(TAG, "SYNC_THROTTLE ready wrapped=" + wrapped + " known=" + last.size());
        }

        public Object invoke(Object proxy, Method method, Object[] args) throws Throwable {
            if (method.getDeclaringClass() == Object.class) {
                String n = method.getName();
                if ("equals".equals(n)) return proxy == args[0];
                if ("hashCode".equals(n)) return System.identityHashCode(proxy);
                if ("toString".equals(n)) return "SyncThrottle@" + Integer.toHexString(System.identityHashCode(proxy));
            }
            String[] row;
            Object target;
            synchronized (this) { row = targets.get(proxy); target = real.get(proxy); }
            if (target == null) throw new IllegalStateException("SyncThrottle: unknown proxy");
            try {
                if (row == null || !method.getName().equals(row[2]) || args == null) {
                    return method.invoke(target, args);
                }
                StringBuilder key = new StringBuilder(row[2]);
                for (String idx : row[3].split(",")) {
                    int k = Integer.parseInt(idx);
                    key.append('/').append(k < args.length ? args[k] : "?");
                }
                final String k = key.toString();
                long now = System.currentTimeMillis();
                boolean pass;
                synchronized (this) {
                    Long t = last.get(k);
                    pass = t == null || now - t >= WINDOW_MS || now < t || now - t < PAGING_MS;
                    if (pass) passed++;
                    else skipped++;
                    Log.i(TAG, "SYNC_THROTTLE " + (pass ? "pass " : "skip ") + k + " passed=" + passed + " skipped=" + skipped);
                }
                if (!pass) return emptyMethod.invoke(null);
                Object res = method.invoke(target, args);
                if (res != null && obsClass != null && obsClass.isInstance(res)
                        && doOnNextMethod != null && action1Class != null) {
                    try {
                        Object action = Proxy.newProxyInstance(loader, new Class<?>[] { action1Class },
                                new InvocationHandler() {
                                    public Object invoke(Object actionProxy, Method actionMethod, Object[] actionArgs) {
                                        String name = actionMethod.getName();
                                        if (actionMethod.getDeclaringClass() == Object.class) {
                                            if ("equals".equals(name)) return actionProxy == actionArgs[0];
                                            if ("hashCode".equals(name)) return System.identityHashCode(actionProxy);
                                            if ("toString".equals(name)) {
                                                return "SyncThrottle.Action1@" + Integer.toHexString(System.identityHashCode(actionProxy));
                                            }
                                        }
                                        if ("call".equals(name)) recordSuccess(k);
                                        return null;
                                    }
                                });
                        res = doOnNextMethod.invoke(res, action);
                    } catch (Exception | LinkageError err) {
                        Log.w(TAG, "SYNC_THROTTLE doOnNext err=" + err);
                    }
                } else {
                    recordSuccess(k);
                }
                return res;
            } catch (InvocationTargetException e) {
                throw e.getCause();
            }
        }

        private void recordSuccess(String k) {
            long doneAt = System.currentTimeMillis();
            synchronized (this) {
                Long prev = last.get(k);
                if (prev == null || doneAt - prev >= PAGING_MS || doneAt < prev) {
                    last.put(k, doneAt);
                    save(doneAt);
                }
            }
        }

        private void load() {
            try {
                if (!store.exists()) return;
                byte[] b = new byte[(int) Math.min(store.length(), 1 << 20)];
                FileInputStream in = new FileInputStream(store);
                try {
                    int n = 0, r;
                    while (n < b.length && (r = in.read(b, n, b.length - n)) > 0) n += r;
                } finally { in.close(); }
                long now = System.currentTimeMillis();
                for (String line : new String(b, "UTF-8").split("\n")) {
                    int tab = line.indexOf('\t');
                    if (tab > 0) {
                        try {
                            String k = line.substring(tab + 1);
                            long ts = Long.parseLong(line.substring(0, tab));
                            if (now - ts >= WINDOW_MS || now < ts) continue;
                            if (k.startsWith("LoadBookChapterReviewList/")) {
                                int s1 = k.indexOf('/', 26);
                                int s2 = s1 > 0 ? k.indexOf('/', s1 + 1) : -1;
                                if (s2 <= 0 || s2 + 1 >= k.length()) continue;
                            }
                            last.put(k, ts);
                        } catch (NumberFormatException ignored) {}
                    }
                }
            } catch (Throwable ignored) {}
        }

        private void save(long now) {
            try {
                StringBuilder s = new StringBuilder();
                for (Iterator<Map.Entry<String, Long>> it = last.entrySet().iterator(); it.hasNext();) {
                    Map.Entry<String, Long> e = it.next();
                    if (now - e.getValue() >= WINDOW_MS || now < e.getValue()) { it.remove(); continue; }
                    s.append(e.getValue()).append('\t').append(e.getKey()).append('\n');
                }
                File tmp = new File(store.getPath() + ".tmp");
                FileOutputStream out = new FileOutputStream(tmp);
                try { out.write(s.toString().getBytes("UTF-8")); } finally { out.close(); }
                tmp.renameTo(store);
            } catch (Throwable ignored) {}
        }
    }

    /* ---------------------------------------------------------------------- */
    /* 7. MarkUsersCache (Koboweread: 4000-entry LRU for best-mark user DB)   */
    /* ---------------------------------------------------------------------- */
    private static final class MarkUsersCache implements Runnable, InvocationHandler {
        private static final int MAX = 4000;
        private final Application app;
        private final Handler handler;
        private Field field;
        private Object original;
        private volatile boolean off;
        private int polls;
        private long calls, hits, misses;
        private final LinkedHashMap<Object, Object> cache = new LinkedHashMap<Object, Object>(256, 0.75f, true) {
            protected boolean removeEldestEntry(Map.Entry<Object, Object> e) { return size() > MAX; }
        };
        private final Runnable reporter = new Runnable() {
            public void run() {
                long c, h, m; int sz;
                synchronized (cache) { c = calls; h = hits; m = misses; sz = cache.size(); }
                Log.i(TAG, "MARK_USERS calls=" + c + " hits=" + h + " misses=" + m + " size=" + sz);
            }
        };

        private MarkUsersCache(Application app, Handler h) { this.app = app; this.handler = h; }

        static void start(Application app) {
            Handler h = new Handler(Looper.getMainLooper());
            h.postDelayed(new MarkUsersCache(app, h), 600);
        }

        public void run() {
            try {
                if (++polls > 600) return;
                Class<?> atc = Class.forName("android.app.ActivityThread");
                Object at = atc.getMethod("currentActivityThread").invoke(null);
                if (at == null) { handler.postDelayed(this, 100); return; }
                Map<?, ?> acts = (Map<?, ?>) findField(at.getClass(), "mActivities").get(at);
                if (acts == null || acts.isEmpty()) { handler.postDelayed(this, 150); return; }
                ClassLoader cl = app.getClassLoader();
                Class<?> svc = Class.forName("com.tencent.weread.bestmarkcontentservice.model.BestMarkContentService", true, cl);
                Field f = findField(svc, "getUserById");
                Class<?> iface = f.getType();
                Object old = f.get(null);
                if (!iface.isInterface() || old == null || !iface.isInstance(old)) return;
                original = old;
                field = f;
                Object proxy = Proxy.newProxyInstance(cl, new Class<?>[] { iface }, this);
                f.set(null, proxy);
                Log.i(TAG, "MARK_USERS ready max=" + MAX);
            } catch (Throwable err) {
                Log.w(TAG, "MARK_USERS err=" + err);
            }
        }

        public Object invoke(Object p, Method method, Object[] args) throws Throwable {
            if (method.getDeclaringClass() == Object.class) {
                String n = method.getName();
                if ("equals".equals(n)) return p == args[0];
                if ("hashCode".equals(n)) return System.identityHashCode(p);
                if ("toString".equals(n)) return "MarkUsersCache@" + Integer.toHexString(System.identityHashCode(p));
            }
            if (off || args == null || args.length != 1 || !"invoke".equals(method.getName()) || args[0] == null) {
                return call(method, args);
            }
            Object key = args[0], user;
            synchronized (cache) { user = cache.get(key); calls++; if (user != null) hits++; }
            if (user == null) {
                user = call(method, args);
                synchronized (cache) { misses++; if (user != null) cache.put(key, user); }
            }
            handler.removeCallbacks(reporter);
            handler.postDelayed(reporter, 10000);
            return user;
        }

        private Object call(Method method, Object[] args) throws Throwable {
            try { return method.invoke(original, args); }
            catch (InvocationTargetException e) { throw e.getCause(); }
        }
    }

    /* ---------------------------------------------------------------------- */
    /* 8. ChapterPrefetch (Koboweread: adjacent +-3 & charging whole-book)    */
    /* ---------------------------------------------------------------------- */
    private static final class ChapterPrefetch implements Runnable {
        private static final String BOOK_FRAGMENT = "com.tencent.weread.book.fragment.BookFragment";
        private static final long TICK_MS = 10000, FAST_TICK_MS = 1000;
        private static final long SETTLE_MS = 30000, PENDING_MS = 120000, STAY_MS = 45000, PAGE_QUIET_MS = 25000, BOOK_IDLE_MS = 120000;
        private static final int RANGE = 1;
        private static final int MIN_AVAIL_KB = 130 * 1024;
        private static final String[] POWER_PATHS = {
            "/sys/class/power_supply/mc13892_bat/status",
            "/sys/class/power_supply/battery/status",
            "/sys/class/power_supply/ricoh619-battery/status"
        };

        private final Application app;
        private final Handler handler;
        private Class<?> bookFragmentClass;
        private Method pageContainer, firstCharPos, charChapter, charPosition;
        private Method checkTypeSetting, canReTypeSetting, visibleRealChapter, needTypeSetting, chapters, chapterUid;
        private Field cursorField, preloadSetField, retypingField;
        private WeakReference<Object> fragment;
        private long fragmentSince, pendingSince, movedAt, pageAt;
        private final Set<Integer> tried = new HashSet<Integer>();
        private final Set<Integer> prepared = new HashSet<Integer>();
        private int pendingUid, lastAt, startedCnt, doneCnt, bookDone, polls;
        private String lastPage;
        private boolean pendingBook, bookActive, bookComplete, failed;

        private ChapterPrefetch(Application app, Handler h) { this.app = app; this.handler = h; }

        static void start(Application app) {
            Handler h = new Handler(Looper.getMainLooper());
            h.postDelayed(new ChapterPrefetch(app, h), TICK_MS);
        }

        private void clearReader() {
            fragment = null;
            bookActive = false;
            bookComplete = false;
            pendingUid = 0;
            bookDone = 0;
            lastAt = 0;
            lastPage = null;
            tried.clear();
            prepared.clear();
        }

        public void run() {
            if (failed) return;
            try { tick(); }
            catch (Throwable err) {
                clearReader();
                failed = true;
                Log.w(TAG, "CHAPTER_PREFETCH err=" + err);
                return;
            }
            handler.postDelayed(this, pendingUid != 0 || bookActive ? FAST_TICK_MS : TICK_MS);
        }

        @SuppressWarnings("unchecked")
        private void tick() throws Exception {
            Class<?> atc = Class.forName("android.app.ActivityThread");
            Object at = atc.getMethod("currentActivityThread").invoke(null);
            if (at == null) { clearReader(); return; }
            if (bookFragmentClass == null) {
                if (++polls > 360) return;
                ClassLoader cl = app.getClassLoader();
                Class<?> bf = Class.forName(BOOK_FRAGMENT, false, cl);
                checkTypeSetting = findMethod(bf, "checkTypeSetting", int.class);
                canReTypeSetting = findMethod(bf, "isChapterCanReTypeSetting", int.class);
                visibleRealChapter = findMethod(bf, "getVisibleRealChapter");
                cursorField = findField(bf, "mReaderCursor");
                preloadSetField = findField(bf, "preloadTypeSettingChapterSet");
                retypingField = findField(bf, "currentRetypeSetting");
                Class<?> cursor = Class.forName("com.tencent.weread.reader.cursor.WRReaderCursor", false, cl);
                needTypeSetting = cursor.getMethod("isChapterNeedTypeSetting", int.class);
                chapters = cursor.getMethod("chapters");
                chapterUid = Class.forName("com.tencent.weread.storage.ChapterIndexInterface", false, cl).getMethod("getId");
                pageContainer = findMethod(bf, "getPageContainer");
                firstCharPos = findMethod(bf, "getFirstVisibleCharPos");
                Class<?> cp = Class.forName("com.tencent.weread.reader.container.pagecontainer.CharPosition", false, cl);
                charChapter = cp.getMethod("getChapterUid");
                charPosition = cp.getMethod("getPosition");
                bookFragmentClass = bf;
                Log.i(TAG, "CHAPTER_PREFETCH ready range=" + RANGE + " power=" + power());
            }
            Object f = findBookFragment(at);
            Object cursor = f == null ? null : cursorField.get(f);
            if (cursor == null) { clearReader(); return; }
            long now = System.currentTimeMillis();
            if (fragment == null || f != fragment.get()) {
                clearReader();
                fragment = new WeakReference<Object>(f);
                fragmentSince = movedAt = pageAt = now;
            }
            Object where = pageContainer.invoke(f) == null ? null : firstCharPos.invoke(f);
            if (where != null) {
                String pg = charChapter.invoke(where) + ":" + charPosition.invoke(where);
                if (!pg.equals(lastPage)) {
                    if (lastPage != null && bookActive) bookActive = false;
                    lastPage = pg;
                    pageAt = now;
                }
            }
            if (bookActive && !charging()) bookActive = false;
            if (now - fragmentSince < SETTLE_MS) return;
            if (pendingUid != 0) {
                boolean need = (Boolean) needTypeSetting.invoke(cursor, pendingUid);
                long age = now - pendingSince;
                if (need && age < PENDING_MS) return;
                if (!need) {
                    doneCnt++;
                    prepared.add(pendingUid);
                    if (pendingBook) bookDone++;
                }
                Log.i(TAG, "CHAPTER_PREFETCH " + (need ? "timeout" : "done") + " uid=" + pendingUid + " ms=" + age + " mode=" + (pendingBook ? "book" : "near"));
                pendingUid = 0;
            }
            if ((Boolean) retypingField.get(f)) return;
            int[] visible = (int[]) visibleRealChapter.invoke(f);
            if (visible == null || visible.length == 0) return;
            if (visible[0] != lastAt) { lastAt = visible[0]; movedAt = now; }
            if (now - movedAt < STAY_MS) return;
            /* Never launch heavy EPUB unzip/typesetting while the user is actively turning pages or low on RAM. */
            if (now - pageAt < PAGE_QUIET_MS) return;
            int availKb = readMemAvailableKb();
            if (availKb > 0 && availKb < MIN_AVAIL_KB) return;
            List<?> list = (List<?>) chapters.invoke(cursor);
            if (list == null || list.isEmpty()) return;
            List<Integer> uids = new ArrayList<Integer>(list.size());
            for (Object c : list) uids.add((Integer) chapterUid.invoke(c));
            int at0 = uids.indexOf(visible[0]);
            if (at0 < 0) return;
            Collection<Integer> preload = (Collection<Integer>) preloadSetField.get(f);
            if (startNearest(f, cursor, uids, at0, 1, RANGE, preload, false, true)) return;
            if (bookComplete || now - pageAt < BOOK_IDLE_MS || now - movedAt < BOOK_IDLE_MS || !charging()) return;
            if (!bookActive) {
                bookActive = true;
                Log.i(TAG, "BOOK_PREFETCH start chapters=" + uids.size() + " current=" + visible[0]);
            }
            if (startNearest(f, cursor, uids, at0, RANGE + 1, uids.size(), preload, true, false)) return;
            bookActive = false;
            bookComplete = true;
            Log.i(TAG, "BOOK_PREFETCH complete book_done=" + bookDone + " prepared=" + prepared.size());
        }

        private boolean startNearest(Object f, Object cursor, List<Integer> uids, int at0, int from, int to,
                                     Collection<Integer> preload, boolean book, boolean forwardOnly) throws Exception {
            for (int d = from; d <= to; d++) {
                for (int sign = 1; sign >= (forwardOnly ? 1 : -1); sign -= 2) {
                    int i = at0 + sign * d;
                    if (i < 0 || i >= uids.size()) continue;
                    int uid = uids.get(i);
                    if (tried.contains(uid)) continue;
                    tried.add(uid);
                    if (!(Boolean) canReTypeSetting.invoke(f, uid)) continue;
                    if (!(Boolean) needTypeSetting.invoke(cursor, uid)) continue;
                    if (preload != null) preload.add(uid);
                    pendingUid = uid;
                    pendingSince = System.currentTimeMillis();
                    pendingBook = book;
                    startedCnt++;
                    checkTypeSetting.invoke(f, uid);
                    return true;
                }
            }
            return false;
        }

        private static String power() {
            for (String p : POWER_PATHS) {
                BufferedReader in = null;
                try {
                    File f = new File(p);
                    if (!f.canRead()) continue;
                    in = new BufferedReader(new FileReader(f));
                    String l = in.readLine();
                    if (l != null && l.trim().length() > 0) return l.trim();
                } catch (Throwable ignored) {
                } finally {
                    try { if (in != null) in.close(); } catch (Throwable ignored) {}
                }
            }
            return "none";
        }

        private static boolean charging() {
            return "Charging".equals(power());
        }

        private Object findBookFragment(Object at) throws Exception {
            Map<?, ?> acts = (Map<?, ?>) findField(at.getClass(), "mActivities").get(at);
            if (acts == null) return null;
            for (Object record : acts.values()) {
                Object activity = findField(record.getClass(), "activity").get(record);
                if (!(activity instanceof Activity)) continue;
                Activity owner = (Activity) activity;
                if (owner.isFinishing() || owner.isDestroyed()) continue;
                Method fm;
                try { fm = activity.getClass().getMethod("getSupportFragmentManager"); }
                catch (NoSuchMethodException none) { continue; }
                Object found = search(fm.invoke(activity), 0);
                if (found != null) return found;
            }
            return null;
        }

        private Object search(Object manager, int depth) throws Exception {
            if (manager == null || depth > 4) return null;
            List<?> list = (List<?>) manager.getClass().getMethod("getFragments").invoke(manager);
            if (list == null) return null;
            for (Object fr : list) {
                if (fr == null) continue;
                if (bookFragmentClass.isInstance(fr)) {
                    if ((Boolean) fr.getClass().getMethod("isResumed").invoke(fr)) return fr;
                    continue;
                }
                Object child;
                try { child = fr.getClass().getMethod("getChildFragmentManager").invoke(fr); }
                catch (Throwable ignored) { continue; }
                Object found = search(child, depth + 1);
                if (found != null) return found;
            }
            return null;
        }
    }

    /* ---------------------------------------------------------------------- */
    /* 9. MemoryTrim                                                          */
    /* ---------------------------------------------------------------------- */
    private static final class MemoryTrim implements Runnable, Application.ActivityLifecycleCallbacks {
        private static final long PERIOD_MS = 30000;
        private static final long HEAP_EVERY_MS = 120000;
        private static final long APP_EVERY_MS = 300000;
        private static final int HEAP_BELOW_KB = 125 * 1024;
        private static final int HEAP_EMERGENCY_KB = 60 * 1024;
        private static final int APP_BELOW_KB = 75 * 1024;
        private static final int MAIN_RSS_HIGH_KB = 195 * 1024;
        private static final int MAIN_RSS_AVAIL_MAX_KB = 175 * 1024;
        /* :seg is a ~4 MB process whose IK dictionary and chapter buffers spike transiently.
           Do not churn GC while it is healthy: only trim under real pressure, or reclaim
           post-spike RSS after a quiet window (SegDictRelease.isBusy() keeps the dictionary safe). */
        private static final int SEG_HEAP_BELOW_KB = 90 * 1024;
        private static final int SEG_RSS_HIGH_KB = 85 * 1024;
        private static final int BOOK_CLOSE_RSS_KB = 155 * 1024;
        private static final long BOOK_CLOSE_DELAY_MS = 5000;
        private static final long BOOK_CLOSE_QUIET_MS = 3000;
        private static final long TOUCH_QUIET_MS = 15000;
        /* Reading under real pressure: a page turn finishes in ~700-900 ms, so a
           1200 ms quiet window is enough to avoid fighting the render while still
           reclaiming between page turns. HEAP_EVERY_MS still caps this at 1/120 s. */
        private static final int ACTIVE_TRIM_AVAIL_KB = 110 * 1024;
        private static final int ACTIVE_TRIM_RSS_KB = 180 * 1024;
        private static final long ACTIVE_TOUCH_QUIET_MS = 1200;
        /* Returning from a book review/highlight: trim only after the reader has
           finished its exit draw, and at most once per 45 s. Normal reading sits
           around 182 MB RSS, so the 205 MB trigger leaves it alone while >200 MB
           is available instead of flushing Glide's memory cache every 45 s. */
        private static final int REVIEW_RETURN_RSS_KB = 205 * 1024;
        private static final int REVIEW_RETURN_AVAIL_KB = 140 * 1024;
        private static final long REVIEW_TRIM_DELAY_MS = 1500;
        private static final long REVIEW_TRIM_EVERY_MS = 45000;
        private static final long REVIEW_QUIET_MS = 1200;
        private static final int TRIM_MEMORY_RUNNING_CRITICAL = 15;

        private final Application app;
        private final boolean mainProc;
        private final Handler main;
        /* Written on the main thread, read by the delayed review-trim worker. */
        private volatile int openReaders;
        /* Main-thread only: true when the landing/review/highlight activity is on
           top of an already-open reader (not when a book was opened from the shelf). */
        private boolean landingOverReader;
        private volatile int readerGeneration;
        private Runnable bookClose;
        private Runnable reviewTrim;
        private long lastHeap, lastApp, lastReviewTrim;
        private int failures;

        private MemoryTrim(Application app, boolean mainProc) {
            this.app = app;
            this.mainProc = mainProc;
            main = mainProc ? new Handler(Looper.getMainLooper()) : null;
        }

        static void start(Application app, boolean mainProc) {
            MemoryTrim trim = new MemoryTrim(app, mainProc);
            if (mainProc) app.registerActivityLifecycleCallbacks(trim);
            Thread t = new Thread(trim, "kobo-mem-trim");
            t.setDaemon(true);
            t.setPriority(Thread.MIN_PRIORITY);
            t.start();
        }

        private static boolean isReader(Activity a) {
            return "com.tencent.weread.ReaderFragmentActivity".equals(a.getClass().getName());
        }

        private static boolean isLanding(Activity a) {
            return "com.tencent.weread.WeReadFragmentActivity".equals(a.getClass().getName());
        }

        private void cancelBookClose() {
            readerGeneration++;
            if (bookClose != null) {
                main.removeCallbacks(bookClose);
                bookClose = null;
            }
            if (reviewTrim != null) {
                main.removeCallbacks(reviewTrim);
                reviewTrim = null;
            }
        }

        @Override public void onActivityCreated(Activity a, Bundle b) {
            if (!isReader(a)) return;
            openReaders++;
            landingOverReader = false;
            cancelBookClose();
        }

        @Override public void onActivityDestroyed(Activity a) {
            if (!isReader(a)) return;
            if (openReaders > 0) openReaders--;
            if (openReaders == 0) landingOverReader = false;
            cancelBookClose();
            if (openReaders > 0 || readSelfRssKb() <= BOOK_CLOSE_RSS_KB) return;
            final int generation = readerGeneration;
            bookClose = new Runnable() {
                @Override public void run() {
                    bookClose = null;
                    Thread t = new Thread(new Runnable() {
                        @Override public void run() {
                            try {
                                trimHeap(readMemAvailableKb(), generation, false);
                            } catch (Throwable err) {
                                Log.w(TAG, "MEM_TRIM book_close err=" + err);
                            }
                        }
                    }, "kobo-book-close-trim");
                    t.setDaemon(true);
                    t.setPriority(Thread.MIN_PRIORITY);
                    t.start();
                }
            };
            main.postDelayed(bookClose, BOOK_CLOSE_DELAY_MS);
        }

        @Override public void onActivityStarted(Activity a) {}
        @Override public void onActivityResumed(Activity a) {
            if (!mainProc || !isLanding(a)) return;
            /* Back in the review/highlight list before the delayed trim fires:
               a stale review trim would only fight the list's own image loading. */
            if (reviewTrim != null) {
                main.removeCallbacks(reviewTrim);
                reviewTrim = null;
            }
            /* Only a landing opened on top of an already-open reader can be a
               review/highlight return; a book opened from the shelf resumes the
               landing while openReaders is still 0. */
            landingOverReader = openReaders > 0;
        }
        @Override public void onActivityPaused(Activity a) {}
        @Override public void onActivityStopped(Activity a) {
            if (!mainProc || !isLanding(a) || !landingOverReader || openReaders <= 0) return;
            landingOverReader = false;
            long now = SystemClock.uptimeMillis();
            if (now - lastReviewTrim < REVIEW_TRIM_EVERY_MS) return;
            if (reviewTrim != null) return;
            /* Snapshot the reader generation before scheduling: a book reopened
               inside the 1.5 s delay must abort the stale review trim. */
            final int gen = readerGeneration;
            reviewTrim = new Runnable() {
                @Override public void run() {
                    reviewTrim = null;
                    /* /proc/meminfo and /proc/self/status are expensive on the
                       single Cortex-A9: read them on this daemon worker, never on
                       the UI thread that is still finishing the review exit draw. */
                    Thread t = new Thread(new Runnable() {
                        @Override public void run() {
                            try {
                                if (openReaders <= 0 || readerGeneration != gen
                                        || recentlyTouched(REVIEW_QUIET_MS)) return;
                                int rss = readSelfRssKb();
                                final int avail = readMemAvailableKb();
                                if (!(rss > REVIEW_RETURN_RSS_KB
                                        || (avail > 0 && avail < REVIEW_RETURN_AVAIL_KB))) return;
                                /* One main-thread hop does the final state re-check,
                                   releases Glide bitmaps synchronously, and only then
                                   starts the GC/trim daemon: trimHeapReview can never
                                   run before the bitmaps it would compact are freed. */
                                main.post(new Runnable() {
                                    @Override public void run() {
                                        if (openReaders <= 0 || readerGeneration != gen
                                                || recentlyTouched(REVIEW_QUIET_MS)) return;
                                        lastReviewTrim = SystemClock.uptimeMillis();
                                        tryClearGlideMemory(app);
                                        Thread gc = new Thread(new Runnable() {
                                            @Override public void run() {
                                                try {
                                                    trimHeapReview(avail);
                                                } catch (Throwable err) {
                                                    Log.w(TAG, "MEM_TRIM review_return err=" + err);
                                                }
                                            }
                                        }, "kobo-review-trim-gc");
                                        gc.setDaemon(true);
                                        gc.setPriority(Thread.MIN_PRIORITY);
                                        gc.start();
                                    }
                                });
                            } catch (Throwable err) {
                                Log.w(TAG, "MEM_TRIM review_return err=" + err);
                            }
                        }
                    }, "kobo-review-trim");
                    t.setDaemon(true);
                    t.setPriority(Thread.MIN_PRIORITY);
                    t.start();
                }
            };
            main.postDelayed(reviewTrim, REVIEW_TRIM_DELAY_MS);
        }
        @Override public void onActivitySaveInstanceState(Activity a, Bundle b) {}

        private synchronized void trimHeap(int avail, Integer bookGeneration, boolean activePressure)
                throws Exception {
            long now = SystemClock.uptimeMillis();
            if (now - lastHeap < HEAP_EVERY_MS) return;
            boolean afterBook = bookGeneration != null;
            boolean emergency = avail > 0 && avail < HEAP_EMERGENCY_KB;
            if (afterBook) {
                if (bookGeneration != readerGeneration || recentlyTouched(BOOK_CLOSE_QUIET_MS)) return;
            } else if (!emergency && recentlyTouched(activePressure
                    ? ACTIVE_TOUCH_QUIET_MS : TOUCH_QUIET_MS)) {
                return;
            }
            lastHeap = now;
            int before = readSelfRssKb();
            Class<?> vm = Class.forName("dalvik.system.VMRuntime");
            Object rt = vm.getMethod("getRuntime").invoke(null);
            try {
                /* Give GC CPU time on the single-core Cortex-A9. */
                Process.setThreadPriority(0);
                vm.getMethod("concurrentGC").invoke(rt);
                vm.getMethod("trimHeap").invoke(rt);
            } finally {
                try { Process.setThreadPriority(12); } catch (Throwable ignored) {}
            }
            Log.i(TAG, "MEM_TRIM " + (afterBook ? "book_close" : "heap") + " proc=" + (mainProc ? "main" : "seg")
                    + " avail_kb=" + avail + " rss_kb=" + before + "->" + readSelfRssKb());
        }

        /* Review/highlight return path: same CMS trim body as trimHeap(), but on
           its own 45 s cadence and without the page-turn quiet gate (the delayed
           main-thread runnable already checked REVIEW_QUIET_MS). */
        private synchronized void trimHeapReview(int avail) throws Exception {
            long now = SystemClock.uptimeMillis();
            if (now - lastHeap < 20000L) return;
            int before = readSelfRssKb();
            Class<?> vm = Class.forName("dalvik.system.VMRuntime");
            Object rt = vm.getMethod("getRuntime").invoke(null);
            try {
                Process.setThreadPriority(0);
                vm.getMethod("concurrentGC").invoke(rt);
                vm.getMethod("trimHeap").invoke(rt);
            } finally {
                try { Process.setThreadPriority(12); } catch (Throwable ignored) {}
            }
            lastHeap = SystemClock.uptimeMillis();
            Log.i(TAG, "MEM_TRIM review_return proc=main avail_kb=" + avail
                    + " rss_kb=" + before + "->" + readSelfRssKb());
        }

        /* Glide keeps decoded review/highlight bitmaps in a process-wide memory
           cache; clearMemory() must run on the main thread, and any missing
           Glide version is a no-op. */
        private static void tryClearGlideMemory(Application app) {
            try {
                Class<?> glide = Class.forName("com.bumptech.glide.Glide", false, app.getClassLoader());
                Field f = glide.getDeclaredField("glide");
                f.setAccessible(true);
                Object manager = f.get(null);
                if (manager == null) return;
                glide.getMethod("clearMemory").invoke(manager);
            } catch (Throwable ignored) {}
        }

        private static void pruneWeReadLogs(Application app) {
            File dir = new File(app.getFilesDir(), "log");
            try {
                if (!OsConstants.S_ISDIR(Os.lstat(dir.getPath()).st_mode)) return;
            } catch (Throwable ignored) {
                return;
            }
            File[] children = dir.listFiles();
            if (children == null) return;
            final long maxLog = 8L * 1024 * 1024;
            int deleted = 0, truncated = 0;
            for (File child : children) {
                try {
                    if (!OsConstants.S_ISREG(Os.lstat(child.getPath()).st_mode)) continue;
                    String name = child.getName();
                    if (name.endsWith("_upload_oss")) {
                        if (child.delete()) deleted++;
                        continue;
                    }
                    if (!("wr.log".equals(name) || "wr.log.perf".equals(name)
                            || "wr.log.moai".equals(name) || "wr.log.timeline".equals(name))) continue;
                    if (child.length() <= maxLog) continue;
                    try {
                        FileDescriptor fd = Os.open(child.getPath(),
                                OsConstants.O_WRONLY | OsConstants.O_NOFOLLOW, 0);
                        try {
                            Os.ftruncate(fd, 0L);
                            truncated++;
                        } finally {
                            try { Os.close(fd); } catch (Throwable ignored) {}
                        }
                    } catch (Throwable ignored) {}
                } catch (Throwable ignored) {}
            }
            if (truncated > 0 || deleted > 0) {
                Log.i(TAG, "LOG_PRUNE truncated=" + truncated + " deleted=" + deleted);
            }
        }

        private static void pruneBusReport(Application app) {
            File backup = new File(app.getFilesDir(), "BusReport/backup");
            if (!backup.isDirectory()) return;
            int deleted = pruneBackupFiles(backup);
            if (deleted > 0) Log.i(TAG, "BUS_PRUNE deleted=" + deleted);
        }

        private static int pruneBackupFiles(File path) {
            int mode;
            try {
                mode = Os.lstat(path.getPath()).st_mode;
            } catch (ErrnoException ignored) {
                return 0;
            }
            if (OsConstants.S_ISREG(mode)) return path.delete() ? 1 : 0;
            if (!OsConstants.S_ISDIR(mode)) return 0;
            File[] children = path.listFiles();
            if (children == null) return 0;
            int deleted = 0;
            for (File child : children) deleted += pruneBackupFiles(child);
            return deleted;
        }

        public void run() {
            try { Thread.sleep(PERIOD_MS); } catch (InterruptedException stop) { return; }
            Log.i(TAG, "MEM_TRIM ready proc=" + (mainProc ? "main" : "seg"));
            long nextPrune = 0;
            while (failures < 3) {
                try {
                    long now = SystemClock.uptimeMillis();
                    if (mainProc && now >= nextPrune && !recentlyTouched(TOUCH_QUIET_MS)) {
                        nextPrune = now + APP_EVERY_MS;
                        pruneBusReport(app);
                        pruneWeReadLogs(app);
                    }
                    Thread.sleep(PERIOD_MS);
                    int avail = readMemAvailableKb();
                    int rss = readSelfRssKb();
                    now = SystemClock.uptimeMillis();
                    boolean emergency = avail > 0 && avail < HEAP_EMERGENCY_KB;
                    boolean activePressure = mainProc && avail > 0
                            && avail < ACTIVE_TRIM_AVAIL_KB && rss > ACTIVE_TRIM_RSS_KB;
                    boolean over;
                    if (mainProc) {
                        over = (avail > 0 && avail < HEAP_BELOW_KB) || (avail > 0
                                && avail < MAIN_RSS_AVAIL_MAX_KB && rss > MAIN_RSS_HIGH_KB);
                    } else {
                        over = (avail > 0 && avail < SEG_HEAP_BELOW_KB) ||
                               (rss > SEG_RSS_HIGH_KB && !recentlyTouched(10000));
                    }
                    if (over && (mainProc || emergency || !SegDictRelease.isBusy())) {
                        trimHeap(avail, null, activePressure);
                    }
                    if (mainProc && avail > 0 && avail < APP_BELOW_KB && now - lastApp >= APP_EVERY_MS
                            && (emergency || !recentlyTouched(TOUCH_QUIET_MS))) {
                        lastApp = now;
                        final Class<?> atc = Class.forName("android.app.ActivityThread");
                        final Object at = atc.getMethod("currentActivityThread").invoke(null);
                        if (at != null) {
                            final Method handle = findMethod(atc, "handleTrimMemory", int.class);
                            final int a = avail;
                            main.post(new Runnable() {
                                public void run() {
                                    try {
                                        int before = readSelfRssKb();
                                        handle.invoke(at, TRIM_MEMORY_RUNNING_CRITICAL);
                                        Log.i(TAG, "MEM_TRIM app level=15 avail_kb=" + a
                                                + " rss_kb=" + before + "->" + readSelfRssKb());
                                    } catch (Throwable err) {
                                        Log.w(TAG, "MEM_TRIM app err=" + err);
                                    }
                                }
                            });
                        }
                    }
                } catch (InterruptedException stop) {
                    return;
                } catch (Throwable err) {
                    failures++;
                    Log.w(TAG, "MEM_TRIM err=" + err);
                }
            }
        }
    }
    /* ---------------------------------------------------------------------- */
    /* 10. ComposeChainFix                                                    */
    /* ---------------------------------------------------------------------- */
    private static final class ComposeChainFix implements Runnable, Application.ActivityLifecycleCallbacks,
            ViewTreeObserver.OnGlobalLayoutListener, ViewTreeObserver.OnDrawListener {
        private static final long SCAN_MS = 300, QUIET_MS = 4000;
        private static final long HASH_SEED = 0xcbf29ce484222325L;
        private static final long HASH_PRIME = 0x100000001b3L;

        private final Application app;
        private final ClassLoader loader;
        private final Handler main = new Handler(Looper.getMainLooper());
        private final Class<?> composeView, wrapped, composition, recomposer, callback, state, pair;
        private final Class<?> scopeBase, chain, ref, style;
        private final Field viewWrapped, wrappedComposition, parent, table, stateLock, compositions, slots;
        private final Field callbackState, constraintSet, scope, tasks, chainId, chainRefs, chainStyle;
        private final Field refId, styleKind, bias;
        private final Field[] pairFields;
        private final Map<Class<?>, Field[]> valueFields = new HashMap<>();

        private volatile Activity activity;
        private View decor;
        private ViewTreeObserver observer;
        private long nextScan, scanUntil;
        private boolean scanPending, loggedSuppression;
        private volatile boolean disabled;

        static void start(Application app) {
            try {
                if (new File("/data/local/tmp/kobo-composefix-disabled").exists()) return;
                app.registerActivityLifecycleCallbacks(new ComposeChainFix(app));
            } catch (Throwable err) {
                logDisabled(err);
            }
        }

        private ComposeChainFix(Application app) throws ReflectiveOperationException {
            this.app = app;
            loader = app.getClassLoader();
            composeView = load("androidx.compose.ui.platform.AbstractComposeView").asSubclass(ViewGroup.class);
            wrapped = load("androidx.compose.ui.platform.WrappedComposition").asSubclass(load("A.s"));
            composition = load("A.v").asSubclass(load("A.s"));
            recomposer = load("A.r0").asSubclass(load("A.t"));
            Class<?> slotTable = load("A.F0");
            callback = load("A0.k$b");
            state = load("A.b0");
            Method getValue = state.getMethod("getValue");
            Method setValue = state.getMethod("setValue", Object.class);
            if (!state.isInterface() || getValue.getReturnType() != Object.class
                    || setValue.getReturnType() != void.class || Modifier.isStatic(getValue.getModifiers())
                    || Modifier.isStatic(setValue.getModifiers()))
                throw new NoSuchMethodException("A.b0 getValue/setValue");
            Class<?> set = load("A0.q");
            scopeBase = load("A0.i");
            Class<?> inlineScope = load("A0.m").asSubclass(scopeBase);
            chain = load("A0.i$c");
            ref = load("A0.g");
            style = load("A0.d");
            pair = load("Z3.l");

            viewWrapped = field(composeView, "d", load("A.s"));
            wrappedComposition = field(wrapped, "c", load("A.s"));
            parent = field(composition, "b", load("A.t"));
            table = field(composition, "g", slotTable);
            stateLock = field(recomposer, "e", Object.class);
            compositions = field(recomposer, "h", List.class);
            slots = field(slotTable, "d", Object[].class);
            callbackState = field(callback, "b", state);
            constraintSet = field(callback, "c", set);
            scope = field(set, "b", inlineScope);
            tasks = field(scopeBase, "a", List.class);
            chainId = field(chain, "b", int.class);
            chainRefs = field(chain, "c", Array.newInstance(ref, 0).getClass());
            chainStyle = field(chain, "d", style);
            refId = field(ref, "a", Object.class);
            styleKind = field(style, "a", load("E0.e$b").asSubclass(Enum.class));
            bias = field(style, "b", Float.class);
            pairFields = declaredValues(pair);
            if (pairFields.length != 2 || pairFields[0].getType() != Object.class
                    || pairFields[1].getType() != Object.class)
                throw new NoSuchFieldException("Z3.l pair values");
        }

        private Class<?> load(String name) throws ClassNotFoundException {
            return Class.forName(name, false, loader);
        }

        private static Field field(Class<?> owner, String name, Class<?> type) throws NoSuchFieldException {
            Field f = owner.getDeclaredField(name);
            if (f.getType() != type || Modifier.isStatic(f.getModifiers()))
                throw new NoSuchFieldException(owner.getName() + "." + name + ": expected " + type.getName());
            f.setAccessible(true);
            return f;
        }

        private static void logDisabled(Throwable err) {
            Log.w(TAG, "COMPOSE_CHAIN_FIX disabled: " + err);
        }

        private void disable(Throwable err) {
            synchronized (this) {
                if (disabled) return;
                disabled = true;
                logDisabled(err);
            }
            if (Looper.myLooper() == main.getLooper()) unregister();
            else main.post(new Runnable() {
                @Override public void run() { unregister(); }
            });
        }

        private void unregister() {
            detach();
            try { app.unregisterActivityLifecycleCallbacks(this); } catch (Throwable ignored) {}
        }

        @Override public void onActivityResumed(Activity a) {
            if (disabled || !"com.tencent.weread.WeReadFragmentActivity".equals(a.getClass().getName())) return;
            detach();
            if (disabled) return;
            try {
                decor = a.getWindow().getDecorView();
                observer = decor.getViewTreeObserver();
                observer.addOnGlobalLayoutListener(this);
                observer.addOnDrawListener(this);
                activity = a;
                onGlobalLayout();
            } catch (Throwable err) {
                disable(err);
            }
        }

        @Override public void onActivityPaused(Activity a) { if (activity == a) detach(); }
        @Override public void onActivityDestroyed(Activity a) { if (activity == a) detach(); }
        @Override public void onActivityCreated(Activity a, Bundle b) {}
        @Override public void onActivityStarted(Activity a) {}
        @Override public void onActivityStopped(Activity a) {}
        @Override public void onActivitySaveInstanceState(Activity a, Bundle b) {}

        private void detach() {
            activity = null;
            main.removeCallbacks(this);
            scanPending = false;
            nextScan = scanUntil = 0;
            View oldDecor = decor;
            ViewTreeObserver oldObserver = observer;
            decor = null;
            observer = null;
            if (oldDecor == null) return;
            try {
                // A pre-attach observer can merge into the window's live observer.
                ViewTreeObserver live = oldDecor.getViewTreeObserver();
                removeListeners(live);
                if (oldObserver != live) removeListeners(oldObserver);
            } catch (Throwable err) {
                disable(err);
            }
        }

        private void removeListeners(ViewTreeObserver tree) {
            if (tree == null || !tree.isAlive()) return;
            tree.removeOnGlobalLayoutListener(this);
            tree.removeOnDrawListener(this);
        }

        @Override public void onGlobalLayout() {
            if (disabled || activity == null) return;
            if (!observer.isAlive()) {
                // Android 7.1 carries layout listeners across attach and drops draw listeners.
                try {
                    observer = decor.getViewTreeObserver();
                    observer.removeOnDrawListener(this);
                    observer.addOnDrawListener(this);
                } catch (Throwable err) {
                    disable(err);
                    return;
                }
            }
            scanUntil = SystemClock.uptimeMillis() + QUIET_MS;
            arm();
        }

        @Override public void onDraw() {
            if (disabled || activity == null || scanPending) return;
            long now = SystemClock.uptimeMillis();
            if (now < nextScan) return;
            scanUntil = now + QUIET_MS;
            arm();
        }

        private void arm() {
            if (scanPending) return;
            scanPending = main.postAtTime(this, Math.max(nextScan, SystemClock.uptimeMillis()));
        }

        @Override public void run() {
            scanPending = false;
            if (disabled || activity == null) return;
            long now = SystemClock.uptimeMillis();
            nextScan = now + SCAN_MS;
            try {
                Map<Object, Object> roots = new IdentityHashMap<>();
                if (!findRoots(decor, roots)) return;
                boolean patched = false;
                Map<Object, Boolean> visited = new IdentityHashMap<>();
                for (Map.Entry<Object, Object> root : roots.entrySet()) {
                    Object impl = root.getKey();
                    if (visited.put(impl, true) == null) patched |= scanSlots(impl);
                    Object r = root.getValue();
                    if (visited.put(r, true) != null) continue;
                    List<?> known;
                    synchronized (stateLock.get(r)) {
                        known = new ArrayList<>((List<?>) compositions.get(r));
                    }
                    for (Object other : known) {
                        if (composition.isInstance(other) && visited.put(other, true) == null)
                            patched |= scanSlots(other);
                    }
                }
                if (patched) scanUntil = SystemClock.uptimeMillis() + QUIET_MS;
                if (now < scanUntil || recentlyTouched(QUIET_MS)) arm();
            } catch (Throwable err) {
                disable(err);
            }
        }

        private boolean findRoots(View view, Map<Object, Object> roots) throws IllegalAccessException {
            boolean found = composeView.isInstance(view);
            if (found) {
                Object raw = viewWrapped.get(view);
                if (wrapped.isInstance(raw)) {
                    Object inner = wrappedComposition.get(raw);
                    if (composition.isInstance(inner)) {
                        Object context = parent.get(inner);
                        if (recomposer.isInstance(context)) roots.put(inner, context);
                    }
                }
            }
            if (view instanceof ViewGroup) {
                ViewGroup group = (ViewGroup) view;
                for (int i = 0; i < group.getChildCount(); i++) found |= findRoots(group.getChildAt(i), roots);
            }
            return found;
        }

        private boolean scanSlots(Object impl) throws IllegalAccessException {
            boolean patched = false;
            for (Object slot : (Object[]) slots.get(table.get(impl))) {
                if (callback.isInstance(slot)) patched |= patch(slot);
                else if (pair.isInstance(slot)) {
                    for (Field f : pairFields) {
                        Object value = f.get(slot);
                        if (callback.isInstance(value)) patched |= patch(value);
                    }
                }
            }
            return patched;
        }

        private boolean patch(Object helper) throws IllegalAccessException {
            Object orig = callbackState.get(helper);
            if (orig == null || Proxy.isProxyClass(orig.getClass())) return false;
            final Object layoutScope = scope.get(constraintSet.get(helper));
            Object proxy = Proxy.newProxyInstance(loader, new Class<?>[] {state}, new InvocationHandler() {
                private boolean hasLastSig;
                private long lastSig;

                @Override public Object invoke(Object proxy, Method method, Object[] args) throws Throwable {
                    if (!disabled && activity != null && "setValue".equals(method.getName())
                            && args != null && args.length == 1) {
                        try {
                            List<?> list = (List<?>) tasks.get(layoutScope);
                            boolean hasChain = false;
                            for (Object task : list) {
                                if (chain.isInstance(task)) { hasChain = true; break; }
                            }
                            if (hasChain) {
                                // Packed creates a new style each pass. Helper values stay stable across recompositions.
                                long sig = mix(HASH_SEED, list.size());
                                for (Object task : list) sig = taskSignature(sig, task);
                                if (hasLastSig && sig == lastSig) {
                                    logSuppression();
                                    return null;
                                }
                                lastSig = sig;
                            }
                            hasLastSig = hasChain;
                        } catch (Throwable err) {
                            disable(err);
                        }
                    }
                    try {
                        return method.invoke(orig, args);
                    } catch (InvocationTargetException err) {
                        throw err.getCause();
                    }
                }
            });
            callbackState.set(helper, proxy);
            return true;
        }

        private synchronized void logSuppression() {
            if (loggedSuppression) return;
            loggedSuppression = true;
            Log.i(TAG, "COMPOSE_CHAIN_FIX suppressed_loop");
        }

        private long taskSignature(long h, Object task) throws IllegalAccessException {
            if (task == null) return mix(h, 0);
            h = text(h, task.getClass().getName());
            if (!chain.isInstance(task)) return fieldsSignature(h, task, 0);
            h = mix(h, chainId.getInt(task));
            Object[] refs = (Object[]) chainRefs.get(task);
            h = mix(h, refs == null ? -1 : refs.length);
            if (refs != null) {
                for (Object item : refs)
                    h = valueSignature(h, item, 0);
            }
            return valueSignature(h, chainStyle.get(task), 0);
        }

        private static long mix(long h, long value) { return (h ^ value) * HASH_PRIME; }

        private static long text(long h, String value) {
            h = mix(h, value.length());
            for (int i = 0; i < value.length(); i++) h = mix(h, value.charAt(i));
            return h;
        }

        private long valueSignature(long h, Object value, int depth) throws IllegalAccessException {
            if (value == null) return mix(h, 0);
            if (value instanceof View || value instanceof Context || scopeBase.isInstance(value)
                    || recomposer.isInstance(value)) return mix(h, 1);
            Class<?> type = value.getClass();
            h = text(h, type.getName());
            if (value instanceof String) return text(h, (String) value);
            if (value instanceof Boolean) return mix(h, (Boolean) value ? 1 : 0);
            if (value instanceof Character) return mix(h, (Character) value);
            if (value instanceof Float) return mix(h, Float.floatToIntBits((Float) value));
            if (value instanceof Number) {
                Number n = (Number) value;
                return mix(mix(h, n.longValue()), Double.doubleToLongBits(n.doubleValue()));
            }
            if (value instanceof Enum) {
                Enum<?> e = (Enum<?>) value;
                return text(mix(h, e.ordinal()), e.name());
            }
            if (style.isInstance(value)) {
                h = valueSignature(h, styleKind.get(value), depth);
                return valueSignature(h, bias.get(value), depth);
            }
            if (depth <= 2 && ref.isInstance(value)) return valueSignature(h, refId.get(value), depth + 1);
            if (depth >= 2) return h;
            if (type.isArray()) {
                int size = Array.getLength(value);
                h = mix(h, size);
                for (int i = 0; i < size; i++)
                    h = valueSignature(h, Array.get(value, i), depth + 1);
                return h;
            }
            return type.getName().startsWith("A0.") ? fieldsSignature(h, value, depth) : h;
        }

        private long fieldsSignature(long h, Object value, int depth) throws IllegalAccessException {
            Field[] fields = cachedFields(value.getClass());
            h = mix(h, fields.length);
            for (Field f : fields) h = valueSignature(h, f.get(value), depth + 1);
            return h;
        }

        private synchronized Field[] cachedFields(Class<?> type) {
            Field[] fields = valueFields.get(type);
            if (fields == null) {
                fields = declaredValues(type);
                valueFields.put(type, fields);
            }
            return fields;
        }

        private static Field[] declaredValues(Class<?> type) {
            Field[] fields = type.getDeclaredFields();
            Arrays.sort(fields, new Comparator<Field>() {
                @Override public int compare(Field a, Field b) { return a.getName().compareTo(b.getName()); }
            });
            int count = 0;
            for (Field f : fields) {
                if (Modifier.isStatic(f.getModifiers())) continue;
                f.setAccessible(true);
                fields[count++] = f;
            }
            return Arrays.copyOf(fields, count);
        }
    }
}
