// SPDX-License-Identifier: GPL-3.0-or-later
package com.veradroid.home;

import java.io.BufferedReader;
import java.io.IOException;
import java.io.Reader;
import java.util.HashMap;
import java.util.Map;

/** Whole-device gauge readings and matched comparisons for Kobo Libra 2. */
final class BatteryBreakdown {
    private static final int MIN_COMPARISON_SECONDS = 600;

    static final class Usage {
        long seconds;
        double mah;
        long powerSeconds;
        double mwh;

        void add(long seconds, double mah, double volts) {
            this.seconds += seconds;
            this.mah += mah;
            if (volts > 0) {
                powerSeconds += seconds;
                mwh += mah * volts;
            }
        }

        double rate() { return mah * 3600 / seconds; }
        double milliwatts() { return powerSeconds == 0 ? Double.NaN : mwh * 3600 / powerSeconds; }
    }

    static final class Component {
        final Usage enabledUsage = new Usage();
        private final Map<String, Usage> off = new HashMap<>();
        private final Map<String, Usage> on = new HashMap<>();

        void record(String key, boolean enabled, long seconds, double mah, double volts) {
            if (enabled) enabledUsage.add(seconds, mah, volts);
            if (key != null) add(enabled ? on : off, key, seconds, mah, volts);
        }

        Usage estimate() { return compare(on, off); }

        Usage displayUsage() {
            Usage extra = estimate();
            if (extra.seconds == 0 || (extra.powerSeconds == 0 && enabledUsage.powerSeconds > 0)) return enabledUsage;
            return extra;
        }
    }

    final Usage total = new Usage();
    final Map<String, Usage> apps = new HashMap<>();
    final Component light = new Component();
    final Component wifi = new Component();
    final Component bluetooth = new Component();
    static BatteryBreakdown read(Reader source, long since, long now) throws IOException {
        BatteryBreakdown stats = new BatteryBreakdown();
        BufferedReader reader = new BufferedReader(source);
        String line;
        while ((line = reader.readLine()) != null) {
            String[] row = line.split(" ", -1);
            if (row.length != 8 && row.length != 9) continue;
            try {
                long end = Long.parseLong(row[0]);
                long seconds = Integer.parseInt(row[1]);
                int drain = Integer.parseInt(row[2]);
                if (end <= since || end > now || seconds < 20 || seconds > 75 ||
                        drain < -2 || drain > seconds / 3 + 2) continue;
                long covered = Math.min(seconds, end - since);
                int microvolts = row.length == 9 ? number(row[8], 5000000) : -1;
                double volts = microvolts >= 2500000 ? microvolts / 1000000.0 : 0;
                stats.record(row, covered, (double) drain * covered / seconds, volts);
            } catch (NumberFormatException ignored) {
                // The retained file can start halfway through a trimmed line.
            }
        }
        return stats;
    }

    private void record(String[] row, long seconds, double mah, double volts) {
        String pkg = row[7];
        int brightness = number(row[3], 100);
        int warmth = number(row[4], 10);
        int wi = number(row[5], 1);
        int bt = number(row[6], 1);
        total.add(seconds, mah, volts);
        boolean knownApp = !"-".equals(pkg) && !pkg.isEmpty();
        if (knownApp) add(apps, pkg, seconds, mah, volts);

        // Match the other settings and the foreground app before comparing on/off.
        // Brightness and color bands keep minor changes from splitting every group.
        String front = brightness == 0 ? "0" : ((brightness - 1) / 20 + 1) + ":" + (warmth / 4);
        boolean knownFront = brightness == 0 || (brightness > 0 && warmth >= 0);
        if (brightness >= 0) {
            String key = knownApp && wi >= 0 && bt >= 0 && knownFront ? pkg + "/" + wi + "/" + bt : null;
            light.record(key, brightness > 0, seconds, mah, volts);
        }
        if (wi >= 0) {
            String key = knownApp && knownFront && bt >= 0 ? pkg + "/" + front + "/" + bt : null;
            wifi.record(key, wi == 1, seconds, mah, volts);
        }
        if (bt >= 0) {
            String key = knownApp && knownFront && wi >= 0 ? pkg + "/" + front + "/" + wi : null;
            bluetooth.record(key, bt == 1, seconds, mah, volts);
        }
    }

    private static int number(String value, int max) {
        if ("-".equals(value)) return -1;
        int n = Integer.parseInt(value);
        return n >= 0 && n <= max ? n : -1;
    }

    private static void add(Map<String, Usage> map, String key, long seconds, double mah, double volts) {
        Usage usage = map.get(key);
        if (usage == null) {
            usage = new Usage();
            map.put(key, usage);
        }
        usage.add(seconds, mah, volts);
    }

    private static Usage compare(Map<String, Usage> active, Map<String, Usage> baseline) {
        Usage estimate = new Usage();
        for (Map.Entry<String, Usage> entry : active.entrySet()) {
            Usage on = entry.getValue();
            Usage off = baseline.get(entry.getKey());
            if (off == null || on.seconds < MIN_COMPARISON_SECONDS || off.seconds < MIN_COMPARISON_SECONDS) continue;
            estimate.seconds += on.seconds;
            estimate.mah += (on.rate() - off.rate()) * on.seconds / 3600;
            if (on.powerSeconds >= MIN_COMPARISON_SECONDS && off.powerSeconds >= MIN_COMPARISON_SECONDS) {
                estimate.powerSeconds += on.powerSeconds;
                estimate.mwh += (on.milliwatts() - off.milliwatts()) * on.powerSeconds / 3600;
            }
        }
        return estimate;
    }
}
