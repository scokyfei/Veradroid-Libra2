#!/usr/bin/env python3
"""Run the Kobo EPD regression checks using the local WeRead benchmark driver."""

import argparse
import importlib.util
import json
import re
import sys
import time
from pathlib import Path


def load_driver(path):
    spec = importlib.util.spec_from_file_location("weread_reproduce", path)
    driver = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = driver
    spec.loader.exec_module(driver)
    return driver


def run(driver):
    class Regression(driver.Bench):
        def burst(self, count, progress):
            before = self.hide_toolbar().page_signature()
            super().burst(count, progress)
            after = self.hide_toolbar().page_signature()
            stable = self.hide_toolbar().page_signature()
            self.event("EPD_BURST_PAGE", changed=bool(before and after and before != after),
                       stable=bool(after and after == stable))

        def jump_chapter(self, *args, **kwargs):
            screen = super().jump_chapter(*args, **kwargs)

            def full():
                self.ensure_weread_foreground()
                return self.send(f"{driver.KFB}/epd.fifo", "FULL")

            self.timed("chapter_full_refresh", full, timeout=5)
            return screen

        def wait_home_activity(self, activity):
            deadline = time.monotonic() + 15
            while time.monotonic() < deadline:
                self.wait_fg(driver.HOME, deadline=deadline)
                _, focus = self.adb("dumpsys window windows | grep mCurrentFocus", seconds=5,
                                    check=False)
                component = rf"{re.escape(driver.HOME)}/(?:{re.escape(driver.HOME)})?\.{activity}"
                if re.search(rf"{component}(?=[\s}}])", focus):
                    return
                time.sleep(0.25)
            raise driver.CoverageError(f"VeraDroid {activity} did not get window focus")

        def workflow(self):
            super().workflow()
            self.wait_fg(driver.HOME)
            self.adb(f"am start -W -n {driver.HOME}/.HostSettingsActivity")
            self.wait_home_activity("HostSettingsActivity")

            def back():
                command = (
                    f'{driver.FG_READ}; test "$fg" = {driver.HOME} && '
                    f'test ! -e {driver.KFB}/ctl/sleep && '
                    f'rm -f {driver.KFB}/ctl/act.back && '
                    f'at=$({driver.MON} --now-ms) && '
                    f': > {driver.KFB}/ctl/act.back && printf "%s\\n" "$at"'
                )
                return int(self.ssh.run(command)[1])

            self.timed("home_back_response", back, timeout=5)
            self.wait_home_activity("HomeActivity")
            self.event("EPD_HOME_BACK_VERIFIED", awake_home=self.fg() == (driver.HOME, False))

    driver.Bench = Regression
    driver.TAP_NEXT = driver.TAP_MARGIN_NEXT
    driver.modes = lambda count: ["page_tap"] * (count - 3) + ["page_burst"] * 3
    return driver.main()


def records(directory, name):
    return [json.loads(line) for line in (directory / f"{name}.jsonl").read_text().splitlines()]


def verify(directory):
    ops = records(directory, "ops")
    events = records(directory, "events")
    epd = (directory / "epd_slice.log").read_text(errors="replace")

    def of_type(name):
        return [op for op in ops if op["op_type"] == name]

    def panel(op):
        return (op["status"] == "ok" and op["completion"] == "panel"
                and op["submit_errors"] == op["panel_wait_errors"] == 0)

    full_submissions = [int(stamp) for stamp in re.findall(
        r"^\[(\d+)\] epd: 1264x1680\+0\+0 .*full=1 flash=1 .* -> 0 \(", epd, re.M)]

    def full(op):
        return panel(op) and any(op["t0_mono_ms"] <= stamp <= op["last_done_ms"]
                                 for stamp in full_submissions)

    def all_ops(name, minimum, check):
        selected = of_type(name)
        return len(selected) >= minimum and all(map(check, selected))

    def flagged(name, operation, *fields):
        selected = [event for event in events if event["event"] == name]
        return len(selected) == len(of_type(operation)) and bool(selected) and all(
            all(event[field] for field in fields) for event in selected)

    checks = {
        "paced turns": all_ops("page_tap", 3, panel),
        "chapter switch and full refresh": all_ops("chapter_jump", 1, panel)
        and all_ops("chapter_full_refresh", 1, full),
        "burst final frame": all_ops("page_burst_sequence", 1, lambda op: panel(op)
                                    and op["turns_issued"] >= 3 and op["final_turn_submit_observed"])
        and flagged("EPD_BURST_PAGE", "page_burst_sequence", "changed", "stable"),
        "desktop refresh and Back": all_ops("final_exit_home", 1, panel)
        and all_ops("home_back_response", 1, panel)
        and flagged("EPD_HOME_BACK_VERIFIED", "home_back_response", "awake_home"),
        "run completed": any(event.get("outcome") == "complete" for event in events
                             if event["event"] == "RUN_OUTCOME"),
    }
    for label, passed in checks.items():
        print(f'{"PASS" if passed else "FAIL"}  {label}')
    return 0 if all(checks.values()) else 1


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--driver", type=Path)
    parser.add_argument("--monitor", type=Path)
    parser.add_argument("--book")
    parser.add_argument("--chapter", action="append")
    parser.add_argument("directory", type=Path)
    args = parser.parse_args()
    directory = args.directory.resolve()
    driver_status = 0
    if args.driver:
        if not args.monitor or not args.book or not args.chapter or len(args.chapter) != 2:
            parser.error("live runs require --monitor, --book, and two --chapter options")
        sys.argv = [str(args.driver), "--books", "1", "--chapters", "2", "--pages", "6",
                    "--no-cycles", "--vera-launch", "--resume-session", "--reader-flow-only",
                    "--kobo-mon-bin", str(args.monitor.resolve()), "--out-dir", str(directory),
                    "--book-title", args.book]
        for chapter in args.chapter:
            sys.argv.extend(("--chapter-title", chapter))
        driver_status = run(load_driver(args.driver.resolve()))
        if not (directory / "epd_slice.log").is_file():
            return driver_status or 1
    result = verify(directory)
    return driver_status or result


if __name__ == "__main__":
    raise SystemExit(main())
