// SPDX-License-Identifier: GPL-3.0-or-later
/*
 * hwcomposer.kindle: a software hardware-composer for VeraDroid's virtual e-ink framebuffer.
 *
 * Why: without a HWC SurfaceFlinger composes every frame with the software GLES (libagl / PixelFlinger) and then swaps
 * with a copy-back. Measured on a Paperwhite 6 (2 x Cortex-A53, 1272x1696): 35-65 ms of CPU per composed frame, on the
 * main thread of SurfaceFlinger - that is added to every touch-to-screen path and it takes one of the two cores whenever
 * an app animates or scrolls. Almost every frame is "one opaque full-screen window + a thin status bar", which is a plain
 * copy. This HAL takes those frames as overlays and writes the layers itself into /dev/kfb/fb (the same file the default
 * gralloc framebuffer uses), row by row and only the rows that differ from what is there, then tells veradroid-epd
 * which rows changed ("P <page> <first row> <end row>"; the framebuffer HAL only said "P <page>"). A frame that changes
 * nothing (apps post those all the time: invisible spinners, cursors) costs one compare here and nothing in the bridge.
 * Anything it does not understand (scaled / rotated / skip layers, odd buffers) goes back to GLES for that frame.
 *
 * Dim layers (the black veil WindowManager puts behind a dialog: no buffer, planeAlpha = dim amount, 0.6 by default) are
 * composed here too. SurfaceFlinger hands them over as skip layers and still draws them into the GLES framebuffer target,
 * but that target is not used for such a frame: this HAL composes all layers itself, the dim as black at /dev/kfb/hwc.dim.
 * On API 1.2 SurfaceFlinger passes each layer's planeAlpha (and straight-alpha HWC_BLENDING_COVERAGE) through; a HWC 1.1
 * device only sees 255 and SurfaceFlinger marks faded layers skip. The module therefore advertises 1.2 by default so
 * dialog fades and translucent overlays compose here; /dev/kfb/hwc.api11 restores the exact old 1.1 behaviour at open
 * time (one file, no rebuild) if a ROM's HWComposer_hwc1 turns out not to handle 1.2. Measured: with hwc.dim = 0x99
 * (起点读书's 0.6) the frame equals SurfaceFlinger's GLES one to +-1 per channel (+-2 on 318 bytes). Before, one dim layer sent the whole frame to GLES (35-65 ms each, also for every step
 * of the dim fade), and the 60 % veil came out almost black after the bridge's contrast / darken (起点读书, 掌阅, 欧路词典
 * dialogs on PW6, 0.94): the page behind a dialog was unreadable and every dialog flashed a near-black full screen.
 *
 * It also provides the vsync (SurfaceFlinger does not start its fake vsync thread when a HWC is present): period from
 * /dev/kfb/hz (default 30).
 *
 * Switches (files in /dev/kfb, written by the host):
 *   hwc.off    at open: refuse to load -> SurfaceFlinger uses the framebuffer HAL as before
 *   onepage    at open (framework project, docs/framework-project.md): the patched gralloc gives SurfaceFlinger two
 *              framebuffer "pages" that are the same memory (page 0 of /dev/kfb/fb). GLES frames are then drawn straight
 *              into the picture the bridge reads, overlay frames are written there too, and page 1 is never touched
 *              (tmpfs: it costs no memory). No page sync is needed when switching between GLES and overlay frames.
 *   hwc.gles   checked at run time: never take overlays (GLES composition, only vsync and posting come from here)
 *   hz         refresh rate for vsync, 10..60
 *   hwc.api11  at open: advertise HWC 1.1 instead of 1.2 (no planeAlpha / straight-alpha coverage; instant rollback)
 *   hwc.dim    checked at run time: how much a dim layer darkens, 0..255 (default 51 = 20 %); -1 = leave dim frames to
 *              GLES at the app's own alpha (the old behaviour)
 *   fb2.ok     checked at run time, written by veradroid-epd when it starts: the bridge can show page 2 (/dev/kfb/fb2).
 *              Without it dim frames go to GLES as before page 2 existed. Why: legacy 0.8.10 shipped this module with a
 *              bridge that did not know page 2 ("P 2" was read as page 0). The first dialog (阅读 / Legado's privacy dialog
 *              at the first start, the Wi-Fi password dialog on a PW4) sent the picture to page 2, and because every later
 *              overlay frame kept writing into the page of the frame before, nothing the app drew after that reached the
 *              panel: the screen kept page 0, a framebuffer target that only ever held SurfaceFlinger's dim quad, and
 *              stayed like that, back / home included, until VeraDroid was restarted.
 *
 * Buffers come from the default gralloc (hardware/libhardware/modules/gralloc): its handle has no width / height / format,
 * so the layer geometry is checked against the handle's size (stride = width rounded up to 2, 32 bpp) and everything
 * that does not match is left to GLES.
 */
#define LOG_TAG "hwc_kindle"
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/file.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

#ifdef __VD_BIONIC_ZIG__
/* Standalone Zig cross-build against Android 7.1 ARM32 Bionic libc.so + liblog.so:
   avoid glibc-specific __errno_location / __isoc99_fscanf / struct stat ABI mismatches. */
_Static_assert(sizeof(struct timespec) == 8, "Bionic ARM32 timespec must be 8 bytes");
extern int *__errno(void);
#undef errno
#define errno (*__errno())
static int vd_read_ints(const char *path, int *a, int *b)
{
    char buf[64];
    int fd = open(path, O_RDONLY | O_CLOEXEC);
    if (fd < 0) return 0;
    ssize_t n = read(fd, buf, sizeof(buf) - 1);
    close(fd);
    if (n <= 0) return 0;
    buf[n] = '\0';
    char *end = NULL;
    long v1 = strtol(buf, &end, 10);
    if (end == buf) return 0;
    *a = (int)v1;
    if (!b) return 1;
    char *end2 = NULL;
    long v2 = strtol(end, &end2, 10);
    if (end2 == end) return 1;
    *b = (int)v2;
    return 2;
}
static off_t vd_fd_size(int fd) { return lseek(fd, 0, SEEK_END); }
#endif

#if defined(__ARM_NEON) || defined(__ARM_NEON__)
#include <arm_neon.h>
#endif
#include <cutils/log.h>
#include <hardware/hardware.h>
#include <hardware/hwcomposer.h>
#include "../../display/vd_y8.h"

#ifndef KFB_DIR
#define KFB_DIR "/dev/kfb"            /* tests/hwc-test.sh builds the module for the host with another directory */
#endif
#define KFB_FILE KFB_DIR "/fb"
#define KFB_INFO KFB_DIR "/info"
#define KFB_FIFO KFB_DIR "/epd.fifo"
#define KFB_OFF  KFB_DIR "/hwc.off"
#define KFB_GLES KFB_DIR "/hwc.gles"
#define KFB_HZ   KFB_DIR "/hz"
#define KFB_PAGE KFB_DIR "/page"
#define KFB_ONEPAGE KFB_DIR "/onepage"
#define KFB_API11 KFB_DIR "/hwc.api11"
#define KFB_DIM  KFB_DIR "/hwc.dim"
#define KFB_FB2  KFB_DIR "/fb2"
#define KFB_Y8   KFB_DIR "/fb-y8"
#define KFB_Y8OFF KFB_DIR "/y8.off"
#define KFB_FB2OK KFB_DIR "/fb2.ok"
#define DIM_DEFAULT 51

/* the default gralloc's private_handle_t (gralloc_priv.h), C view */
struct vd_handle {
    native_handle_t nh;
    int fd;
    int magic;
    int flags;
    int size;
    int offset;
    uint64_t base __attribute__((aligned(8)));
    int pid;
};
#define VD_MAGIC 0x3141592
#define VD_FLAG_FB 1

struct row_hash { uint64_t a, b; };

struct ctx {
    hwc_composer_device_1_t dev;
    const hwc_procs_t *procs;
    int w, h;
    uint8_t *fb;              /* 2 pages of RGBX */
    uint8_t *fb2;             /* page 2: /dev/kfb/fb2, ours alone (frames with a dim layer, see hwc_set) */
    int fb2_failed;
    int fb2_ok;               /* fb2.ok: the bridge shows page 2 (checked once a second) */
    unsigned long n_leave2;   /* frames that moved the picture from page 2 back to page 0 / 1 */
    size_t page_bytes;
    int fifo, fb_fd, fb_locked, y8_prepared;
    struct vd_y8_hdr *y8_hdr;
    int y8_fd;
    uint32_t y8_epoch, last_y8_slot, y8_seq;
    struct row_hash *slot_hash[2], *prev_commit_hash;
    int slot_valid[2], prev_commit_valid, y8_posts, gles_seeded;
    int last_page;            /* the page veradroid-epd was told about last */
    int ovl_since_gles;       /* an overlay frame was drawn since the last GLES frame: the pages differ */
    int overlay;              /* decision of the last prepare() */
    int force_gles;
    int dim_cap;              /* hwc.dim: the dim alpha we draw; < 0 = dim frames go to GLES */
    int page_noted;
    int lost;                 /* an announcement to the bridge was not delivered */
    time_t force_checked;
    long period_ns;
    pthread_t vthread;
    pthread_mutex_t lock;
    pthread_cond_t cond;
    int vsync_on;
    int onepage;              /* /dev/kfb/onepage: both framebuffer pages are page 0 (see the header) */
    int api12;                /* advertised HWC 1.2: SurfaceFlinger passes planeAlpha / COVERAGE through */
    unsigned long n_ovl, n_gles, n_sync, n_same;
    /* first failing layer_ok2() reason, counted once per rejected prepare() frame */
    unsigned long n_rej_skip, n_rej_scale, n_rej_xform, n_rej_blend;
    unsigned long n_rej_alpha, n_rej_fmt, n_rej_handle, n_rej_layers, n_rej_crop;
    uint32_t *rowbuf;         /* one composed row */
    uint64_t *row_sig_a, *row_sig_b;
    uint8_t *row_sig_ok;
    int row_sig_page;
    long last_us, max_us;
    unsigned long long sum_us;     /* all overlay frames: average cost in the dump */
    unsigned long n_rows_direct, n_rows_blend;
    unsigned long n_dim;      /* overlay frames with a dim layer */
};

static long long now_ns(void)
{
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (long long)ts.tv_sec * 1000000000LL + ts.tv_nsec;
}

static void unlock_fb(struct ctx *c)
{
    if (c->fb_locked) {
        flock(c->fb_fd, LOCK_UN);
        c->fb_locked = 0;
    }
}

static void send_frame(struct ctx *c, const char *msg, int n)
{
    if (c->fifo < 0) {
        c->fifo = open(KFB_FIFO, O_WRONLY | O_NONBLOCK | O_CLOEXEC);
        if (c->fifo < 0) { c->lost = 1; return; }
    }
    if (write(c->fifo, msg, n) != n) {
        c->lost = 1;
        if (errno != EAGAIN) { close(c->fifo); c->fifo = -1; }
    } else c->lost = 0;
}

static void invalidate_y8(struct ctx *c)
{
    c->slot_valid[0] = c->slot_valid[1] = c->prev_commit_valid = 0;
    c->y8_posts = 0;
}

static void notify(struct ctx *c, int page, int y0, int y1)
{
    if (c->y8_hdr) {
        __atomic_store_n(&c->y8_hdr->rgbx_page, page, __ATOMIC_RELAXED);
        __atomic_store_n(&c->y8_hdr->active_format, VD_Y8_FMT_RGBX, __ATOMIC_RELEASE);
        invalidate_y8(c);
        c->gles_seeded = 0;
    }
    c->last_page = page;
    if (page != c->page_noted) {          /* for a bridge that is started later: which page holds the picture */
        /* O_NOFOLLOW: a planted /dev/kfb/page must never redirect this write. The host pre-creates it. */
        int pfd = open(KFB_PAGE, O_WRONLY | O_NOFOLLOW | O_TRUNC | O_NONBLOCK | O_CLOEXEC);
        if (pfd < 0 && errno == ENOENT)
            pfd = open(KFB_PAGE, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC, 0660);
        if (pfd >= 0) { char b = (char)('0' + page); if (write(pfd, &b, 1) == 1) c->page_noted = page; close(pfd); }
    }
    /* If an announcement was lost, ask the bridge to compare the whole page. */
    char msg[40];
    int n = (y1 > y0 && !c->lost) ? snprintf(msg, sizeof(msg), "P %d %d %d\n", page, y0, y1) : snprintf(msg, sizeof(msg), "P %d\n", page);
    send_frame(c, msg, n);
}

static size_t page_round(size_t v) { return (v + 4095) & ~(size_t)4095; }

static int y8_map(struct ctx *c)
{
    size_t slot_bytes = page_round((size_t)c->w * c->h);
    size_t bytes = VD_Y8_HEADER_BYTES + 2 * slot_bytes;
    struct vd_y8_hdr *hdr = c->y8_hdr;
    int fd = -1;
    if (!hdr) {
        fd = open(KFB_Y8, O_RDWR | O_CLOEXEC);
        if (fd < 0) return 0;
        off_t size = lseek(fd, 0, SEEK_END);
        if (size < 0 || (size_t)size < bytes) { close(fd); return 0; }
        hdr = mmap(NULL, bytes, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
        if (hdr == MAP_FAILED) { close(fd); return 0; }
    }
    uint32_t epoch = __atomic_load_n(&hdr->epoch, __ATOMIC_ACQUIRE);
    if (!epoch || hdr->magic != VD_Y8_MAGIC || hdr->version != VD_Y8_VERSION ||
        hdr->width != (uint32_t)c->w || hdr->height != (uint32_t)c->h ||
        hdr->stride != hdr->width || hdr->slot_count != 2 || hdr->slot_bytes != slot_bytes) {
        if (fd >= 0) { munmap(hdr, bytes); close(fd); }
        return 0;
    }
    if (fd >= 0) {
        struct row_hash *hash = calloc((size_t)c->h * 3, sizeof(*hash));
        if (!hash) { munmap(hdr, bytes); close(fd); return 0; }
        c->slot_hash[0] = hash;
        c->slot_hash[1] = hash + c->h;
        c->prev_commit_hash = hash + 2 * (size_t)c->h;
        c->y8_hdr = hdr;
        c->y8_fd = fd;
    }
    if (c->y8_epoch != epoch) {
        c->y8_epoch = epoch;
        c->y8_seq = __atomic_load_n(&hdr->commit_seq, __ATOMIC_ACQUIRE);
        c->last_y8_slot = __atomic_load_n(&hdr->commit_slot, __ATOMIC_RELAXED) & 1;
        invalidate_y8(c);
    }
    return 1;
}

static uint8_t *y8_slot(struct ctx *c, uint32_t slot)
{
    return (uint8_t *)c->y8_hdr + VD_Y8_HEADER_BYTES + (size_t)slot * c->y8_hdr->slot_bytes;
}

static uint32_t reserve_y8_slot(struct ctx *c)
{
    struct vd_y8_hdr *hdr = c->y8_hdr;
    uint32_t dst = c->last_y8_slot ^ 1u;
    for (int attempt = 0; attempt < 4; attempt++, dst ^= 1u) {
        __atomic_store_n(&hdr->writer_slot, dst, __ATOMIC_SEQ_CST);
        if (__atomic_load_n(&hdr->reader_slot, __ATOMIC_SEQ_CST) != dst) return dst;
        if (attempt == 1) {
            __atomic_store_n(&hdr->writer_slot, VD_Y8_SLOT_NONE, __ATOMIC_RELEASE);
            usleep(100);
        }
    }
    __atomic_store_n(&hdr->writer_slot, VD_Y8_SLOT_NONE, __ATOMIC_RELEASE);
    return VD_Y8_SLOT_NONE;
}

/* the picture of page 0, 1 or 2 */
static uint8_t *page_ptr(struct ctx *c, int page) { return page == 2 ? c->fb2 : c->fb + (size_t)(page & 1) * c->page_bytes; }

/* page 2 (pre-created by the host as 1000:1003 0660; tmpfs, so it costs memory only from the first dim frame) */
static int fb2_map(struct ctx *c)
{
    if (c->fb2) return 1;
    if (c->fb2_failed) return 0;
    /* O_NOFOLLOW: an app must never be able to point /dev/kfb/fb2 at another file. The host creates it first;
       only create it ourselves when it is really missing (old bundle / first boot). */
    int fd = open(KFB_FB2, O_RDWR | O_NOFOLLOW | O_CLOEXEC);
    if (fd < 0 && errno == ENOENT) {
        fd = open(KFB_FB2, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0660);
        if (fd >= 0 && fchmod(fd, 0660) < 0) {
            close(fd);
            fd = -1;
        }
    }
    if (fd < 0) {
        c->fb2_failed = 1;
        ALOGW("cannot map %s: dim frames compose into the framebuffer target", KFB_FB2);
        return 0;
    }
#ifdef __VD_BIONIC_ZIG__
    off_t fsz = vd_fd_size(fd);
    if (fsz < 0 || ((size_t)fsz < c->page_bytes && ftruncate(fd, (off_t)c->page_bytes) < 0)) {
        close(fd);
        c->fb2_failed = 1;
        ALOGW("cannot map %s: dim frames compose into the framebuffer target", KFB_FB2);
        return 0;
    }
#else
    struct stat sb;
    if (fstat(fd, &sb) < 0 || !S_ISREG(sb.st_mode) || (sb.st_mode & 0002) != 0 ||
        ((size_t)sb.st_size < c->page_bytes && ftruncate(fd, (off_t)c->page_bytes) < 0)) {
        close(fd);
        c->fb2_failed = 1;
        ALOGW("cannot map %s: dim frames compose into the framebuffer target", KFB_FB2);
        return 0;
    }
#endif
    void *m = mmap(NULL, c->page_bytes, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
    if (m != MAP_FAILED) c->fb2 = m;
    close(fd);
    if (!c->fb2) { c->fb2_failed = 1; ALOGW("cannot map %s: dim frames compose into the framebuffer target", KFB_FB2); }
    return c->fb2 != NULL;
}

/* a WindowManager dim layer: SurfaceFlinger (HWComposer_hwc1 setBuffer(NULL)) gives a layer without a buffer the skip flag
   and no handle; in 7.1 the only visible layers without a buffer are LayerDim (a normal Layer is not visible before its
   first buffer). It is black, premultiplied, its strength is planeAlpha. */
static int is_dim(const struct ctx *c, const hwc_layer_1_t *l, int use_y8)
{
    return c->dim_cap >= 0 && (use_y8 || (!c->onepage && c->fb2_ok && !c->fb2_failed)) &&
           !l->handle && (l->flags & HWC_SKIP_LAYER) &&
           l->compositionType == HWC_FRAMEBUFFER && l->blending == HWC_BLENDING_PREMULT &&
           l->displayFrame.right > l->displayFrame.left && l->displayFrame.bottom > l->displayFrame.top;
}

/* first failing reason of layer_ok2(), reported in hwc_dump()'s rej(...) tail */
enum {
    REJ_NONE = 0, REJ_SKIP, REJ_SCALE, REJ_XFORM, REJ_BLEND, REJ_ALPHA,
    REJ_FMT, REJ_HANDLE, REJ_LAYERS, REJ_CROP
};

/* can we copy this layer ourselves? fills the buffer stride (pixels); *bpp = 4 (RGBA / RGBX 8888) or 2 (RGB 565),
   0 for a dim layer (no buffer, *stride = 1). *reason is set to the first check that rejects the layer. */
static int layer_ok2(const struct ctx *c, const hwc_layer_1_t *l, int use_y8,
                     int *stride, int *bpp, int *reason)
{
    int dummy;
    if (!reason) reason = &dummy;
    *reason = REJ_NONE;
    if (is_dim(c, l, use_y8)) { *stride = 1; if (bpp) *bpp = 0; return 1; }
    if (l->flags & HWC_SKIP_LAYER) { *reason = REJ_SKIP; return 0; }
    if (l->compositionType == HWC_BACKGROUND || l->compositionType == HWC_SIDEBAND) { *reason = REJ_FMT; return 0; }
    if (!l->handle) { *reason = REJ_HANDLE; return 0; }
    if (l->transform != 0) { *reason = REJ_XFORM; return 0; }
    /* 1.2 passes planeAlpha 0..255 and straight-alpha COVERAGE; 1.1 always says 255 / PREMULT or NONE. */
    if (l->blending != HWC_BLENDING_NONE && l->blending != HWC_BLENDING_PREMULT &&
        l->blending != HWC_BLENDING_COVERAGE) { *reason = REJ_BLEND; return 0; }
    const struct vd_handle *h = (const struct vd_handle *)l->handle;
    if (h->nh.numFds != 1 || h->magic != VD_MAGIC || (h->flags & VD_FLAG_FB) || !h->base) { *reason = REJ_HANDLE; return 0; }
    const hwc_rect_t *s = &l->sourceCropi, *d = &l->displayFrame;
    int sw = s->right - s->left, sh = s->bottom - s->top;
    if (sw <= 0 || sh <= 0 || s->left < 0 || s->top < 0) { *reason = REJ_CROP; return 0; }
    if (sw != d->right - d->left || sh != d->bottom - d->top) { *reason = REJ_SCALE; return 0; }   /* scaled */
    /* the buffer is as large as the crop says (crop from 0,0): gralloc_alloc() made it
       align(h, 2) * align(w, 2) * 4 + 4 bytes, rounded up to a page */
    int st, bh, b;
    if (s->left == 0 && s->top == 0) {
        st = (s->right + 1) & ~1; bh = (s->bottom + 1) & ~1;
        size_t sz4 = page_round((size_t)bh * st * 4 + 4);
        size_t sz2 = page_round((size_t)bh * st * 2 + 4);
        if (sz4 == (size_t)h->size && sz2 == (size_t)h->size) { *reason = REJ_FMT; return 0; }   /* ambiguous */
        if (sz4 == (size_t)h->size) b = 4;
        /* 565 has no per-pixel alpha (every pixel is opaque), so NONE / PREMULT / COVERAGE all mean the same. */
        else if (sz2 == (size_t)h->size) b = 2;
        else { *reason = REJ_FMT; return 0; }
    } else {
        /* a window with surface insets (a dialog with an elevation shadow: 欧路词典 / 起点读书 dialogs have 60 px): the
           buffer is the crop plus the same inset on both sides of each axis, crop (x, y, x + w, y + h) in a
           (w + 2x) x (h + 2y) buffer (起点读书: (60, 0, 1332, 961) in 1392 x 961). Only that shape is taken (32 bit), and
           only when no neighbouring stride / height gives the same allocation size (small buffers round to the same
           page): a wrong stride would shear the picture. Anything else still goes to GLES. */
        st = (s->right + s->left + 1) & ~1; bh = (s->bottom + s->top + 1) & ~1;
        if (page_round((size_t)bh * st * 4 + 4) != (size_t)h->size) { *reason = REJ_FMT; return 0; }
        if (page_round((size_t)bh * (st + 2) * 4 + 4) == (size_t)h->size || page_round((size_t)bh * (st - 2) * 4 + 4) == (size_t)h->size ||
            page_round((size_t)(bh + 2) * st * 4 + 4) == (size_t)h->size || page_round((size_t)(bh - 2) * st * 4 + 4) == (size_t)h->size) {
            *reason = REJ_CROP;
            return 0;
        }
        b = 4;
    }
    (void)c;
    *stride = st;
    if (bpp) *bpp = b;
    return 1;
}

static inline void hash_row(const uint8_t *s, size_t bytes, uint64_t *out_a, uint64_t *out_b)
{
    uint64_t a = 0xcbf29ce484222325ULL, b = 0x9e3779b97f4a7c15ULL;
    size_t x = 0;
#if defined(__ARM_NEON) || defined(__ARM_NEON__)
    const uint32x4_t prime0 = vdupq_n_u32(0x01000193u), prime1 = vdupq_n_u32(0x27d4eb2du);
    uint32x4_t h0 = vdupq_n_u32(0x811c9dc5u), h1 = vdupq_n_u32(0x9e3779b9u);
    for (; x + 32 <= bytes; x += 32) {
        uint32x4_t p = vreinterpretq_u32_u8(vld1q_u8(s + x));
        uint32x4_t q = vreinterpretq_u32_u8(vld1q_u8(s + x + 16));
        h0 = vmlaq_u32(p, h0, prime0);
        h1 = vmlaq_u32(q, h1, prime1);
        h0 = veorq_u32(h0, h1);
        h1 = veorq_u32(h1, vextq_u32(h0, h0, 1));
    }
    uint32x2_t fold0 = vmla_u32(vget_low_u32(h0), vget_high_u32(h0), vget_low_u32(prime0));
    uint32x2_t fold1 = vmla_u32(vget_low_u32(h1), vget_high_u32(h1), vget_low_u32(prime1));
    a = vget_lane_u64(vreinterpret_u64_u32(fold0), 0);
    b = vget_lane_u64(vreinterpret_u64_u32(fold1), 0);
#endif
    for (; x < bytes; x++) {
        a = (a ^ s[x]) * 0x100000001b3ULL;
        b = b * 0x9e3779b185ebca87ULL + s[x];
    }
    *out_a = a;
    *out_b = b;
}

static inline void row565(uint32_t *d, const uint16_t *s, int w)
{
    int x = 0;
#if defined(__ARM_NEON) || defined(__ARM_NEON__)
    const uint16x8_t m6 = vdupq_n_u16(63), m5 = vdupq_n_u16(31);
    const uint8x8_t va = vdup_n_u8(0xff);
    for (; x + 8 <= w; x += 8) {
        uint16x8_t p = vld1q_u16(s + x);
        uint8x8_t r5 = vmovn_u16(vshrq_n_u16(p, 11));
        uint8x8_t g6 = vmovn_u16(vandq_u16(vshrq_n_u16(p, 5), m6));
        uint8x8_t b5 = vmovn_u16(vandq_u16(p, m5));
        uint8x8x4_t out;
        out.val[0] = vorr_u8(vshl_n_u8(r5, 3), vshr_n_u8(r5, 2));
        out.val[1] = vorr_u8(vshl_n_u8(g6, 2), vshr_n_u8(g6, 4));
        out.val[2] = vorr_u8(vshl_n_u8(b5, 3), vshr_n_u8(b5, 2));
        out.val[3] = va;
        vst4_u8((uint8_t *)(d + x), out);
    }
#endif
    for (; x < w; x++) {
        uint32_t p = s[x];
        uint32_t r = (p >> 11) & 31, g = (p >> 5) & 63, b = p & 31;
        r = (r << 3) | (r >> 2); g = (g << 2) | (g >> 4); b = (b << 3) | (b >> 2);
        d[x] = 0xff000000u | (b << 16) | (g << 8) | r;          /* bytes R, G, B, X */
    }
}

#if defined(__ARM_NEON) || defined(__ARM_NEON__)
static inline uint8x8_t luma_neon(uint8x8_t r, uint8x8_t g, uint8x8_t b)
{
    uint16x8_t y = vmull_u8(r, vdup_n_u8(77));
    y = vmlal_u8(y, g, vdup_n_u8(151));
    return vshrn_n_u16(vmlal_u8(y, b, vdup_n_u8(28)), 8);
}
#endif

static void rgb565_row_to_y8_neon(uint8_t *d, const uint16_t *s, int w)
{
    int x = 0;
#if defined(__ARM_NEON) || defined(__ARM_NEON__)
    for (; x + 8 <= w; x += 8) {
        uint16x8_t p = vld1q_u16(s + x);
        uint8x8_t r5 = vmovn_u16(vshrq_n_u16(p, 11));
        uint8x8_t g6 = vmovn_u16(vandq_u16(vshrq_n_u16(p, 5), vdupq_n_u16(63)));
        uint8x8_t b5 = vmovn_u16(vandq_u16(p, vdupq_n_u16(31)));
        vst1_u8(d + x, luma_neon(vorr_u8(vshl_n_u8(r5, 3), vshr_n_u8(r5, 2)),
                                vorr_u8(vshl_n_u8(g6, 2), vshr_n_u8(g6, 4)),
                                vorr_u8(vshl_n_u8(b5, 3), vshr_n_u8(b5, 2))));
    }
#endif
    for (; x < w; x++) {
        unsigned r = s[x] >> 11, g = (s[x] >> 5) & 63, b = s[x] & 31;
        r = (r << 3) | (r >> 2); g = (g << 2) | (g >> 4); b = (b << 3) | (b >> 2);
        d[x] = (77 * r + 151 * g + 28 * b) >> 8;
    }
}

static void rgba_row_to_y8_neon(uint8_t *d, const uint8_t *s, int w)
{
    int x = 0;
#if defined(__ARM_NEON) || defined(__ARM_NEON__)
    for (; x + 8 <= w; x += 8, s += 32) {
        uint8x8x4_t p = vld4_u8(s);
        vst1_u8(d + x, luma_neon(p.val[0], p.val[1], p.val[2]));
    }
#endif
    for (; x < w; x++, s += 4) d[x] = (77 * s[0] + 151 * s[1] + 28 * s[2]) >> 8;
}

static void compose_y8_row(struct ctx *c, uint32_t slot, uint8_t *d, const uint8_t *s,
                           int bpp, int y, int *y0, int *y1)
{
    struct row_hash h;
    hash_row(s, (size_t)c->w * bpp, &h.a, &h.b);
    /* Keep RGB565 signatures distinct from signatures of expanded/composited rows. */
    if (bpp == 2) h.a ^= 0x9e3779b97f4a7c15ULL;
    struct row_hash *old = &c->slot_hash[slot][y], *prev = &c->prev_commit_hash[y];
    if (!c->slot_valid[slot] || h.a != old->a || h.b != old->b) {
        if (bpp == 2) rgb565_row_to_y8_neon(d, (const uint16_t *)s, c->w);
        else rgba_row_to_y8_neon(d, s, c->w);
        *old = h;
    }
    if (!c->prev_commit_valid || h.a != prev->a || h.b != prev->b) {
        if (*y0 < 0) *y0 = y;
        *y1 = y + 1;
        *prev = h;
    }
}

static void publish_y8(struct ctx *c, uint32_t slot, int y0, int y1)
{
    struct vd_y8_hdr *hdr = c->y8_hdr;
    if (y0 < 0 && !c->lost && c->y8_posts >= 3) {
        /* The destination is complete, but an unchanged wake would extend panel holds. */
        c->slot_valid[slot] = 1;
        __atomic_store_n(&hdr->writer_slot, VD_Y8_SLOT_NONE, __ATOMIC_RELEASE);
        return;
    }
    /* Only RGBX -> Y8 needs to wait for an RGBX thumbnail or bridge read to finish.
       Byte 0 of this file is the advisory format-transition lock. */
    int transition = __atomic_load_n(&hdr->active_format, __ATOMIC_ACQUIRE) != VD_Y8_FMT_Y8;
    struct flock lock = { .l_type = F_WRLCK, .l_whence = SEEK_SET, .l_len = 1 };
    if (transition) {
        int rc;
        do { rc = fcntl(c->y8_fd, F_SETLKW, &lock); } while (rc < 0 && errno == EINTR);
        if (rc < 0) {
            invalidate_y8(c);
            __atomic_store_n(&hdr->writer_slot, VD_Y8_SLOT_NONE, __ATOMIC_RELEASE);
            return;
        }
    }
    if (++c->y8_seq == 0) ++c->y8_seq;
    if (c->lost) { y0 = 0; y1 = c->h; }
    if (y0 < 0) y0 = y1 = 0;
    __atomic_store_n(&hdr->commit_slot, slot, __ATOMIC_RELAXED);
    hdr->commit_y0 = y0;
    hdr->commit_y1 = y1;
    __atomic_store_n(&hdr->active_format, VD_Y8_FMT_Y8, __ATOMIC_RELAXED);
    __atomic_store_n(&hdr->commit_seq, c->y8_seq, __ATOMIC_RELEASE);
    __atomic_store_n(&hdr->writer_slot, VD_Y8_SLOT_NONE, __ATOMIC_RELEASE);
    if (transition) {
        lock.l_type = F_UNLCK;
        fcntl(c->y8_fd, F_SETLK, &lock);
    }
    c->last_y8_slot = slot;
    c->gles_seeded = 0;
    c->slot_valid[slot] = c->prev_commit_valid = 1;
    char msg[64];
    int n = snprintf(msg, sizeof(msg), "Y %u %d %d %u\n", slot, y0, y1, c->y8_seq);
    unlock_fb(c);  /* EPD may attempt the hole punch as soon as the wake arrives. */
    send_frame(c, msg, n);
    if (!c->lost && c->y8_posts < 3) c->y8_posts++;
}

static inline uint32_t blend_px(uint32_t s, uint32_t d)
{
    uint32_t ia = 255 - (s >> 24);
    uint32_t rb = (d & 0x00ff00ffu) * ia + 0x00800080u;
    rb = ((rb + ((rb >> 8) & 0x00ff00ffu)) >> 8) & 0x00ff00ffu;
    uint32_t ag = ((d >> 8) & 0x00ff00ffu) * ia + 0x00800080u;
    ag = (ag + ((ag >> 8) & 0x00ff00ffu)) & 0xff00ff00u;
    return s + (rb | ag);                 /* premultiplied source over destination */
}

/* planeAlpha is always 255 on a 1.1 HWC; 1.2 passes the app's value through (see the header) */
static inline int dim_alpha(const struct ctx *c, const hwc_layer_1_t *l)
{
    return l->planeAlpha < c->dim_cap ? l->planeAlpha : c->dim_cap;
}

/* x * a / 255 with the same rounding as blend_px()'s (v + (v >> 8)) >> 8. */
static inline uint32_t mul255(uint32_t x, uint32_t a)
{
    uint32_t v = x * a + 128;
    return (v + (v >> 8)) >> 8;
}

/* one rounded (s*pa + d*(255-pa)) / 255: rounding each term separately can
   carry 127 + 127 to 256 when both sides are nearly white. */
static inline uint32_t blend_ch_pa(uint32_t s, uint32_t d, uint32_t pa)
{
    return (s * pa + d * (255 - pa) + 127) / 255;
}

/* opaque RGBX / RGB_565 source at constant alpha over d (1.2 planeAlpha < 255) */
static void blend_opaque_pa_row(uint32_t *d, const uint32_t *s, int w, uint32_t pa)
{
    for (int x = 0; x < w; x++) {
        uint32_t p = s[x], q = d[x];
        uint32_t r = blend_ch_pa(p & 255, q & 255, pa);
        uint32_t g = blend_ch_pa((p >> 8) & 255, (q >> 8) & 255, pa);
        uint32_t b = blend_ch_pa((p >> 16) & 255, (q >> 16) & 255, pa);
        uint32_t a = blend_ch_pa(255, q >> 24, pa);
        d[x] = (a << 24) | (b << 16) | (g << 8) | r;
    }
}

/* RGB_565 expanded to RGB888, blended at constant alpha over d[x] */
static void blend565_pa_row(uint32_t *d, const uint16_t *s, int w, uint32_t pa)
{
    for (int x = 0; x < w; x++) {
        uint32_t p = s[x];
        uint32_t r = (p >> 11) & 31, g = (p >> 5) & 63, b = p & 31;
        r = (r << 3) | (r >> 2); g = (g << 2) | (g >> 4); b = (b << 3) | (b >> 2);
        uint32_t q = d[x];
        uint32_t nr = blend_ch_pa(r, q & 255, pa);
        uint32_t ng = blend_ch_pa(g, (q >> 8) & 255, pa);
        uint32_t nb = blend_ch_pa(b, (q >> 16) & 255, pa);
        uint32_t na = blend_ch_pa(255, q >> 24, pa);
        d[x] = (na << 24) | (nb << 16) | (ng << 8) | nr;
    }
}

/* straight-alpha (HWC_BLENDING_COVERAGE) RGBA over d; effective alpha = a * pa / 255 */
static void blend_coverage_row(uint32_t *d, const uint32_t *s, int w, uint32_t pa)
{
    for (int x = 0; x < w; x++) {
        uint32_t p = s[x];
        uint32_t a = p >> 24;
        uint32_t ea = pa == 255 ? a : mul255(a, pa);
        if (ea == 0) continue;              /* alpha 0 hides the RGB: no ghosting */
        if (ea == 255) { d[x] = (p & 0x00ffffffu) | 0xff000000u; continue; }
        uint32_t q = d[x], ia = 255 - ea;
        uint32_t r = mul255(p & 255, ea) + mul255(q & 255, ia);
        uint32_t g = mul255((p >> 8) & 255, ea) + mul255((q >> 8) & 255, ia);
        uint32_t b = mul255((p >> 16) & 255, ea) + mul255((q >> 16) & 255, ia);
        uint32_t na = ea + mul255(q >> 24, ia);
        d[x] = (na << 24) | (b << 16) | (g << 8) | r;
    }
}

/* put the part of one layer that lies on output row y into the row buffer (the lower layers are already in it) */
static void row_layer(const struct ctx *c, uint32_t *row, const hwc_layer_1_t *l, int stride, int bpp, int y)
{
    const struct vd_handle *h = (const struct vd_handle *)l->handle;
    int dx = l->displayFrame.left, dy = l->displayFrame.top;
    int w = l->displayFrame.right - dx, sx = 0;
    if (y < dy || y >= l->displayFrame.bottom) return;
    if (dx < 0) { sx = -dx; w += dx; dx = 0; }
    if (dx + w > c->w) w = c->w - dx;
    if (w <= 0) return;
    uint32_t *d = row + dx;
    if (bpp == 0) {                       /* dim: premultiplied black at alpha a over what is there */
        uint32_t a = (uint32_t)dim_alpha(c, l);
        if (a == 0) return;
        uint32_t px = a << 24;
        for (int x = 0; x < w; x++) d[x] = blend_px(px, d[x]);
        return;
    }
    uint32_t pa = l->planeAlpha;
    if (pa == 0) return;                  /* completely invisible: no read, no blend */
    sx += l->sourceCropi.left;                              /* crop offset (windows with surface insets) */
    size_t sy = (size_t)(y - dy + l->sourceCropi.top);
    if (bpp == 2) {
        const uint16_t *s16 = (const uint16_t *)((const uint8_t *)(uintptr_t)h->base + (sy * stride + sx) * 2);
        if (pa == 255) row565(d, s16, w);
        else blend565_pa_row(d, s16, w, pa);
        return;
    }
    const uint32_t *s = (const uint32_t *)((const uint8_t *)(uintptr_t)h->base + (sy * stride + sx) * 4);
    if (l->blending == HWC_BLENDING_NONE) {
        if (pa == 255) memcpy(d, s, (size_t)w * 4);
        else blend_opaque_pa_row(d, s, w, pa);
        return;
    }
    if (l->blending == HWC_BLENDING_COVERAGE) {
        blend_coverage_row(d, s, w, pa);
        return;
    }
    int x = 0;
    if (pa == 255) {
        /* The unchanged premultiplied fast path: every source pixel already has its alpha. */
#if defined(__ARM_NEON) || defined(__ARM_NEON__)
        const uint8x8_t v255 = vdup_n_u8(255);
        const uint16x8_t v128 = vdupq_n_u16(128);
        for (; x + 8 <= w; x += 8) {
            uint8x8x4_t sv = vld4_u8((const uint8_t *)(s + x));
            uint8x8x4_t dv = vld4_u8((const uint8_t *)(d + x));
            uint8x8_t ia = vsub_u8(v255, sv.val[3]);
            uint8x8x4_t ov;
            for (int k = 0; k < 4; k++) {
                uint16x8_t t = vaddq_u16(vmull_u8(dv.val[k], ia), v128);
                uint8x8_t sc = vshrn_n_u16(vaddq_u16(t, vshrq_n_u16(t, 8)), 8);
                ov.val[k] = vqadd_u8(sv.val[k], sc);
            }
            vst4_u8((uint8_t *)(d + x), ov);
        }
#endif
        for (; x < w; x++) {
            uint32_t p = s[x];
            uint32_t a = p >> 24;
            if (a == 255) d[x] = p;
            else if (p) d[x] = blend_px(p, d[x]);
        }
        return;
    }
    /* HWC_BLENDING_PREMULT with 0 < planeAlpha < 255: scale all four premultiplied
       channels by pa / 255, then composite; a zero pixel still shows nothing. */
#if defined(__ARM_NEON) || defined(__ARM_NEON__)
    {
        const uint8x8_t vpa = vdup_n_u8((uint8_t)pa);
        const uint8x8_t v255 = vdup_n_u8(255);
        const uint16x8_t v128 = vdupq_n_u16(128);
        for (; x + 8 <= w; x += 8) {
            uint8x8x4_t sv = vld4_u8((const uint8_t *)(s + x));
            uint8x8x4_t dv = vld4_u8((const uint8_t *)(d + x));
            uint8x8x4_t ov;
            for (int k = 0; k < 4; k++) {
                uint16x8_t t = vaddq_u16(vmull_u8(sv.val[k], vpa), v128);
                sv.val[k] = vshrn_n_u16(vaddq_u16(t, vshrq_n_u16(t, 8)), 8);
            }
            uint8x8_t ia = vsub_u8(v255, sv.val[3]);
            for (int k = 0; k < 4; k++) {
                uint16x8_t t = vaddq_u16(vmull_u8(dv.val[k], ia), v128);
                uint8x8_t sc = vshrn_n_u16(vaddq_u16(t, vshrq_n_u16(t, 8)), 8);
                ov.val[k] = vqadd_u8(sv.val[k], sc);
            }
            vst4_u8((uint8_t *)(d + x), ov);
        }
    }
#endif
    for (; x < w; x++) {
        uint32_t p = s[x];
        if (!p) continue;
        uint32_t sp = mul255(p & 255, pa) |
                      (mul255((p >> 8) & 255, pa) << 8) |
                      (mul255((p >> 16) & 255, pa) << 16) |
                      (mul255(p >> 24, pa) << 24);
        d[x] = blend_px(sp, d[x]);
    }
}

/* what one row of a 32-bit layer looks like where it lies on the output: 0 = every pixel alpha 0 and
   colour 0 (shows nothing), 2 = every pixel alpha 255 (hides what is under it), 1 = anything else (must be blended).
   COVERAGE carries straight alpha, so only the alpha byte decides those classes: a=0 with non-zero RGB must still
   count as "shows nothing", and a=255 hides whatever the RGB is. */
static int row_class(const struct ctx *c, const hwc_layer_1_t *l, int stride, int y)
{
    const struct vd_handle *h = (const struct vd_handle *)l->handle;
    int dx = l->displayFrame.left, w = l->displayFrame.right - dx, sx = 0;
    if (dx < 0) { sx = -dx; w += dx; dx = 0; }
    if (dx + w > c->w) w = c->w - dx;
    if (w <= 0) return 0;
    const uint32_t *s = (const uint32_t *)((const uint8_t *)(uintptr_t)h->base +
                        ((size_t)(y - l->displayFrame.top + l->sourceCropi.top) * stride + sx + l->sourceCropi.left) * 4);
    int coverage = l->blending == HWC_BLENDING_COVERAGE;
    uint32_t an = 0xffffffffu, o = 0;
    int x = 0;
#if defined(__ARM_NEON) || defined(__ARM_NEON__)
    uint32x4_t va = vdupq_n_u32(0xffffffffu), vo = vdupq_n_u32(0);
    for (; x + 16 <= w; x += 16) {
        uint32x4_t a0 = vld1q_u32(s + x), a1 = vld1q_u32(s + x + 4), a2 = vld1q_u32(s + x + 8), a3 = vld1q_u32(s + x + 12);
        va = vandq_u32(va, vandq_u32(vandq_u32(a0, a1), vandq_u32(a2, a3)));
        vo = vorrq_u32(vo, vorrq_u32(vorrq_u32(a0, a1), vorrq_u32(a2, a3)));
        /* mixed already: no need to read the rest of the row */
        if ((x & 255) == 240) {
            uint32x2_t ta = vand_u32(vget_low_u32(va), vget_high_u32(va)), to = vorr_u32(vget_low_u32(vo), vget_high_u32(vo));
            uint32_t aa = vget_lane_u32(ta, 0) & vget_lane_u32(ta, 1), oo = vget_lane_u32(to, 0) | vget_lane_u32(to, 1);
            uint32_t any = coverage ? (oo >> 24) : oo;
            if (any && (aa >> 24) != 255) return 1;
        }
    }
    {
        uint32x2_t ta = vand_u32(vget_low_u32(va), vget_high_u32(va)), to = vorr_u32(vget_low_u32(vo), vget_high_u32(vo));
        an = vget_lane_u32(ta, 0) & vget_lane_u32(ta, 1); o = vget_lane_u32(to, 0) | vget_lane_u32(to, 1);
    }
#endif
    for (; x < w; x++) { an &= s[x]; o |= s[x]; }
    if (coverage ? ((o >> 24) == 0) : (o == 0)) return 0;
    if ((an >> 24) == 255) return 2;
    return 1;
}

static int covers_all(const struct ctx *c, const hwc_layer_1_t *l)
{
    return l->blending == HWC_BLENDING_NONE && l->planeAlpha == 255 &&
           l->displayFrame.left <= 0 && l->displayFrame.top <= 0 &&
           l->displayFrame.right >= c->w && l->displayFrame.bottom >= c->h;
}

static int hwc_prepare(hwc_composer_device_1_t *dev, size_t n, hwc_display_contents_1_t **disp)
{
    struct ctx *c = (struct ctx *)dev;
    if (n < 1 || !disp[0]) return 0;
    hwc_display_contents_1_t *list = disp[0];
    time_t t = time(NULL);
    if (t != c->force_checked) {
        c->force_checked = t; c->force_gles = access(KFB_GLES, F_OK) == 0;
        int v = DIM_DEFAULT;
#ifdef __VD_BIONIC_ZIG__
        if (vd_read_ints(KFB_DIM, &v, NULL) != 1) v = DIM_DEFAULT;
#else
        FILE *f = fopen(KFB_DIM, "re");
        if (f) { if (fscanf(f, "%d", &v) != 1) v = DIM_DEFAULT; fclose(f); }
#endif
        c->dim_cap = v < 0 ? -1 : v > 255 ? 255 : v;
        c->fb2_ok = access(KFB_FB2OK, F_OK) == 0;
    }
    if (!c->fb_locked && (c->y8_hdr || access(KFB_Y8, F_OK) == 0)) {
        int rc;
        do { rc = flock(c->fb_fd, LOCK_SH); } while (rc < 0 && errno == EINTR);
        c->fb_locked = rc == 0;
    }
    int y8_ready = c->fb_locked && y8_map(c);
    c->y8_prepared = y8_ready && access(KFB_Y8OFF, F_OK) != 0;
    int was_y8 = y8_ready &&
                 __atomic_load_n(&c->y8_hdr->active_format, __ATOMIC_ACQUIRE) == VD_Y8_FMT_Y8;
    size_t nl = list->numHwLayers ? list->numHwLayers - 1 : 0;      /* the last one is the framebuffer target */
    int ok = !c->force_gles && nl > 0 && nl <= 32 && c->fb;
    int rej = c->fb ? REJ_LAYERS : REJ_FMT;
    int stride, bpp;
    for (size_t i = 0; ok && i < nl; i++) {
        int why = REJ_NONE;
        ok = layer_ok2(c, &list->hwLayers[i], c->y8_prepared, &stride, &bpp, &why);
        if (!ok) rej = why;
    }
    /* Count the first failing reason once per rejected frame. hwc_set() calls layer_ok2()
       again (buffers may have changed in between) and must not count a second time. */
    if (!ok && !c->force_gles) {
        switch (rej) {
        case REJ_SKIP: c->n_rej_skip++; break;
        case REJ_SCALE: c->n_rej_scale++; break;
        case REJ_XFORM: c->n_rej_xform++; break;
        case REJ_BLEND: c->n_rej_blend++; break;
        case REJ_ALPHA: c->n_rej_alpha++; break;
        case REJ_HANDLE: c->n_rej_handle++; break;
        case REJ_LAYERS: c->n_rej_layers++; break;
        case REJ_CROP: c->n_rej_crop++; break;
        default: c->n_rej_fmt++; break;
        }
    }
    for (size_t i = 0; i < nl; i++) {
        hwc_layer_1_t *l = &list->hwLayers[i];
        if (l->compositionType == HWC_BACKGROUND || l->compositionType == HWC_SIDEBAND) continue;
        /* a dim layer stays FRAMEBUFFER (SurfaceFlinger resets skip layers anyway): it draws it into the framebuffer
           target, which set() ignores in an overlay frame */
        if (ok && is_dim(c, l, c->y8_prepared)) continue;
        l->compositionType = ok ? HWC_OVERLAY : HWC_FRAMEBUFFER;
    }
    if (!ok && was_y8 && !c->gles_seeded) {
        /* GLES can repaint only a subregion. Seed its targets from the last complete output,
           including in one-page mode, because the old RGBX contents may have been punched. */
        const uint8_t *src = y8_slot(c, c->last_y8_slot);
        uint32_t *dst = (uint32_t *)c->fb;
        for (size_t i = 0; i < c->page_bytes / 4; i++)
            dst[i] = 0xff000000u | src[i] * 0x00010101u;
        if (!c->onepage) memcpy(c->fb + c->page_bytes, c->fb, c->page_bytes);
        c->gles_seeded = 1;
        c->ovl_since_gles = 0;
        c->n_sync++;
    }
    if (!ok) c->row_sig_page = -1;
    if (!ok && !was_y8 && c->ovl_since_gles && c->fb && !c->onepage) {
        /* GLES draws only what changed and takes the rest of the frame from its previous buffer: both pages must hold
           the picture that is on screen now (both of them when that is page 2) */
        if (c->last_page == 2 && c->fb2) {
            memcpy(c->fb, c->fb2, c->page_bytes);
            memcpy(c->fb + c->page_bytes, c->fb2, c->page_bytes);
        } else memcpy(c->fb + (size_t)(c->last_page ^ 1) * c->page_bytes, c->fb + (size_t)(c->last_page & 1) * c->page_bytes, c->page_bytes);
        c->ovl_since_gles = 0;
        c->n_sync++;
    }
    c->overlay = ok;
    return 0;
}

static int hwc_set(hwc_composer_device_1_t *dev, size_t n, hwc_display_contents_1_t **disp)
{
    struct ctx *c = (struct ctx *)dev;
    if (n < 1 || !disp[0]) { unlock_fb(c); return 0; }
    hwc_display_contents_1_t *list = disp[0];
    size_t nl = list->numHwLayers ? list->numHwLayers - 1 : 0;
    for (size_t i = 0; i < list->numHwLayers; i++) {
        hwc_layer_1_t *l = &list->hwLayers[i];
        if (l->acquireFenceFd >= 0) {
            struct pollfd pfd = { l->acquireFenceFd, POLLIN, 0 };
            while (poll(&pfd, 1, 50) < 0 && errno == EINTR) { }
            close(l->acquireFenceFd);
            l->acquireFenceFd = -1;
        }
        l->releaseFenceFd = -1;
    }
    list->retireFenceFd = -1;
    if (c->overlay && nl > 0) {
        long long t0 = now_ns();
        int use_y8 = c->fb_locked && c->y8_prepared;
        uint32_t slot = use_y8 ? reserve_y8_slot(c) : VD_Y8_SLOT_NONE;
        if (use_y8 && slot == VD_Y8_SLOT_NONE) {
            /* Both claims collided in flight. Leave the latest complete commit intact. */
            c->lost = 1;
            goto done;
        }
        int page = c->last_page;
        uint8_t *dst = use_y8 ? y8_slot(c, slot) : page_ptr(c, page);
        size_t first = 0;
        for (size_t i = nl; i-- > 0;)
            if (covers_all(c, &list->hwLayers[i])) { first = i; break; }
        int st[32], bp[32], ndim = 0, whole = 0;
        size_t top = nl > 32 ? 32 : nl;       /* prepare() refused more than 32 layers */
        for (size_t i = first; i < top; i++) {
            st[i] = 0; bp[i] = 4;
            if (!layer_ok2(c, &list->hwLayers[i], use_y8, &st[i], &bp[i], NULL)) st[i] = 0;
            else if (bp[i] == 0) ndim++;
        }
        if (ndim && !use_y8) {
            /* SurfaceFlinger draws the dim layer with GLES into the framebuffer target (HWComposer_hwc1 resets skip layers to
               FRAMEBUFFER after prepare()), and the framebuffer target is one of our two pages, a different one every
               frame. Whatever we composed into page 0 / 1 was painted over by the next frame's veil, often before the
               bridge read it (it reads after its merge / hold windows): an app that keeps animating under a dialog
               (晋江's 翻页模式 dialog, an icon animation at ~12 fps) showed as a black screen, and libagl draws the
               oversized WindowManager dim quad (1.5x the screen at a negative offset) as one triangle, a diagonal
               edge. So dim frames are composed into page 2 (/dev/kfb/fb2), which SurfaceFlinger never touches. Only when
               that cannot be mapped: into the framebuffer target itself (GLES is done with it for this frame). The
               bridge compares the whole page. */
            if (fb2_map(c)) { page = 2; dst = c->fb2; whole = page != c->last_page; }
            else {
                const hwc_layer_1_t *t = &list->hwLayers[list->numHwLayers - 1];
                const struct vd_handle *th = (const struct vd_handle *)t->handle;
                if (t->compositionType == HWC_FRAMEBUFFER_TARGET && th && th->magic == VD_MAGIC && (th->flags & VD_FLAG_FB)) {
                    page = (int)((size_t)th->offset / c->page_bytes) & 1;
                    dst = page_ptr(c, page); whole = 1;
                }
            }
            c->n_dim++;
        } else if (!use_y8 && page == 2) {
            /* the dialog is gone: back to the framebuffer pages at once. Page 2 is only for frames with a dim layer; a
               picture that stays there depends on the bridge reading page 2 for every later frame as well. The page we
               go to holds an old picture, so all of it is announced. */
            page = 0; dst = page_ptr(c, 0); whole = 1;
            c->n_leave2++;
        }
        int y0 = -1, y1 = 0;
        const size_t rb = (size_t)c->w * 4;
        int rebuild = !use_y8 && c->y8_hdr &&
                      __atomic_load_n(&c->y8_hdr->active_format, __ATOMIC_ACQUIRE) == VD_Y8_FMT_Y8;
        if (!use_y8 && (whole || rebuild || page != c->row_sig_page)) {
            memset(c->row_sig_ok, 0, (size_t)c->h);
            c->row_sig_page = page;
        }
        for (int y = 0; y < c->h; y++) {
            uint8_t *d = dst + (size_t)y * (use_y8 ? (size_t)c->w : rb);
            const uint8_t *src;
            /* which layers really show on this row, top down: a premultiplied layer whose row is all alpha 0 shows nothing
               (apps keep full-screen translucent windows over the page: 多看 has one over its reader, mostly empty), and a
               full-width row that is all alpha 255 hides everything under it. Only the rest is blended (docs/jank.md). */
            int base = -1, nvis = 0;
            unsigned char vis[33];
            for (size_t i = top; i-- > first;) {
                const hwc_layer_1_t *l = &list->hwLayers[i];
                if (!st[i] || y < l->displayFrame.top || y >= l->displayFrame.bottom) continue;
                if (l->planeAlpha == 0) continue;                        /* invisible: no read, no blend */
                if (bp[i] == 0) { vis[nvis++] = (unsigned char)i; continue; }     /* dim: always blended */
                int fullw = l->displayFrame.left <= 0 && l->displayFrame.right >= c->w;
                int opaque = l->planeAlpha == 255;
                if (bp[i] != 4 || l->blending == HWC_BLENDING_NONE) {
                    if (fullw && opaque) { base = (int)i; break; }
                    vis[nvis++] = (unsigned char)i; continue;
                }
                int k = row_class(c, l, st[i], y);
                if (k == 0) continue;                                   /* transparent here */
                if (k == 2 && fullw && opaque) { base = (int)i; break; }  /* opaque over the full width */
                vis[nvis++] = (unsigned char)i;
            }
            if (base >= 0 && nvis == 0 && bp[base] == 4 && list->hwLayers[base].displayFrame.left <= 0) {
                /* one layer shows on the whole row: straight from its buffer */
                const hwc_layer_1_t *l = &list->hwLayers[base];
                const struct vd_handle *h = (const struct vd_handle *)l->handle;
                src = (const uint8_t *)(uintptr_t)h->base + ((size_t)(y - l->displayFrame.top + l->sourceCropi.top) * st[base] +
                      (size_t)(l->sourceCropi.left - l->displayFrame.left)) * 4;
                c->n_rows_direct++;
            } else if (base >= 0 && nvis == 0 && bp[base] == 2 && list->hwLayers[base].displayFrame.left <= 0) {
                /* Once a signature describes the destination row, only expand when it changes. */
                const hwc_layer_1_t *l = &list->hwLayers[base];
                const struct vd_handle *h = (const struct vd_handle *)l->handle;
                const uint16_t *s16 = (const uint16_t *)((const uint8_t *)(uintptr_t)h->base +
                      ((size_t)(y - l->displayFrame.top + l->sourceCropi.top) * st[base] +
                       (size_t)(l->sourceCropi.left - l->displayFrame.left)) * 2);
                c->n_rows_direct++;
                if (use_y8) {
                    compose_y8_row(c, slot, d, (const uint8_t *)s16, 2, y, &y0, &y1);
                    continue;
                }
                uint64_t ha, hb;
                hash_row((const uint8_t *)s16, (size_t)c->w * 2, &ha, &hb);
                if (c->row_sig_ok[y]) {
                    if (c->row_sig_a[y] == ha && c->row_sig_b[y] == hb) continue;
                    c->row_sig_a[y] = ha;
                    c->row_sig_b[y] = hb;
                    row565((uint32_t *)d, s16, c->w);
                    if (y0 < 0) y0 = y;
                    y1 = y + 1;
                    continue;
                }
                row565(c->rowbuf, s16, c->w);
                if (rebuild || memcmp(d, c->rowbuf, rb)) {
                    memcpy(d, c->rowbuf, rb);
                    if (y0 < 0) y0 = y;
                    y1 = y + 1;
                }
                c->row_sig_a[y] = ha;
                c->row_sig_b[y] = hb;
                c->row_sig_ok[y] = 1;
                continue;
            } else {
                if (base >= 0) row_layer(c, c->rowbuf, &list->hwLayers[base], st[base], bp[base], y);
                else memset(c->rowbuf, 0, rb);
                for (int j = nvis; j-- > 0;)
                    row_layer(c, c->rowbuf, &list->hwLayers[vis[j]], st[vis[j]], bp[vis[j]], y);
                src = (const uint8_t *)c->rowbuf;
                c->n_rows_blend++;
            }
            if (use_y8) {
                compose_y8_row(c, slot, d, src, 4, y, &y0, &y1);
                continue;
            }
            c->row_sig_ok[y] = 0;
            if (rebuild || memcmp(d, src, rb)) {
                memcpy(d, src, rb);
                if (y0 < 0) y0 = y;
                y1 = y + 1;
            }
        }
        if (use_y8) {
            publish_y8(c, slot, y0, y1);
            c->ovl_since_gles = 1;
            c->row_sig_page = -1;
            if (ndim) c->n_dim++;
            if (y0 < 0) c->n_same++;
            else c->n_ovl++;
        }
        else if (whole || rebuild) { notify(c, page, 0, 0); c->ovl_since_gles = 1; c->n_ovl++; }
        else if (y0 >= 0) { notify(c, page, y0, y1); c->ovl_since_gles = 1; c->n_ovl++; }
        else c->n_same++;
        c->last_us = (long)((now_ns() - t0) / 1000);
        c->sum_us += (unsigned long long)c->last_us;
        if (c->last_us > c->max_us) c->max_us = c->last_us;
    } else if (list->numHwLayers) {
        c->row_sig_page = -1;
        const hwc_layer_1_t *t = &list->hwLayers[list->numHwLayers - 1];
        const struct vd_handle *h = (const struct vd_handle *)t->handle;
        if (t->compositionType == HWC_FRAMEBUFFER_TARGET && h && h->magic == VD_MAGIC && (h->flags & VD_FLAG_FB)) {
            notify(c, (int)((size_t)h->offset / c->page_bytes) & 1, 0, c->h);
            c->ovl_since_gles = 0;
            c->n_gles++;
        }
    }
done:
    unlock_fb(c);
    return 0;
}

static void *vsync_thread(void *arg)
{
    struct ctx *c = arg;
    long long next = now_ns();
    for (;;) {
        pthread_mutex_lock(&c->lock);
        while (!c->vsync_on) { pthread_cond_wait(&c->cond, &c->lock); next = now_ns(); }
        pthread_mutex_unlock(&c->lock);
        next += c->period_ns;
        long long t = now_ns();
        if (next < t) next = t + c->period_ns - (t - next) % c->period_ns;
        struct timespec ts = { next / 1000000000LL, next % 1000000000LL };
        while (clock_nanosleep(CLOCK_MONOTONIC, TIMER_ABSTIME, &ts, NULL) == EINTR) {}
        if (c->vsync_on && c->procs && c->procs->vsync) c->procs->vsync(c->procs, HWC_DISPLAY_PRIMARY, next);
    }
    return NULL;
}

static int hwc_event_control(hwc_composer_device_1_t *dev, int disp, int event, int enabled)
{
    struct ctx *c = (struct ctx *)dev;
    if (disp != HWC_DISPLAY_PRIMARY || event != HWC_EVENT_VSYNC) return -EINVAL;
    pthread_mutex_lock(&c->lock);
    c->vsync_on = enabled != 0;
    pthread_cond_signal(&c->cond);
    pthread_mutex_unlock(&c->lock);
    return 0;
}

static int hwc_blank(hwc_composer_device_1_t *dev, int disp, int blank) { (void)dev; (void)disp; (void)blank; return 0; }

static int hwc_query(hwc_composer_device_1_t *dev, int what, int *value)
{
    struct ctx *c = (struct ctx *)dev;
    switch (what) {
    case HWC_BACKGROUND_LAYER_SUPPORTED: *value = 0; return 0;
    case HWC_VSYNC_PERIOD: *value = (int)c->period_ns; return 0;
    case HWC_DISPLAY_TYPES_SUPPORTED: *value = HWC_DISPLAY_PRIMARY_BIT; return 0;
    default: return -EINVAL;
    }
}

static void hwc_register_procs(hwc_composer_device_1_t *dev, hwc_procs_t const *procs) { ((struct ctx *)dev)->procs = procs; }

static void hwc_dump(hwc_composer_device_1_t *dev, char *buf, int len)
{
    struct ctx *c = (struct ctx *)dev;
    snprintf(buf, len, "hwc_kindle: %dx%d %ld Hz, frames written here %lu + unchanged %lu (last %ld us, max %ld us, avg %ld us), rows direct %lu blended %lu, GLES frames %lu, page syncs %lu, dim frames %lu (cap %d, page 2 %s, left page 2 %lu), force_gles=%d onepage=%d api=1.%d, rej(skip=%lu scale=%lu xform=%lu blend=%lu alpha=%lu fmt=%lu handle=%lu layers=%lu crop=%lu)\n",
             c->w, c->h, 1000000000L / c->period_ns, c->n_ovl, c->n_same, c->last_us, c->max_us,
             (c->n_ovl + c->n_same) ? (long)(c->sum_us / (c->n_ovl + c->n_same)) : 0L, c->n_rows_direct, c->n_rows_blend,
             c->n_gles, c->n_sync, c->n_dim, c->dim_cap, c->fb2_ok ? (c->fb2_failed ? "failed" : "yes") : "no bridge", c->n_leave2,
             c->force_gles, c->onepage, c->api12 ? 2 : 1,
             c->n_rej_skip, c->n_rej_scale, c->n_rej_xform, c->n_rej_blend, c->n_rej_alpha,
             c->n_rej_fmt, c->n_rej_handle, c->n_rej_layers, c->n_rej_crop);
}

static int hwc_get_configs(hwc_composer_device_1_t *dev, int disp, uint32_t *configs, size_t *num)
{
    (void)dev;
    if (disp != HWC_DISPLAY_PRIMARY) return -EINVAL;
    if (*num < 1) return 0;
    configs[0] = 0;
    *num = 1;
    return 0;
}

static int hwc_get_attributes(hwc_composer_device_1_t *dev, int disp, uint32_t config, const uint32_t *attr, int32_t *values)
{
    struct ctx *c = (struct ctx *)dev;
    (void)config;
    if (disp != HWC_DISPLAY_PRIMARY) return -EINVAL;
    for (int i = 0; attr[i] != HWC_DISPLAY_NO_ATTRIBUTE; i++) {
        switch (attr[i]) {
        case HWC_DISPLAY_VSYNC_PERIOD: values[i] = (int32_t)c->period_ns; break;
        case HWC_DISPLAY_WIDTH: values[i] = c->w; break;
        case HWC_DISPLAY_HEIGHT: values[i] = c->h; break;
        case HWC_DISPLAY_DPI_X: values[i] = 300 * 1000; break;
        case HWC_DISPLAY_DPI_Y: values[i] = 300 * 1000; break;
        default: return -EINVAL;     /* SurfaceFlinger asks again without the attributes we do not know */
        }
    }
    return 0;
}

static int hwc_close(hw_device_t *dev) { (void)dev; return 0; }      /* SurfaceFlinger never closes it while it runs */

static int hwc_open(const struct hw_module_t *module, const char *name, struct hw_device_t **device)
{
    if (strcmp(name, HWC_HARDWARE_COMPOSER)) return -EINVAL;
    if (access(KFB_FILE, R_OK | W_OK) != 0 || access(KFB_OFF, F_OK) == 0) {
        ALOGI("not used (%s)", access(KFB_OFF, F_OK) == 0 ? "switched off" : "no virtual framebuffer");
        return -ENODEV;
    }
    struct ctx *c = calloc(1, sizeof(*c));
    if (!c) return -ENOMEM;
    c->w = 1272; c->h = 1696;
#ifdef __VD_BIONIC_ZIG__
    if (vd_read_ints(KFB_INFO, &c->w, &c->h) != 2) { c->w = 1272; c->h = 1696; }
    int hz = 30;
    if (vd_read_ints(KFB_HZ, &hz, NULL) != 1) hz = 30;
#else
    FILE *f = fopen(KFB_INFO, "r");
    if (f) { if (fscanf(f, "%d %d", &c->w, &c->h) != 2) { c->w = 1272; c->h = 1696; } fclose(f); }
    int hz = 30;
    f = fopen(KFB_HZ, "r");
    if (f) { if (fscanf(f, "%d", &hz) != 1) hz = 30; fclose(f); }
#endif
    if (hz < 10 || hz > 60) hz = 30;
    c->period_ns = 1000000000L / hz;
    c->page_bytes = (size_t)c->w * c->h * 4;
    int fd = open(KFB_FILE, O_RDWR | O_CLOEXEC);
    if (fd < 0) { free(c); return -errno; }
#ifdef __VD_BIONIC_ZIG__
    off_t fsz = vd_fd_size(fd);
    if (fsz < 0 || (size_t)fsz < c->page_bytes * 2) { close(fd); free(c); return -ENODEV; }
#else
    struct stat sb;
    if (fstat(fd, &sb) < 0 || (size_t)sb.st_size < c->page_bytes * 2) { close(fd); free(c); return -ENODEV; }
#endif
    c->fb = mmap(NULL, c->page_bytes * 2, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
    if (c->fb == MAP_FAILED) { close(fd); free(c); return -ENOMEM; }
    c->fb_fd = fd;
    c->fifo = -1;
    c->page_noted = -1;
    c->onepage = access(KFB_ONEPAGE, F_OK) == 0;
    c->dim_cap = DIM_DEFAULT;
    c->rowbuf = malloc((size_t)c->w * 4);
    c->row_sig_a = calloc((size_t)c->h, sizeof(uint64_t));
    c->row_sig_b = calloc((size_t)c->h, sizeof(uint64_t));
    c->row_sig_ok = calloc((size_t)c->h, 1);
    c->row_sig_page = -1;
    if (!c->rowbuf || !c->row_sig_a || !c->row_sig_b || !c->row_sig_ok) {
        free(c->rowbuf);
        free(c->row_sig_a);
        free(c->row_sig_b);
        free(c->row_sig_ok);
        munmap(c->fb, c->page_bytes * 2);
        close(c->fb_fd);
        free(c);
        return -ENOMEM;
    }
    pthread_mutex_init(&c->lock, NULL);
    pthread_cond_init(&c->cond, NULL);
    c->dev.common.tag = HARDWARE_DEVICE_TAG;
    c->api12 = access(KFB_API11, F_OK) != 0;
    c->dev.common.version = c->api12 ? HWC_DEVICE_API_VERSION_1_2 : HWC_DEVICE_API_VERSION_1_1;
    c->dev.common.module = (struct hw_module_t *)module;
    c->dev.common.close = hwc_close;
    c->dev.prepare = hwc_prepare;
    c->dev.set = hwc_set;
    c->dev.eventControl = hwc_event_control;
    c->dev.blank = hwc_blank;
    c->dev.query = hwc_query;
    c->dev.registerProcs = hwc_register_procs;
    c->dev.dump = hwc_dump;
    c->dev.getDisplayConfigs = hwc_get_configs;
    c->dev.getDisplayAttributes = hwc_get_attributes;
    pthread_create(&c->vthread, NULL, vsync_thread, c);
    ALOGI("virtual e-ink composer: %dx%d, %d Hz%s", c->w, c->h, hz, c->onepage ? ", one page" : "");
    *device = &c->dev.common;
    return 0;
}

static struct hw_module_methods_t hwc_methods = { .open = hwc_open };

hwc_module_t HAL_MODULE_INFO_SYM = {
    .common = {
        .tag = HARDWARE_MODULE_TAG,
        .module_api_version = HWC_MODULE_API_VERSION_0_1,
        .hal_api_version = HARDWARE_HAL_API_VERSION,
        .id = HWC_HARDWARE_MODULE_ID,
        .name = "VeraDroid e-ink composer",
        .author = "VeraDroid",
        .methods = &hwc_methods,
    }
};
