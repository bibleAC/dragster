#define _DEFAULT_SOURCE     /* cfmakeraw() is not strict ISO/POSIX */

#include "serial.h"

#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <termios.h>
#include <unistd.h>

#include "bmp.h"

#define MAGIC       "FRM1"
#define MAGIC_LEN   4
#define HEADER_LEN  8                   /* width, height, length */
#define MAX_SKIP    (1u << 20)          /* give up after 1 MiB without "FRM1" */

int serial_open(const char *path, bool quiet) {
    int fd = open(path, O_RDWR | O_NOCTTY);
    if (fd == -1) {
        if (!quiet) perror(path);
        return -1;
    }

    struct termios tio;
    if (tcgetattr(fd, &tio) == -1) {
        if (!quiet) perror("tcgetattr");
        close(fd);
        return -1;
    }

    cfmakeraw(&tio);

    if (tcsetattr(fd, TCSANOW, &tio) == -1) {
        if (!quiet) perror("tcsetattr");
        close(fd);
        return -1;
    }

    if (tcflush(fd, TCIOFLUSH) == -1) {
        if (!quiet) perror("tcflush");
        close(fd);
        return -1;
    }

    return fd;
}

bool serial_read_all(int fd, uint8_t *buf, size_t n, int timeout_ms) {
    size_t got = 0;
    while (got < n) {
        struct pollfd pfd = { .fd = fd, .events = POLLIN };
        int pr = poll(&pfd, 1, timeout_ms);
        if (pr == 0) return false;                      /* timeout */
        if (pr == -1) {
            if (errno == EINTR) continue;
            return false;
        }

        ssize_t r = read(fd, buf + got, n - got);
        if (r > 0) {
            got += (size_t) r;
        } else if (r == 0) {
            return false;                               /* port closed */
        } else {
            if (errno == EINTR) continue;
            return false;
        }
    }
    return true;
}

/* Skips bytes until magic (4 chars) has been read. With echo, skipped bytes are printed. */
static bool find_magic(int fd, const char *magic, int timeout_ms, bool echo) {
    uint8_t window[MAGIC_LEN] = {0};
    size_t  seen = 0;
    int     last = '\n';

    for (size_t skipped = 0; skipped < MAX_SKIP; skipped++) {
        uint8_t c;
        if (!serial_read_all(fd, &c, 1, timeout_ms)) return false;

        if (seen >= MAGIC_LEN && echo) {
            putchar(window[0]);
            last = window[0];
        }

        memmove(window, window + 1, MAGIC_LEN - 1);
        window[MAGIC_LEN - 1] = c;
        if (seen < MAGIC_LEN) seen++;

        if (seen == MAGIC_LEN && memcmp(window, magic, MAGIC_LEN) == 0) {
            if (echo) {
                if (last != '\n') putchar('\n');
                fflush(stdout);
            }
            return true;
        }
    }
    return false;
}

static uint16_t get_u16(const uint8_t *p) {
    return (uint16_t) (p[0] | (p[1] << 8));
}

static uint32_t get_u32(const uint8_t *p) {
    return (uint32_t) p[0] | ((uint32_t) p[1] << 8) | ((uint32_t) p[2] << 16) | ((uint32_t) p[3] << 24);
}

bool serial_get_frame(int fd, frame_t *f, int timeout_ms, bool echo, const char **err) {
    const char *dummy;
    if (err == NULL) err = &dummy;

    if (write(fd, "c", 1) != 1) {
        *err = "write failed (Teensy disconnected?)";
        return false;
    }

    if (!find_magic(fd, MAGIC, timeout_ms, echo)) {
        *err = "no frame received (no \"FRM1\" from the Teensy)";
        return false;
    }

    uint8_t hdr[HEADER_LEN];
    if (!serial_read_all(fd, hdr, sizeof hdr, timeout_ms)) {
        *err = "frame header incomplete";
        return false;
    }
    const uint16_t w   = get_u16(hdr + 0);
    const uint16_t h   = get_u16(hdr + 2);
    const uint32_t len = get_u32(hdr + 4);

    if (w == 0 || h == 0 || w > FRAME_MAX_DIM || h > FRAME_MAX_DIM || len != (uint32_t) w * h) {
        *err = "bad frame header";
        return false;
    }

    if (f->cap < len) {
        uint8_t *p = realloc(f->pixels, len);
        if (p == NULL) {
            *err = "out of memory";
            return false;
        }
        f->pixels = p;
        f->cap = len;
    }

    if (!serial_read_all(fd, f->pixels, len, timeout_ms)) {
        *err = "frame data incomplete";
        return false;
    }

    f->w = w;
    f->h = h;
    return true;
}

bool serial_reg(int fd, bool write_it, uint8_t reg, uint8_t val_in, uint8_t *val, int timeout_ms,
                const char **err) {
    const char *dummy;
    if (err == NULL) err = &dummy;
    const uint8_t cmd[3] = { write_it ? 'w' : 'r', reg, val_in };
    const size_t n = write_it ? 3 : 2;
    if (write(fd, cmd, n) != (ssize_t) n) {
        *err = "write failed (Teensy disconnected?)";
        return false;
    }
    if (!find_magic(fd, "REG1", timeout_ms, false)) {
        *err = "no answer (firmware without camera control?)";
        return false;
    }
    uint8_t rep[3];
    if (!serial_read_all(fd, rep, sizeof rep, timeout_ms)) {
        *err = "register answer incomplete";
        return false;
    }
    if (rep[0] != reg) {
        *err = "answer for another register";
        return false;
    }
    *val = rep[1];
    if (!rep[2]) {
        *err = write_it ? "register refused or bus error" : "bus error";
        return false;
    }
    return true;
}

void frame_free(frame_t *f) {
    free(f->pixels);
    *f = (frame_t){0};
}

bool save_bmp(const char *path, const uint8_t *pixels, int w, int h) {
    uint8_t header[BMP_GRAY8_HEADER_SIZE];
    if (bmp_gray8_header(header, w, h) == 0) {
        fprintf(stderr, "bad BMP size %dx%d\n", w, h);
        return false;
    }

    FILE *f = fopen(path, "wb");
    if (f == NULL) {
        perror(path);
        return false;
    }

    bool ok = fwrite(header, 1, sizeof header, f) == sizeof header;

    const size_t stride = bmp_gray8_stride((uint32_t) w);
    static const uint8_t pad[3] = {0};
    for (int y = 0; ok && y < h; y++) {
        ok = fwrite(pixels + (size_t) y * w, 1, (size_t) w, f) == (size_t) w;
        if (ok && stride > (size_t) w)
            ok = fwrite(pad, 1, stride - (size_t) w, f) == stride - (size_t) w;
    }

    if (fclose(f) != 0) ok = false;
    if (!ok) {
        perror(path);
        return false;
    }
    return true;
}
