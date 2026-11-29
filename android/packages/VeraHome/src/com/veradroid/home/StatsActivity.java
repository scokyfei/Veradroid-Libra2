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
import java.util.Locale;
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
        if (HostLink.isKobo()) {
            list.addView(Blocks.sectionTitle(this, "电量", 22));
            final LinearLayout detail = new LinearLayout(this);
            detail.setOrientation(LinearLayout.VERTICAL);
            list.addView(detail);
            final String level = Stats.batteryLines(this)[0];
            addLines(detail, new String[] {"正在读取今日耗电记录…"});
            new Thread(new Runnable() {
                @Override public void run() {
                    Ui.lowPriority();
                    final BatteryBreakdown stats = readBatteryDetails();
                    final boolean plugged = "1".equals(HostLink.kv(HostLink.CTL + "status").get("extpwr"));
                    runOnUiThread(new Runnable() {
                        @Override public void run() {
                            if (!isFinishing() && detail.getParent() == list) {
                                detail.removeAllViews();
                                renderBattery(detail, stats, level, plugged);
                            }
                        }
                    });
                }
            }, "battery-breakdown").start();
        } else {
            section("电量", Stats.batteryLines(this));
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

    private static BatteryBreakdown readBatteryDetails() {
        Calendar day = Calendar.getInstance();
        long now = day.getTimeInMillis() / 1000;
        day.set(Calendar.HOUR_OF_DAY, 0);
        day.set(Calendar.MINUTE, 0);
        day.set(Calendar.SECOND, 0);
        day.set(Calendar.MILLISECOND, 0);
        try (FileReader records = new FileReader("/data/.vd-battery-detail.log")) {
            return BatteryBreakdown.read(records, day.getTimeInMillis() / 1000, now);
        } catch (IOException ignored) {
            return new BatteryBreakdown();
        }
    }

    private void renderBattery(LinearLayout target, BatteryBreakdown stats, String level, boolean plugged) {
        addLines(target, new String[] {level + (plugged ? " · 接电暂停采样" : "")});
        if (stats.total.seconds == 0) {
            addLines(target, new String[] {"今日暂无耗电记录"});
            return;
        }
        batteryRow(target, true, "今日", "时长", "耗电占比", "平均功耗");
        batteryComponentRow(target, "前光", stats.light, stats.total.mah);
        batteryComponentRow(target, "Wi-Fi", stats.wifi, stats.total.mah);
        batteryComponentRow(target, "蓝牙", stats.bluetooth, stats.total.mah);

        List<Map.Entry<String, BatteryBreakdown.Usage>> apps = new ArrayList<>(stats.apps.entrySet());
        Collections.sort(apps, new Comparator<Map.Entry<String, BatteryBreakdown.Usage>>() {
            @Override public int compare(Map.Entry<String, BatteryBreakdown.Usage> a, Map.Entry<String, BatteryBreakdown.Usage> b) {
                return Double.compare(b.getValue().mah, a.getValue().mah);
            }
        });
        for (Map.Entry<String, BatteryBreakdown.Usage> entry : apps) {
            BatteryBreakdown.Usage usage = entry.getValue();
            batteryUsageRow(target, appLabel(entry.getKey()), usage.seconds, usage, stats.total.mah);
        }
        TextView note = Ui.text(this, "占比以采样整机耗电为基准。「整机」和应用计使用期间的整机耗电，可重叠。其余功能为估算增量。", 13, false);
        note.setPadding(0, dp(5), 0, dp(2));
        target.addView(note);
    }

    private void batteryComponentRow(LinearLayout target, String name, BatteryBreakdown.Component component, double totalMah) {
        BatteryBreakdown.Usage enabled = component.enabledUsage;
        BatteryBreakdown.Usage displayed = component.displayUsage();
        String label = displayed == enabled && enabled.seconds > 0 ? name + "（整机）" : name;
        batteryUsageRow(target, label, enabled.seconds, displayed, totalMah);
    }

    private void batteryUsageRow(LinearLayout target, String name, long seconds, BatteryBreakdown.Usage usage, double totalMah) {
        String share = usage.seconds > 0 && totalMah > 0
            ? String.format(Locale.US, "%.1f%%", Math.max(0, Math.min(100, 100 * usage.mah / totalMah))) : "—";
        double power = usage.milliwatts();
        String watts = Double.isNaN(power) ? "—" : Math.max(0, Math.round(power)) + " mW";
        String time = seconds < 60 ? seconds + " 秒" : Stats.duration(seconds * 1000);
        batteryRow(target, false, name, time, share, watts);
    }

    private void batteryRow(LinearLayout target, boolean header, String... cells) {
        LinearLayout row = new LinearLayout(this);
        row.setGravity(Gravity.CENTER_VERTICAL);
        for (int i = 0; i < cells.length; i++) {
            TextView text = Ui.text(this, cells[i], 14, header);
            text.setPadding(0, dp(5), 0, dp(5));
            text.setGravity(i == 0 ? Gravity.START : Gravity.END);
            if (i == 0) {
                text.setMaxLines(2);
                text.setEllipsize(android.text.TextUtils.TruncateAt.END);
            }
            row.addView(text, new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, i == 0 ? 1.5f : 1f));
        }
        target.addView(row);
        target.addView(Blocks.sep(this));
    }

    private String appLabel(String pkg) {
        if ("com.veradroid.home".equals(pkg)) return "VeraHome";
        if ("com.tencent.weread.eink".equals(pkg) || "com.tencent.weread".equals(pkg)) return "微信读书";
        try {
            return String.valueOf(getPackageManager().getApplicationLabel(getPackageManager().getApplicationInfo(pkg, 0)));
        } catch (android.content.pm.PackageManager.NameNotFoundException ignored) {
            return pkg;
        }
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
