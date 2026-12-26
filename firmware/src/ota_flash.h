#pragma once

#include "ota.h"

#define OTA_STAGING_ADDR 0x60400000u
#define OTA_STAGING_BYTES 0x3C0000u

/* For ota_init(). Call it from a task: erasing waits between blocks. */
extern const ota_flash_t ota_flash;
