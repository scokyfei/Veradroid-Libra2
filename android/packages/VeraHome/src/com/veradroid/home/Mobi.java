package com.veradroid.home;

import java.io.ByteArrayOutputStream;
import java.io.File;
import java.io.RandomAccessFile;
import java.nio.charset.Charset;
import java.util.ArrayList;
import java.util.List;
import java.util.Locale;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

/**
 * 内置阅读器的 MOBI / AZW3 / AZW / PRC（没有 DRM 的）：纯 Java，不用 Android 类（tests-jvm 里直接跑）。
 *
 * 文件是 PalmDB：第 0 条记录是头（PalmDOC + MOBI + EXTH），后面是压缩过的正文记录，再后面是图片等资源。
 * 正文解压（PalmDOC LZ77 或 HUFF/CDIC）以后是 HTML：
 *  - 老格式（MOBI 6）：一整个 HTML，章节之间是 &lt;mbp:pagebreak/&gt;，图片写成 &lt;img recindex="00001"&gt;（第一张图片记录起算，从 1 开始）；
 *  - KF8（AZW3，以及 .mobi 合订本里的后半本）：每个“文件”的骨架后面紧跟着它的正文片段，图片写成 src="kindle:embed:000A"（32 进制，从 1 开始）。
 *    骨架里正文插入点前后几乎只有 &lt;html&gt;&lt;head&gt;&lt;body&gt; 这些空壳，按顺序去掉标签以后文字的先后不变，所以这里不重排片段。
 *    正文之外的 CSS / SVG 流（FDST 表）不读。
 * 每一段 HTML 交给 Epub.parseChapter（和 EPUB 同一套文字 / 标题 / 插图处理），图片的“文件名”是 mobirec:&lt;记录号&gt;（Epub.readBytes 认）。
 * 合订本（.mobi 里同时有 MOBI 6 和 KF8）读前半本 MOBI 6：两半的文字一样，MOBI 6 的结构更简单。
 */
final class Mobi {
    private Mobi() { }

    static final String REC = "mobirec:";

    static boolean isMobi(String name) {
        String n = name.toLowerCase(Locale.US);
        return n.endsWith(".mobi") || n.endsWith(".azw3") || n.endsWith(".azw") || n.endsWith(".prc");
    }

    /** 只读需要的记录，不把整本书读进内存。 */
    private static final class Pdb {
        final RandomAccessFile f;
        final long[] off;
        Pdb(File file) throws Exception {
            f = new RandomAccessFile(file, "r");
            try {
                byte[] h = new byte[78];
                f.readFully(h);
                String type = new String(h, 60, 8, "ISO-8859-1");
                if (!type.equals("BOOKMOBI") && !type.equals("TEXtREAd")) throw new Exception("不是 MOBI 文件（" + type.trim() + "）");
                int n = u16(h, 76);
                off = new long[n + 1];
                byte[] t = new byte[n * 8];
                f.readFully(t);
                for (int i = 0; i < n; i++) off[i] = u32(t, i * 8);
                off[n] = f.length();
            } catch (Exception | Error e) {   // a truncated file must not leak the descriptor (the constructor throws, no caller holds it)
                try { f.close(); } catch (Exception ignored) { }
                throw e;
            }
        }
        int count() { return off.length - 1; }
        byte[] rec(int i) throws Exception { return rec(i, 64 * 1024 * 1024); }
        byte[] rec(int i, int maxBytes) throws Exception {
            if (i < 0 || i >= count() || maxBytes < 0) return null;
            long a = off[i], b = off[i + 1], flen = f.length();
            if (a < 0 || b < a || b > flen || b - a > maxBytes) return null;
            byte[] d = new byte[(int) (b - a)];
            f.seek(a);
            f.readFully(d);
            return d;
        }
        void close() { try { f.close(); } catch (Exception ignored) { } }
    }

    static int u16(byte[] b, int o) { return (b[o] & 0xff) << 8 | (b[o + 1] & 0xff); }
    static long u32(byte[] b, int o) { return ((long) (b[o] & 0xff) << 24) | (b[o + 1] & 0xff) << 16 | (b[o + 2] & 0xff) << 8 | (b[o + 3] & 0xff); }

    /** 书的头：从第 hdr 条记录读（合订本的 KF8 半本有自己的第 0 条）。 */
    private static final class Head {
        int base;              // 这半本的第 0 条记录在整个文件里的编号
        int compression, textRecords, encryption, encoding, version;
        long textLength;
        int firstImage = -1, huffRec = -1, huffCount, extraFlags, fdst = -1;
        String title;
        int kf8Boundary = -1;
        int coverOff = -1;     // EXTH 201：封面是第几张图片（从第一张图片记录起算，从 0 开始）
        /** KF8 FDST 表里非正文流（CSS / SVG 等小切片，不保留整块正文） */
        byte[][] flowData;
    }

    private static Head head(Pdb p, int base) throws Exception {
        byte[] r = p.rec(base);
        if (r == null || r.length < 16) throw new Exception("MOBI 头读不到");
        Head h = new Head();
        h.base = base;
        h.compression = u16(r, 0);
        h.textLength = u32(r, 4);
        h.textRecords = u16(r, 8);
        h.encryption = u16(r, 12);
        h.encoding = 1252;
        if (r.length >= 0x84 && r[16] == 'M' && r[17] == 'O' && r[18] == 'B' && r[19] == 'I') {
            long hl = u32(r, 20);
            h.encoding = (int) u32(r, 28);
            h.version = (int) u32(r, 0x24);
            long fi = u32(r, 0x6C); if (fi != 0xFFFFFFFFL && fi > 0) h.firstImage = (int) fi;
            long hr = u32(r, 0x70); if (hr != 0xFFFFFFFFL && hr > 0) { h.huffRec = (int) hr; h.huffCount = (int) u32(r, 0x74); }
            if (hl >= 0xE4 && r.length >= 0xF4) h.extraFlags = u16(r, 0xF2);
            if (h.version >= 8 && r.length >= 0xC4) { long fd = u32(r, 0xC0); if (fd != 0xFFFFFFFFL && fd > 0) h.fdst = (int) fd; }
            long no = u32(r, 0x54), nl = u32(r, 0x58);
            if (no > 0 && nl > 0 && no + nl <= r.length) h.title = new String(r, (int) no, (int) nl, cs(h.encoding));
            // EXTH：121 = 合订本里 KF8 半本从第几条记录开始；503 = 书名
            if ((u32(r, 0x80) & 0x40) != 0 && hl <= r.length - 28) {
                int e = (int) (16 + hl);
                if (r[e] == 'E' && r[e + 1] == 'X' && r[e + 2] == 'T' && r[e + 3] == 'H') {
                    long n = u32(r, e + 8);
                    int q = e + 12;
                    for (long k = 0; k < n && q + 8 <= r.length; k++) {
                        int type = (int) u32(r, q);
                        long len = u32(r, q + 4);
                        if (len < 8 || q + len > r.length) break;
                        if (type == 121 && len >= 12) { long b = u32(r, q + 8); if (b != 0xFFFFFFFFL) h.kf8Boundary = (int) b; }
                        if (type == 503 && len > 8) h.title = new String(r, q + 8, (int) len - 8, cs(h.encoding));
                        if (type == 201 && len >= 12) { long c = u32(r, q + 8); if (c != 0xFFFFFFFFL) h.coverOff = (int) c; }
                        q += (int) len;
                    }
                }
            }
        }
        return h;
    }

    private static Charset cs(int enc) { return Charset.forName(enc == 65001 ? "UTF-8" : "windows-1252"); }

    /** 整本：章节 + 目录（按正文里的标题生成，和没有目录的 EPUB 一样）。 */
    static Epub.Book load(File f) throws Exception {
        Pdb p = new Pdb(f);
        try {
            Head h = head(p, 0);
            if (h.encryption != 0) throw new Exception("这本书有 DRM 加密（多半是从亚马逊买的），内置阅读器打不开。没有加密的 MOBI / AZW3 可以直接读");
            if (h.version < 8 && h.kf8Boundary > 0) {
                // 合订本：MOBI 6 那半本读不出来（极少见）时退到 KF8
                try { return build(p, h, f); } catch (Exception e6) { return build(p, head(p, h.kf8Boundary), f); }
            }
            return build(p, h, f);
        } finally { p.close(); }
    }

    private static final int MAX_COVER_BYTES = 8 * 1024 * 1024;
    private static final int MAX_RESOURCE_BYTES = 24 * 1024 * 1024;
    private static final int MAX_TEXT_BYTES = 20 * 1024 * 1024;

    private static Epub.Book build(Pdb p, Head h, File f) throws Exception {
        byte[] raw = text(p, h);
        String html = new String(raw, cs(h.encoding));
        raw = null;
        boolean kf8 = h.version >= 8;
        List<String> parts = split(html, kf8);
        html = null;
        Epub.Book book = new Epub.Book();
        long total = 0;
        int k = 0;
        for (int idx = 0; idx < parts.size(); idx++) {
            String part = parts.get(idx);
            parts.set(idx, null);
            part = images(part, h, kf8);
            Epub.Chapter c = Epub.parseChapter(part, String.format(Locale.US, "part%04d.html", k++));
            part = null;
            if (c.text.trim().length() == 0 && c.imgs.isEmpty()) continue;
            if (total + c.text.length() > Epub.MAX_CHARS && !book.chapters.isEmpty()) { book.truncated = true; break; }
            total += c.text.length();
            c.title = "";
            book.chapters.add(c);
        }
        h.flowData = null;
        if (book.chapters.isEmpty()) throw new Exception("这本 MOBI 里没有读得出来的文字");
        List<String> titles = new ArrayList<String>();
        for (int i = 0; i < book.chapters.size(); i++) titles.add("");
        Epub.nameTitles(book.chapters, titles, h.title);
        Epub.buildToc(book, null, null);
        return book;
    }

    /** 封面图片的原始字节（EXTH 201）；没有返回 null。 */
    static byte[] cover(File f, int maxBytes) {
        int limit = Math.min(maxBytes, MAX_COVER_BYTES);
        if (limit <= 0) return null;
        Pdb p = null;
        try {
            p = new Pdb(f);
            Head h = head(p, 0);
            if (h.coverOff < 0 || h.firstImage < 0) return null;
            return p.rec(h.firstImage + h.coverOff, limit);
        } catch (Throwable t) { return null; }
        finally { if (p != null) p.close(); }
    }

    static String title(File f) {
        Pdb p = null;
        try { p = new Pdb(f); Head h = head(p, 0); return h.title; }
        catch (Throwable t) { return null; }
        finally { if (p != null) p.close(); }
    }

    private static final Pattern P_PAGEBREAK = Pattern.compile("(?i)<mbp:pagebreak[^>]*>");
    private static final Pattern P_HTMLSTART = Pattern.compile("(?i)<html[\\s>]");

    /** 切成章节：MOBI 6 按 mbp:pagebreak，KF8 按每个文件的 &lt;html&gt;。太碎的（一章不到 2000 字）合到后一章里，免得目录全是一句话的“章节”。 */
    static List<String> split(String html, boolean kf8) {
        List<String> out = new ArrayList<String>();
        Matcher m = (kf8 ? P_HTMLSTART : P_PAGEBREAK).matcher(html);
        int last = 0;
        StringBuilder cur = new StringBuilder();
        while (m.find()) {
            int at = m.start();
            if (at > last) cur.append(html, last, at);
            last = kf8 ? at : m.end();
            if (cur.length() >= 2000 || cur.indexOf("<img") >= 0 && cur.length() > 0) { out.add(cur.toString()); cur.setLength(0); }
        }
        cur.append(html, last, html.length());
        if (cur.length() > 0) out.add(cur.toString());
        return out;
    }

    private static final Pattern P_RECINDEX = Pattern.compile("(?i)recindex\\s*=\\s*[\"']?(\\d+)[\"']?");
    private static final Pattern P_EMBED = Pattern.compile("(?i)kindle:embed:([0-9A-V]+)(\\?[^\"'\\s>]*)?");
    private static final Pattern P_FLOW = Pattern.compile("(?i)kindle:flow:([0-9A-V]+)\\?mime=image/svg");
    private static final Pattern P_IMGTAG = Pattern.compile("(?i)<(img|image)\\b[^>]*>");

    /** 图片地址换成 mobirec:&lt;整个文件里的记录号&gt;（Epub.parseChapter 当成普通的 &lt;img src&gt;）。 */
    static String images(String part, Head h, boolean kf8) {
        if (h.firstImage < 0 || part.indexOf("<img") < 0 && part.indexOf("<IMG") < 0 && part.indexOf("kindle:embed") < 0 && part.indexOf("<image") < 0) return part;
        int first = h.base + h.firstImage;
        StringBuffer sb = new StringBuffer();
        Matcher m = P_IMGTAG.matcher(part);
        while (m.find()) {
            String tag = m.group();
            int rec = -1;
            Matcher r = P_RECINDEX.matcher(tag);
            if (r.find()) { try { rec = first + Integer.parseInt(r.group(1)) - 1; } catch (NumberFormatException ignored) { } }
            else {
                Matcher e = P_EMBED.matcher(tag);
                if (e.find()) { try { rec = first + Integer.parseInt(e.group(1), 32) - 1; } catch (NumberFormatException ignored) { } }
                else {
                    // SVG 流（KF8 的封面页）：取 SVG 里的第一张图
                    Matcher fm = P_FLOW.matcher(tag);
                    if (fm.find() && h.flowData != null) {
                        try {
                            int fi = Integer.parseInt(fm.group(1), 32);
                            if (fi > 0 && fi < h.flowData.length && h.flowData[fi] != null) {
                                Matcher se = P_EMBED.matcher(new String(h.flowData[fi], "ISO-8859-1"));
                                if (se.find()) rec = first + Integer.parseInt(se.group(1), 32) - 1;
                            }
                        } catch (Exception ignored) { }
                    }
                }
            }
            String t = tag;
            if (rec >= 0) {
                // <img src / recindex>，KF8 封面页的 SVG <image xlink:href="kindle:embed:…">
                boolean svg = m.group(1).equalsIgnoreCase("image");
                t = tag.replaceAll("(?i)\\s(src|recindex|hirecindex|lorecindex|xlink:href|href)\\s*=\\s*(\"[^\"]*\"|'[^']*'|[^\\s>]+)", " ");
                t = svg ? t.replaceFirst("(?i)^<image", "<image xlink:href=\"" + REC + rec + "\"")
                        : t.replaceFirst("(?i)^<img", "<img src=\"" + REC + rec + "\"");
            }
            m.appendReplacement(sb, Matcher.quoteReplacement(t));
        }
        m.appendTail(sb);
        return sb.toString();
    }

    /** 一条资源记录（插图）。src = mobirec:&lt;n&gt;。 */
    static byte[] resource(File f, String src, int maxBytes) {
        if (src == null || !src.startsWith(REC)) return null;
        int limit = Math.min(maxBytes, MAX_RESOURCE_BYTES);
        if (limit <= 0) return null;
        Pdb p = null;
        try {
            int n = Integer.parseInt(src.substring(REC.length()));
            p = new Pdb(f);
            return p.rec(n, limit);
        } catch (Throwable t) { return null; }
        finally { if (p != null) p.close(); }
    }

    // ------------------------------------------------------------------ 解压

    static byte[] text(Pdb p, Head h) throws Exception {
        Huff huff = null;
        if (h.compression == 17480) {
            if (h.huffRec < 0) throw new Exception("MOBI 的 HUFF 表找不到");
            huff = new Huff(p.rec(h.base + h.huffRec));
            for (int i = 1; i < h.huffCount; i++) huff.cdic(p.rec(h.base + h.huffRec + i));
        } else if (h.compression != 1 && h.compression != 2) throw new Exception("不认识的 MOBI 压缩方式 " + h.compression);
        ByteArrayOutputStream out = new ByteArrayOutputStream((int) Math.min(Math.max(h.textLength + 16, 4096L), 4L * 1024 * 1024));
        for (int i = 1; i <= h.textRecords; i++) {
            byte[] r = p.rec(h.base + i);
            if (r == null) break;
            int n = r.length - trailing(r, h.extraFlags);
            if (n <= 0) continue;
            byte[] d = h.compression == 2 ? palmdoc(r, n) : h.compression == 1 ? java.util.Arrays.copyOf(r, n) : huff.unpack(r, n);
            int rem = MAX_TEXT_BYTES - out.size();
            if (rem <= 0) break;
            out.write(d, 0, Math.min(d.length, rem));
            if (out.size() >= MAX_TEXT_BYTES) break;
        }
        byte[] all = out.toByteArray();
        out = null;
        // KF8：正文之后还有 CSS / SVG 等流（FDST 表），正文只要第一条；仅保留非正文小切片（不驻留整块 all）
        if (h.fdst > 0) {
            byte[] fd = p.rec(h.base + h.fdst);
            if (fd != null && fd.length >= 20 && fd[0] == 'F' && fd[1] == 'D' && fd[2] == 'S' && fd[3] == 'T' && u32(fd, 8) >= 1) {
                long atL = u32(fd, 4);
                if (atL >= 12 && atL < fd.length) {
                    int cnt = (int) Math.min(u32(fd, 8), 4096), at = (int) atL;
                    byte[][] flowData = new byte[cnt][];
                    long kept = 0, end = 0;
                    for (int i = 0; i < cnt && at + i * 8 + 8 <= fd.length; i++) {
                        long a = u32(fd, at + i * 8), b = u32(fd, at + i * 8 + 4);
                        if (i == 0) { end = b; continue; }
                        long be = Math.min(b, all.length);
                        if (a >= 0 && be > a && be - a < 1024 * 1024 && kept + (be - a) <= 2 * 1024 * 1024) {
                            flowData[i] = java.util.Arrays.copyOfRange(all, (int) a, (int) be);
                            kept += (be - a);
                        }
                    }
                    h.flowData = flowData;
                    if (end > 0 && end < all.length) all = java.util.Arrays.copyOf(all, (int) end);
                }
            }
        } else if (h.textLength > 0 && h.textLength < all.length) all = java.util.Arrays.copyOf(all, (int) h.textLength);
        return all;
    }

    /** 每条正文记录末尾的附加数据（多字节字符补齐、索引）有多长，按 MOBI 头的 extra data flags。 */
    static int trailing(byte[] r, int flags) {
        int size = r.length, num = 0;
        for (int fl = flags >> 1; fl != 0; fl >>= 1) {
            if ((fl & 1) != 0) {
                int ptr = size - num, bit = 0, v = 0;
                while (ptr > 0) {
                    int b = r[ptr - 1] & 0xff;
                    v |= (b & 0x7f) << bit;
                    bit += 7; ptr--;
                    if ((b & 0x80) != 0 || bit >= 28) break;
                }
                num += v;
            }
        }
        if ((flags & 1) != 0 && size - num - 1 >= 0) num += (r[size - num - 1] & 3) + 1;
        return Math.max(0, Math.min(size, num));
    }

    private static final int MAX_PALMDOC_OUT = 4 * 1024 * 1024;

    /** PalmDOC（LZ77 变体）。 */
    static byte[] palmdoc(byte[] in, int len) {
        if (len <= 0) return new byte[0];
        if (len > in.length) len = in.length;
        int initCap = (int) Math.min(Math.max(4096L, (long) len * 4), 65536L);
        byte[] buf = new byte[initCap];
        int n = 0, i = 0;
        while (i < len && n < MAX_PALMDOC_OUT) {
            int c = in[i++] & 0xff;
            if (n + 16 > buf.length) {
                int next = Math.min(buf.length * 2, MAX_PALMDOC_OUT + 16);
                if (next <= buf.length) break;
                buf = java.util.Arrays.copyOf(buf, next);
            }
            if (c >= 1 && c <= 8) {
                for (int k = 0; k < c && i < len && n < MAX_PALMDOC_OUT; k++) buf[n++] = in[i++];
            } else if (c < 0x80) {
                buf[n++] = (byte) c;
            } else if (c >= 0xC0) {
                buf[n++] = ' ';
                buf[n++] = (byte) (c ^ 0x80);
            } else {
                if (i >= len) break;
                int c2 = in[i++] & 0xff;
                int x = (c << 8) | c2;
                int dist = (x >> 3) & 0x7FF, cnt = (x & 7) + 3;
                if (dist == 0 || dist > n) continue;
                for (int k = 0; k < cnt && n < MAX_PALMDOC_OUT; k++) { buf[n] = buf[n - dist]; n++; }
            }
        }
        return java.util.Arrays.copyOf(buf, n);
    }

    /** HUFF/CDIC（kindlegen -c2 的压缩）。 */
    static final class Huff {
        private static final int MAX_HUFF_OUT = 2 * 1024 * 1024;
        private static final int MAX_DICT_EXPAND = 16 * 1024 * 1024;
        final long[][] dict1 = new long[256][];   // {codelen, term, maxcode}
        final long[] mincode = new long[33], maxcode = new long[33];
        final List<byte[]> dict = new ArrayList<byte[]>();
        final List<Boolean> done = new ArrayList<Boolean>();
        private long dictExpanded = 0;

        Huff(byte[] h) throws Exception {
            if (h == null || h.length < 24 || h[0] != 'H' || h[1] != 'U' || h[2] != 'F' || h[3] != 'F') throw new Exception("MOBI 的 HUFF 表坏了");
            long off1L = u32(h, 8), off2L = u32(h, 12);
            if (off1L < 24 || off1L + 256L * 4 > h.length || off2L < 24 || off2L + 32L * 8 > h.length) throw new Exception("MOBI 的 HUFF 表坏了");
            int off1 = (int) off1L, off2 = (int) off2L;
            for (int i = 0; i < 256; i++) {
                long v = u32(h, off1 + i * 4);
                long codelen = v & 0x1F, term = v & 0x80, max = v >>> 8;
                if (codelen == 0) throw new Exception("MOBI 的 HUFF 表坏了");   // a 0-bit code consumed nothing: unpack() looped forever
                max = ((max + 1) << (32 - codelen)) - 1;
                dict1[i] = new long[] { codelen, term, max };
            }
            mincode[0] = 0; maxcode[0] = 0;
            for (int cl = 1; cl <= 32; cl++) {
                long mn = u32(h, off2 + (cl - 1) * 8), mx = u32(h, off2 + (cl - 1) * 8 + 4);
                mincode[cl] = mn << (32 - cl);
                maxcode[cl] = ((mx + 1) << (32 - cl)) - 1;
            }
        }

        void cdic(byte[] c) throws Exception {
            if (c == null || c.length < 16 || c[0] != 'C' || c[1] != 'D' || c[2] != 'I' || c[3] != 'C') throw new Exception("MOBI 的 CDIC 表坏了");
            long phrases = u32(c, 8), bits = u32(c, 12);
            if (bits > 20 || phrases < dict.size()) throw new Exception("MOBI 的 CDIC 表坏了");
            long n = Math.min(1L << bits, phrases - dict.size());
            if (n < 0 || dict.size() + n > 1048576L || 16L + n * 2 > c.length) throw new Exception("MOBI 的 CDIC 表坏了");
            for (int i = 0; i < n; i++) {
                int off = u16(c, 16 + i * 2);
                if (16 + off + 2 > c.length) throw new Exception("MOBI 的 CDIC 表坏了");
                int blen = u16(c, 16 + off);
                int l = blen & 0x7fff;
                byte[] s = java.util.Arrays.copyOfRange(c, 18 + off, Math.min(c.length, 18 + off + l));
                dict.add(s);
                done.add((blen & 0x8000) != 0);
            }
        }

        byte[] unpack(byte[] in, int len) throws Exception { return unpack(in, len, 0); }

        private byte[] unpack(byte[] in, int len, int depth) throws Exception {
            if (depth > 32) throw new Exception("MOBI 的 HUFF 数据坏了");
            byte[] d = java.util.Arrays.copyOf(in, len + 8);
            long bitsleft = (long) len * 8;
            int pos = 0;
            long x = q(d, pos);
            int n = 32;
            ByteArrayOutputStream out = new ByteArrayOutputStream((int) Math.min(Math.max((long) len * 3, 256L), 65536L));
            while (true) {
                if (n <= 0) { pos += 4; x = q(d, pos); n += 32; }
                long code = (x >>> n) & 0xFFFFFFFFL;
                long[] e = dict1[(int) (code >>> 24)];
                int codelen = (int) e[0];
                long max = e[2];
                if (e[1] == 0) {
                    while (codelen < 32 && code < mincode[codelen]) codelen++;
                    max = maxcode[codelen];
                }
                n -= codelen;
                bitsleft -= codelen;
                if (bitsleft < 0) break;
                int r = (int) ((max - code) >>> (32 - codelen));
                if (r < 0 || r >= dict.size()) throw new Exception("MOBI 的 HUFF 数据坏了");
                byte[] s = dict.get(r);
                if (!done.get(r)) {
                    s = unpack(s, s.length, depth + 1);
                    dictExpanded += s.length;
                    if (dictExpanded > MAX_DICT_EXPAND) throw new Exception("MOBI 的 HUFF 数据过大");
                    dict.set(r, s);
                    done.set(r, true);
                }
                if (out.size() + s.length > MAX_HUFF_OUT) throw new Exception("MOBI 的 HUFF 数据过大");
                out.write(s, 0, s.length);
                if (pos + 8 > d.length) break;
            }
            return out.toByteArray();
        }

        private static long q(byte[] d, int p) {
            long v = 0;
            for (int i = 0; i < 8; i++) v = (v << 8) | (p + i < d.length ? d[p + i] & 0xff : 0);
            return v;
        }
    }
}
