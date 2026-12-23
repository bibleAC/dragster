#include "bmp.h"

#include <string.h>

#define OFF_FILE_SIZE   2u
#define OFF_WIDTH       18u
#define OFF_HEIGHT      22u
#define OFF_IMAGE_SIZE  34u
#define OFF_PALETTE     54u

static const uint8_t header_template[OFF_PALETTE] = {
    [0]  = 'B', [1] = 'M',
    [10] = 0x36, [11] = 0x04,
    [14] = 40,
    [26] = 1,
    [28] = 8,
    [46] = 0x00, [47] = 0x01,
};

static void put32(uint8_t *p, uint32_t v)
{
    p[0] = (uint8_t)(v);
    p[1] = (uint8_t)(v >> 8);
    p[2] = (uint8_t)(v >> 16);
    p[3] = (uint8_t)(v >> 24);
}

uint32_t bmp_gray8_stride(uint32_t w)
{
    return (w + 3u) & ~3u;
}

size_t bmp_gray8_header(uint8_t *out, int w, int h)
{
    if (w <= 0 || h <= 0)
        return 0;

    const uint32_t image_size = bmp_gray8_stride((uint32_t)w) * (uint32_t)h;

    memcpy(out, header_template, sizeof header_template);

    put32(out + OFF_FILE_SIZE,  BMP_GRAY8_HEADER_SIZE + image_size);
    put32(out + OFF_WIDTH,      (uint32_t)w);
    put32(out + OFF_HEIGHT,     (uint32_t)(-h));
    put32(out + OFF_IMAGE_SIZE, image_size);

    uint8_t *pal = out + OFF_PALETTE;
    for (unsigned i = 0; i < 256; i++) {
        pal[4 * i + 0] = (uint8_t)i;
        pal[4 * i + 1] = (uint8_t)i;
        pal[4 * i + 2] = (uint8_t)i;
        pal[4 * i + 3] = 0;
    }

    return BMP_GRAY8_HEADER_SIZE;
}
