package com.veradroid.home;

import android.app.Activity;
import android.graphics.Bitmap;
import android.graphics.BitmapFactory;
import android.graphics.Color;
import android.graphics.drawable.GradientDrawable;
import android.os.Bundle;
import android.os.Handler;
import android.view.Gravity;
import android.view.View;
import android.view.ViewGroup;
import android.widget.Button;
import android.widget.ImageView;
import android.widget.LinearLayout;
import android.widget.TextView;

import java.io.File;
import java.io.FileInputStream;
import java.io.FileOutputStream;
import java.io.FileWriter;
import java.io.InputStream;
import java.io.OutputStream;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Comparator;
import java.util.List;

/**
 * 设置 → 设备与更新 → 屏保：Kobo 自带（默认）/ 轮换全部图片 / 只用一张；还能从内部存储导入图片。
 *
 * 图片来自两个地方：Android 的 /sdcard/Screensaver/（导入、传书网页都放这里）和 Kobo 存储的 veradroid/screensaver/
 * （USB 拷进去的；Android 看不到那个文件夹，宿主的 `saver list` 临时拷到 /dev/kfb/saver/ 给这里显示缩略图）。
 * 选择写到 /sdcard/Screensaver/.vd-saver，宿主每次进屏保时读（host/&#42;/boot/lib/saver.sh）。
 * 缩略图一页 3×3，一页的图全部解码好才换上去（一次刷新），翻页用按钮或横划，没有滚动和动画。
 */
public class ScreensaverActivity extends Activity {
    static final String SD_DIR = "/data/media/0/Screensaver";
    static final String SEL = SD_DIR + "/.vd-saver";
    private static final String VD_DIR = HostLink.KFB + "saver";
    private static final int COLS = 3, ROWS = 3, PER = COLS * ROWS;

    private final Handler handler = new Handler();
    private final List<Item> items = new ArrayList<Item>();
    private LinearLayout page, grid;
    /** Bitmaps currently owned by the grid; recycled when the page is replaced or the activity dies. */
    private final List<Bitmap> gridThumbs = new ArrayList<Bitmap>();
    private TextView modeText, foundText, pageLabel;
    private Button transBtn, manageBtn, delBtn;
    private LinearLayout actions, delRow;
    private TextView hintText;
    /** 删除模式：点图片是选中 / 取消，不是“用这张”；选中的 key 跨页保留。 */
    private boolean manage;
    private final java.util.Set<String> picked = new java.util.LinkedHashSet<String>();
    private boolean deleting;
    private boolean transMode;
    /** 三个放图的地方，和宿主写进两个文件夹的“把屏保图片放这里.txt”说的一样。 */
    static final String WHERE =
            "图片（jpg / png / webp / bmp / gif，大小写都行，竖图最好）放在下面任一目录都行：\n"
          + "· USB MTP 电脑直连：VeraDroid/Screensaver 或 Kobo Onboard/.adds/Veradroid-Libra2/screensaver\n"
          + "· Android 内部存储：Screensaver 文件夹（下面的“从内部存储导入…”也会拷到这里）\n"
          + "· 传书网页：“文件” → Screensaver 文件夹 → 上传\n"
          + "放好后回到这一页就能看到（打开这一页时会把图转成适合这块屏的灰度图）。手机的 HEIC 照片请先转成 JPG。";
    static final String HINT_PICK = "点一张图：每次休眠都只用这一张。不要的图：点“删除图片…”选中后删掉（也可以长按一张图）。";
    static final String HINT_MANAGE = "删除模式：点图片选中 / 取消（可以翻页继续选），再点“删除所选”。Kobo 自带的不是文件，删不了。";
    private Blocks.Pager pager;
    private int pageNo;
    private String mode, file;   // 当前选择
    private boolean hasSavedChoice;   // .vd-saver 是否已有显式选择
    private int gen;             // 换页 / 重读时作废还在解码的上一批

    static final class Item {
        final String key;   // "kindle" | "sd/名字" | "vd/名字"
        final File f;       // 缩略图来源（Kobo 自带的预览可能没有）
        final String label;
        volatile String why;   // 用不了的原因（null = 能用 / 还没查）
        Item(String key, File f, String label) { this.key = key; this.f = f; this.label = label; }
    }
    private volatile String urgent;   // 刚选中的那张：转换线程先转它
    private int nSd, nVd;
    private String elsewhere = "";

    @Override protected void onCreate(Bundle b) {
        super.onCreate(b);
        getWindow().setBackgroundDrawable(new android.graphics.drawable.ColorDrawable(Color.WHITE));
        getWindow().setWindowAnimations(0);
        page = new LinearLayout(this);
        page.setOrientation(LinearLayout.VERTICAL);
        page.setBackgroundColor(Color.WHITE);
        page.setPadding(dp(16), dp(8), dp(16), dp(8));
        setContentView(page);
        TextView title = Ui.text(this, "屏保", 30, true);
        title.setPadding(0, dp(8), 0, dp(4));
        page.addView(title);
        modeText = Ui.text(this, "正在读取…", 17, false);
        modeText.setPadding(0, 0, 0, dp(4));
        page.addView(modeText);
        // 图片放在哪里：每次都写在页面上（用户问过“屏保图片放哪”），找到几张也直接说
        foundText = Ui.text(this, "正在找你的图片…", 15, true);
        foundText.setPadding(0, dp(2), 0, dp(2));
        page.addView(foundText);
        TextView where = Ui.text(this, WHERE, 14, false);
        where.setPadding(0, 0, 0, dp(8));
        page.addView(where);
        LinearLayout modes = new LinearLayout(this);
        modes.addView(Ui.button(this, "用 Kobo 自带的", 17, false, new View.OnClickListener() {
            @Override public void onClick(View v) { choose("kindle", null); }
        }), weight());
        modes.addView(Ui.button(this, "轮换全部图片", 17, false, new View.OnClickListener() {
            @Override public void onClick(View v) { choose("rotate", null); }
        }), weight());
        page.addView(modes);
        LinearLayout transRow = new LinearLayout(this);
        transRow.setOrientation(LinearLayout.HORIZONTAL);
        transRow.setGravity(Gravity.CENTER_VERTICAL);
        transRow.setPadding(0, dp(8), 0, dp(2));
        LinearLayout transInfo = new LinearLayout(this);
        transInfo.setOrientation(LinearLayout.VERTICAL);
        transInfo.addView(Ui.text(this, "透明息屏", 15, true));
        transInfo.addView(Ui.text(this, "保留当前阅读页面，叠加透明 PNG 屏保图", 13, false));
        transRow.addView(transInfo, weight());
        transBtn = Ui.button(this, "已关闭", 15, false, new View.OnClickListener() {
            @Override public void onClick(View v) { toggleTrans(); }
        });
        transRow.addView(transBtn);
        page.addView(transRow);
        hintText = Ui.text(this, HINT_PICK, 15, false);
        hintText.setPadding(0, dp(10), 0, dp(4));
        page.addView(hintText);
        grid = new PagedBox(this);
        grid.setOrientation(LinearLayout.VERTICAL);
        ((PagedBox) grid).setListener(new PagedBox.Listener() { @Override public void onPage(int dir) { turn(dir); } });
        page.addView(grid, new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1));
        LinearLayout nav = new LinearLayout(this);
        nav.setGravity(Gravity.CENTER_VERTICAL);
        nav.addView(Ui.button(this, "上一页", 17, false, new View.OnClickListener() { @Override public void onClick(View v) { turn(-1); } }), weight());
        pageLabel = Ui.text(this, "", 17, false);
        pageLabel.setGravity(Gravity.CENTER);
        nav.addView(pageLabel, weight());
        nav.addView(Ui.button(this, "下一页", 17, false, new View.OnClickListener() { @Override public void onClick(View v) { turn(1); } }), weight());
        page.addView(nav);
        actions = new LinearLayout(this);
        actions.setPadding(0, dp(6), 0, 0);
        actions.addView(Ui.button(this, "返回", 17, false, new View.OnClickListener() { @Override public void onClick(View v) { finish(); } }), weight());
        manageBtn = Ui.button(this, "删除图片…", 17, false, new View.OnClickListener() { @Override public void onClick(View v) { setManage(!manage); } });
        actions.addView(manageBtn, weight());
        actions.addView(Ui.button(this, "从内部存储导入…", 17, true, new View.OnClickListener() { @Override public void onClick(View v) { importImage(); } }), weight());
        page.addView(actions);
        delRow = new LinearLayout(this);
        delRow.setPadding(0, dp(6), 0, 0);
        delRow.addView(Ui.button(this, "取消", 17, false, new View.OnClickListener() { @Override public void onClick(View v) { setManage(false); } }), weight());
        delRow.addView(Ui.button(this, "全选", 17, false, new View.OnClickListener() { @Override public void onClick(View v) { pickAll(); } }), weight());
        delBtn = Ui.button(this, "删除所选", 17, true, new View.OnClickListener() { @Override public void onClick(View v) { confirmDelete(); } });
        delRow.addView(delBtn, weight());
        delRow.setVisibility(View.GONE);
        page.addView(delRow);
        if (Blocks.useSettingsHead(this)) {   // 方块页头；“上一页 / 下一页”换成翻页条
            Blocks.restyle(this, page, title, actions, "Sleep / screensaver");
            int at = page.indexOfChild(nav);
            page.removeView(nav);
            pager = new Blocks.Pager(this, new Blocks.Pager.Listener() { @Override public void onPage(int dir) { turn(dir); } });
            page.addView(pager, at, Blocks.gap(this, 8));
        }
        readChoice();
        // 宿主把 veradroid/screensaver 的图拷出来（最多等 4 秒；宿主太旧就只显示 Android 里的图）
        new File(HostLink.CTL + "saver.listed").delete();
        HostLink.cmd("saver list");
        handler.postDelayed(new Runnable() {
            int n = 0;
            boolean shown;
            @Override public void run() {
                if (isFinishing()) return;
                if (new File(HostLink.CTL + "saver.listed").exists()) { load(); return; }
                // 4 秒还没拷完（图多、图大）：先显示 Android 里的图，拷完再整页重读一次（最多再等 40 秒）
                if (++n >= 20 && !shown) { shown = true; load(); }
                if (n < 220) handler.postDelayed(this, 200);
            }
        }, 200);
    }

    @Override protected void onResume() {
        super.onResume();
        StatusBarService.setSuppressed("screensaver", true);
        StatusBarService.refresh(this);
    }

    @Override public void onBackPressed() {
        if (manage && !deleting) { setManage(false); return; }
        super.onBackPressed();
    }

    @Override protected void onStop() {
        StatusBarService.setSuppressed("screensaver", false);
        StatusBarService.refresh(this);
        super.onStop();
    }

    @Override protected void onDestroy() {
        StatusBarService.setSuppressed("screensaver", false);
        handler.removeCallbacksAndMessages(null);
        if (grid != null) grid.removeAllViews();
        recycleThumbs();
        HostLink.cmd("saver done");
        super.onDestroy();
    }

    private void recycleThumbs() {
        for (Bitmap b : gridThumbs) if (b != null && !b.isRecycled()) b.recycle();
        gridThumbs.clear();
    }

    private int dp(int v) { return Ui.dp(this, v); }
    private LinearLayout.LayoutParams weight() { return new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1); }

    /** 屏保图的扩展名：png / jpg / jpeg / webp / bmp / gif / heic……（SaverFormat.EXTS，不分大小写；heic 之类会标“用不了”并说原因）。 */
    private static boolean isImage(String n) { return SaverFormat.isCandidate(n); }

    private static List<File> images(String dir) {
        List<File> out = new ArrayList<File>();
        File[] l = new File(dir).listFiles();
        if (l == null) return out;
        Arrays.sort(l, new Comparator<File>() { @Override public int compare(File a, File b) { return a.getName().compareToIgnoreCase(b.getName()); } });
        for (File f : l) if (f.isFile() && isImage(f.getName()) && !f.getName().equalsIgnoreCase("default.png")) out.add(f);
        return out;
    }

    private void load() {
        ++gen;
        cacheNote = null;
        items.clear();
        File kp = new File(VD_DIR, ".kindle-preview.png");
        items.add(new Item("kindle", kp.isFile() ? kp : null, "Kobo 自带"));
        nSd = 0; nVd = 0;
        for (File f : images(SD_DIR)) { items.add(new Item("sd/" + f.getName(), f, f.getName())); nSd++; }
        for (File f : images(VD_DIR)) { items.add(new Item("vd/" + f.getName(), f, f.getName() + "（USB）")); nVd++; }
        // 宿主没拷过来的（太大）：也列出来，说为什么用不了
        for (String[] l : tsv(new File(VD_DIR, ".skipped"))) {
            if (l.length < 2 || !isImage(l[0])) continue;
            Item it = new Item("vd/" + l[0], null, l[0] + "（USB）");
            long mb = 0; try { mb = Long.parseLong(l[1]) >> 20; } catch (NumberFormatException e) { }
            it.why = "太大（" + mb + " MB）：请缩小到 32 MB 以内再放进 .adds/Veradroid-Libra2/screensaver";
            items.add(it); nVd++;
        }
        elsewhere = elsewhere();
        if (!hasSavedChoice) mode = items.size() > 1 ? "rotate" : "kindle";   // 没选过：宿主照旧做法，有用户图就轮换
        foundText.setText(found(nSd, nVd));
        pageNo = 0;
        showMode();
        prepare();
    }

    private static List<String[]> tsv(File f) {
        List<String[]> out = new ArrayList<String[]>();
        try {
            java.io.BufferedReader r = new java.io.BufferedReader(new java.io.InputStreamReader(new FileInputStream(f), "UTF-8"));
            try { String l; while ((l = r.readLine()) != null && out.size() < 200) if (l.length() > 0) out.add(l.split("\t")); } finally { r.close(); }
        } catch (Exception e) { }
        return out;
    }

    /** 放错地方的图：Kobo 盘上的 screensaver、linkss/screensavers（宿主数好写在 .elsewhere），Android 里小写的 screensaver 之类。 */
    private String elsewhere() {
        StringBuilder b = new StringBuilder();
        for (String[] l : tsv(new File(VD_DIR, ".elsewhere"))) if (l.length >= 2) b.append(b.length() > 0 ? "、" : "").append("Kobo 盘的 ").append(l[0]).append("（").append(l[1]).append(" 张）");
        File[] top = new File("/data/media/0").listFiles();
        if (top != null) for (File d : top) {
            String n = d.getName();
            if (!d.isDirectory() || n.equals("Screensaver") || !n.toLowerCase(java.util.Locale.ROOT).startsWith("screensaver")) continue;
            int c = images(d.getPath()).size();
            if (c > 0) b.append(b.length() > 0 ? "、" : "").append("内部存储的 ").append(n).append("（").append(c).append(" 张）");
        }
        return b.length() == 0 ? "" : "\n另外在 " + b + " 里有图片，但屏保不读那里：请移到上面说的文件夹（注意大小写：Screensaver / screensaver）。";
    }

    /**
     * 后台：先快速查一遍每张能不能用（文件头、尺寸），再显示第一页；然后逐张转成灰度 PNG（SaverImage.convert，没变的跳过）。
     * 转换失败的标上原因；在当前页上的话重画这一页。
     */
    private volatile String cacheNote;   // 转换缓存写不进去时的说明（不影响宿主直接画的 PNG / JPEG）
    private volatile int prepGen;   // 重读时作废上一轮的检查 / 转换线程

    private void prepare() {
        final int myPrep = ++prepGen;
        final List<Item> its = new ArrayList<Item>(items);
        final boolean vdListed = new File(HostLink.CTL + "saver.listed").exists();
        new Thread(new Runnable() {
            @Override public void run() {
                for (Item it : its) if (it.f != null && it.why == null && !it.key.equals("kindle")) it.why = SaverImage.check(it.f);
                handler.post(new Runnable() { @Override public void run() { if (!isFinishing() && myPrep == prepGen) { showFound(); renderPage(); } } });
                if (myPrep != prepGen) return;
                java.util.Set<String> keys = new java.util.HashSet<String>();
                for (Item it : its) keys.add(it.key);
                SaverImage.prune(keys, vdListed);
                int[] p = SaverImage.panel(ScreensaverActivity.this);
                for (int i = 0; i < its.size() && !isFinishing() && myPrep == prepGen; i++) {
                    String u = urgent;
                    if (u != null) { urgent = null; for (Item it : its) if (it.key.equals(u)) convertOne(it, p); }
                    convertOne(its.get(i), p);
                }
                String u = urgent;
                if (u != null) { urgent = null; for (Item it : its) if (it.key.equals(u)) convertOne(it, p); }
            }
        }, "saver-convert").start();
    }

    private void convertOne(final Item it, int[] p) {
        if (it.f == null || it.why != null || it.key.equals("kindle")) return;
        final String why = SaverImage.convert(it.key, it.f, p[0], p[1]);
        if (why == null) return;
        if (SaverImage.isIo(why) && SaverImage.hostCanDraw(it.f)) { cacheNote = why; }   // PNG / JPEG 宿主直接画原图，不算用不了
        else it.why = why;
        handler.post(new Runnable() {
            @Override public void run() {
                if (isFinishing()) return;
                showFound(); showMode();
                int idx = items.indexOf(it);
                if (idx >= pageNo * PER && idx < (pageNo + 1) * PER) renderPage();
            }
        });
    }

    private void showFound() {
        int bad = 0;
        for (Item it : items) if (it.why != null) bad++;
        foundText.setText(found(nSd, nVd) + (bad > 0 ? "其中 " + bad + " 张用不了（格子上写着原因）。" : "")
                + (cacheNote != null ? "\n" + cacheNote + "（PNG / JPG 照常使用，webp 等要转换的格式暂时用不了）" : "") + elsewhere);
    }

    /** “找到 N 张你的图片”：分开说两个文件夹各几张，一张都没有时说下一步做什么。 */
    static String found(int nSd, int nVd) {
        if (nSd + nVd == 0) return "还没有找到你的图片：按下面任一种方法放进去（现在用 Kobo 自带的屏保）。";
        return "找到 " + (nSd + nVd) + " 张你的图片（内部存储 Screensaver " + nSd + " 张，Kobo 盘 screensaver " + nVd + " 张）。";
    }

    private void readChoice() {
        mode = null; file = null; hasSavedChoice = false;
        java.util.Map<String, String> m = HostLink.kv(SEL);
        String md = m.get("mode");
        if ("kindle".equals(md) || "rotate".equals(md) || "one".equals(md)) { mode = md; file = m.get("file"); hasSavedChoice = true; }
        transMode = "1".equals(HostLink.kv(HostLink.KFB + "settings").get("KFB_SAVER_TRANS"));
        updateTransBtn();
    }

    private void updateTransBtn() {
        if (transBtn == null) return;
        transBtn.setText(transMode ? "已开启" : "已关闭");
        transBtn.setBackground(Ui.frame(this, transMode));
        transBtn.setTextColor(transMode ? Color.WHITE : Color.BLACK);
    }

    /** 透明息屏：保留当前页面，只叠加带透明通道的自定义 PNG（宿主 sleep.sh 读这个键）。 */
    private void toggleTrans() {
        boolean next = !transMode;
        if (!HostLink.settings("KFB_SAVER_TRANS=" + (next ? "1" : "0") + "\n")) {
            VeraToast.show(this, "没能保存透明息屏设置");
            return;
        }
        transMode = next;
        updateTransBtn();
        VeraToast.show(this, transMode ? "已开启透明息屏（对带透明通道的自定义 PNG 生效）" : "已关闭透明息屏");
    }

    private void showMode() {
        String s;
        if ("one".equals(mode) && file != null) s = "当前：只用一张（" + file.substring(file.indexOf('/') + 1) + "）";
        else if ("rotate".equals(mode)) {
            int usable = 0;
            for (Item it : items) if (!"kindle".equals(it.key) && it.why == null) usable++;
            s = "当前：轮换全部图片（共 " + usable + " 张，没有图片时用 Kobo 自带的）";
        }
        else s = "当前：Kobo 自带的屏保";
        modeText.setText(s);
    }

    private void choose(String m, String f) {
        try {
            new File(SD_DIR).mkdirs();
            File tmp = new File(SD_DIR, ".vd-saver.tmp");
            FileWriter w = new FileWriter(tmp);
            w.write("mode=" + m + "\n" + (f != null ? "file=" + f + "\n" : ""));
            w.close();
            if (!tmp.renameTo(new File(SEL))) throw new java.io.IOException("rename");
            new File(SEL).setReadable(true, false);
            mode = m; file = f;
            if (f != null) urgent = f;   // 宿主画不了原图（webp 之类）时要靠转好的那张：先转它
        } catch (Exception e) {
            VeraToast.show(this, "没能保存选择：" + e.getMessage());
            return;
        }
        showMode();
        renderPage();
    }

    private void turn(int dir) {
        int pages = Math.max(1, (items.size() + PER - 1) / PER);
        int np = Math.max(0, Math.min(pages - 1, pageNo + dir));
        if (np == pageNo) return;
        pageNo = np;
        renderPage();
    }

    private boolean selected(Item it) {
        if (it.key.equals("kindle")) return "kindle".equals(mode);
        return "one".equals(mode) && it.key.equals(file);
    }

    /** 这一页的缩略图在后台解码，全部好了才一次换上（墨水屏只刷一次）。 */
    private void renderPage() {
        final int my = ++gen;
        final int from = pageNo * PER, to = Math.min(items.size(), from + PER);
        int pages = Math.max(1, (items.size() + PER - 1) / PER);
        pageLabel.setText((pageNo + 1) + " / " + pages);
        if (pager != null) pager.set(pageNo + 1, pages);
        final int cw = Math.max(dp(80), (getResources().getDisplayMetrics().widthPixels - dp(32)) / COLS - dp(12));
        final int ch = cw * 4 / 3;
        final File[] files = new File[to - from];
        for (int i = from; i < to; i++) {
            Item t = items.get(i);
            files[i - from] = t.f;
            // 转好的灰度图就是休眠时真正画的那张：有且和原图对得上就用它做缩略图（所见即所得，带透明的也不会预览成黑的）
            if (t.f != null && t.why == null && !t.key.equals("kindle") && SaverImage.cacheValid(t.key, t.f)) files[i - from] = SaverImage.cacheFile(t.key);
        }
        new Thread(new Runnable() {
            @Override public void run() {
                final Bitmap[] bm = new Bitmap[to - from];
                for (int i = from; i < to && my == gen; i++) bm[i - from] = thumb(files[i - from], cw, ch);
                handler.post(new Runnable() { @Override public void run() { if (my == gen && !isFinishing()) fill(from, to, bm, cw, ch); } });
            }
        }, "saver-thumbs").start();
    }

    private void fill(int from, int to, Bitmap[] bm, int cw, int ch) {
        grid.removeAllViews();
        recycleThumbs();
        for (Bitmap b : bm) if (b != null) gridThumbs.add(b);
        LinearLayout row = null;
        for (int i = 0; i < PER; i++) {
            if (i % COLS == 0) {
                row = new LinearLayout(this);
                row.setGravity(Gravity.CENTER_HORIZONTAL);
                grid.addView(row, new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1));
            }
            LinearLayout cell = new LinearLayout(this);
            cell.setOrientation(LinearLayout.VERTICAL);
            cell.setGravity(Gravity.CENTER_HORIZONTAL);
            LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.MATCH_PARENT, 1);
            lp.setMargins(dp(4), dp(4), dp(4), dp(4));
            row.addView(cell, lp);
            int idx = from + i;
            if (idx >= to) continue;
            final Item it = items.get(idx);
            boolean mark = manage && picked.contains(it.key);
            boolean sel = manage ? mark : selected(it);
            GradientDrawable bg = new GradientDrawable();
            bg.setColor(Color.WHITE);
            bg.setStroke(sel ? dp(4) : 2, Color.BLACK);
            cell.setBackground(bg);
            cell.setPadding(dp(4), dp(4), dp(4), dp(4));
            if (it.why != null) {
                TextView bad = Ui.text(this, "用不了\n" + shortWhy(it.why), 15, true);
                bad.setGravity(Gravity.CENTER);
                cell.addView(bad, new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1));
            } else if (bm[i] != null) {
                ImageView iv = new ImageView(this);
                iv.setImageBitmap(bm[i]);
                iv.setScaleType(ImageView.ScaleType.FIT_CENTER);
                cell.addView(iv, new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1));
            } else {
                TextView none = Ui.text(this, it.key.equals("kindle") ? "Kobo\n自带" : "无法预览", 18, true);
                none.setGravity(Gravity.CENTER);
                cell.addView(none, new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1));
            }
            String tag = manage ? (mark ? "[已选] " : it.key.equals("kindle") ? "[不能删] " : "") : sel ? "[当前] " : it.why != null ? "[用不了] " : "";
            TextView name = Ui.text(this, tag + it.label, 13, sel);
            name.setSingleLine(true);
            name.setEllipsize(android.text.TextUtils.TruncateAt.MIDDLE);
            name.setGravity(Gravity.CENTER);
            cell.addView(name, new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT));
            cell.setClickable(true);
            cell.setOnClickListener(new View.OnClickListener() {
                @Override public void onClick(View v) {
                    if (manage) { togglePick(it); return; }
                    if (it.why != null) {
                        new VeraDialog.Builder(ScreensaverActivity.this).title("这张图用不了")
                            .message(it.label + "\n\n" + it.why + "\n\n能用的格式：JPG、PNG、WEBP、BMP、GIF（扩展名大小写都行）。")
                            .positive("知道了", null).show();
                        return;
                    }
                    if (it.key.equals("kindle")) choose("kindle", null); else choose("one", it.key);
                }
            });
            cell.setOnLongClickListener(new View.OnLongClickListener() {
                @Override public boolean onLongClick(View v) {
                    if (!SaverDelete.deletable(it.key)) {
                        if (it.key.equals("kindle")) VeraToast.show(ScreensaverActivity.this, "Kobo 自带的不是文件，删不了");
                        return true;
                    }
                    if (!manage) { picked.clear(); picked.add(it.key); setManage(true); } else togglePick(it);
                    return true;
                }
            });
            Ui.fast(cell);
        }
    }

    // ---- 删除 ----

    private void setManage(boolean on) {
        if (deleting) return;
        manage = on;
        if (!on) picked.clear();
        hintText.setText(on ? HINT_MANAGE : HINT_PICK);
        actions.setVisibility(on ? View.GONE : View.VISIBLE);
        delRow.setVisibility(on ? View.VISIBLE : View.GONE);
        updateDelBtn();
        renderPage();
    }

    private void updateDelBtn() {
        if (delBtn == null) return;
        delBtn.setText(picked.isEmpty() ? "删除所选" : "删除所选（" + picked.size() + "）");
        delBtn.setEnabled(!picked.isEmpty());
    }

    private void togglePick(Item it) {
        if (!SaverDelete.deletable(it.key)) {
            VeraToast.show(this, it.key.equals("kindle") ? "Kobo 自带的不是文件，删不了" : "这个文件名不能在这里删");
            return;
        }
        if (!picked.remove(it.key)) picked.add(it.key);
        updateDelBtn();
        renderPage();
    }

    private void pickAll() {
        int n = 0;
        for (Item it : items) if (SaverDelete.deletable(it.key)) n++;
        if (picked.size() >= n) picked.clear();      // 已经全选：再点一次取消全选
        else for (Item it : items) if (SaverDelete.deletable(it.key)) picked.add(it.key);
        updateDelBtn();
        renderPage();
    }

    private void confirmDelete() {
        if (deleting || picked.isEmpty()) return;
        final List<String> keys = new ArrayList<String>(picked);
        List<String> all = new ArrayList<String>();
        for (Item it : items) all.add(it.key);
        new VeraDialog.Builder(this).title("删除屏保图片")
            .message(SaverDelete.confirmMessage(keys, SaverDelete.twins(picked, all)))
            .negative("不删", null)
            .positive("删除", new Runnable() { @Override public void run() { doDelete(keys); } }).show();
    }

    /** 后台逐张删：Android 的图自己删，USB 的图请宿主删（wa 请求 saverdel）；各自的转换缓存一起删。 */
    private void doDelete(final List<String> keys) {
        deleting = true;
        VeraToast.show(this, "正在删除…");
        new Thread(new Runnable() {
            @Override public void run() {
                final SaverDelete.Result r = new SaverDelete.Result();
                String cache = SaverImage.CACHE;
                for (String k : keys) {
                    String name = SaverDelete.nameOf(k), why;
                    if (k.startsWith("vd/")) {
                        byte[] raw = HostReq.run(ScreensaverActivity.this, "saverdel", name, null, 12000L);
                        why = SaverDelete.hostReply(raw == null ? null : new String(raw, java.nio.charset.Charset.forName("UTF-8")));
                    } else {
                        why = SaverDelete.deleteLocal(new File(SD_DIR, name));
                    }
                    if (why == null) { r.ok.add(k); SaverDelete.deleteCache(cache, k); }
                    else r.fail(k, why);
                }
                handler.post(new Runnable() { @Override public void run() { if (!isFinishing()) deleted(r); } });
            }
        }, "saver-delete").start();
    }

    private void deleted(SaverDelete.Result r) {
        deleting = false;
        java.util.Set<String> gone = r.okSet();
        for (java.util.Iterator<Item> i = items.iterator(); i.hasNext();) if (gone.contains(i.next().key)) i.remove();
        nSd = 0; nVd = 0;
        int usable = 0;
        for (Item it : items) {
            if (it.key.startsWith("sd/")) nSd++; else if (it.key.startsWith("vd/")) nVd++;
            if (!it.key.equals("kindle") && it.why == null) usable++;
        }
        picked.clear();
        picked.addAll(r.failed);                              // 没删掉的留着选中，方便重试
        // 正在用的那张删了：回到轮换（还有图）或 Kobo 自带，.vd-saver 里不留悬空引用
        String[] next = SaverDelete.choiceAfter(mode, file, gone, usable);
        if (next != null) choose(next[0], next[1]);
        if (!hasSavedChoice) mode = items.size() > 1 ? "rotate" : "kindle";
        if (r.failed.isEmpty()) setManage(false); else updateDelBtn();
        foundText.setText(found(nSd, nVd));
        showFound(); showMode();
        int pages = Math.max(1, (items.size() + PER - 1) / PER);
        if (pageNo >= pages) pageNo = pages - 1;
        renderPage();
        String msg = r.summary();
        if (r.failed.isEmpty()) VeraToast.show(this, msg);
        else new VeraDialog.Builder(this).title("有图片没删掉").message(msg).positive("知道了", null).show();
    }

    /** 格子里放得下的短原因（冒号前那半句）。 */
    static String shortWhy(String why) {
        int c = why.indexOf('：');
        String s = c > 0 ? why.substring(0, c) : why;
        return s.length() > 18 ? s.substring(0, 18) + "…" : s;
    }

    /**
     * 灰度、按格子大小缩小；坏图 / 太大的图返回 null（格子上写“无法预览”）。
     * 统一按 ARGB_8888 解码：webp / gif 带透明通道时，RGB_565 的透明处会变成黑色；有透明的先垫白底（和 SaverImage.convert 一样）。
     * 解出来几乎全黑（采样每个点都是黑，多半解码出了问题）也当作预览失败，不显示一块黑。
     */
    static Bitmap thumb(File f, int w, int h) {
        if (f == null || !f.isFile() || f.length() > SaverImage.MAX_BYTES) return null;
        try {
            BitmapFactory.Options o = new BitmapFactory.Options();
            o.inJustDecodeBounds = true;
            BitmapFactory.decodeFile(f.getPath(), o);
            int sw = o.outWidth, sh = o.outHeight;
            if (sw <= 0 || sh <= 0) return null;
            int s = 1;
            while (sw / (s * 2) >= w && sh / (s * 2) >= h) s *= 2;
            while ((long) (sw / s) * (sh / s) > 2_000_000L || sw / s > 2048 || sh / s > 2048) {
                if (s >= 1024) break;
                s *= 2;
            }
            o = new BitmapFactory.Options();
            o.inSampleSize = s;
            o.inPreferredConfig = Bitmap.Config.ARGB_8888;
            Bitmap bm = BitmapFactory.decodeFile(f.getPath(), o);
            if (bm == null) return null;
            bm = onWhite(bm);
            bm = SaverImage.upright(bm, f);   // 照片的 EXIF 方向（和转好的屏保图一样）
            // The grid only shows 8-bit gray on e-ink: halve the preview RAM on a 512 MB Kobo and
            // release the ARGB_8888 intermediate. onWhite() already returns RGB_565 for alpha images.
            if (bm.getConfig() != Bitmap.Config.RGB_565 && !bm.hasAlpha()) {
                Bitmap gray = bm.copy(Bitmap.Config.RGB_565, false);
                if (gray != null) { bm.recycle(); bm = gray; }
            }
            if (looksBlack(bm)) { bm.recycle(); return null; }
            return bm;
        } catch (Throwable t) {
            return null;
        }
    }

    /** 有透明通道的图垫白底（墨水屏上透明 = 白纸）。 */
    private static Bitmap onWhite(Bitmap b) {
        if (!b.hasAlpha()) return b;
        Bitmap r = Bitmap.createBitmap(b.getWidth(), b.getHeight(), Bitmap.Config.RGB_565);
        android.graphics.Canvas c = new android.graphics.Canvas(r);
        c.drawColor(Color.WHITE);
        c.drawBitmap(b, 0, 0, null);
        b.recycle();
        return r;
    }

    /** 采样 24×24 个点，几乎都是黑的（亮度 ≤ 3）就算“解码失败的黑块”。判断本身在 SaverFormat.blank（纯 Java，有单测）。 */
    private static boolean looksBlack(Bitmap b) {
        int w = b.getWidth(), h = b.getHeight(), n = 24;
        if (w < 1 || h < 1) return true;
        int[] lum = new int[n * n];
        for (int j = 0; j < n; j++) for (int i = 0; i < n; i++) lum[j * n + i] = SaverFormat.gray(b.getPixel(Math.min(w - 1, i * w / n), Math.min(h - 1, j * h / n)) | 0xff000000);
        return SaverFormat.blank(lum);
    }

    /** 从内部存储（Pictures、Download、Kobo 的 documents……）挑一张，复制进 /sdcard/Screensaver/ 并设成“只用这一张”。 */
    private void importImage() {
        new Thread(new Runnable() {
            @Override public void run() {
                final List<File> all = Theme.findImages();
                final List<File> imgs = new ArrayList<File>();
                for (File f : all) if (!SD_DIR.equals(f.getParent()) && isImage(f.getName())) imgs.add(f);
                handler.post(new Runnable() {
                    @Override public void run() {
                        if (isFinishing()) return;
                        if (imgs.isEmpty()) {
                            new VeraDialog.Builder(ScreensaverActivity.this).title("导入屏保图片")
                                .message("没有找到 jpg / png / webp / bmp / gif 图片。可通过 USB MTP 放入 VeraDroid/Screensaver，或放入 Kobo Onboard/.adds/Veradroid-Libra2/screensaver。")
                                .positive("知道了", null).show();
                            return;
                        }
                        String[] names = new String[imgs.size()];
                        for (int i = 0; i < names.length; i++) names[i] = imgs.get(i).getName() + "\n" + Theme.placeLabel(imgs.get(i)) + " · " + Math.max(1, imgs.get(i).length() / 1024) + " KB";
                        new VeraDialog.Builder(ScreensaverActivity.this).title("导入屏保图片").items(names, new VeraDialog.OnPick() {
                            @Override public void onPick(int which) { copyIn(imgs.get(which)); }
                        }).negative("取消", null).show();
                    }
                });
            }
        }, "saver-find").start();
    }

    /**
     * 拷进 Android 的 Screensaver 文件夹再设成屏保。拷贝放在后台线程：图可能是几 MB 的 PNG，源可能在 Kobo 的书库（FUSE）上，
     * 以前在主线程上拷，点完要卡好几秒（触摸 5 秒没回应就是 ANR）。拷完回到主线程选中、刷新列表。
     */
    private void copyIn(final File src) {
        VeraToast.show(this, "正在导入…");
        new Thread(new Runnable() {
            @Override public void run() {
                String err = null, nm = null;
                String bad = SaverImage.check(src);
                if (bad != null) err = bad;
                else try {
                    File dir = new File(SD_DIR);
                    dir.mkdirs();
                    nm = src.getName().replaceAll("[^A-Za-z0-9._\\-\\u4e00-\\u9fa5]", "_");
                    File dst = new File(dir, nm);
                    InputStream in = new FileInputStream(src);
                    OutputStream out = new FileOutputStream(dst);
                    try {
                        byte[] buf = new byte[65536];
                        int n;
                        while ((n = in.read(buf)) > 0) out.write(buf, 0, n);
                    } finally { in.close(); out.close(); }
                    dst.setReadable(true, false);
                    int[] pn = SaverImage.panel(ScreensaverActivity.this);
                    String why = SaverImage.convert("sd/" + nm, dst, pn[0], pn[1]);
                    if (why != null) { dst.delete(); err = why; }
                } catch (Exception e) { err = String.valueOf(e.getMessage()); }
                final String e = err, name = nm;
                handler.post(new Runnable() {
                    @Override public void run() {
                        if (isFinishing()) return;
                        if (e != null) { VeraToast.show(ScreensaverActivity.this, "导入失败：" + e); return; }
                        choose("one", "sd/" + name);
                        load();
                        for (int i = 0; i < items.size(); i++) if (items.get(i).key.equals("sd/" + name)) { pageNo = i / PER; renderPage(); break; }
                        VeraToast.show(ScreensaverActivity.this, "已导入并设为屏保");
                    }
                });
            }
        }, "saver-import").start();
    }
}
