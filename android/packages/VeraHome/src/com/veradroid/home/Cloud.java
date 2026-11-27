// SPDX-License-Identifier: GPL-3.0-or-later
package com.veradroid.home;

import java.io.BufferedInputStream;
import java.io.File;
import java.io.FileOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.lang.reflect.InvocationHandler;
import java.lang.reflect.Method;
import java.lang.reflect.Proxy;
import java.net.HttpURLConnection;
import java.net.InetAddress;
import java.net.URL;
import java.net.URLDecoder;
import java.net.UnknownHostException;
import java.util.Locale;
import java.util.Map;

/** Generic HTTP download used by the transfer page's "paste a link" box. No cloud accounts. */
final class Cloud {
    private Cloud() { }

    interface Progress { void update(long done, long total); }

    private static final long MAX_BYTES = 512L << 20;
    private static final long RESERVE_BYTES = 64L << 20;
    private static final int MAX_REDIRECTS = 5;

    private static boolean publicAddress(InetAddress ip) {
        if (ip.isAnyLocalAddress() || ip.isLoopbackAddress() || ip.isLinkLocalAddress()
                || ip.isSiteLocalAddress() || ip.isMulticastAddress()) return false;
        byte[] addr = ip.getAddress();
        int first = addr[0] & 0xff, second = addr[1] & 0xff;
        if (addr.length == 4) {
            return first != 0 && first != 10 && first != 127 && first < 224
                && !(first == 100 && second >= 64 && second <= 127)
                && !(first == 169 && second == 254)
                && !(first == 172 && second >= 16 && second <= 31)
                && !(first == 192 && second == 168);
        }
        // Only global unicast. Excludes unique-local, mapped, link-local and unspecified.
        return addr.length == 16 && (first & 0xe0) == 0x20;
    }

    private static HttpURLConnection open(URL url, Map<String, String> headers) throws Exception {
        String scheme = url.getProtocol();
        if (!("http".equals(scheme) || "https".equals(scheme)) || url.getHost().isEmpty() || url.getUserInfo() != null)
            throw new IOException("只支持公开的 HTTP 或 HTTPS 链接");
        final String host = dnsName(url.getHost());
        final InetAddress[] addresses = InetAddress.getAllByName(host);
        for (InetAddress ip : addresses) {
            if (!publicAddress(ip)) throw new IOException("链接指向本机或局域网");
        }

        // Android 7.1's platform HTTP client accepts a per-client DNS resolver.
        // Pin connections to the checked answers while retaining the URL hostname
        // for Host, TLS SNI and certificate verification. Store uses its own client.
        boolean tls = "https".equals(scheme);
        String platform = "com.android.okhttp.";
        Class<?> handler = Class.forName(platform + (tls ? "HttpsHandler" : "HttpHandler"));
        Object factory = handler.getMethod(tls ? "createHttpsOkUrlFactory" : "createHttpOkUrlFactory", java.net.Proxy.class)
            .invoke(null, java.net.Proxy.NO_PROXY);
        Class<?> factoryClass = Class.forName(platform + "OkUrlFactory");
        Class<?> clientClass = Class.forName(platform + "OkHttpClient");
        Object client = factoryClass.getMethod("client").invoke(factory);
        Class<?> networkClass = Class.forName(platform + "internal.Network");
        Object network = Proxy.newProxyInstance(Cloud.class.getClassLoader(), new Class<?>[]{networkClass}, new InvocationHandler() {
            @Override public Object invoke(Object proxy, Method method, Object[] args) throws UnknownHostException {
                String op = method.getName();
                if (op.equals("resolveInetAddresses") && host.equalsIgnoreCase(dnsName((String) args[0])))
                    return addresses.clone();
                if (op.equals("equals")) return proxy == args[0];
                if (op.equals("hashCode")) return System.identityHashCode(proxy);
                if (op.equals("toString")) return "VeraDroid link-import DNS";
                throw new UnknownHostException(host);
            }
        });
        Class<?> internal = Class.forName(platform + "internal.Internal");
        internal.getMethod("setNetwork", clientClass, networkClass)
            .invoke(internal.getField("instance").get(null), client, network);
        Class<?> poolClass = Class.forName(platform + "ConnectionPool");
        clientClass.getMethod("setConnectionPool", poolClass)
            .invoke(client, poolClass.getConstructor(int.class, long.class).newInstance(0, 1000L));
        HttpURLConnection h = (HttpURLConnection) factoryClass.getMethod("open", URL.class).invoke(factory, url);
        h.setUseCaches(false);
        h.setInstanceFollowRedirects(false);
        h.setConnectTimeout(20000);
        h.setReadTimeout(40000);
        h.setRequestMethod("GET");
        h.setRequestProperty("User-Agent", "Mozilla/5.0 (Linux; Android 7.1.1) VeraDroid");
        h.setRequestProperty("Connection", "close");
        if (headers != null) for (Map.Entry<String, String> e : headers.entrySet())
            h.setRequestProperty(e.getKey(), e.getValue());
        return h;
    }

    private static String dnsName(String host) {
        if (host.startsWith("[") && host.endsWith("]")) return host.substring(1, host.length() - 1);
        return host.indexOf(':') >= 0 ? host : java.net.IDN.toASCII(host);
    }

    /** Download to a temporary file and publish only after EOF. */
    static File download(String url, Map<String, String> headers, File dir, String nameHint, Progress p) throws Exception {
        URL cur = new URL(url);
        for (int hop = 0; ; hop++) {
            HttpURLConnection h = open(cur, headers);
            File temp = null;
            try {
                int code = h.getResponseCode();
                String location = h.getHeaderField("Location");
                if ((code == 301 || code == 302 || code == 303 || code == 307 || code == 308) && location != null) {
                    if (hop == MAX_REDIRECTS) throw new IOException("重定向太多次");
                    URL next = new URL(cur, location);
                    if (!next.getHost().equalsIgnoreCase(cur.getHost()) || next.getPort() != cur.getPort()
                            || !next.getProtocol().equals(cur.getProtocol())) headers = null;
                    cur = next;
                    continue;
                }
                if (code != 200) throw new IOException("HTTP " + code);
                String type = h.getContentType() == null ? "" : h.getContentType().toLowerCase(Locale.US);
                String name = nameFrom(h.getHeaderField("Content-Disposition"), nameHint, cur.toString());
                if (type.startsWith("text/html") && !name.toLowerCase(Locale.US).endsWith(".html"))
                    throw new IOException("对方返回的是网页，不是文件（链接可能没有公开，或需要登录）");
                temp = Transfer.transferTemp(dir);
                long total = -1, done = 0;
                try { total = Long.parseLong(h.getHeaderField("Content-Length")); }
                catch (NumberFormatException ignored) { }
                checkSpace(Math.max(0, total), temp, done);
                try (InputStream in = new BufferedInputStream(h.getInputStream(), 65536);
                     FileOutputStream out = new FileOutputStream(temp)) {
                    byte[] buf = new byte[65536];
                    int n;
                    while ((n = in.read(buf)) > 0) {
                        checkSpace(n, temp, done);
                        out.write(buf, 0, n);
                        done += n;
                        if (p != null) p.update(done, total);
                    }
                }
                if (total >= 0 && done != total) throw new IOException("下载中断");
                return Transfer.publish(temp, dir, name);
            } finally {
                if (temp != null) temp.delete();
                h.disconnect();
            }
        }
    }

    private static void checkSpace(long bytes, File temp, long done) throws IOException {
        if (bytes > MAX_BYTES - done) throw new IOException("文件超过 512 MB");
        if (bytes > temp.getUsableSpace() - RESERVE_BYTES) throw new IOException("空间不够（至少要留 64 MB）");
    }

    private static String nameFrom(String disposition, String hint, String url) {
        try {
            if (disposition != null) {
                int i = disposition.toLowerCase().indexOf("filename*=");
                if (i >= 0) {
                    String v = disposition.substring(i + 10).split(";")[0].trim();
                    int q = v.indexOf("''");
                    if (q >= 0) v = v.substring(q + 2);
                    return Transfer.cleanName(URLDecoder.decode(v.replace("\"", ""), "UTF-8"));
                }
                i = disposition.toLowerCase().indexOf("filename=");
                if (i >= 0) {
                    String v = disposition.substring(i + 9).split(";")[0].trim().replace("\"", "");
                    return Transfer.cleanName(new String(v.getBytes("ISO-8859-1"), "UTF-8"));
                }
            }
        } catch (Exception ignored) { }
        if (hint != null && hint.length() > 0) return Transfer.cleanName(hint);
        try {
            String path = new URL(url).getPath();
            String last = path.substring(path.lastIndexOf('/') + 1);
            if (last.length() > 0) return Transfer.cleanName(URLDecoder.decode(last, "UTF-8"));
        } catch (Exception ignored) { }
        return "download-" + System.currentTimeMillis();
    }
}
