// SPDX-License-Identifier: GPL-3.0-or-later
/* Wait for fresh wpa_supplicant scan results on the Kobo host. */
#define _POSIX_C_SOURCE 200809L
#define _DARWIN_C_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <stddef.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <time.h>
#include <unistd.h>

static long long monotonic_ms(void)
{
    struct timespec now;
    if (clock_gettime(CLOCK_MONOTONIC, &now) < 0)
        return -1;
    return (long long)now.tv_sec * 1000 + now.tv_nsec / 1000000;
}

static int receive(int fd, char *message, size_t size, long long deadline)
{
    struct pollfd ready = { .fd = fd, .events = POLLIN };

    for (;;) {
        long long left = deadline - monotonic_ms();
        if (left <= 0)
            return -1;
        int result = poll(&ready, 1, (int)left);
        if (result < 0 && errno == EINTR)
            continue;
        if (result <= 0 || !(ready.revents & POLLIN))
            return -1;

        ssize_t bytes = recv(fd, message, size - 1, 0);
        if (bytes < 0 && errno == EINTR)
            continue;
        if (bytes <= 0)
            return -1;
        while (bytes > 0 && (message[bytes - 1] == '\n' || message[bytes - 1] == '\r' ||
                             message[bytes - 1] == ' '))
            --bytes;
        message[bytes] = '\0';
        return 0;
    }
}

struct scan_state {
    char event[64];
    int completed;
};

static int scan_event(const char *message, struct scan_state *state)
{
    const char *payload = message[0] == '<' ? strchr(message, '>') : NULL;
    if (!payload)
        return 0;
    ++payload;
    if (state && state->event[0]) {
        size_t length = strlen(state->event);
        if (!strncmp(payload, state->event, length) &&
                (payload[length] == '\0' || payload[length] == ' '))
            state->completed = 1;
    }
    return 1;
}

static int command(int fd, const char *request, char *reply, size_t size,
                   long long deadline, struct scan_state *state)
{
    size_t length = strlen(request);
    if (send(fd, request, length, 0) != (ssize_t)length)
        return -1;
    for (;;) {
        if (receive(fd, reply, size, deadline))
            return -1;
        if (!scan_event(reply, state))
            return 0;
    }
}

static long bss_age(const char *message)
{
    const char *p = strstr(message, "\nage=");
    if (!p)
        return -1;
    char *end;
    long age = strtol(p + 5, &end, 10);
    return end != p + 5 && (*end == '\n' || *end == '\0') && age >= 0 ? age : -1;
}

/* 0 = fresh results, 1 = accepted but timed out, 2 = legacy scan needed. */
static int scan(int fd)
{
    char message[4096];
    long long start = monotonic_ms();
    if (start < 0)
        return 2;
    long long deadline = start + 2500;

    if (command(fd, "ATTACH", message, sizeof(message), start + 300, NULL) ||
            strcmp(message, "OK"))
        return 2;

    long age = -1;
    if (!command(fd, "BSS FIRST", message, sizeof(message), start + 500, NULL))
        age = bss_age(message);

    int result = 2;
    if (!command(fd, "SCAN TYPE=ONLY use_id=1", message, sizeof(message), start + 750, NULL)) {
        char *end;
        long id = strtol(message, &end, 10);
        int has_id = end != message && *end == '\0' && id >= 0;
        if (has_id || !strcmp(message, "OK") || !strcmp(message, "FAIL-BUSY")) {
            struct scan_state state = { 0 };
            if (has_id)
                snprintf(state.event, sizeof(state.event), "CTRL-EVENT-SCAN-RESULTS id=%ld", id);
            else
                strcpy(state.event, "CTRL-EVENT-SCAN-RESULTS");

            result = 1;
            while (monotonic_ms() < deadline) {
                long long next_poll = monotonic_ms() + 160;
                if (next_poll > deadline)
                    next_poll = deadline;
                if (command(fd, "BSS FIRST", message, sizeof(message), next_poll, &state))
                    break;
                long current_age = bss_age(message);
                /* Some Kobo firmware updates its BSS cache without delivering
                 * a scan event. Age is in whole seconds; require a reset. */
                if (current_age == 0 && age != 0)
                    state.completed = 1;
                age = current_age;
                while (!state.completed && !receive(fd, message, sizeof(message), next_poll))
                    scan_event(message, &state);
                if (state.completed) {
                    result = 0;
                    break;
                }
            }
        }
    }
    (void)send(fd, "DETACH", sizeof("DETACH") - 1, 0);
    return result;
}

int main(int argc, char **argv)
{
    struct sockaddr_un server = { .sun_family = AF_UNIX };
    if (argc != 2 || strlen(argv[1]) >= sizeof(server.sun_path))
        return 2;
    strcpy(server.sun_path, argv[1]);

    int fd = socket(AF_UNIX, SOCK_DGRAM, 0);
    if (fd < 0)
        return 2;
    if (fcntl(fd, F_SETFL, O_NONBLOCK) < 0) {
        close(fd);
        return 2;
    }

    char directory[] = "/tmp/vdwifiscan.XXXXXX";
    if (!mkdtemp(directory)) {
        close(fd);
        return 2;
    }
    struct sockaddr_un local = { .sun_family = AF_UNIX };
    snprintf(local.sun_path, sizeof(local.sun_path), "%s/ctrl", directory);
    int result = 2;
    if (!bind(fd, (struct sockaddr *)&local,
              offsetof(struct sockaddr_un, sun_path) + strlen(local.sun_path) + 1) &&
            !connect(fd, (struct sockaddr *)&server,
                     offsetof(struct sockaddr_un, sun_path) + strlen(server.sun_path) + 1))
        result = scan(fd);
    close(fd);
    unlink(local.sun_path);
    rmdir(directory);
    return result;
}
