#include <Arduino.h>
#include <stdarg.h>
#include <stdio.h>
#include "ov7725.h"
#include "ov7725_regs.h"
#include "sccb.h"

static const sccb_reg_val_t init_table[] = {
    {OV7725_REG_COM7, OV7725_COM7_RES_QVGA | OV7725_COM7_OFMT_YUV},
    {OV7725_REG_CLKRC, 0x00},
    {OV7725_REG_COM10, OV7725_COM10_PCLK_GATED},
};

/* Write the reason into why and return err, so each check is one line. */
static ov7725_err_t fail(
    char *why,
    size_t why_len,
    ov7725_err_t err,
    const char *fmt,
    ...
) {
    if(why != NULL && why_len > 0) {
        va_list ap;
        va_start(ap, fmt);
        vsnprintf(why, why_len, fmt, ap);
        va_end(ap);
    }
    return err;
}

ov7725_err_t ov7725_init(
    const sccb_dev_t *dev,
    char *why,
    size_t why_len
) {
    uint8_t pid = 0, ver = 0;
    sccb_err_t e = sccb_read(dev, OV7725_REG_PID, &pid);
    if(e == SCCB_OK) e = sccb_read(dev, OV7725_REG_VER, &ver);
    if(e != SCCB_OK)
        return fail(
            why,
            why_len,
            OV7725_ERR_BUS,
            "OV7725 bus: %s reading PID/VER",
            sccb_strerror(e)
        );
    if(pid != 0x77 || ver != 0x21)
        return fail(
            why,
            why_len,
            OV7725_ERR_WRONG_ID,
            "OV7725 wrong PID/VER: 0x%02X 0x%02X",
            pid,
            ver
        );

    e = sccb_write(dev, OV7725_REG_COM7, OV7725_COM7_RESET);
    if(e != SCCB_OK)
        return fail(
            why,
            why_len,
            OV7725_ERR_BUS,
            "OV7725 bus: %s @ 0x%02X",
            sccb_strerror(e),
            OV7725_REG_COM7
        );
    delay(10);

    /* Write each register and read it straight back. */
    for(size_t i = 0; i < sizeof init_table / sizeof init_table[0];
        i++) {
        const uint8_t reg = init_table[i].reg,
                      val = init_table[i].val;
        uint8_t got = 0;
        e = sccb_write(dev, reg, val);
        if(e == SCCB_OK) e = sccb_read(dev, reg, &got);
        if(e != SCCB_OK)
            return fail(
                why,
                why_len,
                OV7725_ERR_BUS,
                "OV7725 bus: %s @ 0x%02X",
                sccb_strerror(e),
                reg
            );
        if(got != val)
            return fail(
                why,
                why_len,
                OV7725_ERR_VERIFY,
                "OV7725 verify: expected 0x%02X got 0x%02X @ 0x%02X",
                val,
                got,
                reg
            );
    }
    return OV7725_OK;
}
