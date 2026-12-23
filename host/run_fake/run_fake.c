/*
 * run_fake: writes a made-up run log, in the same format the robot will
 * write to the SD card (lib/runlog/runlog.h), so the viewer (host/view) can be developed
 * and tried without the hardware.
 *
 * It simulates the dragster driving down a straight line: it starts off to
 * one side, a PD controller steers it back, and it gets a push soon after.
 * Each run (seed) also gets its own robot and track: start position,
 * controller gains (some runs oscillate), top speed, battery, floor
 * brightness and tape width. Random events then keep it going: pushes,
 * throttle changes, a slow drift, lighting changes, shadows crossing the
 * floor, faded stretches of tape, dropped camera frames and slow loops.
 * Each frame is drawn (floor, noise, shading, dark tape) and the "edges"
 * algorithm runs on it as the Teensy would. Like the firmware, it logs a
 * frame (with the detection) every 50 ms and a metrics CSV row (controller
 * terms, motors, battery...) every frame, next to the log (fake.log +
 * fake.csv; format in host/view/csv.h).
 *
 * Usage: run_fake [out.log] [seconds] [seed] [log_ms]
 *        (default runs/fake.log, 3 s, random seed, a frame every 50 ms;
 *        log_ms 0 logs every camera frame)
 * Every run is different unless you give a seed; the seed used is printed,
 * so passing it back repeats that run exactly.
 */
#define _DEFAULT_SOURCE                 /* getentropy() in strict C mode */
#include <errno.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

#include "linedet.h"
#include "runlog.h"

#define W       320
#define H       240
#define FPS     144.0
#define LOG_PERIOD_MS 50.0f             /* one logged frame every 50 ms, like the firmware */
#define PI_F    3.14159265f

/* Metrics CSV header: t_us ties each row to its frame. */
static const char csv_header[] = "t_us,speed,steer,motor_l,motor_r,err_p,err_d,battery";

/* Small fast PRNG so runs are reproducible. */
static uint32_t rng = 12345u;
static float frand(void) {
    rng ^= rng << 13; rng ^= rng >> 17; rng ^= rng << 5;
    return (float) (rng & 0xFFFFFFu) / (float) 0x1000000;
}
static float noise(float amp) { return (frand() + frand() + frand() - 1.5f) * amp; }
static float urand(float lo, float hi) { return lo + (hi - lo) * frand(); }
/* Time to the next random event, for events that happen every `mean` s on average. */
static float next_in(float mean) { return -mean * logf(1.0f - frand() * 0.999f); }

/* What the scene looks like besides the line itself. */
typedef struct {
    float floor;                        /* floor brightness, this track */
    float half;                         /* tape half width, px, this track */
    float light;                        /* added to the floor brightness */
    float tape;                         /* tape darkness, 1 = normal, 0 = invisible */
    float shadow_y;                     /* top row of a shadow band, < -1000 = none */
} scene_t;

/* Draw the floor and the tape as the camera would see it: the line crosses
 * the reference row at x_ref with the given heading. */
static void draw_frame(uint8_t *img, float x_ref, float y_ref, float heading_deg, float t, const scene_t *sc) {
    const float k     = tanf(heading_deg * PI_F / 180.0f);
    const float half  = sc->half;
    for (int row = 0; row < H; row++) {
        const float yc = (float) row + 0.5f;
        const float xl = x_ref + (y_ref - yc) * k;      /* line centre on this row */
        const float hw = half * (0.75f + 0.25f * yc / H);   /* a little perspective */
        for (int col = 0; col < W; col++) {
            const float xc = (float) col + 0.5f;
            /* floor: brighter at the bottom, slow moving shading, sensor noise */
            float v = sc->floor + sc->light + 40.0f * yc / H + 12.0f * sinf(0.02f * xc + 3.0f * t);
            const float tape = v + (45.0f - v) * sc->tape;            /* faded tape is lighter */
            const float d = fabsf(xc - xl);
            if (d < hw) v = tape;
            else if (d < hw + 1.5f) v = tape + (v - tape) * (d - hw) / 1.5f;     /* soft edge */
            /* a shadow across the floor (and the tape), soft at its edges */
            const float sd = yc - sc->shadow_y;
            if (sd > 0.0f && sd < 50.0f) v -= 55.0f * fminf(1.0f, fminf(sd, 50.0f - sd) / 8.0f);
            v += noise(14.0f);
            img[row * W + col] = (uint8_t) (v < 0.0f ? 0.0f : v > 255.0f ? 255.0f : v);
        }
    }
}

int main(int argc, char **argv) {
    const char *path    = argc > 1 ? argv[1] : "runs/fake.log";
    const float seconds = argc > 2 ? (float) atof(argv[2]) : 3.0f;
    uint32_t seed_in;
    if (argc > 3) seed_in = (uint32_t) strtoul(argv[3], NULL, 0);
    else if (getentropy(&seed_in, sizeof seed_in) != 0) seed_in = (uint32_t) time(NULL) ^ (uint32_t) getpid();
    rng = (seed_in ^ 0x9E3779B9u) * 2654435761u;   /* every seed its own start */
    if (rng == 0) rng = 1;              /* xorshift must not start at 0 */
    const uint32_t seed = seed_in;
    const float log_ms = argc > 4 ? (float) atof(argv[4]) : LOG_PERIOD_MS;
    const uint32_t log_period_us = log_ms > 0.0f ? (uint32_t) (log_ms * 1000.0f) : 0u;
    const int   n_rec   = (int) (seconds * FPS);
    if (n_rec <= 0) {
        fprintf(stderr, "seconds must be > 0\n");
        return EXIT_FAILURE;
    }
    if (argc <= 1 && mkdir("runs", S_IRWXU | S_IRGRP | S_IXGRP | S_IROTH | S_IXOTH) != 0 && errno != EEXIST) perror("runs");

    const line_algo_t *algo = NULL;
    for (int i = 0; i < line_algo_count; i++)
        if (strcmp(line_algos[i].name, "edges") == 0) algo = &line_algos[i];
    if (algo == NULL) algo = &line_algos[0];
    const line_params_t *params = &line_params_default;

    FILE *f = fopen(path, "wb");
    if (f == NULL) {
        perror(path);
        return EXIT_FAILURE;
    }
    char csv_path[512];
    const char *dot = strrchr(path, '.');
    const char *slash = strrchr(path, '/');
    const int stem = dot != NULL && (slash == NULL || dot > slash) ? (int) (dot - path) : (int) strlen(path);
    snprintf(csv_path, sizeof csv_path, "%.*s.csv", stem, path);
    FILE *csv = fopen(csv_path, "w");
    if (csv == NULL) {
        perror(csv_path);
        return EXIT_FAILURE;
    }
    fprintf(csv, "%s\n", csv_header);

    /* Header, padded to its full size. */
    static uint8_t header_block[RUNLOG_HEADER_BYTES];
    runlog_header_t *hd = (runlog_header_t *) header_block;
    hd->magic           = RUNLOG_MAGIC;
    hd->version         = RUNLOG_VERSION;
    hd->header_bytes    = RUNLOG_HEADER_BYTES;
    hd->telemetry_bytes = RUNLOG_TELEMETRY_BYTES;
    hd->pixel_bytes     = W * H;
    hd->record_bytes    = runlog_record_bytes(hd->pixel_bytes);
    hd->width           = W;
    hd->height          = H;
    hd->record_count    = 0;              /* filled in at the end, as the firmware does */
    hd->start_ms        = 4210;
    hd->params_bytes    = sizeof(line_params_t);
    hd->channel_count   = 0;              /* metrics go to the CSV */
    snprintf(hd->algo, sizeof hd->algo, "%s", algo->name);
    snprintf(hd->note, sizeof hd->note, "run_fake: simulated run, seed %u", seed);
    hd->params = *params;
    hd->run_id = 0xFA4E0001u;
    if (fwrite(header_block, sizeof header_block, 1, f) != 1) {
        perror(path);
        return EXIT_FAILURE;
    }

    /* One record: telemetry block, then the pixels right after it. */
    uint8_t *rec_buf = calloc(1, hd->record_bytes);
    if (rec_buf == NULL) {
        fprintf(stderr, "out of memory\n");
        return EXIT_FAILURE;
    }
    runlog_record_t *rec = (runlog_record_t *) rec_buf;
    uint8_t *pixels = rec_buf + hd->telemetry_bytes;

    /* Robot state: lateral offset (px at the reference row) and heading. */
    /* This run's robot and track, all from the seed. */
    const float side   = frand() < 0.5f ? -1.0f : 1.0f;
    const float kp     = urand(0.007f, 0.020f);      /* low kd + high kp: it oscillates */
    const float kd     = urand(0.006f, 0.035f);
    const float top    = urand(3.0f, 5.0f);          /* m/s at full throttle */
    const float push_t = urand(1.0f, 2.0f), push = urand(8.0f, 20.0f) * (frand() < 0.5f ? -1.0f : 1.0f);
    const float push_mean = urand(0.8f, 2.5f), push_max = urand(14.0f, 30.0f);
    const float drift_max = urand(3.0f, 14.0f);
    const float bat0 = urand(7.6f, 8.4f), drain = urand(0.01f, 0.04f), sag = urand(0.1f, 0.35f);

    float off = side * urand(20.0f, 75.0f), head = -side * urand(1.0f, 10.0f), speed = 0.0f;
    float prev_err = 0.0f;
    uint32_t t_us = 0, frame_no = 100, dropped = 0;
    uint32_t written = 0, last_log_us = 0;
    const float y_ref = line_ref_y(params, H);
    const float dt = 1.0f / (float) FPS;

    /* Random events, from 2.5 s on (the first seconds stay scripted). */
    const float EVENTS_FROM = push_t + 0.5f;
    float next_push   = EVENTS_FROM + next_in(push_mean); /* a knock sideways */
    float next_thr    = EVENTS_FROM + next_in(2.5f);      /* driver changes the throttle */
    float next_shadow = EVENTS_FROM + next_in(4.0f);      /* a shadow crosses the floor */
    float next_fade   = EVENTS_FROM + next_in(5.0f);      /* a worn stretch of tape */
    float thr_target = 1.0f, throttle = 0.0f;
    float drift = 0.0f;                                   /* deg/s, slow random walk */
    float shadow_t0 = -1.0f, shadow_len = 0.0f;
    float fade_t0 = -1.0f, fade_len = 0.0f, fade_depth = 0.0f;
    scene_t sc = { urand(120.0f, 175.0f), urand(7.0f, 15.0f), urand(-15.0f, 15.0f), 1.0f, -2000.0f };

    for (int i = 0; i < n_rec; i++) {
        const float t = (float) i * dt;

        /* Camera timing: mostly 144 fps, a few dropped frames and a slow loop. */
        uint32_t step_us = (uint32_t) (1e6 / FPS) + (uint32_t) (frand() * 60.0f);
        frame_no++;
        if (i == 200 || i == 201 || i == 330) { frame_no++; dropped++; step_us *= 2; }
        if (i == 260) step_us += 9000;
        if (t >= EVENTS_FROM) {
            if (frand() < 0.004f) { frame_no++; dropped++; step_us *= 2; }     /* missed frame */
            if (frand() < 0.002f) step_us += (uint32_t) urand(4000.0f, 15000.0f);  /* slow loop */
        }
        t_us += step_us;

        /* Scene changes: lighting wanders, shadows pass, tape fades. */
        if (t >= EVENTS_FROM) {
            sc.light += noise(0.6f) - 0.002f * sc.light;
            sc.light = fmaxf(-35.0f, fminf(25.0f, sc.light));
            if (t >= next_shadow) {
                shadow_t0 = t; shadow_len = urand(0.25f, 0.6f);
                next_shadow = t + shadow_len + next_in(4.0f);
            }
            if (t >= next_fade) {
                fade_t0 = t; fade_len = urand(0.15f, 0.5f); fade_depth = urand(0.4f, 0.95f);
                next_fade = t + fade_len + next_in(5.0f);
            }
        }
        /* the shadow moves down the image as the robot drives over it */
        sc.shadow_y = shadow_t0 >= 0.0f && t - shadow_t0 < shadow_len
                    ? -50.0f + (H + 50.0f) * (t - shadow_t0) / shadow_len : -2000.0f;
        sc.tape = fade_t0 >= 0.0f && t - fade_t0 < fade_len
                ? 1.0f - fade_depth * sinf(PI_F * (t - fade_t0) / fade_len) : 1.0f;

        /* The line as the camera sees it: opposite to the robot's position. */
        draw_frame(pixels, 0.5f * W - off, y_ref, -head, t, &sc);

        line_result_t res;
        line_debug_t dbg;
        memset(&res, 0, sizeof res);
        memset(&dbg, 0, sizeof dbg);
        algo->fn(pixels, W, H, params, &res, &dbg);

        /* PD steering on what the camera saw (hold the last error if lost). */
        const float err   = res.found ? res.offset_px : prev_err;
        const float err_h = res.found && !isnan(res.heading_deg) ? res.heading_deg : 0.0f;
        const float p_term = kp * err;
        const float d_term = kd * err_h;
        float steer = p_term + d_term;
        steer = steer > 1.0f ? 1.0f : steer < -1.0f ? -1.0f : steer;
        prev_err = err;

        /* Throttle ramps up, then (from 2.5 s) moves to a new target now and
         * then; motors = throttle +/- steering. */
        if (t >= next_thr) {
            thr_target = urand(0.35f, 1.0f);
            next_thr = t + next_in(2.5f);
        }
        if (t < 0.6f) throttle = t / 0.6f;
        else throttle += (thr_target - throttle) * fminf(1.0f, 1.5f * dt);
        const float motor_l = 255.0f * throttle * (1.0f + 0.5f * steer);
        const float motor_r = 255.0f * throttle * (1.0f - 0.5f * steer);

        /* Very rough dynamics, plus a push at 1.5 s. */
        speed += (throttle * top - speed) * 4.0f * dt;                  /* m/s */
        head  += steer * 220.0f * speed / 4.0f * dt;                    /* deg */
        if (fabsf(t - push_t) < 0.5f * dt) head += push;
        if (t >= next_push) {
            head += (frand() < 0.5f ? -1.0f : 1.0f) * urand(0.3f * push_max, push_max);
            next_push = t + next_in(push_mean);
        }
        if (t >= EVENTS_FROM) {                                         /* uneven floor */
            drift += noise(0.5f) - 0.005f * drift;
            drift = fmaxf(-drift_max, fminf(drift_max, drift));
            head += drift * dt;
        }
        head  += noise(0.15f);
        off   += speed * 90.0f * sinf(head * PI_F / 180.0f) * dt;      /* px */

        memset(rec, 0, hd->telemetry_bytes);
        rec->magic     = RUNLOG_RECORD_MAGIC;
        rec->seq       = written;
        rec->t_us      = t_us;
        rec->frame_no  = frame_no;
        rec->dropped   = dropped;
        rec->detect_us = 900 + (uint32_t) (frand() * 250.0f);
        rec->loop_us   = i == 0 ? 0 : step_us;
        rec->flags     = RUNLOG_F_PIXELS;
        rec->run_tag   = (uint16_t) (hd->run_id & 0xFFFFu);
        runlog_set_detection(rec, &res, &dbg);
        /* Drains with time (not run length), sags under load. */
        const float battery = fmaxf(6.6f, bat0 - drain * t - sag * throttle) + noise(0.01f);
        fprintf(csv, "%u,%.3f,%.3f,%.0f,%.0f,%.4f,%.4f,%.3f\n", t_us, (double) speed, (double) steer,
                (double) motor_l, (double) motor_r, (double) p_term, (double) d_term, (double) battery);

        if (written > 0 && t_us - last_log_us < log_period_us) continue;
        last_log_us = t_us;
        if (fwrite(rec_buf, hd->record_bytes, 1, f) != 1) {
            perror(path);
            return EXIT_FAILURE;
        }
        written++;
    }

    /* Close the run: the header gets the record count. */
    hd->record_count = written;
    if (fseek(f, 0, SEEK_SET) != 0 || fwrite(header_block, sizeof header_block, 1, f) != 1) {
        perror(path);
        return EXIT_FAILURE;
    }

    free(rec_buf);
    if (fclose(csv) != 0) perror(csv_path);
    if (fclose(f) != 0) {
        perror(path);
        return EXIT_FAILURE;
    }
    printf("wrote %s (%u frames, %.1f MB) and %s (%d rows), algorithm %s, seed %u\n", path, written,
           (double) written * hd->record_bytes / 1e6, csv_path, n_rec, algo->name, seed);
    return EXIT_SUCCESS;
}
