// SPDX-License-Identifier: GPL-3.0-or-later
/*
 * vdwdhold — single-thread ptrace hold for Android system_server's watchdog
 * thread on kernels compiled without CONFIG_CGROUPS (e.g. Kobo Libra 2 4.1.15).
 *
 * When Android is frozen via SIGSTOP during a >60s charging screensaver,
 * CLOCK_MONOTONIC keeps advancing. Upon SIGCONT, system_server's watchdog
 * thread can fire "WATCHDOG KILLING SYSTEM PROCESS" before ActivityManager /
 * WindowManager drain their queued monitor runnables.
 *
 * Usage: vdwdhold <watchdog_tid> [hold_secs=4] [pidfile]
 *
 * Mechanism:
 *   1. Verifies /proc/<tid>/comm == "watchdog" so unrelated threads are never traced.
 *   2. Forks a short-lived daemon that calls PTRACE_SEIZE + PTRACE_INTERRUPT on <tid>,
 *      notifies the parent over a pipe once seized, and sleeps <hold_secs> (default 4s).
 *   3. Parent writes daemon PID (if pidfile given) and exits 0 only after the thread is
 *      safely seized, so caller can immediately send SIGCONT to system_server while only
 *      the watchdog thread remains paused in PTRACE_EVENT_STOP.
 *   4. After <hold_secs> (or immediately on SIGTERM), daemon detaches cleanly and exits.
 */
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ptrace.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

#ifndef PTRACE_SEIZE
#define PTRACE_SEIZE 0x4206
#endif
#ifndef PTRACE_INTERRUPT
#define PTRACE_INTERRUPT 0x4207
#endif

static volatile sig_atomic_t g_stop = 0;
static void on_term(int sig) { (void)sig; g_stop = 1; }

static int is_watchdog_tid(pid_t tid)
{
    char path[64], buf[32];
    snprintf(path, sizeof(path), "/proc/%d/comm", (int)tid);
    int fd = open(path, O_RDONLY);
    if (fd < 0) return 0;
    ssize_t n = read(fd, buf, sizeof(buf) - 1);
    close(fd);
    if (n <= 0) return 0;
    buf[n] = 0;
    buf[strcspn(buf, "\r\n")] = 0;
    return strcmp(buf, "watchdog") == 0;
}

static void detach_clean(pid_t tid)
{
    int st = 0;
    /* Drain any queued ptrace stop so PTRACE_DETACH succeeds immediately. */
    (void)waitpid(tid, &st, __WALL | WNOHANG);
    if (ptrace(PTRACE_DETACH, tid, 0, 0) < 0 && errno == ESRCH) {
        (void)ptrace(PTRACE_INTERRUPT, tid, 0, 0);
        for (int i = 0; i < 10; i++) {
            if (waitpid(tid, &st, __WALL | WNOHANG) > 0) break;
            struct timespec ts = { 0, 10000000L };
            nanosleep(&ts, NULL);
        }
        (void)ptrace(PTRACE_DETACH, tid, 0, 0);
    }
}

int main(int argc, char **argv)
{
    if (argc < 2) return 2;
    pid_t tid = (pid_t)atoi(argv[1]);
    int secs = argc >= 3 ? atoi(argv[2]) : 4;
    const char *pidfile = argc >= 4 ? argv[3] : NULL;
    if (tid <= 1) return 2;
    if (secs < 1) secs = 1;
    if (secs > 15) secs = 15;
    if (!is_watchdog_tid(tid)) return 1;

    int pfd[2];
    if (pipe(pfd) < 0) return 1;

    pid_t p = fork();
    if (p < 0) return 1;
    if (p > 0) {
        close(pfd[1]);
        char ok = 0;
        ssize_t r = read(pfd[0], &ok, 1);
        close(pfd[0]);
        if (r == 1 && ok == '1') {
            if (pidfile && pidfile[0]) {
                int fd = open(pidfile, O_WRONLY | O_CREAT | O_TRUNC, 0644);
                if (fd >= 0) {
                    char pb[24];
                    int n = snprintf(pb, sizeof(pb), "%d\n", (int)p);
                    if (n > 0) (void)write(fd, pb, (size_t)n);
                    close(fd);
                }
            }
            return 0;
        }
        (void)waitpid(p, NULL, WNOHANG);
        return 1;
    }

    /* Child daemon: owns the ptrace attachment for `secs` seconds. */
    close(pfd[0]);
    setsid();
    int devnull = open("/dev/null", O_RDWR);
    if (devnull >= 0) {
        dup2(devnull, 0);
        dup2(devnull, 1);
        dup2(devnull, 2);
        if (devnull > 2) close(devnull);
    }

    struct sigaction sa;
    memset(&sa, 0, sizeof(sa));
    sa.sa_handler = on_term;
    sigaction(SIGTERM, &sa, NULL);
    sigaction(SIGINT, &sa, NULL);

    if (ptrace(PTRACE_SEIZE, tid, 0, 0) < 0 || ptrace(PTRACE_INTERRUPT, tid, 0, 0) < 0) {
        char no = '0';
        (void)write(pfd[1], &no, 1);
        close(pfd[1]);
        _exit(1);
    }

    char yes = '1';
    (void)write(pfd[1], &yes, 1);
    close(pfd[1]);

    struct timespec start, now;
    clock_gettime(CLOCK_MONOTONIC, &start);
    long long end_ms = (long long)start.tv_sec * 1000LL + start.tv_nsec / 1000000LL + (long long)secs * 1000LL;
    while (!g_stop) {
        /* Reap any PTRACE_EVENT_STOP transitions without forwarding stopping signals. */
        int st = 0;
        pid_t w = waitpid(tid, &st, __WALL | WNOHANG);
        if (w < 0 && errno == ECHILD) break;
        if (w > 0 && (WIFEXITED(st) || WIFSIGNALED(st))) break;

        clock_gettime(CLOCK_MONOTONIC, &now);
        long long now_ms = (long long)now.tv_sec * 1000LL + now.tv_nsec / 1000000LL;
        if (now_ms >= end_ms) break;
        long long left = end_ms - now_ms;
        struct timespec slp = { 0, (left > 100 ? 100 : left) * 1000000L };
        nanosleep(&slp, NULL);
    }

    detach_clean(tid);
    if (pidfile && pidfile[0]) unlink(pidfile);
    _exit(0);
}
