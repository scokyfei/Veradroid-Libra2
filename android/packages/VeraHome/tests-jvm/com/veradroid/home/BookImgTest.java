package com.veradroid.home;

import java.io.File;

/**
 * 内置阅读器的插图和 MOBI / AZW3：java com.veradroid.home.BookImgTest &lt;目录&gt;
 * 目录里放 tests/reader/gen_img_books.py 生成的 imgtest.epub / imgtest-old.mobi / imgtest-both.mobi / imgtest.azw3
 * （同一本书：封面页、第一章中间一张插图 + 一个 16px 的生僻字图、只有一张图的插画页、第二章）。
 */
public class BookImgTest {
    static int fails = 0, checks = 0;
    static void check(boolean ok, String what) { checks++; if (!ok) { fails++; System.out.println("FAIL " + what); } else System.out.println("ok   " + what); }

    static boolean isPng(byte[] b) { return b != null && b.length > 8 && (b[0] & 0xff) == 0x89 && b[1] == 'P' && b[2] == 'N' && b[3] == 'G'; }
    static boolean isImg(byte[] b) { return isPng(b) || b != null && b.length > 3 && (b[0] & 0xff) == 0xFF && (b[1] & 0xff) == 0xD8; }

    static void book(File f, Epub.Book b) {
        String n = f.getName();
        int imgs = 0, readable = 0;
        boolean text1 = false, text2 = false;
        for (Epub.Chapter c : b.chapters) {
            for (Epub.Img g : c.imgs) {
                imgs++;
                check(c.text.charAt(g.pos) == Epub.IMG, n + ": image placeholder at " + g.pos);
                check(g.pos == 0 || c.text.charAt(g.pos - 1) == '\n', n + ": image on its own line");
                if (isImg(Epub.readBytes(f, g.src, 1 << 24))) readable++;
                else System.out.println("     unreadable " + g.src);
            }
            if (c.text.contains("这是第1章的正文")) text1 = true;
            if (c.text.contains("这是第2章的正文")) text2 = true;
            if (c.text.contains("生僻字")) check(c.text.contains("生僻字在这里") || c.text.contains("生僻字 在这里"), n + ": tiny inline image dropped, text joined");
        }
        System.out.println("     " + n + ": " + b.chapters.size() + " chapters, toc " + b.toc.size() + " (" + b.tocSource + "), images " + imgs);
        for (Epub.TocItem t : b.toc) System.out.println("       toc " + t);
        check(text1 && text2, n + ": text of both chapters");
        check(imgs == 3, n + ": 3 pictures (cover, inline, illustration page), got " + imgs);
        check(readable == imgs, n + ": all pictures readable (" + readable + "/" + imgs + ")");
    }

    public static void main(String[] a) throws Exception {
        File dir = new File(a[0]);
        book(new File(dir, "imgtest.epub"), Epub.load(new File(dir, "imgtest.epub")));
        for (String m : new String[] { "imgtest-old.mobi", "imgtest-both.mobi", "imgtest.azw3" }) {
            File f = new File(dir, m);
            if (!f.isFile()) { System.out.println("skip " + m); continue; }
            Epub.Book b = Mobi.load(f);
            book(f, b);
            check(isImg(Mobi.cover(f, 1 << 24)), m + ": cover");
            check("插图测试".equals(Mobi.title(f)), m + ": title " + Mobi.title(f));
        }
        // 小 HTML 片段：注释图、链接里的图、外部地址都不当插图
        Epub.Chapter c = Epub.parseChapter("<p>甲<a href=\"n.html#1\" class=\"duokan-footnote\"><img src=\"note.png\"/></a>乙</p><p><img src=\"http://x/y.png\"/></p><p><img class=\"qqreader-footnote\" alt=\"注释\" src=\"n.png\"/></p><p><img src=\"../Images/a%20b.jpg\"/></p>", "Text/c.xhtml");
        check(c.imgs.size() == 1 && c.imgs.get(0).src.equals("Images/a b.jpg"), "fragment: only the real picture kept, path resolved (" + (c.imgs.isEmpty() ? "none" : c.imgs.get(0).src) + ")");
        // PalmDOC
        byte[] pd = Mobi.palmdoc(new byte[] { 'a', 'b', 'c', (byte) 0x80, (byte) 0x18, (byte) 0xC1 }, 6);
        check(new String(pd, "ISO-8859-1").equals("abcabc A"), "palmdoc: " + new String(pd, "ISO-8859-1"));
        System.out.println(fails == 0 ? "ALL OK (" + checks + ")" : fails + " FAILED of " + checks);
        if (fails > 0) System.exit(1);
    }
}
