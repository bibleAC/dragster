#pragma once

#include <stddef.h>
#include <stdint.h>

#define SCCB_CLOCK_HZ 100000

typedef enum {
    SCCB_OK = 0,
    SCCB_ERR_ADDR_NACK,     /* no device answered at this address */
    SCCB_ERR_DATA_NACK,     /* device rejected a register/data byte */
    SCCB_ERR_TIMEOUT,
    SCCB_ERR_BUS,           /* any other Wire error */
    SCCB_ERR_SHORT_READ,    /* requestFrom() returned fewer bytes */
    SCCB_ERR_ARG,           /* NULL pointer etc. */
} sccb_err_t;

typedef struct {
    void   *bus;            /* TwoWire* (e.g. &Wire), opaque to C code */
    uint8_t addr;           /* 7-bit address, e.g. OV7725_SCCB_ADDR */
} sccb_dev_t;

typedef struct {
    uint8_t reg;
    uint8_t val;
} sccb_reg_val_t;

sccb_err_t sccb_init(sccb_dev_t *dev, void *bus, uint8_t addr, uint32_t clock_hz);
sccb_err_t sccb_probe(const sccb_dev_t *dev);
sccb_err_t sccb_write(const sccb_dev_t *dev, uint8_t reg, uint8_t val);
sccb_err_t sccb_read(const sccb_dev_t *dev, uint8_t reg, uint8_t *val);
sccb_err_t sccb_update_bits(const sccb_dev_t *dev, uint8_t reg,
                            uint8_t mask, uint8_t val);
sccb_err_t sccb_write_table(const sccb_dev_t *dev, const sccb_reg_val_t *table,
                            size_t count, size_t *failed_at);
const char *sccb_strerror(sccb_err_t err);
