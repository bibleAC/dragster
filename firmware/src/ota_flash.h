/*
 * ota_flash: where a new firmware is kept until it is swapped in.
 *
 *   0x60000000  the running firmware
 *   0x60400000  the new one: OTA_STAGING_BYTES
 *   0x607C0000  EEPROM emulation and the Teensy's recovery program, never touched
 *
 * Nothing here can change the running firmware. Erase and write turn the
 * interrupts off while the flash chip works: a stall per 64 KB erased,
 * so set busy in ota_rx_t whenever the car is armed or moving.
 */
#pragma once

#include "ota.h"

#ifdef __cplusplus
extern "C" {
#endif

#define OTA_STAGING_ADDR    0x60400000u
#define OTA_STAGING_BYTES   0x3C0000u

/* For ota_init(). Call it from a task: erasing waits between blocks. */
extern const ota_flash_t ota_flash;

#ifdef __cplusplus
}
#endif
