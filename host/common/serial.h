/*
 * Talking to the Teensy camera over USB serial.
 *
 * Protocol:
 *   PC -> Teensy:  'c'
 *   Teensy -> PC:  "FRM1" | width u16 LE | height u16 LE | length u32 LE | pixels
 *
 *   Camera registers (OV7725), one at a time:
 *   PC -> Teensy:  'r' reg            read
 *                  'w' reg val        write (only registers on the Teensy's list)
 *   Teensy -> PC:  "REG1" | reg | val | ok
 *                  val is the register as read back after the write; ok is 1,
 *                  or 0 if the bus failed or the register may not be written.
 *
 * Anything before "FRM1" / "REG1" is the Teensy's text output.
 */
#pragma once
#include <stddef.h>
#include <stdint.h>

#define FRAME_MAX_DIM   4096

typedef struct {
    uint16_t w, h;
    uint8_t *pixels;        /* w * h bytes of Y, row by row, top to bottom */
    size_t   cap;           /* allocated size of pixels */
} frame_t;

/* Opens a serial port in raw mode with empty buffers. -1 on error.
 * With quiet set, errors are not printed (for retry loops). */
int  serial_open(const char *path, bool quiet);

/* Reads exactly n bytes. False on timeout (per wait), closed port or error. */
bool serial_read_all(int fd, uint8_t *buf, size_t n, int timeout_ms);

/* Sends 'c' and reads one frame into f, growing f->pixels if needed.
 * Text received before the frame is printed to stdout when echo is set.
 * On failure, a short reason is put in err (if not NULL). */
bool serial_get_frame(int fd, frame_t *f, int timeout_ms, bool echo, const char **err);

void frame_free(frame_t *f);

/* Reads (write false) or writes a camera register; *val is what the camera
 * holds afterwards. False with a reason in err on timeout (firmware without
 * camera control), a closed port, or when the Teensy says no. */
bool serial_reg(int fd, bool write, uint8_t reg, uint8_t val_in, uint8_t *val, int timeout_ms,
                const char **err);

/* Writes an 8-bit grayscale BMP. Prints the reason on failure. */
bool save_bmp(const char *path, const uint8_t *pixels, int w, int h);
