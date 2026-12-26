#include "ota_flash.h"

#include <string.h>

#include "FreeRTOS.h"
#include "task.h"

#define BLOCK   65536u                  /* erased in one go */
#define PAGE    256u                    /* one write must stay inside a page */

/* From the Teensy core (eeprom.c), which has no header for them. */
void eepromemu_flash_write(void *addr, const void *data, uint32_t len);
void eepromemu_flash_erase_64K_block(void *addr);

extern uint32_t _flashimagelen;         /* linker symbol: its address is the size of the running firmware */

static uint8_t *staged(uint32_t addr)
{
    return (uint8_t *) (uintptr_t) (OTA_STAGING_ADDR + addr);
}

static bool in_range(uint32_t addr, uint32_t n)
{
    return addr <= OTA_STAGING_BYTES && n <= OTA_STAGING_BYTES - addr;
}

static bool is_erased(const uint8_t *p, uint32_t n)
{
    for (uint32_t i = 0; i < n; i++)
        if (p[i] != 0xFF) return false;
    return true;
}

static bool flash_erase(void *ctx, uint32_t size)
{
    (void) ctx;
    if (!in_range(0, size)) return false;
    if ((uintptr_t) &_flashimagelen > OTA_STAGING_ADDR - 0x60000000u) return false;

    for (uint32_t addr = 0; addr < size; addr += BLOCK) {
        if (is_erased(staged(addr), BLOCK)) continue;
        eepromemu_flash_erase_64K_block(staged(addr));
        if (!is_erased(staged(addr), BLOCK)) return false;
        vTaskDelay(1);                  /* let the other tasks run */
    }
    return true;
}

static bool flash_write(void *ctx, uint32_t addr, const uint8_t *data, uint32_t n)
{
    (void) ctx;
    if (!in_range(addr, n)) return false;

    while (n > 0) {
        const uint32_t room = PAGE - addr % PAGE;
        const uint32_t len  = n < room ? n : room;
        eepromemu_flash_write(staged(addr), data, len);
        if (memcmp(staged(addr), data, len) != 0) return false;
        addr += len;
        data += len;
        n    -= len;
    }
    return true;
}

static bool flash_read(void *ctx, uint32_t addr, uint8_t *data, uint32_t n)
{
    (void) ctx;
    if (!in_range(addr, n)) return false;
    memcpy(data, staged(addr), n);
    return true;
}

const ota_flash_t ota_flash = {
    .capacity = OTA_STAGING_BYTES,
    .erase    = flash_erase,
    .write    = flash_write,
    .read     = flash_read,
};
