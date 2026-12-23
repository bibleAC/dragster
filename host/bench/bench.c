/*
 * Line-detection bench.
 *
 * Usage: bench <images dir> <out dir>
 *
 * Runs every algorithm in line_algos[] (linedet.c) on every *.pgm in
 * <images dir>/synthetic and <images dir>/real, and writes:
 *   <out dir>/results.csv                    one row per image x algorithm
 *   <out dir>/overlays/<image>__<algo>.ppm   green = truth, red = detected,
 *                                            yellow = debug points,
 *                                            cyan ticks = reference row
 * and prints a summary per algorithm.
 *
 * Images with a <name>.truth file (from gen) are scored; the others (real
 * frames) only get overlays.
 */
#define _POSIX_C_SOURCE 200809L

#include <dirent.h>
#include <errno.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <time.h>

#include "linedet.h"
#include "pgm.h"

#define MAX_IMAGES   1024
#define TIME_MIN_NS  20000000LL   /* run each algorithm for at least 20 ms per image */
#define TIME_MAX_RUNS 2000

static const char *const SUBDIRS[] = { "synthetic", "real" };
static const double PI = 3.14159265358979323846;

/* =========================================================================
 * Image list
 * ====================================================================== */

typedef struct {
    char path[512];     /* .../name.pgm              */
    char base[256];     /* name, without extension   */
    char set[32];       /* "synthetic" or "real"     */
} image_entry_t;

static int cmp_entry(const void *a, const void *b){
    const image_entry_t *x = a, *y = b;
    int c = strcmp(x->set, y->set);
    return c != 0 ? c : strcmp(x->base, y->base);
}

static bool ends_with(const char *s, const char *suffix){
    size_t ls = strlen(s), lx = strlen(suffix);
    return ls >= lx && strcmp(s + ls - lx, suffix) == 0;
}

static int collect_images(const char *root, image_entry_t *list, int max){
    int n = 0;
    for(size_t d = 0; d < sizeof SUBDIRS / sizeof SUBDIRS[0]; d++){
        char dir[512];
        snprintf(dir, sizeof dir, "%s/%s", root, SUBDIRS[d]);
        DIR *dp = opendir(dir);
        if(dp == NULL) continue;                /* a missing folder is fine */

        struct dirent *de;
        while((de = readdir(dp)) != NULL && n < max){
            if(!ends_with(de->d_name, ".pgm")) continue;
            image_entry_t *e = &list[n++];
            snprintf(e->path, sizeof e->path, "%s/%s", dir, de->d_name);
            snprintf(e->base, sizeof e->base, "%.*s",
                     (int)(strlen(de->d_name) - 4), de->d_name);
            snprintf(e->set, sizeof e->set, "%s", SUBDIRS[d]);
        }
        closedir(dp);
    }
    qsort(list, (size_t)n, sizeof list[0], cmp_entry);
    return n;
}

/* =========================================================================
 * Ground truth: per-row x from the .truth file, reduced to offset + heading
 * with a least-squares fit x = a + b*y over all rows that have a line.
 * ====================================================================== */

typedef struct {
    bool  have;         /* a .truth file exists: this image is scored    */
    bool  expected;     /* the truth says there is a line                */
    float offset_px;
    float heading_deg;
    float a, b;         /* fitted line x = a + b*y, for the overlay      */
} truth_t;

static truth_t load_truth(const char *pgm_path, int w, int h){
    truth_t t = {0};

    char path[512];
    snprintf(path, sizeof path, "%.*s.truth", (int)(strlen(pgm_path) - 4), pgm_path);
    FILE *fp = fopen(path, "r");
    if(fp == NULL) return t;
    t.have = true;

    double sy = 0, sx = 0, syy = 0, sxy = 0;
    int    n = 0;
    char   line[128];
    while(fgets(line, sizeof line, fp) != NULL){
        int row; float x;
        if(line[0] == '#') continue;
        if(sscanf(line, "%d %f", &row, &x) != 2) continue;
        if(x < 0.0f) continue;
        double y = row + 0.5;
        sy += y; sx += x; syy += y * y; sxy += y * x;
        n++;
    }
    fclose(fp);

    double den = n * syy - sy * sy;
    if(n < 2 || den == 0.0) return t;          /* no line expected */

    double b = (n * sxy - sy * sx) / den;
    double a = (sx - b * sy) / n;
    double yref = line_ref_y(&line_params_default, h);

    t.expected    = true;
    t.a           = (float)a;
    t.b           = (float)b;
    t.offset_px   = (float)(a + b * yref - 0.5 * w);
    t.heading_deg = (float)(atan(-b) * 180.0 / PI);
    return t;
}

/* =========================================================================
 * Timing
 * ====================================================================== */

static long long now_ns(void){
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (long long)ts.tv_sec * 1000000000LL + ts.tv_nsec;
}

/* Run once for the result, then repeatedly for an average time in us. */
static double run_timed(line_detect_fn fn, const uint8_t *img, int w, int h,
                        const line_params_t *p, line_result_t *res, line_debug_t *dbg){
    memset(res, 0, sizeof *res);
    memset(dbg, 0, sizeof *dbg);
    fn(img, w, h, p, res, dbg);

    line_result_t r;
    line_debug_t  d;
    int runs = 0;
    long long t0 = now_ns(), t1;
    do {
        d.n = 0;
        fn(img, w, h, p, &r, &d);
        runs++;
        t1 = now_ns();
    } while(t1 - t0 < TIME_MIN_NS && runs < TIME_MAX_RUNS);

    return (double)(t1 - t0) / runs / 1000.0;
}

/* =========================================================================
 * Overlay: grey image in colour + truth / detection / debug points
 * ====================================================================== */

static void put_px(uint8_t *rgb, int w, int h, int x, int y,
                   uint8_t r, uint8_t g, uint8_t b){
    if(x < 0 || y < 0 || x >= w || y >= h) return;
    uint8_t *p = rgb + 3 * ((size_t)y * (size_t)w + (size_t)x);
    p[0] = r; p[1] = g; p[2] = b;
}

/* Line through (x_ref, y_ref) with the given heading, one pixel per row. */
static void draw_line(uint8_t *rgb, int w, int h, float x_ref, float y_ref,
                      float heading_deg, uint8_t r, uint8_t g, uint8_t b){
    float k = tanf(heading_deg * (float)PI / 180.0f);
    for(int row = 0; row < h; row++){
        float y = (float)row + 0.5f;
        float x = x_ref + (y_ref - y) * k;
        put_px(rgb, w, h, (int)floorf(x), row, r, g, b);
    }
}

static void write_overlay(const char *path, const uint8_t *img, int w, int h,
                          const truth_t *t, const line_result_t *res,
                          const line_debug_t *dbg){
    size_t n = (size_t)w * (size_t)h;
    uint8_t *rgb = malloc(n * 3);
    if(rgb == NULL) return;

    for(size_t i = 0; i < n; i++)
        rgb[3*i] = rgb[3*i + 1] = rgb[3*i + 2] = img[i];

    const float yref = line_ref_y(&line_params_default, h);
    const int   rref = line_ref_row(&line_params_default, h);
    for(int x = 0; x < 6; x++){                         /* reference row ticks */
        put_px(rgb, w, h, x,         rref, 0, 220, 220);
        put_px(rgb, w, h, w - 1 - x, rref, 0, 220, 220);
    }

    if(t->have && t->expected)
        draw_line(rgb, w, h, 0.5f * (float)w + t->offset_px, yref,
                  t->heading_deg, 0, 220, 0);

    if(res->found){
        float xr = 0.5f * (float)w + res->offset_px;
        if(isnan(res->heading_deg)){
            for(int dy = -6; dy <= 6; dy++)             /* offset only: short mark */
                put_px(rgb, w, h, (int)floorf(xr), rref + dy, 230, 0, 0);
        } else {
            draw_line(rgb, w, h, xr, yref, res->heading_deg, 230, 0, 0);
        }
    }

    for(int i = 0; i < dbg->n; i++){
        int cx = (int)floorf(dbg->x[i]), cy = (int)floorf(dbg->y[i]);
        for(int dy = -1; dy <= 1; dy++)
            for(int dx = -1; dx <= 1; dx++)
                put_px(rgb, w, h, cx + dx, cy + dy, 255, 220, 0);
    }

    img_err_t e = ppm_write(path, rgb, w, h);
    if(e != IMG_OK)
        fprintf(stderr, "%s: %s\n", path, img_strerror(e));
    free(rgb);
}

/* =========================================================================
 * Statistics per algorithm
 * ====================================================================== */

typedef struct {
    int    scored;          /* images with truth                          */
    int    expected;        /* ... of which have a line                   */
    int    missed;          /* line expected, not found                   */
    int    false_pos;       /* no line expected, found anyway             */
    int    n_off;           /* offset errors summed                       */
    double sum_off, max_off;
    int    n_head;          /* heading errors summed (when measured)      */
    double sum_head, max_head;
    double sum_us;
    int    runs;
    char   worst_off_img[256];
} stats_t;

static void make_dir(const char *path){
    const mode_t mode = S_IRWXU | S_IRGRP | S_IXGRP | S_IROTH | S_IXOTH;   /* rwxr-xr-x */
    if(mkdir(path, mode) != 0 && errno != EEXIST)
        fprintf(stderr, "mkdir %s: %s\n", path, strerror(errno));
}

/* =========================================================================
 * Main
 * ====================================================================== */

int main(int argc, char **argv){
    if(argc < 3){
        fprintf(stderr, "Usage: bench <images dir> <out dir>\n");
        return EXIT_FAILURE;
    }
    const char *img_root = argv[1];
    const char *out_root = argv[2];

    static image_entry_t images[MAX_IMAGES];
    int n_images = collect_images(img_root, images, MAX_IMAGES);
    if(n_images == 0){
        fprintf(stderr, "no .pgm files in %s/synthetic or %s/real\n", img_root, img_root);
        return EXIT_FAILURE;
    }
    if(line_algo_count == 0){
        fprintf(stderr, "no algorithms in line_algos[]\n");
        return EXIT_FAILURE;
    }

    char path[1024];
    make_dir(out_root);
    snprintf(path, sizeof path, "%s/overlays", out_root);
    make_dir(path);

    snprintf(path, sizeof path, "%s/results.csv", out_root);
    FILE *csv = fopen(path, "w");
    if(csv == NULL){
        fprintf(stderr, "%s: %s\n", path, strerror(errno));
        return EXIT_FAILURE;
    }
    fprintf(csv, "image,set,algo,expected,found,truth_offset_px,truth_heading_deg,"
                 "offset_px,heading_deg,err_offset_px,err_heading_deg,confidence,time_us\n");

    stats_t *stats = calloc((size_t)line_algo_count, sizeof *stats);
    if(stats == NULL){
        fclose(csv);
        return EXIT_FAILURE;
    }

    for(int i = 0; i < n_images; i++){
        const image_entry_t *e = &images[i];

        uint8_t *img;
        int w, h;
        img_err_t ie = pgm_load(e->path, &img, &w, &h);
        if(ie != IMG_OK){
            fprintf(stderr, "%s: %s\n", e->path, img_strerror(ie));
            continue;
        }
        truth_t t = load_truth(e->path, w, h);

        for(int a = 0; a < line_algo_count; a++){
            const line_algo_t *algo = &line_algos[a];
            stats_t *s = &stats[a];

            line_result_t res;
            line_debug_t  dbg;
            double us = run_timed(algo->fn, img, w, h, &line_params_default, &res, &dbg);
            s->sum_us += us;
            s->runs++;

            double err_off = NAN, err_head = NAN;
            if(t.have){
                s->scored++;
                if(t.expected){
                    s->expected++;
                    if(!res.found){
                        s->missed++;
                    } else {
                        err_off = res.offset_px - t.offset_px;
                        s->n_off++;
                        s->sum_off += fabs(err_off);
                        if(fabs(err_off) > s->max_off){
                            s->max_off = fabs(err_off);
                            snprintf(s->worst_off_img, sizeof s->worst_off_img, "%s", e->base);
                        }
                        if(!isnan(res.heading_deg)){
                            err_head = res.heading_deg - t.heading_deg;
                            s->n_head++;
                            s->sum_head += fabs(err_head);
                            if(fabs(err_head) > s->max_head) s->max_head = fabs(err_head);
                        }
                    }
                } else if(res.found){
                    s->false_pos++;
                }
            }

            fprintf(csv, "%s,%s,%s,", e->base, e->set, algo->name);
            if(t.have) fprintf(csv, "%d,", t.expected ? 1 : 0); else fprintf(csv, ",");
            fprintf(csv, "%d,", res.found ? 1 : 0);
            if(t.have && t.expected) fprintf(csv, "%.2f,%.2f,", (double)t.offset_px, (double)t.heading_deg);
            else                     fprintf(csv, ",,");
            if(res.found) fprintf(csv, "%.2f,", (double)res.offset_px); else fprintf(csv, ",");
            if(res.found && !isnan(res.heading_deg)) fprintf(csv, "%.2f,", (double)res.heading_deg);
            else                                    fprintf(csv, ",");
            if(!isnan(err_off))  fprintf(csv, "%.2f,", err_off);  else fprintf(csv, ",");
            if(!isnan(err_head)) fprintf(csv, "%.2f,", err_head); else fprintf(csv, ",");
            fprintf(csv, "%.2f,%.2f\n", (double)res.confidence, us);

            snprintf(path, sizeof path, "%s/overlays/%s__%s.ppm", out_root, e->base, algo->name);
            write_overlay(path, img, w, h, &t, &res, &dbg);
        }
        free(img);
    }
    fclose(csv);

    printf("%d images, %d algorithm(s)  ->  %s/results.csv, %s/overlays/\n\n",
           n_images, line_algo_count, out_root, out_root);
    printf("%-16s %9s %9s %10s %9s %8s %7s %9s  %s\n",
           "algo", "off avg", "off max", "head avg", "head max",
           "missed", "false", "time", "worst offset");
    for(int a = 0; a < line_algo_count; a++){
        const stats_t *s = &stats[a];
        char off_avg[16] = "-", off_max[16] = "-", h_avg[16] = "-", h_max[16] = "-";
        if(s->n_off > 0){
            snprintf(off_avg, sizeof off_avg, "%.2f px", s->sum_off / s->n_off);
            snprintf(off_max, sizeof off_max, "%.2f px", s->max_off);
        }
        if(s->n_head > 0){
            snprintf(h_avg, sizeof h_avg, "%.2f deg", s->sum_head / s->n_head);
            snprintf(h_max, sizeof h_max, "%.2f deg", s->max_head);
        }
        char missed[16], fp[16];
        snprintf(missed, sizeof missed, "%d/%d", s->missed, s->expected);
        snprintf(fp, sizeof fp, "%d/%d", s->false_pos, s->scored - s->expected);
        printf("%-16s %9s %9s %10s %9s %8s %7s %6.1f us  %s\n",
               line_algos[a].name, off_avg, off_max, h_avg, h_max,
               missed, fp, s->runs ? s->sum_us / s->runs : 0.0,
               s->n_off ? s->worst_off_img : "");
    }

    free(stats);
    return EXIT_SUCCESS;
}
