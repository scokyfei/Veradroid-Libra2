package com.veradroid.home;

/** ReaderTurn: turning back / across chapters before the whole book is paginated (tests/reader-turn-test.sh). */
public class ReaderTurnTest {
    static int fail;
    static void eq(String what, int want, int got) {
        if (want != got) { System.out.println("FAIL " + what + ": want " + want + ", got " + got); fail++; }
    }
    static void ok(String what, boolean v) { if (!v) { System.out.println("FAIL " + what); fail++; } }

    public static void main(String[] a) {
        // fixed 10 chars per page, page starts skip blank lines like ReaderActivity.paginate
        ReaderTurn.Cut ten = new ReaderTurn.Cut() { public int end(String s, int i) { return Math.min(s.length(), i + 10); } };
        String s = "0123456789abcdefghij\n\nABCDEFGHIJxyz";   // pages at 0, 10, 22, 32
        eq("first page has no previous page", -1, ReaderTurn.prevStart(s, 0, ten));
        eq("page 2 -> page 1", 0, ReaderTurn.prevStart(s, 10, ten));
        eq("page 3 (after blank lines) -> page 2", 10, ReaderTurn.prevStart(s, 22, ten));
        eq("page 4 -> page 3", 22, ReaderTurn.prevStart(s, 32, ten));
        eq("mid-page resume offset -> start of the page before it", 10, ReaderTurn.prevStart(s, 15, ten));
        eq("last page of the chapter", 32, ReaderTurn.prevStart(s, Integer.MAX_VALUE, ten));
        eq("empty chapter", -1, ReaderTurn.prevStart("", Integer.MAX_VALUE, ten));
        eq("only blank lines", -1, ReaderTurn.prevStart("\n\n\r\n", Integer.MAX_VALUE, ten));
        // a cut that cannot place a single char must still make progress
        ReaderTurn.Cut stuck = new ReaderTurn.Cut() { public int end(String x, int i) { return i; } };
        eq("no endless loop on a zero-width cut", 4, ReaderTurn.prevStart("abcde", 5, stuck));
        ok("chapter has more after page 1", ReaderTurn.chapterHasMore(s, 10));
        ok("chapter has more before the blank lines", ReaderTurn.chapterHasMore(s, 20));
        ok("end of chapter", !ReaderTurn.chapterHasMore(s, s.length()));
        ok("only trailing blank lines left = end of chapter", !ReaderTurn.chapterHasMore("abc\n\n", 3));
        // walking back from the last page visits every page start that paginate() produced, in order
        StringBuilder b = new StringBuilder();
        for (int i = 0; i < 500; i++) b.append(i % 37 == 0 ? "\n\n" : "x");
        String big = b.toString();
        java.util.List<Integer> fwd = new java.util.ArrayList<Integer>();
        for (int i = 0; i < big.length(); ) { i = ReaderTurn.skipBreaks(big, i); if (i >= big.length()) break; fwd.add(i); i = ten.end(big, i); }
        int at = ReaderTurn.prevStart(big, Integer.MAX_VALUE, ten), k = fwd.size() - 1;
        while (at >= 0) { eq("walk back page " + k, fwd.get(k), at); at = ReaderTurn.prevStart(big, at, ten); k--; }
        eq("walked back over every page", -1, k);
        // hunt 11-26: a 3M-char single chapter (8 MB TXT). 'previous page' before pagination finished laid out the whole chapter from char 0
        // on the UI thread; pageEnd scanned the rest of the chapter for a picture marker on every page.
        StringBuilder bb = new StringBuilder();
        for (int i = 0; bb.length() < 3000000; i++) bb.append("第").append(i).append("段。春眠不觉晓，处处闻啼鸟。夜来风雨声，花落知多少。\n");
        final String huge = bb.toString();
        final int[] calls = { 0 };
        ReaderTurn.Cut counting = new ReaderTurn.Cut() { public int end(String x, int i) { calls[0]++; return Math.min(x.length(), i + 600); } };
        int before = huge.length() - 5000;
        long t0 = System.nanoTime(); int full = ReaderTurn.prevStart(huge, before, counting); long fullMs = (System.nanoTime() - t0) / 1000000;
        int fullCalls = calls[0]; calls[0] = 0;
        t0 = System.nanoTime(); int near = ReaderTurn.prevStartNear(huge, before, counting); long nearMs = (System.nanoTime() - t0) / 1000000;
        System.out.println("prev page at 99.8% of a " + huge.length() + "-char chapter: prevStart " + fullCalls + " pageEnd calls (" + fullMs + " ms of scanning alone), prevStartNear " + calls[0] + " calls (" + nearMs + " ms)");
        ok("prevStartNear stays bounded (" + calls[0] + " calls vs " + fullCalls + ")", calls[0] < 200 && fullCalls > 3000);
        ok("prevStartNear returns a page start just before 'before'", near >= 0 && near < before && before - near <= 700 && near >= before - 700 - 1);
        eq("short chapter: prevStartNear == prevStart", ReaderTurn.prevStart(s, 22, ten), ReaderTurn.prevStartNear(s, 22, ten));
        eq("last page of a short chapter", ReaderTurn.prevStart(s, Integer.MAX_VALUE, ten), ReaderTurn.prevStartNear(s, Integer.MAX_VALUE, ten));
        int nearLast = ReaderTurn.prevStartNear(huge, Integer.MAX_VALUE, counting);
        ok("last page of a huge chapter is inside the text, near its end", nearLast > huge.length() - 1300 && nearLast < huge.length());
        // markerLimit: same answer as indexOf where a marker is near, bounded where there is none
        String img = "abc\uFFFCdef";
        eq("marker found", 3, ReaderTurn.markerLimit(img, '\uFFFC', 0, 100));
        eq("marker beyond the span: span end", 2, ReaderTurn.markerLimit("abcdef\uFFFC", '\uFFFC', 0, 2));
        eq("no marker: end of text", 6, ReaderTurn.markerLimit("abcdef", '\uFFFC', 2, 100));
        long chk = 0;
        // JIT warmup: a cold CI JVM otherwise compiles during the measured loop and turns the ratio into noise.
        for (int w = 0; w < 2; w++) {
            for (int i = 0; i < huge.length() - 1000; i += 600) chk += ReaderTurn.markerLimit(huge, '\uFFFC', i, ReaderTurn.MAX_PAGE_SPAN);
            for (int i = 0; i < huge.length() - 1000; i += 600) { int q = huge.indexOf('\uFFFC', i); chk += q < 0 ? huge.length() : q; }
        }
        long t1 = System.nanoTime();
        for (int i = 0; i < huge.length() - 1000; i += 600) chk += ReaderTurn.markerLimit(huge, '\uFFFC', i, ReaderTurn.MAX_PAGE_SPAN);
        long boundedMs = (System.nanoTime() - t1) / 1000000;
        t1 = System.nanoTime();
        for (int i = 0; i < huge.length() - 1000; i += 600) { int q = huge.indexOf('\uFFFC', i); chk += q < 0 ? huge.length() : q; }
        long naiveMs = (System.nanoTime() - t1) / 1000000;
        System.out.println("picture-marker lookup for every page of the chapter: indexOf-to-end " + naiveMs + " ms, bounded " + boundedMs + " ms (chk " + chk + ")");
        // Correctness of markerLimit is checked above. On a measurable run require the bounded scan to stay
        // at least 3x faster; when both loops are too short for the millisecond clock (< 50 ms), accept it.
        ok("bounded lookup is at least 3x faster than indexOf-to-end (" + boundedMs + " vs " + naiveMs + " ms)",
            boundedMs * 3 < naiveMs || naiveMs < 50);
        // 翻页动画（KFB_ANIM_MODE）-> the bridge SWIPE direction (0 down 1 up 2 left 3 right)
        eq("animation off: no swipe", -1, ReaderTurn.slideDir(0, false, 1));
        eq("follow: next page slides left", 2, ReaderTurn.slideDir(1, false, 1));
        eq("follow: previous page slides right", 3, ReaderTurn.slideDir(1, false, -1));
        eq("fixed left", 2, ReaderTurn.slideDir(2, false, -1));
        eq("fixed right", 3, ReaderTurn.slideDir(3, false, 1));
        eq("fixed up", 1, ReaderTurn.slideDir(4, false, 1));
        eq("fixed down", 0, ReaderTurn.slideDir(5, false, 1));
        eq("host says no hardware swipe (KFB_SWIPE=0)", -1, ReaderTurn.slideDir(1, true, 1));
        eq("unknown mode", -1, ReaderTurn.slideDir(9, false, 1));
        System.out.println(fail == 0 ? "ReaderTurnTest: ok" : "ReaderTurnTest: " + fail + " failed");
        System.exit(fail == 0 ? 0 : 1);
    }
}
