package com.veradroid.home;

import android.content.Context;
import android.content.Intent;

/**
 * 盖在当前应用上面的“设置”（下拉面板的 设置 / 全部设置、宿主的 settings 动作）：单独的任务（taskAffinity
 * com.veradroid.home.settings，不进最近任务），用 NEW_TASK 打开。在根页按返回或点右上角 ✕ 就 finish，
 * 回到原来在前台的那个应用——那个应用没有被切到桌面、也不会重开。
 *
 * 独立模式只搭当前设置页。Kobo 的方块和经典桌面共用分类页，也可以直接进入传书区。
 */
public class SettingsActivity extends HomeActivity {
    static void open(Context c) {
        open(c, false);
    }

    static void openTransfer(Context c) {
        open(c, true);
    }

    private static void open(Context c, boolean transfer) {
        Intent i = new Intent(c, SettingsActivity.class);
        i.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK | Intent.FLAG_ACTIVITY_NO_ANIMATION);
        i.putExtra("settings", true);
        i.putExtra("transfer", transfer);
        try { c.startActivity(i); } catch (Throwable t) { android.util.Log.w("VeraHome", "settings: " + t); }
    }
}
