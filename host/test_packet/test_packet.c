/* Tests for lib/packet. Run with:  just test-packet */
#include <stdio.h>
#include <string.h>

#include "packet.h"

static int failed;

#define CHECK(cond) do { \
    if (!(cond)) { printf("  line %d: %s\n", __LINE__, #cond); failed++; } \
} while (0)

static packet_parser_t ps;
static packet_t        got;             /* last good packet */

static void reset(void)
{
    memset(&ps, 0, sizeof ps);
    packet_parser_init(&ps);
    memset(&got, 0, sizeof got);
}

/* Feeds n bytes, returns how many good packets came out. */
static int feed(const uint8_t *b, size_t n)
{
    int count = 0;
    for (size_t i = 0; i < n; i++) {
        if (packet_parse(&ps, b[i])) {
            got = ps.pkt;
            count++;
        }
    }
    return count;
}

static packet_t make(uint8_t type, uint16_t seq, uint8_t len)
{
    packet_t p = { .type = type, .seq = seq, .len = len };
    for (unsigned i = 0; i < len && i < PACKET_MAX_DATA; i++) p.data[i] = (uint8_t) (i * 7u + seq);
    return p;
}

static bool same(const packet_t *a, const packet_t *b)
{
    return a->type == b->type && a->seq == b->seq && a->len == b->len &&
           memcmp(a->data, b->data, a->len) == 0;
}

static void test_crc(void)
{
    CHECK(packet_crc16((const uint8_t *) "123456789", 9) == 0x29B1);    /* standard check value */
    CHECK(packet_crc16(NULL, 0) == 0xFFFF);
}

static void test_encode(void)
{
    static const uint8_t want[] = { 0xA5, 0x5A, 0x01, 0x34, 0x12, 0x02, 0xAA, 0xBB, 0xF2, 0xB2 };
    const packet_t p = { .type = 1, .seq = 0x1234, .len = 2, .data = { 0xAA, 0xBB } };
    uint8_t out[PACKET_MAX_BYTES + 1];
    memset(out, 0xEE, sizeof out);
    CHECK(packet_encode(out, &p) == sizeof want);
    CHECK(memcmp(out, want, sizeof want) == 0);
    CHECK(out[sizeof want] == 0xEE);                    /* nothing written past the end */

    const packet_t big = { .len = PACKET_MAX_DATA + 1 };
    CHECK(packet_encode(out, &big) == 0);
}

static void test_round_trip(void)
{
    uint8_t out[PACKET_MAX_BYTES];
    reset();
    for (unsigned len = 0; len <= PACKET_MAX_DATA; len++) {
        const packet_t p = make((uint8_t) len, (uint16_t) (len * 300u), (uint8_t) len);
        const size_t   n = packet_encode(out, &p);
        CHECK(n == len + PACKET_OVERHEAD);
        CHECK(feed(out, n) == 1);
        CHECK(same(&got, &p));
    }
    CHECK(ps.bad == 0);
}

static void test_noise(void)
{
    static const uint8_t noise[] = { 0x00, 0x5A, 0xFF, 0xA5, 0x00, 0xA5 };  /* ends in a false A5 */
    const packet_t p = make(3, 77, 20);
    uint8_t out[PACKET_MAX_BYTES];
    const size_t n = packet_encode(out, &p);
    reset();
    CHECK(feed(noise, sizeof noise) == 0);
    CHECK(feed(out, n) == 1);                           /* so the parser sees A5 A5 5A */
    CHECK(same(&got, &p));
}

/* Any single flipped bit must be caught, and the next packet must get through. */
static void test_corruption(void)
{
    const packet_t p = make(2, 500, 30);
    uint8_t out[PACKET_MAX_BYTES];
    const size_t n = packet_encode(out, &p);
    int accepted = 0, lost = 0;
    for (size_t i = 0; i < n * 8u; i++) {
        reset();
        out[i / 8u] ^= (uint8_t) (1u << (i % 8u));
        accepted += feed(out, n);
        out[i / 8u] ^= (uint8_t) (1u << (i % 8u));
        packet_parser_init(&ps);                        /* the line went quiet */
        if (feed(out, n) != 1 || !same(&got, &p)) lost++;
    }
    CHECK(accepted == 0);
    CHECK(lost == 0);
}

static void test_bad_count(void)
{
    const packet_t p = make(2, 9, 10);
    uint8_t out[PACKET_MAX_BYTES];
    const size_t n = packet_encode(out, &p);
    reset();
    out[8] ^= 1;
    CHECK(feed(out, n) == 0);
    CHECK(ps.bad == 1);
    out[8] ^= 1;
    CHECK(feed(out, n) == 1);                           /* no reset needed after a wrong CRC */

    static const uint8_t too_long[] = { 0xA5, 0x5A, 1, 0, 0, PACKET_MAX_DATA + 1 };
    CHECK(feed(too_long, sizeof too_long) == 0);
    CHECK(ps.bad == 2);
    CHECK(feed(out, n) == 1);                           /* dropped at len, not 237 bytes later */

    packet_parser_init(&ps);
    CHECK(ps.bad == 2);
}

int main(void)
{
    static const struct { const char *name; void (*run)(void); } tests[] = {
        { "crc",        test_crc },
        { "encode",     test_encode },
        { "round trip", test_round_trip },
        { "noise",      test_noise },
        { "corruption", test_corruption },
        { "bad count",  test_bad_count },
    };
    int bad = 0;
    for (size_t i = 0; i < sizeof tests / sizeof *tests; i++) {
        failed = 0;
        tests[i].run();
        printf("%-10s  %s\n", tests[i].name, failed ? "FAIL" : "ok");
        bad += failed != 0;
    }
    return bad != 0;
}
