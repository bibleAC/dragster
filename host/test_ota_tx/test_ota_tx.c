/* Tests for lib/ota/ota_tx. The last ones run it against the real receiver
 * (ota.c) and framing (packet.c) over a bad link. Run with:  just test-ota-tx */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "ota_tx.h"

static int failed;

#define CHECK(cond) do { \
    if (!(cond)) { printf("  line %d: %s\n", __LINE__, #cond); failed++; } \
} while (0)

#define CAPACITY 65536u

static uint8_t  image[CAPACITY];
static ota_tx_t tx;
static packet_t out;

static void begin(uint32_t size)
{
    srand(1);
    for (size_t i = 0; i < sizeof image; i++) image[i] = (uint8_t) rand();
    memset(&tx, 0xEE, sizeof tx);       /* ota_tx_init must set every field */
    ota_tx_init(&tx, image, size);
}

static uint32_t get32(const uint8_t *p)
{
    return p[0] | (uint32_t) p[1] << 8 | (uint32_t) p[2] << 16 | (uint32_t) p[3] << 24;
}

static bool poll(uint32_t now)
{
    memset(&out, 0xEE, sizeof out);
    return ota_tx_poll(&tx, now, &out);
}

static void ack(uint8_t type, uint16_t seq)
{
    const packet_t p = { .type = OTA_ACK, .seq = seq, .len = 1, .data = { type } };
    ota_tx_reply(&tx, &p);
}

static void nak(uint8_t type, uint16_t seq, uint8_t err)
{
    const packet_t p = { .type = OTA_NAK, .seq = seq, .len = 2, .data = { type, err } };
    ota_tx_reply(&tx, &p);
}

/* ---------- the sender alone ---------- */

static void test_sequence(void)
{
    static const uint32_t sizes[] = { 1, OTA_CHUNK - 1, OTA_CHUNK, OTA_CHUNK + 1, 1000, CAPACITY };
    for (size_t s = 0; s < sizeof sizes / sizeof *sizes; s++) {
        const uint32_t size = sizes[s];
        begin(size);
        CHECK(tx.state == OTA_TX_START && tx.error == 0);
        CHECK(poll(0));
        CHECK(out.type == OTA_START && out.seq == 0 && out.len == 8);
        CHECK(get32(out.data) == size && get32(out.data + 4) == ota_crc32(0, image, size));
        CHECK(!poll(1));                                        /* waits for the reply */
        ack(OTA_START, 0);

        uint32_t addr = 0;
        for (uint16_t i = 0; addr < size; i++) {
            const uint32_t left = size - addr, n = left < OTA_CHUNK ? left : OTA_CHUNK;
            if (!poll(2)) { CHECK(!"no DATA packet"); return; }
            CHECK(out.type == OTA_DATA && out.seq == i && out.len == n);
            CHECK(memcmp(out.data, image + addr, n) == 0);
            CHECK(!poll(3));
            ack(OTA_DATA, i);
            addr += n;
        }
        CHECK(poll(4) && out.type == OTA_END && out.seq == 0 && out.len == 0);
        CHECK(tx.state == OTA_TX_END);
        ack(OTA_END, 0);
        CHECK(tx.state == OTA_TX_DONE && tx.error == 0);
        CHECK(!poll(100000));
    }
}

static void test_size(void)
{
    begin(0);
    CHECK(tx.state == OTA_TX_FAILED && tx.error == OTA_ERR_SIZE && !poll(0));
}

static void test_retry(void)
{
    const uint32_t t = 0xFFFFFF00u;                             /* the clock wraps during the wait */
    begin(1000);
    CHECK(poll(t));
    const packet_t first = out;
    CHECK(!poll(t + OTA_TX_RETRY_MS - 1));
    CHECK(poll(t + OTA_TX_RETRY_MS));
    CHECK(out.type == first.type && out.seq == first.seq && out.len == first.len);
    CHECK(memcmp(out.data, first.data, 8) == 0);
    CHECK(!poll(t + OTA_TX_RETRY_MS + 1));
    ack(OTA_START, 0);
    CHECK(poll(t + OTA_TX_RETRY_MS + 2) && out.type == OTA_DATA);   /* at once after an ACK */
}

/* Sends the current packet until the sender gives up; returns how many times. */
static unsigned give_up(uint32_t now)
{
    unsigned n = 0;
    for (uint32_t i = 0; i < 200 && tx.state != OTA_TX_FAILED; i++)
        n += poll(now + i * OTA_TX_RETRY_MS);
    return n;
}

static void test_timeout(void)
{
    begin(1000);
    CHECK(give_up(0) == OTA_TX_START_TRIES);
    CHECK(tx.state == OTA_TX_FAILED && tx.error == OTA_ERR_TIMEOUT);

    begin(1000);
    for (uint32_t i = 0; i < 20; i++) CHECK(poll(i * OTA_TX_RETRY_MS));     /* a slow erase */
    ack(OTA_START, 0);
    CHECK(give_up(20 * OTA_TX_RETRY_MS) == OTA_TX_TRIES);       /* START's tries don't count here */
    CHECK(tx.state == OTA_TX_FAILED && tx.error == OTA_ERR_TIMEOUT);
}

static void test_other_replies(void)
{
    begin(1000);
    ack(OTA_START, 0);                                          /* nothing sent yet */
    CHECK(tx.state == OTA_TX_START);
    CHECK(poll(0));
    ack(OTA_DATA, 0);
    ack(OTA_START, 1);
    const packet_t empty = { .type = OTA_ACK };
    ota_tx_reply(&tx, &empty);
    const packet_t telemetry = { .type = 0x01, .len = 1, .data = { OTA_START } };
    ota_tx_reply(&tx, &telemetry);
    CHECK(tx.state == OTA_TX_START && !poll(1));

    ack(OTA_START, 0);
    CHECK(poll(2) && out.seq == 0);
    ack(OTA_START, 0);                                          /* late: START was sent twice */
    nak(OTA_START, 0, OTA_ERR_BUSY);
    CHECK(tx.state == OTA_TX_DATA && !poll(3));
    ack(OTA_DATA, 0);
    CHECK(poll(4) && out.seq == 1);
    ack(OTA_DATA, 0);                                           /* late again: must not skip chunk 1 */
    CHECK(!poll(5));
    CHECK(poll(4 + OTA_TX_RETRY_MS) && out.type == OTA_DATA && out.seq == 1);
}

static void test_nak(void)
{
    begin(1000);
    CHECK(poll(0));
    nak(OTA_START, 0, OTA_ERR_BUSY);
    CHECK(tx.state == OTA_TX_FAILED && tx.error == OTA_ERR_BUSY && !poll(100000));

    begin(100);
    poll(0); ack(OTA_START, 0);
    poll(0); ack(OTA_DATA, 0);
    CHECK(poll(0) && out.type == OTA_END);
    nak(OTA_END, 0, OTA_ERR_CRC);
    CHECK(tx.state == OTA_TX_FAILED && tx.error == OTA_ERR_CRC);
}

/* ---------- the sender and the receiver over a bad link ---------- */

#define LINK_MS     15u                 /* delay in each direction */
#define QUIET_MS    50u                 /* no bytes for this long: restart the parser */
#define QUEUE       128

static uint32_t now;

static struct {
    uint8_t  mem[CAPACITY];
    int      erases, misuse;
    uint32_t erase_ms, busy_until;      /* the receiver does nothing else while erasing */
} fl;

static bool fake_erase(void *ctx, uint32_t size)
{
    (void) ctx;
    fl.erases++;
    fl.busy_until = now + fl.erase_ms;
    memset(fl.mem, 0xFF, size);
    return true;
}

static bool fake_write(void *ctx, uint32_t addr, const uint8_t *data, uint32_t n)
{
    (void) ctx;
    for (uint32_t i = 0; i < n; i++) {
        if (fl.mem[addr + i] != 0xFF) fl.misuse++;
        fl.mem[addr + i] = data[i];
    }
    return true;
}

static bool fake_read(void *ctx, uint32_t addr, uint8_t *data, uint32_t n)
{
    (void) ctx;
    memcpy(data, fl.mem + addr, n);
    return true;
}

static const ota_flash_t flash = {
    .capacity = CAPACITY, .erase = fake_erase, .write = fake_write, .read = fake_read,
};

/* One direction of the link: encoded packets, each arriving at a given time. */
typedef struct {
    struct { uint8_t b[PACKET_MAX_BYTES]; size_t n; uint32_t at; } q[QUEUE];
    unsigned head, tail;
    packet_parser_t ps;
    uint32_t last;                      /* when bytes last arrived */
} dir_t;

static dir_t down, up;                  /* to the receiver, and back */
static int   damage;                    /* percent of packets hurt, in each direction */

static void link_send(dir_t *d, const packet_t *p, uint32_t at)
{
    uint8_t b[PACKET_MAX_BYTES];
    size_t  n = packet_encode(b, p);
    if (rand() % 100 < damage) {
        const size_t i = (size_t) rand() % n;
        switch (rand() % 3) {
        case 0: return;                                         /* all of it lost */
        case 1: memmove(b + i, b + i + 1, n - i - 1); n--; break;   /* one byte lost */
        case 2: b[i] ^= (uint8_t) (1u << (rand() % 8)); break;  /* one bit flipped */
        }
    }
    if (d->tail - d->head == QUEUE) return;
    memcpy(d->q[d->tail % QUEUE].b, b, n);
    d->q[d->tail % QUEUE].n  = n;
    d->q[d->tail % QUEUE].at = at;
    d->tail++;
}

/* Takes the next transmission that has arrived; true if it completed a packet. */
static bool link_receive(dir_t *d)
{
    if (d->head == d->tail || d->q[d->head % QUEUE].at > now) return false;
    if (now - d->last > QUIET_MS) packet_parser_init(&d->ps);
    d->last = now;
    bool good = false;
    const unsigned k = d->head++ % QUEUE;
    for (size_t i = 0; i < d->q[k].n; i++) good |= packet_parse(&d->ps, d->q[k].b[i]);
    return good;
}

static void run_link(uint32_t size, int damage_pct, uint32_t erase_ms, unsigned seed)
{
    ota_rx_t rx;
    packet_t reply;
    begin(size);
    srand(seed);
    memset(&fl, 0, sizeof fl);
    memset(&down, 0, sizeof down);
    memset(&up, 0, sizeof up);
    packet_parser_init(&down.ps);
    packet_parser_init(&up.ps);
    ota_init(&rx, &flash);
    damage      = damage_pct;
    fl.erase_ms = erase_ms;

    for (now = 0; now < 600000 && tx.state != OTA_TX_DONE && tx.state != OTA_TX_FAILED; now++) {
        if (poll(now)) link_send(&down, &out, now + LINK_MS);
        if (now >= fl.busy_until && link_receive(&down) && ota_handle(&rx, &down.ps.pkt, &reply))
            link_send(&up, &reply, (fl.busy_until > now ? fl.busy_until : now) + LINK_MS);
        if (link_receive(&up)) ota_tx_reply(&tx, &up.ps.pkt);
    }

    const bool ok = tx.state == OTA_TX_DONE && rx.state == OTA_READY && fl.erases == 1 &&
                    fl.misuse == 0 && memcmp(fl.mem, image, size) == 0;
    if (!ok) {
        printf("  size %u, damage %d%%, seed %u: sender state %d, error %d, chunk %d, "
               "%d erases, %d bad writes\n", (unsigned) size, damage_pct, seed,
               tx.state, tx.error, tx.next, fl.erases, fl.misuse);
        failed++;
    }
}

static void test_link_clean(void)
{
    run_link(1, 0, 0, 1);
    run_link(CAPACITY, 0, 0, 1);
}

static void test_link_slow_erase(void)
{
    run_link(5000, 0, 4000, 1);
    run_link(5000, 0, 20000, 1);
}

static void test_link_bad(void)
{
    for (unsigned seed = 1; seed <= 20; seed++) run_link(20000, 10, 2000, seed);
}

int main(void)
{
    static const struct { const char *name; void (*run)(void); } tests[] = {
        { "sequence",      test_sequence },
        { "size",          test_size },
        { "retry",         test_retry },
        { "timeout",       test_timeout },
        { "other replies", test_other_replies },
        { "nak",           test_nak },
        { "clean link",    test_link_clean },
        { "slow erase",    test_link_slow_erase },
        { "bad link",      test_link_bad },
    };
    int bad = 0;
    for (size_t i = 0; i < sizeof tests / sizeof *tests; i++) {
        failed = 0;
        tests[i].run();
        printf("%-13s  %s\n", tests[i].name, failed ? "FAIL" : "ok");
        bad += failed != 0;
    }
    return bad != 0;
}
