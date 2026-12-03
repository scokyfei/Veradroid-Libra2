package com.veradroid.home;

import android.app.Service;
import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.content.IntentFilter;
import android.graphics.Canvas;
import android.graphics.Color;
import android.graphics.Paint;
import android.graphics.PixelFormat;
import android.graphics.RectF;
import android.os.BatteryManager;
import android.os.Handler;
import android.os.IBinder;
import android.util.Log;
import android.view.Gravity;
import android.view.MotionEvent;
import android.view.View;
import android.view.WindowManager;

import java.util.Calendar;
import java.util.Map;

/**
 * 阅读时的角落小状态（设置里默认关）：屏幕一个角上两小块——Wi-Fi 图标和电量 %（可选再加时间），不用拉下拉面板就能看到
 * Wi-Fi 开没开、连没连上（下载完章节关掉 Wi-Fi 离线读省电，就看这个图标）。点 Wi-Fi 图标开 / 关 Wi-Fi，走和下拉面板一样的宿主命令（wifi 0|1）。
 *
 * 墨水屏友好：
 *  - 不轮询、不动画。只有广播 / inotify 触发：电池广播（按 5% 一档才重画）、宿主写 ctl/status（Wi-Fi 开关 / 地址）、屏幕亮、前台应用换了时问宿主要一次 status、
 *    显示时间时才多听一个分钟广播。
 *  - 画面签名（MiniLogic.signature）没变就不 invalidate，不会让显示桥白白刷一块。
 *  - 两个很小的窗口：Wi-Fi 图标（接触摸，只有它自己那一块）、电量文字（FLAG_NOT_TOUCHABLE，触摸直接穿到下面的应用）；除此之外不盖任何东西。
 *  - 桌面 / 面板 / 设置等自己的页面在前台时隐藏（和 StatusBarService 用同一套抑止）；锁屏窗口比它们都高，盖在上面。
 *  - 完整的“状态栏”开着时不画（它已经有时间和电量）。
 */
public class MiniStatusService extends Service {
    private static final String TAG = "VeraMiniStatus";
    static final String KEY_ON = "mini_on", KEY_POS = "mini_pos", KEY_CLOCK = "mini_clock";
    private static volatile boolean active;

    private WindowManager wm;
    private WifiIcon icon;
    private InfoView info;
    private boolean shown;
    private String lastSig;
    private int wifiNow = MiniLogic.WIFI_NOLINK;
    private int pctNow = -1;
    private boolean chargingNow;
    private boolean receivers;
    private boolean clockReceiver;
    private final Handler handler = new Handler();

    /** 设置或抑止变了：按当前设置开 / 关。可以从任何地方多次调用。 */
    static void sync(Context c) { sync(c, false); }

    /** reload = 设置（开关 / 位置 / 时间）变了：整个重搭；否则只是抑止状态变了，已经在跑就只重画一次判断。 */
    static void sync(Context c, boolean reload) {
        boolean want = false;
        try {
            android.content.SharedPreferences p = Store.prefs(c, "home");
            want = p.getBoolean(KEY_ON, false) && !p.getBoolean("statusbar", true);
        } catch (Throwable ignored) { }
        if (want) c.startService(new Intent(c, MiniStatusService.class).putExtra("reload", reload));
        else if (active) c.stopService(new Intent(c, MiniStatusService.class));
    }

    /** 前台应用换了（HostService 看到的）：Wi-Fi 的状态宿主不会主动说，问一次。 */
    static void onForeground(Context c) {
        if (active) HostLink.cmd("status");
    }

    private final BroadcastReceiver rx = new BroadcastReceiver() {
        @Override public void onReceive(Context c, Intent i) {
            String a = i.getAction();
            if (Intent.ACTION_BATTERY_CHANGED.equals(a)) {
                int lv = i.getIntExtra(BatteryManager.EXTRA_LEVEL, -1), sc = i.getIntExtra(BatteryManager.EXTRA_SCALE, 100);
                if (lv >= 0 && sc > 0) pctNow = Math.min(100, lv * 100 / sc);
                int st = i.getIntExtra(BatteryManager.EXTRA_STATUS, -1);
                chargingNow = st == BatteryManager.BATTERY_STATUS_CHARGING || st == BatteryManager.BATTERY_STATUS_FULL;
                redraw();
            } else if (Intent.ACTION_SCREEN_ON.equals(a)) {
                HostLink.cmd("status");
            } else {
                redraw();   // 分钟 / 改时间
            }
        }
    };

    private final CtlWatch.Listener ctl = new CtlWatch.Listener() {
        @Override public void onCtl(String name) {
            if (!"status".equals(name)) return;
            handler.post(new Runnable() { @Override public void run() { readStatus(); redraw(); } });
        }
    };

    private void readStatus() {
        try {
            Map<String, String> st = HostLink.status(this);
            wifiNow = MiniLogic.wifiState(st.get("wifi"), st.get("lanip"));
        } catch (Throwable ignored) { }
    }

    @Override public IBinder onBind(Intent i) { return null; }

    @Override public int onStartCommand(Intent i, int flags, int startId) {
        android.content.SharedPreferences p = Store.prefs(this, "home");
        if (!p.getBoolean(KEY_ON, false) || p.getBoolean("statusbar", true)) { teardown(); stopSelf(); return START_NOT_STICKY; }
        boolean reload = i == null || i.getBooleanExtra("reload", false) || !active;
        active = true;
        if (!reload && receivers) { redraw(); return START_STICKY; }
        if (!receivers) {
            IntentFilter f = new IntentFilter(Intent.ACTION_BATTERY_CHANGED);
            f.addAction(Intent.ACTION_SCREEN_ON);
            try {
                Intent sticky = registerReceiver(rx, f);   // 粘性广播：马上给一次当前电量
                receivers = true;
                if (sticky != null) rx.onReceive(this, sticky);
            } catch (Throwable t) { Log.w(TAG, "receiver: " + t); }
            CtlWatch.add(ctl);
        }
        boolean wantClock = p.getBoolean(KEY_CLOCK, false);
        if (wantClock && !clockReceiver) {
            IntentFilter t = new IntentFilter(Intent.ACTION_TIME_TICK);
            t.addAction(Intent.ACTION_TIME_CHANGED); t.addAction(Intent.ACTION_TIMEZONE_CHANGED);
            try { registerReceiver(rx, t); clockReceiver = true; } catch (Throwable ignored) { }
        } else if (!wantClock && clockReceiver) {
            // 同一个 receiver 的两次注册：整个撤掉再只注册电池 / 亮屏
            try { unregisterReceiver(rx); } catch (Throwable ignored) { }
            clockReceiver = false; receivers = false;
            IntentFilter f = new IntentFilter(Intent.ACTION_BATTERY_CHANGED);
            f.addAction(Intent.ACTION_SCREEN_ON);
            try { registerReceiver(rx, f); receivers = true; } catch (Throwable ignored) { }
        }
        lastSig = null;   // 位置 / 时间开关可能变了：整个重搭一次
        removeViews();
        readStatus();
        HostLink.cmd("status");
        redraw();
        return START_STICKY;
    }

    private boolean suppressed() {
        return StatusBarService.suppressedNow();
    }

    private void redraw() {
        android.content.SharedPreferences p = Store.prefs(this, "home");
        if (!p.getBoolean(KEY_ON, false) || p.getBoolean("statusbar", true) || suppressed()) { removeViews(); lastSig = null; return; }
        int pos = MiniLogic.clampPos(p.getInt(KEY_POS, MiniLogic.TOP_RIGHT));
        boolean clock = p.getBoolean(KEY_CLOCK, false);
        Calendar c = Calendar.getInstance();
        String sig = MiniLogic.signature(wifiNow, pctNow, chargingNow, MiniLogic.clockMinute(clock, c.get(Calendar.HOUR_OF_DAY), c.get(Calendar.MINUTE)), pos);
        if (shown && !MiniLogic.changed(lastSig, sig)) return;   // 没变：什么都不做（不 invalidate，不让显示桥刷）
        lastSig = sig;
        if (!shown) addViews(pos);
        if (icon != null) icon.set(wifiNow);
        if (info != null) {
            String t = MiniLogic.battText(pctNow, chargingNow);
            if (clock) {
                String hm = Ui.clock(this);
                t = t.length() == 0 ? hm : hm + "  " + t;
            }
            info.setText(t);
        }
    }

    private int dp(int v) { return Ui.dp(this, v); }

    private void addViews(int pos) {
        wm = (WindowManager) getSystemService(WINDOW_SERVICE);
        boolean right = MiniLogic.right(pos), top = MiniLogic.top(pos);
        int grav = (top ? Gravity.TOP : Gravity.BOTTOM) | (right ? Gravity.RIGHT : Gravity.LEFT);
        int iconW = dp(26), h = dp(21), edge = dp(1);   // 小：不盖住阅读器顶上第一行字太多
        icon = new WifiIcon(this);
        icon.set(wifiNow);
        icon.setOnTouchListener(new View.OnTouchListener() {
            @Override public boolean onTouch(View v, MotionEvent e) {
                if (e.getActionMasked() == MotionEvent.ACTION_UP) toggleWifi();
                return true;
            }
        });
        info = new InfoView(this);
        try {
            WindowManager.LayoutParams ip = lp(iconW, h, grav, edge, edge, false, "VeraMiniWifi");
            wm.addView(icon, ip);
            // 固定宽度（不用 WRAP_CONTENT：窗口大小跟着文字变会让显示桥丢掉这一块）；有时间就宽一点
            boolean withClock = Store.prefs(this, "home").getBoolean(KEY_CLOCK, false);
            WindowManager.LayoutParams tp = lp(dp(withClock ? 96 : 52), h, grav, edge + iconW, edge, true, "VeraMiniInfo");
            wm.addView(info, tp);
            shown = true;
        } catch (Throwable t) {
            Log.w(TAG, "cannot add: " + t);
            removeViews();
        }
    }

    private WindowManager.LayoutParams lp(int w, int h, int grav, int x, int y, boolean passThrough, String title) {
        int flags = WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE | WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN
            | WindowManager.LayoutParams.FLAG_LAYOUT_NO_LIMITS | WindowManager.LayoutParams.FLAG_NOT_TOUCH_MODAL;
        if (passThrough) flags |= WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE;   // 电量文字：触摸全部穿到下面的应用
        WindowManager.LayoutParams p = new WindowManager.LayoutParams(w, h, WindowManager.LayoutParams.TYPE_PHONE, flags, PixelFormat.TRANSLUCENT);
        p.gravity = grav;
        p.x = x; p.y = y;
        p.windowAnimations = 0;
        p.setTitle(title);
        return p;
    }

    private void toggleWifi() {
        int next = wifiNow == MiniLogic.WIFI_OFF ? 1 : 0;
        HostLink.cmd("wifi " + next);   // 和下拉面板同一条宿主命令（只开关 Wi-Fi，不动飞行模式和蓝牙）；宿主执行完会写 status，图标跟着变
        wifiNow = next == 1 ? MiniLogic.WIFI_NOLINK : MiniLogic.WIFI_OFF;
        redraw();
    }

    private void removeViews() {
        if (wm != null) {
            if (icon != null) try { wm.removeViewImmediate(icon); } catch (Throwable ignored) { }
            if (info != null) try { wm.removeViewImmediate(info); } catch (Throwable ignored) { }
        }
        icon = null; info = null; shown = false;
    }

    private void teardown() {
        active = false;
        removeViews();
        if (receivers || clockReceiver) { try { unregisterReceiver(rx); } catch (Throwable ignored) { } receivers = false; clockReceiver = false; }
        CtlWatch.remove(ctl);
        handler.removeCallbacksAndMessages(null);
    }

    @Override public void onDestroy() { teardown(); super.onDestroy(); }

    /** 电量（和时间）小块：白底细黑框 + 黑字，自己画（不抗锯齿：墨水屏上更干净）。文字没变不重画。 */
    private final class InfoView extends View {
        private final Paint bg = new Paint(), line = new Paint(), txt = new Paint();
        private String text = "";
        InfoView(Context c) {
            super(c);
            bg.setColor(Color.WHITE);
            line.setColor(Color.BLACK); line.setStyle(Paint.Style.STROKE); line.setStrokeWidth(Math.max(1, dp(1)));
            txt.setColor(Color.BLACK); txt.setTextSize(dp(11)); txt.setTextAlign(Paint.Align.CENTER);
            txt.setTypeface(android.graphics.Typeface.DEFAULT_BOLD);
            txt.setAntiAlias(false); txt.setSubpixelText(false);
        }
        void setText(String t) { if (t == null) t = ""; if (!t.equals(text)) { text = t; invalidate(); } }
        @Override protected void onDraw(Canvas c) {
            float w = getWidth(), h = getHeight();
            c.drawRect(0, 0, w, h, bg);
            float s = line.getStrokeWidth() / 2f;
            c.drawRect(s, s, w - s, h - s, line);
            Paint.FontMetrics fm = txt.getFontMetrics();
            c.drawText(text, w / 2f, h / 2f - (fm.ascent + fm.descent) / 2f, txt);
        }
    }

    /** Wi-Fi 小图标：连上 = 点 + 三道实线弧；开着没连上 = 点 + 三道虚线弧；关 = 点 + 三道弧上一道斜线。静止，不动画。 */
    private final class WifiIcon extends View {
        private final Paint arc = new Paint(), dot = new Paint(), bg = new Paint(), line = new Paint();
        private int state = MiniLogic.WIFI_NOLINK;
        WifiIcon(Context c) {
            super(c);
            arc.setStyle(Paint.Style.STROKE); arc.setColor(Color.BLACK); arc.setStrokeWidth(Math.max(2, dp(2)));
            dot.setStyle(Paint.Style.FILL); dot.setColor(Color.BLACK);
            bg.setColor(Color.WHITE);
            line.setStyle(Paint.Style.STROKE); line.setColor(Color.BLACK); line.setStrokeWidth(Math.max(1, dp(1)));
        }
        void set(int s) { if (s != state) { state = s; invalidate(); } else if (getWidth() == 0) invalidate(); }
        @Override protected void onDraw(Canvas c) {
            float w = getWidth(), h = getHeight();
            c.drawRect(0, 0, w, h, bg);
            float s = line.getStrokeWidth() / 2f;
            c.drawRect(s, s, w - s, h - s, line);
            float cx = w / 2f, by = h * 0.80f, u = Math.min(w, h) * 0.105f;
            c.drawCircle(cx, by - u * 0.2f, Math.max(1.5f, u * 0.55f), dot);
            if (state == MiniLogic.WIFI_NOLINK) arc.setPathEffect(new android.graphics.DashPathEffect(new float[] { 4, 4 }, 0)); else arc.setPathEffect(null);
            for (int k = 1; k <= 3; k++) {
                float r = u * (0.9f + k * 1.45f);
                c.drawArc(new RectF(cx - r, by - r, cx + r, by + r), 225f, 90f, false, arc);
            }
            if (state == MiniLogic.WIFI_OFF) {
                Paint x = new Paint(); x.setColor(Color.BLACK); x.setStrokeWidth(Math.max(2, dp(2)));
                Paint wx = new Paint(); wx.setColor(Color.WHITE); wx.setStrokeWidth(Math.max(4, dp(4)));
                c.drawLine(w * 0.18f, h * 0.15f, w * 0.82f, h * 0.88f, wx);
                c.drawLine(w * 0.18f, h * 0.15f, w * 0.82f, h * 0.88f, x);
            }
        }
    }
}
