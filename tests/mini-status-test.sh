#!/bin/sh
# 角落 Wi-Fi / 电量小图标（MiniStatusService，默认关）：MiniLogic 的 JVM 测试 + 保持墨水屏安静 / 设置接线的静态检查。
cd "$(dirname "$0")/.." || exit 2
S=android/packages/VeraHome/src/com/veradroid/home
fail=0
if command -v javac >/dev/null 2>&1 && javac -version >/dev/null 2>&1 && java -version >/dev/null 2>&1; then
    T=${TMPDIR:-/tmp}/vd-mini.$$; mkdir -p $T/com/veradroid/home $T/out
    cp $S/MiniLogic.java $T/com/veradroid/home/
    cat > $T/com/veradroid/home/MiniTest.java <<'JEOF'
package com.veradroid.home;
public class MiniTest {
    static int fails;
    static void eq(String n, Object a, Object b) { if (!a.equals(b)) { System.out.println("FAIL " + n + ": " + a + " != " + b); fails++; } }
    public static void main(String[] x) {
        eq("97", MiniLogic.battStep(97), 95); eq("95", MiniLogic.battStep(95), 95); eq("94", MiniLogic.battStep(94), 90);
        eq("100", MiniLogic.battStep(100), 100); eq("4", MiniLogic.battStep(4), 0); eq("0", MiniLogic.battStep(0), 0); eq("unknown", MiniLogic.battStep(-1), -1); eq("over", MiniLogic.battStep(180), 100);
        eq("wifi off", MiniLogic.wifiState("0", "10.0.0.5"), MiniLogic.WIFI_OFF);
        eq("wifi on no ip", MiniLogic.wifiState("1", ""), MiniLogic.WIFI_NOLINK); eq("wifi null ip", MiniLogic.wifiState("1", null), MiniLogic.WIFI_NOLINK);
        eq("wifi on ip", MiniLogic.wifiState("1", "203.0.113.9"), MiniLogic.WIFI_LINK); eq("wifi missing key", MiniLogic.wifiState(null, "203.0.113.9"), MiniLogic.WIFI_LINK);
        // 1% 电量变化不重画；跨 5% 档、Wi-Fi 三态、充电、分钟才重画
        String a = MiniLogic.signature(2, 96, false, -1, 0);
        eq("1% no redraw", MiniLogic.changed(a, MiniLogic.signature(2, 95, false, -1, 0)), false);
        eq("97 -> 94 redraw", MiniLogic.changed(MiniLogic.signature(2, 97, false, -1, 0), MiniLogic.signature(2, 94, false, -1, 0)), true);
        eq("wifi redraw", MiniLogic.changed(a, MiniLogic.signature(0, 96, false, -1, 0)), true);
        eq("charging redraw", MiniLogic.changed(a, MiniLogic.signature(2, 96, true, -1, 0)), true);
        eq("clock off: minute ignored", MiniLogic.clockMinute(false, 10, 31), -1);
        eq("clock minute redraw", MiniLogic.changed(MiniLogic.signature(2, 96, false, 631, 0), MiniLogic.signature(2, 96, false, 632, 0)), true);
        eq("first draw", MiniLogic.changed(null, a), true);
        eq("pos clamp", MiniLogic.clampPos(9), MiniLogic.TOP_RIGHT); eq("pos clamp neg", MiniLogic.clampPos(-2), MiniLogic.TOP_RIGHT);
        eq("TR right", MiniLogic.right(0), true); eq("TL left", MiniLogic.right(1), false); eq("BR bottom", MiniLogic.top(2), false); eq("BL bottom left", MiniLogic.right(3) || MiniLogic.top(3), false);
        eq("text", MiniLogic.battText(77, false), "75%"); eq("text charging", MiniLogic.battText(77, true), "75%+"); eq("text unknown", MiniLogic.battText(-1, false), "");
        eq("labels", MiniLogic.POS_LABELS.length, 4);
        if (fails == 0) System.out.println("mini logic: ok");
        System.exit(fails == 0 ? 0 : 1);
    }
}
JEOF
    javac -d $T/out $T/com/veradroid/home/MiniLogic.java $T/com/veradroid/home/MiniTest.java || { rm -rf $T; exit 1; }
    java -cp $T/out com.veradroid.home.MiniTest || fail=1
    rm -rf $T
else echo "mini-status: no working JDK here, JVM part skipped (run it where a full JDK is installed)"; fi
need()   { grep -qE "$2" "$1" || { echo "FAIL $(basename "$1"): $3"; fail=1; }; }
forbid() { grep -qE "$2" "$1" && { echo "FAIL $(basename "$1"): $3"; fail=1; } || true; }
# 默认关，设置项存在（方块风格在 BlocksSettings、经典风格在 HomeActivity）
need   $S/MiniStatusService.java 'getBoolean\(KEY_ON, false\)' 'must default to off'
need   $S/HomeActivity.java 'MiniStatusService\.KEY_ON, false\)' 'classic settings row (default off)'
need   $S/HomeActivity.java 'MiniStatusService\.KEY_POS' 'classic position setting'
need   $S/HomeActivity.java 'MiniStatusService\.sync\(this, true\)' 'not started / stopped at home start'
need   $S/BlocksSettings.java 'MiniStatusService\.KEY_ON' 'blocks settings: on/off'
need   $S/BlocksSettings.java 'MiniStatusService\.KEY_POS' 'blocks settings: position'
need   $S/BlocksSettings.java 'MiniStatusService\.KEY_CLOCK' 'blocks settings: clock'
need   $S/BlocksSettings.java 'addMiniStatus\(c\)' 'blocks appearance page does not add the mini controls'
need   android/packages/VeraHome/AndroidManifest.xml 'name="\.MiniStatusService"' 'service not in the manifest'
# 墨水屏安静：不轮询、不动画、不自己起定时器
forbid $S/MiniStatusService.java 'postDelayed|Timer\b|scheduleAtFixedRate|AlarmManager|ValueAnimator|ObjectAnimator|startAnimation|Thread\.sleep' 'the strip must not poll or animate'
need   $S/MiniStatusService.java 'MiniLogic\.changed\(lastSig, sig\)' 'redraw must be skipped when the signature did not change'
need   $S/MiniStatusService.java 'ACTION_BATTERY_CHANGED' 'battery by broadcast'
need   $S/MiniStatusService.java 'CtlWatch\.add\(ctl\)' 'Wi-Fi state by the host status file (inotify)'
need   $S/MiniStatusService.java 'ACTION_TIME_TICK' 'minute broadcast (only registered when the clock is on)'
awk '/boolean wantClock/{f=1} f&&/ACTION_TIME_TICK/{ok=1} END{exit !ok}' $S/MiniStatusService.java || { echo "FAIL MiniStatusService: ACTION_TIME_TICK must sit behind wantClock"; fail=1; }
# 触摸：只有 Wi-Fi 图标接触摸，电量文字整块穿透
need   $S/MiniStatusService.java 'FLAG_NOT_TOUCHABLE' 'info window must not steal touches'
need   $S/MiniStatusService.java 'boolean passThrough' 'pass-through flag'
need   $S/MiniStatusService.java 'tp = lp\(dp\(withClock \? 96 : 52\), h, grav, edge \+ iconW, edge, true' 'text window is the fixed-size pass-through one'
need   $S/MiniStatusService.java 'HostLink\.cmd\("wifi " \+ next\)' 'toggle uses the same host command as the pull-down panel'
# 自己的页面 / 锁屏盖住时不画；完整状态栏开着时也不画
need   $S/MiniStatusService.java 'StatusBarService\.suppressedNow\(\)' 'shares the status bar suppression'
need   $S/MiniStatusService.java 'getBoolean\("statusbar", true\)' 'must not draw next to the full status bar'
need   $S/StatusBarService.java 'MiniStatusService\.sync\(c\)' 'refresh() does not sync the strip'
need   $S/StatusBarService.java 'setSuppressed\(String owner, boolean' 'per-owner suppression API missing'
need   $S/StatusBarService.java 'setSuppressed\(boolean' 'backward-compatible setSuppressed(boolean) missing'
need   $S/StatusBarService.java 'policy_control' 'immersive policy sync missing'
need   $S/StatusBarService.java 'TYPE_STATUS_BAR' 'invisible status-bar reserve window missing'
need   $S/HostService.java 'MiniStatusService\.onForeground' 'foreground change does not ask for the Wi-Fi state'
[ $fail = 0 ] && echo "mini-status: ok"
exit $fail
