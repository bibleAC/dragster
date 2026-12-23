/*
 * frame_grab: asks the Teensy for one camera frame and saves it as a BMP.
 *
 * Usage: frame_grab [port] [output.bmp]
 *        defaults: /dev/ttyACM0, frame.bmp
 */
#include <stddefer.h>
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>

#include "serial.h"

#define TIMEOUT_MS 2000

int main(int argc, char **argv) {
    const char *port = argc > 1 ? argv[1] : "/dev/ttyACM0";
    const char *out  = argc > 2 ? argv[2] : "frame.bmp";

    int fd = serial_open(port, false);
    if (fd == -1) return EXIT_FAILURE;
    defer close(fd);

    frame_t frame = {0};
    defer frame_free(&frame);

    const char *err;
    if (!serial_get_frame(fd, &frame, TIMEOUT_MS, true, &err)) {
        fprintf(stderr, "%s\n", err);
        return EXIT_FAILURE;
    }

    if (!save_bmp(out, frame.pixels, frame.w, frame.h)) return EXIT_FAILURE;

    printf("saved %s (%ux%u)\n", out, frame.w, frame.h);
    return EXIT_SUCCESS;
}
