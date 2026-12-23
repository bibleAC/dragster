#pragma once
#include <stdint.h>

typedef enum {
    IMG_OK = 0,
    IMG_ERR_OPEN,     /* fopen failed */
    IMG_ERR_FORMAT,   /* not a P5/P6 file, bad header, maxval > 255 */
    IMG_ERR_IO,       /* short read/write */
    IMG_ERR_ARG,
    IMG_ERR_NOMEM,
} img_err_t;

/* 8-bit grayscale, P5 */
img_err_t pgm_write(const char *path, const uint8_t *img, int w, int h);
img_err_t pgm_load (const char *path, uint8_t **img, int *w, int *h);  /* *img is malloc'd; caller frees */

/* 24-bit colour, P6: 3 bytes per pixel, R G B, rows top to bottom */
img_err_t ppm_write(const char *path, const uint8_t *rgb, int w, int h);

const char *img_strerror(img_err_t e);
