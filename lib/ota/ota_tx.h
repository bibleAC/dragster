/*
 * ota_tx: the sending side of a firmware update, used by the PC tools. The
 * packets and replies are described in ota.h.
 *
 * It does no I/O and has no clock. The caller runs a loop:
 *   - ota_tx_poll(): if it returns true, encode the packet and send it
 *   - for each good packet received: ota_tx_reply()
 * until state is OTA_TX_DONE or OTA_TX_FAILED.
 *
 * One packet is in flight at a time. With no reply it is sent again every
 * OTA_TX_RETRY_MS. START gets more tries because the receiver erases its flash
 * before replying, which takes seconds.
 */
#ifndef OTA_TX_H
#define OTA_TX_H

#include <stdbool.h>
#include <stdint.h>

#include "ota.h"

#ifdef __cplusplus
extern "C" {
#endif

#define OTA_TX_RETRY_MS     500u
#define OTA_TX_TRIES        10u         /* times a packet is sent before giving up */
#define OTA_TX_START_TRIES  60u         /* the same for START: 30 s */

#define OTA_ERR_TIMEOUT     100u        /* no reply; next to the OTA_ERR_* of ota.h */

enum {
    OTA_TX_START,                       /* sending OTA_START */
    OTA_TX_DATA,                        /* sending chunk number next */
    OTA_TX_END,                         /* sending OTA_END */
    OTA_TX_DONE,                        /* the receiver has the image and checked it */
    OTA_TX_FAILED,                      /* see error */
};

typedef struct {
    const uint8_t *image;               /* must stay valid until the end */
    uint32_t size, crc;
    uint8_t  state;                     /* OTA_TX_* */
    uint8_t  error;                     /* OTA_ERR_*, 0 if none */
    uint16_t next;                      /* chunk being sent (progress, for the caller) */
    bool     waiting;                   /* the current packet was sent, no reply yet */
    uint8_t  tries;                     /* times the current packet was sent */
    uint32_t sent_ms;                   /* when it was last sent */
} ota_tx_t;

/* An empty image, or one of more than 65535 chunks: OTA_TX_FAILED, OTA_ERR_SIZE. */
void ota_tx_init(ota_tx_t *tx, const uint8_t *image, uint32_t size);

/* Returns true if out must be sent now: a new packet, or the same one again
 * because no reply came. now_ms is any millisecond clock; it may wrap around.
 * When the last try got no reply either: OTA_TX_FAILED, OTA_ERR_TIMEOUT. */
bool ota_tx_poll(ota_tx_t *tx, uint32_t now_ms, packet_t *out);

/* Handles one received packet. Only an ACK or NAK for the packet in flight
 * counts (same type in data[0] and same seq). Anything else is ignored: other
 * packet types, and late replies to a packet that was sent twice.
 *   ACK: go on to the next packet.
 *   NAK: OTA_TX_FAILED, with the receiver's reason in error. */
void ota_tx_reply(ota_tx_t *tx, const packet_t *in);

#ifdef __cplusplus
}
#endif
#endif
