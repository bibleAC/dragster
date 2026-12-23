#include <stdio.h>
#include <stdlib.h>
#include <stddefer.h>
#include <string.h>
#include <ctype.h>
#include <limits.h>
#include "pgm.h"

static img_err_t pnm_write(const char *path, const char *magic, const uint8_t *data, int w, int h, int channels){
    if(path == NULL || data == NULL || magic == NULL || w <= 0 || h <= 0 || channels <= 0)
        return IMG_ERR_ARG;

    FILE* fp = fopen(path, "wb");
    if(fp == NULL)
        return IMG_ERR_OPEN;
    defer fclose(fp);

    size_t n = (size_t) w * (size_t) h * (size_t) channels;
    if(fprintf(fp,  "%s\n%d %d\n255\n", magic, w, h) < 0)
        return IMG_ERR_IO;
    if(fwrite(data, 1, n, fp) != n)
        return IMG_ERR_IO;
    if(fflush(fp) != 0)
        return IMG_ERR_IO;
    return IMG_OK;
}

static bool read_header_int(FILE *fp, int *out){
    int c = (int) fgetc(fp);
    comment_loop: while(1){
        if(isspace(c)){
            c = (int) fgetc(fp);
            continue comment_loop;
        }
        if(c == '#'){
            while(c != '\n' && c != EOF)
                c = (int) fgetc(fp);
            continue comment_loop;
        }
        break;
    }

    if(!isdigit(c)) return false;
    int value = 0;
    while(isdigit(c)){
        int digit = c - '0';
        if(value > (INT_MAX - digit) / 10)
            return false;
        value = (value * 10) + digit;
        c = (int) fgetc(fp);
    }
    if(c != EOF) ungetc(c, fp);
    *out = value;
    return true;
}

img_err_t pgm_write(const char *path, const uint8_t *img, int w, int h){
    return pnm_write(path, "P5", img, w, h, 1);
}

img_err_t ppm_write(const char *path, const uint8_t *rgb, int w, int h){
    return pnm_write(path, "P6", rgb, w, h, 3);
}

img_err_t pgm_load (const char *path, uint8_t **img, int *w, int *h){
    if(path == NULL || img == NULL || w == NULL || h == NULL)
        return IMG_ERR_ARG;
    *img = NULL;
    FILE* fp = fopen(path, "rb");
    if(fp == NULL)
        return IMG_ERR_OPEN;
    defer fclose(fp);

    int c = fgetc(fp);
    if(c != 'P') return IMG_ERR_FORMAT;
    c = fgetc(fp);
    if(c != '5') return IMG_ERR_FORMAT;

    int width, height, maxval;
    if (!read_header_int(fp, &width) ||
        !read_header_int(fp, &height) ||
        !read_header_int(fp, &maxval)){
        return IMG_ERR_FORMAT;
    }

    if(!(width >= 1 && height >= 1 && maxval >= 1 && width <= 4096 && height <= 4096 && maxval <= 255))
        return IMG_ERR_FORMAT;

    int ws = fgetc(fp);
    if(!isspace(ws))
        return IMG_ERR_FORMAT;

    size_t n = (size_t) width * (size_t) height;
    uint8_t* buf = malloc(n);
    if(buf == NULL) return IMG_ERR_NOMEM;
    defer free(buf);

    if(fread(buf, 1, n, fp) != n){
        return IMG_ERR_IO;
    }
    *img = buf;
    *w = width;
    *h = height;
    buf = NULL;
    return IMG_OK;
}

const char *img_strerror(img_err_t e){
    switch (e) {
        case IMG_OK:
            return "Image Ok";
        case IMG_ERR_FORMAT:
            return "Image Format Error";
        case IMG_ERR_IO:
            return "Image IO Error";
        case IMG_ERR_ARG:
            return "Image Arguments Incorrect";
        case IMG_ERR_OPEN:
            return "Image can't open path";
        case IMG_ERR_NOMEM:
            return "Image no memory";
    }
    return "Error unknown";
}
