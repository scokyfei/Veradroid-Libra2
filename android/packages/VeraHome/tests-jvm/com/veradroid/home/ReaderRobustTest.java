package com.veradroid.home;

import java.io.File;
import java.io.FileOutputStream;

/** Robustness of the plain-Java reader parsers (hunt 11-26): zero-bit HUFF code (infinite loop), truncated MOBI (fd leak), UTF-8 cut mid-character. */
public class ReaderRobustTest {
    static int fails = 0;
    static void check(boolean ok, String what) { if (!ok) { fails++; System.out.println("FAIL " + what); } }

    public static void main(String[] a) throws Exception {
        // 1. HUFF table with an all-zero dict1 (code length 0): must be rejected, not spin
        final byte[] h = new byte[24 + 1024 + 512];
        h[0] = 'H'; h[1] = 'U'; h[2] = 'F'; h[3] = 'F';
        h[11] = 24;            // off1 = 24 (big endian u32 at 8)
        h[14] = 4; h[15] = 24; // off2 = 1048
        final boolean[] rejected = { false };
        Thread t = new Thread() { public void run() {
            try { new Mobi.Huff(h); } catch (Exception e) { rejected[0] = true; } catch (Throwable e) { }
        } };
        t.setDaemon(true); t.start(); t.join(5000);
        check(!t.isAlive() && rejected[0], "zero-length HUFF code is rejected");

        // 2. truncated .mobi: loading must throw and not leave the descriptor open
        File dir = new File(System.getProperty("java.io.tmpdir"), "vd-robust-" + System.nanoTime()); dir.mkdirs();
        File f = new File(dir, "cut.mobi"); FileOutputStream o = new FileOutputStream(f); o.write(new byte[40]); o.close();
        int before = fds();
        for (int i = 0; i < 50; i++) { try { Mobi.title(f); } catch (Throwable e) { } }
        int after = fds();
        check(before < 0 || after - before < 10, "truncated MOBI leaks no descriptors (" + before + " -> " + after + ")");
        f.delete(); dir.delete();

        // 3. UTF-8 text cut in the middle of a character stays UTF-8
        byte[] full = "中文测试一二三".getBytes("UTF-8");
        for (int cut = 1; cut <= 2; cut++) {
            String s = Epub.decodeText(full, full.length - cut);
            check(s.startsWith("中文测试一二") && s.indexOf('三') < 0 && !s.contains("涓"), "UTF-8 cut " + cut + " bytes short: " + s);
        }
        // a real GBK file still goes to GB18030
        byte[] gbk = "中文测试".getBytes("GB18030");
        check(Epub.decodeText(gbk, gbk.length).equals("中文测试"), "GBK still detected");
        System.out.println(fails == 0 ? "ReaderRobustTest ok" : "ReaderRobustTest FAILED " + fails);
        System.exit(fails == 0 ? 0 : 1);
    }

    static int fds() { String[] l = new File("/proc/self/fd").list(); return l == null ? -1 : l.length; }
}
