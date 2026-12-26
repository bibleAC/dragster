#include <Wire.h>
#include "sccb.h"

static sccb_err_t from_wire(uint8_t rc) {
    sccb_err_t ret;
    switch(rc) {
        case 0:
            ret = SCCB_OK;
            break;
        case 2:
            ret = SCCB_ERR_ADDR_NACK;
            break;
        case 3:
            ret = SCCB_ERR_DATA_NACK;
            break;
        case 5:
            ret = SCCB_ERR_TIMEOUT;
            break;
        default:
            ret = SCCB_ERR_BUS;
            break;
    }
    return ret;
}

sccb_err_t sccb_init(
    sccb_dev_t *dev,
    void *bus,
    uint8_t addr,
    uint32_t clock_hz
) {
    if(addr > 0x7F || dev == NULL || bus == NULL) {
        return SCCB_ERR_ARG;
    }

    *dev = (sccb_dev_t) {
        .bus = bus,
        .addr = addr,
    };

    static_cast<TwoWire *>(bus)->begin();
    static_cast<TwoWire *>(bus)->setClock(clock_hz);
    return SCCB_OK;
}

sccb_err_t sccb_probe(const sccb_dev_t *dev) {
    if(dev == NULL || dev->bus == NULL) return SCCB_ERR_ARG;
    static_cast<TwoWire *>(dev->bus)->beginTransmission(dev->addr);
    return from_wire(
        static_cast<TwoWire *>(dev->bus)->endTransmission()
    );
}

sccb_err_t sccb_write(
    const sccb_dev_t *dev,
    uint8_t reg,
    uint8_t val
) {
    if(dev == NULL || dev->bus == NULL) return SCCB_ERR_ARG;
    TwoWire *bus = static_cast<TwoWire *>(dev->bus);
    bus->beginTransmission(dev->addr);
    bus->write(reg);
    bus->write(val);
    return from_wire(bus->endTransmission());
}

sccb_err_t sccb_read(
    const sccb_dev_t *dev,
    uint8_t reg,
    uint8_t *val
) {
    if(dev == NULL || dev->bus == NULL || val == NULL)
        return SCCB_ERR_ARG;
    TwoWire *bus = static_cast<TwoWire *>(dev->bus);

    bus->beginTransmission(dev->addr);
    bus->write(reg);
    uint8_t ret = bus->endTransmission(true);
    if(ret != 0) return from_wire(ret);

    uint8_t bytes_received = bus->requestFrom(
        dev->addr,
        (uint8_t) 1,
        true
    );
    if(bytes_received != 1) return SCCB_ERR_SHORT_READ;
    *val = bus->read();
    return SCCB_OK;
}

sccb_err_t sccb_update_bits(
    const sccb_dev_t *dev,
    uint8_t reg,
    uint8_t mask,
    uint8_t val
) {
    uint8_t old_val;
    sccb_err_t ret = sccb_read(dev, reg, &old_val);
    if(ret != SCCB_OK) {
        return ret;
    }

    uint8_t new_val = (old_val & ~mask) | (val & mask);
    if(new_val == old_val)
        return SCCB_OK;
    else
        return sccb_write(dev, reg, new_val);
}

sccb_err_t sccb_write_table(
    const sccb_dev_t *dev,
    const sccb_reg_val_t *table,
    size_t count,
    size_t *failed_at
) {
    if(table == NULL && count > 0) return SCCB_ERR_ARG;
    for(size_t i = 0; i < count; i++) {
        sccb_err_t ret = sccb_write(dev, table[i].reg, table[i].val);
        if(ret != SCCB_OK) {
            if(failed_at != NULL) *failed_at = i;
            return ret;
        }
    }
    return SCCB_OK;
}

const char *sccb_strerror(sccb_err_t err) {
    switch(err) {
        case SCCB_OK:
            return "OK";
        case SCCB_ERR_ADDR_NACK:
            return "Address NACK (no device)";
        case SCCB_ERR_DATA_NACK:
            return "data NACK";
        case SCCB_ERR_TIMEOUT:
            return "timeout";
        case SCCB_ERR_BUS:
            return "bus error";
        case SCCB_ERR_SHORT_READ:
            return "short read";
        case SCCB_ERR_ARG:
            return "invalid argument";
    }
    return "unknown error";
}
