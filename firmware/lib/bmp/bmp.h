#pragma once
#include <stdint.h>
#include <stddef.h>

#define BMP_GRAY8_HEADER_SIZE 1078u

#ifdef __cplusplus
    extern "C" {
#endif

size_t   bmp_gray8_header(uint8_t *out, int w, int h);
uint32_t bmp_gray8_stride(uint32_t w);

#ifdef __cplusplus
}
#endif
