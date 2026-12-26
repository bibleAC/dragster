/*
 * fake_teensy: stands in for the Teensy and the radio, to try the update
 * program without them. It makes a serial port, answers with the real receiver
 * (lib/ota) and saves the image it gets.
 *
 * Usage: fake_teensy [damage %] [erase ms] [image.bin]
 *        defaults: 0, 2000, build/received.bin
 * The port is always /tmp/fake_teensy. Stop it with Ctrl-C.
 */
#define _XOPEN_SOURCE 700
#define _DEFAULT_SOURCE

#include <fcntl.h>
#include <poll.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <termios.h>
#include <time.h>
#include <unistd.h>

#include "ota.h"

#define PORT        "/tmp/fake_teensy"
#define CAPACITY    (4u << 20)
#define LINK_MS     30                  /* there and back */
#define QUIET_MS    50

static uint8_t mem[CAPACITY];
static int     damage, erase_ms = 2000;
static int     fd;

static void sleep_ms(int ms)
{
    const struct timespec t = { ms / 1000, ms % 1000 * 1000000L };
    nanosleep(&t, NULL);
}

static bool flash_erase(void *ctx, uint32_t size)
{
    (void) ctx;
    printf("START: erasing %u bytes\n", (unsigned) size);
    fflush(stdout);
    sleep_ms(erase_ms);
    memset(mem, 0xFF, size);
    return true;
}

static bool flash_write(void *ctx, uint32_t addr, const uint8_t *data, uint32_t n)
{
    (void) ctx;
    memcpy(mem + addr, data, n);
    return true;
}

static bool flash_read(void *ctx, uint32_t addr, uint8_t *data, uint32_t n)
{
    (void) ctx;
    memcpy(data, mem + addr, n);
    return true;
}

static bool hurt(void) { return rand() % 100 < damage; }

static bool save(const char *path, uint32_t size)
{
    FILE *f = fopen(path, "wb");
    if (f == NULL) { perror(path); return false; }
    const bool ok = fwrite(mem, 1, size, f) == size;
    return fclose(f) == 0 && ok;
}

int main(int argc, char **argv)
{
    if (argc > 1) damage   = atoi(argv[1]);
    if (argc > 2) erase_ms = atoi(argv[2]);
    const char *path = argc > 3 ? argv[3] : "build/received.bin";
    srand((unsigned) time(NULL));

    fd = posix_openpt(O_RDWR | O_NOCTTY);
    if (fd == -1 || grantpt(fd) == -1 || unlockpt(fd) == -1) { perror("pty"); return EXIT_FAILURE; }
    const char *name = ptsname(fd);
    const int keep = open(name, O_RDWR | O_NOCTTY);     /* so the port survives the program closing it */
    struct termios tio;
    if (keep == -1 || tcgetattr(keep, &tio) == -1) { perror(name); return EXIT_FAILURE; }
    cfmakeraw(&tio);
    tcsetattr(keep, TCSANOW, &tio);
    unlink(PORT);
    if (symlink(name, PORT) == -1) { perror(PORT); return EXIT_FAILURE; }
    printf("port %s, damage %d%%, erase %d ms\n", PORT, damage, erase_ms);
    fflush(stdout);

    const ota_flash_t flash = {
        .capacity = CAPACITY, .erase = flash_erase, .write = flash_write, .read = flash_read,
    };
    static packet_parser_t ps;
    ota_rx_t rx;
    packet_parser_init(&ps);
    ota_init(&rx, &flash);
    bool saved = false;

    for (;;) {
        struct pollfd pfd = { .fd = fd, .events = POLLIN };
        if (poll(&pfd, 1, QUIET_MS) == 0) { packet_parser_init(&ps); continue; }

        uint8_t buf[256];
        const ssize_t n = read(fd, buf, sizeof buf);
        if (n <= 0) continue;
        if (hurt()) buf[rand() % n] ^= 0x10;

        for (ssize_t i = 0; i < n; i++) {
            packet_t reply;
            if (!packet_parse(&ps, buf[i]) || !ota_handle(&rx, &ps.pkt, &reply)) continue;
            if (rx.state != OTA_READY) saved = false;
            if (reply.type == OTA_NAK) printf("NAK, error %d\n", reply.data[1]);
            if (rx.state == OTA_READY && !saved) {
                saved = save(path, rx.size);
                printf("END: %u bytes, crc32 %08X, saved in %s\n",
                       (unsigned) rx.size, (unsigned) rx.crc, path);
            }
            fflush(stdout);

            uint8_t out[PACKET_MAX_BYTES];
            const size_t len = packet_encode(out, &reply);
            if (hurt()) out[(size_t) rand() % len] ^= 0x10;
            sleep_ms(LINK_MS);
            if (write(fd, out, len) != (ssize_t) len) perror("write");
        }
    }
}
