/* SPDX-License-Identifier: GPL-3.0-or-later */
#ifndef VD_Y8_H
#define VD_Y8_H

#include <stddef.h>
#include <stdint.h>

#define VD_Y8_MAGIC      0x56445938u
#define VD_Y8_VERSION    1u
#define VD_Y8_FMT_RGBX   0u
#define VD_Y8_FMT_Y8     1u
#define VD_Y8_SLOT_NONE  0xFFFFFFFFu
#define VD_Y8_HEADER_BYTES 4096u

/* Little-endian. Two complete frames follow the header at slot_bytes intervals.
 * The producer releases commit_seq after storing the pixels and commit metadata.
 * Reader and writer reserve a slot before checking the other side's reservation. */
struct vd_y8_hdr {
    uint32_t magic, version, epoch, width, height, stride, slot_bytes, slot_count;
    uint32_t commit_seq, commit_slot, commit_y0, commit_y1, active_format;
    uint32_t reader_slot;  /* EPD reservation */
    uint32_t rgbx_page;
    uint32_t writer_slot;  /* HWC reservation, including when reusing the committed slot */
    uint8_t reserved[VD_Y8_HEADER_BYTES - 64];
};

_Static_assert(offsetof(struct vd_y8_hdr, reserved) == 64, "Y8 header prefix");
_Static_assert(sizeof(struct vd_y8_hdr) == VD_Y8_HEADER_BYTES, "Y8 header layout");

#endif
