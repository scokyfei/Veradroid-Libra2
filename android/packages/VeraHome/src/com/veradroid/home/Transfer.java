// SPDX-License-Identifier: GPL-3.0-or-later
package com.veradroid.home;

import android.content.ContentResolver;
import android.content.Context;
import android.content.Intent;
import android.content.pm.ApplicationInfo;
import android.content.pm.PackageInfo;
import android.content.pm.PackageManager;
import android.content.pm.ResolveInfo;
import android.graphics.Bitmap;
import android.graphics.Canvas;
import android.graphics.drawable.Drawable;
import android.os.Handler;
import android.os.Looper;

import org.json.JSONArray;
import org.json.JSONObject;

import java.io.BufferedInputStream;
import java.io.ByteArrayOutputStream;
import java.io.File;
import java.io.FileOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.net.InetSocketAddress;
import java.net.ServerSocket;
import java.net.Socket;
import java.net.URLDecoder;
import java.security.SecureRandom;
import java.util.ArrayList;
import java.util.Collections;
import java.util.HashMap;
import java.util.HashSet;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Set;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.LinkedBlockingQueue;
import java.util.concurrent.RejectedExecutionException;
import java.util.concurrent.ThreadPoolExecutor;
import java.util.concurrent.TimeUnit;

/**
 * Wireless file transfer: a small web server inside the system. A phone or computer on the same Wi-Fi opens
 * http://<kindle-ip>:8080, types the PIN shown on the Kobo, and can
 *   - upload books (they land in Books/ on the Android storage or in the Kobo library) and APK files (installed at once),
 *   - see / delete the files, see / open / uninstall the installed apps,
 *   - paste a direct http(s) link to have the Kobo download the file itself.
 * It is off until you switch it on (settings -> transfer, or the panel), protected by a PIN, and switches itself off
 * after a while without use. The port is opened to the Wi-Fi by the host scripts (slirp4netns port forward) only
 * while the server is on.
 */
final class Transfer {
    static final int PORT = 8080;
    /** 8080 被别的程序占着时依次试这几个（共用 Kobo 网络的老机型上，Kobo 自己的程序也在同一个网络里）。 */
    static final int[] PORTS = { PORT, 8081, 8090 };
    static final String BOOKS = "/data/media/0/Books";
    static final String KINDLE = "/data/media/0/KindleLibrary";
    static final String TMP = "/data/media/0/.upload";   // staging for apk / downloads (/data/local/tmp is not writable for the system uid)

    /** Our own staging folder: always writable for us, whatever happened to the shared storage. The host installs as root and can read it. */
    static final String TMP_OWN = "/data/data/com.veradroid.home/files/upload";

    /** Can we really create a file here? File.canWrite() only looks at the mode bits of the folder itself; a parent we
     * cannot enter, a folder left behind by an older install with another owner, or an encrypted / read-only mount all
     * pass that check and then fail with "Permission denied" on the first write (user report: KT6, firmware 5.17). */
    static boolean writable(File d) {
        if (!d.isDirectory()) return false;
        File probe = new File(d, ".w" + android.os.Process.myPid() + "-" + System.nanoTime());
        try {
            new FileOutputStream(probe).close();
            return true;
        } catch (IOException e) {
            return false;
        } finally {
            probe.delete();
        }
    }

    /** Where apk uploads / downloads are staged: the shared folder the host prepares, or - when that one is not
     * writable for us - a folder inside our own data directory. Never fails because of the shared storage. */
    static File tmpDir() {
        File a = new File(TMP);
        if (!a.isDirectory() && a.mkdirs()) { a.setReadable(true, false); a.setWritable(true, false); a.setExecutable(true, false); }
        if (writable(a)) return a;
        File b = new File(TMP_OWN);
        if (!b.isDirectory()) b.mkdirs();
        b.setReadable(true, false); b.setExecutable(true, false);
        File files = b.getParentFile();
        if (files != null) files.setExecutable(true, false);
        return b;
    }

    private static Transfer inst;

    static synchronized Transfer get(Context c) {
        if (inst == null) inst = new Transfer(c.getApplicationContext());
        return inst;
    }

    // ------------------------------------------------------------------ state

    final Context ctx;
    private final Handler main = new Handler(Looper.getMainLooper());
    /** At most this many connections are served at once (a thread each); the rest are closed straight away. */
    static final int MAX_CONN = 16, MAX_CONN_PER_IP = 10;
    /** A request head must arrive within HEAD_DEADLINE_MS in total and no read may stall for more than HEAD_READ_MS (slow-drip clients). */
    static final int HEAD_READ_MS = 10000, HEAD_DEADLINE_MS = 20000, BODY_READ_MS = 60000;
    /** Pre-auth requests are capped per address too: a slow LAN client must never occupy all MAX_CONN workers before login. */
    static final int MAX_UNAUTH_PER_IP = 4;
    /** The whole /login body has to arrive within this deadline (a shrinking SO_TIMEOUT enforces the total, not just each read). */
    static final int LOGIN_DEADLINE_MS = 10000;
    private final ExecutorService pool = Executors.newFixedThreadPool(MAX_CONN);
    /** APK installs are serialized here, never on an HTTP worker: the host may need 30 minutes for one big app. */
    private final ExecutorService installPool = Executors.newSingleThreadExecutor();
    /** URL downloads: two at a time, a short bounded queue, and a clear "busy" refusal instead of blocking HTTP workers. */
    private final ThreadPoolExecutor linkPool = new ThreadPoolExecutor(2, 2, 30L, TimeUnit.SECONDS,
        new LinkedBlockingQueue<Runnable>(32));
    private static final long SPACE_RESERVE = 64L << 20;
    private static final Object PUBLISH_LOCK = new Object();
    private final ConnGate gate = new ConnGate(MAX_CONN, MAX_CONN_PER_IP);
    private final ConnGate unauthGate = new ConnGate(MAX_CONN - 4, MAX_UNAUTH_PER_IP);
    private final SecureRandom rnd = new SecureRandom();
    private volatile ServerSocket server;
    private Thread acceptThread;
    private Set<Socket> sessionSockets;
    private volatile boolean running;
    private int port = PORT;
    private String lastError = "";
    // PIN / session / CSRF are read by request threads while login or a PIN rotation writes them.
    private volatile String pin = "";
    private volatile String session = "";
    private volatile String csrf = "";      // 每个会话一个：所有 POST 都要在 X-VD-Token 头里带上（别的网站拿不到它，没法替你点删除）
    private WebAdmin admin;
    private long idleMs = 30 * 60 * 1000L;
    private volatile long lastUse;
    private long lastPoke;
    private int failures;
    private int totalFailures;
    private long lockedUntil;
    final List<Task> tasks = new ArrayList<Task>();
    private int taskSeq = 0;
    private int received;
    private final Runnable idleCheck = new Runnable() {
        @Override public void run() {
            if (!running) return;
            if (System.currentTimeMillis() - lastUse >= idleMs) { stop(); return; }
            main.postDelayed(this, 30000);
        }
    };

    private Transfer(Context c) { ctx = c; }

    static class Task {
        int id; String kind, name, state = "running", msg = ""; long done, total;
        JSONObject json() {
            JSONObject o = new JSONObject();
            try { o.put("id", id); o.put("kind", kind); o.put("name", name); o.put("state", state); o.put("msg", msg); o.put("done", done); o.put("total", total); } catch (Exception ignored) { }
            return o;
        }
    }

    synchronized Task newTask(String kind, String name) {
        Task t = new Task();
        t.id = ++taskSeq; t.kind = kind; t.name = name;
        tasks.add(t);
        while (tasks.size() > 30) tasks.remove(0);
        return t;
    }

    boolean running() { return running; }
    /** 上次有人用传书网页到现在多久（毫秒）；没开着时是 -1。 */
    long idleMs() { return running ? System.currentTimeMillis() - lastUse : -1; }
    String pin() { return pin; }
    /** 正在用的端口（8080 被占时是备用端口）。 */
    int port() { return port; }
    /** 上次打不开的原因（给屏幕看的中文）；打开成功后是空的。 */
    String lastError() { return lastError; }
    int received() { return received; }
    void setIdleMinutes(int m) { idleMs = Math.max(5, m) * 60 * 1000L; }

    /** Text lines for the Kobo screen. */
    synchronized String statusText() {
        StringBuilder sb = new StringBuilder();
        for (Task t : tasks) {
            if ("running".equals(t.state)) {
                sb.append(t.kind.equals("install") ? "安装 " : t.kind.equals("download") ? "下载 " : "接收 ").append(t.name);
                if (t.total > 0) sb.append(" ").append(t.done * 100 / t.total).append("%");
                sb.append("\n");
            }
        }
        return sb.toString();
    }

    // ------------------------------------------------------------------ start / stop

    synchronized boolean start() {
        if (running) return true;
        try {
            new File(BOOKS).mkdirs(); new File(BOOKS).setWritable(true, false);
            new File(KINDLE).mkdirs();
            tmpDir();   // create / check the staging folder now, not at the first upload
        } catch (Throwable e) {
            android.util.Log.w("Transfer", "staging folders", e);   // 上传时再报；不挡住服务本身
        }
        IOException err = null;
        server = null;
        for (int p : PORTS) {
            try { server = open(p); port = p; break; }
            catch (IOException e) { err = e; android.util.Log.w("Transfer", "port " + p + ": " + e); }
        }
        if (server == null) {
            lastError = reason(err);
            android.util.Log.e("Transfer", "cannot start: " + lastError, err);
            return false;
        }
        lastError = "";
        pin = String.format(Locale.US, "%04d", rnd.nextInt(10000));
        session = Long.toHexString(rnd.nextLong()) + Long.toHexString(rnd.nextLong());
        csrf = Long.toHexString(rnd.nextLong()) + Long.toHexString(rnd.nextLong());
        if (admin == null) admin = new WebAdmin(this, ctx);
        failures = 0; totalFailures = 0; lockedUntil = 0;
        // “自动关闭”的设置：以前只有从设置页打开时才读，从下拉面板 / 传书页打开一律 30 分钟
        try { setIdleMinutes(Store.prefs(ctx, "home").getInt("xfer_idle", 30)); } catch (Throwable ignored) { }
        running = true;
        lastUse = System.currentTimeMillis();
        final ServerSocket ss = server;
        final Set<Socket> socks = Collections.synchronizedSet(new HashSet<Socket>());
        sessionSockets = socks;
        acceptThread = new Thread(new Runnable() { @Override public void run() { acceptLoop(ss, socks); } }, "transfer-accept-" + port);
        acceptThread.setDaemon(true);
        acceptThread.start();
        HostLink.cmd("fwd " + port);
        main.postDelayed(idleCheck, 30000);
        return true;
    }

    /** Kobo 直接绑定 IPv4。其他设备先试 Android 默认的 IPv6 双栈。 */
    static ServerSocket open(int p) throws IOException {
        if (!HostLink.isKobo()) {
            IOException first;
            ServerSocket s = new ServerSocket();
            try {
                s.setReuseAddress(true);
                s.bind(new InetSocketAddress(p));
                return s;
            } catch (IOException e) {
                first = e;
                try { s.close(); } catch (Exception ignored) { }
            }
            if (first instanceof java.net.BindException && !afNoSupport(first)) throw first;   // 真被占了：换端口
            android.util.Log.i("Transfer", "port " + p + ": default bind failed (" + first + "), binding 0.0.0.0");
        }
        ServerSocket s4 = new ServerSocket();
        try {
            s4.setReuseAddress(true);
            s4.bind(new InetSocketAddress(java.net.InetAddress.getByAddress(new byte[] { 0, 0, 0, 0 }), p));
            return s4;
        } catch (IOException e) {
            try { s4.close(); } catch (Exception ignored) { }
            throw e;
        }
    }

    private static boolean afNoSupport(Throwable e) {
        for (Throwable t = e; t != null; t = t.getCause()) {
            String m = String.valueOf(t.getMessage());
            if (m.contains("EAFNOSUPPORT") || m.contains("Address family not supported")) return true;
        }
        return false;
    }

    private static String reason(IOException e) {
        if (e == null) return "未知原因";
        if (e instanceof java.net.BindException || String.valueOf(e.getMessage()).contains("EADDRINUSE"))
            return "端口 " + PORT + " 等都被别的程序占用了";
        return "网络服务打不开（" + e.getMessage() + "）";
    }

    synchronized void stop() {
        if (!running) return;
        running = false;
        // The executors are deliberately NOT shut down: start() may be called again right after stop(),
        // and an install already handed to the host must still get its result. Session sockets are closed
        // below instead; queued link downloads keep their place for the next session.
        ServerSocket ss = server;
        server = null;
        Set<Socket> socks = sessionSockets;
        sessionSockets = null;
        Thread at = acceptThread;
        acceptThread = null;
        if (ss != null) try { ss.close(); } catch (Exception ignored) { }
        if (at != null) at.interrupt();
        if (socks != null) for (Socket s : socks.toArray(new Socket[0])) closeSocket(s);
        main.removeCallbacks(idleCheck);
        HostLink.cmd("fwdoff");
    }

    private static void closeSocket(Socket s) {
        try { s.close(); } catch (Exception ignored) { }
    }

    private void acceptLoop(final ServerSocket ss, final Set<Socket> socks) {
        while (running && server == ss && !ss.isClosed()) {
            final Socket s;
            try {
                s = ss.accept();
            } catch (Exception e) {
                if (!running || server != ss || ss.isClosed()) break;
                continue;
            }
            if (!running || server != ss) {
                closeSocket(s);
                break;
            }
            final String ip = s.getInetAddress() == null ? "?" : s.getInetAddress().getHostAddress();
            if (!gate.tryAcquire(ip)) {
                closeSocket(s);
                continue;
            }
            socks.add(s);
            if (!running || server != ss) {
                socks.remove(s);
                closeSocket(s);
                gate.release(ip);
                break;
            }
            try {
                pool.execute(new Runnable() { @Override public void run() {
                    try { handle(s, socks); } finally { gate.release(ip); }
                } });
            } catch (Throwable e) {
                socks.remove(s);
                closeSocket(s);
                gate.release(ip);
            }
        }
    }

    // ------------------------------------------------------------------ HTTP

    static class Req {
        String method, path, query = "", ip;
        Map<String, String> q = new HashMap<String, String>();
        Map<String, String> h = new HashMap<String, String>();
        long length = -1;
    }

    private void handle(Socket s, Set<Socket> socks) {
        boolean unauthHeld = false;
        String ip = s.getInetAddress() == null ? "?" : s.getInetAddress().getHostAddress();
        try {
            s.setSoTimeout(HEAD_READ_MS);
            InputStream in = new BufferedInputStream(s.getInputStream(), 65536);
            OutputStream out = s.getOutputStream();
            Req r = readHead(in, System.nanoTime() + HEAD_DEADLINE_MS * 1000000L);
            if (r == null) return;
            s.setSoTimeout(BODY_READ_MS);
            r.ip = ip;
            // The session cookie is in the head, so only now do we know this is really unauthenticated.
            // Capping before readHead() used to reject a logged-in browser opening 6+ parallel requests.
            if (!authed(r)) {
                if (!unauthGate.tryAcquire(ip)) {
                    String msg = "未登录请求太多，请稍后再试";
                    if (r.path.startsWith("/api/") || r.path.equals("/login"))
                        json(out, 429, obj("ok", false, "msg", msg));
                    else
                        send(out, 429, "text/plain; charset=utf-8", msg.getBytes("UTF-8"), null);
                    return;
                }
                unauthHeld = true;
            }
            boolean login = r.method.equals("POST") && r.path.equals("/login");
            route(r, login ? new BodyDeadline(in, s, LOGIN_DEADLINE_MS) : in, out);
            out.flush();
        } catch (java.net.SocketTimeoutException ignored) {
            // Close stalled connections.
        } catch (Throwable e) {
            android.util.Log.e("Transfer", "request failed", e);
        } finally {
            if (unauthHeld) unauthGate.release(ip);
            if (socks != null) socks.remove(s);
            closeSocket(s);
        }
    }

    /** Bounds a pre-auth body read by a total uptime deadline, shrinking SO_TIMEOUT before each blocking read. */
    private static final class BodyDeadline extends InputStream {
        private final InputStream in;
        private final Socket socket;
        private final long deadline;

        BodyDeadline(InputStream in, Socket socket, int ms) {
            this.in = in;
            this.socket = socket;
            this.deadline = android.os.SystemClock.uptimeMillis() + ms;
        }

        private void arm() throws IOException {
            long left = deadline - android.os.SystemClock.uptimeMillis();
            if (left <= 0) throw new java.net.SocketTimeoutException("request body deadline");
            socket.setSoTimeout((int) Math.min(left, (long) Integer.MAX_VALUE));
        }

        @Override public int read() throws IOException { arm(); return in.read(); }
        @Override public int read(byte[] b, int off, int len) throws IOException { arm(); return in.read(b, off, len); }
        @Override public int available() throws IOException { return in.available(); }
        @Override public void close() throws IOException { in.close(); }
    }

    private Req readHead(InputStream in, long deadlineNanos) throws IOException {
        ByteArrayOutputStream bo = new ByteArrayOutputStream();
        int state = 0, c;
        while ((c = in.read()) >= 0) {
            if (System.nanoTime() - deadlineNanos > 0) return null;   // slow drip: give up
            bo.write(c);
            if (bo.size() > 32768) return null;
            if (c == '\r' && (state == 0 || state == 2)) state++;
            else if (c == '\n' && (state == 1 || state == 3)) { state++; if (state == 4) break; }
            else state = 0;
        }
        if (c < 0) return null;
        String[] lines = bo.toString("UTF-8").split("\r\n");
        String[] first = lines[0].split(" ");
        if (first.length < 2) return null;
        Req r = new Req();
        r.method = first[0];
        String target = first[1];
        int qm = target.indexOf('?');
        r.path = qm >= 0 ? target.substring(0, qm) : target;
        if (qm >= 0) {
            r.query = target.substring(qm + 1);
            for (String kv : r.query.split("&")) {
                int eq = kv.indexOf('=');
                if (eq > 0) try { r.q.put(pctDecode(kv.substring(0, eq)), pctDecode(kv.substring(eq + 1))); } catch (Exception ignored) { }
            }
        }
        for (int i = 1; i < lines.length; i++) {
            int col = lines[i].indexOf(':');
            if (col > 0) r.h.put(lines[i].substring(0, col).trim().toLowerCase(Locale.US), lines[i].substring(col + 1).trim());
        }
        String cl = r.h.get("content-length");
        if (cl != null) try { r.length = Long.parseLong(cl); } catch (Exception ignored) { }
        return r;
    }

    // 页面只从自己这里加载东西；不许被别的网站嵌进框架里（点击劫持）
    private static final String SEC_HEADERS = "X-Content-Type-Options: nosniff\r\nX-Frame-Options: DENY\r\nReferrer-Policy: no-referrer\r\n"
        + "Content-Security-Policy: default-src 'self'; script-src 'self' 'unsafe-inline'; style-src 'self' 'unsafe-inline'; img-src 'self' data: blob:; connect-src 'self'; frame-ancestors 'none'; form-action 'self'; base-uri 'none'\r\n";

    static void send(OutputStream out, int code, String type, byte[] body, String extra) throws IOException {
        String head = "HTTP/1.1 " + code + " " + (code == 200 ? "OK" : code == 401 ? "Unauthorized" : code == 403 ? "Forbidden" : code == 404 ? "Not Found"
            : code == 413 ? "Payload Too Large" : code == 429 ? "Too Many Requests" : "Error") + "\r\n"
            + "Content-Type: " + type + "\r\nContent-Length: " + body.length + "\r\nCache-Control: no-store\r\nConnection: close\r\n" + SEC_HEADERS
            + (extra == null ? "" : extra) + "\r\n";
        out.write(head.getBytes("UTF-8"));
        out.write(body);
    }

    static void json(OutputStream out, int code, JSONObject o) throws IOException {
        send(out, code, "application/json; charset=utf-8", o.toString().getBytes("UTF-8"), null);
    }

    static JSONObject obj(Object... kv) {
        JSONObject o = new JSONObject();
        try { for (int i = 0; i + 1 < kv.length; i += 2) o.put((String) kv[i], kv[i + 1]); } catch (Exception ignored) { }
        return o;
    }

    private synchronized void authenticatedUse() {
        lastUse = System.currentTimeMillis();
        if (lastUse - lastPoke > 20000) {
            lastPoke = lastUse;
            HostLink.cmd("poke");
        }
    }

    private boolean authed(Req r) {
        String ck = r.h.get("cookie");
        if (ck == null) return false;
        for (String part : ck.split(";")) {
            String p = part.trim();
            if (p.startsWith("vdt=") && constEq(p.substring(4), session)) return true;
        }
        return false;
    }

    static boolean hostOk(String host) {
        if (host == null) return true;   // HTTP/1.0 客户端（curl -0 等）不带 Host
        String h = host.trim().toLowerCase(Locale.US);
        if (h.startsWith("[")) return h.matches("\\[[0-9a-f:.]+\\](:[0-9]{1,5})?");
        int c = h.lastIndexOf(':');
        if (c >= 0) { if (!h.substring(c + 1).matches("[0-9]{1,5}")) return false; h = h.substring(0, c); }
        return h.matches("[0-9]{1,3}(\\.[0-9]{1,3}){3}") || h.equals("localhost") || h.matches("[a-z0-9-]{1,63}\\.local");
    }

    private static boolean constEq(String a, String b) {
        if (a.length() != b.length()) return false;
        int d = 0;
        for (int i = 0; i < a.length(); i++) d |= a.charAt(i) ^ b.charAt(i);
        return d == 0;
    }

    byte[] body(Req r, InputStream in, int max) throws IOException {
        long n = r.length < 0 ? 0 : r.length;
        if (n > max) throw new IOException("too large");
        byte[] b = new byte[(int) n];
        int off = 0;
        while (off < n) { int k = in.read(b, off, (int) n - off); if (k < 0) throw new IOException("eof"); off += k; }
        return b;
    }

    private void route(Req r, InputStream in, OutputStream out) throws Exception {
        // 只认用 IP 地址（或 localhost / .local）打开的请求：挡住 DNS 重绑定——恶意网站把自己的域名解析到 Kobo 的 IP，
        // 浏览器就会让那个网站的脚本来访问这里（比如慢慢试 PIN）。Kobo 屏幕上给的地址本来就是 IP。
        if (!hostOk(r.h.get("host"))) { send(out, 403, "text/plain; charset=utf-8", "请用 Kobo 屏幕上显示的 IP 地址打开".getBytes("UTF-8"), null); return; }
        if (LockScreen.showing()) {
            if (r.path.startsWith("/api/") || r.path.equals("/login")) json(out, 423, obj("ok", false, "msg", "设备已锁屏，请先在 Kobo 上解锁"));
            else send(out, 423, "text/plain; charset=utf-8", "设备已锁屏，请先在 Kobo 上解锁后再使用网页管理".getBytes("UTF-8"), null);
            return;
        }
        if (r.method.equals("GET") && (r.path.equals("/") || r.path.equals("/index.html"))) {
            send(out, 200, "text/html; charset=utf-8", page(), null);
            return;
        }
        if (r.method.equals("POST") && r.path.equals("/login")) {
            String given = new String(body(r, in, 256), "UTF-8").trim();
            if (given.startsWith("pin=")) given = given.substring(4);
            int verdict = checkPin(given);
            if (verdict == 2) json(out, 429, obj("ok", false, "msg", lockWaitMsg()));
            else if (verdict == 0) {
                authenticatedUse();
                send(out, 200, "application/json", "{\"ok\":true}".getBytes("UTF-8"), "Set-Cookie: vdt=" + session + "; Path=/; HttpOnly; SameSite=Strict\r\n");
            } else json(out, 401, obj("ok", false, "msg", "PIN 不对"));
            return;
        }
        if (!authed(r)) { json(out, 401, obj("ok", false, "login", true)); return; }
        // 改动类请求一律 POST，并带上会话的 CSRF 令牌（/api/state 发给已登录的页面）
        if (!r.method.equals("GET") && !r.method.equals("POST")) { json(out, 405, obj("ok", false, "msg", "不支持")); return; }
        if (r.method.equals("POST")) {
            String tok = r.h.get("x-vd-token");
            if (tok == null || !constEq(tok, csrf)) { json(out, 403, obj("ok", false, "msg", "页面已过期，请刷新", "csrf", true)); return; }
        }
        authenticatedUse();
        if (admin != null && admin.handle(r, in, out)) return;

        if (r.path.equals("/api/state")) { json(out, 200, state()); return; }
        if (r.path.equals("/api/files")) { json(out, 200, files()); return; }
        if (r.path.equals("/api/apps")) { json(out, 200, apps()); return; }
        if (r.path.equals("/api/tasks")) { json(out, 200, tasksJson()); return; }
        if (r.path.equals("/api/icon")) { icon(r.q.get("pkg"), out); return; }
        if (r.method.equals("POST") && r.path.equals("/api/upload")) { upload(r, in, out); return; }
        if (r.method.equals("POST") && r.path.equals("/api/theme/reset")) { Theme.reset(); json(out, 200, obj("ok", true)); return; }
        if (r.method.equals("POST") && r.path.equals("/api/delete")) {
            JSONObject b = new JSONObject(new String(body(r, in, 4096), "UTF-8"));
            json(out, 200, delete(b.optString("dir"), b.optString("name")));
            return;
        }
        if (r.method.equals("POST") && r.path.equals("/api/open")) {
            JSONObject b = new JSONObject(new String(body(r, in, 4096), "UTF-8"));
            json(out, 200, openApp(b.optString("pkg")));
            return;
        }
        if (r.method.equals("POST") && r.path.equals("/api/uninstall")) {
            JSONObject b = new JSONObject(new String(body(r, in, 4096), "UTF-8"));
            json(out, 200, uninstall(b.optString("pkg")));
            return;
        }
        if (r.method.equals("POST") && r.path.equals("/api/link")) {
            JSONObject b = new JSONObject(new String(body(r, in, 8192), "UTF-8"));
            json(out, 200, importLink(b.optString("url"), b.optString("to", "books")));
            return;
        }
        send(out, 404, "text/plain; charset=utf-8", "not found".getBytes("UTF-8"), null);
    }

    private byte[] pageBytes;

    private synchronized byte[] page() throws IOException {
        if (pageBytes == null) {
            InputStream in = ctx.getAssets().open("web.html");
            ByteArrayOutputStream bo = new ByteArrayOutputStream();
            byte[] b = new byte[8192]; int n;
            while ((n = in.read(b)) > 0) bo.write(b, 0, n);
            in.close();
            pageBytes = bo.toByteArray();
        }
        return pageBytes;
    }

    // ------------------------------------------------------------------ api

    private JSONObject state() {
        File d = new File("/data");
        String ver = "";
        try { ver = ctx.getPackageManager().getPackageInfo(ctx.getPackageName(), 0).versionName; } catch (Exception ignored) { }
        return obj("ok", true, "name", Update.model(ctx), "free", d.getUsableSpace(), "received", received,
            "idleMin", idleMs / 60000, "books", BOOKS, "kindle", KINDLE, "token", csrf, "home", ver);
    }

    private JSONObject tasksJson() {
        JSONArray a = new JSONArray();
        synchronized (this) { for (Task t : tasks) a.put(t.json()); }
        return obj("ok", true, "tasks", a);
    }

    private static File dirFor(String which) { return "kindle".equals(which) ? new File(KINDLE) : new File(BOOKS); }

    private JSONObject files() {
        JSONArray a = new JSONArray();
        for (String which : new String[] { "books", "kindle" }) {
            File[] fs = dirFor(which).listFiles();
            if (fs == null) continue;
            java.util.Arrays.sort(fs, new java.util.Comparator<File>() {
                @Override public int compare(File x, File y) { return Long.compare(y.lastModified(), x.lastModified()); }
            });
            for (File f : fs) {
                if (!f.isFile() || f.getName().startsWith(".")) continue;
                a.put(obj("dir", which, "name", f.getName(), "size", f.length(), "time", f.lastModified()));
            }
        }
        return obj("ok", true, "files", a);
    }

    private final Object loginLock = new Object();

    static boolean isKindleRoot(File d) {
        try { return d != null && d.getCanonicalPath().equals(new File(KINDLE).getCanonicalPath()); } catch (IOException e) { return false; }
    }

    /**
     * 0 = PIN 对，1 = 不对，2 = 锁定中。每输错 5 次等待时间翻倍（1 分钟起，最长 6 小时），累计错 20 次自动更换 PIN 并令旧会话失效。
     */
    int checkPin(String given) {
        if (given == null) given = "";
        synchronized (loginLock) {
            long now = System.currentTimeMillis();
            if (now < lockedUntil) return 2;
            if (pin.length() == 4 && constEq(given, pin)) { failures = 0; totalFailures = 0; return 0; }
            failures++;
            totalFailures++;
            if (totalFailures >= 20) {
                pin = String.format(Locale.US, "%04d", rnd.nextInt(10000));
                session = Long.toHexString(rnd.nextLong()) + Long.toHexString(rnd.nextLong());
                csrf = Long.toHexString(rnd.nextLong()) + Long.toHexString(rnd.nextLong());
                failures = 0;
                totalFailures = 0;
                lockedUntil = now + 15 * 60 * 1000L;
                return 2;
            }
            if (failures >= 5) {
                int step = Math.min(8, Math.max(0, (totalFailures / 5) - 1));
                long wait = Math.min(6L * 3600L * 1000L, 60000L << step);
                lockedUntil = now + wait;
                failures = 0;
            }
            return 1;
        }
    }

    String lockWaitMsg() {
        long rem = Math.max(1000L, lockedUntil - System.currentTimeMillis());
        long mins = (rem + 59999L) / 60000L;
        return "输错次数太多，请 " + mins + " 分钟后再试（如持续错误将自动更换 PIN）";
    }

    // Kobo 的书库会把 documents 里的 .sh 当成“书”，点一下就以 root 运行（VeraDroid 自己的启动入口就是这样）。
    // 传书网页绝不能上传、覆盖或删除这类文件：否则拿到 PIN 的人删掉启动入口再传一个同名脚本，就拿到了整台 Kobo。
    static boolean isScript(String name) {
        String n = name.toLowerCase(Locale.US).trim();
        // vfat 会悄悄去掉结尾的点和空格：“a.sh.” 落盘就是 a.sh
        while (n.endsWith(".") || n.endsWith(" ")) n = n.substring(0, n.length() - 1).trim();
        return n.endsWith(".sh") || n.startsWith(".") || name.trim().startsWith(".");
    }

    private JSONObject delete(String which, String name) {
        if (name.contains("/") || name.contains("..") || name.isEmpty()) return obj("ok", false, "msg", "文件名不对");
        if (isScript(name)) return obj("ok", false, "msg", "这个文件不能在这里删除");
        File f = new File(dirFor(which), name);
        return obj("ok", f.isFile() && f.delete());
    }

    private JSONObject apps() {
        PackageManager pm = ctx.getPackageManager();
        JSONArray a = new JSONArray();
        Intent main = new Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER);
        for (ResolveInfo ri : pm.queryIntentActivities(main, 0)) {
            String pkg = ri.activityInfo.packageName;
            if (ctx.getPackageName().equals(pkg)) continue;
            ApplicationInfo ai = ri.activityInfo.applicationInfo;
            if ((ai.flags & ApplicationInfo.FLAG_SYSTEM) != 0 && (ai.flags & ApplicationInfo.FLAG_UPDATED_SYSTEM_APP) == 0) continue;
            String ver = "";
            try { PackageInfo pi = pm.getPackageInfo(pkg, 0); ver = pi.versionName == null ? "" : pi.versionName; } catch (Exception ignored) { }
            a.put(obj("pkg", pkg, "label", String.valueOf(ri.loadLabel(pm)), "version", ver));
        }
        return obj("ok", true, "apps", a);
    }

    private void icon(String pkg, OutputStream out) throws Exception {
        try {
            Drawable d = ctx.getPackageManager().getApplicationIcon(pkg);
            Bitmap bm = Bitmap.createBitmap(96, 96, Bitmap.Config.ARGB_8888);
            Canvas c = new Canvas(bm);
            c.drawColor(0xFFFFFFFF);
            d.setBounds(0, 0, 96, 96);
            d.draw(c);
            ByteArrayOutputStream bo = new ByteArrayOutputStream();
            bm.compress(Bitmap.CompressFormat.PNG, 100, bo);
            send(out, 200, "image/png", bo.toByteArray(), "Cache-Control: max-age=60\r\n");
        } catch (Exception e) {
            send(out, 404, "text/plain", "no icon".getBytes("UTF-8"), null);
        }
    }

    private JSONObject openApp(final String pkg) {
        final Intent i = ctx.getPackageManager().getLaunchIntentForPackage(pkg);
        if (i == null) return obj("ok", false, "msg", "这个应用不能打开");
        i.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK);
        main.post(new Runnable() { @Override public void run() { try { ctx.startActivity(i); } catch (Exception ignored) { } } });
        return obj("ok", true);
    }

    private JSONObject uninstall(String pkg) {
        if (pkg == null || !pkg.matches("[A-Za-z0-9._]+")) return obj("ok", false, "msg", "包名无效");
        HostLink.cmd("uninstallapp " + pkg);
        return obj("ok", true, "msg", "已交给宿主卸载");
    }

    // ------------------------------------------------------------------ files in

    static String cleanName(String n) {
        if (n == null) n = "file";
        int s = Math.max(n.lastIndexOf('/'), n.lastIndexOf('\\'));
        if (s >= 0) n = n.substring(s + 1);
        n = n.replaceAll("[\\p{Cntrl}:*?\"<>|]", "_").trim();
        if (n.startsWith(".")) n = "_" + n.substring(1);
        if (n.isEmpty()) n = "file";
        if (n.length() > 120) n = n.substring(n.length() - 120);
        return n;
    }

    private static String publishName(String name) {
        String cn = cleanName(name);
        while (cn.endsWith(".") || cn.endsWith(" ")) cn = cn.substring(0, cn.length() - 1);
        if (cn.isEmpty()) cn = "file";
        if (isScript(cn) || WebAdmin.isProtected(cn)) cn += ".blocked";
        return cn;
    }

    static File transferTemp(File dir) throws IOException {
        if (!dir.isDirectory() && !dir.mkdirs() && !dir.isDirectory())
            throw new IOException("不能创建目录：" + dir);
        File temp = new File(dir, ".vdpart-" + java.util.UUID.randomUUID() + ".tmp");
        try {
            android.system.Os.close(android.system.Os.open(temp.getPath(),
                android.system.OsConstants.O_WRONLY | android.system.OsConstants.O_CREAT |
                android.system.OsConstants.O_EXCL | android.system.OsConstants.O_NOFOLLOW, 0600));
            return temp;
        } catch (android.system.ErrnoException e) {
            throw new IOException(e.getMessage(), e);
        }
    }

    /** Reserve the name exclusively, including on case-insensitive Kobo storage. */
    static File publish(File staged, File dir, String name) throws IOException {
        String cn = publishName(name);
        int dot = cn.lastIndexOf('.');
        String base = dot > 0 ? cn.substring(0, dot) : cn;
        String ext = dot > 0 ? cn.substring(dot) : "";
        synchronized (PUBLISH_LOCK) {
            for (int i = 0; i < 10000; i++) {
                File dest = new File(dir, i == 0 ? cn : base + " (" + i + ")" + ext);
                if (!dest.createNewFile()) continue;
                if (staged.renameTo(dest)) {
                    dest.setReadable(true, false);
                    return dest;
                }
                dest.delete();
                throw new IOException("保存失败：" + dest.getName());
            }
        }
        throw new IOException("同名文件太多：" + cn);
    }

    private static boolean isApk(String name) { return name.toLowerCase(Locale.US).endsWith(".apk"); }
    private static boolean isFont(String name) {
        String n = name.toLowerCase(Locale.US);
        return n.endsWith(".ttf") || n.endsWith(".otf") || n.endsWith(".ttc");
    }

    /** What to do with a finished file: apk -> install, anything else stays where it is. */
    private void afterFile(File f, Task t) {
        received++;
        if (isApk(f.getName())) install(f, t);
        else if (isFont(f.getName())) { t.state = "done"; t.msg = "字体已导入，去设置→显示选择"; }
        else { t.state = "done"; t.msg = "已保存"; }
        f.setReadable(true, false);
    }

    private final Object installLock = new Object();

    /**
     * Install through the host: "pm install" refuses to run as the system user (only root / shell may), and the host
     * scripts can run it as root inside the container. We stage the apk under a plain name, ask the host, and wait for
     * the result file it writes next to the control files.
     */
    /** How long we wait for the host's install result. A big APK right after an update can take > 8 min on a 512 MB device
     *  (Android's own dexopt holds the install lock), so 10 min reported false failures; 30 min leaves room. */
    static final long INSTALL_WAIT_MS = 30 * 60 * 1000L;

    interface InstallProgress { void minutes(int n); }

    /**
     * Ask the host to install {@code staged} (a world-readable file in a staging folder) and wait for the result file the host
     * writes (ctl/inst.<name>). Returns the host's output ("Success" or the reason), or null when nothing came back in
     * INSTALL_WAIT_MS. {@code p} gets the elapsed minutes once a minute.
     */
    static String pctDecode(String s) {
        if (s == null || s.indexOf('%') < 0) return s == null ? "" : s;
        try {
            byte[] out = new byte[s.length()];
            int n = 0;
            for (int i = 0; i < s.length(); i++) {
                char c = s.charAt(i);
                if (c == '%' && i + 2 < s.length()) {
                    int hi = Character.digit(s.charAt(i + 1), 16), lo = Character.digit(s.charAt(i + 2), 16);
                    if (hi >= 0 && lo >= 0) { out[n++] = (byte) ((hi << 4) | lo); i += 2; continue; }
                }
                byte[] utf = String.valueOf(c).getBytes("UTF-8");
                if (n + utf.length > out.length) out = java.util.Arrays.copyOf(out, out.length * 2 + utf.length);
                System.arraycopy(utf, 0, out, n, utf.length);
                n += utf.length;
            }
            return new String(out, 0, n, "UTF-8");
        } catch (Exception e) { return s; }
    }

    static String hostInstall(File staged, InstallProgress p) {
        File res = new File(HostLink.CTL + "inst." + staged.getName());
        boolean existed = res.exists();
        long prevMtime = existed ? res.lastModified() : -1L;
        long prevIno = existed ? HostLink.inode(res.getPath()) : -1L;
        if (existed && res.delete()) { existed = false; prevMtime = -1L; prevIno = -1L; }
        // 写失败要立刻告诉用户（不能白等 30 分钟）：监听进程刚重启 / ctl/cmd 被顶成普通文件时都可能写不进去
        if (!HostLink.cmdSync("install " + staged.getAbsolutePath())) {
            return "宿主命令通道写入失败，请重启 VeraDroid 后重试";
        }
        long start = android.os.SystemClock.elapsedRealtime(), until = start + INSTALL_WAIT_MS;
        int shown = 0;
        while (android.os.SystemClock.elapsedRealtime() < until) {
            try { Thread.sleep(1500); } catch (InterruptedException e) { return null; }
            if (res.exists()) {
                if (existed && res.lastModified() == prevMtime && HostLink.inode(res.getPath()) == prevIno) continue;
                String out = "";
                java.io.BufferedReader r = null;
                try {
                    r = new java.io.BufferedReader(new java.io.InputStreamReader(new java.io.FileInputStream(res), "UTF-8"));
                    String line; StringBuilder sb = new StringBuilder();
                    while ((line = r.readLine()) != null) sb.append(line).append(' ');
                    out = sb.toString().trim();
                } catch (Exception ignored) { }
                finally { if (r != null) try { r.close(); } catch (Throwable ignored) { } }
                res.delete();
                return out.length() == 0 ? "宿主没有给出结果" : out;
            } else {
                existed = false;
            }
            int m = (int) ((android.os.SystemClock.elapsedRealtime() - start) / 60000L);
            if (m != shown && p != null) { shown = m; p.minutes(m); }
        }
        return null;
    }

    /** Package name and versionCode of an APK file, or null. */
    static android.content.pm.PackageInfo apkInfo(Context c, File apk) {
        try { return c.getPackageManager().getPackageArchiveInfo(apk.getAbsolutePath(), 0); } catch (Exception e) { return null; }
    }

    /** After a wait without a result: is that package (at least) at that version now? */
    static boolean installedNow(Context c, android.content.pm.PackageInfo want) {
        if (want == null || want.packageName == null) return false;
        try { return c.getPackageManager().getPackageInfo(want.packageName, 0).versionCode >= want.versionCode; } catch (Exception e) { return false; }
    }

    private void install(final File apk, final Task t) {
        installPool.execute(new Runnable() {
            @Override public void run() {
                synchronized (installLock) {
                    t.kind = "install"; t.state = "running"; t.msg = "正在安装…（大应用可能要好几分钟）";
                    String safe = "up" + t.id + "-" + (System.currentTimeMillis() & 0xfffffL) + ".apk";
                    File staged = new File(tmpDir(), safe);
                    if (!apk.renameTo(staged)) { t.state = "error"; t.msg = "安装失败：不能整理安装包"; return; }
                    staged.setReadable(true, false);
                    android.content.pm.PackageInfo want = apkInfo(ctx, staged);
                    String out = hostInstall(staged, new InstallProgress() {
                        @Override public void minutes(int n) { t.msg = "正在安装… 已用 " + n + " 分钟"; }
                    });
                    if (out != null && out.contains("Success")) { t.state = "done"; t.msg = "已安装"; staged.delete(); }
                    else if (out != null) { t.state = "error"; t.msg = "安装失败：" + out; staged.delete(); }
                    else if (installedNow(ctx, want)) { t.state = "done"; t.msg = "已安装"; staged.delete(); }
                    else { t.state = "error"; t.msg = "安装 " + (INSTALL_WAIT_MS / 60000) + " 分钟还没有结果（系统是不是被冻结了？稍后可以在应用列表里看是否已装上）"; }
                }
            }
        });
    }

    private File targetDir(String name, String to) {
        if (isApk(name)) return tmpDir();
        if (isFont(name)) {
            File f = new File("/data/media/0/Fonts");
            f.mkdirs();
            return f;
        }
        return dirFor(to);
    }

    // -- multipart upload -------------------------------------------------------------------------------------------

    /** Read and drop a small refused request body first: closing with unread data makes the browser see a reset, not our answer. */
    private static void drain(InputStream in, long n) {
        if (n <= 0 || n > 8L * 1024 * 1024) return;
        try { byte[] b = new byte[65536]; while (n > 0) { int k = in.read(b, 0, (int) Math.min(b.length, n)); if (k < 0) break; n -= k; } } catch (IOException ignored) { }
    }

    private void upload(Req r, InputStream in, OutputStream out) throws Exception {
        String ct = r.h.get("content-type");
        if (ct == null || !ct.toLowerCase(Locale.US).startsWith("multipart/form-data") || ct.indexOf("boundary=") < 0) { json(out, 200, obj("ok", false, "msg", "需要 multipart 上传")); return; }
        String boundary = ct.substring(ct.indexOf("boundary=") + 9).trim();
        int semi = boundary.indexOf(';');
        if (semi >= 0) boundary = boundary.substring(0, semi).trim();
        if (boundary.startsWith("\"") && boundary.length() >= 2 && boundary.indexOf('"', 1) > 0) {
            boundary = boundary.substring(1, boundary.indexOf('"', 1));
        }
        String to = r.q.containsKey("to") ? r.q.get("to") : "books";
        // 文件管理里的“上传到当前文件夹”：原样放进那个文件夹（APK 也只是保存，不安装）
        File folder = null;
        if ("dir".equals(to)) {
            String[] why = new String[1];
            folder = WebAdmin.uploadDir(r.q.get("root"), r.q.get("path"), why);
            if (folder == null) { drain(in, r.length); json(out, 200, obj("ok", false, "msg", why[0])); return; }
        } else if ("gallery".equals(to)) {
            // 桌面的壁纸图库（/sdcard/VeraDroid/wallpaper，Theme.USER_WALL）：只收图片
            folder = new File(Theme.USER_WALL);
            folder.mkdirs();
            folder.setReadable(true, false); folder.setWritable(true, false); folder.setExecutable(true, false);
        }
        // 先看空间：不能把 Kobo 写满（Android 和 Kobo 共用这块存储，写满了两边都会出问题）
        if (r.length < 0) { json(out, 411, obj("ok", false, "msg", "需要 Content-Length")); return; }
        File space = folder != null ? folder : "kindle".equals(to) ? new File(KINDLE) : new File("/data");
        if (r.length > space.getUsableSpace() - 64L * 1024 * 1024) { json(out, 413, obj("ok", false, "msg", "空间不够：剩余 " + (space.getUsableSpace() >> 20) + " MB（至少要留 64 MB）")); return; }
        JSONArray results = new JSONArray();
        boolean allOk = true;
        Multipart mp = new Multipart(in, boundary, r.length);
        Multipart.Part part;
        while ((part = mp.next()) != null) {
            if (part.filename == null || part.filename.length() == 0) { mp.skip(); continue; }
            if (isScript(cleanName(part.filename))) {
                mp.skip();
                allOk = false;
                results.put(obj("ok", false, "name", part.filename, "msg", "不支持上传脚本文件"));
                continue;
            }
            if ("gallery".equals(to) && !cleanName(part.filename).toLowerCase(Locale.US).matches(".*\\.(jpe?g|png|webp)")) {
                mp.skip();
                allOk = false;
                results.put(obj("ok", false, "name", part.filename, "msg", "壁纸图库只收 jpg / png / webp 图片"));
                continue;
            }
            Task t = newTask("upload", part.filename);
            // 主题文件（壁纸 / 图标 / statusbar.json / .zip 主题包）先放到暂存目录，再交给 Theme 导入
            File dir = folder != null ? folder : "theme".equals(to) ? tmpDir() : targetDir(part.filename, to);
            String resultName = publishName(part.filename);
            t.total = -1;
            File part0 = null;
            FileOutputStream fo;
            String libId = null;
            try {
                part0 = transferTemp(dir);
                fo = new FileOutputStream(part0);
            } catch (IOException e) {
                if (part0 != null) part0.delete();
                String m = String.valueOf(e.getMessage());
                if (m.contains("Required key not available") && isKindleRoot(dir)) {
                    byte[] rb = new byte[16];
                    rnd.nextBytes(rb);
                    libId = HostReq.hex(rb);
                    File ld = new File(ctx.getFilesDir(), "libput");
                    ld.mkdirs();
                    try { android.system.Os.chmod(ld.getPath(), 0700); } catch (Throwable ignored) { }
                    part0 = new File(ld, libId + ".part");
                    fo = new FileOutputStream(part0);
                } else {
                    t.state = "error";
                    t.msg = m.contains("Required key not available")
                        ? "这台 Kobo 的书库是加密的，这个文件夹写不进去（书请放到书库最外层，或用数据线拷）"
                        : "不能写入：" + m;
                    mp.skip();
                    allOk = false;
                    results.put(obj("ok", false, "name", part.filename, "task", t.id, "state", t.state, "msg", t.msg));
                    continue;
                }
            }
            try (FileOutputStream destStream = fo) {
                t.done = mp.copyTo(destStream, t);
            } catch (IOException e) {
                part0.delete();
                t.state = "error"; t.msg = "上传中断";
                results.put(obj("ok", false, "name", part.filename, "task", t.id, "state", t.state, "msg", t.msg));
                json(out, 200, obj("ok", false, "msg", t.msg, "results", results));
                return;
            }
            try {
                if (libId != null) {
                    java.util.Map<String, String> kv = HostReq.kv(HostReq.run(ctx, "libput", libId, resultName, 600000));
                    if ("1".equals(kv.get("ok"))) { received++; t.state = "done"; t.msg = "已由宿主写进加密的 Kobo 书库：" + kv.get("name"); }
                    else { t.state = "error"; t.msg = "写进加密的 Kobo 书库失败（" + (kv.isEmpty() ? "宿主没有回应" : kv.get("error")) + "）"; }
                    if (kv.containsKey("name")) resultName = kv.get("name");
                } else {
                    File dest = publish(part0, dir, part.filename);
                    resultName = dest.getName();
                    if ("theme".equals(to)) {
                        received++;
                        t.msg = Theme.importFile(dest);
                        t.state = t.msg.startsWith("导入失败") || t.msg.startsWith("不认识") || t.msg.contains("没有可用") ? "error" : "done";
                    } else if (folder != null) { received++; t.state = "done"; t.msg = "已保存到 " + resultName; }
                    else afterFile(dest, t);
                }
            } catch (IOException e) {
                t.state = "error"; t.msg = e.getMessage();
            } finally {
                part0.delete();
            }
            boolean ok = !"error".equals(t.state);
            allOk &= ok;
            results.put(obj("ok", ok, "name", resultName, "task", t.id, "state", t.state, "msg", t.msg));
        }
        json(out, 200, obj("ok", allOk, "results", results));
    }

    /** Reads multipart/form-data from a stream, one part at a time, without keeping a file in memory. */
    static final class Multipart {
        static final class Part { String name, filename; }

        private final InputStream in;
        private final byte[] delim;
        private byte[] buf = new byte[1 << 16];
        private int pos, lim;
        private boolean first = true, done;
        private long remaining;

        Multipart(InputStream in, String boundary, long length) throws IOException {
            this.in = in;
            this.delim = ("\r\n--" + boundary).getBytes("ISO-8859-1");
            this.remaining = length;
            // pretend the body is preceded by CRLF so the first boundary matches the same way as the others
            System.arraycopy("\r\n".getBytes(), 0, buf, 0, 2);
            lim = 2;
        }

        private boolean fill() throws IOException {
            if (pos > 0) { System.arraycopy(buf, pos, buf, 0, lim - pos); lim -= pos; pos = 0; }
            if (lim >= buf.length) return true;
            int want = buf.length - lim;
            if (remaining >= 0 && remaining < want) want = (int) remaining;
            if (want <= 0) return false;
            int n = in.read(buf, lim, want);
            if (n <= 0) return false;
            lim += n;
            if (remaining >= 0) remaining -= n;
            return true;
        }

        private int indexOfDelim() {
            outer:
            for (int i = pos; i + delim.length <= lim; i++) {
                for (int j = 0; j < delim.length; j++) if (buf[i + j] != delim[j]) continue outer;
                return i;
            }
            return -1;
        }

        Part next() throws IOException {
            if (done) return null;
            // find the boundary that starts this part
            while (true) {
                int i = indexOfDelim();
                if (i >= 0) { pos = i + delim.length; break; }
                if (lim - pos > delim.length) pos = lim - delim.length;
                if (!fill()) { done = true; return null; }
            }
            while (lim - pos < 2) if (!fill()) { done = true; return null; }
            if (buf[pos] == '-' && buf[pos + 1] == '-') { done = true; return null; }
            pos += 2;   // CRLF after the boundary
            // headers until a blank line
            ByteArrayOutputStream hb = new ByteArrayOutputStream();
            while (true) {
                int end = -1;
                for (int i = pos; i + 3 < lim; i++) if (buf[i] == '\r' && buf[i + 1] == '\n' && buf[i + 2] == '\r' && buf[i + 3] == '\n') { end = i; break; }
                if (end >= 0) { hb.write(buf, pos, end - pos); pos = end + 4; break; }
                if (lim - pos > 16384) throw new IOException("part header too large");
                if (!fill()) throw new IOException("eof in headers");
            }
            Part p = new Part();
            String head = hb.toString("UTF-8");
            for (String line : head.split("\r\n")) {
                if (line.toLowerCase(Locale.US).startsWith("content-disposition")) {
                    p.name = attr(line, "name");
                    p.filename = attr(line, "filename");
                }
            }
            return p;
        }

        private static String attr(String line, String key) {
            int i = 0;
            String lower = line.toLowerCase(Locale.US);
            while ((i = lower.indexOf(key + "=\"", i)) >= 0) {
                if (i == 0 || lower.charAt(i - 1) == ' ' || lower.charAt(i - 1) == ';') {
                    int s = i + key.length() + 2, e = line.indexOf('"', s);
                    return e > s ? line.substring(s, e) : "";
                }
                i++;
            }
            return null;
        }

        void skip() throws IOException { copyTo(null, null); }

        /** Copy the current part's content up to (not including) the next boundary. Returns the number of bytes. */
        long copyTo(OutputStream o, Task t) throws IOException {
            long total = 0;
            while (true) {
                int i = indexOfDelim();
                if (i >= 0) {
                    if (o != null) o.write(buf, pos, i - pos);
                    total += i - pos;
                    pos = i;   // leave the boundary for next()
                    return total;
                }
                int safe = lim - pos - (delim.length - 1);
                if (safe > 0) {
                    if (o != null) o.write(buf, pos, safe);
                    total += safe;
                    pos += safe;
                    if (t != null) t.done = total;
                }
                if (!fill()) throw new IOException("eof in part");
            }
        }
    }

    // ------------------------------------------------------------------ direct links

    private JSONObject importLink(final String url, final String to) {
        final Task t = newTask("download", url.length() > 60 ? url.substring(0, 60) + "…" : url);
        try {
            linkPool.execute(new Runnable() {
                @Override public void run() {
                    try {
                        File f = Cloud.download(url, null, tmpDir(), null, progress(t));
                        finishDownload(f, to, t);
                    } catch (Exception e) { t.state = "error"; t.msg = String.valueOf(e.getMessage()); }
                }
            });
        } catch (RejectedExecutionException e) {
            t.state = "error";
            t.msg = "下载任务太多（最多排队 32 个），请稍后再试";
            return obj("ok", false, "msg", t.msg, "task", t.id);
        }
        return obj("ok", true, "task", t.id);
    }

    private Cloud.Progress progress(final Task t) {
        return new Cloud.Progress() { @Override public void update(long done, long total) { t.done = done; t.total = total; } };
    }

    /** A download lands in TMP first; move it to the target folder (fonts -> Fonts, books -> Books/Kindle, apk stays and is installed). */
    private void finishDownload(File f, String to, Task t) throws IOException {
        t.name = f.getName();
        if (isApk(f.getName())) {
            afterFile(f, t);
            return;
        }
        File dir = targetDir(f.getName(), to);
        File copy = null;
        try {
            if (!dir.isDirectory() && !dir.mkdirs() && !dir.isDirectory())
                throw new IOException("不能创建目录：" + dir);
            File dest;
            try {
                dest = publish(f, dir, f.getName());
            } catch (IOException moveError) {
                // Kobo Onboard and Android storage may be different filesystems.
                if (f.length() > dir.getUsableSpace() - SPACE_RESERVE)
                    throw new IOException("空间不够（至少要留 64 MB）");
                copy = transferTemp(dir);
                try (InputStream in = new java.io.FileInputStream(f); FileOutputStream out = new FileOutputStream(copy)) {
                    byte[] buf = new byte[65536];
                    int n;
                    while ((n = in.read(buf)) > 0) {
                        if (n > dir.getUsableSpace() - SPACE_RESERVE)
                            throw new IOException("空间不够（至少要留 64 MB）");
                        out.write(buf, 0, n);
                    }
                }
                dest = publish(copy, dir, f.getName());
            }
            t.name = dest.getName();
            afterFile(dest, t);
        } finally {
            if (copy != null) copy.delete();
            f.delete();
        }
    }
}
