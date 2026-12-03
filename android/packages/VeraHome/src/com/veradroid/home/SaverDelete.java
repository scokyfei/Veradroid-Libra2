package com.veradroid.home;

import java.io.File;
import java.util.ArrayList;
import java.util.Collection;
import java.util.HashSet;
import java.util.List;
import java.util.Set;

/**
 * 屏保页“删除”的逻辑（feat/saver-delete-1130）：只用纯 Java，tests-jvm / tests/saver-delete-test.sh 里能测。
 *
 * 图片的 key：sd/名字（Android 的 Screensaver，桌面自己删）、vd/名字（Kobo 盘的 .adds/Veradroid-Libra2/screensaver，Android 看不到，由宿主删：
 * wa 请求 saverdel，宿主 saver.sh 的 saver_delete）。“Kobo 自带”（key = kindle）不是文件，永远不能删。
 * 同名的图在两个文件夹里是两个 key，各删各的，不会连带删另一份；确认框里会说另一份还在。
 */
final class SaverDelete {
    private SaverDelete() {}

    static final String PERM_TEXT = "没有删除权限（这张图的主人不是现在的桌面，常见于系统重装或上次开机没走完）。"
            + "请退出 VeraDroid 回到 Kobo，再重新打开一次，开机时会自动修好，然后再删。";
    static final String OLD_HOST = "宿主版本太旧，不支持从这里删 USB 里的图：请用 USB 连电脑，在 Kobo 盘（USB）的 .adds/Veradroid-Libra2/screensaver 文件夹里删，或先更新 VeraDroid。";

    /** 文件名能不能交给删除：不空、不含 / 和控制字符、不以 . 开头、是屏保图片的扩展名（不会误删说明文件、.vd-saver 之类）。 */
    static boolean validName(String n) {
        if (n == null || n.length() == 0 || n.length() > 200 || n.charAt(0) == '.') return false;
        for (int i = 0; i < n.length(); i++) { char c = n.charAt(i); if (c == '/' || c == '\\' || c < 32 || c == 127) return false; }
        return SaverFormat.isCandidate(n);
    }

    /** 是不是能删的 key（sd/ 或 vd/ 开头 + 合法文件名）；kindle 和别的都不是。 */
    static boolean deletable(String key) {
        return key != null && key.length() > 3 && key.charAt(2) == '/' && (key.startsWith("sd/") || key.startsWith("vd/")) && validName(key.substring(3));
    }

    static String nameOf(String key) { return key.substring(key.indexOf('/') + 1); }

    /** 选中要删的 key 里，同名的图在另一个文件夹里还有、而又没选中的（确认框里要说“那一份不会删”）。 */
    static List<String> twins(Collection<String> selected, Collection<String> all) {
        List<String> out = new ArrayList<String>();
        for (String k : all) {
            if (!deletable(k) || selected.contains(k)) continue;
            for (String s : selected) if (deletable(s) && nameOf(s).equals(nameOf(k)) && !s.substring(0, 2).equals(k.substring(0, 2))) { out.add(k); break; }
        }
        return out;
    }

    static String where(String key) { return key.startsWith("vd/") ? "Kobo 盘（USB）的 .adds/Veradroid-Libra2/screensaver" : "Android 的 Screensaver"; }

    /** 确认框正文：删几张、从哪里删、会连原文件一起删且不能恢复；同名的另一份还在时说一句。 */
    static String confirmMessage(List<String> keys, List<String> twins) {
        StringBuilder b = new StringBuilder();
        if (keys.size() == 1) b.append("要删除 “").append(nameOf(keys.get(0))).append("” 吗？\n（").append(where(keys.get(0))).append("）\n");
        else {
            b.append("要删除选中的 ").append(keys.size()).append(" 张图片吗？\n");
            int shown = 0;
            for (String k : keys) { if (shown++ >= 6) { b.append("……\n"); break; } b.append("· ").append(nameOf(k)).append(k.startsWith("vd/") ? "（USB）" : "（Android）").append('\n'); }
        }
        b.append("\n会同时删掉原文件和它的屏保缓存，删了不能恢复。");
        if (!twins.isEmpty()) {
            b.append("\n\n注意：");
            int n = 0;
            for (String t : twins) { if (n++ >= 3) { b.append("……"); break; } b.append(nameOf(t)).append(t.startsWith("vd/") ? " 在 Kobo 盘（USB）的 .adds/Veradroid-Libra2/screensaver" : " 在 Android 的 Screensaver").append("里还有一份同名图，那一份不会被删；").append(""); }
            b.append("要一起删就把它也选上。");
        }
        return b.toString();
    }

    /**
     * 删掉后 .vd-saver 里的选择要改成什么：{mode, file}；null = 不用改。正在“只用一张”的那张被删了：还有别的能用的图就回到轮换，
     * 没有了就回到“用 Kobo 自带的”。别的情况（轮换、Kobo 自带、选的是别的图）不变。
     */
    static String[] choiceAfter(String mode, String file, Collection<String> deleted, int remainingUsable) {
        if ("one".equals(mode) && file != null && deleted.contains(file)) return new String[] { remainingUsable > 0 ? "rotate" : "kindle", null };
        return null;
    }

    /** 删一个本地文件。null = 删掉了（或本来就不在）；否则是给用户看的原因。 */
    static String deleteLocal(File f) {
        if (f == null) return "文件名不对";
        if (!f.exists()) return null;
        if (f.isDirectory()) return "这是个文件夹，不删";
        if (f.delete() || !f.exists()) return null;
        File p = f.getParentFile();
        if (p != null && !p.canWrite()) return PERM_TEXT;
        if (!f.canWrite()) return PERM_TEXT;
        return "删不掉（文件夹或文件是只读的，或者正被别的程序占用）";
    }

    /** 这张图在转换缓存里的文件：.vd-cache/sd-名字.png 和旁边的 .src（SaverFormat.cacheFile 同一规则）。 */
    static List<File> cacheFiles(String cacheDir, String key) {
        List<File> l = new ArrayList<File>();
        File c = SaverFormat.cacheFile(cacheDir, key);
        l.add(c);
        l.add(new File(c.getPath() + ".src"));
        return l;
    }

    /** 删这张图的转换缓存（失败不要紧：prune 以后会清，宿主认 .src 对不上就不用）。返回删掉几个。 */
    static int deleteCache(String cacheDir, String key) {
        int n = 0;
        for (File f : cacheFiles(cacheDir, key)) if (f.exists() && f.delete()) n++;
        return n;
    }

    /** 宿主 saverdel 的回答：null = 删好了；否则是原因。raw = null 表示宿主没回。 */
    static String hostReply(String raw) {
        if (raw == null) return "宿主没有回应（可能在忙或已经停了），稍后再试";
        String body = raw.trim();
        if (body.indexOf("error=unknown") >= 0) return OLD_HOST;
        if (body.indexOf("ok=1") >= 0) return null;
        int i = body.indexOf("error=");
        String e = i >= 0 ? body.substring(i + 6).trim() : body;
        int nl = e.indexOf('\n'); if (nl >= 0) e = e.substring(0, nl);
        if (e.startsWith("rejected")) return "宿主拒绝了请求（" + e + "）：回到 Kobo 再重新进来试试";
        if (e.equals("name")) return "文件名不对，没有删";
        if (e.equals("busy")) return "宿主在忙，稍后再试";
        if (e.startsWith("rm")) return "宿主删不掉这个文件（USB 盘只读或被电脑占用）：请在电脑上删，或退出 USB 传输后再试";
        return "删除失败（" + e + "）";
    }

    /** 一次批量删的结果。 */
    static final class Result {
        final List<String> ok = new ArrayList<String>();
        final List<String> failed = new ArrayList<String>();
        final List<String> reasons = new ArrayList<String>();
        void fail(String key, String why) { failed.add(key); reasons.add(why); }
        Set<String> okSet() { return new HashSet<String>(ok); }

        /** 提示：全成功 / 部分失败（逐条原因，相同的原因只说一次）。 */
        String summary() {
            if (failed.isEmpty()) return "已删除 " + ok.size() + " 张";
            StringBuilder b = new StringBuilder();
            b.append(ok.isEmpty() ? "没有删掉：" : "已删除 " + ok.size() + " 张，" + failed.size() + " 张没删掉：");
            List<String> seen = new ArrayList<String>();
            for (int i = 0; i < failed.size(); i++) {
                String r = reasons.get(i);
                if (seen.contains(r)) continue;
                seen.add(r);
                b.append('\n').append(nameOf(failed.get(i))).append(failed.size() > 1 ? " 等" : "").append("：").append(r);
            }
            return b.toString();
        }
    }
}
