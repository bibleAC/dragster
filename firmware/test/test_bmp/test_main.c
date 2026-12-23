/*
 * Unit tests for the 8-bit grayscale BMP header writer.
 *
 * Expected API (lib/bmp/bmp.h):
 *     size_t bmp_gray8_header(uint8_t *out, int w, int h);
 *   - writes file header (14) + BITMAPINFOHEADER (40) + 256-entry palette (1024)
 *   - returns the number of bytes written (1078)
 *   - image is top-down (negative biHeight), rows padded to 4 bytes
 *
 * Run with:  pio test -e native
 * The last test writes test_gradient.bmp in the project root for a visual check:
 *   - smooth black -> white from left to right
 *   - a white block in the TOP-LEFT corner (if it is bottom-left, the image is flipped)
 *   - a 1-pixel black column on the far right edge (if it is missing or wrapped, the row
 *     padding is wrong)
 */

#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <unity.h>

#include "bmp.h"

#define HDR_SIZE      (14u + 40u + 1024u)
#define W             320
#define H             240
#define W_PAD         321                 /* stride must round up to 324 */
#define STRIDE(w)     ((((uint32_t)(w)) + 3u) & ~3u)

static uint8_t hdr[HDR_SIZE + 16];        /* + slack to detect overruns */

/* Read little-endian fields straight from the byte buffer, so the test
 * does not depend on struct packing in the implementation. */
static uint16_t rd16(const uint8_t *p) { return (uint16_t)(p[0] | (p[1] << 8)); }
static uint32_t rd32(const uint8_t *p)
{
    return (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
}

void setUp(void)
{
    memset(hdr, 0xAA, sizeof hdr);         /* poison so untouched bytes are visible */
}

void tearDown(void) {}

/* ---------- size / bounds ---------- */

static void test_returns_header_size(void)
{
    TEST_ASSERT_EQUAL_size_t(HDR_SIZE, bmp_gray8_header(hdr, W, H));
}

static void test_does_not_write_past_header(void)
{
    bmp_gray8_header(hdr, W, H);
    for (size_t i = HDR_SIZE; i < sizeof hdr; i++)
        TEST_ASSERT_EQUAL_HEX8_MESSAGE(0xAA, hdr[i], "wrote past end of header");
}

/* ---------- BITMAPFILEHEADER (14 bytes) ---------- */

static void test_file_header(void)
{
    bmp_gray8_header(hdr, W, H);
    TEST_ASSERT_EQUAL_CHAR('B', hdr[0]);
    TEST_ASSERT_EQUAL_CHAR('M', hdr[1]);
    TEST_ASSERT_EQUAL_UINT32(HDR_SIZE + STRIDE(W) * H, rd32(&hdr[2]));  /* bfSize    */
    TEST_ASSERT_EQUAL_UINT16(0, rd16(&hdr[6]));                          /* reserved1 */
    TEST_ASSERT_EQUAL_UINT16(0, rd16(&hdr[8]));                          /* reserved2 */
    TEST_ASSERT_EQUAL_UINT32(HDR_SIZE, rd32(&hdr[10]));                  /* bfOffBits */
}

/* ---------- BITMAPINFOHEADER (40 bytes, starts at 14) ---------- */

static void test_info_header(void)
{
    bmp_gray8_header(hdr, W, H);
    const uint8_t *ih = &hdr[14];
    TEST_ASSERT_EQUAL_UINT32(40, rd32(&ih[0]));                     /* biSize          */
    TEST_ASSERT_EQUAL_INT32(W, (int32_t)rd32(&ih[4]));              /* biWidth         */
    TEST_ASSERT_EQUAL_INT32(-H, (int32_t)rd32(&ih[8]));             /* biHeight, top-down */
    TEST_ASSERT_EQUAL_UINT16(1, rd16(&ih[12]));                     /* biPlanes        */
    TEST_ASSERT_EQUAL_UINT16(8, rd16(&ih[14]));                     /* biBitCount      */
    TEST_ASSERT_EQUAL_UINT32(0, rd32(&ih[16]));                     /* BI_RGB          */
    TEST_ASSERT_EQUAL_UINT32(STRIDE(W) * H, rd32(&ih[20]));         /* biSizeImage     */
    TEST_ASSERT_EQUAL_UINT32(256, rd32(&ih[32]));                   /* biClrUsed       */
    TEST_ASSERT_EQUAL_UINT32(0, rd32(&ih[36]));                     /* biClrImportant  */
}

/* ---------- palette (1024 bytes, starts at 54) ---------- */

static void test_palette_is_gray_ramp(void)
{
    bmp_gray8_header(hdr, W, H);
    const uint8_t *pal = &hdr[54];
    for (int i = 0; i < 256; i++) {
        TEST_ASSERT_EQUAL_UINT8(i, pal[i * 4 + 0]);   /* B */
        TEST_ASSERT_EQUAL_UINT8(i, pal[i * 4 + 1]);   /* G */
        TEST_ASSERT_EQUAL_UINT8(i, pal[i * 4 + 2]);   /* R */
        TEST_ASSERT_EQUAL_UINT8(0, pal[i * 4 + 3]);   /* reserved */
    }
}

/* ---------- row padding ---------- */

static void test_padding_for_width_not_multiple_of_4(void)
{
    bmp_gray8_header(hdr, W_PAD, H);
    TEST_ASSERT_EQUAL_UINT32(324u * H, rd32(&hdr[14 + 20]));            /* biSizeImage */
    TEST_ASSERT_EQUAL_UINT32(HDR_SIZE + 324u * H, rd32(&hdr[2]));       /* bfSize      */
    TEST_ASSERT_EQUAL_INT32(W_PAD, (int32_t)rd32(&hdr[14 + 4]));        /* real width  */
}

/* ---------- visual check ---------- */

static void test_write_gradient_file(void)
{
    const int w = W_PAD;                    /* odd width exercises padding */
    const int h = H;
    const uint32_t stride = STRIDE(w);
    uint8_t row[STRIDE(W_PAD)];

    FILE *f = fopen("test_gradient.bmp", "wb");
    TEST_ASSERT_NOT_NULL_MESSAGE(f, "could not create test_gradient.bmp");

    size_t n = bmp_gray8_header(hdr, w, h);
    TEST_ASSERT_EQUAL_size_t(n, fwrite(hdr, 1, n, f));

    for (int y = 0; y < h; y++) {
        memset(row, 0, sizeof row);
        for (int x = 0; x < w - 1; x++)
            row[x] = (uint8_t)((x * 255) / (w - 2));
        row[w - 1] = 0;                     /* black edge column */
        if (y < h / 6)                      /* white marker, top-left */
            memset(row, 255, (size_t)(w / 6));
        TEST_ASSERT_EQUAL_size_t(stride, fwrite(row, 1, stride, f));
    }

    long size = ftell(f);
    fclose(f);
    TEST_ASSERT_EQUAL_INT32((int32_t)(HDR_SIZE + stride * (uint32_t)h), (int32_t)size);
}

int main(void)
{
    UNITY_BEGIN();
    RUN_TEST(test_returns_header_size);
    RUN_TEST(test_does_not_write_past_header);
    RUN_TEST(test_file_header);
    RUN_TEST(test_info_header);
    RUN_TEST(test_palette_is_gray_ramp);
    RUN_TEST(test_padding_for_width_not_multiple_of_4);
    RUN_TEST(test_write_gradient_file);
    return UNITY_END();
}
