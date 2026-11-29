// SPDX-License-Identifier: GPL-3.0-or-later
package com.veradroid.home;

import android.app.Activity;
import android.graphics.Color;
import android.os.Bundle;
import android.view.Gravity;
import android.view.View;
import android.view.ViewGroup;
import android.widget.LinearLayout;
import android.widget.ScrollView;
import android.widget.TextView;

import java.io.FileReader;
import java.io.IOException;
import java.util.ArrayList;
import java.util.Calendar;
import java.util.Collections;
import java.util.Comparator;
import java.util.List;
import java.util.Map;

/** Battery and reading summary, in the same plain e-ink list style as the store. */
public class StatsActivity extends Activity {
    private LinearLayout list;

    @Override protected void onCreate(Bundle b) {
        super.onCreate(b);
        getWindow().setBackgroundDrawable(new android.graphics.drawable.ColorDrawable(Color.WHITE));
        getWindow().setWindowAnimations(0);
        LinearLayout page = new LinearLayout(this);
        page.setOrientation(LinearLayout.VERTICAL);
        page.setBackgroundColor(Color.WHITE);
        page.setPadding(dp(16), dp(8), dp(16), dp(8));
        setContentView(page);

        TextView title = Ui.text(this, "使用统计", 30, true);
        title.setPadding(0, dp(8), 0, dp(4));
        page.addView(title);

        TextView sub = Ui.text(this, "只在本机统计，不上传。", 14, false);
        sub.setTextColor(Color.DKGRAY);
        sub.setPadding(0, 0, 0, dp(8));
        page.addView(sub);

        ScrollView scroll = new ScrollView(this);
        list = new LinearLayout(this);
        list.setOrientation(LinearLayout.VERTICAL);
        scroll.addView(list, new ViewGroup.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT));
        page.addView(scroll, new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 0, 1));

        LinearLayout actions = new LinearLayout(this);
        actions.setGravity(Gravity.CENTER_VERTICAL);
        actions.addView(Ui.button(this, "返回", 16, false, new View.OnClickListener() {
            @Override public void onClick(View v) { finish(); }
        }), new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1));
        actions.addView(Ui.button(this, "重置阅读", 16, false, new View.OnClickListener() {
            @Override public void onClick(View v) {
                new VeraDialog.Builder(StatsActivity.this).title("重置阅读统计")
                    .message("清空本机已记录的阅读时长与页数？（不影响书籍阅读进度）")
                    .negative("取消", null)
                    .positive("重置", new Runnable() { @Override public void run() {
                        Stats.resetReading(StatsActivity.this);
                        render();
                        VeraToast.show(StatsActivity.this, "已重置阅读统计");
                    } }).show();
            }
        }), new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1));
        actions.addView(Ui.button(this, "刷新", 16, true, new View.OnClickListener() {
            @Override public void onClick(View v) { render(); }
        }), new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1));
        page.addView(actions);
        Blocks.restyle(this, page, title, actions, "Stats / on this device");
        render();
    }

    private void render() {
        list.removeAllViews();
        section("电量", Stats.batteryLines(this));
        if (HostLink.isKobo()) {
            list.addView(Blocks.sectionTitle(this, "电量分析", 22));
            final LinearLayout detail = new LinearLayout(this);
            detail.setOrientation(LinearLayout.VERTICAL);
            list.addView(detail);
            addLines(detail, new String[] {"正在读取今日耗电记录…"});
            new Thread(new Runnable() {
                @Override public void run() {
                    Ui.lowPriority();
                    final String[] lines = batteryDetailLines();
                    runOnUiThread(new Runnable() {
                        @Override public void run() {
                            if (!isFinishing() && detail.getParent() == list) {
                                detail.removeAllViews();
                                addLines(detail, lines);
                            }
                        }
                    });
                }
            }, "battery-breakdown").start();
        }
        section("阅读", Stats.readingLines(this));
        String[] apps = Stats.appReadingLines(this);
        if (apps.length > 0) section("按应用分布", apps);
    }

    private void section(String title, String[] lines) {
        list.addView(Blocks.sectionTitle(this, title, 22));
        addLines(list, lines);
    }

    private void addLines(LinearLayout target, String[] lines) {
        for (String line : lines) {
            TextView t = Ui.text(this, line, 16, false);
            t.setPadding(0, dp(5), 0, dp(5));
            target.addView(t);
            target.addView(Blocks.sep(this));
        }
    }

    private String[] batteryDetailLines() {
        Calendar day = Calendar.getInstance();
        long now = day.getTimeInMillis() / 1000;
        day.set(Calendar.HOUR_OF_DAY, 0);
        day.set(Calendar.MINUTE, 0);
        day.set(Calendar.SECOND, 0);
        day.set(Calendar.MILLISECOND, 0);
        BatteryBreakdown stats;
        try (FileReader records = new FileReader("/data/.vd-battery-detail.log")) {
            stats = BatteryBreakdown.read(records, day.getTimeInMillis() / 1000, now);
        } catch (IOException ignored) {
            stats = new BatteryBreakdown();
        }

        List<String> lines = new ArrayList<>();
        if ("1".equals(HostLink.kv(HostLink.CTL + "status").get("extpwr"))) {
            lines.add("已接电源，分项采样暂停。");
        }
        if (stats.total.seconds == 0) {
            lines.add("今天还没有分项样本。拔掉电源正常使用后，前光、Wi-Fi、蓝牙和应用数据会逐步显示。");
            return lines.toArray(new String[0]);
        }
        lines.add("今日整机耗电 " + charge(stats.total.mah) + " · 已采样 " + duration(stats.total.seconds));
        lines.add(componentLine("前光", stats.light));
        lines.add(componentLine("Wi-Fi", stats.wifi));
        lines.add(componentLine("蓝牙", stats.bluetooth));
        lines.add("功能增量用相近条件下各至少 10 分钟的开关样本估算。仅统计电池供电且设备唤醒的时段。");

        List<Map.Entry<String, BatteryBreakdown.Usage>> apps = new ArrayList<>(stats.apps.entrySet());
        Collections.sort(apps, new Comparator<Map.Entry<String, BatteryBreakdown.Usage>>() {
            @Override public int compare(Map.Entry<String, BatteryBreakdown.Usage> a, Map.Entry<String, BatteryBreakdown.Usage> b) {
                return Double.compare(b.getValue().mah, a.getValue().mah);
            }
        });
        int shown = 0;
        for (Map.Entry<String, BatteryBreakdown.Usage> entry : apps) {
            BatteryBreakdown.Usage usage = entry.getValue();
            if (usage.seconds < 60) continue;
            String pkg = entry.getKey();
            String suffix = BatteryBreakdown.HOME.equals(pkg) ? "" : " · " + extraLine(stats.appEstimate(pkg), "对照不足");
            lines.add(appLabel(pkg) + " · 前台 " + duration(usage.seconds) + " · 期间整机 " + charge(usage.mah) + suffix);
            if (++shown == 8) break;
        }
        if (shown > 0) lines.add("应用增量以相近条件下的 VeraHome 为对照。各项使用期间的整机耗电可能重叠。");
        return lines.toArray(new String[0]);
    }

    private String appLabel(String pkg) {
        if (BatteryBreakdown.HOME.equals(pkg)) return "VeraHome";
        if ("com.tencent.weread.eink".equals(pkg) || "com.tencent.weread".equals(pkg)) return "微信读书";
        try {
            return String.valueOf(getPackageManager().getApplicationLabel(getPackageManager().getApplicationInfo(pkg, 0)));
        } catch (android.content.pm.PackageManager.NameNotFoundException ignored) {
            return pkg;
        }
    }

    private static String componentLine(String name, BatteryBreakdown.Component component) {
        BatteryBreakdown.Usage on = component.enabledUsage;
        if (on.seconds == 0) return name + " · 暂无开启样本";
        return name + " · 开启 " + duration(on.seconds) + " · " +
            extraLine(component.estimate(), "期间整机 " + charge(on.mah) + "（开关对照不足）");
    }

    private static String extraLine(BatteryBreakdown.Estimate estimate, String missing) {
        if (estimate.seconds == 0) return missing;
        return (estimate.mah >= 1 ? "额外约 " + charge(estimate.mah) : "额外耗电低于测量分辨率")
            + "（有对照 " + duration(estimate.seconds) + "）";
    }

    private static String duration(long seconds) {
        return seconds < 60 ? "不足 1 分钟" : Stats.duration(seconds * 1000);
    }

    private static String charge(double mah) {
        return Math.max(0, Math.round(mah)) + " mAh";
    }

    private int dp(int v) { return Ui.dp(this, v); }

    @Override protected void onResume() {
        super.onResume();
        StatusBarService.setSuppressed(true);
        StatusBarService.refresh(this);
        Stats.sampleBattery(this);
    }
    @Override protected void onPause() {
        StatusBarService.setSuppressed(false);
        StatusBarService.refresh(this);
        super.onPause();
    }
}
