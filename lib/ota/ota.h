/*
 * ota: the receiving side of a firmware update. Shared by the firmware and the
 * PC tests: no allocation, no I/O, and the flash is reached through ota_flash_t.
 *
 * The sender waits for the reply to each packet before sending the next one,
 * and sends it again if no reply comes. So any packet may arrive twice.
 *
 *   sender                                  receiver
 *   OTA_START  size u32, crc32 u32          erases, then ACK
 *   OTA_DATA   seq = chunk number, bytes    writes at seq * OTA_CHUNK, then ACK
 *   OTA_END                                 checks the CRC of the whole image, then ACK
 *   OTA_ABORT                               forgets the update, then ACK
 *
 * Replies carry the seq of the packet they answer:
 *   OTA_ACK    data[0] = type of that packet
 *   OTA_NAK    data[0] = type of that packet, data[1] = OTA_ERR_*
 *
 * Numbers are little-endian. Damaged packets never get here (packet_parse drops
 * them), so they get no reply and the sender sends them again.
 */
#ifndef OTA_H
#define OTA_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "packet.h"

#ifdef __cplusplus
extern "C" {
#endif

#define OTA_CHUNK   PACKET_MAX_DATA     /* every chunk is this long, except the last */

/* packet types */
enum {
    OTA_START = 0x10,
    OTA_DATA  = 0x11,
    OTA_END   = 0x12,
    OTA_ABORT = 0x13,
    OTA_ACK   = 0x20,
    OTA_NAK   = 0x21,
};

/* why a packet was refused */
enum {
    OTA_ERR_STATE = 1,                  /* no update in progress */
    OTA_ERR_BUSY,                       /* START while rx->busy is set */
    OTA_ERR_LEN,                        /* wrong number of data bytes for this packet */
    OTA_ERR_SIZE,                       /* START: image empty or too big. END: chunks missing */
    OTA_ERR_SEQ,                        /* a chunk was skipped */
    OTA_ERR_FLASH,                      /* erase, write or read failed */
    OTA_ERR_CRC,                        /* END: the image doesn't match its CRC */
};

/* Where the new image is kept. addr counts from the start of that area. The
 * functions return false on failure. */
typedef struct {
    uint32_t capacity;                  /* bytes available */
    void    *ctx;                       /* passed to the functions */
    bool   (*erase)(void *ctx, uint32_t size);          /* the first size bytes, at least */
    bool   (*write)(void *ctx, uint32_t addr, const uint8_t *data, uint32_t n);
    bool   (*read)(void *ctx, uint32_t addr, uint8_t *data, uint32_t n);
} ota_flash_t;

enum {
    OTA_IDLE,
    OTA_RECEIVING,
    OTA_READY,                          /* image complete and checked: it can be swapped in */
};

typedef struct {
    const ota_flash_t *flash;
    bool     busy;                      /* set by the caller while the car must not be updated */
    uint8_t  state;                     /* OTA_IDLE, OTA_RECEIVING, OTA_READY */
    uint16_t next;                      /* chunk number expected next */
    uint32_t size, crc;                 /* from START */
    uint32_t received;                  /* bytes written so far */
} ota_rx_t;

/* CRC-32 as in zlib. Start with crc = 0; to go on with more data, pass the
 * previous result. */
uint32_t ota_crc32(uint32_t crc, const uint8_t *data, size_t n);

void ota_init(ota_rx_t *rx, const ota_flash_t *flash);

/* Handles one received packet. Returns true if reply must be sent, false if the
 * packet is not an OTA one.
 *
 * START  busy, wrong length or bad size: NAK, and nothing else changes.
 *        Same size and crc as the update in progress, with no chunk received
 *        yet: ACK without erasing again (our ACK got lost; erasing is slow).
 *        Otherwise it starts over, also from OTA_READY.
 * DATA   the expected chunk: write, ACK.
 *        An earlier one: ACK, don't write (our ACK got lost).
 *        A later one: NAK, OTA_ERR_SEQ.
 * END    chunks missing: NAK, the update goes on.
 *        CRC wrong: NAK, back to OTA_IDLE.
 *        CRC right: ACK, OTA_READY. END again when ready: ACK.
 * ABORT  ACK, OTA_IDLE.
 * A flash failure: NAK, back to OTA_IDLE. */
bool ota_handle(ota_rx_t *rx, const packet_t *in, packet_t *reply);

#ifdef __cplusplus
}
#endif
#endif
