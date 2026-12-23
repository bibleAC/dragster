#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <stddefer.h>
#include "pgm.h"

#define W 320
#define H 240
#define PATH "out/test_io.pgm"

int main(){
    uint8_t* orig = malloc((size_t) W * H);
    if(orig == NULL) return EXIT_FAILURE;
    defer free(orig);

    for (int row = 0; row < H; row++){
        for (int col = 0; col < W; col++) {
            orig[row*W + col] = (uint8_t) (row + col);
        }
    }

    img_err_t e = pgm_write(PATH, orig, W, H);
    if(e != IMG_OK){
        fprintf(stderr, "write: %s\n", img_strerror(e));
        return EXIT_FAILURE;
    }

    uint8_t* loaded;
    int w, h;
    e = pgm_load(PATH, &loaded, &w, &h);
    if(e != IMG_OK){
        fprintf(stderr, "load: %s\n", img_strerror(e));
        return EXIT_FAILURE;
    }
    defer free(loaded);

    if(w != W || h != H){
        fprintf(stderr, "w: %d h:%d\n", w, h);
        return EXIT_FAILURE;
    }

    if(memcmp(orig, loaded, (size_t)W*H) != 0){
        fprintf(stderr, "images are not the same\n");
        return EXIT_FAILURE;
    }

    printf("OK: %dx%d round-trip identical\n", w, h);
    return EXIT_SUCCESS;
}
