#pragma once
#include <stddef.h>
#include "sccb.h"

typedef enum {
    OV7725_OK,
    OV7725_ERR_BUS,
    OV7725_ERR_WRONG_ID,
    OV7725_ERR_VERIFY,
} ov7725_err_t;

ov7725_err_t ov7725_init(
    const sccb_dev_t *dev,
    char *why,
    size_t why_len
);
