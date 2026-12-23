#pragma once
#include <stddef.h>
#include "sccb.h"

typedef enum {
    OV7725_OK,
    OV7725_ERR_BUS,
    OV7725_ERR_WRONG_ID,
    OV7725_ERR_VERIFY,
} ov7725_err_t;

/* Check the camera's ID, reset it and set it up for QVGA YUV with a gated
 * PCLK, reading every register back. On failure, why gets a one-line
 * description (register, values read, bus error) of why_len bytes at most. */
ov7725_err_t ov7725_init(const sccb_dev_t *dev, char *why, size_t why_len);
