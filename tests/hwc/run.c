/* tests/hwc-test.sh driver: hwcomposer.kindle (android/hwcomposer/hwc_kindle.c, built into this file for the host with
 * KFB_DIR = a temp directory) fed with SurfaceFlinger-like frames; checks which page each frame lands on and what the
 * bridge is told on epd.fifo.
 *   run <dir> ok     the bridge created fb2.ok: a dialog frame goes to page 2, the frame after it back to page 0 / 1
 *   run <dir> nofb2  no fb2.ok (a bridge that does not know page 2): dialog frames are GLES frames, "P 2" never sent */
#include "hwc_kindle.c"
#include <assert.h>

#define TW 64
#define TH 48
static int fails;
#define CHECK(c, ...) do { if (!(c)) { fails++; printf("FAIL %s:%d: ", __FILE__, __LINE__); printf(__VA_ARGS__); printf("\n"); } } while (0)

static struct vd_handle app_h, dlg_h, fbt_h, base_h, top_h, c565_h;
static uint32_t *app_px, *dlg_px, *base_px, *top_px;
static uint16_t *c565_px;
static int rfd;

static void mkbuf(struct vd_handle *h, uint32_t **px, int w, int hh, uint32_t colour)
{
    size_t sz = page_round((size_t)((hh + 1) & ~1) * ((w + 1) & ~1) * 4 + 4);
    *px = calloc(1, sz);
    for (int i = 0; i < ((w + 1) & ~1) * hh; i++) (*px)[i] = colour;
    memset(h, 0, sizeof(*h));
    h->nh.numFds = 1; h->magic = VD_MAGIC; h->size = (int)sz; h->base = (uint64_t)(uintptr_t)*px;
}

static void layer(hwc_layer_1_t *l, const struct vd_handle *h, int x, int y, int w, int hh, int blend)
{
    memset(l, 0, sizeof(*l));
    l->compositionType = HWC_FRAMEBUFFER; l->handle = (buffer_handle_t)h; l->blending = blend; l->planeAlpha = 255;
    l->sourceCropi = (hwc_rect_t){0, 0, w, hh}; l->displayFrame = (hwc_rect_t){x, y, x + w, y + hh};
    l->acquireFenceFd = l->releaseFenceFd = -1;
}

static void mkbuf16(struct vd_handle *h, uint16_t **px, int w, int hh, uint16_t colour)
{
    size_t sz = page_round((size_t)((hh + 1) & ~1) * ((w + 1) & ~1) * 2 + 4);
    *px = calloc(1, sz);
    for (int i = 0; i < ((w + 1) & ~1) * hh; i++) (*px)[i] = colour;
    memset(h, 0, sizeof(*h));
    h->nh.numFds = 1; h->magic = VD_MAGIC; h->size = (int)sz; h->base = (uint64_t)(uintptr_t)*px;
}

static void fill32(uint32_t *px, int w, int hh, uint32_t colour)
{
    for (int i = 0; i < ((w + 1) & ~1) * hh; i++) px[i] = colour;
}

/* submit an arbitrary layer stack (bottom first) plus the framebuffer target */
static char tsaid[256];
static const char *submit(hwc_composer_device_1_t *dev, hwc_layer_1_t *layers, int n,
                          int fbpage, int *overlay)
{
    static union { hwc_display_contents_1_t d; char b[sizeof(hwc_display_contents_1_t) + 6 * sizeof(hwc_layer_1_t)]; } u;
    hwc_display_contents_1_t *list = &u.d;
    memset(&u, 0, sizeof(u));
    for (int i = 0; i < n; i++) list->hwLayers[i] = layers[i];
    hwc_layer_1_t *t = &list->hwLayers[n];
    memset(t, 0, sizeof(*t));
    fbt_h.offset = fbpage * TW * TH * 4;
    t->compositionType = HWC_FRAMEBUFFER_TARGET; t->handle = (buffer_handle_t)&fbt_h;
    t->blending = HWC_BLENDING_PREMULT;
    t->acquireFenceFd = t->releaseFenceFd = -1;
    list->numHwLayers = (size_t)n + 1;
    hwc_display_contents_1_t *disp[1] = { list };
    dev->prepare(dev, 1, disp);
    *overlay = 1;
    for (int i = 0; i < n; i++)
        if (list->hwLayers[i].compositionType != HWC_OVERLAY) *overlay = 0;
    dev->set(dev, 1, disp);
    ssize_t r = read(rfd, tsaid, sizeof(tsaid) - 1);
    tsaid[r > 0 ? r : 0] = 0;
    char *nl = strchr(tsaid, '\n'); if (nl) *nl = 0;
    return tsaid;
}

/* base (opaque black) + one top layer; returns the pixel at the centre of the page hwc_set just wrote */
static uint32_t compose_top(hwc_composer_device_1_t *dev, const struct vd_handle *top,
                            int blend, int plane_alpha, int *overlay)
{
    hwc_layer_1_t ls[2];
    layer(&ls[0], &base_h, 0, 0, TW, TH, HWC_BLENDING_NONE);
    layer(&ls[1], top, 0, 0, TW, TH, blend);
    ls[1].planeAlpha = (uint8_t)plane_alpha;
    submit(dev, ls, 2, 0, overlay);
    return ((const uint32_t *)page_ptr((struct ctx *)dev, ((struct ctx *)dev)->last_page))[(TH / 2) * TW + TW / 2];
}

/* one frame: app, [dim, dialog], framebuffer target on page fbpage; returns what the bridge was told */
static char said[256];
static const char *frame(hwc_composer_device_1_t *dev, int dialog, int fbpage, int *overlay)
{
    static union { hwc_display_contents_1_t d; char b[sizeof(hwc_display_contents_1_t) + 5 * sizeof(hwc_layer_1_t)]; } u;
    hwc_display_contents_1_t *list = &u.d;
    memset(&u, 0, sizeof(u));
    size_t n = 0;
    layer(&list->hwLayers[n++], &app_h, 0, 0, TW, TH, HWC_BLENDING_NONE);
    if (dialog) {
        hwc_layer_1_t *d = &list->hwLayers[n++];
        memset(d, 0, sizeof(*d));
        d->compositionType = HWC_FRAMEBUFFER; d->flags = HWC_SKIP_LAYER; d->blending = HWC_BLENDING_PREMULT; d->planeAlpha = 255;
        d->displayFrame = (hwc_rect_t){-TW / 2, -TH / 2, TW + TW / 2, TH + TH / 2};    /* WindowManager's 1.5x quad */
        d->acquireFenceFd = d->releaseFenceFd = -1;
        layer(&list->hwLayers[n++], &dlg_h, 8, 8, TW - 16, TH - 16, HWC_BLENDING_PREMULT);
    }
    hwc_layer_1_t *t = &list->hwLayers[n++];
    memset(t, 0, sizeof(*t));
    fbt_h.offset = fbpage * TW * TH * 4;
    t->compositionType = HWC_FRAMEBUFFER_TARGET; t->handle = (buffer_handle_t)&fbt_h; t->blending = HWC_BLENDING_PREMULT;
    t->acquireFenceFd = t->releaseFenceFd = -1;
    list->numHwLayers = n;
    hwc_display_contents_1_t *disp[1] = { list };
    dev->prepare(dev, 1, disp);
    *overlay = list->hwLayers[0].compositionType == HWC_OVERLAY;
    dev->set(dev, 1, disp);
    ssize_t r = read(rfd, said, sizeof(said) - 1);
    said[r > 0 ? r : 0] = 0;
    char *nl = strchr(said, '\n'); if (nl) *nl = 0;
    return said;
}

int main(int argc, char **argv)
{
    (void)argc;
    const char *dir = argv[1]; int ok = !strcmp(argv[2], "ok");
    char p[600];
    snprintf(p, sizeof(p), "%s/fifo-check", dir);       /* KFB_DIR is compiled in: make sure it is this dir */
    assert(!strncmp(KFB_DIR, dir, strlen(dir)));
    rfd = open(KFB_FIFO, O_RDONLY | O_NONBLOCK);
    assert(rfd >= 0);
    mkbuf(&app_h, &app_px, TW, TH, 0xff102030u);
    mkbuf(&dlg_h, &dlg_px, TW - 16, TH - 16, 0xffe0e0e0u);
    mkbuf(&base_h, &base_px, TW, TH, 0xff000000u);
    mkbuf(&top_h, &top_px, TW, TH, 0xff0000ffu);
    mkbuf16(&c565_h, &c565_px, TW, TH, 0xf800);
    memset(&fbt_h, 0, sizeof(fbt_h)); fbt_h.nh.numFds = 1; fbt_h.magic = VD_MAGIC; fbt_h.flags = VD_FLAG_FB;
    hw_device_t *hd = NULL;
    int rc = HAL_MODULE_INFO_SYM.common.methods->open(&HAL_MODULE_INFO_SYM.common, HWC_HARDWARE_COMPOSER, &hd);
    CHECK(rc == 0 && hd, "open: %d", rc);
    if (!hd) return 1;
    hwc_composer_device_1_t *dev = (hwc_composer_device_1_t *)hd;
    struct ctx *c = (struct ctx *)dev;
    int ovl;
    const char *s = frame(dev, 0, 0, &ovl);
    CHECK(ovl && !strncmp(s, "P 0", 3), "app frame: overlay %d, said '%s'", ovl, s);
    CHECK(((uint32_t *)c->fb)[0] == 0xff102030u, "page 0 holds the app");
    for (int i = 0; i < 3; i++) {          /* the dialog fades in: a few frames */
        s = frame(dev, 1, i & 1, &ovl);
        if (ok) CHECK((ovl && s[0] == 'P' && s[2] == '2') || (ovl && !s[0]), "dialog frame %d: overlay %d, said '%s' (want P 2)", i, ovl, s);
        else CHECK(!ovl && strncmp(s, "P 2", 3), "dialog frame %d without fb2.ok: overlay %d, said '%s' (want GLES, never P 2)", i, ovl, s);
    }
    if (ok) {
        uint32_t mid = ((uint32_t *)c->fb2)[(TH / 2) * TW + TW / 2], edge = ((uint32_t *)c->fb2)[1];
        CHECK(mid == 0xffe0e0e0u, "page 2: dialog in the middle (%08x)", mid);
        CHECK(edge != 0xff102030u && (edge & 0xff) < 0x30, "page 2: app under the veil is darker (%08x)", edge);
    }
    /* the dialog is gone: the app changes and must reach a page the bridge reads (0 / 1 here, never 2) */
    for (int i = 0; i < TW * TH; i++) app_px[i] = 0xff405060u;
    s = frame(dev, 0, 0, &ovl);
    CHECK(ovl && s[0] == 'P' && (s[2] == '0' || s[2] == '1'), "frame after the dialog: overlay %d, said '%s' (want P 0 / P 1)", ovl, s);
    int pg = s[0] ? s[2] - '0' : 0;
    CHECK(((uint32_t *)(c->fb + (size_t)(pg & 1) * c->page_bytes))[5] == 0xff405060u, "page %d holds the new app picture", pg);
    for (int i = 0; i < TW * TH; i++) app_px[i] = 0xff708090u;
    for (int i = 0; i < TW; i++) app_px[i] = 0xff708090u;
    s = frame(dev, 0, 0, &ovl);
    CHECK(ovl && s[0] == 'P' && s[2] != '2', "next frame: said '%s' (want not page 2)", s);

    /* --- HWC 1.2: planeAlpha for every supported source layout, straight-alpha COVERAGE and the reject tail --- */
    CHECK(dev->common.version == HWC_DEVICE_API_VERSION_1_2,
          "default device version %08x (want HWC 1.2)", dev->common.version);
    fill32(base_px, TW, TH, 0xff000000u);          /* opaque black destination */

    fill32(top_px, TW, TH, 0xff0000ffu);           /* premultiplied opaque red */
    uint32_t got = compose_top(dev, &top_h, HWC_BLENDING_PREMULT, 0, &ovl);
    CHECK(ovl && got == 0xff000000u, "premult planeAlpha=0: overlay %d px %08x (want black)", ovl, got);
    got = compose_top(dev, &top_h, HWC_BLENDING_PREMULT, 128, &ovl);
    CHECK(ovl && got == 0xff000080u, "premult planeAlpha=128: overlay %d px %08x", ovl, got);
    got = compose_top(dev, &top_h, HWC_BLENDING_PREMULT, 255, &ovl);
    CHECK(ovl && got == 0xff0000ffu, "premult planeAlpha=255: overlay %d px %08x", ovl, got);

    fill32(top_px, TW, TH, 0x000000ffu);           /* RGBX, X byte is not alpha */
    got = compose_top(dev, &top_h, HWC_BLENDING_NONE, 0, &ovl);
    CHECK(ovl && got == 0xff000000u, "RGBX planeAlpha=0: overlay %d px %08x", ovl, got);
    got = compose_top(dev, &top_h, HWC_BLENDING_NONE, 128, &ovl);
    CHECK(ovl && got == 0xff000080u, "RGBX planeAlpha=128: overlay %d px %08x", ovl, got);
    got = compose_top(dev, &top_h, HWC_BLENDING_NONE, 255, &ovl);
    CHECK(ovl && got == 0x000000ffu, "RGBX planeAlpha=255: overlay %d px %08x", ovl, got);

    fill32(top_px, TW, TH, 0xff0000ffu);           /* back to a 32-bit colour for the 565 tests below */
    for (int i = 0; i < ((TW + 1) & ~1) * TH; i++) c565_px[i] = 0xf800;
    got = compose_top(dev, &c565_h, HWC_BLENDING_NONE, 0, &ovl);
    CHECK(ovl && got == 0xff000000u, "565 planeAlpha=0: overlay %d px %08x", ovl, got);
    got = compose_top(dev, &c565_h, HWC_BLENDING_NONE, 128, &ovl);
    CHECK(ovl && got == 0xff000080u, "565 NONE planeAlpha=128: overlay %d px %08x", ovl, got);
    got = compose_top(dev, &c565_h, HWC_BLENDING_NONE, 255, &ovl);
    CHECK(ovl && got == 0xff0000ffu, "565 NONE planeAlpha=255: overlay %d px %08x", ovl, got);
    got = compose_top(dev, &c565_h, HWC_BLENDING_PREMULT, 128, &ovl);
    CHECK(ovl && got == 0xff000080u, "565 PREMULT planeAlpha=128: overlay %d px %08x", ovl, got);
    got = compose_top(dev, &c565_h, HWC_BLENDING_PREMULT, 255, &ovl);
    CHECK(ovl && got == 0xff0000ffu, "565 PREMULT planeAlpha=255: overlay %d px %08x", ovl, got);

    fill32(top_px, TW, TH, 0x000000ffu);           /* straight alpha 0, non-zero red: must not ghost */
    got = compose_top(dev, &top_h, HWC_BLENDING_COVERAGE, 255, &ovl);
    CHECK(ovl && got == 0xff000000u, "COVERAGE alpha=0 non-zero RGB: overlay %d px %08x (ghost!)", ovl, got);
    fill32(top_px, TW, TH, 0x800000ffu);           /* straight alpha 128, red */
    got = compose_top(dev, &top_h, HWC_BLENDING_COVERAGE, 255, &ovl);
    CHECK(ovl && got == 0xff000080u, "COVERAGE alpha=128: overlay %d px %08x", ovl, got);
    fill32(top_px, TW, TH, 0xff0000ffu);           /* straight alpha 255, red */
    got = compose_top(dev, &top_h, HWC_BLENDING_COVERAGE, 255, &ovl);
    CHECK(ovl && got == 0xff0000ffu, "COVERAGE alpha=255: overlay %d px %08x", ovl, got);
    fill32(top_px, TW, TH, 0x800000ffu);           /* straight alpha 128 + planeAlpha 128 -> 64 */
    got = compose_top(dev, &top_h, HWC_BLENDING_COVERAGE, 128, &ovl);
    CHECK(ovl && got == 0xff000040u, "COVERAGE alpha=128 planeAlpha=128: overlay %d px %08x", ovl, got);

    /* reject counters: one scaled frame and one skipped frame, counted once each and visible in the dump */
    unsigned long before = c->n_rej_scale;
    hwc_layer_1_t bad;
    layer(&bad, &top_h, 0, 0, TW, TH, HWC_BLENDING_NONE);
    bad.displayFrame = (hwc_rect_t){0, 0, TW / 2, TH / 2};       /* 64x48 crop into 32x24: scaled */
    submit(dev, &bad, 1, 0, &ovl);
    CHECK(!ovl && c->n_rej_scale == before + 1,
          "scaled layer: overlay %d, n_rej_scale %lu -> %lu", ovl, before, c->n_rej_scale);
    before = c->n_rej_skip;
    layer(&bad, &top_h, 0, 0, TW, TH, HWC_BLENDING_NONE);
    bad.flags = HWC_SKIP_LAYER;
    submit(dev, &bad, 1, 0, &ovl);
    CHECK(!ovl && c->n_rej_skip == before + 1,
          "skip layer: overlay %d, n_rej_skip %lu -> %lu", ovl, before, c->n_rej_skip);

    char d2[1200]; dev->dump(dev, d2, sizeof(d2));
    const char *rj = strstr(d2, ", rej(skip=");
    CHECK(rj != NULL, "dump has no rej(...) tail: %s", d2);
    unsigned long ds = 0, dsc = 0, dx = 0, db = 0, da = 0, df = 0, dh = 0, dl = 0, dc = 0;
    if (rj) {
        int nf = sscanf(rj, ", rej(skip=%lu scale=%lu xform=%lu blend=%lu alpha=%lu fmt=%lu handle=%lu layers=%lu crop=%lu)",
                        &ds, &dsc, &dx, &db, &da, &df, &dh, &dl, &dc);
        CHECK(nf == 9, "rej tail parsed %d/9 fields: %s", nf, rj);
        CHECK(ds == c->n_rej_skip && dsc == c->n_rej_scale && dx == c->n_rej_xform &&
              db == c->n_rej_blend && da == c->n_rej_alpha && df == c->n_rej_fmt &&
              dh == c->n_rej_handle && dl == c->n_rej_layers && dc == c->n_rej_crop,
              "dump reject counters diverge from struct ctx");
    }
    CHECK(strstr(d2, "api=1.2") != NULL, "dump does not advertise api=1.2: %s", d2);

    /* /dev/kfb/hwc.api11: a new device advertises the old 1.1 API for an instant rollback */
    int afd = open(KFB_API11, O_WRONLY | O_CREAT | O_TRUNC, 0644);
    CHECK(afd >= 0, "create %s", KFB_API11);
    if (afd >= 0) close(afd);
    hw_device_t *hd11 = NULL;
    rc = HAL_MODULE_INFO_SYM.common.methods->open(&HAL_MODULE_INFO_SYM.common, HWC_HARDWARE_COMPOSER, &hd11);
    CHECK(rc == 0 && hd11 && hd11->version == HWC_DEVICE_API_VERSION_1_1,
          "hwc.api11 rollback: rc=%d version=%08x", rc, hd11 ? hd11->version : 0);
    unlink(KFB_API11);

    char d[1024]; dev->dump(dev, d, sizeof(d)); printf("%s", d);
    printf("%s: %s\n", ok ? "fb2.ok" : "no fb2.ok", fails ? "FAILED" : "ok");
    return fails != 0;
}
