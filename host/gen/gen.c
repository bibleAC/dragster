#include <stdlib.h>
#include <stdio.h>
#include <stdint.h>
#include <string.h>
#include <math.h>
#include <stddefer.h>
#include "pgm.h"

#define W 320
#define H 240
#define N (W * H)

#define PL_MAX    256
#define MAX_LINES 4

static const float PI_F = 3.14159265358979f;

typedef struct {
    float x, y;
} pt_t;

typedef struct {
    pt_t p[PL_MAX];
    int  n;
} polyline_t;

typedef struct {
    polyline_t main[MAX_LINES];
    int        n_main;
    polyline_t other[MAX_LINES];
    int        n_other;
} track_t;

static void pl_add(polyline_t *pl, pt_t q){
    if(pl->n > 0){
        pt_t last = pl->p[pl->n - 1];
        if(fabsf(last.x - q.x) < 0.01f && fabsf(last.y - q.y) < 0.01f)
            return;
    }
    if(pl->n < PL_MAX)
        pl->p[pl->n++] = q;
    else
        fprintf(stderr, "track has too many points!\n");
}

static void pl_line(polyline_t *pl, pt_t a, pt_t b){
    pl_add(pl, a);
    pl_add(pl, b);
}

static polyline_t *new_main(track_t *t)  { return &t->main[t->n_main++];   }
static polyline_t *new_other(track_t *t) { return &t->other[t->n_other++]; }

static float dist_to_segment(pt_t p, pt_t a, pt_t b){
    float dx = b.x - a.x;
    float dy = b.y - a.y;

    float len2 = dx*dx + dy*dy;
    if(len2 == 0.0f) {
        float ex = p.x - a.x;
        float ey = p.y - a.y;
        return sqrtf((ex * ex) + (ey * ey));
    }

    float t = ((p.x - a.x) * dx + (p.y - a.y) * dy) / len2;
    if(t < 0.0f) t = 0.0f;
    if(t > 1.0f) t = 1.0f;

    float cx = a.x + t * dx;
    float cy = a.y + t * dy;

    float ex = p.x - cx;
    float ey = p.y - cy;

    return sqrtf((ex*ex) + (ey*ey));
}

static void draw_track(float *canvas, const polyline_t *pl, float width_near, float width_far, float line_v){
    if(pl->n < 2) return;

    for(size_t row = 0; row < H; row++){
        float width = width_far + (width_near - width_far) * ((float)row + 0.5f) / (float)H;
        float half  = width / 2.0f;

        for(size_t col = 0; col < W; col++){
            pt_t center = {.x = (float)col + 0.5f, .y = (float)row + 0.5f};
            float best = INFINITY;
            for(int seg = 0; seg < pl->n - 1; seg++){
                float d = dist_to_segment(center, pl->p[seg], pl->p[seg + 1]);
                if(d < best) best = d;
            }

            float cover = half + 0.5f - best;
            if(cover > 1) cover = 1;
            if(cover < 0) cover = 0;
            size_t i = row * W + col;
            canvas[i] = canvas[i] + (line_v - canvas[i]) * cover;
        }
    }
}

static void fill(float *canvas, float v){
    for(size_t i = 0; i < N; i++)
        canvas[i] = v;
}

static uint32_t rng_next(uint32_t *s){
    uint32_t x = *s;
    x ^= x << 13;
    x ^= x >> 17;
    x ^= x << 5;
    *s = x;
    return x;
}

static float rng_uniform(uint32_t *s){
    return ((float)(rng_next(s) >> 8) + 1.0f) / 16777216.0f;
}

static float rng_gauss(uint32_t *s){
    float u1 = rng_uniform(s);
    float u2 = rng_uniform(s);
    return sqrtf(-2.0f * logf(u1)) * cosf(2.0f * PI_F * u2);
}

static void fx_gradient(float *canvas, float gain_left, float gain_right){
    for(size_t row = 0; row < H; row++){
        for(size_t col = 0; col < W; col++){
            float t = ((float)col + 0.5f) / (float)W;
            canvas[row * W + col] *= gain_left + (gain_right - gain_left) * t;
        }
    }
}

static void fx_shadow(float *canvas, pt_t c, float rx, float ry, float strength){
    for(size_t row = 0; row < H; row++){
        for(size_t col = 0; col < W; col++){
            float dx = ((float)col + 0.5f - c.x) / rx;
            float dy = ((float)row + 0.5f - c.y) / ry;
            float r  = sqrtf(dx*dx + dy*dy);
            if(r >= 1.0f) continue;
            float k  = 1.0f - r;
            k = k * k * (3.0f - 2.0f * k);
            canvas[row * W + col] *= 1.0f - strength * k;
        }
    }
}

static void box_blur_1d(float *dst, const float *src, int radius, bool vertical){
    const int len = vertical ? H : W;
    const int lines = vertical ? W : H;

    for(int l = 0; l < lines; l++){
        for(int k = 0; k < len; k++){
            float sum = 0.0f;
            int   cnt = 0;
            for(int o = -radius; o <= radius; o++){
                int kk = k + o;
                if(kk < 0 || kk >= len) continue;
                size_t i = vertical ? (size_t)kk * W + (size_t)l
                                    : (size_t)l * W + (size_t)kk;
                sum += src[i];
                cnt++;
            }
            size_t i = vertical ? (size_t)k * W + (size_t)l
                                : (size_t)l * W + (size_t)k;
            dst[i] = sum / (float)cnt;
        }
    }
}

static void fx_blur(float *canvas, float *tmp, int radius){
    if(radius <= 0) return;
    box_blur_1d(tmp, canvas, radius, false);
    box_blur_1d(canvas, tmp, radius, true);
}

static void fx_motion(float *canvas, float *tmp, int radius){
    if(radius <= 0) return;
    box_blur_1d(tmp, canvas, radius, true);
    memcpy(canvas, tmp, N * sizeof(float));
}

static void fx_noise(float *canvas, float sigma, uint32_t *rng){
    if(sigma <= 0.0f) return;
    for(size_t i = 0; i < N; i++)
        canvas[i] += sigma * rng_gauss(rng);
}

static float truth_x(const track_t *t, int row){
    const float yc = (float)row + 0.5f;
    int   hits = 0;
    float x    = -1.0f;

    for(int m = 0; m < t->n_main; m++){
        const polyline_t *pl = &t->main[m];
        for(int s = 0; s < pl->n - 1; s++){
            pt_t a = pl->p[s], b = pl->p[s + 1];
            float lo = fminf(a.y, b.y), hi = fmaxf(a.y, b.y);
            if(yc < lo || yc >= hi) continue;
            x = a.x + (yc - a.y) * (b.x - a.x) / (b.y - a.y);
            hits++;
        }
    }
    if(hits != 1 || x < 0.0f || x >= (float)W) return -1.0f;
    return x;
}

static bool save_truth(const char *path, const track_t *t){
    FILE *fp = fopen(path, "w");
    if(fp == NULL){
        fprintf(stderr, "%s: cannot open\n", path);
        return false;
    }
    defer fclose(fp);

    if(fprintf(fp, "# row x   (x = centre of the main line, -1 = none/ambiguous)\n") < 0)
        return false;
    for(int row = 0; row < H; row++){
        if(fprintf(fp, "%d %.2f\n", row, (double)truth_x(t, row)) < 0)
            return false;
    }
    return fflush(fp) == 0;
}

enum { EXTRA_NONE, EXTRA_FINISH, EXTRA_GAP, EXTRA_NO_LINE };

typedef struct {
    char        name[64];
    float       offset;
    float       angle_deg;
    int         extra;
    float       width_near, width_far;
    float       floor_v, line_v;
    float       grad_l, grad_r;
    float       shadow;
    int         blur;
    int         motion;
    float       noise;
    uint32_t    seed;
} gen_case_t;

static void build_track(const gen_case_t *c, track_t *t){
    if(c->extra == EXTRA_NO_LINE) return;

    float xb = 160.0f + c->offset;
    float xt = xb + tanf(c->angle_deg * PI_F / 180.0f) * (float)H;
    pt_t bottom = { xb, (float)H };
    pt_t top    = { xt, 0.0f };

    if(c->extra == EXTRA_GAP){
        float g0 = 0.45f, g1 = 0.55f;
        pt_t a = { xb + (xt - xb) * g0, (float)H * (1.0f - g0) };
        pt_t b = { xb + (xt - xb) * g1, (float)H * (1.0f - g1) };
        pl_line(new_main(t), bottom, a);
        pl_line(new_main(t), b, top);
    } else {
        pl_line(new_main(t), bottom, top);
    }

    if(c->extra == EXTRA_FINISH)
        pl_line(new_other(t), (pt_t){0, 110}, (pt_t){(float)W, 110});
}

static const gen_case_t base = {
    .name = "", .offset = 0, .angle_deg = 0, .extra = EXTRA_NONE,
    .width_near = 24, .width_far = 10, .floor_v = 200, .line_v = 40,
    .grad_l = 1.0f, .grad_r = 1.0f, .shadow = 0, .blur = 0, .motion = 0,
    .noise = 0, .seed = 1,
};

static const float sweep_offsets[] = { -100, -50, 0, 50, 100 };
static const float sweep_angles[]  = { -20, -10, 0, 10, 20 };

#define LEN(a) ((int)(sizeof(a) / sizeof((a)[0])))

static int make_cases(gen_case_t *out, int max){
    int n = 0;

    for(int ai = 0; ai < LEN(sweep_angles); ai++){
        for(int oi = 0; oi < LEN(sweep_offsets); oi++){
            if(n >= max) return n;
            gen_case_t c = base;
            c.offset    = sweep_offsets[oi];
            c.angle_deg = sweep_angles[ai];
            c.seed      = (uint32_t)(n + 1);
            snprintf(c.name, sizeof c.name, "sw_a%+.0f_o%+.0f", (double)c.angle_deg, (double)c.offset);
            out[n++] = c;
        }
    }

    struct { const char *name; gen_case_t c; } fx[] = {
        { "fx01_noise_low",   base },
        { "fx02_noise_high",  base },
        { "fx03_gradient",    base },
        { "fx04_shadow",      base },
        { "fx05_dark",        base },
        { "fx06_blur",        base },
        { "fx07_motion_low",  base },
        { "fx08_motion_high", base },
        { "fx09_white_line",  base },
        { "fx10_thin",        base },
        { "fx11_thick",       base },
        { "fx12_finish_line", base },
        { "fx13_gap",         base },
        { "fx14_no_line",     base },
        { "fx15_realistic",   base },
    };

    fx[0].c.noise = 8;                                   fx[0].c.offset = 30;  fx[0].c.angle_deg = 5;
    fx[1].c.noise = 30;                                  fx[1].c.offset = 30;  fx[1].c.angle_deg = 5;
    fx[2].c.grad_r = 0.4f;  fx[2].c.noise = 4;           fx[2].c.offset = 30;  fx[2].c.angle_deg = 5;
    fx[3].c.shadow = 0.6f;  fx[3].c.noise = 4;           fx[3].c.offset = 30;  fx[3].c.angle_deg = 5;
    fx[4].c.floor_v = 60;   fx[4].c.line_v = 25; fx[4].c.noise = 4; fx[4].c.offset = 30; fx[4].c.angle_deg = 5;
    fx[5].c.blur = 2;       fx[5].c.noise = 4;           fx[5].c.offset = 30;  fx[5].c.angle_deg = 5;
    fx[6].c.motion = 4;     fx[6].c.noise = 4;           fx[6].c.offset = 30;  fx[6].c.angle_deg = 5;
    fx[7].c.motion = 12;    fx[7].c.noise = 4;           fx[7].c.offset = 30;  fx[7].c.angle_deg = 5;
    fx[8].c.floor_v = 40;   fx[8].c.line_v = 200; fx[8].c.noise = 4; fx[8].c.offset = 30; fx[8].c.angle_deg = 5;
    fx[9].c.width_near = 8; fx[9].c.width_far = 3;       fx[9].c.offset = 30;  fx[9].c.angle_deg = 5;
    fx[10].c.width_near = 44; fx[10].c.width_far = 20;   fx[10].c.offset = 30; fx[10].c.angle_deg = 5;
    fx[11].c.extra = EXTRA_FINISH; fx[11].c.noise = 4;   fx[11].c.offset = 30; fx[11].c.angle_deg = 5;
    fx[12].c.extra = EXTRA_GAP;    fx[12].c.noise = 4;   fx[12].c.offset = 30; fx[12].c.angle_deg = 5;
    fx[13].c.extra = EXTRA_NO_LINE; fx[13].c.noise = 4;
    fx[14].c.floor_v = 150; fx[14].c.line_v = 45; fx[14].c.grad_r = 0.6f; fx[14].c.shadow = 0.4f;
    fx[14].c.blur = 1; fx[14].c.motion = 6; fx[14].c.noise = 10; fx[14].c.offset = -40; fx[14].c.angle_deg = -8;

    for(int i = 0; i < LEN(fx); i++){
        if(n >= max) return n;
        gen_case_t c = fx[i].c;
        snprintf(c.name, sizeof c.name, "%s", fx[i].name);
        c.seed = (uint32_t)(n + 1);
        out[n++] = c;
    }
    return n;
}

static void to_u8(const float* src, uint8_t* dst, size_t n){
    for(size_t pixel = 0; pixel < n; pixel++){
        float v = src[pixel];
        if(v < 0.0f) v = 0.0f;
        if(v > 255.0f) v = 255.0f;
        dst[pixel] = (uint8_t) lroundf(v);
    }
}

static void render(const gen_case_t *c, const track_t *t, float *canvas, float *tmp){
    uint32_t rng = c->seed ? c->seed : 1u;

    fill(canvas, c->floor_v);
    for(int i = 0; i < t->n_main; i++)
        draw_track(canvas, &t->main[i], c->width_near, c->width_far, c->line_v);
    for(int i = 0; i < t->n_other; i++)
        draw_track(canvas, &t->other[i], c->width_near, c->width_far, c->line_v);

    if(c->grad_l != 1.0f || c->grad_r != 1.0f)
        fx_gradient(canvas, c->grad_l, c->grad_r);
    if(c->shadow > 0.0f)
        fx_shadow(canvas, (pt_t){200, 120}, 110.0f, 80.0f, c->shadow);
    fx_blur(canvas, tmp, c->blur);
    fx_motion(canvas, tmp, c->motion);
    fx_noise(canvas, c->noise, &rng);
}

static bool save_case(const char *dir, const char *name, const float *canvas,
                      uint8_t *bytes, const track_t *t){
    char path[512];

    snprintf(path, sizeof(path), "%s/%s.pgm", dir, name);
    to_u8(canvas, bytes, N);
    img_err_t e = pgm_write(path, bytes, W, H);
    if(e != IMG_OK){
        fprintf(stderr, "%s: %s\n", path, img_strerror(e));
        return false;
    }

    snprintf(path, sizeof(path), "%s/%s.truth", dir, name);
    if(!save_truth(path, t)){
        fprintf(stderr, "%s: write failed\n", path);
        return false;
    }
    return true;
}

int main(int argc, char** argv){
    if(argc < 2){
        fprintf(stderr, "Usage: gen <output dir>\n");
        return EXIT_FAILURE;
    }
    const char *dir = argv[1];

    float *canvas = malloc(N * sizeof(float));
    float *tmp    = malloc(N * sizeof(float));
    uint8_t *bytes = malloc(N);
    defer free(canvas);
    defer free(tmp);
    defer free(bytes);
    if(canvas == NULL || tmp == NULL || bytes == NULL){
        fprintf(stderr, "out of memory\n");
        return EXIT_FAILURE;
    }

    static gen_case_t cases[128];
    int n_cases = make_cases(cases, LEN(cases));

    for(int i = 0; i < n_cases; i++){
        const gen_case_t *c = &cases[i];
        track_t t = {0};
        build_track(c, &t);

        render(c, &t, canvas, tmp);
        if(!save_case(dir, c->name, canvas, bytes, &t))
            return EXIT_FAILURE;
        printf("wrote %s/%s.{pgm,truth}\n", dir, c->name);
    }

    printf("%d cases\n", n_cases);
    return EXIT_SUCCESS;
}
