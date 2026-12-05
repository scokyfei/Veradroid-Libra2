/*
 * veradroid-epd: e-ink display bridge for VeraDroid.
 *
 * The Android system (running in a container) draws into a shared RGBA8888 buffer and tells us which rectangle
 * changed. We turn it into 8-bit gray (contrast curve, optional hardware dithering) and hand it to the MediaTek
 * hwtcon driver through FBInk (GPLv3, https://github.com/NiLuJe/FBInk), choosing a waveform per update.
 *
 * Protocol on the FIFO (one command per line):
 *     P n [A|F|D|G|R]         page n of the shared buffer is the new picture; we diff it against what is on the
 *                             panel and refresh only the changed rectangle (mode: A auto, F full flashing GC16,
 *                             D fast DU, G GC16, R REAGL)
 *     P n y0 y1               the same, and the sender (hwcomposer.kindle) promises that only rows y0 <= y < y1 differ
 *                             from the picture it announced before: only those rows are converted and compared
 *                             n = 2: <dir of shm>/fb2, hwcomposer.kindle's own page for frames with a dim layer. We
 *                             create <dir of shm>/fb2.ok at start; the module uses page 2 only when it sees that file.
 *     Y slot y0 y1 seq        a complete logical Y8 frame in <shm>-y8 with a dirty-row hint
 *     D x y w h [A|F|D|G|R]   same, but the caller names the damaged rectangle (no diff)
 *     REDRAW                  redraw the whole buffer (no flash), page 0 or the last page posted
 *     FLIPGAP <ms>            large frames closer together than this are one page flip for the KFB_FLASH count (600; 0 = every
 *                             large frame counts, the old behaviour)
 *     TOL <0|1>               tolerant change detection for the page-flip count / animation (see row_sig), default 1
 *     SET <gamma> <dither> <flash_every> <invert> [mode] [settle] [lightf] [darken]
 *                             display settings; lightf 0..3 / darken 0|1 (light-colour filter, see build_lut) are
 *                             optional: a sender that leaves them out (older host scripts) turns both off
 *     ROT <deg>               change the rotation live, only within the same logical size (0 <-> 180, 90 <-> 270);
 *                             full flashing redraw
 *     PACE <0|1>              1: a frame that mostly lands on a part of the panel that is still refreshing is kept back
 *                             until that refresh is done, and only the newest picture is drawn then (scrolling and
 *                             animations follow the panel's own speed instead of waiting for a quiet moment); replaces
 *                             the settle merging while it is on
 *     CLEAN <ms>              after fast (DU, 1-bit) refreshes and <ms> without a new frame, refresh those areas once
 *                             more with a 16-gray waveform (GL16, only pixels that differ change; REAGL when it is most
 *                             of the screen). 0 = off
 *     REAGL <pct>             balanced mode: frames that change at least <pct> % of the screen use REAGL instead of DU (85)
 *     BADGE <ms> <pos> <icon> <caps>|<label>[|<line 2>]   gesture badge drawn by the bridge itself (docs/gesture-hint.md);
 *                             BADGE 0 takes it down
 *     LAUNCH <ms>             an app is being opened (VeraHome, before startActivity / when the task stack changes):
 *                             for up to <ms>, frames that are one flat colour (the window manager's starting window -
 *                             the app's theme background, white or black) are not drawn; the last picture stays and
 *                             after 600 ms a small "加载中" badge goes on it. The first frame with real content (or the
 *                             end of <ms>) ends it. LAUNCH 0 ends it at once
 *     QPASS <ms>              picture quality pass: a picture area that got a 1-bit / animated refresh, a collision or several
 *                             overlapping ones gets one REAGL (FULL) once the picture was still for <ms> (300; 0 = off),
 *                             see qpass_ms
 *     VERIFY                  test aid: log whether the newest page differs from what was sent to the panel
 *     NOFLIP <ms>             for <ms>, large changes are not page turns for the KFB_FLASH count (VeraIME: keyboard coming up)
 *     SCROLL <0|1>            veradroid-input: a finger is dragging (1, sent once the finger moved past the touch slop) /
 *                             was lifted (0). See scroll_delay_ms
 *     SCROLLDELAY <ms>        touch scroll mode: the drag (and the fling right after) goes out with the scroll waveform, one
 *                             full 16-gray cleanup of the area drawn that way <ms> after the last scroll frame (500; 0 = SCROLL ignored)
 *     SCROLLSTYLE <1|2>       1 as above; 2 nothing is drawn while the finger drags, the newest picture goes out once
 *                             180 ms after the frames stop (at most 1200 ms after the lift)
 *     SCROLLWFM <a2|du>       waveform of the scroll frames: a2 (i.MX EPDC A2, 1-bit, the fastest; default) or du
 *     SCROLLPWR <ms>          i.MX: panel power-down delay while a touch scroll runs (500; 0 = leave the driver alone), see scroll_pwr_ms
 *     TOUCH                   veradroid-input: a finger was lifted / a bezel tap (also DIR): an input event, for FLIPINPUT
 *     FLIPINPUT <ms>          only large changes within <ms> of an input event count as page turns for KFB_FLASH (1000; 0 = every
 *                             one counts)
 *     FLIPCOUNT <0|1>         0 = no page counting at all (the host sends it while the home screen is in front)
 *     MONO <level>            DU refreshes are thresholded to pure black / white at <level> (1..254; 0 = off) with no dithering
 *     MAXDEFER <ms>           a frame kept back (small-change hold, panel busy) is drawn at the latest <ms> after it came
 *                             (1200; 0 = off)
 *     GCN <n>                 a full flash (once the picture is still) after <n> refreshes that are not page turns and cover
 *                             >= 3 % of the screen (0 = off)
 *     NEWWIN                  the app in front changed (host appprof, KFB_NEWWIN=1): the first large frame in the next 3 s
 *                             goes out as a full flashing GC16
 *     STATS                   log the refresh counters
 *     QUIT
 * NEVER send EPDC_FLAG_SCRLL_START/MID/END (0x60/0x20/0x40) to hwtcon_v2: on a real PW6 one START + MID + END sequence
 * left the driver's dispatch thread stuck for good (every later update timed out after 5 s, only a reboot cleared it;
 * docs/official-source-review.md 1.1). Nothing in this file sets flags other than SKIP_CFA / dithering / swipe.
 * While <ctl>/sleep exists, updates are dropped (the Kindle screensaver is on screen).
 *
 * <shm> is a file of 2 pages of RGBX8888 (created here if it does not exist).
 *
 * Usage:
 *     veradroid-epd run  <shm> <fifo> <ctl> [--w 1272] [--h 1696] [--contrast 1.3] [--dither 3]
 *                        [--anim-mode 0..5] [--anim-dir 0..3] [--anim-steps 12] [--anim-min 60] [--rotate 0|90|180|270]
 *                        [--vw <visible width>] [--pwrdown <ms>] [--skip-cfa 0|1] [--pace 0|1] [--clean <ms>]
 *                        [--lightf 0..3] [--darken 0|1]
 *
 * Waveforms (checked against Amazon's GPL kernel sources, docs/official-source-review.md):
 *   MediaTek hwtcon (PW5/KT5/KT6/Scribe/PW6/Colorsoft, drivers/misc/mediatek/hwtcon_v2):
 *     DU(1) fast 2-level; GC16(2) with PARTIAL is turned by the driver into GC16_PARTIAL(10); GL16(3);
 *     REAGL = GLR16(4): the driver's own page-turn choice is GLR16 + UPDATE_MODE_FULL (hwtcon_extra_feature.c), and
 *     only FULL updates every pixel of the region with the ghost-cleaning waveform, so REAGL is always sent FULL here
 *     (it does not flash). AUTO(257) picks DU / GC16_PARTIAL / GL16 from the histograms and turns big regions
 *     (> 1/3 width and > 1/4 height) into GLR16 FULL. The swipe animation: at most 30 steps here (MTK_MAX_SWIPE: 60
 *     is the driver's limit, but beyond ~31 the dual-mode TCON runs out of LUTs and wedges), needs region width
 *     (left/right) or height (up/down) >= steps,
 *     is ignored in night mode and when the waveform file does not support it.
 *     Hardware dithering is only on/off (Y4, or Y1 for DU on PW6): --dither 1/2/3 all mean "on".
 *   --pwrdown <ms>: MXCFB_SET_PWRDOWN_DELAY (hwtcon and mxc_epdc). The driver default 0 powers the panel down after
 *     every update; a short delay saves the power-up sequence while updates come in bursts. The original value is read
 *     first and put back when we exit (the Kindle UI shares the panel). -1 = leave the driver alone (default).
 *
 * Rotation (docs/rotation.md): --w/--h are always the PANEL size. --vw is the visible width when --w is the framebuffer
 * stride (PW5 without FBInk: 1248 rows, 1236 visible); the rotation turns the picture inside the visible area. With
 * --rotate 90/270 the shared buffer holds an upright picture of the logical size H x VW (Android was started with that
 * size), with 180 it is W x H (logical columns >= VW are invisible, as at 0). Each page is turned into
 * panel-space gray while converting, so the diff, the dirty rectangles and the refreshes all stay in panel coordinates.
 * 90 = the picture is turned 90 degrees clockwise on the panel (its top is at the panel's right edge). Animation
 * directions (DIR / ANIM / --anim-dir, and the fixed modes 2..5) are given in the logical picture and turned here.
 *     veradroid-epd test                      draw a test pattern directly (no Android needed)
 *     veradroid-epd file <rgba-file> [--w W --h H]  draw a raw RGBA file
 *
 * Build (armhf, static):
 *     arm-linux-gnueabihf-gcc -O2 -static -pthread -march=armv7-a -mfpu=neon -I FBInk epd.c FBInk/Release/libfbink.a -lm -o veradroid-epd
 *     (-mfpu=neon turns on the NEON gray conversion; every supported Kindle has NEON. Without it the C loop is used.)
 */
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <math.h>
#include <pthread.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <linux/fb.h>
#include <sys/file.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <sys/resource.h>
#include <sys/select.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

#include "fbink.h"
#include "../vd_y8.h"
#ifdef FBINK_FOR_KOBO
#define STB_IMAGE_WRITE_IMPLEMENTATION
#define STBIW_WINDOWS_UTF8
#include "stb/stb_image_write.h"
#endif
#ifdef __ARM_NEON
#include <arm_neon.h>
#endif

static int W = 1272, H = 1696;
static int fbfd = -1;
static FBInkConfig cfg;
static uint8_t lut[256];
static uint8_t dither = 3;   /* 0 off, anything else on: the MTK / EPDC hardware has one algorithm per output depth (see the header) */
static volatile sig_atomic_t quit = 0;
static uint8_t *cur_y8 = NULL, *prev_y8 = NULL;   /* what we want / what is on the panel */
static int prev_valid = 0, last_page = 0;
static uint32_t last_fmt = VD_Y8_FMT_RGBX, last_seen_seq, last_submitted_seq;
static struct vd_y8_hdr *y8_hdr;
static int y8_fd = -1;
static int pend_y0 = -1, pend_y1 = 0;  /* panel rows of a deferred frame, still to be compared */
static int need_full = 1;                /* a frame was dropped, LUT changed, or we just started: re-convert every row */
static int LW = 1272, LH = 1696; /* logical (Android) size: W x H, or H x VW for 90 / 270 */
/* page 2 = <dir of shm>/fb2, a third picture that only hwcomposer.kindle writes (frames with a dim layer: SurfaceFlinger
   draws its own GLES veil into both framebuffer pages, see android/hwcomposer/hwc_kindle.c). Legacy 0.8.10 shipped that
   module with a bridge that read "P 2" as page 0: after the first dialog (阅读 / Legado's privacy dialog at its first
   start, the Wi-Fi password dialog) every frame went to page 2 and the panel kept page 0, a page with nothing but
   SurfaceFlinger's dim quad, until VeraDroid was restarted. Mapped when first named; one logical page (LW x LH x 4). */
static const uint8_t *fb2map = NULL;
static int fb2_fd = -1;
static char fb2path[600];
/* The host writes ctl/sleep as root; a symlink or a foreign file must never pause the bridge. */
static int sleep_active(const char *sleepf)
{
    struct stat st;
    return sleepf && sleepf[0] && lstat(sleepf, &st) == 0 && S_ISREG(st.st_mode) &&
        st.st_uid == 0 && st.st_nlink == 1;
}

static int fb2_ok(void)
{
    if (fb2map) return 1;
    if (!fb2path[0]) return 0;
    /* O_RDWR for fallocate(PUNCH_HOLE); mmap itself stays PROT_READ. O_NOFOLLOW plus the
       ownership checks below keep a planted symlink/file out. */
    int fd = open(fb2path, O_RDWR | O_NOFOLLOW | O_CLOEXEC);
    if (fd < 0) return 0;
    struct stat sb;
    void *m = MAP_FAILED;
    size_t pb = (size_t)LW * LH * 4;
    if (fstat(fd, &sb) == 0 && S_ISREG(sb.st_mode) && sb.st_nlink == 1 &&
        (sb.st_uid == 0 || sb.st_uid == 1000) && (sb.st_mode & 0002) == 0 &&
        (size_t)sb.st_size >= pb)
        m = mmap(NULL, pb, PROT_READ, MAP_SHARED, fd, 0);
    if (m == MAP_FAILED) { close(fd); return 0; }
    fb2_fd = fd;
    fb2map = m;
    return 1;
}
static size_t fb_map_sz = 0;
/* page 0 / 1 of the shared buffer (pages of pb bytes) or page 2 */
static const uint8_t *page_at(const uint8_t *shm, int page, size_t pb)
{
    if (page == 2 && fb2_ok()) return fb2map;
    size_t off = (size_t)(page & 1) * pb;
    if (fb_map_sz > 0 && off + pb > fb_map_sz) off = 0;
    return shm + off;
}
struct shared_frame {
    const uint8_t *pixels;
    uint32_t fmt, seq;
    int page;
};

static uint32_t shared_format(void)
{
    return y8_hdr ? __atomic_load_n(&y8_hdr->active_format, __ATOMIC_ACQUIRE) : VD_Y8_FMT_RGBX;
}

/* The transition lock covers RGBX reads, including Java's thumbnail sampler. */
static int lock_rgbx(short type)
{
    if (y8_fd < 0) return 1;
    struct flock lock = { .l_type = type, .l_whence = SEEK_SET, .l_len = 1 };
    return fcntl(y8_fd, F_SETLK, &lock) == 0;
}

static struct shared_frame pin_frame(const uint8_t *shm, uint32_t fmt, int page)
{
    struct shared_frame frame = { .fmt = fmt, .page = page };
    for (int attempt = 0; attempt < 3; attempt++) {
        if (shared_format() != VD_Y8_FMT_Y8) {
            if (!lock_rgbx(F_RDLCK)) continue;
            if (shared_format() == VD_Y8_FMT_Y8) { lock_rgbx(F_UNLCK); continue; }
            if (y8_hdr && (fmt == VD_Y8_FMT_Y8 || last_fmt == VD_Y8_FMT_Y8))
                page = __atomic_load_n(&y8_hdr->rgbx_page, __ATOMIC_RELAXED);
            frame = (struct shared_frame){ page_at(shm, page, (size_t)LW * LH * 4), VD_Y8_FMT_RGBX, 0, page };
            return frame;
        }
        const size_t slot_bytes = ((size_t)LW * LH + 4095) & ~(size_t)4095;
        if (__atomic_load_n(&y8_hdr->slot_bytes, __ATOMIC_RELAXED) != slot_bytes) break;
        uint32_t seq = __atomic_load_n(&y8_hdr->commit_seq, __ATOMIC_ACQUIRE);
        uint32_t slot = __atomic_load_n(&y8_hdr->commit_slot, __ATOMIC_RELAXED);
        if (!seq || slot >= 2) continue;
        /* Paired with the writer's reservation so either side sees a concurrent claim. */
        __atomic_store_n(&y8_hdr->reader_slot, slot, __ATOMIC_SEQ_CST);
        if (__atomic_load_n(&y8_hdr->writer_slot, __ATOMIC_SEQ_CST) != slot &&
            seq == __atomic_load_n(&y8_hdr->commit_seq, __ATOMIC_ACQUIRE) &&
            slot == __atomic_load_n(&y8_hdr->commit_slot, __ATOMIC_RELAXED) &&
            shared_format() == VD_Y8_FMT_Y8) {
            const uint8_t *pixels = (const uint8_t *)y8_hdr + VD_Y8_HEADER_BYTES +
                                    (size_t)slot * slot_bytes;
            return (struct shared_frame){ pixels, VD_Y8_FMT_Y8, seq, (int)slot };
        }
        __atomic_store_n(&y8_hdr->reader_slot, VD_Y8_SLOT_NONE, __ATOMIC_RELEASE);
    }
    return frame;
}

static void unpin_frame(struct shared_frame frame)
{
    if (!frame.pixels) return;
    if (frame.fmt == VD_Y8_FMT_Y8)
        __atomic_store_n(&y8_hdr->reader_slot, VD_Y8_SLOT_NONE, __ATOMIC_RELEASE);
    else lock_rgbx(F_UNLCK);
}

static double g_gamma = 1.3;
static int g_invert = 0;      /* 1: invert the picture (white on black) */
static int g_lightf = 0;      /* 浅色过滤 0 off, 1 weak, 2 medium, 3 strong: light pixels become pure white (build_lut) */
static int g_darken = 0;      /* 深色加深: 1 = darker curve for everything that is not filtered to white */
static int flash_every = 0;   /* full flashing refresh every N page flips, 0 = never by count */
static int flip_count = 0;
/* A "page flip" for the KFB_FLASH count is one burst of large changes, not one frame. Apps with a page-turn animation
   (多看: slide / cover, ~10 frames of >35 % change per turn), scrolling lists and loading pictures post several large
   frames per user action; counting each of them made the full flash come every page or two instead of every N pages
   (the owner's "多看刷新几乎一整页一闪一闪"). A large frame within flip_gap_ms of the previous large frame belongs to the same
   flip. FLIPGAP <ms> / --flip-gap changes it (0 = the old per-frame count). */
static int flip_gap_ms = 600;
static const int page_pct = 35;   /* a frame whose visible change covers this share of the screen is a page turn */
static long long last_big_ms = -100000;
/* When the count is reached, the flash is not sent at once in the middle of a burst (it would flash an in-between
   animation frame and the frames after it would be drawn over it without a flash again); the frame is held until the
   picture has been still for flash_quiet_ms (at most flash_max_ms after the flip began) and the settled picture flashes. */
static int flash_quiet_ms = 180, flash_max_ms = 1200;
static long long flash_t0 = 0;           /* when the flip that reached the count began */
static unsigned long n_flash = 0;   /* GC16 full flashes sent, for the log */
static long long last_draw_ms = 0;   /* when we last sent something to the panel */
static int settle_ms = 0;     /* merge frames: wait until no new frame came for this long (max 400 ms) before drawing, so scrolling / animations
                                 draw only the settled picture instead of every in-between frame */
static int ui_mode = 0;       /* 0 balanced (large: REAGL, small: DU), 1 best gray (GC16 always), 2 fastest (DU always),
                                 3 driver auto (WAVEFORM_MODE_AUTO: the driver picks from the histograms, like the Kindle UI) */
/* The driver accepts 1..60 steps (MAX_SWIPE_COUNT, hwtcon_v2/hal/hwtcon_pipeline_config.h; more -> EINVAL, update lost),
   but every step takes its own waveform LUT out of 63, and PW6 / Colorsoft run the TCON in dual mode (dts dual_mode = <1>,
   two LUTs per step). Measured on the pw6 emulators (real hwtcon_v2.ko): 30 steps fine, 40 and 50 steps run out of LUTs,
   hwtcon_core_get_free_lut times out (5 s) and the driver stays wedged - every later update takes 5 s - until a reboot.
   So never more than 30. */
#define MTK_MAX_SWIPE 30
static int pwrdown_ms = -1;   /* --pwrdown / PWRDOWN: panel power-down delay to set, -1 = do not touch */
static int pwrdown_orig = 0, pwrdown_saved = 0;
static int no_reagl = 0;      /* i.MX EPDC with a 4-bit waveform file: REAGL does not exist, the driver runs GL16_FAST instead and
                                 logs an error for every update (mxc_epdc_fb.c, "REAGL waveform update specified without valid
                                 REAGL waveform file"), so ask for GL16 directly */
/* Kindle MTK 硬件滑动动画：整页变化时让控制器把新画面滑进来（和 Kindle 原生翻页同一套 P2SW/REAGL），而不是整屏闪一下。
   anim_mode: 0 关，1 跟随 DIR/手势，2 左，3 右，4 上，5 下；变化面积超过 anim_min_pct% 才动画。 */
static int anim_mode = 1;
static int anim_dir = 2;       /* MTK_SWIPE_DIR_LEFT */
static int anim_steps = 12;
static int anim_min_pct = 60;
static int anim_next = 0;
/* Reading-page-only gate for KFB_ANIM_MODE (page-turn animation):
   HostService sends "READER 1" while a reading Activity is in front, and "READER 0" for all other screens
   (home, settings, bookshelf, panel, app switch). We also require a fresh page-turn DIR (0..3) received AFTER
   entering the reader (within 2500 ms) so opening/closing a book or dismissing an overlay never animates. */
static int g_reader_mode = 0;
static long long g_reader_enter_ms = 0;
static long long g_last_dir_ms = 0;
/* SWIPE <dir> <steps> (VeraHome 方块风格的换页 / 设置单动画): one shot, its own direction and step count. It does not touch
   anim_dir / anim_steps (the user's ANIM settings for normal page turns) and it works even when ANIM is off. */
static int once_dir = -1, once_steps = 0;
static long long once_until = 0;    /* a SWIPE that no frame followed within 800 ms is dropped (it must not animate some later change) */
static int swipe_steps = 12;   /* step count of the swipe being sent (anim_steps, or once_steps for a SWIPE one-shot) */
static int g_rot = 0;          /* 0 / 90 / 180 / 270, see the header */
static int VW = 0;             /* visible panel width (<= W), 0 = W */

/* MTK swipe directions 0 down 1 up 2 left 3 right, given in the logical picture -> on the panel */
static int rot_dir(int dir)
{
    static const int r90[4] = { 2, 3, 1, 0 }, r180[4] = { 1, 0, 3, 2 }, r270[4] = { 3, 2, 0, 1 };
    if (dir < 0 || dir > 3) return dir;
    switch (g_rot) {
    case 90:  return r90[dir];
    case 180: return r180[dir];
    case 270: return r270[dir];
    default:  return dir;
    }
}
/* Small first changes are held back briefly. A tap first repaints the pressed button (a tiny change) and, 100-300 ms later,
   the whole new page. Sending the tiny change at once costs twice: the panel is busy with it when the page arrives (the
   overlapping update has to wait for it), and the user sees two refreshes. So a change smaller than hold_pct of the screen
   waits up to hold_ms for a following frame; if one comes, only the newer picture is drawn. 0 = off (old behaviour). */
static int hold_ms = 70;
static int hold_pct = 3;
/* KFB_FLASH counts page turns of the content, not every large change. 0.96 report (阅读 / Legado settings, a WebDav
   account dialog with VeraIME): the keyboard showing / hiding (the bottom ~45 % of the screen, and the app relayouting
   above it) and dialogs opening / closing were counted as pages, so with a reader profile (KFB_FLASH=6) every third
   dialog or keyboard ended in a full black flash, also while typing. A page turn changes the content from near the
   top to near the bottom over most of the width, in rows that cover at least half the height; a keyboard starts
   half-way down, a dialog sits in the middle, a reader's toolbars are a band at the top and one at the bottom. While a
   HINT window is open (VeraIME sends one when the keyboard goes, VeraHome when its panel opens / closes) nothing is
   counted either. */
static long long hint_until;
static long long noflip_until = 0;   /* NOFLIP <ms>: VeraIME's keyboard is coming up */
static long long now_ms(void);
static int page_like(int x0, int y0, int x1, int y1, int rows)
{
    long long t = now_ms();
    if ((hint_until && t < hint_until) || t < noflip_until) return 0;
    return y0 <= H * 15 / 100 && y1 >= H * 85 / 100 && (long)(x1 - x0) * 4 >= (long)W * 3 && rows * 2 >= H;
}
static int pace = 0;          /* PACE: follow the panel (see the header) */
static int clean_ms = 0;      /* CLEAN: 16-gray clean-up after fast refreshes, 0 = off */
static int cl_x0, cl_y0, cl_x1, cl_y1, cl_valid = 0;   /* panel area last drawn with DU and not cleaned yet */
static long long cl_last = 0;
static int g_cleaning = 0;
/* REAGL <pct> / --reagl-min: in the balanced mode a frame whose changed area is at least this share of the screen is drawn
   with REAGL (16 grays, cleans ghosts, 205 ms on a PW6) instead of DU (2 levels, 134 ms, leaves the old picture shining
   through when it replaces text: the "ghost under the pulled-down panel"). 85 = the old rule (only near-full-screen changes). */
static int reagl_min = 35;
static int burst_du_ms = 0;   /* SCROLLDU <ms>: DU while large frames keep coming, 16-gray pass <ms> after (0 = off) */
static int burst_dirty = 0;
static int g_burst = 0;
static int img_gray_pct = 0;  /* IMG <pct>: in 均衡 mode, small mid-gray picture regions use GL16 instead of DU (0 = off) */
/* HINT <ms> <pct>: for the next <ms>, frames that change at least <pct> % of the screen use REAGL (one shot, from VeraHome when
   its pull-down panel opens / closes: the panel covers ~60 % of the screen, under the default 85 % rule it went out as DU and the
   page underneath shone through). Page turns outside the window keep the normal rule. */
static int hint_pct = 0;
static int frame_big = 0;
static unsigned long n_sent = 0;   /* refreshes sent to the panel */
static const char *timing_flag = NULL;   /* when this file exists, wait for the panel after each refresh and log how long it took */
static int g_tlog = 0;                   /* cached once per main-loop turn / FIFO batch */
/* Picture quality pass (QPASS <ms>, --qpass; 0 = off, default 300). A picture that loads in steps (微信读书 covers and
   illustrations: placeholder, then the picture, in 2-4 overlapping refreshes 70-170 ms apart, each sent while the previous
   one is still running on the panel), or that went out 1-bit (DU in 均衡, the driver's AUTO choice, a swipe), stayed
   half drawn / ghosted on the panel until the next page-count flash (KPW5 report, 0.96): the partial waveforms only drive
   the pixels whose value changed, so nothing ever repaints the pixels the colliding updates left behind. Now every
   refresh that is not already a full-quality update (REAGL / GC16 FULL) remembers the part of it that holds a picture
   (32x32 tiles that are mostly mid-gray, img_box). When that part got a 1-bit / animated refresh, a refresh sent
   while an earlier one of the same pixels was still running (collision), or two or more refreshes that overlap without
   one covering the other (a picture drawn in bands), it gets one REAGL (FULL: every pixel driven, no flash; GL16 FULL on 4-bit i.MX panels) of
   what is on the panel once no frame came for <ms> and the panel is idle. Text (no picture tiles) and page turns that
   already went out as REAGL never get it. */
static int qpass_ms = 300;
static int qp_x0, qp_y0, qp_x1, qp_y1, qp_valid = 0, qp_n = 0, qp_lowq = 0;
static long long qp_last = 0, qp_done = -100000;
static unsigned long n_qpass = 0;
/* at most one pass per qp_gap_ms: an app that animates without end (晋江's first-start guide, a loading spinner next to
   a picture) pauses for more than qpass_ms between its loops, and a pass every pause would only add refreshes */
#define QP_GAP_MS 2000
static int g_no_hwdither = 0; /* Zelda (Oasis 2 / 3): HW dithering blacks out the update, see open_fb */
/* Touch scroll mode (SCROLL from veradroid-input, SCROLLDELAY, SCROLLSTYLE, SCROLLWFM; the Onyx Boox way, docs/boox-host.md,
   adapted to the i.MX EPDC in docs/legacy-perf.md). veradroid-input knows when a single finger that Android gets is
   dragging: it sends SCROLL 1 once the finger moved past the touch slop and SCROLL 0 when it goes up. While the finger
   drags - and while the fling that follows keeps sending frames (gaps < SCROLL_FLING_GAP, up to SCROLL_FLING_MAX after
   the lift) - every frame goes out at once with the scroll waveform: no small-change hold, no settle wait, no page
   counting; its strips are one update (one MXCFB_SEND_UPDATE: on the i.MX EPDC the second update of a frame waits for the
   first). One scroll update is in flight at a time: a frame that comes while it runs is kept back, and the newest
   picture goes out as soon as the panel reports it done (the waiter thread wakes the loop), so the panel never queues
   stale frames and the picture follows the finger at the panel's own speed. The scroll waveform is A2 on i.MX
   (MXCFB A2: 1-bit, ~half the time of DU; FBInk sends it with EPDC_FLAG_FORCE_MONOCHROME, so the EPDC thresholds it
   itself and no hardware dithering is asked for; the 3.0 kernels fall back to DU when the waveform file has no A2 mode,
   mxc_epdc_fb.c). scroll_delay_ms after the last scroll frame the area drawn that way gets one full-quality refresh
   (REAGL FULL, GL16 FULL on 4-bit panels: every pixel driven, no flash), which also takes the panel out of A2. A drag
   during which the app drew nothing leaves scroll mode at the lift, so the page turn that follows keeps its normal
   waveform. Style 2 (per app, opt-in): nothing is drawn during the drag, the newest picture goes out once after it. */
static int scroll_delay_ms = 500;    /* 0 = SCROLL hints are ignored */
static int scroll_style = 1;
static int scroll_a2 = 1;            /* SCROLLWFM: 1 = A2, 0 = DU */
/* SCROLLPWR <ms>, --scroll-pwr: the Kindle's mxc_epdc driver starts with pwrdown_delay 0 (mxc_epdc_fb.c / mxc_epdc_v2_fb.c:
   the panel supply is switched off after every update and powered up again for the next one). While a touch scroll
   sends an A2 update every ~120 ms that power cycle is paid per frame. During a scroll the delay is set to this value
   and put back (the original, or --pwrdown) once the scroll cleanup went out. 0 = never touched. MediaTek: not used. */
static int scroll_pwr_ms = 500, scroll_pwr_set = 0;
static int scroll_on = 0, scroll_frames = 0, scroll_dirty = 0, g_scroll = 0, scroll_raw_y8 = 0;
static long long scroll_t_on = 0, scroll_t_off = 0, scroll_last = 0;
static unsigned long n_scroll_frames = 0, n_scroll_clean = 0, n_scroll_held = 0, n_scroll_paced = 0;
#define SCROLL_FLING_GAP 400
#define SCROLL_FLING_MAX 3000
#define SCROLL_MAX_DRAG 30000        /* a lost SCROLL 0 (input front end restarted) does not leave the mode on for good */
#define SCROLL_NOFLASH_MS 1200       /* suppress false GC16/GCK16 black flashes during post-scroll settle; REAGL/GLKW16 cleanup handles it */
static long long burst_last_ms = -100000;
static int scroll_recent(long long t)
{
    if (scroll_on) return 1;
    if (scroll_frames && ((t - scroll_last < SCROLL_NOFLASH_MS) || (t - scroll_t_off < SCROLL_NOFLASH_MS))) return 1;
    if (t - burst_last_ms < SCROLL_NOFLASH_MS) return 1;
    return 0;
}
static int gc_every = 0, gc_count = 0;   /* GCN: full flash after this many non-page refreshes (0 = off) */
static unsigned long n_gcn = 0, n_newwin = 0;
static long long newwin_until = 0;        /* NEWWIN: the first large frame before this time is a full flash */
static int mono_level = 0;           /* MONO: DU refreshes thresholded at this gray level (0 = off) */
static int max_defer_ms = 1200;      /* MAXDEFER */
static int flip_input_ms = 1000, flip_count_on = 1;   /* FLIPINPUT / FLIPCOUNT */
static long long last_input_ms = -100000;
static int scroll_active(long long t)
{
    if (scroll_delay_ms <= 0) return 0;
    if (scroll_on) {
        if (t - scroll_t_on < SCROLL_MAX_DRAG) return 1;
        scroll_on = 0; scroll_t_off = t;
    }
    if (!scroll_frames || t - scroll_t_off >= SCROLL_FLING_MAX) return 0;
    long long ref = scroll_last > scroll_t_off ? scroll_last : scroll_t_off;
    return t - ref < SCROLL_FLING_GAP;
}
static int g_is_mtk = 0;      /* swipe animation is a MediaTek hwtcon feature; i.MX EPDC (PW2/PW3/PW4) has none */
static int g_rawmtk = 0;      /* MTK hwtcon panel FBInk does not know (e.g. Scribe with an unknown serial code): FBInk would send
                                  i.MX ioctls (dmesg "HWTCON ERR err cmd", nothing refreshes), so we refresh with the MTK ioctl ourselves */
static unsigned long n_err = 0;    /* refreshes the driver refused (logged, never silent) */
static int g_cfa = 0;         /* Colorsoft (MTK + CFA color panel, 32bpp): we send the refresh ourselves with EPDC_FLAG_SKIP_CFA */
static int last_swipe_dir = 0;
static int g_color = 0;       /* MTK color panel (Colorsoft): REAGL is GLRC16 there (GLR16 without SKIP_CFA logs an error per update) */
static int skip_cfa = 0;      /* --skip-cfa 1: experimental, off by default. On the cs-5192 emulator it removed the per-REAGL dmesg
                                 error but small refreshes took ~160 ms instead of ~60 ms (emulated MDP; real panel unknown) */
static int g_dark_page = 0;   /* Kobo updates this from the frame's dark pixel share */
#ifdef FBINK_FOR_KOBO
/* Kobo Mk.9+ (Libra 2) KOReader-style night mode (Eclipse waveforms GLKW16/GCK16) & ghosting control:
   - g_has_eclipse: detected at startup from FBInk has_eclipse_wfm + kernel waveform_mode_{gck16,glkw16}
   - g_dark_page: auto-detected from current frame dark pixel share (hysteresis >=65% enter, <=45% exit),
     covering both system KFB_INVERT=1 and app-native dark themes (e.g. WeRead night mode) without inverting images
   - g_dark_crush: crushes OLED dark-gray backgrounds (<=36, e.g. #121212..#242424) to pure black 0 and mildly lifts
     text contrast in dark mode so GLKW16 ("from black to any") stays uniform and ghost-free
   - prev_has_heavy / cur_has_heavy: detects large illustrations or heavy dark blocks so leaving them triggers one
     automatic full flash (GC16 in light mode, GCK16 in dark mode) when flash_every > 0
   - coll_dirty: queues one quiet cleanup pass when EPDC hardware collisions happen on non-picture (text/popup) regions */
static int g_has_eclipse = 0;
static int g_eclipse_en = 1;
static int g_heavy_flash_en = 1;
static int g_img_dither = 1;       /* KFB_IMG_DITHER: tile-level 4x4 Bayer ordered dither for grayscale images only */
static int sp_valid = 0, sp_x0 = 0, sp_y0 = 0, sp_w = 0, sp_h = 0, sp_hits = 0;
static long long sp_last_ms = 0, sp_drawn_ms = 0;
static unsigned long n_spinner_skip = 0;
static int g_dark_known = 0;
static int g_dark_crush = 36;
static uint8_t dark_lut[256];
static int prev_has_heavy = 0;
static int cur_has_heavy = 0;
static long long last_heavy_flash = -100000;
static unsigned long n_heavy_flash = 0, n_dark_trans = 0, n_coll_clean = 0;
static int coll_dirty = 0;
static int coll_clean_ms = 350;

static void build_dark_lut(void)
{
    int c = g_dark_crush;
    if (c < 0) c = 0;
    if (c > 80) c = 80;
    double span = 255.0 - (double)c;
    for (int i = 0; i < 256; i++) {
        if (i <= c) dark_lut[i] = 0;
        else {
            double v = pow((double)(i - c) / span, 0.72) * 255.0 + 0.5;
            dark_lut[i] = v >= 255.0 ? 255 : (uint8_t)v;
        }
    }
    need_full = 1;
}

/* Sample cur_y8 on a 16x16 grid (<0.05 ms on Cortex-A9) to classify dark background, heavy image/dark coverage,
   and whether the content area (below the 64px status bar) has any visible non-black content (filters empty
   all-black Android Activity transition surfaces). */
static uint8_t y8_analysis_pixel(const uint8_t *src, int x, int y);
static void kobo_analyze_frame(const uint8_t *y8, const uint8_t *raw, int *out_dark_pct, int *out_mid_pct, int *out_body_vis)
{
    long n = 0, dark = 0, mid = 0, bvis = 0;
    for (int y = 8; y < H; y += 16) {
        const uint8_t *row = y8 + (size_t)y * W;
        for (int x = 8; x < W; x += 16) {
            uint8_t v = raw ? y8_analysis_pixel(raw, x, y) : row[x];
            n++;
            if (v <= 64) dark++;
            if (v >= 40 && v <= 215) mid++;
            if (y >= 64 && v > 24) bvis++;
        }
    }
    *out_dark_pct = n ? (int)(dark * 100 / n) : 0;
    *out_mid_pct = n ? (int)(mid * 100 / n) : 0;
    *out_body_vis = (int)bvis;
}

/* Tile-level 4x4 Bayer ordered dithering for grayscale illustrations/covers only (pure text tiles stay untouched).
   Reuses a persistent scratch buffer (no per-frame 2.1 MB malloc/munmap page-fault churn on Cortex-A9).
   Returns pointer to persistent buffer if >=1 image tile was dithered, or NULL if the region is pure text/UI. */
static uint8_t *kobo_smart_img_dither(const uint8_t *buf, int x, int y, int w, int h)
{
    static const int8_t bayer4[4][4] = {
        { -8,  0, -6,  2 },
        {  4, -4,  6, -2 },
        { -5,  3, -7,  1 },
        {  7, -1,  5, -3 }
    };
    static uint8_t *dither_buf = NULL;
    static size_t dither_cap = 0;
    uint8_t *out = NULL;
    for (int ty = 0; ty < h; ty += 32) {
        int th = (ty + 32 <= h) ? 32 : (h - ty);
        for (int tx = 0; tx < w; tx += 32) {
            int tw = (tx + 32 <= w) ? 32 : (w - tx);
            int mid = 0, samp = 0;
            for (int dy = 1; dy < th; dy += 2) {
                const uint8_t *row = buf + (size_t)(ty + dy) * w + tx;
                for (int dx = 1; dx < tw; dx += 2) {
                    uint8_t v = row[dx];
                    samp++;
                    if (v >= 36 && v <= 220) mid++;
                }
            }
            if (samp == 0 || mid * 100 < samp * 25) continue;
            if (!out) {
                size_t need = (size_t)w * (size_t)h;
                if (need > dither_cap) {
                    uint8_t *nb = realloc(dither_buf, need);
                    if (!nb) return NULL;
                    dither_buf = nb;
                    dither_cap = need;
                }
                out = dither_buf;
                memcpy(out, buf, need);
            }
            for (int dy = 0; dy < th; dy++) {
                uint8_t *row = out + (size_t)(ty + dy) * w + tx;
                const int8_t *br = bayer4[(y + ty + dy) & 3];
                for (int dx = 0; dx < tw; dx++) {
                    int v = row[dx];
                    if (v >= 16 && v <= 239) {
                        v += br[(x + tx + dx) & 3];
                        if (v < 0) v = 0;
                        else if (v > 255) v = 255;
                        row[dx] = (uint8_t)v;
                    }
                }
            }
        }
    }
    return out;
}
static void kobo_polish_dark_y8(uint8_t *y8, size_t n)
{
    for (size_t i = 0; i < n; i++) y8[i] = dark_lut[y8[i]];
}

/* Detect toolbar / TOC drawer / popup dismiss returning to a clean reading background:
   samples cur_y8 vs prev_y8 on a 4x4 (or 8x8 for large areas) grid (<0.08 ms). Returns 1 when >=88%
   of the region is now clean page background and >=2% more of the previous region was non-background
   UI/icons/borders/scrim (catches minimalist thin-line e-ink toolbars as well as full drawers). */
static int kobo_is_overlay_dismiss(int x0, int y0, int x1, int y1)
{
    long area = (long)(x1 - x0) * (y1 - y0);
    if (area < (long)W * H * 2 / 100 || area >= (long)W * H * 85 / 100) return 0;
    int step = (area < (long)W * H * 20 / 100) ? 4 : 8;
    long n = 0, cur_bg = 0, prev_nonbg = 0, cur_nonbg = 0;
    for (int y = y0 + step / 2; y < y1; y += step) {
        const uint8_t *cr = cur_y8 + (size_t)y * W;
        const uint8_t *pr = prev_y8 + (size_t)y * W;
        for (int x = x0 + step / 2; x < x1; x += step) {
            uint8_t cv = cr[x], pv = pr[x];
            n++;
            if (g_dark_page) {
                if (cv <= 24) cur_bg++; else cur_nonbg++;
                if (pv > 24) prev_nonbg++;
            } else {
                if (cv >= 236) cur_bg++; else cur_nonbg++;
                if (pv < 236) prev_nonbg++;
            }
        }
    }
    if (n < 64) return 0;
    return (cur_bg * 100 >= n * 88) && ((prev_nonbg - cur_nonbg) * 100 >= n * 2);
}
#endif

/* A 16-gray clean-up is configured or due: CLEAN, a burst of DU frames, Kobo collision repair, or the
   fastest/A2 mode (ui_mode == 2), where every frame is DU and small text/widget updates would otherwise stay
   noisy until the next full refresh. */
static inline int clean_active(void)
{
    return clean_ms > 0 || burst_dirty || ui_mode == 2
#ifdef FBINK_FOR_KOBO
           || coll_dirty
#endif
        ;
}
static inline int clean_delay_ms(void)
{
    if (clean_ms > 0) return clean_ms;
    if (burst_dirty && burst_du_ms > 0) return burst_du_ms;
#ifdef FBINK_FOR_KOBO
    if (coll_dirty) return coll_clean_ms;
#endif
    return ui_mode == 2 ? 1200 : burst_du_ms;
}

static int refresh_cfa(int x, int y, int w, int h, const FBInkConfig *c);

static int maybe_animate(FBInkConfig *c, int w, int h, int flash)
{
    int one = anim_next, od = once_dir, os = once_steps;
    anim_next = 0; once_dir = -1;
#ifdef FBINK_FOR_KOBO
    if (flash) return 0;
    if (one && od >= 0) {
        if (os < 4) os = 4;
        if (os > 16) os = 16;
        if (w < os * 16 || h < os * 16) return 0;
        int d1 = rot_dir(od);
        last_swipe_dir = d1; swipe_steps = os;
        c->is_flashing = false;
        fprintf(stderr, "epd: kobo wipe once dir=%d steps=%d\n", d1, os);
        return 1;
    }
    if (anim_mode == 0 || !one) return 0;
    int st = anim_steps;
    if (st < 4) st = 4;
    if (st > 16) st = 16;
    if (w < st * 16 || h < st * 16) return 0;
    swipe_steps = st;
    int dir = anim_dir;
    switch (anim_mode) {
    case 2: dir = 2; break;   /* left (next page: right -> left) */
    case 3: dir = 3; break;   /* right (prev page: left -> right) */
    case 4: dir = 1; break;   /* up (bottom -> top) */
    case 5: dir = 0; break;   /* down (top -> bottom) */
    default: break;           /* 1: follow DIR from veradroid-input (touch & page keys) */
    }
    dir = rot_dir(dir);
    last_swipe_dir = dir;
    c->is_flashing = false;
    fprintf(stderr, "epd: kobo wipe mode=%d dir=%d steps=%d\n", anim_mode, dir, st);
    return 1;
#else
    if (flash || !g_is_mtk) return 0;
    if (one && od >= 0) {
        /* SWIPE one-shot: its own direction / steps, independent of the ANIM settings */
        if (os < 1) os = 1;
        if (os > MTK_MAX_SWIPE) os = MTK_MAX_SWIPE;
        if (w < os || h < os) return 0;
        int d1 = rot_dir(od);
        if (fbink_mtk_set_swipe_data((MTK_SWIPE_DIRECTION_INDEX_T)d1, (uint8_t)os) != EXIT_SUCCESS) return 0;
        last_swipe_dir = d1; swipe_steps = os;
        c->is_animated = true;
        c->is_flashing = false;
        fprintf(stderr, "epd: swipe once dir=%d steps=%d\n", d1, os);
        return 1;
    }
    if (anim_mode == 0 || !one) return 0;
    if (anim_steps < 1) anim_steps = 1;
    if (anim_steps > MTK_MAX_SWIPE) anim_steps = MTK_MAX_SWIPE;
    if (w < anim_steps || h < anim_steps) return 0;
    swipe_steps = anim_steps;
    int dir = anim_dir;
    switch (anim_mode) {
    case 2: dir = 2; break;   /* left */
    case 3: dir = 3; break;   /* right */
    case 4: dir = 1; break;   /* up */
    case 5: dir = 0; break;   /* down */
    default: break;           /* 1: follow DIR from the touch daemon */
    }
    dir = rot_dir(dir);
    if (fbink_mtk_set_swipe_data((MTK_SWIPE_DIRECTION_INDEX_T)dir, (uint8_t)anim_steps) != EXIT_SUCCESS) return 0;
    last_swipe_dir = dir;
    c->is_animated = true;
    c->is_flashing = false;      /* FBInk sends a swipe as AUTO + PARTIAL; the driver turns it into GLR16 itself */
    fprintf(stderr, "epd: swipe mode=%d dir=%d steps=%d\n", anim_mode, dir, anim_steps);
    return 1;
#endif
}

#ifdef FBINK_FOR_KOBO
/* Koboweread-inspired disjoint strip-wipe page-turn animation for Kobo i.MX6 SLL EPDC v2.
   Reveals the new page across N 16px-aligned disjoint strips (~180 ms total) while untouched
   strips keep the old page visible on the e-ink glass. dir: 2=left (R->L), 3=right (L->R),
   1=up (B->T), 0=down (T->B). Falls back to single-shot refresh on error. */
static struct {
    int active, x, y, w, h, dir, steps, next, step_ms;
    int has_picture, holding;
    long long start, deadline, last_submit;
    FBInkConfig config;
    uint8_t *target, *picture, *scratch;
    size_t target_cap, picture_cap, scratch_cap;
} wipe;

#endif

static void on_sig(int s) { (void)s; quit = 1; }

/* 浅色过滤 thresholds, on the source luma (before the contrast curve, so a level means the same background colours at
   every contrast): weak catches near-white page tints and separators (#EBEBEB and lighter, beige #F5F0E6), medium the
   usual light grey backgrounds, dim layers and the light green "eye care" tint (#DCDCDC, #C7EDCC = luma 222 and
   lighter), strong also mid-light greys (#C8C8C8).
   Everything at or above the threshold becomes 255. 255 is a level of every output depth (Y4: 15, Y1: 1), so the
   hardware dithering adds nothing there: the filtered areas are flat white, their diffs vanish and they stop counting
   towards the "large change" that picks REAGL / the KFB_FLASH page count. */
static const int lightf_t[4] = { 256, 235, 220, 200 };
#define DARKEN_MAX_EXP 2.5
#define LIGHTF_EDGE 24
static int lf_on = 0;                      /* light filter applied by neighbor-aware lightf_pass, not LUT */
static uint8_t lf_ct = 255, lf_cd = 255;   /* curve values of threshold and threshold - LIGHTF_EDGE (pre-invert) */
static int lut_is_id = 0;                  /* 1 when lut[i] == i for all i (skip second-pass LUT in NEON) */

static void build_lut(double gamma)
{
    if (!isfinite(gamma)) gamma = 1.0;   /* NaN / inf from a bad SET or CLI argument must never reach pow() */
    if (gamma < 1.0) gamma = 1.0;
    if (gamma > 2.5) gamma = 2.5;
    if (g_lightf < 0 || g_lightf > 3) g_lightf = 0;
    /* Cap combined exponent (contrast * darken) at DARKEN_MAX_EXP so glyph anti-aliased ramps stay smooth. */
    double e = gamma * (g_darken ? 1.8 : 1.0);
    if (e > DARKEN_MAX_EXP) e = DARKEN_MAX_EXP;
    for (int i = 0; i < 256; i++)
        lut[i] = (uint8_t)(pow(i / 255.0, e) * 255.0 + 0.5);
    int t = lightf_t[g_lightf];
    lf_on = t <= 255;
    if (lf_on) { lf_ct = lut[t]; lf_cd = lut[t - LIGHTF_EDGE]; }
    if (g_invert)
        for (int i = 0; i < 256; i++) lut[i] = (uint8_t)(255 - lut[i]);
    int id = 1;
    for (int i = 0; i < 256; i++) if (lut[i] != (uint8_t)i) { id = 0; break; }
    lut_is_id = id;
    need_full = 1;
}

/* Neighbor-aware light filter on converted Y8 rows y0..y1: only bleaches light pixels whose 4-neighbors
   are all >= (threshold - LIGHTF_EDGE), preserving anti-aliased glyph edges next to dark strokes. */
static void lightf_row(uint8_t *r, const uint8_t *up, const uint8_t *dn, int w)
{
    const uint8_t m = g_invert ? 0xFF : 0;
    const uint8_t ct = lf_ct, cd = lf_cd, white = (uint8_t)(255 ^ m);
#ifdef __ARM_NEON
    const uint8x16_t vm = vdupq_n_u8(m), vct = vdupq_n_u8(ct), vcd = vdupq_n_u8(cd), vw = vdupq_n_u8(white), v255 = vdupq_n_u8(255);
#endif
#define LF_PIX(x) do { uint8_t u_ = r[x] ^ m;                                                                      \
        if (u_ >= ct && u_ != 255 &&                                                                           \
            !(((x) > 0 && (uint8_t)(r[(x) - 1] ^ m) < cd) || ((x) + 1 < w && (uint8_t)(r[(x) + 1] ^ m) < cd) ||   \
              (up && (uint8_t)(up[x] ^ m) < cd) || (dn && (uint8_t)(dn[x] ^ m) < cd)))                        \
            r[x] = white;                                                                                      \
    } while (0)
    int x = 0;
    LF_PIX(0);
    x = 1;
#ifdef __ARM_NEON
    for (; x + 17 <= w; x += 16) {
        uint8x16_t c = vld1q_u8(r + x), u = veorq_u8(c, vm);
        uint8x16_t cand = vbicq_u8(vcgeq_u8(u, vct), vceqq_u8(u, v255));
        uint64x2_t t = vreinterpretq_u64_u8(cand);
        if (!(vgetq_lane_u64(t, 0) | vgetq_lane_u64(t, 1))) continue;
        uint8x16_t dk = vorrq_u8(vcltq_u8(veorq_u8(vld1q_u8(r + x - 1), vm), vcd), vcltq_u8(veorq_u8(vld1q_u8(r + x + 1), vm), vcd));
        if (up) dk = vorrq_u8(dk, vcltq_u8(veorq_u8(vld1q_u8(up + x), vm), vcd));
        if (dn) dk = vorrq_u8(dk, vcltq_u8(veorq_u8(vld1q_u8(dn + x), vm), vcd));
        vst1q_u8(r + x, vbslq_u8(vbicq_u8(cand, dk), vw, c));
    }
#endif
    for (; x < w; x++) LF_PIX(x);
#undef LF_PIX
}

static void lightf_pass(uint8_t *img, int stride, int w, int h, int y0, int y1)
{
    if (!lf_on || w <= 0) return;
    if (y0 < 0) y0 = 0;
    if (y1 > h) y1 = h;
    for (int y = y0; y < y1; y++) {
        uint8_t *r = img + (size_t)y * stride;
        lightf_row(r, y > 0 ? r - stride : NULL, y + 1 < h ? r + stride : NULL, w);
    }
}

#ifdef FBINK_FOR_KOBO
static uint8_t y8_panel_pixel(const uint8_t *src, int x, int y)
{
    if (!g_rot) return lut[src[(size_t)y * LW + x]];
    if (x >= VW) return 255;
    if (g_rot == 180) return lut[src[(size_t)(H - 1 - y) * LW + VW - 1 - x]];
    if (g_rot == 90) return lut[src[(size_t)(VW - 1 - x) * LW + y]];
    return lut[src[(size_t)x * LW + H - 1 - y]];
}

#endif

static void y8_lut_row(const uint8_t *src, uint8_t *dst, int y)
{
    if (!g_rot) {
        const uint8_t *row = src + (size_t)y * LW;
        for (int x = 0; x < W; x++) dst[x] = lut[row[x]];
    } else {
        const uint8_t *row = src + (size_t)(H - 1 - y) * LW;
        for (int x = 0; x < VW; x++) dst[x] = lut[row[VW - 1 - x]];
        memset(dst + VW, 255, W - VW);
    }
}

/* Transpose a panel rectangle in 8x8 tiles. dst starts at (x0, y0). */
static void transpose_y8(const uint8_t *src, uint8_t *dst, int stride, int x0, int x1, int y0, int y1)
{
    int right = x1 < VW ? x1 : VW;
    for (int y = y0; y < y1; y += 8) {
        int ye = y + 8 < y1 ? y + 8 : y1;
        for (int x = x0; x < right; x += 8) {
            int xe = x + 8 < right ? x + 8 : right;
            for (int px = x; px < xe; px++) {
                const uint8_t *row = src + (size_t)(g_rot == 90 ? VW - 1 - px : px) * LW;
                uint8_t *out = dst + (size_t)(y - y0) * stride + px - x0;
                for (int py = y; py < ye; py++)
                    out[(size_t)(py - y) * stride] = lut[row[g_rot == 90 ? py : H - 1 - py]];
            }
        }
    }
    if (right < x1) {
        int pad = right > x0 ? right : x0;
        for (int y = y0; y < y1; y++)
            memset(dst + (size_t)(y - y0) * stride + pad - x0, 255, x1 - pad);
    }
}

/* Convert only the affected output columns. Supply raw neighbors around each tile band
   so filtering never reads previously filtered or dark-polished pixels. */
static void conv_y8_columns(const uint8_t *src, uint8_t *dst, int x0, int x1)
{
    if (!lf_on || (x0 == 0 && x1 == W)) {
        transpose_y8(src, dst + x0, W, x0, x1, 0, H);
        if (lf_on) lightf_pass(dst, W, W, H, 0, H);
        return;
    }
    int left = x0 > 0 ? x0 - 1 : x0;
    int right = x1 < W ? x1 + 1 : x1;
    int span = right - left;
    uint8_t tile[10][span];
    for (int y = 0; y < H; y += 8) {
        int end = y + 8 < H ? y + 8 : H;
        int top = y > 0 ? y - 1 : y;
        int bottom = end < H ? end + 1 : end;
        transpose_y8(src, &tile[0][0], span, left, right, top, bottom);
        lightf_pass(&tile[0][0], span, span, bottom - top, y - top, end - top);
        for (int py = y; py < end; py++)
            memcpy(dst + (size_t)py * W + x0, tile[py - top] + x0 - left, x1 - x0);
    }
}

static void conv_y8_rows_to(const uint8_t *src, uint8_t *dst, int fy0, int fy1)
{
    if (fy1 <= fy0) return;
    if (g_rot == 90 || g_rot == 270) {
        conv_y8_columns(src, dst, 0, W);
    } else if (!g_rot && lut_is_id && !lf_on) {
        memcpy(dst + (size_t)fy0 * W, src + (size_t)fy0 * LW, (size_t)(fy1 - fy0) * W);
    } else if (!lf_on) {
        for (int y = fy0; y < fy1; y++) y8_lut_row(src, dst + (size_t)y * W, y);
    } else {
        /* Neighbors come from this complete commit, even just outside the dirty rows.
           Keep three LUT rows so the halo never comes from previously polished pixels. */
        uint8_t rows[3][W];
        if (fy0 > 0) y8_lut_row(src, rows[(fy0 - 1) % 3], fy0 - 1);
        y8_lut_row(src, rows[fy0 % 3], fy0);
        for (int y = fy0; y < fy1; y++) {
            uint8_t *out = dst + (size_t)y * W;
            uint8_t *down = y + 1 < H ? rows[(y + 1) % 3] : NULL;
            if (down) y8_lut_row(src, down, y + 1);
            memcpy(out, rows[y % 3], W);
            lightf_row(out, y > 0 ? rows[(y - 1) % 3] : NULL, down, W);
        }
    }
}

static void conv_y8_rows(const uint8_t *src, int fy0, int fy1)
{
    conv_y8_rows_to(src, cur_y8, fy0, fy1);
}

#ifdef FBINK_FOR_KOBO
/* Match lightf_row at the sparse analysis points, before applying the dark curve. */
static uint8_t y8_analysis_pixel(const uint8_t *src, int x, int y)
{
    uint8_t value = y8_panel_pixel(src, x, y);
    if (!lf_on) return value;
    int m = g_invert ? 255 : 0;
    int u = value ^ m;
    if (u < lf_ct || u == 255 ||
        (x > 0 && (y8_panel_pixel(src, x - 1, y) ^ m) < lf_cd) ||
        (x + 1 < W && (y8_panel_pixel(src, x + 1, y) ^ m) < lf_cd) ||
        (y > 0 && (y8_panel_pixel(src, x, y - 1) ^ m) < lf_cd) ||
        (y + 1 < H && (y8_panel_pixel(src, x, y + 1) ^ m) < lf_cd)) return value;
    return 255 ^ m;
}
#endif

static long long now_ms(void)
{
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (long long)ts.tv_sec * 1000LL + ts.tv_nsec / 1000000LL;
}

/* RGBA (little endian: bytes R,G,B,A) -> Y8 through the contrast curve, composited on white */
static void rgba_to_y8_opaque(const uint8_t *src, int stride, int x, int y, int w, int h, uint8_t *dst)
{
    for (int j = 0; j < h; j++) {
        const uint8_t *p = src + (size_t)(y + j) * stride + (size_t)x * 4;
        uint8_t *o = dst + (size_t)j * w;
        int i = 0;
#ifdef __ARM_NEON
        /* 16 pixels at a time: the luma with NEON (77 + 151 + 28 = 256, so it fits 16 bits), then the contrast curve
           from the table. The whole 1264x1680 frame is converted for every frame Android posts. */
        const uint8x8_t cr = vdup_n_u8(77), cg = vdup_n_u8(151), cb = vdup_n_u8(28);
        for (; i + 16 <= w; i += 16, p += 64) {
            uint8x16x4_t v = vld4q_u8(p);
            uint16x8_t lo = vmull_u8(vget_low_u8(v.val[0]), cr), hi = vmull_u8(vget_high_u8(v.val[0]), cr);
            lo = vmlal_u8(lo, vget_low_u8(v.val[1]), cg); hi = vmlal_u8(hi, vget_high_u8(v.val[1]), cg);
            lo = vmlal_u8(lo, vget_low_u8(v.val[2]), cb); hi = vmlal_u8(hi, vget_high_u8(v.val[2]), cb);
            vst1q_u8(o + i, vcombine_u8(vshrn_n_u16(lo, 8), vshrn_n_u16(hi, 8)));
        }
        if (!lut_is_id) for (int k = 0; k < i; k++) o[k] = lut[o[k]];
#endif
        for (; i < w; i++, p += 4)
            o[i] = lut[(77u * p[0] + 151u * p[1] + 28u * p[2]) >> 8];
    }
}

/* Fast scroll path (A2 / DU 1-bit): pure luma (+ optional invert) without scalar LUT or light filter.
   Scroll cleanup / first non-scroll frame re-converts with full LUT + lightf_pass. */
static void rgba_to_y8_fast(const uint8_t *src, int stride, int x, int y, int w, int h, uint8_t *dst)
{
    const uint8_t inv = g_invert ? 0xFF : 0;
    for (int j = 0; j < h; j++) {
        const uint8_t *p = src + (size_t)(y + j) * stride + (size_t)x * 4;
        uint8_t *o = dst + (size_t)j * w;
        int i = 0;
#ifdef __ARM_NEON
        const uint8x8_t cr = vdup_n_u8(77), cg = vdup_n_u8(151), cb = vdup_n_u8(28);
        const uint8x16_t vinv = vdupq_n_u8(inv);
        for (; i + 16 <= w; i += 16, p += 64) {
            uint8x16x4_t v = vld4q_u8(p);
            uint16x8_t lo = vmull_u8(vget_low_u8(v.val[0]), cr), hi = vmull_u8(vget_high_u8(v.val[0]), cr);
            lo = vmlal_u8(lo, vget_low_u8(v.val[1]), cg); hi = vmlal_u8(hi, vget_high_u8(v.val[1]), cg);
            lo = vmlal_u8(lo, vget_low_u8(v.val[2]), cb); hi = vmlal_u8(hi, vget_high_u8(v.val[2]), cb);
            uint8x16_t y8 = vcombine_u8(vshrn_n_u16(lo, 8), vshrn_n_u16(hi, 8));
            if (inv) y8 = veorq_u8(y8, vinv);
            vst1q_u8(o + i, y8);
        }
#endif
        for (; i < w; i++, p += 4)
            o[i] = (uint8_t)(((77u * p[0] + 151u * p[1] + 28u * p[2]) >> 8) ^ inv);
    }
}

static void rgba_to_y8(const uint8_t *src, int stride, int x, int y, int w, int h, uint8_t *dst)
{
    for (int j = 0; j < h; j++) {
        const uint8_t *p = src + (size_t)(y + j) * stride + (size_t)x * 4;
        uint8_t *o = dst + (size_t)j * w;
        for (int i = 0; i < w; i++, p += 4) {
            unsigned a = p[3];
            unsigned r = p[0], g = p[1], b = p[2];
            unsigned yy = (77 * r + 151 * g + 28 * b) >> 8;
            if (a != 255) yy = (yy * a + 255 * (255 - a)) / 255;   /* over white */
            o[i] = lut[yy];
        }
    }
}

/* logical rectangle (x, y, w, h) -> the panel rectangle it lands on */
static void rot_rect(int x, int y, int w, int h, int *px, int *py, int *pw, int *ph)
{
    switch (g_rot) {
    case 90:  *px = VW - y - h; *py = x;        *pw = h; *ph = w; break;
    case 180: *px = VW - x - w; *py = H - y - h; *pw = w; *ph = h; break;
    case 270: *px = y;         *py = H - x - w; *pw = h; *ph = w; break;
    default:  *px = x; *py = y; *pw = w; *ph = h; break;
    }
}

/* convert the logical rectangle (x, y, w, h) of an RGBA page (stride LW*4) into the panel-space gray picture dst
   (W x H, stride W), turned by g_rot. Logical (lx, ly) lands on the panel at
     90: (VW-1-ly, lx)   180: (VW-1-lx, H-1-ly)   270: (ly, H-1-lx)
   The caller keeps x + w <= VW for 180 (columns beyond are not on the panel).
   90 / 270 walk the source in 16-row bands so the scattered writes stay in the cache. */
static void rgba_to_y8_rot(const uint8_t *src, int x, int y, int w, int h, uint8_t *dst)
{
    const int stride = LW * 4;
    if (g_rot == 180) {
        for (int j = 0; j < h; j++) {
            const uint8_t *p = src + (size_t)(y + j) * stride + (size_t)x * 4;
            uint8_t *o = dst + (size_t)(H - 1 - (y + j)) * W + (VW - 1 - x);
            int i = 0;
#ifdef __ARM_NEON
            const uint8x8_t cr = vdup_n_u8(77), cg = vdup_n_u8(151), cb = vdup_n_u8(28);
            for (; i + 16 <= w; i += 16, p += 64, o -= 16) {
                uint8x16x4_t v = vld4q_u8(p);
                uint16x8_t lo = vmull_u8(vget_low_u8(v.val[0]), cr), hi = vmull_u8(vget_high_u8(v.val[0]), cr);
                lo = vmlal_u8(lo, vget_low_u8(v.val[1]), cg); hi = vmlal_u8(hi, vget_high_u8(v.val[1]), cg);
                lo = vmlal_u8(lo, vget_low_u8(v.val[2]), cb); hi = vmlal_u8(hi, vget_high_u8(v.val[2]), cb);
                uint8x8_t ylo = vrev64_u8(vshrn_n_u16(lo, 8));
                uint8x8_t yhi = vrev64_u8(vshrn_n_u16(hi, 8));
                uint8_t *d = o - 15;
                vst1q_u8(d, vcombine_u8(yhi, ylo));
                if (!lut_is_id) for (int k = 0; k < 16; k++) d[k] = lut[d[k]];
            }
#endif
            for (; i < w; i++, p += 4)
                *o-- = lut[(77u * p[0] + 151u * p[1] + 28u * p[2]) >> 8];
        }
        return;
    }
    for (int j0 = 0; j0 < h; j0 += 16) {
        int j1 = j0 + 16 < h ? j0 + 16 : h;
        for (int i = 0; i < w; i++) {
            int lx = x + i;
            for (int j = j0; j < j1; j++) {
                int ly = y + j;
                const uint8_t *p = src + (size_t)ly * stride + (size_t)lx * 4;
                size_t o = g_rot == 90 ? (size_t)lx * W + (VW - 1 - ly) : (size_t)(H - 1 - lx) * W + ly;
                dst[o] = lut[(77u * p[0] + 151u * p[1] + 28u * p[2]) >> 8];
            }
        }
    }
}

/* ---- which parts of the panel are still refreshing ----
   Every refresh we send is remembered with its marker; a thread waits for the driver to report it done
   (MXCFB_WAIT_FOR_UPDATE_COMPLETE, the same call for hwtcon and mxc_epdc) and wakes the main loop through a pipe.
   The main loop uses it for PACE and CLEAN, and the log gets "panel done" lines while <ctl>/timing exists - without
   blocking the main loop (the old timing code waited after every region, which made several regions look serial). */
#define MAXBUSY 32
struct busy { uint32_t marker; int x0, y0, x1, y1; long long t0, wait_at; int done; };
static struct busy busyq[MAXBUSY];
static int nbusy = 0;
static pthread_mutex_t busy_mu = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t busy_cv = PTHREAD_COND_INITIALIZER;
static int busy_hold = 0;
static int busy_cv_mono = 0;
static int busy_pipe[2] = { -1, -1 };
static int waiter_on = 0;
static int wait_marker(uint32_t marker);
static uint32_t last_marker(void);

static void busy_hold_enter(void)
{
    pthread_mutex_lock(&busy_mu);
    busy_hold++;
    pthread_mutex_unlock(&busy_mu);
}

static void busy_hold_leave(void)
{
    pthread_mutex_lock(&busy_mu);
    if (busy_hold > 0) busy_hold--;
    if (busy_hold == 0) pthread_cond_signal(&busy_cv);
    pthread_mutex_unlock(&busy_mu);
}

#ifdef FBINK_FOR_KOBO
/* Give follow-up submits time to reach the EPDC before the wait ioctl takes the framebuffer lock. */
static int kobo_wait_delay_ms(WFM_MODE_INDEX_T wfm, int flashing)
{
    if (flashing && (wfm == WFM_GC16 || wfm == WFM_GCK16)) return 500;
    if (wfm == WFM_A2) return 60;
    if (wfm == WFM_DU) return 110;
    return 250;
}
#endif

static void *waiter_main(void *arg)
{
    (void)arg;
    for (;;) {
        pthread_mutex_lock(&busy_mu);
        int i;
        for (;;) {
            for (i = 0; i < nbusy && busyq[i].done; i++) {}
            if (busy_hold > 0 || i == nbusy) {
                pthread_cond_wait(&busy_cv, &busy_mu);
                continue;
            }
            if (busy_cv_mono && busyq[i].wait_at > 0) {
                long long now = now_ms();
                long long at = busyq[i].wait_at;
                if (at > now) {
                    struct timespec ts = { (time_t)(at / 1000), (long)((at % 1000) * 1000000L) };
                    pthread_cond_timedwait(&busy_cv, &busy_mu, &ts);
                    continue;
                }
            }
            break;
        }
        uint32_t m = busyq[i].marker;
        pthread_mutex_unlock(&busy_mu);
        int wr = wait_marker(m);
        long long t = now_ms();
        pthread_mutex_lock(&busy_mu);
        for (i = 0; i < nbusy; i++)
            if (busyq[i].marker == m && !busyq[i].done) {
                busyq[i].done = 1;
                if (timing_flag && access(timing_flag, F_OK) == 0)
                    fprintf(stderr, "[%lld] epd: panel done after %lld ms (wait rc=%d) %dx%d+%d+%d\n", t, t - busyq[i].t0, wr,
                            busyq[i].x1 - busyq[i].x0, busyq[i].y1 - busyq[i].y0, busyq[i].x0, busyq[i].y0);
            }
        pthread_mutex_unlock(&busy_mu);
        if (busy_pipe[1] >= 0) { char b = 1; if (write(busy_pipe[1], &b, 1) < 0) {} }
    }
    return NULL;
}

static void busy_add(int x, int y, int w, int h, long long t0, int wait_delay_ms)
{
    if (!waiter_on) return;
    pthread_mutex_lock(&busy_mu);
    int k = 0;
    for (int i = 0; i < nbusy; i++)            /* forget finished entries, and (the driver never takes that long) very old ones */
        if (!busyq[i].done && t0 - busyq[i].t0 < 3000) busyq[k++] = busyq[i];
    nbusy = k;
    if (nbusy == MAXBUSY) { memmove(busyq, busyq + 1, sizeof(busyq[0]) * (MAXBUSY - 1)); nbusy--; }
    struct busy *b = &busyq[nbusy++];
    b->marker = last_marker(); b->x0 = x; b->y0 = y; b->x1 = x + w; b->y1 = y + h; b->t0 = t0; b->done = 0;
    b->wait_at = (wait_delay_ms > 0) ? (t0 + wait_delay_ms) : 0;
    pthread_cond_signal(&busy_cv);
    pthread_mutex_unlock(&busy_mu);
}

/* how many pixels of the rectangle are inside a refresh that is still running */
static long busy_overlap(int x0, int y0, int x1, int y1, long long now)
{
    long sum = 0;
    pthread_mutex_lock(&busy_mu);
    for (int i = 0; i < nbusy; i++) {
        const struct busy *b = &busyq[i];
        if (b->done || now - b->t0 >= 3000) continue;
        int ax = x0 > b->x0 ? x0 : b->x0, ay = y0 > b->y0 ? y0 : b->y0;
        int bx = x1 < b->x1 ? x1 : b->x1, by = y1 < b->y1 ? y1 : b->y1;
        if (bx > ax && by > ay) sum += (long)(bx - ax) * (by - ay);
    }
    pthread_mutex_unlock(&busy_mu);
    return sum;
}
static int busy_any(long long now)
{
    int n = 0;
    pthread_mutex_lock(&busy_mu);
    for (int i = 0; i < nbusy; i++) if (!busyq[i].done && now - busyq[i].t0 < 3000) n++;
    pthread_mutex_unlock(&busy_mu);
    return n;
}

enum { M_AUTO, M_FULL, M_DU, M_GC16, M_REAGL, M_CLEAN, M_QPASS };

/* waveform + update mode for one refresh. FBInk maps is_flashing to UPDATE_MODE_FULL. REAGL is always FULL (see the
   header: that is what the driver and the Kindle UI do, and it does not flash). WFM_AUTO stays PARTIAL so the driver
   decides; it also gets no dithering, which would hide the gray levels the driver's histogram looks at. */
static void set_wfm(FBInkConfig *c, int mode, WFM_MODE_INDEX_T auto_wfm)
{
    c->is_flashing = false;
    switch (mode) {
    case M_FULL:  c->is_flashing = true; c->wfm_mode = WFM_GC16; break;
    case M_DU:    c->wfm_mode = WFM_DU; break;
    case M_GC16:  c->wfm_mode = WFM_GC16; break;
    case M_REAGL: c->wfm_mode = WFM_REAGL; break;
    case M_CLEAN: c->wfm_mode = WFM_GL16; c->is_flashing = (g_invert || g_dark_page) ? false : true; break;   /* GL16 cleanup: non-flashing in night/invert mode */
    case M_QPASS: c->wfm_mode = no_reagl ? WFM_GL16 : WFM_REAGL; c->is_flashing = true; break;   /* FULL: every pixel */
    default:      c->wfm_mode = auto_wfm; break;
    }
    if (c->wfm_mode == WFM_REAGL && no_reagl) c->wfm_mode = WFM_GL16;
#ifndef FBINK_FOR_KOBO
    if (c->wfm_mode == WFM_REAGL) c->is_flashing = true;
    if (c->wfm_mode == WFM_REAGL && g_color && !g_cfa) c->wfm_mode = WFM_GLRC16;   /* still FULL, as the driver wants it */
#else
    if (g_has_eclipse && g_eclipse_en && g_dark_page) {
        if (mode == M_FULL) {
            c->wfm_mode = WFM_GCK16;
            c->is_flashing = true;
        } else if (c->wfm_mode != WFM_DU && c->wfm_mode != WFM_A2) {
            /* Eclipse dark-background 16-gray waveform (GLKW16): from-black-to-any, non-flashing.
               Keep M_QPASS non-flashing too so scroll/picture cleanup on dark pages never white-flashes. */
            c->wfm_mode = WFM_GLKW16;
            c->is_flashing = false;
        }
    }
#endif
    if (c->wfm_mode == WFM_AUTO) c->dithering_mode = HWD_PASSTHROUGH;
}
static int bg_px0, bg_py0, bg_px1, bg_py1, bg_drawn = 0;   /* panel rectangle last drawn */
static int bg_restore_pending = 0;

static void bg_cover(int x0, int y0, int x1, int y1)
{
    if (bg_restore_pending && x0 <= bg_px0 && y0 <= bg_py0 && x1 >= bg_px1 && y1 >= bg_py1)
        bg_restore_pending = bg_drawn = 0;
}

static int push_region(int x0, int y0, int x1, int y1, int mode);

static int push(const uint8_t *rgba, int x, int y, int w, int h, int mode)
{
    if (g_rot) {
        /* rotated: clip in the logical picture, convert into the panel-space picture, send the panel rectangle.
           All arithmetic is int64: a hostile/overflowing x + w must never wrap back into the panel. */
        long long lx0 = x, ly0 = y, lx1 = (long long)x + w, ly1 = (long long)y + h;
        if (lx0 < 0) lx0 = 0;
        if (ly0 < 0) ly0 = 0;
        if (lx1 > LW) lx1 = LW;
        if (ly1 > LH) ly1 = LH;
        if (g_rot == 180 && lx1 > VW) lx1 = VW;
        if (lx1 <= lx0 || ly1 <= ly0 || !cur_y8) return 0;
        x = (int)lx0; y = (int)ly0; w = (int)(lx1 - lx0); h = (int)(ly1 - ly0);
        rgba_to_y8_rot(rgba, x, y, w, h, cur_y8);
        int px, py, pw, ph;
        rot_rect(x, y, w, h, &px, &py, &pw, &ph);
        long long px0 = px, py0 = py, px1 = (long long)px + pw, py1 = (long long)py + ph;
        if (px0 < 0) px0 = 0;
        if (py0 < 0) py0 = 0;
        if (px1 > W) px1 = W;
        if (py1 > H) py1 = H;
        if (px1 <= px0 || py1 <= py0) return 0;
        px = (int)px0; py = (int)py0; pw = (int)(px1 - px0); ph = (int)(py1 - py0);
        lightf_pass(cur_y8, W, W, H, py, py + ph);
        push_region(px, py, px + pw, py + ph, mode);
        return 0;
    }
    long long x0 = x, y0 = y, x1 = (long long)x + w, y1 = (long long)y + h;
    if (x0 < 0) x0 = 0;
    if (y0 < 0) y0 = 0;
    if (x1 > W) x1 = W;
    if (y1 > H) y1 = H;
    if (x1 <= x0 || y1 <= y0) return 0;
    x = (int)x0; y = (int)y0; w = (int)(x1 - x0); h = (int)(y1 - y0);

    if (h <= 0 || (size_t)w > SIZE_MAX / (size_t)h) return -1;
    uint8_t *buf = malloc((size_t)w * h);
    if (!buf) return -1;
    rgba_to_y8(rgba, W * 4, x, y, w, h, buf);
    lightf_pass(buf, w, w, h, 0, h);

    FBInkConfig c = cfg;
    c.dithering_mode = g_no_hwdither ? HWD_PASSTHROUGH : dither;
    c.ignore_alpha = true;
    c.no_refresh = false;
    c.is_flashing = false;
    int large = (long)w * h > (long)W * H * 4 / 10;
    int flash = mode == M_FULL;
    set_wfm(&c, mode, large ? WFM_REAGL : WFM_DU);
    int anim = maybe_animate(&c, w, h, flash);
    long long t0 = now_ms();
    if (g_cfa || g_rawmtk) c.no_refresh = true;
    int rc = fbink_print_raw_data(fbfd, buf, w, h, (size_t)w * h, (short)x, (short)y, &c);
    if ((g_cfa || g_rawmtk) && rc >= 0) rc = refresh_cfa(x, y, w, h, &c);
    if (rc >= 0) bg_cover(x, y, x + w, y + h);
    fprintf(stderr, "epd: %dx%d+%d+%d mode=%d wfm=%d full=%d anim=%d -> %d (%lld ms)\n", w, h, x, y, mode, c.wfm_mode, c.is_flashing, anim, rc, now_ms() - t0);
    free(buf);
    return rc;
}

/* MXCFB_SET/GET_PWRDOWN_DELAY: _IOW/_IOR('F', 0x30/0x31, int32_t) in both hwtcon_ioctl_cmd.h and mxcfb.h */
#define VD_SET_PWRDOWN_DELAY _IOW('F', 0x30, int32_t)
#define VD_GET_PWRDOWN_DELAY _IOR('F', 0x31, int32_t)
static void set_pwrdown(int ms);
static void scroll_pwr(int on)
{
    if (scroll_pwr_ms <= 0 || g_is_mtk || on == scroll_pwr_set) return;
    scroll_pwr_set = on;
    set_pwrdown(on ? scroll_pwr_ms : pwrdown_ms);      /* pwrdown_ms -1 = the driver's original value */
}
static void set_pwrdown(int ms)
{
    if (fbfd < 0) return;
    if (!pwrdown_saved) {
        int32_t o = 0;
        if (ioctl(fbfd, VD_GET_PWRDOWN_DELAY, &o) < 0) { fprintf(stderr, "epd: GET_PWRDOWN_DELAY: %s\n", strerror(errno)); return; }
        pwrdown_orig = o; pwrdown_saved = 1;
    }
    int32_t v = ms < 0 ? pwrdown_orig : ms;
    int rc = ioctl(fbfd, VD_SET_PWRDOWN_DELAY, &v);
    fprintf(stderr, "epd: power-down delay %d ms (driver had %d) -> %d\n", (int)v, pwrdown_orig, rc);
}
static void restore_pwrdown(void)
{
    if (pwrdown_saved && fbfd >= 0) { int32_t v = pwrdown_orig; ioctl(fbfd, VD_SET_PWRDOWN_DELAY, &v); }
}

static int open_fb(void)
{
    memset(&cfg, 0, sizeof(cfg));
    cfg.is_quiet = true;
    fbfd = fbink_open();
    if (fbfd < 0) { fprintf(stderr, "epd: cannot open framebuffer\n"); return -1; }
    if (fbink_init(fbfd, &cfg) < 0) { fprintf(stderr, "epd: fbink_init failed\n"); return -1; }
    FBInkState st;
    fbink_get_state(&cfg, &st);
#ifdef FBINK_FOR_KOBO
    g_is_mtk = 0;
    g_cfa = 0;
    g_color = 0;
    if (st.has_eclipse_wfm &&
        access("/sys/class/graphics/fb0/waveform_mode_gck16", F_OK) == 0 &&
        access("/sys/class/graphics/fb0/waveform_mode_glkw16", F_OK) == 0) {
        g_has_eclipse = 1;
    }
    build_dark_lut();
    fprintf(stderr, "epd: kobo eclipse=%d (en=%d) dark_crush=%d heavy_flash=%d\n",
            g_has_eclipse, g_eclipse_en, g_dark_crush, g_heavy_flash_en);
#else
    g_is_mtk = st.is_mtk;
    /* Oasis 2 / Oasis 3 (FBInk platform "Zelda", i.MX7D EPDC + PxP): any HW dithering request (ordered, quant 7 for
       GC16 / REAGL, 1 for DU) turns the whole update black - Oasis 3 user: 灰度最准 "a big black area"; the KO3 and Oasis 2
       emulators: the 16-step grey test comes out all 0 with dither on, right with it off (PW4 / Rex is fine with it on).
       No HW dithering on Zelda, whatever the setting says. */
    if (!st.is_mtk && strstr(st.device_platform, "Zelda")) {
        g_no_hwdither = 1;
        fprintf(stderr, "epd: %s (%s): hardware dithering off (Zelda EPDC)\n", st.device_name, st.device_platform);
    }
    g_cfa = skip_cfa && st.is_mtk && st.has_color_panel && st.bpp == 32;
    g_color = st.is_mtk && st.has_color_panel;
    if (!st.is_mtk) {
        struct fb_fix_screeninfo fix;
        memset(&fix, 0, sizeof(fix));
        if (ioctl(fbfd, FBIOGET_FSCREENINFO, &fix) == 0 && strncmp(fix.id, "hwtcon", 6) == 0) {
            g_rawmtk = 1; g_is_mtk = 1;
            fprintf(stderr, "epd: fb id '%.16s' is MTK hwtcon but FBInk does not know this device: refreshing with the MTK ioctl ourselves\n", fix.id);
        }
    }
#endif
    if (g_cfa) fprintf(stderr, "epd: color panel at 32bpp: refreshing with SKIP_CFA ourselves\n");
    if (!g_is_mtk) {
        /* MXCFB_GET_WAVEFORM_TYPE _IOR('F', 0x39, u32): WAVEFORM_TYPE_4BIT 1 / 5BIT 2 (include/linux/mxcfb.h of the 3.x / 4.x
           Kindle kernels; REAGL needs the 5-bit file). Kernels without it (or legacy einkfb) keep REAGL. */
        uint32_t wt = 0;
        if (ioctl(fbfd, _IOR('F', 0x39, uint32_t), &wt) == 0 && wt == 1) no_reagl = 1;
        fprintf(stderr, "epd: waveform type %u%s\n", wt, no_reagl ? " (4-bit: REAGL -> GL16)" : "");
    }
    fprintf(stderr, "epd: %s (%s/%s) %ux%u %ubpp mtk=%d\n", st.device_name, st.device_codename, st.device_platform,
            st.screen_width, st.screen_height, st.bpp, g_is_mtk);
    fprintf(stderr, "epd: anim_mode=%d dir=%d steps=%d min=%d%%\n", anim_mode, anim_dir, anim_steps, anim_min_pct);
    fprintf(stderr, "epd: mode=%d reagl_min=%d%% pace=%d clean=%d scroll_du=%d img=%d%%\n",
            ui_mode, reagl_min, pace, clean_ms, burst_du_ms, img_gray_pct);
    if (g_rot) fprintf(stderr, "epd: rotate %d: logical %dx%d on panel %dx%d (visible width %d)\n", g_rot, LW, LH, W, H, VW);
    return 0;
}

static void fill_test(uint8_t *img)
{
    for (int y = 0; y < H; y++)
        for (int x = 0; x < W; x++) {
            uint8_t v;
            if (y < 200)              v = (uint8_t)(x * 255 / (W - 1));                 /* gray ramp */
            else if (y < 700)         v = (((x / 64) + ((y - 200) / 64)) & 1) ? 0 : 255; /* checkerboard */
            else if (y < 1000)        v = (uint8_t)(((x * 16 / W) * 255) / 15);          /* 16 gray steps */
            else                      v = ((x + y) % 40 < 3) ? 0 : 255;                  /* diagonal lines */
            if (x < 6 || y < 6 || x >= W - 6 || y >= H - 6) v = 0;                       /* border */
            uint8_t *p = img + ((size_t)y * W + x) * 4;
            p[0] = p[1] = p[2] = v; p[3] = 255;
        }
}


/* send a gray region that already sits in a contiguous buffer */
/* Colorsoft: FBInk's MTK refresh never sets EPDC_FLAG_SKIP_CFA, so on the 32bpp color panel every refresh of our gray
   picture goes through the CFA color pipeline, and every REAGL logs "GLR16 used without SKIP_CFA, GLRC16 should be used for
   color content" (hwtcon_v2/hwtcon_core.c hwtcon_core_use_cfa_color_and_regal). Our picture is gray by construction, so
   FBInk only writes the pixels (no_refresh) and we send MXCFB_SEND_UPDATE ourselves with SKIP_CFA. The struct is
   mxcfb_update_data from include/linux/hwtcon_ioctl_cmd.h (96 bytes, the size is part of the ioctl number). */
struct vd_rect { uint32_t top, left, width, height; };
struct vd_mtk_update {
    struct vd_rect region;
    uint32_t waveform_mode, update_mode, update_marker;
    int temp;
    unsigned int flags;
    int dither_mode, quant_bit;
    struct { uint32_t phys_addr, width, height; struct vd_rect r; } alt;
    struct { uint32_t direction, steps; } swipe;
    uint32_t hist_bw, hist_gray, ts_pxp, ts_epdc;
};
struct vd_marker { uint32_t marker, collision; };
#define VD_SEND_UPDATE_MTK   _IOW('F', 0x2E, struct vd_mtk_update)
#define VD_WAIT_COMPLETE_MTK _IOWR('F', 0x2F, struct vd_marker)
static uint32_t cfa_marker = 0x56440000;
static int refresh_cfa(int x, int y, int w, int h, const FBInkConfig *c)
{
    struct vd_mtk_update u;
    memset(&u, 0, sizeof(u));
    u.region.top = (uint32_t)y; u.region.left = (uint32_t)x; u.region.width = (uint32_t)w; u.region.height = (uint32_t)h;
    switch (c->wfm_mode) {
    case WFM_DU:    u.waveform_mode = 1; break;
    case WFM_GC16:  u.waveform_mode = 2; break;
    case WFM_GL16:  u.waveform_mode = 3; break;
    case WFM_REAGL: u.waveform_mode = 4; break;     /* GLR16: gray REAGL, fine with SKIP_CFA */
    default:        u.waveform_mode = 257; break;   /* AUTO */
    }
    u.update_mode = c->is_flashing ? 1 : 0;
    u.update_marker = ++cfa_marker;
    u.temp = 0x1000;                                 /* TEMP_USE_AMBIENT */
    u.flags = g_cfa ? 0x10 : 0;                      /* EPDC_FLAG_SKIP_CFA, only on the color panel */
    if (c->dithering_mode != HWD_PASSTHROUGH && u.waveform_mode != 257)
        u.flags |= (g_cfa && u.waveform_mode == 1) ? 0x2000 : 0x4000;   /* Y1 for DU on Bellatrix4, Y4 otherwise, as FBInk does */
    if (c->is_animated) {
        int ok = (last_swipe_dir <= 1) ? h >= swipe_steps : w >= swipe_steps;
        if (ok) {
            u.flags |= 0x10000;                      /* EPDC_FLAG_ENABLE_SWIPE; the driver switches to REGAL GLR16 itself */
            u.swipe.direction = (uint32_t)last_swipe_dir; u.swipe.steps = (uint32_t)swipe_steps;
            u.waveform_mode = 257; u.update_mode = 0;
        }
    }
    u.hist_bw = u.waveform_mode == 4 ? 4 : 1;
    u.hist_gray = u.waveform_mode == 4 ? 4 : 2;
    if (ioctl(fbfd, VD_SEND_UPDATE_MTK, &u) < 0) {
        int e = errno;
        n_err++;
        if (n_err <= 20 || n_err % 100 == 0)
            fprintf(stderr, "epd: refresh error #%lu: SEND_UPDATE_MTK %dx%d+%d+%d wfm=%u flags=0x%x: %s\n", n_err, w, h, x, y,
                    u.waveform_mode, u.flags, strerror(e));
        return -1;
    }
    return 0;
}
static uint32_t last_marker(void) { return (g_cfa || g_rawmtk) ? cfa_marker : fbink_get_last_marker(); }
static int wait_marker(uint32_t marker)
{
    if (!g_cfa && !g_rawmtk) return fbink_wait_for_complete(fbfd, marker);
    struct vd_marker m = { marker, 0 };
    return ioctl(fbfd, VD_WAIT_COMPLETE_MTK, &m) < 0 ? -errno : 0;
}

/* share (%) of mid-gray pixels, every 4th pixel of every 4th row (used by IMG <pct>) */
static int gray_share(const uint8_t *buf, int w, int h)
{
    long n = 0, g = 0;
    for (int j = 0; j < h; j += 4)
        for (int i = j & 3; i < w; i += 4) { uint8_t v = buf[(size_t)j * w + i]; n++; if (v >= 32 && v <= 223) g++; }
    return n ? (int)(g * 100 / n) : 0;
}

/* the bounding box (relative to buf) of the 32x32 tiles that are a picture: at least half of the sampled pixels (every 2nd
   pixel of every 2nd row) mid-gray. Anti-aliased text has far less (CJK at 1272x1696: 5-20 % per tile). Returns the
   number of picture tiles; fewer than 4 (a 64x64 icon) do not count, nor tiles scattered thinly over a large box. */
#define QP_TILE 32
static int img_box(const uint8_t *buf, int w, int h, int *bx0, int *by0, int *bx1, int *by1)
{
    int n = 0, x0 = w, y0 = h, x1 = 0, y1 = 0;
    for (int ty = 0; ty + QP_TILE / 2 <= h; ty += QP_TILE)
        for (int tx = 0; tx + QP_TILE / 2 <= w; tx += QP_TILE) {
            int ex = tx + QP_TILE < w ? tx + QP_TILE : w, ey = ty + QP_TILE < h ? ty + QP_TILE : h, s = 0, g = 0;
            int gmin = 255, gmax = 0;
            unsigned bins = 0;
            for (int j = ty; j < ey; j += 2) {
                const uint8_t *r = buf + (size_t)j * w;
                for (int i = tx + (j & 2 ? 1 : 0); i < ex; i += 2) {
                    s++;
                    int v = r[i];
                    if (v >= 40 && v <= 215) {
                        g++;
                        if (v < gmin) gmin = v;
                        if (v > gmax) gmax = v;
                        bins |= 1u << ((v - 40) * 8 / 176);
                    }
                }
            }
            /* Require real tonal spread across >= 3 mid-gray bins so solid dark/sepia/eye-care
               page backgrounds are never mistaken for a full-screen photograph. */
            if (s && g * 2 >= s && (gmax - gmin) >= 32 && __builtin_popcount(bins) >= 3) {
                n++;
                if (tx < x0) x0 = tx;
                if (ty < y0) y0 = ty;
                if (ex > x1) x1 = ex;
                if (ey > y1) y1 = ey;
            }
        }
    if (n < 4) return 0;
    /* a picture is a solid block of such tiles; gray text (晋江: anti-aliased #555 strokes) makes a few scattered ones
       over a whole page. At least a quarter of the tiles in the box must be picture tiles. */
    long bt = (long)((x1 - x0 + QP_TILE - 1) / QP_TILE) * ((y1 - y0 + QP_TILE - 1) / QP_TILE);
    if ((long)n * 4 < bt) return 0;
    *bx0 = x0; *by0 = y0; *bx1 = x1; *by1 = y1;
    return n;
}
/* remember a refresh of the panel rectangle (x, y, w, h) from buf for the quality pass; full = it was a full-quality update */
static void qp_note(const uint8_t *buf, int x, int y, int w, int h, int full, int lowq, long long t)
{
    if (qpass_ms <= 0 || g_cleaning || ui_mode == 2) return;
    if (full) {      /* a REAGL / GC16 FULL that covers the remembered picture leaves nothing to do */
        if (qp_valid && x <= qp_x0 && y <= qp_y0 && x + w >= qp_x1 && y + h >= qp_y1) { qp_valid = 0; qp_n = 0; qp_lowq = 0; }
        return;
    }
    int a0, b0, a1, b1, nt;
    /* a refresh that covers the whole remembered area replaced what was there: an animation frame with a gray shadow,
       a placeholder, a picture that is now gone. Only what this refresh brings counts from here on. */
    if (qp_valid && x <= qp_x0 && y <= qp_y0 && x + w >= qp_x1 && y + h >= qp_y1) { qp_valid = 0; qp_n = 0; qp_lowq = 0; }
    if (w < QP_TILE * 2 || h < QP_TILE * 2 || !(nt = img_box(buf, w, h, &a0, &b0, &a1, &b1))) return;
    a0 += x; a1 += x; b0 += y; b1 += y;
    if (g_tlog)
        fprintf(stderr, "[%lld] epd: picture %dx%d+%d+%d (%d tiles)%s\n", t, a1 - a0, b1 - b0, a0, b0, nt, lowq ? " low quality" : "");
    if (!qp_valid) { qp_x0 = a0; qp_y0 = b0; qp_x1 = a1; qp_y1 = b1; qp_valid = 1; qp_n = 1; qp_lowq = lowq; }
    else {
        if (a0 < qp_x1 && a1 > qp_x0 && b0 < qp_y1 && b1 > qp_y0) qp_n++;   /* overlaps a picture refreshed before: a picture loading in steps */
        if (a0 < qp_x0) qp_x0 = a0;
        if (b0 < qp_y0) qp_y0 = b0;
        if (a1 > qp_x1) qp_x1 = a1;
        if (b1 > qp_y1) qp_y1 = b1;
        qp_lowq |= lowq;
    }
    qp_last = t;
}
static int qp_due(void) { return qpass_ms > 0 && qp_valid && (qp_lowq || qp_n >= 2); }
static long long qp_at(void) { long long d = qp_last + qpass_ms; return d > qp_done + QP_GAP_MS ? d : qp_done + QP_GAP_MS; }

#ifdef FBINK_FOR_KOBO
static void kobo_finish_wipe(void)
{
    wipe.active = 0;
    wipe.has_picture = 0;
    wipe.last_submit = 0;
    if (wipe.holding) {
        wipe.holding = 0;
        busy_hold_leave();
    }
}

static void kobo_free_wipe(void)
{
    free(wipe.target);
    free(wipe.picture);
    free(wipe.scratch);
    wipe.target = wipe.picture = wipe.scratch = NULL;
    wipe.target_cap = wipe.picture_cap = wipe.scratch_cap = 0;
}

static int kobo_reserve_wipe_buffer(uint8_t **buf, size_t *cap, size_t bytes)
{
    if (bytes <= *cap) return 0;
    uint8_t *grown = realloc(*buf, bytes);
    if (!grown) return -1;
    *buf = grown;
    *cap = bytes;
    return 0;
}

static int kobo_cancel_wipe(void)
{
    if (!wipe.active) return 0;
    kobo_finish_wipe();
    need_full = 1;
    return 1;
}

static int kobo_step_wipe(void)
{
    int vertical = wipe.dir >= 2;
    int span = vertical ? wipe.w : wipe.h;
    int submitted = 0;
    /* Advance across empty aligned strips even after the one submit for this step. */
    for (; wipe.next < wipe.steps;) {
        int i = wipe.next;
        int strip = (wipe.dir == 1 || wipe.dir == 2) ? wipe.steps - 1 - i : i;
        int lo = (span * strip / wipe.steps) & ~15;
        int hi = strip + 1 == wipe.steps ? span : (span * (strip + 1) / wipe.steps) & ~15;
        if (hi <= lo) {
            wipe.next++;
            continue;
        }
        if (submitted) break;
        int x = vertical ? lo : 0, y = vertical ? 0 : lo;
        int w = vertical ? hi - lo : wipe.w, h = vertical ? wipe.h : hi - lo;
        size_t bytes = (size_t)w * (size_t)h;
        uint8_t *pixels = wipe.target + (size_t)y * wipe.w;
        if (vertical) {
            if (kobo_reserve_wipe_buffer(&wipe.scratch, &wipe.scratch_cap, bytes) < 0) {
                kobo_cancel_wipe();
                return -1;
            }
            for (int row = 0; row < h; row++)
                memcpy(wipe.scratch + (size_t)row * w, wipe.target + (size_t)row * wipe.w + x, w);
            pixels = wipe.scratch;
        }
        long long now = now_ms();
        if (fbink_print_raw_data(fbfd, pixels, w, h, bytes,
                                 (short)(wipe.x + x), (short)(wipe.y + y), &wipe.config) < 0) {
            kobo_cancel_wipe();
            return -1;
        }
        wipe.last_submit = now;
        const uint8_t *picture = wipe.has_picture ? wipe.picture : wipe.target;
        for (int row = y; row < y + h; row++)
            memcpy(prev_y8 + (size_t)(wipe.y + row) * W + wipe.x + x,
                   picture + (size_t)row * wipe.w + x, w);
        prev_valid = 1;
        bg_cover(wipe.x + x, wipe.y + y, wipe.x + x + w, wipe.y + y + h);
        wipe.next++;
        submitted = 1;
    }
    if (wipe.next == wipe.steps) {
        if (wipe.last_submit > 0)
            busy_add(wipe.x, wipe.y, wipe.w, wipe.h, wipe.last_submit, kobo_wait_delay_ms(wipe.config.wfm_mode, 0));
        if (g_tlog)
            fprintf(stderr, "[%lld] epd: kobo wipe submitted %d strips in %lld ms\n", now_ms(), wipe.steps, now_ms() - wipe.start);
        bg_cover(wipe.x, wipe.y, wipe.x + wipe.w, wipe.y + wipe.h);
        kobo_finish_wipe();
    } else wipe.deadline = wipe.start + (long long)wipe.next * wipe.step_ms;
    return 0;
}

static int kobo_wipe_y8(const uint8_t *buf, const uint8_t *picture, int x, int y, int w, int h,
                        int dir, int steps, FBInkConfig config)
{
    if (steps < 4) steps = 4;
    if (steps > 16) steps = 16;
    int step_ms = 180 / (steps - 1);
    if (step_ms < 14) step_ms = 14;
    if (step_ms > 30) step_ms = 30;
    size_t bytes = (size_t)w * h;
    if (kobo_reserve_wipe_buffer(&wipe.target, &wipe.target_cap, bytes) < 0 ||
        (buf != picture && kobo_reserve_wipe_buffer(&wipe.picture, &wipe.picture_cap, bytes) < 0) ||
        (dir >= 2 && kobo_reserve_wipe_buffer(&wipe.scratch, &wipe.scratch_cap, (size_t)(w / steps + 32) * h) < 0)) {
        kobo_finish_wipe();
        return -1;
    }
    memcpy(wipe.target, buf, bytes);
    wipe.has_picture = buf != picture;
    if (wipe.has_picture) memcpy(wipe.picture, picture, bytes);
    config.dithering_mode = HWD_PASSTHROUGH;
    config.is_flashing = false;
    config.is_animated = false;
    config.halign = NONE;
    config.valign = NONE;
    wipe.config = config;
    wipe.x = x; wipe.y = y; wipe.w = w; wipe.h = h;
    wipe.dir = dir; wipe.steps = steps; wipe.next = 0; wipe.step_ms = step_ms;
    wipe.active = 1;
    wipe.start = now_ms();
    wipe.last_submit = 0;
    busy_hold_enter();
    wipe.holding = 1;
    return kobo_step_wipe();
}
#endif

static int interrupt_wipe(void)
{
#ifdef FBINK_FOR_KOBO
    if (kobo_cancel_wipe()) { pend_y0 = -1; return 1; }
#endif
    return 0;
}

static int push_y8(const uint8_t *buf, int x, int y, int w, int h, int mode)
{
    FBInkConfig c = cfg;
    c.dithering_mode = g_no_hwdither ? HWD_PASSTHROUGH : dither;
    c.ignore_alpha = true;
    c.no_refresh = false;
    c.is_flashing = false;
    /* the slow, pretty waveform only for changes that cover nearly the whole screen (a page turn); everything else
       uses the fast one, otherwise a tap that touches the header and the list queues several slow refreshes */
    int large = frame_big || (long)w * h > (long)W * H * 85 / 100;
    int flash = mode == M_FULL;
    WFM_MODE_INDEX_T aw = ui_mode == 1 ? (large ? WFM_REAGL : WFM_GL16) : ui_mode == 2 ? WFM_DU : ui_mode == 3 ? WFM_AUTO : (large ? WFM_REAGL : WFM_DU);
    /* touch scroll: the scroll waveform now (A2 on i.MX, DU on MediaTek / SCROLLWFM du), one full-quality pass later */
    if (g_scroll && mode == M_AUTO && !g_cleaning) aw = (scroll_a2 && !g_is_mtk) ? WFM_A2 : WFM_DU;
    else if (g_burst && mode == M_AUTO && ui_mode != 2 && !g_cleaning) aw = WFM_DU;
    else if (img_gray_pct > 0 && mode == M_AUTO && ui_mode == 0 && aw == WFM_DU && w >= 48 && h >= 48 && !g_cleaning &&
             gray_share(buf, w, h) >= img_gray_pct) aw = WFM_GL16;
    set_wfm(&c, mode, aw);
    /* A2 / scroll DU: no hardware dithering (FBInk then sends A2 with EPDC_FLAG_FORCE_MONOCHROME, the EPDC thresholds it) */
    if (c.wfm_mode == WFM_A2 || (g_scroll && c.wfm_mode == WFM_DU)) c.dithering_mode = HWD_PASSTHROUGH;
#ifdef FBINK_FOR_KOBO
    /* Kobo Mk.7/Mk.9 (i.MX6 SLL EPDC v2) has a documented PxP hardware-dithering alignment bug on partial updates
       (see FBInk refresh_kobo_mk7): force HWD_PASSTHROUGH on partial rectangles to prevent shifted/dropped edges. */
    if (x != 0 || y != 0 || w != W || h != H) c.dithering_mode = HWD_PASSTHROUGH;
#endif
    int anim = (g_cleaning || g_scroll) ? 0 : maybe_animate(&c, w, h, flash);      /* the clean-up pass / a scroll is never animated */
    long long t0 = now_ms();
    if (g_cfa || g_rawmtk) c.no_refresh = true;
    static uint8_t *mono_buf = NULL;
    static size_t mono_cap = 0;
    uint8_t *mono = NULL;     /* MONO: a DU/A2 refresh as clean two-tone (reuses persistent buffer) */
    if (mono_level > 0 && (c.wfm_mode == WFM_DU || c.wfm_mode == WFM_A2) && !g_cleaning && !g_color) {
        size_t need = (size_t)w * h;
        if (need > mono_cap) {
            uint8_t *nb = realloc(mono_buf, need);
            if (nb) { mono_buf = nb; mono_cap = need; }
        }
        if (mono_buf && mono_cap >= need) {
            mono = mono_buf;
            for (size_t i = 0; i < need; i++) mono[i] = buf[i] >= mono_level ? 255 : 0;
            c.dithering_mode = HWD_PASSTHROUGH;
        }
    }
#ifdef FBINK_FOR_KOBO
    uint8_t *smart_d = NULL;
    if (!mono && g_img_dither && c.dithering_mode == HWD_PASSTHROUGH && !g_scroll && !g_color &&
        c.wfm_mode != WFM_A2 && c.wfm_mode != WFM_DU && w >= 64 && h >= 64) {
        smart_d = kobo_smart_img_dither(buf, x, y, w, h);
    }
    const uint8_t *send_buf = mono ? mono : (smart_d ? smart_d : buf);
    int rc, wiped = 0;
    int coll = !g_cleaning && qpass_ms > 0 && busy_overlap(x, y, x + w, y + h, t0) > 0;
    if (anim && !c.no_refresh && !wipe.active) {
        rc = kobo_wipe_y8(send_buf, buf, x, y, w, h, last_swipe_dir, swipe_steps, c);
        wiped = rc >= 0;
        if (rc < 0) rc = fbink_print_raw_data(fbfd, (unsigned char *)send_buf, w, h, (size_t)w * h, (short)x, (short)y, &c);
    } else {
        rc = fbink_print_raw_data(fbfd, (unsigned char *)send_buf, w, h, (size_t)w * h, (short)x, (short)y, &c);
    }
#else
    int rc;
    rc = fbink_print_raw_data(fbfd, mono ? mono : (unsigned char *)buf, w, h, (size_t)w * h, (short)x, (short)y, &c);
#endif
    if ((g_cfa || g_rawmtk) && rc >= 0) rc = refresh_cfa(x, y, w, h, &c);
    /* flash=1 only for the GC16 / GCK16 full refresh that really flashes (REAGL / GLKW16 do not flash) */
    int fl = c.is_flashing && (c.wfm_mode == WFM_GC16 || c.wfm_mode == WFM_GCK16);
    if (fl && rc >= 0) n_flash++;
    fprintf(stderr, "[%lld] epd: %dx%d+%d+%d mode=%d wfm=%d full=%d flash=%d anim=%d -> %d (%lld ms)%s\n", t0, w, h, x, y, mode, c.wfm_mode,
            c.is_flashing, fl, anim, rc, now_ms() - t0, fl ? " FLASH" : "");
    if (rc >= 0) {
        n_sent++;
        /* sent while an earlier refresh of the same pixels is still running on the panel: the driver merges the two
           (collision) and the partial waveforms leave pixels between the two pictures */
#ifdef FBINK_FOR_KOBO
        if (!wiped) busy_add(x, y, w, h, t0, kobo_wait_delay_ms(c.wfm_mode, fl));
#else
        int coll = !g_cleaning && qpass_ms > 0 && busy_overlap(x, y, x + w, y + h, t0) > 0;
        busy_add(x, y, w, h, t0, 0);
#endif
        {   /* quality pass bookkeeping: REAGL (sent FULL) and the GC16/GCK16 FULL flash are full quality; GL16 FULL is full quality
               only where it stands in for REAGL (4-bit i.MX). 1-bit, swipes and collisions count as low quality. */
            int fullq = c.is_flashing && (c.wfm_mode == WFM_GC16 || c.wfm_mode == WFM_GCK16 || c.wfm_mode == WFM_REAGL ||
#ifndef FBINK_FOR_KOBO
                                          c.wfm_mode == WFM_GLRC16 ||
#endif
                                          c.wfm_mode == WFM_GL16);
            int lowq = c.wfm_mode == WFM_DU || c.wfm_mode == WFM_A2 || c.is_animated || coll;   /* AUTO picks a 16-gray waveform for gray content itself */
            if (ui_mode != 2) qp_note(buf, x, y, w, h, fullq && !c.is_animated, lowq, t0);
        }
        if ((c.wfm_mode == WFM_DU || c.wfm_mode == WFM_A2) && mode != M_CLEAN) {   /* remember what was drawn 1-bit, for CLEAN / the scroll cleanup */
            if (!cl_valid) { cl_x0 = x; cl_y0 = y; cl_x1 = x + w; cl_y1 = y + h; cl_valid = 1; }
            else {
                if (x < cl_x0) cl_x0 = x;
                if (y < cl_y0) cl_y0 = y;
                if (x + w > cl_x1) cl_x1 = x + w;
                if (y + h > cl_y1) cl_y1 = y + h;
            }
            cl_last = t0;
#ifdef FBINK_FOR_KOBO
        /* Non-picture collision cleanup: on Kobo EPDC v2, overlapping partial updates leave semi-gray ghosting
           on text/dialogs as well as images. Queue one quiet REAGL/GLKW16 pass once the panel is still. */
        } else if (coll && !g_scroll && !g_cleaning && !fl && (long)w * h >= (long)W * H * 3 / 100) {
            if (!cl_valid) { cl_x0 = x; cl_y0 = y; cl_x1 = x + w; cl_y1 = y + h; cl_valid = 1; }
            else {
                if (x < cl_x0) cl_x0 = x;
                if (y < cl_y0) cl_y0 = y;
                if (x + w > cl_x1) cl_x1 = x + w;
                if (y + h > cl_y1) cl_y1 = y + h;
            }
            cl_last = t0;
            coll_dirty = 1;
#endif
        } else if (cl_valid && x <= cl_x0 && y <= cl_y0 && x + w >= cl_x1 && y + h >= cl_y1) {
            cl_valid = 0;   /* a clean gray refresh covered it */
#ifdef FBINK_FOR_KOBO
            coll_dirty = 0;
#endif
        }
    }
    return rc;
}

/* copy a rectangle of the wanted picture, send it, remember it as what is on the panel */
static int push_region_from(const uint8_t *picture, int x0, int y0, int x1, int y1, int mode)
{
#ifdef FBINK_FOR_KOBO
    /* Kobo i.MX6 SLL EPDC v2: pad by 8 px and align all 4 edges to 16 px (1264 and 1680 are multiples of 16),
       and promote large updates (>= 60% screen area) to full screen so border/edge pixels are never clipped. */
    if ((long)(x1 - x0) * (y1 - y0) >= (long)W * H * 60 / 100) {
        x0 = 0; y0 = 0; x1 = W; y1 = H;
    } else {
        x0 = (x0 > 8 ? x0 - 8 : 0) & ~15;
        x1 = (x1 + 8 + 15) & ~15;
        y0 = (y0 > 8 ? y0 - 8 : 0) & ~15;
        y1 = (y1 + 8 + 15) & ~15;
        if (x1 > W) x1 = W;
        if (y1 > H) y1 = H;
    }
#else
    x0 &= ~7; x1 = (x1 + 7) & ~7;
    if (x1 > W) x1 = W;
#endif
    int w = x1 - x0, h = y1 - y0;
    if (w <= 0 || h <= 0) return 0;
    /* FBInk refuses a region less than one byte tall ("bogus empty region"), and a 1-row diff is not worth a special case */
    if (h < 8) {
        if (y0 + 8 <= H) y1 = y0 + 8;
        else { y0 = H > 8 ? H - 8 : 0; y1 = H; }
        h = y1 - y0;
    }
    static uint8_t *reg_buf = NULL;
    static size_t reg_cap = 0;
    const uint8_t *buf = picture + (size_t)y0 * W;      /* full-width regions are contiguous already */
    if (w != W) {
        size_t need = (size_t)w * h;
        if (need > reg_cap) {
            uint8_t *nb = realloc(reg_buf, need);
            if (!nb) return -1;
            reg_buf = nb; reg_cap = need;
        }
        for (int j = 0; j < h; j++)
            memcpy(reg_buf + (size_t)j * w, picture + (size_t)(y0 + j) * W + x0, (size_t)w);
        buf = reg_buf;
    }
    if (push_y8(buf, x0, y0, w, h, mode) < 0) return -1;
#ifdef FBINK_FOR_KOBO
    if (wipe.active) return 0;   /* The wipe records each submitted strip in prev_y8. */
#endif
    if (picture != prev_y8)
        for (int j = 0; j < h; j++)
            memcpy(prev_y8 + (size_t)(y0 + j) * W + x0, buf + (size_t)j * w, (size_t)w);
    prev_valid = 1;
    bg_cover(x0, y0, x1, y1);
    return 0;
}

static int push_region(int x0, int y0, int x1, int y1, int mode)
{
    return push_region_from(cur_y8, x0, y0, x1, y1, mode);
}

#define MAXCL 6
#define CLGAP 48   /* changed rows closer than this belong to the same refresh */

/* Tolerant change detection (TOL <0|1>, --tolerant, default on). What is sent to the panel is still every changed
   pixel; only the decisions "is this a page flip" (the KFB_FLASH count) and "animate it" look at changes the panel can
   actually show and that are not a fade (row_sig). A gray dim layer fading in over a page, anti-aliased glyph edges
   shifting a few values, a light background turning white are then no longer a "large change" and do not bring the
   next full flash closer; text that really moved still is. */
static int g_tolerant = 1;
#define SIG_PX 2       /* visible changes (in the sampled pixels, every 4th) a row needs */
#define SIG_MOVE 128  /* a pixel that changed by more than this is content that moved / appeared, not a fade (half the
                         range: with 浅色过滤 on, a dim layer over a light card can jump from white to ~200 in one go) */
/* 1 = the row has a visible change (>= SIG_PX pixels moved by more than one gray level) that is not a fade.
   Fade = every visible change goes the same way (all darker or all lighter) and none is larger than SIG_MOVE:
   a dim layer / scrim fading in or out over a page (8 % darker: white -> 235, #999 -> 141, black stays). Text that
   scrolls or a new page changes pixels both ways (or black <-> white) and still counts.
   A pixel that changed by more than SIG_MOVE ends the scan at once (text scrolled / a new page), so rows with real
   content changes cost a few pixels; only rows without one are read to the end, and only every 4th pixel of them
   (phase = row & 3, so neighbouring rows look at different columns): a fade covers whole areas, a real change has
   strokes in many rows. */
static int row_sig(const uint8_t *a, const uint8_t *b, int x0, int x1, int phase)
{
    int dark = 0, light = 0;
    for (int i = x0 + ((phase - x0) & 3); i < x1; i += 4) {
        int d = (int)a[i] - (int)b[i];
        if (d > 16) { if (d > SIG_MOVE) return 1; light++; }
        else if (d < -16) { if (d < -SIG_MOVE) return 1; dark++; }
    }
    if (dark + light < SIG_PX) return 0;
    return dark && light;      /* both ways: something moved; one way only: a fade */
}

/* convert page n, diff against the panel, refresh what changed - as several small rectangles when the changes are far
   apart (clock in the header + something at the bottom), not as one big one that would make the panel redraw the middle too */
/* returns 0 = drawn (or nothing to draw), 1 = small change, hold it a moment, 2 = PACE: the panel is still busy there */
static int req_y0 = -1, req_y1 = 0;      /* rows the sender says changed (P n y0 y1); -1 = unknown, look at everything */
static struct {
    long long at;
    uint32_t fmt, seq;
    int page, mode, force_full, attempts;
} pending_submit;

static void schedule_submit(uint32_t fmt, int page, uint32_t seq, int mode, int force_full, int delay_ms)
{
    pending_submit.fmt = fmt;
    pending_submit.page = page;
    pending_submit.seq = seq;
    pending_submit.mode = mode;
    pending_submit.force_full = force_full;
    long long at = now_ms() + delay_ms;
    if (!pending_submit.at || at < pending_submit.at) pending_submit.at = at;
}

static void request_pending_rows(void)
{
    if (pend_y0 < 0) req_y0 = -1;
    else if (g_rot == 180 && LH == H) { req_y0 = H - pend_y1; req_y1 = H - pend_y0; }
    else { req_y0 = pend_y0; req_y1 = pend_y1; }
}

static int show_page_rows(struct shared_frame frame, int mode, int force_full, int may_hold, int may_pace,
                          int flush, int *row0, int *row1);
static int show_page(const uint8_t *shm, uint32_t fmt, int page, uint32_t seq,
                     int mode, int force_full, int may_hold, int may_pace, int flush)
{
    if (!flush && !pending_submit.at) pending_submit.attempts = 0;
    if (pending_submit.at && pending_submit.force_full && !force_full) {
        mode = pending_submit.mode;
        force_full = 1;
    }
    struct shared_frame frame = pin_frame(shm, fmt, page);
    if (!frame.pixels) {
        need_full = 1;
        if (pending_submit.attempts < 6) schedule_submit(fmt, page, seq, mode, force_full, 50);
        return 0;
    }
    if (frame.fmt != last_fmt) { need_full = 1; scroll_raw_y8 = 0; }
    if (frame.fmt == VD_Y8_FMT_Y8) {
        if (fmt != frame.fmt || frame.page != page || frame.seq != seq ||
            (frame.seq != last_seen_seq && frame.seq != last_seen_seq + 1u) ||
            (last_seen_seq != last_submitted_seq && pend_y0 < 0)) need_full = 1;
        last_seen_seq = frame.seq;
    } else {
        if (fmt != frame.fmt) need_full = 1;
        last_page = frame.page;
        last_seen_seq = last_submitted_seq = 0;
    }
    last_fmt = frame.fmt;
    int fy0 = 0, fy1 = H;
    if ((!g_rot || (g_rot == 180 && LH == H)) && req_y0 >= 0 && prev_valid && !force_full && !need_full) {
        if (g_rot == 180) {
            fy0 = H - req_y1; fy1 = H - req_y0;
        } else {
            fy0 = req_y0; fy1 = req_y1;
        }
        fy0 = fy0 < 0 ? 0 : fy0 > H ? H : fy0;
        fy1 = fy1 < 0 ? 0 : fy1 > H ? H : fy1;
        if (fy1 < fy0) fy1 = fy0;
        /* A changed source row can affect the adjacent output rows' light filter. */
        if (frame.fmt == VD_Y8_FMT_Y8 && lf_on && fy1 > fy0) {
            if (fy0 > 0) fy0--;
            if (fy1 < H) fy1++;
        }
        if (pend_y0 >= 0) {
            if (pend_y0 < fy0) fy0 = pend_y0;
            if (pend_y1 > fy1) fy1 = pend_y1;
            if (fy1 > H) fy1 = H;
            if (fy1 < fy0) fy1 = fy0;
        }
    }
    if (bg_restore_pending) {
        if (bg_py0 < fy0) fy0 = bg_py0;
        if (bg_py1 > fy1) fy1 = bg_py1;
    }
    int r = show_page_rows(frame, mode, force_full, may_hold, may_pace, flush, &fy0, &fy1);
    g_scroll = 0;
    need_full = r == -1 || r == -3;
    pend_y0 = r ? fy0 : -1;
    pend_y1 = fy1;
    if (r < 0) {
        /* Keep the first deadline when more deferred frames replace this one. */
        if (pending_submit.attempts < 6)
            schedule_submit(frame.fmt, frame.page, frame.seq, mode, force_full, r == -3 ? 50 : 350);
        return 0;
    }
    pending_submit.at = 0;
    pending_submit.attempts = 0;
    if (!r) last_submitted_seq = frame.seq;
    return r;
}
static int show_page_rows(struct shared_frame frame, int mode, int force_full, int may_hold, int may_pace,
                          int flush, int *row0, int *row1)
{
    int fy0 = *row0, fy1 = *row1;
    int px0 = 0, px1 = W;
    long long tc0 = now_ms();
    int is_y8 = frame.fmt == VD_Y8_FMT_Y8;
    const uint8_t *src = frame.pixels;
    int fast_scroll = (!is_y8 && mode == M_AUTO && scroll_active(tc0) && !force_full && prev_valid && !g_rot);
    if (!fast_scroll && scroll_raw_y8) {
        /* First non-scroll frame after raw scroll: re-convert whole frame with full LUT + lightf_pass */
        scroll_raw_y8 = 0;
        *row0 = fy0 = 0; *row1 = fy1 = H;
    }
    if (is_y8) {
        if (g_rot == 90 || g_rot == 270) {
            *row0 = fy0 = 0; *row1 = fy1 = H;
            if (prev_valid && !force_full && !need_full && pend_y0 < 0 && !bg_restore_pending &&
                req_y0 >= 0 && req_y1 > req_y0 && req_y1 <= LH) {
                int lo = req_y0, hi = req_y1;
                if (g_lightf > 0) {
                    if (lo > 0) lo--;
                    if (hi < LH) hi++;
                }
                px0 = g_rot == 90 ? VW - hi : lo;
                px1 = g_rot == 90 ? VW - lo : hi;
            }
        }
    } else if (g_rot == 180 && LH == H) {
        if (fy1 > fy0) {
            rgba_to_y8_rot(src, 0, H - fy1, VW, fy1 - fy0, cur_y8);
            lightf_pass(cur_y8, W, W, H, fy0, fy1);
        }
    } else if (g_rot) {
        rgba_to_y8_rot(src, 0, 0, g_rot == 180 ? VW : LW, LH, cur_y8);
        lightf_pass(cur_y8, W, W, H, 0, H);
    } else if (fy1 > fy0) {
        if (fast_scroll) {
            rgba_to_y8_fast(src, W * 4, 0, fy0, W, fy1 - fy0, cur_y8 + (size_t)fy0 * W);
            scroll_raw_y8 = 1;
        } else {
            rgba_to_y8_opaque(src, W * 4, 0, fy0, W, fy1 - fy0, cur_y8 + (size_t)fy0 * W);
            lightf_pass(cur_y8, W, W, H, fy0, fy1);
        }
    }
#ifdef FBINK_FOR_KOBO
    int dark_pct = 0, mid_pct = 0, body_vis = 0, dark_trans = 0;
    kobo_analyze_frame(cur_y8, is_y8 ? src : NULL, &dark_pct, &mid_pct, &body_vis);
    /* Suppress empty all-black Android Activity transition surfaces (body below 64px status bar is
       100% black with zero visible text/UI): prevents ugly black screen + spurious GCK16/GC16 double flash
       when opening or closing books while in light mode. */
    if (!flush && !g_invert && !g_dark_page && prev_valid && !force_full && mode == M_AUTO && dark_pct >= 95 && body_vis == 0) {
        if (g_tlog)
            fprintf(stderr, "[%lld] epd: skip empty black transition frame (dark=%d%% body_vis=0)\n", now_ms(), dark_pct);
        unpin_frame(frame);
        return -1;
    }
    int want_dark = (dark_pct >= 65) && (g_invert || body_vis > 0);
    int next_dark = g_dark_known ? (g_dark_page ? (dark_pct > 45) : want_dark) : want_dark;
    if (g_dark_known && next_dark != g_dark_page) dark_trans = 1;
    g_dark_page = next_dark;
    g_dark_known = 1;
    if (dark_trans) { px0 = 0; px1 = W; }
    if (dark_trans && (fy0 > 0 || fy1 < H)) {
        /* Light/dark changes rebuild every row before dark_lut is applied. */
        if (!is_y8) {
            if (g_rot == 180) rgba_to_y8_rot(src, 0, 0, VW, LH, cur_y8);
            else rgba_to_y8_opaque(src, W * 4, 0, 0, W, H, cur_y8);
            lightf_pass(cur_y8, W, W, H, 0, H);
        }
        *row0 = fy0 = 0; *row1 = fy1 = H;
    }
#endif
    if (is_y8) {
        if (px0 > 0 || px1 < W) conv_y8_columns(src, cur_y8, px0, px1);
        else conv_y8_rows(src, fy0, fy1);
    }
    unpin_frame(frame);   /* From here on, submissions and wipe steps use only cur_y8. */
#ifdef FBINK_FOR_KOBO
    if (g_dark_page && g_dark_crush > 0 && fy1 > fy0) {
        if (px0 == 0 && px1 == W) kobo_polish_dark_y8(cur_y8 + (size_t)fy0 * W, (size_t)(fy1 - fy0) * W);
        else for (int y = fy0; y < fy1; y++) kobo_polish_dark_y8(cur_y8 + (size_t)y * W + px0, px1 - px0);
    }
    cur_has_heavy = g_dark_page ? (mid_pct >= 22) : (mid_pct >= 20 || dark_pct >= 28);
    if (dark_trans) {
        n_dark_trans++;
        flip_count = 0; gc_count = 0; prev_has_heavy = cur_has_heavy;
        fprintf(stderr, "[%lld] epd: dark_page=%d (dark=%d%% mid=%d%% vis=%d eclipse=%d) -> full transition flash\n",
                now_ms(), g_dark_page, dark_pct, mid_pct, body_vis, g_has_eclipse && g_eclipse_en);
        return push_region(0, 0, W, H, M_FULL) < 0 ? -3 : 0;
    }
#endif
    if (!prev_valid || force_full) {
        if (mode == M_FULL) { flip_count = 0; gc_count = 0; }
#ifdef FBINK_FOR_KOBO
        prev_has_heavy = cur_has_heavy;
#endif
        return push_region(0, 0, W, H, mode) < 0 ? -3 : 0;
    }
    int cy0[MAXCL + 1], cy1[MAXCL + 1], cx0[MAXCL + 1], cx1[MAXCL + 1], nc = 0;
    int sy0[MAXCL + 1], sy1[MAXCL + 1], sx0[MAXCL + 1], sx1[MAXCL + 1], ns = 0;   /* the same, rows with visible changes only */
    struct timespec td0, td1;
    clock_gettime(CLOCK_MONOTONIC, &td0);
    uint8_t badge_row[bg_restore_pending ? W : 1];
    for (int y = fy0; y < fy1; y++) {
        const uint8_t *a = cur_y8 + (size_t)y * W, *b = prev_y8 + (size_t)y * W;
        if (bg_restore_pending && y >= bg_py0 && y < bg_py1) {
            /* Force the badge rectangle into this diff while keeping prev_y8 usable if the frame is deferred. */
            memcpy(badge_row, b, W);
            for (int x = bg_px0; x < bg_px1; x++) badge_row[x] = (uint8_t)~a[x];
            b = badge_row;
        }
        if (!memcmp(a + px0, b + px0, px1 - px0)) continue;
        int xa = px0, xb = px1 - 1;
        while (xa + 4 <= px1) {
            uint32_t va, vb;
            memcpy(&va, a + xa, sizeof(va));
            memcpy(&vb, b + xa, sizeof(vb));
            if (va != vb) break;
            xa += 4;
        }
        while (xa < px1 && a[xa] == b[xa]) xa++;
        while (xb >= xa + 4) {
            uint32_t va, vb;
            memcpy(&va, a + xb - 3, sizeof(va));
            memcpy(&vb, b + xb - 3, sizeof(vb));
            if (va != vb) break;
            xb -= 4;
        }
        while (xb > xa && a[xb] == b[xb]) xb--;
        if (g_tolerant && !fast_scroll && row_sig(a, b, xa, xb + 1, y)) {
            if (ns > 0 && y - sy1[ns - 1] <= CLGAP) {
                sy1[ns - 1] = y + 1;
                if (xa < sx0[ns - 1]) sx0[ns - 1] = xa;
                if (xb + 1 > sx1[ns - 1]) sx1[ns - 1] = xb + 1;
            } else if (ns < MAXCL) {
                sy0[ns] = y; sy1[ns] = y + 1; sx0[ns] = xa; sx1[ns] = xb + 1; ns++;
            } else {
                sy1[ns - 1] = y + 1;
                if (xa < sx0[ns - 1]) sx0[ns - 1] = xa;
                if (xb + 1 > sx1[ns - 1]) sx1[ns - 1] = xb + 1;
            }
        }
        if (nc > 0 && y - cy1[nc - 1] <= CLGAP) {
            cy1[nc - 1] = y + 1;
            if (xa < cx0[nc - 1]) cx0[nc - 1] = xa;
            if (xb + 1 > cx1[nc - 1]) cx1[nc - 1] = xb + 1;
        } else if (nc < MAXCL) {
            cy0[nc] = y; cy1[nc] = y + 1; cx0[nc] = xa; cx1[nc] = xb + 1; nc++;
        } else {   /* too many pieces: fold the rest into the last one */
            cy1[nc - 1] = y + 1;
            if (xa < cx0[nc - 1]) cx0[nc - 1] = xa;
            if (xb + 1 > cx1[nc - 1]) cx1[nc - 1] = xb + 1;
        }
    }
    clock_gettime(CLOCK_MONOTONIC, &td1);
    long total = 0, flip_total = 0;
    for (int i = 0; i < nc; i++) total += (long)(cx1[i] - cx0[i]) * (cy1[i] - cy0[i]);
    if (g_tolerant && !fast_scroll) for (int i = 0; i < ns; i++) flip_total += (long)(sx1[i] - sx0[i]) * (sy1[i] - sy0[i]);
    else flip_total = total;
    /* the box around the visible change, for page_like() */
    int vbx0 = W, vby0 = H, vbx1 = 0, vby1 = 0, vrows = 0;
    for (int i = 0; i < ((g_tolerant && !fast_scroll) ? ns : nc); i++) {
        int a0 = (g_tolerant && !fast_scroll) ? sx0[i] : cx0[i], a1 = (g_tolerant && !fast_scroll) ? sx1[i] : cx1[i];
        int b0 = (g_tolerant && !fast_scroll) ? sy0[i] : cy0[i], b1 = (g_tolerant && !fast_scroll) ? sy1[i] : cy1[i];
        if (a0 < vbx0) vbx0 = a0;
        if (a1 > vbx1) vbx1 = a1;
        if (b0 < vby0) vby0 = b0;
        if (b1 > vby1) vby1 = b1;
        vrows += b1 - b0;
    }
    if (g_tlog)
        fprintf(stderr, "[%lld] epd: frame page=%d rows=%d-%d changed=%d area=%ld%% visible=%ld%% diff=%lld us (%lld ms)\n", now_ms(), frame.page, fy0, fy1, nc,
                total * 100 / ((long)W * H), flip_total * 100 / ((long)W * H),
                (long long)(td1.tv_sec - td0.tv_sec) * 1000000LL + (td1.tv_nsec - td0.tv_nsec) / 1000, now_ms() - tc0);
    if (nc == 0) return 0;    /* nothing changed */
    int big = flip_total * 100 >= (long)W * H * page_pct;
    long long t = now_ms();
    g_scroll = mode == M_AUTO && scroll_active(t);
    int newflip = flip_gap_ms <= 0 || t - last_big_ms >= flip_gap_ms;
    /* 2-frame reader turns (body + footer) are common: keep the first two large frames on 16-gray REAGL instead of
       degrading straight to a 1-bit DU burst; only 3+ continuous large frames count as a burst. */
    static int big_streak = 0;
    int next_big_streak = big_streak;
    if (big && mode == M_AUTO && !g_scroll) {
        if (last_big_ms > 0 && t - last_big_ms < flip_gap_ms) next_big_streak = big_streak + 1;
        else next_big_streak = 0;
    } else if (mode == M_FULL || g_scroll) {
        next_big_streak = 0;
    }
    int burst = !g_scroll && burst_du_ms > 0 && mode == M_AUTO && big &&
                last_big_ms > 0 && t - last_big_ms < flip_gap_ms && next_big_streak >= 2;
    /* big_streak / last_big_ms are committed only where a frame is actually pushed (below): a deferred frame
       (pace / hold / flash-when-still / spinner / micro-tick) must not age the burst or the flip gap. */
    /* touch scroll: one update in flight - while any refresh still runs, the frame waits for it (the newest one goes out
       when the panel reports done). PACE: only when the frame mostly lands on the part that is still refreshing */
    if (g_scroll && waiter_on && may_pace && busy_any(now_ms())) { n_scroll_paced++; return 2; }
    if (newwin_until && mode == M_AUTO && !g_scroll) {    /* NEWWIN: the new app's first page gets a full flash */
        if (now_ms() >= newwin_until) newwin_until = 0;
        else if (big) {
            newwin_until = 0; flip_count = 0; gc_count = 0; n_newwin++;
            if (g_tlog) fprintf(stderr, "[%lld] epd: new window: full flash\n", now_ms());
            int rc = push_region(0, 0, W, H, M_FULL);
            if (rc == 0) {
                big_streak = 0;
#ifdef FBINK_FOR_KOBO
                prev_has_heavy = cur_has_heavy;
#endif
            }
            return rc < 0 ? -3 : 0;
        }
    }
    if (pace && may_pace && mode != M_FULL && !g_scroll) {
        long ov = 0;
        long long nowt = now_ms();
        for (int i = 0; i < nc; i++) ov += busy_overlap(cx0[i], cy0[i], cx1[i], cy1[i], nowt);
        if (ov * 2 >= total) return 2;
    }
    /* a small change: let the caller wait a moment for the frame that usually follows (prev_y8 is untouched, so the next
       call diffs against what is really on the panel) */
    if (may_hold && hold_ms > 0 && mode == M_AUTO && !g_scroll && total < (long)W * H * hold_pct / 100) return 1;
#ifdef FBINK_FOR_KOBO
    /* Coalesce status-bar-only micro-ticks (clock/battery within top/bottom 56px strip, <=360px wide) during active
       reading (<180s since last page turn): leaving prev_y8 untouched lets the next page turn flush the status bar
       together in a single EPDC update instead of waking the controller mid-page. */
    if (!flush && mode == M_AUTO && !force_full && !g_scroll && nc == 1 &&
        (cy1[0] <= 56 || cy0[0] >= H - 56) && (cx1[0] - cx0[0]) <= 360 &&
        last_big_ms > 0 && now_ms() - last_big_ms < 180000) {
        return -2;
    }
    /* Loading-spinner throttle: repeated small-box redraws (<=180x180 px overlapping the same spot within 500 ms)
       are throttled to once per 600 ms so single-core CPU stays free for TypeSetting and center ghosting is avoided. */
    if (mode == M_AUTO && !force_full && !g_scroll && nc == 1) {
        int sw = cx1[0] - cx0[0], sh = cy1[0] - cy0[0];
        if (sw <= 180 && sh <= 180) {
            long long now_sp = now_ms();
            int same = sp_valid && (now_sp - sp_last_ms < 500) &&
                       abs(cx0[0] - sp_x0) <= 48 && abs(cy0[0] - sp_y0) <= 48 &&
                       abs(sw - sp_w) <= 48 && abs(sh - sp_h) <= 48;
            if (same) {
                sp_hits++;
                if (!flush && sp_hits >= 2 && now_sp - sp_drawn_ms < 600) {
                    sp_last_ms = now_sp;
                    n_spinner_skip++;
                    return -2;
                }
                sp_drawn_ms = now_sp;
            } else {
                sp_hits = 1;
                sp_drawn_ms = now_sp;
            }
            sp_x0 = cx0[0]; sp_y0 = cy0[0]; sp_w = sw; sp_h = sh;
            sp_last_ms = now_sp; sp_valid = 1;
        } else {
            sp_valid = 0; sp_hits = 0;
        }
    } else if (nc > 1 || mode == M_FULL) {
        sp_valid = 0; sp_hits = 0;
    }
#endif
    /* 整页变化：交给控制器做翻页动画，而不是拆成几块硬刷。SWIPE 命令可以强制下一次整页变化动画。 */
    if (once_dir >= 0 && now_ms() > once_until) { once_dir = -1; anim_next = 0; }
    /* "full refresh every N pages": count only big changes (a page turn), not every small update, and a burst of them
       (an animated page turn, a scroll) only once. The animation path counts too, otherwise it would never flash. */
    g_burst = burst;
    if (g_burst) burst_last_ms = t;
    int post_scroll = g_scroll || g_burst || scroll_recent(now_ms());
    int count_flip = !flush && !post_scroll && flash_every > 0 && flip_total > (long)W * H * page_pct / 100;
    int flipped = 0;
    if (mode == M_FULL) { flip_count = 0; gc_count = 0; }
    else if (count_flip &&
             (!flip_count_on || (flip_input_ms > 0 && now_ms() - last_input_ms >= flip_input_ms))) {
        if (g_tlog)
            fprintf(stderr, "[%lld] epd: flip not counted (%s)\n", now_ms(), flip_count_on ? "no input before it" : "FLIPCOUNT 0");
    }
    else if (count_flip && !page_like(vbx0, vby0, vbx1, vby1, vrows)) {
        if (g_tlog)
            fprintf(stderr, "[%lld] epd: flip not counted (%dx%d+%d+%d, rows %d: not a page%s)\n", now_ms(), vbx1 - vbx0, vby1 - vby0, vbx0, vby0, vrows,
                    (hint_until && now_ms() < hint_until) || now_ms() < noflip_until ? ", keyboard / panel hint" : "");
    }
    else if (count_flip) {
        flipped = 1;
        if (newflip && ++flip_count >= flash_every) { flip_count = 0; gc_count = 0; g_burst = 0; return 3; }   /* the caller flashes the settled picture */
        if (g_tlog)
            fprintf(stderr, "[%lld] epd: flip %s %d/%d\n", t, newflip ? "new" : "same", flip_count, flash_every);
    }
    /* GCN: refreshes that are not page turns, counted per drawn (already merged) frame, also get a full flash now and then */
    if (!flush && gc_every > 0 && mode == M_AUTO && !post_scroll && !flipped && total * 100 >= (long)W * H * 3 && ++gc_count >= gc_every) {
        gc_count = 0; flip_count = 0; g_burst = 0; n_gcn++;
        if (g_tlog) fprintf(stderr, "[%lld] epd: GCN %d reached: flash when still\n", now_ms(), gc_every);
        return 3;
    }
#ifdef FBINK_FOR_KOBO
    /* KOReader-style heavy-image/dark-block leave cleanup: when leaving a page with a large illustration or heavy
       dark block (and the user did not disable flashing via KFB_FLASH=0), upgrade the next page turn to a quiet
       full flash (GC16 in light mode, GCK16 in dark mode) to wipe persistent grayscale ghosting. */
    if (!flush && g_heavy_flash_en && flash_every > 0 && mode == M_AUTO && !post_scroll && prev_has_heavy &&
        (flipped || flip_total * 100 >= (long)W * H * 50) && now_ms() - last_heavy_flash >= 1500) {
        last_heavy_flash = now_ms();
        flip_count = 0; gc_count = 0; g_burst = 0; n_heavy_flash++;
        fprintf(stderr, "[%lld] epd: leaving heavy image/dark page (cur_heavy=%d) -> flash when still\n",
                last_heavy_flash, cur_has_heavy);
        return 3;
    }
#endif
    {
        int rm = reagl_min;
        if (hint_until && now_ms() < hint_until) { if (hint_pct < rm) rm = hint_pct; }
        else hint_until = 0;
        frame_big = total * 100 >= (long)W * H * rm;
        if (rm != reagl_min && g_tlog)
            fprintf(stderr, "[%lld] epd: hint reagl-min %d%% (changed %ld%%)\n", now_ms(), rm, total * 100 / ((long)W * H));
    }
#ifdef FBINK_FOR_KOBO
    {
        long long now_a = now_ms();
        int wy0 = cy0[0], wy1 = cy1[nc - 1];
        if (wy1 - wy0 >= H * 80 / 100) { wy0 = 0; wy1 = H; }
        int reader_anim_ok = anim_mode && g_reader_mode &&
                             g_last_dir_ms > g_reader_enter_ms &&
                             (now_a - g_last_dir_ms) < 2500 &&
                             flip_total > (long)W * H * anim_min_pct / 100 &&
                             page_like(vbx0, vby0, vbx1, vby1, vrows) &&
                             !kobo_is_overlay_dismiss(0, wy0, W, wy1);
        if (mode != M_FULL && !g_scroll && !g_burst && (anim_next || reader_anim_ok)) {
            /* Kobo strip-wipe page turn: reveal across disjoint 16px-aligned strips (see kobo_wipe_y8).
               Gated strictly to active reading-page turns so non-reader UI transitions never animate. */
            if (reader_anim_ok) g_last_dir_ms = 0;
            anim_next = 1;
            int wm = M_AUTO;
            if (mode == M_AUTO && ui_mode != 2 && (frame_big || ((ui_mode == 1 || ui_mode == 3) && flip_total * 100 >= (long)W * H * page_pct)))
                wm = M_REAGL;
            int rc = push_region(0, wy0, W, wy1, wm);
            if (rc == 0) {
                prev_has_heavy = cur_has_heavy;
                big_streak = next_big_streak;
                if (mode != M_FULL && big) last_big_ms = t;
            }
            frame_big = 0; g_burst = 0;
            return rc < 0 ? -3 : 0;
        }
    }
#else
    {
        long long now_a = now_ms();
        int reader_anim_ok = anim_mode && g_reader_mode &&
                             g_last_dir_ms > g_reader_enter_ms &&
                             (now_a - g_last_dir_ms) < 2500 &&
                             flip_total > (long)W * H * anim_min_pct / 100 &&
                             page_like(vbx0, vby0, vbx1, vby1, vrows);
        if (g_is_mtk && mode != M_FULL && !g_scroll && (anim_next || reader_anim_ok)) {
            if (reader_anim_ok) g_last_dir_ms = 0;
            /* 整页变化交给硬件滑动动画；到 KFB_FLASH 页数时上面已经改成停下来以后整屏闪刷 */
            anim_next = 1;
            int rc = push_region(0, 0, W, H, M_AUTO);
            if (rc == 0) {
                big_streak = next_big_streak;
                if (mode != M_FULL && big) last_big_ms = t;
            }
            frame_big = 0; g_burst = 0;
            return rc < 0 ? -3 : 0;
        }
    }
#endif
    /* Merge multiple dirty bands during scroll/burst or page turns so the page updates atomically without tearing. */
    if (mode == M_AUTO && nc > 1 && (g_scroll || g_burst || (ui_mode != 2 &&
        (frame_big || ((ui_mode == 1 || ui_mode == 3 || !g_is_mtk) && flip_total * 100 >= (long)W * H * page_pct))))) {
        int n0 = nc;
        for (int i = 1; i < nc; i++) {
            if (cx0[i] < cx0[0]) cx0[0] = cx0[i];
            if (cy0[i] < cy0[0]) cy0[0] = cy0[i];
            if (cx1[i] > cx1[0]) cx1[0] = cx1[i];
            if (cy1[i] > cy1[0]) cy1[0] = cy1[i];
        }
        nc = 1;
        if ((ui_mode == 1 || ui_mode == 3) && !g_burst && !g_scroll) mode = M_REAGL;
        if (g_tlog)
            fprintf(stderr, "[%lld] epd: %s: %d strips -> one %dx%d refresh%s\n", now_ms(),
                    (g_scroll || g_burst) ? "scroll merge" : "page turn",
                    n0, cx1[0] - cx0[0], cy1[0] - cy0[0],
                    mode == M_REAGL ? " (REAGL)" : "");
    } else if (mode == M_AUTO && !g_burst && !g_scroll && (ui_mode == 1 || ui_mode == 3) && nc == 1 && flip_total * 100 >= (long)W * H * page_pct) {
        mode = M_REAGL;     /* one region already: still a page turn, same non-flashing waveform */
    }
    if (g_burst) {
        burst_dirty = 1;
        if (g_tlog) fprintf(stderr, "[%lld] epd: burst: DU, 16-gray pass when still\n", now_ms());
    }
    if (g_scroll) {
        scroll_frames++; n_scroll_frames++; scroll_last = now_ms(); scroll_dirty = 1;
        if (g_tlog) fprintf(stderr, "[%lld] epd: scroll frame %d%s\n", now_ms(), scroll_frames, scroll_on ? "" : " (fling)");
    }
    int failed = 0;
    if (nc > 1) busy_hold_enter();
    for (int i = 0; i < nc; i++) {
        int rm = mode;
#ifdef FBINK_FOR_KOBO
        if (rm == M_AUTO && !g_scroll && !g_burst && ui_mode != 2 &&
            kobo_is_overlay_dismiss(cx0[i], cy0[i], cx1[i], cy1[i])) {
            rm = M_REAGL;
        }
#endif
        if (push_region(cx0[i], cy0[i], cx1[i], cy1[i], rm) < 0) failed = 1;
    }
    if (nc > 1) busy_hold_leave();
    if (!failed) {
        big_streak = next_big_streak;
        if (mode != M_FULL && big) last_big_ms = t;
    }
#ifdef FBINK_FOR_KOBO
    if (!failed && !g_scroll && (mode == M_FULL || flip_total * 100 >= (long)W * H * page_pct))
        prev_has_heavy = cur_has_heavy;
#endif
    frame_big = 0; g_burst = 0; g_scroll = 0;
    return failed ? -3 : 0;
}

/* ---- gesture badge (BADGE command, docs/gesture-hint.md) ------------------------------------------------------------
   A small "方块" box (white, black double frame, offset shadow, line icon, small English caps over a bold Chinese label,
   optional second line) that the host shows for a gesture. Drawn here, by the bridge, so it shows even when Android or
   the app in front hangs. 1-bit pixels, sent with DU (fast, no flash); the panel under it is not recorded in prev_y8,
   and when the time is up the rectangle is drawn again from the current Android picture (GL16, only changed pixels).
   Android frames that land while it is up are drawn as usual and the badge is put back on top right after them.
       BADGE <ms> <pos> <icon> <caps>|<label>[|<line 2>]     pos: t b l r tl tr bl br (logical picture), ms 100..10000
       BADGE 0                                              take it down now
   Glyphs and icons come from badge_font.h (tools/gen-badge-font.py); characters without a glyph are skipped. */
#include "badge_font.h"
#define BG_TRANSP 0x7f     /* logical badge pixel that shows the picture underneath (the notches next to the shadow) */
static uint8_t *bg_log = NULL;                 /* the badge in the logical picture: bg_lw x bg_lh, 0 / 255 / BG_TRANSP */
static int bg_lw, bg_lh, bg_lx, bg_ly;         /* size and logical position */
static int bg_on = 0, bg_req = 0;              /* shown (or due) / must be (re)drawn at the next loop turn */
static int bg_is_launch = 0;
static long long bg_until = 0;
static unsigned long bg_sent = 0;              /* n_sent right after our last draw: anything sent since may have covered it */

static const struct bg_glyph *bg_find(const struct bg_font *f, uint32_t cp)
{
    int lo = 0, hi = f->n - 1;
    while (lo <= hi) {
        int m = (lo + hi) / 2;
        if (f->g[m].cp == cp) return &f->g[m];
        if (f->g[m].cp < cp) lo = m + 1; else hi = m - 1;
    }
    return NULL;
}
static uint32_t bg_utf8(const char **s)
{
    const unsigned char *p = (const unsigned char *)*s;
    uint32_t c = *p++;
    if (c >= 0xf0 && p[0] && p[1] && p[2]) { c = ((c & 7) << 18) | ((p[0] & 63u) << 12) | ((p[1] & 63u) << 6) | (p[2] & 63u); p += 3; }
    else if (c >= 0xe0 && p[0] && p[1]) { c = ((c & 15) << 12) | ((p[0] & 63u) << 6) | (p[1] & 63u); p += 2; }
    else if (c >= 0xc0 && p[0]) { c = ((c & 31) << 6) | (p[0] & 63u); p += 1; }
    *s = (const char *)p;
    return c;
}
static int bg_text_w(const struct bg_font *f, const char *s)
{
    int w = 0;
    while (*s) { const struct bg_glyph *g = bg_find(f, bg_utf8(&s)); if (g) w += g->adv; }
    return w;
}
static void bg_text(const struct bg_font *f, const char *s, int x, int y, int maxx)
{
    while (*s) {
        const struct bg_glyph *g = bg_find(f, bg_utf8(&s));
        if (!g) continue;
        if (x + g->w > maxx) break;
        int rb = (g->w + 7) / 8;
        for (int j = 0; j < f->h; j++)
            for (int i = 0; i < g->w; i++)
                if (f->bits[g->off + (size_t)j * rb + i / 8] & (0x80 >> (i & 7))) bg_log[(size_t)(y + j) * bg_lw + x + i] = 0;
        x += g->adv;
    }
}
static void bg_fill(int x0, int y0, int x1, int y1, uint8_t v)
{
    for (int y = y0; y < y1; y++) memset(bg_log + (size_t)y * bg_lw + x0, v, (size_t)(x1 - x0));
}
/* lay the badge out in the logical picture; text = "caps|label|line 2" */
static void bg_build(const char *pos, const char *icon, char *text)
{
    char *caps = text, *label = strchr(text, '|'), *sub = NULL;
    if (label) { *label++ = 0; sub = strchr(label, '|'); if (sub) *sub++ = 0; } else { label = caps; caps = ""; }
    const int FR = 3, GAP = 4, IN = 2, PAD = 20, SH = 8, ICG = 18;   /* outer frame, gap, inner frame, padding, shadow, icon gap */
    int vlw = g_rot % 180 ? H : VW, vlh = g_rot % 180 ? VW : H;      /* visible logical size */
    int tw = bg_text_w(&bg_label, label), cw = bg_text_w(&bg_cap, caps), sw = sub ? bg_text_w(&bg_sub, sub) : 0;
    int colw = tw > cw ? tw : cw;
    int toph = (caps[0] ? bg_cap.h + 2 : 0) + bg_label.h;
    if (toph < BG_ICON) toph = BG_ICON;
    int innerw = BG_ICON + ICG + colw;
    if (sw > innerw) innerw = sw;
    int innerh = toph + (sub ? 10 + bg_sub.h : 0);
    int edge = FR + GAP + IN + PAD;
    int bw = innerw + 2 * edge, bh = innerh + 2 * edge;
    if (bw + SH > vlw - 32) bw = vlw - 32 - SH;
    bg_lw = bw + SH; bg_lh = bh + SH;
    free(bg_log);
    bg_log = malloc((size_t)bg_lw * bg_lh);
    if (!bg_log) { bg_on = 0; return; }
    memset(bg_log, BG_TRANSP, (size_t)bg_lw * bg_lh);
    bg_fill(SH, SH, bg_lw, bg_lh, 0);                     /* shadow */
    bg_fill(0, 0, bw, bh, 0);                             /* outer frame */
    bg_fill(FR, FR, bw - FR, bh - FR, 255);
    bg_fill(FR + GAP, FR + GAP, bw - FR - GAP, bh - FR - GAP, 0);   /* inner frame */
    bg_fill(FR + GAP + IN, FR + GAP + IN, bw - FR - GAP - IN, bh - FR - GAP - IN, 255);
    const uint8_t *ib = NULL;
    for (size_t k = 0; k < sizeof(bg_icons) / sizeof(bg_icons[0]); k++) if (!strcmp(bg_icons[k].name, icon)) ib = bg_icons[k].bits;
    int ix = edge, iy = edge + (toph - BG_ICON) / 2, rb = (BG_ICON + 7) / 8;
    if (ib)
        for (int j = 0; j < BG_ICON; j++)
            for (int i = 0; i < BG_ICON; i++)
                if (ib[j * rb + i / 8] & (0x80 >> (i & 7))) bg_log[(size_t)(iy + j) * bg_lw + ix + i] = 0;
    int tx = ix + (ib ? BG_ICON + ICG : 0), ty = edge + (toph - ((caps[0] ? bg_cap.h + 2 : 0) + bg_label.h)) / 2;
    if (caps[0]) { bg_text(&bg_cap, caps, tx, ty, bw - edge); ty += bg_cap.h + 2; }
    bg_text(&bg_label, label, tx, ty, bw - edge);
    if (sub) bg_text(&bg_sub, sub, edge, edge + toph + 10, bw - edge);
    /* near the edge / corner the gesture started from, clear of the status bar and of a finger held in a corner */
    const int M = 28, TOPY = 96, CORNER = 200;
    int cx = (vlw - bg_lw) / 2, cy = (vlh - bg_lh) / 2;
    if (!strcmp(pos, "b")) { bg_lx = cx; bg_ly = vlh - bg_lh - TOPY; }
    else if (!strcmp(pos, "l")) { bg_lx = M; bg_ly = cy; }
    else if (!strcmp(pos, "r")) { bg_lx = vlw - bg_lw - M; bg_ly = cy; }
    else if (!strcmp(pos, "tl")) { bg_lx = M; bg_ly = CORNER; }
    else if (!strcmp(pos, "tr")) { bg_lx = vlw - bg_lw - M; bg_ly = CORNER; }
    else if (!strcmp(pos, "bl")) { bg_lx = M; bg_ly = vlh - bg_lh - CORNER; }
    else if (!strcmp(pos, "br")) { bg_lx = vlw - bg_lw - M; bg_ly = vlh - bg_lh - CORNER; }
    else { bg_lx = cx; bg_ly = TOPY; }
    if (bg_lx < 0) bg_lx = 0;
    if (bg_ly < 0) bg_ly = 0;
}
/* put the panel rectangle back to the Android picture (16 gray levels, only the pixels that differ change) */
static void bg_restore(void)
{
    if (!bg_drawn) return;
    bg_drawn = 0;
    if (prev_valid) {
        /* cur_y8 may contain a deferred frame. Restore the picture already on the panel. */
        g_cleaning = 1;
        const uint8_t *picture = bg_restore_pending ? prev_y8 : cur_y8;
        if (push_region_from(picture, bg_px0, bg_py0, bg_px1, bg_py1, M_CLEAN) < 0) need_full = 1;
        g_cleaning = 0;
    }
    bg_restore_pending = 0;
}
/* map the logical badge onto the panel (rotation, inversion, the picture under the transparent pixels) and send it */
static void bg_draw(void)
{
    int px, py, pw, ph;
    rot_rect(bg_lx, bg_ly, bg_lw, bg_lh, &px, &py, &pw, &ph);
    int x0 = px & ~7, x1 = (px + pw + 7) & ~7, y0 = py, y1 = py + ph;
    if (x0 < 0) x0 = 0;
    if (y0 < 0) y0 = 0;
    if (x1 > W) x1 = W;
    if (y1 > H) y1 = H;
    if (x1 <= x0 || y1 - y0 < 8) return;
    if (bg_drawn && (bg_px0 < x0 || bg_py0 < y0 || bg_px1 > x1 || bg_py1 > y1)) bg_restore();   /* the old one sticks out */
    int w = x1 - x0, h = y1 - y0;
    if (h <= 0 || (size_t)w > SIZE_MAX / (size_t)h) return;
    uint8_t *buf = malloc((size_t)w * h);
    if (!buf) return;
    for (int j = 0; j < h; j++) memcpy(buf + (size_t)j * w, cur_y8 + (size_t)(y0 + j) * W + x0, (size_t)w);
    for (int j = 0; j < bg_lh; j++)
        for (int i = 0; i < bg_lw; i++) {
            uint8_t v = bg_log[(size_t)j * bg_lw + i];
            if (v == BG_TRANSP) continue;
            int lx = bg_lx + i, ly = bg_ly + j, qx, qy;
            switch (g_rot) {
            case 90:  qx = VW - 1 - ly; qy = lx; break;
            case 180: qx = VW - 1 - lx; qy = H - 1 - ly; break;
            case 270: qx = ly; qy = H - 1 - lx; break;
            default:  qx = lx; qy = ly; break;
            }
            if (qx < x0 || qx >= x1 || qy < y0 || qy >= y1) continue;
            buf[(size_t)(qy - y0) * w + (qx - x0)] = g_invert ? (uint8_t)(255 - v) : v;
        }
    FBInkConfig c = cfg;
    c.dithering_mode = HWD_PASSTHROUGH;     /* already 1-bit */
    c.ignore_alpha = true;
    c.no_refresh = false;
    set_wfm(&c, M_DU, WFM_DU);
    long long t0 = now_ms();
    if (g_cfa || g_rawmtk) c.no_refresh = true;
    int rc = fbink_print_raw_data(fbfd, buf, w, h, (size_t)w * h, (short)x0, (short)y0, &c);
    if ((g_cfa || g_rawmtk) && rc >= 0) rc = refresh_cfa(x0, y0, w, h, &c);
    free(buf);
    fprintf(stderr, "[%lld] epd: badge %dx%d+%d+%d -> %d (%lld ms)\n", t0, w, h, x0, y0, rc, now_ms() - t0);
    if (rc < 0) return;
    n_sent++;
#ifdef FBINK_FOR_KOBO
    busy_add(x0, y0, w, h, t0, kobo_wait_delay_ms(WFM_DU, 0));
#else
    busy_add(x0, y0, w, h, t0, 0);
#endif
    bg_sent = n_sent;
    bg_px0 = x0; bg_py0 = y0; bg_px1 = x1; bg_py1 = y1; bg_drawn = 1;
}
/* BADGE line (after "BADGE") */
static void bg_command(const char *args, int is_launch)
{
    int ms = 0, n = 0;
    char pos[8] = "", icon[24] = "";
    if (sscanf(args, "%d%n", &ms, &n) < 1) return;
    if (ms <= 0) { if (bg_on) { bg_is_launch = 0; bg_until = 0; } return; }
    int n2 = 0;
    if (sscanf(args + n, " %7s %23s %n", pos, icon, &n2) < 2 || !n2) return;
    char text[512];
    snprintf(text, sizeof(text), "%s", args + n + n2);
    if (ms < 100) ms = 100;
    if (ms > 10000) ms = 10000;
    bg_build(pos, icon, text);
    if (!bg_log) return;
    bg_is_launch = is_launch;
    bg_on = 1; bg_req = 1; bg_until = now_ms() + ms;
}
/* once per loop turn, before waiting: draw a new badge, put it back on top of refreshes sent since, take it down when
   its time is up. Not while the screensaver / boot splash owns the panel. */
static void bg_tick(const char *sleepf)
{
    if (!bg_on && !bg_restore_pending) return;
    if (sleep_active(sleepf) || !prev_valid) { bg_on = bg_is_launch = bg_drawn = bg_restore_pending = 0; return; }   /* the next frame redraws everything */
    if (bg_restore_pending) bg_restore();
    if (!bg_on) return;
    if (!bg_is_launch && now_ms() >= bg_until) { bg_on = 0; bg_restore(); return; }
    if (bg_req || n_sent != bg_sent) { bg_req = 0; bg_draw(); }
}
/* ---- end of gesture badge ---- */

/* ---- app launch: keep the last picture over the starting window (LAUNCH) ---- */
static long long launch_until = 0, launch_t0 = 0, launch_sent = 0;
static int launch_rows = 0;     /* page_blank: share of sampled rows with content, per mille (for the timing log) */
static int launch_badged = 0;
static unsigned long n_launch_held = 0;
/* one flat colour, apart from a narrow band (a status bar / the navigation bar drawn into the same buffer): sample every
   4th row and column; a row counts as content when some sample differs from the most common value by more than 24.
   A real screen - even a sparse login page - has content on far more than 6 % of the rows. */
static int page_blank(const uint8_t *shm, uint32_t fmt, int page)
{
    if (g_rot) return 0;
    struct shared_frame frame = pin_frame(shm, fmt, page);
    const uint8_t *img = frame.pixels;
    if (!img) return 0;
    int bpp = frame.fmt == VD_Y8_FMT_Y8 ? 1 : 4;
    int hist[16] = {0};
    for (int y = 0; y < H; y += 64)
        for (int x = 0; x < W; x += 64) { const uint8_t *p = img + ((size_t)y * W + x) * bpp; hist[(bpp == 1 ? p[0] : (p[0] * 77 + p[1] * 150 + p[2] * 29) >> 8) >> 4]++; }
    int bi = 0;
    for (int i = 1; i < 16; i++) if (hist[i] > hist[bi]) bi = i;
    int dom = bi * 16 + 8, rows = 0, crow = 0;
    for (int y = 0; y < H; y += 4) {
        rows++;
        const uint8_t *r = img + (size_t)y * W * bpp;
        for (int x = 0; x < W; x += 4) {
            const uint8_t *p = r + (size_t)x * bpp;
            int v = bpp == 1 ? p[0] : (p[0] * 77 + p[1] * 150 + p[2] * 29) >> 8;
            if (v - dom > 24 || dom - v > 24) { crow++; break; }
        }
    }
    unpin_frame(frame);
    launch_rows = rows ? crow * 1000 / rows : 0;
    return crow * 100 < rows * 6;
}
/* Let a frame drawn this loop cover the badge, or restore the old picture at the next badge tick. */
static void launch_end(const char *why)
{
    if (!launch_until) return;
    long long held = launch_t0 ? now_ms() - launch_t0 : 0;
    launch_until = 0;
    if (launch_badged && bg_is_launch) { bg_on = bg_is_launch = 0; bg_restore_pending = bg_drawn; }
    if (launch_t0) fprintf(stderr, "[%lld] epd: launch hold ended (%s) after %lld ms, badge %d\n", now_ms(), why, held, launch_badged);
    launch_t0 = 0; launch_badged = 0;
}
static void launch_badge(void)
{
    char a[] = "5000 t app LOADING|加载中";
    launch_badged = 1;
    bg_command(a, 1);
}

/* the quality pass (see qpass_ms): one full-quality refresh of the remembered picture area, from what is on the panel
   (prev_y8: a newer frame that is still held back must not be drawn by it) */
static void qp_run(long long now)
{
    int x0 = qp_x0 & ~7, y0 = qp_y0, x1 = (qp_x1 + 7) & ~7, y1 = qp_y1;
    if (x1 > W) x1 = W;
    if (y1 > H) y1 = H;
    int w = x1 - x0, h = y1 - y0, n = qp_n, lq = qp_lowq;
    qp_valid = 0; qp_n = 0; qp_lowq = 0;
    if (w <= 0 || h <= 0 || !prev_valid) return;
    if ((size_t)w > SIZE_MAX / (size_t)h) return;
    uint8_t *tmp = malloc((size_t)w * h);
    if (!tmp) return;
    for (int j = 0; j < h; j++) memcpy(tmp + (size_t)j * w, prev_y8 + (size_t)(y0 + j) * W + x0, (size_t)w);
    fprintf(stderr, "[%lld] epd: quality pass %dx%d+%d+%d (%d refreshes%s, still %lld ms)\n", now, w, h, x0, y0, n,
            lq ? ", low quality" : "", now - qp_last);
    g_cleaning = 1;
    if (push_y8(tmp, x0, y0, w, h, M_QPASS) >= 0) n_qpass++;
    qp_done = now;
    g_cleaning = 0;
    free(tmp);
}

/* VERIFY: convert the whole newest page and compare it with what we think is on the panel (test aid: a frame whose change
   was missed shows up as differing rows) */
static void verify_page(const uint8_t *shm)
{
    if (!prev_valid) { fprintf(stderr, "epd: verify: n/a\n"); return; }
    uint8_t *t = malloc((size_t)W * H);
    if (!t) return;
    struct shared_frame frame = pin_frame(shm, last_fmt, last_page);
    if (!frame.pixels) { free(t); return; }
    if (frame.fmt == VD_Y8_FMT_Y8) {
        conv_y8_rows_to(frame.pixels, t, 0, H);
    } else {
        if (g_rot) {
            memset(t, 0xff, (size_t)W * H);
            rgba_to_y8_rot(frame.pixels, 0, 0, g_rot == 180 ? VW : LW, LH, t);
        } else rgba_to_y8_opaque(frame.pixels, W * 4, 0, 0, W, H, t);
        lightf_pass(t, W, W, H, 0, H);
    }
    unpin_frame(frame);
#ifdef FBINK_FOR_KOBO
    if (g_dark_page && g_dark_crush > 0) kobo_polish_dark_y8(t, (size_t)W * H);
#endif
    long px = 0; int r0 = -1, r1 = -1, x0 = W, x1 = 0;
    for (int y = 0; y < H; y++) {
        const uint8_t *a = t + (size_t)y * W, *b = prev_y8 + (size_t)y * W;
        if (!memcmp(a, b, W)) continue;
        if (r0 < 0) r0 = y;
        r1 = y + 1;
        for (int x = 0; x < W; x++) if (a[x] != b[x]) { px++; if (x < x0) x0 = x; if (x + 1 > x1) x1 = x + 1; }
    }
    if (bg_on || bg_drawn) fprintf(stderr, "epd: verify: (gesture badge up)\n");
    if (r0 < 0) fprintf(stderr, "[%lld] epd: verify page=%d: panel picture matches\n", now_ms(), last_page);
    else fprintf(stderr, "[%lld] epd: verify page=%d: %ld px differ in %dx%d+%d+%d\n", now_ms(), last_page, px, x1 - x0, r1 - r0, x0, r0);
    free(t);
}

#ifdef FBINK_FOR_KOBO
static int framebuffer_permissions(int fd)
{
    struct stat st;
    if (fstat(fd, &st) != 0) return 0;
    if (st.st_uid != 0 || !S_ISREG(st.st_mode)) { errno = EPERM; return 0; }
    return fchown(fd, 0, 1003) == 0 && fchmod(fd, 0664) == 0;
}

/* Publish only complete PNGs. Keep the legacy web reply path inside the
 * root-owned request directory, and never follow or overwrite the output. */
static int save_shot(const char *path, const uint8_t *pixels, int channels)
{
    static const char prefix[] = "/tmp/veradroid/";
    if (strncmp(path, prefix, sizeof(prefix) - 1) != 0) return 0;
    const char *name = path + sizeof(prefix) - 1;
    int web = strncmp(name, "kfb/wa/", 7) == 0;
    if (web) {
        name += 7;
        if (strspn(name, "0123456789abcdef") != 32 || strcmp(name + 32, ".tmp")) return 0;
    } else {
        size_t n = strspn(name, "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.");
        if (n < 5 || name[n] || name[0] == '.' || strstr(name, "..") || strcmp(name + n - 4, ".png"))
            return 0;
    }

    int flags = O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW;
    int dir = open("/tmp/veradroid", flags);
    if (dir < 0) return 0;
    struct stat st;
    int ok = 0;
    if (fstat(dir, &st) != 0 || st.st_uid != 0 || (st.st_mode & 0022)) goto done;
    if (web) {
        int kfb = openat(dir, "kfb", flags);
        if (kfb < 0) goto done;
        int wa = openat(kfb, "wa", flags);
        close(kfb);
        if (wa < 0) goto done;
        close(dir);
        dir = wa;
        if (fstat(dir, &st) != 0 || st.st_uid != 0 || (st.st_mode & 0022)) goto done;
    }
    char tmp[] = "/tmp/veradroid/.shot-XXXXXX";
    int fd = mkstemp(tmp);
    if (fd < 0) goto done;
    FILE *stream = fdopen(fd, "wb");
    if (stream) {
        int len = 0;
        unsigned char *png = stbi_write_png_to_mem(pixels, LW * channels, LW, LH, channels, &len);
        int written = png && len > 0 && fwrite(png, 1, (size_t)len, stream) == (size_t)len;
        STBIW_FREE(png);
        if (fclose(stream) == 0 && written)
            ok = linkat(AT_FDCWD, tmp, dir, name, 0) == 0;
    } else close(fd);
    unlink(tmp);
done:
    close(dir);
    return ok;
}
#else
static int framebuffer_permissions(int fd) { return fchmod(fd, 0666) == 0; }
#endif

static size_t init_y8(const char *shm, int sfd)
{
    char path[600], off[600];
    const char *slash = strrchr(shm, '/');
    int dir_len = slash ? (int)(slash - shm + 1) : 0;
    if (snprintf(path, sizeof(path), "%s-y8", shm) >= (int)sizeof(path) ||
        snprintf(off, sizeof(off), "%.*sy8.off", dir_len, shm) >= (int)sizeof(off)) return 0;

    int enabled = !g_cfa && !g_rawmtk && access(off, F_OK) != 0;
    int rc;
    do { rc = flock(sfd, LOCK_EX); } while (rc < 0 && errno == EINTR);
    if (rc < 0) return 0;
    y8_fd = open(path, O_RDWR | O_CLOEXEC | O_NOFOLLOW | (enabled ? O_CREAT : 0), 0660);
    size_t bytes = 0;
    if (y8_fd >= 0) {
        struct flock lock = { .l_type = F_WRLCK, .l_whence = SEEK_SET, .l_len = 1 };
        do { rc = fcntl(y8_fd, F_SETLKW, &lock); } while (rc < 0 && errno == EINTR);
        int ready = rc == 0 && framebuffer_permissions(y8_fd);
        if (ready && enabled) {
            size_t slot_bytes = ((size_t)LW * LH + 4095) & ~(size_t)4095;
            bytes = VD_Y8_HEADER_BYTES + 2 * slot_bytes;
            struct stat st;
            int same_size = fstat(y8_fd, &st) == 0 && st.st_size == (off_t)bytes;
            if (same_size || ftruncate(y8_fd, (off_t)bytes) == 0) {
                void *map = mmap(NULL, bytes, PROT_READ | PROT_WRITE, MAP_SHARED, y8_fd, 0);
                if (map != MAP_FAILED) {
                    y8_hdr = map;
                    if (same_size && y8_hdr->magic == VD_Y8_MAGIC && y8_hdr->version == VD_Y8_VERSION &&
                        y8_hdr->width == (uint32_t)LW && y8_hdr->height == (uint32_t)LH && y8_hdr->stride == (uint32_t)LW &&
                        y8_hdr->slot_bytes == slot_bytes && y8_hdr->slot_count == 2 &&
                        __atomic_load_n(&y8_hdr->commit_seq, __ATOMIC_ACQUIRE) > 0) {
                        __atomic_store_n(&y8_hdr->reader_slot, VD_Y8_SLOT_NONE, __ATOMIC_RELEASE);
                    } else {
                        uint32_t epoch = (uint32_t)now_ms() | 1u;
                        if (epoch == y8_hdr->epoch) epoch += 2;
                        *y8_hdr = (struct vd_y8_hdr){
                            .magic = VD_Y8_MAGIC, .version = VD_Y8_VERSION,
                            .width = LW, .height = LH, .stride = LW,
                            .slot_bytes = slot_bytes, .slot_count = 2,
                            .active_format = VD_Y8_FMT_RGBX, .rgbx_page = last_page,
                            .reader_slot = VD_Y8_SLOT_NONE, .writer_slot = VD_Y8_SLOT_NONE
                        };
                        __atomic_store_n(&y8_hdr->epoch, epoch, __ATOMIC_RELEASE);
                    }
                }
            }
        }
        if (!y8_hdr) {
            /* Keep the inode for an HWC that already mapped it across a restart. */
            uint32_t disabled = 0;
            if (ready && pwrite(y8_fd, &disabled, sizeof(disabled), 0) != sizeof(disabled))
                perror("epd: disable fb-y8");
            close(y8_fd);
            y8_fd = -1;
            bytes = 0;
        } else lock_rgbx(F_UNLCK);
    }
    flock(sfd, LOCK_UN);
    return bytes;
}

static int punch_rgbx(int sfd)
{
    /* HWC holds a shared lock from prepare through set, including GLES writes. */
    if (flock(sfd, LOCK_EX | LOCK_NB) < 0) return errno == EWOULDBLOCK ? -1 : 0;
    int punched = 0;
    if (shared_format() == VD_Y8_FMT_Y8) {
        if (fb2_fd < 0) fb2_ok();
        int rc = fallocate(sfd, FALLOC_FL_PUNCH_HOLE | FALLOC_FL_KEEP_SIZE, 0, fb_map_sz);
        if (fb2_fd >= 0 && fallocate(fb2_fd, FALLOC_FL_PUNCH_HOLE | FALLOC_FL_KEEP_SIZE,
                                      0, (off_t)LW * LH * 4) < 0)
            rc = -1;
        if (rc == 0) {
            punched = 1;
            fprintf(stderr, "epd: y8 active, punched RGBA fb (%zu KB reclaimed)\n", fb_map_sz / 1024);
        }
    }
    flock(sfd, LOCK_UN);
    return punched;
}

#ifdef FBINK_FOR_KOBO
static void service_wipe(long long now)
{
    if (wipe.active && now >= wipe.deadline && kobo_step_wipe() < 0)
        schedule_submit(last_fmt, last_page, last_seen_seq, M_REAGL, 1, 0);
}
#endif

static int cmd_run(const char *shm, const char *fifo, const char *ctl)
{
    int sfd = open(shm, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0660);
    if (sfd < 0) { perror("epd: open shm"); return 1; }
    if (!framebuffer_permissions(sfd)) { perror("epd: shm permissions"); close(sfd); return 1; }
    if (ftruncate(sfd, (off_t)W * H * 4 * 2) < 0) perror("epd: ftruncate shm");
    cur_y8 = malloc((size_t)W * H);
    prev_y8 = malloc((size_t)W * H);
    if (!cur_y8 || !prev_y8) return 1;
    if (g_rot) memset(cur_y8, 0xff, (size_t)W * H);   /* rotated: columns >= VW are never written */
    struct stat fb_st;
    size_t want_sz = (size_t)LW * LH * 4 * 2;
    size_t panel_sz = (size_t)W * H * 4 * 2;
    if (panel_sz > want_sz) want_sz = panel_sz;
    fb_map_sz = (fstat(sfd, &fb_st) == 0 && fb_st.st_size > 0) ? (size_t)fb_st.st_size : want_sz;
    if (fb_map_sz < (size_t)LW * LH * 4) {
        fprintf(stderr, "epd: shm too small (%zu < %zu)\n", fb_map_sz, (size_t)LW * LH * 4);
        return 1;
    }
    uint8_t *fbmem = mmap(NULL, fb_map_sz, PROT_READ, MAP_SHARED, sfd, 0);
    if (fbmem == MAP_FAILED) { perror("epd: mmap shm"); return 1; }
    mkfifo(fifo, 0666);
    chmod(fifo, 0666);
    int ffd = open(fifo, O_RDWR | O_NONBLOCK);   /* O_RDWR: never see EOF when writers come and go */
    if (ffd < 0) { perror("epd: open fifo"); return 1; }
    char sleepf[512];
    snprintf(sleepf, sizeof(sleepf), "%s/sleep", ctl);
    char fb2_ready[600] = "";
    {   /* started while Android is already running (the bridge was restarted): hwcomposer.kindle notes the page that holds
           the current picture in <dir of shm>/page, so a REDRAW before the next frame shows the right one */
        char pf[600];
        snprintf(pf, sizeof(pf), "%s", shm);
        char *sl = strrchr(pf, '/');
        if (sl && (size_t)(sl - pf) < sizeof(pf) - 8) {
            strcpy(sl, "/page");
            int pfd = open(pf, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
            if (pfd >= 0) {
                struct stat psb;
                char pbuf[16];
                ssize_t pn = -1;
                if (fstat(pfd, &psb) == 0 && S_ISREG(psb.st_mode) && psb.st_nlink == 1 &&
                    (psb.st_uid == 0 || psb.st_uid == 1000))
                    pn = read(pfd, pbuf, sizeof(pbuf) - 1);
                close(pfd);
                if (pn > 0) {
                    int v;
                    pbuf[pn] = 0;
                    if (sscanf(pbuf, "%d", &v) == 1) last_page = v == 2 ? 2 : v & 1;
                }
            }
            strcpy(sl, "/fb2");
            snprintf(fb2path, sizeof(fb2path), "%s", pf);
            strcpy(sl, "/fb2.ok");
            snprintf(fb2_ready, sizeof(fb2_ready), "%s", pf);
        }
    }
    size_t y8_bytes = init_y8(shm, sfd);
    if (fb2_ready[0]) {
        /* Tell HWC that this bridge shows RGBX page 2. Never follow a planted symlink. */
        struct stat okst;
        int okfd = open(fb2_ready, O_WRONLY | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0644);
        if (okfd >= 0 &&
            (fstat(okfd, &okst) != 0 || !S_ISREG(okst.st_mode) ||
             okst.st_uid != 0 || okst.st_nlink != 1)) {
            close(okfd);
            okfd = -1;
        }
        if (okfd < 0) {
            /* A foreign file/symlink raced us: drop it and create a fresh root-owned single-link file. */
            unlink(fb2_ready);
            okfd = open(fb2_ready, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0644);
            if (okfd < 0)
                fprintf(stderr, "epd: cannot create %s: %s\n", fb2_ready, strerror(errno));
        }
        if (okfd >= 0) close(okfd);
    }

    static char tflag[560];
    snprintf(tflag, sizeof(tflag), "%s/timing", ctl);
    timing_flag = tflag;

    char acc[4096];
    size_t alen = 0;
    /* a frame that is not drawn yet: a small change waiting for a possible follow-up frame (held_why 1, until held_until),
       or a frame kept back because the panel is still refreshing that area (held_why 2, until the refresh is reported done;
       held_until is only a safety net) */
    int held_page = -1, held_mode = M_AUTO, held_why = 0;
    uint32_t held_fmt = VD_Y8_FMT_RGBX, held_seq = 0, announced_seq = 0;
    int y8_streak = 0, rgba_punched = 0;
    long long punch_retry_at = -1;
    long long held_until = 0, last_frame_ms = 0, held_t0 = 0;
    if (pipe2(busy_pipe, O_NONBLOCK | O_CLOEXEC) == 0) {
        pthread_condattr_t cattr;
        pthread_mutex_lock(&busy_mu);
        if (pthread_condattr_init(&cattr) == 0) {
            /* Replace the unused default condition variable before starting the waiter. */
            if (pthread_condattr_setclock(&cattr, CLOCK_MONOTONIC) == 0 &&
                pthread_cond_destroy(&busy_cv) == 0) {
                if (pthread_cond_init(&busy_cv, &cattr) == 0) busy_cv_mono = 1;
                else pthread_cond_init(&busy_cv, NULL);
            }
            pthread_condattr_destroy(&cattr);
        }
        pthread_mutex_unlock(&busy_mu);
        pthread_t th;
        if (pthread_create(&th, NULL, waiter_main, NULL) == 0) waiter_on = 1;
    }
    int pfd = waiter_on ? busy_pipe[0] : -1;
    if (shared_format() == VD_Y8_FMT_Y8)
        schedule_submit(VD_Y8_FMT_Y8, last_page, 0, M_REAGL, 1, 0);
    while (!quit) {
#ifdef FBINK_FOR_KOBO
        if (wipe.active && sleep_active(sleepf)) interrupt_wipe();
        if (!wipe.active)
#endif
        bg_tick(sleepf);    /* gesture badge (BADGE) */
        long long nowt = now_ms();
        if (held_page >= 0 && held_why == 4 && (!launch_until || nowt >= launch_until)) {
            launch_end("timeout");
            int hp = held_page;
            held_page = -1;
            if (!sleep_active(sleepf)) {
                req_y0 = -1;
                unsigned long sent = n_sent;
                show_page(fbmem, held_fmt, hp, held_seq, held_mode, 0, 0, 0, 1);
                if (n_sent != sent) last_draw_ms = nowt;
            }
        } else if (held_page < 0 && pending_submit.at && nowt >= pending_submit.at) {
            pending_submit.at = 0;
            if (!sleep_active(sleepf)) {
                pending_submit.attempts++;
                request_pending_rows();
                unsigned long sent = n_sent;
                show_page(fbmem, pending_submit.fmt, pending_submit.page, pending_submit.seq,
                          pending_submit.mode, pending_submit.force_full, 0, 0, 1);
                if (n_sent != sent) last_draw_ms = nowt;
            } else {
                pending_submit.attempts = 0;
                need_full = 1;
                pend_y0 = -1;
            }
        }
        fd_set rf;
        FD_ZERO(&rf);
        FD_SET(ffd, &rf);
        if (pfd >= 0) FD_SET(pfd, &rf);
        int maxfd = ffd > pfd ? ffd : pfd;
        /* no timeout while idle: sleep until the Android side posts something, a refresh finishes or a signal arrives.
           A deadline only while a frame is held back or a clean-up is due. */
        long long deadline = -1;
        nowt = now_ms();
#ifdef FBINK_FOR_KOBO
        if (wipe.active) deadline = wipe.deadline;
        else {
#endif
        if (held_page >= 0) deadline = held_until;
        else if (clean_active() && cl_valid && !scroll_dirty && !scroll_active(nowt)) {
            long long d = (cl_last > last_frame_ms ? cl_last : last_frame_ms) + clean_delay_ms();
            deadline = d > nowt ? d : nowt + (busy_any(nowt) ? 1000 : 0);      /* due but the panel is busy: the pipe wakes us */
        }
        if (held_page < 0 && scroll_dirty && cl_valid && !scroll_active(nowt)) {   /* touch scroll cleanup */
            long long d = (scroll_last > scroll_t_off ? scroll_last : scroll_t_off);
            if (last_frame_ms > d) d = last_frame_ms;
            d += scroll_delay_ms;
            if (d < nowt) d = busy_any(nowt) ? nowt + 1000 : nowt;
            if (deadline < 0 || d < deadline) deadline = d;
        } else if (held_page < 0 && scroll_frames && scroll_delay_ms > 0 && !scroll_on) {   /* fling window: when it ends */
            long long d = (scroll_last > scroll_t_off ? scroll_last : scroll_t_off) + SCROLL_FLING_GAP;
            if (d > nowt && (deadline < 0 || d < deadline)) deadline = d;
        }
        if (held_page < 0 && qp_due() && !scroll_dirty && !(clean_active() && cl_valid)) {      /* quality pass (a pending scroll/clean pass covers it) */
            long long d = (qp_last > last_frame_ms ? qp_last : last_frame_ms) + qpass_ms;
            if (d < qp_at()) d = qp_at();
            if (d < nowt) d = busy_any(nowt) ? nowt + 1000 : nowt;
            if (deadline < 0 || d < deadline) deadline = d;
        }
        if (bg_on && !bg_is_launch && (deadline < 0 || bg_until < deadline)) deadline = bg_until;
        if (launch_until && (deadline < 0 || launch_until < deadline)) deadline = launch_until;
        if (punch_retry_at >= 0 && (deadline < 0 || punch_retry_at < deadline)) deadline = punch_retry_at;
        if (held_page < 0 && pending_submit.at && (deadline < 0 || pending_submit.at < deadline))
            deadline = pending_submit.at;
#ifdef FBINK_FOR_KOBO
        }
#endif

        int sr;
        if (deadline >= 0) {
            long long left = deadline - nowt;
            struct timeval tvh = {(long)((left > 0 ? left : 0) / 1000), (long)(((left > 0 ? left : 0) % 1000) * 1000)};
            sr = select(maxfd + 1, &rf, NULL, NULL, &tvh);
        } else sr = select(maxfd + 1, &rf, NULL, NULL, NULL);
        if (sr < 0) { if (errno != EINTR) usleep(1000); continue; }
        g_tlog = timing_flag && access(timing_flag, F_OK) == 0;
        int panel_event = 0;
        if (sr > 0 && pfd >= 0 && FD_ISSET(pfd, &rf)) { char junk[64]; while (read(pfd, junk, sizeof(junk)) > 0) {} panel_event = 1; }
        if (sr == 0 || (panel_event && !FD_ISSET(ffd, &rf))) {
            nowt = now_ms();
            if (punch_retry_at >= 0 && nowt >= punch_retry_at) {
                punch_retry_at = -1;
                rgba_punched = punch_rgbx(sfd) == 1;
            }
            if (launch_until && nowt >= launch_until) launch_end("timeout");
            if (sleep_active(sleepf)) { interrupt_wipe(); held_page = -1; pending_submit.at = 0; cl_valid = 0; burst_dirty = 0;
#ifdef FBINK_FOR_KOBO
                coll_dirty = 0;
#endif
                need_full = 1; pend_y0 = -1; qp_valid = 0; scroll_dirty = 0; scroll_frames = 0; scroll_on = 0; scroll_raw_y8 = 0; continue; }
#ifdef FBINK_FOR_KOBO
            if (wipe.active) {
                service_wipe(nowt);
                continue;
            }
#endif
            if (held_page >= 0) {
                int expired = nowt >= held_until;
                if (held_why == 4) {   /* launch hold: the badge after 600 ms, then wait for content / the end of LAUNCH */
                    if (!launch_until) continue;    /* the next iteration flushes the blank frame */
                    if (launch_until && nowt < launch_until) {
                        if (!launch_badged) launch_badge();
                        held_until = launch_until;
                        continue;
                    }
                }
                if ((held_why == 1 || held_why == 3 || held_why == 6) && !expired) continue;   /* a hold only ends by its deadline or a new frame */
                int hp = held_page, hm = held_mode;
                held_page = -1;
                last_draw_ms = nowt;
                if (held_why == 3) {    /* KFB_FLASH count reached and the picture is still now: one full flash of it */
                    if (g_tlog)
                        fprintf(stderr, "[%lld] epd: page-count flash after %lld ms\n", nowt, nowt - flash_t0);
                    req_y0 = -1;
                    show_page(fbmem, held_fmt, hp, held_seq, M_FULL, 1, 0, 0, 1);
                    continue;
                }
                if (held_why == 6) {    /* SCROLLSTYLE 2: the drag is over and the frames stopped: the newest picture, once */
                    if (g_tlog)
                        fprintf(stderr, "[%lld] epd: scroll style 2: drawing after %lld ms (%lu frames held)\n", nowt, nowt - scroll_t_off, n_scroll_held);
                    req_y0 = -1; pend_y0 = -1; need_full = 1;
                    noflip_until = nowt + 1;     /* the end of a scroll is not a page turn for KFB_FLASH */
                    scroll_frames = 0; scroll_dirty = 0;
                    show_page(fbmem, held_fmt, hp, held_seq, hm == M_FULL ? M_FULL : M_REAGL, hm == M_FULL, 0, 0, 1);
                    continue;
                }
                /* held small change: nothing followed, draw it. Paced frame: the panel reported a refresh done, try again
                   (it stays back if another refresh still covers it); after the safety deadline draw it anyway. */
                request_pending_rows();
                int r = show_page(fbmem, held_fmt, hp, held_seq, hm, 0, 0, held_why == 2 && !expired, 0);
                if (r == 2 || r == 3) {
                    held_page = hp; held_mode = hm; held_why = 2;   /* keep the first deadline */
                    if (r == 3) { held_why = 3; flash_t0 = nowt; held_until = nowt + flash_quiet_ms; }
                }
            } else if (scroll_dirty && !scroll_active(nowt) && !cl_valid) {
                scroll_dirty = 0; scroll_frames = 0; scroll_pwr(0);   /* covered by a gray refresh since: nothing to clean */
            } else if (scroll_dirty && cl_valid && !scroll_active(nowt) && !busy_any(nowt) &&
                       nowt - (scroll_last > scroll_t_off ? scroll_last : scroll_t_off) >= scroll_delay_ms && nowt - last_frame_ms >= scroll_delay_ms) {
                /* touch scroll over and the picture still: one full-quality refresh of what was drawn 1-bit (A2 / DU) */
                int x0 = cl_x0, y0 = cl_y0, x1 = cl_x1, y1 = cl_y1;
                int big = (long)(x1 - x0) * (y1 - y0) > (long)W * H * 6 / 10;
                cl_valid = 0; burst_dirty = 0;
#ifdef FBINK_FOR_KOBO
                coll_dirty = 0;
#endif
                scroll_dirty = 0; scroll_frames = 0; n_scroll_clean++;
                if (scroll_raw_y8) {
                    scroll_raw_y8 = 0;
                    struct shared_frame frame = pin_frame(fbmem, last_fmt, last_page);
                    if (frame.pixels && frame.fmt == VD_Y8_FMT_RGBX && !g_rot) {
                        rgba_to_y8_opaque(frame.pixels, W * 4, 0, 0, W, H, cur_y8);
                        lightf_pass(cur_y8, W, W, H, 0, H);
#ifdef FBINK_FOR_KOBO
                        if (g_dark_page && g_dark_crush > 0) kobo_polish_dark_y8(cur_y8, (size_t)W * H);
#endif
                    }
                    unpin_frame(frame);
                    if (frame.fmt == VD_Y8_FMT_Y8) {
                        need_full = 1;
                        scroll_pwr(0);
                        continue;
                    }
                }
                if (g_tlog) fprintf(stderr, "[%lld] epd: scroll cleanup %dx%d+%d+%d\n", nowt, x1 - x0, y1 - y0, x0, y0);
                g_cleaning = 1;
                int sc_mode = (g_invert || g_dark_page) ? M_CLEAN : M_QPASS;
                if (big) push_region(0, 0, W, H, sc_mode); else push_region(x0, y0, x1, y1, sc_mode);
                g_cleaning = 0;
                scroll_pwr(0);
                if (qp_valid && (big || (qp_x0 >= x0 && qp_y0 >= y0 && qp_x1 <= x1 && qp_y1 <= y1))) { qp_valid = 0; qp_n = 0; qp_lowq = 0; qp_done = nowt; }
            } else if (scroll_frames && !scroll_on && !scroll_dirty && !scroll_active(nowt)) {
                scroll_frames = 0; scroll_pwr(0);
            } else if (qp_due() && !scroll_dirty && nowt >= qp_at() && nowt - last_frame_ms >= qpass_ms && !busy_any(nowt) &&
                       !(clean_active() && cl_valid)) {
                qp_run(nowt);
            } else if (clean_active() && cl_valid && !scroll_dirty && !scroll_active(nowt) &&
                       !busy_any(nowt) && nowt - cl_last >= clean_delay_ms() &&
                       nowt - last_frame_ms >= clean_delay_ms()) {
                /* the picture has been still for a while: one 16-gray pass over what was drawn 1-bit (or collided on Kobo) */
                int x0 = cl_x0, y0 = cl_y0, x1 = cl_x1, y1 = cl_y1;
#ifdef FBINK_FOR_KOBO
                int was_coll = coll_dirty && !burst_dirty && clean_ms <= 0;
#endif
                long cl_area = (long)(x1 - x0) * (y1 - y0);
                long min_clean_area;
#ifdef FBINK_FOR_KOBO
                if (was_coll) min_clean_area = 0;   /* never drop a Kobo collision repair of a small text region */
                else
#endif
                if (ui_mode == 2 && clean_ms == 0 && !burst_dirty) min_clean_area = (long)W * H * 15 / 100;
                else min_clean_area = (long)W * H * 4 / 100;
#ifdef FBINK_FOR_KOBO
                coll_dirty = 0;
                if (was_coll) n_coll_clean++;
#endif
                cl_valid = 0; burst_dirty = 0;
                if (cl_area < min_clean_area) continue;
                if (g_tlog) fprintf(stderr, "[%lld] epd: 16-gray pass %dx%d+%d+%d (mode=%d)\n", nowt, x1 - x0, y1 - y0, x0, y0, ui_mode);
                /* a picture inside it that is due for the quality pass: the same refresh, sent FULL (one refresh, not two) */
                int big = cl_area > (long)W * H * 6 / 10;
                int qin = qp_due() && qp_x0 >= x0 && qp_y0 >= y0 && qp_x1 <= x1 && qp_y1 <= y1;
                /* prev_y8 is updated by every successful push_region_from() (DU/A2 included; the strip wipe records
                   its own strips), so it is exactly what is on the panel. A newer frame that is still held back must
                   not be drawn by the clean pass. Non-Y8 pages keep cur_y8 as before. */
                const uint8_t *csrc = (last_fmt == VD_Y8_FMT_Y8 && prev_valid) ? prev_y8 : cur_y8;
                g_cleaning = 1;
                if (big) push_region_from(csrc, 0, 0, W, H, M_REAGL);
                else push_region_from(csrc, x0, y0, x1, y1, qin ? M_QPASS : M_CLEAN);
                g_cleaning = 0;
                if (big || qin) { qp_valid = 0; qp_n = 0; qp_lowq = 0; qp_done = nowt; }
            }
            continue;
        }
        if (alen >= sizeof(acc) - 1) {
            fprintf(stderr, "epd: fifo line too long (%zu bytes), discarding\n", alen);
            alen = 0;
        }
        ssize_t n = read(ffd, acc + alen, sizeof(acc) - alen - 1);
        if (n <= 0) continue;
        alen += (size_t)n;
        acc[alen] = 0;

        /* coalesce every complete line into one bounding box, strongest mode wins */
        int wipe_interrupted = 0;
        int have = 0, bx0 = 0, by0 = 0, bx1 = 0, by1 = 0, mode = M_AUTO, redraw = 0, full = 0, page = -1;
        uint32_t fmt = VD_Y8_FMT_RGBX, seq = 0;
        int ry0 = H, ry1 = 0, rall = 0;      /* rows named by "P n y0 y1" lines in this batch; rall: a line without rows */
        long long tstart = 0;
        for (;;) {
        char *line = acc, *nl;
        while ((nl = strchr(line, '\n'))) {
            *nl = 0;
            int x, y, w, h;
            unsigned slot, yseq;
            char m = 'A';
            if (!strcmp(line, "QUIT")) {
                wipe_interrupted |= interrupt_wipe();
#ifndef FBINK_FOR_KOBO
                quit = 1;
#endif
            }
            else if (!strcmp(line, "REDRAW")) { wipe_interrupted |= interrupt_wipe(); redraw = 1; }
            else if (!strcmp(line, "FULL")) { wipe_interrupted |= interrupt_wipe(); full = 1; }
            else if (!strcmp(line, "VERIFY")) verify_page(fbmem);
#ifdef FBINK_FOR_KOBO
            else if (!strncmp(line, "SHOT ", 5)) {
                const char *sp = line + 5;
                while (*sp == ' ') sp++;
                if (*sp == '/') {
                    struct shared_frame frame = pin_frame(fbmem, last_fmt, last_page);
                    const uint8_t *src = frame.pixels;
                    int ok = 0;
                    if (src && frame.fmt == VD_Y8_FMT_Y8) {
                        ok = save_shot(sp, src, 1);
                    } else if (src) {
                        size_t npx = (size_t)LW * LH;
                        uint8_t *rgb = malloc(npx * 3);
                        if (rgb) {
                            for (size_t i = 0; i < npx; i++) memcpy(rgb + i * 3, src + i * 4, 3);
                            ok = save_shot(sp, rgb, 3);
                            free(rgb);
                        }
                    }
                    unpin_frame(frame);
                    fprintf(stderr, "epd: shot %s %dx%d -> %s\n", sp, LW, LH, ok ? "ok" : "err");
                }
            }
#endif
            else if (!strncmp(line, "QPASS", 5)) { int v; if (sscanf(line + 5, "%d", &v) == 1 && v >= 0 && v <= 5000) { qpass_ms = v; if (!v) qp_valid = 0; } }
            else if (!strncmp(line, "ROT ", 4) || !strncmp(line, "ROTATE ", 7)) {
                wipe_interrupted |= interrupt_wipe();
                int r = atoi(line + (line[3] == ' ' ? 4 : 7));
                if ((r == 0 || r == 90 || r == 180 || r == 270) && r % 180 == g_rot % 180 && r != g_rot) {
                    fprintf(stderr, "epd: rotate %d -> %d\n", g_rot, r);
                    g_rot = r;
                    pend_y0 = -1;
                    /* The full buffer is refreshed: columns >= VW (landscape) and any old picture must not survive
                       the rotation, otherwise the next frame's diff sees stale data on the far side. */
                    if (cur_y8) memset(cur_y8, 0xff, (size_t)W * H);
                    qp_valid = 0; qp_n = 0; qp_lowq = 0;
                    scroll_dirty = 0; scroll_raw_y8 = 0;
                    full = 1;
                }
            }
            else if (!strncmp(line, "SET ", 4)) {
                wipe_interrupted |= interrupt_wipe();
                /* SET <gamma> <dither> <flash_every> <invert> [mode] [settle] [lightf] [darken]: display settings from the
                   desktop, applied at once. lightf / darken missing = off (host scripts from before the filter). */
                double gm; int dt, fe, iv, um = 0, st = settle_ms, lf = 0, dk = 0;
                if (sscanf(line + 4, "%lf %d %d %d %d %d %d %d", &gm, &dt, &fe, &iv, &um, &st, &lf, &dk) >= 4) {
                    /* A malformed / overflowed gamma ("nan", "inf") must keep the current curve, not poison the LUT. */
                    if (!isfinite(gm)) gm = isfinite(g_gamma) ? g_gamma : 1.0;
                    /* Only what changes the picture itself (contrast curve, dither, invert, light filter, darken) needs the
                       whole screen redrawn. Switching apps sends SET with the app's own refresh mode / full-flash interval
                       (host appprof.sh): redrawing then put an extra full-screen update on top of the app's first frame. */
                    int lut_changed = gm != g_gamma || (uint8_t)dt != dither || (iv != 0) != g_invert ||
                                      ((lf >= 0 && lf <= 3) ? lf : 0) != g_lightf || (dk == 1) != g_darken;
                    settle_ms = st < 0 ? 0 : st > 400 ? 400 : st;
                    g_gamma = gm; dither = (uint8_t)dt; flash_every = fe < 0 ? 0 : fe; g_invert = iv != 0;
                    ui_mode = (um >= 0 && um <= 3) ? um : 0;
                    g_lightf = (lf >= 0 && lf <= 3) ? lf : 0; g_darken = dk == 1;
                    if (lut_changed) build_lut(g_gamma);
                    fprintf(stderr, "epd: set contrast=%.2f dither=%d flash=%d invert=%d mode=%d settle=%d lightf=%d darken=%d%s\n",
                            g_gamma, dither, flash_every, g_invert, ui_mode, settle_ms, g_lightf, g_darken, lut_changed ? "" : " (no redraw)");
                    if (lut_changed) redraw = 1;
                }
            }
            else if (!strcmp(line, "TOUCH")) last_input_ms = now_ms();
            else if (!strncmp(line, "FLIPINPUT", 9)) { int v; if (sscanf(line + 9, "%d", &v) == 1 && v >= 0 && v <= 10000) flip_input_ms = v; }
            else if (!strncmp(line, "FLIPCOUNT", 9)) { int v; if (sscanf(line + 9, "%d", &v) == 1) { flip_count_on = v != 0; if (!flip_count_on) flip_count = 0; } }
            else if (!strncmp(line, "DIR", 3)) {
                /* DIR <dir>: 0..3 = page-turn direction; -1 = clear pending page-turn direction (back/home/panel/menu). */
                int d = anim_dir;
                if (sscanf(line + 3, "%d", &d) >= 1) {
                    if (d < 0) {
                        g_last_dir_ms = 0;
                    } else if (d <= 3) {
                        anim_dir = d;
                        g_last_dir_ms = now_ms();
                        last_input_ms = g_last_dir_ms;
                    }
                }
            }
            else if (!strncmp(line, "READER", 6)) {
                int r = atoi(line + 6) != 0;
                if (r != g_reader_mode) {
                    g_reader_mode = r;
                    g_last_dir_ms = 0;   /* entering or leaving a reader must not animate the transition frame */
                    if (r) g_reader_enter_ms = now_ms();
                    fprintf(stderr, "[%lld] epd: reader_mode=%d\n", now_ms(), g_reader_mode);
                }
            }
            else if (!strncmp(line, "ANIM", 4)) {
                /* ANIM <0|1> [dir] [steps] [min_pct]: enable/disable the MTK hardware page-turn animation */
                int a = anim_mode, d = anim_dir, s = anim_steps, mp = anim_min_pct;
                if (sscanf(line + 4, "%d %d %d %d", &a, &d, &s, &mp) >= 1) {
                    anim_mode = (a >= 0 && a <= 5) ? a : 1;
                    if (d >= 0 && d <= 3) anim_dir = d;
                    if (s > 0) anim_steps = s > MTK_MAX_SWIPE ? MTK_MAX_SWIPE : s;
                    if (mp > 0 && mp <= 100) anim_min_pct = mp;
                }
            }
            else if (!strncmp(line, "PWRDOWN", 7)) {   /* PWRDOWN <ms>: panel power-down delay, -1 = back to the original */
                int v;
                if (sscanf(line + 7, "%d", &v) == 1 && v >= -1 && v <= 5000) set_pwrdown(v);
            }
            else if (!strncmp(line, "BADGE ", 6)) bg_command(line + 6, 0);
            else if (!strncmp(line, "LAUNCH", 6)) {
                int v;
                if (sscanf(line + 6, "%d", &v) == 1 && v >= 0 && v <= 10000) {
                    if (v == 0) launch_end("LAUNCH 0");
                    else if (!g_rot) {
                        if (!launch_until) { launch_t0 = 0; launch_badged = 0; }
                        launch_sent = now_ms();
                        launch_until = launch_sent + v;
                        if (launch_t0 && launch_until > launch_t0 + 10000) launch_until = launch_t0 + 10000;
                    }
                }
            }   /* gesture badge, see bg_tick */
            else if (!strncmp(line, "SCROLLDELAY", 11)) { int v; if (sscanf(line + 11, "%d", &v) == 1 && v >= 0 && v <= 5000) { scroll_delay_ms = v; if (!v) { scroll_on = 0; scroll_frames = 0; } } }
            else if (!strncmp(line, "SCROLLSTYLE", 11)) { int v; if (sscanf(line + 11, "%d", &v) == 1 && (v == 1 || v == 2)) scroll_style = v; }
            else if (!strncmp(line, "SCROLLPWR", 9)) { int v; if (sscanf(line + 9, "%d", &v) == 1 && v >= 0 && v <= 5000) { if (!v) scroll_pwr(0); scroll_pwr_ms = v; } }
            else if (!strncmp(line, "SCROLLWFM", 9)) { char v[8] = ""; if (sscanf(line + 9, " %7s", v) == 1) scroll_a2 = strcmp(v, "du") != 0 && strcmp(v, "0") != 0; }
            else if (!strncmp(line, "SCROLL ", 7)) {
                int v = atoi(line + 7);
                long long t = now_ms();
                if (scroll_delay_ms <= 0) { /* off */ }
                else if (v && !scroll_on) { scroll_on = 1; scroll_t_on = t; scroll_frames = 0; scroll_pwr(1); if (g_tlog) fprintf(stderr, "[%lld] epd: scroll begin\n", t); }
                else if (!v && scroll_on) {
                    scroll_on = 0; scroll_t_off = t;
                    if (g_tlog) fprintf(stderr, "[%lld] epd: scroll end after %lld ms, %d frames\n", t, t - scroll_t_on, scroll_frames);
                    if (held_why == 6 && held_page >= 0) held_until = t + 180;
                    if (!scroll_frames) scroll_pwr(0);     /* nothing was drawn: no cleanup will follow */
                }
            }
            else if (!strncmp(line, "GCN", 3)) { int v; if (sscanf(line + 3, "%d", &v) == 1 && v >= 0 && v <= 1000) { gc_every = v; gc_count = 0; } }
            else if (!strcmp(line, "NEWWIN")) newwin_until = now_ms() + 3000;
            else if (!strncmp(line, "MONO", 4)) { int v; if (sscanf(line + 4, "%d", &v) == 1 && v >= 0 && v <= 254) mono_level = v; }
            else if (!strncmp(line, "MAXDEFER", 8)) { int v; if (sscanf(line + 8, "%d", &v) == 1 && v >= 0 && v <= 10000) max_defer_ms = v; }
            else if (!strcmp(line, "STATS"))
                fprintf(stderr, "[%lld] epd: stats sent=%lu flash=%lu qpass=%lu scroll_frames=%lu scroll_paced=%lu scroll_clean=%lu scroll_held=%lu gcn=%lu newwin=%lu"
#ifdef FBINK_FOR_KOBO
                        " dark=%d eclipse=%d heavy_flash=%lu dark_trans=%lu coll_clean=%lu"
#endif
                        "\n",
                        now_ms(), n_sent, n_flash, n_qpass, n_scroll_frames, n_scroll_paced, n_scroll_clean, n_scroll_held, n_gcn, n_newwin
#ifdef FBINK_FOR_KOBO
                        , g_dark_page, g_has_eclipse && g_eclipse_en, n_heavy_flash, n_dark_trans, n_coll_clean
#endif
                        );
#ifdef FBINK_FOR_KOBO
            else if (!strncmp(line, "ECLIPSE", 7)) { int v; if (sscanf(line + 7, "%d", &v) == 1) { g_eclipse_en = v != 0; fprintf(stderr, "epd: eclipse_en=%d (hw=%d)\n", g_eclipse_en, g_has_eclipse); } }
            else if (!strncmp(line, "DARKCRUSH", 9)) { int v; if (sscanf(line + 9, "%d", &v) == 1 && v >= 0 && v <= 80) { g_dark_crush = v; build_dark_lut(); if (g_dark_page) redraw = 1; fprintf(stderr, "epd: dark_crush=%d\n", g_dark_crush); } }
            else if (!strncmp(line, "HEAVYFLASH", 10)) { int v; if (sscanf(line + 10, "%d", &v) == 1) { g_heavy_flash_en = v != 0; fprintf(stderr, "epd: heavy_flash_en=%d\n", g_heavy_flash_en); } }
            else if (!strncmp(line, "IMGDITHER", 9)) { int v; if (sscanf(line + 9, "%d", &v) == 1) { g_img_dither = v != 0; fprintf(stderr, "epd: img_dither=%d\n", g_img_dither); } }
#endif
            else if (!strncmp(line, "NOFLIP", 6)) { int v; if (sscanf(line + 6, "%d", &v) == 1 && v >= 0 && v <= 5000) noflip_until = now_ms() + v; }
            else if (!strncmp(line, "HINT", 4)) {
                int ms, pc;
                if (sscanf(line + 4, "%d %d", &ms, &pc) == 2 && ms > 0 && ms <= 3000 && pc >= 1 && pc <= 100) {
                    hint_until = now_ms() + ms; hint_pct = pc;
                    fprintf(stderr, "[%lld] epd: hint %d ms, reagl-min %d%%\n", now_ms(), ms, pc);   /* legacy: no timing flag */
                }
            }
            else if (!strncmp(line, "FLIPGAP", 7)) { int v; if (sscanf(line + 7, "%d", &v) == 1 && v >= 0 && v <= 5000) flip_gap_ms = v; }   /* FLIPGAP <ms>: see flip_gap_ms */
            else if (!strncmp(line, "TOL", 3)) { int v; if (sscanf(line + 3, "%d", &v) == 1) g_tolerant = v != 0; }   /* TOL <0|1>: tolerant change detection */
            else if (!strncmp(line, "SCROLLDU", 8)) {
                int v;
                if (sscanf(line + 8, "%d", &v) == 1 && v >= 0 && v <= 5000) {
                    burst_du_ms = waiter_on ? v : 0;
                    if (!burst_du_ms) burst_dirty = 0;
                }
            }
            else if (!strncmp(line, "IMG", 3)) { int v; if (sscanf(line + 3, "%d", &v) == 1 && v >= 0 && v <= 100) img_gray_pct = v; }
            else if (!strncmp(line, "REAGL", 5)) { int v; if (sscanf(line + 5, "%d", &v) == 1 && v >= 1 && v <= 100) reagl_min = v; }
            else if (!strncmp(line, "PACE", 4)) { int v; if (sscanf(line + 4, "%d", &v) == 1) pace = v != 0 && waiter_on; }
            else if (!strncmp(line, "CLEAN", 5)) {
                int v;
                if (sscanf(line + 5, "%d", &v) == 1 && v >= 0 && v <= 5000) { clean_ms = waiter_on ? v : 0; if (!clean_active()) cl_valid = 0; }
            }
            else if (!strncmp(line, "HOLD", 4)) {   /* HOLD <ms>: how long a small change waits for a following frame (0 = off) */
                int v;
                if (sscanf(line + 4, "%d", &v) == 1 && v >= 0 && v <= 300) hold_ms = v;
            }
            else if (!strncmp(line, "SWIPE", 5)) {
                /* SWIPE <dir> <steps>: animate the next change (one shot) with this direction (0 down, 1 up, 2 left, 3 right,
                   in the logical picture) and step count; the ANIM settings are left alone */
                int d = -1, s = 3;
                if (sscanf(line + 5, "%d %d", &d, &s) >= 1 && d >= 0 && d <= 3) {
                    once_dir = d;
                    once_steps = s < 1 ? 1 : s > MTK_MAX_SWIPE ? MTK_MAX_SWIPE : s;
                    once_until = now_ms() + 800;
                    anim_next = 1;
                }
            }
            else if (sscanf(line, "Y %u %d %d %u", &slot, &x, &y, &yseq) == 4) {
                if (y8_hdr && slot < 2 && yseq && x >= 0 && y >= x && y <= LH) {
                    wipe_interrupted |= interrupt_wipe();
                    if (page >= 0 && fmt != VD_Y8_FMT_Y8) rall = 1;
                    fmt = VD_Y8_FMT_Y8;
                    page = (int)slot;
                    seq = yseq;
                    if (x < y) { if (x < ry0) ry0 = x; if (y > ry1) ry1 = y; }
                    if (seq != announced_seq) {
                        announced_seq = seq;
                        if (y8_streak < 3) y8_streak++;
                    }
                }
            }
            else if (sscanf(line, "P %d %c", &x, &m) >= 1) {
                wipe_interrupted |= interrupt_wipe();
                y8_streak = rgba_punched = 0;
                punch_retry_at = -1;
                if (fmt == VD_Y8_FMT_Y8 || last_fmt == VD_Y8_FMT_Y8) rall = 1;
                fmt = VD_Y8_FMT_RGBX;
                seq = 0;
                page = x == 2 ? (fb2_ok() ? 2 : last_page) : x & 1;
                { int a, b; if (sscanf(line, "P %*d %d %d", &a, &b) == 2 && b > a) {
                      if (a < 0) a = 0;
                      if (b > LH) b = LH;
                      if (b > a) { if (a < ry0) ry0 = a; if (b > ry1) ry1 = b; }
                  } else rall = 1; }
                int mm = (sscanf(line, "P %*d %c", &m) == 1) ? (m == 'F' ? M_FULL : m == 'D' ? M_DU : m == 'G' ? M_GC16 : m == 'R' ? M_REAGL : M_AUTO) : M_AUTO;
                if (mm == M_FULL || mode == M_AUTO) mode = mm;
            }
            else if (sscanf(line, "D %d %d %d %d %c", &x, &y, &w, &h, &m) >= 4) {
                /* Clip to the logical picture with int64 math: stride-wide and partially
                   off-screen damage rects must still refresh their visible part; only an
                   empty rect (or one entirely off-screen) is dropped. */
                int d_bad = 0;
                long long dx0 = 0, dy0 = 0, dx1 = 0, dy1 = 0;
                if (w <= 0 || h <= 0) {
                    d_bad = 1;
                } else {
                    dx0 = x; dy0 = y;
                    dx1 = (long long)x + w; dy1 = (long long)y + h;
                    if (dx0 < 0) dx0 = 0;
                    if (dy0 < 0) dy0 = 0;
                    if (dx1 > LW) dx1 = LW;
                    if (dy1 > LH) dy1 = LH;
                    if (dx1 <= dx0 || dy1 <= dy0) d_bad = 1;
                }
                if (d_bad) {
                    static long long d_reject_ms;
                    long long d_now = now_ms();
                    if (d_now - d_reject_ms > 5000) {
                        d_reject_ms = d_now;
                        fprintf(stderr, "epd: D rejected empty/off-screen rect %d+%d %dx%d (logical %dx%d)\n",
                                x, y, w, h, LW, LH);
                    }
                } else {
                    int cx0 = (int)dx0, cy0 = (int)dy0, cx1 = (int)dx1, cy1 = (int)dy1;
                    wipe_interrupted |= interrupt_wipe();
                    y8_streak = rgba_punched = 0;
                    punch_retry_at = -1;
                    if (!have) { bx0 = cx0; by0 = cy0; bx1 = cx1; by1 = cy1; have = 1; }
                    else {
                        if (cx0 < bx0) bx0 = cx0;
                        if (cy0 < by0) by0 = cy0;
                        if (cx1 > bx1) bx1 = cx1;
                        if (cy1 > by1) by1 = cy1;
                    }
                    int mm = m == 'F' ? M_FULL : m == 'D' ? M_DU : m == 'G' ? M_GC16 : m == 'R' ? M_REAGL : M_AUTO;
                    if (mm == M_FULL || mode == M_AUTO) mode = mm;
                }
            }
            line = nl + 1;
        }
        alen = strlen(line);
        memmove(acc, line, alen);
        /* leading edge: after a quiet moment the first frame goes out at once (a tap or a button press must answer quickly);
           only frames that follow closely (scrolling, animations) are merged */
        if (wipe_interrupted || !(have || page >= 0) || settle_ms <= 0 || pace || redraw || full || quit || now_ms() - last_draw_ms > 350 ||
            scroll_active(now_ms())) break;      /* touch scroll: no merging wait, the panel paces the frames */
        {
            long long nowt = now_ms();
            if (!tstart) tstart = nowt;
            if (nowt - tstart >= 400) break;
            fd_set rf2;
            FD_ZERO(&rf2);
            FD_SET(ffd, &rf2);
            struct timeval tv2 = {0, settle_ms * 1000};
            if (select(ffd + 1, &rf2, NULL, NULL, &tv2) <= 0) break;
            if (alen >= sizeof(acc) - 1) {
                fprintf(stderr, "epd: fifo line too long (%zu bytes), discarding\n", alen);
                alen = 0;
            }
            ssize_t n2 = read(ffd, acc + alen, sizeof(acc) - alen - 1);
            if (n2 <= 0) break;
            alen += (size_t)n2;
            acc[alen] = 0;
        }
        }

        if (wipe_interrupted && page < 0 && !have && !full && !quit) redraw = 1;
        if (y8_streak >= 3 && !rgba_punched && shared_format() == VD_Y8_FMT_Y8) {
            int rc = punch_rgbx(sfd);
            rgba_punched = rc == 1;
            punch_retry_at = rc < 0 ? now_ms() + 30 : -1;
        }
        if (sleep_active(sleepf)) {   /* screensaver / boot splash: drop, but remember which page is the newest */
            interrupt_wipe();
            if (page >= 0 && fmt == VD_Y8_FMT_RGBX && shared_format() == VD_Y8_FMT_RGBX) last_page = page;
            held_page = -1; pending_submit.at = 0; cl_valid = 0; burst_dirty = 0; need_full = 1; pend_y0 = -1; qp_valid = 0; scroll_dirty = 0; scroll_frames = 0; scroll_on = 0; scroll_raw_y8 = 0;
            continue;
        }
        /* last_draw_ms arms the settle merging for the frames that follow closely. It used to be set for every frame, also
           for the many frames that change nothing on screen (apps post those all the time): a real change that came within
           350 ms of such a frame then waited settle_ms (measured in WeRead: page turns +120..250 ms). Now only frames that
           really put something on the panel count. */
        unsigned long sent0 = n_sent;
        long long tframe = now_ms();
        if (page >= 0 || have) last_frame_ms = tframe;
        if (full || redraw || have) last_draw_ms = tframe;
        if (full || redraw) {
            held_page = -1; prev_valid = 0; cl_valid = 0; req_y0 = -1;
            show_page(fbmem, page >= 0 ? fmt : last_fmt, page >= 0 ? page : last_page, seq,
                      full ? M_FULL : M_REAGL, 1, 0, 0, 0);
        }
        else if (page >= 0) {
            /* a frame that arrives while a small change is held is drawn at once, whatever its size: it already waited.
               A frame that arrives while another one waits for the panel replaces it (newest picture wins) and keeps
               that one's safety deadline. */
            long long nowt2 = now_ms();
            if (launch_until) {
                int blank = nowt2 < launch_until && mode != M_FULL && prev_valid && page_blank(fbmem, fmt, page);
                if (g_tlog) fprintf(stderr, "[%lld] epd: launch frame: content rows %d.%d%% -> %s\n", nowt2, launch_rows / 10, launch_rows % 10, blank ? "blank" : "content");
                /* content in the first moments after LAUNCH, before any flat frame, is still the old picture being
                   redrawn (the icon that was pressed, the previous app's last frame): keep waiting for the app */
                if (!blank && !launch_t0 && nowt2 < launch_until && nowt2 - launch_sent < 1500) goto launch_show;
                if (blank) {
                    if (!launch_t0) { launch_t0 = nowt2; fprintf(stderr, "[%lld] epd: launch hold: blank frame kept off the panel\n", nowt2); }
                    n_launch_held++;
                    need_full = 1;      /* the rows the next frame names are relative to this blank frame, not to the panel */
                    held_page = page; held_fmt = fmt; held_seq = seq; held_mode = mode; held_why = 4;
                    held_until = launch_badged ? launch_until : launch_t0 + 600 < launch_until ? launch_t0 + 600 : launch_until;
                    if (fmt == VD_Y8_FMT_RGBX && shared_format() == VD_Y8_FMT_RGBX) last_page = page;
                    continue;
                }
                launch_end(nowt2 >= launch_until ? "timeout" : "content");
                if (held_why == 4) held_page = -1;
            }
            launch_show:;
            if (scroll_style == 2 && scroll_delay_ms > 0 && mode != M_FULL && (scroll_on || (held_page >= 0 && held_why == 6))) {
                /* SCROLLSTYLE 2: nothing reaches the panel during the drag; the newest picture waits for the end */
                if (held_page < 0 || held_why != 6) { n_scroll_held = 0; held_mode = M_AUTO; }
                held_page = page; held_fmt = fmt; held_seq = seq; if (mode == M_FULL) held_mode = M_FULL; held_why = 6; need_full = 1; n_scroll_held++;
                if (scroll_on) held_until = nowt2 + SCROLL_MAX_DRAG;
                else { held_until = nowt2 + 180; if (held_until > scroll_t_off + 1200) held_until = scroll_t_off + 1200; }
                continue;
            }
            if (held_why == 6) held_page = -1;
            /* MAXDEFER: a hold that frames keep renewing is drawn at its cap (the timeout branch only runs when no frame comes) */
            if (held_page >= 0 && max_defer_ms > 0 && (held_why == 1 || held_why == 2) && nowt2 - held_t0 >= max_defer_ms) {
                if (g_tlog) fprintf(stderr, "[%lld] epd: hold %d overdue after %lld ms: drawing\n", nowt2, held_why, nowt2 - held_t0);
                held_page = -1; req_y0 = -1; pend_y0 = -1; need_full = 1;
                show_page(fbmem, fmt, page, seq, mode, 0, 0, 0, 1); last_draw_ms = tframe;
                continue;
            }
            int was_hold = held_page >= 0 && held_why == 1, was_paced = held_page >= 0 && held_why == 2;
            if (held_page >= 0 && held_why == 3 && mode != M_FULL) {
                /* a page-count flash is waiting for the picture to settle: this newer picture replaces it, the wait
                   starts again (up to flash_max_ms after the flip began); nothing is drawn in between */
                int fq = flash_quiet_ms;
#ifdef FBINK_FOR_KOBO
                if (g_reader_mode && !g_scroll && fq > 60) fq = 60;
#endif
                held_page = page; held_fmt = fmt; held_seq = seq;
                held_until = nowt2 + fq;
                if (held_until > flash_t0 + flash_max_ms) held_until = flash_t0 + flash_max_ms;
                continue;
            }
            held_page = -1;
            if (rall || (ry1 <= ry0 && fmt == VD_Y8_FMT_RGBX)) req_y0 = -1;
            else if (ry1 <= ry0) req_y0 = req_y1 = 0;
            else { req_y0 = ry0; req_y1 = ry1; }
            int r = show_page(fbmem, fmt, page, seq, mode, mode == M_FULL,
                              !wipe_interrupted && !was_hold && !was_paced,
                              !wipe_interrupted && !(was_paced && nowt2 >= held_until), 0);
            if (r && !was_hold && !was_paced) held_t0 = nowt2;
            if (r == 1) { held_page = page; held_fmt = fmt; held_seq = seq; held_mode = mode; held_why = 1; held_until = nowt2 + hold_ms; }
            if (r == 3) {
                int fq = flash_quiet_ms;
#ifdef FBINK_FOR_KOBO
                if (g_reader_mode && !g_scroll && fq > 60) fq = 60;
#endif
                held_page = page; held_fmt = fmt; held_seq = seq; held_mode = M_FULL; held_why = 3; flash_t0 = nowt2; held_until = nowt2 + fq;
            }
            if (r && g_tlog)
                fprintf(stderr, "[%lld] epd: kept back (%s)\n", now_ms(), r == 1 ? "small change" : r == 3 ? "page-count flash, waiting for the picture to settle" : "panel busy");
            if (r == 2) { held_page = page; held_fmt = fmt; held_seq = seq; held_mode = mode; held_why = 2; if (!was_paced) held_until = nowt2 + 700; }
            if (n_sent != sent0) last_draw_ms = tframe;
        }
        else if (have) {
            if (wipe_interrupted || shared_format() == VD_Y8_FMT_Y8 || last_fmt == VD_Y8_FMT_Y8) {
                req_y0 = -1;
                show_page(fbmem, last_fmt, last_page, last_seen_seq, mode, mode == M_FULL, 0, 0, 1);
            } else if (lock_rgbx(F_RDLCK)) {
                if (shared_format() == VD_Y8_FMT_RGBX) push(fbmem, bx0, by0, bx1 - bx0, by1 - by0, mode);
                lock_rgbx(F_UNLCK);
            }
        }
#ifdef FBINK_FOR_KOBO
        if (!wipe_interrupted && page < 0 && !have && !redraw && !full) service_wipe(now_ms());
#endif
    }
    interrupt_wipe();
#ifdef FBINK_FOR_KOBO
    kobo_free_wipe();
#endif
    if (y8_hdr) { munmap(y8_hdr, y8_bytes); close(y8_fd); }
    if (fb2_fd >= 0) close(fb2_fd);
    munmap(fbmem, fb_map_sz);
    close(sfd);
    close(ffd);
    return 0;
}


/* paint <shm> <fifo> <page> [text-free pattern]: write a test picture into the shared buffer and post it (pipeline test) */
static int cmd_paint(const char *shm, const char *fifo, int page, int variant)
{
    int sfd = open(shm, O_RDWR | O_CREAT, 0666);
    if (sfd < 0) { perror("epd: open shm"); return 1; }
    if (ftruncate(sfd, (off_t)W * H * 4 * 2) < 0) perror("epd: ftruncate");
    uint8_t *m = mmap(NULL, (size_t)W * H * 4 * 2, PROT_READ | PROT_WRITE, MAP_SHARED, sfd, 0);
    if (m == MAP_FAILED) { perror("epd: mmap"); return 1; }
    uint8_t *img = m + (size_t)(page & 1) * W * H * 4;
    fill_test(img);                       /* RGBA from the generator; the bridge ignores the 4th byte */
    if (variant) {                        /* second picture: invert a block so the diff has something small to find */
        for (int y = 1300; y < 1500; y++)
            for (int x = 300; x < 700; x++) {
                uint8_t *p = img + ((size_t)y * W + x) * 4;
                p[0] = p[1] = p[2] = 0;
            }
    }
    int ffd = open(fifo, O_WRONLY | O_NONBLOCK);
    if (ffd < 0) { perror("epd: open fifo (is 'run' active?)"); return 1; }
    char msg[32];
    int n = snprintf(msg, sizeof(msg), "P %d\n", page & 1);
    if (write(ffd, msg, n) < 0) perror("epd: write fifo");
    close(ffd);
    return 0;
}

/* --nice <n>: the bridge's priority. Android's UI threads run at nice -4, RenderThread / SurfaceFlinger at -8 / -10; at 0
   the bridge's frame conversion and MXCFB_SEND_UPDATE waited behind them on the single-core legacy Kindles while an app
   was drawing (docs/legacy-perf.md). Set before the waiter thread starts (Linux nice is per thread, new ones inherit). */
static int nice_v = 0, nice_set = 0;
int main(int argc, char **argv)
{
    double gamma = 1.3;
    const char *args[8];
    int na = 0;
    for (int i = 1; i < argc; i++) {
        if (!strcmp(argv[i], "--w") && i + 1 < argc) W = atoi(argv[++i]);
        else if (!strcmp(argv[i], "--h") && i + 1 < argc) H = atoi(argv[++i]);
        else if (!strcmp(argv[i], "--contrast") && i + 1 < argc) gamma = atof(argv[++i]);
        else if (!strcmp(argv[i], "--dither") && i + 1 < argc) dither = (uint8_t)atoi(argv[++i]);
        else if (!strcmp(argv[i], "--flash") && i + 1 < argc) flash_every = atoi(argv[++i]);
        else if (!strcmp(argv[i], "--mode") && i + 1 < argc) ui_mode = atoi(argv[++i]);
        else if (!strcmp(argv[i], "--settle") && i + 1 < argc) settle_ms = atoi(argv[++i]);
        else if (!strcmp(argv[i], "--hold") && i + 1 < argc) hold_ms = atoi(argv[++i]);
        else if (!strcmp(argv[i], "--pace") && i + 1 < argc) pace = atoi(argv[++i]) != 0;
        else if (!strcmp(argv[i], "--clean") && i + 1 < argc) clean_ms = atoi(argv[++i]);
        else if (!strcmp(argv[i], "--qpass") && i + 1 < argc) qpass_ms = atoi(argv[++i]);
        else if (!strcmp(argv[i], "--scroll-delay") && i + 1 < argc) scroll_delay_ms = atoi(argv[++i]);
        else if (!strcmp(argv[i], "--nice") && i + 1 < argc) { nice_v = atoi(argv[++i]); nice_set = 1; }
        else if (!strcmp(argv[i], "--scroll-pwr") && i + 1 < argc) scroll_pwr_ms = atoi(argv[++i]);
        else if (!strcmp(argv[i], "--scroll-style") && i + 1 < argc) scroll_style = atoi(argv[++i]) == 2 ? 2 : 1;
        else if (!strcmp(argv[i], "--scroll-wfm") && i + 1 < argc) { i++; scroll_a2 = strcmp(argv[i], "du") != 0 && strcmp(argv[i], "0") != 0; }
        else if (!strcmp(argv[i], "--mono") && i + 1 < argc) mono_level = atoi(argv[++i]);
        else if (!strcmp(argv[i], "--gcn") && i + 1 < argc) gc_every = atoi(argv[++i]);
#ifdef FBINK_FOR_KOBO
        else if (!strcmp(argv[i], "--eclipse") && i + 1 < argc) g_eclipse_en = atoi(argv[++i]) != 0;
        else if (!strcmp(argv[i], "--dark-crush") && i + 1 < argc) { int v = atoi(argv[++i]); if (v >= 0 && v <= 80) g_dark_crush = v; }
        else if (!strcmp(argv[i], "--heavy-flash") && i + 1 < argc) g_heavy_flash_en = atoi(argv[++i]) != 0;
#endif
        else if (!strcmp(argv[i], "--max-defer") && i + 1 < argc) max_defer_ms = atoi(argv[++i]);
        else if (!strcmp(argv[i], "--flip-input") && i + 1 < argc) flip_input_ms = atoi(argv[++i]);
        else if (!strcmp(argv[i], "--reagl-min") && i + 1 < argc) { reagl_min = atoi(argv[++i]); if (reagl_min < 1 || reagl_min > 100) reagl_min = 35; }
        else if (!strcmp(argv[i], "--scroll-du") && i + 1 < argc) { burst_du_ms = atoi(argv[++i]); if (burst_du_ms < 0 || burst_du_ms > 5000) burst_du_ms = 0; }
        else if (!strcmp(argv[i], "--img-gray") && i + 1 < argc) { img_gray_pct = atoi(argv[++i]); if (img_gray_pct < 0 || img_gray_pct > 100) img_gray_pct = 0; }
        else if (!strcmp(argv[i], "--anim") && i + 1 < argc) anim_mode = atoi(argv[++i]) ? 1 : 0;
        else if (!strcmp(argv[i], "--anim-mode") && i + 1 < argc) anim_mode = atoi(argv[++i]);
        else if (!strcmp(argv[i], "--anim-dir") && i + 1 < argc) anim_dir = atoi(argv[++i]);
        else if (!strcmp(argv[i], "--anim-steps") && i + 1 < argc) anim_steps = atoi(argv[++i]);
        else if (!strcmp(argv[i], "--pwrdown") && i + 1 < argc) pwrdown_ms = atoi(argv[++i]);
        else if (!strcmp(argv[i], "--skip-cfa") && i + 1 < argc) skip_cfa = atoi(argv[++i]) != 0;
        else if (!strcmp(argv[i], "--anim-min") && i + 1 < argc) anim_min_pct = atoi(argv[++i]);
        else if (!strcmp(argv[i], "--invert") && i + 1 < argc) g_invert = atoi(argv[++i]) != 0;
        else if (!strcmp(argv[i], "--flip-gap") && i + 1 < argc) flip_gap_ms = atoi(argv[++i]);
        else if (!strcmp(argv[i], "--tolerant") && i + 1 < argc) g_tolerant = atoi(argv[++i]) != 0;
        else if (!strcmp(argv[i], "--lightf") && i + 1 < argc) g_lightf = atoi(argv[++i]);
        else if (!strcmp(argv[i], "--darken") && i + 1 < argc) g_darken = atoi(argv[++i]) == 1;
        else if (!strcmp(argv[i], "--rotate") && i + 1 < argc) g_rot = atoi(argv[++i]);
        else if (!strcmp(argv[i], "--vw") && i + 1 < argc) VW = atoi(argv[++i]);
        else if (na < 8) args[na++] = argv[i];
    }
    if (na < 1) { fprintf(stderr, "usage: %s run|test|file ...\n", argv[0]); return 2; }
    if (g_rot != 90 && g_rot != 180 && g_rot != 270) g_rot = 0;
    if (strcmp(args[0], "run")) g_rot = 0;     /* test / file / paint draw panel-space pictures */
    if (VW <= 0 || VW > W) VW = W;
    LW = (g_rot == 90 || g_rot == 270) ? H : W;
    LH = (g_rot == 90 || g_rot == 270) ? VW : H;
    if (!strcmp(args[0], "paint") && na >= 4) return cmd_paint(args[1], args[2], atoi(args[3]), na >= 5);
    signal(SIGINT, on_sig);
    signal(SIGTERM, on_sig);
    g_gamma = gamma;
    build_lut(gamma);
    if (anim_steps < 1) anim_steps = 1;
    if (anim_steps > MTK_MAX_SWIPE) anim_steps = MTK_MAX_SWIPE;
    if (nice_set && setpriority(PRIO_PROCESS, 0, nice_v) != 0) fprintf(stderr, "epd: nice %d: %s\n", nice_v, strerror(errno));
    else if (nice_set) fprintf(stderr, "epd: nice %d\n", nice_v);
    if (open_fb() < 0) return 1;
    build_lut(gamma);      /* again: the curve depends on the controller (g_is_mtk), known only now */
    if (pwrdown_ms >= 0) set_pwrdown(pwrdown_ms);

    int rc = 0;
    if (!strcmp(args[0], "run") && na >= 4) rc = cmd_run(args[1], args[2], args[3]);
    else if (!strcmp(args[0], "test")) {
        uint8_t *img = malloc((size_t)W * H * 4);
        fill_test(img);
        rc = push(img, 0, 0, W, H, M_FULL) < 0;
        sleep(2);
        /* a small partial update with the fast waveform */
        for (int i = 0; i < 4; i++) {
            for (int y = 1100; y < 1300; y++)
                for (int x = 100; x < 500; x++) {
                    uint8_t *p = img + ((size_t)y * W + x) * 4;
                    p[0] = p[1] = p[2] = (i & 1) ? 255 : 0;
                }
            push(img, 100, 1100, 400, 200, M_DU);
            sleep(1);
        }
        free(img);
    } else if (!strcmp(args[0], "file") && na >= 2) {
        FILE *f = fopen(args[1], "rb");
        if (!f) { perror("epd: open file"); return 1; }
        uint8_t *img = malloc((size_t)W * H * 4);
        size_t got = fread(img, 1, (size_t)W * H * 4, f);
        fclose(f);
        fprintf(stderr, "epd: read %zu bytes\n", got);
        rc = push(img, 0, 0, W, H, M_FULL) < 0;
        free(img);
    } else { fprintf(stderr, "bad arguments\n"); rc = 2; }
    restore_pwrdown();
    fbink_close(fbfd);
    return rc;
}
