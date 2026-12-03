package com.veradroid.home;

import java.io.File;
import java.io.FileOutputStream;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.List;

/** 屏保页删除逻辑（SaverDelete.java + SaverFormat.blank）：key / 文件名检查、同名提示、选择回退、删文件和缓存、宿主回答、结果摘要。 */
public class SaverDeleteTest {
    static int fails;
    static void ok(boolean c, String what) { if (!c) { fails++; System.out.println("FAIL " + what); } }
    static void eq(Object a, Object b, String what) { if (a == null ? b != null : !a.equals(b)) { fails++; System.out.println("FAIL " + what + ": " + a + " != " + b); } }
    static List<String> l(String... s) { return new ArrayList<String>(Arrays.asList(s)); }
    static void touch(File f) throws Exception { f.getParentFile().mkdirs(); FileOutputStream o = new FileOutputStream(f); o.write(1); o.close(); }

    public static void main(String[] args) throws Exception {
        // key / 文件名
        ok(SaverDelete.deletable("sd/a.jpg") && SaverDelete.deletable("vd/古风 1.PNG"), "normal keys deletable");
        ok(!SaverDelete.deletable("kindle"), "kindle is not deletable");
        ok(!SaverDelete.deletable(null) && !SaverDelete.deletable("") && !SaverDelete.deletable("sd/") && !SaverDelete.deletable("xx/a.jpg"), "junk keys");
        ok(!SaverDelete.deletable("sd/../a.jpg") && !SaverDelete.deletable("sd/x/a.jpg") && !SaverDelete.deletable("sd/.vd-saver") && !SaverDelete.deletable("sd/.hidden.png"), "path tricks / dot files refused");
        ok(!SaverDelete.deletable("sd/把屏保图片放这里.txt") && !SaverDelete.deletable("sd/a.jpg\n") && !SaverDelete.deletable("vd/a\\b.jpg"), "notes / control chars refused");
        eq(SaverDelete.nameOf("vd/a b.jpg"), "a b.jpg", "nameOf");
        // 同名的另一份
        List<String> all = l("kindle", "sd/a.jpg", "vd/a.jpg", "sd/b.jpg", "vd/c.jpg", "sd/c.jpg");
        eq(SaverDelete.twins(l("sd/a.jpg"), all), l("vd/a.jpg"), "twin of sd/a");
        eq(SaverDelete.twins(l("sd/a.jpg", "vd/a.jpg"), all), l(), "both selected: no twin left");
        eq(SaverDelete.twins(l("sd/b.jpg"), all), l(), "no twin");
        eq(SaverDelete.twins(l("vd/c.jpg", "sd/b.jpg"), all), l("sd/c.jpg"), "twin across two");
        String m1 = SaverDelete.confirmMessage(l("sd/a.jpg"), l("vd/a.jpg"));
        ok(m1.contains("a.jpg") && m1.contains("原文件") && m1.contains("不能恢复") && m1.contains("USB") && m1.contains("不会被删"), "confirm text single + twin: " + m1);
        String m2 = SaverDelete.confirmMessage(l("sd/a.jpg", "vd/b.jpg", "sd/c.jpg"), l());
        ok(m2.contains("3 张") && m2.contains("原文件") && !m2.contains("注意"), "confirm text multi: " + m2);
        List<String> many = new ArrayList<String>(); for (int i = 0; i < 20; i++) many.add("sd/p" + i + ".png");
        ok(SaverDelete.confirmMessage(many, l()).contains("20 张") && SaverDelete.confirmMessage(many, l()).contains("……"), "long list truncated");
        // 删除后的选择：不留悬空引用
        eq(Arrays.toString(SaverDelete.choiceAfter("one", "sd/a.jpg", l("sd/a.jpg"), 2)), "[rotate, null]", "one deleted, others remain -> rotate");
        eq(Arrays.toString(SaverDelete.choiceAfter("one", "sd/a.jpg", l("sd/a.jpg"), 0)), "[kindle, null]", "one deleted, none left -> kindle");
        ok(SaverDelete.choiceAfter("one", "vd/a.jpg", l("sd/a.jpg"), 2) == null, "deleting the same name in the other folder keeps the choice");
        ok(SaverDelete.choiceAfter("rotate", null, l("sd/a.jpg"), 1) == null && SaverDelete.choiceAfter("kindle", null, l("sd/a.jpg"), 1) == null, "rotate / kindle unchanged");
        ok(SaverDelete.choiceAfter("one", null, l("sd/a.jpg"), 1) == null, "one without file unchanged");
        // 删文件 + 缓存（假目录，只用自己生成的假文件）
        String t = System.getProperty("java.io.tmpdir") + "/vd-saverdel-" + System.nanoTime();
        File sd = new File(t, "Screensaver"), cache = new File(sd, ".vd-cache");
        touch(new File(sd, "a.jpg")); touch(new File(sd, "古风.png"));
        touch(SaverFormat.cacheFile(cache.getPath(), "sd/a.jpg")); touch(new File(SaverFormat.cacheFile(cache.getPath(), "sd/a.jpg").getPath() + ".src"));
        touch(SaverFormat.cacheFile(cache.getPath(), "vd/a.jpg")); touch(new File(SaverFormat.cacheFile(cache.getPath(), "vd/a.jpg").getPath() + ".src"));
        touch(SaverFormat.cacheFile(cache.getPath(), "sd/古风.png"));
        eq(SaverDelete.deleteLocal(new File(sd, "a.jpg")), null, "delete ok");
        ok(!new File(sd, "a.jpg").exists(), "file gone");
        eq(SaverDelete.deleteLocal(new File(sd, "a.jpg")), null, "delete again = ok (already gone)");
        eq(SaverDelete.deleteCache(cache.getPath(), "sd/a.jpg"), 2, "sd cache + .src removed");
        ok(SaverFormat.cacheFile(cache.getPath(), "vd/a.jpg").exists() && new File(SaverFormat.cacheFile(cache.getPath(), "vd/a.jpg").getPath() + ".src").exists(), "same-name USB cache untouched");
        ok(new File(sd, "古风.png").exists() && SaverFormat.cacheFile(cache.getPath(), "sd/古风.png").exists(), "other picture untouched");
        eq(SaverDelete.deleteCache(cache.getPath(), "sd/a.jpg"), 0, "cache already gone");
        ok(SaverDelete.deleteLocal(new File(sd, ".vd-cache")) != null && cache.isDirectory(), "directory is never deleted");
        // 只读目录：给出原因（root 跑测试时 canWrite 总是 true，跳过这条）
        File ro = new File(t, "ro"); touch(new File(ro, "x.png")); ro.setWritable(false);
        if (!new File(ro, "probe").mkdir() || !new File(ro, "probe").delete()) {   // 真的不能写才测
            String why = SaverDelete.deleteLocal(new File(ro, "x.png"));
            ok(why != null && why.contains("权限"), "read-only folder explains: " + why);
        }
        ro.setWritable(true);
        // 宿主回答
        eq(SaverDelete.hostReply("ok=1\n"), null, "host ok");
        ok(SaverDelete.hostReply(null).contains("没有回应"), "host silent");
        ok(SaverDelete.hostReply("error=unknown\n").contains("太旧"), "old host");
        ok(SaverDelete.hostReply("error=rm\n").contains("只读"), "host rm failed");
        ok(SaverDelete.hostReply("error=name\n").contains("文件名"), "host name");
        ok(SaverDelete.hostReply("error=rejected:uid mismatch\n").contains("拒绝"), "host rejected");
        ok(SaverDelete.hostReply("error=zzz\n").contains("zzz"), "host other");
        // 批量结果摘要
        SaverDelete.Result r = new SaverDelete.Result();
        r.ok.add("sd/a.jpg"); r.ok.add("sd/b.jpg");
        eq(r.summary(), "已删除 2 张", "all ok summary");
        r.fail("vd/c.jpg", "只读"); r.fail("vd/d.jpg", "只读"); r.fail("sd/e.jpg", PERM_TEXT());
        String sm = r.summary();
        ok(sm.startsWith("已删除 2 张，3 张没删掉") && sm.indexOf("只读") == sm.lastIndexOf("只读") && sm.contains("权限"), "partial summary dedups reasons: " + sm);
        SaverDelete.Result none = new SaverDelete.Result(); none.fail("sd/x.png", "只读");
        ok(none.summary().startsWith("没有删掉"), "nothing deleted summary");
        ok(r.okSet().contains("sd/a.jpg") && r.okSet().size() == 2, "okSet");
        // 缩略图全黑检测（黑缩略图占位）
        int[] dark = new int[576], mixed = new int[576], one = new int[576];
        Arrays.fill(mixed, 120); Arrays.fill(one, 0); one[5] = 200; Arrays.fill(dark, 0);
        ok(SaverFormat.blank(dark) && SaverFormat.blank(new int[0]) && SaverFormat.blank(null), "all black = blank");
        ok(!SaverFormat.blank(mixed), "gray not blank");
        ok(!SaverFormat.blank(new int[] { 0, 255, 255, 255 }), "mostly white is not blank");
        rm(new File(t));
        if (fails == 0) System.out.println("saver-delete jvm: ok");
        System.exit(fails == 0 ? 0 : 1);
    }
    static String PERM_TEXT() { return SaverDelete.PERM_TEXT; }
    static void rm(File f) { File[] c = f.listFiles(); if (c != null) for (File x : c) rm(x); f.delete(); }
}
