/* Tests for lib/ota. Run with:  just test-ota */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "ota.h"

static int failed;

#define CHECK(cond) do { \
    if (!(cond)) { printf("  line %d: %s\n", __LINE__, #cond); failed++; } \
} while (0)

/* ---------- fake flash ---------- */

#define CAPACITY 65536u

static struct {
    uint8_t mem[CAPACITY];
    int     erases, writes;
    int     misuse;                     /* write to a place not erased, or out of range */
    bool    fail_erase, fail_write, fail_read;
} fl;

static bool fake_erase(void *ctx, uint32_t size)
{
    (void) ctx;
    fl.erases++;
    if (fl.fail_erase) return false;
    if (size > CAPACITY) { fl.misuse++; return false; }
    memset(fl.mem, 0xFF, size);
    return true;
}

static bool fake_write(void *ctx, uint32_t addr, const uint8_t *data, uint32_t n)
{
    (void) ctx;
    fl.writes++;
    if (fl.fail_write) return false;
    if (addr > CAPACITY || n > CAPACITY - addr) { fl.misuse++; return false; }
    for (uint32_t i = 0; i < n; i++) {
        if (fl.mem[addr + i] != 0xFF) fl.misuse++;
        fl.mem[addr + i] &= data[i];
    }
    return true;
}

static bool fake_read(void *ctx, uint32_t addr, uint8_t *data, uint32_t n)
{
    (void) ctx;
    if (fl.fail_read) return false;
    if (addr > CAPACITY || n > CAPACITY - addr) { fl.misuse++; return false; }
    memcpy(data, fl.mem + addr, n);
    return true;
}

static const ota_flash_t flash = {
    .capacity = CAPACITY, .erase = fake_erase, .write = fake_write, .read = fake_read,
};

/* ---------- helpers ---------- */

static ota_rx_t rx;
static packet_t reply;
static uint8_t  image[CAPACITY];

static void reset(void)
{
    memset(&fl, 0, sizeof fl);          /* 0 = not erased */
    memset(&rx, 0xEE, sizeof rx);       /* ota_init must set every field */
    ota_init(&rx, &flash);
    srand(1);
    for (size_t i = 0; i < sizeof image; i++) image[i] = (uint8_t) rand();
}

static void put32(uint8_t *p, uint32_t v)
{
    for (int i = 0; i < 4; i++) p[i] = (uint8_t) (v >> (8 * i));
}

static bool send(const packet_t *p)
{
    memset(&reply, 0xEE, sizeof reply);
    return ota_handle(&rx, p, &reply);
}

static packet_t start_pkt(uint32_t size, uint32_t crc)
{
    packet_t p = { .type = OTA_START, .len = 8 };
    put32(p.data, size);
    put32(p.data + 4, crc);
    return p;
}

static packet_t data_pkt(uint32_t size, uint16_t seq)
{
    const uint32_t addr = seq * OTA_CHUNK, left = size - addr;
    packet_t p = { .type = OTA_DATA, .seq = seq };
    p.len = (uint8_t) (left < OTA_CHUNK ? left : OTA_CHUNK);
    memcpy(p.data, image + addr, p.len);
    return p;
}

static bool send_start(uint32_t size)
{
    const packet_t p = start_pkt(size, ota_crc32(0, image, size));
    return send(&p);
}

static bool send_data(uint32_t size, uint16_t seq)
{
    const packet_t p = data_pkt(size, seq);
    return send(&p);
}

static bool send_type(uint8_t type)
{
    const packet_t p = { .type = type };
    return send(&p);
}

static bool acked(uint8_t type, uint16_t seq)
{
    return reply.type == OTA_ACK && reply.seq == seq && reply.len == 1 && reply.data[0] == type;
}

static bool naked(uint8_t type, uint16_t seq, uint8_t err)
{
    return reply.type == OTA_NAK && reply.seq == seq && reply.len == 2 &&
           reply.data[0] == type && reply.data[1] == err;
}

static uint16_t chunks(uint32_t size)
{
    return (uint16_t) ((size + OTA_CHUNK - 1u) / OTA_CHUNK);
}

/* ---------- tests ---------- */

static void test_crc32(void)
{
    const uint8_t *s = (const uint8_t *) "123456789";
    CHECK(ota_crc32(0, s, 9) == 0xCBF43926u);                   /* standard check value */
    CHECK(ota_crc32(ota_crc32(0, s, 4), s + 4, 5) == 0xCBF43926u);
    CHECK(ota_crc32(0, s, 0) == 0);
}

static void test_transfer(void)
{
    static const uint32_t sizes[] = { 1, OTA_CHUNK - 1, OTA_CHUNK, OTA_CHUNK + 1, 5000, CAPACITY };
    for (size_t s = 0; s < sizeof sizes / sizeof *sizes; s++) {
        const uint32_t size = sizes[s];
        reset();
        CHECK(rx.state == OTA_IDLE && !rx.busy);
        CHECK(send_start(size) && acked(OTA_START, 0));
        CHECK(rx.state == OTA_RECEIVING && fl.erases == 1);
        for (uint16_t i = 0; i < chunks(size); i++) CHECK(send_data(size, i) && acked(OTA_DATA, i));
        CHECK(rx.state == OTA_RECEIVING);                       /* not ready before END */
        CHECK(send_type(OTA_END) && acked(OTA_END, 0));
        CHECK(rx.state == OTA_READY);
        CHECK(memcmp(fl.mem, image, size) == 0);
        CHECK(fl.misuse == 0);
    }
}

/* Every packet arrives twice, as when each first ACK is lost. */
static void test_repeats(void)
{
    const uint32_t size = 1000;
    reset();
    for (int k = 0; k < 2; k++) CHECK(send_start(size) && acked(OTA_START, 0));
    CHECK(fl.erases == 1);
    for (uint16_t i = 0; i < chunks(size); i++)
        for (int k = 0; k < 2; k++) CHECK(send_data(size, i) && acked(OTA_DATA, i));
    CHECK(fl.writes == chunks(size));
    for (int k = 0; k < 2; k++) CHECK(send_type(OTA_END) && acked(OTA_END, 0));
    CHECK(rx.state == OTA_READY && fl.misuse == 0);
    CHECK(memcmp(fl.mem, image, size) == 0);
}

static void test_start(void)
{
    reset();
    CHECK(send_start(0) && naked(OTA_START, 0, OTA_ERR_SIZE));
    const packet_t big = start_pkt(CAPACITY + 1, 0);
    CHECK(send(&big) && naked(OTA_START, 0, OTA_ERR_SIZE));
    packet_t short_one = start_pkt(100, 0);
    short_one.len = 7;
    CHECK(send(&short_one) && naked(OTA_START, 0, OTA_ERR_LEN));
    rx.busy = true;
    CHECK(send_start(100) && naked(OTA_START, 0, OTA_ERR_BUSY));
    rx.busy = false;
    CHECK(rx.state == OTA_IDLE && fl.erases == 0);

    /* a refused START leaves the update in progress alone */
    CHECK(send_start(1000) && send_data(1000, 0));
    CHECK(send(&big) && naked(OTA_START, 0, OTA_ERR_SIZE));
    CHECK(send_data(1000, 1) && acked(OTA_DATA, 1));

    /* a good one starts over, even with the same image */
    CHECK(send_start(1000) && acked(OTA_START, 0));
    CHECK(fl.erases == 2);
    CHECK(send_data(1000, 1) && naked(OTA_DATA, 1, OTA_ERR_SEQ));
    CHECK(send_data(1000, 0) && acked(OTA_DATA, 0));

    /* another image before any chunk: not a repeat */
    CHECK(send_start(500) && send_start(600) && acked(OTA_START, 0));
    CHECK(fl.erases == 4);
    CHECK(fl.misuse == 0);
}

static void test_order(void)
{
    const uint32_t size = 1000;
    reset();
    CHECK(send_data(size, 0) && naked(OTA_DATA, 0, OTA_ERR_STATE));
    CHECK(send_type(OTA_END) && naked(OTA_END, 0, OTA_ERR_STATE));

    CHECK(send_start(size) && send_data(size, 0));
    CHECK(send_data(size, 2) && naked(OTA_DATA, 2, OTA_ERR_SEQ));
    CHECK(send_type(OTA_END) && naked(OTA_END, 0, OTA_ERR_SIZE));
    CHECK(rx.state == OTA_RECEIVING);

    packet_t p = data_pkt(size, 1);
    p.len--;
    CHECK(send(&p) && naked(OTA_DATA, 1, OTA_ERR_LEN));
    CHECK(fl.writes == 1);

    for (uint16_t i = 1; i < chunks(size); i++) CHECK(send_data(size, i) && acked(OTA_DATA, i));
    const packet_t extra = { .type = OTA_DATA, .seq = chunks(size), .len = 1 };
    CHECK(send(&extra) && reply.type == OTA_NAK);               /* past the end of the image */
    CHECK(send_type(OTA_END) && acked(OTA_END, 0));
    CHECK(fl.misuse == 0);
}

static void test_bad_image(void)
{
    const uint32_t size = 1000;
    reset();
    CHECK(send_start(size));
    for (uint16_t i = 0; i < chunks(size); i++) send_data(size, i);
    fl.mem[size - 1] ^= 1;                                      /* went wrong in the flash itself */
    CHECK(send_type(OTA_END) && naked(OTA_END, 0, OTA_ERR_CRC));
    CHECK(rx.state == OTA_IDLE);
}

static void test_flash_errors(void)
{
    reset();
    fl.fail_erase = true;
    CHECK(send_start(500) && naked(OTA_START, 0, OTA_ERR_FLASH));
    CHECK(rx.state == OTA_IDLE);

    reset();
    CHECK(send_start(500));
    fl.fail_write = true;
    CHECK(send_data(500, 0) && naked(OTA_DATA, 0, OTA_ERR_FLASH));
    CHECK(rx.state == OTA_IDLE);

    reset();
    CHECK(send_start(100) && send_data(100, 0));
    fl.fail_read = true;
    CHECK(send_type(OTA_END) && naked(OTA_END, 0, OTA_ERR_FLASH));
    CHECK(rx.state == OTA_IDLE);
}

static void test_abort(void)
{
    reset();
    CHECK(send_start(500) && send_data(500, 0));
    CHECK(send_type(OTA_ABORT) && acked(OTA_ABORT, 0));
    CHECK(rx.state == OTA_IDLE);
    CHECK(send_data(500, 1) && naked(OTA_DATA, 1, OTA_ERR_STATE));

    /* packets that are not for us */
    CHECK(send_start(500));
    CHECK(!send_type(0x01) && !send_type(OTA_ACK) && !send_type(OTA_NAK));
    CHECK(rx.state == OTA_RECEIVING);
}

int main(void)
{
    static const struct { const char *name; void (*run)(void); } tests[] = {
        { "crc32",        test_crc32 },
        { "transfer",     test_transfer },
        { "repeats",      test_repeats },
        { "start",        test_start },
        { "order",        test_order },
        { "bad image",    test_bad_image },
        { "flash errors", test_flash_errors },
        { "abort",        test_abort },
    };
    int bad = 0;
    for (size_t i = 0; i < sizeof tests / sizeof *tests; i++) {
        failed = 0;
        tests[i].run();
        printf("%-12s  %s\n", tests[i].name, failed ? "FAIL" : "ok");
        bad += failed != 0;
    }
    return bad != 0;
}
