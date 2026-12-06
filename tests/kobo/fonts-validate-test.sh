#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Host JVM unit tests for android/packages/VeraHome/src/com/veradroid/home/Fonts.java:
#   - Fonts.isSafePath()      (Kobo font directories, traversal/hidden/metachar rejection)
#   - Fonts.validateRender()  (size + fvar/CFF2 header scan + mocked Skia metrics/pixels)
#
# The real Fonts.java is compiled against tiny Android/HostLink/Store/Blocks/
# VeraToast/VeraDialog stubs in the module's temp dir, then exercised by a real
# JVM driver. No Android device or APK build is needed.
#
# Run standalone:  sh tests/kobo/fonts-validate-test.sh
# Via the suite:   KOBO_TEST_ONLY=fonts sh tests/kobo-libra2-test.sh
set -eu

TOP=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
T=$(mktemp -d "${TMPDIR:-/tmp}/vd-kobo-fonts.XXXXXX")
trap 'rm -rf "$T"' EXIT
. "$TOP/tests/kobo/lib.sh"

if ! kobo_find_jdk; then
    skip "fonts-validate: host javac/java not available"
    kobo_summary fonts
    exit $?
fi

SRC=$T/fonts-jvm/src
CLS=$T/fonts-jvm/classes
FILES=$T/fonts-jvm/files
mkdir -p "$SRC/android/content" "$SRC/android/graphics" "$SRC/android/widget" \
    "$SRC/android/app" "$SRC/android/util" "$SRC/com/veradroid/home" "$CLS" "$FILES"

# ---------------------------------------------------------------------------
# Minimal Android framework stubs used by Fonts.java
# ---------------------------------------------------------------------------
cat > "$SRC/android/content/Context.java" <<'JEOF'
package android.content;
public class Context {
    public Context() { }
}
JEOF

cat > "$SRC/android/content/SharedPreferences.java" <<'JEOF'
package android.content;
public interface SharedPreferences {
    String getString(String key, String defValue);
    int getInt(String key, int defValue);
    boolean getBoolean(String key, boolean defValue);
    Editor edit();
    interface Editor {
        Editor putString(String key, String value);
        Editor putBoolean(String key, boolean value);
        boolean commit();
    }
}
JEOF

cat > "$SRC/android/app/Activity.java" <<'JEOF'
package android.app;
public class Activity extends android.content.Context {
    public Activity() { super(); }
}
JEOF

cat > "$SRC/android/util/Log.java" <<'JEOF'
package android.util;
public final class Log {
    private Log() { }
    public static int w(String tag, String msg) { return 0; }
}
JEOF

cat > "$SRC/android/graphics/Typeface.java" <<'JEOF'
package android.graphics;
import java.io.File;
public class Typeface {
    public static final Typeface DEFAULT = new Typeface();
    public static final int BOLD = 1;
    public static Typeface createFromFile(File f) {
        return f != null && f.isFile() ? new Typeface() : null;
    }
    public static Typeface createFromFile(String path) {
        return path == null || path.length() == 0 ? null : createFromFile(new File(path));
    }
    public static Typeface create(Typeface family, int style) {
        return family == null ? DEFAULT : family;
    }
}
JEOF

cat > "$SRC/android/graphics/Color.java" <<'JEOF'
package android.graphics;
public final class Color {
    private Color() { }
    public static final int WHITE = 0xFFFFFFFF;
    public static final int BLACK = 0xFF000000;
}
JEOF

cat > "$SRC/android/graphics/Bitmap.java" <<'JEOF'
package android.graphics;
/**
 * Mock Skia bitmap. drawNonWhite switches Canvas.drawText from "draws nothing"
 * to "paints one non-white pixel", which is what validateRender() inspects.
 */
public class Bitmap {
    public enum Config { ARGB_8888 }
    public static boolean drawNonWhite = true;
    private final int w, h;
    private final int[] px;
    public boolean recycled;
    private Bitmap(int w, int h) {
        this.w = w; this.h = h;
        this.px = new int[w * h];
        java.util.Arrays.fill(px, 0xFFFFFFFF);
    }
    public static Bitmap createBitmap(int w, int h, Config c) { return new Bitmap(w, h); }
    public void fillWhite() { java.util.Arrays.fill(px, 0xFFFFFFFF); }
    public void setPixel(int x, int y, int color) { px[y * w + x] = color; }
    public void getPixels(int[] out, int offset, int stride, int x, int y, int width, int height) {
        System.arraycopy(px, 0, out, 0, Math.min(out.length, px.length));
    }
    public void recycle() { recycled = true; }
}
JEOF

cat > "$SRC/android/graphics/Canvas.java" <<'JEOF'
package android.graphics;
public class Canvas {
    private final Bitmap bmp;
    public Canvas(Bitmap b) { this.bmp = b; }
    public void drawColor(int color) {
        if (color == Color.WHITE) bmp.fillWhite();
    }
    public void drawText(String text, float x, float y, Paint paint) {
        if (Bitmap.drawNonWhite) bmp.setPixel(8, 8, Color.BLACK);
    }
}
JEOF

cat > "$SRC/android/graphics/Paint.java" <<'JEOF'
package android.graphics;
public class Paint {
    public static final int ANTI_ALIAS_FLAG = 1;
    /** Test knobs: make getFontMetrics() return NaN or absurd bounds. */
    public static boolean forceBadMetrics = false;
    public static boolean forceOutOfRangeMetrics = false;
    private Typeface typeface;
    private float textSize;
    private boolean fakeBold;
    public Paint() { }
    public Paint(int flags) { }
    public void setTypeface(Typeface t) { this.typeface = t; }
    public void setTextSize(float s) { this.textSize = s; }
    public void setColor(int c) { }
    public void setFakeBoldText(boolean b) { this.fakeBold = b; }
    public boolean isFakeBoldText() { return fakeBold; }
    public FontMetrics getFontMetrics() {
        FontMetrics fm = new FontMetrics();
        if (forceBadMetrics) {
            fm.ascent = Float.NaN;
            fm.descent = Float.NaN;
            fm.top = Float.NaN;
            fm.bottom = Float.NaN;
        } else if (forceOutOfRangeMetrics) {
            fm.ascent = -500f;
            fm.descent = 600f;
            fm.top = -600f;
            fm.bottom = 700f;
        } else {
            fm.ascent = -20f;
            fm.descent = 5f;
            fm.top = -22f;
            fm.bottom = 7f;
        }
        return fm;
    }
    public static class FontMetrics {
        public float ascent, descent, top, bottom, leading;
    }
}
JEOF

cat > "$SRC/android/widget/TextView.java" <<'JEOF'
package android.widget;
public class TextView {
    private final android.content.Context ctx;
    private final android.graphics.Paint paint = new android.graphics.Paint();
    public TextView(android.content.Context c) { this.ctx = c; }
    public android.content.Context getContext() { return ctx; }
    public void setTypeface(android.graphics.Typeface t) { }
    public android.graphics.Paint getPaint() { return paint; }
    public void setIncludeFontPadding(boolean b) { }
}
JEOF

# ---------------------------------------------------------------------------
# Minimal VeraHome application stubs used by Fonts.java
# ---------------------------------------------------------------------------
cat > "$SRC/com/veradroid/home/HostLink.java" <<'JEOF'
package com.veradroid.home;
import java.util.HashMap;
import java.util.Map;
public final class HostLink {
    private HostLink() { }
    public static final String KFB = "/dev/kfb/";
    /** Test knob: Kobo hosts do not expose KindleFonts, shared Kindle builds do. */
    public static boolean kobo = true;
    public static boolean isKobo() { return kobo; }
    public static void cmd(String line) { }
    public static boolean settings(String lines) { return true; }
    public static Map<String, String> kv(String path) { return new HashMap<String, String>(); }
}
JEOF

cat > "$SRC/com/veradroid/home/Store.java" <<'JEOF'
package com.veradroid.home;
import android.content.Context;
import android.content.SharedPreferences;
final class Store {
    private Store() { }
    static SharedPreferences prefs(Context c, String name) { return Prefs.I; }
    static final class Prefs implements SharedPreferences {
        static final Prefs I = new Prefs();
        private final java.util.Map<String, String> strings = new java.util.HashMap<String, String>();
        private final java.util.Map<String, Integer> ints = new java.util.HashMap<String, Integer>();
        private final java.util.Map<String, Boolean> bools = new java.util.HashMap<String, Boolean>();
        public String getString(String k, String d) {
            String v = strings.get(k); return v == null ? d : v;
        }
        public int getInt(String k, int d) {
            Integer v = ints.get(k); return v == null ? d : v;
        }
        public boolean getBoolean(String k, boolean d) {
            Boolean v = bools.get(k); return v == null ? d : v;
        }
        public Editor edit() {
            return new Editor() {
                public Editor putString(String k, String v) { strings.put(k, v); return this; }
                public Editor putBoolean(String k, boolean v) { bools.put(k, v); return this; }
                public boolean commit() { return true; }
            };
        }
    }
}
JEOF

cat > "$SRC/com/veradroid/home/Blocks.java" <<'JEOF'
package com.veradroid.home;
import android.content.Context;
final class Blocks {
    private Blocks() { }
    static boolean on(Context c) { return false; }
}
JEOF

cat > "$SRC/com/veradroid/home/VeraToast.java" <<'JEOF'
package com.veradroid.home;
import android.content.Context;
final class VeraToast {
    private VeraToast() { }
    static void show(Context c, String msg) { }
}
JEOF

cat > "$SRC/com/veradroid/home/VeraDialog.java" <<'JEOF'
package com.veradroid.home;
import android.content.Context;
final class VeraDialog {
    private VeraDialog() { }
    static final class Builder {
        Builder(Context c) { }
        Builder title(String s) { return this; }
        Builder message(String s) { return this; }
        Builder negative(String label, Runnable action) { return this; }
        Builder positive(String label, Runnable action) { return this; }
        void show() { }
    }
}
JEOF

# ---------------------------------------------------------------------------
# JVM test driver (same package, so package-private Fonts members are visible)
# ---------------------------------------------------------------------------
cat > "$SRC/com/veradroid/home/FontsTest.java" <<'JEOF'
package com.veradroid.home;

import java.io.File;
import java.io.FileOutputStream;
import java.lang.reflect.Method;
import java.nio.charset.StandardCharsets;

import android.graphics.Bitmap;
import android.graphics.Paint;

public final class FontsTest {
    private static int fails;

    private FontsTest() { }

    private static void check(boolean cond, String what) {
        if (cond) {
            System.out.println("ok - " + what);
        } else {
            System.out.println("NOT OK - " + what);
            fails++;
        }
    }

    private static File makeFont(File dir, String name, int size, String tag, int tagOff) throws Exception {
        byte[] b = new byte[size];
        if (size >= 4) { b[0] = 0x00; b[1] = 0x01; b[2] = 0x00; b[3] = 0x00; }
        if (tag != null) {
            byte[] t = tag.getBytes(StandardCharsets.US_ASCII);
            System.arraycopy(t, 0, b, tagOff, t.length);
        }
        File f = new File(dir, name);
        FileOutputStream out = new FileOutputStream(f);
        try { out.write(b); } finally { out.close(); }
        return f;
    }

    private static void safePathTests() {
        String[] dirs = {
            "/data/media/0/Fonts/a.ttf",
            "/sdcard/Fonts/a.ttf",
            "/storage/emulated/0/Fonts/a.ttf",
            "/data/media/0/KoboFonts/b.otf",
            "/sdcard/KoboFonts/b.otf",
            "/storage/emulated/0/KoboFonts/b.otf",
            "/system/fonts/c.ttf"
        };
        for (String p : dirs) check(Fonts.isSafePath(p), "isSafePath accepts " + p);

        check(!Fonts.isSafePath(null), "isSafePath rejects null");
        check(!Fonts.isSafePath(""), "isSafePath rejects empty");
        check(!Fonts.isSafePath(".."), "isSafePath rejects ..");
        check(!Fonts.isSafePath("/data/media/0/Fonts/../x.ttf"), "isSafePath rejects traversal");
        check(!Fonts.isSafePath("/data/media/0/Fonts/.hidden.ttf"), "isSafePath rejects hidden file");
        check(!Fonts.isSafePath("/data/media/0/Fonts/a'b.ttf"), "isSafePath rejects single quote");
        check(!Fonts.isSafePath("/data/media/0/Fonts/a\"b.ttf"), "isSafePath rejects double quote");
        check(!Fonts.isSafePath("/data/media/0/Fonts/a$b.ttf"), "isSafePath rejects $");
        check(!Fonts.isSafePath("/data/media/0/Fonts/a`b.ttf"), "isSafePath rejects backtick");
        check(!Fonts.isSafePath("/data/media/0/Fonts/a\\b.ttf"), "isSafePath rejects backslash");
        check(!Fonts.isSafePath("/data/media/0/Fonts/a\nb.ttf"), "isSafePath rejects newline");
        check(!Fonts.isSafePath("/tmp/x.ttf"), "isSafePath rejects /tmp");
        check(!Fonts.isSafePath("/data/local/tmp/x.ttf"), "isSafePath rejects /data/local/tmp");

        HostLink.kobo = true;
        check(!Fonts.isSafePath("/data/media/0/KindleFonts/a.ttf"),
              "isSafePath rejects KindleFonts on a Kobo host");
        HostLink.kobo = false;
        check(Fonts.isSafePath("/data/media/0/KindleFonts/a.ttf"),
              "isSafePath accepts KindleFonts on a non-Kobo host");
        HostLink.kobo = true;
    }

    private static void validateTests(File files) throws Exception {
        check(!Fonts.validateRender(null), "validateRender rejects null");
        check(!Fonts.validateRender(new File(files, "missing.ttf")),
              "validateRender rejects missing file");
        File tiny = makeFont(files, "tiny.ttf", 1024, null, 0);
        check(!Fonts.validateRender(tiny), "validateRender rejects <16384 byte file");

        File fvar = makeFont(files, "fvar.ttf", 20480, "fvar", 1000);
        check(!Fonts.validateRender(fvar), "validateRender rejects fvar in first 4096 bytes");
        File cff2 = makeFont(files, "cff2.otf", 20480, "CFF2", 2000);
        check(!Fonts.validateRender(cff2), "validateRender rejects CFF2 in first 4096 bytes");

        File clean = makeFont(files, "clean.ttf", 20480, "glyf", 3000);
        Bitmap.drawNonWhite = true;
        check(Fonts.validateRender(clean),
              "validateRender accepts clean TTF when mocked Skia draws a pixel");

        File late = makeFont(files, "late-fvar.ttf", 20480, "fvar", 5000);
        check(Fonts.validateRender(late),
              "validateRender only scans the first 4096 bytes for fvar");

        Bitmap.drawNonWhite = false;
        check(!Fonts.validateRender(clean),
              "validateRender rejects all-white mocked Skia output");
        Bitmap.drawNonWhite = true;

        Paint.forceBadMetrics = true;
        check(!Fonts.validateRender(clean), "validateRender rejects NaN FontMetrics");
        Paint.forceBadMetrics = false;

        Paint.forceOutOfRangeMetrics = true;
        check(!Fonts.validateRender(clean), "validateRender rejects out-of-range FontMetrics");
        Paint.forceOutOfRangeMetrics = false;

        check(Fonts.validateRender(clean), "validateRender still accepts after mock-flag reset");
    }

    /* hasUnsupportedFontTables() is private; call it directly so the 4 KB
     * fvar/CFF2 scan is tested on its own as well as through validateRender. */
    private static void tableTests(File files) throws Exception {
        Method m = Fonts.class.getDeclaredMethod("hasUnsupportedFontTables", File.class);
        m.setAccessible(true);
        File fvar = makeFont(files, "tbl-fvar.ttf", 20480, "fvar", 100);
        File cff2 = makeFont(files, "tbl-cff2.otf", 20480, "CFF2", 3000);
        File clean = makeFont(files, "tbl-clean.ttf", 20480, "glyf", 3000);
        File late = makeFont(files, "tbl-late.ttf", 20480, "fvar", 5000);
        check((Boolean) m.invoke(null, fvar), "hasUnsupportedFontTables detects fvar");
        check((Boolean) m.invoke(null, cff2), "hasUnsupportedFontTables detects CFF2");
        check(!(Boolean) m.invoke(null, clean), "hasUnsupportedFontTables accepts clean TTF");
        check(!(Boolean) m.invoke(null, late), "hasUnsupportedFontTables stops at 4096 bytes");
        check((Boolean) m.invoke(null, new File(files, "tbl-missing.ttf")),
              "hasUnsupportedFontTables treats an unreadable file as unsupported");
        check((Boolean) m.invoke(null, new Object[] { null }),
              "hasUnsupportedFontTables treats null as unsupported");
    }

    public static void main(String[] args) throws Exception {
        if (args.length != 2 ||
            (!args[0].equals("safe") && !args[0].equals("validate") && !args[0].equals("tables"))) {
            System.err.println("usage: FontsTest safe|validate|tables <files-dir>");
            System.exit(2);
        }
        if (args[0].equals("safe")) safePathTests();
        else if (args[0].equals("tables")) tableTests(new File(args[1]));
        else validateTests(new File(args[1]));

        if (fails != 0) {
            System.err.println("FontsTest: " + fails + " check(s) failed");
            System.exit(1);
        }
    }
}
JEOF

if ! "$KOBO_JAVAC" -encoding UTF-8 -nowarn -d "$CLS" \
    $(find "$SRC" -name '*.java' -print) \
    "$TOP/android/packages/VeraHome/src/com/veradroid/home/Fonts.java" 2>"$T/javac.err"; then
    cat "$T/javac.err" >&2
    fail "fonts-validate: real Fonts.java did not compile against the Android stubs"
    kobo_summary fonts
    exit 1
fi

font_case() {
    _fc_mode=$1
    _fc_desc=$2
    if "$KOBO_JAVA" -cp "$CLS" com.veradroid.home.FontsTest "$_fc_mode" "$FILES" \
        > "$T/fonts-$_fc_mode.out" 2> "$T/fonts-$_fc_mode.err"; then
        ok "$_fc_desc"
    else
        cat "$T/fonts-$_fc_mode.out"
        cat "$T/fonts-$_fc_mode.err" >&2
        fail "$_fc_desc"
    fi
}

font_case safe \
    "fonts-validate: isSafePath accepts all 7 Kobo FONT_DIRS and rejects traversal/hidden/metachars/KindleFonts-on-Kobo"
font_case tables \
    "fonts-validate: hasUnsupportedFontTables finds fvar/CFF2 only in the first 4096 bytes and treats unreadable/null as unsupported"
font_case validate \
    "fonts-validate: validateRender rejects missing/short/fvar/CFF2/blank-pixel/NaN-bad-metrics fonts and accepts clean TTF"

kobo_summary fonts
