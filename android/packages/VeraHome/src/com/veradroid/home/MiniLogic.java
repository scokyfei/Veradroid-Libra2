package com.veradroid.home;

/**
 * 角落小状态（Wi-Fi + 电量）的纯逻辑：没有 Android 类，JVM 能直接测（tests/mini-status-test.sh）。
 * 目标：墨水屏上只在“显示的东西真的变了”时才重画——电量按 5% 一档、Wi-Fi 三态、可选的分钟。
 */
final class MiniLogic {
    private MiniLogic() { }

    static final int WIFI_OFF = 0, WIFI_NOLINK = 1, WIFI_LINK = 2;
    static final int TOP_RIGHT = 0, TOP_LEFT = 1, BOTTOM_RIGHT = 2, BOTTOM_LEFT = 3;
    static final String[] POS_LABELS = { "右上角", "左上角", "右下角", "左下角" };
    static final int STEP = 5;

    static int clampPos(int p) { return p < TOP_RIGHT || p > BOTTOM_LEFT ? TOP_RIGHT : p; }
    static boolean right(int pos) { return clampPos(pos) == TOP_RIGHT || clampPos(pos) == BOTTOM_RIGHT; }
    static boolean top(int pos) { return clampPos(pos) == TOP_RIGHT || clampPos(pos) == TOP_LEFT; }

    /** 电量按 5% 一档往下取整（97 -> 95）；0 ~ 4 显示 0，100 显示 100；读不到（<0）返回 -1。 */
    static int battStep(int pct) {
        if (pct < 0) return -1;
        if (pct >= 100) return 100;
        return pct / STEP * STEP;
    }

    /** Wi-Fi：宿主 status 里 wifi=0|1 是无线电开关，lanip 有地址才算连上。 */
    static int wifiState(String wifi, String lanip) {
        if ("0".equals(wifi)) return WIFI_OFF;
        return lanip != null && lanip.trim().length() > 0 ? WIFI_LINK : WIFI_NOLINK;
    }

    /** 画面签名：不一样才重画。clockMin < 0 = 不显示时间。 */
    static String signature(int wifi, int pct, boolean charging, int clockMin, int pos) {
        return wifi + "|" + battStep(pct) + "|" + (charging ? 1 : 0) + "|" + clockMin + "|" + clampPos(pos);
    }

    static boolean changed(String last, String now) { return last == null || !last.equals(now); }

    static String battText(int pct, boolean charging) {
        int s = battStep(pct);
        return s < 0 ? "" : s + "%" + (charging ? "+" : "");
    }

    /** 时间用的“分钟”：小时 * 60 + 分，用来比较（不显示时间时 -1）。 */
    static int clockMinute(boolean show, int hour, int minute) { return show ? hour * 60 + minute : -1; }
}
