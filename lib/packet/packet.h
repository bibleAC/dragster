/*
 * packet: the framing used on the radio link (PC <-> nRF52 <-> Teensy).
 * Shared by the firmware and the PC tools: no allocation, no I/O.
 *
 *   A5 5A | type | seq lo hi | len | data (len bytes) | crc lo hi
 *
 * The CRC covers type, seq, len and data. A full packet is 244 bytes, which
 * fits in one BLE packet when the MTU is 247.
 *
 * The link delivers a stream of bytes, not packets, so the receiver feeds the
 * parser one byte at a time. A damaged len can leave it waiting for bytes that
 * never come: if the line goes quiet in the middle of a packet, the caller
 * calls packet_parser_init() again.
 */
#ifndef PACKET_H
#define PACKET_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define PACKET_SYNC0        0xA5u
#define PACKET_SYNC1        0x5Au
#define PACKET_MAX_DATA     236u
#define PACKET_OVERHEAD     8u          /* sync 2, type 1, seq 2, len 1, crc 2 */
#define PACKET_MAX_BYTES    (PACKET_MAX_DATA + PACKET_OVERHEAD)

typedef struct {
    uint8_t  type;
    uint16_t seq;
    uint8_t  len;
    uint8_t  data[PACKET_MAX_DATA];
} packet_t;

typedef struct {
    uint8_t  state;                     /* which field the next byte belongs to */
    uint8_t  pos;                       /* data bytes received so far */
    uint16_t crc;                       /* received CRC */
    uint32_t bad;                       /* packets dropped: wrong CRC or len too big */
    packet_t pkt;
} packet_parser_t;

/* CRC-16/CCITT-FALSE: polynomial 0x1021, start value 0xFFFF, no reflection. */
uint16_t packet_crc16(const uint8_t *data, size_t n);

/* Writes p to out (at least PACKET_MAX_BYTES). Returns the bytes written, or
 * 0 if p->len is more than PACKET_MAX_DATA. */
size_t packet_encode(uint8_t *out, const packet_t *p);

/* Waits for a new packet. Leaves the bad counter alone, so zero the struct once at the start. */
void packet_parser_init(packet_parser_t *ps);

/* Takes one received byte. Returns true when it completes a good packet, which
 * is then in ps->pkt until the next call. */
bool packet_parse(packet_parser_t *ps, uint8_t byte);

#ifdef __cplusplus
}
#endif
#endif
