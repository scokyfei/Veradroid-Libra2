package com.veradroid.home;

import android.content.Intent;
import android.content.SharedPreferences;
import android.content.pm.ResolveInfo;
import android.os.Build;
import android.view.Gravity;
import android.view.View;
import android.view.ViewGroup;
import android.widget.LinearLayout;
import android.widget.TextView;

import java.util.ArrayList;
import java.util.List;
import java.util.Map;

/**
 * 方块风格“我的”下面的设置页：用步进器“‹ 值 ›”和方块级别条，不用滑条；每页几个黑底标题分组。
 * 这里只放最常用的几项，偏好键和宿主设置键都是现有的（KFB_SMOOTH / KFB_FLASH / KFB_CONTRAST / KFB_INVERT /
 * RETURN_MODE / TIME_12_24、light / warmth / sleeptime 命令）；其余的从每页最下面“更多…”进经典设置的对应分类，一项不少。
 */
final class BlocksSettings {
    private final BlocksHome h;
    private final HomeActivity a;
    private final SharedPreferences prefs;

    static final String[] SMOOTH_L = { "跟随", "流畅", "均衡", "画质" };
    static final String[] FLASH_L = { "不按页数", "每页", "3 页", "6 页", "8 页", "10 页", "20 页" };
    static final String[] FLASH_V = { "0", "1", "3", "6", "8", "10", "20" };
    static final String[] CONTRAST_L = { "1.0 柔和", "1.3 标准", "1.6 较黑", "1.9 很黑", "2.2 最黑" };
    static final String[] CONTRAST_V = { "1.0", "1.3", "1.6", "1.9", "2.2" };
    static final String[] SLEEP_L = { "5 分钟", "10 分钟", "15 分钟", "30 分钟", "1 小时", "永不" };
    static final int[] SLEEP_S = { 300, 600, 900, 1800, 3600, 0 };
    static final String[] RETURN_L = { "挂起", "关闭" };
    static final String[] RETURN_V = { "freeze", "off" };
    static final String[] TIME_L = { "跟随 Kobo", "24 小时", "12 小时" };
    static final String[] TIME_V = { "auto", "24", "12" };
    static final String[] MODE_L = { "均衡", "灰度最准", "最快", "自动" };
    static final String[] MODE_V = { "0", "1", "2", "3" };
    static final String[] DARKCRUSH_L = { "关", "轻", "标准", "强" };
    static final String[] DARKCRUSH_V = { "0", "24", "36", "48" };
    static final String[] FONTGAMMA_L = { "关", "轻度", "适中", "浓郁" };
    static final String[] FONTGAMMA_V = { "0", "1", "2", "3" };
    static final String[] KEYLONG_L = { "关", "全刷消残影", "返回", "快捷面板", "回桌面", "切换应用", "夜间反色", "开关前光", "前光调亮", "前光调暗", "截屏", "开关Wi-Fi", "立即休眠", "返回Kobo" };
    static final String[] KEYLONG_V = { "none", "clear", "back", "panel", "home", "switch", "invert", "frontlight", "light+", "light-", "screenshot", "wifi", "sleep", "kindle" };
    static final String[] KEYLONG_MS_L = { "0.35 秒", "0.5 秒", "0.7 秒", "1.0 秒" };
    static final String[] KEYLONG_MS_V = { "350", "500", "700", "1000" };
    static final String[] KEYMAP_L = { "音量键（推荐）", "翻页键", "方向键" };
    static final String[] KEYMAP_V = { "volume", "page", "dpad" };
    static final String[] WIFIPS_L = { "自动（推荐）", "始终省电", "保持全速" };
    static final String[] WIFIPS_V = { "auto", "on", "off" };
    static final String[] FLTO_L = { "关", "1 分钟", "2 分钟", "3 分钟", "5 分钟", "10 分钟" };
    static final String[] FLTO_V = { "0", "60", "120", "180", "300", "600" };
    static final String[] PWRSHORT_L = { "休眠 / 唤醒", "开关前光", "全局刷新", "回到桌面", "快捷面板", "无" };
    static final String[] PWRSHORT_V = { "power", "frontlight", "clear", "home", "panel", "none" };
    static final String[] PWRLONG_L  = { "无（同短按）", "关机", "重启设备", "返回 Kobo", "立即休眠", "开关前光", "全局刷新", "截屏" };
    static final String[] PWRLONG_V  = { "none", "poweroff", "reboot", "kindle", "sleep", "frontlight", "clear", "screenshot" };
    static final String[] IDLECAP_L = { "关", "10 秒（默认）", "20 秒", "30 秒" };
    static final String[] IDLECAP_V = { "0", "10000", "20000", "30000" };
    static final String[] ROTATE_L = { "竖屏 0°", "倒过来 180°", "横屏 90°", "横屏 270°" };
    static final String[] ROTATE_V = { "0", "180", "90", "270" };
    static final String[] REAGL_L = { "三成", "翻页（默认）", "一半", "七成", "接近整屏" };
    static final String[] REAGL_V = { "30", "35", "50", "70", "85" };
    static final String[] SETTLE_L = { "关", "快 50ms", "标准 120ms", "强 250ms" };
    static final String[] SETTLE_V = { "0", "50", "120", "250" };
    static final String[] ANIMSTEP_L = { "极速（4 步）", "快（6 步）", "标准（8 步）", "细腻（12 步）", "慢（24 步）" };
    static final String[] ANIMSTEP_V = { "4", "6", "8", "12", "24" };
    static final String[] ANIMDIR_L = { "跟随手势", "左滑", "右滑", "上滑", "下滑" };
    static final String[] ANIMDIR_V = { "1", "2", "3", "4", "5" };
    static final String[] DITHER_L = { "关", "Floyd", "Atkinson", "有序点阵" };
    static final String[] DITHER_V = { "0", "1", "2", "3" };
    static final String[] DNS_L = { "自动", "阿里 DNS", "腾讯 DNS", "Google DNS" };
    static final String[] DNS_V = { "auto", "aliyun", "tencent", "google" };
    static final String[] XFER_IDLE_L = { "15 分钟", "30 分钟", "1 小时" };
    static final int[] XFER_IDLE_V = { 15, 30, 60 };
    static final String[] GCN_L = { "关", "20 次", "30 次", "50 次" };
    static final String[] GCN_V = { "0", "20", "30", "50" };
    static final String[] FONT_L = { "小", "标准", "大", "特大" };
    static final float[] FONT_S = { 0.85f, 1.0f, 1.15f, 1.3f };

    BlocksSettings(BlocksHome home) { h = home; a = home.a; prefs = home.prefs; }

    BlocksSettings(HomeActivity activity) {
        h = null;
        a = activity;
        prefs = Store.prefs(a, "home");
    }

    private int dp(int v) { return Ui.dp(a, v); }

    static final String[] CAT_EN = { "Wi-Fi & Bluetooth", "Display & refresh", "Gestures", "Apps & home", "Transfer", "Device & manage", "About" };

    String sig(int key) {
        if (BlocksHome.isCat(key)) {
            int t = key - BlocksHome.S_CATS - 1;
            // “关于”页显示可用内存：每分钟算新的一次；其余按设置文件 + 偏好（和经典设置页同一个签名）
            return a.settingsSig() + (t == HomeActivity.CAT_ABOUT_ ? "|" + System.currentTimeMillis() / 60000 : "");
        }
        if (key == BlocksHome.S_SETTINGS) return String.valueOf(BluetoothActivity.supported());
        Map<String, String> st = HostLink.kv(HostLink.CTL + "status");
        String cfg = new java.util.TreeMap<String, String>(HostLink.kv(HostLink.KFB + "settings")).toString();
        switch (key) {
        case BlocksHome.S_DISPLAY:
            return cfg + "|" + AppFont.user(a) + "|" + prefs.getString("system_font_name", "")
                + (HostLink.isKobo() ? "" : "|" + st.get("light") + st.get("warmth") + st.get("lightmax") + st.get("haslight") + st.get("haswarmth"));
        case BlocksHome.S_DISPLAY_ADV: return cfg + "|" + prefs.getBoolean("flashui", false) + "|" + prefs.getString("system_font_name", "") + "|" + prefs.getBoolean("system_font_all", true);
        case BlocksHome.S_FONT_MANAGEMENT: return String.valueOf(prefs.getBoolean("system_font_all", true));
        case BlocksHome.S_CONTROLS: return cfg;
        case BlocksHome.S_KEYS:
        case BlocksHome.S_POWER_ADV: return cfg;
        case BlocksHome.S_POWER:
            return cfg + "|" + st.get("sleep") + "|" + prefs.getBoolean("clock12", false)
                + "|" + prefs.getInt(Cleaner.LIMIT_KEY, Cleaner.defaultLimit()) + "|" + java.util.Calendar.getInstance().get(java.util.Calendar.DAY_OF_YEAR);
        case BlocksHome.S_NETWORK_ADV: return cfg + "|" + st.get("lanip") + "|" + st.get("ssh");
        case BlocksHome.S_STORAGE: return cfg + "|" + st.get("wifi") + "|" + st.get("lanip") + "|" + st.get("ssh")
            + "|" + st.get("bton") + "|" + st.get("btdev") + "|" + st.get("btaudio") + "|" + st.get("usbmtp")
            + "|" + st.get("usbconn") + "|" + st.get("extpwr") + "|" + st.get("charging") + "|" + Transfer.get(a).running()
            + "|" + prefs.getInt("xfer_idle", 30) + (HostLink.isKobo() ? "" : "|" + AdbWifi.on() + "|" + BlocksHome.storageUsed());
        case BlocksHome.S_UI: return prefs.getString("name", "VeraDroid") + "|" + prefs.getString("quick", "") + "|" + prefs.getString("panelname", "") + "|" + Fonts.weight(a) + "|" + Blocks.caps(a) + "|" + Blocks.anim(a) + "|" + Blocks.on(a) + "|" + prefs.getInt("size", 1) + "|" + prefs.getBoolean("statusbar", true);
        case BlocksHome.S_LAYOUT:
        case BlocksHome.S_WALLPAPER: return a.settingsSig() + "|" + Theme.version();
        case BlocksHome.S_PERFORMANCE: return cfg + "|" + prefs.getInt(Cleaner.LIMIT_KEY, Cleaner.defaultLimit()) + "|" + compileSummary();
        case BlocksHome.S_DEVICE_INFO: return cfg + "|" + st.get("instance") + "|" + st.get("sysversion") + "|" + System.currentTimeMillis() / 60000;
        case BlocksHome.S_CARDS: return prefs.getString(BlocksCards.KEY, BlocksCards.DEFAULT) + prefs.getString("blk_quick", "") + prefs.getString("wx_city", "") + prefs.getString("blk_readers", "") + a.appsVersion();
        case BlocksHome.S_FIRMWARE_CONFIG:
            return st.get("sysversion") + "|" + st.get("offline_upd") + "|" + st.get("offline_upd_file")
                + "|" + st.get("offline_upd_src") + "|" + st.get("offline_upd_newer");
        case BlocksHome.S_ABOUT:
            if (HostLink.isKobo()) return String.valueOf(BlocksHome.storageUsed());
            // fall through
        default: return cfg + "|" + prefs.getString("name", "VeraDroid") + "|" + Token.bound(a) + "|" + Token.user(a) + "|" + a.appsVersion()
            + "|" + st.get("sysversion") + "|" + st.get("offline_upd") + "|" + st.get("offline_upd_file") + "|" + st.get("offline_upd_newer")
            + "|" + (System.currentTimeMillis() / 60000);
        }
    }

    View build(int key) {
        if (BlocksHome.isCat(key)) {
            int t = key - BlocksHome.S_CATS - 1;
            if (t == 2 && HostLink.isKobo()) return gestures(t);
            return shell(t < 0 ? "All settings" : CAT_EN[t], HomeActivity.catName(t), (LinearLayout) a.blocksCategory(t));
        }
        switch (key) {
        case BlocksHome.S_DISPLAY: return display();
        case BlocksHome.S_DISPLAY_ADV: return displayAdv();
        case BlocksHome.S_FONT_MANAGEMENT: return shell("Fonts", "字体管理", fontManagement());
        case BlocksHome.S_CONTROLS: return controls();
        case BlocksHome.S_POWER: return power();
        case BlocksHome.S_STORAGE: return storage();
        case BlocksHome.S_UI: return appearance();
        case BlocksHome.S_CARDS: return cards();
        case BlocksHome.S_SETTINGS: return settingsHome();
        case BlocksHome.S_KEYS: return keySettings();
        case BlocksHome.S_IME: return inputMethods();
        case BlocksHome.S_POWER_ADV: return powerAdvanced();
        case BlocksHome.S_NETWORK_ADV: return networkAdvanced();
        case BlocksHome.S_LAYOUT: return shell("Layout & icons", "布局与图标", a.koboAppearanceSection(false));
        case BlocksHome.S_WALLPAPER: return shell("Wallpaper & status bar", "壁纸与状态栏", a.koboAppearanceSection(true));
        case BlocksHome.S_PERFORMANCE: return performance();
        case BlocksHome.S_DIAGNOSTICS: return diagnostics();
        case BlocksHome.S_DEVICE_INFO: return deviceInfo();
        case BlocksHome.S_FIRMWARE_CONFIG: return firmwareConfig();
        default: return about();
        }
    }

    /** 设置页的外壳：标题区（右边一个返回方块）+ 可以翻页的内容。 */
    private LinearLayout shell(String en, String zh, LinearLayout content) {
        LinearLayout pg = new LinearLayout(a);
        pg.setOrientation(LinearLayout.VERTICAL);
        pg.addView(Blocks.pageHead(a, en, zh, Blocks.navigationButtons(a, null, new View.OnClickListener() {
            @Override public void onClick(View v) { h.back(); }
        }, HostLink.isKobo())));
        pg.addView(h.paged(content), new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1));
        return pg;
    }

    private LinearLayout content() {
        LinearLayout l = new LinearLayout(a);
        l.setOrientation(LinearLayout.VERTICAL);
        l.setPadding(dp(16), 0, dp(16), dp(8));
        return l;
    }

    /** 一个分组：黑底标题条 + 外框，里面的行用细线隔开。 */
    private LinearLayout group(LinearLayout content, String title) {
        LinearLayout g = new LinearLayout(a);
        g.setOrientation(LinearLayout.VERTICAL);
        g.setBackground(Blocks.frame(a));
        int st = Blocks.stroke(a), sh = Blocks.shade(a);
        g.setPadding(st, st, st + sh, st + sh);
        g.addView(Blocks.header(a, title));
        content.addView(g, Blocks.gap(a, content.getChildCount() == 0 ? 4 : 14));
        return g;
    }

    private void add(LinearLayout g, View row) {
        if (g.getChildCount() > 1) g.addView(Blocks.hair(a));
        g.addView(row, Blocks.match());
    }

    View topic(String title, String hint, View.OnClickListener listener) {
        View card = Blocks.navRow(a, title, hint, listener);
        card.setBackground(Blocks.frame(a));
        card.setPadding(dp(12), dp(10), dp(8) + Blocks.shade(a), dp(10) + Blocks.shade(a));
        return card;
    }

    private void addTopic(LinearLayout c, String title, String hint, final int page) {
        c.addView(topic(title, hint, new View.OnClickListener() {
            @Override public void onClick(View v) { h.push(page); }
        }), Blocks.gap(a, 8));
    }

    private View settingsHome() {
        LinearLayout c = content();
        addTopic(c, "显示与阅读", "刷新 · 字体 · 残影", BlocksHome.S_DISPLAY);
        addTopic(c, "按键与输入", "翻页键 · 手势 · 输入法", BlocksHome.S_CONTROLS);
        addTopic(c, "休眠与锁屏", "休眠 · 息灯 · 屏保 · PIN", BlocksHome.S_POWER);
        addTopic(c, "连接与传书", BluetoothActivity.supported() ? "Wi-Fi · 蓝牙 · 传书" : "Wi-Fi · 传书", BlocksHome.S_STORAGE);
        addTopic(c, "桌面与外观", "首页卡片 · 快捷面板 · 布局", BlocksHome.S_UI);
        addTopic(c, "系统与维护", "存储 · 升级 · 备份", BlocksHome.S_ABOUT);
        return shell("Settings", "设置", c);
    }

    /** 标签在左、宽控件（级别条 / 分段）占满右边的一行。 */
    private LinearLayout wideRow(String zh, String en, View control) {
        LinearLayout r = new LinearLayout(a);
        r.setGravity(Gravity.CENTER_VERTICAL);
        r.setPadding(dp(12), dp(8), dp(10), dp(8));
        r.setMinimumHeight(dp(60));
        LinearLayout left = new LinearLayout(a);
        left.setOrientation(LinearLayout.VERTICAL);
        left.addView(Ui.text(a, zh, 17, true));
        left.addView(Blocks.cap(a, en));
        r.addView(left, Blocks.lp(dp(104), ViewGroup.LayoutParams.WRAP_CONTENT));
        r.addView(control, Blocks.weight(1));
        return r;
    }

    private static int idx(String[] vals, String cur, int def) {
        for (int i = 0; i < vals.length; i++) if (vals[i].equals(cur)) return i;
        return def;
    }

    private void host(String kv) { if (!HostLink.settings(kv + "\n")) VeraToast.show(a, "保存失败"); }

    private View toggle(boolean on, Icons.Toggle.Listener l) { return new Blocks.Switch(a, on, l); }

    // ------------------------------------------------------------------ 1. 显示与阅读画质

    private View display() {
        LinearLayout c = displayContent(
            new Runnable() { @Override public void run() { h.push(BlocksHome.S_DISPLAY_ADV); } },
            new Runnable() { @Override public void run() { h.push(BlocksHome.S_FONT_MANAGEMENT); } });
        return shell("System / display", HostLink.isKobo() ? "显示与阅读" : "显示与阅读画质", c);
    }

    LinearLayout displayContent(final Runnable openAdvanced, final Runnable openFonts) {
        LinearLayout c = content();
        final Map<String, String> cfg = HostLink.kv(HostLink.KFB + "settings");
        boolean kobo = HostLink.isKobo();
        if (!kobo) addFrontlight(c);
        LinearLayout g = group(c, "刷新与画质");
        int sm = Math.max(0, Math.min(3, HostLink.num(cfg, "KFB_SMOOTH", 0)));
        LinearLayout smRow = new LinearLayout(a);
        smRow.setOrientation(LinearLayout.VERTICAL);
        smRow.setPadding(dp(12), dp(8), dp(10), dp(10));
        smRow.addView(Ui.text(a, "刷新档位", 17, true));
        smRow.addView(Blocks.cap(a, "Refresh profile"));
        if (!kobo) {
            TextView smHint = Ui.text(a, "流畅：先快刷再补灰度 · 均衡：一次刷完 · 画质：最干净（跟随 = 用高级显示设置）", 12, false);
            smHint.setPadding(0, dp(2), 0, dp(6));
            smRow.addView(smHint);
        }
        final String[] modes = kobo ? new String[] { "1", "2", "3", "0" } : new String[] { "0", "1", "2", "3" };
        String[] labels = kobo ? new String[] { "流畅", "均衡", "画质", "自定义" } : SMOOTH_L;
        smRow.addView(new Blocks.SegBar(a, labels, idx(modes, String.valueOf(sm), 0), new Blocks.SegBar.Listener() {
            @Override public void onPick(int i) { host("KFB_SMOOTH=" + modes[i]); } }), Blocks.match());
        add(g, smRow);
        add(g, Blocks.row(a, kobo ? "全刷间隔" : "全刷周期", "Full refresh period", new Blocks.Stepper(a,
            kobo ? new String[] { "不按页数", "每页", "每 3 页", "每 6 页", "每 8 页", "每 10 页", "每 20 页" } : FLASH_L,
            idx(FLASH_V, cfg.get("KFB_FLASH"), 3), new Blocks.Stepper.Listener() {
                @Override public void onStep(int i) { host("KFB_FLASH=" + FLASH_V[i]); } })));
        if (!kobo) addContrast(g, cfg);
        add(g, Blocks.row(a, kobo ? "夜间反色" : "反色", "Invert", toggle("1".equals(cfg.get("KFB_INVERT")), new Icons.Toggle.Listener() {
            @Override public void onToggle(boolean on) { host("KFB_INVERT=" + (on ? 1 : 0)); } })));
        if (!kobo) {
            int am = HostLink.num(cfg, "KFB_ANIM_MODE", 0);
            final int animLast = am > 0 ? am : 1;
            add(g, Blocks.row(a, "翻页动画", "Reading page turns only", toggle(am > 0, new Icons.Toggle.Listener() {
                @Override public void onToggle(boolean on) { host("KFB_ANIM_MODE=" + (on ? animLast : 0)); } })));
            add(g, Blocks.row(a, "立即整屏刷新", "Clear ghosting", Blocks.button(a, "刷新", false, new View.OnClickListener() {
                @Override public void onClick(View v) { HostLink.cmd("clear"); } })));
        }
        LinearLayout fg = group(c, kobo ? "文字与字体" : "文字与插图");
        if (kobo) addSystemFont(fg);
        float fs = AppFont.user(a);
        int fi = 0;
        for (int i = 0; i < FONT_S.length; i++) if (Math.abs(FONT_S[i] - fs) < Math.abs(FONT_S[fi] - fs)) fi = i;
        add(fg, Blocks.row(a, kobo ? "默认应用字号" : "应用字号", "App font size", new Blocks.Stepper(a, FONT_L, fi, new Blocks.Stepper.Listener() {
            @Override public void onStep(int i) { AppFont.setUser(a, FONT_S[i]); } })));
        if (kobo) {
            add(fg, Blocks.row(a, "文字笔锋加黑", "Glyph edge darkening", new Blocks.Stepper(a, FONTGAMMA_L, idx(FONTGAMMA_V, cfg.get("KFB_FONT_GAMMA"), 2), new Blocks.Stepper.Listener() {
                @Override public void onStep(int i) { host("KFB_FONT_GAMMA=" + FONTGAMMA_V[i]); } })));
            c.addView(topic("高级刷新", "局部刷新 · 图片灰度 · 抖动 · 翻页动画", new View.OnClickListener() {
                @Override public void onClick(View v) { openAdvanced.run(); } }), Blocks.gap(a, 8));
            c.addView(topic("字体管理", "导入 · 下载 · 管理字体", new View.OnClickListener() {
                @Override public void onClick(View v) { openFonts.run(); } }), Blocks.gap(a, 8));
            c.addView(topic("按应用设置", "单独设置刷新 · 对比度 · 字号", new View.OnClickListener() {
                @Override public void onClick(View v) { appDisplayPicker(); } }), Blocks.gap(a, 8));
        } else {
            add(fg, Blocks.navRow(a, "应用优化", "单独给某个应用设刷新、全刷、对比度、字号、保持后台", new View.OnClickListener() {
                @Override public void onClick(View v) { appDisplayPicker(); } }));
            c.addView(Blocks.navRow(a, "高级显示设置", "夜间波形 · 残影控制 · 局部刷新 · 浅色过滤 · 系统字体", new View.OnClickListener() {
                @Override public void onClick(View v) { openAdvanced.run(); } }), Blocks.gap(a, 14));
        }
        return c;
    }

    private void addFrontlight(LinearLayout c) {
        final Map<String, String> st = HostLink.kv(HostLink.CTL + "status");
        int max = HostLink.num(st, "lightmax", 24);
        if (HostLink.num(st, "haslight", 1) == 1) {
            LinearLayout g = group(c, "屏幕光");
            Blocks.BlockBar cool = new Blocks.BlockBar(a, 12);
            cool.setMax(max);
            cool.setValue(HostLink.num(st, "light", 0));
            cool.setListener(new Blocks.BlockBar.Listener() { @Override public void onCommit(int v) { HostLink.cmd("light " + v); } });
            add(g, wideRow("亮度", "Front light", cool));
            if (HostLink.num(st, "haswarmth", 0) == 1) {
                Blocks.BlockBar warm = new Blocks.BlockBar(a, 12);
                warm.setMax(max);
                warm.setValue(HostLink.num(st, "warmth", 0));
                warm.setListener(new Blocks.BlockBar.Listener() { @Override public void onCommit(int v) { HostLink.cmd("warmth " + v); } });
                add(g, wideRow("暖光", "Warm light", warm));
            }
        }
    }

    private void addContrast(LinearLayout g, Map<String, String> cfg) {
        add(g, Blocks.row(a, "对比度", "Contrast", new Blocks.Stepper(a, CONTRAST_L, idx(CONTRAST_V, cfg.get("KFB_CONTRAST"), 1), new Blocks.Stepper.Listener() {
            @Override public void onStep(int i) { host("KFB_CONTRAST=" + CONTRAST_V[i]); } })));
    }

    // ------------------------------------------------------------------ 1b. 高级显示设置

    private View displayAdv() {
        LinearLayout c = displayAdvContent();
        return shell("Display / advanced", HostLink.isKobo() ? "高级刷新" : "高级显示设置", c);
    }

    LinearLayout displayAdvContent() {
        LinearLayout c = content();
        final Map<String, String> cfg = HostLink.kv(HostLink.KFB + "settings");
        final boolean kobo = HostLink.isKobo();
        if (kobo) {
            LinearLayout ng = group(c, "夜间与残影");
            add(ng, Blocks.row(a, "夜间原生波形", "Eclipse GLKW16 / GCK16", toggle(!"0".equals(cfg.get("KFB_ECLIPSE")), new Icons.Toggle.Listener() {
                @Override public void onToggle(boolean on) { host("KFB_ECLIPSE=" + (on ? 1 : 0)); } })));
            add(ng, Blocks.row(a, "暗底压纯黑", "Dark background crush", new Blocks.Stepper(a, DARKCRUSH_L, idx(DARKCRUSH_V, cfg.get("KFB_DARKCRUSH"), 2), new Blocks.Stepper.Listener() {
                @Override public void onStep(int i) { host("KFB_DARKCRUSH=" + DARKCRUSH_V[i]); } })));
            add(ng, Blocks.row(a, "大图后自动清残影", "Auto flash after images", toggle(!"0".equals(cfg.get("KFB_HEAVY_FLASH")), new Icons.Toggle.Listener() {
                @Override public void onToggle(boolean on) { host("KFB_HEAVY_FLASH=" + (on ? 1 : 0)); } })));
            add(ng, Blocks.row(a, "非翻页定时全刷", "UI ghosting cleanup", new Blocks.Stepper(a, GCN_L, idx(GCN_V, cfg.get("KFB_GCN"), 0), new Blocks.Stepper.Listener() {
                @Override public void onStep(int i) { host("KFB_GCN=" + GCN_V[i]); } })));
            add(ng, Blocks.row(a, "切换应用首屏全刷", "Full refresh on app switch", toggle("1".equals(cfg.get("KFB_NEWWIN")), new Icons.Toggle.Listener() {
                @Override public void onToggle(boolean on) { host("KFB_NEWWIN=" + (on ? 1 : 0)); } })));
            add(ng, Blocks.row(a, "换页后整屏刷新", "Full flash on launcher page flip", toggle(prefs.getBoolean("flashui", false), new Icons.Toggle.Listener() {
                @Override public void onToggle(boolean on) { prefs.edit().putBoolean("flashui", on).commit(); } })));
        }
        LinearLayout wf = group(c, "画面与波形细节");
        int smNow = HostLink.num(cfg, "KFB_SMOOTH", 0);
        if (smNow > 0) {
            String custom = kobo ? "自定义" : "跟随";
            TextView smn = Ui.text(a, "当前由刷新档位决定局部刷新方式和整页阈值。要单独调整，请先将刷新档位设为「" + custom + "」。", 12, false);
            smn.setPadding(dp(12), dp(8), dp(12), dp(8));
            add(wf, smn);
        }
        add(wf, Blocks.row(a, "局部刷新方式", "Partial update", new Blocks.Stepper(a, MODE_L, idx(MODE_V, cfg.get("KFB_MODE"), 0), new Blocks.Stepper.Listener() {
            @Override public void onStep(int i) { host("KFB_MODE=" + MODE_V[i]); } })));
        add(wf, Blocks.row(a, "快速滑动", "Scroll with DU then clean up", toggle(!"0".equals(cfg.get("KFB_SCROLLDU")) && cfg.get("KFB_SCROLLDU") != null, new Icons.Toggle.Listener() {
            @Override public void onToggle(boolean on) { host("KFB_SCROLLDU=" + (on ? 300 : 0)); } })));
        add(wf, Blocks.row(a, "图片灰度", "16-level gray for partial image regions", toggle(!"0".equals(cfg.get("KFB_IMG")) && cfg.get("KFB_IMG") != null, new Icons.Toggle.Listener() {
            @Override public void onToggle(boolean on) { host("KFB_IMG=" + (on ? 25 : 0)); } })));
        add(wf, Blocks.row(a, "多大算整页", "REAGL full-page threshold", new Blocks.Stepper(a, REAGL_L, idx(REAGL_V, cfg.get("KFB_REAGL_MIN"), 1), new Blocks.Stepper.Listener() {
            @Override public void onStep(int i) { host("KFB_REAGL_MIN=" + REAGL_V[i]); } })));
        add(wf, Blocks.row(a, "滑动刷新合并", "Frame settle coalescing", new Blocks.Stepper(a, SETTLE_L, idx(SETTLE_V, cfg.get("KFB_SETTLE"), 1), new Blocks.Stepper.Listener() {
            @Override public void onStep(int i) { host("KFB_SETTLE=" + SETTLE_V[i]); } })));
        String[] animLabels = kobo ? new String[] { "关", "跟随手势", "左滑", "右滑", "上滑", "下滑" } : ANIMDIR_L;
        final String[] animValues = kobo ? new String[] { "0", "1", "2", "3", "4", "5" } : ANIMDIR_V;
        add(wf, Blocks.row(a, kobo ? "翻页动画" : "翻页动画方向", "Reading page turns only", new Blocks.Stepper(a, animLabels, idx(animValues, cfg.get("KFB_ANIM_MODE"), 0), new Blocks.Stepper.Listener() {
            @Override public void onStep(int i) { host("KFB_ANIM_MODE=" + animValues[i]); } })));
        add(wf, Blocks.row(a, "翻页动画速度", "Page-turn wipe steps", new Blocks.Stepper(a, ANIMSTEP_L, idx(ANIMSTEP_V, cfg.get("KFB_ANIM_STEPS"), 2), new Blocks.Stepper.Listener() {
            @Override public void onStep(int i) { host("KFB_ANIM_STEPS=" + ANIMSTEP_V[i]); } })));
        add(wf, Blocks.row(a, "全局灰度抖动", "Global dithering", new Blocks.Stepper(a, DITHER_L, idx(DITHER_V, cfg.get("KFB_DITHER"), 0), new Blocks.Stepper.Listener() {
            @Override public void onStep(int i) { host("KFB_DITHER=" + DITHER_V[i]); } })));
        add(wf, Blocks.row(a, "浅色过滤", "Light-colour filter", new Blocks.Stepper(a, Panel.LIGHTF_L, idx(Panel.LIGHTF_V, cfg.get("KFB_LIGHTF"), 0), new Blocks.Stepper.Listener() {
            @Override public void onStep(int i) { host("KFB_LIGHTF=" + Panel.LIGHTF_V[i]); } })));
        add(wf, Blocks.row(a, "深色加深", "Darken light text", toggle("1".equals(cfg.get("KFB_DARKEN")), new Icons.Toggle.Listener() {
            @Override public void onToggle(boolean on) { host("KFB_DARKEN=" + (on ? 1 : 0)); } })));
        if (kobo) {
            addContrast(wf, cfg);
            add(wf, Blocks.row(a, "插图智能抖动", "Dither grayscale illustrations", toggle(!"0".equals(cfg.get("KFB_IMG_DITHER")), new Icons.Toggle.Listener() {
                @Override public void onToggle(boolean on) { host("KFB_IMG_DITHER=" + (on ? 1 : 0)); } })));
            add(wf, Blocks.row(a, "全局 NEON 文字加速", "NEON text engine", toggle(!"0".equals(cfg.get("KFB_SKIA_OPT")), new Icons.Toggle.Listener() {
                @Override public void onToggle(boolean on) { host("KFB_SKIA_OPT=" + (on ? 1 : 0)); } })));
        } else {
            LinearLayout sf = group(c, "文字渲染与系统字体");
            addSystemFont(sf);
            addFontManagement(sf);
        }
        return c;
    }

    private void addSystemFont(LinearLayout group) {
        add(group, Blocks.navRow(a, "系统字体", "当前：" + prefs.getString("system_font_name", "系统默认"), new View.OnClickListener() {
            @Override public void onClick(View v) { a.fontDialog(); } }));
    }

    LinearLayout fontManagement() {
        LinearLayout c = content();
        addFontManagement(group(c, "字体来源与范围"));
        return c;
    }

    private void addFontManagement(LinearLayout group) {
        add(group, Blocks.navRow(a, "字体商店", "下载或管理字体", new View.OnClickListener() {
            @Override public void onClick(View v) { FontStoreActivity.open(a); } }));
        add(group, Blocks.navRow(a, "导入字体", "通过 USB 或网页上传 .ttf / .otf 到 Fonts 目录", new View.OnClickListener() {
            @Override public void onClick(View v) { a.startActivity(new Intent(a, TransferActivity.class)); } }));
        add(group, Blocks.row(a, "系统字体应用到所有应用", "Apply to all apps", toggle(prefs.getBoolean("system_font_all", true), new Icons.Toggle.Listener() {
            @Override public void onToggle(boolean on) {
                prefs.edit().putBoolean("system_font_all", on).commit();
                if (!a.systemFontAll(on ? prefs.getString("system_font_path", null) : null)) {
                    // 校验失败时 systemFontAll 已把偏好改回 false：重搭正在显示的页面，开关马上回到关。
                    if (h.current() == BlocksHome.S_DISPLAY) a.reloadBlocks(BlocksHome.S_DISPLAY);
                    else a.reloadBlocks(BlocksHome.S_FONT_MANAGEMENT);
                }
            } })));
    }

    // ------------------------------------------------------------------ 2. 按键与手势操控

    private View controls() {
        LinearLayout c = content();
        final Map<String, String> cfg = HostLink.kv(HostLink.KFB + "settings");
        LinearLayout kr = group(c, "方向与实体按键");
        final android.os.Handler rotH = a.handler();
        final Runnable[] rotRun = { null };
        add(kr, Blocks.row(a, "屏幕方向", "Screen rotation", new Blocks.Stepper(a, ROTATE_L, idx(ROTATE_V, cfg.get("KFB_ROTATE"), 0), new Blocks.Stepper.Listener() {
            @Override public void onStep(final int i) {
                if (rotRun[0] != null) rotH.removeCallbacks(rotRun[0]);
                rotRun[0] = new Runnable() { @Override public void run() { host("KFB_ROTATE=" + ROTATE_V[i]); } };
                rotH.postDelayed(rotRun[0], 2500);
                VeraToast.show(a, "2.5 秒后应用：" + ROTATE_L[i] + (i >= 2 ? "（横屏将自动重启）" : ""));
            } })));
        if (HostLink.isKobo()) {
            add(kr, Blocks.row(a, "重力感应自动旋转", "Auto rotate 0° / 180°", toggle("1".equals(cfg.get("KFB_AUTO_ROTATE")), new Icons.Toggle.Listener() {
                @Override public void onToggle(boolean on) { host("KFB_AUTO_ROTATE=" + (on ? 1 : 0)); } })));
            add(kr, Blocks.row(a, "翻页键功能互换", "Swap buttons", toggle("1".equals(cfg.get("PAGE_KEYS_SWAP")), new Icons.Toggle.Listener() {
                @Override public void onToggle(boolean on) { host("PAGE_KEYS_SWAP=" + (on ? 1 : 0)); } })));
            add(kr, Blocks.row(a, "下一页键长按", "Next long press", new Blocks.Stepper(a, KEYLONG_L, idx(KEYLONG_V, cfg.get("KEY_NEXT_LONG"), 1), new Blocks.Stepper.Listener() {
                @Override public void onStep(int i) { host("KEY_NEXT_LONG=" + KEYLONG_V[i]); } })));
            add(kr, Blocks.row(a, "上一页键长按", "Prev long press", new Blocks.Stepper(a, KEYLONG_L, idx(KEYLONG_V, cfg.get("KEY_PREV_LONG"), 2), new Blocks.Stepper.Listener() {
                @Override public void onStep(int i) { host("KEY_PREV_LONG=" + KEYLONG_V[i]); } })));
        }
        if (HostLink.isKobo()) {
            addTopic(c, "翻页键设置", "按键映射 · 长按时长", BlocksHome.S_KEYS);
            addTopic(c, "触屏手势", "边缘 · 底边 · 双指 · 四角", BlocksHome.catKey(2));
            addTopic(c, "中文输入法", "启用并切换输入法", BlocksHome.S_IME);
        } else {
            c.addView(Blocks.navRow(a, "更多手势设置", "底边上划返回 · 底边分三段 · 双指手势 · 四角长按 · 灵敏度", new View.OnClickListener() {
                @Override public void onClick(View v) { h.openCat(2); } }), Blocks.gap(a, 14));
        }
        return shell("Keys & input", HostLink.isKobo() ? "按键与输入" : "按键与手势操控", c);
    }

    private View keySettings() {
        LinearLayout c = content();
        final Map<String, String> cfg = HostLink.kv(HostLink.KFB + "settings");
        LinearLayout keys = group(c, "实体翻页键");
        add(keys, Blocks.row(a, "实体翻页键映射", "Page-turn key map", new Blocks.Stepper(a, KEYMAP_L, idx(KEYMAP_V, cfg.get("PAGE_KEYS_MAP"), 0), new Blocks.Stepper.Listener() {
                @Override public void onStep(int i) { host("PAGE_KEYS_MAP=" + KEYMAP_V[i]); } })));
        add(keys, Blocks.row(a, "翻页键长按时长", "Long-press hold", new Blocks.Stepper(a, KEYLONG_MS_L, idx(KEYLONG_MS_V, cfg.get("KEY_LONG_MS"), 1), new Blocks.Stepper.Listener() {
                @Override public void onStep(int i) { host("KEY_LONG_MS=" + KEYLONG_MS_V[i]); } })));
        return shell("Page keys", "翻页键设置", c);
    }

    private View gestures(int category) {
        LinearLayout c = (LinearLayout) a.blocksCategory(category);
        Map<String, String> cfg = HostLink.kv(HostLink.KFB + "settings");
        LinearLayout edge = group(c, "边缘调光");
        add(edge, Blocks.row(a, "边缘滑动调光", "Edge light & warmth", toggle(!"0".equals(cfg.get("G_EDGE_LIGHT")), new Icons.Toggle.Listener() {
            @Override public void onToggle(boolean on) { host("G_EDGE_LIGHT=" + (on ? 1 : 0)); } })));
        add(edge, Blocks.row(a, "调光与色温互换", "Swap light edges", toggle("1".equals(cfg.get("G_EDGE_LIGHT_SWAP")), new Icons.Toggle.Listener() {
            @Override public void onToggle(boolean on) { host("G_EDGE_LIGHT_SWAP=" + (on ? 1 : 0)); } })));
        return shell("Gestures", "触屏手势", c);
    }

    private View inputMethods() {
        LinearLayout c = content();
        LinearLayout g = group(c, "输入法");
        add(g, Blocks.navRow(a, "启用或切换输入法", "选择 Vera 输入法或其他已安装的输入法", new View.OnClickListener() {
            @Override public void onClick(View v) { a.startActivity(new Intent(a, ImeSettingsActivity.class)); } }));
        Intent test = new Intent().setClassName("com.veradroid.ime", "com.veradroid.ime.TestActivity");
        if (test.resolveActivity(a.getPackageManager()) != null) {
            add(g, Blocks.navRow(a, "测试输入", "打开输入框试用键盘", new View.OnClickListener() {
                @Override public void onClick(View v) { a.startActivity(test); } }));
        }
        return shell("Input methods", "中文输入法", c);
    }

    // ------------------------------------------------------------------ 5. 桌面与外观

    private View appearance() {
        LinearLayout c = content();
        final boolean kobo = HostLink.isKobo();
        final boolean blocks = Blocks.on(a);
        LinearLayout hm = group(c, "首页与快捷面板");
        add(hm, Blocks.navRow(a, "首页卡片", "继续阅读 · 天气 · 日历 · 小部件排序与内容", new View.OnClickListener() {
            @Override public void onClick(View v) { h.push(BlocksHome.S_CARDS); } }));
        add(hm, Blocks.navRow(a, kobo ? "快捷面板" : "下拉面板的快捷开关", "当前：" + quickNames(), new View.OnClickListener() {
            @Override public void onClick(View v) { a.quickDialog(); } }));
        if (!kobo) {
            String devName = prefs.getString("name", "VeraDroid");
            if (devName.length() == 0) devName = "VeraDroid";
            add(hm, Blocks.navRow(a, "阅读器名称", devName + "（显示在左上角）", new View.OnClickListener() {
                @Override public void onClick(View v) { a.titleDialog(); } }));
            add(hm, Blocks.navRow(a, "面板名称", prefs.getString("panelname", "").length() == 0 ? "（不显示）" : prefs.getString("panelname", ""), new View.OnClickListener() {
                @Override public void onClick(View v) { a.textDialog("面板名称", "最多 16 个字；留空就不显示。", "panelname", "", 16); } }));
        }
        LinearLayout ui = group(c, "界面风格与字体");
        add(ui, Blocks.row(a, "界面风格", "Launcher style", new Blocks.Stepper(a, new String[] { "经典", "方块" }, blocks ? 1 : 0, new Blocks.Stepper.Listener() {
            @Override public void onStep(int i) { a.setStyle(i == 0 ? "classic" : "blocks"); } }).wrap()));
        if (kobo) a.addKoboTextSize(ui);
        else add(ui, Blocks.row(a, "界面字重", "UI font weight", new Blocks.Stepper(a, Fonts.WEIGHT_L, Fonts.weight(a), new Blocks.Stepper.Listener() {
            @Override public void onStep(int i) { prefs.edit().putInt(Fonts.WEIGHT_KEY, i).commit(); a.reloadBlocks(BlocksHome.S_UI); } })));
        add(ui, Blocks.row(a, "英文小字", "English captions", toggle(Blocks.caps(a), new Icons.Toggle.Listener() {
            @Override public void onToggle(boolean on) { prefs.edit().putBoolean(Blocks.CAPS_KEY, on).commit(); h.show(BlocksHome.S_UI); a.changed(); } })));
        add(ui, Blocks.row(a, "桌面动画", "E-ink animation", new Blocks.Stepper(a, Blocks.ANIM_L, Blocks.anim(a), new Blocks.Stepper.Listener() {
            @Override public void onStep(int i) { prefs.edit().putInt(Blocks.ANIM_KEY, i).apply(); } })));
        if (kobo) {
            addTopic(c, "布局与图标", "应用网格 · 排序 · 图标", BlocksHome.S_LAYOUT);
            addTopic(c, "壁纸与状态栏", "壁纸 · 界面字重 · 状态栏", BlocksHome.S_WALLPAPER);
        } else {
            c.addView(Blocks.navRow(a, "更多桌面与输入法设置", "应用网格 · 壁纸与图标 · 状态栏 · 软件商店 · 输入法", new View.OnClickListener() {
                @Override public void onClick(View v) { h.openCat(3); } }), Blocks.gap(a, 14));
        }
        return shell("System / appearance", "桌面与外观", c);
    }

    // ------------------------------------------------------------------ 3. 电源与省电

    private View power() {
        LinearLayout c = content();
        Map<String, String> st = HostLink.kv(HostLink.CTL + "status");
        Map<String, String> cfg = HostLink.kv(HostLink.KFB + "settings");
        LinearLayout g = group(c, HostLink.isKobo() ? "休眠" : "休眠与省电");
        if (HostLink.num(st, "hassleeptime", 1) == 1) {
            int sl = HostLink.num(st, "sleep", 600), bi = 1;
            if (sl <= 0) bi = SLEEP_S.length - 1;
            else for (int i = 0; i < SLEEP_S.length - 1; i++) if (Math.abs(SLEEP_S[i] - sl) < Math.abs(SLEEP_S[bi] - sl)) bi = i;
            add(g, Blocks.row(a, "自动休眠", "Auto sleep", new Blocks.Stepper(a, SLEEP_L, bi, new Blocks.Stepper.Listener() {
                @Override public void onStep(int i) { HostLink.cmd("sleeptime " + SLEEP_S[i]); } })));
        }
        if (HostLink.isKobo()) {
            add(g, Blocks.row(a, "自动息灯", "Light timeout", new Blocks.Stepper(a, FLTO_L, idx(FLTO_V, cfg.get("FL_TIMEOUT"), 0), new Blocks.Stepper.Listener() {
                @Override public void onStep(int i) { host("FL_TIMEOUT=" + FLTO_V[i]); } })));
            TextView note = Ui.text(a, "只关前光，保留当前页面。", 12, false);
            note.setPadding(dp(12), 0, dp(12), dp(8));
            g.addView(note);
            add(g, Blocks.row(a, "磁吸保护壳休眠", "Magnetic cover", toggle(!"0".equals(cfg.get("HALL_COVER")), new Icons.Toggle.Listener() {
                @Override public void onToggle(boolean on) { host("HALL_COVER=" + (on ? "1" : "0")); } })));

        }
        if (!HostLink.isKobo()) {
            add(g, Blocks.row(a, "回到 Kobo", "Return mode", new Blocks.Stepper(a, RETURN_L, idx(RETURN_V, cfg.get("RETURN_MODE"), 0), new Blocks.Stepper.Listener() {
                @Override public void onStep(int i) { host("RETURN_MODE=" + RETURN_V[i]); } })));
        }
        boolean kobo = HostLink.isKobo();
        if (!kobo) {
            addPowerActions(g);
            addBackgroundApps(group(c, "后台应用"));
        }
        if (kobo) {
            LinearLayout pg = group(c, "电源键");
            add(pg, Blocks.row(a, "短按电源键", "Power short press", new Blocks.Stepper(a, PWRSHORT_L, idx(PWRSHORT_V, cfg.get("POWER_SHORT"), 0), new Blocks.Stepper.Listener() {
                @Override public void onStep(int i) { host("POWER_SHORT=" + PWRSHORT_V[i]); } })));
            add(pg, Blocks.row(a, "长按电源键", "Power long press", new Blocks.Stepper(a, PWRLONG_L, idx(PWRLONG_V, cfg.get("POWER_LONG"), 0), new Blocks.Stepper.Listener() {
                @Override public void onStep(int i) { host("POWER_LONG=" + PWRLONG_V[i]); } })));
            TextView pnote = Ui.text(a, "休眠状态下按电源键始终唤醒设备；长按约 1.5 秒触发。", 12, false);
            pnote.setPadding(dp(12), 0, dp(12), dp(8));
            pg.addView(pnote);
        }
        LinearLayout bg = group(c, kobo ? "锁屏" : "安全");
        add(bg, Blocks.navRow(a, "锁屏密码", "开机 / 唤醒时输入 PIN", new View.OnClickListener() {
            @Override public void onClick(View v) { a.startActivity(new Intent(a, LockSettingsActivity.class)); } }));
        add(bg, Blocks.navRow(a, "屏保", "休眠时显示的图片", new View.OnClickListener() {
            @Override public void onClick(View v) { a.startActivity(new Intent(a, ScreensaverActivity.class)); } }));
        if (kobo) addTopic(c, "高级省电", "静止限频", BlocksHome.S_POWER_ADV);
        else addClock(group(c, "时间与日期"), cfg, false);
        return shell("Sleep & lock", kobo ? "休眠与锁屏" : "电源与省电", c);
    }

    private View powerAdvanced() {
        LinearLayout c = content();
        Map<String, String> cfg = HostLink.kv(HostLink.KFB + "settings");
        LinearLayout g = group(c, "闲置时省电");
        add(g, Blocks.row(a, "阅读静止期 CPU 限频", "Idle CPU cap", new Blocks.Stepper(a, IDLECAP_L, idx(IDLECAP_V, cfg.get("IDLE_CAP_MS"), 1), new Blocks.Stepper.Listener() {
                @Override public void onStep(int i) { host("IDLE_CAP_MS=" + IDLECAP_V[i]); } })));
        return shell("Power saving", "高级省电", c);
    }

    private void addPowerActions(LinearLayout g) {
        LinearLayout btns = new LinearLayout(a);
        btns.setPadding(dp(10), dp(10), dp(10), dp(10));
        btns.addView(Blocks.button(a, "回到 Kobo", false, new View.OnClickListener() { @Override public void onClick(View v) { HostLink.cmd("exit"); } }), Blocks.weight(1));
        View s1 = new View(a); btns.addView(s1, Blocks.lp(dp(8), 1));
        btns.addView(Blocks.button(a, "重启系统", false, new View.OnClickListener() { @Override public void onClick(View v) { a.confirmRestart(); } }), Blocks.weight(1));
        View s2 = new View(a); btns.addView(s2, Blocks.lp(dp(8), 1));
        btns.addView(Blocks.button(a, "关机…", true, new View.OnClickListener() { @Override public void onClick(View v) { a.powerMenu(); } }), Blocks.weight(1));
        add(g, btns);
    }

    private void addBackgroundApps(LinearLayout g) {
        LinearLayout tools = new LinearLayout(a);
        tools.setPadding(dp(10), dp(10), dp(10), dp(10));
        tools.addView(Blocks.button(a, "切换应用", false, new View.OnClickListener() { @Override public void onClick(View v) {
            a.startActivity(new Intent(a, SwitcherActivity.class).addFlags(Intent.FLAG_ACTIVITY_NO_ANIMATION)); a.overridePendingTransition(0, 0); } }), Blocks.weight(1));
        View s3 = new View(a); tools.addView(s3, Blocks.lp(dp(8), 1));
        final TextView clean = Blocks.button(a, "清理后台", false, null);
        clean.setOnClickListener(new View.OnClickListener() { @Override public void onClick(View v) {
            clean.setText("清理中…");
            Cleaner.run(a, null, new Cleaner.Done() { @Override public void done(int stopped, long freedMb) { clean.setText(stopped == 0 ? "没有后台应用" : "已清理 " + stopped + " 个 · 约 " + freedMb + " MB"); } });
        } });
        tools.addView(clean, Blocks.weight(1));
        add(g, tools);
        LinearLayout bk = new LinearLayout(a);
        bk.setOrientation(LinearLayout.VERTICAL);
        bk.addView(Blocks.row(a, "后台保留应用", "Background apps", new Blocks.Stepper(a, Cleaner.LIMIT_L, Math.max(0, Math.min(4, prefs.getInt(Cleaner.LIMIT_KEY, Cleaner.defaultLimit()))), new Blocks.Stepper.Listener() {
            @Override public void onStep(int i) { prefs.edit().putInt(Cleaner.LIMIT_KEY, i).apply(); } })), Blocks.match());
        TextView bkHint = Ui.text(a, "前台以外最多留几个自己装的应用在后台，多出来的（最久没用的）在换应用 3 秒后停掉，省内存。应用长按 → 保持后台 的不算。", 12, false);
        bkHint.setPadding(dp(12), 0, dp(12), dp(10));
        bk.addView(bkHint);
        add(g, bk);
    }

    private void addClock(LinearLayout t, Map<String, String> cfg, boolean compact) {
        View format = new Blocks.Stepper(a, TIME_L, idx(TIME_V, cfg.get("TIME_12_24"), 0), new Blocks.Stepper.Listener() {
            @Override public void onStep(int i) {
                host("TIME_12_24=" + TIME_V[i]);
                prefs.edit().putBoolean("clock12", i == 2).apply();
                a.refreshStatusNow();
            } });
        add(t, Blocks.row(a, "制式", "Format", format, compact));
        java.util.TimeZone tz = java.util.TimeZone.getDefault();
        int off = tz.getOffset(System.currentTimeMillis()) / 60000;
        add(t, Blocks.row(a, "时区", "Time zone", Ui.text(a, "GMT" + (off >= 0 ? "+" : "-") + Math.abs(off) / 60 + (off % 60 != 0 ? ":" + Math.abs(off % 60) : "") + "（跟随 Kobo）", 15, false), compact));
        java.util.Calendar cal = java.util.Calendar.getInstance();
        add(t, Blocks.row(a, "日期", "Date", Ui.text(a, cal.get(java.util.Calendar.YEAR) + " 年 " + (cal.get(java.util.Calendar.MONTH) + 1) + " 月 " + cal.get(java.util.Calendar.DAY_OF_MONTH) + " 日", 15, false), compact));
        TextView note = Ui.text(a, compact ? "日期、时间和时区跟随 Kobo。修改请返回 Kobo 的「日期和时间」设置。"
            : "日期、时间和时区跟 Kobo 同步（Kobo 联网自动对时）。要改请回到 Kobo 的“设置 → 日期和时间”。", 12, false);
        note.setPadding(dp(12), dp(6), dp(12), dp(10));
        add(t, note);
    }

    // ------------------------------------------------------------------ 4. 网络与传书存储

    private View storage() {
        LinearLayout c = content();
        LinearLayout n = group(c, "连接");
        final Map<String, String> st = HostLink.kv(HostLink.CTL + "status");
        final Map<String, String> cfg = HostLink.kv(HostLink.KFB + "settings");
        boolean wifiOn = HostLink.num(st, "wifi", 1) == 1;
        String ip = st.get("lanip");
        add(n, Blocks.row(a, "Wi-Fi", "Wireless", toggle(wifiOn, new Icons.Toggle.Listener() {
            @Override public void onToggle(boolean on) { HostLink.cmd("wifi " + (on ? 1 : 0)); HostLink.cmd("status"); } })));
        add(n, Blocks.navRow(a, "Wi-Fi 网络", ip != null && !ip.isEmpty() ? "已连接 · " + ip : wifiOn ? "未连接" : "Wi-Fi 已关闭", new View.OnClickListener() {
            @Override public void onClick(View v) { WifiActivity.open(a); } }));
        boolean kobo = HostLink.isKobo();
        if (BluetoothActivity.supported()) {
            String device = st.get("btaudio");
            String btHint = !kobo ? "翻页器 · 蓝牙耳机 / 音箱"
                : !"1".equals(st.get("bton")) ? "蓝牙已关闭" : device != null && !device.isEmpty() ? device : "蓝牙已开启";
            add(n, Blocks.navRow(a, "蓝牙设备", btHint, new View.OnClickListener() {
                @Override public void onClick(View v) { BluetoothActivity.open(a); } }));
        }
        if (!kobo) addNetworkDetails(n, st, cfg);
        LinearLayout transfer = kobo ? group(c, "传书") : null;
        if (transfer != null) transfer.setTag("settingsTransfer");
        if (kobo) {
            LinearLayout u = transfer;
            String mtpStatus = st.get("usbmtp");
            boolean mtpOn = mtpStatus != null ? "1".equals(mtpStatus) : "1".equals(cfg.get("USB_MTP"));
            boolean mtpConn = "1".equals(st.get("usbconn"));
            add(u, Blocks.row(a, "USB 传书", "USB MTP transfer", toggle(mtpOn, new Icons.Toggle.Listener() {
                @Override public void onToggle(boolean on) {
                    host("USB_MTP=" + (on ? 1 : 0));
                    a.handler().postDelayed(new Runnable() { @Override public void run() { if (h.current() == BlocksHome.S_STORAGE) { h.show(BlocksHome.S_STORAGE); a.changed(); } } }, 900);
                } })));
            boolean mtpActive = mtpOn && mtpConn;
            boolean cable = mtpConn || "1".equals(st.get("extpwr")) || "1".equals(st.get("charging"));
            String mtpMsg = mtpActive
                ? "已连接电脑 · 拔线后自动关闭"
                : mtpOn ? "等待电脑连接"
                    : cable ? "USB 已接入，仅充电" : "未连接电脑";
            TextView mtpNote = Ui.text(a, mtpMsg, 13, mtpActive);
            mtpNote.setPadding(dp(12), dp(6), dp(12), dp(10));
            add(u, mtpNote);
        }
        LinearLayout w = kobo ? transfer : group(c, "Web 文件管理");
        final Transfer t = Transfer.get(a);
        add(w, Blocks.row(a, "网页传书", "Web file manager", toggle(t.running(), new Icons.Toggle.Listener() {
            @Override public void onToggle(boolean on) {
                if (on) { t.setIdleMinutes(prefs.getInt("xfer_idle", 30)); if (!t.start()) VeraToast.show(a, "打不开传输服务：" + t.lastError()); } else t.stop();
                HostLink.cmd("status");
                a.handler().postDelayed(new Runnable() { @Override public void run() { if (h.current() == BlocksHome.S_STORAGE) { h.show(BlocksHome.S_STORAGE); a.changed(); } } }, 900);
            } })));
        if (!kobo || t.running()) {
            int xi = 1;
            for (int i = 0; i < XFER_IDLE_V.length; i++) if (XFER_IDLE_V[i] == prefs.getInt("xfer_idle", 30)) xi = i;
            add(w, Blocks.row(a, "自动关闭", "Stop web transfer after idle", new Blocks.Stepper(a, XFER_IDLE_L, xi, new Blocks.Stepper.Listener() {
                @Override public void onStep(int i) { prefs.edit().putInt("xfer_idle", XFER_IDLE_V[i]).commit(); t.setIdleMinutes(XFER_IDLE_V[i]); } })));
            TextView addr = Ui.text(a, t.running() ? (ip == null || ip.length() == 0 ? "正在获取地址…" : "http://" + ip + ":" + t.port()) + "\nPIN  " + t.pin()
                : "打开后，手机和 Kobo 连同一个 Wi-Fi，在浏览器里输入这里显示的地址和 PIN。", t.running() ? 20 : 13, t.running());
            addr.setPadding(dp(12), dp(8), dp(12), dp(10));
            add(w, addr);
        }
        if (!kobo) {
            add(w, Blocks.navRow(a, "传书页面", "大字显示地址和 PIN", new View.OnClickListener() {
                @Override public void onClick(View v) { a.startActivity(new Intent(a, TransferActivity.class).addFlags(Intent.FLAG_ACTIVITY_NO_ANIMATION)); a.overridePendingTransition(0, 0); } }));
            add(w, Blocks.row(a, "无线调试 (adb)", "adb over Wi-Fi", toggle(AdbWifi.on(), new Icons.Toggle.Listener() {
                @Override public void onToggle(boolean on) {
                    AdbWifi.set(a, on, 30, new Runnable() { @Override public void run() { if (h.current() == BlocksHome.S_STORAGE) { h.show(BlocksHome.S_STORAGE); a.changed(); } } });
                } })));
            TextView adbNote = Ui.text(a, AdbWifi.DESC, 13, false);
            adbNote.setPadding(dp(12), dp(4), dp(12), dp(10));
            add(w, adbNote);
        }
        if (kobo) addTopic(c, "高级网络", "DNS · Wi-Fi 省电 · IP 与 SSH", BlocksHome.S_NETWORK_ADV);
        else addStorageSummary(c);
        return shell("Network & transfer", kobo ? "连接与传书" : "网络与传书存储", c);
    }

    private View networkAdvanced() {
        LinearLayout c = content();
        addNetworkDetails(group(c, "网络参数"), HostLink.kv(HostLink.CTL + "status"), HostLink.kv(HostLink.KFB + "settings"));
        return shell("Advanced network", "高级网络", c);
    }

    private void addNetworkDetails(LinearLayout group, Map<String, String> st, Map<String, String> cfg) {
        String ip = st.get("lanip");
        int sshPort = HostLink.num(st, "ssh", 0);
        add(group, Blocks.row(a, "当前 IP", "IP address", Ui.text(a, ip == null || ip.isEmpty() ? "未连接" : ip, 14, false)));
        add(group, Blocks.row(a, "SSH", "SSH status", Ui.text(a, sshPort > 0 ? "运行中 (:" + sshPort + ")" : "未运行", 14, false)));
        add(group, Blocks.row(a, "DNS", "Domain name resolver", new Blocks.Stepper(a, DNS_L, idx(DNS_V, cfg.get("DNS_MODE"), 0), new Blocks.Stepper.Listener() {
            @Override public void onStep(int i) { host("DNS_MODE=" + DNS_V[i]); } })));
        if (HostLink.isKobo()) {
            add(group, Blocks.row(a, "Wi-Fi 省电", "Wi-Fi power saving", new Blocks.Stepper(a, WIFIPS_L, idx(WIFIPS_V, cfg.get("WIFI_PS"), 0), new Blocks.Stepper.Listener() {
                @Override public void onStep(int i) { host("WIFI_PS=" + WIFIPS_V[i]); } })));
        }
    }

    private void addStorageSummary(LinearLayout c) {
        LinearLayout g = group(c, "存储");
        LinearLayout use = new LinearLayout(a);
        use.setOrientation(LinearLayout.VERTICAL);
        use.setPadding(dp(12), dp(10), dp(12), dp(10));
        long total = 0, free = 0;
        try { android.os.StatFs s = new android.os.StatFs("/data/media/0"); total = s.getTotalBytes(); free = s.getAvailableBytes(); } catch (Throwable ignored) { }
        use.addView(Ui.text(a, "已用 " + gb(total - free) + " / 共 " + gb(total) + "，剩 " + gb(free), 16, true));
        Blocks.BlockBar bar = new Blocks.BlockBar(a, 20);
        bar.setMax(100);
        bar.setValue(BlocksHome.storageUsed());
        LinearLayout.LayoutParams bp = Blocks.match(); bp.topMargin = dp(6);
        use.addView(bar, bp);
        add(g, use);
        add(g, Blocks.navRow(a, "存储空间", "调大调小 Android 的空间、快满时自动扩大", new View.OnClickListener() {
            @Override public void onClick(View v) { a.startActivity(new Intent(a, StorageActivity.class)); } }));
    }

    private String quickNames() {
        StringBuilder sb = new StringBuilder();
        int n = 0;
        for (String id : prefs.getString("quick", Panel.QUICK_DEFAULT).split(",")) {
            for (int i = 0; i < Panel.QUICK_ID.length; i++) if (Panel.QUICK_ID[i].equals(id.trim()) && n < BlocksPanel.MAX_TILES) {
                if ("bt".equals(id.trim()) && !BluetoothActivity.supported()) continue;
                if (sb.length() > 0) sb.append(" · ");
                sb.append(Panel.QUICK_NAME[i]); n++;
            }
        }
        return sb.toString();
    }

    /** 每个应用的显示效果：挑一个应用，进它的显示效果页（和长按应用图标 → 显示效果是同一页）。 */
    private void appDisplayPicker() {
        final List<ResolveInfo> apps = new java.util.ArrayList<ResolveInfo>(a.appList());
        if (apps.isEmpty()) { VeraToast.show(a, "还没有安装应用"); return; }
        // 新宿主（appprof.sh）：每个应用后面写上现在用的是什么；单独设置过的排在前面，最上面一项“全部恢复默认”
        final boolean nh = AppProf.host();
        final java.util.Map<String, String[]> t = nh ? AppProf.table() : null;
        int users = 0;
        if (nh) {
            java.util.List<ResolveInfo> mine = new java.util.ArrayList<ResolveInfo>(), rest = new java.util.ArrayList<ResolveInfo>();
            for (ResolveInfo ri : apps) (AppProf.lookup(t, ri.activityInfo.packageName)[0].startsWith("u") ? mine : rest).add(ri);
            users = mine.size();
            apps.clear(); apps.addAll(mine); apps.addAll(rest);
        }
        final int off = users > 0 ? 1 : 0;
        String[] names = new String[apps.size() + off];
        if (off > 0) names[0] = "全部恢复默认（" + users + " 个单独设置过的应用）";
        for (int i = 0; i < apps.size(); i++) {
            String n = a.labelFor(apps.get(i));
            if (nh) {
                String[] r = AppProf.lookup(t, apps.get(i).activityInfo.packageName);
                if (r[0].startsWith("u")) n += "  · 已单独设置：" + AppProf.summary(r[1]);
                else if (r[0].equals("b")) n += "  · 推荐：" + AppProf.summary(r[1]);
            }
            names[i + off] = n;
        }
        new VeraDialog.Builder(a).title(HostLink.isKobo() ? "按应用设置" : "优化哪个应用").items(names, new VeraDialog.OnPick() {
            @Override public void onPick(int w) {
                if (off > 0 && w == 0) {
                    new VeraDialog.Builder(a).title("全部恢复默认").message("单独设置过的应用都回到内置推荐 / 全局设置（字号的单独设置不变）。")
                        .negative("取消", null).positive("恢复", new Runnable() { @Override public void run() {
                            AppProf.save("*", ""); VeraToast.show(a, "已恢复默认"); } }).show();
                    return;
                }
                ResolveInfo ri = apps.get(w - off);
                Intent i = new Intent(a, AppDisplayActivity.class);
                i.putExtra("pkg", ri.activityInfo.packageName);
                i.putExtra("label", a.labelFor(ri));
                a.startActivity(i.addFlags(Intent.FLAG_ACTIVITY_NO_ANIMATION));
                a.overridePendingTransition(0, 0);
            }
        }).negative("取消", null).show();
    }

    private static String gb(long b) { return b >= 1073741824L ? String.format(java.util.Locale.US, "%.1f GB", b / 1073741824.0) : (b / 1048576) + " MB"; }

    // ------------------------------------------------------------------ 设备与关于

    private View about() {
        LinearLayout c = content();
        if (HostLink.isKobo()) {
            long free = -1;
            try { free = new android.os.StatFs("/data/media/0").getAvailableBytes(); } catch (RuntimeException ignored) { }
            c.addView(topic("存储空间", free < 0 ? "查看容量与自动扩容" : "剩余 " + gb(free), new View.OnClickListener() {
                @Override public void onClick(View v) { a.startActivity(new Intent(a, StorageActivity.class)); }
            }), Blocks.gap(a, 8));
            addTopic(c, "固件与配置", "离线升级 · 备份还原 · 恢复默认", BlocksHome.S_FIRMWARE_CONFIG);
            c.addView(topic("使用统计", "电量 · 阅读时长与页数", new View.OnClickListener() {
                @Override public void onClick(View v) { a.startActivity(new Intent(a, StatsActivity.class)); }
            }), Blocks.gap(a, 8));
            addTopic(c, "应用性能", "后台保留 · 预编译 · 微信读书优化", BlocksHome.S_PERFORMANCE);
            addTopic(c, "运行诊断", "诊断包 · 系统日志", BlocksHome.S_DIAGNOSTICS);
            addTopic(c, "设备信息", "机型 · 版本 · 日期与时间", BlocksHome.S_DEVICE_INFO);
            addPowerActions(group(c, "设备操作"));
        } else {
            LinearLayout m = group(c, "系统维护");
            String[][] rows = {
                { "系统与性能", "Wi-Fi 省电 · 低内存 · Kobo 界面 · 应用编译" },
                { "检查系统更新", "有新版本优先下载增量补丁" },
                { "使用统计", "电量和阅读时长，只在本机" },
                { "问题反馈", "连同系统日志一起上传" },
                { "设备与管理", "导出完整系统日志 · 恢复默认设置" } };
            for (int i = 0; i < rows.length; i++) {
                final int k = i;
                add(m, Blocks.navRow(a, rows[i][0], rows[i][1], new View.OnClickListener() { @Override public void onClick(View v) {
                    switch (k) {
                    case 0: HostSettingsActivity.open(a, "system"); break;
                    case 1: a.fullUpdateDialog(); break;
                    case 2: a.startActivity(new Intent(a, StatsActivity.class)); a.overridePendingTransition(0, 0); break;
                    case 3: a.feedbackDialog(); break;
                    default: h.openCat(5); break;
                    }
                } }));
            }
            c.addView(new TaskCards.Update(a, false), Blocks.gap(a, 14));
            addDeviceDetails(group(c, "设备信息"), false);
        }
        return shell("System & maintenance", "系统与维护", c);
    }

    private View firmwareConfig() {
        LinearLayout c = content();
        Map<String, String> st = HostLink.kv(HostLink.CTL + "status");
        String version = st.get("sysversion");
        final String curVer = version == null || version.isEmpty() ? h.version() : version;
        final String updVer = st.get("offline_upd") != null ? st.get("offline_upd") : "";
        final String updFile = st.get("offline_upd_file") != null ? st.get("offline_upd_file") : "";
        final String updSrc = st.get("offline_upd_src") != null ? st.get("offline_upd_src") : "";
        final boolean updNewer = "1".equals(st.get("offline_upd_newer"));
        String updSub = updVer.isEmpty()
            ? "当前 v" + curVer + " · 放入升级包后可一键离线升级"
            : "当前 v" + curVer + " · 已发现 v" + updVer + (updNewer ? " · 点击重启升级" : " · 不高于当前版本");
        c.addView(topic("离线系统升级", updSub, new View.OnClickListener() {
            @Override public void onClick(View v) { offlineUpgradeDialog(curVer, updVer, updFile, updSrc, updNewer); }
        }), Blocks.gap(a, 8));
        c.addView(new TaskCards.Update(a, false), Blocks.match());
        c.addView(topic("配置备份与还原", "备份显示、手势与桌面布局到 Kobo 盘", new View.OnClickListener() {
            @Override public void onClick(View v) { cfgBackupDialog(); }
        }), Blocks.gap(a, 8));
        c.addView(topic("恢复默认设置", "恢复显示、手势和桌面等设置", new View.OnClickListener() {
            @Override public void onClick(View v) { a.resetSettingsDialog(); }
        }), Blocks.gap(a, 14));
        return shell("Firmware & settings", "固件与配置", c);
    }

    private static final String WR_MAINT_TITLE = "微信读书状态优化";
    private static final String SYS_MAINT_TITLE = "系统状态与维护";

    private View performance() {
        LinearLayout c = content();
        final boolean hasWeRead = a.findApp("com.tencent.weread.eink") != null;
        c.addView(topic(hasWeRead ? WR_MAINT_TITLE : SYS_MAINT_TITLE, hasWeRead ? "字体载入 · 清理缓存 · 刷新编译" : "内存 · CPU · USB · 蓝牙", new View.OnClickListener() {
            @Override public void onClick(View v) { wrMaintDialog(hasWeRead); }
        }), Blocks.gap(a, 8));
        Map<String, String> cfg = HostLink.kv(HostLink.KFB + "settings");
        addBackgroundApps(group(c, "后台应用"));
        LinearLayout cp = group(c, "应用预编译");
        boolean autoComp = !"off".equals(cfg.get("APP_COMPILE"));
        add(cp, Blocks.row(a, "自动预编译新装应用", "Auto AOT compile", toggle(autoComp, new Icons.Toggle.Listener() {
            @Override public void onToggle(boolean on) { host("APP_COMPILE=" + (on ? "auto" : "off")); } })));
        final TextView compBtn = Blocks.button(a, "立即优化", false, null);
        final TextView compNote = Ui.text(a, compileSummary(), 13, false);
        compNote.setPadding(dp(12), dp(4), dp(12), dp(10));
        compBtn.setOnClickListener(new View.OnClickListener() {
            @Override public void onClick(View v) {
                HostLink.cmd("compile all");
                compNote.setText("已提交后台编译，正在检查待优化的应用…");
                VeraToast.show(a, "已开始后台应用预编译");
            }
        });
        add(cp, Blocks.row(a, "立即优化全部应用", "Compile apps now", compBtn));
        cp.addView(compNote);
        return shell("Application performance", "应用性能", c);
    }

    private View diagnostics() {
        LinearLayout c = content();
        LinearLayout g = group(c, "日志");
        add(g, Blocks.navRow(a, "导出诊断日志包", "保存到 Kobo 盘根目录", new View.OnClickListener() {
            @Override public void onClick(View v) { diagExportDialog(); } }));
        add(g, Blocks.navRow(a, "保存完整系统日志", "保存到 Diagnostics，可能包含书名和网址", new View.OnClickListener() {
            @Override public void onClick(View v) { HostLink.cmd("diag"); VeraToast.show(a, "正在收集系统日志…"); } }));
        return shell("Diagnostics", "运行诊断", c);
    }

    private View deviceInfo() {
        LinearLayout c = content();
        Map<String, String> st = HostLink.kv(HostLink.CTL + "status");
        LinearLayout g = group(c, "系统信息");
        String instance = st.get("instance");
        String name = "veradroid-libra2-dev".equals(instance) ? "开发版"
            : "Veradroid-Libra2".equals(instance) ? "安装版" : instance;
        if (name != null && !name.isEmpty()) add(g, Blocks.row(a, "运行实例", "Instance", Ui.text(a, name, 15, false), true));
        String version = st.get("sysversion");
        if (version != null && !version.isEmpty()) add(g, Blocks.row(a, "VeraDroid 版本", "VeraDroid version", Ui.text(a, version, 15, false), true));
        addDeviceDetails(g, true);
        addClock(group(c, "日期与时间"), HostLink.kv(HostLink.KFB + "settings"), true);
        return shell("Device information", "设备信息", c);
    }

    private void addDeviceDetails(LinearLayout g, boolean compact) {
        android.app.ActivityManager am = (android.app.ActivityManager) a.getSystemService(android.content.Context.ACTIVITY_SERVICE);
        android.app.ActivityManager.MemoryInfo mi = new android.app.ActivityManager.MemoryInfo();
        am.getMemoryInfo(mi);
        add(g, Blocks.row(a, "机型", "Model", Ui.text(a, h.model(), 15, false), compact));
        add(g, Blocks.row(a, "系统", "Android", Ui.text(a, "Android " + Build.VERSION.RELEASE, 15, false), compact));
        add(g, Blocks.row(a, "桌面版本", "Launcher", Ui.text(a, h.version() + " · " + h.buildDate(), 15, false), compact));
        add(g, Blocks.row(a, "内存", "Memory", Ui.text(a, (mi.availMem >> 20) + " / " + (mi.totalMem >> 20) + " MB 可用", 15, false), compact));
        add(g, Blocks.row(a, "原作者", "Original author", Ui.text(a, "ajie · wenjin.jp", 15, false), compact));
        add(g, Blocks.row(a, "kobo系统移植优化", "Kobo port", Ui.text(a, "Scokyfei", 15, false), compact));
    }

    private static String readWrMaint() {
        try {
            java.io.BufferedReader r = new java.io.BufferedReader(new java.io.FileReader(HostLink.KFB + "wrmaint.txt"));
            StringBuilder sb = new StringBuilder();
            String ln;
            while ((ln = r.readLine()) != null) { if (sb.length() > 0) sb.append('\n'); sb.append(ln); }
            r.close();
            return sb.toString();
        } catch (Throwable ignored) { return ""; }
    }

    private void wrMaintTask(String task, String title, final String progress, final Runnable readStatus) {
        final String resultPath = HostLink.CTL + "wrmaint." + task + ".result";
        Map<String, String> previous = HostLink.kv(resultPath);
        final boolean resume = "running".equals(previous.get("state")) && previous.containsKey("request");
        final String request = resume ? previous.get("request")
                : Long.toString(android.os.SystemClock.elapsedRealtimeNanos());
        final long ackDeadline = android.os.SystemClock.uptimeMillis() + 12000;
        final long runDeadline = android.os.SystemClock.uptimeMillis() + ("profile".equals(task) ? 300000L : 60000L);
        final TextView status = Ui.text(a, progress, 15, false);
        status.setPadding(dp(12), dp(10), dp(12), dp(10));
        final android.os.Handler handler = new android.os.Handler(android.os.Looper.getMainLooper());
        final Runnable poll = new Runnable() {
            @Override public void run() {
                Map<String, String> result = HostLink.kv(resultPath);
                if (request.equals(result.get("request"))) {
                    String state = result.get("state");
                    if ("busy".equals(state)) {
                        status.setText("维护任务正在后台运行，请稍后再试");
                        return;
                    }
                    if ("complete".equals(state) || "failed".equals(state)) {
                        status.setText(progress + ("complete".equals(state) ? "已完成！" : "执行未完成，请重试。"));
                        readStatus.run();
                        return;
                    }
                    if (android.os.SystemClock.uptimeMillis() >= runDeadline) {
                        status.setText(progress + "等待超时，请关闭后检查状态或重试。");
                        return;
                    }
                } else if ("running".equals(result.get("state"))) {
                    // Another request owns the active run: never spin until the 60/300 s deadline.
                    status.setText("维护任务正在后台运行，请稍后再试");
                    return;
                } else if (android.os.SystemClock.uptimeMillis() >= ackDeadline) {
                    status.setText(progress + "未收到任务确认，请重试。");
                    return;
                }
                handler.postDelayed(this, 1000);
            }
        };
        android.app.Dialog dialog = new VeraDialog.Builder(a)
            .title(title)
            .view(status)
            .positive("关闭", null)
            .show();
        dialog.setOnDismissListener(new android.content.DialogInterface.OnDismissListener() {
            @Override public void onDismiss(android.content.DialogInterface dialog) {
                handler.removeCallbacks(poll);
            }
        });
        if (!resume) HostLink.cmd("wrmaint " + task + " " + request);
        handler.postDelayed(poll, 500);
    }

    private void wrMaintDialog(boolean hasWeRead) {
        HostLink.cmd("wrmaint status");
        LinearLayout box = new LinearLayout(a);
        box.setOrientation(LinearLayout.VERTICAL);
        box.setPadding(0, dp(4), 0, 0);
        String init = readWrMaint();
        final TextView info = Ui.text(a, init.length() > 0 ? init : "正在读取系统运行状态…", 15, false);
        info.setMinLines(hasWeRead ? 6 : 4);
        info.setLineSpacing(dp(4), 1.0f);
        info.setPadding(dp(12), dp(10), dp(12), dp(10));
        info.setBackground(Blocks.plain(a));
        box.addView(info, Blocks.match());
        final android.os.Handler hd = new android.os.Handler(android.os.Looper.getMainLooper());
        final Runnable readStatus = new Runnable() {
            @Override public void run() {
                String s = readWrMaint();
                if (s.length() > 0 && !s.contentEquals(info.getText())) info.setText(s);
            }
        };
        if (hasWeRead) {
            final String[] fontModes = { "off", "background", "full" };
            final String[] fontLabels = { "关闭", "启动后台预热", "启动完整载入" };
            int fontMode = idx(fontModes, HostLink.kv(HostLink.KFB + "settings").get("WEREAD_FONT_LOAD"), 0);
            TextView fontTitle = Ui.text(a, "启动字体载入", 17, true);
            box.addView(fontTitle, Blocks.gap(a, 10));
            box.addView(new Blocks.SegBar(a, fontLabels, fontMode, new Blocks.SegBar.Listener() {
                @Override public void onPick(int i) { host("WEREAD_FONT_LOAD=" + fontModes[i]); }
            }), Blocks.gap(a, 4));
            box.addView(Ui.text(a, "下次冷启动生效。后台预热在首屏后进行，完整载入可能延长启动。", 13, false),
                        Blocks.gap(a, 4));
            final String cleanTitle = "清理微信读书无用缓存";
            final String profileTitle = "刷新微信读书编译";
            box.addView(Blocks.button(a, cleanTitle, false, new View.OnClickListener() {
                @Override public void onClick(View v) {
                    wrMaintTask("wal", cleanTitle, "正在清理微信读书无用缓存…", readStatus);
                }
            }), Blocks.gap(a, 12));
            box.addView(Blocks.button(a, profileTitle, false, new View.OnClickListener() {
                @Override public void onClick(View v) {
                    wrMaintTask("profile", profileTitle, "正在刷新微信读书编译（约 1–2 分钟）…", readStatus);
                }
            }), Blocks.gap(a, 8));
        }
        LinearLayout row2 = new LinearLayout(a);
        row2.setPadding(0, dp(hasWeRead ? 8 : 12), 0, 0);
        row2.addView(Blocks.button(a, "一键释放内存", false, new View.OnClickListener() {
            @Override public void onClick(View v) {
                info.setText("正在释放系统缓存与整理内存…");
                HostLink.cmd("optimize");
                hd.removeCallbacks(readStatus);
                hd.postDelayed(new Runnable() { @Override public void run() { HostLink.cmd("wrmaint status"); } }, 1200);
                hd.postDelayed(readStatus, 2000);
            }
        }), Blocks.weight(1));
        row2.addView(new View(a), Blocks.lp(dp(8), 1));
        row2.addView(Blocks.button(a, "刷新状态", false, new View.OnClickListener() {
            @Override public void onClick(View v) {
                HostLink.cmd("wrmaint status");
                hd.removeCallbacks(readStatus);
                hd.postDelayed(readStatus, 600);
            }
        }), Blocks.weight(1));
        box.addView(row2, Blocks.match());
        android.app.Dialog d = new VeraDialog.Builder(a)
            .title(hasWeRead ? WR_MAINT_TITLE : SYS_MAINT_TITLE)
            .view(box)
            .positive("关闭", null)
            .show();
        d.setOnDismissListener(new android.content.DialogInterface.OnDismissListener() {
            @Override public void onDismiss(android.content.DialogInterface dialog) {
                hd.removeCallbacks(readStatus);
            }
        });
        hd.postDelayed(readStatus, 700);
    }

    private void offlineUpgradeDialog(String curVer, String updVer, String updFile, String updSrc, final boolean updNewer) {
        if (updVer.length() == 0) {
            new VeraDialog.Builder(a)
                .title("离线系统升级")
                .message("当前系统版本：v" + curVer + "\n\n未检测到升级包。请通过 USB MTP 或网页传书将升级包（Veradroid-Libra2-x.y.z-upgrade.zip）放入以下任一目录后，点击「重新扫描」：\n• Kobo Onboard/.adds/Veradroid-Libra2/update/\n• VeraDroid/Download/\n\n升级保留全部已安装应用、书籍与设置。")
                .negative("重新扫描", new Runnable() {
                    @Override public void run() {
                        HostLink.cmd("offlineupd check");
                        VeraToast.show(a, "正在重新扫描升级包…");
                        a.handler().postDelayed(new Runnable() {
                            @Override public void run() {
                                if (h.current() == BlocksHome.S_FIRMWARE_CONFIG) {
                                    h.invalidate(BlocksHome.S_FIRMWARE_CONFIG);
                                    h.show(BlocksHome.S_FIRMWARE_CONFIG);
                                    a.changed();
                                }
                            }
                        }, 800);
                    }
                })
                .positive("知道了", null)
                .show();
            return;
        }
        String loc = "download".equals(updSrc) ? "VeraDroid/Download/" : ".adds/Veradroid-Libra2/update/";
        String msg = "当前版本：v" + curVer
            + "\n检测到升级包：v" + updVer
            + "\n文件：" + loc + updFile
            + (updNewer
                ? "\n\n点击「立即重启升级」后系统会自动校验 SHA-256 并完成增量升级，保留全部应用、书籍与设置（约 30 秒后自动回到桌面）。"
                : "\n\n提示：该升级包版本号不高于当前系统（v" + curVer + "）。如确实需要覆盖重装，可点击「强制重装」。");
        new VeraDialog.Builder(a)
            .title("离线系统升级")
            .message(msg)
            .negative("稍后", null)
            .positive(updNewer ? "立即重启升级" : "强制重装", new Runnable() {
                @Override public void run() {
                    final long clicked = System.currentTimeMillis();
                    final java.io.File resFile = new java.io.File(HostLink.CTL + "offlineupd.result");
                    // 记下点击前的旧结果（mtime/inode）：File.lastModified() 只有 1 秒精度，宿主在同一秒里写下的
                    // ok=0 会比 clicked 小最多 999ms，只比 mtime 会漏掉；inode 变化能可靠区分“新写的结果”。
                    boolean oldExists = resFile.isFile();
                    long oldMtime = oldExists ? resFile.lastModified() : -1L;
                    long oldIno = oldExists ? HostLink.inode(resFile.getPath()) : -1L;
                    if (oldExists && resFile.delete()) { oldExists = false; oldMtime = -1L; oldIno = -1L; }
                    final boolean existed = oldExists;
                    final long prevMtime = oldMtime;
                    final long prevIno = oldIno;
                    HostLink.cmd(updNewer ? "offlineupd apply" : "offlineupd force");
                    VeraToast.show(a, "正在准备离线升级并重启系统…");
                    // 复制 / 校验大包要几十秒：以前只看一次（3.5 秒），失败原因几乎全被错过。现在 500ms 轮询，
                    // 拿到 ok=0 立刻弹原因，ok=1 就停（宿主马上会重启），最多等 120 秒（超时不打扰，重启会照常发生）。
                    final android.os.Handler hd = a.handler();
                    final Runnable poll = new Runnable() {
                        @Override public void run() {
                            if (a.isFinishing()) return;
                            if (System.currentTimeMillis() - clicked > 120000L) return;
                            // 宿主先 root 删掉旧结果再写新的：只认点击之后新写的那份，免得读到上一次的 ok=0
                            if (resFile.isFile() && (!existed
                                    || resFile.lastModified() != prevMtime
                                    || HostLink.inode(resFile.getPath()) != prevIno)) {
                                Map<String, String> r = HostLink.kv(resFile.getPath());
                                if ("0".equals(r.get("ok"))) {
                                    String err = r.get("error");
                                    new VeraDialog.Builder(a).title("升级准备失败")
                                        .message(err != null && err.length() > 0 ? err : "升级包校验失败")
                                        .positive("知道了", null).show();
                                    return;
                                }
                                if ("1".equals(r.get("ok"))) return;
                            }
                            hd.postDelayed(this, 500);
                        }
                    };
                    hd.postDelayed(poll, 500);
                }
            })
            .show();
    }

    private void diagExportDialog() {
        final java.io.File out = new java.io.File(HostLink.CTL + "diag.export");
        out.delete();
        HostLink.cmd("diagexport");
        VeraToast.show(a, "正在收集日志并打包到 Kobo 根目录…");
        final android.os.Handler hd = new android.os.Handler(android.os.Looper.getMainLooper());
        final long start = System.currentTimeMillis();
        final Runnable poll = new Runnable() {
            @Override public void run() {
                if (a.isFinishing()) return;
                if (out.isFile() && out.length() > 0) {
                    Map<String, String> r = HostLink.kv(out.getPath());
                    if ("1".equals(r.get("ok"))) {
                        String fn = r.get("file") != null ? r.get("file") : "veradroid-diag.tar.gz";
                        String kb = r.get("size_kb") != null ? r.get("size_kb") : "?";
                        new VeraDialog.Builder(a)
                            .title("诊断日志已导出")
                            .message("已打包到 Kobo 盘根目录：\n" + fn + "（" + kb + " KB）\n\n直接插数据线连接电脑，打开「Kobo Onboard」根目录即可拷出（最多自动保留最近 3 份）。")
                            .positive("知道了", null)
                            .show();
                    } else {
                        String err = r.get("error");
                        new VeraDialog.Builder(a)
                            .title("导出失败")
                            .message(err != null && err.length() > 0 ? err : "无法写入诊断包")
                            .positive("知道了", null)
                            .show();
                    }
                    return;
                }
                if (System.currentTimeMillis() - start > 30000L) {
                    VeraToast.show(a, "诊断日志仍在后台打包，请稍后查看 Kobo 根目录");
                    return;
                }
                hd.postDelayed(this, 800);
            }
        };
        hd.postDelayed(poll, 1200);
    }

    private static String compileSummary() {
        Map<String, String> m = HostLink.kv(HostLink.CTL + "compile.status");
        String st = m.get("state");
        if ("running".equals(st)) {
            String pkg = m.get("pkg") != null ? m.get("pkg") : "";
            String idx = m.get("index"), tot = m.get("total");
            return "正在后台预编译：" + pkg + (idx != null && tot != null ? "（" + idx + "/" + tot + "）" : "");
        }
        if ("waiting".equals(st) || "paused".equals(st)) {
            String msg = m.get("msg");
            return "等待预编译：" + (msg != null && msg.length() > 0 ? msg : "电量或内存条件满足后自动开始");
        }
        String last = m.get("last");
        if (last != null && last.length() > 0) return "空闲 · 上次：" + last + "（装新应用 5 分钟静止后自动优化）";
        return "空闲 · 新装应用会在静止 5 分钟后自动编译成机器码，启动更流畅。";
    }

    private static List<String[]> readCfgBackups() {
        List<String[]> out = new ArrayList<String[]>();
        try {
            java.io.BufferedReader r = new java.io.BufferedReader(new java.io.FileReader(HostLink.CTL + "cfgbackup.list"));
            String ln;
            while ((ln = r.readLine()) != null) {
                String[] f = ln.split("\t", -1);
                if (f.length >= 3 && f[0].endsWith(".tar.gz")) out.add(f);
            }
            r.close();
        } catch (Throwable ignored) { }
        return out;
    }

    private void cfgBackupDialog() {
        HostLink.cmd("cfgbackup list");
        final android.os.Handler hd = new android.os.Handler(android.os.Looper.getMainLooper());
        final LinearLayout box = new LinearLayout(a);
        box.setOrientation(LinearLayout.VERTICAL);
        box.setPadding(0, dp(4), 0, 0);
        TextView tip = Ui.text(a, "备份保存在 Kobo 盘 .adds/Veradroid-Libra2/backup/，包含显示/手势/应用优化设置、屏保选择与桌面布局（不含锁屏密码与账号凭证）。", 13, false);
        tip.setPadding(0, 0, 0, dp(8));
        box.addView(tip);
        final TextView msg = Ui.text(a, "正在读取备份列表…", 14, true);
        msg.setPadding(0, 0, 0, dp(8));
        box.addView(msg);
        final LinearLayout listBox = new LinearLayout(a);
        listBox.setOrientation(LinearLayout.VERTICAL);
        PageScrollView sv = new PageScrollView(a);
        sv.addView(listBox);
        sv.setLayoutParams(new ViewGroup.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, Math.min(dp(280), a.getResources().getDisplayMetrics().heightPixels / 3)));
        box.addView(sv);

        final android.app.Dialog[] dlgRef = { null };
        final Runnable[] renderRef = { null };
        final Runnable render = new Runnable() {
            @Override public void run() {
                if (a.isFinishing()) return;
                List<String[]> items = readCfgBackups();
                listBox.removeAllViews();
                if (items.isEmpty()) {
                    msg.setText("还没有配置备份，点下方按钮立即创建。");
                    return;
                }
                msg.setText("已有 " + items.size() + " 份配置备份（点击可还原或删除）：");
                for (int i = 0; i < items.size(); i++) {
                    final String[] it = items.get(i);
                    if (i > 0) listBox.addView(Blocks.hair(a));
                    LinearLayout row = Blocks.navRow(a, it[2], it[0] + " · " + it[1] + " KB", new View.OnClickListener() {
                        @Override public void onClick(View v) {
                            new VeraDialog.Builder(a)
                                .title(it[2])
                                .message("文件：" + it[0] + "（" + it[1] + " KB）\n\n还原后将覆盖当前的显示、手势、应用优化和桌面布局配置。")
                                .negative("删除", new Runnable() {
                                    @Override public void run() {
                                        HostLink.cmd("cfgbackup delete " + it[0]);
                                        VeraToast.show(a, "已删除备份");
                                        hd.postDelayed(renderRef[0], 700);
                                    }
                                })
                                .positive("还原此备份", new Runnable() {
                                    @Override public void run() {
                                        new java.io.File(HostLink.CTL + "cfgbackup.result").delete();
                                        HostLink.cmd("cfgbackup restore " + it[0]);
                                        VeraToast.show(a, "正在还原配置…");
                                        hd.postDelayed(new Runnable() {
                                            @Override public void run() {
                                                Map<String, String> r = HostLink.kv(HostLink.CTL + "cfgbackup.result");
                                                if ("1".equals(r.get("ok")) && "restore".equals(r.get("op"))) {
                                                    if (dlgRef[0] != null) dlgRef[0].dismiss();
                                                    new VeraDialog.Builder(a)
                                                        .title("配置已还原")
                                                        .message("宿主显示与手势配置已立即生效；建议重启安卓以加载还原后的桌面卡片与快捷面板偏好。")
                                                        .negative("稍后", null)
                                                        .positive("立即重启安卓", new Runnable() {
                                                            @Override public void run() { HostLink.cmd("restart"); }
                                                        }).show();
                                                } else {
                                                    String err = r.get("error");
                                                    VeraToast.show(a, err != null && err.length() > 0 ? "还原失败：" + err : "还原未完成，请重试");
                                                }
                                            }
                                        }, 1500);
                                    }
                                }).show();
                        }
                    });
                    listBox.addView(row, Blocks.match());
                }
            }
        };
        renderRef[0] = render;

        LinearLayout actRow = new LinearLayout(a);
        actRow.setPadding(0, dp(10), 0, 0);
        actRow.addView(Blocks.button(a, "立即备份当前配置", true, new View.OnClickListener() {
            @Override public void onClick(View v) {
                new java.io.File(HostLink.CTL + "cfgbackup.result").delete();
                msg.setText("正在备份配置到 Kobo 盘…");
                HostLink.cmd("cfgbackup save");
                hd.postDelayed(new Runnable() {
                    @Override public void run() {
                        Map<String, String> r = HostLink.kv(HostLink.CTL + "cfgbackup.result");
                        if ("1".equals(r.get("ok")) && "save".equals(r.get("op"))) {
                            VeraToast.show(a, "已备份：" + r.get("file"));
                        } else if (r.get("error") != null) {
                            VeraToast.show(a, "备份失败：" + r.get("error"));
                        }
                        render.run();
                    }
                }, 1200);
            }
        }), Blocks.weight(1));
        box.addView(actRow, Blocks.match());

        dlgRef[0] = new VeraDialog.Builder(a)
            .title("配置备份与还原")
            .view(box)
            .positive("关闭", null)
            .show();
        dlgRef[0].setOnDismissListener(new android.content.DialogInterface.OnDismissListener() {
            @Override public void onDismiss(android.content.DialogInterface dialog) { hd.removeCallbacksAndMessages(null); }
        });
        hd.postDelayed(render, 500);
        hd.postDelayed(render, 1200);
    }

    // ------------------------------------------------------------------ 首页卡片

    private View cards() {
        LinearLayout c = content();
        final List<String> order = BlocksCards.order(a);
        List<String> rows = new ArrayList<String>(order);
        for (String id : BlocksCards.IDS) if (!rows.contains(id)) rows.add(id);
        LinearLayout g = group(c, "首页卡片（从上到下）");
        for (final String id : rows) {
            final boolean on = order.contains(id);
            LinearLayout r = new LinearLayout(a);
            r.setGravity(Gravity.CENTER_VERTICAL);
            r.setPadding(dp(12), dp(6), dp(8), dp(6));
            r.setMinimumHeight(dp(60));
            LinearLayout left = new LinearLayout(a);
            left.setOrientation(LinearLayout.VERTICAL);
            TextView name = BlocksCards.line(a, BlocksCards.name(a, id), 16, on);
            left.addView(name);
            left.addView(Blocks.cap(a, BlocksCards.en(id)));
            r.addView(left, Blocks.weight(1));
            if (BlocksCards.isWidget(id)) {
                final int wid = BlocksCards.widgetId(id);
                r.addView(Blocks.squareButton(a, Icons.Kind.MORE, new View.OnClickListener() { @Override public void onClick(View v) { widgetMenu(wid); } }));
            } else {
                r.addView(toggle(on, new Icons.Toggle.Listener() { @Override public void onToggle(boolean v) {
                    List<String> l = BlocksCards.order(a);
                    if (v && !l.contains(id)) { l.add(id); h.flashCard = id; } else if (!v) l.remove(id);
                    saveOrder(l);
                } }));
            }
            if (on) {
                View sp = new View(a); r.addView(sp, Blocks.lp(dp(8), 1));
                r.addView(Blocks.squareButton(a, Icons.Kind.CHEV_U, new View.OnClickListener() { @Override public void onClick(View v) { move(id, -1); } }));
                View sp2 = new View(a); r.addView(sp2, Blocks.lp(dp(6), 1));
                r.addView(Blocks.squareButton(a, Icons.Kind.CHEV_D, new View.OnClickListener() { @Override public void onClick(View v) { move(id, 1); } }));
            }
            add(g, r);
        }
        LinearLayout more = group(c, "卡片内容");
        add(more, Blocks.navRow(a, "添加 Android 小部件", "已安装应用提供的小部件，更新最多一分钟一次", new View.OnClickListener() {
            @Override public void onClick(View v) { BlocksCards.pickWidget(a, new Runnable() { @Override public void run() { refresh(); } }); } }));
        add(more, Blocks.navRow(a, "继续阅读认哪些应用", "已认 " + installedReaders() + " 个已安装的阅读应用（EinkBro 等浏览器默认不算）", new View.OnClickListener() {
            @Override public void onClick(View v) { readersDialog(); } }));
        String q = prefs.getString("blk_quick", "");
        add(more, Blocks.navRow(a, "快捷应用", q.length() == 0 ? "还没挑" : "已挑 " + q.split(",").length + " 个", new View.OnClickListener() {
            @Override public void onClick(View v) { quickApps(); } }));
        String city = prefs.getString("wx_city", "");
        add(more, Blocks.navRow(a, "天气城市", city.length() == 0 ? "还没设" : city, new View.OnClickListener() {
            @Override public void onClick(View v) { BlocksCards.cityDialog(a, new Runnable() { @Override public void run() { refresh(); } }); } }));
        return shell("Home / cards", "首页卡片", c);
    }

    private void refresh() { h.invalidate(BlocksHome.HOME); if (h.current() == BlocksHome.S_CARDS) { h.show(BlocksHome.S_CARDS); a.changed(); } }

    private void saveOrder(List<String> l) {
        BlocksCards.save(a, l);
        if (BlocksCards.hasWidgets(a)) BlocksCards.startListening(a);
        refresh();
    }

    private void move(String id, int dir) {
        List<String> l = BlocksCards.order(a);
        int i = l.indexOf(id), j = i + dir;
        if (i < 0 || j < 0 || j >= l.size()) return;
        l.set(i, l.get(j));
        l.set(j, id);
        saveOrder(l);
    }

    private void widgetMenu(final int id) {
        int sz = prefs.getInt("wsz_" + id, 1);
        new VeraDialog.Builder(a).title(BlocksCards.name(a, "w" + id))
            .items(new String[] { "高度：小", "高度：中", "高度：大", "移除这个小部件" }, new VeraDialog.OnPick() {
                @Override public void onPick(int w) {
                    if (w < 3) prefs.edit().putInt("wsz_" + id, w).apply();
                    else BlocksCards.removeWidget(a, id);
                    refresh();
                }
            }).selected(sz).negative("取消", null).show();
    }

    private int installedReaders() { int n = 0; for (String p : BlocksCards.readers(a)) if (a.findApp(p) != null) n++; return n; }

    /** 继续阅读认哪些应用：已安装的应用一个个列出来，点一下勾上 / 去掉。 */
    private void readersDialog() {
        final List<ResolveInfo> apps = a.appList();
        if (apps.isEmpty()) { VeraToast.show(a, "还没有安装应用"); return; }
        final List<String> chosen = BlocksCards.readers(a);
        final LinearLayout box = new LinearLayout(a);
        box.setOrientation(LinearLayout.VERTICAL);
        final TextView[] rows = new TextView[apps.size()];
        final Runnable paint = new Runnable() { @Override public void run() {
            for (int i = 0; i < rows.length; i++) rows[i].setText((chosen.contains(apps.get(i).activityInfo.packageName) ? "[x] " : "[  ] ") + a.labelFor(apps.get(i)));
        } };
        for (int i = 0; i < rows.length; i++) {
            final String pkg = apps.get(i).activityInfo.packageName;
            TextView r = Ui.text(a, "", 18, false);
            r.setPadding(dp(8), dp(9), dp(8), dp(9));
            r.setOnClickListener(new View.OnClickListener() { @Override public void onClick(View v) { if (!chosen.remove(pkg)) chosen.add(pkg); paint.run(); } });
            rows[i] = r;
            box.addView(r);
        }
        paint.run();
        PageScrollView sv = new PageScrollView(a);
        sv.addView(box);
        sv.setLayoutParams(new ViewGroup.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, Math.min(dp(420), a.getResources().getDisplayMetrics().heightPixels / 2)));
        new VeraDialog.Builder(a).title("继续阅读认哪些应用").message("从这些应用回到桌面时，首页“继续阅读”会记下它和离开时的画面。").view(sv)
            .negative("恢复默认", new Runnable() { @Override public void run() { prefs.edit().remove("blk_readers").apply(); refresh(); } })
            .positive("保存", new Runnable() { @Override public void run() { prefs.edit().putString("blk_readers", android.text.TextUtils.join(",", chosen)).apply(); refresh(); } }).show();
    }

    /** 快捷应用：点一下加入（按点的先后排），再点一下拿掉；最多 5 个。 */
    private void quickApps() {
        final List<ResolveInfo> apps = a.appList();
        if (apps == null || apps.isEmpty()) { VeraToast.show(a, "应用列表仍在加载，请稍候再试"); return; }
        final List<String> chosen = new ArrayList<String>();
        for (String s : prefs.getString("blk_quick", "").split(",")) if (s.length() > 0) chosen.add(s);
        final LinearLayout box = new LinearLayout(a);
        box.setOrientation(LinearLayout.VERTICAL);
        final TextView[] rows = new TextView[apps.size()];
        final Runnable paint = new Runnable() { @Override public void run() {
            for (int i = 0; i < rows.length; i++) {
                int at = chosen.indexOf(apps.get(i).activityInfo.packageName);
                rows[i].setText((at >= 0 ? "[" + (at + 1) + "] " : "[  ] ") + a.labelFor(apps.get(i)));
            }
        } };
        for (int i = 0; i < rows.length; i++) {
            final String pkg = apps.get(i).activityInfo.packageName;
            TextView r = Ui.text(a, "", 18, false);
            r.setPadding(dp(8), dp(9), dp(8), dp(9));
            r.setOnClickListener(new View.OnClickListener() { @Override public void onClick(View v) {
                if (chosen.contains(pkg)) chosen.remove(pkg); else if (chosen.size() < 5) chosen.add(pkg); else VeraToast.show(a, "最多 5 个");
                paint.run();
            } });
            rows[i] = r;
            box.addView(r);
        }
        paint.run();
        PageScrollView sv = new PageScrollView(a);
        sv.addView(box);
        sv.setLayoutParams(new ViewGroup.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, Math.min(dp(420), a.getResources().getDisplayMetrics().heightPixels / 2)));
        new VeraDialog.Builder(a).title("快捷应用").message("点一下加入（数字是顺序），再点一下拿掉。最多 5 个。").view(sv).negative("取消", null)
            .positive("保存", new Runnable() { @Override public void run() {
                prefs.edit().putString("blk_quick", android.text.TextUtils.join(",", chosen)).apply();
                if (!BlocksCards.order(a).contains("apps") && !chosen.isEmpty()) { List<String> l = BlocksCards.order(a); l.add("apps"); BlocksCards.save(a, l); }
                refresh();
            } }).show();
    }

}
