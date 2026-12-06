#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Host C behavioral tests for tools/kobo/audio_kobo.c (Kobo Libra 2 primary
# Audio HAL). The real HAL source is #included directly with
# -DKOBO_AUDIO_HOST_TEST so the Bionic-only ARM32 ABI block is skipped; every
# other function (HAL module entry, out_write, standby, volume/mute/bounds) is
# the exact production code. FIFO and active-flag paths are redirected into the
# module's temp dir through -DAUDIO_FIFO_PATH / -DAUDIO_ACTIVE_PATH.
#
# Run standalone:  sh tests/kobo/audio-kobo-test.sh
# Via the suite:   KOBO_TEST_ONLY=audio sh tests/kobo-libra2-test.sh
set -eu

TOP=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
T=$(mktemp -d "${TMPDIR:-/tmp}/vd-kobo-audio.XXXXXX")
trap 'rm -rf "$T"' EXIT
. "$TOP/tests/kobo/lib.sh"

CC_BIN=${CC:-cc}
if ! command -v "$CC_BIN" >/dev/null 2>&1; then
    skip "audio-kobo: host C compiler not available"
    kobo_summary audio
    exit $?
fi

INC=$T/audio-inc
RUN=$T/audio-run
mkdir -p "$INC/hardware" "$INC/system" "$RUN"

# --- minimal AOSP 7.1 audio HAL headers (host-only; production uses AOSP's) --
cat > "$INC/hardware/hardware.h" <<'HDREOF'
#ifndef KOBO_HOST_STUB_HARDWARE_H
#define KOBO_HOST_STUB_HARDWARE_H
#include <stdint.h>
#include <stddef.h>

#define HARDWARE_DEVICE_TAG       0x00000700u
#define HARDWARE_MODULE_TAG       0x00000800u
#define HARDWARE_HAL_API_VERSION  0x0100u

struct hw_module_t;
struct hw_device_t;

typedef struct hw_device_t {
    uint32_t tag;
    uint32_t version;
    struct hw_module_t *module;
    uint32_t reserved[12];
    int (*close)(struct hw_device_t *device);
} hw_device_t;

typedef struct hw_module_methods_t {
    int (*open)(const struct hw_module_t *module, const char *id,
                struct hw_device_t **device);
} hw_module_methods_t;

typedef struct hw_module_t {
    uint32_t tag;
    uint16_t module_api_version;
    uint16_t hal_api_version;
    const char *id;
    const char *name;
    const char *author;
    struct hw_module_methods_t *methods;
    void *dso;
    uint32_t reserved[25];
} hw_module_t;
#endif
HDREOF

cat > "$INC/system/audio.h" <<'HDREOF'
#ifndef KOBO_HOST_STUB_SYSTEM_AUDIO_H
#define KOBO_HOST_STUB_SYSTEM_AUDIO_H
#include <stdint.h>
#include <stddef.h>

typedef uint32_t audio_channel_mask_t;
typedef uint32_t audio_format_t;
typedef uint32_t audio_devices_t;
typedef int      audio_mode_t;
typedef uint32_t audio_io_handle_t;
typedef uint32_t audio_output_flags_t;
typedef uint32_t audio_input_flags_t;
typedef int      audio_source_t;
typedef struct effect_handle_s *effect_handle_t;

#define AUDIO_CHANNEL_OUT_STEREO  0x0000000Cu
#define AUDIO_FORMAT_PCM_16_BIT   0x00000001u
#define AUDIO_DEVICE_OUT_SPEAKER  0x00000002u
#define AUDIO_MODE_NORMAL         0

struct audio_config {
    uint32_t sample_rate;
    audio_channel_mask_t channel_mask;
    audio_format_t format;
    uint32_t reserved[8];
};
#endif
HDREOF

cat > "$INC/hardware/audio.h" <<'HDREOF'
#ifndef KOBO_HOST_STUB_HARDWARE_AUDIO_H
#define KOBO_HOST_STUB_HARDWARE_AUDIO_H
#include <stdint.h>
#include <stddef.h>
#include <stdbool.h>
#include <sys/types.h>
#include <time.h>
#include <hardware/hardware.h>
#include <system/audio.h>

#define AUDIO_HARDWARE_INTERFACE       "audio_hw_if"
#define AUDIO_HARDWARE_MODULE_ID       "audio"
#define AUDIO_MODULE_API_VERSION_0_1   0x0001u
#define AUDIO_DEVICE_API_VERSION_2_0   0x0200u

struct audio_stream {
    uint32_t (*get_sample_rate)(const struct audio_stream *stream);
    int (*set_sample_rate)(struct audio_stream *stream, uint32_t rate);
    size_t (*get_buffer_size)(const struct audio_stream *stream);
    audio_channel_mask_t (*get_channels)(const struct audio_stream *stream);
    audio_format_t (*get_format)(const struct audio_stream *stream);
    int (*set_format)(struct audio_stream *stream, audio_format_t format);
    int (*standby)(struct audio_stream *stream);
    int (*dump)(const struct audio_stream *stream, int fd);
    audio_devices_t (*get_device)(const struct audio_stream *stream);
    int (*set_device)(struct audio_stream *stream, audio_devices_t device);
    int (*set_parameters)(struct audio_stream *stream, const char *kv_pairs);
    char *(*get_parameters)(const struct audio_stream *stream, const char *keys);
    int (*add_audio_effect)(const struct audio_stream *stream, effect_handle_t effect);
    int (*remove_audio_effect)(const struct audio_stream *stream, effect_handle_t effect);
};

struct audio_stream_out {
    struct audio_stream common;
    uint32_t (*get_latency)(const struct audio_stream_out *stream);
    int (*set_volume)(struct audio_stream_out *stream, float left, float right);
    ssize_t (*write)(struct audio_stream_out *stream, const void *buffer, size_t bytes);
    int (*get_render_position)(const struct audio_stream_out *stream, uint32_t *dsp_frames);
    int (*get_next_write_timestamp)(const struct audio_stream_out *stream, int64_t *timestamp);
    int (*get_presentation_position)(const struct audio_stream_out *stream,
                                     uint64_t *frames, struct timespec *timestamp);
};

struct audio_stream_in {
    int unused;
};

struct audio_hw_device {
    struct hw_device_t common;
    uint32_t (*get_supported_devices)(const struct audio_hw_device *dev);
    int (*init_check)(const struct audio_hw_device *dev);
    int (*set_voice_volume)(struct audio_hw_device *dev, float volume);
    int (*set_master_volume)(struct audio_hw_device *dev, float volume);
    int (*get_master_volume)(struct audio_hw_device *dev, float *volume);
    int (*set_mode)(struct audio_hw_device *dev, audio_mode_t mode);
    int (*set_mic_mute)(struct audio_hw_device *dev, bool state);
    int (*get_mic_mute)(const struct audio_hw_device *dev, bool *state);
    int (*set_parameters)(struct audio_hw_device *dev, const char *kv_pairs);
    char *(*get_parameters)(const struct audio_hw_device *dev, const char *keys);
    size_t (*get_input_buffer_size)(const struct audio_hw_device *dev,
                                    const struct audio_config *config);
    int (*open_output_stream)(struct audio_hw_device *dev,
                              audio_io_handle_t handle,
                              audio_devices_t devices,
                              audio_output_flags_t flags,
                              struct audio_config *config,
                              struct audio_stream_out **stream_out,
                              const char *address);
    void (*close_output_stream)(struct audio_hw_device *dev,
                                struct audio_stream_out *stream);
    int (*open_input_stream)(struct audio_hw_device *dev,
                             audio_io_handle_t handle,
                             audio_devices_t devices,
                             struct audio_config *config,
                             struct audio_stream_in **stream_in,
                             audio_input_flags_t flags,
                             const char *address,
                             audio_source_t source);
    void (*close_input_stream)(struct audio_hw_device *dev,
                               struct audio_stream_in *in);
    int (*dump)(const struct audio_hw_device *dev, int fd);
};

struct audio_module {
    struct hw_module_t common;
};
#endif
HDREOF

# --- host test harness: includes the real HAL source ------------------------
cat > "$T/audio_host_test.c" <<'CEOF'
#define _POSIX_C_SOURCE 200809L
#define _DEFAULT_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <time.h>
#include <unistd.h>

#include "audio_kobo.c"

static int fails;

#define CHECK(cond, msg) do { \
    if (!(cond)) { \
        fprintf(stderr, "audio host: FAIL: %s (%s:%d)\n", (msg), __FILE__, __LINE__); \
        fails++; \
    } \
} while (0)

static void reset_paths(void) {
    unlink(AUDIO_ACTIVE_PATH);
    unlink(AUDIO_FIFO_PATH);
}

static void make_fifo(void) {
    if (mkfifo(AUDIO_FIFO_PATH, 0666) != 0) {
        fprintf(stderr, "audio host: mkfifo(%s): %s\n", AUDIO_FIFO_PATH, strerror(errno));
        exit(2);
    }
}

static int file_contains(const char *path, const char *want) {
    char buf[32] = {0};
    int fd = open(path, O_RDONLY);
    if (fd < 0) return 0;
    ssize_t n = read(fd, buf, sizeof(buf) - 1);
    close(fd);
    return n == (ssize_t)strlen(want) && memcmp(buf, want, (size_t)n) == 0;
}

static struct audio_hw_device *open_device(void) {
    hw_device_t *base = NULL;
    int rc = HAL_MODULE_INFO_SYM.common.methods->open(
        &HAL_MODULE_INFO_SYM.common, AUDIO_HARDWARE_INTERFACE, &base);
    if (rc != 0 || base == NULL) return NULL;
    return (struct audio_hw_device *)base;
}

static struct audio_stream_out *open_output(struct audio_hw_device *dev,
                                            struct audio_config *cfg) {
    struct audio_stream_out *out = NULL;
    memset(cfg, 0, sizeof(*cfg));
    int rc = dev->open_output_stream(dev, 0, AUDIO_DEVICE_OUT_SPEAKER, 0, cfg, &out, NULL);
    if (rc != 0) return NULL;
    return out;
}

/* 1. HAL module entry: module tag/id, device open + init_check, stream format. */
static void scenario_hal(void) {
    reset_paths();

    CHECK(HAL_MODULE_INFO_SYM.common.tag == HARDWARE_MODULE_TAG, "audio module tag");
    CHECK(HAL_MODULE_INFO_SYM.common.module_api_version == AUDIO_MODULE_API_VERSION_0_1,
          "audio module API version");
    CHECK(strcmp(HAL_MODULE_INFO_SYM.common.id, AUDIO_HARDWARE_MODULE_ID) == 0,
          "audio module id");
    CHECK(HAL_MODULE_INFO_SYM.common.methods != NULL, "audio module methods");

    hw_device_t *bogus = NULL;
    CHECK(HAL_MODULE_INFO_SYM.common.methods->open(
              &HAL_MODULE_INFO_SYM.common, "not_audio", &bogus) == -EINVAL,
          "unknown HAL interface rejected");

    struct audio_hw_device *dev = open_device();
    CHECK(dev != NULL, "HAL_MODULE_INFO_SYM opens audio_hw_device");
    if (!dev) return;

    CHECK(dev->common.tag == HARDWARE_DEVICE_TAG, "audio device tag");
    CHECK(dev->common.version == AUDIO_DEVICE_API_VERSION_2_0, "audio device API version");
    CHECK(dev->common.module == &HAL_MODULE_INFO_SYM.common, "audio device module link");
    CHECK(dev->init_check(dev) == 0, "init_check() == 0");

    struct audio_config cfg;
    struct audio_stream_out *out = open_output(dev, &cfg);
    CHECK(out != NULL, "open_output_stream returns a stream");
    if (out) {
        CHECK(cfg.sample_rate == 44100u, "config sample_rate 44100");
        CHECK(cfg.channel_mask == AUDIO_CHANNEL_OUT_STEREO, "config stereo");
        CHECK(cfg.format == AUDIO_FORMAT_PCM_16_BIT, "config PCM_16_BIT");
        CHECK(out->common.get_sample_rate(&out->common) == 44100u, "get_sample_rate 44100");
        CHECK(out->common.get_buffer_size(&out->common) == 4096u, "get_buffer_size 4096");
        CHECK(out->common.get_channels(&out->common) == AUDIO_CHANNEL_OUT_STEREO,
              "get_channels stereo");
        CHECK(out->common.get_format(&out->common) == AUDIO_FORMAT_PCM_16_BIT,
              "get_format PCM_16_BIT");
        CHECK(out->get_latency(out) == 80u, "get_latency 80 ms");
        CHECK(out->common.get_device(&out->common) == AUDIO_DEVICE_OUT_SPEAKER,
              "get_device speaker");
        dev->close_output_stream(dev, out);
    }
    CHECK(dev->common.close(&dev->common) == 0, "adev close");
}

/* 2. No reader: O_WRONLY|O_NONBLOCK -> ENXIO, out_write must not block, error
 *    or create the active flag. */
static void scenario_enxio(void) {
    reset_paths();
    make_fifo();

    struct audio_hw_device *dev = open_device();
    CHECK(dev != NULL, "enxio: device open");
    if (!dev) return;
    struct audio_config cfg;
    struct audio_stream_out *out = open_output(dev, &cfg);
    CHECK(out != NULL, "enxio: output open");
    if (out) {
        uint8_t pcm[64];
        memset(pcm, 0x5a, sizeof(pcm));
        int64_t t0 = mono_us();
        for (int i = 0; i < 3; i++)
            CHECK(out->write(out, pcm, sizeof(pcm)) == (ssize_t)sizeof(pcm),
                  "enxio: out_write returns the full byte count");
        int64_t dt = mono_us() - t0;
        CHECK(((struct kobo_stream_out *)out)->fifo_fd == -1,
              "enxio: writer open stayed closed (no reader)");
        CHECK(dt < 250000, "enxio: out_write does not block (3x 64 B < 250 ms)");
        CHECK(access(AUDIO_ACTIVE_PATH, F_OK) != 0,
              "enxio: stale AUDIO_ACTIVE_PATH was not created");
        dev->close_output_stream(dev, out);
    }
    dev->common.close(&dev->common);
}

/* 3. Live reader: exact PCM reaches the FIFO, active flag appears, standby and
 *    close_output_stream both clear it. */
static void scenario_reader(void) {
    reset_paths();
    make_fifo();

    int rfd = open(AUDIO_FIFO_PATH, O_RDONLY | O_NONBLOCK);
    CHECK(rfd >= 0, "reader: FIFO reader open");
    if (rfd < 0) return;

    struct audio_hw_device *dev = open_device();
    CHECK(dev != NULL, "reader: device open");
    if (!dev) { close(rfd); return; }
    struct audio_config cfg;
    struct audio_stream_out *out = open_output(dev, &cfg);
    CHECK(out != NULL, "reader: output open");
    if (out) {
        struct kobo_stream_out *ks = (struct kobo_stream_out *)out;
        uint8_t pcm[64], got[64];
        for (int i = 0; i < 64; i++) pcm[i] = (uint8_t)i;
        memset(got, 0, sizeof(got));

        /* The ENXIO scenario just set the 250 ms reopen throttle. */
        ks->last_open_try_ms = 0;
        CHECK(out->write(out, pcm, sizeof(pcm)) == (ssize_t)sizeof(pcm),
              "reader: out_write returns the full byte count");
        CHECK(access(AUDIO_ACTIVE_PATH, F_OK) == 0,
              "reader: AUDIO_ACTIVE_PATH created while streaming");
        CHECK(file_contains(AUDIO_ACTIVE_PATH, "1\n"),
              "reader: AUDIO_ACTIVE_PATH contains 1");

        struct pollfd pfd = { .fd = rfd, .events = POLLIN, .revents = 0 };
        CHECK(poll(&pfd, 1, 1000) == 1 && (pfd.revents & POLLIN),
              "reader: PCM is readable from the FIFO");
        ssize_t rn = read(rfd, got, sizeof(got));
        CHECK(rn == (ssize_t)sizeof(pcm), "reader: FIFO delivers all PCM bytes");
        CHECK(memcmp(pcm, got, sizeof(pcm)) == 0, "reader: PCM payload is byte-exact");

        CHECK(out->common.standby(&out->common) == 0, "reader: out_standby returns 0");
        CHECK(access(AUDIO_ACTIVE_PATH, F_OK) != 0,
              "reader: out_standby clears AUDIO_ACTIVE_PATH");

        int fd = open(AUDIO_ACTIVE_PATH, O_WRONLY | O_CREAT | O_TRUNC, 0666);
        if (fd >= 0) { (void)!write(fd, "1\n", 2); close(fd); }
        CHECK(access(AUDIO_ACTIVE_PATH, F_OK) == 0, "reader: active flag staged for close test");
        dev->close_output_stream(dev, out);
        CHECK(access(AUDIO_ACTIVE_PATH, F_OK) != 0,
              "reader: close_output_stream clears AUDIO_ACTIVE_PATH");
    }
    close(rfd);
    dev->common.close(&dev->common);
}

/* 4. Error/bounds handling: device + stream setters/getters, mic mute, null
 *    outputs, unsupported rates/formats and render position accounting. */
static void scenario_bounds(void) {
    reset_paths();   /* no FIFO: silent fallback path */

    struct audio_hw_device *dev = open_device();
    CHECK(dev != NULL, "bounds: device open");
    if (!dev) return;

    CHECK(dev->set_voice_volume(dev, 0.0f) == 0, "bounds: set_voice_volume 0");
    CHECK(dev->set_voice_volume(dev, 0.5f) == 0, "bounds: set_voice_volume 0.5");
    CHECK(dev->set_voice_volume(dev, 1000.0f) == 0, "bounds: set_voice_volume huge");
    CHECK(dev->set_master_volume(dev, 0.5f) == -ENOSYS, "bounds: set_master_volume ENOSYS");
    CHECK(dev->set_mode(dev, AUDIO_MODE_NORMAL) == 0, "bounds: set_mode normal");

    bool muted = false;
    CHECK(dev->set_mic_mute(dev, true) == 0, "bounds: set_mic_mute true");
    CHECK(dev->get_mic_mute(dev, &muted) == 0 && muted, "bounds: get_mic_mute true");
    CHECK(dev->set_mic_mute(dev, false) == 0, "bounds: set_mic_mute false");
    CHECK(dev->get_mic_mute(dev, &muted) == 0 && !muted, "bounds: get_mic_mute false");
    CHECK(dev->get_mic_mute(dev, NULL) == 0, "bounds: get_mic_mute NULL is safe");

    CHECK(dev->set_parameters(dev, "key=value") == 0, "bounds: adev set_parameters");
    char *dev_params = dev->get_parameters(dev, "x");
    CHECK(dev_params != NULL && strcmp(dev_params, "") == 0, "bounds: adev get_parameters empty");
    free(dev_params);
    CHECK(dev->get_input_buffer_size(dev, NULL) == 0, "bounds: get_input_buffer_size 0");

    struct audio_config cfg;
    struct audio_stream_in *in = NULL;
    CHECK(dev->open_input_stream(dev, 0, 0, &cfg, &in, 0, NULL, 0) == -ENOSYS,
          "bounds: open_input_stream ENOSYS");
    dev->close_input_stream(dev, NULL);
    CHECK(dev->dump(dev, -1) == 0, "bounds: adev dump");

    struct audio_stream_out *out = open_output(dev, &cfg);
    CHECK(out != NULL, "bounds: output open");
    if (out) {
        uint8_t pcm[64];
        memset(pcm, 0, sizeof(pcm));
        CHECK(out->common.set_sample_rate(&out->common, 44100u) == 0,
              "bounds: set_sample_rate 44100");
        CHECK(out->common.set_sample_rate(&out->common, 48000u) == -EINVAL,
              "bounds: set_sample_rate 48000 EINVAL");
        CHECK(out->common.set_format(&out->common, AUDIO_FORMAT_PCM_16_BIT) == 0,
              "bounds: set_format PCM16");
        CHECK(out->common.set_format(&out->common, 0xDEADu) == -EINVAL,
              "bounds: set_format bogus EINVAL");
        CHECK(out->common.set_device(&out->common, AUDIO_DEVICE_OUT_SPEAKER) == 0,
              "bounds: set_device");
        CHECK(out->common.set_parameters(&out->common, "a=b") == 0, "bounds: stream set_parameters");
        char *s_params = out->common.get_parameters(&out->common, "x");
        CHECK(s_params != NULL && strcmp(s_params, "") == 0, "bounds: stream get_parameters empty");
        free(s_params);
        CHECK(out->common.add_audio_effect(&out->common, NULL) == 0,
              "bounds: add_audio_effect");
        CHECK(out->common.remove_audio_effect(&out->common, NULL) == 0,
              "bounds: remove_audio_effect");
        CHECK(out->common.dump(&out->common, -1) == 0, "bounds: stream dump");
        CHECK(out->set_volume(out, 1.0f, 1.0f) == -ENOSYS, "bounds: set_volume ENOSYS");
        CHECK(out->get_next_write_timestamp(out, NULL) == -ENOSYS,
              "bounds: get_next_write_timestamp ENOSYS");

        CHECK(out->write(out, pcm, sizeof(pcm)) == (ssize_t)sizeof(pcm),
              "bounds: fallback out_write returns the full byte count");
        uint32_t dsp = 0;
        CHECK(out->get_render_position(out, &dsp) == 0 && dsp == 16u,
              "bounds: get_render_position counts 16 frames");
        CHECK(out->get_render_position(out, NULL) == -EINVAL,
              "bounds: get_render_position NULL EINVAL");
        uint64_t frames = 0;
        struct timespec ts;
        CHECK(out->get_presentation_position(out, &frames, &ts) == 0 && frames == 16u,
              "bounds: get_presentation_position counts 16 frames");
        CHECK(out->get_presentation_position(out, NULL, &ts) == -EINVAL,
              "bounds: get_presentation_position NULL frames EINVAL");
        CHECK(out->get_presentation_position(out, &frames, NULL) == -EINVAL,
              "bounds: get_presentation_position NULL timestamp EINVAL");
        CHECK(out->common.standby(&out->common) == 0, "bounds: standby");
        dev->close_output_stream(dev, out);
    }
    dev->common.close(&dev->common);
}

int main(int argc, char **argv) {
    if (argc != 2) {
        fprintf(stderr, "usage: %s hal|enxio|reader|bounds\n", argv[0]);
        return 2;
    }
    if (strcmp(argv[1], "hal") == 0) scenario_hal();
    else if (strcmp(argv[1], "enxio") == 0) scenario_enxio();
    else if (strcmp(argv[1], "reader") == 0) scenario_reader();
    else if (strcmp(argv[1], "bounds") == 0) scenario_bounds();
    else {
        fprintf(stderr, "unknown scenario: %s\n", argv[1]);
        return 2;
    }
    if (fails) fprintf(stderr, "audio host: %d check(s) failed in %s\n", fails, argv[1]);
    return fails ? 1 : 0;
}
CEOF

if ! "$CC_BIN" -std=c11 -Wall -Wextra -Werror=implicit-function-declaration \
    -DKOBO_AUDIO_HOST_TEST \
    -DAUDIO_FIFO_PATH="\"$RUN/audio.fifo\"" \
    -DAUDIO_ACTIVE_PATH="\"$RUN/audio.active\"" \
    -I"$INC" -I"$TOP/tools/kobo" -O1 \
    -o "$T/audio-host-test" "$T/audio_host_test.c" 2>"$T/cc.err"; then
    cat "$T/cc.err" >&2
    fail "audio-kobo: host test harness failed to compile"
    kobo_summary audio
    exit 1
fi

audio_case() {
    _ac_name=$1
    _ac_desc=$2
    if "$T/audio-host-test" "$_ac_name"; then
        ok "$_ac_desc"
    else
        fail "$_ac_desc"
    fi
}

audio_case hal \
    "audio-kobo: HAL_MODULE_INFO_SYM opens audio_hw_device, init_check 0, 44100/stereo/PCM_16/4096 stream"
audio_case enxio \
    "audio-kobo: no-reader FIFO ENXIO path returns bytes without blocking or leaving AUDIO_ACTIVE_PATH"
audio_case reader \
    "audio-kobo: live FIFO reader gets byte-exact PCM, active flag appears, standby/close both clean it up"
audio_case bounds \
    "audio-kobo: volume/mode/mic-mute/parameters/set_format/render-position bounds are crash-safe"

kobo_summary audio
